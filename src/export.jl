# Copying a value to the clipboard and exporting it to a file.
#
# Vectors, matrices and tables are written as delimited text: tab-separated for the
# clipboard, which spreadsheets paste into cells, and CSV for files. Everything else is
# written as text: strings as they are, other values as the REPL would print them, but
# in full.

"Copies bigger than this many cells are refused; exporting to a file has no limit."
const MAX_COPY_CELLS = 5_000_000
const MAX_COPY_BYTES = 100_000_000

"Whether `x` is written as delimited text (`true`) or as plain text."
function istabular(@nospecialize(x))
    kind = _viewkind(x)
    return kind === :table || (kind === :grid && ndims(x) <= 2)
end

"The text of one field: full precision, and empty for `missing` and `nothing`."
function fieldtext(@nospecialize(v))
    v isa AbstractString && return v
    (v === missing || v === nothing) && return ""
    return try
        sprint(print, v)
    catch
        "<error>"
    end
end

# CSV quotes a field holding a comma, quote or line break. Tab-separated text, which is
# pasted rather than parsed, quotes only what a spreadsheet would misread: tabs, line
# breaks and a leading quote. So `say "hi"` pastes into a text editor as it is.
function _needsquotes(s::AbstractString, delim::Char)
    if delim == '\t'
        return startswith(s, '"') || any(c -> c == '\t' || c == '\n' || c == '\r', s)
    end
    return any(c -> c == delim || c == '"' || c == '\n' || c == '\r', s)
end

function write_field(io::IO, @nospecialize(v), delim::Char)
    # Printed numbers never hold a delimiter, quote or line break: skip the checks.
    v isa Union{Integer,AbstractFloat} && return (print(io, v); nothing)
    s = fieldtext(v)
    if _needsquotes(s, delim)
        write(io, '"', replace(s, '"' => "\"\""), '"')
    else
        write(io, s)
    end
    return
end

"""
    write_delimited(io, x, delim; rows = nothing)

Write a vector, matrix or table as delimited text. Tables get a header row of column
names. For tables, `rows` picks and orders the rows (see [`table_rows`](@ref)).
"""
function write_delimited(io::IO, x, delim::Char; rows = nothing, cols = nothing)
    if _viewkind(x) === :grid
        _write_grid(io, x, delim)
    else
        _write_table(io, cols === nothing ? tablecolumns(x) : cols, delim, rows)
    end
    return
end

function _write_grid(io::IO, x::AbstractArray, delim::Char)
    if isremote(x)
        # In blocks of about a million cells, so a big array needn't fit in memory twice.
        for rows in Iterators.partition(1:size(x, 1), max(1, 1_000_000 ÷ max(1, size(x, 2))))
            _write_grid(io, hostread(x, _at(axes(x, 1), rows), axes(x)[2:end]...), delim)
        end
        return
    end
    for i in axes(x, 1)
        if ndims(x) == 1
            write_field(io, isassigned(x, i) ? x[i] : "#undef", delim)
        else
            for (k, j) in enumerate(axes(x, 2))
                k > 1 && write(io, delim)
                write_field(io, isassigned(x, i, j) ? x[i, j] : "#undef", delim)
            end
        end
        write(io, '\n')
    end
    return
end

function _write_table(io::IO, cols, delim::Char, rows)
    names = collect(Tables.columnnames(cols))
    columns = [hostcopy(Tables.getcolumn(cols, n)) for n in names]
    for (k, n) in enumerate(names)
        k > 1 && write(io, delim)
        write_field(io, string(n), delim)
    end
    write(io, '\n')
    nr = isempty(columns) ? 0 : length(first(columns))
    for i in (rows === nothing ? (1:nr) : rows)
        for (k, col) in enumerate(columns)
            k > 1 && write(io, delim)
            j = firstindex(col) + i - 1
            write_field(io, isassigned(col, j) ? col[j] : "#undef", delim)
        end
        write(io, '\n')
    end
    return
end

