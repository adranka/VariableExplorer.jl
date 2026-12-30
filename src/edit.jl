# Editing values from the window.
#
# A cell of a vector, matrix or table column is set in place, so every reference to the
# same array sees the change. A top-level number, string, symbol or character variable
# is rebound, as if you had typed `x = …` in the REPL. A field of a mutable struct is set as by
# `x.field = …`, so a type's own `setproperty!` can check or refuse the value.
#
# What the user types is parsed as a literal (`2.5`, `missing`, `:sym`, `"text"`) and
# never evaluated, so the window can't run code. Types with a `tryparse` method, such as
# `Date`, are read with that. A cell that holds a vector takes a list of literals (`[1, 2]`).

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

"Whether the cell at `row` and `col` of `x`, which can be edited, holds a value that can be typed in a tab of its own."
function editable_cell(@nospecialize(x), row::Integer, col::Integer)
    cell = cell_content(x, row, col)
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
`Date`, are read with it; that of an `Enum` is the name of a value; a `Vector` is a list of literals, such as
`[1, 2]`; anything else is parsed as a literal. Throws an `EditError` when `s` isn't a value of type `T`.
"""
function parse_value(::Type{T}, s::AbstractString) where {T}
    t = strip(s)
    t == "missing" && Missing <: T && return missing
    t == "nothing" && Nothing <: T && return nothing
    S = _plaintype(T)
    if S <: AbstractString
        return _convert(T, String(s), t)
    elseif S <: AbstractChar && length(s) == 1
        return _convert(T, first(s), t)
    elseif S <: Symbol
        return Symbol(startswith(t, ':') ? t[nextind(t, 1):end] : t)
    elseif isconcretetype(S) && S <: Enum
        return _pick(_enumvalues(S), s, T)
    elseif isconcretetype(S) && _hastryparse(S)
        v = try
            tryparse(S, t)
        catch
            nothing
        end
        v === nothing || return v
        S <: Union{Number,AbstractChar} || throw(EditError("`$t` isn't a valid $(_typename(S))$(_example(S))"))
    end
    S <: Vector && isconcretetype(S) && return _parse_vector(S, t)
    v = _literal(t)
    if v === _NOT_LITERAL
        # In a column that can hold any value, text that isn't a literal is a string.
        String <: T && return String(s)
        S <: AbstractArray && throw(EditError("a $(_typename(S)) can't be typed here. Open the cell to edit its elements."))
        throw(EditError("`$t` isn't a valid $(_typename(S))"))
    end
    return _convert(T, v, t)
end

# Whether `t` is written as a vector: `[1, 2]`, or `Float32[1.0]` but not other text with brackets.
_looksvector(t::AbstractString) = startswith(t, '[') || endswith(t, ']') && Meta.isexpr(Meta.parse(t; raise = false), :ref)

# A vector of literals, such as `[1, 2]`, or `Float32[1.0, 2.0]` as the grid shows some.
function _parse_vector(::Type{S}, t) where {S<:Vector}
    # As Julia prints a long vector. A string in it can have a `…` too.
    occursin("  …  ", t) && throw(EditError("not all elements are shown here. Open the cell to edit them, or type the whole vector."))
    ex = try
        Meta.parse(t; raise = false)
    catch
        nothing
    end
    return _vector_value(S, ex, t)
end

function _vector_value(::Type{Vector{E}}, ex, t) where {E}
    items = if Meta.isexpr(ex, :vect)
        ex.args
    elseif Meta.isexpr(ex, :ref) && _namestype(ex.args[1], E)
        ex.args[2:end]
    else
        throw(EditError("`$t` isn't a valid $(_typename(Vector{E})). Type it like [a, b], with plain values."))
    end
    return E[_element_value(E, item) for item in items]
end

_namestype(ex, E) = ex === :Int && E === Int || any(c -> ex == Meta.parse(sprint(show, E; context = :compact => c); raise = false), (true, false))

function _element_value(::Type{E}, ex) where {E}
    t = string(ex)
    P = _plaintype(E)
    P <: Vector && isconcretetype(P) && Meta.isexpr(ex, (:vect, :ref)) && return _vector_value(P, ex, t)
    v = _literal_value(ex)
    v === _NOT_LITERAL && throw(EditError("the element `$t` can't be typed here, only plain values like 2.5 or \"text\". Open the cell to edit its elements."))
    return _convert(E, v, t)
end

# The grid shows the numbers of a vector rounded. Those that were left as shown keep their exact value.
function _keepexact(v::Vector, old::Vector)
    typeof(v) === typeof(old) || return v
    shown = try
        parse_value(typeof(old), cellvalue(old))
    catch err
        err isa EditError || rethrow()
        return v        # not shown in full, so all of `v` was typed
    end
    return _restore!(v, shown, old)
end

function _restore!(v::Vector, shown::Vector, old::Vector)
    length(shown) == length(old) || return v
    same(x, y) = typeof(x) === typeof(y) && isequal(x, y)
    for (i, x) in pairs(v)
        if x isa AbstractFloat
            # At its own position first, as others may look the same. It moves if elements before it are added or removed.
            j = i <= length(shown) && same(x, shown[i]) ? i : findfirst(y -> same(x, y), shown)
            j === nothing || (v[i] = old[j])
        elseif x isa Vector
            j = i <= length(shown) && same(x, shown[i]) ? i : findfirst(y -> same(x, y), shown)
            if j !== nothing
                v[i] = old[j]
            elseif i <= length(shown) && shown[i] isa Vector && old[i] isa Vector
                _restore!(x, shown[i], old[i])
            end
        end
    end
    return v
end

# How to type a date or time, whose format isn't obvious.
_example(::Type) = ""
_example(::Type{Date}) = ". Type it like 2024-01-31."
_example(::Type{Time}) = ". Type it like 13:45:00."
_example(::Type{DateTime}) = ". Type it like 2024-01-31T13:45:00."

_typename(::Type{T}) where {T} = sprint(show, T; context = :compact => true)

function _convert(::Type{T}, v, t) where {T}
    v isa T && return v
    try
        return convert(T, v)
    catch
        throw(EditError("`$t` can't be converted to $(_typename(_plaintype(T)))"))
    end
end

struct _NotLiteral end
const _NOT_LITERAL = _NotLiteral()

"The value of a literal such as `2.5`, `-3`, `1//2`, `\"text\"`, `:sym`, `'c'` or `missing`."
function _literal(t::AbstractString)
    ex = try
        Meta.parse(t; raise = false)
    catch
        return _NOT_LITERAL
    end
    return _literal_value(ex)
end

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

"""
    set_opened_cell!(x, row, col, text, old) -> new value

