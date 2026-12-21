mutable struct SurfaceZoneCache
    name::String
    verts0::Matrix{Float64}
    verts::Matrix{Float64}
    tris::Matrix{Int}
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
    surfaces::Vector{SurfaceZoneCache}
    obstacles::Vector{ObstacleCache}
    last_constraints::Vector{Dict{String, Any}}
    last_quality::Union{Nothing, Vector{Dict{String, Any}}}
    any_violated::Bool
end

function GUIState()
    return GUIState(
        ReentrantLock(), "", nothing, nothing, Float64[], zeros(Float64, 3, 0),
        Vector{Float64}[], SurfaceZoneCache[], ObstacleCache[],
        Dict{String, Any}[], nothing, false
    )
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
    patches_meta = Dict{String, Any}[]

    local_id(gv::Int) = get!(node_to_local, gv) do
        push!(vol_indices, gv)
        length(vol_indices)
    end

    for pname in pnames
        patch = zone.patches[pname]
        t_start = length(tris_list)
        for f in 1:n_faces(patch)
            fv = patch_face_vertices(patch, f)
            if length(fv) == 3
                push!(tris_list, (local_id(fv[1]), local_id(fv[2]), local_id(fv[3])))
            elseif length(fv) == 4
                i1, i2, i3, i4 = local_id(fv[1]), local_id(fv[2]), local_id(fv[3]),
                local_id(fv[4])
                push!(tris_list, (i1, i2, i3))
                push!(tris_list, (i1, i3, i4))
            end
        end
        push!(
            patches_meta,
            Dict{String, Any}(
                "name" => pname,
                "role" => get(role_map, pname, "free"),
                "tri_start" => t_start,
                "tri_count" => length(tris_list) - t_start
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
    return SurfaceZoneCache(
        zone.name, verts0, copy(verts0), tris, vol_indices, surf_map_indices, patches_meta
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

function _mat_to_pts(m::AbstractMatrix{<:Real})::Vector{Vector{Float64}}
    return [Float64[m[1, j], m[2, j], m[3, j]] for j in axes(m, 2)]
end

function _install_session!(
        st::GUIState,
        cfg::DeformationConfig,
        cfg_path::AbstractString;
        preserve_alpha::Bool = false
)
    session = build_session(cfg; method = :tree, threaded = true)
    old_n = length(st.alpha)
    st.config_path = isempty(cfg_path) ? st.config_path : abspath(cfg_path)
    st.config = cfg
    st.session = session
    if preserve_alpha && old_n == session.n_dv
        # keep existing alpha vector
    else
        st.alpha = zeros(Float64, session.n_dv)
    end
    if session.ffd_tree !== nothing
        p0 = session.ffd_tree.nodes[1].base_cp_flat
        st.cp_deltas = zeros(Float64, 3, size(p0, 2))
        st.cp_coords = _mat_to_pts(p0)
    else
        st.cp_deltas = zeros(Float64, 3, 0)
        st.cp_coords = Vector{Float64}[]
    end
    st.surfaces = [_extract_all_zone_surface(
                       session.mesh.zones[iz], cfg.mesh.zones[iz], session.zone_s2v[iz]
                   )
                   for iz in eachindex(session.mesh.zones)]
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
        _install_session!(st, cfg, cfg_path; preserve_alpha = false)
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

function _ffd_state_dict(st::GUIState)
    (st.session === nothing || st.session.ffd_tree === nothing) && return nothing
    node = st.session.ffd_tree.nodes[1]
    p0 = node.base_cp_flat
    bmin = [minimum(@view p0[d, :]) for d in 1:3]
    bmax = [maximum(@view p0[d, :]) for d in 1:3]
    return Dict{String, Any}(
        "name" => node.block.name,
        "n_cp" => collect(node.n_cp),
        "degrees" => collect(node.degrees),
        "bmin" => bmin,
        "bmax" => bmax,
        "cp_coords0" => _mat_to_pts(p0),
        "cp_coords" => st.cp_coords,
        "edges" => _ffd_edges_0based(node.n_cp)
    )
end

"""
    state_dict(st::GUIState) -> Dict{String, Any}

Build a JSON-serializable snapshot dictionary for `GET /api/state`.
"""
function state_dict(st::GUIState)::Dict{String, Any}
    return lock(st.lock) do
        if st.config === nothing || st.session === nothing
            return Dict{String, Any}(
                "ok" => true, "config_path" => "",
                "metadata" => Dict("name" => "empty", "description" => ""),
                "zones" => [], "ref_geom" => [], "ffd" => nothing,
                "design_variables" => [], "surface_constraints" => [],
                "constraints" => [], "obstacles" => [], "last_quality" => nothing,
                "any_violated" => false, "alpha" => Float64[]
            )
        end
        cfg = st.config
        sess = st.session
        zones = [Dict{String, Any}(
                     "zone_index" => iz,
                     "name" => z.name,
                     "n_nodes" => n_nodes(z),
                     "n_cells" => n_cells(z),
                     "patches" =>
                         [Dict{String, Any}("name" => p.name, "role" => string(p.role))
                          for p in cfg.mesh.zones[iz].patches]
                 )
                 for (iz, z) in enumerate(sess.mesh.zones)]
        ref_geom = [Dict{String, Any}(
                        "name" => r.name,
                        "kind" => string(r.kind),
                        "origin" => collect(r.origin),
                        "vector" => collect(r.vector),
                        "points" => _mat_to_pts(r.points),
                        "dependencies" => copy(r.dependencies)
                    )
                    for r in cfg.ref_geom]
        dvs = Dict{String, Any}[]
        off = 0
        for (i, dvc) in enumerate(cfg.design_variables)
            np = n_params(sess.design_vars[i])
            vals = st.alpha[(off + 1):(off + np)]
            off += np
            lo, hi = dvc.bounds
            bnds = (isfinite(lo) && isfinite(hi)) ? Float64[lo, hi] : nothing
            push!(
                dvs,
                Dict{String, Any}(
                    "name" => dvc.name, "kind" => string(dvc.kind), "bounds" => bnds,
                    "scale" => dvc.scale, "n_params" => np, "values" => vals
                )
            )
        end
        scs = [Dict{String, Any}(
                   "name" => sc.name, "kind" => string(sc.kind),
                   "origin" => collect(sc.origin), "normal" => collect(sc.normal)
               )
               for sc in cfg.surface_constraints]
        c_full = Dict{String, Any}[]
        for (i, cc) in enumerate(cfg.constraints)
            rep = i <= length(st.last_constraints) ? st.last_constraints[i] :
                  Dict{String, Any}("values" => Float64[], "violated" => false,
                "topologically_valid" => nothing, "message" => "")
            push!(
                c_full,
                Dict{String, Any}(
                    "name" => cc.name, "type" => string(cc.type),
                    "surface_patches" => copy(cc.surface_patches),
                    "has_min" => cc.has_min, "min_value" =>
                        cc.has_min ? cc.min_value : nothing,
                    "has_max" => cc.has_max, "max_value" =>
                        cc.has_max ? cc.max_value : nothing,
                    "min_clearance" => cc.min_clearance,
                    "mode" => cc.mode === :none ? "" : string(cc.mode),
                    "values" => rep["values"], "violated" => rep["violated"],
                    "topologically_valid" => rep["topologically_valid"],
                    "message" => rep["message"]
                )
            )
        end
        obs = [Dict{String, Any}(
                   "index" => o.index, "name" => o.name, "mode" => o.mode,
                   "n_verts" => size(o.verts, 2), "n_tris" => size(o.tris, 2)
               )
               for o in st.obstacles]
        return Dict{String, Any}(
            "ok" => true, "config_path" => st.config_path,
            "metadata" => Dict(
                "name" => cfg.metadata.name, "description" => cfg.metadata.description
            ),
            "zones" => zones, "ref_geom" => ref_geom, "ffd" => _ffd_state_dict(st),
            "design_variables" => dvs, "surface_constraints" => scs,
            "constraints" => c_full, "obstacles" => obs, "last_quality" => st.last_quality,
            "any_violated" => st.any_violated, "alpha" => copy(st.alpha)
        )
    end
end
