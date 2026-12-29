# A show and tell of what the variable explorer can display.
#
# The first time, from the root of the repository, install the packages. Plots.jl and Makie.jl
# take a few minutes:
#
#     julia --project=demo -e 'using Pkg; Pkg.instantiate()'
#
# With Julia 1.13 that installs the versions in Manifest-v1.13.toml, which the demo was tested with.
# If the dependencies of VariableExplorer have changed since, run `Pkg.resolve()` first.
#
# Then run the demo. `-i` keeps the REPL open, to change the variables and see the window follow:
#
#     julia --project=demo --threads=auto,2 -i demo/supported_types_demo.jl
#
# Click a variable in the window to see it, or double-click it to keep its tab open. The comments say what to try.

using VariableExplorer

using AxisKeys: KeyedArray
using CategoricalArrays: categorical
using Colors: Gray, HSV, RGB, RGBA, @colorant_str
using DataFrames: DataFrame
using DataStructures: BinaryMinHeap, Queue, SortedMultiDict, counter
using Dates
using Dictionaries: Dictionary, Indices
using DimensionalData: DimArray, Ti, X, Y
using DistributedArrays: DistributedArrays, distribute
using Distributions: Gamma, MvNormal, Poisson
using GLM: @formula, lm
using Graphs: path_digraph, smallgraph
using HDF5: h5open
using InfiniteArrays: ∞
using JLArrays: JLArray, JLArrays
using LinearAlgebra: Symmetric, cholesky, eigen, lu, qr, svd
using OffsetArrays: OffsetArray
using OrdinaryDiffEqTsit5: EnsembleProblem, ODEFunction, ODEProblem, Tsit5, remake, solve
using Random: Random
using SciMLBase.SymbolicIndexingInterface: SymbolCache
using SparseArrays: sprand, spdiagm
using Unitful: @u_str
using VariableExplorer.StyledStrings: @styled_str
using UUIDs: UUID
import BenchmarkTools
# Both export `plot`, `lines` and more.
import CairoMakie
import HiGHS
import JuMP
import SciMLBase
import Plots

Random.seed!(1)   # the same numbers every time

# ---------------------------------------------------------------------------
# Single values. Click Edit on the tab, or double-click the value, to change them.

an_integer = 42
a_big_integer = big(2)^200
a_float = 6.02214076e23
a_rational = 22 // 7
a_complex = 3.0 + 4.0im
a_bool = true
a_char = 'λ'
a_symbol = :hello
a_missing = missing
a_date = Date(2026, 1, 31)
a_datetime = DateTime(2026, 1, 31, 13, 45)
a_uuid = UUID("123e4567-e89b-12d3-a456-426614174000")
a_version = v"1.12.0"
a_length = 12.5u"km"

a_string = "Hello, world!"
a_long_text = join(("Line $i: the quick brown fox jumps over the lazy dog." for i in 1:200), '\n')

# ---------------------------------------------------------------------------
# Vectors and matrices. Double-click a cell to edit it, and Ctrl+Z to undo. Summary shows
# statistics and plots. Right-click a header to format numbers.

vector_floats = randn(10_000)
vector_strings = ["apple", "banana", "cherry", "with a, comma"]
vector_missing = [1.5, missing, 3.5, missing, 5.5]
vector_dates = collect(Date(2026):Day(1):Date(2026, 12, 31))
vector_range = 0.0:0.25:100.0
vector_mixed = Any[1, "two", :three, [4, 5, 6], (six = 6,)]   # right-click a cell, Open in new tab

matrix_floats = randn(200, 12)
matrix_bools = [hypot(i - 20, j - 30) < 15 || rand() < 0.05 for i in 1:40, j in 1:60]   # Summary shows where it is true
matrix_wide = [1000 * i + j for i in 1:50, j in 1:350]        # pages of 100 columns
# To compare them, drag one tab to the right edge.
matrix_before = [round(sin(i / 5) * j; digits = 3) for i in 1:40, j in 1:8]
matrix_after = matrix_before .+ (rand(40, 8) .< 0.05)

# With more dimensions, pick the slice.
array_3d = [100 * k + 10 * i + j for i in 1:6, j in 1:8, k in 1:5]
array_4d = rand(4, 5, 6, 7)

# ---------------------------------------------------------------------------
# Tables. Click a header to sort, type under it to filter, and click Pivot for a pivot table:
# try `region` in Rows, `date` by quarter in Columns and `revenue` in Values.

