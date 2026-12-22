module DistributedArraysExt

import VariableExplorer
using DistributedArrays: DArray, DistributedArrays, SubDArray
using DistributedArrays.Distributed: remotecall_fetch

# A `DArray` can't be changed one element at a time, so it stays read-only.
VariableExplorer.isremote(::DArray) = true
VariableExplorer.canstore(::DArray) = false

# `Array(x[ranges...])` is an error in Julia 1.14 with DistributedArrays 0.6.9, so fetch the
# part of the block that each process has. `makelocal` runs there, as the processes needn't
# have loaded this package.
function VariableExplorer.hostread(x::DArray{T,N}, ranges::Vararg{AbstractUnitRange,N}) where {T,N}
    inds = map(UnitRange{Int}, ranges)
    checkbounds(x, inds...)
    block = Array{T}(undef, map(length, inds))
    @sync for (pid, chunk) in zip(x.pids, x.indices)
        part = map(intersect, inds, chunk)
        any(isempty, part) && continue
        dest = view(block, map((p, i) -> p .- (first(i) - 1), part, inds)...)
        @async copyto!(dest, remotecall_fetch(DistributedArrays.makelocal, pid, x, part...))
    end
    return block
end

# `Array(x)` of a view is an error there too. Rows picked by a vector of indices are read as
# the block that spans them.
function VariableExplorer.hostread(x::SubDArray{T,N}, ranges::Vararg{AbstractUnitRange,N}) where {T,N}
    outer = parentindices(x)
    all(i -> i isa Union{Integer,AbstractVector{<:Integer}}, outer) || return Array(x)[map(UnitRange{Int}, ranges)...]
    k = 0
    inds = map(i -> i isa Integer ? (i:i) : i[ranges[k += 1]], outer)
    spans = map(i -> isempty(i) ? (1:0) : minimum(i):maximum(i), inds)
    block = VariableExplorer.hostread(parent(x), spans...)
    return reshape(block[map((i, s) -> i .- (first(s) - 1), inds, spans)...], map(length, ranges))
end

end
