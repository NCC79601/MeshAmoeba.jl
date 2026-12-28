"""
    read_zone(reader::AbstractMeshReader, path::AbstractString; zone_name="", unit_scale=1.0) -> UnstructuredZone{Float64}

Read a single unstructured zone from `path` using `reader` and scale coordinates by `unit_scale`.
"""
function read_zone end

"""
    read_mesh(reader::AbstractMeshReader, path::AbstractString; unit_scale=1.0, check_conformal=true) -> DeformableMesh{Float64}
    read_mesh(cfg::DeformationConfig; check_conformal=true) -> DeformableMesh{Float64}

Read all unstructured zones from `path` using `reader`, or load all zones configured in `cfg`.
"""
function read_mesh end

@inline function _sorted_face_key4(fv)::NTuple{4, Int}
    if length(fv) == 3
        a, b, c = fv[1], fv[2], fv[3]
        a > b && ((a, b) = (b, a))
        b > c && ((b, c) = (c, b))
        a > b && ((a, b) = (b, a))
        return (a, b, c, 0)
    end
    a, b, c, d = fv[1], fv[2], fv[3], fv[4]
    a > b && ((a, b) = (b, a))
    c > d && ((c, d) = (d, c))
    a > c && ((a, c) = (c, a))
    b > d && ((b, d) = (d, b))
    b > c && ((b, c) = (c, b))
    return (a, b, c, d)
end

function _accumulate_owner_pairs!(
        pair_counts::Dict{Tuple{String, String}, Int}, face_owners
)
    for owners in values(face_owners)
        length(owners) > 1 || continue
        for i in 1:(length(owners) - 1)
            for j in (i + 1):length(owners)
                pair = (owners[i], owners[j])
                pair_counts[pair] = get(pair_counts, pair, 0) + 1
            end
        end
    end
    return nothing
end

"""
    detect_cgns_patch_overlaps(zone::UnstructuredZone) -> Dict{String, Vector{Tuple{String, Int}}}

Detect pairs of boundary patches in `zone` that share identical surface faces (matched by
sorted vertex tuple). Returns a dictionary mapping each overlapping patch name to a sorted
list of `(other_patch_name, shared_face_count)` tuples.
"""
function detect_cgns_patch_overlaps(
        zone::UnstructuredZone
)::Dict{String, Vector{Tuple{String, Int}}}
    face_owners4 = Dict{NTuple{4, Int}, Vector{String}}()
    face_owners_poly = Dict{Vector{Int}, Vector{String}}()
    pnames = sort!(collect(keys(zone.patches)))
    for pname in pnames
        patch = zone.patches[pname]
        seen4 = Set{NTuple{4, Int}}()
        seen_poly = Set{Vector{Int}}()
        for f in 1:n_faces(patch)
            fv = patch_face_vertices(patch, f)
            if length(fv) <= 4 && length(fv) >= 3
                key = _sorted_face_key4(fv)
                key in seen4 && continue
                push!(seen4, key)
                push!(get!(face_owners4, key, String[]), pname)
            else
                key = sort!(collect(Int, fv))
                key in seen_poly && continue
                push!(seen_poly, key)
                push!(get!(face_owners_poly, key, String[]), pname)
            end
        end
    end
    pair_counts = Dict{Tuple{String, String}, Int}()
    _accumulate_owner_pairs!(pair_counts, face_owners4)
    isempty(face_owners_poly) || _accumulate_owner_pairs!(pair_counts, face_owners_poly)
    out = Dict{String, Vector{Tuple{String, Int}}}()
    for ((p1, p2), cnt) in pair_counts
        push!(get!(out, p1, Tuple{String, Int}[]), (p2, cnt))
        push!(get!(out, p2, Tuple{String, Int}[]), (p1, cnt))
    end
    for vec in values(out)
        sort!(vec; by = first)
    end
    return out
end

