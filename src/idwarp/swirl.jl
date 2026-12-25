"""
    SwirlField{T <: AbstractFloat}

Smooth, volume-preserving (`det J == 1`) axisymmetric circumferential swirl field
`Δθ(z, r)` built from a blade's reference and deformed surface coordinates using a
Gaussian kernel in meridional `(z, r)` coordinates.

When enabled (`swirl_preconditioning = true`) on rotational-periodic turbomachinery
zones, removing `Δθ(z, r)` before endwall sliding and volume deformation allows periodic
passages to rotate smoothly with large tangential blade sweep, leaving only the small
relative shape residual for inverse-distance interpolation.
"""
struct SwirlField{T <: AbstractFloat}
    origin::SVector{3, T}
    e1::SVector{3, T}
    e2::SVector{3, T}
    e3::SVector{3, T}
    z_src::Vector{T}
    r_src::Vector{T}
    dtheta_src::Vector{T}
    inv_hz2::T
    inv_hr2::T
    z_min::T
    z_max::T
    r_min::T
    r_max::T
    inv_Ldec2::T
end

function _nyquist_radial_bandwidth(
        X_ref::AbstractMatrix{T},
        src_indices::AbstractVector{Int},
        origin::SVector{3, T},
        e1::SVector{3, T},
        e2::SVector{3, T},
        e3::SVector{3, T};
        n_slabs::Int = 20
)::T where {T <: AbstractFloat}
    n_src = length(src_indices)
    n_src < 2 && return T(1.0e-4)
    z_vals = Vector{T}(undef, n_src)
    r_vals = Vector{T}(undef, n_src)
    z_min = T(Inf)
    z_max = T(-Inf)
    r_min = T(Inf)
    r_max = T(-Inf)
    @inbounds for (k, si) in enumerate(src_indices)
        x0 = SVector{3, T}(X_ref[1, si], X_ref[2, si], X_ref[3, si]) - origin
        z0 = dot(x0, e3)
        c10 = dot(x0, e1)
        c20 = dot(x0, e2)
        r20 = c10 * c10 + c20 * c20
        r0 = r20 > zero(T) ? sqrt(r20) : zero(T)
        z_vals[k] = z0
        r_vals[k] = r0
        z0 < z_min && (z_min = z0)
        z0 > z_max && (z_max = z0)
        r0 < r_min && (r_min = r0)
        r0 > r_max && (r_max = r0)
    end
    z_span = max(z_max - z_min, zero(T))
    r_span = max(r_max - r_min, zero(T))
    base_hr = max(T(0.025) * r_span, T(1.0e-4))
    r_span <= zero(T) && return base_hr
    max_hr = max(T(0.35) * r_span, base_hr)
    # Bin source radii into thin axial slabs so sloped blades keep true radial layer gaps
    slabs = [T[] for _ in 1:n_slabs]
    inv_z = z_span > zero(T) ? T(n_slabs) / z_span : zero(T)
    @inbounds for k in 1:n_src
        s_idx = z_span > zero(T) ?
                clamp(floor(Int, (z_vals[k] - z_min) * inv_z) + 1, 1, n_slabs) : 1
        push!(slabs[s_idx], r_vals[k])
    end
    dr_eff = zero(T)
    for slab in slabs
        length(slab) >= 2 || continue
        sort!(slab)
        @inbounds for i in 1:(length(slab) - 1)
            gap = slab[i + 1] - slab[i]
            gap > dr_eff && (dr_eff = gap)
        end
    end
    return clamp(max(base_hr, T(1.5) * dr_eff), base_hr, max_hr)
end

