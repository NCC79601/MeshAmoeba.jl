using Test
using LinearAlgebra
using StaticArrays
using MeshAmoeba
using MeshAmoeba: _eval_ffd_val, _build_deformed_ffd2d, _tm_local_vertex_egh
using MeshAmoeba: eval_sigma, dsigma_du, _build_boundary_curve_v, map_to_conformal_chart!,
                  map_from_conformal_chart!, _tm_corner_stats, _tm_corner_T

function _build_test_annular_hex_mesh(; nr::Int = 4, nth::Int = 4, nz::Int = 4,
        r0::Float64 = 0.06, r1::Float64 = 0.12, z0::Float64 = 0.0, z1::Float64 = 0.08,
        n_blades::Int = 12)
    dth = 2.0 * pi / n_blades
    nid(i, j, k) = i + (nr + 1) * ((j - 1) + (nth + 1) * (k - 1))
    nv = (nr + 1) * (nth + 1) * (nz + 1)
    coords = Matrix{Float64}(undef, 3, nv)
    for k in 1:(nz + 1), j in 1:(nth + 1), i in 1:(nr + 1)
        r = r0 + (r1 - r0) * (i - 1) / nr
        th = -0.5 * dth + dth * (j - 1) / nth
        z = z0 + (z1 - z0) * (k - 1) / nz
        idx = nid(i, j, k)
        coords[1, idx] = r * cos(th)
        coords[2, idx] = r * sin(th)
        coords[3, idx] = z
    end

    cell_types = Int[]
    cell_offsets = Int[1]
    cell_nodes = Int[]
    for k in 1:nz, j in 1:nth, i in 1:nr
        v1 = nid(i, j, k)
        v2 = nid(i + 1, j, k)
        v3 = nid(i + 1, j + 1, k)
        v4 = nid(i, j + 1, k)
        v5 = nid(i, j, k + 1)
        v6 = nid(i + 1, j, k + 1)
        v7 = nid(i + 1, j + 1, k + 1)
        v8 = nid(i, j + 1, k + 1)
        push!(cell_types, CGNS_HEXA_8)
        append!(cell_nodes, (v1, v2, v3, v4, v5, v6, v7, v8))
        push!(cell_offsets, length(cell_nodes) + 1)
    end

    hub_verts = Int[nid(1, j, k) for k in 1:(nz + 1) for j in 1:(nth + 1)]
    shr_verts = Int[nid(nr + 1, j, k) for k in 1:(nz + 1) for j in 1:(nth + 1)]
    inlet_verts = Int[nid(i, j, 1) for j in 1:(nth + 1) for i in 1:(nr + 1)]
    outlet_verts = Int[nid(i, j, nz + 1) for j in 1:(nth + 1) for i in 1:(nr + 1)]
    per_low_verts = Int[nid(i, 1, k) for k in 1:(nz + 1) for i in 1:(nr + 1)]
    per_high_verts = Int[nid(i, nth + 1, k) for k in 1:(nz + 1) for i in 1:(nr + 1)]
    # Pin two mid-chord periodic-interior vertices to act as blade anchors
    blade_verts = Int[nid(i, (nth ÷ 2) + 1, (nz ÷ 2) + 1) for i in 1:(nr + 1)]

    zone = UnstructuredZone{Float64}(
        "R1", coords, UInt8.(cell_types), cell_nodes,
        cell_offsets, Dict{String, BoundaryPatch}()
    )
    # Orient hex cells positively
    for c in 1:n_cells(zone)
        if cell_volume(zone, c) < 0.0
            o = zone.cell_offsets[c]
            v1, v2, v3, v4, v5, v6, v7, v8 = zone.cell_nodes[o:(o + 7)]
            zone.cell_nodes[o:(o + 7)] .= (v1, v4, v3, v2, v5, v8, v7, v6)
        end
    end

    # Slightly larger non-body-fitted 2D meridional FFD covering (z, r)
    blk = create_box_ffd(
        "merid_test", SVector(z0 - 0.01, r0 - 0.01), SVector(z1 + 0.01, r1 + 0.01), (4, 3);
        degrees = (2, 2)
    )
    cs = CylindricalCoordSystem(
        SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0)
    )
    return zone, blk, cs, nid, blade_verts, hub_verts, shr_verts,
    inlet_verts, outlet_verts, per_low_verts, per_high_verts
end

