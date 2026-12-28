# Pure-metric duct conformal circumferential phase transport.
#
# Stores offline baseline periodic-cut span traces (meridional step / radius
# ratio dxi0 and baseline azimuthal increment dp0) together with a pre-baked
# per-vertex linear span embedding and smoothstep axial weight.
#
# At evaluation time, only the deformed 2D meridional geometry (zA, rA) enters
# the integral, keeping the phase shift completely decoupled from the 3D blade
# swirl field psi so upstream and downstream ducts remain free of S-bends.

struct _PhaseTrace{T <: AbstractFloat}
    verts::Vector{Int}
    dxi0::Vector{T}
    dp0::Vector{T}
    offset::Int
end

struct _PhaseEmbedding{T <: AbstractFloat}
    idx::Int
    a::T
    b::T
end

struct _DuctPhaseTransport{T <: AbstractFloat}
    traces::Vector{_PhaseTrace{T}}
    total_len::Int
    emb::Vector{_PhaseEmbedding{T}}
end

@inline function _empty_duct_phase_transport(::Type{T})::_DuctPhaseTransport{T} where {T}
    return _DuctPhaseTransport{T}(_PhaseTrace{T}[], 0, _PhaseEmbedding{T}[])
end

function _build_duct_phase_transport(
        zone::UnstructuredZone,
        n_blades::Int,
        periodic_patch_names::AbstractVector{<:AbstractString},
        io_set::AbstractSet{Int},
        blade_verts::AbstractVector{Int},
        u0::Vector{T},
        h0::Vector{T},
        X_vol0::AbstractMatrix{T},
        origin::SVector{3, T},
        e1::SVector{3, T},
        e2::SVector{3, T},
        e3::SVector{3, T}
)::_DuctPhaseTransport{T} where {T <: AbstractFloat}
    (n_blades <= 1 || isempty(periodic_patch_names) || isempty(io_set) ||
     isempty(blade_verts)) && return _empty_duct_phase_transport(T)

    per_candidates = sort(String[pn
                                 for pn in periodic_patch_names if haskey(zone.patches, pn)])
    isempty(per_candidates) && return _empty_duct_phase_transport(T)

    per_v = Set{Int}(zone.patches[per_candidates[1]].face_nodes)
    u_b_min = minimum(u0[v] for v in blade_verts)
    u_b_max = maximum(u0[v] for v in blade_verts)
    in_raw = Int[v for v in io_set if (v in per_v) && u0[v] < u_b_min - T(1.0e-4)]
    out_raw = Int[v for v in io_set if (v in per_v) && u0[v] > u_b_max + T(1.0e-4)]

    nv = length(u0)
    traces = _PhaseTrace{T}[]
    emb = fill(_PhaseEmbedding{T}(0, zero(T), zero(T)), nv)
    total_len = 0

    # Unified signed duct coordinate tu = (u0[v] - u_b) / (u_mp - u_b) handles
    # both upstream and downstream blade-free ducts with zero boundary branches.
    candidates = (
        (in_raw, u_b_min, isempty(in_raw) ? u_b_min : minimum(u0[v] for v in in_raw)),
        (out_raw, u_b_max, isempty(out_raw) ? u_b_max : maximum(u0[v] for v in out_raw))
    )

    for (raw_verts, u_b, u_mp) in candidates
        length(raw_verts) < 2 && continue
        denom = u_mp - u_b
        abs(denom) > T(1.0e-12) || continue

        ord = sort(raw_verts; by = v -> h0[v])
        verts = Int[ord[1]]
        @inbounds for i in 2:length(ord)
            v = ord[i]
            h0[v] - h0[verts[end]] > T(1.0e-6) && push!(verts, v)
        end
        m = length(verts)
        m < 2 && continue

        hs = Vector{T}(undef, m)
        z0 = Vector{T}(undef, m)
        r0 = Vector{T}(undef, m)
        p0 = Vector{T}(undef, m)
        @inbounds for k in 1:m
            v = verts[k]
            hs[k] = h0[v]
            d = SVector{3, T}(X_vol0[1, v], X_vol0[2, v], X_vol0[3, v]) - origin
            z0[k] = dot(d, e3)
            c1 = dot(d, e1)
            c2 = dot(d, e2)
            r0[k] = hypot(c1, c2)
            th0 = atan(c2, c1)
            p0[k] = k == 1 ? th0 : (p0[k - 1] + rem2pi(th0 - p0[k - 1], RoundNearest))
        end

        dxi0 = Vector{T}(undef, m - 1)
        dp0 = Vector{T}(undef, m - 1)
        @inbounds for k in 1:(m - 1)
            ds0 = hypot(z0[k + 1] - z0[k], r0[k + 1] - r0[k])
            rm0 = max(T(0.5) * (r0[k] + r0[k + 1]), T(1.0e-12))
            dxi0[k] = ds0 / rm0
            dp0[k] = p0[k + 1] - p0[k]
        end

        offset = total_len
        push!(traces, _PhaseTrace{T}(verts, dxi0, dp0, offset))
        total_len += m

        inv_denom = one(T) / denom
        @inbounds for v in 1:nv
            tu = (u0[v] - u_b) * inv_denom
            tu > zero(T) || continue
            tc = min(tu, one(T))
            wv = tc * tc * (T(3) - T(2) * tc)
            hv = h0[v]
            ii = clamp(searchsortedlast(hs, hv), 1, m - 1)
            th = clamp((hv - hs[ii]) / max(hs[ii + 1] - hs[ii], T(1.0e-12)), zero(T), one(T))
            emb[v] = _PhaseEmbedding{T}(offset + ii, wv * (one(T) - th), wv * th)
        end
    end

    isempty(traces) && return _empty_duct_phase_transport(T)
    return _DuctPhaseTransport{T}(traces, total_len, emb)
