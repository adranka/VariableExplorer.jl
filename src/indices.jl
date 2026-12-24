# Arrays whose indices don't start at 1, such as those of OffsetArrays.jl or with an axis of
# CustomUnitRanges.jl, and arrays without an end, such as those of InfiniteArrays.jl.
#
# The window counts rows and columns from the start of each dimension. Only `_at` turns such a
# position into an index: `axes(x, d)[p]` doesn't, because the axis of an offset array is itself
# indexed by the indices of the array.

"The index at position `p`, or the range of indices at the positions `p`, both counted from 1, of an axis."
_at(ax::AbstractUnitRange, p::Integer) = first(ax) + p - 1
_at(ax::AbstractUnitRange, p::AbstractUnitRange) = _at(ax, first(p)):_at(ax, last(p))

_isoffset(x::AbstractArray) = any(ax -> first(ax) != 1, axes(x))

"A copy of `x` as an ordinary `Array`, which also `show` can print whatever the indices of `x` are."
function _plainarray(x::AbstractArray{T,N}) where {T,N}
    out = Array{T,N}(undef, size(x))
    for p in CartesianIndices(out)
        idx = map(_at, axes(x), Tuple(p))
        isassigned(x, idx...) && (out[p] = x[idx...])
    end
    return out
end

# Infinite sizes are numbers of a type of their own, for which `isinf` is `true`.
_isinfinite(x::AbstractArray) = any(ax -> isinf(length(ax)), axes(x))

_sizetext(dims) = join((isinf(n) ? "∞" : string(n) for n in dims), "×")

"""
The start of an array that has no end, which stands for it in a tab. It has the same indices,
and up to 10,000 elements along an infinite dimension, or fewer if several are infinite.
"""
struct FinitePart{T,N,A<:AbstractArray{T,N},I} <: AbstractArray{T,N}
    array::A
    axes::I
end

function FinitePart(x::AbstractArray{T,N}) where {T,N}
    ninf = count(ax -> isinf(length(ax)), axes(x))
    n = ninf <= 1 ? 10_000 : ninf == 2 ? 1_000 : 100
    inds = map(axes(x)) do ax
        len = isinf(length(ax)) ? n : Int(length(ax))
        first(ax) == 1 ? Base.OneTo(len) : Base.IdentityUnitRange(_at(ax, 1:len))
    end
    return FinitePart{T,N,typeof(x),typeof(inds)}(x, inds)
end

Base.parent(x::FinitePart) = x.array
Base.axes(x::FinitePart) = x.axes
Base.size(x::FinitePart) = map(length, x.axes)
Base.isassigned(x::FinitePart{T,N}, i::Vararg{Int,N}) where {T,N} = checkbounds(Bool, x, i...) && isassigned(x.array, i...)
Base.@propagate_inbounds function Base.getindex(x::FinitePart{T,N}, i::Vararg{Int,N}) where {T,N}
    @boundscheck checkbounds(x, i...)
    return x.array[i...]
end
Base.@propagate_inbounds function Base.setindex!(x::FinitePart{T,N}, v, i::Vararg{Int,N}) where {T,N}
    @boundscheck checkbounds(x, i...)
    x.array[i...] = v
    return x
end
Base.summary(io::IO, x::FinitePart) = summary(io, x.array)
typestring(x::FinitePart) = typestring(x.array)
sizestring(x::FinitePart) = _sizestring(x.array)

"`x` itself, or its start if it is an array without an end."
finitepart(@nospecialize(x)) = x
finitepart(x::AbstractArray) = _isinfinite(x) ? FinitePart(x) : x

"What a tab says about the indices of `x`, unless they are the usual ones, and `nothing` otherwise."
function indices_note(x::AbstractArray)
    notes = String[]
    whole = x isa FinitePart ? x.array : x
    if _isoffset(whole)
        text(ax) = isempty(ax) ? "none" : string(first(ax), ':', isinf(length(ax)) ? "∞" : last(ax))
        push!(notes, string("indices ", join(map(text, axes(whole)), " × ")))
    end
    x isa FinitePart && push!(notes, "showing the first " * _sizetext(size(x)))
    return isempty(notes) ? nothing : join(notes, " · ")
end

# Printing an array without an end in full never ends, unless it has a short form such as
# `1:∞` or `Zeros(∞)`.
"The code that `x`, which is or holds arrays without an end, prints as, or `nothing` if it has no short form."
function _shortcode(@nospecialize(x))
    io = _LimitedIO(IOBuffer(), 4000, false)
    try
        showcode(IOContext(io, :limit => false), x)
    catch
        return nothing
    end
    s = String(take!(io.buf))
    # Lazy arrays print only their first elements, and then `…`.
    return !('…' in s) && parses_as_julia(s) ? s : nothing
end

showcode(io::IO, x::FinitePart) = (s = _shortcode(x.array); s === nothing ? show(io, _plainarray(x)) : print(io, s))
