# Finds variables that were added, changed or removed in a module.
#
# Two things trigger a scan:
#   * A REPL hook. It is called before each command and signals a watcher task; when the
#     REPL is idle again the watcher asks for a full scan, which also recomputes every
#     preview so that in-place edits such as `v[1] = 99` show up.
#   * A timer, every `poll_interval` seconds, that catches what the hook can't see:
#     commands that threw before the watcher saw them finish, `@async` tasks, and code
#     run outside the REPL. It compares only identity and size, so it is cheap.
#
# A command can wait for input itself, as a terminal menu does. It is paused then, so values can be
# read, and each key that is pressed counts as a command. They can't be edited (see `prompting`).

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
    isidle::Any                  # () -> Bool: whether values can be read safely
    isprompt::Any                # () -> Bool: whether that is only as a command waits for input
    timer::Union{Nothing,Timer}
    tasks::Vector{Task}
    hook::Any
    started::Channel{Nothing}    # the hook puts a value in when a command starts
    shown::Any                   # (name, value) -> Bool: which variables to track
    sync::Any                    # (kind) -> Bool: called before each scan (see `sync!`)
    plutorun::Any                # the last run of a Pluto notebook that was seen
    refreshed::Float64           # when the last complete full scan began, or 0. Guarded by `lock`
    onstart::Any                 # () -> nothing: called right before each REPL command (see `_command_started`)
end

function Tracker(mod::Module; onchange = (args...) -> nothing, isactive = () -> true, isidle = julia_idle,
        isprompt = isidle === julia_idle ? at_prompt : () -> false, shown = (name, value) -> true)
    return Tracker(mod, ReentrantLock(), ReentrantLock(), Dict{Symbol,VarEntry}(), 1, 0,
        Channel{Symbol}(64), onchange, isactive, isidle, isprompt, nothing, Task[], nothing, Channel{Nothing}(1), shown, kind -> false, nothing, 0.0, () -> nothing)
end

"""
    heldvalue(x)

The value that `x` holds and that can be replaced by another, as in an `Observable`, or `x` itself if it isn't such a
container. A timed scan then notices when it is replaced. What is inside can't be edited through `x`.
"""
heldvalue(@nospecialize(x)) = x

function fingerprint(@nospecialize(x))
    held = _orusual(heldvalue, Any, x)
    fp = _fingerprint(x)
    return held === x ? fp : (fp, _fingerprint(held))
end

# The timed scans call this often, also while the user types, so a size that is slow to find out is left out.
function _fingerprint(@nospecialize(x))
    shape = nothing
    if x isa Union{AbstractArray,AbstractDict,AbstractSet,Channel} && slowlevel(x) < 2
        timed = @timed try
            x isa AbstractArray ? size(x) : x isa Channel ? _channelmark(x) : length(x)
        catch
            nothing
        end
        shape = timed.value
        _owntime(timed) > SLOW_PREVIEW && mark_slow!(x, 2, _owntime(timed) > VERY_SLOW_PREVIEW)
    end
    return (objectid(x), typeof(x), shape)
end

# A type can give anything as its size. `==` isn't `true` or `false` for `missing`, and may throw for others.
_samefingerprint(@nospecialize(a), @nospecialize(b)) = try
    isequal(a, b)::Bool
catch
    a === b
end

"""
What the list shows of `x`, or `nothing` if a command has started. If working it out takes too
long, the list goes on without the preview.
"""
function _scaninfo(t::Tracker, @nospecialize(x))
    partial = Ref{Any}(nothing)
    late = Threads.Atomic{Bool}(false)
    try
        return on_main_thread(PREVIEW_TIMEOUT; isidle = t.isidle) do
            info = listinfo(x; partial)
            # It wasn't slow after all, as when most of the time went into compiling.
            late[] && slowlevel(x) == 0 && request_scan(t, :full)
            info
        end
    catch err
        err isa Busy && return nothing
        err isa InterruptException && rethrow()
        if !(err isa TookTooLong)
            # One value must not keep the others from being listed.
            @debug "VariableExplorer: can't describe a value" exception = (err, catch_backtrace())
            return _typeinfo(x)
        end
        info = partial[]
        mark_slow!(x, info === nothing ? 2 : 1)
        late[] = true
        return info === nothing ? _typeinfo(x) : copy(info)
    end
end

_sameinfo(a, b) = a["type"] == b["type"] && a["size"] == b["size"] && a["preview"] == b["preview"] && a["kind"] == b["kind"] &&
    a["declared"] == b["declared"]

"The type that the global `name` is declared to have, as by `name::Int = 1`, or `Any`."
declaredtype(mod::Module, name::Symbol) = Core.get_binding_type(mod, name)

