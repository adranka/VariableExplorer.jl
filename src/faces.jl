# Editing the styling of an `AnnotatedString`. The editor of a text sends each change as a step: the text as it was
# then, the range that was selected, and the attributes to change. The steps are repeated here on the value, so that
# the styling moves along with what is typed between them as it does with any other edit.
#
# Several faces can apply to the same text, but the window edits one: they are first merged into a single
# `Face` that looks the same. A face with a name, such as `:bold`, becomes one that it inherits from.

const Face = StyledStrings.Face
const SimpleColor = StyledStrings.SimpleColor

const FACE_ATTRIBUTES = (:font, :height, :weight, :slant, :foreground, :background, :underline, :strikethrough, :inverse)
const FACE_WEIGHTS = (:thin, :extralight, :light, :semilight, :normal, :medium, :semibold, :bold, :extrabold, :black)
const FACE_SLANTS = (:normal, :italic, :oblique)
const FACE_LINES = (:straight, :double, :curly, :dotted, :dashed)

"The names of the faces that others can inherit from. All do from `:default` already."
_facenames() = sort!([string(k) for k in keys(StyledStrings.FACES.current[]) if k !== :default])

"""
The text `x` after the `steps` that the window sent, each with the `text` at that point, the range that was selected
(from `from` up to `to`, in JavaScript's characters), and the attributes to `set`.
"""
function restyle(x::StyledText, steps)
    s = Base.AnnotatedString(x)
    for step in steps
        text = string(step["text"])
        s = _retext(s, text)
        chars = _charrange(text, Int(step["from"]), Int(step["to"]))
        s = Base.AnnotatedString(s.string, _set_faces(Base.annotations(s), text, chars, step["set"]))
    end
    return x isa SubString ? SubString(s) : s
end
restyle(@nospecialize(x), steps) = isempty(steps) ? x : throw(EditError("only the styling of a styled string can be changed"))

"The positions of the characters of `text` between two offsets of JavaScript, which counts those outside the first plane as two."
function _charrange(text::String, from::Int, to::Int)
    first, last, at = 1, 0, 0
    for (i, c) in enumerate(text)
        at < from && (first = i + 1)
        at < to && (last = i)
        at += codepoint(c) > 0xffff ? 2 : 1
    end
    return first:last
end

"The characters that each annotation covers. A range ends at either the first or the last byte of a character."
function _covered(annotations, text::String)
    starts = collect(eachindex(text))
    return [searchsortedlast(starts, first(a.region)):searchsortedlast(starts, last(a.region)) for a in annotations]
end

"""
The parts of the characters `chars` of `text` in which the same faces apply, as pairs of a range and the one `Face` that
looks like all of them.
"""
function _face_parts(annotations, text::String, chars::UnitRange{Int})
    out = Pair{UnitRange{Int},Face}[]
    isempty(chars) && return out
    covered = _covered(annotations, text)
    starting, ending = Dict{Int,Vector{Int}}(), Dict{Int,Vector{Int}}()
    for (k, r) in enumerate(covered)
        r = intersect(r, chars)
        annotations[k].label === :face && !isempty(r) || continue
        push!(get!(Vector{Int}, starting, first(r)), k)
        push!(get!(Vector{Int}, ending, last(r) + 1), k)
    end
    bounds = sort!(unique!([first(chars); collect(keys(starting)); collect(keys(ending)); last(chars) + 1]))
    active = Int[]      # those that apply, in the order of the list
    for i in 1:length(bounds)-1
        at = bounds[i]
        filter!(k -> !(k in get(ending, at, ())), active)
        for k in get(starting, at, ())
            insert!(active, searchsortedfirst(active, k), k)
        end
        push!(out, at:bounds[i+1]-1 => _merge_faces(Any[annotations[k].value for k in active]))
    end
    return out
end

"One `Face` that looks like all `values` together, of which later ones go before earlier ones."
function _merge_faces(values::Vector{Any})
    face = Face()
    for v in values
        face = _add_face(face, v)
    end
    return face
end

_add_face(face::Face, v::Symbol) = _add_face(face, Face(inherit = v))
# The first of a list goes before the others.
_add_face(face::Face, v::Vector) = foldl(_add_face, Iterators.reverse(v); init = face)
_add_face(::Face, @nospecialize(v)) = throw(EditError("the styling here can't be edited: $(_typename(typeof(v))) isn't a face"))
function _add_face(face::Face, v::Face)
    # What it inherits goes before the attributes that `face` has, but after those of a single `Face`.
    inherited = _inherited(v.inherit)
    own = Dict{Symbol,Any}(k => getfield(face, k) for k in FACE_ATTRIBUTES)
    for k in FACE_ATTRIBUTES
        k === :height || getfield(inherited, k) === nothing || (own[k] = nothing)
    end
    # Relative heights are multiplied with what is below them, unless that is replaced.
    if inherited.height isa Int
        own[:height] = nothing
    elseif inherited.height !== nothing && face.height isa Int
        own[:height] = round(Int, face.height * inherited.height)
    end
    merged = merge(Face(; own...), _with(v, :inherit => Symbol[]))
    return _with(merged, :inherit => unique!([v.inherit; face.inherit]))
end

"What a face gets from those named `names`, of which earlier ones go first."
_inherited(names::Vector{Symbol}) = isempty(names) ? Face() : merge(Face(), Face(inherit = names))

_with(face::Face, changes::Pair{Symbol}...) =
    Face(; (k => getfield(face, k) for k in fieldnames(Face))..., changes...)

