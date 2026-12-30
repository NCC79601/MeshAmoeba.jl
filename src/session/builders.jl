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
                c.mode === :rigid_translate && throw(
                    ConfigError(
                    "Cross-dimension 2D meridional -> 3D FFD coupling does not support `nesting_mode: rigid_translate` (block `$(c.block_name)`)."
                )
                )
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

function _format_overflow_faces(faces::Vector{Tuple{Int, Int}})::String
    labels = Dict(
        (1, 1) => "-i", (1, 2) => "+i",
        (2, 1) => "-j", (2, 2) => "+j",
        (3, 1) => "-k", (3, 2) => "+k"
    )
    return isempty(faces) ? "none" : join([get(labels, f, string(f)) for f in faces], ", ")
end

function _is_ffd_ancestor(nodes, anc::Int, nid::Int)::Bool
    cur = nodes[nid].parent_idx
    while cur > 0
        cur == anc && return true
        cur = nodes[cur].parent_idx
    end
    return false
end

function _partition_zone_3d_free_exterior(
        ffd_cfg::Union{Nothing, FFDConfig},
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig
)::Tuple{Set{String}, Set{String}}
    ffd_cfg === nothing && return (Set{String}(), Set{String}())
    deform_names = Set{String}(p.name for p in zc.patches if p.motion === :deform)
    strict_bound = Set{String}()
    any_fe = Set{String}()
    for b in ffd_cfg.blocks
        (b.dim == 3 && b.bind.kind === :patches) || continue
        res_all = Set{String}(_resolve_zone_patch_names(zone, b.bind.targets))
        res_fe = Set{String}(_resolve_zone_patch_names(zone, b.bind.free_exterior))
        for pn in res_all
            pn in deform_names || continue
            if pn in res_fe
                push!(any_fe, pn)
            else
                push!(strict_bound, pn)
            end
        end
    end
    return (setdiff(any_fe, strict_bound), any_fe)
end

function _compute_free_exterior_vol_set(
        ffd_tree,
        ffd_cfg::Union{Nothing, FFDConfig},
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig
)::Set{Int}
    (ffd_tree === nothing || ffd_cfg === nothing) && return Set{Int}()
    free_ext_only_pnames, _ = _partition_zone_3d_free_exterior(ffd_cfg, zone, zc)
    isempty(free_ext_only_pnames) && return Set{Int}()

    protected_vset = Set{Int}()
    cand_vset = Set{Int}()
    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        if p.motion === :fixed ||
           (!(p.name in free_ext_only_pnames) && p.motion === :deform) ||
           (p.motion === :slide && p.kind !== :symmetry)
            union!(protected_vset, zone.patches[p.name].face_nodes)
        elseif p.name in free_ext_only_pnames
            union!(cand_vset, zone.patches[p.name].face_nodes)
        end
    end
    setdiff!(cand_vset, protected_vset)
    isempty(cand_vset) && return Set{Int}()

    covered_vset = Set{Int}()
    b3_cfgs = FFDBlockConfig[b for b in ffd_cfg.blocks if b.dim == 3]
    for (nid, b) in enumerate(b3_cfgs)
        b.bind.kind === :patches || continue
        resolved = _resolve_zone_patch_names(zone, b.bind.targets)
        matched = String[pn for pn in resolved if pn in free_ext_only_pnames]
        isempty(matched) && continue
        blk_cands = Set{Int}()
        for pn in matched
            for v in zone.patches[pn].face_nodes
                v in cand_vset && push!(blk_cands, v)
            end
        end
        isempty(blk_cands) && continue
        cvec = sort!(collect(blk_cands))
        # Strict interior only: never capture exterior free_exterior vertices via bowing tolerance.
        sts, _, _, _, _ = classify_ffd_points(
            ffd_tree.nodes[nid].block, zone.coords[:, cvec]; curved_boundary_tol = 0.0
        )
        for (k, vi) in enumerate(cvec)
            sts[k] === :inside && push!(covered_vset, vi)
        end
    end
    return setdiff!(cand_vset, covered_vset)
