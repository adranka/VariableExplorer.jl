# A new variable from a part of what a tab shows: a cell, a block of cells, the rows that the filters leave, or which rows
# those are.
#
# Its type is the one that indexing in Julia gives: a column is the vector it is stored as, a part of a `DataFrame` is a
# `DataFrame`, and an array keeps its labels if its type does. It is never one of the explorer's own types, such as
# `TableBlock`, which only tabs know.

"""
    subtable(x, rows, names, share) -> table, or nothing

The rows `rows`, positions counted from 1, and the columns `names` of the table `x`, as a table of the natural type. It shares
memory with `x` if `share`, and otherwise is a copy. `nothing` if the type of `x` has no way of its own to do that.
"""
subtable(@nospecialize(x), rows, names, share::Bool) = nothing

"""
    extract_cells(x, cols, rows, js; share = false, matrix = false) -> value, or nothing

The cells of the vector, matrix or table `x` in the rows `rows`, positions counted from 1, and the columns `js`, counted from 0.
`cols` are the columns of a table. With `share` it is a view, or the column itself if that is all of it, and `nothing` if that
isn't possible or makes no difference. A single row or column of a matrix is a vector, unless `matrix`.
"""
function extract_cells(@nospecialize(x), cols, rows::AbstractVector{Int}, js::Vector{Int}; share::Bool = false, matrix::Bool = false)
    _viewkind(x) === :table && return _extract_table(x, cols, rows, js, share)
    x isa AbstractVecOrMat || throw(EditError("pick a slice of the array first"))
    x isa FinitePart && (x = x.array)
    i = _rowindex(x, rows)
    ndims(x) == 1 && return share ? _view(x, i) : _read(x, i)
    ax = axes(x, 2)
    j = !isempty(js) && js == first(js):last(js) ? _at(ax, first(js)+1:last(js)+1) : [_at(ax, k + 1) for k in js]
    if !matrix
        length(js) == 1 ? (j = only(j)) : length(rows) == 1 && (i = only(i))
    end
    return share ? _view(x, i, j) : _read(x, i, j)
end

function _extract_table(@nospecialize(x), cols, rows, js, share)
    if x isa TableBlock
        # From the table itself, which knows its type.
        whole = tablecolumns(x.table)
        places = indexin(x.names[js.+1], collect(Symbol, Tables.columnnames(whole)))
        return _extract_table(x.table, whole, x.rows[rows], Int[p - 1 for p in places], share)
    end
    names = collect(Symbol, Tables.columnnames(cols))
    picked = names[js.+1]
    if length(picked) == 1
        n = only(picked)
        share || return _takerows(Tables.getcolumn(cols, n), rows)
        _columnar(x) || return nothing
        col = Tables.getcolumn(Tables.columns(x), n)
        # Some tables make their columns anew each time.
        return Tables.getcolumn(Tables.columns(x), n) === col ? _sharerows(col, rows) : nothing
    end
    table = subtable(x, rows, picked, share)
    table === nothing || return table
    if x isa AbstractVector
        picked == names && return share ? _sharerows(x, rows) : _takerows(x, rows)
        if !share && eltype(x) <: NamedTuple
            T = NamedTuple{Tuple(picked)}
            return [T(row) for row in _takerows(x, rows)]
        end
    end
    share && !(x isa NamedTuple) && return nothing
    columns = [share ? _sharerows(Tables.getcolumn(cols, n), rows) : _takerows(Tables.getcolumn(cols, n), rows) for n in picked]
    any(isnothing, columns) && return nothing
    nt = NamedTuple{Tuple(picked)}(Tuple(columns))
    x isa Union{NamedTuple,DerivedTable,ColumnTable} && return nt
    return try
        Tables.materializer(x)(nt)
    catch err
        err isa InterruptException && rethrow()
        nt     # its type can't be made from columns
    end
end

_rowindex(x, rows::AbstractUnitRange) = _at(axes(x, 1), rows)
_rowindex(x, rows) = first(axes(x, 1)) - 1 .+ rows

