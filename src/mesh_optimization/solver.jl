# Stage-2 physical-space post-smoothing Newton-Krylov and adjoint MINRES drivers.
# Uses 1-level threaded 0-overlap 3x3 Block-Jacobi IC(0) (`_MOBlockRAS`) and reusable
# `Krylov.jl` (`cg!` / `minres!`) workspaces defined in `linear_solver.jl`.

@inline function _mo_apply_precond_neg!(
        p::Vector{SVector{3, T}},
        g::Vector{SVector{3, T}},
        P_cur::_MOBlockIC0{T},
        ras::_MOBlockRAS{T},
        kw::_MOKrylovWork{T},
        plan::PostSmoothingPlan{T}
)::Nothing where {T <: AbstractFloat}
    if ras.P >= 2
        _mo_pack_sv!(kw.b_buf, g)
        _mo_ras_ldiv!(kw.tmp_buf, ras, kw.b_buf)
        _mo_unpack_sv!(p, kw.tmp_buf)
    else
        _mo_apply_block_ic0!(p, P_cur, g, plan)
    end
    @inbounds for i in eachindex(p)
        p[i] = -p[i]
    end
    return nothing
end

# Shared preconditioner factorization helper for fixed and sliding Newton/adjoint solves.
function _mo_factor_precond!(
        ras::_MOBlockRAS{T},
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        w_det::T,
        extra_gn::_MOExtraFaceDiags{T};
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        hint_shift::T = zero(T)
)::Tuple{_MOBlockIC0{T}, T, T} where {T <: AbstractFloat}
    if ras.P >= 2
        ts_f = time_ns()
        sh = _mo_factor_ras!(ras, H_blocks, extra_gn; hint_shift = hint_shift)
        return (_MOBlockIC0{T}(SMatrix{3, 3, T, 9}[], 0, Int[], Int[]), sh,
            T((time_ns() - ts_f) * 1.0e-9))
    else
        ncp, nrv, H_gn_c = _mo_merge_active_face_diags(
            H_blocks, ac, plan, w_det; slide = slide, exact = false
        )
        ts_f = time_ns()
        P_cur, sh = _mo_build_block_ic0_raw_with_shift(
            H_gn_c, plan.n_free, ncp, nrv; hint_shift = hint_shift
        )
        return (P_cur, sh, T((time_ns() - ts_f) * 1.0e-9))
    end
end

