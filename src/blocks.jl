# A block of cells that the user selected in a grid and opened in a tab of its own.
#
# It shares memory with the array or table it is from, so an edit of one shows in the other.

"""
The rows `rows`, counted from 1, and the columns `names` of a table. `columns` are views of those of
`table`, or copies if they are remote.
"""
struct TableBlock
    table::Any
    rows::AbstractVector{Int}
    names::Vector{Symbol}
    columns::Vector{AbstractVector}
end

Tables.istable(::Type{TableBlock}) = true
Tables.columnaccess(::Type{TableBlock}) = true
Tables.columns(b::TableBlock) = b
Tables.columnnames(b::TableBlock) = b.names
Tables.getcolumn(b::TableBlock, i::Int) = b.columns[i]
Tables.getcolumn(b::TableBlock, n::Symbol) = b.columns[findfirst(==(n), b.names)::Int]
Base.show(io::IO, b::TableBlock) = print(io, _sizestring(b), " block of a table")
typestring(b::TableBlock) = (t = _blocksource(b); typestring(t isa DerivedTable ? t.array : t))

"The table that a block, maybe of another block, is from."
_blocksource(b::TableBlock) = b.table isa TableBlock ? _blocksource(b.table) : b.table

"""
    block_step(x, step)

The value of a path step `{"rows": [first, last], "cols": [j, …]}`: a block of a vector, matrix or table.
Without `cols` it has all columns. They are numbers, or names if `x` is a table. The rows of a table
are counted as it is sorted and filtered by `sort` and `filter`, which are as in `table_rows` but with the
names of columns.
"""
function block_step(@nospecialize(x), step)
    r0, r1 = Int.(step["rows"])
    picked = get(step, "cols", nothing)
    if _viewkind(x) !== :table
        x isa AbstractVecOrMat || throw(EntryGone())
        rows = _at(axes(x, 1), _blockrows(r0, r1, size(x, 1)))
        ndims(x) == 1 && return view(x, rows)
        picked === nothing && return view(x, rows, :)
        cols = Int.(picked)
        all(j -> 1 <= j <= size(x, 2), cols) || throw(EntryGone())
        # A range is much faster to read from arrays on a GPU or in a file.
        cols == first(cols):last(cols) && return view(x, rows, _at(axes(x, 2), first(cols):last(cols)))
        return view(x, rows, [_at(axes(x, 2), j) for j in cols])
    end
    cols = tablecolumns(x)
    names = collect(Symbol, Tables.columnnames(cols))
    position(name) = something(findfirst(==(Symbol(name)), names), 0)
    spec(key) = map(something(get(step, key, nothing), Any[])) do s
        j = position(s["col"])
        j == 0 && throw(EntryGone())
        merge(Dict{String,Any}(s), Dict{String,Any}("col" => j - 1))
    end
    order = table_rows(cols, spec("sort"), spec("filter"))
    shown = picked === nothing ? names : Symbol.(picked)
    all(n -> position(n) > 0, shown) || throw(EntryGone())
    nrows = order !== nothing ? length(order) : isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    rows = _blockrows(r0, r1, nrows)
    order === nothing || (rows = order[rows])
    columns = AbstractVector[_blockcolumn(Tables.getcolumn(cols, n), rows) for n in shown]
    return TableBlock(x, rows, shown, columns)
end

# The end can be gone if the variable got shorter.
_blockrows(r0, r1, n) = 1 <= r0 <= min(r1, n) ? (r0:min(r1, n)) : throw(EntryGone())

_blockcolumn(col, rows::AbstractUnitRange) = view(col, _at(axes(col, 1), rows))
_blockcolumn(col, rows) = view(hostcopy(col), firstindex(col) - 1 .+ rows)
