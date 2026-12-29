# The docstrings that the Docs button of a tab shows: that of the variable, if it has one, and that
# of its type.

"The docstring `doc` as HTML, or as plain text if it can't be written as that, under the heading `title`."
function _docentry(title, @nospecialize(doc))
    html = showable(MIME"text/html"(), doc)
    text = html ? sprint(show, MIME"text/html"(), doc) : sprint(show, MIME"text/plain"(), doc)
    return Dict{String,Any}("title" => title, (html ? "html" : "text") => text)
end

"The docstring of the variable `name` of `mod`, or `nothing` if it has none of its own."
function variable_docs(mod::Module, name::Symbol)
    Docs.hasdoc(mod, name) || return nothing
    return _docentry(string(name), Docs.doc(Docs.Binding(mod, name)))
end

"""
The docstring of the type of `x`, or of `x` itself if it is a function, type or module, whose own type says
little. As in the help mode of the REPL, without one this has a summary, such as the fields of the type.
"""
function type_docs(@nospecialize(x))
    # A struct that is a function has a type with a name of its own.
    named = x isa Function && !startswith(String(nameof(typeof(x))), '#')
    documented = x isa Union{Function,Type,Module} && !named ? x : typeof(x)
    # Without its parameters, as the docstring is about all of them.
    title = _attempt(d -> d isa Function ? _functionname(d) : string(nameof(d)), documented, string(documented))
    return _docentry(title, Docs.doc(documented))
end

"""
The value at `path` whose type the user would look up. Types of this package only say how something is
shown, such as a block of cells, so then it is what that was made from.
"""
function _documented(srv::ExplorerServer, name, path)
    root = something(lookup(srv.tracker, name))
    for k in length(path):-1:1
        x = _resolve(srv, root, path[1:k])
        parentmodule(typeof(x)) === @__MODULE__() || return x
    end
    return root
end

"What the Docs button shows for the value at `path` of the variable `name`."
function documentation(srv::ExplorerServer, name, path)
    docs = [type_docs(_documented(srv, name, path))]
    # A debugger's variables are copies in a module of their own, so they have no docstrings.
    if isempty(path) && srv.session === nothing
        own = variable_docs(srv.tracker.mod, Symbol(name))
        own === nothing || pushfirst!(docs, own)
    end
    return docs
end
