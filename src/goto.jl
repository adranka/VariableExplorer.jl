# Finding the row and column of a grid or table that the user types, to go there.

"""
    find_line(what, text, labels, first, n) -> Int

The position, counted from 0, of the row or column (which `what` names) that `text` stands for: one of the
`labels`, unless that is `nothing`, or else the index of one of the `n` lines, where that of the first is `first`.
"""
function find_line(what, text, labels, first::Integer, n::Integer)
    if labels !== nothing
        labels = hostcopy(labels)
        p = _findlabel(labels, text)
        p === nothing || return p - 1
        # With numbers for keys, an index would be taken for a key that isn't there.
        eltype(labels) <: Number && throw(EditError("no $what has the key $text" * (n == 0 ? "" : ". They go from $(_keytext(labels, 1)) to $(_keytext(labels, n))")))
    end
    i = tryparse(Int, text)
    i === nothing && throw(EditError(labels === nothing ? "`$text` isn't the number of a $what" : "there is no $what `$text`"))
    first <= i <= first + n - 1 || throw(EditError("there is no $what $i" * (n == 0 ? "" : ". They go from $first to $(first + n - 1)")))
    return i - Int(first)
end

_keytext(keys, p) = _truncate(_celltext(_keyat(keys, p)), MAX_PREVIEW_CHARS)

# The first key that is `text` or has that value, or else the first that differs only in case.
function _findlabel(keys, text::AbstractString)
    folded = lowercase(text)
    int, float = tryparse(Int, text), tryparse(Float64, text)
    close = nothing
    for p in 1:length(keys)
        k = _keyat(keys, p)
        if k isa Integer && int !== nothing
            k == int && return p
        elseif k isa Real && float !== nothing
            isequal(_comparable(k, float)...) && return p
        else
            s = _celltext(k)
            # A symbol is found with its colon, as shown, or without.
            (s == text || (k isa Symbol && string(k) == text)) && return p
            close === nothing && (lowercase(s) == folded || (k isa Symbol && lowercase(string(k)) == folded)) && (close = p)
        end
    end
    return close
end

"The position, counted from 0, of row `row` of a table among the `rows` that are shown, or `nothing` if a filter hides it."
function _shownplace(rows, row::Integer)
    rows === nothing && return row
    p = findfirst(==(row + 1), rows)
    return p === nothing ? nothing : p - 1
end
