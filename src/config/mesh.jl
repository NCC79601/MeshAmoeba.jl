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

const _VALID_GENERAL_PATCH_KINDS = (:wall, :boundary, :symmetry, :periodic, :internal)
const _VALID_CYL_PATCH_KINDS = (:hub, :shroud, :mixing_plane)
const _VALID_PATCH_KINDS = (
    :wall, :boundary, :symmetry, :periodic, :internal, :hub, :shroud, :mixing_plane
)
const _VALID_PATCH_MOTIONS = (:deform, :fixed, :slide, :free)
const _ALLOWED_MOTIONS_BY_KIND = Dict{Symbol, Tuple{Vararg{Symbol}}}(
    :wall => (:deform, :fixed, :free),
    :boundary => (:fixed, :slide, :free, :deform),
    :symmetry => (:slide, :fixed),
    :periodic => (:free,),
    :internal => (:free,),
    :hub => (:slide, :fixed),
    :shroud => (:slide, :fixed),
    :mixing_plane => (:slide, :fixed)
)
const _DEFAULT_MOTION_BY_KIND = Dict{Symbol, Symbol}(
    :wall => :fixed,
    :boundary => :fixed,
    :symmetry => :slide,
    :periodic => :free,
    :internal => :free,
    :hub => :slide,
    :shroud => :slide,
    :mixing_plane => :slide
)
const _PATCH_KIND_SCHEMA_INFO = (
    (
        value = :wall,
        label = "Wall",
        cylindrical_only = false,
        description = "Physical solid surface such as a blade, wing, or body. Use `deform` for surfaces driven by a 3D FFD block, `fixed` for stationary walls, or `free` for passive volume-following walls."
    ),
    (
        value = :boundary,
        label = "Boundary",
        cylindrical_only = false,
        description = "External inflow, outflow, or farfield boundary. In cylindrical coordinates use `slide` to glide azimuthally on its axisymmetric surface in Stage 1 (reducing artificial duct S-bends), or `fixed` to pin axial/swirl residuals (`du = 0, dtheta = 0`) and lock Stage-2 DOFs."
    ),
    (
        value = :symmetry,
        label = "Symmetry",
        cylindrical_only = false,
        description = "Planar symmetry boundary. Use `slide` to glide in-plane with symmetry preservation, or `fixed` to pin."
    ),
    (
        value = :periodic,
        label = "Periodic",
        cylindrical_only = false,
        description = "Matched periodic boundary paired with a partner patch and zone periodicity. Follows the interior deformation (`free`)."
    ),
    (
        value = :internal,
        label = "Internal",
        cylindrical_only = false,
        description = "Interior interface or non-boundary face zone excluded from outer surface anchoring (`free`)."
    ),
    (
        value = :hub,
        label = "Hub",
        cylindrical_only = true,
        description = "Axisymmetric inner endwall in cylindrical coordinates. Follows any bound 2D meridional FFD (and Stage-1 flowpath tangential motion); `slide` keeps endwall tangential sliding active in Stage 2 post-smoothing, whereas `fixed` locks Stage-2 DOFs (0-DOF in Stage 2)."
    ),
    (
        value = :shroud,
        label = "Shroud",
        cylindrical_only = true,
        description = "Axisymmetric outer endwall in cylindrical coordinates. Follows any bound 2D meridional FFD (and Stage-1 flowpath tangential motion); `slide` keeps endwall tangential sliding active in Stage 2 post-smoothing, whereas `fixed` locks Stage-2 DOFs (0-DOF in Stage 2)."
    ),
    (
        value = :mixing_plane,
        label = "Mixing Plane",
        cylindrical_only = true,
        description = "Axisymmetric rotor-stator interface in cylindrical coordinates. Follows any bound 2D meridional FFD; `slide` glides azimuthally in Stage 1 to reduce artificial duct S-bends and holds that station in Stage 2, whereas `fixed` pins Stage-1 swirl (`dtheta = 0`, no duct phase slide)."
    )
)
const _PATCH_MOTION_SCHEMA_INFO = (
    (
        value = :deform,
        label = "Deform (FFD)",
        description = "Prescribed surface displacement driven directly by a bound 3D FFD block."
    ),
    (
        value = :fixed,
        label = "Fixed",
        description = "Pins 3D displacement (`X = X0`) in Cartesian zones; on cylindrical flowpath zones, follows the 2D meridional `(z, r)` chart when active, pins axial/swirl residuals on `boundary`/`mixing_plane` (`du = 0, dtheta = 0`, which can induce an S-bend near swept blades), and locks Stage-2 DOFs."
    ),
    (
        value = :slide,
        label = "Slide",
        description = "Stays on its axisymmetric or planar surface with tangential freedom (`hub`/`shroud` slide in Stage 1 & Stage 2; cylindrical `mixing_plane`/`boundary` slide azimuthally in Stage 1 to reduce artificial duct S-bends and hold that station in Stage 2)."
    ),
    (
        value = :free,
        label = "Free (Volume-Follow)",
        description = "No direct boundary anchor; moves smoothly with the interior mesh deformation."
    )
)

