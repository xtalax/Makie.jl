"""
    barpolar(theta, r; kwargs...)

Plot polar bars (wedge/sector shapes) on a `PolarAxis`. Each bar is centered at
angle `theta` with radial extent `r`. This is the standard recipe for wind rose
and other polar bar/histogram visualizations.

Coordinates are in the PolarAxis's native `(theta, r)` space — the axis's
`Polar` transform handles conversion to Cartesian for rendering.
"""
@recipe BarPolar (theta, r) begin
    "Angular width of each bar. Default `automatic` computes `2π / n`."
    width = automatic
    "Inner radius of bars (set > 0 for donut/annular style)."
    inner_radius = 0.0
    color = @inherit patchcolor
    "Outline color of bars."
    strokecolor = :black
    "Outline width of bars."
    strokewidth = 0.5
    """
    Integer stack group indices for radial stacking.
    Bars at the same `theta` with different stack indices are stacked outward.
    E.g. `stack = [1, 2, 1, 2]` for two groups alternating.
    """
    stack = automatic
    "Angular offset applied to all bar centers (radians)."
    offset = 0.0
    "Number of line segments used to approximate each arc of a wedge."
    n_segments = 30
    """
    Cycle specification for automatic color cycling.
    """
    cycle = [:color => :patchcolor]
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

function convert_arguments(::Type{<:BarPolar}, theta::RealVector, r::RealVector)
    return (float_convert(theta), float_convert(r))
end

function convert_arguments(::Type{<:BarPolar}, theta::RealVector, r::Real)
    return (float_convert(theta), float_convert(fill(Float64(r), length(theta))))
end

"""
    _wedge_points(θ_center, dθ, r_inner, r_outer, n_segments)

Build a closed polygon (as a `Vector{Point2f}`) in `(θ, r)` polar
coordinates for a single wedge/sector.  The polygon traces:

1. The outer arc from `θ_center - dθ/2` to `θ_center + dθ/2`
2. The inner arc back from `θ_center + dθ/2` to `θ_center - dθ/2`

PolarAxis's `Polar` transform will map these `(θ, r)` points to Cartesian.
"""
function _wedge_points(θ_center, dθ, r_inner, r_outer, n_segments)
    θ_start = θ_center - dθ / 2
    θ_end   = θ_center + dθ / 2
    # Outer arc: constant r_outer, varying θ
    outer = [Point2f(θ, r_outer) for θ in range(θ_start, θ_end; length=n_segments)]
    # Inner arc: constant r_inner, varying θ (reversed direction to close polygon)
    inner = [Point2f(θ, r_inner) for θ in range(θ_end, θ_start; length=n_segments)]
    return vcat(outer, inner)
end

function _polar_stack_from_to(i_stack, r, theta)
    n = length(r)
    from = zeros(Float64, n)
    to   = zeros(Float64, n)

    # Group by theta value (bars at the same angle get stacked)
    groups = Dict{Float64, Vector{Int}}()
    for i in 1:n
        key = Float64(theta[i])
        idxs = get!(Vector{Int}, groups, key)
        push!(idxs, i)
    end

    for (_, idxs) in groups
        # Sort indices within this theta group by their stack index
        perm = sortperm(i_stack[idxs])
        sorted_idxs = idxs[perm]
        cumr = 0.0
        for idx in sorted_idxs
            from[idx] = cumr
            to[idx]   = cumr + r[idx]
            cumr      = to[idx]
        end
    end

    return (from=from, to=to)
end

function plot!(plot::BarPolar)
    map!(
        plot,
        [:theta, :r, :width, :inner_radius, :offset, :stack, :n_segments],
        :wedge_polys
    ) do theta, r, width, inner_radius, ang_offset, stack, n_seg
        n = length(theta)
        length(r) == n || error("theta and r must have the same length (got $n vs $(length(r)))")

        # Resolve angular width
        dθ = if width === automatic
            n > 1 ? Float64(2π / n) : Float64(π / 4)
        else
            Float64(width)
        end

        # Resolve per-bar inner radius
        r_inner_vec = if inner_radius isa AbstractVector
            Float64.(inner_radius)
        else
            fill(Float64(inner_radius), n)
        end

        # Apply angular offset
        θ_shifted = Float64.(theta) .+ Float64(ang_offset)

        # Compute radial extents (stacking or simple)
        if stack !== automatic
            stk = stack
            if !(eltype(stk) <: Integer)
                error("`stack` must be `automatic` or an `AbstractVector{<:Integer}`, got eltype $(eltype(stk))")
            end
            from_to = _polar_stack_from_to(stk, Float64.(r), θ_shifted)
            r_bot = from_to.from .+ r_inner_vec
            r_top = from_to.to   .+ r_inner_vec
        else
            r_bot = r_inner_vec
            r_top = r_inner_vec .+ Float64.(r)
        end

        wedges = Vector{Vector{Point2f}}(undef, n)
        for i in 1:n
            wedges[i] = _wedge_points(θ_shifted[i], dθ, r_bot[i], r_top[i], n_seg)
        end

        return wedges
    end

    poly!(
        plot, plot.wedge_polys;
        color = plot.color,
        colormap = plot.colormap,
        colorscale = plot.colorscale,
        colorrange = plot.colorrange,
        lowclip = plot.lowclip,
        highclip = plot.highclip,
        nan_color = plot.nan_color,
        strokewidth = plot.strokewidth,
        strokecolor = plot.strokecolor,
        visible = plot.visible,
        inspectable = plot.inspectable,
        transparency = plot.transparency,
        overdraw = plot.overdraw,
        fxaa = plot.fxaa,
        depth_shift = plot.depth_shift
    )

    return plot
end
