```@meta
CurrentModule = VariableExplorer
```

# VariableExplorer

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
| Arrays with 3 or more dimensions | A grid of one slice. Pick the dimensions to use as rows and columns, and the index in each of the others |
| Arrays with axis keys or named dimensions ([AxisKeys.jl](https://github.com/mcabbott/AxisKeys.jl)) | A grid with the keys as row and column headers, or a table with one row for each element |
| DataFrames and other [Tables.jl](https://github.com/JuliaData/Tables.jl) tables | A table with column names and types |
| Plots of [Plots.jl](https://github.com/JuliaPlots/Plots.jl), [Makie.jl](https://github.com/MakieOrg/Makie.jl) and other packages | The plot, or a tree of its fields |
| Images: matrices of the colors of [Colors.jl](https://github.com/JuliaGraphics/Colors.jl) | The image, or a grid of its colors |
| Structs, dictionaries, sets, tuples, named tuples | A tree of fields, entries or elements. Double-click an entry to open it in its own tab. More than 1,000 entries are shown in pages |
| Anything else | Its printed value |

A named tuple or dictionary of vectors is shown as a table if the vectors have the same
length, and as a tree otherwise.

Open tabs refresh after each command, so in-place edits such as `v[1] = 99` show up too.
Press Ctrl+W to close a tab, or right-click it to close the others, those to its right or
left, or all of them. In a split view, this closes only tabs of the same side. Drag a tab to
move it, or press Ctrl+Shift+PageUp or Ctrl+Shift+PageDown.

To see two variables at once, drag a tab to the right or bottom edge of the other tabs, or
right-click it and choose **Split right** or **Split down**. Both sides update after every
command. Drag tabs from one side to the other, and the line between them to resize. A side
closes with its last tab.

Click the top left corner of a grid to select all its cells, and press Ctrl+C to copy them.

An array with keys has **Array** and **Table** buttons on its tab to switch between its two
views.

When a program stops at an `@infiltrate` of
[Infiltrator.jl](https://github.com/JuliaDebug/Infiltrator.jl), the list shows the local
variables there. **Main** and **Locals** above the list switch between the two.
The same works in the debugger of VS Code, if you run `variable_explorer()` in the debug console
while the program is paused.

In a cell of a [Pluto](https://plutojl.org) notebook, `variable_explorer()` lists the notebook's
variables, and updates when cells have run. They can't be edited. `variable_explorer(Main)`
lists the variables in `Main` of the notebook's process instead.

`close_variable_explorer()` closes the window and stops tracking. Running
`variable_explorer()` again brings the window back if you closed it.
`variable_explorer(browser = true)` opens the explorer in your web browser instead of a
window, and `variable_explorer(MyModule)` shows the variables of another module.
`variable_explorer(browser = true, port = 8080)` uses port 8080 instead of any free one.

### Plots and images

```julia
using Plots
p = plot([1, 2, 3], [1, 4, 9])
```

Double-click `p` to see the plot. It is drawn again after every command, so `plot!` and other
changes show up. **Fields** on the tab shows what is inside `p`, and **Image** goes back.

- **Plots:** anything that can be shown as PNG or SVG is drawn, by the package it comes from. For
  Makie.jl, load a backend that draws PNG, such as CairoMakie.jl. Drawing a figure of Plots.jl with
  its GR backend opens no window, and doesn't change one that is already open.
- **Images:** a matrix of colors, such as `load("photo.png")` of
  [Images.jl](https://github.com/JuliaImages/Images.jl) returns, is shown with one pixel for each
  element. A matrix of numbers is shown as a grid: wrap it, as in `Gray.(x)`, to see it as an image.
- Click the picture to switch between fitting the tab and its actual size. Images longer than 2,048
  pixels on a side are drawn with fewer pixels.
- **Copy** puts the picture on the clipboard, and **Export image…** saves all of it as PNG, or as SVG
  if the package draws only that.

The REPL waits while a plot is drawn. That is short, except for the first plot of a session.

### Sparse arrays, categories and units

- **Sparse arrays** have **Array** and **Stored values** buttons on their tab. The second lists the
  row, column and value of each value stored, and is what a big, mostly empty array opens with.
  **Summary** also draws where in the matrix they are.
- **Categories** of [CategoricalArrays.jl](https://github.com/JuliaData/CategoricalArrays.jl) sort in
  the order of their levels, which **Summary** lists. To edit one, pick a level.
- **Numbers with a unit** of [Unitful.jl](https://github.com/JuliaPhysics/Unitful.jl) are shown as plain
  numbers, with the unit in the header, if a column has a single unit. They sort, filter and plot
  as numbers. Type a new value with or without its unit. Copies and exports keep the unit.

### Offset and infinite arrays

- **Other indices:** arrays whose indices don't start at 1, such as those of
  [OffsetArrays.jl](https://github.com/JuliaArrays/OffsetArrays.jl) or your own types with the ranges
  of CustomUnitRanges.jl, have their own indices as row and column numbers. The tab says what they are.
- **No end:** of an array of [InfiniteArrays.jl](https://github.com/JuliaArrays/InfiniteArrays.jl),
  the tab shows the first 10,000 elements, or 1,000 each way if two dimensions are infinite and 100 if
  more are. Summaries, copies and exports cover the same part. **Copy as Julia** gives
  the whole array if it has a short form, such as `1:∞`.

### Statistics and quick plots

Click **Summary** on the tab of a vector, matrix or table, or right-click a column and
choose **Summary and plots**. A panel beside the grid shows the column's statistics and:

- for numbers, a histogram and a line of the values in row order;
- for dates, a histogram;
- for anything else, the most common values.

Click another column to see its summary. Only rows that pass the tab's filters count, and
the panel updates after every command. Columns of more than 10 million rows are estimated
from evenly spaced rows.

### Pivot tables

Click **Pivot** on the tab of a table, or right-click it in the variable list and choose
**Pivot table**. A new tab opens with the table's fields on the right. Tick a field, or
drag it to an area:

| Area | What it does |
| --- | --- |
| Filters | Includes only the rows with the items you tick |
| Columns | One column for each item |
| Rows | One row for each item. With more than one field, the later ones are grouped inside the earlier ones |
| Values | What to calculate for each cell. Without values, rows are counted |

Click a field in an area to change it:

- Values can be a sum, count, distinct count, mean, median, minimum, maximum or standard
  deviation, shown as such or as a percentage of the row, column or grand total. Missing
  values are left out.
- Dates can be grouped by year, quarter, month, day, hour, weekday or month of the year, and
  numbers into bins of equal width. The same field can be used more than once, such as a
  date by year in Columns and by month of the year in Rows.

Click a column header to sort: groups stay together, and are ordered by their totals.
Double-click a cell to see the rows of the table behind it in a new tab. Pivot tables
update after every command, are copied and exported like any table, and are never written
to your variables. **Copy as Julia** gives the result as columns, to use in the REPL; turn
off the totals first if you don't want rows for them. The layout is kept until you close the
window. Filters set on the table's own tab don't apply to its pivot table.

### Formatting numbers

Right-click the header of a number column, or one of its cells, to pick how its numbers
are shown. A vector or matrix has one format for all its columns.

| Format | 1234567 is shown as | Units |
| --- | --- | --- |
| Commas | 1,234,567 | |
| Metric | 1.235M | k, M, G, T, … and m, μ, n, p for small numbers |
| Binary | 1.177Mi | Ki, Mi, Gi, Ti, … |
| Finance | 1.235m | k, m, b, t |

Metric, Binary and Finance round to 4 significant digits, and Commas rounds numbers of
1,000 or more to 2 decimals. Only the display changes: hover over a cell to see its full
value, which is also what sorting, filtering, editing, copying and exporting use. A
format lasts until you close the tab.

### Saving and loading variables

**Save…** above the list saves all the variables listed to a
[JLD2](https://github.com/JuliaIO/JLD2.jl) file, also those that the filter box hides. To save
only one, right-click it and choose **Save as JLD2…**. While a debugger has stopped the
program, **Save…** under **Locals** saves the local variables.

**Load…** sets the variables of a JLD2 file in the module shown, and asks first if that
replaces some that exist. Files written with JLD2 itself, such as by `jldsave`, can be loaded
too; a group in the file becomes a dictionary.

- Tasks, locks, open files and pointers can't be saved, and constants can't be replaced. The
  window lists what it left out.
- Packages that define the types of the variables, such as DataFrames, are loaded with the file
  if the current environment has them, also as dependencies of others. You still need
  `using DataFrames` to work with them. To see a Makie figure as a picture, you may also need to
  load a backend, such as with `using CairoMakie`; the window says so after loading.
- JLD2 makes up a type, shown as `Reconstruct@…`, for a value whose own type it can't find. Add
  the missing package, or define the type, and click **Fix types**, which appears beside
  **Load…**. It reads only those variables from the file again, so changes made inside them are
  lost. Variables that you have set to something else stay as they are.
- GPU and distributed arrays are saved as an ordinary `Array`.
- Load only files you trust.
- `variable_explorer(readonly = true)` turns loading off.

### Keeping the window responsive

Julia starts with one interactive thread, which the REPL and the explorer share, so the
window pauses while a long command runs. Start Julia with a second interactive thread to
keep it responsive:

```
julia --threads=auto,2
```

Values are never read while a command is changing them, so tabs and rows that aren't
loaded yet appear when the command finishes.

### Finding out what went wrong

`variable_explorer(debug = true)` also writes errors and warnings to a log file, and prints its path,
in the folder `logs/VariableExplorer` of your Julia depot (`~/.julia`).
`variable_explorer(debug = "my/logs")` uses the folder `my/logs` instead, and makes it if needed. The log has:

- errors of the explorer with their stack traces, also those that it handles, such as a variable that
  can't be loaded or a value whose methods throw;
- warnings of packages that work for the explorer, such as JLD2;
- errors in the window, and the messages it showed.

What Electron itself prints goes to a second file beside it, whose name ends in `_electron.log`. What Julia
prints when it crashes, or warns of a stack overflow, appears only in the terminal.

The log can hold names and values of your variables, so read it before you share it. Files are never deleted.

## Supporting your own types

Functions such as `VariableExplorer.preview` and `VariableExplorer.viewkind` say how a type is
shown. Add a method to change it, in the REPL or in an extension of your package:

```julia
VariableExplorer.viewkind(x::MyType) = :table          # :text, :grid, :table or :tree
VariableExplorer.preview(x::MyType) = "MyType with $(length(x.items)) items"
VariableExplorer.showvariable(name::Symbol, x::MyType) = false   # hide it
```

By default functions, modules and types are hidden. [Supporting your own types](extending.md)
lists all the functions, for arrays with names or units, sparse arrays, slow arrays
and more, and shows how to set up the extension.

## GPU, distributed and disk arrays

The elements of a `CuArray` or a `DArray` live on a GPU or in other processes, and those of a
Zarr array in a file, where reading them one by one is very slow. The explorer copies whole
blocks instead: the rows on screen for a grid, and whole columns to sort, filter or summarize.
This also works inside views, slices and transposes.

- **GPU:** the arrays of CUDA.jl, AMDGPU.jl, Metal.jl and oneAPI.jl. Their cells can be edited.
- **Other processes:** those of DistributedArrays.jl, read-only.
- **Files:** datasets of an open HDF5.jl file, and arrays that use
  [DiskArrays.jl](https://github.com/JuliaIO/DiskArrays.jl), such as those of Zarr.jl and
  NCDatasets.jl. They are read-only, so the window never changes a file. What needs more than
  256 MiB of one at once, such as sorting it or saving it as JLD2, is refused.

**Copy as Julia** gives code for an ordinary `Array`.

## How it works

- **Tracking:** a REPL hook marks the start of each command; when the REPL is idle again,
  the explorer compares `Main` with what it saw before. A check every 0.5 seconds catches
  variables set in other ways, such as by `@async` tasks.
- **Window:** an [Electron.jl](https://github.com/davidanthoff/Electron.jl) window shows a
  page served from Julia. The grids use the free, MIT-licensed edition of
  [AG Grid](https://www.ag-grid.com/), bundled so it works offline.
- **Security:** the server listens on 127.0.0.1 only and every request needs a random
  token, so other web pages and other users of the machine can't read your variables.

Each message about a variable carries its version number, and an edit of a cell carries
the value the window showed, so an edit is refused rather than applied to a value the
window hasn't shown.

Requires Julia 1.12 or later.

## Reference

```@index
```

```@autodocs
Modules = [VariableExplorer]
```
