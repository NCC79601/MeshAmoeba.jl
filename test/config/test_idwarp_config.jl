using Test
using YAML
using MeshAmoeba

@testset "IDWarp YAML Configuration" begin
    @testset "Absent Section & Defaults (Backward Compatibility)" begin
        @test parse_idwarp_config(Dict{String, Any}()) === nothing

        cfg = parse_idwarp_config(Dict{String, Any}("idwarp" => Dict{String, Any}()))
        @test cfg isa IDWarpConfig{Float64}
        @test cfg.rotation_extractor === :procrustes
        @test cfg.a_exp == 3.0
        @test cfg.b_exp == 5.0
        @test cfg.alpha == 0.25
        @test cfg.l_def_factor == 1.0
        @test cfg.leaf_size == 16
        @test cfg.error_tol == 5.0e-2
        @test cfg.pushup_mode === :area_weighted
        @test cfg.n_chunks == 0
        @test cfg.endwall_follow === nothing

        opts = build_idwarp_options(cfg)
        @test opts isa IDWarpOptions{Float64}
        @test build_rotation_extractor(cfg) isa ProcrustesRotationExtractor
    end

    @testset "Full Round-Trip with Endwall Following" begin
        raw = YAML.load("""
        idwarp:
          rotation_extractor: rodrigues
          a_exp: 2.5
          b_exp: 4.5
          alpha: 0.30
          l_def_factor: 1.2
          leaf_size: 16
          error_tol: 5.0e-4
          pushup_mode: unweighted
          n_chunks: auto
          endwall_follow:
            mode: idw_2d
            metric: conformal
            local_rotation_2d: true
            alpha_2d: 0.18
            freeze_u_on_patches: [INLET, OUTLET]
            freeze_theta_on_patches: [MIXING]
        """)
        cfg = parse_idwarp_config(raw)
        @test cfg.rotation_extractor === :rodrigues
        @test cfg.pushup_mode === :unweighted
        @test cfg.n_chunks == 0
        @test cfg.leaf_size == 16
        @test cfg.endwall_follow isa EndwallFollowConfig{Float64}
        @test cfg.endwall_follow.metric === :conformal
        @test cfg.endwall_follow.freeze_u_on_patches == ["INLET", "OUTLET"]
        @test cfg.endwall_follow.freeze_theta_on_patches == ["MIXING"]

        opts = build_idwarp_options(cfg)
        @test opts.a_exp == 2.5 && opts.b_exp == 4.5 && opts.alpha == 0.30
        @test build_rotation_extractor(cfg) isa RodriguesRotationExtractor
    end

    @testset "Backward Compatibility Across All Example Configs" begin
        ex_dir = joinpath(@__DIR__, "..", "..", "examples")
        n_checked = 0
        for entry in readdir(ex_dir; join = true)
            cfg_path = joinpath(entry, "config.yml")
            if isfile(cfg_path)
                raw = YAML.load_file(cfg_path)
                @test parse_idwarp_config(raw) === nothing
                n_checked += 1
            end
        end
        @test n_checked >= 9
    end

    @testset "Strict Unknown-Key & Validation Errors" begin
        @test_throws ConfigError parse_idwarp_config(Dict("idwarp" => "bad"))
        @test_throws ConfigError parse_idwarp_config(Dict("idwarp" => Dict("bogus" => 1)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("rotation_extractor" => "unknown")))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("pushup_mode" => "harmonic")))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("a_exp" => 5.0, "b_exp" => 3.0)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("alpha" => 1.5)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("error_tol" => -1e-3)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("n_chunks" => -2)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("endwall_follow" => Dict("bogus" => true))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("endwall_follow" => Dict("metric" => "geodesic"))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("endwall_follow" => Dict("mode" => "invalid"))))
    end

    @testset "Endwall freeze_u_on_patches load_config Regression" begin
        mktempdir() do dir
            valid_yml = joinpath(dir, "valid.yml")
            write(
                valid_yml,
                """
                metadata:
                  name: ew_reg
                  schema_version: 1
                mesh:
                  name: m1
                  cgns_zone: Z1
                  reader:
                    type: cgns
                    path: dummy.cgns
                    unit: m
                  patches:
                    inlet:
                      role: fixed
                    blade:
                      role: moving
                idwarp:
                  endwall_follow:
                    mode: idw_2d
                    freeze_u_on_patches: [inlet]
                """
            )
            cfg = load_config(valid_yml)
            @test cfg.idwarp !== nothing
            @test cfg.idwarp.endwall_follow.freeze_u_on_patches == ["inlet"]

            bad_yml = joinpath(dir, "bad.yml")
            write(
                bad_yml,
                replace(read(valid_yml, String),
                    "freeze_u_on_patches: [inlet]" => "freeze_u_on_patches: [missing_patch]")
            )
            @test_throws ConfigError load_config(bad_yml)
        end
    end
end
