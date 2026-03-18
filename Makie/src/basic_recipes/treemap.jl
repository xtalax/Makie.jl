# ============================================================================
# Shared tree utilities (used by Treemap and Icicle)
# ============================================================================

struct TreeNode
    id::Int
    label::String
    parent_id::Int  # 0 for root
    value::Float64
    children::Vector{Int}
    level::Int
end

"""
    _build_tree(labels, parents, values) -> (nodes::Vector{TreeNode}, root_id::Int)

Build a tree from parallel arrays of labels, parent labels, and values.
Internal nodes accumulate the sum of their descendants' values.
The root node is identified by having an empty parent string `""`.
"""
function _build_tree(labels::AbstractVector{<:AbstractString},
                     parents::AbstractVector{<:AbstractString},
                     values::AbstractVector{<:Real})
    n = length(labels)
    @assert n == length(parents) == length(values) "labels, parents, and values must have the same length"

    label_to_id = Dict{String, Int}(labels[i] => i for i in 1:n)

    # Build parent_id mapping
    parent_ids = Vector{Int}(undef, n)
    root_id = 0
    for i in 1:n
        p = parents[i]
        if p == ""
            parent_ids[i] = 0
            root_id == 0 || error("Multiple root nodes found: $(labels[root_id]) and $(labels[i])")
            root_id = i
        else
            haskey(label_to_id, p) || error("Parent label '$p' not found in labels for node '$(labels[i])'")
            parent_ids[i] = label_to_id[p]
        end
    end
    root_id == 0 && error("No root node found (no node with empty parent string)")

    # Build children lists
    children = [Int[] for _ in 1:n]
    for i in 1:n
        parent_ids[i] != 0 && push!(children[parent_ids[i]], i)
    end

    # Compute levels via BFS from root
    levels = zeros(Int, n)
    queue = [root_id]
    while !isempty(queue)
        node = popfirst!(queue)
        for c in children[node]
            levels[c] = levels[node] + 1
            push!(queue, c)
        end
    end

    # Accumulate values bottom-up: internal nodes get sum of descendants
    # Work level by level from deepest to shallowest
    effective_values = Float64.(values)
    max_level = maximum(levels)
    for lev in max_level:-1:0
        for i in 1:n
            levels[i] == lev || continue
            if !isempty(children[i])
                child_sum = sum(effective_values[c] for c in children[i])
                # If the user supplied a nonzero value for an internal node, use the
                # larger of (user value, child sum) so children always fit inside.
                effective_values[i] = max(effective_values[i], child_sum)
            end
        end
    end

    nodes = [TreeNode(i, labels[i], parent_ids[i], effective_values[i], children[i], levels[i]) for i in 1:n]
    return nodes, root_id
end

# ============================================================================
# Squarified treemap layout (Bruls, Huizing, van Wijk 2000)
# ============================================================================

"""
    _worst_aspect_ratio(areas, side_length)

For a set of rectangle areas laid out in a row with given `side_length`,
compute the worst (maximum) aspect ratio among them.
"""
function _worst_aspect_ratio(areas::AbstractVector{Float64}, side_length::Real)
    s = sum(areas)
    s <= 0.0 && return Inf
    worst = 0.0
    for a in areas
        a <= 0.0 && continue
        w = a * side_length / s  # width of this rect if side_length is the "long" side
        h = s / side_length       # height shared by the row
        ratio = max(w / h, h / w)
        worst = max(worst, ratio)
    end
    return worst
end

