function _apply_2d_to_3d_child_cps!(
        dP3_slice::AbstractMatrix{Te},
        base_cp3::Matrix{T},
        d_zr::AbstractMatrix{Te},
        cs::CylindricalCoordSystem
) where {T <: AbstractFloat, Te}
    origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
    e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
    e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
    tol = Te(1.0e-12)
    @inbounds for j in axes(dP3_slice, 2)
        x = SVector{3, Te}(Te(base_cp3[1, j]), Te(base_cp3[2, j]), Te(base_cp3[3, j]))
        d = x - origin
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r0 = r2 > zero(Te) ? sqrt(r2) : zero(Te)
        dr_safe = max(-r0, d_zr[2, j])
        radial_shift = r0 > tol ? (dr_safe / r0) * (c1 * e1 + c2 * e2) :
                       zero(SVector{3, Te})
        shift = d_zr[1, j] * e3 + radial_shift
        dP3_slice[1, j] += shift[1]
        dP3_slice[2, j] += shift[2]
        dP3_slice[3, j] += shift[3]
    end
    return nothing
end

function _apply_2d_displacement_to_surface!(
        Xs::AbstractMatrix{Te},
        d2d::AbstractMatrix{Te},
        mov_local::Vector{Int},
        cs::AbstractCoordinateSystem
) where {Te}
    if cs isa CylindricalCoordSystem
        origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
        e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
        e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
        e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
        e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
        tol = Te(1.0e-12)
        @inbounds for si in mov_local
            x = SVector{3, Te}(Xs[1, si], Xs[2, si], Xs[3, si])
            d = x - origin
            c1 = dot(d, e1)
            c2 = dot(d, e2)
            r2 = c1 * c1 + c2 * c2
            r0 = r2 > zero(Te) ? sqrt(r2) : zero(Te)
            dr_safe = max(-r0, d2d[2, si])
            radial_shift = r0 > tol ? (dr_safe / r0) * (c1 * e1 + c2 * e2) :
                           zero(SVector{3, Te})
            xn = x + d2d[1, si] * e3 + radial_shift
            Xs[1, si] = xn[1]
            Xs[2, si] = xn[2]
            Xs[3, si] = xn[3]
        end
    else
        @inbounds for si in mov_local
            Xs[1, si] += d2d[1, si]
            Xs[2, si] += d2d[2, si]
        end
    end
    return nothing
end

