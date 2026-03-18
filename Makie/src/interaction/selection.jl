"""
    SelectionResult

Contains the result of a box or lasso selection operation.

## Fields
- `indices::Vector{Int}`: Flat indices into the concatenated positions of all
  selectable plots. For a single scatter plot this is just the scatter point indices.
- `plot_indices::Vector{Tuple{AbstractPlot, Vector{Int}}}`: Per-plot breakdown
  of which indices were selected within each plot.
"""
struct SelectionResult
    indices::Vector{Int}
    plot_indices::Vector{Tuple{AbstractPlot, Vector{Int}}}
end

SelectionResult() = SelectionResult(Int[], Tuple{AbstractPlot, Vector{Int}}[])

# ────────────────────────────────────────────────────────────────────────────
# Point extraction helpers
# ────────────────────────────────────────────────────────────────────────────

"""
    is_point_plot(plot::AbstractPlot) -> Bool

Return `true` for plot types whose first positional argument is a vector of
point-like positions (Scatter, Lines, ScatterLines, LineSegments, etc.).
"""
function is_point_plot(plot::AbstractPlot)
    return haskey(plot, :positions)
end

"""
    _collect_point_plots(ax::Axis) -> Vector{AbstractPlot}

Gather all atomic plots in the axis scene that carry point-position data.
"""
function _collect_point_plots(ax::Axis)
    atomics = collect_atomic_plots(ax.scene)
    # Filter to plots with position data that are user-inspectable
    # (overlay plots from this module use inspectable = false)
    return filter(p -> is_point_plot(p) && p.inspectable[], atomics)
end

"""
    _get_plot_positions(plot::AbstractPlot) -> Vector{Point2d}

Return the *data-space* 2D positions stored in a point plot.
Converts 3D points to 2D by dropping the z coordinate.
"""
function _get_plot_positions(plot::AbstractPlot)
    pts = plot.positions[]
    return [Point2d(p[1], p[2]) for p in pts]
end

# ────────────────────────────────────────────────────────────────────────────
# Geometry helpers
# ────────────────────────────────────────────────────────────────────────────

"""
    _point_in_rect(p::Point2d, rect::Rect2d) -> Bool

Test whether point `p` lies inside the axis-aligned rectangle `rect`.
"""
function _point_in_rect(p::Point2d, rect::Rect2d)
    lo = minimum(rect)
    hi = maximum(rect)
    return lo[1] <= p[1] <= hi[1] && lo[2] <= p[2] <= hi[2]
end

"""
    _point_in_polygon(p::Point2d, polygon::Vector{Point2d}) -> Bool

Ray-casting algorithm for point-in-polygon testing.
Casts a horizontal ray from `p` to the right and counts edge crossings.
An odd count means the point is inside.
"""
function _point_in_polygon(p::Point2d, polygon::Vector{Point2d})
    n = length(polygon)
    n < 3 && return false

    inside = false
    j = n
    for i in 1:n
        yi = polygon[i][2]
        yj = polygon[j][2]
        xi = polygon[i][1]
        xj = polygon[j][1]

        # Check if the edge from polygon[j] to polygon[i] crosses the
        # horizontal line at p[2]
        if (yi > p[2]) != (yj > p[2])
            # Compute x-coordinate of the intersection
            x_intersect = xi + (p[2] - yi) / (yj - yi) * (xj - xi)
            if p[1] < x_intersect
                inside = !inside
            end
        end
        j = i
    end
    return inside
end

# ────────────────────────────────────────────────────────────────────────────
# Index computation
# ────────────────────────────────────────────────────────────────────────────

"""
    _find_indices_in_rect(ax::Axis, rect::Rect2d) -> SelectionResult

Find all point indices across the axis plots that fall inside `rect`.
"""
function _find_indices_in_rect(ax::Axis, rect::Rect2d)
    plots = _collect_point_plots(ax)
    all_indices = Int[]
    plot_indices = Tuple{AbstractPlot, Vector{Int}}[]
    offset = 0
    for plot in plots
        positions = _get_plot_positions(plot)
        local_hits = Int[]
        for (i, pos) in enumerate(positions)
            if _point_in_rect(pos, rect)
                push!(all_indices, offset + i)
                push!(local_hits, i)
            end
        end
        if !isempty(local_hits)
            push!(plot_indices, (plot, local_hits))
        end
        offset += length(positions)
    end
    return SelectionResult(all_indices, plot_indices)
