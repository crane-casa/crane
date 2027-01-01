//! The event constructing steps an Event subclass runs and no IDL member
//! reaches: DOM's "inner event creation steps" (the initialized flag,
//! timeStamp, bubbles, cancelable, composed), the dispatch flag the legacy
//! init*Event() methods consult, UIEventInit's members (view, detail, the
//! legacy which), which every UIEvent subclass's constructor sets, and
//! MouseEventInit's relatedTarget, which every MouseEvent subclass's
//! constructor sets and the MouseEvent keeps.
//!
//! Event, UIEvent and MouseEvent install their steps here once, at process
//! start (their installHooks), and the subclasses ask, never naming the
//! impls.
//!
//! Spec: https://dom.spec.whatwg.org/#inner-event-creation-steps
//!
//! lint-impls: hook for Event, UIEvent, MouseEvent

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const Hook = @import("hook.zig").Hook;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const event_listener_list = @import("event_listener_list.zig");
const event_dispatch = @import("event_dispatch.zig");
const performance_timeline = @import("performance_timeline.zig");
const CallText = @import("call_text.zig").CallText;
const Words = @import("call_text.zig").Words;

/// EventInit's members.
pub const EventInit = struct {
    bubbles: bool = false,
    cancelable: bool = false,
    composed: bool = false,
};

/// UIEventInit's own members.
pub const UIEventInit = struct {
    view: ?*runtime.Instance = null,
    detail: i32 = 0,
    which: u32 = 0,
};

/// An EventInit dictionary's members (any dictionary with EventInit's
/// optional bubbles, cancelable and composed), defaults applied.
pub fn eventInitFrom(dictionary: anytype) EventInit {
    return .{
        .bubbles = dictionary.bubbles orelse false,
        .cancelable = dictionary.cancelable orelse false,
        .composed = dictionary.composed orelse false,
    };
}

/// The options that an event's constructor was given (`argument`: the address of its `webidl.Opt` of a dictionary), read where
/// they stand: such a dictionary is some two hundred bytes, the ones it inherits from inside it, and a copy for each of those
/// was a seventh of what `el.click()` costs. Without options, the dictionary that none of its members was given. BORROWED from
/// the argument.
pub inline fn optionsOf(argument: anytype) *const @FieldType(@typeInfo(@TypeOf(argument)).pointer.child, "value") {
    return if (argument.was_passed) &argument.value else noOptions(@FieldType(@typeInfo(@TypeOf(argument)).pointer.child, "value"));
}

/// The dictionary of type `Init` that no member was given.
pub fn noOptions(comptime Init: type) *const Init {
    return &struct {
        const none: Init = withNoMember(Init);
    }.none;
}

fn withNoMember(comptime Init: type) Init {
    return if (comptime @hasField(Init, "base")) .{ .base = withNoMember(@FieldType(Init, "base")) } else .{};
}

/// A UIEventInit dictionary's own members (view, detail, which), defaults
/// applied.
pub fn uiEventInitFrom(dictionary: anytype) UIEventInit {
    return .{
        .view = dictionary.view,
        .detail = dictionary.detail orelse 0,
        .which = dictionary.which orelse 0,
    };
}

/// `uiEventInitFrom` for a MouseEvent whose `button` is `button`. The dictionary's own `which` says nothing of one, in no browser.
pub fn mouseUIEventInitFrom(dictionary: anytype, button: i16) UIEventInit {
    var init = uiEventInitFrom(dictionary);
    init.which = whichOf(button);
    return init;
}

/// `which` of a mouse's event (UI Events 7.1.1) is one more than its `button`. 1, 2 and 3 are the left, the middle and the
/// right button, and 0 is none: by it, and not by `button`, jQuery UI's mouse plugin and many a router know a click of the left one (GitHub #1673).
pub inline fn whichOf(button: i16) u32 {
    return @bitCast(@as(i32, button) + 1);
}

