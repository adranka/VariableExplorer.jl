# The dictionaries and indices of Dictionaries.jl aren't an `AbstractDict` or `AbstractSet`. They are
# shown as one, rather than as the hash table they are made of.
module DictionariesExt

import VariableExplorer
using Dictionaries: AbstractDictionary, AbstractIndices, issettable

struct Entries{K,V,D<:AbstractDictionary{K,V}} <: AbstractDict{K,V}
    parent::D
end
struct Elements{T,D<:AbstractIndices{T}} <: AbstractSet{T}
    parent::D
end
const Wrapped = Union{Entries,Elements}

VariableExplorer.showas(d::AbstractDictionary) = Entries(d)
VariableExplorer.showas(i::AbstractIndices) = Elements(i)

Base.length(x::Wrapped) = length(x.parent)
Base.iterate(x::Elements, state...) = iterate(x.parent, state...)
Base.in(v, x::Elements) = v in x.parent

# A new dictionary, such as one from `similar`, can have values that aren't set.
_pair(d, k) = Pair{Any,Any}(k, isassigned(d, k) ? d[k] : Symbol("#undef"))
Base.iterate(x::Entries, state...) = iterate(Iterators.map(k -> _pair(x.parent, k), keys(x.parent)), state...)
Base.haskey(x::Entries, k) = haskey(x.parent, k)
Base.getindex(x::Entries, k) = x.parent[k]
Base.get(x::Entries, k, default) = get(x.parent, k, default)

# Only the value of a key that is there already can be set.
Base.setindex!(x::Entries, v, k) = (x.parent[k] = v; x)
VariableExplorer._hassetentry(x::Entries) = issettable(x.parent)
VariableExplorer.entry_content(x::Entries, k) = haskey(x, k) && isassigned(x.parent, k) ? Some(x.parent[k]) : nothing

# As the package itself prints them.
Base.show(io::IO, x::Wrapped) = show(io, x.parent)
Base.show(io::IO, mime::MIME"text/plain", x::Wrapped) = show(io, mime, x.parent)
Base.summary(io::IO, x::Wrapped) = print(io, VariableExplorer.sizestring(x), " in a ", VariableExplorer.typestring(x))
VariableExplorer.typestring(x::Wrapped) = VariableExplorer.typestring(x.parent)
# Counting the entries of a filtered one calls its function for each, and the size is asked for often.
VariableExplorer.sizestring(x::Wrapped) = Base.IteratorSize(x.parent) isa Base.SizeUnknown ? "" :
    length(x) == 1 ? "1 entry" : "$(length(x)) entries"

# ---------------------------------------------------------------------------
# A dictionary of rows, such as a summary of each group, is also a table.

function rows(x::Entries{K,V}) where {K,V}
    ps = collect(Pair{K,V}, x)
    names = [VariableExplorer._uniquename(:key, fieldnames(V)); fieldnames(V)...]
    return VariableExplorer.ColumnTable(names, AbstractVector[first.(ps), ([last(p)[n] for p in ps] for n in fieldnames(V))...])
end
VariableExplorer.sections(x::Entries{<:Any,V}) where {V<:NamedTuple} =
    isconcretetype(V) && fieldcount(V) > 0 ? ("Table" => () -> rows(x),) : nothing

# ---------------------------------------------------------------------------
# They print as `{"a" = 1}`, which isn't code.

function VariableExplorer.showcode(io::IO, x::Entries{K,V}) where {K,V}
    isempty(x) && return print(io, "Dictionary{", K, ", ", V, "}()")
    print(io, "dictionary([")
    for (n, (k, v)) in enumerate(x)
        n > 1 && print(io, ", ")
        _show(io, k)
        print(io, " => ")
        _show(io, v)
    end
    print(io, "])")
    return
end
function VariableExplorer.showcode(io::IO, x::Elements{T}) where {T}
    print(io, "Indices(")
    show(io, collect(T, x))
    print(io, ')')
    return
end
# Dictionaries can hold others.
_show(io, v) = VariableExplorer.showcode(io, VariableExplorer.showas(v))

end