"""
    build_swirl_field(X_ref, X_def, src_indices, cs; hz = nothing, hr = nothing, L_decay = nothing, anchor_indices = Int[]) -> SwirlField

Construct a [`SwirlField`](@ref) from baseline coordinates `X_ref` and deformed
coordinates `X_def` over moving blade surface indices `src_indices` in cylindrical
coordinate system `cs`.

Optional `anchor_indices` append stationary (`Δθ = 0`) samples to pin non-axisymmetric
fixed boundaries. When bandwidths `hz` or `hr` are omitted, `hz` scales to ~2.5% of the
blade axial extent, while `hr` uses ~2.5% of the radial extent raised by an axial-slab
Nyquist floor (`1.5 ×` max intra-slab radial gap across 20 thin axial slabs on `X_ref`,
capped at 35% of the radial extent) to suppress kernel ripple on coarse blades. Outside
the blade `(z, r)` bounding box, the field decays smoothly with Gaussian envelope length
`L_decay` (default ~80% of the larger meridional span), avoiding numerical underflow
cliffs in upstream/downstream ducts.
"""
function build_swirl_field(
        X_ref::AbstractMatrix{T},
        X_def::AbstractMatrix{Te},
        src_indices::AbstractVector{Int},
        cs::CylindricalCoordSystem;
        hz::Union{Nothing, Real} = nothing,
        hr::Union{Nothing, Real} = nothing,
        L_decay::Union{Nothing, Real} = nothing,
        anchor_indices::AbstractVector{Int} = Int[]
)::SwirlField{Te} where {T <: AbstractFloat, Te}
    origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
    e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
    e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))

    n_src = length(src_indices)
    n_anc = length(anchor_indices)
    n_tot = n_src + n_anc
    z_src = Vector{Te}(undef, n_tot)
    r_src = Vector{Te}(undef, n_tot)
    dtheta_src = zeros(Te, n_tot)

    tol2 = Te(1.0e-24)
    z_min = Te(Inf)
    z_max = Te(-Inf)
    r_min = Te(Inf)
    r_max = Te(-Inf)

    @inbounds for (k, si) in enumerate(src_indices)
        x0 = SVector{3, Te}(Te(X_ref[1, si]), Te(X_ref[2, si]), Te(X_ref[3, si])) - origin
        x1 = SVector{3, Te}(X_def[1, si], X_def[2, si], X_def[3, si]) - origin
        z0 = dot(x0, e3)
        c10 = dot(x0, e1)
        c20 = dot(x0, e2)
        r20 = c10 * c10 + c20 * c20
        r0 = r20 > zero(Te) ? sqrt(r20) : zero(Te)
        z_src[k] = z0
        r_src[k] = r0
        z0 < z_min && (z_min = z0)
        z0 > z_max && (z_max = z0)
        r0 < r_min && (r_min = r0)
        r0 > r_max && (r_max = r0)

        c11 = dot(x1, e1)
        c21 = dot(x1, e2)
        r21 = c11 * c11 + c21 * c21
        if r20 > tol2 && r21 > tol2
            t0 = atan(c20, c10)
            t1 = atan(c21, c11)
            dt = t1 - t0
            dtheta_src[k] = atan(sin(dt), cos(dt))
        end
    end

    @inbounds for (m, si) in enumerate(anchor_indices)
        k = n_src + m
        x0 = SVector{3, Te}(Te(X_ref[1, si]), Te(X_ref[2, si]), Te(X_ref[3, si])) - origin
        z0 = dot(x0, e3)
        c10 = dot(x0, e1)
        c20 = dot(x0, e2)
        r20 = c10 * c10 + c20 * c20
        z_src[k] = z0
        r_src[k] = r20 > zero(Te) ? sqrt(r20) : zero(Te)
        dtheta_src[k] = zero(Te)
    end

    z_min_s = n_src > 0 ? z_min : zero(Te)
    z_max_s = n_src > 0 ? z_max : zero(Te)
    r_min_s = n_src > 0 ? r_min : zero(Te)
    r_max_s = n_src > 0 ? r_max : zero(Te)
    z_span = max(z_max_s - z_min_s, zero(Te))
    r_span = max(r_max_s - r_min_s, zero(Te))
    hz_val = hz === nothing ? max(Te(0.025) * z_span, Te(1.0e-4)) :
             max(Te(hz), Te(1.0e-12))
    hr_val = if hr === nothing
        origin_ref = SVector{3, T}(T(cs.origin[1]), T(cs.origin[2]), T(cs.origin[3]))
        e1_ref = SVector{3, T}(T(e1f[1]), T(e1f[2]), T(e1f[3]))
        e2_ref = SVector{3, T}(T(e2f[1]), T(e2f[2]), T(e2f[3]))
        e3_ref = SVector{3, T}(T(e3f[1]), T(e3f[2]), T(e3f[3]))
        Te(_nyquist_radial_bandwidth(
            X_ref, src_indices, origin_ref, e1_ref, e2_ref, e3_ref
        ))
    else
        max(Te(hr), Te(1.0e-12))
    end
    L_dec = L_decay === nothing ? max(Te(0.8) * max(z_span, r_span), Te(1.0e-3)) :
            Te(L_decay)
    inv_Ldec2 = isfinite(L_dec) && L_dec > zero(Te) ? inv(L_dec * L_dec) : zero(Te)

    return SwirlField{Te}(
        origin, e1, e2, e3, z_src, r_src, dtheta_src,
        inv(hz_val * hz_val), inv(hr_val * hr_val),
        z_min_s, z_max_s, r_min_s, r_max_s, inv_Ldec2
    )
end

