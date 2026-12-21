function _next_unique_name(
        prefix::AbstractString, existing::AbstractVector{<:AbstractString}
)::String
    taken = Set{String}(existing)
    i = 1
    while true
        cand = "$(prefix)_$(i)"
        !(cand in taken) && return cand
        i += 1
    end
end

function _eval_constraints_report(
        cfg::DeformationConfig,
        sess::DeformationSession,
        X_surfs::Vector{Matrix{Float64}}
)
    n_c = length(sess.constraints.constraints)
    reports = Vector{Dict{String, Any}}(undef, n_c)
    any_viol = false
    for i in 1:n_c
        c = sess.constraints.constraints[i]
        cc = cfg.constraints[i]
        iz = sess.constraint_zone_ids[i]
        lmap = sess.constraint_local_maps[i]
        X_loc = X_surfs[iz][:, lmap]
        n_out = n_constraint_outputs(c)
        vals = zeros(Float64, n_out)
        eval_constraint!(vals, 1, c, X_loc)
        topo_ok = nothing
        viol = false
        msgs = String[]
        if c isa ObstacleContainmentConstraint
            topo_ok = vals[2] > 1.0e-10 ? false : is_topologically_valid(c, X_loc)
            if vals[1] > 0.0
                viol = true
                push!(msgs, "KS_clear=$(round(vals[1]; sigdigits=4)) > 0")
            end
            if vals[2] > 0.0
                viol = true
                push!(msgs, "L_intersect=$(round(vals[2]; sigdigits=4)) > 0")
            end
            if !topo_ok
                viol = true
                push!(msgs, "topological containment invalid")
            end
        else
            if cc.has_min && any(<(cc.min_value), vals)
                viol = true
                push!(msgs, "below min $(cc.min_value)")
            end
            if cc.has_max && any(>(cc.max_value), vals)
                viol = true
                push!(msgs, "above max $(cc.max_value)")
            end
        end
        any_viol |= viol
        reports[i] = Dict{String, Any}(
            "name" => cc.name, "type" => string(cc.type), "values" => vals,
            "violated" => viol, "topologically_valid" => topo_ok,
            "message" => isempty(msgs) ? "ok" : join(msgs, "; ")
        )
    end
    return reports, any_viol
end

