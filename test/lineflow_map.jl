using Test, POMATWO, DataFrames
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and maps; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: LineflowMaps
LineflowMaps.BLAS.set_num_threads(1)

# Synthetic three-node tree: f_A=-ac_alpha, f_B=-ac_alpha-ac_beta.
# A nonzero DC transfer makes NETINPUT differ from ACINJECTION.
function lineflow_fixture(root,id,states;record_dc=true,plant2node=Dict{String,String}())
    dir=joinpath(root,id);mkpath(dir)
    nodes=["alpha","beta","gamma"];lines=["tie_A","tie_B"];zones=["west","east"]
    H=[-1.0 0 0;-1 -1 0]
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=nodes,L=lines,DC=["dc_A"],Z=zones),plant2node=plant2node,
        node_coords=Dict("alpha"=>[-120.0,45.0],"beta"=>[-118.0,43.0],"gamma"=>[-114.0,46.0]),
        nodes_in_zone=Dict("west"=>nodes[1:2],"east"=>nodes[3:3]),
        node2zone=Dict("alpha"=>"west","beta"=>"west","gamma"=>"east"),
        line_start=Dict("tie_A"=>"alpha","tie_B"=>"beta"),
        line_end=Dict("tie_A"=>"beta","tie_B"=>"gamma"),
        dc_start=Dict("dc_A"=>"alpha"),dc_end=Dict("dc_A"=>"gamma"),
        acline_capacity=Dict("tie_A"=>100.0,"tie_B"=>40.0),dcline_capacity=Dict("dc_A"=>20.0),
        ptdf=Dict((l,n)=>H[i,j] for (i,l) in enumerate(lines),(j,n) in enumerate(nodes)))
    JLD2.save_object(joinpath(dir,"params.jld2"),p)
    part=joinpath(dir,"saved_part");mkpath(part)
    for (state,times) in states
        ni=NamedTuple[];flow=NamedTuple[];dc=NamedTuple[]
        for (j,t) in enumerate(times)
            factor=j*(state=="Dispatch" ? -2.0 : 1.0)
            ac=[-10.,6.,4.]*factor;net=[-13.,6.,7.]*factor
            for (i,n) in enumerate(nodes)
                push!(ni,(index=n,Time=t,NETINPUT=net[i],ACINJECTION=ac[i]))
            end
            push!(flow,(index="tie_A",Time=t,LINEFLOW=10.0*factor))
            push!(flow,(index="tie_B",Time=t,LINEFLOW=4.0*factor))
            push!(dc,(index="dc_A",Time=t,DCLINEFLOW=3.0*factor))
        end
        Arrow.write(joinpath(part,state*"_NETINPUT.arrow"),DataFrame(ni))
        Arrow.write(joinpath(part,state*"_LINEFLOW.arrow"),DataFrame(flow))
        record_dc && Arrow.write(joinpath(part,state*"_DCLINEFLOW.arrow"),DataFrame(dc))
    end
    return part
end

