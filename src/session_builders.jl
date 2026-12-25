function _build_ref_registry(entries::Vector{RefGeomEntryConfig})::RefGeometryRegistry
    reg = RefGeometryRegistry()
    for r in entries
        if r.kind === :point
            register_ref!(reg, RefPoint(r.name, r.origin; dependencies = r.dependencies))
        elseif r.kind === :axis
            register_ref!(
                reg, RefAxis(r.name, r.origin, r.vector; dependencies = r.dependencies)
            )
        elseif r.kind === :plane
            register_ref!(
                reg, RefPlane(r.name, r.origin, r.vector; dependencies = r.dependencies)
            )
        elseif r.kind === :curve
            pts = [SVector{3, Float64}(r.points[1, j], r.points[2, j], r.points[3, j])
                   for j in axes(r.points, 2)]
            register_ref!(reg, RefCurve(r.name, pts; dependencies = r.dependencies))
        else
            throw(ConfigError("Unsupported reference geometry kind `:$(r.kind)`."))
        end
    end
    resolve_ref_order(reg)
    return reg
end

function _build_ffd_block(b::FFDBlockConfig)
    if b.dim == 3
        cf = (b.clamped_faces[1], b.clamped_faces[2], b.clamped_faces[3])
        degs = (b.degrees[1], b.degrees[2], b.degrees[3])
        ncp = (b.n_cp[1], b.n_cp[2], b.n_cp[3])
        if b.kind === :control_points
            knots = ntuple(d -> clamped_uniform_knots(ncp[d], degs[d]), 3)
            return BSplineFFD{3, Float64}(b.name, degs, knots, copy(b.control_points), cf)
        end
        bmin = SVector{3, Float64}(b.bmin[1], b.bmin[2], b.bmin[3])
        bmax = SVector{3, Float64}(b.bmax[1], b.bmax[2], b.bmax[3])
        return create_box_ffd(b.name, bmin, bmax, ncp; degrees = degs, clamped_faces = cf)
    else
        cf = (b.clamped_faces[1], b.clamped_faces[2])
        degs = (b.degrees[1], b.degrees[2])
        ncp = (b.n_cp[1], b.n_cp[2])
        if b.kind === :control_points
            knots = ntuple(d -> clamped_uniform_knots(ncp[d], degs[d]), 2)
            return BSplineFFD{2, Float64}(b.name, degs, knots, copy(b.control_points), cf)
        end
        bmin = SVector{2, Float64}(b.bmin[1], b.bmin[2])
        bmax = SVector{2, Float64}(b.bmax[1], b.bmax[2])
        return create_box_ffd(b.name, bmin, bmax, ncp; degrees = degs, clamped_faces = cf)
    end
end

# Split configured FFD blocks into independent 3D and 2D `NestedFFDTree`s, returning
# `(ffd_3d, ffd_2d, meridional_parents_3d)`. Cross-dimension 2D -> 3D couplings record
# each 3D block's parent 2D block index in `meridional_parents_3d`.
function _build_ffd_trees_from_config(ffd_cfg::Union{Nothing, FFDConfig})
    ffd_cfg === nothing && return (nothing, nothing, Int[])
    if isempty(ffd_cfg.blocks)
        if ffd_cfg.turbomachinery !== nothing &&
           isempty(ffd_cfg.turbomachinery.endwall_patches)
            throw(
                ConfigError(
                "`build_session` requires a 2D `meridional_2d` FFD block or non-empty `turbomachinery.endwall_patches` when `ffd.turbomachinery` is configured."
            )
            )
        end
        return (nothing, nothing, Int[])
    end

    blocks_3d = BSplineFFD{3, Float64}[]
    blocks_2d = BSplineFFD{2, Float64}[]
    name_to_slot = Dict{String, Tuple{Int, Int}}()
    for b in ffd_cfg.blocks
        obj = _build_ffd_block(b)
        if b.dim == 3
            push!(blocks_3d, obj)
            name_to_slot[b.name] = (3, length(blocks_3d))
        else
            push!(blocks_2d, obj)
            name_to_slot[b.name] = (2, length(blocks_2d))
        end
    end

    parents_3d = zeros(Int, length(blocks_3d))
    modes_3d = fill(:root, length(blocks_3d))
    merid_parents_3d = zeros(Int, length(blocks_3d))
    parents_2d = zeros(Int, length(blocks_2d))
    modes_2d = fill(:root, length(blocks_2d))

    for c in ffd_cfg.couplings
        haskey(name_to_slot, c.block_name) ||
            throw(ConfigError("FFD coupling references unknown block `$(c.block_name)`."))
        cdim, cidx = name_to_slot[c.block_name]
        if isempty(c.parent_name)
            if cdim == 3
                parents_3d[cidx] = 0
                modes_3d[cidx] = c.mode
            else
                parents_2d[cidx] = 0
                modes_2d[cidx] = c.mode
            end
        else
            haskey(name_to_slot, c.parent_name) || throw(
                ConfigError("FFD coupling references unknown parent block `$(c.parent_name)`.")
            )
            pdim, pidx = name_to_slot[c.parent_name]
            if pdim == 2 && cdim == 3
                merid_parents_3d[cidx] = pidx
                parents_3d[cidx] = 0
                modes_3d[cidx] = :root
            elseif pdim != cdim
                throw(
                    ConfigError(
                    "Cross-dimension FFD coupling is not supported between child `$(c.block_name)` (dim=$cdim) and parent `$(c.parent_name)` (dim=$pdim)."
                )
                )
            elseif cdim == 3
                parents_3d[cidx] = pidx
                modes_3d[cidx] = c.mode
            else
                parents_2d[cidx] = pidx
                modes_2d[cidx] = c.mode
            end
        end
    end

    ffd_3d = isempty(blocks_3d) ? nothing :
             build_nested_ffd_tree(blocks_3d, parents_3d, modes_3d)
    ffd_2d = isempty(blocks_2d) ? nothing :
             build_nested_ffd_tree(blocks_2d, parents_2d, modes_2d)
    if ffd_cfg.turbomachinery !== nothing && ffd_2d === nothing &&
       isempty(ffd_cfg.turbomachinery.endwall_patches)
        throw(
            ConfigError(
            "`build_session` requires a 2D `meridional_2d` FFD block or non-empty `turbomachinery.endwall_patches` when `ffd.turbomachinery` is configured."
        )
        )
    end
    return (ffd_3d, ffd_2d, merid_parents_3d)
end

function _nested_3d_depths(tree::NestedFFDTree{3, Float64})::Vector{Int}
    depths = zeros(Int, length(tree.nodes))
    for nid in tree.eval_order
        pid = tree.nodes[nid].parent_idx
        depths[nid] = pid == 0 ? 0 : (depths[pid] + 1)
    end
    return depths
end

function _node_aabb_3d(node::NestedFFDNode{3, Float64})
    cp = node.base_cp_flat
    bmin = SVector{3, Float64}(
        minimum(@view cp[1, :]), minimum(@view cp[2, :]), minimum(@view cp[3, :])
    )
    bmax = SVector{3, Float64}(
        maximum(@view cp[1, :]), maximum(@view cp[2, :]), maximum(@view cp[3, :])
    )
    span = bmax - bmin
    pad = SVector{3, Float64}(
        1.0e-10 * max(1.0, span[1]),
        1.0e-10 * max(1.0, span[2]),
        1.0e-10 * max(1.0, span[3])
    )
    vol = max(span[1], 0.0) * max(span[2], 0.0) * max(span[3], 0.0)
    return bmin - pad, bmax + pad, vol
end

function _fit_meridional_group_curve(
        coords::Matrix{Float64},
        cs::CylindricalCoordSystem,
        node_ids::Vector{Int},
        label::String
)::MeridionalCurve{Float64}
    origin = SVector{3, Float64}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))
    n = length(node_ids)
    n >= 2 || throw(
        ConfigError("Endwall group `$label` requires at least 2 nodes; got $n.")
    )
    zs = Vector{Float64}(undef, n)
    rs = Vector{Float64}(undef, n)
    @inbounds for (k, vi) in enumerate(node_ids)
        d = SVector{3, Float64}(coords[1, vi], coords[2, vi], coords[3, vi]) - origin
        zs[k] = dot(d, e3)
        rs[k] = hypot(dot(d, e1), dot(d, e2))
    end
    z_lo, z_hi = extrema(zs)
    r_lo, r_hi = extrema(rs)
    z_span = z_hi - z_lo
    r_span = r_hi - r_lo
    use_z = z_span >= r_span && z_span > 1.0e-12 * max(1.0, abs(z_hi))
    param = use_z ? zs : rs
    p_lo, p_hi = use_z ? (z_lo, z_hi) : (r_lo, r_hi)
    p_span = p_hi - p_lo
    p_span > 1.0e-12 * max(1.0, abs(p_hi)) || throw(
        ConfigError("Endwall group `$label` has degenerate zero axial/radial extent.")
    )

    # Anchor exact boundary endpoints (sorted by param) and increase bin resolution
    # so contoured inlet/outlet endwall corners are never pulled inward at baseline.
    n_unique = length(unique(round.(param; digits = 10)))
    n_bins = min(64, max(4, n_unique))
    bin_z = zeros(Float64, n_bins)
    bin_r = zeros(Float64, n_bins)
    bin_cnt = zeros(Int, n_bins)
    inv_span = 1.0 / p_span
    idx_lo = argmin(param)
    idx_hi = argmax(param)
    @inbounds for k in 1:n
        b = clamp(Int(floor((param[k] - p_lo) * inv_span * n_bins)) + 1, 1, n_bins)
        bin_z[b] += zs[k]
        bin_r[b] += rs[k]
        bin_cnt[b] += 1
    end
    pts_z = Float64[]
    pts_r = Float64[]
    for b in 1:n_bins
        bin_cnt[b] == 0 && continue
        push!(pts_z, bin_z[b] / bin_cnt[b])
        push!(pts_r, bin_r[b] / bin_cnt[b])
    end
    # Replace first/last interior bin averages with exact boundary endpoints if needed.
    if hypot(pts_z[1] - zs[idx_lo], pts_r[1] - rs[idx_lo]) > 1.0e-10 * max(1.0, p_span)
        pushfirst!(pts_z, zs[idx_lo])
        pushfirst!(pts_r, rs[idx_lo])
    else
        pts_z[1] = zs[idx_lo]
        pts_r[1] = rs[idx_lo]
    end
    if hypot(pts_z[end] - zs[idx_hi], pts_r[end] - rs[idx_hi]) > 1.0e-10 * max(1.0, p_span)
        push!(pts_z, zs[idx_hi])
        push!(pts_r, rs[idx_hi])
    else
        pts_z[end] = zs[idx_hi]
        pts_r[end] = rs[idx_hi]
    end
    m = length(pts_z)
    m >= 2 || throw(
        ConfigError("Endwall group `$label` produced fewer than 2 distinct meridional bins.")
    )
    pts_2d = Matrix{Float64}(undef, 2, m)
    @inbounds for k in 1:m
        pts_2d[1, k] = pts_z[k]
        pts_2d[2, k] = pts_r[k]
    end
    return MeridionalCurve(pts_2d; degree = min(3, m - 1))
end

function _resolve_zone_patch_names(
        zone::UnstructuredZone,
        specs::AbstractVector{<:AbstractString}
)::Vector{String}
    out = String[]
    seen = Set{String}()
    for raw in specs
        spec = String(raw)
        matched = if haskey(zone.patches, spec)
            spec
        elseif occursin(':', spec)
            parts = split(spec, ':'; limit = 2)
            (parts[1] == zone.name && haskey(zone.patches, parts[2])) ?
            String(parts[2]) : ""
        else
            ""
        end
        if !isempty(matched) && !(matched in seen)
            push!(out, matched)
            push!(seen, matched)
        end
    end
    return out
