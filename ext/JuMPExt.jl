# Optimization models, and the arrays that JuMP.jl keeps variables and constraints in when their
# indices aren't `1:n`.
module JuMPExt

import VariableExplorer
using JuMP: JuMP, GenericModel, all_constraints, all_variables, dual, dual_status, fix_value, has_duals, has_lower_bound,
    has_upper_bound, has_values, is_binary, is_fixed, is_integer, is_parameter, lower_bound, name, num_constraints, num_variables,
    objective_function, objective_sense, objective_value, primal_status, reduced_cost, solve_time, solver_name, termination_status,
    upper_bound, value
using JuMP.Containers: DenseAxisArray, SparseAxisArray
using Tables: Tables

# ---------------------------------------------------------------------------
# Models

"""
`f` of each of `xs`, or `missing` where it throws, as some solvers have no duals for some kinds of
constraints. It isn't tried again for others of that type, as throwing is slow.
"""
function each(f, xs, ::Type{T}) where {T}
    failed = Set{DataType}()
    return Union{Missing,T}[
        typeof(x) in failed ? missing : try
            f(x)
        catch
            push!(failed, typeof(x))
            missing
        end for x in xs]
end

"The text of each of the constraints `items`, made only when it is looked at, as that is slow for all of a big model."
struct Texts{V<:AbstractVector} <: AbstractVector{String}
    items::V
end
Base.size(t::Texts) = size(t.items)
Base.getindex(t::Texts, i::Int) = (c = t.items[i]; String(chopprefix(string(c), name(c) * " : ")))      # the name has a column

_kind(v) = is_binary(v) ? "binary" : is_integer(v) ? "integer" : is_parameter(v) ? "parameter" : "continuous"

# The results are left out if there are none, as before the model is solved or after it is changed.
function variable_table(m::GenericModel{T}) where {T}
    vs = all_variables(m)
    fixed = is_fixed.(vs)
    bound(has, get) = Union{Missing,T}[f ? fix_value(v) : has(v) ? get(v) : missing for (v, f) in zip(vs, fixed)]
    table = (; name = string.(vs))         # `_[1]` for one without a name
    has_values(m) && (table = (; table..., value = each(value, vs, T)))
    table = (; table..., lower = bound(has_lower_bound, lower_bound), upper = bound(has_upper_bound, upper_bound), fixed, kind = _kind.(vs))
    has_duals(m) && (table = (; table..., reduced_cost = each(reduced_cost, vs, T)))
    return table
end

function constraint_table(m::GenericModel)
    cs = all_constraints(m; include_variable_in_set_constraints = false)
    table = (; name = String[name(c) for c in cs], constraint = Texts(cs))
    # Those of a constraint on a vector are vectors.
    has_values(m) && (table = (; table..., value = _narrow(each(value, cs, Any))))
    has_duals(m) && (table = (; table..., dual = _narrow(each(dual, cs, Any))))
    return table
end

# So that numbers are sorted and filtered as such.
_narrow(v) = isempty(v) ? Float64[] : map(identity, v)

function solution_table(m)
    rows = Pair{String,Any}["Status" => termination_status, "Primal status" => primal_status, "Dual status" => dual_status]
    has_values(m) && push!(rows, "Objective value" => objective_value)
    push!(rows, "Sense" => objective_sense, "Objective" => objective_function, "Solver" => solver_name)
    # JuMP logs a warning when asked for it before.
    termination_status(m) == JuMP.OPTIMIZE_NOT_CALLED || push!(rows, "Solve time (s)" => solve_time)
    rows = [k => v for (k, f) in rows for v in each(f, (m,), Any) if v !== missing]
    return (; item = first.(rows), value = Any[v isa Real ? v : string(v) for (_, v) in rows])
end

VariableExplorer.sections(m::GenericModel) = (
    "Solution" => () -> solution_table(m),
    "Variables" => () -> variable_table(m),
    "Constraints" => () -> constraint_table(m),
)

_count(n, what) = n == 1 ? "1 $what" : "$n $(what)s"

VariableExplorer.sizestring(m::GenericModel) = _count(num_variables(m), "variable")
VariableExplorer.preview(m::GenericModel) = string(_count(num_variables(m), "variable"), ", ",
    _count(num_constraints(m; count_variable_in_set_constraints = false), "constraint"), ", ", termination_status(m))

