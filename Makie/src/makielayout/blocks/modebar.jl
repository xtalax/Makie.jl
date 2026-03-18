"""
    _find_axes(target)

Return a vector of `Axis` objects associated with `target`.
`target` can be a `Figure` (returns all Axis in fig.content) or an `Axis` (returns itself).
"""
function _find_axes(fig::Figure)
    return filter(c -> c isa Axis, fig.content)
end
_find_axes(ax::Axis) = [ax]

"""
    initialize_block!(modebar::Modebar; target)

Initialize a Modebar block that provides Zoom, Pan, Reset, and Save toolbar buttons.

The modebar attaches to a `Figure` or `Axis` and provides interactive controls:
- **Zoom** — activates/deactivates rectangle zoom interaction on all target axes
- **Pan** — activates/deactivates drag-pan interaction on all target axes
- **Reset** — resets axis limits to auto via `autolimits!`
- **Save** — saves the figure as a PNG file

# Usage
```julia
fig = Figure()
ax = Axis(fig[1, 1])
lines!(ax, 1:10)
modebar = Modebar(fig)  # attach to figure
# or
modebar = Modebar(ax)   # attach to specific axis
```
"""
function initialize_block!(modebar::Modebar; target)
    scene = modebar.blockscene
    axes = _find_axes(target)
    fig = target isa Figure ? target : target.parent

    # Button definitions: (label, action_symbol)
    button_defs = [
        ("Z", :zoom),
        ("P", :pan),
        ("R", :reset),
        ("S", :save),
    ]

    n_buttons = length(button_defs)

    # Create a subscene for the modebar content within the computed bbox
    subarea = lift(scene, modebar.layoutobservables.computedbbox) do bbox
        round_to_IRect2D(bbox)
    end
    subscene = Scene(scene, subarea, camera = campixel!)

    # Draw semi-transparent background
    bar_rect = lift(scene, modebar.layoutobservables.computedbbox) do bbox
        BBox(0, width(bbox), 0, height(bbox))
    end
    bg_points = lift(roundedrectvertices, scene, bar_rect, modebar.cornerradius, modebar.cornersegments)
    poly!(subscene, bg_points; color = modebar.backgroundcolor, strokewidth = 1.0f0,
          strokecolor = modebar.framecolor, inspectable = false)

    # Active mode tracking: :none, :zoom, or :pan
    active_mode = Observable{Symbol}(:none)

    # Create each button
    for (idx, (label, action)) in enumerate(button_defs)
        btn_rect = lift(scene, bar_rect, modebar.buttonsize, modebar.buttongap) do br, bsize, bgap
            x_offset = (idx - 1) * (bsize + bgap)
            BBox(x_offset, x_offset + bsize, 0, height(br))
        end

        # Button color depends on active state
        btn_color = lift(scene, active_mode) do mode
            if action === :zoom && mode === :zoom
                return to_color(modebar.buttoncolor_active[])
            elseif action === :pan && mode === :pan
                return to_color(modebar.buttoncolor_active[])
            else
                return to_color(modebar.buttoncolor[])
            end
        end

        btn_points = lift(roundedrectvertices, scene, btn_rect, modebar.cornerradius, modebar.cornersegments)
        poly!(subscene, btn_points; color = btn_color, strokewidth = 0.5f0,
              strokecolor = modebar.framecolor, inspectable = false)

        # Label text centered in button
        btn_center = lift(scene, btn_rect) do br
            Point2f(left(br) + 0.5f0 * width(br), bottom(br) + 0.5f0 * height(br))
        end
        lbl = text!(subscene, btn_center; text = label,
                     fontsize = modebar.fontsize, font = modebar.font,
                     color = modebar.labelcolor, align = (:center, :center),
                     markerspace = :data, inspectable = false)
        translate!(lbl, 0, 0, 1)

        # Mouse events for this button
        mouseevents = addmouseevents!(subscene, btn_rect)

        onmouseleftclick(mouseevents) do event
            _modebar_action!(action, active_mode, axes, fig)
            return Consume(true)
        end
    end

    # Compute autosize based on button count
    onany(scene, modebar.buttonsize, modebar.buttongap) do bsize, bgap
        w = n_buttons * bsize + (n_buttons - 1) * bgap
        modebar.layoutobservables.autosize[] = (w, bsize)
    end

    # Initial size trigger
    notify(modebar.buttonsize)
    notify(modebar.layoutobservables.suggestedbbox)

    return
end

"""
    _modebar_action!(action, active_mode, axes, fig)

Execute the modebar button action. Handles mode toggling for zoom/pan,
limit reset, and figure save.
"""
function _modebar_action!(action::Symbol, active_mode, axes, fig)
    if action === :zoom
        if active_mode[] === :zoom
            # Deactivate zoom mode — restore default interactions
            for ax in axes
                _restore_default_interactions!(ax)
            end
            active_mode[] = :none
        else
            # Activate zoom mode — enable rectangle zoom, disable pan
            for ax in axes
                _activate_zoom_mode!(ax)
            end
            active_mode[] = :zoom
        end

    elseif action === :pan
        if active_mode[] === :pan
            # Deactivate pan mode
            for ax in axes
                _restore_default_interactions!(ax)
            end
            active_mode[] = :none
        else
            # Activate pan mode — enable drag pan, disable rectangle zoom
            for ax in axes
                _activate_pan_mode!(ax)
            end
            active_mode[] = :pan
        end

    elseif action === :reset
        for ax in axes
            autolimits!(ax)
        end
        # Also exit any special mode
        for ax in axes
            _restore_default_interactions!(ax)
        end
        active_mode[] = :none

    elseif action === :save
        # Save to a timestamped PNG in the current directory
        filename = "makie_figure_$(Dates.format(Dates.now(), "yyyymmdd_HHMMSS")).png"
        try
            save(filename, fig)
        catch e
            @warn "Modebar save failed" exception = e
        end
    end

    return
end

"""
    _activate_zoom_mode!(ax::Axis)

Enable rectangle zoom and disable drag-pan on the given axis.
"""
function _activate_zoom_mode!(ax::Axis)
    iacts = interactions(ax)
    haskey(iacts, :rectanglezoom) && activate_interaction!(ax, :rectanglezoom)
    haskey(iacts, :dragpan) && deactivate_interaction!(ax, :dragpan)
    return
end

"""
    _activate_pan_mode!(ax::Axis)

Enable drag-pan and disable rectangle zoom on the given axis.
"""
function _activate_pan_mode!(ax::Axis)
    iacts = interactions(ax)
    haskey(iacts, :dragpan) && activate_interaction!(ax, :dragpan)
    haskey(iacts, :rectanglezoom) && deactivate_interaction!(ax, :rectanglezoom)
    return
end

"""
    _restore_default_interactions!(ax::Axis)

Restore both rectangle zoom and drag-pan to their default active state.
"""
function _restore_default_interactions!(ax::Axis)
    iacts = interactions(ax)
    haskey(iacts, :rectanglezoom) && activate_interaction!(ax, :rectanglezoom)
    haskey(iacts, :dragpan) && activate_interaction!(ax, :dragpan)
    return
end
