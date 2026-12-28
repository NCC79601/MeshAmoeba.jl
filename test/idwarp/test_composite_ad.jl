using Test
using MeshAmoeba
using HDF5
using LinearAlgebra
using StaticArrays
using YAML

function _write_mini_cyl_cgns(
        path::AbstractString, zname::AbstractString;
        z_off::Float64 = 0.0, n_blades::Int = 12, blade_name::AbstractString = "Blade"
)
    nz, nr, nt = 3, 3, 3
    dth = 2pi / n_blades
    nid(i, j, k) = i + (j - 1) * nz + (k - 1) * nz * nr
    nv = nz * nr * nt
    xs = Float64[]
    ys = Float64[]
    zs = Float64[]
    for k in 1:nt, j in 1:nr, i in 1:nz
        z = z_off + (i - 1) / (nz - 1) * 0.04
        r = 0.08 + (j - 1) / (nr - 1) * 0.04
        th = (k - 1) / (nt - 1) * dth
        push!(xs, r * cos(th))
        push!(ys, r * sin(th))
        push!(zs, z)
    end
    hex_conn = Int32[]
    for k in 1:(nt - 1), j in 1:(nr - 1), i in 1:(nz - 1)
        append!(
            hex_conn,
            Int32[
                nid(i, j, k), nid(i + 1, j, k), nid(i + 1, j + 1, k), nid(i, j + 1, k),
                nid(i, j, k + 1), nid(i + 1, j, k + 1),
                nid(i + 1, j + 1, k + 1), nid(i, j + 1, k + 1)
            ]
        )
    end
    n_hex = (nz - 1) * (nr - 1) * (nt - 1)
    patches = Dict{String, Vector{Int32}}(
        "Inlet" => vcat([Int32[nid(1, j, k), nid(1, j + 1, k), nid(1, j + 1, k + 1),
                  nid(1, j, k + 1)]
              for k in 1:(nt - 1) for j in 1:(nr - 1)]...),
        "Outlet" => vcat([Int32[nid(nz, j, k), nid(nz, j, k + 1), nid(nz, j + 1, k + 1),
                  nid(nz, j + 1, k)]
              for k in 1:(nt - 1) for j in 1:(nr - 1)]...),
        "Hub" => vcat([Int32[nid(i, 1, k), nid(i, 1, k + 1), nid(i + 1, 1, k + 1),
                  nid(i + 1, 1, k)]
              for k in 1:(nt - 1) for i in 1:(nz - 1)]...),
        "Shroud" => vcat([Int32[nid(i, nr, k), nid(i + 1, nr, k), nid(i + 1, nr, k + 1),
                  nid(i, nr, k + 1)]
              for k in 1:(nt - 1) for i in 1:(nz - 1)]...),
        blade_name => vcat([Int32[nid(i, j, 1), nid(i, j + 1, 1), nid(i + 1, j + 1, 1),
                  nid(i + 1, j, 1)]
              for j in 1:(nr - 1) for i in 1:(nz - 1)]...),
        "PerHigh" => vcat([Int32[nid(i, j, nt), nid(i + 1, j, nt), nid(i + 1, j + 1, nt),
                  nid(i, j + 1, nt)]
              for j in 1:(nr - 1) for i in 1:(nz - 1)]...)
    )
    h5open(path, "w") do f
        attrs(f)["label"] = "CGNSLibraryVersion_t"
        create_dataset(f, "CGNSLibraryVersion", Float32, (1,))[1] = 3.3f0
        base = create_group(f, "Base")
        attrs(base)["label"] = "CGNSBase_t"
        attrs(base)["type"] = "I4"
        create_dataset(base, " data", Int32, (2,))[:] = Int32[3, 3]
        zone = create_group(base, zname)
        attrs(zone)["label"] = "Zone_t"
        zd = create_dataset(zone, " data", Int32, (3, 1))
        zd[:, 1] = Int32[nv, n_hex, 0]
        zt = create_group(zone, "ZoneType")
        attrs(zt)["label"] = "ZoneType_t"
        create_dataset(zt, " data", UInt8, (12,))[:] = Vector{UInt8}("Unstructured")
        gc = create_group(zone, "GridCoordinates")
        attrs(gc)["label"] = "GridCoordinates_t"
        for (nm, vals) in (("CoordinateX", xs), ("CoordinateY", ys), ("CoordinateZ", zs))
            cg = create_group(gc, nm)
            attrs(cg)["label"] = "DataArray_t"
            create_dataset(cg, " data", Float64, (nv,))[:] = vals
        end
        es = create_group(zone, "HexElements")
        attrs(es)["label"] = "Elements_t"
        create_dataset(es, " data", Int32, (2,))[:] = Int32[17, 0]
        er = create_group(es, "ElementRange")
        create_dataset(er, " data", Int32, (2,))[:] = Int32[1, n_hex]
        ec = create_group(es, "ElementConnectivity")
        create_dataset(ec, " data", Int32, (length(hex_conn),))[:] = hex_conn
        zbc = create_group(zone, "ZoneBC")
        attrs(zbc)["label"] = "ZoneBC_t"
        fid = Int32(n_hex + 1)
        for (pname, conn) in sort!(collect(patches); by = first)
            nf = length(conn) ÷ 4
            ps = create_group(zone, "Sec_$pname")
            attrs(ps)["label"] = "Elements_t"
            create_dataset(ps, " data", Int32, (2,))[:] = Int32[7, 0]
            per = create_group(ps, "ElementRange")
            create_dataset(per, " data", Int32, (2,))[:] = Int32[fid, fid + nf - 1]
            pec = create_group(ps, "ElementConnectivity")
            create_dataset(pec, " data", Int32, (length(conn),))[:] = conn
            bc = create_group(zbc, pname)
            attrs(bc)["label"] = "BC_t"
            create_dataset(bc, " data", UInt8, (8,))[:] = Vector{UInt8}("BCWall  ")
            gl = create_group(bc, "GridLocation")
            attrs(gl)["label"] = "GridLocation_t"
            create_dataset(gl, " data", UInt8, (10,))[:] = Vector{UInt8}("FaceCenter")
            pr = create_group(bc, "PointRange")
            attrs(pr)["label"] = "IndexRange_t"
            create_dataset(pr, " data", Int32, (2, 1))[:, 1] = Int32[fid, fid + nf - 1]
            fid += nf
        end
    end
