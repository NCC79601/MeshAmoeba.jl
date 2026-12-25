function _compute_dv_du(
        u_samples::Vector{T}, v_samples::Vector{T}
)::Vector{T} where {T <: AbstractFloat}
    n = length(u_samples)
    dvdu = zeros(T, n)
    n <= 1 && return dvdu
    if n == 2
        du = u_samples[2] - u_samples[1]
        slope = iszero(du) ? zero(T) : (v_samples[2] - v_samples[1]) / du
        dvdu[1] = slope
        dvdu[2] = slope
        return dvdu
    end
    @inbounds for i in 1:n
        if i == 1
            h0 = u_samples[2] - u_samples[1]
            h1 = u_samples[3] - u_samples[2]
            dvdu[1] = -(2 * h0 + h1) / (h0 * (h0 + h1)) * v_samples[1] +
                      (h0 + h1) / (h0 * h1) * v_samples[2] -
                      h0 / (h1 * (h0 + h1)) * v_samples[3]
        elseif i == n
            h0 = u_samples[n - 1] - u_samples[n - 2]
            h1 = u_samples[n] - u_samples[n - 1]
            dvdu[n] = h1 / (h0 * (h0 + h1)) * v_samples[n - 2] -
                      (h0 + h1) / (h0 * h1) * v_samples[n - 1] +
                      (h0 + 2 * h1) / (h1 * (h0 + h1)) * v_samples[n]
        else
            h0 = u_samples[i] - u_samples[i - 1]
            h1 = u_samples[i + 1] - u_samples[i]
            dvdu[i] = -h1 / (h0 * (h0 + h1)) * v_samples[i - 1] +
                      (h1 - h0) / (h0 * h1) * v_samples[i] +
                      h0 / (h1 * (h0 + h1)) * v_samples[i + 1]
        end
    end
    return dvdu
end

"""
    TipClearanceSpec{T <: AbstractFloat}

Station-wise physical tip-clearance offset specification along a shroud curve
`(u_samples[k], v_samples[k])` of a 2D meridional `BSplineFFD{2, T}` block. Defaults to
the body-fitted shroud boundary `v = 1` when `v_samples` is omitted; supports arbitrary
interior curves `v_shroud(u) ∈ [0, 1]` using the exact parametric tangent
`∂S/∂u + (dv/du) ∂S/∂v`.
"""
struct TipClearanceSpec{T <: AbstractFloat}
    u_samples::Vector{T}
    v_samples::Vector{T}
    dv_du::Vector{T}
    offsets::Vector{T}
    function TipClearanceSpec{T}(
            u_samples::Vector{T}, v_samples::Vector{T},
            dv_du::Vector{T}, offsets::Vector{T}
    ) where {T <: AbstractFloat}
        n = length(u_samples)
        n >= 1 || throw(ArgumentError("TipClearanceSpec requires >= 1 sample."))
        length(v_samples) == n && length(dv_du) == n && length(offsets) == n ||
            throw(ArgumentError("TipClearanceSpec sample arrays must have equal length."))
        all(u -> zero(T) <= u <= one(T), u_samples) ||
            throw(ArgumentError("TipClearanceSpec u_samples must lie in [0, 1]."))
        all(v -> zero(T) <= v <= one(T), v_samples) ||
            throw(ArgumentError("TipClearanceSpec v_samples must lie in [0, 1]."))
        all(>=(zero(T)), offsets) ||
            throw(ArgumentError("TipClearanceSpec offsets must be non-negative."))
        return new{T}(u_samples, v_samples, dv_du, offsets)
    end
end

function TipClearanceSpec(
        u_samples::Vector{T}, offsets::Vector{T};
        v_samples::Union{Nothing, Vector{T}} = nothing
) where {T <: AbstractFloat}
    vs = v_samples === nothing ? fill(one(T), length(u_samples)) : v_samples
    dvdu = v_samples === nothing ? zeros(T, length(u_samples)) :
           _compute_dv_du(u_samples, vs)
    return TipClearanceSpec{T}(u_samples, vs, dvdu, offsets)
end

function TipClearanceSpec(
        u_samples::Vector{T}, offset::T;
        v_samples::Union{Nothing, Vector{T}} = nothing
) where {T <: AbstractFloat}
    return TipClearanceSpec(
        u_samples, fill(offset, length(u_samples)); v_samples = v_samples
    )
end

@inline function _shroud_inward_point(
        ffd_cp::AbstractArray{T, 3}, u::T, v::T, dvdu::T, degs::NTuple{2, Int},
        knots::NTuple{2, Vector{T}}, gap::T
)::SVector{2, T} where {T <: AbstractFloat}
    p, dp_du, dp_dv = eval_bspline_surface_jacobian(
        ffd_cp, u, v, degs[1], degs[2], knots[1], knots[2], Val(2)
    )
    tang = dp_du + dvdu * dp_dv
    t_norm = norm(tang)
    t_norm > zero(T) || throw(ArgumentError("Degenerate shroud tangent at u=$u, v=$v."))
    t = tang / t_norm
    n_in = SVector{2, T}(-t[2], t[1])
    if dot(n_in, dp_dv) > zero(T)
        n_in = -n_in
    end
    return p + gap * n_in
end

