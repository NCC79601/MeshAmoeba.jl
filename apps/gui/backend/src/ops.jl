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

function _global_2d_cp_offset(cfg::DeformationConfig, block_index::Int)::Int
    (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
        throw(ArgumentError("No active FFD block loaded."))
    (1 <= block_index <= length(cfg.ffd.blocks)) ||
        throw(ArgumentError("`block_index` ($block_index) out of range."))
    b = cfg.ffd.blocks[block_index]
    b.dim == 2 ||
        throw(ArgumentError("Block `$(b.name)` is $(b.dim)D; expected a 2D block."))
    off = 0
    for i in 1:(block_index - 1)
        bi = cfg.ffd.blocks[i]
        bi.dim == 2 && (off += prod(bi.n_cp))
    end
    return off
end

function _ensure_2d_embs!(
        cache::Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}},
        mats::AbstractVector{<:AbstractMatrix{Float64}},
        sm
)
    sm.ffd_2d === nothing && return cache
    !(sm.coord_sys isa CylindricalCoordSystem) && return cache
    nz = length(mats)
    if length(cache) != nz
        resize!(cache, nz)
        fill!(cache, nothing)
    end
    for iz in 1:nz
        m = mats[iz]
        if cache[iz] !== nothing && size(cache[iz].weights, 2) == size(m, 2)
            continue
        end
        b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
        ffd2d_blk = sm.ffd_2d.nodes[b2i].block
        pts2 = MeshAmoeba._coords_to_2d(sm.coord_sys, m, collect(1:size(m, 2)))
        cache[iz] = embed_points(ffd2d_blk, pts2; check_residual = false)
    end
    return cache
end

