using Test, POMATWO, DataFrames, CSV
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and maps; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: LineflowMaps, RAMPriceMaps
LineflowMaps.BLAS.set_num_threads(1)

@testset "Line metric fixture with reversals, gaps and capacity changes" begin
    root=joinpath(WORK,"interactive_lineflow_map","metric_inputs")
    for (id,known) in [("signed",true),("unknown capacity",false)]
        dir=joinpath(root,id);part=joinpath(dir,"saved");mkpath(part)
        nodes=["alpha","beta","gamma"];lines=["tie_A","tie_B"]
        p=POMATWO.Parameters(sets=POMATWO.Sets(N=nodes,L=lines,DC=["dc_A"],Z=["west","east"]),
            node_coords=Dict("alpha"=>[-120.,45.],"beta"=>[-118.,43.],"gamma"=>[-114.,46.]),
            nodes_in_zone=Dict("west"=>nodes[1:2],"east"=>nodes[3:3]),
            line_start=Dict("tie_A"=>"alpha","tie_B"=>"beta"),line_end=Dict("tie_A"=>"beta","tie_B"=>"gamma"),
            dc_start=Dict("dc_A"=>"alpha"),dc_end=Dict("dc_A"=>"gamma"),
            acline_capacity=known ? Dict("tie_A"=>100.,"tie_B"=>40.) : Dict{String,Float64}(),
            dcline_capacity=known ? Dict("dc_A"=>20.) : Dict{String,Float64}(),
            ptdf=Dict((l,n)=>[-1. 0 0;-1 -1 0][i,j] for (i,l) in enumerate(lines),(j,n) in enumerate(nodes)))
        JLD2.save_object(joinpath(dir,"params.jld2"),p)
        net=NamedTuple[];flow=NamedTuple[];dc=NamedTuple[]
        for (j,(t,k)) in enumerate(zip([5,17,42,99],[-1.,0.,1.,2.]))
            for (n,a,b) in zip(nodes,[-10.,6.,4.],[-13.,6.,7.]);push!(net,(index=n,Time=t,NETINPUT=b*k,ACINJECTION=a*k));end
            for (i,l) in enumerate(lines)
                row=(index=l,Time=t,LINEFLOW=[10.,4.][i]*k)
                push!(flow,known ? merge(row,(line_capacity=i==1 ? 10. : [0.,missing,4.,8.][j],)) : row)
            end
            push!(dc,(index="dc_A",Time=t,DCLINEFLOW=3*k,line_capacity=j==4 ? 6. : 3.))
        end
        Arrow.write(joinpath(part,"Dispatch_NETINPUT.arrow"),DataFrame(net))
        Arrow.write(joinpath(part,"Dispatch_LINEFLOW.arrow"),DataFrame(flow))
        known && Arrow.write(joinpath(part,"Dispatch_DCLINEFLOW.arrow"),DataFrame(dc))
    end
    output=joinpath(WORK,"interactive_lineflow_map","metrics_fixture.html")
    result=plot_lineflow_map(root;output_path=output,interval_hours=.5,chunk_size=1,initial_timestep=5,verbose=false)
    @test result.timesteps==[5,17,42,99]
    manifest=LineflowMaps.JSON3.read(read(result.manifest,String))
    @test manifest.intervalHours==.5
    @test length(manifest.scenarios)==2
    for value in (0.,-1.,Inf,NaN)
        @test_throws ArgumentError plot_lineflow_map(root;output_path=output,interval_hours=value,verbose=false)
    end
end

@testset "RAM binding input and scenario-comparison fixture" begin
    root=joinpath(WORK,"interactive_ram_price_map","comparison_inputs")
    bindings=NamedTuple[]
    for id in ["case A","case B"]
        dir=joinpath(root,id);part=joinpath(dir,"saved");mkpath(part)
        p=POMATWO.Parameters(sets=POMATWO.Sets(N=["left","right"],L=["tie_A","tie_B"],Z=["west","east"]),
            node_coords=Dict("left"=>[8.,50.],"right"=>[12.,50.]),nodes_in_zone=Dict("west"=>["left"],"east"=>["right"]),
            line_start=Dict(l=>"left" for l in ["tie_A","tie_B"]),line_end=Dict(l=>"right" for l in ["tie_A","tie_B"]),
            ptdf=Dict((l,n)=>(n=="left" ? -1. : 0.) for l in ["tie_A","tie_B"],n in ["left","right"]))
        JLD2.save_object(joinpath(dir,"params.jld2"),p)
        times=id=="case A" ? [3,9] : [9,15];ids=id=="case A" ? ["tie_A","tie_B"] : ["tie_B"]
        ram=NamedTuple[];price=NamedTuple[]
        for (j,t) in enumerate(times)
            cap=id=="case A" ? 100.0*j : 100.0*(j+1)
            for l in ids
                f0=id=="case A" ? (l=="tie_A" ? [20.,50.][j] : [-20.,100.][j]) : [20.,50.][j]
                push!(ram,(index=l,Time=t,RAM_POS=cap-f0,RAM_NEG=-cap-f0,F0=f0,fmax=cap,FRM=0.,minRAM=.1))
                for direction in ["pos","neg"]
                    active=id=="case A" ? ((t==3&&l=="tie_A"&&direction=="pos")||(t==9&&l=="tie_B"&&direction=="neg")) : t==9&&direction=="pos"
                    push!(bindings,(scenario=id,Time=t,line=l,direction,binding=active,ram=direction=="pos" ? cap-f0 : -cap-f0))
                end
            end
            for (z,v) in zip(["west","east"],id=="case A" ? (j==1 ? [-20.,0.] : [80.,100.]) : (j==1 ? [50.,60.] : [200.,220.]))
                push!(price,(Zone=z,Time=t,MarketBalance=v))
            end
        end
        Arrow.write(joinpath(part,"DayAhead_RAM.arrow"),DataFrame(ram))
        Arrow.write(joinpath(part,"DayAhead_ZonalMarketBalance.arrow"),DataFrame(price))
    end
    data=DataFrame(bindings);CSV.write(joinpath(root,"binding_ram.csv"),data)
    output=joinpath(WORK,"interactive_ram_price_map","comparison_fixture.html")
    result=plot_ram_price_map(root;output_path=output,verbose=false)
    m=RAMPriceMaps.JSON3.read(read(result.manifest,String))
    @test all(s.binding for s in m.scenarios)
    @test [s.bindingCount for s in m.scenarios]==[2,1]
    @test endswith(m.bindingDataSource,"binding_ram.csv")
    @test m.times==[3,9,15]
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,binding_data=select(data,Not(:scenario)),verbose=false)
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,binding_data=vcat(data,data[1:1,:]),verbose=false)
    bad=copy(data);bad.ram[1]+=1
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,binding_data=bad,verbose=false)
    @test_throws ArgumentError plot_ram_price_map(root;output_path=output,ram_quantile=0,verbose=false)
end
