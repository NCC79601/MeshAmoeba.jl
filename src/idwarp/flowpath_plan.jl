const _PSI_N_SPANS = 5
const _PSI_PRE_FAC = 1.0
const _PSI_NH = 4
const _PSI_DEG_U = 3
const _PSI_DEG_H = 3
const _PSI_EPS_REG = 1.0e-3

"""
    FlowpathPlan{T <: AbstractFloat}

Immutable (`Const`) offline geometric chart, tip/hub clearance remap metadata, pre-factored
blade-adapted folded cubic B-spline angular operator `M_ψ`, and `Blade`-only
condensed k-d tree topology unifying 2D+3D meridional, pure-3D cylindrical, and pure-2D
flowpath deformation under a single feed-forward evaluation kernel [`evaluate_mesh!`](@ref).
"""
struct FlowpathPlan{T <: AbstractFloat, G <: AbstractSymmetryGroup}
    has_2d_ffd::Bool
    has_blade::Bool
    is_body_fitted::Bool
    has_tip_gap::Bool
    has_hub_gap::Bool
    h_tip0::T
    h_hub0::T
    delta_tip0::T
    delta_hub0::T
    a_tip0::Vector{T}
    a_hub0::Vector{T}
    origin::SVector{3, T}
    e1::SVector{3, T}
    e2::SVector{3, T}
    e3::SVector{3, T}
    # Reference 2D meridional B-spline (real ffd2d or trivial 2x2 AABB bilinear block)
    blk0::BSplineFFD{2, T}
    cp0_2d::Array{T, 3}
    degs_2d::NTuple{2, Int}
    knots_2d::NTuple{2, Vector{T}}
    # Endwall parametric curves v_hub(u), v_shroud(u) as 1D clamped cubic B-splines
    hub_cps::Vector{T}
    shr_cps::Vector{T}
    ew_deg::Int
    ew_knots::Vector{T}
    # Per-volume-vertex baseline reference chart (1:N_vol)
    X_vol0::Matrix{T}
    u0::Vector{T}
    u0_hat::Vector{T}
    h0::Vector{T}
    cos_th0::Vector{T}
    sin_th0::Vector{T}
    is_ext::BitVector
    ext_ax::Vector{Int}
    ext_xi::Vector{SVector{2, T}}
    ext_off::Vector{SVector{2, T}}
    u_min::T
    u_max::T
    L_m::T
    H_m::T
    r_mean::T
    # Pre-factored blade-adapted folded cubic B-spline angular operator psi(u_hat, h)
    psi_nu::Int
    psi_nh::Int
    psi_du::Int
    psi_dh::Int
    psi_ku::Vector{T}
    psi_kh::Vector{T}
    M_psi::Matrix{T}          # (psi_nu * psi_nh) x N_blade
    psi_idx::Matrix{Int}      # 16 x N_vol (sparse eval indices into c_psi)
    psi_w::Matrix{T}          # 16 x N_vol (sparse eval weights)
    # Blade source metadata (1:N_blade)
    blade_verts::Vector{Int}
    X_blade0::Matrix{T}       # 3 x N_blade
    blade_on_endwall::BitVector
    psi_b_idx::Matrix{Int}    # 16 x N_blade
    psi_b_w::Matrix{T}        # 16 x N_blade
    # Stage B blade-only condensed k-d tree and precomputed dual-wall damping scales
    idw_topo::Union{Nothing, IDWarpTopology{3, T, G}}
    q_vol0::Matrix{T}         # 3 x N_vol in (L_m * u_hat, r_mean * theta_unwrap, H_m * h)
    q_surf0::Matrix{T}        # 3 x N_blade
    M_surf_eye::Vector{SMatrix{3, 3, T, 9}}
    M_tree_eye::Vector{SMatrix{3, 3, T, 9}}
    s_u::Vector{T}            # N_vol Const wall damping for axial residual
    s_h::Vector{T}            # N_vol Const wall damping for spanwise residual
    s_th::Vector{T}           # N_vol Const wall damping for circumferential swirl on fixed I/O
    # Pure-metric duct conformal circumferential phase transport (Const)
    phase_transport::_DuctPhaseTransport{T}
end

@inline function _exact_gap_h_at_u(
        cp_2d::Array{T, 3},
        degs_2d::NTuple{2, Int},
        knots_2d::NTuple{2, Vector{T}},
        hub_cps::Vector{T},
        shr_cps::Vector{T},
        ew_deg::Int,
        ew_knots::Vector{T},
        is_bf::Bool,
        u_min::T,
        u_max::T,
        u::T,
        delta::T;
        is_tip::Bool = true
)::T where {T <: AbstractFloat}
    u_span = max(u_max - u_min, T(1.0e-12))
    uh = clamp((u - u_min) / u_span, zero(T), one(T))
    vh, dvh_hat = is_bf ? (zero(T), zero(T)) :
                  _eval_1d_bspline_val_deriv(hub_cps, ew_deg, ew_knots, uh)
    vs, dvs_hat = is_bf ? (one(T), zero(T)) :
                  _eval_1d_bspline_val_deriv(shr_cps, ew_deg, ew_knots, uh)
    uc = clamp(u, zero(T), one(T))
    vc = clamp(is_tip ? vs : vh, zero(T), one(T))
    dv_du = (is_tip ? dvs_hat : dvh_hat) / u_span
    p_s, dpu, dpv = eval_bspline_surface_jacobian(
        cp_2d, uc, vc, degs_2d[1], degs_2d[2], knots_2d[1], knots_2d[2], Val(2)
    )
    tang = dpu + dv_du * dpv
    tn = max(norm(tang), T(1.0e-30))
    n_in = SVector{2, T}(-tang[2] / tn, tang[1] / tn)
    in_ref = is_tip ? -dpv : dpv
    if dot(n_in, in_ref) < zero(T)
        n_in = -n_in
    end
    p_tgt = p_s + delta * n_in
    # Two unrolled 2x2 Newton steps invert cp_2d(xi) = p_tgt cleanly for Enzyme AD.
    J0 = SMatrix{2, 2, T, 4}(dpu[1], dpu[2], dpv[1], dpv[2])
    det0 = _mat_det(J0)
    xi = if abs(det0) > T(1.0e-24)
        SVector{2, T}(uc, vc) + inv(J0) * (p_tgt - p_s)
    else
        SVector{2, T}(uc, vc)
    end
    p1, d1u, d1v = eval_bspline_surface_jacobian(
        cp_2d, clamp(xi[1], zero(T), one(T)), clamp(xi[2], zero(T), one(T)),
        degs_2d[1], degs_2d[2], knots_2d[1], knots_2d[2], Val(2)
    )
    J1 = SMatrix{2, 2, T, 4}(d1u[1], d1u[2], d1v[1], d1v[2])
    det1 = _mat_det(J1)
    xi2 = if abs(det1) > T(1.0e-24)
        xi + inv(J1) * (p_tgt - p1)
    else
        xi
    end
    uh2 = clamp((xi2[1] - u_min) / u_span, zero(T), one(T))
    vh2 = is_bf ? zero(T) :
          _eval_1d_bspline_val_deriv(hub_cps, ew_deg, ew_knots, uh2)[1]
    vs2 = is_bf ? one(T) :
          _eval_1d_bspline_val_deriv(shr_cps, ew_deg, ew_knots, uh2)[1]
    h_raw = (xi2[2] - vh2) / max(vs2 - vh2, T(1.0e-12))
    return is_tip ? clamp(h_raw, T(0.5), one(T) - T(1.0e-4)) :
           clamp(h_raw, T(1.0e-4), T(0.5))