function _global_3d_cp_offset(cfg::DeformationConfig, block_index::Int)::Int
    (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
        throw(ArgumentError("No active FFD block loaded."))
    (1 <= block_index <= length(cfg.ffd.blocks)) ||
        throw(ArgumentError("`block_index` ($block_index) out of range."))
    b = cfg.ffd.blocks[block_index]
    b.dim == 3 ||
        throw(ArgumentError("Block `$(b.name)` is $(b.dim)D; live WS set_cp requires a 3D block."))
    off = 0
    for i in 1:(block_index - 1)
        bi = cfg.ffd.blocks[i]
        bi.dim == 3 && (off += prod(bi.n_cp))
    end
    return off
end

function _compute_deformed_surfaces(st::GUIState)
    sess = st.session
    cfg = st.config
    X_surfs = [copy(z.X_surf0) for z in sess.pipeline.zones]
    cp_pts = Vector{Float64}[]
    block_pts = Vector{Vector{Float64}}[]
    sm = sess.pipeline.surf_map!
    if sm.ffd_tree !== nothing || (sm.has_ffd && sm.ffd_2d !== nothing)
        eval_sm, P0 = if sm.has_ffd
            sm, sm.P0
        else
            # Build a temporary surf-map view with concatenated 3D CP metadata so direct
            # GUI CP dragging reuses the exact core kernel even with zero design variables.
            nodes = sm.ffd_tree.nodes
            nb = length(nodes)
            cp_offsets = Vector{Int}(undef, nb)
            n_cps = Vector{NTuple{3, Int}}(undef, nb)
            clamped = Vector{NTuple{3, Tuple{Int, Int}}}(undef, nb)
            off = 0
            for nid in 1:nb
                node = nodes[nid]
                cp_offsets[nid] = off
                n_cps[nid] = node.n_cp
                clamped[nid] = node.clamped_faces
                off += size(node.base_cp_flat, 2)
            end
            P0_all = Matrix{Float64}(undef, 3, off)
            for nid in 1:nb
                node = nodes[nid]
                nt = size(node.base_cp_flat, 2)
                o = cp_offsets[nid]
                P0_all[:, (o + 1):(o + nt)] .= node.base_cp_flat
            end
            tmp_sm = MeshAmoeba._SessionSurfMap(
                true, P0_all, cp_offsets, n_cps, clamped, sm.dvs, sm.surf_constraints,
                sm.ffd_tree, sm.zone_pt_embs, sm.zone_par_embs, sm.ffd_2d,
                sm.zone_embs_2d, sm.coord_sys, sm.mov_locals
            )
            tmp_sm, P0_all
        end
        P_def = similar(P0)
        apply_design_variables!(P_def, P0, sess.design_vars, st.alpha)
        dP = eval_sm.ffd_tree !== nothing ? (P_def .- P0) .+ st.cp_deltas : (P_def .- P0)
        MeshAmoeba._apply_session_cp_and_surface!(X_surfs, eval_sm, dP)
        if cfg !== nothing && cfg.ffd !== nothing
            if eval_sm.ffd_tree !== nothing
                k3 = 0
                for b in cfg.ffd.blocks
                    if b.dim == 3
                        k3 += 1
                        off = eval_sm.cp_offsets[k3]
                        nt = prod(b.n_cp)
                        pts = _mat_to_pts(
                            P0[:, (off + 1):(off + nt)] .+ dP[:, (off + 1):(off + nt)]
                        )
                        k3 == 1 && (cp_pts = pts)
                        push!(block_pts, pts)
                    else
                        push!(block_pts, _mat_to_pts(_block_base_cp_flat(b)))
                    end
                end
            elseif eval_sm.ffd_2d !== nothing
                k2 = 0
                for b in cfg.ffd.blocks
                    if b.dim == 2 && k2 == 0
                        k2 += 1
                        push!(block_pts, _mat_to_pts((P0 .+ dP)[1:2, :]))
                    else
                        push!(block_pts, _mat_to_pts(_block_base_cp_flat(b)))
                    end
                end
            end
        elseif eval_sm.ffd_tree !== nothing
            off = eval_sm.cp_offsets[1]
            nt = prod(eval_sm.n_cps[1])
            cp_pts = _mat_to_pts(P0[:, (off + 1):(off + nt)] .+ dP[:, (off + 1):(off + nt)])
        end
    elseif cfg !== nothing && cfg.ffd !== nothing
        for b in cfg.ffd.blocks
            push!(block_pts, _mat_to_pts(_block_base_cp_flat(b)))
        end
    end
    return X_surfs, cp_pts, block_pts
end

function _eval_surface_fast_unlocked!(st::GUIState)
    t0 = time_ns()
    sess = st.session
    X_surfs, cp_pts, block_pts = _compute_deformed_surfaces(st)
    if sess.ffd_tree !== nothing
        st.cp_coords = cp_pts
    end
    st.cp_block_coords = block_pts
    for iz in eachindex(st.surfaces)
        sc = st.surfaces[iz]
        copyto!(sc.verts, sc.verts0)
        Xs = X_surfs[iz]
        @inbounds for k in eachindex(sc.surf_map_indices)
            si = sc.surf_map_indices[k]
            if si > 0
                sc.verts[1, k] = Xs[1, si]
                sc.verts[2, k] = Xs[2, si]
                sc.verts[3, k] = Xs[3, si]
            end
        end
    end
    st.constraints_stale = true
    return (time_ns() - t0) / 1.0e6, X_surfs
end

"""
    eval_surface_fast!(st::GUIState) -> Float64

Fast surface-only evaluation skipping geometric constraints and marking
`st.constraints_stale = true`. Caller must hold `st.lock`.
"""
function eval_surface_fast!(st::GUIState)::Float64
    (st.session === nothing || st.config === nothing) && return 0.0
    ms, _ = _eval_surface_fast_unlocked!(st)
    return ms
end

"""
    eval_surface_and_constraints!(st::GUIState) -> Float64

Evaluate FFD displacements, update cached surface coordinates, and refresh constraint
violation telemetry. Returns elapsed wall time in milliseconds. Caller must hold `st.lock`.
"""
function eval_surface_and_constraints!(st::GUIState)::Float64
    (st.session === nothing || st.config === nothing) && return 0.0
    t0 = time_ns()
    _, X_surfs = _eval_surface_fast_unlocked!(st)
    reps, any_viol = _eval_constraints_report(st.config, st.session, X_surfs)
    st.last_constraints = reps
    st.any_violated = any_viol
    st.constraints_stale = false
    return (time_ns() - t0) / 1.0e6
end

"""
    eval_constraints_only!(st::GUIState) -> Float64

Re-evaluate all configured geometric constraints on the current deformed surface, clearing
`st.constraints_stale`. Caller must hold `st.lock`.
"""
function eval_constraints_only!(st::GUIState)::Float64
    (st.session === nothing || st.config === nothing) && return 0.0
    t0 = time_ns()
    X_surfs, _, _ = _compute_deformed_surfaces(st)
    reps, any_viol = _eval_constraints_report(st.config, st.session, X_surfs)
    st.last_constraints = reps
    st.any_violated = any_viol
    st.constraints_stale = false
    return (time_ns() - t0) / 1.0e6
end

function _apply_cp_delta_unlocked!(
        st::GUIState, cp_index::Int, delta;
        eval_constraints::Bool = true, block_index::Int = 1
)::Float64
    sess = st.session
    (sess !== nothing && sess.ffd_tree !== nothing) ||
        throw(ArgumentError("No active 3D FFD block loaded."))
    length(delta) == 3 || throw(ArgumentError("`delta` must have 3 components."))
    d1, d2, d3 = Float64(delta[1]), Float64(delta[2]), Float64(delta[3])
    (isfinite(d1) && isfinite(d2) && isfinite(d3)) ||
        throw(ArgumentError("`delta` components must be finite."))
    off = _global_3d_cp_offset(st.config, block_index)
    blk_ncp = prod(st.config.ffd.blocks[block_index].n_cp)
    (1 <= cp_index <= blk_ncp) ||
        throw(ArgumentError("`cp_index` ($cp_index) outside 1:$blk_ncp for block $block_index."))
    gidx = off + cp_index
    n_cp = size(st.cp_deltas, 2)
    (1 <= gidx <= n_cp) ||
        throw(ArgumentError("Global CP index ($gidx) outside 1:$n_cp."))
    P0_all = reduce(hcat, (n.base_cp_flat for n in sess.ffd_tree.nodes))
    P_def = similar(P0_all)
    apply_design_variables!(P_def, P0_all, sess.design_vars, st.alpha)
    st.cp_deltas[1, gidx] = d1 - (P_def[1, gidx] - P0_all[1, gidx])
    st.cp_deltas[2, gidx] = d2 - (P_def[2, gidx] - P0_all[2, gidx])
    st.cp_deltas[3, gidx] = d3 - (P_def[3, gidx] - P0_all[3, gidx])
    return eval_constraints ? eval_surface_and_constraints!(st) : eval_surface_fast!(st)
end

"""
    apply_cp_delta!(st::GUIState, cp_index::Int, delta; eval_constraints = true, block_index = 1) -> Float64

Set 1-based FFD control point `cp_index` in `block_index` to desired total offset `delta`
relative to baseline `P0`, re-apply clamping/mirror constraints, and refresh telemetry.
"""
function apply_cp_delta!(
        st::GUIState, cp_index::Int, delta;
        eval_constraints::Bool = true, block_index::Int = 1
)::Float64
    return lock(st.lock) do
        _apply_cp_delta_unlocked!(
            st, cp_index, delta;
            eval_constraints = eval_constraints, block_index = block_index
        )
    end
end

_vec3_s(v) = SVector{3, Float64}(Float64(v[1]), Float64(v[2]), Float64(v[3]))

function _commit_validated_config!(
        st::GUIState,
        new_cfg::DeformationConfig;
        preserve_alpha::Bool = false,
        preserve_baselines::Bool = true
)
    validate_config(new_cfg)
    has_tx = preserve_baselines && st.session !== nothing &&
             length(st.zone_transformed) == length(new_cfg.mesh.zones) &&
             any(st.zone_transformed)
    saved_vol0 = has_tx ? [copy(s.X_vol0) for s in st.session.pipeline.zones] : nothing
    _install_session!(
        st, new_cfg, "";
        preserve_alpha = preserve_alpha,
        preserve_baselines = preserve_baselines
    )
    saved_vol0 !== nothing && _rebuild_session_with_coords!(st, saved_vol0)
    return state_dict(st)
end

function _opt_name(body, prefix::String, existing::Vector{String})::String
    raw = haskey(body, "name") && body["name"] !== nothing ? strip(String(body["name"])) :
          ""
    return isempty(raw) ? _next_unique_name(prefix, existing) : String(raw)
end

function handle_ref_geom!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        refs = copy(cfg.ref_geom)
        if action == "create"
            kind = Symbol(lowercase(strip(String(body["kind"]))))
            name = _opt_name(body, string(kind), [r.name for r in refs])
            any(r -> r.name == name, refs) &&
                throw(ArgumentError("Duplicate reference geometry name `$name`."))
            origin = haskey(body, "origin") ? _vec3_s(body["origin"]) :
                     SVector(0.0, 0.0, 0.0)
            vec = haskey(body, "vector") ? _vec3_s(body["vector"]) : SVector(0.0, 0.0, 1.0)
            pts = if haskey(body, "points") && !isempty(body["points"])
                raw = body["points"]
                m = Matrix{Float64}(undef, 3, length(raw))
                for (j, p) in enumerate(raw)
                    m[1, j], m[2, j], m[3, j] = Float64(p[1]), Float64(p[2]), Float64(p[3])
                end
                m
            else
                zeros(Float64, 3, 0)
            end
            deps = haskey(body, "dependencies") ?
                   String[String(x) for x in body["dependencies"]] : String[]
            push!(refs, RefGeomEntryConfig(name, kind, origin, vec, pts, deps))
        elseif action == "rename"
            old_name = String(body["name"])
            new_name = String(strip(String(body["new_name"])))
            isempty(new_name) && throw(ArgumentError("New name must be non-empty."))
            idx = findfirst(r -> r.name == old_name, refs)
            idx === nothing &&
                throw(ArgumentError("Reference geometry `$old_name` not found."))
            (new_name != old_name && any(r -> r.name == new_name, refs)) &&
                throw(ArgumentError("Duplicate reference geometry name `$new_name`."))
            r = refs[idx]
            refs[idx] = RefGeomEntryConfig(
                new_name, r.kind, r.origin, r.vector, r.points, r.dependencies
            )
            dvs_new = DesignVarConfig[DesignVarConfig(
                                          d.name, d.kind, d.target_indices, d.components,
                                          d.origin, d.axis,
                                          d.ref_axis == old_name ? new_name : d.ref_axis,
                                          d.scale, d.scale_mask, d.bounds
                                      )
                                      for d in cfg.design_variables]
            scs_new = SurfaceConstraintConfig[SurfaceConstraintConfig(
                                                  sc.name, sc.kind, sc.patch_names,
                                                  sc.src_indices, sc.mirror_indices,
                                                  sc.clamped_indices, sc.node_indices,
                                                  sc.origin, sc.normal,
                                                  sc.ref_plane == old_name ? new_name :
                                                  sc.ref_plane
                                              )
                                              for sc in cfg.surface_constraints]
            cs_new = GeometricConstraintConfig{Float64}[GeometricConstraintConfig{Float64}(
                                                            c.name, c.type,
                                                            c.surface_patches,
                                                            c.aggregation, c.ks_rho,
                                                            c.relative, c.sense,
                                                            c.has_min, c.min_value,
                                                            c.has_max, c.max_value,
                                                            c.projection_dir,
                                                            c.grid_samples, c.points,
                                                            c.curve_ref == old_name ?
                                                            new_name : c.curve_ref,
                                                            c.plane_ref == old_name ?
                                                            new_name : c.plane_ref,
                                                            c.mode, c.obstacle_file,
                                                            c.min_clearance,
                                                            c.obstacle_scale,
                                                            c.obstacle_unit,
                                                            c.normalize_ks
                                                        )
                                                        for c in cfg.constraints]
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, refs, cfg.ffd,
                dvs_new, scs_new, cfg.idwarp, cs_new
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = true)
        elseif action == "delete"
            name = String(body["name"])
            any(d -> d.ref_axis == name, cfg.design_variables) &&
                throw(ArgumentError("Cannot delete `$name`: referenced by a design variable."))
            any(s -> s.ref_plane == name, cfg.surface_constraints) &&
                throw(ArgumentError("Cannot delete `$name`: referenced by a surface constraint."))
            any(c -> c.curve_ref == name || c.plane_ref == name, cfg.constraints) &&
                throw(ArgumentError("Cannot delete `$name`: referenced by a geometric constraint."))
            filter!(r -> r.name != name, refs)
        else
            throw(ArgumentError("Unsupported ref-geom action: `$action`."))
        end
        new_cfg = DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, refs, cfg.ffd,
            cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
        )
        _commit_validated_config!(st, new_cfg; preserve_alpha = true)
    end
