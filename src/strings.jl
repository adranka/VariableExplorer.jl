# Editing strings of other types than `String`, which keep their type. The styling of an `AnnotatedString`,
# such as `styled"{bold:text}"`, is a list of ranges, which move along with the text that they cover.

"The most pairs of words of the old and new text to compare."
const MAX_WORD_PAIRS = 1_000_000

"""
What to store in place of `old` when `new` was typed: `new` itself, or if both are text, a string of the type
of `old` with the text `new`.
"""
_liketext(@nospecialize(old), @nospecialize(new)) = old isa AbstractString && new isa AbstractString ? _retext(old, String(new)) : new

_retext(::String, new::String) = new
_retext(old::SubstitutionString, new::String) = SubstitutionString(_retext(old.string, new))
_retext(old::SubString, new::String) = SubString(_retext(old.string, new))
# Its annotations are those of its part of the whole string.
_retext(old::SubString{<:Base.AnnotatedString}, new::String) = SubString(_retext(Base.AnnotatedString(old), new))
_retext(old::Base.AnnotatedString, new::String) =
    Base.AnnotatedString(_retext(old.string, new), _move_annotations(Base.annotations(old), String(old), new))
function _retext(old::AbstractString, new::String)
    T = typeof(old)
    return try
        convert(T, new)::T
    catch err
        throw(EditError("this text can't be stored as a $(_typename(T)): " * _errortext(err)))
    end
end

"The annotations of the text `old`, moved to where what they cover is in `new`. Those of removed text are left out."
function _move_annotations(annotations::Vector, old::String, new::String)
    out = empty(annotations)
    (isempty(annotations) || isempty(old) || isempty(new)) && return out
    from = _origins(collect(old), collect(new))
    oldstarts, newstarts = collect(eachindex(old)), collect(eachindex(new))
    for a in annotations
        # A range ends at either the first or the last byte of a character.
        chars = searchsortedlast(oldstarts, first(a.region)):searchsortedlast(oldstarts, last(a.region))
        i, j = searchsortedfirst(from, first(chars)), searchsortedlast(from, last(chars))
        isempty(chars) || i > j || push!(out, (; region = newstarts[i]:newstarts[j], a.label, a.value))
    end
    return out
end

"""
For each character of `new`, the position of the one in `old` that it takes its styling from, in ascending order. As in
a text editor, what was typed over other text looks like the start of that, and what was added like the
character before it.
"""
function _origins(old::Vector{Char}, new::Vector{Char})
    out = zeros(Int, length(new))
    _align!(out, old, new, 1:length(old), 1:length(new), true)
    return out
end

# The part `a` of `old` became the part `b` of `new`. With `words`, words that are in both are looked for, as there
# may be several changes.
function _align!(out, old, new, a::UnitRange{Int}, b::UnitRange{Int}, words::Bool)
    while !isempty(a) && !isempty(b) && old[first(a)] == new[first(b)]
        out[first(b)] = first(a)
        a, b = first(a)+1:last(a), first(b)+1:last(b)
    end
    while !isempty(a) && !isempty(b) && old[last(a)] == new[last(b)]
        out[last(b)] = last(a)
        a, b = first(a):last(a)-1, first(b):last(b)-1
    end
    isempty(b) && return
    if words && !isempty(a)
        for (wa, wb) in _commonwords(old, new, a, b)
            _align!(out, old, new, first(a):first(wa)-1, first(b):first(wb)-1, false)
            out[wb] = wa
            a, b = last(wa)+1:last(a), last(wb)+1:last(b)
        end
    end
    out[b] .= isempty(a) ? max(first(a) - 1, 1) : first(a)
    return
end

"The ranges of the words, and of single characters between them, in the part `r` of `text`."
function _words(text::Vector{Char}, r::UnitRange{Int})
    isword(c) = isletter(c) || isnumeric(c) || c == '_'
    out = UnitRange{Int}[]
    for i in r
        !isempty(out) && isword(text[i]) && isword(text[i-1]) ? (out[end] = first(out[end]):i) : push!(out, i:i)
    end
    return out
end

"The longest list of words that the parts `a` of `old` and `b` of `new` have in the same order, as pairs of ranges."
function _commonwords(old, new, a, b)
    was, now = _words(old, a), _words(new, b)
    m, n = length(was), length(now)
    out = Tuple{UnitRange{Int},UnitRange{Int}}[]
    m * n > MAX_WORD_PAIRS && return out
    wastext, nowtext = [String(old[r]) for r in was], [String(new[r]) for r in now]
    # How many the words from `i` and from `j` on have in common.
    common = zeros(Int32, m + 1, n + 1)
    for j in n:-1:1, i in m:-1:1
        common[i, j] = wastext[i] == nowtext[j] ? common[i+1, j+1] + 1 : max(common[i+1, j], common[i, j+1])
    end
    i = j = 1
    while i <= m && j <= n
        if wastext[i] == nowtext[j]
            push!(out, (was[i], now[j]))
            i, j = i + 1, j + 1
        elseif common[i+1, j] >= common[i, j+1]
            i += 1
        else
            j += 1
        end
    end
    return out
end
