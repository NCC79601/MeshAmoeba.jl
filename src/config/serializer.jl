@inline _ser_path(p::AbstractString, base_dir::AbstractString) = (!isempty(base_dir) &&
                                                                  isabspath(p)) ?
                                                                 relpath(p, base_dir) :
                                                                 String(p)

function _unit_scale_to_name(scale::Float64)::String
    for (u, f) in (("m", 1.0), ("cm", 1.0e-2), ("mm", 1.0e-3), ("in", 0.0254))
        isapprox(scale, f; rtol = 1.0e-12, atol = 0.0) && return u
    end
    throw(
        ConfigError(
        "Unrecognized `unit_scale` ($scale); expected one of m (1.0), cm (1e-2), mm (1e-3), in (0.0254)."
    )
    )
end

function _mat_cols_to_rows(m::Matrix{Float64})::Vector{Vector{Float64}}
    return [Float64[m[r, c] for r in axes(m, 1)] for c in axes(m, 2)]
end

function _zone_to_dict(z::MeshZoneConfig, base_dir::AbstractString)::Dict{String, Any}
    patches = Dict{String, Any}()
    for p in z.patches
        pd = Dict{String, Any}("role" => string(p.role))
        if !isempty(p.cgns_atoms)
            pd["cgns_atoms"] = [begin
                                    ad = Dict{String, Any}(
                                        "include" => copy(a.include_all)
                                    )
                                    !isempty(a.exclude_any) &&
                                        (ad["exclude"] = copy(a.exclude_any))
                                    ad
                                end
                                for a in p.cgns_atoms]
        elseif length(p.cgns_patches) > 1
            pd["cgns_patches"] = copy(p.cgns_patches)
        elseif !isempty(p.cgns_patch)
            pd["cgns_patch"] = p.cgns_patch
        end
        !isempty(p.partner) && (pd["partner"] = p.partner)
        patches[p.name] = pd
    end
    d = Dict{String, Any}(
        "name" => z.name,
        "reader" => Dict{String, Any}(
            "type" => config_name(typeof(z.reader)),
            "path" => _ser_path(z.mesh_file, base_dir),
            "unit" => _unit_scale_to_name(z.unit_scale)
        ),
        "patches" => patches
    )
    !isempty(z.cgns_zone) && (d["cgns_zone"] = z.cgns_zone)
    per = z.periodicity
    if per isa RotationalPeriodicityConfig
        d["periodicity"] = Dict{String, Any}(
            "type" => "rotational", "n_blades" => per.n_blades
        )
    elseif per isa TranslationalPeriodicityConfig
        d["periodicity"] = Dict{String, Any}(
            "type" => "translational",
            "pitch_vector" => collect(per.pitch_vector),
            "window_periods" => per.window_periods
        )
    elseif !(per isa NoPeriodicity)
        throw(ConfigError("Unsupported periodicity config type: $(typeof(per))."))
    end
    if !isempty(z.symmetry_planes)
        d["symmetry_planes"] = [begin
                                    sd = Dict{String, Any}(
                                        "name" => sp.name,
                                        "origin" => collect(sp.origin),
                                        "normal" => collect(sp.normal)
                                    )
                                    !isempty(sp.patches) &&
                                        (sd["patches"] = copy(sp.patches))
                                    sd
                                end
                                for sp in z.symmetry_planes]
    end
    return d
end

function _mesh_to_dict(mc::MeshConfig, base_dir::AbstractString)::Dict{String, Any}
    cs_obj = mc.coordinate_system
    cs = if cs_obj isa CartesianCoordSystem
        Dict{String, Any}("type" => "cartesian")
    elseif cs_obj isa CylindricalCoordSystem
        Dict{String, Any}(
            "type" => "cylindrical",
            "origin" => collect(cs_obj.origin),
            "axis" => collect(cs_obj.axis)
        )
    else
        throw(ConfigError("Unsupported coordinate system: $(typeof(cs_obj))."))
    end
    if length(mc.zones) == 1
        d = _zone_to_dict(mc.zones[1], base_dir)
        d["coordinate_system"] = cs
        return d
    end
    return Dict{String, Any}(
        "coordinate_system" => cs,
        "zones" => [_zone_to_dict(z, base_dir) for z in mc.zones]
    )
