# Data helpers for the line-flow map.
_lf_rows(A)=[collect(A[i,:]) for i in axes(A,1)]
_lf_json(x)=replace(String(JSON3.write(x)),"</"=>"<\\/")
_lf_sortkey(id)=replace(String(id),r"\d+"=>s->lpad(s,20,'0'))
_lf_arrow(path)=read_arrow(path)

function _lf_flow_source(part,state)
    if state=="TwoDayAhead"
        path=joinpath(part,"REFDAY_LINEFLOW.arrow")
        isfile(path) && !isempty(_lf_arrow(path)) && return "REFDAY"
    end
    return state
end

"""Discover paired state NETINPUT/LINEFLOW files and report ineligible artifacts."""
function discover_lineflow_states(results_dir::AbstractString;market_states=nothing,scenarios=nothing)
    root=abspath(results_dir);isdir(root) || throw(ArgumentError("Results folder does not exist: $root"))
    candidates=scenario_dirs(root,scenarios)
    requested=market_states===nothing ? nothing : Set(String.(collect(market_states)))
    requested!==nothing && isempty(requested) && throw(ArgumentError("market_states is empty"))
    scenarios=NamedTuple[];skipped=NamedTuple[];found_states=Set{String}()
    for dir in candidates
        id=basename(dir)
        if !isfile(joinpath(dir,"params.jld2"))
            push!(skipped,(;scenario=id,market_state="",reason="No params.jld2"));continue
        end
        stateparts=Dict{String,Vector{String}}();ineligible=Set{String}()
        for part in [dir;sort!(filter(isdir,readdir(dir;join=true)))]
            states=Set{String}()
            refday=(requested===nothing || "TwoDayAhead" in requested) && _lf_flow_source(part,"TwoDayAhead")=="REFDAY"
            refday && push!(states,"TwoDayAhead")
            for file in readdir(part)
                m=match(r"^(.+)_(NETINPUT|LINEFLOW)\.arrow$",file)
                m===nothing && continue
                m[1]=="REFDAY" && continue # Reference-day artifacts belong to TwoDayAhead.
                push!(states,String(m[1]))
            end
            for state in sort!(collect(states))
                requested!==nothing && !(state in requested) && continue
                source=state=="TwoDayAhead" && refday ? "REFDAY" : state
                netpath=joinpath(part,source*"_NETINPUT.arrow");flowpath=joinpath(part,source*"_LINEFLOW.arrow")
                isfile(netpath) || error("Missing $netpath")
                schema=arrow_columns(netpath)
                if source!="REFDAY" && !(:NETINPUT in schema)
                    requested!==nothing && error("$id/$state has no saved NETINPUT column")
                    push!(ineligible,state);continue
                end
                :ACINJECTION in schema || error("$netpath lacks ACINJECTION, required for AC-flow attribution")
                isfile(flowpath) || error("Missing $flowpath")
                push!(get!(()->String[],stateparts,state),part)
            end
        end
        for state in ineligible
            haskey(stateparts,state) && error("Inconsistent NETINPUT schema in $id/$state")
            push!(skipped,(;scenario=id,market_state=state,reason="No NETINPUT column; not an eligible market-state network result"))
        end
        if isempty(stateparts)
            push!(skipped,(;scenario=id,market_state="",reason="No eligible paired NETINPUT/LINEFLOW records"));continue
        end
        union!(found_states,keys(stateparts))
        push!(scenarios,(;id,path=dir,states=[(;id=s,parts=sort!(stateparts[s])) for s in sort!(collect(keys(stateparts)))]))
    end
    isempty(scenarios) && error("No eligible market-state line flows found in $root")
    requested===nothing || issubset(requested,found_states) || error("Requested market states not found: $(setdiff(requested,found_states))")
    return (;scenarios,skipped)
end

