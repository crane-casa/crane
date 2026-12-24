//! The named properties of a legacy platform object, answered from the object (lane bind621, GitHub #621).
//!
//! `el.dataset.id`, `el.attributes.title`: V8 hands a named interceptor the name, and the interface has a direct member
//! that answers for one (src/webidl/codegen/direct_members.zig): the direct member of its named getter - `getNamedItem`,
//! `namedItem`, a dataset's anonymous one. It is a function of the object and the text alone, as every direct member is, so
//! the interceptor asks it before it does anything else, and most reads need nothing else: no name copied out of V8, no
//! list of supported names made, no context, no DOM-algorithm bracket. A name the object has not is an answer as well -
//! V8 asks an object with [LegacyOverrideBuiltIns] for the name of every member it has.
//!
//! What WebIDL's named property visibility algorithm (3.9.7) asks beside "is it a supported name":
//!
//! - An own property of the object, or one of its prototype chain, hides the named one of an interface with no
//!   [LegacyOverrideBuiltIns]. V8 has looked for both before it asks such an interceptor (PropertyHandlerFlags::
//!   kNonMasking), so nothing is left to ask.
//! - An own property hides the named one of an interface with [LegacyOverrideBuiltIns] too, and V8 has not looked. With a
//!   named setter there is none: every String an object of the interface is given, by [[Set]] and by [[DefineOwnProperty]],
//!   is the setter's (3.9.2 step 1.2, 3.9.3 step 2.2.2). Without one - a form - script can have made one, and only by way of
//!   the interceptor, which V8 asks before every write and definition of a String: it notes that there was one (`noteWrite`),
//!   and from then on V8 is asked about a name the form has. A name it has not is answered as before: React keeps its own
//!   properties on every element it makes, a form's reads of them pass here, and V8 finds them itself after the no.
//! - A property of the prototype chain hides the named one of an interface with a named setter and no
//!   [LegacyOverrideBuiltIns] - a Storage - and V8 asks its interceptor before it looks there. Most reads of a Storage are of
//!   its own members, `length`, `getItem`: names it has not. Of one it has, `storage.token`, V8 is asked whether the object or
//!   its chain has it too.
//!
//! The browsers: Blink's named getters are its generated ones over the same two V8 modes (bind_gen/interface.py), each
//! read converting the name to an AtomicString and wrapping the result; WebKit's getOwnPropertySlot asks the collection,
//! and then the prototype chain (JSDOMAbstractOperations.h accessVisibleNamedProperty); Gecko's proxy handlers the same
//! (dom/bindings/Codegen.py CGProxyNamedGetter). None keeps the name's text between two reads: their property keys are the
//! atoms their DOM compares.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const protocol_agents = @import("protocol_agents.zig");
const string_caches = @import("string_caches.zig");
const binding_plumbing = @import("binding_plumbing.zig");
const direct_members = @import("direct_members.zig");
const world_members = @import("world_members.zig");

const checks = builtin.mode == .debug;

/// What a named read came to.
pub const Named = enum { answered, no_such_name, ask_generic };

/// What the object's own answer for a name is to [[GetOwnProperty]]: the whole of it, by what V8 asked before (the module's
/// comment); the whole of it unless an own property of script's has the name; or unless a property of its own or of its prototype
/// chain does.
pub const Whole = enum { always, unless_own, unless_there };

/// `overrides` is [LegacyOverrideBuiltIns], `masks` whether V8 asks the interceptor before the object's own properties,
/// `setter` whether the interface has a named setter.
pub fn answers(comptime overrides: bool, comptime masks: bool, comptime setter: bool) Whole {
    if (!masks) return .always;
    if (!overrides) return .unless_there;
    return if (setter) .always else .unless_own;
}

/// Script writes or defines a String property of the holder, an object whose answers are whole `unless_own`.
pub fn noteWrite(info: anytype) void {
    const holder = info.getHolder() orelse return;
    defer ffi.v8_Object_Dispose(holder);
    const written: *const runtime.Instance = @ptrCast(@alignCast(@import("platform_anchor.zig").instanceOf(holder) orelse return));
    if (written.vtable.counted != null) dom.node_base.ofState(written.state).child_facts.own_names = true;
}

