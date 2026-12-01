"""
    run_f0_map(results_dir; market_gsk, kwargs...)

Generate the interactive F0 shift map from saved reference-day results. Pass the
market GSK used by the model. Other keywords and the returned artifact paths are
the same as [`plot_shift_f0_map`](@ref), including `output_path` and `timesteps`.
"""
run_f0_map(results_dir::AbstractString; market_gsk, kwargs...) =
    plot_shift_f0_map(results_dir; market_gsk, kwargs...)

"""
    run_lineflow_map(results_dir; kwargs...)

Generate the interactive line-flow map. Accepts all [`plot_lineflow_map`](@ref)
keywords and returns its HTML, manifest, verification paths and coverage.
"""
run_lineflow_map(results_dir::AbstractString; kwargs...) =
    plot_lineflow_map(results_dir; kwargs...)

"""
    run_ram_price_map(results_dir; kwargs...)

Generate the interactive directional RAM and zonal-price map. Accepts all
[`plot_ram_price_map`](@ref) keywords and returns its artifact paths and coverage.
"""
run_ram_price_map(results_dir::AbstractString; kwargs...) =
    plot_ram_price_map(results_dir; kwargs...)

"""
    run_dispatch_plot(results_dir; kwargs...)

Generate the interactive dispatch plot: per zone, dispatch stacks after redispatch
and in the day-ahead market, zonal load and day-ahead prices. Accepts all
[`plot_dispatch`](@ref) keywords and returns its artifact paths.
"""
run_dispatch_plot(results_dir::AbstractString; kwargs...) =
    plot_dispatch(results_dir; kwargs...)

"""
    run_interactive_plots(results_dir; output_dir, separate_scenarios=false,
        plots=(:lineflow, :ram_price, :dispatch, :shift_f0), kwargs...)

Generate the requested maps and an `index.html` with scenario/plot selectors.
By default (`separate_scenarios=false`) scenarios are grouped by network: all
scenarios with identical nodes, zones, coordinates, AC/DC topology and PTDF share
one set of maps, so their viewers can compare them. Scenarios on a different
network (for example, another model year) get their own set. When all scenarios
share one network, the maps are written directly to `output_dir`; otherwise each
group gets a subfolder. Set `separate_scenarios=true` for one set of maps per
scenario.

Remaining keywords are forwarded to [`plot_interactive_results`](@ref), including
`timesteps`, `market_gsk`, `binding_data`, `interval_hours`, `dispatch_colors` and
`verbose`.
Unavailable plots are recorded in each scenario's `skipped` dictionary. A run
with no supported plots raises an error. Saved results are read only.

Returns `(index, results, catalog)`: the absolute index path, a dictionary of
`(created, skipped)` results per scenario group (keyed by the comma-separated
scenario names, or the folder name for one shared group), and the index's entries.
All paths default to `<results_dir>/analysis/interactive_maps`; no working
directory, project activation, model solve or browser launch is required.
"""
function run_interactive_plots(results_dir::AbstractString;
        output_dir::AbstractString=joinpath(results_dir, "analysis", "interactive_maps"),
        separate_scenarios::Bool=false,
        plots=(:lineflow, :ram_price, :dispatch, :shift_f0), verbose::Bool=true, kwargs...)
    root = abspath(results_dir)
    isdir(root) || throw(ArgumentError("Results directory does not exist: $root"))
    destination = abspath(output_dir)
    single_scenario = isfile(joinpath(root, "params.jld2"))
    dirs = single_scenario ? [root] :
        sort!(filter(d -> isdir(d) && isfile(joinpath(d, "params.jld2")), readdir(root; join=true)))
    isempty(dirs) && throw(ArgumentError("No scenario folders with params.jld2 in $root"))
    shared = (; id=basename(normpath(root)), root, scenarios=nothing, output=destination)
    groups = if single_scenario
        [shared]
    elseif separate_scenarios
        [_scenario_group(root, [d], destination) for d in dirs]
    else
        members = _network_groups(dirs, verbose)
        length(members) == 1 ? [shared] : [_scenario_group(root, m, destination) for m in members]
    end

    results = Dict{String,Any}()
    catalog = NamedTuple[]
    titles = (:lineflow => "Line flows", :ram_price => "RAM & zonal prices", :dispatch => "Dispatch",
        :shift_f0 => "F0 shifts", :pattern_error => "Market versus reference")
    for group in groups
        id = group.id
        verbose && println("\nScenario: ", id)
        result = plot_interactive_results(group.root; output_dir=group.output, plots, verbose,
            scenarios=group.scenarios, kwargs...)
        results[id] = result
        entries = [(; id=String(kind), label,
            path=replace(relpath(result.created[kind].html, destination), '\\' => '/'))
            for (kind, label) in titles if haskey(result.created, kind)]
        isempty(entries) || push!(catalog, (; id, plots=entries))
    end
    isempty(catalog) && error("No supported plots were created: $(Dict(id => r.skipped for (id, r) in results))")
    index = _write_plot_index(destination, catalog)
    verbose && println("\nOpen: ", index)
    (; index, results, catalog)
