"""
    indicator(value; kwargs...)

Displays a single metric value as either a large number (`:number` mode) or an
angular gauge / speedometer (`:gauge` mode).

In **number** mode the value is rendered as centred text with an optional delta
indicator (relative to `reference`).

In **gauge** mode a coloured arc is drawn from `gauge_range[1]` to
`gauge_range[2]`, optionally segmented into coloured steps, with a needle
pointing at `value`.
"""
@recipe Indicator (value,) begin
    "Reference value used to compute the delta.  `nothing` disables the delta display."
    reference = nothing
    "Display mode – `:gauge` for an angular gauge, `:number` for a big-number display."
    mode = :gauge

    # --- Gauge-specific ---
    "The (min, max) range of the gauge scale."
    gauge_range = (0, 100)
    """
    Optional coloured zones on the gauge arc, given as a vector of
    `(start, stop, color)` tuples – e.g. `[(0,50,:green),(50,80,:yellow),(80,100,:red)]`.
    """
    gauge_steps = nothing
    "If set, draws a threshold marker line at this value on the gauge."
    threshold = nothing
    "Line width of the background gauge arc."
    gauge_linewidth = 10
    "Color of the gauge arc background (when no `gauge_steps` are provided)."
    gauge_color = :lightgray
    "Color of the needle."
    needle_color = :black
    "Length of the needle relative to the gauge radius (0–1)."
    needle_length = 0.85

    # --- Number display ---
    "Font size of the main value text."
    numbersize = 40
    "Font size of the delta text."
    deltasize = 20
    "Color of the main value text."
    numbercolor = :black
    "Color used for a positive delta."
    delta_positive_color = :green
    "Color used for a negative delta."
    delta_negative_color = :red

    mixin_generic_plot_attributes()...
end

function convert_arguments(::Type{<:Indicator}, value::Real)
    return (Float64(value),)
end

