function _sv3(v::Vector{Float64})::SVector{3, Float64}
    return SVector{3, Float64}(v[1], v[2], v[3])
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
            sc.name, cs, nidx, ffd2d_block, copy(tc.mixing_plane_uv)
        )
    end
end

function _find_owning_zone(
        mesh::DeformableMesh, patches::Vector{String}, cname::String
)::Int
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
