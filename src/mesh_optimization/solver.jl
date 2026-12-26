# Pure-Julia 3x3 block Incomplete Cholesky IC(0) preconditioner, scalar 1-shot SPD fast path,
# mixed 3-DOF Euclidean + 2-DOF sliding manifold Newton-CG solver, and adjoint PCG solver.

struct _MOBlockIC0{T <: AbstractFloat}
    L::Vector{SMatrix{3, 3, T, 9}}
    n::Int
end

@inline function _mo_chol3(A::SMatrix{
        3, 3, T, 9})::Tuple{SMatrix{3, 3, T, 9}, Bool} where {T}
    a11 = A[1, 1]
    a11 > zero(T) || return (zero(SMatrix{3, 3, T, 9}), false)
    l11 = sqrt(a11)
    l21 = A[2, 1] / l11
    l31 = A[3, 1] / l11
    d22 = A[2, 2] - l21 * l21
    d22 > zero(T) || return (zero(SMatrix{3, 3, T, 9}), false)
    l22 = sqrt(d22)
    l32 = (A[3, 2] - l31 * l21) / l22
    d33 = A[3, 3] - l31 * l31 - l32 * l32
    d33 > zero(T) || return (zero(SMatrix{3, 3, T, 9}), false)
    l33 = sqrt(d33)
    L = SMatrix{3, 3, T, 9}(
        l11, l21, l31,
        zero(T), l22, l32,
        zero(T), zero(T), l33
    )
    return (L, true)
end

@inline function _mo_solve_l3(L::SMatrix{3, 3, T, 9}, b::SVector{
        3, T})::SVector{3, T} where {T}
    y1 = b[1] / L[1, 1]
    y2 = (b[2] - L[2, 1] * y1) / L[2, 2]
    y3 = (b[3] - L[3, 1] * y1 - L[3, 2] * y2) / L[3, 3]
    return SVector{3, T}(y1, y2, y3)
end

@inline function _mo_solve_lt3(L::SMatrix{3, 3, T, 9}, y::SVector{
        3, T})::SVector{3, T} where {T}
    x3 = y[3] / L[3, 3]
    x2 = (y[2] - L[3, 2] * x3) / L[2, 2]
    x1 = (y[1] - L[2, 1] * x2 - L[3, 1] * x3) / L[1, 1]
    return SVector{3, T}(x1, x2, x3)
end

@inline function _mo_rmul_inv_lt3(
        M::SMatrix{3, 3, T, 9}, L::SMatrix{3, 3, T, 9}
)::SMatrix{3, 3, T, 9} where {T}
    r1 = _mo_solve_l3(L, SVector{3, T}(M[1, 1], M[1, 2], M[1, 3]))
    r2 = _mo_solve_l3(L, SVector{3, T}(M[2, 1], M[2, 2], M[2, 3]))
    r3 = _mo_solve_l3(L, SVector{3, T}(M[3, 1], M[3, 2], M[3, 3]))
    return SMatrix{3, 3, T, 9}(
        r1[1], r2[1], r3[1],
        r1[2], r2[2], r3[2],
        r1[3], r2[3], r3[3]
    )
end

