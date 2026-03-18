"""
    cone3d(x, y, z, u, v, w; kwargs...)
    cone3d(positions, directions; kwargs...)

Plots oriented 3D cones representing a vector field. Each cone is placed at a
position `(x, y, z)` and oriented along the direction `(u, v, w)`, with size
proportional to the vector magnitude.

This is analogous to Plotly's `cone` trace type for 3D vector field visualization.

## Examples

```julia
# Uniform grid
x, y, z = 1:3, 1:3, 1:3
u = [Float64(i) for i in x, j in y, k in z]
v = [Float64(j) for i in x, j in y, k in z]
w = [Float64(k) for i in x, j in y, k in z]
cone3d(vec(x .+ y' .* 0), vec(y' .+ x .* 0), vec(z'), vec(u), vec(v), vec(w))
```
"""
@recipe Cone3D (positions, directions) begin
    "Scale factor applied to cone size (after optional normalization)."
    sizeref = 1.0
    """
    Controls which part of the cone is placed at the given position.
    - `:tail` (default): the base of the cone sits at the position, cone points away.
    - `:center`: the midpoint of the cone is at the position.
    - `:tip`: the tip of the cone is at the position, cone points toward it.
    """
    anchor = :tail
    "If `true`, all cones are drawn with equal size (unit length scaled by `sizeref`)."
    normalize = false
    "Number of segments around the cone base. Higher values produce rounder cones."
    quality = 20
    """
    Sets the color of each cone. Defaults to coloring by vector magnitude.
    Can be a single color, a vector of colors, or a vector of numbers
    (mapped through the colormap).
    """
    color = automatic
    mixin_generic_plot_attributes()...
    mixin_shading_attributes()...
    mixin_colormap_attributes()...
end

conversion_trait(::Type{<:Cone3D}) = ArrowLike()

"""
    _cone_mesh(resolution::Int)

Generate a unit cone mesh with base at z=0 (radius 0.5) and tip at z=1.
The mesh is aligned along +z so that MeshScatter's rotation (Vec3f direction
-> rotation_between(Vec3f(0,0,1), dir)) orients it correctly.
"""
function _cone_mesh(resolution::Int)
    # Vertices: base center, base circle, tip
    n = max(resolution, 3)
    # base center + n base vertices + tip = n + 2 vertices
    vertices = Vector{Point3f}(undef, n + 2)
    normals  = Vector{Vec3f}(undef, n + 2)

    # Base center
    vertices[1] = Point3f(0, 0, 0)
    normals[1]  = Vec3f(0, 0, -1)

    # Base circle vertices (at z=0, radius=0.5)
    for i in 1:n
        angle = 2f0 * Float32(pi) * (i - 1) / n
        ca, sa = cos(angle), sin(angle)
        vertices[i + 1] = Point3f(0.5f0 * ca, 0.5f0 * sa, 0)
        # Side normal: for a cone with half-angle atan(0.5/1), the normal
        # has a z-component of 0.5 (pointing outward along the slope)
        normals[i + 1] = normalize(Vec3f(ca, sa, 0.5f0))
    end

    # Tip
    vertices[n + 2] = Point3f(0, 0, 1)
    normals[n + 2]  = Vec3f(0, 0, 1)

    # Faces
    # Base cap: triangles from center to adjacent base vertices (wound clockwise when viewed from -z)
    # Side: triangles from base edge to tip
    faces = Vector{GLTriangleFace}(undef, 2n)
    for i in 1:n
        i_next = mod1(i + 1, n)
        # Base cap (reversed winding for outward-facing -z normal)
        faces[i] = GLTriangleFace(1, i_next + 1, i + 1)
        # Side face
        faces[n + i] = GLTriangleFace(i + 1, i_next + 1, n + 2)
    end

    return GeometryBasics.Mesh(vertices, faces; normal=normals)
end

function _cone_anchor_offset(anchor::Symbol)
    if anchor === :tail
        return 0.0f0
    elseif anchor === :center
        return 0.5f0
    elseif anchor === :tip
        return 1.0f0
    else
        error("anchor = $anchor not recognized. Use :tail, :center, or :tip.")
    end
end
_cone_anchor_offset(anchor::Real) = Float32(anchor)

function Makie.plot!(plot::Cone3D)
    # Generate the cone mesh marker
    map!(_cone_mesh, plot, [:quality], :cone_marker)

    # Compute magnitudes for sizing and coloring
    map!(plot, [:directions], :magnitudes) do dirs
        return Float32[norm(d) for d in dirs]
    end

    # Compute markersize: Vec3f(diameter, diameter, length) per cone
    map!(plot, [:magnitudes, :sizeref, :normalize], :cone_sizes) do mags, sizeref, do_normalize
        return map(mags) do mag
            len = do_normalize ? Float32(sizeref) : Float32(mag * sizeref)
            # diameter = length * 0.4 gives a reasonable aspect ratio
            diameter = len * 0.4f0
            return Vec3f(diameter, diameter, len)
        end
    end

    # Compute positions offset by anchor
    map!(plot, [:positions, :directions, :magnitudes, :anchor, :sizeref, :normalize], :cone_positions) do positions, dirs, mags, anchor, sizeref, do_normalize
        offset_frac = _cone_anchor_offset(anchor)
        iszero(offset_frac) && return Point3f.(positions)
        return map(positions, dirs, mags) do pos, dir, mag
            mag < eps(Float32) && return Point3f(pos)
            len = do_normalize ? Float32(sizeref) : Float32(mag * sizeref)
            # Shift position backward along the direction by offset_frac * length
            unit_dir = dir / mag
            return Point3f(pos .- offset_frac * len * unit_dir)
        end
    end

    # Compute rotation vectors (Vec3f direction for meshscatter)
    # MeshScatter converts Vec3f to quaternion via rotation_between(Vec3f(0,0,1), dir)
    map!(plot, [:directions], :cone_rotations) do dirs
        return map(dirs) do dir
            mag = norm(dir)
            mag < eps(Float32) && return Vec3f(0, 0, 1)
            return Vec3f(dir / mag)
        end
    end

    # Resolve color: default to magnitudes for colormap
    map!(plot, [:color, :magnitudes], :resolved_color) do color, mags
        color === automatic && return mags
        return color
    end

    meshscatter!(
        plot, shared_attributes(plot, MeshScatter),
        plot.cone_positions;
        marker = plot.cone_marker,
        markersize = plot.cone_sizes,
        rotation = plot.cone_rotations,
        color = plot.resolved_color,
        transform_marker = false,
    )

    return plot
end

function data_limits(plot::Cone3D)
    pos_bb = Rect3d(plot.positions[])
    # Extend by the endpoint of each cone direction
    endpoints = plot.positions[] .+ plot.directions[]
    return update_boundingbox(pos_bb, Rect3d(endpoints))
end

function boundingbox(plot::Cone3D, space::Symbol)
    bb = Rect3d()
    for p in plot.plots
        p.visible[] || continue
        bb = update_boundingbox(bb, data_limits(p))
    end
    return bb
end
