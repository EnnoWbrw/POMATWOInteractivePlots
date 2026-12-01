_dp_json(x) = replace(String(JSON3.write(x)), "</" => "<\\/")
_dp_sortkey(x) = replace(String(x), r"\d+" => s -> lpad(s, 20, '0'))

# A column whose values all stay below this (MW) is floating-point residue, not a band.
# Same threshold as POMATWO's plotting extension (1e-9 GW).
const _DP_TOL = 1e-6

# Panels from top to bottom, as in POMATWO's `plot_DA_w_Redisp_interactive`.
const _DP_STAGES = (("Redispatch", "After redispatch"), ("DayAhead", "Day-ahead"))

_dp_parts(dir) = [dir; sort!(filter(isdir, readdir(dir; join=true)))]

"""
Concatenate one saved table over a scenario folder and its direct subfolders.
Returns `nothing` without such a file. Optional columns are kept only when every
file has them. Rows are restricted to the requested model times.
"""
function _dp_table(parts, file, columns, window; optional=Symbol[])
    paths = filter(isfile, [joinpath(p, file) for p in parts])
    isempty(paths) && return nothing
    frames = DataFrame[]
    for path in paths
        df = read_arrow(path)
        names = propertynames(df)
        all(in(names), columns) || error("Missing columns in $path; need $(collect(columns))")
        keep = filter(in(names), [collect(columns); optional])
        df = select(df, keep)
        nrow(df) == 0 && (push!(frames, df); continue)
        all(t -> t isa Integer, df.Time) || error("Non-integer model timestep in $path")
        rows = window.start .<= df.Time .<= window.stop
        window.wanted === nothing || (rows .&= in.(df.Time, Ref(window.wanted)))
        push!(frames, df[rows, :])
    end
    table = vcat(frames...; cols=:intersect)
    allunique(zip(table[!, first(columns)], table.Time)) ||
        error("Duplicate $(first(columns))/Time records in $file of $(dirname(first(paths)))")
    table
end

function _dp_check_values(values, where)
    for v in values
        v isa Real && isfinite(v) || error("Missing or non-finite value in $where")
    end
end

"""
Add one stack contribution: `sign × value` summed per (zone, series, time) within
this contribution, then each cell goes to the upward or downward stack by the sign of
that sum. As in POMATWO's plotting extension: generation and curtailment of one plant
type stay separate bands, while nodal net injections of a zone net out first.
"""
function _dp_add!(stage, keys, times, values, locate, sign, where)
    _dp_check_values(values, where)
    acc = stage.acc; touched = stage.touched
    fill!(acc, 0.0); fill!(touched, false)
    for k in eachindex(keys, times, values)
        ti = get(stage.tindex, Int(times[k]), 0)
        ti == 0 && error("$where has model timestep $(times[k]) outside the stage's generation records")
        zi, si = locate(String(keys[k]))
        acc[zi, si, ti] += sign * values[k]; touched[zi, si, ti] = true
    end
    for i in eachindex(acc)
        touched[i] || continue
        v = acc[i]
        v >= 0 ? (stage.pos[i] += v) : (stage.neg[i] += v)
    end
end

# Zone-level slack or load term that is not drawn but enters the balance check.
function _dp_add_term!(target, tindex, keys, times, values, zoneof, where)
    _dp_check_values(values, where)
    for k in eachindex(keys, times, values)
        ti = get(tindex, Int(times[k]), 0)
        ti == 0 && error("$where has model timestep $(times[k]) outside the stage's generation records")
        target[zoneof(String(keys[k])), ti] += values[k]
    end
end

function _dp_zone_map(p, zones)
    zi = Dict(z => i for (i, z) in enumerate(zones))
    node = Dict{String,Int}()
    for (z, ns) in p.nodes_in_zone, n in ns
        haskey(zi, String(z)) && (node[String(n)] = zi[String(z)])
    end
    for (n, z) in p.node2zone
        haskey(node, String(n)) || !haskey(zi, String(z)) || (node[String(n)] = zi[String(z)])
    end
    zi, node
end

