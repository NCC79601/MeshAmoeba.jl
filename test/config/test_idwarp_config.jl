using Test
using YAML
using MeshAmoeba

@testset "IDWarp & Post-Smoothing YAML Configuration" begin
    @testset "Absent Section & Defaults" begin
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
        @test cfg.post_smoothing isa PostSmoothingConfig{Float64}
        @test !cfg.post_smoothing.enabled
        @test cfg.post_smoothing.target_scaled_jacobian == 0.10
        @test cfg.post_smoothing.bl_weight == 1.0
        @test cfg.post_smoothing.untangle_weight == 100.0
        @test cfg.post_smoothing.grad_tol == 1.0e-8
        @test cfg.post_smoothing.max_newton_iter == 50
        @test isempty(cfg.post_smoothing.wall_patches)

        opts = build_idwarp_options(cfg)
        @test opts isa IDWarpOptions{Float64}
        ps_opts = build_post_smoothing_options(cfg)
        @test ps_opts isa PostSmoothingOptions{Float64}
        @test !ps_opts.enabled
        @test build_rotation_extractor(cfg) isa ProcrustesRotationExtractor
    end

    @testset "Full Round-Trip with Post-Smoothing" begin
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
          post_smoothing:
            enabled: true
            target_scaled_jacobian: 0.12
            bl_weight: 2.0
            untangle_weight: 250.0
            grad_tol: 1.0e-9
            max_newton_iter: 40
            wall_patches:
              - "R1:Blade"
              - "R1:Hub"
        """)
        cfg = parse_idwarp_config(raw)
        @test cfg.rotation_extractor === :rodrigues
        @test cfg.pushup_mode === :unweighted
        @test cfg.n_chunks == 0
        @test cfg.post_smoothing.enabled == true
        @test cfg.post_smoothing.target_scaled_jacobian == 0.12
        @test cfg.post_smoothing.bl_weight == 2.0
        @test cfg.post_smoothing.untangle_weight == 250.0
        @test cfg.post_smoothing.grad_tol == 1.0e-9
        @test cfg.post_smoothing.max_newton_iter == 40
        @test cfg.post_smoothing.wall_patches == ["R1:Blade", "R1:Hub"]

        d = MeshAmoeba._idwarp_to_dict(cfg)
        @test haskey(d, "post_smoothing")
        @test d["post_smoothing"]["enabled"] == true
        @test d["post_smoothing"]["wall_patches"] == ["R1:Blade", "R1:Hub"]

        ps_opts = build_post_smoothing_options(cfg)
        @test ps_opts.enabled && ps_opts.max_newton_iter == 40

        cfg_def = parse_idwarp_config(Dict{String, Any}("idwarp" => Dict{String, Any}()))
        @test !haskey(MeshAmoeba._idwarp_to_dict(cfg_def), "post_smoothing")
    end

    @testset "Example Configs Compatibility" begin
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

    @testset "Strict Unknown-Key, Legacy Removal & Validation Errors" begin
        @test_throws ConfigError parse_idwarp_config(Dict("idwarp" => "bad"))
        @test_throws ConfigError parse_idwarp_config(Dict("idwarp" => Dict("bogus" => 1)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("endwall_follow" => Dict("mode" => "idw_2d"))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("rotation_extractor" => "unknown")))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("pushup_mode" => "harmonic")))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("a_exp" => 5.0, "b_exp" => 3.0)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("alpha" => 1.5)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("error_tol" => -1.0e-3)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("n_chunks" => -2)))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("post_smoothing" => Dict("bogus" => true))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" =>
            Dict("post_smoothing" => Dict("target_scaled_jacobian" => 1.2))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("post_smoothing" => Dict("bl_weight" => -1.0))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("post_smoothing" => Dict("untangle_weight" => -1.0))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("post_smoothing" => Dict("grad_tol" => 0.0))))
        @test_throws ConfigError parse_idwarp_config(
            Dict("idwarp" => Dict("post_smoothing" => Dict("max_newton_iter" => 0))))
    end
end