end

function _parse_dv_entry(body, existing::Vector{String}; base = nothing)::DesignVarConfig
    name = base !== nothing &&
           (!haskey(body, "name") || isempty(strip(string(body["name"])))) ?
           base.name : _opt_name(body, "dv", existing)
    kind = haskey(body, "kind") ? Symbol(lowercase(String(body["kind"]))) :
           (base === nothing ? :local_shift : base.kind)
    kind in
    (:bare_cp, :local_shift, :section_twist, :section_scale, :rigid_axis_rotation) ||
        throw(ArgumentError("Unsupported design variable kind `:$kind`."))
    tidx = haskey(body, "target_indices") ? Int[Int(x) for x in body["target_indices"]] :
           (base === nothing ? Int[] : copy(base.target_indices))
    comps = haskey(body, "components") ? Int[Int(x) for x in body["components"]] :
            (base === nothing ? Int[] : copy(base.components))
    orig = haskey(body, "origin") ? _vec3_s(body["origin"]) :
           (base === nothing ? SVector(0.0, 0.0, 0.0) : base.origin)
    ax = haskey(body, "axis") ? _vec3_s(body["axis"]) :
         (base === nothing ? SVector(0.0, 0.0, 1.0) : base.axis)
    ref_ax = haskey(body, "ref_axis") ? String(strip(String(body["ref_axis"]))) :
             (base === nothing ? "" : base.ref_axis)
    sc = haskey(body, "scale") ? Float64(body["scale"]) :
         (base === nothing ? 1.0 : base.scale)
    (isfinite(sc) && sc > 0.0) || throw(ArgumentError("`scale` must be finite and > 0."))
    smask = haskey(body, "scale_mask") ? _vec3_s(body["scale_mask"]) :
            (base === nothing ? SVector(1.0, 1.0, 1.0) : base.scale_mask)
    bnds = if haskey(body, "bounds")
        body["bounds"] === nothing ? (-Inf, Inf) :
        (Float64(body["bounds"][1]), Float64(body["bounds"][2]))
    else
        base === nothing ? (-Inf, Inf) : base.bounds
    end
    (isfinite(bnds[1]) && isfinite(bnds[2]) && bnds[1] > bnds[2]) &&
        throw(ArgumentError("DV bounds must satisfy lo <= hi."))
    return DesignVarConfig(name, kind, tidx, comps, orig, ax, ref_ax, sc, smask, bnds)
