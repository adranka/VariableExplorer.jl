module OffsetArraysExt

import VariableExplorer
using OffsetArrays: OffsetArray

# Blocks of a GPU array, or one in a file, are read without the offsets.
VariableExplorer.hostread(x::OffsetArray, ranges::AbstractUnitRange...) =
    VariableExplorer.hostread(parent(x), map((r, o) -> UnitRange{Int}(r) .- o, ranges, x.offsets)...)
VariableExplorer.remotestore!(x::OffsetArray, v, idx...) = VariableExplorer.remotestore!(parent(x), v, map(-, idx, x.offsets)...)

# It prints without its indices.
function VariableExplorer.showcode(io::IO, x::OffsetArray)
    print(io, "OffsetArray(")
    VariableExplorer.showcode(io, VariableExplorer.hostcopy(parent(x)))
    foreach(ax -> print(io, ", ", first(ax), ':', last(ax)), axes(x))
    print(io, ')')
end

end
