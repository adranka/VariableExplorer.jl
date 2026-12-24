# Regressions and other fitted models: those of GLM.jl, MixedModels.jl, FixedEffectModels.jl and
# whatever else has the functions of StatsAPI.jl. Not every model has all of them.
module StatsAPIExt

import VariableExplorer
using StatsAPI: StatsAPI, StatisticalModel
using Tables: Tables

# Some models print an error besides throwing one, as those of MixedModels.jl do for `r2`.
_try(f, m) = try
    Base.CoreLogging.with_logger(() -> f(m), Base.CoreLogging.NullLogger())
catch
    nothing
end

const FIT = (
    "Observations" => StatsAPI.nobs,
    "Degrees of freedom" => StatsAPI.dof,
    "Residual degrees of freedom" => StatsAPI.dof_residual,
    "R²" => StatsAPI.r2,
    "Adjusted R²" => StatsAPI.adjr2,
    "Deviance" => StatsAPI.deviance,
    "Log-likelihood" => StatsAPI.loglikelihood,
    "AIC" => StatsAPI.aic,
    "BIC" => StatsAPI.bic,
)

function fit_table(m)
    rows = [(; statistic, value = Float64(v)) for (statistic, f) in FIT for v in (_try(f, m),) if v isa Real]
    return (; statistic = first.(rows), value = last.(rows))
end

function observations(m)
    columns = [name => v for (name, f) in (:response => StatsAPI.response, :fitted => StatsAPI.fitted, :residual => StatsAPI.residuals)
               for v in (_try(f, m),) if v isa AbstractVector]
    allequal(length(v) for (_, v) in columns) || return (;)
    return (; columns...)
end

function VariableExplorer.sections(m::StatisticalModel)
    list = Pair{String,Any}[]
    coefficients = _try(StatsAPI.coeftable, m)
    Tables.istable(coefficients) && push!(list, "Coefficients" => Tables.columntable(coefficients))
    fit = fit_table(m)
    isempty(fit.value) || push!(list, "Fit" => fit)
    data = observations(m)
    isempty(data) || push!(list, "Observations" => data)
    return list
end

end