end

function _check_composite_ad(sess_ad, alpha, dalpha; rtol = 1.0e-5)
    nz = length(sess_ad.pipeline.zones)
    X_fd_p = [copy(z.X_vol0) for z in sess_ad.pipeline.zones]
    X_fd_m = [copy(z.X_vol0) for z in sess_ad.pipeline.zones]
    eps = 1.0e-6
    deform_session_composite!(
        X_fd_p, sess_ad, alpha .+ eps .* dalpha; apply_smoother = false
    )
    deform_session_composite!(
        X_fd_m, sess_ad, alpha .- eps .* dalpha; apply_smoother = false
    )
    dX_fd = [(X_fd_p[i] .- X_fd_m[i]) ./ (2 * eps) for i in 1:nz]
    dX_ad = [zeros(size(z.X_vol0)) for z in sess_ad.pipeline.zones]
    dg_ad = zeros(sess_ad.n_constraints)
    session_jvp!(dX_ad, dg_ad, sess_ad, alpha, dalpha)
    rel_jvp = maximum(
        norm(dX_ad[i] .- dX_fd[i]) / max(1.0e-12, norm(dX_fd[i])) for i in 1:nz
    )

    X_bars = [reshape(sin.(collect(1.0:length(z.X_vol0))), size(z.X_vol0))
              for z in sess_ad.pipeline.zones]
    alpha_bar = zeros(sess_ad.n_dv)
    session_vjp!(alpha_bar, sess_ad, alpha, X_bars, zeros(sess_ad.n_constraints))
    lhs = sum(dot(dX_fd[i], X_bars[i]) for i in 1:nz)
    rhs = dot(dalpha, alpha_bar)
    rel_vjp = abs(lhs - rhs) / max(1.0e-12, abs(lhs))
    @test abs(lhs) > 1.0e-8
    @test rel_jvp < rtol
    @test rel_vjp < rtol
    return nothing