end

function _build_zone_3d_embeddings(
        ffd_tree::NestedFFDTree{3, Float64},
        X_surf0::Matrix{Float64},
        mov_local::Vector{Int},
        ffd_cfg::FFDConfig,
        zone::UnstructuredZone{Float64},
        s2v::Vector{Int},
        zc::MeshZoneConfig
)
    nodes = ffd_tree.nodes
    nb = length(nodes)
    pt_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    par_embs = Vector{Union{Nothing, FFDBlockEmbedding{3, Float64}}}(nothing, nb)
    anc_embs = [Tuple{Int, FFDBlockEmbedding{3, Float64}}[] for _ in 1:nb]
    deform_names = Set{String}(p.name for p in zc.patches if p.motion === :deform)
    b3_cfgs = FFDBlockConfig[b for b in ffd_cfg.blocks if b.dim == 3]
    if isempty(mov_local)
        for nid in 1:nb
            b = b3_cfgs[nid]
            (b.bind.kind === :patches && !isempty(b.bind.free_exterior)) || continue
            resolved_fe = _resolve_zone_patch_names(zone, b.bind.free_exterior)
            if any(pn -> pn in deform_names, resolved_fe)
                @warn("FFD block `$(nodes[nid].block.name)` in zone `$(zone.name)` contains 0 active (`:inside`) vertices of its bound patches; verify cage placement.")
            end
        end
        return (pt_embs, par_embs, anc_embs)
    end
    depths = _nested_3d_depths(ffd_tree)
    boxes = [_node_aabb_3d(n) for n in nodes]
    block_patch_sets = Vector{Union{Nothing, Set{Int}}}(nothing, nb)
    strict_patch_vsets = [Set{Int}() for _ in 1:nb]
    block_has_free_ext = falses(nb)
    for nid in 1:nb
        b = b3_cfgs[nid]
        b.bind.kind === :patches || continue
        blk_fe = Set{String}(
            pn
        for pn in _resolve_zone_patch_names(zone, b.bind.free_exterior)
        if pn in deform_names
        )
        vset = Set{Int}()
        for pn in _resolve_zone_patch_names(zone, b.bind.targets)
            pnodes = zone.patches[pn].face_nodes
            union!(vset, pnodes)
            if pn in blk_fe
                block_has_free_ext[nid] = true
            else
                union!(strict_patch_vsets[nid], pnodes)
            end
        end
        !isempty(vset) && (block_patch_sets[nid] = vset)
    end

    cand_status = [Dict{Int, Symbol}() for _ in 1:nb]
    cand_params = [Dict{Int, SVector{3, Float64}}() for _ in 1:nb]
    cand_overflow = [Tuple{Int, Int}[] for _ in 1:nb]
    cand_affine = fill(true, nb)
    for nid in 1:nb
        pset = block_patch_sets[nid]
        pset === nothing && continue
        cands = Int[si for si in mov_local if s2v[si] in pset]
        if isempty(cands)
            if block_has_free_ext[nid]
                @warn("FFD block `$(nodes[nid].block.name)` in zone `$(zone.name)` contains 0 active (`:inside`) vertices of its bound patches; verify cage placement.")
            end
            continue
        end
        strict_set = strict_patch_vsets[nid]
        c_tol = isempty(strict_set) ? 0.0 : 0.01
        sts, prms, res_vec, ovf, is_aff = classify_ffd_points(
            nodes[nid].block, X_surf0[:, cands]; curved_boundary_tol = c_tol
        )
        raw_diag = _ffd_cp_bbox_diag(nodes[nid].block)
        res_tol = max(1.0e-6 * raw_diag, 1.0e-9)
        n_inside_blk = 0
        n_bow = 0
        max_bow_res = 0.0
        strict_invalid_sis = Int[]
        for (k, si) in enumerate(cands)
            st_k = sts[k]
            is_strict = s2v[si] in strict_set
            # Vertices attached only via a free_exterior patch must lie strictly inside
            # the cage; exterior vertices (including bowing-halo ones) follow IDWarp.
            if !is_strict && (st_k !== :inside || res_vec[k] > res_tol)
                continue
            end
            if st_k === :inside
                n_inside_blk += 1
                if !is_aff && is_strict && res_vec[k] > res_tol
                    n_bow += 1
                    res_vec[k] > max_bow_res && (max_bow_res = res_vec[k])
                end
            elseif is_strict && st_k === :outside_invalid
                push!(strict_invalid_sis, si)
            end
            cand_status[nid][si] = st_k
            cand_params[nid][si] = SVector{3, Float64}(prms[1, k], prms[2, k], prms[3, k])
        end
        if n_inside_blk == 0
            @warn("FFD block `$(nodes[nid].block.name)` in zone `$(zone.name)` contains 0 active (`:inside`) vertices of its bound patches; verify cage placement.")
        end
        if !is_aff && n_bow > 0
            pct = round(100.0 * max_bow_res / max(raw_diag, eps()); sigdigits = 3)
            @warn("Curved FFD block `$(nodes[nid].block.name)` in zone `$(zone.name)` accepted $n_bow bound surface vertex/vertices via boundary-face projection within curved-cage bowing tolerance (max residual = $(round(max_bow_res; sigdigits=4)), $pct% of cage diagonal). Consider padding baseline control points slightly if full interior enclosure is desired.")
        end
        if isempty(strict_invalid_sis)
            cand_overflow[nid] = Tuple{Int, Int}[]
        elseif !block_has_free_ext[nid]
            cand_overflow[nid] = ovf
        else
            _, _, _, strict_ovf, _ = classify_ffd_points(
                nodes[nid].block, X_surf0[:, strict_invalid_sis]
            )
            cand_overflow[nid] = strict_ovf
        end
        cand_affine[nid] = is_aff
    end

    # Warn when incomparable sibling blocks both actively cover shared interface vertices.
    for a in 1:nb, b in (a + 1):nb

        (isempty(cand_status[a]) || isempty(cand_status[b])) && continue
        (_is_ffd_ancestor(nodes, a, b) || _is_ffd_ancestor(nodes, b, a)) && continue
        n_contested = 0
        for (si, st_a) in cand_status[a]
            if st_a === :inside && get(cand_status[b], si, :none) === :inside
                n_contested += 1
            end
        end
        if n_contested > 0
            @warn("Incomparable FFD blocks `$(nodes[a].block.name)` and `$(nodes[b].block.name)` both actively contain $n_contested shared vertex/vertices in zone `$(zone.name)`; use clamped cuts or a shared parent to avoid interface conflict.")
        end
    end

    assigned = [Int[] for _ in 1:nb]
    invalid_counts = zeros(Int, nb)
    for si in mov_local
        best_nid = 0
        best_tier = -1
        best_depth = -1
        best_vol = Inf
        for nid in 1:nb
            st = get(cand_status[nid], si, :none)
            st === :none && continue
            if st === :outside_invalid
                invalid_counts[nid] += 1
                continue
            end
            tier = st === :inside ? 2 : 1
            vol = boxes[nid][3]
            if tier > best_tier ||
               (tier == best_tier &&
                (depths[nid] > best_depth || (depths[nid] == best_depth && vol < best_vol)))
                best_nid = nid
                best_tier = tier
                best_depth = depths[nid]
                best_vol = vol
            end
        end
        best_nid > 0 && push!(assigned[best_nid], si)
    end

    if any(>(0), invalid_counts)
        parts = String[]
        for nid in 1:nb
            invalid_counts[nid] == 0 && continue
            detail = if !isempty(cand_overflow[nid])
                "unclamped overflow faces: $(_format_overflow_faces(cand_overflow[nid]))"
            elseif cand_affine[nid]
                "unresolved inversion"
            else
                "curved/non-separable cage exterior or unresolved inversion"
            end
            push!(
                parts,
                "block `$(nodes[nid].block.name)` ($(invalid_counts[nid]) invalid vertex/vertices; $detail)"
            )
        end
        throw(
            ConfigError(
            "Zone `$(zone.name)` has bound surface vertices outside valid FFD domain: " *
            join(parts, "; ") * "."
        )
        )
    end

    for nid in 1:nb
        idxs = assigned[nid]
        isempty(idxs) && continue
        n_pts = length(idxs)
        params = Matrix{Float64}(undef, 3, n_pts)
        active_mask = Vector{Bool}(undef, n_pts)
        for (k, si) in enumerate(idxs)
            xi = cand_params[nid][si]
            params[1, k] = xi[1]
            params[2, k] = xi[2]
            params[3, k] = xi[3]
            active_mask[k] = (cand_status[nid][si] === :inside)
        end
        W = _assemble_sparse_weights(nodes[nid].block, params; active_mask = active_mask)
        pt_embs[nid] = FFDBlockEmbedding{3, Float64}(nodes[nid].block.name, idxs, params, W)

        if nodes[nid].nesting_mode !== :rigid_translate
            Xm = X_surf0[:, idxs]
            anc = nodes[nid].parent_idx
            while anc > 0
                anc_sts, anc_prms, anc_res, _, _ = classify_ffd_points(nodes[anc].block, Xm)
                n_out = count(!=(:inside), anc_sts)
                if n_out > 0
                    max_r = maximum(anc_res)
                    throw(
                        ConfigError(
                        "Ancestor FFD block `$(nodes[anc].block.name)` must strictly contain all surface vertices assigned to child `$(nodes[nid].block.name)` in zone `$(zone.name)` ($n_out / $n_pts outside; max residual = $max_r)."
                    )
                    )
                end
                anc_W = _assemble_sparse_weights(nodes[anc].block, anc_prms)
                anc_emb = FFDBlockEmbedding{3, Float64}(
                    nodes[anc].block.name, idxs, anc_prms, anc_W
                )
                push!(anc_embs[nid], (anc, anc_emb))
                anc == nodes[nid].parent_idx && (par_embs[nid] = anc_emb)
                anc = nodes[anc].parent_idx
            end
        end
    end
    return (pt_embs, par_embs, anc_embs)
