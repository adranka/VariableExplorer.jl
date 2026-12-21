# Pivot tables of anything shown as a table, laid out as in a spreadsheet.
#
# A layout ("spec") comes from the window as JSON:
#
#     {"rows":    [{"col": "region"}, {"col": "date", "group": "month"}],
#      "columns": [{"col": "year"}],
#      "values":  [{"col": "sales", "agg": "sum", "show": "row"}],
#      "filters": [{"col": "kind", "only": ["a", "b"]}, {"col": "year", "exclude": ["2020"]}],
#      "totals": true, "subtotals": true}
#
# Every list may be empty; without values the pivot counts rows. Columns go by name, so that
# a layout survives a change of the table. A pivot is a step of a path (see `resolve_path`),
# and is itself a table, so tabs show, sort, copy and export it like any other.
#
# Items of a field are known to the window by their `_itemid`, their text.

const MAX_PIVOT_COLUMNS = 1000
const MAX_PIVOT_CELLS = 5_000_000
const MAX_PIVOT_ITEMS = 500       # items listed at a time to filter by

"A table of named columns, such as the rows behind one cell of a pivot table."
struct ColumnTable
    names::Vector{Symbol}
    columns::Vector{AbstractVector}
end

"""
The result of [`pivot_table`](@ref). Its nodes are the groups of rows at every level: the
grand total (level 0), the items of the first row field (level 1), and so on. Rows of the
table are the nodes in `shown`; `labels` and `values` have an entry for every node, because
sorting by a value needs the subtotals also when they are hidden.
"""
struct PivotTable
    table::ColumnTable
    info::Vector{Dict{String,Any}}      # what the window needs to know of each column
    shown::Vector{Int}
    levels::Vector{Int}                 # of each node
    parents::Vector{Int}
    items::Vector{Int}                  # which item of its row field a node is, in order
    ids::Vector{Vector{Any}}            # the item ids of each row field
    values::Vector{AbstractVector}
end

const PivotOutput = Union{ColumnTable,PivotTable}
_columntable(t::ColumnTable) = t
_columntable(p::PivotTable) = p.table

Tables.istable(::Type{<:PivotOutput}) = true
Tables.columnaccess(::Type{<:PivotOutput}) = true
Tables.columns(t::PivotOutput) = t
Tables.columnnames(t::PivotOutput) = _columntable(t).names
Tables.getcolumn(t::PivotOutput, i::Int) = _columntable(t).columns[i]
Tables.getcolumn(t::PivotOutput, n::Symbol) = _columntable(t).columns[findfirst(==(n), _columntable(t).names)::Int]
Base.show(io::IO, t::PivotOutput) = print(io, sizestring(t), t isa PivotTable ? " pivot table" : " table")

# ---------------------------------------------------------------------------
# Fields and their items

"The items of a field, in order, and which of them each row has."
struct PivotField
    codes::Vector{Int}
    labels::Vector{Any}
    ids::Vector{Any}
end

"What the window calls an item: its text, or `nothing` (JSON's `null`) for missing values."
_itemid(@nospecialize(v)) = ismissing(v) ? nothing : String(_celltext(v))

function _pivot_column(@nospecialize(cols), name)
    n = Symbol(string(name))
    n in Tables.columnnames(cols) || throw(ArgumentError("the table has no column `$name`"))
    return hostcopy(Tables.getcolumn(cols, n))
end

"The values of `col` in `rows`, with `nothing` as `missing`, and the narrowest type."
_pivot_values(col, rows) = map(i -> _blank_to_missing(_getrow(col, i)), rows)

function _pivot_field(@nospecialize(cols), spec, rows)
    name = spec["col"]
    group = string(something(get(spec, "group", nothing), "value"))
    values = _pivot_values(_pivot_column(cols, name), rows)
    keys, label = _group_keys(values, group, get(spec, "width", nothing), name)
    return _number_items(keys, label)
end

function _number_items(keys, label)
    codes = Vector{Int}(undef, length(keys))
    seen = Dict{eltype(keys),Int}()
    for (k, v) in enumerate(keys)
        codes[k] = get!(seen, v, length(seen) + 1)
    end
    items = Vector{eltype(keys)}(undef, length(seen))
    for (v, c) in seen
        items[c] = v
    end
    order = _sort_rows(items, collect(1:length(items)), false)
    rank = invperm(order)
    labels = Any[ismissing(v) ? missing : label(v) for v in items[order]]
    return PivotField(map(c -> rank[c], codes), labels, Any[_itemid(l) for l in labels])
