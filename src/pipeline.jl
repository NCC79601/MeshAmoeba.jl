"""
    ZoneDeformationStage{Dim, T<:AbstractFloat, G, C, E, S}

Immutable-topology deformation stage for a single mesh zone coupling baseline volume and
surface coordinates, an [`IDWarpTopology`](@ref), surface rotation connectivity, a rotation
extractor, and an [`IDWarpActiveState`](@ref) workspace.
"""
struct ZoneDeformationStage{
    Dim,
    T <: AbstractFloat,
    G <: AbstractSymmetryGroup{Dim},
    C <: RotationConnectivity{T},
    E <: AbstractRotationExtractor,
    S <: IDWarpActiveState{Dim, T}
}
    X_vol0::Matrix{T}
    X_surf0::Matrix{T}
    topo::IDWarpTopology{Dim, T, G}
    conn::C
    extractor::E
    state::S
    sym_vol_projs::Vector{Tuple{Vector{Int}, SVector{Dim, T}, Vector{T}}}

    function ZoneDeformationStage(
            X_vol0::AbstractMatrix{T},
            X_surf0::AbstractMatrix{T},
            topo::IDWarpTopology{Dim, T, G},
            conn::C,
            extractor::E,
            state::S = zero_active_state(topo),
            sym_vol_projs::Vector{Tuple{Vector{Int}, SVector{Dim, T}, Vector{T}}} = Tuple{
                Vector{Int}, SVector{Dim, T}, Vector{T}}[]
    ) where {
            Dim,
            T <: AbstractFloat,
            G <: AbstractSymmetryGroup{Dim},
            C <: RotationConnectivity{T},
            E <: AbstractRotationExtractor,
            S <: IDWarpActiveState{Dim, T}
    }
        size(X_vol0, 1) == Dim ||
            throw(ArgumentError("Expected `X_vol0` with $Dim rows, got $(size(X_vol0, 1))."))
        size(X_vol0, 2) == length(topo.vol_to_surf_idx) ||
            throw(ArgumentError("`X_vol0` column count must match `length(topo.vol_to_surf_idx)`."))
        size(X_surf0, 1) == Dim ||
            throw(ArgumentError("Expected `X_surf0` with $Dim rows, got $(size(X_surf0, 1))."))
        size(X_surf0, 2) == size(topo.x_surf0, 2) ||
            throw(ArgumentError("`X_surf0` column count must match `topo.x_surf0`."))
        return new{Dim, T, G, C, E, S}(
            Matrix{T}(X_vol0), Matrix{T}(X_surf0), topo, conn, extractor, state,
            sym_vol_projs
        )
    end
end

function _apply_plane_displacement_projections!(
        X::AbstractMatrix{T},
        projs::Vector{Tuple{Vector{Int}, SVector{Dim, T}, Vector{T}}}
) where {Dim, T <: AbstractFloat}
    @inbounds for p in eachindex(projs)
        idxs, n, d0 = projs[p]
        for k in eachindex(idxs)
            col = idxs[k]
            dist = -d0[k]
            for d in 1:Dim
                dist += X[d, col] * n[d]
            end
            for d in 1:Dim
                X[d, col] -= dist * n[d]
            end
        end
    end
    return nothing
end