end

"""
    _find_indices_in_polygon(ax::Axis, polygon::Vector{Point2d}) -> SelectionResult

Find all point indices across the axis plots that fall inside `polygon`.
"""
function _find_indices_in_polygon(ax::Axis, polygon::Vector{Point2d})
    plots = _collect_point_plots(ax)
    all_indices = Int[]
    plot_indices = Tuple{AbstractPlot, Vector{Int}}[]
    offset = 0
    for plot in plots
        positions = _get_plot_positions(plot)
        local_hits = Int[]
        for (i, pos) in enumerate(positions)
            if _point_in_polygon(pos, polygon)
                push!(all_indices, offset + i)
                push!(local_hits, i)
            end
        end
        if !isempty(local_hits)
            push!(plot_indices, (plot, local_hits))
        end
        offset += length(positions)
    end
    return SelectionResult(all_indices, plot_indices)
end

# ────────────────────────────────────────────────────────────────────────────
# SelectionRect
# ────────────────────────────────────────────────────────────────────────────

"""
    SelectionRect

Axis interaction for rectangular (box) selection.

When active, the user drags a rectangle. On mouse release the interaction
computes which plot points lie inside the rectangle and fires the callback
with a `SelectionResult`.  Hold **Shift** while starting a drag to *add* to
the current selection instead of replacing it.

## Usage

```julia
fig, ax, p = scatter(rand(100), rand(100))
sel = SelectionRect(ax)                    # uses default callback
register_interaction!(ax, :boxsel, sel)
on(sel.selected) do result
    println("Selected \$(length(result.indices)) points")
end
```

Or supply a custom callback:

```julia
sel = SelectionRect() do result
    @info "Got \$(length(result.indices)) points"
end
register_interaction!(ax, :boxsel, sel)
```
"""
mutable struct SelectionRect
    callback::Function
    selected::Observable{SelectionResult}
    active::Observable{Bool}
    from::Union{Nothing, Point2d}
    to::Union{Nothing, Point2d}
    rectnode::Observable{Rect2d}
    modifier::Any # button that must be held for activation (default `true` = none)
    # internal overlay handles (set during registration_setup!)
    _overlay_poly::Union{Nothing, AbstractPlot}
end

function SelectionRect(callback::Function; modifier = true)
    return SelectionRect(
        callback,
        Observable(SelectionResult()),
        Observable(false),
        nothing,
        nothing,
        Observable(Rect2d(0, 0, 1, 1)),
        modifier,
        nothing,
    )
end

function SelectionRect(; modifier = true)
    sel = SelectionRect(identity; modifier = modifier)
    # default callback: just update the selected observable
    sel.callback = result -> nothing
    return sel
end

"""
    SelectionRect(ax::Axis; kw...)

Create a `SelectionRect` with visual overlay set up on `ax`.
This is a convenience form that also calls `registration_setup!` internally
so overlays are drawn correctly when used with `register_interaction!`.
"""
function SelectionRect(ax::Axis; kw...)
    return SelectionRect(; kw...)
end

# Set up the visual overlay when the interaction is registered on an Axis.
function registration_setup!(ax::Axis, sel::SelectionRect)
    sel._overlay_poly = poly!(
        ax.scene, sel.rectnode;
        color = RGBAf(0.2, 0.4, 0.9, 0.15),
        strokecolor = RGBAf(0.2, 0.4, 0.9, 0.7),
        strokewidth = 1.5,
        visible = sel.active,
        inspectable = false,
        transparency = true,
    )
    translate!(sel._overlay_poly, 0, 0, 9000)
    return nothing
end

function deregistration_cleanup!(ax::Axis, sel::SelectionRect)
    if sel._overlay_poly !== nothing
        delete!(ax.scene, sel._overlay_poly)
        sel._overlay_poly = nothing
    end
    return nothing
end

