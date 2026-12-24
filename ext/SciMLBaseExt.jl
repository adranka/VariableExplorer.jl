# Problems, solutions and integrators of the SciML packages. Those of OrdinaryDiffEq.jl, NonlinearSolve.jl,
# Optimization.jl and others are all types of SciMLBase.jl. The names of states and parameters, such as those
# of a ModelingToolkit.jl system, come from SymbolicIndexingInterface.jl, whichever package gave them.
module SciMLBaseExt

import VariableExplorer
using VariableExplorer: ColumnTable, LINE_COLORS, LinePlot, Picture
using SciMLBase: SciMLBase, AbstractEnsembleProblem, AbstractEnsembleSolution, AbstractNoTimeSolution, AbstractODESolution,
    AbstractSciMLProblem, AbstractSciMLSolution, DEIntegrator, EnsembleSummary, NullParameters, successful_retcode
using SciMLBase.SymbolicIndexingInterface: all_variable_symbols, getp, getsym, independent_variable_symbols,
    parameter_index, parameter_symbols, parameter_values, variable_index, variable_symbols

"With more states than this, a solution is a grid rather than a table, and has no plot."
const MAX_STATES = 50

# Not every value has all of these, nor does every package support them.
_try(f, default = nothing) = try
    f()
catch
    default
end
_get(x, name::Symbol) = _try(() -> hasproperty(x, name) ? getproperty(x, name) : nothing)

_count(n, one, many = one * "s") = n == 1 ? "1 $one" : "$n $many"
_short(x) = sprint(show, x; context = (:compact => true, :limit => true))
_narrow(v) = map(identity, v)       # so that numbers are sorted and filtered as such

# A section that is a function would be called, as a neural network or a function can be the parameters.
_section(name, value) = Pair{String,Any}(name, () -> value)

# ---------------------------------------------------------------------------
# Names

"The names of the elements of an array without any: `u[1]`, or `u[1,2]` of a matrix. They are made when they are read."
struct Positions{N} <: AbstractVector{String}
    size::NTuple{N,Int}
end
Base.size(p::Positions) = (prod(p.size),)
function Base.getindex(p::Positions, i::Int)
    @boundscheck checkbounds(p, i)
    return "u[$(join(Tuple(CartesianIndices(p.size)[i]), ','))]"
end

"The symbols of the states of `x` and where each is in what was saved."
function state_symbols(x)
    syms = _try(() -> variable_symbols(x), ())
    found = Tuple{String,Int}[(string(s), i) for s in syms for i in (_try(() -> variable_index(x, s)),) if i isa Int]
    saved = _get(x, :saved_subsystem)
    saved === nothing && return found
    # With `save_idxs`. It maps the index of a state to where it was saved, except for a single integer
    # `i`, for which it is `1 => i`. That of a single symbol is `i => 1`.
    map = saved.state_map
    map === nothing && return found
    if length(map) == 1 && first(_get(x, :u)) isa Number
        from, to = only(map)
        return [(s, 1) for (s, i) in found if i == (from == 1 ? to : from)]
    end
    return [(s, map[i]) for (s, i) in found if haskey(map, i)]
end

"The name of each element of `u`, a state of `x`, or `nothing` if it has none."
function state_names(x, u)
    n = length(u)
    syms = state_symbols(x)
    if !isempty(syms) && allunique(last.(syms)) && all(((_, i),) -> i <= n, syms) && (length(syms) == n || _get(x, :saved_subsystem) !== nothing)
        names = collect(String, _positions(u))
        foreach(((s, i),) -> names[i] = s, syms)
        return names
    end
    # Those of ComponentArrays.jl and LabelledArrays.jl.
    l = u isa AbstractVector ? VariableExplorer.axislabels(u) : nothing
    l === nothing || l.keys[1] === nothing || return VariableExplorer.keytexts(l.keys[1], 1:n)
    return nothing
end

_positions(u) = u isa Number ? ["u"] : Positions(size(u))

time_name(x) = (s = _try(() -> independent_variable_symbols(x), ()); isempty(s) ? "t" : string(first(s)))

