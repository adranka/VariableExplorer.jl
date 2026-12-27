using VariableExplorer
using Documenter

DocMeta.setdocmeta!(VariableExplorer, :DocTestSetup, :(using VariableExplorer); recursive=true)

# Documenter shows `src/assets/logo.svg` in the sidebar. Copy the files, so that the repository has them once.
let assets = mkpath(joinpath(@__DIR__, "src", "assets"))
    cp(joinpath(@__DIR__, "..", "assets", "logo.svg"), joinpath(assets, "logo.svg"); force=true)
    cp(joinpath(@__DIR__, "..", "assets", "logo.ico"), joinpath(assets, "favicon.ico"); force=true)
end

makedocs(;
    modules=[VariableExplorer],
    authors="Andrei Dranka <andrei.dranka@gmail.com> and contributors",
    sitename="VariableExplorer.jl",
    checkdocs=:public,       # the reference leaves out what is internal
    format=Documenter.HTML(;
        canonical="https://adranka.github.io/VariableExplorer.jl",
        edit_link="main",
        assets=["assets/favicon.ico"],
    ),
    pages=[
        "Home" => "index.md",
        "Accessibility" => "accessibility.md",
        "Custom views for custom types" => "extending.md",
        "Dependence on internals" => "internals.md",
        "Internal design" => "design.md",
        "Reference" => "reference.md",
    ],
)

deploydocs(;
    repo="github.com/adranka/VariableExplorer.jl",
    devbranch="main",
)
