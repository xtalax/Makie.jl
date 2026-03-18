"""
    AnimationControls(fig_or_scene; kwargs...)

A composite widget providing animation playback controls: a play/pause button,
a frame scrubber slider, and a frame counter label.

Designed to attach to a `MakieAnimation` object via the `animation` attribute
for bidirectional synchronization, or to be used standalone with manual
observation of `frame` and `playing` observables.

## Example

```julia
# Standalone usage
controls = AnimationControls(fig[2, 1], total_frames = 100)
on(controls.frame) do idx
    # update your plot for frame idx
end
on(controls.playing) do is_playing
    # start/stop your animation loop
end

# Attached to an animation
controls = AnimationControls(fig[2, 1], animation = anim)
```
"""
@Block AnimationControls begin
    @attributes begin
        "The horizontal alignment of the block in its suggested bounding box."
        halign = :center
        "The vertical alignment of the block in its suggested bounding box."
        valign = :center
        "The width setting of the block."
        width = Auto()
        "The height setting of the block."
        height = 40
        "Controls if the parent layout can adjust to this block's width"
        tellwidth::Bool = true
        "Controls if the parent layout can adjust to this block's height"
        tellheight::Bool = true
        "The align mode of the block in its parent GridLayout."
        alignmode = Inside()

        "The current frame index (1-based)"
        frame::Int = 1
        "Total number of frames"
        total_frames::Int = 1
        "Whether the animation is currently playing"
        playing::Bool = false
        "The animation object to synchronize with (optional, any type)"
        animation::Any = nothing

        "Width reserved for the play/pause button area"
        buttonsize::Float32 = 30.0f0
        "Width reserved for the frame label on the right"
        labelwidth::Float32 = 60.0f0
        "Color of the slider track (inactive portion)"
        color_inactive::RGBAf = RGBf(0.94, 0.94, 0.94)
        "Color of the slider track (active portion) when dimmed"
        color_active_dimmed::RGBAf = COLOR_ACCENT_DIMMED[]
        "Color of the slider handle and active track"
        color_active::RGBAf = COLOR_ACCENT[]
        "Diameter of the slider handle"
        handlesize::Float32 = 15.0f0
        "Width of the slider track line"
        linewidth::Float32 = 6.0f0
        "Font size for the play icon and frame label"
        fontsize::Float32 = 12.0f0
        "Font for the frame label"
        font = :regular
        "Color of text elements"
        textcolor::RGBAf = RGBAf(0, 0, 0, 1)
        "Color of the play button background"
        buttoncolor::RGBAf = RGBf(0.94, 0.94, 0.94)
        "Color of the play button when hovered"
        buttoncolor_hover::RGBAf = COLOR_ACCENT_DIMMED[]
        "Color of the play button when pressed"
        buttoncolor_active::RGBAf = COLOR_ACCENT[]
        "Corner radius of the play button"
        buttoncornerradius::Int = 4
        "Number of segments per rounded corner of the play button"
        buttoncornersegments::Int = 10
    end
end

