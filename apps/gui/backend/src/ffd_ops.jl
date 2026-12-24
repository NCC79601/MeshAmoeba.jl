function _compute_ffd_default_bounds(st::GUIState)
    cfg = st.config
    sess = st.session
    bmin = fill(Inf, 3)
    bmax = fill(-Inf, 3)
    for (iz, zc) in enumerate(cfg.mesh.zones)
        zone = sess.mesh.zones[iz]
        x0 = sess.pipeline.zones[iz].X_vol0
        for p in zc.patches
            p.role == :moving || continue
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
                p.role == :moving || continue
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
        target_zones::Vector{String},
        target_patches::Vector{String};
        bmin_fb::Vector{Float64} = zeros(3),
        bmax_fb::Vector{Float64} = ones(3)
)
    isempty(surfaces) && return nothing
    cs = cfg.mesh.coordinate_system
    origin, axis = cs isa CylindricalCoordSystem ?
                   (SVector{3, Float64}(cs.origin), SVector{3, Float64}(cs.axis)) :
                   (SVector{3, Float64}(0.0, 0.0, 0.0), SVector{3, Float64}(0.0, 0.0, 1.0))
    e1, e2, e3 = MeshAmoeba.orthonormal_frame(axis)
    tz_set = Set{String}(target_zones)
    tp_set = Set{String}(target_patches)
    zs = Float64[]
    rs = Float64[]
    ts = Float64[]
    for (iz, zc) in enumerate(cfg.mesh.zones)
        iz <= length(surfaces) || continue
        (!isempty(tz_set) && !(zc.name in tz_set)) && continue
        sc = surfaces[iz]
        for pm in sc.patches
            pname = String(pm["name"])
            role = String(pm["role"])
            role == "internal" && continue
            if !isempty(tp_set)
                ((pname in tp_set) || ("$(zc.name):$(pname)" in tp_set)) || continue
            elseif role != "moving"
                continue
            end
            ts_i = Int(pm["tri_start"])
            tc_i = Int(pm["tri_count"])
            for f in (ts_i + 1):(ts_i + tc_i), k in 1:3

                vid = sc.tris[k, f]
                d = SVector{3, Float64}(
                    sc.verts0[1, vid], sc.verts0[2, vid], sc.verts0[3, vid]
                ) - origin
                z = dot(d, e3)
                c1 = dot(d, e1)
                c2 = dot(d, e2)
                push!(zs, z)
                push!(rs, hypot(c1, c2))
                push!(ts, atan(c2, c1))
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
                d = SVector{3, Float64}(
                    sc.verts0[1, vid], sc.verts0[2, vid], sc.verts0[3, vid]
                ) - origin
                z = dot(d, e3)
                c1 = dot(d, e1)
                c2 = dot(d, e2)
                push!(zs, z)
                push!(rs, hypot(c1, c2))
                push!(ts, atan(c2, c1))
            end
        end
    end
    isempty(zs) && return nothing
    t_mean = atan(sum(sin.(ts)) / length(ts), sum(cos.(ts)) / length(ts))
    t_uw = Float64[t_mean + atan(sin(t - t_mean), cos(t - t_mean)) for t in ts]
    z0, z1 = minimum(zs), maximum(zs)
    r0, r1 = minimum(rs), maximum(rs)
    t0, t1 = minimum(t_uw), maximum(t_uw)
    # Full-360° clouds cannot be represented as a single injective cylindrical sector.
    (r1 > 1.0e-5 && (t1 - t0) < 1.8 * π) || return nothing
    dz = max(z1 - z0, 1.0e-4)
    dr = max(r1 - r0, 1.0e-4)
    dt = max(t1 - t0, 1.0e-3)
    z0 -= 0.05 * dz
    z1 += 0.05 * dz
    r0 = max(1.0e-4 * r1, r0 - 0.05 * dr)
    r1 += 0.05 * dr
    t0 -= 0.05 * dt
    t1 += 0.05 * dt
    ni, nj, nk = ncp[1], ncp[2], ncp[3]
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
    for d in 1:3
        if !(x_max[d] > x_min[d])
            x_min[d] = bmin_fb[d]
            x_max[d] = bmax_fb[d]
        end
    end
    return (cp, x_min, x_max)
