# What the models of MixedModels.jl have besides the sections of any other model (see StatsAPIExt).
module MixedModelsExt

import VariableExplorer
using MixedModels: MixedModel, VarCorr, raneftables
using StatsAPI: StatisticalModel

"The standard deviation of each random effect, and its correlations with those above it in its group."
function variance_components(m)
    vc = VarCorr(m)
    rows = @NamedTuple{group::String, effect::String, variance::Float64, std::Float64, correlations::String}[]
    for (group, (; σ, ρ)) in pairs(vc.σρ)
        for (i, (effect, s)) in enumerate(pairs(σ))
            above = (i - 1) * (i - 2) ÷ 2      # how many correlations those before it have
            correlations = join((round(r; digits = 2) for r in ρ[above+1:above+i-1]), ", ")
            push!(rows, (; group = string(group), effect = string(effect), variance = abs2(s), std = s, correlations))
        end
    end
    vc.s === nothing || push!(rows, (; group = "Residual", effect = "", variance = abs2(vc.s), std = vc.s, correlations = ""))
    return NamedTuple{(:group, :effect, :variance, :std, :correlations)}(Tuple([r[k] for r in rows] for k in 1:5))
end

function VariableExplorer.sections(m::MixedModel)
    list = invoke(VariableExplorer.sections, Tuple{StatisticalModel}, m)
    any(s -> first(s) == "Coefficients", list) || return list      # it isn't fitted yet
    push!(list, "Variance components" => () -> variance_components(m))
    # A table for each grouping factor.
    append!(list, ["Random effects: $group" => () -> raneftables(m)[group] for group in keys(VarCorr(m).σρ)])
    return list
end

end
