#!/usr/bin/env julia
# Repeatable multi-case real-mesh benchmark showcase for MeshAmoeba.jl.
# Usage:
#   julia -t 4 --project=. scripts/benchmark_showcase.jl [--out path/to/report.md]
#
# Reads reference meshes read-only from `.tmp/MeshAmoeba_showcase/` (skipping any
# missing directory gracefully) and writes all generated YAML configs and synthetic
# STLs strictly inside `mktempdir()`.

using Enzyme
using LinearAlgebra: dot, norm
using MeshAmoeba
using Printf: @printf, @sprintf
using StaticArrays: SVector
using YAML

const _REPO_ROOT = dirname(@__DIR__)
const _SHOWCASE_DIR = joinpath(_REPO_ROOT, ".tmp", "MeshAmoeba_showcase")
const _EXAMPLES_DIR = joinpath(_REPO_ROOT, "examples")

struct CaseResult
    case_name::String
    nodes::Int
    cells::Int
    eval_ms::Float64
    jvp_ms::Float64
    vjp_ms::Float64
    speedup::Float64
    fwd_rev_err::Float64
    fd4_err::Float64
    min_sj::Float64
    n_vol_neg::Int
    notes::String
end

function _parse_out_arg(args::Vector{String})::Union{Nothing, String}
    i = 1
    while i <= length(args)
        if args[i] == "--out" && i < length(args)
            return abspath(args[i + 1])
        end
        i += 1
    end
    return nothing
end

function _make_box_mesh(lo::SVector{3, Float64}, hi::SVector{3, Float64})
    x0, y0, z0 = lo
    x1, y1, z1 = hi
    coords = [x0 x1 x1 x0 x0 x1 x1 x0;
              y0 y0 y1 y1 y0 y0 y1 y1;
              z0 z0 z0 z0 z1 z1 z1 z1]
    quads = [1 5 1 2 3 4;
             4 6 2 3 4 1;
             3 7 6 7 8 5;
             2 8 5 6 7 8]
    tris = Matrix{Int}(undef, 3, 12)
    for f in 1:6
        a, b, c, d = quads[1, f], quads[2, f], quads[3, f], quads[4, f]
        k = 2 * (f - 1) + 1
        tris[1, k], tris[2, k], tris[3, k] = a, b, c
        tris[1, k + 1], tris[2, k + 1], tris[3, k + 1] = a, c, d
    end
    return coords, tris
end

function _patch_bbox(zone::UnstructuredZone, patch_names::Vector{String})
    mn = fill(Inf, 3)
    mx = fill(-Inf, 3)
    for pname in patch_names
        haskey(zone.patches, pname) || continue
        patch = zone.patches[pname]
        for f in 1:n_faces(patch)
            for v in patch_face_vertices(patch, f)
                for d in 1:3
                    x = zone.coords[d, v]
                    x < mn[d] && (mn[d] = x)
                    x > mx[d] && (mx[d] = x)
                end
            end
        end
    end
    return mn, mx
end

function _extract_patch_tri_data(zone::UnstructuredZone, patch_names::Vector{String})
    tri_cols = Vector{NTuple{3, Int}}()
    for pname in patch_names
        haskey(zone.patches, pname) || continue
        patch = zone.patches[pname]
        for f in 1:n_faces(patch)
            vs = patch_face_vertices(patch, f)
            if length(vs) == 3
                push!(tri_cols, (vs[1], vs[2], vs[3]))
            elseif length(vs) == 4
                push!(tri_cols, (vs[1], vs[2], vs[3]))
                push!(tri_cols, (vs[1], vs[3], vs[4]))
            end
        end
    end
    tris = Matrix{Int}(undef, 3, length(tri_cols))
    for (k, (a, b, c)) in enumerate(tri_cols)
        tris[1, k], tris[2, k], tris[3, k] = a, b, c
    end
    used = sort!(unique(vec(tris)))
    remap = Dict{Int, Int}(v => i for (i, v) in enumerate(used))
    X = Matrix{Float64}(undef, 3, length(used))
    for (i, v) in enumerate(used)
        X[1, i], X[2, i], X[3, i] = zone.coords[1, v], zone.coords[2, v], zone.coords[3, v]
    end
    for k in eachindex(tris)
        tris[k] = remap[tris[k]]
    end
    return X, tris
