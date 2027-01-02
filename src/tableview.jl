# Sorting and filtering the rows of a table, done in Julia so that it covers every row,
# not just the ones the window has loaded.
#
# The window sends a sort spec, a list of `{"col": j, "desc": bool}` with the first key
# first, and a filter spec, a list of `{"col": j, "model": m}` where `m` is an AG Grid
# filter model. Columns are counted from 0.

"""
    table_rows(cols, sortspec, filterspec) -> Union{Nothing,Vector{Int}}

The rows of a table, counted from 1, that pass every filter, in sorted order; or
`nothing` when there is nothing to sort or filter by.
"""
function table_rows(cols, sortspec, filterspec)
    isempty(sortspec) && isempty(filterspec) && return nothing
    names = collect(Tables.columnnames(cols))
    nr = isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    _check_columns(cols)
    rows = collect(1:nr)
    for f in filterspec
        col = hostcopy(unitless(Tables.getcolumn(cols, names[_specindex(f, length(names))])))
        rows = _filter_rows(col, rows, _predicate(f["model"]))
    end
    # Julia's default sort is stable, so sorting by the last key first and the first
    # key last gives a lexicographic sort.
    for s in Iterators.reverse(sortspec)
        col = hostcopy(unitless(Tables.getcolumn(cols, names[_specindex(s, length(names))])))
        rows = _sort_rows(col, rows, get(s, "desc", false) === true)
    end
    return rows
end

# Even a list of the rows of a table in a file can be too big for the memory.
_check_columns(cols) = foreach(n -> check_disk(Tables.getcolumn(cols, n)), Tables.columnnames(cols))

function _specindex(spec, ncols)
    j = Int(spec["col"]) + 1
    1 <= j <= ncols || throw(ArgumentError("no column $(j - 1)"))
    return j
end

_getrow(col, i) = (j = firstindex(col) + i - 1; isassigned(col, j) ? col[j] : missing)

# A function barrier: `pred` has a concrete type here, so the loop is fast.
_filter_rows(col, rows, pred::F) where {F} = filter(i -> pred(_getrow(col, i)), rows)

function _sort_rows(col, rows, desc::Bool)
    perm = try
        keys = if isconcretetype(eltype(col)) && isbitstype(eltype(col))
            view(col, rows .+ (firstindex(col) - 1))
        else
            [_blank_to_missing(_getrow(col, i)) for i in rows]
        end
        _sortperm_blanks_last(_complex_to_pairs(keys), desc)
    catch
        # Values that can't be compared with `isless`, such as a column mixing strings
        # and numbers, are sorted by the text the grid shows.
        keys = map(rows) do i
            v = _blank_to_missing(_getrow(col, i))
            ismissing(v) ? missing : _celltext(v)
        end
        _sortperm_blanks_last(keys, desc)
    end
    return rows[perm]
end

# `nothing` can't be compared with other values, but `missing` can.
_blank_to_missing(v) = v === nothing ? missing : v

# Complex numbers can't be compared with `isless`, so they are sorted by their real part and then
# their imaginary part. Real numbers in the same column count as complex ones.
function _complex_to_pairs(keys)
    eltype(keys) <: Union{Missing,Real,AbstractString} && return keys
    return any(k -> k isa Complex, keys) ? map(_complex_to_pair, keys) : keys
end

# `isless` puts -0.0 before 0.0, but equal real parts should leave it to the imaginary ones.
_complex_to_pair(z::Number) = (x = real(z); (iszero(x) ? zero(x) : x, imag(z)))
_complex_to_pair(v) = v

# Blank values go last whichever way the column is sorted, as in a spreadsheet.
function _sortperm_blanks_last(keys, desc::Bool)
    perm = sortperm(keys; rev = desc)
    desc && Missing <: eltype(keys) || return perm
    return [filter(k -> !ismissing(keys[k]), perm); filter(k -> ismissing(keys[k]), perm)]
end

"The text of a cell as the grid shows it, which text filters match against."
function _celltext(@nospecialize(v))
    v isa AbstractString && return v
    # What `cellvalue` gives, but faster
    v isa Union{Date,DateTime,Time} && return string(v)
    v isa Symbol && return _truncate(repr(v), MAX_CELL_CHARS)
    c = cellvalue(v)
    return c isa AbstractString ? c : string(c)
