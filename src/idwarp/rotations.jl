"""
    ProcrustesRotationExtractor{T <: AbstractFloat} <: AbstractRotationExtractor

Local rotation extractor minimizing the weighted orthogonal alignment error of incident
surface edge directions and face normals via polar decomposition onto `SO(3)`.
"""
struct ProcrustesRotationExtractor{T <: AbstractFloat} <: AbstractRotationExtractor
    edge_weight::T
    normal_weight::T
end

function ProcrustesRotationExtractor(; edge_weight::T = 1.0, normal_weight::T = 1.0) where {T <:
                                                                                            AbstractFloat}
    ProcrustesRotationExtractor{T}(edge_weight, normal_weight)
end

"""
    RodriguesRotationExtractor <: AbstractRotationExtractor

Singularity-free local rotation extractor aligning each node's area-weighted reference
unit normal with its deformed unit normal along the shortest geodesic arc in `SO(3)`.
"""
struct RodriguesRotationExtractor <: AbstractRotationExtractor end

"""
    RotationConnectivity{T <: AbstractFloat}

Immutable flat CSR surface connectivity and reference geometry consumed by local
rotation extractors (`ProcrustesRotationExtractor`, `RodriguesRotationExtractor`) and
kept `Const` during `Enzyme` differentiation.
"""
struct RotationConnectivity{T <: AbstractFloat}
    n_surf::Int
    edge_offsets::Vector{Int}
    edge_neighbors::Vector{Int}
    edge_u0::Matrix{T}
    face_offsets::Vector{Int}
    face_types::Vector{UInt8}
    face_nodes::Vector{Int}
    face_weights::Vector{T}
    face_n0::Matrix{T}
    node_n0::Matrix{T}
    sym_offsets::Vector{Int}
    sym_mats::Vector{SMatrix{3, 3, T, 9}}
end

@inline function _skew3(v::SVector{3, T})::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    vx, vy, vz = v[1], v[2], v[3]
    return SMatrix{3, 3, T, 9}(
        zero(T), vz, -vy, -vz, zero(T), vx, vy, -vx, zero(T)
    )
end

@inline function _vee3(K::SMatrix{3, 3, T, 9})::SVector{3, T} where {T <: AbstractFloat}
    return SVector{3, T}(K[3, 2], K[1, 3], K[2, 1])
end

@inline function _col3(X::AbstractMatrix{T}, j::Int)::SVector{3, T} where {T}
    return @inbounds SVector{3, T}(X[1, j], X[2, j], X[3, j])
end

@inline function _face_normal_area(
        p1::SVector{3, T}, p2::SVector{3, T}, p3::SVector{3, T}
) where {T <: AbstractFloat}
    c = cross(p2 - p1, p3 - p1)
    nrm = norm(c)
    area = T(0.5) * nrm
    return (nrm > floatmin(T) ? c / nrm : zero(SVector{3, T}), area)
end

@inline function _face_normal_area(
        p1::SVector{3, T}, p2::SVector{3, T}, p3::SVector{3, T}, p4::SVector{3, T}
) where {T <: AbstractFloat}
    c = cross(p3 - p1, p4 - p2)
    nrm = norm(c)
    area = T(0.5) * nrm
    return (nrm > floatmin(T) ? c / nrm : zero(SVector{3, T}), area)
end

