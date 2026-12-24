# A local HTTP and WebSocket server that the window talks to.
#
# It listens on 127.0.0.1 only, on a random port unless one is chosen, and every request must carry a random
# token, so other web pages and other users of the machine can't read the variables.
#
# Messages from the window are JSON objects with an `id`, a `type`, a variable `name`
# and a `path` to a value inside it; each gets a reply with the same `id`. The server
# also pushes `update` messages when variables change. Replies carry the variable's
# `version`; `set_cell` and `set_value` messages, which edit a value, carry the version
# they were made against and are refused if the variable has changed since. `set_cell` also
# carries the value the window showed, which must still be there. While the REPL runs a
# command, requests that read a value are refused with `busy`; the `update` that follows
# the command tells the window to ask again.
#
# Copying and exporting go over plain HTTP instead (`/data`), so that a big value can be
# streamed to a file without passing through a WebSocket message. So do saving and loading
# JLD2 files (see jld2.jl).

const ASSETS = normpath(joinpath(@__DIR__, "..", "assets"))

const STATIC_FILES = Dict(
    "/app.js" => ("app.js", "text/javascript; charset=utf-8"),
    "/pivot.js" => ("pivot.js", "text/javascript; charset=utf-8"),
    "/select.js" => ("select.js", "text/javascript; charset=utf-8"),
    "/style.css" => ("style.css", "text/css; charset=utf-8"),
    "/logo.ico" => ("logo.ico", "image/x-icon"),
    "/vendor/ag-grid-community.min.js" => ("vendor/ag-grid-community.min.js", "text/javascript; charset=utf-8"),
)

"A loaded file, kept because JLD2 made up types for some of its variables: name => value."
struct StandIns
    file::String
    vars::Dict{Symbol,Any}
end

mutable struct ExplorerServer
    http::Any
    port::Int
    token::String
    tracker::Tracker
    clients::Vector{HTTP.WebSockets.WebSocket}
    lock::ReentrantLock
    tablecache::Dict{String,Any}
    readonly::Bool
    undo::Vector{CellEdit}       # oldest first
    synclock::ReentrantLock      # guards the fields below
    locals::Union{Nothing,ExplorerServer}       # for the variables where a debugger has stopped
    localsversion::Int           # the next version number for those variables
    session::Any                 # the `DebugSession` whose variables this is for, or `nothing`
    saved::Union{Nothing,Tuple{String,String}}  # guarded by `lock`: id and path of a file to download
    standins::Vector{StandIns}   # guarded by `lock`
end

ExplorerServer(http, port, token, tracker, clients, lock, tablecache, readonly, undo) =
    ExplorerServer(http, port, token, tracker, clients, lock, tablecache, readonly, undo, ReentrantLock(), nothing, 1, nothing, nothing, StandIns[])

const PROTOCOL_VERSION = 1

function start_server(tracker::Tracker; port::Integer = 0, readonly::Bool = false)
    token = Random.randstring(Random.RandomDevice(), 32)
    srv = ExplorerServer(nothing, 0, token, tracker, HTTP.WebSockets.WebSocket[], ReentrantLock(), Dict{String,Any}(), readonly, CellEdit[])
    srv.http = HTTP.listen!("127.0.0.1", port) do stream
        handle_stream(srv, stream)
    end
    srv.port = HTTP.port(srv.http)
    return srv
end

# Throw an error if the server couldn't listen on `port`.
function _check_port(port::Integer)
    http = try
        HTTP.listen!(_ -> nothing, "127.0.0.1", port)
    catch err
        error("VariableExplorer can't use port $port, maybe because another program does. Choose another one, or leave out `port` to use any free one. ($(sprint(showerror, err)))")
    end
    HTTP.forceclose(http)
    return
end

function stop_server(srv::ExplorerServer)
    clients = @lock srv.lock copy(srv.clients)
    for ws in clients
        try
            close(ws)
        catch
        end
    end
    try
        HTTP.forceclose(srv.http)
    catch
    end
    saved = @lock srv.lock (was = srv.saved; srv.saved = nothing; was)
    saved === nothing || _discard(saved[2])
    standins = @lock srv.lock (was = copy(srv.standins); empty!(srv.standins); was)
    foreach(s -> _discard(s.file), standins)
    return
