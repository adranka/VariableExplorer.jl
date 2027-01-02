# Editing values from the window.
#
# A cell of a vector, matrix or table column is set in place, so every reference to the
# same array sees the change. A top-level number, string, symbol or character variable
# is rebound, as if you had typed `x = …` in the REPL. A field of a mutable struct is set as by
# `x.field = …`, so a type's own `setproperty!` can check or refuse the value.
#
# What the user types is parsed as a literal (`2.5`, `missing`, `:sym`, `"text"`) and
# never evaluated, so the window can't run code. Types with a `tryparse` method, such as
# `Date`, are read with that.

struct EditError <: Exception
    msg::String
end
Base.showerror(io::IO, e::EditError) = print(io, e.msg)

const SCALAR_TYPES = Union{Number,AbstractString,Symbol,AbstractChar,Missing,Nothing}

"""
    editable(mod, name, path, x) -> Bool

Whether the tab showing `x`, found at `path` inside the variable `name` of `mod`, lets
the user edit it.
"""
function editable(mod::Module, name::AbstractString, path, @nospecialize(x))
    kind = _viewkind(x)
    kind === :grid && return isremote(x) ? canstore(x) : _hassetindex(x isa FinitePart ? x.array : x)
    kind === :table && return _columnar(x)
    if kind === :text
        return isempty(path) && _typeable(x) && !isconst(mod, Symbol(name))
    end
    return false
end

"""
Whether elements of `x` can be set: its type has a `setindex!` method, and so does that of the array it
wraps. Without one, as for a range, the method for any `AbstractArray` is found, which only throws.
"""
function _hassetindex(x::AbstractArray)
    T = typeof(x)
    fallback = which(setindex!, Tuple{AbstractArray,Any,Vararg{Any}})
    own = any((ntuple(_ -> Int, ndims(x)), (Int,))) do I
        try
            which(setindex!, Tuple{T,eltype(T),I...}) !== fallback
        catch
            true        # ambiguous, so there are others
        end
    end
    own || return false
    p = parent(x)
    return !(p isa AbstractArray) || typeof(p) === T || _hassetindex(p)
end

"Whether `x` is a single value that can be typed, and that the window shows in full."
_typeable(@nospecialize(x)) = (x isa Union{SCALAR_TYPES,Enum} || _istextual(x)) && !_lossytext(x) && !_cuttext(x) && !_toolong(x, MAX_TEXT_DIGITS)

"""
Whether `x` is a mutable struct that is shown as its fields. Those of Julia's own objects are left alone,
except for a `Ref` or `Atomic`: a changed field of a lock or an `IOBuffer` can block or crash Julia.
"""
_hasfields(@nospecialize(x)) = ismutable(x) && !(x isa Union{AbstractDict,AbstractSet}) &&
    (x isa Union{Ref,Threads.Atomic} || !_isjulias(typeof(x))) && _viewkind(x) === :tree

"Whether the values of the dictionary `d` can be replaced, as by `d[key] = value`."
_hassetentry(d::AbstractDict) = hasmethod(setindex!, Tuple{typeof(d),valtype(d),keytype(d)})
# The method of these is for whatever they are made of, such as the keyword arguments of a function.
_hassetentry(d::Base.Pairs) = (a = values(d); a isa AbstractArray && _hassetindex(a))

"The value of `key` in `d` as `Some(value)`, or `nothing` if it has none."
entry_content(d::AbstractDict, @nospecialize(key)) = haskey(d, key) ? Some(d[key]) : nothing

"""
Whether the entry of `d`, whose values can be replaced, with this key and value holds one that can be typed. Not if the
key isn't found, as after a change of the key itself: setting it would add another entry.
"""
function editable_entry(d::AbstractDict, @nospecialize(key), @nospecialize(v))
    _viewkind(v) === :text && _typeable(v) && _showas(v) === v || return false
    return try
        found = entry_content(d, key)
        found !== nothing && something(found) === v
    catch
        false
    end
end

"Whether the cell of the array `a` at `idx`, which can be edited, holds a value that can be typed in a tab of its own."
function editable_cell(a, idx)
    cell = readcell(a, idx...)
    cell === nothing && return false
    v = something(cell)
    return _viewkind(v) === :text && _typeable(v) && _showas(v) === v
end

"Whether the type `T` is defined by Julia itself or its standard library."
function _isjulias(T::Type)
    m = Base.moduleroot(parentmodule(T))
    return m === Core || m === Base || isdir(joinpath(Sys.STDLIB, String(nameof(m))))
end

