# Example: run from your own analysis environment (see README), not from POMATWO's project.
# That environment must contain POMATWO and POMATWOInteractivePlots (README, "Installation").
using POMATWOInteractivePlots
using POMATWO: FlatGSK

# Replace these paths with your saved results and desired output folder.
results_dir = "C:/path/to/saved_results"
output_dir = "example_output"

lineflow = run_lineflow_map(results_dir;
    output_path=joinpath(output_dir, "lineflows.html"))
ram_price = run_ram_price_map(results_dir;
    output_path=joinpath(output_dir, "ram_prices.html"))
dispatch = run_dispatch_plot(results_dir;
    output_path=joinpath(output_dir, "dispatch.html"))
f0 = run_f0_map(results_dir;
    market_gsk=FlatGSK(), # Must match the market GSK used for these results.
    output_path=joinpath(output_dir, "f0_shifts.html"))

# Alternatively, generate all supported maps and a scenario/plot selector page.
all_maps = run_interactive_plots(results_dir; output_dir, market_gsk=FlatGSK(), )
println("Open: ", all_maps.index)