function _lf_network(p)
    nodes=sort!(collect(p.sets.N);by=_lf_sortkey);lines=sort!(collect(p.sets.L);by=_lf_sortkey)
    dc=sort!(collect(p.sets.DC);by=_lf_sortkey)
    isempty(nodes) && error("Network has no nodes");isempty(lines) && error("Network has no AC lines")
    ni=Dict(n=>i for (i,n) in enumerate(nodes));li=Dict(l=>i for (i,l) in enumerate(lines));di=Dict(l=>i for (i,l) in enumerate(dc))
    nz=Dict(n=>z for (z,ns) in p.nodes_in_zone for n in ns)
    Set(keys(nz))==Set(nodes) || error("Incomplete node-to-zone mapping")
    nodeinfo=map(nodes) do n
        coords=get(p.node_coords,n,nothing)
        coords!==nothing && length(coords)>=2 || error("Missing coordinates for $n")
        lon,lat=coords[1:2]
        isfinite(lon) && isfinite(lat) && -180<=lon<=180 && -85.05<=lat<=85.05 || error("Invalid Web Mercator coordinates for $n")
        (;id=n,zone=nz[n],lon,lat)
    end
    lineinfo=[(;id=l,from=ni[p.line_start[l]]-1,to=ni[p.line_end[l]]-1) for l in lines]
    dcinfo=[(;id=l,from=ni[p.dc_start[l]]-1,to=ni[p.dc_end[l]]-1) for l in dc]
    H=[p.ptdf[(l,n)] for l in lines,n in nodes]
    all(isfinite,H) || error("Non-finite nodal PTDF")
    lineCapacity=[get(p.acline_capacity,l,nothing) for l in lines]
    dcCapacity=[get(p.dcline_capacity,l,nothing) for l in dc]
    return (;nodes,lines,dc,ni,li,di,H,lineCapacity,dcCapacity,geometry=(nodes=nodeinfo,lines=lineinfo,dcLines=dcinfo))
end

function _lf_table(path,columns,wanted)
    df=_lf_arrow(path)
    all(c in propertynames(df) for c in [:Time;collect(columns)]) || error("Missing required columns in $path")
    all(t->t isa Integer,df.Time) || error("Non-integer model times in $path")
    wanted===nothing || filter!(:Time=>in(wanted),df)
    return df
end

function _lf_read_part(part,state,wanted)
    source=_lf_flow_source(part,state)
    columns=source=="REFDAY" ? (:index,:ACINJECTION) : (:index,:NETINPUT,:ACINJECTION)
    net=_lf_table(joinpath(part,source*"_NETINPUT.arrow"),columns,wanted)
    flow=_lf_table(joinpath(part,source*"_LINEFLOW.arrow"),(:index,:LINEFLOW),wanted)
    dcpath=joinpath(part,source*"_DCLINEFLOW.arrow")
    dc=isfile(dcpath) ? _lf_table(dcpath,(:index,:DCLINEFLOW),wanted) : nothing
    times=sort!(unique(Int.(net.Time)))
    Set(times)==Set(flow.Time) || error("NETINPUT and LINEFLOW time coverage differs in $part/$state")
    dc===nothing || issubset(Set(dc.Time),Set(times)) || error("Unexpected DC times in $part/$state")
    grouped(df)=Dict(Int(key.Time)=>g for (key,g) in pairs(groupby(df,:Time)))
    return (;times,source,net=grouped(net),flow=grouped(flow),dc=dc===nothing ? nothing : grouped(dc))
end

const _LF_REDISPATCH_COLUMNS=(:index,:GEN_UP,:GEN_DOWN,:CHARGE_UP,:CHARGE_DOWN)

