module StatsBaseExt

import VariableExplorer
using StatsBase: CoefTable

# It has only rows for Tables.jl, but they can be read again.
VariableExplorer.viewkind(::CoefTable) = :table

end
