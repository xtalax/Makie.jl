"""
    streamtube(f::Function, xrange, yrange, zrange; kwargs...)
    streamtube(x, y, z, u, v, w; kwargs...)

Plots 3D streamtubes of a vector field. Each tube traces a streamline through the
field, with radius proportional to the local velocity magnitude.

The function form takes `f(::Point3f) -> Vec3f` (or `f(x, y, z) -> Vec3f`).
The array form takes coordinate vectors/ranges `x, y, z` and velocity component
arrays `u, v, w` of matching size.

# Example
```julia
f(p) = Vec3f(-p[2], p[1], 0.1)
streamtube(f, -2..2, -2..2, -2..2)
```
"""
@recipe StreamTube (f, limits) begin
    "Scale factor for tube radius. Larger values produce thicker tubes."
    sizeref = 1.0
    "Maximum number of tubes to display."
    maxdisplayed = 100
    "Step size for RK4 streamline integration. Smaller values give smoother curves."
    stepsize = 0.01
    "Maximum number of integration steps per streamline."
    maxsteps = 1000
    "Starting positions for streamlines. If `automatic`, a grid of seed points is generated on one face of the domain."
    starts = automatic
    "Number of segments around the tube circumference."
    resolution = 12
    "Controls if the plot object is shaded by the parent scenes lights."
    shading = true
    "Sets how strongly the red, green and blue channel react to diffuse (scattered) light."
    diffuse = 1.0
    "Sets how strongly the object reflects light in the red, green and blue channels."
    specular = 0.2
    "Sets how sharp the reflection is."
    shininess = 32.0f0
    "Sets a weight for secondary light calculation with inverted normals."
    backlight = 0.0f0
    mixin_generic_plot_attributes()...
    mixin_colormap_attributes()...
end

# ── convert_arguments: function form ─────────────────────────────────────────

function convert_arguments(::Type{<:StreamTube}, f::Function, xrange, yrange, zrange)
    xmin, xmax = extrema(xrange)
    ymin, ymax = extrema(yrange)
    zmin, zmax = extrema(zrange)
    mini = Vec3f(xmin, ymin, zmin)
    maxi = Vec3f(xmax, ymax, zmax)
    return (f, Rect(mini, maxi .- mini))
end

function convert_arguments(::Type{<:StreamTube}, f::Function, limits::Rect)
    return (f, limits)
end

# ── convert_arguments: array form ────────────────────────────────────────────

function convert_arguments(
    ::Type{<:StreamTube},
    x::AbstractVector, y::AbstractVector, z::AbstractVector,
    u::AbstractArray{<:Real, 3}, v::AbstractArray{<:Real, 3}, w::AbstractArray{<:Real, 3}
)
    field_func = _make_interpolated_field(x, y, z, u, v, w)
    xmin, xmax = extrema(x)
    ymin, ymax = extrema(y)
    zmin, zmax = extrema(z)
    mini = Vec3f(xmin, ymin, zmin)
    maxi = Vec3f(xmax, ymax, zmax)
    return (field_func, Rect(mini, maxi .- mini))
end

# ── Trilinear interpolation for array-form fields ────────────────────────────