end

# Each group is a function to a value that sorts in the right order, and one to its label.
const DATE_GROUPS = Dict{String,Tuple{Any,Any}}(
    "year" => (Dates.year, identity),
    "quarter" => (d -> Date(Dates.firstdayofquarter(d)), d -> "$(Dates.year(d))-Q$(Dates.quarterofyear(d))"),
    "month" => (d -> Date(Dates.firstdayofmonth(d)), d -> Dates.format(d, "yyyy-mm")),
    "day" => (Date, identity),
    "monthofyear" => (Dates.month, m -> Dates.monthabbr(m)),
    "weekday" => (Dates.dayofweek, d -> Dates.dayabbr(d)),
    "hour" => (Dates.hour, identity),
)

function _group_keys(values, group::String, width, name)
    group == "value" && return values, identity
    T = nonmissingtype(eltype(values))
    if group == "bins"
        T <: Real || throw(ArgumentError("`$name` can't be grouped into bins: it doesn't hold only numbers"))
        return _bin_keys(values, width)
    end
    haskey(DATE_GROUPS, group) || throw(ArgumentError("unknown grouping `$group`"))
    T <: Union{Date,DateTime} || throw(ArgumentError("`$name` can't be grouped by $group: it doesn't hold only dates"))
    key, label = DATE_GROUPS[group]
    return _map_present(key, values), label
end

_map_present(f::F, values) where {F} = map(v -> ismissing(v) ? missing : f(v), values)

function _bin_keys(values, width)
    finite = Float64[v for v in skipmissing(values) if isfinite(v)]
    integers = nonmissingtype(eltype(values)) <: Integer
    step = if width isa Real && width > 0
        Float64(width)
    else
        lo, hi = isempty(finite) ? (0.0, 0.0) : extrema(finite)
        s = _nice_step((hi - lo) / 10)
        integers ? max(s, 1.0) : s
    end
    # Bins are numbered, so that rounding can't split one. Adding 0.0 turns -0.0 into 0.0.
    keys = _map_present(v -> floor(Float64(v) / step) + 0.0, values)
    whole = integers && isinteger(step)
    # Without the digits that only rounding brought.
    edge(k) = (e = round(k * step; sigdigits = 12) + 0.0; whole && abs(e) < 2.0^53 ? Int(e) : e)
    function label(k)
        isfinite(k) || return string(k)
        whole || return "$(edge(k)) to $(edge(k + 1))"
        a, b = edge(k), edge(k + 1) - 1      # the last whole number in the bin
        return a == b ? string(a) : "$a to $b"
    end
    return keys, label
end

"The rows of the table, counted from 1, that pass the filters of a layout."
function _pivot_rows(@nospecialize(cols), spec)
    names = Tables.columnnames(cols)
    nr = isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    rows = collect(1:nr)
    for f in _speclist(spec, "filters")
        only = get(f, "only", nothing)
        listed = Set{Any}(something(only, get(f, "exclude", nothing), Any[]))
        only === nothing && isempty(listed) && continue
        # From all rows, so that the bins don't depend on the other filters.
        field = _pivot_field(cols, f, 1:nr)
        keep = [(id in listed) == (only !== nothing) for id in field.ids]
        filter!(i -> keep[field.codes[i]], rows)
    end
    return rows
end

_speclist(spec, key) = something(get(spec, key, nothing), Any[])

"""
    pivot_items(cols, field, search = "") -> Dict

The items of a field and how many rows have each, to choose from in a filter. `search`
keeps those whose text contains it.
"""
function pivot_items(@nospecialize(cols), spec, search::AbstractString = "")
    names = Tables.columnnames(cols)
    nr = isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    field = _pivot_field(cols, spec, 1:nr)
    counts = zeros(Int, length(field.ids))
    foreach(c -> counts[c] += 1, field.codes)
    needle = lowercase(search)
    found = findall(id -> occursin(needle, lowercase(something(id, "missing"))), field.ids)
    page = first(found, MAX_PIVOT_ITEMS)
    return Dict{String,Any}("total" => length(found),
        "items" => [Dict{String,Any}("id" => field.ids[k], "count" => counts[k]) for k in page])