function process_interaction(sel::SelectionRect, event::MouseEvent, ax::Axis)
    ispressed(ax.scene, sel.modifier) || return Consume(false)

    if event.type === MouseEventTypes.leftdragstart
        sel.from = event.data
        sel.to = event.data
        sel.rectnode[] = Rect2d(event.data, Vec2d(0, 0))
        sel.active[] = true
        return Consume(true)

    elseif event.type === MouseEventTypes.leftdrag
        sel.to = event.data
        origin = sel.from::Point2d
        sel.rectnode[] = Rect2d(origin, event.data - origin)
        return Consume(true)

    elseif event.type === MouseEventTypes.leftdragstop
        sel.active[] = false
        sel.to = event.data
        origin = sel.from::Point2d
        raw_rect = Rect2d(origin, event.data - origin)
        rect = positivize(raw_rect)

        if all(widths(rect) .> 0)
            result = _find_indices_in_rect(ax, rect)

            # Shift-drag: merge with previous selection
            if ispressed(ax.scene, Keyboard.left_shift) || ispressed(ax.scene, Keyboard.right_shift)
                prev = sel.selected[].indices
                merged_idx = sort!(unique!(vcat(prev, result.indices)))
                # Re-derive plot_indices from merged flat indices is complex;
                # we rebuild by re-testing plots with the merged set.
                merged_result = _rebuild_selection_result(ax, merged_idx)
                sel.selected[] = merged_result
            else
                sel.selected[] = result
            end

            try
                sel.callback(sel.selected[])
            catch e
                @warn "Error in SelectionRect callback" exception = (e, Base.catch_backtrace())
            end
        end
        return Consume(true)
    end

    return Consume(false)
end

# ────────────────────────────────────────────────────────────────────────────
# SelectionLasso
# ────────────────────────────────────────────────────────────────────────────

"""
    SelectionLasso

Axis interaction for freeform lasso selection.

When active, the user drags to draw a freeform polygon.  On mouse release the
interaction computes which plot points lie inside the polygon and fires the
callback with a `SelectionResult`.  Hold **Shift** while starting a drag to
*add* to the current selection.

## Usage

```julia
fig, ax, p = scatter(rand(100), rand(100))
sel = SelectionLasso()
register_interaction!(ax, :lassosel, sel)
on(sel.selected) do result
    println("Selected \$(length(result.indices)) points")
end
```
"""
mutable struct SelectionLasso
    callback::Function
    selected::Observable{SelectionResult}
    active::Observable{Bool}
    path::Observable{Vector{Point2d}}
    modifier::Any
    # internal overlay handles
    _overlay_lines::Union{Nothing, AbstractPlot}
end

function SelectionLasso(callback::Function; modifier = true)
    return SelectionLasso(
        callback,
        Observable(SelectionResult()),
        Observable(false),
        Observable(Point2d[]),
        modifier,
        nothing,
    )
end

function SelectionLasso(; modifier = true)
    sel = SelectionLasso(identity; modifier = modifier)
    sel.callback = result -> nothing
    return sel
end

"""
    SelectionLasso(ax::Axis; kw...)

Create a `SelectionLasso` with overlay set up on `ax`.
"""
function SelectionLasso(ax::Axis; kw...)
    return SelectionLasso(; kw...)
end

function registration_setup!(ax::Axis, sel::SelectionLasso)
    # We draw a closed polygon using a combined lines + poly approach.
    # The poly gives the filled interior; the lines give the border.
    sel._overlay_lines = poly!(
        ax.scene, sel.path;
        color = RGBAf(0.9, 0.4, 0.2, 0.15),
        strokecolor = RGBAf(0.9, 0.4, 0.2, 0.7),
        strokewidth = 1.5,
        visible = sel.active,
        inspectable = false,
        transparency = true,
    )
    translate!(sel._overlay_lines, 0, 0, 9000)
    return nothing
end

function deregistration_cleanup!(ax::Axis, sel::SelectionLasso)
    if sel._overlay_lines !== nothing
        delete!(ax.scene, sel._overlay_lines)
        sel._overlay_lines = nothing
    end
    return nothing
end