end

function _zone_bbox_diag(zone::UnstructuredZone{Float64})::Float64
    c = zone.coords
    isempty(c) && return 1.0
    bmin = MVector{3, Float64}(Inf, Inf, Inf)
    bmax = MVector{3, Float64}(-Inf, -Inf, -Inf)
    @inbounds for j in axes(c, 2), d in 1:3

        v = c[d, j]
        v < bmin[d] && (bmin[d] = v)
        v > bmax[d] && (bmax[d] = v)
    end
    return norm(SVector{3, Float64}(bmax[1] - bmin[1], bmax[2] - bmin[2], bmax[3] -
                                                                          bmin[3]))
end

function _resolve_zone_symmetry_planes(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig
)::Vector{SymmetryPlaneConfig}
    !isempty(zc.symmetry_planes) && return zc.symmetry_planes
    sym_patches = [p
                   for p in zc.patches
                   if p.kind === :symmetry && haskey(zone.patches, p.name)]
    isempty(sym_patches) && return SymmetryPlaneConfig[]

    L_bbox = max(_zone_bbox_diag(zone), 1.0)
    plan_tol = 1.0e-5 * L_bbox
    resolved = SymmetryPlaneConfig[]
    for p in sym_patches
        vids = sort!(unique(zone.patches[p.name].face_nodes))
        length(vids) >= 3 || throw(
            ConfigError(
            "Symmetry patch `$(p.name)` in zone `$(zone.name)` has fewer than 3 unique vertices."
        )
        )
        o = zero(SVector{3, Float64})
        @inbounds for vi in vids
            o += SVector{3, Float64}(zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi])
        end
        o /= length(vids)
        cov = zeros(Float64, 3, 3)
        @inbounds for vi in vids
            dx = SVector{3, Float64}(
                zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi]
            ) - o
            for r in 1:3, col in 1:3

                cov[r, col] += dx[r] * dx[col]
            end
        end
        cov ./= length(vids)
        ef = eigen(Symmetric(cov))
        evals = ef.values
        if evals[2] <= 1.0e-12 * max(evals[3], 1.0)
            throw(
                ConfigError(
                "Symmetry patch `$(p.name)` in zone `$(zone.name)` is collinear or degenerate."
            )
            )
        end
        n = SVector{3, Float64}(ef.vectors[1, 1], ef.vectors[2, 1], ef.vectors[3, 1])
        n = n / norm(n)
        max_dev = 0.0
        @inbounds for vi in vids
            xv = SVector{3, Float64}(zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi])
            dev = abs(dot(xv - o, n))
            dev > max_dev && (max_dev = dev)
        end
        max_dev <= plan_tol || throw(
            ConfigError(
            "Symmetry patch `$(p.name)` in zone `$(zone.name)` is non-planar (max deviation = $max_dev > $plan_tol)."
        )
        )
        # Snap near-canonical normals to exact unit axes and near-zero plane offsets to zero.
        snapped = false
        for d in 1:3
            if 1.0 - abs(n[d]) < 1.0e-12
                n = SVector{3, Float64}(d == 1 ? 1.0 : 0.0, d == 2 ? 1.0 : 0.0, d == 3 ?
                                                                                1.0 : 0.0)
                if abs(o[d]) < 1.0e-12 * L_bbox
                    o = SVector{3, Float64}(
                        d == 1 ? 0.0 : o[1],
                        d == 2 ? 0.0 : o[2],
                        d == 3 ? 0.0 : o[3]
                    )
                end
                snapped = true
                break
            end
        end
        if !snapped
            _, dom = findmax(abs.(n))
            n[dom] < 0.0 && (n = -n)
        end

        merged = false
        for (i, sp) in enumerate(resolved)
            dp = abs(dot(sp.normal, n))
            if dp > 1.0 - 1.0e-9
                if abs(dot(o - sp.origin, sp.normal)) <= plan_tol
                    new_ps = vcat(sp.patches, [p.name])
                    resolved[i] = SymmetryPlaneConfig(sp.name, sp.origin, sp.normal, new_ps)
                    merged = true
                    break
                else
                    throw(
                        ConfigError(
                        "Symmetry patches `$(sp.patches[1])` and `$(p.name)` in zone `$(zone.name)` are parallel but non-coplanar."
                    )
                    )
                end
            elseif dp >= 1.0e-6
                throw(
                    ConfigError(
                    "Symmetry patches `$(sp.patches[1])` and `$(p.name)` in zone `$(zone.name)` are not mutually orthogonal (|dot| = $dp)."
                )
                )
            end
        end
        if !merged
            for sp in resolved
                n = n - dot(n, sp.normal) * sp.normal
            end
            nn_orth = norm(n)
            nn_orth > 1.0e-12 || throw(
                ConfigError(
                "Symmetry patch `$(p.name)` in zone `$(zone.name)` became degenerate after orthogonalization."
            )
            )
            n = n / nn_orth
            max_dev_orth = 0.0
            @inbounds for vi in vids
                xv = SVector{3, Float64}(
                    zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi]
                )
                dev = abs(dot(xv - o, n))
                dev > max_dev_orth && (max_dev_orth = dev)
            end
            max_dev_orth <= plan_tol || throw(
                ConfigError(
                "Symmetry patch `$(p.name)` in zone `$(zone.name)` violates planarity after orthogonalization (max deviation = $max_dev_orth > $plan_tol)."
            )
            )
            length(resolved) < 3 || throw(
                ConfigError(
                "Zone `$(zone.name)` defines more than 3 mutually orthogonal symmetry planes."
            )
            )
            push!(
                resolved,
                SymmetryPlaneConfig("auto_sym_$(length(resolved) + 1)", o, n, [p.name])
            )
        end
    end
    return resolved
