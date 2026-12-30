function _compute_ffd_default_bounds(st::GUIState)
    cfg = st.config
    sess = st.session
    bmin = fill(Inf, 3)
    bmax = fill(-Inf, 3)
    for (iz, zc) in enumerate(cfg.mesh.zones)
        zone = sess.mesh.zones[iz]
        x0 = sess.pipeline.zones[iz].X_vol0
        for p in zc.patches
            p.motion === :deform || continue
            pname = haskey(zone.patches, p.name) ? p.name : source_patch_name(p)
            haskey(zone.patches, pname) || continue
            for vid in zone.patches[pname].face_nodes
                @inbounds for d in 1:3
                    val = x0[d, vid]
                    bmin[d] = min(bmin[d], val)
                    bmax[d] = max(bmax[d], val)
                end
            end
        end
    end
    if !all(isfinite, bmin)
        for sc in st.surfaces, k in axes(sc.verts0, 2)

            @inbounds for d in 1:3
                bmin[d] = min(bmin[d], sc.verts0[d, k])
                bmax[d] = max(bmax[d], sc.verts0[d, k])
            end
        end
    end
    for d in 1:3
        span = max(bmax[d] - bmin[d], 1.0e-3)
        bmin[d] -= 0.1 * span
        bmax[d] += 0.1 * span
    end
    return bmin, bmax
end

function _compute_2d_default_bounds(st::GUIState)
    cfg = st.config
    sess = st.session
    if cfg.mesh.coordinate_system isa CylindricalCoordSystem
        cs = cfg.mesh.coordinate_system
        zs = Float64[]
        rs = Float64[]
        for (iz, zc) in enumerate(cfg.mesh.zones)
            zone = sess.mesh.zones[iz]
            x0 = sess.pipeline.zones[iz].X_vol0
            for p in zc.patches
                p.motion === :deform || continue
                pname = haskey(zone.patches, p.name) ? p.name : source_patch_name(p)
                haskey(zone.patches, pname) || continue
                for vid in zone.patches[pname].face_nodes
                    pt = SVector{3, Float64}(x0[1, vid], x0[2, vid], x0[3, vid])
                    d = pt - cs.origin
                    z = dot(d, cs.axis)
                    r = norm(d - z * cs.axis)
                    push!(zs, z)
                    push!(rs, r)
                end
            end
        end
        if isempty(zs)
            for sc in st.surfaces, k in axes(sc.verts0, 2)

                pt = SVector{3, Float64}(sc.verts0[1, k], sc.verts0[2, k], sc.verts0[3, k])
                d = pt - cs.origin
                z = dot(d, cs.axis)
                r = norm(d - z * cs.axis)
                push!(zs, z)
                push!(rs, r)
            end
        end
        if !isempty(zs)
            z0, z1 = minimum(zs), maximum(zs)
            r0, r1 = minimum(rs), maximum(rs)
            dz = max(z1 - z0, 1.0e-3)
            dr = max(r1 - r0, 1.0e-3)
            return [z0 - 0.1 * dz, max(0.0, r0 - 0.1 * dr)],
            [z1 + 0.1 * dz, r1 + 0.1 * dr]
        end
    end
    bmin3, bmax3 = _compute_ffd_default_bounds(st)
    return [bmin3[1], bmin3[2]], [bmax3[1], bmax3[2]]
end

function _parse_cf(raw, dim::Int)::Vector{Tuple{Int, Int}}
    length(raw) == dim ||
        throw(ArgumentError("`clamped_faces` must have $dim entries, got $(length(raw))."))
    out = Vector{Tuple{Int, Int}}(undef, dim)
    for d in 1:dim
        pair = raw[d]
        length(pair) == 2 ||
            throw(ArgumentError("Each `clamped_faces` entry must have 2 integers."))
        out[d] = (Int(pair[1]), Int(pair[2]))
    end
    return out
end

function _init_cylindrical_sector_cp(
        cfg::DeformationConfig,
        surfaces::Vector{SurfaceZoneCache},
        ncp::Vector{Int},
        bind_zones::Vector{String},
        bind_patches::Vector{String};
        bmin_fb::Vector{Float64} = zeros(3),
        bmax_fb::Vector{Float64} = ones(3)
)
    isempty(surfaces) && return nothing
    cs = cfg.mesh.coordinate_system
    origin, axis = cs isa CylindricalCoordSystem ?
                   (SVector{3, Float64}(cs.origin), SVector{3, Float64}(cs.axis)) :
                   (SVector{3, Float64}(0.0, 0.0, 0.0), SVector{3, Float64}(0.0, 0.0, 1.0))
    e1, e2, e3 = MeshAmoeba.orthonormal_frame(axis)
    tz_set = Set{String}(bind_zones)
    tp_set = Set{String}(bind_patches)
    zs = Float64[]
    rs = Float64[]
    ts = Float64[]
    pts_x = Float64[]
    pts_y = Float64[]
    pts_z = Float64[]
    for (iz, zc) in enumerate(cfg.mesh.zones)
        iz <= length(surfaces) || continue
        (!isempty(tz_set) && !(zc.name in tz_set)) && continue
        sc = surfaces[iz]
        seen = falses(size(sc.verts0, 2))
        for pm in sc.patches
            pname = String(pm["name"])
            pkind = String(get(pm, "kind", ""))
            pmotion = String(get(pm, "motion", ""))
            pkind == "internal" && continue
            if !isempty(tp_set)
                ((pname in tp_set) || ("$(zc.name):$(pname)" in tp_set)) || continue
            elseif pmotion != "deform"
                continue
            end
            ts_i = Int(pm["tri_start"])
            tc_i = Int(pm["tri_count"])
            for f in (ts_i + 1):(ts_i + tc_i), k in 1:3

                vid = sc.tris[k, f]
                seen[vid] && continue
                seen[vid] = true
                px, py, pz = sc.verts0[1, vid], sc.verts0[2, vid], sc.verts0[3, vid]
                d = SVector{3, Float64}(px, py, pz) - origin
                z = dot(d, e3)
                c1 = dot(d, e1)
                c2 = dot(d, e2)
                push!(zs, z)
                push!(rs, hypot(c1, c2))
                push!(ts, atan(c2, c1))
                push!(pts_x, px)
                push!(pts_y, py)
                push!(pts_z, pz)
            end
        end
    end
    # Fallback to all non-internal surface vertices in matching zones.
    if isempty(zs)
        for (iz, zc) in enumerate(cfg.mesh.zones)
            iz <= length(surfaces) || continue
            (!isempty(tz_set) && !(zc.name in tz_set)) && continue
            sc = surfaces[iz]
            for vid in axes(sc.verts0, 2)
                px, py, pz = sc.verts0[1, vid], sc.verts0[2, vid], sc.verts0[3, vid]
                d = SVector{3, Float64}(px, py, pz) - origin
                z = dot(d, e3)
                c1 = dot(d, e1)
                c2 = dot(d, e2)
                push!(zs, z)
                push!(rs, hypot(c1, c2))
                push!(ts, atan(c2, c1))
                push!(pts_x, px)
                push!(pts_y, py)
                push!(pts_z, pz)
            end
        end
    end
    isempty(zs) && return nothing
    t_mean = atan(sum(sin.(ts)) / length(ts), sum(cos.(ts)) / length(ts))
    t_uw = Float64[t_mean + atan(sin(t - t_mean), cos(t - t_mean)) for t in ts]
    z0_raw, z1_raw = minimum(zs), maximum(zs)
    r0_raw, r1_raw = minimum(rs), maximum(rs)
    t0_raw, t1_raw = minimum(t_uw), maximum(t_uw)
    # Full-360° clouds cannot be represented as a single injective cylindrical sector.
    (r1_raw > 1.0e-5 && (t1_raw - t0_raw) < 1.8 * π) || return nothing
    dz = max(z1_raw - z0_raw, 1.0e-4)
    dr = max(r1_raw - r0_raw, 1.0e-4)
    dt = max(t1_raw - t0_raw, 1.0e-3)
    n_pts = length(pts_x)
    target_pts = Matrix{Float64}(undef, 3, n_pts)
    @inbounds for p in 1:n_pts
        target_pts[1, p] = pts_x[p]
        target_pts[2, p] = pts_y[p]
        target_pts[3, p] = pts_z[p]
    end
    ni, nj, nk = ncp[1], ncp[2], ncp[3]
    degs = (min(3, max(1, ni - 1)), min(3, max(1, nj - 1)), min(3, max(1, nk - 1)))
    knots = (
        MeshAmoeba.clamped_uniform_knots(ni, degs[1]),
        MeshAmoeba.clamped_uniform_knots(nj, degs[2]),
        MeshAmoeba.clamped_uniform_knots(nk, degs[3])
    )
    can_check = ni >= 2 && nj >= 2 && nk >= 2
    cp_best = nothing
    xmin_best = fill(Inf, 3)
    xmax_best = fill(-Inf, 3)
    # Try progressively wider padding so curved B-spline faces strictly enclose target vertices.
    for pad in (0.08, 0.12, 0.18)
        z0 = z0_raw - pad * dz
        z1 = z1_raw + pad * dz
        r0 = max(1.0e-4 * r1_raw, r0_raw - pad * dr)
        r1 = r1_raw + pad * dr
        t0 = t0_raw - pad * dt
        t1 = t1_raw + pad * dt
        if (t1 - t0) >= 1.8 * π
            cp_best === nothing || break
            half_cap = 0.89 * π
            t_mid = 0.5 * (t0_raw + t1_raw)
            t0 = t_mid - half_cap
            t1 = t_mid + half_cap
        end
        cp = Array{Float64, 4}(undef, 3, ni, nj, nk)
        x_min = fill(Inf, 3)
        x_max = fill(-Inf, 3)
        for k in 1:nk, j in 1:nj, i in 1:ni
            tz_f = (i - 1) / max(1, ni - 1)
            tr_f = (j - 1) / max(1, nj - 1)
            tt_f = (k - 1) / max(1, nk - 1)
            zv = z0 + tz_f * (z1 - z0)
            rv = r0 + tr_f * (r1 - r0)
            tv = t0 + tt_f * (t1 - t0)
            p = origin + zv * e3 + rv * (cos(tv) * e1 + sin(tv) * e2)
            for d in 1:3
                cp[d, i, j, k] = p[d]
                p[d] < x_min[d] && (x_min[d] = p[d])
                p[d] > x_max[d] && (x_max[d] = p[d])
            end
        end
        cp_best = cp
        xmin_best = x_min
        xmax_best = x_max
        if can_check
            tmp_blk = MeshAmoeba.BSplineFFD{3, Float64}(
                "tmp_cyl_sector", degs, knots, cp, ((0, 0), (0, 0), (0, 0))
            )
            sts = MeshAmoeba.classify_ffd_points(
                tmp_blk, target_pts; curved_boundary_tol = 0.0
            )[1]
            all(==(:inside), sts) && break
        else
            break
        end
    end
    cp_best === nothing && return nothing
    for d in 1:3
        if !(xmax_best[d] > xmin_best[d])
            xmin_best[d] = bmin_fb[d]
            xmax_best[d] = bmax_fb[d]
        end
    end
    return (cp_best, xmin_best, xmax_best)