end

struct _SpanwiseEndwallMap{T <: AbstractFloat}
    cs::CylindricalCoordSystem
    has_hub::Bool
    has_shroud::Bool
    hub_curve::MeridionalCurve{T}
    shroud_curve::MeridionalCurve{T}
    tip_clearance::T
    hub_tip_clearance::T
    blade_touches_shroud::Bool
    mov_local::Vector{Int}
    s_norm::Vector{T}
    n_off::Vector{T}
    t_off::Vector{T}
    hub_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}}
    shroud_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}}
    block_idx_2d::Int
end

function _SpanwiseEndwallMap(
        cs::CylindricalCoordSystem,
        has_hub::Bool,
        has_shroud::Bool,
        hub_curve::MeridionalCurve{T},
        shroud_curve::MeridionalCurve{T},
        tip_clearance::T,
        blade_touches_shroud::Bool,
        mov_local::Vector{Int},
        s_norm::Vector{T},
        hub_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        shroud_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}}
) where {T <: AbstractFloat}
    n = length(mov_local)
    return _SpanwiseEndwallMap{T}(
        cs, has_hub, has_shroud, hub_curve, shroud_curve,
        tip_clearance, zero(T), blade_touches_shroud,
        mov_local, s_norm, zeros(T, n), zeros(T, n),
        hub_cp_emb, shroud_cp_emb, 1
    )
end

function _SpanwiseEndwallMap{T}(
        cs::CylindricalCoordSystem,
        has_hub::Bool,
        has_shroud::Bool,
        hub_curve::MeridionalCurve{T},
        shroud_curve::MeridionalCurve{T},
        tip_clearance::T,
        hub_tip_clearance::T,
        blade_touches_shroud::Bool,
        mov_local::Vector{Int},
        s_norm::Vector{T},
        hub_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        shroud_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        block_idx_2d::Int
) where {T <: AbstractFloat}
    n = length(mov_local)
    return _SpanwiseEndwallMap{T}(
        cs, has_hub, has_shroud, hub_curve, shroud_curve,
        tip_clearance, hub_tip_clearance, blade_touches_shroud,
        mov_local, s_norm, zeros(T, n), zeros(T, n),
        hub_cp_emb, shroud_cp_emb, block_idx_2d
    )
end

struct _AutoEndwallSlide{T <: AbstractFloat}
    cs::CylindricalCoordSystem
    curve0::MeridionalCurve{T}
    curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}}
    endwall_local_indices::Vector{Int}
    is_blade_junction::Vector{Bool}
    is_fixed::Vector{Bool}
    is_mp_ring::Vector{Bool}
    blade_pos_in_ew::Vector{Int}
    state::EndwallIDWState{T}
    u_init::Vector{T}
    theta_init::Vector{T}
    block_idx_2d::Int
    driver_local_indices::Vector{Int}
    z_off::Vector{T}
    r_off::Vector{T}
end

# Backward-compatible 11-argument constructor (shared blade-junction drivers, no mp ring).
function _AutoEndwallSlide{T}(
        cs::CylindricalCoordSystem,
        curve0::MeridionalCurve{T},
        curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        endwall_local_indices::Vector{Int},
        is_blade_junction::Vector{Bool},
        is_fixed::Vector{Bool},
        blade_pos_in_ew::Vector{Int},
        state::EndwallIDWState{T},
        u_init::Vector{T},
        theta_init::Vector{T},
        block_idx_2d::Int
) where {T <: AbstractFloat}
    n = length(endwall_local_indices)
    drv = Int[endwall_local_indices[p] for p in blade_pos_in_ew]
    return _AutoEndwallSlide{T}(
        cs, curve0, curve_cp_emb, endwall_local_indices, is_blade_junction,
        is_fixed, falses(n), blade_pos_in_ew,
        state, u_init, theta_init, block_idx_2d, drv, zeros(T, n), zeros(T, n)
    )
end

# Backward-compatible 12-argument constructor (no mp ring).
function _AutoEndwallSlide{T}(
        cs::CylindricalCoordSystem,
        curve0::MeridionalCurve{T},
        curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        endwall_local_indices::Vector{Int},
        is_blade_junction::Vector{Bool},
        is_fixed::Vector{Bool},
        blade_pos_in_ew::Vector{Int},
        state::EndwallIDWState{T},
        u_init::Vector{T},
        theta_init::Vector{T},
        block_idx_2d::Int,
        driver_local_indices::Vector{Int}
) where {T <: AbstractFloat}
    n = length(endwall_local_indices)
    return _AutoEndwallSlide{T}(
        cs, curve0, curve_cp_emb, endwall_local_indices, is_blade_junction,
        is_fixed, falses(n), blade_pos_in_ew,
        state, u_init, theta_init, block_idx_2d, driver_local_indices,
        zeros(T, n), zeros(T, n)
    )
end

# Backward-compatible 13-argument constructor (zero curve-fit offsets).
function _AutoEndwallSlide{T}(
        cs::CylindricalCoordSystem,
        curve0::MeridionalCurve{T},
        curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        endwall_local_indices::Vector{Int},
        is_blade_junction::Vector{Bool},
        is_fixed::Vector{Bool},
        is_mp_ring::Vector{Bool},
        blade_pos_in_ew::Vector{Int},
        state::EndwallIDWState{T},
        u_init::Vector{T},
        theta_init::Vector{T},
        block_idx_2d::Int,
        driver_local_indices::Vector{Int}
) where {T <: AbstractFloat}
    n = length(endwall_local_indices)
    return _AutoEndwallSlide{T}(
        cs, curve0, curve_cp_emb, endwall_local_indices, is_blade_junction,
        is_fixed, is_mp_ring, blade_pos_in_ew,
        state, u_init, theta_init, block_idx_2d, driver_local_indices,
        zeros(T, n), zeros(T, n)
    )
end

struct _AutoAxisymmetricBoundary{T <: AbstractFloat}
    cs::CylindricalCoordSystem
    curve0::MeridionalCurve{T}
    curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}}
    local_indices::Vector{Int}
    u_init::Vector{T}
    cos_theta::Vector{T}
    sin_theta::Vector{T}
    on_axis::Vector{Bool}
    block_idx_2d::Int
    is_mixing_plane::Bool
    hub_ring_loc::Vector{Int}
    hub_ring_t0::Vector{T}
    shroud_ring_loc::Vector{Int}
    shroud_ring_t0::Vector{T}
    pitch::T
    u_is_hub_to_shroud::Bool
    z_off::Vector{T}
    r_off::Vector{T}
end

# Backward-compatible 9-argument constructor (no mixing-plane free-theta sliding).
function _AutoAxisymmetricBoundary{T}(
        cs::CylindricalCoordSystem,
        curve0::MeridionalCurve{T},
        curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        local_indices::Vector{Int},
        u_init::Vector{T},
        cos_theta::Vector{T},
        sin_theta::Vector{T},
        on_axis::Vector{Bool},
        block_idx_2d::Int
) where {T <: AbstractFloat}
    n = length(local_indices)
    return _AutoAxisymmetricBoundary{T}(
        cs, curve0, curve_cp_emb, local_indices, u_init, cos_theta, sin_theta,
        on_axis, block_idx_2d, false, Int[], T[], Int[], T[], zero(T), true,
        zeros(T, n), zeros(T, n)
    )
end

# Backward-compatible 16-argument constructor (zero curve-fit offsets).
function _AutoAxisymmetricBoundary{T}(
        cs::CylindricalCoordSystem,
        curve0::MeridionalCurve{T},
        curve_cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        local_indices::Vector{Int},
        u_init::Vector{T},
        cos_theta::Vector{T},
        sin_theta::Vector{T},
        on_axis::Vector{Bool},
        block_idx_2d::Int,
        is_mixing_plane::Bool,
        hub_ring_loc::Vector{Int},
        hub_ring_t0::Vector{T},
        shroud_ring_loc::Vector{Int},
        shroud_ring_t0::Vector{T},
        pitch::T,
        u_is_hub_to_shroud::Bool
) where {T <: AbstractFloat}
    n = length(local_indices)
    return _AutoAxisymmetricBoundary{T}(
        cs, curve0, curve_cp_emb, local_indices, u_init, cos_theta, sin_theta,
        on_axis, block_idx_2d, is_mixing_plane, hub_ring_loc, hub_ring_t0,
        shroud_ring_loc, shroud_ring_t0, pitch, u_is_hub_to_shroud,
        zeros(T, n), zeros(T, n)
    )
end

function _select_zone_2d_block_idx(
        ffd_cfg::Union{Nothing, FFDConfig},
        ffd_2d::Union{Nothing, NestedFFDTree{2, Float64}},
        zone::UnstructuredZone{Float64},
        cs::AbstractCoordinateSystem,
        mov_local::Vector{Int},
        X_surf0::Matrix{Float64}
)::Int
    ffd_2d === nothing && return 1
    nb2 = length(ffd_2d.nodes)
    nb2 == 1 && return 1
    # 1. Explicit `target_zones` match on 2D FFD blocks.
    if ffd_cfg !== nothing
        b2_cfgs = FFDBlockConfig[b for b in ffd_cfg.blocks if b.dim == 2]
        for (i, b) in enumerate(b2_cfgs)
            if !isempty(b.target_zones) && (zone.name in b.target_zones)
                return i
            end
        end
    end
    # 2. Best (z, r) bounding-box overlap with zone moving (or all surface) nodes.
    sample_idx = !isempty(mov_local) ? mov_local : collect(1:size(X_surf0, 2))
    if !isempty(sample_idx) && cs isa CylindricalCoordSystem
        pts2 = _coords_to_2d(cs, X_surf0, sample_idx)
        z0, z1 = extrema(@view pts2[1, :])
        r0, r1 = extrema(@view pts2[2, :])
        best_i = 1
        best_area = -1.0
        best_dist = Inf
        cz, cr = 0.5 * (z0 + z1), 0.5 * (r0 + r1)
        for i in 1:nb2
            cp = ffd_2d.nodes[i].base_cp_flat
            bz0, bz1 = extrema(@view cp[1, :])
            br0, br1 = extrema(@view cp[2, :])
            oz = max(0.0, min(z1, bz1) - max(z0, bz0))
            or = max(0.0, min(r1, br1) - max(r0, br0))
            area = oz * or
            dist = hypot(cz - 0.5 * (bz0 + bz1), cr - 0.5 * (br0 + br1))
            if area > best_area || (area == best_area && dist < best_dist)
                best_area = area
                best_dist = dist
                best_i = i
            end
        end
        return best_i
    end
    return 1
end

