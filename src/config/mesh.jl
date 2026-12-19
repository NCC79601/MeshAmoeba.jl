"""
    CGNSReader()

Unstructured HDF5 CGNS mesh reader (`config_name = "cgns"`).
"""
struct CGNSReader <: AbstractMeshReader end
config_name(::Type{CGNSReader}) = "cgns"
from_config(::Type{CGNSReader}, ::AbstractDict) = CGNSReader()

"""
    CGNSOverwriteWriter()

Lossless CGNS writer that copies the baseline file and overwrites `GridCoordinates`
(`config_name = "cgns_overwrite"`).
"""
struct CGNSOverwriteWriter <: AbstractMeshWriter end
config_name(::Type{CGNSOverwriteWriter}) = "cgns_overwrite"
from_config(::Type{CGNSOverwriteWriter}, ::AbstractDict) = CGNSOverwriteWriter()

"""
    CartesianCoordSystem()

Standard global Cartesian coordinate system (`config_name = "cartesian"`).
"""
struct CartesianCoordSystem <: AbstractCoordinateSystem end
config_name(::Type{CartesianCoordSystem}) = "cartesian"
from_config(::Type{CartesianCoordSystem}, ::AbstractDict) = CartesianCoordSystem()

"""
    CylindricalCoordSystem(origin::SVector{3, Float64}, axis::SVector{3, Float64})

Cylindrical coordinate system defined by rotation `origin` and unit `axis`
(`config_name = "cylindrical"`).
"""
struct CylindricalCoordSystem <: AbstractCoordinateSystem
    origin::SVector{3, Float64}
    axis::SVector{3, Float64}
end

config_name(::Type{CylindricalCoordSystem}) = "cylindrical"

function from_config(::Type{CylindricalCoordSystem}, d::AbstractDict)
    origin = _parse_vec3(
        get(d, "origin", [0.0, 0.0, 0.0]), "mesh.coordinate_system.origin"
    )
    axis_raw = _parse_vec3(
        get(d, "axis", [0.0, 0.0, 1.0]), "mesh.coordinate_system.axis"
    )
    nrm = norm(axis_raw)
    nrm > 0 || throw(ConfigError("`mesh.coordinate_system.axis` must be non-zero."))
    return CylindricalCoordSystem(origin, axis_raw / nrm)
end

function validate_component(cs::CylindricalCoordSystem, ctx::AbstractString = "")
    isapprox(norm(cs.axis), 1.0; atol = 1.0e-12) ||
        throw(ConfigError("$(ctx): cylindrical axis must be a unit vector."))
    return nothing
end

"""
    NoPeriodicity()

Marker configuration indicating no periodic boundary conditions in a zone
(`config_name = "none"`).
"""
struct NoPeriodicity <: AbstractPeriodicityConfig end
config_name(::Type{NoPeriodicity}) = "none"
from_config(::Type{NoPeriodicity}, ::AbstractDict) = NoPeriodicity()

"""
    RotationalPeriodicityConfig(n_blades::Int)

Rotational periodicity specification with blade count `n_blades` around the global
coordinate axis (`config_name = "rotational"`).
"""
struct RotationalPeriodicityConfig <: AbstractPeriodicityConfig
    n_blades::Int
end

config_name(::Type{RotationalPeriodicityConfig}) = "rotational"

function from_config(::Type{RotationalPeriodicityConfig}, d::AbstractDict)
    n_blades = _parse_int(
        _require_key(d, "n_blades", "periodicity"), "periodicity.n_blades"
    )
    return RotationalPeriodicityConfig(n_blades)
end

function validate_component(p::RotationalPeriodicityConfig, ctx::AbstractString = "")
    p.n_blades >= 2 || throw(ConfigError("$(ctx): `n_blades` must be >= 2."))
    return nothing
end

