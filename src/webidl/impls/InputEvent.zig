//! Implementation for InputEvent interface
//!
//! Spec: https://w3c.github.io/uievents/#interface-inputevent and
//! https://w3c.github.io/input-events/#interface-InputEvent
//!
//! ```idl
//! [Exposed=Window]
//! interface InputEvent : UIEvent {
//!   constructor(DOMString type, optional InputEventInit eventInitDict = {});
//!   readonly attribute USVString? data;
//!   readonly attribute boolean isComposing;
//!   readonly attribute DOMString inputType;
//!   readonly attribute DataTransfer? dataTransfer;
//!   sequence<StaticRange> getTargetRanges();
//! };
//! dictionary InputEventInit : UIEventInit {
//!   DOMString? data = null; boolean isComposing = false; DOMString inputType = "";
//!   DataTransfer? dataTransfer = null; sequence<StaticRange> targetRanges = [];
//! };
//! ```
//!
//! dataTransfer is kept as SubmitEvent keeps its submitter: a traced edge
//! (Blink's InputEvent::Trace visits data_transfer_), a link and its realm as
//! the teardown net. The paste action gives its beforeinput and input in an
//! editing host one (Input Events 2, insertFromPaste: "dataTransfer" holds
//! what is inserted; src/html/execcommand/clipboard.zig).
//! Its target ranges (Input Events 2, specs/w3c/input-events.md "target
//! ranges"): the StaticRanges of InputEventInit's targetRanges, kept as
//! dataTransfer is - a traced edge each (Blink's InputEvent::Trace visits
//! ranges_), a link and its realm as the teardown net - and returned by
//! getTargetRanges(). The editing key paths give their trusted beforeinput
//! the range the action will change (src/html/execcommand/root.zig).

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const event_construction = dom.event_construction;
const InputEvent = interfaces.InputEvent;

pub const State = InputEvent.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// The data, or the null data.
    has_data: bool = false,
    is_composing: bool = false,
    data: dom.KeptText = .{},
    input_type: dom.KeptText = .{},
    data_transfer: ?dom.same_object.Link = null,
    data_transfer_realm: ?runtime.Context = null,
    /// The target ranges, in order; each traced in its own slot.
    target_ranges: std.ArrayList(TargetRange) = .empty,

    /// runtime.VTable.ends_plainly: short texts are here, and it keeps no DataTransfer and no range.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "has_data", "is_composing", "data", "input_type", "data_transfer", "data_transfer_realm", "target_ranges" });
        }
        const self: *const InternalState = &state._embedded;
        return self.data.isInPlace() and self.input_type.isInPlace() and self.data_transfer == null and self.target_ranges.capacity == 0;
    }
};

/// One target range: the StaticRange, its realm (the teardown net), and the
/// name of the traced slot that keeps it.
const TargetRange = struct {
    link: dom.same_object.Link,
    realm: runtime.Context,
    slot_name: [24]u8 = undefined,
    slot_len: usize = 0,

    fn slot(self: *const TargetRange) engine.TracedSlot {
        return .{ .name = self.slot_name[0..self.slot_len] };
    }
};

const Own = runtime.OwnState(State, InternalState);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// Construction: the UIEvent part is made (the generated chain); InputEvent's own state.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// What it keeps; the UIEvent part's end follows.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    const allocator = instance.ctx.allocator;
    // A native event can die before its wrapper exists: end the edge
    // waiting for that wrapper (SubmitEvent's submitter likewise).
    if (internal.data_transfer != null) engine.forgetTracedChild(instance, .{ .name = "dataTransfer" });
    for (internal.target_ranges.items) |*range| engine.forgetTracedChild(instance, range.slot());
    internal.target_ranges.deinit(allocator);
    internal.data.deinit(allocator);
    internal.input_type.deinit(allocator);
    Own.remove(instance);
}

/// Constructor: inner event creation steps, UIEventInit's members, then
/// data, isComposing and inputType.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.InputEventInit)) !void {
    const dict = event_construction.optionsOf(&eventInitDict);
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(&dict.base.base));
    event_construction.initializeUIEvent(instance, event_construction.uiEventInitFrom(&dict.base));

    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const allocator = instance.ctx.allocator;
    if (dict.data) |data| {
        try internal.data.set(allocator, data.asSlice());
        internal.has_data = true;
    }
    if (dict.inputType) |input_type| try internal.input_type.set(allocator, input_type.asSlice());
    internal.is_composing = dict.isComposing orelse false;
    if (dict.dataTransfer) |data_transfer| {
        internal.data_transfer = dom.same_object.Link.to(data_transfer);
        internal.data_transfer_realm = data_transfer.ctx;
        try engine.traceChildChecked(instance, data_transfer, .{ .name = "dataTransfer" });
    }
    // "When an InputEvent object is created, its target ranges are set to
    // the value of the targetRanges attribute of the InputEventInit
    // dictionary, or to an empty sequence if that attribute was not given."
    if (dict.targetRanges) |ranges| {
        try internal.target_ranges.ensureTotalCapacity(allocator, ranges.len);
        for (ranges, 0..) |range, i| {
            var entry: TargetRange = .{ .link = dom.same_object.Link.to(range), .realm = range.ctx };
            const name = std.fmt.bufPrint(&entry.slot_name, "targetRanges[{d}]", .{i}) catch |err| invariant.unexpected(err, @src());
            entry.slot_len = name.len;
            // The slot names the entry's own bytes: traced from where the
            // list keeps it (its capacity was reserved, so it never moves).
            internal.target_ranges.appendAssumeCapacity(entry);
            const stored = &internal.target_ranges.items[internal.target_ranges.items.len - 1];
            try engine.traceChildChecked(instance, range, stored.slot());
        }
    }
}

/// `new InputEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const dom.CallText) error{AskGeneric}!*runtime.Instance {
    return event_construction.startOfType(InputEvent, realm, event_type);
}

// data, isComposing and inputType: what the event was initialized to, each a direct member (codegen direct_members.zig) and
// nothing more.

pub fn direct_data(state: *const State) ?[]const u8 {
    const internal = Own.ofState(state) orelse return null;
    return if (internal.has_data) internal.data.slice() else null;
}

pub fn direct_isComposing(state: *const State) bool {
    return if (Own.ofState(state)) |internal| internal.is_composing else false;
}

pub fn direct_inputType(state: *const State) []const u8 {
    return if (Own.ofState(state)) |internal| internal.input_type.slice() else "";
}

/// Getter for dataTransfer: the DataTransfer the event was initialized
/// with, kept alive by the event's traced edge.
pub fn get_dataTransfer(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const link = internal.data_transfer orelse return null;
    const realm = internal.data_transfer_realm orelse return null;
    if (!realm.hasEngine()) return null;
    if (!link.isLive()) return null;
    return link.instance;
}

/// Operation: getTargetRanges() - "returns the target ranges of the
/// InputEvent object": a new sequence of the StaticRanges it keeps.
pub fn call_getTargetRanges(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const realm = engine.currentRealm() orelse instance.ctx;
    const internal = getInternal(instance) orelse return (try engine.createSequenceOfPlatformObjects(realm, &.{})).take();
    var live: std.ArrayList(*runtime.Instance) = .empty;
    defer live.deinit(instance.ctx.allocator);
    for (internal.target_ranges.items) |*range| {
        if (!range.realm.hasEngine() or !range.link.isLive()) continue;
        try live.append(instance.ctx.allocator, range.link.instance);
    }
    return (try engine.createSequenceOfPlatformObjects(realm, live.items)).take();
}