table_sales = let n = 5_000
    units = rand(1:20, n)
    price = round.(5 .+ 95 .* rand(n); digits = 2)
    DataFrame(
        date = rand(Date(2025):Day(1):Date(2026, 12, 31), n),
        region = rand(["North", "South", "East", "West"], n),
        product = rand(["Gadget", "Gizmo", "Widget"], n),
        units = units,
        price = price,
        revenue = round.(units .* price; digits = 2),
        rating = [rand() < 0.1 ? missing : rand(1:5) for _ in 1:n],
    )
end
table_named_tuple = (city = ["Paris", "Lima", "Oslo"], population = [2_100_000, 10_000_000, 700_000])
table_rows = [(id = i, square = i^2, even = iseven(i)) for i in 1:100]
table_categories_units = DataFrame(
    size = categorical(rand(["small", "medium", "large"], 50); levels = ["small", "medium", "large"], ordered = true),
    mass = round.(100 .* rand(50); digits = 1) .* u"kg",
)

# ---------------------------------------------------------------------------
# Trees. Click the arrows to look inside, and double-click an entry to open it in its own tab.

struct Engine
    cylinders::Int
    displacement::Float64
end

struct Car
    name::String
    engine::Engine
    owners::Vector{String}
    services::Dict{Date,String}
end

tree_struct = Car("Beetle", Engine(4, 1.6), ["Ann", "Bob"], Dict(Date(2024, 5, 1) => "oil", Date(2025, 5, 3) => "brakes"))
tree_dict = Dict(
    "model" => Dict("layers" => [64, 32, 10], "activation" => :relu),
    "weights" => randn(64, 32),
    "history" => DataFrame(epoch = 1:20, loss = 1 ./ (1:20)),
)
tree_set = Set(["red", "green", "blue"])
tree_tuple = (1, "two", [3.0, 4.0], (five = 5,))
tree_named_tuple = (name = "run 1", seed = 1234, scores = [0.9, 0.8])
tree_big_dict = Dict(i => i^2 for i in 1:2_500)               # pages of 1,000 entries
tree_closure = let rate = 0.2, history = [100.0, 120.0]     # the variables it captured
    price -> price * (1 + rate) + sum(history)
end
tree_callable = Base.Fix2(^, 2)

# ---------------------------------------------------------------------------
# Collections of DataStructures.jl. The other button on the tab shows what they are made of.

collection_queue = foldl(push!, ["first", "second", "third"]; init = Queue{String}())
collection_heap = BinaryMinHeap(rand(1:1_000, 100))           # sorted
collection_counter = counter(rand(["red", "green", "blue"], 1_000))
collection_multidict = SortedMultiDict("fruit" => "apple", "vegetable" => "leek", "fruit" => "pear")

# Those of Dictionaries.jl are trees too. One of named tuples is also a table.
dictionary_ages = Dictionary(["Ann", "Bob", "Cleo"], [31, 27, 45])
dictionary_rows = Dictionary(["north", "south"], [(sales = 120, returns = 3), (sales = 95, returns = 8)])
dictionary_indices = Indices(["red", "green", "blue"])

# ---------------------------------------------------------------------------
# Images: matrices of colors. Click one for its actual size, or Array for its colors.

image_gradient = [RGB(x, y, 0.5) for y in range(0, 1; length = 200), x in range(0, 1; length = 300)]
image_mandelbrot = let limit = 80
    function escape(c)
        z = zero(c)
        for k in 1:limit
            abs2(z) > 4 && return k
            z = z^2 + c
        end
        return 0
    end
    steps = [escape(complex(x, y)) for y in range(-1.2, 1.2; length = 480), x in range(-2.2, 0.8; length = 600)]
    [k == 0 ? RGB(0.0, 0.0, 0.0) : convert(RGB{Float64}, HSV(360 * k / limit, 0.8, 1)) for k in steps]
end
image_pixel_art = Gray.([0 1 1 0; 1 0 0 1; 1 1 1 1; 1 0 0 1])  # small images are enlarged
image_transparent = [RGBA(1, 0, 0, hypot(x, y) < 1 ? 1 - hypot(x, y) : 0) for y in -1:0.02:1, x in -1:0.02:1]
image_color = colorant"orange"

# ---------------------------------------------------------------------------
# Plots. Change one in the REPL and see its tab follow:
#
#     Plots.plot!(plot_plots, [1, 2, 3], [9, 4, 1])