"A table of the names and values of the state `u`, or `u` itself if it has no names."
function state_table(x, u)
    u isa Union{Number,AbstractArray} || return u
    names = state_names(x, u)
    return names === nothing || VariableExplorer.isremote(u) ? u : (; name = names, value = u isa Number ? [u] : vec(u))
end

"""
The parameters of `x` as a table of their names and values, or as they are if they have no names.
It is `nothing` if there are none.
"""
function parameters(x)
    p = _try(() -> parameter_values(x))
    (p === nothing || p isa NullParameters || p isa AbstractArray && isempty(p)) && return nothing
    syms = _try(() -> parameter_symbols(x), ())
    isempty(syms) && return p
    # ModelingToolkit.jl also keeps the initial values of the states there.
    syms = [s for s in syms if !startswith(string(s), "Initial(")]
    isempty(syms) && return nothing
    # A `SymbolCache` lists them in no particular order.
    at = [_try(() -> parameter_index(x, s)) for s in syms]
    all(i -> i isa Int, at) && (syms = syms[sortperm(at)])
    return (; name = string.(syms), value = _narrow(Any[_try(() -> getp(x, s)(x), missing) for s in syms]))
end

_parameters!(list, x) = (p = parameters(x); p === nothing || push!(list, _section("Parameters", p)); list)

# ---------------------------------------------------------------------------
# States over time

"The states `u` at some times, as a matrix with a row for each. One that some times lack, as the number can change, is `missing`."
struct StateMatrix{T,U<:AbstractVector} <: AbstractMatrix{T}
    u::U
    len::Int
end
StateMatrix(u, len) = (T = eltype(eltype(u)); StateMatrix{all(v -> length(v) == len, u) ? T : Union{Missing,T},typeof(u)}(u, len))
Base.size(x::StateMatrix) = (length(x.u), x.len)
function Base.getindex(x::StateMatrix, i::Int, j::Int)
    @boundscheck checkbounds(x, i, j)
    v = x.u[i]
    return j <= length(v) ? v[firstindex(v)+j-1] : missing
end

"A `StateMatrix` with its times and names."
struct LabelledStates{T,X<:StateMatrix{T},K<:AbstractVector,N<:AbstractVector} <: AbstractMatrix{T}
    data::X
    time::String
    t::K
    names::N
end
Base.size(x::LabelledStates) = size(x.data)
Base.@propagate_inbounds Base.getindex(x::LabelledStates, i::Int, j::Int) = x.data[i, j]
VariableExplorer.axislabels(x::LabelledStates) = (; x.data, names = (Symbol(x.time), nothing), keys = (x.t, x.names))

"The states `u` at the times `t`: a table, or a grid if there are many."
function states_over_time(x, t, u)
    all(v -> v isa Union{Number,AbstractArray}, u) || return (; t, u)
    n, k = findmax(length, u)
    if u[k] isa AbstractArray && VariableExplorer.isremote(u[k])
        n > MAX_STATES && return u
        u = VariableExplorer.hostcopy.(u)
    end
    names = something(state_names(x, u[k]), _positions(u[k]))
    data = StateMatrix(u, n)
    n > MAX_STATES && return LabelledStates(data, time_name(x), t, names)
    return time_table(time_name(x), t, names, [data[:, j] for j in 1:n])
end

function time_table(time, t, names, columns)
    all = Symbol[]
    foreach(n -> push!(all, VariableExplorer._uniquename(Symbol(n), all)), [time; names])
    return ColumnTable(all, AbstractVector[t, columns...])
end

"The symbols of what was left out of the states because it follows from them, as ModelingToolkit.jl does."
function observed_symbols(sol)
    all = _try(() -> all_variable_symbols(sol), ())
    states = Set(string(s) for s in _try(() -> variable_symbols(sol), ()))
    return [s for s in all if !(string(s) in states)]
end

function observed_table(sol, syms)
    # All at once, as each call compiles a function. Together they fail if one does.
    rows = _try(() -> getsym(sol, syms)(sol))
    columns = rows === nothing ? [_try(() -> getsym(sol, s)(sol)) for s in syms] : [[r[j] for r in rows] for j in eachindex(syms)]
    ok = [c isa AbstractVector && length(c) == length(sol.t) for c in columns]
    # The elements of an array have columns of their own.
    any(k -> ok[k] && !(eltype(columns[k]) <: AbstractArray), eachindex(ok)) && (ok .&= [!(c isa AbstractVector{<:AbstractArray}) for c in columns])
    any(ok) || throw(ArgumentError("the observed variables can't be computed from what was saved"))
    return time_table(time_name(sol), sol.t, string.(syms[ok]), columns[ok])