"""
    DeformationPipeline{T<:AbstractFloat, P, Z<:Tuple}

Solver-agnostic single- or multi-zone surface-to-volume deformation pipeline chaining a
user-supplied callable `surf_map!(X_surfs, alpha)` into per-zone [`IDWarpTopology`](@ref)
volume deformation.

`zones` is stored as a concrete `Tuple` of [`ZoneDeformationStage`](@ref) values and
traversed via compile-time unrolling for type-stable dispatch over heterogeneous zone
configurations. Because `surf_map!` is differentiated as `Const` by Enzyme, it must not
store `alpha`-dependent intermediates inside captured preallocated mutable buffers.
"""
struct DeformationPipeline{T <: AbstractFloat, P, Z <: Tuple}
    surf_map!::P
    zones::Z
    X_surf_bufs::Vector{Matrix{T}}
    X_vol_bufs::Vector{Matrix{T}}
    method::Symbol
    threaded::Bool

    function DeformationPipeline(
            surf_map!::P,
            zones::Z;
            method::Symbol = :tree,
            threaded::Bool = true
    ) where {P, Z <: Tuple}
        isempty(zones) &&
            throw(ArgumentError("`DeformationPipeline` requires at least one zone."))
        method in (:tree, :direct) ||
            throw(ArgumentError("`method` must be `:tree` or `:direct`, got `:$method`."))
        T = eltype(zones[1].X_vol0)
        xs_bufs = [copy(z.X_surf0) for z in zones]
        xv_bufs = [copy(z.X_vol0) for z in zones]
        return new{T, P, Z}(surf_map!, zones, xs_bufs, xv_bufs, method, threaded)
    end
end

# Compile-time unrolled helpers for heterogeneous zones::Tuple (zero Union dispatch).
@inline _copy_zone_surfs!(dst::Vector{Matrix{T}}, ::Tuple{}, ::Val) where {T} = nothing
@inline function _copy_zone_surfs!(
        dst::Vector{Matrix{T}}, zones::Tuple, ::Val{I}
) where {T, I}
    I > length(zones) && return nothing
    copyto!(dst[I], zones[I].X_surf0)
    return _copy_zone_surfs!(dst, zones, Val(I + 1))
end
@inline function _copy_zone_surfs!(dst::Vector{Matrix{T}}, zones::Tuple) where {T}
    return _copy_zone_surfs!(dst, zones, Val(1))
end

@inline function _run_zone_volumes!(
        X_vols::AbstractVector{<:AbstractMatrix{T}},
        X_surfs::AbstractVector{<:AbstractMatrix{T}},
        zones::Tuple,
        states::Tuple,
        method::Symbol,
        threaded::Bool,
        ::Val{I}
) where {T, I}
    I > length(zones) && return nothing
    z = zones[I]
    deform_volume_idwarp!(
        X_vols[I], z.X_vol0, X_surfs[I], z.topo, z.conn, z.extractor, states[I];
        method = method, threaded = threaded
    )
    _apply_plane_displacement_projections!(X_vols[I], z.sym_vol_projs)
    return _run_zone_volumes!(X_vols, X_surfs, zones, states, method, threaded, Val(I + 1))
end
@inline function _run_zone_volumes!(
        X_vols::AbstractVector{<:AbstractMatrix{T}},
        X_surfs::AbstractVector{<:AbstractMatrix{T}},
        zones::Tuple,
        states::Tuple,
        method::Symbol,
        threaded::Bool
) where {T}
    return _run_zone_volumes!(X_vols, X_surfs, zones, states, method, threaded, Val(1))
end

function _validate_vol_buffers(
        bufs::AbstractVector{<:AbstractMatrix},
        zones::Tuple,
        name::AbstractString
)
    nz = length(zones)
    length(bufs) == nz ||
        throw(ArgumentError("`$name` length ($(length(bufs))) must match pipeline zones ($nz)."))
    @inbounds for i in 1:nz
        size(bufs[i]) == size(zones[i].X_vol0) || throw(
            ArgumentError(
            "`$name[$i]` size $(size(bufs[i])) must match zone `X_vol0` size $(size(zones[i].X_vol0))."
        )
        )
    end
    return nothing
end

function _validate_surf_buffers(
        bufs::AbstractVector{<:AbstractMatrix},
        zones::Tuple,
        name::AbstractString
)
    nz = length(zones)
    length(bufs) == nz ||
        throw(ArgumentError("`$name` length ($(length(bufs))) must match pipeline zones ($nz)."))
    @inbounds for i in 1:nz
        size(bufs[i]) == size(zones[i].X_surf0) || throw(
            ArgumentError(
            "`$name[$i]` size $(size(bufs[i])) must match zone `X_surf0` size $(size(zones[i].X_surf0))."
        )
        )
    end
    return nothing
