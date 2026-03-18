"""
    AnimationFrame

A single animation frame representing a snapshot of property changes to apply.
Each frame contains per-plot data changes, layout changes (axis properties),
and an optional label for UI display (e.g. slider).

# Fields
- `data::Vector{NamedTuple}` -- Per-plot property changes (index = plot index in figure)
- `layout::NamedTuple` -- Axis/figure property changes (title, limits, etc.)
- `name::String` -- Frame label for display purposes
"""
struct AnimationFrame
    data::Vector{NamedTuple}
    layout::NamedTuple
    name::String
end

"""
    Frame(; data=NamedTuple[], layout=(;), name="")

Convenience constructor for `AnimationFrame`. `data` can be a single `NamedTuple`
(applied to the first plot) or a vector of them (one per plot).

# Examples
```julia
# Single plot, move points to new positions
Frame(data=(; arg1=[1,2,3], color=:red))

# Multiple plots
Frame(data=[(; arg1=[1,2,3]), (; arg1=[4,5,6])], layout=(; title="Step 1"))
```
"""
function Frame(; data=NamedTuple[], layout=(;), name="")
    datavec = if data isa NamedTuple
        isempty(data) ? NamedTuple[] : [data]
    elseif data isa AbstractVector
        collect(NamedTuple, data)
    else
        [data]
    end
    return AnimationFrame(datavec, layout, name)
end


"""
    MakieAnimation

Holds the state for an animation driven by a sequence of [`AnimationFrame`](@ref)s.
Provides reactive Observables for current frame, progress, and playback state
so that UIs or other code can respond to animation changes.

See [`animate!`](@ref) to create one.
"""
mutable struct MakieAnimation
    figure::Figure
    frames::Vector{AnimationFrame}
    plots::Vector{AbstractPlot}

    # Timing (milliseconds)
    transition_duration::Float64
    frame_duration::Float64
    easing::Any  # Symbol or Function
    loop::Bool

    # Reactive playback state
    playing::Observable{Bool}
    current_frame::Observable{Int}
    progress::Observable{Float64}   # 0.0 to 1.0
    speed::Observable{Float64}

    # Internal bookkeeping
    _tick_handle::Any               # ObserverFunction from on(events.tick)
    _start_time::Float64
    _accumulated_time::Float64
end


"""
    animate!(fig::Figure, frames::Vector{AnimationFrame}; kwargs...) -> MakieAnimation

Animate a figure through a sequence of frames with interpolated transitions.

Each frame describes property changes to apply to the plots in the figure.
Transitions between frames are interpolated using the specified easing function
over `transition_duration` milliseconds, then held for `frame_duration` milliseconds.

# Keywords
- `transition_duration=500`: milliseconds for each transition between frames
- `frame_duration=1000`: milliseconds to hold each fully-applied frame
- `easing=:linear`: easing function (`:linear`, `:sineio`, `:expin`, or a callable `f(t)->t`)
- `loop=false`: whether to loop the animation after the last frame
- `controls=false`: whether to show playback controls (reserved for future use)
- `speed=1.0`: playback speed multiplier

# Returns
A [`MakieAnimation`](@ref) object with reactive Observables and playback controls.

# Example
```julia
fig, ax, plt = lines(rand(10))
frames = [
    Frame(data=(; arg1=rand(10), color=:red),   layout=(; title="Frame 1")),
    Frame(data=(; arg1=rand(10), color=:blue),   layout=(; title="Frame 2")),
    Frame(data=(; arg1=rand(10), color=:green),  layout=(; title="Frame 3")),
]
anim = animate!(fig, frames; transition_duration=300, frame_duration=800)
# Later: pause!(anim), resume!(anim), seek!(anim, 2)
```
"""
function animate!(fig::Figure, frames::Vector{AnimationFrame};
                  transition_duration=500, frame_duration=1000,
                  easing=:linear, loop=false, controls=false, speed=1.0)

    isempty(frames) && error("Cannot animate with zero frames.")

    plots = _collect_figure_plots(fig)

    anim = MakieAnimation(
        fig, frames, plots,
        Float64(transition_duration), Float64(frame_duration),
        easing, loop,
        Observable(false), Observable(1), Observable(0.0), Observable(Float64(speed)),
        nothing, 0.0, 0.0
    )

    _register_tick_handler!(anim)

    # Apply first frame immediately so the figure shows initial state
    _apply_frame!(anim, 1, 1.0)

    # Start playing
    anim.playing[] = true

    return anim