# Shared Newton-CG step: assemble/reuse Gauss-Newton preconditioner, solve exact or GN
# system with Krylov.cg!, damp on non-descent, and fall back to preconditioned steepest descent.
function _mo_newton_step_dir!(
        p::Vector{SVector{3, T}},
        rhs::Vector{SVector{3, T}},
        g::Vector{SVector{3, T}},
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        H_exact::Vector{SMatrix{3, 3, T, 9}},
        base_blocks::Vector{SMatrix{3, 3, T, 9}},
        ac::_MOActiveCorners{T},
        plan::PostSmoothingPlan{T},
        ras::_MOBlockRAS{T},
        kw::_MOKrylovWork{T},
        P_cur::_MOBlockIC0{T},
        w_det::T,
        grel::T,
        damp::T,
        ic0_shift::T,
        last_ac::Vector{Int},
        last_damp::T,
        last_cg::Int,
        reuse_cnt::Int,
        last_step_norm::T,
        last_stp::T,
        has_fac::Bool,
        it::Int,
        max_cg::Int;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        want_exact::Bool = false
) where {T <: AbstractFloat}
    nf = plan.n_free
    n_act = length(ac.c_idx)
    t_asm = zero(T)
    t_fac = zero(T)
    empty_ex = _mo_empty_extra_diags(T)

    use_gn = slide !== nothing || !isempty(ac.c_idx)
    local H_gn_edge::Vector{SMatrix{3, 3, T, 9}}, extra_gn::_MOExtraFaceDiags{T}
    if use_gn
        ts = time_ns()
        _mo_assemble_precond_blocks!(
            H_blocks, base_blocks, ac, plan, w_det;
            slide = slide, damp_L = damp, exact = false
        )
        H_gn_edge = H_blocks
        extra_gn = w_det > zero(T) ?
                   _mo_collect_extra_face_diags(
            ac, plan, w_det; slide = slide, exact = false) :
                   empty_ex
        can_reuse = has_fac && (ac.c_idx == last_ac) && (damp == last_damp) &&
                    (last_cg <= 25) && (reuse_cnt < 4) &&
                    (grel < T(1.0e-2)) && (last_step_norm < T(1.0e-3))
        if can_reuse
            t_asm += T((time_ns() - ts) * 1.0e-9)
            reuse_cnt += 1
        else
            sh_hint = (n_act >= 2000 && it % 4 != 1) ? max(ic0_shift, zero(T)) : zero(T)
            t_asm += T((time_ns() - ts) * 1.0e-9)
            P_cur, ic0_shift, tf = _mo_factor_precond!(
                ras, H_blocks, ac, plan, w_det, extra_gn;
                slide = slide, hint_shift = sh_hint
            )
            t_fac += tf
            last_ac = copy(ac.c_idx)
            last_damp = damp
            reuse_cnt = 0
            has_fac = true
        end
    else
        H_gn_edge = base_blocks
        extra_gn = empty_ex
        if ras.P >= 2 && !isempty(last_ac)
            ts_f = time_ns()
            ic0_shift = _mo_factor_ras!(ras, base_blocks)
            t_fac += T((time_ns() - ts_f) * 1.0e-9)
        elseif ras.P < 2
            ic0_shift = zero(T)
        end
        last_ac = Int[]
    end

    @inbounds for i in 1:nf
        rhs[i] = -g[i]
    end
    eta = min(T(0.1), sqrt(max(grel, T(1.0e-18))))
    hit_neg = false
    tot_cg = 0
    t_spmv = zero(T)
    t_sol = zero(T)
    if want_exact
        ts_e = time_ns()
        _mo_assemble_precond_blocks!(
            H_exact, base_blocks, ac, plan, w_det;
            slide = slide, damp_L = damp, exact = true
        )
        extra_ex = w_det > zero(T) ?
                   _mo_collect_extra_face_diags(
            ac, plan, w_det; slide = slide, exact = true) :
                   empty_ex
        t_asm += T((time_ns() - ts_e) * 1.0e-9)
        n_cg, hit_neg, _, tsp, tso = _mo_krylov_cg_solve!(
            p, kw, H_exact, extra_ex, P_cur, ras, rhs, plan;
            rel_tol = eta, maxit = max_cg, linesearch = true
        )
        tot_cg += n_cg
        last_cg = n_cg
        t_spmv += tsp
        t_sol += tso
        if hit_neg
            n_cg_gn, _, _, tsp2, tso2 = _mo_krylov_cg_solve!(
                p, kw, H_gn_edge, extra_gn, P_cur, ras, rhs, plan;
                rel_tol = max(eta, T(0.05)), maxit = max_cg, linesearch = false
            )
            tot_cg += n_cg_gn
            last_cg = n_cg_gn
            t_spmv += tsp2
            t_sol += tso2
        end
    else
        n_cg, hit_neg, _, tsp, tso = _mo_krylov_cg_solve!(
            p, kw, H_gn_edge, extra_gn, P_cur, ras, rhs, plan;
            rel_tol = eta, maxit = max_cg, linesearch = false
        )
        tot_cg += n_cg
        last_cg = n_cg
        t_spmv += tsp
        t_sol += tso
    end

    gtp = _mo_vec_dot(g, p)
    if gtp >= zero(T)
        damp = max(T(1.0e-3), damp * T(10))
        ts_d = time_ns()
        _mo_assemble_precond_blocks!(
            H_blocks, base_blocks, ac, plan, w_det;
            slide = slide, damp_L = damp, exact = false
        )
        extra_gn = w_det > zero(T) ?
                   _mo_collect_extra_face_diags(
            ac, plan, w_det; slide = slide, exact = false) :
                   empty_ex
        t_asm += T((time_ns() - ts_d) * 1.0e-9)
        P_cur, ic0_shift, tf = _mo_factor_precond!(
            ras, H_blocks, ac, plan, w_det, extra_gn;
            slide = slide, hint_shift = max(ic0_shift, zero(T))
        )
        t_fac += tf
        last_damp = damp
        reuse_cnt = 0
        has_fac = true
        n_cg, hit_neg, _, tsp, tso = _mo_krylov_cg_solve!(
            p, kw, H_blocks, extra_gn, P_cur, ras, rhs, plan;
            rel_tol = max(eta, T(0.05)), maxit = max_cg, linesearch = false
        )
        tot_cg += n_cg
        last_cg = n_cg
        t_spmv += tsp
        t_sol += tso
        gtp = _mo_vec_dot(g, p)
        if gtp >= zero(T)
            _mo_apply_precond_neg!(p, g, P_cur, ras, kw, plan)
            gtp = _mo_vec_dot(g, p)
        end
    end
    return (
        gtp, hit_neg, tot_cg, last_cg, damp, ic0_shift, P_cur, last_ac, last_damp,
        reuse_cnt, has_fac, t_asm, t_fac, t_spmv, t_sol
    )
