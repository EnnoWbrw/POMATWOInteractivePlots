using Test, POMATWO, DataFrames
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and maps; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: PatternErrorMaps
const PE=PatternErrorMaps
PE.BLAS.set_num_threads(1)

function fixture_network(dir)
    mkpath(dir)
    nodes=["alpha","beta","gamma"];lines=["tie_A","tie_B"];zones=["west","east"]
    H=[-1.0 0 0;-1 -1 0]
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=nodes,L=lines,DC=String[],Z=zones),
        node_coords=Dict("alpha"=>[5.,50.],"beta"=>[7.,49.],"gamma"=>[11.,51.]),
        nodes_in_zone=Dict("west"=>nodes[1:2],"east"=>nodes[3:3]),
        node2zone=Dict("alpha"=>"west","beta"=>"west","gamma"=>"east"),
        line_start=Dict("tie_A"=>"alpha","tie_B"=>"beta"),
        line_end=Dict("tie_A"=>"beta","tie_B"=>"gamma"),
        ptdf=Dict((l,n)=>H[i,j] for (i,l) in enumerate(lines),(j,n) in enumerate(nodes)))
    JLD2.save_object(joinpath(dir,"params.jld2"),p)
    return (;nodes,lines,H)
end

function fixture_state(part,state,inj,times,n)
    mkpath(part)
    # Time-dependent values detect using the historical hour. NETINPUT differs deliberately.
    net=DataFrame([(index=id,Time=t,ACINJECTION=-inj[i]*t,NETINPUT=-inj[i]*t+100.)
        for t in times for (i,id) in enumerate(n.nodes)])
    flow=DataFrame([(index=id,Time=t,LINEFLOW=(-n.H*inj)[i]*t)
        for t in times for (i,id) in enumerate(n.lines)])
    Arrow.write(joinpath(part,state*"_NETINPUT.arrow"),net)
    Arrow.write(joinpath(part,state*"_LINEFLOW.arrow"),flow)
end

@testset "Selectable market minus shifted reference" begin
    out=joinpath(WORK,"interactive_pattern_error_map");mkpath(out)
    root=mktempdir(out;prefix="market_fixture_")
    target=joinpath(root,"Reference");n=fixture_network(target)
    referencepart=joinpath(target,"reference_partition")
    fixture_state(referencepart,"REFDAY",[6.,-2.,-4.],[5,17],n)
    # Market outputs are from this scenario; partition names differ from REFDAY.
    for (state,inj) in (("DayAhead",[10.,-6.,-4.]),("Redispatch",[14.,-12.,-2.]))
        fixture_state(joinpath(target,"market_a"),state,inj,[5],n)
        fixture_state(joinpath(target,"market_b"),state,inj,[17],n)
    end
    # This external baseline must never be used as the selected market.
    baseline=joinpath(root,"basecase");fixture_network(baseline)
    fixture_state(joinpath(baseline,"source"),"DayAhead",[1000.,-600.,-400.],[5,17],n)
    # Exercise unavailable states and non-identical scenario time coverage.
    extra=joinpath(root,"OnlyDayAhead");fixture_network(extra)
    fixture_state(extra,"REFDAY",[6.,-2.,-4.],[17,42],n)
    fixture_state(extra,"DayAhead",[10.,-6.,-4.],[17,42],n)
    output=joinpath(out,"fixture_map.html")
    build(;kwargs...)=PE.plot_pattern_error_map(root;output_path=output,
        initial_timestep=17,initial_scenario="Reference",chunk_size=1,verbose=false,kwargs...)
    result=build()
    @test result.timesteps==[5,17,42]
    @test result.scenarios==["OnlyDayAhead","Reference"]
    @test any(s.id=="basecase" && occursin("No shifted",s.reason) for s in result.skipped)
    m=PE.JSON3.read(read(result.manifest,String))
    @test m.schemaVersion==4
    @test [s.id for s in m.marketStates]==["Redispatch","DayAhead"]
    @test m.initialMarketState==0
    @test !haskey(m,:sourceDefinition) && !haskey(m.scenarios[1],:source)
    c=PE.CSV.read(result.verification,DataFrame)
    @test nrow(c)==6
    rd=filter(r->r.scenario=="Reference" && r.market_state=="Redispatch",c)
    da=filter(r->r.scenario=="Reference" && r.market_state=="DayAhead",c)
    @test da.nodal_abs_sum_MW==8 .* [5,17]
    @test rd.nodal_abs_sum_MW==20 .* [5,17]
    @test da.nodal_rms_MW≈sqrt(32/3) .* [5,17]
    @test rd.nodal_rms_MW≈sqrt(168/3) .* [5,17]
    @test rd.max_zonal_NP_difference_MW==2 .* [5,17]
    @test all(iszero,c.max_flow_difference_error_MW)
    summary=PE.CSV.read(result.summary,DataFrame)
    @test nrow(summary)==3
    @test only(filter(r->r.scenario=="Reference" && r.market_state=="Redispatch",summary).difference_abs_sum_MWh)==20*(5+17)
    chosen=build(initial_market_state="DA")
    @test PE.JSON3.read(read(chosen.manifest,String)).initialMarketState==1
    only_day_ahead=build(market_states=["DayAhead"])
    @test only(PE.JSON3.read(read(only_day_ahead.manifest,String)).marketStates).id=="DayAhead"
    build()
    good=read(output,String)
    @test_throws ArgumentError build(market_states=[])
    @test_throws Exception build(initial_market_state="invalid")
    @test_throws ArgumentError build(initial_market_state="2DA")
    @test_throws ArgumentError build(initial_line="absent")
    @test_throws ArgumentError build(line_width=2.6)
    @test_throws ErrorException build(timesteps=[99])
    # Both missing delivery-hour coverage and mismatched table coverage fail.
    np=joinpath(target,"market_b","DayAhead_NETINPUT.arrow")
    fp=joinpath(target,"market_b","DayAhead_LINEFLOW.arrow")
    net=DataFrame(POMATWO.Arrow.Table(read(np)));flow=DataFrame(POMATWO.Arrow.Table(read(fp)))
    Arrow.write(np,transform(net,:Time=>ByRow(_->18)=>:Time))
    @test_throws ErrorException build()
    Arrow.write(fp,transform(flow,:Time=>ByRow(_->18)=>:Time))
    @test_throws ErrorException build()
    Arrow.write(np,net);Arrow.write(fp,flow)
    bad=copy(flow);bad.LINEFLOW[1]+=1;Arrow.write(fp,bad)
    @test_throws ErrorException build()
    Arrow.write(fp,flow)
    tp=joinpath(referencepart,"REFDAY_NETINPUT.arrow")
    tnet=DataFrame(POMATWO.Arrow.Table(read(tp)))
    Arrow.write(tp,vcat(tnet,tnet[1:1,:]))
    @test_throws ErrorException build()
    Arrow.write(tp,tnet)
    fixture_state(joinpath(target,"overlap"),"DayAhead",[10.,-6.,-4.],[5],n)
    @test_throws ErrorException build()
    @test read(output,String)==good
    @test isfile(PE.refresh_pattern_error_map(output))
end