end

function _compute_ffd_default_bounds_from_surfaces(
        cfg::DeformationConfig, surfaces::Vector{SurfaceZoneCache}
)
    bmin = fill(Inf, 3)
    bmax = fill(-Inf, 3)
    for (iz, zc) in enumerate(cfg.mesh.zones)
        iz <= length(surfaces) || continue
        sc = surfaces[iz]
        moving_names = Set{String}(p.name for p in zc.patches if p.motion === :deform)
        isempty(moving_names) && continue
        for pm in sc.patches
            String(get(pm, "name", "")) in moving_names || continue
            t0 = Int(get(pm, "tri_start", 0))
            tc = Int(get(pm, "tri_count", 0))
            @inbounds for ti in (t0 + 1):(t0 + tc)
                ti <= size(sc.tris, 2) || break
                for corner in 1:3
                    vi = sc.tris[corner, ti]
                    for d in 1:3
                        v = sc.verts0[d, vi]
                        bmin[d] = min(bmin[d], v)
                        bmax[d] = max(bmax[d], v)
                    end
                end
            end
        end
    end
    if !all(isfinite, bmin)
        for sc in surfaces, k in axes(sc.verts0, 2)

            @inbounds for d in 1:3
                bmin[d] = min(bmin[d], sc.verts0[d, k])
                bmax[d] = max(bmax[d], sc.verts0[d, k])
            end
        end
    end
    if !all(isfinite, bmin)
        return [0.0, 0.0, 0.0], [1.0, 1.0, 1.0]
    end
    for d in 1:3
        span = max(bmax[d] - bmin[d], 1.0e-3)
        bmin[d] -= 0.1 * span
        bmax[d] += 0.1 * span
    end
    return bmin, bmax
end

function _compute_2d_default_bounds_from_surfaces(
        cfg::DeformationConfig, surfaces::Vector{SurfaceZoneCache}
)
    if cfg.mesh.coordinate_system isa CylindricalCoordSystem
        cs = cfg.mesh.coordinate_system
        zmin, zmax = Inf, -Inf
        rmin, rmax = Inf, -Inf
        for (iz, zc) in enumerate(cfg.mesh.zones)
            iz <= length(surfaces) || continue
            sc = surfaces[iz]
            moving_names = Set{String}(p.name for p in zc.patches if p.motion === :deform)
            isempty(moving_names) && continue
            for pm in sc.patches
                String(get(pm, "name", "")) in moving_names || continue
                t0 = Int(get(pm, "tri_start", 0))
                tc = Int(get(pm, "tri_count", 0))
                @inbounds for ti in (t0 + 1):(t0 + tc)
                    ti <= size(sc.tris, 2) || break
                    for corner in 1:3
                        vi = sc.tris[corner, ti]
                        pt = SVector{3, Float64}(
                            sc.verts0[1, vi], sc.verts0[2, vi], sc.verts0[3, vi]
                        )
                        d = pt - cs.origin
                        z = dot(d, cs.axis)
                        r = norm(d - z * cs.axis)
                        zmin = min(zmin, z)
                        zmax = max(zmax, z)
                        rmin = min(rmin, r)
                        rmax = max(rmax, r)
                    end
                end
            end
        end
        if !isfinite(zmin)
            for sc in surfaces, k in axes(sc.verts0, 2)

                pt = SVector{3, Float64}(sc.verts0[1, k], sc.verts0[2, k], sc.verts0[3, k])
                d = pt - cs.origin
                z = dot(d, cs.axis)
                r = norm(d - z * cs.axis)
                zmin = min(zmin, z)
                zmax = max(zmax, z)
                rmin = min(rmin, r)
                rmax = max(rmax, r)
            end
        end
        if isfinite(zmin)
            dz = max(zmax - zmin, 1.0e-3)
            dr = max(rmax - rmin, 1.0e-3)
            return [zmin - 0.1 * dz, max(0.0, rmin - 0.1 * dr)],
            [zmax + 0.1 * dz, rmax + 0.1 * dr]
        end
    end
    bmin3, bmax3 = _compute_ffd_default_bounds_from_surfaces(cfg, surfaces)
    return [bmin3[1], bmin3[2]], [bmax3[1], bmax3[2]]
end