end

function _build_zone_sym_projections(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig,
        sym_planes::Vector{SymmetryPlaneConfig},
        v2s::Dict{Int, Int},
        x_surf0::Matrix{Float64}
)
    surf_projs = Tuple{Vector{Int}, SVector{3, Float64}, Vector{Float64}}[]
    vol_projs = Tuple{Vector{Int}, SVector{3, Float64}, Vector{Float64}}[]
    isempty(sym_planes) && return (surf_projs, vol_projs)
    L_bbox = max(_zone_bbox_diag(zone), 1.0)
    plan_tol = 1.0e-5 * L_bbox
    sym_kind_pnames = String[p.name
                             for p in zc.patches
                             if p.kind === :symmetry && haskey(zone.patches, p.name)]
    for sp in sym_planes
        n = sp.normal / norm(sp.normal)
        vset = Set{Int}()
        if !isempty(sp.patches)
            for pn in sp.patches
                haskey(zone.patches, pn) && union!(vset, zone.patches[pn].face_nodes)
            end
        else
            for pn in sym_kind_pnames
                for vi in zone.patches[pn].face_nodes
                    xv = SVector{3, Float64}(
                        zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi]
                    )
                    abs(dot(xv - sp.origin, n)) <= plan_tol && push!(vset, vi)
                end
            end
        end
        isempty(vset) && continue
        vol_idxs = sort!(collect(vset))
        d0_vol = Float64[dot(
                             SVector{3, Float64}(
                                 zone.coords[1, vi], zone.coords[2, vi], zone.coords[3, vi]
                             ),
                             n
                         ) for vi in vol_idxs]
        push!(vol_projs, (vol_idxs, n, d0_vol))
        surf_idxs = sort!(Int[v2s[vi] for vi in vol_idxs if haskey(v2s, vi)])
        if !isempty(surf_idxs)
            d0_surf = Float64[dot(
                                  SVector{3, Float64}(
                                      x_surf0[1, si], x_surf0[2, si], x_surf0[3, si]
                                  ),
                                  n
                              ) for si in surf_idxs]
            push!(surf_projs, (surf_idxs, n, d0_surf))
        end
    end
    return (surf_projs, vol_projs)