"""
    eval_swirl_dtheta(sf::SwirlField{Te}, qz::Te, qr::Te) -> Te

Evaluate the smooth, log-sum-exp stabilized Gaussian-averaged circumferential swirl angle
`Δθ(qz, qr)` (radians) at meridional point `(qz, qr)`, multiplied by a `C¹` exterior decay
envelope outside the blade `(z, r)` bounding box. Decays smoothly toward `0` far from the
blade sources without underflow cliffs.
"""
@inline function eval_swirl_dtheta(
        sf::SwirlField{Te}, qz::Te, qr::Te
)::Te where {Te}
    isempty(sf.z_src) && return zero(Te)
    half = Te(0.5)
    inv_hz2 = sf.inv_hz2
    inv_hr2 = sf.inv_hr2
    max_arg = -Te(Inf)
    @inbounds for k in eachindex(sf.z_src)
        dz = qz - sf.z_src[k]
        dr = qr - sf.r_src[k]
        arg = -half * (dz * dz * inv_hz2 + dr * dr * inv_hr2)
        arg > max_arg && (max_arg = arg)
    end
    num = zero(Te)
    den = zero(Te)
    @inbounds for k in eachindex(sf.z_src)
        dz = qz - sf.z_src[k]
        dr = qr - sf.r_src[k]
        w = exp(-half * (dz * dz * inv_hz2 + dr * dr * inv_hr2) - max_arg)
        num += w * sf.dtheta_src[k]
        den += w
    end
    val = num / den
    if sf.inv_Ldec2 > zero(Te)
        dz_out = max(zero(Te), max(sf.z_min - qz, qz - sf.z_max))
        dr_out = max(zero(Te), max(sf.r_min - qr, qr - sf.r_max))
        val *= exp(-half * (dz_out * dz_out + dr_out * dr_out) * sf.inv_Ldec2)
    end
    return val
end

"""
    apply_swirl_transform!(X, sf::SwirlField; sign = 1, node_indices = nothing) -> nothing

Rotate vertices in `X` around the cylindrical axis of `sf` by `sign * eval_swirl_dtheta(sf, z, r)`,
preserving `(z, r)` coordinates and cell volumes identically. Pass `sign = -1` to remove
mean swirl before volume deformation and `sign = +1` to restore it afterward.
"""
function apply_swirl_transform!(
        X::AbstractMatrix{Te},
        sf::SwirlField{Te};
        sign::Te = one(Te),
        node_indices::Union{Nothing, AbstractVector{Int}} = nothing
) where {Te}
    isempty(sf.z_src) && return nothing
    origin = sf.origin
    e1 = sf.e1
    e2 = sf.e2
    e3 = sf.e3
    tol2 = Te(1.0e-24)
    inds = node_indices === nothing ? axes(X, 2) : node_indices
    @inbounds for j in inds
        x = SVector{3, Te}(X[1, j], X[2, j], X[3, j])
        d = x - origin
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r2 <= tol2 && continue
        qz = dot(d, e3)
        qr = sqrt(r2)
        ang = sign * eval_swirl_dtheta(sf, qz, qr)
        ca = cos(ang)
        sa = sin(ang)
        nc1 = c1 * ca - c2 * sa
        nc2 = c1 * sa + c2 * ca
        xn = origin + qz * e3 + nc1 * e1 + nc2 * e2
        X[1, j] = xn[1]
        X[2, j] = xn[2]
        X[3, j] = xn[3]
    end
    return nothing
end

# Branch-free AD-safe helpers keeping `sf_tmpl` (built once on `Const X_ref`) inactive
# while only `dtheta_src::Vector{T}` and coordinate matrices carry Enzyme shadows.
function _compute_swirl_dtheta!(
        dtheta_src::Vector{Te},
        X_ref::AbstractMatrix{T},
        X_def::AbstractMatrix{Te},
        src_indices::AbstractVector{Int},
        sf_tmpl::SwirlField{T}
)::Nothing where {T <: AbstractFloat, Te}
    origin = SVector{3, Te}(
        Te(sf_tmpl.origin[1]), Te(sf_tmpl.origin[2]), Te(sf_tmpl.origin[3])
    )
    e1 = SVector{3, Te}(Te(sf_tmpl.e1[1]), Te(sf_tmpl.e1[2]), Te(sf_tmpl.e1[3]))
    e2 = SVector{3, Te}(Te(sf_tmpl.e2[1]), Te(sf_tmpl.e2[2]), Te(sf_tmpl.e2[3]))
    tol2 = Te(1.0e-24)
    n_src = length(src_indices)
    fill!(dtheta_src, zero(Te))
    @inbounds for k in 1:n_src
        si = src_indices[k]
        x0 = SVector{3, Te}(Te(X_ref[1, si]), Te(X_ref[2, si]), Te(X_ref[3, si])) - origin
        x1 = SVector{3, Te}(X_def[1, si], X_def[2, si], X_def[3, si]) - origin
        c10 = dot(x0, e1)
        c20 = dot(x0, e2)
        c11 = dot(x1, e1)
        c21 = dot(x1, e2)
        r20 = c10 * c10 + c20 * c20
        r21 = c11 * c11 + c21 * c21
        if r20 > tol2 && r21 > tol2
            t0 = atan(c20, c10)
            t1 = atan(c21, c11)
            dt = t1 - t0
            dtheta_src[k] = atan(sin(dt), cos(dt))
        end
    end
    return nothing