"""
    eval_tip_clearance_curve!(tip_pts, ffd_cp, degs, knots, spec) -> nothing

Evaluate the constant physical tip-clearance curve
`c_tip(u) = c_shroud(u) + δ_tip(u) * n_in(u)` along `(u_samples, v_samples)` of a 2D
meridional FFD control-point array `ffd_cp` (`2 × Nu × Nv`), storing `(z, r)` points into
`tip_pts` (`2 × length(spec.u_samples)`). Zero-allocation and `Enzyme`-differentiable.
"""
function eval_tip_clearance_curve!(
        tip_pts::Matrix{T}, ffd_cp::AbstractArray{T, 3},
        degs::NTuple{2, Int}, knots::NTuple{2, Vector{T}},
        spec::TipClearanceSpec{T}
) where {T <: AbstractFloat}
    @inbounds for k in eachindex(spec.u_samples)
        pt = _shroud_inward_point(
            ffd_cp, spec.u_samples[k], spec.v_samples[k], spec.dv_du[k],
            degs, knots, spec.offsets[k]
        )
        tip_pts[1, k] = pt[1]
        tip_pts[2, k] = pt[2]
    end
    return nothing
end

# Branch-cut-free, axis-safe cylindrical (z, r) projection preserving azimuth.
@inline function _project_zr_preserve_azimuth(
        e1::SVector{3, T}, e2::SVector{3, T}, e3::SVector{3, T},
        origin::SVector{3, T}, x::SVector{3, T}, pt_zr::SVector{2, T},
        axis_tol::T
)::SVector{3, T} where {T <: AbstractFloat}
    d = x - origin
    c1 = dot(d, e1)
    c2 = dot(d, e2)
    r2 = c1 * c1 + c2 * c2
    if r2 <= axis_tol * axis_tol
        return origin + pt_zr[1] * e3
    end
    scale = pt_zr[2] / sqrt(r2)
    return origin + pt_zr[1] * e3 + scale * (c1 * e1 + c2 * e2)
end

"""
    couple_blade_shroud_layer!(blade_cp, cs, ffd2d_cp, degs2d, knots2d, spec; layer_idx, axis_tol) -> nothing

Couple the shroud-side control-point layer `blade_cp[:, :, :, layer_idx]` of a 3D blade
FFD to the deformed tip-clearance curve in cylindrical coordinates while preserving each
control point's azimuth without branch cuts or axis singularities.
"""
function couple_blade_shroud_layer!(
        blade_cp::Array{T, 4}, cs::CylindricalCoordSystem, ffd2d_cp::AbstractArray{T, 3},
        degs2d::NTuple{2, Int}, knots2d::NTuple{2, Vector{T}}, spec::TipClearanceSpec{T};
        layer_idx::Int = size(blade_cp, 4), axis_tol::T = T(1e-12)
) where {T <: AbstractFloat}
    nu_b, nv_b = size(blade_cp, 2), size(blade_cp, 3)
    length(spec.u_samples) == nu_b ||
        throw(ArgumentError("spec.u_samples length must match blade FFD Nu ($nu_b)."))
    origin = SVector{3, T}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, T}(cs.axis))
    @inbounds for i in 1:nu_b
        tip_zr = _shroud_inward_point(
            ffd2d_cp, spec.u_samples[i], spec.v_samples[i], spec.dv_du[i],
            degs2d, knots2d, spec.offsets[i]
        )
        for j in 1:nv_b
            x = SVector{3, T}(
                blade_cp[1, i, j, layer_idx],
                blade_cp[2, i, j, layer_idx],
                blade_cp[3, i, j, layer_idx]
            )
            xn = _project_zr_preserve_azimuth(e1, e2, e3, origin, x, tip_zr, axis_tol)
            blade_cp[1, i, j, layer_idx] = xn[1]
            blade_cp[2, i, j, layer_idx] = xn[2]
            blade_cp[3, i, j, layer_idx] = xn[3]
        end
    end
    return nothing
end

# Shared offline tracker for arbitrary curves embedded in a 2D meridional FFD (u, v) space.
function _build_embedded_curve_tracker(
        ffd2d::BSplineFFD{2, T}, uv_samples::Matrix{T}, degree::Int
) where {T <: AbstractFloat}
    size(uv_samples, 1) == 2 && size(uv_samples, 2) >= 2 ||
        throw(ArgumentError("uv_samples must have shape (2, n_pts) with n_pts >= 2."))
    all(x -> zero(T) <= x <= one(T), uv_samples) ||
        throw(ArgumentError("uv_samples must lie inside [0, 1]^2."))
    n_pts = size(uv_samples, 2)
    q_ref = Matrix{T}(undef, 2, n_pts)
    @inbounds for k in 1:n_pts
        p = eval_bspline_surface(
            ffd2d.control_points, uv_samples[1, k], uv_samples[2, k],
            ffd2d.degrees[1], ffd2d.degrees[2], ffd2d.knots[1], ffd2d.knots[2], Val(2)
        )
        q_ref[1, k], q_ref[2, k] = p[1], p[2]
    end
    p_deg = min(degree, n_pts - 1)
    _, p_deg, curve_knots = fit_cubic_bspline_curve(q_ref; degree = p_deg)
    params = zeros(T, n_pts)
    total = zero(T)
    @inbounds for k in 2:n_pts
        total += hypot(q_ref[1, k] - q_ref[1, k - 1], q_ref[2, k] - q_ref[2, k - 1])
        params[k] = total
    end
    @inbounds params[2:(n_pts - 1)] ./= total
    @inbounds params[n_pts] = one(T)
    mat = zeros(T, n_pts, n_pts)
    N = MVector{_MAX_BSPLINE_DEGREE + 1, T}(undef)
    @inbounds for k in 1:n_pts
        sp = find_span(n_pts, p_deg, params[k], curve_knots)
        basis_funs!(N, sp, params[k], p_deg, curve_knots)
        for j in 0:p_deg
            mat[k, sp - p_deg + j] = N[j + 1]
        end
    end
    interp_t = Matrix{T}(transpose(inv(mat)))
    return (p_deg, curve_knots, interp_t)