end

function _build_zone_symmetry(
        mc::MeshConfig, zc::MeshZoneConfig,
        sym_planes::Vector{SymmetryPlaneConfig} = zc.symmetry_planes
)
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
    isempty(sym_planes) && return per
    origins = SVector{3, Float64}[sp.origin for sp in sym_planes]
    normals = SVector{3, Float64}[sp.normal for sp in sym_planes]
    refl = PlanarReflectionSymmetry(origins, normals)
    return per isa NoSymmetry ? refl : CompositeSymmetryGroup(refl, per)
end

function _extract_zone_idwarp_surface(
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig;
        free_ext_vol_set::Set{Int} = Set{Int}()
)
    surf_patches = String[p.name
                          for p in zc.patches
                          if p.kind !== :internal && p.kind !== :periodic &&
                                 !(p.kind === :symmetry && p.motion === :slide) &&
                                 (p.motion in (:deform, :fixed, :slide) ||
                                  p.kind === :mixing_plane) && haskey(zone.patches, p.name)]
    if isempty(surf_patches)
        excluded = Set{String}(
            p.name
        for p in zc.patches
        if p.kind === :internal || (p.kind === :symmetry && p.motion === :slide)
        )
        surf_patches = sort!(String[k for k in keys(zone.patches) if !(k in excluded)])
        isempty(surf_patches) && (surf_patches = sort!(collect(keys(zone.patches))))
    end
    node_set = Set{Int}()
    tris_list = NTuple{3, Int}[]
    quads_list = NTuple{4, Int}[]
    has_free_ext = !isempty(free_ext_vol_set)
    for pname in surf_patches
        patch = zone.patches[pname]
        for f in 1:n_faces(patch)
            v = patch_face_vertices(patch, f)
            if has_free_ext && any(idx -> idx in free_ext_vol_set, v)
                continue
            end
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