As `set_cell!`, for a cell that is open in its own tab, where text is taken as typed, also in a column that can hold
any value. A string gets the type and styling of `old`.
"""
function set_opened_cell!(@nospecialize(x), row::Integer, col::Integer, text::AbstractString, @nospecialize(old))
    a, idx = _cell_location(x, row, col)
    values = _choices(a)
    _store!(a, values === nothing ? _parse_field(eltype(a), old, text) : _pick(values, text, eltype(a)), idx)
    return something(readcell(a, idx...))
end

function _parse_element(a, idx, text)
    values = _choices(a)
    values === nothing || return _pick(values, text, eltype(a))
    u = _columnunit(eltype(a))
    u === nothing || return _parse_with_unit(u, eltype(a), text)
    v = parse_value(_edittype(a, idx, text), text)
    if v isa Vector
        cell = readcell(a, idx...)
        return cell !== nothing && something(cell) isa Vector ? _keepexact(v, something(cell)) : v
    end
    v isa AbstractString && _plaintype(eltype(a)) !== String || return v
    cell = readcell(a, idx...)
    return cell === nothing ? v : _liketext(something(cell), v)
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

# The type to read a new value as. A cell of a column that can hold any value keeps its type
# if that is an `Enum` or has a `tryparse` method: a `Date` must not turn into a string. Nor must a
# vector, if another is typed.
function _edittype(a, idx, text)
    T = eltype(a)
    isconcretetype(_plaintype(T)) && return T
    cell = readcell(a, idx...)
    cell === nothing && return T
    v = something(cell)
    v isa Vector && _looksvector(strip(text)) && return typeof(v)
    v isa SCALAR_TYPES || !(v isa Enum || _hastryparse(typeof(v))) ? T : Union{typeof(v),typeintersect(T, Union{Missing,Nothing})}
end

"""
Throw an `EditError` unless the cell still holds `shown`, the cell value the window has.
The variable's version can't tell: an in-place edit of a long array doesn't change it.
"""
function check_shown(@nospecialize(x), row::Integer, col::Integer, shown)
    a, idx = _cell_location(x, row, col)
    cell = readcell(a, idx...)
    cell === nothing && return isequal(shown, "#undef") ? nothing : throw(EditError(_CELL_CHANGED))
    v = something(cell)
    _lossytext(v) && throw(EditError("this text holds bytes that aren't valid UTF-8, so it can't be edited here"))
    # `==` because JavaScript has one number type: 1.0 comes back as 1.
    shownvalue(a, v) == shown || throw(EditError(_CELL_CHANGED))
    return
end

const _CELL_CHANGED = "this cell changed since this tab loaded it. The tab now shows its new value."

# ---------------------------------------------------------------------------
# Undoing cell edits

const MAX_UNDO = 1000

"A cell edit that can be undone. `tab` is the path of the tab it was made in, as JSON."
struct CellEdit
    name::String
    tab::String
    root::UInt       # `objectid` of the variable's value, to notice that it was replaced
    path::Any
    row::Int
    col::Int
    old::Any         # `Some(value)`, or `nothing` if the cell was `#undef`
    new::Any
end

"An edit of a field of a mutable struct that can be undone. `path` leads to the field."
struct FieldEdit
    name::String
    tab::String
    root::UInt
    path::Any
    object::WeakRef  # the struct, to notice that another took its place
    old::Any
    new::Any
end

"An edit of a value of a dictionary that can be undone. `path` leads to the entry."
struct EntryEdit
    name::String
    tab::String
    root::UInt
    path::Any
    object::UInt     # `objectid` of the dictionary, to notice that another took its place
    old::Any
    new::Any
end

const Edit = Union{CellEdit,FieldEdit,EntryEdit}

"The value of a cell as `Some(value)`, or `nothing` if it is `#undef`."
function cell_content(@nospecialize(x), row::Integer, col::Integer)
    a, idx = _cell_location(x, row, col)
    return readcell(a, idx...)
end

"""
Put back the value that the cell of `x` had before the edit `e`, and return it. Refused if
the cell no longer holds what the edit stored.
"""
function undo_cell!(@nospecialize(x), e::CellEdit)
    e.old === nothing && throw(EditError("can't undo: the cell was #undef before the edit"))
    a, idx = _cell_location(x, e.row, e.col)
    cell = readcell(a, idx...)
    cell !== nothing && isequal(something(cell), e.new) ||
        throw(EditError("can't undo: the cell changed after the edit"))
    _store!(a, something(e.old), idx)
    return something(readcell(a, idx...))
end

"Put back the value that field `i` of `x` had before the edit `e`, and return it. Refused as for a cell."
function undo_field!(@nospecialize(x), i::Int, e::FieldEdit)
    x === e.object.value || throw(EditError("can't undo: the struct was replaced after the edit"))
    isdefined(x, i) && isequal(getfield(x, i), e.new) || throw(EditError("can't undo: the field changed after the edit"))
    return _store_field!(x, i, e.old)
end

"Put back the value that `key` of the dictionary `d` had before the edit `e`, and return it. Refused as for a cell."
function undo_entry!(d::AbstractDict, @nospecialize(key), e::EntryEdit)
    objectid(d) == e.object || throw(EditError("can't undo: the dictionary was replaced after the edit"))
    found = entry_content(d, key)
    found !== nothing && isequal(something(found), e.new) || throw(EditError("can't undo: the entry changed after the edit"))
    return _store_entry!(d, key, e.old)
end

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
    set_field!(x, i, text, old = getfield(x, i)) -> new value

Set field `i` of the mutable struct `x` to the value `text` stands for, as `x.field = …` would. A string gets the
type and styling of `old`.
"""
set_field!(@nospecialize(x), i::Int, text::AbstractString, @nospecialize(old = getfield(x, i))) =
    _store_field!(x, i, _parse_field(fieldtype(typeof(x), i), old, text))

