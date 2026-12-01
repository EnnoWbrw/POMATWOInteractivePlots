# Interactive line flows by market state

The map includes flow-direction arrowheads and **Line values** modes for signed
MW, absolute utilization percentage, and hours above a selected utilization
threshold. All three metrics share the same timestep/range selector, including
the number box, slider and inclusive From/To controls. Capacity is evaluated
for each saved observation; missing or zero capacity remains unavailable.
Counts use `interval_hours=1.0` per observation unless another duration is passed
to `plot_lineflow_map`. Saved gaps are excluded rather than interpolated.
In range mode, flow and arrow direction use mean signed flow; utilization is the
mean of the observation-level loading percentages. Threshold counts use only
that selected range. Node values are means over the same observations. Choose
**Show node circles** to hide or restore circles, including in Redispatch views.
Loading colours run from teal through amber to red at capacity. Hours above the
threshold use the same colours over a scale spanning the hours represented by
the selection: red means above the threshold in every hour, amber in 75 % of them.
Choose **No line selected** to remove highlighting and line-specific attribution.

**Compare with** (shown when the map holds two or more scenarios) displays the
selected scenario minus a reference scenario for the same market state. Only
saved timesteps of both scenarios are used, in single-timestep and range mode.
Lines show the difference of the selected line value: signed flow in MW,
utilization in percentage points, or hours above the threshold. Arrows point in
the direction of the flow difference. Node circles show the difference of the
selected node value, with orange for higher and blue for lower than the reference.
Contribution differences use each scenario's own PTDF and sum to the flow
difference. The common colour scale spans every market state of the compared pair.
A reference that is unavailable in the selected state or timeframe is reset to
absolute values, and the change is reported.

**Net nodal redispatch** is a third **Node values** option. It sums the plant
measures saved in `Redispatch_REDISP.arrow` at each node, using `plant2node` from
`params.jld2`:

```text
upward[n,t]   = Σ_{plants at n} GEN_UP   + CHARGE_DOWN   (more feed-in)
downward[n,t] = Σ_{plants at n} GEN_DOWN + CHARGE_UP
net[n,t]      = upward[n,t] − downward[n,t]
```

Green circles show net upward and red circles net downward redispatch; tooltips
also list upward and downward MW. The measures belong to the scenario and hour,
so they are shown with every market state: with DayAhead line flows they mark the
measures taken against that congestion, with Redispatch line flows the result.
Lost load, curtailment slack and other nodal changes are not included. The option
is disabled when the scenario has no redispatch records, or when they are missing
for part of the selected range; missing records never become zero.

Parallel AC/DC curves use bounded spacing that shrinks with the zoomed-out
network. Their midpoint bend stays within 18% of the endpoint distance and a
small screen-space limit, including groups with many lines. Short connections
remain ordinary curves even below one pixel. Only coincident endpoint
coordinates use compact loops, fanned around the bus with a bounded radius.
Lane order is stable through zooming, panning and selection changes.

`plot_lineflow_map` creates one offline HTML map from a results folder. It discovers scenarios, market states and saved model timesteps. The interface selects a timestep or range, market state, scenario and optional inspected AC line. Line colours show the selected metric; node values switch between NETINPUT and contributions to the inspected line's flow, over the same timeframe.

```julia
using POMATWOInteractivePlots

map = plot_lineflow_map(results_folder;
    output_path=joinpath(analysis_folder, "lineflow_map.html"),
)
```

The folder can be a parent containing scenario folders, or one scenario with `params.jld2`. Each scenario uses its own saved nodal PTDF. No original result or POMATWO file is modified.

## Interface and exports

- Select an included model timestep with the number box or slider; Previous and Next traverse saved observations. Alternatively choose an inclusive time range for all quantities.
- Select a market state and an available scenario. Missing combinations are disabled. If changing the time or state makes the selection unavailable, the interface selects an available result and explicitly reports that change.
- Select or click any AC line to inspect it. The table shows its saved flow, the sum of all nodal contributions and their numerical difference. Node tooltips show NETINPUT, ACINJECTION, the inspected line's nodal PTDF coefficient and the resulting contribution. The five largest contributions by absolute magnitude appear in a separate table.
- AC-line hover tooltips and selection details show line capacity in MW for every market state. DC-line hover tooltips also show capacity. Saved `line_capacity` values take precedence over the scenario's `acline_capacity`/`dcline_capacity`; missing capacities are labelled “not recorded”.
- Node size represents absolute magnitude. NETINPUT signs use green for net outflow and red for net inflow. Net nodal redispatch uses green for upward (more feed-in) and red for downward redispatch, matching the NETINPUT colour of the resulting change. Contribution signs and all comparison differences use the same blue/orange scale as signed line flows.
- Common scales cover all available scenario/state combinations in the selected timeframe. Utilization colours are anchored at physical loading percentages; the hours scale spans the saved observation duration. Flow and node scales can also be fitted to the selected result.
- Pan, zoom, show/hide node circles, display node/line labels, and optionally show saved DC-link flows as dashed lines. Parallel AC/DC routes and coordinate-coincident buses receive separate lanes or loops. Missing DC records remain unavailable and appear grey; they are never filled with zero. In range mode, available DC observations are averaged and coverage is reported.
- Line widths, arrowheads and node circles scale with network density: the factor grows with the median on-screen AC-line length (proportional below 60 px, at least 30 %), so dense meshes are drawn thinner and zooming in restores full size. Flow arrowheads appear only on lines at least 20 px long on screen and on the inspected line. The **Line width** slider (25–250 %) scales lines and arrows further; `line_width` sets its starting value. Colour and circle-area scales are unchanged; the node legend uses the same factor.
- Export the current figure as editable SVG, a 3360 × 2760 PNG, or a vector PDF. Exports retain viewport, selections, labels and legends. PDF text uses embedded DejaVu fonts. The exported figure excludes the control panel and source descriptions.

