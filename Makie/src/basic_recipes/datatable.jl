"""
    datatable(data; kwargs...)

Display tabular data as a formatted grid.

`data` can be:
- A `Matrix` — each column becomes a table column.
- A `Vector{<:AbstractVector}` — each inner vector is a column.
- A `NamedTuple` of vectors — keys become column headers automatically.

# Examples
```julia
using GLMakie

# Matrix
datatable(rand(5, 3))

# NamedTuple
datatable((; Name = ["Alice", "Bob"], Age = [30, 25], Score = [95.2, 87.1]))

# Vector of vectors
datatable([[1, 2, 3], [4, 5, 6]])
```
"""
@recipe DataTable (data,) begin
    "Column headers. `automatic` auto-detects from NamedTuple keys or generates \"Col 1\", etc."
    header = automatic
    "Height of each data row in data units."
    cell_height = 30.0
    "(horizontal, vertical) padding inside cells in data units."
    cell_padding = (5.0, 5.0)
    "Height of the header row in data units."
    header_height = 35.0

    # Colors
    "Background color for the header row."
    header_backgroundcolor = RGBf(0.9, 0.9, 0.9)
    "Text color for header labels."
    header_textcolor = :black
    "Background color for even data rows."
    cell_backgroundcolor = :white
    "Text color for cell values."
    cell_textcolor = :black
    "Background color for odd data rows (zebra striping)."
    alternating_rowcolor = RGBf(0.97, 0.97, 0.97)
    "Color of the grid lines."
    gridcolor = RGBf(0.8, 0.8, 0.8)
    "Width of the grid lines."
    gridwidth = 1.0

    # Text
    "Font size for cell text."
    fontsize = 12
    "Font size for header text."
    header_fontsize = 14
    "Font for cell text."
    font = :regular
    "Font for header text."
    header_font = :bold
    "(horizontal, vertical) alignment for cell text."
    alignment = (:left, :center)

    # Column widths
    "Column widths. `automatic` calculates from content; or provide a `Vector{Float64}`."
    column_widths = automatic
    "Maximum number of data rows to display. Excess rows show a \"...\" indicator."
    max_rows = 50

    mixin_generic_plot_attributes()...
end

# ── Data conversion helpers ──────────────────────────────────────────────────

"""
    _datatable_to_columns(data) -> (string_matrix, headers)

Convert any supported input into a `Matrix{String}` (rows x cols) and a
`Vector{String}` of column headers.  Returns `automatic` for headers when
they cannot be inferred.
"""
function _datatable_to_columns(data::AbstractMatrix)
    return string.(data), automatic
end

function _datatable_to_columns(data::NamedTuple)
    headers = [string(k) for k in keys(data)]
    cols = collect(values(data))
    nrows = length(first(cols))
    ncols = length(cols)
    mat = Matrix{String}(undef, nrows, ncols)
    for j in 1:ncols
        for i in 1:nrows
            mat[i, j] = string(cols[j][i])
        end
    end
    return mat, headers
end

function _datatable_to_columns(data::AbstractVector{<:AbstractVector})
    ncols = length(data)
    nrows = length(first(data))
    mat = Matrix{String}(undef, nrows, ncols)
    for j in 1:ncols
        for i in 1:nrows
            mat[i, j] = string(data[j][i])
        end
    end
    return mat, automatic
end

"""
    _truncate_text(s, max_chars)

Truncate `s` to at most `max_chars` characters, appending "..." if truncated.
"""
function _truncate_text(s::AbstractString, max_chars::Int)
    length(s) <= max_chars && return s
    max_chars <= 3 && return s[1:min(length(s), max_chars)]
    return s[1:max_chars - 3] * "..."
end

"""
    _is_numeric_string(s)

Heuristic: returns `true` when `s` looks like a number (for right-alignment).
"""
function _is_numeric_string(s::AbstractString)
    return tryparse(Float64, s) !== nothing
end