end

function handle_dv!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        dvs = copy(cfg.design_variables)
        if action == "create"
            dv = _parse_dv_entry(body, String[d.name for d in dvs])
            any(d -> d.name == dv.name, dvs) &&
                throw(ArgumentError("Duplicate design variable name `$(dv.name)`."))
            push!(dvs, dv)
        elseif action == "rename"
            old_name = String(body["name"])
            new_name = String(strip(String(body["new_name"])))
            isempty(new_name) && throw(ArgumentError("New name must be non-empty."))
            idx = findfirst(d -> d.name == old_name, dvs)
            idx === nothing &&
                throw(ArgumentError("Design variable `$old_name` not found."))
            (new_name != old_name && any(d -> d.name == new_name, dvs)) &&
                throw(ArgumentError("Duplicate design variable name `$new_name`."))
            d = dvs[idx]
            dvs[idx] = DesignVarConfig(
                new_name, d.kind, d.target_indices, d.components, d.origin, d.axis,
                d.ref_axis, d.scale, d.scale_mask, d.bounds
            )
        elseif action == "update"
            name = String(body["name"])
            idx = findfirst(d -> d.name == name, dvs)
            idx === nothing && throw(ArgumentError("Design variable `$name` not found."))
            dvs[idx] = _parse_dv_entry(
                body, String[d.name for (i, d) in enumerate(dvs) if i != idx];
                base = dvs[idx]
            )
        elseif action == "move"
            name = String(body["name"])
            dir = lowercase(strip(String(body["direction"])))
            idx = findfirst(d -> d.name == name, dvs)
            idx === nothing && throw(ArgumentError("Design variable `$name` not found."))
            if dir == "up" && idx > 1
                dvs[idx - 1], dvs[idx] = dvs[idx], dvs[idx - 1]
            elseif dir == "down" && idx < length(dvs)
                dvs[idx + 1], dvs[idx] = dvs[idx], dvs[idx + 1]
            end
        elseif action == "reorder"
            order = String[String(x) for x in body["order"]]
            by_name = Dict{String, DesignVarConfig}(d.name => d for d in dvs)
            (length(order) == length(dvs) && Set(order) == Set(keys(by_name))) ||
                throw(ArgumentError("`order` must be a permutation of existing design variable names."))
            dvs = DesignVarConfig[by_name[n] for n in order]
        elseif action == "delete"
            name = String(body["name"])
            filter!(d -> d.name != name, dvs)
        else
            throw(ArgumentError("Unsupported dv action: `$action`."))
        end
        new_cfg = DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, cfg.ffd,
            dvs, cfg.surface_constraints, cfg.idwarp, cfg.constraints
        )
        _commit_validated_config!(st, new_cfg; preserve_alpha = false)
    end