function _compute_ffd_target_bounds_from_surfaces(
        cfg::DeformationConfig,
        surfaces::Vector{SurfaceZoneCache},
        bind_zones::Vector{String},
        bind_patches::Vector{String};
        strict::Bool = false,
        pad_frac::Float64 = 0.05
)
    tz_set = Set{String}(bind_zones)
    tp_set = Set{String}(bind_patches)
    bmin = fill(Inf, 3)
    bmax = fill(-Inf, 3)
    for (iz, zc) in enumerate(cfg.mesh.zones)
        iz <= length(surfaces) || continue
        (!isempty(tz_set) && !(zc.name in tz_set)) && continue
        sc = surfaces[iz]
        for pm in sc.patches
            pname = String(get(pm, "name", ""))
            pkind = String(get(pm, "kind", ""))
            pmotion = String(get(pm, "motion", ""))
            pkind == "internal" && continue
            if !isempty(tp_set)
                ((pname in tp_set) || ("$(zc.name):$(pname)" in tp_set)) || continue
            elseif pmotion != "deform"
                continue
            end
            t0 = Int(get(pm, "tri_start", 0))
            tc = Int(get(pm, "tri_count", 0))
            @inbounds for ti in (t0 + 1):(t0 + tc)
                ti <= size(sc.tris, 2) || break
                for corner in 1:3
                    vi = sc.tris[corner, ti]
                    for d in 1:3
                        v = sc.verts0[d, vi]
                        bmin[d] = min(bmin[d], v)
                        bmax[d] = max(bmax[d], v)
                    end
                end
            end
        end
    end
    if !all(isfinite, bmin)
        if strict && (!isempty(tz_set) || !isempty(tp_set))
            throw(
                ArgumentError(
                "FFD target bind matched zero surface vertices (zones=$(bind_zones), patches=$(bind_patches))."
            )
            )
        end
        return _compute_ffd_default_bounds_from_surfaces(cfg, surfaces)
    end
    diag = sqrt(sum((bmax[d] - bmin[d])^2 for d in 1:3))
    min_span = 1.0e-6 * max(diag, 1.0)
    for d in 1:3
        raw_span = bmax[d] - bmin[d]
        span = max(raw_span, min_span)
        pad = pad_frac * span
        if raw_span < min_span
            mid = 0.5 * (bmin[d] + bmax[d])
            bmin[d] = mid - 0.5 * span - pad
            bmax[d] = mid + 0.5 * span + pad
        else
            bmin[d] -= pad
            bmax[d] += pad
        end
    end
    return bmin, bmax
end

function _build_new_ffd_block_from_payload(
        cfg::DeformationConfig,
        surfaces::Vector{SurfaceZoneCache},
        body
)
    kind = Symbol(lowercase(strip(String(get(body, "kind", "box")))))
    kind in (:box, :control_points, :meridional_2d) ||
        throw(ArgumentError("Unsupported FFD block kind `:$kind`."))
    dim = kind === :meridional_2d ? 2 : Int(get(body, "dim", 3))
    dim in (2, 3) || throw(ArgumentError("FFD block `dim` must be 2 or 3."))
    existing = cfg.ffd === nothing ? String[] : [b.name for b in cfg.ffd.blocks]
    bname = _opt_name(body, "ffd", existing)
    any(==(bname), existing) &&
        throw(ArgumentError("Duplicate FFD block name `$bname`."))
    ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] : fill(2, dim)
    (length(ncp_raw) == dim && all(>=(2), ncp_raw)) ||
        throw(ArgumentError("`n_cp` must have $dim entries all >= 2."))
    degs = haskey(body, "degrees") ? Int[Int(x) for x in body["degrees"]] :
           Int[min(n - 1, 3) for n in ncp_raw]
    length(degs) == dim ||
        throw(ArgumentError("`degrees` must have $dim entries."))
    cf = haskey(body, "clamped_faces") ? _parse_cf(body["clamped_faces"], dim) :
         fill((0, 0), dim)

    # Parse bind BEFORE computing default bounds so new 3D blocks fit their actual target.
    bind = _parse_ffd_bind_payload(body, cfg, dim)
    tz = bind.kind === :zones ? bind.targets : String[]
    tp = bind.kind === :patches ? bind.targets : String[]

    has_explicit_box = haskey(body, "bmin") && haskey(body, "bmax")
    bmin, bmax = if has_explicit_box
        (Float64[Float64(x) for x in body["bmin"]],
            Float64[Float64(x) for x in body["bmax"]])
    elseif dim == 3
        if bind.kind === :container
            _compute_ffd_target_bounds_from_surfaces(
                cfg, surfaces, String[], String[]; strict = false, pad_frac = 0.12
            )
        else
            _compute_ffd_target_bounds_from_surfaces(
                cfg, surfaces, tz, tp; strict = true, pad_frac = 0.05
            )
        end
    else
        _compute_2d_default_bounds_from_surfaces(cfg, surfaces)
    end
    (length(bmin) == dim && length(bmax) == dim &&
     all(isfinite, bmin) && all(isfinite, bmax) &&
     all(d -> bmin[d] < bmax[d], 1:dim)) ||
        throw(ArgumentError("Invalid `bmin`/`bmax` bounds for dim=$dim block."))
    parent_name = String(strip(String(get(body, "parent", ""))))
    if dim == 2 && !isempty(parent_name)
        throw(
            ArgumentError("2D meridional FFD block `$bname` must be a root block and cannot specify a parent (`$parent_name`).")
        )
    end
    mode = Symbol(lowercase(strip(String(get(body, "nesting_mode",
        isempty(parent_name) ? "root" : "param_space")))))
    mode in (:root, :param_space, :physical_additive, :rigid_translate) ||
        throw(ArgumentError("Invalid `nesting_mode` `:$mode`."))
    cp_arr = if kind === :control_points
        tmp_blk = FFDBlockConfig(
            bname, :box, dim, bmin, bmax, ncp_raw, degs, cf, nothing,
            FFDBlockBind(dim == 2 ? :zones : :container, dim == 2 ? String["__tmp__"] :
                                                         String[])
        )
        flat = _block_base_cp_flat(tmp_blk)
        reshape(copy(flat), dim, ncp_raw...)
    else
        nothing
    end
    has_2d_parent = !isempty(parent_name) && cfg.ffd !== nothing &&
                    any(b -> b.name == parent_name && b.dim == 2, cfg.ffd.blocks)
    if dim == 3 && !haskey(body, "control_points") &&
       (!has_explicit_box || has_2d_parent) &&
       (cfg.mesh.coordinate_system isa CylindricalCoordSystem || has_2d_parent)
        cyl_cp = _init_cylindrical_sector_cp(
            cfg, surfaces, ncp_raw, tz, tp; bmin_fb = bmin, bmax_fb = bmax
        )
        if cyl_cp !== nothing
            kind = :control_points
            cp_arr = cyl_cp[1]
            bmin, bmax = cyl_cp[2], cyl_cp[3]
        end
    end
    new_blk = FFDBlockConfig(
        bname, kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, bind
    )
    return new_blk, NestedCouplingConfig(bname, parent_name, mode)
end

function _format_ffd_overflow_faces(faces::Vector{Tuple{Int, Int}})::Vector{String}
    labels = Dict(
        (1, 1) => "-i", (1, 2) => "+i",
        (2, 1) => "-j", (2, 2) => "+j",
        (3, 1) => "-k", (3, 2) => "+k"
    )
    return String[get(labels, f, string(f)) for f in faces]
end