function _merge_boundary_patches(
        alias_name::String, patches::Vector{BoundaryPatch}
)::BoundaryPatch
    ftypes = UInt8[]
    fnodes = Int[]
    foffsets = Int[1]
    seen4 = Set{NTuple{4, Int}}()
    seen_poly = Set{Vector{Int}}()
    for p in patches
        for f in 1:n_faces(p)
            fv = patch_face_vertices(p, f)
            if length(fv) <= 4 && length(fv) >= 3
                key = _sorted_face_key4(fv)
                key in seen4 && continue
                push!(seen4, key)
            else
                key = sort!(collect(Int, fv))
                key in seen_poly && continue
                push!(seen_poly, key)
            end
            push!(ftypes, p.face_types[f])
            append!(fnodes, fv)
            push!(foffsets, length(fnodes) + 1)
        end
    end
    return BoundaryPatch(alias_name, ftypes, fnodes, foffsets)
end

function _collect_patch_face_keys(patch::BoundaryPatch)
    s4 = Set{NTuple{4, Int}}()
    sp = Set{Vector{Int}}()
    for f in 1:n_faces(patch)
        fv = patch_face_vertices(patch, f)
        if 3 <= length(fv) <= 4
            push!(s4, _sorted_face_key4(fv))
        else
            push!(sp, sort!(collect(Int, fv)))
        end
    end
    return s4, sp
end

function _auto_atom_name(
        owners::Vector{String},
        excl::Vector{String},
        raw_card::Dict{String, Int},
        raw_sets4::Dict{String, Set{NTuple{4, Int}}},
        raw_setsp::Dict{String, Set{Vector{Int}}}
)::String
    if length(owners) == 1
        return isempty(excl) ? owners[1] : "$(owners[1])_only"
    end
    # Keep minimal owners (no other owner's face set is a strict subset of theirs).
    minimal = String[]
    for r in owners
        is_superset = false
        for q in owners
            q == r && continue
            raw_card[q] < raw_card[r] || continue
            if issubset(raw_sets4[q], raw_sets4[r]) && issubset(raw_setsp[q], raw_setsp[r])
                is_superset = true
                break
            end
        end
        is_superset || push!(minimal, r)
    end
    isempty(minimal) && (minimal = copy(owners))
    if length(minimal) == 1
        return minimal[1]
    end
    return join(sort!(minimal), " & ")
end

