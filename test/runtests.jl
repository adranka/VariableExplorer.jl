using VariableExplorer
using Test
using Dates
using JLArrays: JLArray, JLArrays
import DistributedArrays
import AxisArrays
import ComponentArrays
import Infiltrator
import LabelledArrays
import LinearAlgebra
import NamedArrays
import Observables
import CategoricalArrays
import DataStructures
import Dictionaries
using Base64: base64decode
using Colors: Gray, HSV, N0f8, RGB, RGBA
import DiskArrays
import HDF5
import GR
using DimensionalData: DimensionalData, DimArray, Dim, X, Y, Ti
using SparseArrays: nnz, sparse, sparsevec, spzeros
using Unitful: Unitful, @u_str
using InfiniteArrays: InfiniteArrays, ∞
using OffsetArrays: OffsetArray
import Random
import REPL
import Sockets
using StyledStrings: @styled_str
using AxisKeys: KeyedArray, NamedDimsArray, axiskeys, dimnames
import BenchmarkTools
import Distributions
import GLM
import Graphs
import HiGHS
import JuMP
import MixedModels
import OrdinaryDiffEqTsit5
import SciMLBase

# Reading single elements of these arrays is an error from here on.
JLArrays.allowscalar(false)
DistributedArrays.allowscalar(false)

const VE = VariableExplorer
const HTTP = VE.HTTP
const JSON = VE.JSON

# An array that starts at 0, made as the documentation of CustomUnitRanges says. Its axes, unlike
# those of an `OffsetArray`, are themselves indexed from 1.
module ZeroBased
using CustomUnitRanges: filename_for_zerorange
include(filename_for_zerorange)
struct ZeroArray{T,N} <: AbstractArray{T,N}
    a::Array{T,N}
end
Base.size(x::ZeroArray) = size(x.a)
Base.axes(x::ZeroArray) = map(ZeroRange, size(x.a))
Base.getindex(x::ZeroArray{T,N}, i::Vararg{Int,N}) where {T,N} = x.a[(i .+ 1)...]
Base.setindex!(x::ZeroArray{T,N}, v, i::Vararg{Int,N}) where {T,N} = (x.a[(i .+ 1)...] = v)
end

# Like a figure that remembers the screens it was drawn on.
mutable struct Drawn
    screens::Vector{Int}
    calls::Vector{Int}
end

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

# A figure of a plotting package, which draws itself as one type of picture.
struct Drawing
    mime::String
    bytes::Any
end
const DRAWN_ON = Ref(0)
Base.showable(::MIME{M}, d::Drawing) where {M} = String(M) == d.mime
function Base.show(io::IO, ::Union{MIME"image/png",MIME"image/svg+xml"}, d::Drawing)
    DRAWN_ON[] = Threads.threadid()
    d.bytes === nothing && error("no bytes")
    write(io, d.bytes)
end

# A table type that, like a DataFrame, doesn't print as code.
struct ColTable
    cols::NamedTuple
end
VE.Tables.istable(::Type{ColTable}) = true
VE.Tables.columnaccess(::Type{ColTable}) = true
VE.Tables.columns(t::ColTable) = t.cols
Base.show(io::IO, t::ColTable) = print(io, "ColTable with ", length(t.cols), " columns")

# A row source that can be read only once, like a database cursor.
mutable struct Cursor
    left::Int
end
VE.Tables.istable(::Type{Cursor}) = true
VE.Tables.rowaccess(::Type{Cursor}) = true
VE.Tables.rows(c::Cursor) = c
Base.IteratorSize(::Type{Cursor}) = Base.SizeUnknown()
Base.iterate(c::Cursor, _ = nothing) = c.left == 0 ? nothing : (c.left -= 1; ((a = c.left,), nothing))

# A string that holds exactly three characters.
struct FixedText <: AbstractString
    chars::NTuple{3,Char}
    FixedText(s::AbstractString) = length(s) == 3 ? new(Tuple(s)) : throw(ArgumentError("needs 3 characters"))
end
Base.ncodeunits(::FixedText) = 3
Base.codeunit(::FixedText) = UInt8
Base.codeunit(s::FixedText, i::Integer) = UInt8(s.chars[i])
Base.isvalid(::FixedText, i::Integer) = 1 <= i <= 3
Base.iterate(s::FixedText, i::Integer = 1) = i > 3 ? nothing : (s.chars[i], i + 1)

# Values whose methods throw.
# With sections, of which one is found only when asked for.
mutable struct Study
    data::Vector{Float64}
    parts::Any
end
const SECTION_CALLS = Ref(0)
VariableExplorer.sections(s::Study) = s.parts === :bad ? error("no parts") : s.parts

struct BadSize <: AbstractVector{Int} end
Base.size(::BadSize) = error("no size")
struct BadMethods
    x::Int
end
struct AllBroken
    a::Int
    b::String
end
for f in (:showas, :viewkind, :preview, :sizestring, :sections, :plainvalue)
    @eval VE.$f(::AllBroken) = error($("no $f"))