end

# ---------------------------------------------------------------------------
# Calculations

_mean(x) = mean(x)
_std(x) = length(x) > 1 ? std(x) : missing

# What to call each calculation, the function, which gets a vector it may change without
# missing values, and whether it needs numbers.
const PIVOT_AGGREGATES = Dict{String,Tuple{String,Function,Bool}}(
    "sum" => ("Sum", sum, true),
    "count" => ("Count", length, false),
    "mean" => ("Mean", _mean, true),
    "median" => ("Median", median!, true),
    "min" => ("Min", minimum, false),
    "max" => ("Max", maximum, false),
    "std" => ("Std. deviation", _std, true),
    "distinct" => ("Distinct count", x -> length(Set(x)), false),
)

const PIVOT_SHARES = Dict("row" => "% of row", "column" => "% of column", "total" => "% of total")

"Rows sorted by the cell they belong to: those of cell `k` are `order[starts[k]:starts[k+1]-1]`."
struct CellRows
    starts::Vector{Int}
    order::Vector{Int}
end

function CellRows(cells::Vector{Int}, ncells::Int)
    starts = zeros(Int, ncells + 1)
    for c in cells
        starts[c+1] += 1
    end
    starts[1] = 1
    cumsum!(starts, starts)
    next = copy(starts)
    order = Vector{Int}(undef, length(cells))
    for (k, c) in enumerate(cells)
        order[next[c]] = k
        next[c] += 1
    end
    return CellRows(starts, order)
end

"`f` of the values in each cell; `missing` for a cell without rows."
function _aggregate(f::F, values::AbstractVector{V}, by::CellRows, countable::Bool) where {F,V}
    buffer = nonmissingtype(V)[]
    return map(1:length(by.starts)-1) do c
        range = by.starts[c]:by.starts[c+1]-1
        isempty(range) && return missing
        empty!(buffer)
        for k in range
            v = values[by.order[k]]
            ismissing(v) || push!(buffer, v)
        end
        # A count of nothing is 0, but there is no largest value of nothing.
        isempty(buffer) && !countable && return missing
        return f(buffer)
    end
end

_count_rows(by::CellRows) = map(n -> n == 0 ? missing : n, diff(by.starts))

"One item of `values` in a layout, with a function that calculates it for each cell."
struct PivotValue
    title::String
    share::Union{Nothing,String}
    calculate::Function
end

function _pivot_value(@nospecialize(cols), spec, rows)
    share = get(spec, "show", nothing)
    share === nothing || haskey(PIVOT_SHARES, share) || throw(ArgumentError("unknown way to show values `$share`"))
    suffix = share === nothing ? "" : " ($(PIVOT_SHARES[share]))"
    name = get(spec, "col", nothing)
    name === nothing && return PivotValue("Count of rows" * suffix, share, _count_rows)
    agg = string(get(spec, "agg", "count"))
    haskey(PIVOT_AGGREGATES, agg) || throw(ArgumentError("unknown calculation `$agg`"))
    title, f, needsnumbers = PIVOT_AGGREGATES[agg]
    values = _pivot_values(_pivot_column(cols, name), rows)
    T = nonmissingtype(eltype(values))
    calculate = function (by)
        needsnumbers && !(T <: Union{Number,Dates.Period}) &&
            throw(ArgumentError("can't calculate the $(lowercase(title)) of `$name`: it doesn't hold only numbers"))
        try
            _aggregate(f, values, by, !needsnumbers && f !== minimum && f !== maximum)
        catch err
            err isa InterruptException && rethrow()
            throw(ArgumentError("can't calculate the $(lowercase(title)) of `$name`: $(sprint(showerror, err))"))
        end
    end
    return PivotValue("$title of $name$suffix", share, calculate)
end

_share(v, whole) = v isa Real && whole isa Real && !iszero(whole) ? v / whole : missing

# ---------------------------------------------------------------------------
# Laying out the table