function _make_interpolated_field(
    x::AbstractVector, y::AbstractVector, z::AbstractVector,
    u::AbstractArray{<:Real, 3}, v::AbstractArray{<:Real, 3}, w::AbstractArray{<:Real, 3}
)
    # Precompute grid parameters for fast index lookup
    nx, ny, nz = length(x), length(y), length(z)
    xmin, xmax = Float64(first(x)), Float64(last(x))
    ymin, ymax = Float64(first(y)), Float64(last(y))
    zmin, zmax = Float64(first(z)), Float64(last(z))
    dx = nx > 1 ? (xmax - xmin) / (nx - 1) : 1.0
    dy = ny > 1 ? (ymax - ymin) / (ny - 1) : 1.0
    dz = nz > 1 ? (zmax - zmin) / (nz - 1) : 1.0
    # Convert to Float64 arrays for interpolation accuracy
    uf = Array{Float64}(u)
    vf = Array{Float64}(v)
    wf = Array{Float64}(w)

    return function (p::VecTypes{3})
        px, py, pz = Float64(p[1]), Float64(p[2]), Float64(p[3])
        # Fractional indices (1-based)
        fi = (px - xmin) / dx + 1.0
        fj = (py - ymin) / dy + 1.0
        fk = (pz - zmin) / dz + 1.0
        # Clamp to valid range
        fi = clamp(fi, 1.0, Float64(nx))
        fj = clamp(fj, 1.0, Float64(ny))
        fk = clamp(fk, 1.0, Float64(nz))
        # Integer and fractional parts
        i0 = clamp(floor(Int, fi), 1, nx - 1)
        j0 = clamp(floor(Int, fj), 1, ny - 1)
        k0 = clamp(floor(Int, fk), 1, nz - 1)
        i1 = i0 + 1
        j1 = j0 + 1
        k1 = k0 + 1
        tx = fi - i0
        ty = fj - j0
        tz = fk - k0
        # Trilinear interpolation
        function _lerp_component(arr)
            c000 = arr[i0, j0, k0]
            c100 = arr[i1, j0, k0]
            c010 = arr[i0, j1, k0]
            c110 = arr[i1, j1, k0]
            c001 = arr[i0, j0, k1]
            c101 = arr[i1, j0, k1]
            c011 = arr[i0, j1, k1]
            c111 = arr[i1, j1, k1]
            c00 = c000 * (1 - tx) + c100 * tx
            c01 = c001 * (1 - tx) + c101 * tx
            c10 = c010 * (1 - tx) + c110 * tx
            c11 = c011 * (1 - tx) + c111 * tx
            c0 = c00 * (1 - ty) + c10 * ty
            c1 = c01 * (1 - ty) + c11 * ty
            return c0 * (1 - tz) + c1 * tz
        end
        return Vec3f(_lerp_component(uf), _lerp_component(vf), _lerp_component(wf))
    end
end

# ── RK4 streamline integration ───────────────────────────────────────────────

function _integrate_streamline(
    field_func, start_pos::Point3f, stepsize::Float64,
    maxsteps::Int, limits::Rect{3}
)
    points = Point3f[start_pos]
    magnitudes = Float32[]
    pos = start_pos
    vel = _eval_field(field_func, pos)
    vmag = norm(vel)
    push!(magnitudes, Float32(vmag))

    for _ in 1:maxsteps
        k1 = _eval_field(field_func, pos)
        n1 = norm(k1)
        n1 ≈ 0 && break

        mid1 = Point3f(pos .+ (stepsize / 2) .* k1 ./ n1)
        k2 = _eval_field(field_func, mid1)
        n2 = norm(k2)
        n2 ≈ 0 && break

        mid2 = Point3f(pos .+ (stepsize / 2) .* k2 ./ n2)
        k3 = _eval_field(field_func, mid2)
        n3 = norm(k3)
        n3 ≈ 0 && break

        endpoint = Point3f(pos .+ stepsize .* k3 ./ n3)
        k4 = _eval_field(field_func, endpoint)
        n4 = norm(k4)
        n4 ≈ 0 && break

        # Weighted average direction
        avg_vel = (k1 ./ n1 .+ 2 .* k2 ./ n2 .+ 2 .* k3 ./ n3 .+ k4 ./ n4) ./ 6
        avg_norm = norm(avg_vel)
        avg_norm ≈ 0 && break

        pos = Point3f(pos .+ stepsize .* avg_vel ./ avg_norm)
        !(pos in limits) && break

        vmag = norm(_eval_field(field_func, pos))
        push!(points, pos)
        push!(magnitudes, Float32(vmag))
    end
    return points, magnitudes
end

# Evaluate field, handling both f(Point3f) and f(x, y, z) calling conventions
function _eval_field(f, pos::Point3f)
    return Vec3f(f(pos))
end

# ── Seed point generation ────────────────────────────────────────────────────

function _generate_seed_points(limits::Rect{3}, maxdisplayed::Int)
    mini = minimum(limits)
    maxi = maximum(limits)
    widths = maxi .- mini

    # Generate a grid of points on the face with the smallest extent,
    # so tubes run through the longest dimension of the domain
    min_dim = widths[1] <= widths[2] && widths[1] <= widths[3] ? 1 :
              widths[2] <= widths[3] ? 2 : 3

    # Choose the two axes for the grid
    axes = setdiff(1:3, min_dim)
    ax1, ax2 = axes[1], axes[2]

    # Compute grid resolution to get approximately maxdisplayed points
    n_side = max(2, ceil(Int, sqrt(maxdisplayed)))

    seeds = Point3f[]
    for i in 1:n_side, j in 1:n_side
        t1 = (i - 0.5) / n_side
        t2 = (j - 0.5) / n_side
        coords = Vector{Float32}(undef, 3)
        coords[min_dim] = mini[min_dim]
        coords[ax1] = mini[ax1] + Float32(t1) * widths[ax1]
        coords[ax2] = mini[ax2] + Float32(t2) * widths[ax2]
        push!(seeds, Point3f(coords...))
    end
    # Trim to maxdisplayed
    return seeds[1:min(length(seeds), maxdisplayed)]
