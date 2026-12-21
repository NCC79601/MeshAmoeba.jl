const _GUI_UNIT_SCALES = Dict{String, Float64}(
    "m" => 1.0, "cm" => 1.0e-2, "mm" => 1.0e-3, "in" => 0.0254
)

function _apply_transform_matrix!(
        coords::Matrix{Float64}, op::AbstractString, body
)
    if op == "translate"
        v = _vec3_s(body["vector"])
        all(isfinite, v) || throw(ArgumentError("Translation vector must be finite."))
        @inbounds for j in axes(coords, 2)
            coords[1, j] += v[1]
            coords[2, j] += v[2]
            coords[3, j] += v[3]
        end
    elseif op == "rotate"
        orig = haskey(body, "origin") ? _vec3_s(body["origin"]) : SVector(0.0, 0.0, 0.0)
        ax_raw = _vec3_s(body["axis"])
        nrm = norm(ax_raw)
        nrm > 0.0 || throw(ArgumentError("Rotation axis must be non-zero."))
        k = ax_raw / nrm
        ang_deg = Float64(body["angle_deg"])
        isfinite(ang_deg) || throw(ArgumentError("`angle_deg` must be finite."))
        θ = deg2rad(ang_deg)
        c, s = cos(θ), sin(θ)
        @inbounds for j in axes(coords, 2)
            p = SVector(coords[1, j], coords[2, j], coords[3, j]) - orig
            pr = p * c + cross(k, p) * s + k * (dot(k, p) * (1.0 - c)) + orig
            coords[1, j], coords[2, j], coords[3, j] = pr[1], pr[2], pr[3]
        end
    elseif op == "scale"
        orig = haskey(body, "origin") ? _vec3_s(body["origin"]) : SVector(0.0, 0.0, 0.0)
        f = _vec3_s(body["factors"])
        all(x -> isfinite(x) && x > 0.0, f) ||
            throw(ArgumentError("Scale factors must be finite and > 0."))
        @inbounds for j in axes(coords, 2)
            coords[1, j] = orig[1] + f[1] * (coords[1, j] - orig[1])
            coords[2, j] = orig[2] + f[2] * (coords[2, j] - orig[2])
            coords[3, j] = orig[3] + f[3] * (coords[3, j] - orig[3])
        end
    else
        throw(ArgumentError("Unsupported transform op `$op`."))
    end
    return nothing
end

