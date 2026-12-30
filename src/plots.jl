# Plots that extensions draw of a value, such as the density of a distribution or the times of a
# benchmark. They are SVG, so they need no plotting package. A tab shows one as a `Picture`.

"""
    Plot(x, y, kind; xlabel = "", marks = [])

What an SVG shows. `kind` is `:curve`, `:bars`, a line for each point, or `:histogram`, where `x` has
the edges of the bins, one more than `y` has counts. `marks` are vertical lines at a value of `x`, as
pairs of a text and that value.
"""
struct Plot
    x::Vector{Float64}
    y::Vector{Float64}
    kind::Symbol
    xlabel::String
    marks::Vector{Pair{String,Float64}}
end
Plot(x, y, kind::Symbol; xlabel = "", marks = Pair{String,Float64}[]) = Plot(x, y, kind, xlabel, marks)

const MARK_COLORS = ("#cb3c33", "#389826", "#9558b2")

"About `n` round numbers from `lo` to `hi`."
function plot_ticks(lo, hi, n)
    step = _nice_step((hi - lo) / n)
    return [round(k * step; sigdigits = 12) for k in ceil(Int, lo / step):floor(Int, hi / step)]
end

function Base.show(io::IO, ::MIME"image/svg+xml", p::Plot)
    w, h, left, right = 720, 420, 70, 20
    top, bottom = isempty(p.marks) ? 20 : 40, isempty(p.xlabel) ? 40 : 60
    lo, hi = extrema(p.x)
    lo == hi && ((lo, hi) = (lo - 1, hi + 1))
    margin = p.kind === :bars ? 0.03 * (hi - lo) : 0
    x0, x1 = lo - margin, hi + margin
    y1 = 1.05 * maximum(p.y)
    X(v) = round(left + (v - x0) / (x1 - x0) * (w - left - right); digits = 2)
    Y(v) = round(h - bottom - v / y1 * (h - top - bottom); digits = 2)
    text(v) = isinteger(v) && abs(v) < 1e6 ? string(Int(v)) : string(v)
    print(io, """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" width="$w" height="$h" font-family="sans-serif" font-size="13" fill="#555">""")
    for v in plot_ticks(0, y1, 5)
        print(io, """<path d="M$left $(Y(v))H$(w - right)" stroke="#ddd"/><text x="$(left - 8)" y="$(Y(v) + 4)" text-anchor="end">$(text(v))</text>""")
    end
    for v in plot_ticks(x0, x1, 8)
        print(io, """<path d="M$(X(v)) $(h - bottom)v5" stroke="#888"/><text x="$(X(v))" y="$(h - bottom + 20)" text-anchor="middle">$(text(v))</text>""")
    end
    isempty(p.xlabel) || print(io, """<text x="$((left + w - right) / 2)" y="$(h - 12)" text-anchor="middle">$(_escape(p.xlabel))</text>""")
    if p.kind === :histogram
        print(io, "<path d=\"")
        for (k, y) in enumerate(p.y)
            y > 0 && print(io, "M$(X(p.x[k])) $(Y(0))V$(Y(y))H$(X(p.x[k+1]))V$(Y(0))Z")
        end
        print(io, "\" fill=\"#4063d8\" fill-opacity=\".75\" stroke=\"#fff\" stroke-width=\".5\"/>")
    elseif p.kind === :bars
        width = clamp(0.6 * (w - left - right) / length(p.x), 1, 24)
        print(io, "<path d=\"", ("M$(X(x)) $(Y(0))V$(Y(y))" for (x, y) in zip(p.x, p.y))..., "\" stroke=\"#4063d8\" stroke-width=\"$width\"/>")
    else
        curve = join(("$(X(x)) $(Y(y))" for (x, y) in zip(p.x, p.y)), "L")
        print(io, "<path d=\"M$(X(first(p.x))) $(Y(0))L$(curve)L$(X(last(p.x))) $(Y(0))Z\" fill=\"#4063d8\" fill-opacity=\".15\"/>")
        print(io, "<path d=\"M$curve\" fill=\"none\" stroke=\"#4063d8\" stroke-width=\"2\" stroke-linejoin=\"round\"/>")
    end
    # Their texts are in a row above the plot, where they can't cover each other.
    for (k, (label, v)) in enumerate(p.marks)
        color, at = MARK_COLORS[mod1(k, end)], left + 200 * (k - 1)
        x0 <= v <= x1 && print(io, """<path d="M$(X(v)) $(top)V$(h - bottom)" stroke="$color" stroke-width="1.5" stroke-dasharray="5 3"/>""")
        print(io, """<path d="M$at 20h20" stroke="$color" stroke-width="1.5" stroke-dasharray="5 3"/><text x="$(at + 26)" y="24">$(_escape(label))</text>""")
    end
    print(io, """<path d="M$left $(h - bottom)H$(w - right)" stroke="#888"/></svg>""")
    return
