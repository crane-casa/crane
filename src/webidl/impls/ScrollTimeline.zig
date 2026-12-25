//! Implementation for ScrollTimeline interface
//!
//! https://drafts.csswg.org/scroll-animations-1/#scrolltimeline-interface
//!
//! What drives it is not read yet, so the timeline is inactive: its currentTime is null (AnimationTimeline's), and an animation it is
//! given to waits.

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const engine = @import("engine");
const enums = @import("enums");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const animations = dom.animations;
const ScrollTimeline = interfaces.ScrollTimeline;

pub const State = ScrollTimeline.State;

/// What its own attributes return.
const Attributes = struct { source: ?*runtime.Instance, axis: enums.ScrollAxis };
/// It keeps them as an event keeps its dictionary's members (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(ScrollTimeline, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Scroll-driven Animations 2.2.2, `new ScrollTimeline(options)`.
pub fn call_constructor(instance: *runtime.Instance, options: webidl.Opt(dictionaries.ScrollTimelineOptions)) !void {
    const given = options.getOrDefault(.{});
    try InternalState.keep(instance, Attributes{
        // 2. "If the source member of options is present, the source member of options", which may be null.
        .source = if (given.source.was_passed) given.source.value else try defaultSource(instance),
        // 3. "Set the axis property of timeline to the corresponding value from options."
        .axis = given.axis orelse ._block_,
    });
}

/// Step 2, "Otherwise": "the scrollingElement of the Document associated with the Window that is the current global object".
fn defaultSource(instance: *runtime.Instance) !?*runtime.Instance {
    const document = animations.registry.documentOfRealm(engine.currentRealm() orelse instance.ctx) orelse return null;
    return interfaces.Document.get_scrollingElement(document);
}

pub fn get_source(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .source);
}

pub fn get_axis(instance: *runtime.Instance) anyerror!enums.ScrollAxis {
    return InternalState.get(instance, .axis);
}
