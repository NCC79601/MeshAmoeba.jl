mutable struct SurfaceZoneCache
    name::String
    verts0::Matrix{Float64}
    verts::Matrix{Float64}
    tris::Matrix{Int}
    edges::Matrix{Int}
    vol_indices::Vector{Int}
    surf_map_indices::Vector{Int}
    patches::Vector{Dict{String, Any}}
end

struct ObstacleCache
    index::Int
    name::String
    mode::String
    verts::Matrix{Float64}
    tris::Matrix{Int}
end

"""
    GUIState

Thread-safe mutable session state backing the MeshAmoeba Web GUI REST API and binary
WebSocket endpoint.
"""
mutable struct GUIState
    lock::ReentrantLock
    config_path::String
    config::Union{Nothing, DeformationConfig}
    session::Union{Nothing, DeformationSession}
    alpha::Vector{Float64}
    cp_deltas::Matrix{Float64}
    cp_coords::Vector{Vector{Float64}}
    cp_block_coords::Vector{Vector{Vector{Float64}}}
    surfaces::Vector{SurfaceZoneCache}
    obstacles::Vector{ObstacleCache}
    baseline_coords::Vector{Matrix{Float64}}
    zone_transformed::Vector{Bool}
    last_constraints::Vector{Dict{String, Any}}
    last_quality::Union{Nothing, Vector{Dict{String, Any}}}
    any_violated::Bool
    constraints_stale::Bool
    workflow::Union{Nothing, Dict{String, Any}}
end

function GUIState()
    return GUIState(
        ReentrantLock(), "", nothing, nothing, Float64[], zeros(Float64, 3, 0),
        Vector{Float64}[], Vector{Vector{Float64}}[], SurfaceZoneCache[],
        ObstacleCache[], Matrix{Float64}[], Bool[], Dict{String, Any}[],
        nothing, false, false, nothing
    )
end

function _deep_str_keys(x)
    if x isa AbstractDict
        return Dict{String, Any}(String(k) => _deep_str_keys(v) for (k, v) in x)
    elseif x isa AbstractVector
        return Any[_deep_str_keys(v) for v in x]
    elseif x isa AbstractString
        return String(x)
    end
    return x
end

@inline function _push_unique_edge!(
        edges_list::Vector{NTuple{2, Int}},
        seen::Set{Tuple{Int, Int}},
        a::Int,
        b::Int
)
    key = a < b ? (a, b) : (b, a)
    if !(key in seen)
        push!(seen, key)
        push!(edges_list, key)
    end
    return nothing
end

function _extract_all_zone_surface(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig,
        s2v::Vector{Int}
)::SurfaceZoneCache
    v2s = Dict{Int, Int}(gv => si for (si, gv) in enumerate(s2v))
    role_map = Dict{String, String}(p.name => string(p.role) for p in zc.patches)
    pnames = sort!(collect(keys(zone.patches)))
    node_to_local = Dict{Int, Int}()
    vol_indices = Int[]
    tris_list = NTuple{3, Int}[]
    edges_list = NTuple{2, Int}[]
    patches_meta = Dict{String, Any}[]

    local_id(gv::Int) = get!(node_to_local, gv) do
        push!(vol_indices, gv)
        length(vol_indices)
    end

    for pname in pnames
        patch = zone.patches[pname]
        t_start = length(tris_list)
        e_start = length(edges_list)
        seen_edges = Set{Tuple{Int, Int}}()
        for f in 1:n_faces(patch)
            fv = patch_face_vertices(patch, f)
            if length(fv) == 3
                i1, i2, i3 = local_id(fv[1]), local_id(fv[2]), local_id(fv[3])
                push!(tris_list, (i1, i2, i3))
                _push_unique_edge!(edges_list, seen_edges, i1, i2)
                _push_unique_edge!(edges_list, seen_edges, i2, i3)
                _push_unique_edge!(edges_list, seen_edges, i3, i1)
            elseif length(fv) == 4
                i1, i2, i3, i4 = local_id(fv[1]), local_id(fv[2]), local_id(fv[3]),
                local_id(fv[4])
                push!(tris_list, (i1, i2, i3))
                push!(tris_list, (i1, i3, i4))
                # Record only the four outer quad edges (omit the triangulation diagonal).
                _push_unique_edge!(edges_list, seen_edges, i1, i2)
                _push_unique_edge!(edges_list, seen_edges, i2, i3)
                _push_unique_edge!(edges_list, seen_edges, i3, i4)
                _push_unique_edge!(edges_list, seen_edges, i4, i1)
            end
        end
        push!(
            patches_meta,
            Dict{String, Any}(
                "name" => pname,
                "role" => get(role_map, pname, "free"),
                "tri_start" => t_start,
                "tri_count" => length(tris_list) - t_start,
                "edge_start" => e_start,
                "edge_count" => length(edges_list) - e_start
            )
        )
    end

    n_v = length(vol_indices)
    verts0 = Matrix{Float64}(undef, 3, n_v)
    surf_map_indices = Vector{Int}(undef, n_v)
    @inbounds for i in 1:n_v
        gv = vol_indices[i]
        verts0[1, i] = zone.coords[1, gv]
        verts0[2, i] = zone.coords[2, gv]
        verts0[3, i] = zone.coords[3, gv]
        surf_map_indices[i] = get(v2s, gv, 0)
    end
    tris = Matrix{Int}(undef, 3, length(tris_list))
    @inbounds for (f, t) in enumerate(tris_list)
        tris[1, f], tris[2, f], tris[3, f] = t
    end
    edges = Matrix{Int}(undef, 2, length(edges_list))
    @inbounds for (e, ed) in enumerate(edges_list)
        edges[1, e], edges[2, e] = ed
    end
    return SurfaceZoneCache(
        zone.name, verts0, copy(verts0), tris, edges, vol_indices, surf_map_indices,
        patches_meta
    )
