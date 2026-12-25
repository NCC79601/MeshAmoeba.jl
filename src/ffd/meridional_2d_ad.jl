# Exact loop-free implicit-function-theorem (IFT) cache and Enzyme-safe kernel for
# differentiating `F_2D(X_in, dP_2d)` with respect to BOTH `X_in` and `dP_2d` without
# taping Newton inversion loops.
struct _F2DIFTCache{T <: AbstractFloat}
    q_star::Vector{SVector{2, T}}
    xi_star::Vector{SVector{2, T}}
    is_ext::Vector{Bool}
    ext_ax::Vector{Int}          # 1 => u varies (v fixed), 2 => v varies (u fixed)
    J0_inv::Vector{SMatrix{2, 2, T, 4}}
    g_t_b::Vector{SVector{2, T}} # 1D boundary-projection gradient d(t)/d(q)
end

function _build_f2d_ift_cache(
        X_in::AbstractMatrix{T},
        ffd2d::BSplineFFD{2, T},
        cs::CylindricalCoordSystem;
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        axis_tol::T = T(1.0e-12)
)::_F2DIFTCache{T} where {T <: AbstractFloat}
    n_pts = size(X_in, 2)
    q_star = Vector{SVector{2, T}}(undef, n_pts)
    xi_star = Vector{SVector{2, T}}(undef, n_pts)
    is_ext = Vector{Bool}(undef, n_pts)
    ext_ax = zeros(Int, n_pts)
    J0_inv = Vector{SMatrix{2, 2, T, 4}}(undef, n_pts)
    g_t_b = fill(zero(SVector{2, T}), n_pts)
    n_pts == 0 && return _F2DIFTCache{T}(q_star, xi_star, is_ext, ext_ax, J0_inv, g_t_b)

    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
    st, sp, sx = _build_coarse_seed_tree(ffd2d)
    t_tol = T(tol)
    ext_tol = T(max(10.0 * tol, 1.0e-10))
    eps_t = T(1.0e-6)
    id2 = SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))

    @inbounds for j in 1:n_pts
        d = SVector{3, T}(X_in[1, j], X_in[2, j], X_in[3, j]) - origin
        z = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r = r2 <= axis_tol * axis_tol ? zero(T) : sqrt(r2)
        q = SVector{2, T}(z, r)
        q_star[j] = q
        xi, res = invert_ffd_point(
            ffd2d, q; seed_tree = st, seed_pts = sp, seed_xis = sx,
            tol = t_tol, max_iter = max_iter
        )
        if res <= ext_tol
            is_ext[j] = false
            xi_star[j] = xi
            _, J0 = _eval_ffd_val_and_jac(ffd2d, xi)
            det0 = _mat_det(J0)
            J0_inv[j] = abs(det0) > T(1.0e-24) ? inv(J0) : zero(SMatrix{2, 2, T, 4})
        else
            is_ext[j] = true
            xi_b = _polish_boundary_param(ffd2d, q, xi)
            xi_star[j] = xi_b
            J0_inv[j] = id2
            eps_b = T(1.0e-11)
            u_b = xi_b[1] <= eps_b || xi_b[1] >= one(T) - eps_b
            v_b = xi_b[2] <= eps_b || xi_b[2] >= one(T) - eps_b
            if (v_b && !u_b) || (u_b && !v_b)
                ax = v_b ? 1 : 2
                ext_ax[j] = ax
                p0, J0 = _eval_ffd_val_and_jac(ffd2d, xi_b)
                tan = SVector{2, T}(J0[1, ax], J0[2, ax])
                # 1D closest-point IFT: d(t)/d(q) = tan / (dot(tan, tan) - dot(q - p0, d2p/dt2))
                t_val = xi_b[ax]
                if t_val > eps_b && t_val < one(T) - eps_b
                    tp = min(one(T), t_val + eps_t)
                    tm = max(zero(T), t_val - eps_t)
                    if tp > tm
                        xip = ax == 1 ? SVector{2, T}(tp, xi_b[2]) :
                              SVector{2, T}(xi_b[1], tp)
                        xim = ax == 1 ? SVector{2, T}(tm, xi_b[2]) :
                              SVector{2, T}(xi_b[1], tm)
                        _, Jp = _eval_ffd_val_and_jac(ffd2d, xip)
                        _, Jm = _eval_ffd_val_and_jac(ffd2d, xim)
                        d2p = (SVector{2, T}(Jp[1, ax], Jp[2, ax]) -
                               SVector{2, T}(Jm[1, ax], Jm[2, ax])) / (tp - tm)
                        tan_sq = dot(tan, tan)
                        denom = tan_sq - dot(q - p0, d2p)
                        if tan_sq > T(1.0e-24) && abs(denom) > T(1.0e-12) * tan_sq
                            g_t_b[j] = tan / denom
                        end
                    end
                end
            end
        end
    end
    return _F2DIFTCache{T}(q_star, xi_star, is_ext, ext_ax, J0_inv, g_t_b)
