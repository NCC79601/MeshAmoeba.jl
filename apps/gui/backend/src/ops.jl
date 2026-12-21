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
            # Non-zero intersection length already guarantees topological invalidity.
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
            "name" => cc.name,
            "type" => string(cc.type),
            "values" => vals,
            "violated" => viol,
            "topologically_valid" => topo_ok,
            "message" => isempty(msgs) ? "ok" : join(msgs, "; ")
        )
    end
    return reports, any_viol
end

function _compute_deformed_surfaces(st::GUIState)
    sess = st.session
    X_surfs = [copy(z.X_surf0) for z in sess.pipeline.zones]
    cp_pts = Vector{Float64}[]
    if sess.ffd_tree !== nothing
        node1 = sess.ffd_tree.nodes[1]
        P0 = node1.base_cp_flat
        P_def = similar(P0)
        apply_design_variables!(P_def, P0, sess.design_vars, st.alpha)
        dP = (P_def .- P0) .+ st.cp_deltas
        apply_face_clamping_flat!(dP, node1.n_cp, node1.clamped_faces)
        for sc in sess.surface_constraints
            sc isa MirroredCPConstraint && apply_cp_constraint!(dP, sc)
        end
        cp_pts = _mat_to_pts(P0 .+ dP)
        embs = sess.pipeline.surf_map!.zone_embs
        @inbounds for iz in eachindex(embs)
            emb = embs[iz]
            emb === nothing && continue
            eval_ffd_displacement!(X_surfs[iz], dP, emb)
        end
        for sc in sess.surface_constraints
            sc isa PlaneProjectionConstraint && apply_surface_constraint!(X_surfs[1], sc)
        end
    end
    return X_surfs, cp_pts
end

"""
    eval_surface_and_constraints!(st::GUIState) -> Float64

Evaluate FFD displacements (design variables + direct CP offsets + silent kinematic
mirror/projection constraints), update cached surface coordinates, and refresh constraint
violation telemetry. Returns elapsed wall time in milliseconds. Caller must hold `st.lock`.
"""
function eval_surface_and_constraints!(st::GUIState)::Float64
    (st.session === nothing || st.config === nothing) && return 0.0
    t0 = time_ns()
    sess = st.session
    cfg = st.config
    X_surfs, cp_pts = _compute_deformed_surfaces(st)
    if sess.ffd_tree !== nothing
        st.cp_coords = cp_pts
    end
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
    reps, any_viol = _eval_constraints_report(cfg, sess, X_surfs)
    st.last_constraints = reps
    st.any_violated = any_viol
    return (time_ns() - t0) / 1.0e6
end

function _apply_cp_delta_unlocked!(st::GUIState, cp_index::Int, delta)::Float64
    sess = st.session
    (sess !== nothing && sess.ffd_tree !== nothing) ||
        throw(ArgumentError("No active FFD block loaded."))
    n_cp = size(st.cp_deltas, 2)
    (1 <= cp_index <= n_cp) ||
        throw(ArgumentError("`cp_index` ($cp_index) outside 1:$n_cp."))
    length(delta) == 3 || throw(ArgumentError("`delta` must have 3 components."))
    # Interpret `delta` as total offset from baseline P0 so alpha != 0 never double-counts.
    node1 = sess.ffd_tree.nodes[1]
    P0 = node1.base_cp_flat
    P_def = similar(P0)
    apply_design_variables!(P_def, P0, sess.design_vars, st.alpha)
    st.cp_deltas[1, cp_index] = Float64(delta[1]) - (P_def[1, cp_index] - P0[1, cp_index])
    st.cp_deltas[2, cp_index] = Float64(delta[2]) - (P_def[2, cp_index] - P0[2, cp_index])
    st.cp_deltas[3, cp_index] = Float64(delta[3]) - (P_def[3, cp_index] - P0[3, cp_index])
    return eval_surface_and_constraints!(st)
end

"""
    apply_cp_delta!(st::GUIState, cp_index::Int, delta) -> Float64

Set 1-based FFD control point `cp_index` to desired total offset `delta = [dx, dy, dz]`
relative to baseline `P0` (subtracting any active `alpha` contribution to prevent
double-counting), re-apply face clamping and silent kinematic constraints, and update
surface/constraint telemetry. Returns elapsed evaluation time in milliseconds.
"""
function apply_cp_delta!(st::GUIState, cp_index::Int, delta)::Float64
    return lock(st.lock) do
        _apply_cp_delta_unlocked!(st, cp_index, delta)
    end
end

_vec3_s(v) = SVector{3, Float64}(Float64(v[1]), Float64(v[2]), Float64(v[3]))

function _commit_validated_config!(
        st::GUIState,
        new_cfg::DeformationConfig;
        preserve_alpha::Bool = false
)
    validate_config(new_cfg)
    _install_session!(st, new_cfg, ""; preserve_alpha = preserve_alpha)
    return state_dict(st)
end