function _compute_deformed_surfaces_staged(st::GUIState; need_world_xsurfs::Bool = true)
    sess = st.session
    cfg = st.config
    X_surfs = [copy(z.X_surf0) for z in sess.pipeline.zones]
    X_surfs_mid = [copy(z.X_surf0) for z in sess.pipeline.zones]
    cp_pts = Vector{Float64}[]
    block_pts = Vector{Vector{Float64}}[]
    dP2_cl = nothing
    use_composite = false
    swirl_fields = nothing
    sm = sess.pipeline.surf_map!
    has_2d_delta = sm.ffd_2d !== nothing && size(st.cp_deltas_2d, 2) > 0
    if sm.ffd_tree !== nothing || sm.ffd_2d !== nothing
        eval_sm, P0 = if sm.has_ffd
            sm, sm.P0
        elseif sm.ffd_tree !== nothing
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
                sm.zone_embs_2d, sm.coord_sys, sm.mov_locals,
                sm.P0_2d, sm.n_cp_2d, sm.clamped_2d, sm.meridional_parents_3d,
                sm.child3d_par_embs_2d, sm.has_2d_parent, sm.spanwise_maps,
                sm.endwall_slides, sm.axisym_boundaries, sm.zone_2d_block_idx,
                sm.swirl_preconditioning, sm.swirl_decay_zones, sm.tm_specs
            )
            tmp_sm, P0_all
        else
            sm, zeros(Float64, 2, 0)
        end
        dP = if eval_sm.ffd_tree !== nothing
            P_def = similar(P0)
            apply_design_variables!(P_def, P0, sess.design_vars, st.alpha)
            (P_def .- P0) .+ st.cp_deltas
        elseif eval_sm.has_ffd && size(P0, 1) >= 2
            P_def = similar(P0)
            apply_design_variables!(P_def, P0, sess.design_vars, st.alpha)
            dP_full = P_def .- P0
            if size(dP_full, 2) == size(st.cp_deltas_2d, 2)
                dP_full[1:2, :] .+= st.cp_deltas_2d
            end
            dP_full
        else
            zeros(Float64, 3, size(st.cp_deltas_2d, 2))
        end
        dP_2d = if eval_sm.ffd_tree !== nothing && has_2d_delta
            copy(st.cp_deltas_2d)
        elseif eval_sm.ffd_tree === nothing && has_2d_delta
            eval_sm.has_ffd && size(dP, 1) >= 2 && size(dP, 2) == size(st.cp_deltas_2d, 2) ?
            Matrix{Float64}(@view dP[1:2, :]) : copy(st.cp_deltas_2d)
        else
            nothing
        end
        if dP_2d !== nothing && eval_sm.ffd_2d !== nothing
            m2 = copy(dP_2d)
            off2_c = 0
            for node2 in eval_sm.ffd_2d.nodes
                nt2 = size(node2.base_cp_flat, 2)
                if off2_c + nt2 <= size(m2, 2)
                    apply_face_clamping_flat!(
                        @view(m2[:, (off2_c + 1):(off2_c + nt2)]),
                        node2.n_cp, node2.clamped_faces
                    )
                end
                off2_c += nt2
            end
            dP2_cl = m2
            use_composite = eval_sm.coord_sys isa CylindricalCoordSystem && any(!iszero, m2)
        end
        use_swirl = eval_sm.swirl_preconditioning &&
                    eval_sm.coord_sys isa CylindricalCoordSystem &&
                    eval_sm.ffd_tree !== nothing
        swirl_fields = use_swirl ?
                       Vector{Union{Nothing, SwirlField{Float64}}}(nothing, length(X_surfs)) :
                       nothing
        X_surf0s = use_swirl ? [z.X_surf0 for z in sess.pipeline.zones] : nothing
        if use_composite
            # Stage 1: reference axial passage surface deformation (dP_2d = nothing).
            # Skip when 3D CP displacements are identically zero so baseline stays bit-exact
            # and Stage 2 uses the fast sparse embedding path (sub-millisecond preview).
            if eval_sm.ffd_tree !== nothing && any(!iszero, dP)
                dP_stage1 = copy(dP)
                MeshAmoeba._apply_session_cp_and_surface!(
                    X_surfs_mid, eval_sm, dP_stage1, nothing;
                    X_surf0s = X_surf0s, swirl_fields_out = swirl_fields
                )
                dP .= dP_stage1
            end
            for iz in eachindex(X_surfs)
                copyto!(X_surfs[iz], X_surfs_mid[iz])
                need_world_xsurfs || continue
                sf = swirl_fields === nothing ? nothing : swirl_fields[iz]
                sf !== nothing && apply_swirl_transform!(X_surfs[iz], sf; sign = 1.0)
                b2i = iz <= length(eval_sm.zone_2d_block_idx) ?
                      eval_sm.zone_2d_block_idx[iz] : 1
                dP2_blk = MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, b2i)
                ffd2d_blk = eval_sm.ffd_2d.nodes[b2i].block
                apply_meridional_2d_map!(
                    X_surfs[iz], ffd2d_blk, dP2_blk, eval_sm.coord_sys;
                    is_baseline = false, threaded = sess.pipeline.threaded
                )
            end
        elseif eval_sm.has_ffd || eval_sm.ffd_tree !== nothing
            if dP_2d !== nothing &&
               hasmethod(
                MeshAmoeba._apply_session_cp_and_surface!,
                Tuple{Vector{Matrix{Float64}}, typeof(eval_sm), Matrix{Float64},
                    Matrix{Float64}}
            )
                MeshAmoeba._apply_session_cp_and_surface!(
                    X_surfs_mid, eval_sm, dP, dP_2d;
                    X_surf0s = X_surf0s, swirl_fields_out = swirl_fields
                )
            elseif eval_sm.ffd_tree !== nothing || eval_sm.has_ffd
                MeshAmoeba._apply_session_cp_and_surface!(
                    X_surfs_mid, eval_sm, dP;
                    X_surf0s = X_surf0s, swirl_fields_out = swirl_fields
                )
            end
            for iz in eachindex(X_surfs)
                copyto!(X_surfs[iz], X_surfs_mid[iz])
                sf = swirl_fields === nothing ? nothing : swirl_fields[iz]
                sf !== nothing && apply_swirl_transform!(X_surfs[iz], sf; sign = 1.0)
            end
        elseif eval_sm.ffd_2d !== nothing && dP2_cl !== nothing
            # Standalone non-cylindrical 2D FFD with zero design variables.
            if any(!iszero, dP2_cl)
                for iz in eachindex(X_surfs)
                    emb2 = eval_sm.zone_embs_2d[iz]
                    emb2 === nothing && continue
                    b2i = iz <= length(eval_sm.zone_2d_block_idx) ?
                          eval_sm.zone_2d_block_idx[iz] : 1
                    d2_pts = zeros(Float64, 2, size(X_surfs[iz], 2))
                    eval_ffd_displacement!(
                        d2_pts,
                        MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, b2i),
                        emb2
                    )
                    MeshAmoeba._apply_2d_displacement_to_surface!(
                        X_surfs[iz], d2_pts, eval_sm.mov_locals[iz], eval_sm.coord_sys
                    )
                end
                for iz in eachindex(eval_sm.spanwise_maps)
                    smap = eval_sm.spanwise_maps[iz]
                    smap === nothing && continue
                    MeshAmoeba._apply_spanwise_endwall_map!(
                        X_surfs[iz], smap,
                        MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, smap.block_idx_2d)
                    )
                end
                for iz in eachindex(eval_sm.endwall_slides)
                    for slide in eval_sm.endwall_slides[iz]
                        MeshAmoeba._apply_auto_endwall_slide!(
                            X_surfs[iz], slide,
                            MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, slide.block_idx_2d)
                        )
                    end
                end
                for iz in eachindex(eval_sm.axisym_boundaries)
                    for bnd in eval_sm.axisym_boundaries[iz]
                        MeshAmoeba._apply_axisym_boundary!(
                            X_surfs[iz], bnd,
                            MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, bnd.block_idx_2d)
                        )
                    end
                end
            end
            for iz in eachindex(X_surfs)
                copyto!(X_surfs_mid[iz], X_surfs[iz])
            end
        end
        if cfg !== nothing && cfg.ffd !== nothing
            k3 = 0
            off2 = 0
            for b in cfg.ffd.blocks
                if b.dim == 3 && eval_sm.ffd_tree !== nothing
                    k3 += 1
                    off = eval_sm.cp_offsets[k3]
                    nt = prod(b.n_cp)
                    p_mat = P0[:, (off + 1):(off + nt)] .+ dP[:, (off + 1):(off + nt)]
                    p2 = k3 <= length(eval_sm.meridional_parents_3d) ?
                         eval_sm.meridional_parents_3d[k3] : 0
                    if use_composite && p2 > 0
                        ffd2d_blk = eval_sm.ffd_2d.nodes[p2].block
                        dP2_blk = MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, p2)
                        if any(!iszero, dP2_blk)
                            apply_meridional_2d_map!(
                                p_mat, ffd2d_blk, dP2_blk, eval_sm.coord_sys;
                                threaded = false
                            )
                        end
                    end
                    pts = _mat_to_pts(p_mat)
                    k3 == 1 && (cp_pts = pts)
                    push!(block_pts, pts)
                elseif b.dim == 2 && dP2_cl !== nothing
                    nt2 = prod(b.n_cp)
                    base2 = _block_base_cp_flat(b)
                    if off2 + nt2 <= size(dP2_cl, 2)
                        push!(block_pts, _mat_to_pts(base2 .+
                                                     dP2_cl[:, (off2 + 1):(off2 + nt2)]))
                    else
                        push!(block_pts, _mat_to_pts(base2))
                    end
                    off2 += nt2
                else
                    push!(block_pts, _mat_to_pts(_block_base_cp_flat(b)))
                end
            end
        elseif eval_sm.ffd_tree !== nothing
            off = eval_sm.cp_offsets[1]
            nt = prod(eval_sm.n_cps[1])
            p_mat = P0[:, (off + 1):(off + nt)] .+ dP[:, (off + 1):(off + nt)]
            p2 = !isempty(eval_sm.meridional_parents_3d) ?
                 eval_sm.meridional_parents_3d[1] : 0
            if use_composite && p2 > 0
                ffd2d_blk = eval_sm.ffd_2d.nodes[p2].block
                dP2_blk = MeshAmoeba._slice_dP2(dP2_cl, eval_sm.ffd_2d, p2)
                if any(!iszero, dP2_blk)
                    apply_meridional_2d_map!(
                        p_mat, ffd2d_blk, dP2_blk, eval_sm.coord_sys; threaded = false
                    )
                end
            end
            cp_pts = _mat_to_pts(p_mat)
        end
    elseif cfg !== nothing && cfg.ffd !== nothing
        for b in cfg.ffd.blocks
            push!(block_pts, _mat_to_pts(_block_base_cp_flat(b)))
        end
    end
    return X_surfs, X_surfs_mid, dP2_cl, use_composite, cp_pts, block_pts, swirl_fields
