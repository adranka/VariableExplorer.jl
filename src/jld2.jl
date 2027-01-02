# Saving variables to a JLD2 file and loading them back.
#
# Like exports, files travel over HTTP: the window downloads a file that Julia wrote to a
# temporary folder, and uploads the one to load. So the page never names a path on disk, and
# saving and loading work the same in a browser.

# These would be written without an error, but are of no use once loaded. A task even crashes Julia at the next garbage
# collection, so it isn't saved inside another value either, nor loaded.
const UNSAVEABLE = Union{Task,Ptr,Base.AbstractLock}

# These work only in the process that made them. They are saved, with a warning, and loaded as closed: see `afterload!`.
const OF_PROCESS = Union{IOStream,Base.Filesystem.File,Base.LibuvStream,Base.LibuvServer,Base.Process,Timer,Base.AsyncCondition}

_processname(::Type{<:Union{IOStream,Base.Filesystem.File}}) = "a file stream"
_processname(::Type{<:Union{Base.LibuvStream,Base.LibuvServer}}) = "a stream or connection"
_processname(::Type{Base.Process}) = "a process"
_processname(::Type{<:Union{Timer,Base.AsyncCondition}}) = "a timer or event"

_reason(::StackOverflowError) = "it is nested too deeply"
_reason(err) = _truncate(String(first(eachsplit(sprint(showerror, err), '\n'))), 200)

_skipped(name, reason) = Dict{String,Any}("name" => String(name), "reason" => reason)

"""
    write_jld2(file, vars) -> (; saved, skipped, warnings)

Write `vars`, a list of name => value, to a JLD2 file. A variable that can't be written is
left out, and is in `skipped` with the reason. `warnings` has those that hold something that won't work once loaded. GPU and distributed arrays are written as an
ordinary `Array`.
"""
function write_jld2(file::AbstractString, vars)
    skipped = Dict{String,Any}[]
    left = Pair{Symbol,Any}[]
    warnings = Dict{String,Any}[]
    for (name, v) in vars
        if v isa UNSAVEABLE
            push!(skipped, _skipped(name, "a $(nameof(typeof(v))) can't be saved"))
        elseif isclosure(v)
            # JLD2 writes the captured variables, but in another session there is no code to go with them.
            push!(skipped, _skipped(name, "a function that has captured variables can't be saved"))
        elseif (inside = _process_inside(v)) === Task
            push!(skipped, _skipped(name, "it has a task inside, which can't be saved"))
        elseif occursin('/', String(name))
            push!(skipped, _skipped(name, "names with a slash can't be saved"))
        else
            push!(left, name => v)
            inside === nothing || push!(warnings, _skipped(name, v isa OF_PROCESS ? "it is $(_processname(inside))" : "it has $(_processname(inside)) inside"))
        end
    end
    # A write that fails leaves a partial entry in the file, so start again without it.
    while true
        bad = _quietly(() -> _try_write_jld2(file, left))
        if bad === nothing
            saved = String[String(first(p)) for p in left]
            return (; saved, skipped, warnings = filter!(w -> w["name"] in saved, warnings))
        end
        k, err = bad
        push!(skipped, _skipped(first(left[k]), _reason(err)))
        deleteat!(left, k)
    end
end

"""
The type of a value inside `x`, or of `x` itself, that belongs to this process: `Task` if there is one, such as one that
waits for a channel, or whose failure closed it. Otherwise one of `OF_PROCESS`, or `nothing`.
"""
function _process_inside(@nospecialize(x))
    x isa AbstractArray && isremote(x) && return nothing        # only its elements are saved
    found = Ref{Any}(nothing)
    _anyinside(x) do v
        v isa Union{Task,OF_PROCESS} && (found[] = v isa Task ? Task : typeof(v))
        return v isa Task
    end
    return found[]
end

"What to write to a file for `x`: `x` itself, unless it is an array whose elements are elsewhere."
tosave(@nospecialize(x)) = x isa AbstractArray ? hostcopy(x) : x

"Write `vars`; if one can't be written, stop and return its position and the error."
function _try_write_jld2(file, vars)
    JLD2.jldopen(file, "w") do io
        # With one session for all, variables that share an array still do when loaded.
        session = JLD2.JLDWriteSession()
        for (k, (name, v)) in enumerate(vars)
            try
                write(io, String(name), tosave(v), session)
            catch err
                _log_error("Can't save a variable", err; name)
                return k, err
            end
        end
        return nothing
    end
end

