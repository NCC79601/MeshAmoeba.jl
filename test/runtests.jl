using Test
using MeshAmoeba
using Printf: @sprintf

const TEST_SUITE_MODE = lowercase(strip(get(ENV, "MA_TEST_SUITE", "full")))
if !(TEST_SUITE_MODE in ("fast", "full"))
    throw(
        ArgumentError(
        "Invalid MA_TEST_SUITE=\"$(TEST_SUITE_MODE)\" (expected \"fast\" or \"full\")."
    )
    )
end

const _FAST_SUITES = (
    ("QA: Aqua & JET", "qa/test_aqua_jet.jl"),
    ("Config: Registry & YAML Loader", "config/test_config.jl"),
    ("Mesh: CGNS Reader & Lossless Writer", "mesh/test_cgns_io.jl"),
    ("Mesh: Conformal Topology Validator", "mesh/test_topology.jl"),
    ("Mesh: Cell Quality Metrics", "mesh/test_quality.jl"),
    ("Mesh: VTK Debug Export", "mesh/test_vtk_writer.jl"),
    ("Examples: Configs & SimpleEllipsoid Smoke", "examples/test_examples.jl")
)

@testset "MeshAmoeba.jl ($(TEST_SUITE_MODE))" begin
    suites = collect(_FAST_SUITES)
    n_total = length(suites)
    println("==> MeshAmoeba.jl test suite: mode=$(TEST_SUITE_MODE) ($(n_total) files)")
    flush(stdout)

    for (idx, (label, path)) in enumerate(suites)
        println(@sprintf("[%2d/%d] Running %-40s ...", idx, n_total, label))
        flush(stdout)
        t0 = time()
        include(path)
        println(@sprintf("[%2d/%d] Done    %-40s (%.1fs)", idx, n_total, label,
            time() - t0))
        flush(stdout)
    end
end