"""
    build_rotation_connectivity(x_surf0, tris, quads; mirror_planes = (), plane_tol = 1e-10) -> RotationConnectivity{T}

Build flat CSR edge/face incidence tables, reference normals, partial-face area weights,
and per-node symmetry reflection operators from surface coordinates `x_surf0`
(`3 × n_surf`), triangle matrix `tris` (`3 × n_tri`), and quad matrix `quads`
(`4 × n_quad`). `mirror_planes` is an iterable of `(origin, normal)` tuples.
"""
function build_rotation_connectivity(
        x_surf0::AbstractMatrix{T},
        tris::AbstractMatrix{Int},
        quads::AbstractMatrix{Int};
        mirror_planes = (),
        plane_tol::T = T(1e-10)
) where {T <: AbstractFloat}
    n_surf = size(x_surf0, 2)
    edge_sets = [Int[] for _ in 1:n_surf]
    add_edge! = (i, j) -> begin
        j in edge_sets[i] || push!(edge_sets[i], j)
        i in edge_sets[j] || push!(edge_sets[j], i)
    end
    n_tri, n_quad = size(tris, 2), size(quads, 2)
    inc_counts = zeros(Int, n_surf)
    @inbounds for f in 1:n_tri
        a, b, c = tris[1, f], tris[2, f], tris[3, f]
        add_edge!(a, b)
        add_edge!(b, c)
        add_edge!(c, a)
        inc_counts[a] += 1
        inc_counts[b] += 1
        inc_counts[c] += 1
    end
    @inbounds for f in 1:n_quad
        a, b, c, d = quads[1, f], quads[2, f], quads[3, f], quads[4, f]
        add_edge!(a, b)
        add_edge!(b, c)
        add_edge!(c, d)
        add_edge!(d, a)
        inc_counts[a] += 1
        inc_counts[b] += 1
        inc_counts[c] += 1
        inc_counts[d] += 1
    end

    edge_offsets = Vector{Int}(undef, n_surf + 1)
    edge_offsets[1] = 1
    for i in 1:n_surf
        sort!(edge_sets[i])
        edge_offsets[i + 1] = edge_offsets[i] + length(edge_sets[i])
    end
    n_ed = edge_offsets[end] - 1
    edge_neighbors = Vector{Int}(undef, n_ed)
    edge_u0 = Matrix{T}(undef, 3, n_ed)
    @inbounds for i in 1:n_surf
        xi = _col3(x_surf0, i)
        pos = edge_offsets[i]
        for j in edge_sets[i]
            edge_neighbors[pos] = j
            dv = _col3(x_surf0, j) - xi
            dn = norm(dv)
            u0 = dn > floatmin(T) ? dv / dn : zero(SVector{3, T})
            edge_u0[1, pos], edge_u0[2, pos], edge_u0[3, pos] = u0[1], u0[2], u0[3]
            pos += 1
        end
    end

    face_offsets = Vector{Int}(undef, n_surf + 1)
    face_offsets[1] = 1
    for i in 1:n_surf
        face_offsets[i + 1] = face_offsets[i] + inc_counts[i]
    end
    n_inc = face_offsets[end] - 1
    face_types = Vector{UInt8}(undef, n_inc)
    face_nodes = Vector{Int}(undef, 4 * n_inc)
    face_weights = Vector{T}(undef, n_inc)
    face_n0 = Matrix{T}(undef, 3, n_inc)
    cursor = copy(face_offsets[1:n_surf])
    n0_acc = zeros(T, 3, n_surf)

    @inbounds for f in 1:n_tri
        a, b, c = tris[1, f], tris[2, f], tris[3, f]
        nf, af = _face_normal_area(_col3(x_surf0, a), _col3(x_surf0, b), _col3(x_surf0, c))
        wf = af / T(3)
        for v in (a, b, c)
            p = cursor[v]
            cursor[v] = p + 1
            face_types[p] = UInt8(3)
            b4 = 4 * (p - 1)
            face_nodes[b4 + 1], face_nodes[b4 + 2] = a, b
            face_nodes[b4 + 3], face_nodes[b4 + 4] = c, 0
            face_weights[p] = wf
            face_n0[1, p], face_n0[2, p], face_n0[3, p] = nf[1], nf[2], nf[3]
            n0_acc[1, v] += wf * nf[1]
            n0_acc[2, v] += wf * nf[2]
            n0_acc[3, v] += wf * nf[3]
        end
    end
    @inbounds for f in 1:n_quad
        a, b, c, d = quads[1, f], quads[2, f], quads[3, f], quads[4, f]
        nf, af = _face_normal_area(
            _col3(x_surf0, a), _col3(x_surf0, b), _col3(x_surf0, c), _col3(x_surf0, d)
        )
        wf = af / T(4)
        for v in (a, b, c, d)
            p = cursor[v]
            cursor[v] = p + 1
            face_types[p] = UInt8(4)
            b4 = 4 * (p - 1)
            face_nodes[b4 + 1], face_nodes[b4 + 2] = a, b
            face_nodes[b4 + 3], face_nodes[b4 + 4] = c, d
            face_weights[p] = wf
            face_n0[1, p], face_n0[2, p], face_n0[3, p] = nf[1], nf[2], nf[3]
            n0_acc[1, v] += wf * nf[1]
            n0_acc[2, v] += wf * nf[2]
            n0_acc[3, v] += wf * nf[3]
        end
    end

    node_n0 = zeros(T, 3, n_surf)
    sym_offsets = Vector{Int}(undef, n_surf + 1)
    sym_offsets[1] = 1
    sym_mats = SMatrix{3, 3, T, 9}[]
    planes = [(SVector{3, T}(o), SVector{3, T}(n) / norm(SVector{3, T}(n)))
              for (o, n) in mirror_planes]
    @inbounds for i in 1:n_surf
        xi = _col3(x_surf0, i)
        ni = _col3(n0_acc, i)
        for (o, n) in planes
            if abs(dot(xi - o, n)) <= plane_tol
                H = SMatrix{3, 3, T, 9}(one(T), 0, 0, 0, one(T), 0, 0, 0, one(T)) -
                    T(2) * (n * transpose(n))
                push!(sym_mats, H)
                ni = ni - dot(ni, n) * n
            end
        end
        sym_offsets[i + 1] = length(sym_mats) + 1
        nn = norm(ni)
        u = nn > floatmin(T) ? ni / nn : SVector{3, T}(zero(T), zero(T), one(T))
        node_n0[1, i], node_n0[2, i], node_n0[3, i] = u[1], u[2], u[3]
    end
    return RotationConnectivity{T}(
        n_surf, edge_offsets, edge_neighbors, edge_u0, face_offsets, face_types,
        face_nodes, face_weights, face_n0, node_n0, sym_offsets, sym_mats
    )
