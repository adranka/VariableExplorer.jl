module DataFramesExt

import VariableExplorer
using DataFrames: DataFrame, rename!

# Not a `SubDataFrame`: some can't be renamed, and the others would rename the columns of their parent.
VariableExplorer.canrename(::DataFrame) = true
VariableExplorer.renamecolumn!(df::DataFrame, old::Symbol, new::Symbol) = rename!(df, old => new)

end
