# A local HTTP and WebSocket server that the window talks to.
#
# It listens on 127.0.0.1 only unless another `host` is chosen, on a random port unless one is chosen, and
# every request must carry a random token, so other web pages, other users of the machine and other
# devices can't read the variables.
#
# Messages from the window are JSON objects with an `id`, a `type`, a variable `name`
# and a `path` to a value inside it; each gets a reply with the same `id`. The server
# also pushes `update` messages when variables change. Replies carry the variable's
# `version`; `set_cell`, `set_cells`, `set_field`, `set_value` and `rename_column` messages, which edit a value, carry
# the version they were made against and are refused if the variable has changed since. The first three also
# carry what the window showed, which must still be there. While the REPL runs a
# command, requests that read a value are refused with `busy`; the `update` that follows
# the command tells the window to ask again. A reply says how many `seconds` it took to make, as the
# window doesn't load a slow tab again after each command. While a command waits for input, as a menu does,
# values can be read but not edited.
#
# Copying and exporting go over plain HTTP instead (`/data`), so that a big value can be
# downloaded without passing through a WebSocket message. So do saving and loading
# JLD2 files (see jld2.jl).

const ASSETS = normpath(joinpath(@__DIR__, "..", "assets"))

const STATIC_FILES = Dict(
    "/app.js" => ("app.js", "text/javascript; charset=utf-8"),
    "/pivot.js" => ("pivot.js", "text/javascript; charset=utf-8"),
    "/select.js" => ("select.js", "text/javascript; charset=utf-8"),
    "/heatmap.js" => ("heatmap.js", "text/javascript; charset=utf-8"),
    "/faces.js" => ("faces.js", "text/javascript; charset=utf-8"),
    "/theme.js" => ("theme.js", "text/javascript; charset=utf-8"),
    "/style.css" => ("style.css", "text/css; charset=utf-8"),
    "/logo.ico" => ("logo.ico", "image/x-icon"),
    "/vendor/ag-grid-community.min.js" => ("vendor/ag-grid-community.min.js", "text/javascript; charset=utf-8"),
)

"""
A loaded file, kept because JLD2 made up types for some of its variables: name => value. `saved` has the names that these have in
the file, as they may have been renamed since.
"""
struct StandIns
    file::String
    vars::Dict{Symbol,Any}
    saved::Dict{Symbol,Symbol}
end

StandIns(file, vars) = StandIns(file, vars, Dict{Symbol,Symbol}(n => n for n in keys(vars)))

"The rows read from the table `source`, or the elements of an iterator, which may not have them any more. It is in the variable `name`, whose value has the `objectid` `root`."
struct ReadRows
    name::String
    root::UInt
    source::Any
    rows::Union{ColumnTable,AbstractArray}
    note::String                 # what its tab says about them
end

"A connected window, and the messages that wait to be sent to it."
mutable struct Client
    const ws::HTTP.WebSockets.WebSocket
    const lock::ReentrantLock            # guards the fields below
    const queue::Channel{String}         # has no limit itself, so that adding to it never waits
    waiting::Int                         # messages not sent yet
    bytes::Int                           # their size
end

Client(ws) = Client(ws, ReentrantLock(), Channel{String}(Inf), 0, 0)

mutable struct ExplorerServer
    http::Any
    port::Int
    token::String
    tracker::Tracker
    clients::Vector{Client}
    lock::ReentrantLock
    tablecache::Dict{String,Any}
    readonly::Bool
    synclock::ReentrantLock      # guards the fields below
    locals::Union{Nothing,ExplorerServer}       # for the variables where a debugger has stopped
    localsversion::Int           # the next version number for those variables
    session::Any                 # the `DebugSession` whose variables this is for, or `nothing`
    saved::Union{Nothing,Tuple{String,String}}  # guarded by `lock`: id and path of a file to download
    standins::Vector{StandIns}   # guarded by `lock`
    readrows::Vector{ReadRows}   # guarded by `lock`
    host::Sockets.IPAddr         # the address it listens on
end

const LOOPBACK = Sockets.IPv4("127.0.0.1")

ExplorerServer(http, port, token, tracker, clients, lock, tablecache, readonly) =
    ExplorerServer(http, port, token, tracker, clients, lock, tablecache, readonly, ReentrantLock(), nothing, 1, nothing, nothing, StandIns[], ReadRows[], LOOPBACK)

const PROTOCOL_VERSION = 1

function start_server(tracker::Tracker; port::Integer = 0, readonly::Bool = false, host::Sockets.IPAddr = LOOPBACK)
    token = Random.randstring(Random.RandomDevice(), 32)
    srv = ExplorerServer(nothing, 0, token, tracker, Client[], ReentrantLock(), Dict{String,Any}(), readonly)
    srv.host = host
    srv.http = HTTP.listen!(string(host), port) do stream
        handle_stream(srv, stream)
    end
    srv.port = HTTP.port(srv.http)
    return srv
end

# Throw an error if the server couldn't listen on `port` of `host`.
function _check_port(port::Integer, host::Sockets.IPAddr = LOOPBACK)
    http = try
        HTTP.listen!(_ -> nothing, string(host), port)
    catch err
        host == LOOPBACK || error("VariableExplorer can't listen on $host$(port == 0 ? "" : ", port $port"). The address must be one of this computer, or 0.0.0.0 for all of them, and the port free. ($(sprint(showerror, err)))")
        error("VariableExplorer can't use port $port, maybe because another program does. Choose another one, or leave out `port` to use any free one. ($(sprint(showerror, err)))")
    end
    HTTP.forceclose(http)
    return
end

function stop_server(srv::ExplorerServer)
    clients = @lock srv.lock copy(srv.clients)
    foreach(disconnect!, clients)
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

"The IP address that `host`, a name or an address, stands for."
_hostaddress(host::Sockets.IPAddr) = host
function _hostaddress(host::AbstractString)
    host == "localhost" && return LOOPBACK      # it can also stand for ::1
    ip = _parse_ip(host)
    ip === nothing || return ip
    return try
        Sockets.getaddrinfo(String(host))
    catch
        throw(ArgumentError("`host` must be an address of this computer, such as \"127.0.0.1\", or \"0.0.0.0\" for all of them, not $(repr(host))"))
    end
end

function _parse_ip(s::AbstractString)
    return try
        parse(Sockets.IPAddr, s)
    catch
        nothing
    end
end

_isloopback(ip::Sockets.IPv4) = ip.host >> 24 == 127
_isloopback(ip::Sockets.IPv6) = ip == Sockets.IPv6(1)
"Whether `ip` stands for all addresses of this computer."
_isany(ip::Sockets.IPAddr) = iszero(ip.host)

"The address of the page on this computer."
function server_url(srv::ExplorerServer)
    ip = !_isany(srv.host) ? srv.host : srv.host isa Sockets.IPv4 ? LOOPBACK : Sockets.IPv6(1)
    return _url(srv, ip)
end

"The address of the page on other devices too, if they can reach it."
function shared_url(srv::ExplorerServer)
    _isany(srv.host) || return server_url(srv)
    ips = try
        filter(ip -> !_isloopback(ip) && !Sockets.islinklocaladdr(ip), Sockets.getipaddrs(typeof(srv.host)))
    catch
        Sockets.IPAddr[]
    end
    return isempty(ips) ? server_url(srv) : _url(srv, first(ips))
