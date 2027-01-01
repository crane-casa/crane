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
const invariant = @import("invariant");
const webidl = @import("webidl");
const dom = @import("dom");
const event_construction = dom.event_construction;
const KeptInstance = dom.custom_elements.KeptInstance;
const PointerEvent = interfaces.PointerEvent;

pub const State = PointerEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// The lists of an event that has some (Pointer Events 4, 9): a script's, which were passed to its constructor, and those of a movement of the user's. No other event has this.
pub const InternalState = struct {
    /// "coalesced events list" and "predicted events list", each event kept by the edge in slot "<list>.<i>".
    lists: [2][]KeptInstance = .{ &.{}, &.{} },

    /// runtime.VTable.ends_plainly: a pointerType of its own is what `deinit`
    /// frees; a click has the empty one, and nearly every other event a name
    /// that is nobody's to free (`keptType`).
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(@TypeOf(state.own), &.{ "pointerId", "width", "height", "pressure", "tangentialPressure", "tiltX", "tiltY", "twist", "altitudeAngle", "azimuthAngle", "pointerType", "isPrimary", "persistentDeviceId", "_internal" });
        return state.own.pointerType != .owned and (state.own._internal == null or state.own._internal == movement);
    }
};

const List = enum(u1) { coalesced, predicted };

/// Of a movement of the user's whose list nobody has asked for: it is made when somebody does.
const unasked: InternalState = .{};
const movement: *InternalState = @constCast(&unasked);

fn slotOf(buffer: []u8, list: List, index: usize) engine.TracedSlot {
    return .{ .name = std.fmt.bufPrint(buffer, "{s}.{d}", .{ @tagName(list), index }) catch |err| invariant.unexpected(err, @src()) };
}

/// The event keeps `coalesced` and `predicted`, events of its realm's agent.
fn keepLists(instance: *runtime.Instance, coalesced: []const *runtime.Instance, predicted: []const *runtime.Instance) !void {
    const state = instance.getState(State);
    const allocator = instance.ctx.allocator;
    const internal = try allocator.create(InternalState);
    internal.* = .{};
    // (From here it is `deinit`'s to free.)
    state.own._internal = internal;
    for ([_]List{ .coalesced, .predicted }, [_][]const *runtime.Instance{ coalesced, predicted }) |list, events| {
        const kept = try allocator.alloc(KeptInstance, events.len);
        for (events, kept) |event, *k| k.* = .of(event);
        internal.lists[@backingInt(list)] = kept;
        for (events, 0..) |event, index| {
            var buffer: [40]u8 = undefined;
            try engine.traceChildChecked(instance, event, slotOf(&buffer, list, index));
        }
    }
}

fn forgetLists(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    if (internal == movement) return;
    for ([_]List{ .coalesced, .predicted }) |list| {
        const kept = internal.lists[@backingInt(list)];
        for (0..kept.len) |index| {
            var buffer: [40]u8 = undefined;
            engine.forgetTracedChild(instance, slotOf(&buffer, list, index));
        }
        instance.ctx.allocator.free(kept);
    }
    instance.ctx.allocator.destroy(internal);
}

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
    forgetLists(instance);
    // The event's own copy of pointerType (empty unless the init dictionary
    // gave one).
    instance.getState(State).own.pointerType.deinit(instance.ctx.allocator);
    // MouseEvent's teardown (the related target it keeps), then Event's.
    interfaces.MouseEvent.deinit(instance);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    event_construction.installPointerEvent(.{ .new_synthetic = &newSynthetic, .mark_movement = &markMovement });
}