end

function _compute_ffd_default_bounds_from_surfaces(
        cfg::DeformationConfig, surfaces::Vector{SurfaceZoneCache}
)
    bmin = fill(Inf, 3)
    bmax = fill(-Inf, 3)
    for (iz, zc) in enumerate(cfg.mesh.zones)
        iz <= length(surfaces) || continue
        sc = surfaces[iz]
        moving_names = Set{String}(p.name for p in zc.patches if p.role === :moving)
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
            moving_names = Set{String}(p.name for p in zc.patches if p.role === :moving)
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
        target_zones::Vector{String},
        target_patches::Vector{String}
)
    tz_set = Set{String}(target_zones)
    tp_set = Set{String}(target_patches)
    bmin = fill(Inf, 3)
    bmax = fill(-Inf, 3)
    for (iz, zc) in enumerate(cfg.mesh.zones)
        iz <= length(surfaces) || continue
        (!isempty(tz_set) && !(zc.name in tz_set)) && continue
        sc = surfaces[iz]
        for pm in sc.patches
            pname = String(get(pm, "name", ""))
            role = String(get(pm, "role", ""))
            role == "internal" && continue
            if !isempty(tp_set)
                ((pname in tp_set) || ("$(zc.name):$(pname)" in tp_set)) || continue
            elseif role != "moving"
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
        return _compute_ffd_default_bounds_from_surfaces(cfg, surfaces)
    end
    for d in 1:3
        span = max(bmax[d] - bmin[d], 1.0e-3)
        bmin[d] -= 0.05 * span
        bmax[d] += 0.05 * span
    end
    return bmin, bmax
end

function _parse_curve_type(raw, dim::Int, ncp::Vector{Int}, degs::Vector{Int})::Symbol
    ct = Symbol(lowercase(strip(String(raw))))
    ct in (:bspline, :bezier_hermite) ||
        throw(ArgumentError("Unsupported `curve_type`: `:$ct` (expected `bspline` or `bezier_hermite`)."))
    if ct === :bezier_hermite
        dim == 2 || throw(
            ArgumentError("`curve_type: bezier_hermite` is only supported for 2D FFD blocks.")
        )
        (degs[1] == 3 && ncp[1] >= 4 && (ncp[1] - 1) % 3 == 0) || throw(
            ArgumentError(
            "`curve_type: bezier_hermite` requires `degrees[1] == 3`, `n_cp[1] >= 4`, and `(n_cp[1] - 1) % 3 == 0`."
        )
        )
        bicubic_v = degs[2] == 3 && ncp[2] >= 4 && (ncp[2] - 1) % 3 == 0
        legacy_v = 1 <= degs[2] < ncp[2]
        (bicubic_v || legacy_v) || throw(
            ArgumentError(
            "`curve_type: bezier_hermite` has invalid axis-2 degree/control-point count."
        )
        )
    end
    return ct
end