end

# ── Tube mesh generation (parallel transport frame) ──────────────────────────

function _build_tube_mesh(
    centerline::Vector{Point3f}, magnitudes::Vector{Float32},
    sizeref::Float64, resolution::Int
)
    n = length(centerline)
    n < 2 && return nothing

    # Scale magnitudes to radii
    max_mag = maximum(magnitudes)
    base_radius = Float32(sizeref * 0.02)  # base scale factor

    radii = if max_mag > 0
        base_radius .* (magnitudes ./ max_mag)
    else
        fill(base_radius, n)
    end
    # Clamp minimum radius to avoid degenerate geometry
    radii = max.(radii, base_radius * 0.1f0)

    # Compute tangent vectors
    tangents = Vector{Vec3f}(undef, n)
    tangents[1] = normalize(centerline[2] - centerline[1])
    for i in 2:(n - 1)
        tangents[i] = normalize(centerline[i + 1] - centerline[i - 1])
    end
    tangents[n] = normalize(centerline[n] - centerline[n - 1])

    # Fix any zero tangents
    for i in 1:n
        if norm(tangents[i]) < 1.0f-6
            tangents[i] = i > 1 ? tangents[i - 1] : Vec3f(0, 0, 1)
        end
    end

    # Parallel transport frame
    # Start with an initial normal perpendicular to the first tangent
    normal = _perpendicular_vec(tangents[1])
    binormal = normalize(cross(tangents[1], normal))

    # Number of vertices: n cross-sections * resolution verts each
    nv = n * resolution
    vertices = Vector{Point3f}(undef, nv)
    vert_normals = Vector{Vec3f}(undef, nv)
    vert_colors = Vector{Float32}(undef, nv)

    # Generate cross-section vertices at each centerline point
    for i in 1:n
        r = radii[i]
        # Parallel transport: rotate normal/binormal to align with new tangent
        if i > 1
            normal, binormal = _parallel_transport(
                tangents[i - 1], tangents[i], normal, binormal
            )
        end

        offset = (i - 1) * resolution
        for j in 1:resolution
            theta = 2.0f0 * Float32(pi) * (j - 1) / resolution
            ct, st = cos(theta), sin(theta)
            # Position on circle
            circle_normal = ct * normal + st * binormal
            vertices[offset + j] = centerline[i] + r * circle_normal
            vert_normals[offset + j] = circle_normal
            vert_colors[offset + j] = magnitudes[i]
        end
    end

    # Generate triangle faces connecting adjacent rings
    nfaces = (n - 1) * resolution * 2
    tri_faces = Vector{GLTriangleFace}(undef, nfaces)
    fi = 0
    for i in 1:(n - 1)
        base_curr = (i - 1) * resolution
        base_next = i * resolution
        for j in 1:resolution
            j_next = mod1(j + 1, resolution)
            # Two triangles per quad
            v1 = base_curr + j
            v2 = base_curr + j_next
            v3 = base_next + j
            v4 = base_next + j_next
            fi += 1
            tri_faces[fi] = GLTriangleFace(v1, v3, v2)
            fi += 1
            tri_faces[fi] = GLTriangleFace(v2, v3, v4)
        end
    end

    return GeometryBasics.Mesh(vertices, tri_faces; normal=vert_normals), vert_colors
end

# Find a vector perpendicular to v
function _perpendicular_vec(v::Vec3f)
    abs_v = abs.(v)
    if abs_v[1] <= abs_v[2] && abs_v[1] <= abs_v[3]
        candidate = Vec3f(1, 0, 0)
    elseif abs_v[2] <= abs_v[3]
        candidate = Vec3f(0, 1, 0)
    else
        candidate = Vec3f(0, 0, 1)
    end
    perp = normalize(cross(v, candidate))
    return perp
end

# Parallel transport: rotate the frame (normal, binormal) from t1 to t2
function _parallel_transport(t1::Vec3f, t2::Vec3f, normal::Vec3f, binormal::Vec3f)
    # Rotation axis and angle between consecutive tangents
    axis = cross(t1, t2)
    axis_len = norm(axis)
    if axis_len < 1.0f-8
        # Tangents are nearly parallel, no rotation needed
        return normal, binormal
    end
    axis = axis / axis_len
    cos_angle = clamp(dot(t1, t2), -1.0f0, 1.0f0)
    sin_angle = axis_len
    # Rodrigues' rotation formula applied to normal
    new_normal = normal * cos_angle + cross(axis, normal) * sin_angle +
                 axis * dot(axis, normal) * (1.0f0 - cos_angle)
    new_normal = normalize(new_normal)
    new_binormal = normalize(cross(t2, new_normal))
    return new_normal, new_binormal
