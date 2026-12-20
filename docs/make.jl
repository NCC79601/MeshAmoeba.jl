using Documenter
using DocumenterCitations
using MeshAmoeba

bib = CitationBibliography("src/refs.bib"; style = :numeric)

DocMeta.setdocmeta!(
    MeshAmoeba,
    :DocTestSetup,
    :(using MeshAmoeba);
    recursive = true
)

makedocs(
    sitename = "MeshAmoeba.jl",
    authors = "NCC79601",
    modules = [MeshAmoeba],
    checkdocs = :exports,
    warnonly = false,
    format = Documenter.HTML(
        prettyurls = get(ENV, "CI", "false") == "true",
        canonical = "https://NCC79601.github.io/MeshAmoeba.jl",
        edit_link = "main",
        mathengine = Documenter.KaTeX(),
        collapselevel = 2,
        size_threshold_warn = 200 * 1024,
        size_threshold = 400 * 1024
    ),
    pages = [
        "Home" => "index.md",
        "User Guide" => [
            "Getting Started" => "guide/getting_started.md",
            "FFD Parameterization" => "guide/ffd_parameterization.md",
            "IDWarp & Reverse AD" => "guide/idwarp_adjoint.md",
            "Geometric Constraints" => "guide/geometric_constraints.md"
        ],
        "Configuration Reference" => "reference/configuration.md",
        "Public API" => [
            "Mesh & Configuration" => "api/mesh_config.md",
            "Geometry & FFD" => "api/geometry_ffd.md",
            "IDWarp & Pipeline" => "api/idwarp_pipeline.md",
            "Geometric Constraints" => "api/constraints.md"
        ],
        "References" => "references.md"
    ],
    plugins = [bib]
)

deploydocs(
    repo = "github.com/NCC79601/MeshAmoeba.jl.git",
    devbranch = "main",
    push_preview = true
)
