"""
    sample_ffd_boundary_curves(b::FFDBlockConfig, cp_flat::Matrix{Float64}; n_samples = nothing) -> Vector{Vector{Vector{Float64}}}

Evaluate true B-spline boundary edge curves for a 2D (4 curves) or 3D (12 curves)
control-point block using `clamped_uniform_knots`, `eval_bspline_surface`, and
`eval_bspline_volume`. Uses adaptive span-proportional sampling when `n_samples === nothing`.
"""
function sample_ffd_boundary_curves(
        b::FFDBlockConfig,
        cp_flat::Matrix{Float64};
        n_samples::Union{Nothing, Int} = nothing
)::Vector{Vector{Vector{Float64}}}
    curves = Vector{Vector{Float64}}[]
    if b.dim == 2
        length(b.n_cp) >= 2 && length(b.degrees) >= 2 || return curves
        nu, nv = b.n_cp[1], b.n_cp[2]
        du, dv = b.degrees[1], b.degrees[2]
        (size(cp_flat, 1) == 2 && size(cp_flat, 2) == nu * nv &&
         nu >= 2 && nv >= 2 && 1 <= du < nu && 1 <= dv < nv) || return curves
        ns_u = n_samples === nothing ? max(64, (nu - 1) * 16) : max(2, n_samples)
        ns_v = n_samples === nothing ? max(32, (nv - 1) * 16) : max(2, n_samples)
        ts_u = range(0.0, 1.0; length = ns_u)
        ts_v = range(0.0, 1.0; length = ns_v)
        ku = clamped_uniform_knots(nu, du)
        kv = clamped_uniform_knots(nv, dv)
        cps = reshape(cp_flat, 2, nu, nv)
        for fixed_v in (0.0, 1.0)
            curve = Vector{Vector{Float64}}(undef, ns_u)
            for (k, u) in enumerate(ts_u)
                p = eval_bspline_surface(cps, Float64(u), fixed_v, du, dv, ku, kv)
                curve[k] = Float64[p[1], p[2]]
            end
            push!(curves, curve)
        end
        for fixed_u in (0.0, 1.0)
            curve = Vector{Vector{Float64}}(undef, ns_v)
            for (k, v) in enumerate(ts_v)
                p = eval_bspline_surface(cps, fixed_u, Float64(v), du, dv, ku, kv)
                curve[k] = Float64[p[1], p[2]]
            end
            push!(curves, curve)
        end
    elseif b.dim == 3
        ns = n_samples === nothing ? 25 : max(2, n_samples)
        ts = range(0.0, 1.0; length = ns)
        length(b.n_cp) >= 3 && length(b.degrees) >= 3 || return curves
        nu, nv, nw = b.n_cp[1], b.n_cp[2], b.n_cp[3]
        du, dv, dw = b.degrees[1], b.degrees[2], b.degrees[3]
        (size(cp_flat, 1) == 3 && size(cp_flat, 2) == nu * nv * nw &&
         nu >= 2 && nv >= 2 && nw >= 2 &&
         1 <= du < nu && 1 <= dv < nv && 1 <= dw < nw) || return curves
        ku = clamped_uniform_knots(nu, du)
        kv = clamped_uniform_knots(nv, dv)
        kw = clamped_uniform_knots(nw, dw)
        degs = (du, dv, dw)
        knots = (ku, kv, kw)
        cps = reshape(cp_flat, 3, nu, nv, nw)
        for v in (0.0, 1.0), w in (0.0, 1.0)

            curve = Vector{Vector{Float64}}(undef, ns)
            for (k, u) in enumerate(ts)
                p = eval_bspline_volume(cps, Float64(u), v, w, degs, knots)
                curve[k] = Float64[p[1], p[2], p[3]]
            end
            push!(curves, curve)
        end
        for u in (0.0, 1.0), w in (0.0, 1.0)

            curve = Vector{Vector{Float64}}(undef, ns)
            for (k, v) in enumerate(ts)
                p = eval_bspline_volume(cps, u, Float64(v), w, degs, knots)
                curve[k] = Float64[p[1], p[2], p[3]]
            end
            push!(curves, curve)
        end
        for u in (0.0, 1.0), v in (0.0, 1.0)

            curve = Vector{Vector{Float64}}(undef, ns)
            for (k, w) in enumerate(ts)
                p = eval_bspline_volume(cps, u, v, Float64(w), degs, knots)
                curve[k] = Float64[p[1], p[2], p[3]]
            end
            push!(curves, curve)
        end
    end
    return curves
