include("data.jl")

"""
    plot_shift_f0_map(results_dir; market_gsk, output_path, timesteps=nothing,
                      initial_timestep=nothing, initial_line=nothing, kwargs...)

Build one offline interactive HTML map for every REFDAY scenario directly inside
`results_dir` (or for `results_dir` itself if it is a scenario). Scenarios, model
hours, components, nodes and AC lines are discovered from saved records. The HTML
provides timestep, scenario, component and line selectors plus SVG/PNG export.

`market_gsk` must be the actual market GSK strategy, or a dictionary mapping every
scenario directory name to its strategy. It is required because the result files
do not persist ModelSetup. Static and time-dependent strategies are supported.
Reconstructed F0 must agree with the saved day-ahead RAM F0.

Keywords:
- `output_path=joinpath(results_dir,"analysis","shift_f0_map.html")`.
- `timesteps=nothing`: include all saved REFDAY timesteps; otherwise an iterable
  of integer model times. The HTML offers the union, with unavailable scenarios
  disabled at each time. Missing data are never interpolated.
- `initial_timestep=nothing`, `initial_line=nothing`: first available by default.
- `scenarios=nothing`: optional scenario folder names to include; all by default.
- `scenario_labels=Dict()`: optional labels keyed by exact directory name.
- `normalize_empty=:flat`: must match the run's market-GSK setting.
- `chunk_size=64`: timesteps per compressed, embedded data block.
- `atol=1e-6`: absolute tolerance in MW for saved-result identity checks.
- `binding_atol=0.001`, `binding_rtol=0.0001`: binding/slack tolerances in MW
  and relative to saved fmax. These are reported in the manifest.
- `line_width=1.0`: starting value of the map's line-width slider, as a multiple
  of the automatic density-dependent width (0.25–2.5). Viewers can still change it.
- `assets_dir=joinpath(@__DIR__,"assets")`, `verbose=true`.

All scenarios must share node IDs, zones, coordinates and line/DC topology for a
single comparable map. Each scenario uses its own parameters and PTDF. Scenarios
without REFDAY records are reported as skipped; partially missing or inconsistent
REFDAY records fail explicitly. No source result or package is edited.

Returns `(html, manifest, verification, scenarios, timesteps, skipped)` with paths
and discovered IDs. Only the HTML is needed to view the finished map. Data blocks
are gzip-compressed and decoded on demand, including when opened as a local file.
"""
function plot_shift_f0_map(results_dir::AbstractString;
        market_gsk,
        output_path::AbstractString=joinpath(results_dir,"analysis","shift_f0_map.html"),
        timesteps=nothing, initial_timestep=nothing, initial_line=nothing,
        scenarios=nothing, scenario_labels=Dict{String,String}(), normalize_empty::Symbol=:flat,
        chunk_size::Integer=64, atol::Real=1e-6,
        binding_atol::Real=0.001, binding_rtol::Real=0.0001, line_width::Real=1.0,
        assets_dir::AbstractString=joinpath(@__DIR__,"assets"), verbose::Bool=true)
    chunk_size>0 || throw(ArgumentError("chunk_size must be positive"))
    isfinite(line_width) && 0.25<=line_width<=2.5 ||
        throw(ArgumentError("line_width must be between 0.25 and 2.5 (multiple of the automatic width)"))
    all(isfinite(x) && x>=0 for x in (atol,binding_atol,binding_rtol)) ||
        throw(ArgumentError("Tolerances must be finite and nonnegative"))
    wanted=timesteps===nothing ? nothing : Set(Int.(collect(timesteps)))
    wanted!==nothing && isempty(wanted) && throw(ArgumentError("timesteps is empty"))
    found=discover_shift_scenarios(results_dir;scenarios)
    target=abspath(output_path);mkpath(dirname(target))
    template=read(joinpath(assets_dir,"shift_f0_map.html"),String)
    js=read(joinpath(assets_dir,"shift_f0_map.js"),String)
    geography=read(joinpath(SHARED_ASSETS,"countries.geojson"),String)
    pdf_assets=_sf_pdf_assets()
    blockpath,blockio=mktemp(dirname(target))
    staged,htmlio=mktemp(dirname(target))
    manifest=Any[];checks=NamedTuple[];skipped=copy(found.skipped)
    topology=nothing;component_ids=Set{String}();alltimes=Set{Int}();block_count=0
    try
        for scenario in found.scenarios
            id=basename(scenario.path)
            strategy=market_gsk isa AbstractDict ? get(market_gsk,id,nothing) : market_gsk
            strategy isa POMATWO.GSKStrategy || throw(ArgumentError("Supply market_gsk for scenario $id"))
            params=load_params(scenario.path)
            network=_sf_network(params)
            if topology===nothing;topology=network.geometry
            elseif topology!=network.geometry
                error("$id has different node coordinates, zones or network topology; use a separate map for this network")
            end
            staticZ=POMATWO.is_time_dependent(strategy) ? nothing :
                POMATWO.zonal_ptdf(network.H,POMATWO.build_gsk(params,strategy;normalize_empty))
            residual=staticZ===nothing ? nothing : _sf_residual(network,staticZ)
            chunks=Any[];seen=Set{Int}();frames=Any[];current_times=Int[]
            function flush_frames!()
                isempty(frames) && return
                block_count+=1;blockid="sf-block-$block_count"
                payload=_sf_pack_frames(frames)
                write(blockio,"<script type=\"application/octet-stream\" id=\"",blockid,"\">",base64encode(payload),"</script>\n")
                push!(chunks,(;id=blockid,times=copy(current_times)))
                empty!(frames);empty!(current_times)
            end
            verbose && (println("Reading ",id);flush(stdout))
            for sub in scenario.parts
                rows=_sf_read_part(sub,wanted)
                isempty(rows.times) && continue
                !isempty(intersect(seen,Set(rows.times))) && error("Overlapping REFDAY times in $id: $sub")
                union!(seen,rows.times)
                Z=staticZ===nothing ? _sf_timed_zonal(params,network,strategy,rows;normalize_empty) : staticZ
                for t in rows.times
                    weights=residual===nothing ? _sf_residual(network,Z,t) : residual
                    frame,check=_sf_frame(rows,t,network,Z,weights,id;atol,binding_atol,binding_rtol)
                    union!(component_ids,keys(frame.shifts));push!(checks,check)
                    push!(frames,frame);push!(current_times,t)
                    length(frames)>=chunk_size && flush_frames!()
                end
            end
            flush_frames!()
            if isempty(seen)
                push!(skipped,(;id,reason="No REFDAY records at the requested times"));continue
            end
            union!(alltimes,seen)
            push!(manifest,(;id,label=String(get(scenario_labels,id,id)),gsk=string(strategy),
                residualWeights=residual===nothing ? nothing : _sf_matrix_rows(residual),
                chunks,times=sort!(collect(seen))))
            verbose && (println("Verified ",length(seen)," times for ",id);flush(stdout))
        end
        isempty(manifest) && error("No REFDAY scenario records at the requested times")
        times=sort!(collect(alltimes))
        if wanted!==nothing && !issubset(wanted,alltimes)
            error("Requested times absent from every scenario: $(sort!(collect(setdiff(wanted,alltimes))))")
        end
        firsttime=initial_timestep===nothing ? first(times) : Int(initial_timestep)
        firsttime in alltimes || throw(ArgumentError("initial_timestep $firsttime is not available"))
        firstline=initial_line===nothing ? first(topology.lines).id : String(initial_line)
        any(l.id==firstline for l in topology.lines) || throw(ArgumentError("Unknown initial_line $firstline"))
        components=_sf_components(component_ids)
        data=(;schemaVersion=3,times,initialTime=firsttime,initialLine=firstline,
            nodes=topology.nodes,lines=topology.lines,dcLines=topology.dcLines,
            components,scenarios=manifest,skipped,normalizeEmpty=String(normalize_empty),lineWidth=Float64(line_width),
            tolerances=(;identityMW=atol,bindingMW=binding_atol,bindingRelative=binding_rtol))
        close(blockio)
        pieces=split(template,"__MAP_BLOCKS__";limit=2)
        length(pieces)==2 || error("Template must contain __MAP_BLOCKS__")
        transform(s)=replace(s,"__MAP_DATA__"=>_sf_safe_json(data),"__MAP_GEOGRAPHY__"=>replace(geography,"</"=>"<\\/"),"__MAP_JS__"=>js,"__PDF_LIBRARIES__"=>pdf_assets)
        write(htmlio,transform(pieces[1]))
        open(blockpath,"r") do input
            buffer=Vector{UInt8}(undef,1024*1024)
            while !eof(input);n=readbytes!(input,buffer);write(htmlio,view(buffer,1:n));end
        end
        write(htmlio,transform(pieces[2]));close(htmlio)
        mv(staged,target;force=true)
        stem=splitext(target)[1];manifestpath=stem*".manifest.json";checkpath=stem*".verification.csv"
        write(manifestpath,_sf_safe_json(data));CSV.write(checkpath,DataFrame(checks))
        verbose && println("Created ",target," (",length(manifest)," scenarios, ",length(times)," selectable timesteps)")
        return (;html=target,manifest=manifestpath,verification=checkpath,
            scenarios=[s.id for s in manifest],timesteps=times,skipped)
    finally
        isopen(blockio) && close(blockio);isopen(htmlio) && close(htmlio)
        isfile(blockpath) && rm(blockpath);isfile(staged) && rm(staged)
    end