function _dp_plant_locator(p, zi, si, where)
    cache = Dict{String,Tuple{Int,Int}}()
    plant -> get!(cache, plant) do
        z = get(p.plant2zone, plant, nothing)
        z === nothing && error("$where: plant $plant has no zone in params.jld2 (plant2zone)")
        haskey(zi, String(z)) || error("$where: plant $plant lies in unknown zone $z")
        type = get(p.plant_type, plant, nothing)
        type === nothing && error("$where: plant $plant has no plant type in params.jld2 (plant_type)")
        (zi[String(z)], si[String(type)])
    end
end

function _dp_region_locator(lookup, series, kind, where)
    region -> begin
        i = get(lookup, region, 0)
        i == 0 && error("$where: unknown $kind $region")
        (i, series)
    end
end

"""
Read one market stage of a scenario. Day-ahead: `GEN` (and its `CU`), `CHARGE`,
zonal `LL` and `EXCHANGE`, or nodal `NETINPUT`/`LL` for a nodal day-ahead.
Redispatch: `GEN_REDISP`, `CU_REDISP`, `CHARGE_REDISP`, `NETINPUT` and the nodal `LL`.
Returns `nothing` if the stage's generation table is absent or empty in the window.
"""
function _dp_stage(parts, id, label, p, zones, window)
    zi, nodezone = _dp_zone_map(p, zones)
    primary = id == "DayAhead" ? "DayAhead_GEN.arrow" : "Redispatch_REDISP.arrow"
    gencols = id == "DayAhead" ? (:index, :Time, :GEN) : (:index, :Time, :GEN_REDISP, :CHARGE_REDISP)
    gen = _dp_table(parts, primary, gencols, window; optional=[id == "DayAhead" ? :CU : :CU_REDISP])
    (gen === nothing || nrow(gen) == 0) && return nothing
    tables = Dict{String,Any}(primary => gen)
    readtable!(file, columns; optional=Symbol[]) = (tables[file] = _dp_table(parts, file, columns, window; optional))
    if id == "DayAhead"
        readtable!("DayAhead_CHARGE.arrow", (:index, :Time, :CHARGE))
        readtable!("DayAhead_EXCHANGE.arrow", (:index, :Time, :EXCHANGE))
        readtable!("DayAhead_ZonalMarketBalance.arrow", (:Zone, :Time); optional=[:LL, :CU, :MarketBalance])
        zonal = tables["DayAhead_EXCHANGE.arrow"] !== nothing || tables["DayAhead_ZonalMarketBalance.arrow"] !== nothing
        if !zonal # Nodal day-ahead: network term and lost load are nodal.
            readtable!("DayAhead_NETINPUT.arrow", (:index, :Time, :NETINPUT))
            readtable!("DayAhead_NodalMarketBalance.arrow", (:Node, :Time); optional=[:LL, :CU])
        end
    else
        readtable!("Redispatch_NETINPUT.arrow", (:index, :Time, :NETINPUT))
        readtable!("Redispatch_NodalMarketRedispBalance.arrow", (:Node, :Time); optional=[:LL, :CU])
    end
    plants = Set(String.(gen.index))
    for file in ("DayAhead_CHARGE.arrow",)
        t = get(tables, file, nothing); t === nothing || union!(plants, String.(t.index))
    end
    types = Set{String}()
    for plant in plants
        type = get(p.plant_type, plant, nothing)
        type === nothing && error("$(id): plant $plant has no plant type in params.jld2 (plant_type)")
        push!(types, String(type))
    end
    names = sort!(collect(types); by=_dp_sortkey)
    has(file) = get(tables, file, nothing) !== nothing && nrow(tables[file]) > 0
    has("DayAhead_EXCHANGE.arrow") && push!(names, "exchange")
    (has("DayAhead_NETINPUT.arrow") || has("Redispatch_NETINPUT.arrow")) && push!(names, "Net injection")
    push!(names, "LL", "CU")
    si = Dict(n => i for (i, n) in enumerate(names))
    times = sort!(unique(Int.(gen.Time)))
    nz, ns, nt = length(zones), length(names), length(times)
    stage = (; tindex=Dict(t => i for (i, t) in enumerate(times)), pos=zeros(nz, ns, nt), neg=zeros(nz, ns, nt),
        acc=zeros(nz, ns, nt), touched=falses(nz, ns, nt))
    slack = zeros(nz, nt) # Balance-slack curtailment, only for the balance check.
    plant = _dp_plant_locator(p, zi, si, id)
    if id == "DayAhead"
        _dp_add!(stage, gen.index, gen.Time, gen.GEN, plant, 1.0, "DayAhead_GEN GEN")
        :CU in propertynames(gen) && _dp_add!(stage, gen.index, gen.Time, gen.CU,
            s -> (plant(s)[1], si["CU"]), 1.0, "DayAhead_GEN CU")
        t = tables["DayAhead_CHARGE.arrow"]
        t === nothing || _dp_add!(stage, t.index, t.Time, t.CHARGE, plant, -1.0, "DayAhead_CHARGE")
        t = tables["DayAhead_EXCHANGE.arrow"]
        has("DayAhead_EXCHANGE.arrow") && _dp_add!(stage, t.index, t.Time, t.EXCHANGE,
            _dp_region_locator(zi, si["exchange"], "zone", "DayAhead_EXCHANGE"), 1.0, "DayAhead_EXCHANGE")
        t = tables["DayAhead_ZonalMarketBalance.arrow"]
        if t !== nothing
            :LL in propertynames(t) && _dp_add!(stage, t.Zone, t.Time, t.LL, _dp_region_locator(zi, si["LL"], "zone", "DayAhead_ZonalMarketBalance"), 1.0, "DayAhead_ZonalMarketBalance LL")
            :CU in propertynames(t) && _dp_add_term!(slack, stage.tindex, t.Zone, t.Time, t.CU, z -> zi[z], "DayAhead_ZonalMarketBalance CU")
        end
        t = get(tables, "DayAhead_NETINPUT.arrow", nothing)
        has("DayAhead_NETINPUT.arrow") && _dp_add!(stage, t.index, t.Time, t.NETINPUT,
            _dp_region_locator(nodezone, si["Net injection"], "node", "DayAhead_NETINPUT"), 1.0, "DayAhead_NETINPUT")
        t = get(tables, "DayAhead_NodalMarketBalance.arrow", nothing)
        if t !== nothing
            :LL in propertynames(t) && _dp_add!(stage, t.Node, t.Time, t.LL, _dp_region_locator(nodezone, si["LL"], "node", "DayAhead_NodalMarketBalance"), 1.0, "DayAhead_NodalMarketBalance LL")
            :CU in propertynames(t) && _dp_add_term!(slack, stage.tindex, t.Node, t.Time, t.CU, n -> nodezone[n], "DayAhead_NodalMarketBalance CU")
        end
    else
        _dp_add!(stage, gen.index, gen.Time, gen.GEN_REDISP, plant, 1.0, "Redispatch_REDISP GEN_REDISP")
        _dp_add!(stage, gen.index, gen.Time, gen.CHARGE_REDISP, plant, -1.0, "Redispatch_REDISP CHARGE_REDISP")
        :CU_REDISP in propertynames(gen) && _dp_add!(stage, gen.index, gen.Time, gen.CU_REDISP,
            s -> (plant(s)[1], si["CU"]), 1.0, "Redispatch_REDISP CU_REDISP")
        t = tables["Redispatch_NETINPUT.arrow"]
        has("Redispatch_NETINPUT.arrow") && _dp_add!(stage, t.index, t.Time, t.NETINPUT,
            _dp_region_locator(nodezone, si["Net injection"], "node", "Redispatch_NETINPUT"), 1.0, "Redispatch_NETINPUT")
        t = tables["Redispatch_NodalMarketRedispBalance.arrow"]
        if t !== nothing
            :LL in propertynames(t) && _dp_add!(stage, t.Node, t.Time, t.LL, _dp_region_locator(nodezone, si["LL"], "node", "Redispatch_NodalMarketRedispBalance"), 1.0, "Redispatch_NodalMarketRedispBalance LL")
            :CU in propertynames(t) && _dp_add_term!(slack, stage.tindex, t.Node, t.Time, t.CU, n -> nodezone[n], "Redispatch_NodalMarketRedispBalance CU")
        end
    end
    price = nothing
    t = get(tables, "DayAhead_ZonalMarketBalance.arrow", nothing)
    if t !== nothing && :MarketBalance in propertynames(t) && nrow(t) > 0
        _dp_check_values(t.MarketBalance, "DayAhead_ZonalMarketBalance MarketBalance")
        price = fill(NaN, nz, nt)
        for k in eachindex(t.Zone, t.Time, t.MarketBalance)
            price[zi[String(t.Zone[k])], stage.tindex[Int(t.Time[k])]] = t.MarketBalance[k]
        end
    end
    sources = sort!([file for (file, t) in tables if t !== nothing])
    (; id, label, times, names, pos=stage.pos, neg=stage.neg, slack, price, plants=length(plants), sources)
