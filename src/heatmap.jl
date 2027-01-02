# The heatmap of a grid: where each number is between the lowest and the highest one.
#
# The window asks for it with `"heat"` in a `slice` message, which says what the numbers are compared with: all of
# the matrix or table ("all"), their row ("row"), their column ("col"), or the whole of an array with over 2 dimensions
# ("array"). Julia finds the lowest and highest number once, and sends the levels of the cells that are shown. The
# window picks the colors.

"""
The lowest and highest finite number of each line: of each row, of each column, or of everything, which is a single
line. A line without any has `Inf` and `-Inf`. `signed` says for each line whether colors around zero suit it. Lines
that are compared with each other, such as the rows of a matrix, have the same.
"""
struct HeatLimits
    by::Symbol                   # :all, :row or :col
    lo::Vector{Float64}
    hi::Vector{Float64}
    signed::Vector{Bool}
end

HeatLimits(by::Symbol, lines::Integer) = HeatLimits(by, fill(Inf, lines), fill(-Inf, lines), fill(false, lines))

"Whether an array with elements of type `T` can have numbers to color."
_hasheat(T::Type) = typeintersect(T, Real) !== Union{}

"`v` as a `Float64`, or `NaN` if it gets no color."
_heatnumber(@nospecialize(v)) = NaN
_heatnumber(v::Union{Bool,Int8,Int16,Int32,Int64,Int128,UInt8,UInt16,UInt32,UInt64,UInt128,Float16,Float32,Float64}) = Float64(v)
function _heatnumber(v::Real)
    return try
        Float64(v)::Float64
    catch
        NaN       # such as a symbolic number
    end
end

function _widen!(h::HeatLimits, line::Int, v::Float64)
    isfinite(v) || return
    @inbounds v < h.lo[line] && (h.lo[line] = v)
    @inbounds v > h.hi[line] && (h.hi[line] = v)
    return
end

# `each` is for lines that differ in what they hold, as the columns of a table do.
function _set_signed!(h::HeatLimits; each::Bool = false)
    signed(lo, hi) = lo < 0 < hi
    each ? map!(signed, h.signed, h.lo, h.hi) : fill!(h.signed, signed(minimum(h.lo; init = Inf), maximum(h.hi; init = -Inf)))
    return h
end

_line(by::Symbol, i::Int, j::Int) = by === :row ? i : by === :col ? j : 1

"The [`HeatLimits`](@ref) of the array `x`. Only a vector or matrix has those of its rows or columns."
function heat_limits(x::AbstractArray, by::Symbol)
    by === :all || ndims(x) <= 2 || throw(ArgumentError("pick a slice of a $(ndims(x))-dimensional array first"))
    nr, nc = size(x, 1), size(x, 2)
    h = HeatLimits(by, by === :row ? nr : by === :col ? nc : 1)
    _hasheat(eltype(unitless(x))) || return h
    stored = ndims(x) <= 2 ? _storedentries(x) : nothing
    if stored !== nothing
        _scan_stored!(h, stored.indices, unitless(stored.values), nr, nc)
    else
        x = hostcopy(unitless(x))
        if x isa AbstractRange && by !== :row
            isempty(x) || foreach(v -> _widen!(h, 1, _heatnumber(v)), extrema(x))     # however long it is
        elseif by === :all
            _scan_all!(h, x)
        else
            _scan_lines!(h, x)
        end
    end
    return _set_signed!(h)
end

# Function barriers, so that the loops know the type of the array.

function _scan_all!(h::HeatLimits, x::AbstractArray{T}) where {T}
    lo, hi = Inf, -Inf
    for i in eachindex(x)
        isbitstype(T) || isassigned(x, i) || continue
        v = _heatnumber(x[i])
        isfinite(v) || continue
        lo, hi = min(lo, v), max(hi, v)
    end
    h.lo[1], h.hi[1] = lo, hi
    return
end

function _scan_lines!(h::HeatLimits, x::AbstractVecOrMat{T}) where {T}
    for (j, cj) in enumerate(axes(x, 2)), (i, ci) in enumerate(axes(x, 1))
        idx = x isa AbstractVector ? (ci,) : (ci, cj)
        isbitstype(T) || isassigned(x, idx...) || continue
        _widen!(h, _line(h.by, i, j), _heatnumber(x[idx...]))
    end
    return
end

# The zeros of a sparse array aren't stored, and there can be far too many to go through.
function _scan_stored!(h::HeatLimits, indices, values, nr::Int, nc::Int)
    counts = zeros(Int, length(h.lo))
    rows = first(indices)
    cols = length(indices) == 1 ? nothing : last(indices)
    for k in eachindex(values)
        # Finding the column of a value takes a search.
        line = h.by === :row ? Int(rows[k]) : h.by === :col && cols !== nothing ? Int(cols[k]) : 1
        counts[line] += 1
        _widen!(h, line, _heatnumber(values[k]))
    end
    len = h.by === :row ? nc : h.by === :col ? nr : widemul(nr, nc)
    for line in eachindex(counts)
        counts[line] < len && _widen!(h, line, 0.0)
    end
    return