end

function _mo_newton_stage!(
        d::Vector{SVector{3, T}},
        stage::_MOStageData{T},
        P_base::_MOBlockIC0{T},
        ras::_MOBlockRAS{T},
        kw::_MOKrylovWork{T},
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        w_det::T;
        gtol::T = T(1.0e-8),
        max_newton::Int = 50,
        max_cg::Int = 200
)::Tuple{Symbol, Int, Int, T, Int, T, T, T, T, T} where {T <: AbstractFloat}
    nf = plan.n_free
    X_buf = similar(stage.XA)
    g, g_try, d_try = Vector{SVector{3, T}}(undef, nf), Vector{SVector{3, T}}(undef, nf),
    Vector{SVector{3, T}}(undef, nf)
    p, rhs, H_exact = Vector{SVector{3, T}}(undef, nf), Vector{SVector{3, T}}(undef, nf),
    similar(H_blocks)
    t_asm = t_fac = t_spmv = t_sol = zero(T)
    ts = time_ns()
    E, n_act = _mo_eval_energy_grad!(g, X_buf, d, stage, plan, w_det)
    g0_norm = max(_mo_vec_norm(g), _mo_vec_norm(stage.rhs_free), T(1.0e-30))
    t_asm += T((time_ns() - ts) * 1.0e-9)
    g_stop = max(gtol * g0_norm, stage.g_floor)
    damp = ic0_shift = zero(T)
    tot_cg = it_done = reuse_cnt = 0
    last_ac, last_damp, last_cg = Int[], T(-1), 999
    last_step_norm, last_stp = T(Inf), one(T)
    P_cur = P_base

    for it in 1:max_newton
        it_done = it
        gnorm = _mo_vec_norm(g)
        grel = gnorm / g0_norm
        gnorm <= g_stop && return (
            :converged, it - 1, tot_cg, grel, n_act, ic0_shift, t_asm, t_fac, t_spmv, t_sol
        )
        ts = time_ns()
        ac = _mo_build_active_corners(X_buf, stage, plan)
        n_act = length(ac.c_idx)
        t_asm += T((time_ns() - ts) * 1.0e-9)
        want_exact = !isempty(ac.c_idx) && (grel <= T(1.0e-3))
        P_in = isempty(ac.c_idx) ? P_base : P_cur
        gtp, hit_neg, n_cg, last_cg, damp, ic0_shift, P_cur, last_ac, last_damp,
        reuse_cnt, _, ta, tf, tsp, tso = _mo_newton_step_dir!(
            p, rhs, g, H_blocks, H_exact, stage.L_blocks, ac, plan, ras, kw, P_in,
            w_det, grel, damp, ic0_shift, last_ac, last_damp, last_cg, reuse_cnt,
            last_step_norm, last_stp, true, it, max_cg;
            slide = nothing, want_exact = want_exact
        )
        tot_cg += n_cg
        t_asm += ta
        t_fac += tf
        t_spmv += tsp
        t_sol += tso
        stp = one(T)
        accepted = false
        E_new, n_act_new = E, n_act
        for ls in 1:30
            @inbounds for i in 1:nf
                d_try[i] = d[i] + stp * p[i]
            end
            ts_l = time_ns()
            E_new, n_act_new = _mo_eval_energy_grad!(
                g_try, X_buf, d_try, stage, plan, w_det
            )
            t_asm += T((time_ns() - ts_l) * 1.0e-9)
            if isfinite(E_new) && (
                E_new <= E + T(1.0e-4) * stp * gtp ||
                (ls == 1 && abs(gtp) < T(1.0e-10) * max(abs(E), one(T)) &&
                 _mo_vec_norm(g_try) < gnorm)
            )
                accepted = true
                break
            end
            stp *= T(0.5)
        end
        if !accepted
            if damp < T(1.0e5)
                damp = max(T(1.0e-2), damp * T(10))
                ts_r = time_ns()
                _mo_apply_d!(X_buf, stage.XA, d, plan)
                t_asm += T((time_ns() - ts_r) * 1.0e-9)
                continue
            end
            return (
                :stalled, it, tot_cg, _mo_vec_norm(g) / g0_norm, n_act, ic0_shift,
                t_asm, t_fac, t_spmv, t_sol
            )
        end
        last_step_norm = stp * _mo_vec_norm(p)
        last_stp = stp
        copyto!(d, d_try)
        copyto!(g, g_try)
        E, n_act = E_new, n_act_new
        if !hit_neg && stp >= T(0.5)
            damp = damp > T(1.0e-8) ? damp * T(0.25) : zero(T)
        end
    end
    gnorm_end = _mo_vec_norm(g)
    grel_end = gnorm_end / g0_norm
    status_end = gnorm_end <= g_stop ? :converged : :max_iter
    return (
        status_end, it_done, tot_cg, grel_end, n_act, ic0_shift,
        t_asm, t_fac, t_spmv, t_sol
    )
