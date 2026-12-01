_rp_json(x) = replace(String(JSON3.write(x)), "</" => "<\\/")
_rp_sortkey(x) = replace(String(x), r"\d+" => s -> lpad(s,20,'0'))
_rp_arrow(path) = read_arrow(path)

function _rp_binding_table(input,root)
    if input===:auto
        parent=isfile(joinpath(root,"params.jld2")) ? dirname(root) : root
        paths=unique([joinpath(dir,tail...) for dir in (root,parent) for tail in
            (("binding_ram.csv",),("analysis","binding_ram.csv"),("analysis","ram_analysis","binding_ram.csv"))])
        found=findfirst(isfile,paths)
        input=found===nothing ? nothing : paths[found]
    end
    input===nothing && return (nothing,nothing)
    table=if input isa AbstractString
        isfile(input) || throw(ArgumentError("Binding CSV does not exist: $input"))
        CSV.read(input,DataFrame;select=(i,name)->Symbol(name) in (:scenario,:Time,:line,:index,:direction,:binding,:ram))
    elseif input isa AbstractDataFrame
        DataFrame(input;copycols=true)
    else
        throw(ArgumentError("binding_data must be :auto, nothing, a CSV path or a DataFrame"))
    end
    all(c->c in propertynames(table),(:Time,:direction,:binding)) || error("Binding data needs Time, direction and binding columns")
    (:line in propertynames(table) || :index in propertynames(table)) || error("Binding data needs a line or index column")
    table,input isa AbstractString ? abspath(input) : "provided DataFrame"
end

function _rp_binding_flags(table,id,ids,times,pos,neg;single_scenario,atol)
    table===nothing && return nothing
    has_scenario=:scenario in propertynames(table)
    !has_scenario && !single_scenario && error("Binding data for multiple scenarios needs a scenario column")
    rows=has_scenario ? filter(r->String(r.scenario)==id,table) : table
    isempty(rows) && return nothing # An omitted scenario has unknown binding status.
    ni=Dict(l=>i for (i,l) in enumerate(ids));ti=Dict(t=>i for (i,t) in enumerate(times))
    flags=zeros(UInt8,length(ids),length(times));seen=Set{Tuple{String,Int,String}}()
    linecol=:line in propertynames(rows) ? :line : :index
    for row in eachrow(rows)
        row.Time isa Integer || error("Binding time must be an integer in $id")
        t=Int(row.Time);haskey(ti,t) || continue
        line=String(row[linecol]);haskey(ni,line) || error("Unknown binding CNE $line in $id at $t")
        direction=lowercase(String(row.direction))
        direction in ("pos","neg") || error("Invalid binding direction $direction in $id")
        key=(line,t,direction);key in seen && error("Duplicate binding record: $id/$key");push!(seen,key)
        text=lowercase(string(row.binding));text in ("true","false","1","0") || error("Invalid binding flag in $id/$key")
        i,j=ni[line],ti[t]
        if :ram in propertynames(rows) && !ismissing(row.ram)
            expected=direction=="pos" ? pos[i,j] : -neg[i,j]
            isfinite(row.ram) && abs(row.ram-expected)<=atol || error("Binding data does not match saved RAM in $id/$key")
        end
        text in ("true","1") && (flags[i,j] |= direction=="pos" ? 0x01 : 0x02)
    end
    flags
end

