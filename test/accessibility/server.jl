# Serves the explorer for `check.mjs`, with variables of each kind of view, and prints its address.

using Dates: Date
using StyledStrings: @styled_str
import VariableExplorer as VE

m = Module(:Demo)
Core.eval(m, quote
    struct Inner
        a::Int
        tags::Vector{String}
    end
    """
    An outer struct, with an [`Inner`](@ref) and [a link](https://julialang.org).

    # Examples
    ```julia
    # An example
    @time for i in 1:3
        x = Outer("run", inner, Dict{Symbol,Any}(:a => i))
    end
    ```

    !!! note
        A note.
    """
    struct Outer
        name::String
        inner::Inner
        opts::Dict{Symbol,Any}
    end
    @enum Color red green blue
    mutable struct Pen
        color::Color
    end
    mutable struct Settings
        rate::Float64
        name::String
        const id::Int
    end
    struct Model
        settings::Settings
    end
    struct Drawing
        width::Int
    end
    Base.show(io::IO, ::MIME"image/svg+xml", d::Drawing) = print(io, "<svg xmlns='http://www.w3.org/2000/svg' width='$(d.width)' height='50'><rect width='40' height='40'/></svg>")
    # A picture that is slow to draw, and another one each time.
    struct SlowDrawing end
    const drawn = Ref(0)
    Base.show(io::IO, ::MIME"image/svg+xml", ::SlowDrawing) = (sleep(1.1); show(io, MIME"image/svg+xml"(), Drawing(drawn[] += 1)))
    # A picture that can also be typed.
    struct Shape
        width::Int
    end
    Base.print(io::IO, x::Shape) = print(io, x.width)
    Base.tryparse(::Type{Shape}, s::AbstractString) = (n = tryparse(Int, s); n === nothing ? nothing : Shape(n))
    Base.show(io::IO, ::MIME"image/svg+xml", x::Shape) = show(io, MIME"image/svg+xml"(), Drawing(x.width))
    # An array that can be edited and has sections.
    struct Parts <: AbstractVector{Float64}
        v::Vector{Float64}
    end
    Base.size(x::Parts) = size(x.v)
    Base.getindex(x::Parts, i::Int) = x.v[i]
    Base.setindex!(x::Parts, v, i::Int) = (x.v[i] = v)
    $VE.sections(x::Parts) = ("Doubled" => () -> 2 .* x.v,)
    # A table whose columns can be renamed, like those of a `DataFrame`.
    struct Renamable
        names::Vector{Symbol}
        cols::Vector{AbstractVector}
    end
    $VE.Tables.istable(::Type{Renamable}) = true
    $VE.Tables.columnaccess(::Type{Renamable}) = true
    $VE.Tables.columns(t::Renamable) = $VE.ColumnTable(t.names, t.cols)
    $VE.canrename(::Renamable) = true
    $VE.renamecolumn!(t::Renamable, old::Symbol, new::Symbol) = replace!(t.names, old => new)
    a_drawing = Drawing(100)
    slow_drawing = SlowDrawing()
    slow_too = SlowDrawing()
    "The struct of this run."
    a_struct = Outer("run", Inner(3, ["x", "y"]), Dict{Symbol,Any}(:lr => 0.1, :layers => [1, 2, 3]))
    a_model = Model(Settings(0.5, "first", 7))
    an_enum = green
    a_pen = Pen(green)             # not a field of `a_model`, which another check edits at the same time
    const a_const = 1
    vectors = [[1, 2, 3], [4, 5]]
    with_timer = (1, Timer(1e6))
    declared::Int = 1
    enums = [red, green, blue]
    a_dict = Dict("k$i" => i for i in 1:1200)
    a_vector = collect(1.0:10_000.0)
    a_matrix = [sin(i * j) for i in 1:30, j in 1:5]
    wide = [i + j for i in 1:5, j in 1:250]
    slices = [i + j / k for i in 1:4, j in 1:5, k in 1:3]
    bits = [isodd(i * j) for i in 1:20, j in 1:20]
    a_table = (region = repeat(["n", "s", "e"], 10), revenue = collect(1.0:30.0), n = [i % 5 == 0 ? missing : i for i in 1:30], day = [$(Date(2026)) for _ in 1:30])
    # Only for the check that pastes into them.
    pasted_matrix = zeros(Int, 300, 120)
    pasted_table = (k = [3, 1, 2], word = ["c", "a", "b"], gap = Union{Missing,Int}[30, 10, 20])
    filled = [green, green, green]
    renamed = Renamable([:k, :word, :x, :y], [[3, 1, 2], ["c", "a", "b"], [0.5, 1.5, 2.5], [1, 2, 3]])
    a_string = "Hello"
    fancy = $(styled"🏖 {bold:bold} {strikethrough,(underline=(red,curly)):both} {(fg=white,bg=blue):badge} {(bg=yellow):marked} {inverse:inverse} {red,inverse:red} {link={https://julialang.org}:link} {link={javascript:alert(1)}:bad} {black:c} {red:c} {green:c} {yellow:c} {blue:c} {magenta:c} {cyan:c} {white:c} {bright_black:c} {bright_red:c} {bright_green:c} {bright_yellow:c} {bright_blue:c} {bright_magenta:c} {bright_cyan:c} {bright_white:c}")
    styled_cells = $([styled"{red:ju}", styled"{blue:lia}"])
    small_dict = Dict("rate" => 0.5)
    restyled = $(styled"one two three")
    two_parts = $(styled"{red:red} and blue")
    typed_shape = Shape(20)
    with_parts = Parts([1.0, 2.0])
    a_generator = (i^2 for i in 1:3)
    # Too wide for one page, with names, and not in order. Low in the list, as the others have to fit in the window.
    x_wide = (; (Symbol(:col, j) => [(i * 7) % 300 + j for i in 1:300] for j in 1:150)...)
    # Only for the check that deletes them.
    z_first = 1
    const z_second = 2
    z_third = 3
end)
ex = VE._start_explorer(m, 0, false, nothing, VE.Tracker(m; isidle = () -> true))
println(VE.server_url(ex.server))
flush(stdout)
read(stdin)   # until the check closes it
VE._shutdown!(ex)