"Whether field `i` of the mutable struct `x` holds a value that can be typed, and `x.field = …` is what sets it."
function editable_field(@nospecialize(x), i::Integer)
    T = typeof(x)
    1 <= i <= fieldcount(T) && !isconst(T, Int(i)) && isdefined(x, Int(i)) || return false
    v = getfield(x, Int(i))
    _viewkind(v) === :text && _typeable(v) && _showas(v) === v || return false
    name = fieldname(T, Int(i))
    return try
        # A type can have properties other than its fields.
        name in propertynames(x) && getproperty(x, name) === v
    catch
        false
    end
end

# Only a table that keeps its own columns can be edited: the columns of a vector of rows
# are copies, so an edit to them would be lost, as are those of a pivot table. The table of
# an array with keys, or of its stored values, is read-only too: its grid can be edited.
_columnar(@nospecialize(x)) = !(x isa Union{AbstractVector,PivotOutput,DerivedTable}) && (x isa NamedTuple || Tables.columnaccess(x))

# The rows of a sorted or filtered block can be others after an edit.
_columnar(b::TableBlock) = b.rows isa AbstractUnitRange && _columnar(b.table)

# The window can't show bytes that aren't valid text, so saving would replace them.
_lossytext(@nospecialize(x)) = x isa AbstractString && !isvalid(x)

# Nor is a text edited that is too long to send to it in full.
_cuttext(@nospecialize(x)) = x isa AbstractString && _iscut(x)

"The text an editor starts with for a scalar variable: without its unit, if it has one."
edit_text(@nospecialize(x)) = (u = _columnunit(typeof(x))) !== nothing ? repr(u.strip(x)) :
    x isa AbstractString ? String(x) : x isa SCALAR_TYPES ? repr(x) : x isa Enum ? _celltext(x) : string(x)

# ---------------------------------------------------------------------------
# Parsing what was typed

"""
    parse_value(T, s) -> value

Turn the text `s` into a value that can be stored where values of type `T` go. Text for
a string column is taken as typed, without quotes; types with a `tryparse` method, such as
`Date`, are read with it; that of an `Enum` is the name of a value; anything else is parsed as a literal. Throws an `EditError` when `s` isn't a value of type `T`.
"""
function parse_value(::Type{T}, s::AbstractString) where {T}
    t = strip(s)
    t == "missing" && Missing <: T && return missing
    t == "nothing" && Nothing <: T && return nothing
    S = _plaintype(T)
    S === Union{} && throw(EditError("only `$(Missing <: T ? "missing" : "nothing")` can be stored here, not `$t`"))
    if S <: AbstractString
        return _convert(T, String(s), t)
    elseif S <: AbstractChar && length(s) == 1
        return _convert(T, first(s), t)
    elseif S <: Symbol
        # One that isn't a name is shown as `Symbol("a b")`.
        v = _literal(t)
        v isa Symbol && return v
        return Symbol(startswith(t, ':') ? t[nextind(t, 1):end] : t)
    elseif S === Bool && t in ("TRUE", "FALSE")      # as copied from a spreadsheet
        return t == "TRUE"
    elseif isconcretetype(S) && S <: Enum
        return _pick(_enumvalues(S), s, T)
    elseif isconcretetype(S) && _hastryparse(S)
        v = try
            tryparse(S, t)
        catch
            nothing
        end
        v === nothing || return _check_range(S, v, _saysinf(t), t)
        S <: Union{Number,AbstractChar} || throw(_invalid(S, t))
    end
    v = _literal(t)
    if v === _NOT_LITERAL
        _overflows(t) && S <: AbstractFloat && throw(_outofrange(S, t))
        _overflows(t) && throw(EditError("`$t` is too large for a number. To store it as text, type it in quotes."))
        # In a column that can hold any value, text that isn't a literal is a string.
        String <: T && return String(s)
        S <: AbstractArray && throw(EditError("a $(_typename(S)) can't be typed in a cell"))
        throw(_invalid(S, t; plain = typeintersect(S, SCALAR_TYPES) !== Union{}))
    end
    return _convert(T, v, t)
end

# `plain` says whether any value of type `S` can be typed. Those of others, such as a struct or a color, are copied as the
# code that makes them, as are some numbers of other packages.
function _invalid(S::Type, t; plain::Bool = true)
    plain && !occursin(r"^[\w.]+(\{.*\})?\(.*\)$"s, t) && return EditError("`$t` isn't a valid $(_typename(S))$(_example(S))")
    return EditError("`$(_truncate(t, 80))` can't be read as a value of type $(_typename(S)). Only plain values can be typed or pasted, " *
                     "such as numbers, text and dates, as the window never runs code. Set it from the REPL instead.")
end

