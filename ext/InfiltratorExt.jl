module InfiltratorExt

import VariableExplorer
using VariableExplorer: DebugSession, debugger_ran
using Infiltrator: Infiltrator

# Infiltrator has no API for this, so it relies on some internals: while a program is stopped,
# `INFILTRATION_LOCK` is held, and the completion provider of the prompt `PROMPT` has the
# module in which commands run. That module holds the locals, but also the safehouse and
# every name the function's own module can see.

"The handler of what is typed at `infil>`, wrapped to know when a command runs."
mutable struct Handler <: Function
    const inner::Function
    running::Bool
    closed::Bool
    session::DebugSession
    Handler(inner) = new(inner, false, false)
end

function (h::Handler)(s, buf, ok)
    h.running, h.closed = true, false
    try
        return h.inner(s, buf, ok)
    catch err
        # Ctrl+C stops only the command. Anything else, such as `@abort`, ends the session.
        err isa InterruptException || (h.closed = true)
        rethrow()
    finally
        s.aborted && (h.closed = true)
        h.running = false
        debugger_ran(; ended = h.closed)
    end
end

_waiting(t) = t isa Task && !istaskdone(t) && t.queue !== nothing

function current_session()
    isassigned(Infiltrator.PROMPT) && isassigned(Infiltrator.INFILTRATION_LOCK) || return nothing
    lock, prompt = Infiltrator.INFILTRATION_LOCK[], Infiltrator.PROMPT[]
    islocked(lock) || return nothing
    h = prompt.on_done
    if h isa Handler
        return h.closed ? nothing : h.session
    end
    # Passing a disabled `@infiltrate` also holds the lock, but doesn't wait.
    _waiting(lock.locked_by) || return nothing
    new = Handler(h)
    new.session = _session(new, lock, prompt.complete)
    prompt.on_done = new
    return new.session
end

function _session(h::Handler, lock, provider)
    mod, evalmod = provider.mod, provider.localmod
    captured(name, default) = hasfield(typeof(h.inner), name) ? _unbox(getfield(h.inner, name)) : default
    locals = Set{Symbol}(keys(captured(:locals, Dict{Symbol,Any}())))
    # Leave out what comes from the function's module, unless a command gave it a new value.
    function shown(name, value)
        name in locals && return true
        isdefined(Infiltrator.get_store(), name) && return true
        return !(isdefined(mod, name) && getglobal(mod, name) === value)
    end
    idle() = !h.running && !h.closed && islocked(lock) && _waiting(lock.locked_by)
    return DebugSession(_title(captured(:trace, nothing), captured(:file, nothing), captured(:fileline, nothing)), evalmod, shown, idle)
end

_unbox(x) = x isa Core.Box ? x.contents : x

function _title(trace, file, line)
    func = trace === nothing || isempty(trace) ? nothing : string(first(trace).func)
    place = file === nothing ? nothing : string(basename(string(file)), ':', line)
    return join(filter(!isnothing, [func, place]), " at ")
end

function __init__()
    VariableExplorer.DEBUG_HOOK[] = current_session
    return
end

end
