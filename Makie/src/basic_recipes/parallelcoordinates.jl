"""
    parallelcoordinates(data; kwargs...)

Plot a parallel coordinates diagram.

`data` is a `Matrix{<:Real}` where each **column** is a dimension and each
**row** is an observation.  Each row is drawn as a polyline that connects its
normalised values across evenly spaced vertical axes.

You may also pass several vectors as positional arguments:
`parallelcoordinates(v1, v2, v3, ...)` which are treated as columns.
"""
@recipe ParallelCoordinates (data,) begin
    "Colormap for colouring lines (applied per-row by default)."
    color = :viridis
    "Which column index to use for the colour mapping.  `nothing` colours by row index."
    color_dim = nothing
    "Labels for each vertical axis.  `automatic` generates \"Dim 1\", \"Dim 2\", etc."
    dim_labels = automatic
    "Width of data polylines."
    linewidth = 1.0
    "Alpha applied to every data line."
    linealpha = 0.5
    "Width of the vertical axis lines."
    axis_linewidth = 2.0
    "Color of the vertical axis lines."
    axis_color = :black
    "Font size of dimension labels and tick labels."
    label_size = 14
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

# ── convert_arguments ─────────────────────────────────────────────────────

function convert_arguments(::Type{<:ParallelCoordinates}, data::AbstractMatrix{<:Real})
    return (Matrix{Float64}(data),)
end

function convert_arguments(T::Type{<:ParallelCoordinates}, cols::AbstractVector{<:Real}...)
    mat = hcat(collect.(cols)...)
    return convert_arguments(T, mat)
end

# ── computation ───────────────────────────────────────────────────────────

function _pcoord_normalize_columns(data::AbstractMatrix{Float64})
    nrows, ncols = size(data)
    normed = similar(data)
    mins = Vector{Float64}(undef, ncols)
    maxs = Vector{Float64}(undef, ncols)
    for j in 1:ncols
        col = view(data, :, j)
        cmin = Inf
        cmax = -Inf
        for v in col
            isnan(v) && continue
            v < cmin && (cmin = v)
            v > cmax && (cmax = v)
        end
        # Degenerate case: constant column
        if cmin == cmax || !isfinite(cmin) || !isfinite(cmax)
            cmin = cmin == Inf ? 0.0 : cmin
            cmax = cmax == -Inf ? 1.0 : cmax
            if cmin == cmax
                cmax = cmin + 1.0
            end
        end
        mins[j] = cmin
        maxs[j] = cmax
        span = cmax - cmin
        for i in 1:nrows
            v = data[i, j]
            normed[i, j] = (isnan(v) || !isfinite(v)) ? NaN : (v - cmin) / span
        end
    end
    return normed, mins, maxs
end

