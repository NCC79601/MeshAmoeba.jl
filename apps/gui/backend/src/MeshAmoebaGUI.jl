"""
    MeshAmoebaGUI

Decoupled HTTP/WebSocket backend server for the MeshAmoeba.jl interactive Web GUI.
Zero web dependencies are added to the core `MeshAmoeba.jl` package.
"""
module MeshAmoebaGUI

using HTTP
using JSON3
using LinearAlgebra
using MeshAmoeba
using Random
using Sockets
using StaticArrays

export GUIState,
       load_case!,
       reset_state!,
       state_dict,
       pack_mag1_frame,
       pack_mag2_surface,
       pack_mag3_obstacle,
       unpack_mag_frame,
       eval_surface_fast!,
       eval_surface_and_constraints!,
       eval_constraints_only!,
       apply_cp_delta!,
       run_volume_quality!,
       extract_volume_slice,
       run_stress_test!,
       pick_system_path,
       handle_surface_constraints!,
       synthesize_workflow_from_state,
       compile_workflow_graph,
       push_undo_snapshot!,
       push_node_undo_snapshot!,
       push_deform_undo_snapshot!,
       sample_ffd_boundary_curves,
       infer_periodicity,
       compute_flowpath,
       NodeRecord,
       node_state_dict,
       update_node!,
       update_all_nodes!,
       reset_node!,
       compute_ffd_coverage,
       handle_http_request,
       launch_gui

include("protocol.jl")
include("state.jl")
include("ops.jl")
include("ffd_ops.jl")
include("diagnostics.jl")
include("fs_picker.jl")
include("mesh_ops.jl")
include("geometry_ops.jl")
include("workflow.jl")
include("dag_engine.jl")
include("server.jl")

"""
    launch_gui(cfg_path = nothing; host = "127.0.0.1", port = 8080, dist_dir = ..., open_browser = false)

Start the MeshAmoeba GUI HTTP + WebSocket server on `host:port`, optionally loading
`cfg_path` immediately and serving the compiled frontend bundle from `dist_dir`.
"""
function launch_gui(
        cfg_path::Union{Nothing, AbstractString} = nothing;
        host::AbstractString = "127.0.0.1",
        port::Int = 8080,
        dist_dir::AbstractString = normpath(joinpath(
            @__DIR__, "..", "..", "frontend", "dist")),
        open_browser::Bool = false
)
    st = GUIState()
    if cfg_path !== nothing && !isempty(cfg_path)
        load_case!(st, cfg_path)
    end
    url = "http://$(host):$(port)"
    println("MeshAmoeba GUI server listening on $(url)")
    if open_browser
        try
            cmd = Sys.isapple() ? `open $url` :
                  Sys.iswindows() ? `cmd /c start "" $url` : `xdg-open $url`
            run(cmd; wait = false)
        catch err
            @warn "Could not open browser automatically" exception = err
        end
    end
    server = start_server(st; host = host, port = port, dist_dir = dist_dir)
    try
        wait(server)
    catch err
        err isa InterruptException || rethrow()
    finally
        close(server)
    end
    return nothing
end

end # module MeshAmoebaGUI
