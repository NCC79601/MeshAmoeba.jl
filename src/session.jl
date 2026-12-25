"""
    DeformationSession{T, F, D, S, P, C, F2}

End-to-end orchestration handle bundling validated YAML configuration, baseline/deformed
mesh state, reference geometry registry, optional 3D/2D FFD hierarchies, ordered design
variables and surface constraints, a multi-zone [`DeformationPipeline`](@ref), a
heterogeneous [`ConstraintSet`](@ref) with per-constraint zone/surface index maps, and
optional per-zone post-IDWarp axisymmetric endwall projection constraints.
"""
struct DeformationSession{T <: AbstractFloat, F, D <: Tuple, S <: Tuple, P, C <: Tuple, F2}
    config::DeformationConfig
    mesh::DeformableMesh{T}
    ref_geom::RefGeometryRegistry
    ffd_tree::F
    design_vars::D
    surface_constraints::S
    pipeline::P
    constraints::ConstraintSet{C}
    constraint_zone_ids::Vector{Int}
    constraint_local_maps::Vector{Vector{Int}}
    zone_s2v::Vector{Vector{Int}}
    n_dv::Int
    n_constraints::Int
    ffd_2d::F2
    post_volume_constraints::Vector{Vector{EndwallProjectionConstraint{T}}}
end

# Backward-compatible 13-argument constructor (defaults `ffd_2d = nothing` and empty
# `post_volume_constraints`).
function DeformationSession(
        config::DeformationConfig,
        mesh::DeformableMesh{T},
        ref_geom::RefGeometryRegistry,
        ffd_tree::F,
        design_vars::D,
        surface_constraints::S,
        pipeline::P,
        constraints::ConstraintSet{C},
        constraint_zone_ids::Vector{Int},
        constraint_local_maps::Vector{Vector{Int}},
        zone_s2v::Vector{Vector{Int}},
        n_dv::Int,
        n_constraints::Int
) where {T <: AbstractFloat, F, D <: Tuple, S <: Tuple, P, C <: Tuple}
    empty_pv = [EndwallProjectionConstraint{T}[] for _ in 1:n_zones(mesh)]
    return DeformationSession{T, F, D, S, P, C, Nothing}(
        config, mesh, ref_geom, ffd_tree, design_vars, surface_constraints, pipeline,
        constraints, constraint_zone_ids, constraint_local_maps, zone_s2v, n_dv,
        n_constraints, nothing, empty_pv
    )
end

# Backward-compatible 14-argument constructor (defaults empty `post_volume_constraints`).
function DeformationSession(
        config::DeformationConfig,
        mesh::DeformableMesh{T},
        ref_geom::RefGeometryRegistry,
        ffd_tree::F,
        design_vars::D,
        surface_constraints::S,
        pipeline::P,
        constraints::ConstraintSet{C},
        constraint_zone_ids::Vector{Int},
        constraint_local_maps::Vector{Vector{Int}},
        zone_s2v::Vector{Vector{Int}},
        n_dv::Int,
        n_constraints::Int,
        ffd_2d::F2
) where {T <: AbstractFloat, F, D <: Tuple, S <: Tuple, P, C <: Tuple, F2}
    empty_pv = [EndwallProjectionConstraint{T}[] for _ in 1:n_zones(mesh)]
    return DeformationSession{T, F, D, S, P, C, F2}(
        config, mesh, ref_geom, ffd_tree, design_vars, surface_constraints, pipeline,
        constraints, constraint_zone_ids, constraint_local_maps, zone_s2v, n_dv,
        n_constraints, ffd_2d, empty_pv
    )
end

function _apply_cp_constraints_tuple!(dP, ::Tuple{})
    return nothing
end
@inline function _apply_cp_constraints_tuple!(dP, scs::Tuple)
    sc = first(scs)
    sc isa MirroredCPConstraint && apply_cp_constraint!(dP, sc)
    return _apply_cp_constraints_tuple!(dP, Base.tail(scs))
end

@inline function _apply_surf_constraints_tuple!(X_s, ::Tuple{}, ::Any)
    return nothing
end
@inline function _apply_surf_constraints_tuple!(X_s, scs::Tuple, ffd2d_cp)
    sc = first(scs)
    if sc isa PlaneProjectionConstraint
        apply_surface_constraint!(X_s, sc)
    elseif sc isa EndwallProjectionConstraint
        if sc.side === :static
            apply_endwall_projection!(X_s, sc)
        elseif ffd2d_cp !== nothing
            cps_buf = zeros(eltype(X_s), 2, size(ffd2d_cp, 2))
            apply_endwall_projection!(X_s, sc, ffd2d_cp, cps_buf)
        end
    elseif sc isa MixingPlaneConstraint && ffd2d_cp !== nothing
        n_pts = size(sc.uv_samples, 2)
        q_buf = zeros(eltype(X_s), 2, n_pts)
        cps_buf = zeros(eltype(X_s), 2, n_pts)
        apply_mixing_plane_projection!(X_s, sc, ffd2d_cp, q_buf, cps_buf)
    end
    return _apply_surf_constraints_tuple!(X_s, Base.tail(scs), ffd2d_cp)
end

struct _SessionSurfMap{T <: AbstractFloat, D <: Tuple, S <: Tuple, F3, F2, CS}
    has_ffd::Bool
    P0::Matrix{T}
    cp_offsets::Vector{Int}
    n_cps::Vector{NTuple{3, Int}}
    clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}}
    dvs::D
    surf_constraints::S
    ffd_tree::F3
    zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}}
    zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}}
    ffd_2d::F2
    zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    coord_sys::CS
    mov_locals::Vector{Vector{Int}}
    P0_2d::Matrix{T}
    n_cp_2d::NTuple{2, Int}
    clamped_2d::NTuple{2, Tuple{Int, Int}}
    meridional_parents_3d::Vector{Int}
    child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    has_2d_parent::Bool
    spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}}
    endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}}
    axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}}
    zone_2d_block_idx::Vector{Int}
    swirl_preconditioning::Bool
    swirl_decay_zones::Vector{Bool}
    tm_specs::Vector{Union{Nothing, _ZoneTMSmoothSpec}}
    zone_3d_block_ids::Vector{Vector{Int}}
end

# DV-free geometry kernel struct so Enzyme compiles `_apply_geom_only!` once per
# `(T, S, F3, F2, CS)` regardless of how the design-variable tuple `D` varies.
struct _SessionGeomCore{T <: AbstractFloat, S <: Tuple, F3, F2, CS}
    has_ffd::Bool
    P0::Matrix{T}
    cp_offsets::Vector{Int}
    n_cps::Vector{NTuple{3, Int}}
    clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}}
    surf_constraints::S
    ffd_tree::F3
    zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}}
    zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}}
    ffd_2d::F2
    zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    coord_sys::CS
    mov_locals::Vector{Vector{Int}}
    P0_2d::Matrix{T}
    n_cp_2d::NTuple{2, Int}
    clamped_2d::NTuple{2, Tuple{Int, Int}}
    meridional_parents_3d::Vector{Int}
    child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    has_2d_parent::Bool
    spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}}
    endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}}
    axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}}
    zone_2d_block_idx::Vector{Int}
    swirl_preconditioning::Bool
    swirl_decay_zones::Vector{Bool}
    tm_specs::Vector{Union{Nothing, _ZoneTMSmoothSpec}}
    zone_3d_block_ids::Vector{Vector{Int}}
end

const _SessionSurfGeom{T <: AbstractFloat} = Union{_SessionSurfMap{T}, _SessionGeomCore{T}}

@inline function _geom_core(sm::_SessionSurfMap{T}) where {T <: AbstractFloat}
    return _SessionGeomCore(
        sm.has_ffd, sm.P0, sm.cp_offsets, sm.n_cps, sm.clamped_faces,
        sm.surf_constraints, sm.ffd_tree, sm.zone_pt_embs, sm.zone_par_embs,
        sm.ffd_2d, sm.zone_embs_2d, sm.coord_sys, sm.mov_locals,
        sm.P0_2d, sm.n_cp_2d, sm.clamped_2d, sm.meridional_parents_3d,
        sm.child3d_par_embs_2d, sm.has_2d_parent, sm.spanwise_maps,
        sm.endwall_slides, sm.axisym_boundaries, sm.zone_2d_block_idx,
        sm.swirl_preconditioning, sm.swirl_decay_zones, sm.tm_specs,
        sm.zone_3d_block_ids
    )
end

function _build_zone_3d_block_ids(
        ffd_tree, zone_pt_embs, zone_par_embs
)::Vector{Vector{Int}}
    n_z = length(zone_pt_embs)
    res = [Int[] for _ in 1:n_z]
    ffd_tree === nothing && return res
    nodes = ffd_tree.nodes
    n_blocks = length(nodes)
    for iz in 1:n_z
        seen = falses(n_blocks)
        for nid in 1:n_blocks
            has_pt = nid <= length(zone_pt_embs[iz]) && zone_pt_embs[iz][nid] !== nothing
            has_par = iz <= length(zone_par_embs) &&
                      nid <= length(zone_par_embs[iz]) &&
                      zone_par_embs[iz][nid] !== nothing
            (has_pt || has_par) || continue
            cur = nid
            while 1 <= cur <= n_blocks && !seen[cur]
                seen[cur] = true
                cur = nodes[cur].parent_idx
            end
        end
        res[iz] = findall(seen)
    end
    return res
end

# Backward-compatible 23-argument constructor (defaults `zone_2d_block_idx` to 1, swirl off).
function _SessionSurfMap(
        has_ffd::Bool,
        P0::Matrix{T},
        cp_offsets::Vector{Int},
        n_cps::Vector{NTuple{3, Int}},
        clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}},
        dvs::D,
        surf_constraints::S,
        ffd_tree::F3,
        zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        ffd_2d::F2,
        zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        coord_sys::CS,
        mov_locals::Vector{Vector{Int}},
        P0_2d::Matrix{T},
        n_cp_2d::NTuple{2, Int},
        clamped_2d::NTuple{2, Tuple{Int, Int}},
        meridional_parents_3d::Vector{Int},
        child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        has_2d_parent::Bool,
        spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}},
        endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}},
        axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}}
) where {T <: AbstractFloat, D <: Tuple, S <: Tuple, F3, F2, CS}
    z2_idx = fill(1, length(mov_locals))
    sd_zones = fill(false, length(mov_locals))
    return _SessionSurfMap{T, D, S, F3, F2, CS}(
        has_ffd, P0, cp_offsets, n_cps, clamped_faces, dvs, surf_constraints,
        ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d, coord_sys,
        mov_locals, P0_2d, n_cp_2d, clamped_2d, meridional_parents_3d,
        child3d_par_embs_2d, has_2d_parent, spanwise_maps, endwall_slides,
        axisym_boundaries, z2_idx, false, sd_zones, Union{Nothing, _ZoneTMSmoothSpec}[],
        _build_zone_3d_block_ids(ffd_tree, zone_pt_embs, zone_par_embs)
    )
end

# Backward-compatible 24-argument constructor (defaults `swirl_preconditioning = false`).
function _SessionSurfMap(
        has_ffd::Bool,
        P0::Matrix{T},
        cp_offsets::Vector{Int},
        n_cps::Vector{NTuple{3, Int}},
        clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}},
        dvs::D,
        surf_constraints::S,
        ffd_tree::F3,
        zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        ffd_2d::F2,
        zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        coord_sys::CS,
        mov_locals::Vector{Vector{Int}},
        P0_2d::Matrix{T},
        n_cp_2d::NTuple{2, Int},
        clamped_2d::NTuple{2, Tuple{Int, Int}},
        meridional_parents_3d::Vector{Int},
        child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        has_2d_parent::Bool,
        spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}},
        endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}},
        axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}},
        zone_2d_block_idx::Vector{Int}
) where {T <: AbstractFloat, D <: Tuple, S <: Tuple, F3, F2, CS}
    sd_zones = fill(false, length(mov_locals))
    return _SessionSurfMap{T, D, S, F3, F2, CS}(
        has_ffd, P0, cp_offsets, n_cps, clamped_faces, dvs, surf_constraints,
        ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d, coord_sys,
        mov_locals, P0_2d, n_cp_2d, clamped_2d, meridional_parents_3d,
        child3d_par_embs_2d, has_2d_parent, spanwise_maps, endwall_slides,
        axisym_boundaries, zone_2d_block_idx, false, sd_zones, Union{
            Nothing, _ZoneTMSmoothSpec}[],
        _build_zone_3d_block_ids(ffd_tree, zone_pt_embs, zone_par_embs)
    )
end

# Backward-compatible 25-argument constructor (defaults `swirl_decay_zones` to `false`).
function _SessionSurfMap(
        has_ffd::Bool,
        P0::Matrix{T},
        cp_offsets::Vector{Int},
        n_cps::Vector{NTuple{3, Int}},
        clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}},
        dvs::D,
        surf_constraints::S,
        ffd_tree::F3,
        zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        ffd_2d::F2,
        zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        coord_sys::CS,
        mov_locals::Vector{Vector{Int}},
        P0_2d::Matrix{T},
        n_cp_2d::NTuple{2, Int},
        clamped_2d::NTuple{2, Tuple{Int, Int}},
        meridional_parents_3d::Vector{Int},
        child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        has_2d_parent::Bool,
        spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}},
        endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}},
        axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}},
        zone_2d_block_idx::Vector{Int},
        swirl_preconditioning::Bool
) where {T <: AbstractFloat, D <: Tuple, S <: Tuple, F3, F2, CS}
    sd_zones = fill(false, length(mov_locals))
    return _SessionSurfMap{T, D, S, F3, F2, CS}(
        has_ffd, P0, cp_offsets, n_cps, clamped_faces, dvs, surf_constraints,
        ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d, coord_sys,
        mov_locals, P0_2d, n_cp_2d, clamped_2d, meridional_parents_3d,
        child3d_par_embs_2d, has_2d_parent, spanwise_maps, endwall_slides,
        axisym_boundaries, zone_2d_block_idx, swirl_preconditioning, sd_zones,
        Union{Nothing, _ZoneTMSmoothSpec}[],
        _build_zone_3d_block_ids(ffd_tree, zone_pt_embs, zone_par_embs)
    )
end