"""
    _compute_datatable(data, header_attr, cell_height, cell_padding, header_height,
                       header_bgcol, header_txtcol, cell_bgcol, cell_txtcol,
                       alt_rowcol, gridcol, gridwidth, fontsize, header_fontsize,
                       col_widths_attr, max_rows, alignment)

Pure-function computation of every geometric primitive the recipe needs.
Returns a tuple of vectors consumed by `poly!`, `linesegments!`, and `text!`.
"""
function _compute_datatable(
        data, header_attr, cell_height, cell_padding, header_height,
        header_bgcol, header_txtcol, cell_bgcol, cell_txtcol,
        alt_rowcol, gridcol, gridwidth, fontsize, header_fontsize,
        col_widths_attr, max_rows, alignment)

    str_mat, auto_headers = _datatable_to_columns(data)
    nrows_data, ncols = size(str_mat)

    # Determine headers
    headers = if header_attr === automatic
        auto_headers === automatic ? ["Col $j" for j in 1:ncols] : auto_headers
    else
        [string(h) for h in header_attr]
    end

    # Clamp rows
    truncated = nrows_data > max_rows
    display_rows = truncated ? max_rows : nrows_data
    str_mat = str_mat[1:display_rows, :]

    # Column widths: approximate char width = fontsize * 0.6
    hpad = cell_padding[1]
    char_width = fontsize * 0.6
    header_char_width = header_fontsize * 0.6

    col_widths = if col_widths_attr === automatic
        widths = Float64[]
        for j in 1:ncols
            header_w = length(headers[j]) * header_char_width
            max_cell_w = 0.0
            for i in 1:display_rows
                w = length(str_mat[i, j]) * char_width
                max_cell_w = max(max_cell_w, w)
            end
            push!(widths, max(header_w, max_cell_w) + 2 * hpad)
        end
        widths
    else
        Float64.(col_widths_attr)
    end

    # Cumulative x positions (left edge of each column)
    x_starts = cumsum([0.0; col_widths[1:end-1]])
    total_width = sum(col_widths)

    # Total number of rows for geometry (header + data + optional truncation row)
    total_display = display_rows + (truncated ? 1 : 0)

    # ── Background rectangles ────────────────────────────────────────────
    cell_rects = Rectd[]
    cell_colors = RGBAf[]

    # Header background
    push!(cell_rects, Rectd(0.0, 0.0, total_width, header_height))
    push!(cell_colors, to_color(header_bgcol))

    # Data row backgrounds
    for i in 1:display_rows
        y = -(i * cell_height)
        bg = iseven(i) ? to_color(cell_bgcol) : to_color(alt_rowcol)
        push!(cell_rects, Rectd(0.0, y, total_width, cell_height))
        push!(cell_colors, bg)
    end

    # Truncation row
    if truncated
        y = -((display_rows + 1) * cell_height)
        push!(cell_rects, Rectd(0.0, y, total_width, cell_height))
        push!(cell_colors, to_color(alt_rowcol))
    end

    # ── Grid lines ───────────────────────────────────────────────────────
    grid_points = Point2f[]
    grid_colors = RGBAf[]
    gc = to_color(gridcol)

    y_top = header_height
    y_bottom = -(total_display * cell_height)

    # Vertical lines (column boundaries + right edge)
    for j in 1:(ncols + 1)
        x = j <= ncols ? x_starts[j] : total_width
        push!(grid_points, Point2f(x, y_top))
        push!(grid_points, Point2f(x, y_bottom))
        push!(grid_colors, gc)
        push!(grid_colors, gc)
    end

    # Horizontal lines: top of header, bottom of header, bottom of each row
    for y in [Float64(header_height), 0.0]
        push!(grid_points, Point2f(0.0, y))
        push!(grid_points, Point2f(total_width, y))
        push!(grid_colors, gc)
        push!(grid_colors, gc)
    end
    for i in 1:total_display
        y = -(i * cell_height)
        push!(grid_points, Point2f(0.0, y))
        push!(grid_points, Point2f(total_width, y))
        push!(grid_colors, gc)
        push!(grid_colors, gc)
    end

    # ── Header text ──────────────────────────────────────────────────────
    header_positions = Point2f[]
    header_strings = String[]

    vpad = cell_padding[2]
    for j in 1:ncols
        max_chars = max(1, floor(Int, (col_widths[j] - 2 * hpad) / header_char_width))
        x = x_starts[j] + hpad
        y = header_height / 2.0
        push!(header_positions, Point2f(x, y))
        push!(header_strings, _truncate_text(headers[j], max_chars))
    end

    # ── Cell text ────────────────────────────────────────────────────────
    cell_positions = Point2f[]
    cell_strings = String[]
    cell_aligns = Vec2f[]

    h_align_sym = alignment[1]
    for i in 1:display_rows
        for j in 1:ncols
            max_chars = max(1, floor(Int, (col_widths[j] - 2 * hpad) / char_width))
            val = str_mat[i, j]

            # Auto right-align numbers
            use_right = _is_numeric_string(val) || h_align_sym === :right
            use_center = h_align_sym === :center

            if use_right
                x = x_starts[j] + col_widths[j] - hpad
                ha = 1.0
            elseif use_center
                x = x_starts[j] + col_widths[j] / 2.0
                ha = 0.5
            else  # :left
                x = x_starts[j] + hpad
                ha = 0.0
            end

            y = -(i * cell_height) + cell_height / 2.0
            push!(cell_positions, Point2f(x, y))
            push!(cell_strings, _truncate_text(val, max_chars))
            push!(cell_aligns, Vec2f(ha, 0.5))
        end
    end

    # Truncation indicator row
    if truncated
        y = -((display_rows + 1) * cell_height) + cell_height / 2.0
        x = total_width / 2.0
        remaining = nrows_data - max_rows
        push!(cell_positions, Point2f(x, y))
        push!(cell_strings, "... ($remaining more rows)")
        push!(cell_aligns, Vec2f(0.5, 0.5))
    end

    return (cell_rects, cell_colors, grid_points, grid_colors,
            header_positions, header_strings, cell_positions, cell_strings, cell_aligns)
