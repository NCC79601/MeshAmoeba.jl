# Forward single-node kernel computing optional primal and exact linear shadow.
@inline function _eval_node_tree_fwd(
        x0::SVector{Dim, T},
        M_surf::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_surf::AbstractVector{SVector{Dim, T}},
        M_tree::AbstractVector{SMatrix{Dim, Dim, T, D2}},
        b_tree::AbstractVector{SVector{Dim, T}},
        dM_surf, db_surf, dM_tree, db_tree,
        topo::IDWarpTopology{Dim, T}
)::Tuple{SVector{Dim, T}, SVector{Dim, T}, T} where {Dim, T <: AbstractFloat, D2}
    tree = topo.tree
    left, right, sidx, eidx, perm = tree.left, tree.right, tree.start_idx, tree.end_idx,
    tree.perm
    x_surf0, area0 = topo.x_surf0, topo.area0
    tree_area, tree_count = topo.tree_area, topo.tree_count
    tree_centroid, tree_rcut_sq = topo.tree_centroid, topo.tree_rcut_sq
    L_def, a_exp, b_exp, alpha = topo.L_def, topo.a_exp, topo.b_exp, topo.alpha
    weighted = topo.pushup_mode == :area_weighted
    sym = topo.symmetry
    n_grp = n_group_elements(sym)

    stack_nid = MVector{64, Int}(undef)
    stack_w = MVector{64, T}(undef)
    num_acc = zero(SVector{Dim, T})
    dnum_acc = zero(SVector{Dim, T})
    den_acc = zero(T)

    @inbounds for g in 1:n_grp
        xq = group_transform_query(sym, g, x0)
        num_g = zero(SVector{Dim, T})
        dnum_g = zero(SVector{Dim, T})
        sp = 1
        stack_nid[1] = 1
        stack_w[1] = one(T)
        while sp > 0
            nid = stack_nid[sp]
            w_cur = stack_w[sp]
            sp -= 1
            c = tree_centroid[nid]
            dc = xq - c
            d_sq = dot(dc, dc)
            s_lump = _idw_tree_lump_weight(d_sq, tree_rcut_sq[nid])
            if s_lump > zero(T)
                win = group_window_weight(sym, g, x0, c)
                if win > zero(T)
                    w = (w_cur * s_lump) *
                        (weighted ? tree_area[nid] : T(tree_count[nid])) *
                        win * idw_distance_weight(d_sq, L_def, alpha, a_exp, b_exp)
                    num_g += w * (M_tree[nid] * xq + b_tree[nid] - xq)
                    if dM_tree !== nothing
                        dnum_g += w * (dM_tree[nid] * xq)
                    end
                    if db_tree !== nothing
                        dnum_g += w * db_tree[nid]
                    end
                    den_acc += w
                end
            end
            w_rem = w_cur * (one(T) - s_lump)
            if w_rem > zero(T)
                l = left[nid]
                if l == 0
                    for idx in sidx[nid]:eidx[nid]
                        s = perm[idx]
                        xs0 = _load_col_sv(x_surf0, s, Val(Dim))
                        dx = xq - xs0
                        dp_sq = dot(dx, dx)
                        if dp_sq <= floatmin(T)
                            disp = M_surf[s] * xs0 + b_surf[s] - xs0
                            ddisp = (dM_surf === nothing ? zero(SMatrix{Dim, Dim, T, D2}) :
                                     dM_surf[s]) * xs0 +
                                    (db_surf === nothing ? zero(SVector{Dim, T}) :
                                     db_surf[s])
                            return (x0 + group_rotate_numerator(sym, g, disp),
                                group_rotate_numerator(sym, g, ddisp), -one(T))
                        end
                        win = group_window_weight(sym, g, x0, xs0)
                        win <= zero(T) && continue
                        w = w_rem * (weighted ? area0[s] : one(T)) * win *
                            idw_distance_weight(dp_sq, L_def, alpha, a_exp, b_exp)
                        num_g += w * (M_surf[s] * xq + b_surf[s] - xq)
                        if dM_surf !== nothing
                            dnum_g += w * (dM_surf[s] * xq)
                        end
                        if db_surf !== nothing
                            dnum_g += w * db_surf[s]
                        end
                        den_acc += w
                    end
                else
                    sp += 1
                    stack_nid[sp] = right[nid]
                    stack_w[sp] = w_rem
                    sp += 1
                    stack_nid[sp] = l
                    stack_w[sp] = w_rem
                end
            end
        end
        num_acc += group_rotate_numerator(sym, g, num_g)
        dnum_acc += group_rotate_numerator(sym, g, dnum_g)
    end
    if den_acc > zero(T)
        inv_d = one(T) / den_acc
        return (x0 + num_acc * inv_d, dnum_acc * inv_d, den_acc)
    end
    return (x0, zero(SVector{Dim, T}), zero(T))