end

@inline function _eval_embedded_curve_cps!(
        q_buf::Matrix{T}, cps_buf::Matrix{T}, ffd_cp::Array{T, 3},
        uv_samples::Matrix{T}, degs2d::NTuple{2, Int},
        knots2d::NTuple{2, Vector{T}}, interp_t::Matrix{T}
) where {T <: AbstractFloat}
    n_pts = size(uv_samples, 2)
    @inbounds for k in 1:n_pts
        p = eval_bspline_surface(
            ffd_cp, uv_samples[1, k], uv_samples[2, k],
            degs2d[1], degs2d[2], knots2d[1], knots2d[2], Val(2)
        )
        q_buf[1, k] = p[1]
        q_buf[2, k] = p[2]
    end
    @inbounds for col in 1:n_pts
        sz = zero(T)
        sr = zero(T)
        for row in 1:n_pts
            w = interp_t[row, col]
            sz += q_buf[1, row] * w
            sr += q_buf[2, row] * w
        end
        cps_buf[1, col] = sz
        cps_buf[2, col] = sr
    end
    return nothing
end

@inline function _extract_meridional_edge!(
        cps_buf::Matrix{T}, ffd_cp::Array{T, 3}, side::Symbol
) where {T <: AbstractFloat}
    j_idx = side === :hub ? 1 : size(ffd_cp, 3)
    @inbounds for i in axes(ffd_cp, 2)
        cps_buf[1, i] = ffd_cp[1, i, j_idx]
        cps_buf[2, i] = ffd_cp[2, i, j_idx]
    end
    return nothing
end

@inline function _project_nodes_onto_curve!(
        X::Matrix{T}, cs::CylindricalCoordSystem, node_indices::Vector{Int},
        cps::Matrix{T}, degree::Int, knots::Vector{T}; axis_tol::T = T(1e-12)
) where {T <: AbstractFloat}
    origin = SVector{3, T}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, T}(cs.axis))
    tol2 = axis_tol * axis_tol
    @inbounds for idx in node_indices
        x = SVector{3, T}(X[1, idx], X[2, idx], X[3, idx])
        d = x - origin
        qz = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        on_axis = r2 <= tol2
        qr = on_axis ? zero(T) : sqrt(r2)
        s = project_meridional_param(cps, degree, knots, qz, qr)
        pt = _eval_bspline_curve(Val(2), cps, s, degree, knots)
        if on_axis
            xn = origin + pt[1] * e3
        else
            scale = pt[2] / qr
            xn = origin + pt[1] * e3 + scale * (c1 * e1 + c2 * e2)
        end
        X[1, idx] = xn[1]
        X[2, idx] = xn[2]
        X[3, idx] = xn[3]
    end
    return nothing
end

"""
    EndwallProjectionConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint

Axisymmetric endwall projection constraint projecting 3D surface nodes in cylindrical
`(z, r)` coordinates onto a static `MeridionalCurve{T}`, a body-fitted `:hub`/`shroud`
edge of a 2D meridional `BSplineFFD{2, T}`, or a non-body-fitted embedded curve given by
`uv_samples` (`2 × n_pts` in `[0, 1]^2`), preserving azimuth without branch cuts or axis
singularities.
"""
struct EndwallProjectionConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint
    name::String
    cs::CylindricalCoordSystem
    node_indices::Vector{Int}
    side::Symbol
    degree::Int
    knots::Vector{T}
    static_cps::Matrix{T}
    uv_samples::Matrix{T}
    degs2d::NTuple{2, Int}
    knots2d::NTuple{2, Vector{T}}
    interp_t::Matrix{T}
end

function EndwallProjectionConstraint(
        name::AbstractString, cs::CylindricalCoordSystem, node_indices::Vector{Int},
        curve::MeridionalCurve{T}
) where {T <: AbstractFloat}
    all(>(0), node_indices) ||
        throw(ArgumentError("EndwallProjectionConstraint node_indices must be positive."))
    return EndwallProjectionConstraint{T}(
        String(name), cs, node_indices, :static, curve.degree, copy(curve.knots),
        copy(curve.cps), zeros(T, 2, 0), (0, 0), (T[], T[]), zeros(T, 0, 0)
    )
end