# Shared CP-clamping, mirror-constraint, 3D/2D FFD, and surface-constraint evaluation.
function _apply_session_cp_and_surface!(
        X_surfs::AbstractVector{<:AbstractMatrix},
        sm::_SessionSurfGeom{T},
        dP::AbstractMatrix,
        dP_2d_in = nothing
) where {T <: AbstractFloat}
    Te = eltype(dP)
    dP2_cl = nothing
    ffd2d_cp_live = sm.ffd_2d === nothing ? nothing :
                    sm.ffd_2d.nodes[1].block.control_points
    if dP_2d_in !== nothing && sm.ffd_2d !== nothing
        dP2_cl = Matrix{Te}(dP_2d_in)
        off2_cl = 0
        @inbounds for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            if off2_cl + nt2 <= size(dP2_cl, 2)
                apply_face_clamping_flat!(
                    @view(dP2_cl[:, (off2_cl + 1):(off2_cl + nt2)]),
                    node2.n_cp, node2.clamped_faces
                )
            end
            off2_cl += nt2
        end
        base_cp2 = sm.ffd_2d.nodes[1].block.control_points
        n2_1, n2_2 = sm.ffd_2d.nodes[1].n_cp
        ffd2d_cp_arr = Array{Te, 3}(undef, 2, n2_1, n2_2)
        @inbounds for j in 1:n2_2, i in 1:n2_1

            col = (j - 1) * n2_1 + i
            ffd2d_cp_arr[1, i, j] = Te(base_cp2[1, i, j]) + dP2_cl[1, col]
            ffd2d_cp_arr[2, i, j] = Te(base_cp2[2, i, j]) + dP2_cl[2, col]
        end
        ffd2d_cp_live = ffd2d_cp_arr
    end

    if sm.ffd_tree !== nothing
        nb = length(sm.cp_offsets)
        @inbounds for nid in 1:nb
            off = sm.cp_offsets[nid]
            n_cp = sm.n_cps[nid]
            nt = n_cp[1] * n_cp[2] * n_cp[3]
            apply_face_clamping_flat!(
                @view(dP[:, (off + 1):(off + nt)]), n_cp, sm.clamped_faces[nid]
            )
        end
        if dP2_cl !== nothing && sm.has_2d_parent && sm.coord_sys isa CylindricalCoordSystem
            @inbounds for nid in 1:nb
                p2 = sm.meridional_parents_3d[nid]
                p2 > 0 || continue
                emb2 = sm.child3d_par_embs_2d[nid]
                emb2 === nothing && continue
                off = sm.cp_offsets[nid]
                n_cp = sm.n_cps[nid]
                nt = n_cp[1] * n_cp[2] * n_cp[3]
                d_zr = zeros(Te, 2, nt)
                eval_ffd_displacement!(d_zr, _slice_dP2(dP2_cl, sm.ffd_2d, p2), emb2)
                _apply_2d_to_3d_child_cps!(
                    @view(dP[:, (off + 1):(off + nt)]),
                    sm.ffd_tree.nodes[nid].base_cp_flat,
                    d_zr,
                    sm.coord_sys
                )
            end
        end
        _apply_cp_constraints_tuple!(dP, sm.surf_constraints)
        if nb == 1
            @inbounds for iz in eachindex(sm.zone_pt_embs)
                emb = sm.zone_pt_embs[iz][1]
                emb === nothing && continue
                eval_ffd_displacement!(X_surfs[iz], dP, emb)
            end
        else
            tree = sm.ffd_tree
            dP_blocks = Vector{Matrix{Te}}(undef, nb)
            ws_tot = Vector{Matrix{Te}}(undef, nb)
            ws_cl = Vector{Matrix{Te}}(undef, nb)
            ws_par = Vector{Matrix{Te}}(undef, nb)
            @inbounds for nid in 1:nb
                off = sm.cp_offsets[nid]
                ncp = sm.n_cps[nid]
                nt = ncp[1] * ncp[2] * ncp[3]
                dP_blocks[nid] = dP[:, (off + 1):(off + nt)]
                ws_tot[nid] = zeros(Te, 3, nt)
                ws_cl[nid] = zeros(Te, 3, nt)
                ws_par[nid] = zeros(Te, 3, nt)
            end
            ws = FFDWorkspace{Te}(ws_tot, ws_cl, ws_par)
            @inbounds for iz in eachindex(sm.zone_pt_embs)
                pt_embs = sm.zone_pt_embs[iz]
                any(!isnothing, pt_embs) || continue
                X_base = copy(X_surfs[iz])
                deform_nested_ffd!(
                    X_surfs[iz], X_base, tree, pt_embs, sm.zone_par_embs[iz],
                    dP_blocks, ws
                )
            end
        end
        _apply_surf_constraints_tuple!(X_surfs[1], sm.surf_constraints, ffd2d_cp_live)
    elseif sm.ffd_2d !== nothing
        n2_cp = sm.n_cps[1]
        apply_face_clamping_flat!(dP, n2_cp, sm.clamped_faces[1])
        _apply_cp_constraints_tuple!(dP, sm.surf_constraints)
        dP_2d = dP2_cl !== nothing ? dP2_cl : dP[1:2, :]
        @inbounds for iz in eachindex(sm.zone_embs_2d)
            emb2 = sm.zone_embs_2d[iz]
            emb2 === nothing && continue
            b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
            d2d = zeros(Te, 2, size(X_surfs[iz], 2))
            eval_ffd_displacement!(d2d, _slice_dP2(dP_2d, sm.ffd_2d, b2i), emb2)
            _apply_2d_displacement_to_surface!(
                X_surfs[iz], d2d, sm.mov_locals[iz], sm.coord_sys
            )
        end
        base_cp2 = sm.ffd_2d.nodes[1].block.control_points
        ffd2d_cp = Array{Te, 3}(undef, 2, n2_cp[1], n2_cp[2])
        @inbounds for j in 1:n2_cp[2], i in 1:n2_cp[1]

            col = (j - 1) * n2_cp[1] + i
            ffd2d_cp[1, i, j] = Te(base_cp2[1, i, j]) + dP_2d[1, col]
            ffd2d_cp[2, i, j] = Te(base_cp2[2, i, j]) + dP_2d[2, col]
        end
        _apply_surf_constraints_tuple!(X_surfs[1], sm.surf_constraints, ffd2d_cp)
    end
    return dP
