using Test, POMATWO, DataFrames
using Arrow, JLD2
const WORK=mktempdir() # Fixtures and maps; removed when the test process exits.
using POMATWOInteractivePlots
using POMATWOInteractivePlots: RAMPriceMaps

@testset "RAM/price extraction, directions and invalid inputs" begin
    out=joinpath(WORK,"interactive_ram_price_map");mkpath(out)
    root=mktempdir(out;prefix="fixture_");scenario=joinpath(root,"case A");mkpath(scenario)
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=["a","b"],L=["tie"],Z=["west","east"]),
        node_coords=Dict("a"=>[8.,50.],"b"=>[12.,50.]),nodes_in_zone=Dict("west"=>["a"],"east"=>["b"]),
        line_start=Dict("tie"=>"a"),line_end=Dict("tie"=>"b"),ptdf=Dict(("tie","a")=>-1.,("tie","b")=>0.))
    JLD2.save_object(joinpath(scenario,"params.jld2"),p)
    part=joinpath(scenario,"part");mkpath(part)
    # Unequal capacities make mean(hourly RAM/capacity) different from
    # mean(RAM)/mean(capacity). Nonconsecutive timesteps exercise gap counting.
    ram=DataFrame(index=["tie","tie"],Time=[3,9],RAM_POS=[80.,160.],RAM_NEG=[-100.,-320.],
        F0=[10.,80.],fmax=[100.,300.],FRM=[.1,.2],minRAM=[.1,.1])
    price=DataFrame(Zone=["west","east","west","east"],Time=[3,3,9,9],MarketBalance=[-20.,0.,80.,100.])
    rp=joinpath(part,"DayAhead_RAM.arrow");pp=joinpath(part,"DayAhead_ZonalMarketBalance.arrow")
    Arrow.write(rp,ram);Arrow.write(pp,price)
    output=joinpath(out,"fixture_map.html")
    result=plot_ram_price_map(root;output_path=output,initial_timestep=3,verbose=false)
    d=RAMPriceMaps.JSON3.read(read(result.manifest,String))
    @test d.times==[3,9]
    @test only(d.lines).positiveFrom==1
    @test only(d.lines).positiveTo==0
    @test only(d.scenarios).means.positive==[120.]
    @test only(d.scenarios).means.negative==[210.]
    @test only(d.scenarios).means.price==[50.,30.] # zones sorted east,west
    @test d.scales.priceMin == -20.
    @test d.scales.ramMW == 320.
    @test d.scales.ramPct ≈ 100*320/300
    checks=RAMPriceMaps.CSV.read(result.verification,DataFrame)
    @test checks.timesteps==[2]
    @test checks.max_ram_pos_error_MW==[0.]
    @test checks.max_ram_neg_error_MW==[0.]
    html=read(output,String)
    @test occursin("id=\"line-width\"",html) && occursin("densityScale",html)
    block=match(r"<script type=\"application/octet-stream\" id=\"ram-block-1\">([^<]+)</script>",html)[1]
    vals=reinterpret(Float64,transcode(RAMPriceMaps.CodecZlib.GzipDecompressor,RAMPriceMaps.base64decode(block)))
    @test vals==[80.,160.,100.,320.,100.,300.,0.,-20.,100.,80.]
    # Supports one scenario folder and filtering independently of parent discovery.
    sub=plot_ram_price_map(scenario;output_path=joinpath(out,"fixture_subset.html"),start=9,stop=9,verbose=false)
    @test RAMPriceMaps.JSON3.read(read(sub.manifest,String)).times==[9]
    sparse=plot_ram_price_map(scenario;output_path=joinpath(out,"fixture_sparse.html"),timesteps=[9],verbose=false)
    @test RAMPriceMaps.JSON3.read(read(sparse.manifest,String)).times==[9]
    @test_throws ArgumentError plot_ram_price_map(root;output_path=output,timesteps=Int[],verbose=false)
    @test_throws ArgumentError plot_ram_price_map(root;output_path=output,line_width=3,verbose=false)
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,timesteps=[999],verbose=false)
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,start=9,stop=3,verbose=false)
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,initial_timestep=4,verbose=false)
    bad=copy(ram);bad.RAM_POS[1]+=1;Arrow.write(rp,bad)
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,verbose=false)
    @test read(output,String)==html
    Arrow.write(rp,ram)
    Arrow.write(pp,price[1:3,:])
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,verbose=false)
    Arrow.write(pp,vcat(price,price[1:1,:]))
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,verbose=false)
    Arrow.write(pp,price)
    Arrow.write(rp,vcat(ram,ram[1:1,:]))
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,verbose=false)
    Arrow.write(rp,ram)
    @test read(output,String)==html
end