end

# ── Merge multiple tube meshes ───────────────────────────────────────────────

function _merge_tube_meshes(meshes_and_colors)
    isempty(meshes_and_colors) && return nothing

    total_verts = 0
    total_faces = 0
    for (m, _) in meshes_and_colors
        total_verts += length(GeometryBasics.coordinates(m))
        total_faces += length(GeometryBasics.faces(m))
    end

    all_verts = Vector{Point3f}(undef, total_verts)
    all_normals = Vector{Vec3f}(undef, total_verts)
    all_colors = Vector{Float32}(undef, total_verts)
    all_faces = Vector{GLTriangleFace}(undef, total_faces)

    vi = 0  # vertex offset
    fi = 0  # face offset
    for (m, colors) in meshes_and_colors
        coords = GeometryBasics.coordinates(m)
        norms = GeometryBasics.normals(m)
        fcs = GeometryBasics.faces(m)
        nv = length(coords)
        nf = length(fcs)
        for k in 1:nv
            all_verts[vi + k] = coords[k]
            all_normals[vi + k] = norms[k]
            all_colors[vi + k] = colors[k]
        end
        for k in 1:nf
            f = fcs[k]
            # Offset face indices by the current vertex count
            all_faces[fi + k] = GLTriangleFace(
                f[1] + vi,
                f[2] + vi,
                f[3] + vi
            )
        end
        vi += nv
        fi += nf
    end

    merged_mesh = GeometryBasics.Mesh(all_verts, all_faces; normal=all_normals)
    return merged_mesh, all_colors
end

# ── plot! implementation ─────────────────────────────────────────────────────

function plot!(p::StreamTube)
    map!(
        p,
        [:f, :limits, :sizeref, :maxdisplayed, :stepsize, :maxsteps, :starts, :resolution, :colorrange],
        [:tube_mesh, :tube_colors, :computed_colorrange]
    ) do f, limits, sizeref, maxdisplayed, stepsize, maxsteps, starts, resolution, colorrange
        CallType = applicable(f, Point3f(0)) ? Point : Number
        field_func = if CallType === Point
            pt -> Vec3f(f(pt))
        else
            pt -> Vec3f(f(pt[1], pt[2], pt[3]))
        end

        # Determine seed points
        seed_points = if starts === automatic
            _generate_seed_points(limits, maxdisplayed)
        else
            [Point3f(s) for s in starts]
        end

        # Limit number of tubes
        if length(seed_points) > maxdisplayed
            seed_points = seed_points[1:maxdisplayed]
        end

        # Integrate streamlines and build tube meshes
        meshes_and_colors = Tuple{GeometryBasics.Mesh, Vector{Float32}}[]
        for seed in seed_points
            !(seed in limits) && continue
            points, magnitudes = _integrate_streamline(
                field_func, seed, Float64(stepsize), Int(maxsteps), limits
            )
            length(points) < 2 && continue
            result = _build_tube_mesh(points, magnitudes, Float64(sizeref), Int(resolution))
            result === nothing && continue
            push!(meshes_and_colors, result)
        end

        isempty(meshes_and_colors) && return (
            GeometryBasics.Mesh(Point3f[], GLTriangleFace[]),
            Float32[],
            (0.0f0, 1.0f0)
        )

        merged = _merge_tube_meshes(meshes_and_colors)
        merged === nothing && return (
            GeometryBasics.Mesh(Point3f[], GLTriangleFace[]),
            Float32[],
            (0.0f0, 1.0f0)
        )

        mesh_result, color_data = merged

        # Compute colorrange if automatic
        cr = if colorrange === automatic
            if isempty(color_data)
                (0.0f0, 1.0f0)
            else
                cmin, cmax = extrema(color_data)
                cmin ≈ cmax ? (cmin - 0.5f0, cmax + 0.5f0) : (cmin, cmax)
            end
        else
            colorrange
        end

        return mesh_result, color_data, cr
    end

    mesh!(
        p, shared_attributes(p, Mesh),
        p.tube_mesh;
        color=p.tube_colors,
        colorrange=p.computed_colorrange
    )

    return p
end
