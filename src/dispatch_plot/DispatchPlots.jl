module DispatchPlots

using POMATWO, DataFrames, CSV, Base64, JSON3, CodecZlib
using ..ResultIO: SHARED_ASSETS, read_arrow, load_params, scenario_dirs

include("palette.jl")
include("build.jl")

export plot_dispatch, WIP_PALETTE

end