end

function _write_localized_yaml(
        cfg_out::AbstractString,
        example_name::AbstractString,
        mesh_path::AbstractString,
        out_dir::AbstractString;
        zone_name::Union{Nothing, String} = nothing,
        extra_sections::Dict{String, Any} = Dict{String, Any}()
)::String
    base_cfg = load_config(joinpath(_EXAMPLES_DIR, example_name, "config.yml"))
    d = config_to_dict(base_cfg)
    mesh_d = d["mesh"]
    if haskey(mesh_d, "zones")
        zones = mesh_d["zones"]
        if zone_name !== nothing
            sel = filter(z -> z["name"] == zone_name, zones)
            isempty(sel) && error("Zone `$zone_name` not found in $example_name config.")
            z0 = sel[1]
            z0["reader"]["path"] = mesh_path
            mesh_d["zones"] = [z0]
        else
            for z in zones
                z["reader"]["path"] = mesh_path
            end
        end
    else
        mesh_d["reader"]["path"] = mesh_path
    end
    d["output"]["directory"] = out_dir
    d["output"]["cgns_export"]["enabled"] = false
    for (k, v) in extra_sections
        d[k] = v
    end
    YAML.write_file(cfg_out, d)
    return cfg_out
end

function _zone_quality_stats(zone::UnstructuredZone, X_def::Matrix{Float64})
    z_def = UnstructuredZone(
        zone.name, X_def, zone.cell_types, zone.cell_nodes, zone.cell_offsets, zone.patches
    )
    q = compute_zone_quality(z_def)
    return q.min_scaled_jacobian, q.n_inverted
end

function _fd4_scalar(f, alpha::Vector{Float64}, dalpha::Vector{Float64}; h = 1.0e-4)
    return (
        -f(alpha .+ (2h) .* dalpha) + 8.0 * f(alpha .+ h .* dalpha) -
        8.0 * f(alpha .- h .* dalpha) + f(alpha .- (2h) .* dalpha)
    ) / (12h)
end

function _bench_pair_ops(
        X_s::Matrix{Float64}, tris_s::Matrix{Int},
        obs::SurfaceTriMesh{Float64}, d_clear::Float64, rho::Float64
)
    dX = 1.0e-3 .* reshape([sin(0.7 * i) for i in eachindex(X_s)], size(X_s))
    gX = zeros(size(X_s))
    # Warmup both paths
    eval_clearance_ks(X_s, tris_s, obs, d_clear, rho; threaded = false, normalize_ks = true)
    eval_clearance_ks(X_s, tris_s, obs, d_clear, rho; threaded = true, normalize_ks = true)
    f_seq = x -> eval_clearance_ks(
        x, tris_s, obs, d_clear, rho; threaded = false, normalize_ks = true
    )
    f_thr = x -> eval_clearance_ks(
        x, tris_s, obs, d_clear, rho; threaded = true, normalize_ks = true
    )
    Enzyme.autodiff(Forward, Const(f_seq), Duplicated(X_s, dX))
    Enzyme.autodiff(Forward, Const(f_thr), Duplicated(X_s, dX))
    fill!(gX, 0.0)
    Enzyme.autodiff(Reverse, Const(f_seq), Active, Duplicated(X_s, gX))
    fill!(gX, 0.0)
    Enzyme.autodiff(Reverse, Const(f_thr), Active, Duplicated(X_s, gX))

    t_seq = @elapsed f_seq(X_s)
    t_thr = @elapsed f_thr(X_s)
    t_jvp_seq = @elapsed Enzyme.autodiff(Forward, Const(f_seq), Duplicated(X_s, dX))
    t_jvp = @elapsed fwd = Enzyme.autodiff(Forward, Const(f_thr), Duplicated(X_s, dX))[1]
    fill!(gX, 0.0)
    t_vjp_seq = @elapsed Enzyme.autodiff(Reverse, Const(f_seq), Active, Duplicated(X_s, gX))
    fill!(gX, 0.0)
    t_vjp = @elapsed Enzyme.autodiff(Reverse, Const(f_thr), Active, Duplicated(X_s, gX))
    rev = dot(gX, dX)
    @printf("  [KS_clear 1T->%dT] eval: %.2f->%.2f ms (%.2fx) | jvp: %.2f->%.2f ms (%.2fx) | vjp: %.2f->%.2f ms (%.2fx)\n",
        Threads.nthreads(),
        1e3 * t_seq, 1e3 * t_thr, t_thr > 0 ? t_seq / t_thr : 1.0,
        1e3 * t_jvp_seq, 1e3 * t_jvp, t_jvp > 0 ? t_jvp_seq / t_jvp : 1.0,
        1e3 * t_vjp_seq, 1e3 * t_vjp, t_vjp > 0 ? t_vjp_seq / t_vjp : 1.0)
    return (
        eval_ms = 1e3 * t_thr,
        jvp_ms = 1e3 * t_jvp,
        vjp_ms = 1e3 * t_vjp,
        speedup = t_thr > 0 ? t_seq / t_thr : 1.0,
        fwd_rev = abs(fwd - rev)
    )
