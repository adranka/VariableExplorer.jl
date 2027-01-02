# How each value is described in the variable list and shown in a detail tab.
#
# Everything here is overridable per type: define a method of `viewkind`, `preview`,
# `sizestring` or `showvariable` for your own type to change how it appears. What else can be
# overridden is in docs/src/extending.md.

const MAX_PREVIEW_CHARS = 120
const MAX_TEXT_CHARS = 5_000_000
const MAX_CELL_CHARS = 500
const MAX_TREE_CHILDREN = 1000   # entries on one page of a tree
const MAX_DIGITS = 10_000         # of a `BigInt` or `BigFloat` in the list, a cell or inside another value
const MAX_TEXT_DIGITS = 100_000   # of one in its own tab
const MAX_INLINE_ARRAY = 12
const MAX_INLINE_TUPLE = 32

"""
    showas(x)

The value to show in place of `x`, by default `x` itself. Add a method for a type that stands for
an array or table but isn't one, and return one that wraps it.
"""
showas(@nospecialize(x)) = x
# A variable that a closure captured is in a box if it is assigned again.
showas(b::Core.Box) = isdefined(b, :contents) ? b.contents : b

"""
    viewkind(x) -> Symbol

Which viewer shows `x` in a detail tab: `:text`, `:grid` (arrays),
`:table` (anything that supports Tables.jl) or `:tree` (fields of a struct, entries
of a dictionary, set or tuple). Add a method for your own types to change it.

A table that has only rows, and no columns, is shown by its fields, as reading the rows of a database
cursor uses them up. If those of your type can be read again, return `:table` for it.
"""
function viewkind(x)
    x isa AbstractString && return :text
    x isa Function && return holdsdata(x) ? :tree : :text
    x isa Union{Number,AbstractChar,Symbol,Nothing,Missing,Module,Type} && return :text
    if x isa AbstractArray
        # Only a vector of rows is a table, not a matrix of them, nor a vector with keys,
        # which can be shown as either (see `ArrayTable`).
        return ndims(x) == 1 && _istable(x) && _axislabels(x) === nothing ? :table : :grid
    end
    x isa AbstractSet && return :tree
    _istable(x) && !_isragged(x) && !_readsonce(x) && return :table
    x isa Union{AbstractDict,NamedTuple,Tuple,Pair} && return :tree
    _istextual(x) && return :text
    T = typeof(x)
    isstructtype(T) && fieldcount(T) > 0 && return :tree
    return :text
end

# Types such as `Date`, `UUID` and `VersionNumber`, whose values can be read from text.
_hastryparse(::Type{T}) where {T} = hasmethod(tryparse, Tuple{Type{T},String})

# Whether `string(x)` says all there is to know about `x`, so that it can stand for it.
_istextual(@nospecialize(x)) = _hastryparse(typeof(x)) && try
    isequal(tryparse(typeof(x), string(x)), x)
catch
    false
end

_istable(x) = try
    Tables.istable(x)
catch
    false
end

"Whether `x` is a table whose rows may be gone once they are read, such as a database cursor."
_readsonce(@nospecialize(x)) = !(x isa AbstractVector) && _istable(x) && try
    !Tables.columnaccess(x)
catch
    true
end

# Tables.jl counts any named tuple or dictionary of vectors as a table, even when the
# vectors differ in length. A table view would hide the end of the longer ones.
_isragged(@nospecialize(x)) = x isa Union{NamedTuple,AbstractDict} && !allequal(length(v) for v in values(x))

"""
    showvariable(name::Symbol, value) -> Bool

Whether the variable `name` appears in the explorer. By default functions, modules,
types and compiler-generated names are hidden. A function that holds data, such as the variables that
a closure captured, does appear. The constants that `@enum` defines for its values are hidden too, but not
other variables that hold one of them.
"""
function showvariable(name::Symbol, @nospecialize(value))
    s = String(name)
    startswith(s, '#') && return false
    value isa Function && return holdsdata(value)
    value isa Enum && return name !== Symbol(value)
    return !(value isa Union{Module,Type,Core.TypeofVararg})
end