"The columns of a vector, matrix or table, and the numbers of the rows and columns in `range`."
function _range_parts(x, range, rows, cols)
    if _viewkind(x) === :grid
        nr, nc = size(x, 1), size(x, 2)
        column = j -> ndims(x) == 1 ? x : view(x, :, _at(axes(x, 2), j))
    else
        names = collect(Tables.columnnames(cols))
        nc = length(names)
        nr = rows !== nothing ? length(rows) : nc == 0 ? 0 : length(Tables.getcolumn(cols, first(names)))
        column = j -> Tables.getcolumn(cols, names[j])
    end
    picked = get(range, "cols", nothing)
    js = picked === nothing ? collect(1:nc) : Int[Int(j) + 1 for j in picked]
    all(j -> 1 <= j <= nc, js) || throw(ArgumentError("the selection has columns that no longer exist"))
    return column, clamp(Int(range["r0"]), 0, nr)+1:clamp(Int(range["r1"]), 0, nr), js
end

range_cells(x, range; rows = nothing, cols = nothing) = ((_, is, js) = _range_parts(x, range, rows, cols); length(is) * length(js))

"""
    write_range(io, x, range; rows = nothing, cols = nothing)

Write a block of cells of a vector, matrix or table as tab-separated text, without column
names. `range` has the rows `r0:r1-1`, counted from 0 in the order shown, and the list of
columns `cols`, by default all.
"""
function write_range(io::IO, x, range; rows = nothing, cols = nothing)
    column, shown, js = _range_parts(x, range, rows, cols)
    is = rows === nothing ? shown : rows[shown]
    columns = map(js) do j
        col = column(j)
        isremote(col) || return col
        # Only the rows asked for, if they are next to each other.
        return is isa AbstractUnitRange ? hostread(col, _at(axes(col, 1), is)) : hostcopy(col)[is]
    end
    remote = [isremote(column(j)) for j in js]
    for (r, i) in enumerate(is)
        for (k, col) in enumerate(columns)
            k > 1 && write(io, '\t')
            at = remote[k] ? r : firstindex(col) + i - 1
            write_field(io, isassigned(col, at) ? col[at] : "#undef", '\t')
        end
        write(io, '\n')
    end
    return
end

"Write any value as text: a string as it is, anything else as `show` prints it, in full."
function write_text(io::IO, @nospecialize(x))
    if x isa AbstractString
        write(io, x)
    else
        show(IOContext(io, :limit => false), MIME"text/plain"(), x isa AbstractArray ? hostcopy(x) : x)
        write(io, '\n')
    end
    return
end

"Number of cells a copy of `x` would hold, to refuse copies too big for the clipboard."
function copy_cells(@nospecialize(x), cols, rows)
    _viewkind(x) === :grid && return length(x)
    names = collect(Tables.columnnames(cols))
    nr = rows !== nothing ? length(rows) : isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    return nr * max(length(names), 1)
end

"A file name for `title`, such as `df.csv` for `df` or `d_key_.txt` for `d[key]`."
function export_filename(title::AbstractString, @nospecialize(x); ext = x isa Picture ? picture_extension(x) : istabular(x) ? ".csv" : ".txt")
    base = replace(String(title), r"[\\/:*?\"<>|,\[\]\s\x00-\x1f]+" => "_")
    base = strip(base, ['_', '.'])
    isempty(base) && (base = "variable")
    return string(base, ext)
end

# ---------------------------------------------------------------------------
# Julia code

"""
    write_julia(io, x; rows = nothing, cols = nothing)

Write Julia code that rebuilds `x`, for pasting into the REPL: what `repr` prints, in
full. A table that doesn't print as code, such as a DataFrame, is written as a named
tuple of columns, passed to its type when `Main` knows that type:
`DataFrame((a = [1, 2], b = ["x", "y"]))`. With `rows`, a table is written with only
those rows, in that order.
"""
function write_julia(io::IO, @nospecialize(x); rows = nothing, cols = nothing)
    io = IOContext(_CodeIO(io), :limit => false)
    x isa AbstractArray && _axislabels(x) === nothing && (x = hostcopy(x))
    istable = _viewkind(x) === :table
    if istable && _isinfinite_table(x)
        code = rows === nothing ? _shortcode(x) : nothing
        code === nothing || return (write(io, code); nothing)
        cols === nothing && (cols = tablecolumns(x))
    elseif !istable || (rows === nothing && !(x isa Union{DerivedTable,TableBlock}))
        code = _code(x)
        if !istable || parses_as_julia(code)
            write(io, code)
            return
        end
    end
    if x isa AbstractVector
        # A vector of rows, such as named tuples, prints as code already.
        show(io, rows === nothing ? x : x[firstindex(x) .- 1 .+ rows])
    else
        nt = _column_tuple(cols === nothing ? tablecolumns(x) : cols, rows)
        x isa TableBlock && (x = _blocksource(x))
        T = typeof(x)
        if x isa Union{NamedTuple,AbstractDict,AbstractVector}
            _show_columns(io, nt)
        elseif isdefined(Main, nameof(T)) && getglobal(Main, nameof(T)) === T.name.wrapper
            print(io, nameof(T), '(')
            _show_columns(io, nt)
            print(io, ')')
        else
            _show_columns(io, nt)
        end
    end
    return