end

function handle_constraints!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        cs = copy(cfg.constraints)
        bdir = isempty(st.config_path) ? "" : dirname(st.config_path)
        if action == "create"
            item = Dict{String, Any}(
                string(k) => v for (k, v) in pairs(body) if string(k) != "action"
            )
            if !haskey(item, "name") || isempty(strip(string(item["name"])))
                item["name"] = _next_unique_name("con", [c.name for c in cs])
            end
            parsed = parse_constraints_config(Dict("constraints" => [item]); base_dir = bdir)
            any(c -> c.name == parsed[1].name, cs) &&
                throw(ArgumentError("Duplicate constraint name `$(parsed[1].name)`."))
            push!(cs, parsed[1])
        elseif action == "update"
            target = String(body["name"])
            idx = findfirst(c -> c.name == target, cs)
            idx === nothing && throw(ArgumentError("Constraint `$target` not found."))
            item = Dict{String, Any}(
                string(k) => v for (k, v) in pairs(body) if string(k) != "action"
            )
            haskey(item, "type") || (item["type"] = string(cs[idx].type))
            parsed = parse_constraints_config(Dict("constraints" => [item]); base_dir = bdir)
            cs[idx] = parsed[1]
        elseif action == "delete"
            name = String(body["name"])
            filter!(c -> c.name != name, cs)
        else
            throw(ArgumentError("Unsupported constraints action: `$action`."))
        end
        new_cfg = DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, cfg.ffd,
            cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cs
        )
        _commit_validated_config!(st, new_cfg; preserve_alpha = true)
    end
end