function initialize_block!(controls::AnimationControls)

    topscene = controls.blockscene
    bbox = controls.layoutobservables.computedbbox

    # --- Autosize: fixed height, flexible width ---
    controls.layoutobservables.autosize[] = (nothing, Float32(40))

    # --- Region computation ---
    # Split the bounding box into three horizontal regions:
    #   [play button] [slider track] [frame label]

    button_rect = lift(topscene, bbox, controls.buttonsize) do bb, bsz
        bsz = min(bsz, width(bb) * 0.2f0)  # don't let button consume too much
        BBox(left(bb), left(bb) + bsz, bottom(bb), top(bb))
    end

    label_rect = lift(topscene, bbox, controls.labelwidth) do bb, lw
        lw = min(lw, width(bb) * 0.3f0)
        BBox(right(bb) - lw, right(bb), bottom(bb), top(bb))
    end

    # Slider track endpoints (horizontal, vertically centered)
    slider_endpoints = lift(topscene, bbox, controls.buttonsize, controls.labelwidth,
                            controls.handlesize) do bb, bsz, lw, hs
        bsz = min(bsz, width(bb) * 0.2f0)
        lw = min(lw, width(bb) * 0.3f0)
        pad = hs / 2 + 2  # half-handle plus a little gap
        y = bottom(bb) + height(bb) / 2
        x0 = left(bb) + bsz + pad
        x1 = right(bb) - lw - pad
        [Point2f(x0, y), Point2f(max(x1, x0 + 1), y)]
    end

    # --- Frame-to-fraction mapping ---

    # Displayed slider fraction (0..1), tracks handle position including during drag
    displayed_fraction = Observable(0.0)
    dragging = Observable(false)

    # Canonical fraction derived from frame/total_frames (used when not dragging)
    canonical_fraction = lift(topscene, controls.frame, controls.total_frames) do f, total
        total <= 1 ? 0.0 : clamp((f - 1) / (total - 1), 0.0, 1.0)
    end

    on(topscene, canonical_fraction) do frac
        if !dragging[]
            displayed_fraction[] = frac
        end
    end

    # --- Slider visuals ---

    middlepoint = lift(topscene, slider_endpoints, displayed_fraction) do ep, sf
        Point2f(ep[1] .+ sf .* (ep[2] .- ep[1]))
    end

    linepoints = lift(topscene, slider_endpoints, middlepoint) do eps, mid
        [eps[1], mid, mid, eps[2]]
    end

    linecolors = lift(topscene, controls.color_active_dimmed, controls.color_inactive) do ca, ci
        [ca, ci]
    end

    # Track end-caps
    scatter!(
        topscene, slider_endpoints, color = linecolors,
        markersize = controls.linewidth, strokewidth = 0,
        inspectable = false, marker = Circle
    )

    # Track segments (active left, inactive right)
    linesegments!(
        topscene, linepoints, color = linecolors,
        linewidth = controls.linewidth, inspectable = false
    )

    # Draggable handle
    handle_magnification = Observable(1.0)
    handle_markersize = lift(*, topscene, controls.handlesize, handle_magnification)

    scatter!(
        topscene, middlepoint, color = controls.color_active,
        strokewidth = 0, markersize = handle_markersize,
        inspectable = false, marker = Circle
    )

    # --- Slider drag interaction ---
    # We put mouse events on the full bounding box, then check regions manually
    # for the button vs slider. This avoids needing overlapping mouse areas.
    # However, following Slider's pattern more closely, we use a dedicated rect
    # for the slider region.

    slider_bbox = lift(topscene, bbox, controls.buttonsize, controls.labelwidth) do bb, bsz, lw
        bsz = min(bsz, width(bb) * 0.2f0)
        lw = min(lw, width(bb) * 0.3f0)
        BBox(left(bb) + bsz, right(bb) - lw, bottom(bb), top(bb))
    end

    slider_mouseevents = addmouseevents!(topscene, slider_bbox)

    onmouseleftdrag(slider_mouseevents) do event
        dragging[] = true
        ep = slider_endpoints[]
        fraction = clamp(
            (event.px[1] - ep[1][1]) / (ep[2][1] - ep[1][1]),
            0.0, 1.0
        )
        displayed_fraction[] = fraction

        total = controls.total_frames[]
        newframe = if total <= 1
            1
        else
            clamp(round(Int, fraction * (total - 1)) + 1, 1, total)
        end
        if controls.frame[] != newframe
            controls.frame[] = newframe
        end
        return Consume(true)
    end

    onmouseleftdragstop(slider_mouseevents) do event
        dragging[] = false
        # snap to canonical position
        displayed_fraction[] = canonical_fraction[]
        linecolors[] = [controls.color_active_dimmed[], controls.color_inactive[]]
        return Consume(true)
    end

    onmouseleftdown(slider_mouseevents) do event
        ep = slider_endpoints[]
        fraction = clamp(
            (event.px[1] - ep[1][1]) / (ep[2][1] - ep[1][1]),
            0.0, 1.0
        )
        total = controls.total_frames[]
        newframe = if total <= 1
            1
        else
            clamp(round(Int, fraction * (total - 1)) + 1, 1, total)
        end
        controls.frame[] = newframe
        return Consume(true)
    end

    onmouseenter(slider_mouseevents) do event
        handle_magnification[] = 1.25
        return Consume(false)
    end

    onmouseout(slider_mouseevents) do event
        handle_magnification[] = 1.0
        linecolors[] = [controls.color_active_dimmed[], controls.color_inactive[]]
        return Consume(false)
    end

    # --- Play/Pause button ---

    button_center = lift(topscene, button_rect) do br
        Point2f(left(br) + width(br) / 2, bottom(br) + height(br) / 2)
    end

    # Button background (rounded rect in a subscene like Button does)
    button_subarea = lift(topscene, button_rect) do br
        round_to_IRect2D(br)
    end
    button_subscene = Scene(topscene, button_subarea, camera = campixel!)

    # Rect local to the subscene (origin at 0,0)
    button_local_rect = lift(topscene, button_rect) do br
        BBox(0, width(br), 0, height(br))
    end

    button_mousestate = Observable(:out)

    bcolors = (;
        out = controls.buttoncolor,
        hover = controls.buttoncolor_hover,
        active = controls.buttoncolor_active
    )
    bcolor = Observable{RGBAf}()
    map!((s, _...) -> to_color(bcolors[s][]), topscene, bcolor, button_mousestate,
         controls.buttoncolor, controls.buttoncolor_hover, controls.buttoncolor_active)

    button_vertices = lift(roundedrectvertices, topscene, button_local_rect,
                           controls.buttoncornerradius, controls.buttoncornersegments)

    poly!(
        button_subscene, button_vertices, color = bcolor,
        strokewidth = 0, inspectable = false
    )

    # Play/pause icon text
    play_label = lift(topscene, controls.playing) do p
        p ? "\u23F8" : "\u25B6"  # ⏸ or ▶
    end

    button_text_pos = lift(topscene, button_local_rect) do br
        Point2f(left(br) + width(br) / 2, bottom(br) + height(br) / 2)
    end

    play_text = text!(
        button_subscene, button_text_pos, text = play_label,
        fontsize = controls.fontsize, color = controls.textcolor,
        align = (:center, :center), markerspace = :data, inspectable = false
    )
    translate!(play_text, 0, 0, 1)

    # Button mouse interaction
    button_mouseevents = addmouseevents!(topscene, button_rect)

    onmouseover(button_mouseevents) do _
        button_mousestate[] = :hover
        return Consume(false)
    end

    onmouseout(button_mouseevents) do _
        button_mousestate[] = :out
        return Consume(false)
    end

    onmouseleftdown(button_mouseevents) do _
        button_mousestate[] = :active
        return Consume(true)
    end

    onmouseleftup(button_mouseevents) do _
        button_mousestate[] = :hover
        return Consume(true)
    end

    onmouseleftclick(button_mouseevents) do _
        controls.playing[] = !controls.playing[]
        return Consume(true)
    end

    # --- Frame label ---

    label_text = lift(topscene, controls.frame, controls.total_frames) do f, total
        "$f / $total"
    end

    label_pos = lift(topscene, label_rect) do lr
        Point2f(left(lr) + width(lr) / 2, bottom(lr) + height(lr) / 2)
    end

    text!(
        topscene, label_pos, text = label_text,
        fontsize = controls.fontsize, font = controls.font,
        color = controls.textcolor, align = (:center, :center),
        markerspace = :data, inspectable = false
    )

    # --- Animation bidirectional sync ---

    _setup_animation_sync!(controls)

    # React to animation being set/changed after construction
    on(topscene, controls.animation) do _
        _setup_animation_sync!(controls)
    end

    # Trigger initial layout
    notify(controls.layoutobservables.suggestedbbox)

    return controls
