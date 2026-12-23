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
| Arrays with 3 or more dimensions | A grid of one slice. Pick the dimensions to use as rows and columns, and the index in each of the others |
| Arrays with axis keys or named dimensions ([AxisKeys.jl](https://github.com/mcabbott/AxisKeys.jl)) | A grid with the keys as row and column headers, or a table with one row for each element |
| DataFrames and other [Tables.jl](https://github.com/JuliaData/Tables.jl) tables | A table with column names and types, which you can sort and filter |
| Plots of [Plots.jl](https://github.com/JuliaPlots/Plots.jl), [Makie.jl](https://github.com/MakieOrg/Makie.jl) and other packages | The plot, or a tree of its fields |
| Images: matrices of the colors of [Colors.jl](https://github.com/JuliaGraphics/Colors.jl) | The image, or a grid of its colors |
| Structs, dictionaries, sets, tuples, named tuples | A tree of fields, entries or elements. Double-click an entry to open it in its own tab. More than 1,000 entries are shown in pages |
| Anything else | Its printed value |

A named tuple or dictionary of vectors is shown as a table if the vectors have the same
length, and as a tree otherwise.

Right-click a cell of a vector, matrix or table and choose **Open cell in new tab** to see the
value in that cell in its own tab, such as the vector in `v = [1, 2, [3, 4, 5]]` as
`v[3]`, `M[2, 3]` for a matrix, or `df[19, :name]` for a table. **Open row in new tab** and **Open
column in new tab** do the same for `M[2, :]` or `df[:, :name]`; the row of a table is shown as a tree
of its values. These tabs can be copied and exported like any other. An edit in the tab of a column, or
of the row of a matrix, changes the matrix or table itself.

Open tabs refresh after each command, so in-place edits such as `v[1] = 99` show up too.
Press Ctrl+W to close a tab, or right-click it to close the others, those to its right or
left, or all of them. In a split view, this closes only tabs of the same side. Drag a tab to
move it, or press Ctrl+Shift+PageUp or Ctrl+Shift+PageDown.

To see two variables at once, drag a tab to the right or bottom edge of the other tabs, or
right-click it and choose **Split right** or **Split down**. Both sides update after every
command. Drag tabs from one side to the other, and the line between them to resize. A side
closes with its last tab.

To see all of these at once, run [demo/supported_types_demo.jl](demo/supported_types_demo.jl), which
makes a variable of each type and says what to try with it.

### Arrays with keys and named dimensions

A `KeyedArray` or `NamedDimsArray` opens as a grid like any other array, with its keys in
place of row and column numbers and the names of its dimensions in the corner. With 3 or
more dimensions, you pick the slice by key. Hover over a header to see the row or column
number. This needs AxisKeys.jl to be loaded.

Click **Table** on the tab to see it as a table instead, with a column of keys for each
dimension and one row for each element, which you can sort, filter and pivot. **Array** goes
back to the grid.

Values can be edited in the grid, not in the table. Copying or exporting the grid as cells
gives the values only; the table includes the keys, and **Copy as Julia** on the grid keeps
the keys and names.

### Sorting and filtering tables

Click a column header to sort a table, and Shift-click to sort by more columns. The row
under the headers filters: type text to match, or for a number column a value such as
`10`, or pick a comparison (greater than, in range, blank, …) from the filter button.
Julia sorts and filters every row, not only the ones on screen. The row numbers on the
left stay those of the original table, and the tab shows how many rows pass.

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

### Editing values

Double-click a cell of a vector, matrix or table, or start typing on it, then press
Enter. The cell is changed in place, so every other reference to the same array or
DataFrame sees the change. For a variable that holds a single value, such as a number,
string, symbol, character or date, click
**Edit** on its tab (or double-click the value); the variable is then rebound, as if you
had typed `x = …` in the REPL.

- What you type is read as a literal: `2.5`, `-1e3`, `1//2`, `missing`, `:name`, `'c'`.
  It is never evaluated, so the window can't run code. In a string column, text is
  stored as typed, without quotes.
- Dates, times, UUIDs, version numbers and other types with a `tryparse` method are typed
  as they are shown: `2024-01-31`, `2024-01-31T13:45:00`, `13:45:00`.
- A value keeps its column's type: `2` typed into a `Vector{Float64}` is stored as
  `2.0`, and `2.5` typed into a `Vector{Int}` is refused. A number variable keeps its
  type when the new value fits it, and otherwise takes the type of what you typed.
- **Undo** on the tab, or Ctrl+Z, takes back the tab's last cell edit, and pressing it
  again the ones before. It is refused if the cell changed or the variable was replaced
  after the edit. Edits of single variables, made with **Edit**, can't be undone.
- Edits are refused while a REPL command runs, and if the variable changed after the tab
  loaded it.
- Constants, ranges, values inside structs and dictionaries, and vectors of rows (such
  as a `Vector` of named tuples, whose rows are immutable) can't be edited.

`variable_explorer(readonly = true)` turns editing off.

### Debugging with Infiltrator.jl

When a program stops at an `@infiltrate` of
[Infiltrator.jl](https://github.com/JuliaDebug/Infiltrator.jl), the list switches to the
variables you can use there: the function's locals, what you define at the `infil>` prompt,
and the safehouse. It updates after every command. **Main** and **Locals** above the list
switch between the two, and tabs of local variables are marked *local*.

After `@continue`, the list goes back to `Main`, or shows the new values if the program stops
again, also in the tabs that are open. If you picked **Main**, it stays there.

Cells of local arrays and tables can be edited, which changes the array the program is using.
Local variables that hold a single value can't, because Infiltrator can't change them either.

### Debugging in VS Code

With the debugger of the Julia extension, wait until the program is paused and run
`variable_explorer()` in the debug console. **Locals** then lists the local variables of the
function it is paused in, and follows as you step or continue.

- The program must have loaded the package, with `using VariableExplorer`. In a function of
  another module, type `Main.variable_explorer()`.
- Open it from the debug console, not from the program: only there can it find the debugger. If
  the program opened it already, run it again in the console.
- The locals are those of the innermost function, whichever frame you pick in the call stack.
- The window closes when the program ends.

### Pluto notebooks

Run `variable_explorer()` in a cell of a [Pluto](https://plutojl.org) notebook to list the
notebook's variables. The window updates when cells have run. It is read-only, because Pluto
wouldn't run the cells that use a variable you changed there.

Run `variable_explorer(Main)` to see the variables in `Main` of the notebook's process instead,
and `variable_explorer()` to go back. `Main` holds what Pluto and packages put there, not the
variables of your cells.

### Copying and exporting

- **Copy** puts a whole value on the clipboard. Vectors, matrices and tables are copied
  as tab-separated text, so they paste into the cells of Excel, LibreOffice or Google
  Sheets; tables include a header row of column names. Other values are copied as text:
  strings as they are, anything else as the REPL prints it, in full.
- For an array with 3 or more dimensions, the buttons on its tab copy and export the
  slice shown. From the variable list, the whole array is copied or exported as text.
- **Copy as Julia** puts code that rebuilds the value on the clipboard, to paste into
  the REPL: `[1.0 2.0; 3.0 4.0]`, `(a = [1, 2], b = ["x", "y"])`. A DataFrame or other
  table that doesn't print as code is copied as its columns passed to its type, such as
  `DataFrame((a = [1, 2], b = ["x", "y"]))`. Values that don't print as code, such as a
  struct with a custom `show`, can't be copied this way.
- **Export** saves a value to a file: CSV for vectors, matrices and tables, text for
  anything else. The window asks where to save it, starting in Julia's working
  directory.

Drag over cells to select a block of them, as in a spreadsheet, or Shift+click or press
Shift and an arrow key to extend it. Drag over the row numbers to select whole rows, and
press Ctrl+A or click the top left corner of the grid to select everything. Ctrl+C copies the selected cells, without column names.
**Copy row** and **Copy column** in the right-click menu of a cell do so for all of its row or column,
as sorted and filtered.

Copy and Export are buttons on each tab, and in the right-click menu of a variable in the
list or of an entry in a tree. Ctrl+C on a selected variable copies it, Ctrl+Shift+C
copies it as Julia code, and Ctrl+C in a grid copies the selected cells. A sorted or filtered table is copied and exported as it is
shown. Numbers keep full precision, whatever the grid shows. Values of more than 5
million cells are too big to copy: export them instead.

`close_variable_explorer()` closes the window and stops tracking. Running
`variable_explorer()` again brings the window back if you closed it.
`variable_explorer(browser = true)` opens the explorer in your web browser instead of a
window, and `variable_explorer(MyModule)` shows the variables of another module.
`variable_explorer(browser = true, port = 8080)` uses port 8080 instead of any free one.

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

By default functions, modules and types are hidden. [Supporting your own types](https://adranka.github.io/VariableExplorer.jl/dev/extending/)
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