"""
    partition_cgns_patches(zone::UnstructuredZone; preserved::Vector{String} = String[])

Partition all boundary faces of `zone` into strictly disjoint Venn equivalence classes
represented by [`PatchAtomSpec`](@ref) entries.

Patches listed in `preserved` are emitted verbatim as locked atoms
(`include_all = [p]`, `exclude_any = String[]`) after verifying they are pairwise
disjoint; all remaining faces are grouped by their exact owner set across the remaining
raw sections. Returns a vector of
`(name::String, atom::PatchAtomSpec, locked::Bool, n_faces::Int)` named tuples.
"""
function partition_cgns_patches(
        zone::UnstructuredZone;
        preserved::Vector{String} = String[]
)::Vector{NamedTuple{
        (:name, :atom, :locked, :n_faces), Tuple{String, PatchAtomSpec, Bool, Int}}}
    out_t = NamedTuple{
        (:name, :atom, :locked, :n_faces), Tuple{String, PatchAtomSpec, Bool, Int}
    }
    pnames = sort!(collect(keys(zone.patches)))
    preserved_unique = unique(preserved)
    for p in preserved_unique
        haskey(zone.patches, p) || throw(
            ArgumentError("Preserved patch `$p` not found in zone `$(zone.name)`.")
        )
    end
    preserved_set = Set{String}(preserved_unique)

    raw_sets4 = Dict{String, Set{NTuple{4, Int}}}()
    raw_setsp = Dict{String, Set{Vector{Int}}}()
    raw_card = Dict{String, Int}()
    for pn in pnames
        s4, sp = _collect_patch_face_keys(zone.patches[pn])
        raw_sets4[pn] = s4
        raw_setsp[pn] = sp
        raw_card[pn] = length(s4) + length(sp)
    end

    # Validate preserved patches are pairwise disjoint and collect their face sets.
    pres_faces4 = Set{NTuple{4, Int}}()
    pres_facesp = Set{Vector{Int}}()
    for p in preserved_unique
        for k in raw_sets4[p]
            k in pres_faces4 && throw(
                ArgumentError(
                "Preserved patches share at least one face (conflict involving `$p`)."
            )
            )
            push!(pres_faces4, k)
        end
        for k in raw_setsp[p]
            k in pres_facesp && throw(
                ArgumentError(
                "Preserved patches share at least one face (conflict involving `$p`)."
            )
            )
            push!(pres_facesp, k)
        end
    end

    overlaps = detect_cgns_patch_overlaps(zone)
    out = out_t[]
    used_names = Set{String}()
    for p in preserved_unique
        push!(out, (name = p, atom = PatchAtomSpec([p], String[]),
            locked = true, n_faces = raw_card[p]))
        push!(used_names, p)
    end

    # Map each non-preserved face to its sorted owner tuple across non-preserved patches.
    owners_count = Dict{Vector{String}, Int}()
    face_owners4 = Dict{NTuple{4, Int}, Vector{String}}()
    face_ownersp = Dict{Vector{Int}, Vector{String}}()
    for pn in pnames
        pn in preserved_set && continue
        for k in raw_sets4[pn]
            k in pres_faces4 && continue
            push!(get!(face_owners4, k, String[]), pn)
        end
        for k in raw_setsp[pn]
            k in pres_facesp && continue
            push!(get!(face_ownersp, k, String[]), pn)
        end
    end
    for ov in values(face_owners4)
        owners_count[ov] = get(owners_count, ov, 0) + 1
    end
    for ov in values(face_ownersp)
        owners_count[ov] = get(owners_count, ov, 0) + 1
    end

    classes = sort!(collect(keys(owners_count)); by = v -> (length(v), v))
    for owners in classes
        owner_set = Set{String}(owners)
        excl_set = Set{String}()
        for r in owners
            for (other, _) in get(overlaps, r, Tuple{String, Int}[])
                other in owner_set || push!(excl_set, other)
            end
        end
        excl = sort!(collect(excl_set))
        base = _auto_atom_name(owners, excl, raw_card, raw_sets4, raw_setsp)
        name = base
        if name in used_names
            suffix = 2
            while "$(base)_$suffix" in used_names
                suffix += 1
            end
            name = "$(base)_$suffix"
        end
        push!(used_names, name)
        push!(
            out,
            (
                name = name,
                atom = PatchAtomSpec(copy(owners), excl),
                locked = false,
                n_faces = owners_count[owners]
            )
        )
    end
    return out
end

function _build_atom_patch(
        alias_name::String,
        zone::UnstructuredZone,
        atoms::Vector{PatchAtomSpec},
        raw_sets4::Dict{String, Set{NTuple{4, Int}}},
        raw_setsp::Dict{String, Set{Vector{Int}}}
)::BoundaryPatch
    ftypes = UInt8[]
    fnodes = Int[]
    foffsets = Int[1]
    seen4 = Set{NTuple{4, Int}}()
    seenp = Set{Vector{Int}}()
    for atom in atoms
        lead = atom.include_all[1]
        lead_patch = zone.patches[lead]
        for f in 1:n_faces(lead_patch)
            fv = patch_face_vertices(lead_patch, f)
            if 3 <= length(fv) <= 4
                k = _sorted_face_key4(fv)
                k in seen4 && continue
                all_in = true
                for inc in atom.include_all
                    inc == lead && continue
                    if !(k in raw_sets4[inc])
                        all_in = false
                        break
                    end
                end
                all_in || continue
                any_ex = false
                for ex in atom.exclude_any
                    if k in raw_sets4[ex]
                        any_ex = true
                        break
                    end
                end
                any_ex && continue
                push!(seen4, k)
            else
                k = sort!(collect(Int, fv))
                k in seenp && continue
                all_in = true
                for inc in atom.include_all
                    inc == lead && continue
                    if !(k in raw_setsp[inc])
                        all_in = false
                        break
                    end
                end
                all_in || continue
                any_ex = false
                for ex in atom.exclude_any
                    if k in raw_setsp[ex]
                        any_ex = true
                        break
                    end
                end
                any_ex && continue
                push!(seenp, k)
            end
            push!(ftypes, lead_patch.face_types[f])
            append!(fnodes, fv)
            push!(foffsets, length(fnodes) + 1)
        end
    end
    return BoundaryPatch(alias_name, ftypes, fnodes, foffsets)