end

# ── Recipe implementation ────────────────────────────────────────────────────

function plot!(p::DataTable)

    map!(p,
        [:data, :header, :cell_height, :cell_padding, :header_height,
         :header_backgroundcolor, :header_textcolor,
         :cell_backgroundcolor, :cell_textcolor,
         :alternating_rowcolor, :gridcolor, :gridwidth,
         :fontsize, :header_fontsize,
         :column_widths, :max_rows, :alignment],
        [:cell_rects, :cell_colors, :grid_points, :grid_colors,
         :header_positions, :header_strings,
         :cell_positions, :cell_strings, :cell_aligns]
    ) do data, header, cell_height, cell_padding, header_height,
            header_bgcol, header_txtcol, cell_bgcol, cell_txtcol,
            alt_rowcol, gridcol, gridwidth, fontsize, header_fontsize,
            col_widths, max_rows, alignment
        return _compute_datatable(
            data, header, cell_height, cell_padding, header_height,
            header_bgcol, header_txtcol, cell_bgcol, cell_txtcol,
            alt_rowcol, gridcol, gridwidth, fontsize, header_fontsize,
            col_widths, max_rows, alignment)
    end

    # Background rectangles
    poly!(p, p.cell_rects;
        color = p.cell_colors,
        strokewidth = 0,
        visible = p.visible,
        inspectable = false,
    )

    # Grid lines
    linesegments!(p, p.grid_points;
        color = p.grid_colors,
        linewidth = p.gridwidth,
        visible = p.visible,
        inspectable = false,
    )

    # Header text
    text!(p, p.header_positions;
        text = p.header_strings,
        fontsize = p.header_fontsize,
        color = p.header_textcolor,
        font = p.header_font,
        align = (:left, :center),
        visible = p.visible,
    )

    # Cell text
    text!(p, p.cell_positions;
        text = p.cell_strings,
        fontsize = p.fontsize,
        color = p.cell_textcolor,
        font = p.font,
        align = p.cell_aligns,
        visible = p.visible,
    )

    return p
end
