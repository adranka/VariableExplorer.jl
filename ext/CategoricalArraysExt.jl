module CategoricalArraysExt

import VariableExplorer
using CategoricalArrays: CategoricalArray, CategoricalValue, isordered, levels, unwrap

VariableExplorer.plainvalue(v::CategoricalValue) = unwrap(v)
VariableExplorer.choices(a::CategoricalArray) = levels(a)

# An array of categories doesn't print as code.
function VariableExplorer.showcode(io::IO, a::CategoricalArray)
    print(io, "categorical(")
    show(io, [unwrap(v) for v in a])
    print(io, "; levels = ")
    show(io, levels(a))
    print(io, isordered(a) ? ", ordered = true)" : ")")
    return
end

end
