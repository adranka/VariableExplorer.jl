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

# ---------------------------------------------------------------------------
# Factorizations. They are objects of SuiteSparse, which Julia can be built without.

@static if Base.USE_GPL_LIBS

using SparseArrays: sparse
using SparseArrays.CHOLMOD: CHOLMOD
using SparseArrays.LinearAlgebra: Diagonal, I, diag, rank
using SparseArrays.SPQR: QRSparse
using SparseArrays.UMFPACK: UmfpackLU

const SparseFactorization = Union{UmfpackLU,CHOLMOD.Factor,QRSparse}

# `L * U == (scale .* A)[rows, columns]`
VariableExplorer.sections(F::UmfpackLU) = ("L" => () -> F.L, "U" => () -> F.U, "Row order" => () -> F.p, "Column order" => () -> F.q, "Row scale" => () -> F.Rs)

# `cholesky` makes an LLt, and `ldlt` an LDLt. Each gives only its own factors.
isllt(F::CHOLMOD.Factor) = unsafe_load(pointer(F)).is_ll != 0
VariableExplorer.sections(F::CHOLMOD.Factor) = isllt(F) ? ("L" => () -> sparse(F.L), "Order" => () -> F.p) :
    ("L" => () -> (LD = sparse(F.LD); LD - Diagonal(diag(LD)) + I), "D" => () -> Diagonal(Vector(diag(sparse(F.LD)))), "Order" => () -> F.p)

# R is first, as Q isn't sparse.
VariableExplorer.sections(F::QRSparse) = ("R" => () -> F.R, "Q" => () -> denseq(F), "Row order" => () -> F.prow, "Column order" => () -> F.pcol)

const MAX_DENSE_BYTES = 256 * 2^20

function denseq(F::QRSparse{T}) where {T}
    m, n = size(F)
    bytes = sizeof(T) * m * min(m, n)
    bytes > MAX_DENSE_BYTES && throw(ArgumentError("Q isn't sparse, and is too big to show ($(Base.format_bytes(bytes)))"))
    return Matrix(F.Q)
end

VariableExplorer.sizestring(F::SparseFactorization) = VariableExplorer._sizetext(size(F))
VariableExplorer.preview(F::UmfpackLU) = VariableExplorer._factorpreview("Sparse LU", F, VariableExplorer._failed(F))
VariableExplorer.preview(F::CHOLMOD.Factor) = VariableExplorer._factorpreview(isllt(F) ? "Sparse Cholesky" : "Sparse LDLt", F, VariableExplorer._failed(F))
VariableExplorer.preview(F::QRSparse) = VariableExplorer._factorpreview("Sparse QR", F, ", rank $(rank(F))")

end

end