end

function _mo_newton_stage_slide!(
        d::Vector{SVector{3, T}},
        u_cur::Vector{T},
        th_cur::Vector{T},
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        ras::_MOBlockRAS{T},
        kw::_MOKrylovWork{T},
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        w_det::T;
        g0_ref::T = zero(T),
        gtol::T = T(1.0e-8),
        max_newton::Int = 50,
        max_cg::Int = 300
)::Tuple{Symbol, Int, Int, T, Int, T, T, T, T, T} where {T <: AbstractFloat}
    nf = plan.n_free
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    inv_Lu = one(T) / surf.L_u
    X_buf = similar(stage.XA)
    g, g_try, d_try = Vector{SVector{3, T}}(undef, nf), Vector{SVector{3, T}}(undef, nf),
    Vector{SVector{3, T}}(undef, nf)
    u_try, th_try = Vector{T}(undef, nf), Vector{T}(undef, nf)
    p, rhs, H_exact = Vector{SVector{3, T}}(undef, nf), Vector{SVector{3, T}}(undef, nf),
    similar(H_blocks)
    t_asm = t_fac = t_spmv = t_sol = zero(T)
    ts = time_ns()
    E, n_act = _mo_eval_energy_grad_slide!(
        g, X_buf, sl, d, u_cur, th_cur, stage, plan, w_det
    )
    t_asm += T((time_ns() - ts) * 1.0e-9)
    g0_norm = max(g0_ref, _mo_vec_norm(g), T(1.0e-30))
    g_stop = max(gtol * g0_norm, stage.g_floor)
    damp = ic0_shift = zero(T)
    tot_cg = it_done = reuse_cnt = 0
    last_ac, last_damp, last_cg = Int[], T(-1), 999
    last_step_norm, last_stp = T(Inf), one(T)
    P_cur = _MOBlockIC0{T}(SMatrix{3, 3, T, 9}[], 0, Int[], Int[])
    has_fac = false
    empty_ac = _mo_empty_active_corners(T)

    for it in 1:max_newton
        it_done = it
        gnorm = _mo_vec_norm(g)
        grel = gnorm / g0_norm
        gnorm <= g_stop && return (
            :converged, it - 1, tot_cg, grel, n_act, ic0_shift, t_asm, t_fac, t_spmv, t_sol
        )
        ts = time_ns()
        ac = w_det > zero(T) ? _mo_build_active_corners(X_buf, stage, plan) : empty_ac
        n_act = length(ac.c_idx)
        _mo_assemble_L_slide_blocks!(sl, stage, plan)
        t_asm += T((time_ns() - ts) * 1.0e-9)
        want_exact = (w_det <= zero(T)) || (grel <= T(1.0e-3))
        gtp, hit_neg, n_cg, last_cg, damp, ic0_shift, P_cur, last_ac, last_damp,
        reuse_cnt, has_fac, ta, tf, tsp, tso = _mo_newton_step_dir!(
            p, rhs, g, H_blocks, H_exact, sl.L_slide_blocks, ac, plan, ras, kw, P_cur,
            w_det, grel, damp, ic0_shift, last_ac, last_damp, last_cg, reuse_cnt,
            last_step_norm, last_stp, has_fac, it, max_cg;
            slide = sl, want_exact = want_exact
        )
        tot_cg += n_cg
        t_asm += ta
        t_fac += tf
        t_spmv += tsp
        t_sol += tso
        stp = one(T)
        accepted = false
        E_new, n_act_new = E, n_act
        for ls in 1:30
            @inbounds for i in 1:nf
                v = plan.free_verts[i]
                if plan.is_sliding[v]
                    d_try[i] = zero(SVector{3, T})
                    u_try[i] = clamp(u_cur[i] + stp * p[i][1] * inv_Lu, zero(T), one(T))
                    th_try[i] = th_cur[i] + stp * p[i][2] / surf.r_ref[v]
                else
                    d_try[i] = d[i] + stp * p[i]
                    u_try[i] = u_cur[i]
                    th_try[i] = th_cur[i]
                end
            end
            ts_l = time_ns()
            E_new, n_act_new = _mo_eval_energy_grad_slide!(
                g_try, X_buf, sl, d_try, u_try, th_try, stage, plan, w_det
            )
            t_asm += T((time_ns() - ts_l) * 1.0e-9)
            if isfinite(E_new) && (
                E_new <= E + T(1.0e-4) * stp * gtp ||
                (ls == 1 && abs(gtp) < T(1.0e-10) * max(abs(E), one(T)) &&
                 _mo_vec_norm(g_try) < gnorm)
            )
                accepted = true
                break
            end
            stp *= T(0.5)
        end
        if !accepted
            # Restore sl jets & gX at the last accepted iterate before damping retry.
            ts_r = time_ns()
            _mo_eval_energy_grad_slide!(g, X_buf, sl, d, u_cur, th_cur, stage, plan, w_det)
            t_asm += T((time_ns() - ts_r) * 1.0e-9)
            if damp < T(1.0e5)
                damp = max(T(1.0e-2), damp * T(10))
                continue
            end
            return (
                :stalled, it, tot_cg, _mo_vec_norm(g) / g0_norm, n_act, ic0_shift,
                t_asm, t_fac, t_spmv, t_sol
            )
        end
        last_step_norm = stp * _mo_vec_norm(p)
        last_stp = stp
        copyto!(d, d_try)
        copyto!(u_cur, u_try)
        copyto!(th_cur, th_try)
        copyto!(g, g_try)
        E, n_act = E_new, n_act_new
        if !hit_neg && stp >= T(0.5)
            damp = damp > T(1.0e-8) ? damp * T(0.25) : zero(T)
        end
    end
    gnorm_end = _mo_vec_norm(g)
    grel_end = gnorm_end / g0_norm
    status_end = gnorm_end <= g_stop ? :converged : :max_iter
    return (
        status_end, it_done, tot_cg, grel_end, n_act, ic0_shift,
        t_asm, t_fac, t_spmv, t_sol
    )