"What the list adds to the type of the variable `name`: `const`, a declared type such as `::Int64`, or nothing."
function declaration(mod::Module, name::Symbol)
    return try
        isconst(mod, name) && return "const"
        T = declaredtype(mod, name)
        T === Any ? "" : "::" * _typetext(T)
    catch
        ""
    end
end

"""
The variables of `mod` that the explorer shows, as name => value.

Since Julia 1.12 a global is only visible from code running in a world at least as new
as the global, and long-running tasks stay in the world they started in, so this always
looks in the latest world.
"""
current_variables(mod::Module, shown = (name, value) -> true) = Base.invokelatest(_current_variables, mod, shown)

function _current_variables(mod::Module, shown)
    out = Pair{Symbol,Any}[]
    # Pluto imports a notebook's variables from the modules of earlier runs.
    workspace = _isworkspace(mod)
    for n in names(mod; all = true, imported = workspace)
        isdefinedglobal(mod, n) || continue
        workspace && !_isworkspace(Base.binding_module(mod, n)) && continue
        v = try
            getglobal(mod, n)
        catch
            continue
        end
        _isshown(n, v) && shown(n, v) || continue
        push!(out, n => v)
    end
    return out
end

# A `showvariable` method that throws must not hide the other variables.
_isshown(name::Symbol, @nospecialize(x)) = try
    showvariable(name, x)::Bool
catch
    true
end

"How long to wait, in seconds, for the names, identities and sizes of all variables."
const LISTING_TIMEOUT = 10.0

"""
    scan!(t::Tracker; full=false)

Compare `t.mod` with what was seen last time and report the differences to
`t.onchange`. A full scan also recomputes every preview, which catches in-place edits.

Each variable is read in a job of its own on the first thread, so that a command doesn't have to wait
for all of them. If one starts meanwhile, the scan ends there and `interrupted` is `true` in what
this returns: the caller must then ask for another one.
"""
function scan!(t::Tracker; full::Bool = false, command::Bool = false)
    @lock t.scanlock begin
        began = time()
        added = Dict{String,Any}[]
        changed = Dict{String,Any}[]
        removed = String[]
        current = try
            on_main_thread(LISTING_TIMEOUT; isidle = t.isidle) do
                Any[(n, v, fingerprint(v)) for (n, v) in current_variables(t.mod, t.shown)]
            end
        catch err
            err isa Union{Busy,TookTooLong} || rethrow()
            err isa Busy || @debug "VariableExplorer: can't list the variables" exception = err
            return (; added, changed, removed, interrupted = err isa Busy)
        end
        interrupted = false
        for (n, v, fp) in current
            entry = @lock t.lock get(t.vars, n, nothing)
            entry === nothing || full || !_samefingerprint(entry.fingerprint, fp) || continue
            info = _scaninfo(t, v)
            if info === nothing
                interrupted = true
                break
            end
            info["name"] = String(n)
            info["declared"] = Base.invokelatest(declaration, t.mod, n)
            # `t.lock` isn't held while a value is read, as requests need it too.
            @lock t.lock begin
                if entry === nothing
                    info["version"] = t.nextversion
                    t.nextversion += 1
                    t.vars[n] = VarEntry(fp, info)
                    push!(added, info)
                else
                    if !_samefingerprint(entry.fingerprint, fp) || !_sameinfo(info, entry.info)
                        info["version"] = t.nextversion
                        t.nextversion += 1
                        entry.info = info
                        push!(changed, info)
                    end
                    entry.fingerprint = fp
                end
            end
        end
        # The scan that follows an interrupted one reports the command.
        command &= !interrupted
        seen = Set{Symbol}(n for (n, _, _) in current)
        @lock t.lock begin
            for n in collect(keys(t.vars))
                if !(n in seen)
                    delete!(t.vars, n)
                    push!(removed, String(n))
                end
            end
            command && (t.commands += 1)
            full && !interrupted && (t.refreshed = began)
        end
        if command || !isempty(added) || !isempty(changed) || !isempty(removed)
            try
                Base.invokelatest(t.onchange, added, changed, removed, command)
            catch err
                err isa InterruptException && rethrow()
                @debug "VariableExplorer: failed to send an update" exception = (err, catch_backtrace())
            end
        end
        return (; added, changed, removed, interrupted)
    end
end

"All tracked variables, sorted by name."
function snapshot(t::Tracker)
    infos = @lock t.lock [copy(e.info) for e in values(t.vars)]
    sort!(infos; by = i -> lowercase(i["name"]))
    return infos
end

"When all values were last read, in milliseconds since 1970 as JavaScript counts, or `nothing`. A timed scan reads only some."
function refreshed_at(t::Tracker)
    at = @lock t.lock t.refreshed
    return at == 0 ? nothing : round(Int, 1000 * at)
end

"The current value of a tracked variable, or `nothing` if it is gone."
lookup(t::Tracker, name::AbstractString) = Base.invokelatest(_lookup, t, name)

