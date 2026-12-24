module DistributionsExt

import VariableExplorer
using Distributions: ContinuousUnivariateDistribution, DiscreteUnivariateDistribution, Distribution, UnivariateDistribution,
    cov, entropy, kurtosis, mean, median, mode, pdf, quantile, skewness, std, support, var

# Not every distribution has all of these, or has them for all parameters.
_try(f, d) = try
    f(d)
catch
    nothing
end

const STATISTICS = (
    "Mean" => mean,
    "Median" => median,
    "Mode" => mode,
    "Variance" => var,
    "Standard deviation" => std,
    "Skewness" => skewness,
    "Excess kurtosis" => kurtosis,
    "Entropy" => entropy,
    "Minimum" => minimum,
    "Maximum" => maximum,
)

function statistics(d)
    rows = [(; statistic, value = Float64(v)) for (statistic, f) in STATISTICS for v in (_try(f, d),) if v isa Real]
    return (; statistic = first.(rows), value = last.(rows))
end

function quantiles(d)
    probability = [0.001, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95, 0.975, 0.99, 0.999]
    return (; probability, quantile = [quantile(d, p) for p in probability])
end

# ---------------------------------------------------------------------------
# A plot of the density, or of the probability of each value

"What an SVG shows: a curve, or with `bars` a line for each point."
struct Plot
    x::Vector{Float64}
    y::Vector{Float64}
    bars::Bool
end

const MAX_BARS = 300

function Plot(d::ContinuousUnivariateDistribution)
    lo, hi = Float64(quantile(d, 0.002)), Float64(quantile(d, 0.998))
    # A bit further, so that the curve also shows where the values end.
    margin = 0.05 * (hi - lo)
    x = range(lo - margin, hi + margin; length = 601)
    return _plot(x, d, false)
end

function Plot(d::DiscreteUnivariateDistribution)
    lo, hi = quantile(d, 0.001), quantile(d, 0.999)
    s = _try(support, d)
    x = s isa Vector ? filter(v -> lo <= v <= hi, s) : lo:hi
    return _plot(x[1:cld(length(x), MAX_BARS):end], d, true)
end

function _plot(x, d, bars)
    points = [(Float64(v), Float64(pdf(d, v))) for v in x]
    filter!(p -> all(isfinite, p), points)       # a density can be infinite at the ends
    length(points) > (bars ? 0 : 1) && any(p -> p[2] > 0, points) || throw(ArgumentError("nothing to plot"))
    return Plot(first.(points), last.(points), bars)
end

"About `n` round numbers from `lo` to `hi`."
function ticks(lo, hi, n)
    raw = (hi - lo) / n
    unit = exp10(floor(log10(raw)))
    step = unit * (raw <= unit ? 1 : raw <= 2unit ? 2 : raw <= 5unit ? 5 : 10)
    return [round(k * step; sigdigits = 12) for k in ceil(Int, lo / step):floor(Int, hi / step)]
end

function Base.show(io::IO, ::MIME"image/svg+xml", p::Plot)
    w, h, left, right, top, bottom = 720, 420, 70, 20, 20, 40
    x0, x1 = extrema(p.x)
    x0 == x1 && ((x0, x1) = (x0 - 1, x1 + 1))
    p.bars && ((x0, x1) = (x0 - 0.03 * (x1 - x0), x1 + 0.03 * (x1 - x0)))
    y1 = 1.05 * maximum(p.y)
    X(v) = round(left + (v - x0) / (x1 - x0) * (w - left - right); digits = 2)
    Y(v) = round(h - bottom - v / y1 * (h - top - bottom); digits = 2)
    text(v) = isinteger(v) && abs(v) < 1e6 ? string(Int(v)) : string(v)
    print(io, """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" width="$w" height="$h" font-family="sans-serif" font-size="13" fill="#555">""")
    for v in ticks(0, y1, 5)
        print(io, """<path d="M$left $(Y(v))H$(w - right)" stroke="#ddd"/><text x="$(left - 8)" y="$(Y(v) + 4)" text-anchor="end">$(text(v))</text>""")
    end
    for v in ticks(x0, x1, 8)
        print(io, """<path d="M$(X(v)) $(h - bottom)v5" stroke="#888"/><text x="$(X(v))" y="$(h - bottom + 20)" text-anchor="middle">$(text(v))</text>""")
    end
    if p.bars
        width = clamp(0.6 * (w - left - right) / length(p.x), 1, 24)
        print(io, "<path d=\"", ("M$(X(x)) $(Y(0))V$(Y(y))" for (x, y) in zip(p.x, p.y))..., "\" stroke=\"#4063d8\" stroke-width=\"$width\"/>")
    else
        curve = join(("$(X(x)) $(Y(y))" for (x, y) in zip(p.x, p.y)), "L")
        print(io, "<path d=\"M$(X(first(p.x))) $(Y(0))L$(curve)L$(X(last(p.x))) $(Y(0))Z\" fill=\"#4063d8\" fill-opacity=\".15\"/>")
        print(io, "<path d=\"M$curve\" fill=\"none\" stroke=\"#4063d8\" stroke-width=\"2\" stroke-linejoin=\"round\"/>")
    end
    print(io, """<path d="M$left $(h - bottom)H$(w - right)" stroke="#888"/></svg>""")
    return
end

# ---------------------------------------------------------------------------

function VariableExplorer.sections(d::UnivariateDistribution)
    list = Pair{String,Any}[]
    plot = _try(Plot, d)
    plot === nothing || push!(list, (plot.bars ? "Probabilities" : "Density") => VariableExplorer.Picture(plot))
    push!(list, "Statistics" => statistics(d))
    q = _try(quantiles, d)
    q === nothing || push!(list, "Quantiles" => q)
    return list
end

# Those of vectors and matrices.
function VariableExplorer.sections(d::Distribution)
    list = Pair{String,Any}[]
    for (name, f) in ("Mean" => mean, "Covariance" => cov)
        v = _try(f, d)
        v isa AbstractArray && push!(list, name => v)
    end
    return list
end

end