end

function _compute_deformed_surfaces(st::GUIState)
    X_surfs, _, _, _, cp_pts, block_pts, _ = _compute_deformed_surfaces_staged(st)
    return X_surfs, cp_pts, block_pts
end

function _eval_surface_fast_unlocked!(
        st::GUIState;
        run_preview::Bool = true,
        need_world_xsurfs::Bool = true,
        mark_volume_stale::Bool = true
)
    t0 = time_ns()
    sess = st.session
    need_xs = need_world_xsurfs &&
              (st.config !== nothing && !isempty(st.config.constraints))
    X_surfs, X_surfs_mid, dP2_cl, use_composite,
    cp_pts, block_pts, swirl_fields = _compute_deformed_surfaces_staged(
        st; need_world_xsurfs = need_xs
    )
    if sess.ffd_tree !== nothing
        st.cp_coords = cp_pts
    end
    st.cp_block_coords = block_pts
    all_zero = all(iszero, st.alpha) && all(iszero, st.cp_deltas) &&
               all(iszero, st.cp_deltas_2d)
    if use_composite
        sm = sess.pipeline.surf_map!
        _ensure_2d_embs!(st.surf_2d_embs, [sc.verts0 for sc in st.surfaces], sm)
        for iz in eachindex(st.surfaces)
            sc = st.surfaces[iz]
            copyto!(sc.verts, sc.verts0)
            Xm = X_surfs_mid[iz]
            @inbounds for k in eachindex(sc.surf_map_indices)
                si = sc.surf_map_indices[k]
                if si > 0
                    sc.verts[1, k] = Xm[1, si]
                    sc.verts[2, k] = Xm[2, si]
                    sc.verts[3, k] = Xm[3, si]
                end
            end
        end
        if run_preview && st.preview_idwarp
            _eval_surface_idwarp_preview!(st, X_surfs_mid)
        end
        # Stage 2: restore mean swirl (if enabled) before pushing forward ALL surface
        # vertices (Blade, Hub, Shroud, Periodic, Inlet, Outlet, Internal) through the
        # smooth ambient 2D cylindrical flowpath mapping.
        for iz in eachindex(st.surfaces)
            sc = st.surfaces[iz]
            sf = swirl_fields === nothing ? nothing : swirl_fields[iz]
            sf !== nothing && apply_swirl_transform!(sc.verts, sf; sign = 1.0)
            b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
            dP2_blk = MeshAmoeba._slice_dP2(dP2_cl, sm.ffd_2d, b2i)
            ffd2d_blk = sm.ffd_2d.nodes[b2i].block
            is_base = (X_surfs_mid[iz] == sess.pipeline.zones[iz].X_surf0) &&
                      (sf === nothing)
            bemb = iz <= length(st.surf_2d_embs) ? st.surf_2d_embs[iz] : nothing
            apply_meridional_2d_map!(
                sc.verts, ffd2d_blk, dP2_blk, sm.coord_sys;
                base_emb = bemb, is_baseline = is_base,
                threaded = sess.pipeline.threaded
            )
        end
    else
        do_swirl_preview = run_preview && st.preview_idwarp && st.session !== nothing &&
                           !all_zero && swirl_fields !== nothing &&
                           any(!isnothing, swirl_fields)
        for iz in eachindex(st.surfaces)
            sc = st.surfaces[iz]
            sf = do_swirl_preview ? swirl_fields[iz] : nothing
            if do_swirl_preview && sf !== nothing
                copyto!(sc.verts, sc.verts0)
                Xs = X_surfs_mid[iz]
                @inbounds for k in eachindex(sc.surf_map_indices)
                    si = sc.surf_map_indices[k]
                    if si > 0
                        sc.verts[1, k] = Xs[1, si]
                        sc.verts[2, k] = Xs[2, si]
                        sc.verts[3, k] = Xs[3, si]
                    end
                end
            else
                if all_zero || !st.preview_idwarp
                    if all_zero
                        copyto!(sc.verts, sc.verts0)
                    else
                        @inbounds for k in eachindex(sc.surf_map_indices)
                            if sc.surf_map_indices[k] == 0
                                sc.verts[1, k] = sc.verts0[1, k]
                                sc.verts[2, k] = sc.verts0[2, k]
                                sc.verts[3, k] = sc.verts0[3, k]
                            end
                        end
                    end
                end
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
        end
        if do_swirl_preview
            _eval_surface_idwarp_preview!(st, X_surfs_mid)
            for iz in eachindex(st.surfaces)
                sf = swirl_fields[iz]
                sf !== nothing &&
                    apply_swirl_transform!(st.surfaces[iz].verts, sf; sign = 1.0)
            end
        elseif run_preview && st.preview_idwarp && st.session !== nothing && !all_zero
            _eval_surface_idwarp_preview!(st, X_surfs)
        end
    end
    st.constraints_stale = true
    mark_volume_stale && st.last_quality !== nothing && (st.volume_stale = true)
    return (time_ns() - t0) / 1.0e6, X_surfs