end

function _output_to_dict(out::OutputConfig, base_dir::AbstractString)::Dict{String, Any}
    return Dict{String, Any}(
        "directory" => _ser_path(out.directory, base_dir),
        "cgns_export" => Dict{String, Any}(
            "enabled" => out.cgns_export,
            "mode" => config_name(typeof(out.cgns_writer)),
            "filename" => out.cgns_filename
        ),
        "vtk_export" => Dict{String, Any}(
            "enabled" => out.vtk_export,
            "surface" => out.vtk_surface,
            "volume" => out.vtk_volume
        )
    )
end

function _ref_geom_to_vec(refs::Vector{RefGeomEntryConfig})::Vector{Dict{String, Any}}
    out = Dict{String, Any}[]
    for r in refs
        d = Dict{String, Any}("name" => r.name, "type" => string(r.kind))
        if r.kind === :point
            d["coords"] = collect(r.origin)
        elseif r.kind === :axis
            d["origin"] = collect(r.origin)
            d["direction"] = collect(r.vector)
        elseif r.kind === :plane
            d["origin"] = collect(r.origin)
            d["normal"] = collect(r.vector)
        elseif r.kind === :curve
            d["points"] = _mat_cols_to_rows(r.points)
        end
        !isempty(r.dependencies) && (d["dependencies"] = copy(r.dependencies))
        push!(out, d)
    end
    return out
end

function _ffd_to_dict(ffd::FFDConfig)::Dict{String, Any}
    cpl_map = Dict{String, NestedCouplingConfig}(c.block_name => c for c in ffd.couplings)
    blocks = Dict{String, Any}[]
    for b in ffd.blocks
        d = Dict{String, Any}(
            "name" => b.name,
            "type" => string(b.kind),
            "dim" => b.dim,
            "min" => copy(b.bmin),
            "max" => copy(b.bmax),
            "n_cp" => copy(b.n_cp),
            "degrees" => copy(b.degrees),
            "clamped_faces" => [Int[p[1], p[2]] for p in b.clamped_faces]
        )
        cp = b.control_points
        if cp isa Array{Float64, 4}
            d["control_points"] = _mat_cols_to_rows(reshape(cp, b.dim, :))
        elseif cp isa Array{Float64, 3}
            d["control_points"] = _mat_cols_to_rows(reshape(cp, b.dim, :))
        elseif cp !== nothing
            throw(ConfigError("Unsupported control_points array rank: $(ndims(cp))."))
        end
        if haskey(cpl_map, b.name)
            c = cpl_map[b.name]
            !isempty(c.parent_name) && (d["parent"] = c.parent_name)
            (!isempty(c.parent_name) || c.mode !== :root) &&
                (d["nesting_mode"] = string(c.mode))
        end
        !isempty(b.target_zones) && (d["target_zones"] = copy(b.target_zones))
        !isempty(b.target_patches) && (d["target_patches"] = copy(b.target_patches))
        b.curve_type !== :bspline && (d["curve_type"] = string(b.curve_type))
        b.container_only && (d["container_only"] = true)
        push!(blocks, d)
    end
    return Dict{String, Any}("blocks" => blocks)
end

function _turbo_to_dict(tc::TurbomachineryConfig)::Dict{String, Any}
    d = Dict{String, Any}()
    tc.tip_clearance !== nothing && (d["tip_clearance"] = tc.tip_clearance)
    !isempty(tc.tip_clearance_profile) &&
        (d["tip_clearance_profile"] = copy(tc.tip_clearance_profile))
    !isempty(tc.endwall_patches) && (d["endwall_patches"] = copy(tc.endwall_patches))
    size(tc.mixing_plane_uv, 2) > 0 &&
        (d["mixing_plane_uv"] = _mat_cols_to_rows(tc.mixing_plane_uv))
    !isempty(tc.mixing_plane_patches) &&
        (d["mixing_plane_patches"] = copy(tc.mixing_plane_patches))
    !isempty(tc.hub_tip_patches) && (d["hub_tip_patches"] = copy(tc.hub_tip_patches))
    tc.hub_tip_clearance !== nothing && (d["hub_tip_clearance"] = tc.hub_tip_clearance)
    !isempty(tc.shroud_tip_patches) &&
        (d["shroud_tip_patches"] = copy(tc.shroud_tip_patches))
    tc.shroud_tip_clearance !== nothing &&
        (d["shroud_tip_clearance"] = tc.shroud_tip_clearance)
    if !isempty(tc.tip_clearances)
        d["tip_clearances"] = [Dict{String, Any}(
                                   "endwall" => string(e.endwall),
                                   "clearance" => e.clearance,
                                   "patches" => copy(e.patches)
                               ) for e in tc.tip_clearances]
    end
    tc.swirl_preconditioning && (d["swirl_preconditioning"] = true)
    return d