# `T` is the type of the field, of the elements of an array or the values of a dictionary, or that a variable is declared to have, and `v` its value. One that can hold several types keeps the
# type of its value if the text fits that, as in `_edittype`.
function _parse_field(T::Type, @nospecialize(v), text::AbstractString)
    u = _columnunit(typeof(v))
    u === nothing || return _parse_with_unit(u, T, text)
    (isconcretetype(_plaintype(T)) || v === missing || v === nothing) && return _liketext(v, parse_value(T, text))
    v isa AbstractString && return _liketext(v, text)
    S = Union{typeof(v),typeintersect(T, Union{Missing,Nothing})}
    v isa Number || return parse_value(S, text)
    try
        return parse_value(S, text)
    catch err
        err isa EditError || rethrow()
        t = strip(text)
        lit = _literal(t)
        lit === _NOT_LITERAL && rethrow()
        return _convert(T, lit, t)
    end
end

function _store_field!(@nospecialize(x), i::Int, @nospecialize(v))
    name = fieldname(typeof(x), i)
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
    return getfield(x, i)
end

function _store_entry!(d::AbstractDict, @nospecialize(key), @nospecialize(v))
    try
        d[key] = v
    catch err
        throw(EditError("can't change it: " * sprint(showerror, err)))
    end
    # As it was stored. It can be gone, as from a dictionary that drops entries by itself.
    return something(entry_content(d, key), Some(v))
