"""Discover shifted-reference scenarios and their own saved market states."""
function _pe_discover(results_dir,market_states;scenarios=nothing)
    root=abspath(results_dir);isdir(root) || throw(ArgumentError("Results directory does not exist"))
    states=unique([POMATWO.result_prefix(String(s)) for s in market_states])
    isempty(states) && throw(ArgumentError("market_states is empty"))
    candidates=scenario_dirs(root,scenarios)
    scenarios=NamedTuple[];skipped=NamedTuple[]
    for dir in candidates
        id=basename(dir)
        if !isfile(joinpath(dir,"params.jld2"))
            push!(skipped,(;id,reason="No saved network parameters"));continue
        end
        parts=[dir;sort!(filter(isdir,readdir(dir;join=true)))]
        hasstate(prefix)=any(p->any(isfile(joinpath(p,prefix*s)) for s in ("_NETINPUT.arrow","_LINEFLOW.arrow")),parts)
        if !hasstate("REFDAY")
            push!(skipped,(;id,reason="No shifted reference-day results"));continue
        end
        available=filter(hasstate,states)
        isempty(available) && error("$id: no requested market states saved")
        push!(scenarios,(;id,path=dir,states=available))
    end
    isempty(scenarios) && error("No shifted-reference scenarios with market results")
    return (;scenarios,skipped,states)
end

function _pe_read_state(part,prefix,wanted)
    net=_lf_table(joinpath(part,prefix*"_NETINPUT.arrow"),(:index,:ACINJECTION),wanted)
    flow=_lf_table(joinpath(part,prefix*"_LINEFLOW.arrow"),(:index,:LINEFLOW),wanted)
    times=sort!(unique(Int.(net.Time)))
    Set(flow.Time)==Set(times) || error("$part/$prefix: injection and flow time coverage differs")
    grouped(df)=Dict(Int(k.Time)=>g for (k,g) in pairs(groupby(df,:Time)))
    return (;times,net=grouped(net),flow=grouped(flow))
end

_pe_check(v,atol,where)=isfinite(v)&&v<=atol ? v : error("$where: discrepancy $v MW exceeds $atol MW")

"""Read a saved state by model hour, independently of partition names."""
function _pe_load_state(dir,prefix,wanted,n;atol)
    parts=filter(p->isfile(joinpath(p,prefix*"_NETINPUT.arrow")) || isfile(joinpath(p,prefix*"_LINEFLOW.arrow")),
        [dir;sort!(filter(isdir,readdir(dir;join=true)))])
    isempty(parts) && error("$dir has no $prefix injection/flow results")
    frames=Dict{Int,NamedTuple}()
    for part in parts
        rows=_pe_read_state(part,prefix,wanted)
        for t in rows.times
            haskey(frames,t) && error("Overlapping times in $dir/$prefix: $t")
            inj=-_lf_vector(rows.net[t],n.nodes,n.ni,:ACINJECTION,"$dir/$prefix at $t")
            flow=_lf_vector(rows.flow[t],n.lines,n.li,:LINEFLOW,"$dir/$prefix at $t")
            flow_error=_pe_check(maximum(abs,flow+n.H*inj),atol,"$dir/$prefix flow at $t")
            frames[t]=(;inj,flow,flow_error)
        end
    end
    return frames
end

function _pe_frame(D,M,t,n,zone_rows,id,market;atol)
    delta=M.inj-D.inj
    deltaNP=[sum(delta[rr]) for rr in zone_rows]
    projection_error=_pe_check(maximum(abs,-n.H*delta-(M.flow-D.flow)),atol,"$id/$market at $t: flow difference")
    frame=(;time=t,injD=D.inj,injM=M.inj,flowD=D.flow,flowM=M.flow)
    check=(;scenario=id,market_state=market,Time=t,max_zonal_NP_difference_MW=maximum(abs,deltaNP),
        signed_nodal_difference_MW=sum(delta),nodal_abs_sum_MW=sum(abs,delta),nodal_rms_MW=sqrt(mean(abs2,delta)),
        max_reference_flow_error_MW=D.flow_error,max_market_flow_error_MW=M.flow_error,
        max_flow_difference_error_MW=projection_error)
    return frame,check
end

function _pe_pack(frames)
    numbers=Float64[]
    function pack(v)
        all(iszero,v) && return nothing
        offset=length(numbers);append!(numbers,v);return [offset,length(v)]
    end
    headers=[(;time=f.time,injD=pack(f.injD),injM=pack(f.injM),
        flowD=pack(f.flowD),flowM=pack(f.flowM)) for f in frames]
    header=Vector{UInt8}(JSON3.write((;frames=headers)))
    io=IOBuffer();write(io,htol(UInt32(length(header))));write(io,header)
    write(io,zeros(UInt8,mod(-(4+length(header)),8)));write(io,htol.(reinterpret(UInt64,numbers)))
    return transcode(CodecZlib.GzipCompressor,take!(io))
end
