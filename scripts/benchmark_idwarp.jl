using Printf
using LinearAlgebra
using StaticArrays
using Enzyme
using MeshAmoeba

"""
    _parse_cli_args(args) -> (sizes, run_showcase, error_tol, leaf_size)

Parse command-line options for the IDWarp forward/reverse benchmark script.
"""
function _parse_cli_args(args::Vector{String})
    sizes_env = get(ENV, "MA_BENCH_SIZES", "100000,500000,1000000,3000000,5000000")
    sizes = [parse(Int, strip(s)) for s in split(sizes_env, ",") if !isempty(strip(s))]
    run_showcase = false
    error_tol = parse(Float64, get(ENV, "MA_BENCH_TOL", "1e-2"))
    leaf_size = parse(Int, get(ENV, "MA_BENCH_LEAF", "16"))

    for a in args
        if startswith(a, "--sizes=")
            vals = split(a[(length("--sizes=") + 1):end], ",")
            sizes = [parse(Int, strip(s)) for s in vals if !isempty(strip(s))]
        elseif a == "--showcase"
            run_showcase = true
        elseif startswith(a, "--error-tol=")
            error_tol = parse(Float64, a[(length("--error-tol=") + 1):end])
        elseif startswith(a, "--leaf-size=")
            leaf_size = parse(Int, a[(length("--leaf-size=") + 1):end])
        else
            error("Unknown argument: $a")
        end
    end
    return sizes, run_showcase, error_tol, leaf_size
end

function _synthetic_surface_and_volume(n_vol::Int)
    n_side = max(8, round(Int, cbrt(n_vol / 10.0) * 1.4))
    n_surf = n_side * n_side
    x_surf0 = Matrix{Float64}(undef, 3, n_surf)
    idx = 0
    for j in 0:(n_side - 1), i in 0:(n_side - 1)

        idx += 1
        u = i / (n_side - 1)
        v = j / (n_side - 1)
        x_surf0[1, idx] = u
        x_surf0[2, idx] = v
        x_surf0[3, idx] = 0.08 * sin(pi * u) * sin(pi * v)
    end
    areas = fill(1.0 / n_surf, n_surf)
    x_vol0 = Matrix{Float64}(undef, 3, n_vol)
    for k in 1:n_vol
        t = k / n_vol
        x_vol0[1, k] = mod(k * 0.618033988749895, 1.0) * 1.4 - 0.2
        x_vol0[2, k] = mod(k * 0.381966011250105, 1.0) * 1.4 - 0.2
        x_vol0[3, k] = 0.05 + 1.5 * t
    end
    return x_surf0, areas, x_vol0
end

function _bench_case(
        label::AbstractString,
        x_surf0::Matrix{Float64},
        areas::Vector{Float64},
        x_vol0::Matrix{Float64},
        s2v::Vector{Int},
        symmetry,
        error_tol::Float64,
        leaf_size::Int
)
    n_vol = size(x_vol0, 2)
    n_surf = size(x_surf0, 2)
    opts = IDWarpOptions(leaf_size = leaf_size, error_tol = error_tol)

    t_b0 = time()
    topo = build_idwarp_topology(
        x_surf0, areas, s2v, n_vol; options = opts, symmetry = symmetry)
    t_build = time() - t_b0

    st = zero_active_state(topo)
    fill!(st.M_surf, SMatrix{3, 3, Float64, 9}(I))
    for i in 1:n_surf
        st.b_surf[i] = SVector(0.01 * sin(0.1 * i), 0.01 * cos(0.1 * i), 0.005)
    end
    x_surf = copy(x_surf0)
    x_out = similar(x_vol0)

    # Warmup forward.
    pushup_condensed_tree!(st.M_tree, st.b_tree, st.M_surf, st.b_surf, topo)
    eval_idwarp_tree!(
        x_out, x_vol0, x_surf, st.M_surf, st.b_surf, st.M_tree, st.b_tree, topo;
        threaded = true
    )

    t_f0 = time()
    eval_idwarp_tree!(
        x_out, x_vol0, x_surf, st.M_surf, st.b_surf, st.M_tree, st.b_tree, topo;
        threaded = true
    )
    t_fwd = time() - t_f0
    alloc_fwd_str = if n_vol <= 100_000
        alloc_fwd = @allocated eval_idwarp_tree!(
            x_out, x_vol0, x_surf, st.M_surf, st.b_surf, st.M_tree, st.b_tree, topo;
            threaded = false
        )
        @sprintf("%dB", alloc_fwd)
    else
        "skip"
    end

    t_rev_str = "N/A"
    alloc_rev_str = "N/A"
    if isdefined(MeshAmoeba, :pushdown_condensed_tree!)
        dx_out = fill(1.0e-3, size(x_out))
        dx_surf = zeros(size(x_surf))
        d_st = zero_active_state(topo)
        Enzyme.autodiff(
            Reverse, eval_idwarp_tree!,
            Duplicated(x_out, copy(dx_out)),
            Const(x_vol0),
            Duplicated(x_surf, dx_surf),
            Duplicated(st.M_surf, d_st.M_surf),
            Duplicated(st.b_surf, d_st.b_surf),
            Duplicated(st.M_tree, d_st.M_tree),
            Duplicated(st.b_tree, d_st.b_tree),
            Const(topo)
        )
        fill!(dx_surf, 0.0)
        d_st = zero_active_state(topo)
        dx_out_run = copy(dx_out)
        t_r0 = time()
        alloc_rev = @allocated Enzyme.autodiff(
            Reverse, eval_idwarp_tree!,
            Duplicated(x_out, dx_out_run),
            Const(x_vol0),
            Duplicated(x_surf, dx_surf),
            Duplicated(st.M_surf, d_st.M_surf),
            Duplicated(st.b_surf, d_st.b_surf),
            Duplicated(st.M_tree, d_st.M_tree),
            Duplicated(st.b_tree, d_st.b_tree),
            Const(topo)
        )
        t_rev_str = @sprintf("%.3fs", time() - t_r0)
        alloc_rev_str = @sprintf("%.2fMiB", alloc_rev / (1024.0 * 1024.0))
    end

    @printf("%-16s | n_vol=%7d | n_surf=%6d | build=%.2fs | fwd=%.3fs | alloc_1t=%s | rev=%s | rev_alloc=%s\n",
        label, n_vol, n_surf, t_build, t_fwd, alloc_fwd_str, t_rev_str, alloc_rev_str)
    flush(stdout)
    return nothing