end

# Reverse single-node kernel re-traversing exact same tree with zero index tape.
@inline function _eval_node_tree_rev!(
        x0::SVector{Dim, T},
        gx::SVector{Dim, T},
        den_v::T,
        dM_surf, db_surf, dM_tree, db_tree,
        topo::IDWarpTopology{Dim, T}
) where {Dim, T <: AbstractFloat}
    iszero(den_v) && return nothing
    tree = topo.tree
    left, right, sidx, eidx, perm = tree.left, tree.right, tree.start_idx, tree.end_idx,
    tree.perm
    x_surf0, area0 = topo.x_surf0, topo.area0
    tree_area, tree_count = topo.tree_area, topo.tree_count
    tree_centroid, tree_rcut_sq = topo.tree_centroid, topo.tree_rcut_sq
    L_def, a_exp, b_exp, alpha = topo.L_def, topo.a_exp, topo.b_exp, topo.alpha
    weighted = topo.pushup_mode == :area_weighted
    sym = topo.symmetry
    n_grp = n_group_elements(sym)
    shell_mul = T(_IDW_TREE_SHELL_MUL)

    if den_v < zero(T)
        stack = MVector{64, Int}(undef)
        @inbounds for g in 1:n_grp
            xq = group_transform_query(sym, g, x0)
            sp = 1
            stack[1] = 1
            while sp > 0
                nid = stack[sp]
                sp -= 1
                c = tree_centroid[nid]
                dc = xq - c
                d_sq = dot(dc, dc)
                l = left[nid]
                if d_sq <= floatmin(T) || d_sq < shell_mul * tree_rcut_sq[nid]
                    if l == 0
                        for idx in sidx[nid]:eidx[nid]
                            s = perm[idx]
                            xs0 = _load_col_sv(x_surf0, s, Val(Dim))
                            dx = xq - xs0
                            if dot(dx, dx) <= floatmin(T)
                                gg = group_rotate_numerator_adj(sym, g, gx)
                                dM_surf !== nothing && (dM_surf[s] += gg * transpose(xs0))
                                db_surf !== nothing && (db_surf[s] += gg)
                                return nothing
                            end
                        end
                    else
                        sp += 1
                        stack[sp] = right[nid]
                        sp += 1
                        stack[sp] = l
                    end
                end
            end
        end
        return nothing
    end

    stack_nid = MVector{64, Int}(undef)
    stack_w = MVector{64, T}(undef)
    g_num = gx / den_v
    @inbounds for g in 1:n_grp
        xq = group_transform_query(sym, g, x0)
        gg = group_rotate_numerator_adj(sym, g, g_num)
        sp = 1
        stack_nid[1] = 1
        stack_w[1] = one(T)
        while sp > 0
            nid = stack_nid[sp]
            w_cur = stack_w[sp]
            sp -= 1
            c = tree_centroid[nid]
            dc = xq - c
            d_sq = dot(dc, dc)
            s_lump = _idw_tree_lump_weight(d_sq, tree_rcut_sq[nid])
            if s_lump > zero(T)
                win = group_window_weight(sym, g, x0, c)
                if win > zero(T)
                    w = (w_cur * s_lump) *
                        (weighted ? tree_area[nid] : T(tree_count[nid])) *
                        win * idw_distance_weight(d_sq, L_def, alpha, a_exp, b_exp)
                    wg = w * gg
                    dM_tree !== nothing && (dM_tree[nid] += wg * transpose(xq))
                    db_tree !== nothing && (db_tree[nid] += wg)
                end
            end
            w_rem = w_cur * (one(T) - s_lump)
            if w_rem > zero(T)
                l = left[nid]
                if l == 0
                    for idx in sidx[nid]:eidx[nid]
                        s = perm[idx]
                        xs0 = _load_col_sv(x_surf0, s, Val(Dim))
                        dx = xq - xs0
                        dp_sq = dot(dx, dx)
                        win = group_window_weight(sym, g, x0, xs0)
                        win <= zero(T) && continue
                        w = w_rem * (weighted ? area0[s] : one(T)) * win *
                            idw_distance_weight(dp_sq, L_def, alpha, a_exp, b_exp)
                        wg = w * gg
                        dM_surf !== nothing && (dM_surf[s] += wg * transpose(xq))
                        db_surf !== nothing && (db_surf[s] += wg)
                    end
                else
                    sp += 1
                    stack_nid[sp] = right[nid]
                    stack_w[sp] = w_rem
                    sp += 1
                    stack_nid[sp] = l
                    stack_w[sp] = w_rem
                end
            end
        end
    end
    return nothing
