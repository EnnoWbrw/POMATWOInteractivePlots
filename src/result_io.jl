"""
Shared helpers for reading saved POMATWO results and locating the assets that
every map embeds. Reading never modifies the results folder.
"""
module ResultIO

using Arrow, DataFrames, JLD2, POMATWO

export SHARED_ASSETS, read_arrow, arrow_columns, load_params, scenario_dirs

"Folder with assets shared by all maps: PDF export libraries, fonts and base map."
const SHARED_ASSETS = joinpath(@__DIR__, "assets")

"Read a saved Arrow result table into a mutable `DataFrame`."
read_arrow(path::AbstractString) = DataFrame(Arrow.Table(read(path)); copycols=true)

"Column names of a saved Arrow result table, without copying its data."
arrow_columns(path::AbstractString) = propertynames(Arrow.Table(read(path)))

"""
    scenario_dirs(root, scenarios=nothing) -> Vector{String}

Candidate scenario folders of a results folder: `root` itself when it contains
`params.jld2`, otherwise its sorted child folders. `scenarios` optionally
restricts the children to these folder names; every requested name must exist.
"""
function scenario_dirs(root::AbstractString, scenarios=nothing)
    single = isfile(joinpath(root, "params.jld2"))
    candidates = single ? [root] : sort!(filter(isdir, readdir(root; join=true)))
    scenarios === nothing && return candidates
    wanted = Set(String.(collect(scenarios)))
    isempty(wanted) && throw(ArgumentError("scenarios is empty"))
    names = Set(basename(normpath(d)) for d in candidates)
    issubset(wanted, names) || throw(ArgumentError("Unknown scenarios in $root: $(sort!(collect(setdiff(wanted, names))))"))
    return filter(d -> basename(normpath(d)) in wanted, candidates)
end

"""
    load_params(scenario_dir) -> POMATWO.Parameters

Load the `params.jld2` saved in `scenario_dir`. Recent POMATWO versions store a
complete PTDF separately in `params_ptdf.jld2` and save `params.jld2` with an
empty `ptdf`; in that case the PTDF is restored from the separate file. Older
results with the PTDF inside `params.jld2` are returned unchanged.
"""
function load_params(dir::AbstractString)
    file = joinpath(dir, "params.jld2")
    params = JLD2.load_object(file)
    params isa POMATWO.Parameters ||
        error("$file does not contain POMATWO.Parameters (got $(typeof(params))); is POMATWO compatible with these results?")
    ptdf_file = joinpath(dir, "params_ptdf.jld2")
    if isempty(params.ptdf) && isfile(ptdf_file)
        lines, nodes, matrix = JLD2.jldopen(f -> (f["lines"], f["nodes"], f["matrix"]), ptdf_file, "r")
        issubset(lines, params.sets.L) && issubset(nodes, params.sets.N) ||
            error("$ptdf_file lists lines or nodes absent from $file")
        sizehint!(params.ptdf, length(matrix))
        for (j, n) in enumerate(nodes), (i, l) in enumerate(lines)
            params.ptdf[(l, n)] = matrix[i, j]
        end
    end
    return params
end

end
