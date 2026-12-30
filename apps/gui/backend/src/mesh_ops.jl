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
    st.session = build_session(cfg; method = :tree, threaded = true, zone_coords = new_coords)
    n_z = n_zones(st.session.mesh)
    st.surfaces = [_extract_all_zone_surface(
                       st.session.mesh.zones[iz], cfg.mesh.zones[iz], st.session.zone_s2v[iz]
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
                patches = PatchConfig[PatchConfig(pn, :boundary, :fixed) for pn in pnames]
                push!(
                    new_zones,
                    MeshZoneConfig(
                        zname, z.name, CGNSReader(), p_abs, scale,
                        patches, NoPeriodicity(), SymmetryPlaneConfig[],
                        ZoneClearanceConfig[]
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
            meta = MetadataConfig(stem, "Imported CGNS mesh", 2)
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

function _with_patch_bc(
        p::PatchConfig, kind::Symbol, motion::Symbol, partner::String;
        name::String = p.name
)::PatchConfig
    if !isempty(p.cgns_atoms)
        return PatchConfig(
            name, p.cgns_patch, kind, motion, partner,
            copy(p.cgns_patches), copy(p.cgns_atoms)
        )
    end
    return PatchConfig(name, source_patch_names(p), kind, motion, partner)
end

function _remap_bind_targets(
        targets::Vector{String}, zname::String, rmap::Dict{String, String}
)::Vector{String}
    out = String[]
    seen = Set{String}()
    pref = "$(zname):"
    for spec in targets
        mapped = if occursin(":", spec)
            if startswith(spec, pref)
                pn = spec[(length(pref) + 1):end]
                "$(pref)$(get(rmap, pn, pn))"
            else
                spec
            end
        else
            get(rmap, spec, spec)
        end
        if !(mapped in seen)
            push!(seen, mapped)
            push!(out, mapped)
        end
    end
    return out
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
        PatchConfig[_with_patch_bc(
                        p, p.kind, p.motion, get(rename_map, p.partner, p.partner);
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
    new_cls = ZoneClearanceConfig[ZoneClearanceConfig(
                                      cl.endwall,
                                      isempty(cl.endwall_patch) ? "" :
                                      get(rename_map, cl.endwall_patch, cl.endwall_patch),
                                      _remap_dedup(cl.patches, rename_map),
                                      cl.mode,
                                      cl.clearance
                                  )
                                  for cl in z.clearances]
    zones[zone_index] = MeshZoneConfig(
        z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
        new_patches, z.periodicity, new_syms, new_cls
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
    new_ffd = if cfg.ffd !== nothing
        new_blocks = FFDBlockConfig[let nbind = if b.bind.kind === :patches
                                            FFDBlockBind(
                                                :patches,
                                                _remap_bind_targets(b.bind.targets, z.name, rename_map),
                                                _remap_bind_targets(b.bind.free_exterior, z.name, rename_map)
                                            )
                                        else
                                            b.bind
                                        end
                                        FFDBlockConfig(
                                            b.name, b.kind, b.dim, b.bmin, b.bmax,
                                            b.n_cp, b.degrees, b.clamped_faces,
                                            b.control_points, nbind
                                        )
                                    end
                                    for b in cfg.ffd.blocks]
        FFDConfig(new_blocks, copy(cfg.ffd.couplings))
    else
        nothing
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
        if action != "merge_patches" && action != "set_clearances"
            isempty(pnames) && throw(ArgumentError("`patch_names` must be non-empty."))
        end
        zones = copy(cfg.mesh.zones)
        z = zones[zidx]

        if action == "set_bc"
            kind = Symbol(lowercase(strip(String(body["kind"]))))
            kind in MeshAmoeba._VALID_PATCH_KINDS ||
                throw(ArgumentError("Invalid patch kind `:$kind`."))
            is_cyl = cfg.mesh.coordinate_system isa CylindricalCoordSystem
            if !is_cyl && kind in MeshAmoeba._VALID_CYL_PATCH_KINDS
                throw(
                    ArgumentError(
                    "Patch kind `:$kind` requires `coordinate_system: cylindrical`."
                )
                )
            end
            motion = if haskey(body, "motion") && body["motion"] !== nothing &&
                        !isempty(strip(String(body["motion"])))
                Symbol(lowercase(strip(String(body["motion"]))))
            else
                MeshAmoeba._DEFAULT_MOTION_BY_KIND[kind]
            end
            allowed_m = MeshAmoeba._ALLOWED_MOTIONS_BY_KIND[kind]
            motion in allowed_m || throw(
                ArgumentError(
                "Incompatible (`kind: $kind`, `motion: $motion`). Allowed: $allowed_m."
            )
            )
            if !is_cyl && kind === :boundary && motion === :slide
                throw(
                    ArgumentError(
                    "(`kind: boundary`, `motion: slide`) requires `coordinate_system: cylindrical`."
                )
                )
            end
            per = haskey(body, "periodicity") && body["periodicity"] !== nothing ?
                  _parse_periodicity_payload(body["periodicity"]) : z.periodicity
            if kind === :periodic && per isa NoPeriodicity
                throw(ArgumentError("Set zone periodicity (rotational or translational) before assigning periodic patches."))
            end
            partner_in = String(get(body, "partner", ""))
            auto_pair = kind === :periodic && length(pnames) == 2 && isempty(partner_in)
            pset = Set{String}(pnames)
            new_patches = PatchConfig[]
            for p in z.patches
                if p.name in pset
                    part = if kind !== :periodic
                        ""
                    elseif auto_pair
                        p.name == pnames[1] ? pnames[2] : pnames[1]
                    else
                        partner_in
                    end
                    push!(new_patches, _with_patch_bc(p, kind, motion, part))
                elseif auto_pair && p.kind === :periodic
                    push!(new_patches, _with_patch_bc(p, :boundary, :fixed, ""))
                else
                    push!(new_patches, p)
                end
            end
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                new_patches, per, z.symmetry_planes, z.clearances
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
        elseif action == "set_clearances"
            raw_cls = get(body, "clearances", Any[])
            new_cls = MeshAmoeba._parse_zone_clearances(raw_cls, "mesh.zones[$zidx]")
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                z.patches, z.periodicity, z.symmetry_planes, new_cls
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
            kind_sym = :boundary
            motion_sym = :fixed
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
                if !isempty(replaced)
                    cks = Set{Tuple{Symbol, Symbol}}((p.kind, p.motion) for p in replaced)
                    if length(cks) == 1
                        kind_sym, motion_sym = first(cks)
                    end
                end
                merged_partner = ""
                if kind_sym === :periodic && !isempty(replaced)
                    partners = unique(String[p.partner
                                             for p in replaced if !isempty(p.partner)])
                    if length(partners) == 1 && !(partners[1] in (p.name for p in replaced))
                        merged_partner = partners[1]
                    else
                        kind_sym = :boundary
                        motion_sym = :fixed
                    end
                end
                PatchConfig(new_n, merged_atoms, kind_sym, motion_sym, merged_partner)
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
                if !isempty(replaced)
                    cks = Set{Tuple{Symbol, Symbol}}((p.kind, p.motion) for p in replaced)
                    if length(cks) == 1
                        kind_sym, motion_sym = first(cks)
                    end
                end
                merged_partner = ""
                if kind_sym === :periodic && !isempty(replaced)
                    partners = unique(String[p.partner
                                             for p in replaced if !isempty(p.partner)])
                    if length(partners) == 1 && !(partners[1] in (p.name for p in replaced))
                        merged_partner = partners[1]
                    else
                        kind_sym = :boundary
                        motion_sym = :fixed
                    end
                end
                PatchConfig(new_n, req_raw, kind_sym, motion_sym, merged_partner)
            end
            rmap = Dict{String, String}(p.name => new_n
            for p in replaced if p.name != new_n)
            # Always remap `partner` on unmerged `kept` patches to prevent dangling references.
            kept_remapped = PatchConfig[]
            for p in kept
                new_part = get(rmap, p.partner, p.partner)
                new_part == p.name && (new_part = "")
                push!(kept_remapped, _with_patch_bc(p, p.kind, p.motion, new_part))
            end
            if insert_pos == 0
                push!(kept_remapped, merged)
            else
                insert!(kept_remapped, insert_pos, merged)
            end
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                kept_remapped, z.periodicity, z.symmetry_planes, z.clearances
            )
            merged_ffd = if cfg.ffd !== nothing
                replaced_names = Set{String}(p.name for p in replaced)
                match_spec = (spec, pn) -> (spec == pn) || (spec == "$(z.name):$(pn)")
                new_blks = FFDBlockConfig[]
                for b in cfg.ffd.blocks
                    if b.bind.kind === :patches && !isempty(b.bind.free_exterior)
                        tgt_set = b.bind.targets
                        fe_set = b.bind.free_exterior
                        rep_in_tgt = String[p.name
                                            for p in replaced
                                            if any(s -> match_spec(s, p.name), tgt_set)]
                        all_in_fe = !isempty(rep_in_tgt) &&
                                    all(pn -> any(s -> match_spec(s, pn), fe_set), rep_in_tgt)
                        fe_next = String[spec
                                         for spec in fe_set
                                         if !(spec in replaced_names) &&
                            !(startswith(spec, "$(z.name):") &&
                              spec[(length(z.name) + 2):end] in
                              replaced_names)]
                        if merged.motion === :deform && all_in_fe
                            qual = any(
                                s -> startswith(s, "$(z.name):") &&
                                     s[(length(z.name) + 2):end] in replaced_names,
                                tgt_set
                            )
                            new_spec = qual ? "$(z.name):$(new_n)" : new_n
                            !(new_spec in fe_next) && push!(fe_next, new_spec)
                        end
                        nbind = FFDBlockBind(:patches, copy(tgt_set), fe_next)
                        push!(
                            new_blks,
                            FFDBlockConfig(
                                b.name, b.kind, b.dim, b.bmin, b.bmax, b.n_cp,
                                b.degrees, b.clamped_faces, b.control_points, nbind
                            )
                        )
                    else
                        push!(new_blks, b)
                    end
                end
                FFDConfig(new_blks, copy(cfg.ffd.couplings))
            else
                nothing
            end
            base_cfg = DeformationConfig(
                cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, zones), cfg.output,
                cfg.ref_geom, merged_ffd, cfg.design_variables, cfg.surface_constraints,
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
            for cl in z.clearances
                if target_n == cl.endwall_patch || (target_n in cl.patches)
                    throw(ArgumentError("Cannot split patch `$target_n`: referenced by zone clearance settings."))
                end
            end
            if cfg.ffd !== nothing
                for b in cfg.ffd.blocks
                    if b.bind.kind === :patches &&
                       ((target_n in b.bind.targets) ||
                        ("$(z.name):$(target_n)" in b.bind.targets))
                        throw(ArgumentError("Cannot split patch `$target_n`: bound to FFD block `$(b.name)`."))
                    end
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
                    push!(expanded, PatchConfig(alias, PatchAtomSpec[a], :boundary, :fixed))
                end
            else
                for rn in srcs
                    alias = rn in taken ? _next_unique_name(rn, taken) : rn
                    push!(taken, alias)
                    push!(expanded, PatchConfig(alias, String[rn], :boundary, :fixed))
                end
            end
            new_patches = PatchConfig[]
            for (i, p) in enumerate(z.patches)
                if i == pidx
                    append!(new_patches, expanded)
                elseif p.partner == target_n
                    push!(new_patches, _with_patch_bc(p, :boundary, :fixed, ""))
                else
                    push!(new_patches, p)
                end
            end
            next_per = any(p -> p.kind === :periodic, new_patches) ? z.periodicity :
                       NoPeriodicity()
            zones[zidx] = MeshZoneConfig(
                z.name, z.cgns_zone, z.reader, z.mesh_file, z.unit_scale,
                new_patches, next_per, z.symmetry_planes, z.clearances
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
                z.unit_scale, z.patches, per, z.symmetry_planes, z.clearances)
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
                z.unit_scale, z.patches, z.periodicity, planes, z.clearances)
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
        st::GUIState, out_dir::AbstractString;
        cfg::Union{Nothing, DeformationConfig} = st.config,
        mesh_rec::Union{Nothing, NodeRecord} = nothing
)::Tuple{DeformationConfig, Vector{String}}
    cfg === nothing && throw(ArgumentError("No active config to save."))
    written = String[]
    use_mrec = mesh_rec !== nothing && any(mesh_rec.stage_zone_transformed) &&
               !isempty(mesh_rec.stage_baseline_coords)
    tx_flags = use_mrec ? mesh_rec.stage_zone_transformed : st.zone_transformed
    any(tx_flags) || return cfg, written
    st.session === nothing && return cfg, written
    length(tx_flags) == length(st.session.mesh.zones) || return cfg, written
    mkpath(out_dir)
    # Build temporary mesh holding strictly UNDEFORMED baseline X_vol0 coordinates.
    base_zones = UnstructuredZone{Float64}[UnstructuredZone{Float64}(
                                               z.name,
                                               copy(
                                                   use_mrec ?
                                                   mesh_rec.stage_baseline_coords[iz] :
                                                   st.session.pipeline.zones[iz].X_vol0
                                               ),
                                               z.cell_types, z.cell_nodes, z.cell_offsets, z.patches
                                           )
                                           for (iz, z) in enumerate(st.session.mesh.zones)]
    base_mesh = DeformableMesh(base_zones)
    src_has_tx = Set{String}(
        abspath(zc.mesh_file)
    for (iz, zc) in enumerate(cfg.mesh.zones) if
    tx_flags[iz]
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
            zc.patches, zc.periodicity, zc.symmetry_planes, zc.clearances
        )
    end
    new_cfg = DeformationConfig(
        cfg.metadata, MeshConfig(cfg.mesh.coordinate_system, new_zones), cfg.output,
        cfg.ref_geom, cfg.ffd, cfg.design_variables, cfg.surface_constraints,
        cfg.idwarp, cfg.constraints
    )
    return new_cfg, written
end
