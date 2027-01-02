"""
    VariableExplorer

A variable explorer for the Julia REPL, in the style of Matlab and Spyder. Run `variable_explorer()` to open
a window that lists the variables in `Main` and updates as you work. Double-click a
variable to see all of it in a tab.
"""
module VariableExplorer

import Electron
import HTTP
import JLD2
import JSON
import Random
import REPL
import Sockets
import Tables
import Dates
using Dates: Date, DateTime, Time
using LinearAlgebra: AbstractQ, Adjoint, BunchKaufman, Cholesky, CholeskyPivoted, Eigen, GeneralizedEigen, GeneralizedSchur, GeneralizedSVD,
    Hessenberg, LDLt, LQ, LU, QR, QRCompactWY, QRPivoted, SVD, Schur, SymTridiagonal, Transpose, issuccess
using Statistics: mean, median!, quantile, std
using JuliaSyntaxHighlighting: JuliaSyntaxHighlighting
using StyledStrings: StyledStrings

export variable_explorer, close_variable_explorer, refresh_explorer

# What other packages can add methods to, to say how their types are shown.
public viewkind, preview, sizestring, showvariable, showcode, showas, sections, showproperties
public plainvalue, choices, columnunit, axislabels, storedentries
public isremote, isondisk, hostread, canstore, remotestore!
public canrename, renamecolumn!

include("mainthread.jl")
include("indices.jl")
include("remote.jl")
include("viewers.jl")
include("functions.jl")
include("fallback.jl")
include("slow.jl")
include("elements.jl")
include("tableview.jl")
include("summary.jl")
include("pivot.jl")
include("labels.jl")
include("pictures.jl")
include("plots.jl")
include("stored.jl")
include("sections.jl")
include("blocks.jl")
include("heatmap.jl")
include("factorizations.jl")
include("channels.jl")
include("iterators.jl")
include("export.jl")
include("log.jl")
include("edit.jl")
include("goto.jl")
include("extract.jl")
include("strings.jl")
include("styles.jl")
include("faces.jl")
include("tracker.jl")
include("pluto.jl")
include("server.jl")
include("docs.jl")
include("jld2.jl")
include("debug.jl")
include("vscode.jl")

mutable struct Explorer
    mod::Module
    tracker::Tracker
    server::ExplorerServer
    app::Union{Nothing,Electron.Application}
    window::Union{Nothing,Electron.Window}
    log::Union{Nothing,LogFile}
end

const EXPLORER = Ref{Union{Nothing,Explorer}}(nothing)
const EXPLORER_LOCK = ReentrantLock()
const THREAD_HINT_SHOWN = Ref(false)

"""
    variable_explorer([mod::Module]; browser = false, host = "127.0.0.1", port = 0, readonly = false, poll_interval = 0.5, debug = false)

Open the variable explorer window for the variables in `mod`, which is `Main` unless given.

The window lists each variable's name, type, size and a preview, and updates after
every REPL command. Double-click a variable to open a tab with all of it: text for
strings, a grid for vectors and matrices, a table for DataFrames and other tables,
and a tree of fields for structs and dictionaries.

While a program is stopped at an `@infiltrate` of Infiltrator.jl, the window also lists the
local variables there. So it does while VS Code's Julia debugger has paused the program, if this
is called from the debug console.

In a Pluto notebook, the window lists the notebook's variables and updates when cells have run.
They can't be edited, as Pluto wouldn't run the cells that depend on them.
`variable_explorer(Main)` lists those in `Main` of the notebook's process instead.

Cells of arrays and tables can be edited in place, and variables that hold a number,
string, symbol, character, date or other value that can be read from text changed. With `readonly = true` nothing can be edited.

**Save…** and **Load…** save the listed variables to a JLD2 file, and load those of a file.

The window is an Electron window. With `browser = true`, or if Electron can't start,
the explorer opens in your web browser instead.

The explorer listens on a free port that the system picks, or on `port` if given, such as
`port = 8080`. It is an error if another program uses that port. Changing it opens the window anew.
The address also needs the access token, so open it with `browser = true`.

Only this computer can connect to it, unless `host` is another address to listen on, such as `"0.0.0.0"`
for all addresses of this computer. Then open the address that `VariableExplorer.explorer_url()` returns
on the other device. Anyone who has that address can see your variables, and change them or load files
unless `readonly = true`. It isn't encrypted, so only do this on a network you trust. Changing `host` opens
the window anew.

With `debug = true`, errors and warnings are also written to a log file, whose path is printed.
`debug = "some/folder"` puts it in that folder, which is made if needed. Turning this on or off, or
changing the folder, opens the window anew.

Calling it again brings the window back if it was closed. `close_variable_explorer()`
stops it.
"""
function variable_explorer(mod::Union{Module,Nothing} = nothing; browser::Bool = false, host::Union{AbstractString,Sockets.IPAddr} = LOOPBACK, port::Integer = 0, readonly::Bool = false, poll_interval::Real = 0.5, debug::Union{Bool,AbstractString} = false)
    return _keep_random(() -> _variable_explorer(mod; browser, host, port, readonly, poll_interval, debug))