function _parse_container_only(raw, dim::Int)::Bool
    co = Bool(raw)
    if co && dim != 3
        throw(ArgumentError("`container_only: true` is only supported for 3D FFD blocks."))
    end
    return co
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
    tz = haskey(body, "target_zones") ?
         String[String(x) for x in body["target_zones"] if !isempty(strip(String(x)))] :
         copy(blk.target_zones)
    tp = haskey(body, "target_patches") ?
         String[String(x) for x in body["target_patches"] if !isempty(strip(String(x)))] :
         copy(blk.target_patches)
    ct = haskey(body, "curve_type") ?
         _parse_curve_type(body["curve_type"], dim, ncp_raw, degs) : blk.curve_type
    co = haskey(body, "container_only") ?
         _parse_container_only(body["container_only"], dim) : blk.container_only
    parent_in = haskey(body, "parent") ? String(strip(String(body["parent"]))) :
                old_cpl.parent_name
    mode_in = haskey(body, "nesting_mode") ?
              Symbol(lowercase(strip(String(body["nesting_mode"])))) :
              (isempty(parent_in) ? :root : old_cpl.mode)
    mode_in in (:root, :param_space, :physical_additive) ||
        throw(ArgumentError("Invalid `nesting_mode` `:$mode_in`."))
    has_2d_parent = !isempty(parent_in) && cfg.ffd !== nothing &&
                    any(b -> b.name == parent_in && b.dim == 2, cfg.ffd.blocks)
    if dim == 3
        bmin, bmax = _compute_ffd_target_bounds_from_surfaces(cfg, surfaces, tz, tp)
        if mode_in !== :physical_additive &&
           (has_2d_parent || cfg.mesh.coordinate_system isa CylindricalCoordSystem)
            cyl_cp = _init_cylindrical_sector_cp(
                cfg, surfaces, ncp_raw, tz, tp; bmin_fb = bmin, bmax_fb = bmax
            )
            if cyl_cp !== nothing
                new_blk = FFDBlockConfig(
                    blk.name, :control_points, 3, cyl_cp[2], cyl_cp[3],
                    ncp_raw, degs, cf, cyl_cp[1], tz, tp, :bspline, co
                )
                return new_blk, NestedCouplingConfig(blk.name, parent_in, mode_in)
            end
        end
        new_blk = FFDBlockConfig(
            blk.name, :box, 3, bmin, bmax, ncp_raw, degs, cf, nothing, tz, tp, :bspline, co
        )
        return new_blk, NestedCouplingConfig(blk.name, parent_in, mode_in)
    else
        bmin, bmax = _compute_2d_default_bounds_from_surfaces(cfg, surfaces)
        new_blk = FFDBlockConfig(
            blk.name, :meridional_2d, 2, bmin, bmax, ncp_raw, degs, cf, nothing, tz, tp, ct,
            false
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
    if dim == 2 && blk.curve_type === :bezier_hermite && axis == 1
        nu, nv = ncp[1], ncp[2]
        n_seg = div(nu - 1, 3)
        seg = clamp(span_index, 1, n_seg)
        if span_index > n_seg && span_index <= nu - 1
            seg = clamp(div(span_index - 1, 3) + 1, 1, n_seg)
        end
        a = 3 * (seg - 1) + 1
        new_nu = nu + 3
        old_arr = reshape(flat0, 2, nu, nv)
        new_arr = Array{Float64, 3}(undef, 2, new_nu, nv)
        s1 = 1.0 - t
        for j in 1:nv
            for i in 1:a
                new_arr[1, i, j] = old_arr[1, i, j]
                new_arr[2, i, j] = old_arr[2, i, j]
            end
            for d in 1:2
                p0 = old_arr[d, a, j]
                p1 = old_arr[d, a + 1, j]
                p2 = old_arr[d, a + 2, j]
                p3 = old_arr[d, a + 3, j]
                q0 = s1 * p0 + t * p1
                q1 = s1 * p1 + t * p2
                q2 = s1 * p2 + t * p3
                r0 = s1 * q0 + t * q1
                r1 = s1 * q1 + t * q2
                m = s1 * r0 + t * r1
                new_arr[d, a + 1, j] = q0
                new_arr[d, a + 2, j] = r0
                new_arr[d, a + 3, j] = m
                new_arr[d, a + 4, j] = r1
                new_arr[d, a + 5, j] = q2
            end
            for i in (a + 3):nu
                new_arr[1, i + 3, j] = old_arr[1, i, j]
                new_arr[2, i + 3, j] = old_arr[2, i, j]
            end
        end
        ncp[1] = new_nu
        flat_n = reshape(new_arr, 2, new_nu * nv)
        nbmin = Float64[minimum(@view flat_n[d, :]) for d in 1:2]
        nbmax = Float64[maximum(@view flat_n[d, :]) for d in 1:2]
        return FFDBlockConfig(
            blk.name, :control_points, 2, nbmin, nbmax, ncp, degs, cf, new_arr,
            copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
            blk.container_only
        )
    end
    if dim == 2 && blk.curve_type === :bezier_hermite && axis == 2 &&
       degs[2] == 3 && ncp[2] >= 4 && (ncp[2] - 1) % 3 == 0
        nu, nv = ncp[1], ncp[2]
        n_seg = div(nv - 1, 3)
        seg = clamp(span_index, 1, n_seg)
        if span_index > n_seg && span_index <= nv - 1
            seg = clamp(div(span_index - 1, 3) + 1, 1, n_seg)
        end
        a = 3 * (seg - 1) + 1
        new_nv = nv + 3
        old_arr = reshape(flat0, 2, nu, nv)
        new_arr = Array{Float64, 3}(undef, 2, nu, new_nv)
        s1 = 1.0 - t
        for i in 1:nu
            for j in 1:a
                new_arr[1, i, j] = old_arr[1, i, j]
                new_arr[2, i, j] = old_arr[2, i, j]
            end
            for d in 1:2
                p0 = old_arr[d, i, a]
                p1 = old_arr[d, i, a + 1]
                p2 = old_arr[d, i, a + 2]
                p3 = old_arr[d, i, a + 3]
                q0 = s1 * p0 + t * p1
                q1 = s1 * p1 + t * p2
                q2 = s1 * p2 + t * p3
                r0 = s1 * q0 + t * q1
                r1 = s1 * q1 + t * q2
                m = s1 * r0 + t * r1
                new_arr[d, i, a + 1] = q0
                new_arr[d, i, a + 2] = r0
                new_arr[d, i, a + 3] = m
                new_arr[d, i, a + 4] = r1
                new_arr[d, i, a + 5] = q2
            end
            for j in (a + 3):nv
                new_arr[1, i, j + 3] = old_arr[1, i, j]
                new_arr[2, i, j + 3] = old_arr[2, i, j]
            end
        end
        ncp[2] = new_nv
        flat_n = reshape(new_arr, 2, nu * new_nv)
        nbmin = Float64[minimum(@view flat_n[d, :]) for d in 1:2]
        nbmax = Float64[maximum(@view flat_n[d, :]) for d in 1:2]
        return FFDBlockConfig(
            blk.name, :control_points, 2, nbmin, nbmax, ncp, degs, cf, new_arr,
            copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
            blk.container_only
        )
    end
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
        copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
        blk.container_only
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
    if dim == 2 && blk.curve_type === :bezier_hermite && axis == 1
        nu, nv = ncp[1], ncp[2]
        nu >= 7 || throw(
            ArgumentError("Cannot delete a segment: `bezier_hermite` requires at least 2 segments (n_cp[1] >= 7).")
        )
        anchor = if 4 <= layer_index <= nu - 3 && (layer_index - 1) % 3 == 0
            layer_index
        else
            a = 3 * round(Int, (clamp(layer_index, 4, nu - 3) - 1) / 3) + 1
            clamp(a, 4, nu - 3)
        end
        new_nu = nu - 3
        old_arr = reshape(flat0, 2, nu, nv)
        new_arr = Array{Float64, 3}(undef, 2, new_nu, nv)
        for j in 1:nv
            for i in 1:(anchor - 2)
                new_arr[:, i, j] .= old_arr[:, i, j]
            end
            for i in (anchor + 2):nu
                new_arr[:, i - 3, j] .= old_arr[:, i, j]
            end
        end
        ncp[1] = new_nu
        c0 = min(cf[1][1], new_nu - 1)
        c1 = min(cf[1][2], new_nu - 1 - c0)
        cf[1] = (c0, c1)
        flat_n = reshape(new_arr, 2, new_nu * nv)
        nbmin = Float64[minimum(@view flat_n[d, :]) for d in 1:2]
        nbmax = Float64[maximum(@view flat_n[d, :]) for d in 1:2]
        return FFDBlockConfig(
            blk.name, :control_points, 2, nbmin, nbmax, ncp, degs, cf, new_arr,
            copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
            blk.container_only
        )
    end
    if dim == 2 && blk.curve_type === :bezier_hermite && axis == 2 &&
       degs[2] == 3 && (ncp[2] - 1) % 3 == 0
        nu, nv = ncp[1], ncp[2]
        nv >= 7 || throw(
            ArgumentError("Cannot delete a segment: bi-cubic `bezier_hermite` requires at least 2 segments along axis 2 (n_cp[2] >= 7).")
        )
        anchor = if 4 <= layer_index <= nv - 3 && (layer_index - 1) % 3 == 0
            layer_index
        else
            a = 3 * round(Int, (clamp(layer_index, 4, nv - 3) - 1) / 3) + 1
            clamp(a, 4, nv - 3)
        end
        new_nv = nv - 3
        old_arr = reshape(flat0, 2, nu, nv)
        new_arr = Array{Float64, 3}(undef, 2, nu, new_nv)
        for i in 1:nu
            for j in 1:(anchor - 2)
                new_arr[:, i, j] .= old_arr[:, i, j]
            end
            for j in (anchor + 2):nv
                new_arr[:, i, j - 3] .= old_arr[:, i, j]
            end
        end
        ncp[2] = new_nv
        c0 = min(cf[2][1], new_nv - 1)
        c1 = min(cf[2][2], new_nv - 1 - c0)
        cf[2] = (c0, c1)
        flat_n = reshape(new_arr, 2, nu * new_nv)
        nbmin = Float64[minimum(@view flat_n[d, :]) for d in 1:2]
        nbmax = Float64[maximum(@view flat_n[d, :]) for d in 1:2]
        return FFDBlockConfig(
            blk.name, :control_points, 2, nbmin, nbmax, ncp, degs, cf, new_arr,
            copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
            blk.container_only
        )
    end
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
        copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
        blk.container_only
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
            bname, :box, 3, bmin, bmax, ncp_raw, degs, [(0, 0), (0, 0), (0, 0)], nothing
        )
        ffd_cfg = FFDConfig([blk], [NestedCouplingConfig(bname, "", :root)], nothing)
        validate_config(
            DeformationConfig(
            cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
            DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
        )
        )
        return ffd_cfg
    elseif action == "create_block"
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
        bmin, bmax = if haskey(body, "bmin") && haskey(body, "bmax")
            (Float64[Float64(x) for x in body["bmin"]],
                Float64[Float64(x) for x in body["bmax"]])
        else
            dim == 3 ? _compute_ffd_default_bounds_from_surfaces(cfg, surfaces) :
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
        mode in (:root, :param_space, :physical_additive) ||
            throw(ArgumentError("Invalid `nesting_mode` `:$mode`."))
        cp_arr = if kind === :control_points
            tmp_blk = FFDBlockConfig(
                bname, :box, dim, bmin, bmax, ncp_raw, degs, cf, nothing
            )
            flat = _block_base_cp_flat(tmp_blk)
            reshape(copy(flat), dim, ncp_raw...)
        else
            nothing
        end
        tz = haskey(body, "target_zones") ?
             String[String(x) for x in body["target_zones"] if !isempty(strip(String(x)))] :
             String[]
        tp = haskey(body, "target_patches") ?
             String[String(x) for x in body["target_patches"] if !isempty(strip(String(x)))] :
             String[]
        has_2d_parent = !isempty(parent_name) && cfg.ffd !== nothing &&
                        any(b -> b.name == parent_name && b.dim == 2, cfg.ffd.blocks)
        has_explicit_box = haskey(body, "bmin") && haskey(body, "bmax")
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
            bname, kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, tz, tp,
            haskey(body, "curve_type") ?
            _parse_curve_type(body["curve_type"], dim, ncp_raw, degs) : :bspline,
            _parse_container_only(get(body, "container_only", false), dim)
        )
        blks = cfg.ffd === nothing ? FFDBlockConfig[] : copy(cfg.ffd.blocks)
        cpls = cfg.ffd === nothing ? NestedCouplingConfig[] : copy(cfg.ffd.couplings)
        turbo = cfg.ffd === nothing ? nothing : cfg.ffd.turbomachinery
        push!(blks, new_blk)
        push!(cpls, NestedCouplingConfig(bname, parent_name, mode))
        ffd_cfg = FFDConfig(blks, cpls, turbo)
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
        tz = haskey(body, "target_zones") ?
             String[String(x) for x in body["target_zones"] if !isempty(strip(String(x)))] :
             copy(blk.target_zones)
        tp = haskey(body, "target_patches") ?
             String[String(x) for x in body["target_patches"] if !isempty(strip(String(x)))] :
             copy(blk.target_patches)
        ct = haskey(body, "curve_type") ?
             _parse_curve_type(body["curve_type"], dim, ncp_raw, degs) : blk.curve_type
        co = haskey(body, "container_only") ?
             _parse_container_only(body["container_only"], dim) : blk.container_only
        blks[bidx] = FFDBlockConfig(
            new_name, new_kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, tz, tp, ct, co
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
        ffd_cfg = FFDConfig(blks, cpls, cfg.ffd.turbomachinery)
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
        return FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
        return FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
            copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
            blk.container_only
        )
        ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
        ffd_cfg = FFDConfig(blks, cpls, cfg.ffd.turbomachinery)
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
            copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
            blk.container_only
        )
        ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
        turbo_next = isempty(blks) ? nothing : cfg.ffd.turbomachinery
        ffd_next = isempty(blks) ? nothing : FFDConfig(blks, cpls, turbo_next)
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
                bname, :box, 3, bmin, bmax, ncp_raw, degs, [(0, 0), (0, 0), (0, 0)], nothing
            )
            ffd_cfg = FFDConfig([blk], [NestedCouplingConfig(bname, "", :root)], nothing)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "create_block"
            kind = Symbol(lowercase(strip(String(get(body, "kind", "box")))))
            kind in (:box, :control_points, :meridional_2d) ||
                throw(ArgumentError("Unsupported FFD block kind `:$kind`."))
            dim = kind === :meridional_2d ? 2 : Int(get(body, "dim", 3))
            dim in (2, 3) || throw(ArgumentError("FFD block `dim` must be 2 or 3."))
            existing = cfg.ffd === nothing ? String[] : [b.name for b in cfg.ffd.blocks]
            bname = _opt_name(body, "ffd", existing)
            any(==(bname), existing) &&
                throw(ArgumentError("Duplicate FFD block name `$bname`."))
            ncp_raw = haskey(body, "n_cp") ? Int[Int(x) for x in body["n_cp"]] :
                      fill(2, dim)
            (length(ncp_raw) == dim && all(>=(2), ncp_raw)) ||
                throw(ArgumentError("`n_cp` must have $dim entries all >= 2."))
            degs = haskey(body, "degrees") ? Int[Int(x) for x in body["degrees"]] :
                   Int[min(n - 1, 3) for n in ncp_raw]
            length(degs) == dim ||
                throw(ArgumentError("`degrees` must have $dim entries."))
            cf = haskey(body, "clamped_faces") ? _parse_cf(body["clamped_faces"], dim) :
                 fill((0, 0), dim)
            bmin, bmax = if haskey(body, "bmin") && haskey(body, "bmax")
                (Float64[Float64(x) for x in body["bmin"]],
                    Float64[Float64(x) for x in body["bmax"]])
            else
                dim == 3 ? _compute_ffd_default_bounds(st) : _compute_2d_default_bounds(st)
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
            mode in (:root, :param_space, :physical_additive) ||
                throw(ArgumentError("Invalid `nesting_mode` `:$mode`."))
            cp_arr = if kind === :control_points
                tmp_blk = FFDBlockConfig(
                    bname, :box, dim, bmin, bmax, ncp_raw, degs, cf, nothing
                )
                flat = _block_base_cp_flat(tmp_blk)
                reshape(copy(flat), dim, ncp_raw...)
            else
                nothing
            end
            tz = haskey(body, "target_zones") ?
                 String[String(x)
                        for x in body["target_zones"] if !isempty(strip(String(x)))] :
                 String[]
            tp = haskey(body, "target_patches") ?
                 String[String(x)
                        for x in body["target_patches"] if !isempty(strip(String(x)))] :
                 String[]
            has_2d_parent = !isempty(parent_name) && cfg.ffd !== nothing &&
                            any(b -> b.name == parent_name && b.dim == 2, cfg.ffd.blocks)
            has_explicit_box = haskey(body, "bmin") && haskey(body, "bmax")
            if dim == 3 && !haskey(body, "control_points") &&
               (!has_explicit_box || has_2d_parent) &&
               (cfg.mesh.coordinate_system isa CylindricalCoordSystem || has_2d_parent)
                cyl_cp = _init_cylindrical_sector_cp(
                    cfg, st.surfaces, ncp_raw, tz, tp; bmin_fb = bmin, bmax_fb = bmax
                )
                if cyl_cp !== nothing
                    kind = :control_points
                    cp_arr = cyl_cp[1]
                    bmin, bmax = cyl_cp[2], cyl_cp[3]
                end
            end
            new_blk = FFDBlockConfig(
                bname, kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, tz, tp,
                haskey(body, "curve_type") ?
                _parse_curve_type(body["curve_type"], dim, ncp_raw, degs) : :bspline,
                _parse_container_only(get(body, "container_only", false), dim)
            )
            blks = cfg.ffd === nothing ? FFDBlockConfig[] : copy(cfg.ffd.blocks)
            cpls = cfg.ffd === nothing ? NestedCouplingConfig[] : copy(cfg.ffd.couplings)
            turbo = cfg.ffd === nothing ? nothing : cfg.ffd.turbomachinery
            push!(blks, new_blk)
            push!(cpls, NestedCouplingConfig(bname, parent_name, mode))
            ffd_cfg = FFDConfig(blks, cpls, turbo)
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
            tz = haskey(body, "target_zones") ?
                 String[String(x)
                        for x in body["target_zones"] if !isempty(strip(String(x)))] :
                 copy(blk.target_zones)
            tp = haskey(body, "target_patches") ?
                 String[String(x)
                        for x in body["target_patches"] if !isempty(strip(String(x)))] :
                 copy(blk.target_patches)
            ct = haskey(body, "curve_type") ?
                 _parse_curve_type(body["curve_type"], dim, ncp_raw, degs) : blk.curve_type
            co = haskey(body, "container_only") ?
                 _parse_container_only(body["container_only"], dim) : blk.container_only
            blks[bidx] = FFDBlockConfig(
                new_name, new_kind, dim, bmin, bmax, ncp_raw, degs, cf, cp_arr, tz, tp, ct,
                co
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
            ffd_cfg = FFDConfig(blks, cpls, cfg.ffd.turbomachinery)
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
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
                copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
                blk.container_only
            )
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
            ffd_cfg = FFDConfig(blks, cpls, cfg.ffd.turbomachinery)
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
                copy(blk.target_zones), copy(blk.target_patches), blk.curve_type,
                blk.container_only
            )
            ffd_cfg = FFDConfig(blks, copy(cfg.ffd.couplings), cfg.ffd.turbomachinery)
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
            turbo_next = isempty(blks) ? nothing : cfg.ffd.turbomachinery
            ffd_next = isempty(blks) ? nothing : FFDConfig(blks, cpls, turbo_next)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_next,
                DesignVarConfig[], SurfaceConstraintConfig[], cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(st, new_cfg; preserve_alpha = false)
        elseif action == "set_turbomachinery"
            enabled = Bool(get(body, "enabled", true))
            cfg.ffd === nothing &&
                throw(ArgumentError("Create an FFD block before configuring turbomachinery."))
            turbo = if !enabled
                nothing
            else
                tc_val = haskey(body, "tip_clearance") &&
                         body["tip_clearance"] !== nothing ?
                         Float64(body["tip_clearance"]) : nothing
                if tc_val !== nothing
                    (isfinite(tc_val) && tc_val >= 0.0) ||
                        throw(ArgumentError("`tip_clearance` must be finite and >= 0."))
                end
                tc_prof = haskey(body, "tip_clearance_profile") ?
                          Float64[Float64(x) for x in body["tip_clearance_profile"]] :
                          Float64[]
                all(x -> isfinite(x) && x >= 0.0, tc_prof) ||
                    throw(ArgumentError("`tip_clearance_profile` entries must be finite and >= 0."))
                ew_p = haskey(body, "endwall_patches") ?
                       String[String(x) for x in body["endwall_patches"]] : String[]
                mp_p = haskey(body, "mixing_plane_patches") ?
                       String[String(x) for x in body["mixing_plane_patches"]] : String[]
                uv_raw = get(body, "mixing_plane_uv", Any[])
                uv_mat = Matrix{Float64}(undef, 2, length(uv_raw))
                for (j, row) in enumerate(uv_raw)
                    length(row) == 2 ||
                        throw(ArgumentError("Each `mixing_plane_uv` row must have 2 entries [u, v]."))
                    u, v = Float64(row[1]), Float64(row[2])
                    (isfinite(u) && isfinite(v) && 0.0 <= u <= 1.0 && 0.0 <= v <= 1.0) ||
                        throw(ArgumentError("`mixing_plane_uv` entries must be finite and in [0, 1]."))
                    uv_mat[1, j], uv_mat[2, j] = u, v
                end
                ht_p = haskey(body, "hub_tip_patches") ?
                       String[String(x) for x in body["hub_tip_patches"]] : String[]
                ht_c = haskey(body, "hub_tip_clearance") &&
                       body["hub_tip_clearance"] !== nothing ?
                       Float64(body["hub_tip_clearance"]) : nothing
                if ht_c !== nothing
                    (isfinite(ht_c) && ht_c >= 0.0) ||
                        throw(ArgumentError("`hub_tip_clearance` must be finite and >= 0."))
                end
                st_p = haskey(body, "shroud_tip_patches") ?
                       String[String(x) for x in body["shroud_tip_patches"]] : String[]
                st_c = haskey(body, "shroud_tip_clearance") &&
                       body["shroud_tip_clearance"] !== nothing ?
                       Float64(body["shroud_tip_clearance"]) : nothing
                if st_c !== nothing
                    (isfinite(st_c) && st_c >= 0.0) ||
                        throw(ArgumentError("`shroud_tip_clearance` must be finite and >= 0."))
                end
                tc_entries = TipClearanceConfig[]
                if haskey(body, "tip_clearances") && body["tip_clearances"] !== nothing
                    for raw_e in body["tip_clearances"]
                        raw_e isa AbstractDict || continue
                        ew_s = Symbol(lowercase(strip(String(get(raw_e, "endwall", "shroud")))))
                        ew_s in (:hub, :shroud) ||
                            throw(ArgumentError("`tip_clearances[].endwall` must be `hub` or `shroud`."))
                        cl_v = Float64(get(raw_e, "clearance", 0.0))
                        (isfinite(cl_v) && cl_v >= 0.0) ||
                            throw(ArgumentError("`tip_clearances[].clearance` must be finite and >= 0."))
                        p_l = String[String(x)
                                     for x in get(raw_e, "patches", String[])
                                     if !isempty(strip(String(x)))]
                        push!(tc_entries, TipClearanceConfig(ew_s, cl_v, p_l))
                    end
                end
                swirl_pc = Bool(get(body, "swirl_preconditioning", false))
                TurbomachineryConfig(
                    tc_val, tc_prof, ew_p, uv_mat, mp_p,
                    ht_p, ht_c, st_p, st_c, tc_entries, swirl_pc
                )
            end
            ffd_cfg = FFDConfig(copy(cfg.ffd.blocks), copy(cfg.ffd.couplings), turbo)
            new_cfg = DeformationConfig(
                cfg.metadata, cfg.mesh, cfg.output, cfg.ref_geom, ffd_cfg,
                cfg.design_variables, cfg.surface_constraints, cfg.idwarp, cfg.constraints
            )
            return _commit_validated_config!(
                st, new_cfg;
                preserve_alpha = true,
                preserve_cp_deltas = true,
                invalidate_volume = true
            )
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
    kind in (:mirrored_cp, :plane_projection, :endwall_projection, :mixing_plane) ||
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