fn markMovement(event: *runtime.Instance) void {
    event.getState(State).own._internal = movement;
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
    const is_activation = for ([_][]const u8{ "click", "auxclick", "contextmenu" }) |name| {
        if (std.mem.eql(u8, @"type".asSlice(), name)) break true;
    } else false;
    event_construction.setMouseCoordinates(mouse, mouse_init, if (is_activation) .whole else .fractions);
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
    // 3.1.5: of one pair alone the other is made; where there is something of both, each stays as it was said.
    const has_tilt = event_init.tiltX != null or event_init.tiltY != null;
    const has_angles = event_init.altitudeAngle != null or event_init.azimuthAngle != null;
    if (has_tilt and !has_angles) {
        state.own.altitudeAngle, state.own.azimuthAngle = dom.pointer_angles.toSpherical(@floatFromInt(state.own.tiltX), @floatFromInt(state.own.tiltY));
    } else if (has_angles and !has_tilt) {
        state.own.tiltX, state.own.tiltY = dom.pointer_angles.toTilt(state.own.altitudeAngle, state.own.azimuthAngle);
    }
    state.own.pointerType = if (event_init.pointerType) |given| try keptType(ctx.allocator, given) else runtime.DOMString.initEmpty();
    state.own.isPrimary = event_init.isPrimary orelse false;
    state.own.persistentDeviceId = event_init.persistentDeviceId orelse 0;
    // 9.1 and 9.2: "Untrusted events have their coalesced events list initialized to the value passed to the constructor."
    const coalesced = event_init.coalescedEvents orelse &.{};
    const predicted = event_init.predictedEvents orelse &.{};
    if (coalesced.len > 0 or predicted.len > 0) try keepLists(instance, coalesced, predicted);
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
/// 9.1: "For trusted pointermove and pointerrawupdate events, the list is a
/// sequence of all PointerEvents that were coalesced into this event [...] the
/// coalesced events lists for these events always contain at least one event".
/// Crane fires an event for each movement that it is told of, and puts none
/// together: that one is the list, and is made when somebody asks.
pub fn call_getCoalescedEvents(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const state = instance.getState(State);
    if (state.own._internal == movement) {
        const one = try copyOfMovement(instance);
        state.own._internal = null;
        keepLists(instance, &.{one}, &.{}) catch |err| {
            runtime.gc.releaseOwned(one);
            return err;
        };
    }
    return listOf(instance, .coalesced);
}

/// Operation: getPredictedEvents
///
/// 9.2: what the user agent predicts, which is nothing here: "The number of
/// events in the list [...] are determined by the user agent".
pub fn call_getPredictedEvents(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return listOf(instance, .predicted);
}

fn listOf(instance: *runtime.Instance, list: List) !runtime.JSValue {
    const state = instance.stateAs(State) orelse return sequenceOfPointerEvents(instance, &.{});
    const internal = state.own._internal orelse return sequenceOfPointerEvents(instance, &.{});
    var events: std.ArrayList(*runtime.Instance) = .empty;
    defer events.deinit(instance.ctx.allocator);
    for (internal.lists[@backingInt(list)]) |kept| if (kept.get()) |event| try events.append(instance.ctx.allocator, event);
    return sequenceOfPointerEvents(instance, events.items);
}

/// The one event of `parent`'s list (9.3): its movement, trusted whatever becomes of the parent, with the parent's pointer and target, which neither bubbles nor can be cancelled.
fn copyOfMovement(parent: *runtime.Instance) !*runtime.Instance {
    const from = parent.getState(State);
    const mouse = &from.base.own;
    const init_dict: dictionaries.PointerEventInit = .{
        .base = .{
            .base = .{
                .base = .{ .base = .{}, .view = from.base.base.own.view },
                .ctrlKey = mouse.ctrlKey,
                .shiftKey = mouse.shiftKey,
                .altKey = mouse.altKey,
                .metaKey = mouse.metaKey,
            },
            .screenX = mouse.screenX,
            .screenY = mouse.screenY,
            .clientX = mouse.clientX,
            .clientY = mouse.clientY,
            .button = mouse.button,
            .buttons = mouse.buttons,
            .movementX = mouse.movementX,
            .movementY = mouse.movementY,
        },
        .pointerId = from.own.pointerId,
        .width = from.own.width,
        .height = from.own.height,
        .pressure = from.own.pressure,
        .tangentialPressure = from.own.tangentialPressure,
        .tiltX = from.own.tiltX,
        .tiltY = from.own.tiltY,
        .twist = from.own.twist,
        .altitudeAngle = from.own.altitudeAngle,
        .azimuthAngle = from.own.azimuthAngle,
        .pointerType = from.own.pointerType,
        .isPrimary = from.own.isPrimary,
        .persistentDeviceId = from.own.persistentDeviceId,
    };
    const parent_event = &from.base.base.base.own;
    const event = try PointerEvent.call_constructor(parent.ctx, parent_event.type, webidl.Opt(dictionaries.PointerEventInit).passed(init_dict));
    errdefer runtime.gc.releaseOwned(event);
    const state = event.getState(State);
    // The place on the page is that of the moment: it may have been scrolled since.
    inline for (.{ "pageX", "pageY", "offsetX", "offsetY", "layerX", "layerY" }) |name| @field(state.base.own, name) = @field(mouse.*, name);
    state.base.base.base.own.timeStamp = parent_event.timeStamp;
    const kept = dom.event_dispatch.of(event) orelse return error.InvalidState;
    const parents = dom.event_dispatch.of(parent) orelse return error.InvalidState;
    kept.time_kept = parents.time_kept;
    kept.is_trusted = true;
    kept.setTarget(event, parents.target);
    return event;
}

/// `events` converted to a JS value as a sequence<PointerEvent>: a new array
/// of the current realm - the operation's, where WebIDL converts its result.
/// OWNED: the binding takes it.
fn sequenceOfPointerEvents(instance: *runtime.Instance, events: []const *runtime.Instance) !runtime.JSValue {
    const sequence = try engine.createSequenceOfPlatformObjects(engine.currentRealm() orelse instance.ctx, events);
    return sequence.take();
}