end

_url(srv::ExplorerServer, ip) = "http://$(_urlhost(ip)):$(srv.port)/?token=$(srv.token)"
_urlhost(ip::Sockets.IPv4) = string(ip)
_urlhost(ip::Sockets.IPv6) = "[$ip]"

hasclients(srv::ExplorerServer) = @lock srv.lock !isempty(srv.clients)

"""
Let go of the values cached for the open tabs, as a command is about to start. It may replace one and
collect garbage, as in `x = nothing; GC.gc()`. The cache is of no use until it ends, and is emptied then anyway.
"""
function release_cached!(srv::ExplorerServer)
    @lock srv.lock for s in (srv, srv.locals)
        s === nothing || empty!(s.tablecache)
    end
    return
end

"""
Let go of the values kept for the windows if none is open, so that the user can free their memory.
Called when a window closes, and after each request, which may have kept some after that.
"""
function release_unwatched!(srv::ExplorerServer)
    @lock srv.lock begin
        isempty(srv.clients) || return
        for s in (srv, srv.locals)
            s === nothing && continue
            empty!(s.tablecache)
            empty!(s.readrows)
        end
    end
    return
end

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

"""
Whether a request may be for `given`, its `Host`. A page that uses DNS rebinding sends the name of its own
site. So if other devices can connect, any IP address is fine, and only names of this computer are.
"""
function _host_ok(srv::ExplorerServer, given::AbstractString)
    suffix = ":$(srv.port)"
    # A browser leaves out the usual port.
    name = endswith(given, suffix) ? chopsuffix(given, suffix) : srv.port == 80 ? given : return false
    name in ("127.0.0.1", "localhost", _urlhost(srv.host)) && return true
    _isloopback(srv.host) && return false
    lowercase(name) in (lowercase(gethostname()), lowercase(gethostname()) * ".local") && return true
    return _parse_ip(startswith(name, '[') && endswith(name, ']') ? name[2:end-1] : name) !== nothing
end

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
    host = HTTP.header(req, "Host", "")
    if !_host_ok(srv, host)
        return _respond(stream, 403, "Forbidden")
    end
    uri = HTTP.URI(req.target)
    query = HTTP.queryparams(uri.query)
    path = uri.path
    if path == "/ws"
        HTTP.WebSockets.isupgrade(req) || return _respond(stream, 400, "Expected a WebSocket")
        _token_ok(srv, get(query, "token", nothing)) || return _respond(stream, 403, "Forbidden")
        HTTP.WebSockets.upgrade(stream; check_origin = (r, origin) -> origin == "http://$host") do ws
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

# A window that has more than this waiting for it has stopped reading, and is disconnected. If it
# still runs, it connects again and gets everything anew. A single message can be of any size.
const MAX_WAITING_MESSAGES = 256
const MAX_WAITING_BYTES = 100_000_000

"Queue `text` to be sent to a window. Never waits for the window."
function _send(c::Client, text::String)
    fits = @lock c.lock begin
        isopen(c.queue) || return
        ok = c.waiting == 0 || (c.waiting < MAX_WAITING_MESSAGES && c.bytes + sizeof(text) <= MAX_WAITING_BYTES)
        if ok
            c.waiting += 1
            c.bytes += sizeof(text)
            put!(c.queue, text)
        end
        ok
    end
    if !fits
        @debug "VariableExplorer: a window doesn't read its messages, so it is disconnected"
        disconnect!(c)
    end
    return
end
_send(c::Client, msg) = _send(c, _json(msg))

"Send what is queued for a window, until it is disconnected."
function _sendloop(c::Client)
    try
        for text in c.queue
            HTTP.WebSockets.send(c.ws, text)
            @lock c.lock (c.waiting -= 1; c.bytes -= sizeof(text))
        end
    catch
        # The window was closed.
    end
    disconnect!(c)
    return
end

"Close the connection to a window at once."
function disconnect!(c::Client)
    @lock c.lock close(c.queue)
    try
        # This code stands for a connection that was lost. With any other, HTTP.jl first sends a
        # goodbye, which waits for messages being sent, and then waits 5 seconds for the answer.
        close(c.ws, HTTP.WebSockets.CloseFrameBody(1006, ""))
    catch
    end
    return
end

# Strings in Julia can hold bytes that aren't valid UTF-8, and a browser closes the
# connection when it receives some.
_json(msg) = _validtext(JSON.json(msg))
_validtext(s::String) = isvalid(s) ? s : map(c -> isvalid(c) ? c : '\ufffd', s)

function broadcast_message(srv::ExplorerServer, msg)
    clients = @lock srv.lock copy(srv.clients)
    isempty(clients) && return
    text = _json(msg)
    foreach(c -> _send(c, text), clients)
    return
end