"""
Number the combinations of items of `fields`, level by level, in order. Returns for each
level which combination each row has, and the item and parent of each combination.
"""
function _combinations(fields, nrows::Int)
    of_rows = ones(Int, nrows)
    levels = [(rows = of_rows, items = [0], parents = [0])]
    for field in fields
        n = max(length(field.labels), 1)
        combined = (of_rows .- 1) .* n .+ field.codes
        found = sort!(unique(combined))
        number = Dict(c => k for (k, c) in enumerate(found))
        of_rows = Int[number[c] for c in combined]
        push!(levels, (rows = of_rows, items = mod1.(found, n), parents = fld1.(found, n)))
    end
    return levels
end

"The items along the way to combination `k` of the deepest level, one for each field."
function _item_path(levels, k::Int)
    path = Int[]
    for l in length(levels):-1:2
        pushfirst!(path, levels[l].items[k])
        k = levels[l].parents[k]
    end
    return path
end

"""
    pivot_table(cols, spec) -> PivotTable

Group the rows of a table by the row and column fields of the layout `spec`, and calculate
its values for each group.
"""
function pivot_table(@nospecialize(cols), spec)
    rows = _pivot_rows(cols, spec)
    rowfields = [_pivot_field(cols, f, rows) for f in _speclist(spec, "rows")]
    colfields = [_pivot_field(cols, f, rows) for f in _speclist(spec, "columns")]
    valuespecs = _speclist(spec, "values")
    isempty(valuespecs) && (valuespecs = [Dict{String,Any}()])
    vals = [_pivot_value(cols, v, rows) for v in valuespecs]
    totals = get(spec, "totals", true) !== false
    subtotals = get(spec, "subtotals", true) !== false

    rowlevels = _combinations(rowfields, length(rows))
    collevels = _combinations(colfields, length(rows))
    depth = length(rowfields)
    # Without rows there is no combination, but the grand total still gets its row.
    ngroups = isempty(colfields) ? 0 : length(last(collevels).items)
    ncols = (ngroups + 1) * length(vals)
    ncols > MAX_PIVOT_COLUMNS && throw(ArgumentError(
        "this layout has $ncols columns, more than $MAX_PIVOT_COLUMNS. Move a field from Columns to Rows, or group its values."))
    offsets = cumsum([0; [length(l.items) for l in rowlevels]])
    nnodes = last(offsets)
    nnodes * ncols > MAX_PIVOT_CELLS && throw(ArgumentError(
        "this layout has $nnodes rows and $ncols columns, which is too big. Remove a field, or group its values."))

    # For each value, a column for each group of columns, and one for all of them together.
    split = [Vector{Vector{Any}}(undef, ngroups) for _ in vals]
    whole = [Any[] for _ in vals]
    for s in split, g in 1:ngroups
        s[g] = Any[]
    end
    for level in rowlevels
        n = length(level.items)
        byrow = CellRows(level.rows, n)
        bycell = ngroups == 0 ? nothing : CellRows((level.rows .- 1) .* ngroups .+ last(collevels).rows, n * ngroups)
        for (k, v) in enumerate(vals)
            append!(whole[k], v.calculate(byrow))
            bycell === nothing && continue
            cells = v.calculate(bycell)
            for g in 1:ngroups
                append!(split[k][g], view(cells, g:ngroups:length(cells)))
            end
        end
    end
    for (k, v) in enumerate(vals)
        v.share === nothing && continue
        rowtotal = copy(whole[k])
        grand = first(rowtotal)
        for column in [split[k]; [whole[k]]]
            top = first(column)
            for i in eachindex(column)
                column[i] = _share(column[i], v.share == "row" ? rowtotal[i] : v.share == "column" ? top : grand)
            end
        end
    end

    levels = reduce(vcat, [fill(l - 1, length(rowlevels[l].items)) for l in eachindex(rowlevels)])
    items = reduce(vcat, [l.items for l in rowlevels])
    parents = reduce(vcat, [l == 1 ? [0] : rowlevels[l].parents .+ offsets[l-1] for l in eachindex(rowlevels)])

    # The value columns, those of one group side by side.
    names, info, values = String[], Dict{String,Any}[], AbstractVector[]
    function add_values(split_or_whole, heads, ids)
        for (k, v) in enumerate(vals)
            path = length(vals) == 1 && !isempty(heads) ? heads : [heads; v.title]
            push!(names, join(path, " / "))
            push!(values, map(identity, split_or_whole(k)))
            push!(info, Dict{String,Any}("heads" => path, "value" => v.title, "ids" => ids, "share" => v.share !== nothing))
        end
    end
    for g in 1:ngroups
        path = _item_path(collevels, g)
        ids = Any[f.ids[i] for (f, i) in zip(colfields, path)]
        add_values(k -> split[k][g], String[something(id, "missing") for id in ids], ids)
    end
    (ngroups == 0 || totals) && add_values(k -> whole[k], ngroups == 0 ? String[] : ["Grand Total"], Any[])

    p = PivotTable(ColumnTable(Symbol[], AbstractVector[]), Dict{String,Any}[], Int[], levels, parents, items, [f.ids for f in rowfields], values)
    for node in _node_order(p, Any[])
        l = levels[node]
        (l == depth || (l == 0 ? totals : subtotals)) && push!(p.shown, node)
    end

    labels = _label_columns(p, rowfields)
    titles = [_field_title(f) for f in _speclist(spec, "rows")]
    labelinfo = [Dict{String,Any}("heads" => [t], "label" => true, "float" => any(x -> x isa AbstractFloat, f.labels))
                 for (t, f) in zip(titles, rowfields)]
    append!(p.info, labelinfo, info)
    append!(p.table.names, _unique_names([titles; names]))
    append!(p.table.columns, labels, [c[p.shown] for c in values])
    return p
