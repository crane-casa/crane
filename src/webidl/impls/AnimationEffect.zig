//! Implementation for AnimationEffect interface (Web Animations 1 6.5; Web
//! Animations 2's timing hierarchy members).
//!
//! The effect's model (dom.animations.model.Effect) is this impl's, made
//! with every AnimationEffect - a KeyframeEffect's included - and reached by
//! the rest of Crane through dom.animations.hooks.
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#the-animationeffect-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const animations = @import("dom").animations;
const AnimationEffect = interfaces.AnimationEffect;

pub const State = AnimationEffect.State;

pub const ImplError = error{
    NotImplemented,
};

/// The effect's model.
pub const InternalState = animations.model.Effect;

fn effectOf(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

pub fn installHooks() void {
    animations.hooks.installEffect(&effectOf);
}

/// AnimationEffect's own construction steps: its model, with the default
/// timing properties.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    _ = args;
    const effect = try allocator.create(InternalState);
    effect.* = .{ .allocator = allocator, .instance = instance };
    instance.getState(State).own._internal = effect;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const effect = state.own._internal orelse return;
    state.own._internal = null;
    // Its count of its target goes with the effect.
    effect.setTarget(null);
    effect.deinit();
    effect.allocator.destroy(effect);
}

fn modelOf(instance: *runtime.Instance) !*InternalState {
    const effect = effectOf(instance) orelse return error.InvalidStateError;
    // Its times are those of a timeline that a script may have made just now.
    if (effect.animationModel()) |animation| if (animation.timelineModel()) |timeline| animations.registry.askedOf(timeline);
    return effect;
}

// The timing hierarchy (Web Animations 2 4.3): dom.animations.groups.

pub fn get_parent(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return animations.groups.parentOf(instance);
}

pub fn get_previousSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return animations.groups.siblingOf(instance, .previous);
}

pub fn get_nextSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return animations.groups.siblingOf(instance, .next);
}

/// Operation: updateTiming (6.5.4).
pub fn call_updateTiming(instance: *runtime.Instance, timing: webidl.Opt(dictionaries.OptionalEffectTiming)) anyerror!void {
    const effect = try modelOf(instance);
    const allocator = instance.ctx.allocator;
    var easing_text: std.ArrayList(u8) = .empty;
    defer easing_text.deinit(allocator);
    const input = try animations.options.fromOptionalEffectTiming(timing.getOrDefault(.{}), &easing_text, allocator);
    try animations.options.updateTiming(effect, input);
    // CSS Animations 2 section 2: on a CSSAnimation's effect, the members
    // set here are no longer taken from animation-*.
    animations.css_animations.timingUpdated(effect, input);
    animations.registry.effectChanged(effect);
}

pub fn call_replace(instance: *runtime.Instance, effects: []const *runtime.Instance) anyerror!void {
    return animations.groups.replace(instance, effects);
}

pub fn call_before(instance: *runtime.Instance, effects: []const *runtime.Instance) anyerror!void {
    return animations.groups.before(instance, effects);
}

pub fn call_after(instance: *runtime.Instance, effects: []const *runtime.Instance) anyerror!void {
    return animations.groups.after(instance, effects);
}

/// Out of its parent group or its animation.
pub fn call_remove(instance: *runtime.Instance) anyerror!void {
    animations.groups.remove(instance);
}

/// Operation: getTiming (6.5): the specified timing properties.
pub fn call_getTiming(instance: *runtime.Instance) anyerror!dictionaries.EffectTiming {
    const effect = try modelOf(instance);
    // CSS Animations 2 / CSS Transitions 2 6.2: pending style changes first.
    animations.css_animations.flushEffect(effect);
    const t = &effect.timing;
    return .{
        .delay = t.delay,
        .endDelay = t.end_delay,
        .fill = animations.options.fillEnum(t.fill),
        .iterationStart = t.iteration_start,
        .iterations = t.iterations,
        .duration = if (t.duration) |d| .{ .double = d } else .{ .domstring = runtime.DOMString.initInterned("auto") },
        .direction = animations.options.directionEnum(t.direction),
        .easing = runtime.DOMString.initInterned(t.easing.text),
        .playbackRate = 1,
    };
}

/// Operation: getComputedTiming (6.5, 6.5.5): the timing model's values now.
pub fn call_getComputedTiming(instance: *runtime.Instance) anyerror!dictionaries.ComputedEffectTiming {
    const effect = try modelOf(instance);
    animations.css_animations.flushEffect(effect);
    const t = &effect.timing;
    const computed = effect.computed();
    const has_animation = effect.animationModel() != null;
    // Web Animations 2 4.6: on a timeline that the scrolling drives the durations and the times are percentages of it, and the delays are those that were given.
    var room: animations.timing.Timing = undefined;
    const used = effect.usedTiming(&room);
    const is_percentage = if (effect.animationModel()) |animation| animation.isOnProgress() else false;
    const times = animations.times;
    return .{
        .base = .{
            .delay = t.delay,
            .endDelay = t.end_delay,
            // "auto" is the fill used for timing: none.
            .fill = animations.options.fillEnum(t.computedFill()),
            .iterationStart = t.iteration_start,
            .iterations = t.iterations,
            // The iteration duration: "auto" is zero, or all that there is.
            .duration = switch ((try times.toScript(instance.ctx, used.iterationDuration(), is_percentage)).?) {
                .double => |duration| .{ .double = duration },
                .cssnumeric_value => |duration| .{ .cssnumeric_value = duration },
            },
            .direction = animations.options.directionEnum(t.direction),
            .easing = runtime.DOMString.initInterned(t.easing.text),
            .playbackRate = 1,
        },
        // Web Animations 2 4.6: the effect's start time, the time its parent
        // group schedules it at.
        .startTime = try times.toScript(instance.ctx, animations.groups.startTimeOf(instance), is_percentage),
        .endTime = try times.toScript(instance.ctx, animations.groups.endTimeOf(instance, effect), is_percentage),
        .activeDuration = try times.toScript(instance.ctx, used.activeDuration(), is_percentage),
        // The method steps set these three, null included: present members
        // (WebIDL converts a present null to null).
        .localTime = .passed(if (has_animation) try times.toScript(instance.ctx, effect.localTime(), is_percentage) else null),
        .progress = .passed(computed.progress),
        .currentIteration = .passed(computed.current_iteration),
    };
}