end

server_url(srv::ExplorerServer) = "http://127.0.0.1:$(srv.port)/?token=$(srv.token)"

hasclients(srv::ExplorerServer) = @lock srv.lock !isempty(srv.clients)

# Compare without stopping at the first difference, so timing reveals nothing.
function _token_ok(srv::ExplorerServer, given)
    given isa AbstractString || return false
    a, b = codeunits(srv.token), codeunits(given)
    length(a) == length(b) || return false
    acc = 0x00
    for i in eachindex(a, b)
        acc |= a[i] ⊻ b[i]
    end
    return acc == 0x00
end

_allowed_hosts(srv) = ("127.0.0.1:$(srv.port)", "localhost:$(srv.port)")
_allowed_origins(srv) = ("http://127.0.0.1:$(srv.port)", "http://localhost:$(srv.port)")

function _respond(stream, status::Integer, body; contenttype = "text/plain; charset=utf-8")
    HTTP.setstatus(stream, status)
    HTTP.setheader(stream, "Content-Type" => contenttype)
    HTTP.setheader(stream, "Cache-Control" => "no-store")
    HTTP.setheader(stream, "X-Content-Type-Options" => "nosniff")
    HTTP.startwrite(stream)
    write(stream, body)
    return
end

function handle_stream(srv::ExplorerServer, stream)
    req = stream.message
    # Refusing other Host names stops DNS-rebinding pages from reaching the server.
    if !(HTTP.header(req, "Host", "") in _allowed_hosts(srv))
        return _respond(stream, 403, "Forbidden")
    end
    uri = HTTP.URI(req.target)
    query = HTTP.queryparams(uri.query)
    path = uri.path
    if path == "/ws"
        HTTP.WebSockets.isupgrade(req) || return _respond(stream, 400, "Expected a WebSocket")
        _token_ok(srv, get(query, "token", nothing)) || return _respond(stream, 403, "Forbidden")
        HTTP.WebSockets.upgrade(stream; check_origin = (r, origin) -> origin in _allowed_origins(srv)) do ws
            session(srv, ws)
        end
    elseif path == "/" || path == "/index.html"
        _token_ok(srv, get(query, "token", nothing)) || return _respond(stream, 403, "Forbidden")
        html = read(joinpath(ASSETS, "index.html"), String)
        _respond(stream, 200, html; contenttype = "text/html; charset=utf-8")
    elseif path == "/data"
        _token_ok(srv, get(query, "token", nothing)) || return _respond(stream, 403, "Forbidden")
        serve_data(srv, stream, query)
    elseif path in ("/save", "/saved", "/load", "/fix")
        _token_ok(srv, get(query, "token", nothing)) || return _respond(stream, 403, "Forbidden")
        req.method == (path == "/saved" ? "GET" : "POST") || return _respond(stream, 405, "Method not allowed")
        serve = path == "/save" ? serve_save : path == "/saved" ? serve_saved : path == "/fix" ? serve_fix : serve_load
        # Loaded values can have types defined after the server started.
        Base.invokelatest(serve, srv, stream, query)
    elseif haskey(STATIC_FILES, path)
        file, ctype = STATIC_FILES[path]
        _respond(stream, 200, read(joinpath(ASSETS, file)); contenttype = ctype)
    else
        _respond(stream, 404, "Not found")
    end
    return
end

# ---------------------------------------------------------------------------
# WebSocket sessions

function _send(ws, msg)
    HTTP.WebSockets.send(ws, _json(msg))
end

# Strings in Julia can hold bytes that aren't valid UTF-8, and a browser closes the
# connection when it receives some.
_json(msg) = _validtext(JSON.json(msg))
_validtext(s::String) = isvalid(s) ? s : map(c -> isvalid(c) ? c : '\ufffd', s)

function broadcast_message(srv::ExplorerServer, msg)
    clients = @lock srv.lock copy(srv.clients)
    isempty(clients) && return
    text = _json(msg)
    for ws in clients
        try
            HTTP.WebSockets.send(ws, text)
        catch
            @lock srv.lock filter!(c -> c !== ws, srv.clients)
        end
    end
    return
end