end

function _field_title(spec)
    group = string(something(get(spec, "group", nothing), "value"))
    group in ("value", "bins") && return string(spec["col"])
    return "$(spec["col"]) ($(group == "monthofyear" ? "month of year" : group))"
end

function _unique_names(names)
    seen = Set{String}()
    return map(names) do n
        m, k = n, 1
        while m in seen
            m = "$(n)_$(k += 1)"
        end
        push!(seen, m)
        Symbol(m)
    end
end

"""
The labels of the rows shown. A subtotal has its label in the column of its field, and
`nothing` in those after it.
"""
function _label_columns(p::PivotTable, fields)
    depth = length(fields)
    columns = [Vector{Any}(nothing, length(p.shown)) for _ in fields]
    for (r, node) in enumerate(p.shown)
        l = p.levels[node]
        l == 0 && depth > 0 && (columns[1][r] = "Grand Total")
        total = l < depth
        while l > 0
            label = fields[l].labels[p.items[node]]
            columns[l][r] = total ? "$(something(fields[l].ids[p.items[node]], "missing")) Total" : label
            total = false
            node, l = p.parents[node], l - 1
        end
    end
    return AbstractVector[map(identity, c) for c in columns]
end

"""
All nodes in the order the table shows them, each after the ones inside it. Sorting keeps the
groups together: by a value, it orders the items within each group by their (sub)totals; by a
row field, only that field's items.
"""
function _node_order(p::PivotTable, sortspec)
    depth = length(p.ids)
    children = [Int[] for _ in p.levels]
    for l in 1:depth
        nodes = findall(==(l), p.levels)
        for s in Iterators.reverse(sortspec)
            j, desc = Int(s["col"]) + 1, get(s, "desc", false) === true
            1 <= j <= depth + length(p.values) || throw(ArgumentError("no column $(j - 1)"))
            if j > depth
                nodes = _sort_rows(p.values[j-depth], nodes, desc)
            elseif j == l
                # Missing items stay last.
                keys = Union{Missing,Int}[p.ids[l][p.items[n]] === nothing ? missing : p.items[n] for n in nodes]
                nodes = nodes[_sortperm_blanks_last(keys, desc)]
            end
        end
        foreach(n -> push!(children[p.parents[n]], n), nodes)
    end
    order = sizehint!(Int[], length(p.levels))
    visit(n) = (foreach(visit, children[n]); push!(order, n); nothing)
    visit(1)
    return order
end

# The methods for tables of the same names, so that a tab shows, copies and exports a pivot
# like any table. The filters of a pivot are part of its layout.
function table_rows(p::PivotTable, sortspec, filterspec)
    isempty(sortspec) && return nothing
    row = zeros(Int, length(p.levels))
    row[p.shown] = eachindex(p.shown)
    return Int[row[n] for n in _node_order(p, sortspec) if row[n] > 0]
end

