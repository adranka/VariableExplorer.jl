# Running what reads or changes the user's values on Julia's first thread.
#
# The REPL runs its commands there. So a job there that doesn't yield can't overlap with a command,
# nor with code that isn't thread-safe, such as GR, OpenGL and Python. Each job checks on that
# thread that no command is running before it touches anything.
#
# A job that takes too long is left behind: Julia can't stop a task safely. If it yields, as when
# it sleeps or waits for data, the rest goes on without it. If it doesn't, the first thread, and
# so the REPL, has to wait for it to end.

"Values can't be read now. If `blocked`, no command is known to run, but the first thread was occupied."
struct Busy <: Exception
    blocked::Bool
end
Busy() = Busy(false)
Base.showerror(io::IO, e::Busy) = print(io, e.blocked ? "Julia is busy." : "Julia is running a command.", " Try again when it finishes.")

struct TookTooLong <: Exception
    seconds::Float64
end
Base.showerror(io::IO, e::TookTooLong) = print(io, "this took longer than ", e.seconds, " seconds")

"How long to wait, in seconds, for the first thread to start a job while no command is known to run."
const MAX_BLOCKED = 2.0
"How often to check, in seconds, on a job that hasn't started."
const JOB_CHECK_INTERVAL = 0.05
"A `Timer` can't wait forever."
const MAX_LOOK_AFTER = 1.0e6

mutable struct MainJob
    @atomic state::Symbol        # :queued, then :running or :cancelled, then :done or :failed
    started::Float64             # when it began to run
    value::Any                   # the result, or the error
    timer::Timer                 # what the caller waits on. It is closed when the job has ended.
    const lock::ReentrantLock    # guards `timer`
end

"Make the caller of a job look at it again after `seconds`, or as soon as it has ended."
function _look_after!(job::MainJob, seconds::Real)
    @lock job.lock begin
        (@atomic job.state) in (:done, :failed) || (job.timer = Timer(seconds))
        return job.timer
    end
end

_on_main() = get(task_local_storage(), :VariableExplorer_main, false)::Bool

"""
    on_main_thread(f, timeout = Inf; isidle = () -> true)

Run `f` on Julia's first thread and return its result. `isidle()` says whether no command is
running. If one is when `f` would start, this throws `Busy`, and `f` won't run any more. If `f`
runs for more than `timeout` seconds, this throws `TookTooLong`, but `f` goes on.

What `f` logs isn't shown, but does go to the log file if there is one.

Within such a job, `f` is called at once. It can throw `Busy` too, as a command may have started if the
job has waited for something.
"""
function on_main_thread(f, timeout::Real = Inf; isidle = () -> true)
    if _on_main()
        Base.invokelatest(isidle)::Bool || throw(Busy())
        return f()
    end
    job = MainJob(:queued, 0.0, nothing, Timer(JOB_CHECK_INTERVAL), ReentrantLock())
    # Not a `Threads.@spawn` or `@async`: the first can't choose the thread, and the second would
    # keep the calling task on its own.
    task = Task(() -> _run_job(job, f, isidle))
    task.sticky = true
    ccall(:jl_set_task_tid, Cint, (Any, Cint), task, 0)
    schedule(task)
    return _wait_job(job, timeout, isidle)
end

function _run_job(job::MainJob, f, isidle)
    try
        job.started = time()
        (@atomicreplace job.state :queued => :running).success || return
        task_local_storage(:VariableExplorer_main, true)
        # From here to the first value that `f` reads, nothing yields to a command.
        Base.invokelatest(isidle)::Bool || throw(Busy())
        # The value's own methods, such as `show`, may warn. That would land at the prompt after each command.
        job.value = _quietly(() -> Base.invokelatest(f))
        @atomic job.state = :done
    catch err
        job.value = err
        @atomic job.state = :failed
        # Julia passes Ctrl+C on to the REPL's command only if the task that it hit ends with it.
        err isa InterruptException && rethrow()
    finally
        @lock job.lock close(job.timer)
    end
    return
end

function _wait_job(job::MainJob, timeout::Real, isidle)
    queued = time()
    timer = job.timer
    try
        while true
            try
                wait(timer)
            catch err
                err isa EOFError || rethrow()        # it was closed, as the job has ended
            end
            state = @atomic job.state
            if state === :done
                return job.value
            elseif state === :failed
                throw(job.value)
            elseif state === :queued
                blocked = Base.invokelatest(isidle)::Bool
                if !blocked || time() - queued > MAX_BLOCKED
                    (@atomicreplace job.state :queued => :cancelled).success && throw(Busy(blocked))
                end
                timer = _look_after!(job, JOB_CHECK_INTERVAL)
            else
                left = job.started + timeout - time()
                left > 0 || throw(TookTooLong(timeout))
                # Once and no sooner. Ctrl+C interrupts the task that ran last on the first thread,
                # which may be this one, so it mustn't wake up while a command runs.
                timer = _look_after!(job, min(left, MAX_LOOK_AFTER))
            end
        end
    finally
        @lock job.lock close(job.timer)
    end
end