function plot!(p::Indicator)
    # -----------------------------------------------------------------
    # Gauge mode — arc + optional coloured steps + needle + value text
    # -----------------------------------------------------------------
    map!(p, [:value, :gauge_range, :mode], :gauge_visible) do _v, _gr, mode
        return mode === :gauge
    end

    map!(p, [:value, :gauge_range, :mode], :number_visible) do _v, _gr, mode
        return mode === :number
    end

    # Gauge arc spans from 5π/6 (left) to π/6 (right) — a 240° sweep like a
    # classic speedometer.  We map gauge_range linearly onto this arc.
    gauge_start_angle = 5π / 6
    gauge_end_angle   = π / 6       # going clockwise via the top
    # Because the arc goes from 5π/6 down through 2π/0 to π/6, the total
    # sweep in the positive-angle direction is:  (2π - 5π/6 + π/6) = 4π/3
    gauge_sweep = 4π / 3

    # Helper: map a value in gauge_range to an angle on the arc.
    function value_to_angle(v, lo, hi)
        t = clamp((v - lo) / (hi - lo), 0.0, 1.0)
        # Angle increases counter-clockwise; our arc goes clockwise, so we
        # subtract from the start angle, wrapping around.
        return gauge_start_angle - t * gauge_sweep
    end

    center = Point2f(0, 0)
    radius = 0.4

    # --- Background arc ---
    arc!(
        p, center, radius, gauge_end_angle, gauge_start_angle;
        color = p.gauge_color,
        linewidth = p.gauge_linewidth,
        visible = p.gauge_visible,
    )

    # --- Coloured step arcs ---
    map!(p, [:gauge_steps, :gauge_range], :step_segments) do steps, grange
        steps === nothing && return Tuple{Float64, Float64, RGBAf}[]
        lo, hi = grange
        return map(steps) do (s_start, s_end, s_color)
            a_start = value_to_angle(s_end, lo, hi)   # smaller angle = further right
            a_end   = value_to_angle(s_start, lo, hi)  # larger angle = further left
            (Float64(a_start), Float64(a_end), to_color(s_color))
        end
    end

    # We draw each step segment as a separate arc.  To keep things reactive we
    # pre-create a fixed maximum of arcs (up to 10 segments) and hide unused ones.
    for seg_idx in 1:10
        seg_start  = Observable(0.0)
        seg_stop   = Observable(2π)
        seg_color  = Observable(RGBAf(0, 0, 0, 0))
        seg_vis    = Observable(false)

        onany(p, p.step_segments, p.gauge_visible) do segs, gvis
            if gvis && seg_idx <= length(segs)
                seg_start[] = segs[seg_idx][1]
                seg_stop[]  = segs[seg_idx][2]
                seg_color[] = segs[seg_idx][3]
                seg_vis[]   = true
            else
                seg_vis[] = false
            end
        end

        arc!(
            p, center, radius, seg_start, seg_stop;
            color = seg_color,
            linewidth = p.gauge_linewidth,
            visible = seg_vis,
        )
    end

    # --- Needle ---
    map!(p, [:value, :gauge_range, :needle_length], :needle_points) do value, grange, nlen
        lo, hi = grange
        angle = value_to_angle(value, lo, hi)
        tip = Point2f(cos(angle) * radius * nlen, sin(angle) * radius * nlen)
        return [center, tip]
    end

    lines!(
        p, p.needle_points;
        color = p.needle_color,
        linewidth = 2,
        visible = p.gauge_visible,
    )

    # --- Threshold marker ---
    map!(p, [:threshold, :gauge_range], [:thresh_points, :thresh_visible]) do threshold, grange
        if threshold === nothing
            return ([center, center], false)
        end
        lo, hi = grange
        angle = value_to_angle(threshold, lo, hi)
        inner = Point2f(cos(angle) * radius * 0.75, sin(angle) * radius * 0.75)
        outer = Point2f(cos(angle) * radius * 1.1,  sin(angle) * radius * 1.1)
        return ([inner, outer], true)
    end

    map!(p, [:thresh_visible, :gauge_visible], :thresh_show) do tv, gv
        return tv && gv
    end

    lines!(
        p, p.thresh_points;
        color = :red,
        linewidth = 2,
        visible = p.thresh_show,
    )

    # --- Value text (gauge mode, shown below the arc) ---
    map!(p, [:value], :value_string) do value
        return string(round(value; digits = 1))
    end

    text!(
        p, Observable(Point2f(0, -0.15));
        text = p.value_string,
        fontsize = p.numbersize,
        color = p.numbercolor,
        align = (:center, :center),
        visible = p.gauge_visible,
    )

    # --- Min / max labels for gauge ---
    map!(p, [:gauge_range], [:gauge_min_str, :gauge_max_str]) do grange
        lo, hi = grange
        return (string(round(lo; digits = 1)), string(round(hi; digits = 1)))
    end

    map!(p, [:gauge_range], :gauge_min_pos) do grange
        lo, hi = grange
        a = value_to_angle(lo, lo, hi)
        return Point2f(cos(a) * radius * 1.2, sin(a) * radius * 1.2)
    end
    map!(p, [:gauge_range], :gauge_max_pos) do grange
        lo, hi = grange
        a = value_to_angle(hi, lo, hi)
        return Point2f(cos(a) * radius * 1.2, sin(a) * radius * 1.2)
    end

    text!(
        p, p.gauge_min_pos;
        text = p.gauge_min_str,
        fontsize = 12,
        color = p.numbercolor,
        align = (:center, :center),
        visible = p.gauge_visible,
    )
    text!(
        p, p.gauge_max_pos;
        text = p.gauge_max_str,
        fontsize = 12,
        color = p.numbercolor,
        align = (:center, :center),
        visible = p.gauge_visible,
    )

    # -----------------------------------------------------------------
    # Number mode — large centred value + optional delta
    # -----------------------------------------------------------------
    text!(
        p, Observable(Point2f(0, 0.05));
        text = p.value_string,
        fontsize = p.numbersize,
        color = p.numbercolor,
        align = (:center, :center),
        visible = p.number_visible,
    )

    # Delta text (only meaningful when reference is set).
    map!(p, [:value, :reference], [:delta_string, :delta_color]) do value, reference
        if reference === nothing
            return ("", RGBAf(0, 0, 0, 0))
        end
        delta = value - reference
        arrow = delta >= 0 ? "▲" : "▼"
        color = delta >= 0 ? to_color(p.delta_positive_color[]) : to_color(p.delta_negative_color[])
        return ("$arrow $(round(abs(delta); digits = 1))", color)
    end

    text!(
        p, Observable(Point2f(0, -0.15));
        text = p.delta_string,
        fontsize = p.deltasize,
        color = p.delta_color,
        align = (:center, :center),
        visible = p.number_visible,
    )

    return p
end
