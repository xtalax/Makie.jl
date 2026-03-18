# ============================================================================
# Icicle chart layout
# ============================================================================

"""
    _layout_icicle(nodes, root_id, rect, orientation, gap)

Compute the icicle/partition layout. Each tree level gets a strip of equal
height (or width for vertical orientation). Within each strip, siblings are
divided proportionally by value.

Returns a flat vector of `(node_id, Rect2f, level)` tuples.
"""
function _layout_icicle(nodes::Vector{TreeNode}, root_id::Int, rect::Rect2f,
                        orientation::Symbol, gap::Float64)
    result = Tuple{Int, Rect2f, Int}[]
    isempty(nodes) && return result

    max_level = maximum(n.level for n in nodes)
    n_levels = max_level + 1

    rx, ry = origin(rect)
    rw, rh = widths(rect)

    # Precompute strip size
    if orientation === :horizontal
        strip_height = rh / n_levels
    elseif orientation === :vertical
        strip_width = rw / n_levels
    else
        error("Invalid icicle orientation: $orientation. Use :horizontal or :vertical.")
    end

    half_gap = gap / 2

    function recurse(node_id, span_start, span_length)
        node = nodes[node_id]
        lev = node.level

        # Compute this node's rectangle
        if orientation === :horizontal
            # Levels go top-to-bottom: root at top
            y = ry + rh - (lev + 1) * strip_height
            node_rect = Rect2f(
                span_start + half_gap,
                y + half_gap,
                max(0.0, span_length - gap),
                max(0.0, strip_height - gap)
            )
        else
            # Levels go left-to-right: root at left
            x = rx + lev * strip_width
            node_rect = Rect2f(
                x + half_gap,
                span_start + half_gap,
                max(0.0, strip_width - gap),
                max(0.0, span_length - gap)
            )
        end

        push!(result, (node_id, node_rect, lev))

        isempty(node.children) && return

        # Divide span among children proportionally by value
        child_total = sum(nodes[c].value for c in node.children)
        child_total <= 0.0 && return

        offset = span_start
        for cid in node.children
            child_span = span_length * (nodes[cid].value / child_total)
            recurse(cid, offset, child_span)
            offset += child_span
        end
    end

    # Root spans the full width (horizontal) or full height (vertical)
    if orientation === :horizontal
        recurse(root_id, rx, rw)
    else
        recurse(root_id, ry, rh)
    end

    return result
end

# ============================================================================
# Icicle recipe
# ============================================================================

"""
    icicle(labels, parents, values; kwargs...)

Plot an icicle (partition) chart. Each tree level occupies a horizontal
(or vertical) strip. Width within a strip is proportional to node value.

`labels` and `parents` are `Vector{String}`, `values` is `Vector{<:Real}`.
The root node has `parent = ""`.
"""
@recipe Icicle (labels, parents, values) begin
    "Layout orientation: `:horizontal` (levels top-to-bottom) or `:vertical` (levels left-to-right)."
    orientation = :horizontal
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
    "Gap (in data units) between rectangles."
    gap = 1.0
    "Whether to show text labels on rectangles."
    label_visible = true
    "Minimum rectangle area (in data units squared) below which labels are hidden."
    label_min_area = 50.0
    mixin_colormap_attributes()...
    mixin_generic_plot_attributes()...
end

function Makie.plot!(plot::Icicle)
    inputs = [:labels, :parents, :values, :orientation, :gap]
    map!(plot, inputs, [:icicle_layout, :icicle_nodes, :icicle_max_level]) do labels, parents, values, orientation, gap
        nodes, root_id = _build_tree(labels, parents, values)
        max_level = isempty(nodes) ? 0 : maximum(n.level for n in nodes)
        rect = Rect2f(0, 0, 100, 100)
        layout = _layout_icicle(nodes, root_id, rect, orientation, Float64(gap))
        return (layout, nodes, max_level)
    end

    map!(plot, [:icicle_layout], :rects) do layout
        return Rect2f[r for (_, r, _) in layout]
    end

    map!(plot, [:icicle_layout, :icicle_nodes, :icicle_max_level, :color], :rect_colors) do layout, nodes, max_level, color
        return _treemap_node_colors(layout, nodes, color, max_level)
    end

    map!(plot, [:icicle_layout, :icicle_nodes, :label_visible, :label_min_area],
         [:label_positions, :label_strings]) do layout, nodes, label_visible, min_area
        positions = Point2f[]
        strings = String[]
        label_visible || return (positions, strings)
        for (nid, rect, _) in layout
            rw, rh = widths(rect)
            area = rw * rh
            area < min_area && continue
            cx = origin(rect)[1] + rw / 2
            cy = origin(rect)[2] + rh / 2
            push!(positions, Point2f(cx, cy))
            push!(strings, nodes[nid].label)
        end
        return (positions, strings)
    end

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

    text!(plot, plot.label_positions;
          text=plot.label_strings,
          fontsize=plot.textsize,
          color=plot.textcolor,
          align=(:center, :center),
          visible=plot.label_visible)

    return plot
end
