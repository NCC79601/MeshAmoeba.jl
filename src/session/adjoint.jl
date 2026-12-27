function _apply_geom_only!(
        X_surfs::Vector{Matrix{T}},
        geom::_SessionGeomCore{T},
        dP::Matrix{T}
)::Nothing where {T <: AbstractFloat}
    _apply_session_cp_and_surface!(X_surfs, geom, dP)
    return nothing
end

function _session_surf_jvp!(
        X_surfs::Vector{Matrix{T}},
        dX_surfs::Vector{Matrix{T}},
        sm::_SessionSurfMap{T},
        zones::Tuple,
        alpha::Vector{T},
        dalpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    _copy_zone_surfs!(X_surfs, zones)
    for i in eachindex(dX_surfs)
        fill!(dX_surfs[i], zero(T))
    end
    sm.has_ffd || return nothing
    dP = zeros(T, size(sm.P0))
    ddP = zeros(T, size(sm.P0))
    Enzyme.autodiff(
        Enzyme.Forward,
        _eval_dvs_to_dP!,
        Duplicated(dP, ddP),
        Const(sm.P0),
        Const(sm.dvs),
        Duplicated(alpha, dalpha)
    )
    geom = _geom_core(sm)
    Enzyme.autodiff(
        Enzyme.Forward,
        _apply_geom_only!,
        Duplicated(X_surfs, dX_surfs),
        Const(geom),
        Duplicated(dP, ddP)
    )
    return nothing
end

function _session_surf_vjp!(
        d_alpha::AbstractVector{T},
        sm::_SessionSurfMap{T},
        X_surf0s::Vector{Matrix{T}},
        alpha::Vector{T},
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}}
)::Nothing where {T <: AbstractFloat}
    fill!(d_alpha, zero(T))
    sm.has_ffd || return nothing
    dP = zeros(T, size(sm.P0))
    _eval_dvs_to_dP!(dP, sm.P0, sm.dvs, alpha)
    dP_bar = zeros(T, size(sm.P0))
    X_work = [copy(x0) for x0 in X_surf0s]
    dX_work = [Matrix{T}(xb) for xb in X_surf_bars]
    geom = _geom_core(sm)
    Enzyme.autodiff(
        Enzyme.Reverse,
        _apply_geom_only!,
        Duplicated(X_work, dX_work),
        Const(geom),
        Duplicated(dP, dP_bar)
    )
    dP_dummy = zeros(T, size(sm.P0))
    a_bar = zeros(T, length(alpha))
    Enzyme.autodiff(
        Enzyme.Reverse,
        _eval_dvs_to_dP!,
        Duplicated(dP_dummy, dP_bar),
        Const(sm.P0),
        Const(sm.dvs),
        Duplicated(alpha, a_bar)
    )
    copyto!(d_alpha, a_bar)
    return nothing
end

function _pipeline_surf_jvp!(
        X_surfs::Vector{Matrix{T}},
        dX_surfs::Vector{Matrix{T}},
        pipeline::DeformationPipeline{T, <:_SessionSurfMap{T}},
        alpha::Vector{T},
        dalpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    return _session_surf_jvp!(
        X_surfs, dX_surfs, pipeline.surf_map!, pipeline.zones, alpha, dalpha
    )
end

function surface_vjp!(
        d_alpha::AbstractVector{T},
        pipeline::DeformationPipeline{T, <:_SessionSurfMap{T}},
        alpha::AbstractVector{T},
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}}
)::Nothing where {T <: AbstractFloat}
    _validate_surf_buffers(X_surf_bars, pipeline.zones, "X_surf_bars")
    X_surf0s = Matrix{T}[z.X_surf0 for z in pipeline.zones]
    return _session_surf_vjp!(
        d_alpha, pipeline.surf_map!, X_surf0s, collect(T, alpha), X_surf_bars
    )
end

# --- Unified Flowpath Split-Stage Forward & Reverse AD Helpers ---

