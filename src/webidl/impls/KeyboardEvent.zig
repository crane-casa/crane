//! Implementation for KeyboardEvent interface
//!
//! Spec: https://w3c.github.io/uievents/#interface-keyboardevent
//!
//! ```idl
//! [Exposed=Window]
//! interface KeyboardEvent : UIEvent {
//!   constructor(DOMString type, optional KeyboardEventInit eventInitDict = {});
//!   const unsigned long DOM_KEY_LOCATION_STANDARD = 0x00; ...
//!   readonly attribute DOMString key;
//!   readonly attribute DOMString code;
//!   readonly attribute unsigned long location;
//!   readonly attribute boolean ctrlKey, shiftKey, altKey, metaKey;
//!   readonly attribute boolean repeat;
//!   readonly attribute boolean isComposing;
//!   boolean getModifierState(DOMString keyArg);
//! };
//! dictionary KeyboardEventInit : EventModifierInit {
//!   DOMString key = ""; DOMString code = ""; unsigned long location = 0;
//!   boolean repeat = false; boolean isComposing = false;
//!   unsigned long charCode = 0; unsigned long keyCode = 0;  // legacy
//! };
//! ```

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;
const KeyboardEvent = interfaces.KeyboardEvent;

pub const State = KeyboardEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// The event's modifier state and its getModifierState(), shared with
/// MouseEvent (dom.modifier_state, where the per-key browser majority is).
const modifier_state = @import("dom").modifier_state;
const Modifier = modifier_state.Modifier;

pub const InternalState = struct {
    allocator: std.mem.Allocator,
    /// Owned.
    key: []u8 = &.{},
    /// Owned.
    code: []u8 = &.{},
    location: u32 = 0,
    repeat: bool = false,
    is_composing: bool = false,
    char_code: u32 = 0,
    key_code: u32 = 0,
    /// The event's modifier state (dom.modifier_state).
    modifiers: modifier_state.Set = .{},

    fn setKey(self: *InternalState, value: []const u8) !void {
        const copy = try self.allocator.dupe(u8, value);
        self.allocator.free(self.key);
        self.key = copy;
    }

    fn setCode(self: *InternalState, value: []const u8) !void {
        const copy = try self.allocator.dupe(u8, value);
        self.allocator.free(self.code);
        self.code = copy;
    }
};

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// Initialize instance: the UIEvent part, then KeyboardEvent's own state.
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try interfaces.UIEvent.initWithState(allocator, StateType, vtable, ctx);
    errdefer runtime.Instance.deinit(instance);
    const internal = try allocator.create(InternalState);
    internal.* = .{ .allocator = allocator };
    instance.getState(StateType).own._internal = internal;
    return instance;
}

/// Deinitialize instance: its own state, then the UIEvent part.
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        internal.allocator.free(internal.key);
        internal.allocator.free(internal.code);
        internal.allocator.destroy(internal);
        state.own._internal = null;
    }
    interfaces.UIEvent.deinit(instance);
}

/// Constructor: inner event creation steps, the UIEventInit members, then
/// EventModifierInit's and KeyboardEventInit's.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.KeyboardEventInit)) !void {
    const dict: dictionaries.KeyboardEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{ .base = .{ .base = .{} } } };
    const modifier_init = dict.base;
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(modifier_init.base.base));
    event_construction.initializeUIEvent(instance, event_construction.uiEventInitFrom(modifier_init.base));

    const internal = getInternal(instance) orelse return error.InvalidStateError;
    try internal.setKey(if (dict.key) |k| k.asSlice() else "");
    try internal.setCode(if (dict.code) |c| c.asSlice() else "");
    internal.location = dict.location orelse 0;
    internal.repeat = dict.repeat orelse false;
    internal.is_composing = dict.isComposing orelse false;
    internal.char_code = dict.charCode orelse 0;
    internal.key_code = dict.keyCode orelse 0;
    internal.modifiers = modifier_state.fromInit(modifier_init);
}

fn hasModifier(state: *const State, modifier: Modifier) bool {
    return if (state.own._internal) |internal| internal.modifiers.contains(modifier) else false;
}

// The attributes: what the event was initialized to, each a direct member (codegen direct_members.zig) and nothing more - the
// getter is the same read. charCode and keyCode are legacy, and were initialized too.

pub fn direct_key(state: *const State) []const u8 {
    return if (state.own._internal) |internal| internal.key else "";
}

pub fn direct_code(state: *const State) []const u8 {
    return if (state.own._internal) |internal| internal.code else "";
}

pub fn direct_location(state: *const State) u32 {
    return if (state.own._internal) |internal| internal.location else 0;
}

pub fn direct_ctrlKey(state: *const State) bool {
    return hasModifier(state, .Control);
}

pub fn direct_shiftKey(state: *const State) bool {
    return hasModifier(state, .Shift);
}

pub fn direct_altKey(state: *const State) bool {
    return hasModifier(state, .Alt);
}

pub fn direct_metaKey(state: *const State) bool {
    return hasModifier(state, .Meta);
}

pub fn direct_repeat(state: *const State) bool {
    return if (state.own._internal) |internal| internal.repeat else false;
}

pub fn direct_isComposing(state: *const State) bool {
    return if (state.own._internal) |internal| internal.is_composing else false;
}

pub fn direct_charCode(state: *const State) u32 {
    return if (state.own._internal) |internal| internal.char_code else 0;
}

pub fn direct_keyCode(state: *const State) u32 {
    return if (state.own._internal) |internal| internal.key_code else 0;
}

/// Operation: getModifierState
/// Spec: https://w3c.github.io/uievents/#dom-keyboardevent-getmodifierstate
///
/// "Returns true if it is a modifier key and the modifier is activated" -
/// keyArg is one of the modifier key values, compared case-sensitively.
pub fn call_getModifierState(instance: *runtime.Instance, keyArg: runtime.DOMString) anyerror!bool {
    const internal = getInternal(instance) orelse return false;
    return modifier_state.query(internal.modifiers, keyArg.asSlice());
}

/// Operation: initKeyboardEvent (legacy)
/// Spec: https://w3c.github.io/uievents/#dom-keyboardevent-initkeyboardevent
///
/// "If this's dispatch flag is set, return; initialize this with typeArg,
/// bubblesArg and cancelableArg; set view, key, location and the four
/// modifier attributes from the arguments."
pub fn call_initKeyboardEvent(instance: *runtime.Instance, typeArg: runtime.DOMString, bubblesArg: webidl.Opt(bool), cancelableArg: webidl.Opt(bool), viewArg: webidl.Opt(?*runtime.Instance), keyArg: webidl.Opt(runtime.DOMString), locationArg: webidl.Opt(u32), ctrlKey: webidl.Opt(bool), altKey: webidl.Opt(bool), shiftKey: webidl.Opt(bool), metaKey: webidl.Opt(bool)) anyerror!void {
    if (event_construction.dispatchFlag(instance)) return;
    try interfaces.UIEvent.call_initUIEvent(instance, typeArg, bubblesArg, cancelableArg, viewArg, webidl.Opt(i32).notPassed());
    const internal = getInternal(instance) orelse return;
    try internal.setKey(if (keyArg.was_passed) keyArg.value.asSlice() else "");
    internal.location = locationArg.getOrDefault(0);
    var set: modifier_state.Set = .{};
    if (ctrlKey.getOrDefault(false)) set.insert(.Control);
    if (altKey.getOrDefault(false)) set.insert(.Alt);
    if (shiftKey.getOrDefault(false)) set.insert(.Shift);
    if (metaKey.getOrDefault(false)) set.insert(.Meta);
    internal.modifiers = set;
}
