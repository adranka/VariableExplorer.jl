module GPUArraysCoreExt

# The array types of CUDA, AMDGPU, Metal, oneAPI and JLArrays.
import VariableExplorer
using GPUArraysCore: AbstractGPUArray

VariableExplorer.isremote(::AbstractGPUArray) = true
VariableExplorer.canstore(::AbstractGPUArray) = true

end