@testset "TwoDayAhead reference-day flows and line capacities" begin
    mkpath(joinpath(WORK,"interactive_lineflow_map"))
    root=mktempdir(joinpath(WORK,"interactive_lineflow_map");prefix="fixture_refday_")
    a=lineflow_fixture(root,"override",Dict("TwoDayAhead"=>[5,17],"Auction"=>[5,17]))
    b=lineflow_fixture(root,"ordinary",Dict("TwoDayAhead"=>[5,17]))
    c=lineflow_fixture(root,"reference only",Dict("REFDAY"=>[5,17]);record_dc=false)
    d=lineflow_fixture(root,"empty reference",Dict("TwoDayAhead"=>[5,17]))
    readtable(path)=DataFrame(POMATWO.Arrow.Table(read(path)))
    refnet=select(readtable(joinpath(a,"TwoDayAhead_NETINPUT.arrow")),:index,:Time,:ACINJECTION)
    refnet.ACINJECTION .*= 3
    refflow=readtable(joinpath(a,"TwoDayAhead_LINEFLOW.arrow"));refflow.LINEFLOW .*= 3
    Arrow.write(joinpath(a,"REFDAY_NETINPUT.arrow"),refnet)
    Arrow.write(joinpath(a,"REFDAY_LINEFLOW.arrow"),refflow)
    cnet=select(readtable(joinpath(c,"REFDAY_NETINPUT.arrow")),:index,:Time,:ACINJECTION)
    Arrow.write(joinpath(c,"REFDAY_NETINPUT.arrow"),cnet)
    Arrow.write(joinpath(d,"REFDAY_LINEFLOW.arrow"),DataFrame(index=String[],Time=Int[],LINEFLOW=Float64[]))
    bflow=readtable(joinpath(b,"TwoDayAhead_LINEFLOW.arrow"))
    bflow.line_capacity=[80.,30.,81.,31.]
    Arrow.write(joinpath(b,"TwoDayAhead_LINEFLOW.arrow"),bflow)
    bdc=readtable(joinpath(b,"TwoDayAhead_DCLINEFLOW.arrow"));bdc.line_capacity=fill(25.,nrow(bdc))
    Arrow.write(joinpath(b,"TwoDayAhead_DCLINEFLOW.arrow"),bdc)

    found=discover_lineflow_states(root;market_states=["TwoDayAhead"])
    @test length(found.scenarios)==4
    @test all(only(s.states).id=="TwoDayAhead" for s in found.scenarios)
    network=LineflowMaps._lf_network(POMATWO.load_object(joinpath(dirname(a),"params.jld2")))
    frame(part,state,t=5)=LineflowMaps._lf_frame(LineflowMaps._lf_read_part(part,state,nothing),t,network,"fixture",state;atol=1e-6,rtol=0.0)
    ref,check=frame(a,"TwoDayAhead")
    @test ref.lineFlow==[30.,12.]
    @test ref.acInjection==[-30.,18.,12.]
    @test ref.netInput===nothing
    @test ref.dcFlow===nothing # Do not mix in the ordinary TwoDayAhead DC flows.
    @test ref.lineFlowSource=="REFDAY_LINEFLOW"
    @test check.max_lineflow_error_MW==0
    @test ismissing(check.max_dc_balance_error_MW)
    @test !check.netinput_values_available
    @test ref.lineCapacity===nothing # Uses scenario capacities [100, 40].
    @test first(frame(a,"Auction")).lineFlow==[10.,4.]
    @test first(frame(c,"TwoDayAhead")).lineFlow==[10.,4.]
    @test first(frame(d,"TwoDayAhead")).lineFlowSource=="TwoDayAhead_LINEFLOW"
    @test first(frame(b,"TwoDayAhead")).lineCapacity==[80.,30.]
    @test first(frame(b,"TwoDayAhead",17)).lineCapacity==[81.,31.]
    @test first(frame(b,"TwoDayAhead")).dcCapacity==[25.]
    @test isempty(LineflowMaps._lf_read_part(a,"TwoDayAhead",Set([99])).times)

    output=joinpath(WORK,"interactive_lineflow_map","fixture_refday_map.html")
    result=plot_lineflow_map(root;output_path=output,initial_market_state="TwoDayAhead",initial_scenario="override",chunk_size=1,verbose=false)
    @test result.market_states==["Auction","TwoDayAhead"]
    manifest=LineflowMaps.JSON3.read(read(result.manifest,String))
    @test manifest.scenarios[1].lineCapacity==[100.,40.]
    @test manifest.scenarios[1].dcCapacity==[20.]
    checks=LineflowMaps.CSV.read(result.verification,DataFrame)
    @test nrow(checks)==10
    @test count(==("REFDAY_LINEFLOW"),checks.lineflow_source)==4
    @test all(iszero,checks.max_lineflow_error_MW)
    blocks=collect(eachmatch(r"<script type=\"application/octet-stream\" id=\"[^\"]+\">([^<]+)</script>",read(output,String)))
    headers=map(blocks) do m
        io=IOBuffer(transcode(LineflowMaps.CodecZlib.GzipDecompressor,LineflowMaps.base64decode(m[1])))
        len=Int(ltoh(read(io,UInt32)))
        only(LineflowMaps.JSON3.read(String(read(io,len))).frames)
    end
    @test count(f->!f.netInputAvailable,headers)==4
    @test count(f->f.lineCapacity!==nothing,headers)==2
    bad=copy(refflow);bad.LINEFLOW[1]+=1
    Arrow.write(joinpath(a,"REFDAY_LINEFLOW.arrow"),bad)
    @test_throws ErrorException frame(a,"TwoDayAhead")
    Arrow.write(joinpath(a,"REFDAY_LINEFLOW.arrow"),refflow)