end

"""Alias for [`plot_shift_f0_map`](@ref), with the same folder and keyword API."""
build_shift_f0_map(args...;kwargs...)=plot_shift_f0_map(args...;kwargs...)

function _sf_pdf_assets()
    vendor=joinpath(SHARED_ASSETS,"vendor")
    fonts=(;regular=base64encode(read(joinpath(vendor,"DejaVuSans.ttf"))),bold=base64encode(read(joinpath(vendor,"DejaVuSans-Bold.ttf"))))
    io=IOBuffer()
    write(io,"<script id=\"map-fonts\" type=\"application/json\">",_sf_safe_json(fonts),"</script>\n")
    for file in ("jspdf.umd.min.js","svg2pdf.umd.min.js")
        source=read(joinpath(vendor,file),String)
        source=replace(source,r"(?m)^//# sourceMappingURL=.*$"=>"")
        write(io,"<script>\n",replace(source,"</script"=>"<\\/script"),"\n</script>\n")
    end
    notices=join([read(joinpath(vendor,f),String) for f in ("LICENSE.jspdf","LICENSE.svg2pdf","LICENSE_DEJAVU")],"\n\n")
    write(io,"<script type=\"text/plain\" id=\"third-party-notices\">",replace(notices,"</"=>"<\\/"),"</script>\n")
    return String(take!(io))
