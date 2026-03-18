"""
    sankey(source, target, value; kwargs...)

Plot a Sankey (flow/alluvial) diagram.

`source` and `target` are integer vectors of 1-based node indices, and `value`
is a vector of flow magnitudes.  `source[i] → target[i]` carries flow
`value[i]`.  Nodes are laid out in layers (left → right by default) with
heights proportional to total throughput.

Links are drawn as filled cubic-Bezier bands whose width encodes the flow value.
"""
@recipe Sankey (source, target, value) begin
    "Width of node rectangles in data units."
    node_width = 15.0
    "Vertical gap between nodes within the same layer."
    node_gap = 10.0
    "Colors for nodes — a colormap name, vector of colors, or single color."
    node_colors = :viridis
    "Optional `Vector{String}` of labels, one per node."
    node_labels = nothing
    "Font size for node labels."
    label_size = 14
    "Color for node labels."
    label_color = :black
    "Base fill color for links."
    link_color = RGBAf(0.5, 0.5, 0.5, 0.3)
    "If set, links are colored per-link from this colormap (mapped by source index)."
    link_colormap = nothing
    "`:horizontal` (left → right) or `:vertical` (top → bottom)."
    orientation = :horizontal
    "Number of points on each Bezier curve (upper + lower = 2n polygon vertices per link)."
    n_bezier = 30
    "Horizontal spacing between layers (multiplier on `node_width`)."
    layer_spacing = 5.0
    "Stroke width for node outlines."
    strokewidth = 0.5
    "Stroke color for node outlines."
    strokecolor = :black
    mixin_generic_plot_attributes()...
end

# ── convert_arguments ─────────────────────────────────────────────────────

function convert_arguments(::Type{<:Sankey},
                           source::AbstractVector{<:Integer},
                           target::AbstractVector{<:Integer},
                           value::AbstractVector{<:Real})
    n = length(source)
    @assert length(target) == n && length(value) == n "source, target, and value must have equal length"
    @assert all(>(0), source) && all(>(0), target) "Node indices must be ≥ 1"
    @assert all(>=(0), value) "Flow values must be non-negative"
    return (Int.(source), Int.(target), Float64.(value))
end

# ── layer assignment (longest-path) ───────────────────────────────────────

function _sankey_assign_layers(sources::Vector{Int}, targets::Vector{Int}, n_nodes::Int)
    # Build adjacency list
    children = [Int[] for _ in 1:n_nodes]
    in_degree = zeros(Int, n_nodes)
    for (s, t) in zip(sources, targets)
        s == t && continue  # skip self-loops
        push!(children[s], t)
        in_degree[t] += 1
    end

    # Kahn's algorithm with longest-path layering
    layers = fill(-1, n_nodes)
    queue = Int[]
    for i in 1:n_nodes
        if in_degree[i] == 0
            layers[i] = 0
            push!(queue, i)
        end
    end

    # If every node has incoming edges, we have a cycle; break it by choosing
    # the node with smallest index as a root.
    if isempty(queue)
        @warn "Sankey graph contains a cycle — breaking back-edges heuristically"
        layers[1] = 0
        push!(queue, 1)
    end

    visited = falses(n_nodes)
    while !isempty(queue)
        node = popfirst!(queue)
        visited[node] && continue
        visited[node] = true
        for child in children[node]
            new_layer = layers[node] + 1
            if new_layer > layers[child]
                layers[child] = new_layer
            end
            # Enqueue child only when all parents are visited (approx. for cycles)
            in_degree[child] -= 1
            if in_degree[child] <= 0
                push!(queue, child)
            end
        end
    end

    # Assign any unreached nodes (isolated or in pure cycles) to layer 0
    for i in 1:n_nodes
        if layers[i] < 0
            layers[i] = 0
        end
    end

    return layers
end

# ── node positioning within layers ────────────────────────────────────────

