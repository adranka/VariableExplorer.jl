# The tests. `runtests.jl` includes this, after it loads the packages and defines the types used here.

@testset "viewkind" begin
    @test VE.viewkind("hello") === :text
    @test VE.viewkind(SubString("hello", 1, 3)) === :text
    @test VE.viewkind(1.5) === :text
    @test VE.viewkind([1, 2, 3]) === :grid
    @test VE.viewkind(rand(3, 4)) === :grid
    @test VE.viewkind(view(rand(4, 4), 1:2, :)) === :grid
    @test VE.viewkind(rand(2, 2, 2)) === :grid
    @test VE.viewkind(fill((a = 1,), 2, 2)) === :grid      # only a vector of rows is a table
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
    # The values of an enum are part of its definition, but not what is set to one of them.
    m = Module(:EnumNames)
    Core.eval(m, :(@enum Color red green; current = red; const DEFAULT = green; colors = [red]))
    @test Set(first.(VE.current_variables(m, VE.showvariable))) == Set([:current, :DEFAULT, :colors])
end

@testset "functions that hold data" begin
    F = Functions
    shown(f) = VE.showvariable(:f, f)
    for f in (sin, x -> x, sin ∘ cos, Base.splat(+), :, F.onlyitself(), F.mutual(), (T -> x -> T(x))(Int))
        @test !shown(f) && VE.viewkind(f) === :text
    end
    for f in (F.adder(3), F.counting(), F.keywords(1), F.recursive(5), F.unassigned(), Base.Fix2(+, 2), Returns(3), sin ∘ F.named(1), F.Model([1.0]), F.Scale(2))
        @test shown(f) && VE.viewkind(f) === :tree && VE.describe(f)["kind"] == "tree"
    end
    @test VE.preview(F.adder(3)) == "anonymous function with k = 3, v = [1, 2]" && VE.typestring(F.adder(3)) == "Function"
    @test VE.preview(F.named(rand(100, 3))) == "g with k = 100×3 Matrix{Float64}"
    @test VE.preview(F.named(F.named(1))) == "g with k = g"
    @test VE.preview(F.keywords(1)) == "anonymous function with k = 1"
    @test VE.preview(F.recursive(5)) == "r with k = 5"
    @test VE.preview(F.unassigned()) == "anonymous function with z = #undef"
    @test endswith(VE.preview(Base.Fix2(+, 2)), "(+, 2)") && endswith(VE.typestring(F.Scale(1)), "Scale")

    # Captured variables can be opened. One that is assigned again is shown without its box.
    f = F.counting()
    f(); f()
    child = only(VE.children(f)["children"])
    @test child["label"] == "n" && child["type"] == "Int64" && child["preview"] == "2"
    @test VE.resolve_path(f, [child["step"]]) === 2
    v = [1, 2]
    @test VE.resolve_path(F.adder(3, v), [Dict("f" => 2)]) === v
    kw = VE.resolve_path(F.keywords(1), [Dict("f" => 1)])
    @test only(VE.children(kw)["children"])["label"] == "k"
    @test VE.editable_field(F.Scale(1), 1) && !VE.editable_field(F.adder(1), 1)

    @test VE.type_docs(F.Model([1.0]))["title"] == "Model" && occursin("A callable struct", VE.type_docs(F.Model([1.0]))["html"])
    @test VE.type_docs(sin)["title"] == "sin" && VE.type_docs(F.adder(1))["title"] == "anonymous function"

    # A closure can't be called in another session, so it isn't saved. A struct can.
    file = joinpath(mktempdir(), "functions.jld2")
    r = VE.write_jld2(file, [:f => F.adder(1), :m => F.Model([1.0]), :half => Base.Fix2(/, 2)])
    @test r.saved == ["m", "half"] && only(r.skipped)["name"] == "f" && occursin("captured", only(r.skipped)["reason"])
    vars = Dict(VE.read_jld2(file).vars)
    @test vars[:m].weights == [1.0] && vars[:half](3) == 1.5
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

@testset "previews of big values" begin
    text = "x"^50_000_000
    mixed(n) = Tuple(isodd(i) ? i : "s$i" for i in 1:n)
    named = NamedTuple{Tuple(Symbol("f$i") for i in 1:40)}(mixed(40))
    VE.preview("warm up"), VE.preview((1, "x")), VE.preview(mixed(40)), VE.preview(named)
    for x in Any[text, SubString(text, 2), (1, text), (a = text,), Point(1, 2, [text]), Tuple(1:20_000)]
        p = VE.preview(x)
        @test length(p) == VE.MAX_PREVIEW_CHARS && endswith(p, '…')
        @test @allocated(VE.preview(x)) < 1_000_000      # the text alone is 50 MB
    end
    # A long tuple is printed by our own code. It must match `show`.
    for x in Any[mixed(40), named, NamedTuple{Tuple(Symbol("my col $i") for i in 1:40)}(1:40),
                 (1.5, :a, 'c', nothing, (1,), [1, 2], 1.0f0, ntuple(identity, 40)...),
                 (mixed(40),), (a = mixed(40),), (1, (b = mixed(40),))]
        @test VE._show_start(x, 100_000) == sprint(show, x; context = (:compact => true, :limit => true, :displaysize => (10, 200)))
    end
    # Compiling `show` for this type would take minutes.
    long = mixed(3000)
    @test startswith(VE.preview(long), "(1, \"s2\", 3, ")
    d = VE.describe(long)
    @test d["total"] == 3000 && length(d["children"]) == VE.MAX_TREE_CHILDREN
    @test startswith(d["text"], "(1, \"s2\"") && endswith(d["text"], '…')

    # Cutting never splits a character.
    @test all(n -> isvalid(VE._show_start("é"^100, n)), 1:20)
    @test VE._truncate("é"^5, 5) == "é"^5 && VE._truncate("é"^6, 5) == "é"^4 * "…"
end

@testset "very long integers" begin
    huge, short = "<BigInt, about 9.5 million digits>", big(10)^9_999
    x = big(10)^9_500_000
    @test VE.preview(x) == VE.preview(-x) == VE.cellvalue(x) == first(VE.text_content(x)) == huge
    @test VE.preview((1, x)) == "(1, $huge)" && VE.preview([x]) == "BigInt[$huge]"
    @test VE.cellvalue(x // 3) == "$huge//3" && VE.cellvalue_string(x) == huge
    @test occursin(huge, VE.describe((a = 1, b = Ref(x)))["text"])
    VE.listinfo(x), VE.describe(x)
    @test @allocated(VE.listinfo(x)) < 1_000_000 && @allocated(VE.describe(x)) < 1_000_000    # the text alone is 9.5 MB
    @test VE.slowlevel(x) == 0
    # Shorter ones are shown as before, and in full in their own tab.
    @test VE.preview(short) == VE._truncate(string(short), VE.MAX_PREVIEW_CHARS)
    @test VE.cellvalue(short) == string(short) && VE.cellvalue(big(2)^70) == string(big(2)^70)
    long = big(10)^50_000
    @test VE.preview(long) == "<BigInt, about 50 thousand digits>" && first(VE.text_content(long)) == string(long)
    @test [VE._roughcount(n) for n in (12_345, 999_999, 2.04e9)] == ["12 thousand", "1 million", "2 billion"]
    # What isn't shown can't be edited, but it can be copied.
    m = Module(:LongTest)
    Core.eval(m, :(x = $x; q = $(x // 3); long = $long))
    @test !VE.editable(m, "x", [], m.x) && !VE.editable(m, "q", [], m.q) && VE.editable(m, "long", [], long)
    @test length(sprint(VE.write_text, big(10)^200_000)) == 200_002
end

@testset "very precise floats" begin
    third(digits) = setprecision(() -> big(1.0) / 3, BigFloat, ceil(Int, digits / log10(2)))
    x, long = third(9_500_000), third(50_000)
    text = "<BigFloat 0.333333, about 9.5 million digits>"
    @test VE.preview(x) == "0.333333" && VE.preview((1, x)) == "(1, 0.333333)"       # as for any other
    @test VE.cellvalue(x) == first(VE.text_content(x)) == text
    @test VE._show_all(Ref(x)) == "Base.RefValue{BigFloat}($text)"
    VE.listinfo(x), VE.describe(x)
    # The number itself is 4 MB. As text it is 9.5 MB.
    @test @elapsed(VE.listinfo(x)) < 0.2 && @elapsed(VE.describe(x)) < 0.2 && @elapsed(VE.cellvalue(x)) < 0.2
    @test VE.cellvalue(long) == "<BigFloat 0.333333, about 50 thousand digits>" && first(VE.text_content(long)) == string(long)
    @test VE.cellvalue(third(100)) == string(third(100))
    @test [VE.cellvalue(BigFloat(v; precision = precision(x))) for v in (Inf, 0.0, 1.5)] == ["Inf", 0.0, 1.5]
    m = Module(:PreciseTest)
    Core.eval(m, :(x = $x; c = $(complex(x, x)); long = $long))
    @test !VE.editable(m, "x", [], m.x) && !VE.editable(m, "c", [], m.c) && VE.editable(m, "long", [], long)
end

@testset "cell values" begin
    @test VE.cellvalue(1) === 1
    @test VE.cellvalue(Int32(3)) === 3
    @test VE.cellvalue(2.5) === 2.5
    @test VE.cellvalue(NaN) == "NaN"
    @test VE.cellvalue(-Inf) == "-Inf"
    @test VE.cellvalue(typemax(Int64)) == string(typemax(Int64))
    @test VE.cellvalue(true) === true
    @test VE.cellvalue(-2^53) === -2^53
    @test VE.cellvalue(typemin(Int64)) == string(typemin(Int64))
    @test VE.cellvalue(typemin(Int128)) == string(typemin(Int128))
    @test VE.cellvalue(big"1.5") === 1.5
    @test VE.cellvalue(big"1e400") == string(big"1e400")
    @test parse(BigFloat, VE.cellvalue(big(pi))) == big(pi)
    @test VE.cellvalue(big(Inf)) == "Inf"
    @test VE._json(Dict("a" => "caf\xe9\"x")) == "{\"a\":\"caf\ufffd\\\"x\"}"
    @test VE._json(["é"]) == "[\"é\"]"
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

@testset "sorting and filtering tables" begin
    t = (n = [3, 1, missing, 2, 1], s = ["c", "A", "b", "", "a"], v = Any[1, "x", 2.5, :y, nothing])
    rows(sortspec, filterspec = []) = VE.table_rows(t, sortspec, filterspec)
    asc(j) = Dict("col" => j, "desc" => false)
    desc(j) = Dict("col" => j, "desc" => true)
    @test rows([]) === nothing
    @test rows([asc(0)]) == [2, 5, 4, 1, 3]          # stable, missing last
    @test rows([desc(0)]) == [1, 4, 2, 5, 3]         # missing still last
    @test rows([asc(0), desc(1)]) == [5, 2, 4, 1, 3] # ties on n broken by s, descending
    @test rows([asc(1)]) == [4, 2, 5, 3, 1]          # "", "A", "a", "b", "c"
    @test rows([asc(2)])[end] == 5                   # mixed types fall back to text
    maybe = (n = Union{Nothing,Int}[10, 9, nothing, 100], a = Any[10, 9, nothing, 100])
    for j in 0:1
        @test VE.table_rows(maybe, [asc(j)], []) == [2, 1, 4, 3]
        @test VE.table_rows(maybe, [desc(j)], []) == [4, 1, 2, 3]
    end
    # Complex numbers by their real part, then their imaginary part, also among real ones and blanks.
    z = [10 + 1im, 9 + 2im, -1 + 0im, 9 - 3im]
    for col in (z, ComplexF64.(z), big.(z), Any[10 + 1im, 9 + 2im, -1, 9.0 - 3im])
        @test VE.table_rows((; z = col), [asc(0)], []) == [3, 4, 2, 1]
        @test VE.table_rows((; z = col), [desc(0)], []) == [1, 2, 4, 3]
        for blank in (missing, nothing)
            @test VE.table_rows((; z = [blank; col]), [asc(0)], []) == [4, 5, 3, 2, 1]
            @test VE.table_rows((; z = [blank; col]), [desc(0)], []) == [2, 3, 5, 4, 1]
        end
    end
    @test VE.table_rows((z = [complex(0.0, 1.0), complex(-0.0, 2.0)],), [asc(0)], []) == [1, 2]
    @test VE.table_rows((z = Any[2im, "a", 1],), [asc(0)], []) == [1, 3, 2]   # as text
    @test VE.isnumericcolumn(Union{Nothing,Int}) && VE.isfloatcolumn(Union{Nothing,Missing,Float64})
    @test !VE.isnumericcolumn(Missing) && !VE.isnumericcolumn(Any) && !VE.isnumericcolumn(Union{})

    f(j, m) = Dict("col" => j, "model" => m)
    num(type, a, b = nothing) = Dict("filterType" => "number", "type" => type, "filter" => a, "filterTo" => b)
    txt(type, a = nothing) = Dict("filterType" => "text", "type" => type, "filter" => a)
    @test rows([], [f(0, num("greaterThan", 1))]) == [1, 4]
    @test rows([], [f(0, num("inRange", 3, 2))]) == [1, 4]  # inclusive, either order
    @test rows([], [f(0, num("notEqual", 1))]) == [1, 4]    # missing matches no comparison
    @test rows([], [f(0, num("blank", nothing))]) == [3]
    @test rows([], [f(0, num("equals", nothing))]) == 1:5   # nothing typed yet
    @test rows([], [f(1, txt("contains", "A"))]) == [2, 5]  # case is ignored
    @test rows([], [f(1, txt("blank"))]) == [4]
    @test rows([], [f(1, txt("notBlank"))]) == [1, 2, 3, 5]
    @test rows([], [f(2, txt("startsWith", ":"))]) == [4]   # matches the shown text
    syms = (s = [:a, :Ab, Symbol("b c"), :a, missing],)      # with or without the colon
    for (type, text, expected) in [("equals", "a", [1, 4]), ("equals", ":a", [1, 4]), ("notEqual", "a", [2, 3, 5]), ("notEqual", ":a", [2, 3, 5]),
            ("startsWith", "a", [1, 2, 4]), ("startsWith", ":a", [1, 2, 4]), ("endsWith", "c", [3]), ("contains", "b", [2, 3]),
            ("contains", "symbol(", [3]), ("notContains", "a", [3, 5])]
        @test VE.table_rows(syms, [], [f(0, txt(type, text))]) == expected
    end
    date(type, a = nothing, b = nothing) = Dict("filterType" => "date", "type" => type, "dateFrom" => a, "dateTo" => b)
    days = (d = [Date(2024, 1, 1), Date(2024, 1, 2), Date(2024, 1, 3), missing],
        t = [DateTime(2024, 1, 1, 23), DateTime(2024, 1, 2), DateTime(2024, 1, 2, 23, 59), nothing])
    second, third = "2024-01-02 00:00:00", "2024-01-03 00:00:00"
    for (model, d, t) in [(date("equals", second), [2], [2, 3]), (date("notEqual", second), [1, 3], [1]),
            (date("lessThan", second), [1], [1]), (date("greaterThan", second), [3], []),
            (date("inRange", third, second), [2, 3], [2, 3]), (date("inRange", second), 1:4, 1:4),
            (date("blank"), [4], [4]), (date("equals"), 1:4, 1:4)]
        @test VE.table_rows(days, [], [f(0, model)]) == d && VE.table_rows(days, [], [f(1, model)]) == t
    end
    @test_throws ArgumentError VE.table_rows(days, [], [f(0, date("contains", second))])
    @test all(v -> VE._celltext(v) == VE.cellvalue(v), (Date(2024), DateTime(2024, 1, 2, 3, 4, 5, 6), Dates.Time(1, 2, 3),
        :a, :+, Symbol("b c"), Symbol("a\nb"), Symbol(""), Symbol("x"^10^5)))
    either = Dict("filterType" => "text", "operator" => "OR", "conditions" => [txt("equals", "c"), txt("equals", "b")])
    @test rows([], [f(1, either)]) == [1, 3]
    @test rows([desc(1)], [f(1, either)]) == [1, 3]
    @test rows([asc(1)], [f(0, num("lessThan", 3))]) == [4, 2, 5]
    @test_throws ArgumentError rows([asc(7)])

    cols = VE.Tables.columns(t)
    @test VE.table_slice(cols, 0, 2, 0, 2; rows = [4, 2]) == [[2, ""], [1, "A"]]
    @test VE.table_slice(cols, 1, 9, 1, 2; rows = [4, 2]) == [["A"]]
end

@testset "copy and export" begin
    tsv(x) = (io = IOBuffer(); VE.write_delimited(io, x, '\t'); String(take!(io)))
    csv(x; kw...) = (io = IOBuffer(); VE.write_delimited(io, x, ','; kw...); String(take!(io)))
    @test tsv([1, 2]) == "1\n2\n"
    @test tsv([1.5 2; 3 4]) == "1.5\t2.0\n3.0\t4.0\n"
    @test csv([0.1 + 0.2, 1e300]) == "0.30000000000000004\n1.0e300\n"   # full precision
    @test csv(["a,b", "say \"hi\"", "two\nlines", missing, nothing]) == "\"a,b\"\n\"say \"\"hi\"\"\"\n\"two\nlines\"\n\n\n"
    @test tsv(["a,b", "say \"hi\"", "\"lead", "tab\there"]) == "a,b\nsay \"hi\"\n\"\"\"lead\"\n\"tab\there\"\n"
    t = (a = [1, 2, 3], b = ["x", "y", "z"])
    @test csv(t) == "a,b\n1,x\n2,y\n3,z\n"
    @test csv(t; rows = [3, 1]) == "a,b\n3,z\n1,x\n"
    @test csv([(a = 1, b = :s)]) == "a,b\n1,s\n"
    @test csv(Vector{Any}(undef, 1)) == "#undef\n"

    txt(x) = (io = IOBuffer(); VE.write_text(io, x); String(take!(io)))
    @test txt("raw\ntext") == "raw\ntext"
    big = rand(3, 3, 300)
    @test !occursin("⋮", txt(big))                    # printed in full
    @test VE.istabular([1, 2]) && VE.istabular(t) && !VE.istabular(big) && !VE.istabular("s")

    @test VE.export_filename("df", t) == "df.csv"
    @test VE.export_filename("d[\"k\"]", "s") == "d_k.txt"
    @test VE.export_filename("p.inner", [1]) == "p.inner.csv"
    @test VE.export_filename("α", 1) == "α.txt"
    @test VE.export_filename("[]", 1) == "variable.txt"
    @test VE._content_disposition("α.csv") == "attachment; filename=\"_.csv\"; filename*=UTF-8''%CE%B1.csv"
end

@testset "copying a block of cells" begin
    block(x, r0, r1, cols = nothing; kw...) = sprint(io -> VE.write_range(io, x, Dict("r0" => r0, "r1" => r1, "cols" => cols); kw...))
    M = [1 2 3; 4 5 6; 7 8 9]
    @test block(M, 0, 2, [0]) == "1\n4\n"
    @test block(M, 1, 3, [1, 2]) == "5\t6\n8\t9\n"
    @test block(M, 2, 9) == "7\t8\t9\n"                                    # rows past the end
    @test block([1.5, missing, 3.0], 0, 3) == "1.5\n\n3.0\n"
    @test block(JLArray(M), 1, 3, [0, 2]) == "4\t6\n7\t9\n"
    @test block(view(M, 2:3, :), 0, 1) == "4\t5\t6\n"
    @test block(Vector{Any}(undef, 1), 0, 1) == "#undef\n"
    t = (a = [1, 2, 3], b = ["x", "y\tz", "w"], c = JLArray([7, 8, 9]))
    @test block(t, 0, 2, [1, 0]; cols = t) == "x\t1\n\"y\tz\"\t2\n"        # in the order shown
    @test block(t, 0, 2, [0, 2]; cols = t, rows = [3, 1]) == "3\t9\n1\t7\n"
    @test_throws "no longer exist" block(M, 0, 1, [3])
    @test VE.range_cells(M, Dict("r0" => 0, "r1" => 2)) == 6
end

@testset "copy as Julia code" begin
    jl(x; kw...) = (io = IOBuffer(); VE.write_julia(io, x; kw...); String(take!(io)))
    roundtrip(x) = eval(Meta.parse(jl(x)))
    for x in Any[[1, 2, 3], [1.5 2; 3 4], "a\nb\$x", Dict(:k => [1, 2]), 1:10, Float32[1, 2],
                 [1, missing], (1, "two"), zeros(0, 3), [0.1 + 0.2], rand(2, 2, 2)]
        @test isequal(roundtrip(x), x)
    end
    @test jl(collect(1:100_000)) |> length > 500_000   # not shortened with ⋮
    t = (a = [1, 2, 3], var"my col" = ["x", "y", "z"])
    @test isequal(roundtrip(t), t)
    @test jl(t; rows = [3, 1]) == "(a = [3, 1], var\"my col\" = [\"z\", \"x\"])"
    rowtable = [(a = 1, b = 2.5), (a = 2, b = 3.5)]
    @test isequal(roundtrip(rowtable), rowtable)
    @test jl(rowtable; rows = [2]) == "[(a = 2, b = 3.5)]"
    ct = ColTable((a = [1, 2], b = ["x", "y"]))
    @test jl(ct) == "ColTable((a = [1, 2], b = [\"x\", \"y\"]))"
    @test roundtrip(ct).cols == ct.cols
    @test jl(ct; rows = [2]) == "ColTable((a = [2], b = [\"y\"]))"
    d = Dict(:k => [1, 2])                                # a table, but prints as code
    @test jl(d) == "Dict(:k => [1, 2])"
    @test jl(d; rows = [2]) == "(k = [2],)"
    @test VE.parses_as_julia("[1, 2]")
    @test !VE.parses_as_julia("ColTable with 2 columns")
    @test !VE.parses_as_julia("[1, 2")
end

@testset "editing" begin
    pv = VE.parse_value
    @test pv(Float64, "2") === 2.0
    @test pv(Int, "2.0") === 2
    @test pv(Union{Missing,Float64}, " missing ") === missing
    @test pv(Float64, "-Inf") === -Inf
    @test pv(String, " as typed \"quotes\" ") == " as typed \"quotes\" "
    @test pv(Symbol, ":b") === :b && pv(Symbol, "b") === :b
    @test pv(Char, "x") === 'x' && pv(Char, "'y'") === 'y'
    @test pv(Any, "3") === 3 && pv(Any, "hello there") == "hello there" && pv(Any, ":q") === :q
    @test pv(Bool, "true") === true
    @test pv(ComplexF64, "1+2im") == 1 + 2im
    @test pv(Rational{Int}, "1//2") == 1 // 2
    @test_throws VE.EditError pv(Int, "2.5")
    @test_throws VE.EditError pv(Int, "abc")
    @test_throws VE.EditError pv(Float64, "missing")      # the vector can't hold missing
    # Nothing is evaluated.
    @test_throws VE.EditError pv(Float64, "sqrt(2)")
    @test_throws VE.EditError pv(Int, "run(`touch /tmp/x`)")
    @test pv(Any, "run(`touch /tmp/x`)") == "run(`touch /tmp/x`)"   # stored as text

    v = [1.0, 2.0, 3.0]
    alias = v
    @test VE.set_cell!(v, 2, 0, "20") === 20.0
    @test alias == [1.0, 20.0, 3.0]                       # in place
    A = zeros(Int, 2, 3)
    VE.set_cell!(A, 2, 2, "7")
    @test A[2, 3] == 7
    @test_throws VE.EditError VE.set_cell!(A, 3, 0, "1")
    @test_throws VE.EditError VE.set_cell!(1:3, 1, 0, "5")
    t = (a = [1, 2], b = ["x", "y"])
    VE.set_cell!(t, 1, 1, "new")
    @test t.b == ["new", "y"]
    ct = ColTable((a = [1, 2],))
    VE.set_cell!(ct, 2, 0, "9")
    @test ct.cols.a == [1, 9]
    @test_throws VE.EditError VE.set_cell!([(a = 1,)], 1, 0, "2")   # rows are immutable

    # An array in a cell is edited in its own tab.
    for x in ([[1, 2], [3]], Any[[1, 2], "s"], [[1 2; 3 4]], (a = [[1, 2], missing],)), text in ("[1, 5]", "Int64[1]", "[1 2; 3 5]", "hello")
        before = deepcopy(x)
        @test_throws "Open cell in new tab" VE.set_cell!(x, 1, 0, text)
        @test isequal(x, before)
    end
    @test_throws "holds a Vector{Int64}" VE.set_cell!([[1]], 1, 0, "2.5")
    @test_throws "can't be typed in a cell" VE.set_cell!([missing, [1]], 1, 0, "[2]")
    @test VE.set_cell!([missing, [1]], 2, 0, "missing") === missing
    @test VE.set_cell!(Any[[1]], 1, 0, "5") === 5

    m = Module(:EditTest)
    Core.eval(m, :(x = 1.0; n = 1; s = "text"; sym = :a; c = 'c'; z = nothing; const K = 3))
    @test VE.set_variable!(m, "x", m.x, "2") === 2.0      # keeps its type
    @test VE.set_variable!(m, "n", m.n, "2.5") === 2.5    # or takes the typed one
    @test VE.set_variable!(m, "s", m.s, "two\nlines") == "two\nlines"
    @test VE.set_variable!(m, "sym", m.sym, ":b") === :b
    @test VE.set_variable!(m, "z", m.z, "4") === 4
    @test m.x === 2.0 && m.n === 2.5 && m.s == "two\nlines" && m.sym === :b && m.z === 4
    @test_throws VE.EditError VE.set_variable!(m, "K", m.K, "4")
    @test_throws VE.EditError VE.set_variable!(m, "x", m.x, "abc")

    @test VE.editable(m, "x", [], 1.0)
    @test !VE.editable(m, "K", [], 3)
    @test !VE.editable(m, "x", [Dict("f" => 1)], 1.0)    # inside a struct
    @test VE.editable(m, "v", [], [1, 2]) && !VE.editable(m, "r", [], 1:3)
    # Arrays whose elements can't be set, and wrappers and views of them.
    A = [1 2; 3 4]
    for x in (Base.LogRange(1.0, 100.0, 3), codeunits("ab"), CartesianIndices((2, 2)), LinearIndices((2, 2)), methods(sin),
        (1:3)', view(1:3, 1:2), reshape(1:4, 2, 2), OffsetArray(1:3, 0:2), view(codeunits("ab"), 1:1), KeyedArray(1:2; a = [:x, :y]))
        @test !VE.editable(m, "x", [], x)
    end
    for x in (A, A', view(A, 1:1, :), PermutedDimsArray(A, (2, 1)), reshape(A, 4), reinterpret(UInt64, A), LinearAlgebra.Symmetric(A),
        fill(1), trues(2), Memory{Int}(undef, 2), OffsetArray([1], 0:0), sparse(A), KeyedArray(A; a = 1:2, b = 1:2),
        CategoricalArrays.categorical(["a"]), NamedArrays.NamedArray(A), ComponentArrays.ComponentArray(a = 1), JLArray(A))
        @test VE.editable(m, "x", [], x)
    end
    @test VE.editable(m, "t", [], t) && !VE.editable(m, "rows", [], [(a = 1,)])
    @test !VE.editable(m, "d", [], Dict(1 => 2))
    # The text of an editor is sent in full, so not if it is too long to show.
    long = "é"^VE.MAX_TEXT_CHARS
    @test VE.editable(m, "s", [], long) && !VE.editable(m, "s", [], long * "é")
    @test VE.text_content(long) == (long, false) && VE.text_content(long * "é") == (long, true)
    @test VE.edit_text(:a) == ":a" && VE.edit_text("raw") == "raw" && VE.edit_text('c') == "'c'"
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
    inner = VE.resolve_path(d, [c["children"][1]["step"], Dict("i" => 2)])
    @test inner == [1, 2]

    # Cells of arrays and tables, by position.
    nested = Any[1, 2, [3, 4, 5]]
    @test VE.resolve_path(nested, [Dict("a" => [3])]) == [3, 4, 5]
    @test VE.resolve_path(nested, [Dict("a" => [3]), Dict("a" => [2])]) == 4
    M = reshape(collect(1:6), 2, 3)
    @test VE.resolve_path(M, [Dict("a" => [2, 3])]) == 6
    @test_throws ArgumentError VE.resolve_path(M, [Dict("a" => [2])])
    @test_throws BoundsError VE.resolve_path(nested, [Dict("a" => [9])])
    t = (a = [10, 20], b = [[1], [2, 3]])
    @test VE.resolve_path(t, [Dict("t" => [2, 2])]) == [2, 3]
    @test VE.resolve_path(ColTable(t), [Dict("t" => [1, 1])]) == 10
    @test VE.resolve_path([(a = 1, b = "x"), (a = 2, b = "y")], [Dict("t" => [2, 2])]) == "y"

    # Rows and columns.
    row, col = VE.resolve_path(M, [Dict("row" => 2)]), VE.resolve_path(M, [Dict("col" => 3)])
    @test row == [2, 4, 6] && col == [5, 6] && VE.viewkind(row) === :grid
    VE.set_cell!(row, 3, 0, "60")
    @test M[2, 3] == 60 && col == [5, 60]                  # not copies
    @test VE.resolve_path(M, [Dict("row" => 2), Dict("a" => [1])]) == 2
    @test_throws BoundsError VE.resolve_path(M, [Dict("row" => 3)])
    @test_throws VE.EntryGone VE.resolve_path([1, 2], [Dict("row" => 1)])
    cube = reshape(1:24, 2, 3, 4)
    slice = Dict("s" => [1, 1, 2], "r" => 3, "c" => 2)
    @test VE.resolve_path(cube, [slice, Dict("row" => 4)]) == cube[1, :, 4] && VE.resolve_path(cube, [slice, Dict("col" => 3)]) == cube[1, 3, :]
    shifted = OffsetArray([1 2; 3 4], -1:0, 5:6)
    @test collect(VE.resolve_path(shifted, [Dict("row" => 2)])) == [3, 4] && collect(VE.resolve_path(shifted, [Dict("col" => 1)])) == [1, 3]
    for table in (t, ColTable(t))
        @test VE.resolve_path(table, [Dict("row" => 2)]) === (a = 20, b = t.b[2])
        @test VE.resolve_path(table, [Dict("col" => "a")]) === t.a
        @test_throws VE.EntryGone VE.resolve_path(table, [Dict("col" => "gone")])
        @test_throws BoundsError VE.resolve_path(table, [Dict("row" => 3)])
    end
    rows = [(a = 1, b = "x"), (a = 2, b = "y")]
    @test VE.resolve_path(rows, [Dict("row" => 2)]) == rows[2] && VE.resolve_path(rows, [Dict("col" => "b")]) == ["x", "y"]
    undefined = (s = Vector{String}(undef, 1),)
    @test VE.resolve_path(undefined, [Dict("row" => 1)]).s === Symbol("#undef")
    # The columns of a vector of rows are copies, so an edit of one would be lost.
    m = Module(:LineTest)
    Core.eval(m, :(rows = $rows; t = $t; M = $M))
    srv = VE.ExplorerServer(nothing, 0, "", VE.Tracker(m; isidle = () -> true), VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    VE.scan!(srv.tracker; full = true)
    ask(type, name, path; more...) = VE.handle_message(srv, JSON.json(Dict("type" => type, "name" => name, "path" => path, (string(k) => v for (k, v) in more)...)))
    iseditable(name, step) = ask("describe", name, [step])["data"]["editable"]
    @test !iseditable("rows", Dict("col" => "a")) && iseditable("t", Dict("col" => "a")) && iseditable("M", Dict("row" => 1))
    @test !iseditable("t", Dict("row" => 1))
    r = ask("set_cell", "t", [Dict("col" => "a")]; row = 1, col = 0, value = "11", old = 10, version = VE.version_of(srv.tracker, "t"))
    @test r["ok"] && t.a == [11, 20]
    @test !ask("set_cell", "rows", [Dict("col" => "a")]; row = 1, col = 0, value = "5", old = 1, version = VE.version_of(srv.tracker, "rows"))["ok"]

    @test VE.describe(t)["namedtuple"] && !VE.describe(ColTable(t))["namedtuple"]
    @test VE.describe(M)["ndims"] == 2 && VE.describe(nested)["ndims"] == 1

    partial = Partial(1)
    c = VE.children(partial)
    @test c["children"][2]["preview"] == "#undef"

    desc = VE.describe(p)
    @test desc["kind"] == "tree" && occursin("Point", desc["text"])
    desc = VE.describe("full string\nwith lines")
    @test desc["text"] == "full string\nwith lines"
    @test desc["truncated"] == false
end

# As one that a background task adds entries to while it is read.
struct GrowingDict <: AbstractDict{Int,Int} end
Base.length(::GrowingDict) = 1
Base.iterate(::GrowingDict, i = 1) = i > 300 ? nothing : (i => i, i + 1)
struct GrowingSet <: AbstractSet{Int} end
Base.length(::GrowingSet) = 1
Base.iterate(::GrowingSet, i = 1) = i > 300 ? nothing : (i, i + 1)

@testset "entries added while a page of them is read" begin
    # Pkg.test checks all bounds, so writing past the end of the page throws here instead of crashing.
    for x in (GrowingDict(), GrowingSet())
        @test length(VE.children(x)["children"]) == min(300, VE.MAX_TREE_CHILDREN)
    end
end

struct MissingLength <: AbstractDict{Int,Int} end
Base.length(::MissingLength) = missing
Base.iterate(::MissingLength, _ = 1) = nothing
struct NoInfo end
VE.listinfo(::NoInfo; partial = nothing) = error("no info")

@testset "a variable that can't be compared or described doesn't stop the list" begin
    m = Module(:MissingLengthTest)
    Core.eval(m, :(bad = $(MissingLength()); noinfo = $(NoInfo())))
    t = VE.Tracker(m)
    @test sort([a["name"] for a in VE.scan!(t).added]) == ["bad", "noinfo"]
    @test t.vars[:noinfo].info["type"] == "NoInfo"
    Core.eval(m, :(later = 1))
    r = VE.scan!(t)
    @test [a["name"] for a in r.added] == ["later"] && isempty(r.changed)
    Core.eval(m, :(bad = 2))
    @test [c["name"] for c in VE.scan!(t).changed] == ["bad"]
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

@testset "values whose methods throw" begin
    m = Module(:BadTest)
    Core.eval(m, :(a = 1; bad = $(BadMethods(1)); badsize = $(BadSize()); z = 2; nested = (ok = 1, bad = bad)))
    events = []
    t = VE.Tracker(m; onchange = (args...) -> push!(events, args))
    r = VE.scan!(t)
    @test sort([a["name"] for a in r.added]) == ["a", "bad", "badsize", "nested", "z"]
    @test length(events) == 1
    info = only(a for a in r.added if a["name"] == "bad")
    @test info["preview"] == repr(m.bad) && info["kind"] == "tree"      # the usual ones
    @test isempty(VE.scan!(t; full = true).changed)
    @test [c["label"] for c in VE.children(m.nested)["children"]] == ["ok", "bad"]

    # A window can still connect, and opening the bad value is an error only for its tab if even the
    # methods of Base throw.
    srv = VE.start_server(t)
    try
        HTTP.WebSockets.open("ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"; headers = ["Origin" => "http://127.0.0.1:$(srv.port)"]) do ws
            @test length(JSON.parse(HTTP.WebSockets.receive(ws))["vars"]) == 5
            for (name, ok) in ("badsize" => false, "bad" => true, "a" => true)
                HTTP.WebSockets.send(ws, JSON.json(Dict("id" => 1, "type" => "describe", "name" => name)))
                @test JSON.parse(HTTP.WebSockets.receive(ws))["ok"] == ok
            end
        end
    finally
        VE.stop_server(srv)
    end
end

@testset "scanning doesn't use up a row source" begin
    m = Module(:CursorTest)
    Core.eval(m, :(c = $(Cursor(5)); nested = (c = c, n = 1)))
    t = VE.Tracker(m)
    VE.scan!(t; full = true)
    VE.children(m.nested)
    @test m.c.left == 5
    @test VE.sizestring(m.c) == ""
    @test VE.sizestring(ColTable((a = [1, 2],))) == "2×1"
end

@testset "closing the last window releases the data" begin
    m = Module(:ReleaseTest)
    Core.eval(m, :(t = $(ColTable((a = [1, 2],))); c = $(Cursor(2))))
    srv = VE.start_server(VE.Tracker(m; isidle = () -> true))
    child = VE.ExplorerServer(nothing, 0, "", VE.Tracker(m; isidle = () -> true), srv.clients, srv.lock, Dict{String,Any}(), false)
    connect(f) = HTTP.WebSockets.open(f, "ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"; headers = ["Origin" => "http://127.0.0.1:$(srv.port)"])
    function ask(ws, type, name)
        HTTP.WebSockets.send(ws, JSON.json(Dict("id" => 1, "type" => type, "name" => name)))
        while true
            r = JSON.parse(HTTP.WebSockets.receive(ws))
            r["type"] == "reply" && return r["ok"]
        end
    end
    try
        connect() do ws
            connect() do other
                @test ask(other, "describe", "t") && ask(other, "read_rows", "c")
            end
            @test timedwait(() -> length(srv.clients) == 1, 10) === :ok
            @test ask(ws, "describe", "t")
            @test !isempty(srv.tablecache) && length(srv.readrows) == 1       # a window is still open
            srv.locals = child
            child.tablecache["x"] = [1]
        end
        @test timedwait(() -> !VE.hasclients(srv), 10) === :ok
        @test timedwait(() -> isempty(srv.tablecache) && isempty(srv.readrows) && isempty(child.tablecache), 10) === :ok
        # A request that ends after that keeps nothing either.
        srv.tablecache["x"] = [1]
        VE.release_unwatched!(srv)
        @test isempty(srv.tablecache)
    finally
        srv.locals = nothing
        VE.stop_server(srv)
    end
end

@testset "dictionary entries are found by key" begin
    d = Dict("k$i" => [i] for i in 1:3)
    steps = Dict(c["label"] => c["step"] for c in VE.children(d)["children"])
    for i in 4:200
        d["k$i"] = [i]
    end
    @test all(VE.resolve_path(d, [steps["\"k$i\""]]) === d["k$i"] for i in 1:3)
    delete!(d, "k1")
    @test_throws VE.EntryGone VE.resolve_path(d, [steps["\"k1\""]])
    # Equal keys of an IdDict are separate entries.
    id = IdDict([1] => "x", [1] => "y")
    cs = VE.children(id)["children"]
    @test sort([VE.resolve_path(id, [c["step"]]) for c in cs]) == ["x", "y"]

    m = Module(:DictTest)
    Core.eval(m, :(d = $d))
    srv = VE.start_server(VE.Tracker(m))
    try
        ask(step) = VE.handle_message(srv, JSON.json(Dict("id" => 1, "type" => "describe", "name" => "d", "path" => [step])))
        @test ask(steps["\"k2\""])["ok"]
        r = ask(steps["\"k1\""])
        @test !r["ok"] && r["gone"]
    finally
        VE.stop_server(srv)
    end
end

@testset "editing types with tryparse" begin
    uuid = Base.UUID(1)
    for (x, text, new) in ((Date(2024, 1, 2), "2024-02-29", Date(2024, 2, 29)),
                           (DateTime(2024, 1, 2, 3, 4, 5, 6), "2024-01-31T13:45:00", DateTime(2024, 1, 31, 13, 45)),
                           (Time(1, 2, 3), "13:45:00", Time(13, 45)),
                           (v"1.2.3-rc1", "2.0.0", v"2.0.0"),
                           (uuid, string(Base.UUID(2)), Base.UUID(2)))
        T = typeof(x)
        @test VE.viewkind(x) === :text
        @test VE.cellvalue(x) == string(x) == VE.edit_text(x)
        @test VE.parse_value(T, VE.edit_text(x)) == x             # unchanged text, same value
        @test VE.parse_value(Union{Missing,T}, "missing") === missing
        @test_throws VE.EditError VE.parse_value(T, "nonsense!")
        for col in (T[x], Union{Missing,T}[x], Any[x], Union{T,Int}[x])
            @test VE.set_cell!(col, 1, 0, text) == new && col[1] isa T
            @test_throws VE.EditError VE.set_cell!(col, 1, 0, "nonsense!")
        end
        m = Module(:TryparseTest)
        Core.eval(m, :(x = $x; const C = $x; nested = (a = $x,)))
        # In a loop, only the latest world sees the globals just made, as in the server.
        latest = Base.invokelatest
        @test latest(VE.editable, m, "x", [], x) && !latest(VE.editable, m, "C", [], x)
        @test latest(VE.set_variable!, m, "x", x, text) == new && latest(getglobal, m, :x) == new
        @test_throws VE.EditError latest(VE.set_variable!, m, "x", new, "nonsense!")
    end
    @test_throws "like 2024-01-31T13:45:00" VE.parse_value(DateTime, "31/01/2024")
    @test VE.set_cell!(Any[Date(2024)], 1, 0, "missing") === missing
    @test VE.set_cell!(Any[1], 1, 0, "2024-01-01") == "2024-01-01"    # not a date before
    t = (d = [Date(2024, 1, 2), Date(2023, 5, 6)],)
    @test VE.table_rows(t, [], [Dict("col" => 0, "model" => Dict("type" => "startsWith", "filter" => "2023"))]) == [2]
    @test VE.viewkind(Point(1, 2, String[])) === :tree             # no tryparse
end

@testset "slices of arrays with more dimensions" begin
    A = reshape(collect(1:120), 2, 3, 4, 5)
    step(pos, r, c) = Dict("s" => pos, "r" => r, "c" => c)
    at(x, pos, r, c) = VE.resolve_path(x, [step(pos, r, c)])
    @test at(A, [1, 1, 2, 3], 1, 2) == A[:, :, 2, 3]
    @test at(A, [2, 1, 1, 3], 2, 3) == A[2, :, :, 3]
    @test at(A, [2, 1, 1, 3], 3, 2) == permutedims(A[2, :, :, 3])
    @test VE.resolve_path(A, [Dict("a" => [2, 3, 4, 5])]) == 120
    @test_throws ArgumentError at(A, [1, 1, 1], 1, 2)
    @test_throws ArgumentError at(A, [1, 1, 1, 1], 2, 2)
    @test_throws BoundsError at(A, [1, 1, 9, 1], 1, 2)
    @test_throws ArgumentError VE.grid_slice(A, 0, 1, 0, 1)
    @test_throws VE.EditError VE.set_cell!(A, 1, 0, "1")
    @test VE.set_cell!(at(A, [1, 1, 2, 3], 3, 1), 4, 1, "-5") == -5   # row 4, column 2
    @test A[2, 1, 4, 3] == -5                            # the array itself changed
    info = VE.describe(A)
    @test info["kind"] == "grid" && info["dims"] == [2, 3, 4, 5] && info["firsts"] == [1, 1, 1, 1]
    @test size(at(zeros(2, 3, 0), [1, 1, 1], 1, 2)) == (0, 3)
    undef3 = Array{Any}(undef, 1, 1, 2)
    @test VE.grid_slice(at(undef3, [1, 1, 2], 1, 2), 0, 1, 0, 1) == [["#undef"]]
    @test VE.grid_slice(at(undef3, [1, 1, 2], 2, 1), 0, 1, 0, 1) == [["#undef"]]
    @test VE.viewkind(at(fill((a = 1,), 2, 2, 2), [1, 1, 1], 1, 2)) === :grid
    @test VE.istabular(at(A, [1, 1, 1, 1], 1, 2)) && !VE.istabular(A)
    @test !VE.listinfo(A)["tabular"] && VE.listinfo([1])["tabular"]
    @test VE.export_filename("A[:, :, 2, 3]", [1]) == "A_2_3.csv"
    io = IOBuffer()
    VE.write_julia(io, at(A, [1, 1, 1, 1], 2, 1))
    @test String(take!(io)) == "[1 2; 3 4; 5 6]"
end

@testset "arrays on a GPU or in other processes" begin
    A = reshape(collect(1.0:24.0), 4, 6)
    B = reshape(collect(1:120), 2, 3, 4, 5)
    text(f, x; kw...) = (io = IOBuffer(); f(io, x; kw...); String(take!(io)))
    csv(io, x; kw...) = VE.write_delimited(io, x, ','; kw...)
    for remote in (JLArray, DistributedArrays.distribute)
        x, v, y = remote(A), remote(A[:, 1]), remote(B)
        @test_throws Exception x[1, 1]                       # the tests would notice
        @test VE.isremote(x) && VE.isremote(view(x, 2:3, :)) && VE.isremote(x') && !VE.isremote(A)
        # Everything the window shows matches the ordinary array.
        for (r, h) in ((x, A), (v, A[:, 1]), (x', A'), (transpose(x), transpose(A)), (v', A[:, 1]'),
                       (view(x, 2:4, 3), view(A, 2:4, 3)), (view(x, 2:3, 1:4), view(A, 2:3, 1:4)),
                       (view(x, [1, 3], :), view(A, [1, 3], :)), (PermutedDimsArray(x, (2, 1)), PermutedDimsArray(A, (2, 1))))
            @test VE.hostcopy(r) == h
            @test VE.grid_slice(r, 1, 3, 0, 5) == VE.grid_slice(h, 1, 3, 0, 5)
            @test VE.grid_slice(r, 2, 99, 1, 99) == VE.grid_slice(h, 2, 99, 1, 99)
            @test text(csv, r) == text(csv, h)
            @test eval(Meta.parse(text(VE.write_julia, r))) == h
            @test VE.sizestring(r) == VE.sizestring(h) && VE.describe(r)["kind"] == "grid"
            @test VE.listinfo(r)["preview"] != "<error showing value>" && !occursin("error", VE.preview(r))
        end
        @test VE.preview(v) == "[1.0, 2.0, 3.0, 4.0]"
        @test VE.column_summary(v)["mean"] == 2.5 && VE.column_summary(view(x, :, 2))["max"] == 8
        for (pos, r, c) in (([1, 1, 2, 3], 1, 2), ([2, 1, 1, 3], 2, 3), ([2, 1, 1, 3], 3, 2), ([1, 2, 1, 1], 4, 1))
            @test VE.grid_slice(VE.array_slice(y, pos, r, c), 0, 9, 0, 9) == VE.grid_slice(VE.array_slice(B, pos, r, c), 0, 9, 0, 9)
        end
        @test occursin("120", text(VE.write_text, y))
        @test VE.resolve_path(y, [Dict("a" => [2, 3, 4, 5])]) == 120
        @test isempty(VE.grid_slice(remote(zeros(3, 2)), 9, 10, 0, 2))

        # Columns of a table.
        t, h = (a = v, b = ["d", "c", "b", "a"]), (a = A[:, 1], b = ["d", "c", "b", "a"])
        sort_b = [Dict("col" => 1, "desc" => false)]
        over_1 = [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => "greaterThan", "filter" => 1))]
        rows = VE.table_rows(t, sort_b, over_1)
        @test rows == VE.table_rows(h, sort_b, over_1) == [4, 3, 2]
        @test VE.table_rows(t, [Dict("col" => 0, "desc" => true)], []) == [4, 3, 2, 1]
        @test VE.table_slice(t, 1, 3, 0, 2) == VE.table_slice(h, 1, 3, 0, 2)
        @test VE.table_slice(t, 0, 2, 0, 2; rows) == VE.table_slice(h, 0, 2, 0, 2; rows)
        @test text(csv, t; rows) == text(csv, h; rows)
        @test text(VE.write_julia, t; rows) == text(VE.write_julia, h; rows)
        @test VE.resolve_path(t, [Dict("t" => [3, 1])]) == 3
    end

    # Blocks that span the parts of several processes, which haven't loaded VariableExplorer.
    Distributed = DistributedArrays.Distributed
    pids = Distributed.addprocs(4; exeflags = "--project=$(Base.active_project())")
    try
        Distributed.remotecall_eval(Main, pids, :(import DistributedArrays))
        x = DistributedArrays.distribute(A; procs = pids, dist = (2, 2))
        @test length(x.pids) == 4
        @test all(VE.hostread(x, r, c) == A[r, c] for i in 1:4 for r in (i:4, 1:i) for j in 1:6 for c in (j:6, 1:j))
        @test VE.hostcopy(x') == A' && VE.hostcopy(view(x, 2:4, 3)) == A[2:4, 3]
        @test VE.hostcopy(view(x, [4, 1], 2:5)) == A[[4, 1], 2:5]
        @test VE.hostread(view(x, [4, 1, 3], :), 2:3, 3:4) == A[[1, 3], 3:4]
        @test VE.hostcopy(view(x, Int[], :)) == zeros(0, 6)
        @test VE.hostread(x, 2:1, 1:6) == zeros(0, 6)
        @test_throws BoundsError VE.hostread(x, 1:5, 1:6)
    finally
        Distributed.rmprocs(pids)
    end

    # A GPU array can be edited, also through slices.
    x, y = JLArray(A), JLArray(B)
    m = Module(:RemoteTest)
    @test VE.editable(m, "x", [], x) && VE.editable(m, "x", [], x')
    @test VE.set_cell!(x, 2, 2, "-1") === -1.0 && Array(x)[2, 3] == -1
    @test VE.set_cell!(x', 6, 0, "-2") === -2.0 && Array(x)[1, 6] == -2
    @test VE.set_cell!(VE.array_slice(y, [2, 1, 1, 3], 3, 2), 4, 1, "-3") === -3 && Array(y)[2, 2, 4, 3] == -3
    @test VE.set_cell!(view(x, 2:3, 1:4), 2, 3, "-4") === -4.0 && Array(x)[3, 4] == -4
    @test VE.check_shown(x, 2, 2, -1) === nothing
    @test_throws VE.EditError VE.check_shown(x, 2, 2, 9)
    z = JLArray([1.0 + 2im 3.0])
    @test VE.set_cell!(z', 1, 0, "5+1im") == 5 + 1im && Array(z)[1, 1] == 5 - 1im

    # A vector of rows is a table; its rows are read together.
    r = JLArray([(a = 1, b = 2.5), (a = 2, b = 3.5)])
    @test VE.viewkind(r) === :table && VE.describe(r)["ncols"] == 2
    @test VE.table_slice(VE.tablecolumns(r), 0, 2, 0, 2) == [[1, 2.5], [2, 3.5]]
    @test VE.resolve_path(r, [Dict("t" => [2, 2])]) == 3.5

    d = DistributedArrays.distribute(A)
    @test !VE.editable(m, "d", [], d) && !VE.editable(m, "d", [], view(d, 1:2, :))
    @test_throws "can't be changed" VE.set_cell!(d, 1, 0, "5")
    @test_throws "can't be changed" VE.set_cell!((a = DistributedArrays.distribute([1, 2]),), 1, 0, "5")
end

@testset "arrays with names and keys" begin
    data = reshape(collect(1:24), 2, 3, 4)
    ks = (["x", "y"], 10.0:10:30, [:p, :q, :r, :s])
    names = (:a, :b, :c)
    both = KeyedArray(copy(data); a = ks[1], b = ks[2], c = ks[3])
    outer = NamedDimsArray(KeyedArray(copy(data), ks), names)
    slice(x, pos, r, c) = VE.array_slice(x, pos, r, c)
    code(x) = sprint(VE.write_julia, x)
    @test VE.axislabels(data) === nothing && VE.label_info(data) == Dict() && VE.slice_labels([1], 0, 1, 0, 1) == Dict()
    for x in (both, outer)
        l = VE.axislabels(x)
        @test l.names == names && l.keys == ks && l.data isa Array
        d = VE.describe(x)
        @test d["kind"] == "grid" && d["labeled"] && d["dimnames"] == ["a", "b", "c"] && d["haskeys"] == [true, true, true]
        @test d["dimkeys"] == [["x", "y"], ["10.0", "20.0", "30.0"], [":p", ":q", ":r", ":s"]]
        s = slice(x, [2, 1, 3], 3, 2)                       # transposed
        @test VE.viewkind(s) === :grid && VE.grid_slice(s, 0, 9, 0, 9) == [[data[2, j, k] for j in 1:3] for k in 1:4]
        @test VE.slice_labels(s, 1, 3, 2, 9) == Dict("rowkeys" => [":q", ":r"], "colkeys" => ["30.0"])
        @test VE.position_labels(x, [2, 1, 3]) == ["y", "10.0", ":r"]
        @test VE.set_cell!(s, 4, 1, "-1") == -1 && x[2, 2, 4] == -1
        VE.set_cell!(s, 4, 1, "22")
        back = eval(Meta.parse(code(s)))
        @test back == permutedims(data[2, :, :]) && dimnames(back) == (:c, :b) && axiskeys(back) == (ks[3], ks[2])
        @test axiskeys(eval(Meta.parse(code(x)))) == ks

        # As a table, with the columns that AxisKeys has.
        t = VE.resolve_path(x, [Dict("v" => "table")])
        cols = VE.tablecolumns(t)
        @test VE.Tables.columnnames(cols) == [:a, :b, :c, :value]
        @test all(n -> VE.Tables.getcolumn(cols, n) == VE.Tables.getcolumn(VE.Tables.columns(both), n), [:a, :b, :c, :value])
        d = VE.describe(t)
        @test d["kind"] == "table" && d["labeled"] && d["nrows"] == 24 && d["dims"] == [2, 3, 4] && d["type"] == VE.typestring(x)
        @test VE.table_slice(cols, 22, 24, 0, 4) == [["x", 30.0, ":s", 23], ["y", 30.0, ":s", 24]]
        @test VE.table_rows(cols, [Dict("col" => 3, "desc" => true)], [Dict("col" => 0, "model" => Dict("filterType" => "text", "type" => "equals", "filter" => "x"))])[1:2] == [23, 21]
        @test !VE.editable(Main, "x", [], t) && VE.editable(Main, "x", [], x)
        @test startswith(code(t), "(a = [\"x\", \"y\",") && startswith(sprint(VE.write_delimited, t, ','), "a,b,c,value\nx,10.0,p,1\n")
        layout = Dict("rows" => [Dict("col" => "a")], "columns" => [], "values" => [Dict("col" => "value", "agg" => "sum")])
        p = VE.resolve_path(x, [Dict("v" => "table"), Dict("p" => layout)])
        @test VE.table_slice(p, 0, 2, 0, 2) == [["x", sum(data[1, :, :])], ["y", sum(data[2, :, :])]]
    end

    # A vector is a grid too, though it counts as a table for Tables.jl.
    v = KeyedArray([1.5, 2.5], time = [Date(2024), Date(2025)])
    @test VE.Tables.istable(v) && VE.viewkind(v) === :grid && VE.preview(v) == "[1.5, 2.5]" && VE.sizestring(v) == "2"
    @test VE.slice_labels(v, 0, 9, 0, 1) == Dict("rowkeys" => ["2024-01-01", "2025-01-01"], "colkeys" => nothing)
    @test VE.column_summary(v)["mean"] == 2 && sprint(io -> VE.write_range(io, v, Dict("r0" => 1, "r1" => 2))) == "2.5\n"
    @test VE.preview(slice(outer, [1, 1, 1], 1, 2)) == "[1 3 5; 2 4 6]"

    # Names without keys, keys without names, and names that would clash.
    n = NamedDimsArray([1 2; 3 4], (:row, :_))
    @test VE.describe(n)["dimnames"] == ["row", nothing] && VE.describe(n)["haskeys"] == [false, false]
    @test VE.slice_labels(n, 0, 2, 0, 2) == Dict("rowkeys" => nothing, "colkeys" => nothing)
    @test VE.Tables.columnnames(VE.tablecolumns(VE.tableview(n))) == [:row, :dim_2, :value]
    @test eval(Meta.parse(code(n))) == n && dimnames(eval(Meta.parse(code(n)))) == (:row, :_)
    k = KeyedArray([1 2; 3 4], (["x", "y"], [true, false]))
    @test VE.label_info(k)["dimnames"] == [nothing, nothing] && axiskeys(eval(Meta.parse(code(k)))) == axiskeys(k)
    mixed = KeyedArray(n, (["x", "y"], 5:6))
    @test axiskeys(eval(Meta.parse(code(mixed)))) == (["x", "y"], 5:6) && dimnames(eval(Meta.parse(code(mixed)))) == (:row, :_)
    clash = KeyedArray([1, 2], value = [3, 4])
    @test VE.Tables.columnnames(VE.tablecolumns(VE.tableview(clash))) == [:value, :value_1]
    e = KeyedArray(zeros(0, 2), a = Int[], b = [:u, :w])
    @test VE.describe(VE.tableview(e))["nrows"] == 0 && VE.slice_labels(e, 0, 0, 0, 2)["colkeys"] == [":u", ":w"]
    long = KeyedArray(zeros(1, 1, 2000), (1:1, 1:1, 1:2000))
    @test VE.label_info(long)["dimkeys"][3] === nothing
    @test VE.tableview([1, 2]) == [1, 2]                    # no longer has keys

    # On a GPU.
    g = KeyedArray(JLArray(data[:, :, 1]); a = ks[1], b = ks[2])
    for x in (g, NamedDimsArray(KeyedArray(JLArray(data[:, :, 1]), ks[1:2]), (:a, :b)))
        @test VE.grid_slice(x, 0, 2, 1, 3) == [[3, 5], [4, 6]] && VE.preview(x) == "[1 3 5; 2 4 6]"
        @test VE.set_cell!(x, 1, 1, "9") == 9 && Array(parent(parent(x)))[1, 2] == 9
        @test VE.table_slice(VE.tablecolumns(VE.tableview(x)), 2, 3, 0, 3) == [["x", 20.0, 9]]
        @test sprint(VE.write_delimited, x, ',') == "1,9,5\n2,4,6\n"
    end

    # What the window asks for.
    m = Module(:KeysTest)
    Core.eval(m, :(A = $both))
    srv = VE.ExplorerServer(nothing, 0, "", VE.Tracker(m; isidle = () -> true), VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    VE.scan!(srv.tracker)
    ask(type, path, more...) = VE.dispatch(srv, type, Dict{String,Any}("name" => "A", "path" => path, more...))
    page = ("r0" => 0, "r1" => 100, "c0" => 0, "c1" => 100)
    r = ask("slice", [Dict("s" => [1, 1, 4], "r" => 1, "c" => 2)], page...)
    @test r["rows"] == [[19, 21, 23], [20, 22, 24]] && r["rowkeys"] == ["x", "y"] && r["at"][3] == ":s"
    table = [Dict("v" => "table")]
    ask("slice", table, page...)
    cached = length(srv.tablecache)
    @test ask("slice", table, page...)["rows"][24] == ["y", 30.0, ":s", 24]
    @test length(srv.tablecache) == cached                  # not collected again
    @test ask("summary", table, "col" => 3)["max"] == 24
end

# Send messages about the variables of `m`, as the window does.
function asker(m)
    srv = VE.ExplorerServer(nothing, 0, "", VE.Tracker(m; isidle = () -> true), VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    VE.scan!(srv.tracker)
    page = ("r0" => 0, "r1" => 100, "c0" => 0, "c1" => 100)
    ask(type, name, more...) = VE.dispatch(srv, type, Dict{String,Any}("name" => name, (type == "slice" ? page : ())..., more...))
    edit(name, row, col, old, new) = ask("set_cell", name, "row" => row, "col" => col, "old" => old, "value" => new, "version" => VE.version_of(srv.tracker, name))
    return srv, ask, edit
end

juliacode(x) = sprint(VE.write_julia, x)

@testset "copied numbers keep their type and digits" begin
    b = big"0.1"
    for x in Any[b, -b, big(pi), big(Inf), big(NaN), BigFloat("0.1"; precision = 100), big(3), big(10)^30, Int8(-5), Int32(3), Int128(3),
                 Int128(2)^100, typemin(Int128), 0x05, 1.5f0, Float16(0.1), 1, 0.1, [b, 2b], [big(1), big(10)^30], Int8[1, 2], [missing, Int8(1)],
                 [missing, b], Any[Int8(1), big(2), b, 2.5f0], Complex(b, 2b), [Complex(b, 2b)], big(1) + 2im, Complex{Int8}(1, -2),
                 [Complex{Int8}(1, -2)], big(1) // 3, Int8(1) // Int8(2), (Int8(1), b), (a = [b], c = ["x"]), Dict(Int8(1) => b), [b 2; 3 4]]
        y = include_string(Main, juliacode(x))
        @test isequal(x, y) && typeof(x) == typeof(y)
    end
    # The type isn't repeated for each element.
    @test juliacode(Int8[1, 2]) == "Int8[1, 2]" && juliacode([big(1)]) == "BigInt[1]" && juliacode([Complex{Int8}(1, -2)]) == "Complex{Int8}[1 - 2im]"
end

@testset "decimals on the edge of a bin" begin
    for T in (Float64, Float32, Float16)
        # Each value starts a bin.
        x = repeat(T.(0:0.1:0.9), 10)
        @test VE.column_summary(x)["histogram"]["counts"] == fill(10, 10)
        @test all(k -> VE._bin_number(T(k // 10), 0.1) == k, -20:20)
    end
    @test VE._bin_number(prevfloat(0.3), 0.1) == 2 && VE._bin_number(big"0.3", 0.1) == VE._bin_number(3 // 10, 0.1) == 3
    p = VE.pivot_table((k = [0.3, 0.6, 0.7],), Dict("rows" => [Dict("col" => "k", "group" => "bins", "width" => 0.1)], "totals" => false))
    @test p.table.columns[1] == ["0.3 to 0.4", "0.6 to 0.7", "0.7 to 0.8"]
    # Large integers are exact.
    @test first(VE._bin_keys([2^53 - 1, 10^15 - 1], 10)) == [fld(2^53 - 1, 10), 10^14 - 1]
end

@testset "number filters for each type of number" begin
    rows(x, type, a, b = nothing) = VE.table_rows((; x), [], [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => type, "filter" => a, "filterTo" => b))])
    for x in (Float16[0.1, 0.2, 0.3], Float32[0.1, 0.2, 0.3], [0.1, 0.2, 0.3], [big"0.1", big"0.2", big"0.3"], [1 // 10, 1 // 5, 3 // 10])
        @test rows(x, "equals", 0.1) == rows(x, "lessThanOrEqual", 0.1) == [1]
        @test rows(x, "notEqual", 0.1) == rows(x, "greaterThan", 0.1) == rows(x, "inRange", 0.3, 0.2) == [2, 3]
        @test rows(x, "greaterThanOrEqual", 0.3) == [3] && isempty(rows(x, "lessThan", 0.1))
    end
    @test rows(Float32[1, Inf], "lessThan", 1e39) == [1] && rows(Float32[1, 2], "equals", 2) == [2]
end

@testset "typed numbers and symbols" begin
    # What is too large for its type is an error, whatever the type.
    for (T, s) in ((Float16, "1e6"), (Float16, "1_000_000"), (Float32, "1e39"), (Float64, "1e400"), (ComplexF32, "1e39+1im"), (Int8, "300"), (UInt8, "-1"), (Int, "99999999999999999999"))
        @test_throws "out of range for $T" VE.parse_value(T, s)
    end
    @test VE.parse_value(Float32, "-Inf") === -Inf32 && VE.parse_value(Float32, "0.1") === 0.1f0
    # Where any value can be stored, a number keeps its type if the new value fits it.
    function edited(old, text)
        x = Any[old]
        VE.set_cell!(x, 1, 0, text)
        return x[1]
    end
    for (old, text, new) in ((1.5f0, "2.5", 2.5f0), (1.5f0, "1e39", 1e39), (Float16(1), "1e6", 1e6), (0x01, "2", 0x02), (0x01, "300", 300), (Int8(1), "200", 200),
                             (1, "2.5", 2.5), (true, "1", 1), (true, "false", false), (1 + 2im, "1 + 3im", 1 + 3im), (1 + 2im, "1.5 - 0.5im", 1.5 - 0.5im),
                             (1, "hello", "hello"), (1, "missing", missing), ("s", "2im", 2im), (:a, "Symbol(\"x y\")", Symbol("x y")))
        @test edited(old, text) === new
    end
    @test edited(big(3), "4") isa BigInt && edited(big"0.1", "0.2") == big"0.2"
    # A symbol that isn't a name is shown, and typed, as `Symbol("a b")`.
    for s in (Symbol("a b"), Symbol(":x"), :x, Symbol("a\"b"))
        @test VE.parse_value(Symbol, VE.cellvalue(s)) === s === VE.parse_value(Symbol, VE.edit_text(s))
    end
    @test VE.parse_value(Symbol, "a b") === Symbol("a b") && VE.parse_value(Symbol, "missing") === :missing
end

"A documented type."
struct Documented{T}
    a::T
end
struct Undocumented
    b::Int
end

@testset "docstrings of a variable and its type" begin
    m = Module(:DocsTest)
    Core.eval(m, quote
        "The **own** docstring."
        a = $(Documented(1))
        b = $(Documented(Undocumented(2)))
        t = (x = [1, 2], y = [3, 4])
        fs = Any[sin, Int, x -> x]
    end)
    srv, ask, _ = asker(m)
    titles(name, more...) = [d["title"] for d in ask("docs", name, more...)]
    own, type = ask("docs", "a")
    @test own["title"] == "a" && occursin("The <strong>own</strong> docstring.", own["html"])
    @test type["title"] == "Documented" && occursin("A documented type.", type["html"])
    @test titles("b") == ["Documented"]
    # Inside a variable, whose docstring isn't about that. A type without one has a summary.
    @test titles("a", "path" => [Dict("f" => 1)]) == ["Int64"]
    undocumented = only(ask("docs", "b", "path" => [Dict("f" => 1)]))
    @test undocumented["title"] == "Undocumented" && occursin("No documentation found", undocumented["html"]) && occursin("b ::", undocumented["html"])
    # Functions and types say what they are themselves.
    @test titles("fs", "path" => [Dict("i" => 1)]) == ["sin"] && titles("fs", "path" => [Dict("i" => 2)]) == ["Int64"]
    @test length(titles("fs", "path" => [Dict("i" => 3)])) == 1
    # A type that only says how something is shown isn't explained.
    layout = Dict("rows" => [Dict("col" => "x")], "columns" => [], "values" => [], "filters" => [])
    @test VE._resolve(srv, Core.eval(m, :t), [Dict("p" => layout)]) isa VE.PivotTable
    @test titles("t", "path" => [Dict("p" => layout)]) == ["NamedTuple"]
    @test haskey(VE._docentry("x", Docs.Text("plain")), "html") || VE._docentry("x", Docs.Text("plain"))["text"] == "plain"
    # A debugger's locals have none of their own.
    srv.session = VE.DebugSession("here", m, (name, value) -> true, () -> true)
    @test titles("a") == ["Documented"]
end

@testset "code in docstrings has colors" begin
    Markdown = parentmodule(typeof(Docs.doc(sin)))
    html(md) = VE._docentry("x", Markdown.parse(md))["html"]
    part(text, kind) = "<span class=\"code-$kind\">$text</span>"
    # Without the colors it is still the same text.
    # Julia 1.14 ends a block with a line break, which is in the last part if that has a color.
    plain(h) = VE._unescape_html(chomp(replace(match(r"<pre><code[^>]*>(.*?)</code></pre>"s, h)[1], r"</?span[^>]*>" => "")))
    code = "function f(x::Int)\n    @show \"é<&\$x\" 1.5 # hi 🏖\n    return x < 2 && true\nend"
    h = html("```julia\n$code\n```")
    @test plain(h) == code
    for p in (part("function", "keyword"), part("f", "call"), part("Int", "type"), part("# hi 🏖", "comment"), part("1.5", "constant"), part("é&lt;&amp;", "string"))
        @test occursin(p, h)
    end
    @test occursin(r"code-macro\">@?show|code-macro\">@", h)
    # Only what was typed, also on several lines.
    session = "julia> f(\"a\n       end\")\nend of 1\n\njulia> 1\n1"
    for name in ("jldoctest", "jldoctest label; setup = 1", "julia-repl", "julia")
        h = html("```$name\n$session\n```")
        @test plain(h) == session
        @test count("code-prompt", h) == 2 && !occursin("code-keyword", h) && occursin("\nend of 1\n", h) && endswith(h, r"\n1\n?</code></pre>\s*</div>")
    end
    h = html("```jldoctest\nx = 1\n# output\n1\n```")
    @test occursin(part("1", "constant") * "\n# output\n1", h)
    # Not in other blocks, and code that can't be parsed is still shown.
    @test !occursin("code-", html("```\nend\n```\n\n```python\nend\n```\n\n```julialang\nend\n```"))
    @test plain(html("```julia\nf(x)) = \"\n```")) == "f(x)) = \""
end

@testset "opening a row source doesn't use it up" begin
    m = Module(:ReadOnceTest)
    Core.eval(m, :(c = $(Cursor(3)); nested = (c = $(Cursor(2)), n = 1)))
    srv, ask, _ = asker(m)
    d = ask("describe", "c")
    @test d["kind"] == "tree" && d["readsonce"] && !d["editable"] && only(d["children"])["label"] == "left"
    @test !haskey(ask("describe", "nested"), "readsonce")
    data(mode, path = []) = VE._data_reply(srv, VE._target(srv, Dict("name" => "c", "path" => path))..., Dict{String,Any}(), mode)
    @test data("copy").status == 200 && data("julia").status == 200
    rm(dirname(data("export").file); recursive = true)
    pivot = Dict("p" => Dict("rows" => [], "columns" => [], "values" => [], "filters" => []))
    for step in (pivot, Dict("t" => [1, 1]), Dict("row" => 1), Dict("col" => "a"), Dict("rows" => [1, 2]), Dict("read" => true))
        @test_throws Exception ask("describe", "c", "path" => [step])
    end
    @test_throws ArgumentError VE.tablecolumns(m.c)
    @test_throws ArgumentError ask("slice", "c")
    @test_throws ArgumentError ask("pivot_items", "c", "field" => "a")
    @test m.c.left == 3 && m.nested.c.left == 2

    # Only when asked to, and what was read outlives the next commands.
    ask("read_rows", "c")
    @test m.c.left == 0
    ask("read_rows", "c")
    rows = [Dict("read" => true)]
    for _ in 1:2
        d = ask("describe", "c", "path" => rows)
        @test d["kind"] == "table" && d["nrows"] == 3 && !d["editable"]
        @test ask("slice", "c", "path" => rows)["rows"] == [[2], [1], [0]]
        VE.on_tracker_change(srv, [], [], String[], true)
    end
    @test String(data("copy", rows).body) == "a\n2\n1\n0\n"
    @test ask("describe", "c", "path" => [rows; Dict("col" => "a")])["kind"] == "grid"
    ask("read_rows", "nested", "path" => [Dict("i" => 1)])
    @test ask("describe", "nested", "path" => [Dict("i" => 1); rows])["nrows"] == 2
    @test_throws ArgumentError ask("read_rows", "nested")

    # Until the variable is something else.
    Core.eval(m, :(c = $(Cursor(1))))
    VE.on_tracker_change(srv, [], [], String[], true)
    @test only(srv.readrows).name == "nested"
    @test_throws "no longer kept" ask("describe", "c", "path" => rows)
    @test m.c.left == 1
end

@testset "the elements of lazy iterators" begin
    m = Module(:IteratorTest)
    Core.eval(m, quote
        v = [1, missing, 3]
        ran = Ref(0)
        g = ((ran[] += 1; 2x) for x in 1:3)
        s = skipmissing(v)
        z = zip([1, 2], ["a", "b"])
        grid = (i + 10j for i in 1:2, j in 1:3)
        rows = ((a = i, b = "x") for i in 1:2)
        once = Iterators.Stateful([1, 2])
        endless = Iterators.countfrom(1)
        fails = (i < 3 ? i : error("no $i") for i in 1:5)
        atonce = (error("never") for i in 1:5)
        nested = (g = g, n = 1)
        structs = (Ref(i) for i in 1:2)
        c = Channel{Int}(1)
        plain = [Ref(1), 1 => 2, Some(1), `ls`, r"a", 1.5, "a", Dict(1 => 2), 'c']
    end)
    srv, ask, edit = asker(m)
    read = [Dict("read" => true)]
    slice(name) = ask("slice", name, "path" => read)["rows"]
    for name in ["g", "s", "z", "grid", "rows", "once", "endless", "fails"]
        @test ask("describe", name)["kind"] == "tree" && ask("describe", name)["iterator"]
        @test_throws "no longer kept" ask("describe", name, "path" => read)
    end
    @test !any(VE._isiterator, m.plain) && !VE._isiterator(m.c)
    @test !haskey(ask("describe", "c"), "iterator") && !haskey(ask("describe", "v"), "iterator")
    @test_throws ArgumentError ask("read_rows", "v")
    # Neither the list nor opening it reads any.
    VE.scan!(srv.tracker; full = true)
    @test m.ran[] == 0 && length(collect(Iterators.take(m.once, 0))) == 0 && Base.peek(m.once) == 1

    ask("read_rows", "g")
    @test m.ran[] == 3 && slice("g") == [[2], [4], [6]] && m.ran[] == 3
    d = ask("describe", "g", "path" => read)
    @test d["kind"] == "grid" && !d["editable"] && !haskey(d, "note") && d["eltype"] == "Int64"
    @test_throws VE.EditError edit("g", 1, 0, 2, "5")
    ask("read_rows", "nested", "path" => [Dict("i" => 1)])
    @test ask("describe", "nested", "path" => [Dict("i" => 1); read])["nrows"] == 3
    foreach(n -> ask("read_rows", n), ["z", "grid", "rows", "structs"])
    @test ask("describe", "grid", "path" => read)["dims"] == [2, 3] && slice("grid") == [[11, 21, 31], [12, 22, 32]]
    @test ask("describe", "rows", "path" => read)["kind"] == "table" && slice("rows") == [[1, "x"], [2, "x"]]
    @test ask("describe", "z", "path" => read)["nrows"] == 2
    @test !any(c -> haskey(c, "editable"), ask("describe", "structs", "path" => [read; Dict("a" => [1])])["children"])

    # Read again each time, also in a tab that is open, as what it goes through may have changed.
    ask("read_rows", "s")
    @test slice("s") == [[1], [3]]
    push!(m.v, 4)
    ask("read_rows", "s")
    @test slice("s") == [[1], [3], [4]] && count(r -> r.name == "s", srv.readrows) == 1
    # But what can be read only once isn't lost.
    ask("read_rows", "once")
    ask("read_rows", "once")
    @test slice("once") == [[1], [2]] && isempty(m.once)
    @test occursin("nothing is left", ask("describe", "once", "path" => read)["note"])

    # An error keeps what came before it.
    ask("read_rows", "fails")
    @test slice("fails") == [[1], [2]] && occursin("no 3", ask("describe", "fails", "path" => read)["note"])
    @test_throws "never" ask("read_rows", "atonce")
    ask("read_rows", "endless")
    d = ask("describe", "endless", "path" => read)
    @test d["nrows"] == VE.MAX_READ_ELEMENTS && occursin("first 100000 elements", d["note"])
    # Stopping doesn't lose the next element.
    it = Iterators.Stateful(1:10)
    @test VE.read_elements(it; limit = 4)[1] == 1:4 && VE.read_elements(it)[1] == 5:10
    @test occursin("too long", VE.read_elements((sleep(0.05) for _ in 1:100); seconds = 0.1)[2])
    @test length(VE.read_elements((zeros(100) for _ in 1:100); maxbytes = 2000)[1]) == 3
    @test VE.read_elements(x for x in Any[1, 2.5])[1] isa Vector{Real}
    @test VE.read_elements(x for x in Int[]) == ([], "")

    # Those that would take items out of a channel aren't read.
    Core.eval(m, quote
        ch = Channel{Int}(5)
        rowch = Channel{@NamedTuple{a::Int}}(5)
        foreach(i -> (put!(ch, i); put!(rowch, (a = i,))), 1:2)
        captures(c) = (take!(c) for _ in 1:2)
        struct Wraps
            c::Channel{Int}
        end
        Base.iterate(w::Wraps, s...) = iterate(w.c, s...)
        overch = (x^2 for x in ch)
        zipch = zip(1:2, ch)
        flatch = Iterators.flatten([ch])
        takesch = captures(ch)
        wrapsch = Wraps(ch)
        filterch = Iterators.filter(r -> true, rowch)       # a table
    end)
    VE.scan!(srv.tracker; full = true)
    for name in ["overch", "zipch", "flatch", "takesch", "wrapsch", "filterch", "rowch"]
        @test_throws VE.EditError ask("read_rows", name)
        @test_throws "no longer kept" ask("describe", name, "path" => read)
    end
    @test Base.n_avail(m.ch) == 2 && Base.n_avail(m.rowch) == 2
    @test !haskey(ask("describe", "rowch"), "readsonce")

    Core.eval(m, :(g = 1))
    VE.on_tracker_change(srv, [], ["g"], String[], true)
    @test !any(r -> r.name == "g", srv.readrows)
end

@testset "strings keep their type and styling" begin
    A = Base.AnnotatedString
    # Each annotation as its label and the text it covers.
    styles(s) = [(a.label, String(s)[a.region]) for a in Base.annotations(s)]
    retext(s, new) = (v = VE._liketext(s, new); @test(typeof(v) === typeof(s) && v == A(new, Base.annotations(v))); styles(v))
    text = "Error: no file été here"
    s = A(text, [(1:6, :face, :red), (11:14, :face, :bold), (16:19, :face, :blue), (1:lastindex(text), :link, 1)])
    all4(a, b, c, d) = [(:face, a), (:face, b), (:face, c), (:link, d)]
    @test retext(s, s.string) == all4("Error:", "file", "été", s.string)
    # What is before, after and inside a range, and several changes at once.
    for (a, b, c, new) in [("Error:", "file", "été", "Error: there is no file été here"), ("Error:", "file", "été", "Error: no file été anywhere"),
            ("Error:", "folder", "été", "Error: no folder été here"), ("Oh no:", "files", "hiver", "Oh no: no files hiver here now"),
            ("Warning:", "file", "étés", "Warning: no file étés there")]
        @test retext(s, new) == all4(a, b, c, new)
    end
    # Text that is gone, all of it replaced, and none left.
    @test retext(s, "Error: no here") == [(:face, "Error:"), (:link, "Error: no here")]
    @test retext(A("bold", [(1:4, :face, :bold)]), "xyz") == [(:face, "xyz")]
    @test retext(A("bold", [(1:4, :face, :bold)]), "bold and more") == [(:face, "bold and more")]
    @test retext(A("a b", [(3:3, :face, :bold)]), "x a b") == [(:face, "b")]
    @test isempty(retext(s, "")) && isempty(retext(A(""), "abc"))
    # A range can end at the last byte of a character, as those of `styled"…"` do.
    @test retext(A("hé world", [(1:3, :face, :bold), (5:9, :face, :red)]), "hé, world") == [(:face, "hé,"), (:face, "world")]
    # A big change is taken as one.
    long = A(join(1:3000, ' '), [(1:1, :face, :bold)])
    @test retext(long, "1 " * join(3001:6000, ' ')) == [(:face, "1")]

    m = Module(:StringTypes)
    Core.eval(m, quote
        mutable struct Holder
            any::Any
            typed::$(A{String})
            optional::Union{Missing,$(A{String})}
        end
        s = $s
        declared::$(A{String}) = $s
        sub = s"a\1"
        part = SubString("hello world", 1, 5)
        styledpart = SubString($s, 1, 9)
        lazy = LazyString("a", 1)
        strings = [$s, $s]
        mixed = Any[$s, s"\1", "plain"]
        h = Holder($s, $s, $s)
        fixed = $(FixedText("abc"))
    end)
    srv, ask, edit = asker(m)
    set(name, text) = (ask("set_value", name, "value" => text, "version" => VE.version_of(srv.tracker, name)); getglobal(m, Symbol(name)))
    new = "Error: no folder été here"
    want = all4("Error:", "folder", "été", new)
    for name in ["s", "declared"]
        @test styles(set(name, new)) == want && getglobal(m, Symbol(name)) isa A{String}
    end
    @test set("sub", "b\\2") == s"b\2" && m.sub isa SubstitutionString{String} && replace("xy", r"(x)(y)" => m.sub) == "by"
    @test set("part", "bye") == "bye" && m.part isa SubString{String}
    @test set("styledpart", "Error! no") isa SubString{A{String}} && styles(A(m.styledpart)) == [(:face, "Error!"), (:link, "Error! no")]
    @test set("lazy", "b") == "b" && m.lazy isa LazyString
    @test_throws "this text can't be stored as a" set("fixed", "too long")
    @test m.fixed == "abc" && set("fixed", "xyz") isa FixedText

    edit("strings", 1, 0, s.string, new)
    @test styles(m.strings[1]) == want && styles(m.strings[2]) == styles(s)
    edit("mixed", 1, 0, s.string, new)
    edit("mixed", 2, 0, "\\1", "\\2")
    edit("mixed", 3, 0, "plain", "text")
    @test styles(m.mixed[1]) == want && m.mixed[2] isa SubstitutionString && m.mixed[3] isa String
    for i in 1:3
        ask("set_field", "h", "path" => [Dict("f" => i)], "old" => s.string, "value" => new, "version" => VE.version_of(srv.tracker, "h"))
        @test styles(getfield(m.h, i)) == want && getfield(m.h, i) isa A{String}
    end
    ask("set_field", "h", "path" => [Dict("f" => 3)], "old" => new, "value" => "missing", "version" => VE.version_of(srv.tracker, "h"))
    @test m.h.optional === missing
end

@testset "sparse arrays" begin
    A = sparse([1, 3, 3], [2, 2, 4], [1.5, 2.5, 0.0], 100, 200)
    entries(x) = (t = VE.tablecolumns(VE.tableview(x)); VE.table_slice(t, 0, 99, 0, 9))
    @test entries(A) == [[1, 2, 1.5], [3, 2, 2.5], [3, 4, 0.0]]
    @test entries(A') == entries(transpose(A)) == [[2, 1, 1.5], [2, 3, 2.5], [4, 3, 0.0]]
    @test entries(sparse([1, 2], [1, 3], [1 + 2im, 3im])') == [[1, 1, "1 - 2im"], [3, 2, "0 - 3im"]]
    @test entries(sparsevec([2, 9], [7, 8], 10)) == [[2, 7], [9, 8]]
    # Against every element, with empty columns at both ends and between.
    B = sparse([2, 4, 1, 4], [2, 2, 5, 5], 1:4, 4, 6)
    @test entries(B) == [[i, j, B[i, j]] for j in 1:6 for i in 1:4 if B[i, j] != 0]
    # Room for more values than are in use.
    C = copy(B)
    resize!(C.rowval, 9)
    resize!(C.nzval, 9)
    @test entries(C) == entries(B)

    d = VE.describe(A)
    @test d["kind"] == "grid" && d["tableview"] == "Stored values" && d["note"] == "3 stored (0.02%)" && d["opentable"]
    @test !VE.describe(B)["opentable"] && VE.describe(spzeros(0, 3))["note"] == "0 stored (0.0%)"
    @test !haskey(VE.describe([1 0; 0 1]), "tableview")
    d = VE.describe(VE.tableview(A))
    @test d["kind"] == "table" && d["tableview"] == "Stored values" && !d["labeled"] && d["nrows"] == 3 && d["size"] == "100×200"

    p = VE.stored_pattern(sparse([1, 1, 500, 1000], [1, 2, 30, 30], ones(4), 1000, 30))
    @test length(p["counts"]) == 100 && length(p["counts"][1]) == 30 && sum(sum, p["counts"]) == 4
    @test p["counts"][1][1:2] == [1, 1] && p["counts"][50][30] == 1 && p["counts"][100][30] == 1
    @test VE.stored_pattern([1 2; 3 4]) === nothing && VE.stored_pattern(sparsevec([1], [1], 3)) === nothing

    m = Module(:SparseTest)
    Core.eval(m, :(A = $A))
    srv, ask, edit = asker(m)
    stored = "path" => [Dict("v" => "table")]
    @test ask("slice", "A", stored, "sort" => [Dict("col" => 2, "desc" => true)])["rows"][1] == [3, 2, 2.5]
    @test ask("summary", "A", stored, "col" => 2)["pattern"]["nrows"] == 100 && ask("summary", "A", "col" => 0)["pattern"]["ncols"] == 200
    # Editing the grid stores a new value.
    @test !ask("describe", "A", stored)["editable"] && edit("A", 5, 0, 0.0, "9")["value"] == 9 && nnz(A) == 4
    @test ask("slice", "A", stored)["rows"][1] == [5, 1, 9.0]
    @test eval(Meta.parse(juliacode(A))) == A && startswith(sprint(VE.write_delimited, VE.tableview(A), ','), "row,column,value\n5,1,9.0\n")
end

@testset "where a matrix is true" begin
    p = VE.matrix_pattern([true false; false true; true true])
    @test p["shares"] == [[1, 0], [0, 1], [1, 1]] && p["nrows"] == 3 && p["ncols"] == 2
    @test VE.matrix_pattern(trues(300, 2))["shares"] == fill([1, 1], 100)
    @test VE.matrix_pattern([i <= 150 for i in 1:300, j in 1:200])["shares"] == [fill(i <= 50, 100) for i in 1:100]
    @test VE.matrix_pattern([true missing; false true])["shares"] == [[1, 0], [0, 1]]
    @test VE.matrix_pattern(JLArray([true false]))["shares"] == VE.matrix_pattern(OffsetArray([true false], 5, 5))["shares"] == [[1, 0]]
    @test haskey(VE.matrix_pattern(sparse([true false])), "counts")
    @test all(x -> VE.matrix_pattern(x) === nothing, ([1 0], [true], trues(0, 3), Any[true false]))
    # Sampled, but with some of each block, also if one side is short.
    big = VE.matrix_pattern(view(trues(1, 1), ones(Int, 3), ones(Int, 20_000_000)))
    @test big["shares"] == fill(fill(1, 100), 3)
end

@testset "opening a block of cells" begin
    block(x, rows, cols = nothing; more...) = VE.block_step(x, merge(Dict{String,Any}("rows" => rows, "cols" => cols), Dict{String,Any}(string(k) => v for (k, v) in more)))
    M = [10i + j for i in 1:4, j in 1:5]
    @test block(M, [2, 3], [2, 3]) == M[2:3, 2:3] && block(M, [2, 3], [4, 1]) == M[2:3, [4, 1]] && block(M, [4, 9]) == M[4:4, :]
    @test block([1, 2, 3], [2, 3]) == [2, 3] && collect(block(OffsetArray(M, -3, 7), [2, 3], [1, 2])) == M[2:3, 1:2]
    @test VE.grid_slice(block(JLArray(M), [2, 3], [2, 3]), 0, 9, 0, 9) == [[22, 23], [32, 33]]
    @test_throws VE.EntryGone block(M, [5, 6])
    @test_throws VE.EntryGone block(M, [1, 2], [6])
    @test_throws VE.EntryGone block((1, 2), [1, 1])

    t = (a = [3, 1, 2, 5], b = ["x", "y", "z", "w"], c = JLArray([1, 2, 3, 4]))
    cells(b) = VE.table_slice(VE.tablecolumns(b), 0, 9, 0, 9)
    asc = [Dict("col" => "a", "desc" => false)]
    under_5 = [Dict("col" => "a", "model" => Dict("filterType" => "number", "type" => "lessThan", "filter" => 5))]
    @test cells(block(t, [2, 3], ["c", "a"])) == [[2, 1], [3, 2]] && cells(block(ColTable(t), [4, 4])) == [[5, "w", 4]]
    @test cells(block(t, [2, 9]; sort = asc, filter = under_5)) == [[2, "z", 3], [3, "x", 1]]
    @test_throws VE.EntryGone block(t, [1, 2], ["gone"])
    @test_throws VE.EntryGone block(t, [1, 2]; sort = [Dict("col" => "gone")])
    rows = [(a = 1, b = "x"), (a = 2, b = "y")]
    @test cells(block(rows, [2, 2])) == [[2, "y"]]
    b = block(ColTable(t), [1, 2], ["a"])
    @test VE.describe(b)["kind"] == "table" && VE.typestring(b) == VE.typestring(ColTable(t)) && VE.sizestring(b) == "2×1"
    @test eval(Meta.parse(juliacode(block(t, [1, 2], ["a", "b"])))) == (a = [3, 1], b = ["x", "y"]) && juliacode(block(rows, [2, 2])) == "(a = [2], b = [\"y\"])"

    m = Module(:BlockTest)
    Core.eval(m, :(M = $M; t = $t; rows = $rows; A = $(sparse([1, 3], [2, 2], [1.5, 2.5]))))
    srv, ask, edit = asker(m)
    path(steps...) = "path" => Any[steps...]
    here = path(Dict("rows" => [2, 3], "cols" => ["a"]))
    version(name) = "version" => VE.version_of(srv.tracker, name)
    @test ask("describe", "t", here)["editable"] && ask("slice", "t", here)["rows"] == [[1], [2]]
    ask("set_cell", "t", here, "row" => 2, "col" => 0, "old" => 2, "value" => "7", version("t"))
    @test t.a == [3, 1, 7, 5]                               # shares memory with the table
    t.a[3] = 2
    ask("set_cell", "M", path(Dict("rows" => [2, 3], "cols" => [2, 3])), "row" => 1, "col" => 1, "old" => 23, "value" => "0", version("M"))
    @test M[2, 3] == 0
    # Rows of a sorted table can move after an edit, and those of a vector of rows are copies.
    sorted = Dict("rows" => [1, 2], "sort" => asc)
    @test !ask("describe", "t", path(sorted))["editable"] && !ask("describe", "rows", path(Dict("rows" => [1, 1])))["editable"]
    @test !ask("describe", "t", path(sorted, Dict("col" => "a")))["editable"] && ask("describe", "t", here[1] => [here[2]; Dict("col" => "a")])["editable"]
    @test ask("slice", "t", path(sorted), "sort" => [Dict("col" => 0, "desc" => true)])["index"] == [2, 1]
    # A block of a block, of a slice, and of stored values.
    @test ask("slice", "t", path(sorted, Dict("rows" => [2, 2], "cols" => ["b"])))["rows"] == [["z"]]
    stored = ask("describe", "A", path(Dict("v" => "table"), Dict("rows" => [2, 2])))
    @test stored["nrows"] == 1 && startswith(stored["type"], "SparseMatrixCSC") && !stored["editable"] && !haskey(stored, "tableview")
end

@testset "the usual display if a method throws" begin
    m = Module(:FallbackTest)
    Core.eval(m, :(all = $(AllBroken(1, "b")); array = $(BrokenArray([1.5 2.5; 3.5 4.5])); table = $(BrokenTable(3)); odd = $(OddKind(4));
        cells = [$(BrokenCell(7)), $(BrokenCell(8))]; bad = $(BadMethods(1)); part = $(BrokenSection(5)); n = 1))
    srv, ask, edit = asker(m)
    info = Dict(v["name"] => v for v in ask("list", ""))
    @test (info["all"]["kind"], info["all"]["preview"], info["all"]["size"]) == ("tree", repr(m.all), "")
    @test (info["array"]["kind"], info["array"]["size"]) == ("grid", "2×2")

    d = ask("describe", "all")
    @test d["kind"] == "tree" && [c["label"] for c in d["children"]] == ["a", "b"] && !d["editable"]
    @test occursin("usual display, as `showas` failed: no showas", d["note"]) && occursin("no sections: no sections", d["note"])
    @test ask("describe", "all", "path" => [Dict("f" => 2)])["text"] == "b"
    @test occursin("`viewkind` failed: no viewkind", ask("describe", "bad")["note"])
    # Only the preview is wrong, which the tab says.
    @test occursin("`preview` failed: no preview", ask("describe", "cells", "path" => [Dict("a" => [1])])["note"])
    @test !haskey(ask("describe", "n"), "note")

    # The rows are asked for in the same way.
    d = ask("describe", "array")
    @test d["kind"] == "grid" && !haskey(d, "tableview") && !haskey(d, "labeled") && occursin("`sizestring` failed", d["note"])
    @test ask("slice", "array")["rows"] == [[1.5, 2.5], [3.5, 4.5]]
    @test edit("array", 1, 0, 1.5, "9")["value"] == 9 && m.array[1, 1] == 9

    # Methods that return something that can't be shown.
    d = ask("describe", "table")
    @test d["kind"] == "tree" && only(d["children"])["label"] == "x" && occursin("no columns", d["note"]) && !d["editable"]
    d = ask("describe", "odd")
    @test d["kind"] == "tree" && occursin("no viewer :chart", d["note"])
    @test ask("slice", "cells")["rows"] == [[sprint(show, c; context = :compact => true)] for c in m.cells]

    # One section fails, and the value and the other sections are still there.
    @test ask("describe", "part")["sections"] == ["Bad", "Good"]
    @test_throws "no section" ask("describe", "part", "path" => [Dict("section" => "Bad")])
    @test ask("describe", "part", "path" => [Dict("section" => "Good")])["kind"] == "table"

    # Each is logged once for a type.
    empty!(VE.LOGGED_FAILURES)
    logs, _ = Test.collect_test_logs(min_level = Base.CoreLogging.Debug) do
        foreach(_ -> VE.listinfo(m.all), 1:3)
    end
    @test count(l -> occursin("A method failed", string(l.message)), logs) == 4
end

@testset "sections" begin
    m = Module(:SectionTest)
    A = sparse([1, 3], [2, 2], [1.5, 2.5], 100, 200)
    fig = Drawing("image/svg+xml", codeunits("<svg/>"))
    lazy() = (SECTION_CALLS[] += 1; (; x = [3, 1, 2], y = ["a", "b", "c"]))
    s = Study([1.0, 2.0], ["Table" => lazy, "Sparse" => A, "Data" => [1.0, 2.0], "Picture" => VE.Picture(fig), "Drawing" => fig])
    Core.eval(m, :(s = $s; n = 1))
    srv, ask, edit = asker(m)
    at(name, more...) = "path" => Any[Dict("section" => name), more...]
    names = ["Table", "Sparse", "Data", "Picture", "Drawing"]

    d = ask("describe", "s")
    @test d["kind"] == "tree" && d["sections"] == names && d["sectionplain"] == "Fields" && !d["plainfirst"]
    @test SECTION_CALLS[] == 0 && !haskey(ask("describe", "n"), "sections")
    d = ask("describe", "s", at("Table"))
    @test d["kind"] == "table" && d["sections"] == names && d["type"] == VE.typestring(s) && d["size"] == "3×2" && !d["editable"]
    # Sorted, summarized, opened and pivoted as any table, and made only once.
    @test ask("slice", "s", at("Table"), "sort" => [Dict("col" => 0, "desc" => false)])["rows"] == [[1, "b"], [2, "c"], [3, "a"]]
    @test ask("summary", "s", at("Table"), "col" => 0)["max"] == 3
    @test ask("describe", "s", at("Table", Dict("t" => [2, 2])))["text"] == "b"
    d = ask("describe", "s", at("Table", Dict("p" => Dict("rows" => [Dict("col" => "y")], "values" => [Dict("col" => "x", "agg" => "sum")]))))
    @test d["kind"] == "table" && !haskey(d, "sections")
    @test SECTION_CALLS[] == 1
    # A section can have another view of its own.
    d = ask("describe", "s", at("Sparse"))
    @test d["kind"] == "grid" && d["tableview"] == "Stored values" && d["sections"] == names
    d = ask("describe", "s", at("Sparse", Dict("v" => "table")))
    @test d["kind"] == "table" && d["nrows"] == 2 && d["tableview"] == "Stored values" && d["sections"] == names
    d = ask("describe", "s", at("Drawing"))
    @test d["kind"] == "tree" && d["tableview"] == "Image" && d["opentable"]
    @test ask("describe", "s", at("Drawing", Dict("v" => "table")))["kind"] == "image"
    # Or be a picture and nothing else.
    d = ask("describe", "s", at("Picture"))
    @test d["kind"] == "image" && !haskey(d, "tableview") && startswith(d["image"], "data:image/svg+xml")
    # It could be made anew each time, so it can't be edited.
    @test !ask("describe", "s", at("Data"))["editable"]
    @test_throws "can't be edited" ask("set_cell", "s", at("Data"), "row" => 1, "col" => 0, "old" => 1.0, "value" => "5", "version" => VE.version_of(srv.tracker, "s"))
    @test ask("describe", "s", "path" => [Dict("f" => 1)])["editable"]

    # When a section goes, its tab shows the value itself, and what is inside the section is gone.
    s.parts = ("Data" => [1.0],)
    empty!(srv.tablecache)
    d = ask("describe", "s", at("Table"))
    @test d["kind"] == "tree" && d["sections"] == ["Data"]
    @test_throws VE.EntryGone ask("describe", "s", at("Table", Dict("t" => [2, 2])))
    s.parts = nothing
    empty!(srv.tablecache)
    @test !haskey(ask("describe", "s", at("Table", Dict("v" => "table"))), "sections")
    # The rest is still there if the sections can't be listed.
    s.parts = :bad
    empty!(srv.tablecache)
    d = ask("describe", "s")
    @test d["kind"] == "tree" && !haskey(d, "sections") && occursin("no parts", d["note"])
end

# The rows of a section of `x`, which is a table.
sectionnames(x) = first.(VE.section_list(x))
sectionvalue(x, name) = something(VE.find_section(VE.section_list(x), name))
sectionrows(x, name) = VE.table_slice(VE.tablecolumns(sectionvalue(x, name)), 0, 1000, 0, 100)

@testset "properties of a struct" begin
    m = Module(:PropertyTest)
    Core.eval(m, :(c = $(Circle([1.0, 2.0, 3.0])); p = $(Point(1, 2, ["a"])); names = $(BadNames(1)); count = $(Countdown(3)); inside = [$(Circle([4.0, 5.0, 6.0]))]))
    srv, ask, _ = asker(m)
    at = "path" => [Dict("section" => "Properties")]
    PROPERTY_CALLS[] = 0
    d = ask("describe", "c")
    @test d["kind"] == "tree" && d["sections"] == ["Properties"] && d["sectionplain"] == "Fields" && d["plainfirst"]
    @test only(ask("children", "c")["children"])["label"] == "data"
    @test PROPERTY_CALLS[] == 0                            # not before the section is opened
    d = ask("describe", "c", at)
    @test d["kind"] == "table" && !d["editable"] && d["sections"] == ["Properties"] && d["type"] == VE.typestring(m.c)
    @test ask("slice", "c", at)["rows"] == [["x", 1.0, "Float64"], ["radius", 3.0, "Float64"], ["center", "[1.0, 2.0]", "Vector{Float64}"], ["bad", "no bad", "error"]]
    @test PROPERTY_CALLS[] == 4                            # and once
    @test ask("describe", "c", "path" => [Dict("section" => "Properties"), Dict("t" => [3, 2])])["kind"] == "grid"
    @test ask("slice", "inside", "path" => [Dict("a" => [1]), Dict("section" => "Properties")])["rows"][1] == ["x", 4.0, "Float64"]
    @test all(startswith("not read"), VE.property_table(m.c; seconds = -1).value) && PROPERTY_CALLS[] == 8

    # Only if the type has its own, and no sections.
    @test !haskey(ask("describe", "p"), "sections")
    @test isempty(sectionnames((a = 1,))) && isempty(sectionnames(Dict(1 => 2))) && isempty(sectionnames([1])) && isempty(sectionnames(1))
    @test sectionnames(LinearAlgebra.lu([1.0 2; 3 4])) == ["L", "U", "Row order"]
    # Or as the type says.
    @test isempty(sectionnames(HiddenProperties(1)))
    @test sectionvalue(Doubled(2), "Properties") == (property = ["a"], value = Any[4], type = ["Int64"])
    @test sectionnames(BrokenProperties(1)) == ["Properties"]       # the default
    # The fields are there if the names can't be listed.
    @test ask("describe", "names")["kind"] == "tree" && ask("describe", "names")["sections"] == ["Properties"]
    @test_throws "no names" ask("describe", "names", at)
    # An iterator can still be read.
    d = ask("describe", "count")
    @test d["iterator"] && d["sections"] == ["Properties"]
end

@testset "styles of a styled string" begin
    text = styled"a🏖 {bold,(fg=#ff8800):bé} {red:{italic:c}d} {strikethrough,inverse,(underline=(green,curly)):e} {(underline=blue):f}{underline:g} {(height=1.5,font=Arial):h} {link={https://a.b}:i} {(bg=error):j} {nosuchface:k}"
    d = VE.describe(text)
    @test d["kind"] == "text" && d["text"] == String(text) && !haskey(d, "note")
    units = transcode(UInt16, String(text))
    styles = Dict(transcode(String, units[s["from"]+1:s["to"]]) => delete!(delete!(copy(s), "from"), "to") for s in d["styles"])
    line(kind, color = nothing) = Dict("kind" => kind, "color" => color)
    @test styles == Dict("bé" => Dict("weight" => 700, "color" => "#ff8800"), "c" => Dict("color" => "red", "slant" => "italic"), "d" => Dict("color" => "red"),
        "e" => Dict("strikethrough" => true, "inverse" => true, "underline" => line("curly", "green")), "f" => Dict("underline" => line("straight", "blue")),
        "g" => Dict("underline" => line("straight")), "h" => Dict("size" => 1.5, "font" => "Arial"), "i" => Dict("link" => "https://a.b"), "j" => Dict("background" => "bright_red"))
    @test JSON.parse(JSON.json(d["styles"])) isa Vector
    @test only(VE.describe(SubString(text, 7, 8))["styles"])["weight"] == 700
    @test !haskey(VE.describe("plain"), "styles")
    A = Base.AnnotatedString
    @test isempty(VE.describe(A("plain"))["styles"]) && isempty(VE.describe(A(""))["styles"])
    @test isempty(VE.describe(A("bad \xff", [(1:3, :face, :bold)]))["styles"])
    # The text is shown whatever the annotations are.
    d = VE.describe(A("text", [(1:4, :face, 1)]))
    @test d["text"] == "text" && !haskey(d, "styles")
    @test VE.describe(A("text", [(1:4, :link, 1), (1:4, :other, :bold)]))["styles"] == []
    # The text without them, and a table of what is styled and how.
    @test sectionnames(text) == ["Raw text", "Styles"] && isempty(sectionnames(A("plain"))) && isempty(sectionnames("plain"))
    @test sectionvalue(text, "Raw text") === String(text)
    s = A("hé world", [(1:3, :face, :bold), (5:9, :face, [:red, :italic]), (1:2, :note, 1), (4:3, :face, :blue)])
    @test sectionrows(s, "Styles") == [[1, 2, "hé", ":face", ":bold"], [4, 8, "world", ":face", "[:red, :italic]"], [1, 2, "hé", ":note", 1], [3, 2, "", ":face", ":blue"]]
    @test sectionrows(SubString(s, 5, 7), "Styles") == [[1, 3, "wor", ":face", "[:red, :italic]"]]
    m = Module(:StyledSections)
    Core.eval(m, :(s = $s))
    srv, ask, _ = asker(m)
    d = ask("describe", "s")
    @test d["plainfirst"] && d["sectionplain"] == "Styled" && d["editable"] && length(d["styles"]) == 2
    d = ask("describe", "s", "path" => [Dict("section" => "Raw text")])
    @test d["text"] == "hé world" && !haskey(d, "styles") && !d["editable"]
    ask("set_value", "s", "value" => "hé, world", "version" => VE.version_of(srv.tracker, "s"))
    @test ask("describe", "s", "path" => [Dict("section" => "Raw text")])["text"] == "hé, world"
    n = VE.MAX_STYLED_PARTS
    many = A("ab"^(n + 1), [(2i:2i, :face, :bold) for i in 1:n+1])
    @test length(VE.describe(many)["styles"]) == n && occursin("first $n styles", VE.describe(many)["note"])
end

@testset "editing the styling of a styled string" begin
    A, F = Base.AnnotatedString, VE.Face
    faces(s) = [String(s)[a.region] => a.value for a in Base.annotations(s) if a.label === :face]
    # Colors are read back in lower case.
    all_same(info, set) = Base.all(k == "foreground" ? info[k] == lowercase(v) : info[k] == v for (k, v) in set)
    step(text, from, to, set...) = Dict("text" => text, "from" => from, "to" => to, "set" => Dict(set...))
    # Characters outside the first plane, such as emoji, count as two. What isn't selected keeps its face.
    s = styled"a🏖 {bold:béd} {link={https://a.b}:{red:x}}"
    red = VE.restyle(s, [step(String(s), 4, 6, "foreground" => "red")])
    @test faces(red) == ["d" => :bold, "x" => :red, "bé" => F(foreground = :red, inherit = :bold)]
    @test String(red) == String(s) && count(a -> a.label === :link, Base.annotations(red)) == 1
    # Every attribute, and back to none.
    all = Dict("font" => "Arial", "height" => Dict("value" => 12, "unit" => "pt"), "weight" => "light", "slant" => "oblique", "foreground" => "#FF8800", "background" => "blue",
        "underline" => Dict("kind" => "curly", "color" => "red"), "strikethrough" => true, "inverse" => false, "inherit" => ["error", "bold"])
    text = A("abc")
    full = VE.restyle(text, [step("abc", 0, 3, all...)])
    @test faces(full) == ["abc" => F(font = "Arial", height = 120, weight = :light, slant = :oblique, foreground = 0x00ff8800, background = :blue,
        underline = (:red, :curly), strikethrough = true, inverse = false, inherit = [:error, :bold])]
    info = VE.face_info(full, 0, 3)
    @test all_same(info, all) && isempty(info["mixed"]) && info["inherited"] == Dict("weight" => "bold", "foreground" => "bright_red")
    @test isempty(faces(VE.restyle(full, [step("abc", 0, 3, (k => nothing for k in keys(all))...)])))
    for (v, want) in (Dict("kind" => "straight", "color" => nothing) => true, Dict("kind" => "straight", "color" => "red") => VE.SimpleColor(:red), Dict("kind" => "double") => (nothing, :double), false => false)
        @test only(faces(VE.restyle(text, [step("abc", 0, 3, "underline" => v)])))[2].underline == want
    end
    @test faces(VE.restyle(text, [step("abc", 1, 2, "inherit" => ["bold"])])) == ["b" => :bold]
    # A relative height replaces the one that was there.
    twice = step("abc", 0, 3, "height" => Dict("value" => 1.5, "unit" => "x"))
    @test only(faces(VE.restyle(text, [twice, twice])))[2].height === 1.5
    # What isn't the same in the whole part.
    @test VE.face_info(s, 0, 6)["mixed"] == ["inherit"] && VE.face_info(A(""), 0, 0)["mixed"] == []
    for bad in ("weight" => "heavy", "height" => Dict("value" => -1, "unit" => "x"), "height" => 2, "foreground" => "#12", "underline" => Dict("kind" => "wavy"), "inverse" => 1, "size" => 1, "font" => " ")
        @test_throws VE.EditError VE.restyle(text, [step("abc", 0, 3, bad)])
    end
    @test_throws "isn't a face" VE.restyle(A("abc", [(1:3, :face, 1)]), [step("abc", 0, 3, "weight" => "bold")])
    @test VE.restyle("abc", []) == "abc"
    @test_throws VE.EditError VE.restyle("abc", [twice])

    # However faces overlap, changing one attribute leaves the look of the others.
    look(s) = [VE._with(VE.StyledStrings.getface(s, i), :inherit => Symbol[]) for i in eachindex(String(s))]
    pool = Any[:bold, :red, :log_error, :highlight, :nosuchface, F(height = 1.5), F(height = 150), F(foreground = :blue, inherit = :error), [:red, F(height = 2.0, underline = true)]]
    text = "aé🏖bcd"
    starts = collect(eachindex(text))
    rng = Random.Xoshiro(1)
    @test Base.all(1:300) do _
        s = A(text, [(i = rand(rng, 1:6); (starts[i]:starts[rand(rng, i:6)], :face, rand(rng, pool))) for _ in 1:4])
        from = rand(rng, 1:6)
        chars = from:rand(rng, from:6)
        changed = A(text, VE._set_faces(Base.annotations(s), text, chars, Dict("strikethrough" => true)))
        look(changed) == [i in chars ? VE._with(f, :strikethrough => true) : f for (i, f) in enumerate(look(s))]
    end

    m = Module(:EditFaces)
    Core.eval(m, quote
        mutable struct Label
            text::Any
        end
        s = $(A("one two"))
        part = SubString($(styled"{red:one} two"), 1, 5)
        l = Label($(A("one")))
        plain = "one"
    end)
    srv, ask, _ = asker(m)
    version(name) = "version" => VE.version_of(srv.tracker, name)
    @test "error" in ask("describe", "s")["facenames"] && !haskey(ask("describe", "plain"), "facenames")
    # Text typed after a change moves it along.
    styling = "styling" => [step("one two", 4, 7, "weight" => "bold")]
    d = ask("restyle", "s", "value" => "one, two", "from" => 5, "to" => 8, version("s"), styling)
    @test only(d["styles"]) == Dict("from" => 5, "to" => 8, "weight" => 700) && d["face"]["weight"] == "bold" && isempty(faces(m.s))
    ask("set_value", "s", "value" => "one, two", version("s"), styling)
    @test faces(m.s) == ["two" => F(weight = :bold)] && m.s == A("one, two", Base.annotations(m.s))
    ask("set_value", "part", "value" => "one t", version("part"), "styling" => [step("one t", 4, 5, "slant" => "italic")])
    @test m.part isa SubString{A{String}} && faces(A(m.part)) == ["one" => :red, "t" => F(slant = :italic)]
    field = "path" => [Dict("f" => 1)]
    ask("set_field", "l", field, "value" => "one", "old" => "one", version("l"), "styling" => [step("one", 0, 3, "inverse" => true)])
    @test faces(m.l.text) == ["one" => F(inverse = true)]
    @test_throws VE.EditError ask("restyle", "plain", "value" => "one", "from" => 0, "to" => 3, version("plain"))
    @test_throws "changed since" ask("restyle", "s", "value" => "one", "from" => 0, "to" => 3, "version" => -1)
end

@testset "regressions" begin
    x = [0.0, 1.0, 2.0, 3.0, 4.0, 5.0]
    y = 1 .+ 2x .+ [0.1, -0.1, 0.2, -0.2, 0.1, -0.1]
    model = GLM.lm(GLM.@formula(y ~ x), (; x, y))
    for m in (model, GLM.lm([ones(6) x], y))
        @test sectionnames(m) == ["Coefficients", "Fit", "Observations"]
        rows = sectionrows(m, "Coefficients")
        @test [r[2] for r in rows] ≈ GLM.coef(m) && length(rows[1]) == 7
        fit = Dict(sectionrows(m, "Fit"))
        @test fit["Observations"] == 6 && fit["R²"] ≈ GLM.r2(m) && fit["AIC"] ≈ GLM.aic(m)
        @test all(r -> r[1] ≈ r[2] + r[3], sectionrows(m, "Observations"))
    end
    @test [r[1] for r in sectionrows(model, "Coefficients")] == ["(Intercept)", "x"]
    # It has no R² or residuals.
    d = VE.describe(GLM.coeftable(model))                   # its rows can be read again
    @test d["kind"] == "table" && d["nrows"] == 2 && !haskey(d, "readsonce")
    m = GLM.glm([ones(6) x], [0, 0, 1, 0, 1, 1], GLM.Binomial())
    @test sectionnames(m) == ["Coefficients", "Fit", "Observations"] && !haskey(Dict(sectionrows(m, "Fit")), "R²")

    g = repeat(["a", "b", "c", "d"], 15)
    h = repeat(["u", "v", "w"]; inner = 20)
    x = [sin(7i) for i in 1:60]
    y = [2x[i] + Dict("a" => -1, "b" => 0.5, "c" => 1, "d" => -0.5)[g[i]] * (1 + x[i]) + Dict("u" => 1, "v" => 0, "w" => -1)[h[i]] + cos(13i) for i in 1:60]
    m = MixedModels.fit(MixedModels.MixedModel, MixedModels.@formula(y ~ 1 + x + (1 + x | g) + (1 | h)), (; x, y, g, h); progress = false)
    # MixedModels.jl prints an error when asked for the R² of one.
    names = @test_logs sectionnames(m)
    @test names[1:4] == ["Coefficients", "Fit", "Observations", "Variance components"] && Set(names[5:end]) == Set(["Random effects: g", "Random effects: h"])
    rows = sectionrows(m, "Variance components")
    @test length(rows) == 4 && rows[end][1] == "Residual" && all(r -> r[3] ≈ r[4]^2, rows) && rows[end][4] ≈ MixedModels.sdest(m)
    vc = MixedModels.VarCorr(m).σρ
    @test Dict((r[1], r[2]) => r[5] for r in rows)[("g", "x")] == string(round(vc.g.ρ[1]; digits = 2))
    @test length(sectionrows(m, "Random effects: g")) == 4 && length(sectionrows(m, "Random effects: h")) == 3
end

# Names for the states of a differential equation, with one more variable that follows from them, as ModelingToolkit.jl has.
struct NamesWithSum
    cache::SciMLBase.SymbolicIndexingInterface.SymbolCache
end
SciMLBase.SymbolicIndexingInterface.symbolic_container(x::NamesWithSum) = x.cache
SciMLBase.SymbolicIndexingInterface.all_variable_symbols(::NamesWithSum) = [:a, :b, :c, :(a + b)]

@testset "SciML" begin
    solve(prob; kwargs...) = SciMLBase.solve(prob, OrdinaryDiffEqTsit5.Tsit5(); kwargs...)
    columns(x) = string.(VE.Tables.columnnames(VE.tablecolumns(x)))
    column(x, name) = VE.Tables.getcolumn(VE.tablecolumns(x), Symbol(name))
    svg(x) = String(first(VE.draw(sectionvalue(x, "Plot").value)))
    decay = SciMLBase.ODEProblem((u, p, t) -> p .* u, [1.0, 2.0], (0.0, 1.0), [-1.0, -2.0]; abstol = 1e-8)

    @testset "solutions" begin
        @test VE.preview(decay) == "2 states, t = 0.0 to 1.0" && sectionnames(decay) == ["Initial values", "Parameters", "Options"]
        @test sectionvalue(decay, "Initial values") == [1.0, 2.0] && sectionrows(decay, "Options")[end] == ["abstol", 1e-8]
        sol = solve(decay; saveat = 0.25)
        @test VE.preview(sol) == "2 states, 5 times, t = 0.0 to 1.0, Success"
        @test sectionnames(sol) == ["Solution", "Plot", "Parameters", "Statistics"]
        s = sectionvalue(sol, "Solution")
        @test columns(s) == ["t", "u[1]", "u[2]"] && column(s, "t") == 0:0.25:1 && column(s, "u[2]") == sol[2, :]
        @test sectionvalue(sol, "Parameters") == [-1.0, -2.0]
        stats = Dict(sectionrows(sol, "Statistics"))
        @test stats["Return code"] == "Success" && stats["Algorithm"] == "Tsit5" && stats["Saved times"] == 5 && stats["Accepted steps"] == sol.stats.naccept
        @test occursin(">u[1]<", svg(sol)) && !occursin(r"NaN|Inf", svg(sol))

        # Parameters that are functions aren't called, and there can be none.
        f = SciMLBase.ODEProblem((u, p, t) -> p(u), 1.0, (0.0, 1.0), () -> error("called"))
        @test sectionvalue(f, "Parameters") === f.p
        sol = solve(SciMLBase.ODEProblem((u, p, t) -> -u, 1.0, (0.0, 1.0)))
        @test columns(sectionvalue(sol, "Solution")) == ["t", "u"] && !("Parameters" in sectionnames(sol)) && occursin(">u over t<", svg(sol))
        # Nothing was saved in between, or at all.
        @test "Plot" in sectionnames(solve(decay; save_everystep = false))
        none = solve(decay; save_everystep = false, save_start = false, save_end = false)
        @test VE.preview(none) isa String && all(n -> sectionvalue(none, n) !== nothing, sectionnames(none))

        # Matrices, and more states than a table has columns for.
        zero_growth(u, p, t) = zero(u)
        sol = solve(SciMLBase.ODEProblem(zero_growth, [1.0 2.0; 3.0 4.0], (0.0, 1.0)))
        @test VE.preview(sol) == "2×2 states, $(length(sol.t)) times, t = 0.0 to 1.0, Success"
        @test columns(sectionvalue(sol, "Solution")) == ["t", "u[1,1]", "u[2,1]", "u[1,2]", "u[2,2]"]
        sol = solve(SciMLBase.ODEProblem(zero_growth, reshape(1.0:100.0, 10, 10) |> collect, (0.0, 1.0)))
        s = sectionvalue(sol, "Solution")
        @test VE.viewkind(s) === :grid && size(s) == (length(sol.t), 100) && s[1, 12] == 12 && !("Plot" in sectionnames(sol))
        labels = VE.slice_labels(s, 0, 1, 10, 12)
        @test labels["rowkeys"] == ["0.0"] && labels["colkeys"] == ["u[1,2]", "u[2,2]"]
    end

    @testset "names" begin
        names = NamesWithSum(SciMLBase.SymbolicIndexingInterface.SymbolCache([:a, :b, :c], [:k, :birth, :death], :time))
        prob = SciMLBase.ODEProblem(SciMLBase.ODEFunction((u, p, t) -> p[1] .* u; sys = names), [1.0, 2.0, 3.0], (0.0, 1.0), [0.5, 6.0, 7.0])
        @test sectionrows(prob, "Initial values") == [["a", 1], ["b", 2], ["c", 3]] && sectionrows(prob, "Parameters") == [["k", 0.5], ["birth", 6], ["death", 7]]
        sol = solve(prob)
        @test columns(sectionvalue(sol, "Solution")) == ["time", "a", "b", "c"]
        s = sectionvalue(sol, "Observed")
        @test columns(s) == ["time", "a + b"] && column(s, "a + b") ≈ sol[1, :] + sol[2, :]
        # Each keeps its name when only some are saved. SciMLBase stores a single index in another way.
        first_value = Dict("a" => 1.0, "b" => 2.0, "c" => 3.0)
        for (idxs, saved) in ([3, 1] => ["c", "a"], [2] => ["b"], 1 => ["a"], 2 => ["b"], [:b] => ["b"], :b => ["b"], :c => ["c"])
            s = sectionvalue(solve(prob; save_idxs = idxs), "Solution")
            @test columns(s)[2:end] == saved && all(n -> column(s, n)[1] == first_value[n], saved)
        end
        x = SciMLBase.init(prob, OrdinaryDiffEqTsit5.Tsit5())
        SciMLBase.step!(x)
        @test startswith(VE.preview(x), "3 states, at t = ") && [r[1] for r in sectionrows(x, "State")] == ["a", "b", "c"]
        @test length(sectionrows(x, "Solution so far")) == 2 && Dict(sectionrows(x, "Statistics"))["Time"] == x.t
        # Names of the state itself.
        sol = solve(SciMLBase.ODEProblem((u, p, t) -> -u, ComponentArrays.ComponentArray(x = 1.0, v = [2.0, 3.0]), (0.0, 1.0)))
        @test columns(sectionvalue(sol, "Solution")) == ["t", "x", "v[1]", "v[2]"]
    end

    @testset "changing number of states" begin
        grow = SciMLBase.DiscreteCallback((u, t, x) -> t == 0.5, x -> (resize!(x, 2); x.u[2] = 7.0))
        sol = solve(SciMLBase.ODEProblem((du, u, p, t) -> (du .= 0), [1.0], (0.0, 1.0)); callback = grow, tstops = [0.5])
        late = column(sectionvalue(sol, "Solution"), "u[2]")
        @test ismissing(first(late)) && last(late) == 7
        @test !occursin(r"NaN|Inf", svg(sol))
    end

    @testset "ensembles" begin
        ens = SciMLBase.EnsembleProblem(decay; prob_func = (p, c) -> SciMLBase.remake(p; p = [10.0 * c.sim_id, 1.0]))
        @test VE.preview(ens) == "ensemble of: 2 states, t = 0.0 to 1.0" && sectionnames(ens) == sectionnames(decay)
        sim = SciMLBase.solve(ens, OrdinaryDiffEqTsit5.Tsit5(), SciMLBase.EnsembleSerial(); trajectories = 3)
        @test !allequal(length(s.t) for s in sim.u)       # as an array it would have zeros in place of the missing times
        @test VE.viewkind(sim) === :tree && VE.sizestring(sim) == "3 trajectories" && VE.preview(sim) == "3 trajectories, all successful"
        t = sectionvalue(sim, "Trajectories")
        @test columns(t) == ["trajectory", "status", "times", "end", "u[1]", "u[2]", "solution"]
        @test column(t, "times") == [length(s.t) for s in sim.u] && column(t, "u[1]") == [s.u[end][1] for s in sim.u]
        @test startswith(sectionrows(sim, "Trajectories")[1][end], "2 states, ")
        m = Module(:EnsembleTest)
        Core.eval(m, :(sim = $sim))
        srv, ask, edit = asker(m)
        d = ask("describe", "sim", "path" => Any[Dict("section" => "Trajectories"), Dict("t" => [2, 7])])
        @test d["kind"] == "grid" && d["size"] == VE.sizestring(sim.u[2]) && !d["editable"]
        summed = SciMLBase.EnsembleAnalysis.EnsembleSummary(sim, 0:0.5:1)
        @test VE.preview(summed) == "summary of 3 trajectories at 3 times" && sectionnames(summed)[1:2] == ["Mean", "Median"]
        @test columns(sectionvalue(summed, "Mean")) == ["t", "u[1]", "u[2]"] && column(sectionvalue(summed, "Mean"), "u[2]")[1] == 2
        reduced = SciMLBase.solve(SciMLBase.EnsembleProblem(decay; output_func = (s, c) -> (s.u[end][1], false)), OrdinaryDiffEqTsit5.Tsit5(), SciMLBase.EnsembleSerial(); trajectories = 2)
        @test sectionvalue(reduced, "Results") == reduced.u && VE.preview(reduced) == "2 trajectories"
    end

    @testset "without time" begin
        prob = SciMLBase.NonlinearProblem((u, p) -> u .^ 2 .- p, [1.0, 1.0], [4.0, 9.0])
        sol = SciMLBase.build_solution(prob, nothing, [2.0, 3.0], [0.0, 1e-9]; retcode = SciMLBase.ReturnCode.MaxIters, stats = SciMLBase.NLStats(5, 4, 0, 0, 6))
        @test VE.preview(sol) == "MaxIters: [2.0, 3.0]" && sectionnames(sol) == ["Solution", "Residual", "Parameters", "Statistics"]
        @test sectionvalue(sol, "Residual") == [0.0, 1e-9]
        @test sectionrows(sol, "Statistics") == [["Return code", "MaxIters"], ["Steps", 6], ["Function evaluations", 5], ["Jacobians", 4]]
        linear = SciMLBase.LinearProblem([2.0 0; 0 4], [1.0, 2.0])
        @test VE.preview(linear) == "2×2 linear system" && sectionnames(linear)[1:2] == ["A", "b"]
        sol = SciMLBase.build_linear_solution(nothing, [0.5, 0.5], nothing, nothing; retcode = SciMLBase.ReturnCode.Success, iters = 3)
        @test sectionnames(sol) == ["Solution", "Statistics"] && ["Iterations", 3] in sectionrows(sol, "Statistics")
    end
end

@testset "line plots" begin
    svg = repr(MIME"image/svg+xml"(), VE.Plot([1, 2], [1, 2], :curve; xlabel = "a < b & c", marks = ["x<y" => 1.5]))
    @test occursin("a &lt; b &amp; c", svg) && occursin("x&lt;y", svg) && !occursin("x<y", svg)
    svg(lines; kwargs...) = String(first(VE.draw(VE.LinePlot(lines; kwargs...))))
    # A gap where a value isn't finite, and names that would break the SVG.
    s = svg([("a<b", [1.0, 2, 3, 4, 5], [1.0, 2, NaN, -4, 5]), ("c", [1.0, 5], [0.0, 0])]; xlabel = "x & y")
    @test occursin("a&lt;b", s) && occursin("x &amp; y", s) && !occursin("NaN", s) && count("stroke-width=\"2\"", s) == 2
    @test count('M', match(r"<path d=\"([^\"]*)\" fill=\"none\" stroke=\"#257de0\"", s)[1]) == 2
    @test !occursin(r"NaN|Inf", svg([("a", [1.0, 1.0], [0.0, 0.0])]))
    @test_throws "nothing to plot" svg([("a", [1.0], [NaN])])
    # A long line is thinned out, but not its extremes and gaps.
    x = collect(1.0:100_000)
    y = sin.(x)
    y[777], y[55_555] = 50, NaN
    a, b = VE.thin_line(x, y)
    @test length(a) < 6000 && issorted(a) && maximum(filter(isfinite, b)) == 50 && any(isnan, b) && (first(a), last(a)) == (1, 100_000)
end

@testset "observables" begin
    x = Observables.Observable([1, 2, 3])
    doubled = map(v -> 2v, x)
    seen = Ref(0)
    count_calls(v) = (seen[] += 1)
    Observables.on(count_calls, x; priority = 10)
    Observables.on(println, doubled)
    Observables.onany((a, b) -> nothing, x, doubled)
    info = VE.listinfo(x)
    @test info["preview"] == "[1, 2, 3]" && info["size"] == "3" && info["type"] == "Observable{Vector{Int64}}"
    @test sectionnames(x) == ["Value", "Listeners"] && sectionnames(doubled) == ["Value", "Listeners", "Inputs"]
    @test sectionvalue(x, "Value") === x[] && sectionvalue(doubled, "Value") == [2, 4, 6]
    rows = sectionrows(x, "Listeners")
    @test [r[1:2] for r in rows] == [[10, "calls count_calls"], [0, "updates an Observable{Vector{Int64}}, now [2, 4, 6]"], [0, "calls an anonymous function"]]
    @test all(r -> occursin(r"^tests\.jl:\d+$", r[3]), rows)
    @test first(sectionrows(doubled, "Listeners"))[2] == "calls println"
    @test [r[1:2] for r in sectionrows(doubled, "Inputs")] == [["Observable{Vector{Int64}}", "[1, 2, 3]"]]
    @test seen[] == 0                                   # looking at it runs nothing

    # Without a value, with one of any type, and what isn't a function.
    unset = Observables.Observable{Vector{Int}}()
    @test VE.listinfo(unset)["preview"] == "#undef" && sectionnames(unset) == ["Listeners"] && isempty(sectionrows(unset, "Listeners"))
    @test VE.fingerprint(unset) == VE.fingerprint(unset)
    any_value = Observables.Observable{Any}(nothing)
    @test sectionvalue(any_value, "Value") === nothing && VE.preview(any_value) == "nothing"
    copy(any_value)
    @test sectionrows(any_value, "Listeners") == [[0, "updates an Observable{Any}, now nothing", ""]]
    @test sectionvalue(Observables.Observable{Any}(sin), "Value") === sin

    # A timed scan notices a new value, and the tabs then show it. Nothing inside can be edited.
    m = Module(:ObservableTest)
    Core.eval(m, :(x = $x; plain = (a = [1, 2],)))
    t = VE.Tracker(m; isidle = () -> true)
    srv = VE.ExplorerServer(nothing, 0, "", t, VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    t.onchange = (a, c, r, cmd) -> VE.on_tracker_change(srv, a, c, r, cmd)
    ask(type; more...) = VE.handle_message(srv, JSON.json(Dict("type" => type, "name" => "x", (String(k) => v for (k, v) in more)...)))
    VE.scan!(t; full = true)
    value = [Dict("section" => "Value")]
    d = ask("describe"; path = value)["data"]
    @test d["kind"] == "grid" && !d["editable"] && d["sections"] == ["Value", "Listeners"] && d["sectionplain"] == "Fields"
    @test isempty(VE.scan!(t).changed)
    x[] = [7, 8, 9, 10]
    @test only(VE.scan!(t).changed)["preview"] == "[7, 8, 9, 10]"
    @test ask("slice"; path = value, r0 = 0, r1 = 4, c0 = 0, c1 = 1)["data"]["rows"] == [[7], [8], [9], [10]]
    x[] = [7, 8, 9, 11]                                 # as many
    @test length(VE.scan!(t).changed) == 1
    field = [Dict("f" => findfirst(==(:val), fieldnames(typeof(x))))]
    for path in (value, field)
        @test !ask("describe"; path)["data"]["editable"]
        r = ask("set_cell"; path, row = 1, col = 0, old = 7, value = "0", version = VE.version_of(t, "x"))
        @test !r["ok"] && occursin("can't be edited", r["error"]) && x[][1] == 7
    end
    @test ask("describe"; name = "plain", path = [Dict("f" => 1)])["data"]["editable"]
end

@testset "graphs" begin
    g = Graphs.cycle_graph(5)
    @test VE.preview(g) == "undirected graph, 5 vertices, 5 edges" && VE.sizestring(g) == "5 vertices" && VE.viewkind(g) === :tree
    @test sectionnames(g) == ["Edges", "Vertices", "Adjacency matrix"]
    @test sectionrows(g, "Edges") == [[1, 2], [1, 5], [2, 3], [3, 4], [4, 5]]
    @test sectionrows(g, "Vertices") == [[v, 2] for v in 1:5]
    @test sectionvalue(g, "Adjacency matrix") == Graphs.adjacency_matrix(g)
    g = Graphs.path_digraph(2)
    @test VE.preview(g) == "directed graph, 2 vertices, 1 edge" && sectionrows(g, "Vertices") == [[1, 0, 1], [2, 1, 0]]
    @test isempty(sectionrows(Graphs.SimpleGraph(3), "Edges"))
end

@testset "optimization models" begin
    columns(x, name) = collect(VE.Tables.columnnames(VE.tablecolumns(sectionvalue(x, name))))
    column(x, name, col) = collect(VE.Tables.getcolumn(VE.tablecolumns(sectionvalue(x, name)), col))
    solver() = (m = JuMP.Model(HiGHS.Optimizer); JuMP.set_silent(m); m)
    m = solver()
    JuMP.@variable(m, 0 <= x <= 4)
    JuMP.@variable(m, y == 2)
    JuMP.@variable(m, z >= 0)
    JuMP.@variable(m)
    JuMP.@constraint(m, total, x + y + z <= 5)
    JuMP.@constraint(m, x - z >= -1)
    JuMP.@objective(m, Max, 3x + 2z)

    @test sectionnames(m) == ["Solution", "Variables", "Constraints"] && VE.viewkind(m) === :tree
    @test VE.preview(m) == "4 variables, 2 constraints, OPTIMIZE_NOT_CALLED" && VE.sizestring(m) == "4 variables"
    # Before it is solved there are no results, and JuMP has nothing to warn about.
    s = @test_logs Dict(sectionrows(m, "Solution"))
    @test s["Status"] == "OPTIMIZE_NOT_CALLED" && s["Solver"] == "HiGHS" && !haskey(s, "Objective value") && !haskey(s, "Solve time (s)")
    @test columns(m, "Variables") == [:name, :lower, :upper, :fixed, :kind] && columns(m, "Constraints") == [:name, :constraint]
    @test sectionrows(m, "Variables")[1:3] == [["x", 0, 4, false, "continuous"], ["y", 2, 2, true, "continuous"], ["z", 0, "missing", false, "continuous"]]
    @test column(m, "Variables", :name)[4] == "_[4]"
    # JuMP writes `<=` rather than `≤` on Windows.
    @test Dict(sectionrows(m, "Constraints"))["total"] in ("x + y + z ≤ 5", "x + y + z <= 5") && any(startswith("x - z"), column(m, "Constraints", :constraint))

    JuMP.optimize!(m)
    @test endswith(VE.preview(m), ", OPTIMAL")
    s = Dict(sectionrows(m, "Solution"))
    @test s["Objective value"] ≈ 9 && s["Sense"] == "MAX_SENSE" && s["Objective"] == "3 x + 2 z" && s["Solve time (s)"] isa Real
    @test column(m, "Variables", :value)[1:3] ≈ [3, 2, 0] && column(m, "Variables", :reduced_cost)[1:3] ≈ [0, -3, -1]
    i = findfirst(==("total"), column(m, "Constraints", :name))
    @test column(m, "Constraints", :value)[i] ≈ 5 && column(m, "Constraints", :dual)[i] ≈ -3
    @test VE.describe(sectionvalue(m, "Constraints"))["columns"][4]["numeric"]
    # A change makes the solution out of date.
    JuMP.set_upper_bound(x, 1)
    @test columns(m, "Variables") == [:name, :lower, :upper, :fixed, :kind] && !haskey(Dict(sectionrows(m, "Solution")), "Objective value")

    # An integer model has no duals.
    m = solver()
    JuMP.@variable(m, a, Bin)
    JuMP.@variable(m, 0 <= b <= 2.5, Int)
    JuMP.@constraint(m, a + b <= 10)
    JuMP.@objective(m, Max, a + b)
    JuMP.optimize!(m)
    @test columns(m, "Variables") == [:name, :value, :lower, :upper, :fixed, :kind] && columns(m, "Constraints") == [:name, :constraint, :value]
    @test column(m, "Variables", :value) ≈ [1, 2] && column(m, "Variables", :kind) == ["binary", "integer"]

    m = JuMP.Model()
    @test VE.preview(m) == "0 variables, 0 constraints, OPTIMIZE_NOT_CALLED"
    @test isempty(sectionrows(m, "Variables")) && isempty(sectionrows(m, "Constraints")) && !isempty(sectionrows(m, "Solution"))
    JuMP.@variable(m, p in JuMP.Parameter(3))
    JuMP.@variable(m, v[1:2])
    JuMP.@constraint(m, v in JuMP.SecondOrderCone())
    @test column(m, "Variables", :kind) == ["parameter", "continuous", "continuous"] && length(sectionrows(m, "Constraints")) == 1
    # What throws for one constraint isn't asked of others of its type.
    calls = Ref(0)
    @test all(ismissing, Base.get_extension(VE, :JuMPExt).each(_ -> (calls[] += 1; error()), [1, 2, 3], Int)) && calls[] == 1
end

@testset "containers of JuMP" begin
    C = JuMP.Containers
    code(x) = juliacode(VE.showas(x))
    data = reshape(collect(1.0:24.0), 2, 3, 4)
    x = C.DenseAxisArray(copy(data), ["x", "y"], 5:7, [:p, :q, :r, :s]; names = (:a, :b, Symbol("#3")))
    s = VE.showas(x)
    d = VE.describe(s)
    @test d["kind"] == "grid" && d["dimnames"] == ["a", "b", nothing] && d["type"] == "DenseAxisArray{Float64, 3}" && d["size"] == "2×3×4"
    @test d["dimkeys"] == [["x", "y"], ["5", "6", "7"], [":p", ":q", ":r", ":s"]] && d["firsts"] == [1, 1, 1]
    slice = VE.array_slice(s, [2, 1, 3], 3, 2)               # transposed
    @test VE.grid_slice(slice, 0, 9, 0, 9) == [[data[2, j, k] for j in 1:3] for k in 1:4]
    @test VE.slice_labels(slice, 1, 3, 2, 9) == Dict("rowkeys" => [":q", ":r"], "colkeys" => ["7"])
    @test VE.set_cell!(slice, 4, 1, "-1") == -1 && x["y", 6, :s] == -1
    @test VE.table_slice(VE.tablecolumns(VE.tableview(s)), 1, 2, 0, 9) == [["y", 5, ":p", 2]]
    using_jump = Module(:UsingJuMP)
    Core.eval(using_jump, :(using JuMP))
    back = Core.eval(using_jump, Meta.parse(code(x)))
    @test back == x && back.names == x.names && axes(back) == axes(x)
    @test Core.eval(using_jump, Meta.parse(juliacode(slice))).data == slice

    model = JuMP.Model()
    JuMP.@variable(model, v[["a", "b"]])
    JuMP.@variable(model, w[i = 1:3, j = 1:3; i < j])
    @test VE.listinfo(v)["preview"] == "JuMP.VariableRef[v[a], v[b]]" || VE.listinfo(v)["preview"] == "VariableRef[v[a], v[b]]"
    @test VE.grid_slice(VE.showas(v), 0, 9, 0, 1) == [["v[a]"], ["v[b]"]]
    i = VE.listinfo(w)
    @test i["kind"] == "table" && i["size"] == "3 entries" && i["type"] == "SparseAxisArray{$(VE.typestring(v["a"])), 2}"
    t = VE.showas(w)
    @test VE.table_slice(VE.tablecolumns(t), 0, 9, 0, 9) == [[1, 2, "w[1,2]"], [1, 3, "w[1,3]"], [2, 3, "w[2,3]"]]
    @test VE.Tables.columnnames(VE.tablecolumns(t)) == [:i, :j, :value]
    e = C.SparseAxisArray(Dict{Tuple{Int},Float64}())
    @test VE.describe(VE.showas(e))["nrows"] == 0 && VE.Tables.columnnames(VE.tablecolumns(VE.showas(e))) == [:dim_1, :value]

    # Through the server. A cell of a dense one can be edited, but not one of a table made for us.
    m = Module(:ContainerTest)
    Core.eval(m, :(x = $x; w = $w; model = $model))
    srv, ask, edit = asker(m)
    @test ask("describe", "x")["editable"] && !ask("describe", "w")["editable"]
    r = ask("slice", "x", "path" => [Dict("s" => [1, 1, 2], "r" => 1, "c" => 2)])
    @test r["rows"] == [[7, 9, 11], [8, 10, 12]] && r["rowkeys"] == ["x", "y"] && r["at"][3] == ":q"
    @test ask("slice", "w")["rows"][1] == [1, 2, "w[1,2]"]
    @test ask("describe", "model", "path" => [Dict("section" => "Variables")])["nrows"] == 5
end

@testset "factorizations" begin
    L = LinearAlgebra
    I = L.I
    part(F, name) = sectionvalue(F, name)
    A = [4.0 1 2; 1 5 3; 2 3 6]
    B = [2.0 0 1; 0 3 0; 1 0 4]
    N = [1.0 2 0; 3 1 5; 0 2 7]
    tall = [1.0 2; 3 4; 5 7]
    all_shown(F) = (@test VE.viewkind(F) === :tree; foreach(n -> (@test part(F, n) isa Union{AbstractArray,NamedTuple}), sectionnames(F)))

    F = L.lu(N)
    @test sectionnames(F) == ["L", "U", "Row order"] && part(F, "L") * part(F, "U") ≈ N[part(F, "Row order"), :]
    @test VE.preview(F) == "LU of a 3×3 matrix" && VE.sizestring(F) == "3×3"
    @test VE.preview(L.lu(zeros(2, 2); check = false)) == "LU of a 2×2 matrix (failed)"
    T = L.Tridiagonal([1.0, 1], [4.0, 5, 6], [1.0, 1])
    F = L.lu(T)
    @test part(F, "L") * part(F, "U") ≈ T[part(F, "Row order"), :]

    for F in (L.qr(tall), L.qr(big.(tall)))
        @test sectionnames(F) == ["Q", "R"] && size(part(F, "Q")) == (3, 2) && part(F, "Q") * part(F, "R") ≈ tall
        @test VE.preview(F) == "QR of a 3×2 matrix" && VE.sizestring(F) == "3×2"
    end
    F = L.qr(tall, L.ColumnNorm())
    @test part(F, "Q") * part(F, "R") ≈ tall[:, part(F, "Column order")] && VE.preview(F) == "Pivoted QR of a 3×2 matrix"
    F = L.lq(tall')
    @test part(F, "L") * part(F, "Q") ≈ tall' && VE.preview(F) == "LQ of a 2×3 matrix"
    Q = L.qr(tall).Q
    @test part(Q, "Matrix")' * part(Q, "Matrix") ≈ I && VE.preview(Q) == "3×3 Q of a factorization" && VE.sizestring(Q) == "3×3"

    F = L.cholesky(A)
    @test sectionnames(F) == ["U"] && part(F, "U")' * part(F, "U") ≈ A && VE.preview(F) == "Cholesky of a 3×3 matrix"
    F = L.cholesky(L.Symmetric(A, :L))
    @test sectionnames(F) == ["L"] && part(F, "L") * part(F, "L")' ≈ A
    @test VE.preview(L.cholesky(-A; check = false)) == "Cholesky of a 3×3 matrix (failed)"
    F = L.cholesky(A, L.RowMaximum())
    p = part(F, "Order")
    @test part(F, "U")' * part(F, "U") ≈ A[p, p] && VE.preview(F) == "Pivoted Cholesky of a 3×3 matrix, rank 3"
    for uplo in (:U, :L)
        F = L.bunchkaufman(L.Symmetric(A, uplo))
        M, p = part(F, string(uplo)), part(F, "Order")
        @test M * part(F, "D") * M' ≈ A[p, p] && VE.preview(F) == "Bunch-Kaufman of a 3×3 matrix"
    end
    T = L.SymTridiagonal([4.0, 5, 6], [1.0, 1])
    F = L.ldlt(T)
    @test part(F, "L") * part(F, "D") * part(F, "L")' ≈ T && VE.preview(F) == "LDLt of a 3×3 matrix"

    F = L.svd([3.0 0; 0 4; 0 0])
    @test sectionrows(F, "Singular values") == [[4.0, 0.64, 0.64], [3.0, 0.36, 1.0]]
    @test part(F, "U") * L.Diagonal(F.S) * part(F, "V")' ≈ [3.0 0; 0 4; 0 0]
    @test VE.preview(F) == "SVD of a 3×2 matrix, singular values [4.0, 3.0]" && VE.preview(L.svd(rand(20, 20))) == "SVD of a 20×20 matrix"
    @test isempty(part(L.svd(zeros(0, 0)), "Singular values").share)
    F = L.svd(A, B)
    @test part(F, "U") * part(F, "D1") * part(F, "R0") * part(F, "Q")' ≈ A && part(F, "V") * part(F, "D2") * part(F, "R0") * part(F, "Q")' ≈ B
    @test part(F, "Singular values") ≈ L.svdvals(A, B) && VE.preview(F) == "Generalized SVD of a 3×3 matrix"

    F = L.eigen(L.Diagonal([1.0, 2.0]))
    @test sectionnames(F) == ["Values", "Vectors"] && VE.preview(F) == "Eigen of a 2×2 matrix, values [1.0, 2.0]" && VE.sizestring(F) == "2×2"
    F = L.eigen(N, B)
    @test N * part(F, "Vectors") ≈ B * part(F, "Vectors") * L.Diagonal(part(F, "Values")) && startswith(VE.preview(F), "Generalized eigen of a 3×3 matrix, values [")
    F = L.schur(N)
    @test part(F, "Z") * part(F, "T") * part(F, "Z")' ≈ N && VE.preview(F) == "Schur of a 3×3 matrix"
    F = L.schur(N, B)
    @test part(F, "Q") * part(F, "S") * part(F, "Z")' ≈ N && part(F, "Q") * part(F, "T") * part(F, "Z")' ≈ B && VE.preview(F) == "Generalized Schur of a 3×3 matrix"
    F = L.hessenberg(N)
    @test sectionnames(F) == ["H", "Q"] && part(F, "Q") * part(F, "H") * part(F, "Q")' ≈ N && VE.preview(F) == "Hessenberg of a 3×3 matrix"
    F += 2I
    @test part(F, "Q") * (part(F, "H") + part(F, "Shift") * I) * part(F, "Q")' ≈ N + 2I

    # Sparse ones.
    F = L.lu(sparse(N))
    @test part(F, "L") * part(F, "U") ≈ (part(F, "Row scale") .* N)[part(F, "Row order"), part(F, "Column order")]
    @test VE.preview(F) == "Sparse LU of a 3×3 matrix" && VE.sizestring(F) == "3×3"
    # An arrow, whose rows are put in another order.
    arrow = [10.0 1 1 1; 1 5 0 0; 1 0 5 0; 1 0 0 5]
    F = L.cholesky(sparse(arrow))
    M, p = part(F, "L"), part(F, "Order")
    @test sectionnames(F) == ["L", "Order"] && M * M' ≈ arrow[p, p] && VE.preview(F) == "Sparse Cholesky of a 4×4 matrix" && VE.sizestring(F) == "4×4"
    @test VE.preview(L.cholesky(sparse(-arrow); check = false)) == "Sparse Cholesky of a 4×4 matrix (failed)"
    F = L.ldlt(sparse(arrow))
    M, p = part(F, "L"), part(F, "Order")
    @test L.diag(M) == ones(4) && M * part(F, "D") * M' ≈ arrow[p, p] && VE.preview(F) == "Sparse LDLt of a 4×4 matrix"
    F = L.qr(sparse(tall))
    @test part(F, "Q") * part(F, "R") ≈ tall[part(F, "Row order"), part(F, "Column order")] && VE.preview(F) == "Sparse QR of a 3×2 matrix, rank 2"
    huge = L.qr(sparse(1:10_000, 1:10_000, 1.0))
    @test size(part(huge, "R")) == (10_000, 10_000) && occursin("too big", try part(huge, "Q"); "" catch e; sprint(showerror, e) end)

    foreach(all_shown, (L.lu(N), L.svd(A), L.eigen(N), L.schur(N), L.lu(sparse(N)), L.cholesky(sparse(A))))

    m = Module(:FactorizationTest)
    Core.eval(m, :(F = $(L.lu(N)); S = $(L.cholesky(sparse(A)))))
    srv, ask, edit = asker(m)
    r = ask("describe", "F")
    @test r["kind"] == "tree" && r["sections"] == ["L", "U", "Row order"] && r["sectionplain"] == "Fields"
    @test ask("slice", "F", "path" => [Dict("section" => "Row order")])["rows"] == [[i] for i in L.lu(N).p]
    @test ask("describe", "S")["sections"] == ["L", "Order"]
end

@testset "collections of DataStructures.jl" begin
    D = DataStructures
    filled(x, vs) = foldl(push!, vs; init = x)
    # In the order that they would be taken out in.
    for (x, order) in ((D.Deque{Int}(), [3, 1, 2]), (D.Queue{Int}(), [3, 1, 2]), (D.Stack{Int}(), [2, 1, 3]), (D.CircularDeque{Int}(3), [3, 1, 2]),
            (D.MutableLinkedList{Int}(), [3, 1, 2]), (D.BinaryMinHeap{Int}(), [1, 2, 3]), (D.BinaryMaxHeap{Int}(), [3, 2, 1]),
            (D.MutableBinaryMinHeap{Int}(), [1, 2, 3]), (D.MutableBinaryMaxHeap{Int}(), [3, 2, 1]), (D.BinaryMinMaxHeap{Int}(), [1, 2, 3]))
        name = nameof(typeof(x))
        @test isempty(sectionvalue(x, "Contents")) && VE.preview(x) == "$name(Int64[])" && VE.sizestring(x) == "0 entries"
        foreach(v -> push!(x, v), [3, 1, 2])
        @test sectionnames(x) == ["Contents"] && VE.sizestring(x) == "3 entries"
        @test sectionvalue(x, "Contents") == order && VE.preview(x) == "$name($order)"
        @test length(x) == 3 && first(x isa D.BinaryMinMaxHeap ? minimum(x) : x) == order[1]        # nothing was taken out
    end
    @test VE.preview(filled(D.Deque{Int}(), 1:5000)) == "Deque([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, …])"
    @test VE.preview(D.BinaryMaxHeap(collect(1:5000))) == "BinaryHeap([5000, …])" && VE.preview(D.BinaryMinMaxHeap(collect(1:5000))) == "BinaryMinMaxHeap([1, …])"
    @test length(VE.preview(filled(D.Queue{String}(), fill("a"^500, 3)))) == VE.MAX_PREVIEW_CHARS

    d = D.SortedMultiDict("b" => 1, "a" => 2, "b" => 3)
    @test sectionrows(d, "Entries") == [["a", 2], ["b", 1], ["b", 3]] && VE.sizestring(d) == "3 entries"
    @test VE.preview(d) == "SortedMultiDict([\"a\"=>2, \"b\"=>1, \"b\"=>3])"
    a = D.counter(["a", "b", "b", "c", "b", "c"])
    @test sectionrows(a, "Counts") == [["b", 3], ["c", 2], ["a", 1]] && VE.section_info(a, VE.section_list(a))["sectionplain"] == "Entries"
    @test isempty(sectionrows(D.counter(Int), "Counts")) && isempty(sectionrows(D.SortedMultiDict{Int,Int}(), "Entries"))

    @test VE.preview(D.SortedSet([3, 1, 2])) == "SortedSet([1, 2, 3])" && VE.preview(D.SparseIntSet([5, 1])) == "SparseIntSet([5, 1])"
    s = D.DisjointSet(["a", "b", "c"])
    union!(s, "a", "b")
    @test VE.preview(s) == "DisjointSet([\"a\", \"b\", \"c\"]) in 2 groups" && VE.sizestring(s) == "3 entries"

    m = Module(:CollectionTest)
    Core.eval(m, :(h = $(D.BinaryMinHeap([3, 1, 2]))))
    srv, ask, edit = asker(m)
    r = ask("describe", "h")
    @test r["kind"] == "tree" && r["sections"] == ["Contents"] && r["sectionplain"] == "Fields"
    @test ask("slice", "h", "path" => [Dict("section" => "Contents")])["rows"] == [[1], [2], [3]]
end

@testset "channels" begin
    status(c) = Dict(sectionrows(c, "Status"))
    c = Channel{Int}(3)
    @test sectionnames(c) == ["Items", "Status"] && isempty(sectionvalue(c, "Items"))
    @test VE.preview(c) == "Int64[]" && VE.sizestring(c) == "0 of 3"
    foreach(v -> put!(c, v), [3, 1, 2])
    @test sectionvalue(c, "Items") == [3, 1, 2] && VE.preview(c) == "[3, 1, 2]" && VE.sizestring(c) == "3 of 3"
    mark = VE.fingerprint(c)
    @test mark == VE.fingerprint(c)
    putter = @async put!(c, 4)
    yield()
    @test VE.preview(c) == "[3, 1, 2], 1 task waiting to put" && VE.fingerprint(c) != mark
    s = status(c)
    @test s["State"] == "open" && s["Items"] == 3 && s["Capacity"] == 3 && s["Waiting to put"] == 1 && s["Waiting to take"] == 0
    @test [take!(c) for _ in 1:4] == [3, 1, 2, 4]                # nothing was taken out
    # An item replaced by another one, so that there are as many as before.
    put!(c, 5); mark = VE.fingerprint(c); take!(c); put!(c, 6)
    @test VE.fingerprint(c) != mark
    close(c)
    @test VE.preview(c) == "[6], closed" && status(c)["State"] == "closed" && !haskey(status(c), "Closed by")

    # Without a buffer there are no items.
    u = Channel{Int}(0)
    taker = @async take!(u)
    yield()
    @test sectionnames(u) == ["Status"] && VE.preview(u) == "unbuffered, 1 task waiting to take" && VE.sizestring(u) == ""
    put!(u, 1)
    waiter = @async wait(u)
    yield()
    @test status(u)["Waiting to take"] == 1 && status(u)["Capacity"] == 0
    close(u)

    failed = Channel{Int}(_ -> error("no more data"), 1)
    @test timedwait(() -> !isopen(failed), 10) === :ok && status(failed)["Closed by"] == "failed task: no more data"
    many = foldl(push!, 1:5000; init = Channel{Int}(Inf))
    @test VE.preview(many) == "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, …]" && VE.sizestring(many) == "5000 items" && status(many)["Capacity"] == "no limit"
    long = foldl(push!, fill("a"^500, 3); init = Channel{Any}(3))
    close(long)
    @test length(VE.preview(long)) <= VE.MAX_PREVIEW_CHARS && endswith(VE.preview(long), ", closed")

    # One that a task keeps locked doesn't block the list.
    held = Channel{Int}(1)
    release = Base.Event()
    holder = @async lock(() -> wait(release), held.cond_take)
    yield()
    @test VE.fingerprint(held) isa Tuple && @elapsed(VE.fingerprint(held)) < 0.5
    @test_throws "locked by a task" VE._items(held)
    notify(release); wait(holder)
    @test isempty(VE._items(held))

    m = Module(:ChannelTest)
    Core.eval(m, :(c = foldl(push!, [[1], [2]]; init = Channel{Vector{Int}}(4))))
    srv, ask, edit = asker(m)
    r = ask("describe", "c")
    @test r["kind"] == "tree" && r["sections"] == ["Items", "Status"] && r["sectionplain"] == "Fields"
    items = "path" => [Dict("section" => "Items")]
    @test ask("describe", "c", items)["nrows"] == 2 && !ask("describe", "c", items)["editable"]
    # A task changes it while no command runs.
    push!(m.c, [3])
    @test [i["size"] for i in VE.scan!(srv.tracker).changed] == ["3 of 4"]
end

@testset "Dictionaries.jl" begin
    D = Dictionaries
    labels(x) = [c["label"] => c["preview"] for c in VE.children(VE.showas(x))["children"]]
    d = D.Dictionary(["b", "a"], [1, 2])
    i = VE.listinfo(d)
    @test i["kind"] == "tree" && i["size"] == "2 entries" && i["preview"] == "{\"b\" = 1, \"a\" = 2}" && i["type"] == "Dictionary{String, Int64}"
    mapped(f, ds...) = D.MappedDictionary{String,Int,typeof(f),typeof(ds)}(f, ds)
    # The other kinds, and one after a deletion.
    e = D.Dictionary(["x", "b", "a"], [0, 1, 2])
    delete!(e, "x")
    for x in (d, e, D.ArrayDictionary(["b", "a"], [1, 2]), map(identity, d), view(e, D.Indices(["b", "a"])), mapped(+, d, D.Dictionary(["b", "a"], [0, 0])))
        @test labels(x) == ["\"b\"" => "1", "\"a\"" => "2"]
    end
    @test Set(labels(D.UnorderedDictionary(["b", "a"], [1, 2]))) == Set(labels(d))
    filtered = D.filterview(>(1), d)
    @test labels(filtered) == ["\"a\"" => "2"] && VE.listinfo(filtered)["size"] == ""
    @test labels(similar(d, String)) == ["\"b\"" => ":#undef", "\"a\"" => ":#undef"] || last.(labels(similar(d, String))) == fill("Symbol(\"#undef\")", 2)
    for x in (D.Indices([3, 1]), D.ArrayIndices([3, 1]), D.UnorderedIndices([3, 1]))
        @test VE.listinfo(x)["size"] == "2 entries" && Set(labels(x)) == Set(["∋" => "3", "∋" => "1"])
    end
    @test VE.listinfo(D.Dictionary{Int,Int}())["size"] == "0 entries" && isempty(labels(D.Indices{Int}()))
    @test VE.children(VE.showas(D.Dictionary(1:2500, 1:2500)), 1500)["from"] == 1000

    # Rows have their keys in the table.
    rows = D.Dictionary([:p, :q], [(key = 1, y = "s"), (key = 3, y = "t")])
    x = VE.showas(rows)
    @test VE.viewkind(x) === :tree && VE.section_info(x, VE.section_list(x))["sectionplain"] == "Entries"
    @test sectionrows(x, "Table") == [[":p", 1, "s"], [":q", 3, "t"]] && VE.Tables.columnnames(sectionvalue(x, "Table")) == [:key_1, :key, :y]
    @test isempty(sectionnames(VE.showas(d)))

    using_d = Module(:UsingDictionaries)
    Core.eval(using_d, :(using Dictionaries))
    nested = D.Dictionary([:a], [d])
    for x in (d, nested, rows, D.Indices(["u", "v"]), D.Dictionary{String,Int}())
        back = Core.eval(using_d, Meta.parse(juliacode(VE.showas(x))))
        @test isequal(back, x) && typeof(back) == typeof(x)
    end

    # Through the server, down to an array inside, which can be edited.
    m = Module(:DictionariesTest)
    v = [1.0, 2.0]
    Core.eval(m, :(d = $(D.Dictionary(["in"], [D.Dictionary([1], [v])]))))
    srv, ask, edit = asker(m)
    step(x) = ask("describe", "d", "path" => x)["children"][1]["step"]
    path = Any[step([])]
    push!(path, step(path))
    @test ask("describe", "d", "path" => path)["editable"]
    ask("set_cell", "d", "path" => path, "row" => 1, "col" => 0, "old" => 1.0, "value" => "5", "version" => VE.version_of(srv.tracker, "d"))
    @test v == [5, 2]
end

@testset "saving what is shown as something else" begin
    file = joinpath(mktempdir(), "shown.jld2")
    C = JuMP.Containers
    vars = [:dense => C.DenseAxisArray([1.0, 2.0], ["a", "b"]), :sparse => C.SparseAxisArray(Dict((1, 2) => 3.0)),
        :dict => Dictionaries.Dictionary(["a"], [1]), :indices => Dictionaries.Indices([3, 1])]
    @test isempty(VE.write_jld2(file, vars).skipped)
    # A dataset is saved as its contents.
    HDF5.h5open(joinpath(mktempdir(), "data.h5"), "w") do h
        h["m"], h["n"] = [1 2; 3 4], 5
        contents = joinpath(mktempdir(), "contents.jld2")
        @test isempty(VE.write_jld2(contents, [:m => h["m"], :n => h["n"]]).skipped)
        VE.JLD2.jldopen(io -> (@test io["m"] == [1 2; 3 4] && io["n"] == 5), contents)
    end
    VE.JLD2.jldopen(file) do io
        for (name, x) in vars
            @test typeof(io[String(name)]) == typeof(x) && (name in (:dict, :indices) ? isequal(io[String(name)], x) : io[String(name)] == x)
        end
    end
end

@testset "benchmarks" begin
    trial(times) = BenchmarkTools.Trial(BenchmarkTools.Parameters(; evals = 3), times, zero(times), 2048, 4)
    t = trial([2000.0, 1000.0, 3000.0])
    @test sectionnames(t) == ["Statistics", "Distribution", "Samples"] && VE.sizestring(t) == "3 samples"
    s = Dict(sectionrows(t, "Statistics"))
    @test s["Minimum time"] == "1.000 μs" && s["Memory"] == "2.00 KiB" && s["Allocations"] == "4" && s["Evaluations per sample"] == "3"
    @test sectionrows(t, "Samples") == [[2000, 0], [1000, 0], [3000, 0]]
    @test isempty(sectionnames(trial(Float64[]))) && Dict(sectionrows(trial([5.0]), "Statistics"))["Standard deviation"] == ""
    # The histogram has a bar for each bin with samples, and leaves out the slowest if they are far off.
    svg(t) = String(first(VE.draw(sectionvalue(t, "Distribution").value)))
    @test count("Z", svg(t)) == 3 && occursin(">Time (μs)<", svg(t)) && occursin("Median 2.000 μs", svg(t))
    @test occursin("Time (ms), without a sample of 1.000 s", svg(trial([1e6 .+ (1:99) .* 1e3; 1e9])))
    @test all(times -> !occursin(r"NaN|Inf", svg(trial(times))), ([5.0], [5.0, 5.0], [1.0, 2e9]))
    g = BenchmarkTools.BenchmarkGroup()
    @test isempty(sectionnames(g))
    g["sum"]["b"], g["sum"]["a"], g["c"] = t, trial([5.0]), BenchmarkTools.@benchmarkable(1 + 1)
    @test sectionrows(g, "Results") == [["sum / a", 5, 5, 2048, 4, 1], ["sum / b", 1000, 2000, 2048, 4, 3]]
end

@testset "distributions" begin
    D = Distributions
    for d in (D.Normal(3, 2), D.Cauchy(), D.Beta(0.5, 0.5), D.Exponential(), D.Uniform(0, 1e-9), D.truncated(D.Normal(), 0, 1), D.MixtureModel([D.Normal(), D.Normal(4, 1)]))
        @test sectionnames(d) == ["Density", "Statistics", "Quantiles"]
    end
    for d in (D.Poisson(3), D.Binomial(100_000, 0.5), D.Bernoulli(0.2), D.Dirac(2), D.DiscreteNonParametric([1.5, 3.0], [0.4, 0.6]), D.Categorical([0.2, 0.8]))
        @test sectionnames(d) == ["Probabilities", "Statistics", "Quantiles"]
    end
    d = D.Normal(3, 2)
    s = Dict(sectionrows(d, "Statistics"))
    @test s["Mean"] == 3 && s["Standard deviation"] == 2 && s["Maximum"] == "Inf"
    @test only(r[2] for r in sectionrows(d, "Quantiles") if r[1] == 0.5) ≈ 3
    # The plots have no coordinates that aren't numbers, and a bar for each value.
    svg(d, name) = String(first(VE.draw(sectionvalue(d, name).value)))
    for d in (D.Normal(3, 2), D.Beta(0.5, 0.5), D.Uniform(0, 1e-9))
        @test !occursin(r"NaN|Inf", svg(d, "Density")) && endswith(svg(d, "Density"), "</svg>")
    end
    @test count("V", svg(D.DiscreteNonParametric([1.5, 3.0], [0.4, 0.6]), "Probabilities")) == 2
    @test count("V", svg(D.Binomial(100_000, 0.5), "Probabilities")) <= 300
    d = D.MvNormal([1.0, 2.0], [2.0 0.5; 0.5 1.0])
    @test sectionnames(d) == ["Mean", "Covariance"] && sectionvalue(d, "Covariance") == [2.0 0.5; 0.5 1.0]
end

@testset "categories" begin
    c = CategoricalArrays.categorical(["low", "high", missing, "low"]; levels = ["low", "mid", "high"], ordered = true)
    @test VE.preview(c) == "Union{Missing, String}[\"low\", \"high\", missing, \"low\"]"
    @test VE.cellvalue(c[1]) == "low" && VE.describe(c)["choices"] == ["low", "mid", "high", "missing"]
    s = VE.column_summary(c)
    @test s["levels"] == ["low", "mid", "high"] && s["nlevels"] == 3 && s["top"][1] == Dict("value" => "low", "count" => 2)
    @test !haskey(VE.column_summary(["a"]), "levels") && !haskey(VE.describe(["a"]), "choices")
    many = CategoricalArrays.categorical(1:2000)
    @test !haskey(VE.describe(many), "choices") && VE.set_cell!(many, 1, 0, "7") == 7      # typed instead
    using_ca = Module(:UsingCategories)
    Core.eval(using_ca, :(using CategoricalArrays))
    back = Core.eval(using_ca, Meta.parse(juliacode(c)))
    @test isequal(back, c) && CategoricalArrays.levels(back) == CategoricalArrays.levels(c) && CategoricalArrays.isordered(back)

    m = Module(:CategoryTest)
    Core.eval(m, :(t = (c = $c, n = [1, 2, 3, 4])))
    srv, ask, edit = asker(m)
    @test ask("describe", "t")["columns"][1]["choices"] == ["low", "mid", "high", "missing"]
    by_c = "sort" => [Dict("col" => 0, "desc" => false)]
    @test ask("slice", "t", by_c)["index"] == [1, 4, 2, 3]                 # by level, not by letter
    @test ask("slice", "t", "filter" => [Dict("col" => 0, "model" => Dict("filterType" => "text", "type" => "equals", "filter" => "high"))])["index"] == [2]
    @test edit("t", 1, 0, "low", "mid")["value"] == "mid" && c[1] == "mid"
    @test edit("t", 1, 0, "mid", "missing")["value"] == "missing" && c[1] === missing
    @test edit("t", 1, 0, "missing", "mid")["value"] == "mid" && c[1] == "mid"
    @test_throws "isn't one of the values" edit("t", 1, 0, "mid", "other")
    @test CategoricalArrays.levels(c) == ["low", "mid", "high"]
    layout = Dict("rows" => [Dict("col" => "c")], "values" => [Dict("col" => "n", "agg" => "sum")])
    @test ask("slice", "t", "path" => [Dict("p" => layout)])["rows"][1:2] == [["low", 4], ["mid", 1]]
end

@testset "constants and declared types" begin
    m = Module(:DeclaredTest)
    Core.eval(m, quote
        @enum Color red green
        const c = 1
        n::Int = 2
        r::Real = 1
        o::Union{Missing,Int} = 1
        s::String = "a"
        e::Union{Missing,Color} = red
        x = 1
    end)
    srv, ask, _ = asker(m)
    declared() = Dict(i["name"] => i["declared"] for i in VE.snapshot(srv.tracker))
    @test declared() == Dict("c" => "const", "n" => "::Int64", "r" => "::Real", "o" => "::Union{Missing, Int64}", "s" => "::String",
        "e" => ask("describe", "e")["declared"], "x" => "")
    @test ask("describe", "c")["declared"] == "const" && ask("describe", "n")["declared"] == "::Int64"
    value(name) = Base.invokelatest(getglobal, m, Symbol(name))
    set(name, text) = (ask("set_value", name, "value" => text, "version" => VE.version_of(srv.tracker, name)); value(name))
    @test_throws "`2.5` can't be converted to Int64. `n` is declared as `n::Int64`." set("n", "2.5")
    @test_throws "`n` is declared as `n::Int64`" set("n", "abc")
    @test value("n") === 2 && set("n", "3") === 3 && set("n", "4.0") === 4
    @test set("r", "2.5") === 2.5 && set("r", "7") === 7.0
    @test_throws "`r` is declared as `r::Real`" set("r", "\"a\"")
    @test set("o", "missing") === missing && set("o", "5") === 5
    @test set("s", "2") == "2" && set("x", "2.5") === 2.5
    @test last(ask("describe", "e")["choices"]) == "missing" && set("e", "missing") === missing && set("e", "green") === value("green")
    # The same value, declared anew.
    VE.scan!(srv.tracker; full = true)
    old = value("x")
    Base.delete_binding(m, :x)
    Core.eval(m, :(const x = $old))
    @test [i["name"] for i in VE.scan!(srv.tracker; full = true).changed] == ["x"] && declared()["x"] == "const"
end

@testset "enums" begin
    m = Module(:EnumTest)
    Core.eval(m, quote
        @enum Color red = 5 green = 1 blue
        mutable struct Pen
            color::Color
            maybe::Union{Nothing,Missing,Color}
            any::Any
        end
        c = red
        v = [red, green]
        o = Union{Missing,Nothing,Color}[red, missing, nothing]
        a = Any[red, 1]
        t = (c = [red, blue], n = [1, 2])
        p = Pen(red, nothing, blue)
        const K = red
    end)
    srv, ask, edit = asker(m)
    text(x) = VE._celltext(x)
    all = text.([m.green, m.blue, m.red])                 # as they are sorted
    @test ask("describe", "v")["choices"] == all == ask("describe", "t")["columns"][1]["choices"]
    @test ask("describe", "o")["choices"] == [all; "missing"; "nothing"]
    @test !haskey(ask("describe", "a"), "choices")
    @test edit("v", 1, 0, text(m.red), text(m.blue))["value"] == text(m.blue) && m.v == [m.blue, m.green]
    @test edit("v", 1, 0, text(m.blue), text(m.red))["value"] == text(m.red) && m.v[1] === m.red
    @test_throws "isn't one of the values" edit("v", 1, 0, text(m.red), "2")
    edit("t", 2, 0, text(m.blue), "green")                # the bare name is fine too
    @test m.t.c == [m.red, m.green]
    edit("o", 1, 0, text(m.red), "nothing"); edit("o", 2, 0, "missing", text(m.red)); edit("o", 3, 0, "nothing", "missing")
    @test isequal(m.o, [nothing, m.red, missing])
    # A cell of an array of anything keeps its type, and doesn't turn into a string.
    edit("a", 1, 0, text(m.red), "blue")
    @test m.a == [m.blue, 1]
    @test_throws "isn't one of the values" edit("a", 1, 0, text(m.blue), "other")

    d = ask("describe", "c")
    @test d["editable"] && d["choices"] == all && d["edittext"] == text(m.red)
    ask("set_value", "c", "value" => text(m.green), "version" => d["version"])
    @test Base.invokelatest(getglobal, m, :c) === m.green
    @test !ask("describe", "K")["editable"] && !haskey(ask("describe", "K"), "choices")

    field(i) = ask("describe", "p", "path" => [Dict("f" => i)])
    set(i, value) = (d = field(i); ask("set_field", "p", "path" => [Dict("f" => i)], "value" => value, "old" => d["edittext"], "version" => d["version"]))
    @test field(1)["choices"] == all == field(3)["choices"] && field(2)["choices"] == [all; "missing"; "nothing"]
    set(1, text(m.blue)); set(2, text(m.green)); set(3, text(m.red))
    @test (m.p.color, m.p.maybe, m.p.any) === (m.blue, m.green, m.red)
    set(2, "missing")
    @test m.p.maybe === missing
    @test_throws "isn't one of the values" set(1, "nothing")

    # A number that isn't one of the values can be replaced.
    @test VE._typeable(Core.bitcast(m.Color, Int32(9))) && VE.column_summary(m.v)["levels"] == all
end

@testset "numbers with units" begin
    q = [1.5, 2.5, 4.0]u"m"
    gaps = [2u"km/s", missing]
    d = VE.describe(q)
    @test d["unit"] == "m" && d["eltype"] == "Float64 in m" && d["numeric"] && d["float"]
    @test VE.grid_slice(q, 0, 9, 0, 1) == [[1.5], [2.5], [4.0]] && VE.grid_slice(gaps, 0, 9, 0, 1) == [[2], ["missing"]]
    @test VE.preview(q) == "[1.5, 2.5, 4.0] m" && VE.preview(3.5u"kg") == "3.5 kg"
    @test VE.column_summary(q)["max"] == 4 && VE.column_summary(q)["kind"] == "number"
    # Units that differ stay in the cells.
    mixed = [1.0u"m", 2.0u"s"]
    @test VE.grid_slice(mixed, 0, 9, 0, 1) == [["1.0 m"], ["2.0 s"]] && !haskey(VE.describe(mixed), "unit")
    @test !haskey(VE.describe([1.0u"m" / u"m"]), "unit") && !haskey(VE.describe([missing]), "unit")
    @test VE.set_cell!([20.0, 21.0]u"°C", 1, 0, "25") == 25.0u"°C"
    using_u = Module(:UsingUnits)
    Core.eval(using_u, :(using Unitful))
    # Unitful prints `s⁻¹` by default on macOS and `s^-1` elsewhere.
    for fancy in ("true", "false")
        withenv("UNITFUL_FANCY_EXPONENTS" => fancy) do
            @test all(x -> isequal(Core.eval(using_u, Meta.parse(juliacode(x))), x), (q, gaps, [1.0 2.0]u"kg*m^2/s"))
        end
    end

    m = Module(:UnitTest)
    Core.eval(m, :(t = (len = $q, g = ["a", "b", "a"]); w = $(3.5u"kg")))
    srv, ask, edit = asker(m)
    over_2 = "filter" => [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => "greaterThan", "filter" => 2))]
    @test ask("slice", "t", over_2, "sort" => [Dict("col" => 0, "desc" => true)])["index"] == [3, 2]
    @test edit("t", 1, 0, 1.5, "2.25")["value"] == 2.25 && q[1] == 2.25u"m"
    @test edit("t", 1, 0, 2.25, "7 m")["value"] == 7 && q[1] == 7u"m"
    @test edit("t", 1, 0, 7, "2.25")["value"] == 2.25 && q[1] == 2.25u"m"
    @test_throws VE.EditError edit("t", 1, 0, 2.25, "7 s")
    layout = Dict("rows" => [Dict("col" => "g")], "values" => [Dict("col" => "len", "agg" => "sum")])
    pivot = "path" => [Dict("p" => layout)]
    @test ask("slice", "t", pivot)["rows"][1] == ["a", 6.25] && ask("describe", "t", pivot)["columns"][2]["name"] == "Sum of len (m)"
    # A variable keeps its unit.
    @test ask("describe", "w")["edittext"] == "3.5"
    ask("set_value", "w", "value" => "4", "version" => VE.version_of(srv.tracker, "w"))
    @test m.w === 4.0u"kg"
end

@testset "arrays of DimensionalData" begin
    data = reshape(collect(1:24), 2, 3, 4)
    x = DimArray(copy(data), (X([10, 20]), Dim{:city}(["a", "b", "c"]), Ti(Date(2024):Day(1):Date(2024, 1, 4))); name = :t)
    d = VE.describe(x)
    @test d["kind"] == "grid" && d["tableview"] == "Table" && d["dimnames"] == ["X", "city", "Ti"] && d["haskeys"] == [true, true, true]
    @test d["dimkeys"][2:3] == [["a", "b", "c"], ["2024-01-01", "2024-01-02", "2024-01-03", "2024-01-04"]]
    for (r, c) in ((1, 2), (3, 2))
        s = VE.array_slice(x, [2, 1, 3], r, c)
        @test VE.grid_slice(s, 0, 9, 0, 9) == VE.grid_slice(VE.array_slice(data, [2, 1, 3], r, c), 0, 9, 0, 9)
        @test VE.slice_labels(s, 0, 2, 0, 9) == Dict("rowkeys" => r == 1 ? ["10", "20"] : ["2024-01-01", "2024-01-02"], "colkeys" => ["a", "b", "c"])
    end
    t = VE.tablecolumns(VE.tableview(x))
    @test VE.Tables.columnnames(t) == [:X, :city, :Ti, :value] && VE.table_slice(t, 23, 24, 0, 4) == [[20, "c", "2024-01-04", 24]]
    v, plain = DimArray([1, 2], Ti([5, 6])), DimArray([1 2; 3 4], (X, Y))
    @test VE.viewkind(v) === :grid && VE.set_cell!(v, 2, 0, "9") == 9 && v[2] == 9
    @test VE.describe(plain)["haskeys"] == [false, false] && VE.describe(plain)["dimnames"] == ["X", "Y"]
    for a in (x[Ti = 1], v, plain)
        back = eval(Meta.parse(juliacode(a)))
        @test back == a && DimensionalData.lookup(back) == DimensionalData.lookup(a) && DimensionalData.name(DimensionalData.dims(back)) == DimensionalData.name(DimensionalData.dims(a))
    end
end

# Evaluates code that **Copy as Julia** made, with `pkg` loaded.
rebuilt(pkg, x) = (m = Module(:Rebuilt); Core.eval(m, :(using $pkg)); Core.eval(m, Meta.parse(juliacode(x))))

@testset "NamedArrays.jl and AxisArrays.jl" begin
    N, A = NamedArrays, AxisArrays
    data = reshape(collect(1:24), 2, 3, 4)
    ks = (["x", "y"], [10, 20, 30], [:p, :q, :r, :s])
    named(data, ks) = N.NamedArray(data, ks, (:a, "b", :c)[1:length(ks)])
    axed(data, ks) = A.AxisArray(data, map((n, k) -> A.Axis{n}(k), (:a, :b, :c)[1:length(ks)], ks)...)
    for (make, pkg) in ((named, :NamedArrays), (axed, :AxisArrays))
        x = make(copy(data), ks)
        l = VE.axislabels(x)
        @test l.names == (:a, :b, :c) && l.keys == ks && l.data isa Array
        d = VE.describe(x)
        @test d["kind"] == "grid" && d["dimnames"] == ["a", "b", "c"] && d["dimkeys"] == [["x", "y"], ["10", "20", "30"], [":p", ":q", ":r", ":s"]]
        for (r, c) in ((1, 2), (3, 2))
            s = VE.array_slice(x, [2, 1, 3], r, c)
            @test VE.grid_slice(s, 0, 9, 0, 9) == VE.grid_slice(VE.array_slice(data, [2, 1, 3], r, c), 0, 9, 0, 9)
            @test VE.slice_labels(s, 0, 2, 0, 9) == Dict("rowkeys" => r == 1 ? ["x", "y"] : [":p", ":q"], "colkeys" => ["10", "20", "30"])
            back = rebuilt(pkg, s)
            @test Array(back) == Array(s) && VE.axislabels(back).keys == VE.axislabels(s).keys && VE.axislabels(back).names == VE.axislabels(s).names
        end
        s = VE.array_slice(x, [2, 1, 3], 3, 2)
        @test VE.set_cell!(s, 4, 1, "-1") == -1 && parent(x)[2, 2, 4] == -1
        t = VE.tablecolumns(VE.tableview(make(copy(data), ks)))
        @test VE.Tables.columnnames(t) == [:a, :b, :c, :value] && VE.table_slice(t, 23, 24, 0, 4) == [["y", 30, ":s", 24]]
        v = make([1.5, 2.5], (["u", "v"],))
        @test VE.viewkind(v) === :grid && VE.preview(v) == "[1.5, 2.5]" && VE.slice_labels(v, 0, 9, 0, 1)["rowkeys"] == ["u", "v"]
        g = make(JLArray(data[:, :, 1]), ks[1:2])
        @test VE.grid_slice(g, 0, 2, 1, 3) == [[3, 5], [4, 6]] && VE.set_cell!(g, 1, 1, "9") == 9 && Array(parent(g))[1, 2] == 9
    end
    plain = A.AxisArray([1 2; 3 4])
    @test VE.describe(plain)["haskeys"] == [false, false] && rebuilt(:AxisArrays, plain) == plain
end

@testset "ComponentArrays.jl" begin
    C = ComponentArrays
    x = C.ComponentArray(a = 1.0, b = [2.0, 3.0], c = (d = 4.0, e = [5.0 6.0; 7.0 8.0]), f = [(g = 1.0, h = 2.0), (g = 3.0, h = 4.0)])
    l = VE.axislabels(x)
    @test only(l.keys) == C.labels(x) && l.data isa Vector && l.names == (nothing,)
    @test VE.slice_labels(x, 2, 5, 0, 1)["rowkeys"] == ["b[2]", "c.d", "c.e[1,1]"]
    @test VE.preview(C.ComponentArray(a = 1.0, b = [2.0, 3.0])) == "(a = 1.0, b = [2.0, 3.0])" && VE.sizestring(x) == "12"
    @test VE.set_cell!(x, 5, 0, "9") == 9 && x.c.e[1, 1] == 9
    back = rebuilt(:ComponentArrays, x)
    @test back == x && C.getaxes(back) == C.getaxes(x)
    @test VE.table_slice(VE.tablecolumns(VE.tableview(x)), 3, 4, 0, 2) == [["c.d", 4.0]]

    m = x * x'
    @test map(collect, VE.axislabels(m).keys) == (C.labels(x), C.labels(x)) && VE.grid_slice(m, 0, 1, 4, 5) == [[9.0]]
    @test VE.slice_labels(m, 0, 1, 11, 99) == Dict("rowkeys" => ["a"], "colkeys" => ["f[2].h"])
    back = rebuilt(:ComponentArrays, m)
    @test back == m && C.getaxes(back) == C.getaxes(m)
    # Names for the rows only, and for some of them.
    half = C.ComponentArray([1.0 2.0; 3.0 4.0; 5.0 6.0], C.Axis(a = 1, b = 3), C.FlatAxis())
    @test VE.describe(half)["haskeys"] == [true, false] && VE.slice_labels(half, 0, 3, 0, 2) == Dict("rowkeys" => ["a", "[2]", "b"], "colkeys" => nothing)
    @test VE.set_cell!(half, 3, 1, "7") == 7 && half[3, 2] == 7
    # Labels are made only when they are looked at.
    big = C.ComponentArray(layer = (weight = zeros(1000, 1000), bias = zeros(1000)))
    @test VE.slice_labels(big, 999_999, 1_000_001, 0, 1)["rowkeys"] == ["layer.weight[1000,1000]", "layer.bias[1]"]
    @test (VE.listinfo(big); @allocated(VE.listinfo(big))) < 1_000_000
    g = C.ComponentArray(JLArray([1.0, 2.0, 3.0]), C.Axis(a = 1, b = 2:3))
    @test VE.grid_slice(g, 1, 3, 0, 1) == [[2.0], [3.0]] && VE.set_cell!(g, 2, 0, "9") == 9 && Array(C.getdata(g))[2] == 9
    @test VE.preview(g) isa String && VE.slice_labels(g, 0, 3, 0, 1)["rowkeys"] == ["a", "b[1]", "b[2]"]
end

@testset "LabelledArrays.jl" begin
    L = LabelledArrays
    v, s = L.LVector(a = 1.0, b = 2.0), L.SLVector(a = 1.0, b = 2.0)
    for x in (v, s)
        @test VE.viewkind(x) === :grid && VE.preview(x) == "[1.0, 2.0]" && VE.slice_labels(x, 0, 9, 0, 1)["rowkeys"] == ["a", "b"]
        @test juliacode(x) == (x === v ? "LVector" : "SLVector") * "(a = 1.0, b = 2.0)" && typeof(rebuilt(:LabelledArrays, x)) == typeof(x)
    end
    @test VE.set_cell!(v, 2, 0, "9") == 9 && v.b == 9
    r = L.LArray{(a = 1:2, b = 4:5, c = 6)}(collect(1.0:6.0))
    @test only(VE.axislabels(r).keys) == ["a[1]", "a[2]", "[3]", "b[1]", "b[2]", "c"]
    @test typeof(rebuilt(:LabelledArrays, r)) == typeof(r) && rebuilt(:LabelledArrays, r) == r
    # The labels of a matrix aren't those of its rows and columns.
    for m in (L.LArray((2, 2); a = 1, b = 2, c = 3, d = 4), L.SLArray{Tuple{2,2},(:a, :b, :c, :d)}((1, 2, 3, 4)))
        @test VE.axislabels(m) === nothing && VE.preview(m) == "[1 3; 2 4]" && VE.grid_slice(m, 0, 2, 0, 2) == [[1, 3], [2, 4]]
        @test typeof(rebuilt(:LabelledArrays, m)) == typeof(m) && rebuilt(:LabelledArrays, m) == m
    end
end

@testset "arrays in files" begin
    A, B = reshape(collect(1.0:200), 20, 10), reshape(collect(1:60), 3, 4, 5)
    T = DiskArrays.TestTypes
    disk(a; chunksize = size(a)) = T.AccessCountDiskArray(a; chunksize)
    x, y = disk(A; chunksize = (5, 5)), disk(B)
    reads(f, x) = (empty!(x.getindex_log); f(); length(x.getindex_log))
    @test VE.isremote(x) && VE.isondisk(x) && VE.isondisk(x') && VE.isondisk(view(x, :, 2)) && !VE.isondisk(A) && !VE.isondisk(JLArray([1]))
    # Cells are read together, not one at a time.
    @test reads(() -> (@test VE.grid_slice(x, 5, 15, 2, 8) == VE.grid_slice(A, 5, 15, 2, 8)), x) <= 9
    @test reads(() -> VE.listinfo(x), x) == 0
    for (r, h) in ((x', A'), (view(x, 3:9, 2), view(A, 3:9, 2)), (PermutedDimsArray(x, (2, 1)), PermutedDimsArray(A, (2, 1))),
                   (VE.array_slice(y, [2, 1, 3], 3, 2), VE.array_slice(B, [2, 1, 3], 3, 2)))
        @test VE.grid_slice(r, 1, 4, 0, 3) == VE.grid_slice(h, 1, 4, 0, 3) && VE.hostcopy(r) == h
    end
    @test VE.column_summary(view(x, :, 2))["max"] == 40 && sprint(VE.write_delimited, x, ',') == sprint(VE.write_delimited, A, ',')
    @test !VE.editable(Main, "x", [], x) && !VE.editable(Main, "x", [], x')
    @test_throws "can't be changed" VE.set_cell!(x, 1, 0, "5")

    # The elements as one column, though such an array can't be reshaped.
    flat = VE.FlatColumn(y)
    @test all(VE.hostread(flat, i:j) == vec(B)[i:j] for i in 1:60 for j in i-1:60)
    empty!(y.getindex_log)
    VE.hostread(flat, 2:3)
    @test y.getindex_log == [(2:3, 1:1, 1:1)]                              # only what is needed
    labeled = DimArray(y, (X(1:3), Y(11:14), Ti(1:5)))
    @test VE.table_slice(VE.tablecolumns(VE.tableview(labeled)), 58, 60, 0, 4) == [[2, 14, 5, 59], [3, 14, 5, 60]]

    # What would need all of a big file is refused, but not its rows.
    huge = T.UnchunkedDiskArray(VE.KeyColumn([1.0, 2.0], 1, 10^9))
    @test VE.table_slice((a = huge,), 0, 2, 0, 1) == [[1.0], [2.0]] && VE.grid_slice(huge, 10^8, 10^8 + 2, 0, 1) == [[1.0], [2.0]]
    for f in (() -> VE.hostcopy(huge), () -> VE.column_summary(huge), () -> VE.table_rows((a = huge,), [Dict("col" => 0, "desc" => true)], []),
              () -> VE.pivot_step((a = huge,), Dict("p" => Dict())))
        @test_throws "too big to read" f()
    end
    file = joinpath(mktempdir(), "x.jld2")
    result = VE.write_jld2(file, [:huge => huge, :x => x])
    @test result.saved == ["x"] && occursin("too big", only(result.skipped)["reason"]) && last(only(VE.read_jld2(file).vars)) == A
end

@testset "HDF5 datasets" begin
    A = reshape(collect(1.0:12), 4, 3)
    file = joinpath(mktempdir(), "x.h5")
    HDF5.h5open(file, "w") do h
        h["a"], h["words"], h["n"] = A, ["x", "y"], 5
    end
    h = HDF5.h5open(file)
    m = Module(:HDF5Test)
    Core.eval(m, :(a = $(h["a"]); words = $(h["words"]); n = $(h["n"])))
    srv, ask, edit = asker(m)
    info = Dict(v["name"] => v for v in VE.snapshot(srv.tracker))
    @test info["a"]["type"] == "HDF5 dataset of Float64" && info["a"]["size"] == "4×3" && info["a"]["kind"] == "grid"
    @test info["words"]["preview"] == "[\"x\", \"y\"]" && info["n"]["preview"] == "5"
    @test ask("slice", "a", "r0" => 1, "r1" => 3, "c0" => 1, "c1" => 3)["rows"] == [[6, 10], [7, 11]]
    @test ask("summary", "a", "col" => 1)["mean"] == 6.5 && ask("slice", "words")["rows"] == [["x"], ["y"]]
    # Nothing in the file, nor the variable that stands for it, can be changed.
    @test !any(n -> ask("describe", n)["editable"], ("a", "words", "n"))
    jld = joinpath(dirname(file), "x.jld2")
    VE.write_jld2(jld, [:a => h["a"]])
    @test last(only(VE.read_jld2(jld).vars)) == A
    a = h["a"]
    close(h)
    @test VE.listinfo(a)["kind"] == "tree" && VE.scan!(srv.tracker; full = true) !== nothing     # not an error
end

@testset "indices that don't start at 1" begin
    v, A, B = collect(10:14), reshape(collect(1:20), 4, 5), reshape(collect(1:24), 2, 3, 4)
    slice(x, r0, r1, c0, c1) = VE.grid_slice(x, r0, r1, c0, c1)
    # Everything counts from the start of the array, so it is as for an ordinary one.
    for (x, first) in ((OffsetArray(copy(v), -2:2), -2), (OffsetArray(copy(v), 5:9), 5), (ZeroBased.ZeroArray(copy(v)), 0),
                       (view([0; v], Base.IdentityUnitRange(2:6)), 2), (OffsetArray(JLArray(v), -2:2), -2))
        d = VE.describe(x)
        @test d["rowfirst"] == first && d["note"] == "indices $first:$(first + 4)" && VE.preview(x) == "[10, 11, 12, 13, 14]"
        @test slice(x, 0, 9, 0, 1) == slice(v, 0, 9, 0, 1) && slice(x, 3, 4, 0, 1) == [[13]]
        @test VE.column_summary(x)["max"] == 14 && VE.resolve_path(x, [Dict("a" => [2])]) == 11
        @test sprint(VE.write_delimited, x, ',') == "10\n11\n12\n13\n14\n"
        @test sprint(VE.write_range, x, Dict("r0" => 1, "r1" => 3)) == "11\n12\n"
        @test VE.set_cell!(x, 1, 0, "77") == 77 && slice(x, 0, 9, 0, 1) == [[77], [11], [12], [13], [14]]
    end
    for x in (OffsetArray(copy(A), -1:2, 3:7), ZeroBased.ZeroArray(copy(A)), OffsetArray(JLArray(A), -1:2, 3:7))
        @test slice(x, 1, 3, 1, 9) == slice(A, 1, 3, 1, 9) && slice(x', 1, 3, 1, 9) == slice(A', 1, 3, 1, 9)
        @test slice(view(x, :, last(axes(x, 2))), 0, 9, 0, 1) == [[17], [18], [19], [20]]
        @test sprint(VE.write_delimited, x, ',') == sprint(VE.write_delimited, A, ',')
        @test sprint(VE.write_range, x, Dict("r0" => 0, "r1" => 2, "cols" => [4, 0])) == "17\t1\n18\t2\n"
        @test VE.set_cell!(x, 4, 4, "-1") == -1 && slice(x, 3, 4, 0, 5) == [[4, 8, 12, 16, -1]]
    end
    for x in (OffsetArray(copy(B), 0:1, 5:7, -1:2), ZeroBased.ZeroArray(copy(B))), (r, c) in ((1, 2), (3, 2))
        @test slice(VE.array_slice(x, [2, 1, 3], r, c), 0, 9, 0, 9) == slice(VE.array_slice(B, [2, 1, 3], r, c), 0, 9, 0, 9)
    end
    @test VE.describe(OffsetArray(B, 0:1, 5:7, -1:2))["firsts"] == [0, 5, -1] && !haskey(VE.describe(B), "note")
    t = (a = OffsetArray([3, 1, 2], -1:1), b = OffsetArray(JLArray([1, 2, 3]), 4:6))
    @test VE.table_slice(t, 1, 3, 0, 2) == [[1, 2], [2, 3]] && VE.table_rows(t, [Dict("col" => 0, "desc" => false)], []) == [2, 3, 1]
    @test VE.set_cell!(t, 3, 1, "9") == 9 && VE.table_slice(t, 2, 3, 0, 2) == [[2, 9]]

    x = OffsetArray([1 2; 3 4], 0:1, -1:0)
    back = eval(Meta.parse(juliacode(x)))
    @test back == x && axes(back) == axes(x)
    @test juliacode(ZeroBased.ZeroArray([1, 2, 3])) == "[1, 2, 3]"
end

@testset "arrays without an end" begin
    natural = 1:∞
    d = VE.describe(VE.resolve_path(natural, []))
    @test d["size"] == "∞" && d["nrows"] == 10_000 && d["note"] == "showing the first 10000" && JSON.json(d) isa String
    @test VE.listinfo(natural)["preview"] == "1:∞" && VE.listinfo(natural)["size"] == "∞" && VE.listinfo(natural)["kind"] == "grid"
    x = VE.resolve_path(natural, [])
    @test VE.grid_slice(x, 9_998, 10_005, 0, 1) == [[9_999], [10_000]] && VE.column_summary(x)["max"] == 10_000
    @test juliacode(x) == "1:∞" && count('\n', sprint(VE.write_delimited, x, ',')) == 10_000
    @test !VE.editable(Main, "x", [], x) && VE.resolve_path((natural, 2), [Dict("i" => 1), Dict("a" => [3])]) == 3

    zeros_ = VE.resolve_path(InfiniteArrays.Zeros(∞, ∞), [])
    @test VE.describe(zeros_)["size"] == "∞×∞" && VE.describe(zeros_)["dims"] == [1000, 1000]
    deep = VE.resolve_path(InfiniteArrays.Ones(2, ∞, ∞), [Dict("s" => [1, 1, 5], "r" => 1, "c" => 2)])
    @test VE.grid_slice(deep, 0, 9, 0, 2) == [[1.0, 1.0], [1.0, 1.0]]
    # One that can be changed, and whose `show` gives only its first elements.
    lazy = InfiniteArrays.cache(1:∞)
    y = VE.resolve_path(lazy, [])
    @test VE.set_cell!(y, 2, 0, "7") == 7 == lazy[2] && eval(Meta.parse(juliacode(y))) == [1; 7; 3:10_000]

    m = Module(:InfiniteTest)
    Core.eval(m, :(t = (a = $natural, b = $lazy)))
    srv, ask, edit = asker(m)
    @test ask("describe", "t")["nrows"] == 10_000 && ask("describe", "t")["note"] == "showing the first 10000 rows"
    @test ask("slice", "t")["rows"][1:2] == [[1, 1], [2, 7]]
    @test ask("slice", "t", "sort" => [Dict("col" => 0, "desc" => true)])["index"][1] == 10_000
    @test edit("t", 1, 1, 1, "5")["value"] == 5 == lazy[1]
    @test startswith(juliacode(m.t), "(a = [1, 2, 3") && juliacode((a = natural,)) == "(a = 1:∞,)"
end

# A type that says how it is shown, as docs/src/extending.md explains.
struct Track
    points::Vector{Tuple{Float64,Float64}}
end
struct Celsius
    degrees::Float64
end
VE.showas(t::Track) = [(; x, y) for (x, y) in t.points]
VE.columnunit(::Type{Celsius}) = (; label = "°C", number = Float64, strip = c -> c.degrees, attach = Celsius)

@testset "types that say how they are shown" begin
    t = Track([(1, 2), (3, 4)])
    @test VE.listinfo(t)["kind"] == "table" && VE.resolve_path((1, t), [Dict("i" => 2), Dict("t" => [2, 1])]) == 3
    @test VE.describe(VE.resolve_path(t, []))["ncols"] == 2
    c = [Celsius(20), Celsius(21)]
    @test VE.preview(c) == "[20.0, 21.0] °C" && VE.set_cell!(c, 1, 0, "25") == Celsius(25) == c[1]
    for name in (:viewkind, :preview, :sizestring, :showvariable, :showcode, :showas, :sections, :showproperties, :plainvalue, :choices, :columnunit, :axislabels,
                 :storedentries, :isremote, :isondisk, :hostread, :canstore, :remotestore!, :canrename, :renamecolumn!)
        @test Base.ispublic(VE, name) && Base.Docs.hasdoc(VE, name)
    end
end

@testset "plots and images" begin
    png(x) = VE.describe(VE.tableview(x))
    decode(d) = base64decode(split(d["image"], ","; limit = 2)[2])
    # The pixels of a PNG written by `encode_png`, as height × width × RGBA.
    function pixels(bytes)
        @test bytes[1:8] == UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        int(at) = Int(ntoh(only(reinterpret(UInt32, bytes[at:at+3]))))
        w, h = int(17), int(21)
        data = bytes[42:41+int(34)]
        raw = Vector{UInt8}(undef, h * (4w + 1))
        len = Ref{Culong}(length(raw))
        @test 0 == @ccall VE.libz.uncompress(raw::Ptr{UInt8}, len::Ref{Culong}, data::Ptr{UInt8}, length(data)::Culong)::Cint
        rows = reshape(raw, 4w + 1, h)
        @test all(==(0), rows[1, :])
        return permutedims(reshape(rows[2:end, :], 4, w, h), (3, 2, 1))
    end

    # A matrix of colors is a grid, which opens as an image.
    img = [RGB{N0f8}(1, 0, 0) RGB{N0f8}(0, 1, 0) RGB{N0f8}(0, 0, 1); RGB{N0f8}(1, 1, 1) RGB{N0f8}(0, 0, 0) RGB{N0f8}(1, 1, 0)]
    d = VE.describe(img)
    @test d["kind"] == "grid" && d["tableview"] == "Image" && d["plainview"] == "Array" && d["opentable"]
    d = png(img)
    @test d["kind"] == "image" && d["pixels"] && d["size"] == VE.sizestring(img) && startswith(d["image"], "data:image/png;base64,")
    p = pixels(decode(d))
    @test size(p) == (2, 3, 4) && p[1, 1, :] == [255, 0, 0, 255] && p[1, 3, :] == [0, 0, 255, 255] && p[2, 3, :] == [255, 255, 0, 255]
    # Other colors, transparency, and values outside 0 to 1.
    @test pixels(first(VE.draw([Gray(0.5) Gray(NaN) Gray(2.0)])))[1, :, 1] == [128, 0, 255]
    @test pixels(first(VE.draw([RGBA(0, 0, 1, 0.2);;])))[1, 1, :] == [0, 0, 255, 51]
    @test pixels(first(VE.draw([HSV(120, 1, 1);;])))[1, 1, :] == [0, 255, 0, 255]
    @test pixels(first(VE.draw(OffsetArray(img, -1:0, 5:7)))) == p == pixels(first(VE.draw(view(img, :, :))))
    # A long image is thinned out to be shown, not to be exported.
    long = fill(Gray(0.5), 2, 5000)
    d = png(long)
    @test size(pixels(decode(d))) == (1, 1667, 4) && occursin("1 of every 3", d["note"])
    @test size(pixels(first(VE.draw(long)))) == (2, 5000, 4)

    # Whatever has a `show` method for PNG or SVG is drawn with it, on the first thread.
    fig = Drawing("image/png", UInt8[1, 2, 3])
    d = VE.describe(fig)
    @test d["kind"] == "tree" && d["tableview"] == "Image" && d["plainview"] == "Fields"
    @test decode(png(fig)) == [1, 2, 3] && !png(fig)["pixels"]
    @test fetch(Threads.@spawn begin png(fig); DRAWN_ON[] end) == 1
    d = png(Drawing("image/svg+xml", codeunits("<svg/>")))
    @test startswith(d["image"], "data:image/svg+xml;base64,") && decode(d) == codeunits("<svg/>")
    @test VE.export_filename("a.b", VE.tableview(fig)) == "a.b.png"
    # A picture that can't be drawn still has the tree.
    d = png(Drawing("image/png", nothing))
    @test occursin("Can't draw this", d["error"]) && d["tableview"] == "Image" && !haskey(d, "image")
    @test_throws "took longer" VE.on_main_thread(() -> sleep(1), 0.05)

    # Nothing else has a picture.
    for x in (1, "a", :a, [1 2; 3 4], [RGB(1, 0, 0)], Matrix{RGB{N0f8}}(undef, 0, 0), Dict(1 => 2), (a = [1],), Point(1, 2, []), sum, Int)
        @test VE.tableview(x) === x && !haskey(VE.describe(x), "tableview")
    end

    # Through the server.
    m = Module(:PictureTest)
    Core.eval(m, :(fig = $fig; img = $img))
    t = VE.Tracker(m)
    VE.scan!(t)
    srv = VE.start_server(t)
    try
        data(name, mode) = HTTP.get("http://127.0.0.1:$(srv.port)/data?" *
            HTTP.escapeuri(Dict("token" => srv.token, "name" => name, "path" => "[{\"v\":\"table\"}]", "mode" => mode)); status_exception = false)
        r = data("fig", "copy")
        @test r.status == 200 && r.body == [1, 2, 3] && HTTP.header(r, "Content-Type") == "image/png"
        r = data("img", "export")
        @test pixels(Vector{UInt8}(r.body)) == p && occursin("filename=\"img.png\"", HTTP.header(r, "Content-Disposition"))
        r = data("img", "julia")
        @test r.status == 200 && String(r.body) == repr(img)
        r = VE.handle_message(srv, JSON.json(Dict("type" => "describe", "name" => "fig", "path" => [Dict("v" => "table")])))
        @test r["ok"] && r["data"]["kind"] == "image" && !r["data"]["editable"]
    finally
        VE.stop_server(srv)
    end
end

@testset "GR draws without a window" begin
    ext = Base.get_extension(VE, :GRExt)
    state() = ext._state(ext._gks(:gks_inq_operating_state))
    active() = ext._active(ext._gks(:gks_inq_active_ws))
    output() = (GR.clearws(); (ENV["GKSwstype"], active()))   # opens the default output if none is
    GR.init()
    GR.emergencyclosegks()
    # `nul` instead of the default, which it doesn't replace.
    withenv("GKSwstype" => "nowindow") do
        @test ext.without_window(output) == ("nul", [1])
        @test state() == 0 && ENV["GKSwstype"] == "nowindow"
        @test_throws "no bytes" ext.without_window(() -> (output(); error("no bytes")))
        @test state() == 0
    end
    # What the user has open isn't drawn to, and stays open.
    withenv("GKSwstype" => "nul") do
        GR.clearws()
        @test active() == [1]
        @test ext.without_window(() -> (GR.clearws(); active())) == []
        @test active() == [1]
        # Nor is it updated, which would show a window again that the user has closed.
        update() = GR.libGR_ptrs.gr_updatews
        GR.updatews()
        original = update()
        @test original != C_NULL && ext.without_window(update) != original
        @test update() == original
        @test_throws "no bytes" ext.without_window(() -> error("no bytes"))
        @test active() == [1] && update() == original
        ext.without_window(GR.emergencyclosegks)
        @test state() == 0
    end
    # Pictures are drawn this way.
    @test VE.DRAW_HOOK[] === ext.without_window
end

@testset "column summaries" begin
    s = VE.column_summary([3, 1, missing, 2, 1])
    @test s["kind"] == "number" && s["rows"] == 5 && s["missing"] == 1 && s["distinct"] == 3
    @test s["min"] == 1 && s["max"] == 3 && s["mean"] == 1.75 && s["median"] == 1.5
    @test s["q1"] == 1 && s["q3"] == 2.25 && s["std"] ≈ sqrt(11 / 12)
    @test s["line"] == [[1, 3], [2, 1], [3, nothing], [4, 2], [5, 1]] && s["linegroup"] == 1
    @test s["histogram"]["edges"] == 1:4 && s["histogram"]["last"] == 1:3 && s["histogram"]["counts"] == [2, 1, 1]
    @test VE.column_summary([3, 1, missing, 2, 1], [1, 4])["mean"] == 2.5      # only some rows
    @test VE.column_summary(Any[1, 2.5, nothing])["kind"] == "number"

    s = VE.column_summary([1.0, NaN, Inf, 3.0])
    @test s["nonfinite"] == 2 && s["mean"] == 2.0 && s["max"] == 3.0
    @test VE.column_summary([NaN])["kind"] == "number"
    s = VE.column_summary([5.0])
    @test !haskey(s, "std") && s["histogram"]["counts"] == [1]
    ids = [typemax(Int64), typemax(Int64) - 1]
    s = VE.column_summary(ids)
    @test s["distinct"] == 2 && s["max"] == string(typemax(Int64))             # exact
    @test VE.column_summary([-1e308, 1e308])["histogram"] === nothing
    @test ids == [typemax(Int64), typemax(Int64) - 1]                          # not sorted in place

    # Every value is in one bin, and the edges enclose them all.
    for x in ([0.1i for i in 1:100], [-5.0, 5.0], 1e-9 .* (1:50), 1e15 .+ (1:9), rand(1000), collect(1:7), [1.0, 1.0 + eps()])
        h = VE.column_summary(x)["histogram"]
        @test sum(h["counts"]) == length(x) && length(h["edges"]) == length(h["counts"]) + 1
        @test h["edges"][1] <= minimum(x) && maximum(x) <= h["edges"][end] && length(h["counts"]) <= 26
    end

    # A long line keeps its spikes.
    x = zeros(100_000)
    x[54_321] = 9
    s = VE.column_summary(x)
    @test [54_321, 9.0] in s["line"] && length(s["line"]) <= VE.MAX_LINE_POINTS && s["linegroup"] > 1
    @test issorted(first.(s["line"]))

    s = VE.column_summary(1:VE.MAX_SUMMARY_ROWS+1000)                          # sampled
    @test s["sampled"] == VE.MAX_SUMMARY_ROWS && s["min"] == 1 && s["max"] == s["rows"]
    # The groups are of rows of the whole column, not of the sample.
    long = VE.column_summary(range(1, 2; length = 2 * VE.MAX_SUMMARY_ROWS))
    starts = first.(long["line"][1:2:end])
    @test all(d -> abs(d - long["linegroup"]) <= 2, diff(starts))
    @test s["line"][end] == [s["rows"], s["rows"]]                             # real positions

    s = VE.column_summary(["b", "a", "b", missing, ""])
    @test s["kind"] == "category" && s["distinct"] == 3 && s["missing"] == 1
    @test s["top"][1] == Dict("value" => "b", "count" => 2) && s["top"][2]["value"] == ""
    @test !haskey(VE.column_summary(["a", "b"]), "top")                        # all different
    @test VE.column_summary([true, false, true])["top"][1]["value"] == "true"
    @test VE.column_summary([1 + 2im, 1 + 2im])["kind"] == "category"
    s = VE.column_summary(string.(repeat(1:50, 2)))
    @test length(s["top"]) == VE.MAX_TOP_VALUES && s["distinct"] == 50

    s = VE.column_summary([Date(2024, 1, 1), Date(2024, 3, 1), Date(2024, 1, 2)])
    @test s["kind"] == "time" && s["min"] == "2024-01-01" && s["median"] == "2024-01-02"
    @test sum(s["histogram"]["counts"]) == 3 && s["histogram"]["edges"][1] == "2024-01-01"
    @test s["histogram"]["last"][end] >= "2024-03-01"
    @test sum(VE.column_summary([DateTime(2024), DateTime(2024)])["histogram"]["counts"]) == 2
    @test VE.column_summary(Any[Date(2024), DateTime(2025)])["kind"] == "time"

    @test VE.column_summary([missing, missing])["kind"] == "empty"
    @test VE.column_summary(Int[])["kind"] == "empty"
    @test VE.column_summary(Vector{Any}(undef, 2))["missing"] == 2

    m = Module(:SummaryTest)
    Core.eval(m, :(t = (a = [1, 2, 3], b = ["x", "y", "x"]); M = [1 2; 3 4; 5 9]; v = [1, 2]; odd = fill(NaN, 3)))
    srv = VE.start_server(VE.Tracker(m))
    try
        ask(msg) = (r = JSON.parse(VE._json(VE.handle_message(srv, JSON.json(merge(Dict("type" => "summary"), msg))))); r["ok"] ? r["data"] : r["error"])
        @test ask(Dict("name" => "M", "col" => 1))["mean"] == 5
        @test ask(Dict("name" => "v", "col" => 0))["max"] == 2
        @test ask(Dict("name" => "odd", "col" => 0))["nonfinite"] == 3
        only_x = [Dict("col" => 1, "model" => Dict("type" => "equals", "filter" => "x"))]
        r = ask(Dict("name" => "t", "col" => 0, "filter" => only_x))
        @test r["rows"] == 2 && r["mean"] == 2
        @test ask(Dict("name" => "t", "col" => 7)) == "ArgumentError: no column 7"
    finally
        VE.stop_server(srv)
    end
end

@testset "heatmaps" begin
    limits(x...) = (h = VE.heat_limits(x...); (h.lo, h.hi))
    levels(x, by) = VE.heat_slice(x, VE.heat_limits(x, by), 0, 100, 0, 100)["levels"]
    A = [1.0 2.0; 3.0 5.0]
    @test levels(A, :all) == [[0, 0.25], [0.5, 1]] && levels(A, :row) == [[0, 1], [0, 1]] && levels(A, :col) == [[0, 0], [1, 1]]
    @test VE.heat_slice(A, VE.heat_limits(A, :row), 1, 2, 1, 2) == Dict("levels" => [[1]], "lo" => [3], "hi" => [5], "signed" => [false])
    @test VE.heat_slice(A, VE.heat_limits(A, :col), 1, 2, 1, 2)["hi"] == [5]
    # What isn't finite isn't in the scale. Infinite values are at its ends, and the others have no color.
    @test levels([0, missing, NaN, Inf, -Inf, 4, nothing, 1], :all) == [[0], [nothing], [nothing], [1], [0], [1], [nothing], [0.25]]
    @test levels([NaN, Inf, -Inf], :all) == [[nothing], [1], [0]] && levels([2, 2], :all) == [[0.5], [0.5]]
    @test JSON.json(VE.heat_slice([NaN], VE.heat_limits([NaN], :all), 0, 1, 0, 1)) isa String
    @test levels(Any[1, "x", 3.0, 2//1, big(1)], :all) == [[0], [nothing], [1], [0.5], [0]] && levels([true false], :all) == [[1, 0]]
    @test levels(Vector{Any}(undef, 2), :all) == [[nothing], [nothing]] && levels(["a"], :all) == [[nothing]]
    @test levels([-1.7e308, 0.0, 1.7e308], :all) == [[0], [0.5], [1]] && levels([0.0, 5.0e-324], :all) == [[0], [1]]
    @test levels([typemin(Int), typemax(Int)], :all) == [[0], [1]] && levels(zeros(0, 3), :col) == []
    # Lines that are compared with each other have the same kind of colors.
    @test VE.heat_limits([-1 1; 2 3], :row).signed == [true, true] && VE.heat_limits([0 1; 2 3], :row).signed == [false, false]
    # A long range and the zeros of a sparse array aren't gone through.
    @test limits(1:10^15, :all) == ([1], [1e15]) && limits(10:-1:1, :col) == ([1], [10])
    S = sparse([1, 3, 3, 2], [2, 2, 4, 1], [1.5, -2.5, 0.0, 4.0], 3, 4)
    full = sparse([1, 1], [1, 2], [3, 4], 2, 2)
    for x in (S, S', full, sparsevec([2], [-1.0], 3)), by in (:all, :row, :col)
        @test limits(x, by) == limits(collect(x), by)
    end
    @test limits(spzeros(10^9, 10^9), :all) == ([0], [0])
    # Every kind of array gives what an ordinary one does.
    for x in (JLArray(A), OffsetArray(A, 5, -5), A', view(A, [2, 1], :), DiskArrays.TestTypes.AccessCountDiskArray(A)), by in (:all, :row, :col)
        @test levels(x, by) == levels(collect(x), by)
    end
    @test levels([1.0u"m", 3.0u"m"], :all) == [[0], [1]]

    # Each column of a table is colored as what it holds needs, and only the rows that pass the filters count.
    t = (a = [1, 2, 3, 100], b = ["x", "x", "y", "z"], c = [-1.0, 1.0, missing, 0.0])
    @test limits(t, nothing, :col) == ([1, Inf, -1], [100, -Inf, 1]) && VE.heat_limits(t, nothing, :col).signed == [false, false, true]
    @test limits(t, nothing, :all) == ([-1], [100]) && limits(t, [3, 1], :row) == ([3, -1], [3, 1])
    h = VE.heat_slice(t, VE.heat_limits(t, [3, 1], :col), 0, 9, 0, 9; rows = [3, 1])
    @test h["levels"] == [[1, nothing, nothing], [0, nothing, 0.5]]

    # The window has a copy of the colormaps of Colors.jl, and one made from them.
    colormap(name) = name == "RdGn" ? Colors.colormap("RdBu", 101; h2 = 130) : Colors.colormap(String(name), 101)
    page = read(joinpath(pkgdir(VE), "assets", "heatmap.js"), String)
    maps = [m[1] => split(m[2]) for m in eachmatch(r"^  (\w+): '([0-9a-f ]+)',$"m, page)]
    @test length(maps) == 13 && all(((name, colors),) -> lowercase.(Colors.hex.(colormap(name)[1:5:101])) == colors, maps)

    huge = DiskArrays.TestTypes.UnchunkedDiskArray(VE.KeyColumn([1.0, 2.0], 1, 10^9))
    m = Module(:HeatTest)
    Core.eval(m, :(A = $(copy(A)); t = $t; cube = reshape(collect(1:24), 2, 3, 4); words = ["a"]; anything = Any[1]; huge = $huge))
    srv, ask, edit = asker(m)
    @test !haskey(ask("slice", "A"), "heat") && ask("slice", "A", "heat" => "all")["heat"]["levels"] == [[0, 0.25], [0.5, 1]]
    @test ask("describe", "A")["heat"] && ask("describe", "anything")["heat"] && !ask("describe", "words")["heat"]
    @test [c["heat"] for c in ask("describe", "t")["columns"]] == [true, false, true]
    only_x = [Dict("col" => 1, "model" => Dict("type" => "equals", "filter" => "x"))]
    @test ask("slice", "t", "heat" => "col", "filter" => only_x)["heat"]["hi"] == [2, 0, 1]
    @test ask("slice", "t", "heat" => "col", "sort" => [Dict("col" => 0, "desc" => true)])["heat"]["levels"][1][1] == 1
    # A slice is colored on its own, or as a part of the whole array.
    at(k) = "path" => [Dict("s" => [1, 1, k], "r" => 1, "c" => 2)]
    @test [ask("slice", "cube", at(k), "heat" => "all")["heat"]["hi"] for k in 1:2] == [[6], [12]]
    @test all(k -> ask("slice", "cube", at(k), "heat" => "array")["heat"]["hi"] == [24], 1:2)
    # After an edit the limits are found again.
    edit("A", 1, 0, 1, "9")
    @test ask("slice", "A", "heat" => "all")["heat"]["hi"] == [9]
    # The rows are shown even if the heatmap can't be.
    r = ask("slice", "huge", "r1" => 2, "heat" => "all")
    @test r["rows"] == [[1.0], [2.0]] && occursin("too big to read", r["heaterror"]) && !haskey(r, "heat")
    @test occursin("unknown heatmap", ask("slice", "A", "heat" => "diagonal")["heaterror"])
end

@testset "pivot tables" begin
    t = (region = ["N", "S", "N", "S", "N", missing], date = Date.([2023, 2023, 2024, 2024, 2024, 2024], [1, 2, 3, 4, 3, 1]),
        sales = [1.5, 2, 3, 4, missing, 6], n = [1, 20, 35, 4, 5, 6])
    field(col; kw...) = Dict{String,Any}("col" => col, (string(k) => v for (k, v) in kw)...)
    layout(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
    cells(p; kw...) = VE.table_slice(p, 0, 1000, 0, 1000; kw...)
    pivot(t; kw...) = VE.pivot_table(t, layout(; kw...))

    sales = field("sales"; agg = "sum")
    p = pivot(t; rows = [field("region")], columns = [field("date"; group = "year")], values = [sales])
    @test VE.Tables.columnnames(p) == [:region, Symbol("2023"), Symbol("2024"), Symbol("Grand Total")]
    @test isequal(cells(p), [["N", 1.5, 3.0, 4.5], ["S", 2.0, 4.0, 6.0], ["missing", nothing, 6.0, 6.0], ["Grand Total", 3.5, 13.0, 16.5]])
    @test VE.pivot_row_ids(p, 0, 9) == [["N"], ["S"], [nothing], []]
    @test VE.viewkind(p) === :table && VE.sizestring(p) == "4×4" && !VE.editable(Main, "t", [], p)
    d = VE.describe(p)
    @test d["columns"][2]["heads"] == ["2023"] && d["columns"][2]["ids"] == ["2023"] && d["columns"][1]["label"]
    csv = sprint(io -> VE.write_delimited(io, p, ','))
    @test csv == "region,2023,2024,Grand Total\nN,1.5,3.0,4.5\nS,2.0,4.0,6.0\n,,6.0,6.0\nGrand Total,3.5,13.0,16.5\n"
    code = eval(Meta.parse(sprint(VE.write_julia, p)))
    @test isequal(code[Symbol("Grand Total")], [4.5, 6.0, 6.0, 16.5])

    # Subtotals, two values and sorting, which keeps the groups together.
    p = pivot(t; rows = [field("region"), field("date"; group = "month")], values = [sales, field("n"; agg = "max")])
    @test VE.Tables.columnnames(p) == [:region, Symbol("date (month)"), Symbol("Sum of sales"), Symbol("Max of n")]
    @test first.(cells(p)) == ["N", "N", "N Total", "S", "S", "S Total", "missing", "missing Total", "Grand Total"]
    @test cells(p)[3] == ["N Total", nothing, 4.5, 35]
    by(col, desc) = cells(p; rows = VE.table_rows(p, [Dict("col" => col, "desc" => desc)], []))
    @test [r[3] for r in by(3, true)] == [3.0, 1.5, 4.5, 2.0, 4.0, 6.0, 6.0, 6.0, 16.5]
    @test [r[3] for r in by(2, false)] == [1.5, 3.0, 4.5, 2.0, 4.0, 6.0, 6.0, 6.0, 16.5]
    @test first.(by(0, true))[[1, 4, 7, 9]] == ["S", "N", "missing", "Grand Total"]       # missing stays last
    @test VE.table_rows(p, [], []) === nothing
    @test_throws ArgumentError VE.table_rows(p, [Dict("col" => 9)], [])
    p = pivot(t; rows = [field("region"), field("date")], subtotals = false, totals = false)
    @test length(cells(p)) == 5 && eltype(p.table.columns[2]) == Date
    # The hidden subtotals still sort the groups.
    @test first(cells(p; rows = VE.table_rows(p, [Dict("col" => 2, "desc" => false)], [])))[1] == "missing"

    # Calculations.
    one(agg; kw...) = only(cells(pivot((x = [4, 1, missing, 1],); values = [field("x"; agg, kw...)])))[1]
    @test one.(["sum", "count", "mean", "median", "min", "max", "distinct"]) == [6, 3, 2.0, 1.0, 1, 4, 2]
    @test one("std") ≈ sqrt(3)
    @test only(cells(pivot(t))) == [6]                                     # no fields: counts the rows
    @test only(cells(pivot((x = [missing, nothing],); values = [field("x"; agg = "count"), field("x"; agg = "max")]))) == [0, nothing]
    @test only(cells(pivot((x = [missing],); values = [field("x"; agg = "sum")]))) == [nothing]
    @test_throws "doesn't hold only numbers" pivot(t; values = [field("region"; agg = "sum")])
    @test_throws "can't calculate the max" pivot((x = Any[1, "a"],); values = [field("x"; agg = "max")])
    @test_throws "no column `gone`" pivot(t; rows = [field("gone")])
    @test_throws "more than" pivot((x = 1:2000,); columns = [field("x")])

    # Shares of totals.
    share(show) = cells(pivot((a = ["x", "x", "y"], b = ["p", "q", "p"], v = [1, 3, 4]);
        rows = [field("a")], columns = [field("b")], values = [field("v"; agg = "sum", show)]))
    @test share("row") == [["x", 0.25, 0.75, 1.0], ["y", 1.0, nothing, 1.0], ["Grand Total", 5 / 8, 3 / 8, 1.0]]
    @test share("column") == [["x", 0.2, 1.0, 0.5], ["y", 0.8, nothing, 0.5], ["Grand Total", 1.0, 1.0, 1.0]]
    @test share("total") == [["x", 1 / 8, 3 / 8, 0.5], ["y", 0.5, nothing, 0.5], ["Grand Total", 5 / 8, 3 / 8, 1.0]]

    # A heatmap leaves out the totals, and doesn't compare different values.
    heat(p, by; rows = nothing) = VE.heat_slice(p, VE.heat_limits(p, rows, by), 0, 99, 0, 99; rows)
    u = (a = ["x", "x", "y", "y"], b = ["p", "q", "p", "q"], v = [1, 3, 5, -3])
    byboth = (rows = [field("a")], columns = [field("b")])
    p = pivot(u; byboth..., values = [field("v"; agg = "sum")])            # x: 1 3 (4), y: 5 -3 (2), totals: 6 0 (6)
    blank = fill(nothing, 4)
    @test heat(p, :all)["levels"] == [[nothing, 0.5, 0.75, nothing], [nothing, 1, 0, nothing], blank] && heat(p, :all)["signed"] == [true]
    @test heat(p, :row)["levels"] == [[nothing, 0, 1, nothing], [nothing, 1, 0, nothing], blank]
    @test heat(p, :col)["levels"] == [[nothing, 0, 1, nothing], [nothing, 1, 0, nothing], blank] && heat(p, :col)["signed"][2:3] == [true, true]
    sorted = VE.table_rows(p, [Dict("col" => 1, "desc" => true)], [])
    @test heat(p, :all; rows = sorted)["levels"][1] == [nothing, 1, 0, nothing]
    p = pivot(u; byboth..., values = [field("v"; agg = "sum"), field("v"; agg = "count")])
    h = heat(p, :all)
    @test h["lo"] == [-3, 1] && h["hi"] == [5, 1] && h["signed"] == [true, false] && h["groups"] == [0, 1, 2, 1, 2, 0, 0] && h["ngroups"] == 2
    @test h["levels"][1] == [nothing, 0.5, 0.5, 0.75, 0.5, nothing, nothing]
    h = VE.heat_slice(p, VE.heat_limits(p, nothing, :row), 1, 2, 0, 9)
    @test h["lo"] == [-3, 1] && h["hi"] == [5, 1] && h["levels"] == [[nothing, 1, 0.5, 0, 0.5, nothing, nothing]]
    # With fields in one direction only, the other one has nothing but a total.
    @test heat(pivot(u; rows = [field("a")], values = [field("v"; agg = "sum")]), :all)["levels"] == [[nothing, 1], [nothing, 0], [nothing, nothing]]
    @test heat(pivot(u; columns = [field("b")], values = [field("v"; agg = "sum")]), :all)["levels"] == [[1, 0, nothing]]
    subtotals = pivot(u; rows = [field("a"), field("b")], values = [field("v"; agg = "sum")])
    @test [l[3] for l in heat(subtotals, :all)["levels"]] == [0.5, 0.75, nothing, 1, 0, nothing, nothing]
    @test heat(pivot(u; rows = [field("a")], filters = [field("a"; only = [])]), :all)["levels"] == [blank[1:2]]

    # Groups of dates and numbers.
    labels(x, group; kw...) = [r[1] for r in cells(pivot((x = x,); rows = [field("x"; group, kw...)], totals = false))]
    dates = [DateTime(2024, 12, 2, 13), DateTime(2024, 1, 7, 9), missing]
    @test labels(dates, "quarter") == ["2024-Q1", "2024-Q4", "missing"]
    @test labels(dates, "weekday") == ["Mon", "Sun", "missing"]
    @test labels(dates, "monthofyear") == ["Jan", "Dec", "missing"]        # in the order of the calendar
    @test labels(dates, "hour") == [9, 13, "missing"]
    @test labels([1, 9, 10, 35], "bins"; width = 10) == ["0 to 9", "10 to 19", "30 to 39"]
    @test labels([0.0, -0.0, 0.31, NaN], "bins"; width = 0.1) == ["0.0 to 0.1", "0.3 to 0.4", "NaN"]
    @test labels([5, 5], "bins") == ["5"] && labels(Int[], "bins") == []
    @test_throws "grouped by month" labels([1], "month")
    @test_throws "into bins" labels(["a"], "bins")

    # Filters, and the items to choose from.
    items = VE.pivot_items(t, field("region"))
    @test [(i["id"], i["count"]) for i in items["items"]] == [("N", 3), ("S", 2), (nothing, 1)]
    @test VE.pivot_items(t, field("region"), "MISS")["total"] == 1
    count_of(f) = only(only(cells(pivot(t; filters = [f]))))
    @test count_of(field("region"; exclude = ["N"])) == 3
    @test count_of(field("region"; only = [nothing, "N"])) == 4
    @test count_of(field("date"; group = "year", only = ["2023"])) == 2
    none = pivot(t; rows = [field("region")], columns = [field("n")], filters = [field("region"; only = [])])
    @test cells(none) == [["Grand Total", nothing]]

    # The rows behind a cell.
    spec = layout(rows = [field("region")], columns = [field("date"; group = "year")])
    behind = VE.pivot_details(t, spec, ["N"], ["2024"])
    @test isequal(behind.columns[3], [3.0, missing]) && behind.columns[4] == [35, 5]
    @test length(VE.pivot_details(t, spec, [], ["2023"]).columns[1]) == 2
    @test VE.pivot_details(t, spec, [nothing], []).columns[4] == [6]
    @test cells(VE.pivot_table((x = JLArray([1, 2, 2]),), layout(rows = [field("x")]))) == [[1, 1], [2, 2], ["Grand Total", 3]]

    m = Module(:PivotTest)
    Core.eval(m, :(t = $t))
    srv = VE.start_server(VE.Tracker(m))
    try
        ask(type; kw...) = (r = JSON.parse(VE._json(VE.handle_message(srv, JSON.json(merge(Dict("type" => type, "name" => "t"), layout(; kw...)))))); r["ok"] ? r["data"] : r["error"])
        path = [Dict("p" => layout(rows = [field("region")], values = [sales]))]
        @test !ask("describe"; path)["editable"]
        r = ask("slice"; path, r0 = 0, r1 = 2, c0 = 0, c1 = 9, sort = [Dict("col" => 1, "desc" => true)])
        @test r["rows"] == [["S", 6.0], ["missing", 6.0]] && r["ids"] == [["S"], [nothing]] && r["total"] == 4
        @test ask("slice"; path, r0 = 0, r1 = 9, c0 = 0, c1 = 9, heat = "all")["heat"]["levels"] == [[nothing, 0], [nothing, 1], [nothing, 1], [nothing, nothing]]
        # Shown again after a change in place, once the cache is emptied.
        Core.eval(m, :(t.sales[2] = 100))
        VE.on_tracker_change(srv, [], [], [], true)
        @test ask("slice"; path, r0 = 1, r1 = 2, c0 = 1, c1 = 2)["rows"] == [[104.0]]
        d = Dict("d" => Dict("spec" => path[1]["p"], "rows" => ["S"], "columns" => []))
        @test ask("describe"; path = [d])["nrows"] == 2
        @test ask("pivot_items"; field = field("region"), search = "s")["total"] == 2
        @test occursin("no column `zz`", ask("describe"; path = [Dict("p" => layout(rows = [field("zz")]))]))
        foreach(i -> ask("describe"; path = [Dict("p" => layout(rows = [field("n"; group = "bins", width = i)]))]), 1:20)
        @test count(startswith("pivot|"), keys(srv.tablecache)) <= VE.MAX_CACHED_PIVOTS
    finally
        VE.stop_server(srv)
    end
end

@testset "pages of trees" begin
    d = Dict(i => -i for i in 1:2500)
    pages = [VE.children(d, from) for from in (0, 1000, 2000)]
    @test [length(p["children"]) for p in pages] == [1000, 1000, 500]
    @test [p["from"] for p in pages] == [0, 1000, 2000]
    @test all(p -> p["total"] == 2500, pages)
    @test sort([parse(Int, c["label"]) for p in pages for c in p["children"]]) == 1:2500   # each once
    c = pages[3]["children"][end]
    @test VE.resolve_path(d, [c["step"]]) == -parse(Int, c["label"])
    @test VE.children(d, 1234)["from"] == 1000            # the page holding the entry
    @test VE.children(d, 99_999)["from"] == 2000          # the last page
    @test VE.children(d, -5)["from"] == 0
    @test VE.children(Dict(), 10)["from"] == 0
    @test length(VE.children(Dict(i => i for i in 1:2000), 5000)["children"]) == 1000

    s = Set(1:1500)
    @test sort([parse(Int, c["preview"]) for from in (0, 1000) for c in VE.children(s, from)["children"]]) == 1:1500
    t = ntuple(identity, 1500)
    c = VE.children(t, 1000)["children"][1]
    @test c["label"] == "1001" && VE.resolve_path(t, [c["step"]]) == 1001
    @test VE.describe(d; from = 2000)["from"] == 2000
end

@testset "sets show their elements" begin
    s = Set{Any}([1, "two", (a = 3, b = [4, 5])])
    @test VE.viewkind(s) === :tree && VE.sizestring(s) == "3 entries"
    c = VE.children(s)
    @test c["total"] == 3
    @test Set(ch["preview"] for ch in c["children"]) == Set(["1", "\"two\"", "(a = 3, b = [4, 5])"])
    steps = Dict(ch["preview"] => ch["step"] for ch in c["children"])
    union!(s, 100:300)                            # reorders the elements
    @test VE.resolve_path(s, [steps["\"two\""]]) == "two"
    @test VE.resolve_path(s, [steps["(a = 3, b = [4, 5])"], Dict("i" => 2)]) == [4, 5]
    delete!(s, "two")
    @test_throws VE.EntryGone VE.resolve_path(s, [steps["\"two\""]])

    @test VE.viewkind(Set([(a = 1,), (a = 2,)])) === :tree
    @test isempty(VE.children(Set())["children"])
    @test [ch["preview"] for ch in VE.children(BitSet([3, 1]))["children"]] == ["1", "3"]
    big = VE.children(Set(1:5000))
    @test big["total"] == 5000 && length(big["children"]) == VE.MAX_TREE_CHILDREN
    @test VE.describe(s)["kind"] == "tree"
end

@testset "vectors of different lengths aren't a table" begin
    nt = (a = [1], b = [1, 2, 3])
    @test VE.viewkind(nt) === :tree && VE.sizestring(nt) == "2"
    @test !VE.istabular(nt)
    @test [c["size"] for c in VE.children(nt)["children"]] == ["1", "3"]
    d = Dict(:a => [1], :b => [1, 2, 3])
    @test VE.viewkind(d) === :tree && VE.sizestring(d) == "2 entries"
    @test occursin("[1, 2, 3]", VE.preview(d))
    @test VE.viewkind(Dict(:a => [1, 2], :b => [3, 4])) === :table
    @test VE.viewkind((a = Int[], b = Int[])) === :table
end

@testset "edits of cells the window hasn't shown" begin
    m = Module(:ShownTest)
    Core.eval(m, :(v = collect(1:100); s = ["ok", "\xff"]; bad = "\xff"))
    t = VE.Tracker(m)
    srv = VE.start_server(t)
    try
        VE.scan!(t)
        set(name, row, old, value) = VE.handle_message(srv, JSON.json(Dict("type" => "set_cell", "name" => name,
            "row" => row, "col" => 0, "old" => old, "value" => value, "version" => VE.version_of(t, name))))
        m.v[1] = -7                       # the preview, and so the version, stays the same
        r = set("v", 1, 1, "5")
        @test !r["ok"] && occursin("changed since", r["error"]) && m.v[1] == -7
        @test set("v", 1, -7, "5")["ok"] && m.v[1] == 5
        @test set("s", 1, "ok", "new")["ok"]
        @test !set("s", 2, "\ufffd", "new")["ok"]
        @test !VE.editable(m, "bad", [], m.bad)

        # The windows hear of each edit, also if the preview stays the same.
        HTTP.WebSockets.open("ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"; headers = ["Origin" => "http://127.0.0.1:$(srv.port)"]) do ws
            next_of_type(type) = (while true; msg = JSON.parse(HTTP.WebSockets.receive(ws)); msg["type"] == type && return msg; end)
            next_of_type("hello")
            version = VE.version_of(t, "v")
            HTTP.WebSockets.send(ws, JSON.json(Dict("id" => 1, "type" => "set_cell", "name" => "v", "row" => 60, "col" => 0,
                "old" => 60, "value" => "0", "version" => version, "from" => "tab 1")))
            @test next_of_type("edited")["from"] == "tab 1"
            @test next_of_type("reply")["ok"] && VE.version_of(t, "v") == version && m.v[60] == 0
        end
    finally
        VE.stop_server(srv)
    end
end

@testset "typing numbers that don't fit the usual types" begin
    typed(text, a = Any[1]) = VE.set_cell!(a, 1, 0, text)
    @test typed("99999999999999999999") === Int128(99999999999999999999) && typed("-99_999_999_999_999_999_999") === -Int128(99999999999999999999)
    @test typed("0xffffffffffffffffffff") === 0xffffffffffffffffffff
    @test typed("1"^50) == parse(BigInt, "1"^50) && typed("1"^50) isa BigInt
    @test typed("99999999999999999999//3") == 33333333333333333333
    @test typed("9223372036854775807") === typemax(Int64)
    for text in ("1e400", "-1e400", "1_0e400", "1f99")
        @test_throws "too large for a number" typed(text)
    end
    # Text that only looks a bit like these.
    @test [typed(t) for t in ("Infinity", "inf", "1e400 m", "big\"1\"", "\"1e400\"")] == ["Infinity", "inf", "1e400 m", "big\"1\"", "1e400"]
    @test_throws "out of range for Int64" typed("99999999999999999999", [1])
    @test typed("1e400", ["a"]) == "1e400"
    @test_throws "only `missing` can be stored here" typed("5", [missing])
    @test_throws "only `nothing` can be stored here" typed("5", [nothing])
    @test typed("missing", [missing]) === missing
end

@testset "going to a row and column" begin
    m = Module(:GoToTest)
    Core.eval(m, quote
        v = collect(1:300)
        A = zeros(5, 250)
        o = $(OffsetArray(zeros(3, 4), -1:1, 10:13))
        cube = zeros(2, 3, 4)
        k = $(KeyedArray(zeros(3, 4); day = [Date(2024), Date(2025), Date(2026)], kind = [:a, :B, :b, Symbol("2")]))
        nums = $(KeyedArray(zeros(3, 3), ([1, 2, 4], Float32[0.1, 0.2, 0.3])))
        t = (x = [3, 1, 2], Name = ["c", "a", "b"], name = [1, 2, 3], var"1" = [0, 0, 0])
        endless = $(InfiniteArrays.OneToInf())
        text = "a"
    end)
    srv, ask, _ = asker(m)
    find(name, row, col = ""; more...) = (r = ask("find_cell", name, "row" => row, "col" => col, (string(k) => v for (k, v) in more)...); (r["row"], r["col"]))
    @test find("v", "300") == (299, nothing) && find("A", " 5 ", "250") == (4, 249) && find("A", "", "3") == (nothing, 2)
    @test_throws "there is no row 301. They go from 1 to 300" find("v", "301")
    @test_throws "there is no column 0" find("A", "1", "0")
    @test_throws "`x` isn't the number of a row" find("A", "x")
    # The indices of the array itself, also in a slice, whose dimensions can be swapped.
    @test find("o", "-1", "13") == (0, 3)
    @test_throws "They go from -1 to 1" find("o", "2")
    @test find("cube", "4", "2"; path = [Dict("s" => [1, 1, 1], "r" => 3, "c" => 2)]) == (3, 1)
    # Keys, as they are shown or nearly so, or else numbers.
    @test find("k", "2025-01-01", ":b") == (1, 2) && find("k", "3", "B") == (2, 1) && find("k", "", "A") == (nothing, 0)
    @test find("k", "", "2") == (nothing, 3) && find("k", "", "1") == (nothing, 0)
    @test_throws "there is no column `z`" find("k", "", "z")
    # If the keys are numbers, others aren't taken for an index.
    @test find("nums", "4", "0.2") == (2, 1) && find("nums", "2.0", "0.30") == (1, 2)
    @test_throws "no row has the key 3. They go from 1 to 4" find("nums", "3")
    # Names of columns, and the rows of a table where they are now.
    @test find("t", "1", "name") == (0, 2) && find("t", "", "NAME") == (nothing, 1) && find("t", "", "1") == (nothing, 3) && find("t", "", "2") == (nothing, 1)
    sorted = [Dict("col" => 0, "desc" => false)]
    filtered = [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => "greaterThan", "filter" => 1))]
    @test [find("t", string(i); sort = sorted)[1] for i in 1:3] == [2, 0, 1] && find("t", "3"; filter = filtered)[1] == 1
    @test_throws "row 2 is hidden by the filters" find("t", "2"; filter = filtered)
    @test_throws "there is no row 4" find("t", "4"; filter = filtered)
    @test_throws "They go from 1 to 10000" find("endless", "10001")
    @test_throws "not shown as a grid" find("text", "1")
end

@testset "a function for each type of message" begin
    @test issubset(VE.EDITS, keys(VE.HANDLERS)) && issubset(VE.VALUELESS, keys(VE.HANDLERS))
    # Every request that the page makes has one.
    page = read(joinpath(pkgdir(VE), "assets", "app.js"), String)
    requests = Set(m[1] for m in eachmatch(r"\brequest\('(\w+)'", page))
    @test "describe" in requests && issubset(requests, keys(VE.HANDLERS))
    m = Module(:Handlers)
    Core.eval(m, :(v = [1, 2]))
    srv, ask, _ = asker(m)
    @test VE.on_slice(srv, Dict("name" => "v", "r0" => 0, "r1" => 1, "c0" => 0, "c1" => 1))["rows"] == [[1]]
    @test_throws "unknown message type `nonsense`" ask("nonsense", "v")
end

@testset "cached tables are kept" begin
    # Otherwise a table that replaces one that is gone could get its `objectid`, and show its columns or order.
    m = Module(:KeptTables)
    Core.eval(m, :(c = Any[nothing]))
    srv, ask, _ = asker(m)
    path = [Dict("i" => 1)]
    sorted = "sort" => [Dict("col" => 0, "desc" => true)]
    @noinline function show_table()
        x = m.c[1] = [(a = 1,), (a = 2,)]
        @test ask("slice", "c", "path" => path, sorted)["rows"] == [[2], [1]]
        return WeakRef(x)
    end
    shown = show_table()
    entries = collect(srv.tablecache)
    @test length(entries) == 2 && all(e -> e.second[1] === shown.value, entries)
    entries = nothing
    m.c[1] = nothing                                  # by a task: no command, so the cache stays
    GC.gc()
    @test shown.value !== nothing
    m.c[1] = [(a = 3,), (a = 4,)]
    @test ask("slice", "c", "path" => path, sorted)["rows"] == [[4], [3]]
end

@testset "editing cells of slices and nested arrays" begin
    m = Module(:NestedCells)
    Core.eval(m, :(v = [0.1, 2.0]; A = zeros(Int, 2, 2, 2); u = Vector{Any}(undef, 1); d = Dict("k" => (w = v,))))
    srv, ask, _ = asker(m)
    set(name, path, row, old, value) = ask("set_cell", name, "path" => path, "row" => row, "col" => 0, "old" => old, "value" => value, "version" => VE.version_of(srv.tracker, name))
    set("A", [Dict("s" => [1, 1, 2], "r" => 2, "c" => 1)], 2, 0, "7")
    @test m.A[1, 2, 2] == 7 && sum(m.A) == 7
    set("d", [Dict("k" => VE._keyid(m.d, "k")), Dict("i" => 1)], 2, 2, "9")
    @test m.v == [0.1, 9.0]
    set("u", [], 1, "#undef", "1")
    @test m.u[1] === 1
end

@testset "changing many cells at once" begin
    cells(texts) = (k, m) -> texts[k][m]
    A = [1.0 2.0; 3.0 4.0; 5.0 6.0]
    VE.set_cells!(A, [3, 1], [1, 0], cells([["60", "50"], ["20", "1e1"]]))
    @test A == [10 20; 3 4; 50 60]
    @test_throws "row 3, column 1: `x` isn't a valid Float64. No cell was changed." VE.set_cells!(A, 1:3, [0], cells([["0"], ["0"], ["x"]]))
    @test_throws "row -1, column 9: " VE.set_cells!(OffsetArray([1 2; 3 4], -3, 7), 1:2, [1], cells([["5"], ["x"]]))
    @test_throws "no cell at row 1, column 3" VE.set_cells!(A, 1:3, [1, 2], Returns("0"))
    @test_throws "can't be empty" VE.set_cells!(A, 1:3, [0], Returns(nothing))
    @test_throws "too many cells" VE.set_cells!(zeros(Int8, 1001, 1000), 1:1001, 0:999, Returns("0"))
    @test_throws "no cells" VE.set_cells!(A, 1:0, [0], Returns("0"))
    @test A == [10 20; 3 4; 50 60]

    # What an empty cell is depends on the type.
    t = (m = [1, missing, 3], n = Union{Nothing,Int}[1, 2, 3], s = ["a", "b", "c"], x = Any[1, [2], "c"], both = Union{Missing,String}["a", "b", "c"])
    VE.set_cells!(t, 1:2, 0:4, Returns(nothing))
    @test isequal(t, (m = [missing, missing, 3], n = [nothing, nothing, 3], s = ["", "", "c"], x = Any[missing, missing, "c"], both = [missing, missing, "c"]))
    @test_throws "row 1, column a: a Symbol can't be empty" VE.set_cells!((a = [:a],), 1:1, [0], Returns(nothing))

    # The type of each value is kept where a column can hold any, and that of the array everywhere.
    x = Any[1f0, 0x01, "a", Date(2024)]
    VE.set_cells!(x, 1:4, [0], cells([["2"], ["3"], ["b"], ["2025-01-01"]]))
    @test x == Any[2f0, 0x03, "b", Date(2025)] && x[1] isa Float32 && x[2] isa UInt8 && x[4] isa Date
    b = [true, false]
    VE.set_cells!(b, 1:2, [0], cells([["FALSE"], ["TRUE"]]))
    @test b == [false, true]
    q = [1.0, 2.0]u"m"
    VE.set_cells!(q, 1:2, [0], Returns("5"))
    @test q == [5.0, 5.0]u"m"
    c = CategoricalArrays.categorical(["lo", "hi", "lo"])
    VE.set_cells!(c, 1:2, [0], cells([["hi"], ["lo"]]))
    @test c == ["hi", "lo", "lo"]
    @test_throws "row 2: `mid` isn't one of the values" VE.set_cells!(c, 1:2, [0], cells([["lo"], ["mid"]]))
    @test c == ["hi", "lo", "lo"]
    g = JLArray([1 2; 3 4; 5 6])
    VE.set_cells!(g, 2:3, 0:1, cells([["30", "40"], ["50", "60"]]))
    @test Array(g) == [1 2; 30 40; 50 60]

    # Values that are copied as code can't be pasted, as it isn't run.
    colors = [RGB(0.0, 0.0, 0.5), RGB(1.0, 0.0, 0.0)]
    @test_throws r"^row 1: `RGB.*` can't be read as a value of type RGB.*never runs code.*REPL instead\. No cell was changed\.$" VE.set_cells!(colors, 1:1, [0], Returns(repr(colors[2])))
    @test colors[1] == RGB(0.0, 0.0, 0.5)
    for (a, text) in (([Point(1, 2, [])], "Point(1.0, 2.0, String[])"), (Union{Missing,Point}[missing], "Main.Point(1.0, 2.0, String[])"), (Union{Int,Point}[1], "Point(1.0, 2.0, String[])"),
                      ([(1, 2)], "(1, 2)"), ([1 => 2], "1 => 2"), ([r"a"], "r\"a\""), ([Date(2024)], "Date(2024, 1, 1)"), ([1.0], "Dual{Nothing}(1.0,2.0)"))
        @test_throws "never runs code" VE.set_cells!(a, 1:1, [0], Returns(text))
    end
    @test_throws "`x` isn't a valid Union{Int64, " VE.set_cells!(Union{Int,Point}[1], 1:1, [0], Returns("x"))

    # An array can refuse a value that has the right type. Those stored before it are taken back.
    D = LinearAlgebra.Diagonal([1, 2, 3])
    @test_throws "No cell was changed" VE.set_cells!(D, 1:2, [0], cells([["7"], ["7"]]))
    @test D == LinearAlgebra.Diagonal([1, 2, 3])
    frozen = (a = [1, 2], b = 1:2)
    @test_throws "row 1, column b: can't change it" VE.set_cells!(frozen, 1:2, 0:1, Returns("7"))
    @test frozen.a == [1, 2]
    u = Vector{Any}(undef, 1)
    @test_throws "were changed before that" VE.set_cells!((a = u, b = 1:1), 1:1, 0:1, Returns("7"))
end

@testset "pasting, filling and clearing in the window" begin
    m = Module(:BulkEdits)
    Core.eval(m, :(t = (a = [3, 1, 2, 5], b = ["x", "y", "z", "w"], c = [1, missing, 3, 4]); M = [10i + j for i in 1:4, j in 1:5]; S = zeros(Int, 2, 2, 2); rows = [(a = 1,)]))
    srv, ask, _ = asker(m)
    set(name, r0, r1, cols, more...) = ask("set_cells", name, "range" => Dict("r0" => r0, "r1" => r1, "cols" => cols), "version" => VE.version_of(srv.tracker, name), more...)
    seen(cols, rows...) = "old" => Dict("cols" => cols, "rows" => collect(rows))
    set("M", 1, 3, [1, 2], "values" => [["1", "2"], ["3", "4"]], seen([1, 2], [0, 2, [22, 23]], [1, 3, [32, 33]]))
    @test m.M[2:3, 2:3] == [1 2; 3 4]
    # Only what fits. `cols` are those from the focused one on, which may be more than are pasted.
    before = copy(m.M)
    @test_throws "2×2 cells goes past the edge: from here on there is only room for 1×2" set("M", 3, 5, [3, 4], "values" => [["1", "2"], ["3", "4"]])
    @test_throws "room for 4×1" set("M", 0, 1, [4], "values" => [["1", "2"]])
    @test_throws "no longer exist" set("M", 3, 5, [0], "value" => "1")
    @test_throws "no longer exist" set("M", 0, 1, [5], "value" => "1")
    @test_throws "changed since" set("M", 0, 2, [0], "value" => "1", seen([0], [0, 1, [11]], [1, 2, [99]]))
    @test_throws ArgumentError set("M", 0, 2, [0, 1], "values" => [["1", "2"], ["3"]])
    @test m.M == before
    set("M", 0, 1, [3, 4, 0], "values" => [["7", "8"]])
    @test m.M[1, :] == [11, 12, 13, 7, 8]
    set("M", 0, 1, nothing, "value" => "0")                 # all columns, as of a wide matrix
    @test iszero(m.M[1, :]) && m.M[2:4, :] == before[2:4, :]
    set("S", 0, 2, [0], "path" => [Dict("s" => [1, 1, 2], "r" => 2, "c" => 1)], "value" => "9")
    @test m.S[1, :, 2] == [9, 9] && sum(m.S) == 18

    # In a sorted and filtered table, the rows that are shown: 1, 2 and 3, which are the second, third and first.
    view = ("sort" => [Dict("col" => 0, "desc" => false)], "filter" => [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => "lessThan", "filter" => 5))])
    set("t", 1, 3, [1, 2], "values" => [["p", nothing], ["q", "8"]], seen([1, 2], [0, 3, ["z", 3]], [1, 1, ["x", 1]]), view...)
    @test isequal(m.t, (a = [3, 1, 2, 5], b = ["q", "y", "p", "w"], c = [8, missing, missing, 4]))
    @test_throws "room for 1×1" set("t", 2, 4, [0], "values" => [["1"], ["2"]], view...)
    # Another row is in this place by now, with the same value in the column.
    @test_throws "changed since" set("t", 0, 1, [2], "value" => "1", seen([2], [0, 3, ["missing"]]), view...)
    # Sorting by the column that is changed doesn't move the rows halfway.
    set("t", 0, 3, [0], "values" => [["30"], ["20"], ["10"]], view...)
    @test m.t.a == [10, 30, 20, 5]

    @test_throws "can't be edited here" set("rows", 0, 1, [0], "value" => "1")
    @test_throws "changed since" ask("set_cells", "M", "range" => Dict("r0" => 0, "r1" => 1), "value" => "1", "version" => -1)
    srv.readonly = true
    @test_throws "read-only" set("M", 0, 1, [0], "value" => "1")
end

# A table whose type says that its columns can be renamed, but refuses a name.
mutable struct Renamable
    names::Vector{Symbol}
    cols::Vector{Vector{Int}}
end
VE.Tables.istable(::Type{Renamable}) = true
VE.Tables.columnaccess(::Type{Renamable}) = true
VE.Tables.columns(t::Renamable) = VE.ColumnTable(t.names, AbstractVector[t.cols...])
VE.canrename(::Renamable) = true
VE.renamecolumn!(t::Renamable, old::Symbol, new::Symbol) = new === :bad ? error("not this name") : replace!(t.names, old => new)

@testset "duplicating variables" begin
    m = Module(:Duplicates)
    Core.eval(m, :(v = [[1], [2]]; n = 1; s = "text"; p = $(Point(1, 2, ["a"])); f() = 1; const c = [1]; timer = (Timer(1e6),); tasks = [@async 1]; mods = [Base]))
    srv, ask, _ = asker(m)
    kinds(name) = ask("duplicate_kinds", name)
    duplicate(name, new, kind) = ask("duplicate", name, "value" => new, "kind" => kind)
    @test kinds("v") == ["alias", "copy", "deepcopy"] && kinds("p") == ["alias", "deepcopy"] && kinds("n") == kinds("s") == ["alias"]
    @test duplicate("v", " same ", "alias") == "same"
    @test m.same === m.v
    duplicate("v", "shallow", "copy")
    @test m.shallow !== m.v && m.shallow == m.v && m.shallow[1] === m.v[1]
    duplicate("v", "deep", "deepcopy")
    @test m.deep == m.v && m.deep[1] !== m.v[1]
    duplicate("p", "q", "deepcopy")
    @test m.q.tags == ["a"] && m.q.tags !== m.p.tags
    @test duplicate("n", "ɛ", "alias") == "ε"       # as Julia writes it
    @test getglobal(m, :ε) === 1
    duplicate("c", "notconst", "copy")
    @test !isconst(m, :notconst) && m.notconst == [1]
    @test issubset(["same", "shallow", "deep", "q", "notconst"], [d["name"] for d in ask("list", "v")])   # listed at once
    for name in ("n", "f", "c", "sum")
        @test_throws "already used" duplicate("v", name, "copy")
    end
    for name in ("end", "a b", "1a", "a.b", "true", "__", "a = 1", "a # b", "a\0")
        @test_throws "can't be the name" duplicate("v", name, "copy")
    end
    @test_throws "needs a name" duplicate("v", " ", "copy")
    @test_throws "can't be duplicated as `copy`" duplicate("p", "x", "copy")
    @test_throws "a timer or event inside" duplicate("timer", "x", "deepcopy")
    @test_throws "a task inside" duplicate("tasks", "x", "deepcopy")
    @test_throws "can't copy `mods`: deepcopy of Modules" duplicate("mods", "x", "deepcopy")
    @test_throws VE.VariableGone duplicate("gone", "x", "alias")
    srv.tracker.isidle = () -> false
    @test_throws VE.Busy duplicate("v", "x", "copy")
    srv.tracker.isidle = () -> true
    srv.readonly = true
    @test_throws "read-only" duplicate("v", "x", "copy")
    @test !isdefined(m, :x) && m.n === 1 && m.c == [1]
    close(m.timer[1])
end

@testset "a variable from a part of a tab" begin
    m = Module(:Extracts)
    df = DataFrames.DataFrame(a = [3, 1, 2, 5], b = ["x", "y", "z", "w"], c = [[1], [2], missing, [4]], k = CategoricalArrays.categorical(["p", "q", "p", "q"]), r = 1:4)
    M = [10i + j for i in 1:4, j in 1:5]
    Core.eval(m, :(df = $df; M = $M; v = [1, 2, 3]; r = 1:5; nt = (a = [3, 1], b = [[1], [2]]); rows = [(a = 1, b = "x", c = 2), (a = 2, b = "y", c = 3)];
        cube = $(reshape(collect(1:24), 2, 3, 4)); gpu = $(JLArray(M)); gpucube = $(JLArray(reshape(collect(1:24), 2, 3, 4))); off = $(OffsetArray(M, -3, 7)); S = $(sparse([1, 3], [2, 2], [1.5, 2.5]));
        named = $(NamedArrays.NamedArray([1 2; 3 4], (["a", "b"], ["c", "d"]))); dim = $(DimArray([1 2; 3 4], (X([10, 20]), Y([30, 40])))); inf = $(InfiniteArrays.cache(1:∞)); sub = view($df, [1, 2, 4], [:a, :b])))
    srv, ask, _ = asker(m)
    n = Ref(0)
    cells(r0, r1, cols = nothing) = ("part" => "cells", "range" => Dict("r0" => r0, "r1" => r1, "cols" => cols))
    version(name) = "version" => VE.version_of(srv.tracker, name)
    choices(name, more...) = [(d["shape"], d["kind"]) for d in ask("extract_info", name, "path" => [], version(name), more...)]
    function extract(name, kind, more...)
        new = ask("extract", name, "path" => [], version(name), "value" => "new$(n[] += 1)", "kind" => kind, more...)
        v = Base.invokelatest(getglobal, m, Symbol(new))
        # The type was foretold.
        told = ask("extract_info", name, "path" => [], version(name), more...)
        shape = get(Dict{String,Any}(p for p in more if p isa Pair), "shape", first(told)["shape"])
        @test only(d["type"] for d in told if d["kind"] == kind && d["shape"] == shape) == VE.typestring(v)
        return v
    end
    all = typemax(Int32)
    asc = [Dict("col" => 0, "desc" => false)]
    under_5 = [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => "lessThan", "filter" => 5))]
    none = [Dict("col" => 0, "model" => Dict("filterType" => "number", "type" => "lessThan", "filter" => 0))]

    # Columns of a table
    @test choices("df", cells(0, all, [0])...) == [(nothing, "alias"), (nothing, "copy")]
    @test extract("df", "alias", cells(0, all, [0])...) === m.df.a
    a = extract("df", "copy", cells(0, all, [0])...)
    @test a isa Vector{Int} && a == m.df.a && a !== m.df.a
    @test choices("df", cells(1, 3, [2])...) == [(nothing, "view"), (nothing, "copy"), (nothing, "deepcopy")]
    c = extract("df", "view", cells(1, 3, [2])...)
    @test c isa SubArray && parent(c) === m.df.c
    c = extract("df", "copy", cells(1, 3, [2])...)
    @test c isa Vector{Union{Missing,Vector{Int}}} && c[1] === m.df.c[2]
    c = extract("df", "deepcopy", cells(1, 3, [2])...)
    @test isequal(c, m.df.c[2:3]) && c[1] !== m.df.c[2]
    @test extract("df", "copy", cells(0, 2, [3])...) isa CategoricalArrays.CategoricalVector
    @test extract("df", "view", cells(0, 2, [0])..., "sort" => asc, "filter" => under_5) == [1, 2]
    @test extract("df", "copy", cells(0, all, [1])..., "filter" => under_5)::Vector{String} == ["x", "y", "z"]

    # Blocks, and all rows that are shown
    d = extract("df", "copy", cells(0, all)..., "sort" => asc, "filter" => under_5)
    @test d isa DataFrames.DataFrame && d.a == [1, 2, 3] && names(d) == names(df)
    d = extract("df", "view", cells(0, all, [1, 0])..., "filter" => under_5)
    @test d isa DataFrames.SubDataFrame && parent(d) === m.df && names(d) == ["b", "a"]
    @test extract("df", "copy", cells(1, 2, [0, 1])...) == DataFrames.DataFrame(a = [1], b = ["y"])
    @test extract("df", "deepcopy", cells(0, 1, [0, 2])...).c[1] !== m.df.c[1]
    @test choices("df", cells(0, 2, [0, 1])...) == [(nothing, "view"), (nothing, "copy")]
    @test size(extract("df", "copy", cells(0, all)..., "filter" => none)) == (0, 5)
    @test extract("sub", "copy", cells(0, 2)...) == DataFrames.DataFrame(a = [3, 1], b = ["x", "y"])
    x = extract("nt", "alias", cells(0, all)...)
    @test x.a === m.nt.a && x.b === m.nt.b
    x = extract("nt", "copy", cells(0, 1)...)
    @test x == (a = [3], b = [[1]]) && x.b[1] === m.nt.b[1]
    @test choices("rows", cells(0, 1, [0, 1])...) == [(nothing, "copy")]
    @test extract("rows", "copy", cells(0, 1, [0, 1])...) == [(a = 1, b = "x")] && extract("rows", "copy", cells(0, 1)...)::Vector == m.rows[1:1]
    @test extract("rows", "copy", cells(0, 2, [1])...) == ["x", "y"]

    # Which rows match
    mask = extract("df", "copy", "part" => "mask", "filter" => under_5)
    @test mask isa BitVector && mask == [true, true, true, false]
    @test extract("df", "copy", "part" => "mask", "filter" => none) == falses(4)

    # Arrays
    @test choices("M", cells(1, 3, [0])...) == [("vector", "view"), ("vector", "copy"), ("matrix", "view"), ("matrix", "copy")]
    x = extract("M", "copy", cells(1, 3, [0])..., "shape" => "vector")
    @test x isa Vector{Int} && x == [21, 31]
    @test extract("M", "copy", cells(1, 3, [0])..., "shape" => "matrix")::Matrix == [21; 31;;]
    @test extract("M", "copy", cells(1, 2)..., "shape" => "vector")::Vector == M[2, :]
    @test extract("M", "copy", cells(1, 2)..., "shape" => "matrix")::Matrix == M[2:2, :]
    x = extract("M", "view", cells(1, 3, [4, 0])...)
    x[1, 1] = 0
    @test m.M[2, 5] == 0
    @test extract("v", "copy", cells(1, 3)...) == [2, 3] && choices("v", cells(1, 3)...) == [(nothing, "view"), (nothing, "copy")]
    @test choices("r", cells(1, 3)...) == [(nothing, "copy")] && extract("r", "copy", cells(1, 3)...) === 2:3
    slice = "path" => [Dict("s" => [1, 1, 2], "r" => 2, "c" => 1)]
    @test extract("cube", "copy", slice, cells(0, 2)...)::Matrix == permutedims(m.cube[:, 1:2, 2])
    @test extract("gpu", "copy", cells(1, 3, [0, 1])...) isa JLArray && extract("gpu", "view", cells(1, 3, [0])..., "shape" => "vector") isa JLArray
    @test Array(extract("gpucube", "copy", slice, cells(0, 2)...)) == permutedims(m.cube[:, 1:2, 2])
    @test collect(extract("off", "copy", cells(1, 3, [0, 1])...)) == m.off[-1:0, 8:9]
    @test VE.axislabels(extract("named", "copy", cells(0, 1, [0, 1])..., "shape" => "matrix")).keys == (["a"], ["c", "d"])
    @test extract("dim", "copy", cells(0, 2, [1])..., "shape" => "vector") == m.dim[:, 2] isa DimArray
    @test nnz(extract("S", "copy", cells(0, 2, [0, 1])...)) == 1
    @test extract("S", "copy", "path" => [Dict("v" => "table")], cells(0, 1)...) == (row = [1], column = [2], value = [1.5])
    @test extract("inf", "copy", cells(0, 3)...) == [1, 2, 3]
    # From a block that is open in its own tab
    block = "path" => [Dict("rows" => [1, 2], "cols" => ["c", "a"], "sort" => [Dict("col" => "a", "desc" => false)])]
    d = extract("df", "view", block, cells(0, all)...)
    @test d isa DataFrames.SubDataFrame && parent(d) === m.df && d.a == [1, 2]
    @test choices("df", block, cells(0, all, [1])...) == [(nothing, "view"), (nothing, "copy")]

    # As a tab of a column, a row, or the rows behind a pivot table asks
    @test extract("df", "alias", cells(0, all, ["b"])...) === m.df.b
    @test_throws "no longer exist" choices("df", cells(0, all, ["gone"])...)
    @test_throws "no longer exist" choices("M", cells(0, all, ["b"])...)
    behind = "path" => [Dict("d" => Dict("spec" => Dict("rows" => [Dict("col" => "b")]), "rows" => ["x"], "columns" => []))]
    @test extract("df", "copy", behind, cells(0, all)...).a == [3]

    # Cells
    cell(steps...) = ("part" => "cell", "path" => Any[steps...])
    @test extract("M", "alias", cell(Dict("a" => [1, 2]))...) === 12
    @test extract("df", "alias", cell(Dict("t" => [2, 3]))...) === m.df.c[2]
    @test extract("df", "copy", cell(Dict("t" => [2, 3]))...) !== m.df.c[2]
    @test choices("df", cell(Dict("t" => [1, 2]))...) == [(nothing, "alias")]

    # What is refused
    new(name, kind, more...) = ask("extract", name, "path" => [], version(name), "value" => "x", "kind" => kind, more...)
    @test_throws "no longer exist" new("M", "copy", cells(0, 1, [9])...)
    @test_throws "can't share memory" new("rows", "view", cells(0, 1, [0, 1])...)
    @test_throws "already used" new("M", "copy", cells(0, 1)..., "value" => "df")
    @test_throws "changed since" new("M", "copy", cells(0, 1)..., "version" => -1)
    srv.tracker.isidle = () -> false
    @test_throws VE.Busy new("M", "copy", cells(0, 1)...)
    srv.tracker.isidle = () -> true
    srv.readonly = true
    @test_throws "read-only" new("M", "copy", cells(0, 1)...)
    @test !isdefined(m, :x)
end

@testset "a variable from a file" begin
    mktempdir() do dir
        HDF5.h5open(joinpath(dir, "data.h5"), "w") do file
            file["x"] = [10i + j for i in 1:4, j in 1:5]
            x = VE.showas(file["x"])
            @test [(d["shape"], d["kind"]) for d in VE.extract_choices(x, nothing, 1:2, [0])] == [("vector", "copy"), ("matrix", "copy")]
            @test VE.extract_cells(x, nothing, 2:3, [0])::Vector == [21, 31]
            @test VE.extract_cells(x, nothing, 2:3, [4, 0])::Matrix == [25 21; 35 31]
        end
    end
end

@testset "renaming variables" begin
    m = Module(:Renamed)
    Core.eval(m, :(v = [1, 2]; w = view(v, 1:1); const c = [3]; d::Union{Int,Nothing} = 1; used = 1; f() = v; gen = (i for i in 1:2)))
    srv, ask, _ = asker(m)
    srv.tracker.onchange = (a, c, r, cmd) -> VE.on_tracker_change(srv, a, c, r, cmd)
    rename(name, new) = ask("rename", name, "value" => new)
    get_(name) = Base.invokelatest(getglobal, m, name)
    defined(name) = Base.invokelatest(isdefinedglobal, m, name)
    v, c = m.v, m.c
    @test rename("v", " new ") == "new"
    @test get_(:new) === v && !defined(:v) && parent(m.w) === v
    @test_throws UndefVarError Base.invokelatest(m.f)
    names = [d["name"] for d in ask("list", "new")]
    @test "new" in names && !("v" in names)       # at once
    # A constant and a declared type stay.
    rename("c", "k")
    @test get_(:k) === c && !defined(:c) && Base.invokelatest(VE.declaration, m, :k) == "const"
    rename("d", "e")
    @test get_(:e) === 1 && !defined(:d) && Base.invokelatest(VE.declaredtype, m, :e) === Union{Int,Nothing}
    # Back to a name that had a declared type, or was a constant.
    rename("new", "d")
    rename("d", "c")
    @test get_(:c) === v && !Base.invokelatest(isconst, m, :c) && Base.invokelatest(VE.declaredtype, m, :c) === Any
    # Refused, which leaves everything as it was.
    for name in ("used", "c", "f", "sum")
        @test_throws "already used" rename("c", name)
    end
    @test_throws "can't be the name" rename("c", "a b")
    @test_throws "needs a name" rename("c", "")
    @test_throws VE.VariableGone rename("gone", "x")
    @test_throws VE.VariableGone rename("f", "x")
    srv.tracker.isidle = () -> false
    @test_throws VE.Busy rename("c", "x")
    srv.tracker.isidle = () -> true
    srv.readonly = true
    @test_throws "read-only" rename("c", "x")
    srv.readonly = false
    @test get_(:c) === v && !defined(:x)
    # What was read of it stays.
    VE.read_rows!(srv, "gen", m.gen)
    rename("gen", "gen2")
    @test only(srv.readrows).name == "gen2" && VE._readrows(srv, get_(:gen2)) == [1, 2]
end

@testset "deleting variables" begin
    m = Module(:Deletes)
    Core.eval(m, :(a = 1; b = "x"; kept = 2; const c = [1]; d::Int = 1; f() = a; struct S end))
    srv, ask, _ = asker(m)
    delete(names...) = ask("delete", nothing, "names" => collect(names))
    listed() = [d["name"] for d in ask("list", "a")]
    defined(name) = Base.invokelatest(isdefinedglobal, m, name)
    Base.invokelatest(m.f)
    srv.readonly = true
    @test_throws "read-only" delete("a")
    srv.readonly = false
    srv.tracker.isidle = () -> false
    @test_throws VE.Busy delete("a")
    srv.tracker.isidle = () -> true
    @test defined(:a)
    @test delete("a") == ["a"]
    @test !defined(:a) && listed() == ["b", "c", "d", "kept"]      # unlisted at once
    @test_throws UndefVarError Base.invokelatest(m.f)
    Core.eval(m, :(a = 5))
    @test Base.invokelatest(m.f) == 5
    # Several, of which one is gone. What the list doesn't show stays.
    @test delete("b", "c", "gone", "d", "d", "f", "S", "sum") == ["b", "c", "d"]
    @test !any(defined, (:b, :c, :d)) && all(defined, (:f, :S, :sum, :kept))
    @test delete("gone") == []
    # The names can be used for anything.
    Core.eval(m, :(c = "text"; d = "text"))
    @test Base.invokelatest(getglobal, m, :c) == Base.invokelatest(getglobal, m, :d) == "text" && !Base.invokelatest(isconst, m, :c)
    # The memory is freed, also that of a variable with a declared type.
    refs = map((:(big = zeros(1000)), :(typed::Vector{Float64} = zeros(1000)))) do ex
        Core.eval(m, :($ex; nothing))
        WeakRef(Base.invokelatest(getglobal, m, ex.args[1] isa Symbol ? ex.args[1] : ex.args[1].args[1]))
    end
    VE.scan!(srv.tracker)
    @test delete("big", "typed") == ["big", "typed"]
    GC.gc(); GC.gc()
    @test all(r -> r.value === nothing, refs)
end

@testset "renaming columns" begin
    m = Module(:Renames)
    Core.eval(m, :(nt = (a = [1, 2], b = [3, 4]); rows = [(a = 1,)]; M = [1 2; 3 4]))
    df = Core.eval(m, :(df = $(DataFrames.DataFrame(a = [3, 1, 2], b = ["x", "y", "z"]))))
    Core.eval(m, :(part = $(view(df, 1:2, :)); inside = Dict(:t => df); own = $(Renamable([:a, :b], [[1], [2]]))))
    srv, ask, _ = asker(m)
    rename(name, old, new, more...) = ask("rename_column", name, "old" => old, "value" => new, "version" => VE.version_of(srv.tracker, name), more...)
    can(name, more...) = ask("describe", name, more...)["canrename"]
    column = df.a
    @test can("df") && rename("df", "a", " first one ")["value"] == "first one"
    @test names(df) == ["first one", "b"] && df[!, 1] === column
    @test [c["name"] for c in ask("describe", "df")["columns"]] == ["first one", "b"]
    @test_throws "there already is a column `b`" rename("df", "first one", "b")
    @test_throws "needs a name" rename("df", "b", "  ")
    @test_throws "null character" rename("df", "b", "a\0")
    @test_throws "no column `a` any more" rename("df", "a", "c")
    @test_throws "changed since" ask("rename_column", "df", "old" => "b", "value" => "c", "version" => -1)
    @test rename("df", "b", "b")["value"] == "b" && names(df) == ["first one", "b"]
    # Inside another value, and a table of another type.
    step = only(ask("children", "inside")["children"])["step"]
    @test can("inside", "path" => [step])
    rename("inside", "b", "c", "path" => [step])
    @test names(df) == ["first one", "c"]
    @test can("own") && rename("own", "a", "z")["value"] == "z" && m.own.names == [:z, :b]
    @test_throws "can't rename `z`: not this name" rename("own", "z", "bad")
    # The names of these are in their type, or those of another table.
    for name in ("nt", "rows", "part")
        @test !can(name)
        @test_throws "can't be renamed here" rename(name, "a", "z")
    end
    @test !can("df", "path" => [Dict("rows" => [1, 2])])
    @test !haskey(ask("describe", "M"), "canrename")
    srv.tracker.isidle = () -> false
    @test_throws VE.Busy rename("own", "z", "y")
    srv.tracker.isidle = () -> true
    srv.readonly = true
    @test !can("df")
    @test_throws "read-only" rename("df", "c", "d")
    @test names(df) == ["first one", "c"] && m.own.names == [:z, :b]
end

@testset "editing fields of mutable structs" begin
    m = Module(:FieldTest)
    Core.eval(m, quote
        using Dates, Observables
        mutable struct Settings
            rate::Float64
            const id::Int
            @atomic count::Int
            label::String
            maybe::Union{Nothing,Int}
            any::Any
            day::Date
            unset::Vector{Int}
            Settings() = new(0.5, 1, 2, "a", nothing, 1, Date(2024))
        end
        mutable struct Checked
            n::Int
            twice::Int
        end
        function Base.setproperty!(c::Checked, name::Symbol, v)
            name === :n || error("only n can be set")
            v >= 0 || error("must not be negative")
            setfield!(c, :twice, 2v)
            return setfield!(c, :n, v)
        end
        mutable struct Hidden
            x::Int
        end
        Base.propertynames(::Hidden) = (:y,)
        struct Frozen
            n::Int
            inner::Settings
        end
        s = Settings()
        deep = Dict("k" => [Frozen(1, s)])
        checked = Checked(1, 2)
        hidden = Hidden(1)
        set = Set([s])
        obs = Observable(s)
        job = Task(() -> 1)
    end)
    t = VE.Tracker(m; isidle = () -> true)
    srv = VE.ExplorerServer(nothing, 0, "", t, VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    VE.scan!(t; full = true)
    ask(type, name, path; more...) = VE.handle_message(srv, JSON.json(Dict("type" => type, "name" => name, "path" => path, (String(k) => v for (k, v) in more)...)))
    at(T, field) = Dict("f" => Base.fieldindex(T, field))
    function set(name, path, text; old = ask("describe", name, path)["data"]["edittext"])
        return ask("set_field", name, path; value = text, old, version = VE.version_of(t, name))
    end
    S = m.Settings
    marked(name, path = []) = [c["label"] for c in ask("children", name, path)["data"]["children"] if get(c, "editable", false)]

    @test marked("s") == ["rate", "count", "label", "maybe", "any", "day"]
    @test [c["label"] for c in ask("describe", "s", [])["data"]["children"] if get(c, "editable", false)] == marked("s")
    r = set("s", [at(S, :rate)], "2")
    @test r["ok"] && r["data"]["value"] == 2 && m.s.rate === 2.0
    @test set("s", [at(S, :count)], "5")["ok"] && (@atomic m.s.count) == 5
    @test set("s", [at(S, :label)], "nothing\n b ")["ok"] && m.s.label == "nothing\n b "
    @test set("s", [at(S, :maybe)], "3")["ok"] && m.s.maybe === 3
    @test set("s", [at(S, :maybe)], "nothing")["ok"] && m.s.maybe === nothing
    @test set("s", [at(S, :day)], "2024-02-03")["ok"] && m.s.day == Date(2024, 2, 3)
    @test occursin("isn't a valid", set("s", [at(S, :rate)], "1 + 1")["error"]) && m.s.rate == 2

    # A field of any type keeps the type of its value if it can, and only takes literals.
    @test set("s", [at(S, :any)], "2")["ok"] && m.s.any === 2
    @test set("s", [at(S, :any)], "2.5")["ok"] && m.s.any === 2.5
    @test !set("s", [at(S, :any)], "exit()")["ok"] && m.s.any === 2.5
    @test set("s", [at(S, :any)], "\"7\"")["ok"] && m.s.any == "7"
    @test set("s", [at(S, :any)], "8")["ok"] && m.s.any == "8"
    m.s.any = :a
    @test set("s", [at(S, :any)], "b")["ok"] && m.s.any === :b
    m.s.any = Date(2024)
    @test set("s", [at(S, :any)], "2025-01-01")["ok"] && m.s.any === Date(2025)

    # Refused: a field that changed meanwhile, `const`, `#undef`, and what isn't a field.
    old = ask("describe", "s", [at(S, :rate)])["data"]["edittext"]
    m.s.rate = 9
    @test occursin("changed since", set("s", [at(S, :rate)], "1"; old)["error"]) && m.s.rate == 9
    @test !set("s", [at(S, :id)], "4"; old = "1")["ok"] && m.s.id == 1
    @test !ask("describe", "s", [at(S, :id)])["data"]["editable"]
    @test !set("s", [Dict("f" => 99)], "4"; old = "1")["ok"]
    @test !set("s", [], "4"; old = "1")["ok"]

    # Inside other values, also immutable ones, but not in a set or an observable.
    frozen = [Dict("k" => VE._keyid(m.deep, "k")), Dict("a" => [1])]
    @test isempty(marked("deep", frozen)) && !set("deep", [frozen; Dict("f" => 1)], "4"; old = "1")["ok"]
    @test marked("deep", [frozen; Dict("f" => 2)]) == marked("s")
    @test set("deep", [frozen; Dict("f" => 2); at(S, :rate)], "0.1")["ok"] && m.s.rate == 0.1
    element = [Dict("e" => VE._keyid(m.set, m.s))]
    @test isempty(marked("set", element)) && !set("set", [element; at(S, :rate)], "1"; old = "0.1")["ok"]
    for path in ([Dict("section" => "Value")], [at(typeof(m.obs), :val)])
        @test isempty(marked("obs", path)) && !set("obs", [path; at(S, :rate)], "1"; old = "0.1")["ok"]
    end
    @test isempty(marked("obs")) && isempty(marked("job")) && isempty(marked("hidden"))
    @test m.s.rate == 0.1

    # A type can check what is set.
    @test set("checked", [Dict("f" => 1)], "4")["ok"] && (m.checked.n, m.checked.twice) == (4, 8)
    @test occursin("must not be negative", set("checked", [Dict("f" => 1)], "-1")["error"]) && m.checked.n == 4
    @test occursin("only n can be set", set("checked", [Dict("f" => 2)], "1")["error"])

    # Fields of Julia's own objects aren't edited, also inside others, except for those made to hold a value.
    Core.eval(m, quote
        import Random
        mutable struct Guarded
            lock::ReentrantLock
            n::Int
        end
        guarded = Guarded(ReentrantLock(), 1)
        channel = Channel{Int}(1)
        buffer = IOBuffer("abc")
        rng = Random.MersenneTwister(1)
        ref = Ref(1)
        atomic = Threads.Atomic{Int}(1)
    end)
    VE.scan!(t; full = true)
    @test marked("guarded") == ["n"] && isempty(marked("guarded", [at(m.Guarded, :lock)]))
    @test all(name -> isempty(marked(name)), ["channel", "buffer", "rng"])
    @test !set("guarded", [at(m.Guarded, :lock), at(ReentrantLock, :havelock)], "1"; old = "0x00")["ok"] && !islocked(m.guarded.lock)
    @test !set("buffer", [at(typeof(m.buffer), :size)], "1000"; old = "3")["ok"] && m.buffer.size == 3
    @test marked("ref") == ["x"] && set("ref", [Dict("f" => 1)], "2")["ok"] && m.ref[] == 2
    @test marked("atomic") == ["value"] && set("atomic", [Dict("f" => 1)], "2")["ok"] && m.atomic[] == 2

    srv.readonly = true
    @test isempty(marked("s")) && occursin("read-only", set("s", [at(S, :rate)], "1"; old = "0.1")["error"])
end

@testset "editing values of dictionaries" begin
    D = Dictionaries
    m = Module(:DictValues)
    Core.eval(m, quote
        d = Dict("a" => 1, "b" => 2)
        any = Dict{Any,Any}(:x => "5", 2 => [1, 2], nothing => nothing, 1.5 => $(styled"{red:hi}"))
        id = IdDict([1] => 1.0)
        sorted = $(DataStructures.SortedDict("b" => 1, "a" => 2))
        ordered = $(DataStructures.OrderedDict("b" => 1, "a" => 2))
        fixed = Base.ImmutableDict("a" => 1)
        kwargs = pairs((a = 1,))
        indexed = pairs([1, 2])
        inline = [(p = pairs([1, 2]),)]
        inset = Set([Dict("a" => 1)])
        nested = (Dict("in" => Dict("deep" => 1)),)
        big = Dict(i => i for i in 1:2500)
        moved = Dict([1] => 1)
        dict = $(D.Dictionary(["b", "a"], [1, 2]))
        unset = $(similar(D.Dictionary(["b", "a"], [1, 2]), String))
        mapped = $(map(x -> x + 1, D.Dictionary(["b"], [1])))
        lazy = $(D.MappedDictionary{String,Int,typeof(-),Tuple{D.Dictionary{String,Int}}}(-, (D.Dictionary(["b"], [1]),)))
        filtered = $(D.filterview(>(1), D.Dictionary(["b", "a"], [1, 2])))
    end)
    srv, ask, _ = asker(m)
    entries(name, path = []; from = 0) = ask("children", name, "path" => path, "from" => from)["children"]
    marked(name, path = []; more...) = [c["label"] for c in entries(name, path; more...) if get(c, "editable", false)]
    at(name, label, path = []) = Any[path; only(c["step"] for c in entries(name, path) if c["label"] == label)]
    function set(name, path, text; old = ask("describe", name, "path" => path)["edittext"], more...)
        return ask("set_field", name, "path" => path, "value" => text, "old" => old, "version" => VE.version_of(srv.tracker, name), (string(k) => v for (k, v) in more)...)
    end

    # In place, and the value keeps its type.
    same = m.d
    @test Set(marked("d")) == Set(["\"a\"", "\"b\""]) && any(c -> get(c, "editable", false), ask("describe", "d")["children"])
    r = set("d", at("d", "\"a\""), "7")
    @test r["value"] == 7 && m.d === same && m.d == Dict("a" => 7, "b" => 2)
    @test_throws "isn't a valid" set("d", at("d", "\"a\""), "x")
    @test_throws "can't be converted" set("d", at("d", "\"a\""), "2.5")
    # From the tab of the value itself.
    path = at("d", "\"b\"")
    @test ask("describe", "d", "path" => path)["editable"]
    @test set("d", path, "3")["value"] == 3 && m.d["b"] == 3

    @test Set(marked("any")) == Set([":x", "nothing", "1.5"])
    set("any", at("any", ":x"), "6")
    set("any", at("any", "nothing"), "1")
    @test m.any[:x] === "6" && m.any[nothing] === 1
    set("any", at("any", "1.5"), "hi!"; styling = [Dict("text" => "hi", "from" => 0, "to" => 2, "set" => Dict("weight" => "bold"))])
    @test String(m.any[1.5]) == "hi!" && VE.face_info(m.any[1.5], 0, 3)["weight"] == "bold"
    for (name, label) in (("id", "[1]"), ("sorted", "\"b\""), ("ordered", "\"b\""), ("indexed", "1"), ("dict", "\"b\""))
        before = [c["label"] for c in entries(name)]
        set(name, at(name, label), "9")
        @test [c["label"] for c in entries(name)] == before && 9 in values(getglobal(m, Symbol(name)))
    end
    deep = at("nested", "\"in\"", [Dict("i" => 1)])
    set("nested", at("nested", "\"deep\"", deep), "5")
    @test m.nested[1]["in"]["deep"] == 5
    @test length(marked("big"; from = 2400)) == 500

    # What can't be set, or would be lost.
    for name in ("fixed", "kwargs", "unset", "lazy", "filtered")
        @test isempty(marked(name))
    end
    @test_throws "can't be edited" set("fixed", at("fixed", "\"a\""), "2"; old = "1")
    @test marked("mapped") == ["\"b\""]           # a copy with its own values
    @test isempty(marked("inset", [only(entries("inset"))["step"]]))
    # A changed key isn't found any more, and setting it would add an entry.
    push!(only(keys(m.moved)), 2)
    @test isempty(marked("moved"))

    # Refused if something else changed meanwhile.
    path = at("d", "\"a\"")
    m.d["a"] = 5
    @test_throws "entry changed since" set("d", path, "6"; old = "1")
    # An immutable dictionary inside another value is copied when it is read.
    inline = [Dict("i" => 1), Dict("f" => 1)]
    set("inline", at("inline", "1", inline), "9")
    @test m.inline[1].p[1] == 9
    srv.readonly = true
    @test isempty(marked("d"))
end

@testset "editing a cell in its own tab" begin
    A = Base.AnnotatedString
    m = Module(:OpenedCells)
    Core.eval(m, quote
        x = [$(styled"{red:ju}"), $(styled"{blue:lia}")]
        any = Any["5", 1, [1, 2], missing]
        cube = zeros(Int, 2, 3, 4)
        offset = $(OffsetArray([1.0, 2.0], -1:0))
        t = (a = [1, 2], b = ["x", "y"])
        rows = [(a = 1, b = "x")]
        fixed = 1:3
        lengths = [1.0, 2.0] .* $(u"m")
        cats = $(CategoricalArrays.categorical(["a", "b"]))
        nested = Dict(:k => [["a"]])
        tuple = (1, 2)
    end)
    srv, ask, edit = asker(m)
    at(i...) = [Dict("a" => collect(i))]
    editable(name, path) = ask("describe", name, "path" => path)["editable"]
    function set(name, path, text; old = ask("describe", name, "path" => path)["edittext"], more...)
        return ask("set_field", name, "path" => path, "value" => text, "old" => old, "version" => VE.version_of(srv.tracker, name), (string(k) => v for (k, v) in more)...)
    end
    # Styling, and the array stays the same one.
    array = m.x
    d = ask("describe", "x", "path" => at(2))
    @test d["editable"] && d["editkind"] == "string" && "bold" in d["facenames"]
    r = set("x", at(2), "lia!"; styling = [Dict("text" => "lia", "from" => 0, "to" => 1, "set" => Dict("weight" => "bold"))])
    @test r["value"] == "lia!" && m.x === array && String(m.x[2]) == "lia!" && String(m.x[1]) == "ju"
    @test VE.face_info(m.x[2], 0, 1)["weight"] == "bold" && VE.face_info(m.x[2], 1, 4)["inherit"] == ["blue"]
    # Text stays text, and other values are read as in a cell.
    set("any", at(1), "6")
    @test m.any[1] === "6"
    set("any", at(2), "2.5")
    @test m.any[2] === 2.5 && editable("any", at(4))
    # More dimensions, other indices, tables, units, categories and arrays inside others.
    set("cube", at(2, 3, 4), "7")
    @test m.cube[2, 3, 4] == 7 && sum(m.cube) == 7
    set("offset", at(2), "9")
    @test m.offset[0] == 9
    set("t", [Dict("t" => [2, 2])], "z\nz")
    @test m.t.b == ["x", "z\nz"]
    set("lengths", at(1), "3")
    @test m.lengths == [3.0, 2.0] .* u"m"
    # Categories are shown as fields, so they are only edited in the grid, unless that changes.
    editable("cats", at(1)) && (set("cats", at(1), "b"); @test m.cats == ["b", "b"])
    set("nested", [Dict("k" => VE._keyid(m.nested, :k)); at(1); at(1)], "b")
    @test m.nested[:k] == [["b"]]
    # Not where the grid can't be edited either.
    @test !editable("rows", [Dict("t" => [1, 2])]) && !editable("fixed", at(1)) && !editable("tuple", [Dict("i" => 1)])
    @test_throws "can't be edited" set("fixed", at(1), "2"; old = "1")
    @test_throws "isn't a valid" set("cube", at(1, 1, 1), "a")
    m.offset[0] = 1
    @test_throws "cell changed since" set("offset", at(2), "3"; old = "9.0")
    srv.readonly = true
    @test !editable("x", at(1))
end

@testset "nothing is read while a command runs" begin
    m = Module(:BusyTest)
    Core.eval(m, :(v = [1, 2]))
    idle = Ref(true)
    t = VE.Tracker(m; isidle = () -> idle[])
    srv = VE.start_server(t)
    t.onchange = (a, c, r, cmd) -> VE.on_tracker_change(srv, a, c, r, cmd)
    describe = JSON.json(Dict("type" => "describe", "name" => "v"))
    base = "127.0.0.1:$(srv.port)"
    Threads.@spawn VE._scanloop(t)
    try
        @test VE.handle_message(srv, describe)["ok"]
        idle[] = false
        r = VE.handle_message(srv, describe)
        @test !r["ok"] && r["busy"]
        @test HTTP.get("http://$base/data?token=$(srv.token)&name=v"; status_exception = false).status == 503
        # A window opened meanwhile connects, and gets the variables when the command ends.
        HTTP.WebSockets.open("ws://$base/ws?token=$(srv.token)"; headers = ["Origin" => "http://$base"]) do ws
            @test isempty(JSON.parse(HTTP.WebSockets.receive(ws))["vars"])
            idle[] = true
            u = JSON.parse(HTTP.WebSockets.receive(ws))
            @test u["command"] && [a["name"] for a in u["added"]] == ["v"]
        end
        # A command that ends quickly only delays the reply.
        idle[] = false
        Timer(_ -> idle[] = true, 0.05)
        @test VE.handle_message(srv, describe)["ok"]
    finally
        close(t.requests)
        VE.stop_server(srv)
    end
end

@testset "reopening the window shows edits made meanwhile" begin
    m = Module(:ReopenTest)
    Core.eval(m, :(rows = [(a = i,) for i in 1:20]))
    srv = VE.start_server(VE.Tracker(m))
    slice = JSON.json(Dict("type" => "slice", "name" => "rows", "r0" => 0, "r1" => 1, "c0" => 0, "c1" => 1))
    try
        for value in (1, 999)
            m.rows[1] = (a = value,)
            HTTP.WebSockets.open("ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"; headers = ["Origin" => "http://127.0.0.1:$(srv.port)"]) do ws
                HTTP.WebSockets.receive(ws)
                HTTP.WebSockets.send(ws, slice)
                @test JSON.parse(HTTP.WebSockets.receive(ws))["data"]["rows"] == [[value]]
            end
        end
    finally
        VE.stop_server(srv)
    end
end

@testset "variables where a debugger has stopped" begin
    main, inner = Module(:Outer), Module()
    Core.eval(main, :(x = 1; data = [1.0, 2.0]))
    Core.eval(inner, :(x = 5; v = $(main.data); inherited = 3))
    busy = Ref(false)
    current = Ref{Any}(nothing)
    stop() = current[] = VE.DebugSession("f at a.jl:1", inner, (n, v) -> n !== :inherited, () -> !busy[])
    srv = VE.ExplorerServer(nothing, 0, "", VE.Tracker(main; isidle = () -> !busy[]), VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    VE.scan!(srv.tracker)
    ask(type, name, more...) = VE.handle_message(srv, JSON.json(Dict{String,Any}("type" => type, "name" => name, more...)))
    here = "scope" => "locals"
    old_hook = VE.DEBUG_HOOK[]
    VE.DEBUG_HOOK[] = () -> current[]
    try
        @test !VE.sync_locals!(srv) && srv.locals === nothing && VE.hello_message(srv)["locals"] === nothing
        r = ask("describe", "x", here)
        @test !r["ok"] && r["gone"]
        stop()
        busy[] = true
        @test !VE.sync_locals!(srv)                          # a command runs: nothing is read
        busy[] = false
        @test VE.sync_locals!(srv) && !VE.sync_locals!(srv)
        l = VE.hello_message(srv)["locals"]
        @test l["title"] == "f at a.jl:1" && [v["name"] for v in l["vars"]] == ["v", "x"]
        # The same name in both scopes.
        @test ask("describe", "x")["data"]["text"] == "1" && ask("describe", "x", here)["data"]["text"] == "5"
        @test ask("describe", "x")["data"]["editable"] && !ask("describe", "x", here)["data"]["editable"]
        @test !ask("set_value", "x", here, "value" => "7", "version" => VE.version_of(srv.locals.tracker, "x"))["ok"] && inner.x == 5
        @test !ask("describe", "inherited", here)["ok"]
        # The program's own array changes.
        version = ask("describe", "v", here)["data"]["version"]
        @test ask("set_cell", "v", here, "row" => 1, "col" => 0, "value" => "9", "old" => 1, "version" => version)["ok"]
        @test main.data[1] == 9
        Core.eval(inner, :(y = 2))
        VE.sync_locals!(srv, :command)
        @test ask("describe", "y", here)["ok"]
        # The program goes on, and stops again.
        versions = srv.locals.tracker.nextversion
        current[] = nothing
        @test !VE.sync_locals!(srv) && srv.locals === nothing && ask("describe", "x")["ok"]
        stop()
        @test VE.sync_locals!(srv) && VE.version_of(srv.locals.tracker, "v") >= versions
        VE.DEBUG_HOOK[] = () -> error("changed internals")
        @test VE.debug_session() === nothing && VE.julia_idle()
    finally
        VE.DEBUG_HOOK[] = old_hook
    end
end

@testset "Infiltrator.jl" begin
    keyboard = Base.BufferStream()
    terminal = StreamTerminal(keyboard, IOBuffer(), IOBuffer())
    Infiltrator.TEST_TERMINAL_REF[] = terminal
    Infiltrator.TEST_REPL_REF[] = repl = REPL.LineEditREPL(terminal, false)
    repl.history_file = false
    until(f) = timedwait(f, 60; pollint = 0.01) === :ok
    idle() = (s = VE.debug_session(); s !== nothing && s.idle())
    names() = first.(VE.current_variables(VE.debug_session().mod, VE.debug_session().shown))
    # The test runs in the world it started in, which can't see these new variables.
    here(name) = Base.invokelatest(getglobal, VE.debug_session().mod, name)
    stored(name) = Base.invokelatest(isdefined, Infiltrator.get_store(), name)
    try
        @test VE.debug_session() === nothing
        data = [1, 2]
        program = Threads.@spawn infiltrated(data, 10)
        @test until(idle)
        s = VE.debug_session()
        @test startswith(s.title, "infiltrated at runtests.jl:") && sort(names()) == [:data, :k, :total]
        @test here(:data) === data
        # A command is seen to run, and what it defines is listed.
        write(keyboard, "begin; sleep(1); extra = 4; end\n")
        @test until(() -> !idle()) && VE.debug_session() === s
        @test until(() -> idle() && :extra in names())
        write(keyboard, "@exfiltrate total\n")
        @test until(() -> stored(:total)) && until(idle)
        write(keyboard, "@continue\n")
        @test fetch(program) == 13 && VE.debug_session() === nothing
        # The next stop has the new locals, and the safehouse.
        program = Threads.@spawn infiltrated([5], 1)
        @test until(idle) && VE.debug_session() !== s && here(:data) == [5]
        write(keyboard, "@toggle\n@continue\n")
        @test fetch(program) == 6
        # Disabled points don't stop.
        @test all(_ -> infiltrated([1], 1) == 2 && VE.debug_session() === nothing, 1:100)
    finally
        close(keyboard)
        Infiltrator.clear_disabled!()
        Infiltrator.TEST_TERMINAL_REF[] = Infiltrator.TEST_REPL_REF[] = nothing
    end
end

@testset "VS Code's debugger" begin
    F = FakeDebugger
    var(name, value) = (; name, value)
    boxed = Core.Box(); boxed.contents = 7
    a = [1, 2]
    frame = F.Frame([var(:a, a), var(:c, boxed), var(:empty, Core.Box()), var(Symbol("#self#"), sin)], 1, which(sin, (Float64,)))
    engine = F.Engine(frame, Channel{Any}(Inf))
    session = F.DebugSession(engine, [])
    dispatcher = F.MsgDispatcher(Dict("evaluate" => F.Handler(params -> (session, params))))
    main = Module(:Program)
    Core.eval(main, :(top = $a))
    old = VE.VSCODE[]
    waiting() = (t = @async take!(engine.next_cmd); yield(); t)
    try
        VE.VSCODE[] = nothing
        VE.attach_vscode!()                                  # not in the debug console
        @test VE.VSCODE[] === nothing && VE.vscode_paused() === nothing
        # The task that handles a message has the session among what it captured.
        wait(@async (dispatcher; VE.attach_vscode!()))
        @test VE.VSCODE[].session === session
        srv = VE.ExplorerServer(nothing, 0, "", VE.Tracker(main), VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
        previews() = Dict(v["name"] => v["preview"] for v in VE.snapshot(srv.locals.tracker))
        @test !VE.julia_idle() && !VE.sync_locals!(srv) && srv.locals === nothing     # it runs
        waiting()
        @test VE.julia_idle() && VE.sync_locals!(srv)
        @test previews() == Dict("a" => "[1, 2]", "c" => "7") && srv.locals.session.title == "sin at prog.jl:11"
        @test !VE.sync_locals!(srv)
        a[1] = 5                                             # as from the debug console
        @test !VE.sync_locals!(srv) && previews()["a"] == "[5, 2]"
        # A step in the same function, and then one into another.
        child = srv.locals
        put!(engine.next_cmd, :next)
        yield()
        @test !VE.julia_idle()
        frame.pc = 2
        frame.vars = [var(:a, a), var(:d, 1)]
        waiting()
        @test VE.sync_locals!(srv) && srv.locals === child && previews() == Dict("a" => "[5, 2]", "d" => "1")
        @test child.session.title == "sin at prog.jl:12"
        engine.frame = F.Frame([var(:z, "new")], 1, main)
        @test VE.sync_locals!(srv) && srv.locals !== child && previews() == Dict("z" => "\"new\"")
        @test srv.locals.session.title == "prog.jl:11"
        # No locals at top level, and the end of the program.
        engine.frame = F.Frame([], 1, main)
        @test !VE.sync_locals!(srv) && srv.locals === nothing && VE.julia_idle()
        session.debug_engine = nothing
        @test VE.vscode_paused() === nothing && VE.debug_session() === nothing
    finally
        VE.VSCODE[] = old
        close(engine.next_cmd)
    end
end

@testset "Pluto notebooks" begin
    @test VE.pluto_workspace() === nothing && !VE.pluto_busy()
    @test VE._shown_module(nothing) === Main
    # What Pluto does for each run: a new module, which imports the variables that stay.
    bump(id) = Core.eval(Main, Expr(:module, true, Symbol("workspace#", id), Expr(:block)))
    Core.eval(Main, :(module PlutoRunner
        const moduleworkspace_count = Ref(1)
        const cell_runtimes = Dict{Int,Any}()
    end))
    runner = @invokelatest Main.PlutoRunner
    # Only the `stdout` that Pluto sets for a cell means that one runs, not the one of `--color=yes`.
    redirect_stdout(() -> @test(!VE.pluto_busy()), IOContext(stdout, :color => true))
    redirect_stdout(() -> @test(VE.pluto_busy() && !VE.julia_idle()), IOContext(stdout, :color => true, :is_pluto => false))
    @test !VE.pluto_busy()
    bump(1)
    first_ws = VE.pluto_workspace()
    Core.eval(first_ws, :(x = 1; v = [1, 2]; gone = 3; struct Foo end; foo = Foo(); import Base.MathConstants: golden))
    t = VE.Tracker(first_ws)
    names_() = sort!([i["name"] for i in VE.snapshot(t)])
    @test VE.follow_pluto!(t) && !VE.follow_pluto!(t)
    VE.scan!(t)
    @test names_() == ["foo", "gone", "v", "x"]
    @test VE.typestring(something(VE.lookup(t, "foo"))) == "Foo"
    for id in 2:3
        bump(id)
        runner.moduleworkspace_count[] = id
        ws = VE.pluto_workspace()
        for n in (:x, :v, :foo)
            Core.eval(ws, :(import ..$(Symbol("workspace#", id - 1)).$n))
        end
        id == 3 && Core.eval(ws, :(y = 2))
        @test VE.follow_pluto!(t) && t.mod === ws
        VE.scan!(t)
    end
    @test names_() == ["foo", "v", "x", "y"]
    # A cell that only changes an array in place counts as a run too.
    runner.cell_runtimes[1] = 0x01
    @test VE.follow_pluto!(t) && !VE.follow_pluto!(t)
    # The notebook is shown unless `Main` or another module is asked for.
    @test VE._shown_module(nothing) === t.mod && VE._shown_module(first_ws) === t.mod
    @test VE._shown_module(Main) === Main && VE._shown_module(VE) === VE
    @test VE._sameshown(first_ws, t.mod) && !VE._sameshown(Main, t.mod)
    host = VE.Tracker(Main)
    @test VE.follow_pluto!(host) && !VE.follow_pluto!(host) && host.mod === Main
end

@testset "Electron without X11" begin
    wayland = ["--ozone-platform=wayland"]
    @test VE._display_args(Dict("DISPLAY" => ":0", "WAYLAND_DISPLAY" => "wayland-0")) == String[]
    @test VE._display_args(Dict("WAYLAND_DISPLAY" => "wayland-0")) == (Sys.islinux() ? wayland : String[])
    @test VE._display_args(Dict("DISPLAY" => "", "WAYLAND_DISPLAY" => "wayland-0")) == (Sys.islinux() ? wayland : String[])
    @test VE._display_args(Dict{String,String}()) == String[]
end

@testset "precompile workload" begin
    # Errors come back as replies, so a workload that broke would only compile less.
    replies = VE._workload(VE.WorkloadVariables)
    @test length(replies) > 50
    @test [r["error"] for r in replies if !r["ok"]] == []
end

@testset "browser page" begin
    page = VE._redirect_page("http://127.0.0.1:1/?token=abc")
    @test occursin("url=http://127.0.0.1:1/?token=abc", read(page, String))
    @test !occursin("abc", basename(page))
    Sys.isunix() && @test filemode(dirname(page)) & 0o077 == 0
end

@testset "saving and loading JLD2 files" begin
    m = Module(:SaveTest)
    shared = [1.0, 2.0]
    Core.eval(m, quote
        a = $shared
        holder = Any[$shared]
        tbl = (x = [1, 2], y = ["p", missing])
        point = $(Point(1, 2, ["t"]))
        gpu = $(JLArray([1, 2, 3]))
        job = $(Task(() -> 1))
        f(x) = x
    end)
    Core.eval(m, :($(Symbol("a/b")) = 1))
    file = joinpath(mktempdir(), "x.jld2")
    result = VE.write_jld2(file, VE.current_variables(m))
    @test sort(result.saved) == ["a", "gpu", "holder", "point", "tbl"]
    @test sort([s["name"] for s in result.skipped]) == ["a/b", "job"]
    @test sort(VE.jld2_names(file)) == sort(result.saved)

    (; vars, skipped) = VE.read_jld2(file)
    d = Dict(vars)
    @test isempty(skipped)
    @test d[:a] == shared && d[:holder][1] === d[:a]     # still one array
    @test isequal(d[:tbl], Core.eval(m, :tbl)) && d[:point].tags == ["t"]
    @test d[:gpu] isa Vector{Int} && d[:gpu] == 1:3
    @test !VE._isrebuilt(d[:point])

    # A task inside a value crashes Julia once it is loaded, so it is neither saved nor loaded.
    waiting, failed = Channel{Int}(1), Channel{Int}(_ -> error("no"), 1)
    putter = @async (put!(waiting, 1); put!(waiting, 2))
    @test timedwait(() -> !isempty(waiting.cond_put.waitq) && !isopen(failed), 30) == :ok
    idle = Channel{Int}(2)
    put!(idle, 5)
    vars = [:failed => failed, :idle => idle, :list => Any[Dict(1 => putter)], :none => Task[], :waiting => waiting]
    result = VE.write_jld2(file, vars)
    @test result.saved == ["idle", "none"] && [s["name"] for s in result.skipped] == ["failed", "list", "waiting"]
    @test all(s -> occursin("task inside", s["reason"]), result.skipped)
    # A file that was made in another way can have them.
    VE._quietly(() -> VE.JLD2.jldopen(io -> foreach(((k, v),) -> io[String(k)] = v, vars), file, "w"))
    (; vars, skipped) = VE.read_jld2(file)
    GC.gc()
    @test first.(vars) == [:idle, :none] && take!(vars[1][2]) == 5 && vars[2][2] isa Vector{Task}
    @test [s["name"] for s in skipped] == ["failed", "list", "waiting"]
    @test all(s -> occursin("task inside", s["reason"]), skipped)
    @test take!(waiting) == 1 && take!(waiting) == 2       # lets the task finish

    # Files, streams, processes and timers are saved with a warning, and closed once loaded.
    path = joinpath(mktempdir(), "text")
    write(path, "hello")
    io, out, timer, async = open(path), open(path * "2", "w"), Timer(1000), Base.AsyncCondition()
    lowlevel = Base.Filesystem.open(path, Base.JL_O_RDONLY)
    server = Sockets.listen(Sockets.localhost, 0)
    process = open(`$(Base.julia_cmd()) --startup-file=no -e "read(stdin)"`, "r+")
    vars = [:async => Any[async], :file => Any[io, out], :fine => (ReentrantLock(), IOBuffer("a"), r"a", devnull), :io => io,
        :lowlevel => Ref(lowlevel), :none => IOStream[], :process => Dict(1 => process), :server => [server],
        :streams => [Sockets.UDPSocket(), Pipe()], :task => (io, putter, io), :timer => (1, timer)]
    result = VE.write_jld2(file, vars)
    @test only(result.skipped)["name"] == "task" && occursin("task inside", only(result.skipped)["reason"])
    @test [w["name"] for w in result.warnings] == ["async", "file", "io", "lowlevel", "process", "server", "streams", "timer"]
    @test [w["reason"] for w in result.warnings[2:3]] == ["it has a file stream inside", "it is a file stream"]
    @test isopen(io) && isopen(out) && isopen(timer) && isopen(server) && read(io, String) == "hello"     # those saved are as they were
    (; vars, skipped) = VE.read_jld2(file)
    @test isempty(skipped) && length(vars) == 10
    d = Dict(vars)
    # Using the files, or closing any, crashed Julia.
    @test !any(isopen, [d[:file]; d[:io]; d[:lowlevel][]; d[:timer][2]; d[:async]])
    foreach(x -> @test_throws(ArgumentError, close(x)), [d[:server]; d[:streams]])
    @test_throws ArgumentError write(d[:file][2], "a")
    @test eof(d[:file][1])
    @test_throws Exception read(d[:lowlevel][])
    foreach(close, [d[:file]; d[:io]; d[:lowlevel][]; d[:timer][2]; d[:async]])
    kill(d[:process][1])
    foreach(x -> sprint(show, MIME"text/plain"(), x), values(d))
    d = nothing
    GC.gc()
    foreach(close, (io, out, lowlevel, timer, async, server, process))

    # What is of no use in another process is dropped, once for each value.
    VE.afterload!(d::Drawn) = (push!(d.calls, length(d.screens)); empty!(d.screens); nothing)
    drawn = Drawn([1, 2], Int[])
    VE.write_jld2(file, [:x => Dict("k" => (Any[drawn], drawn))])
    list, same = only(VE.read_jld2(file).vars)[2]["k"]
    @test list[1] === same && isempty(same.screens) && same.calls == [2] && length(drawn.screens) == 2

    # A value can say what is needed to display it.
    VE.loadhint(d::Drawn) = isempty(d.screens) ? "do this" : nothing
    @test VE._loadhints([:b => [same], :a => (1, same), :c => drawn, :d => 1]) == ["To display a and b, do this."]
    m = Module(:HintTest)
    srv = VE.start_server(VE.Tracker(m; isidle = () -> true))
    try
        @test VE.load_variables!(srv, file)["hints"] == ["To display x, do this."]
        @test VE.fix_variables!(srv)["hints"] == []
    finally
        VE.stop_server(srv)
    end

    # Groups become dictionaries.
    VE.JLD2.jldopen(io -> (io["g/x"] = 1; io["g/h/y"] = 2), file, "w")
    @test VE.read_jld2(file).vars == [:g => Dict("x" => 1, "h" => Dict("y" => 2))]

    # Packages that the file needs are loaded. Another process writes it, so that this one
    # doesn't have them yet.
    pkgs = mktempdir()
    for p in ("SavedTypesA", "SavedTypesB")
        mkpath(joinpath(pkgs, p, "src"))
        write(joinpath(pkgs, p, "src", "$p.jl"), "module $p\nmutable struct T; x::Any; end\nend")
    end
    code = """
        push!(LOAD_PATH, $(repr(pkgs)))
        import VariableExplorer, SavedTypesA, SavedTypesB
        VariableExplorer.write_jld2($(repr(file)), [:a => SavedTypesA.T([1, missing]), :nested => Any[SavedTypesB.T(2)]])
        """
    run(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`)
    rm(joinpath(pkgs, "SavedTypesB"); recursive = true)
    push!(LOAD_PATH, pkgs)
    try
        r = VE.read_jld2(file)
        @test r.packages == ["SavedTypesA"] && r.missing_packages == ["SavedTypesB"]
        a = Dict(r.vars)[:a]
        @test !VE._isrebuilt(a) && string(typeof(a)) == "SavedTypesA.T" && isequal(a.x, [1, missing])
        @test isempty(VE.read_jld2(file).packages)         # loaded already
        @test [first(v) for v in VE.read_jld2(file, ["nested"]).vars] == [:nested]

        # Variables with made-up types are fixed once their types can be found.
        nested = Dict(r.vars)[:nested]
        @test VE._isrebuilt(nested) && VE._isrebuilt(Dict(:k => (1, nested))) && !VE._isrebuilt(Any[1, "a", [missing], a])
        m = Module(:FixTest)
        t = VE.Tracker(m; isidle = () -> true)
        srv = VE.start_server(t)
        t.onchange = (a, c, r, cmd) -> VE.on_tracker_change(srv, a, c, r, cmd)
        try
            load() = VE.load_variables!(srv, cp(file, joinpath(mktempdir(), "upload.jld2")); replace = true, keep = true)
            @test load()["rebuilt"] == ["nested"] && VE.hello_message(srv)["standins"] == ["nested"]
            kept = only(srv.standins).file
            @test isfile(kept)
            # It is known by its new name, and found in the file by the old one.
            rename(name, new) = VE.dispatch(srv, "rename", Dict{String,Any}("name" => name, "value" => new))
            rename("nested", "other")
            @test VE.standin_names(srv) == ["other"] && isfile(kept)
            @test VE.fix_variables!(srv)["left"] == ["other"]
            rename("other", "nested")
            r = VE.fix_variables!(srv)
            @test isempty(r["fixed"]) && r["left"] == ["nested"] && r["missing_packages"] == ["SavedTypesB"]
            # Set to something else: it is left alone, and the file isn't needed any more.
            Core.eval(m, :(nested = 5))
            VE.scan!(t)
            @test isempty(srv.standins) && !ispath(kept)
            @test isempty(VE.fix_variables!(srv)["fixed"]) && Core.eval(m, :nested) == 5
            # The package is added.
            load()
            kept = only(srv.standins).file
            Core.eval(m, :(a = 7))
            rename("nested", "other")
            mkpath(joinpath(pkgs, "SavedTypesB", "src"))
            write(joinpath(pkgs, "SavedTypesB", "src", "SavedTypesB.jl"), "module SavedTypesB\nmutable struct T; x::Any; end\nend")
            res = HTTP.post("http://127.0.0.1:$(srv.port)/fix?token=wrong"; status_exception = false)
            @test res.status == 403
            srv.readonly = true
            @test HTTP.post("http://127.0.0.1:$(srv.port)/fix?token=$(srv.token)"; status_exception = false).status == 403
            srv.readonly = false
            res = HTTP.post("http://127.0.0.1:$(srv.port)/fix?token=$(srv.token)")
            r = JSON.parse(String(res.body))
            @test r["fixed"] == ["other"] && isempty(r["left"]) && r["packages"] == ["SavedTypesB"]
            @test string(typeof(Core.eval(m, :other)[1])) == "SavedTypesB.T" && Core.eval(m, :a) == 7
            @test isempty(srv.standins) && !ispath(kept)
        finally
            VE.stop_server(srv)
        end
    finally
        filter!(!=(pkgs), LOAD_PATH)
    end

    # A package that is only a dependency of another in the environment, as Makie is of CairoMakie.
    env = mktempdir()
    ids = Dict("SavedTypesOuter" => "7a0f3c52-7f0e-4c57-9a43-0d5a7c3d1b01", "SavedTypesInner" => "7a0f3c52-7f0e-4c57-9a43-0d5a7c3d1b02")
    for (p, code) in ("SavedTypesOuter" => "import SavedTypesInner", "SavedTypesInner" => "struct T; x::Any; end\n@enum E one two\nstruct P{X}; x::Any; end")
        mkpath(joinpath(env, p, "src"))
        write(joinpath(env, p, "src", "$p.jl"), "module $p\n$code\nend")
    end
    write(joinpath(env, "Project.toml"), "[deps]\nSavedTypesOuter = \"$(ids["SavedTypesOuter"])\"\n")
    write(joinpath(env, "Manifest.toml"), """
        manifest_format = "2.0"
        [[deps.SavedTypesInner]]
        path = "SavedTypesInner"
        uuid = "$(ids["SavedTypesInner"])"
        [[deps.SavedTypesOuter]]
        deps = ["SavedTypesInner"]
        path = "SavedTypesOuter"
        uuid = "$(ids["SavedTypesOuter"])"
        """)
    code = """
        push!(LOAD_PATH, $(repr(env)))
        import VariableExplorer, SavedTypesOuter
        (; T, P, one) = SavedTypesOuter.SavedTypesInner
        VariableExplorer.write_jld2($(repr(file)), [:a => T((1, "b")), :p => P{one}(1), :types => Any[Tuple, NTuple]])
        """
    run(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`)
    push!(LOAD_PATH, env)
    m = Module(:NewTypesTest)
    srv = VE.start_server(VE.Tracker(m; isidle = () -> true))
    world = Base.get_world_counter()
    try
        r = VE.read_jld2(file)
        @test r.packages == ["SavedTypesInner"] && isempty(r.missing_packages) && isempty(r.skipped)
        a = Dict(r.vars)[:a]
        @test !VE._isrebuilt(a) && string(typeof(a)) == "SavedTypesInner.T" && a.x == (1, "b")
        @test VE._indirect_package("NoSuchPackage") === nothing
        # Showing the type of `p` calls a method that the package defined when the file was read, as
        # for a figure of CairoMakie. A request runs in the world from before that.
        result = Base.invoke_in_world(world, VE.load_variables!, srv, file)
        @test sort(result["loaded"]) == ["a", "p", "types"] && isempty(result["rebuilt"])
    finally
        VE.stop_server(srv)
        filter!(!=(env), LOAD_PATH)
    end
    @test VE._reason(StackOverflowError()) == "it is nested too deeply"

    # Variables are set as in the REPL: constants and declared types are respected.
    m = Module(:LoadTest)
    Core.eval(m, :(const c = 1; n::Int = 2; f() = 1))
    result = VE.assign_variables!(m, [:new => shared, :c => 2, :n => 3.0, :f => 1])
    @test result.loaded == ["new", "n"]
    @test [s["name"] => s["reason"] for s in result.skipped] == ["c" => "it is a constant", "f" => "it is a constant"]
    @test Core.eval(m, :new) === shared && Core.eval(m, :n) === 3
    @test only(VE.assign_variables!(m, [:n => "text"]).skipped)["name"] == "n"

    # Over HTTP.
    m = Module(:SaveServerTest)
    Core.eval(m, :(v = [1, 2, 3]; s = "text"))
    t = VE.Tracker(m; isidle = () -> true)
    srv = VE.start_server(t)
    base = "http://127.0.0.1:$(srv.port)"
    folder = ""
    url(path, q...) = "$base$path?" * HTTP.escapeuri(Dict{String,String}("token" => srv.token, q...))
    post(path, body, q...) = HTTP.post(url(path, q...), [], body; status_exception = false)
    get(path, q...) = HTTP.get(url(path, q...); status_exception = false)
    try
        VE.scan!(t; full = true)
        @test HTTP.post("$base/save?token=wrong", [], ""; status_exception = false).status == 403
        @test HTTP.post("$base/load?token=wrong", [], ""; status_exception = false).status == 403
        @test HTTP.get("$base/saved?token=wrong"; status_exception = false).status == 403
        @test get("/save").status == 405 && get("/load").status == 405

        r = post("/save", "")
        info = JSON.parse(String(r.body))
        @test r.status == 200 && sort(info["saved"]) == ["s", "v"] && isempty(info["skipped"])
        @test info["filename"] == "variables.jld2" && info["dir"] == pwd()
        folder = dirname(srv.saved[2])
        @test get("/saved", "id" => "wrong").status == 404
        r = get("/saved", "id" => info["id"], "filename" => info["filename"])
        saved = r.body
        @test r.status == 200 && occursin("filename=\"variables.jld2\"", HTTP.header(r, "Content-Disposition"))
        @test timedwait(() -> !ispath(folder), 5) === :ok
        @test get("/saved", "id" => info["id"]).status == 404          # only once

        info = JSON.parse(String(post("/save", "[\"v\"]").body))
        @test info["saved"] == ["v"] && info["filename"] == "v.jld2"
        # Only some of them, which still share what they shared.
        Core.eval(m, :(same = v))
        VE.scan!(t; full = true)
        info = JSON.parse(String(post("/save", "[\"same\",\"v\"]").body))
        @test sort(info["saved"]) == ["same", "v"] && info["filename"] == "variables.jld2"
        vars = Dict(VE.read_jld2(srv.saved[2]).vars)
        @test sort!(collect(keys(vars))) == [:same, :v] && vars[:same] === vars[:v] == [1, 2, 3]
        @test post("/save", "[\"v\",\"gone\"]").status == 404
        @test post("/save", "[]").status == 400 && post("/save", "not JSON").status == 400

        # Nothing is replaced without asking.
        Core.eval(m, :(v[1] = 99))
        r = post("/load", saved)
        @test r.status == 409 && sort(JSON.parse(String(r.body))["existing"]) == ["s", "v"]
        @test Core.eval(m, :v) == [99, 2, 3]
        before = VE.version_of(t, "v")
        r = post("/load", saved, "replace" => "1")
        @test r.status == 200 && sort(JSON.parse(String(r.body))["loaded"]) == ["s", "v"]
        @test Core.eval(m, :v) == [1, 2, 3] && VE.version_of(t, "v") > before

        r = post("/load", "not a JLD2 file")
        @test r.status == 400 && occursin("isn't a JLD2 file", String(r.body))

        t.isidle = () -> false
        @test post("/save", "").status == 503 && post("/load", saved, "replace" => "1").status == 503
        t.isidle = () -> true
        srv.readonly = true
        r = post("/load", saved, "replace" => "1")
        @test r.status == 403 && occursin("read-only", String(r.body))
        @test post("/save", "").status == 200
        folder = dirname(srv.saved[2])
    finally
        VE.stop_server(srv)
    end
    @test !ispath(folder)
end

@testset "refreshing by hand" begin
    @test refresh_explorer() === nothing          # it isn't open
    m = Module(:RefreshTest)
    Core.eval(m, :(v = [1, 2]; long = collect(1:1000)))
    # A timed scan reads only some of the values, so it doesn't count.
    t = VE.Tracker(m; isidle = () -> true)
    VE.scan!(t)
    @test VE.refreshed_at(t) === nothing
    VE.scan!(t; full = true)
    @test abs(VE.refreshed_at(t) / 1000 - time()) < 60

    idle = Ref(true)
    ex = VE.EXPLORER[] = VE._start_explorer(m, 0, false, nothing, VE.Tracker(m; isidle = () -> idle[]))      # without timed scans
    try
        HTTP.WebSockets.open("ws://127.0.0.1:$(ex.server.port)/ws?token=$(ex.server.token)"; headers = ["Origin" => "http://127.0.0.1:$(ex.server.port)"]) do ws
            next_of_type(type) = (while true; msg = JSON.parse(HTTP.WebSockets.receive(ws)); msg["type"] == type && return msg; end)
            # An earlier scan may still be on its way.
            next_update(check) = (while true; u = next_of_type("update"); check(u) && return u; end)
            shows(text) = u -> any(v -> startswith(v["preview"], text), u["changed"])
            ask() = (HTTP.WebSockets.send(ws, JSON.json(Dict("id" => 1, "type" => "refresh"))); next_of_type("reply"))
            @test haskey(next_of_type("hello"), "refreshed")
            # A task changes the value itself, which has the same identity and size.
            asked = 1000 * time() - 1
            fetch(Threads.@spawn (m.v[1] = -5; refresh_explorer()))
            u = next_update(shows("[-5, 2]"))
            @test u["command"] && u["refreshed"] >= asked
            # Without a change in the list there is an update too, so that the tabs load again.
            m.long[500] = 0
            asked = 1000 * time() - 1
            refresh_explorer()
            @test isempty(next_update(u -> u["command"] && u["refreshed"] >= asked)["changed"])
            # The button. During a command it waits for the end.
            idle[] = false
            m.v[1] = -6
            r = ask()
            @test r["ok"] && r["data"]["busy"] && startswith(ex.tracker.vars[:v].info["preview"], "[-5, 2]")
            idle[] = true
            @test next_update(shows("[-6, 2]"))["command"]
            @test !ask()["data"]["busy"]
        end
    finally
        close_variable_explorer()
    end
end

@testset "log of debug mode" begin
    m = Module(:LogTest)
    Core.eval(m, :(v = [1, 2, 3]; bad = $(BadMethods(1))))
    dir = mktempdir()
    log = VE.open_log(dir)
    ex = VE._start_explorer(m, 0, false, log)
    text() = read(log.path, String)
    try
        # A connection's task inherits the logger.
        HTTP.WebSockets.open("ws://127.0.0.1:$(ex.server.port)/ws?token=$(ex.server.token)"; headers = ["Origin" => "http://127.0.0.1:$(ex.server.port)"]) do ws
            # Updates can come in between.
            next_of_type(type) = (while true; msg = JSON.parse(HTTP.WebSockets.receive(ws)); msg["type"] == type && return msg; end)
            @test next_of_type("hello")["debug"] == true
            ask(msg) = (HTTP.WebSockets.send(ws, JSON.json(msg)); next_of_type("reply"))
            ask(Dict("id" => 1, "type" => "nonsense"))
            ask(Dict("id" => 2, "type" => "describe", "name" => "gone"))
            ask(Dict("id" => 3, "type" => "log", "text" => "TypeError at http://x/?token=abc123"))
        end
        @test occursin("Started", text()) && occursin(string(VERSION), text())
        @test occursin("unknown message type `nonsense`", text()) && occursin("dispatch(", text())
        @test occursin("`gone` no longer exists", text())
        @test occursin("no preview", text())               # an error that the list hides
        @test occursin("TypeError at http://x/?token=…", text()) && !occursin("abc123", text())
        @test !occursin(ex.server.token, text())
        # What is hidden from the REPL is in the log. Other packages' debug messages aren't.
        parent = Test.TestLogger()
        Base.CoreLogging.with_logger(parent) do
            VE.with_log(log) do
                VE._quietly(() -> @warn "hidden")
                @warn "passed on"
                @debug "of another module"
            end
        end
        @test [r.message for r in parent.logs] == ["passed on"]
        @test occursin("[Warn] Main: hidden", text()) && occursin("passed on", text()) && !occursin("of another module", text())
        VE._write_log(log, Base.CoreLogging.Warn, "odd", Main; exception = (StackOverflowError(), []), x = BadSize())
        @test occursin("StackOverflowError", text()) && occursin("odd", text())
    finally
        VE._shutdown!(ex)
    end
    @test !isopen(log.io)
    VE._write_log(log, Base.CoreLogging.Warn, "too late", Main)
    @test !occursin("too late", text())
    @test VE.hello_message(ex.server)["debug"] == false

    # The folder can be chosen.
    @test VE._logdir(false) === nothing && endswith(VE._logdir(true), joinpath("logs", "VariableExplorer"))
    cd(dir) do
        @test VE._logdir("a/b/") == VE._logdir("a/b") == joinpath(pwd(), "a", "b")
        log = VE.open_log(VE._logdir("a/b"))
        VE.close_log(log)
        @test isfile(log.path) && VE._logdir(log) == VE._logdir("a/b")
        # That of Electron too, also if the file is there already.
        write(VE.electron_log(log), "old\n")
        VE._open_private(io -> println(io, "new"), VE.electron_log(log))
        @test readlines(VE.electron_log(log)) == ["old", "new"]
        Sys.isunix() && @test all(f -> filemode(f) & 0o077 == 0, (log.path, VE.electron_log(log)))
    end
    if Sys.iswindows()
        # Either slash works, with or without one at the end.
        @test VE._logdir("C:\\a\\b") == VE._logdir("C:\\a\\b\\") == VE._logdir("C:/a/b/") == "C:\\a\\b"
    else
        @test VE._logdir("~/x") == joinpath(homedir(), "x")
    end
    @test_throws ArgumentError VE._logdir("")
    @test_throws Base.IOError VE.open_log(joinpath(log.path, "x"))        # in a file
end

@testset "choosing the port" begin
    m = Module(:PortTest)
    # A port that was free a moment ago.
    srv = VE.start_server(VE.Tracker(m))
    port = srv.port
    @test_throws "can't use port $port" VE._check_port(port)
    @test_throws "can't use port $port" variable_explorer(m; port)
    @test VE.EXPLORER[] === nothing
    VE.stop_server(srv)
    @test VE._check_port(port) === nothing
    # It can be used again at once, as when only another option changes.
    for _ in 1:2
        ex = VE._start_explorer(m, 0; port)
        try
            @test ex.server.port == port
            @test HTTP.get(VE.server_url(ex.server)).status == 200
        finally
            VE._shutdown!(ex)
        end
    end
    # One that can't start leaves nothing behind, nor the one it was to replace.
    ex = VE.EXPLORER[] = VE._start_explorer(m, 0; port)
    @test_throws InexactError variable_explorer(m; port, readonly = true, poll_interval = Inf)
    @test VE.EXPLORER[] === nothing && !isopen(ex.tracker.requests)
    @test VE._check_port(port) === nothing
    @test_throws ArgumentError variable_explorer(m; port = -1)
    @test_throws ArgumentError variable_explorer(m; port = 65536)
end

@testset "listening for other devices" begin
    m = Module(:HostTest)
    status(srv, host) = HTTP.get(VE.server_url(srv); headers = ["Host" => host], status_exception = false).status
    @test VE._hostaddress("localhost") == VE._hostaddress("127.0.0.1") == VE.LOOPBACK
    @test_throws ArgumentError VE._hostaddress("not a host")
    @test_throws "can't listen on 192.0.2.1" VE._check_port(0, VE._hostaddress("192.0.2.1"))      # an address of no computer

    srv = VE.start_server(VE.Tracker(m))
    try
        @test VE.shared_url(srv) == VE.server_url(srv)
        @test status(srv, "localhost:$(srv.port)") == 200
        @test status(srv, "192.168.1.5:$(srv.port)") == status(srv, "$(gethostname()):$(srv.port)") == 403
    finally
        VE.stop_server(srv)
    end

    srv = VE.start_server(VE.Tracker(m); host = VE._hostaddress("0.0.0.0"))
    try
        @test startswith(VE.server_url(srv), "http://127.0.0.1:") && HTTP.get(VE.server_url(srv)).status == 200
        shared = VE.shared_url(srv)
        @test !occursin("0.0.0.0", shared) && HTTP.get(shared).status == 200
        for host in ("192.168.1.5", "[fe80::1]", gethostname(), "localhost")
            @test status(srv, "$host:$(srv.port)") == 200
        end
        for host in ("evil.example:$(srv.port)", "192.168.1.5", "192.168.1.5:1")
            @test status(srv, host) == 403
        end
        @test !VE._host_ok(srv, "") && !VE._host_ok(srv, ":$(srv.port)")
        base = first(split(shared, "/?"))
        @test HTTP.get("$base/?token=wrong"; status_exception = false).status == 403
        ws = "$(replace(base, "http" => "ws"))/ws?token=$(srv.token)"
        @test HTTP.WebSockets.open(s -> JSON.parse(HTTP.WebSockets.receive(s))["type"], ws; headers = ["Origin" => base]) == "hello"
        @test_throws Exception HTTP.WebSockets.open(s -> nothing, ws; headers = ["Origin" => "http://192.0.2.1:$(srv.port)"])
    finally
        VE.stop_server(srv)
    end
    @test VE._url(srv, Sockets.IPv6(1)) == "http://[::1]:$(srv.port)/?token=$(srv.token)"
end

@testset "REPL hook" begin
    m = Module(:HookTest)
    t = VE.Tracker(m)
    hook = VE._make_hook(t)
    # It signals the watcher and leaves the command as it was.
    ex = :(y = 41 + 1)
    @test hook(ex) === ex && ex == :(y = 41 + 1)
    @test isready(t.started) && VE.REPL_TASK[] === current_task()
    @test VE.repl_idle(nothing)
    # It starts no task, which would change the random numbers of the user's own.
    state = current_task().rngState4
    VE._command_started(t)
    @test current_task().rngState4 == state
    # What fails in it doesn't keep the command from running.
    t.onstart = () -> error("oops")
    @test hook(ex) === ex
    VE.stop!(t)
    @test VE._command_started(t) === nothing
end

@testset "opening and closing doesn't change random numbers" begin
    # Those of the current task, and of the tasks that it starts.
    numbers() = (fetch(Threads.@spawn rand(UInt64)), rand(UInt64))
    m = Module(:RandomTest)
    # In a task of its own, as this seeds the generator.
    fetch(Threads.@spawn begin
        Random.seed!(1)
        expected = numbers()
        Random.seed!(1)
        ex = VE._keep_random(() -> VE._start_explorer(m, 0.5))
        @test numbers() == expected
        VE.EXPLORER[] = ex
        Random.seed!(1)
        close_variable_explorer()
        @test VE.EXPLORER[] === nothing && numbers() == expected
        # Also if it fails.
        Random.seed!(1)
        @test_throws ErrorException VE._keep_random(() -> (wait(Threads.@spawn 1); error("oops")))
        @test numbers() == expected
    end)
end

@testset "a command can free a value that a tab shows" begin
    m = Module(:FreeTest)
    Core.eval(m, :(t = $(ColTable((a = [1, 2],)))))
    ex = VE._start_explorer(m, 0)
    try
        srv = ex.server
        child = srv.locals = VE.ExplorerServer(nothing, 0, "", VE.Tracker(m), srv.clients, srv.lock, Dict{String,Any}(), false)
        for s in (srv, child)
            @test VE.handle_message(s, JSON.json(Dict("id" => 1, "type" => "describe", "name" => "t")))["ok"] && !isempty(s.tablecache)
        end
        @test ex.tracker.hook(:(t = nothing)) == :(t = nothing)
        @test isempty(srv.tablecache) && isempty(child.tablecache)
    finally
        ex.server.locals = nothing
        VE._shutdown!(ex)
    end
end

@testset "waiting for a long command" begin
    calls = Ref(0)
    function wait_for(seconds)
        calls[] = 0
        stop = time() + seconds
        before = Base.gc_num()
        VE._wait_while(() -> (calls[] += 1; time() < stop))
        return Base.gc_alloc_count(Base.GC_Diff(Base.gc_num(), before))
    end
    wait_for(0.2)
    # `@time` in the command counts what this allocates. The least of a few, as other tasks allocate too.
    @test minimum(_ -> wait_for(1), 1:3) < 20
    # It looks less often after a moment.
    @test 5 < calls[] < 40
    @test VE._wait_while(() -> (calls[] += 1; false)) === nothing
end

struct Shown
    f::Any
end
Base.show(io::IO, x::Shown) = (x.f(); print(io, "shown"))

@testset "a standard input that isn't a terminal" begin
    # As in CI. The task that waits for commands to end must not fail.
    mktemp() do _, io
        redirect_stdin(io) do
            @test !VE.prompting() && VE._wait_for_input() === nothing
        end
    end
end

@testset "an interrupt during a scan" begin
    # The task must fail also if it is reading a value or sending an update, and another takes over.
    until(f) = timedwait(f, 60; pollint = 0.01) === :ok
    for reading in (true, false)
        begun, gate = Base.Event(), Base.Event()
        pause() = (notify(begun); wait(gate))
        mod = Module()
        Core.eval(mod, :(x = $(reading ? Shown(pause) : 1)))
        t = VE.Tracker(mod; onchange = (args...) -> reading || pause(), isidle = () -> true)
        try
            VE.start!(t; poll_interval = 0)
            scanning = first(t.tasks)
            VE.request_scan(t, :full)
            wait(begun)
            @test until(() -> !isempty(gate.notify.waitq))
            schedule(scanning, InterruptException(); error = true)
            @test until(() -> istaskfailed(scanning) && count(!istaskdone, t.tasks) == 2)
            notify(gate)
            @test until(() -> (@lock t.lock t.commands) > 0)          # it scans again
        finally
            notify(gate)
            VE.stop!(t)
        end
    end
end

# In a real REPL whose keyboard is a stream, as it relies on some of the REPL's internals.
@testset "tracking a REPL" begin
    until(f) = timedwait(f, 60; pollint = 0.01) === :ok
    old = VE._repl_backend()
    setbackend(b) = Core.eval(Base, :(active_repl_backend = $b))       # as Julia does when it starts
    keyboard = Base.BufferStream()
    repl = REPL.LineEditREPL(StreamTerminal(keyboard, IOBuffer(), IOBuffer()), false)
    repl.history_file = false
    t = VE.Tracker(Main; shown = (name, value) -> startswith(String(name), "repltest_"))
    preview(name) = (@lock t.lock haskey(t.vars, name) ? t.vars[name].info["preview"] : nothing)
    commands() = @lock t.lock t.commands
    task = nothing
    try
        # Before there is a REPL, the hook goes where a new one finds it.
        setbackend(nothing)
        early = VE.Tracker(Module())
        VE.install_hook!(early)
        @test early.hook in VE._transforms(REPL.REPLBackend())
        VE.remove_hook!(early)
        @test isempty(filter(h -> nameof(h) === :variable_explorer_hook, VE._transforms(REPL.REPLBackend())))

        task = @async REPL.run_repl(repl, setbackend; backend_on_current_task = false)
        @test until(() -> VE._repl_backend() !== nothing && !isempty(VE._repl_backend().repl_channel.cond_take.waitq))
        backend = VE._repl_backend()
        @test VE.repl_idle()
        VE.start!(t; poll_interval = 0)          # so only the hook asks for scans
        @test t.hook in VE._transforms(backend)

        # These wait for what a command does, not for a number of scans: there can be two for a command, as the REPL
        # can look idle between running it and showing its result.
        write(keyboard, "repltest_v = [1, 2]\n")
        @test until(() -> preview(:repltest_v) == "[1, 2]") && commands() > 0
        # Nothing is read while a command runs. An in-place edit shows up when it ends.
        gate = Base.Event()
        Core.eval(Main, :(repltest_gate = $gate))
        write(keyboard, "repltest_v[1] = 5; wait(repltest_gate); repltest_v[2] = 6\n")
        @test until(() -> !isempty(gate.notify.waitq))
        VE.request_scan(t, :full)
        sleep(0.3)
        @test !VE.repl_idle() && preview(:repltest_v) == "[1, 2]"
        notify(gate)
        @test until(() -> preview(:repltest_v) == "[5, 6]")
        # The explorer doesn't change the random numbers of tasks that a command starts.
        for command in ("repltest_seeded() = (Random.seed!(1); nothing)", "repltest_seeded()", "repltest_random = fetch(Threads.@spawn rand(UInt64))")
            ncommands = commands()
            write(keyboard, command, "\n")
            @test until(() -> commands() > ncommands)
        end
        @test until(() -> Base.invokelatest(isdefined, Main, :repltest_random))
        # A new task has the same generator, but no hook.
        expected = fetch(Threads.@spawn (Random.seed!(1); fetch(Threads.@spawn rand(UInt64))))
        @test Base.invokelatest(getglobal, Main, :repltest_random) == expected
        # Values aren't read while the REPL shows a result, which it does after the command has ended.
        gate, shown = Base.Event(), Base.Event()
        Core.eval(Main, :(displaytest = $(Shown(() -> (notify(shown); wait(gate))))))
        ncommands = commands()
        write(keyboard, "displaytest\n")
        wait(shown)
        @test !VE._repl_backend().in_eval && !VE.repl_idle()
        notify(gate)
        @test until(() -> commands() > ncommands && VE.repl_idle())
        Core.eval(Main, :(displaytest = nothing))
        # If an interrupt hits one of the explorer's tasks, another takes over. The task itself must fail,
        # as Julia then passes the interrupt on to the command.
        interrupted = copy(t.tasks)
        for task in interrupted
            schedule(task, InterruptException(); error = true)
        end
        @test until(() -> all(istaskfailed, interrupted) && count(!istaskdone, t.tasks) == 2)
        sleep(0.5)                               # they scan again
        # A command that throws ends too.
        write(keyboard, "(repltest_v[1] = 7; error())\n")
        @test until(() -> preview(:repltest_v) == "[7, 6]" && VE.repl_idle())

        # While a program shows a menu, values can be read but not edited.
        srv = VE.ExplorerServer(nothing, 0, "", t, VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
        ask(type; more...) = VE.handle_message(srv, JSON.json(Dict("type" => type, "name" => "repltest_v", (String(k) => v for (k, v) in more)...)))
        edit() = ask("set_cell"; row = 1, col = 0, old = "7", value = "9", version = VE.version_of(t, "repltest_v"))
        value() = Base.invokelatest(getglobal, Main, :repltest_v)
        @test ask("describe")["data"]["editable"] && !VE.at_prompt()
        gate = Base.Event()
        Core.eval(Main, :(repltest_gate = $gate))
        keys = Pipe()
        oldstdin = stdin
        redirect_stdin(keys)
        try
            menu = REPL.TerminalMenus.RadioMenu(["add", "wait", "quit"]; charset = :ascii)
            terminal = REPL.Terminals.TTYTerminal("dumb", stdin, devnull, devnull)
            Core.eval(Main, quote
                function repltest_menu()
                    while true
                        choice = $(REPL.TerminalMenus.request)($terminal, $menu; suppress_output = true)
                        choice == 1 ? (repltest_v[1] += 1) : choice == 2 ? wait(repltest_gate) : return
                    end
                end
            end)
            ncommands = commands()
            write(keyboard, "repltest_menu()\n")
            @test until(VE.at_prompt) && !VE.repl_idle() && VE.julia_idle()
            @test until(() -> commands() > ncommands)
            r = ask("describe")
            @test r["ok"] && !r["data"]["editable"]
            r = edit()
            @test !r["ok"] && !r["busy"] && occursin("read-only", r["error"]) && value() == [7, 6]
            @test_throws VE.EditError VE._check_writable(srv)
            # Each choice shows up, also one made in place that takes no time.
            for k in 8:10
                write(keys, "\r")
                @test until(() -> preview(:repltest_v) == "[$k, 6]")
            end
            # What the program does between two menus is a command like any other.
            write(keys, "\e[B\r")
            @test until(() -> !isempty(gate.notify.waitq)) && !VE.at_prompt() && !VE.julia_idle()
            @test ask("describe")["busy"]
            notify(gate)
            @test until(VE.at_prompt) && until(() -> ask("describe")["ok"])
            # Another task that waits for a key doesn't mean that the command does.
            write(keys, "\e[B\e[B\r")
            @test until(VE.repl_idle) && !VE.at_prompt()
            gate = Base.Event()
            Core.eval(Main, :(repltest_gate = $gate))
            write(keyboard, "repltest_reader = @async read(stdin, Char); wait(repltest_gate)\n")
            @test until(() -> !isempty(stdin.cond.waitq) && !isempty(gate.notify.waitq)) && !VE.at_prompt() && !VE.julia_idle()
            notify(gate)
            write(keys, "x")
            @test until(VE.repl_idle) && until(() -> ask("describe")["ok"]) && ask("describe")["data"]["editable"]
        finally
            notify(gate)
            redirect_stdin(oldstdin)
            close(keys)
        end
        # However many windows connect during a command, asking for a scan never waits.
        full = VE.Tracker(Module())
        asked = Threads.@spawn foreach(_ -> VE.request_scan(full, :command), 1:100)
        @test until(() -> istaskdone(asked))
        VE.stop!(full)

        loops = copy(t.tasks)
        VE.stop!(t)
        @test until(() -> all(istaskdone, loops))
        @test isempty(filter(h -> nameof(h) === :variable_explorer_hook, VE._transforms(backend)))
    finally
        VE.stop!(t)
        write(keyboard, "\x04")                  # Ctrl+D
        task === nothing || @test until(() -> istaskdone(task))
        close(keyboard)
        setbackend(old)
    end
end

"""
The names in `code`, which runs in the module `mod`, that belong to another module and aren't
public there. It can't see private fields of other packages' types.
"""
function nonpublic_names(mod::Module, code::String)
    found = Set{String}()
    inside(m, name) = m isa Module && name isa Symbol && isdefined(m, name) ? getglobal(m, name) : nothing
    note(m, name) = m isa Module && m !== mod && m !== VE && parentmodule(m) !== VE && !Base.ispublic(m, name) && push!(found, "$m.$name")
    isdot(e) = Meta.isexpr(e, :., 2) && e.args[2] isa QuoteNode && e.args[2].value isa Symbol
    resolve(e) = isdot(e) ? inside(resolve(e.args[1]), e.args[2].value) : inside(mod, e)
    # The first name in `using A.B: c` needn't be a variable of `mod`.
    package(name) = something(inside(mod, name), only(filter(m -> nameof(m) === name, Base.loaded_modules_array())))
    function walk(e)
        e isa Expr || return
        if e.head in (:using, :import) && Meta.isexpr(e.args[1], :(:))
            path = e.args[1].args[1].args
            path[1] === :. && return             # from this package
            m = foldl(inside, path[2:end]; init = package(path[1]))
            for a in e.args[1].args[2:end]
                name = (a.head === :as ? a.args[1] : a).args[1]
                name === path[end] || note(m, name)
            end
        elseif isdot(e)
            note(resolve(e.args[1]), e.args[2].value)
        end
        foreach(walk, e.args)
    end
    walk(Meta.parseall(code))
    return found
end

@testset "code quality" begin
    # Without the flags for coverage, which this adds nothing to.
    cmd = `$(Base.julia_cmd()) --code-coverage=none --startup-file=no --project=$(Base.active_project()) $(joinpath(@__DIR__, "quality.jl"))`
    @test success(pipeline(cmd; stdout, stderr))
end

@testset "use of internals is documented" begin
    @test nonpublic_names(VE, "using JLD2: Group, jldopen\nf(x) = Base.show_sym(x, Base.Libc.free, HTTP.WebSockets.send, x.y)") ==
        Set(["JLD2.Group", "Base.show_sym"])
    # What is public can differ between versions of Julia. The page is about the later ones.
    if VERSION >= v"1.13"
        root = pkgdir(VE)
        page = read(joinpath(root, "docs", "src", "internals.md"), String)
        listed = Set(m.match for span in eachmatch(r"`[^`\n]+`", page) for m in eachmatch(r"\w+!?", span.match))
        for dir in ("src", "ext"), file in readdir(joinpath(root, dir))
            mod = dir == "src" ? VE : Base.get_extension(VE, Symbol(first(splitext(file))))
            mod === nothing && file == "MakieExt.jl" && continue      # Makie is too big to test with
            names = nonpublic_names(mod, read(joinpath(root, dir, file), String))
            # If this fails, use something public, or add a row to docs/src/internals.md.
            # The interface of Tables.jl is documented, but not marked as public.
            @test (file, filter(n -> !startswith(n, "Tables.") && !(last(split(n, '.')) in listed), names)) == (file, Set{String}())
        end
    end
end

# Calls a function each time it is shown.
# As `Shown`, for other types, as what is slow is remembered for a type.
struct Sleepy
    f::Any
end
Base.show(io::IO, x::Sleepy) = (x.f(); print(io, "awake"))
struct Stuck
    until::Base.Event
end
Base.show(io::IO, x::Stuck) = wait(x.until)

@testset "values are read on the first thread, between commands" begin
    m = Module(:MainThreadTest)
    threads, idle = Int[], Ref(true)
    Core.eval(m, :(a = $(Shown(() -> push!(threads, Threads.threadid()))); b = 1; v = [1, 2]))
    t = VE.Tracker(m; isidle = () -> idle[])
    srv = VE.ExplorerServer(nothing, 0, "", t, VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    ask(type, name, more...) = VE.handle_message(srv, JSON.json(Dict("type" => type, "name" => name, more...)))
    @test !fetch(Threads.@spawn VE.scan!(t)).interrupted
    @test fetch(Threads.@spawn ask("describe", "a"))["ok"] && !isempty(threads) && all(==(1), threads)

    # A command that starts during a scan ends it. What was read before is reported.
    Core.eval(m, :(a = $(Shown(() -> idle[] = false)); b = 2))
    changes = []
    t.onchange = (args...) -> push!(changes, args)
    r = VE.scan!(t; full = true, command = true)
    @test r.interrupted && [c["name"] for c in r.changed] == ["a"] && t.commands == 0 && !last(only(changes))
    @test VE.scan!(t; full = true).interrupted && t.vars[:b].info["preview"] == "1"
    Core.eval(m, :(a = 1))
    idle[] = true
    r = VE.scan!(t; full = true, command = true)
    @test !r.interrupted && t.vars[:b].info["preview"] == "2" && t.commands == 1

    # Nor is a value changed if one starts between the request and the edit.
    calls = Ref(0)
    t.isidle = () -> (calls[] += 1) < 3             # when it arrives, and when its job starts
    r = ask("set_cell", "v", "row" => 1, "col" => 0, "old" => 1, "value" => "5", "version" => VE.version_of(t, "v"))
    @test !r["ok"] && r["busy"] && m.v == [1, 2]

    # An edit that waits for a scan to end doesn't read values if a command has started meanwhile.
    empty!(threads)
    Core.eval(m, :(a = $(Shown(() -> push!(threads, Threads.threadid())))))
    waited, t.isidle = Ref(false), () -> idle[]
    version = VE.version_of(t, "v")
    edit = @lock t.scanlock begin
        task = Threads.@spawn ask("set_cell", "v", "row" => 1, "col" => 0, "old" => 1, "value" => "5", "version" => version)
        waited[] = timedwait(() -> m.v == [5, 2] && islocked(t.scanlock) && !isempty(t.scanlock.cond_wait.waitq), 30) === :ok
        idle[] = false
        task
    end
    @test fetch(edit)["ok"] && waited[] && isempty(threads)
    @test isready(t.requests) && take!(t.requests) === :command      # the scan is made up for
    idle[] = true
    @test !VE.scan!(t; full = true).interrupted && !isempty(threads)

    # A job that couldn't start doesn't run later.
    ran = Ref(false)
    @test_throws VE.Busy VE.on_main_thread(() -> ran[] = true; isidle = () -> false)
    @test !ran[]
    @test VE.on_main_thread(() -> VE.on_main_thread(() -> 1, 0.01)) == 1
    @test_throws VE.Busy VE.on_main_thread(() -> VE.on_main_thread(() -> 1; isidle = () -> false))
    @test_throws DivideError VE.on_main_thread(() -> div(1, 0))
    # What a type's own `show` logs doesn't appear at the prompt.
    noisy = Module(:NoisyTest)
    Core.eval(noisy, :(x = $(Shown(() -> @warn "noise"))))
    logger = Test.TestLogger()
    Base.CoreLogging.with_logger(logger) do
        added = VE.scan!(VE.Tracker(noisy; isidle = () -> true); full = true).added
        @test only(added)["preview"] == "shown"
    end
    @test isempty(logger.logs)
end

@testset "slow previews" begin
    # Compile first, and collect the garbage of other tests: a long pause for either makes a preview time out.
    VE.listinfo(Sleepy(() -> nothing))
    GC.gc()
    VE.forget_slow!()
    m = Module(:SlowTest)
    never = Base.Event()
    calls = Ref(0)
    slow = Sleepy(() -> (calls[] += 1; sleep(1.2)))
    Core.eval(m, :(a = $slow; any = Any[$slow]; other = Any[1]; stuck = $(Stuck(never)); z = 1))
    t = VE.Tracker(m; isidle = () -> true)
    srv = VE.ExplorerServer(nothing, 0, "", t, VE.Client[], ReentrantLock(), Dict{String,Any}(), false)
    preview(name) = t.vars[name].info["preview"]
    try
        # One that never ends doesn't keep the others from the list.
        VE.scan!(t; full = true)
        @test preview(:stuck) == VE.SLOW_TEXT && preview(:z) == "1" && preview(:a) == "awake"
        calls[] = 0
        @test (@elapsed VE.scan!(t; full = true)) < 1 && calls[] == 0
        @test preview(:a) == VE.SLOW_TEXT && occursin("Sleepy", t.vars[:a].info["type"])
        # A slow element says nothing of another collection of the same type.
        @test preview(:any) == VE.SLOW_TEXT && preview(:other) == "Any[1]"
        # The value loads when it is opened.
        r = VE.handle_message(srv, JSON.json(Dict("type" => "describe", "name" => "a")))
        @test r["ok"] && occursin("awake", r["data"]["text"]) && calls[] > 0
        # A new method gets another chance.
        @eval Base.show(io::IO, ::Sleepy) = print(io, "quick")
        VE.scan!(t; full = true)
        @test preview(:a) == "quick"
    finally
        notify(never)
        VE.forget_slow!()
    end

    # Only a long time counts at once.
    VE.mark_slow!(slow, 1, false)
    @test VE.slowlevel(slow) == 0
    VE.mark_slow!(slow, 1, false)
    @test VE.slowlevel(slow) == 1
    VE._mark_fast!(slow)
    @test VE.slowlevel(slow) == 0
end

struct SlowLength <: AbstractDict{Int,Int}
    calls::Base.RefValue{Int}
end
Base.length(d::SlowLength) = (d.calls[] += 1; sleep(0.25); 0)
Base.iterate(::SlowLength, _ = 1) = nothing

@testset "a slow length is left out of the timed scans" begin
    m = Module(:SlowLengthTest)
    calls = Ref(0)
    Core.eval(m, :(slow = $(SlowLength(calls)); d = Dict(1 => 1)))
    t = VE.Tracker(m; isidle = () -> true)
    try
        # As if no command follows: only what the timer does.
        foreach(_ -> VE.scan!(t), 1:3)
        @test t.vars[:slow].info["size"] == "" && occursin("SlowLength", t.vars[:slow].info["type"])
        calls[] = 0
        @test isempty(VE.scan!(t).changed) && isempty(VE.scan!(t; full = true).changed) && calls[] == 0
        # Other variables, and another value, are still noticed.
        Core.eval(m, :(d[2] = 2))
        @test [c["name"] for c in VE.scan!(t).changed] == ["d"]
        Core.eval(m, :(slow = $(SlowLength(Ref(0)))))
        @test [c["name"] for c in VE.scan!(t).changed] == ["slow"]
        # A new method gets another chance.
        @eval Base.length(::SlowLength) = 0
        VE.scan!(t; full = true)
        @test t.vars[:slow].info["size"] == "0 entries"
    finally
        VE.forget_slow!()
    end
end

struct SlowText end
Base.show(io::IO, ::SlowText) = (sleep(0.3); print(io, "slow"))

@testset "replies say how long they took" begin
    m = Module(:SecondsTest)
    Core.eval(m, :(slow = $(SlowText()); quick = 1))
    t = VE.Tracker(m; isidle = () -> true)
    srv = VE.start_server(t)
    try
        VE.scan!(t)
        ask(name) = VE.handle_message(srv, Dict("type" => "describe", "name" => name))
        @test ask("slow")["seconds"] > 0.25
        ask("quick")                             # compiles it
        @test 0 <= ask("quick")["seconds"] < 0.2
        @test VE._reply(() -> throw(VE.TookTooLong(3.0)), Dict())["seconds"] == 3.0
        # The windows are told of a refresh before the update that it ends with.
        HTTP.WebSockets.open("ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"; headers = ["Origin" => "http://127.0.0.1:$(srv.port)"]) do ws
            next() = JSON.parse(HTTP.WebSockets.receive(ws))["type"]
            @test next() == "hello"
            VE.on_refresh(srv, Dict())
            @test next() == "refresh"
        end
    finally
        VE.stop_server(srv)
        VE.forget_slow!()
    end
end

@testset "a window that stops reading" begin
    m = Module(:StalledTest)
    Core.eval(m, :(v = 1))
    srv = VE.start_server(VE.Tracker(m; isidle = () -> true))
    address = "127.0.0.1:$(srv.port)"
    until(f) = timedwait(f, 30; pollint = 0.01) === :ok
    # It connects, and never reads.
    function stall()
        n = length(srv.clients)
        socket = Sockets.connect("127.0.0.1", srv.port)
        write(socket, "GET /ws?token=$(srv.token) HTTP/1.1\r\nHost: $address\r\nOrigin: http://$address\r\nUpgrade: websocket\r\n",
            "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n")
        @test until(() -> length(srv.clients) == n + 1)
        return socket
    end
    socket = stall()
    stopped = false
    try
        HTTP.WebSockets.open("ws://$address/ws?token=$(srv.token)"; headers = ["Origin" => "http://$address"]) do ws
            HTTP.WebSockets.receive(ws)
            # More than the system keeps for a connection, so that sending has to wait.
            text = "x"^10_000_000
            took = @elapsed for i in 1:20
                VE.broadcast_message(srv, Dict("type" => "test", "text" => text))
                @test sizeof(HTTP.WebSockets.receive(ws)) > sizeof(text)
            end
            @test took < 20
            # The stalled one fell behind, and only that is disconnected.
            @test until(() -> length(srv.clients) == 1)
            close(socket)
            socket = stall()
            VE.broadcast_message(srv, Dict("type" => "test", "text" => text))
            HTTP.WebSockets.receive(ws)
            # Stopping waits neither for that one, nor for an answer from the other.
            @test (@elapsed VE.stop_server(srv)) < 3
            stopped = true
        end
    catch err
        stopped && err isa HTTP.WebSockets.WebSocketError || rethrow()
    finally
        close(socket)
        VE.stop_server(srv)
    end
    @test until(() -> isempty(srv.clients))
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
        @test HTTP.get("$base/logo.ico").status == 200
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
            @test hello["readonly"] == false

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
            r = ask(6, Dict("type" => "describe", "name" => "p", "path" => [Dict("i" => 1), Dict("k" => VE._keyid(Dict(), :k))]))
            @test r["data"]["kind"] == "grid" && r["data"]["nrows"] == 3
            r = ask(7, Dict("type" => "describe", "name" => "gone"))
            @test !r["ok"] && r["gone"]
            # Editing: in place for cells, rebinding for scalars, refused when stale.
            d = ask(8, Dict("type" => "describe", "name" => "M"))["data"]
            @test d["editable"]
            r = ask(81, Dict("type" => "set_cell", "name" => "M", "row" => 2, "col" => 3, "value" => "99", "old" => 11, "version" => d["version"]))
            @test r["ok"] && r["data"]["value"] == 99.0 && Core.eval(m, :(M[2, 4])) == 99.0
            r = ask(82, Dict("type" => "set_cell", "name" => "M", "row" => 1, "col" => 0, "value" => "1", "version" => d["version"] - 1))
            @test !r["ok"] && occursin("changed since", r["error"])
            r = ask(83, Dict("type" => "set_cell", "name" => "M", "row" => 1, "col" => 0, "value" => "x", "old" => 1, "version" => VE.version_of(t, "M")))
            @test !r["ok"] && occursin("isn't a valid Float64", r["error"])
            d = ask(84, Dict("type" => "describe", "name" => "s"))["data"]
            @test d["editable"] && d["edittext"] == "hello" && d["editkind"] == "string"
            r = ask(85, Dict("type" => "set_value", "name" => "s", "value" => "bye", "version" => d["version"]))
            @test r["ok"] && Core.eval(m, :s) == "bye"
            @test VE.version_of(t, "s") > d["version"]        # the list was rescanned
            Core.eval(m, :(s = "hello"))
            VE.scan!(t)
            next_of_type("update")
            @test !ask(86, Dict("type" => "describe", "name" => "p", "path" => []))["data"]["editable"]
            # A cell opened in its own tab.
            r = ask(87, Dict("type" => "describe", "name" => "tbl", "path" => [Dict("t" => [2, 2])]))
            @test r["ok"] && r["data"]["kind"] == "text" && r["data"]["text"] == "y"
            r = ask(88, Dict("type" => "set_value", "name" => "tbl", "path" => [Dict("t" => [2, 2])], "value" => "z",
                "version" => VE.version_of(t, "tbl")))
            @test !r["ok"]                                      # only top-level scalars are rebound
            r = ask(9, Dict("type" => "bogus"))
            @test !r["ok"]

            # Sorted and filtered table slices carry the original row numbers.
            view = Dict("sort" => [Dict("col" => 0, "desc" => true)],
                "filter" => [Dict("col" => 1, "model" => Dict("filterType" => "text", "type" => "notEqual", "filter" => "zz"))])
            r = ask(10, merge(Dict("type" => "slice", "name" => "tbl", "r0" => 0, "r1" => 10, "c0" => 0, "c1" => 2), view))
            @test r["data"]["rows"] == [[2, "y"], [1, "x"]]
            @test r["data"]["index"] == [2, 1] && r["data"]["total"] == 2
            r = ask(11, Dict("type" => "export_info", "name" => "tbl", "title" => "tbl"))
            @test r["data"]["filename"] == "tbl.csv" && r["data"]["dir"] == pwd()

            data(q) = HTTP.get("$base/data?" * HTTP.escapeuri(merge(Dict("token" => srv.token), q)); status_exception = false)
            r = data(Dict("name" => "M"))
            @test r.status == 200 && startswith(String(r.body), "1.0\t4.0\t7.0\t10.0\n")
            r = data(Dict("name" => "tbl", "sort" => JSON.json(view["sort"])))
            @test String(r.body) == "a\tb\n2\ty\n1\tx\n"
            r = data(Dict("name" => "M", "range" => JSON.json(Dict("r0" => 0, "r1" => 2, "cols" => [0]))))
            @test r.status == 200 && String(r.body) == "1.0\n2.0\n"
            @test data(Dict("name" => "s", "range" => "{}")).status == 400
            r = data(Dict("name" => "s"))
            @test String(r.body) == "hello"
            r = data(Dict("name" => "tbl", "mode" => "export", "title" => "tbl"))
            @test String(r.body) == "a,b\n1,x\n2,y\n"
            @test occursin("filename=\"tbl.csv\"", HTTP.header(r, "Content-Disposition"))
            r = data(Dict("name" => "p", "path" => JSON.json([Dict("i" => 1), Dict("k" => VE._keyid(Dict(), :k))]), "mode" => "export", "title" => "p.inner[:k]"))
            @test String(r.body) == "1\n2\n3\n" && occursin("p.inner_k.csv", HTTP.header(r, "Content-Disposition"))
            r = data(Dict("name" => "tbl", "mode" => "julia", "sort" => JSON.json(view["sort"])))
            @test String(r.body) == "(a = [2, 1], b = [\"y\", \"x\"])"
            @test String(data(Dict("name" => "s", "mode" => "julia")).body) == "\"hello\""
            r = data(Dict("name" => "p", "mode" => "julia"))
            @test r.status == 200 && eval(Meta.parse(String(r.body))) == Core.eval(m, :p)
            Core.eval(m, :(odd = $(ColTable((a = [1],)))))
            Core.eval(m, :(unparsable = $(Partial(1))))   # prints `#undef`
            VE.scan!(t)
            next_of_type("update")
            r = data(Dict("name" => "odd", "mode" => "julia"))
            @test String(r.body) == "ColTable((a = [1],))"
            r = data(Dict("name" => "unparsable", "mode" => "julia"))
            @test r.status == 422 && occursin("doesn't print as Julia code", String(r.body))
            @test data(Dict("name" => "M", "mode" => "bogus")).status == 400
            @test data(Dict("name" => "gone")).status == 404
            @test data(Dict("name" => "M", "path" => "not json")).status == 400
            @test HTTP.get("$base/data?name=M&token=wrong"; status_exception = false).status == 403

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

    # A read-only explorer refuses edits.
    srv = VE.start_server(t; readonly = true)
    try
        HTTP.WebSockets.open("ws://127.0.0.1:$(srv.port)/ws?token=$(srv.token)"; headers = ["Origin" => "http://127.0.0.1:$(srv.port)"]) do ws
            hello = JSON.parse(HTTP.WebSockets.receive(ws))
            @test hello["readonly"] == true
            HTTP.WebSockets.send(ws, JSON.json(Dict("id" => 1, "type" => "describe", "name" => "M")))
            @test JSON.parse(HTTP.WebSockets.receive(ws))["data"]["editable"] == false
            HTTP.WebSockets.send(ws, JSON.json(Dict("id" => 2, "type" => "set_cell", "name" => "M", "row" => 1, "col" => 0, "value" => "5", "version" => VE.version_of(t, "M"))))
            r = JSON.parse(HTTP.WebSockets.receive(ws))
            @test !r["ok"] && occursin("read-only", r["error"])
        end
    finally
        VE.stop_server(srv)
    end
end
