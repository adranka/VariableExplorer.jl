# Compile what the window asks for along with the package, so that the first tab, summary
# and pivot table open without a pause.
#
# The workload sends the messages the window would send, but opens no window or port and
# starts no task, which must not be left running while a package precompiles.

using Dates: Date, DateTime, Day
using PrecompileTools: @compile_workload

# Variables of the common types. Julia can't add variables to a module made while a package
# precompiles, so they are part of this one.
module WorkloadVariables

using Dates: Date
using ..VariableExplorer: ColumnTable

gaps(v) = convert(Vector{Union{Missing,eltype(v)}}, v)

number = 1.5
text = "some text"
floats = [1.0, 2.0, 3.0]
ints = [1, 2, 3]
words = ["b", "a", "b"]
matrix = [1.0 2.0; 3.0 4.0]
cube = zeros(2, 2, 2)
dict = Dict("a" => 1, "b" => 2)
tuple = (1, "a")
table = (s = words, d = [Date(2024, 1, 31), Date(2024, 2, 1), Date(2025, 1, 1)], i = ints, x = [1.0, 2.5, 4.0])
gappy = ColumnTable(collect(keys(table)), AbstractVector[gaps(v) for v in table])

end

# JLD2 compiles its code anew for each type it writes, which makes up almost all the time that a
# first save takes. So save more types than the window has to show here.
function _saved_values()
    values = Any[1, 1.5, 1.0f0, 0x01, true, 'c', :symbol, nothing, missing, 1 // 2, 1.0 + 2.0im, big(1), r"a",
        Date(2024, 1, 31), DateTime(2024, 1, 31), Day(1), Float64, sin,
        1:3, 1:2:5, 0.0:0.1:1.0, (1, 2), (1.0, 2.0), (1, "a"), (a = 1, b = "x"),
        [true, false], trues(2), trues(2, 2), Any[1, "a"], [(1, 2.0)], [(a = 1, b = "x")], [[1.0], [2.0]], [[1, 2]],
        [Date(2024, 1, 31)], [DateTime(2024, 1, 31)], [:a], view([1.0, 2.0], 1:1), [1.0 2.0]', Set([1]), Set(["a"]),
        Dict("a" => 1.0), Dict("a" => "b"), Dict("a" => [1.0]), Dict{String,Any}("a" => 1),
        Dict(:a => 1), Dict(:a => 1.0), Dict(:a => [1.0]), Dict{Symbol,Any}(:a => 1), Dict(1 => "a"), Dict(1 => 1)]
    for T in (Int, Int32, UInt8, Float64, Float32, ComplexF64)
        push!(values, ones(T, 2), ones(T, 2, 2), ones(T, 2, 2, 2))
    end
    append!(values, (Union{Missing,Int}[1, missing], Union{Missing,Float64}[1.0, missing], Union{Missing,String}["a", missing]))
    return Pair{Symbol,Any}[Symbol(:saved_, i) => v for (i, v) in enumerate(values)]
end

"Ask for what the window shows of each variable in `m`, and return the replies."
function _workload(m::Module)
    srv = ExplorerServer(nothing, 0, "", Tracker(m; isidle = () -> true), Client[], ReentrantLock(), Dict{String,Any}(), false)
    replies = Dict{String,Any}[]
    function ask(type, name, more...)
        reply = handle_message(srv, JSON.json(Dict{String,Any}("type" => type, "name" => name, more...)))
        _json(reply)
        push!(replies, reply)
        return reply["ok"] ? reply["data"] : nothing
    end
    slice(name, more...) = ask("slice", name, "r0" => 0, "r1" => 100, "c0" => 0, "c1" => 100, more...)

    scan!(srv.tracker; full = true)
    _json(hello_message(srv))
    foreach(v -> ask("describe", v["name"]), snapshot(srv.tracker))

    for name in ("floats", "ints", "words", "matrix")
        slice(name)
        slice(name, "heat" => "all")
        ask("summary", name, "col" => 0)
        ask("find_cell", name, "row" => "2", "col" => "1")
    end
    slice("cube", "path" => [Dict("s" => [1, 1, 1], "r" => 1, "c" => 2)])
    ask("children", "dict")
    ask("children", "tuple")
    ask("docs", "dict")

    for name in ("table", "gappy")
        slice(name)
        slice(name, "heat" => "col")
        slice(name, "sort" => [Dict("col" => 0, "desc" => false), Dict("col" => 2, "desc" => true)],
            "filter" => [Dict("col" => 0, "model" => Dict("filterType" => "text", "type" => "contains", "filter" => "b")),
                Dict("col" => 3, "model" => Dict("filterType" => "number", "type" => "greaterThan", "filter" => 0))])
        foreach(col -> ask("summary", name, "col" => col), 0:3)
        ask("find_cell", name, "row" => "2", "col" => "x")
        _workload_pivots(ask, slice, name)
    end

    # Copying and exporting, without the HTTP stream that carries the text.
    for name in ("matrix", "table")
        x = something(lookup(srv.tracker, name))
        cols = _viewkind(x) === :table ? tablecolumns(x) : nothing
        write_delimited(IOBuffer(), x, '\t'; cols)
        write_range(IOBuffer(), x, Dict{String,Any}("r0" => 0, "r1" => 2, "cols" => Any[0, 1]); cols)
        write_julia(IOBuffer(), x; cols)
    end

    # Saving and loading.
    mktempdir() do dir
        file = joinpath(dir, "workload.jld2")
        write_jld2(file, [current_variables(m); _saved_values()])
        read_jld2(file)
    end

    # The value is put back, as the tests run this again.
    for (old, new) in ((1.0, "2.5"), (2.5, "1.0"))
        ask("set_cell", "floats", "row" => 1, "col" => 0, "value" => new, "old" => old, "version" => version_of(srv.tracker, "floats"))
    end
    for values in ([["2.5"]], [["1.0"]])
        ask("set_cells", "floats", "range" => Dict("r0" => 0, "r1" => 1, "cols" => [0]), "values" => values, "version" => version_of(srv.tracker, "floats"))
    end
    return replies
end

function _workload_pivots(ask, slice, name)
    field(col, more...) = Dict{String,Any}("col" => col, more...)
    for (col, agg) in (("i", "sum"), ("i", "count"), ("i", "mean"), ("x", "sum"), ("x", "mean"), ("x", "max"), ("s", "count"))
        layout = Dict{String,Any}("rows" => [field("s"), field("i")], "columns" => [field("d", "group" => "year")],
            "values" => [field(col, "agg" => agg)], "filters" => [field("s", "exclude" => ["a"])])
        path = [Dict("p" => layout)]
        ask("describe", name, "path" => path)
        slice(name, "path" => path)
        slice(name, "path" => path, "sort" => [Dict("col" => 0, "desc" => true), Dict("col" => 2, "desc" => true)])
    end
    layout = Dict{String,Any}("rows" => [field("d", "group" => "month"), field("x", "group" => "bins")])
    ask("describe", name, "path" => [Dict("p" => layout)])
    ask("describe", name, "path" => [Dict("d" => Dict("spec" => layout, "rows" => ["2024-01"], "columns" => []))])
    ask("pivot_items", name, "field" => field("s"))
    return
end

@compile_workload begin
    _workload(WorkloadVariables)
end
