"""
    histogram2d(x, y; kwargs...)

Plot a 2D histogram (rectangular heatmap of binned counts) for observations `x` and `y`.

`bins` can be an integer (same bins in x and y), a tuple `(nx, ny)` of integers,
or a tuple of explicit edge vectors `(xedges, yedges)`.
"""
@recipe Histogram2D begin
    """
    Number of bins or `(nx, ny)` tuple. Can also be a tuple of explicit edge
    vectors `(xedges, yedges)`.
    """
    bins = 20
    "Optional weight vector (same length as `x` and `y`)."
    weights = automatic
    "Color of rectangle outlines."
    strokecolor = :transparent
    "Width of rectangle outlines."
    strokewidth = 0
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

conversion_trait(::Type{<:Histogram2D}) = PointBased()

function _hist2d_edges(vals, nbins::Int)
    isempty(vals) && return range(0.0, 1.0; length = nbins + 1)
    lo, hi = Float64.(extrema(vals))
    lo == hi && (lo -= 0.5; hi += 0.5)
    return range(lo, nextfloat(hi); length = nbins + 1)
end

_hist2d_edges(::Any, edges::AbstractVector) = edges

function _hist2d_bin_pair(bins)
    if bins isa Integer
        return (bins, bins)
    elseif bins isa Tuple{Integer, Integer}
        return bins
    elseif bins isa Tuple{<:AbstractVector, <:AbstractVector}
        return bins
    else
        error("Invalid `bins` argument: $bins. Use an Int, (Int, Int), or (xedges, yedges).")
    end
end

function plot!(p::Histogram2D{<:Tuple{<:AbstractVector{<:Point2}}})
    # Register position transforms so we work in data space
    register_positions_transformed!(p, input_name = :converted_1, output_name = :positions_transformed)

    map!(
        p,
        [:positions_transformed, :bins, :weights],
        [:x_edges, :y_edges, :counts]
    ) do xy, bins, weights
        isempty(xy) && return Float64[0, 1], Float64[0, 1], zeros(Float64, 1, 1)

        xs = first.(xy)
        ys = last.(xy)

        bx, by = _hist2d_bin_pair(bins)

        xedges = _hist2d_edges(xs, bx)
        yedges = _hist2d_edges(ys, by)
        nx = length(xedges) - 1
        ny = length(yedges) - 1

        counts = zeros(Float64, nx, ny)
        for k in eachindex(xs)
            ix = searchsortedlast(xedges, xs[k])
            iy = searchsortedlast(yedges, ys[k])
            ix = clamp(ix, 1, nx)
            iy = clamp(iy, 1, ny)
            w = weights === automatic ? 1.0 : Float64(weights[k])
            counts[ix, iy] += w
        end

        return collect(Float64, xedges), collect(Float64, yedges), counts
    end

    map!(p, [:colorrange, :counts], :computed_colorrange) do colorrange, counts
        if colorrange === automatic
            mi, ma = extrema(counts)
            mi == ma && return (0.0, max(1.0, Float64(ma)))
            return (Float64(mi), Float64(ma))
        else
            return colorrange
        end
    end

    heatmap!(
        p, p.x_edges, p.y_edges, p.counts;
        colorrange = p.computed_colorrange,
        colormap = p.colormap,
        colorscale = p.colorscale,
        highclip = p.highclip,
        lowclip = p.lowclip,
        nan_color = p.nan_color,
        visible = p.visible,
        inspectable = p.inspectable,
        transparency = p.transparency,
    )

    return p
end

# ─────────────────────────────────────────────────────────────────────────────
# Histogram2DContour — same binning, rendered as filled contours
# ─────────────────────────────────────────────────────────────────────────────

"""
    histogram2dcontour(x, y; kwargs...)

Plot a 2D histogram as filled contours.

Bins `x` and `y` into a 2D grid just like [`histogram2d`](@ref), then renders
the result with [`contourf`](@ref).
"""
@recipe Histogram2DContour begin
    """
    Number of bins or `(nx, ny)` tuple. Can also be a tuple of explicit edge
    vectors `(xedges, yedges)`.
    """
    bins = 20
    "Optional weight vector (same length as `x` and `y`)."
    weights = automatic
    "Number of contour levels."
    levels = 10
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes(allow = (:colormap, :colorscale, :nan_color))...
end

conversion_trait(::Type{<:Histogram2DContour}) = PointBased()

function plot!(p::Histogram2DContour{<:Tuple{<:AbstractVector{<:Point2}}})
    register_positions_transformed!(p, input_name = :converted_1, output_name = :positions_transformed)

    map!(
        p,
        [:positions_transformed, :bins, :weights],
        [:x_centers, :y_centers, :counts]
    ) do xy, bins, weights
        isempty(xy) && return Float64[0.0], Float64[0.0], zeros(Float64, 1, 1)

        xs = first.(xy)
        ys = last.(xy)

        bx, by = _hist2d_bin_pair(bins)

        xedges = _hist2d_edges(xs, bx)
        yedges = _hist2d_edges(ys, by)
        nx = length(xedges) - 1
        ny = length(yedges) - 1

        counts = zeros(Float64, nx, ny)
        for k in eachindex(xs)
            ix = searchsortedlast(xedges, xs[k])
            iy = searchsortedlast(yedges, ys[k])
            ix = clamp(ix, 1, nx)
            iy = clamp(iy, 1, ny)
            w = weights === automatic ? 1.0 : Float64(weights[k])
            counts[ix, iy] += w
        end

        # Contourf expects center coordinates, not edges
        xc = [(xedges[i] + xedges[i + 1]) / 2 for i in 1:nx]
        yc = [(yedges[i] + yedges[i + 1]) / 2 for i in 1:ny]

        return xc, yc, counts
    end

    contourf!(
        p, p.x_centers, p.y_centers, p.counts;
        levels = p.levels,
        colormap = p.colormap,
        colorscale = p.colorscale,
        nan_color = p.nan_color,
        visible = p.visible,
        inspectable = p.inspectable,
        transparency = p.transparency,
    )

    return p
end