end

"""
    eval_surface_fast!(st::GUIState; run_preview = false, mark_volume_stale = true) -> Float64

Fast surface-only evaluation skipping geometric constraints and marking
`st.constraints_stale = true`. Preserves existing `:free` vertex positions when
`run_preview == false` so continuous dragging stays at 60 FPS without snapping back.
Set `mark_volume_stale = false` when toggling preview display only without altering
deformation parameters. Caller must hold `st.lock`.
"""
function eval_surface_fast!(
        st::GUIState; run_preview::Bool = false, mark_volume_stale::Bool = true
)::Float64
    (st.session === nothing || st.config === nothing) && return 0.0
    ms, _ = _eval_surface_fast_unlocked!(
        st;
        run_preview = run_preview,
        need_world_xsurfs = false,
        mark_volume_stale = mark_volume_stale
    )
    return ms
end

"""
    eval_surface_and_constraints!(st::GUIState; run_preview = true) -> Float64

Evaluate FFD displacements, update cached surface coordinates (plus lightweight `:free`
surface IDWarp preview when `run_preview && st.preview_idwarp`), and refresh constraint
violation telemetry. Returns elapsed wall time in milliseconds. Caller must hold `st.lock`.
"""
function eval_surface_and_constraints!(st::GUIState; run_preview::Bool = true)::Float64
    (st.session === nothing || st.config === nothing) && return 0.0
    t0 = time_ns()
    _, X_surfs = _eval_surface_fast_unlocked!(st; run_preview = run_preview)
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

