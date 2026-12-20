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

function _build_ffd_tree_from_config(ffd_cfg::Union{Nothing, FFDConfig})
    ffd_cfg === nothing && return nothing
    if ffd_cfg.turbomachinery !== nothing
        throw(
            ConfigError(
            "`build_session` does not yet support `ffd.turbomachinery` sections."
        )
        )
    end
    isempty(ffd_cfg.blocks) && return nothing
    if length(ffd_cfg.blocks) > 1
        throw(
            ConfigError(
            "`build_session` currently supports a single 3D FFD block; found $(length(ffd_cfg.blocks)) blocks."
        )
        )
    end
    b = ffd_cfg.blocks[1]
    if b.dim != 3
        throw(
            ConfigError(
            "`build_session` currently supports only 3D FFD blocks; block `$(b.name)` has dim = $(b.dim)."
        )
        )
    end
    ffd_obj = _build_ffd_block(b)
    return build_nested_ffd_tree(BSplineFFD{3, Float64}[ffd_obj], Int[0], Symbol[:root])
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
        zone::UnstructuredZone{Float64}, zc::MeshZoneConfig
)
    # Only :moving and :fixed patches act as Dirichlet boundary surfaces; :free patches
    # deform freely in the interior via IDWarp.
    surf_patches = String[p.name
                          for p in zc.patches
                          if p.role in (:moving, :fixed) &&
        haskey(zone.patches, p.name)]
    isempty(surf_patches) && (surf_patches = sort!(collect(keys(zone.patches))))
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
    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        if p.role === :moving
            union!(mov_set, zone.patches[p.name].face_nodes)
        elseif p.role === :fixed
            union!(fix_set, zone.patches[p.name].face_nodes)
        end
    end
    mov_local = Int[si
                    for (si, vi) in enumerate(s2v) if (vi in mov_set) && !(vi in fix_set)]
    return s2v, v2s, x_surf0, tris, quads, mov_local
end

function _build_zone_stage(
        mc::MeshConfig, zc::MeshZoneConfig, zone::UnstructuredZone{Float64},
        iw_opts::IDWarpOptions{Float64}, extractor::AbstractRotationExtractor
)
    s2v, v2s, x_surf0, tris, quads, mov_local = _extract_zone_idwarp_surface(zone, zc)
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
        if !(sc.kind in (:mirrored_cp, :plane_projection))
            throw(
                ConfigError(
                "`build_session` does not yet support surface constraint `$(sc.name)` of kind `:$(sc.kind)`."
            )
            )
        end
    end
    if ffd_tree === nothing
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
        n_cp_tot = size(ffd_tree.nodes[1].base_cp_flat, 2)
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
        if sc isa PlaneProjectionConstraint
            if length(stages) != 1
                throw(
                    ConfigError(
                    "`build_session` supports `plane_projection` constraint `$(sc.name)` only on single-zone meshes (got $(length(stages)) zones)."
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

function _build_single_constraint(
        cc::GeometricConstraintConfig{Float64},
        tm::SurfaceTriMesh{Float64},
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
        throw(
            ConfigError(
            "`build_session` does not yet support `menger_curvature_sq` (`$(cc.name)`) because ordered `curve_ref` vertex-chain wiring is not implemented."
        )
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
        push!(cs, _build_single_constraint(cc, tm, threaded))
        push!(zone_ids, iz)
        push!(local_maps, lmap)
    end
    return ConstraintSet(Tuple(cs)), zone_ids, local_maps
end
