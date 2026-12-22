function _escape_applescript(s::AbstractString)::String
    return replace(replace(String(s), "\\" => "\\\\"), "\"" => "\\\"")
end

function _escape_powershell(s::AbstractString)::String
    return replace(String(s), "'" => "''")
end

"""
    _build_picker_cmd(mode, title, extensions, multiple; os_kind, has_zenity, has_kdialog) -> Union{Nothing, Tuple{Symbol, Cmd}}

Construct a safe `Cmd` array for the native system file/directory picker without shell
interpolation. Returns `nothing` when no supported picker binary is available.
"""
function _build_picker_cmd(
        mode::AbstractString,
        title::AbstractString,
        extensions::Vector{String},
        multiple::Bool;
        os_kind::Symbol = Sys.isapple() ? :macos : Sys.iswindows() ? :windows : :linux,
        has_zenity::Bool = Sys.which("zenity") !== nothing,
        has_kdialog::Bool = Sys.which("kdialog") !== nothing
)
    clean_exts = String[]
    for e in extensions
        tok = replace(lowercase(strip(e)), r"^\." => "")
        !isempty(tok) && occursin(r"^[a-z0-9_+-]+$", tok) && push!(clean_exts, tok)
    end
    safe_title = replace(String(title), r"[\x00-\x1f\x7f\u2028\u2029]" => "")
    if length(safe_title) > 120
        safe_title = first(safe_title, 120)
    end
    if os_kind === :macos
        prompt_title = safe_title
        if mode == "open_file" && !isempty(clean_exts)
            hint = join(clean_exts, ", ")
            if !any(e -> occursin(e, lowercase(prompt_title)), clean_exts)
                prompt_title = "$prompt_title ($hint)"
            end
        end
        t_esc = _escape_applescript(prompt_title)
        script = if mode == "open_dir"
            "POSIX path of (choose folder with prompt \"$t_esc\")"
        elseif mode == "save_file"
            "POSIX path of (choose file name with prompt \"$t_esc\")"
        elseif multiple
            # Omit `of type {...}` on macOS so Finder never greys out CFD/CAD/YAML extensions.
            "set fs to choose file with prompt \"$t_esc\" with multiple selections allowed\n" *
            "set out to \"\"\nrepeat with f in fs\nset out to out & POSIX path of f & linefeed\nend repeat\nout"
        else
            "POSIX path of (choose file with prompt \"$t_esc\")"
        end
        return (:osascript, Cmd(["osascript", "-e", script]))
    elseif os_kind === :linux
        if has_zenity
            args = String["zenity", "--file-selection", "--title=$safe_title"]
            if mode == "open_dir"
                push!(args, "--directory")
            elseif mode == "save_file"
                push!(args, "--save", "--confirm-overwrite")
            elseif multiple
                push!(args, "--multiple", "--separator=\n")
            end
            if mode != "open_dir" && !isempty(clean_exts)
                pats = join(["*.$e" for e in clean_exts], " ")
                push!(args, "--file-filter=Supported ($pats) | $pats")
                push!(args, "--file-filter=All files | *")
            end
            return (:zenity, Cmd(args))
        elseif has_kdialog
            args = String["kdialog", "--title", safe_title]
            if mode == "open_dir"
                push!(args, "--getexistingdirectory")
            elseif mode == "save_file"
                push!(args, "--getsavefilename")
            else
                push!(args, "--getopenfilename")
                multiple && push!(args, "--multiple", "--separate-output")
            end
            if mode != "open_dir" && !isempty(clean_exts)
                push!(args, ".", join(["*.$e" for e in clean_exts], " "))
            end
            return (:kdialog, Cmd(args))
        end
        return nothing
    elseif os_kind === :windows
        t_esc = _escape_powershell(safe_title)
        filt = isempty(clean_exts) ? "All files (*.*)|*.*" :
               "Supported|" * join(["*.$e" for e in clean_exts], ";") *
               "|All files (*.*)|*.*"
        f_esc = _escape_powershell(filt)
        ps = if mode == "open_dir"
            "Add-Type -AssemblyName System.Windows.Forms; \$d = New-Object System.Windows.Forms.FolderBrowserDialog; \$d.Description = '$t_esc'; if (\$d.ShowDialog() -eq 'OK') { \$d.SelectedPath }"
        elseif mode == "save_file"
            "Add-Type -AssemblyName System.Windows.Forms; \$d = New-Object System.Windows.Forms.SaveFileDialog; \$d.Title = '$t_esc'; \$d.Filter = '$f_esc'; if (\$d.ShowDialog() -eq 'OK') { \$d.FileName }"
        else
            multi_flag = multiple ? "true" : "false"
            "Add-Type -AssemblyName System.Windows.Forms; \$d = New-Object System.Windows.Forms.OpenFileDialog; \$d.Title = '$t_esc'; \$d.Filter = '$f_esc'; \$d.Multiselect = \$$multi_flag; if (\$d.ShowDialog() -eq 'OK') { \$d.FileNames }"
        end
        return (:powershell, Cmd(["powershell", "-NoProfile", "-Command", ps]))
    end
    return nothing
end

"""
    pick_system_path(body) -> Dict{String, Any}

Launch the native OS file or folder dialog OUTSIDE `st.lock`. Returns gracefully with
`available = false` when no desktop picker binary exists.
"""
function pick_system_path(body)::Dict{String, Any}
    mode = lowercase(strip(String(get(body, "mode", "open_file"))))
    mode in ("open_file", "save_file", "open_dir") ||
        throw(ArgumentError("Invalid picker mode `$mode`."))
    title = String(get(body, "title", "Select Path"))
    exts = haskey(body, "extensions") ? String[String(e) for e in body["extensions"]] :
           String[]
    multiple = Bool(get(body, "multiple", false))
    built = _build_picker_cmd(mode, title, exts, multiple)
    if built === nothing
        return Dict{String, Any}(
            "ok" => true, "available" => false, "cancelled" => true,
            "paths" => String[],
            "error" => "No native file picker available on this system."
        )
    end
    _, cmd = built
    out = IOBuffer()
    try
        run(pipeline(cmd; stdout = out, stderr = devnull))
    catch
        return Dict{String, Any}(
            "ok" => true, "available" => true, "cancelled" => true, "paths" => String[]
        )
    end
    txt = String(take!(out))
    paths = String[strip(line) for line in split(txt, r"\r?\n") if !isempty(strip(line))]
    return Dict{String, Any}(
        "ok" => true, "available" => true, "cancelled" => isempty(paths), "paths" => paths
    )
end