function _build_2d_parent_inv_ctx(st::GUIState, block_index::Int)
    sess = st.session
    cfg = st.config
    (sess === nothing || cfg === nothing || cfg.ffd === nothing) && return nothing
    sm = sess.pipeline.surf_map!
    (sm.ffd_tree === nothing || sm.ffd_2d === nothing || !sm.has_2d_parent ||
     !(sm.coord_sys isa CylindricalCoordSystem) || isempty(st.cp_deltas_2d)) &&
        return nothing
    nid = 0
    for i in 1:block_index
        cfg.ffd.blocks[i].dim == 3 && (nid += 1)
    end
    (1 <= nid <= length(sm.meridional_parents_3d)) || return nothing
    p2 = sm.meridional_parents_3d[nid]
    p2 > 0 || return nothing
    dP2_cl = copy(st.cp_deltas_2d)
    off2_cl = 0
    for node2 in sm.ffd_2d.nodes
        nt2 = size(node2.base_cp_flat, 2)
        if off2_cl + nt2 <= size(dP2_cl, 2)
            apply_face_clamping_flat!(
                @view(dP2_cl[:, (off2_cl + 1):(off2_cl + nt2)]),
                node2.n_cp, node2.clamped_faces
            )
        end
        off2_cl += nt2
    end
    dP2_blk = Matrix{Float64}(MeshAmoeba._slice_dP2(dP2_cl, sm.ffd_2d, p2))
    any(!iszero, dP2_blk) || return nothing
    ffd2d_blk = sm.ffd_2d.nodes[p2].block
    def_blk = MeshAmoeba._build_deformed_ffd2d(ffd2d_blk, dP2_blk)
    seed_tree, seed_pts, seed_xis = MeshAmoeba._build_coarse_seed_tree(def_blk)
    return (
        ffd2d_blk = ffd2d_blk,
        dP2_blk = dP2_blk,
        def_blk = def_blk,
        seed_tree = seed_tree,
        seed_pts = seed_pts,
        seed_xis = seed_xis,
        cs = sm.coord_sys
    )