## Exact quantities and interpretation

For an AC line `l`, node `n`, scenario `s`, state `m` and timestep `t`:

```text
node contribution[l,n,s,m,t] = saved PTDF[l,n,s] × saved ACINJECTION[n,s,m,t]
sum_n node contribution[l,n,s,m,t] ≈ saved LINEFLOW[l,s,m,t]

saved NETINPUT[n,s,m,t] − saved ACINJECTION[n,s,m,t]
    ≈ sum_dc DC_incidence[dc,n] × saved DCLINEFLOW[dc,s,m,t]
```

POMATWO's saved network quantities use an import-positive convention. Positive NETINPUT is net inflow; negative is net outflow. DC incidence is −1 at the saved start node and +1 at the saved end node. Positive line flow follows that start-to-end orientation. ACINJECTION is the AC-network part of NETINPUT and is the quantity acted on by the nodal PTDF. Using NETINPUT in the first identity would mix in the DC balance when DC transfers exist.

The PTDF coefficient is a sensitivity in MW/MW for +1 MW of import-positive ACINJECTION, balanced according to the saved PTDF's slack convention. Multiplying that coefficient by the recorded ACINJECTION gives a linear allocation of the recorded flow. The node-wise allocation depends on the slack convention; the figure does not establish a unique causal attribution or simulate a redispatch response.

POMATWO defines AC/DC incidence and NETINPUT/ACINJECTION in `src/technologies.jl` (`add_dclf`). Its `src/energy_balances.jl` (`report_nodal_flows!` and `derive_results!`) also writes nodal quantities and PTDF-derived line flows for zonal day-ahead results. The latter flows describe the cleared dispatch before redispatch and are not individually constrained by AC-line capacities in that reporting calculation. The map displays the saved values without classifying how a market state was solved.

The builder verifies the first identity for **every AC line at every included scenario/state/timestep**. If DC records and NETINPUT exist, it also verifies the second identity at every node. Default absolute tolerance is 10⁻⁶ MW, with no relative tolerance. It refuses to produce a replacement HTML when these checks fail. Missing DC records or NETINPUT prevent the DC identity check for that frame; the accompanying verification table records this explicitly. When the saved network has no DC links and NETINPUT is recorded, NETINPUT must equal ACINJECTION within tolerance.

All nonzero data are embedded as IEEE-754 Float64 values without rounding. Tooltip/table formatting rounds for readability; reconstruction errors are shown in scientific notation. Signed-flow values with magnitude below 10⁻⁶ MW use the zero colour and have no arrow; stored numbers retain their precision. Mean utilization is averaged from each observation's ratio, never from the ratio of mean quantities. Threshold comparisons use unrounded values and a strict greater-than test. Missing observations and unavailable capacities are excluded and reported. NETINPUT is averaged only when present throughout the selection; otherwise ACINJECTION is used throughout.

## Discovery and validation

Every candidate scenario needs `params.jld2`. The builder scans files directly in the scenario and its direct subdirectories for paired `<state>_NETINPUT.arrow` and `<state>_LINEFLOW.arrow` files. The filename prefix is the market-state ID, with the reference-day mapping below.

For **TwoDayAhead**, a nonempty `REFDAY_LINEFLOW.arrow` in a result part takes precedence over `TwoDayAhead_LINEFLOW.arrow`, including when ordinary TwoDayAhead files are absent. It uses the matching `REFDAY_NETINPUT.arrow` ACINJECTION for contributions. If reference-day NETINPUT is not recorded, the node mode and legend display **Nodal ACINJECTION**; total NETINPUT remains unavailable. Ordinary TwoDayAhead DC flows are not mixed into these frames. Missing or empty REFDAY_LINEFLOW falls back to the ordinary TwoDayAhead files. REFDAY is not offered as a separate market state. Selection of the source happens before timestep filtering.

| Input | Required columns |
|---|---|
| `<state>_NETINPUT.arrow` | `index`, `Time`, `NETINPUT`, `ACINJECTION` |
| `<state>_LINEFLOW.arrow` | `index`, `Time`, `LINEFLOW` |
| Optional `<state>_DCLINEFLOW.arrow` | `index`, `Time`, `DCLINEFLOW` |
| `REFDAY_NETINPUT.arrow` when reference-day flows are used | `index`, `Time`, `ACINJECTION` |
| Optional `Redispatch_REDISP.arrow` | `index` (plant), `Time`, `GEN_UP`, `GEN_DOWN`, `CHARGE_UP`, `CHARGE_DOWN` |

