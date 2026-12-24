# The factorizations of LinearAlgebra. Most store their factors packed together, so a tab has a
# button for each factor instead. A factor is worked out when its button is clicked.

const DenseQR = Union{QR,QRCompactWY,QRPivoted}
const DenseFactorization = Union{LU,DenseQR,LQ,Cholesky,CholeskyPivoted,BunchKaufman,LDLt{<:Any,<:SymTridiagonal},
    SVD,GeneralizedSVD,Eigen,GeneralizedEigen,Schur,GeneralizedSchur,Hessenberg}

# ---------------------------------------------------------------------------
# The factors

sections(F::LU) = ("L" => () -> F.L, "U" => () -> F.U, "Row order" => () -> F.p)
sections(F::Union{QR,QRCompactWY}) = ("Q" => () -> Matrix(F.Q), "R" => () -> F.R)
sections(F::QRPivoted) = ("Q" => () -> Matrix(F.Q), "R" => () -> F.R, "Column order" => () -> F.p)
sections(F::LQ) = ("L" => () -> F.L, "Q" => () -> Matrix(F.Q))
# The triangle that is stored. The other is its adjoint.
_triangle(F) = F.uplo == 'U' ? "U" => () -> F.U : "L" => () -> F.L
sections(F::Cholesky) = (_triangle(F),)
sections(F::CholeskyPivoted) = (_triangle(F), "Order" => () -> F.p)
sections(F::BunchKaufman) = (_triangle(F), "D" => () -> F.D, "Order" => () -> F.p)
sections(F::LDLt{<:Any,<:SymTridiagonal}) = ("L" => () -> F.L, "D" => () -> F.D)

sections(F::SVD) = ("Singular values" => () -> _singularvalues(F.S), "U" => F.U, "V" => () -> F.V)
sections(F::GeneralizedSVD) = ("Singular values" => () -> F.S, "U" => F.U, "V" => F.V, "Q" => F.Q,
    "D1" => () -> F.D1, "D2" => () -> F.D2, "R0" => () -> F.R0)
sections(F::Union{Eigen,GeneralizedEigen}) = ("Values" => F.values, "Vectors" => F.vectors)
sections(F::Schur) = ("T" => F.T, "Z" => F.Z, "Values" => F.values)
sections(F::GeneralizedSchur) = ("S" => F.S, "T" => F.T, "Q" => F.Q, "Z" => F.Z, "Values" => () -> F.values)
function sections(F::Hessenberg)
    list = Pair{String,Any}["H" => F.H, "Q" => () -> Matrix(F.Q)]
    # Of `hessenberg(A) + μ * I`, which shares its factors with that of `A`.
    iszero(F.μ) || push!(list, "Shift" => F.μ)
    return list
end

# The `Q` of `Q, R = qr(A)` isn't an array.
sections(Q::AbstractQ) = ("Matrix" => () -> Matrix(Q),)

"The singular values, with the share that each has of the sum of their squares: the variance, if the columns are centered."
function _singularvalues(S)
    value = hostcopy(S)
    share = abs2.(value) ./ sum(abs2, value; init = zero(eltype(value)))
    return (; value, share, cumulative = cumsum(share))
end

# ---------------------------------------------------------------------------
# The variable list

_factoredsize(x) = size(x)
_factoredsize(F::Union{Eigen,GeneralizedEigen}) = size(F.vectors)
_factoredsize(F::Union{Schur,GeneralizedSchur}) = size(F.T)
_factoredsize(F::GeneralizedSVD) = (size(F.U, 1), size(F.Q, 1))
_factoredsize(F::Hessenberg) = size(F.H)

sizestring(F::Union{DenseFactorization,AbstractQ}) = _sizetext(_factoredsize(F))

"The preview of the factorization `F`, which is called `name`."
_factorpreview(name, F, more = "") = "$name of a $(_sizetext(_factoredsize(F))) matrix$more"
_failed(F) = issuccess(F) ? "" : " (failed)"
# A longer list would say only its length, which the size does already.
_values(name, v) = length(v) <= MAX_INLINE_ARRAY ? ", $name $(_preview(v))" : ""

preview(F::LU) = _factorpreview("LU", F, _failed(F))
preview(F::Union{QR,QRCompactWY}) = _factorpreview("QR", F)
preview(F::QRPivoted) = _factorpreview("Pivoted QR", F)
preview(F::LQ) = _factorpreview("LQ", F)
preview(F::Cholesky) = _factorpreview("Cholesky", F, _failed(F))
preview(F::CholeskyPivoted) = _factorpreview("Pivoted Cholesky", F, ", rank $(F.rank)")
preview(F::BunchKaufman) = _factorpreview("Bunch-Kaufman", F, _failed(F))
preview(F::LDLt{<:Any,<:SymTridiagonal}) = _factorpreview("LDLt", F)
preview(F::SVD) = _truncate(_factorpreview("SVD", F, _values("singular values", F.S)), MAX_PREVIEW_CHARS)
preview(F::GeneralizedSVD) = _factorpreview("Generalized SVD", F)
preview(F::Eigen) = _truncate(_factorpreview("Eigen", F, _values("values", F.values)), MAX_PREVIEW_CHARS)
preview(F::GeneralizedEigen) = _truncate(_factorpreview("Generalized eigen", F, _values("values", F.values)), MAX_PREVIEW_CHARS)
preview(F::Schur) = _factorpreview("Schur", F)
preview(F::GeneralizedSchur) = _factorpreview("Generalized Schur", F)
preview(F::Hessenberg) = _factorpreview("Hessenberg", F)
preview(Q::AbstractQ) = "$(_sizetext(size(Q))) Q of a factorization"