function on_tracker_change(srv::ExplorerServer, added, changed, removed, command::Bool)
    # Tables are cached per command; an in-place edit invalidates them.
    if command || !isempty(changed) || !isempty(removed)
        @lock srv.lock empty!(srv.tablecache)
    end
    # The old values kept for undo must not outlive their variable.
    isempty(removed) || @lock srv.lock filter!(e -> !(e.name in removed), srv.undo)
    broadcast_message(srv, Dict{String,Any}(
        "type" => "update",
        "added" => added,
        "changed" => changed,
        "removed" => removed,
        "command" => command,
        "scope" => srv.session === nothing ? "" : "locals",
    ))
    prune_standins!(srv) && broadcast_message(srv, standins_message(srv))
    return
end

function hello_message(srv::ExplorerServer)
    return Dict{String,Any}(
        "type" => "hello",
        "protocol" => PROTOCOL_VERSION,
        "module" => _isworkspace(srv.tracker.mod) ? "Notebook" : string(srv.tracker.mod),
        "julia" => string(VERSION),
        "readonly" => srv.readonly,
        "debug" => _islogging(),
        "vars" => snapshot(srv.tracker),
        "standins" => standin_names(srv),
        "locals" => (child = srv.locals; child === nothing ? nothing : locals_message(child)),
    )
end

function session(srv::ExplorerServer, ws)
    @lock srv.lock push!(srv.clients, ws)
    try
        # The tracker skips work while no window is open, so catch up first. Edits made
        # meanwhile didn't clear the cache either.
        @lock srv.lock empty!(srv.tablecache)
        if wait_idle(srv.tracker, IDLE_TIMEOUT)
            sync!(srv, :full)
            Base.invokelatest(scan!, srv.tracker; full = true)
        else
            request_scan(srv.tracker, :command)   # runs once the command ends
        end
        _send(ws, hello_message(srv))
        for raw in ws
            reply = handle_message(srv, raw)
            reply === nothing || _send(ws, reply)
        end
    finally
        @lock srv.lock filter!(c -> c !== ws, srv.clients)
    end
    return
end

struct VariableGone <: Exception
    name::String
end
Base.showerror(io::IO, e::VariableGone) = print(io, "variable `", e.name, "` no longer exists")

struct Busy <: Exception end
Base.showerror(io::IO, ::Busy) = print(io, "Julia is running a command. Try again when it finishes.")

# Most commands end within moments, so wait this long before refusing a request.
const IDLE_TIMEOUT = 0.25

# Reading or changing a value while a command uses it is unsafe.
_require_idle(srv::ExplorerServer) = wait_idle(srv.tracker, IDLE_TIMEOUT) || throw(Busy())

"The server for the variables that `msg` is about: those of the module, or a debugger's."
function _scoped(srv::ExplorerServer, msg)
    get(msg, "scope", "") == "locals" || return srv
    child = srv.locals
    child === nothing && throw(VariableGone(string(get(msg, "name", ""))))
    return child
end

# Rebinding a debugger's copy of a local variable wouldn't change the program's own.
# Nor can a variable be set to a new value of what is only shown in its place (see `showas`).
_editable(srv::ExplorerServer, name, path, @nospecialize(x)) = !srv.readonly && editable(srv.tracker.mod, name, path, x) &&
    !any(s -> haskey(s, "section"), path) && !_incopy(srv, name, path) &&
    (_viewkind(x) !== :text || (srv.session === nothing && _showsitself(srv, name)))

"Whether `path` leads through a column that its table made for us, so that an edit would be lost."
function _incopy(srv::ExplorerServer, name, path)
    return any(eachindex(path)) do k
        col = get(path[k], "col", nothing)
        col isa AbstractString || return false
        t = resolve_path(something(lookup(srv.tracker, name)), path[1:k-1])
        return !_columnar(t) || _column(t, col) !== _column(t, col)
    end
end

function _showsitself(srv::ExplorerServer, name)
    found = lookup(srv.tracker, name)
    return found !== nothing && _showas(something(found)) === something(found)
end