function handle_ref_geom!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        refs = copy(cfg.ref_geom)
        if action == "create"
            name = String(strip(String(body["name"])))
            isempty(name) &&
                throw(ArgumentError("Reference geometry name must be non-empty."))
            any(r -> r.name == name, refs) &&
                throw(ArgumentError("Duplicate reference geometry name `$name`."))
            kind = Symbol(lowercase(strip(String(body["kind"]))))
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
        elseif action == "delete"
            name = String(body["name"])
            any(d -> d.ref_axis == name, cfg.design_variables) &&
                throw(ArgumentError("Cannot delete `$name`: referenced by a design variable."))
            any(s -> s.ref_plane == name, cfg.surface_constraints) &&
                throw(ArgumentError("Cannot delete `$name`: referenced by a surface constraint."))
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

function handle_ffd!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        (st.config === nothing || st.session === nothing) &&
            throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        if action == "reset_cps"
            fill!(st.cp_deltas, 0.0)
            eval_surface_and_constraints!(st)
            return state_dict(st)
        elseif action == "create_default" || action == "update"
            ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] : [2, 2, 2]
            all(>=(2), ncp_raw) || throw(ArgumentError("`n_cp` entries must be >= 2."))
            degs = Int[min(n - 1, 3) for n in ncp_raw]
            bmin = fill(Inf, 3)
            bmax = fill(-Inf, 3)
            for sc in st.surfaces
                for k in axes(sc.verts0, 2)
                    sc.surf_map_indices[k] == 0 && continue
                    for d in 1:3
                        bmin[d] = min(bmin[d], sc.verts0[d, k])
                        bmax[d] = max(bmax[d], sc.verts0[d, k])
                    end
                end
            end
            for d in 1:3
                span = max(bmax[d] - bmin[d], 1.0e-3)
                bmin[d] -= 0.1 * span
                bmax[d] += 0.1 * span
            end
            bname = haskey(body, "name") ? String(body["name"]) : "default_box"
            blk = FFDBlockConfig(
                bname, :box, 3, bmin, bmax, ncp_raw, degs, [(0, 0), (0, 0), (0, 0)], nothing
            )
            ffd_cfg = FFDConfig([blk], [NestedCouplingConfig(bname, "", :root)], nothing)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        end
        throw(ArgumentError("Unsupported ffd action: `$action`."))
    end
end

function handle_dv!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        dvs = copy(cfg.design_variables)
        if action == "create"
            name = String(strip(String(body["name"])))
            isempty(name) && throw(ArgumentError("Design variable name must be non-empty."))
            any(d -> d.name == name, dvs) &&
                throw(ArgumentError("Duplicate design variable name `$name`."))
            kind = Symbol(lowercase(String(get(body, "kind", "local_shift"))))
            tidx = Int[Int(x) for x in body["target_indices"]]
            comps = haskey(body, "components") ? Int[Int(x) for x in body["components"]] :
                    Int[]
            orig = haskey(body, "origin") ? _vec3_s(body["origin"]) : SVector(0.0, 0.0, 0.0)
            ax = haskey(body, "axis") ? _vec3_s(body["axis"]) : SVector(0.0, 0.0, 1.0)
            ref_ax = String(get(body, "ref_axis", ""))
            sc = Float64(get(body, "scale", 1.0))
            (isfinite(sc) && sc > 0.0) ||
                throw(ArgumentError("`scale` must be finite and > 0."))
            bnds = haskey(body, "bounds") && body["bounds"] !== nothing ?
                   (Float64(body["bounds"][1]), Float64(body["bounds"][2])) : (-Inf, Inf)
            (isfinite(bnds[1]) && isfinite(bnds[2]) && bnds[1] > bnds[2]) &&
                throw(ArgumentError("DV bounds must satisfy lo <= hi."))
            push!(
                dvs,
                DesignVarConfig(
                    name, kind, tidx, comps, orig, ax, ref_ax, sc,
                    SVector(1.0, 1.0, 1.0), bnds
                )
            )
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
            d = dvs[idx]
            sc = haskey(body, "scale") ? Float64(body["scale"]) : d.scale
            (isfinite(sc) && sc > 0.0) ||
                throw(ArgumentError("`scale` must be finite and > 0."))
            bnds = haskey(body, "bounds") && body["bounds"] !== nothing ?
                   (Float64(body["bounds"][1]), Float64(body["bounds"][2])) : d.bounds
            (isfinite(bnds[1]) && isfinite(bnds[2]) && bnds[1] > bnds[2]) &&
                throw(ArgumentError("DV bounds must satisfy lo <= hi."))
            dvs[idx] = DesignVarConfig(
                d.name, d.kind, d.target_indices, d.components, d.origin, d.axis,
                d.ref_axis, sc, d.scale_mask, bnds
            )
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
        if action == "create"
            item = Dict{String, Any}(
                string(k) => v for (k, v) in pairs(body) if string(k) != "action"
            )
            bdir = isempty(st.config_path) ? "" : dirname(st.config_path)
            parsed = parse_constraints_config(
                Dict("constraints" => [item]); base_dir = bdir
            )
            any(c -> c.name == parsed[1].name, cs) &&
                throw(ArgumentError("Duplicate constraint name `$(parsed[1].name)`."))
            push!(cs, parsed[1])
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
