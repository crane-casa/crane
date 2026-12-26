//! Implementation for MouseEvent interface
//!
//! Spec: https://w3c.github.io/uievents/#interface-mouseevent
//! MouseEvent inherits from UIEvent which inherits from Event

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const MouseEvent = interfaces.MouseEvent;
const event_construction = @import("dom").event_construction;
const event_dispatch = @import("dom").event_dispatch;
const pointer_point = @import("html").pointer_point;

pub const State = MouseEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// MouseEvent keeps little state of its own beyond the generated attributes:
/// the modifiers getModifierState() answers beyond the four attributes
/// (`extra`) and what offsetX is relative to, made only for an event that
/// has the one or is asked for the other, and its relatedTarget is
/// the event's (DOM 2.2 "relatedTarget"), which dispatch
/// retargets path item by path item, so the attribute reads the event's
/// dispatch state (dom.event_dispatch) and the event keeps what it holds.
/// The event keeps it alive with an edge from its wrapper - Blink:
/// MouseEvent::Trace visits related_target_; WebKit: MouseRelatedEvent's
/// RefPtr<EventTarget>. It was a bare pointer in the generated state once,
/// and a held `new MouseEvent(t, {relatedTarget})` read a freed or reissued
/// node once the target's tree was collected (lane ownerdoc,
/// crane/od-event-keeps-its-targets.html); then a copy of its own, with its
/// own edge, which dispatch never retargeted (lane events1).
pub const InternalState = struct {
    /// The modifier state EventModifierInit's modifier* members gave, beyond
    /// Control, Shift, Alt and Meta, which the generated attributes hold
    /// (dom.modifier_state, shared with KeyboardEvent).
    extra: modifier_state.Set = .{},
    /// The target that offsetX, offsetY, layerX and layerY are relative to (`relative`): an address and a generation to compare, never read.
    relative_to: ?struct { *const runtime.Instance, u64 } = null,

    /// runtime.VTable.ends_plainly: this block is all that `deinitOwn` frees,
    /// and few events have one.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(@TypeOf(state.own), &.{ "screenX", "screenY", "clientX", "clientY", "layerX", "layerY", "ctrlKey", "shiftKey", "altKey", "metaKey", "button", "buttons", "pageX", "pageY", "x", "y", "offsetX", "offsetY", "movementX", "movementY", "_internal" });
        return state.own._internal == null;
    }
};

const modifier_state = @import("dom").modifier_state;

/// Record the modifier state `set` gives beyond the four attributes - the
/// rest of an EventModifierInit - for getModifierState(). Kept only when it
/// holds something. Also PointerEvent's and WheelEvent's constructors' step
/// (dom.event_construction.setMouseModifierState): they fill MouseEvent's
/// attributes themselves.
fn setModifierState(instance: *runtime.Instance, set: modifier_state.Set) error{OutOfMemory}!void {
    var extra = set;
    inline for (.{ .Control, .Shift, .Alt, .Meta }) |held_by_attribute| extra.remove(held_by_attribute);
    if (extra.count() == 0) return;
    if (try ensureInternal(instance)) |internal| internal.extra = extra;
}

fn ensureInternal(instance: *runtime.Instance) error{OutOfMemory}!?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    if (state.own._internal) |internal| return internal;
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = .{};
    state.own._internal = internal;
    return internal;
}

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// What it keeps beside its attributes goes with the event.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.stateAs(State) orelse return;
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    runtime.arenaOf(instance).destroy(InternalState, internal);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md):
/// PointerEvent and WheelEvent set their relatedTarget through it.
pub fn installHooks() void {
    event_construction.installMouseEvent(.{ .set_related_target = &setRelatedTarget, .set_modifier_state = &setModifierState });
}

/// Initialize the event's relatedTarget to `target`, and keep it: the edge
/// from the event to it replaces the one to the target it had.
fn setRelatedTarget(instance: *runtime.Instance, target: ?*runtime.Instance) error{OutOfMemory}!void {
    const state = event_dispatch.of(instance) orelse return;
    state.setRelatedTarget(instance, target);
}

/// Borrowed constructor facts, also passed by DragEvent through the generated
/// chain: the type and a `*const MouseEventInit`, read where it is. UIEvent/Event
/// create their part before MouseEvent fills its own.
pub const construction_args = .{ "mouse_type", "mouse_init" };

/// What the JavaScript value undefined converts to: no member of the four
/// dictionaries.
const nothing_passed: dictionaries.MouseEventInit = .{ .base = .{ .base = .{ .base = .{} } } };

