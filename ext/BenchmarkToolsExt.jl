module BenchmarkToolsExt

import VariableExplorer
using BenchmarkTools: BenchmarkGroup, BenchmarkTools, Trial, allocs, leaves, memory, params, prettymemory, prettytime
using Statistics: mean, median, quantile, std

function statistics(t::Trial)
    times, gc = t.times, t.gctimes
    rows = [
        "Minimum time" => prettytime(minimum(times)),
        "Median time" => prettytime(median(times)),
        "Mean time" => prettytime(mean(times)),
        "Maximum time" => prettytime(maximum(times)),
        "Standard deviation" => length(times) > 1 ? prettytime(std(times)) : "",
        "Mean GC time" => "$(prettytime(mean(gc))) ($(round(100 * sum(gc) / sum(times); digits = 1))%)",
        "Memory" => prettymemory(memory(t)),
        "Allocations" => string(allocs(t)),
        "Samples" => string(length(times)),
        "Evaluations per sample" => string(params(t).evals),
    ]
    return (; statistic = first.(rows), value = last.(rows))
end

"""
A histogram of the times, in the unit that suits their median. A few samples can take many times longer
than the rest, such as those with a garbage collection, and would squeeze it into one bar. So if
the slowest 1% takes up over half of the width, it is left out, and the label says so.
"""
function distribution(t::Trial)
    times = sort(t.times)
    mid = median(times)
    scale, unit = mid < 1e3 ? (1.0, "ns") : mid < 1e6 ? (1e3, "μs") : mid < 1e9 ? (1e6, "ms") : (1e9, "s")
    lo, hi = first(times), last(times)
    most = quantile(times, 0.99; sorted = true)
    label = "Time ($unit)"
    if lo < most && hi - lo > 2 * (most - lo)
        shown = times[1:searchsortedlast(times, most)]
        n = length(times) - length(shown)
        label *= n == 1 ? ", without a sample of $(prettytime(hi))" : ", without the $n slowest samples, of up to $(prettytime(hi))"
    else
        shown = times
    end
    h = VariableExplorer._histogram(shown ./ scale, false, clamp(ceil(Int, 2 * cbrt(length(shown))), 5, 60))
    edges = h["edges"]
    # Around a single value.
    first(edges) == last(edges) && (edges = first(edges) .* [0.95, 1.05])
    avg = mean(times)
    marks = ["Median $(prettytime(mid))" => mid / scale, "Mean $(prettytime(avg))" => avg / scale]
    return VariableExplorer.Plot(edges, h["counts"], :histogram; xlabel = label, marks)
end

# All in nanoseconds. The summary of a column has its histogram.
VariableExplorer.sections(t::Trial) = isempty(t.times) ? nothing :
    ("Statistics" => statistics(t), "Distribution" => () -> VariableExplorer.Picture(distribution(t)), "Samples" => (; time_ns = t.times, gc_ns = t.gctimes))
VariableExplorer.sizestring(t::Trial) = length(t.times) == 1 ? "1 sample" : "$(length(t.times)) samples"

"The results in a group and the groups inside it, or `nothing` if it hasn't been run."
function results(g::BenchmarkGroup)
    trials = [(join(keys, " / "), t) for (keys, t) in leaves(g) if t isa Trial && !isempty(t.times)]
    isempty(trials) && return nothing
    sort!(trials; by = first)
    each(f) = [f(t) for (_, t) in trials]
    return (; benchmark = first.(trials), minimum_ns = each(t -> minimum(t.times)), median_ns = each(t -> median(t.times)),
        memory_bytes = each(memory), allocs = each(allocs), samples = each(t -> length(t.times)))
end

VariableExplorer.sections(g::BenchmarkGroup) = (r = results(g); r === nothing ? nothing : ("Results" => r,))

end