/// `which` of a mouse's event that no button made - a move, what comes under the mouse and leaves by it, a turn of the wheel - with `buttons` down: the first
/// of them in the order of their bits, the left one before all, and 0 with none.
///
/// Its `button` is 0, and by the letter of `whichOf` it would say that the left one is down, as Firefox 162 does. Chrome 160 and Safari 27.2 say 0: a page that
/// asks a move for the left button by `which === 1` is told the truth only so, and jQuery UI ends a drag at a move that says 0 ([ruling cmds1-39]).
pub fn whichOfDown(buttons: u16) u32 {
    return inline for (.{ 0, 2, 1, 3, 4 }, 0..) |button, bit| {
        if (buttons & (1 << bit) != 0) break whichOf(button);
    } else 0;
}

/// Set `event`'s `which`, that of an event just made.
pub fn setWhich(event: *runtime.Instance, which: u32) void {
    if (event.stateAs(interfaces.UIEvent.State)) |state| state.own.which = which;
}

/// The value an event keeps for its type attribute, given the string its
/// constructor or initEvent() received (BORROWED: the argument conversion
/// frees it when the call returns). A type the engine lists - every type a
/// specification names (dom.event_listener_list's table) - is kept as the
/// table's own string: no copy and no allocation, as a listener keeps a
/// listed type (dom.event_listener_list.EventType), and as Blink and WebKit
/// keep an event's type as an atom shared by every event of that type
/// (Event's type_ and m_type). Any other type is copied. OWNED either way:
/// `DOMString.deinit` frees the copy and leaves a listed type alone.
pub fn ownedType(allocator: std.mem.Allocator, event_type: runtime.DOMString) error{OutOfMemory}!runtime.DOMString {
    return ownedTypeOf(allocator, event_type, .of(event_type.asSlice()));
}

/// `ownedType` for a type looked up already, whose key is `key`.
fn ownedTypeOf(allocator: std.mem.Allocator, event_type: runtime.DOMString, key: event_listener_list.Key) error{OutOfMemory}!runtime.DOMString {
    if (key.static_bits == 0) return event_type.clone(allocator);
    // A listed type's EventType is its id: nothing is allocated.
    const listed = try event_listener_list.EventType.initKeyed(allocator, key);
    return runtime.DOMString.initInterned(listed.slice());
}

/// `ownedType`, with a type of at most `event_dispatch.inline_type_capacity`
/// bytes that is not a listed type kept in `storage` - the event's own
/// `EventState.type_storage` - instead of a copy of its own (node650, GitHub
/// #650): the value is an interned DOMString over `storage`, valid while the
/// event lives and until its type is set again, which writes `storage`
/// again - so the caller replaces the event's type attribute value with the
/// value this returns, and the old value is not read after. A type longer
/// than that is copied as `ownedType` copies it. OWNED as `ownedType`'s:
/// `DOMString.deinit` frees only a copy.
pub fn ownedTypeIn(allocator: std.mem.Allocator, event_type: runtime.DOMString, storage: *[event_dispatch.inline_type_capacity]u8) error{OutOfMemory}!runtime.DOMString {
    const bytes = event_type.asSlice();
    // Looked up once: each time was 65 instructions, of every event the
    // browser makes.
    const key: event_listener_list.Key = .of(bytes);
    if (bytes.len == 0 or bytes.len > storage.len or key.static_bits != 0) return ownedTypeOf(allocator, event_type, key);
    // `bytes` may be `storage` itself (initEvent(event.type)), and is no other part of it.
    if (@intFromPtr(bytes.ptr) != @intFromPtr(storage)) {
        // Nearly every type is a word or two: its bytes, and no loop over them.
        if (bytes.len <= Words.most) _ = Words.copy(storage, bytes.ptr, bytes.len) else @memcpy(storage[0..bytes.len], bytes);
    }
    return runtime.DOMString.initInterned(storage[0..bytes.len]);
}

