# Values that a tab can show as a picture: plots, and matrices of colors.
#
# Anything with a `show` method for PNG or SVG is drawn by it, which covers the figures of
# Plots.jl, Makie.jl and others without knowing about them. A matrix of colors is written as PNG
# here, with one pixel for each element, so it needs no image package. The extension in `ext`
# says what a color is.

using Base64: base64encode
using Zlib_jll: libz

"Images longer than this on a side are thinned out in the window. An export has every pixel."
const MAX_PICTURE_SIDE = 2048
const MAX_PICTURE_BYTES = 50_000_000
"How long to wait, in seconds, for a package to draw a picture. The first one can take long to compile."
const PICTURE_TIMEOUT = 120.0

"Whether a matrix with elements of type `T` is an image."
iscolor(::Type) = false

"The red, green, blue and alpha, from 0 to 1, of a color."
function rgba end

"The picture of `value`, which a tab can show in place of its grid, fields or text."
struct Picture
    value::Any
end

ispixels(@nospecialize(x)) = x isa AbstractMatrix && eltype(x) !== Union{} && !isempty(x) && iscolor(eltype(x))

# What these are is clear without a picture, even if a package can draw one.
const _NoPicture = Union{Number,AbstractString,AbstractChar,Symbol,Nothing,Missing,Function,Module,Type,
    AbstractArray,AbstractDict,AbstractSet,Tuple,NamedTuple,Pair}

"The type of picture that `x` can be drawn as, or `nothing`."
function picturemime(@nospecialize(x))
    ispixels(x) && return MIME"image/png"()
    x isa _NoPicture && return nothing
    for mime in (MIME"image/png"(), MIME"image/svg+xml"())
        try
            showable(mime, x) && return mime
        catch
        end
    end
    return nothing
end

"""
The file, as bytes, of the picture of `x`, its MIME type, and how many pixels of an image there
are for each one drawn. That is 1 unless the image is longer than `maxside`.
"""
function draw(@nospecialize(x); maxside::Real = Inf)
    mime = picturemime(x)
    mime === nothing && throw(ArgumentError("this value can't be drawn"))
    if ispixels(x)
        step = max(1, ceil(Int, maximum(size(x)) / maxside))
        return encode_png(pixelbytes(hostcopy(x), step)), mime, step
    end
    return on_main_thread(() -> _show_bytes(mime, x), PICTURE_TIMEOUT), mime, 1
end

"Runs the function that draws a figure. The extension for GR keeps it from opening a window."
const DRAW_HOOK = Ref{Any}(f -> f())

function _show_bytes(mime, @nospecialize(x))
    io = IOBuffer()
    DRAW_HOOK[](() -> show(io, mime, x))
    return take!(io)
end

"""
Run `f` on Julia's first thread and return its result. GR, which draws for Plots.jl, and OpenGL,
which draws for GLMakie.jl, aren't thread-safe. The REPL runs its commands on that thread, so
`f` doesn't run at the same time as one.
"""
function on_main_thread(f, timeout::Real)
    task = Task(() -> Base.invokelatest(f))
    task.sticky = true
    ccall(:jl_set_task_tid, Cint, (Any, Cint), task, 0)
    schedule(task)
    timedwait(() -> istaskdone(task), timeout; pollint = 0.005) === :ok ||
        error("drawing took longer than $(round(Int, timeout)) seconds")
    istaskfailed(task) && throw(task.exception)
    return task.result
end

# ---------------------------------------------------------------------------
# PNG

"The rows of an image as PNG stores them: a filter type, 0 for none, and 4 bytes for each pixel."
function pixelbytes(x::AbstractMatrix, step::Integer = 1)
    rows, cols = axes(x, 1)[begin:step:end], axes(x, 2)[begin:step:end]
    out = Matrix{UInt8}(undef, 4 * length(cols) + 1, length(rows))
    for (i, r) in enumerate(rows)
        out[1, i] = 0x00
        for (j, c) in enumerate(cols)
            out[4j-2:4j+1, i] .= _byte.(rgba(x[r, c]))
        end
    end
    return out
end

# Images of floats can have values outside 0 to 1, and `NaN`s.
_byte(v::Real) = isnan(v) ? 0x00 : round(UInt8, 255 * clamp(v, 0, 1))

"A PNG file of 8-bit RGBA pixels, from what `pixelbytes` returns."
function encode_png(raw::Matrix{UInt8})
    io = IOBuffer()
    write(io, UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    header = IOBuffer()
    write(header, hton(UInt32(size(raw, 1) ÷ 4)), hton(UInt32(size(raw, 2))), UInt8[8, 6, 0, 0, 0])
    _png_chunk(io, "IHDR", take!(header))
    _png_chunk(io, "IDAT", _deflate(raw))
    _png_chunk(io, "IEND", UInt8[])
    return take!(io)
end

function _png_chunk(io::IO, name::String, data::Vector{UInt8})
    body = [codeunits(name); data]
    crc = @ccall libz.crc32(0::Culong, body::Ptr{UInt8}, length(body)::Cuint)::Culong
    write(io, hton(UInt32(length(data))), body, hton(crc % UInt32))
    return
end

function _deflate(raw::Array{UInt8})
    n = @ccall libz.compressBound(length(raw)::Culong)::Culong
    out = Vector{UInt8}(undef, n)
    len = Ref{Culong}(n)
    # The fastest level: the picture only goes to a window on the same machine.
    status = @ccall libz.compress2(out::Ptr{UInt8}, len::Ref{Culong}, raw::Ptr{UInt8}, length(raw)::Culong, 1::Cint)::Cint
    status == 0 || error("zlib couldn't compress the image (error $status)")
    return resize!(out, len[])
end

# ---------------------------------------------------------------------------
# For the window

viewkind(::Picture) = :image
sizestring(p::Picture) = _sizestring(p.value)
viewname(::Picture) = "Image"

picture_extension(p::Picture) = picturemime(p.value) isa MIME"image/svg+xml" ? ".svg" : ".png"

"What the window needs to show the picture, or why it can't: the tab still has the other view."
function picture_info(p::Picture)
    d = Dict{String,Any}("type" => typestring(p.value), "pixels" => ispixels(p.value))
    bytes, mime, step = try
        draw(p.value; maxside = MAX_PICTURE_SIDE)
    catch err
        _log_error("Can't draw a picture", err)
        d["error"] = _truncate("Can't draw this: " * sprint(showerror, err), 2000)
        return d
    end
    if length(bytes) > MAX_PICTURE_BYTES
        d["error"] = "The picture is too big to show ($(Base.format_bytes(length(bytes)))). Export it to a file instead."
        return d
    end
    d["image"] = "data:$mime;base64,$(base64encode(bytes))"
    step > 1 && (d["note"] = "drawn with 1 of every $step pixels each way")
    return d
end
