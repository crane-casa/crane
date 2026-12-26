//! Implementation for PointerEvent interface
//!
//! Spec: https://w3c.github.io/pointerevents/#pointerevent-interface
//! PointerEvent inherits from MouseEvent which inherits from UIEvent which inherits from Event

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;
const PointerEvent = interfaces.PointerEvent;

pub const State = PointerEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
pub const InternalState = struct {
    /// runtime.VTable.ends_plainly: a pointerType of its own is what `deinit`
    /// frees; a click has the empty one, and nearly every other event a name
    /// that is nobody's to free (`keptType`).
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(@TypeOf(state.own), &.{ "pointerId", "width", "height", "pressure", "tangentialPressure", "tiltX", "tiltY", "twist", "altitudeAngle", "azimuthAngle", "pointerType", "isPrimary", "persistentDeviceId" });
        return state.own.pointerType != .owned;
    }
};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    // The event's own copy of pointerType (empty unless the init dictionary
    // gave one).
    instance.getState(State).own.pointerType.deinit(instance.ctx.allocator);
    // MouseEvent's teardown (the related target it keeps), then Event's.
    interfaces.MouseEvent.deinit(instance);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    event_construction.installPointerEvent(.{ .new_synthetic = &newSynthetic });
}

/// dom.event_construction.newSyntheticPointerEvent. The State comes from the
/// heap all zero, which is what a PointerEventInit with no member gives nearly
/// every attribute: the constructor's steps read each of them from a
/// dictionary that was made for the call, one instruction in seven of a click
/// that is heard (GitHub #947).
fn newSynthetic(realm: runtime.Context, event_type: []const u8, view: ?*runtime.Instance) error{OutOfMemory}!*runtime.Instance {
    const event = PointerEvent.init(realm.allocator, realm) catch return error.OutOfMemory;
    const state = event.getState(State);
    // DOM "inner event creation steps" 2 to 4, and the type.
    const base = event_construction.start(interfaces.Event.State, State, realm, event);
    base.own.type = runtime.DOMString.initInterned(event_type);
    base.own.bubbles = true;
    base.own.cancelable = true;
    base.own.composed = true;
    state.base.base.own.which = event_construction.whichOf(0);
    // UIEventInit's view; another realm's is kept as its WindowProxy.
    if (view) |window| if (window.ctx == realm) {
        state.base.base.own.view = window;
    } else event_construction.initializeUIEvent(event, .{ .view = window, .detail = 0, .which = event_construction.whichOf(0) });
    // MouseEventInit's coordinates, which are 0: where that is on the page.
    event_construction.placeMouseEventAtOrigin(&state.base.own, view);
    // PointerEventInit's members whose default is not 0, false or null.
    state.own.width = 1.0;
    state.own.height = 1.0;
    state.own.altitudeAngle = std.math.pi / 2.0;
    state.own.pointerType = runtime.DOMString.initInterned("");
    // Pointer Events 4, 3.3.12.1: of a click that no pointing device made, a script's
    // among them, "pointerId MUST be -1 and pointerType MUST be an empty string"
    // (Chrome 160 and Firefox 162; GitHub #998).
    state.own.pointerId = -1;
    return event;
}

/// What the JavaScript value undefined converts to: no member of the five dictionaries.
const nothing_passed: dictionaries.PointerEventInit = .{ .base = .{ .base = .{ .base = .{ .base = .{} } } } };