end

"""
Run `f` without changing the random numbers that the user gets. Starting a task changes those of the tasks
that the current one starts later, also after `Random.seed!`.
"""
function _keep_random(f)
    rng = Random.default_rng()
    before = copy(rng)
    return try
        f()
    finally
        copy!(rng, before)
    end
end

function _variable_explorer(mod::Union{Module,Nothing}; browser::Bool, host::Union{AbstractString,Sockets.IPAddr}, port::Integer, readonly::Bool, poll_interval::Real, debug::Union{Bool,AbstractString})
    attach_vscode!()
    mod = _shown_module(mod)
    readonly |= _isworkspace(mod)
    logdir = _logdir(debug)
    0 <= port <= 65535 || throw(ArgumentError("`port` must be from 1 to 65535, or 0 for any free one, not $port"))
    host = _hostaddress(host)
    started = false
    ex = @lock EXPLORER_LOCK begin
        ex = EXPLORER[]
        if ex === nothing || !_sameshown(ex.mod, mod) || ex.server.readonly != readonly || ex.server.host != host || _logdir(ex.log) != logdir || !(port in (0, ex.server.port))
            # First, as these fail if the port is taken or the folder can't be written to.
            # The port of the explorer that this one replaces isn't free yet.
            checked = ex !== nothing && ex.server.port == port ? 0 : port
            checked == 0 && host == LOOPBACK || _check_port(checked, host)
            log = logdir === nothing ? nothing : open_log(logdir)
            if ex !== nothing
                _shutdown!(ex)
                EXPLORER[] = nothing        # in case the new one can't start
            end
            ex = _start_explorer(mod, poll_interval, readonly, log; port, host)
            EXPLORER[] = ex
            started = true
        end
        ex
    end
    _thread_hint()
    started && !_isloopback(host) && @info "VariableExplorer: other devices can open the address that `VariableExplorer.explorer_url()` returns. Anyone who has it can see $(readonly ? "" : "and change ")your variables, and it isn't encrypted, so only use this on a network you trust."
    ex.log === nothing || @info "VariableExplorer: writing errors and warnings to $(ex.log.path)"
    with_log(() -> browser ? open_in_browser(server_url(ex.server)) : _open_window!(ex), ex.log)
    return nothing
end

"""
    close_variable_explorer()

Close the window and stop tracking variables.
"""
close_variable_explorer() = _keep_random(_close_variable_explorer)

function _close_variable_explorer()
    @lock EXPLORER_LOCK begin
        ex = EXPLORER[]
        ex === nothing && return nothing
        _shutdown!(ex)
        EXPLORER[] = nothing
    end
    return nothing
end

"""
    refresh_explorer()

Read all variables again, and update the list and the open tabs. The refresh button of the window does
the same.

This happens by itself after every REPL command. Use it when something else has changed what is
_inside_ a variable, such as a background task that ran `v[1] = 99`. The task can also call it itself:

```julia
@async begin
    fill_in!(results)
    refresh_explorer()
end
```

It returns at once, and does nothing if the explorer isn't open. Values can't be read while a command is
running, so the refresh then waits until the command ends, or asks for input.
"""
function refresh_explorer()
    ex = EXPLORER[]
    ex === nothing && return nothing
    _announce_refresh(ex.server)
    request_scan(ex.tracker, :command)
    return nothing