end

@inline function _point_meridional_gap(
        cp_2d::Array{T, 3},
        degs_2d::NTuple{2, Int},
        knots_2d::NTuple{2, Vector{T}},
        ew_cps::Vector{T},
        ew_deg::Int,
        ew_knots::Vector{T},
        is_bf::Bool,
        u_min::T,
        u_max::T,
        q_pt::SVector{2, T},
        u_init::T;
        is_tip::Bool = true
)::T where {T <: AbstractFloat}
    u_span = max(u_max - u_min, T(1.0e-12))
    u = clamp(u_init, zero(T), one(T))
    # 4 damped Gauss-Newton steps project q_pt onto the baseline endwall curve.
    for _ in 1:4
        uh = clamp((u - u_min) / u_span, zero(T), one(T))
        v_ew, dv_hat = if is_bf
            (is_tip ? one(T) : zero(T), zero(T))
        else
            _eval_1d_bspline_val_deriv(ew_cps, ew_deg, ew_knots, uh)
        end
        dv_du = dv_hat / u_span
        p_s, dpu, dpv = eval_bspline_surface_jacobian(
            cp_2d, u, clamp(v_ew, zero(T), one(T)),
            degs_2d[1], degs_2d[2], knots_2d[1], knots_2d[2], Val(2)
        )
        tang = dpu + dv_du * dpv
        t2 = dot(tang, tang)
        t2 > T(1.0e-24) || break
        du = dot(q_pt - p_s, tang) / t2
        u = clamp(u + du, zero(T), one(T))
        abs(du) < T(1.0e-12) && break
    end
    uh = clamp((u - u_min) / u_span, zero(T), one(T))
    v_ew = is_bf ? (is_tip ? one(T) : zero(T)) :
           _eval_1d_bspline_val_deriv(ew_cps, ew_deg, ew_knots, uh)[1]
    p_s = eval_bspline_surface(
        cp_2d, u, clamp(v_ew, zero(T), one(T)),
        degs_2d[1], degs_2d[2], knots_2d[1], knots_2d[2], Val(2)
    )
    return norm(q_pt - p_s)
end

@inline function _flowpath_wall_integral(
        d::T, L_def::T, alpha::T, a_exp::T, b_exp::T
)::T where {T <: AbstractFloat}
    ds = max(d, T(1.0e-12))
    term_a = (L_def^a_exp) / ((a_exp - T(2)) * ds^(a_exp - T(2)))
    term_b = ((alpha * L_def)^b_exp) / ((b_exp - T(2)) * ds^(b_exp - T(2)))
    return T(2) * T(pi) * (term_a + term_b)
end

