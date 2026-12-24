# The arrays of ComponentArrays.jl name parts of each dimension, and parts of those: the names are
# shown as `layer.weight[2,1]`.
module ComponentArraysExt

import VariableExplorer
using ComponentArrays: AbstractAxis, Axis, ComponentArray, ComponentVector, FlatAxis, PartitionedAxis, Shaped1DAxis, ShapedAxis, ViewAxis, getaxes, getdata

"The label of each position along an axis. They are made when they are read, as there can be millions."
struct Labels{A<:AbstractAxis} <: AbstractVector{String}
    axis::A
    len::Int
end
Base.size(l::Labels) = (l.len,)
function Base.getindex(l::Labels, i::Int)
    @boundscheck checkbounds(l, i)
    return chopprefix(label(l.axis, i), ".")
end

# The part of the label that the `i`th position of an axis adds.
label(@nospecialize(_), i) = "[$i]"
label(::Union{ShapedAxis{S},Shaped1DAxis{S}}, i) where {S} = "[$(join(Tuple(CartesianIndices(S)[i]), ','))]"
label(a::PartitionedAxis{P}, i) where {P} = "[$(cld(i, P))]" * label(a.ax, mod1(i, P))
function label(@nospecialize(a::Axis), i)
    map = typeof(a).parameters[1]
    for k in keys(map)
        part = map[k]
        inds = part isa ViewAxis ? typeof(part).parameters[1] : part
        at = findfirst(==(i), inds isa Integer ? (inds,) : inds)
        at === nothing && continue
        return ".$k" * (part isa Integer ? "" : part isa ViewAxis ? label(part.ax, at) : "[$at]")
    end
    return "[$i]"
end

function VariableExplorer.axislabels(x::ComponentArray{<:Any,N}) where {N}
    axs = getaxes(x)
    # A trailing dimension can lack an axis.
    keys = ntuple(d -> d <= length(axs) && axs[d] isa Axis && !(axs[d] isa FlatAxis) ? Labels(axs[d], size(x, d)) : nothing, N)
    return (; data = getdata(x), names = ntuple(_ -> nothing, N), keys)
end

# A short one prints its names too.
VariableExplorer.preview(x::ComponentVector) =
    length(x) <= VariableExplorer.MAX_INLINE_ARRAY && !VariableExplorer.isremote(x) ?
    VariableExplorer._truncate(replace(VariableExplorer._show_start(x, 4000), r"\s*\n\s*" => " "), VariableExplorer.MAX_PREVIEW_CHARS) :
    invoke(VariableExplorer.preview, Tuple{Any}, x)

# Blocks of an array on a GPU are read without the wrapper.
VariableExplorer.hostread(x::ComponentArray, ranges::AbstractUnitRange...) = VariableExplorer.hostread(getdata(x), ranges...)
VariableExplorer.remotestore!(x::ComponentArray, v, idx...) = VariableExplorer.remotestore!(getdata(x), v, idx...)

# A vector prints as a named tuple, and a matrix without names.
function VariableExplorer.showcode(io::IO, x::ComponentArray)
    print(io, "ComponentArray(")
    show(io, VariableExplorer.hostcopy(getdata(x)))
    foreach(a -> print(io, ", ", a), getaxes(x))
    print(io, ')')
    return
end

end