end

# Bidirectional sync between controls and an animation object.
# The animation object is expected to have:
#   - current_frame::Observable{Int}
#   - playing::Observable{Bool}
#   - seek!(anim, frame_idx)
#   - resume!(anim)  /  pause!(anim)
# If the animation is `nothing`, this is a no-op.
function _setup_animation_sync!(controls::AnimationControls)
    anim = controls.animation[]
    anim === nothing && return

    topscene = controls.blockscene

    # Animation -> Controls: frame sync
    if hasproperty(anim, :current_frame) && anim.current_frame isa Observable
        on(topscene, anim.current_frame) do frame_idx
            if controls.frame[] != frame_idx
                controls.frame[] = frame_idx
            end
        end
    end

    # Animation -> Controls: playing state
    if hasproperty(anim, :playing) && anim.playing isa Observable
        on(topscene, anim.playing) do is_playing
            if controls.playing[] != is_playing
                controls.playing[] = is_playing
            end
        end
    end

    # Controls -> Animation: seek on frame change
    on(topscene, controls.frame) do frame_idx
        if hasproperty(anim, :current_frame) && anim.current_frame isa Observable
            if anim.current_frame[] != frame_idx
                if applicable(seek!, anim, frame_idx)
                    seek!(anim, frame_idx)
                else
                    anim.current_frame[] = frame_idx
                end
            end
        end
    end

    # Controls -> Animation: play/pause toggle
    on(topscene, controls.playing) do is_playing
        if is_playing
            applicable(resume!, anim) && resume!(anim)
        else
            applicable(pause!, anim) && pause!(anim)
        end
    end

    # Initialize total_frames from animation if it exposes a frame count
    if hasproperty(anim, :total_frames)
        tf = anim.total_frames
        val = tf isa Observable ? tf[] : tf
        if val isa Integer && val > 0
            controls.total_frames[] = Int(val)
        end
    end

    return nothing
end
