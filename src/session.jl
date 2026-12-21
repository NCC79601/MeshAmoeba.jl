"""
    DeformationSession{T, F, D, S, P, C, F2}

End-to-end orchestration handle bundling validated YAML configuration, baseline/deformed
mesh state, reference geometry registry, optional 3D/2D FFD hierarchies, ordered design
variables and surface constraints, a multi-zone [`DeformationPipeline`](@ref), and a
heterogeneous [`ConstraintSet`](@ref) with per-constraint zone/surface index maps.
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
end

# Backward-compatible 13-argument constructor (defaults `ffd_2d = nothing`).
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
    return DeformationSession{T, F, D, S, P, C, Nothing}(
        config, mesh, ref_geom, ffd_tree, design_vars, surface_constraints, pipeline,
        constraints, constraint_zone_ids, constraint_local_maps, zone_s2v, n_dv,
        n_constraints, nothing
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
    elseif sc isa EndwallProjectionConstraint && ffd2d_cp !== nothing
        cps_buf = zeros(eltype(X_s), 2, size(ffd2d_cp, 2))
        apply_endwall_projection!(X_s, sc, ffd2d_cp, cps_buf)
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

# Shared CP-clamping, mirror-constraint, 3D/2D FFD, and surface-constraint evaluation
# kernel used by both `_SessionSurfMap` (AD path) and decoupled GUI surface previews.
# Mutates `dP` (clamped and mirrored) and `X_surfs` in place, returning `dP`.
function _apply_session_cp_and_surface!(
        X_surfs::AbstractVector{<:AbstractMatrix},
        sm::_SessionSurfMap{T},
        dP::AbstractMatrix
) where {T <: AbstractFloat}
    Te = eltype(dP)
    if sm.ffd_tree !== nothing
        nb = length(sm.cp_offsets)
        @inbounds for nid in 1:nb
            off = sm.cp_offsets[nid]
            n_cp = sm.n_cps[nid]
            nt = n_cp[1] * n_cp[2] * n_cp[3]
            apply_face_clamping_flat!(
                @view(dP[:, (off + 1):(off + nt)]), n_cp, sm.clamped_faces[nid]
            )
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
        ffd2d_cp = sm.ffd_2d === nothing ? nothing : sm.ffd_2d.nodes[1].block.control_points
        _apply_surf_constraints_tuple!(X_surfs[1], sm.surf_constraints, ffd2d_cp)
    elseif sm.ffd_2d !== nothing
        n2_cp = sm.n_cps[1]
        apply_face_clamping_flat!(dP, n2_cp, sm.clamped_faces[1])
        _apply_cp_constraints_tuple!(dP, sm.surf_constraints)
        dP_2d = dP[1:2, :]
        # Evaluate unconditionally (no primal `any(!iszero, ...)` branch) so Enzyme
        # preserves exact Forward/Reverse derivatives at baseline `alpha = 0`.
        @inbounds for iz in eachindex(sm.zone_embs_2d)
            emb2 = sm.zone_embs_2d[iz]
            emb2 === nothing && continue
            d2d = zeros(Te, 2, size(X_surfs[iz], 2))
            eval_ffd_displacement!(d2d, dP_2d, emb2)
            _apply_2d_displacement_to_surface!(
                X_surfs[iz], d2d, sm.mov_locals[iz], sm.coord_sys
            )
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
    ffd_tree, ffd_2d = _build_ffd_trees_from_config(cfg.ffd)

    iw_opts = cfg.idwarp === nothing ? IDWarpOptions() :
              build_idwarp_options(cfg.idwarp)
    extractor = cfg.idwarp === nothing ? ProcrustesRotationExtractor() :
                build_rotation_extractor(cfg.idwarp)

    n_z = n_zones(mesh)
    stages = Vector{Any}(undef, n_z)
    zone_s2v = Vector{Vector{Int}}(undef, n_z)
    zone_v2s = Vector{Dict{Int, Int}}(undef, n_z)
    zone_pt_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_par_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_embs_2d = Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}(undef, n_z)
    mov_locals = Vector{Vector{Int}}(undef, n_z)

    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = mesh.zones[iz]
        stage, s2v, v2s, mov_local = _build_zone_stage(
            cfg.mesh, zc, zone, iw_opts, extractor
        )
        stages[iz] = stage
        zone_s2v[iz] = s2v
        zone_v2s[iz] = v2s
        mov_locals[iz] = mov_local
        if ffd_tree !== nothing
            pt_e, par_e = _build_zone_3d_embeddings(ffd_tree, stage.X_surf0, mov_local)
            zone_pt_embs[iz] = pt_e
            zone_par_embs[iz] = par_e
        else
            zone_pt_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_par_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
        end
        if ffd_2d !== nothing && ffd_tree === nothing && !isempty(mov_local)
            pts2 = _coords_to_2d(cfg.mesh.coordinate_system, stage.X_surf0, mov_local)
            zone_embs_2d[iz] = embed_points(
                ffd_2d.nodes[1].block, pts2; point_indices = mov_local, check_residual = false
            )
        else
            zone_embs_2d[iz] = nothing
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
    dvs_tup = Tuple(dvs_vec)
    scs_tup = Tuple(scs_vec)

    _validate_session_config_and_indices(cfg, ffd_tree, ffd_2d, scs_vec, stages)

    has_ffd = (ffd_tree !== nothing || ffd_2d !== nothing) && !isempty(dvs_tup)
    surf_map = if has_ffd && ffd_tree !== nothing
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
            true, P0_all, cp_offsets, n_cps, clamped, dvs_tup, scs_tup,
            ffd_tree, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals
        )
    elseif has_ffd && ffd_2d !== nothing
        node2 = ffd_2d.nodes[1]
        n2 = size(node2.base_cp_flat, 2)
        P0_2d_3 = zeros(Float64, 3, n2)
        P0_2d_3[1:2, :] .= node2.base_cp_flat
        _SessionSurfMap(
            true, P0_2d_3, Int[0],
            NTuple{3, Int}[(node2.n_cp[1], node2.n_cp[2], 1)],
            NTuple{3, Tuple{Int, Int}}[(
                node2.clamped_faces[1], node2.clamped_faces[2], (0, 0))],
            dvs_tup, scs_tup, nothing, zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals
        )
    else
        _SessionSurfMap(
            false, zeros(Float64, 3, 0), Int[], NTuple{3, Int}[],
            NTuple{3, Tuple{Int, Int}}[], dvs_tup, scs_tup, ffd_tree,
            zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals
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
        ffd_2d
    )
end

function build_session(
        cfg_path::AbstractString;
        method::Symbol = :tree,
        threaded::Bool = true
)::DeformationSession
    return build_session(load_config(cfg_path); method = method, threaded = threaded)
end

"""
    deform!(session::DeformationSession, alpha::AbstractVector) -> DeformableMesh