"""
    _squarify!(result, indices, areas, rect)

Lay out rectangles with given `areas` (corresponding to `indices`) inside `rect`
using the squarified algorithm. Appends `(index, Rect2f)` pairs to `result`.
"""
function _squarify!(result::Vector{Tuple{Int, Rect2f}},
                    indices::AbstractVector{Int},
                    areas::AbstractVector{Float64},
                    rect::Rect2f)
    isempty(indices) && return

    # Single element — just place it
    if length(indices) == 1
        push!(result, (indices[1], rect))
        return
    end

    rx, ry = origin(rect)
    rw, rh = widths(rect)
    total_area = rw * rh

    # Nothing to place if rect is degenerate
    (total_area <= 0.0 || rw <= 0.0 || rh <= 0.0) && return

    # Scale areas to fit the rectangle
    area_sum = sum(areas)
    area_sum <= 0.0 && return
    scaled = areas .* (total_area / area_sum)

    # Sort descending by area
    perm = sortperm(scaled; rev=true)
    sorted_indices = indices[perm]
    sorted_areas = scaled[perm]

    # Lay out along the shorter side
    shorter_side = min(rw, rh)
    horizontal_layout = rh <= rw  # lay row along y if height is shorter

    row = Int[]        # positions in sorted order
    row_areas = Float64[]

    i = 1
    remaining_rect = rect

    while i <= length(sorted_indices)
        # Try adding next element to current row
        push!(row, i)
        push!(row_areas, sorted_areas[i])

        current_worst = _worst_aspect_ratio(row_areas, shorter_side)

        if length(row) > 1
            prev_worst = _worst_aspect_ratio(row_areas[1:end-1], shorter_side)
            if current_worst > prev_worst
                # Adding this element made it worse — finalize previous row
                pop!(row)
                pop!(row_areas)

                remaining_rect = _layout_row!(result, row, row_areas,
                    sorted_indices, sorted_areas, remaining_rect, horizontal_layout)

                # Update shorter side for remaining rect
                rrw, rrh = widths(remaining_rect)
                shorter_side = min(rrw, rrh)
                horizontal_layout = rrh <= rrw

                row = Int[]
                row_areas = Float64[]
                # Don't increment i — retry this element in the new row
                continue
            end
        end
        i += 1
    end

    # Lay out remaining row
    if !isempty(row)
        _layout_row!(result, row, row_areas,
            sorted_indices, sorted_areas, remaining_rect, horizontal_layout)
    end
end

"""
    _layout_row!(result, row, row_areas, sorted_indices, sorted_areas, rect, horizontal)

Place a single row of rectangles within `rect`. Returns the remaining rectangle.
`row` and `row_areas` are parallel arrays: `row[k]` is a position in `sorted_indices`,
and `row_areas[k]` is the corresponding scaled area.
"""
function _layout_row!(result, row, row_areas, sorted_indices, sorted_areas, rect::Rect2f, horizontal::Bool)
    rx, ry = origin(rect)
    rw, rh = widths(rect)
    total_row_area = sum(row_areas)

    if horizontal
        # Row extends vertically (stacked in y), consuming width from the left
        row_width = total_row_area / rh
        row_width = min(row_width, rw)  # clamp
        offset = 0.0
        for k in eachindex(row)
            h = row_areas[k] / row_width
            push!(result, (sorted_indices[row[k]], Rect2f(rx, ry + offset, row_width, h)))
            offset += h
        end
        remaining = Rect2f(rx + row_width, ry, rw - row_width, rh)
    else
        # Row extends horizontally (stacked in x), consuming height from the bottom
        row_height = total_row_area / rw
        row_height = min(row_height, rh)  # clamp
        offset = 0.0
        for k in eachindex(row)
            w = row_areas[k] / row_height
            push!(result, (sorted_indices[row[k]], Rect2f(rx + offset, ry, w, row_height)))
            offset += w
        end
        remaining = Rect2f(rx, ry + row_height, rw, rh - row_height)
    end

    return remaining
end

"""
    _layout_treemap(nodes, root_id, root_rect, padding)

Recursively compute the squarified treemap layout.
Returns a flat vector of `(node_id, Rect2f, level)` tuples.
"""
function _layout_treemap(nodes::Vector{TreeNode}, root_id::Int, root_rect::Rect2f, padding::Float64)
    result = Tuple{Int, Rect2f, Int}[]

    function recurse(node_id, rect)
        node = nodes[node_id]
        push!(result, (node_id, rect, node.level))

        isempty(node.children) && return

        # Apply padding inside the rect before subdividing for children
        rx, ry = origin(rect)
        rw, rh = widths(rect)
        inner = Rect2f(rx + padding, ry + padding,
                        max(0.0, rw - 2 * padding), max(0.0, rh - 2 * padding))

        iw, ih = widths(inner)
        (iw <= 0.0 || ih <= 0.0) && return

        child_ids = node.children
        child_values = Float64[nodes[c].value for c in child_ids]

        # Squarify children within the inner rect
        child_rects = Tuple{Int, Rect2f}[]
        _squarify!(child_rects, collect(1:length(child_ids)), child_values, inner)

        for (local_idx, child_rect) in child_rects
            recurse(child_ids[local_idx], child_rect)
        end
    end

    recurse(root_id, root_rect)
    return result
