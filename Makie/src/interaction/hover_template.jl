"""
    format_hover_template(template::String, data::Dict{String, Any})

Interpolate a Plotly-style hover template string with values from `data`.

Supported placeholders:
- `%{key}` — replaced with `string(data["key"])`
- `%{key:fmt}` — replaced with `@sprintf(fmt, data["key"])`, where `fmt` is a
  Printf-style format specifier (e.g. `.2f`, `d`, `.4e`)
- Nested keys like `%{marker.color}` are looked up as `"marker.color"` in `data`

Special markup:
- `<br>` and `<BR>` are converted to `\\n`
- `<extra>...</extra>` content is stripped from the main text and returned
  separately as the second element of the returned tuple

Returns `(main_text::String, extra_text::Union{String, Nothing})`.
"""
function format_hover_template(template::String, data::Dict{String, Any})
    # Extract <extra>...</extra> block (case-insensitive, non-greedy)
    extra_match = match(r"<extra>(.*?)</extra>"si, template)
    extra_text = if extra_match !== nothing
        _interpolate_placeholders(extra_match.captures[1], data)
    else
        nothing
    end

    # Strip <extra>...</extra> from main template
    main_template = replace(template, r"<extra>(.*?)</extra>"si => "")

    # Convert <br> tags to newlines
    main_template = replace(main_template, r"<br\s*/?>"i => "\n")

    # Interpolate placeholders
    main_text = _interpolate_placeholders(main_template, data)

    # Clean up any trailing whitespace/newlines from extra tag removal
    main_text = rstrip(main_text)

    return (main_text, extra_text)
end

"""
    _interpolate_placeholders(text::AbstractString, data::Dict{String, Any})

Replace all `%{key}` and `%{key:fmt}` placeholders in `text` with formatted
values from `data`. Unknown keys are left as literal `%{key}`.
"""
function _interpolate_placeholders(text::AbstractString, data::Dict{String, Any})
    return replace(text, r"%\{([^}]+)\}" => m -> begin
        inner = match(r"%\{([^}]+)\}", m).captures[1]
        _format_placeholder(inner, data)
    end)
end

"""
    _format_placeholder(spec::AbstractString, data::Dict{String, Any})

Format a single placeholder specification (the content between `%{` and `}`).
`spec` may be `"key"` or `"key:fmt"`.
"""
function _format_placeholder(spec::AbstractString, data::Dict{String, Any})
    # Split on first ':' only — format spec may itself contain colons (unlikely but safe)
    colon_idx = findfirst(':', spec)
    if colon_idx !== nothing
        key = spec[1:prevind(spec, colon_idx)]
        fmt = spec[nextind(spec, colon_idx):end]
    else
        key = spec
        fmt = nothing
    end

    key = strip(key)
    haskey(data, key) || return "%{$spec}" # leave unresolved placeholders as-is

    value = data[key]

    if fmt === nothing
        return _hover_default_format(value)
    else
        return _apply_printf_format(fmt, value)
    end
end

"""
    _hover_default_format(value)

Default string representation for hover template values.
"""
_hover_default_format(value::AbstractFloat) = @sprintf("%g", value)
_hover_default_format(value::Integer) = string(value)
_hover_default_format(value) = string(value)

"""
    _apply_printf_format(fmt::AbstractString, value)

Apply a Printf-style format specifier to `value`. The `fmt` string should be
the part after the colon in `%{key:fmt}`, e.g. `".2f"`, `"d"`, `".4e"`.

We prepend `%` to build a full format string (e.g. `".2f"` becomes `"%.2f"`)
and evaluate it via `Printf.Format`.
"""
function _apply_printf_format(fmt::AbstractString, value)
    full_fmt = "%" * fmt
    try
        pf = Printf.Format(full_fmt)
        return Printf.format(pf, value)
    catch
        # If the format is invalid or type-mismatched, fall back to default
        return _hover_default_format(value)
    end
end

"""
    build_hover_data(plot, idx, pos)

Build a `Dict{String, Any}` of template-accessible values from a plot, a picked
index, and the data-space position. This is the bridge between Makie's plot data
and the hover template system.

Standard keys: `"x"`, `"y"`, `"z"`, `"pointIndex"`.
Optional keys added when the plot has the corresponding attributes:
`"customdata"`, `"text"`, `"marker.color"`, `"marker.size"`.
"""
function build_hover_data(plot, idx::Integer, pos)
    data = Dict{String, Any}()

    # Position components
    if length(pos) >= 1
        data["x"] = pos[1]
    end
    if length(pos) >= 2
        data["y"] = pos[2]
    end
    if length(pos) >= 3
        data["z"] = pos[3]
    end

    data["pointIndex"] = idx

    # Optional plot attributes — use `get` with fallback to avoid errors on
    # plots that don't declare these attributes
    _try_add_attr!(data, plot, idx, :customdata, "customdata")
    _try_add_attr!(data, plot, idx, :text, "text")
    _try_add_attr!(data, plot, idx, :marker_color, "marker.color")
    _try_add_attr!(data, plot, idx, :marker_size, "marker.size")
    # Also try the nested-style attribute names that some recipes use
    _try_add_attr!(data, plot, idx, :markercolor, "marker.color")
    _try_add_attr!(data, plot, idx, :markersize, "marker.size")
    _try_add_attr!(data, plot, idx, :color, "color")

    return data
end

"""
    _try_add_attr!(data, plot, idx, attr_sym, key)

If `plot` has attribute `attr_sym`, add its value (scalar or indexed) to `data`
under `key`.
"""
function _try_add_attr!(data::Dict{String, Any}, plot, idx::Integer, attr_sym::Symbol, key::String)
    haskey(data, key) && return # don't overwrite
    val = to_value(get(plot, attr_sym, nothing))
    val === nothing && return
    if val isa AbstractArray && idx in eachindex(val)
        data[key] = val[idx]
    elseif !(val isa AbstractArray)
        data[key] = val
    end
    return
end

"""
    get_hover_template_text(plot, idx, pos)

If the plot has a non-automatic `hovertemplate` attribute, render it and return
the formatted string. Otherwise return `nothing` so the caller falls through to
the default label logic.
"""
function get_hover_template_text(plot, idx, pos)
    tmpl = to_value(get(plot, :hovertemplate, automatic))
    (tmpl === automatic || tmpl === nothing) && return nothing

    tmpl isa AbstractString || return nothing

    data = build_hover_data(plot, idx, pos)
    main_text, _extra = format_hover_template(String(tmpl), data)
    return main_text
end
