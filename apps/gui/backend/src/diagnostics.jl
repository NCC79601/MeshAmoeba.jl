function _cell_edges(ctype::UInt8)
    if ctype == CGNS_TETRA_4
        return ((1, 2), (2, 3), (3, 1), (1, 4), (2, 4), (3, 4))
    elseif ctype == CGNS_PYRA_5
        return ((1, 2), (2, 3), (3, 4), (4, 1), (1, 5), (2, 5), (3, 5), (4, 5))
    elseif ctype == CGNS_PENTA_6
        return ((1, 2), (2, 3), (3, 1), (4, 5), (5, 6), (6, 4), (1, 4), (2, 5), (3, 6))
    elseif ctype == CGNS_HEXA_8
        return ((1, 2), (2, 3), (3, 4), (4, 1), (5, 6), (6, 7), (7, 8), (8, 5),
            (1, 5), (2, 6), (3, 7), (4, 8))
    end
    return ()
end

function _cell_faces_tris(ctype::UInt8)
    if ctype == CGNS_TETRA_4
        return ((1, 2, 3), (1, 2, 4), (2, 3, 4), (3, 1, 4))
    elseif ctype == CGNS_PYRA_5
        return ((1, 2, 3), (1, 3, 4), (1, 2, 5), (2, 3, 5), (3, 4, 5), (4, 1, 5))
    elseif ctype == CGNS_PENTA_6
        return ((1, 2, 3), (4, 5, 6), (1, 2, 5), (1, 5, 4), (2, 3, 6), (2, 6, 5),
            (3, 1, 4), (3, 4, 6))
    elseif ctype == CGNS_HEXA_8
        return ((1, 2, 3), (1, 3, 4), (5, 6, 7), (5, 7, 8), (1, 2, 6), (1, 6, 5),
            (2, 3, 7), (2, 7, 6), (3, 4, 8), (3, 8, 7), (4, 1, 5), (4, 5, 8))
    end
    return ()
end

function _eval_surface_idwarp_preview!(
        st::GUIState, X_surfs::Vector{Matrix{Float64}}
)
    sess = st.session
    sess === nothing && return nothing
    method = sess.pipeline.method
    threaded = sess.pipeline.threaded
    for iz in eachindex(st.surfaces)
        stage = sess.pipeline.zones[iz]
        Xs = X_surfs[iz]
        sc = st.surfaces[iz]
        # Skip immediately at baseline for 0 ms overhead (restoring :free vertices).
        if Xs == stage.X_surf0
            @inbounds for k in eachindex(sc.surf_map_indices)
                if sc.surf_map_indices[k] == 0
                    sc.verts[1, k] = sc.verts0[1, k]
                    sc.verts[2, k] = sc.verts0[2, k]
                    sc.verts[3, k] = sc.verts0[3, k]
                end
            end
            continue
        end
        topo = stage.topo
        state = stage.state
        extract_surface_transforms!(
            state.M_surf, state.b_surf, Xs, topo.x_surf0, stage.conn, stage.extractor
        )
        if method == :tree
            pushup_condensed_tree!(
                state.M_tree, state.b_tree, state.M_surf, state.b_surf, topo
            )
        end
        free_ks = Int[k
                      for k in eachindex(sc.surf_map_indices)
                      if sc.surf_map_indices[k] == 0]
        isempty(free_ks) && continue
        if threaded && Threads.nthreads() > 1 && length(free_ks) >= 64
            Threads.@threads :static for idx in eachindex(free_ks)
                k = free_ks[idx]
                gv = sc.vol_indices[k]
                x0 = SVector{3, Float64}(
                    stage.X_vol0[1, gv], stage.X_vol0[2, gv], stage.X_vol0[3, gv]
                )
                xn = method == :tree ?
                     MeshAmoeba._eval_node_tree(
                    x0, state.M_surf, state.b_surf, state.M_tree, state.b_tree, topo
                ) :
                     MeshAmoeba._eval_node_direct(x0, state.M_surf, state.b_surf, topo)
                @inbounds begin
                    sc.verts[1, k] = xn[1]
                    sc.verts[2, k] = xn[2]
                    sc.verts[3, k] = xn[3]
                end
            end
        else
            @inbounds for k in free_ks
                gv = sc.vol_indices[k]
                x0 = SVector{3, Float64}(
                    stage.X_vol0[1, gv], stage.X_vol0[2, gv], stage.X_vol0[3, gv]
                )
                xn = method == :tree ?
                     MeshAmoeba._eval_node_tree(
                    x0, state.M_surf, state.b_surf, state.M_tree, state.b_tree, topo
                ) :
                     MeshAmoeba._eval_node_direct(x0, state.M_surf, state.b_surf, topo)
                sc.verts[1, k] = xn[1]
                sc.verts[2, k] = xn[2]
                sc.verts[3, k] = xn[3]
            end
        end
        if !isempty(stage.sym_vol_projs)
            gv_to_k = Dict{Int, Int}(sc.vol_indices[k] => k for k in free_ks)
            @inbounds for (vol_idxs, n, d0) in stage.sym_vol_projs
                for (m, gv) in enumerate(vol_idxs)
                    k = get(gv_to_k, gv, 0)
                    k == 0 && continue
                    dist = sc.verts[1, k] * n[1] + sc.verts[2, k] * n[2] +
                           sc.verts[3, k] * n[3] - d0[m]
                    sc.verts[1, k] -= dist * n[1]
                    sc.verts[2, k] -= dist * n[2]
                    sc.verts[3, k] -= dist * n[3]
                end
            end
        end
    end
    return nothing