function _order_blade_junction_loop(
        zone::UnstructuredZone{Float64},
        s2v::Vector{Int},
        ew_local::Vector{Int},
        blade_pos::Vector{Int},
        u0::Vector{Float64},
        t0::Vector{Float64}
)::Vector{Int}
    length(blade_pos) < 3 && return blade_pos
    v_to_bp = Dict{Int, Int}()
    for p in blade_pos
        v_to_bp[s2v[ew_local[p]]] = p
    end
    adj = Dict{Int, Vector{Int}}()
    for (_, pt) in zone.patches
        fo = pt.face_offsets
        fn = pt.face_nodes
        @inbounds for f in 1:(length(fo) - 1)
            a1, a2 = fo[f], fo[f + 1] - 1
            nf = a2 - a1 + 1
            for j in 0:(nf - 1)
                p1 = get(v_to_bp, fn[a1 + j], 0)
                p2 = get(v_to_bp, fn[a1 + mod(j + 1, nf)], 0)
                if p1 > 0 && p2 > 0 && p1 != p2
                    n1 = get!(adj, p1, Int[])
                    p2 in n1 || push!(n1, p2)
                    n2 = get!(adj, p2, Int[])
                    p1 in n2 || push!(n2, p1)
                end
            end
        end
    end
    visited = Set{Int}()
    ordered = Int[]
    sizehint!(ordered, length(blade_pos))
    for start in blade_pos
        start in visited && continue
        cur = start
        prev = 0
        while !(cur in visited)
            push!(visited, cur)
            push!(ordered, cur)
            nxt = 0
            for nb in get(adj, cur, Int[])
                if nb != prev && !(nb in visited)
                    nxt = nb
                    break
                end
            end
            nxt == 0 && break
            prev = cur
            cur = nxt
        end
    end
    if length(ordered) == length(blade_pos)
        return ordered
    end
    # Fallback to polar-angle sort around (u, theta) centroid if edge walk missed vertices.
    u_c = sum(u0[k] for k in blade_pos) / length(blade_pos)
    t_ref = t0[blade_pos[1]]
    t_uw = Float64[t_ref + atan(sin(t0[k] - t_ref), cos(t0[k] - t_ref)) for k in blade_pos]
    t_c = sum(t_uw) / length(t_uw)
    order = sortperm(
        eachindex(blade_pos);
        by = j -> atan(t_uw[j] - t_c, u0[blade_pos[j]] - u_c)
    )
    return blade_pos[order]
end

function _extract_endwall_groups(
        zone::UnstructuredZone{Float64},
        cs::CylindricalCoordSystem,
        ew_here::Vector{String}
)
    origin = SVector{3, Float64}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))
    hub_patches = String[]
    shroud_patches = String[]
    ambig_patches = String[]
    for pname in ew_here
        lp = lowercase(pname)
        if occursin("shroud", lp) || occursin("casing", lp)
            push!(shroud_patches, pname)
        elseif occursin("hub", lp) || occursin("root", lp)
            push!(hub_patches, pname)
        else
            push!(ambig_patches, pname)
        end
    end
    if !isempty(ambig_patches)
        if length(ambig_patches) >= 2 && isempty(hub_patches) && isempty(shroud_patches)
            means = Pair{String, Float64}[]
            for pname in ambig_patches
                ns = unique(zone.patches[pname].face_nodes)
                r_sum = 0.0
                for vi in ns
                    d = SVector{3, Float64}(
                        zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi]
                    ) - origin
                    r_sum += hypot(dot(d, e1), dot(d, e2))
                end
                push!(means, pname => r_sum / max(1, length(ns)))
            end
            r_mid = 0.5 * (minimum(last, means) + maximum(last, means))
            for (pname, rm) in means
                rm <= r_mid ? push!(hub_patches, pname) : push!(shroud_patches, pname)
            end
        else
            append!(hub_patches, ambig_patches)
        end
    end
    groups = Tuple{String, Vector{String}}[]
    !isempty(hub_patches) && push!(groups, ("hub", hub_patches))
    !isempty(shroud_patches) && push!(groups, ("shroud", shroud_patches))
    return groups
end

