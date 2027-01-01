# What is shown when a method for a type throws, such as one in an extension that a new version of
# its package broke: the usual display of the value, which the methods for any type give.
#
# So the rest of the package calls `_viewkind(x)` and so on rather than `viewkind(x)`. Each request
# about a value then falls back in the same way.

"Call `f(x)`, or if that throws, the method of `f` for any `G`, which a type can't have changed."
function _orusual(f::F, ::Type{G}, @nospecialize(x)) where {F,G}
    return try
        f(x)
    catch err
        _failed_method(f, x, err)
        invoke(f, Tuple{G}, x)
    end
end

const VIEW_KINDS = (:text, :grid, :table, :tree, :image)

_checkedkind(@nospecialize(x)) = (k = viewkind(x); k in VIEW_KINDS ? k : throw(ArgumentError("there is no viewer $(repr(k))")))

function _viewkind(@nospecialize(x))::Symbol
    return try
        _checkedkind(x)
    catch err
        _failed_method(viewkind, x, err)
        invoke(viewkind, Tuple{Any}, x)
    end
end

_showas(@nospecialize(x)) = _orusual(showas, Any, x)
_preview(@nospecialize(x)) = _orusual(preview, Any, x)
_sizestring(@nospecialize(x)) = _orusual(sizestring, Any, x)
_plainvalue(@nospecialize(v)) = _orusual(plainvalue, Any, v)
_axislabels(x::AbstractArray) = _orusual(axislabels, AbstractArray, x)
_storedentries(x::AbstractArray) = _orusual(storedentries, AbstractArray, x)
_showproperties(@nospecialize(x)) = _orusual(showproperties, Any, x)
_canrename(@nospecialize(x)) = _orusual(canrename, Any, x)
_choices(a::AbstractArray) = _orusual(choices, AbstractArray, a)

"What `f(x, args...)` adds to what the window is told of `x`, or nothing if it throws."
_extra(f, @nospecialize(x), args...) = try
    f(x, args...)
catch err
    _failed_method(f, x, err)
    Dict{String,Any}()
end

# Methods are called for each value at each scan, so each is logged once for a type.
const LOGGED_FAILURES = Set{Tuple{Any,Any}}()
const LOGGED_LOCK = ReentrantLock()

function _failed_method(f, @nospecialize(x), err)
    seen = get(task_local_storage(), :VariableExplorer_failures, nothing)
    seen === nothing || push!(seen::Vector{Any}, (f, x, err))
    key = (f, x isa Type ? x : typeof(x))
    isnew = @lock LOGGED_LOCK (key in LOGGED_FAILURES ? false : (push!(LOGGED_FAILURES, key); true))
    isnew && _log_error("A method failed, so the usual display is shown", err; method = f, type = last(key))
    return
end

"Run `f`, and return its value and the methods that failed meanwhile, as `(method, value, error)`."
function _with_failures(f)
    seen = Any[]
    return task_local_storage(f, :VariableExplorer_failures, seen), seen
end

"Say in the description `d` of `x` which of its methods failed."
function _note_failures!(d, seen, @nospecialize(x))
    i = findfirst(((_, v, _),) -> v === x, seen)
    i === nothing && return d
    f, _, err = seen[i]
    what = Base.ispublic(@__MODULE__, nameof(f)) ? "`$f` failed" : "its own failed"
    return _add_note!(d, "usual display, as $what: " * _errortext(err))
end

_errortext(err) = try
    replace(sprint(showerror, err), r"\s*\n\s*" => " ")
catch
    string(typeof(err))
end

function _add_note!(d, note::String)
    note = _truncate(note, 200)
    d["note"] = haskey(d, "note") ? "$(d["note"]) · $note" : note
    return d
end