end

"""
    explorer_url() -> Union{String,Nothing}

The address of the running explorer, to open it in another browser. It contains the
access token, so only give it to those who may see your variables.

If the explorer listens on all addresses of this computer (`host = "0.0.0.0"`), this is one that other
devices can use. A computer on several networks has one for each. If a device can't reach this one, put
the address on its own network in its place.
"""
explorer_url() = (ex = EXPLORER[]; ex === nothing ? nothing : shared_url(ex.server))

function _start_explorer(mod::Module, poll_interval::Real, readonly::Bool = false, log::Union{Nothing,LogFile} = nothing; port::Integer = 0, host::Sockets.IPAddr = LOOPBACK)
    return with_log(log) do
        log === nothing || _log_versions(mod; host, readonly, poll_interval)
        _start_explorer(mod, poll_interval, readonly, log, Tracker(mod); port, host)
    end
end

function _start_explorer(mod, poll_interval, readonly, log, tracker::Tracker; port::Integer = 0, host::Sockets.IPAddr = LOOPBACK)
    forget_slow!()
    try
        server = start_server(tracker; port, readonly, host)
        try
            tracker.onchange = (a, c, r, cmd) -> on_tracker_change(server, a, c, r, cmd)
            tracker.isactive = () -> hasclients(server)
            tracker.sync = kind -> sync!(server, kind)
            tracker.onstart = () -> release_cached!(server)
            start!(tracker; poll_interval)
            return Explorer(mod, tracker, server, nothing, nothing, log)
        catch
            stop!(tracker)
            stop_server(server)
            rethrow()
        end
    catch
        close_log(log)
        rethrow()
    end
end

function _shutdown!(ex::Explorer)
    stop!(ex.tracker)
    app = ex.app
    if app !== nothing && isopen(app)
        try
            close(app)
        catch
        end
    end
    ex.app = nothing
    ex.window = nothing
    stop_server(ex.server)
    close_log(ex.log)
    return
end

const WINDOW_OPTIONS = Dict{String,Any}(
    "title" => "Variable Explorer",
    "width" => 1200,
    "height" => 750,
    "autoHideMenuBar" => true,
    "show" => false,          # ELECTRON_SHOW does
    "icon" => joinpath(ASSETS, Sys.iswindows() ? "logo.ico" : "logo.png"),
    "webPreferences" => Dict{String,Any}(
        # The page is plain web content; it needs no access to Node.
        "nodeIntegration" => false,
        "contextIsolation" => true,
        "preload" => joinpath(ASSETS, "electron-preload.js"),
    ),
)

# Electron.jl's main process quits when its connection to Julia ends. If Julia exits or
# is killed first, a write on that connection can throw and show an error dialog that
# keeps Electron open. So also quit when the Julia process is gone, and keep such errors
# out of dialogs.
const ELECTRON_WATCHDOG = """
(() => {
  if (global.__variableExplorerWatchdog) return true;
  global.__variableExplorerWatchdog = true;
  const juliaPid = JULIA_PID;
  process.on('uncaughtException', (err) => { if (!err || err.code !== 'EPIPE') console.error('VariableExplorer:', err); });
  setInterval(() => {
    try { process.kill(juliaPid, 0); } catch (e) { electron.app.exit(0); }
  }, 1000);
  return true;
})()
"""

# Exports are downloads. Electron asks where to save each one; start that dialog in
# Julia's working directory, which the page passes in the download address.
const ELECTRON_DOWNLOADS = """
(() => {
  if (global.__variableExplorerDownloads) return true;
  global.__variableExplorerDownloads = true;
  electron.session.defaultSession.on('will-download', (event, item) => {
    try {
      const dir = new URL(item.getURL()).searchParams.get('dir');
      if (dir) item.setSaveDialogOptions({ defaultPath: path.join(dir, item.getFilename()) });
    } catch (e) {}
  });
  return true;
})()
"""

