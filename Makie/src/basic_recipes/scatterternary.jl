"""
    scatterternary(a, b, c; kwargs...)

Plot scattered points on a ternary diagram. The three input vectors `a`, `b`,
`c` are ternary coordinates (automatically normalized so that `a + b + c = 1`).

The recipe draws:
- an equilateral triangle frame,
- internal grid lines of constant `a`, `b`, `c`,
- tick labels along each edge,
- corner labels at the three vertices,
- scatter points at the corresponding Cartesian positions.

Supports color-by-value via the `color` attribute together with colormap
attributes.

## Example
```julia
fig = Figure()
ax = Axis(fig[1, 1]; aspect=DataAspect())
hidedecorations!(ax)
hidespines!(ax)

a = rand(50)
b = rand(50)
c = rand(50)
scatterternary!(ax, a, b, c; color=a, colormap=:viridis)
fig
```
"""
@recipe ScatterTernary (a, b, c) begin
    "Color of the triangle frame."
    triangle_color = :black
    "Line width of the triangle frame."
    triangle_linewidth = 2.0
    "Color of the internal grid lines."
    grid_color = RGBAf(0.7, 0.7, 0.7, 0.5)
    "Line width of the internal grid lines."
    grid_linewidth = 0.5
    "Number of grid divisions (e.g. 10 gives lines at 0.1, 0.2, ..., 0.9)."
    grid_steps = 10
    "Label for the bottom-left vertex (a-axis)."
    label_a = "A"
    "Label for the bottom-right vertex (b-axis)."
    label_b = "B"
    "Label for the top vertex (c-axis)."
    label_c = "C"
    "Font size for corner labels."
    label_size = 16
    "Offset distance for corner labels away from the triangle."
    label_offset = 0.05
    "Whether to draw tick labels along the triangle edges."
    show_ticks = true
    "Font size for tick labels."
    tick_size = 10
    "Offset distance for tick labels from the triangle edges."
    tick_offset = 0.03
    "Size of the scatter markers."
    markersize = 8
    "Color of the scatter markers. Can be a single color or a vector for color-by-value."
    color = :black
    "Shape of the scatter markers."
    marker = :circle
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

function convert_arguments(::Type{<:ScatterTernary}, a::RealVector, b::RealVector, c::RealVector)
    n = length(a)
    @assert length(b) == n && length(c) == n "a, b, and c must have equal length"
    return (float_convert(a), float_convert(b), float_convert(c))
end

# ── Coordinate transform ─────────────────────────────────────────────────

# Vertices of the reference equilateral triangle:
#   A (bottom-left) = (0, 0)
#   B (bottom-right) = (1, 0)
#   C (top)          = (0.5, sqrt(3)/2)
const _TERNARY_SQRT3_HALF = Float64(sqrt(3) / 2)

"""
Map normalized ternary coordinates `(a, b, c)` (summing to 1) to Cartesian
`Point2f` inside the unit equilateral triangle.

Convention: `a` = fraction toward vertex A (0,0), `b` = fraction toward
vertex B (1,0), `c` = fraction toward vertex C (0.5, sqrt3/2).
"""
function _ternary_to_cartesian(a, b, c)
    s = a + b + c
    a, b, c = a / s, b / s, c / s
    x = b + c * 0.5
    y = c * _TERNARY_SQRT3_HALF
    return Point2f(x, y)
end

# ── Geometry computation ──────────────────────────────────────────────────

