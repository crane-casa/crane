//! Implementation for ViewTimeline interface
//!
//! https://drafts.csswg.org/scroll-animations-1/#viewtimeline-interface
//!
//! What drives it is dom.scroll_timelines'.

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const animations = dom.animations;
const scroll_timelines = dom.scroll_timelines;
const ViewTimeline = interfaces.ViewTimeline;

pub const State = ViewTimeline.State;

pub const InternalState = scroll_timelines.ViewState;
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Scroll-driven Animations 3.3.2, `new ViewTimeline(options)`.
pub fn call_constructor(instance: *runtime.Instance, options: dictionaries.ViewTimelineOptions) !void {
    // 4. "Parse it as a <'view-timeline-inset'> value", and what else throws a TypeError.
    const insets = (try scroll_timelines.insetsOf(instance.ctx.allocator, options.inset)) orelse
        return runtime.exception_text.fail(error.TypeError, "An inset is one or two of 'auto', a length and a percentage, in no unit of a font or of the window.");
    defer insets.release();
    // 2. "Set the subject and axis properties of timeline to the corresponding values from options."
    const axis = options.axis orelse ._block_;
    try InternalState.keep(instance, scroll_timelines.Subjected{ .subject = options.subject });
    try scroll_timelines.ScrollState.keep(instance, scroll_timelines.Scroll{ .source = null, .axis = axis });
    // 3. "Set the source of timeline to the subject's nearest ancestor scroll container element": it is found when it is asked for.
    const document = (try interfaces.Node.get_ownerDocument(options.subject)) orelse return;
    try scroll_timelines.start(instance, document, .{
        .source = .{ .nearest = .{ .of = .to(options.subject) } },
        .axis = scroll_timelines.axisOf(axis),
        .view = .{ .subject = .to(options.subject), .insets = insets },
    }, true);
}

pub fn get_subject(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .subject);
}

/// Getter for startOffset: "the starting (0% progress) scroll position of the view progress timeline as a length offset (in px) from the scroll origin. Null when the timeline is inactive."
pub fn get_startOffset(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return offsetOf(instance, .start);
}

/// Getter for endOffset, the ending (100% progress) one.
pub fn get_endOffset(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return offsetOf(instance, .end);
}

fn offsetOf(instance: *runtime.Instance, end: enum { start, end }) !?*runtime.Instance {
    const timeline = animations.hooks.timelineOf(instance) orelse return null;
    animations.registry.askedOf(timeline);
    const sample = (timeline.progress orelse return null).sample orelse return null;
    return try interfaces.CSSUnitValue.call_constructor(instance.ctx, if (end == .start) sample.from else sample.to, "px");
}