"As for any table, but with `nothing`, not text, where there is nothing to show."
function table_slice(p::PivotTable, r0::Integer, r1::Integer, c0::Integer, c1::Integer; rows = nothing)
    rows = something(rows, 1:length(p.shown))
    columns = p.table.columns[clamp(c0, 0, end)+1:clamp(c1, 0, end)]
    nlabels = length(p.ids)
    return map(rows[clamp(r0, 0, end)+1:clamp(r1, 0, end)]) do r
        Any[c[r] === nothing || (ismissing(c[r]) && c0 + j > nlabels) ? nothing : cellvalue(c[r]) for (j, c) in enumerate(columns)]
    end
end

"The item ids of the rows `r0:r1-1` of a pivot, fewer for a (sub)total, to find what is behind a cell."
function pivot_row_ids(p::PivotTable, r0::Integer, r1::Integer; rows = nothing)
    rows = something(rows, 1:length(p.shown))
    return map(rows[clamp(r0, 0, end)+1:clamp(r1, 0, end)]) do r
        node, ids = p.shown[r], Any[]
        while p.levels[node] > 0
            pushfirst!(ids, p.ids[p.levels[node]][p.items[node]])
            node = p.parents[node]
        end
        ids
    end
end

"""
    pivot_details(cols, spec, rowids, colids) -> ColumnTable

The rows of the table behind a cell of its pivot table, found by the item ids of the cell's
row and column. A total has fewer ids than there are fields.
"""
function pivot_details(@nospecialize(cols), spec, rowids, colids)
    rows = _pivot_rows(cols, spec)
    keep = trues(length(rows))
    for (key, ids) in (("rows", rowids), ("columns", colids)), (f, id) in zip(_speclist(spec, key), ids)
        field = _pivot_field(cols, f, rows)
        keep .&= [field.ids[c] == id for c in field.codes]
    end
    rows = rows[keep]
    names = collect(Symbol, Tables.columnnames(cols))
    columns = AbstractVector[]
    for n in names
        col = hostcopy(Tables.getcolumn(cols, n))
        push!(columns, all(i -> isassigned(col, firstindex(col) + i - 1), rows) ? col[firstindex(col) .- 1 .+ rows] : [_getrow(col, i) for i in rows])
    end
    return ColumnTable(names, columns)
end

"The value of a path step `{\"p\": layout}` or `{\"d\": {\"spec\", \"rows\", \"columns\"}}` from the table `x`."
function pivot_step(@nospecialize(x), step)
    cols = tablecolumns(x)
    haskey(step, "p") && return pivot_table(cols, step["p"])
    d = step["d"]
    return pivot_details(cols, d["spec"], d["rows"], d["columns"])
end

# Compile the usual paths with the package, so that the first pivot table opens at once.
function _pivot_workload()
    for T in (identity, v -> convert(Vector{Union{Missing,eltype(v)}}, v))
        cols = ColumnTable([:s, :d, :i, :x], AbstractVector[T(["a", "b"]), T([Date(2024), Date(2025)]), T([1, 2]), T([1.0, 2.0])])
        field(col, more...) = Dict{String,Any}("col" => col, more...)
        for (col, agg) in (("i", "sum"), ("i", "count"), ("i", "mean"), ("x", "sum"), ("x", "mean"), ("x", "max"), ("s", "count"))
            spec = Dict{String,Any}("rows" => Any[field("s"), field("i")], "columns" => Any[field("d", "group" => "year")],
                "values" => Any[field(col, "agg" => agg)], "filters" => Any[field("s", "exclude" => Any["b"])])
            p = pivot_table(cols, spec)
            describe(p)
            rows = table_rows(p, Any[Dict{String,Any}("col" => 0, "desc" => true), Dict{String,Any}("col" => 2, "desc" => true)], Any[])
            table_slice(p, 0, 9, 0, 9; rows)
            pivot_row_ids(p, 0, 9; rows)
            pivot_details(cols, spec, Any["a"], Any[])
        end
        pivot_table(cols, Dict{String,Any}("rows" => Any[field("d", "group" => "month"), field("x", "group" => "bins")]))
        pivot_items(cols, field("s"))
    end
    return
end

ccall(:jl_generating_output, Cint, ()) == 1 && _pivot_workload()
