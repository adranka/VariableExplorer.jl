# Showing the variables of a Pluto notebook.
#
# Pluto runs the cells of a notebook in a module inside `Main`, called `workspace#1`, and makes
# another one for every run: variables that don't change are imported into it from the old one.
# So the explorer moves its tracker to the newest module. The notebook's process has Pluto's
# `PlutoRunner` in `Main`, which counts these modules and keeps how long each cell took.
#
# A notebook is always read-only. Pluto wouldn't run the cells that use an edited variable, so
# they would show results that no longer match it.

function _pluto_runner()
    isdefinedglobal(Main, :PlutoRunner) || return nothing
    runner = getglobal(Main, :PlutoRunner)
    return runner isa Module && isdefined(runner, :moduleworkspace_count) ? runner : nothing
end

_isworkspace(mod::Module) = parentmodule(mod) === Main && startswith(String(nameof(mod)), "workspace#")

"The module that the notebook's cells run in now, or `nothing` outside of Pluto."
pluto_workspace() = Base.invokelatest(_pluto_workspace)

function _pluto_workspace()
    runner = _pluto_runner()
    runner === nothing && return nothing
    name = Symbol("workspace#", runner.moduleworkspace_count[])
    isdefinedglobal(Main, name) || return nothing
    mod = getglobal(Main, name)
    return mod isa Module ? mod : nothing
end

# Pluto captures the output of a cell while it runs, and gives `stdout` back at its end.
pluto_busy() = _pluto_runner() !== nothing && stdout isa IOContext

# This changes with every run, also one that makes no new variables.
function _pluto_run()
    runner = _pluto_runner()
    (runner === nothing || pluto_busy()) && return nothing
    return try
        (runner.moduleworkspace_count[], hash(collect(runner.cell_runtimes)))
    catch
        nothing            # a cell has just ended, or Pluto's internals have changed
    end
end

"""
Move `t` to the notebook's newest module. Returns `true` if cells have run since the last call,
so that values may have changed.
"""
function follow_pluto!(t::Tracker)
    _isworkspace(t.mod) || return false
    run = Base.invokelatest(_pluto_run)
    (run === nothing || run == t.plutorun) && return false
    # Between two cells, or before the first, the new module lacks variables. Wait for the last.
    sleep(0.05)
    run == Base.invokelatest(_pluto_run) || return false
    mod = pluto_workspace()
    mod === nothing && return false
    @lock t.scanlock begin
        t.mod = mod
        t.plutorun = run
    end
    return true
end
