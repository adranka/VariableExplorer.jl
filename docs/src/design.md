# VariableExplorer internal design

This page is for anyone who wants to change the package, or is just curious how it works. It only
covers the main ideas. The comment at the top of each file in `src/` goes into more detail.

## Overview

The window is a web page, and Julia runs a small web server for it:

```
 REPL ──────> Tracker ──────> Server <──────> Window
 (commands)   (what changed)  (127.0.0.1)     (Electron or a browser)
```

For example, this is what happens when you run `v[1] = 99`:
1. The tracker notices that the command has finished, and looks at all the variables again.
2. It finds that `v` changed, and the server sends an `update` message to the window.
3. The window updates the list, and any open tab asks for its data again.

So Julia only sends what changed, and the window asks for the rest when it needs it.

## Finding changes: the tracker

This is in `src/tracker.jl`. There are three ways it finds changes:
- **After each command** - A hook in the REPL is called before every command. This signals a
  task that waits for the REPL to be idle again, and then asks for a full scan. A full scan
  recomputes all the previews, so it can see changes _inside_ a variable.
- **Every `poll_interval` seconds** - This is for changes that didn't come from the REPL. It's a much
  cheaper scan that only compares the identity, type and size of each variable.
- **When asked to** - `refresh_explorer()` and the refresh button ask for the same scan as after a command.
  The time that the button's tooltip shows is that of the last full scan, as the timed ones don't see
  everything.

Every variable has a version number that goes up when it changes. Nothing is scanned if there's no
window connected.

## Tasks and threads

Scanning and waiting for the REPL both run in tasks on Julia's interactive threads. By default there's
only one of those, and the REPL uses it as well. That's why the window freezes during a long command,
and why `--threads=auto,2` fixes it.

Some rules the code has to follow:
- **Don't read values while a command is running.** The command could be changing them at the same
  time. A request waits for up to 0.25 seconds, and is then refused as `busy`. The window asks again
  when the command is done.
- **A command that waits for the keyboard is paused, not done.** A program that shows a menu can run for
  days, so values can be read while its task waits for `stdin`. A key press wakes up the tracker too, which
  then scans as after a command. Editing is refused, as the program is halfway and may rely on its
  variables staying as they are. Tasks that the program started can still change values meanwhile.
- **Only touch values on Julia's first thread.** The REPL runs its commands there too, so the two
  don't overlap, and code that isn't thread-safe (GR, OpenGL, Python...) works. `on_main_thread` in
  `src/mainthread.jl` does this, and checks that no command is running right before it starts. A scan
  reads each variable separately, and stops if a command has started in between.
- **Don't let a slow value hold up the REPL.** It has to wait while the first thread reads something.
  So if a type's preview is slow, the list leaves it out from then on (see `src/slow.jl`), and the timed
  check skips the size of a collection if that is slow. One that takes over 2 seconds is left behind.
  Julia can't stop a `show` method that never yields though, so that still blocks the REPL. For the same
  reason, a tab that was slow to load doesn't load again after each command, but only when its variable
  gets another value, size or preview, or when you refresh it.
- **Don't start tasks from the hook.** It runs in the REPL's task, and starting one there changes the
  random numbers of the tasks that the user starts.
- **Keep the tracker's tasks off Julia's first thread.** Ctrl+C interrupts what that thread ran last,
  which should be the user's command. This needs a second interactive thread.
- **Long running tasks need `Base.invokelatest`.** A task can't see methods or variables that were
  defined after it started (its "world age"). Without this, the explorer couldn't show a type that
  you've just defined, or use a package that was just loaded.

## The server