Deform all zones of `session` for design-variable vector `alpha`, write deformed node
coordinates into `session.mesh.zones[iz].coords`, and return `session.mesh`.
"""
function deform!(session::DeformationSession, alpha::AbstractVector)::DeformableMesh
    length(alpha) == session.n_dv || throw(
        ArgumentError("`alpha` length ($(length(alpha))) must equal `session.n_dv` ($(session.n_dv)).")
    )
    X_vols = [copy(z.X_vol0) for z in session.pipeline.zones]
    deform!(X_vols, session.pipeline, alpha)
    for iz in eachindex(session.mesh.zones)
        copyto!(session.mesh.zones[iz].coords, X_vols[iz])
    end
    return session.mesh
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
    _eval_session_cs_tuple!(g_out, 1, cs, zone_ids, local_maps, 1, X_surfs)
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
    session.n_constraints == 0 && return nothing
    X_surf0s = [z.X_surf0 for z in session.pipeline.zones]
    _eval_session_cs_wrap!(
        g_out, alpha, session.pipeline.surf_map!, X_surf0s,
        session.constraints.constraints, session.constraint_zone_ids,
        session.constraint_local_maps
    )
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
    deform_jvp!(dX_vols, session.pipeline, a_vec, da_vec)
    if session.n_constraints > 0
        g_buf = zeros(T, session.n_constraints)
        dg_buf = zeros(T, session.n_constraints)
        X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
        Enzyme.autodiff(
            Enzyme.Forward,
            _eval_session_cs_wrap!,
            Duplicated(g_buf, dg_buf),
            Duplicated(a_vec, da_vec),
            Const(session.pipeline.surf_map!),
            Const(X_surf0s),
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
    g_buf = zeros(T, session.n_constraints)
    g_seed = collect(T, g_bar)
    a_bar_buf = zeros(T, session.n_dv)
    X_surf0s = Matrix{T}[z.X_surf0 for z in session.pipeline.zones]
    Enzyme.autodiff(
        Enzyme.Reverse,
        _eval_session_cs_wrap!,
        Duplicated(g_buf, g_seed),
        Duplicated(collect(T, alpha), a_bar_buf),
        Const(session.pipeline.surf_map!),
        Const(X_surf0s),
        Const(session.constraints.constraints),
        Const(session.constraint_zone_ids),
        Const(session.constraint_local_maps)
    )
    copyto!(alpha_bar, a_bar_buf)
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
    deform_vjp!(v_bar, session.pipeline, a_vec, X_vol_bars)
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