end

function (sm::_SessionSurfMap{T})(
        X_surfs::AbstractVector{<:AbstractMatrix}, alpha::AbstractVector
) where {T <: AbstractFloat}
    sm.has_ffd || return nothing
    Te = eltype(alpha)
    P_def = Matrix{Te}(undef, size(sm.P0))
    apply_design_variables!(P_def, Matrix{Te}(sm.P0), sm.dvs, alpha)
    dP = P_def .- sm.P0
    _apply_session_cp_and_surface!(X_surfs, sm, dP)
    return nothing
end

function _eval_dvs_to_dP!(
        dP::Matrix{T}, P0::Matrix{T}, dvs::Tuple, alpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    P_def = Matrix{T}(undef, size(P0))
    apply_design_variables!(P_def, P0, dvs, alpha)
    @inbounds for j in axes(P0, 2), i in axes(P0, 1)

        dP[i, j] = P_def[i, j] - P0[i, j]
    end
    return nothing
end

function _split_session_dP!(
        dP3::Matrix{T}, dP2::Matrix{T}, sm, alpha::Vector{T};
        cp_deltas_3d = nothing, cp_deltas_2d = nothing
)::Nothing where {T <: AbstractFloat}
    fill!(dP3, zero(T))
    fill!(dP2, zero(T))
    if sm.has_ffd
        dP_raw = zeros(T, size(sm.P0))
        _eval_dvs_to_dP!(dP_raw, sm.P0, sm.dvs, alpha)
        if sm.ffd_tree !== nothing
            copyto!(dP3, dP_raw)
        elseif sm.ffd_2d !== nothing && size(dP_raw, 1) >= 2
            nt2 = min(size(dP_raw, 2), size(dP2, 2))
            @views dP2[:, 1:nt2] .= dP_raw[1:2, 1:nt2]
        end
    end
    if cp_deltas_3d !== nothing && size(cp_deltas_3d) == size(dP3)
        dP3 .+= cp_deltas_3d
    end
    if cp_deltas_2d !== nothing && size(cp_deltas_2d) == size(dP2)
        dP2 .+= cp_deltas_2d
    end
    if sm.ffd_2d !== nothing
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(dP2[:, (off2 + 1):(off2 + nt2)]),
                node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
    end
    return nothing
end

function _post_vol_zone!(
        xv::Matrix{T}, pcs::Vector{EndwallProjectionConstraint{T}}
)::Nothing where {T <: AbstractFloat}
    @inbounds for c in pcs
        apply_endwall_projection!(xv, c)
    end
    return nothing
end

"""
    apply_session_post_volume!(X_vol, session, iz) -> nothing

Apply any explicit post-IDWarp volume constraints to zone `iz` coordinates `X_vol`.
"""
function apply_session_post_volume!(
        X_vol::AbstractMatrix{T},
        session::DeformationSession{T},
        iz::Int
)::Nothing where {T <: AbstractFloat}
    pcs = session.post_volume_constraints[iz]
    isempty(pcs) && return nothing
    if X_vol isa Matrix{T}
        _post_vol_zone!(X_vol, pcs)
    else
        tmp = Matrix{T}(X_vol)
        _post_vol_zone!(tmp, pcs)
        copyto!(X_vol, tmp)
    end
    return nothing
end

function _build_zone_cp_def_2d(
        plan::FlowpathPlan{T}, sm, iz::Int, dP2::Matrix{T}
)::Tuple{Array{T, 3}, Bool} where {T <: AbstractFloat}
    if sm.ffd_2d === nothing || !plan.has_2d_ffd
        return copy(plan.cp0_2d), false
    end
    b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
    dP2_blk = _slice_dP2(dP2, sm.ffd_2d, b2i)
    has_2d = any(!iszero, dP2_blk)
    if !has_2d
        return copy(plan.cp0_2d), false
    end
    nu2, nv2 = size(plan.cp0_2d, 2), size(plan.cp0_2d, 3)
    return plan.cp0_2d .+ reshape(Matrix{T}(dP2_blk), 2, nu2, nv2), true
end

function _prepare_flowpath_states!(
        session::DeformationSession{T},
        alpha::Vector{T};
        cp_deltas_3d = nothing,
        cp_deltas_2d = nothing
) where {T <: AbstractFloat}
    sm = session.pipeline.surf_map!
    zones = session.pipeline.zones
    nz = length(zones)
    n3 = sm.ffd_tree === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_tree.nodes; init = 0)
    n2 = sm.ffd_2d === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_2d.nodes; init = 0)
    dP3 = zeros(T, 3, n3)
    dP2 = zeros(T, 2, n2)
    _split_session_dP!(
        dP3, dP2, sm, alpha; cp_deltas_3d = cp_deltas_3d, cp_deltas_2d = cp_deltas_2d
    )

    X_surfs_ref = [copy(z.X_surf0) for z in zones]
    if sm.ffd_tree !== nothing && any(!iszero, dP3)
        _apply_session_cp_and_surface!(X_surfs_ref, sm, copy(dP3), nothing)
    end
    for iz in 1:nz
        plan = sm.flowpath_plans[iz]
        plan === nothing && continue
        state = sm.flowpath_states[iz]::FlowpathState{T}
        cp_def_2d, has_2d = _build_zone_cp_def_2d(plan, sm, iz, dP2)
        has_3d = _zone_has_active_3d_dP(sm, iz, dP3)
        bl_locals = sm.zone_blade_surf_locals[iz]
        X_blade_ref = (has_3d && !isempty(bl_locals)) ? X_surfs_ref[iz][:, bl_locals] :
                      nothing
        update_flowpath_state!(
            state, plan, cp_def_2d, X_blade_ref;
            has_3d_res = has_3d, has_2d_def = has_2d
        )
    end
    return dP3, dP2, X_surfs_ref