end

function _dvs_to_vec(dvs::Vector{DesignVarConfig})::Vector{Dict{String, Any}}
    out = Dict{String, Any}[]
    for dv in dvs
        d = Dict{String, Any}(
            "name" => dv.name,
            "type" => string(dv.kind),
            "target_indices" => copy(dv.target_indices),
            "scale" => dv.scale,
            "scale_mask" => collect(dv.scale_mask)
        )
        !isempty(dv.components) && (d["components"] = copy(dv.components))
        if !isempty(dv.ref_axis)
            d["ref_axis"] = dv.ref_axis
        else
            d["origin"] = collect(dv.origin)
            d["axis"] = collect(dv.axis)
        end
        lo, hi = dv.bounds
        if xor(isfinite(lo), isfinite(hi))
            throw(
                ConfigError(
                "Design variable `$(dv.name)` has half-infinite bounds ($lo, $hi); YAML schema requires both bounds finite or both infinite."
            )
            )
        elseif isfinite(lo) && isfinite(hi)
            d["bounds"] = [lo, hi]
        end
        push!(out, d)
    end
    return out
end

function _scs_to_vec(scs::Vector{SurfaceConstraintConfig})::Vector{Dict{String, Any}}
    out = Dict{String, Any}[]
    for sc in scs
        d = Dict{String, Any}("name" => sc.name, "type" => string(sc.kind))
        !isempty(sc.patch_names) && (d["patches"] = copy(sc.patch_names))
        !isempty(sc.src_indices) && (d["src_indices"] = copy(sc.src_indices))
        !isempty(sc.mirror_indices) && (d["mirror_indices"] = copy(sc.mirror_indices))
        !isempty(sc.clamped_indices) && (d["clamped_indices"] = copy(sc.clamped_indices))
        !isempty(sc.node_indices) && (d["node_indices"] = copy(sc.node_indices))
        if !isempty(sc.ref_plane)
            d["ref_plane"] = sc.ref_plane
        elseif sc.kind in (:mirrored_cp, :plane_projection)
            d["origin"] = collect(sc.origin)
            d["normal"] = collect(sc.normal)
        end
        push!(out, d)
    end
    return out
end

function _idwarp_to_dict(iw::IDWarpConfig)::Dict{String, Any}
    d = Dict{String, Any}(
        "rotation_extractor" => string(iw.rotation_extractor),
        "a_exp" => iw.a_exp,
        "b_exp" => iw.b_exp,
        "alpha" => iw.alpha,
        "l_def_factor" => iw.l_def_factor,
        "leaf_size" => iw.leaf_size,
        "error_tol" => iw.error_tol,
        "pushup_mode" => string(iw.pushup_mode),
        "n_chunks" => iw.n_chunks
    )
    if iw.endwall_follow !== nothing
        ef = iw.endwall_follow
        efd = Dict{String, Any}(
            "mode" => string(ef.mode),
            "metric" => string(ef.metric),
            "local_rotation_2d" => ef.local_rotation_2d,
            "alpha_2d" => ef.alpha_2d
        )
        !isempty(ef.freeze_u_on_patches) &&
            (efd["freeze_u_on_patches"] = copy(ef.freeze_u_on_patches))
        !isempty(ef.freeze_theta_on_patches) &&
            (efd["freeze_theta_on_patches"] = copy(ef.freeze_theta_on_patches))
        d["endwall_follow"] = efd
    end
    return d
end