# Backward-compatible 26-argument constructor (defaults `tm_specs` to empty).
function _SessionSurfMap(
        has_ffd::Bool,
        P0::Matrix{T},
        cp_offsets::Vector{Int},
        n_cps::Vector{NTuple{3, Int}},
        clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}},
        dvs::D,
        surf_constraints::S,
        ffd_tree::F3,
        zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        ffd_2d::F2,
        zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        coord_sys::CS,
        mov_locals::Vector{Vector{Int}},
        P0_2d::Matrix{T},
        n_cp_2d::NTuple{2, Int},
        clamped_2d::NTuple{2, Tuple{Int, Int}},
        meridional_parents_3d::Vector{Int},
        child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        has_2d_parent::Bool,
        spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}},
        endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}},
        axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}},
        zone_2d_block_idx::Vector{Int},
        swirl_preconditioning::Bool,
        swirl_decay_zones::Vector{Bool}
) where {T <: AbstractFloat, D <: Tuple, S <: Tuple, F3, F2, CS}
    return _SessionSurfMap{T, D, S, F3, F2, CS}(
        has_ffd, P0, cp_offsets, n_cps, clamped_faces, dvs, surf_constraints,
        ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d, coord_sys,
        mov_locals, P0_2d, n_cp_2d, clamped_2d, meridional_parents_3d,
        child3d_par_embs_2d, has_2d_parent, spanwise_maps, endwall_slides,
        axisym_boundaries, zone_2d_block_idx, swirl_preconditioning, swirl_decay_zones,
        Union{Nothing, _ZoneTMSmoothSpec}[],
        _build_zone_3d_block_ids(ffd_tree, zone_pt_embs, zone_par_embs)
    )
end

# Backward-compatible 27-argument constructor (computes `zone_3d_block_ids` structurally).
function _SessionSurfMap(
        has_ffd::Bool,
        P0::Matrix{T},
        cp_offsets::Vector{Int},
        n_cps::Vector{NTuple{3, Int}},
        clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}},
        dvs::D,
        surf_constraints::S,
        ffd_tree::F3,
        zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}},
        ffd_2d::F2,
        zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        coord_sys::CS,
        mov_locals::Vector{Vector{Int}},
        P0_2d::Matrix{T},
        n_cp_2d::NTuple{2, Int},
        clamped_2d::NTuple{2, Tuple{Int, Int}},
        meridional_parents_3d::Vector{Int},
        child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}},
        has_2d_parent::Bool,
        spanwise_maps::Vector{Union{Nothing, _SpanwiseEndwallMap{T}}},
        endwall_slides::Vector{Vector{_AutoEndwallSlide{T}}},
        axisym_boundaries::Vector{Vector{_AutoAxisymmetricBoundary{T}}},
        zone_2d_block_idx::Vector{Int},
        swirl_preconditioning::Bool,
        swirl_decay_zones::Vector{Bool},
        tm_specs::Vector{Union{Nothing, _ZoneTMSmoothSpec}}
) where {T <: AbstractFloat, D <: Tuple, S <: Tuple, F3, F2, CS}
    return _SessionSurfMap{T, D, S, F3, F2, CS}(
        has_ffd, P0, cp_offsets, n_cps, clamped_faces, dvs, surf_constraints,
        ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d, coord_sys,
        mov_locals, P0_2d, n_cp_2d, clamped_2d, meridional_parents_3d,
        child3d_par_embs_2d, has_2d_parent, spanwise_maps, endwall_slides,
        axisym_boundaries, zone_2d_block_idx, swirl_preconditioning, swirl_decay_zones,
        tm_specs, _build_zone_3d_block_ids(ffd_tree, zone_pt_embs, zone_par_embs)
    )
end

@inline function _slice_dP2(dP2::Nothing, ::Any, ::Int)
    return nothing
end

@inline function _slice_dP2(
        dP2::AbstractMatrix, ffd_2d::Nothing, ::Int
)
    return dP2
end

@inline function _slice_dP2(
        dP2::AbstractMatrix, ffd_2d::NestedFFDTree{2, T}, bidx::Int
) where {T <: AbstractFloat}
    nodes = ffd_2d.nodes
    length(nodes) == 1 && return dP2
    off = 0
    @inbounds for k in 1:(bidx - 1)
        off += size(nodes[k].base_cp_flat, 2)
    end
    nt = size(nodes[bidx].base_cp_flat, 2)
    return @view dP2[:, (off + 1):(off + nt)]
end

function _deform_curve_cps(
        base_cps::Matrix{T},
        cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        dP2::Nothing
)::Matrix{T} where {T <: AbstractFloat}
    return copy(base_cps)
end

function _deform_curve_cps(
        base_cps::Matrix{T},
        cp_emb::Union{Nothing, FFDBlockEmbedding{2, T}},
        dP2::AbstractMatrix{Te}
)::Matrix{Te} where {T <: AbstractFloat, Te}
    cps = Matrix{Te}(base_cps)
    if cp_emb !== nothing
        eval_ffd_displacement!(cps, dP2, cp_emb)
    end
    return cps
end

function _apply_2d_to_3d_child_cps!(
        dP3_slice::AbstractMatrix{Te},
        base_cp3::Matrix{T},
        d_zr::AbstractMatrix{Te},
        cs::CylindricalCoordSystem
) where {T <: AbstractFloat, Te}
    origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
    e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
    e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
    tol = Te(1.0e-12)
    @inbounds for j in axes(dP3_slice, 2)
        x = SVector{3, Te}(Te(base_cp3[1, j]), Te(base_cp3[2, j]), Te(base_cp3[3, j]))
        d = x - origin
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r0 = r2 > zero(Te) ? sqrt(r2) : zero(Te)
        dr_safe = max(-r0, d_zr[2, j])
        radial_shift = r0 > tol ? (dr_safe / r0) * (c1 * e1 + c2 * e2) :
                       zero(SVector{3, Te})
        shift = d_zr[1, j] * e3 + radial_shift
        dP3_slice[1, j] += shift[1]
        dP3_slice[2, j] += shift[2]
        dP3_slice[3, j] += shift[3]
    end
    return nothing
end

@inline function _uses_composite_session(sm)::Bool
    return (sm.ffd_2d !== nothing || sm.swirl_preconditioning) &&
           sm.coord_sys isa CylindricalCoordSystem
end

@inline function _zone_has_active_3d_dP(sm, iz::Int, dP3)::Bool
    sm.ffd_tree === nothing && return false
    (!isempty(sm.zone_3d_block_ids) && iz <= length(sm.zone_3d_block_ids)) || return true
    return any(sm.zone_3d_block_ids[iz]) do nid
        o = sm.cp_offsets[nid]
        nt = size(sm.ffd_tree.nodes[nid].base_cp_flat, 2)
        any(!iszero, view(dP3, :, (o + 1):(o + nt)))
    end
end

function _apply_spanwise_endwall_map!(
        Xs::AbstractMatrix{Te},
        smap::_SpanwiseEndwallMap{T},
        dP2
) where {T <: AbstractFloat, Te}
    cs = smap.cs
    origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
    e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
    e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
    tol = Te(1.0e-12)
    h_cps = _deform_curve_cps(smap.hub_curve.cps, smap.hub_cp_emb, dP2)
    s_cps = _deform_curve_cps(smap.shroud_curve.cps, smap.shroud_cp_emb, dP2)
    δ_tip = Te(smap.tip_clearance)
    δ_hub = Te(smap.hub_tip_clearance)
    @inbounds for (j, si) in enumerate(smap.mov_local)
        x = SVector{3, Te}(Xs[1, si], Xs[2, si], Xs[3, si])
        d = x - origin
        qz = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        r_cur = r2 > zero(Te) ? sqrt(r2) : zero(Te)
        r_cur <= tol && continue
        sn = Te(smap.s_norm[j])
        n_off = Te(smap.n_off[j])
        t_off = Te(smap.t_off[j])
        inv_r = one(Te) / r_cur
        e_r = inv_r * (c1 * e1 + c2 * e2)
        pt_new = if smap.has_hub && smap.has_shroud
            uh = project_meridional_param(
                h_cps, smap.hub_curve.degree, smap.hub_curve.knots, qz, r_cur
            )
            ph, th, _ = _eval_bspline_curve_ders(
                Val(2), h_cps, uh, smap.hub_curve.degree, smap.hub_curve.knots
            )
            us = project_meridional_param(
                s_cps, smap.shroud_curve.degree, smap.shroud_curve.knots, qz, r_cur
            )
            ps, ts, _ = _eval_bspline_curve_ders(
                Val(2), s_cps, us, smap.shroud_curve.degree, smap.shroud_curve.knots
            )
            span_vec = ps - ph
            nh_raw = SVector{2, Te}(-th[2], th[1])
            nh_len = sqrt(dot(nh_raw, nh_raw))
            nh = nh_len > Te(1.0e-15) ? nh_raw / nh_len : SVector{2, Te}(zero(Te), one(Te))
            dot(nh, span_vec) < zero(Te) && (nh = -nh)
            ns_raw = SVector{2, Te}(-ts[2], ts[1])
            ns_len = sqrt(dot(ns_raw, ns_raw))
            ns = ns_len > Te(1.0e-15) ? ns_raw / ns_len :
                 SVector{2, Te}(zero(Te), -one(Te))
            dot(ns, -span_vec) < zero(Te) && (ns = -ns)
            ph_eff = ph + δ_hub * nh
            ps_eff = ps + δ_tip * ns
            p_span = (one(Te) - sn) * ph_eff + sn * ps_eff
            d_eff = ps_eff - ph_eff
            d_len = sqrt(dot(d_eff, d_eff))
            e_s = d_len > Te(1.0e-15) ? d_eff / d_len : SVector{2, Te}(zero(Te), one(Te))
            e_t = SVector{2, Te}(-e_s[2], e_s[1])
            p_span + n_off * e_s + t_off * e_t
        elseif smap.has_hub
            uh = project_meridional_param(
                h_cps, smap.hub_curve.degree, smap.hub_curve.knots, qz, r_cur
            )
            ph, th, _ = _eval_bspline_curve_ders(
                Val(2), h_cps, uh, smap.hub_curve.degree, smap.hub_curve.knots
            )
            nh_raw = SVector{2, Te}(-th[2], th[1])
            nh_len = sqrt(dot(nh_raw, nh_raw))
            nh = nh_len > Te(1.0e-15) ? nh_raw / nh_len : SVector{2, Te}(zero(Te), one(Te))
            dot(nh, SVector{2, Te}(qz, r_cur) - ph) < zero(Te) && (nh = -nh)
            ph_eff = ph + δ_hub * nh
            p_span = ph_eff + sn * nh
            e_s = nh
            e_t = SVector{2, Te}(-e_s[2], e_s[1])
            p_span + n_off * e_s + t_off * e_t
        else
            us = project_meridional_param(
                s_cps, smap.shroud_curve.degree, smap.shroud_curve.knots, qz, r_cur
            )
            ps, ts, _ = _eval_bspline_curve_ders(
                Val(2), s_cps, us, smap.shroud_curve.degree, smap.shroud_curve.knots
            )
            ns_raw = SVector{2, Te}(-ts[2], ts[1])
            ns_len = sqrt(dot(ns_raw, ns_raw))
            ns = ns_len > Te(1.0e-15) ? ns_raw / ns_len :
                 SVector{2, Te}(zero(Te), -one(Te))
            dot(ns, SVector{2, Te}(qz, r_cur) - ps) < zero(Te) && (ns = -ns)
            ps_eff = ps + δ_tip * ns
            p_span = ps_eff + sn * ns
            e_s = ns
            e_t = SVector{2, Te}(-e_s[2], e_s[1])
            p_span + n_off * e_s + t_off * e_t
        end
        z_new = pt_new[1]
        r_new = max(zero(Te), pt_new[2])
        xn = origin + z_new * e3 + r_new * e_r
        Xs[1, si] = xn[1]
        Xs[2, si] = xn[2]
        Xs[3, si] = xn[3]
    end
    return nothing
end

@inline function _wrap_angle_diff(a::Te, b::Te)::Te where {Te}
    d = a - b
    return atan(sin(d), cos(d))
end

@inline function _ring_dtheta_at(
        Xs::AbstractMatrix{Te},
        origin::SVector{3, Te},
        e1::SVector{3, Te},
        e2::SVector{3, Te},
        si::Int,
        t0::T
)::Te where {T <: AbstractFloat, Te}
    d = @inbounds SVector{3, Te}(Xs[1, si], Xs[2, si], Xs[3, si]) - origin
    t1 = atan(dot(d, e2), dot(d, e1))
    return _wrap_angle_diff(t1, Te(t0))
end

@inline function _interp_periodic_dtheta_live(
        Xs::AbstractMatrix{Te},
        origin::SVector{3, Te},
        e1::SVector{3, Te},
        e2::SVector{3, Te},
        theta::Te,
        ring_loc::Vector{Int},
        t0_ring::Vector{T},
        pitch::T
)::Te where {T <: AbstractFloat, Te}
    n = length(t0_ring)
    n == 0 && return zero(Te)
    n == 1 && return _ring_dtheta_at(Xs, origin, e1, e2, ring_loc[1], t0_ring[1])
    best_i = 1
    best_d = typemax(Te)
    use_p = pitch > zero(T)
    p_te = Te(pitch)
    @inbounds for i in 1:n
        diff = _wrap_angle_diff(theta, Te(t0_ring[i]))
        if use_p
            k = round(diff / p_te)
            diff = diff - k * p_te
        end
        ad = abs(diff)
        if ad < best_d
            best_d = ad
            best_i = i
        end
    end
    # Linear blend with the closer adjacent ring neighbor without heap allocation.
    d_best = _wrap_angle_diff(theta, Te(t0_ring[best_i]))
    if use_p
        d_best = d_best - round(d_best / p_te) * p_te
    end
    @inbounds if best_i == 1 && best_i < n
        d2 = _wrap_angle_diff(Te(t0_ring[2]), Te(t0_ring[1]))
        if abs(d2) > Te(1.0e-15)
            w = clamp(d_best / d2, zero(Te), one(Te))
            dt1 = _ring_dtheta_at(Xs, origin, e1, e2, ring_loc[1], t0_ring[1])
            dt2 = _ring_dtheta_at(Xs, origin, e1, e2, ring_loc[2], t0_ring[2])
            return (one(Te) - w) * dt1 + w * dt2
        end
    elseif best_i == n && n > 1
        d2 = _wrap_angle_diff(Te(t0_ring[n]), Te(t0_ring[n - 1]))
        if abs(d2) > Te(1.0e-15)
            w = clamp((d_best + d2) / d2, zero(Te), one(Te))
            dt1 = _ring_dtheta_at(Xs, origin, e1, e2, ring_loc[n - 1], t0_ring[n - 1])
            dt2 = _ring_dtheta_at(Xs, origin, e1, e2, ring_loc[n], t0_ring[n])
            return (one(Te) - w) * dt1 + w * dt2
        end
    elseif 1 < best_i < n
        if d_best >= zero(Te)
            d2 = _wrap_angle_diff(Te(t0_ring[best_i + 1]), Te(t0_ring[best_i]))
            if abs(d2) > Te(1.0e-15)
                w = clamp(d_best / d2, zero(Te), one(Te))
                dt1 = _ring_dtheta_at(
                    Xs, origin, e1, e2, ring_loc[best_i], t0_ring[best_i]
                )
                dt2 = _ring_dtheta_at(
                    Xs, origin, e1, e2, ring_loc[best_i + 1], t0_ring[best_i + 1]
                )
                return (one(Te) - w) * dt1 + w * dt2
            end
        else
            d2 = _wrap_angle_diff(Te(t0_ring[best_i]), Te(t0_ring[best_i - 1]))
            if abs(d2) > Te(1.0e-15)
                w = clamp((d_best + d2) / d2, zero(Te), one(Te))
                dt1 = _ring_dtheta_at(
                    Xs, origin, e1, e2, ring_loc[best_i - 1], t0_ring[best_i - 1]
                )
                dt2 = _ring_dtheta_at(
                    Xs, origin, e1, e2, ring_loc[best_i], t0_ring[best_i]
                )
                return (one(Te) - w) * dt1 + w * dt2
            end
        end
    end
    return @inbounds _ring_dtheta_at(Xs, origin, e1, e2, ring_loc[best_i], t0_ring[best_i])