end

function _pipeline_primal_states!(
        X_vols::AbstractVector{<:AbstractMatrix{T}},
        X_surfs::AbstractVector{<:AbstractMatrix{T}},
        surf_map!,
        zones::Tuple,
        states::Tuple,
        alpha::AbstractVector{T},
        method::Symbol,
        threaded::Bool
) where {T}
    _copy_zone_surfs!(X_surfs, zones)
    surf_map!(X_surfs, alpha)
    _run_zone_volumes!(X_vols, X_surfs, zones, states, method, threaded)
    return nothing
end

function _zone_vol_wrap!(xv_out, xs_in, st_in, z_in, method_in, threaded_in)
    deform_volume_idwarp!(
        xv_out, z_in.X_vol0, xs_in, z_in.topo, z_in.conn, z_in.extractor, st_in;
        method = method_in, threaded = threaded_in
    )
    _apply_plane_displacement_projections!(xv_out, z_in.sym_vol_projs)
    return nothing
end

function _surf_wrap!(xs_out, surf_fn!, zones_in, a_in)
    _copy_zone_surfs!(xs_out, zones_in)
    surf_fn!(xs_out, a_in)
    return nothing
end

@inline function _volume_vjp_zones!(
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}},
        X_vol_bars::AbstractVector{<:AbstractMatrix{T}},
        X_vol_bufs::Vector{Matrix{T}},
        X_surfs::Vector{Matrix{T}},
        zones::Tuple,
        method::Symbol,
        threaded::Bool,
        ::Val{I}
) where {T, I}
    I > length(zones) && return nothing
    z = zones[I]
    fill!(X_surf_bars[I], zero(T))
    d_state = zero_active_state(z.topo)
    dX_vol = copy(X_vol_bars[I])
    Enzyme.autodiff(
        Enzyme.Reverse,
        _zone_vol_wrap!,
        Duplicated(X_vol_bufs[I], dX_vol),
        Duplicated(X_surfs[I], X_surf_bars[I]),
        Duplicated(z.state, d_state),
        Const(z),
        Const(method),
        Const(threaded)
    )
    return _volume_vjp_zones!(
        X_surf_bars, X_vol_bars, X_vol_bufs, X_surfs, zones, method, threaded, Val(I + 1)
    )
end

@inline function _volume_jvp_zones!(
        dX_vols::AbstractVector{<:AbstractMatrix{T}},
        X_vol_bufs::Vector{Matrix{T}},
        X_surfs::Vector{Matrix{T}},
        dX_surfs::Vector{Matrix{T}},
        zones::Tuple,
        method::Symbol,
        threaded::Bool,
        ::Val{I}
) where {T, I}
    I > length(zones) && return nothing
    z = zones[I]
    dxv = dX_vols[I] isa Matrix{T} ? dX_vols[I] : zeros(T, size(z.X_vol0))
    fill!(dxv, zero(T))
    d_state = zero_active_state(z.topo)
    Enzyme.autodiff(
        Enzyme.Forward,
        _zone_vol_wrap!,
        Duplicated(X_vol_bufs[I], dxv),
        Duplicated(X_surfs[I], dX_surfs[I]),
        Duplicated(z.state, d_state),
        Const(z),
        Const(method),
        Const(threaded)
    )
    dX_vols[I] isa Matrix{T} || copyto!(dX_vols[I], dxv)
    return _volume_jvp_zones!(
        dX_vols, X_vol_bufs, X_surfs, dX_surfs, zones, method, threaded, Val(I + 1)
    )
end