end

@inline function _polar_so3_with_state(
        H::SMatrix{3,
        3,
        T,
        9}
)::Tuple{Bool, SMatrix{3, 3, T, 9}, SMatrix{3, 3, T, 9}} where {T <: AbstractFloat}
    F = svd(H)
    U, s, V = F.U, F.S, F.V
    d3 = det(U * transpose(V)) < zero(T) ? -one(T) : one(T)
    s2s3 = s[2] + d3 * s[3]
    tol = T(1e-12) * max(s[1], floatmin(T))
    I3 = SMatrix{3, 3, T, 9}(one(T), 0, 0, 0, one(T), 0, 0, 0, one(T))
    if s2s3 <= tol || s[1] <= floatmin(T)
        return (false, I3, zero(SMatrix{3, 3, T, 9}))
    end
    D = SMatrix{3, 3, T, 9}(one(T), 0, 0, 0, one(T), 0, 0, 0, d3)
    M = U * D * transpose(V)
    S = transpose(M) * H
    A = (S[1, 1] + S[2, 2] + S[3, 3]) * I3 - S
    return (true, M, inv(A))
end

"""
    polar_so3(H::SMatrix{3, 3, T, 9}) -> SMatrix{3, 3, T, 9}

Compute the closest proper rotation `M ∈ SO(3)` maximizing `tr(Mᵀ H)` via SVD polar
decomposition with determinant sign correction. Equipped with exact closed-form Polar
Sylvester `EnzymeRules` valid at repeated singular values (`H = c I`).
"""
function polar_so3(H::SMatrix{3, 3, T, 9})::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    return _polar_so3_with_state(H)[2]
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(polar_so3)},
        ::Type{RT},
        H::Annotation{SMatrix{3, 3, T, 9}}
) where {RT, T <: AbstractFloat}
    ok, M, A_inv = _polar_so3_with_state(H.val)
    if !EnzymeRules.needs_shadow(config)
        return EnzymeRules.needs_primal(config) ? M : nothing
    end
    dM = zero(SMatrix{3, 3, T, 9})
    if ok && !(H isa Const)
        K = transpose(M) * H.dval
        ω = A_inv * _vee3(K - transpose(K))
        dM = M * _skew3(ω)
    end
    return EnzymeRules.needs_primal(config) ? Duplicated(M, dM) : dM
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(polar_so3)},
        ::Type{RT},
        H::Annotation{SMatrix{3, 3, T, 9}}
) where {RT, T <: AbstractFloat}
    ok, M, A_inv = _polar_so3_with_state(H.val)
    primal = EnzymeRules.needs_primal(config) ? M : nothing
    return EnzymeRules.AugmentedReturn(primal, nothing, (ok, M, A_inv))
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(polar_so3)},
        dret::Active{SMatrix{3, 3, T, 9}},
        tape::Tuple{Bool, SMatrix{3, 3, T, 9}, SMatrix{3, 3, T, 9}},
        H::Annotation{SMatrix{3, 3, T, 9}}
) where {T <: AbstractFloat}
    ok, M, A_inv = tape
    if !ok || H isa Const
        return (zero(SMatrix{3, 3, T, 9}),)
    end
    G = transpose(M) * dret.val
    w = A_inv * _vee3(G - transpose(G))
    return (M * _skew3(w),)
