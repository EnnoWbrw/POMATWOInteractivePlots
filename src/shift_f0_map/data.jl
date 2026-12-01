const _SF_FILES=(net="REFDAY_NETINPUT.arrow",shift="REFDAY_SHIFT.arrow",
    flow="REFDAY_LINEFLOW.arrow",ram="DayAhead_RAM.arrow",bil="DayAhead_BIL_EXCHANGE.arrow")

"""Discover direct child scenarios from REFDAY file contents, not scenario names."""
function discover_shift_scenarios(results_dir::AbstractString;scenarios=nothing)
    root=abspath(results_dir);isdir(root) || throw(ArgumentError("Results folder does not exist: $root"))
    candidates=scenario_dirs(root,scenarios)
    scenarios=NamedTuple[];skipped=NamedTuple[]
    for dir in candidates
        parts=filter(d->any(isfile(joinpath(d,f)) for f in (_SF_FILES.net,_SF_FILES.shift,_SF_FILES.flow)),[dir;filter(isdir,readdir(dir;join=true))])
        if isempty(parts)
            push!(skipped,(;id=basename(dir),reason="No saved REFDAY_NETINPUT.arrow"));continue
        end
        isfile(joinpath(dir,"params.jld2")) || error("Missing scenario parameters: $dir/params.jld2")
        for part in parts, file in values(_SF_FILES)
            isfile(joinpath(part,file)) || error("Incomplete REFDAY scenario: missing $(joinpath(part,file))")
        end
        push!(scenarios,(;path=dir,parts=sort!(parts)))
    end
    isempty(scenarios) && error("No REFDAY scenarios found in $root")
    return (;scenarios,skipped)
end

_sf_matrix_rows(A)=[collect(A[i,:]) for i in axes(A,1)]
_sf_safe_json(data)=replace(String(JSON3.write(data)),"</"=>"<\\/")
_sf_sortkey(id)=replace(String(id),r"\d+"=>s->lpad(s,20,'0'))
function _sf_network(p)
    nodes=sort!(collect(p.sets.N);by=_sf_sortkey);lines=sort!(collect(p.sets.L);by=_sf_sortkey)
    isempty(nodes) && error("Network has no nodes");isempty(lines) && error("Network has no AC lines")
    ni=Dict(n=>i for (i,n) in enumerate(nodes));li=Dict(l=>i for (i,l) in enumerate(lines))
    zones=sort!(collect(p.sets.Z));zi=Dict(z=>i for (i,z) in enumerate(zones))
    nz=Dict(n=>z for (z,ns) in p.nodes_in_zone for n in ns)
    length(nz)==length(nodes) && Set(keys(nz))==Set(nodes) || error("Incomplete node-to-zone mapping")
    nodeinfo=map(nodes) do n
        coords=get(p.node_coords,n,nothing)
        coords!==nothing && length(coords)>=2 || error("Missing coordinates for $n")
        lon,lat=coords[1:2]
        isfinite(lon) && isfinite(lat) && -180<=lon<=180 && -85.05<=lat<=85.05 || error("Invalid Web Mercator coordinates for $n")
        (;id=n,zone=nz[n],lon,lat)
    end
    lineinfo=[(;id=l,from=ni[p.line_start[l]]-1,to=ni[p.line_end[l]]-1) for l in lines]
    dcinfo=[(;id=l,from=ni[p.dc_start[l]]-1,to=ni[p.dc_end[l]]-1) for l in sort!(collect(p.sets.DC);by=_sf_sortkey)]
    H=POMATWO.dict_to_matrix(p.ptdf)
    Hn=[H[l,n] for l in lines,n in nodes]
    all(isfinite,Hn) || error("Non-finite nodal PTDF")
    return (;nodes,lines,zones,ni,li,zi,nz,H,Hn,geometry=(nodes=nodeinfo,lines=lineinfo,dcLines=dcinfo))
end

function _sf_read_part(path,wanted)
    tables=map(_SF_FILES) do filename
        table=read_arrow(joinpath(path,filename))
        :Time in propertynames(table) || error("Missing Time in $path/$filename")
        all(t->t isa Integer,table.Time) || error("Model times must be integers in $path/$filename")
        wanted===nothing || filter!(:Time=>in(wanted),table)
        table
    end
    times=sort!(unique(Int.(tables.net.Time)))
    for (name,table) in pairs(tables)
        issubset(Set(table.Time),Set(times)) || error("$name has times absent from REFDAY_NETINPUT in $path")
    end
    grouped=map(table->Dict(Int(key.Time)=>g for (key,g) in pairs(groupby(table,:Time))),tables)
    return (;tables,grouped,times,path)