end

function _eval_rev_chunk!(
        dX_vol_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        dX_surf, dM_surf, db_surf, dM_tree, db_tree,
        den::Vector{T},
        topo::IDWarpTopology{Dim, T},
        v_lo::Int, v_hi::Int
) where {Dim, T <: AbstractFloat}
    v2s = topo.vol_to_surf_idx
    zv = zero(SVector{Dim, T})
    @inbounds for v in v_lo:v_hi
        gx = _load_col_sv(dX_vol_out, v, Val(Dim))
        _store_col_sv!(dX_vol_out, v, zv)
        gx == zv && continue
        s_idx = v2s[v]
        if s_idx > 0
            if dX_surf !== nothing
                for d in 1:Dim
                    dX_surf[d, s_idx] += gx[d]
                end
            end
        else
            x0 = _load_col_sv(X_vol0, v, Val(Dim))
            _eval_node_tree_rev!(x0, gx, den[v], dM_surf, db_surf, dM_tree, db_tree, topo)
        end
    end
    return nothing
end

function _tree_chunk_count(n_vol::Int, threaded::Bool, n_chunks::Int)::Int
    n_vol == 0 && return 0
    if threaded && Threads.nthreads() > 1 && n_vol >= 64
        return n_chunks > 0 ? min(n_chunks, n_vol) : min(Threads.nthreads(), n_vol)
    end
    return 1
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(_eval_idwarp_tree_kernel!)},
        ::Type{RT},
        X_vol_out::Annotation{<:AbstractMatrix{T}},
        X_vol0::Const{<:AbstractMatrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        M_surf::Annotation,
        b_surf::Annotation,
        M_tree::Annotation,
        b_tree::Annotation,
        topo::Const{<:IDWarpTopology{Dim, T}},
        threaded::Const{Bool},
        n_chunks::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    n_vol = size(X_vol0.val, 2)
    n_vol == 0 && return nothing
    v2s = topo.val.vol_to_surf_idx
    dX_s = X_surf isa Const ? nothing : X_surf.dval
    dM_s = M_surf isa Const ? nothing : M_surf.dval
    db_s = b_surf isa Const ? nothing : b_surf.dval
    dM_t = M_tree isa Const ? nothing : M_tree.dval
    db_t = b_tree isa Const ? nothing : b_tree.dval
    # Always write primal `X_out.val`: downstream nonlinear stages (e.g. `sincos` in
    # `_flowpath_stage_a_range!`) read this mutated buffer even under `Forward` without `WithPrimal`.
    want_p = true
    want_s = !(X_vol_out isa Const)
    nc = _tree_chunk_count(n_vol, threaded.val, n_chunks.val)

    run_range = (v_lo, v_hi) -> @inbounds for v in v_lo:v_hi
        s_idx = v2s[v]
        if s_idx > 0
            want_p &&
                _store_col_sv!(X_vol_out.val, v, _load_col_sv(X_surf.val, s_idx, Val(Dim)))
            want_s && _store_col_sv!(
                X_vol_out.dval, v,
                dX_s === nothing ? zero(SVector{Dim, T}) :
                _load_col_sv(dX_s, s_idx, Val(Dim))
            )
        else
            x0 = _load_col_sv(X_vol0.val, v, Val(Dim))
            xp, dxp, _ = _eval_node_tree_fwd(
                x0, M_surf.val, b_surf.val, M_tree.val, b_tree.val,
                dM_s, db_s, dM_t, db_t, topo.val
            )
            want_p && _store_col_sv!(X_vol_out.val, v, xp)
            want_s && _store_col_sv!(X_vol_out.dval, v, dxp)
        end
    end

    if nc > 1
        Threads.@threads :static for c in 1:nc
            run_range(div((c - 1) * n_vol, nc) + 1, div(c * n_vol, nc))
        end
    else
        run_range(1, n_vol)
    end
    return nothing
end

function EnzymeRules.augmented_primal(
        config::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_eval_idwarp_tree_kernel!)},
        ::Type{RT},
        X_vol_out::Annotation{<:AbstractMatrix{T}},
        X_vol0::Const{<:AbstractMatrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        M_surf::Annotation,
        b_surf::Annotation,
        M_tree::Annotation,
        b_tree::Annotation,
        topo::Const{<:IDWarpTopology{Dim, T}},
        threaded::Const{Bool},
        n_chunks::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    n_vol = size(X_vol0.val, 2)
    den = Vector{T}(undef, n_vol)
    n_vol == 0 && return EnzymeRules.AugmentedReturn(nothing, nothing, den)
    v2s = topo.val.vol_to_surf_idx
    nc = _tree_chunk_count(n_vol, threaded.val, n_chunks.val)

    run_range = (v_lo, v_hi) -> @inbounds for v in v_lo:v_hi
        s_idx = v2s[v]
        if s_idx > 0
            _store_col_sv!(X_vol_out.val, v, _load_col_sv(X_surf.val, s_idx, Val(Dim)))
            den[v] = zero(T)
        else
            x0 = _load_col_sv(X_vol0.val, v, Val(Dim))
            xp, _, dv = _eval_node_tree_fwd(
                x0, M_surf.val, b_surf.val, M_tree.val, b_tree.val,
                nothing, nothing, nothing, nothing, topo.val
            )
            _store_col_sv!(X_vol_out.val, v, xp)
            den[v] = dv
        end
    end

    if nc > 1
        Threads.@threads :static for c in 1:nc
            run_range(div((c - 1) * n_vol, nc) + 1, div(c * n_vol, nc))
        end
    else
        run_range(1, n_vol)
    end
    return EnzymeRules.AugmentedReturn(nothing, nothing, den)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_eval_idwarp_tree_kernel!)},
        ::Type{RT},
        den::Vector{T},
        X_vol_out::Annotation{<:AbstractMatrix{T}},
        X_vol0::Const{<:AbstractMatrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        M_surf::Annotation,
        b_surf::Annotation,
        M_tree::Annotation,
        b_tree::Annotation,
        topo::Const{<:IDWarpTopology{Dim, T}},
        threaded::Const{Bool},
        n_chunks::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    ret = (nothing, nothing, nothing, nothing, nothing,
        nothing, nothing, nothing, nothing, nothing)
    (X_vol_out isa Const) && return ret
    n_vol = size(X_vol0.val, 2)
    n_vol == 0 && return ret
    dX_s = X_surf isa Const ? nothing : X_surf.dval
    dM_s = M_surf isa Const ? nothing : M_surf.dval
    db_s = b_surf isa Const ? nothing : b_surf.dval
    dM_t = M_tree isa Const ? nothing : M_tree.dval
    db_t = b_tree isa Const ? nothing : b_tree.dval
    nc = _tree_chunk_count(n_vol, threaded.val, n_chunks.val)

    if nc == 1
        _eval_rev_chunk!(
            X_vol_out.dval, X_vol0.val, dX_s, dM_s, db_s, dM_t, db_t, den, topo.val, 1, n_vol
        )
        return ret
    end

    # Static-chunked per-thread shadow buffers reduced in fixed ascending order c = 1:nc.
    xs_bufs = dX_s === nothing ? nothing : [zeros(T, size(dX_s)) for _ in 1:nc]
    ms_bufs = dM_s === nothing ? nothing : [zero(dM_s) for _ in 1:nc]
    bs_bufs = db_s === nothing ? nothing : [zero(db_s) for _ in 1:nc]
    mt_bufs = dM_t === nothing ? nothing : [zero(dM_t) for _ in 1:nc]
    bt_bufs = db_t === nothing ? nothing : [zero(db_t) for _ in 1:nc]

    Threads.@threads :static for c in 1:nc
        v_lo = div((c - 1) * n_vol, nc) + 1
        v_hi = div(c * n_vol, nc)
        _eval_rev_chunk!(
            X_vol_out.dval, X_vol0.val,
            xs_bufs === nothing ? nothing : xs_bufs[c],
            ms_bufs === nothing ? nothing : ms_bufs[c],
            bs_bufs === nothing ? nothing : bs_bufs[c],
            mt_bufs === nothing ? nothing : mt_bufs[c],
            bt_bufs === nothing ? nothing : bt_bufs[c],
            den, topo.val, v_lo, v_hi
        )
    end
    for c in 1:nc
        xs_bufs !== nothing && (dX_s .+= xs_bufs[c])
        ms_bufs !== nothing && (dM_s .+= ms_bufs[c])
        bs_bufs !== nothing && (db_s .+= bs_bufs[c])
        mt_bufs !== nothing && (dM_t .+= mt_bufs[c])
        bt_bufs !== nothing && (db_t .+= bt_bufs[c])
    end
    return ret
end

function _eval_rev_subset_chunk!(
        dX_out::AbstractMatrix{T},
        X_vol0::AbstractMatrix{T},
        dX_surf, dM_surf, db_surf, dM_tree, db_tree,
        den::Vector{T},
        topo::IDWarpTopology{Dim, T},
        node_indices::AbstractVector{Int},
        k_lo::Int, k_hi::Int
) where {Dim, T <: AbstractFloat}
    v2s = topo.vol_to_surf_idx
    zv = zero(SVector{Dim, T})
    @inbounds for k in k_lo:k_hi
        gx = _load_col_sv(dX_out, k, Val(Dim))
        _store_col_sv!(dX_out, k, zv)
        gx == zv && continue
        v = node_indices[k]
        s_idx = v2s[v]
        if s_idx > 0
            if dX_surf !== nothing
                for d in 1:Dim
                    dX_surf[d, s_idx] += gx[d]
                end
            end
        else
            x0 = _load_col_sv(X_vol0, v, Val(Dim))
            _eval_node_tree_rev!(x0, gx, den[k], dM_surf, db_surf, dM_tree, db_tree, topo)
        end
    end
    return nothing
end

function EnzymeRules.forward(
        config::EnzymeRules.FwdConfigWidth{1},
        ::Const{typeof(_eval_idwarp_tree_subset_kernel!)},
        ::Type{RT},
        X_out::Annotation{<:AbstractMatrix{T}},
        X_vol0::Const{<:AbstractMatrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        M_surf::Annotation,
        b_surf::Annotation,
        M_tree::Annotation,
        b_tree::Annotation,
        topo::Const{<:IDWarpTopology{Dim, T}},
        node_indices::Const{<:AbstractVector{Int}},
        threaded::Const{Bool},
        n_chunks::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    n_sub = length(node_indices.val)
    n_sub == 0 && return nothing
    v2s = topo.val.vol_to_surf_idx
    dX_s = X_surf isa Const ? nothing : X_surf.dval
    dM_s = M_surf isa Const ? nothing : M_surf.dval
    db_s = b_surf isa Const ? nothing : b_surf.dval
    dM_t = M_tree isa Const ? nothing : M_tree.dval
    db_t = b_tree isa Const ? nothing : b_tree.dval
    # Always write primal `X_out.val`: downstream nonlinear stages (e.g. `sincos` in
    # `_flowpath_stage_a_range!`) read this mutated buffer even under `Forward` without `WithPrimal`.
    want_p = true
    want_s = !(X_out isa Const)
    nc = _tree_chunk_count(n_sub, threaded.val, n_chunks.val)

    run_range = (k_lo, k_hi) -> @inbounds for k in k_lo:k_hi
        v = node_indices.val[k]
        s_idx = v2s[v]
        if s_idx > 0
            want_p &&
                _store_col_sv!(X_out.val, k, _load_col_sv(X_surf.val, s_idx, Val(Dim)))
            want_s && _store_col_sv!(
                X_out.dval, k,
                dX_s === nothing ? zero(SVector{Dim, T}) :
                _load_col_sv(dX_s, s_idx, Val(Dim))
            )
        else
            x0 = _load_col_sv(X_vol0.val, v, Val(Dim))
            xp, dxp, _ = _eval_node_tree_fwd(
                x0, M_surf.val, b_surf.val, M_tree.val, b_tree.val,
                dM_s, db_s, dM_t, db_t, topo.val
            )
            want_p && _store_col_sv!(X_out.val, k, xp)
            want_s && _store_col_sv!(X_out.dval, k, dxp)
        end
    end

    if nc > 1
        Threads.@threads :static for c in 1:nc
            run_range(div((c - 1) * n_sub, nc) + 1, div(c * n_sub, nc))
        end
    else
        run_range(1, n_sub)
    end
    return nothing
end

function EnzymeRules.augmented_primal(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_eval_idwarp_tree_subset_kernel!)},
        ::Type{RT},
        X_out::Annotation{<:AbstractMatrix{T}},
        X_vol0::Const{<:AbstractMatrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        M_surf::Annotation,
        b_surf::Annotation,
        M_tree::Annotation,
        b_tree::Annotation,
        topo::Const{<:IDWarpTopology{Dim, T}},
        node_indices::Const{<:AbstractVector{Int}},
        threaded::Const{Bool},
        n_chunks::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    n_sub = length(node_indices.val)
    den = Vector{T}(undef, n_sub)
    n_sub == 0 && return EnzymeRules.AugmentedReturn(nothing, nothing, den)
    v2s = topo.val.vol_to_surf_idx
    nc = _tree_chunk_count(n_sub, threaded.val, n_chunks.val)

    run_range = (k_lo, k_hi) -> @inbounds for k in k_lo:k_hi
        v = node_indices.val[k]
        s_idx = v2s[v]
        if s_idx > 0
            _store_col_sv!(X_out.val, k, _load_col_sv(X_surf.val, s_idx, Val(Dim)))
            den[k] = zero(T)
        else
            x0 = _load_col_sv(X_vol0.val, v, Val(Dim))
            xp, _, dv = _eval_node_tree_fwd(
                x0, M_surf.val, b_surf.val, M_tree.val, b_tree.val,
                nothing, nothing, nothing, nothing, topo.val
            )
            _store_col_sv!(X_out.val, k, xp)
            den[k] = dv
        end
    end

    if nc > 1
        Threads.@threads :static for c in 1:nc
            run_range(div((c - 1) * n_sub, nc) + 1, div(c * n_sub, nc))
        end
    else
        run_range(1, n_sub)
    end
    return EnzymeRules.AugmentedReturn(nothing, nothing, den)
end

function EnzymeRules.reverse(
        ::EnzymeRules.RevConfigWidth{1},
        ::Const{typeof(_eval_idwarp_tree_subset_kernel!)},
        ::Type{RT},
        den::Vector{T},
        X_out::Annotation{<:AbstractMatrix{T}},
        X_vol0::Const{<:AbstractMatrix{T}},
        X_surf::Annotation{<:AbstractMatrix{T}},
        M_surf::Annotation,
        b_surf::Annotation,
        M_tree::Annotation,
        b_tree::Annotation,
        topo::Const{<:IDWarpTopology{Dim, T}},
        node_indices::Const{<:AbstractVector{Int}},
        threaded::Const{Bool},
        n_chunks::Const{Int}
) where {RT, Dim, T <: AbstractFloat}
    ret = (nothing, nothing, nothing, nothing, nothing,
        nothing, nothing, nothing, nothing, nothing, nothing)
    (X_out isa Const) && return ret
    n_sub = length(node_indices.val)
    n_sub == 0 && return ret
    dX_s = X_surf isa Const ? nothing : X_surf.dval
    dM_s = M_surf isa Const ? nothing : M_surf.dval
    db_s = b_surf isa Const ? nothing : b_surf.dval
    dM_t = M_tree isa Const ? nothing : M_tree.dval
    db_t = b_tree isa Const ? nothing : b_tree.dval
    nc = _tree_chunk_count(n_sub, threaded.val, n_chunks.val)

    if nc == 1
        _eval_rev_subset_chunk!(
            X_out.dval, X_vol0.val, dX_s, dM_s, db_s, dM_t, db_t,
            den, topo.val, node_indices.val, 1, n_sub
        )
        return ret
    end

    xs_bufs = dX_s === nothing ? nothing : [zeros(T, size(dX_s)) for _ in 1:nc]
    ms_bufs = dM_s === nothing ? nothing : [zero(dM_s) for _ in 1:nc]
    bs_bufs = db_s === nothing ? nothing : [zero(db_s) for _ in 1:nc]
    mt_bufs = dM_t === nothing ? nothing : [zero(dM_t) for _ in 1:nc]
    bt_bufs = db_t === nothing ? nothing : [zero(db_t) for _ in 1:nc]

    Threads.@threads :static for c in 1:nc
        k_lo = div((c - 1) * n_sub, nc) + 1
        k_hi = div(c * n_sub, nc)
        _eval_rev_subset_chunk!(
            X_out.dval, X_vol0.val,
            xs_bufs === nothing ? nothing : xs_bufs[c],
            ms_bufs === nothing ? nothing : ms_bufs[c],
            bs_bufs === nothing ? nothing : bs_bufs[c],
            mt_bufs === nothing ? nothing : mt_bufs[c],
            bt_bufs === nothing ? nothing : bt_bufs[c],
            den, topo.val, node_indices.val, k_lo, k_hi
        )
    end
    for c in 1:nc
        xs_bufs !== nothing && (dX_s .+= xs_bufs[c])
        ms_bufs !== nothing && (dM_s .+= ms_bufs[c])
        bs_bufs !== nothing && (db_s .+= bs_bufs[c])
        mt_bufs !== nothing && (dM_t .+= mt_bufs[c])
        bt_bufs !== nothing && (db_t .+= bt_bufs[c])
    end
    return ret
end