end
struct BrokenArray <: AbstractMatrix{Float64}
    data::Matrix{Float64}
end
Base.size(x::BrokenArray) = size(x.data)
Base.getindex(x::BrokenArray, i::Int, j::Int) = x.data[i, j]
Base.setindex!(x::BrokenArray, v, i::Int, j::Int) = x.data[i, j] = v
for f in (:axislabels, :storedentries, :choices, :sizestring)
    @eval VE.$f(::BrokenArray) = error($("no $f"))
end
struct BrokenTable
    x::Int
end
VE.Tables.istable(::Type{BrokenTable}) = true
VE.Tables.columnaccess(::Type{BrokenTable}) = true
VE.Tables.columns(::BrokenTable) = error("no columns")
struct OddKind
    x::Int
end
VE.viewkind(::OddKind) = :chart
struct BrokenCell
    x::Int
end
VE.plainvalue(::BrokenCell) = error("no plainvalue")
VE.preview(::BrokenCell) = error("no preview")
struct BrokenSection
    x::Int
end
VE.sections(::BrokenSection) = ("Bad" => () -> error("no section"), "Good" => (; a = [1, 2]))
VE.preview(::BadMethods) = error("no preview")
VE.viewkind(::BadMethods) = error("no viewkind")
VE.showvariable(::Symbol, ::BadMethods) = error("no showvariable")

# Structs whose properties aren't their fields.
struct Circle
    data::Vector{Float64}
end
const PROPERTY_CALLS = Ref(0)
Base.propertynames(::Circle) = (:x, :radius, :center, :bad)
function Base.getproperty(c::Circle, s::Symbol)
    PROPERTY_CALLS[] += 1
    d = getfield(c, :data)
    return s === :x ? d[1] : s === :radius ? d[3] : s === :center ? d[1:2] : error("no $s")
end
struct Countdown
    n::Int
end
Base.propertynames(::Countdown) = (:start,)
Base.getproperty(c::Countdown, s::Symbol) = s === :start ? getfield(c, :n) : getfield(c, s)
Base.iterate(c::Countdown, i = c.start) = i < 1 ? nothing : (i, i - 1)
Base.length(c::Countdown) = c.start
# With a method that says whether to show them.
struct HiddenProperties
    a::Int
end
Base.propertynames(::HiddenProperties) = (:b,)
VE.showproperties(::HiddenProperties) = false
struct Doubled
    a::Int
end
Base.getproperty(x::Doubled, s::Symbol) = 2 * getfield(x, s)
VE.showproperties(::Doubled) = true
struct BrokenProperties
    a::Int
end
Base.propertynames(::BrokenProperties) = (:a,)
VE.showproperties(::BrokenProperties) = error("no showproperties")
struct BadNames
    a::Int
end
Base.propertynames(::BadNames) = error("no names")

# A terminal whose keyboard is a stream.
struct StreamTerminal <: REPL.Terminals.UnixTerminal
    in_stream::Base.BufferStream
    out_stream::IOBuffer
    err_stream::IOBuffer
end
REPL.Terminals.hascolor(::StreamTerminal) = false
REPL.Terminals.raw!(::StreamTerminal, raw::Bool) = raw
Base.displaysize(::StreamTerminal) = (24, 80)

infiltrated(data, k) = (total = sum(data) + k; Infiltrator.@infiltrate; total)

# What the explorer reads of the debugger of VS Code's Julia extension, which isn't a package.
module FakeDebugger
mutable struct Frame
    vars::Vector{Any}
    pc::Int
    scope::Any
end
leaf(f::Frame) = f
locals(f::Frame) = f.vars
whereis(f::Frame) = ("/some/prog.jl", 10 + f.pc)
scopeof(f::Frame) = f.scope
mutable struct Engine
    frame::Any
    next_cmd::Channel{Any}
end
mutable struct DebugSession
    debug_engine::Any
    varrefs::Vector{Any}
end
struct Handler
    func::Function
end
mutable struct MsgDispatcher
    _handlers::Dict{String,Handler}
end
end

# Functions that hold data.
module Functions
adder(k, v = [1, 2]) = x -> x + k + v[1]
named(k) = (g(x) = x + k; g)
counting() = (n = 0; () -> (n += 1))
unassigned() = (f = () -> z; false && (z = 1); f)
keywords(k) = (x; a = 1) -> x + a + k
recursive(k) = (r(n) = n < 1 ? k : r(n - 1); r)
onlyitself() = (r(n) = n < 1 ? 0 : r(n - 1); r)
mutual() = (a(n) = b(n); b(n) = a(n); a)
"A callable struct."
struct Model <: Function
    weights::Vector{Float64}
end
mutable struct Scale <: Function
    by::Int
end
end

# The tests are in a file of their own, as Julia compiles a block as a whole: with all of them in
# this one, that took 8 GB of memory and some minutes. Of a file, it compiles one testset at a time.
@testset "VariableExplorer.jl" begin
    include("tests.jl")
end
