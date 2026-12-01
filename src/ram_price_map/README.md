# Directional RAM and zonal day-ahead price map

The viewer can filter to binding directions only or both directions of binding
CNEs, show binding-frequency counts/percentages, and compare a scenario minus a
reference scenario with fitted or fixed difference scales.
Comparisons use common saved timesteps and CNE IDs; prices stay those of the
selected scenario. **No line selected** removes inspection highlighting.

The builder auto-discovers a matching `binding_ram.csv` in the results folder or
its `analysis/ram_analysis` directory. Alternatively, pass `binding_data` as a
CSV path or DataFrame. It needs `Time`, `line`/`index`, `direction` (`pos`/`neg`),
`binding`, and `scenario` for multi-scenario input. Binding filters are disabled
for scenarios without this evidence. They do not use physical utilization as a
substitute for flow-based market-constraint binding. Optional `ram` values in
the binding table are verified against saved RAM. Use `ram_quantile=1.0` to
scale to the maximum instead of the default 99th percentile of embedded values.

The runner generates one offline HTML file with both RAM directions, zonal prices,
scenario selection, individual model timesteps, and arithmetic means over an
inclusive time range. Pan/zoom, line inspection, MW or percentage display, and
SVG/PNG/vector PDF export are included. The HTML opens directly in a browser;
no server or internet connection is required.

## Usage

```julia
using POMATWOInteractivePlots
map = run_ram_price_map(results_folder;
    output_path=joinpath(analysis_folder, "ram_price_map.html"),
)
```

The results folder can contain scenarios or be one scenario with `params.jld2`.
The default output is `<results>/analysis/ram_price_map.html`.

| Keyword | Default / purpose |
|---|---|
| `timesteps` | `nothing`: every saved timestep; otherwise an iterable of model times |
| `start`, `stop` | Inclusive model-time window applied before `timesteps` |
| `initial_timestep` | First available time |
| `scenarios` | `nothing`: all scenario folders; otherwise folder names to include |
| `scenario_labels` | Optional dictionary from folder names to display labels |
| `binding_data` | `:auto`, `nothing`, a CSV path or a `DataFrame` (see above) |
| `ram_quantile` | `0.99`: quantile capping the RAM colour/width scale |
| `line_width` | `1.0`: starting line-width slider value, a multiple (0.25–2.5) of the automatic density-dependent width |
| `atol` | `1e-6` MW tolerance for the RAM identities |
| `verbose` | `true`: print progress |

The returned named tuple contains `html`, `manifest` and `verification` paths.

## Quantities and directions

- Each CNE has two separate arrows: `RAM_POS` and `−RAM_NEG`, both displayed as
  nonnegative available margins. Width and viridis colour encode magnitude.
- In dense networks, all arrow widths, arrowheads and the gap between the two
  directions shrink by one common factor that grows with the median on-screen
  line length (proportional below 60 px, at least 30 %); zooming in restores
  full size. Arrowheads appear only on lines at least 20 px long on screen and
  on the inspected line. The **Line width** slider (25–250 %) scales widths
  further. Relative widths keep encoding RAM.
- Orientation comes from the saved nodal PTDF's response to a +1 MW feed-in at
  the saved start node and −1 MW at the saved end. A negative coefficient means
  the negative RAM arrow points start → end and the positive arrow end → start.
  This accounts for the model's RAM convention being opposite to saved LINEFLOW.
- RAM is a bound on commercial flow on a CNE, not a realised flow or a bilateral
  border capacity. Parallel lines retain individual RAM values.
- Zonal day-ahead prices use the saved `MarketBalance` field in
  `DayAhead_ZonalMarketBalance.arrow`, in EUR/MWh, including zero/negative prices.
  Numeric labels and a price table cover every zone. Countries are coloured only
  when a zone ID matches an ISO country code; no country assignment is inferred
  for arbitrary or subnational zone IDs.
- Each price label is anchored at the arithmetic mean longitude/latitude of
  the nodes in its zone, independently of country matching. If a priced zone
  has no represented nodes, its label falls back to the mean of all network
  nodes. Labels may move slightly to avoid overlap; leader lines retain their
  anchors. Every network still needs valid node coordinates.
- Range mode takes an unweighted arithmetic mean of each direction and zone over
  recorded timesteps within the inclusive range. Percentage mode averages each
  timestep's `100 * RAM / fmax`; it is not a ratio of averages. Coverage and any
  missing integer indices are shown. Missing records never become zero.
- Scales are fixed across every embedded scenario and timestep. Full-year price
  outliers therefore affect the colour scale; labels and tooltips retain values.
- Times are model indices. The map does not infer dates or timezone conventions.

## Inputs and validation

Each scenario needs `params.jld2` with coordinates, zones, AC endpoints and nodal
PTDFs. Scan scope is the scenario root and its immediate result subdirectories.

| File | Columns |
|---|---|
| `DayAhead_RAM.arrow` | `index`, `Time`, `RAM_POS`, `RAM_NEG`, `F0`, `fmax`, `FRM`, `minRAM` |
| `DayAhead_ZonalMarketBalance.arrow` | `Zone`, `Time`, `MarketBalance` |

Saved RAM records determine which CNEs to display: the parameter snapshot can
precede CNE selection. Every RAM ID must exist in the network. The builder verifies
complete ID/time panels, unique records, finite values, positive capacities,
nonnegative directional margins, matching RAM/price time coverage, and both RAM
identities at every record (absolute tolerance 1e-6 MW):

```text
RAM_POS = max((1 − FRM) * fmax − F0, minRAM * fmax)
RAM_NEG = min(−(1 − FRM) * fmax − F0, −minRAM * fmax)
```

Different networks require separate maps; overlapping result parts or incomplete
data produce an error. A failed extraction does not replace an existing HTML.
Scenarios with no RAM in the requested range are listed as skipped in the manifest.
The adjacent verification CSV records coverage and maximum formula errors for
each part. Original result files are read only.

The HTML embeds gzip-compressed Float64 data without rounding. The browser loads
up to two scenarios into its cache and averages their original values. Only
displayed numbers are rounded. Full-period means in the manifest provide an
independent check on the browser's aggregation.

## Files and tests

`src/ram_price_map/assets/` holds the template and script; `src/assets/` supplies
the shared Natural Earth geometry, fonts, export libraries and licence notices.
The generated HTML is self-contained and portable.

`test/ram_price_map.jl` and `test/map_features.jl` exercise synthetic networks,
varying capacities, negative prices, binding input, scenario comparisons, source
validation and preservation after failures.