jld2_names(file::AbstractString) = JLD2.jldopen(io -> collect(String, keys(io)), file, "r")

"""
    read_jld2(file, only = nothing) -> (; vars, skipped, packages, missing_packages)

The variables in a JLD2 file, as name => value: all, or those named in `only`. A group in the
file becomes a dictionary.

JLD2 finds the types of the values only in packages that are loaded. So the packages of this
environment that the file needs are loaded first: `packages` has their names, and
`missing_packages` those of others that couldn't be.
"""
function read_jld2(file::AbstractString, only = nothing)
    # Before any value is read: reading one with made-up types can be slow, or overflow the stack.
    packages = filter!(_load_package, _packages_jld2(file))
    # The packages' methods are visible only in the latest world.
    result, needed = Base.invokelatest(_read_jld2, file, only)
    # The names of some can't be read before others are loaded.
    more = filter(_load_package, needed)
    if !isempty(more)
        packages = sort!(union(packages, more))
        result, needed = Base.invokelatest(_read_jld2, file, only)
    end
    missing_packages = needed
    return (; result..., packages, missing_packages)
end

"""
Add the package of the type that JLD2 calls `path` to `needed`, unless it is loaded. Returns whether
it was added.
"""
function _note_package!(needed::Set{String}, path)
    # The path starts with the package, except for the likes of `Tuple`, which have no module.
    root = String(first(eachsplit(path, '.')))
    (root == path || root == "Main" || _isloaded(root)) && return false
    push!(needed, root)
    return true
end

"The packages that the types in a file need and that aren't loaded, without reading any values."
function _packages_jld2(file)
    needed = Set{String}()
    # Only the names matter, so JLD2 needn't make up types for those that are missing.
    typemap = (io, path, params) -> _note_package!(needed, path) ? Any : JLD2.default_typemap(io, path, params)
    _quietly() do
        JLD2.jldopen(file, "r"; typemap) do io
            haskey(io, "_types") || return
            types = io["_types"]
            for k in keys(types)
                try
                    JLD2.load_attributes(types, k)     # one is the name of the type
                catch
                    # The values that need it are skipped, with the reason, when they are read.
                end
            end
        end
    end
    return sort!(collect(needed))
end

function _read_jld2(file, only)
    vars = Pair{Symbol,Any}[]
    skipped = Dict{String,Any}[]
    needed = Set{String}()
    # JLD2 calls this for each type in the file.
    function typemap(io, path, params)
        # `write_jld2` leaves tasks out, but other files can have them, and one that is loaded crashes Julia.
        # Only making a task is an error: with `TYPE_AS_DATA`, this is just a parameter, as in `Vector{Task}`.
        path == "Core.Task" && !JLD2.TYPE_AS_DATA[] && error("it has a task inside, which can't be loaded")
        _note_package!(needed, path)
        return JLD2.default_typemap(io, path, params)
    end
    _quietly() do
        JLD2.jldopen(file, "r"; typemap) do io
            for name in keys(io)
                only === nothing || name in only || continue
                try
                    v = _ungroup(io[name])
                    _afterload_all!(v)
                    push!(vars, Symbol(name) => v)
                catch err
                    _log_error("Can't load a variable", err; name)
                    push!(skipped, _skipped(name, _reason(err)))
                end
            end
        end
    end
    return (; vars, skipped), sort!(collect(needed))
end

_isloaded(package::String) = any(m -> String(nameof(m)) == package, Base.loaded_modules_array())

function _load_package(name::String)
    _isloaded(name) && return true        # another one has loaded it
    id = @something Base.identify_package(name) _indirect_package(name) return false
    return try
        Base.require(id)
        true
    catch err
        @debug "VariableExplorer: can't load a package" name exception = (err, catch_backtrace())
        false
    end
end

"""
The package `name` that others in the environment depend on, such as Makie if CairoMakie was added.
`nothing` if there is none, or several of that name.
"""
function _indirect_package(name::String)
    for env in Base.load_path()
        ids = try
            project = isdir(env) ? joinpath(env, "Project.toml") : env
            manifest = Base.project_file_manifest_path(project)
            manifest === nothing && continue
            entries = get(get(Base.parsed_toml(manifest), "deps", Dict()), name, [])
            [Base.PkgId(Base.UUID(e["uuid"]), name) for e in entries]
        catch err
            @debug "VariableExplorer: can't read a manifest" env exception = (err, catch_backtrace())
            continue
        end
        length(ids) == 1 && return only(ids)
    end
    return nothing
end

