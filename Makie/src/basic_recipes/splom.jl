"""
    scatterplotmatrix(data; kwargs...)

Plot a scatter plot matrix (SPLOM) for the columns of `data`.

Each column of the input matrix is treated as a variable. The resulting N x N grid
shows pairwise scatter plots in the off-diagonal cells and histograms (or density
curves, or nothing) on the diagonal.

## Example

```julia
data = randn(200, 4)
scatterplotmatrix(data; dim_labels = ["A", "B", "C", "D"])
```
"""
@recipe ScatterPlotMatrix (data,) begin
    "Labels for each dimension (column). If `automatic`, uses `\"Dim 1\"`, `\"Dim 2\"`, etc."
    dim_labels = automatic
    "Marker size for scatter points in off-diagonal cells."
    markersize = 3
    "Color of scatter points."
    color = :black
    "Alpha transparency for scatter markers."
    markeralpha = 0.5
    """
    What to show on the diagonal. Options:
    - `:histogram` — histogram bars
    - `:density` — kernel density curve (approximated with histogram envelope)
    - `:none` — nothing
    """
    diagonal = :histogram
    """
    What to show in the upper triangle. Options:
    - `:scatter` — scatter plot
    - `:none` — nothing
    """
    upper = :scatter
    """
    What to show in the lower triangle. Options:
    - `:scatter` — scatter plot
    - `:none` — nothing
    """
    lower = :scatter
    "Number of bins for diagonal histograms."
    hist_bins = 15
    "Font size for dimension labels."
    label_size = 12
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

function _splom_normalize(v::AbstractVector)
    lo, hi = extrema(v)
    lo == hi && return fill(0.5, length(v))
    return (v .- lo) ./ (hi - lo)
end

function _splom_hist_polys(vals::AbstractVector, nbins::Int, col::Int, row::Int, n::Int, cell_size::Float64)
    isempty(vals) && return Point2f[]
    lo, hi = extrema(vals)
    if lo == hi
        lo = lo - 0.5
        hi = hi + 0.5
    end
    edges = range(lo, nextfloat(Float64(hi)); length = nbins + 1)
    counts = zeros(Int, nbins)
    for v in vals
        idx = searchsortedlast(edges, v)
        idx = clamp(idx, 1, nbins)
        counts[idx] += 1
    end
    maxcount = maximum(counts)
    maxcount == 0 && return Point2f[]

    x_off = (col - 1) * cell_size
    y_off = (n - row) * cell_size

    polys = Point2f[]
    for i in 1:nbins
        frac = counts[i] / maxcount
        # bar left/right in normalized [0,1] mapped to cell
        x0 = x_off + (edges[i] - lo) / (edges[end] - lo) * cell_size
        x1 = x_off + (edges[i + 1] - lo) / (edges[end] - lo) * cell_size
        y0 = y_off
        y1 = y_off + frac * cell_size
        # Each bar is 4 corners forming a quad: bottom-left, bottom-right, top-right, top-left
        append!(polys, [Point2f(x0, y0), Point2f(x1, y0), Point2f(x1, y1), Point2f(x0, y1)])
    end
    return polys
end

function plot!(p::ScatterPlotMatrix)
    # Compute all geometry from data + attributes
    map!(
        p,
        [:data, :dim_labels, :diagonal, :upper, :lower, :hist_bins],
        [:scatter_points, :hist_rects, :grid_segments, :label_positions, :label_strings]
    ) do data, dim_labels, diag_mode, upper_mode, lower_mode, hist_bins
        n = size(data, 2)
        npts = size(data, 1)
        cell_size = 1.0 / n

        # Precompute per-column normalized values and raw values
        normed = [_splom_normalize(view(data, :, j)) for j in 1:n]

        # --- Scatter points ---
        scatter_pts = Point2f[]
        for row in 1:n, col in 1:n
            if row == col
                continue  # diagonal handled separately
            end
            if row < col && upper_mode === :none
                continue
            end
            if row > col && lower_mode === :none
                continue
            end
            x_off = (col - 1) * cell_size
            y_off = (n - row) * cell_size
            for k in 1:npts
                px = x_off + normed[col][k] * cell_size
                py = y_off + normed[row][k] * cell_size
                push!(scatter_pts, Point2f(px, py))
            end
        end

        # --- Histogram rectangles on diagonal ---
        hist_pts = Point2f[]
        if diag_mode === :histogram || diag_mode === :density
            for d in 1:n
                col_polys = _splom_hist_polys(view(data, :, d), hist_bins, d, d, n, cell_size)
                append!(hist_pts, col_polys)
            end
        end

        # --- Grid lines ---
        grid_pts = Point2f[]
        for i in 0:n
            v = i * cell_size
            # horizontal
            push!(grid_pts, Point2f(0, v))
            push!(grid_pts, Point2f(1, v))
            # vertical
            push!(grid_pts, Point2f(v, 0))
            push!(grid_pts, Point2f(v, 1))
        end

        # --- Labels ---
        if dim_labels === automatic
            labels = ["Dim $j" for j in 1:n]
        else
            labels = String.(collect(dim_labels))
        end
        label_pos = Point2f[]
        label_strs = String[]
        for d in 1:n
            cx = (d - 0.5) * cell_size
            cy = (n - d + 0.5) * cell_size
            push!(label_pos, Point2f(cx, cy))
            push!(label_strs, labels[d])
        end

        return scatter_pts, hist_pts, grid_pts, label_pos, label_strs
    end

    # Scatter points for off-diagonal
    scatter!(
        p, p.scatter_points;
        markersize = p.markersize,
        color = p.color,
        alpha = p.markeralpha,
        visible = p.visible,
        inspectable = p.inspectable,
    )

    # Histogram bars on diagonal rendered as quads via poly!
    # Each bar is 4 consecutive points forming a rectangle
    map!(p, :hist_rects, :hist_polys) do pts
        isempty(pts) && return Polygon{2, Float32}[]
        nquads = length(pts) >> 2  # div by 4
        polys = Vector{Polygon{2, Float32}}(undef, nquads)
        for i in 1:nquads
            base = (i - 1) * 4
            corners = [pts[base + 1], pts[base + 2], pts[base + 3], pts[base + 4]]
            polys[i] = Polygon(Point2f.(corners))
        end
        return polys
    end
    poly!(
        p, p.hist_polys;
        color = p.color,
        strokewidth = 0.5,
        strokecolor = :gray50,
        visible = p.visible,
        inspectable = p.inspectable,
    )

    # Grid lines
    linesegments!(
        p, p.grid_segments;
        color = :gray70,
        linewidth = 0.5,
        visible = p.visible,
        inspectable = false,
    )

    # Dimension labels at the center of each diagonal cell
    text!(
        p, p.label_positions;
        text = p.label_strings,
        fontsize = p.label_size,
        align = (:center, :center),
        visible = p.visible,
        inspectable = false,
    )

    return p
end