end

function _sf_require_columns(df,cols,where)
    all(c->c in propertynames(df),cols) || error("Missing columns in $where; need $cols")
end
function _sf_injections(df,n,where)
    _sf_require_columns(df,(:index,:ACINJECTION_REF,:ACINJECTION),where)
    nrow(df)==length(n.nodes) && Set(df.index)==Set(n.nodes) || error("Missing/duplicate nodes in $where")
    ref=zeros(length(n.nodes));final=similar(ref)
    for row in eachrow(df)
        ref[n.ni[row.index]]=row.ACINJECTION_REF;final[n.ni[row.index]]=row.ACINJECTION
    end
    all(isfinite,ref) && all(isfinite,final) || error("Non-finite injections in $where")
    return ref,final
end

function _sf_timed_zonal(params,n,strategy,rows;normalize_empty)
    vals=zeros(length(n.nodes),length(rows.times))
    for (j,t) in enumerate(rows.times)
        _,final=_sf_injections(rows.grouped.net[t],n,"$(rows.path) time $t")
        vals[:,j]=final
    end
    ac=POMATWO.Containers.DenseAxisArray(vals,n.nodes,rows.times)
    G=POMATWO.build_gsk_timeseries(params,strategy,ac,rows.times;normalize_empty)
    return POMATWO.zonal_ptdf(n.H,G)
end

_sf_z(Z,l,z,t)=ndims(Z)==2 ? Z[l,z] : Z[l,z,t]
_sf_residual(n,Z,t=nothing)=[n.H[l,node]-_sf_z(Z,l,n.nz[node],t) for l in n.lines,node in n.nodes]
function _sf_check(errorMW,atol,what,where)
    isfinite(errorMW) && errorMW<=atol || error("$where: $what discrepancy $errorMW MW exceeds $atol MW. Check the supplied market GSK and source records.")
end

