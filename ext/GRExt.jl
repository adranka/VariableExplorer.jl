# GR, which draws the figures of Plots.jl unless another backend is chosen.
#
# To save a figure to a file, Plots.jl first draws to GR's default output, which outside of
# notebooks and editors is a window. So while a tab's picture is drawn, that output is one that
# goes nowhere, and a window that is already open is left out.
module GRExt

import VariableExplorer
using GR: GR
using Base.Libc.Libdl: dllist, dlopen, dlsym

# GR has no function to ask what is open, but GKS, the library below it, has.
function _gks(name::Symbol)
    i = findfirst(path -> startswith(basename(path), r"(lib)?GKS\."), dllist())
    i === nothing && return nothing
    return dlsym(dlopen(dllist()[i]), name; throw_error = false)
end

"Whether GKS is closed, 0, or open: 2 with an output, and 3 with an active one."
function _state(f::Ptr{Cvoid})
    state = Ref{Cint}(0)
    ccall(f, Cvoid, (Ref{Cint},), state)
    return state[]
end

"The outputs that are drawn to."
function _active(f::Ptr{Cvoid})
    err, count, id = Ref{Cint}(0), Ref{Cint}(0), Ref{Cint}(0)
    nth(n) = (ccall(f, Cvoid, (Cint, Ref{Cint}, Ref{Cint}, Ref{Cint}), n, err, count, id); Int(id[]))
    nth(1)
    return [nth(n) for n in 1:count[]]
end

_nothing() = nothing

"""
Run `f` while `GR.updatews` does nothing. It would send the contents of a window that is open to it
again, even if it isn't active, and that shows the window again if the user has closed it. The file
that is drawn is complete without it, once closed. This relies on where GR keeps the addresses of
the functions of its library.
"""
function _without_updates(f)
    (isdefined(GR, :libGR_ptrs) && hasproperty(GR.libGR_ptrs, :gr_updatews)) || return f()
    original = GR.libGR_ptrs.gr_updatews
    GR.libGR_ptrs.gr_updatews = @cfunction(_nothing, Cvoid, ())
    try
        return f()
    finally
        GR.libGR_ptrs.gr_updatews = original
    end
end

function without_window(f)
    GR.init()   # it sets variables in `ENV`, which `withenv` would undo
    state, active = _gks(:gks_inq_operating_state), _gks(:gks_inq_active_ws)
    (state === nothing || active === nothing) && return f()
    if _state(state) == 0
        try
            return withenv(f, "GKSwstype" => "nul")
        finally
            # Or the next `display` would go nowhere too.
            _state(state) == 0 || GR.emergencyclosegks()
        end
    end
    outputs = _state(state) == 3 ? _active(active) : Int[]
    foreach(GR.deactivatews, outputs)
    try
        return _without_updates(f)
    finally
        # With `overwrite_figure = false`, Plots.jl closes everything.
        _state(state) == 0 || foreach(GR.activatews, outputs)
    end
end

function __init__()
    VariableExplorer.DRAW_HOOK[] = without_window
    return
end

end
