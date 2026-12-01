using Test, POMATWO, DataFrames
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and plots; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: DispatchPlots

# Two zones with exact energy balances: west = nodes a, b; east = node c.
# Day-ahead at model times 3, 4, 9; redispatch only at 3, 4.
function dispatch_fixture(root, id; colors=Dict("Hard coal" => "#123456"), redispatch=true)
    dir = joinpath(root, id); part = joinpath(dir, "subrun_t3-t9"); mkpath(part)
    plants = Dict("pv_1" => ("SolarPV", "a"), "coal_1" => ("Hard coal", "b"), "odd_1" => ("Mystery tech", "a"),
        "gas_1" => ("Gas CCGT", "c"), "gas_2" => ("Gas OCGT", "c"), "sto_1" => ("Pump storage", "c"))
    zone = Dict("a" => "west", "b" => "west", "c" => "east")
    p = POMATWO.Parameters(sets=POMATWO.Sets(N=["a", "b", "c"], Z=["west", "east"]),
        nodes_in_zone=Dict("west" => ["a", "b"], "east" => ["c"]), node2zone=zone,
        plant_type=Dict(k => v[1] for (k, v) in plants), plant2node=Dict(k => v[2] for (k, v) in plants),
        plant2zone=Dict(k => zone[v[2]] for (k, v) in plants), colors=colors,
        nodal_load=Dict("a" => POMATWO.FixedProfile(50.0), "b" => POMATWO.HourlyProfile(10.0 .* (1:12)),
            "c" => POMATWO.FixedProfile(40.0)))
    JLD2.save_object(joinpath(dir, "params.jld2"), p)
    times = [3, 4, 9]
    gen = Dict("pv_1" => [20, 20, 20], "coal_1" => [65, 60, 115], "odd_1" => [5, 5, 5],
        "gas_1" => [20, 35, 25], "gas_2" => [5, 15, 3], "sto_1" => [5, 0, 10])
    Arrow.write(joinpath(part, "DayAhead_GEN.arrow"), DataFrame([(index=k, Time=t, GEN=float(v[j]),
        CU=k == "pv_1" && t == 3 ? 4.0 : 0.0) for (k, v) in gen for (j, t) in enumerate(times)]))
    Arrow.write(joinpath(part, "DayAhead_CHARGE.arrow"), DataFrame(index="sto_1", Time=times, CHARGE=[0.0, 5.0, 0.0]))
    Arrow.write(joinpath(part, "DayAhead_EXCHANGE.arrow"), DataFrame(index=repeat(["west", "east"], 3),
        Time=repeat(times, inner=2), EXCHANGE=[-10.0, 10.0, 5.0, -5.0, 0.0, 0.0]))
    Arrow.write(joinpath(part, "DayAhead_ZonalMarketBalance.arrow"), DataFrame(Zone=repeat(["west", "east"], 3),
        Time=repeat(times, inner=2), MarketBalance=[30.0, 35.0, 40.0, 45.0, 90.0, 95.0],
        CU=zeros(6), LL=[0.0, 0.0, 0.0, 0.0, 0.0, 2.0]))
    redispatch || return dir
    rgen = Dict("pv_1" => [20, 20], "coal_1" => [60, 55], "odd_1" => [5, 5], "gas_1" => [20, 35],
        "gas_2" => [10, 15], "sto_1" => [5, 0])
    Arrow.write(joinpath(part, "Redispatch_REDISP.arrow"), DataFrame([(index=k, Time=t, GEN_REDISP=float(v[j]),
        CHARGE_REDISP=0.0, CU_REDISP=k == "pv_1" && t == 3 ? 6.0 : 0.0) for (k, v) in rgen for (j, t) in enumerate([3, 4])]))
    Arrow.write(joinpath(part, "Redispatch_NETINPUT.arrow"), DataFrame(index=repeat(["a", "b", "c"], 2),
        Time=repeat([3, 4], inner=3), NETINPUT=[25.0, -30.0, 5.0, 25.0, -15.0, -10.0], ACINJECTION=zeros(6)))
    Arrow.write(joinpath(part, "Redispatch_NodalMarketRedispBalance.arrow"), DataFrame(Node=repeat(["a", "b", "c"], 2),
        Time=repeat([3, 4], inner=3), MarketBalance=zeros(6), CU=zeros(6), LL=zeros(6)))
    dir
end

function dispatch_packet(html, block)
    m = match(Regex("<script type=\"application/octet-stream\" id=\"$block\">([^<]+)</script>"), html)
    reinterpret(Float64, transcode(DispatchPlots.CodecZlib.GzipDecompressor, DispatchPlots.base64decode(m[1])))