end

function _apply_patch_aliases(
        zone::UnstructuredZone{T}, zcfg::MeshZoneConfig
)::UnstructuredZone{T} where {T <: AbstractFloat}
    isempty(zcfg.patches) && return zone

    available_str() = join(sort!(collect(keys(zone.patches))), ", ")
    mapped_sources = Set{String}()
    atom_include_sources = Set{String}()
    atom_all_sources = Set{String}()
    alias_targets = Set{String}()
    patch_specs = Vector{Tuple{String, Vector{String}, Vector{PatchAtomSpec}}}()

    for p in zcfg.patches
        if !isempty(p.cgns_atoms)
            for atom in p.cgns_atoms
                for s in atom.include_all
                    haskey(zone.patches, s) || error(
                        "Configured patch \"$(p.name)\" (atom include \"$s\") not found in " *
                        "zone \"$(zcfg.name)\" (available: $(available_str()))."
                    )
                    s in mapped_sources && error(
                        "Source CGNS patch \"$s\" in zone \"$(zcfg.name)\" cannot be mapped by both a legacy patch and `cgns_atoms` patch \"$(p.name)\"."
                    )
                    push!(atom_include_sources, s)
                    push!(atom_all_sources, s)
                end
                for s in atom.exclude_any
                    haskey(zone.patches, s) || error(
                        "Configured patch \"$(p.name)\" (atom exclude \"$s\") not found in " *
                        "zone \"$(zcfg.name)\" (available: $(available_str()))."
                    )
                    push!(atom_all_sources, s)
                end
            end
            push!(alias_targets, p.name)
            push!(patch_specs, (p.name, String[], p.cgns_atoms))
        else
            srcs = source_patch_names(p)
            for src_name in srcs
                haskey(zone.patches, src_name) || error(
                    "Configured patch \"$(p.name)\" (source CGNS patch \"$src_name\") not found in " *
                    "zone \"$(zcfg.name)\" (available: $(available_str()))."
                )
                src_name in atom_include_sources && error(
                    "Source CGNS patch \"$src_name\" in zone \"$(zcfg.name)\" cannot be mapped by both a `cgns_atoms` patch and legacy patch \"$(p.name)\"."
                )
                src_name in mapped_sources && error(
                    "Source CGNS patch \"$src_name\" in zone \"$(zcfg.name)\" is mapped by multiple patches."
                )
                push!(mapped_sources, src_name)
            end
            push!(alias_targets, p.name)
            push!(patch_specs, (p.name, srcs, PatchAtomSpec[]))
        end
    end

    raw_sets4 = Dict{String, Set{NTuple{4, Int}}}()
    raw_setsp = Dict{String, Set{Vector{Int}}}()
    if !isempty(atom_all_sources)
        for s in atom_all_sources
            s4, sp = _collect_patch_face_keys(zone.patches[s])
            raw_sets4[s] = s4
            raw_setsp[s] = sp
        end
    end

    aliased = Dict{String, BoundaryPatch}()
    sizehint!(aliased, max(length(zone.patches), length(patch_specs)))

    # First keep unconfigured patches under their original names, checking for alias collisions.
    for (orig_name, patch) in zone.patches
        (orig_name in mapped_sources || orig_name in atom_include_sources) && continue
        if orig_name in alias_targets
            error(
                "Patch alias \"$orig_name\" in zone \"$(zcfg.name)\" collides with an " *
                "existing unmapped CGNS patch of the same name."
            )
        end
        aliased[orig_name] = patch
    end

    # Then insert configured patches (zero-copy rename for 1 source, union for >1, Venn atoms).
    for (alias_name, srcs, atoms) in patch_specs
        if !isempty(atoms)
            patch = _build_atom_patch(
                alias_name, zone, atoms, raw_sets4, raw_setsp
            )
            if n_faces(patch) == 0
                atom_desc = join(
                    ["include=[$(join(a.include_all, ", "))]" *
                     (isempty(a.exclude_any) ? "" :
                      " exclude=[$(join(a.exclude_any, ", "))]")
                     for a in atoms],
                    "; "
                )
                error(
                    "Configured `cgns_atoms` patch \"$alias_name\" in zone \"$(zcfg.name)\" " *
                    "matched 0 faces ($atom_desc). Note that multiple patches inside one " *
                    "`include` list denote intersection (faces present in all listed patches); " *
                    "to form a union, list separate items under `cgns_atoms`."
                )
            end
            aliased[alias_name] = patch
        elseif length(srcs) == 1
            patch = zone.patches[srcs[1]]
            aliased[alias_name] = if patch.name == alias_name
                patch
            else
                BoundaryPatch(
                    alias_name, patch.face_types, patch.face_nodes, patch.face_offsets
                )
            end
        else
            src_objs = BoundaryPatch[zone.patches[s] for s in srcs]
            aliased[alias_name] = _merge_boundary_patches(alias_name, src_objs)
        end
    end

    return UnstructuredZone{T}(
        zone.name,
        zone.coords,
        zone.cell_types,
        zone.cell_nodes,
        zone.cell_offsets,
        aliased
    )
