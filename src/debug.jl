# Showing the local variables where a debugger has stopped the program, such as at an
# `@infiltrate` of Infiltrator.jl.
#
# The locals are a second scope beside the module that the explorer shows. They get a server
# of their own, with its own tracker, cache and undo list, which shares the window
# connections of the main one. Messages about them carry `"scope": "locals"`.

"""
A place where a debugger waits for input. `mod` holds the variables that can be used there;
`shown(name, value)` says which of them to list, and `idle()` whether it is waiting rather than
running a command. `revision` goes up when the program has moved on. If `polled`, nothing tells
when a command ends, so every timed scan looks for changes inside the values too.
"""
mutable struct DebugSession
    title::String
    const mod::Module
    const shown::Any
    const idle::Any
    const polled::Bool
    revision::Int
    seen::Int                # the last revision sent to the windows
end

DebugSession(title, mod, shown, idle; polled = false) = DebugSession(title, mod, shown, idle, polled, 0, 0)

# An extension sets this to a function that returns the current `DebugSession`, or `nothing`.
const DEBUG_HOOK = Ref{Any}(nothing)

function debug_session()
    hook = VSCODE[] === nothing ? DEBUG_HOOK[] : _any_session
    hook === nothing && return nothing
    return try
        Base.invokelatest(hook)::Union{Nothing,DebugSession}
    catch err
        @debug "VariableExplorer: can't find the debugger's variables" exception = (err, catch_backtrace())
        nothing
    end
end

_any_session() = something(vscode_session(), DEBUG_HOOK[] === nothing ? nothing : DEBUG_HOOK[](), Some(nothing))

"""
What Julia is doing: `:idle` if the REPL or a debugger waits for input, `:prompt` if a command does,
such as a program that shows a menu, and otherwise `:busy`.
"""
function julia_state()
    paused = vscode_paused()
    paused === nothing || return paused ? :idle : :busy
    pluto_busy() && return :busy
    repl_idle() && return :idle
    s = debug_session()
    s !== nothing && Base.invokelatest(s.idle)::Bool && return :idle
    return prompting() ? :prompt : :busy
end

"Whether values can be read safely."
julia_idle() = julia_state() !== :busy

"Whether a command waits for input, so that values can be read but not edited: the program is halfway."
at_prompt() = prompting() && julia_state() === :prompt

"An extension calls this after each command in a debugger, and when the program goes on."
function debugger_ran(; ended::Bool = false)
    ex = EXPLORER[]
    ex === nothing || request_scan(ex.tracker, ended ? :poll : :command)
    return
end

function locals_message(child)
    return Dict{String,Any}("type" => "locals", "title" => child.session.title, "vars" => snapshot(child.tracker),
        "refreshed" => refreshed_at(child.tracker))
end

"Called before each scan. Returns `true` if values may have changed, as after a command."
sync!(srv, kind::Symbol) = follow_pluto!(srv.tracker) | sync_locals!(srv, kind)

"""
Make `srv.locals` match the debugger's state, and tell the windows. Returns `true` if the
program has just stopped somewhere, or made a step.
"""
function sync_locals!(srv, kind::Symbol = :poll)
    @lock srv.synclock begin
        s = debug_session()
        old = srv.locals
        if s === nothing
            old === nothing && return false
            srv.locals, srv.localsversion = nothing, old.tracker.nextversion
            broadcast_message(srv, Dict{String,Any}("type" => "locals_end"))
            return false
        end
        Base.invokelatest(s.idle)::Bool || return false
        if old !== nothing && old.session === s
            moved = s.revision != s.seen
            s.seen = s.revision
            r = Base.invokelatest(scan!, old.tracker; full = kind !== :poll || moved || s.polled, command = kind === :command)
            r.interrupted && request_scan(srv.tracker, :command)
            moved && broadcast_message(srv, locals_message(old))
            return moved
        end
        tracker = Tracker(s.mod; shown = s.shown, isidle = srv.tracker.isidle, isprompt = srv.tracker.isprompt)
        # So that no version of a variable is used again at the next stop.
        tracker.nextversion = old === nothing ? srv.localsversion : old.tracker.nextversion
        child = ExplorerServer(srv.http, srv.port, srv.token, tracker, srv.clients, srv.lock, Dict{String,Any}(), srv.readonly, CellEdit[])
        child.session = s
        s.seen = s.revision
        r = Base.invokelatest(scan!, tracker; full = true)
        r.interrupted && request_scan(srv.tracker, :command)
        tracker.onchange = (a, c, r, cmd) -> on_tracker_change(child, a, c, r, cmd)
        srv.locals = child
        broadcast_message(srv, locals_message(child))
        return true
    end
end
