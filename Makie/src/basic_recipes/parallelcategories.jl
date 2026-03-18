"""
    parallelcategories(columns; kwargs...)
    parallelcategories(col1, col2, ...; kwargs...)

Plot a parallel categories (alluvial) diagram.

`columns` is a `Vector{<:AbstractVector}` where each inner vector holds
categorical values (`String`, `Symbol`, or `Integer`) for one dimension.
Alternatively, pass each column as a separate positional argument.

The diagram draws one vertical axis per column with category blocks whose
heights are proportional to frequency, connected by Bezier-band ribbons whose
widths encode co-occurrence counts between adjacent dimensions.
"""
@recipe ParallelCategories (columns,) begin
    "Colormap for ribbon colouring (applied per first-dimension category)."
    color = :viridis
    "Alpha applied to ribbons."
    ribbon_alpha = 0.3
    "Labels for each dimension axis.  `automatic` generates \"Dim 1\", \"Dim 2\", etc."
    dim_labels = automatic
    "Gap between categories on each axis, as a fraction of total axis height."
    category_gap = 0.1
    "Font size of labels."
    label_size = 14
    mixin_generic_plot_attributes()...
end

# ── convert_arguments ─────────────────────────────────────────────────────

function convert_arguments(::Type{<:ParallelCategories}, columns::AbstractVector{<:AbstractVector})
    return (collect(columns),)
end

function convert_arguments(T::Type{<:ParallelCategories}, col1::AbstractVector, cols::AbstractVector...)
    return convert_arguments(T, [col1, cols...])
end

# ── Bezier band (same technique as Sankey) ────────────────────────────────

function _pcat_cubic_bezier(p0, p1, p2, p3, t)
    s = 1.0 - t
    return s^3 * p0 + 3 * s^2 * t * p1 + 3 * s * t^2 * p2 + t^3 * p3
end

function _pcat_bezier_band(x0, y0_top, y0_bot, x1, y1_top, y1_bot; n=30)
    cx = (x0 + x1) / 2
    ts = range(0, 1, length=n)
    pts = Vector{Point2f}(undef, 2 * n)
    # Upper curve: left-top -> right-top
    for (i, t) in enumerate(ts)
        px = _pcat_cubic_bezier(x0, cx, cx, x1, t)
        py = _pcat_cubic_bezier(y0_top, y0_top, y1_top, y1_top, t)
        pts[i] = Point2f(px, py)
    end
    # Lower curve: right-bottom -> left-bottom (reversed)
    for (i, t) in enumerate(ts)
        tr = 1.0 - t
        px = _pcat_cubic_bezier(x0, cx, cx, x1, tr)
        py = _pcat_cubic_bezier(y0_bot, y0_bot, y1_bot, y1_bot, tr)
        pts[n + i] = Point2f(px, py)
    end
    return pts
end

# ── layout computation ────────────────────────────────────────────────────

struct _PCatAxisLayout
    categories::Vector{String}  # ordered category names
    counts::Vector{Int}         # count for each category
    y_starts::Vector{Float64}   # bottom y for each category block
    y_heights::Vector{Float64}  # height of each category block
end

function _pcat_axis_layout(col, total::Int, gap_frac::Float64)
    # Determine unique categories in order of first appearance
    seen = Dict{String, Int}()
    categories = String[]
    counts = Int[]
    for v in col
        s = string(v)
        idx = get(seen, s, 0)
        if idx == 0
            push!(categories, s)
            push!(counts, 1)
            seen[s] = length(categories)
        else
            counts[idx] += 1
        end
    end

    n_cats = length(categories)
    total_gap = gap_frac * (n_cats - 1)
    available = 1.0 - total_gap
    gap_size = n_cats > 1 ? gap_frac : 0.0

    heights = [available * c / total for c in counts]
    starts = Vector{Float64}(undef, n_cats)
    y = 0.0
    for k in 1:n_cats
        starts[k] = y
        y += heights[k] + gap_size
    end

    return _PCatAxisLayout(categories, counts, starts, heights)
end