# The type of a closure has a name that Julia made up.
# Types defined in a Pluto notebook are shown without the module it runs in.
typestring(@nospecialize(x)) = isclosure(x) ? "Function" : _typetext(typeof(x))
_typetext(@nospecialize(T)) = _truncate(replace(sprint(show, T; context = :compact => true), r"(Main\.)?var\"workspace#\d+\"\." => ""), MAX_PREVIEW_CHARS)

"""
    sizestring(x) -> String

The text in the Size column of the variable list.
"""
function sizestring(@nospecialize(x))
    if x isa AbstractArray
        return _sizetext(size(x))
    elseif x isa AbstractString
        n = length(x)
        return n == 1 ? "1 char" : "$n chars"
    elseif _istable(x) && !_isragged(x)
        info = table_dims(x)
        info === nothing && return ""
        return _sizetext(info)
    elseif x isa AbstractDict || x isa AbstractSet
        n = length(x)
        return n == 1 ? "1 entry" : "$n entries"
    elseif x isa Union{Tuple,NamedTuple}
        return string(nfields(x))
    end
    return ""
end

"""
    preview(x) -> String

The one-line text in the Value column of the variable list.
"""
function preview(@nospecialize(x))
    s = try
        if isclosure(x)
            _closuretext(x)
        elseif x isa AbstractRange && _isinfinite(x)
            _show_start(x, 4000)
        elseif x isa AbstractArray && (length(x) > MAX_INLINE_ARRAY || ndims(x) > 2)
            summary(x)
        elseif !(x isa AbstractArray) && !(x isa AbstractString) && _istable(x) && !_isragged(x) && !(x isa NamedTuple)
            summary(x)
        else
            # More than enough for the preview, even if line breaks are then collapsed.
            x isa AbstractArray ? _show_short(hostcopy(_unlabeled(x))) : _show_start(x, 4000)
        end
    catch err
        "<error showing value: $(typeof(err))>"
    end
    return _truncate(replace(s, r"\s*\n\s*" => " "), MAX_PREVIEW_CHARS)
end

"""
The type, size, preview and viewer of a value, as the variable list and trees show them.
If a method for its type throws, the usual one is called, and if that does too it gets a placeholder,
so that it can't take the others down. What was slow before is left out (see slow.jl).

`partial` gets what is known before the preview, in case that never ends.
"""
function listinfo(@nospecialize(x); partial::Ref{Any} = Ref{Any}(nothing))
    level = slowlevel(x)
    level >= 2 && return _typeinfo(x)
    basic = @timed _basicinfo(x)
    shown, info = basic.value
    partial[] = info
    if level == 1
        _owntime(basic) > SLOW_PREVIEW && mark_slow!(x, 2)
        return copy(info)
    end
    text = @timed _attempt(_preview, shown, "<error showing value>")
    slowest = max(_owntime(basic), _owntime(text))
    if slowest > SLOW_PREVIEW
        mark_slow!(x, _owntime(basic) > SLOW_PREVIEW ? 2 : 1, slowest > VERY_SLOW_PREVIEW)
    else
        _mark_fast!(x)
    end
    return merge(info, Dict{String,Any}("preview" => text.value))
end

"What the list shows of a value of which even the size takes long to find out."
_typeinfo(@nospecialize(x)) = Dict{String,Any}("type" => _attempt(typestring, x, "?"), "size" => "",
    "preview" => SLOW_TEXT, "kind" => "text", "tabular" => false)

"The value that is shown for `x`, and what the list shows of it, except for the preview."
function _basicinfo(@nospecialize(x))
    x = try
        _showas(x)
    catch
        x
    end
    return x, Dict{String,Any}(
        "type" => _attempt(typestring, x, "?"),
        "size" => _attempt(_sizestring, x, ""),
        "preview" => SLOW_TEXT,
        "kind" => _attempt(v -> string(_viewkind(v)), x, "text"),
        "tabular" => _attempt(v -> string(istabular(v)), x, "false") == "true",
    )
end

_unlabeled(x::AbstractArray) = (l = _axislabels(x); l === nothing ? x : l.data)

_attempt(f, @nospecialize(x), fallback::String) = try
    String(f(x))