end


# ---------------------------------------------------------------------------
# Frame application
# ---------------------------------------------------------------------------

"""
    _apply_frame!(anim, frame_idx, t)

Apply frame `frame_idx` to the animation's plots and layout.
`t` is the interpolation parameter in [0, 1] where 1.0 means fully applied.
"""
function _apply_frame!(anim::MakieAnimation, frame_idx::Int, t::Float64)
    frame = anim.frames[frame_idx]

    # Apply per-plot data changes
    for (i, changes) in enumerate(frame.data)
        i > length(anim.plots) && break
        _apply_property_changes!(anim.plots[i], changes, t)
    end

    # Apply layout changes (axis title, limits, etc.)
    _apply_layout_changes!(anim.figure, frame.layout, t)
    return nothing
end

function _apply_property_changes!(plot::AbstractPlot, changes::NamedTuple, t::Float64)
    for (key, target) in pairs(changes)
        haskey(plot, key) || continue
        if t >= 1.0
            plot[key] = target
        else
            current = plot[key][]
            plot[key] = interpolate_property(current, target, t)
        end
    end
    return nothing
end

function _apply_layout_changes!(fig::Figure, layout::NamedTuple, t::Float64)
    isempty(pairs(layout)) && return nothing
    ax = _find_first_axis(fig)
    ax === nothing && return nothing

    for (key, value) in pairs(layout)
        if key === :title
            # Title snaps at full application (no interpolation for strings)
            t >= 1.0 && (ax.title = value)
        elseif key === :xlims
            t >= 1.0 && xlims!(ax, value...)
        elseif key === :ylims
            t >= 1.0 && ylims!(ax, value...)
        end
    end
    return nothing
end


# ---------------------------------------------------------------------------
# Tick-driven playback
# ---------------------------------------------------------------------------

function _register_tick_handler!(anim::MakieAnimation)
    scene = anim.figure.scene
    anim._tick_handle = on(scene.events.tick) do tick
        anim.playing[] || return Consume(false)

        # Accumulate elapsed time in ms, scaled by playback speed
        dt = tick.delta_time * 1000.0 * anim.speed[]
        anim._accumulated_time += dt

        n_frames = length(anim.frames)
        total_per_frame = anim.transition_duration + anim.frame_duration
        total_duration = total_per_frame * n_frames

        elapsed = anim._accumulated_time

        # Handle end of animation
        if elapsed >= total_duration
            if anim.loop
                anim._accumulated_time = mod(elapsed, total_duration)
                elapsed = anim._accumulated_time
            else
                _apply_frame!(anim, n_frames, 1.0)
                anim.playing[] = false
                anim.current_frame[] = n_frames
                anim.progress[] = 1.0
                return Consume(false)
            end
        end

        # Determine which frame we're in and the interpolation parameter
        frame_idx = clamp(floor(Int, elapsed / total_per_frame) + 1, 1, n_frames)
        time_in_frame = elapsed - (frame_idx - 1) * total_per_frame

        if time_in_frame <= anim.transition_duration && anim.transition_duration > 0
            # Transition phase: interpolate toward this frame
            raw_t = time_in_frame / anim.transition_duration
            t = apply_easing(raw_t, anim.easing)
            _apply_frame!(anim, frame_idx, t)
        else
            # Hold phase: frame fully applied
            _apply_frame!(anim, frame_idx, 1.0)
        end

        anim.current_frame[] = frame_idx
        anim.progress[] = elapsed / total_duration

        return Consume(false)
    end
    return nothing
end

function _unregister_tick_handler!(anim::MakieAnimation)
    if anim._tick_handle !== nothing
        Observables.off(anim._tick_handle)
        anim._tick_handle = nothing
    end
    return nothing
end