end

@testset "Composite Split-Stage AD & Session Fast Paths" begin
    mktempdir() do tmp
        p1 = joinpath(tmp, "z1.cgns")
        p2 = joinpath(tmp, "z2.cgns")
        _write_mini_cyl_cgns(p1, "Z1"; z_off = 0.0, blade_name = "Blade")
        _write_mini_cyl_cgns(p2, "Z2"; z_off = 0.05, blade_name = "Blade2")

        function make_cfg(with_2d, with_3d, swirl, two_zones, ext_2d = false)
            zmax = ext_2d ? 0.025 : 0.045
            zones = [Dict(
                "name" => "Z1",
                "reader" => Dict("type" => "cgns", "path" => p1),
                "patches" => Dict(
                    "Inlet" => Dict("kind" => "mixing_plane", "motion" => "fixed"),
                    "Outlet" => Dict("kind" => "mixing_plane", "motion" => "fixed"),
                    "Hub" => Dict("kind" => "hub", "motion" => "slide"),
                    "Shroud" => Dict("kind" => "shroud", "motion" => "slide"),
                    "Blade" => Dict("kind" => "wall", "motion" => "deform"),
                    "PerHigh" => Dict("kind" => "boundary", "motion" => "fixed")
                )
            )]
            if two_zones
                push!(
                    zones,
                    Dict(
                        "name" => "Z2",
                        "reader" => Dict("type" => "cgns", "path" => p2),
                        "patches" => Dict(
                            "Inlet" =>
                                Dict("kind" => "mixing_plane", "motion" => "fixed"),
                            "Outlet" =>
                                Dict("kind" => "mixing_plane", "motion" => "fixed"),
                            "Hub" => Dict("kind" => "hub", "motion" => "fixed"),
                            "Shroud" => Dict("kind" => "shroud", "motion" => "fixed"),
                            "Blade2" => Dict("kind" => "wall", "motion" => "fixed"),
                            "PerHigh" =>
                                Dict("kind" => "boundary", "motion" => "fixed")
                        )
                    )
                )
            end
            blocks = Any[]
            dvs = Any[]
            if with_2d
                push!(
                    blocks,
                    Dict(
                        "name" => "m2d", "dim" => 2, "type" => "box",
                        "min" => [-0.005, 0.075], "max" => [zmax, 0.125],
                        "n_cp" => [3, 3], "degrees" => [2, 2],
                        "bind" => Dict("zones" => two_zones ? ["Z1", "Z2"] : ["Z1"])
                    )
                )
                push!(
                    dvs,
                    Dict(
                        "name" => "dz_2d", "type" => "bare_cp",
                        "target_indices" => [5], "components" => [1], "scale" => 1.0
                    )
                )
            end
            if with_3d
                push!(
                    blocks,
                    Dict(
                        "name" => "b3d", "dim" => 3, "type" => "box",
                        "min" => [0.07, -0.01, -0.005], "max" => [0.13, 0.07, 0.045],
                        "n_cp" => [3, 3, 3], "degrees" => [2, 2, 2],
                        "bind" => Dict("patches" => ["Z1:Blade"])
                    )
                )
                push!(
                    dvs,
                    Dict(
                        "name" => "dy_3d", "type" => "bare_cp",
                        "target_indices" => [14], "components" => [2], "scale" => 1.0
                    )
                )
            end
            d = Dict{String, Any}(
                "metadata" => Dict("schema_version" => 2, "name" => "ad_test"),
                "mesh" => Dict(
                    "coordinate_system" => Dict(
                        "type" => "cylindrical",
                        "origin" => [0.0, 0.0, 0.0],
                        "axis" => [0.0, 0.0, 1.0]
                    ),
                    "zones" => zones
                ),
                "output" => Dict("directory" => tmp, "format" => "cgns"),
                "ffd" => Dict("blocks" => blocks),
                "design_variables" => dvs
            )
            if with_2d && with_3d
                d["constraints"] = [Dict(
                    "name" => "blade_area",
                    "type" => "surface_area",
                    "surface_patches" => ["Blade"],
                    "sense" => "min",
                    "min_value" => 0.0
                )]
            end
            yp = joinpath(
                tmp, "c_$(with_2d)_$(with_3d)_$(swirl)_$(two_zones)_$(ext_2d).yml"
            )
            YAML.write_file(yp, d)
            return load_config(yp)
        end

        s_2d = build_session(
            make_cfg(true, false, false, false, false); method = :tree, threaded = false
        )
        @test MeshAmoeba._uses_composite_session(s_2d.pipeline.surf_map!)
        _check_composite_ad(s_2d, [0.0], [1.0])
        _check_composite_ad(s_2d, [0.004], [1.0])

        s_2d_ext = build_session(
            make_cfg(true, false, false, false, true); method = :tree, threaded = false
        )
        _check_composite_ad(s_2d_ext, [0.004], [1.0])

        # Verify cached-baseline fast path matches general branch on exterior vertices
        sm_ext = s_2d_ext.pipeline.surf_map!
        blk2 = sm_ext.ffd_2d.nodes[1].block
        dP2_ext = zeros(2, 9)
        dP2_ext[2, 3] = 0.004 # edge-rotating CP so exterior polar R != I
        X_fast = copy(s_2d_ext.pipeline.zones[1].X_vol0)
        X_gen = copy(s_2d_ext.pipeline.zones[1].X_vol0)
        pts2_ext = MeshAmoeba._coords_to_2d(
            sm_ext.coord_sys, X_fast, collect(1:size(X_fast, 2))
        )
        base_emb_ext = embed_points(blk2, pts2_ext; check_residual = false)
        MeshAmoeba.apply_meridional_2d_map!(
            X_fast, blk2, dP2_ext, sm_ext.coord_sys;
            base_emb = base_emb_ext, is_baseline = true, threaded = false
        )
        MeshAmoeba.apply_meridional_2d_map!(
            X_gen, blk2, dP2_ext, sm_ext.coord_sys; is_baseline = false, threaded = false
        )
        @test isapprox(X_fast, X_gen; atol = 1.0e-12, rtol = 1.0e-12)

        s_sw = build_session(
            make_cfg(false, true, true, false, false); method = :tree, threaded = false
        )
        @test MeshAmoeba._uses_composite_session(s_sw.pipeline.surf_map!)
        _check_composite_ad(s_sw, [0.0], [1.0])
        _check_composite_ad(s_sw, [0.003], [1.0])

        s_comb = build_session(
            make_cfg(true, true, true, true, false); method = :tree, threaded = false
        )
        sm_c = s_comb.pipeline.surf_map!
        @test sm_c.zone_3d_block_ids[1] == [1]
        @test isempty(sm_c.zone_3d_block_ids[2])
        @test s_comb.n_constraints == 1
        _check_composite_ad(s_comb, [0.0, 0.0], [0.7, 0.5])
        _check_composite_ad(s_comb, [0.004, 0.003], [0.7, 0.5])
        # Verify composite dg_out and session_constraints_vjp! against central FD
        a_c = [0.004, 0.003]
        da_c = [0.7, 0.5]
        eps_c = 1.0e-6
        gp_c = zeros(1)
        gm_c = zeros(1)
        eval_session_constraints!(gp_c, s_comb, a_c .+ eps_c .* da_c)
        eval_session_constraints!(gm_c, s_comb, a_c .- eps_c .* da_c)
        dg_fd = (gp_c .- gm_c) ./ (2 * eps_c)
        dX_c = [zeros(size(z.X_vol0)) for z in s_comb.pipeline.zones]
        dg_ad = zeros(1)
        session_jvp!(dX_c, dg_ad, s_comb, a_c, da_c)
        @test abs(dg_fd[1]) > 1.0e-8
        @test isapprox(dg_ad[1], dg_fd[1]; rtol = 1.0e-5)
        g_bar = [1.3]
        ab_c = zeros(s_comb.n_dv)
        session_constraints_vjp!(ab_c, s_comb, a_c, g_bar)
        @test isapprox(dot(da_c, ab_c), dot(dg_fd, g_bar); rtol = 1.0e-5)
    end
end
