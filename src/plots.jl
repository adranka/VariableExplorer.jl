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
    x0, x1 = extrema(p.x)
    x0 == x1 && ((x0, x1) = (x0 - 1, x1 + 1))
    p.kind === :bars && ((x0, x1) = (x0 - 0.03 * (x1 - x0), x1 + 0.03 * (x1 - x0)))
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
    isempty(p.xlabel) || print(io, """<text x="$((left + w - right) / 2)" y="$(h - 12)" text-anchor="middle">$(p.xlabel)</text>""")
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
        print(io, """<path d="M$at 20h20" stroke="$color" stroke-width="1.5" stroke-dasharray="5 3"/><text x="$(at + 26)" y="24">$label</text>""")
    end
    print(io, """<path d="M$left $(h - bottom)H$(w - right)" stroke="#888"/></svg>""")
    return
end