"""
    patch_bc_schema(coord_sys::AbstractCoordinateSystem) -> Dict{String, Any}

Return the single-source-of-truth boundary-condition metadata (`kinds`, `motions`,
`allowed_motions`, and `default_motion`) filtered for `coord_sys`.
"""
function patch_bc_schema(coord_sys::AbstractCoordinateSystem)::Dict{String, Any}
    is_cyl = coord_sys isa CylindricalCoordSystem
    kinds = Dict{String, Any}[]
    allowed_motions = Dict{String, Vector{String}}()
    default_motion = Dict{String, String}()
    for info in _PATCH_KIND_SCHEMA_INFO
        (info.cylindrical_only && !is_cyl) && continue
        k = info.value
        kstr = string(k)
        push!(
            kinds,
            Dict{String, Any}(
                "value" => kstr,
                "label" => info.label,
                "description" => info.description,
                "cylindrical_only" => info.cylindrical_only
            )
        )
        m_list = Symbol[m
                        for m in _ALLOWED_MOTIONS_BY_KIND[k]
                        if !(k === :boundary && m === :slide && !is_cyl)]
        allowed_motions[kstr] = String[string(m) for m in m_list]
        default_motion[kstr] = string(_DEFAULT_MOTION_BY_KIND[k])
    end
    motions = Dict{String, Any}[Dict{String, Any}(
                                    "value" => string(m.value),
                                    "label" => m.label,
                                    "description" => m.description
                                ) for m in _PATCH_MOTION_SCHEMA_INFO]
    return Dict{String, Any}(
        "coordinate_system" => is_cyl ? "cylindrical" : "cartesian",
        "kinds" => kinds,
        "motions" => motions,
        "allowed_motions" => allowed_motions,
        "default_motion" => default_motion
    )
end
const _VALID_PATCH_ENTRY_KEYS = Set{String}([
    "kind", "motion", "partner", "cgns_patch", "cgns_patches", "cgns_atoms"
])

"""
    PatchAtomSpec(include_all::Vector{String}, exclude_any::Vector{String})

Exact Venn-partition face selector representing
`(⋂_{r ∈ include_all} r) \\ (⋃_{e ∈ exclude_any} e)` over raw CGNS boundary sections.
"""
struct PatchAtomSpec
    include_all::Vector{String}
    exclude_any::Vector{String}
end

function Base.:(==)(a::PatchAtomSpec, b::PatchAtomSpec)
    return a.include_all == b.include_all && a.exclude_any == b.exclude_any
end

function Base.hash(a::PatchAtomSpec, h::UInt)
    return hash(a.exclude_any, hash(a.include_all, hash(:PatchAtomSpec, h)))
end

"""
    PatchConfig(name, cgns_patch, kind, motion, partner, cgns_patches, cgns_atoms)

Boundary patch physical classification (`kind`: `:wall`, `:boundary`, `:symmetry`,
`:periodic`, `:internal`, and in cylindrical coordinates `:hub`, `:shroud`, `:mixing_plane`),
orthogonal kinematic behavior (`motion`: `:deform`, `:fixed`, `:slide`, `:free`),
optional source CGNS selectors (`cgns_patch`, `cgns_patches`, or `cgns_atoms`), and
optional periodic `partner` name (referencing the configured alias `name`).
"""
struct PatchConfig
    name::String
    cgns_patch::String
    kind::Symbol
    motion::Symbol
    partner::String
    cgns_patches::Vector{String}
    cgns_atoms::Vector{PatchAtomSpec}