end

"""
    extract_negative_cells(st::GUIState; max_cells::Int = 200) -> Dict{String, Any}

Identify inverted or zero-volume cells across all zones, sort worst-first by scaled
Jacobian, and emit triangulated boundary faces, wireframe edges, and centroids for 3D
visualization.
"""
function extract_negative_cells(st::GUIState; max_cells::Int = 200)::Dict{String, Any}
    return lock(st.lock) do
        cap = max(0, max_cells)
        sess = st.session
        if sess === nothing
            return Dict{String, Any}(
                "total_negative" => 0,
                "n_inverted" => 0,
                "shown_count" => 0,
                "tri_positions" => Float32[],
                "edge_positions" => Float32[],
                "centroids" => Vector{Float64}[],
                "min_sj" => 1.0
            )
        end
        bad = Tuple{Bool, Float64, Int, Int}[]
        n_inv_vol = 0
        min_sj = Inf
        for (iz, zone) in enumerate(sess.mesh.zones)
            for c in 1:n_cells(zone)
                vol = cell_volume(zone, c)
                sj = cell_scaled_jacobian(zone, c)
                is_inv = vol <= 0.0
                if is_inv || sj <= 0.0
                    is_inv && (n_inv_vol += 1)
                    push!(bad, (!is_inv, sj, iz, c))
                    sj < min_sj && (min_sj = sj)
                end
            end
        end
        sort!(bad; by = x -> (x[1], x[2]))
        total_neg = length(bad)
        shown = min(total_neg, cap)
        tri_pos = Float32[]
        edge_pos = Float32[]
        centroids = Vector{Float64}[]
        for i in 1:shown
            _, _, iz, c = bad[i]
            zone = sess.mesh.zones[iz]
            coords = zone.coords
            ctype = zone.cell_types[c]
            cv = cell_vertices(zone, c)
            nv = length(cv)
            sx = 0.0
            sy = 0.0
            sz = 0.0
            @inbounds for vid in cv
                sx += coords[1, vid]
                sy += coords[2, vid]
                sz += coords[3, vid]
            end
            push!(centroids, Float64[sx / nv, sy / nv, sz / nv])
            for (a, b, d) in _cell_faces_tris(ctype)
                va, vb, vd = cv[a], cv[b], cv[d]
                @inbounds append!(
                    tri_pos,
                    (
                        Float32(coords[1, va]), Float32(coords[2, va]),
                        Float32(coords[3, va]),
                        Float32(coords[1, vb]), Float32(coords[2, vb]),
                        Float32(coords[3, vb]),
                        Float32(coords[1, vd]), Float32(coords[2, vd]),
                        Float32(coords[3, vd])
                    )
                )
            end
            for (a, b) in _cell_edges(ctype)
                va, vb = cv[a], cv[b]
                @inbounds append!(
                    edge_pos,
                    (
                        Float32(coords[1, va]), Float32(coords[2, va]),
                        Float32(coords[3, va]),
                        Float32(coords[1, vb]), Float32(coords[2, vb]),
                        Float32(coords[3, vb])
                    )
                )
            end
        end
        Dict{String, Any}(
            "total_negative" => total_neg,
            "n_inverted" => n_inv_vol,
            "shown_count" => shown,
            "tri_positions" => tri_pos,
            "edge_positions" => edge_pos,
            "centroids" => centroids,
            "min_sj" => isfinite(min_sj) ? min_sj : 1.0
        )
    end
