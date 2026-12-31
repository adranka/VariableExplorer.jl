# Values with several parts worth a view of their own, such as the coefficients and the residuals
# of a regression. A tab has a button for each, and one for the value itself.

"""
    sections(x) -> Union{Nothing,Vector,Tuple}

The parts of `x` that its tab has buttons for, as pairs of a name and a value, or `nothing` if it
has none. The tab opens with the first. Each is shown as a variable with that value would be. Add a
method for your own type.

A value can also be a function without arguments that returns it, which is called when the section
is opened.
"""
sections(@nospecialize(x)) = nothing

"The sections of `x` as a vector of pairs, which is empty if it has none."
function section_list(@nospecialize(x))
    s = sections(x)
    list = s === nothing ? Pair{String,Any}[] : Pair{String,Any}[string(k) => v for (k, v) in s]
    isempty(list) && _hasproperties(x) && push!(list, "Properties" => ReadProperties(x))
    return list
end

# The tree of a struct shows its fields. Those of a type with a `propertynames` of its own can be internal, and what
# its users see as `x.name` something else. As `getproperty` can run any code, it's called only when the section is opened.

"""
    showproperties(x) -> Bool

Whether the tab of `x` has a **Properties** button, for a table of what `x.name` gives for each of
`propertynames(x)`. By default it has if its type has a `propertynames` method of its own. Add a method for your
own type to hide the button, or to show it if the type only has a `getproperty` method.

Only what is shown as a tree has the button, and not if it has [`sections`](@ref) or can be shown as a picture.
"""
function showproperties(@nospecialize(x))
    return try
        which(propertynames, Tuple{typeof(x)}) !== which(propertynames, Tuple{Any})
    catch
        false       # ambiguous
    end
end
# The tree shows what these hold, whatever methods a package adds for them, as TypedTables.jl does for named tuples.
showproperties(::Union{AbstractDict,AbstractSet,Tuple,NamedTuple,Pair}) = false

# The tab of a plot or image switches between its picture and its fields.
_hasproperties(@nospecialize(x)) = _viewkind(x) === :tree && _showproperties(x) && picturemime(x) === nothing

"The section with the properties of `x`, as a function that reads them."
struct ReadProperties <: Function
    x::Any
end
(r::ReadProperties)() = property_table(r.x)

"""
A table of the properties of `x`, with their values and types. A property that throws has the error as its value.
Those left after `seconds` aren't read.
"""
function property_table(@nospecialize(x); seconds::Real = MAX_READ_SECONDS)
    names = collect(Any, propertynames(x))
    deadline = time() + seconds
    values, types = Any[], String[]
    for name in names
        value, type = if time() > deadline
            "not read, as those before it took too long", ""
        else
            try
                v = getproperty(x, name)
                v, typestring(v)
            catch err
                err isa InterruptException && rethrow()
                _errortext(err), "error"
            end
        end
        push!(values, value)
        push!(types, type)
    end
    return (; property = String[string(n) for n in names], value = values, type = types)
end

"Whether the sections in `list` are only the properties, which the type didn't ask for."
_onlyproperties(list) = length(list) == 1 && last(only(list)) isa ReadProperties

"The value of the section `name` in `list`, wrapped in `Some`, or `nothing` if it isn't there (any more)."
function find_section(list, name::AbstractString)
    i = findfirst(s -> first(s) == name, list)
    i === nothing && return nothing
    v = last(list[i])
    return Some(v isa Function ? v() : v)
end

"What a tab needs to know to switch between the sections of `x`, which are in `list`."
function section_info(@nospecialize(x), list)
    isempty(list) && return Dict{String,Any}()
    return Dict{String,Any}("sections" => first.(list), "sectionplain" => _plainname(x), "plainfirst" => opens_plain(x) || _onlyproperties(list))
end

"Whether the tab of `x` opens with the value itself rather than with its first section."
opens_plain(@nospecialize(x)) = false

"The name of the button that shows `x` itself."
function _plainname(@nospecialize(x))
    kind = _viewkind(x)
    return kind === :grid ? "Array" : kind === :table ? "Table" : kind === :tree ? (x isa Union{AbstractDict,AbstractSet} ? "Entries" : "Fields") : "Text"
end

"""
How many steps of `path` lead to the value whose section it shows, or `nothing` if it doesn't show
one. The section itself can be shown in another view (see `tableview`).
"""
function section_parent(path)
    for k in length(path):-1:1
        haskey(path[k], "v") || return haskey(path[k], "section") ? k - 1 : nothing
    end
    return nothing
end