end

"The [`HeatLimits`](@ref) of the columns of a table. With `rows`, as in [`table_slice`](@ref), only of those."
function heat_limits(cols, rows::Union{Nothing,AbstractVector{Int}}, by::Symbol)
    names = collect(Tables.columnnames(cols))
    nr = rows !== nothing ? length(rows) : isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    h = HeatLimits(by, by === :row ? nr : by === :col ? length(names) : 1)
    for (j, n) in enumerate(names)
        col = unitless(Tables.getcolumn(cols, n))
        _hasheat(eltype(col)) && _scan_column!(h, hostcopy(col), something(rows, 1:nr), j)
    end
    return _set_signed!(h; each = by === :col)
end

function _scan_column!(h::HeatLimits, col::AbstractVector, rows, j::Int)
    for (k, i) in enumerate(rows)
        _widen!(h, _line(h.by, k, j), _heatnumber(_getrow(col, i)))
    end
    return
end

"""
Where `v` is from the lowest (0) to the highest (1) number of its line, or `nothing` for no color. Infinite values are
at the ends, as they are left out of the limits.
"""
function _heatlevel(h::HeatLimits, line::Int, v::Float64)
    isnan(v) && return nothing
    isinf(v) && return v > 0 ? 1.0 : 0.0
    lo, hi = h.lo[line], h.hi[line]
    lo < hi || return 0.5
    # Halves, as the distance between two big numbers can be infinite.
    s = isfinite(hi - lo) ? 1.0 : 0.5
    # The value may have changed since the limits were found.
    return round(clamp((s * v - s * lo) / (s * hi - s * lo), 0.0, 1.0); digits = 4)
end

"The level of each cell of a block, whose value is `number(k, m)`, and the limits of its lines."
function _heatblock(number, h::HeatLimits, r0::Int, r1::Int, c0::Int, c1::Int)
    levels = [Any[_heatlevel(h, _line(h.by, i, j), number(k, m)) for (m, j) in enumerate(c0+1:c1)] for (k, i) in enumerate(r0+1:r1)]
    lines = h.by === :row ? (r0+1:r1) : h.by === :col ? (c0+1:c1) : (1:1)
    # JSON has no infinite numbers.
    finite(v) = isfinite(v) ? v : 0.0
    return Dict{String,Any}("levels" => levels, "lo" => finite.(h.lo[lines]), "hi" => finite.(h.hi[lines]), "signed" => h.signed[lines])
end

"The heatmap of the cells that [`grid_slice`](@ref) gives for the same block."
function heat_slice(x::AbstractVecOrMat, h::HeatLimits, r0::Integer, r1::Integer, c0::Integer, c1::Integer)
    x = unitless(x)
    r0, r1 = clamp(Int(r0), 0, size(x, 1)), clamp(Int(r1), 0, size(x, 1))
    c0, c1 = clamp(Int(c0), 0, size(x, 2)), clamp(Int(c1), 0, size(x, 2))
    ranges = (_at(axes(x, 1), r0+1:r1), _at(axes(x, 2), c0+1:c1))[1:ndims(x)]
    block = isremote(x) ? hostread(x, ranges...) : view(x, ranges...)
    return _heatblock(h, r0, r1, c0, c1) do k, m
        idx = ndims(x) == 1 ? (k,) : (k, m)
        isassigned(block, idx...) ? _heatnumber(block[idx...]) : NaN
    end
end

"The heatmap of the cells that [`table_slice`](@ref) gives for the same block."
function heat_slice(cols, h::HeatLimits, r0::Integer, r1::Integer, c0::Integer, c1::Integer; rows = nothing)
    names = collect(Tables.columnnames(cols))
    nr = rows !== nothing ? length(rows) : isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    r0, r1 = clamp(Int(r0), 0, nr), clamp(Int(r1), 0, nr)
    c0, c1 = clamp(Int(c0), 0, length(names)), clamp(Int(c1), 0, length(names))
    shown = rows === nothing ? (r0+1:r1) : rows[r0+1:r1]
    numbers = map(c0+1:c1) do j
        col = unitless(Tables.getcolumn(cols, names[j]))
        _hasheat(eltype(col)) || return fill(NaN, length(shown))
        if isremote(col)
            rows === nothing && return _heatnumber.(hostread(col, _at(axes(col, 1), shown)))
            col = hostcopy(col)
        end
        return [_heatnumber(_getrow(col, i)) for i in shown]
    end
    return _heatblock((k, m) -> numbers[m][k], h, r0, r1, c0, c1)
end