function _rp_network(p)
    nodes = sort!(String.(collect(p.sets.N)); by=_rp_sortkey)
    isempty(nodes) && error("Network has no nodes")
    lines = sort!(String.(collect(p.sets.L)); by=_rp_sortkey)
    zones = sort!(String.(collect(p.sets.Z)))
    ni = Dict(n=>i-1 for (i,n) in enumerate(nodes))
    nz = Dict(String(n)=>String(z) for (z,ns) in p.nodes_in_zone for n in ns)
    nodeinfo = map(nodes) do n
        lon,lat = p.node_coords[n][1:2]
        all(isfinite,(lon,lat)) && -180<=lon<=180 && -85.05<=lat<=85.05 || error("Invalid coordinates: $n")
        (;id=n,zone=nz[n],lon,lat)
    end
    lineinfo = map(lines) do l
        a,b = p.line_start[l],p.line_end[l]
        # A +1 MW feed-in at the saved start and -1 MW at the saved end
        # determines which RAM sign permits that physical direction.
        sensitivity = p.ptdf[(l,a)] - p.ptdf[(l,b)]
        isfinite(sensitivity) && abs(sensitivity)>1e-10 || error("Cannot orient RAM on $l from saved PTDF")
        (;id=l,from=ni[a],to=ni[b],positiveFrom=sensitivity>0 ? ni[a] : ni[b],
          positiveTo=sensitivity>0 ? ni[b] : ni[a],startToEndSensitivity=sensitivity)
    end
    zoneinfo = map(zones) do z
        members=filter(n->n.zone==z,nodeinfo)
        # Zones without represented nodes still need a visible price label.
        # Prefer the zone's node centre, falling back to the whole network.
        labelnodes=isempty(members) ? nodeinfo : members
        (;id=z,lon=sum(n.lon for n in labelnodes)/length(labelnodes),lat=sum(n.lat for n in labelnodes)/length(labelnodes))
    end
    (;nodes=nodeinfo,lines=lineinfo,zones=zoneinfo)
end

function _rp_read(path, columns, start, stop)
    df=_rp_arrow(path)
    all(c->c in propertynames(df),columns) || error("Missing columns in $path; need $columns")
    all(t->t isa Integer,df.Time) || error("Non-integer model timestep in $path")
    filter!(r->start<=r.Time<=stop,df)
    df
end

function _rp_panel(df, ids, times, column, idcolumn, where)
    nrow(df)==length(ids)*length(times) || error("Incomplete or duplicate records: $where")
    imap=Dict(id=>i for (i,id) in enumerate(ids)); tmap=Dict(t=>i for (i,t) in enumerate(times))
    values=fill(NaN,length(ids),length(times))
    for r in eachrow(df)
        i=get(imap,String(r[idcolumn]),0); j=get(tmap,Int(r.Time),0)
        i>0 && j>0 || error("Unknown ID/timestep: $where")
        isnan(values[i,j]) || error("Duplicate ID/timestep: $where")
        v=r[column]
        v isa Real && isfinite(v) || error("Missing/non-finite $column: $where")
        values[i,j]=v
    end
    all(isfinite,values) || error("Missing values: $where")
    values
end

