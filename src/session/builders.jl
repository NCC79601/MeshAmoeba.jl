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

function _build_ffd_trees_from_config(ffd_cfg::Union{Nothing, FFDConfig})
    (ffd_cfg === nothing || isempty(ffd_cfg.blocks)) && return (nothing, nothing, Int[])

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

function _resolve_zone_patch_names(
        zone::UnstructuredZone{Float64}, specs::Vector{String}
)::Vector{String}
    out = String[]
    seen = Set{String}()
    zprefix = zone.name * ":"
    for s in specs
        pname = if occursin(":", s)
            startswith(s, zprefix) ? s[(length(zprefix) + 1):end] : ""
        else
            s
        end
        isempty(pname) && continue
        if haskey(zone.patches, pname) && !(pname in seen)
            push!(seen, pname)
            push!(out, pname)
        end
    end
    return out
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

function _select_zone_2d_block_idx(
        ffd_cfg::Union{Nothing, FFDConfig},
        ffd_2d::Union{Nothing, NestedFFDTree{2, Float64}},
        zone::UnstructuredZone{Float64}
)::Int
    (ffd_2d === nothing || ffd_cfg === nothing) && return 0
    b2_cfgs = FFDBlockConfig[b for b in ffd_cfg.blocks if b.dim == 2]
    for (idx, b) in enumerate(b2_cfgs)
        if b.bind.kind === :zones && (zone.name in b.bind.targets)
            return idx
        end
    end
    return 0
end

function _build_zone_3d_embeddings(
        ffd_tree::NestedFFDTree{3, Float64},
        X_surf0::Matrix{Float64},
        mov_local::Vector{Int},
        ffd_cfg::FFDConfig,
        zone::UnstructuredZone{Float64},
        s2v::Vector{Int}
)
    nodes = ffd_tree.nodes
    nb = length(nodes)
    pt_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    par_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    isempty(mov_local) && return (pt_embs, par_embs)

    b3_cfgs = FFDBlockConfig[b for b in ffd_cfg.blocks if b.dim == 3]
    depths = _nested_3d_depths(ffd_tree)
    boxes = [_node_aabb_3d(n) for n in nodes]
    block_patch_sets = Vector{Union{Nothing, Set{Int}}}(nothing, nb)
    for nid in 1:nb
        b = b3_cfgs[nid]
        b.bind.kind === :patches || continue
        vset = Set{Int}()
        for pn in _resolve_zone_patch_names(zone, b.bind.targets)
            union!(vset, zone.patches[pn].face_nodes)
        end
        !isempty(vset) && (block_patch_sets[nid] = vset)
    end

    assigned = [Int[] for _ in 1:nb]
    for si in mov_local
        vi = s2v[si]
        best_nid = 0
        best_depth = -1
        best_vol = Inf
        for nid in 1:nb
            pset = block_patch_sets[nid]
            pset === nothing && continue
            vi in pset || continue
            vol = boxes[nid][3]
            if depths[nid] > best_depth || (depths[nid] == best_depth && vol < best_vol)
                best_nid = nid
                best_depth = depths[nid]
                best_vol = vol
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
    isempty(zc.symmetry_planes) && return per
    origins = SVector{3, Float64}[sp.origin for sp in zc.symmetry_planes]
    normals = SVector{3, Float64}[sp.normal for sp in zc.symmetry_planes]
    refl = PlanarReflectionSymmetry(origins, normals)
    return per isa NoSymmetry ? refl : CompositeSymmetryGroup(refl, per)
end