This is in `src/server.jl`, and uses [HTTP.jl](https://github.com/JuliaWeb/HTTP.jl). The window talks to
it in two ways:
- **WebSocket** - For almost everything. The window sends JSON messages with an `id` and a `type`, and
  gets a reply with the same `id`. Julia also uses it to send updates.
- **Regular HTTP requests** - For copying, exporting, saving and loading. These can be large, so they're
  streamed instead of being put in a single message.

Every window has its own queue of messages and a task that sends them, so that one that stops reading
doesn't hold up the others. If too much is waiting for it, it gets disconnected.

Results that are slow to compute, such as a sorted table or a pivot table, are cached until something
changes. When the last window closes the cache is emptied, so that it doesn't keep your data in memory.

Some tables, such as database cursors, can be read only once. Nothing reads their rows until you press
**Read rows**. What was read is kept until the variable gets another value or the last window closes.

Lazy iterators work the same way with **Read elements**, as going through one can also run any code. It may
never end, so reading stops after a number of elements, some seconds, or too much memory. That is only checked
between elements: a single one that takes long can't be interrupted. An iterator is read again each time you press
the button, since what it goes through may have changed. If nothing is left, what was read before stays.

An iterator with a channel inside, such as `(x^2 for x in channel)`, isn't read. It would take out items that the
program needs, and then wait for more. A channel that the code of an iterator uses as a global variable isn't noticed.

### Security

The server gives access to all your variables, so:
- It only listens on `127.0.0.1` unless `host` says otherwise, meaning other computers can't connect to it.
- Every request for data needs a random token, which is new each time the explorer starts. This keeps
  out other users of the same computer.
- It checks the `Host` and `Origin` of requests, so other web pages in your browser can't use it. With another
  `host`, that can be any IP address or the name of the computer, but not the name of a web site.
- Whatever you type in a cell is read as a plain value, and never run as code.

## The window

The page is in `assets/`. It's plain JavaScript without a build step, so you can edit it directly. The
grids use [AG Grid](https://www.ag-grid.com/), which is included in the package so that it works offline.

By default the page opens in Electron, through
[Electron.jl](https://github.com/davidanthoff/Electron.jl). If that can't start, it opens in your browser
instead. The page is the same in both. Electron also checks that Julia is still running, and closes
when it isn't.

## Handling large data

The window never gets a whole array or table. It asks for a block of rows at a time as you scroll, and
100 columns at most. Sorting, filtering, summaries and pivot tables are all done in Julia, and the
window only displays the result.

A heatmap works the same way. Julia finds the lowest and highest number of the matrix, or of each row or column, and keeps them until
something changes. With each block of rows it sends where the numbers are between those, and the window turns that into a
color (see `src/heatmap.jl` and `assets/heatmap.js`). For sparse arrays only the stored values are read.

GPU, distributed and disk arrays are very slow to read one element at a time. These are read through
`hostread` (in `src/remote.jl`), which copies a whole block into a regular `Array`.

## Editing

The window could be showing an old value by the time you edit it. To avoid overwriting something you
haven't seen, each edit of a cell or field includes the version of the variable and the value that was shown. If
either doesn't match, the edit is refused and the tab shows the new value.

Pasting, filling and clearing are all the same `set_cells` request. It names the rows by their place in the window, with the
sorting and filters, and Julia finds the rows of the table. Every value is parsed and checked before the first one is
stored. An array can still refuse a value of the right type (e.g. off the diagonal of a `Diagonal`), and then the old
values are put back. Rows that the window hasn't loaded can be changed too, without a check of what they held.

Renaming a column needs a method of `renamecolumn!` for the type of table. The window knows columns by name, so before the tabs
load the table again, they get a `renamed` message to move the sorting, filters and number format over to the new name.

After an edit, all the other tabs are updated too, since they could be showing the same array. See
`src/edit.jl`.

## Saving and loading

This is in `src/jld2.jl`. The window downloads and uploads the file like any web page would, so it works
the same in Electron and in a browser. Loading a file has a few steps:
1. Find which packages the types in the file need, and load them.
2. Read the variables.
3. Repair the ones that don't survive being saved (`afterload!`). For now this is only Makie figures.
4. Set the variables in the module.
5. Tell the user if anything is still needed to display them (`loadhint`).

If a type can't be found, JLD2 makes one up. The file is then kept, so that **Fix types** can read those
variables again later.

## Debuggers and Pluto

Local variables in a debugger have their own tracker, separate from the one for `Main`. Both send their
changes to the same window. The shared code is in `src/debug.jl`:
- **Infiltrator.jl** has an extension, `ext/InfiltratorExt.jl`.
- **VS Code's debugger** isn't a package, so an extension isn't possible. Instead, `src/vscode.jl` looks
  for it when `variable_explorer()` is called from the debug console.

Pluto creates a new module every time it runs cells, so `src/pluto.jl` moves the tracker to the newest
one.

## Package extensions

Support for other packages is in `ext/`, and only gets loaded if you use that package. Most of them just
add methods to the functions in [Custom views for custom types](extending.md), so they're also good
examples. A few rely on internals of the other package, which are listed in
[Dependence on internals](internals.md).

## Tests

Run them with `Pkg.test()`. They're all in `test/tests.jl`, which `test/runtests.jl` includes, except
for the [Aqua](https://github.com/JuliaTesting/Aqua.jl) and [JET](https://github.com/aviatesk/JET.jl)
checks, which are in `test/quality.jl`.

They talk to the server directly without opening a window, so changes to the page need to be tried by
hand. `demo/supported_types_demo.jl` is a good way to do that. VS Code, Pluto and Makie aren't tested
with the real thing either.