function EndwallProjectionConstraint(
        name::AbstractString, cs::CylindricalCoordSystem, node_indices::Vector{Int},
        ffd2d::BSplineFFD{2, T}; side::Symbol = :hub
) where {T <: AbstractFloat}
    all(>(0), node_indices) ||
        throw(ArgumentError("EndwallProjectionConstraint node_indices must be positive."))
    (side === :hub || side === :shroud) ||
        throw(ArgumentError("side must be :hub or :shroud, got :$side."))
    return EndwallProjectionConstraint{T}(
        String(name), cs, node_indices, side, ffd2d.degrees[1], copy(ffd2d.knots[1]),
        zeros(T, 2, size(ffd2d.control_points, 2)), zeros(T, 2, 0),
        ffd2d.degrees, (copy(ffd2d.knots[1]), copy(ffd2d.knots[2])), zeros(T, 0, 0)
    )
end

function EndwallProjectionConstraint(
        name::AbstractString, cs::CylindricalCoordSystem, node_indices::Vector{Int},
        ffd2d::BSplineFFD{2, T}, uv_samples::Matrix{T}; degree::Int = 3
) where {T <: AbstractFloat}
    all(>(0), node_indices) ||
        throw(ArgumentError("EndwallProjectionConstraint node_indices must be positive."))
    p_deg, curve_knots, interp_t = _build_embedded_curve_tracker(ffd2d, uv_samples, degree)
    return EndwallProjectionConstraint{T}(
        String(name), cs, node_indices, :embedded, p_deg, curve_knots,
        zeros(T, 2, 0), copy(uv_samples), ffd2d.degrees,
        (copy(ffd2d.knots[1]), copy(ffd2d.knots[2])), interp_t
    )
end

"""
    apply_endwall_projection!(X, c) -> nothing
    apply_endwall_projection!(X, c, ffd_cp, cps_buf) -> nothing
    apply_endwall_projection!(X, c, ffd_cp, q_buf, cps_buf) -> nothing

Project selected surface nodes of `X` (`3 × n_nodes`) onto the axisymmetric endwall
curve in `(z, r)` while preserving azimuth (branch-cut-free and axis-safe at `r = 0`).
Use the 4-argument overload for body-fitted `:hub`/`:shroud` edges and the 5-argument
overload for non-body-fitted `:embedded` curves.
"""
function apply_endwall_projection!(
        X::Matrix{T}, c::EndwallProjectionConstraint{T}
) where {T <: AbstractFloat}
    c.side === :static ||
        throw(ArgumentError("Dynamic endwall constraint requires ffd_cp and buffers."))
    _project_nodes_onto_curve!(X, c.cs, c.node_indices, c.static_cps, c.degree, c.knots)
    return nothing
end

function apply_endwall_projection!(
        X::Matrix{T}, c::EndwallProjectionConstraint{T},
        ffd_cp::Array{T, 3}, cps_buf::Matrix{T}
) where {T <: AbstractFloat}
    c.side === :static && return apply_endwall_projection!(X, c)
    c.side === :embedded &&
        throw(ArgumentError("Embedded endwall constraint requires q_buf and cps_buf."))
    _extract_meridional_edge!(cps_buf, ffd_cp, c.side)
    _project_nodes_onto_curve!(X, c.cs, c.node_indices, cps_buf, c.degree, c.knots)
    return nothing
end

function apply_endwall_projection!(
        X::Matrix{T}, c::EndwallProjectionConstraint{T},
        ffd_cp::Array{T, 3}, q_buf::Matrix{T}, cps_buf::Matrix{T}
) where {T <: AbstractFloat}
    c.side === :embedded || return apply_endwall_projection!(X, c, ffd_cp, cps_buf)
    _eval_embedded_curve_cps!(
        q_buf, cps_buf, ffd_cp, c.uv_samples, c.degs2d, c.knots2d, c.interp_t
    )
    _project_nodes_onto_curve!(X, c.cs, c.node_indices, cps_buf, c.degree, c.knots)
    return nothing
end

"""
    MixingPlaneConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint

Axisymmetric mixing-plane generator curve embedded in the parametric `(u, v)` space of
a 2D meridional `BSplineFFD{2, T}`. Stores a precomputed linear interpolation operator
`interp_t` mapping deformed meridional samples onto B-spline control points so
projection onto the tracked mixing-plane curve is zero-allocation and fully
`Enzyme`-differentiable with respect to both node positions and `ffd_cp`.
"""
struct MixingPlaneConstraint{T <: AbstractFloat} <: AbstractBoundaryConstraint
    name::String
    cs::CylindricalCoordSystem
    node_indices::Vector{Int}
    uv_samples::Matrix{T}
    degs2d::NTuple{2, Int}
    knots2d::NTuple{2, Vector{T}}
    degree::Int
    knots::Vector{T}
    interp_t::Matrix{T}
end

function MixingPlaneConstraint(
        name::AbstractString, cs::CylindricalCoordSystem, node_indices::Vector{Int},
        ffd2d::BSplineFFD{2, T}, uv_samples::Matrix{T}; degree::Int = 3
) where {T <: AbstractFloat}
    all(>(0), node_indices) ||
        throw(ArgumentError("MixingPlaneConstraint node_indices must be positive."))
    p_deg, curve_knots, interp_t = _build_embedded_curve_tracker(ffd2d, uv_samples, degree)
    return MixingPlaneConstraint{T}(
        String(name), cs, node_indices, copy(uv_samples),
        ffd2d.degrees, (copy(ffd2d.knots[1]), copy(ffd2d.knots[2])),
        p_deg, curve_knots, interp_t
    )