end

"""
    deform_session_composite!(X_vols, session, alpha; cp_deltas_3d=nothing, cp_deltas_2d=nothing, kwargs...) -> nothing

Evaluate unified flowpath deformation (via [`evaluate_mesh!`](@ref)) on all zones of
`session` using optional raw 3D/2D control-point deltas. Keyword arguments `vol_2d_embs`
and `apply_smoother` are deprecated parse-tolerant no-ops retained for caller compatibility.
"""
function deform_session_composite!(
        X_vols::AbstractVector{<:AbstractMatrix{T}},
        session::DeformationSession{T},
        alpha::AbstractVector{T};
        cp_deltas_3d::Union{Nothing, AbstractMatrix{T}} = nothing,
        cp_deltas_2d::Union{Nothing, AbstractMatrix{T}} = nothing,
        vol_2d_embs::Union{Nothing, AbstractVector} = nothing,
        apply_smoother::Bool = true
)::Nothing where {T <: AbstractFloat}
    zones = session.pipeline.zones
    length(X_vols) == length(zones) || throw(
        ArgumentError("`X_vols` length ($(length(X_vols))) must match zones ($(length(zones))).")
    )
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    sm = session.pipeline.surf_map!
    threaded = session.pipeline.threaded
    method = session.pipeline.method
    _, _, X_surfs_ref = _prepare_flowpath_states!(
        session, collect(T, alpha);
        cp_deltas_3d = cp_deltas_3d, cp_deltas_2d = cp_deltas_2d
    )
    for iz in eachindex(zones)
        stage = zones[iz]
        plan = sm.flowpath_plans[iz]
        if plan !== nothing
            state = sm.flowpath_states[iz]::FlowpathState{T}
            evaluate_mesh!(
                X_vols[iz], plan, state, 1:size(stage.X_vol0, 2); threaded = threaded
            )
        elseif X_surfs_ref[iz] == stage.X_surf0
            copyto!(X_vols[iz], stage.X_vol0)
        else
            deform_volume_idwarp!(
                X_vols[iz], stage.X_vol0, X_surfs_ref[iz],
                stage.topo, stage.conn, stage.extractor, stage.state;
                method = method, threaded = threaded
            )
        end
        apply_session_post_volume!(X_vols[iz], session, iz)
        ps_plan = session.post_smoothing_plans[iz]
        if ps_plan !== nothing && session.post_smoothing_options.enabled
            XA_tmp = copy(X_vols[iz])
            if plan !== nothing && ps_plan.slide_surf !== nothing && any(ps_plan.is_sliding)
                cp2d_cur = (sm.flowpath_states[iz]::FlowpathState{T}).cp_def_2d
                _, _, st = _post_smooth_solve_slide!(
                    X_vols[iz], XA_tmp, cp2d_cur, ps_plan, session.post_smoothing_options
                )
                session.post_smoothing_stats[iz] = st
            else
                session.post_smoothing_stats[iz] = _post_smooth_solve_fixed_stats!(
                    X_vols[iz], XA_tmp, ps_plan, session.post_smoothing_options
                )
            end
        else
            session.post_smoothing_stats[iz] = nothing
        end
    end
    return nothing