Flow tables can additionally provide `line_capacity`. Scenario parameter capacities supply the fallback, including for reference-day flows.

Redispatch files are read from the scenario folder and its direct subdirectories. Every plant must have a `plant2node` entry at a network node, and every recorded time must list the same plants once, with finite measures of at least −`atol`. Overlapping times across result parts are an error. Without these files, net nodal redispatch is unavailable for that scenario.

NETINPUT artifacts that lack a `NETINPUT` column are reported as ineligible. Requesting such a state explicitly is an error. Missing pairs, duplicate/unknown/incomplete IDs, non-finite values, non-integer times, conflicting time coverage and overlapping result parts cause explicit errors. An optional DC table may cover fewer times, but any recorded DC frame must contain all saved DC links.

A combined map requires matching node IDs, coordinates, zones and AC/DC topology across scenarios; differing networks need separate maps. The saved coordinates must be longitude/latitude in the ranges checked by the builder: ±180° longitude and ±85.05° latitude. Coordinates are rendered in spherical Web Mercator. Curves connect saved endpoints and separate parallel lines; they are not surveyed transmission routes.

## Function options and returned artifacts

| Keyword | Default / purpose |
|---|---|
| `output_path` | `joinpath(results_dir,"analysis","lineflow_map.html")` |
| `timesteps` | `nothing`: include all saved times; otherwise an iterable of integer model times |
| `market_states` | `nothing`: all eligible prefixes; otherwise an iterable of exact state IDs |
| `initial_timestep` | First available time |
| `initial_scenario`, `initial_market_state` | First available combination at the initial time |
| `initial_line` | First AC line in natural ID order |
| `scenarios` | `nothing`: all scenario folders; otherwise an iterable of folder names to include |
| `scenario_labels`, `state_labels` | Optional dictionaries from saved IDs to display labels |
| `atol`, `rtol` | `1e-6` MW, `0.0`; reconstruction tolerances |
| `chunk_size` | `64` frames per compressed block |
| `line_width` | `1.0`: starting line-width slider value, a multiple (0.25–2.5) of the automatic density-dependent width |
| `assets_dir` | `src/lineflow_map/assets/`: HTML template and script. Export libraries, fonts and base map always come from `src/assets/` |
| `verbose` | `true`: print extraction and verification progress |

For example, choose a starting timestep and restrict the included times/states using caller-supplied values:

```julia
map = plot_lineflow_map(results_folder;
    output_path=joinpath(analysis_folder, "lineflow_map.html"),
    timesteps=selected_times,
    market_states=selected_states,
    initial_timestep=first(selected_times),
    initial_line=selected_line_id,
)
```

The return value contains `html`, `manifest`, `verification`, `scenarios`, `market_states`, `timesteps` and `skipped`. Only the HTML is needed for viewing. The adjacent `.manifest.json` describes coverage, network geometry and PTDFs. The `.verification.csv` records maximum reconstruction errors and DC availability for each frame. It also records whether net redispatch is available and, for Redispatch frames with DayAhead NETINPUT at the same time, `max_redispatch_netinput_residual_MW`: the largest nodal difference between −(Redispatch NETINPUT − DayAhead NETINPUT) and net plant redispatch. This is informational; it is nonzero when lost load, curtailment slack or other nodal changes occur.

Schema version 1 uses embedded gzip/base64 blocks. Each block holds a little-endian UInt32 JSON-header byte length, the UTF-8 header padded to an eight-byte boundary, then little-endian Float64 values. Header offsets and lengths count Float64 entries. Null array offsets represent identically zero vectors; `dcAvailable=false`, `netInputAvailable=false` and `redispatchAvailable=false` separately represent missing records. Frames carry the nodal `redispatchUp` and `redispatchDown` sums of their scenario and time; scenario metadata has `redispatch=true` when redispatch records exist. Maps written before these fields existed show net redispatch as unavailable. Equal NETINPUT/ACINJECTION arrays share an offset. Scenario metadata holds capacities; frame headers hold any saved capacity overrides and the line-flow source. The browser decodes blocks on demand with `DecompressionStream`, retains a bounded cache and makes no external requests. Use a browser that supports gzip `DecompressionStream`.

`refresh_lineflow_map(map.html)` updates presentation assets using the adjacent manifest, while retaining the embedded result blocks. It does not reread the results or repeat numerical verification.

## Tests

`test/lineflow_map.jl`, `test/lineflow_parallel.jl` and `test/map_features.jl` build synthetic networks with arbitrary IDs, different state/time coverage, nonzero DC transfers, parallel and reversed lines and changing capacities. They check discovery, AC versus total net input, lossless encoding, missing DC handling, rejection of invalid data and preservation of an existing HTML after a failed build. See the root README for running the tests.
