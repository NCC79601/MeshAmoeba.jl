"""
Runnable Sprint 01 end-to-end smoke example for `SimpleEllipsoid`.

Demonstrates:
    load_config -> read_mesh -> validate_mesh_topology -> compute_mesh_quality -> write_mesh
"""

using MeshAmoeba

function main()
    cfg_path = joinpath(@__DIR__, "config.yml")
    cfg = load_config(cfg_path)
    println("Loaded config: $(cfg.metadata.name) (zones=$(length(cfg.mesh.zones)))")

    mesh = read_mesh(cfg)
    pnames = sort!(collect(keys(get_zone(mesh, 1).patches)))
    println(
        "Read mesh: $(total_nodes(mesh)) nodes, $(total_cells(mesh)) cells, " *
        "patches=$(pnames)"
    )

    topo_reports = validate_mesh_topology(mesh)
    for rep in topo_reports
        println(
            "Topology [$(rep.zone_name)]: conformal=$(rep.is_conformal), " *
            "exterior_faces=$(rep.n_exterior_faces), " *
            "uncovered=$(rep.n_uncovered_exterior_faces), " *
            "nonconformal=$(rep.n_nonconformal_faces)"
        )
        rep.is_conformal || error("Topology validation failed for zone `$(rep.zone_name)`.")
    end

    qual_reports = compute_mesh_quality(mesh)
    for rep in qual_reports
        println(
            "Quality  [$(rep.zone_name)]: valid=$(is_valid_quality(rep)), " *
            "min_vol=$(rep.min_volume), min_sj=$(rep.min_scaled_jacobian), " *
            "min_ang=$(rep.min_angle_deg) deg, " *
            "n_inverted=$(rep.n_inverted), n_neg_sj=$(rep.n_negative_jacobian)"
        )
        is_valid_quality(rep) ||
            error("Quality validation failed for zone `$(rep.zone_name)`.")
    end

    mktempdir() do tmpdir
        out_path = joinpath(tmpdir, cfg.output.cgns_filename)
        write_mesh(cfg, mesh; dst_path = out_path)
        isfile(out_path) || error("Expected CGNS output file was not written: $out_path")
        println("Wrote CGNS mesh to temporary path: $out_path ($(filesize(out_path)) bytes)")
    end

    println("SimpleEllipsoid smoke test PASSED.")
    return nothing
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