struct _SankeyNode
    index::Int
    layer::Int
    x::Float64     # left edge (horizontal mode)
    y::Float64     # bottom edge
    width::Float64
    height::Float64
    total_in::Float64
    total_out::Float64
end

function _sankey_layout_nodes(sources, targets, values, layers, n_nodes;
                              node_width, node_gap, layer_spacing)
    n_layers = maximum(layers) + 1

    # Compute total flow through each node
    total_in  = zeros(Float64, n_nodes)
    total_out = zeros(Float64, n_nodes)
    for (s, t, v) in zip(sources, targets, values)
        total_out[s] += v
        total_in[t]  += v
    end
    node_flow = max.(total_in, total_out)

    # Group nodes by layer
    layer_nodes = [Int[] for _ in 1:n_layers]
    for i in 1:n_nodes
        push!(layer_nodes[layers[i] + 1], i)
    end

    # Sort nodes within each layer by index for deterministic layout
    for ln in layer_nodes
        sort!(ln)
    end

    # X coordinate for each layer
    layer_x = [(l - 1) * (node_width + node_width * layer_spacing) for l in 1:n_layers]

    # Y coordinate: stack nodes vertically within each layer
    nodes = Vector{_SankeyNode}(undef, n_nodes)
    for (li, node_ids) in enumerate(layer_nodes)
        y_cursor = 0.0
        for nid in node_ids
            h = max(node_flow[nid], 1e-6)  # minimum height to make node visible
            nodes[nid] = _SankeyNode(nid, layers[nid], layer_x[li], y_cursor,
                                     node_width, h, total_in[nid], total_out[nid])
            y_cursor += h + node_gap
        end
    end

    return nodes
end

# ── Bezier band generation ────────────────────────────────────────────────

function _cubic_bezier(p0, p1, p2, p3, t)
    s = 1.0 - t
    return s^3 * p0 + 3 * s^2 * t * p1 + 3 * s * t^2 * p2 + t^3 * p3
end

"""
Generate a closed polygon for a Bezier band connecting two vertical port ranges.
"""
function _sankey_bezier_band(x0, y0_top, y0_bot, x1, y1_top, y1_bot; n=30)
    cx = (x0 + x1) / 2  # control-point x
    ts = range(0, 1, length=n)

    pts = Vector{Point2f}(undef, 2 * n)
    # Upper curve: left-top → right-top
    for (i, t) in enumerate(ts)
        px = _cubic_bezier(x0, cx, cx, x1, t)
        py = _cubic_bezier(y0_top, y0_top, y1_top, y1_top, t)
        pts[i] = Point2f(px, py)
    end
    # Lower curve: right-bottom → left-bottom (reversed)
    for (i, t) in enumerate(ts)
        tr = 1.0 - t
        px = _cubic_bezier(x0, cx, cx, x1, tr)
        py = _cubic_bezier(y0_bot, y0_bot, y1_bot, y1_bot, tr)
        pts[n + i] = Point2f(px, py)
    end
    return pts
end

# ── full layout computation ───────────────────────────────────────────────

