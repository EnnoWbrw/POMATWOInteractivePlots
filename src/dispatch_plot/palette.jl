# Fallback colours: WIP model colour template ("Design-Vorlage: WIP-Modell-Farben",
# version 02/07/2018). Each family lists seven shades from light to dark; the middle
# (4th) shade is the family's base colour. Used only for series without a colour in
# the `colors` keyword, `params.colors` or `params.plant_type2color`.
const WIP_PALETTE = (
    hard_coal=["#8c7f76", "#74655c", "#5e5048", "#4d3e35", "#372a22", "#2a1d16", "#1d0e03"],
    lignite=["#bb8874", "#a67561", "#895a47", "#754937", "#623827", "#512b1a", "#472111"],
    natural_gas=["#ff814b", "#ff6a36", "#f95827", "#e54213", "#c62200", "#aa0000", "#880000"],
    nuclear=["#ff8180", "#e4696a", "#c34b4f", "#ae393f", "#9a2430", "#790019", "#6b000e"],
    crude_oil=["#565753", "#4b4b47", "#3a3b38", "#272724", "#1f201d", "#141512", "#000000"],
    other_fossil=["#e9f9fd", "#e2f2f7", "#cbdae3", "#b7c7cf", "#a2b0b8", "#87969e", "#6f7d84"],
    wind=["#669aaa", "#518696", "#326776", "#215968", "#104c5a", "#0e3947", "#00303d"],
    solar=["#ffffbb", "#ffff97", "#fffb4e", "#ffeb3b", "#f5e01f", "#ebd602", "#d5c200"],
    hydro=["#6782e4", "#5472d3", "#2e56b4", "#0d47a1", "#00378f", "#002171", "#00125e"],
    hydrogen=["#96ffff", "#6ff9ff", "#3ed3e7", "#26c6da", "#00b3c7", "#0095a8", "#007a8c"],
    geothermal=["#fccf92", "#ffc475", "#ffb95b", "#ef9347", "#ea8029", "#c66b17", "#ab590d"],
    biomass=["#c2f08e", "#aee571", "#95cb59", "#7cb342", "#629a28", "#4b830d", "#316a00"],
    other_renewables=["#ffffcc", "#fdff9c", "#f5fe8c", "#dce775", "#bac556", "#9fac3e", "#859323"],
    trade=["#ef7fff", "#d566f6", "#b547d7", "#9526b7", "#77209b", "#620086", "#4a006e"],
    storage=["#dad8ff", "#bfbde5", "#a4a5cd", "#8e8eb5", "#727397", "#606185", "#434566"],
    free_1=["#ff7485", "#e64f64", "#c42d4a", "#ae123a", "#99002b", "#780015", "#5f0000"],
    free_2=["#71c9c1", "#4fa7a1", "#2e8a84", "#00726c", "#225d58", "#004641", "#003430"],
    free_3=["#68ad7c", "#549868", "#3c8153", "#24693d", "#144e26", "#003d16", "#002b03"],
    free_4=["#af8a7e", "#9c786c", "#89665b", "#6d4c41", "#593a30", "#40241a", "#30150a"],
    free_5=["#94f1ff", "#81def9", "#61c1da", "#4bacc6", "#2f96af", "#007d95", "#00667e"],
)

# Series that are not plant types. Keys follow POMATWO's plotting extension, so a
# `params.colors` entry for e.g. "LL" is honoured. Values: (display label, family, shade).
const _DP_SPECIAL = Dict(
    "exchange" => ("Net import (EXCHANGE)", :trade, 4),
    "Net injection" => ("Net import (NETINPUT)", :trade, 3),
    "LL" => ("Lost load", :free_1, 4),
    "CU" => ("Curtailment", :free_1, 1),
)

# Plant-type names are matched against these rules in order (first match wins) after
# splitting camel case and replacing separators by spaces. The optional third entry is
# the preferred shade (template: onshore wind = 2nd shade, offshore wind = 4th).
const _DP_FAMILY_RULES = [
    (r"hydrogen|\bh2\b|electroly|fuel ?cell", :hydrogen, 4),
    (r"pump|\bphs\b|\bpsp\b|batter|storage|\bbess\b", :storage, 4),
    (r"offshore", :wind, 4),
    (r"onshore", :wind, 2),
    (r"wind", :wind, 4),
    (r"solar|\bpv\b|photovolt|\bcsp\b", :solar, 4),
    (r"geotherm", :geothermal, 4),
    (r"hydro|\bror\b|run ?of ?(the )?river|reservoir|\bdam\b|water", :hydro, 4),
    (r"bio|wood", :biomass, 4),
    (r"lignite|brown ?coal", :lignite, 4),
    (r"coal|anthracite", :hard_coal, 4),
    (r"nuclear|uranium", :nuclear, 4),
    (r"gas|ccgt|ocgt|\bgt\b|methane|\blng\b", :natural_gas, 4),
    (r"oil|diesel|petrol|kerosene", :crude_oil, 4),
    (r"renewable|\bres\b|tidal|wave|marine", :other_renewables, 4),
    (r"fossil|waste|other|mixed|peat|\bchp\b", :other_fossil, 4),
]