_ungroup(@nospecialize(x)) = x
_ungroup(g::JLD2.Group) = Dict{String,Any}(k => _ungroup(g[k]) for k in keys(g))

"Whether JLD2 made up a type for `x`, or a value inside it, as its own type isn't defined."
function _isrebuilt(@nospecialize(x))
    types = IdDict{Any,Bool}()
    return _anyinside(x) do v
        T = typeof(v)
        return get!(() -> occursin("JLD2.Reconstructed", string(T)), types, T)
    end
end

"""
    afterload!(v)

Called for each value in a loaded file, also those inside others, to drop what is of no use in
another process than the one that saved it. The extensions in `ext` add methods.
"""
afterload!(@nospecialize(v)) = nothing

# What a file, stream or socket refers to was of the process that saved it. Closing one that was loaded, or writing to
# it, can crash Julia, or change another file that has the same number now. So they are made as after `close`.
const CLOSED_FILE = let io = open(@__FILE__)
    close(io)
    copy(io.ios)
end
function afterload!(io::IOStream)
    io.ios = copy(CLOSED_FILE)
    io.handle = pointer(io.ios)
    return nothing
end
afterload!(io::Base.Filesystem.File) = (io.open = false; io.handle = Base.INVALID_OS_HANDLE; nothing)
afterload!(io::Union{Base.LibuvStream,Base.LibuvServer}) = (io.handle = C_NULL; io.status = Base.StatusClosed; nothing)
afterload!(t::Union{Timer,Base.AsyncCondition}) = (close(t); nothing)      # their handle is null, as of a closed one

_afterload_all!(@nospecialize(x)) = (_anyinside(v -> (afterload!(v); false), x); nothing)

"""
    loadhint(v) -> Union{Nothing,String}

What is still needed to display the value `v` of a loaded file, to follow "To display `v`, ", or
`nothing`. The extensions in `ext` add methods.
"""
loadhint(@nospecialize(v)) = nothing

"The hints for variables, given as name => value, or for values inside them: a sentence for each hint."
function _loadhints(vars)
    names = Dict{String,Vector{String}}()
    for (name, x) in vars
        _anyinside(x) do v
            hint = loadhint(v)
            hint === nothing && return false
            push!(get!(Vector{String}, names, hint), String(name))
            return true
        end
    end
    return sort!(["To display $(join(sort!(n), ", ", " and ")), $hint." for (hint, n) in names])
end

"Whether `f` is `true` for `x` or a value inside it. It stops at the first one."
function _anyinside(f, @nospecialize(x))
    left = Any[x]
    seen = Base.IdSet{Any}()
    while !isempty(left)
        v = pop!(left)
        # Before `f`, so that it is called once.
        if ismutable(v)
            v in seen && continue
            push!(seen, v)
        end
        f(v) && return true
        _isleaf(typeof(v)) && continue
        if v isa Union{Array,GenericMemory}
            _isleaf(eltype(v)) && continue
            for i in eachindex(v)
                isassigned(v, i) && push!(left, v[i])
            end
        else
            for i in 1:nfields(v)
                isdefined(v, i) && push!(left, getfield(v, i))
            end
        end
    end
    return false
end

# Types of values that have no other value inside whose type could be made up.
_isleaf(@nospecialize(T)) = T isa Union ? all(_isleaf, Base.uniontypes(T)) :
    isbitstype(T) || T <: Union{AbstractString,Symbol,Number,Module,Type}

"""
    assign_variables!(mod, vars) -> (; loaded, skipped)

Set each variable in `mod`, as `name = value` in the REPL would.
"""
function assign_variables!(mod::Module, vars)
    loaded = String[]
    skipped = Dict{String,Any}[]
    for (name, v) in vars
        try
            Core.eval(mod, Expr(:(=), name, QuoteNode(v)))
            push!(loaded, String(name))
        catch err
            _log_error("Can't set a variable", err; name)
            push!(skipped, _skipped(name, isconst(mod, name) ? "it is a constant" : _reason(err)))
        end
    end
    return (; loaded, skipped)
end

# ---------------------------------------------------------------------------
# Requests of the window
#
#   POST /save?scope=…          writes the variables whose names are in the body, a JSON list, or all
#                               that are listed if it is empty, to a temporary file, and replies
#                               with its `id`
#   GET  /saved?id=…            downloads that file, once
#   POST /load?replace=…        loads the file that is the body of the request. If that would
#                               replace variables, it is refused with their names unless
#                               `replace` is 1.
#   POST /fix                   reads the variables that have made-up types again

