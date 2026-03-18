"""
    sunburst(labels, parents, values; kwargs...)

Plot a sunburst (hierarchical radial) chart.

`labels` is a vector of node names, `parents` is a vector of parent names
(use `""` for root nodes), and `values` is a vector of weights. Internal node
values are computed as the sum of their children's values.

Each concentric ring represents one level of the hierarchy, with the root at
the center and angular span proportional to relative weight among siblings.
"""
@recipe Sunburst (labels, parents, values) begin
    "Radial width of each ring."
    ring_width = 1.0
    "Radius of the center hole. 0 means the root fills from the center."
    inner_radius = 0.0
    color = :viridis
    "Stroke color for sector outlines."
    strokecolor = :white
    "Stroke width for sector outlines."
    strokewidth = 1
    "Font size of sector labels."
    textsize = 12
    "Color of sector labels."
    textcolor = :black
    "Whether to show sector labels."
    label_visible = true
    "Minimum angular span (radians) below which a label is hidden."
    label_min_angle = 0.15
    "Number of points used to approximate each arc."
    n_arc_segments = 30
    mixin_generic_plot_attributes()...
end

# ── tree building ──────────────────────────────────────────────────────────

struct _SunburstNode
    id::Int
    label::String
    parent_id::Int          # 0 for root
    children::Vector{Int}   # child ids
    value::Float64          # leaf value or summed children
    level::Int
end

"""
Build a flat vector of `_SunburstNode` from the user-supplied label/parent/value arrays.
Internal node values are recomputed as the sum of their children.
"""
function _build_sunburst_tree(labels::AbstractVector{<:AbstractString},
                              parents::AbstractVector{<:AbstractString},
                              values::AbstractVector{<:Real})
    n = length(labels)
    label_to_id = Dict{String, Int}(labels[i] => i for i in 1:n)

    children = [Int[] for _ in 1:n]
    parent_ids = Vector{Int}(undef, n)
    for i in 1:n
        p = parents[i]
        if p == "" || !haskey(label_to_id, p)
            parent_ids[i] = 0
        else
            pid = label_to_id[p]
            parent_ids[i] = pid
            push!(children[pid], i)
        end
    end

    # compute levels via BFS from roots
    levels = zeros(Int, n)
    queue = Int[]
    for i in 1:n
        parent_ids[i] == 0 && push!(queue, i)
    end
    while !isempty(queue)
        id = popfirst!(queue)
        for cid in children[id]
            levels[cid] = levels[id] + 1
            push!(queue, cid)
        end
    end

    # compute summed values bottom-up (process deepest levels first)
    summed = Float64.(values)
    order = sortperm(levels; rev=true)
    for id in order
        if !isempty(children[id])
            summed[id] = sum(summed[cid] for cid in children[id])
        end
    end

    return [_SunburstNode(i, labels[i], parent_ids[i], children[i], summed[i], levels[i])
            for i in 1:n]
end

# ── layout ─────────────────────────────────────────────────────────────────

struct _SectorSpec
    id::Int
    level::Int
    inner_r::Float64
    outer_r::Float64
    start_angle::Float64
    end_angle::Float64
end

"""
Walk the tree and assign angular spans. Returns a vector of `_SectorSpec`.
"""
function _layout_sunburst(nodes::Vector{_SunburstNode}, ring_width::Real, inner_radius::Real)
    sectors = _SectorSpec[]

    # process each root
    roots = [n for n in nodes if n.parent_id == 0]
    total_root_value = sum(n.value for n in roots; init=0.0)
    total_root_value <= 0 && return sectors

    angle_cursor = 0.0
    for root in roots
        span = (root.value / total_root_value) * 2π
        _layout_node!(sectors, nodes, root.id, angle_cursor, angle_cursor + span,
                       ring_width, inner_radius)
        angle_cursor += span
    end
    return sectors
end

