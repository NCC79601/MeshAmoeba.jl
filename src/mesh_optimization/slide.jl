# General sliding-manifold interface for 2-DOF tangential surface smoothing.
# Sliding vertices optimize absolute surface coordinates (u, θ) initialized from Stage 1,
# so the converged equilibrium X*(u*, θ*; X^A, cp_def_2d) has zero (u_A, θ_A) dependence
# in implicit-function-theorem (IFT) Enzyme differentiation.

"""
    AbstractSlideSurface{T <: AbstractFloat}

Abstract interface for parametric 2-DOF surfaces on which boundary vertices may slide
tangentially during Stage-2 variational post-smoothing while remaining strictly locked to
the deformed geometry.
"""
abstract type AbstractSlideSurface{T <: AbstractFloat} end

"""
    MeridionalSlideSurface{T <: AbstractFloat} <: AbstractSlideSurface{T}

Axisymmetric 2-DOF sliding manifold evaluating coordinates on each vertex's baseline
stream coordinate `h0[v]` through a deformed 2D meridional B-spline surface `cp_def_2d`,
guaranteeing exact geometry fidelity, exact rotational periodicity for slave pairs, and
bit-exact identity at initialization.
"""
struct MeridionalSlideSurface{T <: AbstractFloat} <: AbstractSlideSurface{T}
    origin::SVector{3, T}
    e1::SVector{3, T}
    e2::SVector{3, T}
    e3::SVector{3, T}
    cp0_2d::Array{T, 3}
    degs_2d::NTuple{2, Int}
    knots_2d::NTuple{2, Vector{T}}
    hub_cps::Vector{T}
    shr_cps::Vector{T}
    ew_deg::Int
    ew_knots::Vector{T}
    is_body_fitted::Bool
    u_min::T
    u_max::T
    # Per-volume-vertex offline baseline data (1:n_vol)
    h0::Vector{T}
    u0::Vector{T}
    is_ext::BitVector
    # Physical scaling factors: ξ_1 = L_u * u, ξ_2 = r_ref[v] * θ
    L_u::T
    r_ref::Vector{T}
end