end

"""
    is_wall_patch(p::PatchConfig) -> Bool

Return `true` when `p` is a physical wall (`:wall`, `:hub`, or `:shroud`).
"""
@inline is_wall_patch(p::PatchConfig)::Bool = p.kind in (:wall, :hub, :shroud)

"""
    is_endwall_patch(p::PatchConfig) -> Bool

Return `true` when `p` is a cylindrical endwall (`:hub` or `:shroud`).
"""
@inline is_endwall_patch(p::PatchConfig)::Bool = p.kind in (:hub, :shroud)

function Base.:(==)(a::PatchConfig, b::PatchConfig)
    return a.name == b.name && a.cgns_patch == b.cgns_patch && a.kind === b.kind &&
           a.motion === b.motion && a.partner == b.partner &&
           a.cgns_patches == b.cgns_patches && a.cgns_atoms == b.cgns_atoms
end

function Base.hash(a::PatchConfig, h::UInt)
    return hash(
        a.cgns_atoms,
        hash(
            a.cgns_patches,
            hash(
                a.partner,
                hash(
                    a.motion,
                    hash(a.kind, hash(a.cgns_patch, hash(a.name, hash(:PatchConfig, h))))
                )
            )
        )
    )
end

function PatchConfig(
        name::String, cgns_patch::String, kind::Symbol, motion::Symbol, partner::String,
        cgns_patches::Vector{String}
)
    return PatchConfig(
        name, cgns_patch, kind, motion, partner, cgns_patches, PatchAtomSpec[]
    )
end

function PatchConfig(
        name::String, cgns_patch::String, kind::Symbol, motion::Symbol,
        partner::String = ""
)
    srcs = isempty(cgns_patch) ? String[] : String[cgns_patch]
    return PatchConfig(name, cgns_patch, kind, motion, partner, srcs, PatchAtomSpec[])
end

function PatchConfig(
        name::String, kind::Symbol, motion::Symbol, partner::String = ""
)
    return PatchConfig(name, "", kind, motion, partner, String[], PatchAtomSpec[])
end

function PatchConfig(
        name::String, cgns_patches::Vector{String}, kind::Symbol, motion::Symbol,
        partner::String = ""
)
    first_src = isempty(cgns_patches) ? "" : cgns_patches[1]
    return PatchConfig(
        name, first_src, kind, motion, partner, copy(cgns_patches), PatchAtomSpec[]
    )
end

function PatchConfig(
        name::String, cgns_atoms::Vector{PatchAtomSpec}, kind::Symbol, motion::Symbol,
        partner::String = ""
)
    return PatchConfig(name, "", kind, motion, partner, String[], copy(cgns_atoms))
end

"""
    source_patch_name(p::PatchConfig) -> String

Return the primary source CGNS patch name for `p`: `p.cgns_patch` when non-empty,
otherwise `p.name`.
"""
@inline source_patch_name(p::PatchConfig)::String = isempty(p.cgns_patch) ? p.name :
                                                    p.cgns_patch

"""
    source_patch_names(p::PatchConfig) -> Vector{String}

Return all source CGNS patch names mapped to logical patch `p`: `p.cgns_patches` when
non-empty, otherwise `[source_patch_name(p)]`.
"""
function source_patch_names(p::PatchConfig)::Vector{String}
    return !isempty(p.cgns_patches) ? p.cgns_patches : String[source_patch_name(p)]
