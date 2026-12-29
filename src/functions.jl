# Functions that hold data: closures, whose fields are the variables they captured, and structs that are
# a subtype of `Function`, such as `Base.Fix2(+, 2)`. They are shown as a tree of their fields.

"""
Whether the function `f` holds more than other functions and types. `sin ∘ cos` doesn't, nor does a
local function that has captured only itself, to call itself.
"""
holdsdata(f::Function, seen = Base.IdSet{Any}()) = any(1:nfields(f)) do i
    isdefined(f, i) || return true
    v = showas(getfield(f, i))
    v isa Union{Type,Module} && return false
    v isa Function || return true
    v in seen && return false
    push!(seen, v)
    return holdsdata(v, seen)
end

"Whether `x` is a function that has captured variables. Julia makes up a name for its type, which starts with `#`."
isclosure(@nospecialize(x)) = x isa Function && nfields(x) > 0 && startswith(String(nameof(typeof(x))), '#')

# Julia calls the captured variable `k` of a function with keyword arguments `#54#k`.
_fieldlabel(@nospecialize(x), i::Int) = (name = string(fieldname(typeof(x), i)); isclosure(x) ? replace(name, r"^#\d+#(?=\D)" => "") : name)

_functionname(f::Function) = (name = String(nameof(f)); startswith(name, '#') ? "anonymous function" : name)

# With keyword arguments, the variables are in another function, inside the one that is called.
function _captured(f::Function)
    out = Pair{String,Any}[]
    for i in 1:nfields(f)
        name = _fieldlabel(f, i)
        v = _showas(getfield(f, i))
        v === f && continue         # it calls itself
        isclosure(v) && startswith(name, '#') ? append!(out, _captured(v)) : push!(out, name => v)
    end
    return out
end

"The preview of a closure, such as `anonymous function with k = 3`. That of one inside is its name, as it can hold `f` itself."
function _closuretext(f::Function)
    io = IOBuffer()
    print(io, _functionname(f))
    for (k, (name, v)) in enumerate(_captured(f))
        position(io) > MAX_PREVIEW_CHARS && break
        text = isclosure(v) ? _functionname(v) : v isa Core.Box ? "#undef" : _preview(v)
        print(io, k == 1 ? " with " : ", ", name, " = ", text)
    end
    return String(take!(io))
end