function _compute_sankey(sources, targets, values;
                         node_width, node_gap, layer_spacing, n_bezier,
                         node_colors_attr, link_color, link_colormap, orientation,
                         node_labels_attr, label_size, label_color)

    n_links = length(sources)
    n_links == 0 && return (Vector{Point2f}[], RGBAf[],    # node polys, node colors
                            Vector{Point2f}[], RGBAf[],    # link polys, link colors
                            String[], Point2f[])           # label texts, label positions

    n_nodes = max(maximum(sources), maximum(targets))

    # Layer assignment & node layout
    layers = _sankey_assign_layers(sources, targets, n_nodes)
    nodes  = _sankey_layout_nodes(sources, targets, values, layers, n_nodes;
                                  node_width=node_width, node_gap=node_gap,
                                  layer_spacing=layer_spacing)

    # ── Resolve node colors ──────────────────────────────────────────────
    if node_colors_attr isa AbstractVector
        ncolors = to_color.(node_colors_attr)
    else
        # colormap — will be handled by poly! via integer indices
        ncolors = collect(1:n_nodes)
    end

    # ── Build node rectangles ────────────────────────────────────────────
    node_polys = Vector{Vector{Point2f}}(undef, n_nodes)
    for nd in nodes
        x0 = nd.x;  x1 = nd.x + nd.width
        y0 = nd.y;  y1 = nd.y + nd.height
        node_polys[nd.index] = _make_rect(x0, y0, x1, y1, orientation)
    end

    # ── Sort links at each port for stacking ─────────────────────────────
    # Per-node running cursor for outgoing (right edge) and incoming (left edge)
    out_cursor = [nd.y for nd in nodes]  # bottom of outgoing port
    in_cursor  = [nd.y for nd in nodes]  # bottom of incoming port

    # Build a link ordering: group by source, then sort by target layer/position
    link_order = sortperm(1:n_links, by = i -> begin
        s = sources[i]; t = targets[i]
        (s, nodes[t].layer, nodes[t].y)
    end)

    link_polys  = Vector{Vector{Point2f}}(undef, n_links)
    link_colors = Vector{RGBAf}(undef, n_links)

    for idx in link_order
        s = sources[idx]; t = targets[idx]; v = values[idx]
        sn = nodes[s]; tn = nodes[t]

        # Source port (right edge of source node)
        s_total = max(sn.total_out, 1e-6)
        s_band  = v / s_total * sn.height
        s_x     = sn.x + sn.width
        s_bot   = out_cursor[s]
        s_top   = s_bot + s_band
        out_cursor[s] = s_top

        # Target port (left edge of target node)
        t_total = max(tn.total_in, 1e-6)
        t_band  = v / t_total * tn.height
        t_x     = tn.x
        t_bot   = in_cursor[t]
        t_top   = t_bot + t_band
        in_cursor[t] = t_top

        link_polys[idx] = _sankey_bezier_band(s_x, s_top, s_bot, t_x, t_top, t_bot; n=n_bezier)

        # Link color
        if link_colormap isa AbstractVector && length(link_colormap) >= n_nodes
            link_colors[idx] = to_color(link_colormap[s])
        elseif link_color isa AbstractVector
            link_colors[idx] = to_color(link_color[min(idx, length(link_color))])
        else
            link_colors[idx] = to_color(link_color)
        end
    end

    # ── Labels ───────────────────────────────────────────────────────────
    label_texts = String[]
    label_positions = Point2f[]
    if node_labels_attr isa AbstractVector{<:AbstractString}
        for nd in nodes
            lbl = nd.index <= length(node_labels_attr) ? node_labels_attr[nd.index] : ""
            push!(label_texts, lbl)
            # Position label just to the right of the node
            lx = nd.x + nd.width + nd.width * 0.3
            ly = nd.y + nd.height / 2
            push!(label_positions, _orient_point(lx, ly, orientation))
        end
    end

    # ── Orientation swap ─────────────────────────────────────────────────
    # (node_polys and link_polys were built in horizontal mode; if vertical
    #  the _make_rect and _orient_point helpers already handled it, but
    #  link_polys were built raw — swap them here.)
    if orientation === :vertical
        for i in eachindex(link_polys)
            link_polys[i] = [Point2f(p[2], -p[1]) for p in link_polys[i]]
        end
    end

    return (node_polys, ncolors, link_polys, link_colors, label_texts, label_positions)
end

# Small helpers for orientation-aware points

function _make_rect(x0, y0, x1, y1, orientation)
    if orientation === :vertical
        # Swap x ↔ y and negate new-y so flow goes top→bottom
        return Point2f[Point2f(y0, -x0), Point2f(y1, -x0),
                       Point2f(y1, -x1), Point2f(y0, -x1)]
    else
        return Point2f[Point2f(x0, y0), Point2f(x1, y0),
                       Point2f(x1, y1), Point2f(x0, y1)]
    end
