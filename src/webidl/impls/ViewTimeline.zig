//! Implementation for ViewTimeline interface
//!
//! https://drafts.csswg.org/scroll-animations-1/#viewtimeline-interface
//!
//! What drives it is not read yet, so the timeline is inactive (dom.scroll_timelines).

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const scroll_timelines = dom.scroll_timelines;
const ViewTimeline = interfaces.ViewTimeline;

pub const State = ViewTimeline.State;

const Subject = struct { subject: *runtime.Instance };
/// It keeps it as an event keeps its dictionary's members (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(ViewTimeline, Subject);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Scroll-driven Animations 3.3.2, `new ViewTimeline(options)`.
pub fn call_constructor(instance: *runtime.Instance, options: dictionaries.ViewTimelineOptions) !void {
    // 4. "Parse it as a <'view-timeline-inset'> value", and what else throws a TypeError. (What the two insets are is for the timeline that is driven.)
    if (options.inset) |inset| if (!try scroll_timelines.isInset(instance.ctx.allocator, inset)) return runtime.exception_text.fail(error.TypeError, "An inset is one or two of 'auto', a length and a percentage.");
    // 2. "Set the subject and axis properties of timeline to the corresponding values from options." (3, its source: `scroll_timelines.sourceOf`.)
    try InternalState.keep(instance, Subject{ .subject = options.subject });
    try scroll_timelines.ScrollState.keep(instance, scroll_timelines.Scroll{ .source = null, .axis = options.axis orelse ._block_ });
}

pub fn get_subject(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .subject);
}

/// Getter for startOffset
pub fn get_startOffset(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return error.NotImplemented;
}

/// Getter for endOffset
pub fn get_endOffset(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return error.NotImplemented;
}