end

function _deform_volume_with_cp_deltas!(st::GUIState)
    sess = st.session
    sm = sess.pipeline.surf_map!
    has_2d = sm.ffd_2d !== nothing &&
             sm.coord_sys isa CylindricalCoordSystem &&
             ((size(st.cp_deltas_2d, 2) > 0 && any(!iszero, st.cp_deltas_2d)) ||
              (sm.ffd_tree === nothing && sm.has_ffd && any(!iszero, st.alpha)))
    if has_2d
        _ensure_2d_embs!(st.vol_2d_embs, [z.X_vol0 for z in sess.pipeline.zones], sm)
    end
    X_vols = [copy(z.X_vol0) for z in sess.pipeline.zones]
    deform_session_composite!(
        X_vols, sess, st.alpha;
        cp_deltas_3d = size(st.cp_deltas, 2) > 0 ? st.cp_deltas : nothing,
        cp_deltas_2d = size(st.cp_deltas_2d, 2) > 0 ? st.cp_deltas_2d : nothing,
        vol_2d_embs = has_2d ? st.vol_2d_embs : nothing
    )
    for iz in eachindex(sess.mesh.zones)
        copyto!(sess.mesh.zones[iz].coords, X_vols[iz])
    end
    return sess.mesh
end

function _signed_constraint_violation(cc, c, vals::Vector{Float64}, topo_ok)::Float64
    if c isa ObstacleContainmentConstraint
        v = max(vals[1], vals[2])
        if topo_ok === false
            v = max(v, 1.0)
        end
        return v
    end
    viol = -Inf
    if cc.has_min
        viol = max(viol, maximum(cc.min_value .- vals))
    end
    if cc.has_max
        viol = max(viol, maximum(vals .- cc.max_value))
    end
    return isfinite(viol) ? viol : 0.0
end

"""
    run_volume_quality!(st::GUIState) -> Vector{Dict{String, Any}}

Execute full volume IDWarp deformation using both `alpha` and direct `cp_deltas`, compute
per-zone mesh quality metrics, sync surface caches (including `:free` patches), and store
`st.last_quality`.
"""
function run_volume_quality!(st::GUIState)::Vector{Dict{String, Any}}
    return lock(st.lock) do
        st.session === nothing && throw(ArgumentError("No active session loaded."))
        t0 = time_ns()
        mesh = _deform_volume_with_cp_deltas!(st)
        reports = compute_mesh_quality(mesh)
        eval_ms = (time_ns() - t0) / 1.0e6
        _sync_surfaces_from_volume!(st)
        sess = st.session
        ps_active = sess.post_smoothing_options.enabled &&
                    any(!isnothing, sess.post_smoothing_plans)
        qlist = Vector{Dict{String, Any}}(undef, length(reports))
        for (iz, r) in enumerate(reports)
            ps_st = iz <= length(sess.post_smoothing_stats) ?
                    sess.post_smoothing_stats[iz] : nothing
            ps_dict = if ps_st !== nothing && ps_active
                grel_f = Float64(ps_st.grel)
                sh_f = Float64(ps_st.ic0_shift)
                st_f = Float64(ps_st.solve_time_s)
                ar_f = Float64(ps_st.adj_rel_res)
                Dict{String, Any}(
                    "converged" => ps_st.converged,
                    "status" => String(ps_st.status),
                    "grel" => isfinite(grel_f) ? grel_f : 1.0,
                    "newton_iters" => ps_st.newton_iters,
                    "cg_iters" => ps_st.cg_iters,
                    "n_active_corners" => ps_st.n_active_corners,
                    "ic0_shift" => isfinite(sh_f) ? sh_f : -1.0,
                    "solve_time_s" => isfinite(st_f) ? st_f : 0.0,
                    "adj_cg_iters" => ps_st.adj_cg_iters,
                    "adj_rel_res" => isfinite(ar_f) ? ar_f : 0.0
                )
            else
                nothing
            end
            qlist[iz] = Dict{String, Any}(
                "zone_index" => iz,
                "name" => r.zone_name,
                "min_scaled_jacobian" => r.min_scaled_jacobian,
                "min_volume" => r.min_volume,
                "min_angle_deg" => r.min_angle_deg,
                "n_inverted" => r.n_inverted,
                "n_negative_jacobian" => r.n_negative_jacobian,
                "eval_ms" => eval_ms,
                "post_smoothing_active" => ps_active,
                "post_smoothing_stats" => ps_dict
            )
        end
        st.last_quality = qlist
        st.volume_stale = false
        st.volume_solved = true
        qlist
    end
