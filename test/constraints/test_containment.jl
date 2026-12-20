using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using Enzyme
using MeshAmoeba

function _make_box_mesh(lo::SVector{3, Float64}, hi::SVector{3, Float64})
    x0, y0, z0 = lo
    x1, y1, z1 = hi
    coords = [x0 x1 x1 x0 x0 x1 x1 x0;
              y0 y0 y1 y1 y0 y0 y1 y1;
              z0 z0 z0 z0 z1 z1 z1 z1]
    quads = [1 5 1 2 3 4;
             4 6 2 3 4 1;
             3 7 6 7 8 5;
             2 8 5 6 7 8]
    tris = Matrix{Int}(undef, 3, 12)
    for f in 1:6
        a, b, c, d = quads[1, f], quads[2, f], quads[3, f], quads[4, f]
        k = 2 * (f - 1) + 1
        tris[1, k], tris[2, k], tris[3, k] = a, b, c
        tris[1, k + 1], tris[2, k + 1], tris[3, k + 1] = a, c, d
    end
    return coords, tris
end

function _make_ellipsoid_mesh(rx::Float64, ry::Float64, rz::Float64; n_lat = 8, n_lon = 12)
    verts = Vector{SVector{3, Float64}}()
    push!(verts, SVector(0.0, 0.0, -rz)) # south pole = 1
    for i in 1:(n_lat - 1)
        phi = -0.5 * pi + pi * i / n_lat
        cp, sp = cos(phi), sin(phi)
        for j in 0:(n_lon - 1)
            th = 2.0 * pi * j / n_lon
            push!(verts, SVector(rx * cp * cos(th), ry * cp * sin(th), rz * sp))
        end
    end
    push!(verts, SVector(0.0, 0.0, rz)) # north pole = end
    npole = length(verts)
    ring(i, j) = 1 + (i - 1) * n_lon + mod(j, n_lon) + 1
    tris_v = Int[]
    # South cap
    for j in 0:(n_lon - 1)
        push!(tris_v, 1, ring(1, j + 1), ring(1, j))
    end
    # Middle bands
    for i in 1:(n_lat - 2), j in 0:(n_lon - 1)

        a, b, c, d = ring(i, j), ring(i, j + 1), ring(i + 1, j + 1), ring(i + 1, j)
        push!(tris_v, a, b, c, a, c, d)
    end
    # North cap
    for j in 0:(n_lon - 1)
        push!(tris_v, npole, ring(n_lat - 1, j), ring(n_lat - 1, j + 1))
    end
    X = Matrix{Float64}(undef, 3, npole)
    for (k, v) in enumerate(verts)
        X[1, k], X[2, k], X[3, k] = v[1], v[2], v[3]
    end
    return X, reshape(tris_v, 3, div(length(tris_v), 3))
end

function _brute_force_clear(X_a, tris_a, X_b, tris_b, d_clear, rho)
    col(X, i) = SVector(X[1, i], X[2, i], X[3, i])
    dists = Float64[]
    for fa in axes(tris_a, 2), fb in axes(tris_b, 2)

        a1, a2, a3 = col(X_a, tris_a[1, fa]), col(X_a, tris_a[2, fa]),
        col(X_a, tris_a[3, fa])
        b1, b2, b3 = col(X_b, tris_b[1, fb]), col(X_b, tris_b[2, fb]),
        col(X_b, tris_b[3, fb])
        for d2 in tri_tri_15_dists_sq(a1, a2, a3, b1, b2, b3)
            push!(dists, d2 > floatmin(Float64) ? sqrt(d2) : 0.0)
        end
    end
    d_min = minimum(dists)
    return d_clear - d_min + log(sum(exp(rho * (d_min - d)) for d in dists)) / rho
end

function _check_containment_ad(c, X; tol_fd = 1e-9, w = [0.7, -1.3], h = 1e-4)
    cset = ConstraintSet(c)
    dX = 0.03 .* reshape([sin(0.8 * i) for i in eachindex(X)], size(X))
    g, dg, gbar = zeros(2), zeros(2), copy(w)
    constraints_jvp!(dg, cset, X, dX)
    gX = zeros(size(X))
    constraints_vjp!(gX, cset, X, gbar)
    fwd = dot(dg, w)
    rev = dot(gX, dX)
    @test abs(fwd - rev) < 1e-12

    eval_w = Xm -> (eval_constraints!(g, cset, Xm); dot(g, w))
    fd = (
        -eval_w(X .+ (2h) .* dX) + 8 * eval_w(X .+ h .* dX) -
        8 * eval_w(X .- h .* dX) + eval_w(X .- (2h) .* dX)
    ) / (12h)
    @test abs(fwd - fd) < tol_fd
    return gX