end

"""
    apply_mixing_plane_projection!(X, c, ffd_cp, q_buf, cps_buf) -> nothing

Evaluate the deformed mixing-plane generator curve from 2D meridional control points
`ffd_cp` (`2 × Nu × Nv`) and orthogonally project selected surface nodes in `X` onto it
in `(z, r)` while preserving azimuth (branch-cut-free and axis-safe). Zero-allocation
and `Enzyme`-differentiable with respect to both `X` and `ffd_cp`.
"""
function apply_mixing_plane_projection!(
        X::Matrix{T}, c::MixingPlaneConstraint{T}, ffd_cp::Array{T, 3},
        q_buf::Matrix{T}, cps_buf::Matrix{T}
) where {T <: AbstractFloat}
    _eval_embedded_curve_cps!(
        q_buf, cps_buf, ffd_cp, c.uv_samples, c.degs2d, c.knots2d, c.interp_t
    )
    _project_nodes_onto_curve!(X, c.cs, c.node_indices, cps_buf, c.degree, c.knots)
    return nothing
end

"""
    apply_variable_stagger!(X_out, X_0, dv, α; endwall = nothing, ffd_cp = nothing, q_buf = nothing, cps_buf = nothing) -> nothing

Apply a rigid-axis stagger rotation (`RigidAxisRotationDV`) to `X_0` into `X_out`:
- Mode A (`endwall === nothing`): pure rigid rotation preserving all pairwise distances.
- Mode B (`endwall !== nothing`): rigid rotation followed by axisymmetric endwall
  projection on endwall-adjacent nodes.
"""
function apply_variable_stagger!(
        X_out::Matrix{T}, X_0::Matrix{T}, dv::RigidAxisRotationDV{T}, α::AbstractVector{T};
        endwall::Union{Nothing, EndwallProjectionConstraint{T}} = nothing,
        ffd_cp::Union{Nothing, Array{T, 3}} = nothing,
        q_buf::Union{Nothing, Matrix{T}} = nothing,
        cps_buf::Union{Nothing, Matrix{T}} = nothing
) where {T <: AbstractFloat}
    copyto!(X_out, X_0)
    apply_design_var!(X_out, dv, α)
    if endwall !== nothing
        if ffd_cp === nothing || cps_buf === nothing
            apply_endwall_projection!(X_out, endwall)
        elseif q_buf === nothing
            apply_endwall_projection!(X_out, endwall, ffd_cp, cps_buf)
        else
            apply_endwall_projection!(X_out, endwall, ffd_cp, q_buf, cps_buf)
        end
    end
    return nothing
end

function _build_deformed_ffd2d(
        ffd2d::BSplineFFD{2, T}, dP_2d::AbstractMatrix{T}
)::BSplineFFD{2, T} where {T <: AbstractFloat}
    nu, nv = n_cp_per_axis(ffd2d)
    nt = nu * nv
    size(dP_2d, 1) == 2 && size(dP_2d, 2) == nt || throw(
        ArgumentError("Expected `dP_2d` with shape (2, $nt), got $(size(dP_2d)).")
    )
    cp_def = Array{T, 3}(undef, 2, nu, nv)
    @inbounds for j in 1:nv, i in 1:nu

        col = (j - 1) * nu + i
        cp_def[1, i, j] = ffd2d.control_points[1, i, j] + dP_2d[1, col]
        cp_def[2, i, j] = ffd2d.control_points[2, i, j] + dP_2d[2, col]
    end
    return BSplineFFD{2, T}(
        ffd2d.name, ffd2d.degrees, ffd2d.knots, cp_def, ffd2d.clamped_faces
    )
end

@inline function _polar_rot_2d(M::SMatrix{2, 2, T, 4})::SMatrix{2, 2, T, 4} where {T}
    α = M[1, 1] + M[2, 2]
    β = M[2, 1] - M[1, 2]
    s = hypot(α, β)
    s <= T(1.0e-15) && return SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
    c = α / s
    sn = β / s
    return SMatrix{2, 2, T, 4}(c, sn, -sn, c)
end

@inline function _polish_boundary_param(
        ffd::BSplineFFD{2, T}, q::SVector{2, T}, xi::SVector{2, T}
)::SVector{2, T} where {T <: AbstractFloat}
    eps_b = T(1.0e-11)
    u_b = xi[1] <= eps_b || xi[1] >= one(T) - eps_b
    v_b = xi[2] <= eps_b || xi[2] >= one(T) - eps_b
    ((v_b && !u_b) || (u_b && !v_b)) || return xi
    ax = v_b ? 1 : 2
    t_val = xi[ax]
    fixed_val = v_b ? (xi[2] <= eps_b ? zero(T) : one(T)) :
                (xi[1] <= eps_b ? zero(T) : one(T))
    # Solve (p(t) - q) · p'(t) = 0 along the boundary curve so closest-point projection is exact.
    @inbounds for _ in 1:8
        xi_c = ax == 1 ? SVector{2, T}(t_val, fixed_val) : SVector{2, T}(fixed_val, t_val)
        p, J = _eval_ffd_val_and_jac(ffd, xi_c)
        tan = SVector{2, T}(J[1, ax], J[2, ax])
        dt_den = dot(tan, tan)
        dt_den <= T(1.0e-24) && break
        r_vec = p - q
        g = dot(r_vec, tan)
        dt = -g / dt_den
        t_next = clamp(t_val + dt, zero(T), one(T))
        abs(t_next - t_val) <= T(1.0e-14) && return ax == 1 ?
               SVector{2, T}(t_next, fixed_val) :
               SVector{2, T}(fixed_val, t_next)
        t_val = t_next
    end
    return ax == 1 ? SVector{2, T}(t_val, fixed_val) : SVector{2, T}(fixed_val, t_val)
