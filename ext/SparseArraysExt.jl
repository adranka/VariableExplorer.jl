module SparseArraysExt

import VariableExplorer
using SparseArrays: AbstractSparseMatrixCSC, SparseVector, getcolptr, nnz, nonzeroinds, nonzeros, rowvals
using SparseArrays.LinearAlgebra: Adjoint, Transpose

"The column of each stored value, worked out from where each column starts."
struct ColumnIndices{V<:AbstractVector{<:Integer}} <: AbstractVector{Int}
    colptr::V
    len::Int
end
Base.size(c::ColumnIndices) = (c.len,)
Base.@propagate_inbounds function Base.getindex(c::ColumnIndices, i::Int)
    @boundscheck checkbounds(c, i)
    return searchsortedlast(c.colptr, i)
end

# The vectors can be longer than the number of values in use.
function VariableExplorer.storedentries(x::AbstractSparseMatrixCSC)
    n = nnz(x)
    return (; indices = (view(rowvals(x), 1:n), ColumnIndices(getcolptr(x), n)), values = view(nonzeros(x), 1:n))
end

VariableExplorer.storedentries(x::SparseVector) = (; indices = (nonzeroinds(x),), values = nonzeros(x))

function VariableExplorer.storedentries(x::Union{Adjoint{T,<:AbstractSparseMatrixCSC},Transpose{T,<:AbstractSparseMatrixCSC}}) where {T}
    e = VariableExplorer.storedentries(parent(x))
    return (; indices = reverse(e.indices), values = x isa Adjoint && !(T <: Real) ? adjoint.(e.values) : e.values)
end

end
