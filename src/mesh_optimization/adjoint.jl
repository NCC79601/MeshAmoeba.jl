# Tapeless implicit-function-theorem (IFT) EnzymeRules for `_post_smooth_kernel!`
# (strictly fixed outer boundaries) and `_post_smooth_kernel_slide!` (mixed 3-DOF Euclidean
# + 2-DOF tangential sliding boundaries on `MeridionalSlideSurface`).
# Zero `(u_A, θ_A)` dependence appears in the converged optimality condition G(ζ*; X^A, cp_def_2d) = 0.

@inline function _mo_x_from_XA_and_free(
        v::Int,
        XA::AbstractMatrix{T},
        X_star_free::AbstractVector{SVector{3, T}},
        plan::PostSmoothingPlan{T}
)::SVector{3, T} where {T <: AbstractFloat}
    df = plan.v2dof[v]
    if df == 0
        return _mo_get_pt(XA, v)
    elseif plan.is_slave[v]
        xm = _mo_get_pt(XA, plan.free_verts[df])
        return _mo_get_pt(XA, v) + plan.v_rot[v] * (X_star_free[df] - xm)
    else
        return X_star_free[df]
    end
end

@inline function _mo_require_converged_for_ad(
        stats::PostSmoothingStats{T},
        opts::PostSmoothingOptions,
        mode::String
)::Nothing where {T <: AbstractFloat}
    if !stats.converged
        error(
            "Post-smoothing ($mode) did not converge before implicit differentiation " *
            "(status=$(stats.status), grel=$(stats.grel), gtol=$(opts.grad_tol), " *
            "newt=$(stats.newton_iters), cg=$(stats.cg_iters), " *
            "n_act=$(stats.n_active_corners), ic0_shift=$(stats.ic0_shift))."
        )
    end
    return nothing
end

@inline function _mo_require_linear_converged_for_ad(
        it::Int,
        rel::T,
        tol::T,
        mode::String
)::Nothing where {T <: AbstractFloat}
    if !isfinite(rel) || rel > tol
        error(
            "Post-smoothing implicit linear solve ($mode) did not converge " *
            "(it=$(it), rel=$(rel), tol=$(tol))."
        )
    end
    return nothing
end

