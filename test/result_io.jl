using Test, POMATWO, DataFrames, Arrow, JLD2
using POMATWOInteractivePlots
using POMATWOInteractivePlots.ResultIO: load_params

# Recent POMATWO versions save params.jld2 with an empty PTDF and the full PTDF as a
# matrix in params_ptdf.jld2. Both layouts must give the same map.
function split_layout_fixture(dir; split::Bool)
    part = joinpath(dir, "saved"); mkpath(part)
    nodes = ["alpha", "beta", "gamma"]
    H = [-1.0 0 0; -1 -1 0]
    ptdf = Dict((l, n) => H[i, j] for (i, l) in enumerate(["tie_A", "tie_B"]) for (j, n) in enumerate(nodes))
    p(ptdf) = POMATWO.Parameters(sets=POMATWO.Sets(N=nodes, L=["tie_A", "tie_B"], Z=["west", "east"]),
        node_coords=Dict("alpha" => [5., 50.], "beta" => [7., 49.], "gamma" => [11., 51.]),
        nodes_in_zone=Dict("west" => nodes[1:2], "east" => nodes[3:3]),
        node2zone=Dict("alpha" => "west", "beta" => "west", "gamma" => "east"),
        line_start=Dict("tie_A" => "alpha", "tie_B" => "beta"),
        line_end=Dict("tie_A" => "beta", "tie_B" => "gamma"),
        acline_capacity=Dict("tie_A" => 100., "tie_B" => 100.), ptdf=ptdf)
    if split
        JLD2.save_object(joinpath(dir, "params.jld2"), p(Dict{Tuple{String,String},Float64}()))
        jldsave(joinpath(dir, "params_ptdf.jld2"); lines=["tie_A", "tie_B"], nodes, matrix=H)
    else
        JLD2.save_object(joinpath(dir, "params.jld2"), p(ptdf))
    end
    ac = [-20., 8., 12.]
    Arrow.write(joinpath(part, "DayAhead_NETINPUT.arrow"),
        DataFrame(index=nodes, Time=fill(3, 3), NETINPUT=ac, ACINJECTION=ac))
    Arrow.write(joinpath(part, "DayAhead_LINEFLOW.arrow"),
        DataFrame(index=["tie_A", "tie_B"], Time=[3, 3], LINEFLOW=H * ac))
    return H
end

@testset "PTDF stored inside or next to params.jld2" begin
    mktempdir() do root
        # Same scenario folder name, so both manifests must be identical.
        legacy = joinpath(root, "legacy", "case"); split = joinpath(root, "split", "case")
        H = split_layout_fixture(legacy; split=false)
        split_layout_fixture(split; split=true)
        @test load_params(split).ptdf == load_params(legacy).ptdf
        @test load_params(split).ptdf[("tie_B", "beta")] == H[2, 2]
        a = plot_lineflow_map(legacy; output_path=joinpath(root, "legacy.html"), verbose=false)
        b = plot_lineflow_map(split; output_path=joinpath(root, "split.html"), verbose=false)
        @test read(a.manifest, String) == read(b.manifest, String)
        jldsave(joinpath(split, "params_ptdf.jld2"); lines=["unknown"], nodes=["alpha"], matrix=ones(1, 1))
        @test_throws ErrorException load_params(split)
    end
end
