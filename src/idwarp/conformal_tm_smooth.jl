# Matrix-free 3D corner target-matrix mean-ratio solver on the normalized
# cylindrical conformal flowpath chart q = (sigma, theta, eta).
#
# References:
# - Knupp, P. M. (2012). Introducing the target-matrix paradigm for mesh optimization.
#   Eng. Comput., 28(4), 419-429.
# - Garanzha, V. A., & Kaporin, I. E. (1999). Regularization of the barrier variational
#   method for grid generation. Comput. Math. Math. Phys., 39(9), 1426-1440.
# - Freitag, L. A., & Knupp, P. M. (2002). Tetrahedral mesh improvement via optimization
#   of the element condition number. Int. J. Numer. Methods Eng., 53(6), 1377-1391.

@inline function _tm_corner_T(
        cid::Int, topo::_ConformalZoneTopology{T},
        u::Matrix{T}, s1::Vector{T},
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    @inbounds begin
        v2c = topo.v2c
        vr = topo.v_raw
        c0 = v2c[vr[1, cid]]
        c1 = v2c[vr[2, cid]]
        c2 = v2c[vr[3, cid]]
        c3 = v2c[vr[4, cid]]
        A = topo.E0[cid] + SMatrix{3, 3, T, 9}(
            u[1, c1] - u[1, c0], u[2, c1] - u[2, c0], u[3, c1] - u[3, c0],
            u[1, c2] - u[1, c0], u[2, c2] - u[2, c0], u[3, c2] - u[3, c0],
            u[1, c3] - u[1, c0], u[2, c3] - u[2, c0], u[3, c3] - u[3, c0]
        )
        return _tm_apply_eg_left(s1[cid], A) * Winv_eff[cid]
    end
end

function _tm_build_corner_gauge_and_target!(
        s1_corner::Vector{T},
        Winv_eff::Vector{SMatrix{3, 3, T, 9}},
        topo::_ConformalZoneTopology{T},
        s0_vert::Vector{T},
        s1_vert::Vector{T},
        k1_vert::Vector{T}
)::Nothing where {T <: AbstractFloat}
    vr = topo.v_raw
    @inbounds for cid in 1:topo.n_corners
        v0, v1, v2, v3 = vr[1, cid], vr[2, cid], vr[3, cid], vr[4, cid]
        s0_c = T(0.25) * (s0_vert[v0] + s0_vert[v1] + s0_vert[v2] + s0_vert[v3])
        s1_corner[cid] = T(0.25) * (s1_vert[v0] + s1_vert[v1] + s1_vert[v2] + s1_vert[v3])
        k1_c = T(0.25) * (k1_vert[v0] + k1_vert[v1] + k1_vert[v2] + k1_vert[v3])
        # Preserve baseline corner angles while scaling target edge lengths by local F_2D stretch
        W_g = _tm_apply_eg_left(s0_c, topo.E0[cid])
        w1 = SVector{3, T}(W_g[1, 1], W_g[2, 1], W_g[3, 1])
        w2 = SVector{3, T}(W_g[1, 2], W_g[2, 2], W_g[3, 2])
        w3 = SVector{3, T}(W_g[1, 3], W_g[2, 3], W_g[3, 3])
        n1, n2, n3 = norm(w1), norm(w2), norm(w3)
        sc1 = n1 > T(1.0e-30) ? norm(SVector{3, T}(k1_c * w1[1], w1[2], w1[3])) / n1 :
              one(T)
        sc2 = n2 > T(1.0e-30) ? norm(SVector{3, T}(k1_c * w2[1], w2[2], w2[3])) / n2 :
              one(T)
        sc3 = n3 > T(1.0e-30) ? norm(SVector{3, T}(k1_c * w3[1], w3[2], w3[3])) / n3 :
              one(T)
        G0 = topo.Winv[cid]
        Winv_eff[cid] = SMatrix{3, 3, T, 9}(
            G0[1, 1] / sc1, G0[2, 1] / sc2, G0[3, 1] / sc3,
            G0[1, 2] / sc1, G0[2, 2] / sc2, G0[3, 2] / sc3,
            G0[1, 3] / sc1, G0[2, 3] / sc2, G0[3, 3] / sc3
        )
    end
    return nothing
end

@inline function _tm_slot_grad_vec(
        G::SMatrix{
            3, 3, T, 9}, slot::Int)::SVector{3, T} where {T <: AbstractFloat}
    @inbounds if slot == 1
        return -SVector{3, T}(
            G[1, 1] + G[2, 1] + G[3, 1],
            G[1, 2] + G[2, 2] + G[3, 2],
            G[1, 3] + G[2, 3] + G[3, 3]
        )
    else
        r = slot - 1
        return SVector{3, T}(G[r, 1], G[r, 2], G[r, 3])
    end
end

function _tm_corner_stats(
        topo::_ConformalZoneTopology{T}, u::Matrix{T}, s1::Vector{T}, delta::T;
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv
)::Tuple{T, Int, T} where {T <: AbstractFloat}
    min_tau = T(Inf)
    n_neg = 0
    E_tot = zero(T)
    @inbounds for cid in 1:topo.n_corners
        w = topo.wt[cid]
        w <= zero(T) && continue
        M = _tm_corner_T(cid, topo, u, s1, Winv_eff)
        tau = det(M)
        tau < min_tau && (min_tau = tau)
        tau <= zero(T) && (n_neg += 1)
        if delta <= zero(T) && tau <= zero(T)
            E_tot = T(Inf)
        else
            chi, _, _ = regularized_det(tau, delta)
            if chi <= T(1.0e-30)
                E_tot = T(Inf)
            else
                E_tot += w * (sum(abs2, M) / (T(3) * chi^(T(2) / T(3))))
            end
        end
    end
    return min_tau, n_neg, E_tot
end

function _tm_local_vertex_egh(
        cc::Int, topo::_ConformalZoneTopology{T}, u::Matrix{T}, s1::Vector{T}, delta::T;
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv
) where {T <: AbstractFloat}
    E0 = zero(T)
    g = zero(SVector{3, T})
    H = zero(SMatrix{3, 3, T, 9})
    @inbounds for idx in topo.inc_ptr[cc]:(topo.inc_ptr[cc + 1] - 1)
        cid = topo.inc_cid[idx]
        w = topo.wt[cid]
        w <= zero(T) && continue
        M = _tm_corner_T(cid, topo, u, s1, Winv_eff)
        tau = det(M)
        (delta <= zero(T) && tau <= zero(T)) && return T(Inf), g, H
        chi, chip, chipp = regularized_det(tau, delta)
        chi <= T(1.0e-30) && return T(Inf), g, H
        p_chi = chi^(-T(2) / T(3))
        f = sum(abs2, M)
        E0 += w * (f * p_chi / T(3))
        sp = _tm_slot_grad_vec(Winv_eff[cid], topo.inc_pos[idx])
        tp = M * sp
        ap = _tm_cofactor(M) * sp
        ax = chip / chi
        bx = chipp / chi - (T(5) / T(3)) * ax * ax
        sc = w * (T(2) / T(3)) * p_chi
        g_m = sc * (tp - (f * ax / T(3)) * ap)
        sp2 = dot(sp, sp)
        H_m = sc * (
            SMatrix{3, 3, T, 9}(sp2, 0, 0, 0, sp2, 0, 0, 0, sp2) -
            (T(2) / T(3)) * ax * (tp * ap' + ap * tp') -
            (f * bx / T(3)) * (ap * ap')
        )
        # Exact chain rule for M = E_g(s1[cid]) * A * W_g^{-1}
        s1_c = s1[cid]
        g += _tm_apply_eg_t_grad(s1_c, g_m)
        H += _tm_apply_eg_t_hess_eg(s1_c, H_m)
    end
    return E0, g, H
end

function _tm_local_vertex_energy(
        cc::Int, topo::_ConformalZoneTopology{T}, u::Matrix{T}, s1::Vector{T},
        delta::T; Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv
)::Tuple{T, T} where {T <: AbstractFloat}
    E0 = zero(T)
    min_tau = T(Inf)
    @inbounds for idx in topo.inc_ptr[cc]:(topo.inc_ptr[cc + 1] - 1)
        cid = topo.inc_cid[idx]
        w = topo.wt[cid]
        w <= zero(T) && continue
        M = _tm_corner_T(cid, topo, u, s1, Winv_eff)
        tau = det(M)
        tau < min_tau && (min_tau = tau)
        (delta <= zero(T) && tau <= zero(T)) && return T(Inf), tau
        chi, _, _ = regularized_det(tau, delta)
        chi <= T(1.0e-30) && return T(Inf), tau
        E0 += w * (sum(abs2, M) * chi^(-T(2) / T(3)) / T(3))
    end
    return E0, min_tau
end

@inline function _tm_inv_spd_2x2(h11::T, h12::T, h22::T)::NTuple{
        3, T} where {T <: AbstractFloat}
    tr = h11 + h22
    df = h11 - h22
    disc = sqrt(df * df + T(4) * h12 * h12)
    l1 = T(0.5) * (tr - disc)
    l2 = T(0.5) * (tr + disc)
    lmax = max(abs(l1), abs(l2), T(1.0e-12))
    lreq = T(1.0e-6) * lmax
    if l1 > lreq
        idt = one(T) / max(h11 * h22 - h12 * h12, T(1.0e-30))
        return (h22 * idt, -h12 * idt, h11 * idt)
    else
        reg = max(lreq, -l1 + lreq)
        r11 = h11 + reg
        r22 = h22 + reg
        idt = one(T) / max(r11 * r22 - h12 * h12, T(1.0e-30))
        return (r22 * idt, -h12 * idt, r11 * idt)
    end
end

@inline function _tm_masked_step(
        g::SVector{3, T}, H::SMatrix{3, 3, T, 9}, mask::Int
)::SVector{3, T} where {T <: AbstractFloat}
    if mask == 3
        # Stack-allocated closed-form 3x3 symmetric eigendecomposition
        ev = eigen(Symmetric(H))
        vals = ev.values
        lmax = max(maximum(abs, vals), T(1.0e-12))
        lreq = T(1.0e-6) * lmax
        inv_vals = SVector{3, T}(
            one(T) / max(vals[1], lreq),
            one(T) / max(vals[2], lreq),
            one(T) / max(vals[3], lreq)
        )
        V = ev.vectors
        d = -(V * (inv_vals .* (V' * g)))
        dot(d, g) >= zero(T) && (d = -g / lmax)
        return d
    elseif mask == 2
        m11, m12, m22 = _tm_inv_spd_2x2(H[1, 1], T(0.5) * (H[1, 2] + H[2, 1]), H[2, 2])
        d1 = -(m11 * g[1] + m12 * g[2])
        d2 = -(m12 * g[1] + m22 * g[2])
        if d1 * g[1] + d2 * g[2] >= zero(T)
            lmax = max(abs(H[1, 1]), abs(H[2, 2]), T(1.0e-12))
            d1 = -g[1] / lmax
            d2 = -g[2] / lmax
        end
        return SVector{3, T}(d1, d2, zero(T))
    elseif mask == 1
        h22 = H[2, 2]
        d2 = h22 > T(1.0e-12) ? -g[2] / h22 : -g[2] / max(abs(h22), one(T))
        return SVector{3, T}(zero(T), d2, zero(T))
    end
    return zero(SVector{3, T})
end

@inline function _tm_newton_vertex!(
        u::Matrix{T}, topo::_ConformalZoneTopology{T}, s1::Vector{T},
        Winv_eff::Vector{SMatrix{3, 3, T, 9}},
        dof_mask::Vector{Int}, cc::Int, delta::T
)::Nothing where {T <: AbstractFloat}
    @inbounds m = dof_mask[cc]
    m == 0 && return nothing
    E0, g, H = _tm_local_vertex_egh(cc, topo, u, s1, delta; Winv_eff = Winv_eff)
    !isfinite(E0) && return nothing
    d = _tm_masked_step(g, H, m)
    dg = dot(d, g)
    dg >= -T(1.0e-18) && return nothing
    @inbounds u01, u02, u03 = u[1, cc], u[2, cc], u[3, cc]
    alpha = one(T)
    accepted = false
    for _ in 1:20
        @inbounds begin
            u[1, cc] = u01 + alpha * d[1]
            u[2, cc] = u02 + alpha * d[2]
            u[3, cc] = u03 + alpha * d[3]
        end
        E1, mt = _tm_local_vertex_energy(cc, topo, u, s1, delta; Winv_eff = Winv_eff)
        if isfinite(E1) && E1 < E0 + T(1.0e-4) * alpha * dg &&
           (delta > zero(T) || mt > zero(T))
            accepted = true
            break
        end
        alpha *= T(0.5)
    end
    if !accepted
        @inbounds begin
            u[1, cc] = u01
            u[2, cc] = u02
            u[3, cc] = u03
        end
    end
    return nothing
end

function _tm_colored_newton!(
        u::Matrix{T}, topo::_ConformalZoneTopology{T}, s1::Vector{T},
        dof_mask::Vector{Int}, n_sweeps::Int, delta::T;
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv, threaded::Bool = true
)::Nothing where {T <: AbstractFloat}
    for _ in 1:n_sweeps
        for color_nodes in topo.colors
            _cf_for_each(length(color_nodes), threaded, 64) do idx
                _tm_newton_vertex!(u, topo, s1, Winv_eff, dof_mask, color_nodes[idx], delta)
            end
        end
    end
    return nothing
end

function _tm_global_fixeta_eg!(
        g_out::Vector{T}, m_inv::Union{Nothing, Matrix{T}},
        topo::_ConformalZoneTopology{T}, u::Matrix{T}, s1::Vector{T},
        dof_mask::Vector{Int}, delta::T;
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv, threaded::Bool = true
)::Tuple{T, T} where {T <: AbstractFloat}
    nc = topo.n_canon
    need_h = m_inv !== nothing
    n_t = max(1, Threads.maxthreadid())
    e_loc = zeros(T, n_t)
    mt_loc = fill(T(Inf), n_t)

    _cf_for_each(nc, threaded, 256) do cc
        tid = Threads.threadid()
        @inbounds m = dof_mask[cc]
        Ec = zero(T)
        g1 = zero(T)
        g2 = zero(T)
        h11 = zero(T)
        h12 = zero(T)
        h22 = zero(T)
        @inbounds for idx in topo.inc_ptr[cc]:(topo.inc_ptr[cc + 1] - 1)
            cid = topo.inc_cid[idx]
            w = topo.wt[cid]
            w <= zero(T) && continue
            slot = topo.inc_pos[idx]
            M = _tm_corner_T(cid, topo, u, s1, Winv_eff)
            tau = det(M)
            slot == 1 && tau < mt_loc[tid] && (mt_loc[tid] = tau)
            if delta <= zero(T) && tau <= zero(T)
                Ec = T(Inf)
                mt_loc[tid] = min(mt_loc[tid], tau)
                break
            end
            chi, chip, chipp = regularized_det(tau, delta)
            if chi <= T(1.0e-30)
                Ec = T(Inf)
                break
            end
            p_chi = chi^(-T(2) / T(3))
            f = sum(abs2, M)
            slot == 1 && (Ec += w * (f * p_chi / T(3)))
            if m > 0
                sp = _tm_slot_grad_vec(Winv_eff[cid], slot)
                tp = M * sp
                ap = _tm_cofactor(M) * sp
                ax = chip / chi
                sc = w * (T(2) / T(3)) * p_chi
                g1 += sc * (tp[1] - (f * ax / T(3)) * ap[1])
                g2 += sc * (tp[2] - (f * ax / T(3)) * ap[2])
                if need_h
                    bx = chipp / chi - (T(5) / T(3)) * ax * ax
                    sp2 = dot(sp, sp)
                    tfa = (T(2) / T(3)) * ax
                    bfb = f * bx / T(3)
                    h11 += sc * (sp2 - T(2) * tfa * tp[1] * ap[1] - bfb * ap[1] * ap[1])
                    h12 += sc *
                           (-tfa * (tp[1] * ap[2] + ap[1] * tp[2]) - bfb * ap[1] * ap[2])
                    h22 += sc * (sp2 - T(2) * tfa * tp[2] * ap[2] - bfb * ap[2] * ap[2])
                end
            end
        end
        @inbounds begin
            e_loc[tid] += Ec
            i1, i2 = 2 * cc - 1, 2 * cc
            if m == 2
                g_out[i1] = g1
                g_out[i2] = g2
                if need_h
                    p11, p12, p22 = _tm_inv_spd_2x2(h11, h12, h22)
                    m_inv[1, cc] = p11
                    m_inv[2, cc] = p12
                    m_inv[3, cc] = p22
                end
            elseif m == 1
                g_out[i1] = zero(T)
                g_out[i2] = g2
                if need_h
                    m_inv[1, cc] = zero(T)
                    m_inv[2, cc] = zero(T)
                    m_inv[3, cc] = h22 > T(1.0e-12) ? one(T) / h22 :
                                   one(T) / max(abs(h22), one(T))
                end
            else
                g_out[i1] = zero(T)
                g_out[i2] = zero(T)
                if need_h
                    m_inv[1, cc] = zero(T)
                    m_inv[2, cc] = zero(T)
                    m_inv[3, cc] = zero(T)
                end
            end
        end
    end
    E = any(!isfinite, e_loc) ? T(Inf) : sum(e_loc)
    return E, minimum(mt_loc)
end

function _tm_global_energy_mintau(
        topo::_ConformalZoneTopology{T}, u::Matrix{T}, s1::Vector{T}, delta::T;
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv, threaded::Bool = true
)::Tuple{T, T} where {T <: AbstractFloat}
    n_t = max(1, Threads.maxthreadid())
    e_loc = zeros(T, n_t)
    mt_loc = fill(T(Inf), n_t)
    _cf_for_each(topo.n_corners, threaded, 512) do cid
        tid = Threads.threadid()
        @inbounds begin
            w = topo.wt[cid]
            if w > zero(T)
                M = _tm_corner_T(cid, topo, u, s1, Winv_eff)
                tau = det(M)
                tau < mt_loc[tid] && (mt_loc[tid] = tau)
                if delta <= zero(T) && tau <= zero(T)
                    e_loc[tid] = T(Inf)
                else
                    chi, _, _ = regularized_det(tau, delta)
                    if chi <= T(1.0e-30)
                        e_loc[tid] = T(Inf)
                    else
                        e_loc[tid] += w * (sum(abs2, M) / (T(3) * chi^(T(2) / T(3))))
                    end
                end
            end
        end
    end
    E = any(!isfinite, e_loc) ? T(Inf) : sum(e_loc)
    return E, minimum(mt_loc)
end

@inline function _tm_apply_block_jacobi!(
        out::Vector{T}, inp::Vector{T}, m_inv::Matrix{T}, nc::Int
)::Nothing where {T <: AbstractFloat}
    @inbounds for cc in 1:nc
        i1, i2 = 2 * cc - 1, 2 * cc
        v1, v2 = inp[i1], inp[i2]
        out[i1] = m_inv[1, cc] * v1 + m_inv[2, cc] * v2
        out[i2] = m_inv[2, cc] * v1 + m_inv[3, cc] * v2
    end
    return nothing
end

function _tm_block_jacobi_lbfgs!(
        u::Matrix{T}, topo::_ConformalZoneTopology{T}, s1::Vector{T},
        dof_mask::Vector{Int}, delta::T;
        Winv_eff::Vector{SMatrix{3, 3, T, 9}} = topo.Winv,
        m_hist::Int = 10, max_iter::Int = 30, refresh_every::Int = 10,
        gtol::T = T(1.0e-5), rel_etol::T = T(1.0e-5), tau_floor::T = zero(T),
        threaded::Bool = true
)::Nothing where {T <: AbstractFloat}
    max_iter <= 0 && return nothing
    nc = topo.n_canon
    n2 = 2 * nc
    g = zeros(T, n2)
    g_new = zeros(T, n2)
    q = zeros(T, n2)
    r = zeros(T, n2)
    d = zeros(T, n2)
    m_inv = zeros(T, 3, nc)
    u_base = similar(u)
    s_hist = [zeros(T, n2) for _ in 1:m_hist]
    y_hist = [zeros(T, n2) for _ in 1:m_hist]
    rho_hist = zeros(T, m_hist)
    alpha_tmp = zeros(T, m_hist)
    hist_len = 0
    hist_head = 0

    E, _ = _tm_global_fixeta_eg!(
        g, m_inv, topo, u, s1, dof_mask, delta; Winv_eff = Winv_eff, threaded = threaded
    )
    !isfinite(E) && return nothing

    for it in 1:max_iter
        copyto!(q, g)
        for j in 0:(hist_len - 1)
            slot = mod1(hist_head - j, m_hist)
            aj = rho_hist[slot] * dot(s_hist[slot], q)
            alpha_tmp[j + 1] = aj
            axpy!(-aj, y_hist[slot], q)
        end
        _tm_apply_block_jacobi!(r, q, m_inv, nc)
        if hist_len > 0
            slot = hist_head
            _tm_apply_block_jacobi!(d, y_hist[slot], m_inv, nc)
            denom = dot(y_hist[slot], d)
            sy = dot(s_hist[slot], y_hist[slot])
            gamma = (denom > T(1.0e-30) && sy > zero(T)) ?
                    clamp(sy / denom, T(1.0e-3), T(1.0e3)) : one(T)
            rmul!(r, gamma)
        end
        for j in (hist_len - 1):-1:0
            slot = mod1(hist_head - j, m_hist)
            b = rho_hist[slot] * dot(y_hist[slot], r)
            axpy!(alpha_tmp[j + 1] - b, s_hist[slot], r)
        end
        @inbounds for i in 1:n2
            d[i] = -r[i]
        end

        dg = dot(d, g)
        if !isfinite(dg) || dg >= -T(1.0e-20)
            hist_len = 0
            _tm_apply_block_jacobi!(r, g, m_inv, nc)
            @inbounds for i in 1:n2
                d[i] = -r[i]
            end
            dg = dot(d, g)
            (!isfinite(dg) || dg >= -T(1.0e-20)) && break
        end

        copyto!(u_base, u)
        alpha = one(T)
        accepted = false
        E_new = E
        for _ in 1:30
            @inbounds for cc in 1:nc
                if dof_mask[cc] > 0
                    u[1, cc] = u_base[1, cc] + alpha * d[2 * cc - 1]
                    u[2, cc] = u_base[2, cc] + alpha * d[2 * cc]
                end
            end
            E_try, mt_try = _tm_global_energy_mintau(
                topo, u, s1, delta; Winv_eff = Winv_eff, threaded = threaded
            )
            pos_ok = delta > zero(T) || (mt_try > zero(T) && mt_try >= tau_floor)
            if isfinite(E_try) && E_try < E + T(1.0e-4) * alpha * dg && pos_ok
                E_new = E_try
                accepted = true
                break
            end
            alpha *= T(0.5)
        end
        if !accepted
            copyto!(u, u_base)
            if hist_len > 0
                hist_len = 0
                continue
            end
            break
        end

        rel_drop = (E - E_new) / max(one(T), abs(E))
        E = E_new
        _tm_global_fixeta_eg!(
            g_new, (it % refresh_every == 0) ? m_inv : nothing, topo, u, s1, dof_mask, delta;
            Winv_eff = Winv_eff, threaded = threaded
        )
        next_slot = mod1(hist_head + 1, m_hist)
        s_vec, y_vec = s_hist[next_slot], y_hist[next_slot]
        @inbounds for i in 1:n2
            s_vec[i] = alpha * d[i]
            y_vec[i] = g_new[i] - g[i]
        end
        sy = dot(s_vec, y_vec)
        if isfinite(sy) && sy > T(1.0e-12) * norm(s_vec) * norm(y_vec)
            hist_head = next_slot
            rho_hist[next_slot] = one(T) / sy
            hist_len = min(hist_len + 1, m_hist)
        end
        copyto!(g, g_new)
        _tm_apply_block_jacobi!(q, g, m_inv, nc)
        maximum(abs, q) < gtol && break
        (it >= 5 && rel_drop >= zero(T) && rel_drop < rel_etol) && break
    end
    return nothing
end

"""
    smooth_conformal_tm!(X_vol, smoother, blk1; has_2d_delta=true, threaded=true) -> Bool

Smooth deformed volume coordinates `X_vol` in place using the three-phase matrix-free
target-matrix mean-ratio solver on the zone's normalized conformal chart under deformed 2D
meridional block `blk1`. Returns `false` immediately without modifying `X_vol` when
`!has_2d_delta` and all conformal corners are already strictly positive (`min τ > 0`).
"""
function smooth_conformal_tm!(
        X_vol::AbstractMatrix{T},
        smoother::ConformalTMSmoother{T},
        blk1::BSplineFFD{2, T};
        has_2d_delta::Bool = true,
        n_post_sweeps::Int = 0,
        threaded::Bool = true
)::Bool where {T <: AbstractFloat}
    chart, topo = smoother.chart, smoother.topo
    nv = size(X_vol, 2)
    sig_i = Vector{T}(undef, nv)
    th_i = Vector{T}(undef, nv)
    eta_i = Vector{T}(undef, nv)
    u_i = Vector{T}(undef, nv)
    map_to_conformal_chart!(
        sig_i, th_i, eta_i, u_i, chart, blk1, X_vol; threaded = threaded)

    s1_vert = Vector{T}(undef, nv)
    k1_vert = Vector{T}(undef, nv)
    compute_chart_shear_and_stretch!(
        s1_vert, k1_vert, chart, blk1, u_i, eta_i; threaded = threaded)
    s1_corner = Vector{T}(undef, topo.n_corners)
    Winv_eff = Vector{SMatrix{3, 3, T, 9}}(undef, topo.n_corners)
    _tm_build_corner_gauge_and_target!(
        s1_corner, Winv_eff, topo, chart.s0_vert, s1_vert, k1_vert)

    u = zeros(T, 3, topo.n_canon)
    sig0, th0, eta0 = chart.sig0, chart.th0, chart.eta0
    @inbounds for v in 1:nv
        if topo.is_canon[v]
            cc = topo.v2c[v]
            u[1, cc] = sig_i[v] - sig0[v]
            u[2, cc] = th_i[v] - th0[v]
            u[3, cc] = eta_i[v] - eta0[v]
        end
    end

    mt0, nn0, _ = _tm_corner_stats(topo, u, s1_corner, zero(T); Winv_eff = Winv_eff)
    (!has_2d_delta && mt0 > zero(T)) && return false

    # Phase 1: monotone determinant-regularized 3D untangling with best-state rollback guard
    del_run = zero(T)
    if mt0 <= zero(T)
        u_best = copy(u)
        nn_best = nn0
        mt_best = mt0
        del = max(T(1.0e-2), T(0.5) * abs(mt0))
        for _ in 1:8
            _tm_colored_newton!(
                u, topo, s1_corner, topo.mask_3d, 8, del;
                Winv_eff = Winv_eff, threaded = threaded
            )
            mt_zero, nn_zero, _ = _tm_corner_stats(
                topo, u, s1_corner, zero(T); Winv_eff = Winv_eff)
            if nn_zero < nn_best || (nn_zero == nn_best && mt_zero > mt_best)
                copyto!(u_best, u)
                nn_best = nn_zero
                mt_best = mt_zero
            end
            if mt_zero > zero(T)
                del_run = zero(T)
                break
            end
            del_run = del
            del *= T(0.25)
        end
        if mt_best <= zero(T)
            copyto!(u, u_best)
        end
    end

    # Phase 2: colored local Newton sweeps with eta locked to preserve wall y+
    _tm_colored_newton!(
        u, topo, s1_corner, topo.mask_fixed_eta, smoother.n_local_sweeps, del_run;
        Winv_eff = Winv_eff, threaded = threaded)
    mt_p2, _, _ = _tm_corner_stats(topo, u, s1_corner, del_run; Winv_eff = Winv_eff)
    tau_floor = (del_run == zero(T) && mt_p2 > zero(T)) ? T(0.25) * mt_p2 : zero(T)

    # Phase 3: global block-Jacobi-preconditioned L-BFGS on (sigma, theta)
    _tm_block_jacobi_lbfgs!(
        u, topo, s1_corner, topo.mask_fixed_eta, del_run;
        Winv_eff = Winv_eff,
        m_hist = smoother.m_hist,
        max_iter = smoother.max_lbfgs_iters,
        tau_floor = tau_floor,
        threaded = threaded
    )
    if n_post_sweeps > 0
        _tm_colored_newton!(
            u, topo, s1_corner, topo.mask_fixed_eta, n_post_sweeps, del_run;
            Winv_eff = Winv_eff, threaded = threaded)
    end

    sig_out = Vector{T}(undef, nv)
    th_out = Vector{T}(undef, nv)
    eta_out = Vector{T}(undef, nv)
    @inbounds for j in 1:nv
        cc = topo.v2c[j]
        sig_out[j] = sig0[j] + u[1, cc]
        th_out[j] = th0[j] + u[2, cc]
        eta_out[j] = eta0[j] + u[3, cc]
    end
    map_from_conformal_chart!(
        X_vol, chart, blk1, sig_out, th_out, eta_out, u_i; threaded = threaded)
    return true
end