"""
    _normalize_outer_boundary_areas!(areas, zone, zc, s2v, mov_local)

Rescale surface vertex area weights on detached fixed outer `:boundary` patches so their
combined area does not exceed the total area of the remaining (body) surface patches
(Luke et al., 2012, §4.1). Only patches with `kind === :boundary`, `motion === :fixed`,
and zero vertex overlap with any `motion === :deform` patch are classified as outer
boundaries, leaving inflow/outflow patches adjacent to deforming walls untouched (even
along pinned seam vertices). One-sided clamping (`a_outer > a_body > 0`) never inflates a
small detached boundary.
"""
function _normalize_outer_boundary_areas!(
        areas::Vector{Float64},
        zone::UnstructuredZone{Float64},
        zc::MeshZoneConfig,
        s2v::Vector{Int},
        mov_local::Vector{Int}
)::Nothing
    isempty(mov_local) && return nothing
    deform_vol_set = Set{Int}()
    for p in zc.patches
        if p.motion === :deform && haskey(zone.patches, p.name)
            union!(deform_vol_set, zone.patches[p.name].face_nodes)
        end
    end
    isempty(deform_vol_set) && return nothing
    outer_patches = Set{String}()
    outer_vol_set = Set{Int}()
    for p in zc.patches
        (p.kind === :boundary && p.motion === :fixed && haskey(zone.patches, p.name)) ||
            continue
        pnodes = zone.patches[p.name].face_nodes
        any(v -> v in deform_vol_set, pnodes) && continue
        push!(outer_patches, p.name)
        union!(outer_vol_set, pnodes)
    end
    isempty(outer_patches) && return nothing

    non_outer_vol_set = Set{Int}()
    for p in zc.patches
        haskey(zone.patches, p.name) || continue
        (p.kind === :internal || p.kind === :periodic ||
         (p.kind === :symmetry && p.motion === :slide)) && continue
        (p.name in outer_patches) && continue
        union!(non_outer_vol_set, zone.patches[p.name].face_nodes)
    end

    outer_mask = falses(length(s2v))
    a_outer = 0.0
    a_body = 0.0
    @inbounds for s in eachindex(s2v)
        vi = s2v[s]
        if (vi in outer_vol_set) && !(vi in non_outer_vol_set)
            outer_mask[s] = true
            a_outer += areas[s]
        else
            a_body += areas[s]
        end
    end
    if a_outer > a_body > 0.0
        scale = a_body / a_outer
        @inbounds for s in eachindex(s2v)
            outer_mask[s] && (areas[s] *= scale)
        end
    end
    return nothing