function _rebuild_session_with_coords!(st::GUIState, new_coords::Vector{Matrix{Float64}})
    cfg = st.config
    sess = build_session(cfg; method = :tree, threaded = true)
    for iz in eachindex(sess.mesh.zones)
        copyto!(sess.mesh.zones[iz].coords, new_coords[iz])
    end
    iw_opts = cfg.idwarp === nothing ? IDWarpOptions() : build_idwarp_options(cfg.idwarp)
    extractor = cfg.idwarp === nothing ? ProcrustesRotationExtractor() :
                build_rotation_extractor(cfg.idwarp)
    n_z = n_zones(sess.mesh)
    stages = Vector{Any}(undef, n_z)
    zone_s2v = Vector{Vector{Int}}(undef, n_z)
    zone_v2s = Vector{Dict{Int, Int}}(undef, n_z)
    zone_pt_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_par_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_embs_2d = Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}(undef, n_z)
    mov_locals = Vector{Vector{Int}}(undef, n_z)
    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = sess.mesh.zones[iz]
        stage, s2v, v2s, mov_local = MeshAmoeba._build_zone_stage(
            cfg.mesh, zc, zone, iw_opts, extractor
        )
        stages[iz] = stage
        zone_s2v[iz] = s2v
        zone_v2s[iz] = v2s
        mov_locals[iz] = mov_local
        if sess.ffd_tree !== nothing
            pt_e, par_e = MeshAmoeba._build_zone_3d_embeddings(
                sess.ffd_tree, stage.X_surf0, mov_local
            )
            zone_pt_embs[iz] = pt_e
            zone_par_embs[iz] = par_e
        else
            zone_pt_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_par_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
        end
        if sess.ffd_2d !== nothing && sess.ffd_tree === nothing && !isempty(mov_local)
            pts2 = MeshAmoeba._coords_to_2d(
                cfg.mesh.coordinate_system, stage.X_surf0, mov_local
            )
            zone_embs_2d[iz] = embed_points(
                sess.ffd_2d.nodes[1].block, pts2;
                point_indices = mov_local, check_residual = false
            )
        else
            zone_embs_2d[iz] = nothing
        end
    end
    old_sm = sess.pipeline.surf_map!
    new_sm = MeshAmoeba._SessionSurfMap(
        old_sm.has_ffd, old_sm.P0, old_sm.cp_offsets, old_sm.n_cps,
        old_sm.clamped_faces, old_sm.dvs, old_sm.surf_constraints, old_sm.ffd_tree,
        zone_pt_embs, zone_par_embs, old_sm.ffd_2d, zone_embs_2d,
        old_sm.coord_sys, mov_locals
    )
    pipe = DeformationPipeline(
        new_sm, Tuple(stages);
        method = sess.pipeline.method, threaded = sess.pipeline.threaded
    )
    cset, c_zids, c_lmaps = MeshAmoeba._build_session_constraints(
        cfg, sess.mesh, zone_v2s, sess.ref_geom, sess.pipeline.threaded
    )
    st.session = DeformationSession(
        cfg, sess.mesh, sess.ref_geom, sess.ffd_tree, sess.design_vars,
        sess.surface_constraints, pipe, cset, c_zids, c_lmaps, zone_s2v,
        sess.n_dv, n_total_outputs(cset), sess.ffd_2d
    )
    st.surfaces = [_extract_all_zone_surface(
                       st.session.mesh.zones[iz], cfg.mesh.zones[iz], zone_s2v[iz]
                   )
                   for iz in 1:n_z]
    st.obstacles = _collect_obstacles(st.session)
    st.last_quality = nothing
    eval_surface_and_constraints!(st)
    return nothing
end

function handle_mesh_import!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        paths = String[String(p) for p in get(body, "paths", String[])]
        isempty(paths) && throw(ArgumentError("`paths` must be non-empty."))
        unit_s = lowercase(strip(String(get(body, "unit", "m"))))
        haskey(_GUI_UNIT_SCALES, unit_s) ||
            throw(ArgumentError("Unsupported mesh unit `$unit_s`."))
        scale = _GUI_UNIT_SCALES[unit_s]
        append_mode = Bool(get(body, "append", false))

        new_zones = (append_mode && st.config !== nothing) ?
                    copy(st.config.mesh.zones) : MeshZoneConfig[]
        taken = String[z.name for z in new_zones]
        for p in paths
            p_abs = abspath(p)
            isfile(p_abs) || throw(ArgumentError("CGNS file not found: $p_abs"))
            mesh = read_mesh(
                CGNSReader(), p_abs; unit_scale = scale, check_conformal = false
            )
            for z in mesh.zones
                zname = z.name in taken ? _next_unique_name(z.name, taken) : z.name
                push!(taken, zname)
                pnames = sort!(collect(keys(z.patches)))
                patches = PatchConfig[PatchConfig(pn, "", :free, "") for pn in pnames]
                push!(
                    new_zones,
                    MeshZoneConfig(
                        zname, z.name, CGNSReader(), p_abs, scale,
                        patches, NoPeriodicity(), SymmetryPlaneConfig[]
                    )
                )
            end
        end
        isempty(new_zones) && throw(ArgumentError("No zones discovered in CGNS files."))
        if append_mode && st.config !== nothing
            cfg = st.config
            new_cfg = DeformationConfig(
                cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, new_zones),
                cfg.output, cfg.ref_geom, cfg.ffd, cfg.design_variables,
                cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
        else
            stem = splitext(basename(paths[1]))[1]
            meta = MetadataConfig(stem, "Imported CGNS mesh", 1)
            out_dir = joinpath(dirname(abspath(paths[1])), "output")
            out = OutputConfig(
                out_dir, true, CGNSOverwriteWriter(), "$(stem)_deformed.cgns",
                false, true, false
            )
            new_cfg = DeformationConfig(
                meta, MeshConfig(CartesianCoordSystem(), new_zones), out,
                RefGeomEntryConfig[], nothing, DesignVarConfig[],
                SurfaceConstraintConfig[], nothing, GeometricConstraintConfig{Float64}[]
            )
        end
        _install_session!(
            st, new_cfg, ""; preserve_alpha = false, preserve_baselines = false
        )
        state_dict(st)
    end
