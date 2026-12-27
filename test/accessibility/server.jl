# Serves the explorer for `check.mjs`, with variables of each kind of view, and prints its address.

using Dates: Date
import VariableExplorer as VE

m = Module(:Demo)
Core.eval(m, quote
    struct Inner
        a::Int
        tags::Vector{String}
    end
    struct Outer
        name::String
        inner::Inner
        opts::Dict{Symbol,Any}
    end
    a_struct = Outer("run", Inner(3, ["x", "y"]), Dict{Symbol,Any}(:lr => 0.1, :layers => [1, 2, 3]))
    a_dict = Dict("k$i" => i for i in 1:1200)
    a_vector = collect(1.0:10_000.0)
    a_matrix = [sin(i * j) for i in 1:30, j in 1:5]
    wide = [i + j for i in 1:5, j in 1:250]
    slices = [i + j / k for i in 1:4, j in 1:5, k in 1:3]
    bits = [isodd(i * j) for i in 1:20, j in 1:20]
    a_table = (region = repeat(["n", "s", "e"], 10), revenue = collect(1.0:30.0), n = [i % 5 == 0 ? missing : i for i in 1:30], day = [$(Date(2026)) for _ in 1:30])
    a_string = "Hello"
end)
srv = VE.start_server(VE.Tracker(m; isidle = () -> true))
println(VE.server_url(srv))
flush(stdout)
read(stdin)   # until the check closes it
VE.stop_server(srv)
