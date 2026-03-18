import Animations

"""
    interpolate_property(a, b, t::Real)

Interpolate between values `a` and `b` at parameter `t` in [0, 1].
Dispatches on the type of `a` for type-appropriate interpolation.

Used by the animation engine to smoothly transition plot attributes
between keyframe values.
"""
function interpolate_property end

# ============================================================================
# Numbers — promote to Float64 and lerp
# ============================================================================

interpolate_property(a::Real, b::Real, t::Real) = a + (b - a) * t

# ============================================================================
# Points / Vectors — component-wise lerp
# ============================================================================

function interpolate_property(a::VecTypes{N, T}, b::VecTypes{N, T}, t::Real) where {N, T}
    return a .+ (b .- a) .* t
end

# Handle mixed element types by promoting
function interpolate_property(a::VecTypes{N}, b::VecTypes{N}, t::Real) where {N}
    return a .+ (b .- a) .* t
end

# ============================================================================
# Colors — interpolate in Lab space for perceptual uniformity
# ============================================================================

function interpolate_property(a::Colorant, b::Colorant, t::Real)
    lab_a = Lab(a)
    lab_b = Lab(b)
    lab_result = Lab(
        lab_a.l + (lab_b.l - lab_a.l) * t,
        lab_a.a + (lab_b.a - lab_a.a) * t,
        lab_a.b + (lab_b.b - lab_a.b) * t,
    )
    return convert(typeof(a), lab_result)
end

# Transparent colors — interpolate color in Lab, alpha linearly
function interpolate_property(a::TransparentColor, b::TransparentColor, t::Real)
    rgb_interp = interpolate_property(color(a), color(b), t)
    alpha_interp = alpha(a) + (alpha(b) - alpha(a)) * t
    return coloralpha(rgb_interp, alpha_interp)
end

# ============================================================================
# Data arrays — element-wise interpolation
# ============================================================================

function interpolate_property(a::AbstractVector, b::AbstractVector, t::Real)
    n = min(length(a), length(b))
    len = max(length(a), length(b))
    result = similar(a, promote_type(eltype(a), eltype(b)), len)
    for i in 1:n
        result[i] = interpolate_property(a[i], b[i], t)
    end
    if length(a) > n
        for i in (n + 1):length(a)
            result[i] = a[i]
        end
    elseif length(b) > n
        for i in (n + 1):length(b)
            result[i] = b[i]
        end
    end
    return result
end

# ============================================================================
# Tuples — element-wise (e.g. axis limits (xmin, xmax))
# ============================================================================

function interpolate_property(a::NTuple{N, Any}, b::NTuple{N, Any}, t::Real) where {N}
    return ntuple(i -> interpolate_property(a[i], b[i], t), Val(N))
end

# ============================================================================
# Quaternions — spherical linear interpolation (slerp)
# ============================================================================

function interpolate_property(a::Quaternionf, b::Quaternionf, t::Real)
    # Dot product of quaternion components
    dot_val = a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4]

    # Flip sign for shortest path
    if dot_val < 0
        b = Quaternionf(-b[1], -b[2], -b[3], -b[4])
        dot_val = -dot_val
    end

    # Nearly parallel — fall back to normalized lerp
    if dot_val > 0.9995f0
        return normalize(Quaternionf(
            a[1] + (b[1] - a[1]) * t,
            a[2] + (b[2] - a[2]) * t,
            a[3] + (b[3] - a[3]) * t,
            a[4] + (b[4] - a[4]) * t,
        ))
    end

    theta = acos(clamp(dot_val, -1.0f0, 1.0f0))
    sin_theta = sin(theta)
    wa = sin((1 - t) * theta) / sin_theta
    wb = sin(t * theta) / sin_theta

    return Quaternionf(
        wa * a[1] + wb * b[1],
        wa * a[2] + wb * b[2],
        wa * a[3] + wb * b[3],
        wa * a[4] + wb * b[4],
    )
end

# ============================================================================
# Discrete types — snap at t = 0.5
# ============================================================================

interpolate_property(a::Bool, b::Bool, t::Real) = t < 0.5 ? a : b
interpolate_property(a::Symbol, b::Symbol, t::Real) = t < 0.5 ? a : b
interpolate_property(a::AbstractString, b::AbstractString, t::Real) = t < 0.5 ? a : b

# ============================================================================
# Fallback — snap for any unhandled type
# ============================================================================

interpolate_property(a, b, t::Real) = t < 0.5 ? a : b

# ============================================================================
# Easing integration
# ============================================================================

"""
    apply_easing(t::Real, easing) -> Real

Apply an easing function to parameter `t` in [0, 1].
Supports bare functions, `Symbol` presets, and `Animations.Easing` objects.
"""
function apply_easing(t::Real, easing::Function)
    return easing(t)
end

function apply_easing(t::Real, easing::Symbol)
    return _symbol_to_easing(easing)(t)
end

# Animations.Easing — use its interpolation_ratio machinery
function apply_easing(t::Real, easing::Animations.Easing)
    return Animations.interpolation_ratio(easing.easing, t)
end

# Linear fallback for anything else (including `nothing`)
apply_easing(t::Real, ::Nothing) = Float64(t)
apply_easing(t::Real, easing) = Float64(t)

"""
    _symbol_to_easing(sym::Symbol) -> Function

Map common easing names to callable functions.
"""
function _symbol_to_easing(sym::Symbol)
    sym === :linear    && return identity
    sym === :ease      && return Animations.f_sineio
    sym === :sineio    && return Animations.f_sineio
    sym === :saccadic  && return t -> Animations.f_saccadic(t, 2)
    sym === :polyin    && return t -> Animations.f_polyin(t, 2)
    sym === :polyout   && return t -> Animations.opposite(Animations.f_polyin)(t, 2)
    sym === :polyio    && return t -> Animations.f_polyio(t, 2)
    sym === :expin     && return t -> Animations.f_expin(t, 2)
    sym === :expout    && return t -> Animations.opposite(Animations.f_expin)(t, 2)
    return identity
end