function handle_message(srv::ExplorerServer, raw)
    msg = try
        JSON.parse(raw isa AbstractString ? raw : String(raw))
    catch
        return Dict{String,Any}("type" => "reply", "id" => nothing, "ok" => false, "error" => "invalid JSON")
    end
    id = get(msg, "id", nothing)
    try
        # A connection lives across REPL commands; only the latest world sees new globals.
        data = Base.invokelatest(dispatch, _scoped(srv, msg), string(get(msg, "type", "")), msg)
        return Dict{String,Any}("type" => "reply", "id" => id, "ok" => true, "data" => data)
    catch err
        _log_error("A request failed", err; type = get(msg, "type", nothing), name = get(msg, "name", nothing), path = get(msg, "path", nothing))
        gone = err isa Union{VariableGone,EntryGone}
        return Dict{String,Any}("type" => "reply", "id" => id, "ok" => false, "gone" => gone, "busy" => err isa Busy,
            "error" => _truncate(sprint(showerror, err), 2000))
    end
end

function _target(srv::ExplorerServer, msg)
    name = string(msg["name"])
    found = lookup(srv.tracker, name)
    found === nothing && throw(VariableGone(name))
    path = get(msg, "path", nothing)
    path === nothing && (path = Any[])
    return name, path, _resolve(srv, something(found), path)
end

_resolve(srv::ExplorerServer, @nospecialize(root), path) =
    resolve_path(root, path; pivot = (x, step) -> _pivot(srv, x, step), section = (x, name) -> _section(srv, x, name), block = (x, step) -> _block(srv, x, step))

"The value that `make` returns, cached under `key` until the next command. `x`, whose `objectid` is in the key, is kept with it."
function _cached(make, srv::ExplorerServer, key::String, @nospecialize(x))
    cached = @lock srv.lock get(srv.tablecache, key, nothing)
    cached === nothing || return cached[2]
    v = make()
    @lock srv.lock srv.tablecache[key] = (x, v)
    return v
end

_sections(srv::ExplorerServer, @nospecialize(x)) = _cached(() -> section_list(x), srv, "sections|$(objectid(x))", x)
_section(srv::ExplorerServer, @nospecialize(x), name) = _cached(() -> find_section(_sections(srv, x), name), srv, "section|$(objectid(x))|$name", x)

# The rows of a block of a sorted table are found by sorting it, which is slow to do for each request.
_block(srv::ExplorerServer, @nospecialize(x), step) =
    _viewkind(x) === :table ? _cached(() -> block_step(x, step), srv, "block|$(objectid(x))|$(JSON.json(step))", x) : block_step(x, step)

"Add to `d`, the description of `x` at `path`, the sections to switch between."
function _add_sections!(d, srv::ExplorerServer, name, path, @nospecialize(x))
    x isa Union{PivotOutput,DerivedTable,TableBlock} && section_parent(path) === nothing && return d
    k = section_parent(path)
    whole = k === nothing ? (x isa Picture ? x.value : x) : _resolve(srv, something(lookup(srv.tracker, name)), path[1:k])
    list = try
        _sections(srv, whole)
    catch err
        _log_error("Can't list the sections of a value", err; name)
        return _add_note!(d, "no sections: " * _errortext(err))
    end
    merge!(d, section_info(whole, list))
    if k !== nothing && any(s -> first(s) == path[k+1]["section"], list)
        d["type"] = typestring(whole)
        # A section that is a picture has no other view.
        x isa Picture && length(path) == k + 1 && foreach(key -> delete!(d, key), ("tableview", "plainview", "opentable"))
    end
    return d
end

const MAX_CACHED_PIVOTS = 8

# Pivot tables are cached until the next command, like the columns of tables. The cache
# keeps `x`, so that no other table can get its `objectid`.
function _pivot(srv::ExplorerServer, @nospecialize(x), step)
    key = string("pivot|", objectid(x), "|", JSON.json(step))
    cached = @lock srv.lock get(srv.tablecache, key, nothing)
    cached === nothing || return cached[2]
    p = pivot_step(x, step)
    @lock srv.lock begin
        # Every change of a layout makes another one.
        old = filter(startswith("pivot|"), keys(srv.tablecache))
        length(old) >= MAX_CACHED_PIVOTS && foreach(k -> delete!(srv.tablecache, k), old)
        srv.tablecache[key] = (x, p)
    end
    return p