"The annotations of `text` with the attributes `set` changed for the characters `chars`."
function _set_faces(annotations, text::String, chars::UnitRange{Int}, set)
    changes = Pair{Symbol,Any}[_face_attribute(Symbol(k), v) for (k, v) in set]
    parts = _face_parts(annotations, text, chars)
    (isempty(changes) || isempty(parts)) && return annotations
    starts = collect(eachindex(text))
    out = empty(annotations)
    add(r, label, value) = isempty(r) || push!(out, (; region = starts[first(r)]:starts[last(r)], label, value))
    for (a, r) in zip(annotations, _covered(annotations, text))
        if a.label !== :face || isempty(intersect(r, chars))
            push!(out, a)
        else
            add(first(r):first(chars)-1, :face, a.value)
            add(last(chars)+1:last(r), :face, a.value)
        end
    end
    joined = Pair{UnitRange{Int},Face}[]
    for (r, face) in parts
        face = _with(face, changes...)
        if !isempty(joined) && last(joined[end]) == face
            joined[end] = first(first(joined[end])):last(r) => face
        else
            push!(joined, r => face)
        end
    end
    for (r, face) in joined
        face == Face() && continue
        # As it is written, `{bold:text}`.
        plain = length(face.inherit) == 1 && face == Face(inherit = face.inherit)
        add(r, :face, plain ? only(face.inherit) : face)
    end
    return out
end

# ---------------------------------------------------------------------------
# Attributes as the window sends and gets them, in which `nothing` is one that isn't set

"The attribute `k` with the value that `v`, which the window sent, stands for."
function _face_attribute(k::Symbol, v)
    k === :inherit && return k => (v === nothing ? Symbol[] : unique!([Symbol(_nametext(k, n)) for n in v]))
    k in FACE_ATTRIBUTES || throw(EditError("a face has no attribute `$k`"))
    v === nothing && return k => nothing
    k === :font && return k => _nametext(k, v)
    k === :height && return k => _parse_height(v)
    k === :weight && return k => _oneof(k, v, FACE_WEIGHTS)
    k === :slant && return k => _oneof(k, v, FACE_SLANTS)
    k in (:foreground, :background) && return k => _parse_color(v)
    if k === :underline && v isa AbstractDict
        kind = _oneof(k, get(v, "kind", nothing), FACE_LINES)
        color = get(v, "color", nothing)
        color = color === nothing ? nothing : _parse_color(color)
        return k => kind !== :straight ? (color, kind) : color === nothing ? true : color
    end
    v isa Bool || throw(EditError("`$v` isn't a valid $k"))
    return k => v
end

_oneof(k, v, all) = (i = findfirst(x -> string(x) == v, all)) === nothing ? throw(EditError("`$v` isn't a valid $k")) : all[i]
_nametext(k, v) = v isa AbstractString && !isempty(strip(v)) ? String(strip(v)) : throw(EditError("`$v` isn't a valid $k"))
_parse_color(v) = @something(tryparse(SimpleColor, _nametext("color", v)), throw(EditError("`$v` isn't a valid color")))

# A height is relative to that of the text around it, or a number of points, which are stored as tenths.
function _parse_height(v)
    n, unit = v isa AbstractDict ? (get(v, "value", nothing), get(v, "unit", "")) : (nothing, "")
    n isa Real && isfinite(n) && 0 < n <= 1000 || throw(EditError("the height must be a number above 0 and up to 1000"))
    return unit == "pt" ? max(1, round(Int, 10n)) : Float64(n)
end

_height_info(h::Int) = Dict{String,Any}("value" => h / 10, "unit" => "pt")
_height_info(h::Float64) = Dict{String,Any}("value" => h, "unit" => "x")

_colortext(c::SimpleColor) = c.value isa Symbol ? string(c.value) : "#" * join(string(v; base = 16, pad = 2) for v in c.value)

function _attribute_info(k::Symbol, v)
    v === nothing && return nothing
    v isa Union{Int,Float64} && return _height_info(v)
    v isa SimpleColor && k !== :underline && return _colortext(v)
    if k === :underline && v !== false
        color, kind = v isa Tuple ? v : (v isa SimpleColor ? v : nothing, :straight)
        return Dict{String,Any}("kind" => string(kind), "color" => color === nothing ? nothing : _colortext(color))
    end
    return v isa Symbol ? string(v) : v
end

"""
What the window needs to edit the face of a part of the text `x`: its attributes, what those that aren't set get from the faces
it inherits from, and which are `mixed`, as they aren't the same in the whole part.
"""
function face_info(x::StyledText, from::Int, to::Int)
    s = Base.AnnotatedString(x)
    text = String(s)
    faces = unique!(last.(_face_parts(Base.annotations(s), text, _charrange(text, from, to))))
    isempty(faces) && push!(faces, Face())
    same(k) = allequal(getfield(f, k) for f in faces)
    face = first(faces)
    info(f, k) = same(k) ? _attribute_info(k, getfield(f, k)) : nothing
    d = Dict{String,Any}(string(k) => info(face, k) for k in FACE_ATTRIBUTES)
    d["inherit"] = same(:inherit) ? string.(face.inherit) : String[]
    d["mixed"] = [string(k) for k in fieldnames(Face) if !same(k)]
    inherited = same(:inherit) ? _inherited(face.inherit) : Face()
    d["inherited"] = Dict{String,Any}(string(k) => _attribute_info(k, getfield(inherited, k)) for k in FACE_ATTRIBUTES if getfield(inherited, k) !== nothing)
    return d
end
