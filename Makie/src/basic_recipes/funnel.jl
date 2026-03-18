"""
    funnel(labels, values; kwargs...)

Plots a funnel chart. Each stage is rendered as a centered trapezoid whose width
is proportional to its value. The first value sits at the top (widest) and
subsequent stages narrow downward.

`labels` is a `Vector{String}` and `values` is a `Vector{<:Real}`.
"""
@recipe Funnel (labels, values) begin
    "Colormap applied across funnel stages."
    color = :viridis
    "Gap between stages as a fraction of total height."
    gap = 0.02
    "Orientation of the funnel – `:vertical` (top-to-bottom) or `:horizontal` (left-to-right)."
    orientation = :vertical
    "Font size for stage labels."
    textsize = 14
    "Color of stage labels."
    textcolor = :black
    strokecolor = :black
    strokewidth = 1
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

function convert_arguments(::Type{<:Funnel}, labels::AbstractVector{<:AbstractString}, values::RealVector)
    return (labels, float_convert(values))
end

function plot!(p::Funnel)
    # Derive trapezoid polygons and label tuples from the inputs.
    map!(p, [:labels, :values, :gap, :orientation], [:polys, :label_tuples]) do labels, values, gap, orientation
        n = length(values)
        n == 0 && return (Point2f[][], Tuple{String, Point2f}[])

        maxval = maximum(values)
        # Normalised half-widths (max = 0.5 so total width spans [-0.5, 0.5]).
        half_widths = [0.5 * v / maxval for v in values]

        total_gap = gap * (n - 1)
        stage_height = (1.0 - total_gap) / n

        polys = Vector{Vector{Point2f}}(undef, n)
        label_tuples = Vector{Tuple{String, Point2f}}(undef, n)

        for i in 1:n
            # Top edge of this stage (y runs from 1 at top to 0 at bottom).
            y_top = 1.0 - (i - 1) * (stage_height + gap)
            y_bot = y_top - stage_height

            hw_top = half_widths[i]
            hw_bot = i < n ? half_widths[i + 1] : hw_top * 0.6  # taper last stage

            if orientation === :vertical
                polys[i] = Point2f[
                    Point2f(-hw_top, y_top),
                    Point2f( hw_top, y_top),
                    Point2f( hw_bot, y_bot),
                    Point2f(-hw_bot, y_bot),
                ]
                label_tuples[i] = (labels[i], Point2f(0.0, (y_top + y_bot) / 2))
            else
                # Horizontal: swap x <-> y so the funnel goes left-to-right.
                polys[i] = Point2f[
                    Point2f(y_bot, -hw_top),
                    Point2f(y_bot,  hw_top),
                    Point2f(y_top,  hw_bot),
                    Point2f(y_top, -hw_bot),
                ]
                label_tuples[i] = (labels[i], Point2f((y_top + y_bot) / 2, 0.0))
            end
        end
        return (polys, label_tuples)
    end

    # Derive per-stage colors from the colormap.
    map!(p, [:values, :color], :stage_colors) do values, color
        n = length(values)
        n == 0 && return RGBAf[]
        if color isa AbstractVector
            return to_color(color)
        else
            cmap = to_colormap(color)
            return [to_color(cmap[clamp(round(Int, 1 + (i - 1) / max(1, n - 1) * (length(cmap) - 1)), 1, length(cmap))]) for i in 1:n]
        end
    end

    poly!(
        p, p.polys;
        color = p.stage_colors,
        strokecolor = p.strokecolor,
        strokewidth = p.strokewidth,
        visible = p.visible,
        inspectable = p.inspectable,
        transparency = p.transparency,
    )

    # Separate the text strings and positions for the text! call.
    map!(p, [:label_tuples], :label_strings) do lts
        return [lt[1] for lt in lts]
    end
    map!(p, [:label_tuples], :label_positions) do lts
        return [lt[2] for lt in lts]
    end

    text!(
        p, p.label_positions;
        text = p.label_strings,
        fontsize = p.textsize,
        color = p.textcolor,
        align = (:center, :center),
        visible = p.visible,
    )

    return p
end

# ---------------------------------------------------------------------------
# FunnelArea
# ---------------------------------------------------------------------------