"""
    TranslationalPeriodicityConfig(pitch_vector::SVector{3, Float64}, window_periods::Int)

Translational periodicity specification with `pitch_vector` and compact support span
`window_periods` (`config_name = "translational"`).
"""
struct TranslationalPeriodicityConfig <: AbstractPeriodicityConfig
    pitch_vector::SVector{3, Float64}
    window_periods::Int
end

config_name(::Type{TranslationalPeriodicityConfig}) = "translational"

function from_config(::Type{TranslationalPeriodicityConfig}, d::AbstractDict)
    pitch = _parse_vec3(
        _require_key(d, "pitch_vector", "periodicity"), "periodicity.pitch_vector"
    )
    window_periods = _optional_int(d, "window_periods", 3, "periodicity.window_periods")
    return TranslationalPeriodicityConfig(pitch, window_periods)
end

function validate_component(p::TranslationalPeriodicityConfig, ctx::AbstractString = "")
    norm(p.pitch_vector) > 0 ||
        throw(ConfigError("$(ctx): `pitch_vector` must have non-zero magnitude."))
    p.window_periods >= 1 ||
        throw(ConfigError("$(ctx): `window_periods` must be >= 1."))
    return nothing
end

const _VALID_PATCH_ROLES = (:moving, :fixed, :free, :periodic, :symmetry)

"""
    PatchConfig(name::String, cgns_patch::String, role::Symbol, partner::String)
    PatchConfig(name::String, role::Symbol, partner::String)

Boundary patch deformation role (`:moving`, `:fixed`, `:free`, `:periodic`, or `:symmetry`),
optional source `cgns_patch` name for aliasing long or truncated CGNS patch names, and
optional periodic `partner` name (referencing the configured alias `name`).
"""
struct PatchConfig
    name::String
    cgns_patch::String
    role::Symbol
    partner::String
end

function PatchConfig(name::String, role::Symbol, partner::String)
    PatchConfig(
        name, "", role, partner
    )
end

"""
    source_patch_name(p::PatchConfig) -> String

Return the source CGNS patch name for `p`: `p.cgns_patch` when non-empty, otherwise
`p.name`.
"""
@inline source_patch_name(p::PatchConfig)::String = isempty(p.cgns_patch) ? p.name :
                                                    p.cgns_patch

function _parse_patches(raw, ctx::AbstractString)::Vector{PatchConfig}
    raw === nothing && return PatchConfig[]
    raw isa AbstractDict ||
        throw(ConfigError("Expected a YAML mapping for `$(ctx).patches`."))
    patches = PatchConfig[]
    for key in sort!(collect(keys(raw)))
        pname = String(key)
        entry = raw[key]
        entry isa AbstractDict ||
            throw(ConfigError("Expected a YAML mapping for patch `$pname` in `$(ctx)`."))
        cgns_patch = _optional_string(entry, "cgns_patch", "")
        role_str = lowercase(
            strip(String(_require_key(entry, "role", "$(ctx).patches.$(pname)")))
        )
        role = Symbol(role_str)
        role in _VALID_PATCH_ROLES || throw(
            ConfigError(
            "Invalid role \"$role_str\" for patch `$pname`. Supported: $(_VALID_PATCH_ROLES)."
        )
        )
        partner = _optional_string(entry, "partner", "")
        push!(patches, PatchConfig(pname, cgns_patch, role, partner))
    end
    return patches
end

"""
    SymmetryPlaneConfig(name, origin, normal, patches)

Planar reflection symmetry specification with plane `origin`, unit `normal`, and
associated boundary `patches`.
"""
struct SymmetryPlaneConfig
    name::String
    origin::SVector{3, Float64}
    normal::SVector{3, Float64}
    patches::Vector{String}
end