function _build_zone_endwall_maps(
        cfg::DeformationConfig,
        zc::MeshZoneConfig,
        zone::UnstructuredZone{Float64},
        X_surf0::Matrix{Float64},
        s2v::Vector{Int},
        v2s::Dict{Int, Int},
        mov_local::Vector{Int},
        ffd_2d::Union{Nothing, NestedFFDTree{2, Float64}};
        block_idx_2d::Int = 1
)
    span_map = nothing
    slides = _AutoEndwallSlide{Float64}[]
    tc = cfg.ffd === nothing ? nothing : cfg.ffd.turbomachinery
    (tc === nothing || isempty(tc.endwall_patches)) && return (span_map, slides)

    cs = cfg.mesh.coordinate_system
    cs isa CylindricalCoordSystem || return (span_map, slides)
    explicit_ew_specs = String[]
    for sc in cfg.surface_constraints
        if sc.kind === :endwall_projection
            append!(explicit_ew_specs, sc.patch_names)
        end
    end
    explicit_ew_patches = Set{String}(_resolve_zone_patch_names(zone, explicit_ew_specs))
    ew_candidates = _resolve_zone_patch_names(zone, tc.endwall_patches)
    ew_here = String[p for p in ew_candidates if !(p in explicit_ew_patches)]
    isempty(ew_here) && return (span_map, slides)
    explicit_mp_specs = String[]
    for sc in cfg.surface_constraints
        sc.kind === :mixing_plane && append!(explicit_mp_specs, sc.patch_names)
    end
    exp_mp_patches = Set{String}(_resolve_zone_patch_names(zone, explicit_mp_specs))
    role_by_name = Dict{String, Symbol}(p.name => p.role for p in zc.patches)
    mp_here = String[p
                     for p in _resolve_zone_patch_names(zone, tc.mixing_plane_patches)
                     if !(p in exp_mp_patches) && get(role_by_name, p, :free) !== :internal]

    groups = _extract_endwall_groups(zone, cs, ew_here)
    isempty(groups) && return (span_map, slides)

    origin = SVector{3, Float64}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))
    ew_set_all = Set{String}(ew_here)
    mov_local_set = Set{Int}(mov_local)
    mov_vol_set = Set{Int}(s2v[si] for si in mov_local)
    other_vol_set = Set{Int}()
    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        (p.name in ew_set_all || p.role === :moving || p.role === :periodic ||
         p.role === :internal) && continue
        union!(other_vol_set, zone.patches[p.name].face_nodes)
    end

    pitch_theta = zc.periodicity isa RotationalPeriodicityConfig ?
                  (2.0 * pi / zc.periodicity.n_blades) : 0.0
    ffd2_blk = ffd_2d === nothing ? nothing : ffd_2d.nodes[block_idx_2d].block

    # Pre-resolve per-zone hub/shroud clearance entries (new `tip_clearances` + legacy fields).
    shroud_tip_specs = String[]
    hub_tip_specs = String[]
    shroud_tip_cl_val = nothing
    hub_tip_cl_val = nothing
    for e in tc.tip_clearances
        matched = isempty(e.patches) ? String[] : _resolve_zone_patch_names(zone, e.patches)
        if isempty(e.patches) || !isempty(matched)
            if e.endwall === :shroud
                append!(shroud_tip_specs, matched)
                shroud_tip_cl_val === nothing && (shroud_tip_cl_val = e.clearance)
            elseif e.endwall === :hub
                append!(hub_tip_specs, matched)
                hub_tip_cl_val === nothing && (hub_tip_cl_val = e.clearance)
            end
        end
    end
    shroud_tip_legacy = _resolve_zone_patch_names(zone, tc.shroud_tip_patches)
    hub_tip_legacy = _resolve_zone_patch_names(zone, tc.hub_tip_patches)
    shroud_tip_here = unique(vcat(shroud_tip_specs, shroud_tip_legacy))
    hub_tip_here = unique(vcat(hub_tip_specs, hub_tip_legacy))
    has_shroud_tip_match = !isempty(shroud_tip_here) || shroud_tip_cl_val !== nothing
    has_hub_tip_match = !isempty(hub_tip_here) || hub_tip_cl_val !== nothing
    δ_tip_zone = if shroud_tip_cl_val !== nothing
        shroud_tip_cl_val
    elseif has_shroud_tip_match
        tc.shroud_tip_clearance !== nothing ? tc.shroud_tip_clearance :
        (tc.tip_clearance !== nothing ? tc.tip_clearance : 0.0)
    elseif isempty(tc.shroud_tip_patches) && tc.tip_clearance !== nothing
        tc.tip_clearance
    else
        0.0
    end
    δ_hub_zone = if hub_tip_cl_val !== nothing
        hub_tip_cl_val
    elseif has_hub_tip_match
        tc.hub_tip_clearance !== nothing ? tc.hub_tip_clearance : 0.0
    else
        0.0
    end

    has_hub = false
    has_shroud = false
    hub_curve = nothing
    shroud_curve = nothing
    blade_touches_shroud = false
    hub_vol_set = Set{Int}()
    shroud_vol_set = Set{Int}()
    seen_vol = Set{Int}()

    for (label, pnames) in groups
        v_set = Set{Int}()
        for pname in pnames
            union!(v_set, zone.patches[pname].face_nodes)
        end
        setdiff!(v_set, seen_vol)
        isempty(v_set) && continue
        union!(seen_vol, v_set)
        vol_idx = sort!(collect(v_set))
        curve = _fit_meridional_group_curve(
            zone.coords, cs, vol_idx, "$(zone.name)_$(label)"
        )
        if label == "hub"
            has_hub = true
            hub_curve = curve
            union!(hub_vol_set, vol_idx)
        else
            has_shroud = true
            shroud_curve = curve
            union!(shroud_vol_set, vol_idx)
            if any(vi -> vi in mov_vol_set, vol_idx)
                blade_touches_shroud = true
            end
        end

        # Build 2D-IDW endwall slide ONLY for groups with BOTH blade-attached moving nodes
        # and :free endwall nodes (disconnected endwalls stay static/2D-FFD driven).
        ew_local = Int[v2s[vi] for vi in vol_idx if haskey(v2s, vi)]
        isempty(ew_local) && continue
        blade_pos = Int[]
        fixed_pos = Int[]
        has_free_ew = any(p -> get(role_by_name, p, :free) in (:free, :moving), pnames)
        u0 = Vector{Float64}(undef, length(ew_local))
        t0 = Vector{Float64}(undef, length(ew_local))
        z_off_ew = Vector{Float64}(undef, length(ew_local))
        r_off_ew = Vector{Float64}(undef, length(ew_local))
        is_bj = falses(length(ew_local))
        is_fx = falses(length(ew_local))
        is_mp = falses(length(ew_local))
        mp_vol_set = Set{Int}()
        for mpn in mp_here
            haskey(zone.patches, mpn) && union!(mp_vol_set, zone.patches[mpn].face_nodes)
        end
        for (k, si) in enumerate(ew_local)
            vi = s2v[si]
            x = SVector{3, Float64}(X_surf0[1, si], X_surf0[2, si], X_surf0[3, si])
            d = x - origin
            qz = dot(d, e3)
            c1 = dot(d, e1)
            c2 = dot(d, e2)
            qr = hypot(c1, c2)
            u0[k] = project_meridional_param(
                curve.cps, curve.degree, curve.knots, qz, qr
            )
            pt0_ew = _eval_bspline_curve(
                Val(2), curve.cps, u0[k], curve.degree, curve.knots
            )
            z_off_ew[k] = qz - pt0_ew[1]
            r_off_ew[k] = qr - pt0_ew[2]
            t0[k] = atan(c2, c1)
            if si in mov_local_set
                push!(blade_pos, k)
                is_bj[k] = true
            elseif vi in mp_vol_set
                # Mixing-plane endwall ring locks meridional station u while sliding freely in theta.
                is_mp[k] = true
            elseif vi in other_vol_set || any(
                p -> get(role_by_name, p, :free) === :fixed &&
                     vi in zone.patches[p].face_nodes,
                pnames
            )
                push!(fixed_pos, k)
                is_fx[k] = true
            end
        end
        if has_free_ew && !isempty(blade_pos) &&
           length(blade_pos) + length(fixed_pos) < length(ew_local)
            # Order blade-junction vertices along connected mesh edges for smooth tangents.
            if length(blade_pos) >= 3
                blade_pos = _order_blade_junction_loop(
                    zone, s2v, ew_local, blade_pos, u0, t0
                )
            end
            # Unwrap theta relative to first blade junction node so blade loop is continuous.
            t_ref = t0[blade_pos[1]]
            for k in eachindex(t0)
                t0[k] = t_ref + atan(sin(t0[k] - t_ref), cos(t0[k] - t_ref))
            end
            mp_pos = findall(is_mp)
            ew_state = EndwallIDWState(
                curve, u0, t0, blade_pos, fixed_pos;
                freeze_u_indices = mp_pos,
                pitch_theta = pitch_theta,
                window_periods = 2,
                closed_blade_loop = length(blade_pos) >= 3
            )
            c_emb = ffd2_blk === nothing ? nothing :
                    embed_points(ffd2_blk, copy(curve.cps); check_residual = false)
            drv_bj = Int[ew_local[p] for p in blade_pos]
            push!(
                slides,
                _AutoEndwallSlide{Float64}(
                    cs, curve, c_emb, ew_local, collect(is_bj), collect(is_fx),
                    collect(is_mp), blade_pos, ew_state, u0, t0, block_idx_2d, drv_bj,
                    z_off_ew, r_off_ew
                )
            )
        elseif has_free_ew && isempty(blade_pos) && !isempty(mov_local) &&
               length(fixed_pos) < length(ew_local) &&
               ((label == "shroud" && (has_shroud_tip_match || δ_tip_zone > 0.0)) ||
                (label == "hub" && (has_hub_tip_match || δ_hub_zone > 0.0)))
            # Projected-Tip Periodic 2D-IDW endwall sliding: project near-tip moving blade
            # contour vertices onto this clearance endwall curve as virtual drivers so the
            # endwall absorbs tangential/axial tip motion while remaining strictly axisymmetric
            # and periodic regardless of 3D FFD box placement.
            tip_patches_here = label == "shroud" ? shroud_tip_here : hub_tip_here
            δ_here = label == "shroud" ? δ_tip_zone : δ_hub_zone
            cand_vol = Set{Int}()
            if !isempty(tip_patches_here)
                for pn in tip_patches_here
                    haskey(zone.patches, pn) &&
                        union!(cand_vol, zone.patches[pn].face_nodes)
                end
            end
            cand_loc = Int[]
            min_gap = Inf
            r_all_min = Inf
            r_all_max = -Inf
            gaps = Float64[]
            for si in mov_local
                vi = s2v[si]
                (!isempty(cand_vol) && !(vi in cand_vol)) && continue
                x = SVector{3, Float64}(X_surf0[1, si], X_surf0[2, si], X_surf0[3, si])
                d = x - origin
                qz = dot(d, e3)
                qr = hypot(dot(d, e1), dot(d, e2))
                qr < r_all_min && (r_all_min = qr)
                qr > r_all_max && (r_all_max = qr)
                u_p = solve_meridional_param_at_z(
                    curve.cps, curve.degree, curve.knots, qz, qr)
                r_ew = eval_meridional_curve(curve, u_p)[2]
                g = abs(r_ew - qr)
                g < min_gap && (min_gap = g)
                push!(cand_loc, si)
                push!(gaps, g)
            end
            if !isempty(cand_loc) && isfinite(min_gap)
                r_span = max(r_all_max - r_all_min, 1.0e-6)
                band = min_gap + max(0.35 * max(δ_here, min_gap), 0.003 * r_span)
                tip_drv = Int[cand_loc[i] for i in eachindex(cand_loc) if gaps[i] <= band]
                if length(tip_drv) > 384
                    step = max(1, cld(length(tip_drv), 384))
                    tip_drv = tip_drv[1:step:end]
                end
                if !isempty(tip_drv)
                    n_ew = length(ew_local)
                    n_drv = length(tip_drv)
                    u_all = Vector{Float64}(undef, n_ew + n_drv)
                    t_all = Vector{Float64}(undef, n_ew + n_drv)
                    u_all[1:n_ew] .= u0
                    t_all[1:n_ew] .= t0
                    drv_pos = collect((n_ew + 1):(n_ew + n_drv))
                    for (k, si) in enumerate(tip_drv)
                        x = SVector{3, Float64}(
                            X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]
                        )
                        d = x - origin
                        qz = dot(d, e3)
                        c1 = dot(d, e1)
                        c2 = dot(d, e2)
                        qr = hypot(c1, c2)
                        u_all[n_ew + k] = project_meridional_param(
                            curve.cps, curve.degree, curve.knots, qz, qr
                        )
                        t_all[n_ew + k] = atan(c2, c1)
                    end
                    sort_perm = sortperm(
                        drv_pos; by = p -> u_all[p]
                    )
                    drv_pos = drv_pos[sort_perm]
                    tip_drv = tip_drv[sort_perm]
                    t_ref = t_all[drv_pos[1]]
                    for k in eachindex(t_all)
                        t_all[k] = t_ref +
                                   atan(sin(t_all[k] - t_ref), cos(t_all[k] - t_ref))
                    end
                    mp_pos = findall(is_mp)
                    ew_state = EndwallIDWState(
                        curve, u_all, t_all, drv_pos, fixed_pos;
                        freeze_u_indices = mp_pos,
                        pitch_theta = pitch_theta,
                        window_periods = 2,
                        local_rotation_2d = false,
                        closed_blade_loop = false
                    )
                    if !isempty(ew_state.blade_weights) &&
                       minimum(ew_state.blade_weights) > 0.0 &&
                       maximum(ew_state.blade_weights) / minimum(ew_state.blade_weights) >
                       100.0
                        bw = _boundary_ring_arclength_weights(
                            ew_state.blade_src_indices,
                            ew_state.sigma0,
                            ew_state.theta0,
                            floatmin(Float64)
                        )
                        ew_state.blade_weights .= bw
                        mean_bw = max(sum(bw) / length(bw), floatmin(Float64))
                        if !isempty(ew_state.fixed_src_indices)
                            ew_state.fixed_weights .= _boundary_ring_arclength_weights(
                                ew_state.fixed_src_indices,
                                ew_state.sigma0,
                                ew_state.theta0,
                                mean_bw
                            )
                        end
                        if !isempty(ew_state.freeze_u_indices)
                            ew_state.freeze_u_weights .= _boundary_ring_arclength_weights(
                                ew_state.freeze_u_indices,
                                ew_state.sigma0,
                                ew_state.theta0,
                                mean_bw
                            )
                        end
                    end
                    c_emb = ffd2_blk === nothing ? nothing :
                            embed_points(ffd2_blk, copy(curve.cps); check_residual = false)
                    push!(
                        slides,
                        _AutoEndwallSlide{Float64}(
                            cs, curve, c_emb, ew_local, collect(is_bj), collect(is_fx),
                            collect(is_mp), drv_pos, ew_state, u_all, t_all,
                            block_idx_2d, tip_drv, z_off_ew, r_off_ew
                        )
                    )
                end
            end
        end
    end

    if (has_hub || has_shroud) && !isempty(mov_local)
        hc = has_hub ? hub_curve : shroud_curve
        sc = has_shroud ? shroud_curve : hub_curve
        if has_shroud_tip_match
            blade_touches_shroud = false
        end
        δ_tip = (has_shroud && !blade_touches_shroud) ? δ_tip_zone : 0.0
        δ_hub = has_hub ? δ_hub_zone : 0.0
        s_norm = Vector{Float64}(undef, length(mov_local))
        n_off = zeros(Float64, length(mov_local))
        t_off = zeros(Float64, length(mov_local))
        for (j, si) in enumerate(mov_local)
            vi = s2v[si]
            d = SVector{3, Float64}(X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]) - origin
            qz = dot(d, e3)
            qr = hypot(dot(d, e1), dot(d, e2))
            q = SVector{2, Float64}(qz, qr)
            if has_hub && has_shroud
                uh = project_meridional_param(hc.cps, hc.degree, hc.knots, qz, qr)
                ph, th, _ = _eval_bspline_curve_ders(
                    Val(2), hc.cps, uh, hc.degree, hc.knots
                )
                us = project_meridional_param(sc.cps, sc.degree, sc.knots, qz, qr)
                ps, ts, _ = _eval_bspline_curve_ders(
                    Val(2), sc.cps, us, sc.degree, sc.knots
                )
                span_vec = ps - ph
                nh_raw = SVector{2, Float64}(-th[2], th[1])
                nh_len = norm(nh_raw)
                nh = nh_len > 1.0e-15 ? nh_raw / nh_len : SVector{2, Float64}(0.0, 1.0)
                dot(nh, span_vec) < 0.0 && (nh = -nh)
                ns_raw = SVector{2, Float64}(-ts[2], ts[1])
                ns_len = norm(ns_raw)
                ns = ns_len > 1.0e-15 ? ns_raw / ns_len : SVector{2, Float64}(0.0, -1.0)
                dot(ns, -span_vec) < 0.0 && (ns = -ns)
                ph_eff = ph + δ_hub * nh
                ps_eff = ps + δ_tip * ns
                d_eff = ps_eff - ph_eff
                d_len = norm(d_eff)
                e_s0 = d_len > 1.0e-15 ? d_eff / d_len : SVector{2, Float64}(0.0, 1.0)
                e_t0 = SVector{2, Float64}(-e_s0[2], e_s0[1])
                sn_val = if vi in hub_vol_set && δ_hub == 0.0
                    0.0
                elseif vi in shroud_vol_set && blade_touches_shroud && δ_tip == 0.0
                    1.0
                else
                    denom2 = dot(d_eff, d_eff)
                    denom2 > 1.0e-24 ? dot(q - ph_eff, d_eff) / denom2 : 0.5
                end
                s_norm[j] = sn_val
                p_span0 = (1.0 - sn_val) * ph_eff + sn_val * ps_eff
                r0_vec = q - p_span0
                n_off[j] = dot(r0_vec, e_s0)
                t_off[j] = dot(r0_vec, e_t0)
            elseif has_hub
                uh = project_meridional_param(hc.cps, hc.degree, hc.knots, qz, qr)
                ph, th, _ = _eval_bspline_curve_ders(
                    Val(2), hc.cps, uh, hc.degree, hc.knots
                )
                nh_raw = SVector{2, Float64}(-th[2], th[1])
                nh_len = norm(nh_raw)
                nh = nh_len > 1.0e-15 ? nh_raw / nh_len : SVector{2, Float64}(0.0, 1.0)
                dot(nh, q - ph) < 0.0 && (nh = -nh)
                ph_eff = ph + δ_hub * nh
                sn_val = (vi in hub_vol_set && δ_hub == 0.0) ? 0.0 : dot(q - ph_eff, nh)
                s_norm[j] = sn_val
                p_span0 = ph_eff + sn_val * nh
                e_s0 = nh
                e_t0 = SVector{2, Float64}(-e_s0[2], e_s0[1])
                r0_vec = q - p_span0
                n_off[j] = dot(r0_vec, e_s0)
                t_off[j] = dot(r0_vec, e_t0)
            else
                us = project_meridional_param(sc.cps, sc.degree, sc.knots, qz, qr)
                ps, ts, _ = _eval_bspline_curve_ders(
                    Val(2), sc.cps, us, sc.degree, sc.knots
                )
                ns_raw = SVector{2, Float64}(-ts[2], ts[1])
                ns_len = norm(ns_raw)
                ns = ns_len > 1.0e-15 ? ns_raw / ns_len : SVector{2, Float64}(0.0, -1.0)
                dot(ns, q - ps) < 0.0 && (ns = -ns)
                ps_eff = ps + δ_tip * ns
                sn_val = (vi in shroud_vol_set && blade_touches_shroud && δ_tip == 0.0) ?
                         0.0 : dot(q - ps_eff, ns)
                s_norm[j] = sn_val
                p_span0 = ps_eff + sn_val * ns
                e_s0 = ns
                e_t0 = SVector{2, Float64}(-e_s0[2], e_s0[1])
                r0_vec = q - p_span0
                n_off[j] = dot(r0_vec, e_s0)
                t_off[j] = dot(r0_vec, e_t0)
            end
        end
        h_emb = (has_hub && ffd2_blk !== nothing) ?
                embed_points(ffd2_blk, copy(hc.cps); check_residual = false) : nothing
        s_emb = (has_shroud && ffd2_blk !== nothing) ?
                embed_points(ffd2_blk, copy(sc.cps); check_residual = false) : nothing
        span_map = _SpanwiseEndwallMap{Float64}(
            cs, has_hub, has_shroud, hc, sc, δ_tip, δ_hub, blade_touches_shroud,
            copy(mov_local), s_norm, n_off, t_off, h_emb, s_emb, block_idx_2d
        )
    end
    return (span_map, slides)
