# Saving variables to a JLD2 file and loading them back.
#
# Like exports, files travel over HTTP: the window downloads a file that Julia wrote to a
# temporary folder, and uploads the one to load. So the page never names a path on disk, and
# saving and loading work the same in a browser.

# These would be written without an error, but are of no use, or unsafe, once loaded.
const UNSAVEABLE = Union{Task,Ptr,Timer,IOStream,Base.LibuvStream,Base.AbstractLock}

_quietly(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())

_reason(err) = _truncate(String(first(eachsplit(sprint(showerror, err), '\n'))), 200)

_skipped(name, reason) = Dict{String,Any}("name" => String(name), "reason" => reason)

"""
    write_jld2(file, vars) -> (; saved, skipped)

Write `vars`, a list of name => value, to a JLD2 file. A variable that can't be written is
left out, and is in `skipped` with the reason. GPU and distributed arrays are written as an
ordinary `Array`.
"""
function write_jld2(file::AbstractString, vars)
    skipped = Dict{String,Any}[]
    left = Pair{Symbol,Any}[]
    for (name, v) in vars
        if v isa UNSAVEABLE
            push!(skipped, _skipped(name, "a $(nameof(typeof(v))) can't be saved"))
        elseif occursin('/', String(name))
            push!(skipped, _skipped(name, "names with a slash can't be saved"))
        else
            push!(left, name => v)
        end
    end
    # A write that fails leaves a partial entry in the file, so start again without it.
    while true
        bad = _quietly(() -> _try_write_jld2(file, left))
        bad === nothing && return (; saved = String[String(first(p)) for p in left], skipped)
        k, err = bad
        push!(skipped, _skipped(first(left[k]), _reason(err)))
        deleteat!(left, k)
    end
end

"Write `vars`; if one can't be written, stop and return its position and the error."
function _try_write_jld2(file, vars)
    JLD2.jldopen(file, "w") do io
        # With one session for all, variables that share an array still do when loaded.
        session = JLD2.JLDWriteSession()
        for (k, (name, v)) in enumerate(vars)
            try
                write(io, String(name), v isa AbstractArray ? hostcopy(v) : v, session)
            catch err
                return k, err
            end
        end
        return nothing
    end
end

jld2_names(file::AbstractString) = JLD2.jldopen(io -> collect(String, keys(io)), file, "r")

"""
    read_jld2(file) -> (; vars, skipped, packages, missing_packages)

The variables in a JLD2 file, as name => value. A group in the file becomes a dictionary.

JLD2 finds the types of the values only in packages that are loaded. So the packages of this
environment that the file needs are loaded first: `packages` has their names, and
`missing_packages` those of others that couldn't be.
"""
function read_jld2(file::AbstractString)
    result, needed = _read_jld2(file)
    packages, missing_packages = String[], String[]
    for name in needed
        push!(_load_package(name) ? packages : missing_packages, name)
    end
    # The packages' methods are visible only in the latest world.
    isempty(packages) || (result = first(Base.invokelatest(_read_jld2, file)))
    return (; result..., packages, missing_packages)
end

function _read_jld2(file)
    vars = Pair{Symbol,Any}[]
    skipped = Dict{String,Any}[]
    needed = Set{String}()
    # JLD2 calls this for each type in the file, whose name starts with that of its package.
    typemap = function (io, path, params)
        root = String(first(eachsplit(path, '.')))
        root == "Main" || _isloaded(root) || push!(needed, root)
        return JLD2.default_typemap(io, path, params)
    end
    _quietly() do
        JLD2.jldopen(file, "r"; typemap) do io
            for name in keys(io)
                try
                    push!(vars, Symbol(name) => _ungroup(io[name]))
                catch err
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
    id = Base.identify_package(name)
    id === nothing && return false
    return try
        Base.require(id)
        true
    catch err
        @debug "VariableExplorer: can't load a package" name exception = (err, catch_backtrace())
        false
    end
end

_ungroup(@nospecialize(x)) = x
_ungroup(g::JLD2.Group) = Dict{String,Any}(k => _ungroup(g[k]) for k in keys(g))

# JLD2 makes up a type for a value whose own type isn't defined.
_isrebuilt(@nospecialize(x)) = occursin("JLD2.Reconstructed", string(typeof(x)))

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
            push!(skipped, _skipped(name, isconst(mod, name) ? "it is a constant" : _reason(err)))
        end
    end
    return (; loaded, skipped)
end

# ---------------------------------------------------------------------------
# Requests of the window
#
#   POST /save?name=…&scope=…   writes one variable, or without `name` all that are listed, to a
#                               temporary file, and replies with its `id`
#   GET  /saved?id=…            downloads that file, once
#   POST /load?replace=…        loads the file that is the body of the request. If that would
#                               replace variables, it is refused with their names unless
#                               `replace` is 1.

_respond_json(stream, status, data) = _respond(stream, status, _json(data); contenttype = "application/json")

function _respond_error(stream, err)
    status = err isa VariableGone ? 404 : err isa Busy ? 503 : err isa EditError ? 403 : 400
    return _respond_json(stream, status, Dict("error" => _truncate(sprint(showerror, err), 2000)))
end

function serve_save(srv::ExplorerServer, stream, query)
    local reply
    try
        scoped = _scoped(srv, query)
        _require_idle(scoped)
        reply = save_variables(srv, scoped, get(query, "name", nothing))
    catch err
        return _respond_error(stream, err)
    end
    return _respond_json(stream, 200, reply)
end

"Write variables of `scoped` to a temporary file, for `srv` to serve."
function save_variables(srv::ExplorerServer, scoped::ExplorerServer, name)
    t = scoped.tracker
    vars = if name === nothing
        current_variables(t.mod, t.shown)
    else
        found = lookup(t, name)
        found === nothing && throw(VariableGone(name))
        [Symbol(name) => something(found)]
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
    title = name === nothing ? "variables" : name
    return Dict{String,Any}("id" => id, "filename" => export_filename(title, nothing; ext = ".jld2"), "dir" => pwd(),
        "saved" => result.saved, "skipped" => result.skipped)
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
    status, reply = 200, nothing
    try
        srv.readonly && throw(EditError("the explorer is read-only"))
        reply = mktempdir(; prefix = "VariableExplorer_") do dir
            file = joinpath(dir, "upload.jld2")
            open(io -> _copy(stream, io), file, "w")
            _require_idle(srv)
            load_variables!(srv, file; replace = get(query, "replace", "") == "1")
        end
        haskey(reply, "existing") && (status = 409)
    catch err
        return _respond_error(stream, err)
    end
    return _respond_json(stream, status, reply)
end

"""
Load the variables of a JLD2 file. Unless `replace`, nothing is loaded if some exist already:
the reply then has their names, as `existing`.
"""
function load_variables!(srv::ExplorerServer, file; replace::Bool = false)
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
    result = assign_variables!(mod, vars)
    _rescan(srv)
    values = Dict(vars)
    return Dict{String,Any}("loaded" => result.loaded, "skipped" => [skipped; result.skipped],
        "packages" => packages, "missing_packages" => missing_packages,
        "rebuilt" => filter(n -> _isrebuilt(values[Symbol(n)]), result.loaded))
end