function _pipeline_surf_jvp!(
        X_surfs::Vector{Matrix{T}},
        dX_surfs::Vector{Matrix{T}},
        pipeline::DeformationPipeline{T},
        alpha::Vector{T},
        dalpha::Vector{T}
) where {T <: AbstractFloat}
    for i in eachindex(dX_surfs)
        fill!(dX_surfs[i], zero(T))
    end
    Enzyme.autodiff(
        Enzyme.Forward,
        _surf_wrap!,
        Duplicated(X_surfs, dX_surfs),
        Const(pipeline.surf_map!),
        Const(pipeline.zones),
        Duplicated(alpha, dalpha)
    )
    return nothing
end

@inline function _zero_states_tuple(zones::Tuple)
    return map(z -> zero_active_state(z.topo), zones)
end

"""
    deform!(X_vols, pipeline::DeformationPipeline, alpha)
    deform!(X_vol::AbstractMatrix, pipeline::DeformationPipeline, alpha)

Evaluate the full surface-to-volume deformation chain `alpha -> X_surf -> X_vol`, writing
deformed volume coordinates into `X_vols` (one matrix per zone) or `X_vol` (single-zone
convenience overload). Returns `nothing`.
"""
function deform!(
        X_vols::AbstractVector{<:AbstractMatrix{T}},
        pipeline::DeformationPipeline{T},
        alpha::AbstractVector{T}
) where {T <: AbstractFloat}
    _validate_vol_buffers(X_vols, pipeline.zones, "X_vols")
    states = map(z -> z.state, pipeline.zones)
    _pipeline_primal_states!(
        X_vols, pipeline.X_surf_bufs, pipeline.surf_map!,
        pipeline.zones, states, alpha, pipeline.method, pipeline.threaded
    )
    return nothing
end

function deform!(
        X_vol::AbstractMatrix{T},
        pipeline::DeformationPipeline{T},
        alpha::AbstractVector{T}
) where {T <: AbstractFloat}
    length(pipeline.zones) == 1 ||
        throw(ArgumentError("Single-matrix `deform!` requires a single-zone pipeline."))
    z = pipeline.zones[1]
    size(X_vol) == size(z.X_vol0) || throw(
        ArgumentError(
        "`X_vol` size $(size(X_vol)) must match zone `X_vol0` size $(size(z.X_vol0))."
    )
    )
    copyto!(pipeline.X_surf_bufs[1], z.X_surf0)
    pipeline.surf_map!(pipeline.X_surf_bufs, alpha)
    deform_volume_idwarp!(
        X_vol, z.X_vol0, pipeline.X_surf_bufs[1], z.topo, z.conn, z.extractor, z.state;
        method = pipeline.method, threaded = pipeline.threaded
    )
    _apply_plane_displacement_projections!(X_vol, z.sym_vol_projs)
    return nothing
end

"""
    deform_jvp!(dX_vols, pipeline::DeformationPipeline, alpha, d_alpha)

Compute the forward-mode directional derivative `dX_vol = J(alpha) * d_alpha` across all
pipeline zones using Enzyme forward mode. Writes into `dX_vols` and returns `nothing`.
"""
function deform_jvp!(
        dX_vols::AbstractVector{<:AbstractMatrix{T}},
        pipeline::DeformationPipeline{T},
        alpha::AbstractVector{T},
        d_alpha::AbstractVector{T}
) where {T <: AbstractFloat}
    _validate_vol_buffers(dX_vols, pipeline.zones, "dX_vols")
    nz = length(pipeline.zones)
    X_vols = pipeline.X_vol_bufs
    X_surfs = pipeline.X_surf_bufs
    dX_surfs = [zeros(T, size(X_surfs[i])) for i in 1:nz]
    a_vec = collect(T, alpha)
    da_vec = collect(T, d_alpha)

    _pipeline_surf_jvp!(X_surfs, dX_surfs, pipeline, a_vec, da_vec)
    _volume_jvp_zones!(
        dX_vols, X_vols, X_surfs, dX_surfs,
        pipeline.zones, pipeline.method, pipeline.threaded, Val(1)
    )
    return nothing