# ---------------------------------------------------------------------------
# Playback controls
# ---------------------------------------------------------------------------

"""
    pause!(anim::MakieAnimation)

Pause animation playback. The current frame is held in place.
"""
pause!(anim::MakieAnimation) = (anim.playing[] = false; nothing)

"""
    resume!(anim::MakieAnimation)

Resume animation playback from where it was paused.
"""
resume!(anim::MakieAnimation) = (anim.playing[] = true; nothing)

"""
    seek!(anim::MakieAnimation, frame_idx::Int)

Jump to a specific frame (1-based). The frame is fully applied immediately
and `current_frame` is updated. If the animation is playing, playback
continues from this position.
"""
function seek!(anim::MakieAnimation, frame_idx::Int)
    frame_idx = clamp(frame_idx, 1, length(anim.frames))
    total_per_frame = anim.transition_duration + anim.frame_duration
    # Set accumulated time to the hold phase of the target frame
    anim._accumulated_time = (frame_idx - 1) * total_per_frame + anim.transition_duration
    _apply_frame!(anim, frame_idx, 1.0)
    anim.current_frame[] = frame_idx
    anim.progress[] = anim._accumulated_time / (total_per_frame * length(anim.frames))
    return nothing
end

"""
    stop!(anim::MakieAnimation)

Stop animation playback and disconnect the tick handler.
After calling this, the animation cannot be resumed — create a new one with `animate!`.
"""
function stop!(anim::MakieAnimation)
    anim.playing[] = false
    _unregister_tick_handler!(anim)
    return nothing
end


# ---------------------------------------------------------------------------
# Video export
# ---------------------------------------------------------------------------

"""
    record(fig::Figure, filename::AbstractString, anim::MakieAnimation; framerate=24, kwargs...)

Record a `MakieAnimation` to a video file. This steps through the animation
offline at the given framerate, producing smooth interpolated output regardless
of real-time performance.

Delegates to `Makie.record(func, fig, path, iter; framerate, kwargs...)` internally.

# Example
```julia
anim = animate!(fig, frames; transition_duration=500)
pause!(anim)  # optional: stop live playback first
record(fig, "animation.mp4", anim; framerate=30)
```
"""
function record(fig::Figure, filename::AbstractString, anim::MakieAnimation;
                framerate=24, kw_args...)
    # Pause live playback so tick handler doesn't interfere
    was_playing = anim.playing[]
    anim.playing[] = false

    n_frames = length(anim.frames)
    total_per_frame = anim.transition_duration + anim.frame_duration
    total_duration = total_per_frame * n_frames
    dt = 1000.0 / framerate  # ms per render frame
    n_render_frames = max(1, ceil(Int, total_duration / dt))

    record(fig, filename, 1:n_render_frames; framerate=framerate, kw_args...) do render_frame
        elapsed = (render_frame - 1) * dt
        frame_idx = clamp(floor(Int, elapsed / total_per_frame) + 1, 1, n_frames)
        time_in_frame = elapsed - (frame_idx - 1) * total_per_frame

        if time_in_frame <= anim.transition_duration && anim.transition_duration > 0
            t = apply_easing(time_in_frame / anim.transition_duration, anim.easing)
        else
            t = 1.0
        end

        _apply_frame!(anim, frame_idx, t)
    end

    # Restore playback state
    anim.playing[] = was_playing
    return nothing
end


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

"""
    _collect_figure_plots(fig::Figure) -> Vector{AbstractPlot}

Collect user-facing plots from all axis-like blocks in a figure.
Iterates `fig.content` and gathers `scene.plots` from each `AbstractAxis`.
"""
function _collect_figure_plots(fig::Figure)
    plots = AbstractPlot[]
    for block in fig.content
        if block isa AbstractAxis
            append!(plots, block.scene.plots)
        end
    end
    return plots
end

"""
    _find_first_axis(fig::Figure) -> Union{Axis, Nothing}

Return the first `Axis` in the figure's content, or `nothing`.
"""
function _find_first_axis(fig::Figure)
    for block in fig.content
        block isa Axis && return block
    end
    return nothing
end