end

"""
    rodrigues_between_normals(n0, n1) -> SMatrix{3, 3, T, 9}

Compute the shortest-arc rotation in `SO(3)` mapping direction `n0` to `n1` using the
singularity-free formula `I + [c]_× + [c]_×² / (1 + d)` with anti-parallel fallback.
"""
function rodrigues_between_normals(
        n0::SVector{3, T}, n1::SVector{3, T}
)::SMatrix{3, 3, T, 9} where {T <: AbstractFloat}
    l0, l1 = norm(n0), norm(n1)
    I3 = SMatrix{3, 3, T, 9}(one(T), 0, 0, 0, one(T), 0, 0, 0, one(T))
    (l0 > floatmin(T) && l1 > floatmin(T)) || return I3
    a, b = n0 / l0, n1 / l1
    d = dot(a, b)
    if one(T) + d > T(1e-12)
        K = _skew3(cross(a, b))
        return I3 + K + (K * K) / (one(T) + d)
    end
    ref = abs(a[1]) < T(0.9) ? SVector{3, T}(one(T), zero(T), zero(T)) :
          SVector{3, T}(zero(T), one(T), zero(T))
    u = cross(a, ref)
    u = u / norm(u)
    return T(2) * (u * transpose(u)) - I3
end

"""
    rotation_2d_between_tangents(t0, t1) -> SMatrix{2, 2, T, 4}

Compute the exact closed-form `SO(2)` rotation mapping 2D direction `t0` to `t1`
(`C^∞` on the full circle `[0, 2π)`).
"""
function rotation_2d_between_tangents(
        t0::SVector{2, T}, t1::SVector{2, T}
)::SMatrix{2, 2, T, 4} where {T <: AbstractFloat}
    l0, l1 = norm(t0), norm(t1)
    (l0 > floatmin(T) && l1 > floatmin(T)) ||
        return SMatrix{2, 2, T, 4}(one(T), zero(T), zero(T), one(T))
    a, b = t0 / l0, t1 / l1
    c = a[1] * b[1] + a[2] * b[2]
    s = a[1] * b[2] - a[2] * b[1]
    return SMatrix{2, 2, T, 4}(c, s, -s, c)
