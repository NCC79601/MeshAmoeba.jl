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

# Split configured FFD blocks into independent 3D and 2D `NestedFFDTree`s.
# When both 3D and 2D blocks are present, `design_variables` target the 3D tree while
# `ffd_2d` acts as meridional reference geometry for turbomachinery surface constraints.
function _build_ffd_trees_from_config(ffd_cfg::Union{Nothing, FFDConfig})
    ffd_cfg === nothing && return (nothing, nothing)
    isempty(ffd_cfg.blocks) && begin
        if ffd_cfg.turbomachinery !== nothing
            throw(
                ConfigError(
                "`build_session` requires a 2D `meridional_2d` FFD block when `ffd.turbomachinery` is configured."
            )
            )
        end
        return (nothing, nothing)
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
            if pdim != cdim
                throw(
                    ConfigError(
                    "Cross-dimension FFD coupling is not supported between child `$(c.block_name)` (dim=$cdim) and parent `$(c.parent_name)` (dim=$pdim)."
                )
                )
            end
            if cdim == 3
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
    if ffd_cfg.turbomachinery !== nothing && ffd_2d === nothing
        throw(
            ConfigError(
            "`build_session` requires a 2D `meridional_2d` FFD block when `ffd.turbomachinery` is configured."
        )
        )
    end
    return (ffd_3d, ffd_2d)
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

function _build_zone_3d_embeddings(
        ffd_tree::NestedFFDTree{3, Float64},
        X_surf0::Matrix{Float64},
        mov_local::Vector{Int}
)
    nodes = ffd_tree.nodes
    nb = length(nodes)
    pt_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    par_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    isempty(mov_local) && return (pt_embs, par_embs)

    if nb == 1
        Xm0 = X_surf0[:, mov_local]
        pt_embs[1] = embed_points(
            nodes[1].block, Xm0; point_indices = mov_local, check_residual = false
        )
        return (pt_embs, par_embs)
    end

    depths = _nested_3d_depths(ffd_tree)
    boxes = [_node_aabb_3d(n) for n in nodes]
    root_id = ffd_tree.eval_order[1]
    assigned = [Int[] for _ in 1:nb]
    for si in mov_local
        x1, x2, x3 = X_surf0[1, si], X_surf0[2, si], X_surf0[3, si]
        best_nid = 0
        best_depth = -1
        best_vol = Inf
        for nid in 1:nb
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
        push!(assigned[best_nid == 0 ? root_id : best_nid], si)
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
    for pname in sc.patch_names
        haskey(zone.patches, pname) || throw(
            ConfigError("Surface constraint `$(sc.name)` references unknown patch `$pname`.")
        )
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