end

# ---------------------------------------------------------------------------
# A plot of the states

const PLOTTED = Union{AbstractFloat,Integer,Rational}

_plottable(sol) = length(sol.t) > 1 && eltype(sol.t) <: PLOTTED && all(v -> v isa PLOTTED || v isa AbstractArray{<:PLOTTED}, sol.u) &&
    0 < maximum(length, sol.u) <= MAX_STATES

function state_plot(sol)
    t, u = sol.t, sol.u
    n, k = findmax(length, u)
    names = something(state_names(sol, u[k]), _positions(u[k]))
    shown = min(n, length(LINE_COLORS))
    # Between the times that were saved, if the solver can say, as there may be few of them.
    if _get(sol, :dense) === true && length(t) < 1000 && all(v -> length(v) == n, u)
        finer = _try() do
            ts = sort!(unique!([t; range(first(t), last(t); length = 1000)]); rev = last(t) < first(t))
            us = sol(ts).u
            length(us) == length(ts) ? (ts, us) : nothing
        end
        finer === nothing || ((t, u) = finer)
    end
    first(u) isa AbstractArray && VariableExplorer.isremote(first(u)) && (u = VariableExplorer.hostcopy.(u))
    data = StateMatrix(u, n)
    steps = _get(sol, :interp) isa SciMLBase.ConstantInterpolation
    lines = map(1:shown) do j
        x, y = Float64.(t), Float64[ismissing(v) ? NaN : v for v in view(data, :, j)]
        # They jump at each time, such as the counts of a jump process.
        steps && ((x, y) = (repeat(x; inner = 2)[2:end], repeat(y; inner = 2)[1:end-1]))
        return (names[j], x, y)
    end
    label = time_name(sol)
    n == 1 && (label = "$(names[1]) over $label")
    n > shown && (label *= " (the first $shown of $n states)")
    return LinePlot(lines; xlabel = label)
end

# ---------------------------------------------------------------------------
# How it went

const STATISTICS = (
    :naccept => "Accepted steps", :nreject => "Rejected steps", :nsteps => "Steps", :iterations => "Iterations", :time => "Solve time (s)",
    :nf => "Function evaluations", :nf2 => "Evaluations of the second function", :fevals => "Function evaluations",
    :gevals => "Gradient evaluations", :hevals => "Hessian evaluations", :njacs => "Jacobians", :nw => "W matrices",
    :nfactors => "Factorizations", :nsolve => "Linear solves", :nnonliniter => "Nonlinear iterations",
    :nnonlinconvfail => "Failed nonlinear solves", :nfpiter => "Fixed-point iterations", :nfpconvfail => "Failed fixed-point solves",
    :ncondition => "Callback conditions", :maxeig => "Largest eigenvalue",
)

"Those that were counted. A solver leaves the others at 0 or -1."
function counts(stats)
    stats === nothing && return Pair{String,Any}[]
    return Pair{String,Any}[label => v for (name, label) in STATISTICS for v in (_get(stats, name),)
                            if v isa Real && (v > 0 || (name === :nreject && v == 0 && something(_get(stats, :naccept), 0) > 0))]
end

_algorithm(alg) = alg === nothing ? nothing : alg isa Symbol ? string(alg) : string(nameof(typeof(alg)))

function item_table(rows)
    rows = [k => v for (k, v) in rows if v !== nothing]
    return (; item = first.(rows), value = Any[v isa Union{Real,AbstractString} ? v : _short(v) for (_, v) in rows])
end

result_table(sol, more...) = item_table(Pair{String,Any}["Return code" => _code(sol), "Algorithm" => _algorithm(_get(sol, :alg)), more..., counts(_get(sol, :stats))...])

_code(sol) = (c = _get(sol, :retcode); c === nothing ? nothing : string(c))

# ---------------------------------------------------------------------------
# Solutions

