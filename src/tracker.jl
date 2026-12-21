# Finds variables that were added, changed or removed in a module.
#
# Two things trigger a scan:
#   * A REPL hook. Each command gets a call prepended that starts a watcher; when the
#     REPL is idle again the watcher asks for a full scan, which also recomputes every
#     preview so that in-place edits such as `v[1] = 99` show up.
#   * A timer, every `poll_interval` seconds, that catches what the hook can't see:
#     commands that threw before the watcher saw them finish, `@async` tasks, and code
#     run outside the REPL. It compares only identity and size, so it is cheap.

mutable struct VarEntry
    fingerprint::Any
    info::Dict{String,Any}
end

mutable struct Tracker
    mod::Module
    lock::ReentrantLock          # guards `vars` and `nextversion`
    scanlock::ReentrantLock      # one scan at a time
    vars::Dict{Symbol,VarEntry}
    nextversion::Int
    commands::Int                # REPL commands seen
    requests::Channel{Symbol}
    onchange::Any                # (added, changed, removed, command::Bool) -> nothing
    isactive::Any                # () -> Bool: skip work when nobody is watching
    timer::Union{Nothing,Timer}
    task::Union{Nothing,Task}
    hook::Any
    watching::Threads.Atomic{Bool}
end

function Tracker(mod::Module; onchange = (args...) -> nothing, isactive = () -> true)
    return Tracker(mod, ReentrantLock(), ReentrantLock(), Dict{Symbol,VarEntry}(), 1, 0,
        Channel{Symbol}(64), onchange, isactive, nothing, nothing, nothing, Threads.Atomic{Bool}(false))
end

function fingerprint(@nospecialize(x))
    shape = if x isa AbstractArray
        size(x)
    elseif x isa Union{AbstractDict,AbstractSet}
        length(x)
    else
        nothing
    end
    return (objectid(x), typeof(x), shape)
end

function _varinfo(name::Symbol, @nospecialize(x), version::Int)
    return Dict{String,Any}(
        "name" => String(name),
        "type" => typestring(x),
        "size" => sizestring(x),
        "preview" => preview(x),
        "kind" => string(viewkind(x)),
        "version" => version,
    )
end

_sameinfo(a, b) = a["type"] == b["type"] && a["size"] == b["size"] && a["preview"] == b["preview"] && a["kind"] == b["kind"]

"""
The variables of `mod` that the explorer shows, as name => value.

Since Julia 1.12 a global is only visible from code running in a world at least as new
as the global, and long-running tasks stay in the world they started in, so this always
looks in the latest world.
"""
current_variables(mod::Module) = Base.invokelatest(_current_variables, mod)

function _current_variables(mod::Module)
    out = Pair{Symbol,Any}[]
    for n in names(mod; all = true, imported = false)
        isdefinedglobal(mod, n) || continue
        v = try
            getglobal(mod, n)
        catch
            continue
        end
        showvariable(n, v) || continue
        push!(out, n => v)
    end
    return out
end

"""
    scan!(t::Tracker; full=false)

Compare `t.mod` with what was seen last time and report the differences to
`t.onchange`. A full scan also recomputes every preview, which catches in-place edits.
"""
function scan!(t::Tracker; full::Bool = false, command::Bool = false)
    @lock t.scanlock begin
        current = current_variables(t.mod)
        added = Dict{String,Any}[]
        changed = Dict{String,Any}[]
        removed = String[]
        @lock t.lock begin
            seen = Set{Symbol}()
            for (n, v) in current
                push!(seen, n)
                fp = fingerprint(v)
                entry = get(t.vars, n, nothing)
                if entry === nothing
                    info = _varinfo(n, v, t.nextversion)
                    t.nextversion += 1
                    t.vars[n] = VarEntry(fp, info)
                    push!(added, info)
                elseif full || entry.fingerprint != fp
                    info = _varinfo(n, v, entry.info["version"])
                    if entry.fingerprint != fp || !_sameinfo(info, entry.info)
                        info["version"] = t.nextversion
                        t.nextversion += 1
                        entry.info = info
                        push!(changed, info)
                    end
                    entry.fingerprint = fp
                end
            end
            for n in collect(keys(t.vars))
                if !(n in seen)
                    delete!(t.vars, n)
                    push!(removed, String(n))
                end
            end
            command && (t.commands += 1)
        end
        if command || !isempty(added) || !isempty(changed) || !isempty(removed)
            try
                Base.invokelatest(t.onchange, added, changed, removed, command)
            catch err
                @debug "VariableExplorer: failed to send an update" exception = (err, catch_backtrace())
            end
        end
        return (; added, changed, removed)
    end
