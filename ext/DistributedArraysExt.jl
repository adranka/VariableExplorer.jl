module DistributedArraysExt

import VariableExplorer
using DistributedArrays: DArray

# A `DArray` can't be changed one element at a time, so it stays read-only.
VariableExplorer.isremote(::DArray) = true
VariableExplorer.canstore(::DArray) = false

end