end

function _make_axisym_boundary(
        cs::CylindricalCoordSystem,
        origin::SVector{3, Float64},
        e1::SVector{3, Float64},
        e2::SVector{3, Float64},
        e3::SVector{3, Float64},
        ffd2_blk,
        coords::Matrix{Float64},
        X_surf0::Matrix{Float64},
        vol_idx::Vector{Int},
        local_idx::Vector{Int},
        label::String;
        block_idx_2d::Int = 1
)::Union{Nothing, _AutoAxisymmetricBoundary{Float64}}
    (length(vol_idx) >= 2 && !isempty(local_idx)) || return nothing
    curve = _fit_meridional_group_curve(coords, cs, vol_idx, label)
    n_loc = length(local_idx)
    u0 = Vector{Float64}(undef, n_loc)
    cos_t = Vector{Float64}(undef, n_loc)
    sin_t = Vector{Float64}(undef, n_loc)
    on_axis = Vector{Bool}(undef, n_loc)
    z_off = Vector{Float64}(undef, n_loc)
    r_off = Vector{Float64}(undef, n_loc)
    tol2 = 1.0e-24
    @inbounds for (k, si) in enumerate(local_idx)
        d = SVector{3, Float64}(X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]) - origin
        qz = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        if r2 <= tol2
            on_axis[k] = true
            cos_t[k] = 1.0
            sin_t[k] = 0.0
            qr = 0.0
        else
            qr = sqrt(r2)
            on_axis[k] = false
            cos_t[k] = c1 / qr
            sin_t[k] = c2 / qr
        end
        u0[k] = project_meridional_param(curve.cps, curve.degree, curve.knots, qz, qr)
        pt0 = _eval_bspline_curve(Val(2), curve.cps, u0[k], curve.degree, curve.knots)
        z_off[k] = qz - pt0[1]
        r_off[k] = qr - pt0[2]
    end
    c_emb = ffd2_blk === nothing ? nothing :
            embed_points(ffd2_blk, copy(curve.cps); check_residual = false)
    return _AutoAxisymmetricBoundary{Float64}(
        cs, curve, c_emb, local_idx, u0, cos_t, sin_t, on_axis, block_idx_2d,
        false, Int[], Float64[], Int[], Float64[], 0.0, true, z_off, r_off
    )
end

function _build_zone_axisym_boundaries(
        cfg::DeformationConfig,
        zone::UnstructuredZone{Float64},
        X_surf0::Matrix{Float64},
        v2s::Dict{Int, Int},
        ffd_2d::Union{Nothing, NestedFFDTree{2, Float64}},
        mp_patches::Vector{String};
        zc::Union{Nothing, MeshZoneConfig} = nothing,
        mov_local::Vector{Int} = Int[],
        slides::Vector{_AutoEndwallSlide{Float64}} = _AutoEndwallSlide{Float64}[],
        block_idx_2d::Int = 1
)::Vector{_AutoAxisymmetricBoundary{Float64}}
    bnds = _AutoAxisymmetricBoundary{Float64}[]
    cs = cfg.mesh.coordinate_system
    cs isa CylindricalCoordSystem || return bnds

    origin = SVector{3, Float64}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))
    ffd2_blk = ffd_2d === nothing ? nothing : ffd_2d.nodes[block_idx_2d].block
    mp_here = _resolve_zone_patch_names(zone, mp_patches)

    # 1. Endwall 2D-FFD follow for disconnected endwalls (e.g. shrouded rotor tips,
    # cantilevered hubs), non-sliding :fixed endwalls, and any periodic-edge endwall
    # vertices not already moved by `_AutoEndwallSlide` or `_SpanwiseEndwallMap`.
    tc = cfg.ffd === nothing ? nothing : cfg.ffd.turbomachinery
    if ffd2_blk !== nothing && tc !== nothing && !isempty(tc.endwall_patches)
        zc_eff = if zc !== nothing
            zc
        else
            zidx = findfirst(z -> z.name == zone.name, cfg.mesh.zones)
            zidx === nothing ? nothing : cfg.mesh.zones[zidx]
        end
        if zc_eff !== nothing
            explicit_ew_specs = String[]
            for sc in cfg.surface_constraints
                sc.kind === :endwall_projection &&
                    append!(explicit_ew_specs, sc.patch_names)
            end
            exp_ew_here = Set{String}(_resolve_zone_patch_names(zone, explicit_ew_specs))
            ew_here = String[p
                             for p in _resolve_zone_patch_names(zone, tc.endwall_patches)
                             if !(p in exp_ew_here)]
            if !isempty(ew_here)
                ew_set_all = Set{String}(ew_here)
                mp_set_all = Set{String}(mp_here)
                mov_set = Set{Int}(mov_local)
                slide_covered = Set{Int}()
                for sl in slides
                    for i in eachindex(sl.endwall_local_indices)
                        (sl.is_blade_junction[i] || sl.is_fixed[i]) && continue
                        push!(slide_covered, sl.endwall_local_indices[i])
                    end
                end
                other_vol_set = Set{Int}()
                mp_vol_set = Set{Int}()
                for p in zc_eff.patches
                    haskey(zone.patches, p.name) || continue
                    if p.name in mp_set_all
                        union!(mp_vol_set, zone.patches[p.name].face_nodes)
                        continue
                    end
                    (p.name in ew_set_all || p.role === :moving || p.role === :periodic ||
                     p.role === :internal) &&
                        continue
                    union!(other_vol_set, zone.patches[p.name].face_nodes)
                end
                seen_vol = Set{Int}()
                for (label, pnames) in _extract_endwall_groups(zone, cs, ew_here)
                    v_set = Set{Int}()
                    for pname in pnames
                        union!(v_set, zone.patches[pname].face_nodes)
                    end
                    setdiff!(v_set, seen_vol)
                    isempty(v_set) && continue
                    union!(seen_vol, v_set)
                    vol_idx = sort!(collect(v_set))
                    follow_loc = Int[]
                    for vi in vol_idx
                        haskey(v2s, vi) || continue
                        (vi in other_vol_set || vi in mp_vol_set) && continue
                        si = v2s[vi]
                        (si in mov_set || si in slide_covered) && continue
                        push!(follow_loc, si)
                    end
                    isempty(follow_loc) && continue
                    bnd = _make_axisym_boundary(
                        cs, origin, e1, e2, e3, ffd2_blk, zone.coords, X_surf0,
                        vol_idx, follow_loc, "$(zone.name)_ew_follow_$(label)";
                        block_idx_2d = block_idx_2d
                    )
                    bnd !== nothing && push!(bnds, bnd)
                end
            end
        end
    end

    # 2. Explicit axisymmetric inlet/outlet / mixing-plane boundaries.
    zc_mp = zc !== nothing ? zc :
    begin
        zidx = findfirst(z -> z.name == zone.name, cfg.mesh.zones)
        zidx === nothing ? nothing : cfg.mesh.zones[zidx]
    end
    pitch_mp = (zc_mp !== nothing && zc_mp.periodicity isa RotationalPeriodicityConfig) ?
               (2.0 * π / zc_mp.periodicity.n_blades) : 0.0
    for pname in mp_here
        vol_idx = sort!(unique(zone.patches[pname].face_nodes))
        local_idx = Int[v2s[vi] for vi in vol_idx if haskey(v2s, vi)]
        bnd0 = _make_axisym_boundary(
            cs, origin, e1, e2, e3, ffd2_blk, zone.coords, X_surf0,
            vol_idx, local_idx, "$(zone.name)_$(pname)";
            block_idx_2d = block_idx_2d
        )
        bnd0 === nothing && continue
        # Collect hub/shroud mixing-plane rings from zone slides for clean free-theta absorption.
        loc_set = Set{Int}(local_idx)
        h_loc = Int[]
        h_t0 = Float64[]
        s_loc = Int[]
        s_t0 = Float64[]
        for sl in slides
            r_mean = 0.0
            n_r = 0
            ring_pairs = Tuple{Float64, Int}[]
            for i in eachindex(sl.endwall_local_indices)
                si = sl.endwall_local_indices[i]
                (si in loc_set && sl.is_mp_ring[i]) || continue
                d = SVector{3, Float64}(X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]) -
                    origin
                r_mean += hypot(dot(d, e1), dot(d, e2))
                n_r += 1
                push!(ring_pairs, (atan(dot(d, e2), dot(d, e1)), si))
            end
            isempty(ring_pairs) && continue
            sort!(ring_pairs; by = first)
            if isempty(h_loc)
                for (t_v, si) in ring_pairs
                    push!(h_t0, t_v)
                    push!(h_loc, si)
                end
            else
                # Ensure lower-radius ring is hub and higher-radius ring is shroud.
                d0 = SVector{3, Float64}(
                    X_surf0[1, h_loc[1]], X_surf0[2, h_loc[1]], X_surf0[3, h_loc[1]]
                ) - origin
                r_prev = hypot(dot(d0, e1), dot(d0, e2))
                if (r_mean / n_r) < r_prev
                    s_loc, s_t0 = h_loc, h_t0
                    h_loc = Int[p[2] for p in ring_pairs]
                    h_t0 = Float64[p[1] for p in ring_pairs]
                else
                    for (t_v, si) in ring_pairs
                        push!(s_t0, t_v)
                        push!(s_loc, si)
                    end
                end
            end
        end
        p_u0 = eval_meridional_curve(bnd0.curve0, 0.0)
        p_u1 = eval_meridional_curve(bnd0.curve0, 1.0)
        u_h2s = p_u1[2] >= p_u0[2]
        bnd = _AutoAxisymmetricBoundary{Float64}(
            bnd0.cs, bnd0.curve0, bnd0.curve_cp_emb, bnd0.local_indices, bnd0.u_init,
            bnd0.cos_theta, bnd0.sin_theta, bnd0.on_axis, bnd0.block_idx_2d,
            true, h_loc, h_t0, s_loc, s_t0, pitch_mp, u_h2s, bnd0.z_off, bnd0.r_off
        )
        push!(bnds, bnd)
    end
    return bnds
end