/// Make the Event part's internal state of `event`, a new object of an
/// interface that inherits from Event, set its initialized flag and its
/// timeStamp - what Event's own constructor does.
///
/// https://dom.spec.whatwg.org/#concept-event-constructor: every Event
/// subclass constructor runs Event's constructing steps, which set the
/// initialized flag, and dispatchEvent's step 1 throws InvalidStateError
/// while it is unset. Nine subclass constructors once filled in the
/// inherited attributes by hand and never made Event's state, so those
/// events could be made but never dispatched; one shared step keeps them
/// alike (it was webidl.utils' initEventBase). Eight took their timeStamp from
/// the host's own clock, not from their global's time origin: a popstate's was
/// the milliseconds since the machine started. The state is kept in the
/// event's State (runtime.OwnState, node650), so only Event's impl makes it:
/// this hook.
pub fn initializeEventState(event: *runtime.Instance) !void {
    const steps = event_steps.get() orelse return error.NotSupported;
    return steps.initialize_state(event);
}

/// The Event part of `event`, just made in `realm` as an object of the interface whose State is `Made`, by a constructor that
/// was given `event_type` and perhaps `init` (engines/v8 direct_members.zig `tryConstruct`): "inner event creation steps" 2
/// to 4, and the type. Every other attribute is as the heap gave the State: false, null, 0. So is a new EventState but for
/// what is written here: a fifth of the 189 instructions of these steps wrote zeros over zeros.
/// `EventPart` is Event's own State, a level of `Made`; the type is no longer than an event has room for
/// (`event_dispatch.inline_type_capacity`), which the caller asked.
pub inline fn startPlainly(comptime EventPart: type, comptime Made: type, realm: runtime.Context, event: *runtime.Instance, event_type: *const CallText, init: ?EventInit) void {
    const state = start(EventPart, Made, realm, event);
    const internal = &state._embedded;
    const kept = internal.type_storage[0..event_type.len];
    // Nearly every type is a word or two.
    if (kept.len <= Words.most) event_type.words.write(kept.ptr, kept.len) else @memcpy(kept, event_type.bytes());
    state.own.type = runtime.DOMString.initInterned(kept);
    if (init) |given| {
        state.own.bubbles = given.bubbles;
        state.own.cancelable = given.cancelable;
        state.own.composed = given.composed;
    }
}

/// `startPlainly` but for the type and what an EventInit says, which are the caller's to write. The answer is the Event level.
pub inline fn start(comptime EventPart: type, comptime Made: type, realm: runtime.Context, event: *runtime.Instance) *EventPart {
    if (comptime !runtime.newIsZeroed(event_dispatch.EventState, &.{"type_storage"})) @compileError("a new EventState is not zeros any more: write what differs");
    const internal = runtime.OwnState(EventPart, event_dispatch.EventState).createFor(Made, event);
    if (comptime builtin.mode == .debug) invariant.assert(std.mem.allEqual(u8, std.mem.asBytes(internal), 0), @src());
    internal.initialized_flag = true;
    const state: *EventPart = @alignCast(@fieldParentPtr("_embedded", internal));
    // !canceled_flag
    state.own.returnValue = true;
    takeTimeStamp(state, internal, realm);
    return state;
}

/// A new event of `Interface`, which inherits from Event, for a constructor that was given `event_type` and nothing else: what
/// an impl's `direct_constructor` begins with, and ends with where each attribute the interface adds is 0, false, null or ""
/// before a dictionary says otherwise, as its State is made. A type longer than an event has room for is the generic
/// callback's.
pub inline fn startOfType(comptime Interface: type, realm: runtime.Context, event_type: *const CallText) error{AskGeneric}!*runtime.Instance {
    if (event_type.len > event_dispatch.inline_type_capacity) return error.AskGeneric;
    const event = Interface.init(realm.allocator, realm) catch return error.AskGeneric;
    startPlainly(RootOf(Interface.State), Interface.State, realm, event, event_type, null);
    return event;
}

/// The State at the root of `State`'s chain: Event's own.
fn RootOf(comptime State: type) type {
    const Base = @FieldType(State, "base");
    return if (Base == void) State else RootOf(Base);
}

