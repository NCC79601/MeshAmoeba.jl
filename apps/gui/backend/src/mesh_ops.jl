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
    empty!(st.surf_2d_embs)
    empty!(st.vol_2d_embs)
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
    zone_2d_block_idx = fill(1, n_z)
    mov_locals = Vector{Vector{Int}}(undef, n_z)
    explicit_ew_specs = String[]
    explicit_mp_specs = String[]
    for sc in cfg.surface_constraints
        if sc.kind === :endwall_projection
            append!(explicit_ew_specs, sc.patch_names)
        elseif sc.kind === :mixing_plane
            append!(explicit_mp_specs, sc.patch_names)
        end
    end
    zone_ew_patches = [String[] for _ in 1:n_z]
    zone_mp_patches = [String[] for _ in 1:n_z]
    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = sess.mesh.zones[iz]
        role_by_name = Dict{String, Symbol}(p.name => p.role for p in zc.patches)
        exp_ew_here = Set{String}(
            MeshAmoeba._resolve_zone_patch_names(zone, explicit_ew_specs)
        )
        exp_mp_here = Set{String}(
            MeshAmoeba._resolve_zone_patch_names(zone, explicit_mp_specs)
        )
        ew_patches = (cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing) ?
                     String[p
                            for p in MeshAmoeba._resolve_zone_patch_names(
                                    zone, cfg.ffd.turbomachinery.endwall_patches
                                )
                            if !(p in exp_ew_here)] : String[]
        mp_patches = (cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing) ?
                     String[p
                            for p in MeshAmoeba._resolve_zone_patch_names(
                                    zone, cfg.ffd.turbomachinery.mixing_plane_patches
                                )
                            if !(p in exp_mp_here) &&
            get(role_by_name, p, :free) !== :internal] : String[]
        zone_ew_patches[iz] = ew_patches
        zone_mp_patches[iz] = mp_patches
        stage, s2v, v2s, mov_local = MeshAmoeba._build_zone_stage(
            cfg.mesh, zc, zone, iw_opts, extractor, ew_patches, mp_patches
        )
        stages[iz] = stage
        zone_s2v[iz] = s2v
        zone_v2s[iz] = v2s
        mov_locals[iz] = mov_local
        if sess.ffd_tree !== nothing
            pt_e, par_e = MeshAmoeba._build_zone_3d_embeddings(
                sess.ffd_tree, stage.X_surf0, mov_local;
                ffd_cfg = cfg.ffd, zone = zone, s2v = s2v
            )
            zone_pt_embs[iz] = pt_e
            zone_par_embs[iz] = par_e
        else
            zone_pt_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_par_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
        end
        b2_idx = MeshAmoeba._select_zone_2d_block_idx(
            cfg.ffd, sess.ffd_2d, zone, cfg.mesh.coordinate_system, mov_local, stage.X_surf0
        )
        zone_2d_block_idx[iz] = b2_idx
        if sess.ffd_2d !== nothing && !isempty(mov_local)
            pts2 = MeshAmoeba._coords_to_2d(
                cfg.mesh.coordinate_system, stage.X_surf0, mov_local
            )
            zone_embs_2d[iz] = embed_points(
                sess.ffd_2d.nodes[b2_idx].block, pts2;
                point_indices = mov_local, check_residual = false
            )
        else
            zone_embs_2d[iz] = nothing
        end
    end
    old_sm = sess.pipeline.surf_map!
    zone_3d_block_ids = MeshAmoeba._build_zone_3d_block_ids(old_sm.ffd_tree, zone_pt_embs)
    flowpath_plans = Vector{Union{Nothing, FlowpathPlan{Float64}}}(nothing, n_z)
    flowpath_states = Vector{Union{Nothing, FlowpathState{Float64}}}(nothing, n_z)
    zone_blade_surf_locals = [Int[] for _ in 1:n_z]
    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = sess.mesh.zones[iz]
        n_blades = zc.periodicity isa RotationalPeriodicityConfig ?
                   zc.periodicity.n_blades : 0
        if cfg.mesh.coordinate_system isa CylindricalCoordSystem &&
           (old_sm.ffd_2d !== nothing || !isempty(zone_ew_patches[iz]) ||
            (n_blades > 0 && !isempty(mov_locals[iz])))
            cs_cyl = cfg.mesh.coordinate_system::CylindricalCoordSystem
            blade_pnames, blade_v, hub_v, shr_v,
            io_v = MeshAmoeba._classify_flowpath_patches(
                zone, zc, zone_ew_patches[iz], zone_mp_patches[iz], cs_cyl
            )
            b2_idx = zone_2d_block_idx[iz]
            blk2_here = old_sm.ffd_2d === nothing ? nothing :
                        old_sm.ffd_2d.nodes[b2_idx].block
            plan = build_flowpath_plan(
                zone, stages[iz].X_vol0, blk2_here, cs_cyl;
                blade_verts = blade_v,
                blade_patch_names = blade_pnames,
                hub_verts = hub_v,
                shroud_verts = shr_v,
                inlet_verts = io_v,
                outlet_verts = Int[],
                n_blades = n_blades,
                idw_options = iw_opts
            )
            flowpath_plans[iz] = plan
            flowpath_states[iz] = FlowpathState(plan)
            zone_blade_surf_locals[iz] = Int[zone_v2s[iz][v] for v in blade_v]
        end
    end
    post_vol_ew = [MeshAmoeba.EndwallProjectionConstraint{Float64}[] for _ in 1:n_z]
    ps_opts = build_post_smoothing_options(cfg.idwarp)
    ps_plans = Vector{Union{Nothing, PostSmoothingPlan{Float64}}}(nothing, n_z)
    if ps_opts.enabled
        for iz in 1:n_z
            zone = sess.mesh.zones[iz]
            zc = cfg.mesh.zones[iz]
            stage = stages[iz]
            per_pnames = String[p.name
                                for p in zc.patches
                                if (p.role === :periodic || !isempty(p.partner)) &&
                haskey(zone.patches, p.name)]
            int_pnames = String[p.name
                                for p in zc.patches
                                if p.role === :internal && haskey(zone.patches, p.name)]
            n_blades = zc.periodicity isa RotationalPeriodicityConfig ?
                       zc.periodicity.n_blades : 0
            explicit_wp = cfg.idwarp !== nothing ?
                          cfg.idwarp.post_smoothing.wall_patches : String[]
            resolved_wp = MeshAmoeba._resolve_zone_wall_patches(zone, zc, explicit_wp)
            if flowpath_plans[iz] !== nothing
                bl_pnames, bl_v, hb_v, sh_v, _ = MeshAmoeba._classify_flowpath_patches(
                    zone, zc, zone_ew_patches[iz], zone_mp_patches[iz],
                    cfg.mesh.coordinate_system::CylindricalCoordSystem
                )
                sl_pnames = String[pn
                                   for pn in zone_ew_patches[iz]
                                   if haskey(zone.patches, pn)]
                if !isempty(resolved_wp)
                    sl_set = Set(sl_pnames)
                    fx_pnames = String[pn for pn in resolved_wp if !(pn in sl_set)]
                    sl_pnames = String[pn for pn in resolved_wp if pn in sl_set]
                    ps_wall_v = Int[]
                    for pn in resolved_wp
                        append!(ps_wall_v, zone.patches[pn].face_nodes)
                    end
                    sort!(unique!(ps_wall_v))
                else
                    fx_pnames = bl_pnames
                    ps_wall_v = sort!(unique!(vcat(bl_v, hb_v, sh_v)))
                end
                slide_surf = MeshAmoeba._mo_slide_surface_from_flowpath(
                    flowpath_plans[iz]::FlowpathPlan{Float64}
                )
                ps_plans[iz] = build_post_smoothing_plan(
                    zone, stage.X_vol0, ps_wall_v;
                    opts = ps_opts,
                    periodic_patch_names = per_pnames,
                    internal_patch_names = int_pnames,
                    coord_sys = cfg.mesh.coordinate_system,
                    n_blades = n_blades,
                    fixed_wall_patch_names = fx_pnames,
                    slide_patch_names = sl_pnames,
                    slide_surface = slide_surf
                )
            else
                w_v = Int[]
                if !isempty(resolved_wp)
                    for pn in resolved_wp
                        append!(w_v, zone.patches[pn].face_nodes)
                    end
                else
                    for p in zc.patches
                        haskey(zone.patches, p.name) || continue
                        p.role === :moving && append!(w_v, zone.patches[p.name].face_nodes)
                    end
                end
                ps_wall_v = sort!(unique!(w_v))
                ps_plans[iz] = build_post_smoothing_plan(
                    zone, stage.X_vol0, ps_wall_v;
                    opts = ps_opts,
                    periodic_patch_names = per_pnames,
                    internal_patch_names = int_pnames,
                    coord_sys = cfg.mesh.coordinate_system,
                    n_blades = n_blades,
                    fixed_wall_patch_names = resolved_wp
                )
            end
        end
    end
    new_sm = MeshAmoeba._SessionSurfMap(
        old_sm.has_ffd, old_sm.P0, old_sm.cp_offsets, old_sm.n_cps,
        old_sm.clamped_faces, old_sm.dvs, old_sm.surf_constraints, old_sm.ffd_tree,
        zone_pt_embs, zone_par_embs, old_sm.ffd_2d, zone_embs_2d,
        old_sm.coord_sys, mov_locals, old_sm.meridional_parents_3d,
        old_sm.child3d_par_embs_2d, old_sm.has_2d_parent, zone_2d_block_idx,
        zone_3d_block_ids, flowpath_plans, flowpath_states,
        zone_blade_surf_locals, zone_s2v
    )
    pipe = DeformationPipeline(
        new_sm, Tuple(stages);
        method = sess.pipeline.method, threaded = sess.pipeline.threaded
    )
    cset, c_zids, c_lmaps = MeshAmoeba._build_session_constraints(
        cfg, sess.mesh, zone_v2s, sess.ref_registry, sess.pipeline.threaded
    )
    st.session = DeformationSession(
        cfg, sess.mesh, sess.ref_registry, sess.ffd_tree, sess.design_vars,
        sess.surface_constraints, pipe, cset, c_zids, c_lmaps, zone_s2v,
        sess.n_dv, n_total_outputs(cset), sess.ffd_2d, post_vol_ew,
        ps_plans, ps_opts
    )
    st.surfaces = [_extract_all_zone_surface(
                       st.session.mesh.zones[iz], cfg.mesh.zones[iz], zone_s2v[iz]
                   )
                   for iz in 1:n_z]
    st.baseline_quality = [_zone_baseline_quality_dict(z, iz)
                           for (iz, z) in enumerate(st.session.mesh.zones)]
    st.obstacles = _collect_obstacles(st.session)
    st.last_quality = nothing
    st.volume_stale = false
    st.volume_solved = false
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
            zone_name_override = haskey(body, "zone_name") &&
                                 body["zone_name"] !== nothing ?
                                 strip(String(body["zone_name"])) : ""
            for (z_idx_in, z) in enumerate(mesh.zones)
                req_zname = (!isempty(zone_name_override) && z_idx_in == 1 &&
                             length(paths) == 1) ? String(zone_name_override) : z.name
                zname = req_zname in taken ? _next_unique_name(req_zname, taken) :
                        req_zname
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
        snap = (append_mode && st.config !== nothing) ? _capture_history_snapshot(st) :
               nothing
        _install_session!(
            st, new_cfg, ""; preserve_alpha = false, preserve_baselines = false
        )
        if snap !== nothing
            _commit_undo_snapshot!(st, snap)
        else
            empty!(st.node_records)
            _clear_history!(st)
        end
        state_dict(st)
    end