end

function _apply_axisym_boundary!(
        Xs::AbstractMatrix{Te},
        bnd::_AutoAxisymmetricBoundary{T},
        dP2
) where {T <: AbstractFloat, Te}
    cs = bnd.cs
    origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
    e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
    e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
    cps = _deform_curve_cps(bnd.curve0.cps, bnd.curve_cp_emb, dP2)
    deg = bnd.curve0.degree
    knots = bnd.curve0.knots
    loc_idx = bnd.local_indices
    Tc = eltype(cps)
    has_h = bnd.is_mixing_plane && !isempty(bnd.hub_ring_loc)
    has_s = bnd.is_mixing_plane && !isempty(bnd.shroud_ring_loc)
    @inbounds for k in eachindex(loc_idx)
        si = loc_idx[k]
        uk = convert(Tc, bnd.u_init[k])
        pt_zr = _eval_bspline_curve(Val(2), cps, uk, deg, knots)
        # Precomputed baseline curve-fit offset prevents 2D-FFD double counting and BL slam.
        z_val = Te(pt_zr[1]) + Te(bnd.z_off[k])
        r_val = max(zero(Te), Te(pt_zr[2]) + Te(bnd.r_off[k]))
        xn = if bnd.on_axis[k]
            origin + z_val * e3
        elseif has_h || has_s
            th0 = atan(Te(bnd.sin_theta[k]), Te(bnd.cos_theta[k]))
            dth_h = has_h ?
                    _interp_periodic_dtheta_live(
                Xs, origin, e1, e2, th0, bnd.hub_ring_loc, bnd.hub_ring_t0, bnd.pitch
            ) : zero(Te)
            dth_s = has_s ?
                    _interp_periodic_dtheta_live(
                Xs, origin, e1, e2, th0, bnd.shroud_ring_loc, bnd.shroud_ring_t0, bnd.pitch
            ) : zero(Te)
            s_bl = if has_h && has_s
                bnd.u_is_hub_to_shroud ? Te(bnd.u_init[k]) : (one(Te) - Te(bnd.u_init[k]))
            elseif has_s
                one(Te)
            else
                zero(Te)
            end
            dth = (one(Te) - s_bl) * dth_h + s_bl * dth_s
            ct, st = cos(th0 + dth), sin(th0 + dth)
            origin + z_val * e3 + r_val * (ct * e1 + st * e2)
        else
            origin + z_val * e3 +
            r_val * (Te(bnd.cos_theta[k]) * e1 + Te(bnd.sin_theta[k]) * e2)
        end
        Xs[1, si] = xn[1]
        Xs[2, si] = xn[2]
        Xs[3, si] = xn[3]
    end
    return nothing
end

function _apply_auto_endwall_slide!(
        Xs::AbstractMatrix{Te},
        slide::_AutoEndwallSlide{T},
        dP2
) where {T <: AbstractFloat, Te}
    cs = slide.cs
    origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
    e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
    e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
    e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
    e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
    cps = _deform_curve_cps(slide.curve0.cps, slide.curve_cp_emb, dP2)
    deg = slide.curve0.degree
    knots = slide.curve0.knots
    nb = length(slide.blade_pos_in_ew)
    ew_idx = slide.endwall_local_indices
    drv_idx = slide.driver_local_indices
    du_blade = zeros(Te, nb)
    dt_blade = zeros(Te, nb)
    tol = Te(1.0e-12)
    tol2 = tol * tol
    @inbounds for k in 1:nb
        pos = slide.blade_pos_in_ew[k]
        si = drv_idx[k]
        x = SVector{3, Te}(Xs[1, si], Xs[2, si], Xs[3, si])
        d = x - origin
        qz = dot(d, e3)
        c1 = dot(d, e1)
        c2 = dot(d, e2)
        r2 = c1 * c1 + c2 * c2
        on_axis = r2 <= tol2
        qr = on_axis ? zero(Te) : sqrt(r2)
        u1 = project_meridional_param(cps, deg, knots, qz, qr)
        du_blade[k] = u1 - Te(slide.u_init[pos])
        if on_axis
            dt_blade[k] = zero(Te)
        else
            t1 = atan(c2, c1)
            dt = t1 - Te(slide.theta_init[pos])
            dt_blade[k] = atan(sin(dt), cos(dt))
        end
    end
    n_ew = length(ew_idx)
    n_state = length(slide.u_init)
    u_out = zeros(Te, n_state)
    t_out = zeros(Te, n_state)
    ws = EndwallIDWWorkspace(slide.state)
    eval_endwall_idw!(u_out, t_out, du_blade, dt_blade, slide.state, ws)
    @inbounds for i in 1:n_ew
        slide.is_blade_junction[i] && continue
        si = ew_idx[i]
        (slide.is_fixed[i] && dP2 === nothing) && continue
        u_fix = Te(slide.u_init[i])
        u_free = u_out[i]
        u_eval = ifelse(slide.is_fixed[i] || slide.is_mp_ring[i], u_fix, u_free)
        t_fix = Te(slide.theta_init[i])
        t_free = t_out[i]
        t_eval = ifelse(slide.is_fixed[i], t_fix, t_free)
        pt_zr = _eval_bspline_curve(Val(2), cps, u_eval, deg, knots)
        # Precomputed baseline curve-fit offset prevents 2D-FFD double counting and BL slam.
        z_new = pt_zr[1] + Te(slide.z_off[i])
        r_new = max(zero(Te), pt_zr[2] + Te(slide.r_off[i]))
        ct, st = cos(t_eval), sin(t_eval)
        xn = origin + z_new * e3 + r_new * (ct * e1 + st * e2)
        Xs[1, si] = xn[1]
        Xs[2, si] = xn[2]
        Xs[3, si] = xn[3]
    end
    return nothing
end

function _apply_2d_displacement_to_surface!(
        Xs::AbstractMatrix{Te},
        d2d::AbstractMatrix{Te},
        mov_local::Vector{Int},
        cs::AbstractCoordinateSystem
) where {Te}
    if cs isa CylindricalCoordSystem
        origin = SVector{3, Te}(Te(cs.origin[1]), Te(cs.origin[2]), Te(cs.origin[3]))
        e1f, e2f, e3f = orthonormal_frame(SVector{3, Float64}(cs.axis))
        e1 = SVector{3, Te}(Te(e1f[1]), Te(e1f[2]), Te(e1f[3]))
        e2 = SVector{3, Te}(Te(e2f[1]), Te(e2f[2]), Te(e2f[3]))
        e3 = SVector{3, Te}(Te(e3f[1]), Te(e3f[2]), Te(e3f[3]))
        tol = Te(1.0e-12)
        @inbounds for si in mov_local
            x = SVector{3, Te}(Xs[1, si], Xs[2, si], Xs[3, si])
            d = x - origin
            c1 = dot(d, e1)
            c2 = dot(d, e2)
            r2 = c1 * c1 + c2 * c2
            r0 = r2 > zero(Te) ? sqrt(r2) : zero(Te)
            dr_safe = max(-r0, d2d[2, si])
            radial_shift = r0 > tol ? (dr_safe / r0) * (c1 * e1 + c2 * e2) :
                           zero(SVector{3, Te})
            xn = x + d2d[1, si] * e3 + radial_shift
            Xs[1, si] = xn[1]
            Xs[2, si] = xn[2]
            Xs[3, si] = xn[3]
        end
    else
        @inbounds for si in mov_local
            Xs[1, si] += d2d[1, si]
            Xs[2, si] += d2d[2, si]
        end
    end
    return nothing
end

# Shared CP-clamping, mirror-constraint, 3D/2D FFD (including cross-dimension
# 2D meridional -> 3D blade coupling), spanwise endwall/tip-clearance projection,
# automatic blade-attached 2D EndwallIDW sliding, and surface-constraint evaluation.
# Mutates `dP` (clamped and mirrored) and `X_surfs` in place, returning `dP`.
function _apply_session_cp_and_surface!(
        X_surfs::AbstractVector{<:AbstractMatrix},
        sm::_SessionSurfGeom{T},
        dP::AbstractMatrix,
        dP_2d_in = nothing;
        X_surf0s::Union{Nothing, AbstractVector{<:AbstractMatrix}} = nothing,
        swirl_fields_out::Union{Nothing, AbstractVector} = nothing,
        sf_tmpls::Union{Nothing, AbstractVector} = nothing,
        dtheta_srcs_out::Union{Nothing, AbstractVector} = nothing
) where {T <: AbstractFloat}
    return _apply_session_cp_and_surface_impl!(
        X_surfs, sm, dP, dP_2d_in, X_surf0s, swirl_fields_out, sf_tmpls, dtheta_srcs_out
    )
end