end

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
        if haskey(entry, "role")
            throw(
                ConfigError(
                "Legacy key `role` on patch `$pname` in `$(ctx)` is no longer supported; specify `kind` and `motion`."
            )
            )
        end
        _reject_unknown_keys(entry, _VALID_PATCH_ENTRY_KEYS, "$(ctx).patches.$(pname)")
        has_single = haskey(entry, "cgns_patch") && entry["cgns_patch"] !== nothing &&
                     !isempty(strip(String(entry["cgns_patch"])))
        has_multi = haskey(entry, "cgns_patches") && entry["cgns_patches"] !== nothing
        has_atoms = haskey(entry, "cgns_atoms") && entry["cgns_atoms"] !== nothing
        if (has_single + has_multi + has_atoms) > 1
            throw(
                ConfigError(
                "Patch `$pname` in `$(ctx)` may specify at most one of `cgns_patch`, `cgns_patches`, or `cgns_atoms`."
            )
            )
        end
        kind_str = lowercase(
            strip(String(_require_key(entry, "kind", "$(ctx).patches.$(pname)")))
        )
        kind = Symbol(kind_str)
        kind in _VALID_PATCH_KINDS || throw(
            ConfigError(
            "Invalid kind \"$kind_str\" for patch `$pname`. Supported: $(_VALID_PATCH_KINDS)."
        )
        )
        motion = if haskey(entry, "motion") && entry["motion"] !== nothing
            motion_str = lowercase(strip(String(entry["motion"])))
            m_sym = Symbol(motion_str)
            m_sym in _VALID_PATCH_MOTIONS || throw(
                ConfigError(
                "Invalid motion \"$motion_str\" for patch `$pname`. Supported: $(_VALID_PATCH_MOTIONS)."
            )
            )
            m_sym
        else
            _DEFAULT_MOTION_BY_KIND[kind]
        end
        allowed_m = _ALLOWED_MOTIONS_BY_KIND[kind]
        motion in allowed_m || throw(
            ConfigError(
            "Patch `$pname` in `$(ctx)` has incompatible (`kind: $kind`, `motion: $motion`). Allowed motions for `$kind`: $allowed_m."
        )
        )
        partner = _optional_string(entry, "partner", "")
        if has_atoms
            raw_atoms = entry["cgns_atoms"]
            raw_atoms isa AbstractVector || throw(
                ConfigError(
                "Expected sequence for `$(ctx).patches.$(pname).cgns_atoms`."
            )
            )
            isempty(raw_atoms) && throw(
                ConfigError("Patch `$pname` in `$(ctx)` has empty `cgns_atoms`.")
            )
            atoms = PatchAtomSpec[]
            for (ai, ra) in enumerate(raw_atoms)
                actx = "$(ctx).patches.$(pname).cgns_atoms[$ai]"
                ra isa AbstractDict || throw(ConfigError("Expected mapping for `$actx`."))
                inc = _parse_string_vec(_require_key(ra, "include", actx), "$actx.include")
                isempty(inc) && throw(ConfigError("`$actx.include` must not be empty."))
                all(s -> !isempty(strip(s)), inc) ||
                    throw(ConfigError("`$actx.include` contains an empty entry."))
                exc = if haskey(ra, "exclude") && ra["exclude"] !== nothing
                    _parse_string_vec(ra["exclude"], "$actx.exclude")
                else
                    String[]
                end
                all(s -> !isempty(strip(s)), exc) ||
                    throw(ConfigError("`$actx.exclude` contains an empty entry."))
                push!(atoms, PatchAtomSpec(inc, exc))
            end
            push!(patches, PatchConfig(pname, atoms, kind, motion, partner))
        elseif has_multi
            srcs = _parse_string_vec(
                entry["cgns_patches"], "$(ctx).patches.$(pname).cgns_patches"
            )
            isempty(srcs) && throw(
                ConfigError("Patch `$pname` in `$(ctx)` has empty `cgns_patches`.")
            )
            all(s -> !isempty(strip(s)), srcs) || throw(
                ConfigError(
                "Patch `$pname` in `$(ctx)` contains an empty entry in `cgns_patches`."
            )
            )
            length(unique(srcs)) == length(srcs) || throw(
                ConfigError(
                "Patch `$pname` in `$(ctx)` contains duplicate entries in `cgns_patches`."
            )
            )
            push!(patches, PatchConfig(pname, srcs, kind, motion, partner))
        else
            cgns_patch = _optional_string(entry, "cgns_patch", "")
            push!(patches, PatchConfig(pname, cgns_patch, kind, motion, partner))
        end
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
    ZoneClearanceConfig(endwall, endwall_patch, patches, mode, clearance)