function _parse_symmetry_planes(raw, ctx::AbstractString)::Vector{SymmetryPlaneConfig}
    raw === nothing && return SymmetryPlaneConfig[]
    raw isa AbstractVector ||
        throw(ConfigError("Expected a YAML sequence for `$(ctx).symmetry_planes`."))
    planes = SymmetryPlaneConfig[]
    for (idx, item) in enumerate(raw)
        item isa AbstractDict || throw(
            ConfigError("Expected a mapping in `$(ctx).symmetry_planes[$idx]`.")
        )
        name = String(strip(String(_require_key(item, "name", "$(ctx).symmetry_planes[$idx]"))))
        origin = _parse_vec3(
            get(item, "origin", [0.0, 0.0, 0.0]), "$(ctx).symmetry_planes[$idx].origin"
        )
        normal_raw = _parse_vec3(
            _require_key(item, "normal", "$(ctx).symmetry_planes[$idx]"),
            "$(ctx).symmetry_planes[$idx].normal"
        )
        nrm = norm(normal_raw)
        nrm > 0 ||
            throw(ConfigError("Symmetry plane `$name` normal vector must be non-zero."))
        patches = if haskey(item, "patches") && item["patches"] !== nothing
            _parse_string_vec(item["patches"], "$(ctx).symmetry_planes[$idx].patches")
        else
            String[]
        end
        push!(planes, SymmetryPlaneConfig(name, origin, normal_raw / nrm, patches))
    end
    return planes
end

"""
    MeshZoneConfig

Configuration for a single unstructured mesh zone, including file source, unit scaling,
patch roles, periodicity, and symmetry planes.
"""
struct MeshZoneConfig
    name::String
    cgns_zone::String
    reader::AbstractMeshReader
    mesh_file::String
    unit_scale::Float64
    patches::Vector{PatchConfig}
    periodicity::AbstractPeriodicityConfig
    symmetry_planes::Vector{SymmetryPlaneConfig}
end

function _parse_reader_spec(
        rd, base_dir::AbstractString,
        ctx::AbstractString
)::Tuple{AbstractMeshReader, String, Float64}
    rd isa AbstractDict || throw(ConfigError("Expected mapping for `$(ctx).reader`."))
    rtype = String(strip(String(_require_key(rd, "type", "$(ctx).reader"))))
    robj = _parse_component(AbstractMeshReader, rtype, rd; field = "$(ctx).reader.type")
    raw_path = String(strip(String(_require_key(rd, "path", "$(ctx).reader"))))
    mpath = isabspath(raw_path) ? raw_path : normpath(joinpath(base_dir, raw_path))
    unit_str = _optional_string(rd, "unit", "m")
    return robj, mpath, _unit_to_meters(unit_str)
end

function _parse_zone_config(
        d::AbstractDict;
        base_dir::AbstractString,
        default_name::AbstractString,
        default_reader::Union{Nothing, AbstractMeshReader} = nothing,
        default_file::AbstractString = "",
        default_scale::Float64 = 1.0,
        ctx::AbstractString = "mesh"
)::MeshZoneConfig
    name = _optional_string(d, "name", default_name)
    cgns_zone = _optional_string(d, "cgns_zone", "")

    reader, mesh_file, unit_scale = if haskey(d, "reader") && d["reader"] !== nothing
        _parse_reader_spec(d["reader"], base_dir, ctx)
    elseif default_reader !== nothing && !isempty(default_file)
        (default_reader, String(default_file), default_scale)
    else
        throw(ConfigError("Missing `reader` specification in `$ctx`."))
    end

    patches = _parse_patches(get(d, "patches", nothing), ctx)
    periodicity = if haskey(d, "periodicity") && d["periodicity"] !== nothing
        pd = d["periodicity"]
        pd isa AbstractDict ||
            throw(ConfigError("Expected mapping for `$(ctx).periodicity`."))
        ptype = String(strip(String(_require_key(pd, "type", "$(ctx).periodicity"))))
        _parse_component(
            AbstractPeriodicityConfig, ptype, pd; field = "$(ctx).periodicity.type"
        )
    else
        NoPeriodicity()
    end
    sym_planes = _parse_symmetry_planes(get(d, "symmetry_planes", nothing), ctx)

    return MeshZoneConfig(
        name, cgns_zone, reader, mesh_file, unit_scale, patches, periodicity, sym_planes
    )
end

