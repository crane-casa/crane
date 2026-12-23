//! Lane ev1 (the Event's memory): what an Event keeps is pinned here, so
//! that a byte added to every Event is a decision, not an accident.
//!
//! Step 1: the event's path is the dispatch's, not the Event's. Blink's
//! Event holds one traced pointer to its path (event_path_, core/dom/events/
//! event.h), WebKit's one weak pointer set for the dispatch (m_eventPath,
//! dom/Event.h), Gecko's WidgetEvent one raw pointer to the dispatch's chain
//! (mPath, widget/BasicEvents.h). Crane's kept four path items inline, each
//! with its own inline touch target list: 848 of the state's 1,024 bytes,
//! in every Event, dispatched or not.
//!
//! Step 2: every byte that was left. The state kept a copy of its allocator
//! (16 bytes; it now takes its Browser's at each use); the currentTarget and
//! its generation (16 bytes) are the dispatch's, since DOM makes
//! currentTarget null outside dispatch; what keeps a relatedTarget safe to
//! read (56 bytes: the kept instance with its generation and realm, and the
//! counted hold) is a block made only for an event that has one, as Blink
//! and WebKit keep the related target on MouseEvent and FocusEvent alone;
//! the phase is one byte beside the seven flags; and a CustomEvent kept a
//! block of its own for a flag nothing read (its detail is in its State now). What remains in every Event's
//! 80 bytes: DOM's flags, phase, target and relatedTarget, the touch target
//! list and path pointers, the related keep's pointer, and what keeps the
//! target safe to read after dispatch - its slab generation, the traced
//! edge's record and the counted hold.
const std = @import("std");
const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");

const EventState = dom.event_dispatch.EventState;

test "an Event's state holds a pointer to its path, never the path's items" {
    // 64-bit hosts (the pool's, and every target Crane ships for).
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    try std.testing.expect(@FieldType(EventState, "path") == ?*dom.event_dispatch.DispatchPath);
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(dom.event_dispatch.TouchTargetList));
}

test "an Event's state is 104 bytes: 80 and its inline type" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    // 1,024 bytes before lane ev1; 176 with the path at dispatch; 160
    // without the allocator copy; 112 with the relatedTarget's keep in a
    // block of its own; 96 with the currentTarget in the dispatch; 88 with
    // the phase in one byte; 112 with a short type's bytes in it (node650:
    // the state is in the event's State block, and a type of up to 23 bytes
    // that is not a listed type takes no block of its own); 104 with the
    // target's hold in two words.
    try std.testing.expectEqual(@as(usize, 104), @sizeOf(EventState));
    try std.testing.expectEqual(@as(usize, 23), @sizeOf(@FieldType(EventState, "type_storage")));
    try std.testing.expect(!@hasField(EventState, "allocator"));
    try std.testing.expect(!@hasField(EventState, "current_target"));
    try std.testing.expect(!@hasField(EventState, "current_target_generation"));
    try std.testing.expect(@FieldType(EventState, "related_keep") == ?*dom.event_dispatch.RelatedKeep);
    try std.testing.expect(@FieldType(EventState, "phase") == u8);
    // The safety fields are the same types they were, wherever they are:
    // the kept instance (pointer, slab generation, realm) and the counted
    // hold (pointer, slab generation), and the generations are the slab's
    // full width.
    try std.testing.expect(@FieldType(dom.event_dispatch.RelatedKeep, "kept") == dom.custom_elements.KeptInstance);
    try std.testing.expect(@FieldType(dom.event_dispatch.RelatedKeep, "hold") == dom.node_holds.RefHold);
    try std.testing.expectEqual(@as(usize, 40), @sizeOf(dom.event_dispatch.RelatedKeep));
    try std.testing.expect(@FieldType(EventState, "target_hold") == dom.node_holds.RefHold);
    try std.testing.expect(@FieldType(EventState, "target_generation") == u64);
    try std.testing.expect(@FieldType(dom.event_dispatch.DispatchPath, "current_target_generation") == u64);
}

test "an Event is one State block with its dispatch state in it, and a CustomEvent's is that and its detail" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    // The generated State: the type (24), six booleans, the time stamp, and
    // since node650 the dispatch state itself (runtime.OwnState) and the
    // chain's live bits, where it held a pointer to a block of the state's
    // own: 40 + 104 + the live byte, aligned.
    try std.testing.expectEqual(@as(usize, 152), @sizeOf(interfaces.Event.State));
    try std.testing.expect(interfaces.Event.State.internal_kind == .embedded);
    // An Event and its detail: a value of two words since node650
    // (engine.TracedValueHold), as each browser's event has one field for it.
    // Lane ev1 had it on the wrapper instead, which took a private property
    // and a wait in the wrapper cache for every CustomEvent, no detail
    // included; before that it was a 16-byte block and a pointer to it.
    try std.testing.expectEqual(@sizeOf(interfaces.Event.State) + @sizeOf(engine.TracedValueHold), @sizeOf(interfaces.CustomEvent.State));
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(engine.TracedValueHold));
}

test "a dispatch keeps 32 path items of 72 bytes in its frame" {
    // The path's inline items are stack a nested dispatch pays again at
    // every level (WebKit: room for 32 EventContexts, of four to seven
    // pointers and eight more bytes each, in every dispatch's frame).
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    const DispatchPath = dom.event_dispatch.DispatchPath;
    try std.testing.expectEqual(@as(usize, 72), @sizeOf(dom.event_dispatch.PathItem));
    try std.testing.expectEqual(@as(usize, 32), DispatchPath.inline_capacity);
    // The header: the allocator, the length, the heap items, the touch
    // targets and their count, the current target and its generation. 88
    // bytes since the touch targets carry the path's references on them
    // (lane ev2: a std.MultiArrayList is one word smaller than the plain
    // list it replaced, 96 bytes then).
    try std.testing.expectEqual(@as(usize, 32 * 72 + 88), @sizeOf(DispatchPath));
}