@testset "CCM (SHC/AHC) RAM identity with F_UAF and minRAM floor" begin
    out=joinpath(WORK,"interactive_ram_price_map");mkpath(out)
    root=mktempdir(out;prefix="ccm_fixture_")
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=["a","b"],L=["tie"],Z=["west","east"]),
        node_coords=Dict("a"=>[8.,50.],"b"=>[12.,50.]),nodes_in_zone=Dict("west"=>["a"],"east"=>["b"]),
        line_start=Dict("tie"=>"a"),line_end=Dict("tie"=>"b"),ptdf=Dict(("tie","a")=>-1.,("tie","b")=>0.))
    price=DataFrame(Zone=["west","east","west","east"],Time=[1,1,2,2],MarketBalance=[10.,20.,30.,40.])
    # t=1: positive bound from minRAM-F_UAF (220), negative from the floor (-20).
    # t=2: positive bound from (1-FRM)fmax-F0 (120), negative from -minRAM-F_UAF (-80).
    ccm=DataFrame(index=["tie","tie"],Time=[1,2],RAM_POS=[220.,120.],RAM_NEG=[-20.,-80.],
        F0=[-105.,-30.],fmax=[100.,100.],FRM=[0.,.1],minRAM=[.7,.7],F0_ALL=[45.,-40.],
        F_UAF=[-150.,10.],AMR_POS=[15.,0.],AMR_NEG=[25.,20.],minRAM_floor=[.2,.2])
    # Legacy rows carry the same schema with NaN CCM columns.
    legacy=DataFrame(index=["tie","tie"],Time=[1,2],RAM_POS=[80.,80.],RAM_NEG=[-100.,-100.],
        F0=[10.,10.],fmax=[100.,100.],FRM=[.1,.1],minRAM=[.7,.7],F0_ALL=fill(NaN,2),
        F_UAF=fill(NaN,2),AMR_POS=fill(NaN,2),AMR_NEG=fill(NaN,2),minRAM_floor=fill(NaN,2))
    for (name,ram) in ("ccm"=>ccm,"legacy"=>legacy)
        dir=joinpath(root,name);mkpath(dir);JLD2.save_object(joinpath(dir,"params.jld2"),p)
        Arrow.write(joinpath(dir,"DayAhead_RAM.arrow"),ram)
        Arrow.write(joinpath(dir,"DayAhead_ZonalMarketBalance.arrow"),price)
    end
    output=joinpath(out,"ccm_fixture_map.html")
    result=plot_ram_price_map(root;output_path=output,binding_data=nothing,verbose=false)
    checks=RAMPriceMaps.CSV.read(result.verification,DataFrame)
    @test checks.scenario==["ccm","legacy"]
    @test checks.max_ram_pos_error_MW==[0.,0.]
    @test checks.max_ram_neg_error_MW==[0.,0.]
    # A CCM RAM that only satisfies the legacy rule must still be rejected.
    bad=copy(ccm);bad.RAM_POS[1]=205.;Arrow.write(joinpath(root,"ccm","DayAhead_RAM.arrow"),bad)
    @test_throws ErrorException plot_ram_price_map(root;output_path=output,binding_data=nothing,verbose=false)
end

@testset "Price-label centres for arbitrary and unrepresented zones" begin
    out=joinpath(WORK,"interactive_ram_price_map");mkpath(out)
    root=mktempdir(out;prefix="label_fixture_")
    nodes=["a","b","c"];zones=["district","coast","unmapped"]
    p=POMATWO.Parameters(sets=POMATWO.Sets(N=nodes,L=["tie"],Z=zones),
        node_coords=Dict("a"=>[4.,46.],"b"=>[8.,50.],"c"=>[18.,56.]),
        nodes_in_zone=Dict("district"=>["a","b"],"coast"=>["c"],"unmapped"=>String[]),
        line_start=Dict("tie"=>"a"),line_end=Dict("tie"=>"c"),
        ptdf=Dict(("tie","a")=>-1.,("tie","b")=>-.5,("tie","c")=>0.))
    JLD2.save_object(joinpath(root,"params.jld2"),p)
    ram=DataFrame(index=["tie"],Time=[7],RAM_POS=[90.],RAM_NEG=[-90.],
        F0=[0.],fmax=[100.],FRM=[.1],minRAM=[.1])
    prices=DataFrame(Zone=zones,Time=fill(7,3),MarketBalance=[25.,50.,75.])
    Arrow.write(joinpath(root,"DayAhead_RAM.arrow"),ram)
    Arrow.write(joinpath(root,"DayAhead_ZonalMarketBalance.arrow"),prices)
    result=run_ram_price_map(root;
        output_path=joinpath(out,"label_fallback_fixture.html"),verbose=false)
    data=RAMPriceMaps.JSON3.read(read(result.manifest,String))
    labels=Dict(z.id=>z for z in data.zones)
    @test (labels["district"].lon,labels["district"].lat)==(6.,48.)
    @test (labels["coast"].lon,labels["coast"].lat)==(18.,56.)
    @test labels["unmapped"].lon==10.
    @test labels["unmapped"].lat≈152/3
    @test only(data.scenarios).means.price==[50.,25.,75.]
    @test isfile(result.html)
    empty_network=POMATWO.Parameters(sets=POMATWO.Sets(N=String[],L=String[],Z=zones))
    @test_throws ErrorException RAMPriceMaps._rp_network(empty_network)
end