end

# A one-scenario group is built from its own folder, as with separate scenarios;
# a larger group from the parent folder, restricted to its members.
function _scenario_group(root, members, destination)
    ids = [basename(normpath(d)) for d in members]
    length(ids) == 1 && return (; id=only(ids), root=only(members), scenarios=nothing,
        output=joinpath(destination, only(ids)))
    joined = join(ids, "+")
    folder = length(joined) <= 60 ? joined : string(first(ids), "+", length(ids) - 1, "_more")
    return (; id=join(ids, ", "), root, scenarios=ids, output=joinpath(destination, folder))
end

# Network identity used for grouping: everything a combined map requires to match.
function _network_signature(dir)
    p = ResultIO.load_params(dir)
    nodes = sort!(String.(collect(p.sets.N)))
    lines = sort!(String.(collect(p.sets.L)))
    zone = Dict(String(n) => String(z) for (z, ns) in p.nodes_in_zone for n in ns)
    (; nodes=[(n, get(zone, n, ""), Tuple(get(p.node_coords, n, ()))) for n in nodes],
        lines=[(l, get(p.line_start, l, ""), get(p.line_end, l, "")) for l in lines],
        dc=[(l, get(p.dc_start, l, ""), get(p.dc_end, l, "")) for l in sort!(String.(collect(p.sets.DC)))],
        ptdf=hash([get(p.ptdf, (l, n), NaN) for l in lines, n in nodes]))
end

"Scenario folders grouped by identical network, in folder-name order."
function _network_groups(dirs, verbose)
    signatures = Any[]
    groups = Vector{String}[]
    for dir in dirs
        verbose && (println("Reading network of ", basename(normpath(dir))); flush(stdout))
        signature = _network_signature(dir)
        k = findfirst(s -> isequal(s, signature), signatures)
        if k === nothing
            push!(signatures, signature)
            push!(groups, [dir])
        else
            push!(groups[k], dir)
        end
    end
    groups
end

function _write_plot_index(output_dir,catalog)
    payload=replace(JSON3.write(catalog),"<"=>"\\u003c","&"=>"\\u0026")
    target=joinpath(output_dir,"index.html")
    html="""
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>POMATWO interactive results</title>
    <style>
      *{box-sizing:border-box}body{margin:0;background:#f4f7fb;color:#23364b;font:15px system-ui,sans-serif;height:100vh;display:flex;flex-direction:column;overflow:hidden}
      header{padding:12px 20px;display:flex;align-items:center;gap:16px;flex-wrap:wrap;border-bottom:2px solid #a5bdd6;flex-shrink:0;background:white}
      h1{font-size:18px;margin:0 12px 0 0}label{display:flex;align-items:center;gap:8px}
      select,a{font:inherit}select{padding:7px;border:1px solid #b5c5d8;border-radius:5px;background:white;color:inherit}
      .year-control{padding:7px 12px;border:1px solid #91afd1;border-radius:6px;background:#e8f0fc;font-weight:650}.year-control select{min-width:105px;font-weight:650}
      a{color:#215778}p{font-size:12px;margin:0;color:#526a81}iframe{display:block;width:100%;flex:1;min-height:0;border:0}
    </style></head><body>
    <header><h1>Interactive results</h1>
      <label class="year-control">Year / Scenario <select id="scenario" aria-label="Year / Scenario"></select></label>
      <label>Plot <select id="plot-kind"></select></label>
      <a id="open-plot" target="_blank" rel="noopener">Open plot separately</a>
      <p>Scenarios sharing one network are compared inside each plot; each entry uses its own network. Individual plot HTML files can be shared separately.</p>
    </header>
    <iframe id="plot-frame" title="Interactive result plot"></iframe>
    <script id="plot-index" type="application/json">$(payload)</script>
    <script>
    (()=>{
      const catalog=JSON.parse(document.getElementById('plot-index').textContent);
      const scenario=document.getElementById('scenario'),kind=document.getElementById('plot-kind');
      const frame=document.getElementById('plot-frame'),link=document.getElementById('open-plot');
      function showPlot(){
        const s=catalog[Number(scenario.value)],p=s.plots.find(p=>p.id===kind.value);
        const url=p.path.split('/').map(encodeURIComponent).join('/');
        frame.src=url;frame.title=s.id+' — '+p.label;link.href=url;
      }
      function showScenario(){
        const previous=kind.value,s=catalog[Number(scenario.value)];kind.replaceChildren();
        for(const p of s.plots)kind.add(new Option(p.label,p.id));
        if(s.plots.some(p=>p.id===previous))kind.value=previous;
        showPlot();
      }
      catalog.forEach((s,i)=>scenario.add(new Option(s.id,String(i))));
      scenario.addEventListener('change',showScenario);kind.addEventListener('change',showPlot);
      showScenario();
    })();
    </script></body></html>
    """
    mkpath(output_dir)
    open(target,"w") do io;write(io,html);end
    target
end