/// DOM createEvent(), steps 5 to 9, for an interface that adds nothing whose value is not 0, false or null: `start`, with the
/// type "" and the initialized flag unset.
pub inline fn startUninitialized(comptime EventPart: type, comptime Made: type, realm: runtime.Context, event: *runtime.Instance) void {
    const state = start(EventPart, Made, realm, event);
    state._embedded.initialized_flag = false;
    state.own.type = runtime.DOMString.initInterned("");
}

/// "Initialize an event", with `event_type`, `bubbles` and `cancelable`, for the event whose Event level is `state`: one that has
/// no target, whose type is not a block of its own, given a type it has room for (`event_dispatch.inline_type_capacity`).
/// False, and nothing done, for any other. (The type is looked up in no table: a dispatch asks for its key.)
pub inline fn initializePlainly(state: anytype, event_type: *const CallText, bubbles: bool, cancelable: bool) bool {
    const internal: *event_dispatch.EventState = &state._embedded;
    if (event_type.len > event_dispatch.inline_type_capacity or state.own.type == .owned) return false;
    if (internal.target != null or internal.traced_target != null) return false;
    // Steps 1 to 3.
    internal.initialized_flag = true;
    internal.stop_propagation_flag = false;
    internal.stop_immediate_propagation_flag = false;
    internal.canceled_flag = false;
    internal.is_trusted = false;
    // Steps 5 to 7.
    const kept = internal.type_storage[0..event_type.len];
    if (kept.len <= Words.most) event_type.words.write(kept.ptr, kept.len) else @memcpy(kept, event_type.bytes());
    state.own.type = runtime.DOMString.initInterned(kept);
    state.own.bubbles = bubbles;
    state.own.cancelable = cancelable;
    return true;
}

/// "Inner event creation steps" 3, now: "Initialize event's timeStamp attribute to the relative high resolution coarse time
/// given time and event's relevant global object". `state` is the event's Event level, `internal` its EventState, `realm` its
/// own. The nanoseconds since that global's time origin are kept, and coarsened and told in milliseconds when the attribute
/// is read (Event.get_timeStamp): a third of what the step cost was arithmetic whose answer nobody asked for.
pub inline fn takeTimeStamp(state: anytype, internal: *event_dispatch.EventState, realm: runtime.Context) void {
    if (performance_timeline.momentNow(realm)) |moment| {
        state.own.timeStamp = @bitCast(moment.since_origin);
        internal.time_kept = if (moment.isolated) .nanoseconds_isolated else .nanoseconds;
    } else {
        state.own.timeStamp = 0;
        internal.time_kept = .milliseconds;
    }
}

/// `event`, just made in a realm with a Performance, was made at `moment`: one that waited to be sent, and is made for who
/// hears it then (dom.animations).
pub fn setTimeStamp(event: *runtime.Instance, moment: performance_timeline.Moment) void {
    const state = event.stateAs(interfaces.Event.State) orelse return;
    const internal = event_dispatch.ofState(state) orelse return;
    state.own.timeStamp = @bitCast(moment.since_origin);
    internal.time_kept = if (moment.isolated) .nanoseconds_isolated else .nanoseconds;
}

/// What the Event impl supplies.
pub const EventSteps = struct {
    /// DOM "inner event creation steps" for `event`, then "initialize
    /// event's type attribute to type". `event_type` is copied.
    inner_event_creation_steps: *const fn (event: *runtime.Instance, event_type: runtime.DOMString, init: EventInit) anyerror!void,
    /// Make `event`'s Event internal state, its initialized flag set and
    /// its timeStamp taken (`initializeEventState`).
    initialize_state: *const fn (event: *runtime.Instance) anyerror!void,
    /// `newEvent`.
    new_event: *const fn (realm: runtime.Context, event_type: []const u8, init: EventInit) error{OutOfMemory}!*runtime.Instance,
    /// Whether `event`'s dispatch flag is set.
    dispatch_flag: *const fn (event: *runtime.Instance) bool,
    /// Set the canceled flag directly (HTML "abort the ongoing navigation"
    /// step 6), independently of cancelable and the passive-listener flag.
    force_canceled_flag: *const fn (event: *runtime.Instance) void,
};

