# A local HTTP and WebSocket server that the window talks to.
#
# It listens on 127.0.0.1 only, on a random port, and every request must carry a random
# token, so other web pages and other users of the machine can't read the variables.
#
# Messages from the window are JSON objects with an `id`, a `type`, a variable `name`
# and a `path` to a value inside it; each gets a reply with the same `id`. The server
# also pushes `update` messages when variables change. Replies carry the variable's
# `version` so that a later `set_cell` message can refuse to edit stale data.

const ASSETS = normpath(joinpath(@__DIR__, "..", "assets"))

const STATIC_FILES = Dict(
    "/app.js" => ("app.js", "text/javascript; charset=utf-8"),
    "/style.css" => ("style.css", "text/css; charset=utf-8"),
    "/vendor/ag-grid-community.min.js" => ("vendor/ag-grid-community.min.js", "text/javascript; charset=utf-8"),
)

mutable struct ExplorerServer
    http::Any
    port::Int
    token::String
    tracker::Tracker
    clients::Vector{HTTP.WebSockets.WebSocket}
    lock::ReentrantLock
    tablecache::Dict{String,Any}
end

const PROTOCOL_VERSION = 1

function start_server(tracker::Tracker; port::Integer = 0)
    token = Random.randstring(Random.RandomDevice(), 32)
    srv = ExplorerServer(nothing, 0, token, tracker, HTTP.WebSockets.WebSocket[], ReentrantLock(), Dict{String,Any}())
    srv.http = HTTP.listen!("127.0.0.1", port) do stream
        handle_stream(srv, stream)
    end
    srv.port = HTTP.port(srv.http)
    return srv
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
    HTTP.WebSockets.send(ws, JSON.json(msg))
end

function broadcast_message(srv::ExplorerServer, msg)
    clients = @lock srv.lock copy(srv.clients)
    isempty(clients) && return
    text = JSON.json(msg)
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
    broadcast_message(srv, Dict{String,Any}(
        "type" => "update",
        "added" => added,
        "changed" => changed,
        "removed" => removed,
        "command" => command,
    ))
    return
end

function hello_message(srv::ExplorerServer)
    return Dict{String,Any}(
        "type" => "hello",
        "protocol" => PROTOCOL_VERSION,
        "module" => string(srv.tracker.mod),
        "julia" => string(VERSION),
        "readonly" => true,
        "vars" => snapshot(srv.tracker),
    )
end

function session(srv::ExplorerServer, ws)
    @lock srv.lock push!(srv.clients, ws)
    try
        # The tracker skips work while no window is open, so catch up first.
        Base.invokelatest(scan!, srv.tracker; full = true)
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

function handle_message(srv::ExplorerServer, raw)
    msg = try
        JSON.parse(raw isa AbstractString ? raw : String(raw))
    catch
        return Dict{String,Any}("type" => "reply", "id" => nothing, "ok" => false, "error" => "invalid JSON")
    end
    id = get(msg, "id", nothing)
    try
        # A connection lives across REPL commands; only the latest world sees new globals.
        data = Base.invokelatest(dispatch, srv, string(get(msg, "type", "")), msg)
        return Dict{String,Any}("type" => "reply", "id" => id, "ok" => true, "data" => data)
    catch err
        gone = err isa VariableGone
        return Dict{String,Any}("type" => "reply", "id" => id, "ok" => false, "gone" => gone,
            "error" => _truncate(sprint(showerror, err), 2000))
    end
end

function _target(srv::ExplorerServer, msg)
    name = string(msg["name"])
    found = lookup(srv.tracker, name)
    found === nothing && throw(VariableGone(name))
    path = get(msg, "path", nothing)
    path === nothing && (path = Any[])
    return name, path, resolve_path(something(found), path)
end

function _columns(srv::ExplorerServer, name, path, x)
    key = string(name, "|", JSON.json(path), "|", objectid(x))
    cached = @lock srv.lock get(srv.tablecache, key, nothing)
    cached === nothing || return cached
    cols = Tables.columns(x)
    @lock srv.lock srv.tablecache[key] = cols
    return cols
end

function dispatch(srv::ExplorerServer, type::String, msg)
    if type == "list"
        return snapshot(srv.tracker)
    elseif type == "describe"
        name, path, x = _target(srv, msg)
        d = describe(x; tablecache = v -> _columns(srv, name, path, v))
        d["version"] = version_of(srv.tracker, name)
        return d
    elseif type == "slice"
        name, path, x = _target(srv, msg)
        r0, r1 = Int(msg["r0"]), Int(msg["r1"])
        c0, c1 = Int(msg["c0"]), Int(msg["c1"])
        kind = viewkind(x)
        rows = if kind === :grid
            grid_slice(x, r0, r1, c0, c1)
        elseif kind === :table
            table_slice(_columns(srv, name, path, x), r0, r1, c0, c1)
        else
            throw(ArgumentError("`$name` is not shown as a grid"))
        end
        return Dict{String,Any}("rows" => rows, "version" => version_of(srv.tracker, name))
    elseif type == "children"
        name, path, x = _target(srv, msg)
        return children(x)
    elseif type == "set_cell"
        # Reserved for editing: name, path, row, col, value and the version it applies to.
        throw(ArgumentError("editing is not supported yet"))
    end
    throw(ArgumentError("unknown message type `$type`"))
end
