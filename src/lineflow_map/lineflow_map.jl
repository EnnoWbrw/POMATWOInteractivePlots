include("data.jl")

"""
    plot_lineflow_map(results_dir; output_path, timesteps=nothing,
        market_states=nothing, initial_timestep=nothing, kwargs...)

Create an offline interactive map of recorded line flows across scenarios and
market states. Discover states from saved `<state>_NETINPUT.arrow` and
`<state>_LINEFLOW.arrow` files. Select model time, scenario, market state and AC
line in the HTML. Node values are saved NETINPUT or PTDF × ACINJECTION contributions
to the inspected AC line. Saved DC flows are also coloured when available.
For `TwoDayAhead`, a nonempty `REFDAY_LINEFLOW.arrow` takes precedence, paired
with `REFDAY_NETINPUT.arrow` for nodal contributions. This also makes reference-day
results available as `TwoDayAhead` when ordinary TwoDayAhead files are absent.
Missing or empty reference-day flows leave ordinary TwoDayAhead results in use.

The result folder can contain scenario directories, or be a single scenario.
All eligible states and times are included unless filtered. Required NETINPUT
columns are `index`, `Time`, `NETINPUT`, `ACINJECTION`. Reference-day tables only need
`index`, `Time`, `ACINJECTION`; when NETINPUT is absent, nodes display ACINJECTION
with that label. Other artifacts without NETINPUT are ineligible. Missing pairs, incomplete
records, incompatible network geometry or failed identities cause explicit errors.

Keywords:
- `output_path=joinpath(results_dir,"analysis","lineflow_map.html")`.
- `timesteps=nothing`, `market_states=nothing`: optional iterables of saved times
  or exact state prefixes. No state, line or timestep is hard coded.
- `initial_timestep=nothing`, `initial_scenario=nothing`,
  `initial_market_state=nothing`, `initial_line=nothing`: first available defaults.
- `scenarios=nothing`: optional scenario folder names to include; all by default.
- `scenario_labels=Dict()`, `state_labels=Dict()`: optional display labels.
- `atol=1e-6`, `rtol=0.0`: absolute MW and relative identity-check tolerances.
- `chunk_size=64`, `assets_dir=joinpath(@__DIR__,"assets")`, `verbose=true`.
- `interval_hours=1.0`: duration represented by each saved observation for the
  browser's hours-above-threshold metric. Gaps are never interpolated.
- `line_width=1.0`: starting value of the map's line-width slider, as a multiple
  of the automatic density-dependent width (0.25–2.5). Viewers can still change it.

Line colours use the recorded LINEFLOW/DCLINEFLOW values. AC node contributions
use each scenario's saved nodal PTDF; their sum is checked against recorded flow.
NETINPUT includes AC and DC net inflow. Where DC records are available, verify
NETINPUT − ACINJECTION against the saved DC-link incidence balance. No market GSK
is required. Line tooltips and selection details include capacity from saved
`line_capacity`, falling back to the scenario's AC/DC line capacities. Reference-day
frames use their own records; absent NETINPUT/DC values remain unavailable.
Directional arrows follow the sign of saved flow. The browser also offers
absolute utilization (100 × abs(flow) / capacity) and hours strictly above a
user-selected utilization threshold over an inclusive range. Per-interval saved
capacities take precedence. Missing/zero capacity is unavailable, not zero
utilization. All quantities use the same selected timestep or inclusive range.
Range flow and arrows use mean signed flow; utilization is the mean of each
observation's absolute utilization, and threshold hours count only that range.
Node circles and contributions use means over the same observations and can be
hidden. With an optional `Redispatch_REDISP.arrow`, nodes can show net nodal
redispatch: per node, GEN_UP + CHARGE_DOWN minus GEN_DOWN + CHARGE_UP of the plants
located there by `plant2node`, shown with every market state of that scenario and
hour. With two or more scenarios, the browser can compare the selected scenario
minus a reference for the same market state over their common saved timesteps,
for line values and node values alike. Parallel AC/DC connections are routed separately, including coincident
coordinates with different node IDs. PDF, SVG and PNG exports preserve these
settings, the selected timeframe and the viewport.

Returns `(html, manifest, verification, scenarios, market_states, timesteps,
skipped)`. Only the HTML is needed for offline viewing. All writes are output
artifacts; no original result or POMATWO file is modified.
"""
function plot_lineflow_map(results_dir::AbstractString;
        output_path::AbstractString=joinpath(results_dir,"analysis","lineflow_map.html"),
        timesteps=nothing,market_states=nothing,initial_timestep=nothing,
        initial_scenario=nothing,initial_market_state=nothing,initial_line=nothing,
        scenarios=nothing,scenario_labels=Dict{String,String}(),state_labels=Dict{String,String}(),
        atol::Real=1e-6,rtol::Real=0.0,chunk_size::Integer=64,interval_hours::Real=1.0,line_width::Real=1.0,
        assets_dir::AbstractString=joinpath(@__DIR__,"assets"),verbose::Bool=true)
    all(isfinite(x) && x>=0 for x in (atol,rtol)) || throw(ArgumentError("Invalid tolerance"))
    chunk_size>0 || throw(ArgumentError("chunk_size must be positive"))
    isfinite(interval_hours) && interval_hours>0 || throw(ArgumentError("interval_hours must be finite and positive"))
    isfinite(line_width) && 0.25<=line_width<=2.5 ||
        throw(ArgumentError("line_width must be between 0.25 and 2.5 (multiple of the automatic width)"))
    wanted=timesteps===nothing ? nothing : Set(Int.(collect(timesteps)))
    wanted!==nothing && isempty(wanted) && throw(ArgumentError("timesteps is empty"))
    found=discover_lineflow_states(results_dir;market_states,scenarios)
    target=abspath(output_path);mkpath(dirname(target))
    assets=_lf_assets(assets_dir)
    blockpath,blocks=mktemp(dirname(target));stagepath,output=mktemp(dirname(target))
    geometry=nothing;scenarios=Any[];series=Any[];checks=NamedTuple[];timeset=Set{Int}();skipped=copy(found.skipped)
    block_count=0
    try
        for scenario in found.scenarios
            p=load_params(scenario.path);network=_lf_network(p)
            if geometry===nothing;geometry=network.geometry
            elseif geometry!=network.geometry;error("$(scenario.id): network geometry differs; create a separate map for this network")
            end
            scenario_index=length(scenarios);hasdata=false
            redispatch=_lf_redispatch(scenario.path,network,p,wanted;atol)
            verbose && redispatch!==nothing && (println("Read redispatch measures for ",length(redispatch)," times of ",scenario.id);flush(stdout))
            # DayAhead NETINPUT kept for an informational cross-check against Redispatch NETINPUT.
            dayahead=Dict{Int,Vector{Float64}}()
            keepdayahead=redispatch!==nothing && any(s->s.id=="Redispatch",scenario.states)
            for state in scenario.states
                verbose && (println("Reading ",scenario.id," / ",state.id);flush(stdout))
                frames=Any[];chunktimes=Int[];chunks=Any[];seen=Set{Int}()
                function flush_frames!()
                    isempty(frames) && return
                    block_count+=1;id="lf-block-$block_count"
                    write(blocks,"<script type=\"application/octet-stream\" id=\"",id,"\">",base64encode(_lf_pack(frames)),"</script>\n")
                    push!(chunks,(;id,times=copy(chunktimes)));empty!(frames);empty!(chunktimes)
                end
                for part in state.parts
                    rows=_lf_read_part(part,state.id,wanted)
                    isempty(intersect(seen,Set(rows.times))) || error("Overlapping times in $(scenario.id)/$(state.id)")
                    union!(seen,rows.times)
                    for t in rows.times
                        frame,check=_lf_frame(rows,t,network,scenario.id,state.id;atol,rtol,redispatch)
                        keepdayahead && state.id=="DayAhead" && frame.netInput!==nothing && (dayahead[t]=frame.netInput)
                        if state.id=="Redispatch" && frame.redispatchUp!==nothing && frame.netInput!==nothing && haskey(dayahead,t)
                            # −ΔNETINPUT minus net plant redispatch: slack such as lost load or curtailment.
                            residual=maximum(abs,(dayahead[t]-frame.netInput)-(frame.redispatchUp-frame.redispatchDown))
                            check=merge(check,(;max_redispatch_netinput_residual_MW=residual))
                        end
                        push!(frames,frame);push!(chunktimes,t);push!(checks,check)
                        length(frames)>=chunk_size && flush_frames!()
                    end
                end
                flush_frames!()
                if isempty(seen)
                    push!(skipped,(;scenario=scenario.id,market_state=state.id,reason="No records at requested times"));continue
                end
                hasdata=true;union!(timeset,seen)
                push!(series,(;scenarioIndex=scenario_index,marketState=state.id,chunks,times=sort!(collect(seen))))
                verbose && (println("Verified ",length(seen)," times for ",scenario.id," / ",state.id);flush(stdout))
            end
            hasdata && push!(scenarios,(;id=scenario.id,label=String(get(scenario_labels,scenario.id,scenario.id)),ptdf=_lf_rows(network.H),
                lineCapacity=network.lineCapacity,dcCapacity=network.dcCapacity,redispatch=redispatch!==nothing))
        end
        isempty(series) && error("No network-state records at requested times")
        wanted===nothing || issubset(wanted,timeset) || error("Requested timesteps absent from all states: $(sort!(collect(setdiff(wanted,timeset))))")
        times=sort!(collect(timeset));stateids=sort!(unique([s.marketState for s in series]))
        states=[(;id=s,label=String(get(state_labels,s,s))) for s in stateids]
        initialtime=initial_timestep===nothing ? first(times) : Int(initial_timestep)
        initialtime in timeset || throw(ArgumentError("Unavailable initial_timestep $initialtime"))
        si=initial_scenario===nothing ? nothing : findfirst(s->s.id==String(initial_scenario),scenarios)
        mi=initial_market_state===nothing ? nothing : findfirst(==(String(initial_market_state)),stateids)
        initial_scenario!==nothing && si===nothing && throw(ArgumentError("Unknown initial_scenario"))
        initial_market_state!==nothing && mi===nothing && throw(ArgumentError("Unknown initial_market_state"))
        valid=filter(s->initialtime in s.times && (si===nothing || s.scenarioIndex==si-1) && (mi===nothing || s.marketState==stateids[mi]),series)
        isempty(valid) && throw(ArgumentError("Initial scenario/state combination is unavailable at timestep $initialtime"))
        chosen=first(valid)
        firstline=initial_line===nothing ? first(geometry.lines).id : String(initial_line)
        any(l.id==firstline for l in geometry.lines) || throw(ArgumentError("Unknown initial_line $firstline"))
        data=(;schemaVersion=1,mapType="market-state-lineflow",times,initialTime=initialtime,
            initialScenario=chosen.scenarioIndex,initialMarketState=findfirst(==(chosen.marketState),stateids)-1,initialLine=firstline,
            nodes=geometry.nodes,lines=geometry.lines,dcLines=geometry.dcLines,
            scenarios,marketStates=states,series,skipped,intervalHours=Float64(interval_hours),lineWidth=Float64(line_width),tolerances=(;absoluteMW=atol,relative=rtol))
        close(blocks);_lf_write_html(output,assets,data,blockpath);close(output)
        mv(stagepath,target;force=true)
        stem=splitext(target)[1];manifest=stem*".manifest.json";verification=stem*".verification.csv"
        write(manifest,_lf_json(data));CSV.write(verification,DataFrame(checks))
        verbose && println("Created ",target," (",length(scenarios)," scenarios, ",length(states)," market states, ",length(times)," timesteps)")
        return (;html=target,manifest,verification,scenarios=[s.id for s in scenarios],market_states=stateids,timesteps=times,skipped)
    finally
        isopen(blocks) && close(blocks);isopen(output) && close(output)
        isfile(blockpath) && rm(blockpath);isfile(stagepath) && rm(stagepath)
    end
