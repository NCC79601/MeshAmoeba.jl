"""
    DeformationSession{T, F, D, S, P, C, F2}

High-level session bundle owning the parsed [`DeformationConfig`](@ref), mutable
[`DeformableMesh`](@ref), reference geometry registry, optional 3D/2D FFD hierarchies,
ordered design variables and surface constraints, compiled [`DeformationPipeline`](@ref),
and geometric [`ConstraintSet`](@ref) with per-zone local index maps.
"""
struct DeformationSession{T <: AbstractFloat, F, D <: Tuple, S <: Tuple, P, C <: Tuple, F2}
    config::DeformationConfig
    mesh::DeformableMesh{T}
    ref_registry::RefGeometryRegistry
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
    post_smoothing_plans::Vector{Union{Nothing, PostSmoothingPlan{T}}}
    post_smoothing_options::PostSmoothingOptions{T}
    post_smoothing_stats::Vector{Union{Nothing, PostSmoothingStats{T}}}
end

function DeformationSession(
        config, mesh, ref_registry, ffd_tree, design_vars, surface_constraints,
        pipeline, constraints, constraint_zone_ids, constraint_local_maps,
        zone_s2v, n_dv, n_constraints, ffd_2d = nothing,
        post_smoothing_plans = Union{
            Nothing, PostSmoothingPlan{eltype(mesh.zones[1].coords)}}[nothing
                                                                      for _ in 1:n_zones(mesh)],
        post_smoothing_options = PostSmoothingOptions(),
        post_smoothing_stats = Union{
            Nothing, PostSmoothingStats{eltype(mesh.zones[1].coords)}}[nothing
                                                                       for _ in 1:n_zones(mesh)]
)
    T = eltype(mesh.zones[1].coords)
    return DeformationSession{
        T, typeof(ffd_tree), typeof(design_vars), typeof(surface_constraints),
        typeof(pipeline), typeof(constraints.constraints), typeof(ffd_2d)
    }(
        config, mesh, ref_registry, ffd_tree, design_vars, surface_constraints,
        pipeline, constraints, constraint_zone_ids, constraint_local_maps,
        zone_s2v, n_dv, n_constraints, ffd_2d,
        post_smoothing_plans, post_smoothing_options, post_smoothing_stats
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
    zone_anc_embs::Vector{Vector{Vector{Tuple{Int, FFDBlockEmbedding{3, T}}}}}
    zone_sym_surf_projs::Vector{Vector{Tuple{Vector{Int}, SVector{3, T}, Vector{T}}}}
    ffd_2d::F2
    zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    coord_sys::CS
    mov_locals::Vector{Vector{Int}}
    meridional_parents_3d::Vector{Int}
    child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    has_2d_parent::Bool
    zone_2d_block_idx::Vector{Int}
    zone_3d_block_ids::Vector{Vector{Int}}
    flowpath_plans::Vector{Union{Nothing, FlowpathPlan{T}}}
    flowpath_states::Vector{Union{Nothing, FlowpathState{T}}}
    zone_blade_surf_locals::Vector{Vector{Int}}
    zone_s2v::Vector{Vector{Int}}
end

# DV-free geometry core cached separately so Enzyme compiles one kernel per topology.
struct _SessionGeomCore{T <: AbstractFloat, S <: Tuple, F3, F2, CS}
    cp_offsets::Vector{Int}
    n_cps::Vector{NTuple{3, Int}}
    clamped_faces::Vector{NTuple{3, Tuple{Int, Int}}}
    surf_constraints::S
    ffd_tree::F3
    zone_pt_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}}
    zone_par_embs::Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}}
    zone_anc_embs::Vector{Vector{Vector{Tuple{Int, FFDBlockEmbedding{3, T}}}}}
    zone_sym_surf_projs::Vector{Vector{Tuple{Vector{Int}, SVector{3, T}, Vector{T}}}}
    ffd_2d::F2
    zone_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    coord_sys::CS
    mov_locals::Vector{Vector{Int}}
    meridional_parents_3d::Vector{Int}
    child3d_par_embs_2d::Vector{Union{Nothing, FFDBlockEmbedding{2, T}}}
    has_2d_parent::Bool
    zone_2d_block_idx::Vector{Int}
    zone_3d_block_ids::Vector{Vector{Int}}
end

const _SessionSurfGeom{T} = Union{_SessionSurfMap{T}, _SessionGeomCore{T}}

@inline function _geom_core(sm::_SessionSurfMap{T}) where {T <: AbstractFloat}
    return _SessionGeomCore{
        T, typeof(sm.surf_constraints), typeof(sm.ffd_tree),
        typeof(sm.ffd_2d), typeof(sm.coord_sys)
    }(
        sm.cp_offsets, sm.n_cps, sm.clamped_faces, sm.surf_constraints,
        sm.ffd_tree, sm.zone_pt_embs, sm.zone_par_embs, sm.zone_anc_embs,
        sm.zone_sym_surf_projs, sm.ffd_2d, sm.zone_embs_2d,
        sm.coord_sys, sm.mov_locals, sm.meridional_parents_3d, sm.child3d_par_embs_2d,
        sm.has_2d_parent, sm.zone_2d_block_idx, sm.zone_3d_block_ids
    )
end

function _build_zone_3d_block_ids(
        ffd_tree,
        zone_pt_embs::AbstractVector
)::Vector{Vector{Int}}
    nz = length(zone_pt_embs)
    out = [Int[] for _ in 1:nz]
    ffd_tree === nothing && return out
    nodes = ffd_tree.nodes
    for iz in 1:nz
        seen = Set{Int}()
        pt_embs = zone_pt_embs[iz]
        for nid in eachindex(pt_embs)
            pt_embs[nid] === nothing && continue
            cur = nid
            while cur > 0 && !(cur in seen)
                push!(seen, cur)
                cur = nodes[cur].parent_idx
            end
        end
        out[iz] = sort!(collect(seen))
    end
    return out
end

@inline function _uses_flowpath_session(sm)::Bool
    return sm.coord_sys isa CylindricalCoordSystem &&
           any(!isnothing, sm.flowpath_plans)
end

@inline function _uses_composite_session(sm)::Bool
    return _uses_flowpath_session(sm)
end

@inline function _slice_dP2(dP2::Nothing, ffd_2d, bidx::Int)
    return nothing
end
@inline function _slice_dP2(dP2::AbstractMatrix, ffd_2d, bidx::Int)
    ffd_2d === nothing && return dP2
    nodes = ffd_2d.nodes
    (1 <= bidx <= length(nodes)) || (bidx = 1)
    off = 0
    @inbounds for i in 1:(bidx - 1)
        off += size(nodes[i].base_cp_flat, 2)
    end
    nt = size(nodes[bidx].base_cp_flat, 2)
    return @view dP2[:, (off + 1):(off + nt)]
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