function _sf_frame(rows,t,n,Z,R,id;atol,binding_atol,binding_rtol)
    where="$id at model time $t"
    ref,final=_sf_injections(rows.grouped.net[t],n,where)
    shifts=Dict{String,Vector{Float64}}();np_relax=0.0
    if haskey(rows.grouped.shift,t)
        sh=rows.grouped.shift[t];_sf_require_columns(sh,(:node,:component,:delta),where*" shifts")
        for row in eachrow(sh)
            isfinite(row.delta) || error("Non-finite shift in $where")
            c=String(row.component)
            if c=="np_relax";np_relax+=abs(row.delta);continue;end
            haskey(n.ni,row.node) || error("Unknown shift node $(row.node) in $where")
            c=="total" && error("Reserved component name 'total' in $where; expected applied components")
            get!(()->zeros(length(n.nodes)),shifts,c)[n.ni[row.node]]+=row.delta
        end
    end
    delta=zeros(length(n.nodes))
    for c in sort!(collect(keys(shifts)));delta .+= shifts[c];end
    injection_error=maximum(abs,final-(ref-delta));_sf_check(injection_error,atol,"nodal shift reconstruction",where)
    seedf0=-R*ref;finalf0=-R*final;totalf0=R*delta
    contribution_error=maximum(abs,seedf0+totalf0-finalf0);_sf_check(contribution_error,atol,"F0 shift reconstruction",where)
    all(isfinite,R) && all(isfinite,seedf0) && all(isfinite,finalf0) || error("Non-finite F0 weights/values in $where")
    haskey(rows.grouped.flow,t) || error("Missing REFDAY line flows in $where")
    flow=rows.grouped.flow[t];_sf_require_columns(flow,(:index,:LINEFLOW),where*" line flows")
    nrow(flow)==length(n.lines) && Set(flow.index)==Set(n.lines) || error("Missing/duplicate AC line flow in $where")
    physical=n.Hn*final
    flow_error=maximum(abs(row.LINEFLOW-physical[n.li[row.index]]) for row in eachrow(flow))
    _sf_check(flow_error,atol,"REFDAY line flow",where)
    haskey(rows.grouped.ram,t) || error("No saved RAM F0 available for verification in $where")
    ram=rows.grouped.ram[t];_sf_require_columns(ram,(:index,:F0,:RAM_POS,:RAM_NEG,:fmax),where*" RAM")
    nrow(ram)==length(unique(ram.index)) && all(haskey(n.li,l) for l in ram.index) || error("Duplicate/unknown RAM line in $where")
    all(row->all(isfinite,(row.F0,row.RAM_POS,row.RAM_NEG,row.fmax)) && row.fmax>=0,eachrow(ram)) || error("Non-finite/invalid RAM in $where")
    ram_error=maximum(abs(row.F0-finalf0[n.li[row.index]]) for row in eachrow(ram))
    _sf_check(ram_error,atol,"saved RAM F0",where)
    haskey(rows.grouped.bil,t) || error("Missing bilateral exchanges in $where")
    bil=rows.grouped.bil[t];_sf_require_columns(bil,(:From,:To,:BIL_EXCHANGE),where*" exchanges")
    nrow(unique(bil,[:From,:To]))==nrow(bil) || error("Duplicate bilateral exchange in $where")
    np=zeros(length(n.zones))
    for row in eachrow(bil)
        haskey(n.zi,row.From) && haskey(n.zi,row.To) && isfinite(row.BIL_EXCHANGE) || error("Invalid bilateral exchange in $where")
        np[n.zi[row.To]]+=row.BIL_EXCHANGE;np[n.zi[row.From]]-=row.BIL_EXCHANGE
    end
    binding=zeros(Int,length(n.lines)) # 0: not a CNE; 1: no; 2: yes
    for row in eachrow(ram)
        commercial=-sum(_sf_z(Z,row.index,z,t)*np[j] for (j,z) in enumerate(n.zones))
        tol=max(binding_atol,binding_rtol*row.fmax)
        binding[n.li[row.index]]=min(row.RAM_POS-commercial,commercial-row.RAM_NEG)<=tol ? 2 : 1
    end
    frame=(;time=t,shifts,referenceInjection=ref,finalInjection=final,binding,npRelaxAbs=np_relax,
        residualWeights=ndims(Z)==3 ? _sf_matrix_rows(R) : nothing)
    check=(;scenario=id,Time=t,n_nodes=length(n.nodes),n_lines=length(n.lines),
        max_injection_error_MW=injection_error,max_contribution_error_MW=contribution_error,
        max_lineflow_error_MW=flow_error,max_RAM_F0_error_MW=ram_error)
    return frame,check
end

# Lossless packet: UInt32-LE header length, UTF-8 JSON metadata padded to eight
# bytes, then IEEE-754 Float64-LE values. Offsets/counts refer to Float64 entries.
# Identically zero vectors are represented by null; no nonzero value is rounded.
function _sf_pack_frames(frames)
    numbers=Float64[]
    function vector(v;keep=false)
        !keep && all(iszero,v) && return nothing
        offset=length(numbers);append!(numbers,v);return [offset,length(v)]
    end
    headers=map(frames) do f
        weights=f.residualWeights===nothing ? nothing : vector(reduce(vcat,f.residualWeights);keep=true)
        (;time=f.time,shifts=Dict(c=>vector(v) for (c,v) in f.shifts),
            referenceInjection=vector(f.referenceInjection),finalInjection=vector(f.finalInjection),
            binding=f.binding,npRelaxAbs=f.npRelaxAbs,residualWeights=weights)
    end
    header=Vector{UInt8}(JSON3.write((;frames=headers)))
    io=IOBuffer();write(io,htol(UInt32(length(header))));write(io,header)
    write(io,zeros(UInt8,mod(-(4+length(header)),8)))
    write(io,htol.(reinterpret(UInt64,numbers)))
    return transcode(CodecZlib.GzipCompressor,take!(io))
end

function _sf_components(ids)
    known=["RES_prestep"=>"RES prestep","load_prestep"=>"Load prestep",
        "conv"=>"Conventional shift","sto"=>"Storage shift","load"=>"Load shift",
        "balance"=>"Balance shift","RES"=>"RES shift"]
    result=[(;id="total",label="Total shift")]
    for (id,label) in known;id in ids && push!(result,(;id,label));end
    for id in sort!(collect(setdiff(ids,Set(first.(known)))))
        push!(result,(;id,label=id))
    end
    return result
end