function _mo_build_block_ic0_attempt(
        blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        shift::T
)::Union{Nothing, _MOBlockIC0{T}} where {T <: AbstractFloat}
    n = plan.n_free
    L = copy(blocks)
    colptr = plan.csr_colptr
    rowval = plan.csr_rowval
    id3 = SMatrix{3, 3, T, 9}(I)
    if shift > zero(T)
        @inbounds for j in 1:n
            p0 = colptr[j]
            d = L[p0]
            sc = max(d[1, 1], d[2, 2], d[3, 3], T(1.0e-30))
            L[p0] = d + (shift * sc) * id3
        end
    end
    pos = zeros(Int, n)
    @inbounds for j in 1:n
        p0 = colptr[j]
        p1 = colptr[j + 1] - 1
        dj = T(0.5) * (L[p0] + L[p0]')
        Lj, ok = _mo_chol3(dj)
        ok || return nothing
        L[p0] = Lj
        for p in (p0 + 1):p1
            L[p] = _mo_rmul_inv_lt3(L[p], Lj)
            pos[rowval[p]] = p
        end
        for pk in (p0 + 1):p1
            k = rowval[pk]
            Lkj_t = L[pk]'
            kp0 = colptr[k]
            kp1 = colptr[k + 1] - 1
            for q in kp0:kp1
                pi_j = pos[rowval[q]]
                pi_j > 0 && (L[q] -= L[pi_j] * Lkj_t)
            end
        end
        for p in (p0 + 1):p1
            pos[rowval[p]] = 0
        end
    end
    return _MOBlockIC0{T}(L, n)
end

function _mo_build_block_ic0(
        blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T}
)::_MOBlockIC0{T} where {T <: AbstractFloat}
    for sh in (0.0, 1.0e-8, 1.0e-6, 1.0e-4, 1.0e-3, 1.0e-2, 5.0e-2, 0.2, 1.0)
        P = _mo_build_block_ic0_attempt(blocks, plan, T(sh))
        P !== nothing && return P
    end
    n = plan.n_free
    L = fill(zero(SMatrix{3, 3, T, 9}), length(blocks))
    @inbounds for j in 1:n
        p0 = plan.csr_colptr[j]
        d = T(0.5) * (blocks[p0] + blocks[p0]')
        Lj, ok = _mo_chol3(d)
        if !ok
            s = max(abs(d[1, 1]), abs(d[2, 2]), abs(d[3, 3]), one(T))
            L[p0] = sqrt(s) * SMatrix{3, 3, T, 9}(I)
        else
            L[p0] = Lj
        end
    end
    return _MOBlockIC0{T}(L, n)
end

function _mo_apply_block_ic0!(
        z::Vector{SVector{3, T}},
        P::_MOBlockIC0{T},
        r::Vector{SVector{3, T}},
        plan::PostSmoothingPlan{T}
) where {T <: AbstractFloat}
    n = P.n
    L = P.L
    colptr = plan.csr_colptr
    rowval = plan.csr_rowval
    copyto!(z, r)
    @inbounds for j in 1:n
        p0 = colptr[j]
        p1 = colptr[j + 1] - 1
        yj = _mo_solve_l3(L[p0], z[j])
        z[j] = yj
        for p in (p0 + 1):p1
            z[rowval[p]] -= L[p] * yj
        end
    end
    @inbounds for j in n:-1:1
        p0 = colptr[j]
        p1 = colptr[j + 1] - 1
        s = z[j]
        for p in (p0 + 1):p1
            s -= L[p]' * z[rowval[p]]
        end
        z[j] = _mo_solve_lt3(L[p0], s)
    end
    return nothing
end

@inline function _mo_vec_dot(
        a::Vector{SVector{3, T}}, b::Vector{SVector{3, T}}
)::T where {T <: AbstractFloat}
    s = zero(T)
    @inbounds for i in eachindex(a)
        s += dot(a[i], b[i])
    end
    return s
end

@inline function _mo_vec_norm(a::Vector{SVector{3, T}})::T where {T <: AbstractFloat}
    return sqrt(max(_mo_vec_dot(a, a), zero(T)))
end

function _mo_block_spmv!(
        y::Vector{SVector{3, T}},
        blocks::Vector{SMatrix{3, 3, T, 9}},
        x::Vector{SVector{3, T}},
        plan::PostSmoothingPlan{T}
) where {T <: AbstractFloat}
    nf = plan.n_free
    fill!(y, zero(SVector{3, T}))
    @inbounds for j in 1:nf
        xj = x[j]
        p0 = plan.csr_colptr[j]
        p1 = plan.csr_colptr[j + 1] - 1
        dacc = blocks[p0] * xj
        for p in (p0 + 1):p1
            i = plan.csr_rowval[p]
            B = blocks[p]
            y[i] += B * xj
            dacc += B' * x[i]
        end
        y[j] += dacc
    end
    return nothing
end

function _mo_pcg_linear!(
        x::Vector{SVector{3, T}},
        blocks::Vector{SMatrix{3, 3, T, 9}},
        P::_MOBlockIC0{T},
        b::Vector{SVector{3, T}},
        plan::PostSmoothingPlan{T};
        tol::T = T(1.0e-12),
        maxit::Int = 500
)::Tuple{Int, T} where {T <: AbstractFloat}
    nf = plan.n_free
    r = copy(b)
    if _mo_vec_norm(x) > zero(T)
        Ax = Vector{SVector{3, T}}(undef, nf)
        _mo_block_spmv!(Ax, blocks, x, plan)
        @inbounds for i in 1:nf
            r[i] -= Ax[i]
        end
    end
    bnorm = max(_mo_vec_norm(b), T(1.0e-30))
    z = Vector{SVector{3, T}}(undef, nf)
    _mo_apply_block_ic0!(z, P, r, plan)
    p = copy(z)
    rz = _mo_vec_dot(r, z)
    Ap = Vector{SVector{3, T}}(undef, nf)
    it = 0
    for k in 1:maxit
        it = k
        _mo_block_spmv!(Ap, blocks, p, plan)
        pAp = _mo_vec_dot(p, Ap)
        pAp <= zero(T) && break
        alpha = rz / pAp
        @inbounds for i in 1:nf
            x[i] += alpha * p[i]
            r[i] -= alpha * Ap[i]
        end
        rel = _mo_vec_norm(r) / bnorm
        rel <= tol && return (it, rel)
        _mo_apply_block_ic0!(z, P, r, plan)
        rz_new = _mo_vec_dot(r, z)
        beta = rz_new / rz
        @inbounds for i in 1:nf
            p[i] = z[i] + beta * p[i]
        end
        rz = rz_new
    end
    return (it, _mo_vec_norm(r) / bnorm)
end

function _mo_steihaug_cg!(
        p::Vector{SVector{3, T}},
        g::Vector{SVector{3, T}},
        stage::_MOStageData{T},
        ac::_MOActiveCorners{T},
        P::_MOBlockIC0{T},
        plan::PostSmoothingPlan{T},
        w_det::T;
        rel_tol::T = T(0.1),
        maxit::Int = 200,
        damp_L::T = zero(T),
        gauss_newton::Bool = false
)::Tuple{Int, Bool} where {T <: AbstractFloat}
    nf = plan.n_free
    fill!(p, zero(SVector{3, T}))
    r = Vector{SVector{3, T}}(undef, nf)
    @inbounds for i in 1:nf
        r[i] = -g[i]
    end
    z = Vector{SVector{3, T}}(undef, nf)
    _mo_apply_block_ic0!(z, P, r, plan)
    d = copy(z)
    rz = _mo_vec_dot(r, z)
    g_m_norm = sqrt(max(rz, zero(T)))
    Hd = Vector{SVector{3, T}}(undef, nf)
    n_cg = 0
    hit_neg = false
    for k in 1:maxit
        n_cg = k
        _mo_apply_hvp!(
            Hd, d, stage, ac, plan, w_det; damp_L = damp_L, gauss_newton = gauss_newton
        )
        dHd = _mo_vec_dot(d, Hd)
        if dHd <= T(1.0e-16) * max(_mo_vec_dot(d, d), T(1.0e-30))
            hit_neg = true
            k == 1 && copyto!(p, z)
            return (n_cg, hit_neg)
        end
        alpha = rz / dHd
        @inbounds for i in 1:nf
            p[i] += alpha * d[i]
            r[i] -= alpha * Hd[i]
        end
        _mo_apply_block_ic0!(z, P, r, plan)
        rz_new = _mo_vec_dot(r, z)
        if sqrt(max(rz_new, zero(T))) <= rel_tol * g_m_norm
            return (n_cg, hit_neg)
        end
        beta = rz_new / rz
        @inbounds for i in 1:nf
            d[i] = z[i] + beta * d[i]
        end
        rz = rz_new
    end
    return (n_cg, hit_neg)
end

function _mo_steihaug_cg_slide!(
        p::Vector{SVector{3, T}},
        g::Vector{SVector{3, T}},
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        ac::_MOActiveCorners{T},
        P::_MOBlockIC0{T},
        plan::PostSmoothingPlan{T},
        w_bl::T,
        w_det::T;
        rel_tol::T = T(0.1),
        maxit::Int = 300,
        damp_L::T = zero(T),
        gauss_newton::Bool = false
)::Tuple{Int, Bool} where {T <: AbstractFloat}
    nf = plan.n_free
    fill!(p, zero(SVector{3, T}))
    r = Vector{SVector{3, T}}(undef, nf)
    @inbounds for i in 1:nf
        r[i] = -g[i]
    end
    z = Vector{SVector{3, T}}(undef, nf)
    _mo_apply_block_ic0!(z, P, r, plan)
    d = copy(z)
    rz = _mo_vec_dot(r, z)
    g_m_norm = sqrt(max(rz, zero(T)))
    Hd = Vector{SVector{3, T}}(undef, nf)
    n_cg = 0
    hit_neg = false
    for k in 1:maxit
        n_cg = k
        _mo_apply_hvp_slide!(
            Hd, d, sl, stage, ac, plan, w_bl, w_det;
            damp_L = damp_L, gauss_newton = gauss_newton
        )
        dHd = _mo_vec_dot(d, Hd)
        if dHd <= T(1.0e-16) * max(_mo_vec_dot(d, d), T(1.0e-30))
            hit_neg = true
            k == 1 && copyto!(p, z)
            return (n_cg, hit_neg)
        end
        alpha = rz / dHd
        @inbounds for i in 1:nf
            p[i] += alpha * d[i]
            r[i] -= alpha * Hd[i]
        end
        _mo_apply_block_ic0!(z, P, r, plan)
        rz_new = _mo_vec_dot(r, z)
        if sqrt(max(rz_new, zero(T))) <= rel_tol * g_m_norm
            return (n_cg, hit_neg)
        end
        beta = rz_new / rz
        @inbounds for i in 1:nf
            d[i] = z[i] + beta * d[i]
        end
        rz = rz_new
    end
    return (n_cg, hit_neg)
end

function _mo_newton_stage!(
        d::Vector{SVector{3, T}},
        stage::_MOStageData{T},
        P_base::_MOBlockIC0{T},
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        w_det::T;
        gtol::T = T(1.0e-8),
        max_newton::Int = 50,
        max_cg::Int = 200
)::Tuple{Symbol, Int, Int, T} where {T <: AbstractFloat}
    nf = plan.n_free
    X_buf = similar(stage.XA)
    g = Vector{SVector{3, T}}(undef, nf)
    g_try = Vector{SVector{3, T}}(undef, nf)
    d_try = Vector{SVector{3, T}}(undef, nf)
    p = Vector{SVector{3, T}}(undef, nf)

    d_zero = fill(zero(SVector{3, T}), nf)
    _mo_eval_energy_grad!(g, X_buf, d_zero, stage, plan, w_det)
    g0_norm = max(_mo_vec_norm(g), _mo_vec_norm(stage.rhs_free), T(1.0e-30))
    E, n_act = _mo_eval_energy_grad!(g, X_buf, d, stage, plan, w_det)
    damp = zero(T)
    tot_cg = 0
    it_done = 0
    for it in 1:max_newton
        it_done = it
        grel = _mo_vec_norm(g) / g0_norm
        grel <= gtol && return (:converged, it - 1, tot_cg, grel)
        ac = _mo_build_active_corners(X_buf, stage, plan)
        P_cur = if !isempty(ac.c_idx)
            _mo_assemble_precond_blocks!(H_blocks, stage, ac, plan, w_det; damp_L = damp)
            _mo_build_block_ic0(H_blocks, plan)
        else
            P_base
        end
        eta = min(T(0.1), sqrt(max(grel, T(1.0e-18))))
        n_cg, hit_neg = _mo_steihaug_cg!(
            p, g, stage, ac, P_cur, plan, w_det;
            rel_tol = eta, maxit = max_cg, damp_L = damp, gauss_newton = false
        )
        tot_cg += n_cg
        if hit_neg && !isempty(ac.c_idx)
            n_cg_gn, _ = _mo_steihaug_cg!(
                p, g, stage, ac, P_cur, plan, w_det;
                rel_tol = max(eta, T(0.05)), maxit = max_cg, damp_L = damp,
                gauss_newton = true
            )
            tot_cg += n_cg_gn
        end
        gtp = _mo_vec_dot(g, p)
        if gtp >= zero(T)
            damp = max(T(1.0e-3), damp * T(10))
            _mo_assemble_precond_blocks!(H_blocks, stage, ac, plan, w_det; damp_L = damp)
            P_cur = _mo_build_block_ic0(H_blocks, plan)
            n_cg, hit_neg = _mo_steihaug_cg!(
                p, g, stage, ac, P_cur, plan, w_det;
                rel_tol = max(eta, T(0.05)), maxit = max_cg, damp_L = damp,
                gauss_newton = true
            )
            tot_cg += n_cg
            gtp = _mo_vec_dot(g, p)
            if gtp >= zero(T)
                _mo_apply_block_ic0!(p, P_cur, g, plan)
                @inbounds for i in 1:nf
                    p[i] = -p[i]
                end
                gtp = _mo_vec_dot(g, p)
            end
        end
        stp = one(T)
        accepted = false
        E_new = E
        n_act_new = n_act
        for _ in 1:30
            @inbounds for i in 1:nf
                d_try[i] = d[i] + stp * p[i]
            end
            E_new, n_act_new = _mo_eval_energy_grad!(
                g_try, X_buf, d_try, stage, plan, w_det)
            if isfinite(E_new) && E_new <= E + T(1.0e-4) * stp * gtp
                accepted = true
                break
            end
            stp *= T(0.5)
        end
        if !accepted
            if damp < T(1.0e5)
                damp = max(T(1.0e-2), damp * T(10))
                continue
            end
            return (:stalled, it, tot_cg, _mo_vec_norm(g) / g0_norm)
        end
        copyto!(d, d_try)
        copyto!(g, g_try)
        E = E_new
        n_act = n_act_new
        if !hit_neg && stp >= T(0.5)
            damp = damp > T(1.0e-8) ? damp * T(0.25) : zero(T)
        end
    end
    return (:max_iter, it_done, tot_cg, _mo_vec_norm(g) / g0_norm)
end

function _mo_newton_stage_slide!(
        d::Vector{SVector{3, T}},
        u_cur::Vector{T},
        th_cur::Vector{T},
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        H_blocks::Vector{SMatrix{3, 3, T, 9}},
        plan::PostSmoothingPlan{T},
        w_bl::T,
        w_det::T;
        g0_ref::T = zero(T),
        gtol::T = T(1.0e-8),
        max_newton::Int = 50,
        max_cg::Int = 300
)::Tuple{Symbol, Int, Int, T} where {T <: AbstractFloat}
    nf = plan.n_free
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    inv_Lu = one(T) / surf.L_u
    X_buf = similar(stage.XA)
    g = Vector{SVector{3, T}}(undef, nf)
    g_try = Vector{SVector{3, T}}(undef, nf)
    d_try = Vector{SVector{3, T}}(undef, nf)
    u_try = Vector{T}(undef, nf)
    th_try = Vector{T}(undef, nf)
    p = Vector{SVector{3, T}}(undef, nf)

    E, _ = _mo_eval_energy_grad_slide!(
        g, X_buf, sl, d, u_cur, th_cur, stage, plan, w_bl, w_det
    )
    g0_norm = max(g0_ref, _mo_vec_norm(g), T(1.0e-30))
    damp = zero(T)
    tot_cg = 0
    it_done = 0
    for it in 1:max_newton
        it_done = it
        grel = _mo_vec_norm(g) / g0_norm
        grel <= gtol && return (:converged, it - 1, tot_cg, grel)
        ac = _mo_build_active_corners(X_buf, stage, plan)
        _mo_assemble_L_slide_blocks!(sl, stage, plan, w_bl)
        _mo_assemble_precond_blocks_slide!(
            H_blocks, sl, stage, ac, plan, w_bl, w_det; damp_L = damp
        )
        P_cur = _mo_build_block_ic0(H_blocks, plan)
        eta = min(T(0.1), sqrt(max(grel, T(1.0e-18))))
        n_cg, hit_neg = _mo_steihaug_cg_slide!(
            p, g, sl, stage, ac, P_cur, plan, w_bl, w_det;
            rel_tol = eta, maxit = max_cg, damp_L = damp, gauss_newton = false
        )
        tot_cg += n_cg
        if hit_neg
            n_cg_gn, _ = _mo_steihaug_cg_slide!(
                p, g, sl, stage, ac, P_cur, plan, w_bl, w_det;
                rel_tol = max(eta, T(0.05)), maxit = max_cg, damp_L = damp,
                gauss_newton = true
            )
            tot_cg += n_cg_gn
        end
        gtp = _mo_vec_dot(g, p)
        if gtp >= zero(T)
            damp = max(T(1.0e-3), damp * T(10))
            _mo_assemble_precond_blocks_slide!(
                H_blocks, sl, stage, ac, plan, w_bl, w_det; damp_L = damp
            )
            P_cur = _mo_build_block_ic0(H_blocks, plan)
            n_cg, hit_neg = _mo_steihaug_cg_slide!(
                p, g, sl, stage, ac, P_cur, plan, w_bl, w_det;
                rel_tol = max(eta, T(0.05)), maxit = max_cg, damp_L = damp,
                gauss_newton = true
            )
            tot_cg += n_cg
            gtp = _mo_vec_dot(g, p)
            if gtp >= zero(T)
                _mo_apply_block_ic0!(p, P_cur, g, plan)
                @inbounds for i in 1:nf
                    p[i] = -p[i]
                end
                gtp = _mo_vec_dot(g, p)
            end
        end
        stp = one(T)
        accepted = false
        E_new = E
        for _ in 1:30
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
            E_new, _ = _mo_eval_energy_grad_slide!(
                g_try, X_buf, sl, d_try, u_try, th_try, stage, plan, w_bl, w_det
            )
            if isfinite(E_new) && E_new <= E + T(1.0e-4) * stp * gtp
                accepted = true
                break
            end
            stp *= T(0.5)
        end
        if !accepted
            # Restore sl jets & gX at the last accepted iterate before damping retry.
            _mo_eval_energy_grad_slide!(
                g, X_buf, sl, d, u_cur, th_cur, stage, plan, w_bl, w_det
            )
            if damp < T(1.0e5)
                damp = max(T(1.0e-2), damp * T(10))
                continue
            end
            return (:stalled, it, tot_cg, _mo_vec_norm(g) / g0_norm)
        end
        copyto!(d, d_try)
        copyto!(u_cur, u_try)
        copyto!(th_cur, th_try)
        copyto!(g, g_try)
        E = E_new
        if !hit_neg && stp >= T(0.5)
            damp = damp > T(1.0e-8) ? damp * T(0.25) : zero(T)
        end
    end
    return (:max_iter, it_done, tot_cg, _mo_vec_norm(g) / g0_norm)
end

function _mo_solve_adjoint_pcg!(
        lam::Vector{SVector{3, T}},
        rhs::Vector{SVector{3, T}},
        stage::_MOStageData{T},
        X_star::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions;
        tol::T = T(1.0e-10),
        maxit::Int = 1000
)::Tuple{Int, T} where {T <: AbstractFloat}
    nf = plan.n_free
    w_det = T(opts.untangle_weight)
    ac = _mo_build_active_corners(X_star, stage, plan)
    H_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, length(plan.csr_rowval))
    _mo_assemble_precond_blocks!(H_blocks, stage, ac, plan, w_det)
    P = _mo_build_block_ic0(H_blocks, plan)

    fill!(lam, zero(SVector{3, T}))
    r = copy(rhs)
    rnorm0 = max(_mo_vec_norm(rhs), T(1.0e-30))
    z = Vector{SVector{3, T}}(undef, nf)
    _mo_apply_block_ic0!(z, P, r, plan)
    p = copy(z)
    rz = _mo_vec_dot(r, z)
    Hp = Vector{SVector{3, T}}(undef, nf)
    it = 0
    for k in 1:maxit
        it = k
        _mo_apply_hvp!(Hp, p, stage, ac, plan, w_det)
        pHp = _mo_vec_dot(p, Hp)
        pHp <= zero(T) && break
        alpha = rz / pHp
        @inbounds for i in 1:nf
            lam[i] += alpha * p[i]
            r[i] -= alpha * Hp[i]
        end
        rel = _mo_vec_norm(r) / rnorm0
        rel <= tol && return (it, rel)
        _mo_apply_block_ic0!(z, P, r, plan)
        rz_new = _mo_vec_dot(r, z)
        beta = rz_new / rz
        @inbounds for i in 1:nf
            p[i] = z[i] + beta * p[i]
        end
        rz = rz_new
    end
    return (it, _mo_vec_norm(r) / rnorm0)