end

@testset "Reusable market-state lineflow map" begin
    mkpath(joinpath(WORK,"interactive_lineflow_map"))
    root=mktempdir(joinpath(WORK,"interactive_lineflow_map");prefix="fixture_")
    a=lineflow_fixture(root,"case A",Dict("Auction"=>[5,17],"Dispatch"=>[17]))
    b=lineflow_fixture(root,"case B",Dict("Auction"=>[17,42]);record_dc=false)
    Arrow.write(joinpath(a,"Diagnostic_NETINPUT.arrow"),DataFrame(index=["alpha"],Time=[5],ACINJECTION=[0.0]))
    mkpath(joinpath(root,"unrelated"))
    output=joinpath(WORK,"interactive_lineflow_map","fixture_map.html")
    result=plot_lineflow_map(root;output_path=output,chunk_size=1,initial_timestep=17,verbose=false)
    @test result.scenarios==["case A","case B"]
    @test result.market_states==["Auction","Dispatch"]
    @test result.timesteps==[5,17,42]
    @test length(result.skipped)==2
    manifest=LineflowMaps.JSON3.read(read(result.manifest,String))
    @test [l.id for l in manifest.lines]==["tie_A","tie_B"]
    @test length(manifest.series)==3
    @test !hasproperty(manifest,:components)
    checks=LineflowMaps.CSV.read(result.verification,DataFrame)
    @test nrow(checks)==5
    @test all(iszero,checks.max_lineflow_error_MW)
    @test all(iszero,skipmissing(checks.max_dc_balance_error_MW))
    @test count(ismissing,checks.max_dc_balance_error_MW)==2
    @test all(>(0),checks.max_NETINPUT_ACINJECTION_difference_MW)
    text=read(output,String)
    blocks=collect(eachmatch(r"<script type=\"application/octet-stream\" id=\"[^\"]+\">([^<]+)</script>",text))
    decoded=map(blocks) do m
        raw=transcode(LineflowMaps.CodecZlib.GzipDecompressor,LineflowMaps.base64decode(m[1]))
        io=IOBuffer(raw);len=Int(ltoh(read(io,UInt32)))
        f=LineflowMaps.JSON3.read(String(read(io,len))).frames[1]
        seek(io,8*cld(4+len,8));values=reinterpret(Float64,ltoh.(reinterpret(UInt64,read(io))))
        unpack(spec)=spec===nothing ? Float64[] : collect(values[Int(spec[1])+1:Int(spec[1])+Int(spec[2])])
        (;net=unpack(f.netInput),ac=unpack(f.acInjection),flow=unpack(f.lineFlow),dcAvailable=f.dcAvailable)
    end
    @test decoded[1].net==[-13.,6.,7.]
    @test decoded[1].ac==[-10.,6.,4.]
    @test decoded[1].flow==[10.,4.]
    @test count(!f.dcAvailable for f in decoded)==2
    @test_throws ErrorException discover_lineflow_states(root;market_states=["Diagnostic"])
    @test_throws ErrorException plot_lineflow_map(root;output_path=output,timesteps=[99],verbose=false)
    @test_throws ArgumentError plot_lineflow_map(root;output_path=output,initial_line="absent",verbose=false)
    @test_throws ArgumentError plot_lineflow_map(root;output_path=output,initial_scenario="case B",initial_market_state="Dispatch",verbose=false)
    flowpath=joinpath(a,"Auction_LINEFLOW.arrow")
    good=DataFrame(POMATWO.Arrow.Table(read(flowpath)));bad=copy(good);bad.LINEFLOW[1]+=1
    Arrow.write(flowpath,bad)
    @test_throws ErrorException plot_lineflow_map(root;output_path=output,verbose=false)
    @test read(output,String)==text
    Arrow.write(flowpath,good)
    dcpath=joinpath(a,"Auction_DCLINEFLOW.arrow")
    dcgood=DataFrame(POMATWO.Arrow.Table(read(dcpath)));dcbad=copy(dcgood);dcbad.DCLINEFLOW[1]+=1
    Arrow.write(dcpath,dcbad)
    @test_throws ErrorException plot_lineflow_map(root;output_path=output,verbose=false)
    Arrow.write(dcpath,dcgood)
    netpath=joinpath(a,"Auction_NETINPUT.arrow")
    netgood=DataFrame(POMATWO.Arrow.Table(read(netpath)))
    Arrow.write(netpath,vcat(netgood,netgood[1:1,:]))
    @test_throws ErrorException plot_lineflow_map(root;output_path=output,verbose=false)
    Arrow.write(netpath,netgood)
    mv(flowpath,flowpath*".saved")
    @test_throws ErrorException discover_lineflow_states(root)
    mv(flowpath*".saved",flowpath)
    @test isfile(refresh_lineflow_map(output))