function _flowpath_stage0_jvp!(
        dP3::Matrix{T}, dP2::Matrix{T}, ddP3::Matrix{T}, ddP2::Matrix{T},
        sm, alpha::Vector{T}, dalpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    fill!(dP3, zero(T))
    fill!(dP2, zero(T))
    fill!(ddP3, zero(T))
    fill!(ddP2, zero(T))
    if sm.has_ffd
        dP_raw = zeros(T, size(sm.P0))
        ddP_raw = zeros(T, size(sm.P0))
        Enzyme.autodiff(
            Enzyme.Forward, _eval_dvs_to_dP!,
            Duplicated(dP_raw, ddP_raw), Const(sm.P0), Const(sm.dvs),
            Duplicated(alpha, dalpha)
        )
        if sm.ffd_tree !== nothing
            copyto!(dP3, dP_raw)
            copyto!(ddP3, ddP_raw)
        elseif sm.ffd_2d !== nothing && size(dP_raw, 1) >= 2
            nt2 = min(size(dP_raw, 2), size(dP2, 2))
            @views dP2[:, 1:nt2] .= dP_raw[1:2, 1:nt2]
            @views ddP2[:, 1:nt2] .= ddP_raw[1:2, 1:nt2]
        end
    end
    if sm.ffd_2d !== nothing
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(dP2[:, (off2 + 1):(off2 + nt2)]), node2.n_cp, node2.clamped_faces
            )
            apply_face_clamping_flat!(
                @view(ddP2[:, (off2 + 1):(off2 + nt2)]), node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
    end
    return nothing
end

function _flowpath_stage0_vjp!(
        alpha_bar::Vector{T}, sm, alpha::Vector{T},
        dP3_bar::Matrix{T}, dP2_bar::Matrix{T}
)::Nothing where {T <: AbstractFloat}
    fill!(alpha_bar, zero(T))
    sm.has_ffd || return nothing
    dP_raw = zeros(T, size(sm.P0))
    dP_bar = zeros(T, size(sm.P0))
    if sm.ffd_tree !== nothing
        copyto!(dP_bar, dP3_bar)
    elseif sm.ffd_2d !== nothing && size(dP_bar, 1) >= 2
        dP2_c = copy(dP2_bar)
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(dP2_c[:, (off2 + 1):(off2 + nt2)]), node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
        nt2 = min(size(dP_bar, 2), size(dP2_c, 2))
        @views dP_bar[1:2, 1:nt2] .= dP2_c[:, 1:nt2]
    end
    Enzyme.autodiff(
        Enzyme.Reverse, _eval_dvs_to_dP!,
        Duplicated(dP_raw, dP_bar), Const(sm.P0), Const(sm.dvs),
        Duplicated(alpha, alpha_bar)
    )
    return nothing
end

function _flowpath_session_jvp!(
        dX_vols::AbstractVector{<:AbstractMatrix{T}},
        dg_out::AbstractVector{T},
        session::DeformationSession{T},
        alpha::Vector{T},
        dalpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    sm = session.pipeline.surf_map!
    zones = session.pipeline.zones
    nz = length(zones)
    X_surf0s = Matrix{T}[z.X_surf0 for z in zones]
    n3 = sm.ffd_tree === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_tree.nodes; init = 0)
    n2 = sm.ffd_2d === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_2d.nodes; init = 0)
    dP3 = zeros(T, 3, n3)
    ddP3 = zeros(T, 3, n3)
    dP2 = zeros(T, 2, n2)
    ddP2 = zeros(T, 2, n2)
    _flowpath_stage0_jvp!(dP3, dP2, ddP3, ddP2, sm, alpha, dalpha)

    X_surfs_ref = [copy(x0) for x0 in X_surf0s]
    dX_surfs_ref = [zeros(T, size(x0)) for x0 in X_surf0s]
    if sm.ffd_tree !== nothing
        Enzyme.autodiff(
            Enzyme.Forward, _apply_geom_only!,
            Duplicated(X_surfs_ref, dX_surfs_ref),
            Const(_geom_core(sm)), Duplicated(dP3, ddP3)
        )
    end

    X_surfs_w = session.n_constraints > 0 ? [copy(x0) for x0 in X_surf0s] : Matrix{T}[]
    dX_surfs_w = session.n_constraints > 0 ? [zeros(T, size(x0)) for x0 in X_surf0s] :
                 Matrix{T}[]
    threaded = session.pipeline.threaded

    for iz in 1:nz
        plan = sm.flowpath_plans[iz]
        if plan === nothing
            _volume_jvp_zones!(
                dX_vols[iz:iz], session.pipeline.X_vol_bufs[iz:iz],
                X_surfs_ref[iz:iz], dX_surfs_ref[iz:iz],
                (zones[iz],), session.pipeline.method, threaded, Val(1)
            )
            if session.n_constraints > 0
                copyto!(X_surfs_w[iz], X_surfs_ref[iz])
                copyto!(dX_surfs_w[iz], dX_surfs_ref[iz])
            end
            continue
        end
        cp_def_2d = copy(plan.cp0_2d)
        dcp_def_2d = zeros(T, size(plan.cp0_2d))
        has_2d_def = sm.ffd_2d !== nothing && plan.has_2d_ffd
        if has_2d_def
            b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
            nu2, nv2 = size(plan.cp0_2d, 2), size(plan.cp0_2d, 3)
            cp_def_2d .+= reshape(Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i)), 2, nu2, nv2)
            copyto!(
                dcp_def_2d, reshape(Matrix{T}(_slice_dP2(ddP2, sm.ffd_2d, b2i)), 2, nu2, nv2)
            )
        end
        # Keep Stage B active in AD whenever this zone owns coupled 3D blocks so α=0 is exact.
        has_3d_res = plan.has_blade && plan.idw_topo !== nothing &&
                     sm.ffd_tree !== nothing && !isempty(sm.zone_3d_block_ids[iz])
        np = plan.psi_nu * plan.psi_nh
        nb = length(plan.blade_verts)
        nt = plan.idw_topo === nothing ? 0 : n_tree_nodes(plan.idw_topo.tree)
        c_psi = zeros(T, np)
        dc_psi = zeros(T, np)
        Q_surf_res = copy(plan.q_surf0)
        dQ_surf_res = zeros(T, size(plan.q_surf0))
        b_surf_res = zeros(SVector{3, T}, nb)
        db_surf_res = zeros(SVector{3, T}, nb)
        b_tree_res = zeros(SVector{3, T}, nt)
        db_tree_res = zeros(SVector{3, T}, nt)
        if has_3d_res
            bl_locals = sm.zone_blade_surf_locals[iz]
            X_bl = X_surfs_ref[iz][:, bl_locals]
            dX_bl = dX_surfs_ref[iz][:, bl_locals]
            ift_c = _build_blade_ift_cache(plan, X_bl)
            Enzyme.autodiff(
                Enzyme.Forward, _flowpath_blade_to_state_ift!,
                Duplicated(c_psi, dc_psi),
                Duplicated(Q_surf_res, dQ_surf_res),
                Duplicated(b_surf_res, db_surf_res),
                Duplicated(b_tree_res, db_tree_res),
                Duplicated(X_bl, dX_bl),
                Const(plan), Const(ift_c)
            )
        end
        vol_idx = 1:size(zones[iz].X_vol0, 2)
        n_v = length(vol_idx)
        X_out = Matrix{T}(undef, 3, n_v)
        dX_out = zeros(T, 3, n_v)
        Q_buf = has_3d_res ? Matrix{T}(undef, 3, n_v) : Matrix{T}(undef, 3, 0)
        dQ_buf = has_3d_res ? zeros(T, 3, n_v) : zeros(T, 3, 0)
        Enzyme.autodiff(
            Enzyme.Forward, _evaluate_mesh_kernel!,
            Duplicated(X_out, dX_out),
            Duplicated(Q_buf, dQ_buf),
            Const(plan),
            Duplicated(cp_def_2d, dcp_def_2d),
            Duplicated(c_psi, dc_psi),
            Duplicated(Q_surf_res, dQ_surf_res),
            Duplicated(b_surf_res, db_surf_res),
            Duplicated(b_tree_res, db_tree_res),
            Const(has_3d_res), Const(has_2d_def),
            Const(vol_idx), Const(threaded), Const(false)
        )
        pcs = session.post_volume_constraints[iz]
        if !isempty(pcs)
            Enzyme.autodiff(
                Enzyme.Forward, _post_vol_zone!, Duplicated(X_out, dX_out), Const(pcs)
            )
        end
        ps_plan = session.post_smoothing_plans[iz]
        if ps_plan !== nothing && session.post_smoothing_options.enabled
            XA_out = copy(X_out)
            dXA_out = copy(dX_out)
            if ps_plan.slide_surf !== nothing
                Enzyme.autodiff(
                    Enzyme.Forward, _post_smooth_kernel_slide!,
                    Duplicated(X_out, dX_out),
                    Duplicated(XA_out, dXA_out),
                    Duplicated(cp_def_2d, dcp_def_2d),
                    Const(ps_plan),
                    Const(session.post_smoothing_options)
                )
            else
                Enzyme.autodiff(
                    Enzyme.Forward, _post_smooth_kernel!,
                    Duplicated(X_out, dX_out),
                    Duplicated(XA_out, dXA_out),
                    Const(ps_plan),
                    Const(session.post_smoothing_options)
                )
            end
        end
        copyto!(dX_vols[iz], dX_out)
        if session.n_constraints > 0
            s_idx = sm.zone_s2v[iz]
            n_s = length(s_idx)
            if _zone_needs_ps_constraint_sync(session, iz, s_idx)
                X_surfs_w[iz] = X_out[:, s_idx]
                dX_surfs_w[iz] = dX_out[:, s_idx]
            else
                Xs_out = Matrix{T}(undef, 3, n_s)
                dXs_out = zeros(T, 3, n_s)
                Qs_buf = has_3d_res ? Matrix{T}(undef, 3, n_s) : Matrix{T}(undef, 3, 0)
                dQs_buf = has_3d_res ? zeros(T, 3, n_s) : zeros(T, 3, 0)
                Enzyme.autodiff(
                    Enzyme.Forward, _evaluate_mesh_kernel!,
                    Duplicated(Xs_out, dXs_out),
                    Duplicated(Qs_buf, dQs_buf),
                    Const(plan),
                    Duplicated(cp_def_2d, dcp_def_2d),
                    Duplicated(c_psi, dc_psi),
                    Duplicated(Q_surf_res, dQ_surf_res),
                    Duplicated(b_surf_res, db_surf_res),
                    Duplicated(b_tree_res, db_tree_res),
                    Const(has_3d_res), Const(has_2d_def),
                    Const(s_idx), Const(threaded), Const(false)
                )
                X_surfs_w[iz] = Xs_out
                dX_surfs_w[iz] = dXs_out
            end
        end
    end

    if session.n_constraints > 0
        g_buf = zeros(T, session.n_constraints)
        dg_buf = zeros(T, session.n_constraints)
        Enzyme.autodiff(
            Enzyme.Forward, _eval_session_cs_only!,
            Duplicated(g_buf, dg_buf),
            Duplicated(X_surfs_w, dX_surfs_w),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
        copyto!(dg_out, dg_buf)
    end
    return nothing
end

function _flowpath_session_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        alpha::Vector{T},
        X_vol_bars::Union{Nothing, AbstractVector{<:AbstractMatrix{T}}},
        g_bar::Union{Nothing, AbstractVector{T}}
)::Nothing where {T <: AbstractFloat}
    sm = session.pipeline.surf_map!
    zones = session.pipeline.zones
    nz = length(zones)
    X_surf0s = Matrix{T}[z.X_surf0 for z in zones]
    n3 = sm.ffd_tree === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_tree.nodes; init = 0)
    n2 = sm.ffd_2d === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_2d.nodes; init = 0)
    dP3 = zeros(T, 3, n3)
    dP2 = zeros(T, 2, n2)
    _split_session_dP!(dP3, dP2, sm, alpha)
    dP3_bar = zeros(T, 3, n3)
    dP2_bar = zeros(T, 2, n2)
    X_surfs_ref = [copy(x0) for x0 in X_surf0s]
    if sm.ffd_tree !== nothing
        _apply_geom_only!(X_surfs_ref, _geom_core(sm), copy(dP3))
    end
    X_surf_ref_bars = [zeros(T, size(x0)) for x0 in X_surf0s]
    threaded = session.pipeline.threaded

    # Pre-seed surface constraint cotangents in world space if requested.
    # For zones where constraints reference non-fixed Stage-2 vertices, solve Stage 2 ONCE
    # and reuse the saved coordinates/tape during the reverse pullback (zero duplicate solve).
    need_ps_cs = Bool[g_bar !== nothing && session.n_constraints > 0 &&
                          sm.flowpath_plans[iz] !== nothing &&
                          _zone_needs_ps_constraint_sync(session, iz, sm.zone_s2v[iz])
                      for iz in 1:nz]
    ps_cs_cache = Vector{Any}(fill(nothing, nz))
    X_surf_w_bars = Vector{Matrix{T}}(undef, nz)
    if g_bar !== nothing && session.n_constraints > 0
        X_surfs_w = [copy(x0) for x0 in X_surf0s]
        for iz in 1:nz
            plan = sm.flowpath_plans[iz]
            if plan === nothing
                copyto!(X_surfs_w[iz], X_surfs_ref[iz])
            else
                cp_def_2d, has_2d = _build_zone_cp_def_2d(plan, sm, iz, dP2)
                has_3d = _zone_has_active_3d_dP(sm, iz, dP3)
                bl_locals = sm.zone_blade_surf_locals[iz]
                X_bl = (has_3d && !isempty(bl_locals)) ? X_surfs_ref[iz][:, bl_locals] :
                       nothing
                st = FlowpathState(plan)
                update_flowpath_state!(
                    st, plan, cp_def_2d, X_bl; has_3d_res = has_3d, has_2d_def = has_2d
                )
                s_idx = sm.zone_s2v[iz]
                if need_ps_cs[iz]
                    ps_plan = session.post_smoothing_plans[iz]::PostSmoothingPlan{T}
                    n_v = size(plan.X_vol0, 2)
                    X_vol = Matrix{T}(undef, 3, n_v)
                    evaluate_mesh!(X_vol, plan, st, 1:n_v; threaded = threaded)
                    pcs = session.post_volume_constraints[iz]
                    X_pre_pcs = !isempty(pcs) ? copy(X_vol) : Matrix{T}(undef, 0, 0)
                    !isempty(pcs) && _post_vol_zone!(X_vol, pcs)
                    X_sm = similar(X_vol)
                    if ps_plan.slide_surf !== nothing && any(ps_plan.is_sliding)
                        u_st, th_st, st_sl = _post_smooth_solve_slide!(
                            X_sm, X_vol, cp_def_2d, ps_plan, session.post_smoothing_options
                        )
                        _mo_require_converged_for_ad(
                            st_sl, session.post_smoothing_options,
                            "sliding boundary reverse AD (cached)"
                        )
                        ps_cs_cache[iz] = (X_vol, X_pre_pcs, X_sm, u_st, th_st, true)
                    else
                        st_fx = _post_smooth_solve_fixed_stats!(
                            X_sm, X_vol, ps_plan, session.post_smoothing_options
                        )
                        _mo_require_converged_for_ad(
                            st_fx, session.post_smoothing_options,
                            "fixed boundary reverse AD (cached)"
                        )
                        ps_cs_cache[iz] = (X_vol, X_pre_pcs, X_sm, T[], T[], false)
                    end
                    @inbounds for (k, gv) in enumerate(s_idx)
                        X_surfs_w[iz][1, k] = X_sm[1, gv]
                        X_surfs_w[iz][2, k] = X_sm[2, gv]
                        X_surfs_w[iz][3, k] = X_sm[3, gv]
                    end
                else
                    evaluate_mesh!(X_surfs_w[iz], plan, st, s_idx; threaded = threaded)
                end
            end
            X_surf_w_bars[iz] = zeros(T, size(X_surfs_w[iz]))
        end
        g_buf = zeros(T, session.n_constraints)
        g_seed = collect(T, g_bar)
        Enzyme.autodiff(
            Enzyme.Reverse, _eval_session_cs_only!,
            Duplicated(g_buf, g_seed),
            Duplicated(X_surfs_w, X_surf_w_bars),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
    else
        for iz in 1:nz
            X_surf_w_bars[iz] = zeros(T, size(X_surf0s[iz]))
        end
    end

    for iz in 1:nz
        plan = sm.flowpath_plans[iz]
        if plan === nothing
            if X_vol_bars !== nothing
                idw_sb = [zeros(T, size(X_surf0s[iz]))]
                _volume_vjp_zones!(
                    idw_sb, [X_vol_bars[iz]], session.pipeline.X_vol_bufs[iz:iz],
                    X_surfs_ref[iz:iz], (zones[iz],), session.pipeline.method,
                    threaded, Val(1)
                )
                X_surf_ref_bars[iz] .+= idw_sb[1]
            end
            if g_bar !== nothing && session.n_constraints > 0
                X_surf_ref_bars[iz] .+= X_surf_w_bars[iz]
            end
            continue
        end
        cp_def_2d = copy(plan.cp0_2d)
        has_2d_def = sm.ffd_2d !== nothing && plan.has_2d_ffd
        b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
        nu2, nv2 = size(plan.cp0_2d, 2), size(plan.cp0_2d, 3)
        if has_2d_def
            cp_def_2d .+= reshape(Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i)), 2, nu2, nv2)
        end
        has_3d_res = plan.has_blade && plan.idw_topo !== nothing &&
                     sm.ffd_tree !== nothing && !isempty(sm.zone_3d_block_ids[iz])
        np = plan.psi_nu * plan.psi_nh
        nb = length(plan.blade_verts)
        nt = plan.idw_topo === nothing ? 0 : n_tree_nodes(plan.idw_topo.tree)
        c_psi = zeros(T, np)
        Q_surf_res = copy(plan.q_surf0)
        b_surf_res = zeros(SVector{3, T}, nb)
        b_tree_res = zeros(SVector{3, T}, nt)
        bl_locals = sm.zone_blade_surf_locals[iz]
        ift_c = nothing
        X_bl = Matrix{T}(undef, 3, nb)
        if has_3d_res
            X_bl = X_surfs_ref[iz][:, bl_locals]
            ift_c = _build_blade_ift_cache(plan, X_bl)
            _flowpath_blade_to_state_ift!(
                c_psi, Q_surf_res, b_surf_res, b_tree_res, X_bl, plan, ift_c
            )
        end
        dcp_def_bar = zeros(T, size(plan.cp0_2d))
        dc_psi_bar = zeros(T, np)
        dQ_surf_bar = zeros(T, size(plan.q_surf0))
        db_surf_bar = zeros(SVector{3, T}, nb)
        db_tree_bar = zeros(SVector{3, T}, nt)

        if X_vol_bars !== nothing || need_ps_cs[iz]
            vol_idx = 1:size(zones[iz].X_vol0, 2)
            n_v = length(vol_idx)
            X_out = Matrix{T}(undef, 3, n_v)
            Q_buf = has_3d_res ? Matrix{T}(undef, 3, n_v) : Matrix{T}(undef, 3, 0)
            dQ_buf = has_3d_res ? zeros(T, 3, n_v) : zeros(T, 3, 0)
            xv_bar = X_vol_bars !== nothing ? Matrix{T}(X_vol_bars[iz]) : zeros(T, 3, n_v)
            if need_ps_cs[iz]
                s_idx = sm.zone_s2v[iz]
                @inbounds for (k, gv) in enumerate(s_idx)
                    xv_bar[1, gv] += X_surf_w_bars[iz][1, k]
                    xv_bar[2, gv] += X_surf_w_bars[iz][2, k]
                    xv_bar[3, gv] += X_surf_w_bars[iz][3, k]
                end
            end
            pcs = session.post_volume_constraints[iz]
            ps_plan = session.post_smoothing_plans[iz]
            has_ps = ps_plan !== nothing && session.post_smoothing_options.enabled
            if need_ps_cs[iz]
                X_out, X_pre_pcs, X_sm, u_st, th_st, is_sl = ps_cs_cache[iz]
                XA_bar = zeros(T, 3, n_v)
                if is_sl
                    _mo_reverse_slide_ift!(
                        X_sm, u_st, th_st, xv_bar, X_out, XA_bar,
                        cp_def_2d, dcp_def_bar, has_2d_def, ps_plan,
                        session.post_smoothing_options
                    )
                else
                    _mo_reverse_fixed_ift!(
                        X_sm, xv_bar, X_out, XA_bar, ps_plan,
                        session.post_smoothing_options
                    )
                end
                xv_bar = XA_bar
            else
                if !isempty(pcs) || has_ps
                    _evaluate_mesh_kernel!(
                        X_out, Q_buf, plan, cp_def_2d, c_psi, Q_surf_res,
                        b_surf_res, b_tree_res, has_3d_res, has_2d_def,
                        vol_idx, threaded, threaded
                    )
                end
                X_pre_pcs = !isempty(pcs) ? copy(X_out) : Matrix{T}(undef, 0, 0)
                if !isempty(pcs)
                    _post_vol_zone!(X_out, pcs)
                end
                if has_ps
                    X_sm = Matrix{T}(undef, 3, n_v)
                    XA_bar = zeros(T, 3, n_v)
                    if ps_plan.slide_surf !== nothing
                        Enzyme.autodiff(
                            Enzyme.Reverse, _post_smooth_kernel_slide!,
                            Duplicated(X_sm, xv_bar),
                            Duplicated(X_out, XA_bar),
                            Duplicated(cp_def_2d, dcp_def_bar),
                            Const(ps_plan),
                            Const(session.post_smoothing_options)
                        )
                    else
                        Enzyme.autodiff(
                            Enzyme.Reverse, _post_smooth_kernel!,
                            Duplicated(X_sm, xv_bar),
                            Duplicated(X_out, XA_bar),
                            Const(ps_plan),
                            Const(session.post_smoothing_options)
                        )
                    end
                    xv_bar = XA_bar
                end
            end
            if !isempty(pcs)
                Enzyme.autodiff(
                    Enzyme.Reverse, _post_vol_zone!,
                    Duplicated(X_pre_pcs, xv_bar), Const(pcs)
                )
            end
            # stage_a_threaded = false guarantees zero race on dcp_def_bar & dc_psi_bar.
            Enzyme.autodiff(
                Enzyme.Reverse, _evaluate_mesh_kernel!,
                Duplicated(X_out, xv_bar),
                Duplicated(Q_buf, dQ_buf),
                Const(plan),
                Duplicated(cp_def_2d, dcp_def_bar),
                Duplicated(c_psi, dc_psi_bar),
                Duplicated(Q_surf_res, dQ_surf_bar),
                Duplicated(b_surf_res, db_surf_bar),
                Duplicated(b_tree_res, db_tree_bar),
                Const(has_3d_res), Const(has_2d_def),
                Const(vol_idx), Const(threaded), Const(false)
            )
        end
        if g_bar !== nothing && session.n_constraints > 0 && !need_ps_cs[iz]
            s_idx = sm.zone_s2v[iz]
            n_s = length(s_idx)
            Xs_out = Matrix{T}(undef, 3, n_s)
            Qs_buf = has_3d_res ? Matrix{T}(undef, 3, n_s) : Matrix{T}(undef, 3, 0)
            dQs_buf = has_3d_res ? zeros(T, 3, n_s) : zeros(T, 3, 0)
            xs_bar = copy(X_surf_w_bars[iz])
            Enzyme.autodiff(
                Enzyme.Reverse, _evaluate_mesh_kernel!,
                Duplicated(Xs_out, xs_bar),
                Duplicated(Qs_buf, dQs_buf),
                Const(plan),
                Duplicated(cp_def_2d, dcp_def_bar),
                Duplicated(c_psi, dc_psi_bar),
                Duplicated(Q_surf_res, dQ_surf_bar),
                Duplicated(b_surf_res, db_surf_bar),
                Duplicated(b_tree_res, db_tree_bar),
                Const(has_3d_res), Const(has_2d_def),
                Const(s_idx), Const(threaded), Const(false)
            )
        end
        if has_2d_def
            @views _slice_dP2(dP2_bar, sm.ffd_2d, b2i) .+= reshape(dcp_def_bar, 2, :)
        end
        if has_3d_res
            dX_bl_bar = zeros(T, 3, nb)
            c_re = zeros(T, np)
            Q_re = copy(plan.q_surf0)
            bs_re = zeros(SVector{3, T}, nb)
            bt_re = zeros(SVector{3, T}, nt)
            Enzyme.autodiff(
                Enzyme.Reverse, _flowpath_blade_to_state_ift!,
                Duplicated(c_re, dc_psi_bar),
                Duplicated(Q_re, dQ_surf_bar),
                Duplicated(bs_re, db_surf_bar),
                Duplicated(bt_re, db_tree_bar),
                Duplicated(X_bl, dX_bl_bar),
                Const(plan), Const(ift_c)
            )
            @inbounds for (k, si) in enumerate(bl_locals)
                X_surf_ref_bars[iz][1, si] += dX_bl_bar[1, k]
                X_surf_ref_bars[iz][2, si] += dX_bl_bar[2, k]
                X_surf_ref_bars[iz][3, si] += dX_bl_bar[3, k]
            end
        end
    end

    if sm.ffd_tree !== nothing
        X_work = [copy(x0) for x0 in X_surf0s]
        dP3_re = copy(dP3)
        Enzyme.autodiff(
            Enzyme.Reverse, _apply_geom_only!,
            Duplicated(X_work, X_surf_ref_bars),
            Const(_geom_core(sm)), Duplicated(dP3_re, dP3_bar)
        )
    end
    ab_vec = zeros(T, session.n_dv)
    _flowpath_stage0_vjp!(ab_vec, sm, alpha, dP3_bar, dP2_bar)
    copyto!(alpha_bar, ab_vec)
    return nothing