/// What the UIEvent impl supplies.
pub const UIEventSteps = struct {
    /// Initialize `event`'s view, detail and which from UIEventInit.
    initialize: *const fn (event: *runtime.Instance, init: UIEventInit) void,
};

/// What the MouseEvent impl supplies.
pub const MouseEventSteps = struct {
    /// Set `event`'s relatedTarget to `target` and keep it - an edge from the
    /// event's wrapper, which the MouseEvent's teardown ends.
    set_related_target: *const fn (event: *runtime.Instance, target: ?*runtime.Instance) error{OutOfMemory}!void,
    /// Record `event`'s modifier state (dom.modifier_state) beyond the four
    /// attributes, for getModifierState().
    set_modifier_state: *const fn (event: *runtime.Instance, set: @import("modifier_state.zig").Set) error{OutOfMemory}!void,
};

/// What the PointerEvent impl supplies.
pub const PointerEventSteps = struct {
    /// `newSyntheticPointerEvent`.
    new_synthetic: *const fn (realm: runtime.Context, event_type: []const u8, view: ?*runtime.Instance) error{OutOfMemory}!*runtime.Instance,
    /// `markMovement`.
    mark_movement: *const fn (event: *runtime.Instance) void,
};

/// Process-wide, written once at start-up (process_start.zig).
var event_steps: Hook(?EventSteps) = .init(null);
var ui_event_steps: Hook(?UIEventSteps) = .init(null);
// process-wide: an immutable function pointer installed once at process start, before Browsers start; each call acts only on the event it is given.
var mouse_event_steps: Hook(?MouseEventSteps) = .init(null);
// process-wide: an immutable function pointer installed once at process start, before Browsers start; each call acts only on the realm it is given.
var pointer_event_steps: Hook(?PointerEventSteps) = .init(null);

/// Called by Event's installHooks, once, at process start (process_start.zig).
pub fn installEvent(steps: EventSteps) void {
    event_steps.install(steps);
}

/// Called by UIEvent's installHooks, once, at process start (process_start.zig).
pub fn installUIEvent(steps: UIEventSteps) void {
    ui_event_steps.install(steps);
}

/// Called by MouseEvent's installHooks, once, at process start (process_start.zig).
pub fn installMouseEvent(steps: MouseEventSteps) void {
    mouse_event_steps.install(steps);
}

/// Called by PointerEvent's installHooks, once, at process start (process_start.zig).
pub fn installPointerEvent(steps: PointerEventSteps) void {
    pointer_event_steps.install(steps);
}

/// `event`, a new PointerEvent, tells of a movement of the user's: its list of coalesced events has one (Pointer Events 4, 9.1).
pub fn markMovement(event: *runtime.Instance) void {
    const steps = pointer_event_steps.get() orelse return;
    steps.mark_movement(event);
}

/// DOM "create an event" using Event in `realm`, with its type `event_type`, a string that is never freed, and `init`: what
/// `interfaces.Event.call_constructor` makes of the two, with no name looked up and no zeros written over zeros (`start`). A
/// listener can keep it; otherwise the caller ends it (`Instance.releaseIfUnwrapped`).
pub fn newEvent(realm: runtime.Context, event_type: []const u8, init: EventInit) error{ NotSupported, OutOfMemory }!*runtime.Instance {
    const steps = event_steps.get() orelse return error.NotSupported;
    return steps.new_event(realm, event_type, init);
}