function _apply_session_cp_and_surface_impl!(
        X_surfs::AbstractVector{<:AbstractMatrix},
        sm::_SessionSurfGeom{T},
        dP::AbstractMatrix,
        dP_2d_in,
        X_surf0s::Union{Nothing, AbstractVector{<:AbstractMatrix}},
        swirl_fields_out::Union{Nothing, AbstractVector},
        sf_tmpls::Union{Nothing, AbstractVector},
        dtheta_srcs_out::Union{Nothing, AbstractVector}
) where {T <: AbstractFloat}
    Te = eltype(dP)
    # 1. Optional live 2D meridional CP deltas (4-arg call from GUI or 2D+3D workflows).
    dP2_cl = nothing
    ffd2d_cp_live = sm.ffd_2d === nothing ? nothing :
                    sm.ffd_2d.nodes[1].block.control_points
    if dP_2d_in !== nothing && sm.ffd_2d !== nothing
        dP2_cl = Matrix{Te}(dP_2d_in)
        off2_cl = 0
        @inbounds for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            if off2_cl + nt2 <= size(dP2_cl, 2)
                apply_face_clamping_flat!(
                    @view(dP2_cl[:, (off2_cl + 1):(off2_cl + nt2)]),
                    node2.n_cp, node2.clamped_faces
                )
            end
            off2_cl += nt2
        end
        base_cp2 = sm.ffd_2d.nodes[1].block.control_points
        n2_1, n2_2 = sm.n_cp_2d
        ffd2d_cp_arr = Array{Te, 3}(undef, 2, n2_1, n2_2)
        @inbounds for j in 1:n2_2, i in 1:n2_1

            col = (j - 1) * n2_1 + i
            ffd2d_cp_arr[1, i, j] = Te(base_cp2[1, i, j]) + dP2_cl[1, col]
            ffd2d_cp_arr[2, i, j] = Te(base_cp2[2, i, j]) + dP2_cl[2, col]
        end
        ffd2d_cp_live = ffd2d_cp_arr
    end

    if sm.ffd_tree !== nothing
        nb = length(sm.cp_offsets)
        # Clamp 3D child displacement faces FIRST so cross-dimension 2D meridional parent
        # motion is never zeroed out on clamped faces of a 3D child block.
        @inbounds for nid in 1:nb
            off = sm.cp_offsets[nid]
            n_cp = sm.n_cps[nid]
            nt = n_cp[1] * n_cp[2] * n_cp[3]
            apply_face_clamping_flat!(
                @view(dP[:, (off + 1):(off + nt)]), n_cp, sm.clamped_faces[nid]
            )
        end
        if dP2_cl !== nothing && sm.has_2d_parent && sm.coord_sys isa CylindricalCoordSystem
            @inbounds for nid in 1:nb
                p2 = sm.meridional_parents_3d[nid]
                p2 > 0 || continue
                emb2 = sm.child3d_par_embs_2d[nid]
                emb2 === nothing && continue
                off = sm.cp_offsets[nid]
                n_cp = sm.n_cps[nid]
                nt = n_cp[1] * n_cp[2] * n_cp[3]
                d_zr = zeros(Te, 2, nt)
                eval_ffd_displacement!(d_zr, _slice_dP2(dP2_cl, sm.ffd_2d, p2), emb2)
                _apply_2d_to_3d_child_cps!(
                    @view(dP[:, (off + 1):(off + nt)]),
                    sm.ffd_tree.nodes[nid].base_cp_flat,
                    d_zr,
                    sm.coord_sys
                )
            end
        end
        _apply_cp_constraints_tuple!(dP, sm.surf_constraints)
        if nb == 1
            @inbounds for iz in eachindex(sm.zone_pt_embs)
                emb = sm.zone_pt_embs[iz][1]
                emb === nothing && continue
                eval_ffd_displacement!(X_surfs[iz], dP, emb)
            end
        else
            tree = sm.ffd_tree
            dP_blocks = Vector{Matrix{Te}}(undef, nb)
            ws_tot = Vector{Matrix{Te}}(undef, nb)
            ws_cl = Vector{Matrix{Te}}(undef, nb)
            ws_par = Vector{Matrix{Te}}(undef, nb)
            @inbounds for nid in 1:nb
                off = sm.cp_offsets[nid]
                ncp = sm.n_cps[nid]
                nt = ncp[1] * ncp[2] * ncp[3]
                dP_blocks[nid] = dP[:, (off + 1):(off + nt)]
                ws_tot[nid] = zeros(Te, 3, nt)
                ws_cl[nid] = zeros(Te, 3, nt)
                ws_par[nid] = zeros(Te, 3, nt)
            end
            ws = FFDWorkspace{Te}(ws_tot, ws_cl, ws_par)
            @inbounds for iz in eachindex(sm.zone_pt_embs)
                pt_embs = sm.zone_pt_embs[iz]
                any(!isnothing, pt_embs) || continue
                X_base = copy(X_surfs[iz])
                deform_nested_ffd!(
                    X_surfs[iz], X_base, tree, pt_embs, sm.zone_par_embs[iz],
                    dP_blocks, ws
                )
            end
        end
        @inbounds for iz in eachindex(sm.spanwise_maps)
            smap = sm.spanwise_maps[iz]
            smap === nothing && continue
            _apply_spanwise_endwall_map!(
                X_surfs[iz], smap, _slice_dP2(dP2_cl, sm.ffd_2d, smap.block_idx_2d)
            )
        end
        if sf_tmpls !== nothing && dtheta_srcs_out !== nothing && X_surf0s !== nothing
            @inbounds for iz in eachindex(sm.mov_locals)
                tmpl = sf_tmpls[iz]
                if tmpl === nothing
                    fill!(dtheta_srcs_out[iz], zero(Te))
                    continue
                end
                ml = sm.mov_locals[iz]
                _compute_swirl_dtheta!(
                    dtheta_srcs_out[iz], X_surf0s[iz], X_surfs[iz], ml, tmpl
                )
                _apply_swirl_dtheta!(
                    X_surfs[iz], tmpl, dtheta_srcs_out[iz];
                    sign = -one(Te), node_indices = ml
                )
            end
        elseif swirl_fields_out !== nothing && X_surf0s !== nothing &&
               sm.swirl_preconditioning && sm.coord_sys isa CylindricalCoordSystem
            @inbounds for iz in eachindex(sm.mov_locals)
                ml = sm.mov_locals[iz]
                isempty(ml) && continue
                use_decay = iz <= length(sm.swirl_decay_zones) && sm.swirl_decay_zones[iz]
                sf = use_decay ?
                     build_swirl_field(X_surf0s[iz], X_surfs[iz], ml, sm.coord_sys) :
                     build_swirl_field(
                    X_surf0s[iz], X_surfs[iz], ml, sm.coord_sys; L_decay = Inf
                )
                any(!iszero, sf.dtheta_src) || continue
                swirl_fields_out[iz] = sf
                apply_swirl_transform!(
                    X_surfs[iz], sf; sign = -one(Te), node_indices = ml
                )
            end
        end
        @inbounds for iz in eachindex(sm.endwall_slides)
            for slide in sm.endwall_slides[iz]
                _apply_auto_endwall_slide!(
                    X_surfs[iz], slide, _slice_dP2(dP2_cl, sm.ffd_2d, slide.block_idx_2d)
                )
            end
        end
        @inbounds for iz in eachindex(sm.axisym_boundaries)
            for bnd in sm.axisym_boundaries[iz]
                _apply_axisym_boundary!(
                    X_surfs[iz], bnd, _slice_dP2(dP2_cl, sm.ffd_2d, bnd.block_idx_2d)
                )
            end
        end
        _apply_surf_constraints_tuple!(X_surfs[1], sm.surf_constraints, ffd2d_cp_live)
    elseif sm.ffd_2d !== nothing
        n2_cp = sm.n_cps[1]
        apply_face_clamping_flat!(dP, n2_cp, sm.clamped_faces[1])
        _apply_cp_constraints_tuple!(dP, sm.surf_constraints)
        dP_2d = dP2_cl !== nothing ? dP2_cl : dP[1:2, :]
        # Evaluate unconditionally (no primal `any(!iszero, ...)` branch) so Enzyme
        # preserves exact Forward/Reverse derivatives at baseline `alpha = 0`.
        @inbounds for iz in eachindex(sm.zone_embs_2d)
            emb2 = sm.zone_embs_2d[iz]
            emb2 === nothing && continue
            b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
            d2d = zeros(Te, 2, size(X_surfs[iz], 2))
            eval_ffd_displacement!(d2d, _slice_dP2(dP_2d, sm.ffd_2d, b2i), emb2)
            _apply_2d_displacement_to_surface!(
                X_surfs[iz], d2d, sm.mov_locals[iz], sm.coord_sys
            )
        end
        @inbounds for iz in eachindex(sm.spanwise_maps)
            smap = sm.spanwise_maps[iz]
            smap === nothing && continue
            _apply_spanwise_endwall_map!(
                X_surfs[iz], smap, _slice_dP2(dP_2d, sm.ffd_2d, smap.block_idx_2d)
            )
        end
        @inbounds for iz in eachindex(sm.endwall_slides)
            for slide in sm.endwall_slides[iz]
                _apply_auto_endwall_slide!(
                    X_surfs[iz], slide, _slice_dP2(dP_2d, sm.ffd_2d, slide.block_idx_2d)
                )
            end
        end
        @inbounds for iz in eachindex(sm.axisym_boundaries)
            for bnd in sm.axisym_boundaries[iz]
                _apply_axisym_boundary!(
                    X_surfs[iz], bnd, _slice_dP2(dP_2d, sm.ffd_2d, bnd.block_idx_2d)
                )
            end
        end
        base_cp2 = sm.ffd_2d.nodes[1].block.control_points
        ffd2d_cp = Array{Te, 3}(undef, 2, n2_cp[1], n2_cp[2])
        @inbounds for j in 1:n2_cp[2], i in 1:n2_cp[1]

            col = (j - 1) * n2_cp[1] + i
            ffd2d_cp[1, i, j] = Te(base_cp2[1, i, j]) + dP_2d[1, col]
            ffd2d_cp[2, i, j] = Te(base_cp2[2, i, j]) + dP_2d[2, col]
        end
        _apply_surf_constraints_tuple!(X_surfs[1], sm.surf_constraints, ffd2d_cp)
    end
    return dP
end

function (sm::_SessionSurfMap{T})(
        X_surfs::AbstractVector{<:AbstractMatrix}, alpha::AbstractVector
) where {T <: AbstractFloat}
    sm.has_ffd || return nothing
    Te = eltype(alpha)
    P_def = Matrix{Te}(undef, size(sm.P0))
    apply_design_variables!(P_def, Matrix{Te}(sm.P0), sm.dvs, alpha)
    dP = P_def .- sm.P0
    _apply_session_cp_and_surface!(X_surfs, sm, dP)
    return nothing
end

# Split AD kernels decoupling DV evaluation (`alpha -> dP`) from DV-free geometry
# (`dP -> X_surfs`) so Enzyme caches one compiled kernel per geometry configuration.
function _eval_dvs_to_dP!(
        dP::Matrix{T}, P0::Matrix{T}, dvs::Tuple, alpha::Vector{T}
) where {T <: AbstractFloat}
    P_def = Matrix{T}(undef, size(P0))
    apply_design_variables!(P_def, P0, dvs, alpha)
    @inbounds for j in axes(P0, 2), i in axes(P0, 1)

        dP[i, j] = P_def[i, j] - P0[i, j]
    end
    return nothing
end

function _apply_geom_only!(
        X_surfs::Vector{Matrix{T}},
        geom::_SessionGeomCore{T},
        dP::Matrix{T}
) where {T <: AbstractFloat}
    _apply_session_cp_and_surface!(X_surfs, geom, dP)
    return nothing
end

function _session_surf_jvp!(
        X_surfs::Vector{Matrix{T}},
        dX_surfs::Vector{Matrix{T}},
        sm::_SessionSurfMap{T},
        zones::Tuple,
        alpha::Vector{T},
        dalpha::Vector{T}
) where {T <: AbstractFloat}
    _copy_zone_surfs!(X_surfs, zones)
    for i in eachindex(dX_surfs)
        fill!(dX_surfs[i], zero(T))
    end
    sm.has_ffd || return nothing
    dP = zeros(T, size(sm.P0))
    ddP = zeros(T, size(sm.P0))
    Enzyme.autodiff(
        Enzyme.Forward,
        _eval_dvs_to_dP!,
        Duplicated(dP, ddP),
        Const(sm.P0),
        Const(sm.dvs),
        Duplicated(alpha, dalpha)
    )
    geom = _geom_core(sm)
    Enzyme.autodiff(
        Enzyme.Forward,
        _apply_geom_only!,
        Duplicated(X_surfs, dX_surfs),
        Const(geom),
        Duplicated(dP, ddP)
    )
    return nothing
end

function _session_surf_vjp!(
        d_alpha::AbstractVector{T},
        sm::_SessionSurfMap{T},
        X_surf0s::Vector{Matrix{T}},
        alpha::Vector{T},
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}}
) where {T <: AbstractFloat}
    fill!(d_alpha, zero(T))
    sm.has_ffd || return nothing
    dP = zeros(T, size(sm.P0))
    _eval_dvs_to_dP!(dP, sm.P0, sm.dvs, alpha)
    dP_bar = zeros(T, size(sm.P0))
    X_work = [copy(x0) for x0 in X_surf0s]
    dX_work = [Matrix{T}(xb) for xb in X_surf_bars]
    geom = _geom_core(sm)
    Enzyme.autodiff(
        Enzyme.Reverse,
        _apply_geom_only!,
        Duplicated(X_work, dX_work),
        Const(geom),
        Duplicated(dP, dP_bar)
    )
    dP_dummy = zeros(T, size(sm.P0))
    a_bar = zeros(T, length(alpha))
    Enzyme.autodiff(
        Enzyme.Reverse,
        _eval_dvs_to_dP!,
        Duplicated(dP_dummy, dP_bar),
        Const(sm.P0),
        Const(sm.dvs),
        Duplicated(alpha, a_bar)
    )
    copyto!(d_alpha, a_bar)
    return nothing
end

function _pipeline_surf_jvp!(
        X_surfs::Vector{Matrix{T}},
        dX_surfs::Vector{Matrix{T}},
        pipeline::DeformationPipeline{T, <:_SessionSurfMap{T}},
        alpha::Vector{T},
        dalpha::Vector{T}
) where {T <: AbstractFloat}
    return _session_surf_jvp!(
        X_surfs, dX_surfs, pipeline.surf_map!, pipeline.zones, alpha, dalpha
    )
end

function surface_vjp!(
        d_alpha::AbstractVector{T},
        pipeline::DeformationPipeline{T, <:_SessionSurfMap{T}},
        alpha::AbstractVector{T},
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}}
) where {T <: AbstractFloat}
    _validate_surf_buffers(X_surf_bars, pipeline.zones, "X_surf_bars")
    X_surf0s = Matrix{T}[z.X_surf0 for z in pipeline.zones]
    return _session_surf_vjp!(
        d_alpha, pipeline.surf_map!, X_surf0s, collect(T, alpha), X_surf_bars
    )
end

