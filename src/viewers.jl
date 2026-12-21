# How each value is described in the variable list and shown in a detail tab.
#
# Everything here is overridable per type: define a method of `viewkind`, `preview`,
# `sizestring` or `showvariable` for your own type to change how it appears.

const MAX_PREVIEW_CHARS = 120
const MAX_TEXT_CHARS = 5_000_000
const MAX_CELL_CHARS = 500
const MAX_TREE_CHILDREN = 1000
const MAX_INLINE_ARRAY = 12

"""
    viewkind(x) -> Symbol

Which viewer shows `x` in a detail tab: `:text`, `:grid` (vectors and matrices),
`:table` (anything that supports Tables.jl) or `:tree` (fields of a struct, entries
of a dictionary or tuple). Add a method for your own types to change it.
"""
function viewkind(x)
    x isa AbstractString && return :text
    x isa Union{Number,AbstractChar,Symbol,Nothing,Missing,Function,Module,Type} && return :text
    if x isa AbstractArray
        Tables.istable(x) && return :table
        return ndims(x) <= 2 ? :grid : :text
    end
    _istable(x) && return :table
    x isa Union{AbstractDict,NamedTuple,Tuple,Pair} && return :tree
    T = typeof(x)
    isstructtype(T) && fieldcount(T) > 0 && return :tree
    return :text
end

_istable(x) = try
    Tables.istable(x)
catch
    false
end

"""
    showvariable(name::Symbol, value) -> Bool

Whether the variable `name` appears in the explorer. By default functions, modules,
types and compiler-generated names are hidden.
"""
function showvariable(name::Symbol, @nospecialize(value))
    s = String(name)
    startswith(s, '#') && return false
    value isa Union{Function,Module,Type,Core.TypeofVararg} && return false
    return true
end

typestring(@nospecialize(x)) = _truncate(sprint(show, typeof(x); context = :compact => true), MAX_PREVIEW_CHARS)

"""
    sizestring(x) -> String

The text in the Size column of the variable list.
"""
function sizestring(@nospecialize(x))
    if x isa AbstractArray
        return join(size(x), "×")
    elseif x isa AbstractString
        n = length(x)
        return n == 1 ? "1 char" : "$n chars"
    elseif _istable(x)
        info = table_dims(x)
        info === nothing && return ""
        return "$(info[1])×$(info[2])"
    elseif x isa AbstractDict || x isa AbstractSet
        n = length(x)
        return n == 1 ? "1 entry" : "$n entries"
    elseif x isa Union{Tuple,NamedTuple}
        return string(length(x))
    end
    return ""
end

"""
    preview(x) -> String

The one-line text in the Value column of the variable list.
"""
function preview(@nospecialize(x))
    s = try
        if x isa AbstractArray && (length(x) > MAX_INLINE_ARRAY || ndims(x) > 2)
            summary(x)
        elseif !(x isa AbstractArray) && !(x isa AbstractString) && _istable(x) && !(x isa NamedTuple)
            summary(x)
        else
            sprint(show, x; context = (:compact => true, :limit => true, :displaysize => (10, 200)))
        end
    catch err
        "<error showing value: $(typeof(err))>"
    end
    return _truncate(replace(s, r"\s*\n\s*" => " "), MAX_PREVIEW_CHARS)
end

function _truncate(s::AbstractString, n::Integer)
    length(s) <= n && return String(s)
    return String(first(s, n - 1)) * "…"
end

"The full text shown in a text tab."
function text_content(@nospecialize(x))
    s = if x isa AbstractString
        String(x)
    else
        try
            sprint(show, MIME"text/plain"(), x; context = (:limit => true, :displaysize => (2000, 250)))
        catch err
            "<error showing value: $(sprint(showerror, err))>"
        end
    end
    truncated = ncodeunits(s) > MAX_TEXT_CHARS
    if truncated
        s = String(first(s, MAX_TEXT_CHARS))
    end
    return s, truncated
end

# ---------------------------------------------------------------------------
# Cell values sent to the grid

"Convert one value to something JSON can carry, for a grid or table cell."
function cellvalue(@nospecialize(v))
    if v isa Bool
        return v
    elseif v isa Union{Int8,Int16,Int32,UInt8,UInt16,UInt32}
        return Int64(v)
    elseif v isa Union{Int64,UInt64,Int128,UInt128,BigInt}
        return abs(v) <= 2^53 ? Int64(v) : string(v)
    elseif v isa AbstractFloat
        return isfinite(v) ? Float64(v) : string(v)
    elseif v isa AbstractString
        return _truncate(v, MAX_CELL_CHARS)
    elseif v === missing
        return "missing"
    elseif v === nothing
        return "nothing"
    end
    s = try
        sprint(show, v; context = (:compact => true, :limit => true))
    catch
        "<error>"
    end
    return _truncate(replace(s, '\n' => ' '), MAX_CELL_CHARS)
