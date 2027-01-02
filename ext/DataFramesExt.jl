module DataFramesExt

import VariableExplorer
using DataFrames: AbstractDataFrame, DataFrame, rename!

# Not a `SubDataFrame`: some can't be renamed, and the others would rename the columns of their parent.
VariableExplorer.canrename(::DataFrame) = true
VariableExplorer.renamecolumn!(df::DataFrame, old::Symbol, new::Symbol) = rename!(df, old => new)

function VariableExplorer.subtable(df::AbstractDataFrame, rows, names, share::Bool)
    at = rows == axes(df, 1) ? Colon() : rows
    return share ? view(df, at, names) : df[at, names]
end

end
