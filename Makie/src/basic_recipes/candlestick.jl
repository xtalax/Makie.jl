"""
    candlestick(times, open, high, low, close; kwargs...)

Plots a candlestick chart for financial data. Each candle has a filled body
spanning from `open` to `close` and thin wicks extending to `high` and `low`.

Bullish candles (close > open) are colored with `color_up`, bearish candles
(close < open) with `color_down`.
"""
@recipe CandleStick (times, open, high, low, close) begin
    "Color for bullish candles (close > open)."
    color_up = RGBf(0.16, 0.63, 0.25)
    "Color for bearish candles (close < open)."
    color_down = RGBf(0.84, 0.15, 0.16)
    "Width of candle bodies relative to the minimum spacing between times. Set to `automatic` to auto-detect from data."
    body_width = automatic
    "Line width for the wicks (high-low lines)."
    wick_width = 1.0
    "Stroke width for candle body outlines."
    strokewidth = 0.0
    "Stroke color for candle body outlines."
    strokecolor = :black
    mixin_generic_plot_attributes()...
end

function convert_arguments(::Type{<:CandleStick}, times::RealVector, open::RealVector, high::RealVector, low::RealVector, close::RealVector)
    n = length(times)
    @assert length(open) == n && length(high) == n && length(low) == n && length(close) == n "All input vectors must have the same length"
    return (float_convert(times), float_convert(open), float_convert(high), float_convert(low), float_convert(close))
end

function Makie.plot!(p::CandleStick)
    map!(
        p,
        [:times, :open, :high, :low, :close, :body_width, :color_up, :color_down],
        [:bodies, :body_colors, :wicks, :wick_colors]
    ) do times, open, high, low, close, body_width, color_up, color_down
        n = length(times)
        n == 0 && return Rectd[], RGBf[], Point2d[], RGBf[]

        # Auto-detect body width from minimum spacing
        w = if body_width === automatic
            if n > 1
                diffs = diff(sort(times))
                finite_diffs = filter(d -> isfinite(d) && d > 0, diffs)
                isempty(finite_diffs) ? 1.0 : minimum(finite_diffs) * 0.8
            else
                1.0
            end
        else
            Float64(body_width)
        end
        hw = w / 2.0

        rects = Vector{Rectd}(undef, n)
        bcolors = Vector{RGBf}(undef, n)
        wick_pts = Vector{Point2d}(undef, 4 * n)
        wcolors = Vector{RGBf}(undef, 2 * n)

        for i in 1:n
            t = times[i]
            o = open[i]
            h = high[i]
            l = low[i]
            c = close[i]

            bullish = c >= o
            color = bullish ? color_up : color_down

            # Body rectangle: from min(open,close) to max(open,close)
            ymin = min(o, c)
            ymax = max(o, c)
            # Handle doji: give a minimal height so it's visible
            if ymin == ymax
                ymin -= w * 0.01
                ymax += w * 0.01
            end
            rects[i] = Rectd(t - hw, ymin, w, ymax - ymin)
            bcolors[i] = color

            # Upper wick: from max(open,close) to high
            wick_top = max(o, c)
            wick_pts[4i - 3] = Point2d(t, wick_top)
            wick_pts[4i - 2] = Point2d(t, h)
            # Lower wick: from min(open,close) to low
            wick_bot = min(o, c)
            wick_pts[4i - 1] = Point2d(t, l)
            wick_pts[4i]     = Point2d(t, wick_bot)

            wcolors[2i - 1] = color
            wcolors[2i]     = color
        end

        return rects, bcolors, wick_pts, wcolors
    end

    # Inspector labels showing OHLC values
    _ohlc_label(plot, i) = begin
        open  = plot[:open][]
        high  = plot[:high][]
        low   = plot[:low][]
        close = plot[:close][]
        "O: $(open[i])  H: $(high[i])  L: $(low[i])  C: $(close[i])"
    end

    # For poly!, idx is the polygon (rect) index = candle index
    body_label = (plot, idx, pos) -> begin
        i = clamp(idx, 1, length(plot[:times][]))
        _ohlc_label(plot, i)
    end

    # For linesegments!, idx is the segment index; 2 segments per candle
    wick_label = (plot, idx, pos) -> begin
        i = clamp(div(idx - 1, 2) + 1, 1, length(plot[:times][]))
        _ohlc_label(plot, i)
    end

    poly!(
        p, p.bodies;
        color = p.body_colors,
        strokewidth = p.strokewidth,
        strokecolor = p.strokecolor,
        visible = p.visible,
        inspectable = p.inspectable,
        inspector_label = body_label,
    )

    linesegments!(
        p, p.wicks;
        color = p.wick_colors,
        linewidth = p.wick_width,
        visible = p.visible,
        inspectable = p.inspectable,
        inspector_label = wick_label,
    )

    return p
end