end

function _collect_obstacles(session::DeformationSession)::Vector{ObstacleCache}
    out = ObstacleCache[]
    idx = 0
    for c in session.constraints.constraints
        if c isa ObstacleContainmentConstraint
            idx += 1
            push!(
                out,
                ObstacleCache(
                    idx, c.name, string(c.mode),
                    copy(c.obs_trimesh.coords0), copy(c.obs_trimesh.tris)
                )
            )
        end
    end
    return out
end

function _ffd_edges_0based(n_cp::NTuple{3, Int})::Vector{Vector{Int}}
    nx, ny, nz = n_cp
    edges = Vector{Int}[]
    lin0(i, j, k) = (i - 1) + nx * ((j - 1) + ny * (k - 1))
    for k in 1:nz, j in 1:ny, i in 1:nx
        u = lin0(i, j, k)
        i < nx && push!(edges, [u, lin0(i + 1, j, k)])
        j < ny && push!(edges, [u, lin0(i, j + 1, k)])
        k < nz && push!(edges, [u, lin0(i, j, k + 1)])
    end
    return edges
end

function _ffd_edges_2d_0based(n_cp::NTuple{2, Int})::Vector{Vector{Int}}
    nu, nv = n_cp
    edges = Vector{Int}[]
    lin0(i, j) = (i - 1) + nu * (j - 1)
    for j in 1:nv, i in 1:nu

        u = lin0(i, j)
        i < nu && push!(edges, [u, lin0(i + 1, j)])
        j < nv && push!(edges, [u, lin0(i, j + 1)])
    end
    return edges
end

function _mat_to_pts(m::AbstractMatrix{<:Real})::Vector{Vector{Float64}}
    if size(m, 1) == 2
        return [Float64[m[1, j], m[2, j]] for j in axes(m, 2)]
    end
    return [Float64[m[1, j], m[2, j], m[3, j]] for j in axes(m, 2)]
end

function _block_base_cp_flat(b::FFDBlockConfig)::Matrix{Float64}
    if b.kind === :control_points && b.control_points !== nothing
        return reshape(b.control_points, b.dim, :)
    end
    if b.dim == 3
        bmin = SVector{3, Float64}(b.bmin[1], b.bmin[2], b.bmin[3])
        bmax = SVector{3, Float64}(b.bmax[1], b.bmax[2], b.bmax[3])
        ncp = (b.n_cp[1], b.n_cp[2], b.n_cp[3])
        degs = (b.degrees[1], b.degrees[2], b.degrees[3])
        cf = (b.clamped_faces[1], b.clamped_faces[2], b.clamped_faces[3])
        ffd = create_box_ffd(b.name, bmin, bmax, ncp; degrees = degs, clamped_faces = cf)
        return copy(flat_control_points(ffd))
    else
        bmin = SVector{2, Float64}(b.bmin[1], b.bmin[2])
        bmax = SVector{2, Float64}(b.bmax[1], b.bmax[2])
        ncp = (b.n_cp[1], b.n_cp[2])
        degs = (b.degrees[1], b.degrees[2])
        cf = (b.clamped_faces[1], b.clamped_faces[2])
        ffd = create_box_ffd(b.name, bmin, bmax, ncp; degrees = degs, clamped_faces = cf)
        return copy(flat_control_points(ffd))
    end
