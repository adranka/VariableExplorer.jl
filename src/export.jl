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
istabular(@nospecialize(x)) = viewkind(x) in (:grid, :table)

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
    if viewkind(x) === :grid
        _write_grid(io, x, delim)
    else
        _write_table(io, cols === nothing ? Tables.columns(x) : cols, delim, rows)
    end
    return
end

function _write_grid(io::IO, x::AbstractArray, delim::Char)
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
    columns = [Tables.getcolumn(cols, n) for n in names]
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

"Write any value as text: a string as it is, anything else as `show` prints it, in full."
function write_text(io::IO, @nospecialize(x))
    if x isa AbstractString
        write(io, x)
    else
        show(IOContext(io, :limit => false), MIME"text/plain"(), x)
        write(io, '\n')
    end
    return
end

"Number of cells a copy of `x` would hold, to refuse copies too big for the clipboard."
function copy_cells(@nospecialize(x), cols, rows)
    viewkind(x) === :grid && return length(x)
    names = collect(Tables.columnnames(cols))
    nr = rows !== nothing ? length(rows) : isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    return nr * max(length(names), 1)
end

"A file name for `title`, such as `df.csv` for `df` or `d_key_.txt` for `d[key]`."
function export_filename(title::AbstractString, @nospecialize(x))
    base = replace(String(title), r"[\\/:*?\"<>|\[\]\s\x00-\x1f]+" => "_")
    base = strip(base, ['_', '.'])
    isempty(base) && (base = "variable")
    return string(base, istabular(x) ? ".csv" : ".txt")
end
