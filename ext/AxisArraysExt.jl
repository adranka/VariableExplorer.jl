module AxisArraysExt

import VariableExplorer
using AxisArrays: AxisArray, axisnames, axisvalues

function VariableExplorer.axislabels(x::AxisArray)
    # Without keys of its own, a dimension has the numbers of its rows.
    keys = map(k -> k isa Base.OneTo ? nothing : k, axisvalues(x))
    return (; data = parent(x), names = axisnames(x), keys)
end

# Blocks of an array on a GPU are read without the wrapper.
VariableExplorer.hostread(x::AxisArray, ranges::AbstractUnitRange...) = VariableExplorer.hostread(parent(x), ranges...)
VariableExplorer.remotestore!(x::AxisArray, v, idx...) = VariableExplorer.remotestore!(parent(x), v, idx...)

# It prints as an array without keys.
VariableExplorer.showcode(io::IO, x::AxisArray) = _showcode(io, x)
VariableExplorer.showcode(io::IO, x::PermutedDimsArray{<:Any,<:Any,<:Any,<:Any,<:AxisArray}) = _showcode(io, x)

function _showcode(io::IO, x)
    l = VariableExplorer.axislabels(x)
    print(io, "AxisArray(")
    show(io, VariableExplorer.hostcopy(l.data))
    for d in 1:ndims(x)
        print(io, ", Axis{", repr(l.names[d]), "}(")
        show(io, something(l.keys[d], axes(l.data, d)))
        print(io, ')')
    end
    print(io, ')')
    return
end

end