end

function _mo_solve_adjoint_pcg_slide!(
        lam::Vector{SVector{3, T}},
        rhs::Vector{SVector{3, T}},
        sl::_MOSlideState{T},
        stage::_MOStageData{T},
        X_star::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions;
        tol::T = T(1.0e-10),
        maxit::Int = 1000
)::Tuple{Int, T} where {T <: AbstractFloat}
    nf = plan.n_free
    w_bl = T(opts.bl_weight)
    w_det = T(opts.untangle_weight)
    ac = _mo_build_active_corners(X_star, stage, plan)
    _mo_assemble_L_slide_blocks!(sl, stage, plan, w_bl)
    H_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, length(plan.csr_rowval))
    _mo_assemble_precond_blocks_slide!(H_blocks, sl, stage, ac, plan, w_bl, w_det)
    P = _mo_build_block_ic0(H_blocks, plan)

    fill!(lam, zero(SVector{3, T}))
    r = copy(rhs)
    rnorm0 = max(_mo_vec_norm(rhs), T(1.0e-30))
    z = Vector{SVector{3, T}}(undef, nf)
    _mo_apply_block_ic0!(z, P, r, plan)
    p = copy(z)
    rz = _mo_vec_dot(r, z)
    Hp = Vector{SVector{3, T}}(undef, nf)
    it = 0
    for k in 1:maxit
        it = k
        _mo_apply_hvp_slide!(Hp, p, sl, stage, ac, plan, w_bl, w_det)
        pHp = _mo_vec_dot(p, Hp)
        pHp <= zero(T) && break
        alpha = rz / pHp
        @inbounds for i in 1:nf
            lam[i] += alpha * p[i]
            r[i] -= alpha * Hp[i]
        end
        rel = _mo_vec_norm(r) / rnorm0
        rel <= tol && return (it, rel)
        _mo_apply_block_ic0!(z, P, r, plan)
        rz_new = _mo_vec_dot(r, z)
        beta = rz_new / rz
        @inbounds for i in 1:nf
            p[i] = z[i] + beta * p[i]
        end
        rz = rz_new
    end
    return (it, _mo_vec_norm(r) / rnorm0)