plot_plots = Plots.plot([1, 2, 3], [1, 4, 9]; label = "squares", title = "Plots.jl")
plot_heatmap = Plots.heatmap([sin(x) * cos(y) for y in 0:0.1:6, x in 0:0.1:6]; title = "Plots.jl heatmap")
plot_makie = let
    fig = CairoMakie.Figure(; size = (700, 350))
    x = 0:0.05:10
    ax = CairoMakie.Axis(fig[1, 1]; title = "Makie.jl", xlabel = "x")
    CairoMakie.lines!(ax, x, sin.(x); label = "sin")
    CairoMakie.lines!(ax, x, cos.(x); label = "cos")
    CairoMakie.axislegend(ax)
    CairoMakie.hist!(CairoMakie.Axis(fig[1, 2]; title = "Histogram"), vector_floats; bins = 40)
    fig
end

# ---------------------------------------------------------------------------
# Arrays with names and keys. Array and Table on the tab switch between two views.

keyed_matrix = KeyedArray(round.(10 .+ 15 .* rand(12, 3); digits = 1); month = Dates.monthabbr.(1:12), city = ["Paris", "Lima", "Oslo"])
keyed_dimensional = DimArray(rand(5, 4, 6), (X(10:10:50), Y([:a, :b, :c, :d]), Ti(Date(2026):Month(1):Date(2026, 6))); name = :signal)

# ---------------------------------------------------------------------------
# Special arrays

sparse_random = sprand(1_000, 1_000, 0.002)              # opens with its stored values
sparse_tridiagonal = spdiagm(-1 => fill(-1.0, 29), 0 => fill(2.0, 30), 1 => fill(-1.0, 29))
const A_CONSTANT = 299_792_458
declared_integer::Int = 1                                     # only integers can be set
declared_real::Real = 1
@enum Priority low_priority normal_priority high_priority
enums = rand([low_priority, normal_priority, high_priority], 100)      # double click a cell to pick another
enum_value = normal_priority
categories = categorical(rand(["low", "mid", "high"], 100); levels = ["low", "mid", "high"], ordered = true)
units_speeds = round.(30 .* rand(100); digits = 2) .* u"m/s"
offset_vector = OffsetArray([i^2 for i in -5:5], -5:5)        # indices -5 to 5
infinite_range = 1:∞

# ---------------------------------------------------------------------------
# Factorizations. The buttons on the tab show each factor.

factors_svd = svd(randn(100, 5) * randn(5, 8))                # three of the singular values are about 0
factors_eigen = eigen(Symmetric([2.0 1.0 0.0; 1.0 3.0 1.0; 0.0 1.0 4.0]))
factors_lu = lu(rand(6, 6))
factors_qr = qr(rand(8, 4))
factors_cholesky = cholesky([4.0 2.0; 2.0 3.0])
factors_sparse_lu = lu(sparse_tridiagonal)

# ---------------------------------------------------------------------------
# Arrays whose elements are elsewhere. They are read in blocks.

# JLArray stands in for the arrays of CUDA.jl, AMDGPU.jl and others, and needs no GPU.
# The first time you open it, its code takes some seconds to compile.
JLArrays.allowscalar(false)
remote_gpu = JLArray(rand(Float32, 100, 10))
# With `addprocs`, its parts would be in other processes.
remote_distributed = distribute(rand(100, 10))
# A dataset of a file, which is only read where you look.
remote_hdf5 = let file = joinpath(mktempdir(), "demo.h5")
    h5open(h -> (h["measurements"] = rand(1_000, 50)), file, "w")
    h5open(file)["measurements"]
end

# ---------------------------------------------------------------------------
# Models, distributions, graphs, benchmarks and optimization. The buttons on the tab switch between their parts.

model_regression = let x = randn(200)
    lm(@formula(y ~ x), DataFrame(; x, y = 1 .+ 2 .* x .+ randn(200)))
end
distribution_gamma = Gamma(2, 3)
distribution_poisson = Poisson(4)
distribution_normal_2d = MvNormal([1.0, 2.0], [2.0 0.5; 0.5 1.0])
graph_karate = smallgraph(:karate)
graph_directed = path_digraph(10)
benchmark_sort = BenchmarkTools.@benchmark sort(x) setup = (x = rand(1_000)) seconds = 1