end

_isblank(@nospecialize(v)) = v === missing || v === nothing || (v isa AbstractString && isempty(v))

function _predicate(model)
    conditions = get(model, "conditions", nothing)
    if conditions !== nothing
        preds = Any[_predicate(c) for c in conditions]
        if uppercase(string(get(model, "operator", "AND"))) == "OR"
            return v -> any(p -> p(v), preds)
        end
        return v -> all(p -> p(v), preds)
    end
    type = string(get(model, "type", "contains"))
    type == "blank" && return _isblank
    type == "notBlank" && return v -> !_isblank(v)
    filtertype = get(model, "filterType", "text")
    if filtertype == "number"
        return _number_predicate(type, get(model, "filter", nothing), get(model, "filterTo", nothing))
    elseif filtertype == "date"
        return _date_predicate(type, _filterdate(get(model, "dateFrom", nothing)), _filterdate(get(model, "dateTo", nothing)))
    end
    filt = get(model, "filter", nothing)
    return _text_predicate(type, lowercase(filt === nothing ? "" : string(filt)))
end

function _number_predicate(type::String, a, b)
    a isa Real || return v -> true   # no number typed yet
    cmp = if type == "equals"
        (x, a) -> x == a
    elseif type == "notEqual"
        (x, a) -> x != a
    elseif type == "lessThan"
        (x, a) -> x < a
    elseif type == "lessThanOrEqual"
        (x, a) -> x <= a
    elseif type == "greaterThan"
        (x, a) -> x > a
    elseif type == "greaterThanOrEqual"
        (x, a) -> x >= a
    elseif type == "inRange"
        b isa Real || return v -> true
        return _range_predicate(minmax(a, b)...)
    else
        throw(ArgumentError("unknown number filter `$type`"))
    end
    # Blank and non-numeric values match no comparison.
    return v -> v isa Real && cmp(_comparable(v, a)...)
end

_range_predicate(lo, hi) = v -> v isa Real && <=(reverse(_comparable(v, lo))...) && <=(_comparable(v, hi)...)

# The window sends a `Float64`. That for 0.1 isn't equal to a 0.1 of another type, so compare them in the less precise one.
_comparable(x::Real, a::Real) = (x, a)
_comparable(x::Union{BigFloat,Rational}, a::Float64) = (Float64(x), a)
function _comparable(x::T, a::Float64) where {T<:Union{Float16,Float32}}
    b = T(a)
    return isfinite(b) ? (x, b) : (x, a)
end

# AG Grid sends a day as `2024-01-31`, which a time may follow.
_filterdate(s) = s isa AbstractString ? Date(first(s, 10)) : nothing

# Whole days are compared, so a `DateTime` equals the day it is in, and is after a day from
# the next midnight on.
function _date_predicate(type::String, a::Union{Nothing,Date}, b::Union{Nothing,Date})
    a === nothing && return v -> true   # no date picked yet
    cmp = if type == "equals"
        d -> d == a
    elseif type == "notEqual"
        d -> d != a
    elseif type == "lessThan"
        d -> d < a
    elseif type == "greaterThan"
        d -> d > a
    elseif type == "inRange"
        b === nothing && return v -> true
        lo, hi = minmax(a, b)
        d -> lo <= d <= hi
    else
        throw(ArgumentError("unknown date filter `$type`"))
    end
    # Blank values and those that aren't dates match no comparison.
    return v -> v isa Union{Date,DateTime} && cmp(Date(v))
end

function _text_predicate(type::String, needle::String)
    # The opposite of another filter
    type == "notContains" && return !_text_predicate("contains", needle)
    type == "notEqual" && return !_text_predicate("equals", needle)
    match = if type == "contains"
        s -> occursin(needle, s)
    elseif type == "equals"
        s -> s == needle
    elseif type == "startsWith"
        s -> startswith(s, needle)
    elseif type == "endsWith"
        s -> endswith(s, needle)
    else
        throw(ArgumentError("unknown text filter `$type`"))
    end
    # Case is ignored, as in AG Grid's own text filter.
    matches(v) = match(lowercase(_celltext(v)))
    # A symbol matches with its colon, as shown, or without.
    return v -> (v isa Symbol && match(lowercase(string(v)))) || matches(v)
end
