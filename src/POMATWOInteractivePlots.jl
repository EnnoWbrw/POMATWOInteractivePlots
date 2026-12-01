module POMATWOInteractivePlots

using JSON3

include("result_io.jl")
include("lineflow_map/LineflowMaps.jl")
include("ram_price_map/RAMPriceMaps.jl")
include("shift_f0_map/ShiftF0Maps.jl")
include("pattern_error_map/PatternErrorMaps.jl")
include("dispatch_plot/DispatchPlots.jl")

using .LineflowMaps: plot_lineflow_map, discover_lineflow_states, refresh_lineflow_map
using .RAMPriceMaps: plot_ram_price_map
using .ShiftF0Maps: plot_shift_f0_map, build_shift_f0_map, discover_shift_scenarios, refresh_shift_f0_map
using .PatternErrorMaps: plot_pattern_error_map, refresh_pattern_error_map
using .DispatchPlots: plot_dispatch, WIP_PALETTE

export plot_lineflow_map, discover_lineflow_states, refresh_lineflow_map
export plot_ram_price_map
export plot_shift_f0_map, build_shift_f0_map, discover_shift_scenarios, refresh_shift_f0_map
export plot_pattern_error_map, refresh_pattern_error_map
export plot_dispatch, WIP_PALETTE
export plot_interactive_results
export run_f0_map, run_lineflow_map, run_ram_price_map, run_dispatch_plot, run_interactive_plots

"""
    plot_interactive_results(results_dir; output_dir, timesteps=nothing,
        market_gsk=nothing, plots=(:lineflow, :ram_price, :dispatch, :shift_f0, :pattern_error),
        scenarios=nothing)

Create the requested maps supported by saved POMATWO results. A result directory
may be one scenario or a parent containing scenarios. Discover topology, zones,
market states and model hours from the files. Unsupported plots are returned in
`skipped`. Malformed or numerically inconsistent data produce an error.
`scenarios` optionally restricts a parent folder to these scenario folder names;
all maps then contain only those scenarios.
`line_width=1.0` sets the starting line-width slider value of every map, as a
multiple of the automatic density-dependent width (0.25–2.5).
`:dispatch` is a time-series plot (dispatch stacks per zone and day-ahead prices,
see [`plot_dispatch`](@ref)); `dispatch_colors` passes its `colors` keyword.

Supply the market GSK used by the model for F0 reconstruction, e.g. `FlatGSK()`.
It is never inferred from a scenario's redistribution strategy. Outputs are
self-contained HTML files plus numerical verification tables. This function
does not solve a model or modify saved results.
"""
function plot_interactive_results(results_dir::AbstractString;
        output_dir=joinpath(results_dir,"analysis","interactive_maps"),
        timesteps=nothing, market_gsk=nothing, binding_data=:auto, interval_hours::Real=1.0, line_width::Real=1.0,
        dispatch_colors=Dict{String,String}(),
        plots=(:lineflow,:ram_price,:dispatch,:shift_f0,:pattern_error), scenarios=nothing, verbose=true)
    root=abspath(results_dir)
    isdir(root) || throw(ArgumentError("Results directory does not exist: $root"))
    requested=Symbol.(collect(plots))
    allowed=Set((:lineflow,:ram_price,:dispatch,:shift_f0,:pattern_error))
    all(in(allowed),requested) || throw(ArgumentError("Unknown plot; use $(collect(allowed))"))
    times=timesteps===nothing ? nothing : sort!(unique(Int.(collect(timesteps))))
    times!==nothing && isempty(times) && throw(ArgumentError("timesteps is empty"))
    dirs=filter(d->isfile(joinpath(d,"params.jld2")),ResultIO.scenario_dirs(root,scenarios))
    isempty(dirs) && throw(ArgumentError("No scenario with params.jld2 in $root"))
    files=Set{String}()
    for scenario in dirs, part in [scenario;filter(isdir,readdir(scenario;join=true))]
        union!(files,filter(f->endswith(f,".arrow"),readdir(part)))
    end
    hasref="REFDAY_NETINPUT.arrow" in files && "REFDAY_LINEFLOW.arrow" in files
    hasflow=any(f->endswith(f,"_NETINPUT.arrow") && replace(f,"_NETINPUT.arrow"=>"_LINEFLOW.arrow") in files,files)
    created=Dict{Symbol,Any}();skipped=Dict{Symbol,String}()
    for kind in requested
        output=joinpath(abspath(output_dir),kind==:dispatch ? "dispatch.html" : String(kind)*"_map.html")
        reason=if kind==:lineflow && !hasflow
            "No saved injection/line-flow pairs."
        elseif kind==:ram_price && !("DayAhead_RAM.arrow" in files && "DayAhead_ZonalMarketBalance.arrow" in files)
            "No saved day-ahead RAM and zonal prices."
        elseif kind==:dispatch && !("DayAhead_GEN.arrow" in files || "Redispatch_REDISP.arrow" in files)
            "No saved day-ahead generation or redispatch results."
        elseif kind in (:shift_f0,:pattern_error) && !hasref
            "No saved reference-day injections and flows."
        elseif kind==:shift_f0 && !("REFDAY_SHIFT.arrow" in files)
            "No saved reference-day shift components."
        elseif kind==:shift_f0 && market_gsk===nothing
            "Supply market_gsk matching the model's flow-based market configuration."
        else
            nothing
        end
        if reason!==nothing
            skipped[kind]=reason
            verbose && println("Skipped ",kind,": ",reason)
            continue
        end
        created[kind]=if kind==:lineflow
            plot_lineflow_map(root;output_path=output,timesteps=times,interval_hours,scenarios,line_width,verbose)
        elseif kind==:ram_price
            plot_ram_price_map(root;output_path=output,timesteps=times,binding_data,scenarios,line_width,verbose)
        elseif kind==:dispatch
            plot_dispatch(root;output_path=output,timesteps=times,interval_hours,scenarios,colors=dispatch_colors,verbose)
        elseif kind==:shift_f0
            plot_shift_f0_map(root;output_path=output,timesteps=times,market_gsk,scenarios,line_width,verbose)
        else
            plot_pattern_error_map(root;output_path=output,timesteps=times,scenarios,line_width,verbose)
        end
    end
    (;created,skipped)
end

include("runners.jl")

end
