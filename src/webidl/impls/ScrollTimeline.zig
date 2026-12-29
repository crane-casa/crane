//! Implementation for ScrollTimeline interface
//!
//! https://drafts.csswg.org/scroll-animations-1/#scrolltimeline-interface
//!
//! What drives it is dom.scroll_timelines'.

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const engine = @import("engine");
const enums = @import("enums");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const animations = dom.animations;
const scroll_timelines = dom.scroll_timelines;
const ScrollTimeline = interfaces.ScrollTimeline;

pub const State = ScrollTimeline.State;

pub const InternalState = scroll_timelines.ScrollState;
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Scroll-driven Animations 2.2.2, `new ScrollTimeline(options)`.
pub fn call_constructor(instance: *runtime.Instance, options: webidl.Opt(dictionaries.ScrollTimelineOptions)) !void {
    const given = options.getOrDefault(.{});
    // 2. "If the source member of options is present, the source member of options", which may be null.
    const source = if (given.source.was_passed) given.source.value else try defaultSource(instance);
    // 3. "Set the axis property of timeline to the corresponding value from options."
    const axis = given.axis orelse ._block_;
    try InternalState.keep(instance, scroll_timelines.Scroll{ .source = source, .axis = axis });
    const document = (if (source) |element| try interfaces.Node.get_ownerDocument(element) else null) orelse animations.registry.documentOfRealm(instance.ctx) orelse return;
    try scroll_timelines.start(instance, document, .{ .source = .{ .given = if (source) |element| .to(element) else null }, .axis = scroll_timelines.axisOf(axis) }, true);
}

/// Step 2, "Otherwise": "the scrollingElement of the Document associated with the Window that is the current global object".
fn defaultSource(instance: *runtime.Instance) !?*runtime.Instance {
    const document = animations.registry.documentOfRealm(engine.currentRealm() orelse instance.ctx) orelse return null;
    return interfaces.Document.get_scrollingElement(document);
}

pub fn get_source(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    // "The values of subject, source, and currentTime are all computed when any of them is requested" (3.3.2), and so is the source of one that a style asks the nearest of.
    if (animations.hooks.timelineOf(instance)) |timeline| if (timeline.progress) |progress| if (progress.source != .given) return progress.sourceElement();
    return InternalState.get(instance, .source);
}

pub fn get_axis(instance: *runtime.Instance) anyerror!enums.ScrollAxis {
    return InternalState.get(instance, .axis);
}