end

@inline function _exterior_rot_2d(
        ffd0::BSplineFFD{2, T},
        ffd1::BSplineFFD{2, T},
        xi::SVector{2, T}
)::Tuple{SVector{2, T}, SVector{2, T}, SMatrix{2, 2, T, 4}} where {T <: AbstractFloat}
    p0, J0 = _eval_ffd_val_and_jac(ffd0, xi)
    p1, J1 = _eval_ffd_val_and_jac(ffd1, xi)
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

"""
    eval_meridional_2d_point(ffd2d, dP_2d, cs, x; seed_tree, seed_pts, seed_xis, seed_xi, tol, max_iter) -> SVector{3, T}

Evaluate the smooth ambient 2D meridional diffeomorphism `F_2D(x)` preserving azimuth
`theta`: `(z, r) -> (z, r) + S_def(xi) - S_0(xi)` where `xi = S_0^{-1}(z, r)`.
Returns `x` bit-exactly when `dP_2d` is zero.
"""
function eval_meridional_2d_point(
        ffd2d::BSplineFFD{2, T},
        dP_2d::AbstractMatrix{T},
        cs::CylindricalCoordSystem,
        x::SVector{3, T};
        ffd2d_def::Union{Nothing, BSplineFFD{2, T}} = nothing,
        seed_tree::Union{Nothing, FlatAABBTree{2, T}} = nothing,
        seed_pts::Union{Nothing, Vector{SVector{2, T}}} = nothing,
        seed_xis::Union{Nothing, Vector{SVector{2, T}}} = nothing,
        seed_xi::Union{Nothing, SVector{2, T}} = nothing,
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        axis_tol::T = T(1.0e-12)
)::SVector{3, T} where {T <: AbstractFloat}
    all(iszero, dP_2d) && return x
    def_blk = ffd2d_def === nothing ? _build_deformed_ffd2d(ffd2d, dP_2d) : ffd2d_def
    st, sp, sx = if seed_xi === nothing &&
                    (seed_tree === nothing || seed_pts === nothing || seed_xis === nothing)
        _build_coarse_seed_tree(ffd2d)
    else
        (seed_tree, seed_pts, seed_xis)
    end
    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
    d = x - origin
    z = dot(d, e3)
    c1 = dot(d, e1)
    c2 = dot(d, e2)
    r2 = c1 * c1 + c2 * c2
    on_axis = r2 <= axis_tol * axis_tol
    r = on_axis ? zero(T) : sqrt(r2)
    xi, res = invert_ffd_point(
        ffd2d, SVector{2, T}(z, r);
        seed_tree = st, seed_pts = sp, seed_xis = sx,
        seed_xi = seed_xi, tol = tol, max_iter = max_iter
    )
    if res <= T(max(10.0 * tol, 1.0e-10))
        p1 = _eval_ffd_val(def_blk, xi)
        z_new = p1[1]
        r_new = max(zero(T), p1[2])
    else
        xi = _polish_boundary_param(ffd2d, SVector{2, T}(z, r), xi)
        p0, p1, R = _exterior_rot_2d(ffd2d, def_blk, xi)
        q_new = p1 + R * (SVector{2, T}(z, r) - p0)
        z_new = q_new[1]
        r_new = max(zero(T), q_new[2])
    end
    if on_axis
        return origin + z_new * e3
    end
    return origin + z_new * e3 + (r_new / r) * (c1 * e1 + c2 * e2)
end

