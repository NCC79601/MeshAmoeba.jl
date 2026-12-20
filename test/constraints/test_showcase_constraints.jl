using Test
using LinearAlgebra: cross, dot, norm
using StaticArrays: SVector
using Enzyme
using MeshAmoeba

function _find_blade_ray_patch(tm::SurfaceTriMesh{Float64})
    X = tm.coords0
    tris = tm.tris
    n_t = size(tris, 2)
    r_vals = [hypot(X[1, i], X[2, i]) for i in 1:size(X, 2)]
    r_mid = 0.5 * (minimum(r_vals) + maximum(r_vals))
    best_f = 1
    best_score = Inf
    for f in 1:n_t
        i1, i2, i3 = tris[1, f], tris[2, f], tris[3, f]
        p1 = SVector(X[1, i1], X[2, i1], X[3, i1])
        p2 = SVector(X[1, i2], X[2, i2], X[3, i2])
        p3 = SVector(X[1, i3], X[2, i3], X[3, i3])
        c = (p1 + p2 + p3) / 3.0
        n_raw = cross(p2 - p1, p3 - p1)
        area2 = norm(n_raw)
        area2 > 1.0e-10 || continue
        dir = n_raw / area2
        # Prefer mid-span faces whose normal pierces both blade sides cleanly.
        score = abs(hypot(c[1], c[2]) - r_mid)
        if score < best_score
            hits = cast_ray_all_hits(tm, c, dir)
            if length(hits) >= 2 && (hits[end][1] - hits[1][1]) > 1.0e-4
                best_score = score
                best_f = f
            end
        end
    end
    i1, i2, i3 = tris[1, best_f], tris[2, best_f], tris[3, best_f]
    p1 = SVector(X[1, i1], X[2, i1], X[3, i1])
    p2 = SVector(X[1, i2], X[2, i2], X[3, i2])
    p3 = SVector(X[1, i3], X[2, i3], X[3, i3])
    c = (p1 + p2 + p3) / 3.0
    n_raw = cross(p2 - p1, p3 - p1)
    dir = n_raw / norm(n_raw)
    t1 = (p2 - p1) / norm(p2 - p1)
    t2 = cross(dir, t1)
    t2 = t2 / norm(t2)
    h = 0.25 * min(norm(p2 - p1), norm(p3 - p1))
    # Build a small local 2D grid inside the selected mid-span face footprint.
    p00 = c - h * t1 - h * t2
    p10 = c + h * t1 - h * t2
    p01 = c - h * t1 + h * t2
    p11 = c + h * t1 + h * t2
    return p00, p10, p01, p11, dir
end

