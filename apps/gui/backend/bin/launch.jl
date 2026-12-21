#!/usr/bin/env julia
using MeshAmoebaGUI

function _parse_cli(args::Vector{String})
    cfg_path = nothing
    host = "127.0.0.1"
    port = 8080
    open_browser = false
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--port" && i < length(args)
            port = parse(Int, args[i + 1])
            i += 2
        elseif a == "--host" && i < length(args)
            host = args[i + 1]
            i += 2
        elseif a == "--open"
            open_browser = true
            i += 1
        elseif !startswith(a, "--") && cfg_path === nothing
            cfg_path = a
            i += 1
        else
            error("Unrecognized CLI argument: $a")
        end
    end
    return cfg_path, host, port, open_browser
end

cfg_path, host, port, open_browser = _parse_cli(ARGS)
launch_gui(cfg_path; host = host, port = port, open_browser = open_browser)