function _constraints_to_vec(
        cs::Vector{GeometricConstraintConfig{Float64}}, base_dir::AbstractString
)::Vector{Dict{String, Any}}
    out = Dict{String, Any}[]
    for c in cs
        d = Dict{String, Any}(
            "name" => c.name,
            "type" => string(c.type),
            "surface_patches" => copy(c.surface_patches),
            "aggregation" => string(c.aggregation),
            "ks_rho" => c.ks_rho,
            "relative" => c.relative,
            "sense" => string(c.sense)
        )
        c.has_min && (d["min_value"] = c.min_value)
        c.has_max && (d["max_value"] = c.max_value)
        !isempty(c.projection_dir) && (d["projection_dir"] = copy(c.projection_dir))
        !isempty(c.grid_samples) && (d["grid_samples"] = copy(c.grid_samples))
        !isempty(c.points) && (d["points"] = [copy(p) for p in c.points])
        !isempty(c.curve_ref) && (d["curve_ref"] = c.curve_ref)
        !isempty(c.plane_ref) && (d["plane_ref"] = c.plane_ref)
        c.min_clearance > 0.0 && (d["min_clearance"] = c.min_clearance)
        if c.type === :obstacle_containment
            d["mode"] = string(c.mode)
            d["obstacle_file"] = _ser_path(c.obstacle_file, base_dir)
            d["normalize_ks"] = c.normalize_ks
            if !isempty(c.obstacle_unit)
                d["obstacle_unit"] = c.obstacle_unit
            elseif c.obstacle_scale != 1.0
                d["obstacle_scale"] = c.obstacle_scale
            end
        end
        push!(out, d)
    end
    return out
end

"""
    config_to_dict(cfg::DeformationConfig; base_dir::AbstractString = "") -> Dict{String, Any}

Serialize a validated [`DeformationConfig`](@ref) into a YAML-ready dictionary that
losslessly round-trips through [`load_config`](@ref). Optional empty sections are omitted,
and absolute paths are converted to paths relative to `base_dir` when non-empty.
"""
function config_to_dict(
        cfg::DeformationConfig; base_dir::AbstractString = ""
)::Dict{String, Any}
    meta = Dict{String, Any}(
        "name" => cfg.metadata.name,
        "schema_version" => cfg.metadata.schema_version
    )
    !isempty(cfg.metadata.description) && (meta["description"] = cfg.metadata.description)
    root = Dict{String, Any}(
        "metadata" => meta,
        "mesh" => _mesh_to_dict(cfg.mesh, base_dir),
        "output" => _output_to_dict(cfg.output, base_dir)
    )
    !isempty(cfg.ref_geom) && (root["ref_geom"] = _ref_geom_to_vec(cfg.ref_geom))
    if cfg.ffd !== nothing
        !isempty(cfg.ffd.blocks) && (root["ffd"] = _ffd_to_dict(cfg.ffd))
        cfg.ffd.turbomachinery !== nothing &&
            (root["turbomachinery"] = _turbo_to_dict(cfg.ffd.turbomachinery))
    end
    !isempty(cfg.design_variables) &&
        (root["design_variables"] = _dvs_to_vec(cfg.design_variables))
    !isempty(cfg.surface_constraints) &&
        (root["surface_constraints"] = _scs_to_vec(cfg.surface_constraints))
    cfg.idwarp !== nothing && (root["idwarp"] = _idwarp_to_dict(cfg.idwarp))
    !isempty(cfg.constraints) &&
        (root["constraints"] = _constraints_to_vec(cfg.constraints, base_dir))
    return root
end

"""
    save_config(path::AbstractString, cfg::DeformationConfig; relativize::Bool = false) -> String

Write `cfg` as a YAML file at `path` (creating parent directories as needed) and return
the normalized absolute file path. Set `relativize = true` to store file and output paths
relative to `dirname(abspath(path))`.
"""
function save_config(
        path::AbstractString, cfg::DeformationConfig; relativize::Bool = false
)::String
    abs_path = abspath(path)
    mkpath(dirname(abs_path))
    bdir = relativize ? dirname(abs_path) : ""
    YAML.write_file(abs_path, config_to_dict(cfg; base_dir = bdir))
    return abs_path
end