end

function handle_mesh_transform!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        (st.config === nothing || st.session === nothing) &&
            throw(ArgumentError("No active case loaded."))
        op = lowercase(strip(String(get(body, "op", ""))))
        n_z = length(st.session.mesh.zones)
        z_idxs = haskey(body, "zone_indices") ?
                 Int[Int(i) for i in body["zone_indices"]] : collect(1:n_z)
        isempty(z_idxs) && throw(ArgumentError("`zone_indices` must be non-empty."))
        all(i -> 1 <= i <= n_z, z_idxs) ||
            throw(ArgumentError("`zone_indices` out of range 1:$n_z."))

        if op != "reset" && st.session.ffd_tree !== nothing
            throw(ArgumentError("Clear or rebuild the FFD block before transforming the baseline mesh, or transform the baseline mesh first."))
        end
        # Always transform undeformed baseline stage.X_vol0, never deformed mesh.coords.
        new_coords = [copy(s.X_vol0) for s in st.session.pipeline.zones]
        for iz in z_idxs
            if op == "reset"
                copyto!(new_coords[iz], st.baseline_coords[iz])
                st.zone_transformed[iz] = false
            else
                _apply_transform_matrix!(new_coords[iz], op, body)
                st.zone_transformed[iz] = true
            end
        end
        _rebuild_session_with_coords!(st, new_coords)
        state_dict(st)
    end
end

function _propagate_patch_renames(
        cfg::DeformationConfig,
        zone_index::Int,
        rename_map::Dict{String, String},
        constraint_zone_ids::Vector{Int} = Int[]
)::DeformationConfig
    isempty(rename_map) && return cfg
    zones = copy(cfg.mesh.zones)
    z = zones[zone_index]
    new_patches = PatchConfig[PatchConfig(
                                  get(rename_map, p.name, p.name),
                                  source_patch_name(p),
                                  p.role,
                                  get(rename_map, p.partner, p.partner)
                              )
                              for p in z.patches]
    new_syms = SymmetryPlaneConfig[SymmetryPlaneConfig(
                                       sp.name, sp.origin, sp.normal,
                                       String[get(rename_map, pn, pn) for pn in sp.patches]
                                   )
                                   for sp in z.symmetry_planes]
    zones[zone_index] = MeshZoneConfig(
        z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
        new_patches, z.periodicity, new_syms
    )
    new_scs = SurfaceConstraintConfig[SurfaceConstraintConfig(
                                          sc.name, sc.kind,
                                          String[get(rename_map, pn, pn)
                                                 for pn in sc.patch_names],
                                          sc.src_indices, sc.mirror_indices,
                                          sc.clamped_indices, sc.node_indices,
                                          sc.origin, sc.normal, sc.ref_plane
                                      )
                                      for sc in cfg.surface_constraints]
    new_iw = if cfg.idwarp !== nothing && cfg.idwarp.endwall_follow !== nothing
        iw = cfg.idwarp
        ew = iw.endwall_follow
        new_ew = EndwallFollowConfig{Float64}(
            ew.mode, ew.metric, ew.local_rotation_2d, ew.alpha_2d,
            String[get(rename_map, pn, pn) for pn in ew.freeze_u_on_patches],
            String[get(rename_map, pn, pn) for pn in ew.freeze_theta_on_patches]
        )
        IDWarpConfig{Float64}(
            iw.rotation_extractor, iw.a_exp, iw.b_exp, iw.alpha, iw.l_def_factor,
            iw.leaf_size, iw.error_tol, iw.pushup_mode, iw.n_chunks, new_ew
        )
    else
        cfg.idwarp
    end
    new_cons = Vector{GeometricConstraintConfig{Float64}}(undef, length(cfg.constraints))
    for (i, c) in enumerate(cfg.constraints)
        owns = i <= length(constraint_zone_ids) ? (constraint_zone_ids[i] == zone_index) :
               (zone_index == 1)
        sp_new = owns ? String[get(rename_map, pn, pn) for pn in c.surface_patches] :
                 c.surface_patches
        new_cons[i] = GeometricConstraintConfig{Float64}(
            c.name, c.type, sp_new, c.aggregation, c.ks_rho, c.relative, c.sense,
            c.has_min, c.min_value, c.has_max, c.max_value, c.projection_dir,
            c.grid_samples, c.points, c.curve_ref, c.plane_ref, c.mode,
            c.obstacle_file, c.min_clearance, c.obstacle_scale, c.obstacle_unit,
            c.normalize_ks
        )
    end
    new_ffd = if cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing
        tc = cfg.ffd.turbomachinery
        new_tc = TurbomachineryConfig(
            tc.tip_clearance, tc.tip_clearance_profile,
            String[get(rename_map, pn, pn) for pn in tc.endwall_patches],
            tc.mixing_plane_uv,
            String[get(rename_map, pn, pn) for pn in tc.mixing_plane_patches]
        )
        FFDConfig(copy(cfg.ffd.blocks), copy(cfg.ffd.couplings), new_tc)
    else
        cfg.ffd
    end
    return DeformationConfig(
        cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones), cfg.output,
        cfg.ref_geom, new_ffd, cfg.design_variables, new_scs, new_iw, new_cons
    )
