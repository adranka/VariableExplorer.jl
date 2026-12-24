module NamedArraysExt

import VariableExplorer
using NamedArrays: NamedArrays, NamedArray

function VariableExplorer.axislabels(x::NamedArray{<:Any,N}) where {N}
    return (; data = parent(x), names = ntuple(d -> Symbol(NamedArrays.dimnames(x, d)), N), keys = ntuple(d -> NamedArrays.names(x, d), N))
end

# Blocks of an array on a GPU are read without the wrapper.
VariableExplorer.hostread(x::NamedArray, ranges::AbstractUnitRange...) = VariableExplorer.hostread(parent(x), ranges...)
VariableExplorer.remotestore!(x::NamedArray, v, idx...) = VariableExplorer.remotestore!(parent(x), v, idx...)

# It prints as an array without names.
VariableExplorer.showcode(io::IO, x::NamedArray) = _showcode(io, x)
VariableExplorer.showcode(io::IO, x::PermutedDimsArray{<:Any,<:Any,<:Any,<:Any,<:NamedArray}) = _showcode(io, x)

function _showcode(io::IO, x)
    l = VariableExplorer.axislabels(x)
    print(io, "NamedArray(")
    show(io, VariableExplorer.hostcopy(l.data))
    print(io, ", ")
    show(io, l.keys)
    print(io, ", ", l.names, ')')
    return
end

end
