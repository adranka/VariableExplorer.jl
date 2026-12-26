# Sparse arrays, most of whose elements are zeros that aren't stored.
#
# They are shown as a grid, or as a table of the values that are stored. The extension in `ext`
# says where SparseArrays keeps them.

"""
    storedentries(x::AbstractArray) -> Union{Nothing,NamedTuple}

The elements that the sparse vector or matrix `x` stores, or `nothing` if it isn't sparse. Add a
method for your own array type that returns `(; indices, values)`: a tuple with a vector of
indices for each dimension, and a vector of values, all of the same length.
"""
storedentries(x::AbstractArray) = nothing

"The stored values of a sparse array as a table, with their row and column."
struct StoredTable{A<:AbstractArray}
    array::A
end

Tables.istable(::Type{<:StoredTable}) = true
Tables.columnaccess(::Type{<:StoredTable}) = true
function Tables.columns(t::StoredTable)
    e = _storedentries(t.array)
    e === nothing && throw(ArgumentError("the stored values of this array can't be read"))
    names = length(e.indices) == 1 ? [:index] : [:row, :column]
    return ColumnTable([names; :value], AbstractVector[e.indices..., e.values])
end

"Tables made from an array, which a tab can show in place of its grid."
const DerivedTable = Union{ArrayTable,StoredTable}

viewname(::ArrayTable) = "Table"
viewname(::StoredTable) = "Stored values"

"""
The other view of `x` that a tab offers: its picture, or an array with names, keys or a list of
stored values as a table. `x` itself if it has none (any more).
"""
function tableview(@nospecialize(x))
    if x isa AbstractArray
        _axislabels(x) === nothing || return ArrayTable(x)
        _storedentries(x) === nothing || return StoredTable(x)
    elseif _viewkind(x) === :table
        return x
    end
    return picturemime(x) === nothing ? x : Picture(x)
end

"What a tab needs to know to switch between `x` and its other view."
function view_info(@nospecialize(x))
    t = tableview(x)
    t isa Union{DerivedTable,Picture} || return Dict{String,Any}()     # it is `x`
    d = Dict{String,Any}("tableview" => viewname(t))
    if t isa Picture
        d["plainview"] = x isa AbstractArray ? "Array" : _viewkind(x) === :tree ? "Fields" : "Text"
        d["opentable"] = true
    elseif t isa StoredTable
        e = _storedentries(x)
        e === nothing && return Dict{String,Any}()       # its method threw this time
        n = length(e.values)
        share = isempty(x) ? 0.0 : 100 * n / length(x)
        d["note"] = "$n stored ($(share == 0 || share >= 0.01 ? round(share; digits = 2) : round(share; sigdigits = 1))%)"
        # A big grid of zeros says little.
        d["opentable"] = length(x) > 2500 && share < 10
    end
    return d
end

const MAX_PATTERN_BINS = 100
const MAX_PATTERN_ENTRIES = 10_000_000

"""
Where the stored values of a sparse matrix are: how many there are in each block of rows and
columns, of which there are at most 100 each way. `nothing` for other arrays.
"""
function stored_pattern(x::AbstractArray)
    ndims(x) == 2 && !isempty(x) || return nothing
    e = _storedentries(x)
    e === nothing && return nothing
    m, n = size(x)
    bins = (min(m, MAX_PATTERN_BINS), min(n, MAX_PATTERN_BINS))
    counts = zeros(Int, bins)
    _count_blocks!(counts, e.indices[1], e.indices[2], m, n, cld(max(length(e.values), 1), MAX_PATTERN_ENTRIES))
    return Dict{String,Any}("counts" => [counts[i, :] for i in 1:bins[1]], "nrows" => m, "ncols" => n)
end

"""
Where a matrix of `Bool` is `true`: the share of each block of rows and columns, of which there are at
most 100 each way. A big matrix is sampled at evenly spaced rows and columns. `nothing` for other arrays.
"""
function true_pattern(x::AbstractArray)
    ndims(x) == 2 && !isempty(x) && _holds(eltype(x), Bool) || return nothing
    isremote(x) && length(x) > MAX_PATTERN_ENTRIES && return nothing
    x = hostcopy(_unlabeled(x))
    m, n = size(x)
    bins = (min(m, MAX_PATTERN_BINS), min(n, MAX_PATTERN_BINS))
    # Skip columns first, as they are far apart in memory, but leave some of each block.
    colstep = clamp(cld(m * n, MAX_PATTERN_ENTRIES), 1, max(1, n ÷ (4 * bins[2])))
    rowstep = clamp(cld(m * cld(n, colstep), MAX_PATTERN_ENTRIES), 1, max(1, m ÷ (4 * bins[1])))
    trues, seen = zeros(Int, bins), zeros(Int, bins)
    _count_trues!(trues, seen, x, rowstep, colstep)
    share = trues ./ seen
    return Dict{String,Any}("shares" => [share[i, :] for i in 1:bins[1]], "nrows" => m, "ncols" => n)
end

function _count_trues!(trues, seen, x, rowstep, colstep)
    m, n = size(x)
    for q in 1:colstep:n
        j, b = _at(axes(x, 2), q), (q - 1) * size(seen, 2) ÷ n + 1
        for p in 1:rowstep:m
            a = (p - 1) * size(seen, 1) ÷ m + 1
            seen[a, b] += 1
            trues[a, b] += x[_at(axes(x, 1), p), j] === true
        end
    end
    return
end

"What the summary of a column draws of the whole matrix `x`, or `nothing`."
matrix_pattern(x::AbstractArray) = (p = stored_pattern(x); p === nothing ? true_pattern(x) : p)

# A function barrier: the indices have concrete types here.
function _count_blocks!(counts, rows, cols, m, n, step)
    for k in 1:step:length(rows)
        counts[(rows[k]-1)*size(counts, 1)÷m+1, (cols[k]-1)*size(counts, 2)÷n+1] += 1
    end
    return counts
end