end

"""
    session_jvp!(dX_vols, dg_out, session::DeformationSession, alpha, dalpha) -> nothing

Compute forward-mode directional derivatives of both volume coordinates (`dX_vols`) and
geometric constraints (`dg_out`) with respect to design-variable perturbation `dalpha`.
"""
function session_jvp!(
        dX_vols::AbstractVector{<:AbstractMatrix{T}},
        dg_out::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T},
        dalpha::AbstractVector{T}
)::Nothing where {T <: AbstractFloat}
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(dalpha) == session.n_dv || throw(
        ArgumentError("`dalpha` length ($(length(dalpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(dX_vols) == length(session.pipeline.zones) || throw(
        ArgumentError("`dX_vols` length ($(length(dX_vols))) must equal number of zones ($(length(session.pipeline.zones))).")
    )
    length(dg_out) == session.n_constraints || throw(
        ArgumentError("`dg_out` length ($(length(dg_out))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    a_vec = collect(T, alpha)
    da_vec = collect(T, dalpha)
    if _uses_flowpath_session(session.pipeline.surf_map!)
        _flowpath_session_jvp!(dX_vols, dg_out, session, a_vec, da_vec)
        return nothing
    end
    nz = length(session.pipeline.zones)
    X_surfs = copy(session.pipeline.X_surf_bufs)
    dX_surfs = [zeros(T, size(X_surfs[i])) for i in 1:nz]
    _session_surf_jvp!(
        X_surfs, dX_surfs, session.pipeline.surf_map!, session.pipeline.zones, a_vec, da_vec
    )
    _volume_jvp_zones!(
        dX_vols, session.pipeline.X_vol_bufs, X_surfs, dX_surfs,
        session.pipeline.zones, session.pipeline.method, session.pipeline.threaded, Val(1)
    )
    has_any_ps = session.post_smoothing_options.enabled &&
                 any(!isnothing, session.post_smoothing_plans)
    if any(!isempty, session.post_volume_constraints) || has_any_ps
        X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
        deform!(X_vols, session.pipeline, a_vec)
        for iz in eachindex(session.pipeline.zones)
            pcs = session.post_volume_constraints[iz]
            xv = X_vols[iz]
            dxv = Matrix{T}(dX_vols[iz])
            if !isempty(pcs)
                Enzyme.autodiff(
                    Enzyme.Forward, _post_vol_zone!, Duplicated(xv, dxv), Const(pcs)
                )
            end
            ps_plan = session.post_smoothing_plans[iz]
            if ps_plan !== nothing && session.post_smoothing_options.enabled
                X_sm = similar(xv)
                dX_sm = similar(dxv)
                Enzyme.autodiff(
                    Enzyme.Forward, _post_smooth_kernel!,
                    Duplicated(X_sm, dX_sm),
                    Duplicated(xv, dxv),
                    Const(ps_plan),
                    Const(session.post_smoothing_options)
                )
                if session.n_constraints > 0 &&
                   _zone_needs_ps_constraint_sync(session, iz, session.zone_s2v[iz])
                    s_idx = session.zone_s2v[iz]
                    X_surfs[iz] = X_sm[:, s_idx]
                    dX_surfs[iz] = dX_sm[:, s_idx]
                end
                dxv = dX_sm
            end
            copyto!(dX_vols[iz], dxv)
        end
    end
    if session.n_constraints > 0
        g_buf = zeros(T, session.n_constraints)
        dg_buf = zeros(T, session.n_constraints)
        Enzyme.autodiff(
            Enzyme.Forward, _eval_session_cs_only!,
            Duplicated(g_buf, dg_buf),
            Duplicated(X_surfs, dX_surfs),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
        copyto!(dg_out, dg_buf)
    end
    return nothing
end

"""
    session_constraints_vjp!(alpha_bar, session::DeformationSession, alpha, g_bar) -> nothing

Compute the reverse-mode gradient `alpha_bar = (∂g/∂alpha)' * g_bar` for all geometric
constraints in `session`. Overwrites `alpha_bar` and leaves `g_bar` unmodified.
"""
function session_constraints_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T},
        g_bar::AbstractVector{T}
)::Nothing where {T <: AbstractFloat}
    length(alpha_bar) == session.n_dv || throw(
        ArgumentError("`alpha_bar` length ($(length(alpha_bar))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(g_bar) == session.n_constraints || throw(
        ArgumentError("`g_bar` length ($(length(g_bar))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    fill!(alpha_bar, zero(T))
    session.n_constraints == 0 && return nothing
    a_vec = collect(T, alpha)
    if _uses_flowpath_session(session.pipeline.surf_map!)
        _flowpath_session_vjp!(alpha_bar, session, a_vec, nothing, g_bar)
        return nothing
    end
    any_sync = session.post_smoothing_options.enabled && any(
        iz -> _zone_needs_ps_constraint_sync(session, iz, session.zone_s2v[iz]),
        eachindex(session.pipeline.zones)
    )
    if any_sync
        _nonflowpath_session_ps_vjp!(alpha_bar, session, a_vec, nothing, g_bar)
        return nothing
    end
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    X_surfs = [copy(x0) for x0 in X_surf0s]
    session.pipeline.surf_map!(X_surfs, a_vec)
    X_surf_bars = [zeros(T, size(x0)) for x0 in X_surf0s]
    g_buf = zeros(T, session.n_constraints)
    g_seed = collect(T, g_bar)
    Enzyme.autodiff(
        Enzyme.Reverse, _eval_session_cs_only!,
        Duplicated(g_buf, g_seed),
        Duplicated(X_surfs, X_surf_bars),
        Const(session.constraints.constraints),
        Const(session.constraint_zone_ids),
        Const(session.constraint_local_maps)
    )
    _session_surf_vjp!(alpha_bar, session.pipeline.surf_map!, X_surf0s, a_vec, X_surf_bars)
    return nothing
end

"""
    session_vjp!(alpha_bar, session::DeformationSession, alpha, X_vol_bars, g_bar) -> nothing

Compute the combined reverse-mode gradient
`alpha_bar = (∂X_vol/∂alpha)' * X_vol_bars + (∂g/∂alpha)' * g_bar`. Overwrites
`alpha_bar` and leaves caller cotangent buffers unmodified.
"""
function session_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T},
        X_vol_bars::AbstractVector{<:AbstractMatrix{T}},
        g_bar::AbstractVector{T}
)::Nothing where {T <: AbstractFloat}
    length(alpha_bar) == session.n_dv || throw(
        ArgumentError("`alpha_bar` length ($(length(alpha_bar))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(X_vol_bars) == length(session.pipeline.zones) || throw(
        ArgumentError("`X_vol_bars` length ($(length(X_vol_bars))) must equal number of zones ($(length(session.pipeline.zones))).")
    )
    length(g_bar) == session.n_constraints || throw(
        ArgumentError("`g_bar` length ($(length(g_bar))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    a_vec = collect(T, alpha)
    if _uses_flowpath_session(session.pipeline.surf_map!)
        _flowpath_session_vjp!(
            alpha_bar, session, a_vec, X_vol_bars,
            session.n_constraints > 0 ? g_bar : nothing
        )
        return nothing
    end
    any_sync = session.n_constraints > 0 &&
               session.post_smoothing_options.enabled &&
               any(
                   iz -> _zone_needs_ps_constraint_sync(session, iz, session.zone_s2v[iz]),
                   eachindex(session.pipeline.zones)
               )
    if any_sync
        _nonflowpath_session_ps_vjp!(alpha_bar, session, a_vec, X_vol_bars, g_bar)
        return nothing
    end
    v_bar = zeros(T, session.n_dv)
    has_any_ps = session.post_smoothing_options.enabled &&
                 any(!isnothing, session.post_smoothing_plans)
    if any(!isempty, session.post_volume_constraints) || has_any_ps
        X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
        deform!(X_vols, session.pipeline, a_vec)
        x_bars_post = [Matrix{T}(xb) for xb in X_vol_bars]
        for iz in eachindex(session.pipeline.zones)
            ps_plan = session.post_smoothing_plans[iz]
            pcs = session.post_volume_constraints[iz]
            X_pre_pcs = !isempty(pcs) ? copy(X_vols[iz]) : Matrix{T}(undef, 0, 0)
            if !isempty(pcs)
                _post_vol_zone!(X_vols[iz], pcs)
            end
            if ps_plan !== nothing && session.post_smoothing_options.enabled
                X_sm = similar(X_vols[iz])
                XA_bar = zeros(T, size(X_vols[iz]))
                Enzyme.autodiff(
                    Enzyme.Reverse, _post_smooth_kernel!,
                    Duplicated(X_sm, x_bars_post[iz]),
                    Duplicated(X_vols[iz], XA_bar),
                    Const(ps_plan),
                    Const(session.post_smoothing_options)
                )
                x_bars_post[iz] = XA_bar
            end
            if !isempty(pcs)
                Enzyme.autodiff(
                    Enzyme.Reverse, _post_vol_zone!,
                    Duplicated(X_pre_pcs, x_bars_post[iz]), Const(pcs)
                )
            end
        end
        deform_vjp!(v_bar, session.pipeline, a_vec, x_bars_post)
    else
        deform_vjp!(v_bar, session.pipeline, a_vec, X_vol_bars)
    end
    if session.n_constraints > 0
        c_bar = zeros(T, session.n_dv)
        session_constraints_vjp!(c_bar, session, a_vec, g_bar)
        v_bar .+= c_bar
    end
    copyto!(alpha_bar, v_bar)
    return nothing
end

# Shared single-solve VJP for non-flowpath sessions when constraints touch post-smoothed DOFs.
function _nonflowpath_session_ps_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        a_vec::Vector{T},
        X_vol_bars::Union{Nothing, AbstractVector{<:AbstractMatrix{T}}},
        g_bar::Union{Nothing, AbstractVector{T}}
)::Nothing where {T <: AbstractFloat}
    nz = length(session.pipeline.zones)
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
    deform!(X_vols, session.pipeline, a_vec)
    X_pre_pcs = Vector{Matrix{T}}(undef, nz)
    X_post_pcs = Vector{Matrix{T}}(undef, nz)
    X_sm_all = Vector{Matrix{T}}(undef, nz)
    X_surfs = [copy(x0) for x0 in X_surf0s]
    session.pipeline.surf_map!(X_surfs, a_vec)
    has_ps_zone = falses(nz)
    need_sync = falses(nz)
    for iz in 1:nz
        pcs = session.post_volume_constraints[iz]
        ps_plan = session.post_smoothing_plans[iz]
        X_pre_pcs[iz] = !isempty(pcs) ? copy(X_vols[iz]) : Matrix{T}(undef, 0, 0)
        if !isempty(pcs)
            _post_vol_zone!(X_vols[iz], pcs)
        end
        X_post_pcs[iz] = X_vols[iz]
        if ps_plan !== nothing && session.post_smoothing_options.enabled
            has_ps_zone[iz] = true
            X_sm = Matrix{T}(undef, size(X_vols[iz]))
            st_fx = _post_smooth_solve_fixed_stats!(
                X_sm, X_vols[iz], ps_plan, session.post_smoothing_options
            )
            _mo_require_converged_for_ad(
                st_fx, session.post_smoothing_options,
                "fixed boundary reverse AD (session)"
            )
            X_sm_all[iz] = X_sm
            s_idx = session.zone_s2v[iz]
            if g_bar !== nothing && _zone_needs_ps_constraint_sync(session, iz, s_idx)
                need_sync[iz] = true
                X_surfs[iz] = X_sm[:, s_idx]
            end
        end
    end
    X_surf_bars = [zeros(T, size(x0)) for x0 in X_surf0s]
    if g_bar !== nothing && session.n_constraints > 0
        g_buf = zeros(T, session.n_constraints)
        g_seed = collect(T, g_bar)
        Enzyme.autodiff(
            Enzyme.Reverse, _eval_session_cs_only!,
            Duplicated(g_buf, g_seed),
            Duplicated(X_surfs, X_surf_bars),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
    end
    x_bars_post = [X_vol_bars !== nothing ? Matrix{T}(X_vol_bars[iz]) :
                   zeros(T, size(X_vols[iz]))
                   for iz in 1:nz]
    for iz in 1:nz
        if need_sync[iz]
            s_idx = session.zone_s2v[iz]
            @inbounds for (k, gv) in enumerate(s_idx)
                x_bars_post[iz][1, gv] += X_surf_bars[iz][1, k]
                x_bars_post[iz][2, gv] += X_surf_bars[iz][2, k]
                x_bars_post[iz][3, gv] += X_surf_bars[iz][3, k]
            end
            fill!(X_surf_bars[iz], zero(T))
        end
        if has_ps_zone[iz] &&
           (X_vol_bars !== nothing || need_sync[iz] ||
            norm(x_bars_post[iz]) > T(1.0e-30))
            ps_plan = session.post_smoothing_plans[iz]
            XA_bar = zeros(T, size(X_post_pcs[iz]))
            _mo_reverse_fixed_ift!(
                X_sm_all[iz], x_bars_post[iz], X_post_pcs[iz], XA_bar,
                ps_plan, session.post_smoothing_options
            )
            x_bars_post[iz] = XA_bar
        end
        pcs = session.post_volume_constraints[iz]
        if !isempty(pcs)
            Enzyme.autodiff(
                Enzyme.Reverse, _post_vol_zone!,
                Duplicated(X_pre_pcs[iz], x_bars_post[iz]), Const(pcs)
            )
        end
    end
    v_bar = zeros(T, session.n_dv)
    if X_vol_bars !== nothing || any(need_sync)
        deform_vjp!(v_bar, session.pipeline, a_vec, x_bars_post)
    end
    if g_bar !== nothing && any(.!need_sync)
        c_bar = zeros(T, session.n_dv)
        _session_surf_vjp!(c_bar, session.pipeline.surf_map!, X_surf0s, a_vec, X_surf_bars)
        v_bar .+= c_bar
    end
    copyto!(alpha_bar, v_bar)
    return nothing
end