function _build_auto_endwall_constraints(
        cfg::DeformationConfig,
        mesh::DeformableMesh{Float64},
        zone_v2s::Vector{Dict{Int, Int}}
)
    n_z = n_zones(mesh)
    surf_ew = AbstractBoundaryConstraint[]
    post_vol_ew = [EndwallProjectionConstraint{Float64}[] for _ in 1:n_z]
    tc = cfg.ffd === nothing ? nothing : cfg.ffd.turbomachinery
    (tc === nothing || isempty(tc.endwall_patches)) && return (surf_ew, post_vol_ew)

    cs = cfg.mesh.coordinate_system
    cs isa CylindricalCoordSystem || throw(
        ConfigError(
        "`turbomachinery.endwall_patches` requires `mesh.coordinate_system.type: cylindrical`."
    )
    )
    origin = SVector{3, Float64}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))

    explicit_ew_specs = String[]
    for sc in cfg.surface_constraints
        if sc.kind === :endwall_projection
            append!(explicit_ew_specs, sc.patch_names)
        end
    end

    for iz in 1:n_z
        zone = mesh.zones[iz]
        explicit_ew_patches = Set{String}(_resolve_zone_patch_names(zone, explicit_ew_specs))
        ew_here = String[p
                         for p in _resolve_zone_patch_names(zone, tc.endwall_patches)
                         if !(p in explicit_ew_patches)]
        isempty(ew_here) && continue

        hub_patches = String[]
        shroud_patches = String[]
        ambig_patches = String[]
        for pname in ew_here
            lp = lowercase(pname)
            if occursin("shroud", lp) || occursin("casing", lp)
                push!(shroud_patches, pname)
            elseif occursin("hub", lp) || occursin("root", lp)
                push!(hub_patches, pname)
            else
                push!(ambig_patches, pname)
            end
        end

        if !isempty(ambig_patches)
            if length(ambig_patches) >= 2 && isempty(hub_patches) && isempty(shroud_patches)
                means = Pair{String, Float64}[]
                for pname in ambig_patches
                    ns = unique(zone.patches[pname].face_nodes)
                    r_sum = 0.0
                    for vi in ns
                        d = SVector{3, Float64}(
                            zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi]
                        ) - origin
                        r_sum += hypot(dot(d, e1), dot(d, e2))
                    end
                    push!(means, pname => r_sum / max(1, length(ns)))
                end
                r_mid = 0.5 * (minimum(last, means) + maximum(last, means))
                for (pname, rm) in means
                    if rm <= r_mid
                        push!(hub_patches, pname)
                    else
                        push!(shroud_patches, pname)
                    end
                end
            else
                append!(hub_patches, ambig_patches)
            end
        end

        groups = Tuple{String, Vector{String}}[]
        !isempty(hub_patches) && push!(groups, ("hub", hub_patches))
        !isempty(shroud_patches) && push!(groups, ("shroud", shroud_patches))

        seen_vol = Set{Int}()
        v2s = zone_v2s[iz]
        role_by_name = Dict{String, Symbol}(
            p.name => p.role for p in cfg.mesh.zones[iz].patches
        )
        for (label, pnames) in groups
            v_set = Set{Int}()
            dirichlet_set = Set{Int}()
            for pname in pnames
                fn = zone.patches[pname].face_nodes
                union!(v_set, fn)
                if get(role_by_name, pname, :free) in (:fixed, :moving)
                    union!(dirichlet_set, fn)
                end
            end
            setdiff!(v_set, seen_vol)
            setdiff!(dirichlet_set, seen_vol)
            isempty(v_set) && continue
            union!(seen_vol, v_set)
            vol_idx = sort!(collect(v_set))
            curve = _fit_meridional_group_curve(
                zone.coords, cs, vol_idx, "$(zone.name)_$(label)"
            )
            # Only enforce post-IDWarp volume projection on :fixed/:moving endwall
            # patches; slamming :free endwalls without moving interior boundary-layer
            # cells causes cell inversion.
            if !isempty(dirichlet_set)
                pv_idx = sort!(collect(dirichlet_set))
                push!(
                    post_vol_ew[iz],
                    EndwallProjectionConstraint(
                        "auto_ew_vol_$(zone.name)_$(label)", cs, pv_idx, curve
                    )
                )
            end
            # Surface junction constraints pin :moving blade-endwall intersection nodes
            # (`v2s` contains only :moving/:fixed surface vertices) before IDWarp.
            if n_z == 1
                s_idx = Int[v2s[vi] for vi in vol_idx if haskey(v2s, vi)]
                if !isempty(s_idx)
                    push!(
                        surf_ew,
                        EndwallProjectionConstraint(
                            "auto_ew_surf_$(zone.name)_$(label)", cs, s_idx, curve
                        )
                    )
                end
            end
        end
    end
    return (surf_ew, post_vol_ew)
end

function _build_zone_3d_embeddings(
        ffd_tree::NestedFFDTree{3, Float64},
        X_surf0::Matrix{Float64},
        mov_local::Vector{Int};
        ffd_cfg::Union{Nothing, FFDConfig} = nothing,
        zone::Union{Nothing, UnstructuredZone{Float64}} = nothing,
        s2v::Union{Nothing, Vector{Int}} = nothing
)
    nodes = ffd_tree.nodes
    nb = length(nodes)
    pt_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    par_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    isempty(mov_local) && return (pt_embs, par_embs)

    # Build optional per-block explicit target zone/patch filters and container-only flags.
    b3_cfgs = ffd_cfg === nothing ? FFDBlockConfig[] :
              FFDBlockConfig[b for b in ffd_cfg.blocks if b.dim == 3]
    is_container = length(b3_cfgs) == nb ? Bool[b.container_only for b in b3_cfgs] :
                   falses(nb)
    has_explicit_filter = length(b3_cfgs) == nb &&
                          any(
        b -> !isempty(b.target_zones) || !isempty(b.target_patches) || b.container_only,
        b3_cfgs
    )
    if has_explicit_filter && zone !== nothing && s2v !== nothing
        # Restrict each vertex to non-container blocks whose target_zones/target_patches match.
        block_zone_ok = Bool[isempty(b.target_zones) || (zone.name in b.target_zones)
                             for b in b3_cfgs]
        block_patch_sets = Vector{Union{Nothing, Set{Int}}}(nothing, nb)
        for nid in 1:nb
            is_container[nid] && continue
            b = b3_cfgs[nid]
            if !isempty(b.target_patches)
                pnames = _resolve_zone_patch_names(zone, b.target_patches)
                vset = Set{Int}()
                for pn in pnames
                    union!(vset, zone.patches[pn].face_nodes)
                end
                block_patch_sets[nid] = vset
            end
        end
        depths = _nested_3d_depths(ffd_tree)
        boxes = [_node_aabb_3d(n) for n in nodes]
        assigned = [Int[] for _ in 1:nb]
        for si in mov_local
            vi = s2v[si]
            x1, x2, x3 = X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]
            # Prefer explicitly targeted matching blocks; fall back to unfiltered AABB blocks.
            best_nid = 0
            best_depth = -1
            best_vol = Inf
            best_explicit = false
            for nid in 1:nb
                is_container[nid] && continue
                block_zone_ok[nid] || continue
                pset = block_patch_sets[nid]
                is_exp = !isempty(b3_cfgs[nid].target_zones) || pset !== nothing
                if pset !== nothing && !(vi in pset)
                    continue
                end
                if is_exp
                    if !best_explicit || depths[nid] > best_depth ||
                       (depths[nid] == best_depth && boxes[nid][3] < best_vol)
                        best_nid = nid
                        best_depth = depths[nid]
                        best_vol = boxes[nid][3]
                        best_explicit = true
                    end
                elseif !best_explicit
                    bmin, bmax, vol = boxes[nid]
                    inside = (bmin[1] <= x1 <= bmax[1]) &&
                             (bmin[2] <= x2 <= bmax[2]) &&
                             (bmin[3] <= x3 <= bmax[3])
                    if inside && (depths[nid] > best_depth ||
                        (depths[nid] == best_depth && vol < best_vol))
                        best_nid = nid
                        best_depth = depths[nid]
                        best_vol = vol
                    end
                end
            end
            best_nid > 0 && push!(assigned[best_nid], si)
        end
        for nid in 1:nb
            idxs = assigned[nid]
            isempty(idxs) && continue
            Xm = X_surf0[:, idxs]
            pt_embs[nid] = embed_points(
                nodes[nid].block, Xm; point_indices = idxs, check_residual = false
            )
            pid = nodes[nid].parent_idx
            if pid > 0
                par_embs[nid] = embed_points(
                    nodes[pid].block, Xm; point_indices = idxs, check_residual = false
                )
            end
        end
        return (pt_embs, par_embs)
    end

    if nb == 1
        is_container[1] && return (pt_embs, par_embs)
        Xm0 = X_surf0[:, mov_local]
        pt_embs[1] = embed_points(
            nodes[1].block, Xm0; point_indices = mov_local, check_residual = false
        )
        return (pt_embs, par_embs)
    end

    depths = _nested_3d_depths(ffd_tree)
    boxes = [_node_aabb_3d(n) for n in nodes]
    fallback_nid = 0
    for nid in ffd_tree.eval_order
        if !is_container[nid]
            fallback_nid = nid
            break
        end
    end
    assigned = [Int[] for _ in 1:nb]
    for si in mov_local
        x1, x2, x3 = X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]
        best_nid = 0
        best_depth = -1
        best_vol = Inf
        for nid in 1:nb
            is_container[nid] && continue
            bmin, bmax, vol = boxes[nid]
            inside = (bmin[1] <= x1 <= bmax[1]) &&
                     (bmin[2] <= x2 <= bmax[2]) &&
                     (bmin[3] <= x3 <= bmax[3])
            if inside && (depths[nid] > best_depth ||
                (depths[nid] == best_depth && vol < best_vol))
                best_nid = nid
                best_depth = depths[nid]
                best_vol = vol
            end
        end
        target_nid = best_nid == 0 ? fallback_nid : best_nid
        target_nid > 0 && push!(assigned[target_nid], si)
    end

    for nid in 1:nb
        idxs = assigned[nid]
        isempty(idxs) && continue
        Xm = X_surf0[:, idxs]
        pt_embs[nid] = embed_points(
            nodes[nid].block, Xm; point_indices = idxs, check_residual = false
        )
        pid = nodes[nid].parent_idx
        if pid > 0
            par_embs[nid] = embed_points(
                nodes[pid].block, Xm; point_indices = idxs, check_residual = false
            )
        end
    end
    return (pt_embs, par_embs)
end

function _coords_to_2d(
        cs::AbstractCoordinateSystem,
        X_surf0::Matrix{Float64},
        mov_local::Vector{Int}
)::Matrix{Float64}
    n_pts = length(mov_local)
    out = Matrix{Float64}(undef, 2, n_pts)
    if cs isa CylindricalCoordSystem
        origin = SVector{3, Float64}(cs.origin)
        e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))
        @inbounds for (k, si) in enumerate(mov_local)
            d = SVector{3, Float64}(X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]) - origin
            out[1, k] = dot(d, e3)
            out[2, k] = hypot(dot(d, e1), dot(d, e2))
        end
    else
        @inbounds for (k, si) in enumerate(mov_local)
            out[1, k] = X_surf0[1, si]
            out[2, k] = X_surf0[2, si]
        end
    end
    return out
end

function _resolve_sc_node_indices(
        sc::SurfaceConstraintConfig,
        zone::UnstructuredZone{Float64},
        v2s::Dict{Int, Int}
)::Vector{Int}
    if !isempty(sc.node_indices)
        return copy(sc.node_indices)
    end
    idx_set = Set{Int}()
    for spec in sc.patch_names
        resolved = _resolve_zone_patch_names(zone, [spec])
        isempty(resolved) && throw(
            ConfigError("Surface constraint `$(sc.name)` references unknown patch `$spec`.")
        )
        pname = resolved[1]
        for gv in zone.patches[pname].face_nodes
            haskey(v2s, gv) || throw(
                ConfigError("Surface constraint `$(sc.name)` patch `$pname` has vertices outside the zone IDWarp surface (:moving/:fixed).")
            )
            push!(idx_set, v2s[gv])
        end
    end
    idxs = sort!(collect(idx_set))
    isempty(idxs) && throw(
        ConfigError("Surface constraint `$(sc.name)` resolved zero surface nodes.")
    )
    return idxs
end

