module DistributionsExt

import VariableExplorer
using VariableExplorer: Plot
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

const MAX_BARS = 300

function density_plot(d::ContinuousUnivariateDistribution)
    lo, hi = Float64(quantile(d, 0.002)), Float64(quantile(d, 0.998))
    # A bit further, so that the curve also shows where the values end.
    margin = 0.05 * (hi - lo)
    x = range(lo - margin, hi + margin; length = 601)
    return _plot(x, d, :curve)
end

function density_plot(d::DiscreteUnivariateDistribution)
    lo, hi = quantile(d, 0.001), quantile(d, 0.999)
    s = _try(support, d)
    x = s isa Vector ? filter(v -> lo <= v <= hi, s) : lo:hi
    return _plot(x[1:cld(length(x), MAX_BARS):end], d, :bars)
end

function _plot(x, d, kind)
    points = [(Float64(v), Float64(pdf(d, v))) for v in x]
    filter!(p -> all(isfinite, p), points)       # a density can be infinite at the ends
    length(points) > (kind === :bars ? 0 : 1) && any(p -> p[2] > 0, points) || throw(ArgumentError("nothing to plot"))
    return Plot(first.(points), last.(points), kind)
end

# ---------------------------------------------------------------------------

function VariableExplorer.sections(d::UnivariateDistribution)
    list = Pair{String,Any}[]
    plot = _try(density_plot, d)
    plot === nothing || push!(list, (plot.kind === :bars ? "Probabilities" : "Density") => VariableExplorer.Picture(plot))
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
