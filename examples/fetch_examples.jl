"""
Utilities for locating external showcase meshes used by `examples/`.

Resolution order for `resolve_example_mesh(case_name, filename)`:
1. In-repo case directory: `examples/<case_name>/meshes/<filename>`
2. Environment override: `ENV["MESHAMOEBA_EXAMPLES_DIR"]` (checking both
   `<dir>/<case_name>/<filename>` and `<dir>/<case_name>/meshes/<filename>`)
3. Local development fallback: `.tmp/MeshAmoeba_showcase/<case_name>/<filename>`
"""

const EXAMPLES_DIR = @__DIR__
const REPO_ROOT = dirname(EXAMPLES_DIR)

const SHOWCASE_CASES = (
    (name = "SimpleEllipsoid", files = ("SimpleEllipsoid_mesh.cgns",), in_repo = true),
    (name = "BluntBodyChannel", files = ("BluntBodyChannel_mesh.cgns",), in_repo = false),
    (name = "StrangeInlet", files = ("StrangeInlet_mesh.cgns",), in_repo = false),
    (name = "Cascade", files = ("Cascade_mesh.cgns",), in_repo = false),
    (
        name = "AxialCompressor",
        files = ("R1_mesh.cgns", "S1_mesh.cgns"),
        in_repo = false
    ),
    (
        name = "CentrifugalCompressor",
        files = ("IMP_mesh.cgns", "RD_mesh.cgns", "AD_mesh.cgns"),
        in_repo = false
    ),
    (name = "STARCompressor", files = ("STARCompressor_mesh.cgns",), in_repo = false),
    (name = "VariableNGV", files = ("VariableNGV_mesh.cgns",), in_repo = false),
    (name = "Transporter", files = ("Transporter_mesh.cgns",), in_repo = false)
)

function _candidate_mesh_paths(case_name::AbstractString, filename::AbstractString)
    candidates = String[joinpath(EXAMPLES_DIR, case_name, "meshes", filename)]
    env_dir = get(ENV, "MESHAMOEBA_EXAMPLES_DIR", "")
    if !isempty(env_dir)
        push!(candidates, joinpath(env_dir, case_name, filename))
        push!(candidates, joinpath(env_dir, case_name, "meshes", filename))
    end
    push!(candidates, joinpath(
        REPO_ROOT, ".tmp", "MeshAmoeba_showcase", case_name, filename))
    return candidates
end

"""
    resolve_example_mesh(case_name::AbstractString, filename::AbstractString; required::Bool = true) -> Union{String, Nothing}

Locate the CGNS mesh file `filename` for showcase case `case_name`.

Checks, in order:
1. `examples/<case_name>/meshes/<filename>`
2. `ENV["MESHAMOEBA_EXAMPLES_DIR"]/<case_name>/<filename>` (or `.../meshes/<filename>`)
3. `.tmp/MeshAmoeba_showcase/<case_name>/<filename>`

When `required` is `true` and the file cannot be found, prints setup instructions and
throws an `ErrorException`.
"""
function resolve_example_mesh(
        case_name::AbstractString,
        filename::AbstractString;
        required::Bool = true
)::Union{String, Nothing}
    candidates = _candidate_mesh_paths(case_name, filename)
    for path in candidates
        isfile(path) && return abspath(path)
    end
    if required
        searched = join(["  - " * p for p in candidates], "\n")
        error(
            """
            Example mesh `$filename` for case `$case_name` was not found.
            Searched paths:
            $searched

            To provide external showcase meshes:
              1. Place the file at `examples/$case_name/meshes/$filename`, or
              2. Set `ENV["MESHAMOEBA_EXAMPLES_DIR"]` to your local showcase directory, or
              3. Place it under `.tmp/MeshAmoeba_showcase/$case_name/$filename`.

            External showcase archives will be distributed via GitHub Releases / `Pkg.Artifacts`
            in a future release.
            """
        )
    end
    return nothing
end

"""
    list_examples() -> Vector{NamedTuple}

Return availability status for every registered showcase case and its primary mesh files.
"""
function list_examples()
    summary = NamedTuple[]
    for entry in SHOWCASE_CASES
        statuses = Dict{String, Union{String, Nothing}}()
        for fname in entry.files
            statuses[fname] = resolve_example_mesh(entry.name, fname; required = false)
        end
        push!(
            summary,
            (
                name = entry.name,
                in_repo = entry.in_repo,
                available = all(!isnothing, values(statuses)),
                paths = statuses
            )
        )
    end
    return summary
end

function _print_example_status()
    println("MeshAmoeba.jl showcase examples:")
    for item in list_examples()
        tag = item.available ? "[OK]" : "[MISSING]"
        repo_note = item.in_repo ? " (in-repo)" : " (external)"
        println("  $tag $(item.name)$repo_note")
        for (fname, path) in sort!(collect(item.paths); by = first)
            loc = path === nothing ? "not found" : path
            println("        $fname -> $loc")
        end
    end
    return nothing
end

if abspath(PROGRAM_FILE) == @__FILE__
    _print_example_status()
end