end

function handle_mesh_repair_baseline!(st::GUIState)::Dict{String, Any}
    return lock(st.lock) do
        (st.config === nothing || st.session === nothing) &&
            throw(ArgumentError("No active case loaded."))
        snap = _capture_history_snapshot(st)
        n_z = length(st.session.mesh.zones)
        new_coords = [copy(s.X_vol0) for s in st.session.pipeline.zones]
        next_transformed = copy(st.zone_transformed)
        next_reports = length(st.repair_reports) == n_z ?
                       deepcopy(st.repair_reports) :
                       Dict{String, Any}[Dict{String, Any}() for _ in 1:n_z]
        any_moved = false
        for iz in 1:n_z
            z_src = st.session.mesh.zones[iz]
            z_tmp = UnstructuredZone{Float64}(
                z_src.name, copy(new_coords[iz]), z_src.cell_types,
                z_src.cell_nodes, z_src.cell_offsets, z_src.patches
            )
            q0 = compute_zone_quality(z_tmp)
            if q0.n_inverted > 0 || q0.n_negative_jacobian > 0
                rep = repair_baseline_mesh!(z_tmp)
                copyto!(new_coords[iz], z_tmp.coords)
                next_reports[iz] = _repair_report_dict(rep)
                if rep.n_moved_verts > 0
                    next_transformed[iz] = true
                    any_moved = true
                end
            end
        end
        if any_moved
            st.baseline_coords = [copy(m) for m in new_coords]
            st.zone_transformed = next_transformed
            st.repair_reports = next_reports
            _rebuild_session_with_coords!(st, new_coords)
            _commit_undo_snapshot!(st, snap)
        else
            st.repair_reports = next_reports
        end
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
        snap = _capture_history_snapshot(st)
        new_coords = [copy(s.X_vol0) for s in st.session.pipeline.zones]
        next_transformed = copy(st.zone_transformed)
        for iz in z_idxs
            if op == "reset"
                copyto!(new_coords[iz], st.baseline_coords[iz])
                next_transformed[iz] = false
            else
                _apply_transform_matrix!(new_coords[iz], op, body)
                next_transformed[iz] = true
            end
        end
        _rebuild_session_with_coords!(st, new_coords)
        st.zone_transformed = next_transformed
        _commit_undo_snapshot!(st, snap)
        state_dict(st)
    end