"""
Sum the saved plant redispatch measures of one scenario per node and model time.

Reads every `Redispatch_REDISP.arrow` in the scenario folder and its direct
subfolders; plants are placed with `plant2node` from `params.jld2`. Upward
redispatch is `GEN_UP + CHARGE_DOWN` (more feed-in), downward is
`GEN_DOWN + CHARGE_UP`. Returns `nothing` without such files, otherwise a
dictionary from model time to the nonzero nodes `(indices, upward, downward)`.
"""
function _lf_redispatch(dir,n,p,wanted;atol)
    files=filter(isfile,[joinpath(part,"Redispatch_REDISP.arrow") for part in [dir;sort!(filter(isdir,readdir(dir;join=true)))]])
    isempty(files) && return nothing
    result=Dict{Int,Tuple{Vector{Int},Vector{Float64},Vector{Float64}}}();plants=nothing
    for file in files
        df=_lf_table(file,_LF_REDISPATCH_COLUMNS,wanted)
        nrow(df)==0 && continue
        names=Set(String.(df.index))
        plants===nothing && (plants=names)
        names==plants || error("$file records other plants than the scenario's other redispatch files")
        node=Dict{String,Int}()
        for plant in names
            at=get(p.plant2node,plant,nothing)
            at===nothing && error("$file: plant $plant has no node in params.jld2 (plant2node)")
            haskey(n.ni,at) || error("$file: plant $plant is located at unknown node $at")
            node[plant]=n.ni[at]
        end
        for g in groupby(df,:Time)
            t=Int(first(g.Time));where="$file at model timestep $t"
            haskey(result,t) && error("Overlapping redispatch records in $dir at model timestep $t")
            nrow(g)==length(plants)==length(Set(g.index)) || error("Missing or duplicate plants in $where")
            up=zeros(length(n.nodes));down=zeros(length(n.nodes))
            _lf_redispatch_sum!(up,down,[node[String(x)] for x in g.index],g.GEN_UP,g.GEN_DOWN,g.CHARGE_UP,g.CHARGE_DOWN,atol,where)
            nz=findall(i->!iszero(up[i]) || !iszero(down[i]),eachindex(up))
            result[t]=(nz,up[nz],down[nz])
        end
    end
    return result
end

function _lf_redispatch_sum!(up,down,nodes,genup,gendown,chargeup,chargedown,atol,where)
    for i in eachindex(nodes)
        values=(genup[i],gendown[i],chargeup[i],chargedown[i])
        all(v->v isa Real && isfinite(v) && v>=-atol,values) ||
            error("Missing, non-finite or negative redispatch in $where")
        up[nodes[i]]+=values[1]+values[4];down[nodes[i]]+=values[2]+values[3]
    end
end

function _lf_redispatch_vectors(redispatch,t,count)
    redispatch===nothing && return (nothing,nothing)
    entry=get(redispatch,t,nothing);entry===nothing && return (nothing,nothing)
    up=zeros(count);down=zeros(count);up[entry[1]]=entry[2];down[entry[1]]=entry[3]
    return (up,down)
end

function _lf_vector(df,ids,lookup,column,where)
    nrow(df)==length(ids) && Set(df.index)==Set(ids) || error("Missing/duplicate/unknown IDs in $where")
    values=zeros(length(ids))
    for row in eachrow(df)
        v=row[column];v isa Real && isfinite(v) || error("Non-finite value in $where")
        values[lookup[row.index]]=v
    end
    return values
end

function _lf_capacities(df,lookup,defaults,where)
    values=Union{Nothing,Float64}[v for v in defaults]
    if df!==nothing && :line_capacity in propertynames(df)
        for row in eachrow(df)
            ismissing(row.line_capacity) || (values[lookup[row.index]]=row.line_capacity)
        end
    end
    all(v->v===nothing || (isfinite(v) && v>=0),values) || error("Invalid line capacity in $where")
    return values==defaults ? nothing : values # Only embed overrides of scenario capacities.
end

