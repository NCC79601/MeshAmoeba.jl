using Test
using LinearAlgebra: norm
using StaticArrays: SVector
using MeshAmoeba

function _extract_surface_patch_faces(
        zone::UnstructuredZone, patch_names::Vector{String})
    node_set = Set{Int}()
    tris_list = NTuple{3, Int}[]
    quads_list = NTuple{4, Int}[]
    for pname in patch_names
        patch = zone.patches[pname]
        nf = n_faces(patch)
        for f in 1:nf
            v = patch_face_vertices(patch, f)
            for idx in v
                push!(node_set, idx)
            end
            if length(v) == 3
                push!(tris_list, (v[1], v[2], v[3]))
            elseif length(v) == 4
                push!(quads_list, (v[1], v[2], v[3], v[4]))
            end
        end
    end
    s2v = sort!(collect(node_set))
    v2s = Dict{Int, Int}(vi => si for (si, vi) in enumerate(s2v))
    x_surf0 = zone.coords[:, s2v]
    tris = Matrix{Int}(undef, 3, length(tris_list))
    for (f, t) in enumerate(tris_list)
        tris[1, f] = v2s[t[1]]
        tris[2, f] = v2s[t[2]]
        tris[3, f] = v2s[t[3]]
    end
    quads = Matrix{Int}(undef, 4, length(quads_list))
    for (f, q) in enumerate(quads_list)
        quads[1, f] = v2s[q[1]]
        quads[2, f] = v2s[q[2]]
        quads[3, f] = v2s[q[3]]
        quads[4, f] = v2s[q[4]]
    end
    return s2v, x_surf0, tris, quads
end

function _run_zone_ffd_idwarp(
        zone::UnstructuredZone,
        moving_patches::Vector{String},
        fixed_patches::Vector{String},
        disp::SVector{3, Float64};
        symmetry = NoSymmetry{3}(),
        mirror_planes = (),
        extractor::AbstractRotationExtractor = ProcrustesRotationExtractor(),
        error_tol::Float64 = 1.0e-2
)
    all_patches = vcat(moving_patches, fixed_patches)
    s2v, x_surf0, tris, quads = _extract_surface_patch_faces(zone, all_patches)
    n_s = size(x_surf0, 2)
    areas = zeros(n_s)
    normals = fill(SVector(0.0, 0.0, 0.0), n_s)
    compute_surface_areas_and_normals!(areas, normals, x_surf0, tris, quads)
    conn = build_rotation_connectivity(
        x_surf0, tris, quads; mirror_planes = mirror_planes
    )

    mov_set = Set{Int}()
    for pname in moving_patches
        for vi in zone.patches[pname].face_nodes
            push!(mov_set, vi)
        end
    end
    fix_set = Set{Int}()
    for pname in fixed_patches
        for vi in zone.patches[pname].face_nodes
            push!(fix_set, vi)
        end
    end
    mov_local = [si for (si, vi) in enumerate(s2v) if (vi in mov_set) && !(vi in fix_set)]
    Xm0 = x_surf0[:, mov_local]
    pad = 0.05 * max(compute_l_def(Xm0), 1.0e-3)
    bmin = SVector(minimum(Xm0[1, :]) - pad, minimum(Xm0[2, :]) - pad,
        minimum(Xm0[3, :]) - pad)
    bmax = SVector(maximum(Xm0[1, :]) + pad, maximum(Xm0[2, :]) + pad,
        maximum(Xm0[3, :]) + pad)
    ffd = create_box_ffd("mov_box", bmin, bmax, (3, 3, 3))
    emb = embed_points(ffd, Xm0; point_indices = mov_local)
    dP = zeros(Float64, 3, n_cp_total(ffd))
    for d in 1:3
        dP[d, :] .= disp[d]
    end
    X_surf = copy(x_surf0)
    eval_ffd_displacement!(X_surf, dP, emb)
    # Taper displacement smoothly to zero at any junction shared with fixed patches.
    if !isempty(fixed_patches)
        fix_pts = [SVector(x_surf0[1, si], x_surf0[2, si], x_surf0[3, si])
                   for si in 1:size(x_surf0, 2) if s2v[si] in fix_set]
        if !isempty(fix_pts)
            fix_tree = build_point_tree(fix_pts)
            l_ref = max(compute_l_def(Xm0), 1.0e-3)
            for si in mov_local
                q = SVector(x_surf0[1, si], x_surf0[2, si], x_surf0[3, si])
                _, d = nearest_point(fix_tree, fix_pts, q)
                ramp = c2_compact_window(1.0 - min(d / (0.15 * l_ref), 1.0))
                for r in 1:3
                    X_surf[r, si] = x_surf0[r, si] + ramp * (X_surf[r, si] - x_surf0[r, si])
                end
            end
        end
    end

    n_vol = size(zone.coords, 2)
    topo = build_idwarp_topology(
        x_surf0, areas, s2v, n_vol;
        options = IDWarpOptions(leaf_size = 16, error_tol = error_tol),
        symmetry = symmetry
    )
    state = zero_active_state(topo)
    X_out = similar(zone.coords)
    deform_volume_idwarp!(
        X_out, zone.coords, X_surf, topo, conn, extractor, state;
        method = :tree, threaded = true
    )
    return X_out, X_surf, s2v, areas, conn, topo, state