catch err
    @debug "VariableExplorer: can't describe a value" f exception = (err, catch_backtrace())
    fallback
end

"An `IO` that keeps the first `limit` bytes and then throws, to stop whatever is printing."
mutable struct _LimitedIO <: IO
    buf::IOBuffer
    limit::Int
    full::Bool
end

struct _LimitReached <: Exception end

function Base.unsafe_write(io::_LimitedIO, p::Ptr{UInt8}, n::UInt)
    room = io.limit - position(io.buf)
    unsafe_write(io.buf, p, min(n, UInt(room)))
    n <= room && return Int(n)
    io.full = true
    throw(_LimitReached())
end
Base.write(io::_LimitedIO, b::UInt8) = write(io, Ref(b))

# Converting a number with millions of digits to text takes seconds, so say only how long it is.
Base.show(io::IOContext{_LimitedIO}, x::BigInt) = print(io, _numbertext(x, get(io, :maxdigits, MAX_DIGITS)))
# The compact form is rounded to a few digits, so it is fast.
Base.show(io::IOContext{_LimitedIO}, x::BigFloat) = get(io, :compact, false)::Bool ?
    invoke(show, Tuple{IO,BigFloat}, io, x) : print(io, _numbertext(x, get(io, :maxdigits, MAX_DIGITS)))

_numbertext(x::Integer, limit::Integer = MAX_DIGITS) = string(x)
_numbertext(x::BigInt, limit::Integer = MAX_DIGITS) = _toolong(x, limit) ? "<BigInt, about $(_roughcount(_roughdigits(x))) digits>" : string(x)
_numbertext(x::BigFloat, limit::Integer = MAX_DIGITS) = _toolong(x, limit) ?
    "<BigFloat $(sprint(show, x; context = :compact => true)), about $(_roughcount(_roughdigits(x))) digits>" : string(x)

# Counting them exactly is slow too, but not in base 2.
_roughdigits(x::BigInt) = ndigits(x; base = 2) * log10(2)
_roughdigits(x::BigFloat) = precision(x) * log10(2)

"Whether `x` is or has a `BigInt` or `BigFloat` with more than `limit` digits, which are then not shown."
_toolong(x::BigInt, limit::Integer) = _roughdigits(x) > limit
_toolong(x::BigFloat, limit::Integer) = isfinite(x) && !iszero(x) && _roughdigits(x) > limit
_toolong(x::Rational, limit::Integer) = _toolong(numerator(x), limit) || _toolong(denominator(x), limit)
_toolong(x::Complex, limit::Integer) = _toolong(real(x), limit) || _toolong(imag(x), limit)
_toolong(@nospecialize(x), limit::Integer) = false

"A big number in words, such as `9.5 million`."
function _roughcount(n::Real)
    n = round(n; sigdigits = 2)
    size, word = n >= 1e9 ? (1e9, "billion") : n >= 1e6 ? (1e6, "million") : (1e3, "thousand")
    q = n / size
    return string(isinteger(q) ? Int(q) : q, ' ', word)
end

"What `show` prints for `x`, all of it except for the digits of very long numbers."
function _show_all(@nospecialize(x), mime...; context...)
    io = _LimitedIO(IOBuffer(), typemax(Int), false)
    show(IOContext(io, context...), mime..., x)
    return String(take!(io.buf))
end

"""
What `show` prints for `x`, up to about `limit` bytes and then `…`. Printing stops there,
so a huge string costs no more than a short one, also inside a struct or tuple.
"""
function _show_start(@nospecialize(x), limit::Integer)
    io = _LimitedIO(IOBuffer(), limit, false)
    try
        _show_value(IOContext(io, :compact => true, :limit => true, :displaysize => (10, 200)), x)
    catch
        io.full || rethrow()
    end
    s = String(take!(io.buf))
    io.full || return s
    # The limit can fall inside a character.
    return String(s[1:prevind(s, end)]) * "…"
end

