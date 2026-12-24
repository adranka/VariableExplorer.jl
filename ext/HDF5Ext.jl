module HDF5Ext

import VariableExplorer
using HDF5: HDF5, Dataset

"A dataset of an open HDF5 file, which isn't an array in HDF5.jl."
struct DatasetArray{T,N} <: AbstractArray{T,N}
    dataset::Dataset
    size::NTuple{N,Int}
end
Base.size(x::DatasetArray) = x.size
Base.getindex(x::DatasetArray{T,N}, i::Vararg{Int,N}) where {T,N} = only(VariableExplorer.hostread(x, map(k -> k:k, i)...))
Base.summary(io::IO, x::DatasetArray) = print(io, join(size(x), '×'), ' ', VariableExplorer.typestring(x))
VariableExplorer.typestring(x::DatasetArray) = "HDF5 dataset of $(eltype(x))"

function VariableExplorer.showas(d::Dataset)
    isvalid(d) || return d          # its file was closed
    n = size(d)
    isempty(n) && return read(d)
    T = HDF5.get_jl_type(d)
    T = T <: Union{Cstring,HDF5.FixedString} ? String : isconcretetype(T) ? T : Any
    return DatasetArray{T,length(n)}(d, n)
end

# A dataset is of no use without its file, so its contents are saved.
VariableExplorer.tosave(d::Dataset) = VariableExplorer.tosave(VariableExplorer.showas(d))

VariableExplorer.isremote(::DatasetArray) = true
VariableExplorer.isondisk(::DatasetArray) = true
VariableExplorer.canstore(::DatasetArray) = false

function VariableExplorer.hostread(x::DatasetArray{T}, ranges::AbstractUnitRange...) where {T}
    checkbounds(x, ranges...)
    any(isempty, ranges) && return Array{T}(undef, map(length, ranges))
    return Array(x.dataset[map(UnitRange{Int}, ranges)...])
end

end