end

column(packet, stage, zone, series, side) = (c = only(filter(c -> c[1] == zone && c[2] == series && c[3] == side, stage.columns));
    packet[c[4]+1:c[4]+length(stage.times)])

@testset "Dispatch stacks, balances, prices and colours" begin
    root = joinpath(WORK, "dispatch", "results"); dispatch_fixture(root, "case A")
    output = joinpath(WORK, "dispatch", "fixture.html")
    result = plot_dispatch(root; output_path=output, verbose=false)
    d = DispatchPlots.JSON3.read(read(result.manifest, String))
    ids = [s.id for s in d.series]
    @test ids == ["Gas CCGT", "Gas OCGT", "Hard coal", "Mystery tech", "Pump storage", "SolarPV",
        "exchange", "Net injection", "LL", "CU"]
    color = Dict(s.id => s.color for s in d.series)
    # Configured colour wins; the rest follow the WIP template by energy carrier.
    @test color["Hard coal"] == "#123456"
    @test (color["Gas CCGT"], color["Gas OCGT"]) == ("#e54213", "#ff6a36")
    @test color["SolarPV"] == "#ffeb3b" && color["Pump storage"] == "#8e8eb5"
    @test color["Mystery tech"] == "#00726c" # first free colour
    @test (color["exchange"], color["Net injection"], color["LL"], color["CU"]) == ("#9526b7", "#b547d7", "#ae123a", "#ff7485")
    @test only(s for s in d.series if s.id == "Hard coal").fallback == "#4d3e35"
    @test only(s for s in d.series if s.id == "CU").cap
    s = only(d.scenarios)
    @test s.times == [3, 4, 9] && s.zones == ["east", "west"] # sorted
    @test [st.id for st in s.stages] == ["Redispatch", "DayAhead"]
    rd, da = s.stages
    @test rd.times == [3, 4] && da.times == [3, 4, 9]
    @test all(<(1e-9), rd.residual) && all(<(1e-9), da.residual)
    html = read(output, String)
    packet = dispatch_packet(html, s.block)
    index = Dict(n => i - 1 for (i, n) in enumerate(ids))
    west, east = 1, 0
    @test column(packet, da, west, index["Hard coal"], 1) == [65, 60, 115]
    @test column(packet, da, west, index["CU"], 1) == [4, 0, 0]
    # Exchange: export goes down, import up, as separate columns.
    @test column(packet, da, west, index["exchange"], -1) == [-10, 0, 0]
    @test column(packet, da, west, index["exchange"], 1) == [0, 5, 0]
    @test column(packet, da, east, index["Pump storage"], -1) == [0, -5, 0]
    @test column(packet, da, east, index["LL"], 1) == [0, 0, 2]
    # Nodal net injections of a zone net out before the sign split (25 − 30 = −5).
    @test column(packet, rd, west, index["Net injection"], -1) == [-5, 0]
    @test column(packet, rd, west, index["Net injection"], 1) == [0, 10]
    @test !any(c -> c[2] == index["LL"], rd.columns) # all-zero columns are not embedded
    load = packet[s.load.offset+1:s.load.offset+2*3]
    @test load == [40, 40, 40, 80, 90, 140] # east, then west
    @test packet[s.price.offset+1:end] == [35, 45, 95, 30, 40, 90]
    checks = DispatchPlots.CSV.read(result.verification, DataFrame)
    @test checks.stage == ["Redispatch", "DayAhead"]
    @test all(<(1e-9), checks.max_balance_residual_MW)
    @test occursin("id=\"energy-table\"", html) && occursin("DejaVu", html)
    @test d.initialZone == "east" && d.initialUnit == "MW"

    # Keyword colours take precedence over params; invalid ones fall back to the palette.
    coloured = plot_dispatch(root; output_path=joinpath(WORK, "dispatch", "coloured.html"), verbose=false,
        colors=Dict("SolarPV" => "gold", "Gas CCGT" => "not a colour!"), timesteps=[4, 9], initial_zone="west")
    c = DispatchPlots.JSON3.read(read(coloured.manifest, String))
    cc = Dict(s.id => s for s in c.series)
    @test cc["SolarPV"].color == "gold" && cc["SolarPV"].source == "configured"
    @test cc["Gas CCGT"].color == "#e54213" && cc["Gas CCGT"].source == "WIP palette"
    @test only(c.scenarios).times == [4, 9] && c.initialZone == "west"
    @test [st.id for st in only(c.scenarios).stages] == ["Redispatch", "DayAhead"]

    # Invalid requests and data fail without touching an existing plot.
    @test_throws ArgumentError plot_dispatch(root; output_path=output, interval_hours=0, verbose=false)
    @test_throws ArgumentError plot_dispatch(root; output_path=joinpath(WORK, "x.svg"), verbose=false)
    @test_throws ArgumentError plot_dispatch(root; output_path=output, timesteps=Int[], verbose=false)
    @test_throws ArgumentError plot_dispatch(root; output_path=output, initial_zone="north", verbose=false)
    @test_throws ErrorException plot_dispatch(root; output_path=output, timesteps=[5], verbose=false)
    p = DispatchPlots.load_params(joinpath(root, "case A")); delete!(p.plant2zone, "gas_2")
    JLD2.save_object(joinpath(root, "case A", "params.jld2"), p)
    @test_throws ErrorException plot_dispatch(root; output_path=output, verbose=false)
    dispatch_fixture(root, "case A")
    file = joinpath(root, "case A", "subrun_t3-t9", "DayAhead_CHARGE.arrow")
    Arrow.write(file, DataFrame(index="sto_1", Time=[3, 3], CHARGE=[0.0, 1.0]))
    @test_throws ErrorException plot_dispatch(root; output_path=output, verbose=false)
    Arrow.write(file, DataFrame(index="sto_1", Time=[3], CHARGE=[NaN]))
    @test_throws ErrorException plot_dispatch(root; output_path=output, verbose=false)
    @test read(output, String) == html
