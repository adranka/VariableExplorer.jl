# The styling of an `AnnotatedString`, such as `styled"{bold:text}"`, for its tab. StyledStrings.jl works out which
# face each part has, and the window draws it. It gets what to draw as data, not as HTML.

const StyledText = Union{Base.AnnotatedString,SubString{<:Base.AnnotatedString}}

"The most parts with a style of their own that are sent. A window gets slow with many more."
const MAX_STYLED_PARTS = 10_000

const FONT_WEIGHTS = Dict(:thin => 100, :extralight => 200, :light => 300, :semilight => 300, :normal => 400,
    :medium => 500, :semibold => 600, :bold => 700, :extrabold => 800, :black => 900)

# The page has colors for these, which depend on its theme.
const TERMINAL_COLORS = (:black, :red, :green, :yellow, :blue, :magenta, :cyan, :white, :bright_black, :bright_red, :bright_green,
    :bright_yellow, :bright_blue, :bright_magenta, :bright_cyan, :bright_white, :foreground, :background)

"What a tab needs to draw the styles of the text `x`: for each part that has one, where it starts and ends, and what it looks like."
function style_info(x::StyledText)
    parts = Dict{String,Any}[]
    d = Dict{String,Any}("styles" => parts)
    # Bytes that aren't valid text are replaced on the way, so the positions would be wrong.
    isvalid(x) && !isempty(x) || return d
    to = 0
    for (text, annotations) in Base.eachregion(Base.AnnotatedString(x))
        from = to
        # JavaScript counts characters outside the first plane, such as emoji, as two.
        to += sum(c -> codepoint(c) > 0xffff ? 2 : 1, String(text); init = 0)
        style = _style(annotations)
        isempty(style) && continue
        if length(parts) == MAX_STYLED_PARTS
            d["note"] = "showing the first $MAX_STYLED_PARTS styles"
            break
        end
        style["from"], style["to"] = from, to
        push!(parts, style)
    end
    return d
end
style_info(@nospecialize(x)) = Dict{String,Any}()

# The tab opens with the styled text itself, as these can't be edited (see `opens_plain`).
sections(x::StyledText) = isempty(Base.annotations(x)) ? nothing : ("Raw text" => () -> String(x), "Styles" => () -> _style_table(x))
opens_plain(::StyledText) = true
_plainname(::StyledText) = "Styled"

"""
A table of the annotations of `x`, in the order they are applied in: the characters that each covers, counted from 1,
the start of their text, and its label and value.
"""
function _style_table(x::StyledText)
    s = Base.AnnotatedString(x)
    text, annotations = String(s), Base.annotations(s)
    starts = collect(eachindex(text))
    # A range ends at either the first or the last byte of a character.
    position(byte) = searchsortedlast(starts, byte)
    from, to = [position(first(a.region)) for a in annotations], [position(last(a.region)) for a in annotations]
    covered = [1 <= i <= j ? _truncate(SubString(text, starts[i], starts[j]), MAX_CELL_CHARS) : "" for (i, j) in zip(from, to)]
    return (; from, to, text = covered, label = [a.label for a in annotations], value = Any[a.value for a in annotations])
end

"How the text with these `annotations` differs from other text."
function _style(annotations::Vector{<:NamedTuple})
    d = Dict{String,Any}()
    usual, face = StyledStrings.getface(), StyledStrings.getface(annotations)
    face.font == usual.font || (d["font"] = face.font)
    face.height == usual.height || (d["size"] = clamp(face.height / usual.height, 0.5, 4.0))
    face.weight === usual.weight || (d["weight"] = get(FONT_WEIGHTS, face.weight, 400))
    face.slant in (:italic, :oblique) && (d["slant"] = string(face.slant))
    face.strikethrough === true && (d["strikethrough"] = true)
    face.inverse === true && (d["inverse"] = true)
    fg, bg = _colorname(face.foreground), _colorname(face.background)
    fg in (nothing, "foreground") || (d["color"] = fg)
    bg in (nothing, "background") || (d["background"] = bg)
    line = face.underline
    if line !== nothing && line !== false
        color, kind = line isa Tuple ? line : line isa StyledStrings.SimpleColor ? (line, :straight) : (nothing, :straight)
        d["underline"] = Dict{String,Any}("kind" => string(kind), "color" => _colorname(color))
    end
    i = findlast(a -> a.label === :link && a.value isa AbstractString, annotations)
    i === nothing || (d["link"] = String(annotations[i].value))
    return d
end

"The color as `#rrggbb` or the name of one of `TERMINAL_COLORS`, or `nothing` if it is the usual one."
function _colorname(color)
    # A color can have the name of a face, whose color can too.
    for _ in 1:10
        color === nothing && return nothing
        v = color.value
        v isa Symbol || return "#" * join(string(c; base = 16, pad = 2) for c in (v.r, v.g, v.b))
        v in TERMINAL_COLORS && return string(v)
        v in (:grey, :gray) && return "bright_black"
        v === :default && return nothing
        color = StyledStrings.getface(v).foreground
    end
    return nothing
end