end

function _columns(srv::ExplorerServer, name, path, x)
    x isa PivotOutput && return x
    key = string(name, "|", JSON.json(path), "|", objectid(x))
    cached = @lock srv.lock get(srv.tablecache, key, nothing)
    cached === nothing || return cached
    cols = tablecolumns(x)
    @lock srv.lock srv.tablecache[key] = cols
    return cols
end

# The rows of a table after sorting and filtering, cached until the next command so that
# scrolling doesn't sort again.
function _view_rows(srv::ExplorerServer, name, path, x, cols, msg)
    sortspec = something(get(msg, "sort", nothing), Any[])
    filterspec = something(get(msg, "filter", nothing), Any[])
    isempty(sortspec) && isempty(filterspec) && return nothing
    key = string("view|", name, "|", JSON.json(path), "|", objectid(x))
    spec = JSON.json((sortspec, filterspec))
    cached = @lock srv.lock get(srv.tablecache, key, nothing)
    cached !== nothing && cached[1] == spec && return cached[2]
    rows = table_rows(cols, sortspec, filterspec)
    @lock srv.lock srv.tablecache[key] = (spec, rows)
    return rows
end

function _check_edit(srv::ExplorerServer, name, msg)
    srv.readonly && throw(EditError("the explorer is read-only"))
    v = get(msg, "version", nothing)
    v == version_of(srv.tracker, name) ||
        throw(EditError("`$name` changed since this tab loaded it. The tab now shows its new value."))
    return
end

function _after_edit(srv::ExplorerServer, name, value, from)
    _rescan(srv)
    # The scan only notices a change of the preview, which most cells aren't part of. Tabs of the
    # same variable, or of another that shares its data, show the edit too. `from` is the tab it
    # was made in, which does already.
    broadcast_message(srv, Dict{String,Any}("type" => "edited", "from" => from))
    return Dict{String,Any}("value" => value, "version" => version_of(srv.tracker, name))
end

"Show the windows what they changed."
function _rescan(srv::ExplorerServer)
    # Sorted and filtered rows may have moved.
    @lock srv.lock empty!(srv.tablecache)
    # Update the list and other tabs now, rather than at the next timed scan.
    Base.invokelatest(scan!, srv.tracker; full = true)
    # A local variable and one of the module can be the same array.
    (srv.session === nothing && srv.locals === nothing) || debugger_ran()
    return
end

function _record_edit(srv::ExplorerServer, e::CellEdit)
    @lock srv.lock begin
        push!(srv.undo, e)
        length(srv.undo) > MAX_UNDO && popfirst!(srv.undo)
    end
    return
end

_undo_count(srv::ExplorerServer, name, tab) =
    @lock srv.lock count(e -> e.name == name && e.tab == tab, srv.undo)

"Undo the last edit made in a tab. An edit that can't be undone is dropped."
function _undo!(srv::ExplorerServer, name::String, tab::String, from = nothing)
    srv.readonly && throw(EditError("the explorer is read-only"))
    e = @lock srv.lock begin
        i = findlast(e -> e.name == name && e.tab == tab, srv.undo)
        i === nothing ? nothing : popat!(srv.undo, i)
    end
    e === nothing && throw(EditError("nothing to undo in this tab"))
    found = lookup(srv.tracker, name)
    found === nothing && throw(VariableGone(name))
    root = something(found)
    objectid(root) == e.root || throw(EditError("can't undo: `$name` was replaced after the edit"))
    x = resolve_path(root, e.path)
    v = undo_cell!(x, e)
    reply = _after_edit(srv, name, shownvalue(first(_cell_location(x, e.row, e.col)), v), from)
    # Where the edit was, so that the window can show it.
    merge!(reply, Dict{String,Any}("path" => e.path, "row" => e.row, "col" => e.col, "undo" => _undo_count(srv, name, tab)))
    return reply
end