Per-zone cylindrical tip/hub clearance declaration referencing zone-local patch names.
`mode` is `:preserve_baseline` (with `clearance === nothing`) or `:prescribed`
(with finite `clearance >= 0.0`).
"""
struct ZoneClearanceConfig
    endwall::Symbol
    endwall_patch::String
    patches::Vector{String}
    mode::Symbol
    clearance::Union{Nothing, Float64}
end

function Base.:(==)(a::ZoneClearanceConfig, b::ZoneClearanceConfig)
    return a.endwall === b.endwall && a.endwall_patch == b.endwall_patch &&
           a.patches == b.patches && a.mode === b.mode && a.clearance == b.clearance
end

function Base.hash(a::ZoneClearanceConfig, h::UInt)
    return hash(
        a.clearance,
        hash(
            a.mode,
            hash(
                a.patches,
                hash(a.endwall_patch, hash(a.endwall, hash(:ZoneClearanceConfig, h)))
            )
        )
    )
end

const _VALID_CLEARANCE_KEYS = Set{String}([
    "endwall", "endwall_patch", "patches", "mode", "clearance"
])

function _parse_zone_clearances(raw, ctx::AbstractString)::Vector{ZoneClearanceConfig}
    raw === nothing && return ZoneClearanceConfig[]
    raw isa AbstractVector ||
        throw(ConfigError("Expected a YAML sequence for `$(ctx).clearances`."))
    out = ZoneClearanceConfig[]
    for (idx, item) in enumerate(raw)
        cctx = "$(ctx).clearances[$idx]"
        item isa AbstractDict || throw(ConfigError("Expected a mapping for `$cctx`."))
        _reject_unknown_keys(item, _VALID_CLEARANCE_KEYS, cctx)
        ew_s = lowercase(strip(String(_require_key(item, "endwall", cctx))))
        ew = Symbol(ew_s)
        ew in (:hub, :shroud) ||
            throw(ConfigError("`$cctx.endwall` must be `hub` or `shroud`, got \"$ew_s\"."))
        ew_patch = _optional_string(item, "endwall_patch", "")
        patches = _parse_string_vec(_require_key(item, "patches", cctx), "$cctx.patches")
        isempty(patches) && throw(ConfigError("`$cctx.patches` must not be empty."))
        all(s -> !isempty(strip(s)), patches) ||
            throw(ConfigError("`$cctx.patches` contains an empty entry."))
        length(unique(patches)) == length(patches) ||
            throw(ConfigError("`$cctx.patches` contains duplicate entries."))

        has_cl = haskey(item, "clearance") && item["clearance"] !== nothing
        mode = if haskey(item, "mode") && item["mode"] !== nothing
            ms = lowercase(strip(String(item["mode"])))
            m_sym = Symbol(ms)
            m_sym in (:preserve_baseline, :prescribed) || throw(
                ConfigError(
                "`$cctx.mode` must be `preserve_baseline` or `prescribed`, got \"$ms\"."
            )
            )
            m_sym
        else
            has_cl ? :prescribed : :preserve_baseline
        end
        cl_val = if mode === :prescribed
            has_cl || throw(
                ConfigError("`$cctx` with `mode: prescribed` requires `clearance`.")
            )
            v = _parse_float(item["clearance"], "$cctx.clearance")
            v >= 0.0 || throw(ConfigError("`$cctx.clearance` must be >= 0, got $v."))
            v
        else
            has_cl && throw(
                ConfigError(
                "`$cctx` with `mode: preserve_baseline` must not specify `clearance`."
            )
            )
            nothing
        end
        push!(out, ZoneClearanceConfig(ew, ew_patch, patches, mode, cl_val))
    end
    return out
end

"""
    MeshZoneConfig

Configuration for a single unstructured mesh zone, including file source, unit scaling,
patch classifications, periodicity, symmetry planes, and cylindrical tip/hub clearances.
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
    clearances::Vector{ZoneClearanceConfig}