# Exact 1D clamped B-spline value, 1st, and 2nd derivatives via ders_basis_funs!.
@inline function _mo_eval_1d_d012(
        cps::Vector{T}, deg::Int, knots::Vector{T}, s::T
)::NTuple{3, T} where {T <: AbstractFloat}
    sc = clamp(s, zero(T), one(T))
    n = length(cps)
    span = find_span(n, deg, sc, knots)
    ders = MMatrix{3, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(ders, span, sc, deg, 2, knots)
    v0 = zero(T)
    v1 = zero(T)
    v2 = zero(T)
    @inbounds for j in 0:deg
        cp = cps[span - deg + j]
        v0 += ders[1, j + 1] * cp
        v1 += ders[2, j + 1] * cp
        v2 += ders[3, j + 1] * cp
    end
    return v0, v1, v2
end

# Exact meridional point (z, r) and 1st/2nd derivatives wrt parameter u at fixed h0.
@inline function _mo_eval_meridional_d012(
        surf::MeridionalSlideSurface{T},
        cp_def_2d::AbstractArray{T, 3},
        u::T,
        h::T
)::NTuple{3, SVector{2, T}} where {T <: AbstractFloat}
    uc = clamp(u, zero(T), one(T))
    u_span = max(surf.u_max - surf.u_min, T(1.0e-12))
    inv_us = one(T) / u_span
    v0, dv_du, d2v_du2 = if surf.is_body_fitted
        clamp(h, zero(T), one(T)), zero(T), zero(T)
    else
        uh_raw = (uc - surf.u_min) * inv_us
        vh, dvh1, dvh2 = _mo_eval_1d_d012(surf.hub_cps, surf.ew_deg, surf.ew_knots, uh_raw)
        vs, dvs1, dvs2 = _mo_eval_1d_d012(surf.shr_cps, surf.ew_deg, surf.ew_knots, uh_raw)
        if uh_raw <= zero(T) || uh_raw >= one(T)
            dvh1 = zero(T)
            dvh2 = zero(T)
            dvs1 = zero(T)
            dvs2 = zero(T)
        end
        vv = (one(T) - h) * vh + h * vs
        if vv <= zero(T) || vv >= one(T)
            clamp(vv, zero(T), one(T)), zero(T), zero(T)
        else
            dv = ((one(T) - h) * dvh1 + h * dvs1) * inv_us
            d2v = ((one(T) - h) * dvh2 + h * dvs2) * inv_us * inv_us
            vv, dv, d2v
        end
    end
    du, dv_deg = surf.degs_2d[1], surf.degs_2d[2]
    nu = size(cp_def_2d, 2)
    nv_c = size(cp_def_2d, 3)
    su = find_span(nu, du, uc, surf.knots_2d[1])
    sv = find_span(nv_c, dv_deg, v0, surf.knots_2d[2])
    Bu = MMatrix{3, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    Bv = MMatrix{3, _MAX_BSPLINE_DEGREE + 1, T}(undef)
    ders_basis_funs!(Bu, su, uc, du, 2, surf.knots_2d[1])
    ders_basis_funs!(Bv, sv, v0, dv_deg, 2, surf.knots_2d[2])
    z2 = zero(SVector{2, T})
    S, Su, Sv, Suu, Suv, Svv = z2, z2, z2, z2, z2, z2
    @inbounds for b in 0:dv_deg, a in 0:du

        p = SVector{2, T}(
            cp_def_2d[1, su - du + a, sv - dv_deg + b],
            cp_def_2d[2, su - du + a, sv - dv_deg + b]
        )
        u0 = Bu[1, a + 1]
        u1 = Bu[2, a + 1]
        u2 = Bu[3, a + 1]
        v_0 = Bv[1, b + 1]
        v_1 = Bv[2, b + 1]
        v_2 = Bv[3, b + 1]
        S += (u0 * v_0) * p
        Su += (u1 * v_0) * p
        Sv += (u0 * v_1) * p
        Suu += (u2 * v_0) * p
        Suv += (u1 * v_1) * p
        Svv += (u0 * v_2) * p
    end
    # Zero boundary clamp derivatives strictly outside (0, 1)
    if u <= zero(T) || u >= one(T)
        dq = zero(SVector{2, T})
        d2q = zero(SVector{2, T})
    else
        dq = Su + dv_du * Sv
        d2q = Suu + T(2) * dv_du * Suv + (dv_du * dv_du) * Svv + d2v_du2 * Sv
    end
    return S, dq, d2q
end

# Evaluate 3D position X(u, θ; cp_def_2d) for Enzyme-safe direct/IFT differentiation.
@inline function _mo_slide_pos(
        surf::MeridionalSlideSurface{T},
        cp_def_2d::AbstractArray{T, 3},
        v::Int,
        u::T,
        th::T
)::SVector{3, T} where {T <: AbstractFloat}
    q, _, _ = _mo_eval_meridional_d012(surf, cp_def_2d, u, surf.h0[v])
    s_th, c_th = sincos(th)
    er = c_th * surf.e1 + s_th * surf.e2
    return surf.origin + q[1] * surf.e3 + max(zero(T), q[2]) * er
end

# Evaluate 3D position, padded tangent Jacobian J (3x3, col 3 = 0), and metric 2nd partials
# (X_11, X_12, X_22) with respect to scaled coordinates ξ_1 = L_u * u, ξ_2 = r_ref * θ.
@inline function _mo_slide_jet(
        surf::MeridionalSlideSurface{T},
        cp_def_2d::AbstractArray{T, 3},
        v::Int,
        u::T,
        th::T,
        r_scale::T
)::Tuple{SVector{3, T}, SMatrix{3, 3, T, 9}, SVector{3, T}, SVector{3, T},
        SVector{3, T}} where {T <: AbstractFloat}
    q, dq, d2q = _mo_eval_meridional_d012(surf, cp_def_2d, u, surf.h0[v])
    s_th, c_th = sincos(th)
    er = c_th * surf.e1 + s_th * surf.e2
    eth = -s_th * surf.e1 + c_th * surf.e2
    r_val = max(zero(T), q[2])
    pos = surf.origin + q[1] * surf.e3 + r_val * er
    inv_Lu = one(T) / surf.L_u
    inv_r = one(T) / r_scale
    t1 = (dq[1] * surf.e3 + dq[2] * er) * inv_Lu
    t2 = (r_val * inv_r) * eth
    J = SMatrix{3, 3, T, 9}(
        t1[1], t1[2], t1[3], t2[1], t2[2], t2[3], zero(T), zero(T), zero(T)
    )
    X11 = (d2q[1] * surf.e3 + d2q[2] * er) * (inv_Lu * inv_Lu)
    X12 = (dq[2] * (inv_Lu * inv_r)) * eth
    X22 = (-r_val * (inv_r * inv_r)) * er
    return pos, J, X11, X12, X22
end

# Enzyme-safe position + tangent Jacobian only (zero 2nd-derivative overhead).
@inline function _mo_slide_pos_jac(
        surf::MeridionalSlideSurface{T},
        cp_def_2d::AbstractArray{T, 3},
        v::Int,
        u::T,
        th::T,
        r_scale::T
)::Tuple{SVector{3, T}, SMatrix{3, 3, T, 9}} where {T <: AbstractFloat}
    pos, J, _, _, _ = _mo_slide_jet(surf, cp_def_2d, v, u, th, r_scale)
    return pos, J
end

# Exact 1D Newton recovery of Stage-1 absolute (u_A, θ_A) for sliding master vertices.
function _mo_init_slide_coords(
        XA::AbstractMatrix{T},
        cp_def_2d::AbstractArray{T, 3},
        surf::MeridionalSlideSurface{T},
        free_verts::Vector{Int},
        is_sliding::BitVector
)::Tuple{Vector{T}, Vector{T}} where {T <: AbstractFloat}
    nf = length(free_verts)
    u_cur = zeros(T, nf)
    th_cur = zeros(T, nf)
    @inbounds for fi in 1:nf
        v = free_verts[fi]
        is_sliding[v] || continue
        d = _mo_get_pt(XA, v) - surf.origin
        zA = dot(d, surf.e3)
        c1 = dot(d, surf.e1)
        c2 = dot(d, surf.e2)
        rA = hypot(c1, c2)
        th_cur[fi] = atan(c2, c1)
        qA = SVector{2, T}(zA, rA)
        uc = clamp(surf.u0[v], zero(T), one(T))
        h = surf.h0[v]
        for _ in 1:12
            q, dq, _ = _mo_eval_meridional_d012(surf, cp_def_2d, uc, h)
            denom = dot(dq, dq)
            denom < T(1.0e-24) && break
            du = -dot(q - qA, dq) / denom
            uc = clamp(uc + du, zero(T), one(T))
            abs(du) < T(4) * eps(T) && break
        end
        u_cur[fi] = uc
    end
    return u_cur, th_cur
end

# Build MeridionalSlideSurface from a FlowpathPlan (pure adapter; mesh_optimization stays general).
function _mo_slide_surface_from_flowpath(
        plan::FlowpathPlan{T}
)::MeridionalSlideSurface{T} where {T <: AbstractFloat}
    u_span = max(plan.u_max - plan.u_min, T(1.0e-12))
    L_u = max(plan.L_m / u_span, T(1.0e-6))
    nv = size(plan.X_vol0, 2)
    r_ref = Vector{T}(undef, nv)
    @inbounds for v in 1:nv
        d = _mo_get_pt(plan.X_vol0, v) - plan.origin
        c1 = dot(d, plan.e1)
        c2 = dot(d, plan.e2)
        r_ref[v] = max(hypot(c1, c2), T(1.0e-6))
    end
    return MeridionalSlideSurface{T}(
        plan.origin, plan.e1, plan.e2, plan.e3,
        copy(plan.cp0_2d), plan.degs_2d, (copy(plan.knots_2d[1]), copy(plan.knots_2d[2])),
        copy(plan.hub_cps), copy(plan.shr_cps), plan.ew_deg, copy(plan.ew_knots),
        plan.is_body_fitted, plan.u_min, plan.u_max,
        copy(plan.h0), copy(plan.u0), copy(plan.is_ext), L_u, r_ref
    )
end