pub fn initOwn(
    instance: *runtime.Instance,
    allocator: std.mem.Allocator,
    comptime StateType: type,
    args: anytype,
) !void {
    _ = allocator;
    _ = StateType;
    if (@hasField(@TypeOf(args), "mouse_type")) {
        try initialize(instance, args.mouse_type, if (@hasField(@TypeOf(args), "mouse_init")) args.mouse_init else &nothing_passed);
    } else {
        // Its button is 0, until a dictionary says another. (PointerEvent makes its own State.)
        instance.getState(State).base.own.which = event_construction.whichOf(0);
    }
}

/// Constructor implementation
/// Spec: https://w3c.github.io/uievents/#dom-mouseevent-mouseevent
///
/// The MouseEvent(type, eventInitDict) constructor steps are:
/// 1. Set this's initialized flag.
/// 2. Initialize this with type, bubbles, and cancelable.
/// 3. Initialize mouse event properties from eventInitDict.
pub fn call_constructor(ctx: runtime.Context, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.MouseEventInit)) !*runtime.Instance {
    return MouseEvent.initWith(ctx.allocator, ctx, .{
        .mouse_type = @"type",
        .mouse_init = if (eventInitDict.was_passed) &eventInitDict.value else &nothing_passed,
    });
}

/// `new MouseEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const @import("dom").CallText) error{AskGeneric}!*runtime.Instance {
    return event_construction.startOfType(MouseEvent, realm, event_type);
}

/// DOM event constructor steps 1–2 and inner event creation step 4: fill
/// the inherited dictionary members once for MouseEvent and its descendants.
/// WebKit's DragEvent constructor likewise delegates its MouseEventInit to
/// MouseEvent. Event's generated teardown releases the type and relatedTarget.
fn initialize(instance: *runtime.Instance, event_type: runtime.DOMString, event_init: *const dictionaries.MouseEventInit) !void {
    const state = instance.getState(State);

    // The dictionaries it inherits from, each read where it is and none
    // copied (GitHub #947).
    const modifier_init = &event_init.base;
    const ui_init = &modifier_init.base;
    const base_init = &ui_init.base;

    // DOM "inner event creation steps" and the constructor's step 2 - Event's
    // part: its internal state, the initialized flag, the timeStamp,
    // EventInit's members and the type - through Event's own steps
    // (dom.event_construction), never its state's type.
    try event_construction.innerEventCreationSteps(instance, event_type, event_construction.eventInitFrom(base_init));

    // Initialize UIEvent attributes (in state.base.own): view, detail and the
    // legacy which.
    event_construction.initializeUIEvent(instance, event_construction.mouseUIEventInitFrom(ui_init, event_init.button orelse 0));

    // Initialize MouseEvent attributes (in state.own). MouseEventInit's
    // coordinates are longs (pointerevents.idl, which now defines MouseEvent).
    event_construction.setMouseCoordinates(&state.own, event_init);
    state.own.ctrlKey = modifier_init.ctrlKey orelse false;
    state.own.shiftKey = modifier_init.shiftKey orelse false;
    state.own.altKey = modifier_init.altKey orelse false;
    state.own.metaKey = modifier_init.metaKey orelse false;
    // The other modifier states getModifierState() is queried for (UI Events
    // 3.5.3 "Event Modifier Initializers", as dom.modifier_state reads them).
    try setModifierState(instance, modifier_state.fromInit(modifier_init));
    state.own.button = event_init.button orelse 0;
    state.own.buttons = event_init.buttons orelse 0;
    try setRelatedTarget(instance, event_init.relatedTarget orelse null);
}

/// CSSOM View 10, offsetX: "the x-coordinate of the position where the event occurred relative to the origin of the padding edge of
/// the target node", and pageX for an event with no target, or one whose target has no box. Asked of the box when it is first read,
/// and again only once the event has another target - at the next host that it is retargeted to, or when it is dispatched again: what a
/// listener moves, the event stays where it was. Blink does the same (MouseEvent::ComputeRelativePosition). A whole number of pixels,
/// as in Chrome, Firefox and Safari.
fn relative(instance: *runtime.Instance) *@FieldType(State, "own") {
    const own = &instance.getState(State).own;
    const target = (interfaces.Event.get_target(instance) catch null) orelse return own;
    const generation = runtime.SlabAllocator.generationOf(target);
    if (getInternal(instance)) |internal| if (internal.relative_to) |known| if (known[0] == target and known[1] == generation) return own;
    event_construction.relateMouseEventToPage(own);
    if (pointer_point.relativeTo(target, .{ .x = own.x, .y = own.y })) |at| {
        own.offsetX = @floor(at.offset.x + 0.5);
        own.offsetY = @floor(at.offset.y + 0.5);
        if (at.layer) |layer| own.layerX, own.layerY = layer.pixel();
    }
    // With no memory for it, it is asked again.
    if (ensureInternal(instance) catch null) |internal| internal.relative_to = .{ target, generation };
    return own;
}