# `show` is compiled for each tuple type, which takes seconds for a tuple of hundreds of
# mixed types and minutes for thousands. So print the elements of a long one separately.
function _show_value(io::IO, @nospecialize(x))
    _haslongtuple(x) || return show(io, x)
    print(io, '(')
    for i in 1:nfields(x)
        i > 1 && print(io, ", ")
        if x isa NamedTuple
            Base.show_sym(io, fieldname(typeof(x), i))
            print(io, " = ")
        end
        _show_value(io, getfield(x, i))
    end
    print(io, nfields(x) == 1 ? ",)" : ")")
    return
end

# Compiling `show` for a tuple also covers the tuples stored inside it.
_haslongtuple(@nospecialize(x)) = x isa Union{Tuple,NamedTuple} &&
    (_islongtuple(x) || any(i -> _haslongtuple(getfield(x, i)), 1:nfields(x)))

_islongtuple(@nospecialize(x)) = x isa Union{Tuple,NamedTuple} && nfields(x) > MAX_INLINE_TUPLE

function _truncate(s::AbstractString, n::Integer)
    # Not `length(s) <= n`, which reads all of a long string.
    isempty(Iterators.drop(s, n)) && return String(s)
    return String(first(s, n - 1)) * "…"
end

"Whether the text `s` is too long to show in full."
_iscut(s::AbstractString) = ncodeunits(s) > MAX_TEXT_CHARS && !isempty(Iterators.drop(s, MAX_TEXT_CHARS))

"The full text shown in a text tab."
function text_content(@nospecialize(x))
    s = if x isa AbstractString
        String(x)
    else
        try
            _show_all(x, MIME"text/plain"(); limit = true, displaysize = (2000, 250), maxdigits = MAX_TEXT_DIGITS)
        catch err
            "<error showing value: $(sprint(showerror, err))>"
        end
    end
    truncated = _iscut(s)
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
        # JavaScript numbers are exact only up to 2^53.
        return -2^53 <= v <= 2^53 ? Int64(v) : _numbertext(v)
    elseif v isa Union{Float16,Float32,Float64}
        return isfinite(v) ? Float64(v) : string(v)
    elseif v isa BigFloat
        # As text unless a Float64 holds it exactly.
        f = Float64(v)
        return isfinite(f) && f == v ? f : _numbertext(v)
    elseif v isa AbstractString
        return _truncate(v, MAX_CELL_CHARS)
    elseif v === missing
        return "missing"
    elseif v === nothing
        return "nothing"
    end
    plain = _plainvalue(v)
    plain === v || return cellvalue(plain)
    s = try
        if _hastryparse(typeof(v))
            string(v)       # 2024-01-31 rather than Date("2024-01-31"), and easier to edit
        else
            _show_all(v; compact = true, limit = true)
        end
    catch
        "<error>"
    end
    return _truncate(replace(s, '\n' => ' '), MAX_CELL_CHARS)
end

isnumericcolumn(T::Type) = _holds(T, Real)
isfloatcolumn(T::Type) = _holds(T, AbstractFloat)

# Whether the values of a column, apart from `missing` and `nothing`, are all of type `S`.
function _holds(T::Type, S::Type)
    P = _plaintype(T)
    return P !== Union{} && P <: S
end

# The type without `Missing` and `Nothing`.
_plaintype(::Type{T}) where {T} = Base.nonnothingtype(nonmissingtype(T))

# ---------------------------------------------------------------------------
# Grids: vectors, matrices, and two-dimensional slices of arrays with more dimensions

"What the window needs to show `x`. With more than two dimensions it picks the slice."
function grid_info(x::AbstractArray)
    nr = size(x, 1)
    nc = ndims(x) == 1 ? 1 : size(x, 2)
    return merge!(element_info(x), Dict{String,Any}(
        "nrows" => nr,
        "ncols" => nc,
        "ndims" => ndims(x),
        "rowfirst" => isempty(axes(x, 1)) ? 1 : Int(first(axes(x, 1))),
        "colfirst" => ndims(x) == 1 ? 1 : Int(isempty(axes(x, 2)) ? 1 : first(axes(x, 2))),
        "dims" => collect(Int, size(x)),
        "firsts" => [isempty(ax) ? 1 : Int(first(ax)) for ax in axes(x)],
    ))
end