"""
    build_session(cfg::DeformationConfig; method = :tree, threaded = true) -> DeformationSession
    build_session(cfg_path::AbstractString; method = :tree, threaded = true) -> DeformationSession

Construct a ready-to-use [`DeformationSession`](@ref) from a validated
[`DeformationConfig`](@ref) or YAML file path: reads the mesh, builds reference geometry,
optional 3D/2D FFD hierarchies and ordered design variables/surface constraints, per-zone
IDWarp stages (with periodicity and planar symmetry), and all configured geometric
constraints. When both 3D and 2D FFD blocks are present, `design_variables` target the
concatenated 3D control-point tree while `ffd_2d` serves as meridional reference geometry
for turbomachinery surface constraints (`endwall_projection`, `mixing_plane`).
"""
function build_session(
        cfg::DeformationConfig;
        method::Symbol = :tree,
        threaded::Bool = true
)::DeformationSession
    mesh = read_mesh(cfg)
    ref_reg = _build_ref_registry(cfg.ref_geom)
    ffd_tree, ffd_2d, merid_parents_3d = _build_ffd_trees_from_config(cfg.ffd)
    has_2d_parent = any(>(0), merid_parents_3d)
    if has_2d_parent && !(cfg.mesh.coordinate_system isa CylindricalCoordSystem)
        throw(
            ConfigError(
            "Cross-dimension 2D meridional -> 3D FFD coupling requires `mesh.coordinate_system.type: cylindrical`."
        )
        )
    end

    iw_opts = cfg.idwarp === nothing ? IDWarpOptions() :
              build_idwarp_options(cfg.idwarp)
    extractor = cfg.idwarp === nothing ? ProcrustesRotationExtractor() :
                build_rotation_extractor(cfg.idwarp)
    explicit_ew_specs = String[]
    explicit_mp_specs = String[]
    for sc in cfg.surface_constraints
        if sc.kind === :endwall_projection
            append!(explicit_ew_specs, sc.patch_names)
        elseif sc.kind === :mixing_plane
            append!(explicit_mp_specs, sc.patch_names)
        end
    end

    n_z = n_zones(mesh)
    stages = Vector{Any}(undef, n_z)
    zone_s2v = Vector{Vector{Int}}(undef, n_z)
    zone_v2s = Vector{Dict{Int, Int}}(undef, n_z)
    zone_pt_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_par_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_embs_2d = Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}(undef, n_z)
    zone_2d_block_idx = fill(1, n_z)
    mov_locals = Vector{Vector{Int}}(undef, n_z)
    spanwise_maps = Vector{Union{Nothing, _SpanwiseEndwallMap{Float64}}}(nothing, n_z)
    endwall_slides = Vector{Vector{_AutoEndwallSlide{Float64}}}(undef, n_z)
    axisym_boundaries = Vector{Vector{_AutoAxisymmetricBoundary{Float64}}}(undef, n_z)
    swirl_decay_zones = fill(false, n_z)
    tm_specs = Vector{Union{Nothing, _ZoneTMSmoothSpec}}(nothing, n_z)

    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = mesh.zones[iz]
        role_by_name = Dict{String, Symbol}(p.name => p.role for p in zc.patches)
        exp_ew_here = Set{String}(_resolve_zone_patch_names(zone, explicit_ew_specs))
        exp_mp_here = Set{String}(_resolve_zone_patch_names(zone, explicit_mp_specs))
        ew_patches = (cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing) ?
                     String[p
                            for p in _resolve_zone_patch_names(
                                    zone, cfg.ffd.turbomachinery.endwall_patches
                                )
                            if !(p in exp_ew_here)] : String[]
        mp_patches = (cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing) ?
                     String[p
                            for p in _resolve_zone_patch_names(
                                    zone, cfg.ffd.turbomachinery.mixing_plane_patches
                                )
                            if !(p in exp_mp_here) &&
            get(role_by_name, p, :free) !== :internal] : String[]
        ew_set_z = Set{String}(ew_patches)
        mp_set_z = Set{String}(mp_patches)
        swirl_decay_zones[iz] = any(
            p -> p.role === :fixed && !(p.name in ew_set_z) && !(p.name in mp_set_z),
            zc.patches
        )
        stage, s2v, v2s, mov_local = _build_zone_stage(
            cfg.mesh, zc, zone, iw_opts, extractor, ew_patches, mp_patches
        )
        stages[iz] = stage
        zone_s2v[iz] = s2v
        zone_v2s[iz] = v2s
        mov_locals[iz] = mov_local
        if ffd_tree !== nothing
            pt_e, par_e = _build_zone_3d_embeddings(
                ffd_tree, stage.X_surf0, mov_local;
                ffd_cfg = cfg.ffd, zone = zone, s2v = s2v
            )
            zone_pt_embs[iz] = pt_e
            zone_par_embs[iz] = par_e
        else
            zone_pt_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_par_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
        end
        b2_idx = _select_zone_2d_block_idx(
            cfg.ffd, ffd_2d, zone, cfg.mesh.coordinate_system, mov_local, stage.X_surf0
        )
        zone_2d_block_idx[iz] = b2_idx
        if ffd_2d !== nothing && !isempty(mov_local)
            pts2 = _coords_to_2d(cfg.mesh.coordinate_system, stage.X_surf0, mov_local)
            zone_embs_2d[iz] = embed_points(
                ffd_2d.nodes[b2_idx].block, pts2;
                point_indices = mov_local, check_residual = false
            )
        else
            zone_embs_2d[iz] = nothing
        end
        smap, slides = _build_zone_endwall_maps(
            cfg, zc, zone, stage.X_surf0, s2v, v2s, mov_local, ffd_2d;
            block_idx_2d = b2_idx
        )
        spanwise_maps[iz] = smap
        endwall_slides[iz] = slides
        axisym_boundaries[iz] = _build_zone_axisym_boundaries(
            cfg, zone, stage.X_surf0, v2s, ffd_2d, mp_patches;
            zc = zc, mov_local = mov_local, slides = slides, block_idx_2d = b2_idx
        )
        tm_specs[iz] = _build_zone_tm_smooth_spec(
            cfg.mesh, zc, zone, ew_patches, mp_patches, stage.topo.symmetry
        )
    end

    child3d_par_embs_2d = Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}(
        nothing, ffd_tree === nothing ? 0 : length(ffd_tree.nodes)
    )
    if ffd_tree !== nothing && ffd_2d !== nothing && has_2d_parent
        cs_cyl = cfg.mesh.coordinate_system::CylindricalCoordSystem
        for nid in eachindex(ffd_tree.nodes)
            p2 = merid_parents_3d[nid]
            p2 > 0 || continue
            cp3 = ffd_tree.nodes[nid].base_cp_flat
            pts2 = _coords_to_2d(cs_cyl, cp3, collect(1:size(cp3, 2)))
            child3d_par_embs_2d[nid] = embed_points(
                ffd_2d.nodes[p2].block, pts2; check_residual = false
            )
        end
    end

    dvs_vec = AbstractDesignVariable[build_design_variable(d; ref_registry = ref_reg)
                                     for d in cfg.design_variables]
    scs_vec = AbstractBoundaryConstraint[]
    for sc in cfg.surface_constraints
        if sc.kind in (:mirrored_cp, :plane_projection)
            if sc.kind === :plane_projection && isempty(sc.node_indices) &&
               !isempty(sc.patch_names)
                n_z == 1 || throw(
                    ConfigError(
                    "`build_session` supports patch-based `plane_projection` constraint `$(sc.name)` only on single-zone meshes (got $n_z zones)."
                )
                )
                nidx = _resolve_sc_node_indices(sc, mesh.zones[1], zone_v2s[1])
                sc_resolved = SurfaceConstraintConfig(
                    sc.name, sc.kind, sc.patch_names, sc.src_indices,
                    sc.mirror_indices, sc.clamped_indices, nidx,
                    sc.origin, sc.normal, sc.ref_plane
                )
                push!(scs_vec, build_planar_constraint(sc_resolved; ref_registry = ref_reg))
            else
                push!(scs_vec, build_planar_constraint(sc; ref_registry = ref_reg))
            end
        elseif sc.kind in (:endwall_projection, :mixing_plane)
            push!(
                scs_vec,
                _build_turbo_surface_constraint(sc, cfg, ffd_2d, mesh, zone_v2s)
            )
        else
            throw(
                ConfigError(
                "`build_session` does not yet support surface constraint `$(sc.name)` of kind `:$(sc.kind)`."
            )
            )
        end
    end
    # Keep `post_volume_constraints` empty when endwalls are already embedded inside
    # the Dirichlet `X_surf` via `_SpanwiseEndwallMap` / `_AutoEndwallSlide` (avoids
    # post-solve boundary-layer slamming).
    has_auto_ew_surf = any(!isnothing, spanwise_maps) || any(!isempty, endwall_slides)
    post_volume_constraints = [EndwallProjectionConstraint{Float64}[] for _ in 1:n_z]
    if !has_auto_ew_surf
        auto_ew_surf, post_volume_constraints = _build_auto_endwall_constraints(
            cfg, mesh, zone_v2s
        )
        append!(scs_vec, auto_ew_surf)
    end

    dvs_tup = Tuple(dvs_vec)
    scs_tup = Tuple(scs_vec)

    _validate_session_config_and_indices(cfg, ffd_tree, ffd_2d, scs_vec, stages)

    P0_2d = ffd_2d === nothing ? zeros(Float64, 2, 0) :
            copy(ffd_2d.nodes[1].base_cp_flat)
    n_cp_2d = ffd_2d === nothing ? (1, 1) : ffd_2d.nodes[1].n_cp
    clamped_2d = ffd_2d === nothing ? ((0, 0), (0, 0)) : ffd_2d.nodes[1].clamped_faces

    has_ffd = (ffd_tree !== nothing || ffd_2d !== nothing) && !isempty(dvs_tup)
    swirl_precond = cfg.ffd !== nothing && cfg.ffd.turbomachinery !== nothing &&
                    cfg.ffd.turbomachinery.swirl_preconditioning
    # Always populate CP metadata whenever any FFD block exists so direct 4-arg
    # `_apply_session_cp_and_surface!` works cleanly even on zero-DV sessions.
    surf_map = if ffd_tree !== nothing
        nb = length(ffd_tree.nodes)
        cp_offsets = Vector{Int}(undef, nb)
        n_cps = Vector{NTuple{3, Int}}(undef, nb)
        clamped = Vector{NTuple{3, Tuple{Int, Int}}}(undef, nb)
        off = 0
        for nid in 1:nb
            node = ffd_tree.nodes[nid]
            cp_offsets[nid] = off
            n_cps[nid] = node.n_cp
            clamped[nid] = node.clamped_faces
            off += size(node.base_cp_flat, 2)
        end
        P0_all = Matrix{Float64}(undef, 3, off)
        for nid in 1:nb
            node = ffd_tree.nodes[nid]
            nt = size(node.base_cp_flat, 2)
            o = cp_offsets[nid]
            P0_all[:, (o + 1):(o + nt)] .= node.base_cp_flat
        end
        _SessionSurfMap(
            has_ffd, P0_all, cp_offsets, n_cps, clamped, dvs_tup, scs_tup,
            ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals, P0_2d, n_cp_2d, clamped_2d,
            merid_parents_3d, child3d_par_embs_2d, has_2d_parent,
            spanwise_maps, endwall_slides, axisym_boundaries, zone_2d_block_idx,
            swirl_precond, swirl_decay_zones, tm_specs
        )
    elseif ffd_2d !== nothing
        node2 = ffd_2d.nodes[1]
        n2 = size(node2.base_cp_flat, 2)
        P0_2d_3 = zeros(Float64, 3, n2)
        P0_2d_3[1:2, :] .= node2.base_cp_flat
        _SessionSurfMap(
            has_ffd, P0_2d_3, Int[0],
            NTuple{3, Int}[(node2.n_cp[1], node2.n_cp[2], 1)],
            NTuple{3, Tuple{Int, Int}}[(
                node2.clamped_faces[1], node2.clamped_faces[2], (0, 0))],
            dvs_tup, scs_tup, nothing, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals, P0_2d, n_cp_2d, clamped_2d,
            merid_parents_3d, child3d_par_embs_2d, has_2d_parent,
            spanwise_maps, endwall_slides, axisym_boundaries, zone_2d_block_idx,
            swirl_precond, swirl_decay_zones, tm_specs
        )
    else
        _SessionSurfMap(
            false, zeros(Float64, 3, 0), Int[], NTuple{3, Int}[],
            NTuple{3, Tuple{Int, Int}}[], dvs_tup, scs_tup, ffd_tree,
            zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals, P0_2d, n_cp_2d, clamped_2d,
            merid_parents_3d, child3d_par_embs_2d, has_2d_parent,
            spanwise_maps, endwall_slides, axisym_boundaries, zone_2d_block_idx,
            swirl_precond, swirl_decay_zones, tm_specs
        )
    end

    pipe = DeformationPipeline(
        surf_map, Tuple(stages); method = method, threaded = threaded
    )
    cset, c_zids, c_lmaps = _build_session_constraints(
        cfg, mesh, zone_v2s, ref_reg, threaded
    )
    return DeformationSession(
        cfg, mesh, ref_reg, ffd_tree, dvs_tup, scs_tup, pipe, cset,
        c_zids, c_lmaps, zone_s2v, total_dv_params(dvs_tup), n_total_outputs(cset),
        ffd_2d, post_volume_constraints
    )
end

function build_session(
        cfg_path::AbstractString;
        method::Symbol = :tree,
        threaded::Bool = true
)::DeformationSession
    return build_session(load_config(cfg_path); method = method, threaded = threaded)
end

function _post_vol_zone!(
        xv::Matrix{T}, pcs::Vector{EndwallProjectionConstraint{T}}
) where {T <: AbstractFloat}
    @inbounds for c in pcs
        apply_endwall_projection!(xv, c)
    end
    return nothing
end

"""
    apply_session_post_volume!(X_vol::AbstractMatrix, session::DeformationSession, iz::Int) -> nothing

Apply any post-IDWarp volume constraints (such as axisymmetric endwall projections fitted
from `turbomachinery.endwall_patches`) to zone `iz` coordinates `X_vol` in place.
"""
function apply_session_post_volume!(
        X_vol::AbstractMatrix{T},
        session::DeformationSession{T},
        iz::Int
) where {T <: AbstractFloat}
    pcs = session.post_volume_constraints[iz]
    isempty(pcs) && return nothing
    if X_vol isa Matrix{T}
        _post_vol_zone!(X_vol, pcs)
    else
        tmp = Matrix{T}(X_vol)
        _post_vol_zone!(tmp, pcs)
        copyto!(X_vol, tmp)
    end
    return nothing
end

"""
    deform!(session::DeformationSession, alpha::AbstractVector) -> DeformableMesh

Deform all zones of `session` for design-variable vector `alpha`, apply any post-IDWarp
volume constraints, write deformed node coordinates into `session.mesh.zones[iz].coords`,
and return `session.mesh`.
"""
function deform!(session::DeformationSession, alpha::AbstractVector)::DeformableMesh
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
    sm = session.pipeline.surf_map!
    if _uses_composite_session(sm)
        deform_session_composite!(X_vols, session, alpha)
        for iz in eachindex(session.mesh.zones)
            copyto!(session.mesh.zones[iz].coords, X_vols[iz])
        end
        return session.mesh
    end
    deform!(X_vols, session.pipeline, alpha)
    for iz in eachindex(session.mesh.zones)
        apply_session_post_volume!(X_vols[iz], session, iz)
        copyto!(session.mesh.zones[iz].coords, X_vols[iz])
    end
    return session.mesh
end

function _maybe_smooth_zone_conformal_tm!(
        X_vol::AbstractMatrix{T},
        zone::UnstructuredZone{T},
        X_vol0::AbstractMatrix{T},
        sm,
        iz::Int,
        dP2_blk;
        has_2d_delta::Bool = false,
        threaded::Bool = true
)::Bool where {T <: AbstractFloat}
    sm.ffd_2d === nothing && return false
    sm.coord_sys isa CylindricalCoordSystem || return false
    iz <= length(sm.tm_specs) || return false
    spec = sm.tm_specs[iz]
    spec === nothing && return false
    cached = spec.cache[]
    cached === :disabled && return false
    b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
    blk0 = sm.ffd_2d.nodes[b2i].block
    blk1 = (dP2_blk !== nothing && any(!iszero, dP2_blk)) ?
           _build_deformed_ffd2d(blk0, dP2_blk) : blk0
    smoother = cached
    if smoother === nothing
        smoother = build_conformal_tm_smoother(
            zone, X_vol0, blk0, sm.coord_sys,
            spec.blade_verts, spec.hub_verts, spec.shroud_verts;
            fixed_verts = spec.fixed_verts,
            inlet_verts = spec.inlet_verts,
            outlet_verts = spec.outlet_verts,
            per_pairs = spec.per_pairs,
            n_blades = spec.n_blades,
            threaded = threaded
        )
        if smoother === nothing
            spec.cache[] = :disabled
            return false
        end
        spec.cache[] = smoother
    end
    return smooth_conformal_tm!(
        X_vol, smoother, blk1; has_2d_delta = has_2d_delta, threaded = threaded
    )
end

