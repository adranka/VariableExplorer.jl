module DiskArraysExt

# The arrays of Zarr, NCDatasets, ArchGDAL and other packages that use DiskArrays.
import VariableExplorer
using DiskArrays: AbstractDiskArray

VariableExplorer.isremote(::AbstractDiskArray) = true
VariableExplorer.isondisk(::AbstractDiskArray) = true
# An edit of a cell would change the file.
VariableExplorer.canstore(::AbstractDiskArray) = false

# Also for views and slices, which are disk arrays too.
function VariableExplorer.hostread(x::AbstractDiskArray, ranges::AbstractUnitRange...)
    any(isempty, ranges) && return Array{eltype(x)}(undef, map(length, ranges))
    return Array(x[map(UnitRange{Int}, ranges)...])
end

end