/// HTML "fire a synthetic pointer event named e at target", steps 1 to 8, with the not trusted flag set and no modifier key: a
/// new PointerEvent of `realm` named `event_type`, a string that is never freed, which bubbles and is cancelable and composed,
/// with `view` for its view. A listener can keep it; otherwise the caller ends it (`Instance.releaseIfUnwrapped`).
pub fn newSyntheticPointerEvent(realm: runtime.Context, comptime event_type: []const u8, view: ?*runtime.Instance) error{ NotSupported, OutOfMemory }!*runtime.Instance {
    const steps = pointer_event_steps.get() orelse return error.NotSupported;
    return steps.new_synthetic(realm, event_type, view);
}

/// Set a MouseEvent's (or a subclass's) relatedTarget from its init
/// dictionary, kept by the event for as long as it lives.
pub fn setMouseRelatedTarget(event: *runtime.Instance, target: ?*runtime.Instance) error{ NotSupported, OutOfMemory }!void {
    const steps = mouse_event_steps.get() orelse return error.NotSupported;
    try steps.set_related_target(event, target);
}

/// Set a MouseEvent's (or a subclass's) modifier state from its init
/// dictionary (UI Events 3.5.3), for getModifierState(): what PointerEvent's
/// and WheelEvent's constructors, which fill MouseEvent's attributes
/// themselves, give MouseEvent for the rest of an EventModifierInit.
pub fn setMouseModifierState(event: *runtime.Instance, set: @import("modifier_state.zig").Set) error{ NotSupported, OutOfMemory }!void {
    const steps = mouse_event_steps.get() orelse return error.NotSupported;
    try steps.set_modifier_state(event, set);
}

/// The coordinates in `own`, the state of a MouseEvent or of one of its subclasses' MouseEvent part, from `init`, a MouseEventInit.
/// CSSOM View 10, pageX: "the sum of offset and the value of the event's clientX attribute", offset "the value of the scrollX
/// attribute of the event's associated Window object, if there is one": its view. offsetX is pageX until there is a target to be
/// relative to, and so is layerX, as in Chrome (MouseEvent's `relative`).
///
/// Pointer Events 4, 3.3.12.2: a PointerEvent has its coordinates with their fractions, but for a click, an auxclick and a contextmenu, and a MouseEvent, which have whole ones "using
/// Math.floor" (`in`).
pub fn setMouseCoordinates(own: anytype, init: anytype, in: enum { fractions, whole }) void {
    const client_x = coordinate(init.clientX, in == .whole);
    const client_y = coordinate(init.clientY, in == .whole);
    own.screenX = coordinate(init.screenX, in == .whole);
    own.screenY = coordinate(init.screenY, in == .whole);
    own.movementX = init.movementX orelse 0.0;
    own.movementY = init.movementY orelse 0.0;
    placeMouseEvent(own, client_x, client_y, init.base.base.view orelse null);
}

fn coordinate(given: ?f64, is_whole: bool) f64 {
    const value = given orelse return 0;
    return if (is_whole) @floor(value) else value;
}

/// The coordinates that follow from clientX and clientY.
pub fn placeMouseEvent(own: anytype, client_x: f64, client_y: f64, view: ?*runtime.Instance) void {
    own.clientX = client_x;
    own.clientY = client_y;
    own.x = client_x;
    own.y = client_y;
    const scrolled = scrollOf(view);
    own.pageX = own.x + scrolled[0];
    own.pageY = own.y + scrolled[1];
    relateMouseEventToPage(own);
}

/// `placeMouseEvent` at the origin of the viewport, for an event whose coordinates are all still 0, as its State is made: a
/// synthetic click's. Only on a page that is scrolled is there one to write.
pub inline fn placeMouseEventAtOrigin(own: anytype, view: ?*runtime.Instance) void {
    const scrolled = scrollOf(view);
    if (scrolled[0] == 0 and scrolled[1] == 0) return;
    own.pageX = scrolled[0];
    own.pageY = scrolled[1];
    relateMouseEventToPage(own);
}

/// How far the page that `view` shows is scrolled: nowhere without a Window.
fn scrollOf(view: ?*runtime.Instance) [2]f64 {
    const window = view orelse return .{ 0, 0 };
    if (window.stateAs(interfaces.Window.State) == null) return .{ 0, 0 };
    return @import("window_globals.zig").scrollPosition(window);
}