end

function _lf_assets(dir)
    vendor=joinpath(SHARED_ASSETS,"vendor");io=IOBuffer()
    fonts=(;regular=base64encode(read(joinpath(vendor,"DejaVuSans.ttf"))),bold=base64encode(read(joinpath(vendor,"DejaVuSans-Bold.ttf"))))
    write(io,"<script id=\"map-fonts\" type=\"application/json\">",_lf_json(fonts),"</script>\n")
    for file in ("jspdf.umd.min.js","svg2pdf.umd.min.js")
        js=replace(read(joinpath(vendor,file),String),r"(?m)^//# sourceMappingURL=.*$"=>"")
        write(io,"<script>\n",replace(js,"</script"=>"<\\/script"),"\n</script>\n")
    end
    notices=join([read(joinpath(vendor,f),String) for f in ("LICENSE.jspdf","LICENSE.svg2pdf","LICENSE_DEJAVU")],"\n\n")
    write(io,"<script type=\"text/plain\" id=\"third-party-notices\">",replace(notices,"</"=>"<\\/"),"</script>\n")
    return (;pdf=String(take!(io)),template=read(joinpath(dir,"lineflow_map.html"),String),
        js=read(joinpath(dir,"lineflow_map.js"),String),geography=read(joinpath(SHARED_ASSETS,"countries.geojson"),String))
