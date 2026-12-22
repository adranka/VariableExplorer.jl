# Arrays whose dimensions have names or keys, such as those of AxisKeys.jl.
#
# They are shown as a grid like any other array, with the keys in place of row and column
# numbers, or as a table with one row for each element: its keys, and its value. The
# extension in `ext` says where AxisKeys.jl keeps the names and keys.

"Dimensions longer than this send no list of keys to pick a slice from."
const MAX_PICKER_KEYS = 1000

"""
    axislabels(x::AbstractArray) -> Union{Nothing,NamedTuple}

The names and keys of the dimensions of `x`, or `nothing` if it has neither. Add a method for
your own array type that returns `(; data, names, keys)`:

- `data`: the array without names and keys;
- `names`: a tuple with a `Symbol`, or `nothing`, for each dimension;
- `keys`: a tuple with a vector, or `nothing`, for each dimension.
"""
axislabels(x::AbstractArray) = nothing

function axislabels(x::PermutedDimsArray{<:Any,N,perm}) where {N,perm}
    l = axislabels(parent(x))
    l === nothing && return nothing
    return (; data = PermutedDimsArray(l.data, perm), names = map(d -> l.names[d], perm), keys = map(d -> l.keys[d], perm))
end

"The text of the keys at `positions`, counted from 1, or `nothing` if there are no keys."
function keytexts(keys, positions)
    keys === nothing && return nothing
    keys = hostcopy(keys)
    return String[_truncate(_celltext(_keyat(keys, i)), MAX_PREVIEW_CHARS) for i in positions]
end

_keyat(keys, i) = (j = firstindex(keys) + i - 1; isassigned(keys, j) ? keys[j] : Symbol("#undef"))

"What the window needs to know about the names and keys of `x` before it asks for rows."
function label_info(x::AbstractArray)
    l = axislabels(x)
    l === nothing && return Dict{String,Any}()
    d = Dict{String,Any}(
        "labeled" => true,
        "dimnames" => [n === nothing ? nothing : string(n) for n in l.names],
        "haskeys" => [k !== nothing for k in l.keys],
    )
    # To pick a slice by key.
    ndims(x) > 2 && (d["dimkeys"] = [size(x, k) > MAX_PICKER_KEYS ? nothing : keytexts(l.keys[k], 1:size(x, k)) for k in 1:ndims(x)])
    return d
end

"The keys of the rows `r0:r1-1` and columns `c0:c1-1` (counted from 0) of a vector or matrix."
function slice_labels(x::AbstractArray, r0::Integer, r1::Integer, c0::Integer, c1::Integer)
    l = axislabels(x)
    l === nothing && return Dict{String,Any}()
    part(d, a, b) = d > ndims(x) ? nothing : keytexts(l.keys[d], clamp(a, 0, size(x, d))+1:clamp(b, 0, size(x, d)))
    return Dict{String,Any}("rowkeys" => part(1, r0, r1), "colkeys" => part(2, c0, c1))
end

"For a slice at `positions` of `x`, the key in each dimension."
function position_labels(x::AbstractArray, positions)
    l = axislabels(x)
    (l === nothing || isempty(x)) && return nothing
    return [k === nothing ? nothing : only(keytexts(k, Int(p):Int(p))) for (k, p) in zip(l.keys, positions)]
end

# ---------------------------------------------------------------------------
# As a table

"The keys of one dimension, repeated for every element of the array in memory order."
struct KeyColumn{T,K<:AbstractVector{T}} <: AbstractVector{T}
    keys::K
    inner::Int    # how many elements in a row have the same key
    len::Int
end
Base.size(c::KeyColumn) = (c.len,)
Base.@propagate_inbounds function Base.getindex(c::KeyColumn, i::Int)
    @boundscheck checkbounds(c, i)
    return c.keys[firstindex(c.keys)+(i-1)÷c.inner%length(c.keys)]
end

"""
An array with names or keys, as a table: a column of keys for each dimension and one of
values. The columns are those of `Tables.columns` for a `KeyedArray`, but take no memory.
"""
struct ArrayTable{A<:AbstractArray}
    array::A
end

Tables.istable(::Type{<:ArrayTable}) = true
Tables.columnaccess(::Type{<:ArrayTable}) = true
function Tables.columns(t::ArrayTable)
    x = t.array
    l = axislabels(x)
    names = Symbol[]
    for (d, n) in enumerate(l.names)
        push!(names, _uniquename(something(n, Symbol(:dim_, d)), names))
    end
    push!(names, _uniquename(:value, names))
    keycolumns = [KeyColumn(hostcopy(something(l.keys[d], axes(x, d))), prod(size(x)[1:d-1]), length(x)) for d in 1:ndims(x)]
    return ColumnTable(names, AbstractVector[keycolumns..., vec(l.data)])
end

function _uniquename(name::Symbol, taken)
    new, k = name, 1
    while new in taken
        new = Symbol(name, :_, k)
        k += 1
    end
    return new
end

"`x` as a table, or `x` itself if it has no names or keys (any more)."
tableview(@nospecialize(x)) = x isa AbstractArray && axislabels(x) !== nothing ? ArrayTable(x) : x
