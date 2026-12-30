using Test
using MeshAmoeba
using StaticArrays
using LinearAlgebra
using Enzyme

function _make_test_annulus_zone(;
        nz::Int = 5, nt::Int = 5, nr::Int = 5,
        r_hub::Float64 = 0.2, r_shr::Float64 = 0.4, z_len::Float64 = 0.4,
        dth::Float64 = 0.35, tip_gap_layer::Bool = false
)
    n_pts = nz * nt * nr
    coords = Matrix{Float64}(undef, 3, n_pts)
    vid(i, j, k) = i + nz * ((j - 1) + nt * (k - 1))
    for k in 1:nr, j in 1:nt, i in 1:nz
        z = (i - 1) / (nz - 1) * z_len
        th = (j - 1) / (nt - 1) * dth
        # Nonlinear radial stretch to verify h_eff'(0) = 1.0 preserves first-cell height
        s = (k - 1) / (nr - 1)
        r = r_hub + (r_shr - r_hub) * (s^1.6)
        v = vid(i, j, k)
        coords[1, v] = r * cos(th)
        coords[2, v] = r * sin(th)
        coords[3, v] = z
    end
    function _quad_patch(name::String, quads::Vector{NTuple{4, Int}})
        ft = fill(CGNS_QUAD_4, length(quads))
        fn = Int[]
        fo = Int[1]
        for q in quads
            append!(fn, q)
            push!(fo, length(fn) + 1)
        end
        return BoundaryPatch(name, ft, fn, fo)
    end
    hub_q = [(vid(i, j, 1), vid(i + 1, j, 1), vid(i + 1, j + 1, 1), vid(i, j + 1, 1))
             for j in 1:(nt - 1) for i in 1:(nz - 1)]
    shr_q = [(vid(i, j, nr), vid(i + 1, j, nr), vid(i + 1, j + 1, nr), vid(i, j + 1, nr))
             for j in 1:(nt - 1) for i in 1:(nz - 1)]
    inl_q = [(vid(1, j, k), vid(1, j + 1, k), vid(1, j + 1, k + 1), vid(1, j, k + 1))
             for k in 1:(nr - 1) for j in 1:(nt - 1)]
    out_q = [(vid(nz, j, k), vid(nz, j + 1, k), vid(nz, j + 1, k + 1), vid(nz, j, k + 1))
             for k in 1:(nr - 1) for j in 1:(nt - 1)]
    k_top = tip_gap_layer ? (nr - 1) : nr
    jb = div(nt + 1, 2)
    blade_q = [(vid(i, jb, k), vid(i + 1, jb, k), vid(i + 1, jb, k + 1), vid(i, jb, k + 1))
               for k in 1:(k_top - 1) for i in 2:(nz - 2)]
    hub_v = sort!(unique!(Int[vid(i, j, 1) for j in 1:nt for i in 1:nz]))
    shr_v = sort!(unique!(Int[vid(i, j, nr) for j in 1:nt for i in 1:nz]))
    inl_v = sort!(unique!(Int[vid(1, j, k) for k in 1:nr for j in 1:nt]))
    out_v = sort!(unique!(Int[vid(nz, j, k) for k in 1:nr for j in 1:nt]))
    blade_v = sort!(unique!(Int[vid(i, jb, k) for k in 1:k_top for i in 2:(nz - 1)]))
    patches = Dict{String, BoundaryPatch}(
        "hub" => _quad_patch("hub", hub_q),
        "shroud" => _quad_patch("shroud", shr_q),
        "inlet" => _quad_patch("inlet", inl_q),
        "outlet" => _quad_patch("outlet", out_q),
        "blade" => _quad_patch("blade", blade_q)
    )
    zone = UnstructuredZone("z_fp", coords, UInt8[], Int[], Int[1], patches)
    return zone, blade_v, hub_v, shr_v, inl_v, out_v, vid
end

