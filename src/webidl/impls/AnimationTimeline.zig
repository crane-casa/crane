//! Implementation for AnimationTimeline interface (Web Animations 1 6.2;
//! Web Animations 2's currentTime, duration and play()).
//!
//! The timeline's model (dom.animations.model.Timeline) is this impl's,
//! made with every AnimationTimeline - a DocumentTimeline's included - and
//! reached by the rest of Crane through dom.animations.hooks.
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#the-animationtimeline-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const animations = @import("dom").animations;
const AnimationTimeline = interfaces.AnimationTimeline;

pub const State = AnimationTimeline.State;

pub const ImplError = error{
    NotImplemented,
};

/// The timeline's model.
pub const InternalState = animations.model.Timeline;

const Own = runtime.OwnState(State, InternalState);

fn timelineOf(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

pub fn installHooks() void {
    animations.hooks.installTimeline(&timelineOf);
}

/// AnimationTimeline's own construction steps: its model.
pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
    Own.createFor(Made, instance).* = .{ .instance = instance };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    if (timelineOf(instance)) |timeline| timeline.deinit();
    Own.remove(instance);
}

/// Getter for currentTime: the timeline's current time, null while
/// inactive (6.2). A percentage of one that goes by the scrolling.
pub fn get_currentTime(instance: *runtime.Instance) anyerror!?typedefs.CSSNumberish {
    const timeline = timelineOf(instance) orelse return null;
    animations.registry.askedOf(timeline);
    return animations.times.toScript(instance.ctx, timeline.currentTime(), timeline.progress != null);
}

/// Web Animations 2 2.3: the duration of a timeline that goes with the time is unresolved, and of one that goes by how far something is
/// scrolled or moved "100%" - a ScrollTimeline's, which a ViewTimeline is, and a PointerTimeline's.
pub fn get_duration(instance: *runtime.Instance) anyerror!?typedefs.CSSNumberish {
    if (instance.stateAs(interfaces.ScrollTimeline.State) == null and instance.stateAs(interfaces.PointerTimeline.State) == null) return null;
    return .{ .cssnumeric_value = try interfaces.CSSUnitValue.call_constructor(instance.ctx, 100, "percent") };
}

/// Operation: play (Web Animations 2 6.2): a new Animation with this
/// timeline and `effect`, played.
pub fn call_play(instance: *runtime.Instance, effect: webidl.Opt(?*runtime.Instance)) anyerror!*runtime.Instance {
    const realm = instance.ctx;
    const animation_instance = try interfaces.Animation.init(realm.allocator, realm);
    errdefer animation_instance.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(animation_instance));
    const new_effect: ?*runtime.Instance = if (effect.was_passed) effect.value else null;
    try animations.constructAnimation(animation_instance, new_effect, .{ .value = instance });
    const animation = animations.hooks.animationOf(animation_instance) orelse return error.InvalidStateError;
    try animation.play(true);
    return animation_instance;
}