function _mo_grad_det_active_wrt_XA!(
        g_out::Vector{SVector{3, T}},
        XA::AbstractMatrix{T},
        X_star_free::AbstractVector{SVector{3, T}},
        agg_t::Vector{SVector{3, T}},
        active_idx::Vector{Int},
        plan::PostSmoothingPlan{T},
        w_det::T
) where {T <: AbstractFloat}
    (w_det <= zero(T) || isempty(active_idx)) && return nothing
    @inbounds for c in active_idx
        ga = plan.cor_v[1, c]
        gb = plan.cor_v[2, c]
        gc = plan.cor_v[3, c]
        gd = plan.cor_v[4, c]
        pa = _mo_x_from_XA_and_free(ga, XA, X_star_free, plan)
        pb = _mo_x_from_XA_and_free(gb, XA, X_star_free, plan)
        pc = _mo_x_from_XA_and_free(gc, XA, X_star_free, plan)
        pd = _mo_x_from_XA_and_free(gd, XA, X_star_free, plan)
        p0A = _mo_get_pt(XA, ga)
        k1 = plan.cor_edge_agg[1, c]
        k2 = plan.cor_edge_agg[2, c]
        k3 = plan.cor_edge_agg[3, c]
        t1 = k1 > 0 ? agg_t[k1] : (_mo_get_pt(XA, gb) - p0A)
        t2 = k2 > 0 ? agg_t[k2] : (_mo_get_pt(XA, gc) - p0A)
        t3 = k3 > 0 ? agg_t[k3] : (_mo_get_pt(XA, gd) - p0A)
        eps_sq = plan.cor_eps_sq[c]
        denA = sqrt((dot(t1, t1) + eps_sq) * (dot(t2, t2) + eps_sq) *
                    (dot(t3, t3) + eps_sq))
        tau, gt, _, _, _ = _mo_norm_det_val_grad(pa, pb, pc, pd, plan.cor_s[c] / denA)
        tau0 = plan.cor_tau0[c]
        s = one(T) - tau / tau0
        s > zero(T) || continue
        _, dphi, _ = _mo_barrier_eval_s(s, tau0, w_det)
        da = plan.v2dof[ga]
        db = plan.v2dof[gb]
        dc = plan.v2dof[gc]
        dd = plan.v2dof[gd]
        da > 0 && (g_out[da] += plan.v_rot[ga]' * (dphi * gt[1]))
        db > 0 && (g_out[db] += plan.v_rot[gb]' * (dphi * gt[2]))
        dc > 0 && (g_out[dc] += plan.v_rot[gc]' * (dphi * gt[3]))
        dd > 0 && (g_out[dd] += plan.v_rot[gd]' * (dphi * gt[4]))
    end
    return nothing
end

function _mo_build_agg_t_for_ad(
        XA::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Vector{SVector{3, T}} where {T <: AbstractFloat}
    eps_l2 = T(1.0e-24)
    n_agg = length(plan.agg_u)
    agg_W = zeros(T, n_agg)
    agg_t = fill(zero(SVector{3, T}), n_agg)
    @inbounds for k in eachindex(plan.core_u)
        u = plan.core_u[k]
        v = plan.core_v[k]
        agg_t[plan.core_to_agg[k]] = _mo_get_pt(XA, v) - _mo_get_pt(XA, u)
    end
    w_bl = T(opts.bl_weight)
    n_refs = length(plan.bl_refs)
    bl_M = Vector{SMatrix{3, 3, T, 9}}(undef, n_refs)
    @inbounds for ri in 1:n_refs
        bl_M[ri] = _mo_ref_frame_M(plan.bl_refs[ri], XA)
    end
    @inbounds for bi in eachindex(plan.bl_edges)
        be = plan.bl_edges[bi]
        bf = plan.bl_refs[be.ref_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        b = _mo_get_pt(XA, be.gl) - _mo_get_pt(XA, be.gw)
        t_ij, we = _mo_bl_edge_target_weight(
            bl_M[be.ref_idx], n0, be.e0, b, be.l0_sq, be.h_a,
            be.s_blend, w_bl, be.inv_deg, eps_l2
        )
        t_or = plan.bl_flip[bi] ? -t_ij : t_ij
        ai = plan.bl_to_agg[bi]
        agg_W[ai] += we
        agg_t[ai] += we * t_or
    end
    n_core = length(plan.core_u)
    @inbounds for k in (n_core + 1):n_agg
        agg_t[k] = agg_t[k] / agg_W[k]
    end
    return agg_t
end

function _mo_grad_full_wrt_XA!(
        g_out::Vector{SVector{3, T}},
        XA::AbstractMatrix{T},
        X_star_free::AbstractVector{SVector{3, T}},
        active_idx::Vector{Int},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    _mo_grad_core_bl_wrt_XA!(g_out, XA, X_star_free, plan, opts)
    w_det = T(opts.untangle_weight)
    if w_det > zero(T) && !isempty(active_idx)
        agg_t = _mo_build_agg_t_for_ad(XA, plan, opts)
        _mo_grad_det_active_wrt_XA!(
            g_out, XA, X_star_free, agg_t, active_idx, plan, w_det
        )
    end
    return nothing
end

# Enzyme-differentiable optimality residual G(ζ*; X^A, cp_def_2d) for mixed 3-DOF / 2-DOF sliding.
function _mo_grad_full_wrt_active!(
        g_out::Vector{SVector{3, T}},
        XA::AbstractMatrix{T},
        cp_def_2d::AbstractArray{T, 3},
        X_star_free::AbstractVector{SVector{3, T}},
        u_star::AbstractVector{T},
        th_star::AbstractVector{T},
        active_idx::Vector{Int},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    nv = plan.n_vol
    nf = plan.n_free
    id3 = SMatrix{3, 3, T, 9}(I)
    z3 = zero(SVector{3, T})

    # Reconstruct vertex positions & tangent Jacobians purely from (XA, cp_def_2d, ζ*).
    X_cur = Vector{SVector{3, T}}(undef, nv)
    J_cur = Vector{SMatrix{3, 3, T, 9}}(undef, nv)
    @inbounds for v in 1:nv
        X_cur[v] = _mo_get_pt(XA, v)
        J_cur[v] = zero(SMatrix{3, 3, T, 9})
    end
    @inbounds for fi in 1:nf
        v = plan.free_verts[fi]
        if plan.is_sliding[v]
            pos, J = _mo_slide_pos_jac(
                surf, cp_def_2d, v, u_star[fi], th_star[fi], surf.r_ref[v]
            )
            X_cur[v] = pos
            J_cur[v] = J
        else
            X_cur[v] = X_star_free[fi]
            J_cur[v] = id3
        end
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        vm = plan.slave_master[k]
        fi = plan.v2dof[vm]
        if plan.is_sliding[vs]
            pos, J = _mo_slide_pos_jac(
                surf, cp_def_2d, vs, u_star[fi], th_star[fi] + plan.slave_dth[k],
                surf.r_ref[vm]
            )
            X_cur[vs] = pos
            J_cur[vs] = J
        else
            Rs = plan.slave_rot[k]
            X_cur[vs] = _mo_get_pt(XA, vs) + Rs * (X_star_free[fi] - _mo_get_pt(XA, vm))
            J_cur[vs] = Rs
        end
    end

    gX = fill(z3, nv)
    eps_l2 = T(1.0e-24)
    w_det = T(opts.untangle_weight)
    need_agg_t = w_det > zero(T) && !isempty(active_idx)
    n_agg = need_agg_t ? length(plan.agg_u) : 0
    agg_W = zeros(T, n_agg)
    agg_t = fill(z3, n_agg)
    @inbounds for k in eachindex(plan.core_u)
        u = plan.core_u[k]
        v = plan.core_v[k]
        xAu = _mo_get_pt(XA, u)
        xAv = _mo_get_pt(XA, v)
        dA = xAv - xAu
        need_agg_t && (agg_t[plan.core_to_agg[k]] = dA)
        w = one(T) / (dot(dA, dA) + eps_l2)
        diff = (X_cur[u] - xAu) - (X_cur[v] - xAv)
        fd = w * diff
        gX[u] += fd
        gX[v] -= fd
    end
    w_bl = T(opts.bl_weight)
    n_refs = length(plan.bl_refs)
    bl_M = Vector{SMatrix{3, 3, T, 9}}(undef, n_refs)
    @inbounds for ri in 1:n_refs
        bl_M[ri] = _mo_ref_frame_M(plan.bl_refs[ri], XA)
    end
    @inbounds for bi in eachindex(plan.bl_edges)
        be = plan.bl_edges[bi]
        bf = plan.bl_refs[be.ref_idx]
        n0 = SVector{3, T}(bf.Q0_t[3, 1], bf.Q0_t[3, 2], bf.Q0_t[3, 3])
        gw = be.gw
        gl = be.gl
        b = _mo_get_pt(XA, gl) - _mo_get_pt(XA, gw)
        t_ij, we = _mo_bl_edge_target_weight(
            bl_M[be.ref_idx], n0, be.e0, b, be.l0_sq, be.h_a,
            be.s_blend, w_bl, be.inv_deg, eps_l2
        )
        if need_agg_t
            t_or = plan.bl_flip[bi] ? -t_ij : t_ij
            ai = plan.bl_to_agg[bi]
            agg_W[ai] += we
            agg_t[ai] += we * t_or
        end
        res = (X_cur[gl] - X_cur[gw]) - t_ij
        fr = we * res
        gX[gl] += fr
        gX[gw] -= fr
    end
    if need_agg_t
        n_core = length(plan.core_u)
        @inbounds for k in (n_core + 1):n_agg
            agg_t[k] = agg_t[k] / agg_W[k]
        end
        @inbounds for c in active_idx
            ga = plan.cor_v[1, c]
            gb = plan.cor_v[2, c]
            gc = plan.cor_v[3, c]
            gd = plan.cor_v[4, c]
            p0A = _mo_get_pt(XA, ga)
            k1 = plan.cor_edge_agg[1, c]
            k2 = plan.cor_edge_agg[2, c]
            k3 = plan.cor_edge_agg[3, c]
            t1 = k1 > 0 ? agg_t[k1] : (_mo_get_pt(XA, gb) - p0A)
            t2 = k2 > 0 ? agg_t[k2] : (_mo_get_pt(XA, gc) - p0A)
            t3 = k3 > 0 ? agg_t[k3] : (_mo_get_pt(XA, gd) - p0A)
            eps_sq = plan.cor_eps_sq[c]
            denA = sqrt((dot(t1, t1) + eps_sq) * (dot(t2, t2) + eps_sq) *
                        (dot(t3, t3) + eps_sq))
            tau, gt, _, _, _ = _mo_norm_det_val_grad(
                X_cur[ga], X_cur[gb], X_cur[gc], X_cur[gd], plan.cor_s[c] / denA
            )
            tau0 = plan.cor_tau0[c]
            s = one(T) - tau / tau0
            s > zero(T) || continue
            _, dphi, _ = _mo_barrier_eval_s(s, tau0, w_det)
            gX[ga] += dphi * gt[1]
            gX[gb] += dphi * gt[2]
            gX[gc] += dphi * gt[3]
            gX[gd] += dphi * gt[4]
        end
    end
    @inbounds for fi in 1:nf
        v = plan.free_verts[fi]
        g_out[fi] = J_cur[v]' * gX[v]
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        fi = plan.v2dof[plan.slave_master[k]]
        g_out[fi] += J_cur[vs]' * gX[vs]
    end
    return nothing
end

# Direct sliding-position forward evaluation for Enzyme Forward on cp_def_2d.
function _mo_eval_slide_positions!(
        X_slide_out::Matrix{T},
        cp_def_2d::AbstractArray{T, 3},
        u_star::Vector{T},
        th_star::Vector{T},
        plan::PostSmoothingPlan{T}
)::Nothing where {T <: AbstractFloat}
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    @inbounds for fi in 1:plan.n_free
        v = plan.free_verts[fi]
        if plan.is_sliding[v]
            pos = _mo_slide_pos(surf, cp_def_2d, v, u_star[fi], th_star[fi])
            X_slide_out[1, v] = pos[1]
            X_slide_out[2, v] = pos[2]
            X_slide_out[3, v] = pos[3]
        end
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        if plan.is_sliding[vs]
            fi = plan.v2dof[plan.slave_master[k]]
            pos = _mo_slide_pos(
                surf, cp_def_2d, vs, u_star[fi], th_star[fi] + plan.slave_dth[k]
            )
            X_slide_out[1, vs] = pos[1]
            X_slide_out[2, vs] = pos[2]
            X_slide_out[3, vs] = pos[3]
        end
    end
    return nothing
end

# --- Fixed-boundary (4-arg) EnzymeRules ---

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfig,
        ::Const{typeof(_post_smooth_kernel!)},
        ::Type{Const{Nothing}},
        X_out::Duplicated{Matrix{T}},
        XA::Duplicated{<:AbstractMatrix{T}},
        plan_c::Const{<:PostSmoothingPlan{T}},
        opts_c::Const{<:PostSmoothingOptions}
) where {T <: AbstractFloat}
    plan = plan_c.val
    opts = opts_c.val
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out.val, XA.val)
        copyto!(X_out.dval, XA.dval)
        return nothing
    end
    stats = _post_smooth_solve_fixed_stats!(X_out.val, XA.val, plan, opts)
    _mo_require_converged_for_ad(stats, opts, "fixed boundary forward AD")
    X_star = X_out.val
    nf = plan.n_free
    X_star_free = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        X_star_free[fi] = _mo_get_pt(X_star, plan.free_verts[fi])
    end
    stage = _mo_build_stage_data(XA.val, plan, opts)
    ac = _mo_build_active_corners(X_star, stage, plan)
    g_dummy = Vector{SVector{3, T}}(undef, nf)
    dg_dXA = fill(zero(SVector{3, T}), nf)
    Enzyme.autodiff(
        Enzyme.Forward,
        _mo_grad_full_wrt_XA!,
        Duplicated(g_dummy, dg_dXA),
        Duplicated(XA.val, XA.dval),
        Const(X_star_free),
        Const(ac.c_idx),
        Const(plan),
        Const(opts)
    )
    rhs = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        rhs[fi] = -dg_dXA[fi]
    end
    dX_free = fill(zero(SVector{3, T}), nf)
    lin_it, lin_rel = _mo_solve_adjoint_pcg!(
        dX_free, rhs, stage, X_star, plan, opts; tol = T(1.0e-10), maxit = 1000
    )
    _mo_require_linear_converged_for_ad(
        lin_it, lin_rel, T(1.0e-10), "fixed boundary forward AD"
    )
    copyto!(X_out.dval, XA.dval)
    @inbounds for fi in 1:nf
        v = plan.free_verts[fi]
        dx = dX_free[fi]
        X_out.dval[1, v] = dx[1]
        X_out.dval[2, v] = dx[2]
        X_out.dval[3, v] = dx[3]
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        vm = plan.slave_master[k]
        dm_diff = dX_free[plan.v2dof[vm]] - _mo_get_pt(XA.dval, vm)
        ds = plan.slave_rot[k] * dm_diff
        X_out.dval[1, vs] += ds[1]
        X_out.dval[2, vs] += ds[2]
        X_out.dval[3, vs] += ds[3]
    end
    return nothing
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_post_smooth_kernel!)},
        ::Type{Const{Nothing}},
        X_out::Duplicated{Matrix{T}},
        XA::Duplicated{<:AbstractMatrix{T}},
        plan_c::Const{<:PostSmoothingPlan{T}},
        opts_c::Const{<:PostSmoothingOptions}
) where {T <: AbstractFloat}
    plan = plan_c.val
    opts = opts_c.val
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out.val, XA.val)
        return EnzymeRules.AugmentedReturn(nothing, nothing, copy(X_out.val))
    end
    stats = _post_smooth_solve_fixed_stats!(X_out.val, XA.val, plan, opts)
    _mo_require_converged_for_ad(stats, opts, "fixed boundary reverse AD")
    return EnzymeRules.AugmentedReturn(nothing, nothing, copy(X_out.val))
end

function _mo_reverse_fixed_ift!(
        X_star::Matrix{T},
        X_bar::Matrix{T},
        XA_val::AbstractMatrix{T},
        XA_bar::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    if !opts.enabled || plan.n_free == 0
        XA_bar .+= X_bar
        fill!(X_bar, zero(T))
        return nothing
    end
    nf = plan.n_free
    X_star_free = Vector{SVector{3, T}}(undef, nf)
    g_free = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        v = plan.free_verts[fi]
        X_star_free[fi] = _mo_get_pt(X_star, v)
        g_free[fi] = _mo_get_pt(X_bar, v)
    end
    fixed_seen = trues(plan.n_vol)
    @inbounds for fi in 1:nf
        fixed_seen[plan.free_verts[fi]] = false
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        fixed_seen[vs] = false
        vm = plan.slave_master[k]
        xs_bar = _mo_get_pt(X_bar, vs)
        rt_bar = plan.slave_rot[k]' * xs_bar
        g_free[plan.v2dof[vm]] += rt_bar
        XA_bar[1, vs] += xs_bar[1]
        XA_bar[2, vs] += xs_bar[2]
        XA_bar[3, vs] += xs_bar[3]
        XA_bar[1, vm] -= rt_bar[1]
        XA_bar[2, vm] -= rt_bar[2]
        XA_bar[3, vm] -= rt_bar[3]
    end
    @inbounds for v in 1:plan.n_vol
        if fixed_seen[v]
            XA_bar[1, v] += X_bar[1, v]
            XA_bar[2, v] += X_bar[2, v]
            XA_bar[3, v] += X_bar[3, v]
        end
    end
    stage = _mo_build_stage_data(XA_val, plan, opts)
    lam = fill(zero(SVector{3, T}), nf)
    lin_it, lin_rel = _mo_solve_adjoint_pcg!(
        lam, g_free, stage, X_star, plan, opts; tol = T(1.0e-10), maxit = 1000
    )
    _mo_require_linear_converged_for_ad(
        lin_it, lin_rel, T(1.0e-10), "fixed boundary reverse AD"
    )
    ac = _mo_build_active_corners(X_star, stage, plan)
    g_dummy = Vector{SVector{3, T}}(undef, nf)
    g_seed = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        g_seed[fi] = -lam[fi]
    end
    Enzyme.autodiff(
        Enzyme.Reverse,
        _mo_grad_full_wrt_XA!,
        Duplicated(g_dummy, g_seed),
        Duplicated(copy(XA_val), XA_bar),
        Const(X_star_free),
        Const(ac.c_idx),
        Const(plan),
        Const(opts)
    )
    fill!(X_bar, zero(T))
    return nothing
end

function EnzymeRules.reverse(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_post_smooth_kernel!)},
        ::Type{Const{Nothing}},
        tape,
        X_out::Duplicated{Matrix{T}},
        XA::Duplicated{<:AbstractMatrix{T}},
        plan_c::Const{<:PostSmoothingPlan{T}},
        opts_c::Const{<:PostSmoothingOptions}
) where {T <: AbstractFloat}
    _mo_reverse_fixed_ift!(
        tape::Matrix{T}, X_out.dval, XA.val, XA.dval, plan_c.val, opts_c.val
    )
    return (nothing, nothing, nothing, nothing)
end

# --- Mixed 3-DOF / 2-DOF Sliding (5-arg) EnzymeRules ---

function _mo_build_sl_at_star(
        X_star::Matrix{T},
        u_star::Vector{T},
        th_star::Vector{T},
        cp_def_2d::AbstractArray{T, 3},
        stage::_MOStageData{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::_MOSlideState{T} where {T <: AbstractFloat}
    nf = plan.n_free
    d_star = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        v = plan.free_verts[fi]
        d_star[fi] = plan.is_sliding[v] ? zero(SVector{3, T}) :
                     (_mo_get_pt(X_star, v) - _mo_get_pt(stage.XA, v))
    end
    sl = _mo_alloc_slide_state(plan)
    g_tmp = Vector{SVector{3, T}}(undef, nf)
    X_tmp = similar(X_star)
    _mo_eval_energy_grad_slide!(
        g_tmp, X_tmp, sl, d_star, u_star, th_star, stage, plan, T(opts.untangle_weight)
    )
    return sl
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfig,
        ::Const{typeof(_post_smooth_kernel_slide!)},
        ::Type{Const{Nothing}},
        X_out::Duplicated{Matrix{T}},
        XA::Duplicated{<:AbstractMatrix{T}},
        cp2d_arg::Union{Duplicated{<:AbstractArray{T, 3}}, Const{<:AbstractArray{T, 3}}},
        plan_c::Const{<:PostSmoothingPlan{T}},
        opts_c::Const{<:PostSmoothingOptions}
) where {T <: AbstractFloat}
    plan = plan_c.val
    opts = opts_c.val
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out.val, XA.val)
        copyto!(X_out.dval, XA.dval)
        return nothing
    end
    if plan.slide_surf === nothing || !any(plan.is_sliding)
        return EnzymeRules.forward(
            config, Const(_post_smooth_kernel!), Const{Nothing},
            X_out, XA, plan_c, opts_c
        )
    end
    cp_val = cp2d_arg.val
    cp_has_d = cp2d_arg isa Duplicated
    cp_dval = cp_has_d ? cp2d_arg.dval : zero(cp_val)
    u_star, th_star, stats = _post_smooth_solve_slide!(
        X_out.val, XA.val, cp_val, plan, opts
    )
    _mo_require_converged_for_ad(stats, opts, "sliding boundary forward AD")
    X_star = X_out.val
    nf = plan.n_free
    X_star_free = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        X_star_free[fi] = _mo_get_pt(X_star, plan.free_verts[fi])
    end
    stage = _mo_build_stage_data(XA.val, plan, opts; cp_def_2d = cp_val)
    sl = _mo_build_sl_at_star(X_star, u_star, th_star, cp_val, stage, plan, opts)
    ac = _mo_build_active_corners(X_star, stage, plan)

    g_dummy = Vector{SVector{3, T}}(undef, nf)
    dg_act = fill(zero(SVector{3, T}), nf)
    Enzyme.autodiff(
        Enzyme.Forward,
        _mo_grad_full_wrt_active!,
        Duplicated(g_dummy, dg_act),
        Duplicated(XA.val, XA.dval),
        cp_has_d ? Duplicated(cp_val, cp_dval) : Const(cp_val),
        Const(X_star_free),
        Const(u_star),
        Const(th_star),
        Const(ac.c_idx),
        Const(plan),
        Const(opts)
    )
    rhs = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        rhs[fi] = -dg_act[fi]
    end
    d_zeta = fill(zero(SVector{3, T}), nf)
    lin_it, lin_rel = _mo_solve_adjoint_pcg_slide!(
        d_zeta, rhs, sl, stage, X_star, plan, opts; tol = T(1.0e-12), maxit = 1500
    )
    _mo_require_linear_converged_for_ad(
        lin_it, lin_rel, T(1.0e-10), "sliding boundary forward AD"
    )

    copyto!(X_out.dval, XA.dval)
    if cp_has_d
        X_sl_tmp = copy(X_star)
        dX_sl_dir = zeros(T, size(X_star))
        Enzyme.autodiff(
            Enzyme.Forward,
            _mo_eval_slide_positions!,
            Duplicated(X_sl_tmp, dX_sl_dir),
            Duplicated(cp_val, cp_dval),
            Const(u_star),
            Const(th_star),
            Const(plan)
        )
        @inbounds for fi in 1:nf
            v = plan.free_verts[fi]
            if plan.is_sliding[v]
                dx = sl.J_node[v] * d_zeta[fi]
                X_out.dval[1, v] = dX_sl_dir[1, v] + dx[1]
                X_out.dval[2, v] = dX_sl_dir[2, v] + dx[2]
                X_out.dval[3, v] = dX_sl_dir[3, v] + dx[3]
            else
                dx = d_zeta[fi]
                X_out.dval[1, v] = dx[1]
                X_out.dval[2, v] = dx[2]
                X_out.dval[3, v] = dx[3]
            end
        end
        @inbounds for k in eachindex(plan.slave_verts)
            vs = plan.slave_verts[k]
            vm = plan.slave_master[k]
            fi = plan.v2dof[vm]
            if plan.is_sliding[vs]
                dx = sl.J_node[vs] * d_zeta[fi]
                X_out.dval[1, vs] = dX_sl_dir[1, vs] + dx[1]
                X_out.dval[2, vs] = dX_sl_dir[2, vs] + dx[2]
                X_out.dval[3, vs] = dX_sl_dir[3, vs] + dx[3]
            else
                ds = plan.slave_rot[k] * (d_zeta[fi] - _mo_get_pt(XA.dval, vm))
                X_out.dval[1, vs] += ds[1]
                X_out.dval[2, vs] += ds[2]
                X_out.dval[3, vs] += ds[3]
            end
        end
    else
        @inbounds for fi in 1:nf
            v = plan.free_verts[fi]
            dx = plan.is_sliding[v] ? (sl.J_node[v] * d_zeta[fi]) : d_zeta[fi]
            X_out.dval[1, v] = dx[1]
            X_out.dval[2, v] = dx[2]
            X_out.dval[3, v] = dx[3]
        end
        @inbounds for k in eachindex(plan.slave_verts)
            vs = plan.slave_verts[k]
            vm = plan.slave_master[k]
            fi = plan.v2dof[vm]
            if plan.is_sliding[vs]
                dx = sl.J_node[vs] * d_zeta[fi]
                X_out.dval[1, vs] = dx[1]
                X_out.dval[2, vs] = dx[2]
                X_out.dval[3, vs] = dx[3]
            else
                ds = plan.slave_rot[k] * (d_zeta[fi] - _mo_get_pt(XA.dval, vm))
                X_out.dval[1, vs] += ds[1]
                X_out.dval[2, vs] += ds[2]
                X_out.dval[3, vs] += ds[3]
            end
        end
    end
    return nothing
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_post_smooth_kernel_slide!)},
        ::Type{Const{Nothing}},
        X_out::Duplicated{Matrix{T}},
        XA::Duplicated{<:AbstractMatrix{T}},
        cp2d_arg::Union{Duplicated{<:AbstractArray{T, 3}}, Const{<:AbstractArray{T, 3}}},
        plan_c::Const{<:PostSmoothingPlan{T}},
        opts_c::Const{<:PostSmoothingOptions}
) where {T <: AbstractFloat}
    plan = plan_c.val
    opts = opts_c.val
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out.val, XA.val)
        return EnzymeRules.AugmentedReturn(nothing, nothing, nothing)
    end
    if plan.slide_surf === nothing || !any(plan.is_sliding)
        stats_f = _post_smooth_solve_fixed_stats!(X_out.val, XA.val, plan, opts)
        _mo_require_converged_for_ad(stats_f, opts, "fixed boundary reverse AD")
        return EnzymeRules.AugmentedReturn(nothing, nothing, (copy(X_out.val), T[], T[]))
    end
    u_star, th_star, stats = _post_smooth_solve_slide!(
        X_out.val, XA.val, cp2d_arg.val, plan, opts
    )
    _mo_require_converged_for_ad(stats, opts, "sliding boundary reverse AD")
    return EnzymeRules.AugmentedReturn(nothing, nothing, (copy(X_out.val), u_star, th_star))