function dispatch(srv::ExplorerServer, type::String, msg)
    if type == "list"
        return snapshot(srv.tracker)
    elseif type == "log"
        # An error in the page, or one that it showed.
        @debug "In the window" exception = _truncate(string(get(msg, "text", "")), 5000)
        return nothing
    end
    _require_idle(srv)
    if type == "describe"
        ((name, path, x), d), failures = _with_failures() do
            target = name, path, x = _target(srv, msg)
            described = describe(x; tablecache = v -> _columns(srv, name, path, v), from = Int(get(msg, "from", 0)))
            _attempt(_preview, x, "")       # to say so if it fails, which the list doesn't
            target, described
        end
        _note_failures!(d, failures, x)
        _add_sections!(d, srv, name, path, x)
        d["version"] = version_of(srv.tracker, name)
        d["undo"] = _undo_count(srv, name, JSON.json(path))
        # Not if it is shown in another way than it should be.
        d["editable"] = d["kind"] == string(_viewkind(x)) && _editable(srv, name, path, x)
        if d["editable"] && d["kind"] == "text"
            d["edittext"] = edit_text(x)
            d["example"] = x isa SCALAR_TYPES ? "Type a value, such as 2.5, :name or missing." : "Type a value, such as $(edit_text(x))."
            d["editkind"] = x isa AbstractString ? "string" : "line"
        end
        return d
    elseif type == "slice"
        name, path, x = _target(srv, msg)
        r0, r1 = Int(msg["r0"]), Int(msg["r1"])
        c0, c1 = Int(msg["c0"]), Int(msg["c1"])
        kind = _viewkind(x)
        reply = Dict{String,Any}("version" => version_of(srv.tracker, name))
        if kind === :grid
            reply["rows"] = grid_slice(x, r0, r1, c0, c1)
            merge!(reply, _extra(slice_labels, x, r0, r1, c0, c1))
            step = isempty(path) ? nothing : last(path)
            if step !== nothing && haskey(step, "s")
                # The keys of the slice itself, which the slice no longer has.
                whole = _resolve(srv, something(lookup(srv.tracker, name)), path[1:end-1])
                reply["at"] = position_labels(whole, step["s"])
            end
        elseif kind === :table
            cols = _columns(srv, name, path, x)
            rows = _view_rows(srv, name, path, x, cols, msg)
            reply["rows"] = table_slice(cols, r0, r1, c0, c1; rows)
            if rows !== nothing
                # The row numbers of the original table, and how many rows pass the filters.
                reply["index"] = rows[clamp(r0 + 1, 1, length(rows) + 1):clamp(r1, 0, length(rows))]
                reply["total"] = length(rows)
            end
            x isa PivotTable && (reply["ids"] = pivot_row_ids(x, r0, r1; rows))
        else
            throw(ArgumentError("`$name` is not shown as a grid"))
        end
        return reply
    elseif type == "summary"
        # Statistics and plots of column `col` (from 0), of the rows that pass the filters.
        name, path, x = _target(srv, msg)
        col = Int(msg["col"])
        if _viewkind(x) === :table
            cols = _columns(srv, name, path, x)
            names = Tables.columnnames(cols)
            0 <= col < length(names) || throw(ArgumentError("no column $col"))
            rows = _view_rows(srv, name, path, x, cols, msg)
            d = column_summary(Tables.getcolumn(cols, collect(names)[col+1]), rows)
            x isa StoredTable && (d["pattern"] = stored_pattern(x.array))
            return d
        elseif _viewkind(x) === :grid && ndims(x) <= 2
            d = column_summary(ndims(x) == 2 ? view(x, :, _at(axes(x, 2), col + 1)) : vec(x))
            d["pattern"] = matrix_pattern(x)
            return d
        end
        throw(ArgumentError("`$name` is not shown as a grid"))
    elseif type == "pivot_items"
        # The items of a `field` of a table, whose text contains `search`, to filter a pivot by.
        name, path, x = _target(srv, msg)
        _viewkind(x) === :table || throw(ArgumentError("`$name` is not shown as a table"))
        return pivot_items(_columns(srv, name, path, x), msg["field"], string(get(msg, "search", "")))
    elseif type == "export_info"
        name, path, x = _target(srv, msg)
        title = string(something(get(msg, "title", nothing), name))
        return Dict{String,Any}("filename" => export_filename(title, x), "dir" => pwd())
    elseif type == "children"
        name, path, x = _target(srv, msg)
        return children(x, Int(get(msg, "from", 0)))
    elseif type == "set_cell"
        # name, path, row (counted from 1 in the original order), col (from 0), the typed
        # value, the version and cell value (`old`) the window saw, and the path of the tab.
        name, path, x = _target(srv, msg)
        _check_edit(srv, name, msg)
        _editable(srv, name, path, x) || throw(EditError("`$name` can't be edited here"))
        row, col = Int(msg["row"]), Int(msg["col"])
        check_shown(x, row, col, get(msg, "old", nothing))
        root = objectid(something(lookup(srv.tracker, name)))
        old = cell_content(x, row, col)
        v = set_cell!(x, row, col, string(msg["value"]))
        tab = JSON.json(get(msg, "tab", path))
        _record_edit(srv, CellEdit(name, tab, root, path, row, col, old, v))
        reply = _after_edit(srv, name, shownvalue(first(_cell_location(x, row, col)), v), get(msg, "from", nothing))
        reply["undo"] = _undo_count(srv, name, tab)
        return reply
    elseif type == "undo"
        # name and the path of the tab whose last cell edit to undo.
        return _undo!(srv, string(msg["name"]), JSON.json(something(get(msg, "path", nothing), Any[])), get(msg, "from", nothing))
    elseif type == "set_value"
        # Rebinds a top-level scalar variable: name, the typed value and the version.
        name, path, x = _target(srv, msg)
        _check_edit(srv, name, msg)
        _editable(srv, name, path, x) && isempty(path) && _viewkind(x) === :text ||
            throw(EditError("`$name` can't be edited here"))
        v = set_variable!(srv.tracker.mod, name, x, string(msg["value"]))
        return _after_edit(srv, name, cellvalue(v), get(msg, "from", nothing))
    end
    throw(ArgumentError("unknown message type `$type`"))
