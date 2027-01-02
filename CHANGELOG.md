# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- A block of cells copied from the window, Excel or another spreadsheet can be pasted into an array or table, from the focused cell on, with Ctrl+V or the right click menu. All values are checked first, so if one doesn't fit, or the block goes past the edge, nothing is changed. In a sorted or filtered table, it goes to the rows that are shown ([#59]).
- The selected cells can be filled with one value, from the right click menu or by pasting a single value, and cleared with Delete. Clearing sets them to `missing` if the type allows it, or else to `nothing` or an empty string ([#60]).
- A column of a `DataFrame` can be renamed from the right click menu of its header. It keeps its sorting, filters and number format. Many other tables can't, e.g. a `NamedTuple`, as the names are part of their type. For your own table type, add methods to `VariableExplorer.canrename` and `VariableExplorer.renamecolumn!` ([#64]).
- Several variables can be selected in the list, with Ctrl+click, Shift+click or the keyboard, to save just those to a JLD2 file or copy their names from the right click menu ([#53]).
- A variable can be duplicated under a new name, from its right click menu in the list: as an alias (`y = x`), a shallow copy (`copy`) or a deep copy (`deepcopy`) ([#56]).
- A variable can be renamed from its right click menu in the list. It stays the same object, and a `const` or a variable with a declared type stays one. Its open tabs follow it. Functions that use the old name aren't changed ([#55]).
- Variables can be deleted from the right click menu of the list, one or several selected ones, after a confirmation. The name is then undefined, also if it was a `const` or had a declared type ([#54]).
- A new variable can be made from a part of an array or table, with **New variable from…** in its right click menu: the selected cells, a cell, a row, a column, all rows that the sorting and filters leave, or a `BitVector` with the rows that match the filters. It has the type that indexing in Julia gives, e.g. a column of a `DataFrame` is a `Vector` and some of its rows are a `DataFrame`. You choose between a view, or an alias of a whole column, and a shallow or deep copy, where these differ. The right click menu of a tab with such a part, e.g. a selection opened in a new tab, has it too, and the tab then shows the new variable ([#69]).
- **Heatmap** in the tab of an array or table colors its numbers by their value, compared with the whole matrix, their row or their column, or with all slices of an array with more than 2 dimensions. The colors are one hue, two hues that meet at zero or halfway, or up to three of your own. For the first two there are the colormaps of Colors.jl to pick from, such as `Blues` and `RdBu`, and `RdGn` from red to green, which can be inverted. In a filtered table, only the rows shown count. In a pivot table, totals are left out. Above 10 million cells it asks first, as it may take long ([#70]).
- **Go to…** in the tab of an array or table, or Ctrl+G, jumps to a row and column that you type: their numbers, the indices of an `OffsetArray`, the name of a column, or the keys of a labelled array. It also finds columns on another page of a wide table, and rows of a sorted one ([#66]).
- Pasting or clearing more than one cell asks for confirmation first, as it can't be undone.

### Changed

- Complex numbers are sorted by their real part and then their imaginary part, instead of as text.

### Fixed

- The row numbers of a table stay in view when it is scrolled sideways, also after it was loaded again or another page of columns was shown.
- Escape closes a dialog also if the tooltip of a cell is open behind it.
- While a tree is updated, its open entries no longer disappear for a moment, which could lose the focus or a key that was pressed.

### Removed

- Edits can no longer be undone: the **Undo** button and Ctrl+Z are gone, as undo had too many pitfalls. To take back an edit, type the old value again. Ctrl+Z still undoes typing in a text field.

## [1.2.0] - 2026-12-31

### Added

- The window opens with the size it had when it was last closed ([#42]).
- Ctrl++, Ctrl+- and Ctrl+0 zoom the window on Linux and Windows, as in a browser. While zoomed, the level is shown next to the refresh button, and clicking it goes back to 100%. The zoom is remembered.
- Values of an `Enum` can be edited by picking one from a list: in arrays and tables, in fields of mutable structs, and as a variable.
- The Type column shows which variables are `const`, or have a declared type such as `x::Int`.
- A `Channel` is shown as the items waiting in it, with its state, capacity and the tasks waiting for it, instead of as its internal fields. The list notices when a task puts in or takes out an item.
- The tab of a styled string, such as `styled"{bold,red:text}"`, shows its styling: colors, weight, italics, underlines, strikethrough, font, size and links. **Raw text** shows it without them, and **Styles** a table of what is styled and how.
- The styling of a styled string can be edited, with a preview. Click **Edit**, select some text, and **Font face** below it changes its font, height, weight, slant, colors, underline, strikethrough and inverse, and which named faces it inherits from.
- Values of dictionaries can be edited like fields of mutable structs, and the edits undone. This includes other types of dictionary that allow it, such as those of DataStructures.jl and Dictionaries.jl.
- A cell that is open in its own tab can be edited there, if its array or table can be. This is also how to edit text with several lines, or the styling of a styled string, in an array.
- Typing in a cell that holds an array, such as `[1, 2]` in a `Vector{Vector{Int}}`, says to open the cell to edit its elements. In a column that can hold any value, the text used to replace the array.
- The tab of a struct whose type defines its own properties, with a method for `propertynames`, has a **Properties** button next to **Fields**. It opens a table of what `x.name` gives for each. They are read only when you press it, as that can run any code. Add a method to `VariableExplorer.showproperties` to show or hide the button for your own type.
- Julia code in docstrings has colors, if it is in a block marked as `julia`, `julia-repl` or `jldoctest`. Of a block copied from the REPL, only what was typed has them.
- **Read elements** shows the elements of a lazy iterator, such as a generator, `zip`, `skipmissing` or `eachline`, or one of your own types. They are read only when you press it, as that can run code or use them up. Reading stops after 100,000 elements or 5 seconds. An iterator with a channel inside isn't read, as that would take out its items.
- Functions that hold data are listed: closures with the variables they captured, and structs that are a `Function`, such as `Base.Fix2(+, 2)`. They open as a tree. Closures can't be saved to a JLD2 file, as they can't be called after loading it.

### Changed

- The constants that `@enum` defines for its values are no longer listed. Variables that hold one of them still are.
- Error messages in the window start with a capital letter.
- A tab that is slow to load no longer holds up the REPL after every command. It says that it may be out of date, and has a **Refresh** button.

### Fixed

- Opening a dictionary or set no longer crashes Julia if a background task adds entries to it at that moment.
- Values are no longer read or edited while the REPL is still showing the result of a command.
- A variable whose `length` or `size` is `missing` no longer stops the list from updating.
- A collection whose `length` or `size` is slow no longer makes typing in the REPL lag. Once it was slow twice, only its type is listed.
- Warnings that a type's own `show` method logs no longer appear at the prompt after every command. With `debug = true` they are in the log file.
- `@time` and `@allocated` count far fewer allocations of the explorer in commands that take a while.
- A command can free the memory of a value that is open in a tab, as in `x = nothing; GC.gc()`. It was only freed after the next command.
- Opening or closing the explorer no longer changes the random numbers of tasks started afterwards, as with `Threads.@spawn` after `Random.seed!`.
- Values on the edge of a bin, such as 0.3 with bins of 0.1, are counted in the bin that starts there, in pivot tables and in the histograms of summaries. Rounding put some of them in the one below.
- Editing a symbol that isn't a plain name, shown as `Symbol("a b")`, no longer makes all of that text its name.
- Editing a complex number in a column that can hold any value stores a complex number. It stored text.
- Editing a number in a column that can hold any value keeps its type if the new value fits it, such as `Float32`, `UInt8` or `BigInt`, as for fields of structs.
- Typing a number that is too large for a `Float32` or `Float16`, such as `1e39`, is an error, as for other types. It stored `Inf`.
- Number filters find values such as 0.1 in columns of `Float32`, `Float16`, `BigFloat` and `Rational`.
- **Copy as Julia** keeps the type and all digits of numbers such as `big"0.1"` and `Int8(1)`.
- Stack traces of commands in the REPL no longer have an extra line while the explorer is open.
- Typing a value that doesn't fit the declared type of a variable, such as 2.5 for `x::Int`, says so instead of showing an unclear error.
- Editing a styled string, such as `styled"{bold:text}"`, keeps its styling, and strings of other types than `String`, such as a `SubstitutionString`, keep their type. They turned into a plain `String`. If the text doesn't fit the type, a message says so.
- Arrays whose elements can't be set, such as a `LogRange`, `codeunits(s)` or a view of a range, are no longer offered for editing.
- Switching to another section or view of a tab, such as **Raw text** or **Image**, while its text is being edited no longer leaves the tab blank. The edit stays open, and a note says that it isn't saved yet. It also stays open if the variable becomes something else or can't be shown meanwhile.
- Links in docstrings and styled strings open in your default browser instead of another Electron window. Right click one to copy it.
- Loading a JLD2 file no longer crashes Julia if a variable in it has a task inside, such as a channel that a task was waiting for. Such variables are left out when saving and loading, and a message says so.
- Saving a variable with a file, stream, process or timer inside, such as `Any[open(file)]`, warns that it won't work once loaded. It is closed when it is loaded: using it could crash Julia, or change an unrelated file.
- A table inside another value, such as `Any[rows]`, that a background task replaces no longer sometimes shows the rows, or the sorting and filtering, of the table that was there before.
- Typing an integer too large for an `Int`, such as `99999999999999999999`, in a column that can hold any value stores the number, as an `Int128` or `BigInt`. It stored the text. A number that is too large for a `Float64`, such as `1e400`, gives an error.
- The note below the line plot of a column with more than 10 million rows says how many rows each group has. The number was too small.
- **Read rows** is no longer offered for a channel of named tuples. It took out all items, and waited for more.
- The window no longer flashes white when it opens in the dark theme.
- Fields of Julia's own objects, such as locks, channels and IO buffers, can no longer be edited, as that could block or crash Julia. A `Ref` or `Threads.Atomic` still can.
- Ctrl+C is no longer sometimes lost if it is pressed while the explorer reads the variables.

## [1.1.0] - 2026-12-28

### Added

- A **Docs** button shows the docstring of a variable, if it has one, and that of its type ([#39]).
- Fields of mutable structs can be edited, and the edits undone. Right click a field and choose **Edit value**, or press F2 ([#40]).
- `variable_explorer(host = "0.0.0.0")` lets you use the explorer from another device. By default, still only your own computer can connect ([#40]).
- `refresh_explorer()` and a refresh button read all variables again, for when a background task changed what is inside one ([#40]).
- Variables can be opened, but not edited, while a program shows a menu or waits for input in the REPL ([#40]).

### Changed

- A single click on a variable, or Space, now opens it in a temporary tab, which the next one replaces. Double click it or press Enter to keep the tab open ([#38]).
- An `Observable` is shown as the value it holds, with tables of its listeners and inputs, instead of as a tree of its internal fields ([#40]).

### Fixed

- A window that connected during a long command could hang ([#40]).

## [1.0.0] - 2026-12-27

Initial release.

[Unreleased]: https://github.com/adranka/VariableExplorer.jl/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/adranka/VariableExplorer.jl/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/adranka/VariableExplorer.jl/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/adranka/VariableExplorer.jl/releases/tag/v1.0.0
[#38]: https://github.com/adranka/VariableExplorer.jl/issues/38
[#39]: https://github.com/adranka/VariableExplorer.jl/issues/39
[#40]: https://github.com/adranka/VariableExplorer.jl/pull/40
[#42]: https://github.com/adranka/VariableExplorer.jl/issues/42
[#53]: https://github.com/adranka/VariableExplorer.jl/issues/53
[#54]: https://github.com/adranka/VariableExplorer.jl/issues/54
[#55]: https://github.com/adranka/VariableExplorer.jl/issues/55
[#56]: https://github.com/adranka/VariableExplorer.jl/issues/56
[#59]: https://github.com/adranka/VariableExplorer.jl/issues/59
[#60]: https://github.com/adranka/VariableExplorer.jl/issues/60
[#64]: https://github.com/adranka/VariableExplorer.jl/issues/64
[#66]: https://github.com/adranka/VariableExplorer.jl/issues/66
[#69]: https://github.com/adranka/VariableExplorer.jl/issues/69
[#70]: https://github.com/adranka/VariableExplorer.jl/issues/70