end

function _remap_dedup(names::Vector{String}, rmap::Dict{String, String})::Vector{String}
    out = String[]
    seen = Set{String}()
    for pn in names
        mapped = get(rmap, pn, pn)
        if !(mapped in seen)
            push!(seen, mapped)
            push!(out, mapped)
        end
    end
    return out
end

function _with_patch_role(
        p::PatchConfig, role::Symbol, partner::String; name::String = p.name
)::PatchConfig
    if !isempty(p.cgns_atoms)
        return PatchConfig(
            name, p.cgns_patch, role, partner, copy(p.cgns_patches), copy(p.cgns_atoms)
        )
    end
    return PatchConfig(name, source_patch_names(p), role, partner)
end

function _propagate_patch_renames(
        cfg::DeformationConfig,
        zone_index::Int,
        rename_map::Dict{String, String},
        constraint_zone_ids::Vector{Int} = Int[];
        remap_zone_patches::Bool = true
)::DeformationConfig
    isempty(rename_map) && return cfg
    zones = copy(cfg.mesh.zones)
    z = zones[zone_index]
    new_patches = if remap_zone_patches
        PatchConfig[_with_patch_role(
                        p, p.role, get(rename_map, p.partner, p.partner);
                        name = get(rename_map, p.name, p.name)
                    )
                    for p in z.patches]
    else
        z.patches
    end
    new_syms = SymmetryPlaneConfig[SymmetryPlaneConfig(
                                       sp.name, sp.origin, sp.normal,
                                       _remap_dedup(sp.patches, rename_map)
                                   )
                                   for sp in z.symmetry_planes]
    zones[zone_index] = MeshZoneConfig(
        z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
        new_patches, z.periodicity, new_syms
    )
    new_scs = SurfaceConstraintConfig[SurfaceConstraintConfig(
                                          sc.name, sc.kind,
                                          _remap_dedup(sc.patch_names, rename_map),
                                          sc.src_indices, sc.mirror_indices,
                                          sc.clamped_indices, sc.node_indices,
                                          sc.origin, sc.normal, sc.ref_plane
                                      )
                                      for sc in cfg.surface_constraints]
    new_iw = cfg.idwarp
    new_cons = Vector{GeometricConstraintConfig{Float64}}(undef, length(cfg.constraints))
    for (i, c) in enumerate(cfg.constraints)
        owns = i <= length(constraint_zone_ids) ? (constraint_zone_ids[i] == zone_index) :
               (zone_index == 1)
        sp_new = owns ? _remap_dedup(c.surface_patches, rename_map) : c.surface_patches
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
            _remap_dedup(tc.endwall_patches, rename_map),
            tc.mixing_plane_uv,
            _remap_dedup(tc.mixing_plane_patches, rename_map),
            _remap_dedup(tc.hub_tip_patches, rename_map),
            tc.hub_tip_clearance,
            _remap_dedup(tc.shroud_tip_patches, rename_map),
            tc.shroud_tip_clearance,
            [TipClearanceConfig(e.endwall, e.clearance, _remap_dedup(e.patches, rename_map))
             for e in tc.tip_clearances]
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

