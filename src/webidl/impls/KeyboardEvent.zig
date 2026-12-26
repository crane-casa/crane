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
const dom = @import("dom");
const event_construction = dom.event_construction;
const KeyboardEvent = interfaces.KeyboardEvent;

pub const State = KeyboardEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// The event's modifier state and its getModifierState(), shared with
/// MouseEvent (dom.modifier_state, where the per-key browser majority is).
const modifier_state = dom.modifier_state;
const Modifier = modifier_state.Modifier;

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    key: dom.KeptText = .{},
    code: dom.KeptText = .{},
    location: u32 = 0,
    repeat: bool = false,
    is_composing: bool = false,
    char_code: u32 = 0,
    key_code: u32 = 0,
    /// The event's modifier state (dom.modifier_state).
    modifiers: modifier_state.Set = .{},

    /// runtime.VTable.ends_plainly: the texts are here unless they are longer than the name of any key.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "key", "code", "location", "repeat", "is_composing", "char_code", "key_code", "modifiers" });
        }
        return state._embedded.key.isInPlace() and state._embedded.code.isInPlace();
    }
};

const Own = runtime.OwnState(State, InternalState);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// Construction: the UIEvent part is made (the generated chain); KeyboardEvent's own state.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// Its texts, where they are longer than the object has room for; the UIEvent part's end follows.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.key.deinit(instance.ctx.allocator);
    internal.code.deinit(instance.ctx.allocator);
    Own.remove(instance);
}

/// Constructor: inner event creation steps, the UIEventInit members, then
/// EventModifierInit's and KeyboardEventInit's.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.KeyboardEventInit)) !void {
    const dict = event_construction.optionsOf(&eventInitDict);
    const modifier_init = &dict.base;
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(&modifier_init.base.base));
    var ui_init = event_construction.uiEventInitFrom(&modifier_init.base);
    // UI Events 7.1.1: "In most cases, the value is identical to keyCode". A script that presses a key gives the one or the other: what a page reads as `which`
    // is the keyCode in Chrome 160, whatever `which` was given, and in Firefox 162 and Safari 27.2 the `which`, whatever keyCode was. Whichever was given is
    // heard here ([ruling cmds1-40]).
    if (ui_init.which == 0) ui_init.which = dict.keyCode orelse 0;
    event_construction.initializeUIEvent(instance, ui_init);

    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const allocator = instance.ctx.allocator;
    if (dict.key) |key| try internal.key.set(allocator, key.asSlice());
    if (dict.code) |code| try internal.code.set(allocator, code.asSlice());
    internal.location = dict.location orelse 0;
    internal.repeat = dict.repeat orelse false;
    internal.is_composing = dict.isComposing orelse false;
    internal.char_code = dict.charCode orelse 0;
    internal.key_code = dict.keyCode orelse 0;
    internal.modifiers = modifier_state.fromInit(modifier_init);
}

/// `new KeyboardEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const dom.CallText) error{AskGeneric}!*runtime.Instance {
    return event_construction.startOfType(KeyboardEvent, realm, event_type);
}

fn hasModifier(state: *const State, modifier: Modifier) bool {
    return if (Own.ofState(state)) |internal| internal.modifiers.contains(modifier) else false;
}

// The attributes: what the event was initialized to, each a direct member (codegen direct_members.zig) and nothing more - the
// getter is the same read. charCode and keyCode are legacy, and were initialized too.

pub fn direct_key(state: *const State) []const u8 {
    return if (Own.ofState(state)) |internal| internal.key.slice() else "";
}

pub fn direct_code(state: *const State) []const u8 {
    return if (Own.ofState(state)) |internal| internal.code.slice() else "";
}

pub fn direct_location(state: *const State) u32 {
    return if (Own.ofState(state)) |internal| internal.location else 0;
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
    return if (Own.ofState(state)) |internal| internal.repeat else false;
}

pub fn direct_isComposing(state: *const State) bool {
    return if (Own.ofState(state)) |internal| internal.is_composing else false;
}

pub fn direct_charCode(state: *const State) u32 {
    return if (Own.ofState(state)) |internal| internal.char_code else 0;
}

pub fn direct_keyCode(state: *const State) u32 {
    return if (Own.ofState(state)) |internal| internal.key_code else 0;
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
    try internal.key.set(instance.ctx.allocator, if (keyArg.was_passed) keyArg.value.asSlice() else "");
    internal.location = locationArg.getOrDefault(0);
    var set: modifier_state.Set = .{};
    if (ctrlKey.getOrDefault(false)) set.insert(.Control);
    if (altKey.getOrDefault(false)) set.insert(.Alt);
    if (shiftKey.getOrDefault(false)) set.insert(.Shift);
    if (metaKey.getOrDefault(false)) set.insert(.Meta);
    internal.modifiers = set;
}