function _compute_parallel_categories(columns, color_attr, ribbon_alpha, dim_labels,
                                      category_gap, label_size)
    ncols = length(columns)
    ncols == 0 && return (Vector{Point2f}[], RGBAf[],
                          Vector{Point2f}[], RGBAf[],
                          String[], Point2f[])

    nrows = length(columns[1])
    for c in columns
        @assert length(c) == nrows "All columns must have the same length"
    end

    # x positions for each dimension axis
    xs = ncols == 1 ? [0.5] : collect(range(0.0, 1.0, length=ncols))

    # Block width (half-width of category rectangles)
    block_hw = ncols > 1 ? 0.02 * (xs[2] - xs[1]) : 0.02

    # Compute axis layouts
    layouts = [_pcat_axis_layout(columns[j], nrows, category_gap) for j in 1:ncols]

    # ── Category block polygons ───────────────────────────────────────────
    block_polys = Vector{Point2f}[]
    block_colors = RGBAf[]

    # Assign colours to first-dimension categories
    n_first_cats = length(layouts[1].categories)
    cmap = to_colormap(color_attr isa Symbol || color_attr isa AbstractString ?
                       color_attr : :viridis)
    cmap_len = length(cmap)

    first_cat_colors = Vector{RGBAf}(undef, n_first_cats)
    for k in 1:n_first_cats
        ci = clamp(round(Int, 1 + (k - 1) / max(1, n_first_cats - 1) * (cmap_len - 1)), 1, cmap_len)
        first_cat_colors[k] = cmap[ci]
    end

    for j in 1:ncols
        lay = layouts[j]
        x = xs[j]
        for k in eachindex(lay.categories)
            y0 = lay.y_starts[k]
            y1 = y0 + lay.y_heights[k]
            rect = Point2f[
                Point2f(x - block_hw, y0),
                Point2f(x + block_hw, y0),
                Point2f(x + block_hw, y1),
                Point2f(x - block_hw, y1),
            ]
            push!(block_polys, rect)
            if j == 1
                push!(block_colors, first_cat_colors[k])
            else
                push!(block_colors, RGBAf(0.6, 0.6, 0.6, 1.0))
            end
        end
    end

    # ── Ribbons between adjacent dimensions ───────────────────────────────
    ribbon_polys = Vector{Point2f}[]
    ribbon_colors = RGBAf[]

    # Build lookup: for each row, which category index in each dimension?
    row_cat_idx = Matrix{Int}(undef, nrows, ncols)
    for j in 1:ncols
        lay = layouts[j]
        for i in 1:nrows
            s = string(columns[j][i])
            row_cat_idx[i, j] = findfirst(==(s), lay.categories)
        end
    end

    for j in 1:(ncols - 1)
        lay_l = layouts[j]
        lay_r = layouts[j + 1]

        x_left  = xs[j] + block_hw
        x_right = xs[j + 1] - block_hw

        n_cats_l = length(lay_l.categories)
        n_cats_r = length(lay_r.categories)

        # Count co-occurrences
        cooccur = zeros(Int, n_cats_l, n_cats_r)
        for i in 1:nrows
            cooccur[row_cat_idx[i, j], row_cat_idx[i, j + 1]] += 1
        end

        # Running cursors within each category block
        cursor_l = copy(lay_l.y_starts)
        cursor_r = copy(lay_r.y_starts)

        for kl in 1:n_cats_l
            for kr in 1:n_cats_r
                cnt = cooccur[kl, kr]
                cnt == 0 && continue

                band_h_l = lay_l.y_heights[kl] * cnt / lay_l.counts[kl]
                band_h_r = lay_r.y_heights[kr] * cnt / lay_r.counts[kr]

                y_l_bot = cursor_l[kl]
                y_l_top = y_l_bot + band_h_l
                cursor_l[kl] = y_l_top

                y_r_bot = cursor_r[kr]
                y_r_top = y_r_bot + band_h_r
                cursor_r[kr] = y_r_top

                band = _pcat_bezier_band(x_left, y_l_top, y_l_bot,
                                         x_right, y_r_top, y_r_bot)
                push!(ribbon_polys, band)

                # Ribbon color from left-category
                if j == 1
                    base_c = first_cat_colors[kl]
                else
                    ci = clamp(round(Int, 1 + (kl - 1) / max(1, n_cats_l - 1) * (cmap_len - 1)), 1, cmap_len)
                    base_c = cmap[ci]
                end
                push!(ribbon_colors, RGBAf(red(base_c), green(base_c), blue(base_c),
                                           Float32(ribbon_alpha)))
            end
        end
    end

    # ── Labels ────────────────────────────────────────────────────────────
    label_texts = String[]
    label_positions = Point2f[]

    # Dimension labels at the top
    for j in 1:ncols
        lbl = if dim_labels === automatic
            "Dim $j"
        else
            string(dim_labels[j])
        end
        push!(label_texts, lbl)
        push!(label_positions, Point2f(xs[j], 1.06))
    end

    # Category labels beside each block
    for j in 1:ncols
        lay = layouts[j]
        x = xs[j]
        for k in eachindex(lay.categories)
            y_mid = lay.y_starts[k] + lay.y_heights[k] / 2
            push!(label_texts, lay.categories[k])
            if j <= ncols / 2
                push!(label_positions, Point2f(x - block_hw - 0.01, y_mid))
            else
                push!(label_positions, Point2f(x + block_hw + 0.01, y_mid))
            end
        end
    end

    return (ribbon_polys, ribbon_colors, block_polys, block_colors,
            label_texts, label_positions)
end

# ── recipe implementation ─────────────────────────────────────────────────

function plot!(plot::ParallelCategories)

    map!(plot,
        [:columns, :color, :ribbon_alpha, :dim_labels, :category_gap, :label_size],
        [:ribbon_polys, :ribbon_colors, :block_polys, :block_colors,
         :label_texts, :label_positions]
    ) do columns, color, ribbon_alpha, dim_labels, category_gap, label_size
        return _compute_parallel_categories(columns, color, ribbon_alpha, dim_labels,
                                            category_gap, label_size)
    end

    # Ribbons (drawn behind blocks)
    poly!(plot, plot.ribbon_polys;
        color = plot.ribbon_colors,
        strokewidth = 0,
        visible = plot.visible,
        inspectable = plot.inspectable,
    )

    # Category blocks
    poly!(plot, plot.block_polys;
        color = plot.block_colors,
        strokewidth = 0.5,
        strokecolor = :black,
        visible = plot.visible,
        inspectable = plot.inspectable,
    )

    # Labels
    text!(plot, plot.label_positions;
        text = plot.label_texts,
        fontsize = plot.label_size,
        color = :black,
        align = (:center, :center),
        visible = plot.visible,
    )

    return plot
end