end

isnumericcolumn(T::Type) = T !== Union{} && nonmissingtype(T) <: Real
isfloatcolumn(T::Type) = T !== Union{} && nonmissingtype(T) <: AbstractFloat

# ---------------------------------------------------------------------------
# Grids: vectors and matrices

function grid_info(x::AbstractArray)
    nr = size(x, 1)
    nc = ndims(x) == 1 ? 1 : size(x, 2)
    return Dict{String,Any}(
        "nrows" => nr,
        "ncols" => nc,
        "ndims" => ndims(x),
        "rowfirst" => isempty(axes(x, 1)) ? 1 : Int(first(axes(x, 1))),
        "colfirst" => ndims(x) == 1 ? 1 : Int(isempty(axes(x, 2)) ? 1 : first(axes(x, 2))),
        "numeric" => isnumericcolumn(eltype(x)),
        "float" => isfloatcolumn(eltype(x)),
        "eltype" => sprint(show, eltype(x); context = :compact => true),
    )
end

"Rows `r0:r1-1` and columns `c0:c1-1` (counted from 0) of a vector or matrix."
function grid_slice(x::AbstractArray, r0::Integer, r1::Integer, c0::Integer, c1::Integer)
    nr = size(x, 1)
    nc = ndims(x) == 1 ? 1 : size(x, 2)
    r0, r1 = clamp(r0, 0, nr), clamp(r1, 0, nr)
    c0, c1 = clamp(c0, 0, nc), clamp(c1, 0, nc)
    rax = axes(x, 1)
    rows = Vector{Vector{Any}}(undef, max(r1 - r0, 0))
    for (k, i) in enumerate(r0+1:r1)
        ri = rax[i]
        row = Vector{Any}(undef, max(c1 - c0, 0))
        for (m, j) in enumerate(c0+1:c1)
            idx = ndims(x) == 1 ? (ri,) : (ri, axes(x, 2)[j])
            row[m] = isassigned(x, idx...) ? cellvalue(x[idx...]) : "#undef"
        end
        rows[k] = row
    end
    return rows
end

# ---------------------------------------------------------------------------
# Tables: anything Tables.jl supports

"(rows, columns) of a table, or `nothing` when it can't be worked out cheaply."
function table_dims(x)
    try
        cols = Tables.columns(x)
        names = Tables.columnnames(cols)
        isempty(names) && return (0, 0)
        return (length(Tables.getcolumn(cols, first(names))), length(names))
    catch
        return nothing
    end
end

function table_info(cols)
    names = collect(Tables.columnnames(cols))
    nrows = isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    columns = map(names) do n
        col = Tables.getcolumn(cols, n)
        Dict{String,Any}(
            "name" => string(n),
            "eltype" => sprint(show, eltype(col); context = :compact => true),
            "numeric" => isnumericcolumn(eltype(col)),
            "float" => isfloatcolumn(eltype(col)),
        )
    end
    return Dict{String,Any}("nrows" => nrows, "ncols" => length(names), "columns" => columns)
end

"""
Rows `r0:r1-1` and columns `c0:c1-1` (counted from 0) of a table's columns. With
`rows`, a sorted or filtered list of rows from [`table_rows`](@ref), they count
positions in that list.
"""
function table_slice(cols, r0::Integer, r1::Integer, c0::Integer, c1::Integer; rows = nothing)
    names = collect(Tables.columnnames(cols))
    nc = length(names)
    nr = rows !== nothing ? length(rows) : nc == 0 ? 0 : length(Tables.getcolumn(cols, first(names)))
    r0, r1 = clamp(r0, 0, nr), clamp(r1, 0, nr)
    c0, c1 = clamp(c0, 0, nc), clamp(c1, 0, nc)
    columns = [Tables.getcolumn(cols, names[j]) for j in c0+1:c1]
    out = Vector{Vector{Any}}(undef, max(r1 - r0, 0))
    for (k, i) in enumerate(r0+1:r1)
        row = rows === nothing ? i : rows[i]
        out[k] = Any[_tablecell(col, row) for col in columns]
    end
    return out
end

function _tablecell(col, i)
    idx = firstindex(col) + i - 1
    return isassigned(col, idx) ? cellvalue(col[idx]) : "#undef"
end

