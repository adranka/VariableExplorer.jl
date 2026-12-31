# The docstrings that the Docs button of a tab shows: that of the variable, if it has one, and that
# of its type.

"The docstring `doc` as HTML, or as plain text if it can't be written as that, under the heading `title`."
function _docentry(title, @nospecialize(doc))
    html = showable(MIME"text/html"(), doc)
    text = html ? sprint(show, MIME"text/html"(), doc) : sprint(show, MIME"text/plain"(), doc)
    return Dict{String,Any}("title" => title, (html ? "html" => _highlight_blocks(text) : "text" => text))
end

# The parts of code that have a color, by the face that JuliaSyntaxHighlighting gives them. Most of those faces look
# like other text by default, so the page has colors of its own for these, which depend on its theme.
const CODE_PARTS = Dict(:julia_keyword => "keyword", :julia_label => "keyword", :julia_comment => "comment",
    :julia_string => "string", :julia_string_delim => "string", :julia_char => "string", :julia_char_delim => "string",
    :julia_regex => "string", :julia_cmd => "string", :julia_cmd_delim => "string", :julia_cmdstring => "string",
    :julia_backslash_literal => "constant", :julia_number => "constant", :julia_bool => "constant",
    :julia_symbol => "constant", :julia_singleton_identifier => "constant", :julia_macro => "macro",
    :julia_type => "type", :julia_funcall => "call", :julia_funcdef => "call", :julia_builtin => "call")

const HTML_ENTITIES = Dict("lt" => "<", "gt" => ">", "amp" => "&", "quot" => "\"")
_unescape_html(s) = replace(s, r"&(#\d+|lt|gt|amp|quot);" => m -> m[2] == '#' ? string(Char(parse(UInt32, m[3:end-1]))) : HTML_ENTITIES[m[2:end-1]])
_escape_html(s) = replace(s, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;")
_codepart(text, part) = "<span class=\"code-$part\">$(_escape_html(text))</span>"

"The docstring `html` with colors in its blocks of Julia code, for which the page has the classes."
function _highlight_blocks(html::AbstractString)
    block = r"(<pre><code class=\"language-(?:julia-repl|julia|jldoctest)(?![\w-])[^\"]*\">)(.*?)(?=</code></pre>)"s
    return replace(html, block => function (whole)
        pre, tag, code = split(whole, '>'; limit = 3)
        return try
            "$pre>$tag>" * _highlight_code(_unescape_html(code))
        catch err
            _log_error("Can't highlight the code of a docstring", err)
            whole
        end
    end)
end

"""
The Julia `code` as HTML. If it is copied from the REPL, only what was typed has colors, and not the output. That is
also so for what follows `# output` in a doctest.
"""
function _highlight_code(code::AbstractString)
    lines = split(code, '\n')
    repl = any(startswith("julia> "), lines)
    out, typed, prompt = String[], String[], ""
    # What is typed on several lines is read as one.
    function finish()
        isempty(typed) || push!(out, prompt * _highlight_julia(join(typed, '\n')))
        empty!(typed)
    end
    intyped = !repl
    for line in lines
        if repl && startswith(line, "julia> ")
            finish()
            prompt = _codepart("julia>", "prompt")
            push!(typed, chopprefix(line, "julia>"))
            intyped = true
        elseif intyped && (repl ? startswith(line, "       ") : line != "# output")
            push!(typed, line)
        else
            finish()
            push!(out, _escape_html(line))
            intyped = false
        end
    end
    finish()
    return join(out, '\n')
end

function _highlight_julia(code::AbstractString)
    return sprint() do io
        for (text, annotations) in Base.eachregion(JuliaSyntaxHighlighting.highlight(code))
            i = findlast(a -> a.label === :face && haskey(CODE_PARTS, a.value), annotations)
            print(io, i === nothing ? _escape_html(text) : _codepart(text, CODE_PARTS[annotations[i].value]))
        end
    end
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