end

@testset "IDWarp Showcase Volume Deformation Smoke" begin
    # 1. In-repo SimpleEllipsoid: FFD -> IDWarp -> quality -> CGNS overwrite & VTK export.
    ellip_cfg = load_config(
        normpath(joinpath(
        @__DIR__, "..", "..", "examples", "SimpleEllipsoid", "config.yml"))
    )
    ellip_mesh = read_mesh(ellip_cfg)
    z_e = get_zone(ellip_mesh, 1)
    X_e_out, X_e_surf, s2v_e, _, _, _, _ = _run_zone_ffd_idwarp(
        z_e, ["ellipsoid"], ["farfield"], SVector(0.01, 0.0, 0.0)
    )
    @test maximum(abs, X_e_out[:, s2v_e] - X_e_surf) == 0.0
    z_e.coords .= X_e_out
    q_e = compute_zone_quality(z_e)
    @test q_e.n_inverted == 0

    mktempdir() do tmpdir
        cgns_out = joinpath(tmpdir, "SimpleEllipsoid_def.cgns")
        write_mesh(
            CGNSOverwriteWriter(), cgns_out, ellip_mesh;
            src_path = ellip_cfg.mesh.zones[1].mesh_file
        )
        m_rt = read_mesh(CGNSReader(), cgns_out)
        @test maximum(abs, get_zone(m_rt, 1).coords - X_e_out) < 1.0e-12
        vtk_base = joinpath(tmpdir, "ellipsoid_def")
        vtk_files = export_mesh_vtk(vtk_base, ellip_mesh; include_quality = true)
        @test !isempty(vtk_files)
    end

    # 2. Optional external showcase meshes under .tmp/MeshAmoeba_showcase/.
    showcase_root = normpath(joinpath(@__DIR__, "..", "..", ".tmp", "MeshAmoeba_showcase"))
    run_heavy = lowercase(strip(get(ENV, "MA_TEST_SUITE", "full"))) == "full"

    for (rel, mov_p, fix_p, disp, sym, mplanes, heavy) in (
        (
        joinpath("BluntBodyChannel", "BluntBodyChannel_mesh.cgns"),
        ["BLUNTBODY_2D"], [
            "BOTTOM_2D", "INLET_2D", "OUTLET_2D", "SIDE1_2D", "SIDE2_2D", "TOP_2D"],
        SVector(0.005, 0.0, 0.0), NoSymmetry{3}(), (), false
    ),
        (
        joinpath("Cascade", "Cascade_mesh.cgns"),
        ["BLADE_2D"], ["HUB_2D", "SHROUD_2D", "INLET_2D", "OUTLET_2D"],
        SVector(0.002, 0.0, 0.0),
        TranslationalPeriodicity(SVector(0.2, 0.0, 0.0); window_periods = 2), (), false
    ),
        (
        joinpath("StrangeInlet", "StrangeInlet_mesh.cgns"),
        ["NACELLE_2D"], ["FARFIELD_2D", "FUSELAGE_2D"],
        SVector(0.005, 0.0, 0.0),
        PlanarReflectionSymmetry(SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0)),
        ((SVector(0.0, 0.0, 0.0), SVector(0.0, 1.0, 0.0)),), false
    ),
        (
        joinpath("AxialCompressor", "R1_mesh.cgns"),
        ["BLADE"], [
            "Passage HUB", "Passage SHROUD", "Passage OUTFLOW", "INFLOW Passage"],
        SVector(0.0, 0.0, 0.0002),
        RotationalPeriodicity(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), 15), (), true
    ),
        (
        joinpath("CentrifugalCompressor", "IMP_mesh.cgns"),
        ["Main Blade"], [
            "Passage HUB", "Passage SHROUD", "Passage OUTFLOW", "INFLOW Passage"],
        SVector(0.0, 0.0, 0.0001),
        RotationalPeriodicity(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), 7), (), true
    )
    )
        heavy && !run_heavy && continue
        fpath = joinpath(showcase_root, rel)
        isfile(fpath) || continue
        z = get_zone(read_mesh(CGNSReader(), fpath), 1)
        all(p -> haskey(z.patches, p), vcat(mov_p, fix_p)) || continue
        X_out, X_surf, s2v, _, _, _, _ = _run_zone_ffd_idwarp(
            z, mov_p, fix_p, disp;
            symmetry = sym, mirror_planes = mplanes, error_tol = 5.0e-2
        )
        # Exact surface-node bypass on all source nodes.
        @test maximum(abs, X_out[:, s2v] - X_surf) == 0.0
        if sym isa PlanarReflectionSymmetry && haskey(z.patches, "SYMMETRY_2D")
            sym_ids = sort!(unique(z.patches["SYMMETRY_2D"].face_nodes))
            @test maximum(abs, X_out[2, sym_ids]) < 1.0e-12
        end
        # Translational periodic displacement conformality on Cascade.
        if sym isa TranslationalPeriodicity &&
           haskey(z.patches, "PERIODICHIGH_2D") && haskey(z.patches, "PERIODICLOW_2D")
            hi_ids = sort!(unique(z.patches["PERIODICHIGH_2D"].face_nodes))
            lo_ids = sort!(unique(z.patches["PERIODICLOW_2D"].face_nodes))
            lo_pts = [SVector(z.coords[1, i], z.coords[2, i], z.coords[3, i])
                      for i in lo_ids]
            lo_tree = build_point_tree(lo_pts)
            max_pdiff = 0.0
            for i in hi_ids[1:min(50, length(hi_ids))]
                p_hi = SVector(z.coords[1, i], z.coords[2, i], z.coords[3, i])
                j_lo, d_pair = nearest_point(lo_tree, lo_pts, p_hi - sym.pitch)
                d_pair < 1.0e-6 || continue
                ilo = lo_ids[j_lo]
                d_hi = SVector(X_out[1, i], X_out[2, i], X_out[3, i]) - p_hi
                d_lo = SVector(X_out[1, ilo], X_out[2, ilo], X_out[3, ilo]) - lo_pts[j_lo]
                max_pdiff = max(max_pdiff, norm(d_hi - d_lo))
            end
            @test max_pdiff < 1.0e-5
        end
        # Rotational periodic displacement conformality on R1.
        if sym isa RotationalPeriodicity && occursin("R1_mesh", rel) &&
           haskey(z.patches, "Passage PER2") && haskey(z.patches, "Passage PER1")
            hi_ids = sort!(unique(z.patches["Passage PER2"].face_nodes))
            lo_ids = sort!(unique(z.patches["Passage PER1"].face_nodes))
            lo_pts = [SVector(z.coords[1, i], z.coords[2, i], z.coords[3, i])
                      for i in lo_ids]
            lo_tree = build_point_tree(lo_pts)
            R_p = sym.rotations[2]
            R_inv = sym.inv_rotations[2]
            max_pdiff = 0.0
            for i in hi_ids[1:min(50, length(hi_ids))]
                p_hi = SVector(z.coords[1, i], z.coords[2, i], z.coords[3, i])
                j_lo, d_pair = nearest_point(lo_tree, lo_pts, R_inv * p_hi)
                d_pair < 1.0e-6 || continue
                ilo = lo_ids[j_lo]
                d_hi = SVector(X_out[1, i], X_out[2, i], X_out[3, i]) - p_hi
                d_lo = SVector(X_out[1, ilo], X_out[2, ilo], X_out[3, ilo]) - lo_pts[j_lo]
                max_pdiff = max(max_pdiff, norm(d_hi - R_p * d_lo))
            end
            @test max_pdiff < 1.0e-5
        end
        z.coords .= X_out
        @test compute_zone_quality(z).n_inverted == 0
    end

    star_path = joinpath(showcase_root, "STARCompressor", "STARCompressor_mesh.cgns")
    if run_heavy && isfile(star_path)
        m_s = read_mesh(CGNSReader(), star_path)
        for (zname, bpatch, hub, shr, inl, outl, nb, dz) in (
            ("R1.FlowpathR1", "R1Blade", "R1Hub", "R1Shroud", "R1Inlet", "R1Outlet", 15,
            0.00001),
            ("S1.FlowpathS1", "S1Blade", "S1Hub", "S1Shroud", "S1Inlet", "S1Outlet", 23,
            0.00001)
        )
            z = get_zone(m_s, zname)
            all(p -> haskey(z.patches, p), [bpatch, hub, shr, inl, outl]) || continue
            sym = RotationalPeriodicity(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), nb)
            X_out, X_surf, s2v, _, _, _, _ = _run_zone_ffd_idwarp(
                z, [bpatch], [hub, shr, inl, outl], SVector(0.0, 0.0, dz);
                symmetry = sym, error_tol = 5.0e-2
            )
            @test maximum(abs, X_out[:, s2v] - X_surf) == 0.0
            z.coords .= X_out
            @test compute_zone_quality(z).n_inverted == 0
        end
    end

    vngv_path = joinpath(showcase_root, "VariableNGV", "VariableNGV_mesh.cgns")
    if isfile(vngv_path)
        z_v = get_zone(read_mesh(CGNSReader(), vngv_path), 1)
        bname = "Passage.Blade"
        fix_v = ["Passage.Hub", "Passage.Shroud", "Passage.Inlet", "Passage.Outlet"]
        if all(p -> haskey(z_v.patches, p), vcat([bname], fix_v))
            s2v_v, x_s0_v, tris_v, quads_v = _extract_surface_patch_faces(
                z_v, vcat([bname], fix_v)
            )
            n_sv = size(x_s0_v, 2)
            areas_v = zeros(n_sv)
            norms_v = fill(SVector(0.0, 0.0, 0.0), n_sv)
            compute_surface_areas_and_normals!(areas_v, norms_v, x_s0_v, tris_v, quads_v)
            conn_v = build_rotation_connectivity(x_s0_v, tris_v, quads_v)
            b_set = Set{Int}(z_v.patches[bname].face_nodes)
            b_local = [si for (si, vi) in enumerate(s2v_v) if vi in b_set]
            hinge = RefAxis("v_hinge", SVector(0.0, 0.025, 0.0), SVector(0.0, 1.0, 0.0))
            dv_rot = RigidAxisRotationDV("stagger", b_local, hinge; scale = 1.0)
            X_s_v = copy(x_s0_v)
            apply_design_var!(X_s_v, dv_rot, view([deg2rad(1.0)], 1:1))
            sym_v = RotationalPeriodicity(
                SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), 12
            )
            topo_v = build_idwarp_topology(
                x_s0_v, areas_v, s2v_v, size(z_v.coords, 2);
                options = IDWarpOptions(leaf_size = 16, error_tol = 5.0e-2),
                symmetry = sym_v
            )
            st_v = zero_active_state(topo_v)
            X_v_out = similar(z_v.coords)
            deform_volume_idwarp!(
                X_v_out, z_v.coords, X_s_v, topo_v, conn_v,
                ProcrustesRotationExtractor(), st_v; method = :tree, threaded = true
            )
            @test maximum(abs, X_v_out[:, s2v_v] - X_s_v) == 0.0
            # Verify Procrustes extracted a ~1 degree rotation on interior blade nodes.
            R_exp = rodrigues_matrix(SVector(0.0, 1.0, 0.0), deg2rad(1.0))
            mid_blade = b_local[div(length(b_local), 2)]
            @test norm(st_v.M_surf[mid_blade] - R_exp) < 1.0e-3
            z_v.coords .= X_v_out
            @test compute_zone_quality(z_v).n_inverted == 0
        end
    end
end
