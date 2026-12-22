# Matrices of the colors of Colors.jl, which are the images of JuliaImages.
module ColorsExt

import VariableExplorer
using Colors: Colorant, RGBA, red, green, blue, alpha

VariableExplorer.iscolor(::Type{<:Colorant}) = true

function VariableExplorer.rgba(c::Colorant)
    p = convert(RGBA{Float32}, c)
    return (red(p), green(p), blue(p), alpha(p))
end

end
