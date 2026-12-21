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
| DataFrames and other [Tables.jl](https://github.com/JuliaData/Tables.jl) tables | A table with column names and types |
| Structs, dictionaries, sets, tuples, named tuples | A tree of fields, entries or elements. Double-click an entry to open it in its own tab. More than 1,000 entries are shown in pages |
| Anything else | Its printed value |

A named tuple or dictionary of vectors is shown as a table if the vectors have the same
length, and as a tree otherwise.

Open tabs refresh after each command, so in-place edits such as `v[1] = 99` show up too.
Press Ctrl+W to close a tab.

`close_variable_explorer()` closes the window and stops tracking. Running
`variable_explorer()` again brings the window back if you closed it.
`variable_explorer(browser = true)` opens the explorer in your web browser instead of a
window, and `variable_explorer(MyModule)` shows the variables of another module.

### Statistics and quick plots

Click **Summary** on the tab of a vector, matrix or table, or right-click a column and
choose **Summary and plots**. A panel beside the grid shows the column's statistics and:

- for numbers, a histogram and a line of the values in row order;
- for dates, a histogram;
- for anything else, the most common values.

Click another column to see its summary. Only rows that pass the tab's filters count, and
the panel updates after every command. Columns of more than 10 million rows are estimated
from evenly spaced rows.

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

### Keeping the window responsive

Julia starts with one interactive thread, which the REPL and the explorer share, so the
window pauses while a long command runs. Start Julia with a second interactive thread to
keep it responsive:

```
julia --threads=auto,2
```

Values are never read while a command is changing them, so tabs and rows that aren't
loaded yet appear when the command finishes.

## Changing how a type is shown

Add methods for your own types:

```julia
VariableExplorer.viewkind(x::MyType) = :table          # :text, :grid, :table or :tree
VariableExplorer.preview(x::MyType) = "MyType with $(length(x.items)) items"
VariableExplorer.sizestring(x::MyType) = string(length(x.items))
VariableExplorer.showvariable(name::Symbol, x::MyType) = false   # hide it
```

By default functions, modules and types are hidden.

## GPU and distributed arrays

The elements of a `CuArray` or a `DArray` live on a GPU or in other processes, where
reading them one by one is very slow. The explorer copies whole blocks instead: the rows
on screen for a grid, and whole columns to sort, filter or summarize. It knows the arrays
of CUDA.jl, AMDGPU.jl, Metal.jl, oneAPI.jl and DistributedArrays.jl, also inside views,
slices and transposes. Cells of GPU arrays can be edited; those of a `DArray` can't. **Copy
as Julia** gives code for an ordinary `Array`.

For another array type that is slow to read by element, add:

```julia
VariableExplorer.isremote(::MyArray) = true   # read as Array(x[ranges...])
```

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
