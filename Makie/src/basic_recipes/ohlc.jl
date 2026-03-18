"""
    ohlc(times, open, high, low, close; kwargs...)

Plots an OHLC (Open-High-Low-Close) bar chart for financial data. Each bar
consists of a vertical line from `low` to `high`, a left tick at `open`, and a
right tick at `close`.

Bullish bars (close > open) are colored with `color_up`, bearish bars
(close < open) with `color_down`.
"""
@recipe OHLC (times, open, high, low, close) begin
    "Color for bullish bars (close > open)."
    color_up = RGBf(0.16, 0.63, 0.25)
    "Color for bearish bars (close < open)."
    color_down = RGBf(0.84, 0.15, 0.16)
    "Length of the horizontal open/close tick marks. Set to `automatic` to auto-detect from data."
    tick_width = automatic
    "Line width for all segments."
    linewidth = 1.5
    mixin_generic_plot_attributes()...
end

function convert_arguments(::Type{<:OHLC}, times::RealVector, open::RealVector, high::RealVector, low::RealVector, close::RealVector)
    n = length(times)
    @assert length(open) == n && length(high) == n && length(low) == n && length(close) == n "All input vectors must have the same length"
    return (float_convert(times), float_convert(open), float_convert(high), float_convert(low), float_convert(close))
end

function Makie.plot!(p::OHLC)
    map!(
        p,
        [:times, :open, :high, :low, :close, :tick_width, :color_up, :color_down],
        [:segments, :seg_colors]
    ) do times, open, high, low, close, tick_width, color_up, color_down
        n = length(times)
        n == 0 && return Point2d[], RGBf[]

        # Auto-detect tick width from minimum spacing
        tw = if tick_width === automatic
            if n > 1
                diffs = diff(sort(times))
                finite_diffs = filter(d -> isfinite(d) && d > 0, diffs)
                isempty(finite_diffs) ? 0.3 : minimum(finite_diffs) * 0.3
            else
                0.3
            end
        else
            Float64(tick_width)
        end

        # Each bar has 3 line segments = 6 points:
        #   vertical:    (t, low)  -> (t, high)
        #   open tick:   (t-tw, open) -> (t, open)
        #   close tick:  (t, close) -> (t+tw, close)
        pts = Vector{Point2d}(undef, 6 * n)
        colors = Vector{RGBf}(undef, 3 * n)

        for i in 1:n
            t = times[i]
            o = open[i]
            h = high[i]
            l = low[i]
            c = close[i]

            color = c >= o ? color_up : color_down

            # Vertical line: low to high
            pts[6i - 5] = Point2d(t, l)
            pts[6i - 4] = Point2d(t, h)
            # Open tick: left horizontal at open
            pts[6i - 3] = Point2d(t - tw, o)
            pts[6i - 2] = Point2d(t, o)
            # Close tick: right horizontal at close
            pts[6i - 1] = Point2d(t, c)
            pts[6i]     = Point2d(t + tw, c)

            colors[3i - 2] = color
            colors[3i - 1] = color
            colors[3i]     = color
        end

        return pts, colors
    end

    # Inspector label showing OHLC values
    label_func = (plot, idx, pos) -> begin
        times = plot[:times][]
        open  = plot[:open][]
        high  = plot[:high][]
        low   = plot[:low][]
        close = plot[:close][]
        # Each bar contributes 3 line segments (6 points), so map segment index to bar index
        bar_idx = clamp(div(idx - 1, 3) + 1, 1, length(times))
        "O: $(open[bar_idx])  H: $(high[bar_idx])  L: $(low[bar_idx])  C: $(close[bar_idx])"
    end

    linesegments!(
        p, p.segments;
        color = p.seg_colors,
        linewidth = p.linewidth,
        visible = p.visible,
        inspectable = p.inspectable,
        inspector_label = label_func,
    )

    return p
end