# Links, as in docstrings, open in the default browser. Electron would open them in a window of its own.
const ELECTRON_LINKS = """
(() => {
  if (global.__variableExplorerLinks) return true;
  global.__variableExplorerLinks = true;
  electron.app.on('browser-window-created', (event, win) => {
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (/^https?:/i.test(url)) electron.shell.openExternal(url).catch((err) => console.error('VariableExplorer:', err));
      return { action: 'deny' };
    });
  });
  return true;
})()
"""

# Electron's zoom shortcuts belong to its default menu, which Electron.jl removes from each window.
# On macOS the menu is that of the app, and stays. The steps are those of Chrome, in percent.
# The page shows the zoom, with a button to reset it. They talk through assets/electron-preload.js and not
# Julia, which may be busy. Electron remembers the zoom, also after it quits, so tell each page that loads.
const ELECTRON_ZOOM = """
(() => {
  if (global.__variableExplorerZoom) return true;
  global.__variableExplorerZoom = true;
  const steps = [25, 33, 50, 67, 75, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400, 500];
  electron.app.on('browser-window-created', (event, win) => {
    const page = win.webContents;
    const percent = () => Math.round(100 * page.getZoomFactor());
    const tell = () => page.send('variable-explorer-zoom', percent());
    const zoom = (to) => { page.setZoomFactor(to / 100); tell(); };
    page.on('did-finish-load', tell);
    page.ipc.on('variable-explorer-zoom-reset', () => zoom(100));
    page.on('before-input-event', (e, input) => {
      if (input.type !== 'keyDown' || !input.control || input.alt || input.meta) return;
      const now = percent();
      if (input.key === '+' || input.key === '=') zoom(steps.find((s) => s > now) ?? steps.at(-1));
      else if (input.key === '-' || input.key === '_') zoom(steps.findLast((s) => s < now) ?? steps[0]);
      else if (input.key === '0') zoom(100);
      else return;
      e.preventDefault();
    });
  });
  return true;
})()
"""

# Electron doesn't remember the size of a window. Run just before one is opened, this returns the
# width and height that the last one had, if any, and saves those of the new one when it closes.
# The position isn't kept, so a window that was moved out of view is back in view when opened again.
# `close(app)` destroys the window: there is no `close` event, and its size can't be read when it
# is `closed`. So note each change.
const ELECTRON_WINDOW_SIZE = """
(() => {
  const fs = require('fs');
  const file = path.join(electron.app.getPath('userData'), 'VariableExplorer-window.json');
  let saved = {};
  try { saved = JSON.parse(fs.readFileSync(file, 'utf8')) || {}; } catch (e) {}
  electron.app.once('browser-window-created', (event, win) => {
    let state = null;
    const note = () => {
      const { width, height } = win.getNormalBounds();
      state = { width, height, maximized: win.isMaximized() };
    };
    for (const change of ['resize', 'maximize', 'unmaximize']) win.on(change, note);
    win.on('closed', () => {
      try { if (state) fs.writeFileSync(file, JSON.stringify(state)); } catch (e) {}
    });
    win.once('show', () => { if (saved.maximized === true) win.maximize(); });
  });
  if (!(saved.width >= 300 && saved.height >= 200)) return {};
  // The screen may be smaller than the last time.
  const screen = electron.screen.getPrimaryDisplay().workAreaSize;
  return { width: Math.min(saved.width, screen.width), height: Math.min(saved.height, screen.height) };
})()
"""

# Until the page is drawn, a window has a background of its own, which is white by default. So run this
# just before one is opened, to show it only once it has the background of the theme. The user's choice
# is in a cookie of the page (see assets/theme.js), which takes a moment to read. The colors are those of
# `--bg` in assets/style.css.
const ELECTRON_SHOW = """
(() => {
  electron.app.once('browser-window-created', async (event, win) => {
    let theme;
    try {
      const { cookies } = electron.session.defaultSession;
      theme = (await cookies.get({ url: PAGE_URL, name: 'variable_explorer_theme' }))[0]?.value;
    } catch (e) {}
    if (win.isDestroyed()) return;
    const dark = theme === 'dark' || (theme !== 'light' && electron.nativeTheme.shouldUseDarkColors);
    win.setBackgroundColor(dark ? '#181a1f' : '#ffffff');
    win.show();
  });
  return true;
})()
"""