end

function MeshZoneConfig(
        name::String,
        cgns_zone::String,
        reader::AbstractMeshReader,
        mesh_file::String,
        unit_scale::Float64,
        patches::Vector{PatchConfig},
        periodicity::AbstractPeriodicityConfig,
        symmetry_planes::Vector{SymmetryPlaneConfig}
)
    return MeshZoneConfig(
        name, cgns_zone, reader, mesh_file, unit_scale, patches,
        periodicity, symmetry_planes, ZoneClearanceConfig[]
    )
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
    clearances = _parse_zone_clearances(get(d, "clearances", nothing), ctx)

    return MeshZoneConfig(
        name, cgns_zone, reader, mesh_file, unit_scale, patches, periodicity,
        sym_planes, clearances
    )
end

function validate_component(z::MeshZoneConfig, ctx::AbstractString = "")
    isempty(z.name) && throw(ConfigError("$(ctx): zone name must not be empty."))
    z.unit_scale > 0 || throw(ConfigError("$(ctx): `unit_scale` must be > 0."))
    validate_component(z.periodicity, "$(ctx).periodicity")

    patch_map = Dict{String, PatchConfig}()
    seen_sources = Dict{String, String}()
    atom_include_sources = Dict{String, String}()
    for p in z.patches
        haskey(patch_map, p.name) &&
            throw(ConfigError("$(ctx): duplicate patch `$(p.name)`."))
        patch_map[p.name] = p
        if !isempty(p.cgns_atoms)
            for (ai, atom) in enumerate(p.cgns_atoms)
                isempty(atom.include_all) && throw(
                    ConfigError(
                    "$(ctx): patch `$(p.name)` atom[$ai] has empty `include_all`."
                )
                )
                all(s -> !isempty(strip(s)), atom.include_all) || throw(
                    ConfigError(
                    "$(ctx): patch `$(p.name)` atom[$ai] contains empty `include_all` entry."
                )
                )
                all(s -> !isempty(strip(s)), atom.exclude_any) || throw(
                    ConfigError(
                    "$(ctx): patch `$(p.name)` atom[$ai] contains empty `exclude_any` entry."
                )
                )
                for src_name in atom.include_all
                    if haskey(seen_sources, src_name)
                        throw(
                            ConfigError(
                            "$(ctx): raw CGNS patch `$src_name` cannot be mapped by both legacy patch `$(seen_sources[src_name])` and `cgns_atoms` patch `$(p.name)`."
                        )
                        )
                    end
                    get!(atom_include_sources, src_name, p.name)
                end
            end
        else
            srcs = source_patch_names(p)
            length(unique(srcs)) == length(srcs) || throw(
                ConfigError("$(ctx): duplicate entries in `cgns_patches` of patch `$(p.name)`.")
            )
            for src_name in srcs
                if haskey(atom_include_sources, src_name)
                    throw(
                        ConfigError(
                        "$(ctx): raw CGNS patch `$src_name` cannot be mapped by both `cgns_atoms` patch `$(atom_include_sources[src_name])` and legacy patch `$(p.name)`."
                    )
                    )
                end
                if haskey(seen_sources, src_name)
                    throw(
                        ConfigError(
                        "$(ctx): duplicate source CGNS patch `$src_name` mapped by `$(seen_sources[src_name])` and `$(p.name)`."
                    )
                    )
                end
                seen_sources[src_name] = p.name
            end
        end
    end

    n_periodic = 0
    for p in z.patches
        p.kind in _VALID_PATCH_KINDS || throw(
            ConfigError("$(ctx): invalid kind `:$(p.kind)` on patch `$(p.name)`.")
        )
        p.motion in _VALID_PATCH_MOTIONS || throw(
            ConfigError("$(ctx): invalid motion `:$(p.motion)` on patch `$(p.name)`.")
        )
        allowed_m = _ALLOWED_MOTIONS_BY_KIND[p.kind]
        p.motion in allowed_m || throw(
            ConfigError(
            "$(ctx): patch `$(p.name)` has incompatible (`kind: $(p.kind)`, `motion: $(p.motion)`). Allowed: $allowed_m."
        )
        )
        if p.kind === :periodic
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
            partner_cfg.kind === :periodic || throw(
                ConfigError(
                "$(ctx): partner `$(p.partner)` of `$(p.name)` must have kind `periodic`."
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
            "$(ctx): `periodicity` configured without any patches of kind `periodic`."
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
            patch_map[pname].kind === :symmetry || throw(
                ConfigError(
                "$(ctx): patch `$pname` in symmetry plane `$(sp.name)` must have kind `symmetry`."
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

    seen_clearances = Set{Tuple{Symbol, String, String}}()
    for (ci, cl) in enumerate(z.clearances)
        cctx = "$(ctx).clearances[$ci]"
        cl.endwall in (:hub, :shroud) || throw(
            ConfigError("$cctx: `endwall` must be `:hub` or `:shroud`.")
        )
        cl.mode in (:preserve_baseline, :prescribed) || throw(
            ConfigError("$cctx: `mode` must be `:preserve_baseline` or `:prescribed`.")
        )
        if cl.mode === :prescribed
            (cl.clearance !== nothing && cl.clearance >= 0.0) || throw(
                ConfigError("$cctx: `mode: prescribed` requires `clearance >= 0`.")
            )
        elseif cl.clearance !== nothing
            throw(
                ConfigError(
                "$cctx: `mode: preserve_baseline` must not specify `clearance`."
            )
            )
        end
        isempty(cl.patches) && throw(ConfigError("$cctx: `patches` must not be empty."))
        ew_name = if !isempty(cl.endwall_patch)
            haskey(patch_map, cl.endwall_patch) || throw(
                ConfigError("$cctx: unknown `endwall_patch` `$(cl.endwall_patch)`.")
            )
            patch_map[cl.endwall_patch].kind === cl.endwall || throw(
                ConfigError(
                "$cctx: `endwall_patch` `$(cl.endwall_patch)` must have kind `$(cl.endwall)`."
            )
            )
            cl.endwall_patch
        else
            matches = String[p.name for p in z.patches if p.kind === cl.endwall]
            isempty(matches) && throw(
                ConfigError(
                "$cctx: no patch with kind `$(cl.endwall)` exists in zone `$(z.name)`."
            )
            )
            length(matches) > 1 && throw(
                ConfigError(
                "$cctx: multiple patches with kind `$(cl.endwall)` exist in zone `$(z.name)` ($(matches)); specify `endwall_patch`."
            )
            )
            matches[1]
        end
        for pn in cl.patches
            haskey(patch_map, pn) || throw(
                ConfigError("$cctx: unknown patch `$pn` in zone `$(z.name)`.")
            )
            pc = patch_map[pn]
            (pc.kind === :wall && pc.motion === :deform) || throw(
                ConfigError(
                "$cctx: clearance patch `$pn` must have `kind: wall` and `motion: deform` (got `$(pc.kind)`, `$(pc.motion)`)."
            )
            )
            key = (cl.endwall, ew_name, pn)
            key in seen_clearances && throw(
                ConfigError(
                "$cctx: duplicate clearance entry for (`$(cl.endwall)`, `$ew_name`, `$pn`)."
            )
            )
            push!(seen_clearances, key)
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
        if !(mc.coordinate_system isa CylindricalCoordSystem)
            for p in z.patches
                if p.kind in _VALID_CYL_PATCH_KINDS
                    throw(
                        ConfigError(
                        "$(ctx).zones[$idx]: patch `$(p.name)` with kind `$(p.kind)` requires `mesh.coordinate_system.type: cylindrical`."
                    )
                    )
                end
                if p.kind === :boundary && p.motion === :slide
                    throw(
                        ConfigError(
                        "$(ctx).zones[$idx]: patch `$(p.name)` with (`kind: boundary`, `motion: slide`) requires `mesh.coordinate_system.type: cylindrical`."
                    )
                    )
                end
            end
            if !isempty(z.clearances)
                throw(
                    ConfigError(
                    "$(ctx).zones[$idx]: `clearances` requires `mesh.coordinate_system.type: cylindrical`."
                )
                )
            end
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