end

function _build_zone_stage(
        mc::MeshConfig, zc::MeshZoneConfig, zone::UnstructuredZone{Float64},
        iw_opts::IDWarpOptions{Float64}, extractor::AbstractRotationExtractor;
        free_ext_vol_set::Set{Int} = Set{Int}()
)
    sym_planes = _resolve_zone_symmetry_planes(zone, zc)
    s2v, v2s, x_surf0, tris, quads,
    mov_local = _extract_zone_idwarp_surface(
        zone, zc; free_ext_vol_set = free_ext_vol_set
    )
    n_s = size(x_surf0, 2)
    areas = zeros(Float64, n_s)
    normals = fill(SVector{3, Float64}(0.0, 0.0, 0.0), n_s)
    compute_surface_areas_and_normals!(areas, normals, x_surf0, tris, quads)
    _normalize_outer_boundary_areas!(areas, zone, zc, s2v, mov_local)
    mirror_planes = Tuple((sp.origin, sp.normal) for sp in sym_planes)
    conn = build_rotation_connectivity(x_surf0, tris, quads; mirror_planes = mirror_planes)
    sym = _build_zone_symmetry(mc, zc, sym_planes)
    topo = build_idwarp_topology(
        x_surf0, areas, s2v, n_nodes(zone); options = iw_opts, symmetry = sym
    )
    sym_surf_projs, sym_vol_projs = _build_zone_sym_projections(
        zone, zc, sym_planes, v2s, x_surf0
    )
    stage = ZoneDeformationStage(
        zone.coords, x_surf0, topo, conn, extractor,
        zero_active_state(topo), sym_vol_projs
    )
    return stage, s2v, v2s, mov_local, sym_surf_projs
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
    zone_anc_embs = Vector{Vector{Vector{Tuple{Int, FFDBlockEmbedding{3, Float64}}}}}(undef, n_z)
    zone_sym_surf_projs = Vector{
        Vector{Tuple{Vector{Int}, SVector{3, Float64}, Vector{Float64}}}
    }(undef, n_z)
    zone_embs_2d = Vector{Union{Nothing, FFDBlockEmbedding{2, Float64}}}(nothing, n_z)
    zone_2d_block_idx = fill(0, n_z)
    mov_locals = Vector{Vector{Int}}(undef, n_z)
    flowpath_plans = Vector{Union{Nothing, FlowpathPlan{Float64}}}(nothing, n_z)
    flowpath_states = Vector{Union{Nothing, FlowpathState{Float64}}}(nothing, n_z)
    zone_blade_surf_locals = [Int[] for _ in 1:n_z]

    for iz in 1:n_z
        zc = cfg.mesh.zones[iz]
        zone = mesh.zones[iz]
        free_ext_vset = _compute_free_exterior_vol_set(ffd_tree, cfg.ffd, zone, zc)
        stage, s2v, v2s, mov_local,
        sym_surf_projs = _build_zone_stage(
            cfg.mesh, zc, zone, iw_opts, extractor; free_ext_vol_set = free_ext_vset
        )
        stages[iz] = stage
        zone_s2v[iz] = s2v
        zone_v2s[iz] = v2s
        mov_locals[iz] = mov_local
        zone_sym_surf_projs[iz] = sym_surf_projs
        if ffd_tree !== nothing
            pt_e, par_e, anc_e = _build_zone_3d_embeddings(
                ffd_tree, stage.X_surf0, mov_local, cfg.ffd::FFDConfig, zone, s2v, zc
            )
            zone_pt_embs[iz] = pt_e
            zone_par_embs[iz] = par_e
            zone_anc_embs[iz] = anc_e
        else
            zone_pt_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_par_embs[iz] = Union{Nothing, FFDBlockEmbedding{3, Float64}}[]
            zone_anc_embs[iz] = Vector{Tuple{Int, FFDBlockEmbedding{3, Float64}}}[]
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
            blade_pset = Set{String}(blade_pnames)
            _, any_fe_pnames = _partition_zone_3d_free_exterior(cfg.ffd, zone, zc)
            if !isempty(intersect(blade_pset, any_fe_pnames)) ||
               any(v -> !haskey(v2s, v), blade_v)
                throw(
                    ConfigError(
                    "`bind.free_exterior` is not supported on turbomachinery flowpath blade patches."
                )
                )
            end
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
            ffd_tree, zone_pt_embs, zone_par_embs, zone_anc_embs, zone_sym_surf_projs,
            ffd_2d, zone_embs_2d,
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
            dvs_tup, scs_tup, nothing, zone_pt_embs, zone_par_embs, zone_anc_embs,
            zone_sym_surf_projs, ffd_2d, zone_embs_2d,
            cfg.mesh.coordinate_system, mov_locals, merid_parents_3d,
            child3d_par_embs_2d, has_2d_parent, zone_2d_block_idx, zone_3d_block_ids,
            flowpath_plans, flowpath_states, zone_blade_surf_locals, zone_s2v
        )
    else
        _SessionSurfMap(
            false, zeros(Float64, 3, 0), Int[], NTuple{3, Int}[],
            NTuple{3, Tuple{Int, Int}}[], dvs_tup, scs_tup, ffd_tree,
            zone_pt_embs, zone_par_embs, zone_anc_embs, zone_sym_surf_projs,
            ffd_2d, zone_embs_2d,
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
