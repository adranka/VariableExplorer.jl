# Arrays whose elements live elsewhere: on a GPU, in other processes, or in a file.
#
# Reading these one element at a time is very slow, or an error, so everything that reads
# elements goes through `hostread`, which copies a whole block to an ordinary `Array`. The
# extensions in `ext` mark the array types of GPUArraysCore, DistributedArrays, DiskArrays and HDF5.

"""
    isremote(x) -> Bool

Whether reading single elements of the array `x` is slow, so that the explorer must read it
in blocks. `true` for GPU arrays and `DArray`s, and for views and other wrappers of them.
Add a method for your own array type if `Array(x[ranges...])` is the fast way to read it.
"""
isremote(@nospecialize(x)) = false
isremote(x::AbstractArray) = (p = parent(x); p !== x && isremote(p))

"Whether single elements of the remote array `x` can be set, with `remotestore!`."
canstore(x::AbstractArray) = (p = parent(x); p !== x && canstore(p))

"""
    hostread(x, ranges...) -> Array

Copy a block of `x`, with one range of indices for each dimension, in as few transfers as
possible.
"""
function hostread(x::AbstractArray, ranges::AbstractUnitRange...)
    # A wrapper without a method of its own is copied whole: indexing it with ranges could
    # read single elements.
    return parent(x) === x ? Array(x[map(UnitRange{Int}, ranges)...]) : _read_whole(x, ranges)
end

# The indices of the copy start at 1, whatever those of `x` are.
_read_whole(x, ranges) = Array(x)[map((r, ax) -> UnitRange{Int}(r) .- (first(ax) - 1), ranges, axes(x))...]

function hostread(x::SubArray, ranges::AbstractUnitRange...)
    outer = parentindices(x)
    all(i -> i isa Union{Integer,AbstractUnitRange}, outer) || return _read_whole(x, ranges)
    k = 0
    inds = map(i -> i isa Integer ? (i:i) : i[ranges[k += 1]], outer)
    return reshape(hostread(parent(x), inds...), map(length, ranges))
end

hostread(x::PermutedDimsArray{<:Any,2,(2, 1)}, r::AbstractUnitRange, c::AbstractUnitRange) =
    permutedims(hostread(parent(x), c, r))

function hostread(x::Union{Adjoint,Transpose}, r::AbstractUnitRange, c::AbstractUnitRange)
    p = parent(x)
    block = ndims(p) == 1 ? reshape(hostread(p, c), 1, :) : permutedims(hostread(p, c, r))
    return x isa Adjoint ? conj(block) : block
end

"`x` itself, or a copy as an `Array` if it is remote. Too big an array in a file is an error."
hostcopy(x::AbstractArray) = isremote(x) ? (check_disk(x); hostread(x, axes(x)...)) : x

"""
    isondisk(x) -> Bool

Whether the remote array `x` is read from a file, and so can be bigger than the memory. Rows are
read as you scroll, but what needs the whole of an array, such as sorting or a summary, is
refused above 256 MiB.
"""
isondisk(@nospecialize(x)) = false
isondisk(x::AbstractArray) = (p = parent(x); p !== x && isondisk(p))

const MAX_DISK_BYTES = 256 * 2^20

function check_disk(x::AbstractArray)
    isondisk(x) || return
    bytes = length(x) * maximum(T -> isbitstype(T) ? sizeof(T) : 16, Base.uniontypes(eltype(x)); init = 1)
    bytes > MAX_DISK_BYTES && throw(ArgumentError(
        "this needs all of an array in a file ($(Base.format_bytes(bytes))), which is too big to read. Read a part of it into a variable first, such as `part = x[1:1000, :]`."))
    return
end

"The elements of an array in a file, in memory order, as a column of a table."
struct FlatColumn{T,A<:AbstractArray{T}} <: AbstractVector{T}
    array::A
end
Base.parent(c::FlatColumn) = c.array
Base.size(c::FlatColumn) = (length(c.array),)
Base.getindex(c::FlatColumn, i::Int) = only(hostread(c, i:i))

function hostread(c::FlatColumn{T}, range::AbstractUnitRange) where {T}
    out = T[]
    isempty(range) || _read_flat!(out, c.array, Int(first(range)), Int(last(range)), ndims(c.array), ())
    return out
end

# Read the elements `lo:hi` of the first `n` dimensions, at `rest` in the others. Only the
# first and last block along dimension `n` can be needed in part.
function _read_flat!(out, x, lo, hi, n, rest)
    if n == 1
        append!(out, hostread(x, _at(axes(x, 1), lo:hi), rest...))
        return
    end
    block = prod(size(x)[1:n-1])
    at(k) = _at(axes(x, n), k:k)
    a, b = fld1(lo, block), fld1(hi, block)
    if a == b
        _read_flat!(out, x, lo - (a - 1) * block, hi - (a - 1) * block, n - 1, (at(a), rest...))
        return
    end
    _read_flat!(out, x, lo - (a - 1) * block, block, n - 1, (at(a), rest...))
    b > a + 1 && append!(out, hostread(x, axes(x)[1:n-1]..., _at(axes(x, n), a+1:b-1), rest...))
    _read_flat!(out, x, 1, hi - (b - 1) * block, n - 1, (at(b), rest...))
    return
end

"The element of `x` at `idx` as `Some(value)`, or `nothing` if it is `#undef`."
function readcell(x::AbstractArray, idx...)
    isremote(x) && return Some(only(hostread(x, map(i -> i:i, idx)...)))
    return isassigned(x, idx...) ? Some(x[idx...]) : nothing
end

"Set the element of the remote array `x` at `idx`."
remotestore!(x::AbstractArray, v, idx...) = (fill!(view(x, map(i -> i:i, idx)...), v); nothing)

function remotestore!(x::SubArray, v, idx...)
    k = 0
    remotestore!(parent(x), v, map(i -> i isa Integer ? i : i[idx[k += 1]], parentindices(x))...)
end

remotestore!(x::PermutedDimsArray{<:Any,2,(2, 1)}, v, i, j) = remotestore!(parent(x), v, j, i)

function remotestore!(x::Union{Adjoint,Transpose}, v, i, j)
    v = x isa Adjoint ? conj(v) : v
    ndims(parent(x)) == 1 ? remotestore!(parent(x), v, j) : remotestore!(parent(x), v, j, i)
end