end

"""
    extract_volume_slice(st::GUIState, zone_index, axis, position; max_cells = 20000) -> Dict{String, Any}

Intersect axis-aligned plane `x[axis] = position` with volume cells of `zone_index` using
half-open straddling (`dmin < 0 <= dmax`) to avoid coplanar face duplication. Returns
triangulated cross-section vertices, deduplicated polygon-boundary `edge_positions`
(omitting internal fan-triangulation diagonals), per-cell scaled Jacobians, and
`n_inverted` (count of sliced cells with `cell_volume <= 0`).
"""
function extract_volume_slice(
        st::GUIState,
        zone_index::Int,
        axis::AbstractString,
        position::Float64;
        max_cells::Int = 20_000
)::Dict{String, Any}
    ax = axis == "x" ? 1 :
         axis == "y" ? 2 :
         axis == "z" ? 3 :
         throw(ArgumentError("Invalid slice axis `$axis` (expected x, y, or z)."))
    isfinite(position) || throw(ArgumentError("Slice `position` must be finite."))
    max_cells >= 1 || throw(ArgumentError("`max_cells` must be >= 1."))
    u_ax, v_ax = ax == 1 ? (2, 3) : ax == 2 ? (1, 3) : (1, 2)
    return lock(st.lock) do
        st.session === nothing && throw(ArgumentError("No active session loaded."))
        zones = st.session.mesh.zones
        (1 <= zone_index <= length(zones)) ||
            throw(ArgumentError("`zone_index` ($zone_index) outside 1:$(length(zones))."))
        zone = zones[zone_index]
        coords = zone.coords
        x_min, x_max = Inf, -Inf
        y_min, y_max = Inf, -Inf
        z_min, z_max = Inf, -Inf
        @inbounds for j in axes(coords, 2)
            vx, vy, vz = coords[1, j], coords[2, j], coords[3, j]
            vx < x_min && (x_min = vx)
            vx > x_max && (x_max = vx)
            vy < y_min && (y_min = vy)
            vy > y_max && (y_max = vy)
            vz < z_min && (z_min = vz)
            vz > z_max && (z_max = vz)
        end
        if !isfinite(x_min)
            x_min, x_max, y_min, y_max, z_min, z_max = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
        end
        bbox_span = max(x_max - x_min, y_max - y_min, z_max - z_min, 1.0e-12)
        q_step = max(1.0e-7 * bbox_span, 1.0e-12)
        inv_q = 1.0 / q_step
        positions = Float64[]
        edge_positions = Float64[]
        seen_edges = Set{NTuple{6, Int}}()
        sj_values = Float64[]
        min_sj = Inf
        max_sj = -Inf
        n_inv = 0
        n_sliced = 0
        pts_buf = SVector{3, Float64}[]
        for c in 1:n_cells(zone)
            n_sliced >= max_cells && break
            edges = _cell_edges(zone.cell_types[c])
            isempty(edges) && continue
            cv = cell_vertices(zone, c)
            dmin, dmax = Inf, -Inf
            for vid in cv
                d = coords[ax, vid] - position
                d < dmin && (dmin = d)
                d > dmax && (dmax = d)
            end
            # Half-open test avoids emitting shared faces twice on coplanar mesh planes.
            (dmin < 0.0 && dmax >= 0.0) || continue
            empty!(pts_buf)
            for (ea, eb) in edges
                va, vb = cv[ea], cv[eb]
                da = coords[ax, va] - position
                db = coords[ax, vb] - position
                if (da < 0.0 && db > 0.0) || (da > 0.0 && db < 0.0) || da == 0.0 ||
                   db == 0.0
                    t = abs(db - da) > 0.0 ? clamp(-da / (db - da), 0.0, 1.0) : 0.0
                    pa = SVector(coords[1, va], coords[2, va], coords[3, va])
                    pb = SVector(coords[1, vb], coords[2, vb], coords[3, vb])
                    p = (1.0 - t) * pa + t * pb
                    if !any(q -> norm(p - q) < 1.0e-12, pts_buf)
                        push!(pts_buf, p)
                    end
                end
            end
            length(pts_buf) < 3 && continue
            cu = sum(p -> p[u_ax], pts_buf) / length(pts_buf)
            cv_m = sum(p -> p[v_ax], pts_buf) / length(pts_buf)
            sort!(pts_buf; by = p -> atan(p[v_ax] - cv_m, p[u_ax] - cu))
            sj = cell_scaled_jacobian(zone, c)
            min_sj = min(min_sj, sj)
            max_sj = max(max_sj, sj)
            cell_volume(zone, c) <= 0.0 && (n_inv += 1)
            n_sliced += 1
            np_poly = length(pts_buf)
            for i in 1:np_poly
                pa = pts_buf[i]
                pb = pts_buf[i == np_poly ? 1 : i + 1]
                ka = (
                    round(Int, (pa[1] - x_min) * inv_q),
                    round(Int, (pa[2] - y_min) * inv_q),
                    round(Int, (pa[3] - z_min) * inv_q)
                )
                kb = (
                    round(Int, (pb[1] - x_min) * inv_q),
                    round(Int, (pb[2] - y_min) * inv_q),
                    round(Int, (pb[3] - z_min) * inv_q)
                )
                ka == kb && continue
                skey = ka <= kb ? (ka[1], ka[2], ka[3], kb[1], kb[2], kb[3]) :
                       (kb[1], kb[2], kb[3], ka[1], ka[2], ka[3])
                if !(skey in seen_edges)
                    push!(seen_edges, skey)
                    append!(edge_positions, (pa[1], pa[2], pa[3], pb[1], pb[2], pb[3]))
                end
            end
            p1 = pts_buf[1]
            for i in 2:(np_poly - 1)
                p2, p3 = pts_buf[i], pts_buf[i + 1]
                append!(positions, (p1[1], p1[2], p1[3], p2[1], p2[2], p2[3],
                    p3[1], p3[2], p3[3]))
                push!(sj_values, sj)
            end
        end
        Dict{String, Any}(
            "ok" => true,
            "n_tris" => length(sj_values),
            "positions" => positions,
            "edge_positions" => edge_positions,
            "sj_values" => sj_values,
            "min_sj" => isfinite(min_sj) ? min_sj : 0.0,
            "max_sj" => isfinite(max_sj) ? max_sj : 0.0,
            "n_inverted" => n_inv
        )
    end