end

function _total_3d_cps(session::DeformationSession)::Int
    session.ffd_tree === nothing && return 0
    return sum(size(n.base_cp_flat, 2) for n in session.ffd_tree.nodes; init = 0)
end

function _install_session!(
        st::GUIState,
        cfg::DeformationConfig,
        cfg_path::AbstractString;
        preserve_alpha::Bool = false,
        preserve_baselines::Bool = false
)
    session = build_session(cfg; method = :tree, threaded = true)
    old_n = length(st.alpha)
    n_z = length(session.mesh.zones)
    st.config_path = isempty(cfg_path) ? st.config_path : abspath(cfg_path)
    st.config = cfg
    st.session = session
    if !(preserve_alpha && old_n == session.n_dv)
        st.alpha = zeros(Float64, session.n_dv)
    end
    if session.ffd_tree !== nothing
        tot_cp = _total_3d_cps(session)
        st.cp_deltas = zeros(Float64, 3, tot_cp)
        st.cp_coords = _mat_to_pts(session.ffd_tree.nodes[1].base_cp_flat)
    else
        st.cp_deltas = zeros(Float64, 3, 0)
        st.cp_coords = Vector{Float64}[]
    end
    if cfg.ffd !== nothing && !isempty(cfg.ffd.blocks)
        st.cp_block_coords = [_mat_to_pts(_block_base_cp_flat(b)) for b in cfg.ffd.blocks]
    else
        st.cp_block_coords = Vector{Vector{Float64}}[]
    end
    if !(preserve_baselines && length(st.baseline_coords) == n_z)
        st.baseline_coords = [copy(z.coords) for z in session.mesh.zones]
        st.zone_transformed = fill(false, n_z)
    end
    st.surfaces = [_extract_all_zone_surface(
                       session.mesh.zones[iz], cfg.mesh.zones[iz], session.zone_s2v[iz]
                   )
                   for iz in 1:n_z]
    st.obstacles = _collect_obstacles(session)
    st.last_quality = nothing
    eval_surface_and_constraints!(st)
    return st
end

"""
    load_case!(st::GUIState, cfg_path::AbstractString) -> GUIState

Load a YAML configuration file, construct a fresh [`DeformationSession`](@ref), extract
per-zone surface caches and obstacle meshes, and evaluate baseline telemetry.
"""
function load_case!(st::GUIState, cfg_path::AbstractString)::GUIState
    lock(st.lock) do
        cfg = load_config(cfg_path)
        raw = MeshAmoeba.YAML.load_file(abspath(cfg_path))
        st.workflow = (raw isa AbstractDict && haskey(raw, "workflow") &&
                       raw["workflow"] isa AbstractDict) ?
                      _deep_str_keys(raw["workflow"]) : nothing
        _install_session!(st, cfg, cfg_path; preserve_alpha = false,
            preserve_baselines = false)
    end
    return st
end

"""
    reset_state!(st::GUIState) -> Float64

Zero all design-variable values and direct control-point offsets, re-evaluate deformed
surfaces and constraints, and return the elapsed evaluation time in milliseconds.
"""
function reset_state!(st::GUIState)::Float64
    return lock(st.lock) do
        fill!(st.alpha, 0.0)
        fill!(st.cp_deltas, 0.0)
        eval_surface_and_constraints!(st)
    end
end

function _coord_sys_dict(cs)::Dict{String, Any}
    if cs isa CylindricalCoordSystem
        return Dict{String, Any}(
            "type" => "cylindrical", "origin" => collect(cs.origin),
            "axis" => collect(cs.axis)
        )
    end
    return Dict{String, Any}(
        "type" => "cartesian", "origin" => [0.0, 0.0, 0.0], "axis" => [0.0, 0.0, 1.0]
    )