function _build_turbo_surface_constraint(
        sc::SurfaceConstraintConfig,
        cfg::DeformationConfig,
        ffd_2d::Union{Nothing, NestedFFDTree{2, Float64}},
        mesh::DeformableMesh{Float64},
        zone_v2s::Vector{Dict{Int, Int}}
)::AbstractBoundaryConstraint
    cs = cfg.mesh.coordinate_system
    cs isa CylindricalCoordSystem || throw(
        ConfigError("Surface constraint `$(sc.name)` (`:$(sc.kind)`) requires a cylindrical coordinate system.")
    )
    ffd_2d !== nothing || throw(
        ConfigError("Surface constraint `$(sc.name)` (`:$(sc.kind)`) requires a 2D `meridional_2d` FFD block.")
    )
    n_zones(mesh) == 1 || throw(
        ConfigError("`build_session` supports `:$(sc.kind)` constraint `$(sc.name)` only on single-zone meshes (got $(n_zones(mesh)) zones).")
    )
    nidx = _resolve_sc_node_indices(sc, mesh.zones[1], zone_v2s[1])
    ffd2d_block = ffd_2d.nodes[1].block
    if sc.kind === :endwall_projection
        side = any(p -> occursin("shroud", lowercase(p)), sc.patch_names) ? :shroud : :hub
        return EndwallProjectionConstraint(sc.name, cs, nidx, ffd2d_block; side = side)
    else
        tc = cfg.ffd === nothing ? nothing : cfg.ffd.turbomachinery
        (tc !== nothing && size(tc.mixing_plane_uv, 2) >= 2) || throw(
            ConfigError("`mixing_plane` constraint `$(sc.name)` requires `ffd.turbomachinery.mixing_plane_uv` with >= 2 points.")
        )
        return MixingPlaneConstraint(
            sc.name, cs, nidx, ffd2d_block, copy(tc.mixing_plane_uv))
    end
end

function _build_zone_symmetry(mc::MeshConfig, zc::MeshZoneConfig)
    per = if zc.periodicity isa RotationalPeriodicityConfig
        cs = mc.coordinate_system
        cs isa CylindricalCoordSystem ||
            throw(ConfigError("Rotational periodicity requires cylindrical coordinate system."))
        RotationalPeriodicity(cs.origin, cs.axis, zc.periodicity.n_blades)
    elseif zc.periodicity isa TranslationalPeriodicityConfig
        TranslationalPeriodicity(
            zc.periodicity.pitch_vector;
            window_periods = zc.periodicity.window_periods
        )
    else
        NoSymmetry{3}()
    end

    if isempty(zc.symmetry_planes)
        return per
    end
    origins = SVector{3, Float64}[sp.origin for sp in zc.symmetry_planes]
    normals = SVector{3, Float64}[sp.normal for sp in zc.symmetry_planes]
    refl = PlanarReflectionSymmetry(origins, normals)
    return per isa NoSymmetry ? refl : CompositeSymmetryGroup(refl, per)
end

function _extract_zone_idwarp_surface(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig,
        ew_patches::Vector{String} = String[],
        mp_patches::Vector{String} = String[]
)
    # Include :moving, :fixed, AND any configured `turbomachinery.endwall_patches` /
    # `mixing_plane_patches` inside the Dirichlet surface so disconnected endwalls and
    # axisymmetric inlet/outlet boundaries stay locked on exact meridional curves while
    # blade-attached endwalls can slide via 2D EndwallIDW.
    ew_set = Set{String}(_resolve_zone_patch_names(zone, ew_patches))
    mp_set = Set{String}(_resolve_zone_patch_names(zone, mp_patches))
    surf_patches = String[p.name
                          for p in zc.patches
                          if p.role !== :internal &&
                                 (p.role in (:moving, :fixed) || p.name in ew_set ||
                                  p.name in mp_set) && haskey(zone.patches, p.name)]
    if isempty(surf_patches)
        internal_set = Set{String}(p.name for p in zc.patches if p.role === :internal)
        surf_patches = sort!(String[k for k in keys(zone.patches) if !(k in internal_set)])
    end
    node_set = Set{Int}()
    tris_list = NTuple{3, Int}[]
    quads_list = NTuple{4, Int}[]
    for pname in surf_patches
        patch = zone.patches[pname]
        for f in 1:n_faces(patch)
            v = patch_face_vertices(patch, f)
            for idx in v
                push!(node_set, idx)
            end
            if length(v) == 3
                push!(tris_list, (v[1], v[2], v[3]))
            elseif length(v) == 4
                push!(quads_list, (v[1], v[2], v[3], v[4]))
            end
        end
    end
    s2v = sort!(collect(node_set))
    v2s = Dict{Int, Int}(vi => si for (si, vi) in enumerate(s2v))
    x_surf0 = zone.coords[:, s2v]
    tris = Matrix{Int}(undef, 3, length(tris_list))
    for (f, t) in enumerate(tris_list)
        tris[1, f], tris[2, f], tris[3, f] = v2s[t[1]], v2s[t[2]], v2s[t[3]]
    end
    quads = Matrix{Int}(undef, 4, length(quads_list))
    for (f, q) in enumerate(quads_list)
        quads[1, f], quads[2, f], quads[3, f], quads[4, f] = v2s[q[1]], v2s[q[2]],
        v2s[q[3]], v2s[q[4]]
    end

    mov_set = Set{Int}()
    fix_set = Set{Int}()
    has_non_ew_mov = any(
        p -> p.role === :moving && !(p.name in ew_set) && !(p.name in mp_set) &&
             haskey(zone.patches, p.name),
        zc.patches
    )
    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        if p.role === :moving
            if !has_non_ew_mov || (!(p.name in ew_set) && !(p.name in mp_set))
                union!(mov_set, zone.patches[p.name].face_nodes)
            end
        elseif p.role === :fixed
            union!(fix_set, zone.patches[p.name].face_nodes)
        end
    end
    mov_local = Int[si
                    for (si, vi) in enumerate(s2v) if (vi in mov_set) && !(vi in fix_set)]
    return s2v, v2s, x_surf0, tris, quads, mov_local
end

function _build_zone_tm_smooth_spec(
        mc::MeshConfig,
        zc::MeshZoneConfig,
        zone::UnstructuredZone{Float64},
        ew_patches::AbstractVector{String},
        mp_patches::AbstractVector{String},
        symmetry
)::Union{Nothing, _ZoneTMSmoothSpec}
    mc.coordinate_system isa CylindricalCoordSystem || return nothing
    cs = mc.coordinate_system::CylindricalCoordSystem
    orig = SVector{3, Float64}(cs.origin)
    e1, e2, e3 = orthonormal_frame(SVector{3, Float64}(cs.axis))

    ew_set = Set{String}(_resolve_zone_patch_names(zone, collect(String, ew_patches)))
    mp_set = Set{String}(_resolve_zone_patch_names(zone, collect(String, mp_patches)))

    blade_set = Set{Int}()
    fixed_set = Set{Int}()
    ew_patch_infos = Tuple{String, Vector{Int}, Float64}[]
    mp_set_verts = Set{Int}()
    per_pairs = Tuple{Vector{Int}, Vector{Int}}[]
    visited_per = Set{String}()

    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        patch = zone.patches[p.name]
        if p.name in ew_set
            pverts = sort!(unique(patch.face_nodes))
            isempty(pverts) && continue
            rsum = 0.0
            for v in pverts
                rsum += _cf_to_cyl(node_coord(zone, v), orig, e1, e2, e3)[2]
            end
            push!(ew_patch_infos, (p.name, pverts, rsum / length(pverts)))
        elseif p.name in mp_set
            for v in patch.face_nodes
                push!(mp_set_verts, v)
            end
        elseif p.role === :moving
            for v in patch.face_nodes
                push!(blade_set, v)
            end
        elseif p.role === :fixed
            for v in patch.face_nodes
                push!(fixed_set, v)
            end
        elseif p.role === :periodic && !(p.name in visited_per) && !isempty(p.partner) &&
               haskey(zone.patches, p.partner)
            push!(visited_per, p.name)
            push!(visited_per, p.partner)
            push!(
                per_pairs,
                (sort!(unique(patch.face_nodes)),
                    sort!(unique(zone.patches[p.partner].face_nodes)))
            )
        end
    end

    isempty(blade_set) && return nothing
    length(ew_patch_infos) >= 2 || return nothing

    hub_set = Set{Int}()
    shroud_set = Set{Int}()
    if length(ew_patch_infos) == 2
        # Deterministic tie-breaking when Hub and Shroud share equal mean radius
        ord = sortperm(ew_patch_infos; by = info -> (info[3], info[1]))
        for v in ew_patch_infos[ord[1]][2]
            push!(hub_set, v)
        end
        for v in ew_patch_infos[ord[2]][2]
            push!(shroud_set, v)
        end
    else
        mean_r_ew = sum(info[3] for info in ew_patch_infos) / length(ew_patch_infos)
        for (_, pverts, mr) in ew_patch_infos
            target = mr <= mean_r_ew ? hub_set : shroud_set
            for v in pverts
                push!(target, v)
            end
        end
        if isempty(hub_set) || isempty(shroud_set)
            ord = sortperm(ew_patch_infos; by = info -> (info[3], info[1]))
            empty!(hub_set)
            empty!(shroud_set)
            for v in ew_patch_infos[ord[1]][2]
                push!(hub_set, v)
            end
            for k in 2:length(ord), v in ew_patch_infos[ord[k]][2]

                push!(shroud_set, v)
            end
        end
    end
    (isempty(hub_set) || isempty(shroud_set)) && return nothing

    blade_verts = sort!(collect(blade_set))
    fixed_verts = sort!(collect(fixed_set))
    hub_verts = sort!(collect(hub_set))
    shroud_verts = sort!(collect(shroud_set))
    inlet_verts = sort!(collect(mp_set_verts))
    n_blades = symmetry isa RotationalPeriodicity ? symmetry.n_blades : 0

    return _ZoneTMSmoothSpec(
        blade_verts, fixed_verts, hub_verts, shroud_verts, inlet_verts, Int[],
        per_pairs, n_blades
    )
end

function _build_zone_stage(
        mc::MeshConfig, zc::MeshZoneConfig, zone::UnstructuredZone{Float64},
        iw_opts::IDWarpOptions{Float64}, extractor::AbstractRotationExtractor,
        ew_patches::Vector{String} = String[],
        mp_patches::Vector{String} = String[]
)
    s2v, v2s, x_surf0, tris, quads, mov_local = _extract_zone_idwarp_surface(
        zone, zc, ew_patches, mp_patches
    )
    n_s = size(x_surf0, 2)
    areas = zeros(Float64, n_s)
    normals = fill(SVector{3, Float64}(0.0, 0.0, 0.0), n_s)
    compute_surface_areas_and_normals!(areas, normals, x_surf0, tris, quads)
    mirror_planes = Tuple(
        (sp.origin, sp.normal) for sp in zc.symmetry_planes
    )
    conn = build_rotation_connectivity(x_surf0, tris, quads; mirror_planes = mirror_planes)
    sym = _build_zone_symmetry(mc, zc)
    topo = build_idwarp_topology(
        x_surf0, areas, s2v, n_nodes(zone); options = iw_opts, symmetry = sym
    )
    stage = ZoneDeformationStage(zone.coords, x_surf0, topo, conn, extractor)
    return stage, s2v, v2s, mov_local
end

function _sv3(v::Vector{Float64})::SVector{3, Float64}
    return SVector{3, Float64}(v[1], v[2], v[3])
end

function _find_owning_zone(mesh::DeformableMesh, patches::Vector{String}, cname::String)::Int
    matches = Int[]
    for (iz, z) in enumerate(mesh.zones)
        if all(p -> haskey(z.patches, p), patches)
            push!(matches, iz)
        end
    end
    if isempty(matches)
        throw(
            ConfigError(
            "Constraint `$cname` patches $(patches) do not all belong to a single mesh zone."
        )
        )
    elseif length(matches) > 1
        znames = [mesh.zones[i].name for i in matches]
        throw(
            ConfigError(
            "Constraint `$cname` patches $(patches) match multiple mesh zones ambiguously: $(znames)."
        )
        )
    end
    return matches[1]
end