end

"""
An `IO` for Julia code, to which numbers are printed so that they keep their type and all their digits. `show` prints
`big"0.1"` as a `Float64` and `Int8(1)` as an `Int`.
"""
struct _CodeIO <: IO
    io::IO
end
Base.unsafe_write(c::_CodeIO, p::Ptr{UInt8}, n::UInt) = unsafe_write(c.io, p, n)
Base.write(c::_CodeIO, b::UInt8) = write(c.io, b)

"The code of `x` as a string (see [`showcode`](@ref))."
_code(@nospecialize(x)) = sprint(io -> showcode(IOContext(_CodeIO(io), :limit => false), x))

const _CodeContext = IOContext{_CodeIO}

# In an array such as `Int8[1, 2]` the type is there already.
_istyped(io::IO, T::Type) = get(io, :typeinfo, Any) === T

function Base.show(io::_CodeContext, x::Union{Int8,Int16,Int32,Int128})
    # A literal of this size is an `Int128`.
    plain = _istyped(io, typeof(x)) || x isa Int128 && !(typemin(Int64) <= x <= typemax(Int64))
    plain ? print(io, string(x)) : print(io, typeof(x), '(', string(x), ')')
    return
end
Base.show(io::_CodeContext, x::BigInt) = _istyped(io, BigInt) ? print(io, string(x)) : print(io, "big\"", string(x), '"')
function Base.show(io::_CodeContext, x::BigFloat)
    # `big"…"` has the precision that is set where it runs, by default 256.
    precision(x) == 256 ? print(io, "big\"", string(x), '"') : print(io, "BigFloat(\"", string(x), "\"; precision = ", precision(x), ')')
    return
end
# `show` would write `im` right after the parts, as in `Int8(1)im`.
function Base.show(io::_CodeContext, z::Complex{<:Union{Int8,Int16,Int32,Int128,BigInt,BigFloat}})
    !(real(z) isa Union{BigInt,BigFloat}) && _istyped(io, typeof(z)) && return print(io, string(z))
    parts = IOContext(io, :typeinfo => Any)
    print(parts, "Complex(")
    show(parts, real(z))
    print(parts, ", ")
    show(parts, imag(z))
    print(parts, ')')
    return
end

"""
    showcode(io, x)

Print Julia code that rebuilds `x`. Add a method for a type whose `show` doesn't.
"""
showcode(io::IO, @nospecialize(x)) = show(io, x)
# `show` misprints some arrays whose indices don't start at 1.
showcode(io::IO, x::AbstractArray) = show(io, x isa AbstractRange || !_isoffset(x) ? x : _plainarray(x))

# As `show` prints a named tuple, but with the code of each column.
function _show_columns(io::IO, nt::NamedTuple)
    isempty(nt) && return show(io, nt)
    print(io, '(')
    for (k, (name, col)) in enumerate(pairs(nt))
        k > 1 && print(io, ", ")
        Base.show_sym(io, name)
        print(io, " = ")
        showcode(io, col)
    end
    print(io, length(nt) == 1 ? ",)" : ")")
    return
end

function _column_tuple(cols, rows)
    names = Tuple(Symbol.(Tables.columnnames(cols)))
    vecs = map(names) do n
        col = hostcopy(Tables.getcolumn(cols, n))
        rows === nothing ? collect(col) : col[firstindex(col) .- 1 .+ rows]
    end
    return NamedTuple{names}(vecs)
end

"Whether `code` parses as one Julia expression. Very long code is assumed to."
function parses_as_julia(code::AbstractString)
    ncodeunits(code) > 10_000_000 && return true
    ex = Meta.parse(code; raise = false)
    return !(ex isa Expr && ex.head in (:error, :incomplete))
end