function _lookup(t::Tracker, name::AbstractString)
    s = Symbol(name)
    isdefinedglobal(t.mod, s) || return nothing
    v = getglobal(t.mod, s)
    _isshown(s, v) && t.shown(s, v) || return nothing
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
Whether the REPL is waiting for input: its backend waits for the next command. Its field `in_eval` doesn't
tell, as it is already unset while the backend shows a result, and stays set when a command throws.
"""
function repl_idle(backend = _repl_backend())
    backend === nothing && return true
    try
        return !isempty(backend.repl_channel.cond_take.waitq)
    catch
        return true
    end
end

"The task that runs the REPL's commands, once one has run."
const REPL_TASK = Ref{Union{Nothing,Task}}(nothing)

"""
Whether a REPL command is running, but waits for the keyboard, as in `readline` or a menu of
`REPL.TerminalMenus`. It must be the command's own task that waits: if only another one does, such as
one that looks for a key to stop at, the command goes on meanwhile.
"""
function prompting()
    backend, task = _repl_backend(), REPL_TASK[]
    (backend === nothing || task === nothing) && return false
    try
        return backend.in_eval && task.queue !== nothing && task.queue === stdin.cond.waitq
    catch
        return false
    end
end

"If a command waits for the keyboard, wait until something is typed."
function _wait_for_input()
    # A file or `/dev/null` has none, and no command waits for it.
    hasproperty(stdin, :cond) || return
    cond = stdin.cond
    # This only waits beside the command, and reads nothing. What is typed wakes up both, and can't
    # arrive between the check and the wait, as that needs the lock.
    lock(cond)
    try
        prompting() && wait(cond)
    finally
        unlock(cond)
    end
    return
end

"Wait up to `timeout` seconds for the running command to end; `true` if none is running."
wait_idle(t::Tracker, timeout::Real) = t.isidle() || timedwait(t.isidle, timeout; pollint = 0.005) === :ok

function request_scan(t::Tracker, kind::Symbol)
    isopen(t.requests) || return
    # Never block: if a scan is already queued it will see the same state.
    if !isready(t.requests) || kind !== :poll
        try
            @lock t.requests (isfull(t.requests) || put!(t.requests, kind))
        catch
        end
    end
    return
end

# The hook calls this right before every REPL command, in the REPL's own task. So it must not start a
# task: that changes the random numbers of the tasks that the user starts, also after `Random.seed!`.
# Nor may it throw, as the command then wouldn't run.
function _command_started(t::Tracker)
    REPL_TASK[] = current_task()
    try
        t.onstart()
    catch err
        @debug "VariableExplorer: can't prepare for a command" exception = (err, catch_backtrace())
    end
    _signal(t)
    return nothing
end

"Wake up the task that asks for a scan when the command has ended."
function _signal(t::Tracker)
    try
        # If a signal is waiting already, the scan that follows it covers this command too.
        isready(t.started) || put!(t.started, nothing)
    catch
        # The explorer has just been closed.
    end
    return nothing
end

"How long to wait, in seconds, after a key was pressed, as more may follow."
const KEY_DELAY = 0.05

"Ask for a scan after each command, and each time that one waits for input. Runs until the tracker stops."
function _watchloop(t::Tracker)
    for _ in t.started
        sleep(0.002)
        while true
            _wait_while(() -> isopen(t.started) && !repl_idle() && !t.isprompt())
            request_scan(t, :command)
            isopen(t.started) && !repl_idle() || break
            _wait_for_input()
            sleep(KEY_DELAY)
        end
    end
end

# How often to look whether a command has ended, in seconds: often only at first, as most end within moments.
const FIRST_POLL_INTERVAL = 0.005
const FIRST_POLLS = 20
const POLL_INTERVAL = 0.1

"Wait until `busy()` is `false`."
function _wait_while(busy)
    busy() || return
    _poll(busy, FIRST_POLL_INTERVAL, FIRST_POLLS) && _poll(busy, POLL_INTERVAL, typemax(Int))
    return
end

# `@time` and `@allocated` in the user's command count what is allocated here too. Each `sleep` would
# make a new timer, while waiting for one that repeats allocates next to nothing.
"Look every `interval` seconds, at most `n` times, until `busy()` is `false`. Returns whether it still is `true`."
function _poll(busy, interval::Real, n::Int)
    timer = Timer(interval; interval)
    try
        for _ in 1:n
            wait(timer)
            busy() || return false
        end
        return true
    finally
        close(timer)
    end
end

# The command is returned as it was, so that it runs, and its stack traces look, as without the explorer.
function _make_hook(t::Tracker)
    return function variable_explorer_hook(command)
        _command_started(t)
        return command
    end
end

# Since Julia 1.14 a command isn't an `Expr`, and is turned into one and back if there is any function in the
# list for those, which loses where its parts were in the text.
_transforms(backend) = hasproperty(backend, :syntax_transforms) ? backend.syntax_transforms : backend.ast_transforms
_new_transforms() = isdefined(REPL, :repl_syntax_transforms) ? REPL.repl_syntax_transforms : REPL.repl_ast_transforms

function install_hook!(t::Tracker)
    t.hook === nothing || return
    t.hook = _make_hook(t)
    backend = _repl_backend()
    if backend !== nothing
        push!(_transforms(backend), t.hook)
    else
        # No REPL yet (for example when called from startup.jl): the REPL copies this
        # list when it starts.
        push!(_new_transforms(), t.hook)
    end
    return
end

function remove_hook!(t::Tracker)
    t.hook === nothing && return
    backend = _repl_backend()
    backend !== nothing && filter!(h -> h !== t.hook, _transforms(backend))
    filter!(h -> h !== t.hook, _new_transforms())
    t.hook = nothing
    return
end

# ---------------------------------------------------------------------------
# Running

function start!(t::Tracker; poll_interval::Real = 0.5)
    isempty(t.tasks) || return t
    _spawn_loop(_scanloop, t)
    _spawn_loop(_watchloop, t)
    if poll_interval > 0
        timer = t.timer = Timer(poll_interval; interval = poll_interval)
        _spawn_loop(t -> _pollloop(t, timer), t)
    end
    # Last, so that the watcher is there when the first command signals it.
    install_hook!(t)
    # The hook missed the command that called this, which may go on to show a menu.
    repl_idle() || _command_started(t)
    return t
end

"Run `f` in a task on another interactive thread than the first, if there is one (see `_spawn_loop`)."
function spawn_aside(f)
    others = filter(!=(1), Threads.threadpooltids(:interactive))
    isempty(others) && return Threads.@spawn :interactive f()
    task = Task(f)
    task.sticky = true
    ccall(:jl_set_task_tid, Cint, (Any, Cint), task, first(others) - 1)
    schedule(task)
    return task
end

"""
Run `loop(t)` in a task until the tracker stops. If it throws, another task takes over.