end

# Evaluate the pure-metric conformal phase correction along each stored duct
# trace. Duck-typed over `plan` so this file can be included before FlowpathPlan.
function _eval_duct_phase_transport(
        pt::_DuctPhaseTransport{T},
        plan,
        cp_def_2d::Array{T, 3},
        has_2d_def::Bool
)::Vector{T} where {T <: AbstractFloat}
    (!has_2d_def || isempty(pt.traces)) && return Vector{T}(undef, 0)
    phase = Vector{T}(undef, pt.total_len)
    for tr in pt.traces
        m = length(tr.verts)
        off = tr.offset
        z_prev, r_prev = _flowpath_meridional_2d(plan, cp_def_2d, tr.verts[1], has_2d_def)
        delta_star = zero(T)
        p_prev = zero(T)
        @inbounds phase[off + 1] = zero(T)
        ds_sum = zero(T)
        p_sum = zero(T)
        @inbounds for k in 1:(m - 1)
            zk, rk = _flowpath_meridional_2d(plan, cp_def_2d, tr.verts[k + 1], has_2d_def)
            dz = zk - z_prev
            dr = rk - r_prev
            ds_k = sqrt(dz * dz + dr * dr + T(1.0e-30))
            rmA = max(T(0.5) * (r_prev + rk), T(1.0e-12))
            dxiA = ds_k / rmA
            ratio_m1 = tr.dxi0[k] > T(1.0e-12) ? (dxiA / tr.dxi0[k] - one(T)) : zero(T)
            delta_star += ratio_m1 * tr.dp0[k]
            phase[off + k + 1] = delta_star
            p_sum += ds_k * (T(0.5) * (p_prev + delta_star))
            ds_sum += ds_k
            p_prev = delta_star
            z_prev = zk
            r_prev = rk
        end
        p_mean = p_sum / max(ds_sum, T(1.0e-30))
        @inbounds for k in 1:m
            phase[off + k] -= p_mean
        end
    end
    return phase
end