@inline function _eval_1d_bspline_val_deriv(
        cps::Vector{T}, deg::Int, knots::Vector{T}, u::T
)::Tuple{T, T} where {T <: AbstractFloat}
    n = length(cps)
    uc = clamp(u, zero(T), one(T))
    span = find_span(n, deg, uc, knots)
    ders = MMatrix{2, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(ders, span, uc, deg, 1, knots)
    val = zero(T)
    dval = zero(T)
    @inbounds for a in 0:deg
        c = cps[span - deg + a]
        val += ders[1, a + 1] * c
        dval += ders[2, a + 1] * c
    end
    return val, dval
end

function _build_boundary_curve_v(
        us::Vector{T}, vs::Vector{T}; tol::T = T(1.0e-5)
) where {T <: AbstractFloat}
    perm = sortperm(us)
    out_u = T[]
    out_v = T[]
    n = length(perm)
    i = 1
    while i <= n
        j = i
        u_sum = us[perm[i]]
        while j < n && us[perm[j + 1]] - us[perm[i]] <= tol
            j += 1
            u_sum += us[perm[j]]
        end
        cnt = j - i + 1
        vals = T[vs[perm[k]] for k in i:j]
        sort!(vals)
        v_med = isodd(cnt) ? vals[div(cnt + 1, 2)] :
                T(0.5) * (vals[div(cnt, 2)] + vals[div(cnt, 2) + 1])
        push!(out_u, u_sum / T(cnt))
        push!(out_v, v_med)
        i = j + 1
    end
    return (us = out_u, vs = out_v)
end

@inline function _eval_boundary_v(bc, u::T)::T where {T <: AbstractFloat}
    us = bc.us
    vs = bc.vs
    n = length(us)
    n == 0 && return zero(T)
    u <= us[1] && return vs[1]
    u >= us[end] && return vs[end]
    hi = searchsortedfirst(us, u)
    lo = hi - 1
    du = us[hi] - us[lo]
    du <= zero(T) && return vs[lo]
    t = (u - us[lo]) / du
    return (one(T) - t) * vs[lo] + t * vs[hi]
end

function _fit_1d_endwall_bspline(
        us::Vector{T}, vs::Vector{T}; n_cp::Int = 10,
        deg::Int = 3
)::Tuple{Vector{T}, Int, Vector{T}} where {T <: AbstractFloat}
    if isempty(us)
        d = min(deg, n_cp - 1)
        return zeros(T, n_cp), d, T.(clamped_uniform_knots(n_cp, d))
    end
    # Deduplicate/sort into binned medians along u for clean noise-free boundary curves
    bc = _build_boundary_curve_v(us, vs)
    n_fit = min(n_cp, max(4, length(bc.us)))
    d_fit = min(deg, n_fit - 1)
    knots = T.(clamped_uniform_knots(n_fit, d_fit))
    if length(bc.us) <= 2
        v0 = bc.vs[1]
        v1 = bc.vs[end]
        cps = T[v0 + T(i - 1) / T(n_fit - 1) * (v1 - v0) for i in 1:n_fit]
        return cps, d_fit, knots
    end
    # Sample densely along piecewise-linear boundary curve so every span is well-conditioned
    n_samp = max(64, 4 * length(bc.us))
    B = zeros(T, n_samp, n_fit)
    rhs = zeros(T, n_samp)
    Nbuf = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    for k in 1:n_samp
        u = T(k - 1) / T(n_samp - 1)
        span = find_span(n_fit, d_fit, u, knots)
        basis_funs!(Nbuf, span, u, d_fit, knots)
        @inbounds for a in 0:d_fit
            B[k, span - d_fit + a] = Nbuf[a + 1]
        end
        rhs[k] = _eval_boundary_v(bc, u)
    end
    reg = T(1.0e-10) * max(sum(abs2, B) / T(n_fit), one(T))
    G = B' * B + reg * Matrix{T}(I, n_fit, n_fit)
    cps = G \ (B' * rhs)
    return cps, d_fit, knots
end

function _unwrap_angles_bfs(
        zone::UnstructuredZone{T}, th_raw::Vector{T}
)::Vector{T} where {T <: AbstractFloat}
    nv = length(th_raw)
    nv == 0 && return T[]
    adj = [Int[] for _ in 1:nv]
    @inbounds for e in 1:n_cells(zone)
        o0 = zone.cell_offsets[e]
        o1 = zone.cell_offsets[e + 1] - 1
        for i in o0:o1
            vi = zone.cell_nodes[i]
            for j in (i + 1):o1
                vj = zone.cell_nodes[j]
                push!(adj[vi], vj)
                push!(adj[vj], vi)
            end
        end
    end
    th_out = copy(th_raw)
    visited = falses(nv)
    queue = Int[]
    sizehint!(queue, nv)
    two_pi = T(2) * T(pi)
    for start in 1:nv
        visited[start] && continue
        visited[start] = true
        empty!(queue)
        push!(queue, start)
        head = 1
        while head <= length(queue)
            u = queue[head]
            head += 1
            tu = th_out[u]
            @inbounds for w in adj[u]
                visited[w] && continue
                visited[w] = true
                dw = mod(th_raw[w] - tu + T(pi), two_pi) - T(pi)
                th_out[w] = tu + dw
                push!(queue, w)
            end
        end
    end
    return th_out
end

function _blade_vertex_areas(
        zone::UnstructuredZone{T},
        X0::AbstractMatrix{T},
        blade_verts::Vector{Int},
        blade_patch_names::Vector{String}
)::Vector{T} where {T <: AbstractFloat}
    area_map = Dict{Int, T}(v => zero(T) for v in blade_verts)
    pnames = if !isempty(blade_patch_names)
        blade_patch_names
    else
        String[pn
               for (pn, pv) in zone.patches
               if !isempty(pv.face_nodes) && all(v -> haskey(area_map, v), pv.face_nodes)]
    end
    lids = Int[]
    for pname in pnames
        haskey(zone.patches, pname) || continue
        pv = zone.patches[pname]
        for f in 1:(length(pv.face_offsets) - 1)
            o0 = pv.face_offsets[f]
            o1 = pv.face_offsets[f + 1] - 1
            nf = o1 - o0 + 1
            nf >= 3 || continue
            resize!(lids, nf)
            @inbounds for k in 1:nf
                lids[k] = pv.face_nodes[o0 + k - 1]
            end
            fc = zero(SVector{3, T})
            @inbounds for k in 1:nf
                v = lids[k]
                fc += SVector{3, T}(X0[1, v], X0[2, v], X0[3, v])
            end
            fc /= T(nf)
            fn = zero(SVector{3, T})
            @inbounds for k in 1:nf
                va = lids[k]
                vb = lids[k == nf ? 1 : k + 1]
                pa = SVector{3, T}(X0[1, va], X0[2, va], X0[3, va]) - fc
                pb = SVector{3, T}(X0[1, vb], X0[2, vb], X0[3, vb]) - fc
                fn += cross(pa, pb)
            end
            fa = T(0.5) * norm(fn)
            share = fa / T(nf)
            @inbounds for k in 1:nf
                v = lids[k]
                haskey(area_map, v) && (area_map[v] += share)
            end
        end
    end
    return T[max(area_map[v], T(1.0e-18)) for v in blade_verts]
end

function _build_psi_operator(
        u_hat_b::Vector{T},
        h_b::Vector{T},
        u_hat_all::Vector{T},
        h_all::Vector{T},
        L_m::T,
        H_m::T;
        n_spans::Int = _PSI_N_SPANS,
        pre_fac::T = T(_PSI_PRE_FAC),
        nh::Int = _PSI_NH,
        du::Int = _PSI_DEG_U,
        dh::Int = _PSI_DEG_H,
        eps_reg::T = T(_PSI_EPS_REG)
) where {T <: AbstractFloat}
    nb = length(u_hat_b)
    n_vol = length(u_hat_all)
    kh = T.(clamped_uniform_knots(nh, dh))

    if nb == 0
        nu_empty = max(du + 1, 4)
        ku_empty = T.(clamped_uniform_knots(nu_empty, du))
        np_empty = nu_empty * nh
        Nu_e = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        Nh_e = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
        psi_idx_e = ones(Int, 16, n_vol)
        psi_w_e = zeros(T, 16, n_vol)
        @inbounds for v in 1:n_vol
            su = clamp(u_hat_all[v], zero(T), one(T))
            sh = clamp(h_all[v], zero(T), one(T))
            iu = find_span(nu_empty, du, su, ku_empty)
            ih = find_span(nh, dh, sh, kh)
            basis_funs!(Nu_e, iu, su, du, ku_empty)
            basis_funs!(Nh_e, ih, sh, dh, kh)
            slot = 0
            for b in 0:dh, a in 0:du

                slot += 1
                psi_idx_e[slot, v] = (iu - du + a) + (ih - dh + b - 1) * nu_empty
                psi_w_e[slot, v] = Nu_e[a + 1] * Nh_e[b + 1]
            end
        end
        return nu_empty, nh, du, dh, ku_empty, kh, zeros(T, np_empty, 0),
        psi_idx_e, psi_w_e, ones(Int, 16, 0), zeros(T, 16, 0)
    end

    # Blade-adapted knot vector with folded upstream (c_1=c_2=c_3) and downstream
    # (c_{nu-2}=c_{nu-1}=c_{nu}) control points for monotone zero-overshoot ducts.
    u_le = minimum(u_hat_b)
    u_te = maximum(u_hat_b)
    delta_u = max((u_te - u_le) / T(n_spans), T(1.0e-4))
    interior = T[]
    u_pre = u_le - pre_fac * delta_u
    u_pre > T(1.0e-4) && push!(interior, u_pre)
    for k in 0:n_spans
        uk = u_le + T(k) * delta_u
        if T(1.0e-4) < uk < one(T) - T(1.0e-4) &&
           (isempty(interior) || uk > interior[end] + T(1.0e-5))
            push!(interior, uk)
        end
    end
    u_post = u_te + pre_fac * delta_u
    if u_post < one(T) - T(1.0e-4) &&
       (isempty(interior) || u_post > interior[end] + T(1.0e-5))
        push!(interior, u_post)
    end
    ku = vcat(zeros(T, du + 1), interior, ones(T, du + 1))
    nu = length(ku) - du - 1
    np = nu * nh

    i_le = u_pre > T(1.0e-4) ? min(3, nu) : 1
    i_te = u_post < one(T) - T(1.0e-4) ? max(nu - 2, i_le + 1) : nu
    n_act_u = i_te - i_le + 1
    col_map = Int[clamp(i, i_le, i_te) - i_le + 1 for i in 1:nu]
    np_red = n_act_u * nh

    B_red = zeros(T, nb, np_red)
    psi_b_idx = ones(Int, 16, nb)
    psi_b_w = zeros(T, 16, nb)
    Nu = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    Nh = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    @inbounds for k in 1:nb
        su = clamp(u_hat_b[k], zero(T), one(T))
        sh = clamp(h_b[k], zero(T), one(T))
        iu = find_span(nu, du, su, ku)
        ih = find_span(nh, dh, sh, kh)
        basis_funs!(Nu, iu, su, du, ku)
        basis_funs!(Nh, ih, sh, dh, kh)
        slot = 0
        for b in 0:dh, a in 0:du

            slot += 1
            col_full = (iu - du + a) + (ih - dh + b - 1) * nu
            col_red = col_map[iu - du + a] + (ih - dh + b - 1) * n_act_u
            w = Nu[a + 1] * Nh[b + 1]
            B_red[k, col_red] += w
            psi_b_idx[slot, k] = col_full
            psi_b_w[slot, k] = w
        end
    end

    psi_idx = ones(Int, 16, n_vol)
    psi_w = zeros(T, 16, n_vol)
    @inbounds for v in 1:n_vol
        su = clamp(u_hat_all[v], zero(T), one(T))
        sh = clamp(h_all[v], zero(T), one(T))
        iu = find_span(nu, du, su, ku)
        ih = find_span(nh, dh, sh, kh)
        basis_funs!(Nu, iu, su, du, ku)
        basis_funs!(Nh, ih, sh, dh, kh)
        slot = 0
        for b in 0:dh, a in 0:du

            slot += 1
            psi_idx[slot, v] = (iu - du + a) + (ih - dh + b - 1) * nu
            psi_w[slot, v] = Nu[a + 1] * Nh[b + 1]
        end
    end

    # Mild H1 finite-difference regularization on the folded active control net.
    A = B_red' * B_red
    aspect_sq = (H_m / max(L_m * max(u_te - u_le, T(1.0e-3)), T(1.0e-6)))^2
    lam_u = eps_reg * max(one(T), T(nb) / T(max(np_red, 1)))
    lam_h = lam_u * clamp(aspect_sq, T(0.25), T(4.0))
    @inbounds for j in 1:nh, i in 1:n_act_u

        p = i + (j - 1) * n_act_u
        if i < n_act_u
            q = (i + 1) + (j - 1) * n_act_u
            A[p, p] += lam_u
            A[q, q] += lam_u
            A[p, q] -= lam_u
            A[q, p] -= lam_u
        end
        if j < nh
            q = i + j * n_act_u
            A[p, p] += lam_h
            A[q, q] += lam_h
            A[p, q] -= lam_h
            A[q, p] -= lam_h
        end
    end
    tr_avg = max(sum(A[i, i] for i in 1:np_red) / T(max(np_red, 1)), T(1.0e-12))
    @inbounds for i in 1:np_red
        A[i, i] += T(1.0e-12) * tr_avg
    end
    M_red = A \ B_red'
    M_psi = zeros(T, np, nb)
    @inbounds for j in 1:nh, i in 1:nu
        # Zero spanwise slope at both upstream and downstream endwalls while preserving endpoint angles.
        in_duct_row = ((i < i_le && i_le >= 3) || (i > i_te && i_te <= nu - 2)) && nh >= 4
        j_eff = in_duct_row ? (j == 2 ? 1 : (j == nh - 1 ? nh : j)) : j
        r_full = i + (j - 1) * nu
        r_red = col_map[i] + (j_eff - 1) * n_act_u
        for k in 1:nb
            M_psi[r_full, k] = M_red[r_red, k]
        end
    end
    return nu, nh, du, dh, ku, kh, M_psi, psi_idx, psi_w, psi_b_idx, psi_b_w
end

function _detect_baseline_gap(
        X_vol0::AbstractMatrix{T},
        blade_verts::Vector{Int},
        h0::Vector{T},
        h_ref::T,
        u0::Vector{T},
        origin::SVector{3, T},
        e3::SVector{3, T},
        r0_vec::Vector{T},
        cp0_2d::Array{T, 3},
        degs_2d::NTuple{2, Int},
        knots_2d::NTuple{2, Vector{T}},
        hub_cps::Vector{T},
        shr_cps::Vector{T},
        ew_deg::Int,
        ew_knots::Vector{T},
        is_bf::Bool,
        u_min::T,
        u_max::T;
        is_tip::Bool
)::Tuple{T, Vector{T}} where {T <: AbstractFloat}
    ew_cps = is_tip ? shr_cps : hub_cps
    d_cands = T[]
    for v in blade_verts
        in_band = is_tip ? (h0[v] >= h_ref - T(0.05)) : (h0[v] <= h_ref + T(0.05))
        in_band || continue
        d_pt = SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v]) - origin
        qv = SVector{2, T}(dot(d_pt, e3), r0_vec[v])
        push!(
            d_cands,
            _point_meridional_gap(
                cp0_2d, degs_2d, knots_2d, ew_cps, ew_deg, ew_knots,
                is_bf, u_min, u_max, qv, u0[v]; is_tip = is_tip
            )
        )
    end
    delta0 = zero(T)
    if !isempty(d_cands)
        sort!(d_cands)
        d_min = d_cands[1]
        d_band = filter(x -> x <= T(1.25) * max(d_min, T(1.0e-12)), d_cands)
        nbd = length(d_band)
        delta0 = isodd(nbd) ? d_band[div(nbd + 1, 2)] :
                 T(0.5) * (d_band[div(nbd, 2)] + d_band[div(nbd, 2) + 1])
    end
    nv = size(X_vol0, 2)
    a0 = Vector{T}(undef, nv)
    Threads.@threads :static for v in 1:nv
        a0[v] = _exact_gap_h_at_u(
            cp0_2d, degs_2d, knots_2d, hub_cps, shr_cps, ew_deg, ew_knots,
            is_bf, u_min, u_max, u0[v], delta0; is_tip = is_tip
        )
    end
    return delta0, a0
