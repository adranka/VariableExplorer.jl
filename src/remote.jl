# Arrays whose elements live elsewhere: on a GPU, or in other processes.
#
# Reading these one element at a time is very slow, or an error, so everything that reads
# elements goes through `hostread`, which copies a whole block to an ordinary `Array`. The
# extensions in `ext` mark the array types of GPUArraysCore and DistributedArrays.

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
    inds = map(UnitRange{Int}, ranges)
    # A wrapper without a method of its own is copied whole: indexing it with ranges could
    # read single elements.
    return parent(x) === x ? Array(x[inds...]) : Array(x)[inds...]
end

function hostread(x::SubArray, ranges::AbstractUnitRange...)
    outer = parentindices(x)
    all(i -> i isa Union{Integer,AbstractUnitRange}, outer) || return Array(x)[map(UnitRange{Int}, ranges)...]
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

"`x` itself, or a copy as an `Array` if it is remote."
hostcopy(x::AbstractArray) = isremote(x) ? hostread(x, axes(x)...) : x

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
