# Values that take long to preview.
#
# The variable list previews every variable after each command, and the REPL waits for that. So the
# time of each preview is measured, and a type that is slow is listed without one from then on. Its
# value loads when it is opened. The same goes for the size of a collection, which is also looked at in between.

"A preview that takes longer than this, in seconds, twice in a row is slow."
const SLOW_PREVIEW = 0.2
"One that takes longer than this is slow at once."
const VERY_SLOW_PREVIEW = 1.0
"How long the variable list waits, in seconds, for what it shows of a value."
const PREVIEW_TIMEOUT = 2.0

const SLOW_TEXT = "<slow to show, open it to see the value>"

struct SlowMark
    level::Int           # 1 to leave out the preview, 2 to show only the type
    sure::Bool           # `false` after the first time, which may have been a coincidence
    methods::Any         # those that made it slow: a new definition gets another chance
end

const SLOW = Dict{Any,SlowMark}()
const SLOW_LOCK = ReentrantLock()

# How long a collection takes depends on what is in it, so that says nothing about others of its type.
_slowkey(@nospecialize(x)) = x isa Union{AbstractArray,AbstractDict,AbstractSet,Tuple,NamedTuple,Pair,Ref} ?
    (typeof(x), objectid(x)) : typeof(x)

function _showmethods(@nospecialize(x))
    T = typeof(x)
    return (which(preview, Tuple{T}), which(sizestring, Tuple{T}), which(viewkind, Tuple{T}),
        which(show, Tuple{IO,T}), which(show, Tuple{IO,MIME"text/plain",T}),
        (hasmethod(f, Tuple{T}) ? which(f, Tuple{T}) : nothing for f in (size, length))...)
end

"What to leave out for `x`: nothing (0), its preview (1), or all but its type (2)."
function slowlevel(@nospecialize(x))
    key = _slowkey(x)
    mark = @lock SLOW_LOCK get(SLOW, key, nothing)
    (mark === nothing || !mark.sure) && return 0
    mark.methods == _showmethods(x) && return mark.level
    @lock SLOW_LOCK delete!(SLOW, key)
    return 0
end

function mark_slow!(@nospecialize(x), level::Int, sure::Bool = true)
    methods = _showmethods(x)
    @lock SLOW_LOCK begin
        old = get(SLOW, _slowkey(x), nothing)
        SLOW[_slowkey(x)] = SlowMark(level, sure || old !== nothing, methods)
    end
    @debug "Slow to show" type = typeof(x) level sure
    return
end

_mark_fast!(@nospecialize(x)) = (@lock SLOW_LOCK delete!(SLOW, _slowkey(x)); nothing)

forget_slow!() = @lock SLOW_LOCK empty!(SLOW)

# Compiling is slow only the first time, and collecting garbage isn't the fault of the value.
_owntime(timed) = timed.time - timed.compile_time - timed.gctime