"""
The matrix, sharing memory with `x`, whose rows run along dimension `r` and columns along
dimension `c`. `positions` has a position, counted from 1, for every dimension; those for
`r` and `c` are ignored.
"""
function array_slice(x::AbstractArray, positions, r::Integer, c::Integer)
    n = ndims(x)
    length(positions) == n && 1 <= r <= n && 1 <= c <= n && r != c ||
        throw(ArgumentError("invalid slice of a $n-dimensional array"))
    isempty(x) && return Matrix{eltype(x)}(undef, 0, size(x, c))
    inds = ntuple(d -> d == r || d == c ? Colon() : _at(axes(x, d), Int(positions[d])), n)
    s = view(x, inds...)
    return r < c ? s : PermutedDimsArray(s, (2, 1))
end

"Rows `r0:r1-1` and columns `c0:c1-1` (counted from 0) of a vector or matrix."
function grid_slice(x::AbstractArray, r0::Integer, r1::Integer, c0::Integer, c1::Integer)
    ndims(x) <= 2 || throw(ArgumentError("pick a slice of a $(ndims(x))-dimensional array first"))
    x = unitless(x)
    nr = size(x, 1)
    nc = ndims(x) == 1 ? 1 : size(x, 2)
    r0, r1 = clamp(r0, 0, nr), clamp(r1, 0, nr)
    c0, c1 = clamp(c0, 0, nc), clamp(c1, 0, nc)
    if isremote(x)
        ranges = ndims(x) == 1 ? (_at(axes(x, 1), r0+1:r1),) : (_at(axes(x, 1), r0+1:r1), _at(axes(x, 2), c0+1:c1))
        # The block holds only what was asked for, so it is sliced in full.
        return grid_slice(hostread(x, ranges...), 0, r1 - r0, 0, c1 - c0)
    end
    rax = axes(x, 1)
    rows = Vector{Vector{Any}}(undef, max(r1 - r0, 0))
    for (k, i) in enumerate(r0+1:r1)
        ri = _at(rax, i)
        row = Vector{Any}(undef, max(c1 - c0, 0))
        for (m, j) in enumerate(c0+1:c1)
            idx = ndims(x) == 1 ? (ri,) : (ri, _at(axes(x, 2), j))
            row[m] = isassigned(x, idx...) ? cellvalue(x[idx...]) : "#undef"
        end
        rows[k] = row
    end
    return rows
end

# ---------------------------------------------------------------------------
# Tables: anything Tables.jl supports

"""
The columns of a table. Those of a vector of rows are collected from its elements, and columns
without an end are cut short. Throws an error rather than use up the rows of `x` (see `_readsonce`).
"""
function tablecolumns(x)
    _check_readable(x)
    return _readcolumns(x)
end

_check_readable(@nospecialize(x)) = _readsonce(x) && _viewkind(x) !== :table &&
    throw(ArgumentError("reading the rows of this table may use them up"))

function _readcolumns(x)
    cols = Tables.columns(x isa AbstractVector ? hostcopy(x) : x)
    _endless(cols) || return cols
    names = collect(Symbol, Tables.columnnames(cols))
    return ColumnTable(names, AbstractVector[finitepart(Tables.getcolumn(cols, n)) for n in names])
end

_endless(cols) = (names = Tables.columnnames(cols); !isempty(names) && isinf(length(Tables.getcolumn(cols, first(names)))))

"Whether the table `x` has columns without an end. Only one that keeps columns can."
_isinfinite_table(x) = !(x isa AbstractVector) && Tables.columnaccess(x) && _endless(Tables.columns(x))