end

function _set_single_cp_delta!(
        st::GUIState, cp_index::Int, delta;
        block_index::Int = 1,
        p0_3d::Union{Nothing, Matrix{Float64}} = nothing,
        pdef_3d::Union{Nothing, Matrix{Float64}} = nothing,
        pdef_2d::Union{Nothing, Matrix{Float64}} = nothing,
        inv_ctx = nothing,
        world_space::Bool = false
)
    sess = st.session
    cfg = st.config
    (cfg !== nothing && cfg.ffd !== nothing && !isempty(cfg.ffd.blocks)) ||
        throw(ArgumentError("No active FFD block loaded."))
    (1 <= block_index <= length(cfg.ffd.blocks)) ||
        throw(ArgumentError("`block_index` ($block_index) out of range."))
    blk = cfg.ffd.blocks[block_index]
    blk_ncp = prod(blk.n_cp)
    (1 <= cp_index <= blk_ncp) ||
        throw(ArgumentError("`cp_index` ($cp_index) outside 1:$blk_ncp for block $block_index."))
    if blk.dim == 2
        (sess !== nothing && sess.ffd_2d !== nothing) ||
            throw(ArgumentError("No active 2D FFD block loaded."))
        length(delta) == 2 || throw(ArgumentError("2D `delta` must have 2 components."))
        d1, d2 = Float64(delta[1]), Float64(delta[2])
        (isfinite(d1) && isfinite(d2)) ||
            throw(ArgumentError("`delta` components must be finite."))
        off2 = _global_2d_cp_offset(cfg, block_index)
        gidx = off2 + cp_index
        n_cp2 = size(st.cp_deltas_2d, 2)
        (1 <= gidx <= n_cp2) ||
            throw(ArgumentError("Global 2D CP index ($gidx) outside 1:$n_cp2."))
        dv_d1 = 0.0
        dv_d2 = 0.0
        sm = sess.pipeline.surf_map!
        if sm.ffd_tree === nothing && sm.has_ffd && size(sm.P0, 1) >= 2 &&
           size(sm.P0, 2) == n_cp2
            P_def = if pdef_2d !== nothing
                pdef_2d
            else
                buf = similar(sm.P0)
                apply_design_variables!(buf, sm.P0, sess.design_vars, st.alpha)
                buf
            end
            dv_d1 = P_def[1, gidx] - sm.P0[1, gidx]
            dv_d2 = P_def[2, gidx] - sm.P0[2, gidx]
        end
        st.cp_deltas_2d[1, gidx] = d1 - dv_d1
        st.cp_deltas_2d[2, gidx] = d2 - dv_d2
    else
        (sess !== nothing && sess.ffd_tree !== nothing) ||
            throw(ArgumentError("No active 3D FFD block loaded."))
        length(delta) == 3 || throw(ArgumentError("`delta` must have 3 components."))
        d1, d2, d3 = Float64(delta[1]), Float64(delta[2]), Float64(delta[3])
        (isfinite(d1) && isfinite(d2) && isfinite(d3)) ||
            throw(ArgumentError("`delta` components must be finite."))
        off = _global_3d_cp_offset(cfg, block_index)
        gidx = off + cp_index
        n_cp = size(st.cp_deltas, 2)
        (1 <= gidx <= n_cp) ||
            throw(ArgumentError("Global CP index ($gidx) outside 1:$n_cp."))
        P0_all = p0_3d !== nothing ? p0_3d :
                 reduce(hcat, (n.base_cp_flat for n in sess.ffd_tree.nodes))
        P_def = if pdef_3d !== nothing
            pdef_3d
        else
            buf = similar(P0_all)
            apply_design_variables!(buf, P0_all, sess.design_vars, st.alpha)
            buf
        end
        r1, r2, r3 = d1, d2, d3
        if world_space
            ctx = inv_ctx !== nothing ? inv_ctx :
                  _build_2d_parent_inv_ctx(st, block_index)
            if ctx !== nothing
                p0_pt = SVector{3, Float64}(
                    P0_all[1, gidx], P0_all[2, gidx], P0_all[3, gidx]
                )
                xw = p0_pt + SVector{3, Float64}(d1, d2, d3)
                xr = invert_meridional_2d_point(
                    ctx.ffd2d_blk, ctx.dP2_blk, ctx.cs, xw;
                    ffd2d_def = ctx.def_blk,
                    seed_tree = ctx.seed_tree,
                    seed_pts = ctx.seed_pts,
                    seed_xis = ctx.seed_xis
                )
                dr = xr - p0_pt
                r1, r2, r3 = dr[1], dr[2], dr[3]
            end
        end
        st.cp_deltas[1, gidx] = r1 - (P_def[1, gidx] - P0_all[1, gidx])
        st.cp_deltas[2, gidx] = r2 - (P_def[2, gidx] - P0_all[2, gidx])
        st.cp_deltas[3, gidx] = r3 - (P_def[3, gidx] - P0_all[3, gidx])
    end
    return nothing