end

"""
    build_flowpath_plan(zone, X_vol0, ffd2d, cs; ...) -> FlowpathPlan

Build the immutable offline [`FlowpathPlan`](@ref) for a cylindrical zone. Supports
2D+3D meridional zones, pure-3D cylindrical zones (`ffd2d === nothing`), and pure-2D
blade-free zones (`isempty(blade_verts)`).
"""
function build_flowpath_plan(
        zone::UnstructuredZone{T},
        X_vol0::AbstractMatrix{T},
        ffd2d::Union{Nothing, BSplineFFD{2, T}},
        cs::CylindricalCoordSystem;
        blade_verts::Vector{Int} = Int[],
        blade_patch_names::Vector{String} = String[],
        hub_verts::Vector{Int} = Int[],
        shroud_verts::Vector{Int} = Int[],
        inlet_verts::Vector{Int} = Int[],
        outlet_verts::Vector{Int} = Int[],
        io_fixed_verts::Vector{Int} = Int[],
        n_blades::Int = 0,
        idw_options::IDWarpOptions = IDWarpOptions(),
        periodic_patch_names::Vector{String} = String[],
        tip_clearance_override::Union{Nothing, T} = nothing,
        hub_clearance_override::Union{Nothing, T} = nothing
)::FlowpathPlan{T} where {T <: AbstractFloat}
    nv = size(X_vol0, 2)
    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))

    # Build trivial 2x2 AABB bilinear block when no 2D meridional FFD is attached
    z_lo = T(Inf)
    z_hi = T(-Inf)
    r_lo = T(Inf)
    r_hi = T(-Inf)
    th_raw = Vector{T}(undef, nv)
    cos_th0 = Vector{T}(undef, nv)
    sin_th0 = Vector{T}(undef, nv)
    r0_vec = Vector{T}(undef, nv)
    tol2 = T(1.0e-24)
    @inbounds for v in 1:nv
        d = SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v]) - origin
        z = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r = r2 <= tol2 ? zero(T) : sqrt(r2)
        r0_vec[v] = r
        z < z_lo && (z_lo = z)
        z > z_hi && (z_hi = z)
        r < r_lo && (r_lo = r)
        r > r_hi && (r_hi = r)
        if r2 <= tol2
            cos_th0[v] = one(T)
            sin_th0[v] = zero(T)
            th_raw[v] = zero(T)
        else
            inv_r = one(T) / r
            cos_th0[v] = c1 * inv_r
            sin_th0[v] = c2 * inv_r
            th_raw[v] = atan(c2, c1)
        end
    end

    has_2d = ffd2d !== nothing
    blk0 = if has_2d
        ffd2d
    else
        pad_z = T(0.5) * max(z_hi - z_lo, T(1.0e-3))
        pad_r = T(0.5) * max(r_hi - r_lo, T(1.0e-3))
        create_box_ffd(
            "__flowpath_aabb__",
            SVector{2, T}(z_lo - pad_z, max(zero(T), r_lo - pad_r)),
            SVector{2, T}(z_hi + pad_z, r_hi + pad_r),
            (2, 2);
            degrees = (1, 1)
        )
    end
    cp0_2d = copy(blk0.control_points)
    degs_2d = blk0.degrees
    knots_2d = blk0.knots

    # Invert baseline volume coordinates onto blk0
    st0, sp0, sx0 = _build_coarse_seed_tree(blk0)
    u0 = zeros(T, nv)
    v_raw = zeros(T, nv)
    is_ext = falses(nv)
    ext_ax = zeros(Int, nv)
    ext_xi = fill(SVector{2, T}(zero(T), zero(T)), nv)
    ext_off = fill(SVector{2, T}(zero(T), zero(T)), nv)
    ext_tol = T(1.0e-10)
    eps_b = T(1.0e-11)
    Threads.@threads :static for v in 1:nv
        d = SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v]) - origin
        q = SVector{2, T}(dot(d, e3), r0_vec[v])
        xi, res = invert_ffd_point(
            blk0, q; seed_tree = st0, seed_pts = sp0, seed_xis = sx0,
            tol = T(1.0e-12), max_iter = 50
        )
        if res <= ext_tol
            u0[v] = xi[1]
            v_raw[v] = xi[2]
        else
            xi_b = _polish_boundary_param(blk0, q, xi)
            p0_b = _eval_ffd_val(blk0, xi_b)
            is_ext[v] = true
            ext_xi[v] = xi_b
            ext_off[v] = q - p0_b
            u0[v] = xi_b[1]
            v_raw[v] = xi_b[2]
            u_b = xi_b[1] <= eps_b || xi_b[1] >= one(T) - eps_b
            v_b = xi_b[2] <= eps_b || xi_b[2] >= one(T) - eps_b
            ext_ax[v] = (v_b && !u_b) ? 1 : ((u_b && !v_b) ? 2 : 0)
        end
    end

    u_min = nv > 0 ? minimum(u0) : zero(T)
    u_max = nv > 0 ? maximum(u0) : one(T)
    u_span = max(u_max - u_min, T(1.0e-12))
    u0_hat = T[clamp((u0[v] - u_min) / u_span, zero(T), one(T)) for v in 1:nv]

    # Fit endwall curves on normalized u_hat in [0, 1] to avoid C0 corners and wasted CPs
    # when a zone spans only a sub-interval of a multi-zone 2D meridional FFD.
    hub_cps, ew_deg, ew_knots = if !isempty(hub_verts)
        _fit_1d_endwall_bspline(
            T[u0_hat[v] for v in hub_verts], T[v_raw[v] for v in hub_verts]
        )
    else
        (zeros(T, 4), 3, T.(clamped_uniform_knots(4, 3)))
    end
    shr_cps, ew_deg_s, ew_knots_s = if !isempty(shroud_verts)
        _fit_1d_endwall_bspline(
            T[u0_hat[v] for v in shroud_verts], T[v_raw[v] for v in shroud_verts]
        )
    else
        (ones(T, 4), 3, T.(clamped_uniform_knots(4, 3)))
    end
    # Ensure hub & shroud curves share identical knot vector & degree
    if ew_deg_s != ew_deg || length(shr_cps) != length(hub_cps)
        n_shared = max(length(hub_cps), length(shr_cps), 4)
        hub_cps, ew_deg, ew_knots = _fit_1d_endwall_bspline(
            T[u0_hat[v] for v in hub_verts], T[v_raw[v] for v in hub_verts]; n_cp = n_shared
        )
        shr_cps, _, _ = _fit_1d_endwall_bspline(
            T[u0_hat[v] for v in shroud_verts], T[v_raw[v] for v in shroud_verts];
            n_cp = n_shared
        )
    end
    if isempty(hub_verts)
        fill!(hub_cps, zero(T))
    end
    if isempty(shroud_verts)
        fill!(shr_cps, one(T))
    end
    is_bf = all(x -> abs(x) < T(1.0e-9), hub_cps) &&
            all(x -> abs(x - one(T)) < T(1.0e-9), shr_cps)

    # Unclamped h0 guarantees exact identity (1 - h0) * vh(u0_hat) + h0 * vs(u0_hat) == v_raw
    h0 = Vector{T}(undef, nv)
    @inbounds for v in 1:nv
        if is_bf
            h0[v] = v_raw[v]
        else
            vh, _ = _eval_1d_bspline_val_deriv(hub_cps, ew_deg, ew_knots, u0_hat[v])
            vs, _ = _eval_1d_bspline_val_deriv(shr_cps, ew_deg, ew_knots, u0_hat[v])
            den = vs - vh
            h0[v] = abs(den) > T(1.0e-12) ? (v_raw[v] - vh) / den : v_raw[v]
        end
    end

    # Streamwise arc length L_m, mean span H_m, and mean radius r_mean
    ns = 64
    L_m = zero(T)
    for k in 1:ns
        uha = T(k - 1) / T(ns)
        uhb = T(k) / T(ns)
        ua = u_min + uha * (u_max - u_min)
        ub = u_min + uhb * (u_max - u_min)
        vha, _ = _eval_1d_bspline_val_deriv(hub_cps, ew_deg, ew_knots, uha)
        vsa, _ = _eval_1d_bspline_val_deriv(shr_cps, ew_deg, ew_knots, uha)
        vhb, _ = _eval_1d_bspline_val_deriv(hub_cps, ew_deg, ew_knots, uhb)
        vsb, _ = _eval_1d_bspline_val_deriv(shr_cps, ew_deg, ew_knots, uhb)
        pa = _eval_ffd_val(
            blk0, SVector{2, T}(clamp(ua, zero(T), one(T)),
                clamp(T(0.5) * (vha + vsa), zero(T), one(T)))
        )
        pb = _eval_ffd_val(
            blk0, SVector{2, T}(clamp(ub, zero(T), one(T)),
                clamp(T(0.5) * (vhb + vsb), zero(T), one(T)))
        )
        L_m += norm(pb - pa)
    end
    L_m = max(L_m, T(1.0e-6))
    uhm = T(0.5)
    um = T(0.5) * (u_min + u_max)
    vhm, _ = _eval_1d_bspline_val_deriv(hub_cps, ew_deg, ew_knots, uhm)
    vsm, _ = _eval_1d_bspline_val_deriv(shr_cps, ew_deg, ew_knots, uhm)
    phm = _eval_ffd_val(
        blk0, SVector{2, T}(clamp(um, zero(T), one(T)), clamp(vhm, zero(T), one(T)))
    )
    psm = _eval_ffd_val(
        blk0, SVector{2, T}(clamp(um, zero(T), one(T)), clamp(vsm, zero(T), one(T)))
    )
    H_m = max(norm(psm - phm), T(1.0e-6))

    has_blade = !isempty(blade_verts)
    r_mean = if has_blade
        max(sum(r0_vec[v] for v in blade_verts) / T(length(blade_verts)), T(1.0e-6))
    elseif nv > 0
        max(sum(r0_vec) / T(nv), T(1.0e-6))
    else
        one(T)
    end

    hub_set = Set{Int}(hub_verts)
    shr_set = Set{Int}(shroud_verts)
    io_slide_set = union(Set{Int}(inlet_verts), Set{Int}(outlet_verts))
    io_fixed_set = Set{Int}(io_fixed_verts)
    io_set = union(io_slide_set, io_fixed_set)
    bl_set = Set{Int}(blade_verts)

    # Tip / hub clearance detection on blade vertices
    h_tip0 = one(T)
    h_hub0 = zero(T)
    has_tip_gap = false
    has_hub_gap = false
    if has_blade
        h_max_b = maximum(h0[v] for v in blade_verts)
        h_min_b = minimum(h0[v] for v in blade_verts)
        if !isempty(shroud_verts) && isempty(intersect(bl_set, shr_set)) &&
           h_max_b < one(T) - T(1.0e-4) && h_max_b > T(0.5)
            has_tip_gap = true
            h_tip0 = h_max_b
        end
        if !isempty(hub_verts) && isempty(intersect(bl_set, hub_set)) &&
           h_min_b > T(1.0e-4) && h_min_b < T(0.5)
            has_hub_gap = true
            h_hub0 = h_min_b
        end
    end

    # Cell-BFS unwrapped azimuth for Stage B periodic query coordinates
    th_unwrap = has_blade ? _unwrap_angles_bfs(zone, th_raw) : th_raw
    q_vol0 = Matrix{T}(undef, 3, nv)
    @inbounds for v in 1:nv
        q_vol0[1, v] = L_m * u0_hat[v]
        q_vol0[2, v] = r_mean * th_unwrap[v]
        q_vol0[3, v] = H_m * h0[v]
    end

    nb = length(blade_verts)
    X_blade0 = Matrix{T}(undef, 3, nb)
    q_surf0 = Matrix{T}(undef, 3, nb)
    blade_on_ew = falses(nb)
    u_hat_b = Vector{T}(undef, nb)
    h_b = Vector{T}(undef, nb)
    @inbounds for (k, v) in enumerate(blade_verts)
        X_blade0[1, k] = X_vol0[1, v]
        X_blade0[2, k] = X_vol0[2, v]
        X_blade0[3, k] = X_vol0[3, v]
        q_surf0[1, k] = q_vol0[1, v]
        q_surf0[2, k] = q_vol0[2, v]
        q_surf0[3, k] = q_vol0[3, v]
        u_hat_b[k] = u0_hat[v]
        h_b[k] = h0[v]
        blade_on_ew[k] = (v in hub_set) || (v in shr_set)
    end

    # Pre-factored blade-adapted folded cubic B-spline angular operator
    psi_nu, psi_nh, psi_du, psi_dh, psi_ku, psi_kh, M_psi, psi_idx, psi_w,
    psi_b_idx, psi_b_w = _build_psi_operator(
        u_hat_b, h_b, u0_hat, h0, L_m, H_m
    )

    # Exact baseline or prescribed physical tip/hub clearance delta and reference span a_0(u_0)
    delta_tip0, a_tip0 = if has_tip_gap
        d_det, a_det = _detect_baseline_gap(
            X_vol0, blade_verts, h0, h_tip0, u0, origin, e3, r0_vec,
            cp0_2d, degs_2d, knots_2d, hub_cps, shr_cps, ew_deg, ew_knots,
            is_bf, u_min, u_max; is_tip = true
        )
        if tip_clearance_override !== nothing
            d_ovr = max(tip_clearance_override, zero(T))
            a_ovr = Vector{T}(undef, nv)
            Threads.@threads :static for v in 1:nv
                a_ovr[v] = _exact_gap_h_at_u(
                    cp0_2d, degs_2d, knots_2d, hub_cps, shr_cps, ew_deg, ew_knots,
                    is_bf, u_min, u_max, u0[v], d_ovr; is_tip = true
                )
            end
            (d_ovr, a_ovr)
        else
            (d_det, a_det)
        end
    else
        (zero(T), T[])
    end
    delta_hub0, a_hub0 = if has_hub_gap
        d_det, a_det = _detect_baseline_gap(
            X_vol0, blade_verts, h0, h_hub0, u0, origin, e3, r0_vec,
            cp0_2d, degs_2d, knots_2d, hub_cps, shr_cps, ew_deg, ew_knots,
            is_bf, u_min, u_max; is_tip = false
        )
        if hub_clearance_override !== nothing
            d_ovr = max(hub_clearance_override, zero(T))
            a_ovr = Vector{T}(undef, nv)
            Threads.@threads :static for v in 1:nv
                a_ovr[v] = _exact_gap_h_at_u(
                    cp0_2d, degs_2d, knots_2d, hub_cps, shr_cps, ew_deg, ew_knots,
                    is_bf, u_min, u_max, u0[v], d_ovr; is_tip = false
                )
            end
            (d_ovr, a_ovr)
        else
            (d_det, a_det)
        end
    else
        (zero(T), T[])
    end

    # Stage B blade-only condensed k-d tree + exact dual-wall damping scales s_u, s_h, s_th
    s_u = ones(T, nv)
    s_h = ones(T, nv)
    s_th = ones(T, nv)
    if !has_blade
        return FlowpathPlan{T, NoSymmetry{3}}(
            has_2d, false, is_bf, has_tip_gap, has_hub_gap, h_tip0, h_hub0,
            delta_tip0, delta_hub0, a_tip0, a_hub0,
            origin, e1, e2, e3, blk0, cp0_2d, degs_2d, knots_2d,
            hub_cps, shr_cps, ew_deg, ew_knots,
            Matrix{T}(X_vol0), u0, u0_hat, h0, cos_th0, sin_th0,
            is_ext, ext_ax, ext_xi, ext_off, u_min, u_max, L_m, H_m, r_mean,
            psi_nu, psi_nh, psi_du, psi_dh, psi_ku, psi_kh, M_psi, psi_idx, psi_w,
            blade_verts, X_blade0, blade_on_ew, psi_b_idx, psi_b_w,
            nothing, q_vol0, q_surf0, SMatrix{3, 3, T, 9}[], SMatrix{3, 3, T, 9}[],
            s_u, s_h, s_th, _empty_duct_phase_transport(T)
        )
    end

    areas_b = _blade_vertex_areas(zone, X_vol0, blade_verts, blade_patch_names)
    sym_b = if n_blades > 1
        dth_per = T(2) * T(pi) / T(n_blades)
        th_pitches = nv > 0 ? (maximum(th_unwrap) - minimum(th_unwrap)) / dth_per : one(T)
        dom_p = max(1, ceil(Int, th_pitches) + 1)
        TranslationalPeriodicity(
            SVector{3, T}(zero(T), r_mean * dth_per, zero(T));
            window_periods = 3, domain_periods = dom_p
        )
    else
        NoSymmetry{3}()
    end
    opts_b = IDWarpOptions(
        a_exp = 3.0,
        b_exp = 5.0,
        alpha = idw_options.alpha,
        l_def_factor = idw_options.l_def_factor,
        leaf_size = idw_options.leaf_size,
        error_tol = idw_options.error_tol,
        pushup_mode = :area_weighted
    )
    topo_b = build_idwarp_topology(
        q_surf0, areas_b, blade_verts, nv; options = opts_b, symmetry = sym_b
    )
    id3 = SMatrix{3, 3, T, 9}(I)
    M_surf_eye = fill(id3, nb)
    M_tree_eye = fill(id3, n_tree_nodes(topo_b.tree))
    z_tree = fill(zero(SVector{3, T}), n_tree_nodes(topo_b.tree))
    z_surf = fill(zero(SVector{3, T}), nb)
    L_def = topo_b.L_def
    alp = topo_b.alpha
    a_e = topo_b.a_exp
    b_e = topo_b.b_exp

    has_io_fixed = !isempty(io_fixed_set)
    u_b_min = minimum(u0[v] for v in blade_verts)
    u_b_max = maximum(u0[v] for v in blade_verts)
    u_tol = T(1.0e-4) * max(u_max - u_min, T(1.0e-12))
    has_lo_fix = has_io_fixed && any(v -> u0[v] < u_b_min - u_tol, io_fixed_set)
    has_hi_fix = has_io_fixed && any(v -> u0[v] > u_b_max + u_tol, io_fixed_set)
    if has_io_fixed && !has_lo_fix && !has_hi_fix
        has_lo_fix = true
        has_hi_fix = true
    end

    Threads.@threads :static for v in 1:nv
        on_ew = (v in hub_set) || (v in shr_set)
        on_io = v in io_set
        on_io_fix = has_io_fixed && (v in io_fixed_set)
        on_bl = v in bl_set
        if on_ew
            s_h[v] = zero(T)
        elseif on_bl
            s_h[v] = one(T)
        end
        if on_io
            s_u[v] = zero(T)
        elseif on_bl
            s_u[v] = one(T)
        end
        if on_io_fix
            s_th[v] = zero(T)
        elseif on_bl
            s_th[v] = one(T)
        end
        need_D = (!on_ew && !on_bl) || (!on_io && !on_bl) ||
                 (has_io_fixed && !on_io_fix && !on_bl)
        if need_D
            xq = SVector{3, T}(q_vol0[1, v], q_vol0[2, v], q_vol0[3, v])
            _, _, D_v = _eval_node_tree_fwd(
                xq, M_surf_eye, z_surf, M_tree_eye, z_tree,
                nothing, nothing, nothing, nothing, topo_b
            )
            if !on_ew && !on_bl
                hc = clamp(h0[v], zero(T), one(T))
                w_ew = _flowpath_wall_integral(H_m * hc, L_def, alp, a_e, b_e) +
                       _flowpath_wall_integral(H_m * (one(T) - hc), L_def, alp, a_e, b_e)
                s_h[v] = D_v > zero(T) ? (D_v / (D_v + w_ew)) : zero(T)
            end
            uc = u0_hat[v]
            if !on_io && !on_bl
                w_io = _flowpath_wall_integral(L_m * uc, L_def, alp, a_e, b_e) +
                       _flowpath_wall_integral(L_m * (one(T) - uc), L_def, alp, a_e, b_e)
                s_u[v] = D_v > zero(T) ? (D_v / (D_v + w_io)) : zero(T)
            end
            if has_io_fixed && !on_io_fix && !on_bl
                w_th = (has_lo_fix ?
                        _flowpath_wall_integral(L_m * uc, L_def, alp, a_e, b_e) :
                        zero(T)) +
                       (has_hi_fix ?
                        _flowpath_wall_integral(L_m * (one(T) - uc), L_def, alp, a_e, b_e) :
                        zero(T))
                s_th[v] = D_v > zero(T) ? (D_v / (D_v + w_th)) : zero(T)
            end
        end
    end

    phase_transport = _build_duct_phase_transport(
        zone, n_blades, periodic_patch_names, io_slide_set, blade_verts,
        u0, h0, X_vol0, origin, e1, e2, e3
    )

    return FlowpathPlan{T, typeof(sym_b)}(
        has_2d, true, is_bf, has_tip_gap, has_hub_gap, h_tip0, h_hub0,
        delta_tip0, delta_hub0, a_tip0, a_hub0,
        origin, e1, e2, e3, blk0, cp0_2d, degs_2d, knots_2d,
        hub_cps, shr_cps, ew_deg, ew_knots,
        Matrix{T}(X_vol0), u0, u0_hat, h0, cos_th0, sin_th0,
        is_ext, ext_ax, ext_xi, ext_off, u_min, u_max, L_m, H_m, r_mean,
        psi_nu, psi_nh, psi_du, psi_dh, psi_ku, psi_kh, M_psi, psi_idx, psi_w,
        blade_verts, X_blade0, blade_on_ew, psi_b_idx, psi_b_w,
        topo_b, q_vol0, q_surf0, M_surf_eye, M_tree_eye, s_u, s_h, s_th,
        phase_transport
    )
end