end

# Positional AD-safe entry point for strictly fixed-boundary zones (wrapped in adjoint.jl).
function _post_smooth_kernel!(
        X_out::Matrix{T},
        XA::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    if !opts.enabled || plan.n_free == 0
        copyto!(X_out, XA)
        return nothing
    end
    stage = _mo_build_stage_data(XA, plan, opts)
    P_base = _mo_build_block_ic0(stage.L_blocks, plan)
    nf = plan.n_free
    d = fill(zero(SVector{3, T}), nf)
    rhs_norm = _mo_vec_norm(stage.rhs_free)
    if rhs_norm > T(1.0e-30)
        _mo_pcg_linear!(d, stage.L_blocks, P_base, stage.rhs_free, plan; tol = T(1.0e-12))
    end
    _mo_apply_d!(X_out, XA, d, plan)

    w_det = T(opts.untangle_weight)
    gtol = T(opts.grad_tol)
    if w_det > zero(T)
        g_chk = Vector{SVector{3, T}}(undef, nf)
        X_buf = similar(X_out)
        _, n_act = _mo_eval_energy_grad!(g_chk, X_buf, d, stage, plan, w_det)
        if n_act > 0
            H_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, length(plan.csr_rowval))
            if n_act > 200 && w_det > T(10)
                _mo_newton_stage!(
                    d, stage, P_base, H_blocks, plan, T(1.0);
                    gtol = max(gtol, T(1.0e-3)), max_newton = 20
                )
                _mo_newton_stage!(
                    d, stage, P_base, H_blocks, plan, T(10.0);
                    gtol = max(gtol, T(1.0e-4)), max_newton = 25
                )
            end
            _mo_newton_stage!(
                d, stage, P_base, H_blocks, plan, w_det;
                gtol = gtol, max_newton = opts.max_newton_iter
            )
            _mo_apply_d!(X_out, XA, d, plan)
        end
    end
    return nothing