end

# ---------------------------------------------------------------------------
# What a tab of a single value, or an entry of a tree, is of. The server finds it, and checks that it can be edited.

"Field `i` of the mutable struct `x`."
struct FieldPlace
    x::Any
    i::Int
end

"A cell of `x`, with the row and column as in `set_cell!`. `path` leads to `x`."
struct CellPlace
    x::Any
    row::Int
    col::Int
    path::Any
end

"The value of `key` in the dictionary `d`."
struct EntryPlace
    d::AbstractDict
    key::Any
end

const Place = Union{FieldPlace,CellPlace,EntryPlace}

placename(::FieldPlace) = "field"
placename(::CellPlace) = "cell"
placename(::EntryPlace) = "entry"

"The value that is there now."
place_value(p::FieldPlace) = getfield(p.x, p.i)
place_value(p::CellPlace) = something(cell_content(p.x, p.row, p.col))
place_value(p::EntryPlace) = something(entry_content(p.d, p.key))

"The texts to pick from for what holds `v`, or `nothing` if its value is typed."
place_choices(p::FieldPlace, @nospecialize(v)) = _valuechoices(fieldtype(typeof(p.x), p.i), v)
place_choices(p::EntryPlace, @nospecialize(v)) = _valuechoices(valtype(p.d), v)
function place_choices(p::CellPlace, @nospecialize(v))
    a, _ = _cell_location(p.x, p.row, p.col)
    return @something(_choicetexts(_choices(a), eltype(a)), Some(_valuechoices(eltype(a), v)))
end

"Store the value that `text` stands for, and return it. A string gets the type and styling of `old`."
set_place!(p::FieldPlace, text::AbstractString, @nospecialize(old)) = set_field!(p.x, p.i, text, old)
set_place!(p::CellPlace, text::AbstractString, @nospecialize(old)) = set_opened_cell!(p.x, p.row, p.col, text, old)
set_place!(p::EntryPlace, text::AbstractString, @nospecialize(old)) = _store_entry!(p.d, p.key, _parse_field(valtype(p.d), old, text))

"The edit to undo, for the place that `path` leads to."
place_edit(p::FieldPlace, name, tab, root, path, @nospecialize(old), @nospecialize(new)) = FieldEdit(name, tab, root, path, WeakRef(p.x), old, new)
place_edit(p::CellPlace, name, tab, root, path, @nospecialize(old), @nospecialize(new)) = CellEdit(name, tab, root, p.path, p.row, p.col, Some(old), new)
place_edit(p::EntryPlace, name, tab, root, path, @nospecialize(old), @nospecialize(new)) = EntryEdit(name, tab, root, path, objectid(p.d), old, new)