/// Answer the named interceptor's read of `name` that `info` is, with `read`, `Definer`'s direct member of the operation that
/// is `Interface`'s named getter (direct_members.definerOf). Nothing is done when the generic steps are to run.
pub inline fn answer(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype, comptime whole: Whole, name: *const ffi.Name, info: *const ffi.PropertyCallbackInfo) Named {
    const isolate = layout.isolateOfProperty(info);
    const Value = @typeInfo(@typeInfo(@TypeOf(read)).@"fn".return_type.?).error_union.payload;
    // A text is every world's; a wrapper is one world's.
    const state = direct_members.holderState(Interface, holder, isolate, info, Value != ?[]const u8) catch |why| switch (why) {
        error.AskGeneric => return .ask_generic,
        // A kept object is the page's.
        error.Elsewhere => return if (comptime Value != ?[]const u8 and holder != .kept) world_members.named(Interface, Definer, read, whole, name, info) else .ask_generic,
    };
    const text = string_caches.propertyText(isolate, name) orelse return .ask_generic;
    const value = (@call(direct_members.page_call, read, .{ direct_members.stateOfDefiner(Definer, state), text }) catch return .ask_generic) orelse {
        protocol_agents.countReadPath(isolate, "direct_named_misses");
        return .no_such_name;
    };
    if (isHidden(whole, state, name, info)) return .no_such_name;
    if (!setValue(isolate, info, value)) return .ask_generic;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// Answer the named interceptor's query that `info` is - whether the object has a property `name`, for `in`, hasOwnProperty and
/// each name of an Object.keys - with the member that `answer` asks: a name is one of the object's supported ones when it has a
/// value. `attributes` are the property's (interface.zig `namedQuery`).
///
/// For an interface with [LegacyOverrideBuiltIns] alone, whose names nothing of the prototype chain hides (WebIDL 3.9.7, step 3).
/// Of any other's V8 can ask for the object's own property, and has not looked at the chain then.
pub inline fn answerQuery(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype, comptime whole: Whole, comptime attributes: i32, name: *const ffi.Name, info: *const ffi.PropertyCallbackInfo) Named {
    comptime std.debug.assert(whole != .unless_there);
    const isolate = layout.isolateOfProperty(info);
    // Every world's.
    const state = direct_members.holderState(Interface, holder, isolate, info, false) catch return .ask_generic;
    const text = string_caches.propertyText(isolate, name) orelse return .ask_generic;
    const value = @call(direct_members.page_call, read, .{ direct_members.stateOfDefiner(Definer, state), text }) catch return .ask_generic;
    if (value == null or isHidden(whole, state, name, info)) return .no_such_name;
    info.setReturnValueInt32(attributes);
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// Whether a property that V8 has not looked for hides the name `name`, which the object whose State is `state` has.
pub inline fn isHidden(comptime whole: Whole, state: anytype, name: *const ffi.Name, info: *const ffi.PropertyCallbackInfo) bool {
    return switch (whole) {
        .always => false,
        .unless_own => dom.node_base.ofState(state).child_facts.own_names and ffi.v8_PropertyCallbackInfo_HolderHasOwn(info, name),
        .unless_there => ffi.v8_PropertyCallbackInfo_HolderHasReal(info, name),
    };
}

/// Answer the named interceptor's write of `value` to `name` that `info` is - [[Set]] (WebIDL 3.9.2) step 1.2, of the object
/// itself: V8 asks no interceptor for a receiver that is another - with `set`, `Definer`'s direct member of the operation that
/// is `Interface`'s named setter. False with nothing done when the generic steps are to run: for a value that is no String, a
/// name the setter throws for, a change that somebody is told of.
///
/// It is a direct write (direct_members.zig): it queues no tree to tear down, and pays at its end what the agent's queue owes.
pub inline fn answerWrite(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime set: anytype, name: *const ffi.Name, value: *const ffi.Value, info: *const ffi.PropertyCallbackInfo) bool {
    const isolate = layout.isolateOfProperty(info);
    if (!dom.node_steps.directWritesNow()) return false;
    const teardown = direct_members.teardownQueue(isolate) orelse return false;
    // What is written is a text, every world's.
    const state = direct_members.holderState(Interface, holder, isolate, info, false) catch return false;
    const name_text = string_caches.propertyText(isolate, name) orelse return false;
    const value_text = string_caches.writtenText(isolate, value) orelse return false;
    // Each where the table has it: when the value took the name's place, the name is gone.
    if (name_text == value_text and layout.nameString(name) != layout.writtenObject(value).?) return false;
    const queued = if (comptime checks) teardown.queued_total else {};
    set(direct_members.stateOfDefiner(Definer, state), name_text, value_text) catch return false;
    if (comptime checks) invariant.assert(teardown.queued_total == queued, @src());
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    protocol_agents.countReadPath(isolate, "direct_writes");
    direct_members.leaveWriter(isolate, teardown);
    return true;
}

/// The property's value. False, and nothing set, for an object with no wrapper yet: the generic steps make it.
inline fn setValue(isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo, value: anytype) bool {
    switch (@TypeOf(value)) {
        []const u8 => {
            binding_plumbing.returnPropertyText(isolate, info, value);
            return true;
        },
        *const dom.NodeBase => return layout.returnPropertyWrapper(info, &value.wrapper),
        else => |T| @compileError("a named getter's direct member cannot return " ++ @typeName(T)),
    }
}

test "an object's answer is the whole answer unless script can have hidden the name where V8 has not looked" {
    const testing = std.testing;
    // An attribute map, a collection: V8 has looked everywhere.
    try testing.expectEqual(Whole.always, answers(false, false, false));
    // A dataset: V8 has looked nowhere, and every write is its setter's.
    try testing.expectEqual(Whole.always, answers(true, true, true));
    // A form: an own property of script's.
    try testing.expectEqual(Whole.unless_own, answers(true, true, false));
    // A Storage: a property of the prototype chain, which a masking interceptor is asked before.
    try testing.expectEqual(Whole.unless_there, answers(false, true, true));
}