end

function _periodicity_dict(p)::Dict{String, Any}
    if p isa RotationalPeriodicityConfig
        return Dict{String, Any}("type" => "rotational", "n_blades" => p.n_blades)
    elseif p isa TranslationalPeriodicityConfig
        return Dict{String, Any}(
            "type" => "translational", "pitch_vector" => collect(p.pitch_vector),
            "window_periods" => p.window_periods
        )
    end
    return Dict{String, Any}("type" => "none")
end

function _idwarp_dict(iw)
    iw === nothing && return nothing
    ew = iw.endwall_follow === nothing ? nothing :
         Dict{String, Any}(
        "mode" => string(iw.endwall_follow.mode),
        "metric" => string(iw.endwall_follow.metric),
        "local_rotation_2d" => iw.endwall_follow.local_rotation_2d,
        "alpha_2d" => iw.endwall_follow.alpha_2d,
        "freeze_u_on_patches" => copy(iw.endwall_follow.freeze_u_on_patches),
        "freeze_theta_on_patches" => copy(iw.endwall_follow.freeze_theta_on_patches)
    )
    return Dict{String, Any}(
        "rotation_extractor" => string(iw.rotation_extractor),
        "a_exp" => iw.a_exp, "b_exp" => iw.b_exp, "alpha" => iw.alpha,
        "l_def_factor" => iw.l_def_factor, "leaf_size" => iw.leaf_size,
        "error_tol" => iw.error_tol, "pushup_mode" => string(iw.pushup_mode),
        "n_chunks" => iw.n_chunks, "endwall_follow" => ew
    )
end

function _turbomachinery_dict(cfg::DeformationConfig)
    (cfg.ffd === nothing || cfg.ffd.turbomachinery === nothing) && return nothing
    tc = cfg.ffd.turbomachinery
    uv_rows = [Float64[tc.mixing_plane_uv[1, j], tc.mixing_plane_uv[2, j]]
               for j in axes(tc.mixing_plane_uv, 2)]
    return Dict{String, Any}(
        "tip_clearance" => tc.tip_clearance,
        "tip_clearance_profile" => copy(tc.tip_clearance_profile),
        "endwall_patches" => copy(tc.endwall_patches),
        "mixing_plane_patches" => copy(tc.mixing_plane_patches),
        "mixing_plane_uv" => uv_rows
    )
end

function _output_dict(out::OutputConfig)::Dict{String, Any}
    return Dict{String, Any}(
        "directory" => out.directory, "cgns_export" => out.cgns_export,
        "cgns_filename" => out.cgns_filename, "vtk_export" => out.vtk_export,
        "vtk_surface" => out.vtk_surface, "vtk_volume" => out.vtk_volume
    )
end

function _ffd_state_dict(st::GUIState)
    (st.session === nothing || st.session.ffd_tree === nothing) && return nothing
    node = st.session.ffd_tree.nodes[1]
    p0 = node.base_cp_flat
    bmin = [minimum(@view p0[d, :]) for d in 1:3]
    bmax = [maximum(@view p0[d, :]) for d in 1:3]
    blk_kind = "box"
    if st.config !== nothing && st.config.ffd !== nothing
        b1 = findfirst(b -> b.dim == 3, st.config.ffd.blocks)
        b1 !== nothing && (blk_kind = string(st.config.ffd.blocks[b1].kind))
    end
    return Dict{String, Any}(
        "name" => node.block.name, "kind" => blk_kind, "n_cp" => collect(node.n_cp),
        "degrees" => collect(node.degrees), "bmin" => bmin, "bmax" => bmax,
        "cp_coords0" => _mat_to_pts(p0), "cp_coords" => st.cp_coords,
        "edges" => _ffd_edges_0based(node.n_cp)
    )
end