end

function _apply_cp_delta_unlocked!(
        st::GUIState, cp_index::Int, delta;
        eval_constraints::Bool = true, block_index::Int = 1,
        run_preview::Bool = eval_constraints,
        world_space::Bool = false
)::Float64
    _set_single_cp_delta!(
        st, cp_index, delta;
        block_index = block_index, world_space = world_space
    )
    return eval_constraints ?
           eval_surface_and_constraints!(st; run_preview = run_preview) :
           eval_surface_fast!(st; run_preview = run_preview)
end

function _apply_cp_deltas_batch_unlocked!(
        st::GUIState, updates;
        eval_constraints::Bool = true, block_index::Int = 1,
        run_preview::Bool = eval_constraints,
        world_space::Bool = false
)::Float64
    isempty(updates) && return 0.0
    sess = st.session
    cfg = st.config
    (cfg !== nothing && cfg.ffd !== nothing && !isempty(cfg.ffd.blocks)) ||
        throw(ArgumentError("No active FFD block loaded."))
    (1 <= block_index <= length(cfg.ffd.blocks)) ||
        throw(ArgumentError("`block_index` ($block_index) out of range."))
    # Hoist DV evaluation and optional 2D-parent inverse context once for the batch.
    p0_3d = nothing
    pdef_3d = nothing
    pdef_2d = nothing
    inv_ctx = (world_space && cfg.ffd.blocks[block_index].dim == 3) ?
              _build_2d_parent_inv_ctx(st, block_index) : nothing
    if sess !== nothing
        if sess.ffd_tree !== nothing
            p0_3d = reduce(hcat, (n.base_cp_flat for n in sess.ffd_tree.nodes))
            pdef_3d = similar(p0_3d)
            apply_design_variables!(pdef_3d, p0_3d, sess.design_vars, st.alpha)
        elseif sess.pipeline.surf_map!.has_ffd &&
               size(sess.pipeline.surf_map!.P0, 1) >= 2 &&
               size(sess.pipeline.surf_map!.P0, 2) == size(st.cp_deltas_2d, 2)
            pdef_2d = similar(sess.pipeline.surf_map!.P0)
            apply_design_variables!(
                pdef_2d, sess.pipeline.surf_map!.P0, sess.design_vars, st.alpha
            )
        end
    end
    saved_3d = copy(st.cp_deltas)
    saved_2d = copy(st.cp_deltas_2d)
    try
        for u in updates
            u isa AbstractDict ||
                throw(ArgumentError("Each update entry must be a mapping."))
            _set_single_cp_delta!(
                st, Int(u["cp_index"]), u["delta"];
                block_index = block_index,
                p0_3d = p0_3d, pdef_3d = pdef_3d, pdef_2d = pdef_2d,
                inv_ctx = inv_ctx, world_space = world_space
            )
        end
    catch
        copyto!(st.cp_deltas, saved_3d)
        copyto!(st.cp_deltas_2d, saved_2d)
        rethrow()
    end
    return eval_constraints ?
           eval_surface_and_constraints!(st; run_preview = run_preview) :
           eval_surface_fast!(st; run_preview = run_preview)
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
        preserve_baselines::Bool = true,
        preserve_cp_deltas::Bool = false,
        invalidate_volume::Bool = false
)
    validate_config(new_cfg)
    snap = st.config === nothing ? nothing : _capture_history_snapshot(st)
    saved_cp_deltas = preserve_cp_deltas ? copy(st.cp_deltas) : nothing
    saved_cp_deltas_2d = preserve_cp_deltas ? copy(st.cp_deltas_2d) : nothing
    saved_last_quality = preserve_cp_deltas ? st.last_quality : nothing
    saved_vol_stale = preserve_cp_deltas ?
                      (invalidate_volume ? (st.last_quality !== nothing) :
                       st.volume_stale) :
                      false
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
    restored_cp = false
    if saved_cp_deltas !== nothing && size(st.cp_deltas) == size(saved_cp_deltas)
        copyto!(st.cp_deltas, saved_cp_deltas)
        restored_cp = true
    end
    if saved_cp_deltas_2d !== nothing && size(st.cp_deltas_2d) == size(saved_cp_deltas_2d)
        copyto!(st.cp_deltas_2d, saved_cp_deltas_2d)
        restored_cp = true
    end
    if restored_cp
        eval_surface_and_constraints!(st)
        st.last_quality = saved_last_quality
        st.volume_stale = saved_vol_stale
    end
    snap !== nothing && _commit_undo_snapshot!(st, snap)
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
        _commit_validated_config!(
            st, new_cfg; preserve_alpha = true, preserve_cp_deltas = true
        )
    end
end
