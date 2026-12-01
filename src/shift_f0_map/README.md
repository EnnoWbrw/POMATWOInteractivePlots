# Interactive REFDAY F0 shift map

The entry point is `plot_shift_f0_map(results_dir; market_gsk, kwargs...)` (or the equivalent `run_f0_map`). It discovers REFDAY scenarios in a scenario-parent folder and creates one standalone HTML map with scenario, timestep, component and line controls. It can also receive a single scenario folder.

## Use from Julia

```julia
using POMATWO
using POMATWOInteractivePlots

map = plot_shift_f0_map(
    results_dir;
    market_gsk = FlatGSK(), # supply the market strategy actually used in this run
    output_path = joinpath(analysis_dir, "shift_f0_map.html"),
)

println(map.html)
```

`results_dir` is the folder containing scenario directories with their own `params.jld2` and saved result subdirectories. Directory names do not need a `refday_` prefix, and result subdirectories do not need encoded timestep ranges. The builder uses the recorded `Time` columns. It does not recursively include unrelated experiment folders beneath the supplied scenario-parent folder.

Open the returned HTML in a browser. All available recorded timesteps are included by default and can be selected from **Model timestep**, or traversed using **Previous/Next**. The HTML works offline; Julia and a local server are unnecessary for viewing it.

`market_gsk` is required: `params.jld2` does not preserve `ModelSetup` or its market GSK strategy. The builder does not derive the market GSK from a scenario's redistribution-method name. Every reconstructed final F0 is checked against the saved RAM F0. A mismatch stops the build with the scenario and model time in the error message.

Optional configuration:

```julia
map = plot_shift_f0_map(
    results_dir;
    market_gsk = FlatGSK(),
    output_path = joinpath(analysis_dir, "selected_hours.html"),
    timesteps = [120, 240, 360], # omit to include every recorded hour
    initial_timestep = 240,     # first available hour is the default
    initial_line = "tie_A",     # first available line is the default
    scenario_labels = Dict("scenario_directory" => "Display label"),
    normalize_empty = :flat,   # must match the market's GSK normalization
    chunk_size = 64,
)
```

Static and time-dependent POMATWO GSK strategies are supported. If scenarios used different market strategies, pass an explicit dictionary:

```julia
market_gsk = Dict(
    "scenario_a" => FlatGSK(),
    "scenario_b" => GenLoadGSK(),
)
```

The scenario list includes every directory with the required REFDAY records. Directories without REFDAY records, such as an optimization-only basecase, are reported in `map.skipped` and the manifest. Incomplete REFDAY records cause an error. If time coverage differs between scenarios, the HTML offers the union of recorded timesteps and disables unavailable scenarios. It does not interpolate, substitute zeros for missing scenario-hours, or silently omit a requested timestep absent from all scenarios.

## Figure and exports

- AC-line colours display the selected component's signed F0 contribution in MW. Blue is negative; orange is positive.
- Nodes can display the export-positive injection shift, or their signed contribution to the inspected line's F0 shift. Nodal contributions sum to the inspected line's contribution.
- Every recorded AC line is selectable. Filters show all AC lines, the inspected line, or lines binding in any available scenario plus the inspected line. No particular line IDs receive special handling.
- Common scales compare available scenarios at the selected timestep. They can change with timestep, component, line filter or inspected line. **Fit selected scenario** uses only that scenario.
- **Binding: Yes/No** describes the complete day-ahead scenario at the selected timestep, independently of the displayed component. Other lines show **Not a CNE**.
- Lines and node circles are drawn thinner and smaller in dense networks (based on the median on-screen line length) and regain full size when zoomed in. The **Line width** slider (25–250 %) scales the lines further; the `line_width` keyword (default `1.0`) sets its starting value.
- The export menu provides **SVG**, **PNG** (3360 × 2760) and **PDF** (840 × 690 pt). Exports preserve the current pan, zoom, selections, labels and legends. PDF retains vector paths and selectable text, with embedded regular and bold fonts. The figure has no source footer.
- SVG metadata and PDF document metadata record the selected time, scenario, component, line, node view, line filter, scale limits and viewport.

