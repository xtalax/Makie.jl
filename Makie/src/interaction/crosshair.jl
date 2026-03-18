"""
    CrosshairInteraction

An axis interaction that draws horizontal and vertical crosshair lines following
the mouse cursor, with an optional coordinate label.

The crosshair lines are drawn in data coordinates so they automatically
adjust when the axis is zoomed or panned.

# Fields
- `color`: Line color (default: `RGBAf(0, 0, 0, 0.5)`)
- `linewidth`: Line width in pixels (default: `1.0f0`)
- `linestyle`: Line style, e.g. `:dash`, `nothing` for solid (default: `nothing`)
- `enabled`: Whether the crosshair is currently active (default: `true`)
- `show_label`: Whether to display coordinate values near the cursor (default: `true`)
- `label_fontsize`: Font size for the coordinate label (default: `12.0f0`)
- `label_color`: Color for the coordinate label text (default: `:black`)
- `hline`: The horizontal line plot (set during registration)
- `vline`: The vertical line plot (set during registration)
- `label_plot`: The text label plot (set during registration)

# Usage
```julia
ax = Axis(fig[1,1])
crosshair = enable_crosshair!(ax)

# later:
disable_crosshair!(ax)
```
"""
mutable struct CrosshairInteraction
    color::Observable{RGBAf}
    linewidth::Observable{Float32}
    linestyle::Observable{Any}
    enabled::Observable{Bool}
    show_label::Observable{Bool}
    label_fontsize::Observable{Float32}
    label_color::Observable{Any}
    # visual elements, populated during registration_setup!
    hline::Union{Nothing, Plot}
    vline::Union{Nothing, Plot}
    label_plot::Union{Nothing, Plot}
    # internal state
    _line_points::Union{Nothing, Observable{Vector{Point2f}}}
    _label_position::Union{Nothing, Observable{Point2f}}
    _label_text::Union{Nothing, Observable{String}}
end

function CrosshairInteraction(;
        color = RGBAf(0, 0, 0, 0.5),
        linewidth = 1.0f0,
        linestyle = nothing,
        enabled = true,
        show_label = true,
        label_fontsize = 12.0f0,
        label_color = :black,
    )
    return CrosshairInteraction(
        color isa Observable ? color : Observable{RGBAf}(to_color(color)),
        linewidth isa Observable ? linewidth : Observable{Float32}(Float32(linewidth)),
        linestyle isa Observable ? linestyle : Observable{Any}(linestyle),
        enabled isa Observable ? enabled : Observable{Bool}(enabled),
        show_label isa Observable ? show_label : Observable{Bool}(show_label),
        label_fontsize isa Observable ? label_fontsize : Observable{Float32}(Float32(label_fontsize)),
        label_color isa Observable ? label_color : Observable{Any}(label_color),
        nothing, nothing, nothing,
        nothing, nothing, nothing,
    )
end

function registration_setup!(ax::Axis, interaction::CrosshairInteraction)
    # Create an overlay scene that sits on top of ax.scene for the crosshair lines.
    # We plot into ax.scene so lines are in data coordinates and respond to zoom/pan.
    scene = ax.scene

    # Observable holding [hline_start, hline_end, vline_start, vline_end]
    line_points = Observable(Point2f[Point2f(0, 0), Point2f(0, 0), Point2f(0, 0), Point2f(0, 0)])
    interaction._line_points = line_points

    # The crosshair linesegments: two segments (horizontal + vertical)
    lineplot = linesegments!(
        scene, line_points,
        color = interaction.color,
        linewidth = interaction.linewidth,
        linestyle = interaction.linestyle,
        visible = interaction.enabled,
        inspectable = false,
    )
    # render in front of data but behind axis decorations
    translate!(lineplot, 0, 0, 500)
    interaction.hline = lineplot
    interaction.vline = lineplot  # single plot for both lines

    # Coordinate label — plotted in the blockscene (pixel space) so text doesn't scale
    label_position = Observable(Point2f(0, 0))
    label_text = Observable("")
    interaction._label_position = label_position
    interaction._label_text = label_text

    label_visible = lift((e, s) -> e && s, interaction.enabled, interaction.show_label)

    label_plot = text!(
        ax.blockscene, label_position,
        text = label_text,
        fontsize = interaction.label_fontsize,
        color = interaction.label_color,
        visible = label_visible,
        inspectable = false,
        align = (:left, :bottom),
        offset = (8.0f0, 8.0f0),
        space = :pixel,
    )
    translate!(label_plot, 0, 0, 1000)
    interaction.label_plot = label_plot

    return
