# Synthetic fixtures with arbitrary node/line names, written to temporary folders.
module PackageAPITests
include("package_api.jl")
end
module ResultIOTests
include("result_io.jl")
end
module LineflowPlotTests
include("lineflow_map.jl")
end
module RAMPricePlotTests
include("ram_price_map.jl")
end
module ReferenceShiftPlotTests
include("shift_f0_map.jl")
end
module MarketReferencePlotTests
include("pattern_error_map.jl")
end
module DispatchPlotTests
include("dispatch_plot.jl")
end
module InteractiveMapFeatureTests
include("map_features.jl")
end
module ParallelLineflowFixtureTests
include("lineflow_parallel.jl")
end