"""
(rows, columns) of a table, or `nothing` when it can't be worked out cheaply. Only tables
that keep columns are measured: collecting the rows of another source, such as a database
cursor, could use them up.
"""
function table_dims(x)
    try
        Tables.columnaccess(x) || return nothing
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
        merge!(element_info(col), Dict{String,Any}(
            "name" => string(n),
            "time" => _holds(eltype(col), Union{Date,DateTime}),
        ))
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
    columns = [unitless(Tables.getcolumn(cols, names[j])) for j in c0+1:c1]
    # The cells of remote columns, read in one go.
    blocks = map(columns) do col
        isremote(col) || return nothing
        rows === nothing && return hostread(col, _at(axes(col, 1), r0+1:r1))
        return hostcopy(col)[rows[r0+1:r1]]
    end
    out = Vector{Vector{Any}}(undef, max(r1 - r0, 0))
    for (k, i) in enumerate(r0+1:r1)
        row = rows === nothing ? i : rows[i]
        out[k] = Any[isremote(col) ? cellvalue(block[k]) : _tablecell(col, row) for (col, block) in zip(columns, blocks)]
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
# `{"f": i}` (field i), `{"k": id}` (value of the dictionary entry whose key has that
# `_keyid`; the order of entries changes as a dictionary grows), `{"e": id}` (the element
# of a set with that `_keyid`),
# `{"i": i}` (element i of a tuple or pair), `{"a": [i, j, …]}` (the element
# of an array at a position in each dimension), `{"s": [i, j, …], "r": r, "c": c}` (a
# matrix cut from an array with more dimensions, see `array_slice`) or
# `{"t": [i, j]}` (the cell of a table at row i, in its original order, and column j),
# all counted from 1. `{"row": i}` and `{"col": j}` are a row and a column of a matrix, or of a table,
# where `j` is the name of the column. `{"rows": [i, j], "cols": …}` is a block of cells of either (see `block_step`). `{"p": layout}` is a pivot table of a table, and `{"d": …}` the rows
# behind one of its cells (see `pivot_step`). `{"v": "table"}` is an array with names or keys
# as a table (see `ArrayTable`), or the picture of a plot or image (see `Picture`). `{"section": name}` is a
# section of a value (see `sections`), and `{"read": true}` the rows that were read from a table that may
# have them only once, or the elements of an iterator (see `read_rows!`). Positions, not indices, so offset arrays work too.

struct EntryGone <: Exception end
Base.showerror(io::IO, ::EntryGone) = print(io, "this entry no longer exists")

# Text, because a hash doesn't fit a JavaScript number. An `IdDict` or `IdSet` can hold keys
# that are equal but not identical.
_keyid(d::Union{AbstractDict,AbstractSet}, @nospecialize(k)) =
    string(d isa Union{IdDict,Base.IdSet} ? objectid(k) : hash(k); base = 16)

function _element(s::AbstractSet, id::AbstractString)
    for v in s
        _keyid(s, v) == id && return v
    end
    throw(EntryGone())
end

_entry(d::AbstractDict, id::AbstractString) = last(_find_entry(d, id))

"The key with that `_keyid` and its value."
function _find_entry(d::AbstractDict, id::AbstractString)
    for (k, v) in d
        _keyid(d, k) == id && return k, v
    end
    throw(EntryGone())
end

"""
    children(x, from = 0) -> Dict

One page, of up to `MAX_TREE_CHILDREN`, of the entries, elements or fields of `x`. It is
the page holding entry `from` (counted from 0), or the last one if there are fewer.
"""
function children(@nospecialize(x), from::Integer = 0)
    total = x isa Union{AbstractDict,AbstractSet} ? length(x) : nfields(x)
    entry = clamp(from, 0, max(total - 1, 0))
    start = entry - entry % MAX_TREE_CHILDREN
    page(itr) = _treepage(itr, start)
    out = if x isa AbstractDict
        Dict{String,Any}[_child(_truncate(cellvalue_string(k), MAX_PREVIEW_CHARS), v, Dict("k" => _keyid(x, k))) for (k, v) in page(x)]
    elseif x isa AbstractSet
        Dict{String,Any}[_child("∋", v, Dict("e" => _keyid(x, v))) for v in page(x)]
    else
        Dict{String,Any}[_fieldchild(x, i) for i in page(1:total)]
    end
    return Dict{String,Any}("children" => out, "total" => total, "from" => start, "pagesize" => MAX_TREE_CHILDREN)
end

# A comprehension over a dictionary makes an array of its length and fills it without checking bounds. If a
# background task adds entries meanwhile, that writes past the end and can crash Julia. So this adds them one by one.
function _treepage(itr, start::Integer)
    out = Any[]
    for x in Iterators.take(Iterators.drop(itr, start), MAX_TREE_CHILDREN)
        push!(out, x)
    end
    return out
