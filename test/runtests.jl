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
    ("Examples: Configs & SimpleEllipsoid Smoke", "examples/test_examples.jl"),
    ("Geometry: FlatAABBTree Spatial Tree", "geometry/test_spatial_tree.jl"),
    ("Geometry: Coordinates & Branch-Cut Unwrap", "geometry/test_coordinates.jl"),
    ("Geometry: Piegl & Tiller B-Spline Kernel", "geometry/test_bspline.jl"),
    ("Geometry: MeridionalCurve & IFT EnzymeRules", "geometry/test_curves.jl"),
    ("Geometry: Reference Geometry DAG", "geometry/test_ref_geom.jl"),
    ("FFD: BSplineFFD Core & Nested Evaluation", "ffd/test_ffd_core.jl"),
    ("FFD: Design Variables & Rodrigues Rotation", "ffd/test_design_vars.jl"),
    ("FFD: Planar Symmetry & Projection Constraints", "ffd/test_planar_constraints.jl"),
    ("FFD: Turbomachinery & Mixing-Plane Projection", "ffd/test_turbomachinery.jl"),
    ("Config: FFD & DV YAML Schema", "config/test_ffd_config.jl"),
    ("FFD: Showcase Surface Deformation Smoke", "ffd/test_showcase_ffd.jl"),
    ("IDWarp: Types, Weights & Symmetry Groups", "idwarp/test_weights_symmetry.jl"),
    ("IDWarp: Local Rotations & Polar Sylvester AD", "idwarp/test_rotations.jl"),
    ("IDWarp: Condensed Tree & Pushup", "idwarp/test_condensed_tree.jl"),
    ("IDWarp: Forward Evaluators & Symmetry", "idwarp/test_evaluate.jl"),
    ("IDWarp: Pure-Algebraic 2D Endwall IDW", "idwarp/test_endwall_idw.jl"),
    ("IDWarp: Swirl Pre-Conditioning & AD", "idwarp/test_swirl.jl"),
    ("IDWarp: Composite Split-Stage AD", "idwarp/test_composite_ad.jl"),
    ("IDWarp: Conformal Target-Matrix Smoothing", "idwarp/test_conformal_tm_smooth.jl"),
    ("Config: IDWarp & Endwall YAML Schema", "config/test_idwarp_config.jl"),
    ("IDWarp: Showcase Volume Deformation Smoke", "idwarp/test_showcase_idwarp.jl"),
    ("IDWarp: Tapeless Condensed-Tree Adjoint", "idwarp/test_adjoint.jl"),
    ("Pipeline: End-to-End JVP, VJP & Split Hooks", "test_pipeline.jl"),
    ("Constraints: KS Aggregation & Menger Curvature",
        "constraints/test_aggregation_curvature.jl"),
    ("Constraints: Ray-BVH, Volume & Area", "constraints/test_volume_area.jl"),
    ("Constraints: 0D/1D/2D Thickness & AD", "constraints/test_ray_thickness.jl"),
    ("Config: Constraints YAML Schema", "config/test_constraints_config.jl"),
    ("Constraints: Showcase End-to-End & Pipeline AD",
        "constraints/test_showcase_constraints.jl"),
    ("Mesh: STL Binary & ASCII I/O", "mesh/test_stl_io.jl"),
    ("Constraints: Tri-Tri Distance & Clearance Primitives",
        "constraints/test_tri_primitives.jl"),
    ("Constraints: Obstacle Containment & Parity", "constraints/test_containment.jl"),
    ("Config: YAML Serializer Round-Trip", "config/test_serializer.jl"),
    ("Session: End-to-End API & Multi-Zone AD", "test_session.jl")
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
