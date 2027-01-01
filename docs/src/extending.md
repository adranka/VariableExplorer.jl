# Supporting your own types

Most types need nothing: arrays open as a grid, anything that supports
[Tables.jl](https://github.com/JuliaData/Tables.jl) as a table, and structs and dictionaries as
a tree. A type with a `show` method for `MIME"image/png"` or `MIME"image/svg+xml"` opens as that
picture. To show a type in another way, add methods to the functions on this page. In the REPL or
`startup.jl`, define them after `using VariableExplorer`. A package adds them in an extension.

## In a package

A [package extension](https://pkgdocs.julialang.org/v1/creating-packages/#Conditional-loading-of-code-in-packages-(Extensions))
is loaded only when your users also load VariableExplorer, so they don't have to install it. In
your `Project.toml`:

```toml
[weakdeps]
VariableExplorer = "83d4ff78-634c-4899-a949-d8b415ba46d7"

[extensions]
MyPackageVariableExplorerExt = "VariableExplorer"

[compat]
VariableExplorer = "1"
```

And in `ext/MyPackageVariableExplorerExt.jl`:

```julia
module MyPackageVariableExplorerExt

import VariableExplorer
using MyPackage: Recording

VariableExplorer.preview(r::Recording) = "Recording of $(length(r.samples)) samples"
VariableExplorer.sizestring(r::Recording) = string(length(r.samples))

end
```

A package in a registry can only have weak dependencies that are registered too. The names on
this page are public, so they change only in a breaking release. Anything else in
`VariableExplorer` can change at any time.

## Which function to use

| Your type | Add a method to |
| --- | --- |
| Has a long or unclear preview, or no size | [`preview`](@ref VariableExplorer.preview), [`sizestring`](@ref VariableExplorer.sizestring) |
| Opens in the wrong viewer | [`viewkind`](@ref VariableExplorer.viewkind) |
| Stands for an array or table, but isn't one | [`showas`](@ref VariableExplorer.showas) |
| Has several parts worth a view of their own | [`sections`](@ref VariableExplorer.sections) |
| Has properties that aren't its fields | `Base.propertynames`, which adds a **Properties** button. [`showproperties`](@ref VariableExplorer.showproperties) hides it, or shows it for a type with only a `getproperty` method |
| Shouldn't be listed | [`showvariable`](@ref VariableExplorer.showvariable) |
| Is an array with names or keys for its dimensions | [`axislabels`](@ref VariableExplorer.axislabels) |
| Is a sparse array | [`storedentries`](@ref VariableExplorer.storedentries) |
| Is an element that wraps a simpler value | [`plainvalue`](@ref VariableExplorer.plainvalue) |
| Is an array whose elements come from a list | [`choices`](@ref VariableExplorer.choices) |
| Is a number with a unit | [`columnunit`](@ref VariableExplorer.columnunit) |
| Is an array that is slow to read one element at a time | [`isremote`](@ref VariableExplorer.isremote), [`hostread`](@ref VariableExplorer.hostread) |
| Is a table whose columns can be renamed | [`canrename`](@ref VariableExplorer.canrename), [`renamecolumn!`](@ref VariableExplorer.renamecolumn!) |
| Is an array that is read from a file | also [`isondisk`](@ref VariableExplorer.isondisk) |
| Doesn't print as Julia code | [`showcode`](@ref VariableExplorer.showcode), for **Copy as Julia** |

## Examples

### A type that wraps a table

```julia
struct Track
    points::Vector{Tuple{Float64,Float64}}
end

VariableExplorer.showas(t::Track) = [(; x, y) for (x, y) in t.points]
```

A `Track` now opens as a table with the columns `x` and `y`. `showas` is called often, so return a
wrapper or a view when making a copy would be slow.

### A type with several parts

```julia
struct Fit
    names::Vector{String}
    estimates::Vector{Float64}
    residuals::Vector{Float64}
end

VariableExplorer.sections(f::Fit) = (
    "Estimates" => (; name = f.names, estimate = f.estimates),
    "Residuals" => f.residuals,
    "Squares" => () -> abs2.(f.residuals),      # only worked out when it is opened
)
```

The tab of a `Fit` opens with the table of estimates, and gets the buttons **Estimates**,
**Residuals**, **Squares** and **Fields**. Sections can't be edited. They are kept until the next
command.

### An array with names and keys

Return the array without them, and `nothing` for a dimension that has none:

```julia
VariableExplorer.axislabels(x::MyArray) =
    (; data = parent(x), names = (:time, :city), keys = (x.times, nothing))
```

The keys take the place of row and column numbers, and the tab gets **Array** and **Table**
buttons.

### A sparse array

```julia
VariableExplorer.storedentries(x::MySparseMatrix) =
    (; indices = (x.rows, x.cols), values = x.values)
```

The tab gets **Array** and **Stored values** buttons, and its summary a picture of where the
values are.

### Numbers with a unit

```julia
struct Celsius
    degrees::Float64
end

VariableExplorer.columnunit(::Type{Celsius}) =
    (; label = "°C", number = Float64, strip = c -> c.degrees, attach = Celsius)
```

A column of them shows plain numbers under a header with the unit. They sort, filter, plot and can
be edited as numbers.

### An array that is slow to read

```julia
VariableExplorer.isremote(::MyArray) = true
VariableExplorer.isondisk(::MyArray) = true      # only if it is read from a file
```

Blocks are now read as `Array(x[ranges...])`. If another way is faster, add a method to `hostread`.
Cells can't be edited unless [`canstore`](@ref VariableExplorer.canstore) is `true`; they are then set with
[`remotestore!`](@ref VariableExplorer.remotestore!).

### A table whose columns can be renamed

```julia
VariableExplorer.canrename(::MyTable) = true
VariableExplorer.renamecolumn!(t::MyTable, old::Symbol, new::Symbol) = replace!(t.names, old => new)
```

The right click menu of its column headers gets **Rename column…**

## Testing it

These need no window:

```julia
using VariableExplorer, MyPackage

x = MyPackage.example()
VariableExplorer.preview(x)
VariableExplorer.viewkind(VariableExplorer.showas(x))
```

A method that throws doesn't stop the explorer: the value gets the usual display, as if the type
didn't have the method, and a note in its tab says what failed. If the first section can't be shown,
the tab shows the value itself. The extensions in
[`ext`](https://github.com/adranka/VariableExplorer.jl/tree/main/ext) of this package are short
examples of nearly all of these functions.