_respond_json(stream, status, data) = _respond(stream, status, _json(data); contenttype = "application/json")

function _respond_error(stream, err)
    _log_error("Saving or loading failed", err)
    status = err isa VariableGone ? 404 : err isa Busy ? 503 : err isa EditError ? 403 : 400
    return _respond_json(stream, status, Dict("error" => _truncate(sprint(showerror, err), 2000)))
end

function serve_save(srv::ExplorerServer, stream, query)
    local reply
    try
        scoped = _scoped(srv, query)
        body = String(read(stream))
        names = isempty(body) ? nothing : String[n for n in JSON.parse(body)]
        reply = with_values(() -> save_variables(srv, scoped, names), scoped; timeout = Inf)
    catch err
        return _respond_error(stream, err)
    end
    return _respond_json(stream, 200, reply)
end

"Write the variables of `scoped` called `names`, or all if it is `nothing`, to a temporary file, for `srv` to serve."
function save_variables(srv::ExplorerServer, scoped::ExplorerServer, names)
    t = scoped.tracker
    vars = if names === nothing
        current_variables(t.mod, t.shown)
    else
        map(names) do name
            found = lookup(t, name)
            found === nothing && throw(VariableGone(name))
            Symbol(name) => something(found)
        end
    end
    file = joinpath(mktempdir(; prefix = "VariableExplorer_"), "variables.jld2")
    result = try
        write_jld2(file, vars)
    catch
        _discard(file)
        rethrow()
    end
    if isempty(result.saved)
        _discard(file)
        why = isempty(result.skipped) ? "there are no variables to save" :
            join(("`$(s["name"])`: $(s["reason"])" for s in result.skipped), "\n")
        throw(ArgumentError("Nothing was saved: $why"))
    end
    id = Random.randstring(Random.RandomDevice(), 16)
    # A file that was never downloaded isn't wanted any more.
    old = @lock srv.lock (was = srv.saved; srv.saved = (id, file); was)
    old === nothing || _discard(old[2])
    title = names !== nothing && length(names) == 1 ? only(names) : "variables"
    return Dict{String,Any}("id" => id, "filename" => export_filename(title, nothing; ext = ".jld2"), "dir" => pwd(),
        "saved" => result.saved, "skipped" => result.skipped, "warnings" => result.warnings)
end

_discard(file) = try
    rm(dirname(file); recursive = true, force = true)
catch
    # Still being read, on Windows. Julia removes it when it exits.
end

function serve_saved(srv::ExplorerServer, stream, query)
    file = @lock srv.lock begin
        s = srv.saved
        s !== nothing && s[1] == get(query, "id", "") ? (srv.saved = nothing; s[2]) : nothing
    end
    file === nothing && return _respond(stream, 404, "This file was downloaded already. Save again.")
    try
        _start_download(stream, get(query, "filename", "variables.jld2"), "application/octet-stream")
        open(io -> _copy(io, stream), file)
    finally
        _discard(file)
    end
    return
end

"Copy all of `from` to `to`, a megabyte at a time."
function _copy(from, to)
    buf = Vector{UInt8}(undef, 1 << 20)
    while !eof(from)
        n = readbytes!(from, buf, length(buf))
        n > 0 && write(to, buf[1:n])
    end
    return
end

function serve_load(srv::ExplorerServer, stream, query)
    status = 200
    local reply
    try
        _check_writable(srv)
        reply = mktempdir(; prefix = "VariableExplorer_") do dir
            file = joinpath(dir, "upload.jld2")
            open(io -> _copy(stream, io), file, "w")
            # Also as packages that this loads may set themselves up for the thread they load on.
            with_values(() -> load_variables!(srv, file; replace = get(query, "replace", "") == "1", keep = true), srv; timeout = Inf)
        end
        haskey(reply, "existing") && (status = 409)
    catch err
        return _respond_error(stream, err)
    end
    return _respond_json(stream, status, reply)
end