"""
    compute_ffd_coverage(st::GUIState, block_index::Int; node_id = "") -> Dict{String, Any}

Classify baseline surface vertices bound to 3D FFD block `block_index` using the exact
core `MeshAmoeba.classify_ffd_points` routine. Per-vertex status codes are:
`0 = unrelated`, `1 = inside`, `2 = outside_clamped_cut`, `3 = outside_invalid`.
"""
function compute_ffd_coverage(
        st::GUIState, block_index::Int; node_id::AbstractString = ""
)::Dict{String, Any}
    return lock(st.lock) do
        cfg = st.config
        surfs = st.surfaces
        if !isempty(node_id)
            sync_node_records!(st)
            if haskey(st.node_records, node_id)
                nr = st.node_records[node_id]
                nr.stage_config !== nothing && (cfg = nr.stage_config)
                !isempty(nr.stage_surfaces) && (surfs = nr.stage_surfaces)
            end
        end
        (cfg === nothing || cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD blocks configured."))
        (1 <= block_index <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($block_index) out of range."))
        bcfg = cfg.ffd.blocks[block_index]
        bcfg.dim == 3 ||
            throw(ArgumentError("FFD coverage is only supported for 3D blocks."))
        blk = MeshAmoeba._build_ffd_block(bcfg)
        n_inside = 0
        n_clamped = 0
        n_invalid = 0
        is_affine_all = true
        ovf_set = Set{Tuple{Int, Int}}()
        zones_out = Dict{String, Any}[]

        for (iz, zc) in enumerate(cfg.mesh.zones)
            iz <= length(surfs) || continue
            sc = surfs[iz]
            nv = size(sc.verts0, 2)
            vstatus = zeros(Int, nv)
            if bcfg.bind.kind === :patches
                tp_set = Set{String}(bcfg.bind.targets)
                fe_specs = bcfg.bind.free_exterior
                free_ext_pnames = Set{String}(
                    p.name
                for p in zc.patches
                if p.motion === :deform &&
                    ((p.name in fe_specs) || ("$(zc.name):$(p.name)" in fe_specs))
                )
                bound_mask = falses(nv)
                strict_mask = falses(nv)
                for pm in sc.patches
                    pname = String(get(pm, "name", ""))
                    pkind = String(get(pm, "kind", ""))
                    pkind == "internal" && continue
                    ((pname in tp_set) || ("$(zc.name):$(pname)" in tp_set)) || continue
                    is_strict = !(pname in free_ext_pnames)
                    t0 = Int(get(pm, "tri_start", 0))
                    tc = Int(get(pm, "tri_count", 0))
                    @inbounds for ti in (t0 + 1):(t0 + tc)
                        ti <= size(sc.tris, 2) || break
                        for corner in 1:3
                            vi = sc.tris[corner, ti]
                            if 1 <= vi <= nv
                                bound_mask[vi] = true
                                is_strict && (strict_mask[vi] = true)
                            end
                        end
                    end
                end
                idxs = findall(bound_mask)
                if !isempty(idxs)
                    pts = sc.verts0[:, idxs]
                    has_strict_vert = any(vi -> strict_mask[vi], idxs)
                    c_tol = has_strict_vert ? 0.01 : 0.0
                    sts, _, res_vec, ovf, is_aff = classify_ffd_points(
                        blk, pts; curved_boundary_tol = c_tol
                    )
                    res_tol = max(1.0e-6 * MeshAmoeba._ffd_cp_bbox_diag(blk), 1.0e-9)
                    is_affine_all &= is_aff
                    strict_invalid_vis = Int[]
                    has_free_ext_vert = false
                    for (k, vi) in enumerate(idxs)
                        s = sts[k]
                        is_st = strict_mask[vi]
                        !is_st && (has_free_ext_vert = true)
                        if s === :inside && (is_st || res_vec[k] <= res_tol)
                            vstatus[vi] = 1
                            n_inside += 1
                        elseif s === :outside_clamped_cut
                            vstatus[vi] = 2
                            n_clamped += 1
                        elseif !is_st
                            # Free-exterior patch vertices outside the strict block interior follow IDWarp.
                            vstatus[vi] = 2
                            n_clamped += 1
                        else
                            vstatus[vi] = 3
                            n_invalid += 1
                            push!(strict_invalid_vis, vi)
                        end
                    end
                    if !isempty(strict_invalid_vis)
                        if !has_free_ext_vert
                            union!(ovf_set, ovf)
                        else
                            _, _, _, strict_ovf, _ = classify_ffd_points(
                                blk, sc.verts0[:, strict_invalid_vis]
                            )
                            union!(ovf_set, strict_ovf)
                        end
                    end
                end
            end
            push!(zones_out, Dict{String, Any}("zone_index" => iz, "vertex_status" =>
                vstatus))
        end

        return Dict{String, Any}(
            "ok" => true,
            "block_name" => bcfg.name,
            "is_affine" => is_affine_all,
            "counts" => Dict{String, Any}(
                "inside" => n_inside,
                "outside_clamped" => n_clamped,
                "outside_invalid" => n_invalid
            ),
            "overflow_faces" => _format_ffd_overflow_faces(sort!(collect(ovf_set))),
            "zones" => zones_out
        )
    end
end

function _default_ffd_bind(cfg::DeformationConfig, dim::Int)::FFDBlockBind
    if dim == 2
        return FFDBlockBind(:zones, String[z.name for z in cfg.mesh.zones])
    end
    multi = length(cfg.mesh.zones) > 1
    ps = String[]
    for z in cfg.mesh.zones, p in z.patches

        p.motion === :deform && push!(ps, multi ? "$(z.name):$(p.name)" : p.name)
    end
    return isempty(ps) ? FFDBlockBind(:container, String[]) : FFDBlockBind(:patches, ps)
end

function _parse_ffd_bind_payload(
        body, cfg::DeformationConfig, dim::Int;
        fallback::Union{Nothing, FFDBlockBind} = nothing
)::FFDBlockBind
    if haskey(body, "bind") && body["bind"] !== nothing
        bd = body["bind"]
        bd isa AbstractDict || throw(ArgumentError("`bind` must be a mapping."))
        if haskey(bd, "kind")
            bk = Symbol(lowercase(strip(String(bd["kind"]))))
            bk in (:zones, :patches, :container) ||
                throw(ArgumentError("Invalid `bind.kind`: `:$bk`."))
            if bk === :container
                dim == 3 ||
                    throw(ArgumentError("`bind.container` is only valid for 3D FFD blocks."))
                return FFDBlockBind(:container, String[])
            end
            raw_t = get(bd, "targets", Any[])
            ts = String[strip(String(x)) for x in raw_t if !isempty(strip(String(x)))]
            isempty(ts) &&
                throw(ArgumentError("`bind.targets` must not be empty for `:$bk`."))
            bk === :zones && dim != 2 &&
                throw(ArgumentError("`bind.zones` is only valid for 2D FFD blocks."))
            bk === :patches && dim != 3 &&
                throw(ArgumentError("`bind.patches` is only valid for 3D FFD blocks."))
            ts_u = unique(ts)
            raw_fe = get(bd, "free_exterior", Any[])
            fe_u = if bk === :patches && raw_fe !== nothing
                raw_fe isa AbstractVector ||
                    throw(ArgumentError("`bind.free_exterior` must be a list of patch names."))
                fe_tmp = unique(String[strip(String(x))
                                       for x in raw_fe if !isempty(strip(String(x)))])
                ts_set = Set{String}(ts_u)
                for s in fe_tmp
                    s in ts_set || throw(
                        ArgumentError(
                        "`bind.free_exterior` entry `$s` must also appear in `bind.patches`."
                    )
                    )
                end
                fe_tmp
            else
                String[]
            end
            return FFDBlockBind(bk, ts_u, fe_u)
        end
        raw_d = Dict{String, Any}(String(k) => v for (k, v) in pairs(bd))
        return MeshAmoeba._parse_ffd_bind(raw_d, dim, String(get(body, "name", "ffd")), "body")
    end
    fallback !== nothing && return fallback
    return _default_ffd_bind(cfg, dim)
end

function _build_reinit_block(
        cfg::DeformationConfig,
        surfaces::Vector{SurfaceZoneCache},
        blk::FFDBlockConfig,
        body,
        old_cpl::NestedCouplingConfig
)
    dim = blk.dim
    ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] : copy(blk.n_cp)
    (length(ncp_raw) == dim && all(>=(2), ncp_raw)) ||
        throw(ArgumentError("`n_cp` must have $dim entries all >= 2."))
    degs = haskey(body, "degrees") ? Int[Int(x) for x in body["degrees"]] :
           Int[min(n - 1, 3) for n in ncp_raw]
    length(degs) == dim || throw(ArgumentError("`degrees` must have $dim entries."))
    cf = haskey(body, "clamped_faces") ? _parse_cf(body["clamped_faces"], dim) :
         copy(blk.clamped_faces)
    bind = _parse_ffd_bind_payload(body, cfg, dim; fallback = blk.bind)
    tz = bind.kind === :zones ? bind.targets : String[]
    tp = bind.kind === :patches ? bind.targets : String[]
    parent_in = haskey(body, "parent") ? String(strip(String(body["parent"]))) :
                old_cpl.parent_name
    mode_in = haskey(body, "nesting_mode") ?
              Symbol(lowercase(strip(String(body["nesting_mode"])))) :
              (isempty(parent_in) ? :root : old_cpl.mode)
    mode_in in (:root, :param_space, :physical_additive, :rigid_translate) ||
        throw(ArgumentError("Invalid `nesting_mode` `:$mode_in`."))
    has_2d_parent = !isempty(parent_in) && cfg.ffd !== nothing &&
                    any(b -> b.name == parent_in && b.dim == 2, cfg.ffd.blocks)
    if dim == 3
        bmin, bmax = _compute_ffd_target_bounds_from_surfaces(cfg, surfaces, tz, tp)
        if !(mode_in in (:physical_additive, :rigid_translate)) &&
           (has_2d_parent || cfg.mesh.coordinate_system isa CylindricalCoordSystem)
            cyl_cp = _init_cylindrical_sector_cp(
                cfg, surfaces, ncp_raw, tz, tp; bmin_fb = bmin, bmax_fb = bmax
            )
            if cyl_cp !== nothing
                new_blk = FFDBlockConfig(
                    blk.name, :control_points, 3, cyl_cp[2], cyl_cp[3],
                    ncp_raw, degs, cf, cyl_cp[1], bind
                )
                return new_blk, NestedCouplingConfig(blk.name, parent_in, mode_in)
            end
        end
        new_blk = FFDBlockConfig(
            blk.name, :box, 3, bmin, bmax, ncp_raw, degs, cf, nothing, bind
        )
        return new_blk, NestedCouplingConfig(blk.name, parent_in, mode_in)
    else
        bmin, bmax = _compute_2d_default_bounds_from_surfaces(cfg, surfaces)
        new_blk = FFDBlockConfig(
            blk.name, :meridional_2d, 2, bmin, bmax, ncp_raw, degs, cf, nothing, bind
        )
        return new_blk, NestedCouplingConfig(blk.name, parent_in, mode_in)
    end
end

"""
    _mutate_ffd_config(cfg, surfaces, body, action) -> Union{Nothing, FFDConfig}

Apply an FFD authoring mutation purely in memory using cached stage `surfaces`, avoiding
CGNS disk reads and full `DeformationSession` / k-d tree rebuilds on every drag commit.
"""
function _insert_ffd_layer_block(
        blk::FFDBlockConfig, axis::Int, span_index::Int, t::Float64
)::FFDBlockConfig
    dim = blk.dim
    (1 <= axis <= dim) ||
        throw(ArgumentError("`axis` ($axis) out of range 1:$dim."))
    (0.0 < t < 1.0) || throw(ArgumentError("`t` must lie strictly inside (0, 1)."))
    ncp = copy(blk.n_cp)
    degs = copy(blk.degrees)
    cf = copy(blk.clamped_faces)
    flat0 = copy(_block_base_cp_flat(blk))
    n_ax = ncp[axis]
    (1 <= span_index <= n_ax - 1) ||
        throw(ArgumentError("`span_index` ($span_index) outside 1:$(n_ax - 1)."))
    new_n = n_ax + 1
    new_ncp = copy(ncp)
    new_ncp[axis] = new_n
    old_arr = reshape(flat0, dim, ncp...)
    new_arr = Array{Float64}(undef, dim, new_ncp...)
    s1 = 1.0 - t
    if dim == 2
        if axis == 1
            for j in 1:ncp[2]
                for i in 1:span_index
                    new_arr[:, i, j] .= old_arr[:, i, j]
                end
                new_arr[:, span_index + 1, j] .= s1 .* old_arr[:, span_index, j] .+
                                                 t .* old_arr[:, span_index + 1, j]
                for i in (span_index + 1):n_ax
                    new_arr[:, i + 1, j] .= old_arr[:, i, j]
                end
            end
        else
            for i in 1:ncp[1]
                for j in 1:span_index
                    new_arr[:, i, j] .= old_arr[:, i, j]
                end
                new_arr[:, i, span_index + 1] .= s1 .* old_arr[:, i, span_index] .+
                                                 t .* old_arr[:, i, span_index + 1]
                for j in (span_index + 1):n_ax
                    new_arr[:, i, j + 1] .= old_arr[:, i, j]
                end
            end
        end
    else
        if axis == 1
            for k in 1:ncp[3], j in 1:ncp[2]

                for i in 1:span_index
                    new_arr[:, i, j, k] .= old_arr[:, i, j, k]
                end
                new_arr[:, span_index + 1, j, k] .= s1 .* old_arr[:, span_index, j, k] .+
                                                    t .* old_arr[:, span_index + 1, j, k]
                for i in (span_index + 1):n_ax
                    new_arr[:, i + 1, j, k] .= old_arr[:, i, j, k]
                end
            end
        elseif axis == 2
            for k in 1:ncp[3], i in 1:ncp[1]

                for j in 1:span_index
                    new_arr[:, i, j, k] .= old_arr[:, i, j, k]
                end
                new_arr[:, i, span_index + 1, k] .= s1 .* old_arr[:, i, span_index, k] .+
                                                    t .* old_arr[:, i, span_index + 1, k]
                for j in (span_index + 1):n_ax
                    new_arr[:, i, j + 1, k] .= old_arr[:, i, j, k]
                end
            end
        else
            for j in 1:ncp[2], i in 1:ncp[1]

                for k in 1:span_index
                    new_arr[:, i, j, k] .= old_arr[:, i, j, k]
                end
                new_arr[:, i, j, span_index + 1] .= s1 .* old_arr[:, i, j, span_index] .+
                                                    t .* old_arr[:, i, j, span_index + 1]
                for k in (span_index + 1):n_ax
                    new_arr[:, i, j, k + 1] .= old_arr[:, i, j, k]
                end
            end
        end
    end
    flat_n = reshape(new_arr, dim, prod(new_ncp))
    nbmin = Float64[minimum(@view flat_n[d, :]) for d in 1:dim]
    nbmax = Float64[maximum(@view flat_n[d, :]) for d in 1:dim]
    return FFDBlockConfig(
        blk.name, :control_points, dim, nbmin, nbmax, new_ncp, degs, cf, new_arr,
        blk.bind
    )
end

function _delete_ffd_layer_block(
        blk::FFDBlockConfig, axis::Int, layer_index::Int
)::FFDBlockConfig
    dim = blk.dim
    (1 <= axis <= dim) ||
        throw(ArgumentError("`axis` ($axis) out of range 1:$dim."))
    ncp = copy(blk.n_cp)
    degs = copy(blk.degrees)
    cf = copy(blk.clamped_faces)
    flat0 = copy(_block_base_cp_flat(blk))
    n_ax = ncp[axis]
    n_ax >= 3 || throw(
        ArgumentError("Cannot delete layer on axis $axis: requires at least 3 control points (got $n_ax).")
    )
    (1 <= layer_index <= n_ax) ||
        throw(ArgumentError("`layer_index` ($layer_index) outside 1:$n_ax."))
    new_n = n_ax - 1
    new_ncp = copy(ncp)
    new_ncp[axis] = new_n
    degs[axis] = min(degs[axis], new_n - 1)
    c0, c1 = cf[axis]
    c0 = min(c0, new_n - 1)
    c1 = min(c1, new_n - 1 - c0)
    cf[axis] = (c0, c1)
    old_arr = reshape(flat0, dim, ncp...)
    new_arr = Array{Float64}(undef, dim, new_ncp...)
    if dim == 2
        if axis == 1
            for j in 1:ncp[2]
                oi = 1
                for i in 1:n_ax
                    i == layer_index && continue
                    new_arr[:, oi, j] .= old_arr[:, i, j]
                    oi += 1
                end
            end
        else
            for i in 1:ncp[1]
                oj = 1
                for j in 1:n_ax
                    j == layer_index && continue
                    new_arr[:, i, oj] .= old_arr[:, i, j]
                    oj += 1
                end
            end
        end
    else
        if axis == 1
            for k in 1:ncp[3], j in 1:ncp[2]

                oi = 1
                for i in 1:n_ax
                    i == layer_index && continue
                    new_arr[:, oi, j, k] .= old_arr[:, i, j, k]
                    oi += 1
                end
            end
        elseif axis == 2
            for k in 1:ncp[3], i in 1:ncp[1]

                oj = 1
                for j in 1:n_ax
                    j == layer_index && continue
                    new_arr[:, i, oj, k] .= old_arr[:, i, j, k]
                    oj += 1
                end
            end
        else
            for j in 1:ncp[2], i in 1:ncp[1]

                ok = 1
                for k in 1:n_ax
                    k == layer_index && continue
                    new_arr[:, i, j, ok] .= old_arr[:, i, j, k]
                    ok += 1
                end
            end
        end
    end
    flat_n = reshape(new_arr, dim, prod(new_ncp))
    nbmin = Float64[minimum(@view flat_n[d, :]) for d in 1:dim]
    nbmax = Float64[maximum(@view flat_n[d, :]) for d in 1:dim]
    return FFDBlockConfig(
        blk.name, :control_points, dim, nbmin, nbmax, new_ncp, degs, cf, new_arr,
        blk.bind
    )
end

function _mutate_ffd_config(
        cfg::DeformationConfig,
        surfaces::Vector{SurfaceZoneCache},
        body,
        action::String
)::Union{Nothing, FFDConfig}
    if action == "create_default" || action == "update"
        ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] : [2, 2, 2]
        (length(ncp_raw) == 3 && all(>=(2), ncp_raw)) ||
            throw(ArgumentError("`n_cp` must have 3 entries all >= 2."))
        degs = Int[min(n - 1, 3) for n in ncp_raw]
        bmin, bmax = _compute_ffd_default_bounds_from_surfaces(cfg, surfaces)
        existing = cfg.ffd === nothing ? String[] : [b.name for b in cfg.ffd.blocks]
        bname = _opt_name(body, "ffd", existing)
        blk = FFDBlockConfig(
            bname, :box, 3, bmin, bmax, ncp_raw, degs, [(0, 0), (0, 0), (0, 0)], nothing,
            _default_ffd_bind(cfg, 3)
        )
        ffd_cfg = FFDConfig([blk], [NestedCouplingConfig(bname, "", :root)])
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "create_block"
        new_blk, new_cpl = _build_new_ffd_block_from_payload(cfg, surfaces, body)
        blks = cfg.ffd === nothing ? FFDBlockConfig[] : copy(cfg.ffd.blocks)
        cpls = cfg.ffd === nothing ? NestedCouplingConfig[] : copy(cfg.ffd.couplings)
        push!(blks, new_blk)
        push!(cpls, new_cpl)
        ffd_cfg = FFDConfig(blks, cpls)
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "update_box" || action == "update_block"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to update."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        blks = copy(cfg.ffd.blocks)
        cpls = copy(cfg.ffd.couplings)
        blk = blks[bidx]
        dim = blk.dim
        old_name = blk.name
        new_name = _opt_name(body, "ffd", String[b.name
                                                 for (i, b) in enumerate(blks)
                                                 if i != bidx])
        if !haskey(body, "name") || isempty(strip(string(body["name"])))
            new_name = old_name
        end
        (new_name != old_name && any(b -> b.name == new_name, blks)) &&
            throw(ArgumentError("Duplicate FFD block name `$new_name`."))
        bmin = haskey(body, "bmin") ? Float64[Float64(x) for x in body["bmin"]] :
               copy(blk.bmin)
        bmax = haskey(body, "bmax") ? Float64[Float64(x) for x in body["bmax"]] :
               copy(blk.bmax)
        (length(bmin) == dim && length(bmax) == dim &&
         all(isfinite, bmin) && all(isfinite, bmax) &&
         all(d -> bmin[d] < bmax[d], 1:dim)) ||
            throw(ArgumentError("Invalid `bmin`/`bmax` bounds for block `$old_name`."))
        ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] :
                  copy(blk.n_cp)
        (length(ncp_raw) == dim && all(>=(2), ncp_raw)) ||
            throw(ArgumentError("`n_cp` must have $dim entries all >= 2."))
        degs = haskey(body, "degrees") ? Int[Int(x) for x in body["degrees"]] :
               Int[min(n - 1, 3) for n in ncp_raw]
        length(degs) == dim ||
            throw(ArgumentError("`degrees` must have $dim entries."))
        cf = haskey(body, "clamped_faces") ? _parse_cf(body["clamped_faces"], dim) :
             copy(blk.clamped_faces)
        same_ncp = ncp_raw == blk.n_cp
        reset_box = Bool(get(body, "reset_box", action == "update_box"))
        reset_to_parametric = reset_box || (blk.kind === :control_points && !same_ncp)
        new_kind = reset_to_parametric ? (dim == 2 ? :meridional_2d : :box) : blk.kind
        cp_arr = reset_to_parametric ? nothing : blk.control_points
        bind = _parse_ffd_bind_payload(body, cfg, dim; fallback = blk.bind)
        blks[bidx] = FFDBlockConfig(
            new_name, new_kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, bind
        )
        c_idx = findfirst(c -> c.block_name == old_name, cpls)
        old_cpl = c_idx === nothing ? NestedCouplingConfig(old_name, "", :root) :
                  cpls[c_idx]
        parent_in = haskey(body, "parent") ? String(strip(String(body["parent"]))) :
                    old_cpl.parent_name
        if dim == 2 && !isempty(parent_in)
            throw(
                ArgumentError("2D meridional FFD block `$new_name` must be a root block and cannot specify a parent (`$parent_in`).")
            )
        end
        mode_in = haskey(body, "nesting_mode") ?
                  Symbol(lowercase(strip(String(body["nesting_mode"])))) :
                  old_cpl.mode
        updated_cpl = NestedCouplingConfig(new_name, parent_in, mode_in)
        if c_idx === nothing
            push!(cpls, updated_cpl)
        else
            cpls[c_idx] = updated_cpl
        end
        if new_name != old_name
            for i in eachindex(cpls)
                cpls[i].parent_name == old_name &&
                    (cpls[i] = NestedCouplingConfig(
                        cpls[i].block_name, new_name, cpls[i].mode
                    ))
            end
        end
        ffd_cfg = FFDConfig(blks, cpls)
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            same_ncp ? cfg.design_variables : DesignVarConfig[],
            same_ncp ? cfg.surface_constraints : SurfaceConstraintConfig[],
            cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "insert_layer"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to edit."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        blks = copy(cfg.ffd.blocks)
        axis = Int(get(body, "axis", 1))
        span_idx = Int(get(body, "span_index", 1))
        t_val = Float64(get(body, "t", 0.5))
        blks[bidx] = _insert_ffd_layer_block(blks[bidx], axis, span_idx, t_val)
        return FFDConfig(blks, copy(cfg.ffd.couplings))
    elseif action == "delete_layer"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to edit."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        blks = copy(cfg.ffd.blocks)
        axis = Int(get(body, "axis", 1))
        layer_idx = Int(get(body, "layer_index", 2))
        blks[bidx] = _delete_ffd_layer_block(blks[bidx], axis, layer_idx)
        return FFDConfig(blks, copy(cfg.ffd.couplings))
    elseif action == "set_baseline_cp"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to edit."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        blks = copy(cfg.ffd.blocks)
        blk = blks[bidx]
        dim = blk.dim
        cp_index = Int(body["cp_index"])
        pos = Float64[Float64(x) for x in body["position"]]
        (length(pos) == dim && all(isfinite, pos)) ||
            throw(ArgumentError("`position` must have $dim finite entries."))
        flat0 = copy(_block_base_cp_flat(blk))
        n_cp = size(flat0, 2)
        (1 <= cp_index <= n_cp) ||
            throw(ArgumentError("`cp_index` ($cp_index) outside 1:$n_cp."))
        @inbounds for d in 1:dim
            flat0[d, cp_index] = pos[d]
        end
        new_bmin = Float64[minimum(@view flat0[d, :]) for d in 1:dim]
        new_bmax = Float64[maximum(@view flat0[d, :]) for d in 1:dim]
        cp_arr = reshape(flat0, dim, blk.n_cp...)
        blks[bidx] = FFDBlockConfig(
            blk.name, :control_points, dim, new_bmin, new_bmax,
            copy(blk.n_cp), copy(blk.degrees), copy(blk.clamped_faces), cp_arr,
            blk.bind
        )
        ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings))
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "reinit_block"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to re-initialize."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        blks = copy(cfg.ffd.blocks)
        cpls = copy(cfg.ffd.couplings)
        blk = blks[bidx]
        c_idx = findfirst(c -> c.block_name == blk.name, cpls)
        old_cpl = c_idx === nothing ? NestedCouplingConfig(blk.name, "", :root) :
                  cpls[c_idx]
        new_blk, updated_cpl = _build_reinit_block(cfg, surfaces, blk, body, old_cpl)
        same_ncp = new_blk.n_cp == blk.n_cp
        blks[bidx] = new_blk
        c_idx === nothing ? push!(cpls, updated_cpl) : (cpls[c_idx] = updated_cpl)
        ffd_cfg = FFDConfig(blks, cpls)
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            same_ncp ? cfg.design_variables : DesignVarConfig[],
            same_ncp ? cfg.surface_constraints : SurfaceConstraintConfig[],
            cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "set_baseline_cps"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to edit."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        updates = get(body, "updates", Any[])
        isempty(updates) && throw(ArgumentError("`updates` must be non-empty."))
        blks = copy(cfg.ffd.blocks)
        blk = blks[bidx]
        dim = blk.dim
        flat0 = copy(_block_base_cp_flat(blk))
        n_cp = size(flat0, 2)
        for u in updates
            u isa AbstractDict ||
                throw(ArgumentError("Each update entry must be a mapping."))
            cp_index = Int(u["cp_index"])
            (1 <= cp_index <= n_cp) ||
                throw(ArgumentError("`cp_index` ($cp_index) outside 1:$n_cp."))
            pos = Float64[Float64(x) for x in u["position"]]
            (length(pos) == dim && all(isfinite, pos)) ||
                throw(ArgumentError("`position` must have $dim finite entries."))
            @inbounds for d in 1:dim
                flat0[d, cp_index] = pos[d]
            end
        end
        new_bmin = Float64[minimum(@view flat0[d, :]) for d in 1:dim]
        new_bmax = Float64[maximum(@view flat0[d, :]) for d in 1:dim]
        cp_arr = reshape(flat0, dim, blk.n_cp...)
        blks[bidx] = FFDBlockConfig(
            blk.name, :control_points, dim, new_bmin, new_bmax,
            copy(blk.n_cp), copy(blk.degrees), copy(blk.clamped_faces), cp_arr,
            blk.bind
        )
        ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings))
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "delete_block"
        (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
            throw(ArgumentError("No active FFD block to delete."))
        bidx = Int(get(body, "block_index", 1))
        (1 <= bidx <= length(cfg.ffd.blocks)) ||
            throw(ArgumentError("`block_index` ($bidx) out of range."))
        cascade = Bool(get(body, "cascade", false))
        bname = cfg.ffd.blocks[bidx].name
        children = [c.block_name for c in cfg.ffd.couplings if c.parent_name == bname]
        if !isempty(children) && !cascade
            throw(ArgumentError("Cannot delete parent block `$bname` while children exist: $(children)."))
        end
        to_remove = Set{String}([bname])
        if cascade
            queue = copy(children)
            while !isempty(queue)
                cname = popfirst!(queue)
                if !(cname in to_remove)
                    push!(to_remove, cname)
                    for c in cfg.ffd.couplings
                        c.parent_name == cname && !(c.block_name in to_remove) &&
                            push!(queue, c.block_name)
                    end
                end
            end
        end
        blks = filter(b -> !(b.name in to_remove), cfg.ffd.blocks)
        cpls = filter(
            c -> !(c.block_name in to_remove) && !(c.parent_name in to_remove),
            cfg.ffd.couplings
        )
        ffd_next = isempty(blks) ? nothing : FFDConfig(blks, cpls)
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_next,
            DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
        )
        )
        return ffd_next
    else
        throw(ArgumentError("Unsupported FFD action `$action`."))
    end
