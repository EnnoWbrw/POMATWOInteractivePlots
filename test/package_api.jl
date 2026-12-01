using Test, POMATWO, POMATWOInteractivePlots, DataFrames, JSON3
using Arrow, JLD2

function runner_fixture(root, id; longitude=8.0)
    dir = joinpath(root, id)
    part = joinpath(dir, "saved")
    mkpath(part)
    nodes = ["alpha", "beta", "gamma"]
    p = POMATWO.Parameters(sets=POMATWO.Sets(N=nodes, L=["tie"], Z=["west", "east"]),
        node_coords=Dict("alpha" => [longitude, 50.], "beta" => [10., 49.], "gamma" => [12., 50.]),
        nodes_in_zone=Dict("west" => nodes[1:2], "east" => nodes[3:3]),
        node2zone=Dict("alpha" => "west", "beta" => "west", "gamma" => "east"),
        line_start=Dict("tie" => "alpha"), line_end=Dict("tie" => "gamma"),
        acline_capacity=Dict("tie" => 100.),
        plant_type=Dict("unit" => "Gas"), plant2zone=Dict("unit" => "west"), plant2node=Dict("unit" => "alpha"),
        ptdf=Dict(("tie", "alpha") => .5, ("tie", "beta") => -.25, ("tie", "gamma") => 0.))
    JLD2.save_object(joinpath(dir, "params.jld2"), p)
    ref = [-20., 8., 12.]
    delta = [4., -1., -3.]
    final = ref - delta
    f0 = -(.375 * final[1] - .375 * final[2])
    net = DataFrame([(index=n, Time=t, ACINJECTION_REF=ref[i], ACINJECTION=final[i])
        for t in (5, 17) for (i, n) in enumerate(nodes)])
    shifts = DataFrame([(node=n, Time=t, component="custom", delta=delta[i])
        for t in (5, 17) for (i, n) in enumerate(nodes)])
    flow = DataFrame(index=fill("tie", 2), Time=[5, 17], LINEFLOW=fill(.5 * final[1] - .25 * final[2], 2))
    ram = DataFrame(index=fill("tie", 2), Time=[5, 17], F0=fill(f0, 2),
        RAM_POS=fill(90. - f0, 2), RAM_NEG=fill(-90. - f0, 2),
        fmax=fill(100., 2), FRM=fill(.1, 2), minRAM=fill(.1, 2))
    prices = DataFrame([(Zone=z, Time=t, MarketBalance=20. + t)
        for t in (5, 17) for z in ("west", "east")])
    bil = DataFrame(From=fill("west", 2), To=fill("east", 2), Time=[5, 17], BIL_EXCHANGE=zeros(2))
    gen = DataFrame(index=fill("unit", 2), Time=[5, 17], GEN=[30., 40.])
    for (name, data) in (("REFDAY_NETINPUT", net), ("REFDAY_SHIFT", shifts), ("REFDAY_LINEFLOW", flow),
            ("DayAhead_RAM", ram), ("DayAhead_ZonalMarketBalance", prices), ("DayAhead_BIL_EXCHANGE", bil), ("DayAhead_GEN", gen))
        Arrow.write(joinpath(part, name * ".arrow"), data)
    end
    dir
end

@testset "Exported runners and portable package assets" begin
    mktempdir() do workspace
        root = joinpath(workspace, "results")
        a = runner_fixture(root, "case A")
        runner_fixture(root, "case B"; longitude=7.0) # Different topology/geometry.
        output = joinpath(workspace, "output")
        project = Base.active_project()
        # Every builder must resolve bundled assets independently of the caller's cwd.
        cd(workspace) do
            for (runner, name, options) in ((run_f0_map, "f0", (; market_gsk=FlatGSK())),
                    (run_lineflow_map, "lineflow", (;)), (run_ram_price_map, "ram_price", (;)))
                result = runner(a; output_path=joinpath(output, name * ".html"),
                    timesteps=[17], verbose=false, options...)
                @test all(isfile, (result.html, result.manifest, result.verification))
                @test JSON3.read(read(result.manifest, String)).times == [17]
                @test occursin("DejaVu", read(result.html, String))
            end
            @test_throws UndefKeywordError run_f0_map(a; verbose=false)
            run = run_interactive_plots(root; output_dir=output, timesteps=[5],
                market_gsk=FlatGSK(), verbose=false)
            @test isfile(run.index)
            @test Set(keys(run.results)) == Set(["case A", "case B"])
            @test all(isempty(r.skipped) for r in values(run.results))
            @test all(Set(keys(r.created)) == Set([:shift_f0, :lineflow, :ram_price, :dispatch]) for r in values(run.results))
            @test all(isfile(joinpath(output, p.path)) for s in run.catalog for p in s.plots)
            @test length(run.catalog) == 2
            html = read(run.index, String)
            @test occursin("encodeURIComponent", html)
            @test occursin("Year / Scenario", html)
            # Default grouping: scenarios on one network share maps, others get their own.
            grouped_root = joinpath(workspace, "grouped")
            runner_fixture(grouped_root, "case A")
            runner_fixture(grouped_root, "case B"; longitude=7.0)
            runner_fixture(grouped_root, "case C")
            grouped = run_interactive_plots(grouped_root; output_dir=joinpath(output, "grouped"),
                plots=(:lineflow, :ram_price), line_width=0.6, verbose=false)
            @test [s.id for s in grouped.catalog] == ["case A, case C", "case B"]
            shared_map = grouped.results["case A, case C"].created[:lineflow]
            @test shared_map.scenarios == ["case A", "case C"]
            @test basename(dirname(shared_map.html)) == "case A+case C"
            ram_manifest = JSON3.read(read(grouped.results["case A, case C"].created[:ram_price].manifest, String))
            @test [s.id for s in ram_manifest.scenarios] == ["case A", "case C"]
            @test ram_manifest.lineWidth == 0.6
            @test JSON3.read(read(shared_map.manifest, String)).lineWidth == 0.6
            @test grouped.results["case B"].created[:lineflow].scenarios == ["case B"]
            separate = run_interactive_plots(grouped_root; output_dir=joinpath(output, "separate"),
                separate_scenarios=true, plots=(:lineflow,), verbose=false)
            @test [s.id for s in separate.catalog] == ["case A", "case B", "case C"]
            same = run_interactive_plots(grouped_root; output_dir=joinpath(output, "same"),
                plots=(:lineflow,), verbose=false, timesteps=[5])
            @test length(same.catalog) == 2
            single = run_interactive_plots(a; output_dir=joinpath(output, "single"), verbose=false)
            @test haskey(only(values(single.results)).skipped, :shift_f0)
            @test [p.id for p in only(single.catalog).plots] == ["lineflow", "ram_price", "dispatch"]
            combined = run_interactive_plots(a; output_dir=joinpath(output, "shared"),
                separate_scenarios=false, plots=(:ram_price,), verbose=false)
            @test length(only(combined.catalog).plots) == 1
            @test_throws ArgumentError run_interactive_plots(joinpath(workspace, "missing"); verbose=false)
            @test_throws ArgumentError run_interactive_plots(a; plots=(:unknown,), verbose=false)
            @test_throws ErrorException run_interactive_plots(a; plots=(), verbose=false)
        end
        @test Base.active_project() == project
    end
end