_isall(col, rows) = rows isa AbstractUnitRange && length(rows) == length(col)

function _takerows(col, rows)
    col isa AbstractVector || return collect(col)[rows]
    col isa FinitePart && (col = col.array)
    return _isall(col, rows) && !isondisk(col) ? copy(col) : _read(col, _rowindex(col, rows))
end

function _sharerows(col, rows)
    col isa AbstractVector || return nothing
    _isall(col, rows) || return _view(col, _rowindex(col, rows))
    return _canshare(col) && !isbits(col) ? col : nothing
end

function _read(x, idx...)
    isondisk(x) || return x[idx...]
    # In one go, from the first to the last that is needed.
    ranges = map(i -> i isa AbstractUnitRange ? i : isempty(i) ? (1:0) : minimum(i):maximum(i), idx)
    return hostread(x, ranges...)[map((i, r) -> i .- (first(r) - 1), idx, ranges)...]
end

# Of a range or another value in which nothing can change, a view makes no difference.
_view(x, idx...) = _canshare(x) ? (v = view(x, idx...); isbits(v) ? nothing : v) : nothing

# What shares memory with a file is of no use once that is closed.
_canshare(x) = !isondisk(x) && !_isinternal(x)

"Whether the array `x`, or one that it wraps, has a type of this package, which stands for a value of another type."
_isinternal(x::AbstractArray) = _isown(Base.moduleroot(parentmodule(typeof(x)))) || (p = parent(x); p !== x && p isa AbstractArray && _isinternal(p))
_isown(mod::Module) = mod === VariableExplorer || Base.get_extension(VariableExplorer, nameof(mod)) === mod

"""
    extract_choices(x, cols, rows, js) -> Vector{Dict}

The values that [`extract_cells`](@ref) can give, with the `type` of each: its `shape`, `"vector"` or `"matrix"` for a single row or
column of a matrix and otherwise `nothing`, and its `kind`. That is `"alias"`, `"view"`, `"copy"` or `"deepcopy"`, and only those
that differ.
"""
function extract_choices(@nospecialize(x), cols, rows, js)
    isgrid = _viewkind(x) === :grid
    shapes = isgrid && ndims(x) == 2 && (length(rows) == 1 || length(js) == 1) ? ("vector", "matrix") : (nothing,)
    choices = Dict{String,Any}[]
    for shape in shapes
        add(kind, v) = push!(choices, Dict{String,Any}("shape" => shape, "kind" => kind, "type" => _attempt(typestring, v, "?")))
        shared = extract_cells(x, cols, rows, js; share = true, matrix = shape == "matrix")
        if shared !== nothing
            # A whole column, or a whole vector of rows.
            isalias = shared === x || !isgrid && length(js) == 1 && !(x isa TableBlock) && shared === Tables.getcolumn(cols, only(js) + 1)
            add(isalias ? "alias" : "view", shared)
        end
        # A few rows have the same type as all.
        copied = extract_cells(x, cols, rows[1:min(end, 2)], js; matrix = shape == "matrix")
        add("copy", copied)
        _holdsmore(copied) && add("deepcopy", copied)
    end
    return choices
end

_rowcount(cols) = (names = Tables.columnnames(cols); isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names))))

"Whether a deep copy of an array or table differs from a copy, as its elements may hold something that can change."
function _holdsmore(@nospecialize(v))
    v isa AbstractArray && return !_isplain(eltype(v))
    cols = Tables.columns(v)
    return any(n -> !_isplain(eltype(Tables.getcolumn(cols, n))), Tables.columnnames(cols))
end

_isplain(@nospecialize(T)) = _isleaf(T) || T isa DataType && T <: Union{Tuple,NamedTuple} && isconcretetype(T) && all(_isplain, fieldtypes(T))

"For each of `n` rows, whether it is one of `rows`."
function row_mask(rows, n::Integer)
    mask = falses(n)
    mask[rows] .= true
    return mask
end