"""
    invert_meridional_2d_point(ffd2d, dP_2d, cs, x_world; ffd2d_def, seed_tree, seed_pts, seed_xis, seed_xi, tol, max_iter) -> SVector{3, T}

Invert the ambient 2D meridional diffeomorphism `F_2D` to recover the reference-frame
3D point `x_ref` satisfying `F_2D(x_ref) == x_world` while preserving azimuth `theta`.
Returns `x_world` bit-exactly when `dP_2d` is zero.
"""
function invert_meridional_2d_point(
        ffd2d::BSplineFFD{2, T},
        dP_2d::AbstractMatrix{T},
        cs::CylindricalCoordSystem,
        x_world::SVector{3, T};
        ffd2d_def::Union{Nothing, BSplineFFD{2, T}} = nothing,
        seed_tree::Union{Nothing, FlatAABBTree{2, T}} = nothing,
        seed_pts::Union{Nothing, Vector{SVector{2, T}}} = nothing,
        seed_xis::Union{Nothing, Vector{SVector{2, T}}} = nothing,
        seed_xi::Union{Nothing, SVector{2, T}} = nothing,
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        axis_tol::T = T(1.0e-12)
)::SVector{3, T} where {T <: AbstractFloat}
    all(iszero, dP_2d) && return x_world
    def_blk = ffd2d_def === nothing ? _build_deformed_ffd2d(ffd2d, dP_2d) : ffd2d_def
    st, sp, sx = if seed_xi === nothing &&
                    (seed_tree === nothing || seed_pts === nothing || seed_xis === nothing)
        _build_coarse_seed_tree(def_blk)
    else
        (seed_tree, seed_pts, seed_xis)
    end
    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
    d = x_world - origin
    zt = dot(d, e3)
    c1 = dot(d, e1)
    c2 = dot(d, e2)
    r2 = c1 * c1 + c2 * c2
    on_axis = r2 <= axis_tol * axis_tol
    rt = on_axis ? zero(T) : sqrt(r2)
    xi, res = invert_ffd_point(
        def_blk, SVector{2, T}(zt, rt);
        seed_tree = st, seed_pts = sp, seed_xis = sx,
        seed_xi = seed_xi, tol = tol, max_iter = max_iter
    )
    if res <= T(max(10.0 * tol, 1.0e-10))
        p0 = _eval_ffd_val(ffd2d, xi)
        z_ref = p0[1]
        r_ref = max(zero(T), p0[2])
    else
        # Exact boundary-normal polar-rotation exterior inverse with fixed-point polish
        # so curved exterior boundaries satisfy F_2D(F_2D^-1(q_w)) == q_w to `tol`.
        q_target = SVector{2, T}(zt, rt)
        xi = _polish_boundary_param(def_blk, q_target, xi)
        p0, p1, R = _exterior_rot_2d(ffd2d, def_blk, xi)
        q_ref = p0 + R' * (q_target - p1)
        st_ref, sp_ref, sx_ref = _build_coarse_seed_tree(ffd2d)
        xi_ref = xi
        t_tol = T(tol)
        ext_tol = T(max(10.0 * tol, 1.0e-10))
        for _ in 1:12
            xi_r, res_r = invert_ffd_point(
                ffd2d, q_ref;
                seed_tree = st_ref, seed_pts = sp_ref, seed_xis = sx_ref,
                seed_xi = xi_ref, tol = t_tol, max_iter = max_iter
            )
            if res_r <= ext_tol
                xi_ref = xi_r
                q_fwd = _eval_ffd_val(def_blk, xi_r)
                R_cur = R
            else
                xi_r = _polish_boundary_param(ffd2d, q_ref, xi_r)
                xi_ref = xi_r
                p0_r, p1_r, R_cur = _exterior_rot_2d(ffd2d, def_blk, xi_r)
                q_fwd = p1_r + R_cur * (q_ref - p0_r)
            end
            err = q_target - q_fwd
            norm(err) <= t_tol && break
            q_ref = q_ref + R_cur' * err
        end
        z_ref = q_ref[1]
        r_ref = max(zero(T), q_ref[2])
    end
    if on_axis
        return origin + z_ref * e3
    end
    return origin + z_ref * e3 + (r_ref / rt) * (c1 * e1 + c2 * e2)
end