end

"""
    deform_vjp!(d_alpha, pipeline::DeformationPipeline, alpha, X_vol_bars)

Compute the full reverse-mode vector-Jacobian product `d_alpha = J(alpha)' * X_vol_bars`
across all pipeline zones using Enzyme reverse mode. Overwrites `d_alpha` (zeroed before
accumulation) and leaves caller `X_vol_bars` unmodified. Returns `nothing`.
"""
function deform_vjp!(
        d_alpha::AbstractVector{T},
        pipeline::DeformationPipeline{T},
        alpha::AbstractVector{T},
        X_vol_bars::AbstractVector{<:AbstractMatrix{T}}
) where {T <: AbstractFloat}
    _validate_vol_buffers(X_vol_bars, pipeline.zones, "X_vol_bars")
    nz = length(pipeline.zones)
    X_surf_bars = [zeros(T, size(pipeline.zones[i].X_surf0)) for i in 1:nz]
    volume_vjp!(X_surf_bars, pipeline, alpha, X_vol_bars)
    surface_vjp!(d_alpha, pipeline, alpha, X_surf_bars)
    return nothing
end

"""
    volume_vjp!(X_surf_bars, pipeline::DeformationPipeline, alpha, X_vol_bars)

Split adjoint hook mapping volume cotangents `X_vol_bars` back to surface cotangents
`X_surf_bars = (∂X_vol / ∂X_surf)' * X_vol_bars` for each zone. Overwrites `X_surf_bars`
and leaves caller `X_vol_bars` unmodified. Returns `nothing`.
"""
function volume_vjp!(
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}},
        pipeline::DeformationPipeline{T},
        alpha::AbstractVector{T},
        X_vol_bars::AbstractVector{<:AbstractMatrix{T}}
) where {T <: AbstractFloat}
    _validate_surf_buffers(X_surf_bars, pipeline.zones, "X_surf_bars")
    _validate_vol_buffers(X_vol_bars, pipeline.zones, "X_vol_bars")
    X_surfs = pipeline.X_surf_bufs
    _copy_zone_surfs!(X_surfs, pipeline.zones)
    pipeline.surf_map!(X_surfs, alpha)
    _volume_vjp_zones!(
        X_surf_bars, X_vol_bars, pipeline.X_vol_bufs, X_surfs,
        pipeline.zones, pipeline.method, pipeline.threaded, Val(1)
    )
    return nothing
end

"""
    surface_vjp!(d_alpha, pipeline::DeformationPipeline, alpha, X_surf_bars)

Split adjoint hook mapping surface cotangents `X_surf_bars` (including any external
wall-distance sensitivities injected on the surface) back to design variables
`d_alpha = (∂X_surf / ∂alpha)' * X_surf_bars`. Overwrites `d_alpha` and leaves caller
`X_surf_bars` unmodified. Returns `nothing`.
"""
function surface_vjp!(
        d_alpha::AbstractVector{T},
        pipeline::DeformationPipeline{T},
        alpha::AbstractVector{T},
        X_surf_bars::AbstractVector{<:AbstractMatrix{T}}
) where {T <: AbstractFloat}
    _validate_surf_buffers(X_surf_bars, pipeline.zones, "X_surf_bars")
    nz = length(pipeline.zones)
    fill!(d_alpha, zero(T))
    X_surfs = pipeline.X_surf_bufs
    dX_surfs = [copy(X_surf_bars[i]) for i in 1:nz]
    a_vec = collect(T, alpha)
    da_vec = zeros(T, length(a_vec))
    Enzyme.autodiff(
        Enzyme.Reverse,
        _surf_wrap!,
        Duplicated(X_surfs, dX_surfs),
        Const(pipeline.surf_map!),
        Const(pipeline.zones),
        Duplicated(a_vec, da_vec)
    )
    copyto!(d_alpha, da_vec)
    return nothing
end