@testset "Showcase Geometric Constraints & Pipeline Adjoint" begin
    @testset "SimpleEllipsoid Watertight Volume, Area, Thickness & Pipeline AD" begin
        cfg_path = normpath(joinpath(
            @__DIR__, "..", "..", "examples", "SimpleEllipsoid", "config.yml"
        ))
        cfg = load_config(cfg_path)
        mesh = read_mesh(cfg)
        zone = get_zone(mesh, 1)

        tm, s2v = extract_surface_trimesh(zone, ["ellipsoid"])
        @test check_watertight_manifold(tm.tris) == 1
        X0 = tm.coords0

        # Estimate semi-axes from bounding box for analytic comparison.
        a = 0.5 * (maximum(X0[1, :]) - minimum(X0[1, :]))
        b = 0.5 * (maximum(X0[2, :]) - minimum(X0[2, :]))
        c = 0.5 * (maximum(X0[3, :]) - minimum(X0[3, :]))
        vol_exact = (4.0 / 3.0) * pi * a * b * c
        # Knud Thomsen ellipsoid surface-area approximation (p = 1.6075).
        p_t = 1.6075
        area_exact = 4.0 * pi *
                     (((a * b)^p_t + (a * c)^p_t + (b * c)^p_t) / 3.0)^(1.0 / p_t)

        c_gv = build_gauss_volume_constraint("ellip_vol", X0, tm.tris)
        c_sa = build_surface_area_constraint("ellip_area", X0, tm.tris)
        c_t2_raw = build_thickness_2d(
            "ellip_t2_raw", tm,
            SVector(-0.04, -0.02, 0.0), SVector(0.04, -0.02, 0.0),
            SVector(-0.04, 0.02, 0.0), SVector(0.04, 0.02, 0.0),
            3, 3, SVector(0.0, 0.0, 1.0); aggregation = :raw
        )
        c_t2_ks = build_thickness_2d(
            "ellip_t2_ks", tm,
            SVector(-0.04, -0.02, 0.0), SVector(0.04, -0.02, 0.0),
            SVector(-0.04, 0.02, 0.0), SVector(0.04, 0.02, 0.0),
            3, 3, SVector(0.0, 0.0, 1.0);
            aggregation = :ks, ks_rho = 40.0, relative = true, sense = :min
        )
        cset = ConstraintSet(c_gv, c_sa, c_t2_raw, c_t2_ks)
        n_g = n_total_outputs(cset)
        @test n_g == 12
        g0 = zeros(n_g)
        eval_constraints!(g0, cset, X0)

        @test isapprox(abs(g0[1]), vol_exact; rtol = 0.05)
        @test isapprox(g0[2], area_exact; rtol = 0.05)
        t_raw = view(g0, 3:11)
        @test all(>(0.0), t_raw)
        @test isapprox(g0[12], 1.0 - log(9) / 40.0; atol = 1.0e-12)

        # End-to-end DeformationPipeline: alpha -> X_s -> g(X_s) via constraints_vjp! + surface_vjp!
        n_s = size(X0, 2)
        areas = zeros(n_s)
        normals = fill(SVector(0.0, 0.0, 0.0), n_s)
        quads_empty = Matrix{Int}(undef, 4, 0)
        compute_surface_areas_and_normals!(areas, normals, X0, tm.tris, quads_empty)
        conn = build_rotation_connectivity(X0, tm.tris, quads_empty)
        topo = build_idwarp_topology(
            X0, areas, s2v, size(zone.coords, 2);
            options = IDWarpOptions(leaf_size = 8, error_tol = 1.0e-2)
        )
        stage = ZoneDeformationStage(
            zone.coords, X0, topo, conn, ProcrustesRotationExtractor()
        )

        pad = 0.05
        bmin = SVector(minimum(X0[1, :]) - pad, minimum(X0[2, :]) - pad,
            minimum(X0[3, :]) - pad)
        bmax = SVector(maximum(X0[1, :]) + pad, maximum(X0[2, :]) + pad,
            maximum(X0[3, :]) + pad)
        ffd = create_box_ffd("ellip_box", bmin, bmax, (2, 2, 2))
        emb = embed_points(ffd, X0)
        n_cp = n_cp_total(ffd)
        cp_flat = flat_control_points(ffd)

        function surf_map!(X_surfs, alpha)
            dP = zeros(eltype(alpha), 3, n_cp)
            @inbounds for k in 1:n_cp
                sx = cp_flat[1, k]
                sy = cp_flat[2, k]
                sz = cp_flat[3, k]
                dP[1, k] = alpha[1] * sx
                dP[2, k] = alpha[2] * sy
                dP[3, k] = alpha[3] * sz
            end
            eval_ffd_displacement!(X_surfs[1], dP, emb)
            return nothing
        end

        pipe = DeformationPipeline(surf_map!, (stage,); method = :tree, threaded = false)
        alpha0 = [0.05, -0.03, 0.04]
        d_alpha = [0.4, -0.6, 0.7]
        g_bar = [0.8 - 0.15 * sin(Float64(i)) for i in 1:n_g]

        # Primal evaluation and zero-alloc check on heterogeneous ConstraintSet
        X_s = copy(X0)
        surf_map!([X_s], alpha0)
        g_val = zeros(n_g)
        eval_constraints!(g_val, cset, X_s)
        @test (@allocated eval_constraints!(g_val, cset, X_s)) == 0

        # Reverse mode chain: g_bar -> X_s_bar -> d_alpha_rev (verify sentinel overwrite & g_bar preserved)
        g_bar_orig = copy(g_bar)
        X_s_bar = fill(123.0, size(X_s))
        constraints_vjp!(X_s_bar, cset, X_s, g_bar)
        @test g_bar == g_bar_orig
        d_alpha_rev = fill(-456.0, 3)
        surface_vjp!(d_alpha_rev, pipe, alpha0, [X_s_bar])

        # Forward mode chain: d_alpha -> dX_s -> dg_fwd
        X_s_fwd = copy(X0)
        dX_s = zeros(size(X0))
        Enzyme.autodiff(
            Forward,
            Const(surf_map!),
            Duplicated([X_s_fwd], [dX_s]),
            Duplicated(alpha0, d_alpha)
        )
        dg_fwd = zeros(n_g)
        constraints_jvp!(dg_fwd, cset, X_s, dX_s)

        fwd_dot = dot(g_bar, dg_fwd)
        rev_dot = dot(d_alpha_rev, d_alpha)
        @test abs(fwd_dot - rev_dot) < 1.0e-13

        # Central finite difference check (2nd-order / 4th-order)
        function phi(a)
            xs = copy(X0)
            surf_map!([xs], a)
            gv = zeros(n_g)
            eval_constraints!(gv, cset, xs)
            return dot(g_bar, gv)
        end
        h = 1.0e-5
        fd_central = (phi(alpha0 .+ h .* d_alpha) - phi(alpha0 .- h .* d_alpha)) / (2.0 * h)
        @test abs(fwd_dot - fd_central) < 1.0e-10
    end

    r1_path = normpath(joinpath(
        @__DIR__, "..", "..", ".tmp", "MeshAmoeba_showcase", "AxialCompressor",
        "R1_mesh.cgns"
    ))
    if isfile(r1_path)
        @testset "AxialCompressor R1 Open BLADE Thickness2D & HexaPartialVolume AD" begin
            mesh_r1 = read_mesh(CGNSReader(), r1_path)
            zone_r1 = get_zone(mesh_r1, 1)
            tm_r1, _ = extract_surface_trimesh(zone_r1, ["BLADE"])
            @test_throws ArgumentError check_watertight_manifold(tm_r1.tris)

            p00, p10, p01, p11, dir = _find_blade_ray_patch(tm_r1)
            c_t2 = build_thickness_2d(
                "r1_t2_ks", tm_r1, p00, p10, p01, p11, 2, 2, dir;
                aggregation = :ks, ks_rho = 50.0, relative = true, sense = :min
            )
            c_hpv = build_hexa_partial_volume_constraint(
                "r1_hpv", tm_r1, p00, p10, p01, p11, 2, 2, dir
            )
            cset_r1 = ConstraintSet(c_t2, c_hpv)
            X_r1 = tm_r1.coords0
            g_r1 = zeros(n_total_outputs(cset_r1))
            eval_constraints!(g_r1, cset_r1, X_r1)
            @test all(isfinite, g_r1)
            @test g_r1[1] > 0.0
            @test abs(g_r1[2]) > 0.0

            dX = 1.0e-4 .* reshape([sin(0.37 * i) for i in eachindex(X_r1)], size(X_r1))
            g_bar = [0.7, -0.4]
            dg_fwd = zeros(length(g_r1))
            constraints_jvp!(dg_fwd, cset_r1, X_r1, dX)
            X_bar = zeros(size(X_r1))
            constraints_vjp!(X_bar, cset_r1, X_r1, g_bar)
            @test abs(dot(g_bar, dg_fwd) - dot(X_bar, dX)) < 1.0e-13
        end
    end
end