function _extract_zone_idwarp_surface(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig
)
    surf_patches = String[p.name
                          for p in zc.patches
                          if p.kind !== :internal && p.kind !== :periodic &&
                                 (p.motion in (:deform, :fixed, :slide) ||
                                  p.kind === :mixing_plane) && haskey(zone.patches, p.name)]
    if isempty(surf_patches)
        internal_set = Set{String}(p.name for p in zc.patches if p.kind === :internal)
        surf_patches = sort!(String[k for k in keys(zone.patches) if !(k in internal_set)])
        isempty(surf_patches) && (surf_patches = sort!(collect(keys(zone.patches))))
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
    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        (p.kind === :internal || p.kind === :periodic) && continue
        if p.motion === :deform
            union!(mov_set, zone.patches[p.name].face_nodes)
        elseif p.motion === :fixed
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
    mirror_planes = Tuple((sp.origin, sp.normal) for sp in zc.symmetry_planes)
    conn = build_rotation_connectivity(x_surf0, tris, quads; mirror_planes = mirror_planes)
    sym = _build_zone_symmetry(mc, zc)
    topo = build_idwarp_topology(
        x_surf0, areas, s2v, n_nodes(zone); options = iw_opts, symmetry = sym
    )
    stage = ZoneDeformationStage(zone.coords, x_surf0, topo, conn, extractor)
    return stage, s2v, v2s, mov_local
end

function _classify_flowpath_patches(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig
)
    blade_pnames = String[p.name
                          for p in zc.patches
                          if p.kind === :wall && p.motion === :deform &&
                                 haskey(zone.patches, p.name)]
    hub_pnames = String[p.name
                        for p in zc.patches
                        if p.kind === :hub && haskey(zone.patches, p.name)]
    shr_pnames = String[p.name
                        for p in zc.patches
                        if p.kind === :shroud && haskey(zone.patches, p.name)]
    io_slide_pnames = String[p.name
                             for p in zc.patches
                             if (p.kind === :mixing_plane || p.kind === :boundary) &&
                                    p.motion === :slide && haskey(zone.patches, p.name)]
    io_fixed_pnames = String[p.name
                             for p in zc.patches
                             if (p.kind === :mixing_plane || p.kind === :boundary) &&
                                    p.motion === :fixed && haskey(zone.patches, p.name)]
    collect_verts(pns) = begin
        vs = Set{Int}()
        for pn in pns
            haskey(zone.patches, pn) && union!(vs, zone.patches[pn].face_nodes)
        end
        sort!(collect(vs))
    end
    return (
        blade_pnames,
        collect_verts(blade_pnames),
        collect_verts(hub_pnames),
        collect_verts(shr_pnames),
        collect_verts(io_slide_pnames),
        collect_verts(io_fixed_pnames)
    )
end

function _clearance_overrides(zc::MeshZoneConfig)
    tip_ovr = nothing
    hub_ovr = nothing
    for cl in zc.clearances
        cl.mode === :prescribed || continue
        if cl.endwall === :shroud
            tip_ovr = cl.clearance
        elseif cl.endwall === :hub
            hub_ovr = cl.clearance
        end
    end
    return tip_ovr, hub_ovr
end

