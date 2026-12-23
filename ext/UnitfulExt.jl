module UnitfulExt

import VariableExplorer
using Unitful: Unitful, NoUnits, Quantity, ustrip

function VariableExplorer.columnunit(::Type{Quantity{N,D,U}}) where {N<:Real,D,U}
    unit = U()
    unit === NoUnits && return nothing
    return (; label = string(unit), number = N, strip = ustrip, attach = n -> Quantity(convert(N, n), unit))
end

# `[1.0, 2.0]u"m"`, as an array of quantities doesn't print as code.
function VariableExplorer.showcode(io::IO, a::Array{<:Union{Missing,Quantity}})
    numbers = VariableExplorer.unitless(a)
    numbers === a && return show(io, a)
    show(io, collect(numbers))
    # `u"…"` can't read exponents like `s⁻¹`, which Unitful prints by default on macOS.
    unit = sprint(show, Unitful.unit(nonmissingtype(eltype(a))); context = :fancy_exponent => false)
    print(io, "u\"", replace(unit, ' ' => '*'), '"')
    return
end

end