function _ffd_blocks_dict(st::GUIState)::Vector{Dict{String, Any}}
    (st.config === nothing || st.config.ffd === nothing) && return Dict{String, Any}[]
    ffd_cfg = st.config.ffd
    cpl_map = Dict{String, NestedCouplingConfig}(c.block_name => c
    for c in ffd_cfg.couplings)
    out = Dict{String, Any}[]
    off3 = 0
    for (idx, b) in enumerate(ffd_cfg.blocks)
        p0_flat = _block_base_cp_flat(b)
        cp0 = _mat_to_pts(p0_flat)
        cpd = idx <= length(st.cp_block_coords) ? st.cp_block_coords[idx] : cp0
        bmin = [minimum(@view p0_flat[d, :]) for d in 1:b.dim]
        bmax = [maximum(@view p0_flat[d, :]) for d in 1:b.dim]
        cpl = get(cpl_map, b.name, NestedCouplingConfig(b.name, "", :root))
        edges = b.dim == 3 ? _ffd_edges_0based((b.n_cp[1], b.n_cp[2], b.n_cp[3])) :
                _ffd_edges_2d_0based((b.n_cp[1], b.n_cp[2]))
        cp_off = b.dim == 3 ? off3 : -1
        b.dim == 3 && (off3 += size(p0_flat, 2))
        push!(
            out,
            Dict{String, Any}(
                "index" => idx, "name" => b.name, "kind" => string(b.kind), "dim" => b.dim,
                "bmin" => bmin, "bmax" => bmax, "n_cp" => copy(b.n_cp),
                "degrees" => copy(b.degrees),
                "clamped_faces" => [Int[p[1], p[2]] for p in b.clamped_faces],
                "parent" => cpl.parent_name, "nesting_mode" => string(cpl.mode),
                "cp_coords0" => cp0, "cp_coords" => cpd, "edges" => edges,
                "cp_offset" => cp_off
            )
        )
    end
    return out
end

function _empty_state_dict()::Dict{String, Any}
    return Dict{String, Any}(
        "ok" => true, "config_path" => "",
        "metadata" => Dict("name" => "empty", "description" => ""),
        "coordinate_system" => _coord_sys_dict(CartesianCoordSystem()),
        "zones" => [], "ref_geom" => [], "ffd" => nothing, "ffd_blocks" => [],
        "turbomachinery" => nothing, "design_variables" => [],
        "surface_constraints" => [], "constraints" => [], "obstacles" => [],
        "idwarp" => nothing, "output" => nothing, "last_quality" => nothing,
        "any_violated" => false, "constraints_stale" => false,
        "has_moving_patches" => false, "alpha" => Float64[],
        "workflow" => nothing
    )
end

