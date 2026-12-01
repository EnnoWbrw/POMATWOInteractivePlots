using Test, POMATWO, DataFrames
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and maps; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: ShiftF0Maps

# This fixture is synthetic, with arbitrary IDs and a different geographic extent.
# No original result file is changed by these tests.
function fixture_scenario(root,id,times;dynamic=false)
    dir=joinpath(root,id);mkpath(dir)
    nodes=["alpha","beta","gamma"];line="tie_A";zones=["west","east"]
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=nodes,L=[line],Z=zones),
        node_coords=Dict("alpha"=>[-120.0,45.0],"beta"=>[-118.0,43.0],"gamma"=>[-114.0,46.0]),
        nodes_in_zone=Dict("west"=>nodes[1:2],"east"=>nodes[3:3]),
        node2zone=Dict("alpha"=>"west","beta"=>"west","gamma"=>"east"),
        line_start=Dict(line=>"alpha"),line_end=Dict(line=>"gamma"),
        acline_capacity=Dict(line=>100.0),
        ptdf=Dict((line,"alpha")=>.5,(line,"beta")=>-.25,(line,"gamma")=>0.0))
    for (n,load) in zip(nodes,[10.0,20.0,15.0]);p.nodal_load[n]=POMATWO.FixedProfile(load);end
    JLD2.save_object(joinpath(dir,"params.jld2"),p)
    part=joinpath(dir,"saved_part");mkpath(part)
    ni=NamedTuple[];shift=NamedTuple[];flow=NamedTuple[];ram=NamedTuple[];bil=NamedTuple[]
    for (j,t) in enumerate(times)
        ref=j==1 ? [-20.0,8.0,12.0] : [-6.0,2.0,4.0]
        delta=j==1 ? [4.0,-1.0,-3.0] : [-2.0,3.0,-1.0];final=ref-delta
        # Independent, explicit two-node zonal weighting for this fixture.
        w=abs.([10.,20.,15.]-final)+[10.,20.,15.]
        # POMATWO.zonal_ptdf rounds its product to four decimal places.
        z=dynamic ? round((.5*w[1]-.25*w[2])/(w[1]+w[2]);digits=4) : .125
        f0=-((.5-z)*final[1]+(-.25-z)*final[2])
        for i in eachindex(nodes)
            push!(ni,(index=nodes[i],Time=t,ACINJECTION_REF=ref[i],ACINJECTION=final[i]))
            push!(shift,(node=nodes[i],Time=t,component="custom_stage",delta=delta[i]))
        end
        push!(shift,(node="west",Time=t,component="np_relax",delta=9.0))
        push!(flow,(index=line,Time=t,LINEFLOW=.5*final[1]-.25*final[2]))
        push!(ram,(index=line,Time=t,F0=f0,RAM_POS=0.0,RAM_NEG=-100.0,fmax=100.0))
        push!(bil,(From="west",To="east",Time=t,BIL_EXCHANGE=0.0))
    end
    for (file,rows) in [("REFDAY_NETINPUT.arrow",ni),("REFDAY_SHIFT.arrow",shift),
            ("REFDAY_LINEFLOW.arrow",flow),("DayAhead_RAM.arrow",ram),("DayAhead_BIL_EXCHANGE.arrow",bil)]
        Arrow.write(joinpath(part,file),DataFrame(rows))
    end
    return part
end

@testset "Reusable REFDAY map" begin
    mkpath(joinpath(WORK,"interactive_f0_map"))
    root=mktempdir(joinpath(WORK,"interactive_f0_map");prefix="fixture_")
    a=fixture_scenario(root,"method A",[5,17]);b=fixture_scenario(root,"method B",[17,42];dynamic=true)
    mkpath(joinpath(root,"unrelated"))
    strategies=Dict("method A"=>POMATWO.FlatGSK(),"method B"=>POMATWO.GenLoadGSK())
    output=joinpath(WORK,"interactive_f0_map","fixture_map.html")
    result=plot_shift_f0_map(root;market_gsk=strategies,output_path=output,chunk_size=1,initial_timestep=17,verbose=false)
    @test result.scenarios==["method A","method B"]
    @test result.timesteps==[5,17,42]
    @test only(result.skipped).id=="unrelated"
    manifest=ShiftF0Maps.JSON3.read(read(result.manifest,String))
    @test only(manifest.lines).id=="tie_A"
    @test [c.id for c in manifest.components]==["total","custom_stage"]
    @test manifest.scenarios[2].residualWeights===nothing # time-dependent weights are in frames
    text=read(output,String)
    blocks=collect(eachmatch(r"<script type=\"application/octet-stream\" id=\"[^\"]+\">([^<]+)</script>",text))
    decoded=map(blocks) do m
        raw=transcode(ShiftF0Maps.CodecZlib.GzipDecompressor,ShiftF0Maps.base64decode(m[1]))
        io=IOBuffer(raw);headerlength=Int(ltoh(read(io,UInt32)))
        f=ShiftF0Maps.JSON3.read(String(read(io,headerlength))).frames[1]
        seek(io,8*cld(4+headerlength,8));values=reinterpret(Float64,ltoh.(reinterpret(UInt64,read(io))))
        spec=f.residualWeights;weights=spec===nothing ? nothing : collect(values[Int(spec[1])+1:Int(spec[1])+Int(spec[2])])
        (;npRelaxAbs=f.npRelaxAbs,binding=f.binding,residualWeights=weights)
    end
    @test all(f.npRelaxAbs==9.0 for f in decoded)
    @test decoded[3].residualWeights!=decoded[4].residualWeights
    @test all(only(f.binding)==2 for f in decoded)
    @test_throws ErrorException plot_shift_f0_map(root;market_gsk=POMATWO.FlatGSK(),output_path=output,verbose=false)
    @test read(output,String)==text # failed verification never replaces the existing HTML
    @test_throws ArgumentError plot_shift_f0_map(root;market_gsk=strategies,output_path=output,initial_line="absent",verbose=false)
    @test_throws ArgumentError plot_shift_f0_map(root;market_gsk=strategies,output_path=output,line_width=0.2,verbose=false)
    @test_throws ErrorException plot_shift_f0_map(root;market_gsk=strategies,output_path=output,timesteps=[99],verbose=false)
    bad=POMATWO.Arrow.Table(read(joinpath(a,"REFDAY_NETINPUT.arrow"))) |> DataFrame
    Arrow.write(joinpath(a,"REFDAY_NETINPUT.arrow"),vcat(bad,bad[1:1,:]))
    @test_throws ErrorException plot_shift_f0_map(root;market_gsk=strategies,output_path=output,verbose=false)
    Arrow.write(joinpath(a,"REFDAY_NETINPUT.arrow"),bad)
    mv(joinpath(b,"REFDAY_NETINPUT.arrow"),joinpath(b,"REFDAY_NETINPUT.saved"))
    @test_throws ErrorException discover_shift_scenarios(root)
    @test isfile(refresh_shift_f0_map(output))
end