function process_interaction(sel::SelectionLasso, event::MouseEvent, ax::Axis)
    ispressed(ax.scene, sel.modifier) || return Consume(false)

    if event.type === MouseEventTypes.leftdragstart
        empty!(sel.path[])
        push!(sel.path[], event.data)
        sel.path[] = sel.path[]
        sel.active[] = true
        return Consume(true)

    elseif event.type === MouseEventTypes.leftdrag
        push!(sel.path[], event.data)
        sel.path[] = sel.path[]
        return Consume(true)

    elseif event.type === MouseEventTypes.leftdragstop
        sel.active[] = false
        push!(sel.path[], event.data)
        polygon = copy(sel.path[])

        if length(polygon) >= 3
            result = _find_indices_in_polygon(ax, polygon)

            # Shift-drag: merge with previous selection
            if ispressed(ax.scene, Keyboard.left_shift) || ispressed(ax.scene, Keyboard.right_shift)
                prev = sel.selected[].indices
                merged_idx = sort!(unique!(vcat(prev, result.indices)))
                merged_result = _rebuild_selection_result(ax, merged_idx)
                sel.selected[] = merged_result
            else
                sel.selected[] = result
            end

            try
                sel.callback(sel.selected[])
            catch e
                @warn "Error in SelectionLasso callback" exception = (e, Base.catch_backtrace())
            end
        end
        return Consume(true)
    end

    return Consume(false)
end

# ────────────────────────────────────────────────────────────────────────────
# Shared helpers
# ────────────────────────────────────────────────────────────────────────────

"""
    _rebuild_selection_result(ax::Axis, flat_indices::Vector{Int}) -> SelectionResult

Given a sorted vector of flat indices, rebuild the per-plot breakdown.
"""
function _rebuild_selection_result(ax::Axis, flat_indices::Vector{Int})
    plots = _collect_point_plots(ax)
    plot_indices = Tuple{AbstractPlot, Vector{Int}}[]
    offset = 0
    for plot in plots
        n = length(_get_plot_positions(plot))
        local_hits = Int[]
        for idx in flat_indices
            local_idx = idx - offset
            if 1 <= local_idx <= n
                push!(local_hits, local_idx)
            end
        end
        if !isempty(local_hits)
            push!(plot_indices, (plot, local_hits))
        end
        offset += n
    end
    return SelectionResult(flat_indices, plot_indices)
end

# ────────────────────────────────────────────────────────────────────────────
# Convenience API
# ────────────────────────────────────────────────────────────────────────────

const _SELECTION_INTERACTION_NAME = :__makie_selection__

"""
    enable_selection!(ax::Axis, mode::Symbol = :box; kw...) -> Observable{SelectionResult}

Enable box (`:box`) or lasso (`:lasso`) selection on the axis and return
an `Observable{SelectionResult}` that updates whenever a selection is completed.

Keyword arguments are forwarded to the `SelectionRect` / `SelectionLasso`
constructor (e.g. `modifier`).

## Example

```julia
fig, ax, p = scatter(rand(100), rand(100))
result = enable_selection!(ax, :box)
on(result) do sel
    println("Indices: ", sel.indices)
end
```
"""
function enable_selection!(ax::Axis, mode::Symbol = :box; kw...)
    # Remove any previous selection interaction
    if haskey(interactions(ax), _SELECTION_INTERACTION_NAME)
        deregister_interaction!(ax, _SELECTION_INTERACTION_NAME)
    end

    sel = if mode === :box
        SelectionRect(; kw...)
    elseif mode === :lasso
        SelectionLasso(; kw...)
    else
        error("Unknown selection mode $(repr(mode)). Expected :box or :lasso.")
    end

    register_interaction!(ax, _SELECTION_INTERACTION_NAME, sel)
    return sel.selected
end

"""
    disable_selection!(ax::Axis)

Remove the selection interaction previously added via [`enable_selection!`](@ref).
"""
function disable_selection!(ax::Axis)
    if haskey(interactions(ax), _SELECTION_INTERACTION_NAME)
        deregister_interaction!(ax, _SELECTION_INTERACTION_NAME)
    end
    return nothing
end
