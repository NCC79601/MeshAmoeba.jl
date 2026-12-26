using Test
using MeshAmoeba
using StaticArrays
using LinearAlgebra
using Enzyme

function _make_hex_cube_zone(nx::Int = 4, ny::Int = 4, nz::Int = 4; stretch_y::Bool = false)
    nv = nx * ny * nz
    coords = Matrix{Float64}(undef, 3, nv)
    vid(i, j, k) = i + nx * ((j - 1) + ny * (k - 1))
    for k in 1:nz, j in 1:ny, i in 1:nx
        x = (i - 1) / (nx - 1)
        s = (j - 1) / (ny - 1)
        y = stretch_y ? s^1.8 : s
        z = (k - 1) / (nz - 1)
        v = vid(i, j, k)
        coords[1, v] = x
        coords[2, v] = y
        coords[3, v] = z
    end
    types = UInt8[]
    nodes = Int[]
    offs = Int[1]
    for k in 1:(nz - 1), j in 1:(ny - 1), i in 1:(nx - 1)
        push!(types, CGNS_HEXA_8)
        append!(nodes,
            (
                vid(i, j, k), vid(i + 1, j, k), vid(i + 1, j + 1, k), vid(i, j + 1, k),
                vid(i, j, k + 1), vid(i + 1, j, k + 1), vid(i + 1, j + 1, k + 1),
                vid(i, j + 1, k + 1)
            ))
        push!(offs, length(nodes) + 1)
    end
    function _qp(name, qs)
        fn = Int[]
        fo = Int[1]
        for q in qs
            append!(fn, q)
            push!(fo, length(fn) + 1)
        end
        return BoundaryPatch(name, fill(CGNS_QUAD_4, length(qs)), fn, fo)
    end
    ymin_q = [(vid(i, 1, k), vid(i + 1, 1, k), vid(i + 1, 1, k + 1), vid(i, 1, k + 1))
              for k in 1:(nz - 1), i in 1:(nx - 1)]
    ymax_q = [(vid(i, ny, k), vid(i, ny, k + 1), vid(i + 1, ny, k + 1), vid(i + 1, ny, k))
              for k in 1:(nz - 1), i in 1:(nx - 1)]
    xmin_q = [(vid(1, j, k), vid(1, j, k + 1), vid(1, j + 1, k + 1), vid(1, j + 1, k))
              for k in 1:(nz - 1), j in 1:(ny - 1)]
    xmax_q = [(vid(nx, j, k), vid(nx, j + 1, k), vid(nx, j + 1, k + 1), vid(nx, j, k + 1))
              for k in 1:(nz - 1), j in 1:(ny - 1)]
    zmin_q = [(vid(i, j, 1), vid(i, j + 1, 1), vid(i + 1, j + 1, 1), vid(i + 1, j, 1))
              for j in 1:(ny - 1), i in 1:(nx - 1)]
    zmax_q = [(vid(i, j, nz), vid(i + 1, j, nz), vid(i + 1, j + 1, nz), vid(i, j + 1, nz))
              for j in 1:(ny - 1), i in 1:(nx - 1)]
    patches = Dict{String, BoundaryPatch}(
        "wall_y0" => _qp("wall_y0", vec(ymin_q)),
        "wall_y1" => _qp("wall_y1", vec(ymax_q)),
        "x0" => _qp("x0", vec(xmin_q)),
        "x1" => _qp("x1", vec(xmax_q)),
        "z0" => _qp("z0", vec(zmin_q)),
        "z1" => _qp("z1", vec(zmax_q))
    )
    zone = UnstructuredZone("cube", coords, types, nodes, offs, patches)
    wall_v = sort!(unique!(vcat(patches["wall_y0"].face_nodes, patches["wall_y1"].face_nodes)))
    return zone, wall_v, vid
end

function _make_periodic_annulus_zone(; nz::Int = 4, nt::Int = 4, nr::Int = 4, n_blades::Int = 12)
    dth = 2pi / n_blades
    nv = nz * nt * nr
    coords = Matrix{Float64}(undef, 3, nv)
    vid(i, j, k) = i + nz * ((j - 1) + nt * (k - 1))
    for k in 1:nr, j in 1:nt, i in 1:nz
        z = (i - 1) / (nz - 1) * 0.2
        th = (j - 1) / (nt - 1) * dth
        r = 0.2 + (k - 1) / (nr - 1) * 0.1
        v = vid(i, j, k)
        coords[1, v] = r * cos(th)
        coords[2, v] = r * sin(th)
        coords[3, v] = z
    end
    types = UInt8[]
    nodes = Int[]
    offs = Int[1]
    for k in 1:(nr - 1), j in 1:(nt - 1), i in 1:(nz - 1)
        push!(types, CGNS_HEXA_8)
        append!(nodes,
            (
                vid(i, j, k), vid(i + 1, j, k), vid(i + 1, j + 1, k), vid(i, j + 1, k),
                vid(i, j, k + 1), vid(i + 1, j, k + 1), vid(i + 1, j + 1, k + 1),
                vid(i, j + 1, k + 1)
            ))
        push!(offs, length(nodes) + 1)
    end
    function _qp(name, qs)
        fn = Int[]
        fo = Int[1]
        for q in qs
            append!(fn, q)
            push!(fo, length(fn) + 1)
        end
        return BoundaryPatch(name, fill(CGNS_QUAD_4, length(qs)), fn, fo)
    end
    hub_q = [(vid(i, j, 1), vid(i + 1, j, 1), vid(i + 1, j + 1, 1), vid(i, j + 1, 1))
             for j in 1:(nt - 1), i in 1:(nz - 1)]
    shr_q = [(vid(i, j, nr), vid(i, j + 1, nr), vid(i + 1, j + 1, nr), vid(i + 1, j, nr))
             for j in 1:(nt - 1), i in 1:(nz - 1)]
    inl_q = [(vid(1, j, k), vid(1, j + 1, k), vid(1, j + 1, k + 1), vid(1, j, k + 1))
             for k in 1:(nr - 1), j in 1:(nt - 1)]
    out_q = [(vid(nz, j, k), vid(nz, j, k + 1), vid(nz, j + 1, k + 1), vid(nz, j + 1, k))
             for k in 1:(nr - 1), j in 1:(nt - 1)]
    plo_q = [(vid(i, 1, k), vid(i, 1, k + 1), vid(i + 1, 1, k + 1), vid(i + 1, 1, k))
             for k in 1:(nr - 1), i in 1:(nz - 1)]
    phi_q = [(vid(i, nt, k), vid(i + 1, nt, k), vid(i + 1, nt, k + 1), vid(i, nt, k + 1))
             for k in 1:(nr - 1), i in 1:(nz - 1)]
    patches = Dict{String, BoundaryPatch}(
        "Hub" => _qp("Hub", vec(hub_q)),
        "Shroud" => _qp("Shroud", vec(shr_q)),
        "Inlet" => _qp("Inlet", vec(inl_q)),
        "Outlet" => _qp("Outlet", vec(out_q)),
        "PerLow" => _qp("PerLow", vec(plo_q)),
        "PerHigh" => _qp("PerHigh", vec(phi_q))
    )
    zone = UnstructuredZone("annulus", coords, types, nodes, offs, patches)
    wall_v = sort!(unique!(vcat(patches["Hub"].face_nodes, patches["Shroud"].face_nodes)))
    return zone, wall_v, vid