## Data and checks

Required files per scenario are `params.jld2` and the saved `REFDAY_NETINPUT.arrow`, `REFDAY_SHIFT.arrow`, `REFDAY_LINEFLOW.arrow`, `DayAhead_RAM.arrow` and `DayAhead_BIL_EXCHANGE.arrow` files, either directly in that scenario directory or in its result subdirectories. No previous analysis CSV is required.

For each scenario and timestep, the builder computes:

```text
R[line,node] = PTDF_nodal[line,node] − PTDF_zonal[line,zone(node)]
node contribution = R[line,node] × applied export-positive node shift
line contribution = sum of node contributions
seed F0 = −R × ACINJECTION_REF
final F0 = −R × ACINJECTION
```

The saved injections use an import-positive convention. Zonal PTDFs are constructed through POMATWO's own `zonal_ptdf`, including any rounding that function applies. For a time-dependent market strategy, zonal weights are built from the saved final REFDAY basecase at the selected timestep, as in POMATWO's FBMC calculation. Both seed and final F0 use that same matrix: the seed F0 is the unshifted reference injection evaluated under the selected timestep's market PTDF. The plot decomposes injection shifts; it does not attribute any counterfactual change in market GSK weights to a component.

Total sums the components recorded in `REFDAY_SHIFT`, excluding `np_relax`, which is a residual annotation rather than an applied nodal shift. Component names are discovered, including custom components. All-zero component vectors may be stored compactly but remain selectable if recorded.

Checks cover complete and unique node/line records, finite values, disjoint subrun time coverage, injection reconstruction, F0 contribution reconstruction, saved REFDAY physical line flows and saved RAM F0. The default absolute tolerance is `atol=1e-6` MW. Binding uses the saved all-zone bilateral exchange balance and RAM bounds, with tolerance `max(binding_atol, binding_rtol × fmax)`; defaults are 0.001 MW and 0.0001. These tolerances are stored in the manifest.

Each scenario uses its own saved parameters and PTDF. A combined comparison map requires identical node IDs, zones, coordinates and line/DC topology; incompatible networks cause an explicit error. Reference injections need not be identical across scenarios. Coordinates are projected using spherical Web Mercator, requiring finite longitude within ±180° and latitude within ±85.05°. Geography is selected from the bundled world data around the network's extent. Lines connect saved model endpoints; parallel curves represent topology, not surveyed transmission routes.

## Files and data format

```text
src/shift_f0_map/
  shift_f0_map.jl     public function, HTML assembly, refresh function
  data.jl             discovery, extraction, verification, packet encoding
  assets/
    shift_f0_map.html interface template
    shift_f0_map.js   map, timestep loading, exports
src/assets/           shared by all maps
  countries.geojson   bundled world outlines
  vendor/             PDF libraries, fonts and notices
```

The function returns the HTML path, a `.manifest.json` path, a `.verification.csv` path, scenario IDs, model timesteps and skipped directories. Only the HTML is needed for viewing. The manifest and verification table support auditing and presentation-only updates.

Schema version 3 stores compressed blocks in embedded script elements. Each block contains a little-endian UInt32 JSON-header length, the UTF-8 header padded to an eight-byte boundary, and little-endian IEEE-754 Float64 values. Header offsets/counts refer to Float64 entries. Identically zero vectors are represented by null; no nonzero value is rounded. Blocks are gzip compressed, base64 encoded and decoded on demand using the browser's `DecompressionStream`. A bounded cache retains recent blocks. The HTML performs no HTTP requests.

To update only presentation assets after a verified build:

```julia
refresh_shift_f0_map(map.html)
```

This preserves the embedded result blocks and uses the accompanying manifest. It does not rerun the numerical checks or imply that the underlying source files have been rechecked.

## Tests

`test/shift_f0_map.jl` uses synthetic scenarios with arbitrary IDs, disjoint timestep coverage and both static and time-dependent market GSKs. It checks missing/corrupt inputs, mismatched GSKs, custom components and preservation of an existing HTML when a build fails.

Third-party provenance and pinned versions are listed in `src/assets/vendor/README.md`.
