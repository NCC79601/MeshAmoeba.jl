using Test
using MeshAmoeba
using StaticArrays
using LinearAlgebra
using Enzyme
using Random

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
                vid(i, j, k), vid(i, j + 1, k), vid(i + 1, j + 1, k), vid(i + 1, j, k),
                vid(i, j, k + 1), vid(i, j + 1, k + 1), vid(i + 1, j + 1, k + 1),
                vid(i + 1, j, k + 1)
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

        # Check corner gradient symmetry and Jacobian consistency (Hessian tested via production SpMV below)
        tp2, gtp, _ = MeshAmoeba._mo_norm_det_val_grad(
            pa + h * va, pb + h * vb, pc + h * vc, pd + h * vd, sc_den
        )
        tm2, gtm, _ = MeshAmoeba._mo_norm_det_val_grad(
            pa - h * va, pb - h * vb, pc - h * vc, pd - h * vd, sc_den
        )
        @test isapprox(tp2, tp; atol = 1.0e-15)
        @test isapprox(tm2, tm; atol = 1.0e-15)
        @test isapprox(
            sum(dot(gt[k], v) for (k, v) in zip(1:4, (va, vb, vc, vd))),
            (tp - tm) / (2 * h); rtol = 1.0e-8
        )
        @test isapprox(gt[1] + gt[2] + gt[3] + gt[4], zero(SVector{3, Float64}); atol = 1.0e-14)
        @test all(isfinite, gtp[1] - gtm[1])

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
        @test MeshAmoeba._mo_ref_frame_M(bf, XA_inv) ==
              MeshAmoeba._mo_ref_frame_M(bf, X0)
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
                @test MeshAmoeba._mo_find_slot_raw(
                    plan_b.csr_colptr, plan_b.csr_rowval, lo, hi
                ) > 0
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
                [vid_a(i, j, k), vid_a(i, j + 1, k), vid_a(i + 1, j + 1, k),
                    vid_a(i + 1, j, k), vid_a(i, j, k + 1), vid_a(i, j + 1, k + 1),
                    vid_a(i + 1, j + 1, k + 1), vid_a(i + 1, j, k + 1)]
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
            g_an, X_tmp, sl, d_p, u_p, th_p, stage, ps_plan, 50.0
        )
        ac = MeshAmoeba._mo_build_active_corners(X_tmp, stage, ps_plan)
        w_dir = [ps_plan.is_sliding[ps_plan.free_verts[i]] ?
                 SVector(0.7 * cos(i), -0.5 * sin(i), 0.0) :
                 SVector(0.3 * sin(i), 0.4 * cos(i), -0.2 * sin(3i)) for i in 1:nf]
        Hv_an = Vector{SVector{3, Float64}}(undef, nf)
        MeshAmoeba._mo_assemble_L_slide_blocks!(sl, stage, ps_plan)
        H_sl = Vector{SMatrix{3, 3, Float64, 9}}(undef, length(ps_plan.csr_rowval))
        MeshAmoeba._mo_assemble_precond_blocks!(
            H_sl, sl.L_slide_blocks, ac, ps_plan, 50.0; slide = sl, exact = true
        )
        ex_sl = MeshAmoeba._mo_collect_extra_face_diags(
            ac, ps_plan, 50.0; slide = sl, exact = true
        )
        MeshAmoeba._mo_block_spmv_raw!(
            Hv_an, H_sl, w_dir, nf, ps_plan.csr_colptr, ps_plan.csr_rowval
        )
        MeshAmoeba._mo_apply_extra_spmv!(Hv_an, ex_sl, w_dir)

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
            gp, X_tmp, sl_fd, dp_p, up_p, tp_p, stage, ps_plan, 50.0)
        Em, _ = MeshAmoeba._mo_eval_energy_grad_slide!(
            gm, X_tmp, sl_fd, dp_m, up_m, tp_m, stage, ps_plan, 50.0)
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
        MeshAmoeba._mo_assemble_precond_blocks!(
            H_gn, stage.L_blocks, ac, ps, 50.0; exact = false
        )
        MeshAmoeba._mo_assemble_precond_blocks!(
            H_ex, stage.L_blocks, ac, ps, 50.0; exact = true
        )
        # Verify split SpMV (compact edge CSR + sparse extra face diagonals) matches merged CSR & FD
        v_rand = [SVector(sin(0.3i), cos(0.7i), sin(1.1i)) for i in 1:nf]
        y_split_gn = similar(v_rand)
        y_split_ex = similar(v_rand)
        extra_gn = MeshAmoeba._mo_collect_extra_face_diags(ac, ps, 50.0; exact = false)
        extra_ex = MeshAmoeba._mo_collect_extra_face_diags(ac, ps, 50.0; exact = true)
        MeshAmoeba._mo_block_spmv_raw!(
            y_split_gn, H_gn, v_rand, nf, ps.csr_colptr, ps.csr_rowval
        )
        MeshAmoeba._mo_apply_extra_spmv!(y_split_gn, extra_gn, v_rand)
        MeshAmoeba._mo_block_spmv_raw!(
            y_split_ex, H_ex, v_rand, nf, ps.csr_colptr, ps.csr_rowval
        )
        MeshAmoeba._mo_apply_extra_spmv!(y_split_ex, extra_ex, v_rand)

        ncp, nrv, H_gn_c = MeshAmoeba._mo_merge_active_face_diags(
            H_gn, ac, ps, 50.0; exact = false
        )
        ecp, erv, H_ex_c = MeshAmoeba._mo_merge_active_face_diags(
            H_ex, ac, ps, 50.0; exact = true
        )
        y_csr_gn = similar(v_rand)
        y_csr_ex = similar(v_rand)
        MeshAmoeba._mo_block_spmv_raw!(y_csr_gn, H_gn_c, v_rand, nf, ncp, nrv)
        MeshAmoeba._mo_block_spmv_raw!(y_csr_ex, H_ex_c, v_rand, nf, ecp, erv)
        @test norm(y_split_gn .- y_csr_gn) / max(norm(y_csr_gn), 1.0e-30) < 1.0e-13
        @test norm(y_split_ex .- y_csr_ex) / max(norm(y_csr_ex), 1.0e-30) < 1.0e-13
        h_fd = 1.0e-7
        gp, gm = similar(g_tmp), similar(g_tmp)
        MeshAmoeba._mo_eval_energy_grad!(
            gp, X_tmp, d_test .+ h_fd .* v_rand, stage, ps, 50.0
        )
        MeshAmoeba._mo_eval_energy_grad!(
            gm, X_tmp, d_test .- h_fd .* v_rand, stage, ps, 50.0
        )
        y_fd_ex = [(gp[i] - gm[i]) / (2 * h_fd) for i in 1:nf]
        @test norm(y_csr_ex .- y_fd_ex) / max(norm(y_fd_ex), 1.0e-12) < 1.0e-6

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

    @testset "Round 26: G4_K18 Helper, Lift AD, Perm Invariance, Krylov & Block-Jacobi RAS" begin
        # 1. Shared helper: bl_weight = 0.0 pure-core guard & s = 0 short-circuit
        M_id = SMatrix{3, 3, Float64, 9}(I)
        n0 = SVector(0.0, 0.0, 1.0)
        e0 = SVector(0.05, -0.02, 0.10)
        b_pos = SVector(0.03, 0.01, 0.08)
        l0_sq = dot(e0, e0)
        h_a = dot(n0, e0)
        eps_l2 = 1.0e-24
        t0, w0 = MeshAmoeba._mo_bl_edge_target_weight(
            M_id, n0, e0, b_pos, l0_sq, h_a, 0.5, 0.0, 0.5, eps_l2
        )
        @test t0 == b_pos
        @test isapprox(w0, 0.5 / (dot(b_pos, b_pos) + eps_l2); rtol = 1.0e-14)
        ts0, ws0 = MeshAmoeba._mo_bl_edge_target_weight(
            M_id, n0, e0, b_pos, l0_sq, h_a, 0.0, 2.0, 0.25, eps_l2
        )
        @test ts0 == M_id * e0
        @test isapprox(ws0, 0.25 * 2.0 / (l0_sq + eps_l2); rtol = 1.0e-14)

        # 2. C^2 rational half-space lift: continuity at h_b = h_min & Enzyme vs FD across h_b ≈ h_min and h_b < 0
        h_min = 0.1 * h_a
        t_hi, w_hi = MeshAmoeba._mo_bl_edge_target_weight(
            M_id, n0, e0, SVector(0.02, -0.01, h_min + 1.0e-12), l0_sq, h_a, 0.6, 1.0, 1.0,
            eps_l2
        )
        t_lo, w_lo = MeshAmoeba._mo_bl_edge_target_weight(
            M_id, n0, e0, SVector(0.02, -0.01, h_min - 1.0e-12), l0_sq, h_a, 0.6, 1.0, 1.0,
            eps_l2
        )
        @test isapprox(t_hi, t_lo; rtol = 1.0e-9, atol = 1.0e-11)
        @test isapprox(w_hi, w_lo; rtol = 1.0e-9)

        function _helper_loss(b_vec::Vector{Float64}, s_val::Float64)
            bv = SVector{3, Float64}(b_vec[1], b_vec[2], b_vec[3])
            tv, wv = MeshAmoeba._mo_bl_edge_target_weight(
                M_id, n0, e0, bv, l0_sq, h_a, s_val, 1.0, 0.5, eps_l2
            )
            r = bv - tv
            return 0.5 * wv * dot(r, r)
        end
        for hz in (h_min * 1.05, h_min * 0.95, -0.02)
            bv0 = [0.03, -0.02, hz]
            g_ad = zeros(3)
            Enzyme.autodiff(
                Reverse, _helper_loss, Active, Duplicated(bv0, g_ad), Const(0.65)
            )
            hh = 1.0e-7
            g_fd = zeros(3)
            for d in 1:3
                bp = copy(bv0)
                bm = copy(bv0)
                bp[d] += hh
                bm[d] -= hh
                g_fd[d] = (_helper_loss(bp, 0.65) - _helper_loss(bm, 0.65)) / (2hh)
            end
            @test isapprox(g_ad, g_fd; rtol = 1.0e-6, atol = 1.0e-8)
        end

        # 3. Cell-order permutation invariance (exact == 0.0) & vertex renumbering invariance
        zone, wall_v, _ = _make_hex_cube_zone(5, 5, 5)
        X0 = copy(zone.coords)
        opts = PostSmoothingOptions(enabled = true, grad_tol = 1.0e-10)
        plan0 = build_post_smoothing_plan(zone, X0, wall_v; opts = opts)
        rng = Random.MersenneTwister(26)
        cperm = Random.randperm(rng, n_cells(zone))
        cn_p = Int[]
        co_p = Int[1]
        ct_p = Vector{eltype(zone.cell_types)}(undef, n_cells(zone))
        for (i, e) in enumerate(cperm)
            ct_p[i] = zone.cell_types[e]
            append!(cn_p, cell_vertices(zone, e))
            push!(co_p, length(cn_p) + 1)
        end
        zone_cp = UnstructuredZone{Float64}(
            "cube_cperm", copy(X0), ct_p, cn_p, co_p, copy(zone.patches)
        )
        plan_cp = build_post_smoothing_plan(zone_cp, X0, wall_v; opts = opts)
        @test length(plan_cp.bl_edges) == length(plan0.bl_edges)
        @test all(
            plan_cp.bl_edges[i].inv_deg == plan0.bl_edges[i].inv_deg &&
                plan_cp.bl_edges[i].s_blend == plan0.bl_edges[i].s_blend &&
                plan_cp.bl_edges[i].h_a == plan0.bl_edges[i].h_a &&
                plan_cp.bl_edges[i].l0_sq == plan0.bl_edges[i].l0_sq
        for i in eachindex(plan0.bl_edges)
        )

        # Random vertex renumbering invariance on solved coordinates
        nv = size(X0, 2)
        vperm = Random.randperm(rng, nv)
        inv_vp = zeros(Int, nv)
        for (new_v, old_v) in enumerate(vperm)
            inv_vp[old_v] = new_v
        end
        X0_vp = X0[:, vperm]
        cn_vp = Int[inv_vp[v] for v in zone.cell_nodes]
        patches_vp = Dict{String, BoundaryPatch}()
        for (pn, pa) in zone.patches
            patches_vp[pn] = BoundaryPatch(
                pa.name, copy(pa.face_types),
                Int[inv_vp[v] for v in pa.face_nodes], copy(pa.face_offsets)
            )
        end
        zone_vp = UnstructuredZone{Float64}(
            "cube_vperm", copy(X0_vp), copy(zone.cell_types), cn_vp,
            copy(zone.cell_offsets), patches_vp
        )
        wall_vp = Int[inv_vp[v] for v in wall_v]
        plan_vp = build_post_smoothing_plan(zone_vp, X0_vp, wall_vp; opts = opts)
        XA = copy(X0)
        for v in wall_v
            XA[1, v] += 0.08 * sin(2.0 * X0[2, v])
        end
        XA_vp = XA[:, vperm]
        Xo0 = similar(XA)
        Xo_vp = similar(XA_vp)
        st0 = MeshAmoeba._post_smooth_solve_fixed_stats!(Xo0, XA, plan0, opts)
        st_vp = MeshAmoeba._post_smooth_solve_fixed_stats!(Xo_vp, XA_vp, plan_vp, opts)
        @test st0.converged && st_vp.converged
        @test maximum(abs.(Xo_vp .- Xo0[:, vperm])) < 1.0e-9

        # 4. _MOBlockRAS P=1 vs P=4 equivalence & convergence
        stage0 = MeshAmoeba._mo_build_stage_data(XA, plan0, opts)
        ras4 = MeshAmoeba._mo_build_block_ras(
            stage0.L_blocks, plan0, XA; n_subdomains = 4
        )
        @test ras4.P == 4
        MeshAmoeba._mo_factor_ras!(ras4, stage0.L_blocks)
        MeshAmoeba._mo_ras_update_sblocks!(ras4, stage0.L_blocks)
        nd = 3 * plan0.n_free
        x_t = [sin(0.3i) for i in 1:nd]
        y_ras = zeros(nd)
        y_ser = zeros(nd)
        empty_ex = MeshAmoeba._mo_empty_extra_diags(Float64)
        MeshAmoeba._mo_ras_mul!(y_ras, ras4, x_t, empty_ex)
        MeshAmoeba._mo_block_spmv_raw_flat!(
            y_ser, stage0.L_blocks, x_t, plan0.n_free, plan0.csr_colptr, plan0.csr_rowval
        )
        @test norm(y_ras .- y_ser) / max(norm(y_ser), 1.0e-30) < 1.0e-13
        # Check SPD symmetry of preconditioner M_ras^{-1}
        u_t = [cos(0.4i) for i in 1:nd]
        mu_t = zeros(nd)
        mx_t = zeros(nd)
        MeshAmoeba._mo_ras_ldiv!(mu_t, ras4, u_t)
        MeshAmoeba._mo_ras_ldiv!(mx_t, ras4, x_t)
        @test isapprox(dot(x_t, mu_t), dot(u_t, mx_t); rtol = 1.0e-12)
        @test dot(x_t, mx_t) > 0.0
        Xo4 = similar(XA)
        st4 = MeshAmoeba._post_smooth_solve_fixed_stats!(
            Xo4, XA, plan0, opts; n_subdomains = 4
        )
        @test st4.converged
        @test maximum(abs.(Xo4 .- Xo0)) < 1.0e-9

        # 5. Krylov.cg! negative-curvature detection, minres! indefinite accuracy, zero-RHS fast path
        lam_z = fill(SVector(1.0, 2.0, 3.0), plan0.n_free)
        it_z, rel_z = MeshAmoeba._mo_solve_adjoint_pcg!(
            lam_z, fill(zero(SVector{3, Float64}), plan0.n_free),
            stage0, Xo0, plan0, opts
        )
        @test it_z == 0 && rel_z == 0.0
        @test all(iszero, lam_z)

        # Indefinite block matrix: flip sign on one diagonal entry
        H_indef = copy(stage0.L_blocks)
        p0_1 = plan0.csr_colptr[1]
        H_indef[p0_1] = -SMatrix{3, 3, Float64, 9}(I) * 50.0
        P1, _ = MeshAmoeba._mo_build_block_ic0_with_shift(stage0.L_blocks, plan0)
        ras1 = MeshAmoeba._mo_build_block_ras(
            stage0.L_blocks, plan0, XA; n_subdomains = 1
        )
        kw1 = MeshAmoeba._mo_alloc_krylov_work(plan0.n_free, ras1)
        rhs_i = [SVector(sin(0.2i), cos(0.5i), sin(0.9i)) for i in 1:plan0.n_free]
        sol_cg = similar(rhs_i)
        _, hit_neg, _, _, _ = MeshAmoeba._mo_krylov_cg_solve!(
            sol_cg, kw1, H_indef, empty_ex, P1, ras1, rhs_i, plan0;
            rel_tol = 1.0e-6, maxit = 100, linesearch = true
        )
        @test hit_neg
        sol_mr = similar(rhs_i)
        _, rel_mr = MeshAmoeba._mo_krylov_minres_solve!(
            sol_mr, kw1, H_indef, empty_ex, P1, ras1, rhs_i, plan0;
            tol = 1.0e-10, maxit = 1000
        )
        @test rel_mr <= 1.0e-10

        # 6. _MOThreadedVec public interface & deterministic dot (length > 60_000 exercises threaded path)
        n_big = 65_536
        va = [sin(0.001 * i) for i in 1:n_big]
        vb = [cos(0.002 * i) for i in 1:n_big]
        ta = MeshAmoeba._MOThreadedVec(copy(va), max(2, Threads.nthreads()))
        tb = MeshAmoeba._MOThreadedVec(copy(vb), max(2, Threads.nthreads()))
        tc = similar(ta)
        @test size(tc) == (n_big,)
        @test tc isa MeshAmoeba._MOThreadedVec{Float64}
        fill!(tc, 2.5)
        @test tc[1] == 2.5 && tc[end] == 2.5
        copyto!(tc, ta)
        @test isapprox(dot(ta, tb), dot(va, vb); rtol = 1.0e-13)
        @test isapprox(norm(ta), norm(va); rtol = 1.0e-13)
        rmul!(tc, 3.0)
        @test isapprox(tc[100], 3.0 * va[100]; rtol = 1.0e-14)
        axpy!(-1.5, tb, tc)
        @test isapprox(tc[100], 3.0 * va[100] - 1.5 * vb[100]; rtol = 1.0e-14)
        axpby!(0.5, ta, 2.0, tc)
        @test isapprox(tc[100], 0.5 * va[100] + 2.0 * (3.0 * va[100] - 1.5 * vb[100]); rtol = 1.0e-14)
    end

    @testset "Round 27: Harmonic Two-Sided Tip, Aggregated Edge Energy & Safe ThreadedVec" begin
        # 1. Stateless _MOThreadedVec overflow/underflow-safe norm & concurrent dot
        n_big = 65_536
        big_v = MeshAmoeba._MOThreadedVec(fill(1.0e200, n_big), max(2, Threads.nthreads()))
        tiny_v = MeshAmoeba._MOThreadedVec(fill(1.0e-200, n_big), max(2, Threads.nthreads()))
        @test isapprox(norm(big_v), 1.0e200 * sqrt(n_big); rtol = 1.0e-13)
        @test isapprox(norm(tiny_v), 1.0e-200 * sqrt(n_big); rtol = 1.0e-13)
        nan_data = zeros(n_big)
        nan_data[1234] = NaN
        @test isnan(norm(MeshAmoeba._MOThreadedVec(nan_data, max(2, Threads.nthreads()))))
        sub_data = zeros(n_big)
        sub_data[17] = nextfloat(0.0)
        @test norm(MeshAmoeba._MOThreadedVec(sub_data, max(2, Threads.nthreads()))) ==
              nextfloat(0.0)
        short_v = MeshAmoeba._MOThreadedVec(zeros(10), max(2, Threads.nthreads()))
        @test_throws DimensionMismatch copyto!(short_v, big_v)
        @test_throws DimensionMismatch dot(short_v, big_v)
        @test_throws DimensionMismatch axpy!(1.0, short_v, big_v)
        @test_throws DimensionMismatch axpby!(1.0, short_v, 1.0, big_v)
        va = [sin(0.001 * i) for i in 1:n_big]
        vb = [cos(0.002 * i) for i in 1:n_big]
        ta = MeshAmoeba._MOThreadedVec(va, max(2, Threads.nthreads()))
        tb = MeshAmoeba._MOThreadedVec(vb, max(2, Threads.nthreads()))
        expected_dot = dot(va, vb)
        t1 = Threads.@spawn dot(ta, tb)
        t2 = Threads.@spawn dot(ta, tb)
        @test isapprox(fetch(t1), expected_dot; rtol = 1.0e-13)
        @test isapprox(fetch(t2), expected_dot; rtol = 1.0e-13)

        # 2. Aggregated unique-edge table collapses multi-stencil BL edges with exact energy/grad parity
        nx_g, ny_g, nz_g = 5, 5, 6
        vid_g(i, j, k) = (k - 1) * nx_g * ny_g + (j - 1) * nx_g + i
        X0 = zeros(3, nx_g * ny_g * nz_g)
        for k in 1:nz_g, j in 1:ny_g, i in 1:nx_g
            v = vid_g(i, j, k)
            X0[1, v] = Float64(i - 1)
            X0[2, v] = Float64(j - 1)
            X0[3, v] = k <= 2 ? 0.5 * (k - 1) : 0.5 + 0.1 * (k - 2)
        end
        cn_g, co_g = Int[], Int[1]
        for k in 1:(nz_g - 1), j in 1:(ny_g - 1), i in 1:(nx_g - 1)
            if k == 1 && (i == 2 || i == 3) && (j == 2 || j == 3)
                continue
            end
            append!(cn_g,
                (
                    vid_g(i, j, k), vid_g(i + 1, j, k), vid_g(i + 1, j + 1, k), vid_g(
                        i, j +
                           1, k),
                    vid_g(i, j, k + 1), vid_g(i + 1, j, k + 1), vid_g(i + 1, j + 1, k + 1),
                    vid_g(i, j + 1, k + 1)
                ))
            push!(co_g, length(cn_g) + 1)
        end
        function qpatch_g(nm, qs)
            fn = Int[]
            fo = Int[1]
            for q in qs
                append!(fn, q)
                push!(fo, length(fn) + 1)
            end
            return BoundaryPatch(nm, fill(CGNS_QUAD_4, length(qs)), fn, fo)
        end
        fx_cap = [[vid_g(i, j, 2), vid_g(i + 1, j, 2),
                      vid_g(i + 1, j + 1, 2), vid_g(i, j + 1, 2)]
                  for j in 2:3 for i in 2:3]
        fx_side = [
            [vid_g(2, 2, 1), vid_g(2, 3, 1), vid_g(2, 3, 2), vid_g(2, 2, 2)],
            [vid_g(2, 3, 1), vid_g(2, 4, 1), vid_g(2, 4, 2), vid_g(2, 3, 2)],
            [vid_g(4, 2, 1), vid_g(4, 3, 1), vid_g(4, 3, 2), vid_g(4, 2, 2)],
            [vid_g(4, 3, 1), vid_g(4, 4, 1), vid_g(4, 4, 2), vid_g(4, 3, 2)],
            [vid_g(2, 2, 1), vid_g(3, 2, 1), vid_g(3, 2, 2), vid_g(2, 2, 2)],
            [vid_g(3, 2, 1), vid_g(4, 2, 1), vid_g(4, 2, 2), vid_g(3, 2, 2)],
            [vid_g(2, 4, 1), vid_g(3, 4, 1), vid_g(3, 4, 2), vid_g(2, 4, 2)],
            [vid_g(3, 4, 1), vid_g(4, 4, 1), vid_g(4, 4, 2), vid_g(3, 4, 2)]
        ]
        sl_q = [[vid_g(i, j, 6), vid_g(i + 1, j, 6),
                    vid_g(i + 1, j + 1, 6), vid_g(i, j + 1, 6)]
                for j in 1:4 for i in 1:4]
        fx_p = qpatch_g("fx_wall", vcat(fx_cap, fx_side))
        sl_p = qpatch_g("sl_roof", sl_q)
        zone_g = UnstructuredZone{Float64}(
            "gap_box_r27", X0, fill(CGNS_HEXA_8, length(co_g) - 1), cn_g, co_g,
            Dict("fx_wall" => fx_p, "sl_roof" => sl_p)
        )
        cs = CylindricalCoordSystem((0.0, 0.0, 0.0), (0.0, 0.0, 1.0))
        blk2 = create_box_ffd(
            "m2d_gap_r27", SVector(-0.1, 0.0), SVector(3.5, 2.0), (2, 2); degrees = (1, 1)
        )
        fp_gap = build_flowpath_plan(
            zone_g, X0, blk2, cs;
            hub_verts = sort!(unique(sl_p.face_nodes)),
            shroud_verts = Int[], inlet_verts = Int[], n_blades = 0
        )
        sl_surf = MeshAmoeba._mo_slide_surface_from_flowpath(fp_gap)
        ps_gap = build_post_smoothing_plan(
            zone_g, X0, Int[];
            opts = PostSmoothingOptions(; enabled = true, bl_weight = 1.0),
            fixed_wall_patch_names = ["fx_wall"],
            slide_patch_names = ["sl_roof"], slide_surface = sl_surf
        )
        @test length(ps_gap.agg_u) < length(ps_gap.core_u) + length(ps_gap.bl_edges)
        @test all(ps_gap.agg_u[k] < ps_gap.agg_v[k] for k in eachindex(ps_gap.agg_u))

        # 3. Direct harmonic two-sided curtain: both outward and inward stencils carry 0 < s_blend < 1
        bl_refs = ps_gap.bl_refs
        in_out_bl = filter(e -> e.s_blend > 0.0 && e.s_blend < 1.0, ps_gap.bl_edges)
        @test !isempty(in_out_bl)
        @test all(0.0 <= e.s_blend <= 1.0 for e in ps_gap.bl_edges)
        # Verify exact energy equality between aggregated (agg_W, agg_F, agg_E0) and stencil sum
        XA = copy(X0)
        for v in axes(XA, 2)
            XA[1, v] += 0.015 * sin(2.0 * X0[2, v])
            XA[3, v] += 0.010 * cos(2.0 * X0[1, v])
        end
        opts = PostSmoothingOptions(; enabled = true, bl_weight = 2.0, untangle_weight = 0.0)
        stage = MeshAmoeba._mo_build_stage_data(XA, ps_gap, opts)
        E_ref = 0.0
        eps_l2 = 1.0e-24
        for k in eachindex(ps_gap.core_u)
            u, v = ps_gap.core_u[k], ps_gap.core_v[k]
            dA = MeshAmoeba._mo_get_pt(XA, v) - MeshAmoeba._mo_get_pt(XA, u)
            w = 1.0 / (dot(dA, dA) + eps_l2)
            e = MeshAmoeba._mo_get_pt(X0, v) - MeshAmoeba._mo_get_pt(X0, u)
            E_ref += 0.5 * w * dot(e - dA, e - dA)
        end
        for be in ps_gap.bl_edges
            bf = bl_refs[be.ref_idx]
            n0 = SVector(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
            M_f = MeshAmoeba._mo_ref_frame_M(bf, XA)
            b = MeshAmoeba._mo_get_pt(XA, be.gl) - MeshAmoeba._mo_get_pt(XA, be.gw)
            t_ij, we = MeshAmoeba._mo_bl_edge_target_weight(
                M_f, n0, be.e0, b, be.l0_sq, be.h_a, be.s_blend, 2.0, be.inv_deg, eps_l2
            )
            e = MeshAmoeba._mo_get_pt(X0, be.gl) - MeshAmoeba._mo_get_pt(X0, be.gw)
            E_ref += 0.5 * we * dot(e - t_ij, e - t_ij)
        end
        E_agg = stage.agg_E0
        for k in eachindex(ps_gap.agg_u)
            res = (MeshAmoeba._mo_get_pt(X0, ps_gap.agg_v[k]) -
                   MeshAmoeba._mo_get_pt(X0, ps_gap.agg_u[k])) - stage.agg_t[k]
            E_agg += 0.5 * stage.agg_W[k] * dot(res, res)
        end
        @test isapprox(E_agg, E_ref; rtol = 1.0e-12, atol = 1.0e-14)
        # Pure-core guard (bl_weight = 0.0) produces exact zero RHS without w * dA / w roundoff.
        stage_core0 = MeshAmoeba._mo_build_stage_data(
            XA, ps_gap,
            PostSmoothingOptions(; enabled = true, bl_weight = 0.0, untangle_weight = 0.0)
        )
        @test maximum(norm.(stage_core0.rhs_free)) < 1.0e-14
    end

    @testset "Round 29: P0 Correctness Guards & Target-Normalized D_*" begin
        # 1. Reversed-orientation & mixed-orientation PENTA_6 marching (_MO_PEN_TRI_OPP)
        @test MeshAmoeba._MO_PEN_TRI_OPP == ((4, 5, 6), (1, 3, 2))
        @test MeshAmoeba._QD_PEN_TRI_OPP == ((4, 5, 6), (1, 3, 2))
        # Build a 2-layer prism stack whose bottom cell enters via face 2 (4,6,5)
        # Cell 1 (1,2,3,4,5,6): e1=(0,1,0), e2=(1,0,0), e3=(0,0,-0.5) => det = +0.5 > 0
        # Wall tri on cell 1 is face 2: (4,6,5) at z=0; cell 2 sits on face 1 (1,2,3) -> (7,8,9)
        X_rev = [0.0 0.0 1.0 0.0 0.0 1.0 0.0 0.0 1.0;
                 0.0 1.0 0.0 0.0 1.0 0.0 0.0 1.0 0.0;
                 0.5 0.5 0.5 0.0 0.0 0.0 1.2 1.2 1.2]
        cn_rev = [1, 2, 3, 4, 5, 6, 1, 3, 2, 7, 9, 8]
        co_rev = [1, 7, 13]
        p_wall = BoundaryPatch("wall", [CGNS_TRI_3], [4, 6, 5], [1, 4])
        p_top = BoundaryPatch("top", [CGNS_TRI_3], [7, 8, 9], [1, 4])
        z_rev = UnstructuredZone{Float64}(
            "rev_prism", X_rev, [CGNS_PENTA_6, CGNS_PENTA_6], cn_rev, co_rev,
            Dict("wall" => p_wall, "top" => p_top)
        )
        # Verify face-2 marching in _mo_find_next_cell matches (4->1, 6->3, 5->2) directly
        v_cells = [Int[] for _ in 1:9]
        for e in 1:2, v in cell_vertices(z_rev, e)

            push!(v_cells[v], e)
        end
        ne_r, _, op_r = MeshAmoeba._mo_find_next_cell(z_rev, v_cells, (4, 6, 5, 0), 3, 0)
        @test ne_r == 1
        @test op_r[1:3] == (1, 3, 2)
        plan_rev = build_post_smoothing_plan(
            z_rev, X_rev, [4, 5, 6];
            opts = PostSmoothingOptions(; enabled = true, untangle_weight = 10.0)
        )
        @test length(plan_rev.bl_edges) == 3
        @test all(
            (e.gw, e.gl) in ((4, 1), (5, 2), (6, 3)) for e in plan_rev.bl_edges
        )
        # Check quality_diagnostics face-2 height & angle match exact extrusion height 0.5
        st_rev = wall_boundary_layer_stats(z_rev, [4, 5, 6]; X_base = X_rev)
        @test isapprox(st_rev.med_h, 0.5; atol = 1.0e-12)
        @test isapprox(st_rev.med_angle_deg, 90.0; atol = 1.0e-10)

        # 2. Invalid baseline negative corner is rejected with ArgumentError (never flips cor_s)
        X_bad = copy(X_rev)
        X_bad[3, 1] = -0.2
        X_bad[3, 2] = -0.2
        X_bad[3, 3] = -0.2
        z_bad = UnstructuredZone{Float64}(
            "bad_prism", X_bad, [CGNS_PENTA_6, CGNS_PENTA_6], cn_rev, co_rev,
            Dict("wall" => p_wall, "top" => p_top)
        )
        err_bad = try
            build_post_smoothing_plan(
                z_bad, X_bad, [4, 5, 6];
                opts = PostSmoothingOptions(; enabled = true)
            )
            nothing
        catch e
            e
        end
        @test err_bad isa ArgumentError
        msg_bad = sprint(showerror, err_bad)
        @test occursin("bad_prism", msg_bad)
        @test occursin("cell=", msg_bad)
        @test occursin("corner=", msg_bad)

        # 3. Unconverged IFT Enzyme AD throws ErrorException, while primal still returns mesh + warning
        z_ad, wall_ad = _make_hex_cube_zone(4, 4, 4; stretch_y = true)
        X0_ad = copy(z_ad.coords)
        XA_ad = copy(X0_ad)
        for v in axes(XA_ad, 2)
            # Strong shear so barrier corners activate immediately and 1 Newton step cannot reach 1e-12
            if 0.0 < X0_ad[2, v] < 1.0
                XA_ad[1, v] += 0.65 * sin(pi * X0_ad[2, v])
                XA_ad[3, v] += 0.30 * sin(pi * X0_ad[2, v]) * cos(pi * X0_ad[1, v])
            end
        end
        opts_nc = PostSmoothingOptions(; enabled = true, target_scaled_jacobian = 0.85,
            bl_weight = 2.0, untangle_weight = 100.0, grad_tol = 1.0e-12,
            max_newton_iter = 1)
        plan_ad = build_post_smoothing_plan(z_ad, X0_ad, wall_ad; opts = opts_nc)
        stage_nc = MeshAmoeba._mo_build_stage_data(XA_ad, plan_ad, opts_nc)
        @test !isempty(MeshAmoeba._mo_build_active_corners(XA_ad, stage_nc, plan_ad).c_idx)
        Xo_nc = similar(XA_ad)
        st_nc = @test_logs (:warn, r"did not reach grad_tol") MeshAmoeba._post_smooth_solve_fixed_stats!(
            Xo_nc, XA_ad, plan_ad, opts_nc
        )
        @test !st_nc.converged
        @test_logs (:warn, r"did not reach grad_tol") begin
            @test_throws ErrorException Enzyme.autodiff(
                Enzyme.Forward,
                MeshAmoeba._post_smooth_kernel!,
                Duplicated(copy(XA_ad), zeros(size(XA_ad))),
                Duplicated(copy(XA_ad), randn(size(XA_ad))),
                Const(plan_ad),
                Const(opts_nc)
            )
        end

        # 4. Target-normalized D_* determinant scaling + exact Forward/Reverse Enzyme AD vs FD
        # Stretch Stage-1 BL edge and shear strongly so barrier corners stay active at X_star
        XA_d = copy(X0_ad)
        for v in axes(XA_d, 2)
            if 0.0 < X0_ad[2, v] < 1.0
                XA_d[2, v] = min(0.95, X0_ad[2, v] * 1.45)
                XA_d[1, v] += 0.65 * sin(pi * X0_ad[2, v])
                XA_d[3, v] += 0.20 * sin(pi * X0_ad[1, v]) * sin(pi * X0_ad[2, v])
            end
        end
        opts_d = PostSmoothingOptions(;
            enabled = true, target_scaled_jacobian = 0.96, bl_weight = 2.0,
            untangle_weight = 50.0, grad_tol = 1.0e-10, max_newton_iter = 80
        )
        plan_d = build_post_smoothing_plan(z_ad, X0_ad, wall_ad; opts = opts_d)
        @test size(plan_d.cor_edge_agg) == (3, size(plan_d.cor_v, 2))
        @test any(>(0), plan_d.cor_edge_agg)
        @test all(==(1.0), plan_d.cor_s)
        stage_d = MeshAmoeba._mo_build_stage_data(XA_d, plan_d, opts_d)
        ac_d = MeshAmoeba._mo_build_active_corners(XA_d, stage_d, plan_d)
        @test !isempty(ac_d.c_idx)
        # Verify last-iteration Newton convergence returns :converged (P0-5)
        Xo_full = similar(XA_d)
        st_full = MeshAmoeba._post_smooth_solve_fixed_stats!(Xo_full, XA_d, plan_d, opts_d)
        @test st_full.converged && st_full.newton_iters >= 1
        @test !isempty(MeshAmoeba._mo_build_active_corners(Xo_full, stage_d, plan_d).c_idx)
        opts_exact = PostSmoothingOptions(;
            enabled = true, target_scaled_jacobian = 0.96, bl_weight = 2.0,
            untangle_weight = 50.0, grad_tol = 1.0e-10,
            max_newton_iter = st_full.newton_iters
        )
        Xo_ex = similar(XA_d)
        st_ex = MeshAmoeba._post_smooth_solve_fixed_stats!(Xo_ex, XA_d, plan_d, opts_exact)
        @test st_ex.converged && st_ex.status === :converged &&
              st_ex.newton_iters == st_full.newton_iters
        # Verify Forward JVP vs central FD through D_*
        rng_d = Random.MersenneTwister(29)
        dXA_d = 0.01 .* randn(rng_d, size(XA_d))
        for v in axes(XA_d, 2)
            (0.0 < X0_ad[1, v] < 1.0 && 0.0 < X0_ad[2, v] < 1.0 &&
             0.0 < X0_ad[3, v] < 1.0) &&
                (dXA_d[:, v] .= 0.0)
        end
        Xo_d = similar(XA_d)
        dXo_d = zeros(size(XA_d))
        Enzyme.autodiff(
            Enzyme.Forward,
            MeshAmoeba._post_smooth_kernel!,
            Duplicated(Xo_d, dXo_d),
            Duplicated(copy(XA_d), copy(dXA_d)),
            Const(plan_d),
            Const(opts_d)
        )
        h_d = 1.0e-6
        Xp_d = similar(XA_d)
        Xm_d = similar(XA_d)
        MeshAmoeba._post_smooth_kernel!(Xp_d, XA_d .+ h_d .* dXA_d, plan_d, opts_d)
        MeshAmoeba._post_smooth_kernel!(Xm_d, XA_d .- h_d .* dXA_d, plan_d, opts_d)
        fd_d = (Xp_d .- Xm_d) ./ (2.0 * h_d)
        @test norm(dXo_d .- fd_d) / max(norm(fd_d), 1.0e-12) < 1.0e-5
        # Verify Reverse VJP dot-product consistency through D_*
        Xo_b = randn(rng_d, size(XA_d))
        XA_bar = zeros(size(XA_d))
        Enzyme.autodiff(
            Enzyme.Reverse,
            MeshAmoeba._post_smooth_kernel!,
            Duplicated(copy(XA_d), copy(Xo_b)),
            Duplicated(copy(XA_d), XA_bar),
            Const(plan_d),
            Const(opts_d)
        )
        lhs_dp = dot(Xo_b, dXo_d)
        rhs_dp = dot(XA_bar, dXA_d)
        @test isapprox(lhs_dp, rhs_dp; rtol = 1.0e-6, atol = 1.0e-10)

        # 5. Fully fixed inverted tetrahedron is rejected by P0-2 / P1-1
        X_fix_inv = [0.0 1.0 0.0 0.0;
                     0.0 0.0 1.0 0.0;
                     0.0 0.0 0.0 -1.0]
        p_all = BoundaryPatch(
            "all", fill(CGNS_TRI_3, 4),
            [1, 2, 3, 1, 2, 4, 2, 3, 4, 3, 1, 4],
            [1, 4, 7, 10, 13]
        )
        z_fix_inv = UnstructuredZone{Float64}(
            "fix_inv_tet", X_fix_inv, [CGNS_TETRA_4], [1, 2, 3, 4], [1, 5],
            Dict("all" => p_all)
        )
        @test_throws ArgumentError build_post_smoothing_plan(
            z_fix_inv, X_fix_inv, [1, 2, 3, 4];
            opts = PostSmoothingOptions(; enabled = true)
        )

        # 6. Implicit linear-solve convergence guard (P1-3)
        @test MeshAmoeba._mo_require_linear_converged_for_ad(
            12, 1.0e-11, 1.0e-10, "unit"
        ) === nothing
        @test_throws ErrorException MeshAmoeba._mo_require_linear_converged_for_ad(
            1000, 1.0e-6, 1.0e-10, "unit"
        )
        @test_throws ErrorException MeshAmoeba._mo_require_linear_converged_for_ad(
            5, NaN, 1.0e-10, "unit"
        )
    end

    @testset "Multi-Layer Sliding, Bilateral Gap, Junction Attenuation & Internal Patches" begin
        # 1. Helper: cylindrical flat-endwall slide surface on constant radius r = R_top
        function _make_cyl_slide_surf(X0::Matrix{Float64}, z_min::Float64, z_max::Float64)
            nv = size(X0, 2)
            # 2x2 linear meridional B-spline mapping u in [0,1] -> z in [z_min, z_max], v in [0,1] -> r in [0.5, 1.5]
            cp = zeros(2, 2, 2)
            cp[1, 1, 1] = z_min
            cp[2, 1, 1] = 0.5
            cp[1, 2, 1] = z_max
            cp[2, 2, 1] = 0.5
            cp[1, 1, 2] = z_min
            cp[2, 1, 2] = 1.5
            cp[1, 2, 2] = z_max
            cp[2, 2, 2] = 1.5
            knots = ([0.0, 0.0, 1.0, 1.0], [0.0, 0.0, 1.0, 1.0])
            origin = SVector(0.0, 0.0, 0.0)
            e1 = SVector(0.0, 1.0, 0.0)
            e2 = SVector(0.0, 0.0, 1.0)
            e3 = SVector(1.0, 0.0, 0.0)
            r_ref = [hypot(X0[2, v], X0[3, v]) for v in 1:nv]
            u0 = [(X0[1, v] - z_min) / (z_max - z_min) for v in 1:nv]
            th0 = [atan(X0[3, v], X0[2, v]) for v in 1:nv]
            h0 = [clamp(r_ref[v] - 0.5, 0.0, 1.0) for v in 1:nv]
            return MeshAmoeba.MeridionalSlideSurface{Float64}(
                origin, e1, e2, e3, cp, (1, 1), knots,
                Float64[], Float64[], 1, Float64[],
                true, z_min, z_max,
                h0, u0, falses(nv),
                z_max - z_min, r_ref
            )
        end

        # 2. Hex8 bilateral wall-to-wall gap with sliding top wall releases tangential mismatch
        nx_g, nz_g, ny_g = 3, 5, 7
        nv_g = nx_g * nz_g * ny_g
        vid_g(i, k, j) = i + nx_g * ((k - 1) + nz_g * (j - 1))
        X0_g = Matrix{Float64}(undef, 3, nv_g)
        for j in 1:ny_g, k in 1:nz_g, i in 1:nx_g
            v = vid_g(i, k, j)
            x = 0.2 + 0.1 * (i - 1)
            th = -0.10 + 0.05 * (k - 1)
            r = 1.0 + 0.05 * (j - 1) / (ny_g - 1)
            X0_g[1, v] = x
            X0_g[2, v] = r * cos(th)
            X0_g[3, v] = r * sin(th)
        end
        types_g = UInt8[]
        nodes_g = Int[]
        offs_g = Int[1]
        for j in 1:(ny_g - 1), k in 1:(nz_g - 1), i in 1:(nx_g - 1)
            push!(types_g, CGNS_HEXA_8)
            append!(nodes_g,
                (
                    vid_g(i, k, j + 1), vid_g(i + 1, k, j + 1), vid_g(i + 1, k + 1, j + 1),
                    vid_g(i, k + 1, j + 1), vid_g(i, k, j), vid_g(i + 1, k, j),
                    vid_g(i + 1, k + 1, j), vid_g(i, k + 1, j)
                ))
            push!(offs_g, length(nodes_g) + 1)
        end
        function _qpatch_g(name, qs)
            fn = Int[]
            fo = Int[1]
            for q in qs
                append!(fn, q)
                push!(fo, length(fn) + 1)
            end
            return BoundaryPatch(name, fill(CGNS_QUAD_4, length(qs)), fn, fo)
        end
        p_bot = _qpatch_g("TipCap",
            [(vid_g(i, k, 1), vid_g(i + 1, k, 1), vid_g(i + 1, k + 1, 1),
                 vid_g(i, k + 1, 1)) for k in 1:(nz_g - 1) for i in 1:(nx_g - 1)])
        p_top = _qpatch_g("Shroud",
            [(vid_g(i, k, ny_g), vid_g(i + 1, k, ny_g), vid_g(i + 1, k + 1, ny_g),
                 vid_g(i, k + 1, ny_g)) for k in 1:(nz_g - 1) for i in 1:(nx_g - 1)])
        p_int = _qpatch_g("Internal",
            [(vid_g(1, k, j), vid_g(1, k + 1, j), vid_g(1, k + 1, j + 1),
                 vid_g(1, k, j + 1)) for j in 1:(ny_g - 1) for k in 1:(nz_g - 1)])
        p_side = _qpatch_g("Sides",
            vcat(
                [(vid_g(nx_g, k, j), vid_g(nx_g, k + 1, j), vid_g(nx_g, k + 1, j + 1),
                     vid_g(nx_g, k, j + 1)) for j in 1:(ny_g - 1) for k in 1:(nz_g - 1)],
                [(vid_g(i, 1, j), vid_g(i + 1, 1, j), vid_g(i + 1, 1, j + 1),
                     vid_g(i, 1, j + 1)) for j in 1:(ny_g - 1) for i in 1:(nx_g - 1)],
                [(vid_g(i, nz_g, j), vid_g(i + 1, nz_g, j), vid_g(i + 1, nz_g, j + 1),
                     vid_g(i, nz_g, j + 1)) for j in 1:(ny_g - 1) for i in 1:(nx_g - 1)]
            ))
        z_gap = UnstructuredZone{Float64}(
            "bilat_gap", X0_g, types_g, nodes_g, offs_g,
            Dict("TipCap" => p_bot, "Shroud" => p_top,
                "Internal" => p_int, "Sides" => p_side)
        )
        surf_g = _make_cyl_slide_surf(X0_g, 0.0, 1.0)
        opts_g = PostSmoothingOptions(;
            enabled = true, bl_weight = 1.0, grad_tol = 1.0e-10, max_newton_iter = 40
        )
        # Verify internal_patch_names unpins Internal vertices from outer_fixed.
        plan_g = build_post_smoothing_plan(
            z_gap, X0_g, collect(1:nv_g);
            opts = opts_g,
            internal_patch_names = ["Internal"],
            fixed_wall_patch_names = ["TipCap"],
            slide_patch_names = ["Shroud"],
            slide_surface = surf_g
        )
        @test plan_g.v2dof[vid_g(1, 3, 3)] > 0
        @test plan_g.is_sliding[vid_g(1, 3, ny_g)]
        plan_g_frozen = build_post_smoothing_plan(
            z_gap, X0_g, collect(1:nv_g);
            opts = opts_g,
            fixed_wall_patch_names = ["TipCap"],
            slide_patch_names = ["Shroud"],
            slide_surface = surf_g
        )
        @test plan_g_frozen.v2dof[vid_g(1, 3, 3)] == 0

        # Apply strong linear circumferential shear across the gap; sliding Shroud must release it.
        XA_g = copy(X0_g)
        for j in 1:ny_g, k in 1:nz_g, i in 1:nx_g
            v = vid_g(i, k, j)
            frac = (j - 1) / (ny_g - 1)
            th = -0.10 + 0.05 * (k - 1) + 0.04 * frac * sin(pi * (k - 1) / (nz_g - 1))
            r = 1.0 + 0.05 * frac
            XA_g[2, v] = r * cos(th)
            XA_g[3, v] = r * sin(th)
        end
        X2_g = copy(XA_g)
        _, _, st_g = MeshAmoeba._post_smooth_solve_slide!(
            X2_g, copy(XA_g), surf_g.cp0_2d, plan_g, opts_g
        )
        @test st_g.converged && st_g.status === :converged
        # Center sliding vertex (i=1, k=3, j=ny_g) must slide back toward tip theta!
        v_sl_top = vid_g(1, 3, ny_g)
        v_fx_bot = vid_g(1, 3, 1)
        th_A = atan(XA_g[3, v_sl_top], XA_g[2, v_sl_top])
        th_2 = atan(X2_g[3, v_sl_top], X2_g[2, v_sl_top])
        th_0 = atan(X0_g[3, v_fx_bot], X0_g[2, v_fx_bot])
        @test abs(th_2 - th_0) < 0.35 * abs(th_A - th_0)
        # Check smooth layer-to-layer kink along radial column (i=1, k=3, j=1..ny_g)
        for j in 2:(ny_g - 1)
            e_prev = X2_g[:, vid_g(1, 3, j)] .- X2_g[:, vid_g(1, 3, j - 1)]
            e_cur = X2_g[:, vid_g(1, 3, j + 1)] .- X2_g[:, vid_g(1, 3, j)]
            kink = acosd(clamp(dot(e_prev / norm(e_prev), e_cur / norm(e_cur)), -1.0, 1.0))
            @test kink < 5.0
        end
        # Check bilateral gap stencils exist with s_blend == 0 and sum to 1 per stack.
        @test any(be -> be.s_blend == 0.0 && be.inv_deg < 1.0, plan_g.bl_edges)

        # 3. Unstructured Penta6 + Tetra4 sliding wall terminates smoothly with zero NaN.
        # Build a 3-layer prism stack on y=0 (sliding) capped by a valid positive tet.
        X0_p = [0.0 1.0 0.0 0.0 1.0 0.0 0.0 1.0 0.0 0.0 1.0 0.0 0.25;
                0.0 0.0 0.0 0.1 0.1 0.1 0.25 0.25 0.25 0.5 0.5 0.5 0.9;
                0.0 0.0 1.0 0.0 0.0 1.0 0.0 0.0 1.0 0.0 0.0 1.0 0.25]
        # Orient tri faces so cell volumes are positive.
        types_p = [CGNS_PENTA_6, CGNS_PENTA_6, CGNS_PENTA_6, CGNS_TETRA_4]
        nodes_p = [
            1, 3, 2, 4, 6, 5,
            4, 6, 5, 7, 9, 8,
            7, 9, 8, 10, 12, 11,
            10, 12, 11, 13
        ]
        offs_p = [1, 7, 13, 19, 23]
        pa_bot = BoundaryPatch("SlideTri", [CGNS_TRI_3], [1, 3, 2], [1, 4])
        z_pt = UnstructuredZone{Float64}(
            "penta_tet", X0_p, types_p, nodes_p, offs_p,
            Dict("SlideTri" => pa_bot)
        )
        # Ensure positive baseline orientation before plan build
        q_pt = compute_zone_quality(z_pt)
        @test q_pt.n_inverted == 0 && q_pt.n_negative_jacobian == 0
        raw_v2f_p = collect(1:13)
        raw_v2f_p[13] = 0
        _, _, sl_v_p = MeshAmoeba._mo_build_patch_face_sets(z_pt, ["SlideTri"])
        _, sl_t_p, _ = MeshAmoeba._mo_build_patch_face_sets(z_pt, ["SlideTri"])
        sl_q_p = Set{NTuple{4, Int}}()
        bl_refs_p, bl_edges_p, _ = MeshAmoeba._mo_build_marched_bl!(
            z_pt, X0_p, Set{NTuple{4, Int}}(), Set{NTuple{3, Int}}(), Set{Int}(),
            sl_q_p, sl_t_p, sl_v_p, raw_v2f_p; k_bl = 18, m_inner = 3, k_gap = 24
        )
        @test length(bl_refs_p) == 1
        # Shallow sliding Penta6 stack (depth 3 == default m_inner=3) still ramps to s = 1.0!
        s_vals_p = sort!(unique([be.s_blend for be in bl_edges_p]))
        @test length(s_vals_p) >= 2
        @test s_vals_p[1] == 0.0
        @test isapprox(s_vals_p[end], 1.0; atol = 1.0e-12)
        # Verify forward/reverse AD consistency on bilateral gap Hex8 sliding solve.
        dXA_g = zeros(size(XA_g))
        dXA_g[3, vid_g(2, 3, 1)] = 0.02
        Xo_g = similar(XA_g)
        dXo_g = zeros(size(XA_g))
        Enzyme.autodiff(
            Enzyme.Forward,
            MeshAmoeba._post_smooth_kernel_slide!,
            Duplicated(Xo_g, dXo_g),
            Duplicated(copy(XA_g), copy(dXA_g)),
            Duplicated(copy(surf_g.cp0_2d), zeros(size(surf_g.cp0_2d))),
            Const(plan_g),
            Const(opts_g)
        )
        h_g = 1.0e-6
        Xp_g = similar(XA_g)
        Xm_g = similar(XA_g)
        MeshAmoeba._post_smooth_kernel_slide!(
            Xp_g, XA_g .+ h_g .* dXA_g, surf_g.cp0_2d, plan_g, opts_g
        )
        MeshAmoeba._post_smooth_kernel_slide!(
            Xm_g, XA_g .- h_g .* dXA_g, surf_g.cp0_2d, plan_g, opts_g
        )
        fd_g = (Xp_g .- Xm_g) ./ (2.0 * h_g)
        @test norm(dXo_g .- fd_g) / max(norm(fd_g), 1.0e-12) < 1.0e-5
        rng_g = Random.MersenneTwister(31)
        Xo_bar = randn(rng_g, size(XA_g))
        XA_bar = zeros(size(XA_g))
        Enzyme.autodiff(
            Enzyme.Reverse,
            MeshAmoeba._post_smooth_kernel_slide!,
            Duplicated(copy(Xo_g), copy(Xo_bar)),
            Duplicated(copy(XA_g), XA_bar),
            Duplicated(copy(surf_g.cp0_2d), zeros(size(surf_g.cp0_2d))),
            Const(plan_g),
            Const(opts_g)
        )
        lhs_g = dot(Xo_bar, dXo_g)
        rhs_g = dot(XA_bar, dXA_g)
        @test isapprox(lhs_g, rhs_g; rtol = 1.0e-6, atol = 1.0e-10)

        # 4. Fixed-sliding junction attenuation: 65 deg sheared wedge keeps 0/0 validity.
        # Attach a fixed vertical wall at k=1 (intersecting sliding Shroud/Hub) and lean it 65 deg.
        z_junc, _, _ = _make_hex_cube_zone(4, 5, 4; stretch_y = true)
        X0_j = copy(z_junc.coords)
        surf_j = MeshAmoeba.MeridionalSlideSurface{Float64}(
            SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0), SVector(0.0, 0.0, 1.0),
            SVector(1.0, 0.0, 0.0),
            let cp = zeros(2, 2, 2)
                cp[1, 1, 1] = 0.0
                cp[2, 1, 1] = 0.0
                cp[1, 2, 1] = 1.0
                cp[2, 2, 1] = 0.0
                cp[1, 1, 2] = 0.0
                cp[2, 1, 2] = 2.0
                cp[1, 2, 2] = 1.0
                cp[2, 2, 2] = 2.0
                cp
            end,
            (1, 1), ([0.0, 0.0, 1.0, 1.0], [0.0, 0.0, 1.0, 1.0]),
            Float64[], Float64[], 1, Float64[],
            true, 0.0, 1.0,
            [0.5 * clamp(X0_j[2, v], 0.0, 2.0) for v in axes(X0_j, 2)],
            [clamp(X0_j[1, v], 0.0, 1.0) for v in axes(X0_j, 2)],
            falses(size(X0_j, 2)),
            1.0, [max(hypot(X0_j[2, v], X0_j[3, v]), 0.1) for v in axes(X0_j, 2)]
        )
        # Shift y slightly upward so r > 0 everywhere on cylindrical chart.
        X0_j[2, :] .+= 1.0
        for v in axes(X0_j, 2)
            surf_j.h0[v] = 0.5 * X0_j[2, v]
            surf_j.r_ref[v] = hypot(X0_j[2, v], X0_j[3, v])
        end
        plan_j = build_post_smoothing_plan(
            z_junc, X0_j, collect(1:size(X0_j, 2));
            opts = opts_g,
            fixed_wall_patch_names = ["x0"],
            slide_patch_names = ["wall_y0"],
            slide_surface = surf_j
        )
        XA_j = copy(X0_j)
        # Lean the fixed x0 wall strongly (+z shear proportional to height above wall_y0).
        lean_slope = tand(65.0)
        for v in axes(XA_j, 2)
            dy = X0_j[2, v] - 1.0
            blend_x = clamp(1.0 - X0_j[1, v], 0.0, 1.0)
            XA_j[3, v] += 0.25 * lean_slope * dy * blend_x
        end
        X2_j = copy(XA_j)
        _, _, st_j = MeshAmoeba._post_smooth_solve_slide!(
            X2_j, copy(XA_j), surf_j.cp0_2d, plan_j, opts_g
        )
        @test st_j.converged
        z_j_chk = deepcopy(z_junc)
        copyto!(z_j_chk.coords, X2_j)
        qj = compute_zone_quality(z_j_chk)
        @test qj.n_inverted == 0 && qj.n_negative_jacobian == 0
        # Confirm fixed-wall attenuation (`s_fx_v`) and inward gap-curtain marching are removed:
        # sliding-wall first-layer stencils retain pure s_blend == 0.0 even adjacent to x0.
        y0_refs = Set(i
        for (i, bf) in enumerate(plan_j.bl_refs)
        if all(v -> v in z_junc.patches["wall_y0"].face_nodes, bf.ref_v))
        @test any(
            be -> (be.ref_idx in y0_refs) && isapprox(be.s_blend, 0.0; atol = 1.0e-12),
            plan_j.bl_edges)
        @test all(
            be -> !(be.ref_idx in y0_refs) ||
                  isapprox(be.s_blend, 0.0; atol = 1.0e-12) ||
                  isapprox(be.s_blend, 1.0; atol = 1.0e-12),
            plan_j.bl_edges)

        # 5. Regression: canonical sliding-face check prevents false-positive gap pairing
        # on a 1-cell-thick fixed wall strip bounded by perpendicular sliding walls.
        z_fp, _, _ = _make_hex_cube_zone(2, 5, 4)
        fx_q_fp, fx_t_fp, fx_v_fp = MeshAmoeba._mo_build_patch_face_sets(z_fp, ["wall_y0"])
        sl_q_fp, sl_t_fp, sl_v_fp = MeshAmoeba._mo_build_patch_face_sets(z_fp, ["x0", "x1"])
        r_fp, b_fp, _ = MeshAmoeba._mo_build_marched_bl!(
            z_fp, z_fp.coords, fx_q_fp, fx_t_fp, fx_v_fp, sl_q_fp, sl_t_fp, sl_v_fp,
            ones(Int, size(z_fp.coords, 2))
        )
        @test length(r_fp) == 27
        @test !isempty(b_fp)

        # 6. Regression: no-slide fallback must never re-infer excluded :internal faces.
        p_fp_excl = build_post_smoothing_plan(
            z_fp, z_fp.coords, collect(z_fp.patches["x0"].face_nodes);
            opts = opts_g, internal_patch_names = ["x0"]
        )
        @test isempty(p_fp_excl.bl_refs)
        @test isempty(p_fp_excl.bl_edges)
    end

    @testset "C2 Determinant Barrier Helper Continuity & Scaling" begin
        w = 100.0
        for tau0 in (0.10, 0.02, 0.002)
            # C0/C1/C2 continuity at s = 0 (tau = tau0)
            e_m, g_m, h_m = MeshAmoeba._mo_barrier_eval_s(-1.0e-8, tau0, w)
            e_p, g_p, h_p = MeshAmoeba._mo_barrier_eval_s(1.0e-8, tau0, w)
            @test e_m == 0.0 && g_m == 0.0 && h_m == 0.0
            @test abs(e_p) < 1.0e-18 && abs(g_p) < 1.0e-12 && abs(h_p) < 1.0e-3

            # C0/C1/C2 continuity at s = 1 (tau = 0)
            e_l, g_l, h_l = MeshAmoeba._mo_barrier_eval_s(1.0 - 1.0e-7, tau0, w)
            e_r, g_r, h_r = MeshAmoeba._mo_barrier_eval_s(1.0 + 1.0e-7, tau0, w)
            @test isapprox(e_l, e_r; rtol = 1.0e-6)
            @test isapprox(g_l, g_r; rtol = 1.0e-6)
            @test isapprox(h_l, h_r; rtol = 1.0e-6)

            # Constant curvature at tau = 0 independent of tau0: 2 * w / tau_ref^2 = 20_000
            _, _, h_zero = MeshAmoeba._mo_barrier_eval_s(1.0, tau0, w)
            @test isapprox(h_zero, 2.0 * w / (0.10^2); rtol = 1.0e-12)

            # Finite-difference checks on both cubic (q > 0) and quadratic tail (q < 0)
            for s in (0.35, 1.8)
                tau = tau0 * (1.0 - s)
                dt = 1.0e-6 * tau0
                e0, g0, h0 = MeshAmoeba._mo_barrier_eval_s(s, tau0, w)
                ep, gp, _ = MeshAmoeba._mo_barrier_eval_s(1.0 - (tau + dt) / tau0, tau0, w)
                em, gm, _ = MeshAmoeba._mo_barrier_eval_s(1.0 - (tau - dt) / tau0, tau0, w)
                @test isapprox(g0, (ep - em) / (2.0 * dt); rtol = 1.0e-6)
                @test isapprox(h0, (gp - gm) / (2.0 * dt); rtol = 1.0e-6)
                @test e0 > 0.0 && g0 < 0.0 && h0 > 0.0
            end
        end
    end
end