end

"Field `i` of a struct, or element `i` of a tuple, named tuple or pair."
function _fieldchild(@nospecialize(x), i::Int)
    x isa Union{Tuple,Pair} && return _child(string(i), getfield(x, i), Dict("i" => i))
    T = typeof(x)
    label = _fieldlabel(x, i)
    x isa NamedTuple && return _child(label, getfield(x, i), Dict("i" => i))
    isdefined(x, i) && return _child(label, getfield(x, i), Dict("f" => i))
    return Dict{String,Any}("label" => label, "type" => string(fieldtype(T, i)),
        "preview" => "#undef", "kind" => "text", "expandable" => false, "step" => nothing)
end

cellvalue_string(@nospecialize(k)) = k isa AbstractString ? repr(k) : _show_all(k; compact = true)

function _child(label, @nospecialize(v), step)
    info = listinfo(v)
    info["label"] = label
    info["expandable"] = info["kind"] == "tree"
    info["step"] = step
    return info
end

_element_at(x, idx...) = isremote(x) ? something(readcell(x, idx...)) : x[idx...]

"Row `i`, counted from 1, of a matrix, or of a table as a named tuple."
function _row(@nospecialize(x), i::Int)
    _viewkind(x) === :table || return view(_matrix(x), _at(axes(x, 1), i), :)
    x isa AbstractVector && return _element_at(x, firstindex(x) + i - 1)
    cols = Tables.columns(x)
    names = Tuple(Symbol.(Tables.columnnames(cols)))
    return NamedTuple{names}(map(names) do n
        col = Tables.getcolumn(cols, n)
        checkbounds(col, firstindex(col) + i - 1)
        something(readcell(col, firstindex(col) + i - 1), Symbol("#undef"))
    end)
end

"Column `j`, counted from 1, of a matrix, or the one named `j` of a table."
_column(@nospecialize(x), j::Integer) = view(_matrix(x), :, _at(axes(x, 2), Int(j)))
function _column(@nospecialize(x), name::AbstractString)
    _viewkind(x) === :table || throw(EntryGone())
    cols = tablecolumns(x)
    Symbol(name) in Symbol.(Tables.columnnames(cols)) || throw(EntryGone())
    return Tables.getcolumn(cols, Symbol(name))
end

_matrix(@nospecialize(x)) = x isa AbstractMatrix ? x : throw(EntryGone())

_notread(@nospecialize(x)) = throw(ArgumentError("What was read is no longer kept. To read what is left, open the variable again."))

"The value of a path step `{\"a\": …}` or `{\"t\": …}`: what a cell of an array or table holds."
function cell_step(@nospecialize(x), step)
    if haskey(step, "a")
        p = Int.(step["a"])
        length(p) == ndims(x) ||
            throw(ArgumentError("a $(ndims(x))-dimensional array has no element $(Tuple(p))"))
        return _element_at(x, map(_at, axes(x), Tuple(p))...)
    end
    i, j = Int.(step["t"])
    # A vector of rows: index the row, without building the columns.
    x isa AbstractVector && return Tables.getcolumn(_element_at(x, firstindex(x) + i - 1), j)
    _check_readable(x)
    cols = Tables.columns(x)
    col = Tables.getcolumn(cols, collect(Tables.columnnames(cols))[j])
    return _element_at(col, firstindex(col) + i - 1)
end

