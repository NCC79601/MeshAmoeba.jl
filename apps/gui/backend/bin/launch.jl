#!/usr/bin/env julia
using MeshAmoebaGUI

function _print_usage()
    println(
        """
Usage:
  julia -t auto --project=apps/gui/backend apps/gui/backend/bin/launch.jl [config.yml] [options]

Options:
  -c, --config <path>   Path to YAML configuration file (positional path also supported)
  --host <host>         Bind address (default: 127.0.0.1)
  --port <port>         TCP port (default: 8080)
  --open                Open the browser automatically
  -h, --help            Show this help message and exit
"""
    )
    return nothing
end

function _parse_cli(args::Vector{String})
    cfg_path = nothing
    host = "127.0.0.1"
    port = 8080
    open_browser = false
    i = 1
    while i <= length(args)
        a = args[i]
        if a in ("-h", "--help")
            _print_usage()
            return nothing
        elseif (a == "--config" || a == "-c") && i < length(args)
            cfg_path = args[i + 1]
            i += 2
        elseif startswith(a, "--config=")
            cfg_path = a[(length("--config=") + 1):end]
            i += 1
        elseif a == "--port" && i < length(args)
            port = parse(Int, args[i + 1])
            i += 2
        elseif startswith(a, "--port=")
            port = parse(Int, a[(length("--port=") + 1):end])
            i += 1
        elseif a == "--host" && i < length(args)
            host = args[i + 1]
            i += 2
        elseif startswith(a, "--host=")
            host = a[(length("--host=") + 1):end]
            i += 1
        elseif a == "--open"
            open_browser = true
            i += 1
        elseif !startswith(a, "-") && cfg_path === nothing
            cfg_path = a
            i += 1
        else
            error("Unrecognized CLI argument: $a")
        end
    end
    return cfg_path, host, port, open_browser
end

parsed = _parse_cli(ARGS)
if parsed !== nothing
    cfg_path, host, port, open_browser = parsed
    launch_gui(cfg_path; host = host, port = port, open_browser = open_browser)
end