"""
    plot_ram_price_map(results_dir; output_path, start=typemin(Int),
        stop=typemax(Int), initial_timestep=nothing, scenarios=nothing, scenario_labels=Dict())

Build an offline RAM and zonal day-ahead price map from saved scenario results.
Directional bounds come from DayAhead_RAM.arrow; zonal prices are the saved
MarketBalance dual in DayAhead_ZonalMarketBalance.arrow (EUR/MWh).
The browser computes arithmetic means over the selected inclusive time range.
`binding_data=:auto` discovers binding_ram.csv in the result folder or its
analysis/ram_analysis directory (also the parent for one scenario). Supply a CSV
path or DataFrame explicitly, or nothing to disable binding input. Required
columns are Time, line (or index), direction (pos/neg), binding, and scenario when
there are multiple scenarios. Optional ram values are checked against saved RAM.
Scenarios absent from the binding table have unavailable binding status.
`scenarios` optionally restricts a parent results folder to these scenario folder names.

The browser can filter binding directions or both directions of binding CNEs,
show binding frequency, and compare the selected scenario minus a reference.
Comparisons match CNE IDs and use only common saved timesteps. Prices stay those
of the selected scenario. `ram_quantile=0.99` sets the common RAM colour/width cap;
use 1.0 to scale to the maximum. Exact values remain available in tooltips.
`line_width=1.0` sets the starting value of the line-width slider as a multiple of
the automatic density-dependent arrow width (0.25–2.5); viewers can still change it.
"""
function plot_ram_price_map(results_dir::AbstractString;
        output_path=joinpath(results_dir,"analysis","ram_price_map.html"),
        start::Integer=typemin(Int),stop::Integer=typemax(Int),initial_timestep=nothing,timesteps=nothing,
        scenarios=nothing,scenario_labels=Dict{String,String}(),binding_data=:auto,ram_quantile::Real=0.99,atol::Real=1e-6,line_width::Real=1.0,verbose=true)
    start<=stop || error("--start must be <= --stop")
    isfinite(atol) && atol>=0 || error("Invalid tolerance")
    isfinite(ram_quantile) && 0<ram_quantile<=1 || throw(ArgumentError("ram_quantile must be in (0,1]"))
    isfinite(line_width) && 0.25<=line_width<=2.5 ||
        throw(ArgumentError("line_width must be between 0.25 and 2.5 (multiple of the automatic width)"))
    wanted=timesteps===nothing ? nothing : Set(Int.(collect(timesteps)))
    wanted!==nothing && isempty(wanted) && throw(ArgumentError("timesteps is empty"))
    root=abspath(results_dir); isdir(root) || error("Results folder does not exist: $root")
    candidates=scenario_dirs(root,scenarios)
    bindings,binding_source=_rp_binding_table(binding_data,root)
    single_scenario=count(d->isfile(joinpath(d,"params.jld2")),candidates)==1
    target=abspath(output_path); endswith(lowercase(target),".html") || error("Output must end in .html")
    mkpath(dirname(target))
    scenarios=Any[]; checks=NamedTuple[]; skipped=NamedTuple[]; blocks=String[]
    geometry=nothing; timeset=Set{Int}(); rammax=0.0; pctmax=0.0; pricemin=Inf; pricemax=-Inf
    ram_samples=Float64[];pct_samples=Float64[]
    for dir in candidates
        isfile(joinpath(dir,"params.jld2")) || continue
        id=basename(dir); verbose && (println("Reading RAM/prices: ",id);flush(stdout))
        parts=filter(d->isfile(joinpath(d,"DayAhead_RAM.arrow")),[dir;filter(isdir,readdir(dir;join=true))])
        if isempty(parts)
            push!(skipped,(;scenario=id,reason="No DayAhead_RAM.arrow"));continue
        end
        p=load_params(dir); net=_rp_network(p)
        records=Any[]; seen=Set{Int}(); cnes=nothing
        for part in sort(parts)
            ram=_rp_read(joinpath(part,"DayAhead_RAM.arrow"),[:index,:Time,:RAM_POS,:RAM_NEG,:F0,:fmax,:FRM,:minRAM],start,stop)
            isempty(ram) && continue
            pricepath=joinpath(part,"DayAhead_ZonalMarketBalance.arrow")
            isfile(pricepath) || error("Missing $pricepath")
            prices=_rp_read(pricepath,[:Zone,:Time,:MarketBalance],start,stop)
            if wanted!==nothing
                filter!(r->r.Time in wanted,ram)
                filter!(r->r.Time in wanted,prices)
            end
            isempty(ram) && continue
            times=sort!(unique(Int.(ram.Time)))
            Set(times)==Set(prices.Time) || error("RAM/price time coverage differs: $part")
            isempty(intersect(seen,Set(times))) || error("Overlapping result parts: $part")
            union!(seen,times)
            ids=sort!(unique(String.(ram.index));by=_rp_sortkey)
            # params.jld2 can precede CNE selection. The saved RAM table is
            # authoritative for the active CNEs; every ID must exist in topology.
            issubset(Set(ids),Set(l.id for l in net.lines)) || error("Unknown RAM line IDs: $part")
            if cnes===nothing
                cnes=ids
            elseif cnes!=ids
                error("CNE set changes: $part")
            end
            # CCM runs (SHC/AHC) save finite F_UAF; legacy rows omit it or store NaN.
            ccm=:F_UAF in propertynames(ram) && !all(isnan,ram.F_UAF)
            ccm && !(:minRAM_floor in propertynames(ram)) && error("CCM RAM without minRAM_floor: $part")
            cols=[:RAM_POS,:RAM_NEG,:F0,:fmax,:FRM,:minRAM]
            ccm && append!(cols,[:F_UAF,:minRAM_floor])
            vals=Dict(k=>_rp_panel(ram,ids,times,k,:index,part) for k in cols)
            price=_rp_panel(prices,[z.id for z in net.zones],times,:MarketBalance,:Zone,part)
            cap=vals[:fmax]; all(>(0),cap) || error("Nonpositive line capacity: $part")
            pos=vals[:RAM_POS]; neg=vals[:RAM_NEG]
            all(>=(0),pos) && all(<=(0),neg) || error("RAM signs invalid: $part")
            margin=(1 .-vals[:FRM]).*cap; minram=vals[:minRAM].*cap
            if ccm
                # Art. 17/19 rule of POMATWO's _ram_ccm: the 70 % target is reduced by
                # unscheduled allocated flow F_UAF, and RAM never falls below the floor.
                uaf=vals[:F_UAF]; floorram=vals[:minRAM_floor].*cap
                exppos=max.(margin.-vals[:F0],minram.-uaf,floorram)
                expneg=min.(.-margin.-vals[:F0],.-minram.-uaf,.-floorram)
            else
                exppos=max.(margin.-vals[:F0],minram)
                expneg=min.(.-margin.-vals[:F0],.-minram)
            end
            ep=maximum(abs.(pos-exppos)); en=maximum(abs.(neg-expneg))
            max(ep,en)<=atol || error("RAM identity failure: $part, positive $ep, negative $en MW")
            push!(checks,(;scenario=id,part=basename(part),first_time=first(times),last_time=last(times),
                timesteps=length(times),cnes=length(ids),zones=length(net.zones),max_ram_pos_error_MW=ep,max_ram_neg_error_MW=en))
            push!(records,(;times,pos,neg=-neg,cap,price))
        end
        if isempty(records)
            push!(skipped,(;scenario=id,reason="No RAM in requested timestep range"));continue
        end
        if geometry===nothing; geometry=net
        elseif geometry!=net; error("Network geometry/orientation differs in $id; build separate maps")
        end
        times=reduce(vcat,[r.times for r in records]); order=sortperm(times); times=times[order]
        pos=hcat((r.pos for r in records)...)[:,order]; neg=hcat((r.neg for r in records)...)[:,order]
        cap=hcat((r.cap for r in records)...)[:,order]; price=hcat((r.price for r in records)...)[:,order]
        flags=_rp_binding_flags(bindings,id,cnes,times,pos,neg;single_scenario,atol)
        rammax=max(rammax,maximum(pos),maximum(neg)); pctmax=max(pctmax,maximum(100 .*pos./cap),maximum(100 .*neg./cap))
        pricemin=min(pricemin,minimum(price)); pricemax=max(pricemax,maximum(price)); union!(timeset,times)
        if ram_quantile<1
            append!(ram_samples,vec(pos));append!(ram_samples,vec(neg))
            append!(pct_samples,vec(100 .*pos./cap));append!(pct_samples,vec(100 .*neg./cap))
        end
        # Julia's column-major layout gives one complete vector per timestep.
        packet=vcat(vec(pos),vec(neg),vec(cap),vec(price))
        flags===nothing || append!(packet,Float64.(vec(flags)))
        block="ram-block-$(length(scenarios)+1)"
        push!(blocks,"<script type=\"application/octet-stream\" id=\"$block\">"*base64encode(transcode(CodecZlib.GzipCompressor,collect(reinterpret(UInt8,packet))))*"</script>")
        push!(scenarios,(;id,label=String(get(scenario_labels,id,replace(id,"_"=>" "))),times,cnes,block,binding=flags!==nothing,bindingCount=flags===nothing ? nothing : sum(count_ones,flags),
            means=(;positive=vec(sum(pos;dims=2))./length(times),negative=vec(sum(neg;dims=2))./length(times),price=vec(sum(price;dims=2))./length(times))))
        verbose && (println("Verified ",length(times)," timesteps; ",length(cnes)," CNEs; ",length(net.zones)," zones");flush(stdout))
    end
    isempty(scenarios) && error("No matching saved RAM and zonal day-ahead prices in $root")
    wanted===nothing || issubset(wanted,timeset) || error("Requested timesteps absent from saved RAM/prices: $(sort!(collect(setdiff(wanted,timeset))))")
    times=sort!(collect(timeset)); initial=initial_timestep===nothing ? first(times) : Int(initial_timestep)
    initial in timeset || error("Initial timestep $initial is unavailable")
    # Only the folder name: the HTML is meant to be shared and must not reveal local paths.
    data=(;schemaVersion=1,mapType="directional-ram-zonal-price",sourceRoot=basename(root),
        times,initialTime=initial,initialScenario=findfirst(s->initial in s.times,scenarios)-1,
        nodes=geometry.nodes,lines=geometry.lines,zones=geometry.zones,scenarios,skipped,lineWidth=Float64(line_width),
        scales=(;ramMW=rammax,ramPct=pctmax,ramQuantile=ram_quantile,ramMWCap=isempty(ram_samples) ? rammax : quantile(ram_samples,ram_quantile),ramPctCap=isempty(pct_samples) ? pctmax : quantile(pct_samples,ram_quantile),priceMin=pricemin,priceMax=pricemax),
        bindingSource="binding_ram: day-ahead FBMC_pos/FBMC_neg constraint with zonal commercial flow at its RAM limit",
        bindingDataSource=binding_source,
        priceSource="DayAhead_ZonalMarketBalance.arrow: MarketBalance",priceUnit="EUR/MWh",
        aggregation="Arithmetic mean over saved timesteps in the inclusive range; each RAM direction averaged separately; percentage mode averages hourly RAM/fmax.")
    assets=joinpath(@__DIR__,"assets"); shared=SHARED_ASSETS
    template=read(joinpath(assets,"ram_price_map.html"),String)
    vendor=joinpath(shared,"vendor"); pdf=IOBuffer()
    fonts=(;regular=base64encode(read(joinpath(vendor,"DejaVuSans.ttf"))),bold=base64encode(read(joinpath(vendor,"DejaVuSans-Bold.ttf"))))
    write(pdf,"<script id=\"map-fonts\" type=\"application/json\">",_rp_json(fonts),"</script>\n")
    for file in ["jspdf.umd.min.js","svg2pdf.umd.min.js"]
        js=replace(read(joinpath(vendor,file),String),r"(?m)^//# sourceMappingURL=.*$"=>"")
        write(pdf,"<script>",replace(js,"</script"=>"<\\/script"),"</script>\n")
    end
    for file in ["LICENSE.jspdf","LICENSE.svg2pdf","LICENSE_DEJAVU"]
        write(pdf,"<script type=\"text/plain\">",replace(read(joinpath(vendor,file),String),"</"=>"<\\/"),"</script>\n")
    end
    html=replace(template,"__MAP_DATA__"=>_rp_json(data),
        "__MAP_GEOGRAPHY__"=>replace(read(joinpath(shared,"countries.geojson"),String),"</"=>"<\\/"),
        "__MAP_BLOCKS__"=>join(blocks,"\n"),"__PDF_LIBRARIES__"=>String(take!(pdf)),
        "__MAP_JS__"=>read(joinpath(assets,"ram_price_map.js"),String))
    # Publish only after every source and RAM identity has passed validation.
    stage,io=mktemp(dirname(target))
    try
        write(io,html);close(io);mv(stage,target;force=true)
    finally
        isopen(io) && close(io);isfile(stage) && rm(stage)
    end
    stem=splitext(target)[1]
    write(stem*".manifest.json",_rp_json(data));CSV.write(stem*".verification.csv",DataFrame(checks))
    (;html=target,manifest=stem*".manifest.json",verification=stem*".verification.csv")
end