/// offsetX, offsetY, layerX and layerY for an event with no target that has a box.
pub fn relateMouseEventToPage(own: anytype) void {
    own.offsetX = own.pageX;
    own.offsetY = own.pageY;
    own.layerX = std.math.lossyCast(i32, own.pageX);
    own.layerY = std.math.lossyCast(i32, own.pageY);
}

/// DOM "inner event creation steps" for `event` - made by its interface's
/// init, which chains through Event's - then its type.
pub fn innerEventCreationSteps(event: *runtime.Instance, event_type: runtime.DOMString, init: EventInit) !void {
    const steps = event_steps.get() orelse return error.NotSupported;
    try steps.inner_event_creation_steps(event, event_type, init);
}

/// Whether `event`'s dispatch flag is set.
pub fn dispatchFlag(event: *runtime.Instance) bool {
    const steps = event_steps.get() orelse return false;
    return steps.dispatch_flag(event);
}

/// HTML's direct canceled-flag assignment; not DOM's guarded cancel steps.
pub fn forceCanceledFlag(event: *runtime.Instance) void {
    const steps = event_steps.get() orelse return;
    steps.force_canceled_flag(event);
}

/// Initialize `event`'s UIEventInit members.
pub fn initializeUIEvent(event: *runtime.Instance, init: UIEventInit) void {
    const steps = ui_event_steps.get() orelse return;
    steps.initialize(event, init);
}

test "an event keeps a listed type as the table's string and copies any other" {
    const allocator = std.testing.allocator;
    // The argument is the binding's: gone when the call returns.
    const given = try allocator.dupe(u8, "click");
    var listed = try ownedType(allocator, runtime.DOMString.initInterned(given));
    allocator.free(given);
    defer listed.deinit(allocator);
    try std.testing.expect(listed == .interned);
    try std.testing.expectEqualStrings("click", listed.asSlice());
    // A listed type allocates nothing: an allocator that cannot allocate serves it.
    var other = try ownedType(std.testing.failing_allocator, runtime.DOMString.initInterned("DOMContentLoaded"));
    defer other.deinit(std.testing.failing_allocator);
    try std.testing.expectEqualStrings("DOMContentLoaded", other.asSlice());

    // A type no specification names is the event's own copy.
    const custom_given = try allocator.dupe(u8, "ev1-custom-type");
    var custom = try ownedType(allocator, runtime.DOMString.initInterned(custom_given));
    allocator.free(custom_given);
    defer custom.deinit(allocator);
    try std.testing.expect(custom == .owned);
    try std.testing.expectEqualStrings("ev1-custom-type", custom.asSlice());
    try std.testing.expectError(error.OutOfMemory, ownedType(std.testing.failing_allocator, runtime.DOMString.initInterned("ev1-custom-type")));

    // Matching is exact: another case of a listed type is not that type.
    var upper = try ownedType(allocator, runtime.DOMString.initInterned("Click"));
    defer upper.deinit(allocator);
    try std.testing.expect(upper == .owned);
    // The empty string is the empty DOMString.
    var empty = try ownedType(allocator, runtime.DOMString.initEmpty());
    defer empty.deinit(allocator);
    try std.testing.expectEqualStrings("", empty.asSlice());
}

test "without installed steps, event construction reports NotSupported and does nothing else" {
    const event_override = event_steps.overrideForTest(null);
    defer event_override.restore();
    const ui_override = ui_event_steps.overrideForTest(null);
    defer ui_override.restore();
    // Never dereferenced: with no steps installed nothing reads it.
    var event: runtime.Instance = undefined;
    try std.testing.expectError(error.NotSupported, innerEventCreationSteps(&event, runtime.DOMString.initInterned("x"), .{}));
    try std.testing.expect(!dispatchFlag(&event));
    initializeUIEvent(&event, .{});
}