# macOS ignores the icon of a window and shows that of the app, in the dock.
const ELECTRON_DOCK_ICON = "electron.app.dock?.setIcon($(JSON.json(joinpath(ASSETS, "logo.png")))); true"

# Electron uses X11 unless told otherwise, and quits if there is none, as in the sandbox of an
# editor installed with Flatpak.
function _display_args(env = ENV)
    isset(name) = !isempty(get(env, name, ""))
    return Sys.islinux() && !isset("DISPLAY") && isset("WAYLAND_DISPLAY") ? ["--ozone-platform=wayland"] : String[]
end

function _open_window!(ex::Explorer)
    url = server_url(ex.server)
    (; app, window, log) = ex
    try
        if app !== nothing && window !== nothing && isopen(window)
            run(app, "(() => { const w = electron.BrowserWindow.fromId($(window.id)); if (w.isMinimized()) w.restore(); w.show(); w.focus(); })()")
            return
        end
        if app === nothing || !isopen(app)
            # Electron inherits Julia's stderr when it starts and writes font, GPU and
            # other warnings to it, which would land in the REPL. Give it devnull, or a log.
            start(stderr) = redirect_stderr(() -> Electron.Application(; additional_electron_args = _display_args()), stderr)
            app = ex.app = log === nothing ? start(devnull) : _open_private(start, electron_log(log))
            run(app, replace(ELECTRON_WATCHDOG, "JULIA_PID" => string(getpid())))
            run(app, ELECTRON_DOWNLOADS)
            run(app, ELECTRON_LINKS)
            Sys.isapple() || run(app, ELECTRON_ZOOM)
            Sys.isapple() && run(app, ELECTRON_DOCK_ICON)
        end
        options = merge(WINDOW_OPTIONS, run(app, ELECTRON_WINDOW_SIZE))
        run(app, replace(ELECTRON_SHOW, "PAGE_URL" => JSON.json(url)))
        ex.window = Electron.Window(app, Electron.URI(url); options)
    catch err
        @warn "VariableExplorer: couldn't open an Electron window, so opening your browser instead." exception = err
        open_in_browser(url)
    end
    return
end

"""
Open `url` in the default web browser. Other users of the machine can see the arguments of
a command, and `url` holds the access token, so the browser gets a file, in a folder only
this user can read, that redirects to `url`.
"""
function open_in_browser(url::AbstractString)
    try
        page = _redirect_page(url)
        cmd = if Sys.isapple()
            `open $page`
        elseif Sys.iswindows()
            `cmd /c start "" $page`
        else
            `xdg-open $page`
        end
        run(pipeline(cmd; stdout = devnull, stderr = devnull); wait = false)
        @info "VariableExplorer: opening your browser. If the page doesn't load, open the address that `VariableExplorer.explorer_url()` returns."
    catch
        @info "VariableExplorer: open this address in your browser: $url"
    end
    return
end

"Write a page that redirects to `url`, and return its path."
function _redirect_page(url::AbstractString)
    page = joinpath(mktempdir(; prefix = "VariableExplorer_"), "open.html")
    write(page, """
        <!DOCTYPE html>
        <meta charset="utf-8">
        <meta http-equiv="refresh" content="0;url=$url">
        <title>Variable Explorer</title>
        """)
    return page
end

# With a single interactive thread, the REPL and the server share it, so the window
# can't answer while a command runs.
function _thread_hint()
    THREAD_HINT_SHOWN[] && return
    THREAD_HINT_SHOWN[] = true
    if Threads.nthreads(:interactive) < 2
        @info "VariableExplorer: the window pauses while a command runs. To keep it responsive, start Julia with `julia --threads=auto,2`."
    end
    return
end

include("precompile.jl")

end
