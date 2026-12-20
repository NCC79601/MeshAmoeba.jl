"""
    DeformationSession{T, F, D, S, P, C}

End-to-end orchestration handle bundling validated YAML configuration, baseline/deformed
mesh state, reference geometry registry, optional FFD hierarchy, ordered design variables
and surface constraints, a multi-zone [`DeformationPipeline`](@ref), and a heterogeneous
[`ConstraintSet`](@ref) with per-constraint zone/surface index maps.
"""
struct DeformationSession{T <: AbstractFloat, F, D <: Tuple, S <: Tuple, P, C <: Tuple}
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
end

function _apply_cp_constraints_tuple!(dP, ::Tuple{})
    return nothing
end
@inline function _apply_cp_constraints_tuple!(dP, scs::Tuple)
    sc = first(scs)
    sc isa MirroredCPConstraint && apply_cp_constraint!(dP, sc)
    return _apply_cp_constraints_tuple!(dP, Base.tail(scs))
end

@inline function _apply_surf_constraints_tuple!(X_s, ::Tuple{})
    return nothing
end
@inline function _apply_surf_constraints_tuple!(X_s, scs::Tuple)
    sc = first(scs)
    sc isa PlaneProjectionConstraint && apply_surface_constraint!(X_s, sc)
    return _apply_surf_constraints_tuple!(X_s, Base.tail(scs))
end

struct _SessionSurfMap{T <: AbstractFloat, D <: Tuple, S <: Tuple}
    has_ffd::Bool
    P0::Matrix{T}
    n_cp::NTuple{3, Int}
    clamped_faces::NTuple{3, Tuple{Int, Int}}
    dvs::D
    surf_constraints::S
    zone_embs::Vector{Union{Nothing, FFDBlockEmbedding{3, T}}}
end

function (sm::_SessionSurfMap{T})(
        X_surfs::AbstractVector{<:AbstractMatrix}, alpha::AbstractVector
) where {T <: AbstractFloat}
    sm.has_ffd || return nothing
    Te = eltype(alpha)
    P_def = Matrix{Te}(undef, size(sm.P0))
    apply_design_variables!(P_def, Matrix{Te}(sm.P0), sm.dvs, alpha)
    dP = P_def .- sm.P0
    apply_face_clamping_flat!(dP, sm.n_cp, sm.clamped_faces)
    _apply_cp_constraints_tuple!(dP, sm.surf_constraints)
    @inbounds for iz in eachindex(sm.zone_embs)
        emb = sm.zone_embs[iz]
        emb === nothing && continue
        eval_ffd_displacement!(X_surfs[iz], dP, emb)
    end
    _apply_surf_constraints_tuple!(X_surfs[1], sm.surf_constraints)
    return nothing
end

"""
    build_session(cfg::DeformationConfig; method = :tree, threaded = true) -> DeformationSession
    build_session(cfg_path::AbstractString; method = :tree, threaded = true) -> DeformationSession

Construct a ready-to-use [`DeformationSession`](@ref) from a validated
[`DeformationConfig`](@ref) or YAML file path: reads the mesh, builds reference geometry,
optional FFD hierarchy and ordered design variables/surface constraints, per-zone IDWarp
stages (with periodicity and planar symmetry), and all configured geometric constraints.
"""
function build_session(
        cfg::DeformationConfig;
        method::Symbol = :tree,
        threaded::Bool = true
)::DeformationSession
    mesh = read_mesh(cfg)
    ref_reg = _build_ref_registry(cfg.ref_geom)
    ffd_tree = _build_ffd_tree_from_config(cfg.ffd)

    dvs_vec = AbstractDesignVariable[build_design_variable(d; ref_registry = ref_reg)
                                     for d in cfg.design_variables]
    scs_vec = AbstractBoundaryConstraint[]
    for sc in cfg.surface_constraints
        if sc.kind in (:mirrored_cp, :plane_projection)
            push!(scs_vec, build_planar_constraint(sc; ref_registry = ref_reg))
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

    iw_opts = cfg.idwarp === nothing ? IDWarpOptions() :
              build_idwarp_options(cfg.idwarp)
    extractor = cfg.idwarp === nothing ? ProcrustesRotationExtractor() :
                build_rotation_extractor(cfg.idwarp)

    n_z = n_zones(mesh)
    stages = Vector{Any}(undef, n_z)
    zone_s2v = Vector{Vector{Int}}(undef, n_z)
    zone_v2s = Vector{Dict{Int, Int}}(undef, n_z)
    zone_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(undef, n_z)

    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = mesh.zones[iz]
        stage, s2v, v2s, mov_local = _build_zone_stage(
            cfg.mesh, zc, zone, iw_opts, extractor
        )
        stages[iz] = stage
        zone_s2v[iz] = s2v
        zone_v2s[iz] = v2s
        if ffd_tree !== nothing && !isempty(mov_local)
            root_ffd = ffd_tree.nodes[1].block
            Xm0 = stage.X_surf0[:, mov_local]
            zone_embs[iz] = embed_points(
                root_ffd, Xm0; point_indices = mov_local, check_residual = false
            )
        else
            zone_embs[iz] = nothing
        end
    end

    _validate_session_config_and_indices(cfg, ffd_tree, scs_vec, stages)

    has_ffd = ffd_tree !== nothing && !isempty(dvs_tup)
    surf_map = if has_ffd
        node1 = ffd_tree.nodes[1]
        _SessionSurfMap(
            true, copy(node1.base_cp_flat), node1.n_cp, node1.clamped_faces,
            dvs_tup, scs_tup, zone_embs
        )
    else
        _SessionSurfMap(
            false, zeros(Float64, 3, 0), (1, 1, 1), ((0, 0), (0, 0), (0, 0)),
            dvs_tup, scs_tup, zone_embs
        )
    end

    pipe = DeformationPipeline(
        surf_map, Tuple(stages); method = method, threaded = threaded
    )
    cset, c_zids, c_lmaps = _build_session_constraints(cfg, mesh, zone_v2s, threaded)
    return DeformationSession(
        cfg, mesh, ref_reg, ffd_tree, dvs_tup, scs_tup, pipe, cset,
        c_zids, c_lmaps, zone_s2v, total_dv_params(dvs_tup), n_total_outputs(cset)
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
