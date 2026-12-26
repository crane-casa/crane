//! `textInput`, the legacy event of the text that the user puts in a field or an editing host (UI Events 8.4 "Legacy TextEvent events" and
//! the algorithms that it sends to: "fire key input events", "fire a TextEvent", "handle native paste"; GitHub #1342). React's
//! onBeforeInput hears a typed letter from it alone: `'TextEvent' in window` is its sign that the event comes.
//!
//! It is fired between the `beforeinput` and the change, and one that is canceled leaves the field as it is. Text that is typed, or that a
//! client puts in for the user, is its data, a line break "\n" - in a field that has lines - and what is pasted or dropped the same: the
//! empty string in an editing host, whose `beforeinput` has a dataTransfer. Nothing else is told by it: no deletion, no command of a
//! script's.
//!
//! Gecko does this for every insertion (EditorBase::AutoEditActionDataSetter::MaybeDispatchBeforeInputEvent, behind the `beforeinput`), a
//! drop too. Blink does it so but for a drop, which it tells before the `beforeinput` (DragController::DispatchTextInputEventFor), and
//! WebKit before every one, since the insertion is the event's default action there (Editor::handleTextEvent). One order for all is what a
//! page can count on, and it is the specification's.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dom = @import("dom");
const Instance = runtime.Instance;

const log = std.log.scoped(.text_input_event);

/// "Fire a TextEvent" with "textInput" and `data` at `target`; whether it was not canceled. Script runs.
pub fn fire(target: *Instance, data: []const u8) bool {
    const event = create(target, data) catch |err| {
        log.debug("textInput not fired: {}", .{err});
        return true;
    };
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    return dom.fire_event.dispatchTrusted(target, event) catch true;
}

/// "Create a TextEvent": it bubbles, is cancelable and composed, and its view is the window.
fn create(target: *Instance, data: []const u8) !*Instance {
    const event = try interfaces.TextEvent.init(target.ctx.allocator, target.ctx);
    errdefer runtime.gc.releaseFailedConstruction(event);
    const event_type = runtime.DOMString.initInterned("textInput");
    try dom.event_construction.innerEventCreationSteps(event, event_type, .{ .bubbles = true, .cancelable = true, .composed = true });
    const document = (interfaces.Node.get_ownerDocument(target) catch null) orelse target;
    const window = interfaces.Document.get_defaultView(document) catch null;
    try interfaces.TextEvent.call_initTextEvent(event, event_type, .passed(true), .passed(true), .passed(window), .passed(runtime.DOMString.initInterned(data)));
    return event;
}