end

@testset "Mesh Optimization: Post-Smoothing & IFT Enzyme AD" begin
    @testset "Baseline Identity & Outer Boundary Exactness" begin
        zone, wall_v, vid = _make_hex_cube_zone(4, 4, 4; stretch_y = true)
        X0 = copy(zone.coords)
        opts = PostSmoothingOptions(enabled = true, grad_tol = 1.0e-10)
        plan = build_post_smoothing_plan(zone, X0, wall_v; opts = opts)
        @test plan.n_free == 8

        X_out = similar(X0)
        post_smooth_mesh!(X_out, X0, plan, opts)
        @test maximum(abs.(X_out .- X0)) < 1.0e-14

        # Disabled toggle is exact copy
        opts_off = PostSmoothingOptions(enabled = false)
        XA = copy(X0)
        XA[1, vid(2, 2, 2)] += 0.1
        post_smooth_mesh!(X_out, XA, plan, opts_off)
        @test X_out == XA
    end

    @testset "Fixed-Scale Corner-Det Gradient, Exact HVP & Untangling" begin
        # 1. Verify normalized corner determinant gradient and HVP against central FD
        pa = SVector(0.0, 0.0, 0.0)
        pb = SVector(1.2, 0.1, 0.0)
        pc = SVector(0.2, 0.9, 0.1)
        pd = SVector(0.1, 0.2, 0.8)
        sc_den = 1.0 / (norm(pb - pa) * norm(pc - pa) * norm(pd - pa))
        tau, gt, e1, e2, e3 = MeshAmoeba._mo_norm_det_val_grad(pa, pb, pc, pd, sc_den)
        h = 1.0e-6
        va = SVector(0.1, -0.2, 0.3)
        vb = SVector(-0.3, 0.2, 0.1)
        vc = SVector(0.2, 0.4, -0.1)
        vd = SVector(-0.1, -0.3, 0.2)
        tp, _, _ = MeshAmoeba._mo_norm_det_val_grad(
            pa + h * va, pb + h * vb, pc + h * vc, pd + h * vd, sc_den
        )
        tm, _, _ = MeshAmoeba._mo_norm_det_val_grad(
            pa - h * va, pb - h * vb, pc - h * vc, pd - h * vd, sc_den
        )
        dtau_fd = (tp - tm) / (2 * h)
        dtau_an = dot(gt[1], va) + dot(gt[2], vb) + dot(gt[3], vc) + dot(gt[4], vd)
        @test isapprox(dtau_an, dtau_fd; rtol = 1.0e-8)

        dphi = -2.5
        d2phi = 7.3
        hc = MeshAmoeba._mo_norm_det_hvp_corner(
            e1, e2, e3, vb - va, vc - va, vd - va, gt, sc_den, dphi, d2phi
        )
        _, gtp, _ = MeshAmoeba._mo_norm_det_val_grad(
            pa + h * va, pb + h * vb, pc + h * vc, pd + h * vd, sc_den
        )
        _, gtm, _ = MeshAmoeba._mo_norm_det_val_grad(
            pa - h * va, pb - h * vb, pc - h * vc, pd - h * vd, sc_den
        )
        dtau_d = dtau_an
        for k in 1:4
            h_fd = d2phi * dtau_d * gt[k] + dphi * (gtp[k] - gtm[k]) / (2 * h)
            @test isapprox(hc[k], h_fd; rtol = 1.0e-6, atol = 1.0e-9)
        end

        # 2. Severely inverted interior node must untangle cleanly to 0 inv / 0 negSJ
        zone, wall_v, vid = _make_hex_cube_zone(4, 4, 4)
        X0 = copy(zone.coords)
        opts = PostSmoothingOptions(
            enabled = true, target_scaled_jacobian = 0.25, untangle_weight = 200.0,
            grad_tol = 1.0e-9, max_newton_iter = 40
        )
        plan = build_post_smoothing_plan(zone, X0, wall_v; opts = opts)
        XA = copy(X0)
        # Push an interior vertex far past the opposite face to invert adjacent hexes
        XA[1, vid(2, 2, 2)] = 1.8
        z_bad = UnstructuredZone(
            "bad", XA, zone.cell_types, zone.cell_nodes, zone.cell_offsets, zone.patches)
        @test compute_zone_quality(z_bad).n_inverted > 0
        @test compute_zone_quality(z_bad).n_negative_jacobian > 0

        X_out = similar(XA)
        post_smooth_mesh!(X_out, XA, plan, opts)
        z_ok = UnstructuredZone(
            "ok", X_out, zone.cell_types, zone.cell_nodes, zone.cell_offsets, zone.patches)
        q_ok = compute_zone_quality(z_ok)
        @test q_ok.n_inverted == 0
        @test q_ok.n_negative_jacobian == 0
        @test hex_bernstein_validity(z_ok)[2] == 0
        # Outer boundary nodes must stay bit-exact at XA
        for (_, pv) in zone.patches, v in pv.face_nodes

            @test X_out[:, v] == XA[:, v]
        end
    end

    @testset "Forward & Reverse IFT Enzyme AD (Fixed + Interior Periodic Aliasing)" begin
        # 1. Fixed-boundary stretched cube with active E_det untangling
        zone, wall_v, vid = _make_hex_cube_zone(4, 4, 4; stretch_y = true)
        X0 = copy(zone.coords)
        opts = PostSmoothingOptions(
            enabled = true, target_scaled_jacobian = 0.25, untangle_weight = 150.0,
            grad_tol = 1.0e-10, max_newton_iter = 40
        )
        plan = build_post_smoothing_plan(zone, X0, wall_v; opts = opts)
        XA = copy(X0)
        # Deform wall slightly so M_f != I_3 and push interior so E_det is active
        for v in zone.patches["wall_y1"].face_nodes
            XA[1, v] += 0.08 * XA[3, v]
            XA[2, v] += 0.05 * sin(pi * XA[1, v])
        end
        XA[1, vid(2, 2, 2)] += 0.18
        dXA = reshape(0.1 .* sin.(collect(1.0:length(XA))), size(XA))

        X_out = similar(XA)
        dX_out = zeros(size(XA))
        Enzyme.autodiff(
            Forward, MeshAmoeba._post_smooth_kernel!,
            Duplicated(X_out, dX_out),
            Duplicated(copy(XA), copy(dXA)),
            Const(plan), Const(opts)
        )
        h_fd = 1.0e-6
        Xp = similar(XA)
        Xm = similar(XA)
        post_smooth_mesh!(Xp, XA .+ h_fd .* dXA, plan, opts)
        post_smooth_mesh!(Xm, XA .- h_fd .* dXA, plan, opts)
        dX_fd = (Xp .- Xm) ./ (2 * h_fd)
        @test norm(dX_fd) > 1.0e-2
        @test isapprox(dX_out, dX_fd; rtol = 1.0e-4, atol = 1.0e-6)

        X_bar = reshape(cos.(collect(1.0:length(XA))), size(XA))
        XA_bar = zeros(size(XA))
        Enzyme.autodiff(
            Reverse, MeshAmoeba._post_smooth_kernel!,
            Duplicated(similar(XA), copy(X_bar)),
            Duplicated(copy(XA), XA_bar),
            Const(plan), Const(opts)
        )
        @test isapprox(dot(X_bar, dX_out), dot(XA_bar, dXA); rtol = 1.0e-7, atol = 1.0e-10)

        # 2. Interior-only periodic rotational aliasing on cylindrical annulus
        cs = CylindricalCoordSystem(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0))
        za, wall_a, vida = _make_periodic_annulus_zone(nz = 4, nt = 4, nr = 4, n_blades = 12)
        Xa0 = copy(za.coords)
        opts_a = PostSmoothingOptions(enabled = true, grad_tol = 1.0e-10)
        plan_a = build_post_smoothing_plan(
            za, Xa0, wall_a; opts = opts_a,
            periodic_patch_names = ["PerLow", "PerHigh"], coord_sys = cs, n_blades = 12
        )
        @test !isempty(plan_a.slave_verts)
        Xa = copy(Xa0)
        # Twist shroud slightly so M_f != I_3 and periodic interior moves non-trivially
        for v in za.patches["Shroud"].face_nodes
            ang = 0.08 * (Xa[3, v] / 0.2)
            c, s = cos(ang), sin(ang)
            x, y = Xa[1, v], Xa[2, v]
            Xa[1, v] = c * x - s * y
            Xa[2, v] = s * x + c * y
        end
        Xo = similar(Xa)
        post_smooth_mesh!(Xo, Xa, plan_a, opts_a)
        # Verify exact rotational aliasing on every interior periodic pair
        for k in eachindex(plan_a.slave_verts)
            vs = plan_a.slave_verts[k]
            vm = plan_a.slave_master[k]
            R = plan_a.slave_rot[k]
            ds = SVector(Xo[1, vs] - Xa[1, vs], Xo[2, vs] - Xa[2, vs], Xo[3, vs] -
                                                                       Xa[3, vs])
            dm = SVector(Xo[1, vm] - Xa[1, vm], Xo[2, vm] - Xa[2, vm], Xo[3, vm] -
                                                                       Xa[3, vm])
            @test isapprox(ds, R * dm; atol = 1.0e-12)
        end
        # Forward + Reverse AD consistency with periodic aliasing active
        dXa = reshape(0.05 .* sin.(collect(1.0:length(Xa))), size(Xa))
        dXo = zeros(size(Xa))
        Enzyme.autodiff(
            Forward, MeshAmoeba._post_smooth_kernel!,
            Duplicated(similar(Xa), dXo),
            Duplicated(copy(Xa), copy(dXa)),
            Const(plan_a), Const(opts_a)
        )
        Xap, Xam = similar(Xa), similar(Xa)
        post_smooth_mesh!(Xap, Xa .+ h_fd .* dXa, plan_a, opts_a)
        post_smooth_mesh!(Xam, Xa .- h_fd .* dXa, plan_a, opts_a)
        dXo_fd = (Xap .- Xam) ./ (2 * h_fd)
        @test isapprox(dXo, dXo_fd; rtol = 1.0e-4, atol = 1.0e-6)

        Xb_a = reshape(sin.(0.3 .* collect(1.0:length(Xa))), size(Xa))
        XAb_a = zeros(size(Xa))
        Enzyme.autodiff(
            Reverse, MeshAmoeba._post_smooth_kernel!,
            Duplicated(similar(Xa), copy(Xb_a)),
            Duplicated(copy(Xa), XAb_a),
            Const(plan_a), Const(opts_a)
        )
        @test isapprox(dot(Xb_a, dXo), dot(XAb_a, dXa); rtol = 1.0e-7, atol = 1.0e-10)
    end

    @testset "Fixed Wall-Normal Orientation & Free-Free BL1 CSR" begin
        zone, wall_verts, vid = _make_hex_cube_zone(3, 3, 3)
        X0 = copy(zone.coords)
        opts = PostSmoothingOptions(enabled = true)
        plan = build_post_smoothing_plan(zone, X0, wall_verts; opts = opts)
        # Verify offline n_sign preserves normal orientation under Stage-1 wall inversion
        @test !isempty(plan.bl_refs)
        @test !isempty(plan.bl_edges)
        be = plan.bl_edges[1]
        bf = plan.bl_refs[be.ref_idx]
        p1 = MeshAmoeba._mo_get_pt(X0, bf.ref_v[1])
        p2 = MeshAmoeba._mo_get_pt(X0, bf.ref_v[2])
        p3 = MeshAmoeba._mo_get_pt(X0, bf.ref_v[3])
        p4 = MeshAmoeba._mo_get_pt(X0, bf.ref_v[4])
        Q_ref = MeshAmoeba._mo_face_triad_quad(p1, p2, p3, p4, bf.n_sign)
        XA_inv = copy(X0)
        # Invert opposite layer across wall plane; Q must depend only on root wall nodes + n_sign
        for be_k in plan.bl_edges
            be_k.ref_idx == be.ref_idx || continue
            XA_inv[:, be_k.gl] = 2.0 .* X0[:, be_k.gw] .- X0[:, be_k.gl]
        end
        stage_ref = MeshAmoeba._mo_build_stage_data(X0, plan, opts)
        stage_inv = MeshAmoeba._mo_build_stage_data(XA_inv, plan, opts)
        @test stage_inv.bl_M[be.ref_idx] == stage_ref.bl_M[be.ref_idx]
        @test Q_ref * bf.Q0_t ≈ SMatrix{3, 3, Float64, 9}(I) atol = 1.0e-14

        # Verify CSR includes off-diagonal slot for free-free BL edges (e.g., internal baffle)
        zone_b = UnstructuredZone{Float64}(
            "baffle_box", copy(zone.coords), copy(zone.cell_types),
            copy(zone.cell_nodes), copy(zone.cell_offsets), Dict{String, BoundaryPatch}()
        )
        plan_b = build_post_smoothing_plan(
            zone_b, X0, vcat(wall_verts, [vid(2, 2, 2)]); opts = opts
        )
        found_ff = false
        for beb in plan_b.bl_edges
            dw = plan_b.v2dof[beb.gw]
            dl = plan_b.v2dof[beb.gl]
            if dw > 0 && dl > 0 && dw != dl
                lo, hi = dw < dl ? (dw, dl) : (dl, dw)
                @test MeshAmoeba._mo_find_csr_slot(plan_b, lo, hi) > 0
                found_ff = true
            end
        end
        @test found_ff
    end

    @testset "MeridionalSlideSurface Jet, Weingarten Hessian, & IFT AD" begin
        # Build a curved cylindrical annulus sector (n_blades = 12) with fixed inner wall,
        # sliding hub/shroud endwalls, periodic sides, and inlet/outlet boundaries.
        nz, nt, nr = 5, 4, 4
        n_blades = 12
        dth_per = 2pi / n_blades
        z0, z1 = 0.0, 0.4
        r0, r1 = 0.25, 0.45
        vid_a(i, j, k) = (k - 1) * nt * nz + (j - 1) * nz + i
        nv = nz * nt * nr
        coords = zeros(3, nv)
        for k in 1:nr, j in 1:nt, i in 1:nz
            u = (i - 1) / (nz - 1)
            th = (j - 1) / (nt - 1) * dth_per
            h = (k - 1) / (nr - 1)
            z = z0 + (z1 - z0) * u
            r = (r0 + 0.03 * sin(pi * u)) + h * ((r1 - r0) + 0.02 * cos(pi * u))
            v = vid_a(i, j, k)
            coords[1, v] = r * cos(th)
            coords[2, v] = r * sin(th)
            coords[3, v] = z
        end
        nc = (nz - 1) * (nt - 1) * (nr - 1)
        ctypes = fill(CGNS_HEXA_8, nc)
        cnodes = Int[]
        coff = Int[1]
        for k in 1:(nr - 1), j in 1:(nt - 1), i in 1:(nz - 1)
            append!(
                cnodes,
                [vid_a(i, j, k), vid_a(i + 1, j, k), vid_a(i + 1, j + 1, k),
                    vid_a(i, j + 1, k), vid_a(i, j, k + 1), vid_a(i + 1, j, k + 1),
                    vid_a(i + 1, j + 1, k + 1), vid_a(i, j + 1, k + 1)]
            )
            push!(coff, length(cnodes) + 1)
        end
        function make_quad_patch(name, quads)
            ft = fill(CGNS_QUAD_4, length(quads))
            fn = Int[]
            fo = Int[1]
            for q in quads
                append!(fn, q)
                push!(fo, length(fn) + 1)
            end
            return BoundaryPatch(name, ft, fn, fo)
        end
        hub_q = [[vid_a(i, j, 1), vid_a(i + 1, j, 1), vid_a(i + 1, j + 1, 1),
                     vid_a(i, j + 1, 1)]
                 for j in 1:(nt - 1) for i in 1:(nz - 1)]
        shr_q = [[vid_a(i, j, nr), vid_a(i + 1, j, nr), vid_a(i + 1, j + 1, nr),
                     vid_a(i, j + 1, nr)]
                 for j in 1:(nt - 1) for i in 1:(nz - 1)]
        in_q = [[vid_a(1, j, k), vid_a(1, j + 1, k), vid_a(1, j + 1, k + 1),
                    vid_a(1, j, k + 1)]
                for k in 1:(nr - 1) for j in 1:(nt - 1)]
        out_q = [[vid_a(nz, j, k), vid_a(nz, j + 1, k), vid_a(nz, j + 1, k + 1),
                     vid_a(nz, j, k + 1)]
                 for k in 1:(nr - 1) for j in 1:(nt - 1)]
        p1_q = [[vid_a(i, 1, k), vid_a(i + 1, 1, k), vid_a(i + 1, 1, k + 1),
                    vid_a(i, 1, k + 1)]
                for k in 1:(nr - 1) for i in 1:(nz - 1)]
        p2_q = [[vid_a(i, nt, k), vid_a(i + 1, nt, k), vid_a(i + 1, nt, k + 1),
                    vid_a(i, nt, k + 1)]
                for k in 1:(nr - 1) for i in 1:(nz - 1)]
        patches = Dict{String, BoundaryPatch}(
            "hub" => make_quad_patch("hub", hub_q),
            "shroud" => make_quad_patch("shroud", shr_q),
            "inlet" => make_quad_patch("inlet", in_q),
            "outlet" => make_quad_patch("outlet", out_q),
            "per1" => make_quad_patch("per1", p1_q),
            "per2" => make_quad_patch("per2", p2_q)
        )
        zone = UnstructuredZone{Float64}("ann", coords, ctypes, cnodes, coff, patches)
        cs = CylindricalCoordSystem((0.0, 0.0, 0.0), (0.0, 0.0, 1.0))
        blk2 = create_box_ffd(
            "m2d_sl", SVector(-0.05, 0.15), SVector(0.45, 0.55), (4, 3); degrees = (3, 2)
        )
        hub_v = sort!(unique(patches["hub"].face_nodes))
        shr_v = sort!(unique(patches["shroud"].face_nodes))
        inl_v = sort!(unique(patches["inlet"].face_nodes))
        out_v = sort!(unique(patches["outlet"].face_nodes))
        fp_plan = build_flowpath_plan(
            zone, coords, blk2, cs;
            hub_verts = hub_v, shroud_verts = shr_v,
            inlet_verts = vcat(inl_v, out_v), n_blades = n_blades
        )
        slide_surf = MeshAmoeba._mo_slide_surface_from_flowpath(fp_plan)

        # 1. Analytic jet (pos, J, X11, X12, X22) vs central FD for non-body-fitted curved endwall
        cp_def = copy(fp_plan.cp0_2d)
        cp_def[1, 2, 2] += 0.02
        cp_def[2, 3, 2] -= 0.03
        cp_def[2, 2, 3] += 0.025
        v_test = vid_a(3, 2, 1)
        u_t, th_t = 0.45, 0.21
        r_sc = slide_surf.r_ref[v_test]
        pos0, J0, X11, X12, X22 = MeshAmoeba._mo_slide_jet(
            slide_surf, cp_def, v_test, u_t, th_t, r_sc
        )
        h_u = 1.0e-6 / slide_surf.L_u
        h_th = 1.0e-6 / r_sc
        pu_p, Ju_p, _, _, _ = MeshAmoeba._mo_slide_jet(
            slide_surf, cp_def, v_test, u_t + h_u, th_t, r_sc)
        pu_m, Ju_m, _, _, _ = MeshAmoeba._mo_slide_jet(
            slide_surf, cp_def, v_test, u_t - h_u, th_t, r_sc)
        pt_p, Jt_p, _, _, _ = MeshAmoeba._mo_slide_jet(
            slide_surf, cp_def, v_test, u_t, th_t + h_th, r_sc)
        pt_m, Jt_m, _, _, _ = MeshAmoeba._mo_slide_jet(
            slide_surf, cp_def, v_test, u_t, th_t - h_th, r_sc)
        @test isapprox(J0[:, 1], (pu_p - pu_m) / 2.0e-6; rtol = 1.0e-7, atol = 1.0e-9)
        @test isapprox(J0[:, 2], (pt_p - pt_m) / 2.0e-6; rtol = 1.0e-7, atol = 1.0e-9)
        @test isapprox(X11, (Ju_p[:, 1] - Ju_m[:, 1]) / 2.0e-6; rtol = 1.0e-6, atol = 1.0e-7)
        @test isapprox(X12, (Jt_p[:, 1] - Jt_m[:, 1]) / 2.0e-6; rtol = 1.0e-6, atol = 1.0e-7)
        @test isapprox(X22, (Jt_p[:, 2] - Jt_m[:, 2]) / 2.0e-6; rtol = 1.0e-6, atol = 1.0e-7)

        # 2. Build sliding PostSmoothingPlan with periodic hub/shroud masters & slaves
        opts = PostSmoothingOptions(
            enabled = true, target_scaled_jacobian = 0.25, untangle_weight = 50.0,
            grad_tol = 1.0e-10, max_newton_iter = 60
        )
        ps_plan = build_post_smoothing_plan(
            zone, coords, Int[];
            opts = opts, periodic_patch_names = ["per1", "per2"],
            coord_sys = cs, n_blades = n_blades,
            fixed_wall_patch_names = String[],
            slide_patch_names = ["hub", "shroud"],
            slide_surface = slide_surf
        )
        @test any(ps_plan.is_sliding)
        @test any(s -> ps_plan.is_sliding[s], ps_plan.slave_verts)

        # Stage-1 deformed mesh strictly on cp_def surface
        st = FlowpathState(fp_plan)
        update_flowpath_state!(
            st, fp_plan, cp_def, nothing; has_3d_res = false, has_2d_def = true)
        XA = zeros(3, nv)
        evaluate_mesh!(XA, fp_plan, st, 1:nv; threaded = false)
        # Shear interior & sliding vertices slightly so both E_core and Weingarten are non-zero
        u_init, th_init = MeshAmoeba._mo_init_slide_coords(
            XA, cp_def, slide_surf, ps_plan.free_verts, ps_plan.is_sliding
        )
        stage = MeshAmoeba._mo_build_stage_data(XA, ps_plan, opts; cp_def_2d = cp_def)
        sl = MeshAmoeba._mo_alloc_slide_state(ps_plan)
        nf = ps_plan.n_free
        for fi in 1:nf
            v = ps_plan.free_verts[fi]
            if ps_plan.is_sliding[v]
                @test norm(
                    MeshAmoeba._mo_slide_pos(
                    slide_surf, cp_def, v, u_init[fi], th_init[fi]) -
                    MeshAmoeba._mo_get_pt(XA, v)
                ) < 1.0e-13
            end
        end

        # Perturb both 3-DOF and 2-DOF variables to check g_ξ & full Weingarten H_{ξξ} v vs FD
        d_p = [ps_plan.is_sliding[ps_plan.free_verts[i]] ? zero(SVector{3, Float64}) :
               SVector(0.004 * sin(i), -0.003 * cos(i), 0.005 * sin(2i)) for i in 1:nf]
        u_p = [u_init[i] +
               (ps_plan.is_sliding[ps_plan.free_verts[i]] ? 0.02 * sin(i) : 0.0)
               for i in 1:nf]
        th_p = [th_init[i] +
                (ps_plan.is_sliding[ps_plan.free_verts[i]] ? 0.015 * cos(i) : 0.0)
                for i in 1:nf]
        g_an = Vector{SVector{3, Float64}}(undef, nf)
        X_tmp = similar(XA)
        E0, _ = MeshAmoeba._mo_eval_energy_grad_slide!(
            g_an, X_tmp, sl, d_p, u_p, th_p, stage, ps_plan, 1.0, 50.0
        )
        ac = MeshAmoeba._mo_build_active_corners(X_tmp, stage, ps_plan)
        w_dir = [ps_plan.is_sliding[ps_plan.free_verts[i]] ?
                 SVector(0.7 * cos(i), -0.5 * sin(i), 0.0) :
                 SVector(0.3 * sin(i), 0.4 * cos(i), -0.2 * sin(3i)) for i in 1:nf]
        Hv_an = Vector{SVector{3, Float64}}(undef, nf)
        MeshAmoeba._mo_assemble_L_slide_blocks!(sl, stage, ps_plan, 1.0)
        MeshAmoeba._mo_apply_hvp_slide!(Hv_an, w_dir, sl, stage, ac, ps_plan, 1.0, 50.0)

        h_fd = 1.0e-7
        dp_p = [d_p[i] +
                (ps_plan.is_sliding[ps_plan.free_verts[i]] ? zero(SVector{3, Float64}) :
                 h_fd * w_dir[i]) for i in 1:nf]
        dp_m = [d_p[i] -
                (ps_plan.is_sliding[ps_plan.free_verts[i]] ? zero(SVector{3, Float64}) :
                 h_fd * w_dir[i]) for i in 1:nf]
        up_p = [u_p[i] + (ps_plan.is_sliding[ps_plan.free_verts[i]] ?
                 h_fd * w_dir[i][1] / slide_surf.L_u : 0.0) for i in 1:nf]
        up_m = [u_p[i] - (ps_plan.is_sliding[ps_plan.free_verts[i]] ?
                 h_fd * w_dir[i][1] / slide_surf.L_u : 0.0) for i in 1:nf]
        tp_p = [th_p[i] + (ps_plan.is_sliding[ps_plan.free_verts[i]] ?
                 h_fd * w_dir[i][2] / slide_surf.r_ref[ps_plan.free_verts[i]] : 0.0)
                for i in 1:nf]
        tp_m = [th_p[i] - (ps_plan.is_sliding[ps_plan.free_verts[i]] ?
                 h_fd * w_dir[i][2] / slide_surf.r_ref[ps_plan.free_verts[i]] : 0.0)
                for i in 1:nf]
        gp, gm = similar(g_an), similar(g_an)
        sl_fd = MeshAmoeba._mo_alloc_slide_state(ps_plan)
        Ep, _ = MeshAmoeba._mo_eval_energy_grad_slide!(
            gp, X_tmp, sl_fd, dp_p, up_p, tp_p, stage, ps_plan, 1.0, 50.0)
        Em, _ = MeshAmoeba._mo_eval_energy_grad_slide!(
            gm, X_tmp, sl_fd, dp_m, up_m, tp_m, stage, ps_plan, 1.0, 50.0)
        Hv_fd = [(gp[i] - gm[i]) / (2 * h_fd) for i in 1:nf]
        @test isapprox(dot(g_an, w_dir), (Ep - Em) / (2 * h_fd); rtol = 1.0e-7, atol = 1.0e-9)
        @test norm(Hv_an .- Hv_fd) / max(norm(Hv_fd), 1.0e-12) < 1.0e-6

        # 3. Full Enzyme Forward + Reverse IFT AD for simultaneous (XA, cp_def_2d)
        X_sm = similar(XA)
        dXA = zeros(3, nv)
        for v in 1:nv
            dXA[1, v] = 0.005 * sin(0.3v)
            dXA[2, v] = 0.004 * cos(0.5v)
            dXA[3, v] = 0.006 * sin(0.7v)
        end
        dcp = zeros(size(cp_def))
        dcp[1, 2, 2] = 0.01
        dcp[2, 3, 2] = -0.015
        dcp[2, 2, 3] = 0.012
        dX_sm = zeros(3, nv)
        Enzyme.autodiff(
            Forward, MeshAmoeba._post_smooth_kernel_slide!,
            Duplicated(X_sm, dX_sm),
            Duplicated(copy(XA), copy(dXA)),
            Duplicated(copy(cp_def), copy(dcp)),
            Const(ps_plan), Const(opts)
        )
        # Verify rotational periodic slave symmetry holds strictly after sliding solve
        for k in eachindex(ps_plan.slave_verts)
            vs = ps_plan.slave_verts[k]
            vm = ps_plan.slave_master[k]
            if ps_plan.is_sliding[vs]
                ps = MeshAmoeba._mo_get_pt(X_sm, vs) - slide_surf.origin
                pm = MeshAmoeba._mo_get_pt(X_sm, vm) - slide_surf.origin
                @test isapprox(ps, ps_plan.slave_rot[k] * pm; atol = 1.0e-12)
            end
        end
        h_ad = 1.0e-6
        Xp, Xm = similar(XA), similar(XA)
        post_smooth_mesh!(Xp, XA .+ h_ad .* dXA, cp_def .+ h_ad .* dcp, ps_plan, opts)
        post_smooth_mesh!(Xm, XA .- h_ad .* dXA, cp_def .- h_ad .* dcp, ps_plan, opts)
        dX_fd = (Xp .- Xm) ./ (2 * h_ad)
        @test norm(dX_sm .- dX_fd) / max(norm(dX_fd), 1.0e-12) < 1.0e-6

        X_bar = reshape(sin.(collect(1.0:(3 * nv))), 3, nv)
        XA_bar = zeros(3, nv)
        cp_bar = zeros(size(cp_def))
        Enzyme.autodiff(
            Reverse, MeshAmoeba._post_smooth_kernel_slide!,
            Duplicated(similar(XA), copy(X_bar)),
            Duplicated(copy(XA), XA_bar),
            Duplicated(copy(cp_def), cp_bar),
            Const(ps_plan), Const(opts)
        )
        lhs = dot(X_bar, dX_sm)
        rhs = dot(XA_bar, dXA) + dot(cp_bar, dcp)
        @test isapprox(lhs, rhs; rtol = 1.0e-8, atol = 1.0e-11)
    end

    @testset "Pure-Hex8 Gap-Curtain Continuation & Lockstep ML14" begin
        # 5x5x6 Hex8 grid with a carved blade-like stub (i=2:3, j=2:3, k=1) leaving
        # real non-gap lateral fixed side faces (k=1) + fixed cap faces (k=2) bridging
        # a 4-cell gap (k=2..5) to the sliding roof patch (k=6).
        nz_g, nt_g, nr_g = 5, 5, 6
        vid(i, j, k) = (k - 1) * nt_g * nz_g + (j - 1) * nz_g + i
        X0 = zeros(3, nz_g * nt_g * nr_g)
        for k in 1:nr_g, j in 1:nt_g, i in 1:nz_g
            v = vid(i, j, k)
            X0[1, v] = (i - 1) / (nz_g - 1)
            X0[2, v] = (j - 1) / (nt_g - 1)
            X0[3, v] = 3.0 * (k - 1) / (nr_g - 1)
        end
        cn_g = Int[]
        co_g = Int[1]
        for k in 1:(nr_g - 1), j in 1:(nt_g - 1), i in 1:(nz_g - 1)
            (k == 1 && (i == 2 || i == 3) && (j == 2 || j == 3)) && continue
            append!(
                cn_g,
                [vid(i, j, k), vid(i + 1, j, k), vid(i + 1, j + 1, k), vid(i, j + 1, k),
                    vid(i, j, k + 1), vid(i + 1, j, k + 1), vid(i + 1, j + 1, k + 1),
                    vid(i, j + 1, k + 1)]
            )
            push!(co_g, length(cn_g) + 1)
        end
        function qpatch(name, quads)
            ft = fill(CGNS_QUAD_4, length(quads))
            fn = Int[]
            fo = Int[1]
            for q in quads
                append!(fn, q)
                push!(fo, length(fn) + 1)
            end
            return BoundaryPatch(name, ft, fn, fo)
        end
        # Fixed cap faces at k=2 (bordering the carved stub) + fixed lateral side walls at k=1
        fx_cap = [[vid(i, j, 2), vid(i + 1, j, 2), vid(i + 1, j + 1, 2), vid(i, j + 1, 2)]
                  for j in 2:3 for i in 2:3]
        fx_side = [
            [vid(2, 2, 1), vid(2, 3, 1), vid(2, 3, 2), vid(2, 2, 2)],
            [vid(2, 3, 1), vid(2, 4, 1), vid(2, 4, 2), vid(2, 3, 2)],
            [vid(4, 2, 1), vid(4, 3, 1), vid(4, 3, 2), vid(4, 2, 2)],
            [vid(4, 3, 1), vid(4, 4, 1), vid(4, 4, 2), vid(4, 3, 2)],
            [vid(2, 2, 1), vid(3, 2, 1), vid(3, 2, 2), vid(2, 2, 2)],
            [vid(3, 2, 1), vid(4, 2, 1), vid(4, 2, 2), vid(3, 2, 2)],
            [vid(2, 4, 1), vid(3, 4, 1), vid(3, 4, 2), vid(2, 4, 2)],
            [vid(3, 4, 1), vid(4, 4, 1), vid(4, 4, 2), vid(3, 4, 2)]
        ]
        fx_q = vcat(fx_cap, fx_side)
        sl_q = [[vid(i, j, 6), vid(i + 1, j, 6), vid(i + 1, j + 1, 6), vid(i, j + 1, 6)]
                for j in 1:4 for i in 1:4]
        fx_p = qpatch("fx_wall", fx_q)
        sl_p = qpatch("sl_roof", sl_q)
        zone_g = UnstructuredZone{Float64}(
            "gap_box", X0, fill(CGNS_HEXA_8, length(co_g) - 1), cn_g, co_g,
            Dict("fx_wall" => fx_p, "sl_roof" => sl_p)
        )
        cs = CylindricalCoordSystem((0.0, 0.0, 0.0), (0.0, 0.0, 1.0))
        blk2 = create_box_ffd(
            "m2d_gap", SVector(-0.1, 0.0), SVector(3.5, 2.0), (2, 2); degrees = (1, 1)
        )
        fp_gap = build_flowpath_plan(
            zone_g, X0, blk2, cs;
            hub_verts = sort!(unique(sl_p.face_nodes)),
            shroud_verts = Int[],
            inlet_verts = Int[], n_blades = 0
        )
        sl_surf = MeshAmoeba._mo_slide_surface_from_flowpath(fp_gap)
        opts = PostSmoothingOptions(enabled = true)
        ps_gap = build_post_smoothing_plan(
            zone_g, X0, Int[];
            opts = opts, fixed_wall_patch_names = ["fx_wall"],
            slide_patch_names = ["sl_roof"], slide_surface = sl_surf
        )
        # Verify: (1) all cap+side+roof root refs created,
        # (2) lateral curtain inherits NON-GAP side ref_idx (never cap ref_idx!),
        # (3) sliding roof m=1 vertical BL1 stencils above gap stack are NOT dropped!
        @test length(ps_gap.bl_refs) == length(fx_q) + length(sl_q)
        cap_ref_set = Set{Int}()
        side_ref_set = Set{Int}()
        sl_ref_set = Set{Int}()
        cap_keys = Set(MeshAmoeba._mo_canon_face4(q...) for q in fx_cap)
        side_keys = Set(MeshAmoeba._mo_canon_face4(q...) for q in fx_side)
        sl_keys = Set(MeshAmoeba._mo_canon_face4(q...) for q in sl_q)
        for (ri, rf) in enumerate(ps_gap.bl_refs)
            fk = MeshAmoeba._mo_canon_face4(rf.ref_v...)
            fk in cap_keys && push!(cap_ref_set, ri)
            fk in side_keys && push!(side_ref_set, ri)
            fk in sl_keys && push!(sl_ref_set, ri)
        end
        @test count(e -> e.ref_idx in side_ref_set, ps_gap.bl_edges) > length(fx_side) * 4
        @test count(e -> e.ref_idx in sl_ref_set, ps_gap.bl_edges) > 0
        # Gap cap keeps its own vertical L1 edges (never dropped or hijacked by curtain)
        @test count(e -> e.ref_idx in cap_ref_set, ps_gap.bl_edges) > 0
    end

    @testset "Path 2B: Compact Active CSR, Full-Row SpMV, Stats & Sliding Constraint Sync" begin
        # 1. Row-owned full-block symmetric CSR view matches serial lower-tri SpMV to machine eps
        zone, wall_v, _ = _make_hex_cube_zone(4, 4, 4)
        X0 = copy(zone.coords)
        opts = PostSmoothingOptions(
            enabled = true, target_scaled_jacobian = 0.25, untangle_weight = 50.0,
            grad_tol = 1.0e-10, max_newton_iter = 50
        )
        ps = build_post_smoothing_plan(zone, X0, wall_v; opts = opts)
        # Displace wall so active corners & face-diagonals are non-empty
        XA = copy(X0)
        for v in wall_v
            XA[1, v] += 0.12 * sin(2.0 * X0[2, v])
            XA[2, v] += 0.08 * cos(2.0 * X0[1, v])
        end
        stage = MeshAmoeba._mo_build_stage_data(XA, ps, opts)
        nf = ps.n_free
        d_test = [SVector(0.05 * sin(i), -0.04 * cos(2i), 0.03 * sin(3i)) for i in 1:nf]
        X_tmp = similar(XA)
        g_tmp = Vector{SVector{3, Float64}}(undef, nf)
        _, n_act = MeshAmoeba._mo_eval_energy_grad!(g_tmp, X_tmp, d_test, stage, ps, 50.0)
        ac = MeshAmoeba._mo_build_active_corners(X_tmp, stage, ps)
        @test n_act == length(ac.c_idx)

        nblk = length(ps.csr_rowval)
        H_gn = Vector{SMatrix{3, 3, Float64, 9}}(undef, nblk)
        H_ex = Vector{SMatrix{3, 3, Float64, 9}}(undef, nblk)
        MeshAmoeba._mo_assemble_precond_blocks!(H_gn, stage, ac, ps, 50.0; exact = false)
        MeshAmoeba._mo_assemble_precond_blocks!(H_ex, stage, ac, ps, 50.0; exact = true)
        # Verify split SpMV (compact edge CSR + sparse extra face diagonals) matches serial
        v_rand = [SVector(sin(0.3i), cos(0.7i), sin(1.1i)) for i in 1:nf]
        y_split_gn = similar(v_rand)
        y_split_ex = similar(v_rand)
        extra_gn = MeshAmoeba._mo_collect_extra_face_diags(ac, ps, 50.0; exact = false)
        extra_ex = MeshAmoeba._mo_collect_extra_face_diags(ac, ps, 50.0; exact = true)
        MeshAmoeba._mo_block_spmv!(y_split_gn, H_gn, v_rand, ps)
        MeshAmoeba._mo_apply_extra_spmv!(y_split_gn, extra_gn, v_rand)
        MeshAmoeba._mo_block_spmv!(y_split_ex, H_ex, v_rand, ps)
        MeshAmoeba._mo_apply_extra_spmv!(y_split_ex, extra_ex, v_rand)

        # Verify compact dynamic active-corner CSR merge & split SpMV match matrix-free HVP
        ncp, nrv, H_gn_c = MeshAmoeba._mo_merge_active_face_diags(
            H_gn, ac, ps, 50.0; exact = false
        )
        ecp, erv, H_ex_c = MeshAmoeba._mo_merge_active_face_diags(
            H_ex, ac, ps, 50.0; exact = true
        )
        y_hvp_gn = similar(v_rand)
        y_csr_gn = similar(v_rand)
        y_hvp_ex = similar(v_rand)
        y_csr_ex = similar(v_rand)
        MeshAmoeba._mo_block_spmv_raw!(y_csr_gn, H_gn_c, v_rand, nf, ncp, nrv)
        MeshAmoeba._mo_block_spmv_raw!(y_csr_ex, H_ex_c, v_rand, nf, ecp, erv)
        @test norm(y_split_gn .- y_csr_gn) / max(norm(y_csr_gn), 1.0e-30) < 1.0e-13
        @test norm(y_split_ex .- y_csr_ex) / max(norm(y_csr_ex), 1.0e-30) < 1.0e-13
        MeshAmoeba._mo_apply_hvp!(
            y_hvp_gn, v_rand, stage, ac, ps, 50.0; gauss_newton = true)
        MeshAmoeba._mo_apply_hvp!(
            y_hvp_ex, v_rand, stage, ac, ps, 50.0; gauss_newton = false)
        @test norm(y_csr_gn .- y_hvp_gn) / max(norm(y_hvp_gn), 1.0e-30) < 1.0e-13
        @test norm(y_csr_ex .- y_hvp_ex) / max(norm(y_hvp_ex), 1.0e-30) < 1.0e-13

        # 2. Structured PostSmoothingStats populated on fixed solve
        X_out = similar(XA)
        st = MeshAmoeba._post_smooth_solve_fixed_stats!(X_out, XA, ps, opts)
        @test st isa PostSmoothingStats{Float64}
        @test st.converged
        @test st.status === :converged
        @test isfinite(st.grel) && st.grel <= opts.grad_tol
        @test st.newton_iters >= 0 && st.cg_iters >= 0
        @test isfinite(st.ic0_shift)
    end
end