_hasstates(sol) = sol.u isa AbstractVector && !isempty(sol.u) && length(sol.u) == length(sol.t)

function VariableExplorer.sections(sol::AbstractODESolution)
    list = Pair{String,Any}[]
    if _hasstates(sol)
        push!(list, "Solution" => () -> states_over_time(sol, sol.t, sol.u))
        _plottable(sol) && push!(list, "Plot" => () -> Picture(state_plot(sol)))
        observed = observed_symbols(sol)
        isempty(observed) || push!(list, "Observed" => () -> observed_table(sol, observed))
    end
    _parameters!(list, sol.prob)
    return push!(list, "Statistics" => () -> result_table(sol, "Start" => isempty(sol.t) ? nothing : first(sol.t),
        "End" => isempty(sol.t) ? nothing : last(sol.t), "Saved times" => length(sol.t)))
end

_states(u) = u isa Number ? "1 state" : u isa AbstractVector ? _count(length(u), "state") : u isa AbstractArray ? "$(join(size(u), '×')) states" : ""
_span(t0, t1) = "t = $(_short(t0)) to $(_short(t1))"
_join(parts...) = join(filter(!isempty, collect(String, parts)), ", ")

VariableExplorer.preview(sol::AbstractODESolution) = _hasstates(sol) ?
    _join(_states(first(sol.u)), _count(length(sol.t), "time"), _span(first(sol.t), last(sol.t)), something(_code(sol), "")) :
    _join("nothing saved", something(_code(sol), ""))

# Of equations without time, optimizations and integrals.
function VariableExplorer.sections(sol::AbstractNoTimeSolution)
    list = Pair{String,Any}[_section("Solution", state_table(sol, sol.u))]
    for (name, field) in ("Residual" => :resid, "Eigenvectors" => :vectors, "Duals" => :dual)
        v = _get(sol, field)
        v isa Union{Number,AbstractArray} && push!(list, _section(name, v))
    end
    _parameters!(list, sol)
    iters = _get(sol, :iters)
    return push!(list, "Statistics" => () -> result_table(sol, "Objective value" => _get(sol, :objective), "Iterations" => iters isa Integer && iters > 0 ? iters : nothing))
end

function VariableExplorer.preview(sol::AbstractNoTimeSolution)
    objective = _get(sol, :objective)
    start = _join(something(_code(sol), ""), objective isa Real ? "objective = $(_short(objective))" : "")
    return VariableExplorer._truncate("$start: $(VariableExplorer.preview(sol.u))", VariableExplorer.MAX_PREVIEW_CHARS)
end

# In the cell of a table.
VariableExplorer.plainvalue(sol::Union{AbstractODESolution,AbstractNoTimeSolution}) = VariableExplorer.preview(sol)

# ---------------------------------------------------------------------------
# Ensembles

# As arrays, solutions with fewer times than others are filled up with zeros, and the same position isn't the same time.
VariableExplorer.viewkind(::AbstractEnsembleSolution) = :tree
VariableExplorer.sizestring(x::AbstractEnsembleSolution) = _count(length(x.u), "trajectory", "trajectories")

"A row for each solution, with its last state and the solution itself."
function trajectory_table(sols)
    names, columns = ["trajectory", "status"], AbstractVector[collect(eachindex(sols)), [something(_code(s), "") for s in sols]]
    finals = [s.u for s in sols]
    if all(s -> s isa AbstractODESolution, sols)
        append!(names, ["times", "end"])
        push!(columns, [length(s.t) for s in sols], _narrow([isempty(s.t) ? missing : last(s.t) for s in sols]))
        finals = [_hasstates(s) ? last(s.u) : nothing for s in sols]
    end
    u = first(finals)
    if all(v -> v isa Union{Number,AbstractArray} && size(v) == size(u), finals) && length(u) <= MAX_STATES && !(u isa AbstractArray && VariableExplorer.isremote(u))
        append!(names, something(state_names(first(sols), u), _positions(u)))
        append!(columns, [[v[j] for v in finals] for j in 1:length(u)])
    end
    push!(names, "solution")
    push!(columns, sols)
    return time_table(names[1], columns[1], names[2:end], columns[2:end])