"""
Follow `path` from `x` to the value it names. `pivot` makes pivot tables, `section` the
sections of a value and `block` blocks of cells, or they find them in a cache. `rows` finds the rows
that were read from a table before.
"""
function resolve_path(@nospecialize(x), path; pivot = pivot_step, section = (x, name) -> find_section(section_list(x), name), block = block_step, rows = _notread)
    for (k, step) in enumerate(path)
        x = finitepart(_showas(x))
        if haskey(step, "f")
            x = getfield(x, Int(step["f"]))
        elseif haskey(step, "i")
            x = x[Int(step["i"])]
        elseif haskey(step, "k")
            x = _entry(x, step["k"])
        elseif haskey(step, "e")
            x = _element(x, step["e"])
        elseif haskey(step, "a") || haskey(step, "t")
            x = cell_step(x, step)
        elseif haskey(step, "s")
            x = array_slice(x, step["s"], Int(step["r"]), Int(step["c"]))
        elseif haskey(step, "rows")
            x = block(x, step)
        elseif haskey(step, "read")
            x = rows(x)
        elseif haskey(step, "row")
            x = _row(x, Int(step["row"]))
        elseif haskey(step, "col")
            x = _column(x, step["col"])
        elseif haskey(step, "section")
            v = section(x, step["section"])
            # A tab of the section itself goes back to `x`, but there is nothing inside it any more.
            v === nothing && section_parent(path) != k - 1 && throw(EntryGone())
            v === nothing || (x = something(v))
        elseif haskey(step, "v")
            x = tableview(x)
        elseif haskey(step, "p") || haskey(step, "d")
            x = pivot(x, step)
        else
            throw(ArgumentError("unknown path step $step"))
        end
    end
    return finitepart(_showas(x))
end

# ---------------------------------------------------------------------------
# What a tab needs to start showing a value

"""
    describe(x) -> Dict

Everything a detail tab needs before it requests data: the viewer, type, size,
for text the full contents, and for a tree the page of entries that holds entry `from`.
"""
function describe(@nospecialize(x); tablecache = nothing, from::Integer = 0)
    try
        return _describe(x, _viewkind(x), tablecache, from)
    catch err
        # The usual display wouldn't say what is wrong with a layout, or would read a file bit by bit.
        (err isa EntryGone || x isa Union{PivotOutput,DerivedTable,TableBlock} || isremote(x)) && rethrow()
        _failed_method(describe, x, err)
    end
    d = try
        x isa AbstractArray || nfields(x) == 0 ? _describe(x, :text, nothing, 0) : _describe(x, :tree, nothing, from)
    catch
        _describe(x, :text, nothing, 0)
    end
    return d
end

function _describe(@nospecialize(x), kind::Symbol, tablecache, from::Integer)
    d = Dict{String,Any}(
        "kind" => string(kind),
        "type" => _attempt(typestring, x, "?"),
        "size" => _attempt(_sizestring, x, ""),
        "summary" => try
            summary(x)
        catch
            _attempt(typestring, x, "?")
        end,
    )
    if kind === :text
        s, truncated = text_content(x)
        d["text"] = s
        d["truncated"] = truncated
        merge!(d, _extra(style_info, x))
    elseif kind === :grid
        merge!(d, grid_info(x), _extra(label_info, x), _extra(view_info, x))
        note = indices_note(x)
        note === nothing || (d["note"] = haskey(d, "note") ? "$note · $(d["note"])" : note)
    elseif kind === :table
        cols = tablecache === nothing ? tablecolumns(x) : tablecache(x)
        merge!(d, table_info(cols))
        _isinfinite_table(x) && (d["note"] = "showing the first $(d["nrows"]) rows")
        d["namedtuple"] = x isa NamedTuple   # its cells are written `t.col[i]`
        x isa PivotTable && foreach(merge!, d["columns"], x.info)
        if x isa DerivedTable
            a = x.array
            # To find the element that a row stands for.
            merge!(d, view_info(a), Dict{String,Any}("labeled" => x isa ArrayTable, "type" => typestring(a), "size" => _sizestring(a),
                "dims" => collect(Int, size(a)), "firsts" => grid_info(a)["firsts"]))
        end
    elseif kind === :tree
        s = _haslongtuple(x) ? _show_start(x, 20_000) : first(text_content(x))
        d["text"] = _truncate(s, 20_000)
        merge!(d, children(x, from))
    elseif kind === :image
        merge!(d, picture_info(x), view_info(x.value))
    end
    if kind in (:text, :tree)
        merge!(d, _extra(view_info, x))
        # To offer to read the rows.
        _readsonce(x) && !(x isa AbstractChannel) && (d["readsonce"] = true)
        _isiterator(x) && (d["iterator"] = true)
    end
    return d
end
