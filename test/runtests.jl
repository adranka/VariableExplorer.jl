using VariableExplorer
using Test

const VE = VariableExplorer
const HTTP = VE.HTTP
const JSON = VE.JSON

struct Point
    x::Float64
    y::Float64
    tags::Vector{String}
end

mutable struct Partial
    a::Int
    b::Any
    Partial(a) = new(a)
end

@testset "VariableExplorer.jl" begin

@testset "viewkind" begin
    @test VE.viewkind("hello") === :text
    @test VE.viewkind(SubString("hello", 1, 3)) === :text
    @test VE.viewkind(1.5) === :text
    @test VE.viewkind([1, 2, 3]) === :grid
    @test VE.viewkind(rand(3, 4)) === :grid
    @test VE.viewkind(view(rand(4, 4), 1:2, :)) === :grid
    @test VE.viewkind(rand(2, 2, 2)) === :text
    @test VE.viewkind([(a = 1, b = "x")]) === :table
    @test VE.viewkind((a = [1, 2], b = [3, 4])) === :table
    @test VE.viewkind(Dict("a" => 1)) === :tree
    @test VE.viewkind((1, "two")) === :tree
    @test VE.viewkind(Point(1, 2, String[])) === :tree
    @test VE.viewkind(nothing) === :text
end

@testset "showvariable" begin
    @test VE.showvariable(:x, 1)
    @test !VE.showvariable(:f, sin)
    @test !VE.showvariable(:M, Base)
    @test !VE.showvariable(:T, Int)
    @test !VE.showvariable(:U, Vector)
    @test !VE.showvariable(Symbol("#1#2"), 1)
end

@testset "list columns" begin
    @test VE.sizestring(rand(3, 4)) == "3×4"
    @test VE.sizestring("héllo") == "5 chars"
    @test VE.sizestring(Dict(1 => 2)) == "1 entry"
    @test VE.sizestring((a = [1, 2, 3], b = [4, 5, 6])) == "3×2"
    @test VE.sizestring(1.0) == ""
    @test VE.preview([1, 2, 3]) == "[1, 2, 3]"
    @test VE.preview(rand(100, 100)) == "100×100 Matrix{Float64}"
    @test VE.preview("a\nb") == "\"a\\nb\""
    @test length(VE.preview(repeat("x", 1000))) == VE.MAX_PREVIEW_CHARS
    @test !occursin('\n', VE.preview(Dict(i => i for i in 1:3)))
    @test VE.typestring([1]) == "Vector{Int64}"
end