end

# ---------------------------------------------------------------------------
# Copying and exporting
#
# GET /data?token=…&name=…&scope=…&path=…&mode=copy|julia|export, with `sort` and `filter` as
# in a `slice` message so that a table is copied or exported as the window shows it.
# `path`, `sort` and `filter` are JSON, as is `range`, the block of cells to copy (see
# `write_range`). A copy is tab-separated or plain text, a Julia
# copy is code that rebuilds the value, and an export is a CSV or text file download.

function serve_data(srv::ExplorerServer, stream, query)
    local name, path, x, msg
    try
        msg = Dict{String,Any}("name" => query["name"])
        for k in ("path", "sort", "filter", "range")
            haskey(query, k) && (msg[k] = JSON.parse(query[k]))
        end
        haskey(query, "title") && (msg["title"] = query["title"])
        srv = _scoped(srv, Dict("name" => query["name"], "scope" => get(query, "scope", "")))
        _require_idle(srv)
        name, path, x = Base.invokelatest(_target, srv, msg)
    catch err
        _log_error("Copying or exporting failed", err; name = get(query, "name", nothing))
        status = err isa Union{VariableGone,EntryGone} ? 404 : err isa Busy ? 503 : 400
        return _respond(stream, status, _truncate(sprint(showerror, err), 2000))
    end
    mode = get(query, "mode", "copy")
    mode in ("copy", "julia", "export") || return _respond(stream, 400, "unknown mode `$mode`")
    return Base.invokelatest(_serve_value, srv, stream, name, path, x, msg, mode)
end

