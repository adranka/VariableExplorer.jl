module BenchmarkToolsExt

import VariableExplorer
using BenchmarkTools: BenchmarkGroup, BenchmarkTools, Trial, allocs, leaves, memory, params, prettymemory, prettytime
using Statistics: mean, median, std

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

# All in nanoseconds. The summary of a column has its histogram.
VariableExplorer.sections(t::Trial) = isempty(t.times) ? nothing :
    ("Statistics" => statistics(t), "Samples" => (; time_ns = t.times, gc_ns = t.gctimes))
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