"""
    deform_session_composite!(X_vols, session, alpha; cp_deltas_3d=nothing, cp_deltas_2d=nothing) -> nothing

Evaluate explicit two-layer composite volume deformation `X_vol = F_2D(IDWarp(X_surf_3D))`
when a 2D meridional FFD is active in cylindrical coordinates, falling back cleanly to pure
single-stage IDWarp whenever the clamped 2D displacement is identically zero or coordinates
are non-cylindrical.

Stage 1 deforms surfaces and runs IDWarp strictly inside the clean reference axial passage
(`dP_2d = nothing`). Stage 2 pushes forward every volume vertex through the synchronized
2D cylindrical flowpath mapping `F_2D`, guaranteeing zero periodic/endwall penetration. Stage 3
applies any remaining `post_volume_constraints`.
"""
function deform_session_composite!(
        X_vols::AbstractVector{<:AbstractMatrix{T}},
        session::DeformationSession{T},
        alpha::AbstractVector{T};
        cp_deltas_3d::Union{Nothing, AbstractMatrix{T}} = nothing,
        cp_deltas_2d::Union{Nothing, AbstractMatrix{T}} = nothing,
        vol_2d_embs::Union{Nothing, AbstractVector} = nothing,
        apply_smoother::Bool = true
) where {T <: AbstractFloat}
    zones = session.pipeline.zones
    length(X_vols) == length(zones) || throw(
        ArgumentError("`X_vols` length ($(length(X_vols))) must match zones ($(length(zones))).")
    )
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    sm = session.pipeline.surf_map!
    nz = length(zones)

    dP3 = if sm.ffd_tree !== nothing
        buf = if sm.has_ffd
            d = zeros(T, size(sm.P0))
            _eval_dvs_to_dP!(d, sm.P0, sm.dvs, collect(T, alpha))
            d
        else
            zeros(T, 3, sum(size(n.base_cp_flat, 2) for n in sm.ffd_tree.nodes))
        end
        if cp_deltas_3d !== nothing && size(cp_deltas_3d) == size(buf)
            buf .+= cp_deltas_3d
        end
        buf
    elseif sm.has_ffd && size(sm.P0, 1) >= 2
        d = zeros(T, size(sm.P0))
        _eval_dvs_to_dP!(d, sm.P0, sm.dvs, collect(T, alpha))
        d
    else
        zeros(T, 3, 0)
    end

    dP2 = if sm.ffd_2d !== nothing
        nt2_tot = sum(size(n.base_cp_flat, 2) for n in sm.ffd_2d.nodes)
        buf2 = zeros(T, 2, nt2_tot)
        if sm.ffd_tree === nothing && sm.has_ffd && size(dP3, 1) >= 2 &&
           size(dP3, 2) == nt2_tot
            @views buf2 .= dP3[1:2, :]
        end
        if cp_deltas_2d !== nothing && size(cp_deltas_2d) == size(buf2)
            buf2 .+= cp_deltas_2d
        end
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(buf2[:, (off2 + 1):(off2 + nt2)]),
                node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
        buf2
    else
        nothing
    end

    use_composite = sm.ffd_2d !== nothing && dP2 !== nothing &&
                    sm.coord_sys isa CylindricalCoordSystem && any(!iszero, dP2)
    method = session.pipeline.method
    threaded = session.pipeline.threaded

    use_swirl = sm.swirl_preconditioning && sm.coord_sys isa CylindricalCoordSystem &&
                sm.ffd_tree !== nothing
    swirl_fields = use_swirl ? Vector{Union{Nothing, SwirlField{T}}}(nothing, nz) : nothing
    X_surf0s = use_swirl ? [z.X_surf0 for z in zones] : nothing

    if !use_composite
        X_surfs = [copy(z.X_surf0) for z in zones]
        if sm.ffd_tree !== nothing || sm.has_ffd
            dP_eff = sm.ffd_tree === nothing && dP2 !== nothing &&
                     size(dP3, 2) == size(dP2, 2) ?
            begin
                tmp = copy(dP3)
                @views tmp[1:2, :] .= dP2
                tmp
            end : copy(dP3)
            _apply_session_cp_and_surface!(
                X_surfs, sm, dP_eff;
                X_surf0s = X_surf0s, swirl_fields_out = swirl_fields
            )
        end
        for iz in 1:nz
            stage = zones[iz]
            sf = swirl_fields === nothing ? nothing : swirl_fields[iz]
            if X_surfs[iz] == stage.X_surf0 && sf === nothing
                copyto!(X_vols[iz], stage.X_vol0)
            else
                deform_volume_idwarp!(
                    X_vols[iz], stage.X_vol0, X_surfs[iz],
                    stage.topo, stage.conn, stage.extractor, stage.state;
                    method = method, threaded = threaded
                )
                sf !== nothing && apply_swirl_transform!(X_vols[iz], sf; sign = one(T))
                apply_smoother && _maybe_smooth_zone_conformal_tm!(
                    X_vols[iz], session.mesh.zones[iz], stage.X_vol0, sm, iz, nothing;
                    has_2d_delta = false, threaded = threaded
                )
            end
            apply_session_post_volume!(X_vols[iz], session, iz)
        end
        return nothing
    end

    # Stage 1: Reference axial passage deformation (3D FFD + reference endwalls + IDWarp).
    # Skip structurally for any zone whose coupled 3D FFD blocks all have zero deltas.
    X_surfs_mid = [copy(z.X_surf0) for z in zones]
    if sm.ffd_tree !== nothing && any(!iszero, dP3)
        dP3_work = copy(dP3)
        _apply_session_cp_and_surface!(
            X_surfs_mid, sm, dP3_work, nothing;
            X_surf0s = X_surf0s, swirl_fields_out = swirl_fields
        )
    end
    for iz in 1:nz
        stage = zones[iz]
        b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
        dP2_blk = _slice_dP2(dP2, sm.ffd_2d, b2i)
        has_2d_here = any(!iszero, dP2_blk)
        has_zone_dP3 = _zone_has_active_3d_dP(sm, iz, dP3)
        sf = (has_zone_dP3 && swirl_fields !== nothing) ? swirl_fields[iz] : nothing
        is_base = !has_zone_dP3 || (X_surfs_mid[iz] == stage.X_surf0 && sf === nothing)
        if is_base
            copyto!(X_vols[iz], stage.X_vol0)
        else
            deform_volume_idwarp!(
                X_vols[iz], stage.X_vol0, X_surfs_mid[iz],
                stage.topo, stage.conn, stage.extractor, stage.state;
                method = method, threaded = threaded
            )
            sf !== nothing && apply_swirl_transform!(X_vols[iz], sf; sign = one(T))
        end
        # Stage 2: Synchronized 2D cylindrical flowpath mapping over the entire volume.
        ffd2d_blk = sm.ffd_2d.nodes[b2i].block
        bemb = (vol_2d_embs !== nothing && iz <= length(vol_2d_embs)) ?
               vol_2d_embs[iz] : nothing
        apply_meridional_2d_map!(
            X_vols[iz], ffd2d_blk, dP2_blk, sm.coord_sys;
            base_emb = bemb, is_baseline = is_base, threaded = threaded
        )
        if apply_smoother && (!is_base || has_2d_here)
            _maybe_smooth_zone_conformal_tm!(
                X_vols[iz], session.mesh.zones[iz], stage.X_vol0, sm, iz, dP2_blk;
                has_2d_delta = has_2d_here, threaded = threaded
            )
        end
        # Stage 3: Post-volume constraints (empty when auto endwalls are embedded).
        apply_session_post_volume!(X_vols[iz], session, iz)
    end
    return nothing
end

@inline _eval_session_cs_tuple!(
    ::AbstractVector, ::Int, ::Tuple{}, ::Vector{Int}, ::Vector{Vector{Int}},
    ::Int, ::AbstractVector
) = nothing
@inline function _eval_session_cs_tuple!(
        g_out::AbstractVector,
        offset::Int,
        cs::Tuple,
        zone_ids::Vector{Int},
        local_maps::Vector{Vector{Int}},
        idx::Int,
        X_surfs::AbstractVector
)
    c = first(cs)
    iz = zone_ids[idx]
    lmap = local_maps[idx]
    Xs = X_surfs[iz]
    X_loc = Xs[:, lmap]
    next_off = eval_constraint!(g_out, offset, c, X_loc)
    return _eval_session_cs_tuple!(
        g_out, next_off, Base.tail(cs), zone_ids, local_maps, idx + 1, X_surfs
    )
end

function _eval_session_cs_only!(
        g_out::AbstractVector,
        X_surfs::Vector{<:Matrix},
        cs::Tuple,
        zone_ids::Vector{Int},
        local_maps::Vector{Vector{Int}}
)
    _eval_session_cs_tuple!(g_out, 1, cs, zone_ids, local_maps, 1, X_surfs)
    return nothing
end

function _eval_session_cs_wrap!(
        g_out::AbstractVector,
        alpha::AbstractVector,
        surf_map!::_SessionSurfMap,
        X_surf0s::Vector{<:Matrix},
        cs::Tuple,
        zone_ids::Vector{Int},
        local_maps::Vector{Vector{Int}}
)
    X_surfs = [copy(x0) for x0 in X_surf0s]
    surf_map!(X_surfs, alpha)
    _eval_session_cs_only!(g_out, X_surfs, cs, zone_ids, local_maps)
    return nothing
end