end

function _active_cylindrical_frame(cfg::DeformationConfig)
    cs = cfg.mesh.coordinate_system
    if cs isa CylindricalCoordSystem
        return cs.origin, cs.axis, "configured"
    end
    return SVector{3, Float64}(0.0, 0.0, 0.0), SVector{3, Float64}(0.0, 0.0, 1.0),
    "z_axis_default"
end

function _orthonormal_basis(axis::SVector{3, Float64})
    nrm = norm(axis)
    nrm > 0.0 || throw(ArgumentError("Axis vector must be non-zero."))
    e1, e2, _ = MeshAmoeba.orthonormal_frame(axis / nrm)
    return e1, e2
end

@inline function _project_zr_theta(
        p::SVector{3, Float64},
        origin::SVector{3, Float64},
        axis::SVector{3, Float64},
        e1::SVector{3, Float64},
        e2::SVector{3, Float64}
)
    d = p - origin
    z = dot(d, axis)
    d_rad = d - z * axis
    x = dot(d_rad, e1)
    y = dot(d_rad, e2)
    return z, hypot(x, y), atan(y, x)
end

function _patches_centroid(
        sc::SurfaceZoneCache, pnames::Vector{String}
)::SVector{3, Float64}
    by_name = Dict{String, Dict{String, Any}}(String(e["name"]) => e for e in sc.patches)
    seen = Set{Int}()
    sx = 0.0
    sy = 0.0
    sz = 0.0
    for pname in pnames
        haskey(by_name, pname) ||
            throw(ArgumentError("Patch `$pname` not found in zone `$(sc.name)`."))
        pm = by_name[pname]
        t_start = Int(pm["tri_start"])
        t_count = Int(pm["tri_count"])
        @inbounds for f in (t_start + 1):(t_start + t_count)
            for k in 1:3
                vid = sc.tris[k, f]
                if !(vid in seen)
                    push!(seen, vid)
                    sx += sc.verts0[1, vid]
                    sy += sc.verts0[2, vid]
                    sz += sc.verts0[3, vid]
                end
            end
        end
    end
    nv = length(seen)
    nv > 0 || throw(ArgumentError("Selected patches $(pnames) have no surface vertices."))
    inv_n = 1.0 / nv
    return SVector{3, Float64}(sx * inv_n, sy * inv_n, sz * inv_n)
end

"""
    infer_periodicity(st::GUIState, body) -> Dict{String, Any}

Infer rotational blade count or translational pitch vector between two named patches (or
multi-patch sides via `patches_a`/`patches_b`) on the active undeformed baseline mesh.
"""
function _active_geom_context(st::GUIState, body)
    nid_raw = get(body, "node_id", nothing)
    if nid_raw !== nothing && !isempty(strip(String(nid_raw)))
        nid = String(strip(String(nid_raw)))
        sync_node_records!(st)
        if haskey(st.node_records, nid) && st.node_records[nid].stage_config !== nothing
            rec = st.node_records[nid]
            return rec.stage_config, rec.stage_surfaces
        end
    end
    (st.config === nothing || isempty(st.surfaces)) &&
        throw(ArgumentError("No active case loaded."))
    return st.config, st.surfaces
end