@testset "Unified FlowpathPlan & evaluate_mesh!" begin
    cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))

    @testset "Identity at alpha=0 & H1 psi operator properties" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone()
        x0 = zone.coords
        blk2 = create_box_ffd(
            "m2d", SVector(-0.05, 0.15), SVector(0.45, 0.45), (3, 2); degrees = (2, 1)
        )
        plan = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        state = FlowpathState(plan)
        x_out = copy(x0)
        evaluate_mesh!(x_out, plan, state, 1:size(x0, 2); threaded = false)
        @test maximum(abs.(x_out .- x0)) == 0.0

        # Rigid blade twist delta_theta = const gives constant psi and zero residual
        dth_rig = 0.08
        x_b_rot = copy(plan.X_blade0)
        c, s = cos(dth_rig), sin(dth_rig)
        for j in axes(x_b_rot, 2)
            xb, yb = x_b_rot[1, j], x_b_rot[2, j]
            x_b_rot[1, j] = c * xb - s * yb
            x_b_rot[2, j] = s * xb + c * yb
        end
        update_flowpath_state!(
            state, plan, copy(plan.cp0_2d), x_b_rot;
            has_3d_res = true, has_2d_def = false
        )
        @test maximum(abs.(state.c_psi .- dth_rig)) < 1.0e-9
        @test maximum(norm.(state.b_surf_res)) < 1.0e-9

        # Zero blade motion produces zero psi
        update_flowpath_state!(
            state, plan, copy(plan.cp0_2d), copy(plan.X_blade0);
            has_3d_res = false, has_2d_def = false
        )
        @test maximum(abs.(state.c_psi)) == 0.0
    end

    @testset "Nonlinear stretch C1 h_eff preserves tip gap & Hub y+" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, vid = _make_test_annulus_zone(
            nr = 6, tip_gap_layer = true
        )
        x0 = zone.coords
        blk2 = create_box_ffd(
            "m2d", SVector(-0.05, 0.15), SVector(0.45, 0.50), (3, 2); degrees = (2, 1)
        )
        plan = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        @test plan.has_tip_gap
        @test !plan.has_hub_gap

        # Verify Hermite tip remap C1 properties directly
        a = 0.90
        b = 0.94
        eps_h = 1.0e-7
        @test isapprox(MeshAmoeba._hermite_tip_remap(0.0, a, b), 0.0; atol = 1.0e-15)
        @test isapprox(MeshAmoeba._hermite_tip_remap(a, a, b), b; atol = 1.0e-14)
        @test isapprox(MeshAmoeba._hermite_tip_remap(1.0, a, b), 1.0; atol = 1.0e-15)
        slope0 = (MeshAmoeba._hermite_tip_remap(eps_h, a, b) - 0.0) / eps_h
        @test isapprox(slope0, 1.0; atol = 1.0e-4)
        slopem = (MeshAmoeba._hermite_tip_remap(a, a, b) -
                  MeshAmoeba._hermite_tip_remap(a - eps_h, a, b)) / eps_h
        slopep = (MeshAmoeba._hermite_tip_remap(a + eps_h, a, b) -
                  MeshAmoeba._hermite_tip_remap(a, a, b)) / eps_h
        @test isapprox(slopem, slopep; atol = 1.0e-4)

        # Raise shroud outward by +0.04m: physical tip gap must stay preserved
        cp_def = copy(plan.cp0_2d)
        cp_def[2, :, 2] .+= 0.04
        state = FlowpathState(plan)
        update_flowpath_state!(
            state, plan, cp_def, nothing; has_3d_res = false, has_2d_def = true
        )
        x_def = copy(x0)
        evaluate_mesh!(x_def, plan, state, 1:size(x0, 2); threaded = false)
        tip_v = vid(3, 3, 5)
        shr_v_top = vid(3, 3, 6)
        gap0 = hypot(x0[1, shr_v_top], x0[2, shr_v_top]) -
               hypot(x0[1, tip_v], x0[2, tip_v])
        gap1 = hypot(x_def[1, shr_v_top], x_def[2, shr_v_top]) -
               hypot(x_def[1, tip_v], x_def[2, tip_v])
        @test isapprox(gap1, gap0; rtol = 1.0e-3, atol = 1.0e-6)
    end

    @testset "Watertight wall damping & bit-exact Preview == Volume" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone(
            tip_gap_layer = true
        )
        x0 = zone.coords
        blk2 = create_box_ffd(
            "m2d", SVector(-0.05, 0.15), SVector(0.45, 0.45), (3, 2); degrees = (2, 1)
        )
        plan = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        @test maximum(abs.(plan.s_h[hub_v])) == 0.0
        @test maximum(abs.(plan.s_h[shr_v])) == 0.0
        @test maximum(abs.(plan.s_u[inl_v])) == 0.0
        @test maximum(abs.(plan.s_u[out_v])) == 0.0
        int_v = setdiff(1:size(x0, 2), union(hub_v, shr_v, inl_v, out_v, blade_v))
        @test any(v -> 0.0 < plan.s_u[v] < 1.0, int_v)
        @test any(v -> 0.0 < plan.s_h[v] < 1.0, int_v)
        # Verify auto-scan fallback when blade_patch_names is empty produces identical areas
        plan_auto = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        @test isapprox(plan_auto.s_u, plan.s_u; rtol = 1.0e-12, atol = 1.0e-12)
        @test isapprox(plan_auto.s_h, plan.s_h; rtol = 1.0e-12, atol = 1.0e-12)

        # Non-trivial 2D + 3D blade twist + radial shift
        cp_def = copy(plan.cp0_2d)
        cp_def[1, 2, :] .+= 0.015
        cp_def[2, :, 2] .+= 0.02
        x_b = copy(plan.X_blade0)
        for j in axes(x_b, 2)
            th_add = 0.06 * ((x_b[3, j] - 0.1) / 0.2)
            c, s = cos(th_add), sin(th_add)
            xb, yb = x_b[1, j], x_b[2, j]
            x_b[1, j] = c * xb - s * yb
            x_b[2, j] = s * xb + c * yb
        end
        state = FlowpathState(plan)
        update_flowpath_state!(
            state, plan, cp_def, x_b; has_3d_res = true, has_2d_def = true
        )
        x_vol = copy(x0)
        evaluate_mesh!(x_vol, plan, state, 1:size(x0, 2); threaded = false)
        sub_idx = sort!(unique!(vcat(hub_v, shr_v, inl_v, out_v, blade_v)))
        x_prev = Matrix{Float64}(undef, 3, length(sub_idx))
        evaluate_mesh!(x_prev, plan, state, sub_idx; threaded = false)
        @test maximum(abs.(x_prev .- x_vol[:, sub_idx])) == 0.0
        x_thr = copy(x0)
        evaluate_mesh!(
            x_thr, plan, state, 1:size(x0, 2); threaded = true, stage_a_threaded = true
        )
        @test x_thr == x_vol
    end

    @testset "Enzyme AD rules for _pushup_single! and subset IDWarp kernel" begin
        # 1. _pushup_single! Forward & Reverse AD vs central FD
        x_s = [0.0 0.5 1.0 0.2;
               0.0 0.1 0.0 0.8;
               0.0 0.0 0.3 0.2]
        topo = build_idwarp_topology(
            x_s, ones(4), [1, 2, 3, 4], 5;
            options = IDWarpOptions(leaf_size = 2, error_tol = 1.0e-3)
        )
        M_s = [SMatrix{3, 3, Float64, 9}(I) for _ in 1:4]
        b_s = [SVector{3, Float64}(0.02 * i, -0.01 * i, 0.015 * i) for i in 1:4]
        dM_s = [zero(SMatrix{3, 3, Float64, 9}) for _ in 1:4]
        db_s = [SVector{3, Float64}(0.5 * i, -0.3 * i, 0.2 * i) for i in 1:4]
        M_t = fill(SMatrix{3, 3, Float64, 9}(I), n_tree_nodes(topo.tree))
        b_t = fill(SVector{3, Float64}(0.0, 0.0, 0.0), n_tree_nodes(topo.tree))
        dM_t = zero.(M_t)
        db_t = zero.(b_t)
        Enzyme.autodiff(
            Forward,
            MeshAmoeba._pushup_single!,
            Duplicated(b_t, db_t),
            Duplicated(b_s, db_s),
            Const(topo)
        )
        h = 1.0e-6
        b_tp = zero.(b_t)
        b_tm = zero.(b_t)
        MeshAmoeba._pushup_single!(b_tp, b_s .+ h .* db_s, topo)
        MeshAmoeba._pushup_single!(b_tm, b_s .- h .* db_s, topo)
        db_fd = (b_tp .- b_tm) ./ (2 * h)
        @test maximum(maximum(abs.(db_t[i] .- db_fd[i])) for i in eachindex(b_t)) < 1.0e-9

        bar_b_t = [SVector{3, Float64}(sin(i), cos(i), 0.5 * i) for i in eachindex(b_t)]
        bar_b_s = zero.(b_s)
        Enzyme.autodiff(
            Reverse,
            MeshAmoeba._pushup_single!,
            Duplicated(b_t, copy(bar_b_t)),
            Duplicated(b_s, bar_b_s),
            Const(topo)
        )
        lhs = sum(dot(bar_b_t[i], db_t[i]) for i in eachindex(b_t))
        rhs = sum(dot(bar_b_s[i], db_s[i]) for i in eachindex(b_s))
        @test isapprox(lhs, rhs; rtol = 1.0e-11, atol = 1.0e-13)

        # 2. _eval_idwarp_tree_subset_kernel! Forward & Reverse AD vs central FD
        x_vol = [0.1 0.4 0.7 0.3 0.6;
                 0.2 0.3 0.5 0.6 0.1;
                 0.1 0.2 0.0 0.4 0.3]
        idx = [1, 3, 5]
        X_sub = zeros(3, length(idx))
        dX_sub = zeros(3, length(idx))
        MeshAmoeba._pushup_single!(M_t, M_s, topo)
        MeshAmoeba._pushup_single!(b_t, b_s, topo)
        MeshAmoeba._pushup_single!(dM_t, dM_s, topo)
        MeshAmoeba._pushup_single!(db_t, db_s, topo)
        d_xvol = zeros(3, size(x_vol, 2))
        d_xs = zeros(3, size(x_s, 2))
        Enzyme.autodiff(
            Forward,
            MeshAmoeba._eval_idwarp_tree_subset_kernel!,
            Duplicated(X_sub, dX_sub),
            Const(x_vol),
            Duplicated(x_s, d_xs),
            Duplicated(M_s, dM_s),
            Duplicated(b_s, db_s),
            Duplicated(M_t, dM_t),
            Duplicated(b_t, db_t),
            Const(topo),
            Const(idx),
            Const(false),
            Const(1)
        )
        Xp, Xm = zeros(3, length(idx)), zeros(3, length(idx))
        b_tp, b_tm = zero.(b_t), zero.(b_t)
        MeshAmoeba._pushup_single!(b_tp, b_s .+ h .* db_s, topo)
        MeshAmoeba._pushup_single!(b_tm, b_s .- h .* db_s, topo)
        MeshAmoeba._eval_idwarp_tree_subset_kernel!(
            Xp, x_vol, x_s, M_s, b_s .+ h .* db_s, M_t, b_tp, topo, idx, false, 1
        )
        MeshAmoeba._eval_idwarp_tree_subset_kernel!(
            Xm, x_vol, x_s, M_s, b_s .- h .* db_s, M_t, b_tm, topo, idx, false, 1
        )
        dX_fd = (Xp .- Xm) ./ (2 * h)
        @test maximum(abs.(dX_sub .- dX_fd)) < 1.0e-8

        X_bar = reshape(sin.(collect(1.0:length(X_sub))), size(X_sub))
        bar_M_s = zero.(M_s)
        fill!(bar_b_s, zero(SVector{3, Float64}))
        bar_M_t = zero.(M_t)
        bar_b_t2 = zero.(b_t)
        bxs = zeros(3, size(x_s, 2))
        Enzyme.autodiff(
            Reverse,
            MeshAmoeba._eval_idwarp_tree_subset_kernel!,
            Duplicated(X_sub, copy(X_bar)),
            Const(x_vol),
            Duplicated(x_s, bxs),
            Duplicated(M_s, bar_M_s),
            Duplicated(b_s, bar_b_s),
            Duplicated(M_t, bar_M_t),
            Duplicated(b_t, bar_b_t2),
            Const(topo),
            Const(idx),
            Const(false),
            Const(1)
        )
        lhs_k = sum(X_bar .* dX_sub)
        rhs_k = sum(dot(bar_b_s[i], db_s[i]) for i in eachindex(b_s)) +
                sum(dot(bar_b_t2[i], db_t[i]) for i in eachindex(b_t))
        @test isapprox(lhs_k, rhs_k; rtol = 1.0e-11, atol = 1.0e-13)
    end

    @testset "Tip-gap _evaluate_mesh_kernel! AD at alpha=0 and deformed 2D+3D" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone(
            nr = 6, tip_gap_layer = true
        )
        x0 = zone.coords
        nv = size(x0, 2)
        blk2 = create_box_ffd(
            "m2d_ad", SVector(-0.05, 0.15), SVector(0.45, 0.50), (3, 2); degrees = (2, 1)
        )
        plan = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        @test plan.has_tip_gap

        dcp2 = zeros(size(plan.cp0_2d))
        dcp2[2, :, 2] .= 1.0
        dcp2[1, 2, :] .= 0.3

        for (label, cp_scale, use_3d) in (
            ("alpha=0 (dP_2d=0)", 0.0, false),
            ("deformed 2D+3D", 0.02, true)
        )
            cp_def = plan.cp0_2d .+ cp_scale .* dcp2
            x_b = copy(plan.X_blade0)
            dx_b = zeros(size(x_b))
            if use_3d
                for j in axes(x_b, 2)
                    th_add = 0.05 * ((x_b[3, j] - 0.1) / 0.2)
                    c, s = cos(th_add), sin(th_add)
                    xb, yb = x_b[1, j], x_b[2, j]
                    x_b[1, j] = c * xb - s * yb
                    x_b[2, j] = s * xb + c * yb
                    dx_b[1, j] = -0.2 * x_b[2, j]
                    dx_b[2, j] = 0.2 * x_b[1, j]
                end
            end
            st0 = FlowpathState(plan)
            update_flowpath_state!(
                st0, plan, cp_def, use_3d ? x_b : nothing;
                has_3d_res = use_3d, has_2d_def = true
            )
            dc_psi = zero(st0.c_psi)
            dQs = zero(st0.Q_surf_res)
            dbs = zero.(st0.b_surf_res)
            dbt = zero.(st0.b_tree_res)
            if use_3d
                ift_c = MeshAmoeba._build_blade_ift_cache(plan, x_b)
                c_tmp = zero(st0.c_psi)
                Qs_tmp = copy(plan.q_surf0)
                bs_tmp = zero.(st0.b_surf_res)
                bt_tmp = zero.(st0.b_tree_res)
                Enzyme.autodiff(
                    Forward, MeshAmoeba._flowpath_blade_to_state_ift!,
                    Duplicated(c_tmp, dc_psi),
                    Duplicated(Qs_tmp, dQs),
                    Duplicated(bs_tmp, dbs),
                    Duplicated(bt_tmp, dbt),
                    Duplicated(x_b, dx_b),
                    Const(plan), Const(ift_c)
                )
            end
            idx = 1:nv
            X_out = zeros(3, nv)
            dX_out = zeros(3, nv)
            Q_buf = use_3d ? zeros(3, nv) : zeros(3, 0)
            dQ_buf = use_3d ? zeros(3, nv) : zeros(3, 0)
            Enzyme.autodiff(
                Forward, MeshAmoeba._evaluate_mesh_kernel!,
                Duplicated(X_out, dX_out),
                Duplicated(Q_buf, dQ_buf),
                Const(plan),
                Duplicated(copy(cp_def), copy(dcp2)),
                Duplicated(copy(st0.c_psi), copy(dc_psi)),
                Duplicated(copy(st0.Q_surf_res), copy(dQs)),
                Duplicated(copy(st0.b_surf_res), copy(dbs)),
                Duplicated(copy(st0.b_tree_res), copy(dbt)),
                Const(use_3d), Const(true), Const(idx), Const(false)
            )
            h_fd = 1.0e-6
            stp = FlowpathState(plan)
            stm = FlowpathState(plan)
            update_flowpath_state!(
                stp, plan, cp_def .+ h_fd .* dcp2, use_3d ? (x_b .+ h_fd .* dx_b) : nothing;
                has_3d_res = use_3d, has_2d_def = true
            )
            update_flowpath_state!(
                stm, plan, cp_def .- h_fd .* dcp2, use_3d ? (x_b .- h_fd .* dx_b) : nothing;
                has_3d_res = use_3d, has_2d_def = true
            )
            Xp = zeros(3, nv)
            Xm = zeros(3, nv)
            evaluate_mesh!(Xp, plan, stp, idx; threaded = false)
            evaluate_mesh!(Xm, plan, stm, idx; threaded = false)
            dX_fd = (Xp .- Xm) ./ (2 * h_fd)
            @test norm(dX_fd) > 1.0e-3
            @test isapprox(dX_out, dX_fd; rtol = 1.0e-5, atol = 1.0e-8)

            # Reverse AD adjoint consistency
            X_bar = reshape(sin.(collect(1.0:(3 * nv))), 3, nv)
            bar_cp = zero(cp_def)
            bar_cpsi = zero(st0.c_psi)
            bar_Qs = zero(st0.Q_surf_res)
            bar_bs = zero.(st0.b_surf_res)
            bar_bt = zero.(st0.b_tree_res)
            Enzyme.autodiff(
                Reverse, MeshAmoeba._evaluate_mesh_kernel!,
                Duplicated(zeros(3, nv), copy(X_bar)),
                Duplicated(use_3d ? zeros(3, nv) : zeros(3, 0),
                    use_3d ? zeros(3, nv) : zeros(3, 0)),
                Const(plan),
                Duplicated(copy(cp_def), bar_cp),
                Duplicated(copy(st0.c_psi), bar_cpsi),
                Duplicated(copy(st0.Q_surf_res), bar_Qs),
                Duplicated(copy(st0.b_surf_res), bar_bs),
                Duplicated(copy(st0.b_tree_res), bar_bt),
                Const(use_3d), Const(true), Const(idx), Const(false)
            )
            lhs_t = dot(X_bar, dX_out)
            rhs_t = dot(bar_cp, dcp2) + dot(bar_cpsi, dc_psi) + dot(bar_Qs, dQs) +
                    sum(dot(bar_bs[i], dbs[i]) for i in eachindex(bar_bs); init = 0.0) +
                    sum(dot(bar_bt[i], dbt[i]) for i in eachindex(bar_bt); init = 0.0)
            @test isapprox(lhs_t, rhs_t; rtol = 1.0e-10, atol = 1.0e-12)
        end
    end

    @testset "Blade-adapted folded cubic psi (zero duct S-bend & exact AD)" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone(
            nz = 7, nt = 5, nr = 6, tip_gap_layer = true
        )
        x0 = zone.coords
        nv = size(x0, 2)
        blk2 = create_box_ffd(
            "m2d_inlet", SVector(-0.05, 0.15), SVector(0.45, 0.50), (3, 2); degrees = (
                2, 1)
        )
        plan = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = vcat(inl_v, out_v), outlet_verts = Int[], n_blades = 18
        )
        @test plan.has_tip_gap
        @test plan.delta_tip0 > 0.0
        @test length(plan.a_tip0) == nv

        # Non-uniform axial + radial blade twist: folded cubic psi must stay constant
        # upstream (c_1=c_2=c_3) and downstream (c_{nu-2}=c_{nu-1}=c_{nu}) with zero ringing.
        x_b = copy(plan.X_blade0)
        for j in axes(x_b, 2)
            th_add = 0.08 * ((x_b[3, j] - 0.05) / 0.3) +
                     0.04 * (hypot(x_b[1, j], x_b[2, j]) - 0.25)
            c, s = cos(th_add), sin(th_add)
            xb, yb = x_b[1, j], x_b[2, j]
            x_b[1, j] = c * xb - s * yb
            x_b[2, j] = s * xb + c * yb
        end
        cp_def = copy(plan.cp0_2d)
        cp_def[2, :, 2] .+= 0.03
        st = FlowpathState(plan)
        update_flowpath_state!(st, plan, cp_def, x_b; has_3d_res = true, has_2d_def = true)
        nu = plan.psi_nu
        for j in 1:plan.psi_nh
            off = (j - 1) * nu
            @test st.c_psi[off + 1] ≈ st.c_psi[off + 2] atol = 1.0e-13
            @test st.c_psi[off + nu] ≈ st.c_psi[off + nu - 1] atol = 1.0e-13
            if plan.psi_nh >= 4 && (j == 2 || j == plan.psi_nh - 1)
                j_eff = j == 2 ? 1 : plan.psi_nh
                @test st.c_psi[off + 1] ≈ st.c_psi[(j_eff - 1) * nu + 1] atol = 1.0e-13
                @test st.c_psi[off + nu] ≈ st.c_psi[(j_eff - 1) * nu + nu] atol = 1.0e-13
            else
                @test st.c_psi[off + 2] ≈ st.c_psi[off + 3] atol = 1.0e-13
                @test st.c_psi[off + nu - 1] ≈ st.c_psi[off + nu - 2] atol = 1.0e-13
            end
        end
        x_def = zeros(3, nv)
        evaluate_mesh!(x_def, plan, st, 1:nv; threaded = false)
        @test all(isfinite, x_def)

        # Exact AD of _evaluate_mesh_kernel! with folded cubic psi and exact tip clearance active.
        dcp2 = zeros(size(plan.cp0_2d))
        dcp2[2, :, 2] .= 0.5
        dcp2[1, 2, :] .= 0.2
        dx_b = zeros(size(x_b))
        for j in axes(x_b, 2)
            dx_b[1, j] = -0.15 * x_b[2, j]
            dx_b[2, j] = 0.15 * x_b[1, j]
        end
        ift_c = MeshAmoeba._build_blade_ift_cache(plan, x_b)
        dc_psi = zero(st.c_psi)
        dQs = zero(st.Q_surf_res)
        dbs = zero.(st.b_surf_res)
        dbt = zero.(st.b_tree_res)
        Enzyme.autodiff(
            Forward, MeshAmoeba._flowpath_blade_to_state_ift!,
            Duplicated(zero(st.c_psi), dc_psi),
            Duplicated(copy(plan.q_surf0), dQs),
            Duplicated(zero.(st.b_surf_res), dbs),
            Duplicated(zero.(st.b_tree_res), dbt),
            Duplicated(x_b, dx_b), Const(plan), Const(ift_c)
        )
        idx = 1:nv
        dX_out = zeros(3, nv)
        Enzyme.autodiff(
            Forward, MeshAmoeba._evaluate_mesh_kernel!,
            Duplicated(zeros(3, nv), dX_out),
            Duplicated(zeros(3, nv), zeros(3, nv)),
            Const(plan),
            Duplicated(copy(cp_def), copy(dcp2)),
            Duplicated(copy(st.c_psi), copy(dc_psi)),
            Duplicated(copy(st.Q_surf_res), copy(dQs)),
            Duplicated(copy(st.b_surf_res), copy(dbs)),
            Duplicated(copy(st.b_tree_res), copy(dbt)),
            Const(true), Const(true), Const(idx), Const(false)
        )
        h_fd = 1.0e-6
        stp = FlowpathState(plan)
        stm = FlowpathState(plan)
        update_flowpath_state!(
            stp, plan, cp_def .+ h_fd .* dcp2, x_b .+ h_fd .* dx_b;
            has_3d_res = true, has_2d_def = true
        )
        update_flowpath_state!(
            stm, plan, cp_def .- h_fd .* dcp2, x_b .- h_fd .* dx_b;
            has_3d_res = true, has_2d_def = true
        )
        Xp, Xm = zeros(3, nv), zeros(3, nv)
        evaluate_mesh!(Xp, plan, stp, idx; threaded = false)
        evaluate_mesh!(Xm, plan, stm, idx; threaded = false)
        dX_fd = (Xp .- Xm) ./ (2 * h_fd)
        @test isapprox(dX_out, dX_fd; rtol = 1.0e-5, atol = 1.0e-8)

        X_bar = reshape(cos.(collect(1.0:(3 * nv))), 3, nv)
        bar_cp = zero(cp_def)
        bar_cpsi = zero(st.c_psi)
        bar_Qs = zero(st.Q_surf_res)
        bar_bs = zero.(st.b_surf_res)
        bar_bt = zero.(st.b_tree_res)
        Enzyme.autodiff(
            Reverse, MeshAmoeba._evaluate_mesh_kernel!,
            Duplicated(zeros(3, nv), copy(X_bar)),
            Duplicated(zeros(3, nv), zeros(3, nv)),
            Const(plan),
            Duplicated(copy(cp_def), bar_cp),
            Duplicated(copy(st.c_psi), bar_cpsi),
            Duplicated(copy(st.Q_surf_res), bar_Qs),
            Duplicated(copy(st.b_surf_res), bar_bs),
            Duplicated(copy(st.b_tree_res), bar_bt),
            Const(true), Const(true), Const(idx), Const(false)
        )
        lhs = dot(X_bar, dX_out)
        rhs = dot(bar_cp, dcp2) + dot(bar_cpsi, dc_psi) + dot(bar_Qs, dQs) +
              sum(dot(bar_bs[i], dbs[i]) for i in eachindex(bar_bs); init = 0.0) +
              sum(dot(bar_bt[i], dbt[i]) for i in eachindex(bar_bt); init = 0.0)
        @test isapprox(lhs, rhs; rtol = 1.0e-10, atol = 1.0e-12)
    end

    @testset "Option 1A' Inlet endwall zero spanwise slope & AD" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone(
            nr = 6, tip_gap_layer = true
        )
        x0 = zone.coords
        nv = size(x0, 2)
        blk2 = create_box_ffd(
            "m2d_1ap", SVector(-0.05, 0.15), SVector(0.45, 0.50), (3, 2); degrees = (2, 1)
        )
        plan = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        @test plan.psi_nh >= 4
        nu = plan.psi_nu
        nh = plan.psi_nh
        # Verify offline Const M_psi folds j=2->1 and j=nh-1->nh symmetrically
        # on both upstream (i=1,2) and downstream (i=nu-1,nu) duct rows.
        M = plan.M_psi
        @test size(M, 1) == nu * nh
        has_upstream_fold = all(M[1 + (2 - 1) * nu, col] == M[1, col] for col in axes(M, 2))
        @test has_upstream_fold
        for i in (1, 2, nu - 1, nu)
            for col in axes(M, 2)
                r1 = i
                r2 = i + nu
                rn1 = i + (nh - 2) * nu
                rn = i + (nh - 1) * nu
                @test M[r2, col] == M[r1, col]
                @test M[rn1, col] == M[rn, col]
            end
        end
        # Check live state evaluation preserves folded rows and passes Forward/Reverse AD
        x_b = copy(plan.X_blade0)
        dx_b = zeros(size(x_b))
        for j in axes(x_b, 2)
            th_add = 0.04 * ((x_b[3, j] - 0.1) / 0.2)
            c, s = cos(th_add), sin(th_add)
            xb, yb = x_b[1, j], x_b[2, j]
            x_b[1, j] = c * xb - s * yb
            x_b[2, j] = s * xb + c * yb
            dx_b[1, j] = -0.1 * x_b[2, j]
            dx_b[2, j] = 0.1 * x_b[1, j]
        end
        st = FlowpathState(plan)
        update_flowpath_state!(
            st, plan, plan.cp0_2d, x_b; has_3d_res = true, has_2d_def = false
        )
        c_mat = reshape(st.c_psi, nu, nh)
        for i in (1, 2, nu - 1, nu)
            @test c_mat[i, 2] == c_mat[i, 1]
            @test c_mat[i, nh - 1] == c_mat[i, nh]
        end
        # Forward AD consistency through folded M_psi
        dc_psi = zero(st.c_psi)
        dQs = zero(st.Q_surf_res)
        dbs = zero.(st.b_surf_res)
        dbt = zero.(st.b_tree_res)
        ift_c = MeshAmoeba._build_blade_ift_cache(plan, x_b)
        Enzyme.autodiff(
            Forward, MeshAmoeba._flowpath_blade_to_state_ift!,
            Duplicated(zero(st.c_psi), dc_psi),
            Duplicated(copy(plan.q_surf0), dQs),
            Duplicated(zero.(st.b_surf_res), dbs),
            Duplicated(zero.(st.b_tree_res), dbt),
            Duplicated(x_b, dx_b), Const(plan), Const(ift_c)
        )
        dc_mat = reshape(dc_psi, nu, nh)
        for i in (1, 2, nu - 1, nu)
            @test dc_mat[i, 2] == dc_mat[i, 1]
            @test dc_mat[i, nh - 1] == dc_mat[i, nh]
        end
    end

    @testset "Hermite tip remap C1 continuity when monotone limiter active" begin
        # Choose b small relative to a so tau = hypot(a, a*(1-b)/(1-a)) / (2.9*b) > 1.
        a = 0.85
        b = 0.25
        r2 = (1.0 - b) / (1.0 - a)
        tau = hypot(a, a * r2) / (2.9 * b)
        @test tau > 1.0
        @test isapprox(MeshAmoeba._hermite_tip_remap(0.0, a, b), 0.0; atol = 1.0e-14)
        @test isapprox(MeshAmoeba._hermite_tip_remap(a, a, b), b; atol = 1.0e-14)
        @test isapprox(MeshAmoeba._hermite_tip_remap(1.0, a, b), 1.0; atol = 1.0e-14)
        # Left and right one-sided derivatives at h = a must match strictly.
        dh = 1.0e-7
        d_left = (MeshAmoeba._hermite_tip_remap(a, a, b) -
                  MeshAmoeba._hermite_tip_remap(a - dh, a, b)) / dh
        d_right = (MeshAmoeba._hermite_tip_remap(a + dh, a, b) -
                   MeshAmoeba._hermite_tip_remap(a, a, b)) / dh
        @test isapprox(d_left, d_right; rtol = 1.0e-5)
        @test isapprox(d_left, r2 / tau; rtol = 1.0e-5)
        # Strictly monotone across [0, 1]
        hs = range(0.0, 1.0; length = 201)
        vals = [MeshAmoeba._hermite_tip_remap(h, a, b) for h in hs]
        @test all(diff(vals) .> 0.0)
        # Inactive limiter (tau <= 1) reduces exactly to linear on [a, 1].
        a2, b2 = 0.90, 0.88
        @test isapprox(
            MeshAmoeba._hermite_tip_remap(0.95, a2, b2),
            b2 + ((1.0 - b2) / (1.0 - a2)) * (0.95 - a2); atol = 1.0e-14
        )
    end

    @testset "Analytic _eval_ffd_d2_axis matches central FD" begin
        blk2 = create_box_ffd(
            "d2test", SVector(-0.1, 0.1), SVector(0.5, 0.6), (4, 4); degrees = (3, 3)
        )
        cp = copy(blk2.control_points)
        for j in axes(cp, 3), i in axes(cp, 2)

            u_f = (i - 1) / (size(cp, 2) - 1)
            v_f = (j - 1) / (size(cp, 3) - 1)
            cp[1, i, j] += 0.04 * sin(pi * u_f) * (0.5 + v_f)
            cp[2, i, j] += 0.05 * cos(pi * v_f) * u_f^2
        end
        blk_c = BSplineFFD{2, Float64}(
            blk2.name, blk2.degrees, blk2.knots, cp, blk2.clamped_faces
        )
        xi = SVector(0.37, 0.62)
        h = 1.0e-6
        for ax in (1, 2)
            d2_an = MeshAmoeba._eval_ffd_d2_axis(blk_c, xi, ax)
            xip = ax == 1 ? SVector(xi[1] + h, xi[2]) : SVector(xi[1], xi[2] + h)
            xim = ax == 1 ? SVector(xi[1] - h, xi[2]) : SVector(xi[1], xi[2] - h)
            _, Jp = MeshAmoeba._eval_ffd_val_and_jac(blk_c, xip)
            _, Jm = MeshAmoeba._eval_ffd_val_and_jac(blk_c, xim)
            d2_fd = (SVector(Jp[1, ax], Jp[2, ax]) - SVector(Jm[1, ax], Jm[2, ax])) / (2h)
            @test isapprox(d2_an, d2_fd; atol = 1.0e-8, rtol = 1.0e-8)
        end
    end

    @testset "Duct-local conformal circumferential phase transport & AD" begin
        nz, nt, nr = 7, 5, 6
        n_pts = nz * nt * nr
        r_hub, r_shr, z_len, dth_pitch = 0.2, 0.4, 0.6, 2.0 * pi / 18.0
        coords = Matrix{Float64}(undef, 3, n_pts)
        vid(i, j, k) = i + nz * ((j - 1) + nt * (k - 1))
        for k in 1:nr, j in 1:nt, i in 1:nz
            z = (i - 1) / (nz - 1) * z_len
            s = (k - 1) / (nr - 1)
            r = r_hub + (r_shr - r_hub) * s
            # Introduce nonzero baseline outlet circumferential lean (~8 deg) and zero at inlet.
            th_lean = 0.05 * ((i - 1) / (nz - 1))^2 * s
            th = (j - 1) / (nt - 1) * dth_pitch + th_lean
            v = vid(i, j, k)
            coords[1, v] = r * cos(th)
            coords[2, v] = r * sin(th)
            coords[3, v] = z
        end
        function _qp(name::String, quads::Vector{NTuple{4, Int}})
            ft = fill(CGNS_QUAD_4, length(quads))
            fn = Int[]
            fo = Int[1]
            for q in quads
                append!(fn, q)
                push!(fo, length(fn) + 1)
            end
            return BoundaryPatch(name, ft, fn, fo)
        end
        hub_q = [(vid(i, j, 1), vid(i + 1, j, 1), vid(i + 1, j + 1, 1), vid(i, j + 1, 1))
                 for j in 1:(nt - 1) for i in 1:(nz - 1)]
        shr_q = [(vid(i, j, nr), vid(i + 1, j, nr),
                     vid(i + 1, j + 1, nr), vid(i, j + 1, nr))
                 for j in 1:(nt - 1) for i in 1:(nz - 1)]
        inl_q = [(vid(1, j, k), vid(1, j + 1, k), vid(1, j + 1, k + 1), vid(1, j, k + 1))
                 for k in 1:(nr - 1) for j in 1:(nt - 1)]
        out_q = [(vid(nz, j, k), vid(nz, j + 1, k),
                     vid(nz, j + 1, k + 1), vid(nz, j, k + 1))
                 for k in 1:(nr - 1) for j in 1:(nt - 1)]
        pl_q = [(vid(i, 1, k), vid(i + 1, 1, k), vid(i + 1, 1, k + 1), vid(i, 1, k + 1))
                for k in 1:(nr - 1) for i in 1:(nz - 1)]
        ph_q = [(vid(i, nt, k), vid(i + 1, nt, k),
                    vid(i + 1, nt, k + 1), vid(i, nt, k + 1))
                for k in 1:(nr - 1) for i in 1:(nz - 1)]
        jb = div(nt + 1, 2)
        bl_q = [(vid(i, jb, k), vid(i + 1, jb, k),
                    vid(i + 1, jb, k + 1), vid(i, jb, k + 1))
                for k in 1:(nr - 1) for i in 3:(nz - 3)]
        patches = Dict{String, BoundaryPatch}(
            "hub" => _qp("hub", hub_q),
            "shroud" => _qp("shroud", shr_q),
            "inlet" => _qp("inlet", inl_q),
            "outlet" => _qp("outlet", out_q),
            "per_low" => _qp("per_low", pl_q),
            "per_high" => _qp("per_high", ph_q),
            "blade" => _qp("blade", bl_q)
        )
        zone = UnstructuredZone("z_cut", coords, UInt8[], Int[], Int[1], patches)
        hub_v = sort!(unique!(Int[vid(i, j, 1) for j in 1:nt for i in 1:nz]))
        shr_v = sort!(unique!(Int[vid(i, j, nr) for j in 1:nt for i in 1:nz]))
        inl_v = sort!(unique!(Int[vid(1, j, k) for k in 1:nr for j in 1:nt]))
        out_v = sort!(unique!(Int[vid(nz, j, k) for k in 1:nr for j in 1:nt]))
        blade_v = sort!(unique!(Int[vid(i, jb, k) for k in 1:nr for i in 3:(nz - 2)]))

        blk2 = create_box_ffd(
            "m2d_cut", SVector(-0.05, 0.15), SVector(0.65, 0.45), (4, 2); degrees = (2, 1)
        )
        plan_cut = build_flowpath_plan(
            zone, coords, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18,
            periodic_patch_names = ["per_low", "per_high"]
        )
        plan_nocut = build_flowpath_plan(
            zone, coords, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        @test length(plan_cut.phase_transport.traces) == 2
        @test plan_cut.phase_transport.total_len == 2 * nr

        # 1. Exact alpha = 0 identity
        st0 = FlowpathState(plan_cut)
        x_id = similar(coords)
        evaluate_mesh!(x_id, plan_cut, st0, 1:n_pts; threaded = false)
        @test maximum(abs.(x_id .- coords)) == 0.0

        # 1b. Pure-3D deformation (has_2d_def = false) skips metric phase transport identically
        x_b_pure = copy(plan_cut.X_blade0)
        for k in axes(x_b_pure, 2)
            dth = 0.08 * ((x_b_pure[3, k] / z_len) - 0.5)
            s, c = sincos(dth)
            xb, yb = x_b_pure[1, k], x_b_pure[2, k]
            x_b_pure[1, k] = c * xb - s * yb
            x_b_pure[2, k] = s * xb + c * yb
        end
        st_c3 = FlowpathState(plan_cut)
        st_n3 = FlowpathState(plan_nocut)
        update_flowpath_state!(
            st_c3, plan_cut, plan_cut.cp0_2d, x_b_pure; has_3d_res = true, has_2d_def = false
        )
        update_flowpath_state!(
            st_n3, plan_nocut, plan_nocut.cp0_2d, x_b_pure; has_3d_res = true, has_2d_def = false
        )
        x_c3 = similar(coords)
        x_n3 = similar(coords)
        evaluate_mesh!(x_c3, plan_cut, st_c3, 1:n_pts; threaded = false)
        evaluate_mesh!(x_n3, plan_nocut, st_n3, 1:n_pts; threaded = false)
        @test x_c3 == x_n3

        # Large radial expansion (~3.5x radius at exit) + 3D blade twist
        cp_def = copy(plan_cut.cp0_2d)
        for j in axes(cp_def, 3), i in 3:size(cp_def, 2)

            cp_def[2, i, j] += 0.55 * ((i - 2) / (size(cp_def, 2) - 2))
        end
        x_b = copy(plan_cut.X_blade0)
        for k in axes(x_b, 2)
            dth = 0.08 * ((x_b[3, k] / z_len) - 0.5)
            s, c = sincos(dth)
            xb, yb = x_b[1, k], x_b[2, k]
            x_b[1, k] = c * xb - s * yb
            x_b[2, k] = s * xb + c * yb
        end
        st_c = FlowpathState(plan_cut)
        st_n = FlowpathState(plan_nocut)
        update_flowpath_state!(
            st_c, plan_cut, cp_def, x_b; has_3d_res = true, has_2d_def = true)
        update_flowpath_state!(
            st_n, plan_nocut, cp_def, x_b; has_3d_res = true, has_2d_def = true)
        x_c = similar(coords)
        x_n = similar(coords)
        evaluate_mesh!(x_c, plan_cut, st_c, 1:n_pts; threaded = false)
        evaluate_mesh!(x_n, plan_nocut, st_n, 1:n_pts; threaded = false)

        # 2. Zero blade displacement relative to uncorrected Stage 1
        @test maximum(abs.(x_c[:, blade_v] .- x_n[:, blade_v])) == 0.0

        # 3. Exact rotational periodicity on inlet & outlet
        cp_p, sp_p = cos(dth_pitch), sin(dth_pitch)
        R_p = SMatrix{3, 3, Float64}(cp_p, sp_p, 0.0, -sp_p, cp_p, 0.0, 0.0, 0.0, 1.0)
        for i in (1, nz), k in 1:nr

            p_lo = SVector(x_c[1, vid(i, 1, k)], x_c[2, vid(i, 1, k)], x_c[3, vid(i, 1, k)])
            p_hi = SVector(x_c[1, vid(i, nt, k)], x_c[2, vid(i, nt, k)], x_c[3, vid(i, nt, k)])
            @test norm(p_hi - R_p * p_lo) < 1.0e-12
        end

        # 4. Bitwise Preview == Volume parity on outlet subset
        x_sub = Matrix{Float64}(undef, 3, length(out_v))
        evaluate_mesh!(x_sub, plan_cut, st_c, out_v; threaded = false)
        @test x_sub == x_c[:, out_v]

        # 5. Significant outlet skew reduction vs uncorrected
        function _max_quad_dev(M, quads)
            md = 0.0
            for q in quads, kk in 1:4

                p0 = SVector(M[1, q[kk]], M[2, q[kk]], M[3, q[kk]])
                p1 = SVector(M[1, q[mod1(kk + 1, 4)]], M[2, q[mod1(kk + 1, 4)]], M[3, q[mod1(
                    kk +
                    1, 4)]])
                p2 = SVector(M[1, q[mod1(kk - 1, 4)]], M[2, q[mod1(kk - 1, 4)]], M[3, q[mod1(
                    kk -
                    1, 4)]])
                e1 = p1 - p0
                e2 = p2 - p0
                md = max(md, abs(acosd(clamp(dot(e1 / norm(e1), e2 / norm(e2)), -1.0, 1.0)) -
                                 90.0))
            end
            return md
        end
        dev0 = _max_quad_dev(coords, out_q)
        dev_n = _max_quad_dev(x_n, out_q)
        dev_c = _max_quad_dev(x_c, out_q)
        @test dev_n > dev0 + 3.0
        @test dev_c < dev0 + 1.0

        # 6. Exact Enzyme Forward & Reverse AD matching central FD
        vol_idx = 1:n_pts
        dcp2 = zeros(size(cp_def))
        for j in axes(dcp2, 3), i in axes(dcp2, 2)

            dcp2[1, i, j] = 0.02 * sin(0.7 * i + 0.3 * j)
            dcp2[2, i, j] = 0.03 * cos(0.5 * i - 0.9 * j)
        end
        dc_psi = [0.01 * sin(0.4 * i) for i in eachindex(st_c.c_psi)]
        dQs = [0.005 * cos(0.3 * a + 0.2 * b) for a in 1:3, b in axes(st_c.Q_surf_res, 2)]
        dbs = [SVector(0.002 * sin(0.5 * i), 0.003 * cos(0.4 * i), 0.001 * sin(0.7 * i))
               for i in eachindex(st_c.b_surf_res)]
        dbt = [SVector(0.001 * cos(0.3 * i), 0.002 * sin(0.2 * i), 0.001 * cos(0.6 * i))
               for i in eachindex(st_c.b_tree_res)]
        X_fwd = similar(coords)
        dX_fwd = zeros(size(coords))
        Q_buf = Matrix{Float64}(undef, 3, n_pts)
        dQ_buf = zeros(3, n_pts)
        Enzyme.autodiff(
            Forward, MeshAmoeba._evaluate_mesh_kernel!,
            Duplicated(X_fwd, dX_fwd),
            Duplicated(Q_buf, dQ_buf),
            Const(plan_cut),
            Duplicated(copy(cp_def), copy(dcp2)),
            Duplicated(copy(st_c.c_psi), copy(dc_psi)),
            Duplicated(copy(st_c.Q_surf_res), copy(dQs)),
            Duplicated(copy(st_c.b_surf_res), copy(dbs)),
            Duplicated(copy(st_c.b_tree_res), copy(dbt)),
            Const(true), Const(true),
            Const(vol_idx), Const(false)
        )
        eps_fd = 1.0e-7
        Xp = similar(coords)
        Xm = similar(coords)
        Qp = Matrix{Float64}(undef, 3, n_pts)
        Qm = Matrix{Float64}(undef, 3, n_pts)
        MeshAmoeba._evaluate_mesh_kernel!(
            Xp, Qp, plan_cut, cp_def .+ eps_fd .* dcp2, st_c.c_psi .+ eps_fd .* dc_psi,
            st_c.Q_surf_res .+ eps_fd .* dQs, st_c.b_surf_res .+ eps_fd .* dbs,
            st_c.b_tree_res .+ eps_fd .* dbt, true, true, vol_idx, false
        )
        MeshAmoeba._evaluate_mesh_kernel!(
            Xm, Qm, plan_cut, cp_def .- eps_fd .* dcp2, st_c.c_psi .- eps_fd .* dc_psi,
            st_c.Q_surf_res .- eps_fd .* dQs, st_c.b_surf_res .- eps_fd .* dbs,
            st_c.b_tree_res .- eps_fd .* dbt, true, true, vol_idx, false
        )
        dX_fd = (Xp .- Xm) ./ (2 * eps_fd)
        @test norm(dX_fwd .- dX_fd) / max(norm(dX_fd), 1.0e-12) < 1.0e-6

        X_bar = [sin(0.13 * a + 0.29 * b) for a in 1:3, b in 1:n_pts]
        bar_cp = zeros(size(cp_def))
        bar_cpsi = zeros(size(st_c.c_psi))
        bar_Qs = zeros(size(st_c.Q_surf_res))
        bar_bs = zero.(st_c.b_surf_res)
        bar_bt = zero.(st_c.b_tree_res)
        Enzyme.autodiff(
            Reverse, MeshAmoeba._evaluate_mesh_kernel!,
            Duplicated(similar(coords), copy(X_bar)),
            Duplicated(Matrix{Float64}(undef, 3, n_pts), zeros(3, n_pts)),
            Const(plan_cut),
            Duplicated(copy(cp_def), bar_cp),
            Duplicated(copy(st_c.c_psi), bar_cpsi),
            Duplicated(copy(st_c.Q_surf_res), bar_Qs),
            Duplicated(copy(st_c.b_surf_res), bar_bs),
            Duplicated(copy(st_c.b_tree_res), bar_bt),
            Const(true), Const(true),
            Const(vol_idx), Const(false)
        )
        lhs = dot(X_bar, dX_fwd)
        rhs = dot(bar_cp, dcp2) + dot(bar_cpsi, dc_psi) + dot(bar_Qs, dQs) +
              sum(dot(bar_bs[i], dbs[i]) for i in eachindex(bar_bs); init = 0.0) +
              sum(dot(bar_bt[i], dbt[i]) for i in eachindex(bar_bt); init = 0.0)
        @test isapprox(lhs, rhs; rtol = 1.0e-10, atol = 1.0e-12)
    end

    @testset "io_fixed_verts Pins Swirl Strictly vs Sliding I/O + Enzyme AD" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone(;
            nz = 7, nt = 5, nr = 5
        )
        x0 = zone.coords
        n_pts = size(x0, 2)
        blk2 = create_box_ffd(
            "m2d", SVector(-0.05, 0.15), SVector(0.45, 0.45), (3, 2); degrees = (2, 1)
        )
        plan_slide = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18
        )
        plan_fix = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = Int[], outlet_verts = out_v,
            io_fixed_verts = inl_v, n_blades = 18
        )
        @test all(v -> plan_fix.s_th[v] == 0.0, inl_v)
        @test all(v -> plan_fix.s_th[v] == 1.0, blade_v)
        @test all(==(1.0), plan_slide.s_th)

        # Rigid blade twist induces nonzero swirl on sliding inlet but exact 0 on fixed inlet.
        dth_tw = 0.06
        x_b_rot = copy(plan_fix.X_blade0)
        c, s = cos(dth_tw), sin(dth_tw)
        for j in axes(x_b_rot, 2)
            xb, yb = x_b_rot[1, j], x_b_rot[2, j]
            x_b_rot[1, j] = c * xb - s * yb
            x_b_rot[2, j] = s * xb + c * yb
        end
        st_s = FlowpathState(plan_slide)
        st_f = FlowpathState(plan_fix)
        update_flowpath_state!(
            st_s, plan_slide, copy(plan_slide.cp0_2d), x_b_rot;
            has_3d_res = true, has_2d_def = false
        )
        update_flowpath_state!(
            st_f, plan_fix, copy(plan_fix.cp0_2d), x_b_rot;
            has_3d_res = true, has_2d_def = false
        )
        x_s = similar(x0)
        x_f = similar(x0)
        evaluate_mesh!(x_s, plan_slide, st_s, 1:n_pts; threaded = false)
        evaluate_mesh!(x_f, plan_fix, st_f, 1:n_pts; threaded = false)
        max_dth_slide = maximum(
            abs(rem2pi(atan(x_s[2, v], x_s[1, v]) - atan(x0[2, v], x0[1, v]), RoundNearest))
        for v in inl_v
        )
        max_dth_fix = maximum(
            abs(rem2pi(atan(x_f[2, v], x_f[1, v]) - atan(x0[2, v], x0[1, v]), RoundNearest))
        for v in inl_v
        )
        @test max_dth_slide > 0.02
        @test max_dth_fix < 1.0e-14

        # Enzyme Forward & Reverse AD parity with non-empty io_fixed_verts.
        vol_idx = 1:n_pts
        cp_def = copy(plan_fix.cp0_2d)
        dcp2 = zeros(size(cp_def))
        for j in axes(dcp2, 3), i in axes(dcp2, 2)

            dcp2[1, i, j] = 0.015 * sin(0.7 * i + 0.3 * j)
            dcp2[2, i, j] = 0.02 * cos(0.5 * i - 0.9 * j)
        end
        dc_psi = [0.01 * sin(0.4 * i) for i in eachindex(st_f.c_psi)]
        dQs = [0.004 * cos(0.3 * a + 0.2 * b) for a in 1:3, b in axes(st_f.Q_surf_res, 2)]
        dbs = [SVector(0.002 * sin(0.5 * i), 0.003 * cos(0.4 * i), 0.001 * sin(0.7 * i))
               for i in eachindex(st_f.b_surf_res)]
        dbt = [SVector(0.001 * cos(0.3 * i), 0.002 * sin(0.2 * i), 0.001 * cos(0.6 * i))
               for i in eachindex(st_f.b_tree_res)]
        X_fwd = similar(x0)
        dX_fwd = zeros(size(x0))
        Q_buf = Matrix{Float64}(undef, 3, n_pts)
        dQ_buf = zeros(3, n_pts)
        Enzyme.autodiff(
            Forward, MeshAmoeba._evaluate_mesh_kernel!,
            Duplicated(X_fwd, dX_fwd),
            Duplicated(Q_buf, dQ_buf),
            Const(plan_fix),
            Duplicated(copy(cp_def), copy(dcp2)),
            Duplicated(copy(st_f.c_psi), copy(dc_psi)),
            Duplicated(copy(st_f.Q_surf_res), copy(dQs)),
            Duplicated(copy(st_f.b_surf_res), copy(dbs)),
            Duplicated(copy(st_f.b_tree_res), copy(dbt)),
            Const(true), Const(true),
            Const(vol_idx), Const(false)
        )
        eps_fd = 1.0e-7
        Xp = similar(x0)
        Xm = similar(x0)
        Qp = Matrix{Float64}(undef, 3, n_pts)
        Qm = Matrix{Float64}(undef, 3, n_pts)
        MeshAmoeba._evaluate_mesh_kernel!(
            Xp, Qp, plan_fix, cp_def .+ eps_fd .* dcp2, st_f.c_psi .+ eps_fd .* dc_psi,
            st_f.Q_surf_res .+ eps_fd .* dQs, st_f.b_surf_res .+ eps_fd .* dbs,
            st_f.b_tree_res .+ eps_fd .* dbt, true, true, vol_idx, false
        )
        MeshAmoeba._evaluate_mesh_kernel!(
            Xm, Qm, plan_fix, cp_def .- eps_fd .* dcp2, st_f.c_psi .- eps_fd .* dc_psi,
            st_f.Q_surf_res .- eps_fd .* dQs, st_f.b_surf_res .- eps_fd .* dbs,
            st_f.b_tree_res .- eps_fd .* dbt, true, true, vol_idx, false
        )
        dX_fd = (Xp .- Xm) ./ (2 * eps_fd)
        @test norm(dX_fwd .- dX_fd) / max(norm(dX_fd), 1.0e-12) < 1.0e-6

        X_bar = [sin(0.13 * a + 0.29 * b) for a in 1:3, b in 1:n_pts]
        bar_cp = zeros(size(cp_def))
        bar_cpsi = zeros(size(st_f.c_psi))
        bar_Qs = zeros(size(st_f.Q_surf_res))
        bar_bs = zero.(st_f.b_surf_res)
        bar_bt = zero.(st_f.b_tree_res)
        Enzyme.autodiff(
            Reverse, MeshAmoeba._evaluate_mesh_kernel!,
            Duplicated(similar(x0), copy(X_bar)),
            Duplicated(Matrix{Float64}(undef, 3, n_pts), zeros(3, n_pts)),
            Const(plan_fix),
            Duplicated(copy(cp_def), bar_cp),
            Duplicated(copy(st_f.c_psi), bar_cpsi),
            Duplicated(copy(st_f.Q_surf_res), bar_Qs),
            Duplicated(copy(st_f.b_surf_res), bar_bs),
            Duplicated(copy(st_f.b_tree_res), bar_bt),
            Const(true), Const(true),
            Const(vol_idx), Const(false)
        )
        lhs = dot(X_bar, dX_fwd)
        rhs = dot(bar_cp, dcp2) + dot(bar_cpsi, dc_psi) + dot(bar_Qs, dQs) +
              sum(dot(bar_bs[i], dbs[i]) for i in eachindex(bar_bs); init = 0.0) +
              sum(dot(bar_bt[i], dbt[i]) for i in eachindex(bar_bt); init = 0.0)
        @test isapprox(lhs, rhs; rtol = 1.0e-10, atol = 1.0e-12)
    end

    @testset "FlowpathPlan respects idw_options.pushup_mode" begin
        zone, blade_v, hub_v, shr_v, inl_v, out_v, _ = _make_test_annulus_zone()
        x0 = zone.coords
        blk2 = create_box_ffd(
            "m2d", SVector(-0.05, 0.15), SVector(0.45, 0.45), (3, 2); degrees = (2, 1)
        )
        plan_aw = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18,
            idw_options = IDWarpOptions(pushup_mode = :area_weighted)
        )
        plan_uw = build_flowpath_plan(
            zone, x0, blk2, cs;
            blade_verts = blade_v, blade_patch_names = ["blade"],
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = inl_v, outlet_verts = out_v, n_blades = 18,
            idw_options = IDWarpOptions(pushup_mode = :unweighted)
        )
        @test plan_aw.idw_topo.pushup_mode === :area_weighted
        @test plan_uw.idw_topo.pushup_mode === :unweighted
    end
end
