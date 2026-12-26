# The debugger of the Julia extension for VS Code.
#
# It isn't a package that an extension of this one could load for, and has no global reference
# to its session. But what is typed in the debug console runs in the task that handles the
# message, and that task's function holds the session. So the explorer finds it when it is
# opened from there. It only reads the debugger's state: the engine, whose channel `next_cmd`
# it waits on while the program is paused, and the paused `frame`.

"The debugger's session, once found, and what the explorer shows of its paused frame."
mutable struct VSCodeDebugger
    const session::Any
    frame::Any
    pc::Any
    names::Set{Symbol}
    locals::Union{Nothing,DebugSession}
end

const VSCODE = Ref{Union{Nothing,VSCodeDebugger}}(nothing)

function attach_vscode!(task::Task = current_task())
    isdefined(task, :code) || return         # Julia's first task, which runs scripts
    s = _find_debugger(task.code, 5)
    s === nothing && return
    old = VSCODE[]
    old !== nothing && old.session === s && return
    VSCODE[] = VSCodeDebugger(s, nothing, nothing, Set{Symbol}(), nothing)
    return
end

# Look through what functions have captured, and the message handlers in dictionaries.
function _find_debugger(@nospecialize(x), depth::Int)
    T = typeof(x)
    nameof(T) === :DebugSession && hasfield(T, :debug_engine) && return x
    depth == 0 && return nothing
    if x isa AbstractDict
        for v in values(x)
            s = _find_debugger(v, depth - 1)
            s === nothing || return s
        end
    elseif x isa Union{Function,Core.Box,Tuple} || nameof(T) in (:MsgDispatcher, :Handler)
        for i in 1:nfields(x)
            isdefined(x, i) || continue
            s = _find_debugger(getfield(x, i), depth - 1)
            s === nothing || return s
        end
    end
    return nothing
end

"`true` if VS Code's debugger has paused the program, `false` if it runs, `nothing` if there is none."
function vscode_paused()
    d = VSCODE[]
    d === nothing && return nothing
    return try
        engine = d.session.debug_engine
        engine === nothing ? nothing : engine.frame !== nothing && !isempty(engine.next_cmd.cond_take.waitq)
    catch
        nothing
    end
end

"The local variables of the paused frame, or `nothing` if it has none."
function vscode_session()
    vscode_paused() === true || return nothing
    d = VSCODE[]
    d === nothing && return nothing
    frame = d.session.debug_engine.frame
    interpreter = parentmodule(typeof(frame))
    frame = interpreter.leaf(frame)
    vars = Dict{Symbol,Any}()
    for v in interpreter.locals(frame)
        name = v.name
        (name === Symbol("") || startswith(String(name), '#')) && continue
        value = v.value
        value isa Core.Box && (isdefined(value, :contents) || continue; value = value.contents)
        vars[name] = value
    end
    isempty(vars) && return nothing
    s = d.locals
    if s === nothing || d.frame !== frame
        # The module holds a copy of each variable, for the tracker to read.
        names = Set{Symbol}()
        s = DebugSession("", Module(), (name, value) -> name in names, () -> vscode_paused() === true; polled = true)
        d.frame, d.names, d.locals = frame, names, s
    end
    changed = d.pc != frame.pc || keys(vars) != d.names
    for (name, value) in vars
        name in d.names && isdefinedglobal(s.mod, name) && getglobal(s.mod, name) === value && continue
        Core.eval(s.mod, Expr(:(=), name, QuoteNode(value)))
        changed = true
    end
    if changed
        empty!(d.names)
        union!(d.names, keys(vars))
        d.pc = frame.pc
        s.title = _frametitle(interpreter, frame)
        s.revision += 1
    end
    return s
end

function _frametitle(interpreter, frame)
    file, line = interpreter.whereis(frame)
    scope = interpreter.scopeof(frame)
    return string(scope isa Method ? string(scope.name, " at ") : "", basename(string(file)), ':', line)
end
