# The log of `variable_explorer(debug = true)`.
#
# The explorer runs in tasks that inherit the logger they are started with. So a logger that also
# writes to a file gets all that is logged in them: what this package logs at the debug level, and
# the warnings and errors of other packages.

# A value that can't be shown is logged again after each command, so stop at some size.
const MAX_LOG_BYTES = 10_000_000

mutable struct LogFile
    path::String
    io::IOStream
    lock::ReentrantLock
end

"A logger that writes to a file, and passes on to `parent` what that would log itself."
struct DebugLogger <: Base.CoreLogging.AbstractLogger
    file::LogFile
    parent::Union{Nothing,Base.CoreLogging.AbstractLogger}
end

Base.CoreLogging.min_enabled_level(::DebugLogger) = Base.CoreLogging.Debug
Base.CoreLogging.shouldlog(l::DebugLogger, level, mod, group, id) =
    _infile(level, mod) || _inparent(l.parent, level, mod, group, id)

function Base.CoreLogging.handle_message(l::DebugLogger, level, message, mod, group, id, file, line; kwargs...)
    _infile(level, mod) && _write_log(l.file, level, message, mod; kwargs...)
    _inparent(l.parent, level, mod, group, id) &&
        Base.CoreLogging.handle_message(l.parent, level, message, mod, group, id, file, line; kwargs...)
    return
end

# Other packages' debug messages are too many.
_infile(level, mod) = level >= Base.CoreLogging.Info ||
    mod isa Module && (mod === @__MODULE__() || parentmodule(mod) === @__MODULE__())

_inparent(::Nothing, level, mod, group, id) = false
_inparent(parent, level, mod, group, id) =
    level >= Base.CoreLogging.min_enabled_level(parent) && Base.CoreLogging.shouldlog(parent, level, mod, group, id)

function _write_log(f::LogFile, level, message, mod; exception = nothing, kwargs...)
    text = sprint() do io
        # This package logs the errors that it handles at the debug level.
        label = exception !== nothing && level < Base.CoreLogging.Warn ? "Error" : string(level)
        print(io, Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS.sss"), " [", label, "] ", mod, ": ", chopprefix(string(message), "VariableExplorer: "))
        for (k, v) in kwargs
            print(io, "\n  ", k, " = ", _logtext(show, v))
        end
        exception === nothing || print(io, "\n  ", _logtext(_show_exception, exception))
        println(io)
    end
    # The address of the page holds the access token.
    text = replace(text, r"token=[\w%-]+" => "token=…")
    @lock f.lock begin
        isopen(f.io) || return
        position(f.io) > MAX_LOG_BYTES && return
        write(f.io, text)
        position(f.io) > MAX_LOG_BYTES && println(f.io, "The log is full.")
        flush(f.io)       # in case Julia crashes next
    end
    return
end

# Showing a value of another package can fail.
_logtext(show, @nospecialize(x)) = try
    replace(_truncate(sprint(show, x; context = :limit => true), 20_000), '\n' => "\n  ")
catch
    "<error showing a $(typeof(x))>"
end

_show_exception(io::IO, @nospecialize(e)) = show(io, e)
_show_exception(io::IO, text::AbstractString) = print(io, text)      # from the page
_show_exception(io::IO, e::Exception) = showerror(io, e)
# That of a stack overflow has many thousands of frames.
_show_exception(io::IO, (e, trace)::Tuple{Any,Any}) = showerror(io, e, first(trace, 1000))

"Log an error that is being handled, such as one that only the window shows."
function _log_error(message, err; kwargs...)
    if err isa Union{Busy,VariableGone,EntryGone,EditError}
        @debug "$message: $(sprint(showerror, err))" kwargs...       # nothing went wrong in the code
    else
        @debug message exception = (err, catch_backtrace()) kwargs...
    end
    return
end

"The folder that the option `debug` stands for, or that a log is in; `nothing` for no log."
_logdir(debug::Bool) = debug ? joinpath(abspath(first(DEPOT_PATH)), "logs", "VariableExplorer") : nothing
function _logdir(dir::AbstractString)
    isempty(dir) && throw(ArgumentError("the folder for the log, `debug`, is empty"))
    # Without a separator at the end, to compare it with the folder of a log.
    return dirname(joinpath(abspath(expanduser(String(dir))), "x"))
end
_logdir(::Nothing) = nothing
_logdir(f::LogFile) = dirname(f.path)

function open_log(dir::String)
    mkpath(dir; mode = 0o700)
    @lock LOGGED_LOCK empty!(LOGGED_FAILURES)
    path = joinpath(dir, Dates.format(Dates.now(), "yyyy-mm-dd_HHMMSS") * "_$(getpid()).log")
    return LogFile(path, _open_private(path), ReentrantLock())
end

"Open a file to add to it, which only this user can read: a log can hold values, and others may be able to read its folder."
function _open_private(path::String)
    io = open(path, "a")
    chmod(path, 0o600)
    return io
end

function _open_private(f, path::String)
    io = _open_private(path)
    return try
        f(io)
    finally
        close(io)
    end
end

close_log(::Nothing) = nothing
close_log(f::LogFile) = @lock f.lock close(f.io)

"The file for what Electron writes to its error stream."
electron_log(f::LogFile) = first(splitext(f.path)) * "_electron.log"

"Run `f` with what it logs, and the tasks it starts, also written to a log file."
with_log(f, ::Nothing) = f()
with_log(f, file::LogFile) = Base.CoreLogging.with_logger(f, DebugLogger(file, Base.CoreLogging.current_logger()))

_islogging() = Base.CoreLogging.current_logger() isa DebugLogger

"Run `f` without showing what it logs."
function _quietly(f)
    l = Base.CoreLogging.current_logger()
    return Base.CoreLogging.with_logger(f, l isa DebugLogger ? DebugLogger(l.file, nothing) : Base.CoreLogging.NullLogger())
end

function _log_versions(mod::Module; options...)
    packages = join(("$(nameof(m)) $(pkgversion(m))" for m in (@__MODULE__, Electron, HTTP, JLD2)), ", ")
    @debug "Started" shown = mod options... julia = VERSION packages system = Sys.MACHINE threads = Threads.nthreads(:default) interactive = Threads.nthreads(:interactive) project = Base.active_project()
    return
end