# How to type a date or time, whose format isn't obvious.
_example(::Type) = ""
_example(::Type{Date}) = ". Type it like 2024-01-31."
_example(::Type{Time}) = ". Type it like 13:45:00."
_example(::Type{DateTime}) = ". Type it like 2024-01-31T13:45:00."

_typename(::Type{T}) where {T} = sprint(show, T; context = :compact => true)

function _convert(::Type{T}, v, t) where {T}
    v isa T && return v
    S = _plaintype(T)
    x = try
        convert(T, v)
    catch
        v isa Integer && S <: Integer && S !== Bool && throw(_outofrange(S, t))
        throw(EditError("`$t` can't be converted to $(_typename(S))"))
    end
    return v isa Number ? _check_range(S, x, isinf(v), t) : x
end

# A number too large for a floating point type turns into `Inf`, where one too large for an integer type throws.
_check_range(S, x, inf::Bool, t) = x isa Union{AbstractFloat,Complex} && isinf(x) && !inf ? throw(_outofrange(S, t)) : x
_saysinf(t) = occursin(r"inf"i, t)
_outofrange(S, t) = EditError("`$t` is out of range for $(_typename(S))")

struct _NotLiteral end
const _NOT_LITERAL = _NotLiteral()

"The value of a literal such as `2.5`, `-3`, `1//2`, `1 + 2im`, `\"text\"`, `:sym`, `Symbol(\"a b\")`, `'c'` or `missing`."
function _literal(t::AbstractString)
    ex = try
        Meta.parse(t; raise = false)
    catch
        return _NOT_LITERAL
    end
    return _literal_value(ex)
end

const BIG_LITERALS = Dict{Symbol,DataType}(Symbol("@int128_str") => Int128, Symbol("@uint128_str") => UInt128, Symbol("@big_str") => BigInt)

# Whether `t`, which isn't a literal, looks like a number with an exponent. Its type can't hold it then, as with `1e400`.
_overflows(t::AbstractString) = occursin(r"^[+-]?(\d+(_\d+)*\.?(\d+(_\d+)*)?|\.\d+(_\d+)*)[eEf][+-]?\d+$", t)

