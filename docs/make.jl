using VariableExplorer
using Documenter

DocMeta.setdocmeta!(VariableExplorer, :DocTestSetup, :(using VariableExplorer); recursive=true)

makedocs(;
    modules=[VariableExplorer],
    authors="Andrei Dranka <andrei.dranka@gmail.com> and contributors",
    sitename="VariableExplorer.jl",
    format=Documenter.HTML(;
        canonical="https://adranka.github.io/VariableExplorer.jl",
        edit_link="main",
        assets=String[],
    ),
    pages=[
        "Home" => "index.md",
        "Supporting your own types" => "extending.md",
        "Dependence on internals" => "internals.md",
    ],
)

deploydocs(;
    repo="github.com/adranka/VariableExplorer.jl",
    devbranch="main",
)