end

function handle_ffd!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        (st.config === nothing || st.session === nothing) &&
            throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = string(get(body, "action", ""))
        if action == "reset_cps"
            fill!(st.cp_deltas, 0.0)
            fill!(st.cp_deltas_2d, 0.0)
            eval_surface_and_constraints!(st)
            return state_dict(st)
        elseif action == "create_default" || action == "update"
            ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] : [2, 2, 2]
            (length(ncp_raw) == 3 && all(>=(2), ncp_raw)) ||
                throw(ArgumentError("`n_cp` must have 3 entries all >= 2."))
            degs = Int[min(n - 1, 3) for n in ncp_raw]
            bmin, bmax = _compute_ffd_default_bounds(st)
            existing = cfg.ffd === nothing ? String[] : [b.name for b in cfg.ffd.blocks]
            bname = _opt_name(body, "ffd", existing)
            blk = FFDBlockConfig(
                bname, :box, 3, bmin, bmax, ncp_raw, degs, [(0, 0), (0, 0), (0, 0)], nothing,
                _default_ffd_bind(cfg, 3)
            )
            ffd_cfg = FFDConfig([blk], [NestedCouplingConfig(bname, "", :root)])
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "create_block"
            new_blk, new_cpl = _build_new_ffd_block_from_payload(cfg, st.surfaces, body)
            blks = cfg.ffd === nothing ? FFDBlockConfig[] : copy(cfg.ffd.blocks)
            cpls = cfg.ffd === nothing ? NestedCouplingConfig[] : copy(cfg.ffd.couplings)
            push!(blks, new_blk)
            push!(cpls, new_cpl)
            ffd_cfg = FFDConfig(blks, cpls)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "update_box" || action == "update_block"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to update."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            blks = copy(cfg.ffd.blocks)
            cpls = copy(cfg.ffd.couplings)
            blk = blks[bidx]
            dim = blk.dim
            old_name = blk.name
            new_name = _opt_name(body, "ffd", String[b.name
                                                     for (i, b) in enumerate(blks)
                                                     if i != bidx])
            if !haskey(body, "name") || isempty(strip(string(body["name"])))
                new_name = old_name
            end
            (new_name != old_name && any(b -> b.name == new_name, blks)) &&
                throw(ArgumentError("Duplicate FFD block name `$new_name`."))
            bmin = haskey(body, "bmin") ? Float64[Float64(x) for x in body["bmin"]] :
                   copy(blk.bmin)
            bmax = haskey(body, "bmax") ? Float64[Float64(x) for x in body["bmax"]] :
                   copy(blk.bmax)
            (length(bmin) == dim && length(bmax) == dim &&
             all(isfinite, bmin) && all(isfinite, bmax) &&
             all(d -> bmin[d] < bmax[d], 1:dim)) ||
                throw(ArgumentError("Invalid `bmin`/`bmax` bounds for block `$old_name`."))
            ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] :
                      copy(blk.n_cp)
            (length(ncp_raw) == dim && all(>=(2), ncp_raw)) ||
                throw(ArgumentError("`n_cp` must have $dim entries all >= 2."))
            degs = haskey(body, "degrees") ? Int[Int(x) for x in body["degrees"]] :
                   Int[min(n - 1, 3) for n in ncp_raw]
            length(degs) == dim ||
                throw(ArgumentError("`degrees` must have $dim entries."))
            cf = haskey(body, "clamped_faces") ? _parse_cf(body["clamped_faces"], dim) :
                 copy(blk.clamped_faces)
            same_ncp = ncp_raw == blk.n_cp
            reset_box = Bool(get(body, "reset_box", action == "update_box"))
            reset_to_parametric = reset_box || (blk.kind === :control_points && !same_ncp)
            new_kind = reset_to_parametric ? (dim == 2 ? :meridional_2d : :box) : blk.kind
            cp_arr = reset_to_parametric ? nothing : blk.control_points
            bind = _parse_ffd_bind_payload(body, cfg, dim; fallback = blk.bind)
            blks[bidx] = FFDBlockConfig(
                new_name, new_kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, bind
            )
            c_idx = findfirst(c -> c.block_name == old_name, cpls)
            old_cpl = c_idx === nothing ? NestedCouplingConfig(old_name, "", :root) :
                      cpls[c_idx]
            parent_in = haskey(body, "parent") ? String(strip(String(body["parent"]))) :
                        old_cpl.parent_name
            if dim == 2 && !isempty(parent_in)
                throw(
                    ArgumentError("2D meridional FFD block `$new_name` must be a root block and cannot specify a parent (`$parent_in`).")
                )
            end
            mode_in = haskey(body, "nesting_mode") ?
                      Symbol(lowercase(strip(String(body["nesting_mode"])))) :
                      old_cpl.mode
            updated_cpl = NestedCouplingConfig(new_name, parent_in, mode_in)
            if c_idx === nothing
                push!(cpls, updated_cpl)
            else
                cpls[c_idx] = updated_cpl
            end
            if new_name != old_name
                for i in eachindex(cpls)
                    cpls[i].parent_name == old_name &&
                        (cpls[i] = NestedCouplingConfig(
                            cpls[i].block_name, new_name, cpls[i].mode
                        ))
                end
            end
            ffd_cfg = FFDConfig(blks, cpls)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                same_ncp ? cfg.design_variables : DesignVarConfig[],
                same_ncp ? cfg.surface_constraints : SurfaceConstraintConfig[],
                cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "insert_layer"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to edit."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            blks = copy(cfg.ffd.blocks)
            axis = Int(get(body, "axis", 1))
            span_idx = Int(get(body, "span_index", 1))
            t_val = Float64(get(body, "t", 0.5))
            blks[bidx] = _insert_ffd_layer_block(blks[bidx], axis, span_idx, t_val)
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings))
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "delete_layer"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to edit."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            blks = copy(cfg.ffd.blocks)
            axis = Int(get(body, "axis", 1))
            layer_idx = Int(get(body, "layer_index", 2))
            blks[bidx] = _delete_ffd_layer_block(blks[bidx], axis, layer_idx)
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings))
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "set_baseline_cp"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to edit."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            blks = copy(cfg.ffd.blocks)
            blk = blks[bidx]
            dim = blk.dim
            cp_index = Int(body["cp_index"])
            pos = Float64[Float64(x) for x in body["position"]]
            (length(pos) == dim && all(isfinite, pos)) ||
                throw(ArgumentError("`position` must have $dim finite entries."))
            flat0 = copy(_block_base_cp_flat(blk))
            n_cp = size(flat0, 2)
            (1 <= cp_index <= n_cp) ||
                throw(ArgumentError("`cp_index` ($cp_index) outside 1:$n_cp."))
            @inbounds for d in 1:dim
                flat0[d, cp_index] = pos[d]
            end
            new_bmin = Float64[minimum(@view flat0[d, :]) for d in 1:dim]
            new_bmax = Float64[maximum(@view flat0[d, :]) for d in 1:dim]
            cp_arr = reshape(flat0, dim, blk.n_cp...)
            blks[bidx] = FFDBlockConfig(
                blk.name, :control_points, dim, new_bmin, new_bmax,
                copy(blk.n_cp), copy(blk.degrees), copy(blk.clamped_faces), cp_arr,
                blk.bind
            )
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings))
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "reinit_block"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to re-initialize."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            blks = copy(cfg.ffd.blocks)
            cpls = copy(cfg.ffd.couplings)
            blk = blks[bidx]
            c_idx = findfirst(c -> c.block_name == blk.name, cpls)
            old_cpl = c_idx === nothing ? NestedCouplingConfig(blk.name, "", :root) :
                      cpls[c_idx]
            new_blk, updated_cpl = _build_reinit_block(cfg, st.surfaces, blk, body, old_cpl)
            same_ncp = new_blk.n_cp == blk.n_cp
            blks[bidx] = new_blk
            c_idx === nothing ? push!(cpls, updated_cpl) : (cpls[c_idx] = updated_cpl)
            ffd_cfg = FFDConfig(blks, cpls)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                same_ncp ? cfg.design_variables : DesignVarConfig[],
                same_ncp ? cfg.surface_constraints : SurfaceConstraintConfig[],
                cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "set_baseline_cps"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to edit."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            updates = get(body, "updates", Any[])
            isempty(updates) && throw(ArgumentError("`updates` must be non-empty."))
            blks = copy(cfg.ffd.blocks)
            blk = blks[bidx]
            dim = blk.dim
            flat0 = copy(_block_base_cp_flat(blk))
            n_cp = size(flat0, 2)
            for u in updates
                u isa AbstractDict ||
                    throw(ArgumentError("Each update entry must be a mapping."))
                cp_index = Int(u["cp_index"])
                (1 <= cp_index <= n_cp) ||
                    throw(ArgumentError("`cp_index` ($cp_index) outside 1:$n_cp."))
                pos = Float64[Float64(x) for x in u["position"]]
                (length(pos) == dim && all(isfinite, pos)) ||
                    throw(ArgumentError("`position` must have $dim finite entries."))
                @inbounds for d in 1:dim
                    flat0[d, cp_index] = pos[d]
                end
            end
            new_bmin = Float64[minimum(@view flat0[d, :]) for d in 1:dim]
            new_bmax = Float64[maximum(@view flat0[d, :]) for d in 1:dim]
            cp_arr = reshape(flat0, dim, blk.n_cp...)
            blks[bidx] = FFDBlockConfig(
                blk.name, :control_points, dim, new_bmin, new_bmax,
                copy(blk.n_cp), copy(blk.degrees), copy(blk.clamped_faces), cp_arr,
                blk.bind
            )
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings))
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "delete_block"
            (cfg.ffd === nothing || isempty(cfg.ffd.blocks)) &&
                throw(ArgumentError("No active FFD block to delete."))
            bidx = Int(get(body, "block_index", 1))
            (1 <= bidx <= length(cfg.ffd.blocks)) ||
                throw(ArgumentError("`block_index` ($bidx) out of range."))
            cascade = Bool(get(body, "cascade", false))
            bname = cfg.ffd.blocks[bidx].name
            children = [c.block_name for c in cfg.ffd.couplings if c.parent_name == bname]
            if !isempty(children) && !cascade
                throw(ArgumentError("Cannot delete parent block `$bname` while children exist: $(children)."))
            end
            to_remove = Set{String}([bname])
            if cascade
                queue = copy(children)
                while !isempty(queue)
                    cname = popfirst!(queue)
                    if !(cname in to_remove)
                        push!(to_remove, cname)
                        for c in cfg.ffd.couplings
                            c.parent_name == cname && !(c.block_name in to_remove) &&
                                push!(queue, c.block_name)
                        end
                    end
                end
            end
            blks = filter(b -> !(b.name in to_remove), cfg.ffd.blocks)
            cpls = filter(
                c -> !(c.block_name in to_remove) && !(c.parent_name in to_remove),
                cfg.ffd.couplings
            )
            ffd_next = isempty(blks) ? nothing : FFDConfig(blks, cpls)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_next,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "delete"
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, nothing,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        end
        throw(ArgumentError("Unsupported ffd action: `$action`."))
    end