end

@inline function _eval_swirl_dtheta_vec(
        sf_tmpl::SwirlField{T},
        dtheta_src::Vector{Te},
        qz::Te,
        qr::Te
)::Te where {T <: AbstractFloat, Te}
    isempty(sf_tmpl.z_src) && return zero(Te)
    half = Te(0.5)
    inv_hz2 = Te(sf_tmpl.inv_hz2)
    inv_hr2 = Te(sf_tmpl.inv_hr2)
    max_arg = -Te(Inf)
    @inbounds for k in eachindex(sf_tmpl.z_src)
        dz = qz - Te(sf_tmpl.z_src[k])
        dr = qr - Te(sf_tmpl.r_src[k])
        arg = -half * (dz * dz * inv_hz2 + dr * dr * inv_hr2)
        arg > max_arg && (max_arg = arg)
    end
    num = zero(Te)
    den = zero(Te)
    @inbounds for k in eachindex(sf_tmpl.z_src)
        dz = qz - Te(sf_tmpl.z_src[k])
        dr = qr - Te(sf_tmpl.r_src[k])
        w = exp(-half * (dz * dz * inv_hz2 + dr * dr * inv_hr2) - max_arg)
        num += w * dtheta_src[k]
        den += w
    end
    val = num / den
    if sf_tmpl.inv_Ldec2 > zero(T)
        dz_out = max(zero(Te), max(Te(sf_tmpl.z_min) - qz, qz - Te(sf_tmpl.z_max)))
        dr_out = max(zero(Te), max(Te(sf_tmpl.r_min) - qr, qr - Te(sf_tmpl.r_max)))
        val *= exp(-half * (dz_out * dz_out + dr_out * dr_out) * Te(sf_tmpl.inv_Ldec2))
    end
    return val
end

function _apply_swirl_dtheta!(
        X::AbstractMatrix{Te},
        sf_tmpl::SwirlField{T},
        dtheta_src::Vector{Te};
        sign::Te = one(Te),
        node_indices::Union{Nothing, AbstractVector{Int}} = nothing
)::Nothing where {T <: AbstractFloat, Te}
    isempty(sf_tmpl.z_src) && return nothing
    origin = SVector{3, Te}(
        Te(sf_tmpl.origin[1]), Te(sf_tmpl.origin[2]), Te(sf_tmpl.origin[3])
    )
    e1 = SVector{3, Te}(Te(sf_tmpl.e1[1]), Te(sf_tmpl.e1[2]), Te(sf_tmpl.e1[3]))
    e2 = SVector{3, Te}(Te(sf_tmpl.e2[1]), Te(sf_tmpl.e2[2]), Te(sf_tmpl.e2[3]))
    e3 = SVector{3, Te}(Te(sf_tmpl.e3[1]), Te(sf_tmpl.e3[2]), Te(sf_tmpl.e3[3]))
    tol2 = Te(1.0e-24)
    inds = node_indices === nothing ? axes(X, 2) : node_indices
    @inbounds for j in inds
        x = SVector{3, Te}(X[1, j], X[2, j], X[3, j])
        d = x - origin
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r2 <= tol2 && continue
        qz = dot(d, e3)
        qr = sqrt(r2)
        ang = sign * _eval_swirl_dtheta_vec(sf_tmpl, dtheta_src, qz, qr)
        ca = cos(ang)
        sa = sin(ang)
        nc1 = c1 * ca - c2 * sa
        nc2 = c1 * sa + c2 * ca
        xn = origin + qz * e3 + nc1 * e1 + nc2 * e2
        X[1, j] = xn[1]
        X[2, j] = xn[2]
        X[3, j] = xn[3]
    end
    return nothing
end

@inline function _apply_swirl_dtheta_pos!(
        X::AbstractMatrix{Te},
        sf_tmpl::SwirlField{T},
        dtheta_src::Vector{Te}
)::Nothing where {T <: AbstractFloat, Te}
    return _apply_swirl_dtheta!(X, sf_tmpl, dtheta_src; sign = one(Te))
end
