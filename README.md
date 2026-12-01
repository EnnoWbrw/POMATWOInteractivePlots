# POMATWOInteractivePlots.jl

Offline interactive maps of saved [POMATWO](https://github.com/EnnoWbrw/POMATWO)
results:

- **Line flows** per market state, with utilization, threshold hours, nodal
  PTDF contributions, net nodal redispatch and scenario comparisons.
- **Directional RAM and zonal day-ahead prices**, with binding filters and
  scenario comparisons.
- **F0 shifts** of the reference day, decomposed into shift components.
- **Market versus shifted reference**: nodal injection and flow differences.
- **Dispatch** per zone: stacked generation per plant type after redispatch and in
  the day-ahead market, with zonal load and day-ahead prices (the offline
  counterpart of POMATWO's `plot_DA_w_Redisp_interactive`).

Each map and plot is a single self-contained HTML file. It embeds its data, base map,
fonts and SVG/PNG/PDF export libraries, and opens directly in a browser
without a server or internet connection.

This is a separate package that is used *alongside* POMATWO. It reads the
result folders POMATWO writes and uses POMATWO's types and GSK functions to
recompute and check F0. It never modifies POMATWO, its project files or the
saved results, and it never solves a model.

## Requirements

| What | Version | How it gets installed |
|---|---|---|
| Julia | 1.12 or later | [juliaup](https://github.com/JuliaLang/juliaup) or julialang.org |
| POMATWO | 1.x | Not in the General registry: install from a local checkout or its git repository (see below) |
| Arrow, CSV, CodecZlib, DataFrames, JLD2, JSON3 | see `[compat]` in `Project.toml` | Automatically, from the General registry |
| Base64, LinearAlgebra, Statistics | Julia standard library | Shipped with Julia |
| Browser for viewing | Chrome/Edge 80+, Firefox 113+, Safari 16.4+ | Needs gzip `DecompressionStream` support |

No Python, Node.js or internet access is needed to build or view maps. The
JavaScript libraries used for PDF export (jsPDF, svg2pdf.js) and the DejaVu
fonts are bundled in `src/assets/vendor/`. That folder's README lists their
versions and licences.

## Installation

Install both packages into **your own analysis environment**: a separate
folder for your scripts, or your default `@v1.12` environment.

> **Do not install this package into POMATWO's own project.** If POMATWO's
> folder is the active project (for example after `julia --project=.` in the
> POMATWO checkout, or with VS Code's Julia environment set to it),
> `Pkg.develop`/`Pkg.add` writes `POMATWOInteractivePlots` into **POMATWO's
> `Project.toml`**. That also creates a circular dependency, since this package
> depends on POMATWO. Check the active environment with `]status` first.

```julia
using Pkg
Pkg.activate("C:/path/to/my_analysis")   # your folder; created if missing

# POMATWO: a local checkout ...
Pkg.develop(path="C:/path/to/POMATWO")
# ... or, if you have access to the repository:
# Pkg.add(url="https://github.com/EnnoWbrw/POMATWO.git")

Pkg.develop(path="C:/path/to/POMATWOInteractivePlots")
Pkg.instantiate()   # Installs Arrow, CSV, DataFrames, JLD2, ... and precompiles.
```

Afterwards, run your scripts with this environment active, e.g.
`julia --project="C:/path/to/my_analysis" my_script.jl`. Skip the POMATWO step
if the environment already contains POMATWO.

If POMATWO's `Project.toml` already lists `POMATWOInteractivePlots`, remove the
entry by running `Pkg.activate("C:/path/to/POMATWO"); Pkg.rm("POMATWOInteractivePlots")`
or `git checkout -- Project.toml` in the POMATWO checkout.

## Usage

```julia
using POMATWOInteractivePlots
using POMATWO: FlatGSK

results_dir = "C:/path/to/saved_results"

lineflow  = run_lineflow_map(results_dir; output_path="lineflows.html")
ram_price = run_ram_price_map(results_dir; output_path="ram_prices.html")
dispatch  = run_dispatch_plot(results_dir; output_path="dispatch.html")
f0 = run_f0_map(results_dir;
    market_gsk=FlatGSK(), # Must match the market GSK used in this model run.
    output_path="f0_shifts.html")

println(f0.html)
```

`results_dir` is either one scenario folder containing `params.jld2`, or a
parent folder of such scenario folders. Each runner forwards all keywords to
its builder (`plot_lineflow_map`, `plot_ram_price_map`, `plot_dispatch`,
`plot_shift_f0_map`).
Use `timesteps=[5, 17]` to embed selected model hours, or omit it to include all
saved times. Without `output_path`, maps go to `<results_dir>/analysis/`.

Each runner returns a named tuple with paths to the `html`, a `.manifest.json`
(coverage, geometry) and a `.verification.csv` (numerical checks). Only the HTML
is needed to view or share a map.

The F0 runner needs the actual **market GSK** of the run. It is not stored in the
results and can differ from the reference-day redistribution strategy. Pass one
strategy, or a dictionary from scenario folder names to strategies. The
reconstructed F0 is checked against the saved RAM F0, so a wrong strategy fails
with an error instead of producing a wrong map.

### All maps with a start page

```julia
run = run_interactive_plots(results_dir;
    output_dir="interactive_plots",
    market_gsk=FlatGSK(),     # Omit to skip the F0 map.
    timesteps=nothing,        # All saved times.
    separate_scenarios=false) # Default: one set of maps per network.
println(run.index)            # index.html with scenario and plot selectors
run.results                   # Per scenario group: created maps and skipped reasons
```

With `separate_scenarios=false` (default), scenarios are grouped by network:
scenarios with identical nodes, zones, coordinates, AC/DC topology and PTDF share
one set of maps, so the line-flow and RAM viewers can compare them. Scenarios on
another network (e.g. a different model year) get their own set in a subfolder
named after the group's scenarios; when all scenarios share one network, the maps
go directly to `output_dir`. With `separate_scenarios=true`, each scenario gets
its own maps. `run.results` is keyed by the comma-separated scenario names of
each group. `plots=(:lineflow, :ram_price, :dispatch, :shift_f0)` is the default;
add `:pattern_error` for the market-versus-reference map. On the start page,
**Plot** switches between them, e.g. from the RAM map to the dispatch plot of the
same scenario. `dispatch_colors=Dict("Wind" => "#518696")` overrides series
colours of the dispatch plot. Plots whose inputs are
missing are listed in `skipped`. Invalid or inconsistent data raise an error, and
a run that creates no plot at all also raises an error. To share the start page,
include the scenario subfolders next to `index.html`.

See [examples/interactive_maps.jl](examples/interactive_maps.jl) for a script.

## Saved inputs

| Runner | Builder | Required saved tables |
|---|---|---|
| `run_lineflow_map` | `plot_lineflow_map` | Matching `<state>_NETINPUT` and `<state>_LINEFLOW`; optional `<state>_DCLINEFLOW` and `Redispatch_REDISP` |
| `run_ram_price_map` | `plot_ram_price_map` | `DayAhead_RAM`, `DayAhead_ZonalMarketBalance`; optional `binding_ram.csv` |
| `run_dispatch_plot` | `plot_dispatch` | `DayAhead_GEN` and/or `Redispatch_REDISP`; optional `DayAhead_CHARGE`, `DayAhead_EXCHANGE`, `DayAhead_ZonalMarketBalance`, `Redispatch_NETINPUT`, `Redispatch_NodalMarketRedispBalance` |
| `run_f0_map` | `plot_shift_f0_map` | `REFDAY_NETINPUT`, `REFDAY_SHIFT`, `REFDAY_LINEFLOW`, `DayAhead_RAM`, `DayAhead_BIL_EXCHANGE` |
| — | `plot_pattern_error_map` | `REFDAY_NETINPUT`/`REFDAY_LINEFLOW` plus the same tables of `DayAhead` and/or `Redispatch` |

Tables are POMATWO's `.arrow` files, directly in a scenario folder or in its
immediate subfolders. Topology, coordinates, zones and PTDFs come from each
scenario's `params.jld2`. Both POMATWO layouts are supported: a PTDF stored inside
`params.jld2`, or (newer POMATWO) a separate `params_ptdf.jld2`. Scenario, line,
zone and country names are discovered from the files, and times are POMATWO model
indices. Every builder checks identities such as PTDF × injection = saved line
flow and the RAM formulas before writing anything. If a check fails, an existing
HTML file is left unchanged.

Details on controls, formulas, input schemas and validation:

- [Line-flow map](src/lineflow_map/README.md)
- [RAM / price map](src/ram_price_map/README.md)
- [F0 shift map](src/shift_f0_map/README.md)
- [Market-versus-reference map](src/pattern_error_map/README.md)
- [Dispatch plot](src/dispatch_plot/README.md)

Other exported functions: `plot_interactive_results` (the same maps as
`run_interactive_plots`, without a start page), `WIP_PALETTE` (the fallback
colour template of the dispatch plot), `discover_lineflow_states`,
`discover_shift_scenarios`, `build_shift_f0_map` (alias of `plot_shift_f0_map`),
and `refresh_lineflow_map`, `refresh_shift_f0_map`, `refresh_pattern_error_map`.
Every builder, `plot_interactive_results` and the scenario discovery functions
accept `scenarios=[...]` to restrict a parent results folder to these scenario
folder names. They and `run_interactive_plots` also accept `line_width` (default `1.0`,
range 0.25–2.5): the starting value of each map's line-width slider, as a
multiple of the automatic width. Lines get thinner automatically in dense
networks and when zoomed out.
The refresh functions update an existing map's HTML/JS template while keeping
its embedded data.

## Repository layout

```text
Project.toml                   package metadata, dependencies, compat bounds
src/POMATWOInteractivePlots.jl entry point and exports
src/runners.jl                 run_* functions and the start page
src/result_io.jl               reading Arrow tables and params.jld2
src/assets/                    shared base map, export libraries, fonts, licences
src/lineflow_map/              line-flow map (Julia + HTML/JS template)
src/ram_price_map/             RAM / price map
src/shift_f0_map/              F0 shift map
src/pattern_error_map/         market-versus-reference map
src/dispatch_plot/             dispatch plot and WIP colour template
test/                          synthetic test suite
examples/interactive_maps.jl   example script
```

## Development and tests

To run the tests from your analysis environment:

```julia
using Pkg
Pkg.test("POMATWOInteractivePlots")
```

To work on the package itself, start `julia --project=.` in this repository and
run:

```julia
using Pkg
Pkg.develop(path="C:/path/to/POMATWO")   # once; records the path in Manifest.toml
Pkg.test()
```

This writes a `Manifest.toml` into this repository (ignored by git) and leaves
POMATWO unchanged.

The tests build synthetic networks with arbitrary IDs in temporary folders. They
cover data identities, invalid input, both PTDF layouts, differing topologies,
the exported runners and preservation of existing output after failed validation.