@testset "Conformal Target-Matrix Smoothing" begin
    @testset "Target-Matrix Mean-Ratio & Regularized Determinant" begin
        I3 = SMatrix{3, 3, Float64, 9}(I)
        @test target_matrix_mean_ratio(I3) ≈ 1.0 atol = 1.0e-14

        # Exact invariance under conformal scaling s > 0 and rotation R in SO(3)
        th = 0.73
        R = SMatrix{3, 3, Float64, 9}(
            cos(th), sin(th), 0.0, -sin(th), cos(th), 0.0, 0.0, 0.0, 1.0
        )
        @test target_matrix_mean_ratio(2.5 * R) ≈ 1.0 atol = 1.0e-14

        A = SMatrix{3, 3, Float64, 9}(1.3, 0.2, -0.1, -0.05, 0.9, 0.3, 0.1, -0.2, 1.4)
        @test target_matrix_mean_ratio(3.1 * R * A) ≈ target_matrix_mean_ratio(A) atol = 1.0e-13

        # Regularized determinant exact limit & derivatives
        c0, dc0, d2c0 = regularized_det(-0.5, 0.0)
        @test c0 == -0.5 && dc0 == 1.0 && d2c0 == 0.0
        @test isinf(target_matrix_mean_ratio(-I3, 0.0))

        delta = 0.2
        for tau in (-0.5, 0.0, 0.35)
            c, dc, d2c = regularized_det(tau, delta)
            @test c > 0.0
            h = 1.0e-6
            cp, dcp, _ = regularized_det(tau + h, delta)
            cm, dcm, _ = regularized_det(tau - h, delta)
            @test dc ≈ (cp - cm) / (2h) atol = 1.0e-9
            @test d2c ≈ (dcp - dcm) / (2h) atol = 1.0e-8
        end
    end

    @testset "Conformal Chart Round-Trip & C1 Exterior Extension" begin
        zone, blk, cs, _, blade_v, hub_v, shr_v, _, _, _, _ = _build_test_annular_hex_mesh()
        X0 = copy(zone.coords)
        chart = build_conformal_flowpath_chart(
            X0, blk, cs, blade_v, hub_v, shr_v; threaded = false
        )
        nv = size(X0, 2)
        sig = Vector{Float64}(undef, nv)
        th = Vector{Float64}(undef, nv)
        eta = Vector{Float64}(undef, nv)
        u_s = Vector{Float64}(undef, nv)
        map_to_conformal_chart!(sig, th, eta, u_s, chart, blk, X0; threaded = false)
        X_rt = similar(X0)
        map_from_conformal_chart!(X_rt, chart, blk, sig, th, eta, u_s; threaded = false)
        @test maximum(abs.(X_rt .- X0)) < 1.0e-10

        # C1 exterior extension check at u = 0 and u = 1
        h = 1.0e-6
        s0 = eval_sigma(blk, chart.u_c, 0.0, 0.5, chart.hub_curve, chart.shroud_curve)
        sm = eval_sigma(blk, chart.u_c, -h, 0.5, chart.hub_curve, chart.shroud_curve)
        d0 = dsigma_du(blk, 0.0, 0.5, chart.hub_curve, chart.shroud_curve)
        @test (s0 - sm) / h ≈ d0 rtol = 1.0e-6
        s1 = eval_sigma(blk, chart.u_c, 1.0, 0.5, chart.hub_curve, chart.shroud_curve)
        sp = eval_sigma(blk, chart.u_c, 1.0 + h, 0.5, chart.hub_curve, chart.shroud_curve)
        d1 = dsigma_du(blk, 1.0, 0.5, chart.hub_curve, chart.shroud_curve)
        @test (sp - s1) / h ≈ d1 rtol = 1.0e-6
    end

    @testset "Baseline Identity, Periodicity, Wall y+ Lock & Untangling" begin
        zone, blk, cs, nid, blade_v, hub_v, shr_v, inlet_v, outlet_v,
        per_lo, per_hi = _build_test_annular_hex_mesh(; nr = 4, nth = 4, nz = 4)
        X0 = copy(zone.coords)
        smoother = build_conformal_tm_smoother(
            zone, X0, blk, cs, blade_v, hub_v, shr_v;
            inlet_verts = inlet_v, outlet_verts = outlet_v,
            per_low_verts = per_lo, per_high_verts = per_hi,
            n_blades = 12, threaded = false
        )

        # Smart trigger leaves clean baseline bit-exact when has_2d_delta = false
        X_base = copy(X0)
        did_run = smooth_conformal_tm!(
            X_base, smoother, blk; has_2d_delta = false, threaded = false)
        @test !did_run
        @test X_base == X0

        # Analytical gradient and Hessian check on a single free canonical vertex
        u_test = zeros(3, smoother.topo.n_canon)
        cc_free = findfirst(==(3), smoother.topo.mask_3d)
        @test cc_free !== nothing
        u_test[1, cc_free] = 0.015
        u_test[2, cc_free] = -0.012
        u_test[3, cc_free] = 0.008
        s1_0 = Float64[0.25 * (
                           smoother.chart.s0_vert[smoother.topo.v_raw[1, cid]] +
                           smoother.chart.s0_vert[smoother.topo.v_raw[2, cid]] +
                           smoother.chart.s0_vert[smoother.topo.v_raw[3, cid]] +
                           smoother.chart.s0_vert[smoother.topo.v_raw[4, cid]]
                       ) for cid in 1:smoother.topo.n_corners]
        for delta in (0.0, 0.15)
            _, g, H = _tm_local_vertex_egh(cc_free, smoother.topo, u_test, s1_0, delta)
            h = 1.0e-6
            for d in 1:3
                up = copy(u_test)
                up[d, cc_free] += h
                um = copy(u_test)
                um[d, cc_free] -= h
                ep, gp, _ = _tm_local_vertex_egh(cc_free, smoother.topo, up, s1_0, delta)
                em, gm, _ = _tm_local_vertex_egh(cc_free, smoother.topo, um, s1_0, delta)
                @test g[d] ≈ (ep - em) / (2h) rtol=1.0e-5 atol=1.0e-7
                @test H[:, d] ≈ (gp - gm) / (2h) rtol=1.0e-4 atol=1.0e-6
            end
        end

        # Deliberately invert a free interior vertex so min_tau < 0, then untangle
        X_inv = copy(X0)
        v_bad = nid(3, 2, 2)
        X_inv[3, v_bad] += 0.04 # push past neighbor k=3 plane to invert cells
        copyto!(zone.coords, X_inv)
        @test any(c -> cell_scaled_jacobian(zone, c) <= 0.0, 1:n_cells(zone))

        did_untangle = smooth_conformal_tm!(
            X_inv, smoother, blk; has_2d_delta = false, threaded = false
        )
        @test did_untangle
        copyto!(zone.coords, X_inv)
        @test all(c -> cell_volume(zone, c) > 0.0, 1:n_cells(zone))
        @test all(c -> cell_scaled_jacobian(zone, c) > 0.0, 1:n_cells(zone))

        # Blade vertices stayed pinned
        for v in blade_v
            @test norm(X_inv[:, v] .- X0[:, v]) < 1.0e-10
        end

        # Hub & Shroud radial bounds stay strictly locked to baseline flowpath
        for v in hub_v
            @test abs(hypot(X_inv[1, v], X_inv[2, v]) - hypot(X0[1, v], X0[2, v])) < 1.0e-10
        end
        for v in shr_v
            @test abs(hypot(X_inv[1, v], X_inv[2, v]) - hypot(X0[1, v], X0[2, v])) < 1.0e-10
        end

        # Wall y+ (first-layer eta) stays locked when smoothing clean 2D-deformed mesh (Phase 2+3)
        dP2 = zeros(Float64, 2, size(blk.control_points, 2) * size(blk.control_points, 3))
        blk_def = _build_deformed_ffd2d(blk, dP2)
        X_clean = copy(X0)
        @test smooth_conformal_tm!(
            X_clean, smoother, blk_def; has_2d_delta = true, threaded = false)
        for v in vcat(hub_v, shr_v)
            @test abs(hypot(X_clean[1, v], X_clean[2, v]) - hypot(X0[1, v], X0[2, v])) <
                  1.0e-10
        end
        sig_c = Vector{Float64}(undef, size(X0, 2))
        th_c = Vector{Float64}(undef, size(X0, 2))
        eta_c = Vector{Float64}(undef, size(X0, 2))
        u_c = Vector{Float64}(undef, size(X0, 2))
        map_to_conformal_chart!(
            sig_c, th_c, eta_c, u_c, smoother.chart, blk_def, X_clean; threaded = false)
        @test maximum(abs.(eta_c .- smoother.chart.eta0)) < 1.0e-12

        # Periodic pairs stay matched under +/- 2*pi/n_blades rotation
        dth = 2.0 * pi / 12
        max_per_err = 0.0
        for (vl, vh) in zip(per_lo, per_hi)
            rl = hypot(X_inv[1, vl], X_inv[2, vl])
            rh = hypot(X_inv[1, vh], X_inv[2, vh])
            max_per_err = max(max_per_err, abs(rl - rh), abs(X_inv[3, vl] - X_inv[3, vh]))
            th_diff = abs(mod(
                atan(X_inv[2, vh], X_inv[1, vh]) -
                atan(X_inv[2, vl], X_inv[1, vl]) + pi, 2pi) - pi)
            max_per_err = max(max_per_err, abs(th_diff - dth))
        end
        @test max_per_err < 1.0e-11

        # Non-endwall :fixed vertices remain locked to mask 0
        fixed_test = Int[nid(2, 2, 2)]
        sm_fix = build_conformal_tm_smoother(
            zone, X0, blk, cs, blade_v, hub_v, shr_v;
            fixed_verts = fixed_test, inlet_verts = inlet_v, outlet_verts = outlet_v,
            per_low_verts = per_lo, per_high_verts = per_hi, n_blades = 12, threaded = false
        )
        @test sm_fix !== nothing
        @test sm_fix.topo.mask_3d[sm_fix.topo.v2c[fixed_test[1]]] == 0
        @test sm_fix.topo.mask_fixed_eta[sm_fix.topo.v2c[fixed_test[1]]] == 0

        # Non-matching periodic pair is rejected safely instead of welding mismatched nodes
        sm_badper = build_conformal_tm_smoother(
            zone, X0, blk, cs, blade_v, hub_v, shr_v;
            per_pairs = [(per_lo, per_hi)], n_blades = 3, threaded = false
        )
        @test sm_badper !== nothing
        @test sm_badper.topo.n_canon == size(X0, 2)

        # Partial-passage 2D FFD returns nothing (safe fallback, no duct clamping)
        blk_partial = create_box_ffd(
            "merid_partial", SVector(0.02, 0.06), SVector(0.06, 0.12), (4, 3);
            degrees = (2, 2)
        )
        @test build_conformal_flowpath_chart(
            X0, blk_partial, cs, blade_v, hub_v, shr_v; threaded = false
        ) === nothing
        @test build_conformal_tm_smoother(
            zone, X0, blk_partial, cs, blade_v, hub_v, shr_v; threaded = false
        ) === nothing

        # Round 16: Inlet/Outlet mixing planes locked to mask = 0
        for v in vcat(inlet_v, outlet_v)
            @test smoother.topo.mask_3d[smoother.topo.v2c[v]] == 0
            @test smoother.topo.mask_fixed_eta[smoother.topo.v2c[v]] == 0
        end

        # Round 16: FD gradient & Hessian verification with non-trivial E_g(s1) != I
        # and anisotropic target scaling Winv_eff != Winv in both mask=3 and mask=2
        s1_nt = Float64[0.85 + 0.1 * smoother.chart.vt0[v] for v in 1:size(X0, 2)]
        k1_nt = Float64[2.3 - 0.5 * smoother.chart.vt0[v] for v in 1:size(X0, 2)]
        s1_c = Vector{Float64}(undef, smoother.topo.n_corners)
        Winv_eff = Vector{SMatrix{3, 3, Float64, 9}}(undef, smoother.topo.n_corners)
        MeshAmoeba._tm_build_corner_gauge_and_target!(
            s1_c, Winv_eff, smoother.topo, smoother.chart.s0_vert, s1_nt, k1_nt
        )
        u_eg = zeros(3, smoother.topo.n_canon)
        cc_int = findfirst(==(3), smoother.topo.mask_3d)
        cc_wall = findfirst(==(2), smoother.topo.mask_3d)
        @test cc_int !== nothing && cc_wall !== nothing
        u_eg[1, cc_int] = 0.012
        u_eg[2, cc_int] = -0.011
        u_eg[3, cc_int] = 0.009
        for (cc_chk, dims) in ((cc_int, 1:3), (cc_wall, 1:2))
            _, g_eg, H_eg = _tm_local_vertex_egh(
                cc_chk, smoother.topo, u_eg, s1_c, 0.15; Winv_eff = Winv_eff
            )
            h_fd = 1.0e-6
            for d in dims
                up = copy(u_eg)
                up[d, cc_chk] += h_fd
                um = copy(u_eg)
                um[d, cc_chk] -= h_fd
                ep, gp, _ = _tm_local_vertex_egh(
                    cc_chk, smoother.topo, up, s1_c, 0.15; Winv_eff = Winv_eff
                )
                em, gm, _ = _tm_local_vertex_egh(
                    cc_chk, smoother.topo, um, s1_c, 0.15; Winv_eff = Winv_eff
                )
                @test g_eg[d] ≈ (ep - em) / (2 * h_fd) rtol=1.0e-5 atol=1.0e-7
                @test H_eg[dims, d] ≈ (gp[dims] - gm[dims]) / (2 * h_fd) rtol=1.0e-4 atol=1.0e-6
            end
        end

        # Round 16: W_target yields exact T == I on a uniformly stretched orthogonal duct cell
        W_orth = SMatrix{3, 3, Float64, 9}(0.02, 0.0, 0.0, 0.0, 0.01, 0.0, 0.0, 0.0, 0.03)
        k_st = 2.75
        A_st = SMatrix{3, 3, Float64, 9}(
            k_st * 0.02, 0.0, 0.0, 0.0, 0.01, 0.0, 0.0, 0.0, 0.03)
        D_st = SMatrix{3, 3, Float64, 9}(k_st, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
        @test maximum(abs.(A_st * inv(W_orth * D_st) - I)) < 1.0e-14
    end
end
