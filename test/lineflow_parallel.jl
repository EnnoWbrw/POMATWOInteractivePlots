using POMATWO, DataFrames, LinearAlgebra, Test
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and maps; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: LineflowMaps
LineflowMaps.BLAS.set_num_threads(1)

@testset "Parallel routes, coincident buses and five hourly observations" begin
    dir=joinpath(WORK,"interactive_lineflow_map","parallel_inputs")
    part=joinpath(dir,"saved");mkpath(part)
    nodes=["a1","a2","b1","b2"]
    lines=["parallel_1","parallel_2","reverse_1","reverse_2","bus_tie_1","bus_tie_2","bus_tie_3"]
    starts=[1,1,4,2,1,1,3];ends=[3,3,2,4,2,2,4]
    B=zeros(length(lines),length(nodes))
    for i in eachindex(lines);B[i,starts[i]]=1;B[i,ends[i]]=-1;end
    H=zeros(length(lines),length(nodes));H[:,1:3]=-(B[:,1:3]/(B'B)[1:3,1:3])
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=nodes,L=lines,DC=["dc_parallel","dc_bus"],Z=["west","east"]),
        node_coords=Dict("a1"=>[8.,50.],"a2"=>[8.,50.],"b1"=>[12.,50.],"b2"=>[12.,50.]),
        nodes_in_zone=Dict("west"=>nodes[1:2],"east"=>nodes[3:4]),
        line_start=Dict(l=>nodes[starts[i]] for (i,l) in enumerate(lines)),line_end=Dict(l=>nodes[ends[i]] for (i,l) in enumerate(lines)),
        dc_start=Dict("dc_parallel"=>"a1","dc_bus"=>"a2"),dc_end=Dict("dc_parallel"=>"b1","dc_bus"=>"a1"),
        acline_capacity=Dict(l=>10. for l in lines),dcline_capacity=Dict("dc_parallel"=>10.,"dc_bus"=>10.),
        ptdf=Dict((l,n)=>H[i,j] for (i,l) in enumerate(lines),(j,n) in enumerate(nodes)))
    JLD2.save_object(joinpath(dir,"params.jld2"),p)
    net=NamedTuple[];flow=NamedTuple[];dc=NamedTuple[]
    for t in 1:5
        factor=t-3.;ac=[-30.,0.,10.,20.]*factor;total=ac+[-1.,-1.,2.,0.]*factor
        for (i,n) in enumerate(nodes);push!(net,(index=n,Time=t,NETINPUT=total[i],ACINJECTION=ac[i]));end
        f=H*ac
        for (i,l) in enumerate(lines);push!(flow,(index=l,Time=t,LINEFLOW=f[i],line_capacity=t==2 ? 20. : 10.));end
        push!(dc,(index="dc_parallel",Time=t,DCLINEFLOW=2factor,line_capacity=10.))
        push!(dc,(index="dc_bus",Time=t,DCLINEFLOW=factor,line_capacity=10.))
    end
    Arrow.write(joinpath(part,"Redispatch_NETINPUT.arrow"),DataFrame(net))
    Arrow.write(joinpath(part,"Redispatch_LINEFLOW.arrow"),DataFrame(flow))
    Arrow.write(joinpath(part,"Redispatch_DCLINEFLOW.arrow"),DataFrame(dc))
    result=plot_lineflow_map(dir;output_path=joinpath(WORK,"interactive_lineflow_map","parallel_fixture.html"),initial_timestep=4,chunk_size=2,verbose=false)
    @test result.timesteps==collect(1:5)
    checks=LineflowMaps.CSV.read(result.verification,DataFrame)
    @test maximum(checks.max_lineflow_error_MW)<1e-10
    @test maximum(checks.max_dc_balance_error_MW)==0
end