end

function _bench_simple_ellipsoid(tmp::AbstractString)::Vector{CaseResult}
    case_dir = joinpath(_SHOWCASE_DIR, "SimpleEllipsoid")
    mesh_path = joinpath(case_dir, "SimpleEllipsoid_mesh.cgns")
    barrier_path = joinpath(case_dir, "BarrierBall.stl")
    if !isfile(mesh_path) || !isfile(barrier_path)
        println("[SKIP] SimpleEllipsoid (missing mesh or BarrierBall.stl)")
        return CaseResult[]
    end
    results = CaseResult[]
    mesh_raw = read_mesh(CGNSReader(), mesh_path)
    zone = get_zone(mesh_raw, zone_names(mesh_raw)[1])
    bmin, bmax = _patch_bbox(zone, ["ELLIPSOID_2D"])
    pad = 0.05 .* (bmax .- bmin)
    center = 0.5 .* (bmin .+ bmax)
    ext = bmax .- bmin

    # Pose B: internal scaled BarrierBall (radius ~80 mm * 0.0003 = 0.024 m), :contain_inside
    extra_b = Dict{String, Any}(
        "ffd" => Dict{String, Any}(
            "blocks" => [
            Dict{String, Any}(
            "name" => "ell_box",
            "type" => "box",
            "dim" => 3,
            "min" => bmin .- pad,
            "max" => bmax .+ pad,
            "n_cp" => [3, 3, 3],
            "degrees" => [2, 2, 2]
        )
        ]
        ),
        "design_variables" => [
            Dict{String, Any}(
            "name" => "ell_shift_x",
            "type" => "local_shift",
            "target_indices" => collect(1:27),
            "direction" => [1.0, 0.0, 0.0],
            "scale" => 0.005,
            "bounds" => [-1.0, 1.0]
        )
        ],
        "idwarp" => Dict{String, Any}(
            "rotation_extractor" => "procrustes",
            "a_exp" => 3.0,
            "b_exp" => 5.0,
            "alpha" => 0.25,
            "error_tol" => 1.0e-3,
            "pushup_mode" => "area_weighted",
            "n_chunks" => "auto"
        ),
        "constraints" => [
            Dict{String, Any}(
                "name" => "ball_contain_raw",
                "type" => "obstacle_containment",
                "mode" => "contain_inside",
                "surface_patches" => ["ellipsoid"],
                "obstacle_file" => barrier_path,
                "obstacle_scale" => 0.0003,
                "min_clearance" => 0.002,
                "ks_rho" => 60.0,
                "normalize_ks" => false
            ),
            Dict{String, Any}(
                "name" => "ball_contain_norm",
                "type" => "obstacle_containment",
                "mode" => "contain_inside",
                "surface_patches" => ["ellipsoid"],
                "obstacle_file" => barrier_path,
                "obstacle_scale" => 0.0003,
                "min_clearance" => 0.002,
                "ks_rho" => 60.0,
                "normalize_ks" => true
            ),
            Dict{String, Any}(
                "name" => "ell_vol",
                "type" => "gauss_volume",
                "surface_patches" => ["ellipsoid"],
                "relative" => true,
                "sense" => "min",
                "min_value" => 0.9
            ),
            Dict{String, Any}(
                "name" => "ell_area",
                "type" => "surface_area",
                "surface_patches" => ["ellipsoid"],
                "relative" => true,
                "sense" => "min",
                "min_value" => 0.9
            )
        ]
    )
    cfg_b_path = _write_localized_yaml(
        joinpath(tmp, "ell_pose_b.yml"), "SimpleEllipsoid", mesh_path,
        joinpath(tmp, "out_ell_b"); extra_sections = extra_b
    )
    cfg_b = load_config(cfg_b_path)
    save_config(joinpath(tmp, "ell_pose_b_rt.yml"), cfg_b) # round-trip smoke check
    println("[RUN] SimpleEllipsoid + BarrierBall.stl")
    sess_b = build_session(cfg_b)
    alpha_b = [0.25]
    dalpha_b = [1.0]
    dX_vols = [zeros(size(z.X_vol0)) for z in sess_b.pipeline.zones]
    g_b = zeros(sess_b.n_constraints)
    dg_b = zeros(sess_b.n_constraints)
    min_sj0, n_inv0 = _zone_quality_stats(zone, zone.coords)
    # Warmup
    deform!(sess_b, alpha_b)
    eval_session_constraints!(g_b, sess_b, alpha_b)
    session_jvp!(dX_vols, dg_b, sess_b, alpha_b, dalpha_b)
    g_bar = ones(sess_b.n_constraints)
    dα_con = zeros(sess_b.n_dv)
    X_bar = [reshape([sin(0.3 * i) for i in eachindex(z.X_vol0)], size(z.X_vol0))
             for z in sess_b.pipeline.zones]
    dα_vol = zeros(sess_b.n_dv)
    session_constraints_vjp!(dα_con, sess_b, alpha_b, g_bar)
    session_vjp!(dα_vol, sess_b, alpha_b, X_bar, g_bar)

    t_eval_b = @elapsed eval_session_constraints!(g_b, sess_b, alpha_b)
    t_jvp_b = @elapsed session_jvp!(dX_vols, dg_b, sess_b, alpha_b, dalpha_b)
    t_vjp_b = @elapsed session_vjp!(dα_vol, sess_b, alpha_b, X_bar, g_bar)
    fwd_tot = sum(dot(dX_vols[i], X_bar[i]) for i in eachindex(X_bar)) + dot(dg_b, g_bar)
    rev_tot = dot(dα_vol, dalpha_b)
    f_con = a -> (
        gb = zeros(sess_b.n_constraints); eval_session_constraints!(gb, sess_b, a);
        dot(gb, g_bar))
    fd4_b = _fd4_scalar(f_con, alpha_b, dalpha_b)
    min_sj_b, n_neg_b = _zone_quality_stats(zone, sess_b.mesh.zones[1].coords)
    X_ell, tris_ell = _extract_patch_tri_data(zone, ["ELLIPSOID_2D"])
    obs_b = read_stl(barrier_path; scale = 0.0003)
    pair_b = _bench_pair_ops(X_ell, tris_ell, obs_b, 0.002, 60.0)
    push!(results,
        CaseResult(
            "SimpleEllipsoid (Pose B, :contain_inside)",
            n_nodes(zone), n_cells(zone),
            pair_b.eval_ms, pair_b.jvp_ms, pair_b.vjp_ms,
            pair_b.speedup, abs(fwd_tot - rev_tot), abs(dot(dα_con, dalpha_b) - fd4_b),
            min_sj_b, n_neg_b,
            @sprintf("sj0=%.3f(neg0=%d) sess=%.0fms KS_raw=%.2e KS_nrm=%.2e L=%.1e",
                min_sj0, n_inv0, 1e3 * t_eval_b, g_b[1], g_b[3], g_b[2])
        ))

    # Pose C: external shifted BarrierBall (unit mm -> scale 1e-3), :keep_out
    ball_mm = read_stl(barrier_path; scale = 1.0e-3)
    shift_c = center .+ [0.5 * ext[1] + 0.14, 0.0, 0.0]
    stl_c = joinpath(tmp, "barrier_pose_c.stl")
    write_stl(stl_c, ball_mm.coords0 .+ shift_c, ball_mm.tris; binary = true)
    obs_c = read_stl(stl_c; scale = 1.0)
    pair_c = _bench_pair_ops(X_ell, tris_ell, obs_c, 0.02, 40.0)
    c_keep = build_obstacle_containment_constraint(
        "pose_c", X_ell, tris_ell, obs_c;
        mode = :keep_out, min_clearance = 0.02, ks_rho = 40.0,
        normalize_ks = true, threaded = true
    )
    valid_c = is_topologically_valid(c_keep, X_ell)
    push!(results,
        CaseResult(
            "SimpleEllipsoid (Pose C, :keep_out)",
            n_nodes(zone), n_cells(zone),
            pair_c.eval_ms, pair_c.jvp_ms, pair_c.vjp_ms,
            pair_c.speedup, pair_c.fwd_rev, NaN,
            min_sj_b, n_neg_b,
            @sprintf("valid=%s", valid_c)
        ))

    # Pose A_asym: asymmetrically intersecting BarrierBall
    shift_a = center .+ [0.5 * ext[1] + 0.04, 0.01, -0.005]
    stl_a = joinpath(tmp, "barrier_pose_a.stl")
    write_stl(stl_a, ball_mm.coords0 .+ shift_a, ball_mm.tris; binary = true)
    obs_a = read_stl(stl_a; scale = 1.0)
    L_seq = total_intersection_length(X_ell, tris_ell, obs_a; threaded = false)
    L_thr = total_intersection_length(X_ell, tris_ell, obs_a; threaded = true)
    dX_e = 1.0e-3 .* reshape([cos(0.9 * i) for i in eachindex(X_ell)], size(X_ell))
    fL = x -> total_intersection_length(x, tris_ell, obs_a; threaded = true)
    # Warm up JVP and VJP closures before timing sub-millisecond operations
    fwd_l = Enzyme.autodiff(Forward, Const(fL), Duplicated(X_ell, dX_e))[1]
    gL = zeros(size(X_ell))
    Enzyme.autodiff(Reverse, Const(fL), Active, Duplicated(X_ell, gL))
    _median3(fn) = sort!([fn() for _ in 1:3])[2]
    t_lseq = _median3(() -> @elapsed total_intersection_length(
        X_ell, tris_ell, obs_a; threaded = false
    ))
    t_lthr = _median3(() -> @elapsed total_intersection_length(
        X_ell, tris_ell, obs_a; threaded = true
    ))
    t_ljvp = _median3(() -> @elapsed Enzyme.autodiff(
        Forward, Const(fL), Duplicated(X_ell, dX_e)
    ))
    t_lvjp = _median3(() -> @elapsed (fill!(gL, 0.0);
        Enzyme.autodiff(Reverse, Const(fL), Active, Duplicated(X_ell, gL))))
    push!(results,
        CaseResult(
            "SimpleEllipsoid (Pose A_asym, intersect)",
            n_nodes(zone), n_cells(zone),
            1e3 * t_lthr, 1e3 * t_ljvp, 1e3 * t_lvjp,
            t_lthr > 0 ? t_lseq / t_lthr : 1.0, abs(fwd_l - dot(gL, dX_e)), NaN,
            min_sj_b, n_neg_b,
            @sprintf("L=%.4e |dL|=%.2e", L_thr, abs(L_thr - L_seq))
        ))
    return results