function validate_component(z::MeshZoneConfig, ctx::AbstractString = "")
    isempty(z.name) && throw(ConfigError("$(ctx): zone name must not be empty."))
    z.unit_scale > 0 || throw(ConfigError("$(ctx): `unit_scale` must be > 0."))
    validate_component(z.periodicity, "$(ctx).periodicity")

    patch_map = Dict{String, PatchConfig}()
    seen_sources = Dict{String, String}()
    for p in z.patches
        haskey(patch_map, p.name) &&
            throw(ConfigError("$(ctx): duplicate patch `$(p.name)`."))
        patch_map[p.name] = p
        src_name = source_patch_name(p)
        if haskey(seen_sources, src_name)
            throw(
                ConfigError(
                "$(ctx): duplicate source CGNS patch `$src_name` mapped by `$(seen_sources[src_name])` and `$(p.name)`."
            )
            )
        end
        seen_sources[src_name] = p.name
    end

    n_periodic = 0
    for p in z.patches
        if p.role == :periodic
            n_periodic += 1
            isempty(p.partner) &&
                throw(ConfigError("$(ctx): periodic patch `$(p.name)` requires `partner`."))
            p.partner != p.name || throw(
                ConfigError("$(ctx): periodic patch `$(p.name)` cannot partner with itself.")
            )
            haskey(patch_map, p.partner) || throw(
                ConfigError(
                "$(ctx): periodic patch `$(p.name)` references missing partner `$(p.partner)`."
            )
            )
            partner_cfg = patch_map[p.partner]
            partner_cfg.role == :periodic || throw(
                ConfigError(
                "$(ctx): partner `$(p.partner)` of `$(p.name)` must have role `periodic`."
            )
            )
            partner_cfg.partner == p.name || throw(
                ConfigError(
                "$(ctx): periodic pairing between `$(p.name)` and `$(p.partner)` is not symmetric."
            )
            )
        elseif !isempty(p.partner)
            throw(
                ConfigError(
                "$(ctx): non-periodic patch `$(p.name)` must not specify `partner`."
            )
            )
        end
    end

    if n_periodic > 0 && z.periodicity isa NoPeriodicity
        throw(
            ConfigError(
            "$(ctx): `periodic` patches configured without a `periodicity` specification."
        )
        )
    elseif n_periodic == 0 && !(z.periodicity isa NoPeriodicity)
        throw(
            ConfigError(
            "$(ctx): `periodicity` configured without any patches of role `periodic`."
        )
        )
    end

    length(z.symmetry_planes) <= 3 ||
        throw(ConfigError("$(ctx): at most 3 orthogonal symmetry planes are supported."))
    seen_planes = Set{String}()
    seen_sym_patches = Set{String}()
    for (i, sp) in enumerate(z.symmetry_planes)
        isempty(sp.name) &&
            throw(ConfigError("$(ctx): symmetry plane name must not be empty."))
        sp.name in seen_planes &&
            throw(ConfigError("$(ctx): duplicate symmetry plane name `$(sp.name)`."))
        push!(seen_planes, sp.name)
        isapprox(norm(sp.normal), 1.0; atol = 1.0e-12) || throw(
            ConfigError("$(ctx): symmetry plane `$(sp.name)` normal must be a unit vector.")
        )
        for j in 1:(i - 1)
            sp_prev = z.symmetry_planes[j]
            abs(dot(sp.normal, sp_prev.normal)) <= 1.0e-12 || throw(
                ConfigError(
                "$(ctx): symmetry planes `$(sp_prev.name)` and `$(sp.name)` must be mutually orthogonal."
            )
            )
        end
        for pname in sp.patches
            haskey(patch_map, pname) || throw(
                ConfigError(
                "$(ctx): symmetry plane `$(sp.name)` references unknown patch `$pname`."
            )
            )
            patch_map[pname].role == :symmetry || throw(
                ConfigError(
                "$(ctx): patch `$pname` in symmetry plane `$(sp.name)` must have role `symmetry`."
            )
            )
            pname in seen_sym_patches && throw(
                ConfigError(
                "$(ctx): symmetry patch `$pname` is assigned to multiple symmetry planes."
            )
            )
            push!(seen_sym_patches, pname)
        end
    end
    return nothing
