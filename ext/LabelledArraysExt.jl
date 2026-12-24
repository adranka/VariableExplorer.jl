module LabelledArraysExt

import VariableExplorer
using LabelledArrays: LArray, SLArray

const Labelled{T,N} = Union{LArray{T,N},SLArray{<:Any,T,N}}

# A tuple with a symbol for each element, or in a named tuple the indices that each label stands for.
symbols(::LArray{<:Any,<:Any,<:Any,Syms}) where {Syms} = Syms
symbols(::SLArray{<:Any,<:Any,<:Any,<:Any,Syms}) where {Syms} = Syms

"The label of each element of a vector, made when it is read."
struct Labels{S} <: AbstractVector{String}
    symbols::S
    len::Int
end
Base.size(l::Labels) = (l.len,)
function Base.getindex(l::Labels, i::Int)
    @boundscheck checkbounds(l, i)
    return _label(l.symbols, i)
end
_label(s::Tuple, i) = i <= length(s) ? string(s[i]) : "[$i]"
function _label(s::NamedTuple, i)
    for (name, inds) in pairs(s)
        inds isa Integer && inds == i && return string(name)
        at = inds isa AbstractVector ? findfirst(==(i), inds) : nothing
        at === nothing || return "$name[$at]"
    end
    return "[$i]"
end

VariableExplorer.axislabels(x::Labelled{<:Any,1}) = (; data = x.__x, names = (nothing,), keys = (Labels(symbols(x), length(x)),))

# The labels of a matrix are those of single elements, not of rows and columns.
VariableExplorer.preview(x::Labelled) = VariableExplorer.preview(x.__x)

function VariableExplorer.showcode(io::IO, x::Labelled)
    s = symbols(x)
    if ndims(x) == 1 && s isa Tuple && length(s) == length(x) > 0
        print(io, x isa LArray ? "LVector" : "SLVector")
        VariableExplorer._show_value(io, NamedTuple{s}(Tuple(x)))
    elseif x isa LArray
        print(io, "LArray{", s, "}(")
        show(io, VariableExplorer.hostcopy(x.__x))
        print(io, ')')
    else
        print(io, "SLArray{Tuple{", join(size(x), ", "), "}, ", s, "}(")
        VariableExplorer._show_value(io, Tuple(x))
        print(io, ')')
    end
    return
end

end
