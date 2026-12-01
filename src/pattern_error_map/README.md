# Selectable market and shifted-reference map

Use the package API below, or request `plots=(:pattern_error,)` from
`run_interactive_plots`. These functions read saved results without solving a model.
The offline HTML includes its data, geography, fonts and SVG/PNG/PDF export
libraries. Open the HTML directly in a browser; no server is needed.

```julia
using POMATWOInteractivePlots
map = plot_pattern_error_map(results_dir;
    output_path = joinpath(output_dir, "pattern_error_map.html"),
    timesteps = nothing, # all saved hours, or e.g. [120, 240]
    initial_market_state = "Redispatch", # or "DayAhead"
)
```

`initial_scenario` (a scenario folder name), `initial_timestep`, `initial_line`,
`scenario_labels`, `atol=1e-6`, `chunk_size=64` and `verbose=true` are optional.

The **Market state** selector chooses DayAhead or Redispatch from the selected
scenario. It changes both the nodal injections and line flows used in the map.
The shifted reference day remains fixed for that scenario and delivery hour.
No ReferenceDayBasecase source configuration is required.

## Quantities and interpretation

```text
D(t) = -scenario/REFDAY_NETINPUT.ACINJECTION at model hour t
M(t) = -scenario/<selected market>_NETINPUT.ACINJECTION at the same t
DeltaINJ = M(t) - D(t)
DeltaNP  = E DeltaINJ
DeltaF   = F(M) - F(D) = -H DeltaINJ
```

E sums nodes in each zone. H is the saved nodal PTDF acting on import-positive
ACINJECTION, so the generation-positive injection difference carries a minus
sign when projected to flows. NETINPUT is not used in place of ACINJECTION.
Both compared states come from the same scenario; the reference-day source run
and historical matching hour do not enter this comparison.

The plotted quantity is the **total nodal injection difference**. It can include
both a zonal net-position component and an intrazonal residual. It is not an
isolated D2CF pattern error epsilon_D or the projected residual
r = DeltaINJ - GLSK DeltaNP. No GLSK projection is performed. Differing zonal
net positions are therefore retained as ordinary comparison data, without
warnings or exclusion from summary totals.

AC-line colours are the difference of the two saved LINEFLOW vectors. Positive
flow follows the saved start-to-end orientation; a positive difference need not
increase absolute loading. Node mode switches between DeltaINJ and each node's
contribution -H[l,n] DeltaINJ[n] to the inspected line difference. Contributions
sum to that line's difference; individual allocations depend on the PTDF slack
convention. DC links show topology only. This is a comparison of saved AC
results, not a new dispatch or causal simulation.

The map includes scenario/time and market controls, line inspection, zoom/pan,
visibility, labels, a line-width slider (starting value: `line_width`, default `1.0`) and exports. Lines and node circles are
drawn thinner and smaller in dense networks and regain full size when zoomed in.
Common scales compare all available scenarios
and market states at the selected hour, so switching market states retains the
same colour scale. Unavailable market states are disabled. A timestep change
selects an available scenario/state if the previous combination is absent.
Scenarios with no shifted REFDAY results are omitted.

## Validation and files

The builder validates IDs, finite values, coverage, non-overlapping partitions,
both physical flow vectors and their difference reconstructed from injections
(default tolerance 1e-6 MW). Market and reference partitions need not share
names. Each included market must cover the reference's requested delivery hours.
An invalid input leaves the previous HTML intact.

- `.manifest.json`: geometry, scenarios, market states, times and chunks.
- `.verification.csv`: every scenario/market/hour's nodal magnitudes, maximum
  zonal difference and physical-flow reconstruction errors.
- `.summary.csv`: absolute sum and RMS over all included node/hour differences,
  separately for each scenario and market state.

Absolute sums count positive and negative deviations; signed sums can cancel.
MWh totals assume each saved observation represents one hour. Missing unrequested
hours are not interpolated. RMS pools all included node/hour observations.

Schema 4 stores injD, injM, flowD and flowM as Float64 arrays in lazy gzip chunks
for each scenario/market pair. `refresh_pattern_error_map(html_path)` refreshes
the template of a schema-4 map while retaining its data. Optional `market_states`
restricts available states; use a matching `initial_market_state` when
restricting that list.

`test/pattern_error_map.jl` covers distinct market outcomes, unrelated source
results, unequal NP, partial availability, delivery times, invalid inputs and
output preservation.