function _compute_parallel_coordinates(data, color_attr, color_dim, dim_labels,
                                       linealpha, axis_color, label_size)
    nrows, ncols = size(data)
    ncols == 0 && return (Point2f[], RGBAf[], Point2f[], RGBAf[],
                          String[], Point2f[], String[], Point2f[])

    normed, mins, maxs = _pcoord_normalize_columns(data)

    # x positions for each dimension axis: evenly spaced in [0, 1]
    xs = ncols == 1 ? [0.5] : collect(range(0.0, 1.0, length=ncols))

    # ── Data line segments ────────────────────────────────────────────────
    # Each adjacent pair of dimensions produces one segment per row.
    # linesegments! takes pairs: [p1_start, p1_end, p2_start, p2_end, ...]
    n_segs = nrows * (ncols - 1)
    seg_points = Vector{Point2f}(undef, 2 * n_segs)
    seg_colors = Vector{RGBAf}(undef, 2 * n_segs)

    # Determine colour values for each row
    if color_dim !== nothing && 1 <= color_dim <= ncols
        color_vals = view(data, :, color_dim)
        cmin = minimum(v -> (isnan(v) ? Inf : v), color_vals)
        cmax = maximum(v -> (isnan(v) ? -Inf : v), color_vals)
        if cmin == cmax
            cmax = cmin + 1.0
        end
    else
        color_vals = nothing
        cmin = 1.0
        cmax = Float64(max(nrows, 1))
    end

    cmap = to_colormap(color_attr isa Symbol || color_attr isa AbstractString ?
                       color_attr : :viridis)
    cmap_len = length(cmap)

    idx = 0
    for i in 1:nrows
        # Determine color for this row
        if color_vals !== nothing
            t = (color_vals[i] - cmin) / (cmax - cmin)
        else
            t = nrows == 1 ? 0.5 : (i - 1) / (nrows - 1)
        end
        t = clamp(t, 0.0, 1.0)
        ci = clamp(round(Int, 1 + t * (cmap_len - 1)), 1, cmap_len)
        base_c = cmap[ci]
        c = RGBAf(red(base_c), green(base_c), blue(base_c), Float32(linealpha))

        for j in 1:(ncols - 1)
            y1 = normed[i, j]
            y2 = normed[i, j + 1]
            # Skip segments involving NaN
            if isnan(y1) || isnan(y2)
                idx += 1
                seg_points[2idx - 1] = Point2f(NaN, NaN)
                seg_points[2idx]     = Point2f(NaN, NaN)
                seg_colors[2idx - 1] = RGBAf(0, 0, 0, 0)
                seg_colors[2idx]     = RGBAf(0, 0, 0, 0)
            else
                idx += 1
                seg_points[2idx - 1] = Point2f(xs[j], y1)
                seg_points[2idx]     = Point2f(xs[j + 1], y2)
                seg_colors[2idx - 1] = c
                seg_colors[2idx]     = c
            end
        end
    end

    # ── Axis lines ────────────────────────────────────────────────────────
    # Each axis is a vertical segment from y=0 to y=1
    ax_color = to_color(axis_color)
    axis_pts = Vector{Point2f}(undef, 2 * ncols)
    axis_cols = Vector{RGBAf}(undef, 2 * ncols)
    for j in 1:ncols
        axis_pts[2j - 1] = Point2f(xs[j], 0.0)
        axis_pts[2j]     = Point2f(xs[j], 1.0)
        axis_cols[2j - 1] = ax_color
        axis_cols[2j]     = ax_color
    end

    # ── Dimension labels (top of each axis) ───────────────────────────────
    labels = if dim_labels === automatic
        ["Dim $j" for j in 1:ncols]
    else
        [string(dim_labels[j]) for j in 1:ncols]
    end
    label_positions = [Point2f(xs[j], 1.05) for j in 1:ncols]

    # ── Tick labels (min/max at bottom/top of each axis) ──────────────────
    tick_strings = String[]
    tick_positions = Point2f[]
    for j in 1:ncols
        push!(tick_strings, string(round(mins[j]; sigdigits=3)))
        push!(tick_positions, Point2f(xs[j], -0.04))
        push!(tick_strings, string(round(maxs[j]; sigdigits=3)))
        push!(tick_positions, Point2f(xs[j], 1.0))
    end

    return (seg_points, seg_colors, axis_pts, axis_cols,
            labels, label_positions, tick_strings, tick_positions)
end

# ── recipe implementation ─────────────────────────────────────────────────

function plot!(plot::ParallelCoordinates)

    map!(plot,
        [:data, :color, :color_dim, :dim_labels, :linealpha, :axis_color, :label_size],
        [:seg_points, :seg_colors, :axis_pts, :axis_cols,
         :dim_label_texts, :dim_label_positions, :tick_texts, :tick_positions]
    ) do data, color, color_dim, dim_labels, linealpha, axis_color, label_size
        return _compute_parallel_coordinates(data, color, color_dim, dim_labels,
                                             linealpha, axis_color, label_size)
    end

    # Data lines
    linesegments!(plot, plot.seg_points;
        color = plot.seg_colors,
        linewidth = plot.linewidth,
        visible = plot.visible,
        inspectable = plot.inspectable,
    )

    # Axis lines
    linesegments!(plot, plot.axis_pts;
        color = plot.axis_cols,
        linewidth = plot.axis_linewidth,
        visible = plot.visible,
        inspectable = false,
    )

    # Dimension labels
    text!(plot, plot.dim_label_positions;
        text = plot.dim_label_texts,
        fontsize = plot.label_size,
        color = :black,
        align = (:center, :bottom),
        visible = plot.visible,
    )

    # Tick labels (min/max values)
    text!(plot, plot.tick_positions;
        text = plot.tick_texts,
        fontsize = map(s -> s * 0.75, plot, plot.label_size),
        color = :gray50,
        align = (:center, :top),
        visible = plot.visible,
    )

    return plot
end
