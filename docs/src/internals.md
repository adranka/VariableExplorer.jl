# Dependence on internals

Some of what the explorer does has no public API, so this code uses details of Julia and of other
packages that can change in any release, also one that [semver](https://semver.org) calls
compatible. This page lists them, for whoever upgrades a dependency or finds that something stopped
working.

"Internal" here means a name that its module neither exports nor declares `public`, a field of
another package's type, or behaviour that isn't documented. It was last checked with Julia 1.13.5
and the versions in the headings below.

Each table says what stops working if the detail changes, and whether a test would notice:

- **yes**: a test runs this code against the real package;
- **fake**: a test runs it against a stand-in, so it passes even if the real one has changed;
- **no**: nothing would notice.

## Check these first

These have no test against the real thing, or fail without an error:

1. **VS Code's debugger** and **Pluto** ([below](#Programs-that-aren't-dependencies)). They update
   on their own, and the tests only have stand-ins.
2. **Electron's main process** ([Electron](#Electron-7.0)). No test opens a window.
3. **GR** ([GR](#GR-0.73)). It calls a C library directly, and Julia can't check the arguments.
4. **The REPL backend** ([Julia](#Julia)). It is tested, but nobody would notice a failure while using
   the explorer: if its fields change, the REPL counts as idle at all times, and values are read
   while a command changes them.
5. **The page's use of AG Grid** ([AG Grid](#AG-Grid-37.0)), when the bundled copy is replaced.

## Julia

### The REPL

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `_repl_backend` in `src/tracker.jl` | `Base.active_repl_backend` | No REPL is found: the hook isn't installed in the running one, and values are read during commands | yes |
| `repl_idle` in `src/tracker.jl` | The backend's field `repl_channel`, and the `cond_take.waitq` of a `Channel`: tasks that wait to take from it | The error is caught and the REPL counts as idle, so values are read during commands | yes |
| `prompting`, `_wait_for_input` in `src/tracker.jl` | The backend's field `in_eval`, the field `queue` of a `Task`, and the fields `cond` of `stdin` and `waitq` of a condition: whether the command's task waits for the keyboard | The error is caught and nothing can be opened while a program shows a menu, as during any command | yes |
| `install_hook!`, `remove_hook!` in `src/tracker.jl` | The backend's field `ast_transforms`, or `syntax_transforms` since Julia 1.14 | `variable_explorer()` throws | yes |
| The same | `REPL.repl_ast_transforms`, or `REPL.repl_syntax_transforms` since Julia 1.14, which the REPL copies when it starts | The same, but only when called before the REPL starts, as from `startup.jl` | yes |

The tests run a real `LineEditREPL` that reads from a stream, on the versions of Julia that CI uses.

### Tasks and locks

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `on_main_thread` in `src/mainthread.jl` | The C function `jl_set_task_tid` and the field `sticky` of a `Task`, to run a task on the first thread | No value can be shown, or values are read on another thread than the REPL's, which can crash GR, OpenGL and other code that isn't thread-safe | yes |
| `spawn_aside` in `src/tracker.jl` | The same, and `Threads.threadpooltids`, to keep a task on another interactive thread than the first, if there is one | The explorer doesn't start, or Ctrl+C can stop its tasks instead of a command | in part |
| `attach_vscode!` in `src/vscode.jl` | The field `code` of a `Task`: its function | VS Code's debugger isn't found | yes |
| `_waiting`, `current_session` in `ext/InfiltratorExt.jl` | The fields `queue` of a `Task` and `locked_by` of a `ReentrantLock` | Infiltrator's locals aren't shown | yes |

### Types and values

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `_plaintype` in `src/viewers.jl` | `Base.nonnothingtype` | No array or table can be shown | yes |
| `_isleaf` in `src/jld2.jl`, `check_disk` in `src/remote.jl` | `Base.uniontypes` | Loading JLD2 files and reading arrays on disk fail | yes |
| `write_julia` in `src/export.jl` | `T.name.wrapper`, the type without its parameters | **Copy as Julia** fails for tables such as a DataFrame | yes |
| `_show_columns` in `src/export.jl`, `_show_value` in `src/viewers.jl`, `_showcode` in `ext/AxisKeysExt.jl` | `Base.show_sym`, which prints a name with `var"…"` if it needs it | **Copy as Julia** fails for tables and named axes, and long named tuples have no preview | yes |
| `showvariable` in `src/viewers.jl` | `Core.TypeofVararg` | The error is caught, and functions and modules appear in the list | yes |
| `isclosure`, `_functionname`, `_fieldlabel` in `src/functions.jl` | The name of a closure's type, and of an anonymous function, starts with `#`, as in `#54#k`, a variable captured by a function with keyword arguments | Closures are listed with names that Julia made up | yes |
| `showvariable` in `src/viewers.jl`, `vscode_session` in `src/vscode.jl` | Names that Julia generates start with `#` | Such names appear in the list | yes |
| `showas` in `src/viewers.jl`, `_find_debugger`, `vscode_session` in `src/vscode.jl`, `_unbox` in `ext/InfiltratorExt.jl` | `Core.Box` and its field `contents`, which hold a captured variable that is assigned again. Captured variables are the fields of a closure | A debugger's locals aren't found, or are shown as boxes | yes |
| `src/factorizations.jl` | The types `QRCompactWY`, which `qr` returns, and `AbstractQ` of LinearAlgebra | The package doesn't load | yes |
| `ext/SparseArraysExt.jl` | The type `SPQR.QRSparse`, which `qr` of a sparse matrix returns | The extension doesn't load | yes |
| `isllt` in `ext/SparseArraysExt.jl` | The field `is_ll` of the struct that a `CHOLMOD.Factor` points to: whether it is a Cholesky or an LDLt | A sparse `cholesky` or `ldlt` has no buttons for its factors | yes |
| `ext/SparseArraysExt.jl` | `Base.USE_GPL_LIBS`, whether Julia has SuiteSparse | The extension doesn't load | yes |
| `variable_docs` in `src/docs.jl` | `Base.Docs.Binding`, a name in a module | **Docs** shows an error for variables with a docstring | yes |
| `FinitePart` in `src/indices.jl` | `Base.IdentityUnitRange` (has a docstring) | Infinite arrays with offset indices can't be shown | yes |

### Everything else

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `_data_reply`, `_ChunkedWriter` in `src/server.jl` | The field `size` of an `IOBuffer`: the bytes written | Copying and exporting fail | yes |
| `_isloaded`, `_load_package` in `src/jld2.jl` | `Base.loaded_modules_array` and `Base.require` with a `PkgId` | Loading a JLD2 file fails, or doesn't load the packages it needs | yes |
| `_indirect_package` in `src/jld2.jl` | `Base.project_file_manifest_path` and `Base.parsed_toml`, `Base.PkgId`, and the table `deps` of a manifest | The error is caught, and packages that are only dependencies of others aren't loaded with a JLD2 file | yes |
| `src/log.jl` | `Base.CoreLogging`, which the standard library Logging exports the same names from: a logger's `handle_message`, `shouldlog` and `min_enabled_level`, and the levels `Debug`, `Info` and `Warn`. Tasks inherit the logger they are started with | No value can be shown, saving and loading JLD2 files fail, or the log of `debug = true` stays empty | yes |
| `OF_PROCESS` and `afterload!` in `src/jld2.jl` | `Base.LibuvStream` (has a docstring), `Base.LibuvServer`, `Base.Process` and `Base.Filesystem.File`: the types of streams, servers, processes and files. The fields `ios` and `handle` of an `IOStream`, `handle` and `status` of a stream or server, with `Base.StatusClosed`, and `open` and `handle` of a `File`, with `Base.INVALID_OS_HANDLE` | The package doesn't load, or variables with an open file or stream inside can't be loaded | yes |
| `src/channels.jl` | The fields `data`, `sz_max`, `state`, `excp` and `cond_put`, `cond_take` and `cond_wait` of a `Channel`, with the `waitq` of those: the items, and the tasks that wait | A channel is shown as its fields, without a preview, and the list doesn't notice changes made by tasks | yes |
| `_retext` in `src/strings.jl` | `Base.AnnotatedString` and `Base.annotations` (have docstrings), the fields `region`, `label` and `value` of an annotation, and the field `string` of an `AnnotatedString`, `SubstitutionString` and `SubString` | The package doesn't load, or strings of these types can't be edited | yes |
| `_highlight_blocks` in `src/docs.jl` | The names of the faces that `JuliaSyntaxHighlighting.highlight` (public) gives the parts of code, `Base.eachregion`, and that Markdown writes a block of code as `<pre><code class="language-julia">` | The code in docstrings has fewer colors, or none | yes |
| `style_info` in `src/styles.jl` | `Base.eachregion`, which splits an `AnnotatedString` where its annotations change, `StyledStrings.getface` (has a docstring), and the fields of a `StyledStrings.Face` and `SimpleColor` | A styled string is shown without its styling | yes |
| `src/faces.jl` | `StyledStrings.FACES`, whose `current[]` has the named faces, the fields of a `StyledStrings.Face` and `SimpleColor`, and that `merge` resolves what a face inherits | The styling of a styled string can't be edited, or its tab doesn't open | yes |
| `_reshaped` in `src/iterators.jl` | `Base.HasShape`, which the docstring of `Base.IteratorSize` describes | Reading the elements of an iterator fails | yes |
| `declaredtype` in `src/tracker.jl` | `Core.get_binding_type`, the declared type of a global | Variables with a single value can't be edited, none can be renamed, and the list doesn't show declared types | yes |
| `delete_variable!` in `src/edit.jl`, which `rename_variable!` uses too | `Base.delete_binding`, whose docstring warns that it is incomplete, and that Julia drops the old value of a deleted global when its name is assigned again | Variables can't be deleted or renamed, or the memory of deleted ones isn't freed | yes |
| `_current_variables` in `src/tracker.jl` | `Base.binding_module` | The list of a Pluto notebook fails to update | yes |
| `check_disk` in `src/remote.jl`, `picture_info` in `src/pictures.jl`, `_data_reply` in `src/server.jl` | `Base.format_bytes` (has a docstring) | Messages that something is too big become other errors | in part |

## Packages

### Electron 7.0

All in `src/VariableExplorer.jl`. An error in any of these is caught, and the explorer opens in the
browser with a warning.

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `ELECTRON_WATCHDOG`, `ELECTRON_DOWNLOADS`, `ELECTRON_LINKS`, `ELECTRON_ZOOM`, `ELECTRON_WINDOW_SIZE`, `ELECTRON_SHOW`, `ELECTRON_DOCK_ICON`, `_open_window!` | `run(app, code)` is public, but the code sees the variables `electron` and `path`, and the function `require`, of Electron.jl's `main.js` | The window opens in the browser instead | no |
| `_open_window!` | The field `id` of a `Window` is its Electron id | Calling `variable_explorer()` again opens the browser instead of raising the window | no |
| `ELECTRON_WATCHDOG` | A failed write to Julia is an uncaught `EPIPE` error in the main process | An error dialog when Julia is killed | no |
| `assets/electron-preload.js` | It replaces the preload script of Electron.jl, which only defines `sendMessageToJulia`. The page doesn't use that | The window lacks whatever else that script does by then | no |

### GR 0.73

All in `ext/GRExt.jl`. See the comments there for why.

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `_gks`, `_state`, `_active` | The C functions `gks_inq_operating_state` and `gks_inq_active_ws` of GKS, the library below GR, with their arguments, and the name of its file | If one is gone, a plot window opens again with each tab. If the arguments change, Julia can crash | yes |
| `_without_updates` | `GR.libGR_ptrs`, a cache of function addresses that `GR.updatews` calls through | A plot window that was closed opens again with each tab | yes |
| `without_window` | The environment variable `GKSwstype`, read whenever GKS opens, and its value `nul` | A plot window opens with each tab | in part |

The tests don't start a real window, nor use Plots.jl. After an upgrade of either, display a plot in
the REPL, close its window, and open the plot in a tab: the window must stay closed, and displaying
the plot again must open it.

### Makie 0.24

All in `ext/MakieExt.jl`, for figures that are loaded from a JLD2 file. If a name is gone, loading a
figure fails with an error.

| Where | Relies on | Tested |
|:--|:--|:--|
| `afterload!(::Makie.Scene)` | The field `current_screens`, a list of the screens the scene was drawn on | no |
| `loadhint(::Makie.Scene)` | `Makie.current_backend` returns `missing` if no backend is loaded | no |
| `afterload!(::FTFont)` | The fields `ft_ptr`, `mmapped` and `fontname` of an `FTFont` of FreeTypeAbstraction.jl, where `mmapped` is the contents of the font's file, and its `FREE_FONT_LIBRARY`, `LIBRARY_LOCK` and `safe_free`. Makie never closes the fonts that `Makie.to_font` returns | no |
| `afterload!(::Computed)` | The fields `parent` of a `Computed` and `outputs` of a `ComputeEdge` of ComputePipeline.jl | no |

The tests don't use Makie, as it is big. After an upgrade, run the demo, display `plot_makie`, save
it, and load it in a new Julia: displaying it must show the same picture. If another part of Makie
starts to hold a pointer, this can crash Julia.

### Infiltrator 1.9

All in `ext/InfiltratorExt.jl`. If any of this changes, the error is caught and the locals aren't
shown.

| Where | Relies on | Tested |
|:--|:--|:--|
| `current_session` | `Infiltrator.INFILTRATION_LOCK`, held while a program is stopped, and `Infiltrator.PROMPT` | yes |
| `current_session` | The prompt's fields `on_done`, which is replaced by a wrapper, and `complete` | yes |
| `_session` | The fields `mod` and `localmod` of the completion provider. The variables `locals`, `trace`, `file` and `fileline` that the prompt's function captures | yes |
| `_session` | `Infiltrator.get_store`, the module of the safehouse | yes |

### JLD2 0.6

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `_isrebuilt` in `src/jld2.jl` | The names of types that JLD2 makes up contain `JLD2.Reconstructed` | Variables whose type is missing aren't marked, and **Fix types** isn't offered | yes |
| `_note_package!` in `src/jld2.jl` | The path of a type in a file starts with the name of its package | Packages that a file needs aren't loaded | yes |
| `_packages_jld2` in `src/jld2.jl` | A file lists all its types in the group `_types`, and `JLD2.load_attributes` (has a docstring) reads their names | Packages that a file needs aren't loaded | yes |
| `_read_jld2` in `src/jld2.jl` | `JLD2.TYPE_AS_DATA` is `false` while JLD2 reads the type of a value it is about to make, and it calls that of a task `Core.Task` | Loading a file fails, or crashes Julia if a value in it has a task inside | yes |
| The same file | `JLD2.Group`, `JLD2.JLDWriteSession` and `JLD2.default_typemap` (have docstrings) | Saving or loading fails | yes |

### HTTP 2.17

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `handle_stream` in `src/server.jl` | The field `message` of a stream, as HTTP.jl's own examples use it | The page doesn't load | yes |
| `handle_stream` in `src/server.jl` | `HTTP.URI` and `HTTP.queryparams` (have docstrings) | The page doesn't load | yes |
| `disconnect!` in `src/server.jl` | That closing a WebSocket with the code 1006 neither sends anything nor waits for an answer | `close_variable_explorer()` takes 5 seconds for each window, or hangs if one has stopped reading | yes |

### Arrays

An error here affects only the arrays of that package.

| Where | Relies on | Tested |
|:--|:--|:--|
| `ext/AxisKeysExt.jl` | `AxisKeys.haskeys` and `AxisKeys.keyless_unname`, and that NamedDims.jl can be reached as `AxisKeys.NamedDims` | yes |
| `ext/JuMPExt.jl` | The fields `data` and `names` of a `DenseAxisArray` and a `SparseAxisArray`, and that names JuMP.jl makes up start with `#` | yes |
| `ext/ComponentArraysExt.jl` | The first parameter of the types `Axis`, `ViewAxis`, `PartitionedAxis`, `ShapedAxis` and `Shaped1DAxis`, and the field `ax` of a `ViewAxis` and a `PartitionedAxis` | yes |
| `ext/LabelledArraysExt.jl` | The field `__x` and the last type parameter of an `LArray` and an `SLArray` | yes |
| `ext/HDF5Ext.jl` | `HDF5.get_jl_type` and `HDF5.FixedString`, and `HDF5.Dataset` (has a docstring) | yes |
| `ext/OffsetArraysExt.jl` | The field `offsets` of an `OffsetArray` | yes |
| `ext/SparseArraysExt.jl` | `SparseArrays.getcolptr` and `SparseArrays.nonzeroinds`, and `AbstractSparseMatrixCSC` (has a docstring) | yes |
| `ext/UnitfulExt.jl` | The parameters of `Quantity{N,D,U}`, where `U()` is the unit | yes |
| `src/indices.jl`, for InfiniteArrays.jl | An infinite length is a number for which `isinf` is `true`, and a lazy array that isn't printed in full has a `…` | yes |

### Models, benchmarks, collections and tables

An error here affects only that package's types: they get the usual display, and their tabs say why
(see `src/fallback.jl`).

| Where | Relies on | Tested |
|:--|:--|:--|
| `ext/BenchmarkToolsExt.jl` | `BenchmarkTools.Trial` and its fields `times` and `gctimes`, the field `evals` of its parameters, and `leaves`, `prettytime` and `prettymemory`, which its manual uses but which aren't exported | yes |
| `ext/MixedModelsExt.jl` | The fields `σρ` and `s` of a `VarCorr`, and the order of the correlations in it | yes |
| `ext/DataStructuresExt.jl` | The fields `valtree` and `ordering` of a `BinaryHeap`, `valtree` of a `BinaryMinMaxHeap`, and `nodes` and `ordering` of a `MutableBinaryHeap`, whose nodes have a `value` | yes |
| `ext/ObservablesExt.jl` | The fields `val` and `inputs` of an `Observable`, `f` and `observable` of an `ObserverFunction`, the types `MapCallback`, `OnAny` and `SetindexCallback` of listeners and their fields, `Observables.observe`, `Observables.listeners` and `Observables.to_value`, and that Julia names a function inside another one `#name#1` | yes |
| `ext/DictionariesExt.jl` | `Base.SizeUnknown` (has a docstring), which a filtered dictionary has as its `IteratorSize` | yes |
| `ext/SciMLBaseExt.jl` | The fields of problems, solutions and integrators that the manual of SciMLBase.jl lists, the fields of `DEStats`, `NLStats` and `OptimizationStats`, `state_map` of a `SavedSubsystem`, that `SciMLBase.SymbolicIndexingInterface` can be reached, and that the parameters ModelingToolkit.jl makes up start with `Initial(` | yes, but not with ModelingToolkit.jl |
| `ext/StatsAPIExt.jl` | That what `coeftable` returns is a table for Tables.jl, as that of StatsBase.jl is | yes |

## Programs that aren't dependencies

No version of these is fixed anywhere, so they can change at any time.

| Where | Relies on | If it changes | Tested |
|:--|:--|:--|:--|
| `_find_debugger` in `src/vscode.jl` | Julia extension for VS Code: the names of the types `DebugSession`, `MsgDispatcher` and `Handler`, and that the function handling a message captures the session | The debugger isn't found, and its locals aren't shown | fake |
| `vscode_paused` in `src/vscode.jl` | The session's field `debug_engine`, and the engine's fields `frame` and `next_cmd`, a `Channel` it waits on while the program is paused (also `cond_take.waitq`, as above) | The error is caught, and the locals aren't shown | fake |
| `vscode_session`, `_frametitle` in `src/vscode.jl` | JuliaInterpreter.jl, found as the module of the frame's type: `leaf`, `locals`, `whereis` and `scopeof`, the field `pc` of a frame, and `name` and `value` of a variable | The same | fake |
| `_pluto_runner`, `_pluto_workspace` in `src/pluto.jl` | Pluto: `Main.PlutoRunner` with `moduleworkspace_count`, and that cells run in modules `Main.var"workspace#1"`, `2`, … | `Main` is shown instead of the notebook | fake |
| `_pluto_run` in `src/pluto.jl` | `PlutoRunner.cell_runtimes`, which changes with every run | The error is caught, and the list doesn't follow the notebook | fake |
| `pluto_busy` in `src/pluto.jl` | `stdout` is an `IOContext` with the key `:is_pluto` while a cell runs | Values are read while a cell changes them | fake |
| `typestring` in `src/viewers.jl` | The same module names, to leave them out of types | Types are shown with the module's name | fake |

## AG Grid 37.0

The copy in `assets/vendor` is fixed, so this matters only when it is replaced. The page uses the
documented API of the grid, and also the elements it makes. Only the [accessibility checks](accessibility.md#Checking-it)
cover the page.

| Where | Relies on | If it changes |
|:--|:--|:--|
| `CellSelection` in `assets/select.js` | The classes `ag-cell`, `ag-row`, `ag-header`, `ag-header-cell` and `ag-header-cell-resize`, and the attributes `row-index` and `col-id` | Cells can't be selected as a block |
| The `contextmenu` listener of a tab's grid in `assets/app.js` | The classes `ag-header-cell` and `ag-floating-filter`, and the attribute `col-id` | Column headers have no menu |
| `createGrid` in `assets/app.js` | `tabToNextCell` and `tabToNextHeader` leave the cells or headers when they return `false` | Tab goes through every cell of a grid |
| `assets/app.js`, `assets/style.css` | The classes `ag-right-aligned-cell` and `ag-cell` | Numbers aren't aligned, and selected cells aren't highlighted |
| `assets/style.css` | The classes `ag-cell-focus` and `ag-cell-inline-editing` | In a heatmap, the focused cell is hard to see, and the editor of a cell may have the color of the cell |
| `assets/style.css` | The class `ag-header-cell-text` | The header above the row numbers says "Row" |

## The tests themselves

The tests also use internals, which can break a test while the explorer still works:
`Infiltrator.TEST_TERMINAL_REF` and `TEST_REPL_REF`, and `REPL.LineEditREPL`, `REPL.run_repl` and
`REPL.REPLBackend` with a terminal that adds methods to `REPL.Terminals`.

## What isn't listed

- Functions that are documented but not marked `public`, because the package has no such marks or
  they are older than those: Tables.jl's interface, `Dates.value`, `Core.eval`, and the types
  `AnonDim` and `NoName` of DimensionalData.jl.
- The C functions of zlib, which are its stable API.

When you add code that depends on an internal detail, catch the error if the explorer can do without
it, add a test against the real package if possible, and add a row here. A test fails if the code uses
a name that isn't public and isn't on this page. It can't see private fields, C functions or
undocumented behaviour, so look out for those yourself.