end

"Zonal load from `params.nodal_load`, summed over each zone's nodes, as POMATWO's zonal balance."
function _dp_load(p, zones, times)
    _, nodezone = _dp_zone_map(p, zones)
    load = zeros(length(zones), length(times))
    for (n, profile) in p.nodal_load
        z = get(nodezone, String(n), 0)
        z == 0 && continue
        for (j, t) in enumerate(times)
            v = try
                profile[t]
            catch e
                e isa BoundsError || rethrow()
                error("params.jld2 nodal_load of $n has no value for model timestep $t")
            end
            v isa Real && isfinite(v) || error("Non-finite nodal_load of $n at model timestep $t")
            load[z, j] += v
        end
    end
    load
end

"""
    plot_dispatch(results_dir; output_path, timesteps=nothing, start, stop,
        scenarios=nothing, scenario_labels=Dict(), colors=Dict(), initial_zone=nothing,
        interval_hours=1.0, verbose=true)

Build an offline interactive dispatch plot from saved POMATWO results: the
counterpart of POMATWO's `plot_DA_w_Redisp_interactive`. Per scenario and zone it
stacks dispatch per plant type after redispatch (top) and in the day-ahead market
(below), with the zonal load from `params.jld2` and the zonal day-ahead price in a
separate panel underneath. Stacks follow POMATWO's plotting extension: supply up,
storage charging and exports down, lost load and net imports (`exchange` or the
nodal `Net injection`) as their own bands, and plant curtailment (`CU`) as a pale cap
on top that is not part of the balance.

Sources per scenario folder and its direct subfolders: `DayAhead_GEN` (required for
the day-ahead panel; `CU` optional), `DayAhead_CHARGE`, `DayAhead_EXCHANGE`,
`DayAhead_ZonalMarketBalance` (`LL`, prices); for a nodal day-ahead `DayAhead_NETINPUT`
and `DayAhead_NodalMarketBalance`. Redispatch panel: `Redispatch_REDISP` (required;
`GEN_REDISP`, `CHARGE_REDISP`, optional `CU_REDISP`), `Redispatch_NETINPUT` and
`Redispatch_NodalMarketRedispBalance`. Plants are placed by `plant2zone` and grouped
by `plant_type`; nodes by `nodes_in_zone`/`node2zone`.

Series colours: `colors` (series name => colour) first, then `params.colors`, then
`params.plant_type2color`, otherwise the WIP model colour template (see
[`WIP_PALETTE`](@ref)) matched to the plant-type name. Each stage's stack is checked
against the load; the largest deviation is reported in the verification table and
the plot, not raised as an error, since unsaved balance terms (prosumer demand,
custom model components) are legitimate.

`interval_hours=1.0` is the duration of one saved timestep, used for the energy
table. Returns `(html, manifest, verification)`. Only the HTML is needed to view.
"""
function plot_dispatch(results_dir::AbstractString;
        output_path=joinpath(results_dir, "analysis", "dispatch.html"),
        start::Integer=typemin(Int), stop::Integer=typemax(Int), timesteps=nothing,
        scenarios=nothing, scenario_labels=Dict{String,String}(), colors=Dict{String,String}(),
        initial_zone=nothing, interval_hours::Real=1.0, verbose::Bool=true)
    start <= stop || throw(ArgumentError("start must be <= stop"))
    isfinite(interval_hours) && interval_hours > 0 || throw(ArgumentError("interval_hours must be finite and positive"))
    wanted = timesteps === nothing ? nothing : Set(Int.(collect(timesteps)))
    wanted !== nothing && isempty(wanted) && throw(ArgumentError("timesteps is empty"))
    window = (; start, stop, wanted)
    root = abspath(results_dir); isdir(root) || throw(ArgumentError("Results folder does not exist: $root"))
    target = abspath(output_path); endswith(lowercase(target), ".html") || throw(ArgumentError("Output must end in .html"))
    scenario_list = Any[]; skipped = NamedTuple[]; checks = NamedTuple[]; packets = Vector{Float64}[]
    paramcolors = Dict{String,String}(); typecolors = Dict{String,String}()
    timeset = Set{Int}()
    for dir in scenario_dirs(root, scenarios)
        isfile(joinpath(dir, "params.jld2")) || continue
        id = basename(normpath(dir)); verbose && (println("Reading dispatch: ", id); flush(stdout))
        parts = _dp_parts(dir)
        if !any(f -> any(p -> isfile(joinpath(p, f)), parts), ("DayAhead_GEN.arrow", "Redispatch_REDISP.arrow"))
            push!(skipped, (; scenario=id, reason="No DayAhead_GEN.arrow or Redispatch_REDISP.arrow")); continue
        end
        p = load_params(dir)
        zones = sort!(String.(collect(p.sets.Z)); by=_dp_sortkey)
        isempty(zones) && error("$id: params.jld2 has no zones")
        for (k, v) in p.colors; get!(paramcolors, String(k), String(v)); end
        for (k, v) in p.plant_type2color; get!(typecolors, String(k), String(v)); end
        stages = filter(!isnothing, [_dp_stage(parts, sid, label, p, zones, window) for (sid, label) in _DP_STAGES])
        if isempty(stages)
            push!(skipped, (; scenario=id, reason="No generation records in the requested timesteps")); continue
        end
        times = sort!(unique(reduce(vcat, [s.times for s in stages])))
        load = _dp_load(p, zones, times)
        tpos = Dict(t => i for (i, t) in enumerate(times))
        packet = Float64[]
        stagemeta = map(stages) do s
            columns = Any[]; residual = zeros(length(zones))
            lj = [tpos[t] for t in s.times]
            cu = findfirst(==("CU"), s.names)
            for z in eachindex(zones)
                balance = vec(sum(s.pos[z, [i for i in eachindex(s.names) if i != cu], :]; dims=1) .+
                    sum(s.neg[z, [i for i in eachindex(s.names) if i != cu], :]; dims=1)) .- s.slack[z, :] .- load[z, lj]
                residual[z] = maximum(abs, balance; init=0.0)
                for (k, name) in enumerate(s.names), (side, m) in ((1, s.pos), (-1, s.neg))
                    column = m[z, k, :]
                    any(v -> abs(v) > _DP_TOL, column) || continue
                    push!(columns, (; zone=z - 1, series=name, side, offset=length(packet)))
                    append!(packet, column)
                end
            end
            worst = argmax(residual)
            push!(checks, (; scenario=id, stage=s.id, first_time=first(s.times), last_time=last(s.times),
                timesteps=length(s.times), zones=length(zones), plants=s.plants, drawn_columns=length(columns),
                max_balance_residual_MW=residual[worst], worst_zone=zones[worst], sources=join(s.sources, ";")))
            (; id=s.id, label=s.label, times=s.times, columns, residual, sources=s.sources)
        end
        loadoffset = length(packet); append!(packet, vec(permutedims(load)))
        pricestage = findfirst(s -> s.price !== nothing, stages)
        price = if pricestage === nothing
            nothing
        else
            s = stages[pricestage]; offset = length(packet); append!(packet, vec(permutedims(s.price)))
            (; times=s.times, offset)
        end
        union!(timeset, times)
        push!(packets, packet)
        push!(scenario_list, (; id, label=String(get(scenario_labels, id, replace(id, "_" => " "))), times, zones,
            stages=stagemeta, load=(; offset=loadoffset), price, block="dispatch-block-$(length(packets))",
            peak=maximum(abs, packet[1:loadoffset+length(load)]; init=0.0)))
        verbose && (println("Read ", length(times), " timesteps; ", length(zones), " zones; stages: ",
            join((s.id for s in stages), ", ")); flush(stdout))
    end
    isempty(scenario_list) && error("No saved day-ahead generation or redispatch results in $root")
    wanted === nothing || issubset(wanted, timeset) ||
        error("Requested timesteps absent from saved dispatch results: $(sort!(collect(setdiff(wanted, timeset))))")
    names = Set{String}()
    for s in scenario_list, st in s.stages, c in st.columns; push!(names, c.series); end
    ordered = sort!(filter(n -> !haskey(_DP_SPECIAL, n), collect(names)); by=_dp_sortkey)
    append!(ordered, filter(in(names), ["exchange", "Net injection", "LL", "CU"]))
    palette = _dp_series_colors(ordered, Dict{String,String}(String(k) => String(v) for (k, v) in colors), paramcolors, typecolors)
    series = [(; id=n, label=haskey(_DP_SPECIAL, n) ? _DP_SPECIAL[n][1] : n, palette[n]..., cap=n == "CU") for n in ordered]
    sindex = Dict(n => i - 1 for (i, n) in enumerate(ordered))
    scenario_data = map(scenario_list) do s
        stages = [merge(st, (; columns=[(c.zone, sindex[c.series], c.side, c.offset) for c in st.columns])) for st in s.stages]
        merge(s, (; stages))
    end
    zone0 = initial_zone === nothing ? first(first(scenario_list).zones) : String(initial_zone)
    any(s -> zone0 in s.zones, scenario_list) || throw(ArgumentError("initial_zone $zone0 is not a zone of these results"))
    peak = maximum(s.peak for s in scenario_list)
    data = (; schemaVersion=1, plotType="zonal-dispatch", sourceRoot=basename(root),
        times=sort!(collect(timeset)), initialZone=zone0,
        initialScenario=findfirst(s -> zone0 in s.zones, scenario_list) - 1,
        initialUnit=peak >= 10_000 ? "GW" : "MW", intervalHours=Float64(interval_hours),
        series, scenarios=scenario_data, skipped, priceUnit="EUR/MWh",
        loadSource="params.jld2 nodal_load summed over the zone's nodes",
        priceSource="DayAhead_ZonalMarketBalance.arrow: MarketBalance",
        colorSource="colors keyword, params.colors, params.plant_type2color, else WIP model colour template")
    blocks = ["<script type=\"application/octet-stream\" id=\"dispatch-block-$i\">" *
        base64encode(transcode(CodecZlib.GzipCompressor, collect(reinterpret(UInt8, htol.(packet))))) * "</script>"
        for (i, packet) in enumerate(packets)]
    html = _dp_render(data, blocks)
    mkpath(dirname(target))
    # Publish only after every table has been read and checked.
    stage, io = mktemp(dirname(target))
    try
        write(io, html); close(io); mv(stage, target; force=true)
    finally
        isopen(io) && close(io); isfile(stage) && rm(stage)
    end
    stem = splitext(target)[1]
    write(stem * ".manifest.json", _dp_json(data))
    CSV.write(stem * ".verification.csv", DataFrame(checks))
    (; html=target, manifest=stem * ".manifest.json", verification=stem * ".verification.csv")