# What to ship from each plant to each city, at the lowest cost.
optimization_model = JuMP.Model(HiGHS.Optimizer)
JuMP.set_silent(optimization_model)
optimization_shipped = let model = optimization_model
    supply = Dict("Seattle" => 350, "San Diego" => 600)
    demand = Dict("New York" => 325, "Chicago" => 300, "Topeka" => 275)
    distance = Dict("Seattle" => Dict("New York" => 2.5, "Chicago" => 1.7, "Topeka" => 1.8),
        "San Diego" => Dict("New York" => 2.5, "Chicago" => 1.8, "Topeka" => 1.4))
    JuMP.@variable(model, ship[plant = ["Seattle", "San Diego"], city = ["New York", "Chicago", "Topeka"]] >= 0)
    JuMP.@constraint(model, supplied[plant = ["Seattle", "San Diego"]], sum(ship[plant, :]) <= supply[plant])
    JuMP.@constraint(model, demanded[city = ["New York", "Chicago", "Topeka"]], sum(ship[:, city]) >= demand[city])
    JuMP.@objective(model, Min, sum(distance[p][c] * ship[p, c] for p in keys(supply), c in keys(demand)))
    JuMP.optimize!(model)
    JuMP.value.(ship)                                          # its keys are the headers
end

# Rabbits and foxes. ModelingToolkit.jl gives names to the states and parameters too.
ode_problem = let names = SymbolCache([:rabbits, :foxes], [:birth, :hunting, :death, :growth], :t)
    change(u, p, t) = [(p[1] - p[2] * u[2]) * u[1], (p[4] * u[1] - p[3]) * u[2]]
    ODEProblem(ODEFunction(change; sys = names), [1.0, 1.0], (0.0, 20.0), [1.5, 1.0, 3.0, 1.0])
end
ode_solution = solve(ode_problem, Tsit5())                     # try the plot
# From other numbers of rabbits. Double-click a solution to open it.
ode_ensemble = solve(EnsembleProblem(ode_problem; prob_func = (prob, context) -> remake(prob; u0 = [context.sim_id / 2, 1.0])), Tsit5(); trajectories = 10)

# ---------------------------------------------------------------------------
# Channels, with what waits in them. Open the first two in split view: a task takes the jobs one by one, and
# puts what it makes of them in the other.
channel_jobs = Channel{String}(30)
channel_results = Channel{Tuple{String,Int}}(Inf)
foreach(i -> put!(channel_jobs, "file$i.csv"), 1:30)
channel_worker = @async for job in channel_jobs
    sleep(2)                                                  # pretend to work
    put!(channel_results, (job, length(job)))
end
channel_full = foldl(push!, 1:3; init = Channel{Int}(3))
@async put!(channel_full, 4)                                  # waits until there is room
# The task fails at "three", which closes the channel. Its status says why.
channel_failed = Channel{Int}(5) do ch
    for s in ["1", "2", "three"]
        put!(ch, parse(Int, s))
    end
end

# Styled strings. Edit one: its styling moves along with the text.
styled_text = styled"{bold:Error:} no {red:file} in {italic,blue:/tmp/data}, {strikethrough:gone} {(underline=(red,curly)):typo}, {(fg=#ff8800):orange}, {(fg=white,bg=blue): badge } {inverse: inverse } {link={https://julialang.org}:link}"
styled_cells = [styled"{green:ok}", styled"{red:failed} twice"]

# Lazy iterators. Press "Read elements" to see what is in them.
lazy_generator = (i * j for i in 1:5, j in 1:4)
lazy_zip = zip(["a", "b", "c"], 1:3)
lazy_skipmissing = skipmissing([1, missing, 3])
lazy_rows = ((; n, square = n^2) for n in 1:100)               # opens as a table
lazy_endless = Iterators.countfrom(1)                         # only the start is read
lazy_once = eachline(IOBuffer("first\nsecond\nthird"))         # nothing is left after reading it

# Observables. Set `observable_points[] = rand(20, 2)`, and see both change.

observable_points = CairoMakie.Observable(rand(10, 2))
observable_means = map(points -> sum(points; dims = 1) ./ size(points, 1), observable_points)

# ---------------------------------------------------------------------------
# Your own types. `Track` is shown as the table that `showas` returns.

struct Track
    points::Vector{Tuple{Float64,Float64}}
end
VariableExplorer.showas(t::Track) = [(; x, y) for (x, y) in t.points]
VariableExplorer.preview(t::Track) = "Track with $(length(t.points)) points"

custom_track = Track([(cos(t), sin(t)) for t in range(0, 2π; length = 50)])

# ---------------------------------------------------------------------------

variable_explorer()