@testset "cell values" begin
    @test VE.cellvalue(1) === 1
    @test VE.cellvalue(Int32(3)) === 3
    @test VE.cellvalue(2.5) === 2.5
    @test VE.cellvalue(NaN) == "NaN"
    @test VE.cellvalue(-Inf) == "-Inf"
    @test VE.cellvalue(typemax(Int64)) == string(typemax(Int64))
    @test VE.cellvalue(true) === true
    @test VE.cellvalue(missing) == "missing"
    @test VE.cellvalue("text") == "text"
    @test VE.cellvalue(:sym) == ":sym"
    @test VE.cellvalue(1 // 2) == "1//2"
    # Every cell value must be valid JSON.
    @test JSON.json(VE.cellvalue.(Any[NaN, Inf, 1, "x", missing, nothing, 1 + 2im])) isa String
end

@testset "grids" begin
    A = reshape(1:12, 3, 4)
    info = VE.grid_info(A)
    @test info["nrows"] == 3 && info["ncols"] == 4 && info["numeric"]
    @test !info["float"]
    @test VE.grid_slice(A, 0, 2, 1, 3) == [[4, 7], [5, 8]]
    @test VE.grid_slice(A, 2, 10, 3, 10) == [[12]]          # clamped to the matrix
    @test VE.grid_slice([10, 20, 30], 1, 3, 0, 1) == [[20], [30]]
    @test VE.grid_slice(Vector{Any}(undef, 2), 0, 2, 0, 1) == [["#undef"], ["#undef"]]
    @test VE.grid_info(rand(2))["float"]
end

@testset "tables" begin
    t = (a = [1, 2, 3], b = ["x", "y", "z"])
    info = VE.table_info(t)
    @test info["nrows"] == 3 && info["ncols"] == 2
    @test [c["name"] for c in info["columns"]] == ["a", "b"]
    @test info["columns"][1]["numeric"] && !info["columns"][2]["numeric"]
    @test VE.table_slice(t, 1, 3, 0, 2) == [[2, "y"], [3, "z"]]
    rows = [(a = 1, b = 2.5), (a = 2, b = 3.5)]
    cols = VE.Tables.columns(rows)
    @test VE.table_slice(cols, 0, 2, 1, 2) == [[2.5], [3.5]]
end

@testset "trees" begin
    p = Point(1, 2, ["a"])
    c = VE.children(p)
    @test c["total"] == 3
    @test [ch["label"] for ch in c["children"]] == ["x", "y", "tags"]
    @test c["children"][3]["kind"] == "grid"
    @test VE.resolve_path(p, [Dict("f" => 3)]) == ["a"]

    d = Dict("k" => (u = 1, w = [1, 2]))
    c = VE.children(d)
    @test c["children"][1]["label"] == "\"k\""
    @test c["children"][1]["expandable"]
    inner = VE.resolve_path(d, [Dict("k" => 1), Dict("i" => 2)])
    @test inner == [1, 2]

    partial = Partial(1)
    c = VE.children(partial)
    @test c["children"][2]["preview"] == "#undef"

    desc = VE.describe(p)
    @test desc["kind"] == "tree" && occursin("Point", desc["text"])
    desc = VE.describe("full string\nwith lines")
    @test desc["text"] == "full string\nwith lines"
    @test desc["truncated"] == false
end

@testset "tracker" begin
    m = Module(:TrackerTest)
    events = []
    t = VE.Tracker(m; onchange = (a, c, r, cmd) -> push!(events, (a, c, r, cmd)))
    r = VE.scan!(t)
    @test isempty(r.added)

    Core.eval(m, :(x = 1; v = [1, 2, 3]; f(y) = y))
    r = VE.scan!(t)
    @test sort([a["name"] for a in r.added]) == ["v", "x"]   # the function is hidden
    @test length(events) == 1

    # Rebinding is caught by a cheap scan.
    Core.eval(m, :(x = 2.5))
    r = VE.scan!(t)
    @test [c["name"] for c in r.changed] == ["x"]
    @test r.changed[1]["type"] == "Float64"

    # Growing a vector changes its size, so a cheap scan sees it.
    Core.eval(m, :(push!(v, 4)))
    r = VE.scan!(t)
    @test [c["name"] for c in r.changed] == ["v"]

    # An in-place edit keeps identity and size; only a full scan sees it.
    Core.eval(m, :(v[1] = 99))
    @test isempty(VE.scan!(t).changed)
    r = VE.scan!(t; full = true)
    @test [c["name"] for c in r.changed] == ["v"]
    @test r.changed[1]["preview"] == "[99, 2, 3, 4]"

    v1 = VE.version_of(t, "v")
    Core.eval(m, :(v[2] = 0))
    VE.scan!(t; full = true)
    @test VE.version_of(t, "v") > v1

    Core.eval(m, :(x = nothing))
    r = VE.scan!(t)
    @test r.changed[1]["preview"] == "nothing"

    # Nothing changed: no event unless it follows a command.
    n = length(events)
    VE.scan!(t; full = true)
    @test length(events) == n
    VE.scan!(t; full = true, command = true)
    @test length(events) == n + 1 && events[end][4]

    @test [i["name"] for i in VE.snapshot(t)] == ["v", "x"]
    @test something(VE.lookup(t, "v")) == [99, 0, 3, 4]
    @test VE.lookup(t, "nope") === nothing
    @test VE.lookup(t, "f") === nothing   # hidden
end

@testset "REPL hook" begin
    m = Module(:HookTest)
    t = VE.Tracker(m)
    hook = VE._make_hook(t)
    ex = hook(:(y = 41 + 1))
    @test Meta.isexpr(ex, :toplevel)
    # The command still runs and returns its value.
    @test Core.eval(m, ex) == 42
    @test Core.eval(m, :y) == 42
    # Statements that must be at top level keep working.
    @test Core.eval(m, hook(:(struct HookStruct; a::Int; end))) === nothing
    @test isdefined(m, :HookStruct)
    @test Core.eval(m, hook(:(using Test))) === nothing
    @test VE.repl_idle(nothing)
end

@testset "server" begin
    m = Module(:ServerTest)
    Core.eval(m, quote
        M = reshape(collect(1.0:12.0), 3, 4)
        s = "hello"
        tbl = (a = [1, 2], b = ["x", "y"])
        p = (inner = Dict(:k => [1, 2, 3]),)
    end)
    t = VE.Tracker(m)
    srv = VE.start_server(t)
    t.onchange = (a, c, r, cmd) -> VE.on_tracker_change(srv, a, c, r, cmd)
    base = "http://127.0.0.1:$(srv.port)"
    try
        @test HTTP.get(VE.server_url(srv)).status == 200
        @test HTTP.get("$base/?token=wrong"; status_exception = false).status == 403
        @test HTTP.get("$base/"; status_exception = false).status == 403
        @test HTTP.get(VE.server_url(srv); headers = ["Host" => "evil.example:$(srv.port)"], status_exception = false).status == 403
        @test HTTP.get("$base/vendor/ag-grid-community.min.js").status == 200
        @test HTTP.get("$base/missing"; status_exception = false).status == 404

        wsurl = "ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"
        origin = ["Origin" => base]
        @test_throws Exception HTTP.WebSockets.open(ws -> nothing, "ws://127.0.0.1:$(srv.port)/ws?token=wrong"; headers = origin)
        @test_throws Exception HTTP.WebSockets.open(ws -> nothing, wsurl; headers = ["Origin" => "http://evil.example"])

        HTTP.WebSockets.open(wsurl; headers = origin) do ws
            function next_of_type(type)
                while true
                    msg = JSON.parse(HTTP.WebSockets.receive(ws))
                    msg["type"] == type && return msg
                end
            end
            hello = next_of_type("hello")
            @test sort([v["name"] for v in hello["vars"]]) == ["M", "p", "s", "tbl"]
            @test hello["readonly"] == true

            ask(id, msg) = (HTTP.WebSockets.send(ws, JSON.json(merge(Dict("id" => id), msg))); r = next_of_type("reply"); @test r["id"] == id; r)

            r = ask(1, Dict("type" => "describe", "name" => "M"))
            @test r["ok"] && r["data"]["kind"] == "grid" && r["data"]["ncols"] == 4 && r["data"]["version"] > 0
            r = ask(2, Dict("type" => "slice", "name" => "M", "r0" => 1, "r1" => 3, "c0" => 2, "c1" => 4))
            @test r["data"]["rows"] == [[8.0, 11.0], [9.0, 12.0]]
            r = ask(3, Dict("type" => "describe", "name" => "s"))
            @test r["data"]["text"] == "hello"
            r = ask(4, Dict("type" => "slice", "name" => "tbl", "r0" => 0, "r1" => 10, "c0" => 0, "c1" => 2))
            @test r["data"]["rows"] == [[1, "x"], [2, "y"]]
            r = ask(5, Dict("type" => "children", "name" => "p", "path" => []))
            @test r["data"]["children"][1]["label"] == "inner"
            r = ask(6, Dict("type" => "describe", "name" => "p", "path" => [Dict("i" => 1), Dict("k" => 1)]))
            @test r["data"]["kind"] == "grid" && r["data"]["nrows"] == 3
            r = ask(7, Dict("type" => "describe", "name" => "gone"))
            @test !r["ok"] && r["gone"]
            r = ask(8, Dict("type" => "set_cell", "name" => "M"))
            @test !r["ok"] && occursin("not supported", r["error"])
            r = ask(9, Dict("type" => "bogus"))
            @test !r["ok"]

            # Changes are pushed to the window.
            Core.eval(m, :(newvar = 1))
            VE.scan!(t)
            u = next_of_type("update")
            @test [a["name"] for a in u["added"]] == ["newvar"]
            Core.eval(m, :(s = "changed"))
            VE.scan!(t; command = true)
            u = next_of_type("update")
            @test [c["name"] for c in u["changed"]] == ["s"] && u["command"]
        end
    finally
        VE.stop_server(srv)
    end
end

end