function _compute_scatterternary(
        avec, bvec, cvec;
        grid_steps, show_ticks, tick_offset,
        label_a, label_b, label_c, label_offset
    )
    n = length(avec)

    # -- Scatter points --
    scatter_pts = [_ternary_to_cartesian(avec[i], bvec[i], cvec[i]) for i in 1:n]

    # -- Triangle frame (closed) --
    vA = Point2f(0, 0)
    vB = Point2f(1, 0)
    vC = Point2f(0.5, _TERNARY_SQRT3_HALF)
    triangle_pts = [vA, vB, vC, vA]

    # -- Grid lines --
    # Three families of N-1 interior lines each, stored as linesegments pairs.
    N = max(2, Int(grid_steps))
    grid_segs = Point2f[]

    for k in 1:(N - 1)
        t = k / N

        # Lines of constant a (parallel to edge BC, moving toward vertex A)
        # a = t, b varies from 0 to 1-t, c = 1-t-b
        p1 = _ternary_to_cartesian(t, 1 - t, 0)
        p2 = _ternary_to_cartesian(t, 0, 1 - t)
        push!(grid_segs, p1, p2)

        # Lines of constant b (parallel to edge AC, moving toward vertex B)
        p1 = _ternary_to_cartesian(1 - t, t, 0)
        p2 = _ternary_to_cartesian(0, t, 1 - t)
        push!(grid_segs, p1, p2)

        # Lines of constant c (parallel to edge AB, moving toward vertex C)
        p1 = _ternary_to_cartesian(1 - t, 0, t)
        p2 = _ternary_to_cartesian(0, 1 - t, t)
        push!(grid_segs, p1, p2)
    end

    # -- Corner labels --
    # Offset each label away from the centroid
    centroid = Point2f(0.5, _TERNARY_SQRT3_HALF / 3)
    function _offset_from_centroid(vertex, offset)
        d = vertex - centroid
        dn = d / norm(d)
        return vertex + dn * offset
    end

    label_positions = [
        _offset_from_centroid(vA, label_offset),
        _offset_from_centroid(vB, label_offset),
        _offset_from_centroid(vC, label_offset),
    ]
    label_texts = [string(label_a), string(label_b), string(label_c)]
    label_aligns = [
        (:center, :top),     # A bottom-left: text sits below
        (:center, :top),     # B bottom-right: text sits below
        (:center, :bottom),  # C top: text sits above
    ]

    # -- Tick labels --
    tick_texts = String[]
    tick_positions = Point2f[]
    tick_aligns = Tuple{Symbol, Symbol}[]

    if show_ticks
        for k in 1:(N - 1)
            t = k / N
            val_str = string(round(t; digits=2))

            # Ticks along edge AB (bottom): a varies, c=0
            # Show a-values increasing from B toward A
            edge_pt = _ternary_to_cartesian(t, 1 - t, 0)
            push!(tick_positions, edge_pt + Point2f(0, -tick_offset))
            push!(tick_texts, val_str)
            push!(tick_aligns, (:center, :top))

            # Ticks along edge BC (right): b varies, a=0
            # Show b-values increasing from C toward B
            edge_pt = _ternary_to_cartesian(0, t, 1 - t)
            # Offset perpendicular to the BC edge (outward)
            # BC goes from B(1,0) to C(0.5, sqrt3/2); outward normal = (sqrt3/2, 0.5)
            bc_normal = Point2f(_TERNARY_SQRT3_HALF, 0.5)
            push!(tick_positions, edge_pt + bc_normal * tick_offset)
            push!(tick_texts, val_str)
            push!(tick_aligns, (:left, :center))

            # Ticks along edge AC (left): c varies, b=0
            # Show c-values increasing from A toward C
            edge_pt = _ternary_to_cartesian(1 - t, 0, t)
            # AC edge goes from A(0,0) to C(0.5, sqrt3/2), outward normal points left
            ac_normal = Point2f(-_TERNARY_SQRT3_HALF, 0.5)  # normalized outward
            push!(tick_positions, edge_pt + ac_normal * tick_offset)
            push!(tick_texts, val_str)
            push!(tick_aligns, (:right, :center))
        end
    end

    return (scatter_pts, triangle_pts, grid_segs,
            label_texts, label_positions, label_aligns,
            tick_texts, tick_positions, tick_aligns)
end

# ── plot! implementation ──────────────────────────────────────────────────

function plot!(p::ScatterTernary)
    map!(
        p,
        [:a, :b, :c, :grid_steps, :show_ticks, :tick_offset,
         :label_a, :label_b, :label_c, :label_offset],
        [:scatter_pts, :triangle_pts, :grid_segs,
         :label_texts, :label_positions, :label_aligns,
         :tick_texts, :tick_positions, :tick_aligns]
    ) do a, b, c, grid_steps, show_ticks, tick_offset,
         label_a, label_b, label_c, label_offset

        return _compute_scatterternary(
            a, b, c;
            grid_steps=grid_steps, show_ticks=show_ticks,
            tick_offset=tick_offset, label_a=label_a, label_b=label_b,
            label_c=label_c, label_offset=label_offset
        )
    end

    # Grid lines (behind everything else)
    linesegments!(p, p.grid_segs;
        color=p.grid_color,
        linewidth=p.grid_linewidth,
        visible=p.visible,
    )

    # Triangle frame
    lines!(p, p.triangle_pts;
        color=p.triangle_color,
        linewidth=p.triangle_linewidth,
        visible=p.visible,
    )

    # Scatter data points — forward colormap attributes
    scatter!(p, p.scatter_pts;
        color=p.color,
        colormap=p.colormap,
        colorrange=p.colorrange,
        colorscale=p.colorscale,
        highclip=p.highclip,
        lowclip=p.lowclip,
        nan_color=p.nan_color,
        alpha=p.alpha,
        markersize=p.markersize,
        marker=p.marker,
        visible=p.visible,
        inspectable=p.inspectable,
    )

    # Corner labels
    text!(p, p.label_positions;
        text=p.label_texts,
        fontsize=p.label_size,
        align=p.label_aligns,
        visible=p.visible,
    )

    # Tick labels
    map!(p, [:tick_texts, :show_ticks], :_vis_tick_texts) do texts, show
        show ? texts : String[]
    end
    map!(p, [:tick_positions, :show_ticks], :_vis_tick_positions) do pos, show
        show ? pos : Point2f[]
    end
    map!(p, [:tick_aligns, :show_ticks], :_vis_tick_aligns) do aligns, show
        show ? aligns : Tuple{Symbol, Symbol}[]
    end

    text!(p, p._vis_tick_positions;
        text=p._vis_tick_texts,
        fontsize=p.tick_size,
        align=p._vis_tick_aligns,
        visible=p.visible,
    )

    return p
end