end

@inline function _current_face_normal(
        X_surf::AbstractMatrix{T}, conn::RotationConnectivity{T}, p::Int
)::SVector{3, T} where {T <: AbstractFloat}
    @inbounds begin
        b4 = 4 * (p - 1)
        p1 = _col3(X_surf, conn.face_nodes[b4 + 1])
        p2 = _col3(X_surf, conn.face_nodes[b4 + 2])
        p3 = _col3(X_surf, conn.face_nodes[b4 + 3])
        if conn.face_types[p] == UInt8(3)
            return _face_normal_area(p1, p2, p3)[1]
        end
        p4 = _col3(X_surf, conn.face_nodes[b4 + 4])
        return _face_normal_area(p1, p2, p3, p4)[1]
    end
end

"""
    extract_surface_transforms!(M_surf, b_surf, X_surf, x_surf0, conn, extractor) -> nothing

Populate local rotations `M_surf` (`Vector{SMatrix{3,3,T,9}}`) and rigid-motion
translations `b_surf[i] = x_s,i - M_i x_s,i⁰` for all surface nodes using `extractor`.
Zero-allocation and `Enzyme`-differentiable in both forward and reverse mode.
"""
function extract_surface_transforms!(
        M_surf::Vector{SMatrix{3, 3, T, 9}}, b_surf::Vector{SVector{3, T}},
        X_surf::AbstractMatrix{T}, x_surf0::AbstractMatrix{T},
        conn::RotationConnectivity{T}, ext::ProcrustesRotationExtractor{T}
) where {T <: AbstractFloat}
    we, wf = ext.edge_weight, ext.normal_weight
    @inbounds for i in 1:conn.n_surf
        xi0, xi = _col3(x_surf0, i), _col3(X_surf, i)
        H = zero(SMatrix{3, 3, T, 9})
        for e in conn.edge_offsets[i]:(conn.edge_offsets[i + 1] - 1)
            dv = _col3(X_surf, conn.edge_neighbors[e]) - xi
            dn = norm(dv)
            if dn > floatmin(T)
                H += (we / dn) * (dv * transpose(_col3(conn.edge_u0, e)))
            end
        end
        for p in conn.face_offsets[i]:(conn.face_offsets[i + 1] - 1)
            nf = _current_face_normal(X_surf, conn, p)
            H += wf * (nf * transpose(_col3(conn.face_n0, p)))
        end
        for s in conn.sym_offsets[i]:(conn.sym_offsets[i + 1] - 1)
            Hm = conn.sym_mats[s]
            H = T(0.5) * (H + Hm * H * Hm)
        end
        Mi = polar_so3(H)
        M_surf[i] = Mi
        b_surf[i] = xi - Mi * xi0
    end
    return nothing
end

function extract_surface_transforms!(
        M_surf::Vector{SMatrix{3, 3, T, 9}}, b_surf::Vector{SVector{3, T}},
        X_surf::AbstractMatrix{T}, x_surf0::AbstractMatrix{T},
        conn::RotationConnectivity{T}, ::RodriguesRotationExtractor
) where {T <: AbstractFloat}
    @inbounds for i in 1:conn.n_surf
        xi0, xi = _col3(x_surf0, i), _col3(X_surf, i)
        n_acc = zero(SVector{3, T})
        for p in conn.face_offsets[i]:(conn.face_offsets[i + 1] - 1)
            n_acc += conn.face_weights[p] * _current_face_normal(X_surf, conn, p)
        end
        for s in conn.sym_offsets[i]:(conn.sym_offsets[i + 1] - 1)
            Hm = conn.sym_mats[s]
            n_acc = T(0.5) * (n_acc + Hm * n_acc)
        end
        Mi = rodrigues_between_normals(_col3(conn.node_n0, i), n_acc)
        M_surf[i] = Mi
        b_surf[i] = xi - Mi * xi0
    end
    return nothing
end