end

"""
    refresh_shift_f0_map(html_path; assets_dir=joinpath(@__DIR__,"assets"))

Refresh presentation assets in a generated map without re-extracting its data.
Requires the accompanying `.manifest.json`. Embedded result blocks are preserved;
this operation does not rerun or replace the saved numerical verification.
"""
function refresh_shift_f0_map(html_path::AbstractString;assets_dir::AbstractString=joinpath(@__DIR__,"assets"))
    target=abspath(html_path)
    data=JSON3.read(read(splitext(target)[1]*".manifest.json",String))
    template=read(joinpath(assets_dir,"shift_f0_map.html"),String)
    js=read(joinpath(assets_dir,"shift_f0_map.js"),String)
    geography=read(joinpath(SHARED_ASSETS,"countries.geojson"),String)
    pdf_assets=_sf_pdf_assets()
    transform(s)=replace(s,"__MAP_DATA__"=>_sf_safe_json(data),"__MAP_GEOGRAPHY__"=>replace(geography,"</"=>"<\\/"),"__MAP_JS__"=>js,"__PDF_LIBRARIES__"=>pdf_assets)
    pieces=split(template,"__MAP_BLOCKS__";limit=2)
    length(pieces)==2 || error("Template must contain __MAP_BLOCKS__")
    staged,io=mktemp(dirname(target));count=0
    try
        write(io,transform(pieces[1]))
        for line in eachline(target)
            startswith(line,"<script type=\"application/octet-stream\" id=\"sf-block-") || continue
            write(io,line,'\n');count+=1
        end
        count==sum(length(s.chunks) for s in data.scenarios) || error("Embedded blocks do not match the manifest")
        write(io,transform(pieces[2]));close(io);mv(staged,target;force=true)
        return target
    finally
        isopen(io) && close(io);isfile(staged) && rm(staged)
    end
end