end

"""
    run_stress_test!(st::GUIState; n_samples = 12, method = "lhs", scale = 1.0, run_volume = true, seed = 42) -> Vector{Dict{String, Any}}

Sample `n_samples` design-variable perturbations via Latin hypercube (`"lhs"`) or uniform
random (`"random"`) within finite DV bounds (falling back to `[-scale, +scale]`), evaluate
constraints (signed violation `<= 0` feasible) and optional volume IDWarp quality including
`cp_deltas`, and unconditionally restore `st.alpha`, `sess.mesh` coords, and surface caches.
"""
function run_stress_test!(
        st::GUIState;
        n_samples::Int = 12,
        method::AbstractString = "lhs",
        scale::Float64 = 1.0,
        run_volume::Bool = true,
        seed::Int = 42
)::Vector{Dict{String, Any}}
    n_samples >= 1 || throw(ArgumentError("`n_samples` must be >= 1."))
    method in ("lhs", "random") ||
        throw(ArgumentError("Invalid stress-test `method` `$method` (expected lhs or random)."))
    (isfinite(scale) && scale > 0.0) ||
        throw(ArgumentError("`scale` must be finite and > 0."))
    seed >= 0 || throw(ArgumentError("`seed` must be >= 0."))
    return lock(st.lock) do
        (st.session === nothing || st.config === nothing) &&
            throw(ArgumentError("No active session loaded."))
        sess = st.session
        cfg = st.config
        rng = MersenneTwister(seed)
        alpha_saved = copy(st.alpha)
        coords_saved = [copy(z.coords) for z in sess.mesh.zones]
        vol_stale_saved = st.volume_stale
        vol_solved_saved = st.volume_solved
        n_dv = sess.n_dv
        lo_vec = fill(-scale, n_dv)
        hi_vec = fill(scale, n_dv)
        off = 0
        for (i, dvc) in enumerate(cfg.design_variables)
            np = n_params(sess.design_vars[i])
            if isfinite(dvc.bounds[1]) && isfinite(dvc.bounds[2])
                for k in 1:np
                    lo_vec[off + k] = dvc.bounds[1]
                    hi_vec[off + k] = dvc.bounds[2]
                end
            end
            off += np
        end
        design = Matrix{Float64}(undef, n_samples, n_dv)
        for j in 1:n_dv
            perm = method == "lhs" ? randperm(rng, n_samples) : nothing
            lo_j, hi_j = lo_vec[j], hi_vec[j]
            for i in 1:n_samples
                u = perm === nothing ? rand(rng) : ((perm[i] - 1 + rand(rng)) / n_samples)
                design[i, j] = lo_j + u * (hi_j - lo_j)
            end
        end
        samples = Vector{Dict{String, Any}}(undef, n_samples)
        try
            for i in 1:n_samples
                st.alpha .= @view design[i, :]
                eval_surface_and_constraints!(st; run_preview = false)
                max_viol = -Inf
                for (ci, rep) in enumerate(st.last_constraints)
                    sv = _signed_constraint_violation(
                        cfg.constraints[ci], sess.constraints.constraints[ci],
                        rep["values"], rep["topologically_valid"]
                    )
                    sv > max_viol && (max_viol = sv)
                end
                min_sj = 1.0
                n_inv = 0
                if run_volume
                    mesh = _deform_volume_with_cp_deltas!(st)
                    reps = compute_mesh_quality(mesh)
                    min_sj = minimum(r.min_scaled_jacobian for r in reps)
                    n_inv = sum(r.n_inverted for r in reps)
                end
                feas = !st.any_violated && n_inv == 0
                samples[i] = Dict{String, Any}(
                    "id" => i,
                    "alpha" => copy(st.alpha),
                    "min_sj" => min_sj,
                    "n_inverted" => n_inv,
                    "max_constraint_val" => isfinite(max_viol) ? max_viol : 0.0,
                    "any_violated" => st.any_violated,
                    "feasible" => feas
                )
            end
        finally
            st.alpha .= alpha_saved
            for iz in eachindex(sess.mesh.zones)
                copyto!(sess.mesh.zones[iz].coords, coords_saved[iz])
            end
            eval_surface_and_constraints!(st; run_preview = st.preview_idwarp)
            st.volume_stale = vol_stale_saved
            st.volume_solved = vol_solved_saved
            if vol_solved_saved && !vol_stale_saved
                _sync_surfaces_from_volume!(st)
            end
        end
        samples
    end
end