end

function deregistration_cleanup!(ax::Axis, interaction::CrosshairInteraction)
    if !isnothing(interaction.hline)
        delete!(ax.scene, interaction.hline)
        interaction.hline = nothing
        interaction.vline = nothing
    end
    if !isnothing(interaction.label_plot)
        delete!(ax.blockscene, interaction.label_plot)
        interaction.label_plot = nothing
    end
    interaction._line_points = nothing
    interaction._label_position = nothing
    interaction._label_text = nothing
    return
end

function process_interaction(interaction::CrosshairInteraction, event::MouseEvent, ax::Axis)
    interaction.enabled[] || return Consume(false)

    if event.type === MouseEventTypes.over || event.type === MouseEventTypes.enter ||
       event.type === MouseEventTypes.leftdrag || event.type === MouseEventTypes.rightdrag

        # event.data is already in data coordinates (pre-transform)
        data_pos = event.data

        # Clamp to current axis limits
        lims = ax.finallimits[]
        xmin, ymin = minimum(lims)
        xmax, ymax = maximum(lims)

        x = clamp(data_pos[1], xmin, xmax)
        y = clamp(data_pos[2], ymin, ymax)

        # Update crosshair line points (in data space)
        # [hline_start, hline_end, vline_start, vline_end]
        if !isnothing(interaction._line_points)
            interaction._line_points[] = Point2f[
                Point2f(xmin, y), Point2f(xmax, y),  # horizontal line
                Point2f(x, ymin), Point2f(x, ymax),  # vertical line
            ]
        end

        # Update label position (in pixel space for blockscene)
        if !isnothing(interaction._label_position) && interaction.show_label[]
            # Project the data point to pixel coordinates within the blockscene
            px_pos = project(ax.scene, Point2f(x, y))
            scene_origin = origin(viewport(ax.scene)[])
            interaction._label_position[] = Point2f(px_pos .+ scene_origin)
            interaction._label_text[] = @sprintf("(%.4g, %.4g)", x, y)
        end

        return Consume(false)  # don't consume — let other interactions (pan, zoom) work

    elseif event.type === MouseEventTypes.out
        # Hide lines when mouse leaves the axis
        if !isnothing(interaction._line_points)
            # Move lines to a degenerate position off-screen
            lims = ax.finallimits[]
            xmin, ymin = minimum(lims)
            interaction._line_points[] = Point2f[
                Point2f(xmin, ymin), Point2f(xmin, ymin),
                Point2f(xmin, ymin), Point2f(xmin, ymin),
            ]
        end
        if !isnothing(interaction._label_text)
            interaction._label_text[] = ""
        end
        return Consume(false)
    end

    return Consume(false)
end

# No-op for other event types (scroll, keys)
function process_interaction(::CrosshairInteraction, ::ScrollEvent, ::Axis)
    return Consume(false)
end

function process_interaction(::CrosshairInteraction, ::KeysEvent, ::Axis)
    return Consume(false)
end


"""
    enable_crosshair!(ax::Axis; kwargs...) -> CrosshairInteraction

Enable a crosshair cursor on `ax`. The crosshair draws horizontal and vertical
lines that follow the mouse, spanning the full axis extent in data coordinates.

Returns the `CrosshairInteraction` object, which can be used to modify
appearance via its observable fields.

# Keyword Arguments
- `color = RGBAf(0, 0, 0, 0.5)`: Line color
- `linewidth = 1.0f0`: Line width
- `linestyle = nothing`: Line style (`:dash`, `:dot`, etc.)
- `show_label = true`: Show coordinate label near cursor
- `label_fontsize = 12.0f0`: Font size for coordinate label
- `label_color = :black`: Color for coordinate label

# Example
```julia
fig = Figure()
ax = Axis(fig[1,1])
lines!(ax, 1:100, randn(100))

ch = enable_crosshair!(ax; color = :red, linewidth = 2)

# Disable later:
disable_crosshair!(ax)
```
"""
function enable_crosshair!(ax::Axis; kwargs...)
    interaction = CrosshairInteraction(; kwargs...)
    register_interaction!(ax, :crosshair, interaction)
    return interaction
end

"""
    disable_crosshair!(ax::Axis)

Remove the crosshair interaction from `ax`, cleaning up all visual elements.
"""
function disable_crosshair!(ax::Axis)
    deregister_interaction!(ax, :crosshair)
    return nothing
end
