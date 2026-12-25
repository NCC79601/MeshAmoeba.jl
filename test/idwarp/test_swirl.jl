using Test
using Enzyme
using LinearAlgebra
using MeshAmoeba
using StaticArrays

@testset "Swirl Pre-Conditioning & AD" begin
    cs = CylindricalCoordSystem(
        SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0)
    )

    # Create a small sector of blade source points around r=0.10, z in [0, 0.05]
    zs = [0.0, 0.025, 0.05]
    rs = [0.08, 0.10, 0.12]
    n_src = length(zs) * length(rs)
    X_ref = Matrix{Float64}(undef, 3, n_src)
    X_def = Matrix{Float64}(undef, 3, n_src)
    col = 0
    for z in zs, r in rs

        col += 1
        theta0 = 0.2
        dt = -0.18 * (1.0 - z / 0.05) + 0.05 * (r - 0.08) / 0.04
        X_ref[:, col] .= (r * cos(theta0), r * sin(theta0), z)
        X_def[:, col] .= (r * cos(theta0 + dt), r * sin(theta0 + dt), z)
    end
    src_idx = collect(1:n_src)
    sf = build_swirl_field(X_ref, X_def, src_idx, cs; hz = 0.02, hr = 0.02)

    @testset "Inverse round-trip & axisymmetry" begin
        X_work = copy(X_def)
        apply_swirl_transform!(X_work, sf; sign = -1.0)
        # Check exact (z, r) preservation after un-swirl
        for j in axes(X_work, 2)
            @test isapprox(X_work[3, j], X_def[3, j]; atol = 1e-14)
            @test isapprox(
                hypot(X_work[1, j], X_work[2, j]),
                hypot(X_def[1, j], X_def[2, j]);
                atol = 1e-14
            )
        end
        apply_swirl_transform!(X_work, sf; sign = 1.0)
        @test maximum(abs.(X_work .- X_def)) < 1e-14
    end

    @testset "Rotational periodicity preservation" begin
        pitch = 2π / 15
        cp, sp = cos(pitch), sin(pitch)
        p_lo = SVector(0.10 * cos(0.15), 0.10 * sin(0.15), 0.01)
        p_hi = SVector(cp * p_lo[1] - sp * p_lo[2], sp * p_lo[1] + cp * p_lo[2], p_lo[3])
        X_pair = hcat(collect(p_lo), collect(p_hi))
        apply_swirl_transform!(X_pair, sf; sign = 1.0)
        q_lo = SVector(X_pair[1, 1], X_pair[2, 1], X_pair[3, 1])
        q_hi = SVector(X_pair[1, 2], X_pair[2, 2], X_pair[3, 2])
        q_lo_rot = SVector(
            cp * q_lo[1] - sp * q_lo[2], sp * q_lo[1] + cp * q_lo[2], q_lo[3]
        )
        @test norm(q_hi - q_lo_rot) < 1e-13
    end

    @testset "Volume preservation (det J == 1)" begin
        # Thin radial-axial-circumferential hexahedron inside the swirl field
        r0, r1 = 0.095, 0.105
        t0, t1 = 0.10, 0.25
        z0, z1 = 0.005, 0.015
        hex_nodes = [r0 * cos(t0) r1 * cos(t0) r1 * cos(t1) r0 * cos(t1) r0 * cos(t0) r1 * cos(t0) r1 * cos(t1) r0 * cos(t1);
                     r0 * sin(t0) r1 * sin(t0) r1 * sin(t1) r0 * sin(t1) r0 * sin(t0) r1 * sin(t0) r1 * sin(t1) r0 * sin(t1);
                     z0 z0 z0 z0 z1 z1 z1 z1]
        zone0 = UnstructuredZone(
            "swirl_hex", hex_nodes, [CGNS_HEXA_8], collect(1:8), [1, 9],
            Dict{String, BoundaryPatch}()
        )
        v0 = cell_volume(zone0, 1)
        hex_def = copy(hex_nodes)
        apply_swirl_transform!(hex_def, sf; sign = 1.0)
        zone1 = UnstructuredZone(
            "swirl_hex_def", hex_def, [CGNS_HEXA_8], collect(1:8), [1, 9],
            Dict{String, BoundaryPatch}()
        )
        v1 = cell_volume(zone1, 1)
        # Piecewise-trilinear hex volume is preserved to high precision for small Δθ(z,r)
        @test isapprox(v1, v0; rtol = 1e-3)
        # Exact continuous Jacobian determinant == 1 checked via FD in (z, r, θ)
        eps_fd = 1e-6
        qz, qr = 0.012, 0.102
        ddt_dz = (eval_swirl_dtheta(sf, qz + eps_fd, qr) -
                  eval_swirl_dtheta(sf, qz - eps_fd, qr)) / (2eps_fd)
        ddt_dr = (eval_swirl_dtheta(sf, qz, qr + eps_fd) -
                  eval_swirl_dtheta(sf, qz, qr - eps_fd)) / (2eps_fd)
        J_cyl = @SMatrix [1.0 0.0 0.0;
                          0.0 1.0 0.0;
                          ddt_dz ddt_dr 1.0]
        @test isapprox(det(J_cyl), 1.0; atol = 1e-12)
    end

    @testset "Upstream duct continuity (no underflow cliff)" begin
        sf_tight = build_swirl_field(X_ref, X_def, src_idx, cs)
        max_step = 0.0
        for z in range(-0.050, 0.0; step = 0.002)
            step_val = abs(
                eval_swirl_dtheta(sf_tight, z, 0.10) -
                eval_swirl_dtheta(sf_tight, z - 0.002, 0.10)
            )
            max_step = max(max_step, step_val)
        end
        @test max_step < 0.05
    end

    @testset "Far-field decay & zero-swirl identity" begin
        @test abs(eval_swirl_dtheta(sf, 10.0, 0.10)) < 1e-12
        sf0 = build_swirl_field(X_ref, X_ref, src_idx, cs)
        @test all(iszero, sf0.dtheta_src)
        X_id = copy(X_ref)
        apply_swirl_transform!(X_id, sf0; sign = 1.0)
        @test X_id == X_ref
    end

    @testset "Unbounded duct swirl (L_decay = Inf) & Enzyme AD" begin
        sf_inf = build_swirl_field(X_ref, X_def, src_idx, cs; L_decay = Inf)
        @test sf_inf.inv_Ldec2 == 0.0
        sw_up1 = eval_swirl_dtheta(sf_inf, -0.05, 0.10)
        sw_up2 = eval_swirl_dtheta(sf_inf, -0.10, 0.10)
        @test abs(sw_up1) > 0.05
        @test abs(sw_up1 - sw_up2) < 1e-3

        function swirl_inf_obj(x::Vector{Float64}, sf_in::SwirlField{Float64})::Float64
            X = reshape(copy(x), 3, :)
            apply_swirl_transform!(X, sf_in; sign = 1.0)
            s = 0.0
            @inbounds for j in axes(X, 2)
                s += 0.6 * X[1, j] - 1.1 * X[2, j] + 0.3 * X[3, j]
            end
            return s
        end
        X_mix_inf = hcat(X_ref[:, [5, 8]], [0.095 -0.02; 0.02 0.098; -0.020 -0.050])
        x_pt = vec(X_mix_inf)
        dx = [0.1, -0.2, 0.05, -0.1, 0.15, -0.04, 0.08, 0.03, -0.07, -0.05, 0.11, 0.02]
        eps_fd = 1e-6
        fd_jvp = (swirl_inf_obj(x_pt .+ eps_fd .* dx, sf_inf) -
                  swirl_inf_obj(x_pt .- eps_fd .* dx, sf_inf)) / (2eps_fd)
        fwd = Enzyme.autodiff(
            Enzyme.Forward, swirl_inf_obj, Duplicated(x_pt, dx), Const(sf_inf)
        )[1]
        @test isapprox(fwd, fd_jvp; rtol = 1e-6, atol = 1e-8)

        grad_rev = zeros(length(x_pt))
        Enzyme.autodiff(
            Enzyme.Reverse, swirl_inf_obj, Active, Duplicated(x_pt, grad_rev), Const(sf_inf)
        )
        grad_fd = zeros(length(x_pt))
        for i in eachindex(x_pt)
            xp = copy(x_pt)
            xm = copy(x_pt)
            xp[i] += eps_fd
            xm[i] -= eps_fd
            grad_fd[i] = (swirl_inf_obj(xp, sf_inf) - swirl_inf_obj(xm, sf_inf)) / (2eps_fd)
        end
        @test isapprox(grad_rev, grad_fd; rtol = 1e-6, atol = 1e-8)
    end

    @testset "Enzyme Forward & Reverse AD vs Central FD (inside & upstream)" begin
        function swirl_obj(x::Vector{Float64}, sf_in::SwirlField{Float64})::Float64
            X = reshape(copy(x), 3, :)
            apply_swirl_transform!(X, sf_in; sign = 1.0)
            s = 0.0
            @inbounds for j in axes(X, 2)
                s += 0.7 * X[1, j] - 1.3 * X[2, j] + 0.4 * X[3, j]
            end
            return s
        end
        # Mix strictly interior blade points and upstream duct points (avoid exact z_min/r_min C^1 seam for FD)
        X_mix = hcat(X_ref[:, [5, 8]], [0.095 -0.02; 0.02 0.098; -0.020 -0.035])
        x_pt = vec(X_mix)
        dx = [0.1, -0.2, 0.05, -0.1, 0.15, -0.04, 0.08, 0.03, -0.07, -0.05, 0.11, 0.02]
        eps_fd = 1e-6
        fd_jvp = (swirl_obj(x_pt .+ eps_fd .* dx, sf) -
                  swirl_obj(x_pt .- eps_fd .* dx, sf)) / (2eps_fd)
        fwd = Enzyme.autodiff(
            Enzyme.Forward, swirl_obj, Duplicated(x_pt, dx), Const(sf)
        )[1]
        @test isapprox(fwd, fd_jvp; rtol = 1e-6, atol = 1e-8)

        grad_rev = zeros(length(x_pt))
        Enzyme.autodiff(
            Enzyme.Reverse, swirl_obj, Active, Duplicated(x_pt, grad_rev), Const(sf)
        )
        grad_fd = zeros(length(x_pt))
        for i in eachindex(x_pt)
            xp = copy(x_pt)
            xm = copy(x_pt)
            xp[i] += eps_fd
            xm[i] -= eps_fd
            grad_fd[i] = (swirl_obj(xp, sf) - swirl_obj(xm, sf)) / (2eps_fd)
        end
        @test isapprox(grad_rev, grad_fd; rtol = 1e-6, atol = 1e-8)
    end

    @testset "TurbomachineryConfig YAML round-trip" begin
        raw_turbo = Dict(
            "endwall_patches" => ["Hub", "Shroud"],
            "swirl_preconditioning" => true
        )
        fc = parse_ffd_config(nothing, raw_turbo)
        @test fc.turbomachinery.swirl_preconditioning == true
        d_ser = MeshAmoeba._turbo_to_dict(fc.turbomachinery)
        @test d_ser["swirl_preconditioning"] == true
        fc_def = parse_ffd_config(nothing, Dict("endwall_patches" => ["Hub"]))
        @test fc_def.turbomachinery.swirl_preconditioning == false
        @test !haskey(MeshAmoeba._turbo_to_dict(fc_def.turbomachinery), "swirl_preconditioning")
    end

    @testset "Axial-slab Nyquist radial bandwidth on sloped coarse blade" begin
        # Sloped blade with 10 radial stations per axial station (dr_layer ~ 0.1 * r_span)
        n_z = 3
        n_r = 10
        n_pts = n_z * n_r
        Xr = Matrix{Float64}(undef, 3, n_pts)
        Xd = Matrix{Float64}(undef, 3, n_pts)
        k = 0
        for iz in 1:n_z, ir in 1:n_r

            k += 1
            z = 0.04 * (iz - 1)
            r = 0.05 + 0.01 * (iz - 1) + 0.05 * (ir - 1) / (n_r - 1)
            dth = 0.15 * (ir - 1) / (n_r - 1)
            Xr[:, k] .= (r, 0.0, z)
            Xd[:, k] .= (r * cos(dth), r * sin(dth), z)
        end
        sf_nyq = build_swirl_field(Xr, Xd, collect(1:n_pts), cs; L_decay = Inf)
        hr_eff = 1.0 / sqrt(sf_nyq.inv_hr2)
        dr_layer = 0.05 / (n_r - 1)
        @test hr_eff >= 1.5 * dr_layer - 1.0e-12
        # Verify smooth linear-like swirl profile at mid-chord (tiny second difference)
        rs = collect(range(0.062, 0.108; length = 25))
        vals = [eval_swirl_dtheta(sf_nyq, 0.04, r) for r in rs]
        d2 = [vals[i + 1] - 2.0 * vals[i] + vals[i - 1] for i in 2:(length(vals) - 1)]
        @test maximum(abs, d2) < 1.0e-3
    end
end
