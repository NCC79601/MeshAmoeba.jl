"""
    save_deformation_state(path, session; alpha, cp_deltas_3d, cp_deltas_2d) -> String

Persist active design-variable values and sparse non-zero 2D/3D FFD control-point deltas
to a decoupled YAML sidecar file (`schema_version: 1`) without mutating the baseline
configuration file. Returns the absolute path written.
"""
function save_deformation_state(
        path::AbstractString,
        session;
        alpha::AbstractVector{<:Real} = zeros(Float64, session.n_dv),
        cp_deltas_3d::AbstractMatrix{<:Real} = zeros(Float64, 3, 0),
        cp_deltas_2d::AbstractMatrix{<:Real} = zeros(Float64, 2, 0),
        tol::Real = 1.0e-15
)::String
    cfg = session.config
    dv_dict = Dict{String, Float64}()
    dv_off = 0
    for dv in cfg.design_variables
        n_p = if dv.kind === :bare_cp
            length(dv.target_indices) * length(dv.components)
        else
            1
        end
        if n_p == 1
            idx = dv_off + 1
            if idx <= length(alpha) && abs(Float64(alpha[idx])) > tol
                dv_dict[dv.name] = Float64(alpha[idx])
            end
        else
            for k in 1:n_p
                idx = dv_off + k
                if idx <= length(alpha) && abs(Float64(alpha[idx])) > tol
                    dv_dict["$(dv.name)[$k]"] = Float64(alpha[idx])
                end
            end
        end
        dv_off += n_p
    end

    cp_dict = Dict{String, Any}()
    if cfg.ffd !== nothing
        off3 = 0
        off2 = 0
        for b in cfg.ffd.blocks
            nt = prod(b.n_cp)
            entries = Dict{String, Any}[]
            if b.dim == 3
                for j in 1:nt
                    g = off3 + j
                    g <= size(cp_deltas_3d, 2) || break
                    d1 = Float64(cp_deltas_3d[1, g])
                    d2 = Float64(cp_deltas_3d[2, g])
                    d3 = Float64(cp_deltas_3d[3, g])
                    if abs(d1) > tol || abs(d2) > tol || abs(d3) > tol
                        push!(entries, Dict{String, Any}(
                            "cp_index" => j,
                            "delta" => Float64[d1, d2, d3]
                        ))
                    end
                end
                off3 += nt
            else
                for j in 1:nt
                    g = off2 + j
                    g <= size(cp_deltas_2d, 2) || break
                    d1 = Float64(cp_deltas_2d[1, g])
                    d2 = Float64(cp_deltas_2d[2, g])
                    if abs(d1) > tol || abs(d2) > tol
                        push!(entries, Dict{String, Any}(
                            "cp_index" => j,
                            "delta" => Float64[d1, d2]
                        ))
                    end
                end
                off2 += nt
            end
            !isempty(entries) && (cp_dict[b.name] = entries)
        end
    end

    payload = Dict{String, Any}(
        "schema_version" => CURRENT_STATE_SCHEMA_VERSION,
        "design_variables" => dv_dict,
        "ffd_cp_deltas" => cp_dict
    )
    abs_path = abspath(path)
    mkpath(dirname(abs_path))
    YAML.write_file(abs_path, payload)
    return abs_path
end

"""
    load_deformation_state(path, session) -> (alpha, cp_deltas_3d, cp_deltas_2d)

Read a sidecar YAML deformation-state file written by [`save_deformation_state`](@ref)
and validate its entries against `session`. Returns `(alpha, cp_deltas_3d, cp_deltas_2d)`.
"""
function load_deformation_state(path::AbstractString, session)
    abs_path = abspath(path)
    isfile(abs_path) || throw(ConfigError("Deformation state file not found: `$abs_path`."))
    raw = YAML.load_file(abs_path)
    raw isa AbstractDict ||
        throw(ConfigError("Expected a YAML mapping in deformation state file `$abs_path`."))
    sv = get(raw, "schema_version", CURRENT_STATE_SCHEMA_VERSION)
    sv == CURRENT_STATE_SCHEMA_VERSION || throw(
        ConfigError(
        "Unsupported deformation state `schema_version`: $sv (expected $CURRENT_STATE_SCHEMA_VERSION)."
    )
    )

    cfg = session.config
    alpha = zeros(Float64, session.n_dv)
    dv_raw = get(raw, "design_variables", Dict{String, Any}())
    if dv_raw isa AbstractDict
        dv_off = 0
        for dv in cfg.design_variables
            n_p = dv.kind === :bare_cp ?
                  (length(dv.target_indices) * length(dv.components)) : 1
            if n_p == 1
                if haskey(dv_raw, dv.name)
                    val = Float64(dv_raw[dv.name])
                    isfinite(val) ||
                        throw(ConfigError("Non-finite value for design variable `$(dv.name)`."))
                    dv_off + 1 <= length(alpha) && (alpha[dv_off + 1] = val)
                end
            else
                for k in 1:n_p
                    key = "$(dv.name)[$k]"
                    if haskey(dv_raw, key)
                        val = Float64(dv_raw[key])
                        isfinite(val) ||
                            throw(ConfigError("Non-finite value for design variable `$key`."))
                        dv_off + k <= length(alpha) && (alpha[dv_off + k] = val)
                    end
                end
            end
            dv_off += n_p
        end
    end

    n3_tot = session.ffd_tree === nothing ? 0 :
             sum(size(n.base_cp_flat, 2) for n in session.ffd_tree.nodes; init = 0)
    n2_tot = session.ffd_2d === nothing ? 0 :
             sum(size(n.base_cp_flat, 2) for n in session.ffd_2d.nodes; init = 0)
    cp3 = zeros(Float64, 3, n3_tot)
    cp2 = zeros(Float64, 2, n2_tot)

    cp_raw = get(raw, "ffd_cp_deltas", Dict{String, Any}())
    if cp_raw isa AbstractDict && cfg.ffd !== nothing
        off3 = 0
        off2 = 0
        for b in cfg.ffd.blocks
            nt = prod(b.n_cp)
            if haskey(cp_raw, b.name) && cp_raw[b.name] isa AbstractVector
                for entry in cp_raw[b.name]
                    entry isa AbstractDict || continue
                    j = Int(entry["cp_index"])
                    (1 <= j <= nt) ||
                        throw(ConfigError("State CP index $j out of range 1:$nt for block `$(b.name)`."))
                    del = entry["delta"]
                    length(del) == b.dim ||
                        throw(ConfigError("State delta for block `$(b.name)` must have length $(b.dim)."))
                    if b.dim == 3
                        g = off3 + j
                        for d in 1:3
                            v = Float64(del[d])
                            isfinite(v) ||
                                throw(ConfigError("Non-finite delta in block `$(b.name)`."))
                            cp3[d, g] = v
                        end
                    else
                        g = off2 + j
                        for d in 1:2
                            v = Float64(del[d])
                            isfinite(v) ||
                                throw(ConfigError("Non-finite delta in block `$(b.name)`."))
                            cp2[d, g] = v
                        end
                    end
                end
            end
            b.dim == 3 ? (off3 += nt) : (off2 += nt)
        end
    end
    return (alpha, cp3, cp2)
end