end

function _mo_solve_adjoint_system!(
        lam::Vector{SVector{3, T}},
        rhs::Vector{SVector{3, T}},
        base_blocks::Vector{SMatrix{3, 3, T, 9}},
        stage::_MOStageData{T},
        X_star::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions;
        slide::Union{Nothing, _MOSlideState{T}} = nothing,
        tol::T = T(1.0e-10),
        maxit::Int = 1000,
        n_subdomains::Int = 0
)::Tuple{Int, T} where {T <: AbstractFloat}
    if _mo_vec_norm(rhs) <= T(1.0e-30)
        fill!(lam, zero(SVector{3, T}))
        return (0, zero(T))
    end
    w_det = T(opts.untangle_weight)
    ac = _mo_build_active_corners(X_star, stage, plan)
    nblk = length(plan.csr_rowval)
    H_gn = Vector{SMatrix{3, 3, T, 9}}(undef, nblk)
    H_ex = Vector{SMatrix{3, 3, T, 9}}(undef, nblk)
    _mo_assemble_precond_blocks!(
        H_gn, base_blocks, ac, plan, w_det; slide = slide, exact = false
    )
    _mo_assemble_precond_blocks!(
        H_ex, base_blocks, ac, plan, w_det; slide = slide, exact = true
    )
    extra_ex = _mo_collect_extra_face_diags(ac, plan, w_det; slide = slide, exact = true)
    ras = _mo_build_block_ras(H_gn, plan, stage.XA; n_subdomains = n_subdomains)
    kw = _mo_alloc_krylov_work(plan.n_free, ras)
    extra_gn = ras.P >= 2 ?
               _mo_collect_extra_face_diags(ac, plan, w_det; slide = slide, exact = false) :
               _mo_empty_extra_diags(T)
    P, _, _ = _mo_factor_precond!(ras, H_gn, ac, plan, w_det, extra_gn; slide = slide)
    it, rel = _mo_krylov_minres_solve!(
        lam, kw, H_ex, extra_ex, P, ras, rhs, plan; tol = tol, maxit = maxit
    )
    if !isfinite(rel) || rel > tol
        label = slide === nothing ? "adjoint" : "sliding adjoint"
        @warn "Post-smoothing $(label) MINRES did not reach tolerance" it=it rel=rel tol=tol
    end
    return (it, rel)
