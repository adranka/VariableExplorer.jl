module DimensionalDataExt

import VariableExplorer
using DimensionalData: DimensionalData, AbstractDimArray, AnonDim, Dim, NoName, dims, lookup, name
using DimensionalData.Lookups: NoLookup

function VariableExplorer.axislabels(x::AbstractDimArray)
    names = map(d -> d isa AnonDim ? nothing : Symbol(name(d)), dims(x))
    keys = map(l -> l isa NoLookup ? nothing : parent(l), lookup(x))
    return (; data = parent(x), names, keys)
end

# Blocks of an array on a GPU or on disk are read without the wrapper.
VariableExplorer.hostread(x::AbstractDimArray, ranges::AbstractUnitRange...) = VariableExplorer.hostread(parent(x), ranges...)
VariableExplorer.remotestore!(x::AbstractDimArray, v, idx...) = VariableExplorer.remotestore!(parent(x), v, idx...)

# A `DimArray` doesn't print as code.
function VariableExplorer.showcode(io::IO, x::AbstractDimArray)
    l = VariableExplorer.axislabels(x)
    print(io, "DimArray(")
    show(io, VariableExplorer.hostcopy(l.data))
    print(io, ", (")
    for (d, keys) in zip(dims(x), l.keys)
        if d isa AnonDim
            print(io, "AnonDim()")
        else
            d isa Dim ? print(io, "Dim{", repr(name(d)), '}') : print(io, nameof(typeof(d)))
            if keys !== nothing
                print(io, '(')
                show(io, VariableExplorer.hostcopy(keys))
                print(io, ')')
            end
        end
        print(io, ", ")
    end
    print(io, ')')
    name(x) isa Union{NoName,Nothing} || print(io, "; name = ", repr(Symbol(name(x))))
    print(io, ')')
    return
end

end
