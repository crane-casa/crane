//! Implementation for PointerTimeline interface
//!
//! https://drafts.csswg.org/pointer-animations-1/#pointertimeline-interface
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
const PointerTimeline = interfaces.PointerTimeline;

pub const State = PointerTimeline.State;

/// What its own attributes return.
const Attributes = struct { source: ?*runtime.Instance, axis: enums.PointerAxis };
/// It keeps them as an event keeps its dictionary's members (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(PointerTimeline, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Pointer-driven Animations 2.3.2, `new PointerTimeline(options)`.
pub fn call_constructor(instance: *runtime.Instance, options: webidl.Opt(dictionaries.PointerTimelineOptions)) !void {
    const given = options.getOrDefault(.{});
    try InternalState.keep(instance, Attributes{
        // 2. "If the source member of options is present, the source member of options", which may be null.
        .source = if (given.source.was_passed) given.source.value else try defaultSource(instance),
        // 3. "Set the axis property of timeline to the corresponding value from options."
        .axis = given.axis orelse ._block_,
    });
}

/// Step 2, "Otherwise": "the root element".
fn defaultSource(instance: *runtime.Instance) !?*runtime.Instance {
    const document = animations.registry.documentOfRealm(engine.currentRealm() orelse instance.ctx) orelse return null;
    return interfaces.Document.get_documentElement(document);
}

pub fn get_source(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .source);
}

pub fn get_axis(instance: *runtime.Instance) anyerror!enums.PointerAxis {
    return InternalState.get(instance, .axis);
}
