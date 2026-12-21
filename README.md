# VariableExplorer

[![Stable](https://img.shields.io/badge/docs-stable-blue.svg)](https://adranka.github.io/VariableExplorer.jl/stable/)
[![Dev](https://img.shields.io/badge/docs-dev-blue.svg)](https://adranka.github.io/VariableExplorer.jl/dev/)
[![Build Status](https://github.com/adranka/VariableExplorer.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/adranka/VariableExplorer.jl/actions/workflows/CI.yml?query=branch%3Amain)
[![Coverage](https://codecov.io/gh/adranka/VariableExplorer.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/adranka/VariableExplorer.jl)

A Matlab-style variable explorer for the Julia REPL. It opens a window that lists your
variables with their type, size and a preview, and updates after every command.
Double-click a variable to open a tab with all of it.

## Usage

```julia
using VariableExplorer
variable_explorer()
```

Then work in the REPL as usual. Each tab shows a variable in the way that suits its type:

| Variable | Shown as |
| --- | --- |
| Strings | The full text |
| Vectors and matrices | A grid of values, loaded as you scroll; wide matrices page through 100 columns at a time |
| DataFrames and other [Tables.jl](https://github.com/JuliaData/Tables.jl) tables | A table with column names and types, which you can sort and filter |
| Structs, dictionaries, tuples, named tuples | A tree of fields or entries. Double-click an entry to open it in its own tab |
| Anything else | Its printed value |

Open tabs refresh after each command, so in-place edits such as `v[1] = 99` show up too.
Press Ctrl+W to close a tab.

### Sorting and filtering tables

Click a column header to sort a table, and Shift-click to sort by more columns. The row
under the headers filters: type text to match, or for a number column a value such as
`10`, or pick a comparison (greater than, in range, blank, …) from the filter button.
Julia sorts and filters every row, not only the ones on screen. The row numbers on the
left stay those of the original table, and the tab shows how many rows pass.

### Copying and exporting

- **Copy** puts a whole value on the clipboard. Vectors, matrices and tables are copied
  as tab-separated text, so they paste into the cells of Excel, LibreOffice or Google
  Sheets; tables include a header row of column names. Other values are copied as text:
  strings as they are, anything else as the REPL prints it, in full.
- **Copy as Julia** puts code that rebuilds the value on the clipboard, to paste into
  the REPL: `[1.0 2.0; 3.0 4.0]`, `(a = [1, 2], b = ["x", "y"])`. A DataFrame or other
  table that doesn't print as code is copied as its columns passed to its type, such as
  `DataFrame((a = [1, 2], b = ["x", "y"]))`. Values that don't print as code, such as a
  struct with a custom `show`, can't be copied this way.
- **Export** saves a value to a file: CSV for vectors, matrices and tables, text for
  anything else. The window asks where to save it, starting in Julia's working
  directory.

Copy and Export are buttons on each tab, and in the right-click menu of a variable in the
list or of an entry in a tree. Ctrl+C on a selected variable copies it, Ctrl+Shift+C
copies it as Julia code, and Ctrl+C on a grid cell copies that cell. A sorted or filtered table is copied and exported as it is
shown. Numbers keep full precision, whatever the grid shows. Values of more than 5
million cells are too big to copy: export them instead.

`close_variable_explorer()` closes the window and stops tracking. Running
`variable_explorer()` again brings the window back if you closed it.
`variable_explorer(browser = true)` opens the explorer in your web browser instead of a
window, and `variable_explorer(MyModule)` shows the variables of another module.

### Keeping the window responsive

Julia starts with one interactive thread, which the REPL and the explorer share, so the
window pauses while a long command runs. Start Julia with a second interactive thread to
keep it responsive:

```
julia --threads=auto,2
```

## Changing how a type is shown

Add methods for your own types:

```julia
VariableExplorer.viewkind(x::MyType) = :table          # :text, :grid, :table or :tree
VariableExplorer.preview(x::MyType) = "MyType with $(length(x.items)) items"
VariableExplorer.sizestring(x::MyType) = string(length(x.items))
VariableExplorer.showvariable(name::Symbol, x::MyType) = false   # hide it
```

By default functions, modules and types are hidden.

## How it works

- **Tracking:** a REPL hook marks the start of each command; when the REPL is idle again,
  the explorer compares `Main` with what it saw before. A check every 0.5 seconds catches
  variables set in other ways, such as by `@async` tasks.
- **Window:** an [Electron.jl](https://github.com/davidanthoff/Electron.jl) window shows a
  page served from Julia. The grids use the free, MIT-licensed edition of
  [AG Grid](https://www.ag-grid.com/), bundled so it works offline.
- **Security:** the server listens on 127.0.0.1 only and every request needs a random
  token, so other web pages and other users of the machine can't read your variables.

The explorer is read-only for now. The messages between Julia and the window already
carry a version number for each variable, so editing can be added later without
changing the protocol.

Requires Julia 1.12 or later.