function _lf_frame(rows,t,n,scenario,state;atol,rtol,redispatch=nothing)
    where="$scenario/$state at model timestep $t"
    net=:NETINPUT in propertynames(rows.net[t]) ? _lf_vector(rows.net[t],n.nodes,n.ni,:NETINPUT,where*" NETINPUT") : nothing
    ac=_lf_vector(rows.net[t],n.nodes,n.ni,:ACINJECTION,where*" ACINJECTION")
    flow=_lf_vector(rows.flow[t],n.lines,n.li,:LINEFLOW,where*" LINEFLOW")
    predicted=n.H*ac;errorMW=maximum(abs,predicted-flow)
    all(abs(predicted[i]-flow[i])<=atol+rtol*abs(flow[i]) for i in eachindex(flow)) ||
        error("$where: PTDF × ACINJECTION differs from saved LINEFLOW by up to $errorMW MW; the map cannot claim these contributions reproduce the recorded flows")
    dc=nothing;dcerror=nothing
    if rows.dc!==nothing && haskey(rows.dc,t)
        dc=_lf_vector(rows.dc[t],n.dc,n.di,:DCLINEFLOW,where*" DCLINEFLOW")
        balance=zeros(length(n.nodes))
        for (j,l) in enumerate(n.geometry.dcLines)
            balance[l.from+1]-=dc[j];balance[l.to+1]+=dc[j]
        end
        if net!==nothing
            dcerror=maximum(abs,net-ac-balance)
            all(abs(net[i]-ac[i]-balance[i])<=atol+rtol*max(abs(net[i]),abs(ac[i])) for i in eachindex(net)) ||
                error("$where: NETINPUT − ACINJECTION differs from the recorded DC-link balance by up to $dcerror MW")
        end
    elseif isempty(n.dc)
        dc=Float64[]
        if net!==nothing
            dcerror=maximum(abs,net-ac)
            dcerror<=atol+rtol*maximum(abs,net) || error("$where: NETINPUT differs from ACINJECTION in a network with no DC links")
        end
    end
    lineCapacity=_lf_capacities(rows.flow[t],n.li,n.lineCapacity,where)
    dcrows=rows.dc!==nothing && haskey(rows.dc,t) ? rows.dc[t] : nothing
    dcCapacity=_lf_capacities(dcrows,n.di,n.dcCapacity,where)
    redispatchUp,redispatchDown=_lf_redispatch_vectors(redispatch,t,length(n.nodes))
    frame=(;time=t,netInput=net,acInjection=ac,lineFlow=flow,dcFlow=dc,lineFlowSource=rows.source*"_LINEFLOW",
        lineCapacity,dcCapacity,redispatchUp,redispatchDown)
    check=(;scenario,market_state=state,Time=t,n_nodes=length(n.nodes),n_ac_lines=length(n.lines),
        lineflow_source=frame.lineFlowSource,netinput_values_available=net!==nothing,
        max_lineflow_error_MW=errorMW,max_dc_balance_error_MW=dcerror===nothing ? missing : dcerror,
        dc_values_available=dc!==nothing,max_NETINPUT_ACINJECTION_difference_MW=net===nothing ? missing : maximum(abs,net-ac),
        redispatch_values_available=redispatchUp!==nothing,max_redispatch_netinput_residual_MW=missing)
    return frame,check
end

# Lossless IEEE-754 Float64 packet, JSON offsets, gzip and base64 embedding.
function _lf_pack(frames)
    values=Float64[]
    function pack(v)
        all(iszero,v) && return nothing
        offset=length(values);append!(values,v);return [offset,length(v)]
    end
    headers=map(frames) do f
        net=f.netInput===nothing ? nothing : pack(f.netInput)
        (;time=f.time,netInput=net,netInputAvailable=f.netInput!==nothing,lineFlowSource=f.lineFlowSource,
            lineCapacity=f.lineCapacity,dcCapacity=f.dcCapacity,
            acInjection=f.acInjection==f.netInput ? net : pack(f.acInjection),
            lineFlow=pack(f.lineFlow),dcAvailable=f.dcFlow!==nothing,dcFlow=f.dcFlow===nothing ? nothing : pack(f.dcFlow),
            redispatchAvailable=f.redispatchUp!==nothing,
            redispatchUp=f.redispatchUp===nothing ? nothing : pack(f.redispatchUp),
            redispatchDown=f.redispatchDown===nothing ? nothing : pack(f.redispatchDown))
    end
    header=Vector{UInt8}(JSON3.write((;frames=headers)))
    io=IOBuffer();write(io,htol(UInt32(length(header))));write(io,header)
    write(io,zeros(UInt8,mod(-(4+length(header)),8)));write(io,htol.(reinterpret(UInt64,values)))
    return transcode(CodecZlib.GzipCompressor,take!(io))
end