end

"All tracked variables, sorted by name."
function snapshot(t::Tracker)
    infos = @lock t.lock [copy(e.info) for e in values(t.vars)]
    sort!(infos; by = i -> lowercase(i["name"]))
    return infos
end

"The current value of a tracked variable, or `nothing` if it is gone."
lookup(t::Tracker, name::AbstractString) = Base.invokelatest(_lookup, t, name)

function _lookup(t::Tracker, name::AbstractString)
    s = Symbol(name)
    isdefinedglobal(t.mod, s) || return nothing
    v = getglobal(t.mod, s)
    showvariable(s, v) || return nothing
    return Some(v)
end

function version_of(t::Tracker, name::AbstractString)
    @lock t.lock begin
        e = get(t.vars, Symbol(name), nothing)
        return e === nothing ? 0 : e.info["version"]
    end
end

# ---------------------------------------------------------------------------
# REPL hook

_repl_backend() = isdefined(Base, :active_repl_backend) ? Base.active_repl_backend : nothing

"""
Whether the REPL is waiting for input. `in_eval` alone isn't enough: the REPL leaves it
set when a command throws, so also check whether the backend is waiting for the next
command.
"""
function repl_idle(backend = _repl_backend())
    backend === nothing && return true
    try
        backend.in_eval || return true
        return !isempty(backend.repl_channel.cond_take.waitq)
    catch
        return true
    end
end

function request_scan(t::Tracker, kind::Symbol)
    isopen(t.requests) || return
    # Never block: if a scan is already queued it will see the same state.
    if !isready(t.requests) || kind !== :poll
        try
            put!(t.requests, kind)
        catch
        end
    end
    return
end

# Called at the start of every REPL command (the hook prepends a call to it).
function _command_started(t::Tracker)
    Threads.atomic_cas!(t.watching, false, true) && return nothing  # a watcher is already running
    backend = _repl_backend()
    Threads.@spawn :interactive begin
        try
            sleep(0.002)
            while !repl_idle(backend)
                sleep(0.005)
            end
        finally
            t.watching[] = false
        end
        request_scan(t, :command)
    end
    return nothing
end

function _make_hook(t::Tracker)
    return function variable_explorer_hook(ast)
        return Expr(:toplevel, Expr(:call, _command_started, t), ast)
    end
end

function install_hook!(t::Tracker)
    t.hook === nothing || return
    t.hook = _make_hook(t)
    backend = _repl_backend()
    if backend !== nothing
        push!(backend.ast_transforms, t.hook)
    else
        # No REPL yet (for example when called from startup.jl): the REPL copies this
        # list when it starts.
        push!(REPL.repl_ast_transforms, t.hook)
    end
    return
end

function remove_hook!(t::Tracker)
    t.hook === nothing && return
    backend = _repl_backend()
    backend !== nothing && filter!(h -> h !== t.hook, backend.ast_transforms)
    filter!(h -> h !== t.hook, REPL.repl_ast_transforms)
    t.hook = nothing
    return
end

# ---------------------------------------------------------------------------
# Running

function start!(t::Tracker; poll_interval::Real = 0.5)
    t.task === nothing || return t
    t.task = Threads.@spawn :interactive _scanloop(t)
    Base.errormonitor(t.task)
    if poll_interval > 0
        t.timer = Timer(poll_interval; interval = poll_interval) do _
            request_scan(t, :poll)
        end
    end
    install_hook!(t)
    return t
end

function _scanloop(t::Tracker)
    for kind in t.requests
        # Merge whatever else is queued into this scan.
        while isready(t.requests)
            k = take!(t.requests)
            kind = (kind === :command || k === :command) ? :command : (kind === :full || k === :full) ? :full : :poll
        end
        Base.invokelatest(t.isactive) || continue
        # Reading values while a command changes them is unsafe for some types, so a
        # timed scan waits until the REPL is idle.
        kind === :poll && !repl_idle() && continue
        try
            # This loop runs in the world it started in, which can't see globals defined
            # later, so each scan runs in the latest world.
            Base.invokelatest(scan!, t; full = kind !== :poll, command = kind === :command)
        catch err
            @debug "VariableExplorer: scan failed" exception = (err, catch_backtrace())
        end
    end
end

function stop!(t::Tracker)
    remove_hook!(t)
    t.timer === nothing || close(t.timer)
    t.timer = nothing
    close(t.requests)
    t.task = nothing
    return
end