# ---------------------------------------------------------------------------
# Containers

# JuMP calls a dimension without a name `#1`.
_dimname(n) = startswith(String(n), '#') ? nothing : n

"""
A `DenseAxisArray`, or a slice of one, indexed by position. Its own `axes` are the keys, which are
seldom ranges, so it can't be used as other arrays are.
"""
struct KeyedData{T,N,A<:AbstractArray{T,N}} <: AbstractArray{T,N}
    data::A
    names::NTuple{N,Union{Nothing,Symbol}}
    keys::NTuple{N,AbstractVector}
end
Base.size(x::KeyedData) = size(x.data)
Base.isassigned(x::KeyedData, i::Int...) = isassigned(x.data, i...)
Base.@propagate_inbounds Base.getindex(x::KeyedData{T,N}, i::Vararg{Int,N}) where {T,N} = x.data[i...]
Base.@propagate_inbounds Base.setindex!(x::KeyedData{T,N}, v, i::Vararg{Int,N}) where {T,N} = (x.data[i...] = v; x)

# A slice keeps the keys of the dimensions it has.
function Base.view(x::KeyedData{T,N}, inds::Vararg{Union{Int,Colon,AbstractUnitRange{Int}},N}) where {T,N}
    kept = Tuple(d for d in 1:N if !(inds[d] isa Int))
    return KeyedData(view(x.data, inds...), map(d -> x.names[d], kept), map(d -> x.keys[d][inds[d]], kept))
end

VariableExplorer.showas(x::DenseAxisArray) = KeyedData(x.data, map(_dimname, x.names), axes(x))
VariableExplorer.axislabels(x::KeyedData) = (; x.data, x.names, x.keys)
VariableExplorer.typestring(x::KeyedData{T,N}) where {T,N} = "DenseAxisArray{$(_typename(T)), $N}"
Base.summary(io::IO, x::KeyedData) = print(io, join(size(x), '×'), ndims(x) == 1 ? "-element " : " ", VariableExplorer.typestring(x))

_typename(T) = sprint(show, T; context = :compact => true)

VariableExplorer.showcode(io::IO, x::KeyedData) = _showcode(io, x)
VariableExplorer.showcode(io::IO, x::PermutedDimsArray{<:Any,<:Any,<:Any,<:Any,<:KeyedData}) = _showcode(io, x)

function _showcode(io::IO, x)
    l = VariableExplorer.axislabels(x)
    print(io, "Containers.DenseAxisArray(")
    show(io, VariableExplorer.hostcopy(l.data))
    for k in l.keys
        print(io, ", ")
        show(io, k)
    end
    all(isnothing, l.names) || print(io, "; names = ", ntuple(d -> something(l.names[d], Symbol('#', d)), ndims(x)))
    print(io, ')')
    return
end

"A `SparseAxisArray` as a table with the keys and value of each element. It has no size to show it as a grid."
struct EntryTable{A<:SparseAxisArray}
    array::A
end

Tables.istable(::Type{<:EntryTable}) = true
Tables.columnaccess(::Type{<:EntryTable}) = true
function Tables.columns(t::EntryTable)
    x = t.array
    names = Symbol[]
    for (d, n) in enumerate(x.names)
        push!(names, VariableExplorer._uniquename(something(_dimname(n), Symbol(:dim_, d)), names))
    end
    push!(names, VariableExplorer._uniquename(:value, names))
    ks = collect(keys(x.data))
    return VariableExplorer.ColumnTable(names, AbstractVector[([k[d] for k in ks] for d in 1:ndims(x))..., collect(values(x.data))])
end

VariableExplorer.showas(x::SparseAxisArray) = EntryTable(x)
# Its columns are copies, so an edit would be lost.
VariableExplorer._columnar(::EntryTable) = false
VariableExplorer.sizestring(t::EntryTable) = length(t.array) == 1 ? "1 entry" : "$(length(t.array)) entries"
VariableExplorer.typestring(t::EntryTable) = "SparseAxisArray{$(_typename(eltype(t.array))), $(ndims(t.array))}"
Base.summary(io::IO, t::EntryTable) = print(io, VariableExplorer.typestring(t), " with ", VariableExplorer.sizestring(t))

end