function infer_periodicity(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        cfg, surfs = _active_geom_context(st, body)
        zidx = Int(get(body, "zone_index", 1))
        (1 <= zidx <= length(surfs)) ||
            throw(ArgumentError("`zone_index` ($zidx) out of range."))
        pa_list = if haskey(body, "patches_a") && body["patches_a"] !== nothing &&
                     !isempty(body["patches_a"])
            unique(String[strip(String(x))
                          for x in body["patches_a"]
                          if !isempty(strip(String(x)))])
        else
            s = strip(String(get(body, "patch_a", "")))
            isempty(s) ? String[] : String[s]
        end
        pb_list = if haskey(body, "patches_b") && body["patches_b"] !== nothing &&
                     !isempty(body["patches_b"])
            unique(String[strip(String(x))
                          for x in body["patches_b"]
                          if !isempty(strip(String(x)))])
        else
            s = strip(String(get(body, "patch_b", "")))
            isempty(s) ? String[] : String[s]
        end
        (isempty(pa_list) || isempty(pb_list)) &&
            throw(ArgumentError("Both sides (`patch_a`/`patches_a` and `patch_b`/`patches_b`) are required."))
        isempty(intersect(Set(pa_list), Set(pb_list))) ||
            throw(ArgumentError("Side A and Side B patches must be disjoint."))
        mode = lowercase(strip(String(get(body, "mode", "auto"))))
        mode in ("auto", "rotational", "translational") ||
            throw(ArgumentError("Invalid periodicity inference mode `$mode`."))

        sc = surfs[zidx]
        origin, axis, _ = _active_cylindrical_frame(cfg)
        e1, e2 = _orthonormal_basis(axis)
        ca = _patches_centroid(sc, pa_list)
        cb = _patches_centroid(sc, pb_list)
        za, ra, ta = _project_zr_theta(ca, origin, axis, e1, e2)
        zb, rb, tb = _project_zr_theta(cb, origin, axis, e1, e2)

        pitch_vec = cb - ca
        dist = norm(pitch_vec)
        dtheta = mod(tb - ta + pi, 2.0 * pi) - pi
        dtheta_abs = abs(dtheta)
        if mode == "rotational"
            (min(ra, rb) > 1.0e-9 && dtheta_abs > 1.0e-6) ||
                throw(ArgumentError(
                    "Cannot infer rotational periodicity: patch centroids are on the axis or share the same angle."
                ))
        elseif dist <= 1.0e-12
            throw(ArgumentError(
                "Cannot infer periodicity: patch centroids are coincident."
            ))
        end
        n_blades = dtheta_abs > 1.0e-6 ? max(2, round(Int, 2.0 * pi / dtheta_abs)) : 2
        ang_res_deg = dtheta_abs > 1.0e-6 ?
                      abs(rad2deg(2.0 * pi / n_blades - dtheta_abs)) : 180.0

        rec = if mode == "rotational"
            "rotational"
        elseif mode == "translational"
            "translational"
        else
            rmax = max(ra, rb, 1.0e-9)
            is_rot = min(ra, rb) > 1.0e-6 &&
                     dtheta_abs > deg2rad(0.5) &&
                     abs(zb - za) <= 0.25 * max(dist, 1.0e-9) &&
                     abs(rb - ra) <= 0.25 * rmax &&
                     ang_res_deg <= 5.0
            is_rot ? "rotational" : "translational"
        end

        Dict{String, Any}(
            "ok" => true,
            "recommended_type" => rec,
            "n_blades" => n_blades,
            "delta_theta_deg" => rad2deg(dtheta_abs),
            "angular_residual_deg" => ang_res_deg,
            "origin" => Float64[origin[1], origin[2], origin[3]],
            "axis" => Float64[axis[1], axis[2], axis[3]],
            "pitch_vector" => Float64[pitch_vec[1], pitch_vec[2], pitch_vec[3]],
            "distance" => dist,
            "centroid_a" => Float64[ca[1], ca[2], ca[3]],
            "centroid_b" => Float64[cb[1], cb[2], cb[3]]
        )
    end
end

function _quantile_sorted(vals::Vector{Float64}, q::Float64)::Float64
    n = length(vals)
    n == 1 && return vals[1]
    pos = clamp(q, 0.0, 1.0) * (n - 1) + 1.0
    lo = floor(Int, pos)
    hi = ceil(Int, pos)
    lo == hi && return vals[lo]
    frac = pos - lo
    return vals[lo] * (1.0 - frac) + vals[hi] * frac
end

function _envelope_curve(
        pts::Vector{Tuple{Float64, Float64}},
        pick_max::Bool;
        n_bins::Int = 64,
        quantile_mode::Bool = false
)::Vector{Vector{Float64}}
    isempty(pts) && return Vector{Float64}[]
    zmin = minimum(p[1] for p in pts)
    zmax = maximum(p[1] for p in pts)
    span = zmax - zmin
    if span <= 1.0e-12
        rs = sort!(Float64[p[2] for p in pts])
        r_ext = quantile_mode ? _quantile_sorted(rs, pick_max ? 0.95 : 0.05) :
                (pick_max ? rs[end] : rs[1])
        return [Float64[zmin, r_ext]]
    end
    nb = clamp(n_bins, 2, 128)
    bins = [Tuple{Float64, Float64}[] for _ in 1:nb]
    inv_span = nb / span
    @inbounds for (z, r) in pts
        bi = clamp(floor(Int, (z - zmin) * inv_span) + 1, 1, nb)
        push!(bins[bi], (z, r))
    end
    out = Vector{Float64}[]
    for bi in 1:nb
        bpts = bins[bi]
        isempty(bpts) && continue
        if quantile_mode
            rs = sort!(Float64[p[2] for p in bpts])
            r_val = _quantile_sorted(rs, pick_max ? 0.95 : 0.05)
            z_mid = sum(p -> p[1], bpts) / length(bpts)
            push!(out, Float64[z_mid, r_val])
        else
            best = bpts[1]
            for k in 2:length(bpts)
                if pick_max ? (bpts[k][2] > best[2]) : (bpts[k][2] < best[2])
                    best = bpts[k]
                end
            end
            push!(out, Float64[best[1], best[2]])
        end
    end
    sort!(out; by = p -> p[1])
    # Anchor exact axial inlet (zmin) and outlet (zmax) endpoints with a tight tolerance
    # (falling back to the exact argmin/argmax point in `pts`) to avoid corner bevels.
    end_tol = max(1.0e-5 * span, 1.0e-10)
    if isempty(out) || abs(out[1][1] - zmin) > end_tol
        lo_rs = Float64[p[2] for p in pts if abs(p[1] - zmin) <= end_tol]
        r_lo = if !isempty(lo_rs)
            sort!(lo_rs)
            quantile_mode ? _quantile_sorted(lo_rs, pick_max ? 0.95 : 0.05) :
            (pick_max ? lo_rs[end] : lo_rs[1])
        else
            idx_lo = argmin([p[1] for p in pts])
            pts[idx_lo][2]
        end
        pushfirst!(out, Float64[zmin, r_lo])
    else
        out[1][1] = zmin
    end
    if abs(out[end][1] - zmax) > end_tol
        hi_rs = Float64[p[2] for p in pts if abs(p[1] - zmax) <= end_tol]
        r_hi = if !isempty(hi_rs)
            sort!(hi_rs)
            quantile_mode ? _quantile_sorted(hi_rs, pick_max ? 0.95 : 0.05) :
            (pick_max ? hi_rs[end] : hi_rs[1])
        else
            idx_hi = argmax([p[1] for p in pts])
            pts[idx_hi][2]
        end
        push!(out, Float64[zmax, r_hi])
    else
        out[end][1] = zmax
    end
    return out
end

function _classify_flowpath_patch(pname::AbstractString)::Symbol
    lp = lowercase(String(pname))
    if occursin("shroud", lp) || occursin("casing", lp)
        return :shroud
    elseif occursin("hub", lp) || occursin("root", lp)
        return :hub
    end
    return :other
end

"""
    compute_flowpath(st::GUIState, body) -> Dict{String, Any}

Project baseline patch boundary edges onto the meridional `(z, r)` plane and auto-extract
monotonic streamwise hub and shroud envelope curves.
"""
function compute_flowpath(st::GUIState, body)::Dict{String, Any}
    return lock(st.lock) do
        cfg, surfs = _active_geom_context(st, body)
        origin, axis, axis_source = _active_cylindrical_frame(cfg)
        e1, e2 = _orthonormal_basis(axis)

        z_filter = haskey(body, "zone_index") && body["zone_index"] !== nothing ?
                   Int(body["zone_index"]) : 0
        z_indices = z_filter > 0 ? Int[z_filter] : collect(eachindex(surfs))
        all(i -> 1 <= i <= length(surfs), z_indices) ||
            throw(ArgumentError("`zone_index` ($z_filter) out of range."))

        hub_set = Set{String}(
            String[String(x) for x in get(body, "hub_patches", String[])]
        )
        shroud_set = Set{String}(
            String[String(x) for x in get(body, "shroud_patches", String[])]
        )

        z_min = Inf
        z_max = -Inf
        r_min = Inf
        r_max = -Inf
        all_zr = Tuple{Float64, Float64}[]
        hub_zr = Tuple{Float64, Float64}[]
        shroud_zr = Tuple{Float64, Float64}[]
        auto_hub_zr = Tuple{Float64, Float64}[]
        auto_shroud_zr = Tuple{Float64, Float64}[]
        patches_out = Dict{String, Any}[]
        zones_out = Dict{String, Any}[]

        # Pre-compute global (z, r) span so edge deduplication quantization is scale-aware.
        zone_zs = Vector{Vector{Float64}}(undef, length(z_indices))
        zone_rs = Vector{Vector{Float64}}(undef, length(z_indices))
        for (zi, iz) in enumerate(z_indices)
            sc = surfs[iz]
            nv = size(sc.verts0, 2)
            zs = Vector{Float64}(undef, nv)
            rs = Vector{Float64}(undef, nv)
            @inbounds for i in 1:nv
                p = SVector{3, Float64}(
                    sc.verts0[1, i], sc.verts0[2, i], sc.verts0[3, i]
                )
                z, r, _ = _project_zr_theta(p, origin, axis, e1, e2)
                zs[i] = z
                rs[i] = r
                z < z_min && (z_min = z)
                z > z_max && (z_max = z)
                r < r_min && (r_min = r)
                r > r_max && (r_max = r)
                push!(all_zr, (z, r))
            end
            zone_zs[zi] = zs
            zone_rs[zi] = rs
        end

        if !isfinite(z_min)
            z_min, z_max, r_min, r_max = 0.0, 0.0, 0.0, 0.0
        end
        span_zr = max(z_max - z_min, r_max - r_min, 1.0e-12)
        q_step = max(1.0e-4 * span_zr, 1.0e-12)
        inv_q = 1.0 / q_step

        function matches_patch_spec(pset, iz, zname, pname)
            (pname in pset) ||
                ("$(zname):$(pname)" in pset) ||
                ("$(iz):$(pname)" in pset)
        end

        for (zi, iz) in enumerate(z_indices)
            sc = surfs[iz]
            zname = iz <= length(cfg.mesh.zones) ? cfg.mesh.zones[iz].name : sc.name
            zs = zone_zs[zi]
            rs = zone_rs[zi]
            ne_tot = size(sc.edges, 2)
            z_all_zr = Tuple{Float64, Float64}[(zs[i], rs[i]) for i in eachindex(zs)]
            z_hub_zr = Tuple{Float64, Float64}[]
            z_shroud_zr = Tuple{Float64, Float64}[]
            z_auto_hub_zr = Tuple{Float64, Float64}[]
            z_auto_shroud_zr = Tuple{Float64, Float64}[]
            z_patches_out = Dict{String, Any}[]
            zz_min = isempty(zs) ? 0.0 : minimum(zs)
            zz_max = isempty(zs) ? 0.0 : maximum(zs)
            zr_min = isempty(rs) ? 0.0 : minimum(rs)
            zr_max = isempty(rs) ? 0.0 : maximum(rs)
            for pm in sc.patches
                pname = String(pm["name"])
                pkind = String(pm["kind"])
                pmotion = String(pm["motion"])
                e_start = Int(get(pm, "edge_start", 0))
                e_count = Int(get(pm, "edge_count", 0))
                segs = Vector{Float64}[]
                seen_segs = Set{NTuple{4, Int}}()
                is_hub = matches_patch_spec(hub_set, iz, zname, pname)
                is_shroud = matches_patch_spec(shroud_set, iz, zname, pname)
                auto_cls = _classify_flowpath_patch(pname)
                if e_start >= 0 && e_count > 0 && e_start + e_count <= ne_tot
                    seen_v = (is_hub || is_shroud || auto_cls !== :other) ? Set{Int}() :
                             nothing
                    @inbounds for e in (e_start + 1):(e_start + e_count)
                        a = sc.edges[1, e]
                        b = sc.edges[2, e]
                        za, ra = zs[a], rs[a]
                        zb, rb = zs[b], rs[b]
                        qa1 = round(Int, (za - z_min) * inv_q)
                        qa2 = round(Int, (ra - r_min) * inv_q)
                        qb1 = round(Int, (zb - z_min) * inv_q)
                        qb2 = round(Int, (rb - r_min) * inv_q)
                        if !(qa1 == qb1 && qa2 == qb2)
                            skey = (qa1, qa2) <= (qb1, qb2) ?
                                   (qa1, qa2, qb1, qb2) : (qb1, qb2, qa1, qa2)
                            if !(skey in seen_segs)
                                push!(seen_segs, skey)
                                push!(segs, Float64[za, ra, zb, rb])
                            end
                        end
                        if seen_v !== nothing
                            for vid in (a, b)
                                if !(vid in seen_v)
                                    push!(seen_v, vid)
                                    zr = (zs[vid], rs[vid])
                                    if is_hub
                                        push!(hub_zr, zr)
                                        push!(z_hub_zr, zr)
                                    end
                                    if is_shroud
                                        push!(shroud_zr, zr)
                                        push!(z_shroud_zr, zr)
                                    end
                                    if auto_cls === :hub
                                        push!(auto_hub_zr, zr)
                                        push!(z_auto_hub_zr, zr)
                                    end
                                    if auto_cls === :shroud
                                        push!(auto_shroud_zr, zr)
                                        push!(z_auto_shroud_zr, zr)
                                    end
                                end
                            end
                        end
                    end
                end
                pd = Dict{String, Any}(
                    "zone_index" => iz,
                    "name" => pname,
                    "kind" => pkind,
                    "motion" => pmotion,
                    "segments" => segs
                )
                push!(patches_out, pd)
                push!(z_patches_out, pd)
            end
            z_use_hub = !isempty(z_hub_zr) ? z_hub_zr :
                        (!isempty(z_auto_hub_zr) ? z_auto_hub_zr : z_all_zr)
            z_use_shroud = !isempty(z_shroud_zr) ? z_shroud_zr :
                           (!isempty(z_auto_shroud_zr) ? z_auto_shroud_zr : z_all_zr)
            z_hq = isempty(z_hub_zr) && isempty(z_auto_hub_zr)
            z_sq = isempty(z_shroud_zr) && isempty(z_auto_shroud_zr)
            push!(
                zones_out,
                Dict{String, Any}(
                    "zone_index" => iz,
                    "name" => zname,
                    "bounds" => Dict{String, Any}(
                        "z_min" => zz_min,
                        "z_max" => zz_max,
                        "r_min" => zr_min,
                        "r_max" => zr_max
                    ),
                    "patches" => z_patches_out,
                    "hub_curve" => _envelope_curve(
                        z_use_hub, false; n_bins = 64, quantile_mode = z_hq
                    ),
                    "shroud_curve" => _envelope_curve(
                        z_use_shroud, true; n_bins = 64, quantile_mode = z_sq
                    )
                )
            )
        end

        use_hub = !isempty(hub_zr) ? hub_zr :
                  (!isempty(auto_hub_zr) ? auto_hub_zr : all_zr)
        use_shroud = !isempty(shroud_zr) ? shroud_zr :
                     (!isempty(auto_shroud_zr) ? auto_shroud_zr : all_zr)
        hub_q = isempty(hub_zr) && isempty(auto_hub_zr)
        shroud_q = isempty(shroud_zr) && isempty(auto_shroud_zr)
        hub_curve = _envelope_curve(use_hub, false; n_bins = 64, quantile_mode = hub_q)
        shroud_curve = _envelope_curve(
            use_shroud, true; n_bins = 64, quantile_mode = shroud_q
        )

        Dict{String, Any}(
            "ok" => true,
            "axis_source" => axis_source,
            "bounds" => Dict{String, Any}(
                "z_min" => z_min,
                "z_max" => z_max,
                "r_min" => r_min,
                "r_max" => r_max
            ),
            "patches" => patches_out,
            "hub_curve" => hub_curve,
            "shroud_curve" => shroud_curve,
            "zones" => zones_out
        )
    end
end
