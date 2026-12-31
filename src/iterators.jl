# Lazy iterators, such as generators, `zip` and `skipmissing`, are shown by their fields. Going through one can
# run any code, use it up or never end, so its elements are read only when the user asks for it, up to a limit.

"How many elements of an iterator are read at most."
const MAX_READ_ELEMENTS = 100_000
"After how many seconds to stop reading an iterator. The REPL may have to wait for that."
const MAX_READ_SECONDS = 5.0
"After how many bytes of arrays and strings to stop reading an iterator."
const MAX_READ_BYTES = 500_000_000

# These have a method of `iterate` too, but are shown by what is in them, or aren't collections. Iterating a
# channel takes out its items.
const NOT_LAZY = Union{AbstractArray,AbstractDict,AbstractSet,Tuple,NamedTuple,Pair,Ref,Number,AbstractChar,AbstractString,
    AbstractChannel,AbstractMatch,Cmd}

"Whether `x` has elements that its tab doesn't show, but can be asked to read."
_isiterator(@nospecialize(x)) = !(x isa NOT_LAZY) && !_readsonce(x) && hasmethod(iterate, Tuple{typeof(x)})

"""
Throw an error if going through `x`, an iterator or a table, takes items out of a channel. The program may need them,
and it waits for more when there are none: even if that took too long, the next one put in would be taken.
"""
function _check_channels(@nospecialize(x))
    # A cursor of a database can have a channel for its own use.
    _readsonce(x) && !(x isa AbstractChannel) && !(parentmodule(typeof(x)) in (Base, Base.Iterators)) && return
    _anyinside(v -> v isa AbstractChannel, x) || return
    throw(EditError("there is a channel inside. Reading this could take out items that your program needs, and wait for more. " *
                    "To see the items without taking them out, open the channel itself."))
end

"""
The elements of the iterator `x`, and a note that says why there may be more, which is empty if there aren't.
An error after the first element ends the reading, as those before it may not come again.
"""
function read_elements(@nospecialize(x); limit::Int = MAX_READ_ELEMENTS, seconds::Real = MAX_READ_SECONDS, maxbytes::Int = MAX_READ_BYTES)
    out = Any[]
    why = ""
    bytes = 0
    deadline = time() + seconds
    try
        next = iterate(x)
        while next !== nothing
            v, state = next
            push!(out, v)
            v isa Union{Array,String} && (bytes += sizeof(v))
            # Checked before the next element is taken, which would be lost.
            why = length(out) >= limit ? "no more are read at a time" : time() > deadline ? "reading took too long" :
                bytes > maxbytes ? "they take up much memory" : ""
            isempty(why) || break
            next = iterate(x, state)
        end
    catch err
        (err isa InterruptException || isempty(out)) && rethrow()
        why = "then there was an error, " * _errortext(err)
    end
    # `identity` gives them the narrowest type.
    elements = map(identity, out)
    isempty(why) || return elements, "showing the first $(length(out)) elements: $why"
    return _reshaped(elements, x), ""
end

"The elements of `x` as a matrix if that is their shape, as of `(i + j for i in 1:2, j in 1:3)`."
function _reshaped(elements::Vector, @nospecialize(x))
    Base.IteratorSize(x) isa Base.HasShape || return elements
    dims = size(x)
    return length(dims) > 1 && prod(dims) == length(elements) ? reshape(elements, dims) : elements
end