function _literal_value(ex)
    ex isa Union{Number,AbstractString,AbstractChar} && return ex
    ex isa QuoteNode && ex.value isa Symbol && return ex.value
    if ex isa Symbol
        ex === :missing && return missing
        ex === :nothing && return nothing
        ex === :Inf && return Inf
        ex === :NaN && return NaN
        return _NOT_LITERAL
    end
    if Meta.isexpr(ex, :call, 2) && ex.args[1] in (:-, :+)
        v = _literal_value(ex.args[2])
        v isa Number && return ex.args[1] === :- ? -v : v
    end
    if Meta.isexpr(ex, :call, 3) && ex.args[1] === :(//)
        a, b = _literal_value(ex.args[2]), _literal_value(ex.args[3])
        a isa Integer && b isa Integer && !iszero(b) && return a // b
    end
    # What a symbol that isn't a name prints as.
    Meta.isexpr(ex, :call, 2) && ex.args[1] === :Symbol && ex.args[2] isa String && return Symbol(ex.args[2])
    if Meta.isexpr(ex, :call, 3) && ex.args[1] === :* && ex.args[3] === :im
        b = _literal_value(ex.args[2])
        b isa Real && return complex(zero(b), b)
    elseif Meta.isexpr(ex, :call, 3) && ex.args[1] in (:+, :-)
        a, b = _literal_value(ex.args[2]), _literal_value(ex.args[3])
        # Not `a - b`, which loses the sign of a zero.
        a isa Real && b isa Complex && return complex(a, ex.args[1] === :- ? -imag(b) : imag(b))
    end
    # An integer that doesn't fit an `Int` is parsed as a call of one of these, with its digits.
    if Meta.isexpr(ex, :macrocall, 3) && ex.args[1] isa GlobalRef && ex.args[1].mod === Core && ex.args[3] isa String
        T = get(BIG_LITERALS, ex.args[1].name, nothing)
        T === nothing || return something(tryparse(T, replace(ex.args[3], '_' => "")), _NOT_LITERAL)
    end
    return _NOT_LITERAL
end

# ---------------------------------------------------------------------------
# Changing values

"""
    set_cell!(x, row, col, text) -> new value

Set the cell at position `row` (counted from 1, in the original order) and column `col`
(counted from 0) of a vector, matrix or table to the value `text` stands for.
"""
function set_cell!(@nospecialize(x), row::Integer, col::Integer, text::AbstractString)
    a, idx = _cell_location(x, row, col)
    _store!(a, _parse_element(a, idx, text), idx)
    return something(readcell(a, idx...))
end

function _parse_element(a, idx, text)
    values = _choices(a)
    values === nothing || return _pick(values, text, eltype(a))
    u = _columnunit(eltype(a))
    u === nothing || return _parse_with_unit(u, eltype(a), text)
    _check_array_cell(a, idx, text)
    n = _parse_as_number(a, idx, text)
    n === nothing || return n
    v = parse_value(_edittype(a, idx), text)
    v isa AbstractString && _plaintype(eltype(a)) !== String || return v
    cell = readcell(a, idx...)
    return cell === nothing ? v : _liketext(something(cell), v)
end

# The elements of an array in a cell are edited in a tab of its own. It can only be replaced here, by a literal that the
# cell can hold, such as `missing`. Other text, such as `[1, 2]`, would be stored as a string in a column of any value.
function _check_array_cell(a, idx, text)
    T = eltype(a)
    typeintersect(T, AbstractArray) === Union{} && return
    cell = readcell(a, idx...)
    cell !== nothing && something(cell) isa AbstractArray || return
    v = _literal(strip(text))
    v === _NOT_LITERAL || _plaintype(T) <: AbstractArray && !(v isa T) || return
    throw(EditError("this cell holds a $(_typename(typeof(something(cell)))), which can't be edited here. " *
                    "To edit its elements, right click the cell and choose \"Open cell in new tab\"."))
end

function _pick(values, text, T)
    t = strip(text)
    for v in values
        (_celltext(v) in (text, t) || v isa Enum && string(v) == t) && return v
    end
    t == "missing" && Missing <: T && return missing
    t == "nothing" && Nothing <: T && return nothing
    throw(EditError("`$t` isn't one of the values that this can have"))
end

# The unit may be typed too.
function _parse_with_unit(u, T, text)
    n = parse_value(Union{u.number,typeintersect(T, Union{Missing,Nothing})}, chopsuffix(strip(text), u.label))
    return n === missing || n === nothing ? n : u.attach(n)
end

# Numbers of these types keep their type if the new value fits it, also where any value can be stored.
const KEPT_NUMBERS = Union{Integer,AbstractFloat,Complex}

"The number that `text` stands for, of the type of the one in the cell now, or `nothing` if there is none or `text` doesn't fit it."
function _parse_as_number(a, idx, text)
    isconcretetype(_plaintype(eltype(a))) && return nothing
    cell = readcell(a, idx...)
    v = cell === nothing ? nothing : something(cell)
    # As a `Bool`, 1 would be `true`.
    v isa KEPT_NUMBERS && !(v isa Bool) || return nothing
    return try
        parse_value(typeof(v), text)
    catch err
        err isa EditError || rethrow()
        nothing
    end
end

# The type to read a new value as. A cell of a column that can hold any value keeps its type
# if that is an `Enum` or has a `tryparse` method: a `Date` must not turn into a string.
function _edittype(a, idx)
    T = eltype(a)
    isconcretetype(_plaintype(T)) && return T
    cell = readcell(a, idx...)
    cell === nothing && return T
    v = something(cell)
    v isa SCALAR_TYPES || !(v isa Enum || _hastryparse(typeof(v))) ? T : Union{typeof(v),typeintersect(T, Union{Missing,Nothing})}
end

"""
Throw an `EditError` unless the cell still holds `shown`, the cell value the window has.
The variable's version can't tell: an in-place edit of a long array doesn't change it.
"""
function check_shown(@nospecialize(x), row::Integer, col::Integer, shown)
    a, idx = _cell_location(x, row, col)
    _holds(a, readcell(a, idx...), shown) || throw(EditError(_CELL_CHANGED))
    return
end

"Whether `cell`, which `readcell` read from the array `a`, is what the window shows as `shown`."
function _holds(a, cell, shown)
    cell === nothing && return isequal(shown, "#undef")
    v = something(cell)
    _lossytext(v) && throw(EditError("this text holds bytes that aren't valid UTF-8, so it can't be edited here"))
    # `==` because JavaScript has one number type: 1.0 comes back as 1.
    return shownvalue(a, v) == shown
end

const _CELL_CHANGED = "this cell changed since this tab loaded it. The tab now shows its new value."

"The array that stores a cell, and the cell's index in it."
function _cell_location(@nospecialize(x), row::Integer, col::Integer)
    kind = _viewkind(x)
    if kind === :grid
        ndims(x) <= 2 || throw(EditError("pick a slice of the array first"))
        nc = ndims(x) == 1 ? 1 : size(x, 2)
        (1 <= row <= size(x, 1) && 0 <= col < nc) || throw(EditError("no cell at row $row, column $(col + 1)"))
        i = _at(axes(x, 1), row)
        return x, (ndims(x) == 1 ? (i,) : (i, _at(axes(x, 2), col + 1)))
    elseif kind === :table && _columnar(x)
        names = collect(Tables.columnnames(Tables.columns(x)))
        0 <= col < length(names) || throw(EditError("no column $(col + 1)"))
        c = Tables.getcolumn(Tables.columns(x), names[col+1])
        # Make sure the column is the table's own storage, not a copy made for us.
        Tables.getcolumn(Tables.columns(x), names[col+1]) === c ||
            throw(EditError("this kind of table can't be edited in place"))
        1 <= row <= length(c) || throw(EditError("no row $row"))
        return c, (firstindex(c) + row - 1,)
    end
    throw(EditError("this value can't be edited"))
end

function _store!(a, v, idx)
    isremote(a) && !canstore(a) && throw(EditError("single elements of a $(nameof(typeof(a))) can't be changed"))
    try
        isremote(a) ? remotestore!(a, v, idx...) : a[idx...] = v
    catch err
        throw(EditError("can't change it: " * sprint(showerror, err)))
    end
    return
end

# ---------------------------------------------------------------------------
# Changing many cells at once, to paste, fill or clear them
#
# Everything is read and checked first, and only then stored, so that a value that doesn't fit leaves all cells as they were.

"The cells at the indices `at` of the array `a`, which may be a column of a table: what they hold, as `readcell` gives it, and the new values."
struct ColumnEdit
    a::AbstractArray
    at::Vector{Tuple}
    old::Vector{Union{Nothing,Some}}
    new::Vector{Any}
end

"More cells than this aren't changed at once, as the REPL has to wait for it."
const MAX_EDIT_CELLS = 1_000_000

"""
    set_cells!(x, rows, cols, text; check, ready) -> Vector{ColumnEdit}

Set the cells in the rows `rows` (counted from 1, in the original order) and columns `cols` (counted from 0) of a vector,
matrix or table. `text(k, m)` is what the one in the `k`-th of the rows and `m`-th of the columns is set to, or `nothing`
to clear it (see `_blank_value`). `check(k, m, a, old)` can throw an error for what the cell holds now. `ready` is
called once all values are checked, right before the first is stored. If one can't be stored, those before it get their old value back.
"""
function set_cells!(@nospecialize(x), rows::AbstractVector{<:Integer}, cols::AbstractVector{<:Integer}, text; check = Returns(nothing), ready = Returns(nothing))
    (isempty(rows) || isempty(cols)) && throw(EditError("no cells to change"))
    length(rows) * length(cols) > MAX_EDIT_CELLS && throw(EditError("these are too many cells to change at once ($(length(rows) * length(cols))). The most is $MAX_EDIT_CELLS."))
    edits = [_plan_column(x, rows, col, k -> text(k, m), (k, a, old) -> check(k, m, a, old)) for (m, col) in enumerate(cols)]
    ready()
    _store_cells!(x, rows, cols, edits)
    return edits
end

function _plan_column(@nospecialize(x), rows, col, text, check)
    a, start = _cell_location(x, 1, col)
    at = Tuple[(start[1] + row - 1, Base.tail(start)...) for row in rows]
    old = _readcells(a, at)
    foreach(k -> check(k, a, old[k]), eachindex(at))
    # In most columns a text stands for the same value in every cell.
    parsed = _parses_alike(a) ? Dict{Union{Nothing,String},Any}() : nothing
    new = Vector{Any}(undef, length(at))
    for k in eachindex(at)
        t = text(k)
        parse() = t === nothing ? _blank_value(a, at[k]) : _parse_element(a, at[k], t)
        new[k] = try
            parsed === nothing ? parse() : get!(parse, parsed, t)
        catch err
            err isa EditError || rethrow()
            throw(EditError("$(_cellname(x, rows[k], col)): $(chopsuffix(err.msg, ".")). No cell was changed."))
        end
    end
    return ColumnEdit(a, at, old, new)
end

"What `readcell` gives for each of the cells `at`, which are in one column. Of a remote array, they are read together."
function _readcells(a::AbstractArray, at::Vector{Tuple})
    isremote(a) || return Union{Nothing,Some}[readcell(a, idx...) for idx in at]
    lo, hi = extrema(first, at)
    block = hostread(a, lo:hi, map(j -> j:j, Base.tail(first(at)))...)
    return Union{Nothing,Some}[Some(block[first(idx)-lo+1]) for idx in at]
end

"Whether what `_parse_element` makes of a text doesn't depend on what the cell of `a` holds now."
function _parses_alike(a::AbstractArray)
    _choices(a) === nothing || return true
    T = _plaintype(eltype(a))
    return T !== Union{} && isconcretetype(T) && !(T <: AbstractArray) && (T === String || !(T <: AbstractString))
end

"What an empty cell of a spreadsheet stands for, and what clearing a cell stores: `missing`, or else `nothing` or an empty text."
function _blank_value(a, idx)
    T = eltype(a)
    Missing <: T && return missing
    Nothing <: T && return nothing
    _plaintype(T) <: AbstractString && return _parse_element(a, idx, "")
    throw(EditError("a $(_typename(T)) can't be empty, as this type doesn't allow `missing`"))
end

function _store_cells!(@nospecialize(x), rows, cols, edits)
    for (m, e) in enumerate(edits), k in eachindex(e.at)
        try
            _store!(e.a, e.new[k], e.at[k])
        catch err
            restored = _restore_cells!(edits, m, k - 1)
            err isa EditError || rethrow()
            throw(EditError("$(_cellname(x, rows[k], cols[m])): $(chopsuffix(err.msg, ".")). " *
                            (restored ? "No cell was changed." : "Some of the other cells were changed before that.")))
        end
    end
    return
end

"Store the old values again, from that of the `k`-th cell of the `m`-th of `edits` back to the first. Returns whether all could be."
function _restore_cells!(edits, m, k)
    ok = true
    for i in m:-1:1, j in (i == m ? k : length(edits[i].at)):-1:1
        e = edits[i]
        try
            _store!(e.a, something(e.old[j]), e.at[j])       # `#undef` can't be stored
        catch
            ok = false
        end
    end
    return ok
end

"How the window numbers or names a cell, for a message."
function _cellname(@nospecialize(x), row, col)
    _viewkind(x) === :grid || return "row $row, column $(collect(Tables.columnnames(Tables.columns(x)))[col+1])"
    i = _at(axes(x, 1), row)
    return ndims(x) == 1 ? "row $i" : "row $i, column $(_at(axes(x, 2), col + 1))"
end

# ---------------------------------------------------------------------------
# Renaming the columns of a table

"""
    canrename(x) -> Bool

Whether the columns of the table `x` can be renamed in place, with [`renamecolumn!`](@ref). `true` for a `DataFrame`. Many
tables can't, as the names are part of their type: a `NamedTuple` of vectors, or a `Table` of TypedTables.jl. Add a method
for your own table type if its names can change.
"""
canrename(@nospecialize(x)) = false

"""
    renamecolumn!(x, old::Symbol, new::Symbol)

Rename the column `old` of the table `x` to `new`, in place. It stays where it is among the columns. Called only if
[`canrename`](@ref) is `true`, `x` has a column `old`, and none is called `new`.
"""
function renamecolumn! end

"""
    rename_column!(x, old, new; ready) -> new name

Rename the column `old` of the table `x` to what the user typed, without the spaces around it. `ready` is called once the
name is checked, right before the change.
"""
function rename_column!(@nospecialize(x), old::AbstractString, new::AbstractString; ready = Returns(nothing))
    _canrename(x) || throw(EditError("the columns of this type of table can't be renamed"))
    names = Symbol.(Tables.columnnames(Tables.columns(x)))
    Symbol(old) in names || throw(EditError("there is no column `$old` any more"))
    name = String(strip(new))
    isempty(name) && throw(EditError("a column needs a name"))
    '\0' in name && throw(EditError("a name can't have a null character"))
    name == old && return name
    Symbol(name) in names && throw(EditError("there already is a column `$name`"))
    ready()
    try
        renamecolumn!(x, Symbol(old), Symbol(name))
    catch err
        throw(EditError("can't rename `$old`: " * sprint(showerror, err)))
    end
    return name
end

"""
    set_variable!(mod, name, x, text) -> new value

Rebind the scalar variable `name` (now `x`) to the value `text` stands for. Strings,
symbols and characters stay what they are; a number keeps its type when the new value
fits it, and otherwise takes the type of what was typed, as `x = 2.5` would. A styled string keeps its styling. If the type of the
variable is declared, as by `x::Int = 1`, the value has to fit that.
"""
function set_variable!(mod::Module, name::AbstractString, @nospecialize(x), text::AbstractString)
    sym = Symbol(name)
    isconst(mod, sym) && throw(EditError("`$name` is a constant"))
    unit = _columnunit(typeof(x))
    T = declaredtype(mod, sym)
    v = if T !== Any
        try
            _parse_field(T, x, text)
        catch err
            err isa EditError || rethrow()
            throw(EditError("$(chopsuffix(err.msg, ".")). `$name` is declared as `$name::$(_typetext(T))`."))
        end
    elseif x isa AbstractString
        _liketext(x, text)
    elseif unit !== nothing
        _parse_with_unit(unit, typeof(x), text)
    elseif x isa Union{Symbol,AbstractChar} || !(x isa SCALAR_TYPES)
        parse_value(typeof(x), text)
    elseif x isa Number
        try
            parse_value(typeof(x), text)
        catch err
            err isa EditError || rethrow()
            lit = _literal(strip(text))
            lit isa Number || rethrow()
            lit
        end
    else
        parse_value(Any, text)
    end
    try
        setglobal!(mod, sym, v)
    catch err
        throw(EditError("can't change `$name`: " * sprint(showerror, err)))
    end
    return v
end

"""
    duplicate_kinds(x) -> Vector{String}

The ways to duplicate a variable that holds `x`: `"alias"`, another name for the same object, `"copy"` if its type has a
method for `copy`, and `"deepcopy"`. Only `"alias"` if nothing inside `x` can change, as the others would make no difference.
"""
function duplicate_kinds(@nospecialize(x))
    isbits(x) || x isa Union{String,SubString{String},Symbol,Type,Module} ? ["alias"] :
        applicable(copy, x) ? ["alias", "copy", "deepcopy"] : ["alias", "deepcopy"]
end

"""
    duplicate_variable!(mod, name, x, new, kind; ready) -> new name

Set a new variable, called what the user typed, to `x`, the value of `name`, or to a copy of it (see [`duplicate_kinds`](@ref)).
`ready` is called right before that, as copying can take long.
"""
function duplicate_variable!(mod::Module, name::AbstractString, @nospecialize(x), new::AbstractString, kind::AbstractString; ready = Returns(nothing))
    sym = _newname(mod, new)
    kind in duplicate_kinds(x) || throw(EditError("`$name` can't be duplicated as `$kind`"))
    v = kind == "alias" ? x : _duplicate(name, x, kind == "copy" ? copy : deepcopy)
    ready()
    return _new_variable!(mod, sym, v)
end

function _new_variable!(mod::Module, sym::Symbol, @nospecialize(v))
    result = assign_variables!(mod, [sym => v])
    isempty(result.skipped) || throw(EditError("can't set `$sym`: $(only(result.skipped)["reason"])"))
    return String(sym)
end

"""
    delete_variable!(mod, name)

Remove the variable `name` from `mod`, so that the name is undefined and can be used for anything, also if it was a constant
or had a declared type. Code that is already running may go on with the old value.

`Base.delete_binding` isn't public, and its docstring calls it incomplete, so this is the only place that uses it.
"""
function delete_variable!(mod::Module, name::AbstractString)
    sym = Symbol(name)
    try
        Base.delete_binding(mod, sym)
        # Julia keeps the last value of a deleted variable, and so its memory, until the name is assigned again. The first
        # deletion took away its declared type, so it can hold `nothing`. The value of a constant is never freed.
        Core.eval(mod, Expr(:(=), sym, nothing))
        Base.delete_binding(mod, sym)
    catch err
        err isa InterruptException && rethrow()
        throw(EditError("can't delete `$name`: $(_reason(err))"))
    end
    return
end

"""
    rename_variable!(mod, name, x, new; moved) -> new name

Call the variable `name`, whose value is `x`, what the user typed: set a new variable to the same object and delete the old one. It
is a constant, or has a declared type, if the old one does. `moved` is called with the new name while both exist.
"""
function rename_variable!(mod::Module, name::AbstractString, @nospecialize(x), new::AbstractString; moved = Returns(nothing))
    sym, old = _newname(mod, new), Symbol(name)
    T = declaredtype(mod, old)
    value = QuoteNode(x)
    ex = isconst(mod, old) ? Expr(:const, Expr(:(=), sym, value)) :
        T === Any ? Expr(:(=), sym, value) : Expr(:global, Expr(:(=), Expr(:(::), sym, T), value))
    try
        Core.eval(mod, ex)
    catch err
        err isa InterruptException && rethrow()
        throw(EditError("can't set `$sym`: $(_reason(err))"))
    end
    moved(String(sym))
    delete_variable!(mod, name)
    return String(sym)
end

function _duplicate(name, @nospecialize(x), copier)
    if copier === deepcopy
        # Both would use the same file or timer of the system, and closing one of them breaks the other or crashes Julia.
        inside = _process_inside(x)
        inside === nothing || throw(EditError("`$name` has $(inside === Task ? "a task" : _processname(inside)) inside, which can't be copied"))
    end
    try
        return copier(x)
    catch err
        err isa InterruptException && rethrow()
        throw(EditError("can't copy `$name`: $(_reason(err))"))
    end
end

"The name that the user typed for a new variable of `mod`, as a symbol."
function _newname(mod::Module, text::AbstractString)
    name = strip(text)
    isempty(name) && throw(EditError("the new variable needs a name"))
    # Parsed, as keywords aren't names, and as Julia writes some letters in another way.
    sym = Base.isidentifier(name) ? Meta.parse(name; raise = false) : nothing
    sym isa Symbol && !all(==('_'), name) || throw(EditError("`$name` can't be the name of a variable"))
    isdefinedglobal(mod, sym) && throw(EditError("the name `$sym` is already used"))
    return sym
end

# `T` is the type of the field, of the elements of an array or the values of a dictionary, or that a variable is declared to have, and `v` its value. One that can hold several types keeps the
# type of its value if the text fits that, as in `_edittype`.
function _parse_field(T::Type, @nospecialize(v), text::AbstractString)
    u = _columnunit(typeof(v))
    u === nothing || return _parse_with_unit(u, T, text)
    (isconcretetype(_plaintype(T)) || v === missing || v === nothing) && return _liketext(v, parse_value(T, text))
    v isa AbstractString && return _liketext(v, text)
    S = Union{typeof(v),typeintersect(T, Union{Missing,Nothing})}
    v isa Number || return parse_value(S, text)
    t = strip(text)
    lit = _literal(t)
    # As a `Bool`, 1 would be `true`.
    v isa Bool && lit isa Number && return _convert(T, lit, t)
    try
        return parse_value(S, text)
    catch err
        err isa EditError || rethrow()
        lit === _NOT_LITERAL && rethrow()
        return _convert(T, lit, t)
    end
end

# ---------------------------------------------------------------------------
# What a tab of a single value, or an entry of a tree, is of. The server finds it, and checks that it can be edited.

"Field `i` of the mutable struct `x`."
struct FieldPlace
    x::Any
    i::Int
end

"The cell at `idx` of the array `a`, which may be a column of a table."
struct CellPlace
    a::AbstractArray
    idx::Tuple
end

"The value of `key` in the dictionary `d`."
struct EntryPlace
    d::AbstractDict
    key::Any
end

placename(::FieldPlace) = "field"
placename(::CellPlace) = "cell"
placename(::EntryPlace) = "entry"

"The value that is there now."
place_value(p::FieldPlace) = getfield(p.x, p.i)
place_value(p::CellPlace) = something(readcell(p.a, p.idx...))
place_value(p::EntryPlace) = something(entry_content(p.d, p.key))

"The texts to pick from for what holds `v`, or `nothing` if its value is typed."
place_choices(p::FieldPlace, @nospecialize(v)) = _valuechoices(fieldtype(typeof(p.x), p.i), v)
place_choices(p::EntryPlace, @nospecialize(v)) = _valuechoices(valtype(p.d), v)
place_choices(p::CellPlace, @nospecialize(v)) = @something(_choicetexts(_choices(p.a), eltype(p.a)), Some(_valuechoices(eltype(p.a), v)))

"""
    set_place!(place, text, old) -> new value

Store the value that `text` stands for. A string gets the type and styling of `old`. A field is set as `x.field = …` would.
In a cell, unlike with `set_cell!`, text is taken as typed, also in a column that can hold any value.
"""
function set_place!(p::FieldPlace, text::AbstractString, @nospecialize(old))
    x, name = p.x, fieldname(typeof(p.x), p.i)
    v = _parse_field(fieldtype(typeof(x), p.i), old, text)
    try
        try
            setproperty!(x, name, v)
        catch err
            # An atomic field has to be set as by `@atomic x.field = v`.
            err isa ConcurrencyViolationError || rethrow()
            setproperty!(x, name, v, :sequentially_consistent)
        end
    catch err
        throw(EditError("can't change `$name`: " * sprint(showerror, err)))
    end
    return place_value(p)
end

function set_place!(p::CellPlace, text::AbstractString, @nospecialize(old))
    values, T = _choices(p.a), eltype(p.a)
    _store!(p.a, values === nothing ? _parse_field(T, old, text) : _pick(values, text, T), p.idx)
    return place_value(p)
end

function set_place!(p::EntryPlace, text::AbstractString, @nospecialize(old))
    v = _parse_field(valtype(p.d), old, text)
    try
        p.d[p.key] = v
    catch err
        throw(EditError("can't change it: " * sprint(showerror, err)))
    end
    # As it was stored. It can be gone, as from a dictionary that drops entries by itself.
    return something(entry_content(p.d, p.key), Some(v))
end
