module AxisKeysExt

import VariableExplorer
using AxisKeys: AxisKeys, KeyedArray, axiskeys
using AxisKeys.NamedDims: NamedDimsArray, dimnames

# Names and keys can wrap an array in either order, or one without the other.
const Labeled{T,N} = Union{KeyedArray{T,N},NamedDimsArray{<:Any,T,N}}

function VariableExplorer.axislabels(x::Labeled)
    # `:_` stands for a dimension without a name.
    names = map(n -> n === :_ ? nothing : n, dimnames(x))
    keys = AxisKeys.haskeys(x) ? axiskeys(x) : map(_ -> nothing, names)
    return (; data = AxisKeys.keyless_unname(x), names, keys)
end

# Blocks of a GPU array, or one in other processes, are read without the wrappers.
VariableExplorer.hostread(x::Labeled, ranges::AbstractUnitRange...) = VariableExplorer.hostread(parent(x), ranges...)
VariableExplorer.remotestore!(x::Labeled, v, idx...) = VariableExplorer.remotestore!(parent(x), v, idx...)

# Neither type prints its keys as code.
VariableExplorer.showcode(io::IO, x::Labeled) = _showcode(io, x)
VariableExplorer.showcode(io::IO, x::PermutedDimsArray{<:Any,<:Any,<:Any,<:Any,<:Labeled}) = _showcode(io, x)

function _showcode(io::IO, x)
    l = VariableExplorer.axislabels(x)
    data = VariableExplorer.hostcopy(l.data)
    names = map(n -> something(n, :_), l.names)
    haskeys = !any(isnothing, l.keys)
    if !haskeys
        print(io, "NamedDimsArray(")
        show(io, data)
        print(io, ", ", names, ')')
    elseif all(isnothing, l.names)
        print(io, "KeyedArray(")
        show(io, data)
        print(io, ", ")
        show(io, l.keys)
        print(io, ')')
    elseif :_ in names || !allunique(names)
        print(io, "KeyedArray(NamedDimsArray(")
        show(io, data)
        print(io, ", ", names, "), ")
        show(io, l.keys)
        print(io, ')')
    else
        print(io, "KeyedArray(")
        show(io, data)
        for (k, (n, key)) in enumerate(zip(names, l.keys))
            print(io, k == 1 ? "; " : ", ")
            Base.show_sym(io, n)
            print(io, " = ")
            show(io, key)
        end
        print(io, ')')
    end
    return
end

end