"""
    apply_meridional_2d_map!(X, ffd2d, dP_2d, cs; base_emb=nothing, is_baseline=false, threaded=true, tol=1e-12, max_iter=50) -> nothing

Push forward all 3D vertices of `X` (`3 × N`) through the smooth ambient 2D meridional
diffeomorphism `F_2D` induced by `dP_2d` (`2 × n_cp_2d`) while preserving azimuth `theta`.
Uses a fast sparse embedding evaluation when `is_baseline && base_emb !== nothing`, and a
warm-started threaded 2D Newton inversion otherwise. Returns immediately when `dP_2d` is
all zero.
"""
function apply_meridional_2d_map!(
        X::AbstractMatrix{T},
        ffd2d::BSplineFFD{2, T},
        dP_2d::AbstractMatrix{T},
        cs::CylindricalCoordSystem;
        base_emb::Union{Nothing, FFDBlockEmbedding{2, T}} = nothing,
        is_baseline::Bool = false,
        threaded::Bool = true,
        tol::Real = 1.0e-12,
        max_iter::Int = 50,
        axis_tol::T = T(1.0e-12)
) where {T <: AbstractFloat}
    size(X, 1) == 3 ||
        throw(ArgumentError("Expected `X` with 3 rows, got $(size(X, 1))."))
    all(iszero, dP_2d) && return nothing
    n_pts = size(X, 2)
    n_pts == 0 && return nothing
    origin = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
    e2 = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
    e3 = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
    tol2 = axis_tol * axis_tol

    ext_tol = T(max(10.0 * tol, 1.0e-10))
    if is_baseline && base_emb !== nothing && size(base_emb.weights, 2) == n_pts
        def_blk = _build_deformed_ffd2d(ffd2d, dP_2d)
        d2d = zeros(T, 2, n_pts)
        eval_ffd_displacement!(d2d, dP_2d, base_emb)
        has_params = size(base_emb.params, 2) == n_pts
        @inbounds for j in 1:n_pts
            x = SVector{3, T}(X[1, j], X[2, j], X[3, j])
            d = x - origin
            z = dot(d, e3)
            c1 = dot(d, e1)
            c2 = dot(d, e2)
            r2 = c1 * c1 + c2 * c2
            on_axis = r2 <= tol2
            r0 = r2 > zero(T) ? sqrt(r2) : zero(T)
            if has_params
                xi0 = SVector{2, T}(base_emb.params[1, j], base_emb.params[2, j])
                p0_chk = _eval_ffd_val(ffd2d, xi0)
                if norm(SVector{2, T}(z, r0) - p0_chk) > ext_tol
                    xi = _polish_boundary_param(ffd2d, SVector{2, T}(z, r0), xi0)
                    p0, p1, R = _exterior_rot_2d(ffd2d, def_blk, xi)
                    q_new = p1 + R * (SVector{2, T}(z, r0) - p0)
                    z_new = q_new[1]
                    r_new = max(zero(T), q_new[2])
                    xn = on_axis ? (origin + z_new * e3) :
                         (origin + z_new * e3 + (r_new / r0) * (c1 * e1 + c2 * e2))
                    X[1, j] = xn[1]
                    X[2, j] = xn[2]
                    X[3, j] = xn[3]
                    continue
                end
            end
            dr_safe = max(-r0, d2d[2, j])
            r_shift = r0 > axis_tol ? (dr_safe / r0) * (c1 * e1 + c2 * e2) :
                      zero(SVector{3, T})
            xn = x + d2d[1, j] * e3 + r_shift
            X[1, j] = xn[1]
            X[2, j] = xn[2]
            X[3, j] = xn[3]
        end
        return nothing
    end

    def_blk = _build_deformed_ffd2d(ffd2d, dP_2d)
    use_warm = base_emb !== nothing && size(base_emb.params, 2) == n_pts
    seed_tree, seed_pts, seed_xis = use_warm ? (nothing, nothing, nothing) :
                                    _build_coarse_seed_tree(ffd2d)
    t_tol = T(tol)
    if threaded && Threads.nthreads() > 1 && n_pts >= 64
        Threads.@threads :static for j in 1:n_pts
            @inbounds begin
                x = SVector{3, T}(X[1, j], X[2, j], X[3, j])
                d = x - origin
                z = dot(d, e3)
                c1 = dot(d, e1)
                c2 = dot(d, e2)
                r2 = c1 * c1 + c2 * c2
                on_axis = r2 <= tol2
                r = on_axis ? zero(T) : sqrt(r2)
                sxi = use_warm ?
                      SVector{2, T}(base_emb.params[1, j], base_emb.params[2, j]) : nothing
                xi, res = invert_ffd_point(
                    ffd2d, SVector{2, T}(z, r);
                    seed_tree = seed_tree, seed_pts = seed_pts, seed_xis = seed_xis,
                    seed_xi = sxi, tol = t_tol, max_iter = max_iter
                )
                if res <= ext_tol
                    p1 = _eval_ffd_val(def_blk, xi)
                    z_new = p1[1]
                    r_new = max(zero(T), p1[2])
                else
                    xi = _polish_boundary_param(ffd2d, SVector{2, T}(z, r), xi)
                    p0, p1, R = _exterior_rot_2d(ffd2d, def_blk, xi)
                    q_new = p1 + R * (SVector{2, T}(z, r) - p0)
                    z_new = q_new[1]
                    r_new = max(zero(T), q_new[2])
                end
                xn = on_axis ? (origin + z_new * e3) :
                     (origin + z_new * e3 + (r_new / r) * (c1 * e1 + c2 * e2))
                X[1, j] = xn[1]
                X[2, j] = xn[2]
                X[3, j] = xn[3]
            end
        end
    else
        @inbounds for j in 1:n_pts
            x = SVector{3, T}(X[1, j], X[2, j], X[3, j])
            d = x - origin
            z = dot(d, e3)
            c1 = dot(d, e1)
            c2 = dot(d, e2)
            r2 = c1 * c1 + c2 * c2
            on_axis = r2 <= tol2
            r = on_axis ? zero(T) : sqrt(r2)
            sxi = use_warm ? SVector{2, T}(base_emb.params[1, j], base_emb.params[2, j]) :
                  nothing
            xi, res = invert_ffd_point(
                ffd2d, SVector{2, T}(z, r);
                seed_tree = seed_tree, seed_pts = seed_pts, seed_xis = seed_xis,
                seed_xi = sxi, tol = t_tol, max_iter = max_iter
            )
            if res <= ext_tol
                p1 = _eval_ffd_val(def_blk, xi)
                z_new = p1[1]
                r_new = max(zero(T), p1[2])
            else
                xi = _polish_boundary_param(ffd2d, SVector{2, T}(z, r), xi)
                p0, p1, R = _exterior_rot_2d(ffd2d, def_blk, xi)
                q_new = p1 + R * (SVector{2, T}(z, r) - p0)
                z_new = q_new[1]
                r_new = max(zero(T), q_new[2])
            end
            xn = on_axis ? (origin + z_new * e3) :
                 (origin + z_new * e3 + (r_new / r) * (c1 * e1 + c2 * e2))
            X[1, j] = xn[1]
            X[2, j] = xn[2]
            X[3, j] = xn[3]
        end
    end
    return nothing
end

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