end

function _mo_reverse_slide_ift!(
        X_star::Matrix{T},
        u_star::Vector{T},
        th_star::Vector{T},
        X_bar::Matrix{T},
        XA_val::AbstractMatrix{T},
        XA_bar::AbstractMatrix{T},
        cp_val::AbstractArray{T, 3},
        cp_bar::AbstractArray{T, 3},
        cp_has_d::Bool,
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    stage = _mo_build_stage_data(XA_val, plan, opts; cp_def_2d = cp_val)
    sl = _mo_build_sl_at_star(X_star, u_star, th_star, cp_val, stage, plan, opts)
    nf = plan.n_free
    X_star_free = Vector{SVector{3, T}}(undef, nf)
    g_zeta = fill(zero(SVector{3, T}), nf)
    fixed_seen = trues(plan.n_vol)
    @inbounds for fi in 1:nf
        v = plan.free_verts[fi]
        fixed_seen[v] = false
        X_star_free[fi] = _mo_get_pt(X_star, v)
        xb = _mo_get_pt(X_bar, v)
        g_zeta[fi] += plan.is_sliding[v] ? (sl.J_node[v]' * xb) : xb
    end
    @inbounds for k in eachindex(plan.slave_verts)
        vs = plan.slave_verts[k]
        fixed_seen[vs] = false
        vm = plan.slave_master[k]
        fi = plan.v2dof[vm]
        xs_bar = _mo_get_pt(X_bar, vs)
        if plan.is_sliding[vs]
            g_zeta[fi] += sl.J_node[vs]' * xs_bar
        else
            rt_bar = plan.slave_rot[k]' * xs_bar
            g_zeta[fi] += rt_bar
            XA_bar[1, vs] += xs_bar[1]
            XA_bar[2, vs] += xs_bar[2]
            XA_bar[3, vs] += xs_bar[3]
            XA_bar[1, vm] -= rt_bar[1]
            XA_bar[2, vm] -= rt_bar[2]
            XA_bar[3, vm] -= rt_bar[3]
        end
    end
    @inbounds for v in 1:plan.n_vol
        if fixed_seen[v]
            XA_bar[1, v] += X_bar[1, v]
            XA_bar[2, v] += X_bar[2, v]
            XA_bar[3, v] += X_bar[3, v]
        end
    end
    if cp_has_d
        X_sl_tmp = copy(X_star)
        X_sl_seed = zeros(T, size(X_star))
        @inbounds for v in 1:plan.n_vol
            if plan.is_sliding[v]
                X_sl_seed[1, v] = X_bar[1, v]
                X_sl_seed[2, v] = X_bar[2, v]
                X_sl_seed[3, v] = X_bar[3, v]
            end
        end
        Enzyme.autodiff(
            Enzyme.Reverse,
            _mo_eval_slide_positions!,
            Duplicated(X_sl_tmp, X_sl_seed),
            Duplicated(copy(cp_val), cp_bar),
            Const(u_star),
            Const(th_star),
            Const(plan)
        )
    end

    lam = fill(zero(SVector{3, T}), nf)
    lin_it, lin_rel = _mo_solve_adjoint_pcg_slide!(
        lam, g_zeta, sl, stage, X_star, plan, opts; tol = T(1.0e-12), maxit = 1500
    )
    _mo_require_linear_converged_for_ad(
        lin_it, lin_rel, T(1.0e-10), "sliding boundary reverse AD"
    )
    ac = _mo_build_active_corners(X_star, stage, plan)
    g_dummy = Vector{SVector{3, T}}(undef, nf)
    g_seed = Vector{SVector{3, T}}(undef, nf)
    @inbounds for fi in 1:nf
        g_seed[fi] = -lam[fi]
    end
    Enzyme.autodiff(
        Enzyme.Reverse,
        _mo_grad_full_wrt_active!,
        Duplicated(g_dummy, g_seed),
        Duplicated(copy(XA_val), XA_bar),
        cp_has_d ? Duplicated(copy(cp_val), cp_bar) : Const(cp_val),
        Const(X_star_free),
        Const(u_star),
        Const(th_star),
        Const(ac.c_idx),
        Const(plan),
        Const(opts)
    )
    fill!(X_bar, zero(T))
    return nothing
end

function EnzymeRules.reverse(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_post_smooth_kernel_slide!)},
        ::Type{Const{Nothing}},
        tape,
        X_out::Duplicated{Matrix{T}},
        XA::Duplicated{<:AbstractMatrix{T}},
        cp2d_arg::Union{Duplicated{<:AbstractArray{T, 3}}, Const{<:AbstractArray{T, 3}}},
        plan_c::Const{<:PostSmoothingPlan{T}},
        opts_c::Const{<:PostSmoothingOptions}
) where {T <: AbstractFloat}
    plan = plan_c.val
    opts = opts_c.val
    X_bar = X_out.dval
    XA_bar = XA.dval
    if !opts.enabled || plan.n_free == 0 || tape === nothing
        XA_bar .+= X_bar
        fill!(X_bar, zero(T))
        return (nothing, nothing, nothing, nothing, nothing)
    end
    if plan.slide_surf === nothing || !any(plan.is_sliding)
        X_star_f, _, _ = tape::Tuple{Matrix{T}, Vector{T}, Vector{T}}
        _mo_reverse_fixed_ift!(X_star_f, X_bar, XA.val, XA_bar, plan, opts)
        return (nothing, nothing, nothing, nothing, nothing)
    end
    X_star, u_star, th_star = tape::Tuple{Matrix{T}, Vector{T}, Vector{T}}
    cp_val = cp2d_arg.val
    cp_has_d = cp2d_arg isa Duplicated
    cp_bar = cp_has_d ? cp2d_arg.dval : zeros(T, size(cp_val))
    _mo_reverse_slide_ift!(
        X_star, u_star, th_star, X_bar, XA.val, XA_bar,
        cp_val, cp_bar, cp_has_d, plan, opts
    )
    return (nothing, nothing, nothing, nothing, nothing)
end
