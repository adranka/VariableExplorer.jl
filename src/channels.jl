# A `Channel` is shown as the items that wait in it, in the order they would be taken out, instead of as
# the conditions and buffer it is made of. Nothing is taken out to look at them.

"How long to wait, in seconds, for a channel that a task keeps locked."
const CHANNEL_TIMEOUT = 1.0

"Call `f` while no task can change the channel `c`."
function _holding(f, c::Channel)
    # Tasks lock it only for a moment, unless a program does so itself, which must not block the window.
    trylock(c) || timedwait(() -> trylock(c), CHANNEL_TIMEOUT; pollint = 0.005) === :ok ||
        error("the channel is locked by a task")
    try
        return f()
    finally
        unlock(c)
    end
end

_isbuffered(c::Channel) = c.sz_max > 0

"How many tasks wait to put an item in `c`, and how many wait for one."
_waiting(c::Channel) = (; put = length(c.cond_put.waitq),
    take = length(c.cond_take.waitq) + (c.cond_wait === c.cond_take ? 0 : length(c.cond_wait.waitq)))

"The items in `c`, or the first `n` of them."
_items(c::Channel, n::Int = typemax(Int)) = _holding(() -> c.data[1:min(n, end)], c)

function _status(c::Channel)
    state, excp, count, (put, take) = _holding(() -> (c.state, c.excp, length(c.data), Tuple(_waiting(c))), c)
    rows = Pair{String,Any}["State" => string(state)]
    # `close(c)` leaves an `InvalidStateException`, which says no more than that.
    excp isa Union{Nothing,InvalidStateException} || push!(rows, "Closed by" => _closedby(excp))
    push!(rows, "Items" => count, "Capacity" => c.sz_max == typemax(Int) ? "no limit" : _isbuffered(c) ? c.sz_max : 0,
        "Waiting to put" => put, "Waiting to take" => take)
    return (; property = first.(rows), value = Any[last(r) for r in rows])
end

# A channel that is bound to a task closes with its error.
function _closedby(@nospecialize(excp))
    errors = excp isa TaskFailedException ? current_exceptions(excp.task) : ()
    return isempty(errors) ? _errortext(excp) : "failed task: " * _errortext(last(errors).exception)
end

sections(c::Channel) = _isbuffered(c) ? ("Items" => () -> _items(c), "Status" => () -> _status(c)) : ("Status" => () -> _status(c),)

function sizestring(c::Channel)
    _isbuffered(c) || return ""
    n = _holding(() -> length(c.data), c)
    return c.sz_max == typemax(Int) ? (n == 1 ? "1 item" : "$n items") : "$n of $(c.sz_max)"
end

# The type says that it is a channel.
function preview(c::Channel)
    some, count, state, (put, take) = _holding(() -> (c.data[1:min(MAX_INLINE_ARRAY, end)], length(c.data), c.state, Tuple(_waiting(c))), c)
    s = _isbuffered(c) ? _preview(some) : "unbuffered"
    length(some) < count && endswith(s, ']') && (s = chop(s) * ", …]")
    tasks(n) = n == 1 ? "1 task" : "$n tasks"
    notes = String[]
    state === :open || push!(notes, string(state))
    put > 0 && push!(notes, "$(tasks(put)) waiting to put")
    take > 0 && push!(notes, "$(tasks(take)) waiting to take")
    # The notes go last, but must not be cut off.
    note = join(", " .* notes)
    return _truncate(s, MAX_PREVIEW_CHARS - length(note)) * note
end

"""
What a timed scan compares to notice that `c` changed: tasks use channels while no command runs. It covers all
variables at once, so it doesn't wait for a channel that is locked.
"""
function _channelmark(c::Channel)
    trylock(c) || return nothing
    try
        ends = isempty(c.data) ? () : (objectid(first(c.data)), objectid(last(c.data)))
        return (length(c.data), ends, c.state, Tuple(_waiting(c)))
    finally
        unlock(c)
    end
end
