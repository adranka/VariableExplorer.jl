module GraphsExt

import VariableExplorer
using Graphs: AbstractGraph, adjacency_matrix, degree, dst, edges, indegree, is_directed, ne, nv, outdegree, src, vertices

function edge_table(g)
    es = collect(edges(g))
    table = (; src = src.(es), dst = dst.(es))
    # As those of SimpleWeightedGraphs.jl have.
    return !isempty(es) && all(e -> hasproperty(e, :weight), es) ? (; table..., weight = [e.weight for e in es]) : table
end

function vertex_table(g)
    vertex = collect(vertices(g))
    return is_directed(g) ? (; vertex, indegree = indegree(g), outdegree = outdegree(g)) : (; vertex, degree = degree(g))
end

VariableExplorer.sections(g::AbstractGraph) = (
    "Edges" => () -> edge_table(g),
    "Vertices" => () -> vertex_table(g),
    "Adjacency matrix" => () -> adjacency_matrix(g),
)

_count(n, one, many) = n == 1 ? "1 $one" : "$n $many"

# Graphs print as the lists of neighbors of all their vertices.
VariableExplorer.preview(g::AbstractGraph) =
    "$(is_directed(g) ? "directed" : "undirected") graph, $(_count(nv(g), "vertex", "vertices")), $(_count(ne(g), "edge", "edges"))"
VariableExplorer.sizestring(g::AbstractGraph) = _count(nv(g), "vertex", "vertices")

end
