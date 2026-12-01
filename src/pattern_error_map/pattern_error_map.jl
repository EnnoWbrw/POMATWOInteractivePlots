include("data.jl")

function _pe_assets(dir)
    shared=_lf_assets(joinpath(@__DIR__,"..","lineflow_map","assets"))
    return merge(shared,(;template=read(joinpath(dir,"pattern_error_map.html"),String),
        js=read(joinpath(dir,"pattern_error_map.js"),String)))
end

"""
    plot_pattern_error_map(results_dir; kwargs...)

Plot INJ(M) - INJ(D), with D the shifted REFDAY and M the selectable market
state of the same scenario at the same hour. INJ = -saved ACINJECTION.
AC lines show saved F(M) - F(D), validated against -H (INJ(M) - INJ(D)).
This is the total nodal difference, including any zonal net-position change.

Options: market_states=["Redispatch","DayAhead"], initial_market_state=nothing,
output_path, timesteps=nothing, initial_timestep, initial_scenario, initial_line,
scenarios=nothing (folder names to include), scenario_labels=Dict(), atol=1e-6, chunk_size=64, assets_dir, verbose=true,
line_width=1.0 (starting value of the line-width slider as a multiple of the automatic
density-dependent width, 0.25–2.5; viewers can still change it).
Scenarios without REFDAY records are skipped. No reference-source configuration
or GLSK is needed. All arrays retain Float64 precision.

Returns html, manifest, verification, summary, scenarios, timesteps, skipped.
"""
function plot_pattern_error_map(results_dir::AbstractString;
        market_states=["Redispatch","DayAhead"],initial_market_state=nothing,
        output_path=joinpath(results_dir,"analysis","pattern_error_map.html"),
        timesteps=nothing,initial_timestep=nothing,initial_scenario=nothing,
        initial_line=nothing,scenarios=nothing,scenario_labels=Dict(),atol=1e-6,chunk_size=64,verbose=true,line_width::Real=1.0,
        assets_dir=joinpath(@__DIR__,"assets"))
    isfinite(atol)&&atol>=0 || throw(ArgumentError("Invalid tolerance"))
    chunk_size>0 || throw(ArgumentError("chunk_size must be positive"))
    isfinite(line_width) && 0.25<=line_width<=2.5 ||
        throw(ArgumentError("line_width must be between 0.25 and 2.5 (multiple of the automatic width)"))
    wanted=timesteps===nothing ? nothing : Set(Int.(collect(timesteps)))
    wanted!==nothing && isempty(wanted) && throw(ArgumentError("timesteps is empty"))
    found=_pe_discover(results_dir,market_states;scenarios)
    states=filter(s->any(s in sc.states for sc in found.scenarios),found.states)
    initial_market=initial_market_state===nothing ? first(states) : POMATWO.result_prefix(String(initial_market_state))
    initial_market in states || throw(ArgumentError("Unavailable initial_market_state"))
    target=abspath(output_path);mkpath(dirname(target));assets=_pe_assets(assets_dir)
    blockpath,blocks=mktemp(dirname(target));stagepath,output=mktemp(dirname(target))
    geometry=nothing;scenarios=Any[];series=Any[];checks=NamedTuple[];summaries=NamedTuple[]
    timeset=Set{Int}();block_count=0
    try
        for scenario in found.scenarios
            verbose && (println("Reading shifted reference and market states in ",scenario.id);flush(stdout))
            p=load_params(scenario.path);n=_lf_network(p)
            geometry===nothing ? (geometry=n.geometry) : geometry==n.geometry || error("Network geometry differs in $(scenario.id)")
            reference=_pe_load_state(scenario.path,"REFDAY",wanted,n;atol)
            isempty(reference) && continue
            times=sort!(collect(keys(reference)))
            zones=sort!(collect(p.sets.Z));zone_rows=[findall(node->p.node2zone[node]==z,n.nodes) for z in zones]
            si=length(scenarios);union!(timeset,times)
            push!(scenarios,(;id=scenario.id,label=String(get(scenario_labels,scenario.id,scenario.id)),
                ptdf=_lf_rows(n.H),zones,
                zoneIndex=[findfirst(==(p.node2zone[node]),zones)-1 for node in n.nodes]))
            for market in scenario.states
                markets=_pe_load_state(scenario.path,market,wanted,n;atol)
                missing_times=setdiff(Set(times),Set(keys(markets)))
                isempty(missing_times) || error("$(scenario.id)/$market: no result at reference delivery times $(sort!(collect(missing_times)))")
                frames=Any[];chunks=Any[];chunktimes=Int[]
                absall=0.0;sqall=0.0;maxNP=0.0
                function flush_frames!()
                    isempty(frames) && return
                    block_count+=1;id="lf-block-$block_count"
                    write(blocks,"<script type=\"application/octet-stream\" id=\"",id,"\">",base64encode(_pe_pack(frames)),"</script>\n")
                    push!(chunks,(;id,times=copy(chunktimes)));empty!(frames);empty!(chunktimes)
                end
                for t in times
                    f,check=_pe_frame(reference[t],markets[t],t,n,zone_rows,scenario.id,market;atol)
                    push!(frames,f);push!(chunktimes,t);push!(checks,check)
                    diff=f.injM-f.injD;absall+=sum(abs,diff);sqall+=sum(abs2,diff)
                    maxNP=max(maxNP,check.max_zonal_NP_difference_MW)
                    length(frames)>=chunk_size && flush_frames!()
                end
                flush_frames!()
                push!(series,(;scenarioIndex=si,marketIndex=findfirst(==(market),states)-1,chunks,times))
                push!(summaries,(;scenario=scenario.id,market_state=market,hours=length(times),
                    max_zonal_NP_difference_MW=maxNP,difference_abs_sum_MWh=absall,
                    difference_rms_MW=sqrt(sqall/(length(times)*length(n.nodes)))))
                verbose && (println("Verified ",length(times)," hours for ",market);flush(stdout))
            end
        end
        isempty(series) && error("No reference-day/market pairs at requested times")
        wanted===nothing || issubset(wanted,timeset) || error("Requested times absent: $(setdiff(wanted,timeset))")
        times=sort!(collect(timeset));t=initial_timestep===nothing ? first(times) : Int(initial_timestep)
        t in timeset || throw(ArgumentError("Unavailable initial_timestep"))
        mi=findfirst(==(initial_market),states)-1
        available=[s.scenarioIndex+1 for s in series if s.marketIndex==mi && t in s.times]
        si=initial_scenario===nothing ? (isempty(available) ? nothing : first(available)) : findfirst(s->s.id==initial_scenario,scenarios)
        si in available || throw(ArgumentError("Unavailable initial scenario/market/time"))
        line=initial_line===nothing ? first(geometry.lines).id : String(initial_line)
        any(l->l.id==line,geometry.lines) || throw(ArgumentError("Unknown initial_line"))
        data=(;schemaVersion=4,mapType="pattern-error",comparison="selectable-market-minus-reference",
            times,initialTime=t,initialScenario=si-1,initialMarketState=mi,initialLine=line,
            nodes=geometry.nodes,lines=geometry.lines,dcLines=geometry.dcLines,
            scenarios,series,marketStates=[(;id=s,label=s) for s in states],skipped=found.skipped,lineWidth=Float64(line_width),
            referenceDefinition="Shifted REFDAY",marketDefinition="Selected market state of the same scenario at the same delivery time",
            tolerances=(;absoluteMW=atol))
        close(blocks);_lf_write_html(output,assets,data,blockpath);close(output)
        mv(stagepath,target;force=true)
        stem=splitext(target)[1];manifest=stem*".manifest.json";verification=stem*".verification.csv";summary=stem*".summary.csv"
        write(manifest,_lf_json(data));CSV.write(verification,DataFrame(checks));CSV.write(summary,DataFrame(summaries))
        verbose && println("Created ",target," (",length(scenarios)," scenarios; ",length(states)," market states; ",length(times)," times)")
        return (;html=target,manifest,verification,summary,scenarios=[s.id for s in scenarios],timesteps=times,skipped=found.skipped)
    finally
        isopen(blocks) && close(blocks);isopen(output) && close(output)
        isfile(blockpath) && rm(blockpath);isfile(stagepath) && rm(stagepath)
    end
end

function refresh_pattern_error_map(html_path;assets_dir=joinpath(@__DIR__,"assets"))
    target=abspath(html_path);data=JSON3.read(read(splitext(target)[1]*".manifest.json",String))
    data.mapType=="pattern-error" || error("Not a pattern-error map")
    data.schemaVersion==4 || error("Rebuild this older map to read selectable market states")
    blockpath,blocks=mktemp(dirname(target));stagepath,output=mktemp(dirname(target))
    try
        count=0
        for line in eachline(target)
            startswith(line,"<script type=\"application/octet-stream\" id=\"lf-block-") || continue
            write(blocks,line,'\n');count+=1
        end
        count==sum(length(s.chunks) for s in data.series) || error("Data blocks do not match manifest")
        close(blocks);_lf_write_html(output,_pe_assets(assets_dir),data,blockpath);close(output);mv(stagepath,target;force=true)
        return target
    finally
        isopen(blocks) && close(blocks);isopen(output) && close(output)
        isfile(blockpath) && rm(blockpath);isfile(stagepath) && rm(stagepath)
    end
end