/// Constructor implementation
/// Spec: https://w3c.github.io/pointerevents/#dom-pointerevent-pointerevent
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PointerEventInit)) !void {
    const ctx = instance.ctx;
    // Its state: the UIEvent, MouseEvent and own attributes are set below
    const state = instance.getState(State);

    // The dictionaries are read where they are: each level of the five was a
    // copy of its own, and what was not passed another, 1,000 of the 2,000
    // instructions of a click's event (GitHub #947).
    const event_init: *const dictionaries.PointerEventInit = if (eventInitDict.was_passed) &eventInitDict.value else &nothing_passed;
    const mouse_init = &event_init.base;
    const modifier_init = &mouse_init.base;
    const ui_init = &modifier_init.base;

    // DOM "inner event creation steps" and the constructor's step 2 - Event's
    // part: its internal state, the initialized flag, the timeStamp,
    // EventInit's members and the type - through Event's own steps
    // (dom.event_construction), never its state's type.
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(&ui_init.base));

    // UIEventInit's members, through UIEvent's own steps
    // (dom.event_construction): it keeps another realm's view as its
    // WindowProxy, which a write into its state would not.
    event_construction.initializeUIEvent(instance, event_construction.mouseUIEventInitFrom(ui_init, mouse_init.button orelse 0));

    // Initialize MouseEvent attributes (in state.base.own)
    const mouse = &state.base.own;
    event_construction.setMouseCoordinates(mouse, mouse_init);
    mouse.ctrlKey = modifier_init.ctrlKey orelse false;
    mouse.shiftKey = modifier_init.shiftKey orelse false;
    mouse.altKey = modifier_init.altKey orelse false;
    mouse.metaKey = modifier_init.metaKey orelse false;
    mouse.button = mouse_init.button orelse 0;
    mouse.buttons = mouse_init.buttons orelse 0;
    // MouseEvent keeps it (dom.event_construction): an edge from this event. A
    // new event has none.
    if (mouse_init.relatedTarget) |target| try event_construction.setMouseRelatedTarget(instance, target);
    // The rest of the modifier state, for getModifierState() (UI Events
    // 3.5.3), kept by MouseEvent as its own constructor keeps it.
    const modifiers = @import("dom").modifier_state.fromInit(modifier_init);
    if (modifiers.count() != 0) try event_construction.setMouseModifierState(instance, modifiers);

    // Initialize PointerEvent-specific attributes (in state.own)
    state.own.pointerId = event_init.pointerId orelse 0;
    state.own.width = event_init.width orelse 1.0;
    state.own.height = event_init.height orelse 1.0;
    state.own.pressure = event_init.pressure orelse 0.0;
    state.own.tangentialPressure = event_init.tangentialPressure orelse 0.0;
    state.own.tiltX = event_init.tiltX orelse 0;
    state.own.tiltY = event_init.tiltY orelse 0;
    state.own.twist = event_init.twist orelse 0;
    state.own.altitudeAngle = event_init.altitudeAngle orelse (std.math.pi / 2.0);
    state.own.azimuthAngle = event_init.azimuthAngle orelse 0.0;
    state.own.pointerType = if (event_init.pointerType) |given| try keptType(ctx.allocator, given) else runtime.DOMString.initEmpty();
    state.own.isPrimary = event_init.isPrimary orelse false;
    state.own.persistentDeviceId = event_init.persistentDeviceId orelse 0;
}

/// `new PointerEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const @import("dom").CallText) error{AskGeneric}!*runtime.Instance {
    const event = try event_construction.startOfType(PointerEvent, realm, event_type);
    // What a PointerEventInit with no member gives that is not 0, false or null.
    const state = event.getState(State);
    state.base.base.own.which = event_construction.whichOf(0);
    state.own.width = 1.0;
    state.own.height = 1.0;
    state.own.altitudeAngle = std.math.pi / 2.0;
    state.own.pointerType = runtime.DOMString.initInterned("");
    return event;
}

/// What the event keeps of `given`, the dictionary's string, which is the binding's and freed when the constructor returns
/// (storing it made every read of pointerType a read of freed memory): one of the three names that Pointer Events has for a
/// kind of pointer (the PointerEvent interface, pointerType) by the name itself, and a copy of any other.
fn keptType(allocator: std.mem.Allocator, given: runtime.DOMString) !runtime.DOMString {
    for ([_][]const u8{ "mouse", "pen", "touch" }) |name| {
        if (std.mem.eql(u8, given.asSlice(), name)) return runtime.DOMString.initInterned(name);
    }
    return given.clone(allocator);
}

/// Getter for pointerType
pub fn get_pointerType(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const state = instance.getState(State);
    // A view of the event's own copy: the binding frees an owned DOMString
    // it is handed, and the event keeps this one.
    return runtime.DOMString.initInterned(state.own.pointerType.asSlice());
}

/// Operation: getCoalescedEvents
///
/// No pointer event list is kept yet (an untrusted event's is empty), so this
/// returns the empty sequence<PointerEvent>.
pub fn call_getCoalescedEvents(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return sequenceOfPointerEvents(instance, &.{});
}

/// Operation: getPredictedEvents
///
/// No pointer event list is kept yet (an untrusted event's is empty), so this
/// returns the empty sequence<PointerEvent>.
pub fn call_getPredictedEvents(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return sequenceOfPointerEvents(instance, &.{});
}

/// `events` converted to a JS value as a sequence<PointerEvent>: a new array
/// of the current realm - the operation's, where WebIDL converts its result.
/// OWNED: the binding takes it.
fn sequenceOfPointerEvents(instance: *runtime.Instance, events: []const *runtime.Instance) !runtime.JSValue {
    const sequence = try engine.createSequenceOfPlatformObjects(engine.currentRealm() orelse instance.ctx, events);
    return sequence.take();
}