Ctrl+C interrupts whichever task Julia's first thread ran last, and that must be the user's command. So
the task stays on another interactive thread if there is one. If not, it can be interrupted instead.
It must then end with that error, because Julia passes it on to the REPL's command only if it does.
"""
function _spawn_loop(loop, t::Tracker; delay::Real = 0)
    function run()
        try
            delay > 0 && sleep(delay)
            loop(t)
        catch err
            isopen(t.requests) || return
            @debug "VariableExplorer: a task ended and starts again" loop exception = (err, catch_backtrace())
            # Not at once, in case it fails each time.
            _spawn_loop(loop, t; delay = 0.1)
            _signal(t)                 # what it was about to do may be lost, so scan again
            err isa InterruptException && rethrow()
        end
    end
    task = spawn_aside(run)
    @lock t.lock push!(filter!(!istaskdone, t.tasks), task)
    return task
end

# Not a `Timer` with a callback, which would run on the thread of the REPL.
function _pollloop(t::Tracker, timer::Timer)
    while isopen(timer)
        try
            wait(timer)
        catch err
            err isa EOFError && return        # it was closed
            rethrow()
        end
        request_scan(t, :poll)
    end
end

function _scanloop(t::Tracker)
    for kind in t.requests
        # Merge whatever else is queued into this scan.
        while isready(t.requests)
            k = take!(t.requests)
            kind = (kind === :command || k === :command) ? :command : (kind === :full || k === :full) ? :full : :poll
        end
        Base.invokelatest(t.isactive) || continue
        # If a debugger has just stopped the program, tabs that waited for it can load now.
        Base.invokelatest(t.sync, kind) && (kind = :command)
        # Reading values while a command changes them is unsafe. A timed scan is skipped,
        # as the command's own scan follows; any other scan waits for the REPL.
        kind === :poll && !t.isidle() && continue
        _wait_while(() -> isopen(t.requests) && !t.isidle())
        isopen(t.requests) || break
        try
            # This loop runs in the world it started in, which can't see globals defined
            # later, so each scan runs in the latest world.
            r = Base.invokelatest(scan!, t; full = kind !== :poll, command = kind === :command)
            r.interrupted && kind !== :poll && request_scan(t, kind)
        catch err
            err isa InterruptException && rethrow()        # the task must end with it (see `_spawn_loop`)
            @debug "VariableExplorer: scan failed" exception = (err, catch_backtrace())
        end
    end
end

function stop!(t::Tracker)
    remove_hook!(t)
    close(t.requests)       # first, as the tasks run until then
    close(t.started)
    timer = t.timer
    timer === nothing || close(timer)
    t.timer = nothing
    @lock t.lock empty!(t.tasks)
    return
end
