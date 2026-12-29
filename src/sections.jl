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
section_list(@nospecialize(x)) = (s = sections(x); s === nothing ? Pair{String,Any}[] : Pair{String,Any}[string(k) => v for (k, v) in s])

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
    return Dict{String,Any}("sections" => first.(list), "sectionplain" => _plainname(x), "plainfirst" => opens_plain(x))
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