end

function _parse_periodicity_payload(d)::AbstractPeriodicityConfig
    ptype = lowercase(strip(String(get(d, "type", "none"))))
    if ptype == "none"
        return NoPeriodicity()
    elseif ptype == "rotational"
        return RotationalPeriodicityConfig(Int(d["n_blades"]))
    elseif ptype == "translational"
        wp = Int(get(d, "window_periods", 3))
        return TranslationalPeriodicityConfig(_vec3_s(d["pitch_vector"]), wp)
    end
    throw(ArgumentError("Unsupported periodicity type `$ptype`."))
end

function handle_mesh_patches!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        zidx = Int(get(body, "zone_index", 1))
        (1 <= zidx <= length(cfg.mesh.zones)) ||
            throw(ArgumentError("`zone_index` ($zidx) out of range."))
        action = lowercase(strip(String(get(body, "action", ""))))
        pnames = String[String(x) for x in get(body, "patch_names", String[])]
        isempty(pnames) && throw(ArgumentError("`patch_names` must be non-empty."))
        zones = copy(cfg.mesh.zones)
        z = zones[zidx]

        if action == "set_role"
            role = Symbol(lowercase(strip(String(body["role"]))))
            role in (:moving, :fixed, :free, :periodic, :symmetry) ||
                throw(ArgumentError("Invalid patch role `:$role`."))
            per = haskey(body, "periodicity") && body["periodicity"] !== nothing ?
                  _parse_periodicity_payload(body["periodicity"]) : z.periodicity
            if role === :periodic && per isa NoPeriodicity
                throw(ArgumentError("Set zone periodicity (rotational or translational) before assigning periodic patches."))
            end
            partner_in = String(get(body, "partner", ""))
            auto_pair = role === :periodic && length(pnames) == 2 && isempty(partner_in)
            pset = Set{String}(pnames)
            new_patches = PatchConfig[]
            for p in z.patches
                if p.name in pset
                    part = if role !== :periodic
                        ""
                    elseif auto_pair
                        p.name == pnames[1] ? pnames[2] : pnames[1]
                    else
                        partner_in
                    end
                    push!(new_patches, PatchConfig(p.name, p.cgns_patch, role, part))
                else
                    push!(new_patches, p)
                end
            end
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                new_patches, per, z.symmetry_planes
            )
            new_cfg = DeformationConfig(
                cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones), cfg.output,
                cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
                cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = true)
        elseif action == "rename_alias"
            length(pnames) == 1 ||
                throw(ArgumentError("`rename_alias` requires exactly 1 patch name."))
            old_n = pnames[1]
            new_n = String(strip(String(body["new_name"])))
            isempty(new_n) && throw(ArgumentError("`new_name` must be non-empty."))
            old_n == new_n && return state_dict(st)
            any(p -> p.name == new_n, z.patches) &&
                throw(ArgumentError("Duplicate patch alias `$new_n`."))
            new_cfg = _propagate_patch_renames(
                cfg, zidx, Dict(old_n => new_n), st.session.constraint_zone_ids
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = true)
        elseif action == "batch_alias_prefix"
            prefix = String(strip(String(body["prefix"])))
            isempty(prefix) && throw(ArgumentError("`prefix` must be non-empty."))
            taken = Set{String}(p.name for p in z.patches if !(p.name in pnames))
            rmap = Dict{String, String}()
            for (k, old_n) in enumerate(pnames)
                cand = "$(prefix)$(k)"
                suffix = 2
                while cand in taken
                    cand = "$(prefix)$(k)_$(suffix)"
                    suffix += 1
                end
                push!(taken, cand)
                old_n != cand && (rmap[old_n] = cand)
            end
            new_cfg = _propagate_patch_renames(
                cfg, zidx, rmap, st.session.constraint_zone_ids
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = true)
        end
        throw(ArgumentError("Unsupported mesh/patches action: `$action`."))
    end