end

@testset "Day-ahead-only scenarios, unsaved balance terms and runners" begin
    root = joinpath(WORK, "dispatch", "two"); dispatch_fixture(root, "full")
    # Without exchange tables the stack no longer meets the load; that is reported, not an error.
    dir = dispatch_fixture(root, "partial"; colors=Dict{String,String}(), redispatch=false)
    rm(joinpath(dir, "subrun_t3-t9", "DayAhead_EXCHANGE.arrow"))
    mkpath(joinpath(root, "no results")); JLD2.save_object(joinpath(root, "no results", "params.jld2"), POMATWO.Parameters())
    result = run_dispatch_plot(root; output_path=joinpath(WORK, "dispatch", "two.html"), verbose=false)
    d = DispatchPlots.JSON3.read(read(result.manifest, String))
    @test [s.id for s in d.scenarios] == ["full", "partial"]
    @test only(d.skipped).scenario == "no results"
    partial = d.scenarios[2]
    @test [st.id for st in partial.stages] == ["DayAhead"]
    @test only(partial.stages).residual == [10.0, 10.0] # max |stack − load|: east, west
    checks = DispatchPlots.CSV.read(result.verification, DataFrame)
    @test checks.max_balance_residual_MW[end] == 10.0 && checks.worst_zone[end] == "east"
    # Scenario selection and the combined runner with the start page.
    one = plot_dispatch(root; output_path=joinpath(WORK, "dispatch", "one.html"), scenarios=["partial"], verbose=false)
    @test [s.id for s in DispatchPlots.JSON3.read(read(one.manifest, String)).scenarios] == ["partial"]
    run = run_interactive_plots(joinpath(root, "full"); output_dir=joinpath(WORK, "dispatch", "index"),
        plots=(:dispatch, :ram_price), verbose=false)
    entry = only(run.catalog)
    @test [p.id for p in entry.plots] == ["dispatch"]
    @test only(entry.plots).path == "dispatch.html" && only(entry.plots).label == "Dispatch"
    @test haskey(only(values(run.results)).skipped, :ram_price)
    @test occursin("Dispatch", read(run.index, String))
end

@testset "WIP palette family matching" begin
    family(name) = DispatchPlots._dp_family(name)
    @test family("WindOffshore") == (:wind, 4) && family("wind_onshore") == (:wind, 2)
    @test family("Run-of-river")[1] == :hydro && family("Reservoir")[1] == :hydro
    @test family("Hydrogen turbine")[1] == :hydrogen # not hydro
    @test family("Pump storage")[1] == :storage && family("Battery")[1] == :storage
    @test family("biogas")[1] == :biomass && family("Brown coal")[1] == :lignite
    @test family("Coal IT")[1] == :hard_coal && family("ccgt")[1] == :natural_gas
    @test family("SolarPV")[1] == :solar && family("nuclear")[1] == :nuclear
    @test family("peaker") === nothing
    @test all(length(v) == 7 for v in values(WIP_PALETTE))
    # Many types of one carrier get distinct shades before any shade repeats.
    colors = DispatchPlots._dp_series_colors(["gas $i" for i in 1:7], Dict{String,String}())
    @test length(unique(c.color for c in values(colors))) == 7
    @test Set(c.color for c in values(colors)) == Set(WIP_PALETTE.natural_gas)
end