function _require_constraint_fields(
        cc::GeometricConstraintConfig{Float64},
        n_pts::Int,
        n_grid::Int,
        require_dir::Bool
)
    if length(cc.points) < n_pts
        throw(
            ConfigError(
            "Constraint `$(cc.name)` (`:$(cc.type)`) requires at least $n_pts point(s); got $(length(cc.points))."
        )
        )
    end
    if length(cc.grid_samples) < n_grid
        throw(
            ConfigError(
            "Constraint `$(cc.name)` (`:$(cc.type)`) requires at least $n_grid grid_samples entry(ies); got $(length(cc.grid_samples))."
        )
        )
    end
    if require_dir && length(cc.projection_dir) != 3
        throw(
            ConfigError(
            "Constraint `$(cc.name)` (`:$(cc.type)`) requires a 3-element `projection_dir`; got length $(length(cc.projection_dir))."
        )
        )
    end
    for (k, p) in enumerate(cc.points)
        if length(p) != 3
            throw(
                ConfigError(
                "Constraint `$(cc.name)` point[$k] must have 3 coordinates; got $(length(p))."
            )
            )
        end
    end
    return nothing
end

function _validate_session_config_and_indices(
        cfg::DeformationConfig,
        ffd_tree,
        ffd_2d,
        scs_vec::Vector{AbstractBoundaryConstraint},
        stages
)
    if cfg.idwarp !== nothing && cfg.idwarp.endwall_follow !== nothing &&
       cfg.idwarp.endwall_follow.mode === :idw_2d
        throw(
            ConfigError(
            "`build_session` does not yet support `idwarp.endwall_follow.mode: idw_2d`."
        )
        )
    end
    for sc in cfg.surface_constraints
        if !(sc.kind in
             (:mirrored_cp, :plane_projection, :endwall_projection, :mixing_plane))
            throw(
                ConfigError(
                "`build_session` does not yet support surface constraint `$(sc.name)` of kind `:$(sc.kind)`."
            )
            )
        end
    end
    has_any_ffd = ffd_tree !== nothing || ffd_2d !== nothing
    if !has_any_ffd
        if !isempty(cfg.design_variables)
            throw(
                ConfigError(
                "`build_session` requires an `ffd` block when `design_variables` are configured."
            )
            )
        end
        for sc in scs_vec
            if sc isa MirroredCPConstraint
                throw(
                    ConfigError(
                    "`build_session` requires an `ffd` block for `mirrored_cp` constraint `$(sc.name)`."
                )
                )
            end
        end
    else
        n_cp_tot = ffd_tree !== nothing ?
                   sum(size(n.base_cp_flat, 2) for n in ffd_tree.nodes) :
                   sum(size(n.base_cp_flat, 2) for n in ffd_2d.nodes)
        for dv in cfg.design_variables
            if !all(i -> 1 <= i <= n_cp_tot, dv.target_indices)
                throw(
                    ConfigError(
                    "Design variable `$(dv.name)` has target_indices outside 1:$n_cp_tot."
                )
                )
            end
        end
        for sc in scs_vec
            if sc isa MirroredCPConstraint
                if !all(i -> 1 <= i <= n_cp_tot, sc.src_indices) ||
                   !all(i -> 1 <= i <= n_cp_tot, sc.mirror_indices) ||
                   !all(i -> 1 <= i <= n_cp_tot, sc.clamped_indices)
                    throw(
                        ConfigError(
                        "Surface constraint `$(sc.name)` has control-point indices outside 1:$n_cp_tot."
                    )
                    )
                end
            end
        end
    end
    for sc in scs_vec
        if sc isa PlaneProjectionConstraint || sc isa EndwallProjectionConstraint ||
           sc isa MixingPlaneConstraint
            if length(stages) != 1
                throw(
                    ConfigError(
                    "`build_session` supports surface constraint `$(sc.name)` only on single-zone meshes (got $(length(stages)) zones)."
                )
                )
            end
            n_surf = size(stages[1].X_surf0, 2)
            if !all(i -> 1 <= i <= n_surf, sc.node_indices)
                throw(
                    ConfigError(
                    "Surface constraint `$(sc.name)` has node_indices outside 1:$n_surf."
                )
                )
            end
        end
    end
    return nothing
end

function _map_ordered_points_to_vertices(
        coords::Matrix{Float64},
        pts::Vector{SVector{3, Float64}},
        cname::String
)::Vector{Int}
    n_v = size(coords, 2)
    vidx = Int[]
    for q in pts
        best_i = 0
        best_d2 = Inf
        @inbounds for i in 1:n_v
            dx = coords[1, i] - q[1]
            dy = coords[2, i] - q[2]
            dz = coords[3, i] - q[3]
            d2 = dx * dx + dy * dy + dz * dz
            if d2 < best_d2
                best_d2 = d2
                best_i = i
            end
        end
        if best_i > 0 && (isempty(vidx) || vidx[end] != best_i)
            push!(vidx, best_i)
        end
    end
    length(vidx) >= 3 || throw(
        ConfigError(
        "Constraint `$cname` (`:menger_curvature_sq`) mapped to $(length(vidx)) unique ordered vertex(ices); at least 3 are required."
    )
    )
    for k in 2:(length(vidx) - 1)
        if vidx[k - 1] == vidx[k + 1]
            throw(
                ConfigError(
                "Constraint `$cname` (`:menger_curvature_sq`) contains degenerate back-and-forth triplet ($(vidx[k - 1]), $(vidx[k]), $(vidx[k + 1]))."
            )
            )
        end
    end
    return vidx
end

function _resolve_menger_points(
        cc::GeometricConstraintConfig{Float64},
        ref_reg::RefGeometryRegistry
)::Vector{SVector{3, Float64}}
    if !isempty(cc.curve_ref)
        haskey(ref_reg.items, cc.curve_ref) || throw(
            ConfigError(
            "Constraint `$(cc.name)` (`:menger_curvature_sq`) references unknown curve_ref `$(cc.curve_ref)`."
        )
        )
        item = ref_reg.items[cc.curve_ref]
        if !(item isa RefCurve) || !(item.curve isa AbstractVector)
            throw(
                ConfigError(
                "Constraint `$(cc.name)` (`:menger_curvature_sq`) curve_ref `$(cc.curve_ref)` must be a polyline `RefCurve`."
            )
            )
        end
        pts = SVector{3, Float64}[SVector{3, Float64}(p[1], p[2], p[3]) for p in item.curve]
        length(pts) >= 3 || throw(
            ConfigError(
            "Constraint `$(cc.name)` (`:menger_curvature_sq`) curve_ref `$(cc.curve_ref)` must have >= 3 points."
        )
        )
        return pts
    elseif length(cc.points) >= 3
        for (k, p) in enumerate(cc.points)
            length(p) == 3 || throw(
                ConfigError(
                "Constraint `$(cc.name)` point[$k] must have 3 coordinates; got $(length(p))."
            )
            )
        end
        return SVector{3, Float64}[_sv3(p) for p in cc.points]
    else
        throw(
            ConfigError(
            "`build_session` requires `menger_curvature_sq` (`$(cc.name)`) to specify either a polyline `curve_ref` (>= 3 points) or at least 3 ordered `points`."
        )
        )
    end
end

function _build_single_constraint(
        cc::GeometricConstraintConfig{Float64},
        tm::SurfaceTriMesh{Float64},
        ref_reg::RefGeometryRegistry,
        threaded::Bool
)::AbstractGeometricConstraint
    t = cc.type
    if t === :thickness_0d
        _require_constraint_fields(cc, 1, 0, true)
        origins = [_sv3(p) for p in cc.points]
        return build_thickness_0d(
            cc.name, tm, origins, _sv3(cc.projection_dir);
            aggregation = cc.aggregation, ks_rho = cc.ks_rho,
            relative = cc.relative, sense = cc.sense
        )
    elseif t === :thickness_1d
        _require_constraint_fields(cc, 2, 1, true)
        return build_thickness_1d(
            cc.name, tm, _sv3(cc.points[1]), _sv3(cc.points[2]), cc.grid_samples[1],
            _sv3(cc.projection_dir);
            aggregation = cc.aggregation, ks_rho = cc.ks_rho,
            relative = cc.relative, sense = cc.sense
        )
    elseif t === :thickness_2d
        _require_constraint_fields(cc, 4, 2, true)
        return build_thickness_2d(
            cc.name, tm,
            _sv3(cc.points[1]), _sv3(cc.points[2]),
            _sv3(cc.points[3]), _sv3(cc.points[4]),
            cc.grid_samples[1], cc.grid_samples[2], _sv3(cc.projection_dir);
            aggregation = cc.aggregation, ks_rho = cc.ks_rho,
            relative = cc.relative, sense = cc.sense
        )
    elseif t === :gauss_volume
        return build_gauss_volume_constraint(
            cc.name, tm.coords0, tm.tris; relative = cc.relative
        )
    elseif t === :hexa_partial_volume
        _require_constraint_fields(cc, 4, 2, true)
        return build_hexa_partial_volume_constraint(
            cc.name, tm,
            _sv3(cc.points[1]), _sv3(cc.points[2]),
            _sv3(cc.points[3]), _sv3(cc.points[4]),
            cc.grid_samples[1], cc.grid_samples[2], _sv3(cc.projection_dir);
            relative = cc.relative
        )
    elseif t === :surface_area
        if !isempty(cc.projection_dir) && length(cc.projection_dir) != 3
            throw(
                ConfigError(
                "Constraint `$(cc.name)` (`:surface_area`) `projection_dir` must be empty or length 3."
            )
            )
        end
        pn = isempty(cc.projection_dir) ? nothing : _sv3(cc.projection_dir)
        return build_surface_area_constraint(
            cc.name, tm.coords0, tm.tris; proj_normal = pn, relative = cc.relative
        )
    elseif t === :menger_curvature_sq
        pts = _resolve_menger_points(cc, ref_reg)
        vidx = _map_ordered_points_to_vertices(tm.coords0, pts, cc.name)
        return build_menger_curvature_constraint(
            cc.name, tm.coords0, vidx;
            aggregation = cc.aggregation, ks_rho = cc.ks_rho, relative = cc.relative
        )
    elseif t === :obstacle_containment
        obs_tm = read_stl(cc.obstacle_file; scale = cc.obstacle_scale)
        return build_obstacle_containment_constraint(
            cc.name, tm.coords0, tm.tris, obs_tm;
            mode = cc.mode, min_clearance = cc.min_clearance,
            ks_rho = cc.ks_rho, normalize_ks = cc.normalize_ks, threaded = threaded
        )
    end
    throw(ConfigError("Unsupported constraint type `:$(t)` for `$(cc.name)`."))
end

function _build_session_constraints(
        cfg::DeformationConfig,
        mesh::DeformableMesh{Float64},
        zone_v2s::Vector{Dict{Int, Int}},
        ref_reg::RefGeometryRegistry,
        threaded::Bool
)
    cs = AbstractGeometricConstraint[]
    zone_ids = Int[]
    local_maps = Vector{Int}[]
    for cc in cfg.constraints
        iz = _find_owning_zone(mesh, cc.surface_patches, cc.name)
        tm, local_s2v = extract_surface_trimesh(mesh.zones[iz], cc.surface_patches)
        v2s = zone_v2s[iz]
        if !all(gv -> haskey(v2s, gv), local_s2v)
            throw(
                ConfigError(
                "Constraint `$(cc.name)` references patch vertices outside zone `$(mesh.zones[iz].name)` IDWarp surface (:moving/:fixed patches)."
            )
            )
        end
        lmap = Int[v2s[gv] for gv in local_s2v]
        push!(cs, _build_single_constraint(cc, tm, ref_reg, threaded))
        push!(zone_ids, iz)
        push!(local_maps, lmap)
    end
    return ConstraintSet(Tuple(cs)), zone_ids, local_maps
end