end

function _dp_render(data, blocks)
    assets = joinpath(@__DIR__, "assets"); vendor = joinpath(SHARED_ASSETS, "vendor")
    pdf = IOBuffer()
    fonts = (; regular=base64encode(read(joinpath(vendor, "DejaVuSans.ttf"))), bold=base64encode(read(joinpath(vendor, "DejaVuSans-Bold.ttf"))))
    write(pdf, "<script id=\"map-fonts\" type=\"application/json\">", _dp_json(fonts), "</script>\n")
    for file in ["jspdf.umd.min.js", "svg2pdf.umd.min.js"]
        js = replace(read(joinpath(vendor, file), String), r"(?m)^//# sourceMappingURL=.*$" => "")
        write(pdf, "<script>", replace(js, "</script" => "<\\/script"), "</script>\n")
    end
    for file in ["LICENSE.jspdf", "LICENSE.svg2pdf", "LICENSE_DEJAVU"]
        write(pdf, "<script type=\"text/plain\">", replace(read(joinpath(vendor, file), String), "</" => "<\\/"), "</script>\n")
    end
    template = read(joinpath(assets, "dispatch_plot.html"), String)
    replace(template, "__PLOT_DATA__" => _dp_json(data), "__PLOT_BLOCKS__" => join(blocks, "\n"),
        "__PDF_LIBRARIES__" => String(take!(pdf)), "__PLOT_JS__" => read(joinpath(assets, "dispatch_plot.js"), String))
end