end

@inline function _exterior_rot_2d_cp(
        cp0::Array{T, 3},
        cp1::Array{T, 3},
        degrees::NTuple{2, Int},
        knots::NTuple{2, Vector{T}},
        xi::SVector{2, T}
)::Tuple{SVector{2, T}, SVector{2, T}, SMatrix{2, 2, T, 4}} where {T <: AbstractFloat}
    p0, d0u, d0v = eval_bspline_surface_jacobian(
        cp0, xi[1], xi[2], degrees[1], degrees[2], knots[1], knots[2], Val(2)
    )
    J0 = @inbounds SMatrix{2, 2, T, 4}(d0u[1], d0u[2], d0v[1], d0v[2])
    p1, d1u, d1v = eval_bspline_surface_jacobian(
        cp1, xi[1], xi[2], degrees[1], degrees[2], knots[1], knots[2], Val(2)
    )
    J1 = @inbounds SMatrix{2, 2, T, 4}(d1u[1], d1u[2], d1v[1], d1v[2])
    eps_b = T(1.0e-11)
    u_b = xi[1] <= eps_b || xi[1] >= one(T) - eps_b
    v_b = xi[2] <= eps_b || xi[2] >= one(T) - eps_b
    R = if (v_b && !u_b) || (u_b && !v_b)
        col = v_b ? 1 : 2
        t0 = SVector{2, T}(J0[1, col], J0[2, col])
        t1 = SVector{2, T}(J1[1, col], J1[2, col])
        l0 = norm(t0)
        l1 = norm(t1)
        if l0 > T(1.0e-15) && l1 > T(1.0e-15)
            u0 = t0 / l0
            u1 = t1 / l1
            c = dot(u0, u1)
            sn = u0[1] * u1[2] - u0[2] * u1[1]
            SMatrix{2, 2, T, 4}(c, sn, -sn, c)
        else
            SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
        end
    else
        det0 = _mat_det(J0)
        abs(det0) > T(1.0e-24) ? _polar_rot_2d(J1 * inv(J0)) :
        SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
    end
    return p0, p1, R
end

function _apply_meridional_2d_ift!(
        X_out::AbstractMatrix{T},
        X_in::AbstractMatrix{T},
        cp_def::Array{T, 3},
        cp0::Array{T, 3},
        degrees::NTuple{2, Int},
        knots::NTuple{2, Vector{T}},
        cs::CylindricalCoordSystem,
        cache::_F2DIFTCache{T};
        axis_tol::T = T(1.0e-12)
)::Nothing where {T <: AbstractFloat}
    n_pts = size(X_in, 2)
    n_pts == 0 && return nothing
    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
    tol2 = axis_tol * axis_tol
    @inbounds for j in 1:n_pts
        d = SVector{3, T}(X_in[1, j], X_in[2, j], X_in[3, j]) - origin
        z = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        on_axis = r2 <= tol2
        r = on_axis ? zero(T) : sqrt(r2)
        q = SVector{2, T}(z, r)
        dq = q - cache.q_star[j]
        if !cache.is_ext[j]
            xi_eff = cache.xi_star[j] + cache.J0_inv[j] * dq
            p1 = eval_bspline_surface(
                cp_def, xi_eff[1], xi_eff[2],
                degrees[1], degrees[2], knots[1], knots[2], Val(2)
            )
            z_new = p1[1]
            r_new = max(zero(T), p1[2])
        else
            ax = cache.ext_ax[j]
            xi_b = cache.xi_star[j]
            xi_eff = if ax == 1
                SVector{2, T}(clamp(xi_b[1] + dot(cache.g_t_b[j], dq), zero(T), one(T)),
                    xi_b[2])
            elseif ax == 2
                SVector{2, T}(xi_b[1],
                    clamp(xi_b[2] + dot(cache.g_t_b[j], dq), zero(T), one(T)))
            else
                xi_b
            end
            p0, p1, R = _exterior_rot_2d_cp(cp0, cp_def, degrees, knots, xi_eff)
            q_new = p1 + R * (q - p0)
            z_new = q_new[1]
            r_new = max(zero(T), q_new[2])
        end
        xn = on_axis ? (origin + z_new * e3) :
             (origin + z_new * e3 + (r_new / r) * (c1 * e1 + c2 * e2))
        X_out[1, j] = xn[1]
        X_out[2, j] = xn[2]
        X_out[3, j] = xn[3]
    end
    return nothing
end