end

function read_mesh(
        cfg::DeformationConfig; check_conformal::Bool = true
)::DeformableMesh{Float64}
    zones = UnstructuredZone{Float64}[]
    sizehint!(zones, length(cfg.mesh.zones))
    for zcfg in cfg.mesh.zones
        raw_zone = if zcfg.reader isa CGNSReader
            read_zone(
                zcfg.reader,
                zcfg.mesh_file;
                zone_name = zcfg.cgns_zone,
                unit_scale = zcfg.unit_scale,
                check_conformal = check_conformal
            )
        else
            read_zone(
                zcfg.reader,
                zcfg.mesh_file;
                zone_name = zcfg.cgns_zone,
                unit_scale = zcfg.unit_scale
            )
        end
        # Rename zone to the configured alias when provided so multi-zone configs stay consistent.
        renamed_zone = if raw_zone.name == zcfg.name
            raw_zone
        else
            UnstructuredZone{Float64}(
                zcfg.name,
                raw_zone.coords,
                raw_zone.cell_types,
                raw_zone.cell_nodes,
                raw_zone.cell_offsets,
                raw_zone.patches
            )
        end
        push!(zones, _apply_patch_aliases(renamed_zone, zcfg))
    end
    return DeformableMesh{Float64}(zones)
end

"""
    write_mesh(writer::AbstractMeshWriter, dst_path::AbstractString, mesh::DeformableMesh; kwargs...)
    write_mesh(cfg::DeformationConfig, mesh::DeformableMesh; dst_path=nothing)

Write deformed coordinates from `mesh` using `writer` or `cfg.output`.
"""
function write_mesh end

function write_mesh(
        cfg::DeformationConfig,
        mesh::DeformableMesh;
        dst_path::Union{Nothing, AbstractString} = nothing
)
    cfg.output.cgns_export || return nothing
    out_path = dst_path === nothing ?
               joinpath(cfg.output.directory, cfg.output.cgns_filename) : String(dst_path)

    src_files = unique([z.mesh_file for z in cfg.mesh.zones])
    length(src_files) == 1 || throw(
        ArgumentError(
        "Single-file CGNS export requires all configured zones to originate from one CGNS file; found $(length(src_files))."
    )
    )

    zone_map = Tuple{String, String, Float64}[(z.name,
                                                  isempty(z.cgns_zone) ? "" : z.cgns_zone,
                                                  z.unit_scale)
                                              for z in cfg.mesh.zones]
    return write_mesh(
        cfg.output.cgns_writer,
        out_path,
        mesh;
        src_path = only(src_files),
        zone_mappings = zone_map
    )
end