# Shade order when several series share a family: base first, then alternately
# lighter/darker so neighbouring bands stay distinguishable.
const _DP_SHADE_ORDER = (4, 2, 6, 3, 5, 1, 7)
# Series without a matching family take the free colours (base shades first).
const _DP_FREE_FAMILIES = (:free_2, :free_3, :free_4, :free_5)

_dp_normalized_name(name) = " " * lowercase(replace(String(name),
    r"([a-z0-9])([A-Z])" => s"\1 \2", r"([A-Z]+)([A-Z][a-z])" => s"\1 \2",
    r"[^A-Za-z0-9]+" => " ")) * " "

"Palette family and preferred shade for a plant-type name, or `nothing` if no rule matches."
function _dp_family(name)
    text = _dp_normalized_name(name)
    for (pattern, family, shade) in _DP_FAMILY_RULES
        occursin(pattern, text) && return (family, shade)
    end
    return nothing
end

# Accept the colour notations a browser understands: hex, rgb()/hsl() functions and
# CSS names. The browser re-checks names with CSS.supports and uses the fallback.
_dp_valid_color(c) = c isa AbstractString && (
    occursin(r"^#([0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$", strip(c)) ||
    occursin(r"^(rgb|rgba|hsl|hsla)\([0-9eE.,%\s/+-]+\)$", strip(c)) ||
    occursin(r"^[A-Za-z]{3,30}$", strip(c)))

"""
    _dp_series_colors(names, sources...) -> Dict{String,NamedTuple}

Colour of every series name. The first source (dictionaries, earliest wins) holding a
valid colour string supplies it; every other series gets a WIP palette colour. Plant
types are matched to an energy-carrier family by name; several types in one family get
different shades of it, and unmatched types take the free colours. Palette colours that
equal a configured colour are skipped. Each entry carries `color`, `fallback` (the
palette colour, used by the browser if it rejects `color`) and `source`.
"""
function _dp_series_colors(names, sources...)
    configured = Dict{String,String}()
    invalid = String[]
    for name in names
        for source in sources # earliest source with a valid colour wins
            c = get(source, name, nothing)
            c === nothing && continue
            if _dp_valid_color(c)
                configured[name] = strip(String(c)); break
            end
            push!(invalid, name)
        end
    end
    isempty(invalid) || @warn "Ignoring unparseable colour(s) for: $(join(sort!(unique(invalid)), ", ")); using the WIP palette instead"
    used = Set(lowercase(c) for c in values(configured))
    taken = Dict{Symbol,Set{Int}}()
    function claim(family, preferred; exact=false)
        shades = get!(() -> Set{Int}(), taken, family)
        for k in (exact ? (preferred,) : (preferred, _DP_SHADE_ORDER...))
            k in shades && continue
            hex = WIP_PALETTE[family][k]
            lowercase(hex) in used && continue
            push!(shades, k); push!(used, hex)
            return hex
        end
        return nothing
    end
    palette = Dict{String,String}()
    # Specials first so their reserved shades never go to a plant type.
    for (name, (_, family, shade)) in _DP_SPECIAL
        hex = claim(family, shade; exact=true)
        name in names && (palette[name] = something(hex, WIP_PALETTE[family][shade]))
    end
    pending = String[]
    for name in sort!(filter(n -> !haskey(_DP_SPECIAL, n), collect(names)))
        match = _dp_family(name)
        hex = match === nothing ? nothing : claim(match...)
        hex === nothing ? push!(pending, name) : (palette[name] = hex)
    end
    free = [(f, k) for k in _DP_SHADE_ORDER for f in _DP_FREE_FAMILIES]
    for (i, name) in enumerate(pending)
        hex = nothing
        for (family, shade) in free
            hex = claim(family, shade; exact=true)
            hex === nothing || break
        end
        # More unmatched series than free colours: reuse them in order.
        family, shade = free[mod1(i, length(free))]
        palette[name] = something(hex, WIP_PALETTE[family][shade])
    end
    Dict(name => (; color=get(configured, name, palette[name]), fallback=palette[name],
        source=haskey(configured, name) ? "configured" : "WIP palette") for name in names)
end