end

function _mo_solve_adjoint_pcg!(
        lam::Vector{SVector{3, T}}, rhs::Vector{SVector{3, T}}, stage::_MOStageData{T},
        X_star::AbstractMatrix{T}, plan::PostSmoothingPlan{T}, opts::PostSmoothingOptions;
        tol::T = T(1.0e-10), maxit::Int = 1000, n_subdomains::Int = 0
)::Tuple{Int, T} where {T <: AbstractFloat}
    return _mo_solve_adjoint_system!(
        lam, rhs, stage.L_blocks, stage, X_star, plan, opts;
        slide = nothing, tol = tol, maxit = maxit, n_subdomains = n_subdomains
    )
end

function _mo_solve_adjoint_pcg_slide!(
        lam::Vector{SVector{3, T}}, rhs::Vector{SVector{3, T}}, sl::_MOSlideState{T},
        stage::_MOStageData{T}, X_star::AbstractMatrix{T}, plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions;
        tol::T = T(1.0e-10), maxit::Int = 1000, n_subdomains::Int = 0
)::Tuple{Int, T} where {T <: AbstractFloat}
    _mo_assemble_L_slide_blocks!(sl, stage, plan)
    return _mo_solve_adjoint_system!(
        lam, rhs, sl.L_slide_blocks, stage, X_star, plan, opts;
        slide = sl, tol = tol, maxit = maxit, n_subdomains = n_subdomains
    )
end

# Fixed-boundary solve returning structured diagnostics for session & GUI reporting.
function _post_smooth_solve_fixed_stats!(
        X_out::Matrix{T}, XA::AbstractMatrix{T}, plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions; n_subdomains::Int = 0
)::PostSmoothingStats{T} where {T <: AbstractFloat}
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out, XA)
        return PostSmoothingStats{T}(; converged = true, status = :skipped)
    end
    t0 = time_ns()
    stage = _mo_build_stage_data(XA, plan, opts)
    ras = _mo_build_block_ras(stage.L_blocks, plan, XA; n_subdomains = n_subdomains)
    nf = plan.n_free
    kw = _mo_alloc_krylov_work(nf, ras)
    ts_f = time_ns()
    P_base = _MOBlockIC0{T}(SMatrix{3, 3, T, 9}[], 0, Int[], Int[])
    if ras.P >= 2
        sh0 = _mo_factor_ras!(ras, stage.L_blocks)
    else
        P_base, sh0 = _mo_build_block_ic0_with_shift(stage.L_blocks, plan)
    end
    t_fac = T((time_ns() - ts_f) * 1.0e-9)
    d = fill(zero(SVector{3, T}), nf)
    tot_cg = 0
    lin_rel = t_spmv = t_sol = zero(T)
    gtol = T(opts.grad_tol)
    if _mo_vec_norm(stage.rhs_free) > T(1.0e-30)
        tot_cg, _, lin_rel, t_spmv, t_sol = _mo_krylov_cg_solve!(
            d, kw, stage.L_blocks, _mo_empty_extra_diags(T), P_base, ras, stage.rhs_free,
            plan; rel_tol = T(1.0e-12), maxit = 1500, linesearch = false,
            compute_relres = true
        )
    end
    _mo_apply_d!(X_out, XA, d, plan)

    status = lin_rel <= gtol ? :converged : :max_iter
    tot_newt = n_act = 0
    grel, ic0_shift, t_asm = lin_rel, sh0, zero(T)
    w_det = T(opts.untangle_weight)
    if w_det > zero(T)
        _, n_act = _mo_eval_energy_grad!(
            Vector{SVector{3, T}}(undef, nf), similar(X_out), d, stage, plan, w_det
        )
        if n_act > 0
            H_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, length(plan.csr_rowval))
            ac_w = _mo_build_active_corners(X_out, stage, plan)
            has_neg = any(x -> x > one(T), ac_w.s)
            stages = (w_det > T(10) && (has_neg || n_act > 2000)) ?
                     ((T(1.0), max(gtol, T(1.0e-2)), 15),
                (T(10.0), max(gtol, T(1.0e-2)), 15),
                (w_det, gtol, opts.max_newton_iter)) :
                     ((w_det, gtol, opts.max_newton_iter),)
            for (wd_s, gt_s, mn_s) in stages
                status, ni, ci, grel, n_act, ic0_shift, ta, tf, tsp,
                tso = _mo_newton_stage!(
                    d, stage, P_base, ras, kw, H_blocks, plan, wd_s;
                    gtol = gt_s, max_newton = mn_s
                )
                tot_newt += ni
                tot_cg += ci
                t_asm += ta
                t_fac += tf
                t_spmv += tsp
                t_sol += tso
            end
            _mo_apply_d!(X_out, XA, d, plan)
        end
    end
    t_tot = T((time_ns() - t0) * 1.0e-9)
    conv = status === :converged && isfinite(grel)
    if !conv
        @warn "Post-smoothing (fixed boundary) did not reach grad_tol" status=status grel=grel gtol=gtol newt=tot_newt cg=tot_cg
    end
    return PostSmoothingStats{T}(;
        converged = conv, status = status, grel = isfinite(grel) ? grel : T(Inf),
        newton_iters = tot_newt, cg_iters = tot_cg, n_active_corners = n_act,
        ic0_shift = ic0_shift, solve_time_s = t_tot, asm_time_s = t_asm,
        fac_time_s = t_fac, spmv_time_s = t_spmv, sol_time_s = t_sol
    )