end

"""
    deform!(session::DeformationSession, alpha::AbstractVector) -> DeformableMesh

Deform all zones of `session` for design-variable vector `alpha`, write deformed node
coordinates into `session.mesh.zones[iz].coords`, and return `session.mesh`.
"""
function deform!(session::DeformationSession, alpha::AbstractVector)::DeformableMesh
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
    if _uses_flowpath_session(session.pipeline.surf_map!)
        deform_session_composite!(X_vols, session, alpha)
        for iz in eachindex(session.mesh.zones)
            copyto!(session.mesh.zones[iz].coords, X_vols[iz])
        end
        return session.mesh
    end
    deform!(X_vols, session.pipeline, alpha)
    for iz in eachindex(session.mesh.zones)
        apply_session_post_volume!(X_vols[iz], session, iz)
        ps_plan = session.post_smoothing_plans[iz]
        if ps_plan !== nothing && session.post_smoothing_options.enabled
            XA_tmp = copy(X_vols[iz])
            session.post_smoothing_stats[iz] = _post_smooth_solve_fixed_stats!(
                X_vols[iz], XA_tmp, ps_plan, session.post_smoothing_options
            )
        else
            session.post_smoothing_stats[iz] = nothing
        end
        copyto!(session.mesh.zones[iz].coords, X_vols[iz])
    end
    return session.mesh
end

@inline _eval_session_cs_tuple!(
    ::AbstractVector, ::Int, ::Tuple{}, ::Vector{Int}, ::Vector{Vector{Int}},
    ::Int, ::AbstractVector
) = nothing
@inline function _eval_session_cs_tuple!(
        g_out::AbstractVector,
        offset::Int,
        cs::Tuple,
        zone_ids::Vector{Int},
        local_maps::Vector{Vector{Int}},
        idx::Int,
        X_surfs::AbstractVector
)
    c = first(cs)
    iz = zone_ids[idx]
    lmap = local_maps[idx]
    Xs = X_surfs[iz]
    X_loc = Xs[:, lmap]
    next_off = eval_constraint!(g_out, offset, c, X_loc)
    return _eval_session_cs_tuple!(
        g_out, next_off, Base.tail(cs), zone_ids, local_maps, idx + 1, X_surfs
    )