"""
    eval_session_constraints!(g_out, session::DeformationSession, alpha)

Evaluate all configured geometric constraints in `session` on the deformed surface
coordinates for `alpha` (skipping volume IDWarp). Writes outputs into `g_out` and returns
`nothing`.
"""
function eval_session_constraints!(
        g_out::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T}
) where {T <: AbstractFloat}
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(g_out) == session.n_constraints || throw(
        ArgumentError("`g_out` length ($(length(g_out))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    if session.n_constraints == 0
        return nothing
    end
    X_surf0s = [z.X_surf0 for z in session.pipeline.zones]
    sm = session.pipeline.surf_map!
    if _uses_composite_session(sm)
        a_vec = collect(T, alpha)
        X_surfs_mid, _, dP2, sf_tmpls, dtheta_srcs = _composite_eval_stage1_surf(
            session, a_vec
        )
        X_surfs_world = [copy(x) for x in X_surfs_mid]
        for iz in eachindex(X_surfs_world)
            if sf_tmpls[iz] !== nothing
                _apply_swirl_dtheta!(
                    X_surfs_world[iz], sf_tmpls[iz], dtheta_srcs[iz]; sign = one(T)
                )
            end
            if sm.ffd_2d !== nothing
                b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
                dP2_blk = _slice_dP2(dP2, sm.ffd_2d, b2i)
                ffd2d_blk = sm.ffd_2d.nodes[b2i].block
                apply_meridional_2d_map!(
                    X_surfs_world[iz], ffd2d_blk, dP2_blk, sm.coord_sys;
                    is_baseline = false, threaded = session.pipeline.threaded
                )
            end
        end
        _eval_session_cs_only!(
            g_out, X_surfs_world, session.constraints.constraints,
            session.constraint_zone_ids, session.constraint_local_maps
        )
        return nothing
    end
    _eval_session_cs_wrap!(
        g_out, alpha, sm, X_surf0s,
        session.constraints.constraints, session.constraint_zone_ids,
        session.constraint_local_maps
    )
    return nothing
end

# --- Unified Composite Split-Stage Forward & Reverse AD Helpers (Phase 1e) ---

function _composite_build_swirl_tmpls(
        sm, X_surf0s::Vector{Matrix{T}}
)::Vector{Union{Nothing, SwirlField{T}}} where {T <: AbstractFloat}
    nz = length(X_surf0s)
    tmpls = Vector{Union{Nothing, SwirlField{T}}}(nothing, nz)
    (sm.swirl_preconditioning && sm.coord_sys isa CylindricalCoordSystem &&
     sm.ffd_tree !== nothing) || return tmpls
    for iz in 1:nz
        ml = sm.mov_locals[iz]
        isempty(ml) && continue
        use_decay = iz <= length(sm.swirl_decay_zones) && sm.swirl_decay_zones[iz]
        tmpls[iz] = use_decay ?
                    build_swirl_field(X_surf0s[iz], X_surf0s[iz], ml, sm.coord_sys) :
                    build_swirl_field(
            X_surf0s[iz], X_surf0s[iz], ml, sm.coord_sys; L_decay = Inf
        )
    end
    return tmpls
end

function _composite_has_active_tm(sm)::Bool
    for spec in sm.tm_specs
        spec === nothing && continue
        spec.cache[] === :disabled && continue
        return true
    end
    return false
end

function _composite_stage0_dP!(
        dP3::Matrix{T}, dP2::Matrix{T}, sm, alpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    fill!(dP3, zero(T))
    fill!(dP2, zero(T))
    if sm.has_ffd
        dP_raw = zeros(T, size(sm.P0))
        _eval_dvs_to_dP!(dP_raw, sm.P0, sm.dvs, alpha)
        if sm.ffd_tree !== nothing
            copyto!(dP3, dP_raw)
        elseif sm.ffd_2d !== nothing && size(dP_raw, 1) >= 2
            nt2 = min(size(dP_raw, 2), size(dP2, 2))
            @views dP2[:, 1:nt2] .= dP_raw[1:2, 1:nt2]
        end
    end
    if sm.ffd_2d !== nothing
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(dP2[:, (off2 + 1):(off2 + nt2)]),
                node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
    end
    return nothing
end

function _composite_stage1_surf_kernel!(
        X_surfs_mid::Vector{Matrix{T}},
        dtheta_srcs::Vector{Vector{T}},
        geom::_SessionGeomCore{T},
        X_surf0s::Vector{Matrix{T}},
        dP3::Matrix{T},
        dP2::Matrix{T},
        sf_tmpls::Vector{Union{Nothing, SwirlField{T}}}
)::Nothing where {T <: AbstractFloat}
    nz = length(X_surf0s)
    for iz in 1:nz
        copyto!(X_surfs_mid[iz], X_surf0s[iz])
    end
    if geom.ffd_tree !== nothing
        dP3_work = copy(dP3)
        _apply_session_cp_and_surface_impl!(
            X_surfs_mid, geom, dP3_work, nothing,
            X_surf0s, nothing, sf_tmpls, dtheta_srcs
        )
    else
        for iz in 1:nz
            fill!(dtheta_srcs[iz], zero(T))
        end
    end
    return nothing
end

function _composite_eval_stage1_surf(
        session::DeformationSession{T}, alpha::Vector{T}
) where {T <: AbstractFloat}
    sm = session.pipeline.surf_map!
    nz = length(session.pipeline.zones)
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    n3 = sm.ffd_tree === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_tree.nodes; init = 0)
    n2 = sm.ffd_2d === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_2d.nodes; init = 0)
    dP3 = zeros(T, 3, n3)
    dP2 = zeros(T, 2, n2)
    _composite_stage0_dP!(dP3, dP2, sm, alpha)
    sf_tmpls = _composite_build_swirl_tmpls(sm, X_surf0s)
    dtheta_srcs = [zeros(T, tmpl === nothing ? 0 : length(tmpl.z_src)) for tmpl in sf_tmpls]
    X_surfs_mid = [copy(x0) for x0 in X_surf0s]
    _composite_stage1_surf_kernel!(
        X_surfs_mid, dtheta_srcs, _geom_core(sm), X_surf0s, dP3, dP2, sf_tmpls
    )
    return X_surfs_mid, dP3, dP2, sf_tmpls, dtheta_srcs
end

function _composite_stage0_jvp!(
        dP3::Matrix{T}, dP2::Matrix{T}, ddP3::Matrix{T}, ddP2::Matrix{T},
        sm, alpha::Vector{T}, dalpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    fill!(dP3, zero(T))
    fill!(dP2, zero(T))
    fill!(ddP3, zero(T))
    fill!(ddP2, zero(T))
    if sm.has_ffd
        dP_raw = zeros(T, size(sm.P0))
        ddP_raw = zeros(T, size(sm.P0))
        Enzyme.autodiff(
            Enzyme.Forward, _eval_dvs_to_dP!,
            Duplicated(dP_raw, ddP_raw), Const(sm.P0), Const(sm.dvs),
            Duplicated(alpha, dalpha)
        )
        if sm.ffd_tree !== nothing
            copyto!(dP3, dP_raw)
            copyto!(ddP3, ddP_raw)
        elseif sm.ffd_2d !== nothing && size(dP_raw, 1) >= 2
            nt2 = min(size(dP_raw, 2), size(dP2, 2))
            @views dP2[:, 1:nt2] .= dP_raw[1:2, 1:nt2]
            @views ddP2[:, 1:nt2] .= ddP_raw[1:2, 1:nt2]
        end
    end
    if sm.ffd_2d !== nothing
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(dP2[:, (off2 + 1):(off2 + nt2)]), node2.n_cp, node2.clamped_faces
            )
            apply_face_clamping_flat!(
                @view(ddP2[:, (off2 + 1):(off2 + nt2)]), node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
    end
    return nothing
end

function _composite_stage0_vjp!(
        alpha_bar::Vector{T}, sm, alpha::Vector{T},
        dP3_bar::Matrix{T}, dP2_bar::Matrix{T}
)::Nothing where {T <: AbstractFloat}
    fill!(alpha_bar, zero(T))
    sm.has_ffd || return nothing
    dP_raw = zeros(T, size(sm.P0))
    dP_bar = zeros(T, size(sm.P0))
    if sm.ffd_tree !== nothing
        copyto!(dP_bar, dP3_bar)
    elseif sm.ffd_2d !== nothing && size(dP_bar, 1) >= 2
        dP2_c = copy(dP2_bar)
        off2 = 0
        for node2 in sm.ffd_2d.nodes
            nt2 = size(node2.base_cp_flat, 2)
            apply_face_clamping_flat!(
                @view(dP2_c[:, (off2 + 1):(off2 + nt2)]), node2.n_cp, node2.clamped_faces
            )
            off2 += nt2
        end
        nt2 = min(size(dP_bar, 2), size(dP2_c, 2))
        @views dP_bar[1:2, 1:nt2] .= dP2_c[:, 1:nt2]
    end
    Enzyme.autodiff(
        Enzyme.Reverse, _eval_dvs_to_dP!,
        Duplicated(dP_raw, dP_bar), Const(sm.P0), Const(sm.dvs),
        Duplicated(alpha, alpha_bar)
    )
    return nothing
end

function _composite_session_jvp!(
        dX_vols::AbstractVector{<:AbstractMatrix{T}},
        dg_out::AbstractVector{T},
        session::DeformationSession{T},
        alpha::Vector{T},
        dalpha::Vector{T}
)::Nothing where {T <: AbstractFloat}
    sm = session.pipeline.surf_map!
    _composite_has_active_tm(sm) &&
        @warn("ConformalTMSmoother is active; composite AD currently differentiates Stage 1+2 only (pass `apply_smoother=false` to primal when comparing against FD).")
    nz = length(session.pipeline.zones)
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    n3 = sm.ffd_tree === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_tree.nodes; init = 0)
    n2 = sm.ffd_2d === nothing ? 0 :
         sum(size(n.base_cp_flat, 2) for n in sm.ffd_2d.nodes; init = 0)
    dP3 = zeros(T, 3, n3)
    ddP3 = zeros(T, 3, n3)
    dP2 = zeros(T, 2, n2)
    ddP2 = zeros(T, 2, n2)
    _composite_stage0_jvp!(dP3, dP2, ddP3, ddP2, sm, alpha, dalpha)

    sf_tmpls = _composite_build_swirl_tmpls(sm, X_surf0s)
    dtheta_srcs = [zeros(T, t === nothing ? 0 : length(t.z_src)) for t in sf_tmpls]
    ddtheta_srcs = [zeros(T, length(dt)) for dt in dtheta_srcs]
    X_surfs_mid = [copy(x0) for x0 in X_surf0s]
    dX_surfs_mid = [zeros(T, size(x0)) for x0 in X_surf0s]
    Enzyme.autodiff(
        Enzyme.Forward, _composite_stage1_surf_kernel!,
        Duplicated(X_surfs_mid, dX_surfs_mid),
        Duplicated(dtheta_srcs, ddtheta_srcs),
        Const(_geom_core(sm)), Const(X_surf0s),
        Duplicated(dP3, ddP3), Duplicated(dP2, ddP2),
        Const(sf_tmpls)
    )

    # Stage 1b: Volume IDWarp JVP (primal + tangent)
    X_vols_sw = [copy(z.X_vol0) for z in session.pipeline.zones]
    dX_vols_sw = [zeros(T, size(z.X_vol0)) for z in session.pipeline.zones]
    for iz in 1:nz
        stg = session.pipeline.zones[iz]
        deform_volume_idwarp!(
            X_vols_sw[iz], stg.X_vol0, X_surfs_mid[iz],
            stg.topo, stg.conn, stg.extractor, stg.state;
            method = session.pipeline.method, threaded = session.pipeline.threaded
        )
    end
    _volume_jvp_zones!(
        dX_vols_sw, session.pipeline.X_vol_bufs, X_surfs_mid, dX_surfs_mid,
        session.pipeline.zones, session.pipeline.method, session.pipeline.threaded, Val(1)
    )

    # Stage 1c (+Swirl) + Stage 2 (exact-IFT F_2D)
    for iz in 1:nz
        if sf_tmpls[iz] !== nothing
            Enzyme.autodiff(
                Enzyme.Forward, _apply_swirl_dtheta_pos!,
                Duplicated(X_vols_sw[iz], dX_vols_sw[iz]),
                Const(sf_tmpls[iz]),
                Duplicated(dtheta_srcs[iz], ddtheta_srcs[iz])
            )
        end
        if sm.ffd_2d !== nothing
            b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
            dP2_blk = Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i))
            ddP2_blk = Matrix{T}(_slice_dP2(ddP2, sm.ffd_2d, b2i))
            ffd2d_blk = sm.ffd_2d.nodes[b2i].block
            nu2, nv2 = n_cp_per_axis(ffd2d_blk)
            cp_def = ffd2d_blk.control_points .+ reshape(dP2_blk, 2, nu2, nv2)
            dcp_def = reshape(ddP2_blk, 2, nu2, nv2)
            cache = _build_f2d_ift_cache(X_vols_sw[iz], ffd2d_blk, sm.coord_sys)
            X_out = similar(X_vols_sw[iz])
            dX_out = zeros(T, size(X_vols_sw[iz]))
            Enzyme.autodiff(
                Enzyme.Forward, _apply_meridional_2d_ift!,
                Duplicated(X_out, dX_out),
                Duplicated(X_vols_sw[iz], dX_vols_sw[iz]),
                Duplicated(cp_def, dcp_def),
                Const(ffd2d_blk.control_points),
                Const(ffd2d_blk.degrees),
                Const(ffd2d_blk.knots),
                Const(sm.coord_sys), Const(cache)
            )
            pcs = session.post_volume_constraints[iz]
            if !isempty(pcs)
                Enzyme.autodiff(
                    Enzyme.Forward, _post_vol_zone!,
                    Duplicated(X_out, dX_out), Const(pcs)
                )
            end
            copyto!(dX_vols[iz], dX_out)
        else
            pcs = session.post_volume_constraints[iz]
            if !isempty(pcs)
                Enzyme.autodiff(
                    Enzyme.Forward, _post_vol_zone!,
                    Duplicated(X_vols_sw[iz], dX_vols_sw[iz]), Const(pcs)
                )
            end
            copyto!(dX_vols[iz], dX_vols_sw[iz])
        end
    end

    if session.n_constraints > 0
        X_surfs_w = [copy(x) for x in X_surfs_mid]
        dX_surfs_w = [copy(dx) for dx in dX_surfs_mid]
        for iz in 1:nz
            if sf_tmpls[iz] !== nothing
                Enzyme.autodiff(
                    Enzyme.Forward, _apply_swirl_dtheta_pos!,
                    Duplicated(X_surfs_w[iz], dX_surfs_w[iz]),
                    Const(sf_tmpls[iz]),
                    Duplicated(dtheta_srcs[iz], ddtheta_srcs[iz])
                )
            end
            if sm.ffd_2d !== nothing
                b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
                dP2_blk = Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i))
                ddP2_blk = Matrix{T}(_slice_dP2(ddP2, sm.ffd_2d, b2i))
                ffd2d_blk = sm.ffd_2d.nodes[b2i].block
                nu2, nv2 = n_cp_per_axis(ffd2d_blk)
                cp_def = ffd2d_blk.control_points .+ reshape(dP2_blk, 2, nu2, nv2)
                dcp_def = reshape(ddP2_blk, 2, nu2, nv2)
                cache = _build_f2d_ift_cache(X_surfs_w[iz], ffd2d_blk, sm.coord_sys)
                X_out = similar(X_surfs_w[iz])
                dX_out = zeros(T, size(X_surfs_w[iz]))
                Enzyme.autodiff(
                    Enzyme.Forward, _apply_meridional_2d_ift!,
                    Duplicated(X_out, dX_out),
                    Duplicated(X_surfs_w[iz], dX_surfs_w[iz]),
                    Duplicated(cp_def, dcp_def),
                    Const(ffd2d_blk.control_points),
                    Const(ffd2d_blk.degrees),
                    Const(ffd2d_blk.knots),
                    Const(sm.coord_sys), Const(cache)
                )
                X_surfs_w[iz] = X_out
                dX_surfs_w[iz] = dX_out
            end
        end
        g_buf = zeros(T, session.n_constraints)
        dg_buf = zeros(T, session.n_constraints)
        Enzyme.autodiff(
            Enzyme.Forward, _eval_session_cs_only!,
            Duplicated(g_buf, dg_buf),
            Duplicated(X_surfs_w, dX_surfs_w),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
        copyto!(dg_out, dg_buf)
    end
    return nothing
end

function _composite_session_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        alpha::Vector{T},
        X_vol_bars::Union{Nothing, AbstractVector{<:AbstractMatrix{T}}},
        g_bar::Union{Nothing, AbstractVector{T}}
)::Nothing where {T <: AbstractFloat}
    sm = session.pipeline.surf_map!
    _composite_has_active_tm(sm) &&
        @warn("ConformalTMSmoother is active; composite AD currently differentiates Stage 1+2 only (pass `apply_smoother=false` to primal when comparing against FD).")
    nz = length(session.pipeline.zones)
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    X_surfs_mid, dP3, dP2, sf_tmpls, dtheta_srcs = _composite_eval_stage1_surf(
        session, alpha
    )
    dP3_bar = zeros(T, size(dP3))
    dP2_bar = zeros(T, size(dP2))
    dtheta_bars = [zeros(T, length(dt)) for dt in dtheta_srcs]
    X_surf_mid_bars = [zeros(T, size(x0)) for x0 in X_surf0s]

    if X_vol_bars !== nothing
        xb_sws = Vector{Matrix{T}}(undef, nz)
        for iz in 1:nz
            stg = session.pipeline.zones[iz]
            X_vol_idw = copy(stg.X_vol0)
            deform_volume_idwarp!(
                X_vol_idw, stg.X_vol0, X_surfs_mid[iz],
                stg.topo, stg.conn, stg.extractor, stg.state;
                method = session.pipeline.method, threaded = session.pipeline.threaded
            )
            X_vol_sw = copy(X_vol_idw)
            if sf_tmpls[iz] !== nothing
                _apply_swirl_dtheta!(
                    X_vol_sw, sf_tmpls[iz], dtheta_srcs[iz]; sign = one(T)
                )
            end
            xb_sw = Matrix{T}(X_vol_bars[iz])
            pcs = session.post_volume_constraints[iz]
            if sm.ffd_2d !== nothing
                b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
                dP2_blk = Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i))
                ffd2d_blk = sm.ffd_2d.nodes[b2i].block
                nu2, nv2 = n_cp_per_axis(ffd2d_blk)
                cp_def = ffd2d_blk.control_points .+ reshape(dP2_blk, 2, nu2, nv2)
                dcp_def_bar = zeros(T, 2, nu2, nv2)
                cache = _build_f2d_ift_cache(X_vol_sw, ffd2d_blk, sm.coord_sys)
                X_out = similar(X_vol_sw)
                if !isempty(pcs)
                    _apply_meridional_2d_ift!(
                        X_out, X_vol_sw, cp_def, ffd2d_blk.control_points,
                        ffd2d_blk.degrees, ffd2d_blk.knots, sm.coord_sys, cache
                    )
                    Enzyme.autodiff(
                        Enzyme.Reverse, _post_vol_zone!,
                        Duplicated(X_out, xb_sw), Const(pcs)
                    )
                end
                xb_out = copy(xb_sw)
                fill!(xb_sw, zero(T))
                Enzyme.autodiff(
                    Enzyme.Reverse, _apply_meridional_2d_ift!,
                    Duplicated(X_out, xb_out),
                    Duplicated(X_vol_sw, xb_sw),
                    Duplicated(cp_def, dcp_def_bar),
                    Const(ffd2d_blk.control_points),
                    Const(ffd2d_blk.degrees),
                    Const(ffd2d_blk.knots),
                    Const(sm.coord_sys), Const(cache)
                )
                @views _slice_dP2(dP2_bar, sm.ffd_2d, b2i) .+= reshape(dcp_def_bar, 2, :)
            elseif !isempty(pcs)
                X_tmp_post = copy(X_vol_sw)
                Enzyme.autodiff(
                    Enzyme.Reverse, _post_vol_zone!,
                    Duplicated(X_tmp_post, xb_sw), Const(pcs)
                )
            end
            if sf_tmpls[iz] !== nothing
                X_tmp = copy(X_vol_idw)
                dt_bar = zeros(T, length(dtheta_srcs[iz]))
                Enzyme.autodiff(
                    Enzyme.Reverse, _apply_swirl_dtheta_pos!,
                    Duplicated(X_tmp, xb_sw),
                    Const(sf_tmpls[iz]),
                    Duplicated(dtheta_srcs[iz], dt_bar)
                )
                dtheta_bars[iz] .+= dt_bar
            end
            xb_sws[iz] = xb_sw
        end
        idw_surf_bars = [zeros(T, size(x0)) for x0 in X_surf0s]
        _volume_vjp_zones!(
            idw_surf_bars, xb_sws, session.pipeline.X_vol_bufs, X_surfs_mid,
            session.pipeline.zones, session.pipeline.method,
            session.pipeline.threaded, Val(1)
        )
        for iz in 1:nz
            X_surf_mid_bars[iz] .+= idw_surf_bars[iz]
        end
    end

    if g_bar !== nothing && session.n_constraints > 0
        X_surfs_sw = [copy(x) for x in X_surfs_mid]
        X_surfs_w = [copy(x) for x in X_surfs_mid]
        f2d_caches = Vector{Any}(nothing, nz)
        for iz in 1:nz
            if sf_tmpls[iz] !== nothing
                _apply_swirl_dtheta!(
                    X_surfs_sw[iz], sf_tmpls[iz], dtheta_srcs[iz]; sign = one(T)
                )
            end
            copyto!(X_surfs_w[iz], X_surfs_sw[iz])
            if sm.ffd_2d !== nothing
                b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
                dP2_blk = Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i))
                ffd2d_blk = sm.ffd_2d.nodes[b2i].block
                nu2, nv2 = n_cp_per_axis(ffd2d_blk)
                cp_def = ffd2d_blk.control_points .+ reshape(dP2_blk, 2, nu2, nv2)
                cache = _build_f2d_ift_cache(X_surfs_sw[iz], ffd2d_blk, sm.coord_sys)
                f2d_caches[iz] = cache
                _apply_meridional_2d_ift!(
                    X_surfs_w[iz], X_surfs_sw[iz], cp_def, ffd2d_blk.control_points,
                    ffd2d_blk.degrees, ffd2d_blk.knots, sm.coord_sys, cache
                )
            end
        end
        X_surf_w_bars = [zeros(T, size(x)) for x in X_surfs_w]
        g_buf = zeros(T, session.n_constraints)
        g_seed = collect(T, g_bar)
        Enzyme.autodiff(
            Enzyme.Reverse, _eval_session_cs_only!,
            Duplicated(g_buf, g_seed),
            Duplicated(X_surfs_w, X_surf_w_bars),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
        for iz in 1:nz
            xb_s = X_surf_w_bars[iz]
            if sm.ffd_2d !== nothing
                b2i = iz <= length(sm.zone_2d_block_idx) ? sm.zone_2d_block_idx[iz] : 1
                dP2_blk = Matrix{T}(_slice_dP2(dP2, sm.ffd_2d, b2i))
                ffd2d_blk = sm.ffd_2d.nodes[b2i].block
                nu2, nv2 = n_cp_per_axis(ffd2d_blk)
                cp_def = ffd2d_blk.control_points .+ reshape(dP2_blk, 2, nu2, nv2)
                dcp_def_bar = zeros(T, 2, nu2, nv2)
                X_out = similar(X_surfs_sw[iz])
                xb_sw = zeros(T, size(X_surfs_sw[iz]))
                Enzyme.autodiff(
                    Enzyme.Reverse, _apply_meridional_2d_ift!,
                    Duplicated(X_out, xb_s),
                    Duplicated(X_surfs_sw[iz], xb_sw),
                    Duplicated(cp_def, dcp_def_bar),
                    Const(ffd2d_blk.control_points),
                    Const(ffd2d_blk.degrees),
                    Const(ffd2d_blk.knots),
                    Const(sm.coord_sys), Const(f2d_caches[iz])
                )
                @views _slice_dP2(dP2_bar, sm.ffd_2d, b2i) .+= reshape(dcp_def_bar, 2, :)
                xb_s = xb_sw
            end
            if sf_tmpls[iz] !== nothing
                X_tmp = copy(X_surfs_mid[iz])
                dt_bar = zeros(T, length(dtheta_srcs[iz]))
                Enzyme.autodiff(
                    Enzyme.Reverse, _apply_swirl_dtheta_pos!,
                    Duplicated(X_tmp, xb_s),
                    Const(sf_tmpls[iz]),
                    Duplicated(dtheta_srcs[iz], dt_bar)
                )
                dtheta_bars[iz] .+= dt_bar
            end
            X_surf_mid_bars[iz] .+= xb_s
        end
    end

    # Stage 1a reverse
    X_mid_re = [copy(x0) for x0 in X_surf0s]
    dt_re = [zeros(T, length(dt)) for dt in dtheta_srcs]
    Enzyme.autodiff(
        Enzyme.Reverse, _composite_stage1_surf_kernel!,
        Duplicated(X_mid_re, X_surf_mid_bars),
        Duplicated(dt_re, dtheta_bars),
        Const(_geom_core(sm)), Const(X_surf0s),
        Duplicated(dP3, dP3_bar), Duplicated(dP2, dP2_bar),
        Const(sf_tmpls)
    )

    ab_vec = zeros(T, session.n_dv)
    _composite_stage0_vjp!(ab_vec, sm, alpha, dP3_bar, dP2_bar)
    copyto!(alpha_bar, ab_vec)
    return nothing
end

"""
    session_jvp!(dX_vols, dg_out, session::DeformationSession, alpha, dalpha)

Compute forward-mode directional derivatives of both volume coordinates (`dX_vols`) and
geometric constraints (`dg_out`) with respect to design-variable perturbation `dalpha`.
Returns `nothing`.
"""
function session_jvp!(
        dX_vols::AbstractVector{<:AbstractMatrix{T}},
        dg_out::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T},
        dalpha::AbstractVector{T}
) where {T <: AbstractFloat}
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(dalpha) == session.n_dv || throw(
        ArgumentError("`dalpha` length ($(length(dalpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(dX_vols) == length(session.pipeline.zones) || throw(
        ArgumentError("`dX_vols` length ($(length(dX_vols))) must equal number of zones ($(length(session.pipeline.zones))).")
    )
    length(dg_out) == session.n_constraints || throw(
        ArgumentError("`dg_out` length ($(length(dg_out))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    a_vec = collect(T, alpha)
    da_vec = collect(T, dalpha)
    if _uses_composite_session(session.pipeline.surf_map!)
        _composite_session_jvp!(dX_vols, dg_out, session, a_vec, da_vec)
        return nothing
    end
    nz = length(session.pipeline.zones)
    X_surfs = session.pipeline.X_surf_bufs
    dX_surfs = [zeros(T, size(X_surfs[i])) for i in 1:nz]
    _session_surf_jvp!(
        X_surfs, dX_surfs, session.pipeline.surf_map!, session.pipeline.zones, a_vec, da_vec
    )
    _volume_jvp_zones!(
        dX_vols, session.pipeline.X_vol_bufs, X_surfs, dX_surfs,
        session.pipeline.zones, session.pipeline.method, session.pipeline.threaded, Val(1)
    )
    if any(!isempty, session.post_volume_constraints)
        X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
        deform!(X_vols, session.pipeline, a_vec)
        for iz in eachindex(session.post_volume_constraints)
            pcs = session.post_volume_constraints[iz]
            isempty(pcs) && continue
            xv = X_vols[iz]
            dxv = Matrix{T}(dX_vols[iz])
            Enzyme.autodiff(
                Enzyme.Forward,
                _post_vol_zone!,
                Duplicated(xv, dxv),
                Const(pcs)
            )
            copyto!(dX_vols[iz], dxv)
        end
    end
    if session.n_constraints > 0
        g_buf = zeros(T, session.n_constraints)
        dg_buf = zeros(T, session.n_constraints)
        Enzyme.autodiff(
            Enzyme.Forward,
            _eval_session_cs_only!,
            Duplicated(g_buf, dg_buf),
            Duplicated(X_surfs, dX_surfs),
            Const(session.constraints.constraints),
            Const(session.constraint_zone_ids),
            Const(session.constraint_local_maps)
        )
        copyto!(dg_out, dg_buf)
    end
    return nothing
end

"""
    session_constraints_vjp!(alpha_bar, session::DeformationSession, alpha, g_bar)

Compute the fast surface-only reverse-mode gradient `alpha_bar = (∂g/∂alpha)' * g_bar`
for all geometric constraints in `session` without executing volume IDWarp. Overwrites
`alpha_bar` and leaves `g_bar` unmodified. Returns `nothing`.
"""
function session_constraints_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T},
        g_bar::AbstractVector{T}
) where {T <: AbstractFloat}
    length(alpha_bar) == session.n_dv || throw(
        ArgumentError("`alpha_bar` length ($(length(alpha_bar))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(g_bar) == session.n_constraints || throw(
        ArgumentError("`g_bar` length ($(length(g_bar))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    fill!(alpha_bar, zero(T))
    session.n_constraints == 0 && return nothing
    a_vec = collect(T, alpha)
    if _uses_composite_session(session.pipeline.surf_map!)
        _composite_session_vjp!(alpha_bar, session, a_vec, nothing, g_bar)
        return nothing
    end
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    X_surfs = [copy(x0) for x0 in X_surf0s]
    session.pipeline.surf_map!(X_surfs, a_vec)
    X_surf_bars = [zeros(T, size(x0)) for x0 in X_surf0s]
    g_buf = zeros(T, session.n_constraints)
    g_seed = collect(T, g_bar)
    Enzyme.autodiff(
        Enzyme.Reverse,
        _eval_session_cs_only!,
        Duplicated(g_buf, g_seed),
        Duplicated(X_surfs, X_surf_bars),
        Const(session.constraints.constraints),
        Const(session.constraint_zone_ids),
        Const(session.constraint_local_maps)
    )
    _session_surf_vjp!(alpha_bar, session.pipeline.surf_map!, X_surf0s, a_vec, X_surf_bars)
    return nothing
end

"""
    session_vjp!(alpha_bar, session::DeformationSession, alpha, X_vol_bars, g_bar)

Compute the combined reverse-mode gradient
`alpha_bar = (∂X_vol/∂alpha)' * X_vol_bars + (∂g/∂alpha)' * g_bar`. Overwrites
`alpha_bar` and leaves caller cotangent buffers unmodified. Returns `nothing`.
"""
function session_vjp!(
        alpha_bar::AbstractVector{T},
        session::DeformationSession{T},
        alpha::AbstractVector{T},
        X_vol_bars::AbstractVector{<:AbstractMatrix{T}},
        g_bar::AbstractVector{T}
) where {T <: AbstractFloat}
    length(alpha_bar) == session.n_dv || throw(
        ArgumentError("`alpha_bar` length ($(length(alpha_bar))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    length(X_vol_bars) == length(session.pipeline.zones) || throw(
        ArgumentError("`X_vol_bars` length ($(length(X_vol_bars))) must equal number of zones ($(length(session.pipeline.zones))).")
    )
    length(g_bar) == session.n_constraints || throw(
        ArgumentError("`g_bar` length ($(length(g_bar))) must equal `session.n_constraints` ($(session.n_constraints)).")
    )
    v_bar = zeros(T, session.n_dv)
    a_vec = collect(T, alpha)
    if _uses_composite_session(session.pipeline.surf_map!)
        _composite_session_vjp!(
            alpha_bar, session, a_vec, X_vol_bars,
            session.n_constraints > 0 ? g_bar : nothing
        )
        return nothing
    end
    if any(!isempty, session.post_volume_constraints)
        X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
        deform!(X_vols, session.pipeline, a_vec)
        x_bars_post = [Matrix{T}(xb) for xb in X_vol_bars]
        for iz in eachindex(session.post_volume_constraints)
            pcs = session.post_volume_constraints[iz]
            isempty(pcs) && continue
            Enzyme.autodiff(
                Enzyme.Reverse,
                _post_vol_zone!,
                Duplicated(X_vols[iz], x_bars_post[iz]),
                Const(pcs)
            )
        end
        deform_vjp!(v_bar, session.pipeline, a_vec, x_bars_post)
    else
        deform_vjp!(v_bar, session.pipeline, a_vec, X_vol_bars)
    end
    if session.n_constraints > 0
        c_bar = zeros(T, session.n_dv)
        session_constraints_vjp!(c_bar, session, a_vec, g_bar)
        v_bar .+= c_bar
    end
    copyto!(alpha_bar, v_bar)
    return nothing
end

"""
    export_session(session::DeformationSession; output_dir = session.config.output.directory) -> Vector{String}

Export deformed CGNS overwrite files and/or VTK diagnostic files configured in
`session.config.output` into `output_dir`, returning a list of all written file paths.
"""
function export_session(
        session::DeformationSession;
        output_dir::AbstractString = session.config.output.directory
)::Vector{String}
    out = session.config.output
    written = String[]
    mkpath(output_dir)
    if out.cgns_export
        src_map = Dict{String, Vector{Tuple{String, String, Float64}}}()
        for zc in session.config.mesh.zones
            src = abspath(zc.mesh_file)
            push!(
                get!(src_map, src, Tuple{String, String, Float64}[]),
                (zc.name, zc.cgns_zone, zc.unit_scale)
            )
        end
        writer = out.cgns_writer
        entries = sort!(collect(src_map); by = first)
        base_counts = Dict{String, Int}()
        for (src_path, _) in entries
            bn = basename(src_path)
            base_counts[bn] = get(base_counts, bn, 0) + 1
        end
        for (src_path, zmaps) in entries
            bn = basename(src_path)
            dst_name = if length(entries) == 1
                out.cgns_filename
            elseif base_counts[bn] > 1
                "$(zmaps[1][1])_$bn"
            else
                bn
            end
            dst_path = joinpath(output_dir, dst_name)
            write_mesh(
                writer, dst_path, session.mesh;
                src_path = src_path, zone_mappings = zmaps
            )
            push!(written, dst_path)
        end
    end
    if out.vtk_export
        prefix = joinpath(output_dir, session.config.metadata.name)
        append!(
            written,
            export_mesh_vtk(
                prefix, session.mesh;
                include_volume = out.vtk_surface || out.vtk_volume ? out.vtk_volume : true,
                include_patches = out.vtk_surface
            )
        )
    end
    return written
end
