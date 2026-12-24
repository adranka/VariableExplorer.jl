# The collections of DataStructures.jl that would otherwise be shown as the buffers, blocks and trees
# they are made of. Its dictionaries and most of its sets need nothing.
module DataStructuresExt

import VariableExplorer
using DataStructures: Accumulator, BinaryHeap, BinaryMinMaxHeap, CircularDeque, Deque, DisjointSet, MutableBinaryHeap,
    MutableLinkedList, Queue, SortedMultiDict, SortedSet, SparseIntSet, Stack, num_groups

const Sequence = Union{Deque,Stack,Queue,CircularDeque,MutableLinkedList}
const Heap = Union{BinaryHeap,MutableBinaryHeap,BinaryMinMaxHeap}

# In the order that they would be taken out in: a stack from the top, and a heap sorted.
contents(x::Sequence) = collect(x)
contents(h::BinaryHeap) = sort(h.valtree; order = h.ordering)
contents(h::MutableBinaryHeap) = sort([n.value for n in h.nodes]; order = h.ordering)
contents(h::BinaryMinMaxHeap) = sort(h.valtree)

VariableExplorer.sections(x::Union{Sequence,Heap}) = ("Contents" => () -> contents(x),)

function entries(d::SortedMultiDict)
    ps = collect(d)
    return (; key = first.(ps), value = last.(ps))
end
VariableExplorer.sections(d::SortedMultiDict) = ("Entries" => () -> entries(d),)

function counts(a::Accumulator)
    ps = sort!(collect(a); by = last, rev = true)
    return (; key = first.(ps), count = last.(ps))
end
VariableExplorer.sections(a::Accumulator{<:Any,<:Real}) = ("Counts" => () -> counts(a),)

VariableExplorer.sizestring(x::Union{Sequence,Heap,SortedMultiDict}) = length(x) == 1 ? "1 entry" : "$(length(x)) entries"

# ---------------------------------------------------------------------------
# Previews are made often, so they look only at the first few elements.

const MAX_SHOWN = VariableExplorer.MAX_INLINE_ARRAY

shown(x) = collect(Iterators.take(x, MAX_SHOWN))
# Finding more than the first element of a big heap takes sorting it.
shown(h::Heap) = length(h) <= MAX_SHOWN ? contents(h) : [first(h)]
shown(h::BinaryMinMaxHeap) = length(h) <= MAX_SHOWN ? contents(h) : [minimum(h)]

function VariableExplorer.preview(x::Union{Sequence,Heap,SortedMultiDict,SortedSet,SparseIntSet,DisjointSet})
    some = shown(x)
    s = VariableExplorer.preview(some)
    length(some) < length(x) && endswith(s, ']') && (s = chop(s) * ", …]")
    groups = x isa DisjointSet ? (n = num_groups(x); n == 1 ? " in 1 group" : " in $n groups") : ""
    return VariableExplorer._truncate("$(nameof(typeof(x)))($s)$groups", VariableExplorer.MAX_PREVIEW_CHARS)
end

end