pub fn get_offsetX(instance: *runtime.Instance) anyerror!f64 {
    return relative(instance).offsetX;
}

pub fn get_offsetY(instance: *runtime.Instance) anyerror!f64 {
    return relative(instance).offsetY;
}

/// Pointer Events 4 11.1.1, layerX: "the horizontal offset from the nearest ancestor element which is a stacking context, is positioned,
/// or paints in the positioned phase". (APPROXIMATION: a positioned one; `position: static` elements that make a stacking context - by
/// opacity, a transform, `will-change` - are passed over.)
pub fn get_layerX(instance: *runtime.Instance) anyerror!i32 {
    return relative(instance).layerX;
}

pub fn get_layerY(instance: *runtime.Instance) anyerror!i32 {
    return relative(instance).layerY;
}

/// relatedTarget: "return this's relatedTarget" - the event's (UI Events; DOM 2.2), retargeted while it is dispatched. A direct
/// member (codegen direct_members.zig) and nothing more.
pub fn direct_relatedTarget(state: *const State) ?*const runtime.Instance {
    return event_dispatch.relatedTargetOf(&state.base.base);
}

/// Operation: initMouseEvent
/// UI Events 6.1 (legacy event initializers): "Initializes attributes of a
/// MouseEvent object. This method has the same behavior as
/// UIEvent.initUIEvent()" - nothing while the event is being dispatched -
/// and sets screenX, screenY, clientX, clientY, the four modifier keys,
/// button and relatedTarget from its arguments (each defaulting to 0, false
/// or null). Blink's MouseEvent::initMouseEvent and Gecko's do the same; the
/// coordinates derived from clientX/Y follow them as the constructor's do.
pub fn call_initMouseEvent(instance: *runtime.Instance, typeArg: runtime.DOMString, bubblesArg: webidl.Opt(bool), cancelableArg: webidl.Opt(bool), viewArg: webidl.Opt(?*runtime.Instance), detailArg: webidl.Opt(i32), screenXArg: webidl.Opt(i32), screenYArg: webidl.Opt(i32), clientXArg: webidl.Opt(i32), clientYArg: webidl.Opt(i32), ctrlKeyArg: webidl.Opt(bool), altKeyArg: webidl.Opt(bool), shiftKeyArg: webidl.Opt(bool), metaKeyArg: webidl.Opt(bool), buttonArg: webidl.Opt(i16), relatedTargetArg: webidl.Opt(?*runtime.Instance)) anyerror!void {
    if (event_construction.dispatchFlag(instance)) return;
    try interfaces.UIEvent.call_initUIEvent(instance, typeArg, bubblesArg, cancelableArg, viewArg, detailArg);
    const state = instance.getState(State);
    state.own.screenX = screenXArg.getOrDefault(0);
    state.own.screenY = screenYArg.getOrDefault(0);
    event_construction.placeMouseEvent(&state.own, clientXArg.getOrDefault(0), clientYArg.getOrDefault(0), viewArg.getOrDefault(null));
    if (getInternal(instance)) |internal| internal.relative_to = null;
    state.own.ctrlKey = ctrlKeyArg.getOrDefault(false);
    state.own.altKey = altKeyArg.getOrDefault(false);
    state.own.shiftKey = shiftKeyArg.getOrDefault(false);
    state.own.metaKey = metaKeyArg.getOrDefault(false);
    state.own.button = buttonArg.getOrDefault(0);
    state.base.own.which = event_construction.whichOf(state.own.button);
    try setRelatedTarget(instance, relatedTargetArg.getOrDefault(null));
}

/// Operation: getModifierState(keyArg) - Pointer Events 4 11.1 (which now
/// defines MouseEvent): "Returns true if it is a modifier key and the
/// modifier is activated, false otherwise", keyArg a modifier key value as
/// for KeyboardEvent's getModifierState - the one query they share
/// (dom.modifier_state, with the per-key browser majority).
pub fn call_getModifierState(instance: *runtime.Instance, keyArg: runtime.DOMString) anyerror!bool {
    // The whole modifier state: the four attributes (initMouseEvent may have
    // set them since construction), and the rest from construction.
    var set: modifier_state.Set = if (getInternal(instance)) |internal| internal.extra else .{};
    const own = &instance.getState(State).own;
    if (own.ctrlKey) set.insert(.Control);
    if (own.shiftKey) set.insert(.Shift);
    if (own.altKey) set.insert(.Alt);
    if (own.metaKey) set.insert(.Meta);
    return modifier_state.query(set, keyArg.asSlice());
}