"""
    state_dict(st::GUIState) -> Dict{String, Any}

Build a JSON-serializable snapshot dictionary for `GET /api/state`.
"""
function state_dict(st::GUIState)::Dict{String, Any}
    return lock(st.lock) do
        (st.config === nothing || st.session === nothing) && return _empty_state_dict()
        cfg, sess = st.config, st.session
        zones = [Dict{String, Any}(
                     "zone_index" => iz, "name" => z.name, "n_nodes" => n_nodes(z),
                     "n_cells" => n_cells(z), "source_path" => cfg.mesh.zones[iz].mesh_file,
                     "transformed" =>
                         iz <= length(st.zone_transformed) ? st.zone_transformed[iz] :
                         false,
                     "periodicity" => _periodicity_dict(cfg.mesh.zones[iz].periodicity),
                     "symmetry_planes" => [Dict{String, Any}(
                          "name" => sp.name, "origin" => collect(sp.origin),
                          "normal" => collect(sp.normal), "patches" => copy(sp.patches)
                      ) for sp in cfg.mesh.zones[iz].symmetry_planes],
                     "patches" => [Dict{String, Any}(
                          "name" => p.name, "cgns_patch" => p.cgns_patch,
                          "role" => string(p.role), "partner" => p.partner
                      ) for p in cfg.mesh.zones[iz].patches]
                 ) for (iz, z) in enumerate(sess.mesh.zones)]
        ref_geom = [Dict{String, Any}(
                        "name" => r.name, "kind" => string(r.kind),
                        "origin" => collect(r.origin), "vector" => collect(r.vector),
                        "points" => _mat_to_pts(r.points),
                        "dependencies" => copy(r.dependencies)
                    ) for r in cfg.ref_geom]
        dvs = Dict{String, Any}[]
        off = 0
        for (i, dvc) in enumerate(cfg.design_variables)
            np = n_params(sess.design_vars[i])
            vals = st.alpha[(off + 1):(off + np)]
            off += np
            lo, hi = dvc.bounds
            bnds = (isfinite(lo) && isfinite(hi)) ? Float64[lo, hi] : nothing
            push!(dvs,
                Dict{String, Any}(
                    "name" => dvc.name, "kind" => string(dvc.kind),
                    "target_indices" => copy(dvc.target_indices),
                    "components" => copy(dvc.components), "origin" => collect(dvc.origin),
                    "axis" => collect(dvc.axis), "ref_axis" => dvc.ref_axis,
                    "scale" => dvc.scale, "scale_mask" => collect(dvc.scale_mask),
                    "bounds" => bnds, "n_params" => np, "values" => vals
                ))
        end
        scs = [Dict{String, Any}(
                   "name" => sc.name, "kind" => string(sc.kind),
                   "patches" => copy(sc.patch_names),
                   "src_indices" => copy(sc.src_indices),
                   "mirror_indices" => copy(sc.mirror_indices),
                   "clamped_indices" => copy(sc.clamped_indices),
                   "node_indices" => copy(sc.node_indices),
                   "origin" => collect(sc.origin), "normal" => collect(sc.normal),
                   "ref_plane" => sc.ref_plane
               ) for sc in cfg.surface_constraints]
        c_full = Dict{String, Any}[]
        for (i, cc) in enumerate(cfg.constraints)
            rep = i <= length(st.last_constraints) ? st.last_constraints[i] :
                  Dict{String, Any}("values" => Float64[], "violated" => false,
                "topologically_valid" => nothing, "message" => "")
            push!(c_full,
                Dict{String, Any}(
                    "name" => cc.name, "type" => string(cc.type),
                    "surface_patches" => copy(cc.surface_patches),
                    "aggregation" => string(cc.aggregation), "ks_rho" => cc.ks_rho,
                    "relative" => cc.relative, "sense" => string(cc.sense),
                    "has_min" => cc.has_min, "min_value" =>
                        cc.has_min ? cc.min_value : nothing,
                    "has_max" => cc.has_max, "max_value" =>
                        cc.has_max ? cc.max_value : nothing,
                    "projection_dir" => copy(cc.projection_dir),
                    "grid_samples" => copy(cc.grid_samples),
                    "points" => [copy(p) for p in cc.points],
                    "curve_ref" => cc.curve_ref, "plane_ref" => cc.plane_ref,
                    "mode" => cc.mode === :none ? "" : string(cc.mode),
                    "obstacle_file" => cc.obstacle_file,
                    "obstacle_unit" => cc.obstacle_unit,
                    "obstacle_scale" => cc.obstacle_scale,
                    "min_clearance" => cc.min_clearance,
                    "normalize_ks" => cc.normalize_ks,
                    "values" => rep["values"], "violated" => rep["violated"],
                    "topologically_valid" => rep["topologically_valid"],
                    "message" => rep["message"]
                ))
        end
        obs = [Dict{String, Any}(
                   "index" => o.index, "name" => o.name, "mode" => o.mode,
                   "n_verts" => size(o.verts, 2), "n_tris" => size(o.tris, 2)
               ) for o in st.obstacles]
        return Dict{String, Any}(
            "ok" => true, "config_path" => st.config_path,
            "metadata" => Dict(
                "name" => cfg.metadata.name, "description" => cfg.metadata.description
            ),
            "coordinate_system" => _coord_sys_dict(cfg.mesh.coordinate_system),
            "zones" => zones, "ref_geom" => ref_geom, "ffd" => _ffd_state_dict(st),
            "ffd_blocks" => _ffd_blocks_dict(st),
            "turbomachinery" => _turbomachinery_dict(cfg),
            "design_variables" => dvs, "surface_constraints" => scs,
            "constraints" => c_full, "obstacles" => obs,
            "idwarp" => _idwarp_dict(cfg.idwarp), "output" => _output_dict(cfg.output),
            "last_quality" => st.last_quality, "any_violated" => st.any_violated,
            "constraints_stale" => st.constraints_stale,
            "has_moving_patches" => any(
                any(p -> p.role == :moving, z.patches) for z in cfg.mesh.zones
            ),
            "alpha" => copy(st.alpha),
            "workflow" => st.workflow === nothing ? nothing : deepcopy(st.workflow)
        )
    end
end