"""
    build_session(cfg::DeformationConfig; method = :tree, threaded = true, zone_coords = nothing) -> DeformationSession
    build_session(cfg_path::AbstractString; method = :tree, threaded = true) -> DeformationSession

Construct a ready-to-use [`DeformationSession`](@ref) from a validated
[`DeformationConfig`](@ref) or YAML file path. Cylindrical zones with a 2D meridional
FFD, rotational blade periodicity, or configured endwall patches compile a unified
[`FlowpathPlan`](@ref); all other zones use the general 3D condensed-tree IDWarp pipeline.
"""
function build_session(
        cfg::DeformationConfig;
        method::Symbol = :tree,
        threaded::Bool = true,
        zone_coords::Union{Nothing, AbstractVector{<:AbstractMatrix{Float64}}} = nothing
)::DeformationSession
    mesh = read_mesh(cfg)
    if zone_coords !== nothing && length(zone_coords) == n_zones(mesh)
        for iz in 1:n_zones(mesh)
            if size(zone_coords[iz]) == size(mesh.zones[iz].coords)
                copyto!(mesh.zones[iz].coords, zone_coords[iz])
            end
        end
    end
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

    iw_opts = cfg.idwarp === nothing ? IDWarpOptions() : build_idwarp_options(cfg.idwarp)
    extractor = cfg.idwarp === nothing ? ProcrustesRotationExtractor() :
                build_rotation_extractor(cfg.idwarp)

    n_z = n_zones(mesh)
    stages = Vector{Any}(undef, n_z)
    zone_s2v = Vector{Vector{Int}}(undef, n_z)
    zone_v2s = Vector{Dict{Int, Int}}(undef, n_z)
    zone_pt_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_par_embs = Vector{Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}}(undef, n_z)
    zone_embs_2d = Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}(nothing, n_z)
    zone_2d_block_idx = fill(0, n_z)
    mov_locals = Vector{Vector{Int}}(undef, n_z)
    flowpath_plans = Vector{Union{Nothing, FlowpathPlan{Float64}}}(nothing, n_z)
    flowpath_states = Vector{Union{Nothing, FlowpathState{Float64}}}(nothing, n_z)
    zone_blade_surf_locals = [Int[] for _ in 1:n_z]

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
            pt_e, par_e = _build_zone_3d_embeddings(
                ffd_tree, stage.X_surf0, mov_local, cfg.ffd::FFDConfig, zone, s2v
            )
            zone_pt_embs[iz] = pt_e
            zone_par_embs[iz] = par_e
        else
            zone_pt_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_par_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
        end
        b2_idx = _select_zone_2d_block_idx(cfg.ffd, ffd_2d, zone)
        zone_2d_block_idx[iz] = b2_idx
        if ffd_2d !== nothing && b2_idx > 0 && !isempty(mov_local)
            pts2 = _coords_to_2d(cfg.mesh.coordinate_system, stage.X_surf0, mov_local)
            zone_embs_2d[iz] = embed_points(
                ffd_2d.nodes[b2_idx].block, pts2;
                point_indices = mov_local, check_residual = false
            )
        end

        n_blades = zc.periodicity isa RotationalPeriodicityConfig ?
                   zc.periodicity.n_blades : 0
        has_endwalls = any(is_endwall_patch, zc.patches)
        if cfg.mesh.coordinate_system isa CylindricalCoordSystem &&
           (b2_idx > 0 || has_endwalls || (n_blades > 0 && !isempty(mov_local)))
            cs_cyl = cfg.mesh.coordinate_system::CylindricalCoordSystem
            blade_pnames, blade_v, hub_v, shr_v, io_slide_v,
            io_fixed_v = _classify_flowpath_patches(zone, zc)
            blk2_here = (ffd_2d === nothing || b2_idx == 0) ? nothing :
                        ffd_2d.nodes[b2_idx].block
            per_pnames = String[p.name for p in zc.patches if p.kind === :periodic]
            tip_ovr, hub_ovr = _clearance_overrides(zc)
            plan = build_flowpath_plan(
                zone, stage.X_vol0, blk2_here, cs_cyl;
                blade_verts = blade_v,
                blade_patch_names = blade_pnames,
                hub_verts = hub_v,
                shroud_verts = shr_v,
                inlet_verts = io_slide_v,
                outlet_verts = Int[],
                io_fixed_verts = io_fixed_v,
                n_blades = n_blades,
                idw_options = iw_opts,
                periodic_patch_names = per_pnames,
                tip_clearance_override = tip_ovr,
                hub_clearance_override = hub_ovr
            )
            flowpath_plans[iz] = plan
            flowpath_states[iz] = FlowpathState(plan)
            zone_blade_surf_locals[iz] = Int[v2s[v] for v in blade_v]
        end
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
        else
            throw(
                ConfigError(
                "`build_session` does not support surface constraint `$(sc.name)` of kind `:$(sc.kind)`."
            )
            )
        end
    end

    ps_opts = build_post_smoothing_options(cfg.idwarp)
    ps_plans = Vector{Union{Nothing, PostSmoothingPlan{Float64}}}(nothing, n_z)
    if ps_opts.enabled
        for iz in 1:n_z
            zone = mesh.zones[iz]
            zc = cfg.mesh.zones[iz]
            stage = stages[iz]
            per_pnames = String[p.name
                                for p in zc.patches
                                if p.kind === :periodic && haskey(zone.patches, p.name)]
            int_pnames = String[p.name
                                for p in zc.patches
                                if p.kind === :internal && haskey(zone.patches, p.name)]
            n_blades = zc.periodicity isa RotationalPeriodicityConfig ?
                       zc.periodicity.n_blades : 0
            sl_pnames = String[p.name
                               for p in zc.patches
                               if is_endwall_patch(p) && p.motion === :slide &&
                                      haskey(zone.patches, p.name)]
            fx_pnames = String[p.name
                               for p in zc.patches
                               if is_wall_patch(p) &&
                                      !(is_endwall_patch(p) && p.motion === :slide) &&
                                      haskey(zone.patches, p.name)]
            wall_v_set = Set{Int}()
            for p in zc.patches
                if is_wall_patch(p) && haskey(zone.patches, p.name)
                    union!(wall_v_set, zone.patches[p.name].face_nodes)
                end
            end
            ps_wall_v = sort!(collect(wall_v_set))
            if flowpath_plans[iz] !== nothing
                slide_surf = _mo_slide_surface_from_flowpath(
                    flowpath_plans[iz]::FlowpathPlan{Float64}
                )
                ps_plans[iz] = build_post_smoothing_plan(
                    zone, stage.X_vol0, ps_wall_v;
                    opts = ps_opts,
                    periodic_patch_names = per_pnames,
                    internal_patch_names = int_pnames,
                    coord_sys = cfg.mesh.coordinate_system,
                    n_blades = n_blades,
                    fixed_wall_patch_names = fx_pnames,
                    slide_patch_names = sl_pnames,
                    slide_surface = slide_surf
                )
            else
                ps_plans[iz] = build_post_smoothing_plan(
                    zone, stage.X_vol0, ps_wall_v;
                    opts = ps_opts,
                    periodic_patch_names = per_pnames,
                    internal_patch_names = int_pnames,
                    coord_sys = cfg.mesh.coordinate_system,
                    n_blades = n_blades,
                    fixed_wall_patch_names = fx_pnames
                )
            end
        end
    end
    dvs_tup = Tuple(dvs_vec)
    scs_tup = Tuple(scs_vec)
    _validate_session_config_and_indices(cfg, ffd_tree, ffd_2d, scs_vec, stages)

    zone_3d_block_ids = _build_zone_3d_block_ids(ffd_tree, zone_pt_embs)
    has_ffd = (ffd_tree !== nothing || ffd_2d !== nothing) && !isempty(dvs_tup)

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
            cfg.mesh.coordinate_system, mov_locals, merid_parents_3d,
            child3d_par_embs_2d, has_2d_parent, zone_2d_block_idx, zone_3d_block_ids,
            flowpath_plans, flowpath_states, zone_blade_surf_locals, zone_s2v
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
            cfg.mesh.coordinate_system, mov_locals, merid_parents_3d,
            child3d_par_embs_2d, has_2d_parent, zone_2d_block_idx, zone_3d_block_ids,
            flowpath_plans, flowpath_states, zone_blade_surf_locals, zone_s2v
        )
    else
        _SessionSurfMap(
            false, zeros(Float64, 3, 0), Int[], NTuple{3, Int}[],
            NTuple{3, Tuple{Int, Int}}[], dvs_tup, scs_tup, ffd_tree,
            zone_pt_embs, zone_par_embs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals, merid_parents_3d,
            child3d_par_embs_2d, has_2d_parent, zone_2d_block_idx, zone_3d_block_ids,
            flowpath_plans, flowpath_states, zone_blade_surf_locals, zone_s2v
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
        ffd_2d, ps_plans, ps_opts
    )
end

function build_session(
        cfg_path::AbstractString;
        method::Symbol = :tree,
        threaded::Bool = true
)::DeformationSession
    return build_session(load_config(cfg_path); method = method, threaded = threaded)
end
