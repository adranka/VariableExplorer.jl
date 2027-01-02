# VariableExplorer.jl

[![Stable](https://img.shields.io/badge/docs-stable-blue.svg)](https://adranka.github.io/VariableExplorer.jl/stable/)
[![Dev](https://img.shields.io/badge/docs-dev-blue.svg)](https://adranka.github.io/VariableExplorer.jl/dev/)
[![Build Status](https://github.com/adranka/VariableExplorer.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/adranka/VariableExplorer.jl/actions/workflows/CI.yml?query=branch%3Amain)
[![Coverage](https://codecov.io/gh/adranka/VariableExplorer.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/adranka/VariableExplorer.jl)

[![A quick tour of VariableExplorer.jl (video, 36 seconds)](https://adranka.github.io/VariableExplorerMedia/intro.png)](https://adranka.github.io/VariableExplorerMedia/intro.mp4)

A variable explorer for the Julia REPL, in the style of Matlab and Spyder. It opens a window that lists your
variables with their type, size and a preview, and updates after every command.
Click a variable to see all of it, or double-click it to keep its tab open.

Requires Julia 1.12 or later.

## Installation

VariableExplorer isn't in Julia's General registry yet, so install it from GitHub:

```julia
using Pkg
Pkg.add(url = "https://github.com/adranka/VariableExplorer.jl")
```

## Usage

```julia
using VariableExplorer
variable_explorer()
```

> [!TIP]
> If the REPL is busy (e.g. running some heavy computation), the variable explorer
> will be frozen until it's complete. To make it run asynchronously, have julia
> start with at least two [interactive threads](https://docs.julialang.org/en/v1/manual/multi-threading/#Starting-Julia-with-multiple-threads): `julia --threads=auto,2`

Optionally you can pass in any module as the first argument. By default `Main` is passed in
(see the [caveat for Pluto](https://adranka.github.io/VariableExplorer.jl/dev/#Minor-Caveats)).

There's also a few keyword arguments you can pass into `variable_explorer`:
- `browser = false` - If set to `true` it will open a browser instead of an Electron app.
- `host = "127.0.0.1"` - The address to listen on. By default only your own computer can connect. See [Using another device](https://adranka.github.io/VariableExplorer.jl/dev/#Using-another-device) to change that.
- `port = 0` - Defaults to a free port the system picks or on `port` if given. Errors if another program is using that port.
- `readonly = false` - If set to `true` the variables will not be editable in the variable explorer.
- `poll_interval = 0.5` - How often in seconds the explorer checks for variable changes that didn't come from the REPL.
- `debug = false` - If set to `true` will print debug messages to a log file. You can also set this variable to a path and debug messages will be printed there.

If a background task changed something inside a variable, press the refresh button or call `refresh_explorer()`
to see it.

You can programmatically close the variable explorer by calling `close_variable_explorer()`

If running in the browser, you can call `VariableExplorer.explorer_url()` to get the URL of
the explorer.

## Features

- [View and edit](https://adranka.github.io/VariableExplorer.jl/dev/#Viewing-and-Editing-Variables) variables, each in its own tab or side by side in a split view
- Jump to any row and column by number, name or key
- Sort and filter tables, summarize them in [pivot tables](https://adranka.github.io/VariableExplorer.jl/dev/#Pivot-Tables), see statistics and plots of a column, and color numbers as a heatmap
- Read the docstrings of a variable and its type
- Copy variables, also as Julia code, or export them to a file
- [Save and load](https://adranka.github.io/VariableExplorer.jl/dev/#Saving-and-Loading) variables as JLD2 files
- See the local variables when [debugging](https://adranka.github.io/VariableExplorer.jl/dev/#Debuggers) in VS Code or with Infiltrator.jl
- Works in Pluto notebooks (read-only)

There are also some [minor caveats](https://adranka.github.io/VariableExplorer.jl/dev/#Minor-Caveats) to be aware of.

## Supported Types

| Type | How it's shown |
| --- | --- |
| Numbers, strings, dates, etc. | The value itself |
| Vectors and matrices | A grid. With 3 or more dimensions, you pick which slice to see |
| DataFrames and any other [Tables.jl](https://github.com/JuliaData/Tables.jl) table | A table you can sort, filter and pivot |
| Structs, dictionaries, sets and tuples | A tree. Double click an entry to open it in its own tab |
| Plots (Plots.jl, Makie.jl and others that can draw a PNG or SVG) | The plot, or its fields |
| Images (matrices of colors from Colors.jl) | The image, or its colors |
| Regressions (GLM.jl, MixedModels.jl, FixedEffectModels.jl and others that use StatsAPI.jl) | Tables of the coefficients, the fit and the residuals |
| Graphs (Graphs.jl) | Tables of the edges and vertices, or the adjacency matrix |
| Observables (Observables.jl, also as part of Makie.jl) | The value it holds, and tables of its listeners and of the observables it is computed from. Read-only |
| Distributions (Distributions.jl) | A plot of the density, or tables of statistics and quantiles |
| Benchmarks (BenchmarkTools.jl) | Tables of the statistics and samples, and a plot of the distribution of the times |
| Optimization models (JuMP.jl) | Tables of the solution, variables and constraints |
| Differential equations, nonlinear problems and optimizations (OrdinaryDiffEq.jl, NonlinearSolve.jl, Optimization.jl and others that use SciMLBase.jl) | Tables of the solution, parameters and statistics, with the names of a ModelingToolkit.jl system, and a plot over time. An ensemble is a table of its trajectories |
| Queues, stacks, linked lists and heaps (DataStructures.jl) | A list of what is inside, in the order it would be taken out |
| Counters and sorted multi-dictionaries (DataStructures.jl) | A table of the keys and their counts or values |
| Factorizations (LinearAlgebra and SparseArrays: `lu`, `qr`, `svd`, `eigen`, `cholesky`, etc.) | Each factor, and tables of the singular values |
| Dictionaries and indices (Dictionaries.jl) | A tree, like other dictionaries and sets. If the values are named tuples, also a table |

Some array types also get special treatment:

| Package | What's different |
| --- | --- |
| AxisKeys.jl, DimensionalData.jl, NamedArrays.jl, AxisArrays.jl | The keys are used as row and column headers |
| ComponentArrays.jl, LabelledArrays.jl | The name of each element is its header, such as `layer.weight[2,1]` |
| JuMP.jl containers | The same for a `DenseAxisArray`. A `SparseAxisArray` is a table of its keys and values |
| SparseArrays | Can show just the stored values. **Summary** plots where they are |
| Matrices of `Bool` | **Summary** plots where they are `true` |
| CategoricalArrays.jl | Sorted by level, and edited by picking a level |
| Unitful.jl | The unit goes in the header, so the values act like regular numbers |
| OffsetArrays.jl | Shows the actual indices |
| InfiniteArrays.jl | Shows the first part of it |
| CUDA.jl, AMDGPU.jl, Metal.jl, oneAPI.jl | Read in blocks, so it isn't slow |
| DistributedArrays.jl, HDF5.jl, DiskArrays.jl (e.g. Zarr.jl) | Also read in blocks, but read-only |

The best way to see them all is to run [demo/supported_types_demo.jl](demo/supported_types_demo.jl). If your own type isn't shown the
way you'd like, see [Custom views for custom types](https://adranka.github.io/VariableExplorer.jl/dev/extending/).

## More documentation

- [Full documentation](https://adranka.github.io/VariableExplorer.jl/dev/)
- [Changelog](CHANGELOG.md)
- [Custom views for custom types](https://adranka.github.io/VariableExplorer.jl/dev/extending/)
- [Dependence on Julia and other package internals](https://adranka.github.io/VariableExplorer.jl/dev/internals/)
- [VariableExplorer internal design](https://adranka.github.io/VariableExplorer.jl/dev/design/)