end

function _parse_sc_entry(body, existing::Vector{String})::SurfaceConstraintConfig
    name = _opt_name(body, "sc", existing)
    kind = Symbol(lowercase(strip(String(body["kind"]))))
    kind in (:mirrored_cp, :plane_projection) ||
        throw(ArgumentError("Unsupported surface constraint kind `:$kind`."))
    patches = haskey(body, "patches") ? String[String(x) for x in body["patches"]] :
              String[]
    src_i = haskey(body, "src_indices") ? Int[Int(x) for x in body["src_indices"]] : Int[]
    mir_i = haskey(body, "mirror_indices") ? Int[Int(x) for x in body["mirror_indices"]] :
            Int[]
    clm_i = haskey(body, "clamped_indices") ?
            Int[Int(x) for x in body["clamped_indices"]] : Int[]
    nod_i = haskey(body, "node_indices") ? Int[Int(x) for x in body["node_indices"]] : Int[]
    orig = haskey(body, "origin") ? _vec3_s(body["origin"]) : SVector(0.0, 0.0, 0.0)
    nrm_raw = haskey(body, "normal") ? _vec3_s(body["normal"]) : SVector(0.0, 1.0, 0.0)
    nlen = norm(nrm_raw)
    nlen > 0.0 || throw(ArgumentError("Surface constraint normal must be non-zero."))
    ref_p = String(strip(String(get(body, "ref_plane", ""))))
    return SurfaceConstraintConfig(
        name, kind, patches, src_i, mir_i, clm_i, nod_i, orig, nrm_raw / nlen, ref_p
    )