end

function _lf_write_html(output,assets,data,blockpath)
    pieces=split(assets.template,"__MAP_BLOCKS__";limit=2)
    length(pieces)==2 || error("Template must contain __MAP_BLOCKS__")
    transform(s)=replace(s,"__MAP_DATA__"=>_lf_json(data),"__MAP_GEOGRAPHY__"=>replace(assets.geography,"</"=>"<\\/"),"__MAP_JS__"=>assets.js,"__PDF_LIBRARIES__"=>assets.pdf)
    write(output,transform(first(pieces)))
    open(blockpath,"r") do input
        buffer=Vector{UInt8}(undef,1024*1024)
        while !eof(input);n=readbytes!(input,buffer);write(output,view(buffer,1:n));end
    end
    write(output,transform(last(pieces)))
end

"""Refresh presentation assets, preserving embedded data and numerical verification."""
function refresh_lineflow_map(html_path::AbstractString;assets_dir::AbstractString=joinpath(@__DIR__,"assets"))
    target=abspath(html_path);data=JSON3.read(read(splitext(target)[1]*".manifest.json",String))
    assets=_lf_assets(assets_dir);blockpath,blocks=mktemp(dirname(target));stagepath,output=mktemp(dirname(target))
    try
        count=0
        for line in eachline(target)
            startswith(line,"<script type=\"application/octet-stream\" id=\"lf-block-") || continue
            write(blocks,line,'\n');count+=1
        end
        count==sum(length(s.chunks) for s in data.series) || error("Data blocks do not match the manifest")
        close(blocks);_lf_write_html(output,assets,data,blockpath);close(output);mv(stagepath,target;force=true)
        return target
    finally
        isopen(blocks) && close(blocks);isopen(output) && close(output)
        isfile(blockpath) && rm(blockpath);isfile(stagepath) && rm(stagepath)
    end
end