function _layout_node!(sectors, nodes, id, θ_start, θ_end, ring_width, inner_radius)
    node = nodes[id]
    ir = inner_radius + node.level * ring_width
    or = ir + ring_width
    push!(sectors, _SectorSpec(id, node.level, ir, or, θ_start, θ_end))

    isempty(node.children) && return
    child_total = sum(nodes[cid].value for cid in node.children; init=0.0)
    child_total <= 0 && return

    cursor = θ_start
    for cid in node.children
        child_span = (nodes[cid].value / child_total) * (θ_end - θ_start)
        _layout_node!(sectors, nodes, cid, cursor, cursor + child_span, ring_width, inner_radius)
        cursor += child_span
    end
end

# ── sector polygon ─────────────────────────────────────────────────────────

function _sector_polygon(inner_r, outer_r, θ_start, θ_end; n=30)
    # outer arc
    outer = [Point2f(outer_r * cos(θ), outer_r * sin(θ))
             for θ in LinRange(θ_start, θ_end, n)]
    # inner arc (reversed)
    if inner_r > 0
        inner = [Point2f(inner_r * cos(θ), inner_r * sin(θ))
                 for θ in LinRange(θ_end, θ_start, n)]
    else
        inner = [Point2f(0, 0)]
    end
    return vcat(outer, inner)
end

# ── recipe implementation ──────────────────────────────────────────────────

function plot!(plot::Sunburst)

    # compute polygons and label data
    map!(plot, [:labels, :parents, :values, :ring_width, :inner_radius, :n_arc_segments,
                :color, :label_min_angle],
         [:polys, :sector_colors, :label_texts, :label_positions, :label_rotations,
          :label_mask]) do labels, parents, values, ring_width, inner_radius, n_seg,
                           color_attr, min_angle

        nodes = _build_sunburst_tree(labels, parents, values)
        sectors = _layout_sunburst(nodes, ring_width, inner_radius)

        polys = Vector{Vector{Point2f}}(undef, length(sectors))
        label_texts = String[]
        label_positions = Point2f[]
        label_rotations = Float32[]
        label_mask = Bool[]

        for (i, s) in enumerate(sectors)
            polys[i] = _sector_polygon(s.inner_r, s.outer_r, s.start_angle, s.end_angle; n=n_seg)

            # label at midpoint
            mid_r = (s.inner_r + s.outer_r) / 2
            mid_θ = (s.start_angle + s.end_angle) / 2
            push!(label_texts, nodes[s.id].label)
            push!(label_positions, Point2f(mid_r * cos(mid_θ), mid_r * sin(mid_θ)))

            # rotate text to follow the arc
            rot = mid_θ
            # flip text that would be upside-down
            if rot > π / 2 && rot < 3π / 2
                rot += π
            end
            push!(label_rotations, Float32(rot))
            push!(label_mask, (s.end_angle - s.start_angle) >= min_angle)
        end

        # resolve colors
        n_sectors = length(sectors)
        if color_attr isa Symbol || color_attr isa String
            # colormap name — map sector index to [0, 1]
            sector_colors = collect(1:n_sectors)
        elseif color_attr isa AbstractVector
            sector_colors = color_attr
        else
            sector_colors = collect(1:n_sectors)
        end

        return (polys, sector_colors, label_texts, label_positions, label_rotations, label_mask)
    end

    # draw sectors
    poly!(
        plot, plot.polys;
        color=plot.sector_colors,
        colormap=plot.color,
        strokecolor=plot.strokecolor,
        strokewidth=plot.strokewidth,
        inspectable=plot.inspectable,
        visible=plot.visible,
    )

    # draw labels (only for sectors wide enough)
    map!(plot, [:label_texts, :label_mask, :label_visible], :visible_labels) do texts, mask, vis
        vis ? [ifelse(m, t, "") for (t, m) in zip(texts, mask)] : fill("", length(texts))
    end

    map!(plot, [:label_positions, :label_mask, :label_visible], :visible_positions) do positions, mask, vis
        vis ? [ifelse(m, p, Point2f(NaN, NaN)) for (p, m) in zip(positions, mask)] : fill(Point2f(NaN, NaN), length(positions))
    end

    text!(
        plot, plot.visible_positions;
        text=plot.visible_labels,
        rotation=plot.label_rotations,
        fontsize=plot.textsize,
        color=plot.textcolor,
        align=(:center, :center),
        visible=plot.label_visible,
    )

    return plot
end
