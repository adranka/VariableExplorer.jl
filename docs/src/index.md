```@meta
CurrentModule = VariableExplorer
```

# VariableExplorer.jl

A variable explorer for the Julia REPL, in the style of Matlab and Spyder. It opens a window that lists your
variables with their type, size and a preview, and updates after every command.
Click a variable to see all of it, or double-click it to keep its tab open.

```@raw html
<video controls muted playsinline preload="metadata" style="width: 100%" src="https://adranka.github.io/VariableExplorerMedia/intro.mp4">
  <a href="https://adranka.github.io/VariableExplorerMedia/intro.mp4">Watch the intro video</a>
</video>
```

Here's a few more videos which showcase some more features:
- [Arrays](https://adranka.github.io/VariableExplorerMedia/arrays.mp4): editing, summaries, number formats, slices, and special array types
- [Tables](https://adranka.github.io/VariableExplorerMedia/tables.mp4): sorting, filtering, number formats and pivot tables
- [Lots of other data types](https://adranka.github.io/VariableExplorerMedia/more_types.mp4): images, plots, keyed arrays, regressions, ODE solutions, JuMP models and more
- [Debugging](https://adranka.github.io/VariableExplorerMedia/debugging.mp4): local variables with Infiltrator.jl
- [Saving and loading](https://adranka.github.io/VariableExplorerMedia/sessions.mp4): pick up where you left off in a new session
- [Changing the layout](https://adranka.github.io/VariableExplorerMedia/layouts.mp4): move the list of variables, and arrange tabs and panes

## Installation

VariableExplorer isn't in Julia's General registry yet, so install it from GitHub:

```julia
using Pkg
Pkg.add(url = "https://github.com/adranka/VariableExplorer.jl")
```

Requires Julia 1.12 or later.

## Usage

!!! tip "Running Asynchronously"
    If the REPL is busy (e.g. running some heavy computation), the variable explorer
    will be frozen until it's complete. To make it run asynchronously, have julia
    start with at least two [interactive threads](https://docs.julialang.org/en/v1/manual/multi-threading/#Starting-Julia-with-multiple-threads): `julia --threads=auto,2`

```julia
using VariableExplorer
variable_explorer()
```

Optionally you can pass in any module as the first argument. By default `Main` is passed in
(see the [caveat for Pluto](@ref "Minor Caveats")).

There's also a few keyword arguments you can pass into `variable_explorer`:
- `browser = false` - If set to `true` it will open a browser instead of an Electron app.
- `host = "127.0.0.1"` - The address to listen on. By default only your own computer can connect. See [Using another device](@ref "Using another device") to change that.
- `port = 0` - Defaults to a free port the system picks or on `port` if given. Errors if another program is using that port.
- `readonly = false` - If set to `true` the variables will not be editable in the variable explorer.
- `poll_interval = 0.5` - How often in seconds the explorer checks for variable changes that didn't come from the REPL.
- `debug = false` - If set to `true` will print debug messages to a log file. You can also set this variable to a path and debug messages will be printed there.

The list updates by itself after every REPL command. If a background task changed something inside a
variable, press the refresh button at the top of the list or call `refresh_explorer()`. The task can call it too, when it's
done. Hover over the button, or go to it with Tab, to see when the variables were last refreshed.

You can programmatically close the variable explorer by calling `close_variable_explorer()`

If running in the browser, you can call `VariableExplorer.explorer_url()` to get the URL of
the explorer.

### Using another device

To see your variables on another device in the same network, like a tablet, listen on all addresses of your
computer:

```julia
variable_explorer(host = "0.0.0.0", port = 8080, readonly = true)
VariableExplorer.explorer_url()    # open this on the other device
```

- Anyone who has the URL can see your variables. Without `readonly = true` they can also change them and load files into your session, which can run code.
- The connection isn't encrypted, so only do this on a network you trust. On any other, leave `host` as it is and use an SSH tunnel (`ssh -L 8080:127.0.0.1:8080 yourcomputer`), then open the URL on the other device.
- The URL changes each time the explorer starts, as it has a new access token.
- If the page doesn't load, your firewall may be blocking the port. If your computer is on several networks, the URL may have the address of the wrong one.
- Images can't be copied to the clipboard on the other device, but they can be exported.

### Viewing and Editing Variables

Click on any variable in the list to view it. This opens a temporary tab, with its name in italics, and the
next variable you click takes its place. To keep a tab open, double click the variable or the tab, or right click
the tab and choose **Keep open**. Editing the variable or moving its tab to another pane keeps it too.

Depending on the variable type, it could be editable as well. With arrays for example, one
can edit each element individually.

Best to start playing around in the interface, but here's a summary of what you could do:

When you right click on the variable in the list, you can decide to:
- Open the variable,
- Copy the name of the variable,
- Copy the variable to clipboard,
- Copy the variable as valid Julia code,
- Export to a file (CSV for arrays and tables, an image for plots, text for the rest),
- Save the variable to a JLD2 file,
- Duplicate it under a new name,
- Rename it,
- Or delete it

There are three ways to duplicate a variable, e.g. `x` as `y`:
- **Alias** (`y = x`) is another name for the same object, so a change inside one, such as `y[1] = 0`, shows in both.
- **Shallow copy** (`y = copy(x)`) copies the outer object. What is inside it is still shared, such as the inner arrays of a
  vector of vectors. Some types, e.g. most structs, have no method for `copy`.
- **Deep copy** (`y = deepcopy(x)`) copies everything inside too. Values with an open file, a timer or a task inside can't be
  copied this way.

Numbers, strings and other values in which nothing can change don't need a copy, so you are only asked for the name.

Renaming a variable doesn't copy it: the new name is for the same object, and the old one is then undefined. A `const` stays a
constant, and a declared type stays too. Open tabs of the variable follow it. Functions that use the old name aren't changed, so they
throw an `UndefVarError`. A name that is already used is refused, so delete that variable first. A docstring of the variable itself is
left behind.

Deleting a variable can't be undone, so you are asked to confirm it. Its name is then undefined, as if it had never been
set, and can be used for anything, also if it was a `const` or had a declared type. Some things to know:
- Functions that use the variable throw an `UndefVarError` until you set it again. Code that is already running may go on with the
  old value.
- Views of it, and other variables that share its data, keep working. Its memory is only freed once none of them are left, nor
  `ans` if that is the same value, and even a small view keeps the whole array. The memory of a `const` is only freed when Julia
  restarts.
- If the variable hid a name that a package exports, that name doesn't come back by itself. Get it with e.g. `using Statistics: mean`.
- This uses `Base.delete_binding`, which isn't a public function of Julia yet, so it may change in a later version.

To select several variables, Ctrl+click each one (Cmd+click on macOS), or Shift+click to select all from the last one you
clicked. This doesn't open them. Then right click one of them to copy their names, save them to one JLD2 file or delete
them. Variables that the filter hides are left out. The same can be done [with the keyboard](@ref Keyboard).

When right clicking the variable tabs, you'll be able to:
- keep it open, if it's temporary,
- make a new variable from it, if it shows a part of an array or table, such as a selection that you opened in a new tab. The tab
  then shows that variable,
- close it,
- close all,
- close all to the left (or right)
- put it in split view (either horizontally or vertically, nothing more fancy)

When right clicking on the _actual_ variable it depends on the type:
- For most primitives, nothing to do, it just displays
- For most collections, right clicking elements will let you see the same options
- For arrays and tables, you can also open the cell, its row or its column in a new tab, copy just
  that part, change how numbers are displayed, or see a summary with plots of the column
- If you select several cells first (drag, or Shift+click), you can open just those in a new tab, or fill or clear
  all of them
- **New variable from…** makes a variable from the selected cells, a cell, a row, a column, all rows that the sorting and filters
  of a table leave, or a `BitVector` that says which rows match the filters, to use as `df[mask, :]`

A new variable has the type that indexing in Julia gives: a column of a `DataFrame` is the vector it is stored as, several
columns are a `DataFrame`, and a part of a `Matrix` is a `Matrix`, or a `Vector` if you prefer that for a single row or column. A
table of a type that can't be made from columns gives a `NamedTuple` of vectors. Once made, it is a variable like any other.
You can choose how it is made, as far as that makes a difference:
- **Alias** (`y = df.a`), for a whole column or the value of a cell, is the same object.
- **View** (`y = view(df.a, 1:3)`) shares memory with the original, so a change inside one shows in both. Its type is another one,
  such as a `SubArray` or `SubDataFrame`.
- **Shallow copy** (`y = df.a[1:3]`) and **deep copy** are as above.

Click **Docs** to see what a variable is: its own docstring if it has one, and below it that of its type, as
`?` in the REPL would show it. If the type has no docstring, you'll see its fields and supertypes instead.

The list of variables can be on the left, right, top or bottom. To move it, click the button in its top right
corner, or right click the divider next to it. Drag the divider to resize the list, or double click it to
reset the size. The window remembers this the next time you open it.

The window is light or dark as your system is. To always have a light or a dark theme, click the button next to
that one. This is remembered too.

To move or resize a column, drag its header or the edge of it, or right click it and choose
**Move or resize…**

Everything can also be done with the [keyboard](accessibility.md).

To edit, double click a cell (or just start typing on it) and press Enter. Edits can't be undone. For a
variable with a single value, like a number or a string, click **Edit** in its tab instead. For a field of a
mutable struct or a value of a dictionary, right click it and choose **Edit value**, or press F2.

To change many cells at once:
- **Paste** (Ctrl+V) puts a block of cells, copied from here or from a spreadsheet, into the array or table. It starts at
  the focused cell, or the first selected one. If you copied a single value, it goes into all the selected cells.
- **Fill** in the right click menu sets all the selected cells to one value.
- **Clear** (Delete) sets them to `missing`, or to `nothing` or an empty string if the type only allows those.
  Empty cells that you paste do the same.

You'll be asked to confirm before you paste or clear more than one cell, as it can't be undone. All the values are
checked first. If one doesn't fit, or the block goes past the last row or column, you'll get a
message and nothing is changed. If the table is sorted or filtered, only the rows you see are changed.

To rename a column of a `DataFrame`, right click its header and choose **Rename column…** It keeps its sorting, filters and
number format. As with `rename!`, code that uses the old name stops working, and so do tabs you opened from just that column.
Most other tables don't have this, since the names are part of their type (e.g. a `NamedTuple` of vectors).

A few things to know about editing:
- Cells are changed in place, so anything else that uses the same array will see the change.
- What you type is read as a plain value (`2.5`, `missing`, `:name`), it's never run as code. This also means that values which are copied as code, like the colors of an image (`RGB{Float64}(0.0, 0.0, 0.5)`), can't be pasted.
- In a column that can hold any value (`Any`), a number keeps its type if the new value fits it. If not, it gets the type of what you typed.
- The type of the array stays the same, so you can't put `2.5` in a `Vector{Int}`. The same goes for a variable with a declared type, like `x::Int`.
- Fields are set like `x.field = value` does. If the type defines its own `setproperty!`, that is what runs, so it can refuse a value or change other fields too.
- Only fields and dictionary entries with a single value can be edited, like numbers, strings, dates and enums. `const` fields can't be, nor those of structs in a set.
- Some other things can't be edited either, such as constants, ranges and other read-only arrays, strings of more than 5 million characters, fields of immutable structs and of Julia's own objects (e.g. a `Channel`), keys of dictionaries, and values of dictionaries that are read-only (e.g. `Base.ImmutableDict`) or in a set. An array inside any of these can still be opened and edited.
- Cells opened from a selection can be edited like the original, unless the table was sorted or filtered.

#### Styled Strings

[Styled strings](https://docs.julialang.org/en/v1/stdlib/StyledStrings/) have a much richer editor. In addition to changing
the text, one can also change the styles. Click **Edit** in the tab of a styled string, and then **Font face** below 
the text. Highlight any piece of text and then change the styling however you like. If no text is selected, the styling
applies to the whole string.

#### Sorting and Filtering

Tables can also be sorted by clicking on a column header (Shift+click to sort by more than one), and
filtered using the row below the headers. Dates can be filtered by day: on, before, after or between
the days you pick. This only changes what you see, not the variable itself.

#### Going to a Row and Column

Click **Go to…** in the tab of an array or table, or press Ctrl+G, and type a row, a column or both. If you leave one
empty, it stays as it is. You can type:
- The number of a row or column. For an array with other indices, such as an `OffsetArray`, these are its own indices.
- The name of a column of a table.
- A key, if the array has them (e.g. a `KeyedArray`), as it is shown in the header. If the keys are themselves numbers, only keys
  work, so that `3` never means the third row when you expect the key `3`.

If a name or key isn't found as typed, upper and lower case are ignored. In a sorted or filtered table, the row is the one with that
number in the **Row** column, wherever it is now. For an array with more than 2 dimensions it goes to a cell of the slice you see.

#### Heatmaps

Click **Heatmap** in the tab of an array or table to color its numbers by their value, and choose what each number is
compared with:
- **Whole matrix** (or table, or vector),
- **Each row** or **Each column**. For a table, each column is usually best, as they tend to hold different things,
- For an array with more than 2 dimensions, **Whole slice** is just the slice you see, and **Whole array, all slices** gives a
  number the same color in every slice.

If a table is filtered, only the rows that you see count. `missing`, `nothing` and `NaN` have no color. Infinite values have that
of the highest or lowest number, and don't change the scale.

With **Colors…** in the same menu you can choose between one hue, two hues, or up to three colors of your own. By
default, it's two hues if there are both negative and positive numbers, and one otherwise. For one hue and for two you can also pick
a [colormap of Colors.jl](https://juliagraphics.github.io/Colors.jl/stable/colormapsandcolorscales/#Predefined-sequential-and-diverging-colormaps),
such as `Greens` or `RdBu`, or `RdGn` from red to green, and **Invert** it. Red and green are hard to tell apart for people who are
color-blind, so `RdBu` is a better choice for what you share. Two hues
meet at zero, so that equally strong colors are equally far from it. Untick **The middle is zero** to spread them from the lowest to the
highest number instead. The colors are the same for all
tabs, and the window remembers them. The text is black or white, whichever is easier to read on the color.

A heatmap is off until you turn it on for a tab. Julia has to read all the numbers for it, so above 10 million cells
you'll be asked first.

Pivot tables can have a heatmap too. Totals and subtotals have no color and don't count, as they would be far from the other numbers.
If there are several values, such as a sum and a count, each has a scale of its own.

#### Pivot Tables

If you've used pivot tables in Excel, these work much the same way. Open a table and click
**Pivot**, or right click the table in the list and choose **Pivot table**. It opens in a new tab,
with the columns of your table listed as fields on the right. Drag the fields into these areas:

- **Rows** - One row for each distinct value of the field
- **Columns** - Same, but going across the top
- **Values** - What to calculate, such as a sum, mean or count. If left empty, it counts the rows
- **Filters** - Which rows of the original table to include

For example, to get the revenue of each region by quarter, put `region` in Rows, `date` in Columns
and `revenue` in Values. Then click on `date` and choose **Quarter**.

Clicking on a field that's in one of the areas shows its options:
- Values can also be shown as a percentage of the row, column or total.
- Dates can be grouped by year, quarter, month and so on, and numbers into bins.

Double click any cell to see the rows behind it. The pivot table updates when your data does, and it
never changes your variables. To use the result in Julia, click **Copy as Julia** and paste it in
the REPL.


### Saving and Loading

The variable explorer allows one to save and load Julia variables. This is done with
[JLD2](https://github.com/JuliaIO/JLD2.jl) and comes with all the caveats associated with it.

- **Save…** above the list saves all the variables. To save just one, right click it and choose
  **Save as JLD2…** To save some of them, select them first with Ctrl+click or Shift+click, and then right click one of them.
- **Load…** loads a file into the module being shown. It will ask before replacing any variables.

A few things to be aware of:
- Not everything can be saved, such as tasks, locks and closures, or a channel that a task is waiting for. You'll get a message with what was left out. 
- Files, streams, processes and timers work only in the Julia session that made them. A variable with one inside is saved, with a warning, and it is closed when you load it.
- GPU and distributed arrays are saved as a regular `Array`.
- If the variables need a package (e.g. DataFrames), it gets loaded as well, as long as it's in your
  environment. You still need to call `using DataFrames` to work with it in the REPL.
- If a type can't be found, it will show up as `Reconstruct@…`. Add the missing package or define the
  type, then click **Fix types**.
- Only load files you trust.

### Supported Types

| Type | How it's shown |
| --- | --- |
| Numbers, strings, dates, etc. | The value itself |
| Styled strings (`styled"{bold:text}"`) | The text with its colors, font styles and links, the raw text without them, or a table of the styles and the text each covers. In the list and in cells, only the text |
| Vectors and matrices | A grid. With 3 or more dimensions, you pick which slice to see |
| DataFrames and any other [Tables.jl](https://github.com/JuliaData/Tables.jl) table | A table you can sort, filter and pivot |
| Tables that can only be read row by row, such as database cursors | Their fields. **Read rows** opens the rows as a table, but may use them up |
| Generators, `zip`, `skipmissing` and other lazy iterators | Their fields. **Read elements** opens the elements as a grid or table, but runs the code that makes them and may use them up. It stops after 100,000 elements or about 5 seconds; press it again to read them anew, or the next ones if the iterator can be read only once. One with a channel inside isn't read, as that would take out its items |
| Structs, dictionaries, sets and tuples | A tree. Double click an entry to open it in its own tab |
| Structs with their own properties (a `propertynames` method) | Their fields. **Properties** opens a table of what `x.name` gives for each property. This runs the code of the type, so it's done only when you open it, and stops after about 5 seconds. Read-only |
| Functions that hold data, such as closures | A tree of the captured variables or fields. Other functions aren't listed |
| Channels | The items waiting in it, which stay there, and a table of its state, capacity and waiting tasks. Read-only |
| Plots (Plots.jl, Makie.jl and others that can draw a PNG or SVG) | The plot, or its fields |
| Images (matrices of colors from Colors.jl) | The image, or its colors |
| Regressions (GLM.jl, MixedModels.jl, FixedEffectModels.jl and others that use StatsAPI.jl) | Tables of the coefficients, the fit and the residuals |
| Graphs (Graphs.jl) | Tables of the edges and vertices, or the adjacency matrix |
| Observables (Observables.jl, also as part of Makie.jl) | The value it holds, and tables of its listeners and of the observables it is computed from. Read-only |
| Distributions (Distributions.jl) | A plot of the density, or tables of statistics and quantiles |
| Benchmarks (BenchmarkTools.jl) | Tables of the statistics and samples, and a plot of the distribution of the times |
| Optimization models (JuMP.jl) | Tables of the solution, variables and constraints |
| Differential equations, nonlinear problems and optimizations (OrdinaryDiffEq.jl, NonlinearSolve.jl, Optimization.jl and others that use SciMLBase.jl) | Tables of the solution, parameters and statistics, with the names of a ModelingToolkit.jl system, and a plot over time. An ensemble is a table of its trajectories |
| Queues, stacks, linked lists and heaps (DataStructures.jl) | A list of what is inside, in the order it would be taken out |
| Counters and sorted multi-dictionaries (DataStructures.jl) | A table of the keys and their counts or values |
| Dictionaries and indices (Dictionaries.jl) | A tree, like other dictionaries and sets. If the values are named tuples, also a table |

Some array types also get special treatment:

| Package | What's different |
| --- | --- |
| AxisKeys.jl, DimensionalData.jl, NamedArrays.jl, AxisArrays.jl | The keys are used as row and column headers |
| ComponentArrays.jl, LabelledArrays.jl | The name of each element is its header, such as `layer.weight[2,1]` |
| JuMP.jl containers | The same for a `DenseAxisArray`. A `SparseAxisArray` is a table of its keys and values |
| SparseArrays | Can show just the stored values. **Summary** plots where they are |
| Matrices of `Bool` | **Summary** plots where they are `true` |
| CategoricalArrays.jl | Sorted by level, and edited by picking a level |
| Arrays of an `Enum` | Also edited by picking a value |
| Unitful.jl | The unit goes in the header, so the values act like regular numbers |
| OffsetArrays.jl | Shows the actual indices |
| InfiniteArrays.jl | Shows the first part of it |
| CUDA.jl, AMDGPU.jl, Metal.jl, oneAPI.jl | Read in blocks, so it isn't slow |
| DistributedArrays.jl, HDF5.jl, DiskArrays.jl (e.g. Zarr.jl) | Also read in blocks, but read-only |

The best way to see them all is to run `demo/supported_types_demo.jl`. If your own type isn't shown the
way you'd like, see [Custom views for custom types](extending.md).

### Debuggers

One should be able to run the variable explorer when debugging - either through VS Code (in the debug console) or when using Infiltrator.jl, with the local variables available at the debug point.

### Minor Caveats
- When opened in Pluto.jl, it _does not_ run in Main, instead it runs in the latest workspace that Pluto created. To see Main, call `variable_explorer(Main)`.
- Also when opened in Pluto, variables are read-only as Pluto won't be able to track those variables.
- Makie figures don't remember their backend. If you load one from a file, you may need to load a backend yourself, such as `using CairoMakie`.
- Values aren't read while a command is running, even with two interactive threads. Anything that isn't loaded yet will show up once it's done.
- While a program waits for input in the REPL (e.g. a `REPL.TerminalMenus` menu or `readline()`), you can open variables but not edit them. Only variables of the module are listed, not the local variables of the program.
- If a type takes long to show, its preview is left out of the list. The value still loads when you open it.
- A tab that takes long to load, such as a plot or a big sorted table, isn't loaded again after each command, as the REPL would have to wait for it. It then says that it may be out of date, and has a **Refresh** button. It still loads by itself if its variable gets another value.
- The list calls the `show` method of your types after each command. What it logs, such as a warning, isn't shown, but what it prints directly (e.g. with `println`) appears in the REPL. So does Julia's warning about a stack overflow, if the method calls itself endlessly. Adding a [`preview`](@ref VariableExplorer.preview) method for the type avoids both.
- `@time` and `@allocated` also count what the explorer allocates while your command runs, a few dozen small allocations or so. To measure exactly, use BenchmarkTools.jl or call `close_variable_explorer()` first.
- With two interactive threads, the REPL still waits while a value is being read (e.g. when exporting a large table).
- If a background task changes something _inside_ a variable (e.g. `v[1] = 99`), it will only show up after the next REPL command, or when you [refresh](@ref refresh_explorer).
- The value of an observable can't be edited, as setting it would run its listeners. A new value (`x[] = 5`) shows up by itself, also from a background task, but a change inside it (`x[][1] = 5`) doesn't.
- Changing `poll_interval` while the explorer is running does nothing. Call `close_variable_explorer()` first.
- A `BigInt` or `BigFloat` with more than 100,000 digits is shown as its length, such as `<BigInt, about 9.5 million digits>` (10,000 in the list, in cells and inside other values). Copying it still gives all of them.
- For very large data, summaries of more than 10 million rows are estimated, and more than 5 million cells can't be copied (export them instead).
- For arrays stored on disk, anything that needs to read more than 256 MiB at once (e.g. sorting or a heatmap) is refused.
- `VariableExplorer.explorer_url()` has an access token in it, so only share it with someone who may see your variables.