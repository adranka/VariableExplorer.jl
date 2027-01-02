# How the elements of an array or column are shown and edited, for element types that wrap a
# simpler value: a category, or a number with a unit.

"""
    plainvalue(v)

The value whose text stands for `v` in a cell, by default `v` itself. Add a method for a type
that wraps a simpler value and prints more than that.
"""
plainvalue(@nospecialize(v)) = v

"""
    choices(a::AbstractArray) -> Union{Nothing,AbstractVector}

The values that the elements of `a` can have, in order, or `nothing` if there is no such list.
A cell is then edited by picking one of them. By default, these are the values of an `Enum`.
"""
function choices(a::AbstractArray)
    values = _enumvalues(_plaintype(eltype(a)))
    values === nothing || return values
    p = parent(a)
    return p === a ? nothing : _choices(p)
end

"The values of the `Enum` type `T`, in the order they are sorted in, or `nothing` if it isn't one."
_enumvalues(T::Type) = isconcretetype(T) && T <: Enum ? sort!(collect(T, instances(T))) : nothing

"The texts of `values` to pick from where values of type `T` go, or `nothing` if there are none or too many."
function _choicetexts(values, T::Type)
    (values === nothing || length(values) > MAX_CHOICES) && return nothing
    texts = String[_celltext(v) for v in values]
    Missing <: T && push!(texts, "missing")
    Nothing <: T && push!(texts, "nothing")
    return texts
end

"The texts to pick from for a variable or field of type `T` that now holds `v`, or `nothing` if its value is typed."
function _valuechoices(T::Type, @nospecialize(v))
    values = _enumvalues(_plaintype(T))
    values === nothing || return _choicetexts(values, T)
    return _choicetexts(_enumvalues(typeof(v)), typeof(v))      # of a field that can hold several types
end

"""
    columnunit(::Type{T}) -> Union{Nothing,NamedTuple}

For a type `T` of numbers that all have the same unit, which is then shown once, above the
column: `(; label, number, strip, attach)`.

- `label`: the text of the unit;
- `number`: the type of the number without its unit;
- `strip(v)`: the number of the value `v`;
- `attach(n)`: the value for the number `n`.
"""
columnunit(::Type) = nothing

"The `columnunit` of the values of a column with element type `T`, apart from missing ones."
function _columnunit(T::Type)
    P = _plaintype(T)
    return P !== Union{} && isconcretetype(P) ? _orusual(columnunit, Type, P) : nothing
end

"The numbers of `parent` without their unit."
struct UnitlessArray{T,N,A<:AbstractArray,F} <: AbstractArray{T,N}
    parent::A
    strip::F
end
Base.parent(x::UnitlessArray) = x.parent
Base.size(x::UnitlessArray) = size(x.parent)
Base.axes(x::UnitlessArray) = axes(x.parent)
Base.isassigned(x::UnitlessArray, i::Int...) = isassigned(x.parent, i...)
Base.@propagate_inbounds function Base.getindex(x::UnitlessArray{T,N}, i::Vararg{Int,N}) where {T,N}
    v = x.parent[i...]
    return v === missing || v === nothing ? v : x.strip(v)
end

"`a`, without the unit if all its elements have the same."
function unitless(a::AbstractArray{T,N}) where {T,N}
    u = _columnunit(T)
    u === nothing && return a
    return UnitlessArray{Union{u.number,typeintersect(T, Union{Missing,Nothing})},N,typeof(a),typeof(u.strip)}(a, u.strip)
end

hostread(x::UnitlessArray, ranges::AbstractUnitRange...) = collect(unitless(hostread(parent(x), ranges...)))

"What the window shows of the value `v` of the array `a`."
function shownvalue(a::AbstractArray, @nospecialize(v))
    u = v === missing || v === nothing ? nothing : _columnunit(eltype(a))
    return cellvalue(u === nothing ? v : u.strip(v))
end

"What a tab needs to know of the elements of `a`."
function element_info(a::AbstractArray)
    u = _columnunit(eltype(a))
    T = u === nothing ? eltype(a) : eltype(unitless(a))
    d = Dict{String,Any}(
        "eltype" => sprint(show, T; context = :compact => true) * (u === nothing ? "" : " in $(u.label)"),
        "numeric" => isnumericcolumn(T),
        "float" => isfloatcolumn(T),
        "heat" => _hasheat(T),
    )
    u === nothing || (d["unit"] = u.label)
    texts = _choicetexts(_choices(a), eltype(a))
    texts === nothing || (d["choices"] = texts)
    return d
end

"Longer lists of choices aren't sent to the window, where a value is then typed."
const MAX_CHOICES = 1000

"A short array as the preview shows it: `[\"a\", \"b\"]` for categories, and `[1.0, 2.0] m` with a unit."
function _show_short(x::AbstractArray)
    a = x isa AbstractRange || !_isoffset(x) ? x : _plainarray(x)
    u = _columnunit(eltype(a))
    u === nothing || return string(_show_start(collect(unitless(a)), 4000), ' ', u.label)
    wraps(i) = isassigned(a, i) && _plainvalue(a[i]) !== a[i]
    if all(i -> isassigned(a, i), eachindex(a)) && any(wraps, eachindex(a))
        # A copy, as writing past the end of the new array could crash Julia if a background task makes `a` longer.
        return _show_start([_plainvalue(v) for v in copy(a)], 4000)
    end
    return _show_start(a, 4000)
end