end

# Positional AD-safe entry point for strictly fixed-boundary zones (wrapped in adjoint.jl).
function _post_smooth_kernel!(
        X_out::Matrix{T}, XA::AbstractMatrix{T},
        plan::PostSmoothingPlan{T}, opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    _post_smooth_solve_fixed_stats!(X_out, XA, plan, opts)
    return nothing
end

# Core sliding solver returning converged absolute (u_star, th_star) and PostSmoothingStats.
function _post_smooth_solve_slide!(
        X_out::Matrix{T}, XA::AbstractMatrix{T}, cp_def_2d::AbstractArray{T, 3},
        plan::PostSmoothingPlan{T}, opts::PostSmoothingOptions;
        n_subdomains::Int = 0
)::Tuple{Vector{T}, Vector{T}, PostSmoothingStats{T}} where {T <: AbstractFloat}
    t0 = time_ns()
    nf = plan.n_free
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    u_cur, th_cur = _mo_init_slide_coords(
        XA, cp_def_2d, surf, plan.free_verts, plan.is_sliding
    )
    d = fill(zero(SVector{3, T}), nf)
    stage = _mo_build_stage_data(XA, plan, opts; cp_def_2d = cp_def_2d)
    sl = _mo_alloc_slide_state(plan)
    w_det, gtol = T(opts.untangle_weight), T(opts.grad_tol)
    H_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, length(plan.csr_rowval))

    g0 = Vector{SVector{3, T}}(undef, nf)
    # Compute Stage-0 reference norm purely at wd = 0 so a large barrier gradient at XA
    # cannot short-circuit the warm-up solve or cause barrier stages to exit prematurely.
    _mo_eval_energy_grad_slide!(
        g0, X_out, sl, d, u_cur, th_cur, stage, plan, zero(T)
    )
    g0_warm = max(_mo_vec_norm(g0), T(1.0e-30))
    n_act0 = 0
    if w_det > zero(T)
        _, n_act0 = _mo_eval_energy_grad_slide!(
            g0, X_out, sl, d, u_cur, th_cur, stage, plan, w_det
        )
    end
    _mo_assemble_L_slide_blocks!(sl, stage, plan)
    ras = _mo_build_block_ras(sl.L_slide_blocks, plan, XA; n_subdomains = n_subdomains)
    kw = _mo_alloc_krylov_work(nf, ras)

    warm_gtol = n_act0 > 0 ? max(gtol, T(1.0e-3)) : min(gtol, T(1.0e-8))
    warm_max = n_act0 > 0 ? 8 : max(opts.max_newton_iter, 40)
    status, tot_newt, tot_cg, grel, n_act_last, ic0_shift, t_asm,
    t_fac, t_spmv, t_sol = _mo_newton_stage_slide!(
        d, u_cur, th_cur, sl, stage, ras, kw, H_blocks, plan, zero(T);
        g0_ref = g0_warm, gtol = warm_gtol, max_newton = warm_max
    )
    if w_det > zero(T)
        _, n_act = _mo_eval_energy_grad_slide!(
            g0, X_out, sl, d, u_cur, th_cur, stage, plan, w_det
        )
        n_act_last = n_act
        if n_act > 0 || n_act0 > 0
            ac_w = _mo_build_active_corners(X_out, stage, plan)
            has_neg = any(x -> x > one(T), ac_w.s)
            stages = (w_det > T(10) && (has_neg || n_act > 2000)) ?
                     ((T(1.0), max(gtol, T(1.0e-2)), 15, 100),
                (T(10.0), max(gtol, T(1.0e-2)), 15, 100),
                (w_det, gtol, opts.max_newton_iter, 300)) :
                     ((w_det, gtol, opts.max_newton_iter, 300),)
            for (wd_s, gt_s, mn_s, mc_s) in stages
                # Use stage-local normalization on intermediate stages so barrier ramp-up
                # starts cleanly; normalize the final stage against the barrier-free g0_warm.
                gref_s = (wd_s < w_det) ? zero(T) : g0_warm
                status, ni, ci, grel, n_act_last, ic0_shift, ta,
                tf, tsp,
                tso = _mo_newton_stage_slide!(
                    d, u_cur, th_cur, sl, stage, ras, kw, H_blocks, plan, wd_s;
                    g0_ref = gref_s, gtol = gt_s, max_newton = mn_s, max_cg = mc_s
                )
                tot_newt += ni
                tot_cg += ci
                t_asm += ta
                t_fac += tf
                t_spmv += tsp
                t_sol += tso
            end
        end
    end
    _mo_apply_slide_state!(X_out, sl, d, u_cur, th_cur, stage, plan)
    t_tot = T((time_ns() - t0) * 1.0e-9)
    conv = status === :converged && isfinite(grel)
    if !conv
        @warn "Post-smoothing (sliding boundary) did not reach grad_tol" status=status grel=grel gtol=gtol newt=tot_newt cg=tot_cg n_act=n_act_last ic0_shift=ic0_shift
    end
    stats = PostSmoothingStats{T}(;
        converged = conv, status = status, grel = isfinite(grel) ? grel : T(Inf),
        newton_iters = tot_newt, cg_iters = tot_cg, n_active_corners = n_act_last,
        ic0_shift = ic0_shift, solve_time_s = t_tot, asm_time_s = t_asm,
        fac_time_s = t_fac, spmv_time_s = t_spmv, sol_time_s = t_sol
    )
    return u_cur, th_cur, stats
