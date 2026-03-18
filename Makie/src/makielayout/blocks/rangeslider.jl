function initialize_block!(rs::RangeSlider)

    blockscene = rs.blockscene

    onany(rs.linewidth, rs.horizontal) do lw, horizontal
        if horizontal
            rs.layoutobservables.autosize[] = (nothing, Float32(lw))
        else
            rs.layoutobservables.autosize[] = (Float32(lw), nothing)
        end
    end

    sliderbox = lift(identity, blockscene, rs.layoutobservables.computedbbox)

    endpoints = lift(blockscene, sliderbox, rs.horizontal) do bb, horizontal
        h = height(bb)
        w = width(bb)

        if horizontal
            y = bottom(bb) + h / 2
            [
                Point2f(left(bb) + h / 2, y),
                Point2f(right(bb) - h / 2, y),
            ]
        else
            x = left(bb) + w / 2
            [
                Point2f(x, bottom(bb) + w / 2),
                Point2f(x, top(bb) - w / 2),
            ]
        end
    end

    # the indices of the selected values in the slider's range
    selected_indices = Observable((1, 1))
    setfield!(rs, :selected_indices, selected_indices)

    # the fractions on the slider corresponding to selected_indices
    # only used after dragging stops
    sliderfractions = lift(blockscene, rs.selected_indices, rs.range) do is, r
        map(is) do i
            (i - 1) / (length(r) - 1)
        end
    end

    dragging = Observable(false)

    # what the slider actually displays during dragging (may not snap to range)
    displayed_sliderfractions = Observable((0.0, 0.0))
    setfield!(rs, :displayed_sliderfractions, displayed_sliderfractions)

    on(blockscene, sliderfractions) do fracs
        if !dragging[]
            displayed_sliderfractions[] = fracs
        end
    end

    # when the range changes, snap to closest values
    on(blockscene, rs.range) do rng
        rs.selected_indices[] = closest_index.(Ref(rng), rs.interval[])
    end

    on(blockscene, rs.selected_indices) do is
        rs.interval[] = getindex.(Ref(rs.range[]), is)
    end

    # initialize with startvalues or full range
    rs.selected_indices[] = if rs.startvalues[] === Makie.automatic
        (1, lastindex(rs.range[]))
    else
        closest_index.(Ref(rs.range[]), rs.startvalues[])
    end

    middlepoints = lift(blockscene, endpoints, displayed_sliderfractions) do ep, sfs
        [Point2f(ep[1] .+ sf .* (ep[2] .- ep[1])) for sf in sfs]
    end

    linepoints = lift(blockscene, endpoints, middlepoints) do eps, middles
        [eps[1], middles[1], middles[1], middles[2], middles[2], eps[2]]
    end

    linecolors = lift(blockscene, rs.color_active_dimmed, rs.color_inactive) do ca, ci
        [ci, ca, ci]
    end

    endbuttoncolors = lift(blockscene, rs.color_active_dimmed, rs.color_inactive) do ca, ci
        [ci, ci]
    end

    endbuttons = scatter!(
        blockscene, endpoints, color = endbuttoncolors,
        markersize = rs.linewidth, strokewidth = 0, inspectable = false, marker = Circle
    )

    linesegs = linesegments!(
        blockscene, linepoints, color = linecolors,
        linewidth = rs.linewidth, inspectable = false
    )

    state = Observable(:none)
    button_magnifications = lift(blockscene, state) do state
        if state === :none
            [1.0, 1.0]
        elseif state === :min
            [1.25, 1.0]
        elseif state === :both
            [1.25, 1.25]
        else
            [1.0, 1.25]
        end
    end
    buttonsizes = @lift($(rs.linewidth) .* $button_magnifications)
    buttons = scatter!(
        blockscene, middlepoints, color = rs.color_active, strokewidth = 0,
        markersize = buttonsizes, inspectable = false, marker = Circle
    )

    mouseevents = addmouseevents!(blockscene, rs.layoutobservables.computedbbox)

    # track where a drag started for center-drag mode
    startfraction = Ref(0.0)
    start_disp_fractions = Ref((0.0, 0.0))
    startindices = Ref((1, 1))

    onmouseleftdrag(mouseevents) do event

        dragging[] = true
        fraction = if rs.horizontal[]
            (event.px[1] - endpoints[][1][1]) / (endpoints[][2][1] - endpoints[][1][1])
        else
            (event.px[2] - endpoints[][1][2]) / (endpoints[][2][2] - endpoints[][1][2])
        end
        fraction = clamp(fraction, 0, 1)

        if state[] in (:min, :max)
            if rs.snap[]
                snapindex = closest_fractionindex(rs.range[], fraction)
                fraction = (snapindex - 1) / (length(rs.range[]) - 1)
            end
            if state[] === :min
                # if mouse crosses over current max, swap
                if fraction > displayed_sliderfractions[][2]
                    state[] = :max
                    displayed_sliderfractions[] = (displayed_sliderfractions[][2], fraction)
                else
                    displayed_sliderfractions[] = (fraction, displayed_sliderfractions[][2])
                end
            else
                # if mouse crosses over current min, swap
                if fraction < displayed_sliderfractions[][1]
                    state[] = :min
                    displayed_sliderfractions[] = (fraction, displayed_sliderfractions[][1])
                else
                    displayed_sliderfractions[] = (displayed_sliderfractions[][1], fraction)
                end
            end
            newindices = closest_fractionindex.(Ref(rs.range[]), displayed_sliderfractions[])

            if rs.selected_indices[] != newindices
                rs.selected_indices[] = newindices
            end
        elseif state[] === :both
            fracdif = fraction - startfraction[]

            clamped_fracdif = clamp(fracdif, -start_disp_fractions[][1], 1 - start_disp_fractions[][2])

            ntarget = round(Int, length(rs.range[]) * clamped_fracdif)

            nlow = -startindices[][1] + 1
            nhigh = length(rs.range[]) - startindices[][2]
            nchange = clamp(ntarget, nlow, nhigh)

            newindices = startindices[] .+ nchange

            displayed_sliderfractions[] = if rs.snap[]
                (newindices .- 1) ./ (length(rs.range[]) - 1)
            else
                start_disp_fractions[] .+ clamped_fracdif
            end

            if rs.selected_indices[] != newindices
                rs.selected_indices[] = newindices
            end
        end

        return Consume(true)
    end

    onmouseleftdragstop(mouseevents) do event
        dragging[] = false
        # snap to closest legal values
        sliderfractions[] = sliderfractions[]
        return Consume(true)
    end

    onmouseleftdown(mouseevents) do event

        pos = event.px

        dim = rs.horizontal[] ? 1 : 2
        frac = clamp(
            (pos[dim] - endpoints[][1][dim]) / (endpoints[][2][dim] - endpoints[][1][dim]),
            0, 1
        )

        startfraction[] = frac
        startindices[] = rs.selected_indices[]
        start_disp_fractions[] = displayed_sliderfractions[]

        if state[] in (:both, :none)
            return Consume(true)
        end

        newindex = closest_fractionindex(rs.range[], frac)
        if abs(newindex - rs.selected_indices[][1]) < abs(newindex - rs.selected_indices[][2])
            rs.selected_indices[] = (newindex, rs.selected_indices[][2])
        else
            rs.selected_indices[] = (rs.selected_indices[][1], newindex)
        end

        return Consume(true)
    end

    onmouseleftdoubleclick(mouseevents) do event
        rs.selected_indices[] = if rs.startvalues[] === Makie.automatic
            (1, lastindex(rs.range[]))
        else
            closest_index.(Ref(rs.range[]), rs.startvalues[])
        end

        return Consume(true)
    end

    onmouseover(mouseevents) do event
        fraction = if rs.horizontal[]
            (event.px[1] - endpoints[][1][1]) / (endpoints[][2][1] - endpoints[][1][1])
        else
            (event.px[2] - endpoints[][1][2]) / (endpoints[][2][2] - endpoints[][1][2])
        end
        fraction = clamp(fraction, 0, 1)

        buttondistance = displayed_sliderfractions[][2] - displayed_sliderfractions[][1]

        state[] = if fraction < displayed_sliderfractions[][1] + 0.25 * buttondistance
            :min
        elseif fraction < displayed_sliderfractions[][1] + 0.75 * buttondistance
            :both
        else
            :max
        end

        return Consume(false)
    end

    onmouseout(mouseevents) do event
        state[] = :none
        return Consume(false)
    end

    # trigger autosize through linewidth for first layout
    notify(rs.linewidth)

    return
end


"""
    set_close_to!(rangeslider::RangeSlider, v1, v2) -> (closest_low, closest_high)

Set the `rangeslider` to the values in its range that are closest to `v1` and `v2`,
and return those values ordered (min, max).

This function should be used to set slider values programmatically, rather than
mutating `interval` directly, which doesn't update the slider visually.
"""
function set_close_to!(rangeslider::RangeSlider, v1, v2)
    mima = minmax(v1, v2)
    indices = closest_index.(Ref(rangeslider.range[]), mima)
    rangeslider.selected_indices[] = indices
    return getindex.(Ref(rangeslider.range[]), indices)
end