"""
Load the variables of a JLD2 file. Unless `replace`, nothing is loaded if some exist already:
the reply then has their names, as `existing`. With `keep`, the file is moved to a folder of its
own if some variables have made-up types, for `fix_variables!`.
"""
function load_variables!(srv::ExplorerServer, file; replace::Bool = false, keep::Bool = false)
    mod = srv.tracker.mod
    names = try
        jld2_names(file)
    catch
        throw(ArgumentError("This isn't a JLD2 file, or it is damaged."))
    end
    isempty(names) && throw(ArgumentError("There are no variables in this file."))
    if !replace
        existing = filter(n -> isdefinedglobal(mod, Symbol(n)), names)
        isempty(existing) || return Dict{String,Any}("existing" => existing)
    end
    (; vars, skipped, packages, missing_packages) = read_jld2(file)
    # A command may have started while the file was read.
    _require_idle(srv)
    _check_prompt(srv)
    # Reading the file may have loaded packages, whose methods this function can't see yet.
    result = Base.invokelatest(assign_variables!, mod, vars)
    _rescan(srv)
    values = Dict(vars)
    rebuilt = filter(n -> Base.invokelatest(_isrebuilt, values[Symbol(n)]), result.loaded)
    if keep && !isempty(rebuilt)
        kept = mv(file, joinpath(mktempdir(; prefix = "VariableExplorer_"), "variables.jld2"))
        @lock srv.lock push!(srv.standins, StandIns(kept, Dict{Symbol,Any}(Symbol(n) => values[Symbol(n)] for n in rebuilt)))
        prune_standins!(srv)
        broadcast_message(srv, standins_message(srv))
    end
    return Dict{String,Any}("loaded" => result.loaded, "skipped" => [skipped; result.skipped],
        "packages" => packages, "missing_packages" => missing_packages,
        "rebuilt" => rebuilt,
        "hints" => Base.invokelatest(_loadhints, [Symbol(n) => values[Symbol(n)] for n in result.loaded]))
end

# ---------------------------------------------------------------------------
# Variables that JLD2 made up types for

standin_names(srv::ExplorerServer) = @lock srv.lock sort!(String[String(n) for s in srv.standins for n in keys(s.vars)])

standins_message(srv::ExplorerServer) = Dict{String,Any}("type" => "standins", "names" => standin_names(srv))

"Forget variables that have been set to something else since. Returns whether there were any."
function prune_standins!(srv::ExplorerServer)
    @lock srv.lock begin
        isempty(srv.standins) && return false
        n = sum(s -> length(s.vars), srv.standins)
        for s in srv.standins
            filter!(s.vars) do (name, value)
                now = lookup(srv.tracker, String(name))
                now !== nothing && something(now) === value
            end
            isempty(s.vars) && _discard(s.file)
        end
        filter!(s -> !isempty(s.vars), srv.standins)
        return n != sum(s -> length(s.vars), srv.standins; init = 0)
    end
end

function serve_fix(srv::ExplorerServer, stream, query)
    local reply
    try
        _check_writable(srv)
        reply = with_values(() -> fix_variables!(srv), srv; timeout = Inf)
    catch err
        return _respond_error(stream, err)
    end
    return _respond_json(stream, 200, reply)
end

"""
Read the variables that have made-up types from their files again, as their types may be defined
now. Those for which they aren't stay as they are, and so do variables set since.
"""
function fix_variables!(srv::ExplorerServer)
    prune_standins!(srv)
    fixed, failed, hints = String[], Dict{String,Any}[], String[]
    packages, missing_packages = Set{String}(), Set{String}()
    for s in @lock(srv.lock, copy(srv.standins))
        names = Dict(String(s.saved[n]) => n for n in keys(s.vars))     # in the file => now
        r = read_jld2(s.file, Set(keys(names)))
        union!(packages, r.packages)
        union!(missing_packages, r.missing_packages)
        append!(failed, [merge(d, Dict{String,Any}("name" => String(get(names, d["name"], d["name"])))) for d in r.skipped])
        # A command may have started, or set a variable, while the file was read.
        _require_idle(srv)
        _check_prompt(srv)
        prune_standins!(srv)
        vars = [names[String(n)] => v for (n, v) in r.vars]
        filter!(((n, v),) -> haskey(s.vars, n) && !Base.invokelatest(_isrebuilt, v), vars)
        result = Base.invokelatest(assign_variables!, srv.tracker.mod, vars)
        append!(fixed, result.loaded)
        append!(hints, Base.invokelatest(_loadhints, filter(((n, _),) -> String(n) in result.loaded, vars)))
        append!(failed, result.skipped)
    end
    _rescan(srv)
    if prune_standins!(srv) || !isempty(fixed)
        broadcast_message(srv, standins_message(srv))
    end
    return Dict{String,Any}("fixed" => sort!(fixed), "left" => standin_names(srv), "skipped" => failed, "hints" => hints,
        "packages" => sort!(collect(packages)), "missing_packages" => sort!(collect(missing_packages)))
end