end

@testset "Net nodal redispatch and scenario subsets" begin
    mkpath(joinpath(WORK,"interactive_lineflow_map"))
    root=mktempdir(joinpath(WORK,"interactive_lineflow_map");prefix="fixture_redispatch_")
    plants=Dict("unit_1"=>"alpha","unit_2"=>"alpha","store"=>"gamma")
    a=lineflow_fixture(root,"case A",Dict("DayAhead"=>[5,17],"Redispatch"=>[5,17]);plant2node=plants)
    lineflow_fixture(root,"case B",Dict("DayAhead"=>[5,17],"Redispatch"=>[5,17]);plant2node=plants)
    # Upward = GEN_UP + CHARGE_DOWN, downward = GEN_DOWN + CHARGE_UP. Time 17 records no measures.
    good=DataFrame(index=repeat(["unit_1","unit_2","store"],2),Time=repeat([5,17],inner=3),
        GEN_UP=[3.,0,0,0,0,0],GEN_DOWN=[0.,1,0,0,0,0],CHARGE_UP=[0,0,2.,0,0,0],CHARGE_DOWN=[0,0,.5,0,0,0],
        GEN_REDISP=zeros(6),CU_REDISP=zeros(Int,6),max_up=zeros(6))
    rdpath=joinpath(a,"Redispatch_REDISP.arrow");Arrow.write(rdpath,good)
    network=LineflowMaps._lf_network(POMATWO.load_object(joinpath(dirname(a),"params.jld2")))
    p=POMATWO.load_object(joinpath(dirname(a),"params.jld2"))
    rd=LineflowMaps._lf_redispatch(dirname(a),network,p,nothing;atol=1e-6)
    @test sort!(collect(keys(rd)))==[5,17]
    @test LineflowMaps._lf_redispatch_vectors(rd,5,3)==([3.,0,.5],[1.,0,2])
    @test LineflowMaps._lf_redispatch_vectors(rd,17,3)==(zeros(3),zeros(3))
    @test LineflowMaps._lf_redispatch_vectors(rd,99,3)==(nothing,nothing)
    @test LineflowMaps._lf_redispatch(joinpath(root,"case B"),network,p,nothing;atol=1e-6)===nothing
    @test sort!(collect(keys(LineflowMaps._lf_redispatch(dirname(a),network,p,Set([17]);atol=1e-6))))==[17]

    output=joinpath(WORK,"interactive_lineflow_map","fixture_redispatch_map.html")
    result=plot_lineflow_map(root;output_path=output,chunk_size=1,verbose=false)
    @test result.market_states==["DayAhead","Redispatch"]
    manifest=LineflowMaps.JSON3.read(read(result.manifest,String))
    @test [s.redispatch for s in manifest.scenarios]==[true,false]
    checks=LineflowMaps.CSV.read(result.verification,DataFrame)
    @test count(checks.redispatch_values_available)==4 # Both states of case A.
    residual=Dict(r.Time=>r.max_redispatch_netinput_residual_MW for r in eachrow(checks) if r.scenario=="case A" && r.market_state=="Redispatch")
    @test residual[5]≈2.0 && residual[17]==0.0 # Equal NETINPUT in both states: residual is the net redispatch.
    @test all(ismissing,checks.max_redispatch_netinput_residual_MW[checks.market_state.=="DayAhead"])
    headers=map(collect(eachmatch(r"<script type=\"application/octet-stream\" id=\"[^\"]+\">([^<]+)</script>",read(output,String)))) do m
        raw=transcode(LineflowMaps.CodecZlib.GzipDecompressor,LineflowMaps.base64decode(m[1]))
        io=IOBuffer(raw);len=Int(ltoh(read(io,UInt32)))
        f=only(LineflowMaps.JSON3.read(String(read(io,len))).frames)
        seek(io,8*cld(4+len,8));values=reinterpret(Float64,ltoh.(reinterpret(UInt64,read(io))))
        unpack(spec)=spec===nothing ? nothing : collect(values[Int(spec[1])+1:Int(spec[1])+Int(spec[2])])
        (;f.time,f.redispatchAvailable,up=unpack(f.redispatchUp),down=unpack(f.redispatchDown))
    end
    @test count(h->h.redispatchAvailable,headers)==4
    @test any(h->h.time==5 && h.up==[3.,0,.5] && h.down==[1.,0,2],headers)
    @test any(h->h.time==17 && h.redispatchAvailable && h.up===nothing,headers) # Zero vectors are not embedded.
    html=read(output,String)
    @test occursin("id=\"reference\"",html) && occursin("value=\"redispatch\"",html)
    @test occursin("id=\"line-width\"",html) && occursin("densityScale",html)
    thin=plot_lineflow_map(root;output_path=output,line_width=0.6,verbose=false)
    @test LineflowMaps.JSON3.read(read(thin.manifest,String)).lineWidth==0.6
    for value in (0.1,3,NaN)
        @test_throws ArgumentError plot_lineflow_map(root;output_path=output,line_width=value,verbose=false)
    end

    subset=plot_lineflow_map(root;output_path=output,scenarios=["case B"],verbose=false)
    @test subset.scenarios==["case B"]
    @test_throws ArgumentError plot_lineflow_map(root;output_path=output,scenarios=["absent"],verbose=false)
    for (column,value) in ((:index,["unit_1","unit_2","unknown","unit_1","unit_2","store"]), # Unknown plant.
                           (:GEN_UP,[3.,0,0,-1,0,0]), # Negative measure.
                           (:index,["unit_1","unit_1","store","unit_1","unit_2","store"])) # Duplicate plant.
        bad=copy(good);bad[!,column]=value;Arrow.write(rdpath,bad)
        @test_throws ErrorException plot_lineflow_map(root;output_path=output,verbose=false)
    end
    Arrow.write(rdpath,select(good,Not(:CHARGE_UP)))
    @test_throws ErrorException plot_lineflow_map(root;output_path=output,verbose=false)
    Arrow.write(rdpath,good)
end