end

_solutions(x) = x.u isa AbstractVector && !isempty(x.u) && all(s -> s isa Union{AbstractODESolution,AbstractNoTimeSolution}, x.u)

# What `output_func` returns can be anything.
VariableExplorer.sections(x::AbstractEnsembleSolution) = (
    _solutions(x) ? "Trajectories" => () -> trajectory_table(x.u) : _section("Results", x.u),
    "Statistics" => () -> item_table(Pair{String,Any}["Trajectories" => length(x.u), "Converged" => _get(x, :converged),
        "Elapsed time (s)" => _get(x, :elapsedTime), counts(_get(x, :stats))...]),
)

function VariableExplorer.preview(x::AbstractEnsembleSolution)
    s = VariableExplorer.sizestring(x)
    _solutions(x) || return s
    failed = count(!successful_retcode, x.u)
    return failed == 0 ? "$s, all successful" : "$s, $failed failed"
end

VariableExplorer.sizestring(x::EnsembleSummary) = _count(length(x.t), "time")
VariableExplorer.preview(x::EnsembleSummary) = "summary of $(_count(x.num_monte, "trajectory", "trajectories")) at $(_count(length(x.t), "time"))"
VariableExplorer.sections(x::EnsembleSummary) = Tuple(
    name => () -> states_over_time(x, x.t, getfield(x, field).u) for (name, field) in
    ("Mean" => :u, "Median" => :med, "Variance" => :v, "Low quantile" => :qlow, "High quantile" => :qhigh))

# ---------------------------------------------------------------------------
# Problems and integrators

function VariableExplorer.sections(prob::AbstractSciMLProblem)
    inner = _get(prob, :prob)
    inner isa AbstractSciMLProblem && return VariableExplorer.sections(inner)       # such as that of an ensemble
    list = Pair{String,Any}[]
    for name in (:A, :b)
        v = _get(prob, name)
        v isa AbstractArray && push!(list, _section(string(name), v))
    end
    u0 = _get(prob, :u0)
    u0 === nothing || push!(list, _section("Initial values", state_table(prob, u0)))
    _parameters!(list, prob)
    tspan, kwargs = _get(prob, :tspan), _get(prob, :kwargs)
    options = Pair{String,Any}[]
    tspan isa Tuple{Any,Any} && push!(options, "Start" => tspan[1], "End" => tspan[2])
    kwargs === nothing || append!(options, [string(k) => v for (k, v) in pairs(kwargs)])
    isempty(options) || push!(list, "Options" => () -> item_table(options))
    return isempty(list) ? nothing : list
end

function VariableExplorer.preview(prob::AbstractSciMLProblem)
    u0, tspan = _get(prob, :u0), _get(prob, :tspan)
    s = _join(_states(u0), tspan isa Tuple{Any,Any} ? _span(tspan...) : "")
    isempty(s) || return s
    A = _get(prob, :A)
    return A isa AbstractMatrix ? "$(join(size(A), '×')) linear system" : invoke(VariableExplorer.preview, Tuple{Any}, prob)
end
VariableExplorer.preview(prob::AbstractEnsembleProblem) = "ensemble of: " * VariableExplorer.preview(prob.prob)

function VariableExplorer.sections(x::DEIntegrator)
    list = Pair{String,Any}[_section("State", state_table(x, x.u))]
    sol = _get(x, :sol)
    if sol isa AbstractODESolution && _hasstates(sol)
        push!(list, "Solution so far" => () -> states_over_time(sol, sol.t, sol.u))
        _plottable(sol) && push!(list, "Plot" => () -> Picture(state_plot(sol)))
    end
    _parameters!(list, x)
    return push!(list, "Statistics" => () -> item_table(Pair{String,Any}["Time" => x.t, "Time step" => _get(x, :dt), "Algorithm" => _algorithm(_get(x, :alg)),
        "Return code" => sol === nothing ? nothing : _code(sol), counts(_get(something(sol, x), :stats))...]))
end

VariableExplorer.preview(x::DEIntegrator) = _join(_states(x.u), "at t = $(_short(x.t))", (dt = _get(x, :dt); dt === nothing ? "" : "dt = $(_short(dt))"))

end