end

function _eval_session_cs_only!(
        g_out::AbstractVector,
        X_surfs::Vector{<:Matrix},
        cs::Tuple,
        zone_ids::Vector{Int},
        local_maps::Vector{Vector{Int}}
)
    _eval_session_cs_tuple!(g_out, 1, cs, zone_ids, local_maps, 1, X_surfs)
    return nothing
end

function _eval_session_cs_wrap!(
        g_out::AbstractVector,
        alpha::AbstractVector,
        surf_map!::_SessionSurfMap,
        X_surf0s::Vector{<:Matrix},
        cs::Tuple,
        zone_ids::Vector{Int},
        local_maps::Vector{Vector{Int}}
)
    X_surfs = [copy(x0) for x0 in X_surf0s]
    surf_map!(X_surfs, alpha)
    _eval_session_cs_only!(g_out, X_surfs, cs, zone_ids, local_maps)
    return nothing
end

function _zone_needs_ps_constraint_sync(
        session::DeformationSession, iz::Int, s_idx::AbstractVector{Int}
)::Bool
    session.post_smoothing_options.enabled || return false
    session.n_constraints == 0 && return false
    ps_plan = session.post_smoothing_plans[iz]
    ps_plan === nothing && return false
    @inbounds for ci in eachindex(session.constraint_zone_ids)
        session.constraint_zone_ids[ci] == iz || continue
        for loc in session.constraint_local_maps[ci]
            gv = s_idx[loc]
            ps_plan.v2dof[gv] > 0 && return true
        end
    end
    return false
end