end

"""
    MeshConfig(coordinate_system::AbstractCoordinateSystem, zones::Vector{MeshZoneConfig})

Top-level mesh configuration containing coordinate system and one or more unstructured
zone specifications.
"""
struct MeshConfig
    coordinate_system::AbstractCoordinateSystem
    zones::Vector{MeshZoneConfig}
end

function MeshConfig(d::AbstractDict; base_dir::AbstractString = pwd())
    cs = if haskey(d, "coordinate_system") && d["coordinate_system"] !== nothing
        csd = d["coordinate_system"]
        csd isa AbstractDict ||
            throw(ConfigError("Expected mapping for `mesh.coordinate_system`."))
        ctype = String(strip(String(_require_key(csd, "type", "mesh.coordinate_system"))))
        _parse_component(
            AbstractCoordinateSystem, ctype, csd; field = "mesh.coordinate_system.type"
        )
    else
        CartesianCoordSystem()
    end

    zones = MeshZoneConfig[]
    if haskey(d, "zones") && d["zones"] !== nothing
        zlist = d["zones"]
        zlist isa AbstractVector ||
            throw(ConfigError("Expected sequence for `mesh.zones`."))
        isempty(zlist) && throw(ConfigError("`mesh.zones` must not be empty."))

        default_reader = nothing
        default_file = ""
        default_scale = 1.0
        if haskey(d, "reader") && d["reader"] !== nothing
            default_reader, default_file, default_scale = _parse_reader_spec(
                d["reader"], base_dir, "mesh"
            )
        end

        for (idx, zraw) in enumerate(zlist)
            zraw isa AbstractDict ||
                throw(ConfigError("Expected mapping for `mesh.zones[$idx]`."))
            push!(
                zones,
                _parse_zone_config(
                    zraw;
                    base_dir = base_dir,
                    default_name = "zone_$idx",
                    default_reader = default_reader,
                    default_file = default_file,
                    default_scale = default_scale,
                    ctx = "mesh.zones[$idx]"
                )
            )
        end
    else
        push!(
            zones,
            _parse_zone_config(
                d;
                base_dir = base_dir,
                default_name = "zone_1",
                ctx = "mesh"
            )
        )
    end
    return MeshConfig(cs, zones)
end

function validate_component(mc::MeshConfig, ctx::AbstractString = "")
    validate_component(mc.coordinate_system, "$(ctx).coordinate_system")
    isempty(mc.zones) && throw(ConfigError("$(ctx): at least one mesh zone is required."))
    seen = Set{String}()
    file_zones = Dict{String, Vector{String}}()
    for (idx, z) in enumerate(mc.zones)
        z.name in seen &&
            throw(ConfigError("$(ctx): duplicate zone name `$(z.name)`."))
        push!(seen, z.name)
        validate_component(z, "$(ctx).zones[$idx]")
        if z.periodicity isa RotationalPeriodicityConfig &&
           !(mc.coordinate_system isa CylindricalCoordSystem)
            throw(
                ConfigError(
                "$(ctx).zones[$idx]: `rotational` periodicity requires `mesh.coordinate_system.type: cylindrical`."
            )
            )
        end
        push!(get!(file_zones, abspath(z.mesh_file), String[]), z.cgns_zone)
    end
    for (mfile, cgns_names) in file_zones
        length(cgns_names) > 1 || continue
        any(isempty, cgns_names) && throw(
            ConfigError(
            "$(ctx): multiple zones referencing `$mfile` must each specify `cgns_zone`."
        )
        )
        length(unique(cgns_names)) == length(cgns_names) || throw(
            ConfigError(
            "$(ctx): duplicate `cgns_zone` entries referencing `$mfile`."
        )
        )
    end
    return nothing
end
