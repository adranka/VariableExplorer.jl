# Makie, whose figures don't survive JLD2 once they have been drawn.
module MakieExt

import VariableExplorer
using Makie: Makie
using Makie.ComputePipeline: ComputeEdge, Computed
using Makie.FreeTypeAbstraction: FREE_FONT_LIBRARY, FTFont, FreeType, LIBRARY_LOCK, safe_free

# A scene remembers the screens it was drawn on. A backend's screen, such as CairoMakie's, holds
# pointers to memory of the process it was made in, which JLD2 loads as null, and Makie would draw on
# that screen again. Without it, Makie makes a new one.
VariableExplorer.afterload!(scene::Makie.Scene) = (empty!(scene.current_screens); nothing)

# A figure doesn't say which backend it was made with, and any will do, so which to load is up to the user.
VariableExplorer.loadhint(::Makie.Scene) =
    ismissing(Makie.current_backend()) ? "load a backend of Makie, for example with `using CairoMakie`" : nothing

# A font holds a pointer to what FreeType made of its file, which is null too, and drawing text with
# that crashes Julia. The font also has the contents of the file, so FreeType can read them again.
function VariableExplorer.afterload!(font::FTFont)
    getfield(font, :ft_ptr) == C_NULL || return nothing
    data = getfield(font, :mmapped)
    face = if data === nothing
        # It was opened in another way. Makie never closes the fonts it finds by name.
        getfield(Makie.to_font(getfield(font, :fontname)), :ft_ptr)
    else
        ref = Ref{FreeType.FT_Face}()
        err = @lock LIBRARY_LOCK FreeType.FT_New_Memory_Face(FREE_FONT_LIBRARY[1], data, length(data), 0, ref)
        err == 0 || error("FreeType can't read the font $(getfield(font, :fontname)) (error $err)")
        ref[]
    end
    setfield!(font, :ft_ptr, face)
    data === nothing || finalizer(safe_free, font)
    return nothing
end

# Makie refuses to draw if the outputs of a computation don't have the same `parent`. An array that
# is part of a cycle, as those of a `ComputeEdge` are, can become several equal ones when JLD2 loads
# it, and the edges with them are then different too.
function VariableExplorer.afterload!(c::Computed)
    edge = isdefined(c, :parent) ? c.parent : nothing
    edge isa ComputeEdge || return nothing
    for output in edge.outputs
        output.parent = edge
    end
    return nothing
end

end
