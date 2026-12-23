# Checks of the code itself. `runtests.jl` runs this in a process of its own, as JET needs much
# memory, and would also look at the methods that the other tests add. To run only this:
#
#     julia --project=test test/quality.jl

using VariableExplorer
using Aqua: Aqua
using Colors: Colors       # the colors of an image have methods only with its extension
using JET: JET
using Test

@testset "code quality" begin
    @testset "Aqua" begin
        Aqua.test_all(VariableExplorer)
    end

    # What JET reports depends on the version of Julia, so older ones and prereleases are left out.
    if VERSION >= v"1.13" && isempty(VERSION.prerelease)
        @testset "JET" begin
            JET.test_package(VariableExplorer; target_modules = (VariableExplorer,), toplevel_logger = nothing)
        end
    end
end