end

# ---------------------------------------------------------------------------
# Lines

"""
    LinePlot(lines; xlabel = "")

Lines over the same axes, such as the states of a differential equation over time, as an SVG. `lines` are
tuples of a name, the values of `x` and those of `y`. A value that isn't finite leaves a gap.
There can be at most `length(LINE_COLORS)`.
"""
struct LinePlot
    lines::Vector{Tuple{String,Vector{Float64},Vector{Float64}}}
    xlabel::String
end
LinePlot(lines; xlabel = "") = LinePlot(lines, xlabel)

# Neighbors in this order can be told apart by the color blind.
const LINE_COLORS = ("#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647")

"Points of a line that look the same when drawn: the lowest and highest of each of `n` parts of a long one."
function thin_line(x, y, n = 1000)
    length(x) <= 4n && return x, y
    keep = Int[]
    for part in Iterators.partition(eachindex(x), cld(length(x), n))
        # So that gaps stay.
        gap = findfirst(!isfinite, view(y, part))
        ys = [isfinite(v) ? v : zero(v) for v in view(y, part)]
        append!(keep, sort!(unique!(Int[first(part), part[argmin(ys)], part[argmax(ys)], (gap === nothing ? () : (part[gap],))..., last(part)])))
    end
    return x[keep], y[keep]
end

_escape(s) = replace(s, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;")

function Base.show(io::IO, ::MIME"image/svg+xml", p::LinePlot)
    lines = [(name, thin_line(x, y)...) for (name, x, y) in p.lines]
    xs = [v for (_, x, y) in lines for (v, w) in zip(x, y) if isfinite(v) && isfinite(w)]
    ys = [w for (_, x, y) in lines for (v, w) in zip(x, y) if isfinite(v) && isfinite(w)]
    isempty(xs) && throw(ArgumentError("nothing to plot"))
    widen((lo, hi)) = lo == hi ? (d = lo == 0 ? 1.0 : abs(lo) / 10; (lo - d, hi + d)) : (lo, hi)
    (x0, x1), (ymin, ymax) = widen(extrema(xs)), widen(extrema(ys))
    pad = 0.04 * (ymax - ymin)
    y0, y1 = ymin - pad, ymax + pad
    names = [_truncate(name, 18) for (name, _, _) in lines]
    legend = length(names) > 1
    w, left, right, bottom = 720, 80, 20, 60
    top = legend ? 24 + 20 * cld(length(names), 4) : 20
    h = 400 + top
    X(v) = round(left + (v - x0) / (x1 - x0) * (w - left - right); digits = 2)
    Y(v) = round(h - bottom - (v - y0) / (y1 - y0) * (h - top - bottom); digits = 2)
    text(v) = isinteger(v) && abs(v) < 1e6 ? string(Int(v)) : string(v)
    print(io, """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" width="$w" height="$h" font-family="sans-serif" font-size="13" fill="#555">""")
    for v in plot_ticks(y0, y1, 5)
        print(io, """<path d="M$left $(Y(v))H$(w - right)" stroke="$(v == 0 ? "#aaa" : "#ddd")"/><text x="$(left - 8)" y="$(Y(v) + 4)" text-anchor="end">$(text(v))</text>""")
    end
    for v in plot_ticks(x0, x1, 8)
        print(io, """<path d="M$(X(v)) $(h - bottom)v5" stroke="#888"/><text x="$(X(v))" y="$(h - bottom + 20)" text-anchor="middle">$(text(v))</text>""")
    end
    print(io, """<path d="M$left $(h - bottom)H$(w - right)" stroke="#888"/>""")
    isempty(p.xlabel) || print(io, """<text x="$((left + w - right) / 2)" y="$(h - 12)" text-anchor="middle">$(_escape(p.xlabel))</text>""")
    for (k, (_, x, y)) in enumerate(lines)
        print(io, "<path d=\"")
        pen = 'M'
        for (v, u) in zip(x, y)
            if isfinite(v) && isfinite(u)
                print(io, pen, X(v), ' ', Y(u))
                pen = 'L'
            else
                pen = 'M'
            end
        end
        print(io, "\" fill=\"none\" stroke=\"$(LINE_COLORS[k])\" stroke-width=\"2\" stroke-linejoin=\"round\"/>")
    end
    if legend
        for (k, name) in enumerate(names)
            at, row = left + 155 * ((k - 1) % 4), 20 + 20 * ((k - 1) ÷ 4)
            print(io, """<path d="M$at $(row)h20" stroke="$(LINE_COLORS[k])" stroke-width="3"/><text x="$(at + 26)" y="$(row + 4)">$(_escape(name))</text>""")
        end
    end
    print(io, "</svg>")
    return
end