end

# ============================================================================
# Color assignment helpers
# ============================================================================

"""
Assign a color value per node: either from user-supplied per-node colors,
or a level-based mapping into [0, 1] for the colormap.
"""
function _treemap_node_colors(layout, nodes, color, max_level)
    n = length(layout)
    if color isa AbstractVector
        # Per-node color — return directly (must match node count)
        return color
    else
        # Map level to [0, 1] range for colormap sampling
        return Float64[nodes[nid].level / max(1, max_level) for (nid, _, _) in layout]
    end
end

# ============================================================================
# Treemap recipe
# ============================================================================

"""
    treemap(labels, parents, values; kwargs...)

Plot a squarified treemap. Each node is a rectangle whose area is proportional
to its value. Children are nested within their parent's rectangle.

`labels` and `parents` are `Vector{String}`, `values` is `Vector{<:Real}`.
The root node has `parent = ""`.
"""
@recipe Treemap (labels, parents, values) begin
    "Colormap or per-node color vector."
    color = :viridis
    "Stroke color of rectangle outlines."
    strokecolor = :white
    "Stroke width of rectangle outlines."
    strokewidth = 2
    "Font size for labels."
    textsize = 12
    "Color of label text."
    textcolor = :black
    "Padding (in data units) inside each rectangle before laying out children."
    padding = 2.0
    "Whether to show text labels on rectangles."
    label_visible = true
    "Minimum rectangle area (in data units squared) below which labels are hidden."
    label_min_area = 100.0
    mixin_colormap_attributes()...
    mixin_generic_plot_attributes()...
end

function Makie.plot!(plot::Treemap)
    # Compute layout reactively
    inputs = [:labels, :parents, :values, :padding]
    map!(plot, inputs, [:tree_layout, :tree_nodes, :tree_root_id, :tree_max_level]) do labels, parents, values, padding
        nodes, root_id = _build_tree(labels, parents, values)
        max_level = isempty(nodes) ? 0 : maximum(n.level for n in nodes)
        # Use a unit square as the base rectangle; actual sizing is up to the axis
        root_rect = Rect2f(0, 0, 100, 100)
        layout = _layout_treemap(nodes, root_id, root_rect, Float64(padding))
        return (layout, nodes, root_id, max_level)
    end

    # Build poly rectangles
    map!(plot, [:tree_layout], :rects) do layout
        return Rect2f[r for (_, r, _) in layout]
    end

    # Build colors
    map!(plot, [:tree_layout, :tree_nodes, :tree_max_level, :color], :rect_colors) do layout, nodes, max_level, color
        return _treemap_node_colors(layout, nodes, color, max_level)
    end

    # Build label positions and strings
    map!(plot, [:tree_layout, :tree_nodes, :label_visible, :label_min_area],
         [:label_positions, :label_strings]) do layout, nodes, label_visible, min_area
        positions = Point2f[]
        strings = String[]
        label_visible || return (positions, strings)
        for (nid, rect, _) in layout
            rw, rh = widths(rect)
            area = rw * rh
            area < min_area && continue
            # Center of rectangle
            cx = origin(rect)[1] + rw / 2
            cy = origin(rect)[2] + rh / 2
            push!(positions, Point2f(cx, cy))
            push!(strings, nodes[nid].label)
        end
        return (positions, strings)
    end

    # Render rectangles
    poly!(plot, plot.rects;
          color=plot.rect_colors,
          colormap=plot.colormap,
          colorrange=plot.colorrange,
          colorscale=plot.colorscale,
          strokecolor=plot.strokecolor,
          strokewidth=plot.strokewidth,
          visible=plot.visible,
          inspectable=plot.inspectable,
          transparency=plot.transparency)

    # Render labels
    text!(plot, plot.label_positions;
          text=plot.label_strings,
          fontsize=plot.textsize,
          color=plot.textcolor,
          align=(:center, :center),
          visible=plot.label_visible)

    return plot
end