"""
    funnelarea(labels, values; kwargs...)

Like [`funnel`](@ref) but each stage's **area** (not just width) is proportional
to its value.  Stages are still rendered as horizontally-centered trapezoids.
"""
@recipe FunnelArea (labels, values) begin
    "Colormap applied across funnel stages."
    color = :viridis
    "Gap between stages as a fraction of total height."
    gap = 0.02
    "Orientation – `:vertical` or `:horizontal`."
    orientation = :vertical
    "Font size for stage labels."
    textsize = 14
    "Color of stage labels."
    textcolor = :black
    strokecolor = :black
    strokewidth = 1
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

function convert_arguments(::Type{<:FunnelArea}, labels::AbstractVector{<:AbstractString}, values::RealVector)
    return (labels, float_convert(values))
end

function plot!(p::FunnelArea)
    map!(p, [:labels, :values, :gap, :orientation], [:polys, :label_tuples]) do labels, values, gap, orientation
        n = length(values)
        n == 0 && return (Point2f[][], Tuple{String, Point2f}[])

        # Each stage is a trapezoid with height h.  Area = h * (w_top + w_bot)/2.
        # We set a uniform height per stage and derive widths so that area is
        # proportional to value.  We solve for per-stage half-widths iteratively:
        #   area_i = h * (hw_top_i + hw_bot_i)   (full width = 2*hw, area uses full)
        # Starting from the widest top edge, each stage's bottom becomes the
        # next stage's top.

        maxval = maximum(values)
        total_gap = gap * (n - 1)
        h = (1.0 - total_gap) / n  # height per stage

        # First stage top half-width chosen so the widest stage spans [-0.5, 0.5].
        hw_top = 0.5

        polys = Vector{Vector{Point2f}}(undef, n)
        label_tuples = Vector{Tuple{String, Point2f}}(undef, n)

        for i in 1:n
            # area_i proportional to value => area_i = (values[i]/maxval) * h
            # area_i = h * (hw_top + hw_bot) => hw_bot = area_i/h - hw_top
            target_area = (values[i] / maxval) * h
            hw_bot = max(target_area / h - hw_top, 0.0)

            y_top = 1.0 - (i - 1) * (h + gap)
            y_bot = y_top - h

            if orientation === :vertical
                polys[i] = Point2f[
                    Point2f(-hw_top, y_top),
                    Point2f( hw_top, y_top),
                    Point2f( hw_bot, y_bot),
                    Point2f(-hw_bot, y_bot),
                ]
                label_tuples[i] = (labels[i], Point2f(0.0, (y_top + y_bot) / 2))
            else
                polys[i] = Point2f[
                    Point2f(y_bot, -hw_top),
                    Point2f(y_bot,  hw_top),
                    Point2f(y_top,  hw_bot),
                    Point2f(y_top, -hw_bot),
                ]
                label_tuples[i] = (labels[i], Point2f((y_top + y_bot) / 2, 0.0))
            end

            # Next stage's top equals this stage's bottom.
            hw_top = hw_bot
        end
        return (polys, label_tuples)
    end

    map!(p, [:values, :color], :stage_colors) do values, color
        n = length(values)
        n == 0 && return RGBAf[]
        if color isa AbstractVector
            return to_color(color)
        else
            cmap = to_colormap(color)
            return [to_color(cmap[clamp(round(Int, 1 + (i - 1) / max(1, n - 1) * (length(cmap) - 1)), 1, length(cmap))]) for i in 1:n]
        end
    end

    poly!(
        p, p.polys;
        color = p.stage_colors,
        strokecolor = p.strokecolor,
        strokewidth = p.strokewidth,
        visible = p.visible,
        inspectable = p.inspectable,
        transparency = p.transparency,
    )

    map!(p, [:label_tuples], :label_strings) do lts
        return [lt[1] for lt in lts]
    end
    map!(p, [:label_tuples], :label_positions) do lts
        return [lt[2] for lt in lts]
    end

    text!(
        p, p.label_positions;
        text = p.label_strings,
        fontsize = p.textsize,
        color = p.textcolor,
        align = (:center, :center),
        visible = p.visible,
    )

    return p
end