end

function _orient_point(x, y, orientation)
    orientation === :vertical ? Point2f(y, -x) : Point2f(x, y)
end

# ── recipe implementation ─────────────────────────────────────────────────

function plot!(plot::Sankey)

    map!(plot,
        [:source, :target, :value, :node_width, :node_gap, :layer_spacing,
         :n_bezier, :node_colors, :link_color, :link_colormap, :orientation,
         :node_labels, :label_size, :label_color],
        [:node_polys, :node_color_vec, :link_polys, :link_color_vec,
         :label_texts, :label_positions]
    ) do source, target, value, node_width, node_gap, layer_spacing,
         n_bezier, node_colors, link_color, link_colormap, orientation,
         node_labels, label_size, label_color

        return _compute_sankey(source, target, value;
            node_width=node_width, node_gap=node_gap,
            layer_spacing=layer_spacing, n_bezier=n_bezier,
            node_colors_attr=node_colors, link_color=link_color,
            link_colormap=link_colormap, orientation=orientation,
            node_labels_attr=node_labels, label_size=label_size,
            label_color=label_color)
    end

    # Inspector label for links: "source → target: value"
    link_label_func = (plt, idx, pos) -> begin
        src = plt[:source][]
        tgt = plt[:target][]
        val = plt[:value][]
        labels = plt[:node_labels][]
        i = clamp(idx, 1, length(src))
        s_name = _sankey_node_name(labels, src[i])
        t_name = _sankey_node_name(labels, tgt[i])
        "$s_name → $t_name: $(round(val[i]; digits=2))"
    end

    # Draw links (behind nodes)
    poly!(plot, plot.link_polys;
        color=plot.link_color_vec,
        strokewidth=0,
        visible=plot.visible,
        inspectable=plot.inspectable,
        inspector_label=link_label_func,
    )

    # Inspector label for nodes
    node_label_func = (plt, idx, pos) -> begin
        src = plt[:source][]
        tgt = plt[:target][]
        val = plt[:value][]
        labels = plt[:node_labels][]
        n_nodes = max(maximum(src), maximum(tgt))
        i = clamp(idx, 1, n_nodes)
        name = _sankey_node_name(labels, i)
        total = sum(val[k] for k in eachindex(src) if src[k] == i || tgt[k] == i; init=0.0)
        "$name (total flow: $(round(total; digits=2)))"
    end

    # Resolve node colormap — if node_colors is a symbol/string, use it as colormap
    map!(plot, :node_colors, :_node_cmap) do nc
        (nc isa Symbol || nc isa AbstractString) ? nc : :viridis
    end

    # Draw nodes
    poly!(plot, plot.node_polys;
        color=plot.node_color_vec,
        colormap=plot._node_cmap,
        strokewidth=plot.strokewidth,
        strokecolor=plot.strokecolor,
        visible=plot.visible,
        inspectable=plot.inspectable,
        inspector_label=node_label_func,
    )

    # Draw labels
    map!(plot, [:label_texts, :node_labels], :_show_labels) do texts, nl
        !isempty(texts) && nl !== nothing
    end

    map!(plot, [:label_texts, :_show_labels], :_vis_texts) do texts, show
        show ? texts : String[]
    end

    map!(plot, [:label_positions, :_show_labels], :_vis_positions) do pos, show
        show ? pos : Point2f[]
    end

    text!(plot, plot._vis_positions;
        text=plot._vis_texts,
        fontsize=plot.label_size,
        color=plot.label_color,
        align=(:left, :center),
        visible=plot.visible,
    )

    return plot
end

# helper — resolve node display name
function _sankey_node_name(labels, idx::Int)
    if labels isa AbstractVector{<:AbstractString} && idx <= length(labels)
        return labels[idx]
    end
    return "Node $idx"
end