"""
    eval_session_constraints!(g_out, session::DeformationSession, alpha) -> nothing

Evaluate all configured geometric constraints in `session` on the deformed surface
coordinates for `alpha`. Uses the exact same Stage-2 post-smoothed volume coordinates as
volume deformation and export whenever a constraint references a non-fixed vertex and
`post_smoothing.enabled == true`, keeping the fast Stage-1 path when constrained patches
are strictly fixed.
"""
function eval_session_constraints!(
        g_out::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T}
)::Nothing where {T <: AbstractFloat}
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(g_out) == session.n_constraints || throw(
        ArgumentError("`g_out` length ($(length(g_out))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    session.n_constraints == 0 && return nothing
    sm = session.pipeline.surf_map!
    if _uses_flowpath_session(sm)
        _, _, X_surfs_w = _prepare_flowpath_states!(session, collect(T, alpha))
        for iz in eachindex(X_surfs_w)
            plan = sm.flowpath_plans[iz]
            plan === nothing && continue
            state = sm.flowpath_states[iz]::FlowpathState{T}
            s_idx = sm.zone_s2v[iz]
            if _zone_needs_ps_constraint_sync(session, iz, s_idx)
                ps_plan = session.post_smoothing_plans[iz]::PostSmoothingPlan{T}
                nv = size(plan.X_vol0, 2)
                X_vol = Matrix{T}(undef, 3, nv)
                evaluate_mesh!(
                    X_vol, plan, state, 1:nv; threaded = session.pipeline.threaded
                )
                apply_session_post_volume!(X_vol, session, iz)
                XA_tmp = copy(X_vol)
                if ps_plan.slide_surf !== nothing && any(ps_plan.is_sliding)
                    _, _, st = _post_smooth_solve_slide!(
                        X_vol, XA_tmp, state.cp_def_2d, ps_plan,
                        session.post_smoothing_options
                    )
                    session.post_smoothing_stats[iz] = st
                else
                    session.post_smoothing_stats[iz] = _post_smooth_solve_fixed_stats!(
                        X_vol, XA_tmp, ps_plan, session.post_smoothing_options
                    )
                end
                @inbounds for (k, gv) in enumerate(s_idx)
                    X_surfs_w[iz][1, k] = X_vol[1, gv]
                    X_surfs_w[iz][2, k] = X_vol[2, gv]
                    X_surfs_w[iz][3, k] = X_vol[3, gv]
                end
            else
                evaluate_mesh!(
                    X_surfs_w[iz], plan, state, s_idx;
                    threaded = session.pipeline.threaded
                )
            end
        end
        _eval_session_cs_only!(
            g_out, X_surfs_w, session.constraints.constraints,
            session.constraint_zone_ids, session.constraint_local_maps
        )
        return nothing
    end
    any_sync = any(
        iz -> _zone_needs_ps_constraint_sync(session, iz, session.zone_s2v[iz]),
        eachindex(session.pipeline.zones)
    )
    if any_sync
        a_vec = collect(T, alpha)
        X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
        deform!(X_vols, session.pipeline, a_vec)
        for iz in eachindex(session.pipeline.zones)
            apply_session_post_volume!(X_vols[iz], session, iz)
            ps_plan = session.post_smoothing_plans[iz]
            if ps_plan !== nothing && session.post_smoothing_options.enabled
                XA_tmp = copy(X_vols[iz])
                session.post_smoothing_stats[iz] = _post_smooth_solve_fixed_stats!(
                    X_vols[iz], XA_tmp, ps_plan, session.post_smoothing_options
                )
            end
        end
        X_surfs = [X_vols[iz][:, session.zone_s2v[iz]] for iz in eachindex(X_vols)]
        _eval_session_cs_only!(
            g_out, X_surfs, session.constraints.constraints,
            session.constraint_zone_ids, session.constraint_local_maps
        )
        return nothing
    end
    X_surf0s = [z.X_surf0 for z in session.pipeline.zones]
    _eval_session_cs_wrap!(
        g_out, alpha, sm, X_surf0s,
        session.constraints.constraints, session.constraint_zone_ids,
        session.constraint_local_maps
    )
    return nothing
end

"""
    export_session(session::DeformationSession; output_dir = session.config.output.directory) -> Vector{String}

Export deformed CGNS overwrite files and/or VTK diagnostic files configured in
`session.config.output` into `output_dir`, returning a list of all written file paths.
"""
function export_session(
        session::DeformationSession;
        output_dir::AbstractString = session.config.output.directory
)::Vector{String}
    out = session.config.output
    written = String[]
    mkpath(output_dir)
    if out.cgns_export
        src_map = Dict{String, Vector{Tuple{String, String, Float64}}}()
        for zc in session.config.mesh.zones
            src = abspath(zc.mesh_file)
            push!(
                get!(src_map, src, Tuple{String, String, Float64}[]),
                (zc.name, zc.cgns_zone, zc.unit_scale)
            )
        end
        writer = out.cgns_writer
        entries = sort!(collect(src_map); by = first)
        base_counts = Dict{String, Int}()
        for (src_path, _) in entries
            bn = basename(src_path)
            base_counts[bn] = get(base_counts, bn, 0) + 1
        end
        for (src_path, zmaps) in entries
            bn = basename(src_path)
            dst_name = if length(entries) == 1
                out.cgns_filename
            elseif base_counts[bn] > 1
                "$(zmaps[1][1])_$bn"
            else
                bn
            end
            dst_path = joinpath(output_dir, dst_name)
            write_mesh(
                writer, dst_path, session.mesh;
                src_path = src_path, zone_mappings = zmaps
            )
            push!(written, dst_path)
        end
    end
    if out.vtk_export
        prefix = joinpath(output_dir, session.config.metadata.name)
        append!(
            written,
            export_mesh_vtk(
                prefix, session.mesh;
                include_volume = out.vtk_surface || out.vtk_volume ? out.vtk_volume : true,
                include_patches = out.vtk_surface
            )
        )
    end
    return written
end