end

@testset "ObstacleContainmentConstraint & 3-Ray Parity" begin
    mktempdir() do tmp
        # Obstacle box STLs (both binary and ASCII round-trips via read_stl)
        bx_c, bx_t = _make_box_mesh(SVector(-0.3, -0.3, -0.3), SVector(0.3, 0.3, 0.3))
        stl_bin = joinpath(tmp, "obs_bin.stl")
        stl_asc = joinpath(tmp, "obs_asc.stl")
        write_stl(stl_bin, bx_c, bx_t; binary = true, solid_name = "obs_box")
        write_stl(stl_asc, bx_c, bx_t; binary = false, solid_name = "obs_box")
        obs_bin = read_stl(stl_bin)
        obs_asc = read_stl(stl_asc)
        @test check_watertight_manifold(obs_bin.tris) == 1
        @test check_watertight_manifold(obs_asc.tris) == 1

        @testset "Open Non-Watertight Intake-Lip (:keep_out)" begin
            # Open curved 3x2 sheet (NOT watertight)
            X_sheet0 = [0.0 0.25 0.5 0.0 0.25 0.5;
                        -0.25 -0.25 -0.25 0.25 0.25 0.25;
                        0.0 0.05 0.0 0.0 0.05 0.0]
            tris_sheet = [1 2 2 3; 2 5 3 6; 4 4 5 5]
            c_out = build_obstacle_containment_constraint(
                "lip_keepout", X_sheet0, tris_sheet, obs_asc;
                mode = :keep_out, min_clearance = 0.25, ks_rho = 30.0
            )
            @test n_constraint_outputs(c_out) == 2

            # (a) Valid far outside: L == 0, KS_clear < 0
            X_far = X_sheet0 .+ [0.0; 0.0; 0.85]
            g = zeros(2)
            @test eval_constraint!(g, 1, c_out, X_far) == 3
            @test g[2] == 0.0
            @test g[1] < 0.0
            @test is_topologically_valid(c_out, X_far)

            # Dual-BVH vs brute-force equivalence (primal & Reverse AD)
            ks_bf = _brute_force_clear(
                X_far, tris_sheet, obs_asc.coords0, obs_asc.tris, 0.25, 30.0)
            @test abs(g[1] - ks_bf) < 1e-13
            gX_bf = zeros(size(X_far))
            Enzyme.autodiff(
                Reverse, _brute_force_clear, Active,
                Duplicated(X_far, gX_bf), Const(tris_sheet),
                Const(obs_asc.coords0), Const(obs_asc.tris), Const(0.25), Const(30.0)
            )
            gX_dv = zeros(size(X_far))
            constraints_vjp!(gX_dv, ConstraintSet(c_out), X_far, [1.0, 0.0])
            @test norm(gX_dv - gX_bf) < 1e-12

            # (b) Valid outside but too close: L == 0, KS_clear > 0
            X_close = X_sheet0 .+ [0.0; 0.0; 0.42]
            eval_constraint!(g, 1, c_out, X_close)
            @test g[2] == 0.0
            @test g[1] > 0.0
            @test is_topologically_valid(c_out, X_close)
            # Perturb slightly off exact parallel alignment so d_min is smooth for FD
            X_close_gen = X_close .+
                          0.02 .*
                          reshape([cos(1.3 * i) for i in eachindex(X_close)], size(X_close))
            _check_containment_ad(c_out, X_close_gen; tol_fd = 1e-9, w = [1.0, 0.0])

            # (c) Transverse penetration: L > 0, invalid; L FD < 1e-9, KS Fwd==Rev < 1e-12
            X_pen = X_sheet0 .+ [0.0; 0.0; 0.27]
            eval_constraint!(g, 1, c_out, X_pen)
            @test g[2] > 0.0
            @test !is_topologically_valid(c_out, X_pen)
            # L_intersect recovery gradient exact vs FD; KS_clear checked vs brute-force AD (d_min == 0 cusp)
            _check_containment_ad(c_out, X_pen; tol_fd = 1e-9, w = [0.0, 1.0])
            _check_containment_ad(c_out, X_pen; tol_fd = 1e-4, w = [1.0, 0.0])

            # (d) Completely inside obstacle: L == 0, parity detects invalid!
            X_in = 0.2 .* X_sheet0
            eval_constraint!(g, 1, c_out, X_in)
            @test g[2] == 0.0
            @test !is_topologically_valid(c_out, X_in)

            # Non-watertight CFD surface must throw in :contain_inside mode
            @test_throws ArgumentError build_obstacle_containment_constraint(
                "bad", X_sheet0, tris_sheet, obs_asc; mode = :contain_inside
            )

            # Truncated vertex buffer must fail bounds check in is_topologically_valid
            @test_throws ArgumentError is_topologically_valid(c_out, X_far[:, 1:3])

            # SubArray (@view) Forward + Reverse AD for total_intersection_length
            X_pad = zeros(3, size(X_pen, 2) + 2)
            X_pad[:, 2:(end - 1)] .= X_pen
            dX_pen = 0.03 .* reshape([sin(0.8 * i) for i in eachindex(X_pen)], size(X_pen))
            dX_pad = zeros(size(X_pad))
            dX_pad[:, 2:(end - 1)] .= dX_pen
            X_view = @view X_pad[:, 2:(end - 1)]
            dX_view = @view dX_pad[:, 2:(end - 1)]
            L_ref = total_intersection_length(X_pen, tris_sheet, obs_asc)
            L_view = total_intersection_length(X_view, tris_sheet, obs_asc)
            @test abs(L_view - L_ref) < 1e-14
            fwd_L_ref = Enzyme.autodiff(
                Forward, total_intersection_length,
                Duplicated(X_pen, dX_pen), Const(tris_sheet), Const(obs_asc)
            )[1]
            fwd_L_view = Enzyme.autodiff(
                Forward, total_intersection_length,
                Duplicated(X_view, dX_view), Const(tris_sheet), Const(obs_asc)
            )[1]
            gX_L_ref = zeros(size(X_pen))
            Enzyme.autodiff(
                Reverse, total_intersection_length, Active,
                Duplicated(X_pen, gX_L_ref), Const(tris_sheet), Const(obs_asc)
            )
            gX_L_pad = zeros(size(X_pad))
            gX_L_view = @view gX_L_pad[:, 2:(end - 1)]
            Enzyme.autodiff(
                Reverse, total_intersection_length, Active,
                Duplicated(X_view, gX_L_view), Const(tris_sheet), Const(obs_asc)
            )
            @test abs(fwd_L_view - fwd_L_ref) < 1e-13
            @test norm(gX_L_view - gX_L_ref) < 1e-13
        end

        @testset "Closed Ellipsoid (:contain_inside)" begin
            X_ell, tris_ell = _make_ellipsoid_mesh(1.0, 0.8, 0.7; n_lat = 8, n_lon = 12)
            c_in = build_obstacle_containment_constraint(
                "ell_contain", X_ell, tris_ell, obs_bin;
                mode = :contain_inside, min_clearance = 0.1, ks_rho = 30.0
            )
            g = zeros(2)

            # (a) Valid containment
            eval_constraint!(g, 1, c_in, X_ell)
            @test g[2] == 0.0
            @test is_topologically_valid(c_in, X_ell)

            # (b) Penetrating (shifted so obstacle pokes through +x wall)
            X_pen = X_ell .+ [-0.9; 0.0; 0.0]
            eval_constraint!(g, 1, c_in, X_pen)
            @test g[2] > 0.0
            @test !is_topologically_valid(c_in, X_pen)
            _check_containment_ad(c_in, X_pen; tol_fd = 1e-9)

            # (c) Shifted completely outside: L == 0, parity detects invalid!
            X_away = X_ell .+ [3.0; 0.0; 0.0]
            eval_constraint!(g, 1, c_in, X_away)
            @test g[2] == 0.0
            @test !is_topologically_valid(c_in, X_away)
        end

        @testset "End-to-End DeformationPipeline + ObstacleContainment AD" begin
            # Minimal 3D cube hex cell with FFD box driving its surface
            X_vol0 = [0.0 0.4 0.4 0.0 0.0 0.4 0.4 0.0;
                      0.0 0.0 0.4 0.4 0.0 0.0 0.4 0.4;
                      0.6 0.6 0.6 0.6 1.0 1.0 1.0 1.0]
            X_surf0, tris_s = _make_box_mesh(SVector(0.0, 0.0, 0.6), SVector(0.4, 0.4, 1.0))
            X_surf0 .+= 0.015 .*
                        reshape([sin(1.3 * i) for i in eachindex(X_surf0)], size(X_surf0))
            area0 = fill(0.16, 8)
            opts = IDWarpOptions{Float64}(
                3.0, 5.0, 0.25, 1.0, 4, 1e-2, :area_weighted, :procrustes, 0)
            topo = build_idwarp_topology(X_surf0, area0, collect(1:8), 8; options = opts)
            conn = build_rotation_connectivity(X_surf0, tris_s, zeros(Int, 4, 0))
            stage = ZoneDeformationStage(X_vol0, X_surf0, topo, conn,
                ProcrustesRotationExtractor(), IDWarpActiveState(topo))
            ffd = create_box_ffd(
                "blk", SVector(-0.1, -0.1, 0.5), SVector(0.5, 0.5, 1.1), (2, 2, 2);
                degrees = (1, 1, 1))
            emb = embed_points(ffd, X_surf0)
            ncp = n_cp_total(ffd)
            surf_map! = (Xs_t, alpha) -> begin
                Xs = Xs_t[1]
                dP = zeros(3, ncp)
                for k in 1:ncp
                    dP[1, k] = alpha[1] * 0.2
                    dP[3, k] = alpha[2]
                end
                copyto!(Xs, X_surf0)
                eval_ffd_displacement!(Xs, dP, emb)
                return nothing
            end
            pipe = DeformationPipeline(surf_map!, (stage,))
            c_obs = build_obstacle_containment_constraint(
                "pipe_obs", X_surf0, tris_s, obs_bin;
                mode = :keep_out, min_clearance = 0.2, ks_rho = 25.0
            )
            cset = ConstraintSet(c_obs)
            w = [0.6, -1.1]

            for α in ([0.0, 0.0], [0.05, -0.45]) # separated & penetrating!
                dα = [0.3, -0.5]
                Xs_buf = copy(X_surf0)
                pipe.surf_map!([Xs_buf], α)
                dXs = zeros(size(Xs_buf))
                Enzyme.autodiff(
                    Forward, Const(pipe.surf_map!), Const,
                    Duplicated([copy(X_surf0)], [dXs]), Duplicated(α, dα)
                )
                dg = zeros(2)
                constraints_jvp!(dg, cset, Xs_buf, dXs)
                fwd = dot(dg, w)

                gXs = zeros(size(Xs_buf))
                constraints_vjp!(gXs, cset, Xs_buf, w)
                gα = zeros(length(α))
                surface_vjp!(gα, pipe, α, [gXs])
                rev = dot(gα, dα)

                h = 1e-4
                f_α = a -> begin
                    xb = copy(X_surf0)
                    pipe.surf_map!([xb], a)
                    gb = zeros(2)
                    eval_constraints!(gb, cset, xb)
                    dot(gb, w)
                end
                fd = (
                    -f_α(α .+ (2h) .* dα) + 8 * f_α(α .+ h .* dα) -
                    8 * f_α(α .- h .* dα) + f_α(α .- (2h) .* dα)
                ) / (12h)
                @test abs(fwd - rev) < 1e-12
                @test abs(fwd - fd) < 1e-9
            end
        end

        @testset "Multi-Threaded total_intersection_length & Containment Options" begin
            # Two overlapping wavy sheets with >= 1024 candidate leaf-AABB pairs
            function _make_wavy_sheet(nx, ny, z_fn)
                X = Matrix{Float64}(undef, 3, nx * ny)
                for j in 1:ny, i in 1:nx

                    k = (j - 1) * nx + i
                    x = (i - 1) / (nx - 1)
                    y = (j - 1) / (ny - 1)
                    X[1, k], X[2, k], X[3, k] = x, y, z_fn(x, y)
                end
                tris = Matrix{Int}(undef, 3, 2 * (nx - 1) * (ny - 1))
                f = 0
                for j in 1:(ny - 1), i in 1:(nx - 1)

                    v1 = (j - 1) * nx + i
                    v2, v3, v4 = v1 + 1, v1 + nx + 1, v1 + nx
                    f += 1
                    tris[1, f], tris[2, f], tris[3, f] = v1, v2, v3
                    f += 1
                    tris[1, f], tris[2, f], tris[3, f] = v1, v3, v4
                end
                return X, tris
            end
            # Coarse wide triangles stacked across [0,1]^2 ensure dense AABB overlaps
            X_w1, t_w1 = _make_wavy_sheet(20, 20, (x, y) -> 0.08 * (x - 0.5) +
                                                            0.02 * sin(3y))
            # Build 18 stacked thin boxes spanning [0,1]^2 x [-0.045, 0.045]
            X_obs_parts = Matrix{Float64}[]
            t_obs_parts = Matrix{Int}[]
            voff = 0
            for k in 1:18
                zl = -0.045 + 0.005 * (k - 1)
                bc, bt = _make_box_mesh(
                    SVector(-0.05, -0.05, zl), SVector(1.05, 1.05, zl + 0.004)
                )
                push!(X_obs_parts, bc)
                push!(t_obs_parts, bt .+ voff)
                voff += size(bc, 2)
            end
            X_obs_dense = reduce(hcat, X_obs_parts)
            t_obs_dense = reduce(hcat, t_obs_parts)
            obs_dense = SurfaceTriMesh(X_obs_dense, t_obs_dense)
            bvh_w1 = SurfaceTriMesh(X_w1, t_w1).bvh
            @test length(collect_overlapping_tri_pairs(bvh_w1, obs_dense.bvh; pad = 1e-10)) >=
                  1024

            L_seq = total_intersection_length(X_w1, t_w1, obs_dense; threaded = false)
            L_thr = total_intersection_length(X_w1, t_w1, obs_dense; threaded = true)
            @test L_seq > 0.0
            @test abs(L_thr - L_seq) < 1e-13

            dX_w = 0.01 .* reshape([cos(0.9 * i) for i in eachindex(X_w1)], size(X_w1))
            fL_seq = x -> total_intersection_length(x, t_w1, obs_dense; threaded = false)
            fL_thr = x -> total_intersection_length(x, t_w1, obs_dense; threaded = true)
            fwd_seq = Enzyme.autodiff(Forward, Const(fL_seq), Duplicated(X_w1, dX_w))[1]
            fwd_thr = Enzyme.autodiff(Forward, Const(fL_thr), Duplicated(X_w1, dX_w))[1]
            @test abs(fwd_thr - fwd_seq) < 1e-13

            gL_seq, gL_thr = zeros(size(X_w1)), zeros(size(X_w1))
            Enzyme.autodiff(Reverse, Const(fL_seq), Active, Duplicated(X_w1, gL_seq))
            Enzyme.autodiff(Reverse, Const(fL_thr), Active, Duplicated(X_w1, gL_thr))
            @test norm(gL_thr - gL_seq) < 1e-13

            # ObstacleContainmentConstraint normalize_ks & threaded wiring
            rho_c = 25.0
            c_raw = build_obstacle_containment_constraint(
                "raw", X_w1, t_w1, obs_bin;
                mode = :keep_out, min_clearance = 0.1, ks_rho = rho_c,
                normalize_ks = false, threaded = false
            )
            c_nrm = build_obstacle_containment_constraint(
                "nrm", X_w1, t_w1, obs_bin;
                mode = :keep_out, min_clearance = 0.1, ks_rho = rho_c,
                normalize_ks = true, threaded = true
            )
            c_nrm_seq = build_obstacle_containment_constraint(
                "nrm_seq", X_w1, t_w1, obs_bin;
                mode = :keep_out, min_clearance = 0.1, ks_rho = rho_c,
                normalize_ks = true, threaded = false
            )
            g_raw, g_nrm, g_nrm_seq = zeros(2), zeros(2), zeros(2)
            eval_constraint!(g_raw, 1, c_raw, X_w1)
            eval_constraint!(g_nrm, 1, c_nrm, X_w1)
            eval_constraint!(g_nrm_seq, 1, c_nrm_seq, X_w1)
            shift = log(15.0 * size(t_w1, 2) * size(obs_bin.tris, 2)) / rho_c
            @test abs(g_nrm[1] - g_nrm_seq[1]) < 1e-13
            @test abs(g_nrm_seq[1] - (g_raw[1] - shift)) < 1e-14
            @test abs(g_nrm[2] - g_raw[2]) < 1e-13
            @test g_nrm_seq[2] == g_raw[2]
        end
    end
end