end

function handle_surface_constraints!(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        st.config === nothing && throw(ArgumentError("No active case loaded."))
        cfg = st.config
        action = lowercase(strip(String(get(body, "action", ""))))
        scs = copy(cfg.surface_constraints)
        if action == "create"
            sc = _parse_sc_entry(body, String[s.name for s in scs])
            any(s -> s.name == sc.name, scs) &&
                throw(ArgumentError("Duplicate surface constraint name `$(sc.name)`."))
            push!(scs, sc)
        elseif action == "update"
            target = String(body["name"])
            idx = findfirst(s -> s.name == target, scs)
            idx === nothing &&
                throw(ArgumentError("Surface constraint `$target` not found."))
            merged = Dict{String, Any}(string(k) => v for (k, v) in pairs(body))
            haskey(merged, "kind") || (merged["kind"] = string(scs[idx].kind))
            scs[idx] = _parse_sc_entry(
                merged, String[s.name for (i, s) in enumerate(scs) if i != idx]
            )
        elseif action == "delete"
            target = String(body["name"])
            filter!(s -> s.name != target, scs)
        else
            throw(ArgumentError("Unsupported surface-constraints action: `$action`."))
        end
        new_cfg = DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, cfg.ffd,
            cfg.design_variables, scs, cfg.idwarp, cfg.constraints
        )
        _commit_validated_config!(
            st, new_cfg;
            preserve_alpha = true,
            preserve_cp_deltas = true,
            invalidate_volume = true
        )
    end
end
