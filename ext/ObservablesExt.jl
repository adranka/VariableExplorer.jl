# An observable is shown as the value it holds, with tables of what it is connected to.
#
# Its value can't be edited. Setting it would run its listeners, which can do anything, and changing
# something inside it wouldn't run them, so that what they keep up to date would no longer match.
module ObservablesExt

import VariableExplorer
using Observables: AbstractObservable, MapCallback, Observable, Observables, ObserverFunction, OnAny, SetindexCallback, observe, to_value

_hasvalue(o::Observable) = isdefined(o, :val)
_hasvalue(::AbstractObservable) = true

VariableExplorer.heldvalue(x::AbstractObservable) = (o = observe(x); _hasvalue(o) ? o[] : x)

function _describe(f, x::AbstractObservable, unset::String)
    o = observe(x)
    return _hasvalue(o) ? f(VariableExplorer._showas(o[])) : unset
end
# The type says that it is an observable.
VariableExplorer.preview(x::AbstractObservable) = _describe(VariableExplorer._preview, x, "#undef")
VariableExplorer.sizestring(x::AbstractObservable) = _describe(VariableExplorer._sizestring, x, "")

function VariableExplorer.sections(x::AbstractObservable)
    o = observe(x)
    list = Pair{String,Any}[]
    _hasvalue(o) && push!(list, "Value" => () -> o[])
    push!(list, "Listeners" => () -> listener_table(o))
    o isa Observable && !isempty(o.inputs) && push!(list, "Inputs" => () -> input_table(o))
    return list
end

"What runs when the value is set, in that order."
function listener_table(o::AbstractObservable)
    ls = copy(Observables.listeners(o))
    return (; priority = Int[first(l) for l in ls], action = String[_action(last(l)) for l in ls],
        defined_at = String[_place(last(l), (o,)) for l in ls])
end

"The observables that `o` is computed from, as by `map`."
function input_table(o::Observable)
    inputs = ObserverFunction[i for i in o.inputs]
    observables = [i.observable for i in inputs]
    return (; input = String[VariableExplorer.typestring(i) for i in observables], value = String[VariableExplorer._preview(i) for i in observables],
        defined_at = String[_place(i.f, (i.observable,)) for i in inputs])
end

_updates(o) = "updates an $(VariableExplorer.typestring(o)), now $(VariableExplorer._preview(o))"
_action(c::MapCallback) = _updates(c.result)
_action(c::SetindexCallback) = _updates(c.obs)
_action(c::OnAny) = _action(c.f)
_action(f::ObserverFunction) = _action(f.f)
function _action(@nospecialize(f))
    f isa Function || return "calls a $(VariableExplorer.typestring(f))"
    # A function made inside another one is called `#name#1`, and one without a name `#1` or `#1#2`.
    name = string(nameof(f))
    startswith(name, '#') || return "calls $name"
    inner = match(r"^#([^#\d][^#]*)", name)
    return inner === nothing ? "calls an anonymous function" : "calls $(inner[1])"
end

"Where the function was written that is called with the values of `args`, such as `app.jl:42`."
_place(c::Union{MapCallback,OnAny}, _) = _place(c.f, c.args)
_place(f::ObserverFunction, args) = _place(f.f, args)
_place(::SetindexCallback, _) = ""
function _place(@nospecialize(f), args)
    m = try
        which(f, Tuple{(typeof(to_value(a)) for a in args)...})
    catch
        # No method takes this value, or the observable has none.
        ms = methods(f)
        length(ms) == 1 ? only(ms) : return ""
    end
    return string(basename(string(m.file)), ':', m.line)
end

end
