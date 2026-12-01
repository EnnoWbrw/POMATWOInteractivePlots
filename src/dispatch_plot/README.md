# Dispatch plot

An offline counterpart of POMATWO's `plot_DA_w_Redisp_interactive`. For a selected
scenario and zone, it draws:

1. **After redispatch**: dispatch per plant type, stacked.
2. **Day-ahead**: the same stack for the day-ahead market.
3. **Day-ahead price**: the zonal price in its own panel. The original figure put
   the price on a second y-axis of each dispatch panel.

The zonal load is drawn as a dashed line in both dispatch panels. The viewer has
scenario and zone selectors, a time window (typed, shifted with
Previous/Next, or dragged across a panel), GW/MW units, and panel toggles. It also
has a crosshair tooltip, an energy table per series and stage, and SVG/PNG/PDF
export. Like the maps, the HTML is self-contained and opens without a server or
internet connection.

## Usage

```julia
using POMATWOInteractivePlots
plot = run_dispatch_plot(results_folder;
    output_path=joinpath(analysis_folder, "dispatch.html"))
```

`run_interactive_plots` includes the plot by default (`:dispatch`). On its start
page, the **Plot** selector switches between the dispatch plot and the maps.

| Keyword | Default / purpose |
|---|---|
| `timesteps` | `nothing`: every saved timestep; otherwise an iterable of model times |
| `start`, `stop` | Inclusive model-time window applied before `timesteps` |
| `scenarios` | `nothing`: all scenario folders; otherwise folder names to include |
| `scenario_labels` | Optional dictionary from folder names to display labels |
| `colors` | Series name => colour; overrides the colours in `params.jld2` (see below) |
| `initial_zone` | First zone of the first scenario |
| `interval_hours` | `1.0`: duration of one saved timestep, used for the energy table |
| `verbose` | `true`: print progress |

Returns `(html, manifest, verification)`. In `run_interactive_plots` and
`plot_interactive_results`, `dispatch_colors` passes `colors` through.

## Stacks and signs

The stack logic follows POMATWO's plotting extension. Each source table is summed
per zone, timestep and series first. That sum then goes up if it is positive and
down if it is negative. Generation and charging of one plant type therefore stay
separate bands, while the nodes of a zone net out before the split.

| Series | Day-ahead | After redispatch | Direction |
|---|---|---|---|
| Plant type | `GEN` of `DayAhead_GEN` | `GEN_REDISP` of `Redispatch_REDISP` | up |
| Plant type (charging) | `CHARGE` of `DayAhead_CHARGE` | `CHARGE_REDISP` | down |
| Net import (EXCHANGE) | `EXCHANGE` of `DayAhead_EXCHANGE` | — | import up, export down |
| Net import (NETINPUT) | nodal day-ahead only: `DayAhead_NETINPUT` | `NETINPUT` of `Redispatch_NETINPUT`, summed over the zone's nodes | import up, export down |
| Lost load | `LL` of `DayAhead_ZonalMarketBalance` (nodal day-ahead: `DayAhead_NodalMarketBalance`) | `LL` of `Redispatch_NodalMarketRedispBalance` | up |
| Curtailment | `CU` of `DayAhead_GEN` | `CU_REDISP` | pale cap on top |

Plants are placed in zones by `plant2zone` and grouped by `plant_type`. Nodes are
placed by `nodes_in_zone`, with `node2zone` as a fallback. The load is
`nodal_load` from `params.jld2`, summed over each zone's nodes. This is the load in
POMATWO's zonal balance. Prices are `MarketBalance` of
`DayAhead_ZonalMarketBalance` in EUR/MWh.

Curtailment is not a balance term, since `GEN` is already net of it. It is drawn as
a pale cap above the balance, and a thin line marks the top of the balance. Without
curtailment, the upper stack minus the lower stack equals the load.

Each step covers one saved model timestep. Timesteps without saved results stay
empty, for example hours that one stage did not save. Windows with more than 1,200
timesteps are drawn as means over equal bins of timesteps; the subtitle states the
bin width. Tooltips show the binned values. The energy table sums the exact saved
values over the window. Its Δ column (after redispatch minus day-ahead) appears
only when both stages have the same saved timesteps in the window.

## Colours

The first valid colour in this order is used for each series:

1. the `colors` keyword,
2. `params.colors` (the `color` column of the plant-type input file),
3. `params.plant_type2color`,
4. the WIP model colour template (`WIP_PALETTE`, "Design-Vorlage: WIP-Modell-Farben",
   version 02/07/2018).

For the template, plant-type names are matched to an energy carrier. Matching ignores
case, splits camel case (`WindOnshore`) and treats `_`, `-` and spaces alike. The
first matching rule wins:

| Carrier (template family) | Matched words |
|---|---|
| Hydrogen | hydrogen, h2, electroly…, fuel cell |
| Storages | pump…, phs, psp, batter…, storage, bess |
| Wind | offshore (4th shade), onshore (2nd shade), wind |
| Solar | solar, pv, photovolt…, csp |
| Geothermal | geotherm… |
| Hydro | hydro, ror, run of river, reservoir, dam, water |
| Biomass | bio…, wood |
| Lignite | lignite, brown coal |
| Hard Coal | coal, anthracite |
| Nuclear | nuclear, uranium |
| Natural Gas | gas, ccgt, ocgt, gt, methane, lng |
| Crude Oil | oil, diesel, petrol, kerosene |
| Other Renewables | renewable, res, tidal, wave, marine |
| Other Fossil Fuels | fossil, waste, other, mixed, peat, chp |

Each family has seven shades, and the middle (4th) shade is the base colour.
If several plant types match one family, they get the base shade first, then 2nd,
6th, 3rd, 5th, 1st and 7th. Unmatched types take Free Colors 2–5. Net imports use
the Trade colours, lost load Free Color 1 and curtailment its lightest shade.
Template colours equal to a configured colour are skipped. A colour the browser
cannot parse falls back to the template colour. The manifest records each
series' `color`, `fallback` and `source`.

## Verification

Before writing, the builder rejects input that cannot be plotted. This includes
duplicate plant/time records, non-finite values, plants without a zone or plant
type, unknown zones or nodes, and records outside a stage's generation timesteps.
If a check fails, an existing HTML file is left unchanged.

For each stage and zone, the stack is compared with the load:
`Σ supply − Σ charging + net import + lost load − balance-slack curtailment − load`.
The largest deviation is written to `<name>.verification.csv`
(`max_balance_residual_MW`, `worst_zone`). It is also stated in the plot footnote
when it exceeds 1 MW. The deviation is reported, not raised as an error:
prosumer demand and custom model components enter POMATWO's balance without a
saved table of their own.