function _serve_value(srv::ExplorerServer, stream, name, path, x, msg, mode::String)
    if x isa Picture
        mode == "julia" || return _serve_picture(stream, name, x, msg, mode)
        x = x.value
    end
    download = mode == "export"
    tabular = istabular(x)
    cols = rows = nothing
    body = IOBuffer()
    try
        if tabular && _viewkind(x) === :table
            cols = _columns(srv, name, path, x)
            rows = _view_rows(srv, name, path, x, cols, msg)
        end
        range = get(msg, "range", nothing)
        if range !== nothing
            mode == "copy" && tabular || return _respond(stream, 400, "only cells can be copied as a range")
            ncells = range_cells(x, range; rows, cols)
            ncells > MAX_COPY_CELLS && return _respond(stream, 413, "The selection is too big to copy ($ncells cells).")
            write_range(body, x, range; rows, cols)
            body.size > MAX_COPY_BYTES && return _respond(stream, 413, "The selection is too big to copy ($(Base.format_bytes(body.size))).")
            return _respond(stream, 200, take!(body))
        end
        if !download
            # The clipboard holds the whole copy in memory, as does the page on its way.
            if tabular && copy_cells(x, cols, rows) > MAX_COPY_CELLS
                return _respond(stream, 413, "`$name` is too big to copy ($(copy_cells(x, cols, rows)) cells). Export it to a file instead.")
            end
            if mode == "julia"
                write_julia(body, x; rows, cols)
            else
                tabular ? write_delimited(body, x, '\t'; rows, cols) : write_text(body, x)
            end
            if body.size > MAX_COPY_BYTES
                return _respond(stream, 413, "`$name` is too big to copy ($(Base.format_bytes(body.size))). Export it to a file instead.")
            end
            code = take!(body)
            if mode == "julia" && !parses_as_julia(String(copy(code)))
                return _respond(stream, 422, "`$name` doesn't print as Julia code, so it can't be copied as code. Copy it as text instead.")
            end
            return _respond(stream, 200, code)
        end
    catch err
        _log_error("Copying or exporting failed", err; name)
        return _respond(stream, 500, _truncate(sprint(showerror, err), 2000))
    end
    title = string(something(get(msg, "title", nothing), name))
    filename = export_filename(title, x)
    _start_download(stream, filename, tabular ? "text/csv; charset=utf-8" : "text/plain; charset=utf-8")
    # Stream the file in pieces, so a big table never sits in memory as one string.
    out = _ChunkedWriter(stream, body)
    try
        tabular ? write_delimited(out, x, ','; rows, cols) : write_text(out, x)
    catch err
        _log_error("Exporting failed", err; name)
        # The headers are gone already, so the error can only go into the file.
        write(out, "\n<error while exporting: ", sprint(showerror, err), ">\n")
    end
    flush(out)
    return
end

"Send all of a picture, to save it or for the clipboard."
function _serve_picture(stream, name, p::Picture, msg, mode::String)
    bytes, mime = try
        draw(p.value)
    catch err
        _log_error("Copying or exporting failed", err; name)
        return _respond(stream, 500, _truncate(sprint(showerror, err), 2000))
    end
    mode == "export" || return _respond(stream, 200, bytes; contenttype = string(mime))
    _start_download(stream, export_filename(string(something(get(msg, "title", nothing), name)), p), string(mime))
    write(stream, bytes)
    return
end

function _start_download(stream, filename, contenttype)
    HTTP.setstatus(stream, 200)
    HTTP.setheader(stream, "Content-Type" => contenttype)
    HTTP.setheader(stream, "Content-Disposition" => _content_disposition(filename))
    HTTP.setheader(stream, "Cache-Control" => "no-store")
    HTTP.setheader(stream, "X-Content-Type-Options" => "nosniff")
    HTTP.startwrite(stream)
    return
end

function _content_disposition(filename::AbstractString)
    ascii = replace(filename, r"[^A-Za-z0-9._-]" => "_")
    plain(b) = UInt8('A') <= b <= UInt8('Z') || UInt8('a') <= b <= UInt8('z') || UInt8('0') <= b <= UInt8('9') || b in codeunits("._-")
    encoded = join(plain(b) ? Char(b) : "%" * uppercase(string(b; base = 16, pad = 2)) for b in codeunits(filename))
    return "attachment; filename=\"$ascii\"; filename*=UTF-8''$encoded"
end

"Collects writes and passes them on to an HTTP stream a megabyte at a time."
struct _ChunkedWriter <: IO
    stream::Any
    buf::IOBuffer
end

function Base.unsafe_write(w::_ChunkedWriter, p::Ptr{UInt8}, n::UInt)
    r = unsafe_write(w.buf, p, n)
    w.buf.size >= 1 << 20 && flush(w)
    return r
end
Base.write(w::_ChunkedWriter, b::UInt8) = (write(w.buf, b); w.buf.size >= 1 << 20 && flush(w); 1)
Base.flush(w::_ChunkedWriter) = (w.buf.size > 0 && write(w.stream, take!(w.buf)); nothing)