end

function _bench_session_case(
        tmp::AbstractString,
        label::String,
        example_name::String,
        cgns_file::String,
        moving_patches::Vector{String},
        dv_axis::Vector{Float64},
        dv_scale::Float64;
        zone_name::Union{Nothing, String} = nothing,
        extra_constraint_fn = nothing,
        endwall_follow::Union{Nothing, Dict{String, Any}} = nothing
)::Vector{CaseResult}
    mesh_path = joinpath(_SHOWCASE_DIR, example_name, cgns_file)
    if !isfile(mesh_path)
        println("[SKIP] $label (missing $cgns_file)")
        return CaseResult[]
    end
    mesh_raw = read_mesh(CGNSReader(), mesh_path)
    zname = zone_names(mesh_raw)[1]
    zone = get_zone(mesh_raw, zname)
    bmin, bmax = _patch_bbox(zone, moving_patches)
    pad = 0.05 .* max.(bmax .- bmin, 1.0e-3)
    idw = Dict{String, Any}(
        "rotation_extractor" => "procrustes",
        "a_exp" => 3.0,
        "b_exp" => 5.0,
        "alpha" => 0.25,
        "error_tol" => 1.0e-3,
        "pushup_mode" => "area_weighted",
        "n_chunks" => "auto"
    )
    endwall_follow !== nothing && (idw["endwall_follow"] = endwall_follow)
    extra = Dict{String, Any}(
        "ffd" => Dict{String, Any}(
            "blocks" => [
            Dict{String, Any}(
            "name" => "main_box",
            "type" => "box",
            "dim" => 3,
            "min" => bmin .- pad,
            "max" => bmax .+ pad,
            "n_cp" => [3, 3, 2],
            "degrees" => [2, 2, 1]
        )
        ]
        ),
        "design_variables" => [
            Dict{String, Any}(
            "name" => "shift_dv",
            "type" => "local_shift",
            "target_indices" => collect(1:18),
            "direction" => dv_axis,
            "scale" => dv_scale,
            "bounds" => [-1.0, 1.0]
        )
        ],
        "idwarp" => idw
    )
    if extra_constraint_fn !== nothing
        extra["constraints"] = extra_constraint_fn(zone, bmin, bmax)
    end
    cfg_path = _write_localized_yaml(
        joinpath(tmp, "$(replace(lowercase(example_name), ' ' => '_')).yml"),
        example_name, mesh_path, joinpath(tmp, "out_$(example_name)");
        zone_name = zone_name, extra_sections = extra
    )
    println("[RUN] $label")
    sess = build_session(load_config(cfg_path))
    alpha = [0.2]
    dalpha = [1.0]
    dX_vols = [zeros(size(z.X_vol0)) for z in sess.pipeline.zones]
    dg = zeros(sess.n_constraints)
    g_bar = ones(sess.n_constraints)
    X_bar = [reshape([sin(0.2 * i) for i in eachindex(z.X_vol0)], size(z.X_vol0))
             for z in sess.pipeline.zones]
    dα_tot = zeros(sess.n_dv)
    min_sj0, n_inv0 = _zone_quality_stats(zone, zone.coords)
    # Warmup
    deform!(sess, alpha)
    session_jvp!(dX_vols, dg, sess, alpha, dalpha)
    session_vjp!(dα_tot, sess, alpha, X_bar, g_bar)

    t_eval = @elapsed deform!(sess, alpha)
    t_jvp = @elapsed session_jvp!(dX_vols, dg, sess, alpha, dalpha)
    t_vjp = @elapsed session_vjp!(dα_tot, sess, alpha, X_bar, g_bar)
    fwd = sum(dot(dX_vols[i], X_bar[i]) for i in eachindex(X_bar)) + dot(dg, g_bar)
    rev = dot(dα_tot, dalpha)
    min_sj, n_neg = _zone_quality_stats(zone, sess.mesh.zones[1].coords)
    return [
        CaseResult(
        label, n_nodes(zone), n_cells(zone),
        1e3 * t_eval, 1e3 * t_jvp, 1e3 * t_vjp,
        NaN, abs(fwd - rev), NaN, min_sj, n_neg,
        @sprintf("sj0=%.3f(neg0=%d) n_con=%d", min_sj0, n_inv0, sess.n_constraints)
    )
    ]