end

function _run_showcase_benchmarks(error_tol::Float64, leaf_size::Int)
    root = normpath(joinpath(@__DIR__, "..", ".tmp", "MeshAmoeba_showcase"))
    cases = (
        ("R1", joinpath("AxialCompressor", "R1_mesh.cgns"), 1,
            ["BLADE", "Passage HUB", "Passage SHROUD", "Passage OUTFLOW", "INFLOW Passage"],
            15),
        ("IMP", joinpath("CentrifugalCompressor", "IMP_mesh.cgns"), 1,
            ["Main Blade", "Passage HUB", "Passage SHROUD", "Passage OUTFLOW",
                "INFLOW Passage"],
            7),
        ("STAR_R1", joinpath("STARCompressor", "STARCompressor_mesh.cgns"),
            "R1.FlowpathR1", ["R1Blade", "R1Hub", "R1Shroud", "R1Inlet", "R1Outlet"], 15),
        ("STAR_S1", joinpath("STARCompressor", "STARCompressor_mesh.cgns"),
            "S1.FlowpathS1", ["S1Blade", "S1Hub", "S1Shroud", "S1Inlet", "S1Outlet"], 23)
    )
    for (label, rel, zsel, pnames, nb) in cases
        fpath = joinpath(root, rel)
        isfile(fpath) || continue
        mesh = read_mesh(CGNSReader(), fpath)
        z = get_zone(mesh, zsel)
        all(p -> haskey(z.patches, p), pnames) || continue
        ns = Set{Int}()
        tl = NTuple{3, Int}[]
        ql = NTuple{4, Int}[]
        for pn in pnames
            bp = z.patches[pn]
            for f in 1:n_faces(bp)
                v = patch_face_vertices(bp, f)
                for vi in v
                    push!(ns, vi)
                end
                length(v) == 3 && push!(tl, (v[1], v[2], v[3]))
                length(v) == 4 && push!(ql, (v[1], v[2], v[3], v[4]))
            end
        end
        s2v = sort!(collect(ns))
        v2s = Dict{Int, Int}(vi => si for (si, vi) in enumerate(s2v))
        xs0 = z.coords[:, s2v]
        tris = Matrix{Int}(undef, 3, length(tl))
        for (f, t) in enumerate(tl)
            tris[:, f] .= (v2s[t[1]], v2s[t[2]], v2s[t[3]])
        end
        quads = Matrix{Int}(undef, 4, length(ql))
        for (f, q) in enumerate(ql)
            quads[:, f] .= (v2s[q[1]], v2s[q[2]], v2s[q[3]], v2s[q[4]])
        end
        areas = zeros(size(xs0, 2))
        norms = fill(SVector(0.0, 0.0, 0.0), size(xs0, 2))
        compute_surface_areas_and_normals!(areas, norms, xs0, tris, quads)
        sym = RotationalPeriodicity(SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 1.0), nb)
        _bench_case(label, xs0, areas, z.coords, s2v, sym, error_tol, leaf_size)
    end
    return nothing
end

function main()
    sizes, run_showcase, error_tol, leaf_size = _parse_cli_args(ARGS)
    @printf("==> MeshAmoeba IDWarp Benchmark | threads=%d | error_tol=%.1e | leaf_size=%d\n",
        Threads.nthreads(), error_tol, leaf_size)
    flush(stdout)
    @printf("==> Starting synthetic cases (%s)...\n", join(sizes, ","))
    flush(stdout)
    for n_vol in sizes
        x_surf0, areas, x_vol0 = _synthetic_surface_and_volume(n_vol)
        _bench_case(
            "synth_$(n_vol)", x_surf0, areas, x_vol0,
            zeros(Int, size(x_surf0, 2)), NoSymmetry{3}(), error_tol, leaf_size
        )
    end
    if run_showcase
        _run_showcase_benchmarks(error_tol, leaf_size)
    end
    return nothing
end

main()