function on_tracker_change(srv::ExplorerServer, added, changed, removed, command::Bool)
    # Tables are cached per command; an in-place edit invalidates them.
    if command || !isempty(changed) || !isempty(removed)
        @lock srv.lock empty!(srv.tablecache)
    end
    (command || !isempty(changed) || !isempty(removed)) && _prune_readrows!(srv)
    broadcast_message(srv, Dict{String,Any}(
        "type" => "update",
        "added" => added,
        "changed" => changed,
        "removed" => removed,
        "command" => command,
        "refreshed" => refreshed_at(srv.tracker),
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
        "refreshed" => refreshed_at(srv.tracker),
        "standins" => standin_names(srv),
        "locals" => (child = srv.locals; child === nothing ? nothing : locals_message(child)),
    )
end

function session(srv::ExplorerServer, ws)
    client = Client(ws)
    @lock srv.lock push!(srv.clients, client)
    spawn_aside(() -> _sendloop(client))
    try
        # The tracker skips work while no window is open, so catch up first. Edits made
        # meanwhile didn't clear the cache either.
        @lock srv.lock empty!(srv.tablecache)
        if wait_idle(srv.tracker, IDLE_TIMEOUT)
            sync!(srv, :full)
            r = Base.invokelatest(scan!, srv.tracker; full = true)
            r.interrupted && request_scan(srv.tracker, :command)
        else
            request_scan(srv.tracker, :command)   # runs once the command ends
        end
        _send(client, hello_message(srv))
        for raw in ws
            msg = _parse_message(raw)
            if msg !== nothing && get(msg, "type", "") in EDITS
                _send(client, handle_message(srv, msg))       # in the order they were made
            else
                # So that a value that takes long doesn't hold up the other tabs.
                spawn_aside() do
                    _send(client, handle_message(srv, msg))
                    release_unwatched!(srv)
                end
            end
        end
    catch
        # Reading from it fails once it has been disconnected.
        isopen(client.queue) && rethrow()
    finally
        @lock srv.lock filter!(c -> c !== client, srv.clients)
        release_unwatched!(srv)
        disconnect!(client)
    end
    return
end

struct VariableGone <: Exception
    name::String
end
Base.showerror(io::IO, e::VariableGone) = print(io, "variable `", e.name, "` no longer exists")

# Most commands end within moments, so wait this long before refusing a request.
const IDLE_TIMEOUT = 0.25

# Reading or changing a value while a command uses it is unsafe.
_require_idle(srv::ExplorerServer) = wait_idle(srv.tracker, IDLE_TIMEOUT) || throw(Busy())

"How long a window waits for a reply, in seconds. The first picture can take long to compile."
const REQUEST_TIMEOUT = PICTURE_TIMEOUT

"Run `f`, which reads or changes values, on the first thread while no command is running (see mainthread.jl)."
function with_values(f, srv::ExplorerServer; timeout::Real = REQUEST_TIMEOUT)
    _on_main() && return f()
    deadline = time() + IDLE_TIMEOUT
    while true
        _require_idle(srv)
        try
            return on_main_thread(f, timeout; isidle = srv.tracker.isidle)
        catch err
            err isa Busy || rethrow()
            # No command that is known of will end, which would tell the window to ask again.
            err.blocked && _request_rescan(srv)
            # A command started just before. It may end soon too.
            (err.blocked || time() > deadline) && rethrow()
        end
    end
end

"Ask for a scan as after a command, which makes the windows load their tabs again."
_request_rescan(srv::ExplorerServer) = srv.session === nothing ? request_scan(srv.tracker, :command) : debugger_ran()

"The server for the variables that `msg` is about: those of the module, or a debugger's."
function _scoped(srv::ExplorerServer, msg)
    get(msg, "scope", "") == "locals" || return srv
    child = srv.locals
    child === nothing && throw(VariableGone(string(get(msg, "name", ""))))
    return child
end

# Rebinding a debugger's copy of a local variable wouldn't change the program's own.
# Nor can a variable be set to a new value of what is only shown in its place (see `showas`).
_editable(srv::ExplorerServer, name, path, @nospecialize(x)) = !srv.readonly && !srv.tracker.isprompt() && editable(srv.tracker.mod, name, path, x) &&
    !any(s -> haskey(s, "section") || haskey(s, "read"), path) && !_incopy(srv, name, path) && !_isheld(srv, name, path) &&
    (_viewkind(x) !== :text || (srv.session === nothing && _showsitself(srv, name)))

"""
Whether the fields of `x`, found at `path`, can be edited, apart from what `editable_field` says of each.
Not in a set, which finds its elements by a hash that may depend on the fields, nor if `x` is made anew
each time it is shown or was read from an iterator, as the edit would be lost.
"""
_editable_fields(srv::ExplorerServer, name, path, @nospecialize(x)) = !srv.readonly && !srv.tracker.isprompt() && _hasfields(x) &&
    !any(s -> haskey(s, "section") || haskey(s, "e") || haskey(s, "read"), path) && !_incopy(srv, name, path) && !_isheld(srv, name, Any[path; Dict("f" => 1)]) &&
    _resolve(srv, something(lookup(srv.tracker, name)), path) === x

"""
Whether the values of the dictionary `x`, found at `path`, can be edited, apart from what `editable_entry` says of each. Not if it is in a
set or made anew, as for a struct.
"""
_editable_entries(srv::ExplorerServer, name, path, @nospecialize(x)) = !srv.readonly && !srv.tracker.isprompt() && x isa AbstractDict &&
    _viewkind(x) === :tree && _hassetentry(x) && !any(s -> haskey(s, "section") || haskey(s, "e") || haskey(s, "read"), path) &&
    !_incopy(srv, name, path) && !_isheld(srv, name, path) && _resolve(srv, something(lookup(srv.tracker, name)), path) === x

"The field, cell or entry that `path` leads to, or `nothing` if it isn't one that can be edited."
function _edited_place(srv::ExplorerServer, name, path)
    isempty(path) && return nothing
    haskey(last(path), "f") && return _edited_field(srv, name, path)
    haskey(last(path), "k") && return _edited_entry(srv, name, path)
    return _edited_cell(srv, name, path)
end

function _edited_entry(srv::ExplorerServer, name, path)
    x = _resolve(srv, something(lookup(srv.tracker, name)), path[1:end-1])
    _editable_entries(srv, name, path[1:end-1], x) || return nothing
    key, v = _find_entry(x, last(path)["k"])
    return editable_entry(x, key, v) ? EntryPlace(x, key) : nothing
end

function _edited_field(srv::ExplorerServer, name, path)
    x = _resolve(srv, something(lookup(srv.tracker, name)), path[1:end-1])
    i = Int(last(path)["f"])::Int
    return _editable_fields(srv, name, path[1:end-1], x) && editable_field(x, i) ? FieldPlace(x, i) : nothing
end

# A cell of an array with more than two dimensions is taken as one of a slice.
function _edited_cell(srv::ExplorerServer, name, path)
    step, grid = last(path), path[1:end-1]
    at = Int.(@something(get(step, "a", nothing), get(step, "t", nothing), Int[]))
    isempty(at) && return nothing
    length(at) > 2 && (grid = Any[grid; Dict{String,Any}("s" => at, "r" => 1, "c" => 2)])
    row, col = at[1], length(at) == 1 ? 0 : at[2] - 1
    x = _resolve(srv, something(lookup(srv.tracker, name)), grid)
    _viewkind(x) in (:grid, :table) && _editable(srv, name, grid, x) || return nothing
    a, idx = _cell_location(x, row, col)
    return editable_cell(a, idx) ? CellPlace(a, idx) : nothing
end

"""
Whether the columns of the table `x`, found at `path`, can be renamed. Not if `x` is made anew each time it is shown, as the
new name would be lost.
"""
_editable_names(srv::ExplorerServer, name, path, @nospecialize(x)) = _viewkind(x) === :table && _canrename(x) && _editable(srv, name, path, x) &&
    _resolve(srv, something(lookup(srv.tracker, name)), path) === x

"Say in `d`, which has a page of the entries of `x`, which of them can be edited."
function _mark_editable!(d, srv::ExplorerServer, name, path, @nospecialize(x))
    haskey(d, "children") || return d
    if _editable_entries(srv, name, path, x)
        for (child, (k, v)) in zip(d["children"], _treepage(x, d["from"]))
            editable_entry(x, k, v) && (child["editable"] = true)
        end
    end
    _editable_fields(srv, name, path, x) || return d
    for child in d["children"]
        step = child["step"]
        step !== nothing && haskey(step, "f") && editable_field(x, step["f"]) && (child["editable"] = true)
    end
    return d
end

"Whether `path` leads through a column that its table made for us, so that an edit would be lost."
function _incopy(srv::ExplorerServer, name, path)
    return any(eachindex(path)) do k
        col = get(path[k], "col", nothing)
        col isa AbstractString || return false
        t = _resolve(srv, something(lookup(srv.tracker, name)), path[1:k-1])
        return !_columnar(t) || _column(t, col) !== _column(t, col)
    end
end

"Whether `path` leads through a field of a container such as an `Observable`, which wouldn't know of an edit."
function _isheld(srv::ExplorerServer, name, path)
    return any(eachindex(path)) do k
        haskey(path[k], "f") || return false
        t = _resolve(srv, something(lookup(srv.tracker, name)), path[1:k-1])
        return _orusual(heldvalue, Any, t) !== t
    end
end

function _showsitself(srv::ExplorerServer, name)
    found = lookup(srv.tracker, name)
    return found !== nothing && _showas(something(found)) === something(found)
end

"The types of messages that change a value."
const EDITS = ("set_cell", "set_cells", "set_field", "set_value", "rename_column", "duplicate", "extract", "delete", "rename")
"Those that read no value, so they are answered at any time."
const VALUELESS = ("list", "log", "refresh")

"The message as a dictionary, or `nothing` if it isn't one."
function _parse_message(raw)
    msg = try
        JSON.parse(raw isa AbstractString ? raw : String(raw))
    catch
        nothing
    end
    return msg isa AbstractDict ? msg : nothing
end

handle_message(srv::ExplorerServer, raw) = handle_message(srv, _parse_message(raw))
handle_message(::ExplorerServer, ::Nothing) =
    Dict{String,Any}("type" => "reply", "id" => nothing, "ok" => false, "error" => "invalid JSON")

function handle_message(srv::ExplorerServer, msg::AbstractDict)
    type = string(get(msg, "type", ""))
    return _reply(msg) do
        scoped = _scoped(srv, msg)
        # A connection lives across REPL commands; only the latest world sees new globals.
        function answer()
            timed = @timed _reply(() -> Dict{String,Any}("type" => "reply", "id" => get(msg, "id", nothing), "ok" => true,
                "data" => Base.invokelatest(dispatch, scoped, type, msg)), msg)
            # The REPL had to wait for this long, so the window doesn't repeat a slow one after each command.
            timed.value["seconds"] = max(0.0, _owntime(timed))
            return timed.value
        end
        # An error is handled where it happened, so that the log says where that was.
        type in VALUELESS ? answer() : with_values(answer, scoped)
    end
end

"The reply that `f` returns, or one that says why it failed."
function _reply(f, msg)
    id = get(msg, "id", nothing)
    try
        return f()
    catch err
        _log_error("A request failed", err; type = get(msg, "type", nothing), name = get(msg, "name", nothing), path = get(msg, "path", nothing))
        gone = err isa Union{VariableGone,EntryGone}
        reply = Dict{String,Any}("type" => "reply", "id" => id, "ok" => false, "gone" => gone, "busy" => err isa Busy,
            "error" => _truncate(sprint(showerror, err), 2000))
        err isa TookTooLong && (reply["seconds"] = err.seconds)
        return reply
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
    resolve_path(root, path; pivot = (x, step) -> _pivot(srv, x, step), section = (x, name) -> _section(srv, x, name), block = (x, step) -> _block(srv, x, step),
        rows = x -> (r = _readrows(srv, x); r === nothing ? _notread(x) : r))

"The rows that were read from the table or iterator `x`, or `nothing`."
function _readrows(srv::ExplorerServer, @nospecialize(x))
    return @lock srv.lock begin
        i = findfirst(r -> r.source === x, srv.readrows)
        i === nothing ? nothing : srv.readrows[i].rows
    end
end

"What to say about `x` if it is what was read from a table or iterator."
function _readnote(srv::ExplorerServer, @nospecialize(x))
    return @lock srv.lock begin
        i = findfirst(r -> r.rows === x, srv.readrows)
        i === nothing ? "" : srv.readrows[i].note
    end
end

"""
Read the rows of the table `x`, or the elements of an iterator, which may use them up, and keep them until the
variable `name` has another value or the last window closes. Only when the user asks for it. Rows of a table
that were read before are not read again, as there may be none left. An iterator is, as what it goes through may
have changed, but if it has nothing left, what was read before stays.
"""
function read_rows!(srv::ExplorerServer, name, @nospecialize(x))
    _check_channels(x)
    before = _readrows(srv, x)
    root = objectid(something(lookup(srv.tracker, name)))
    if _isiterator(x)
        elements, note = read_elements(x)
        if isempty(elements) && before !== nothing && !isempty(before)
            elements, note = before, "read before, as nothing is left now"
        end
        @lock srv.lock begin
            filter!(r -> r.source !== x, srv.readrows)
            push!(srv.readrows, ReadRows(name, root, x, elements, note))
            empty!(srv.tablecache)
        end
        # Tabs of the elements read before show the new ones, and those of the iterator what is left of it.
        broadcast_message(srv, Dict{String,Any}("type" => "edited", "from" => nothing))
        return
    end
    _readsonce(x) || throw(ArgumentError("this value doesn't have to be read first"))
    before === nothing || return
    cols = _readcolumns(x)
    names = collect(Symbol, Tables.columnnames(cols))
    rows = ColumnTable(names, AbstractVector[Tables.getcolumn(cols, n) for n in names])
    @lock srv.lock push!(srv.readrows, ReadRows(name, root, x, rows, ""))
    return
end

function _prune_readrows!(srv::ExplorerServer)
    @lock srv.lock filter!(srv.readrows) do r
        now = lookup(srv.tracker, r.name)
        now !== nothing && objectid(something(now)) == r.root
    end
    return
end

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
    return _cached(() -> tablecolumns(x), srv, string(name, "|", JSON.json(path), "|", objectid(x)), x)
end

# The rows of a table after sorting and filtering, cached until the next command so that
# scrolling doesn't sort again. As in `_cached`, `x` is kept with them.
function _view_rows(srv::ExplorerServer, name, path, x, cols, msg)
    sortspec = something(get(msg, "sort", nothing), Any[])
    filterspec = something(get(msg, "filter", nothing), Any[])
    isempty(sortspec) && isempty(filterspec) && return nothing
    key = string("view|", name, "|", JSON.json(path), "|", objectid(x))
    spec = JSON.json((sortspec, filterspec))
    cached = @lock srv.lock get(srv.tablecache, key, nothing)
    cached !== nothing && cached[2] == spec && return cached[3]
    rows = table_rows(cols, sortspec, filterspec)
    @lock srv.lock srv.tablecache[key] = (x, spec, rows)
    return rows
end

"Called right before a value is changed, as a command may have started since the request did."
function _check_idle(srv::ExplorerServer)
    srv.tracker.isidle() || throw(Busy())
    _check_prompt(srv)
    return
end

"A program that waits for input is halfway, and may rely on its variables staying as they are."
_check_prompt(srv::ExplorerServer) =
    srv.tracker.isprompt() && throw(EditError("a program is waiting for input in the REPL. Variables are read-only until it ends."))

function _check_writable(srv::ExplorerServer)
    srv.readonly && throw(EditError("the explorer is read-only"))
    _check_prompt(srv)
    return
end

"The changes of the styling of a text that an edit comes with."
_steps(msg) = something(get(msg, "styling", nothing), Any[])

function _check_edit(srv::ExplorerServer, name, msg)
    _check_writable(srv)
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
    r = Base.invokelatest(scan!, srv.tracker; full = true)
    r.interrupted && _request_rescan(srv)
    # A local variable and one of the module can be the same array.
    (srv.session === nothing && srv.locals === nothing) || debugger_ran()
    return
end

# ---------------------------------------------------------------------------
# Requests of the window, a function for each type of message
#
# Each gets the message, and returns the data of the reply.

"All variables, for the list."
on_list(srv::ExplorerServer, msg) = snapshot(srv.tracker)

"Log an error in the page, or one that it showed."
function on_log(::ExplorerServer, msg)
    @debug "In the window" exception = _truncate(string(get(msg, "text", "")), 5000)
    return nothing
end

"Tell the windows that the next `update` is for a refresh, after which tabs that are slow to load do so too."
_announce_refresh(srv::ExplorerServer) = broadcast_message(srv, Dict{String,Any}("type" => "refresh"))

"Read all values again. The `update` that follows says when it is done."
function on_refresh(srv::ExplorerServer, msg)
    busy = !srv.tracker.isidle()
    _announce_refresh(srv)
    _request_rescan(srv)
    return Dict{String,Any}("busy" => busy)
end

"What a tab needs to start showing a value."
function on_describe(srv::ExplorerServer, msg)
    ((name, path, x), d), failures = _with_failures() do
        local name, path, x      # not those outside, which are set from what this returns
        target = name, path, x = _target(srv, msg)
        described = describe(x; tablecache = v -> _columns(srv, name, path, v), from = Int(get(msg, "from", 0)))
        # To say so if it fails, which the list doesn't.
        max(slowlevel(x), slowlevel(something(lookup(srv.tracker, name), x))) == 0 && _attempt(_preview, x, "")
        target, described
    end
    _note_failures!(d, failures, x)
    _add_sections!(d, srv, name, path, x)
    # Those show what is in it already, but not its properties.
    haskey(d, "sections") && d["sections"] != ["Properties"] && delete!(d, "iterator")
    note = isempty(path) || !haskey(last(path), "read") ? "" : _readnote(srv, x)
    isempty(note) || _add_note!(d, note)
    d["version"] = version_of(srv.tracker, name)
    d["declared"] = isempty(path) ? declaration(srv.tracker.mod, Symbol(name)) : ""
    # Not if it is shown in another way than it should be.
    place = _edited_place(srv, name, path)
    d["editable"] = d["kind"] == string(_viewkind(x)) && (_editable(srv, name, path, x) || place !== nothing)
    d["kind"] == "table" && (d["canrename"] = _editable_names(srv, name, path, x))
    _mark_editable!(d, srv, name, path, x)
    if d["editable"] && d["kind"] == "text"
        d["edittext"] = edit_text(x)
        d["example"] = x isa SCALAR_TYPES ? "Type a value, such as 2.5, :name or missing." : "Type a value, such as $(edit_text(x))."
        d["editkind"] = x isa AbstractString ? "string" : "line"
        x isa StyledText && (d["facenames"] = _facenames())
        texts = place === nothing ? _valuechoices(declaredtype(srv.tracker.mod, Symbol(name)), x) : place_choices(place, x)
        texts === nothing || (d["choices"] = texts)
    end
    return d
end

"""
Add the heatmap of the rows in `reply` to it, if the window asks for one in `heat` (see heatmap.jl). `slice` makes it from the
limits, which `limits` finds. If that fails, the rows are still shown.
"""
function _add_heat!(limits, slice, reply, srv::ExplorerServer, name, path, msg)
    by = get(msg, "heat", nothing)
    by === nothing && return
    try
        by in ("all", "row", "col", "array") || throw(ArgumentError("unknown heatmap `$by`"))
        # All slices of an array share its limits. The value at a path is made anew for each request, so this goes by the variable.
        by == "array" && (path = path[1:end-1])
        root = something(lookup(srv.tracker, name))
        key = string("heat|", name, "|", JSON.json((path, by, get(msg, "sort", nothing), get(msg, "filter", nothing))), "|", objectid(root))
        reply["heat"] = slice(_cached(() -> limits(by == "array" ? :all : Symbol(by)), srv, key, root))
    catch err
        err isa Union{Busy,InterruptException} && rethrow()
        _log_error("The heatmap failed", err; name)
        reply["heaterror"] = _errortext(err)
    end
    return
end

"The rows from `r0` up to `r1` and columns from `c0` up to `c1` of a grid or table, sorted and filtered."
function on_slice(srv::ExplorerServer, msg)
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
        _add_heat!(h -> heat_slice(x, h, r0, r1, c0, c1), reply, srv, name, path, msg) do by
            heat_limits(get(msg, "heat", nothing) == "array" ? _resolve(srv, something(lookup(srv.tracker, name)), path[1:end-1]) : x, by)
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
        _add_heat!(h -> heat_slice(cols, h, r0, r1, c0, c1; rows), reply, srv, name, path, msg) do by
            heat_limits(cols, rows, by)
        end
        x isa PivotTable && (reply["ids"] = pivot_row_ids(x, r0, r1; rows))
    else
        throw(ArgumentError("`$name` is not shown as a grid"))
    end
    return reply
end

"""
Where the row and column that the user typed are in a grid or table, as it is sorted and filtered, both counted from 0.
Each can be left out, which gives `nothing`.
"""
function on_find_cell(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    row, col = (strip(string(something(get(msg, k, nothing), ""))) for k in ("row", "col"))
    kind = _viewkind(x)
    if kind === :table
        cols = _columns(srv, name, path, x)
        names = collect(Symbol, Tables.columnnames(cols))
        j = isempty(col) ? nothing : find_line("column", col, String.(names), 1, length(names))
        isempty(row) && return Dict{String,Any}("row" => nothing, "col" => j)
        nr = isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
        i = _shownplace(_view_rows(srv, name, path, x, cols, msg), find_line("row", row, nothing, 1, nr))
        i === nothing && throw(EditError("row $row is hidden by the filters"))
        return Dict{String,Any}("row" => i, "col" => j)
    elseif kind === :grid && ndims(x) <= 2
        l = _axislabels(x)
        place(d, what, text) = isempty(text) ? nothing :
            find_line(what, text, l === nothing || d > ndims(x) ? nothing : l.keys[d], isempty(axes(x, d)) ? 1 : first(axes(x, d)), size(x, d))
        return Dict{String,Any}("row" => place(1, "row", row), "col" => place(2, "column", col))
    end
    throw(ArgumentError("`$name` is not shown as a grid"))
end

"Statistics and plots of column `col` (from 0), of the rows that pass the filters."
function on_summary(srv::ExplorerServer, msg)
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
end

"The items of a `field` of a table, whose text contains `search`, to filter a pivot by."
function on_pivot_items(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    _viewkind(x) === :table || throw(ArgumentError("`$name` is not shown as a table"))
    return pivot_items(_columns(srv, name, path, x), msg["field"], string(get(msg, "search", "")))
end

"The file name to suggest for an export, and the folder."
function on_export_info(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    title = string(something(get(msg, "title", nothing), name))
    return Dict{String,Any}("filename" => export_filename(title, x), "dir" => pwd())
end

"The page of entries of a tree that holds entry `from`."
function on_children(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    return _mark_editable!(children(x, Int(get(msg, "from", 0))), srv, name, path, x)
end

"The docstrings of a variable and its type."
function on_docs(srv::ExplorerServer, msg)
    name, path, _ = _target(srv, msg)
    return documentation(srv, name, path)
end

"Read the rows of a table or the elements of an iterator, which may use them up (see `read_rows!`)."
function on_read_rows(srv::ExplorerServer, msg)
    # It may use up the rows or elements, which the program may still need.
    _check_prompt(srv)
    name, path, x = _target(srv, msg)
    read_rows!(srv, name, x)
    return nothing
end

"""
Change a cell. `msg` has the name, path, row (counted from 1 in the original order), col (from 0), the typed value, the
version and cell value (`old`) that the window saw.
"""
function on_set_cell(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    _check_edit(srv, name, msg)
    _editable(srv, name, path, x) || throw(EditError("`$name` can't be edited here"))
    row, col = Int(msg["row"]), Int(msg["col"])
    check_shown(x, row, col, get(msg, "old", nothing))
    _check_idle(srv)
    v = set_cell!(x, row, col, string(msg["value"]))
    return _after_edit(srv, name, shownvalue(first(_cell_location(x, row, col)), v), get(msg, "from", nothing))
end

"""
Change a block of cells. `msg` has the name, path and version, and `sort` and `filter` as in a `slice` message. `range` is as
for a copy (see `write_range`): the rows `r0:r1-1`, counted from 0 as they are shown, and the columns `cols`, by default all.
They are all set to the text `value`, or each to its own of `values`, a list of rows. `null` clears a cell.

`old` has what the window saw of them, which may not be all: the columns `cols`, and `rows`, a list of `[k, row, values]` with
the position in the range from 0, the number of the row in the original order from 1, and a value for each of these columns.
"""
function on_set_cells(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    _check_edit(srv, name, msg)
    _editable(srv, name, path, x) && _viewkind(x) in (:grid, :table) || throw(EditError("`$name` can't be edited here"))
    rows, cols, text = _edited_cells(msg, _shown_rows(srv, name, path, x, msg), _viewkind(x) === :grid ? size(x, 2) : length(Tables.columnnames(_columns(srv, name, path, x))))
    set_cells!(x, rows, cols, text; check = _shown_check(get(msg, "old", nothing), rows, cols), ready = () -> _check_idle(srv))
    return _after_edit(srv, name, nothing, get(msg, "from", nothing))
end

"The numbers of the rows of the grid or table `x` in the original order, as they are shown."
function _shown_rows(srv::ExplorerServer, name, path, @nospecialize(x), msg)
    _viewkind(x) === :grid && return 1:size(x, 1)
    cols = _columns(srv, name, path, x)
    names = Tables.columnnames(cols)
    return @something(_view_rows(srv, name, path, x, cols, msg), 1:(isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))))
end

"The rows and columns that a `set_cells` message is about, and the function that gives the text of each cell, for `set_cells!`."
function _edited_cells(msg, shown, ncols)
    r0, r1 = Int(msg["range"]["r0"]), Int(msg["range"]["r1"])
    picked = get(msg["range"], "cols", nothing)
    cols = picked === nothing ? collect(0:ncols-1) : Int[j for j in picked]
    values = get(msg, "values", nothing)
    if values !== nothing
        width = length(first(values))
        all(row -> length(row) == width, values) && length(values) == r1 - r0 || throw(ArgumentError("the rows don't have the same number of cells"))
        (r1 > length(shown) || width > length(cols)) && throw(EditError(
            "the copied block of $(length(values))×$width cells goes past the edge: from here on there is only room for $(max(0, length(shown) - r0))×$(length(cols)). No cell was changed."))
        cols = cols[1:width]
    end
    0 <= r0 < r1 <= length(shown) && allunique(cols) && all(in(0:ncols-1), cols) || throw(EditError("some of these cells no longer exist"))
    values === nothing || return shown[r0+1:r1], cols, (k, m) -> _celltyped(values[k][m])
    value = _celltyped(msg["value"])
    return shown[r0+1:r1], cols, Returns(value)
end

_celltyped(text) = text === nothing ? nothing : String(text)

"The `check` of `set_cells!` that the cells still hold what the window saw, and that the same rows are in their places."
function _shown_check(old, rows, cols)
    old === nothing && return Returns(nothing)
    places = Dict(Int(j) => p for (p, j) in enumerate(old["cols"]))
    seen = Dict(Int(k) + 1 => (Int(row), values) for (k, row, values) in old["rows"])
    changed() = throw(EditError("some of these cells changed since this tab loaded them. The tab now shows their new values. No cell was changed."))
    return function (k, m, a, cell)
        haskey(seen, k) || return
        row, values = seen[k]
        row == rows[k] || changed()
        p = get(places, cols[m], nothing)
        p === nothing && return
        return _holds(a, cell, values[p]) ? nothing : changed()
    end
end

"""
Change a field of a mutable struct, a value of a dictionary, or a cell that is open in its own tab. `msg` has the name,
its path, the typed value, the version and the text (`old`) that the editor started with, and the changes of a text's
styling (see faces.jl).
"""
function on_set_field(srv::ExplorerServer, msg)
    name, path, _ = _target(srv, msg)
    _check_edit(srv, name, msg)
    place = @something(_edited_place(srv, name, path), throw(EditError("this part of `$name` can't be edited")))
    old = place_value(place)
    edit_text(old) == get(msg, "old", nothing) ||
        throw(EditError("this $(placename(place)) changed since this tab loaded it. The tab now shows its new value."))
    _check_idle(srv)
    v = set_place!(place, string(msg["value"]), restyle(old, _steps(msg)))
    return _after_edit(srv, name, cellvalue(v), get(msg, "from", nothing))
end

"""
What a text would look like with the typed value and the changes of its styling so far, without changing it, and the
face of the part from `from` up to `to`.
"""
function on_restyle(srv::ExplorerServer, msg)
    name, _, x = _target(srv, msg)
    _check_edit(srv, name, msg)
    s = _liketext(restyle(x, _steps(msg)), string(msg["value"]))
    s isa StyledText || throw(EditError("`$name` isn't a styled string"))
    reply = style_info(s)
    reply["face"] = face_info(s, Int(msg["from"]), Int(msg["to"]))
    return reply
end

"""
Rebind a top-level scalar variable. `msg` has the name, the typed value, the version, and the changes of a text's
styling.
"""
function on_set_value(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    _check_edit(srv, name, msg)
    _editable(srv, name, path, x) && isempty(path) && _viewkind(x) === :text ||
        throw(EditError("`$name` can't be edited here"))
    _check_idle(srv)
    v = set_variable!(srv.tracker.mod, name, restyle(x, _steps(msg)), string(msg["value"]))
    return _after_edit(srv, name, cellvalue(v), get(msg, "from", nothing))
end

"""
Rename a column of a table. `msg` has the name, path and version, the column's name (`old`) and the typed one (`value`).
"""
function on_rename_column(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    _check_edit(srv, name, msg)
    _editable_names(srv, name, path, x) || throw(EditError("the columns of `$name` can't be renamed here"))
    old = String(msg["old"])
    new = rename_column!(x, old, string(msg["value"]); ready = () -> _check_idle(srv))
    # Before the tabs load the table again, so that they know the column by its new name then.
    new == old || broadcast_message(srv, Dict{String,Any}("type" => "renamed", "name" => name, "scope" => get(msg, "scope", ""),
        "path" => path, "old" => old, "new" => new))
    return _after_edit(srv, name, new, nothing)
end

"How a variable can be duplicated (see `duplicate_kinds`)."
on_duplicate_kinds(srv::ExplorerServer, msg) = duplicate_kinds(last(_target(srv, msg)))

"""
Duplicate a variable. `msg` has its name, the typed name of the new one (`value`), and how to (`kind`, see `duplicate_kinds`).
"""
function on_duplicate(srv::ExplorerServer, msg)
    name = string(msg["name"])
    _check_writable(srv)
    srv.session === nothing || throw(EditError("a variable of a stopped program can't be duplicated"))
    found = lookup(srv.tracker, name)
    found === nothing && throw(VariableGone(name))
    new = duplicate_variable!(srv.tracker.mod, name, something(found), string(msg["value"]), string(msg["kind"]); ready = () -> _check_idle(srv))
    _rescan(srv)
    return new
end

"Rename the variable `name` to the typed name `value`. Returns the new name."
function on_rename(srv::ExplorerServer, msg)
    name = string(msg["name"])
    _check_writable(srv)
    srv.session === nothing || throw(EditError("a variable of a stopped program can't be renamed"))
    found = lookup(srv.tracker, name)
    found === nothing && throw(VariableGone(name))
    _check_idle(srv)
    try
        new = rename_variable!(srv.tracker.mod, name, something(found), string(msg["value"]); moved = new -> _move_kept!(srv, name, new))
        # Before the scan tells them that the old one is gone, so that their tabs follow it.
        broadcast_message(srv, Dict{String,Any}("type" => "renamed_variable", "old" => name, "new" => new))
        return new
    finally
        _rescan(srv)
    end
end

"Keep what is known about the variable `old` under the name `new`, while both have the same value: the rows read from it, and the file it is from."
function _move_kept!(srv::ExplorerServer, old, new)
    moved = @lock srv.lock begin
        map!(r -> r.name == old ? ReadRows(new, r.root, r.source, r.rows, r.note) : r, srv.readrows, srv.readrows)
        kept = filter(s -> haskey(s.vars, Symbol(old)), srv.standins)
        for s in kept
            s.vars[Symbol(new)] = pop!(s.vars, Symbol(old))
            s.saved[Symbol(new)] = pop!(s.saved, Symbol(old))
        end
        !isempty(kept)
    end
    moved && broadcast_message(srv, standins_message(srv))
    return
end

"Delete the variables `names`. Returns the names of those that were deleted, which leaves out any that are already gone."
function on_delete(srv::ExplorerServer, msg)
    _check_writable(srv)
    srv.session === nothing || throw(EditError("the variables of a stopped program can't be deleted"))
    # Only what the list shows, and not, say, a function or a name of a package.
    names = String[]
    for n in msg["names"]
        name = string(n)
        name in names || lookup(srv.tracker, name) === nothing || push!(names, name)
    end
    _check_idle(srv)
    try
        foreach(name -> delete_variable!(srv.tracker.mod, name), names)
    finally
        _rescan(srv)     # if one fails, those before it are gone
    end
    return names
end

"""
What a new variable from a part of a tab can be (see `extract_choices`). `msg` has the name, path and version, and `part`:
- `"cell"`, the one that the path leads to,
- `"cells"`, those of `range`, which with `sort` and `filter` is as in a `set_cells` message, but may go past the last row
  and have names of columns,
- or `"mask"`, whether each row matches `filter`.
"""
function on_extract_info(srv::ExplorerServer, msg)
    _check_extract(srv, msg)
    msg["part"] == "mask" && return [Dict{String,Any}("shape" => nothing, "kind" => "copy", "type" => typestring(falses(0)))]
    if msg["part"] == "cell"
        v = _extracted_cell(srv, msg)
        return [Dict{String,Any}("shape" => nothing, "kind" => kind, "type" => _attempt(typestring, v, "?")) for kind in duplicate_kinds(v)]
    end
    return extract_choices(_extracted_cells(srv, msg)...)
end

"Set a new variable, with the typed name `value`, to a part of a tab. `msg` is as for `on_extract_info`, with one of its choices."
function on_extract(srv::ExplorerServer, msg)
    _check_extract(srv, msg)
    mod, name, part = srv.tracker.mod, string(msg["name"]), msg["part"]
    sym = _newname(mod, string(msg["value"]))
    kind = string(msg["kind"])
    if part == "mask"
        _, x, cols = _extracted_table(srv, msg)
        v = row_mask(_shown_rows(srv, name, msg["path"], x, msg), _rowcount(cols))
    elseif part == "cell"
        v = _extracted_cell(srv, msg)
        kind in duplicate_kinds(v) || throw(EditError("this cell can't be used as `$kind`"))
        kind == "alias" || (v = _duplicate(name, v, kind == "copy" ? copy : deepcopy))
    else
        cells = _extracted_cells(srv, msg)
        kind in ("alias", "view", "copy", "deepcopy") || throw(ArgumentError("unknown kind `$kind`"))
        share = kind in ("alias", "view")
        v = _duplicate(name, nothing, _ -> extract_cells(cells...; share, matrix = get(msg, "shape", nothing) == "matrix"))
        v === nothing && throw(EditError("these cells can't share memory with `$name`"))
        kind == "deepcopy" && (v = _duplicate(name, v, deepcopy))
    end
    _check_idle(srv)
    new = _new_variable!(mod, sym, v)
    _rescan(srv)
    return new
end

function _check_extract(srv::ExplorerServer, msg)
    srv.session === nothing || throw(EditError("the variables of a stopped program can't be added to"))
    return _check_edit(srv, string(msg["name"]), msg)
end

"What a cell holds itself, not what it is shown as."
function _extracted_cell(srv::ExplorerServer, msg)
    path = msg["path"]
    _, _, x = _target(srv, merge(msg, Dict{String,Any}("path" => path[1:end-1])))
    return cell_step(x, last(path))
end

function _extracted_table(srv::ExplorerServer, msg)
    name, path, x = _target(srv, msg)
    kind = _viewkind(x)
    kind in (:grid, :table) || throw(EditError("`$name` is not shown as a grid"))
    return name, x, kind === :table ? _columns(srv, name, path, x) : nothing
end

"The first arguments of `extract_cells` for a message."
function _extracted_cells(srv::ExplorerServer, msg)
    name, x, cols = _extracted_table(srv, msg)
    shown = _shown_rows(srv, name, msg["path"], x, msg)
    ncols = cols === nothing ? size(x, 2) : length(Tables.columnnames(cols))
    range = msg["range"]
    picked = get(range, "cols", nothing)
    # A tab of a column knows it by name.
    place(j) = j isa AbstractString ? something(cols === nothing ? nothing : findfirst(==(Symbol(j)), collect(Symbol, Tables.columnnames(cols))), 0) - 1 : Int(j)
    js = picked === nothing ? collect(0:ncols-1) : Int[place(j) for j in picked]
    r0, r1 = Int(range["r0"]), min(Int(range["r1"]), length(shown))
    0 <= r0 <= r1 && !isempty(js) && allunique(js) && all(in(0:ncols-1), js) || throw(EditError("some of these cells no longer exist"))
    return x, cols, shown[r0+1:r1], js
end

"The function that answers each type of message."
const HANDLERS = Dict{String,Function}(
    "list" => on_list,
    "log" => on_log,
    "refresh" => on_refresh,
    "describe" => on_describe,
    "slice" => on_slice,
    "find_cell" => on_find_cell,
    "summary" => on_summary,
    "pivot_items" => on_pivot_items,
    "export_info" => on_export_info,
    "children" => on_children,
    "docs" => on_docs,
    "read_rows" => on_read_rows,
    "set_cell" => on_set_cell,
    "set_cells" => on_set_cells,
    "set_field" => on_set_field,
    "restyle" => on_restyle,
    "set_value" => on_set_value,
    "rename_column" => on_rename_column,
    "duplicate_kinds" => on_duplicate_kinds,
    "duplicate" => on_duplicate,
    "delete" => on_delete,
    "rename" => on_rename,
    "extract_info" => on_extract_info,
    "extract" => on_extract,
)

"The data to reply to a message of this `type`."
function dispatch(srv::ExplorerServer, type::String, msg)
    handler = get(HANDLERS, type, nothing)
    handler === nothing && throw(ArgumentError("unknown message type `$type`"))
    return type in VALUELESS ? handler(srv, msg) : with_values(() -> handler(srv, msg), srv)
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
    main = srv
    mode = get(query, "mode", "copy")
    mode in ("copy", "julia", "export") || return _respond(stream, 400, "unknown mode `$mode`")
    reply = try
        msg = Dict{String,Any}("name" => query["name"])
        for k in ("path", "sort", "filter", "range")
            haskey(query, k) && (msg[k] = JSON.parse(query[k]))
        end
        haskey(query, "title") && (msg["title"] = query["title"])
        srv = _scoped(srv, Dict("name" => query["name"], "scope" => get(query, "scope", "")))
        # The value is only read here, and sent afterwards, so that a command doesn't have to wait
        # for the window, nor change the value halfway.
        with_values(srv; timeout = Inf) do
            name, path, x = _target(srv, msg)
            _data_reply(srv, name, path, x, msg, mode)
        end
    catch err
        _log_error("Copying or exporting failed", err; name = get(query, "name", nothing))
        status = err isa Union{VariableGone,EntryGone} ? 404 : err isa Busy ? 503 : 400
        DataReply(status, _truncate(sprint(showerror, err), 2000))
    end
    release_unwatched!(main)
    return _send_data(stream, reply)
end

"What to answer a request for data: `body`, or the file at the path `file`, as a download if it has a `filename`."
Base.@kwdef struct DataReply
    status::Int = 200
    body::Union{String,Vector{UInt8}} = ""
    contenttype::String = "text/plain; charset=utf-8"
    filename::Union{Nothing,String} = nothing
    file::Union{Nothing,String} = nothing
end
DataReply(status::Integer, body) = DataReply(; status, body)

function _send_data(stream, r::DataReply)
    r.filename === nothing && return _respond(stream, r.status, r.body; contenttype = r.contenttype)
    try
        _start_download(stream, r.filename, r.contenttype)
        r.file === nothing ? write(stream, r.body) : open(io -> _copy(io, stream), r.file)
    finally
        r.file === nothing || _discard(r.file)
    end
    return
end

function _data_reply(srv::ExplorerServer, name, path, x, msg, mode::String)
    if x isa Picture
        mode == "julia" || return _picture_reply(name, x, msg, mode)
        x = x.value
    end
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
            mode == "copy" && tabular || return DataReply(400, "only cells can be copied as a range")
            ncells = range_cells(x, range; rows, cols)
            ncells > MAX_COPY_CELLS && return DataReply(413, "The selection is too big to copy ($ncells cells).")
            write_range(body, x, range; rows, cols)
            body.size > MAX_COPY_BYTES && return DataReply(413, "The selection is too big to copy ($(Base.format_bytes(body.size))).")
            return DataReply(200, take!(body))
        end
        if mode != "export"
            # The clipboard holds the whole copy in memory, as does the page on its way.
            if tabular && copy_cells(x, cols, rows) > MAX_COPY_CELLS
                return DataReply(413, "`$name` is too big to copy ($(copy_cells(x, cols, rows)) cells). Export it to a file instead.")
            end
            if mode == "julia"
                write_julia(body, x; rows, cols)
            else
                tabular ? write_delimited(body, x, '\t'; rows, cols) : write_text(body, x)
            end
            if body.size > MAX_COPY_BYTES
                return DataReply(413, "`$name` is too big to copy ($(Base.format_bytes(body.size))). Export it to a file instead.")
            end
            code = take!(body)
            if mode == "julia" && !parses_as_julia(String(copy(code)))
                return DataReply(422, "`$name` doesn't print as Julia code, so it can't be copied as code. Copy it as text instead.")
            end
            return DataReply(200, code)
        end
    catch err
        _log_error("Copying or exporting failed", err; name)
        return DataReply(500, _truncate(sprint(showerror, err), 2000))
    end
    # A file, so that a big table never sits in memory as one string.
    file = joinpath(mktempdir(; prefix = "VariableExplorer_"), "export")
    try
        open(file, "w") do io
            out = _ChunkedWriter(io, body)
            try
                tabular ? write_delimited(out, x, ','; rows, cols) : write_text(out, x)
            catch err
                _log_error("Exporting failed", err; name)
                # Keep what there is, and say in the file why there isn't more.
                write(out, "\n<error while exporting: ", sprint(showerror, err), ">\n")
            end
            flush(out)
        end
    catch
        _discard(file)
        rethrow()
    end
    return DataReply(; filename = _export_filename(name, x, msg), file, contenttype = tabular ? "text/csv; charset=utf-8" : "text/plain; charset=utf-8")
end

_export_filename(name, @nospecialize(x), msg) = export_filename(string(something(get(msg, "title", nothing), name)), x)

"All of a picture, to save it or for the clipboard."
function _picture_reply(name, p::Picture, msg, mode::String)
    bytes, mime = try
        draw(p.value)
    catch err
        _log_error("Copying or exporting failed", err; name)
        return DataReply(500, _truncate(sprint(showerror, err), 2000))
    end
    return DataReply(; body = bytes, contenttype = string(mime), filename = mode == "export" ? _export_filename(name, p, msg) : nothing)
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

"Collects writes and passes them on to a file a megabyte at a time."
struct _ChunkedWriter <: IO
    io::IO
    buf::IOBuffer
end

function Base.unsafe_write(w::_ChunkedWriter, p::Ptr{UInt8}, n::UInt)
    r = unsafe_write(w.buf, p, n)
    w.buf.size >= 1 << 20 && flush(w)
    return r
end
Base.write(w::_ChunkedWriter, b::UInt8) = (write(w.buf, b); w.buf.size >= 1 << 20 && flush(w); 1)
Base.flush(w::_ChunkedWriter) = (w.buf.size > 0 && write(w.io, take!(w.buf)); nothing)