end

function _format_markdown_report(results::Vector{CaseResult})::String
    io = IOBuffer()
    println(io, "# MeshAmoeba.jl Real-Mesh Benchmark Report")
    println(io)
    println(io, "- Julia: `$(VERSION)` | Threads: `$(Threads.nthreads())`")
    println(io)
    println(io,
        "| Case | Nodes | Cells | Eval (ms) | JVP (ms) | VJP (ms) | Thr Speedup | |Fwd-Rev| | |Fwd-FD4| | min SJ | n_neg | Notes |")
    println(io, "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |")
    fmt_num(x) = isnan(x) ? "—" : @sprintf("%.2e", x)
    fmt_sp(x) = isnan(x) ? "—" : @sprintf("%.2fx", x)
    for r in results
        println(io,
            @sprintf("| %s | %d | %d | %.2f | %.2f | %.2f | %s | %s | %s | %.4f | %d | %s |",
                r.case_name, r.nodes, r.cells, r.eval_ms, r.jvp_ms, r.vjp_ms,
                fmt_sp(r.speedup), fmt_num(r.fwd_rev_err), fmt_num(r.fd4_err),
                r.min_sj, r.n_vol_neg, r.notes))
    end
    return String(take!(io))
end

function main()
    out_path = _parse_out_arg(ARGS)
    if !isdir(_SHOWCASE_DIR)
        println("Showcase directory not found at $_SHOWCASE_DIR; nothing to run.")
        return
    end
    results = CaseResult[]
    mktempdir() do tmp
        append!(results, _bench_simple_ellipsoid(tmp))
        # StrangeInlet: open non-watertight intake lip :keep_out against synthetic box STL
        append!(results,
            _bench_session_case(
                tmp, "StrangeInlet (open :keep_out)", "StrangeInlet",
                "StrangeInlet_mesh.cgns", ["NACELLE_2D", "FUSELAGE_2D"],
                [0.0, 0.0, 1.0], 0.01;
                extra_constraint_fn = (zone, bmin, bmax) -> begin
                    bc, bt = _make_box_mesh(
                        SVector(0.2, 0.9, 0.2), SVector(0.8, 1.3, 0.8)
                    )
                    stl_p = joinpath(tmp, "inlet_obs.stl")
                    write_stl(stl_p, bc, bt; binary = true)
                    return [
                        Dict{String, Any}(
                        "name" => "lip_keepout",
                        "type" => "obstacle_containment",
                        "mode" => "keep_out",
                        "surface_patches" => ["nacelle"],
                        "obstacle_file" => stl_p,
                        "min_clearance" => 0.05,
                        "ks_rho" => 40.0,
                        "normalize_ks" => true
                    )
                    ]
                end
            ))
        # VariableNGV: rotational periodicity + blade deformation
        append!(results,
            _bench_session_case(
                tmp, "VariableNGV (rot periodic)", "VariableNGV",
                "VariableNGV_mesh.cgns", ["Passage.Blade"],
                [1.0, 0.0, 0.0], 2.0e-4
            ))
        # CentrifugalCompressor RD zone: cylindrical coords + 3D FFD + free hub/shroud
        append!(results,
            _bench_session_case(
                tmp, "CentrifugalCompressor RD (3D FFD + free hub/shroud)",
                "CentrifugalCompressor", "RD_mesh.cgns", ["BLADE"],
                [0.0, 0.0, 1.0], 2.0e-4;
                zone_name = "RD"
            ))
        # BluntBodyChannel: planar floor channel + mixed TETRA_4/PENTA_6 IDWarp
        append!(results,
            _bench_session_case(
                tmp, "BluntBodyChannel (channel floor)", "BluntBodyChannel",
                "BluntBodyChannel_mesh.cgns", ["BLUNTBODY_2D"],
                [1.0, 0.0, 0.0], 0.005
            ))
    end
    report = _format_markdown_report(results)
    println(report)
    if out_path !== nothing
        mkpath(dirname(out_path))
        write(out_path, report)
        println("Saved report to $out_path")
    end
    return nothing
end

main()