function _propagate_patch_group_renames!(
        st::GUIState, zone_index::Int, rename_map::Dict{String, String}
)
    (st.workflow === nothing || isempty(rename_map)) && return nothing
    if haskey(st.workflow, "patch_groups")
        pgs = st.workflow["patch_groups"]
        if pgs isa AbstractVector
            for g in pgs
                if g isa AbstractDict && Int(get(g, "zone_index", 0)) == zone_index &&
                   haskey(g, "patches")
                    ps = g["patches"]
                    if ps isa AbstractVector
                        g["patches"] = _remap_dedup(
                            String[String(pn) for pn in ps], rename_map
                        )
                    end
                end
            end
        end
    end
    for key in ("flowpath_hub_patches", "flowpath_shroud_patches")
        if haskey(st.workflow, key) && st.workflow[key] isa AbstractVector
            st.workflow[key] = _remap_dedup(
                String[String(pn) for pn in st.workflow[key]], rename_map
            )
        end
    end
    return nothing
end

function _remove_patch_from_workflow!(st::GUIState, zone_index::Int, target::String)
    st.workflow === nothing && return nothing
    if haskey(st.workflow, "patch_groups") && st.workflow["patch_groups"] isa AbstractVector
        for g in st.workflow["patch_groups"]
            if g isa AbstractDict && Int(get(g, "zone_index", 0)) == zone_index &&
               haskey(g, "patches") && g["patches"] isa AbstractVector
                g["patches"] = String[String(pn)
                                      for pn in g["patches"] if String(pn) != target]
            end
        end
    end
    for key in ("flowpath_hub_patches", "flowpath_shroud_patches")
        if haskey(st.workflow, key) && st.workflow[key] isa AbstractVector
            st.workflow[key] = String[String(pn)
                                      for pn in st.workflow[key] if String(pn) != target]
        end
    end
    return nothing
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
        if action != "merge_patches"
            isempty(pnames) && throw(ArgumentError("`patch_names` must be non-empty."))
        end
        zones = copy(cfg.mesh.zones)
        z = zones[zidx]

        if action == "set_role"
            role = Symbol(lowercase(strip(String(body["role"]))))
            role in (:moving, :fixed, :free, :periodic, :symmetry, :internal) ||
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
                    push!(new_patches, _with_patch_role(p, role, part))
                elseif auto_pair && p.role === :periodic
                    # Atomically clear previously paired periodic patches when replacing a pair.
                    push!(new_patches, _with_patch_role(p, :free, ""))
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
            return _commit_validated_config!(
                st, new_cfg;
                preserve_alpha = true,
                preserve_cp_deltas = true,
                invalidate_volume = true
            )
        elseif action == "rename_alias"
            length(pnames) == 1 ||
                throw(ArgumentError("`rename_alias` requires exactly 1 patch name."))
            old_n = pnames[1]
            new_n = String(strip(String(body["new_name"])))
            isempty(new_n) && throw(ArgumentError("`new_name` must be non-empty."))
            old_n == new_n && return state_dict(st)
            any(p -> p.name == new_n, z.patches) &&
                throw(ArgumentError("Duplicate patch alias `$new_n`."))
            rmap = Dict(old_n => new_n)
            new_cfg = _propagate_patch_renames(
                cfg, zidx, rmap, st.session.constraint_zone_ids
            )
            _commit_validated_config!(
                st, new_cfg;
                preserve_alpha = true,
                preserve_cp_deltas = true,
                invalidate_volume = true
            )
            _propagate_patch_group_renames!(st, zidx, rmap)
            return state_dict(st)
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
            _commit_validated_config!(
                st, new_cfg;
                preserve_alpha = true,
                preserve_cp_deltas = true,
                invalidate_volume = true
            )
            _propagate_patch_group_renames!(st, zidx, rmap)
            return state_dict(st)
        elseif action == "merge_patches"
            new_n = String(strip(String(get(body, "new_name", ""))))
            isempty(new_n) && throw(ArgumentError("`new_name` must be non-empty."))
            has_explicit_role = haskey(body, "role") && body["role"] !== nothing &&
                                !isempty(strip(String(body["role"])))
            if has_explicit_role
                role_sym = Symbol(lowercase(strip(String(body["role"]))))
                role_sym in (:moving, :fixed, :free, :periodic, :symmetry, :internal) ||
                    throw(ArgumentError("Invalid patch role `:$role_sym`."))
            else
                role_sym = :free
            end
            has_atomic_merge = false
            replaced = PatchConfig[]
            kept = PatchConfig[]
            insert_pos = 0
            if !(haskey(body, "cgns_patches") && !isempty(body["cgns_patches"])) &&
               !isempty(pnames)
                tset = Set{String}(pnames)
                by_name = Dict{String, PatchConfig}(p.name => p for p in z.patches)
                for pn in pnames
                    haskey(by_name, pn) ||
                        throw(ArgumentError("Patch `$pn` not found in zone `$(z.name)`."))
                end
                if any(pn -> !isempty(by_name[pn].cgns_atoms), pnames)
                    has_atomic_merge = true
                    for p in z.patches
                        if p.name in tset
                            insert_pos == 0 && (insert_pos = length(kept) + 1)
                            push!(replaced, p)
                        else
                            push!(kept, p)
                        end
                    end
                end
            end
            merged = if has_atomic_merge
                merged_atoms = PatchAtomSpec[]
                for p in replaced
                    if !isempty(p.cgns_atoms)
                        append!(merged_atoms, p.cgns_atoms)
                    else
                        for rn in source_patch_names(p)
                            push!(merged_atoms, PatchAtomSpec(String[rn], String[]))
                        end
                    end
                end
                any(p -> p.name == new_n, kept) &&
                    throw(ArgumentError("Duplicate patch alias `$new_n`."))
                if !has_explicit_role && !isempty(replaced)
                    common_roles = Set{Symbol}(p.role for p in replaced)
                    if length(common_roles) == 1
                        role_sym = first(common_roles)
                    end
                end
                merged_partner = ""
                if role_sym === :periodic && !isempty(replaced)
                    partners = unique(String[p.partner
                                             for p in replaced if !isempty(p.partner)])
                    if length(partners) == 1 && !(partners[1] in (p.name for p in replaced))
                        merged_partner = partners[1]
                    else
                        role_sym = :free
                    end
                end
                PatchConfig(new_n, merged_atoms, role_sym, merged_partner)
            else
                req_raw = String[]
                if haskey(body, "cgns_patches") && !isempty(body["cgns_patches"])
                    for x in body["cgns_patches"]
                        rn = strip(String(x))
                        !isempty(rn) && !(rn in req_raw) && push!(req_raw, rn)
                    end
                elseif !isempty(pnames)
                    by_name = Dict{String, PatchConfig}(p.name => p for p in z.patches)
                    for pn in pnames
                        haskey(by_name, pn) ||
                            throw(ArgumentError("Patch `$pn` not found in zone `$(z.name)`."))
                        for rn in source_patch_names(by_name[pn])
                            !(rn in req_raw) && push!(req_raw, rn)
                        end
                    end
                end
                isempty(req_raw) &&
                    throw(ArgumentError("`cgns_patches` (or `patch_names`) must be non-empty."))
                raw_set = Set{String}(req_raw)
                known_raw = if zidx <= length(st.raw_patches) &&
                               !isempty(st.raw_patches[zidx])
                    Set{String}(String(e["name"]) for e in st.raw_patches[zidx])
                else
                    Set{String}(rn for p in z.patches for rn in source_patch_names(p))
                end
                for rn in req_raw
                    rn in known_raw ||
                        throw(ArgumentError("Raw CGNS patch `$rn` not found in zone `$(z.name)`."))
                end
                for p in z.patches
                    if any(rn -> rn in raw_set, source_patch_names(p))
                        insert_pos == 0 && (insert_pos = length(kept) + 1)
                        push!(replaced, p)
                        # Carry over any unmentioned sibling raw patches owned by a split parent.
                        for rn in source_patch_names(p)
                            if !(rn in raw_set) && !(rn in req_raw)
                                push!(req_raw, rn)
                                push!(raw_set, rn)
                            end
                        end
                    else
                        push!(kept, p)
                    end
                end
                any(p -> p.name == new_n, kept) &&
                    throw(ArgumentError("Duplicate patch alias `$new_n`."))
                if !has_explicit_role && !isempty(replaced)
                    common_roles = Set{Symbol}(p.role for p in replaced)
                    if length(common_roles) == 1
                        role_sym = first(common_roles)
                    end
                end
                # Preserve `:periodic` partner when merging patches on ONE periodic side.
                merged_partner = ""
                if role_sym === :periodic && !isempty(replaced)
                    partners = unique(String[p.partner
                                             for p in replaced if !isempty(p.partner)])
                    if length(partners) == 1 && !(partners[1] in (p.name for p in replaced))
                        merged_partner = partners[1]
                    else
                        role_sym = :free
                    end
                end
                PatchConfig(new_n, req_raw, role_sym, merged_partner)
            end
            rmap = Dict{String, String}(p.name => new_n
            for p in replaced if p.name != new_n)
            # Always remap `partner` on unmerged `kept` patches to prevent dangling references.
            kept_remapped = PatchConfig[]
            for p in kept
                new_part = get(rmap, p.partner, p.partner)
                new_part == p.name && (new_part = "")
                push!(kept_remapped, _with_patch_role(p, p.role, new_part))
            end
            if insert_pos == 0
                push!(kept_remapped, merged)
            else
                insert!(kept_remapped, insert_pos, merged)
            end
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                kept_remapped, z.periodicity, z.symmetry_planes
            )
            base_cfg = DeformationConfig(
                cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones), cfg.output,
                cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
                cfg.idwarp, cfg.constraints
            )
            new_cfg = _propagate_patch_renames(
                base_cfg, zidx, rmap, st.session.constraint_zone_ids;
                remap_zone_patches = false
            )
            _commit_validated_config!(
                st, new_cfg;
                preserve_alpha = true,
                preserve_cp_deltas = true,
                invalidate_volume = true
            )
            _propagate_patch_group_renames!(st, zidx, rmap)
            return state_dict(st)
        elseif action == "split_patch"
            length(pnames) == 1 ||
                throw(ArgumentError("`split_patch` requires exactly 1 patch name."))
            target_n = pnames[1]
            pidx = findfirst(p -> p.name == target_n, z.patches)
            pidx === nothing &&
                throw(ArgumentError("Patch `$target_n` not found in zone `$(z.name)`."))
            p_old = z.patches[pidx]
            srcs = source_patch_names(p_old)
            (length(p_old.cgns_atoms) > 1 || length(srcs) > 1) ||
                throw(ArgumentError("Patch `$target_n` is not a merged multi-section patch."))
            # Guard required config references before splitting.
            for (ci, c) in enumerate(cfg.constraints)
                owns = ci <= length(st.session.constraint_zone_ids) ?
                       (st.session.constraint_zone_ids[ci] == zidx) : (zidx == 1)
                if owns && (target_n in c.surface_patches)
                    throw(ArgumentError("Cannot split patch `$target_n`: referenced by constraint `$(c.name)`."))
                end
            end
            for sc in cfg.surface_constraints
                if target_n in sc.patch_names
                    throw(ArgumentError("Cannot split patch `$target_n`: referenced by surface constraint `$(sc.name)`."))
                end
            end
            for sp in z.symmetry_planes
                if target_n in sp.patches
                    throw(ArgumentError("Cannot split patch `$target_n`: referenced by symmetry plane `$(sp.name)`."))
                end
            end
            if cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing
                tc = cfg.ffd.turbomachinery
                if (target_n in tc.endwall_patches) ||
                   (target_n in tc.mixing_plane_patches)
                    throw(ArgumentError("Cannot split patch `$target_n`: referenced by turbomachinery settings."))
                end
            end
            taken = String[p.name for (i, p) in enumerate(z.patches) if i != pidx]
            expanded = PatchConfig[]
            if length(p_old.cgns_atoms) > 1
                for a in p_old.cgns_atoms
                    base_nm = length(a.include_all) == 1 && isempty(a.exclude_any) ?
                              a.include_all[1] : join(a.include_all, " & ")
                    alias = base_nm in taken ? _next_unique_name(base_nm, taken) : base_nm
                    push!(taken, alias)
                    push!(expanded, PatchConfig(alias, PatchAtomSpec[a], :free, ""))
                end
            else
                for rn in srcs
                    alias = rn in taken ? _next_unique_name(rn, taken) : rn
                    push!(taken, alias)
                    push!(expanded, PatchConfig(alias, String[rn], :free, ""))
                end
            end
            new_patches = PatchConfig[]
            for (i, p) in enumerate(z.patches)
                if i == pidx
                    append!(new_patches, expanded)
                elseif p.partner == target_n
                    push!(new_patches, _with_patch_role(p, :free, ""))
                else
                    push!(new_patches, p)
                end
            end
            next_per = any(p -> p.role === :periodic, new_patches) ? z.periodicity :
                       NoPeriodicity()
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                new_patches, next_per, z.symmetry_planes
            )
            new_cfg = DeformationConfig(
                cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones), cfg.output,
                cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
                cfg.idwarp, cfg.constraints
            )
            _commit_validated_config!(
                st, new_cfg;
                preserve_alpha = true,
                preserve_cp_deltas = true,
                invalidate_volume = true
            )
            _remove_patch_from_workflow!(st, zidx, target_n)
            return state_dict(st)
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
        _commit_validated_config!(
            st, new_cfg;
            preserve_alpha = true,
            preserve_cp_deltas = (sec in ("idwarp", "output", "metadata")),
            invalidate_volume = (sec == "idwarp")
        )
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