end

# Positional AD-safe entry point for zones with 2-DOF sliding surfaces (wrapped in adjoint.jl).
function _post_smooth_kernel_slide!(
        X_out::Matrix{T}, XA::AbstractMatrix{T}, cp_def_2d::AbstractArray{T, 3},
        plan::PostSmoothingPlan{T}, opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out, XA)
        return nothing
    end
    if plan.slide_surf === nothing || !any(plan.is_sliding)
        return _post_smooth_kernel!(X_out, XA, plan, opts)
    end
    _post_smooth_solve_slide!(X_out, XA, cp_def_2d, plan, opts)
    return nothing
end

"""
    post_smooth_mesh!(X_out, X_stage1, plan::PostSmoothingPlan, opts::PostSmoothingOptions) -> nothing
    post_smooth_mesh!(X_out, X_stage1, cp_def_2d, plan::PostSmoothingPlan, opts::PostSmoothingOptions) -> nothing

Run Stage-2 boundary-layer-aware variational post-smoothing (`E_core + E_BL + C²` fixed-scale
normalized corner-determinant `E_det`) starting from Stage-1 coordinates `X_stage1`, writing
the result into `X_out`. When `cp_def_2d` is supplied and `plan` defines sliding boundaries,
interior vertices on those boundaries slide tangentially in absolute `(u, θ)` coordinates
while remaining strictly locked to the deformed geometry. Automatically uses tapeless
implicit-function-theorem `EnzymeRules` during Forward and Reverse AD.
"""
function post_smooth_mesh!(
        X_out::Matrix{T}, X_stage1::AbstractMatrix{T},
        plan::PostSmoothingPlan{T}, opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    return _post_smooth_kernel!(X_out, X_stage1, plan, opts)
end

function post_smooth_mesh!(
        X_out::Matrix{T}, X_stage1::AbstractMatrix{T}, cp_def_2d::AbstractArray{T, 3},
        plan::PostSmoothingPlan{T}, opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    return _post_smooth_kernel_slide!(X_out, X_stage1, cp_def_2d, plan, opts)
end