end

function handle_config_sections!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        sec = lowercase(strip(String(get(body, "section", ""))))
        data = get(body, "data", Dict{String, Any}())
        new_cfg = if sec == "metadata"
            m = MetadataConfig(
                String(get(data, "name", cfg.metadata.name)),
                String(get(data, "description", cfg.metadata.description)),
                cfg.metadata.schema_version
            )
            DeformationConfig(m, cfg.mesh, cfg.output, cfg.ref_geom, cfg.ffd,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints)
        elseif sec == "coordinate_system"
            ctype = lowercase(strip(String(get(data, "type", "cartesian"))))
            cs = if ctype == "cylindrical"
                ax_raw = _vec3_s(data["axis"])
                ax_n = norm(ax_raw)
                ax_n > 0.0 || throw(ArgumentError("Cylindrical axis must be non-zero."))
                CylindricalCoordSystem(_vec3_s(data["origin"]), ax_raw / ax_n)
            else
                CartesianCoordSystem()
            end
            DeformationConfig(cfg.metadata, MeshConfig(cs, cfg.mesh.zones), cfg.output,
                cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
                cfg.idwarp, cfg.constraints)
        elseif sec == "periodicity"
            zidx = Int(get(body, "zone_index", 1))
            (1 <= zidx <= length(cfg.mesh.zones)) ||
                throw(ArgumentError("`zone_index` ($zidx) out of range."))
            zones = copy(cfg.mesh.zones)
            z = zones[zidx]
            per = _parse_periodicity_payload(data)
            zones[zidx] = MeshZoneConfig(z.name, z.cgns_zone, z.reader, z.mesh_file,
                z.unit_scale, z.patches, per, z.symmetry_planes)
            DeformationConfig(cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones),
                cfg.output, cfg.ref_geom, cfg.ffd, cfg.design_variables,
                cfg.surface_constraints, cfg.idwarp, cfg.constraints)
        elseif sec == "symmetry_planes"
            zidx = Int(get(body, "zone_index", 1))
            (1 <= zidx <= length(cfg.mesh.zones)) ||
                throw(ArgumentError("`zone_index` ($zidx) out of range."))
            zones = copy(cfg.mesh.zones)
            z = zones[zidx]
            raw_list = data isa AbstractVector ? data : get(data, "planes", Any[])
            planes = SymmetryPlaneConfig[]
            for sp in raw_list
                n_raw = _vec3_s(sp["normal"])
                n_len = norm(n_raw)
                n_len > 0.0 ||
                    throw(ArgumentError("Symmetry plane normal must be non-zero."))
                push!(
                    planes,
                    SymmetryPlaneConfig(
                        String(sp["name"]), _vec3_s(sp["origin"]), n_raw / n_len,
                        String[String(pn) for pn in get(sp, "patches", String[])]
                    )
                )
            end
            zones[zidx] = MeshZoneConfig(z.name, z.cgns_zone, z.reader, z.mesh_file,
                z.unit_scale, z.patches, z.periodicity, planes)
            DeformationConfig(cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones),
                cfg.output, cfg.ref_geom, cfg.ffd, cfg.design_variables,
                cfg.surface_constraints, cfg.idwarp, cfg.constraints)
        elseif sec == "idwarp"
            iw = data === nothing ? nothing :
                 parse_idwarp_config(Dict("idwarp" => Dict{String, Any}(
                string(k) => v for (k, v) in pairs(data)
            )))
            DeformationConfig(cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, cfg.ffd,
                cfg.design_variables, cfg.surface_constraints, iw, cfg.constraints)
        elseif sec == "output"
            o = cfg.output
            out = OutputConfig(
                String(get(data, "directory", o.directory)),
                Bool(get(data, "cgns_export", o.cgns_export)),
                o.cgns_writer,
                String(get(data, "cgns_filename", o.cgns_filename)),
                Bool(get(data, "vtk_export", o.vtk_export)),
                Bool(get(data, "vtk_surface", o.vtk_surface)),
                Bool(get(data, "vtk_volume", o.vtk_volume))
            )
            DeformationConfig(cfg.metadata, cfg.mesh, out, cfg.ref_geom, cfg.ffd,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints)
        else
            throw(ArgumentError("Unsupported config section `$sec`."))
        end
        _commit_validated_config!(st, new_cfg; preserve_alpha = true)
    end