end

# Core sliding solver returning converged absolute (u_star, th_star) for IFT adjoint reuse.
function _post_smooth_solve_slide!(
        X_out::Matrix{T},
        XA::AbstractMatrix{T},
        cp_def_2d::AbstractArray{T, 3},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Tuple{Vector{T}, Vector{T}} where {T <: AbstractFloat}
    nf = plan.n_free
    surf = plan.slide_surf::MeridionalSlideSurface{T}
    u_cur, th_cur = _mo_init_slide_coords(
        XA, cp_def_2d, surf, plan.free_verts, plan.is_sliding)
    d = fill(zero(SVector{3, T}), nf)
    stage = _mo_build_stage_data(XA, plan, opts; cp_def_2d = cp_def_2d)
    sl = _mo_alloc_slide_state(plan)
    w_bl = T(opts.bl_weight)
    w_det = T(opts.untangle_weight)
    gtol = T(opts.grad_tol)
    H_blocks = Vector{SMatrix{3, 3, T, 9}}(undef, length(plan.csr_rowval))

    g0 = Vector{SVector{3, T}}(undef, nf)
    _, n_act0 = _mo_eval_energy_grad_slide!(
        g0, X_out, sl, d, u_cur, th_cur, stage, plan, w_bl, w_det
    )
    g0_ref = max(_mo_vec_norm(g0), T(1.0e-30))
    # Stage 1: quadratic-like E_core + E_BL warm start on the sliding manifold.
    # Relax when active E_det corners already require continuation stages.
    warm_gtol = n_act0 > 0 ? max(gtol, T(1.0e-3)) : min(gtol, T(1.0e-8))
    warm_max = n_act0 > 0 ? 8 : max(15, div(opts.max_newton_iter, 2))
    _mo_newton_stage_slide!(
        d, u_cur, th_cur, sl, stage, H_blocks, plan, w_bl, zero(T);
        g0_ref = g0_ref, gtol = warm_gtol, max_newton = warm_max
    )
    if w_det > zero(T)
        _, n_act = _mo_eval_energy_grad_slide!(
            g0, X_out, sl, d, u_cur, th_cur, stage, plan, w_bl, w_det
        )
        if n_act > 0 || n_act0 > 0
            if n_act > 200 && w_det > T(10)
                _mo_newton_stage_slide!(
                    d, u_cur, th_cur, sl, stage, H_blocks, plan, w_bl, T(1.0);
                    g0_ref = g0_ref, gtol = max(gtol, T(1.0e-3)), max_newton = 20, max_cg = 100
                )
                _mo_newton_stage_slide!(
                    d, u_cur, th_cur, sl, stage, H_blocks, plan, w_bl, T(10.0);
                    g0_ref = g0_ref, gtol = max(gtol, T(1.0e-4)), max_newton = 25, max_cg = 100
                )
            end
            _mo_newton_stage_slide!(
                d, u_cur, th_cur, sl, stage, H_blocks, plan, w_bl, w_det;
                g0_ref = g0_ref, gtol = gtol, max_newton = opts.max_newton_iter, max_cg = 300
            )
        end
    end
    _mo_apply_slide_state!(X_out, sl, d, u_cur, th_cur, stage, plan)
    return u_cur, th_cur
end

# Positional AD-safe entry point for zones with 2-DOF sliding surfaces (wrapped in adjoint.jl).
function _post_smooth_kernel_slide!(
        X_out::Matrix{T},
        XA::AbstractMatrix{T},
        cp_def_2d::AbstractArray{T, 3},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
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
        X_out::Matrix{T},
        X_stage1::AbstractMatrix{T},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    return _post_smooth_kernel!(X_out, X_stage1, plan, opts)
end

function post_smooth_mesh!(
        X_out::Matrix{T},
        X_stage1::AbstractMatrix{T},
        cp_def_2d::AbstractArray{T, 3},
        plan::PostSmoothingPlan{T},
        opts::PostSmoothingOptions
)::Nothing where {T <: AbstractFloat}
    return _post_smooth_kernel_slide!(X_out, X_stage1, cp_def_2d, plan, opts)
end