# ---------------------------------------------------------------------------
# Trees: fields of structs, entries of dictionaries and tuples
#
# A path is a list of steps from a variable to a value inside it. Each step is
# `{"f": i}` (field i), `{"k": i}` (value of the i-th dictionary entry),
# `{"i": i}` (element i of a tuple or pair), `{"a": [i]}` or `{"a": [i, j]}` (the
# element of a vector or matrix at row position i and column position j) or
# `{"t": [i, j]}` (the cell of a table at row i, in its original order, and column j),
# all counted from 1. Positions, not indices, so offset arrays work too.

function children(@nospecialize(x))
    out = Dict{String,Any}[]
    total = 0
    if x isa AbstractDict
        total = length(x)
        for (i, (k, v)) in enumerate(x)
            i > MAX_TREE_CHILDREN && break
            push!(out, _child(_truncate(cellvalue_string(k), MAX_PREVIEW_CHARS), v, Dict("k" => i)))
        end
    elseif x isa NamedTuple
        total = length(x)
        for (i, k) in enumerate(keys(x))
            i > MAX_TREE_CHILDREN && break
            push!(out, _child(string(k), x[i], Dict("i" => i)))
        end
    elseif x isa Union{Tuple,Pair}
        total = length(x)
        for i in 1:min(total, MAX_TREE_CHILDREN)
            push!(out, _child(string(i), x[i], Dict("i" => i)))
        end
    else
        T = typeof(x)
        total = fieldcount(T)
        for i in 1:min(total, MAX_TREE_CHILDREN)
            label = string(fieldname(T, i))
            if isdefined(x, i)
                push!(out, _child(label, getfield(x, i), Dict("f" => i)))
            else
                push!(out, Dict{String,Any}("label" => label, "type" => string(fieldtype(T, i)),
                    "preview" => "#undef", "kind" => "text", "expandable" => false, "step" => nothing))
            end
        end
    end
    return Dict{String,Any}("children" => out, "total" => total)
end

cellvalue_string(@nospecialize(k)) = k isa AbstractString ? repr(k) : sprint(show, k; context = :compact => true)

function _child(label, @nospecialize(v), step)
    kind = viewkind(v)
    return Dict{String,Any}(
        "label" => label,
        "type" => typestring(v),
        "size" => sizestring(v),
        "preview" => preview(v),
        "kind" => string(kind),
        "expandable" => kind === :tree,
        "step" => step,
    )
end

"Follow `path` from `x` to the value it names."
function resolve_path(@nospecialize(x), path)
    for step in path
        if haskey(step, "f")
            x = getfield(x, Int(step["f"]))
        elseif haskey(step, "i")
            x = x[Int(step["i"])]
        elseif haskey(step, "k")
            i = Int(step["k"])
            x = last(first(Iterators.drop(x, i - 1)))
        elseif haskey(step, "a")
            p = Int.(step["a"])
            x = if length(p) == 1 && ndims(x) == 1
                x[axes(x, 1)[p[1]]]
            elseif length(p) == 2 && ndims(x) == 2
                x[axes(x, 1)[p[1]], axes(x, 2)[p[2]]]
            else
                throw(ArgumentError("a $(ndims(x))-dimensional array has no element $(Tuple(p))"))
            end
        elseif haskey(step, "t")
            i, j = Int.(step["t"])
            if x isa AbstractVector
                # A vector of rows: index the row, without building the columns.
                x = Tables.getcolumn(x[firstindex(x)+i-1], j)
            else
                cols = Tables.columns(x)
                col = Tables.getcolumn(cols, collect(Tables.columnnames(cols))[j])
                x = col[firstindex(col)+i-1]
            end
        else
            throw(ArgumentError("unknown path step $step"))
        end
    end
    return x
end

# ---------------------------------------------------------------------------
# What a tab needs to start showing a value

"""
    describe(x) -> Dict

Everything a detail tab needs before it requests data: the viewer, type, size,
and for text the full contents.
"""
function describe(@nospecialize(x); tablecache = nothing)
    kind = viewkind(x)
    d = Dict{String,Any}(
        "kind" => string(kind),
        "type" => typestring(x),
        "size" => sizestring(x),
        "summary" => try
            summary(x)
        catch
            typestring(x)
        end,
    )
    if kind === :text
        s, truncated = text_content(x)
        d["text"] = s
        d["truncated"] = truncated
    elseif kind === :grid
        merge!(d, grid_info(x))
    elseif kind === :table
        cols = tablecache === nothing ? Tables.columns(x) : tablecache(x)
        merge!(d, table_info(cols))
        d["namedtuple"] = x isa NamedTuple   # its cells are written `t.col[i]`
    elseif kind === :tree
        s, truncated = text_content(x)
        d["text"] = _truncate(s, 20_000)
        merge!(d, children(x))
    end
    return d
end