end

function _write_transformed_cgns_and_repoint(
        st::GUIState, out_dir::AbstractString
)::Tuple{DeformationConfig, Vector{String}}
    cfg = st.config
    written = String[]
    any(st.zone_transformed) || return cfg, written
    mkpath(out_dir)
    # Build temporary mesh holding strictly UNDEFORMED baseline X_vol0 coordinates.
    base_zones = UnstructuredZone{Float64}[UnstructuredZone{Float64}(
                                               z.name, copy(st.session.pipeline.zones[iz].X_vol0),
                                               z.cell_types, z.cell_nodes, z.cell_offsets, z.patches
                                           )
                                           for (iz, z) in enumerate(st.session.mesh.zones)]
    base_mesh = DeformableMesh(base_zones)
    src_has_tx = Set{String}(
        abspath(zc.mesh_file)
    for (iz, zc) in enumerate(cfg.mesh.zones) if
    st.zone_transformed[iz]
    )
    src_map = Dict{String, Vector{Tuple{String, String, Float64}}}()
    for zc in cfg.mesh.zones
        src = abspath(zc.mesh_file)
        src in src_has_tx || continue
        push!(
            get!(src_map, src, Tuple{String, String, Float64}[]),
            (zc.name, zc.cgns_zone, zc.unit_scale)
        )
    end
    used_dsts = Set{String}()
    repoint = Dict{String, String}()
    for (src, zmaps) in sort!(collect(src_map); by = first)
        stem = splitext(basename(src))[1]
        dst = abspath(joinpath(out_dir, "$(stem)_transformed.cgns"))
        suffix = 2
        while dst == src || (dst in used_dsts)
            dst = abspath(joinpath(out_dir, "$(stem)_transformed_$(suffix).cgns"))
            suffix += 1
        end
        push!(used_dsts, dst)
        mkpath(dirname(dst))
        write_mesh(
            CGNSOverwriteWriter(), dst, base_mesh;
            src_path = src, zone_mappings = zmaps
        )
        push!(written, dst)
        repoint[src] = dst
    end
    new_zones = Vector{MeshZoneConfig}(undef, length(cfg.mesh.zones))
    for (iz, zc) in enumerate(cfg.mesh.zones)
        src = abspath(zc.mesh_file)
        mf = haskey(repoint, src) ? repoint[src] : zc.mesh_file
        new_zones[iz] = MeshZoneConfig(
            zc.name, zc.cgns_zone, zc.reader, mf, zc.unit_scale,
            zc.patches, zc.periodicity, zc.symmetry_planes
        )
    end
    new_cfg = DeformationConfig(
        cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, new_zones), cfg.output,
        cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
        cfg.idwarp, cfg.constraints
    )
    return new_cfg, written
end
