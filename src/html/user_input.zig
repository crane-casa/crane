//! The events a user's pointer and keyboard produce (UI Events, Pointer
//! Events, Input Events), and the user agent's default actions for them:
//! HTML's activation notification, focusing, keyboard activation, text
//! editing of a focused text control, sequential focus navigation. Blink's
//! EventHandler, MouseEventManager and KeyboardEventManager are the shape.
//!
//! An input source is over an ELEMENT: the embedder (WebDriver's remote end,
//! CDP's Input domain, MCP's tools) says which one it moves a pointer onto -
//! what it was asked for, or what the renderer's hit test puts at a point
//! (pointer_point.elementAt) - and where the pointer is (`Pointer.place`),
//! which its events say. A key goes to the currently focused area.
//!
//! Stateless: the state of an input device (the element under a pointer, its
//! buttons, a keyboard's armed Space activation) is a `Pointer` or a
//! `Keyboard` the embedder owns and passes in. Every element it records is
//! held weakly (`Weak`): a listener can remove, move or collect it, and the
//! device must neither keep it alive nor dereference it once freed.
//!
//! Every event is made with its interface's constructor in the target's
//! realm, dispatched with dom.fire_event.dispatchTrusted (isTrusted true, so
//! a click runs activation behaviour through the normal dispatch), and freed
//! with releaseIfUnwrapped unless a listener kept it.
//!
//! The click count (`detail`) is the input device's: Pointer Events 4 11.1
//! "implementations MUST maintain the current click count", which the
//! device reports with each press (`Pointer.click_count`: CDP's clickCount,
//! Chrome's WebMouseEvent click_count) and which mousedown, mouseup, click
//! and auxclick carry; a click of count 2 is followed by dblclick (11.4.4).
//! A host that keeps no count leaves it 1.
//!
//! Stated deviations:
//!   * An email or number control is edited through its value, which its
//!     value sanitization algorithm then applies to: the text a user sees in
//!     a browser keeps what sanitization strips (visible value vs value).

const std = @import("std");
const infra = @import("infra");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const form_associated = @import("form_associated.zig");
const details = @import("details.zig");
const focus = @import("focus.zig");
const user_activation = @import("user_activation.zig");
const close_watchers = @import("close_watchers.zig");
const fullscreen = @import("fullscreen.zig");
const access_keys = @import("access_keys.zig");
pub const EditorCommand = @import("editor_command.zig").EditorCommand;
const pointer_capture = dom.pointer_capture;
const drag_and_drop = @import("drag_and_drop.zig");
const pointer_lock = @import("pointer_lock.zig");
const pointer_point = @import("pointer_point.zig");
const user_scroll = @import("user_scroll.zig");
const caret_view = @import("caret_view.zig");
const caret_sides = @import("caret_sides.zig");
const field_caret = @import("field_caret.zig");
const field_press = @import("field_press.zig");
const line_axes = @import("line_axes.zig");
const page_lines = @import("page_lines.zig");
const page_press = @import("page_press.zig");
const still_pointer = @import("still_pointer.zig");
const range_control = @import("forms/range_control.zig");
const size_corner = @import("size_corner.zig");
const number_arrows = @import("forms/number_arrows.zig");
const select_keys = @import("forms/select_keys.zig");
const select_picker = @import("forms/select_picker.zig");
const list_press = @import("forms/list_press.zig");
const date_parts = @import("forms/date_parts.zig");
const undo = @import("execcommand/undo.zig");
const touch_pan = @import("touch_pan.zig");

const Instance = runtime.Instance;
const log = std.log.scoped(.user_input);

// ============================================================================
// Weak element references and the documents they are in
// ============================================================================

/// A node held weakly: the address, and the slab generation it had.
pub const Weak = struct {
    node: *Instance,
    generation: u64,

    pub fn of(node: *Instance) Weak {
        return .{ .node = node, .generation = runtime.SlabAllocator.generationOf(node) };
    }

    /// The node, while the address still means it, and not once nothing holds its tree any more: a part of that may have been freed
    /// (dom.refcount.weakLinkLive).
    pub fn get(self: Weak) ?*Instance {
        return if (dom.refcount.weakLinkLive(self.node, self.generation)) self.node else null;
    }
};

fn isElement(node: *Instance) bool {
    return form_associated.isElement(node);
}

fn nodeDocument(node: *Instance) ?*Instance {
    const node_type = interfaces.Node.get_nodeType(node) catch return null;
    if (node_type == interfaces.Node.get_DOCUMENT_NODE()) return node;
    return interfaces.Node.get_ownerDocument(node) catch null;
}

/// HTML 8.1.7.3 for an input event the embedder hands the user agent (a
/// WebDriver action, CDP's Input domain): the user agent queues it as a task
/// of its own on the user interaction task source, owned by the target's
/// node document, and the task is timed as every task is - Long Animation
/// Frames' "record task start time" before it and "record task end time"
/// after it (dom.script_timing.beginDocumentTask). Null - nothing to end - for
/// no target, or one whose document is not fully active.
fn beginInputTask(target: ?*Instance) ?dom.script_timing.DocumentTask {
    const node = target orelse return null;
    const document = nodeDocument(node) orelse return null;
    if (!isFullyActive(document)) return null;
    return dom.script_timing.beginDocumentTask(document);
}

/// GitHub #560, [ruling net10-3]: the target's Window is handling user input
/// for the dispatch of a trusted user-input event and its default action -
/// pointerdown, pointerup, mousedown, mouseup, click, touchstart, touchend,
/// and an activation-triggering key's keydown, keypress and keyup - so the
/// loads its listeners start (and their microtasks) take the urgent
/// connection class (user_activation.HandlingUserInput). Gecko's set
/// (UserActivation::IsUserInteractionEvent; mousemove, wheel and touchmove
/// are not in it). CDP's Input domain, WebDriver's actions, MCP and the C
/// API all deliver input through here: to the page it is user input.
fn beginHandlingUserInput(target: ?*Instance) user_activation.HandlingUserInput {
    const node = target orelse return .{};
    return user_activation.beginHandlingUserInput(nodeDocument(node));
}

/// The element under `pointer`, read without `currentTarget`'s update of a
/// document the pointer left: the input task's target, whose own steps then
/// read it as before.
fn underPointer(pointer: *const Pointer) ?*Instance {
    return if (pointer.hit) |weak| weak.get() else null;
}

fn windowOf(document: *Instance) ?*Instance {
    return interfaces.Document.get_defaultView(document) catch null;
}

/// Whether `document` is fully active (HTML 7.3.3: the active document of
/// its navigable, its container document fully active too). False once it
/// was unloaded, destroyed, its frame removed or navigated away, or its
/// realm has ended - however long script keeps its nodes.
fn isFullyActive(document: *Instance) bool {
    return dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document));
}

fn isConnected(node: *Instance) bool {
    return interfaces.Node.get_isConnected(node) catch false;
}

/// `node`, while its node document is fully active; null once that document
/// has gone. What `Pointer.currentTarget` says of the element under a
/// pointer holds for everything else an input device remembers of a
/// document - a touch contact's elements, a pointer capture target, where a
/// tap left the legacy mouse: it is forgotten with the document, WITHOUT
/// events. An element of a document that is not fully active is still
/// connected (to that document), and may still be allocated after its realm
/// was collected, where an event must never be made. The engines drop this
/// state the same way:
/// - Blink: PointerEventManager::Clear (core/input/pointer_event_manager.cc)
///   empties the capture maps (pointer_capture_target_ and
///   pending_pointer_capture_target_) and the elements under the pointers,
///   and clears its touch event manager, mouse event manager and pointer
///   event factory, dispatching nothing;
/// - Gecko: dom/events/PointerEventHandler.cpp
///   DispatchGotOrLostPointerCaptureEvent fires neither capture event when
///   the target's document has no PresShell or it is being destroyed, and
///   the pending and set capture targets of a destroyed pres context are
///   cleared without events.
/// (Read at each repository's main branch, 2026-11-15. WebKit's
/// PointerCaptureController::processPendingPointerCapture has no such
/// check in the function itself; who calls its reset() was not read.)
/// tests/html/quick2_gone_document_test.zig.
fn inFullyActiveDocument(node: *Instance) ?*Instance {
    const document = nodeDocument(node) orelse return null;
    return if (isFullyActive(document)) node else null;
}

/// The node `weak` names, while it is allocated and its document has not
/// gone (`inFullyActiveDocument`).
fn liveTarget(weak: ?Weak) ?*Instance {
    const node = (weak orelse return null).get() orelse return null;
    return inFullyActiveDocument(node);
}

/// Whether an event of an input sequence may still go to `node` after a
/// listener ran: it is connected, and its document has not gone.
pub fn isReachable(node: *Instance) bool {
    return isConnected(node) and isInFullyActiveDocument(node);
}

/// Whether an event may still be made for `node`, wherever it is now: its document has not gone.
pub fn isInFullyActiveDocument(node: *Instance) bool {
    return inFullyActiveDocument(node) != null;
}

/// The node's parent in the flat tree, near enough: its parent, or a shadow
/// root's host.
fn parentOf(node: *Instance) ?*Instance {
    if (form_associated.parentOf(node)) |parent| {
        if (parent.stateAs(interfaces.ShadowRoot.State) != null) return interfaces.ShadowRoot.get_host(parent) catch null;
        return parent;
    }
    return null;
}

/// The body element of `document`, else its document element.
fn bodyOrDocumentElement(document: *Instance) ?*Instance {
    if (interfaces.Document.get_body(document) catch null) |body| return body;
    return interfaces.Document.get_documentElement(document) catch null;
}

// ============================================================================
// Event construction and dispatch
// ============================================================================

/// Modifier keys held while an event is dispatched.
pub const Modifiers = struct {
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    meta: bool = false,
};

/// Dispatch a trusted `event` at `target`; whether it was not cancelled. The
/// event is freed unless a listener kept it.
fn dispatch(target: *Instance, event: *Instance) bool {
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    return dom.fire_event.dispatchTrusted(target, event) catch true;
}

/// `dispatch` for the press of a button, its release, the click and the double click that those make: none of the user's comes to a disabled form control or option,
/// nor to anything above one from what stands in it.
///
/// HTML 4.10.19.5 has it of the click alone: "A form control that is disabled must prevent any click events that are queued on the user interaction task source from
/// being dispatched on the element". Chrome 160, Firefox 162 and Safari 27.3 have it of all four and end the event's path below the control, as whatwg/html#2368 and
/// #5886 propose and WPT asks (html/semantics/disabled-elements/event-propagate-disabled.tentative.html, 256 of 256 in each): a page that listens for mousedown on a
/// toolbar does nothing for a button of it that is disabled (GitHub #1721; docs/deviations.md). HTML 4.10.10 has the same words of a disabled option, which hears none
/// of the four in Chrome and in Safari; in Firefox it hears them all.
fn dispatchPress(target: *Instance, event: *Instance) bool {
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    if (endsPress(target)) return true;
    return dom.fire_event.dispatchTrustedUpTo(target, event, &endsPress) catch true;
}

fn endsPress(at: *Instance) bool {
    if (!isElement(at)) return false;
    return form_associated.isDisabledControl(at) or (at.stateAs(interfaces.HTMLOptionElement.State) != null and @import("forms/options.zig").isDisabled(at));
}

/// Whether `event_type` is one that `dispatchPress` sends.
fn isOfAPress(comptime event_type: []const u8) bool {
    return comptime for ([_][]const u8{ "mousedown", "mouseup", "click", "dblclick" }) |each| {
        if (std.mem.eql(u8, event_type, each)) break true;
    } else false;
}

/// Whether a listener may cancel the `event_type` event that `target` is about
/// to get. DOM 2.8 "Observing event listeners": "code dispatching an event is
/// able to observe the absence of non-passive listeners, and use that to clear
/// the cancelable property of the event being dispatched", which it says of the
/// events that hold up scrolling. As in Chrome 160 and Firefox 162; Safari 27.3
/// does it of `wheel` (WPT dom/events/non-cancelable-when-passive/).
fn mayBeCanceled(target: *Instance, comptime event_type: []const u8) bool {
    const holds_up = comptime for ([_][]const u8{ "touchstart", "touchmove", "wheel" }) |name| {
        if (std.mem.eql(u8, name, event_type)) break true;
    } else false;
    if (!holds_up) return true;
    const known = dom.event_listener_types.known;
    // A listener of `mousewheel` hears a wheel too (dom.event_dispatch.legacyEventType).
    return dom.event_path.mayBeCanceled(target, known(event_type)) or
        (comptime std.mem.eql(u8, event_type, "wheel")) and dom.event_path.mayBeCanceled(target, known("mousewheel"));
}

const Flags = struct { bubbles: bool, cancelable: bool, composed: bool };

fn flagsOf(comptime event_type: []const u8) Flags {
    // UI Events and Pointer Events tables: enter and leave neither bubble,
    // nor cancel, nor cross a shadow boundary; pointercancel and the capture
    // events bubble and cross it but cannot be canceled (Pointer Events
    // 3.1.3.1); the rest do all three.
    const is_boundary = comptime std.mem.endsWith(u8, event_type, "enter") or std.mem.endsWith(u8, event_type, "leave");
    const uncancelable = comptime std.mem.eql(u8, event_type, "pointercancel") or std.mem.eql(u8, event_type, "pointerrawupdate") or std.mem.eql(u8, event_type, "gotpointercapture") or std.mem.eql(u8, event_type, "lostpointercapture");
    return if (is_boundary)
        .{ .bubbles = false, .cancelable = false, .composed = false }
    else if (uncancelable)
        .{ .bubbles = true, .cancelable = false, .composed = true }
    else
        .{ .bubbles = true, .cancelable = true, .composed = true };
}

fn viewOf(target: *Instance) ?*Instance {
    const document = nodeDocument(target) orelse return null;
    return windowOf(document);
}

/// A MouseEvent's init for `target`, where `pointer` is: null for an event
/// of no pointer, whose coordinates are 0.
fn mouseInit(target: *Instance, flags: Flags, modifiers: Modifiers, button: i16, pointer: ?*const Pointer, detail: i32, related: ?*Instance) dictionaries.MouseEventInit {
    const at: Coordinates = if (pointer) |p| .of(p, target) else .{};
    return .{
        .base = .{
            .base = .{
                .base = .{ .bubbles = flags.bubbles, .cancelable = flags.cancelable, .composed = flags.composed },
                .view = viewOf(target),
                .detail = detail,
            },
            .ctrlKey = modifiers.ctrl,
            .shiftKey = modifiers.shift,
            .altKey = modifiers.alt,
            .metaKey = modifiers.meta,
        },
        .button = button,
        .buttons = if (pointer) |p| p.buttons else 0,
        .relatedTarget = related,
        .screenX = at.screen[0],
        .screenY = at.screen[1],
        .clientX = at.client[0],
        .clientY = at.client[1],
        .movementX = at.movement[0],
        .movementY = at.movement[1],
    };
}

/// What an event at a target says of where its pointer is. (A mouse event says the pixel: its constructor leaves the fraction out.)
pub const Coordinates = struct {
    client: [2]f64 = .{ 0, 0 },
    screen: [2]f64 = .{ 0, 0 },
    movement: [2]f64 = .{ 0, 0 },

    pub fn of(pointer: *const Pointer, target: *Instance) Coordinates {
        const point = pointer.point orelse return .{};
        const document = nodeDocument(target) orelse return .{};
        return .{
            .client = pointer_point.fromPage(document, point).pair(),
            .screen = point.plus(pointer_point.screenOrigin(document)).pair(),
            .movement = pointer.movement,
        };
    }
};

/// Whether `event_type` is a mouse event that no button makes: the mouse moves, or something else is under it.
fn isOfAMove(comptime event_type: []const u8) bool {
    return comptime for ([_][]const u8{ "mousemove", "mouseover", "mouseout", "mouseenter", "mouseleave" }) |each| {
        if (std.mem.eql(u8, event_type, each)) break true;
    } else false;
}

/// Fire a MouseEvent of `pointer` named `event_type` at `target`; whether it
/// was not cancelled.
pub fn fireMouseEvent(target: *Instance, comptime event_type: []const u8, modifiers: Modifiers, button: i16, pointer: *const Pointer, detail: i32, related: ?*Instance) bool {
    const init = mouseInit(target, flagsOf(event_type), modifiers, button, pointer, detail, related);
    const event = interfaces.MouseEvent.call_constructor(target.ctx, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.MouseEventInit).passed(init)) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        return true;
    };
    if (comptime isOfAMove(event_type)) dom.event_construction.setWhich(event, dom.event_construction.whichOfDown(pointer.buttons));
    return if (comptime isOfAPress(event_type)) dispatchPress(target, event) else dispatch(target, event);
}

/// Whether `event_type` is one of the three that Pointer Events 4, 3.3.12 adds to
/// Mouse Events' own: of a PointerEvent, but not of the pointer event stream.
fn isOfAnActivation(comptime event_type: []const u8) bool {
    return comptime std.mem.eql(u8, event_type, "click") or std.mem.eql(u8, event_type, "auxclick") or std.mem.eql(u8, event_type, "contextmenu");
}

/// Fire a PointerEvent named `event_type` at `target` for `pointer`; whether
/// it was not cancelled. Every pointer event but the capture events, click,
/// auxclick and contextmenu first runs "process pending pointer capture"
/// (Pointer Events 3.1.3).
fn firePointerEventOnly(target: *Instance, comptime event_type: []const u8, pointer: *const Pointer, modifiers: Modifiers, button: i16, detail: i32, related: ?*Instance) bool {
    var init: dictionaries.PointerEventInit = .{
        .base = mouseInit(target, flagsOf(event_type), modifiers, button, pointer, detail, related),
        .pointerId = pointer.pointer_id,
        .pointerType = runtime.DOMString.initInterned(pointer.pointer_type.name()),
    };
    // Pointer Events 4, 3.3.12.1: a click, an auxclick or a contextmenu has "the same" two
    // "as the PointerEvents that caused" it, and of all the rest "their default values",
    // isPrimary among them.
    if (comptime !isOfAnActivation(event_type)) {
        const tilt = pointer.tilt();
        init.width = pointer.width;
        init.height = pointer.height;
        // Pointer Events 3.1: "For hardware and platforms that do not
        // support pressure, the value MUST be 0.5 when in the active buttons
        // state and 0 otherwise." 0 otherwise too for those that do: what does
        // not press has no pressure, a pointerup's among it (Blink's
        // GetPointerEventPressure).
        init.pressure = if (pointer.buttons == 0) 0 else pointer.pressure orelse 0.5;
        init.tangentialPressure = pointer.tangential_pressure;
        init.tiltX = tilt.x;
        init.tiltY = tilt.y;
        init.twist = pointer.twist;
        init.altitudeAngle = tilt.altitude;
        init.azimuthAngle = tilt.azimuth;
        init.isPrimary = pointer.is_primary;
    }
    const event = interfaces.PointerEvent.call_constructor(target.ctx, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.PointerEventInit).passed(init)) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        return true;
    };
    if (comptime std.mem.eql(u8, event_type, "pointermove") or std.mem.eql(u8, event_type, "pointerrawupdate")) dom.event_construction.markMovement(event);
    if (comptime isOfAPress(event_type)) return dispatchPress(target, event);
    // Popover light dismiss is independent of preventDefault. Keep the
    // event alive through the activity: its target edge keeps target alive
    // when a dispatch listener removes it and collects wrappers.
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    const result = dom.fire_event.dispatchTrusted(target, event) catch true;
    // HTML 6.12.2 and 4.11.5, "run light dismiss activities", for a press of the first button,
    // a touch's and a pen's contact among them. HTML has them for every pointerdown and
    // pointerup, so the release of the button that asked for a menu takes away the popover
    // that its contextmenu listener has shown (whatwg/html#10905), as in Firefox 162. In
    // Chrome 160 a click alone dismisses anything, which whatwg/html#11536 proposes, and the
    // other buttons make none. docs/deviations.md.
    if (comptime std.mem.eql(u8, event_type, "pointerdown") or std.mem.eql(u8, event_type, "pointerup")) if (button == 0) {
        @import("popover.zig").lightDismiss(target, comptime std.mem.eql(u8, event_type, "pointerdown"));
        @import("dialog.zig").lightDismiss(target, pointer.point, comptime std.mem.eql(u8, event_type, "pointerdown"));
    };
    // The middle button opens the link that it is released over, unless a listener has
    // canceled its auxclick: in no step of HTML's, and in every browser (GitHub #1260).
    if (comptime std.mem.eql(u8, event_type, "auxclick")) if (button == 1 and result) followLinkOf(target, event);
    return result;
}

/// 3.3.5: pointerrawupdate for a change of `pointer` whose pointermove is about to go to `target`, "before the corresponding pointermove", in a secure context alone. Who hears the
/// pointermove after it: a listener of the first may have changed the pointer's capture, for which the second asks again ("fire a pointer event" twice). Null where nobody does any more.
///
/// For a page that listens to none nothing is made: "Adding listeners for the pointerrawupdate event might negatively impact the performance of the web page".
fn rawUpdate(target: *Instance, pointer: *Pointer, modifiers: Modifiers, button: i16) ?*Instance {
    if (!dom.event_path.mayHear(target, dom.event_listener_types.known("pointerrawupdate"))) return target;
    const window = windowOf(nodeDocument(target) orelse return target) orelse return target;
    const settings = dom.global_settings.of(window) orelse return target;
    if (!settings.is_secure_context(window)) return target;
    const there = Weak.of(target);
    _ = firePointerEventOnly(target, "pointerrawupdate", pointer, modifiers, button, 0, null);
    const live = there.get() orelse return pointer.currentTarget();
    if (pointer.locked() != null) return live;
    const hit = (if (pointer.pointer_type == .touch) liveTarget(pointer.touch_hit) else liveTarget(pointer.under)) orelse live;
    return pointerEventTarget(pointer, if (isConnected(hit)) hit else pointer.currentTarget() orelse return null, modifiers, true);
}

/// Follow the hyperlink that `target` is in, if it is in one, as `event` asks.
fn followLinkOf(target: *Instance, event: *Instance) void {
    var current: ?*Instance = target;
    while (current) |element| : (current = form_associated.flatParentOf(element)) {
        if (!isHyperlink(element)) continue;
        // A link that the user edits has none.
        const behavior = dom.activation.of(element) orelse continue;
        _ = behavior.run(element, event, target);
        return;
    }
}

/// Whether `hit` is a link or something in one.
fn isInLink(hit: *Instance) bool {
    var current: ?*Instance = hit;
    while (current) |element| : (current = form_associated.flatParentOf(element)) if (isHyperlink(element)) return true;
    return false;
}

/// Whether `element` is a link, as `:any-link` has it.
fn isHyperlink(element: *Instance) bool {
    return dom.element_data.isHyperlink(dom.element_data.of(element) orelse return false);
}

/// HTML "fire a synthetic pointer event named click" at `target`, with the
/// not trusted flag unset: what activating an element other than by
/// clicking it does (HTML 6.5, "the default action of the interaction event
/// must be to fire a synthetic pointer event named click"). A keyboard
/// click has pointerId -1 and an empty pointerType (Pointer Events).
pub fn fireSyntheticClick(target: *Instance, modifiers: Modifiers) void {
    const init: dictionaries.PointerEventInit = .{
        .base = mouseInit(target, .{ .bubbles = true, .cancelable = true, .composed = true }, modifiers, 0, null, 0, null),
        .pointerId = -1,
        .pointerType = runtime.DOMString.initInterned(""),
    };
    const event = interfaces.PointerEvent.call_constructor(target.ctx, runtime.DOMString.initInterned("click"), webidl.Opt(dictionaries.PointerEventInit).passed(init)) catch return;
    _ = dispatch(target, event);
}

/// What a click says that another, which it makes, says too: a label's, for its labeled
/// control's (HTML 4.10.4 leaves to the platform what a label does with a click). The
/// other is the user's where the first is, at its place and with its keys, and of its
/// pointer and count, as label-forwarded-click-pointer-properties.html asks: a page that
/// acts on trusted clicks alone, or asks where the click was, is not to lose the one on
/// the label's text. All three engines do so (Blink's Element::DispatchSimulatedClick with
/// its underlying event, Gecko's HTMLLabelElement::PostHandleEvent, WebKit's
/// simulateClick), but for a click with a modifier key, which Gecko does not hand on. A
/// script's MouseEvent has no pointer and counts nothing, as in Blink.
///
/// Taken as the first click's default action begins: no script has run then, and once one
/// has, a click() of a script's may have no event any more.
pub const HandedOnClick = struct {
    trusted: bool,
    detail: i32,
    modifiers: Modifiers,
    buttons: u16,
    screen: [2]f64,
    client: [2]f64,
    pointer_id: i32,
    /// OWNED.
    pointer_type: runtime.DOMString,
    is_primary: bool,
    allocator: std.mem.Allocator,

    /// Of `click`, a MouseEvent.
    pub fn of(click: *Instance) HandedOnClick {
        const MouseEvent = interfaces.MouseEvent;
        const PointerEvent = interfaces.PointerEvent;
        const allocator = click.ctx.allocator;
        const has_pointer = click.stateAs(PointerEvent.State) != null;
        return .{
            .trusted = interfaces.Event.get_isTrusted(click) catch false,
            .detail = if (has_pointer) interfaces.UIEvent.get_detail(click) catch 0 else 0,
            .modifiers = .{
                .ctrl = MouseEvent.get_ctrlKey(click) catch false,
                .shift = MouseEvent.get_shiftKey(click) catch false,
                .alt = MouseEvent.get_altKey(click) catch false,
                .meta = MouseEvent.get_metaKey(click) catch false,
            },
            .buttons = MouseEvent.get_buttons(click) catch 0,
            .screen = .{ MouseEvent.get_screenX(click) catch 0, MouseEvent.get_screenY(click) catch 0 },
            .client = .{ MouseEvent.get_clientX(click) catch 0, MouseEvent.get_clientY(click) catch 0 },
            // Pointer Events 4, 3.3.12.1: -1 and no type for what no pointer made.
            .pointer_id = if (has_pointer) PointerEvent.get_pointerId(click) catch -1 else -1,
            .pointer_type = copied: {
                if (!has_pointer) break :copied .initEmpty();
                var text = PointerEvent.get_pointerType(click) catch break :copied .initEmpty();
                defer text.deinit(allocator);
                break :copied text.clone(allocator) catch .initEmpty();
            },
            .is_primary = has_pointer and (PointerEvent.get_isPrimary(click) catch false),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *HandedOnClick) void {
        self.pointer_type.deinit(self.allocator);
    }

    /// Fire it at `target`, but not at a disabled control, nor at an element whose click
    /// is under way: click()'s steps 1 to 3 and 5, which the engines' own function for
    /// this has too.
    pub fn fireAt(self: *const HandedOnClick, target: *Instance) void {
        if (form_associated.isDisabledControl(target)) return;
        const before = dom.node_rare_data.access(target) orelse return;
        if (before.click_in_progress.*) return;
        before.click_in_progress.* = true;
        const held = Weak.of(target);
        defer if (held.get()) |still| if (dom.node_rare_data.access(still)) |after| {
            after.click_in_progress.* = false;
        };
        var init: dictionaries.PointerEventInit = .{
            .base = mouseInit(target, flagsOf("click"), self.modifiers, 0, null, self.detail, null),
            .pointerId = self.pointer_id,
            .pointerType = self.pointer_type,
            .isPrimary = self.is_primary,
        };
        init.base.buttons = self.buttons;
        init.base.screenX, init.base.screenY = self.screen;
        init.base.clientX, init.base.clientY = self.client;
        const event = interfaces.PointerEvent.call_constructor(target.ctx, runtime.DOMString.initInterned("click"), webidl.Opt(dictionaries.PointerEventInit).passed(init)) catch |err| {
            log.debug("click not fired: {}", .{err});
            return;
        };
        if (self.trusted) {
            _ = dispatch(target, event);
            return;
        }
        // A listener can keep the event; otherwise it is done after the dispatch.
        const generation = runtime.SlabAllocator.generationOf(event);
        defer event.releaseIfUnwrapped(generation);
        _ = interfaces.EventTarget.call_dispatchEvent(target, event) catch {};
    }
};

// ============================================================================
// Pointers
// ============================================================================

/// A touch point's change in one touch frame - one platform touch event,
/// all of a touch screen's contacts at once (Blink's WebTouchPoint states).
pub const TouchChange = enum { stationary, pressed, moved, released, cancelled };

/// A pointer's orientation, as its events report it.
pub const Tilt = struct { x: i32, y: i32, altitude: f64, azimuth: f64 };

const tiltToSpherical = dom.pointer_angles.toSpherical;
const sphericalToTilt = dom.pointer_angles.toTilt;

pub const PointerType = enum {
    mouse,
    pen,
    touch,

    fn name(self: PointerType) []const u8 {
        return @tagName(self);
    }
};

/// Where a pointer is, as the embedder reports it: an offset in CSS pixels
/// from the in-view centre of an element (a WebDriver element origin), or from
/// the origin of its document's viewport (`from_viewport`). Two positions
/// compare over the same origin alone where there is no renderer to say where
/// the origins are (the drag threshold, html/drag_and_drop.zig).
pub const Position = struct {
    origin: Weak,
    x: f64,
    y: f64,
    from_viewport: bool = false,

    /// The position in the page's viewport, or null when the origin has no box.
    pub fn point(self: Position) ?pointer_point.Point {
        const origin = self.origin.get() orelse return null;
        const from: pointer_point.Point = .{ .x = self.x, .y = self.y };
        if (self.from_viewport) return pointer_point.toPage(nodeDocument(origin) orelse return null, from);
        return (pointer_point.centreOf(origin) orelse return null).plus(from);
    }
};

/// A pointer's state, owned by the embedder: what is under it and which
/// buttons are down.
pub const Pointer = struct {
    pointer_id: i32 = 1,
    pointer_type: PointerType = .mouse,
    /// The element under the pointer, and the document it is over.
    hit: ?Weak = null,
    hit_document: ?Weak = null,
    /// What it is over in each page around that document, outermost first: the
    /// element of the frame that it is in.
    around: [frame_depth - 1]Weak = undefined,
    around_count: u8 = 0,
    /// The pressed buttons, as the `buttons` bitmask.
    buttons: u16 = 0,
    /// The current click count the device reports for its next press
    /// (Pointer Events 4 11.1: "the number of consecutive clicks of a
    /// pointing device button within a specific time" - the environment's
    /// to count: CDP's Input.dispatchMouseEvent clickCount, Chrome's
    /// WebMouseEvent click_count). The embedder sets it before
    /// `pointerDown`; 1 for a host that counts nothing. 0 is a press that is
    /// no click: mousedown and mouseup carry detail 0 and no click follows
    /// (Blink's MouseEventManager::DispatchMouseClickIfNeeded dispatches only
    /// while click_count_ > 0).
    click_count: u32 = 1,
    /// The count of the last press, which its mouseup and click carry: Blink
    /// sets the count at the press (EventHandler::HandleMousePressEvent
    /// SetClickCount) and the release reads it (third_party/blink/renderer/
    /// core/input/event_handler.cc, mouse_event_manager.cc DispatchMouseEvent:
    /// "click_count = click_count_" for mouseup, mousedown, click, auxclick).
    press_click_count: u32 = 1,
    /// Where each button went down: a click goes to the nearest common
    /// inclusive ancestor of that and where it came up.
    down_targets: [5]?Weak = @splat(null),
    /// The document that the first of them went down in, which has the pointer until the release (`inPressedPage`).
    pressed_page: ?Weak = null,
    /// A cancelled pointerdown suppresses the compatibility mouse events
    /// until the last button is released (Pointer Events 11).
    compatibility_suppressed: bool = false,
    /// The page has been told that the pointer left (`suppressPointerStream`) and not
    /// yet that it is there again; to its mouse events it is still over `hit`.
    stream_ended: bool = false,
    /// Pointer Events 3.1.2: whether this is the primary pointer of its
    /// type - a mouse always is; a touch contact or a pen is when no other
    /// of its type was in contact as it became active (`touchFrame`, the
    /// input layer for a pen).
    is_primary: bool = true,
    /// The contact's properties, as the input device reports them
    /// (WebDriver's pointer action properties, 15.5): Pointer Events 3.1's
    /// defaults for hardware that does not report one. A null pressure is
    /// "0.5 when in the active buttons state and 0 otherwise"; tilt and
    /// the spherical angles convert into each other (3.1.5) when only one
    /// pair is reported.
    width: f64 = 1,
    height: f64 = 1,
    pressure: ?f32 = null,
    tangential_pressure: f32 = 0,
    tilt_x: ?i32 = null,
    tilt_y: ?i32 = null,
    twist: i32 = 0,
    altitude_angle: ?f64 = null,
    azimuth_angle: ?f64 = null,
    /// A touch point (`touchFrame`): the element under it - a touch does not
    /// hover, so nothing fires until it is in contact - the element its
    /// contact started on, and its change in the touch frame being
    /// delivered.
    touch_hit: ?Weak = null,
    touch_start: ?Weak = null,
    touch_change: TouchChange = .stationary,
    in_contact: bool = false,
    /// The contact is no tap (Touch Events, "Interaction with Mouse Events
    /// and click"): it moved off the element it started on, a touch event of
    /// it was canceled, or another contact was down during it.
    not_a_tap: bool = false,
    /// Where this touch's last tap left the legacy mouse (Pointer Events
    /// 10.1): its next tap's mouse boundary events start there.
    legacy_mouse: ?Weak = null,
    /// What becomes of a touch's way (touch_pan.zig): a scroll, or the page's.
    pan: touch_pan.Pan = .{},
    /// The page canceled the touch event that told of this frame's change of it.
    touch_canceled: bool = false,
    /// What `Touch.identifier` says of a touch: the embedder's own number for it
    /// (CDP's touch point id), else its pointer id.
    touch_identifier: ?i32 = null,
    /// `Touch.rotationAngle` of a touch, in degrees.
    rotation_angle: f32 = 0,
    /// The slider that the primary button is down on, or this finger (forms/range_control.zig):
    /// the pointer's events are its own until the release, as Blink's slider
    /// thumb takes them (LocalFrame's SetPointerCapture).
    slider: ?range_control.Hold = null,
    /// ... or the arrow of a number field (forms/number_arrows.zig): the pointer's events go where they go.
    arrow: ?number_arrows.Hold = null,
    /// ... or the corner by which a box is made larger or smaller (size_corner.zig): so do they here.
    corner: ?size_corner.Hold = null,
    /// What the primary button went down on, while it is down: the text of a field or of the page, or a
    /// row of a list box. The selection follows the pointer, whose events go where they go.
    selecting: ?union(enum) { field: field_press.Hold, page: page_press.Hold, rows: list_press.Hold } = null,
    /// ... and the picker of the select that it went down on, which that press opened.
    opening: ?select_picker.OpeningPress = null,
    /// Where the embedder last put the pointer, and where the primary
    /// button went down (`Position`).
    position: ?Position = null,
    press_position: ?Position = null,
    /// `position` in the page's viewport, which its events say
    /// (`Coordinates`): null until the embedder has placed the pointer, and
    /// with no renderer.
    point: ?pointer_point.Point = null,
    /// Where the device is: `point`, but while the page has a pointer lock,
    /// whose events keep to where it began (`place`).
    device_point: ?pointer_point.Point = null,
    /// Where the device was before: what its next move goes on from.
    previous_point: ?pointer_point.Point = null,
    /// How far the move whose events are fired now was: 0 for every other
    /// event, as Pointer Lock 2 has it.
    movement: [2]f64 = .{ 0, 0 },
    /// It is where its embedder put it until it is `pointerGone`, which the
    /// embedder says: a page that moves under it hears of what comes there
    /// (still_pointer.zig).
    stays: bool = false,
    /// The list of such pointers that it is in, BORROWED.
    standing: ?*still_pointer.Standing = null,
    /// Which layouts and scroll positions `hit` was found in.
    found_in: u64 = 0,
    /// What lay over the element that a driver put it on (`hitTest`: "whatever lies over it"): while
    /// that is what is at the point, the pointer is over its element still (still_pointer.zig).
    lies_over: ?Weak = null,
    /// What it was last put on or found over, also while another element has its capture, which `hit` is then.
    under: ?Weak = null,
    /// Of a touch in contact: what it is over (3.1.3 "previousTarget").
    touch_over: ?Weak = null,
    /// Pointer Events 4, 3.1.3 "needsOverEvent": the element that it was over
    /// has left the page, and `hit` is what was around that.
    needs_over: bool = false,
    /// HTML 6.11.5: the node a primary press that was not canceled went down
    /// on - what a move past the drag threshold may begin to drag - and the
    /// drag-and-drop operation in progress, OWNED (html/drag_and_drop.zig).
    drag_press: ?Weak = null,
    drag: ?*drag_and_drop.DragOperation = null,
    /// A drag that this pointer begins is the embedder's client's to direct
    /// (drag_and_drop.direct; GitHub #720).
    hands_drags_over: bool = false,

    /// The pointer is at `position`: the events after this say so. The
    /// embedder says it before each of the pointer's moves, presses, releases
    /// and wheels, with or without a move of its own (Blink takes the last
    /// position from every event of the pointer).
    pub fn place(self: *Pointer, position: Position) void {
        self.position = position;
        const at = position.point();
        self.previous_point = self.device_point orelse at;
        self.device_point = at;
        // Pointer Lock 2: "When pointer lock is enabled clientX, clientY,
        // screenX, and screenY must hold constant values as if the pointer did
        // not move at all once pointer lock was entered."
        if (self.point == null or self.locked() == null) self.point = at;
    }

    /// The element that has the pointer lock in the tab this mouse is in
    /// (pointer_lock.zig), which every one of its events goes to.
    pub fn locked(self: *const Pointer) ?*Instance {
        if (self.pointer_type != .mouse) return null;
        const over = if (self.hit_document) |document| document.get() else null;
        const near = over orelse (if (self.position) |position| position.origin.get() else null) orelse return null;
        return pointer_lock.targetOf(near);
    }

    /// What the pointer's events go to now: the pointer lock's target, or the
    /// element under it.
    fn eventsGoTo(self: *Pointer) ?*Instance {
        return self.locked() orelse self.currentTarget();
    }

    /// Pointer Lock 2, movementX: "eNow.screenX - ePrevious.screenX". Across
    /// a frame's edge too, where Chrome starts again at 0: the sum of the
    /// movements is then where the pointer went, as the specification says.
    fn takeMovement(self: *Pointer) void {
        const now = self.device_point orelse return;
        const before = (self.previous_point orelse now).pixel();
        self.previous_point = now;
        for (&self.movement, now.pixel(), before) |*out, to, from| out.* = @floatFromInt(@as(i64, to) - from);
    }

    /// The orientation the events report: the reported pair, and the other
    /// pair converted from it (Pointer Events 3.1.5); with neither, the
    /// defaults (tilt 0, altitude pi/2, azimuth 0).
    pub fn tilt(self: *const Pointer) Tilt {
        if (self.tilt_x != null or self.tilt_y != null) {
            const x = self.tilt_x orelse 0;
            const y = self.tilt_y orelse 0;
            const spherical = tiltToSpherical(@floatFromInt(x), @floatFromInt(y));
            return .{ .x = x, .y = y, .altitude = self.altitude_angle orelse spherical[0], .azimuth = self.azimuth_angle orelse spherical[1] };
        }
        if (self.altitude_angle != null or self.azimuth_angle != null) {
            const altitude = self.altitude_angle orelse std.math.pi / 2.0;
            const azimuth = self.azimuth_angle orelse 0;
            const t = sphericalToTilt(altitude, azimuth);
            return .{ .x = t[0], .y = t[1], .altitude = altitude, .azimuth = azimuth };
        }
        return .{ .x = 0, .y = 0, .altitude = std.math.pi / 2.0, .azimuth = 0 };
    }

    /// The element under the pointer now. A listener may have moved or
    /// removed it: then the pointer is over whatever is left of the document
    /// it was over - its body, as a hit test at the same point would find
    /// with the element gone.
    ///
    /// A pointer is over nothing of a document that is no longer fully
    /// active - its frame was removed or navigated away, or it was unloaded:
    /// what the pointer designated there is forgotten WITHOUT events, and
    /// the next move enters its target from nowhere. No specification text
    /// covers a document that has gone (Pointer Events 4 section 11.3 only
    /// has "if the target is removed from the DOM during the mouse events
    /// sequence, the remaining events of the sequence MUST NOT be fired on
    /// that element"; its "active document" of a pointer is a glossary
    /// term), so this is golden rule 2, and the three engines agree - the
    /// element under the mouse is a frame's state, dropped without events
    /// when the frame's document goes:
    /// - Blink: third_party/blink/renderer/core/input/event_handler.cc
    ///   EventHandler::Clear calls mouse_event_manager_->Clear()
    ///   (mouse_event_manager.cc: element_under_mouse_ = nullptr,
    ///   mouse_press_node_ = nullptr, no event), from
    ///   core/frame/local_frame.cc LocalFrame::DidAttachDocument - each time
    ///   the frame gets a new document;
    /// - WebKit: Source/WebCore/page/EventHandler.cpp EventHandler::clear
    ///   (clearElementUnderMouse(); m_lastElementUnderMouse = nullptr), from
    ///   Source/WebCore/loader/FrameLoader.cpp FrameLoader::clear - the old
    ///   document's end when a new one is committed;
    /// - Gecko: layout/base/PresShell.cpp PresShell::Destroy calls
    ///   dom/events/EventStateManager.cpp
    ///   EventStateManager::NotifyDestroyPresContext (ResetHoverState();
    ///   mMouseEnterLeaveHelper = nullptr; mPointersEnterLeaveHelper.Clear()),
    ///   which dispatches nothing.
    /// (Read at each repository's main branch, 2026-11-14.)
    /// Before lane tl1 the boundary events were fired at the old element,
    /// its body and its html element for as long as the old tree was
    /// allocated - which is until its realm's end, a task the collector
    /// queues (the weak references here are an address and a generation).
    /// Between the collection and that task the events were made in a realm
    /// with no engine behind it: nothing could free them - 12 leaked
    /// allocations at a WPT runner child's exit - and their timestamp step
    /// read the old Window's Performance object, which the collector had
    /// freed - a segmentation fault (replace-before-load/
    /// location-setter-user-click.html, whose every click navigates the
    /// frame its button is in: 39 leaking and 3 crashed of 96 bug-finding
    /// runner processes on main 9a0207b5b4;
    /// tests/html/tl1_pointer_after_realm_collected_test.zig,
    /// tl1_pointer_leaves_dead_document_test.zig).
    /// dom.document_activity reads a document of a realm with no engine as
    /// gone, so nothing of that realm is read here.
    pub fn currentTarget(self: *Pointer) ?*Instance {
        const document = if (self.hit_document) |d| d.get() else null;
        if (document) |d| if (!isFullyActive(d)) {
            // HTML 4.16.3 :hover: a document the pointer left designates
            // nothing (as pointerMove says of a document it moves out of).
            dom.pointer_states.set(d, .hovered, null);
            self.hit = null;
            self.hit_document = null;
            return null;
        };
        if (self.hit) |weak| {
            if (weak.get()) |element| {
                if (isConnected(element) and document != null and nodeDocument(element) == document.?) return element;
            }
        }
        const d = document orelse return null;
        const fallback = bodyOrDocumentElement(d) orelse return null;
        self.hit = Weak.of(fallback);
        return fallback;
    }

    /// The pointer is over `target`, and nobody is told (`moveOver` tells the
    /// pages).
    pub fn placeOver(self: *Pointer, target: *Instance) void {
        var buffer: [frame_depth]*Instance = undefined;
        self.setOver(elementsAround(target, &buffer));
    }

    /// Whether `document` is a page that it is over: the innermost one, or one around that.
    pub fn isOverPage(self: *const Pointer, document: *Instance) bool {
        if (self.hit_document) |weak| if (weak.get() == document) return true;
        for (self.around[0..self.around_count]) |weak| if (nodeDocument(weak.get() orelse continue) == document) return true;
        return false;
    }

    /// `from` leaves its page, and `to` was around it.
    pub fn loses(self: *Pointer, from: *Instance, to: *Instance) void {
        const frame = for (self.around[0..self.around_count], 0..) |weak, i| {
            if (weak.get() == from) break i;
        } else null;
        if (frame) |i| {
            // It is in that frame, which goes with every page there.
            self.around_count = @intCast(i);
            self.hit_document = Weak.of(nodeDocument(to) orelse return);
        } else if ((self.hit orelse return).get() != from) return;
        self.hit = Weak.of(to);
        self.needs_over = true;
    }

    fn setOver(self: *Pointer, elements: []const *Instance) void {
        const target = elements[elements.len - 1];
        self.hit = Weak.of(target);
        self.hit_document = if (nodeDocument(target)) |document| Weak.of(document) else null;
        for (elements[0 .. elements.len - 1], self.around[0 .. elements.len - 1]) |element, *kept| kept.* = .of(element);
        self.around_count = @intCast(elements.len - 1);
    }

    /// What the pointer is over, outermost first, as far as it still is: a page
    /// that is gone from its frame, with every one in it, has the pointer no
    /// more; the element that is gone from its page is its body (`currentTarget`).
    fn elementsOver(self: *Pointer, buffer: *[frame_depth]*Instance) []*Instance {
        var count: usize = 0;
        for (self.around[0..self.around_count]) |weak| {
            const frame = weak.get() orelse return buffer[0..count];
            const document = nodeDocument(frame) orelse return buffer[0..count];
            if (!isFullyActive(document)) return buffer[0..count];
            if (!isConnected(frame)) {
                buffer[count] = bodyOrDocumentElement(document) orelse return buffer[0..count];
                return buffer[0 .. count + 1];
            }
            buffer[count] = frame;
            count += 1;
        }
        if (self.currentTarget()) |target| {
            buffer[count] = target;
            count += 1;
        }
        return buffer[0..count];
    }
};

// ============================================================================
// Hit testing without layout
// ============================================================================

/// The element that a pointer put on `element` is over, at its in-view
/// centre point offset by (`x`, `y`) CSS pixels: what `element` has there
/// (`insideAt`), or `element` itself, whatever lies over it. A frame's page has
/// something at every point; and for an image with an image map the point is
/// inside the image's box, and the first area of the map whose shape contains
/// it is what the pointer is over (HTML 4.8.14 "image maps" processing model).
///
/// Stated deviation, for the box's size without layout: the image's
/// declared size (getBoundingClientRect, which reads the inline style), else
/// its width and height attributes, else the extent of its map's areas.
pub fn hitTest(element: *Instance, x: f64, y: f64) *Instance {
    // A navigable container's in-view centre is in its content navigable's
    // viewport, so the hit test goes on in that navigable's active document
    // - where the renderer says what is at the point (GitHub #525), and with
    // no layout the element at any point is its root element
    // (the user's ruling of 2026-10-27 for the no-layout hit test; WebDriver
    // actions' viewport origin, src/webdriver/input.zig moveTarget). Browsers
    // deliver a click on an iframe inside the frame, which gets the user
    // activation: fullscreen/api/element-ready-check-allowed-cross-origin.
    // sub.html (wpt.fyi 2358bd4835: Chrome 157 and Safari 27.2 pass - the
    // cross-origin frame enters fullscreen; Firefox 160 does not).
    if (form_associated.isElementNamed(element, "iframe") or form_associated.isElementNamed(element, "frame") or form_associated.isElementNamed(element, "object")) {
        if (focus.contentDocumentOf(element)) |document| {
            if (pointer_point.centreOf(element)) |centre| {
                const at = pointer_point.fromPage(document, centre.plus(.{ .x = x, .y = y }));
                if (pointer_point.elementAt(document, at)) |inner| return inner;
            }
            if (interfaces.Document.get_documentElement(document) catch null) |root| return root;
        }
        return element;
    }
    if (!form_associated.isElementNamed(element, "img")) return insideAt(element, x, y) orelse element;
    const map = imageMapOf(element) orelse return element;
    // The shapes are of an image that is shown, not of its text (HTML 4.8.14.3 "Image maps", the processing model; so it is in Chrome).
    if (dom.layout_source.showsItsText(element)) return element;
    const size = imageSize(element, map);
    const point = [2]f64{ size[0] / 2 + x, size[1] / 2 + y };
    return areaOf(map, point, size) orelse element;
}

/// The area of `map` that has `point`, which is from the corner of an image of
/// `size`: the first in tree order whose shape has it. One that has the whole
/// image comes after every other, wherever it stands (docs/deviations.md).
pub fn areaOf(map: *Instance, point: [2]f64, size: [2]f64) ?*Instance {
    var whole: ?*Instance = null;
    var node = form_associated.nextInTree(map, map, false);
    while (node) |n| : (node = form_associated.nextInTree(n, map, false)) {
        if (!form_associated.isElementNamed(n, "area") or !areaContains(n, point, size[0], size[1])) continue;
        if (!std.ascii.eqlIgnoreCase(dom.image_maps.attribute(n, "shape") orelse "", "default")) return n;
        if (whole == null) whole = n;
    }
    return whole;
}

/// What of `element` is at that point: the button of a row, the rectangle of a
/// drawing, a part of its shadow tree, or what a frame in it shows. Null where
/// nothing of it is: what else is there does not take the pointer from the
/// element that a client named, since where boxes are is an approximation. Nor
/// does what is in a drop-down select: its button is inert (HTML 4.10.7), and its picker opens
/// beside it. (The rows of a list box are where they are seen.)
fn insideAt(element: *Instance, x: f64, y: f64) ?*Instance {
    if (form_associated.isSelect(element) and !select_picker.isListbox(element)) return null;
    const document = nodeDocument(element) orelse return null;
    const centre = pointer_point.centreOf(element) orelse return null;
    const at = pointer_point.fromPage(document, centre.plus(.{ .x = x, .y = y }));
    const hit = pointer_point.elementAt(document, at) orelse return null;
    var above: ?*Instance = hit;
    while (above) |one| {
        if (one == element) return hit;
        above = form_associated.flatParentOf(one) orelse focus.containerOf(one);
    }
    return null;
}

/// The size of `img`'s box, without layout (see `hitTest`).
fn imageSize(img: *Instance, map: *Instance) [2]f64 {
    if (interfaces.Element.call_getBoundingClientRect(img)) |rect| {
        const generation = runtime.SlabAllocator.generationOf(rect);
        defer rect.releaseIfUnwrapped(generation);
        const width = interfaces.DOMRect.get_width(rect) catch 0;
        const height = interfaces.DOMRect.get_height(rect) catch 0;
        if (width > 0 and height > 0) return .{ width, height };
    } else |_| {}
    const allocator = img.ctx.allocator;
    const width_attribute = form_associated.attributeValue(allocator, img, "width") catch null;
    defer if (width_attribute) |v| allocator.free(v);
    const height_attribute = form_associated.attributeValue(allocator, img, "height") catch null;
    defer if (height_attribute) |v| allocator.free(v);
    if (width_attribute != null and height_attribute != null) {
        const width = std.fmt.parseFloat(f64, std.mem.trim(u8, width_attribute.?, " ")) catch 0;
        const height = std.fmt.parseFloat(f64, std.mem.trim(u8, height_attribute.?, " ")) catch 0;
        if (width > 0 and height > 0) return .{ width, height };
    }
    // The extent of the map's areas.
    var extent = [2]f64{ 0, 0 };
    var node = form_associated.nextInTree(map, map, false);
    while (node) |n| : (node = form_associated.nextInTree(n, map, false)) {
        if (!form_associated.isElementNamed(n, "area")) continue;
        const coords = parseCoords(allocator, dom.image_maps.attribute(n, "coords") orelse continue) catch continue;
        defer allocator.free(coords);
        const count = coords.len;
        const shape = form_associated.attributeValue(allocator, n, "shape") catch null;
        defer if (shape) |v| allocator.free(v);
        const is_circle = if (shape) |v| std.ascii.eqlIgnoreCase(v, "circle") or std.ascii.eqlIgnoreCase(v, "circ") else false;
        if (is_circle) {
            if (count >= 3) {
                extent[0] = @max(extent[0], coords[0] + coords[2]);
                extent[1] = @max(extent[1], coords[1] + coords[2]);
            }
            continue;
        }
        var i: usize = 0;
        while (i + 1 < count) : (i += 2) {
            extent[0] = @max(extent[0], coords[i]);
            extent[1] = @max(extent[1], coords[i + 1]);
        }
    }
    return extent;
}

/// The image map `img`'s usemap attribute names: HTML "rules for parsing a
/// hash-name reference" (dom.image_maps.hashName, the one parser) - the
/// first map element in tree order whose id or name is the part after the
/// first "#". A document's from its image maps at this tree version
/// (dom.image_maps, GitHub #624); a shadow tree's or a detached tree's by
/// a walk of it.
pub fn imageMapOf(img: *Instance) ?*Instance {
    const name = dom.image_maps.hashName(dom.image_maps.attribute(img, "usemap") orelse return null) orelse return null;
    const root = form_associated.rootOf(img);
    if (root.stateAs(interfaces.Document.State) != null) {
        if (dom.tree_ordered_map.imageMaps(root)) |index| return index.mapNamed(name);
        dom.tree_ordered_map.noteImageMapWalk(root);
    }
    var node: ?*Instance = root;
    while (node) |n| : (node = form_associated.nextInTree(n, root, false)) {
        if (!form_associated.isElementNamed(n, "map")) continue;
        for ([_][]const u8{ "id", "name" }) |attribute| {
            if (std.mem.eql(u8, dom.image_maps.attribute(n, attribute) orelse continue, name)) return n;
        }
    }
    return null;
}

/// HTML "rules for parsing a list of floating-point numbers", which an area's
/// coords are. OWNED by `allocator`.
fn parseCoords(allocator: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]f64 {
    var numbers: std.ArrayList(f64) = .empty;
    errdefer numbers.deinit(allocator);
    // Steps 4 and 5.6: between two numbers is any number of delimiters.
    var tokens = std.mem.tokenizeAny(u8, text, " \t\n\x0c\r,;");
    while (tokens.next()) |token| {
        // Steps 5.1 to 5.5: past the garbage before a number, and zero where
        // there is none.
        const number = token[std.mem.indexOfAny(u8, token, "0123456789.-") orelse token.len ..];
        try numbers.append(allocator, dom.reflection.parseFloatingPoint(number) orelse 0);
    }
    return numbers.toOwnedSlice(allocator);
}

/// Whether `area`'s shape, in an image `width` by `height`, contains `point`,
/// which on the shape's edge it does, as in Chrome 160 and as WPT's
/// the-area-element/support/hit-test.js has it.
fn areaContains(area: *Instance, point: [2]f64, width: f64, height: f64) bool {
    const allocator = area.ctx.allocator;
    const kind = dom.image_maps.attribute(area, "shape") orelse "rect";
    const coords = parseCoords(allocator, dom.image_maps.attribute(area, "coords") orelse "") catch return false;
    defer allocator.free(coords);
    const n = coords.len;
    const px = point[0];
    const py = point[1];
    if (std.ascii.eqlIgnoreCase(kind, "default")) return px >= 0 and py >= 0 and px < width and py < height;
    if (std.ascii.eqlIgnoreCase(kind, "circle") or std.ascii.eqlIgnoreCase(kind, "circ")) {
        if (n < 3 or coords[2] <= 0) return false;
        const dx = px - coords[0];
        const dy = py - coords[1];
        return dx * dx + dy * dy <= coords[2] * coords[2];
    }
    if (std.ascii.eqlIgnoreCase(kind, "poly") or std.ascii.eqlIgnoreCase(kind, "polygon")) {
        const points = n / 2;
        if (points < 3) return false;
        // Even-odd rule.
        var inside = false;
        var j = points - 1;
        for (0..points) |i| {
            const xi = coords[2 * i];
            const yi = coords[2 * i + 1];
            const xj = coords[2 * j];
            const yj = coords[2 * j + 1];
            if ((xj - xi) * (py - yi) == (yj - yi) * (px - xi) and
                px >= @min(xi, xj) and px <= @max(xi, xj) and py >= @min(yi, yj) and py <= @max(yi, yj)) return true;
            if ((yi > py) != (yj > py) and px < (xj - xi) * (py - yi) / (yj - yi) + xi) inside = !inside;
            j = i;
        }
        return inside;
    }
    // The rectangle state (the attribute's missing and invalid value default).
    if (n < 4) return false;
    const left = @min(coords[0], coords[2]);
    const right = @max(coords[0], coords[2]);
    const top = @min(coords[1], coords[3]);
    const bottom = @max(coords[1], coords[3]);
    return px >= left and px <= right and py >= top and py <= bottom;
}

/// The button number's bit in `buttons` (UI Events: primary 1, auxiliary
/// 4, secondary 2, back 8, forward 16).
pub fn buttonBit(button: u3) u16 {
    return switch (button) {
        0 => 1,
        1 => 4,
        2 => 2,
        3 => 8,
        else => 16,
    };
}

/// The inclusive ancestors of an element, innermost first, as they are now: whoever hears of the pointer may change the tree. All of them, however many
/// there are: the ones around two elements are told by their outer ends (GitHub #2103). `var chain: Ancestors = .{}; defer chain.deinit();`
const Ancestors = struct {
    room: [64]*Instance = undefined,
    len: usize = 0,
    /// Where there are more than have room. OWNED.
    more: []*Instance = &.{},
    allocator: std.mem.Allocator = undefined,

    fn take(self: *Ancestors, element: *Instance) void {
        self.len = depthOf(element);
        var into: []*Instance = self.room[0..@min(self.len, self.room.len)];
        if (self.len > self.room.len) {
            self.allocator = element.ctx.allocator;
            // (Without memory the innermost are told.)
            if (self.allocator.alloc(*Instance, self.len)) |more| {
                self.more = more;
                into = more;
            } else |_| self.len = self.room.len;
        }
        var current: ?*Instance = element;
        for (into) |*slot| {
            slot.* = current.?;
            current = form_associated.flatParentOf(slot.*);
        }
    }

    fn deinit(self: *Ancestors) void {
        if (self.more.len > 0) self.allocator.free(self.more);
    }

    fn items(self: *const Ancestors) []const *Instance {
        return if (self.more.len > 0) self.more else self.room[0..self.len];
    }
};

/// How many inclusive ancestors `node` has that are elements, up to the first that is none.
fn depthOf(node: *Instance) usize {
    var count: usize = 0;
    var current: ?*Instance = node;
    while (current) |n| : (current = form_associated.flatParentOf(n)) {
        if (!isElement(n)) break;
        count += 1;
    }
    return count;
}

/// `pointer` is over `target` now: the boundary events of every page that it
/// goes out of, moves in or goes into. To the page around a frame the pointer is
/// over the frame's element (`Pointer.over`; Blink's EventHandler::
/// HandleMouseMoveOrLeaveEvent, which sends a page its boundary events before it
/// passes the move to the frame in it, and leaves a frame from the inside out).
fn moveOver(pointer: *Pointer, target: *Instance, modifiers: Modifiers) void {
    var old_buffer: [frame_depth]*Instance = undefined;
    var new_buffer: [frame_depth]*Instance = undefined;
    const old = pointer.elementsOver(&old_buffer);
    const new = elementsAround(target, &new_buffer);
    // As the boxes are now: what its own `:hover` makes of them comes after it was looked at.
    still_pointer.placed(pointer, target);
    // How many pages, from the outermost, it was in and stays in.
    var same: usize = 0;
    while (same < old.len and same < new.len and nodeDocument(old[same]) == nodeDocument(new[same])) same += 1;
    // HTML 4.16.3 :hover: the element that the pointing device designates in
    // each page - set before the boundary events, so their listeners see it. A
    // page that the pointer left designates nothing.
    for (old[same..]) |element| if (nodeDocument(element)) |document| dom.pointer_states.set(document, .hovered, null);
    // A pointer whose events were suppressed has left the innermost page's element
    // already, and enters the one that it is over now from nowhere.
    const resumes = pointer.stream_ended;
    pointer.stream_ended = false;
    // What it was over there has left the page, and `old` has what was around it:
    // that heard of no over, and hears of no out.
    const lost = pointer.needs_over;
    pointer.needs_over = false;
    for (new, 0..) |element, i| if (i >= same or old[i] != element or resumes or lost) {
        if (nodeDocument(element)) |document| dom.pointer_states.set(document, .hovered, element);
    };
    pointer.setOver(new);
    if (resumes) firePointerBoundaries(pointer, null, target, modifiers, false);
    var i = old.len;
    while (i > same) {
        i -= 1;
        const is_innermost = i + 1 == old.len;
        fireBoundaries(pointer, old[i], null, modifiers, resumes and is_innermost, lost and is_innermost);
    }
    // Of the pages that it stays in, the innermost alone can have it over
    // another element: in the others it is over the same frame.
    const lost_here = lost and same == old.len;
    if (same != 0 and (old[same - 1] != new[same - 1] or lost_here)) fireBoundaries(pointer, old[same - 1], new[same - 1], modifiers, resumes, lost_here);
    for (new[same..], same + 1..) |element, count| fireBoundaries(pointer, null, element, modifiers, resumes and count == new.len, false);
}

/// How deep frames go here, as in `focus.topLevelDocumentOf`.
const frame_depth = 64;

/// `target`, and the frame's element in each page around its own, outermost
/// first.
fn elementsAround(target: *Instance, buffer: *[frame_depth]*Instance) []*Instance {
    var from: usize = buffer.len;
    var current: ?*Instance = target;
    while (current) |element| {
        from -= 1;
        buffer[from] = element;
        if (from == 0) break;
        current = focus.containerOf(nodeDocument(element) orelse break);
    }
    return buffer[from..];
}

/// The boundary events of one page whose element under the pointer was `old`
/// and is `new` (null: the pointer comes into the page, or goes out of it): the
/// pointer's, unless it was told of those (`mouse_only`), then the mouse's. With
/// `lost` the pointer was over something in `old` that has left the page.
fn fireBoundaries(pointer: *Pointer, old: ?*Instance, new: ?*Instance, modifiers: Modifiers, mouse_only: bool, lost: bool) void {
    if (!mouse_only) firePointerBoundaries(pointer, old, new, modifiers, lost);
    if (!pointer.compatibility_suppressed) fireMouseBoundaries(pointer, old, new, modifiers, lost);
}

/// Out and leave at the old element, innermost first, over and enter at the new,
/// outermost first; leave and enter stop at the deepest ancestor that the two
/// share.
const Boundaries = struct {
    old: Ancestors = .{},
    new: Ancestors = .{},
    common: usize = 0,

    fn between(self: *Boundaries, old: ?*Instance, new: ?*Instance) void {
        if (old) |element| self.old.take(element);
        if (new) |element| self.new.take(element);
        const from = self.old.items();
        const to = self.new.items();
        while (self.common < from.len and self.common < to.len and from[from.len - 1 - self.common] == to[to.len - 1 - self.common]) self.common += 1;
    }

    fn deinit(self: *Boundaries) void {
        self.old.deinit();
        self.new.deinit();
    }

    fn left(self: *const Boundaries) []const *Instance {
        const from = self.old.items();
        return from[0 .. from.len - self.common];
    }

    fn entered(self: *const Boundaries) []const *Instance {
        const to = self.new.items();
        return to[0 .. to.len - self.common];
    }
};

fn firePointerBoundaries(pointer: *Pointer, old: ?*Instance, new: ?*Instance, modifiers: Modifiers, lost: bool) void {
    var way: Boundaries = .{};
    defer way.deinit();
    way.between(old, new);
    if (old) |element| {
        if (!lost) _ = firePointerEventOnly(element, "pointerout", pointer, modifiers, -1, 0, new);
        for (way.left()) |each| _ = firePointerEventOnly(each, "pointerleave", pointer, modifiers, -1, 0, new);
    }
    if (new) |element| {
        _ = firePointerEventOnly(element, "pointerover", pointer, modifiers, -1, 0, old);
        var entered = std.mem.reverseIterator(way.entered());
        while (entered.next()) |each| _ = firePointerEventOnly(each, "pointerenter", pointer, modifiers, -1, 0, old);
    }
}

fn fireMouseBoundaries(pointer: *const Pointer, old: ?*Instance, new: ?*Instance, modifiers: Modifiers, lost: bool) void {
    var way: Boundaries = .{};
    defer way.deinit();
    way.between(old, new);
    if (old) |element| {
        if (!lost) _ = fireMouseEvent(element, "mouseout", modifiers, 0, pointer, 0, new);
        for (way.left()) |each| _ = fireMouseEvent(each, "mouseleave", modifiers, 0, pointer, 0, new);
    }
    if (new) |element| {
        _ = fireMouseEvent(element, "mouseover", modifiers, 0, pointer, 0, old);
        var entered = std.mem.reverseIterator(way.entered());
        while (entered.next()) |each| _ = fireMouseEvent(each, "mouseenter", modifiers, 0, pointer, 0, old);
    }
}

/// Move `pointer` onto `hit` (an element): UI Events and Pointer Events
/// boundary events when the element under it changes - out and leave at the
/// old one, over and enter at the new - then pointermove and mousemove; all
/// at the pointer's capture target instead while it is captured.
pub fn pointerMove(pointer: *Pointer, hit: *Instance, modifiers: Modifiers) void {
    const task = beginInputTask(hit);
    defer dom.script_timing.endDocumentTask(task);
    pointerMoveSteps(pointer, hit, modifiers, .moved);
}

/// `pointer` is about to be pressed or released over `hit`, and nobody has
/// moved it there: the boundary events are fired, for the element under it is
/// another one, but no pointermove and no mousemove (Chrome, for a press that
/// CDP's Input.dispatchMouseEvent sends to a new point; Blink's
/// MouseEventManager::SetElementUnderMouse and PointerEventManager::
/// SendBoundaryEvents run for every event, the move events for a move).
pub fn pointerFound(pointer: *Pointer, hit: *Instance, modifiers: Modifiers) void {
    const task = beginInputTask(hit);
    defer dom.script_timing.endDocumentTask(task);
    pointerMoveSteps(pointer, hit, modifiers, .found);
}

/// `pointer`, no button of which is down, has left the tab's page: each page that it was in
/// hears of it, from the inside out, and it is over nothing until its next move there.
pub fn pointerLeft(pointer: *Pointer, modifiers: Modifiers) void {
    var buffer: [frame_depth]*Instance = undefined;
    const old = pointer.elementsOver(&buffer);
    if (old.len == 0) return;
    const task = beginInputTask(old[old.len - 1]);
    defer dom.script_timing.endDocumentTask(task);
    still_pointer.gone(pointer);
    for (old) |element| if (nodeDocument(element)) |document| dom.pointer_states.set(document, .hovered, null);
    const resumes = pointer.stream_ended;
    const lost = pointer.needs_over;
    pointer.needs_over = false;
    pointer.hit = null;
    pointer.hit_document = null;
    pointer.around_count = 0;
    var i = old.len;
    while (i > 0) {
        i -= 1;
        const is_innermost = i + 1 == old.len;
        fireBoundaries(pointer, old[i], null, modifiers, resumes and is_innermost, lost and is_innermost);
    }
}

/// `hit` is under `pointer`, which did not move: the page did
/// (still_pointer.zig).
pub fn pointerIsOver(pointer: *Pointer, hit: *Instance, modifiers: Modifiers) void {
    if (pointer.currentTarget() == hit and !pointer.needs_over) return still_pointer.placed(pointer, hit);
    pointerMoveSteps(pointer, hit, modifiers, .found);
}

/// `pointer`, which was moved onto `hit`, was over something that has left its page: what is there now hears of it first, for the pointer was over that before
/// it went on (Chrome 160, whether a frame came in between or not). What it is over at its new place then.
fn leavesWhatCame(pointer: *Pointer, hit: *Instance, modifiers: Modifiers) ?*Instance {
    const at = Weak.of(hit);
    const document = nodeDocument(hit) orelse return hit;
    const top = Weak.of(focus.topLevelDocumentOf(document));
    const now = pointer.point;
    pointer.point = pointer.previous_point orelse return hit;
    still_pointer.lookBefore(pointer, modifiers);
    pointer.point = now;
    if (at.get()) |still| if (isConnected(still)) return still;
    return pointer_point.elementAt(top.get() orelse return null, now orelse return null);
}

/// What `pointer`, which was moved onto `onto`, is over for the page that a button of it is down in: outside of the frame that this page is in the page has it
/// until the release, at its root element (docs/deviations.md; GitHub #2591). A frame in the page has it while it is over that.
fn inPressedPage(pointer: *const Pointer, onto: *Instance) *Instance {
    // (A touch is captured by what it began on: Pointer Events 4, 8.3.)
    if (pointer.pointer_type == .touch) return onto;
    // (Not `buttons`: what comes before a pointerup says the button is up already, and is the page's still.)
    for (pointer.down_targets) |down| {
        if (down != null) break;
    } else return onto;
    const document = (pointer.pressed_page orelse return onto).get() orelse return onto;
    if (!isFullyActive(document)) return onto;
    var at = onto;
    for (0..frame_depth) |_| {
        const around = nodeDocument(at) orelse return onto;
        if (around == document) return onto;
        at = focus.containerOf(around) orelse break;
    }
    return (interfaces.Document.get_documentElement(document) catch null) orelse onto;
}

fn pointerMoveSteps(pointer: *Pointer, onto: *Instance, modifiers: Modifiers, comptime how: enum { moved, found }) void {
    // A pointer cannot be moved onto an element of a document that is not
    // fully active: nothing of it is shown, so no hit test finds it
    // (`Pointer.currentTarget` says what the engines do). WebDriver refuses
    // such an origin before any action ("get a known element": a stale
    // element reference when its node document is not the active document);
    // an embedder that passes one all the same moves nothing.
    if (nodeDocument(onto)) |document| if (!isFullyActive(document)) return;
    // HTML 6.11.5: a drag in progress takes the move; the pointer's own events
    // are suppressed.
    if (drag_and_drop.moved(pointer, onto, modifiers)) return;
    if (pointer.locked()) |target| return if (how == .moved) lockedMove(pointer, target, modifiers);
    const found = if (how == .moved and pointer.needs_over) leavesWhatCame(pointer, onto, modifiers) orelse return else onto;
    const there = Weak.of(found);
    const hit = inPressedPage(pointer, found);
    pointer.under = .of(hit);
    // Pointer Events 3.1.3: process pending pointer capture; the event's
    // target is the pointer capture target override, if set.
    const target = pointerEventTarget(pointer, hit, modifiers, true);
    pointer.lies_over = if (target == hit) still_pointer.coverOf(pointer, hit) else null;
    moveOver(pointer, target, modifiers);
    if (how == .found) return;
    pointer.takeMovement();
    defer pointer.movement = .{ 0, 0 };
    const current = rawUpdate(pointer.currentTarget() orelse return, pointer, modifiers, -1) orelse return;
    _ = firePointerEventOnly(current, "pointermove", pointer, modifiers, -1, 0, null);
    if (pointer.compatibility_suppressed) return;
    const goes_on = fireMouseEvent(current, "mousemove", modifiers, 0, pointer, 0, null);
    if (pointer.slider) |held| return if (goes_on) held.move(pointer.point);
    if (pointer.arrow) |held| return held.move(pointer.point);
    if (pointer.corner) |*held| return held.move(pointer.point);
    // Whatever the page does with the move (Chrome 160).
    if (pointer.selecting) |*held| return switch (held.*) {
        .rows => |*own| own.move(there.get(), pointer.point),
        inline else => |*own| own.move(pointer.point),
    };
    // The move that begins a drag is heard, and then the drag begins, whether the
    // page cancels the mousemove or not (Chrome 160; Firefox 162 begins it before).
    // Playwright counts on it: it looks for a dragstart from the mousemove on.
    if (there.get()) |still| drag_and_drop.begin(pointer, still, modifiers);
}

/// A move of a mouse while the page has a pointer lock: `target` hears of it,
/// wherever the device is, and nobody of a boundary or a drag ("There will be no
/// dispatching of events that require the concept of a mouse cursor": Pointer
/// Lock 2). What the page was told that the pointer is over, it still is for the
/// page (`hit`), and the first move after the lock goes on from there.
fn lockedMove(pointer: *Pointer, target: *Instance, modifiers: Modifiers) void {
    pointer.takeMovement();
    defer pointer.movement = .{ 0, 0 };
    const there = Weak.of(target);
    const heard = rawUpdate(pointerEventTarget(pointer, target, modifiers, true), pointer, modifiers, -1) orelse return;
    _ = firePointerEventOnly(heard, "pointermove", pointer, modifiers, -1, 0, null);
    if (pointer.compatibility_suppressed) return;
    if (there.get()) |still| if (isReachable(still)) {
        _ = fireMouseEvent(still, "mousemove", modifiers, 0, pointer, 0, null);
    };
}

/// The first click-focusable inclusive ancestor of `target`, which was pressed at `point`, or null.
fn clickFocusableAncestor(target: *Instance, point: ?@import("pointer_point.zig").Point) ?*Instance {
    var current: ?*Instance = target;
    while (current) |n| {
        if (isElement(n)) {
            if (focus.isClickFocusable(n) and (focus.tabindexValue(n) != null or !details.hasOwnLegend(n) or (if (point) |at| details.isOnLegend(n, at.x, at.y) else false))) return n;
            // HTML 6.6.4, get the focusable area: a delegating host can
            // supply a click target even though it is not focusable itself.
            if (focus.getFocusableArea(n, .click)) |area| return area;
        }
        // Hit-test ancestry follows the flat tree, including assigned slots
        // and closed shadow roots (Blink MouseEventManager focus handling).
        current = dom.shadow_dom_algorithms.assignedSlotOf(n) orelse parentOf(n);
        if (current) |p| {
            if (p.stateAs(interfaces.ShadowRoot.State) != null)
                current = interfaces.ShadowRoot.get_host(p) catch null;
        }
    }
    return null;
}

/// Press `button` on `pointer` (a mouse or a pen) over the element under
/// it - or, while the pointer is captured, at its capture target (Pointer
/// Events 3.1.3).
/// A discrete input event - a press or release of a button, a key or a touch
/// point - is about to be dispatched in `node`'s realm: its event loop raises
/// the next frame (src/browser/event_loop.zig `noteDiscreteInput`; Chromium's
/// MainThreadSchedulerImpl::DidHandleInputEventOnMainThread for
/// WebInputEvent::IsWebInteractionEvent - mouse down and up, key down, up and
/// char, tap, pointer down and up, touch start and end:
/// third_party/blink/public/common/input/web_input_event.h; lane loop1).
fn noteDiscreteInput(node: *Instance) void {
    const loop = node.ctx.getOptionalEventLoop() orelse return;
    loop.noteDiscreteInput();
}

pub fn pointerDown(pointer: *Pointer, button: u3, modifiers: Modifiers) void {
    const task = beginInputTask(underPointer(pointer));
    defer dom.script_timing.endDocumentTask(task);
    const handling = beginHandlingUserInput(underPointer(pointer));
    defer handling.end();
    pointerDownSteps(pointer, button, modifiers);
}

/// Before a press or a release of `button` is told, what the pointer is over by now (still_pointer.zig). The events of that say which buttons are down as
/// the event does that they come before (Chrome 160).
fn findWhatIsDue(pointer: *Pointer, button: u3, is_down: bool, modifiers: Modifiers) void {
    const before = pointer.buttons;
    defer pointer.buttons = before;
    pointer.buttons = if (is_down) before | buttonBit(button) else before & ~buttonBit(button);
    if (pointer.buttons != before) still_pointer.lookBefore(pointer, modifiers);
}

fn pointerDownSteps(pointer: *Pointer, button: u3, modifiers: Modifiers) void {
    // HTML 6.11.5: during a drag "device input events ... must be suppressed".
    if (pointer.drag != null) return;
    findWhatIsDue(pointer, button, true, modifiers);
    const hit = pointer.eventsGoTo() orelse return;
    noteDiscreteInput(hit);
    const bit = buttonBit(button);
    if (pointer.buttons & bit != 0) return;
    const first = pointer.buttons == 0;
    // The click count of this press: what its mousedown, its mouseup and
    // its click carry (Blink's SetClickCount at the press).
    pointer.press_click_count = pointer.click_count;
    const detail: i32 = @intCast(@min(pointer.press_click_count, std.math.maxInt(i32)));
    // HTML 6.11.5: what the press would drag, found before its listeners run
    // (html/drag_and_drop.zig candidateAt).
    const drag_candidate: ?*Instance = if (button == 0 and first and pointer.pointer_type != .touch) drag_and_drop.candidateAt(hit) else null;
    pointer.buttons |= bit;
    // Pointer Events: the pointer is in the active buttons state, and its
    // active document is the target's (3.1.3, set before the event fires,
    // so a pointerdown listener can capture it).
    const target = pointerEventTarget(pointer, hit, modifiers, true);
    pointer.down_targets[button] = Weak.of(target);
    if (first) pointer.pressed_page = if (nodeDocument(target)) |document| .of(document) else null;
    // HTML 4.16.3 :active: the element is "being actively pointed at" while
    // the pointing device is down - any button, disabled or not - and its
    // flat-tree ancestors with it. Set before pointerdown is dispatched and
    // whether or not it is cancelled: all three engines match :active
    // inside pointerdown and mousedown listeners, even after
    // preventDefault() (css/selectors/active-observable.html and
    // html/semantics/selectors/pseudo-classes/active-disabled.html, PASS in
    // all three at wpt.fyi cc74d2669f).
    if (first) if (nodeDocument(target)) |document| dom.pointer_states.set(document, .pointed, target);
    // HTML 6.4.2: pointerdown from a mouse, and mousedown, are
    // activation-triggering input events; the notification runs before they
    // are dispatched.
    if (pointer.pointer_type == .mouse) {
        if (nodeDocument(target)) |document| user_activation.notifyActivation(document);
    }
    if (nodeDocument(target)) |document| focus.noteInputModality(document, true);
    if (!first) {
        // A chorded button press is a pointermove (Pointer Events 4.1.3).
        _ = firePointerEventOnly(rawUpdate(target, pointer, modifiers, @intCast(button)) orelse return, "pointermove", pointer, modifiers, @intCast(button), 0, null);
        if (!pointer.compatibility_suppressed) _ = fireMouseEvent(capturedOr(pointer, target), "mousedown", modifiers, @intCast(button), pointer, detail, null);
        if (asksForMenu(button, modifiers)) askForMenu(pointer, button, modifiers);
        return;
    }
    if (!firePointerEventOnly(target, "pointerdown", pointer, modifiers, @intCast(button), 0, null)) {
        // A cancelled pointerdown: no compatibility mouse events until the
        // buttons are up; the click still comes, and so does contextmenu.
        pointer.compatibility_suppressed = true;
        if (asksForMenu(button, modifiers)) askForMenu(pointer, button, modifiers);
        return;
    }
    // Compatibility mouse events go where the pointer's events go: its
    // capture target, or the element under it (8.1: capture retargets "the
    // events for a particular pointer (including any compatibility mouse
    // events)").
    const down_target = capturedOr(pointer, pointer.eventsGoTo() orelse return);
    const goes_on = fireMouseEvent(down_target, "mousedown", modifiers, @intCast(button), pointer, detail, null);
    if (goes_on) mousedownDefaults(pointer, down_target, button, modifiers, pointer);
    // What asks for a menu begins no drag (Blink's EventHandler::SendContextMenuEvent
    // "Clear mouse press state to avoid initiating a drag while context menu is up").
    if (asksForMenu(button, modifiers)) return askForMenu(pointer, button, modifiers);
    if (!goes_on) return;
    // HTML 6.11.5: a primary press neither pointerdown nor mousedown
    // canceled may begin a drag of what it went down on.
    if (button == 0 and pointer.pointer_type != .touch and pointer.slider == null and pointer.arrow == null and pointer.corner == null) drag_and_drop.pressed(pointer, drag_candidate);
}

/// Whether a press of `button` asks for a context menu: of the second button, and on a Mac
/// of the first with Control, which makes no click then (Blink's WebFrameWidgetImpl::
/// HandleMouseDown and MouseEventManager's context_menu_event; Chrome 160 and Firefox 162 on
/// a Mac, wpt-results/lanes/str652/996-evidence/labels-macos.txt). On Windows the release
/// asks: that is for its platform to say, when Crane has one (GitHub #133).
fn asksForMenu(button: u3, modifiers: Modifiers) bool {
    return button == 2 or (button == 0 and modifiers.ctrl and commandKeyIsMeta());
}

/// Whether the platform's command key is Meta, as on a Mac, and not Control.
pub fn commandKeyIsMeta() bool {
    return isMac(@import("platform").identity.navigator_platform.slice());
}

fn isMac(platform: []const u8) bool {
    return std.mem.indexOf(u8, platform, "Mac") != null;
}

/// The press of `button` asks for a context menu: contextmenu (Pointer Events 4, 11.4.3),
/// "after the mousedown event" and what that does, whether the page has canceled either
/// (10: "Calling preventDefault during a pointer event MUST NOT have an effect on whether
/// click, auxclick, or contextmenu are fired or not"). Crane has no menu of its own to
/// show, so there is nothing for its cancel to stop.
fn askForMenu(pointer: *Pointer, button: u3, modifiers: Modifiers) void {
    // 3.3.12.3 step 3: "If event is a contextmenu event ... then let target be the target of
    // userEvent", the pointerdown, though another element captures the pointer by now
    // (Firefox 162; Chrome 160 sends it to that one). Where a listener has taken it out of
    // the document, to what is under the pointer then, as both do.
    const pressed = liveTarget(pointer.down_targets[button]);
    const target = if (pressed != null and isReachable(pressed.?)) pressed.? else pointer.eventsGoTo() orelse return;
    _ = firePointerEventOnly(target, "contextmenu", pointer, modifiers, @intCast(button), 0, null);
}

/// Whether `key` asks for the context menu of what has the focus: the key that is for it,
/// alone, and Shift with F10, but on a Mac (Blink's WebFrameWidgetImpl::HandleKeyEvent;
/// Chrome 160 on Linux and on a Mac).
fn keyAsksForMenu(platform: []const u8, key: Key, modifiers: Modifiers) bool {
    if (modifiers.ctrl or modifiers.alt or modifiers.meta) return false;
    return if (modifiers.shift) isKey(key, "F10") and !isMac(platform) else isKey(key, "ContextMenu");
}

test "keyAsksForMenu: the key for it alone, and Shift and F10 off a Mac" {
    const menu: Key = .{ .key = "ContextMenu" };
    const f10: Key = .{ .key = "F10" };
    for ([_][]const u8{ "MacIntel", "Linux x86_64", "Win32" }) |platform| {
        const mac = isMac(platform);
        try std.testing.expect(keyAsksForMenu(platform, menu, .{}));
        try std.testing.expect(!keyAsksForMenu(platform, menu, .{ .shift = true }));
        try std.testing.expect(!keyAsksForMenu(platform, menu, .{ .ctrl = true }));
        try std.testing.expect(!keyAsksForMenu(platform, f10, .{}));
        try std.testing.expectEqual(!mac, keyAsksForMenu(platform, f10, .{ .shift = true }));
        try std.testing.expect(!keyAsksForMenu(platform, f10, .{ .shift = true, .alt = true }));
    }
}

/// A key whose keydown went to `key_target` asks for a context menu: contextmenu at the
/// element that has the focus, at its middle, and with none at what is at the corner of the
/// page (1,1; Blink's EventHandler::ShowNonLocatedContextMenu), where a page then puts its
/// menu. "If the events are generated by a non-pointing device (such as ... a keyboard
/// interaction), pointerId MUST be -1 and pointerType MUST be an empty string" (Pointer
/// Events 4, 3.3.12.1), where Blink gives it the mouse's. No button is part of it: `button`
/// is -1, as in Blink. The keys that asked are not in it, as in Blink: pages leave a
/// contextmenu with Shift to the browser's own menu.
fn askForMenuByKey(key_target: *Instance) void {
    const document = nodeDocument(key_target) orelse return;
    var target = key_target;
    var at: Pointer = .{};
    if (isElement(focus.designatedFocusedArea(document))) {
        at.place(.{ .origin = Weak.of(target), .x = 0, .y = 0 });
    } else {
        const corner = pointer_point.toPage(document, .{ .x = 1, .y = 1 });
        target = pointer_point.elementAt(focus.topLevelDocumentOf(document), corner) orelse key_target;
        at.place(.{ .origin = Weak.of(target), .x = corner.x, .y = corner.y, .from_viewport = true });
    }
    const init: dictionaries.PointerEventInit = .{
        .base = mouseInit(target, flagsOf("contextmenu"), .{}, -1, &at, 0, null),
        .pointerId = -1,
        .pointerType = runtime.DOMString.initInterned(""),
    };
    const event = interfaces.PointerEvent.call_constructor(target.ctx, runtime.DOMString.initInterned("contextmenu"), webidl.Opt(dictionaries.PointerEventInit).passed(init)) catch |err| {
        log.debug("contextmenu not fired: {}", .{err});
        return;
    };
    _ = dispatch(target, event);
}

/// The element a mouse event of `pointer` goes to now: its capture target,
/// else the element under it (a listener may have moved or removed the one
/// it was over); with no pointer (a touch's fallback mouse events), `target`
/// while it is connected.
fn mouseTargetNow(pointer: ?*Pointer, target: *Instance) ?*Instance {
    if (pointer) |p| return capturedOr(p, p.eventsGoTo() orelse return null);
    return if (isConnected(target)) target else null;
}

/// mousedown's default actions, once a trusted mousedown at `target` (from
/// `pointer`, or a touch's fallback mousedown with none, from `device`, the
/// input device it came from) was not canceled.
fn mousedownDefaults(pointer: ?*Pointer, target: *Instance, button: u3, modifiers: Modifiers, device: *Pointer) void {
    // HTML 6.6.2: "When a user activates a click focusable focusable area,
    // the user agent must run the focusing steps on the focusable area with
    // focus trigger set to click"; pressing anything else moves the focus to
    // the viewport, as in every browser.
    const focus_target = mouseTargetNow(pointer, target) orelse return;
    // The corner that a box is resized by is the browser's own, and no place in the
    // page: nothing gets the focus and nothing is selected. (A tap is over when it
    // comes here.)
    if (button == 0) if (size_corner.pressed(focus_target, device.point)) |held| {
        if (pointer) |p| p.corner = held;
        return;
    };
    // HTML 6.6.5: "the user agent could set" the sequential focus navigation
    // starting point "to the position of the user's click". Tab goes on from
    // there, and a key scrolls what is around it, in each browser (Blink's
    // EventHandler::HandleMousePressEvent); an element that gets the focus from
    // the press is the point then.
    if (nodeDocument(focus_target)) |document| dom.focused_area.moveStartPoint(document, focus_target);
    // A slider goes where it is pressed, before it has the focus; a tap lets go
    // of it at once.
    if (button == 0) if (range_control.pressed(focus_target, device.point)) |held| {
        if (pointer) |p| p.slider = held else held.end();
    };
    const selections = field_caret.selectionsByScript(focus_target);
    if (clickFocusableAncestor(focus_target, device.point)) |area| {
        focus.focusingSteps(area, null, .click);
    } else if (nodeDocument(focus_target)) |document| {
        focus.focusingSteps(document, null, .click);
    }
    // Then the press's selection (Blink EventHandler::HandleMousePressEvent:
    // HandleMouseFocus, then the SelectionController): the caret goes to the
    // letter that is there, in a text control that has the focus, into which
    // the selection comes from where a script has put it since
    // (field_press.zig), and in the text of the page (page_press.zig). With no
    // renderer nothing says which letter that is, but in an element without any
    // (selection_focus.caretAtHit).
    // The middle button puts the caret there too, and Shift with it selects up to there; it selects nothing as it moves, nor words.
    // Shift on a link is for the link, and what is selected stays, or in an editor the caret goes into it (selection/contenteditable/
    // modifying-selection-with-*-mouse-button.tentative.html).
    // (A lock leaves no place that the press would be at.)
    if (button <= 2 and device.locked() == null) if (mouseTargetNow(pointer, target)) |hit| {
        const on_link = modifiers.shift and isInLink(hit);
        if (textControlAncestor(hit)) |control| {
            if (nodeDocument(control)) |document| if (focus.designatedAreaOf(document) == control) {
                dom.selection.enterControl(control);
                if (button == 0) if (number_arrows.pressed(control, device.point)) |held| {
                    // (A tap is over when it comes here.)
                    if (pointer) |p| p.arrow = held else held.end();
                    return;
                };
                if (button == 2) {
                    field_press.pressedForMenu(control, device.point);
                } else if (button == 1) {
                    if (field_press.pressed(control, device.point, 1, modifiers.shift, field_caret.isChosenSince(control, selections))) |held| held.ended();
                } else if (field_press.pressed(control, device.point, device.press_click_count, modifiers.shift, field_caret.isChosenSince(control, selections))) |held| {
                    if (pointer) |p| {
                        p.selecting = .{ .field = held };
                    } else {
                        // A tap is over when it comes here.
                        held.released();
                        held.ended();
                    }
                }
            };
        } else if (list_press.around(hit)) |list| {
            const how: list_press.How = .{ .tap = device.pointer_type == .touch, .toggle = if (commandKeyIsMeta()) modifiers.meta else modifiers.ctrl, .range = modifiers.shift };
            // (No text of it is selected, whatever the button. And a tap has its mouseup still to come.)
            if (button == 0) if (list_press.pressed(list, hit, how)) |held| {
                device.selecting = .{ .rows = held };
            };
        } else if (@import("platform").capabilities.layout == .unsupported or device.point == null) {
            if (button == 0) @import("selection_focus.zig").caretAtHit(hit);
        } else if (button == 2) {
            page_press.pressedForMenu(hit, device.point);
        } else if (on_link and !@import("execcommand/root.zig").isEditableTarget(hit)) {
            // (Shift and a press of a link open it in a window of its own.)
        } else if (button == 1) {
            _ = page_press.pressed(hit, device.point, .{ .extends = modifiers.shift and !on_link });
        } else if (page_press.pressed(hit, device.point, .{ .count = device.press_click_count, .extends = modifiers.shift and !on_link, .is_tap = pointer == null })) |held| {
            if (pointer) |p| p.selecting = .{ .page = held } else held.released();
        }
    };
    // Keep ordinary focus before the picker focusing steps: the shipping
    // browsers split (select-events.optional.html, df642c4142: Chrome155
    // skips select focus; Safari27 focuses it). HTML decides the tie,
    // row61 Q19; the helper must not swallow this click-focus default.
    if (mouseTargetNow(pointer, target)) |current| {
        const pressed = select_picker.mouseDown(current, button);
        // (A tap is over when it comes here.)
        if (pressed.opened) if (pointer) |p| {
            p.opening = .{ .at = p.point };
        };
    }
}

/// How far a key takes the caret of an editing host.
const CaretStep = union(enum) {
    /// By a granularity of Selection.modify(), on in the text or back in it.
    by: []const u8,
    /// By one, to the right or the left as it is seen (caret_sides.zig).
    to_side: []const u8,
    /// By a page of so many pixels (GitHub #1137).
    page: f64,
};

/// An arrow key's selection change in an editing host (see
/// defaultKeyDownAction): Selection.modify("move" | "extend", "left" |
/// "right", granularity) - Blink's MoveLeft / MoveRight commands run the
/// same SelectionModifier, which collapses a range to its edge for a
/// character move (ModifyMovingLeft / Right). The line of the caret is in view
/// then, where it moved (caret_view.zig). Whether it did.
fn moveSelectionByKey(target: *Instance, right: bool, extend: bool, step: CaretStep) bool {
    const document = nodeDocument(target) orelse return false;
    const selection = (interfaces.Document.call_getSelection(document) catch return false) orelse return false;
    const before = dom.selection.endsOf(selection) orelse return false;
    const page = modifySelection(selection, extend, right, step);
    const after = dom.selection.endsOf(selection);
    const is_collapsed = if (after) |ends| ends.isCollapsed() else true;
    // Extending a caret into a range starts a selection: the Selection API's
    // selectstart, at the caret's container, and a cancelled one leaves the
    // caret where it was. Only when the extension moved something: Blink's
    // FrameSelection::Modify runs the SelectionModifier first, returns when
    // it did not move, then DispatchSelectStart at the extent's container
    // (selection/onselectstart-on-key-in-contenteditable.html: no
    // selectstart at the host's start or end).
    if (extend and before.isCollapsed() and !is_collapsed) {
        dom.selection.collapse(selection, before.focus.node, before.focus.offset) catch return false;
        if (!@import("execcommand/root.zig").fireSelectStart(before.focus.node)) return true;
        if (dom.selection.endsOf(selection) == null) return true;
        _ = modifySelection(selection, extend, right, step);
    } else if (after) |ends| if (is_collapsed == before.isCollapsed() and std.meta.eql(ends.focus, before.focus)) return false;
    if (!extend and page != 0) caret_view.goAlong(document, page);
    caret_view.moved(document);
    return true;
}

/// How far down a page took the caret.
fn modifySelection(selection: *Instance, extend: bool, right: bool, step: CaretStep) f64 {
    switch (step) {
        .by => |granularity| dom.selection.modify(selection, extend, if (right) .forward else .backward, granularity) catch {},
        .to_side => |granularity| dom.selection.modify(selection, extend, if (right) .right else .left, granularity) catch {},
        .page => |by| {
            var from = dom.selection.caretOf(selection) orelse return 0;
            // From the end of what is selected that the key goes to, as in a text area.
            if (!extend and !dom.selection.isCollapsed(selection)) {
                const ends = dom.selection.boundsOf(selection) orelse return 0;
                from = .{ .position = if (right) .{ .node = ends.end_container, .offset = ends.end_offset } else .{ .node = ends.start_container, .offset = ends.start_offset } };
            }
            const to = page_lines.moved(from, .{ .page = if (right) by else -by }) orelse return 0;
            dom.selection.takeCaret(selection, to, extend);
            return to.page;
        },
    }
    return 0;
}

/// The text control `node` is, or is inside (its own editor owns its
/// caret).
fn textControlAncestor(node: *Instance) ?*Instance {
    var current: ?*Instance = node;
    while (current) |n| : (current = parentOf(n)) {
        if (isElement(n) and textControlKind(n) != .none) return n;
    }
    return null;
}

/// The nearest common inclusive ancestor of `a` and `b`, or null (different
/// trees).
fn commonAncestor(a: *Instance, b: *Instance) ?*Instance {
    const of_a = depthOf(a);
    const of_b = depthOf(b);
    var x: *Instance = a;
    var y: *Instance = b;
    for (0..of_a -| of_b) |_| x = parentOf(x) orelse return null;
    for (0..of_b -| of_a) |_| y = parentOf(y) orelse return null;
    // As many are around the one as around the other.
    for (0..@min(of_a, of_b)) |_| {
        if (x == y) return x;
        x = parentOf(x) orelse return null;
        y = parentOf(y) orelse return null;
    }
    return null;
}

/// Release `button` on `pointer` (a mouse or a pen) over the element under
/// it, or at its capture target: pointerup, the implicit release of its
/// capture, mouseup, then click (auxclick for a non-primary button) - at the
/// capture target when the pointerup was captured, else at the nearest
/// common inclusive ancestor of where it went down and came up (Pointer
/// Events 3.3.12.3).
pub fn pointerUp(pointer: *Pointer, button: u3, modifiers: Modifiers) void {
    const task = beginInputTask(underPointer(pointer));
    defer dom.script_timing.endDocumentTask(task);
    const handling = beginHandlingUserInput(underPointer(pointer));
    defer handling.end();
    pointerUpSteps(pointer, button, modifiers);
}

fn pointerUpSteps(pointer: *Pointer, button: u3, modifiers: Modifiers) void {
    const bit = buttonBit(button);
    if (pointer.buttons & bit == 0) return;
    findWhatIsDue(pointer, button, false, modifiers);
    // Whatever becomes of the release, the control is not held after it.
    defer if (button == 0) letGoOfControl(pointer);
    const selecting = if (button == 0) pointer.selecting else null;
    const opening = if (button == 0) pointer.opening else null;
    if (button == 0) {
        pointer.selecting = null;
        pointer.opening = null;
    }
    defer if (selecting) |held| if (held == .field) held.field.ended();
    if (pointer.eventsGoTo()) |over| noteDiscreteInput(over);
    if (pointer.drag != null) {
        // HTML 6.11.5: the release ends the drag - the drop, or its
        // failure - and its pointerup, mouseup and click are suppressed.
        pointer.buttons &= ~bit;
        const pressed = if (pointer.down_targets[button]) |weak| weak.get() else null;
        pointer.down_targets[button] = null;
        if (pointer.buttons == 0) {
            pointer.compatibility_suppressed = false;
            if (pressed) |p| if (nodeDocument(p)) |document| dom.pointer_states.set(document, .pointed, null);
        }
        _ = drag_and_drop.released(pointer, button, modifiers);
        return;
    }
    if (button == 0) pointer.drag_press = null;
    pointer.buttons &= ~bit;
    const down = if (pointer.down_targets[button]) |weak| weak.get() else null;
    pointer.down_targets[button] = null;
    const suppressed = pointer.compatibility_suppressed;
    if (pointer.buttons == 0) pointer.compatibility_suppressed = false;
    // The count of the press this release ends (Blink: the release reads
    // the count its press set).
    const click_count = pointer.press_click_count;
    const detail: i32 = @intCast(@min(click_count, std.math.maxInt(i32)));
    const hit = pointer.eventsGoTo() orelse return;
    const target = pointerEventTarget(pointer, hit, modifiers, true);
    const captured = capturedTarget(pointer, target) != null;
    // A pointer that hovers is over what lies under it again, once all is told
    // that its release makes: no move has to come (3.1.3).
    var left_capture = false;
    defer if (left_capture) goOverWhatIsThere(pointer, modifiers);
    if (pointer.buttons == 0) {
        // The pointing device is up: nothing is being actively pointed at,
        // already inside pointerup and mouseup listeners
        // (css/selectors/active-observable.html, all three engines).
        if (down) |pressed| if (nodeDocument(pressed)) |document| dom.pointer_states.set(document, .pointed, null);
        if (nodeDocument(target)) |document| dom.pointer_states.set(document, .pointed, null);
        // HTML 6.4.2: "pointerup, provided the event's pointerType is not
        // mouse" is an activation-triggering input event (a pen's).
        if (pointer.pointer_type != .mouse) if (nodeDocument(target)) |document| user_activation.notifyActivation(document);
        _ = firePointerEventOnly(target, "pointerup", pointer, modifiers, @intCast(button), 0, null);
        // 8.5: "Immediately after firing the pointerup ... clear the pending
        // pointer capture target override ... and then run process pending
        // pointer capture steps to fire lostpointercapture if necessary."
        left_capture = implicitlyReleaseCapture(pointer, target, modifiers);
    } else {
        _ = firePointerEventOnly(rawUpdate(target, pointer, modifiers, @intCast(button)) orelse return, "pointermove", pointer, modifiers, @intCast(button), 0, null);
    }
    const up_target = if (captured) target else pointer.eventsGoTo() orelse return;
    if (!suppressed and isReachable(up_target) and fireMouseEvent(up_target, "mouseup", modifiers, @intCast(button), pointer, detail, null)) {
        const opened = if (opening) |press| press.holds(pointer.point) else false;
        if (!opened) if (mouseTargetNow(if (captured) null else pointer, up_target)) |current| select_picker.mouseUp(current, button);
        if (selecting) |held| switch (held) {
            inline else => |*own| own.released(),
        };
    }
    // The user is done with the slider that he held, or with the arrow: its change
    // comes before the click.
    if (button == 0) letGoOfControl(pointer);
    // 3.3.12.3 step 3: "If ... userEvent was dispatched while the
    // corresponding pointer was captured, then let target be the target of
    // userEvent", even though lostpointercapture has fired since.
    const click_target = if (captured) blk: {
        if (!isReachable(target)) return;
        break :blk target;
    } else blk: {
        const pressed = down orelse return;
        const click_up = pointer.eventsGoTo() orelse return;
        if (!isConnected(pressed) or nodeDocument(pressed) != nodeDocument(click_up)) return;
        break :blk commonAncestor(pressed, click_up) orelse return;
    };
    // A press of click count 0 is no click: Blink dispatches click and
    // auxclick only while click_count_ > 0 (third_party/blink/renderer/
    // core/input/mouse_event_manager.cc DispatchMouseClickIfNeeded) - what
    // CDP's Input.dispatchMouseEvent makes of a press without clickCount
    // (its default 0; content/browser/devtools/protocol/input_handler.cc
    // "click_count = click_count.value_or(0)").
    if (click_count == 0) return;
    // On a Mac the first button asked for a menu with Control, and that is no click.
    if (button == 0 and asksForMenu(button, modifiers)) return;
    // The click is a PointerEvent (UI Events 3.5.1.1, Pointer Events 4.2.3),
    // its detail the current click count (Pointer Events 4 11.4.2).
    if (button == 0) {
        _ = firePointerEventOnly(click_target, "click", pointer, modifiers, 0, detail, null);
        // Pointer Events 4 11.4.4 dblclick: "MUST dispatch this event when
        // the primary button of a pointing device is clicked twice over an
        // element", after the click, whether or not the click was canceled,
        // at the same target; a MouseEvent whose detail is the click count.
        // All three browsers fire it for the click whose count is 2, with
        // what the click had, and for a secondary button never ("Secondary
        // buttons MUST NOT fire dblclick events"). At the click's node even
        // when a click listener removed it (as Chrome does), but
        // never into a document that has gone (`inFullyActiveDocument`:
        // nothing may be made in a realm with no engine behind it).
        if (click_count == 2 and inFullyActiveDocument(click_target) != null) {
            _ = fireMouseEvent(click_target, "dblclick", modifiers, 0, pointer, detail, null);
        }
    } else {
        _ = firePointerEventOnly(click_target, "auxclick", pointer, modifiers, @intCast(button), detail, null);
    }
}

/// `pointer` is over what had its capture still: it goes over what its driver put it on, or what the layout has there.
fn goOverWhatIsThere(pointer: *Pointer, modifiers: Modifiers) void {
    if (pointer.drag != null or pointer.locked() != null) return;
    const under = liveTarget(pointer.under) orelse return;
    if (!isConnected(under)) return still_pointer.look(pointer, modifiers);
    if (pointer.currentTarget() != under) pointerMoveSteps(pointer, under, modifiers, .found);
}

/// Of the slider, the arrow or the corner that the primary button was down on.
fn letGoOfControl(pointer: *Pointer) void {
    if (pointer.slider) |held| {
        pointer.slider = null;
        held.end();
    }
    if (pointer.arrow) |held| {
        pointer.arrow = null;
        held.end();
    }
    pointer.corner = null;
}

// ============================================================================
// Wheels (Pointer Events 4 section 12)
// ============================================================================

/// A wheel's turn as its device reports it (Pointer Events 4 12.1: deltaX,
/// deltaY and deltaZ in units of `mode`).
pub const WheelDelta = struct {
    x: f64 = 0,
    y: f64 = 0,
    z: f64 = 0,
    /// DOM_DELTA_PIXEL (0), DOM_DELTA_LINE (1) or DOM_DELTA_PAGE (2).
    mode: u32 = 0,
};

/// `pointer`'s wheel turned over `hit`, the element target of the wheel
/// event transaction (Pointer Events 4 12: "the topmost event target at the
/// time the first wheel event occurs in the group") - the embedder's hit
/// test, which pointer capture does not move (capture retargets pointer
/// events and the compatibility mouse events, section 8; Blink's
/// EventHandler::HandleWheelEvent hit-tests apart from
/// EffectiveMouseEventTargetElement). One trusted `wheel` WheelEvent
/// (12.3): bubbles, composed, and cancelable where a listener may cancel it
/// (`mayBeCanceled`) - a device that waits for its listeners, as Chrome's
/// blocking wheel dispatch (content/browser/devtools/protocol/
/// input_handler.cc: DispatchType::kBlocking for CDP's mouseWheel) - with
/// the modifiers and the pressed buttons, relatedTarget null.
/// Whether it was not canceled: then its default action scrolls the page
/// (user_scroll.zig; with no layout, nothing scrolls either way). Nothing
/// fires into a document that has gone (`inFullyActiveDocument`), and a wheel
/// is no activation-triggering input event (HTML 6.4.2).
pub fn wheel(pointer: *const Pointer, hit: *Instance, delta: WheelDelta, modifiers: Modifiers) bool {
    // "All relevant user generated MouseEvent events: (...) and wheel" are the
    // pointer lock's target's (Pointer Lock 2), and so what they scroll.
    const target = pointer_lock.targetOf(hit) orelse hit;
    const task = beginInputTask(target);
    defer dom.script_timing.endDocumentTask(task);
    if (inFullyActiveDocument(target) == null) return true;
    // The page that was under the pointer: a listener may take the target out.
    const document = nodeDocument(target) orelse return true;
    const weak = Weak.of(document);
    const at = Weak.of(target);
    if (!wheelSteps(pointer, target, delta, modifiers)) return false;
    if (weak.get()) |live| if (isFullyActive(live)) user_scroll.wheel(live, if (at.get()) |live_target| (if (isConnected(live_target) and nodeDocument(live_target) == live) live_target else null) else null, delta.x, delta.y, delta.mode);
    return true;
}

fn wheelSteps(pointer: *const Pointer, target: *Instance, delta: WheelDelta, modifiers: Modifiers) bool {
    const init: dictionaries.WheelEventInit = .{
        .base = mouseInit(target, .{ .bubbles = true, .cancelable = mayBeCanceled(target, "wheel"), .composed = true }, modifiers, 0, pointer, 0, null),
        .deltaX = delta.x,
        .deltaY = delta.y,
        .deltaZ = delta.z,
        .deltaMode = delta.mode,
    };
    const event = interfaces.WheelEvent.call_constructor(target.ctx, runtime.DOMString.initInterned("wheel"), webidl.Opt(dictionaries.WheelEventInit).passed(init)) catch |err| {
        log.debug("wheel not fired: {}", .{err});
        return true;
    };
    dom.event_construction.setWhich(event, dom.event_construction.whichOfDown(pointer.buttons));
    return dispatch(target, event);
}

// ============================================================================
// Pointer capture (Pointer Events 4 section 8)
// ============================================================================

/// The active pointers of the top-level traversable `node`'s document is in
/// (`BrowsingContext.active_pointers`), or null for a document with no
/// browsing context.
fn activePointersOf(node: *Instance) ?*pointer_capture.ActivePointers {
    const document = nodeDocument(node) orelse return null;
    const window = windowOf(document) orelse return null;
    const context = dom.browser_state.browsingContextOf(window) orelse return null;
    return &context.getTop().active_pointers;
}

/// An id for a new touch contact in the tab of `document`'s, which none of its
/// pointers has.
pub fn unusedPointerId(document: *Instance) i32 {
    return pointer_capture.unusedId(activePointersOf(document) orelse return pointer_capture.mouse_id + 1);
}

/// `pointer`'s entry among the active pointers of `node`'s traversable. A
/// mouse or a pen is active while it is over the page (made here when it is
/// first needed); a touch only while it is in contact (`touchFrame`).
fn pointerEntry(pointer: *const Pointer, node: *Instance) ?*pointer_capture.Entry {
    const pointers = activePointersOf(node) orelse return null;
    return switch (pointer.pointer_type) {
        .mouse => pointer_capture.find(pointers, pointer.pointer_id),
        .pen => pointer_capture.activate(pointers, pointer.pointer_id, .pen),
        .touch => pointer_capture.find(pointers, pointer.pointer_id),
    };
}

/// 3.1.3.2 "Process pending pointer capture" for `pointer`, whose event is
/// about to go to (or near) `node`: lostpointercapture at the capture target
/// it is losing, gotpointercapture at the one it is gaining, which it goes
/// over first. Whether it lost one or gained one. 8.5: an override that is no
/// longer connected becomes its document (which then loses it), a pending one
/// is cleared.
///
/// Step 3, "Set the pointer capture target override to the pending pointer
/// capture target override, if set. Otherwise, clear", is done as each event is
/// fired and not after both, so that what a listener changes counts: an element
/// that lets go of the pointer as it gets it hears of the loss before the next
/// event, and one that takes it back as it loses it gets it again (Chrome 159,
/// Firefox 162 and Safari 27.3, WPT pointerevents/
/// pointerevent_element_haspointercapture_release_pending_capture.html and
/// pointerevent_lostpointercapture_is_first.html).
fn processPendingPointerCapture(pointer: *Pointer, node: *Instance, modifiers: Modifiers) bool {
    const entry = pointerEntry(pointer, node) orelse return false;
    // A target that was freed, or whose document has gone, is no target:
    // forgotten without events (`captureNode`).
    dropGonePending(entry);
    if (captureNode(entry.override)) |override| {
        if (isElement(override) and !isConnected(override)) {
            entry.override = if (nodeDocument(override)) |document| pointer_capture.refOf(document) else null;
        }
    } else entry.override = null;
    var changed = false;
    // Step 1: "If the pointer capture target override for this pointer is
    // set and is not equal to the pending pointer capture target override,
    // then fire a pointer event named lostpointercapture at the pointer
    // capture target override node."
    if (captureNode(entry.override)) |override| if (captureNode(entry.pending) != override) {
        entry.override = null;
        changed = true;
        _ = firePointerEventOnly(override, "lostpointercapture", pointer, modifiers, -1, 0, null);
    };
    // A listener may have changed the state: read it again - and 8.5's
    // rule again, for a pending target a lostpointercapture listener
    // removed (it never gets the capture: all three browsers,
    // pointerevent_lostpointercapture_remove_setcapture_node.html).
    const fresh = pointerEntry(pointer, node) orelse return changed;
    dropGonePending(fresh);
    // Step 2: "If the pending pointer capture target override for this
    // pointer is set and is not equal to the pointer capture target
    // override, then fire a pointer event named gotpointercapture at the
    // pending pointer capture target override."
    const pending = captureNode(fresh.pending) orelse return changed;
    if (captureNode(fresh.override) == pending) return changed;
    // 3.1.3: "Before firing this event, the user agent SHOULD treat the target
    // as if the pointing device has moved over it from the previousTarget".
    goOver(pointer, pending, modifiers);
    const last = pointerEntry(pointer, node) orelse return true;
    dropGonePending(last);
    if (captureNode(last.pending) != pending) return true;
    last.override = last.pending;
    _ = firePointerEventOnly(pending, "gotpointercapture", pointer, modifiers, -1, 0, null);
    return true;
}

fn dropGonePending(entry: *pointer_capture.Entry) void {
    const pending = captureNode(entry.pending) orelse {
        entry.pending = null;
        return;
    };
    if (!isConnected(pending)) entry.pending = null;
}

/// The next event of `pointer` is `target`'s: it hears of the pointer's coming
/// first, and what the pointer was over of its going (3.1.3). A mouse and a pen
/// are followed from page to page (`moveOver`); a finger is over something while
/// it is down, and the page in which it went down hears of it alone.
fn goOver(pointer: *Pointer, target: *Instance, modifiers: Modifiers) void {
    if (pointer.pointer_type != .touch) return if (pointer.locked() == null) moveOver(pointer, target, modifiers);
    const from = liveTarget(pointer.touch_over);
    if (from == target) return;
    pointer.touch_over = Weak.of(target);
    firePointerBoundaries(pointer, from, target, modifiers, false);
}

/// The node a capture target `ref` names, while it is allocated and its
/// document has not gone (`inFullyActiveDocument`).
fn captureNode(ref: ?pointer_capture.Ref) ?*Instance {
    return inFullyActiveDocument(pointer_capture.get(ref) orelse return null);
}

/// `pointer`'s capture target override, if it is set (and still names an
/// object); `near` finds its traversable.
fn capturedTarget(pointer: *const Pointer, near: *Instance) ?*Instance {
    if (pointer.slider) |held| if (held.slider.get()) |slider| if (isReachable(slider)) return slider;
    const entry = pointerEntry(pointer, near) orelse return null;
    return captureNode(entry.override);
}

/// `pointer`'s capture target override, else `target`.
fn capturedOr(pointer: *const Pointer, target: *Instance) *Instance {
    return capturedTarget(pointer, target) orelse target;
}

/// 3.1.3 "Firing events using the PointerEvent interface", for a
/// pointerdown, pointermove or pointerup of `pointer` whose hit test found
/// `hit`: process pending pointer capture, then "determine the target" - the
/// pointer capture target override if set, else `hit` - and set the
/// pointer's active document to the target's node document, and its active
/// buttons state, which a listener of a capture event is asked by already
/// (8.2, step 5: a button that is up captures nothing).
fn pointerEventTarget(pointer: *Pointer, hit: *Instance, modifiers: Modifiers, sets_active_document: bool) *Instance {
    if (pointerEntry(pointer, hit)) |entry| entry.buttons_active = pointer.buttons != 0 or (pointer.pointer_type == .touch and pointer.in_contact);
    const there = Weak.of(hit);
    const changed = processPendingPointerCapture(pointer, hit, modifiers);
    // (Of a press and a release `hit` is what the pointer was over, which a capture may have been.)
    const around = if (changed and pointer.pointer_type != .touch) liveTarget(pointer.under) orelse hit else hit;
    const target = capturedOr(pointer, if (isConnected(around)) around else hit);
    if (changed or pointer.pointer_type == .touch) if (target != hit or there.get() != null) goOver(pointer, target, modifiers);
    if (sets_active_document) if (pointerEntry(pointer, target)) |entry| if (nodeDocument(target)) |document| {
        entry.active_document = pointer_capture.refOf(document);
    };
    return target;
}

/// 8.5 "Implicit release of pointer capture", after `pointer`'s pointerup
/// or pointercancel at `target`. Whether it had one.
fn implicitlyReleaseCapture(pointer: *Pointer, target: *Instance, modifiers: Modifiers) bool {
    const entry = pointerEntry(pointer, target) orelse return false;
    entry.pending = null;
    entry.buttons_active = false;
    return processPendingPointerCapture(pointer, target, modifiers);
}

/// The input device behind `pointer` is gone (the embedder ends its input
/// session): it is no active pointer of the traversable it was acting on
/// any more, and holds no capture there. No event fires.
pub fn pointerGone(pointer: *Pointer) void {
    still_pointer.gone(pointer);
    // A drag in progress ends with its device, without events.
    drag_and_drop.abandon(pointer);
    pointer.drag_press = null;
    pointer.slider = null;
    if (pointer.arrow) |held| held.drop();
    pointer.arrow = null;
    pointer.corner = null;
    pointer.selecting = null;
    pointer.opening = null;
    const near = liveTarget(pointer.touch_start) orelse liveTarget(pointer.touch_hit) orelse liveTarget(pointer.hit) orelse return;
    const pointers = activePointersOf(near) orelse return;
    if (pointer.pointer_type == .mouse) {
        if (pointer_capture.find(pointers, pointer.pointer_id)) |entry| {
            entry.pending = null;
            entry.override = null;
            entry.buttons_active = false;
        }
        return;
    }
    pointer_capture.deactivate(pointers, pointer.pointer_id);
}

// ============================================================================
// Touch (Touch Events; Pointer Events for a pointer that does not hover)
// ============================================================================

/// Deliver one touch frame: every touch point of a touch screen, each with
/// its change since the last frame (`Pointer.touch_change`, and for a
/// pressed or moved point the element under it, `Pointer.touch_hit`) - one
/// platform touch event, as Blink receives a WebTouchEvent. For each changed
/// point, its pointer events (Pointer Events: a touch does not hover, so its
/// boundary events come with contact - pointerover and pointerenter before
/// pointerdown, pointerout and pointerleave after pointerup; and it is
/// implicitly captured to the element it went down on, 8.4); then the touch
/// events (Touch Events: one per kind of change and target, its
/// changedTouches the points changed so, touches every point in contact,
/// targetTouches those that started on that target); then, for a single
/// contact that went down and came up where it started with no touch event
/// canceled, the tap's mouse events and click (Touch Events, "Interaction
/// with Mouse Events and click": mousemove, mousedown, mouseup, click).
///
/// The order is Blink's (PointerEventManager::HandleTouchEvents fires the
/// frame's pointer events, then TouchEventManager the touch events, then
/// GestureManager::HandleGestureTap the mouse events), and Gecko's for a
/// touch screen. Golden rule 2: Chrome and Firefox fire touch events for
/// WebDriver touch input, Safari does not ship Touch Events on its desktop
/// (shadow-dom/touch-event-retargeting-leak.html: 1/1, 1/1, 0/1 at wpt.fyi
/// 2358bd4835); Crane exposes the touch event APIs (ontouchstart, the
/// TouchEvent interface).
///
/// Stated deviation: no long-press gesture - a contact of any length that
/// lifts where it went down is a tap (Blink and Gecko make a long press a
/// contextmenu and no click).
pub fn touchFrame(points: []const *Pointer, modifiers: Modifiers) void {
    // One touch frame, one platform event: the task of the first contact
    // that is over an element.
    var target: ?*Instance = null;
    for (points) |point| {
        target = underPointer(point);
        if (target != null) break;
    }
    const task = beginInputTask(target);
    defer dom.script_timing.endDocumentTask(task);
    // A frame where a contact begins or ends carries touchstart or
    // touchend: user input; one that only moves does not.
    const starts_or_ends = for (points) |point| {
        if (point.touch_change == .pressed or point.touch_change == .released) break true;
    } else false;
    const handling = if (starts_or_ends) beginHandlingUserInput(target) else user_activation.HandlingUserInput{};
    defer handling.end();
    touchFrameSteps(points, modifiers);
}

fn touchFrameSteps(points: []const *Pointer, modifiers: Modifiers) void {
    // Pointer events, point by point.
    for (points) |point| switch (point.touch_change) {
        .stationary => {},
        .pressed => touchPressed(point, modifiers),
        .moved => touchMoved(point, modifiers),
        .released => touchLifted(point, modifiers, false),
        .cancelled => touchLifted(point, modifiers, true),
    };
    // Touch Events: "Gestures involving ... multi-touch interactions - with
    // two or more active touch points - will usually only generate touch
    // events": a frame with more than one point in play makes none of them
    // a tap.
    var in_play: usize = 0;
    for (points) |point| {
        if (point.in_contact or point.touch_change != .stationary) in_play += 1;
    }
    if (in_play > 1) for (points) |point| {
        if (point.in_contact or point.touch_change != .stationary) {
            point.not_a_tap = true;
            // Nor a scroll that has not begun: the page may make a pinch of it.
            point.pan.leaveToThePage();
        }
    };
    // Touch events, by kind of change.
    for (points) |point| point.touch_canceled = false;
    fireTouchEvents(points, .pressed, "touchstart", modifiers);
    for (points) |point| if (point.touch_change == .pressed) holdSlider(point);
    fireTouchEvents(points, .moved, "touchmove", modifiers);
    for (points) |point| if (point.touch_change == .moved) followFinger(point, modifiers);
    fireTouchEvents(points, .released, "touchend", modifiers);
    fireTouchEvents(points, .cancelled, "touchcancel", modifiers);
    for (points) |point| if (point.touch_change == .released or point.touch_change == .cancelled) {
        const held = point.slider orelse continue;
        point.slider = null;
        // A touch that was cancelled commits to no value, nor does a touchend that the page
        // cancels, in Chrome.
        if (point.touch_change == .released and !point.touch_canceled) held.end();
    };
    // A tap: the one contact of its gesture lifted where it went down.
    for (points) |point| {
        if (point.touch_change != .released) continue;
        if (!point.not_a_tap and point.is_primary) tap(point, modifiers);
    }
    // The frame is delivered: a lifted point is out of contact for good.
    for (points) |point| {
        switch (point.touch_change) {
            .released, .cancelled => {
                point.touch_start = null;
                point.not_a_tap = false;
                point.compatibility_suppressed = false;
                point.pan.ends();
                point.pan = .{};
            },
            else => {},
        }
        point.touch_change = .stationary;
    }
}

fn touchPressed(point: *Pointer, modifiers: Modifiers) void {
    // Nothing of a document that has gone can be touched (as `pointerMove`
    // says of the mouse).
    const target = liveTarget(point.touch_hit) orelse return;
    noteDiscreteInput(target);
    if (!isConnected(target)) return;
    const pointers = activePointersOf(target) orelse return;
    // A contact that went with its document is no active pointer.
    pointer_capture.dropContactsOfGoneDocuments(pointers);
    // 3.1.2: primary when no other touch is in contact; a second contact
    // makes every contact of the gesture no tap.
    point.is_primary = pointer_capture.wouldBePrimary(pointers, point.pointer_id, .touch);
    const entry = pointer_capture.activate(pointers, point.pointer_id, .touch) orelse return;
    point.in_contact = true;
    point.buttons = 1;
    point.touch_start = Weak.of(target);
    point.press_position = point.position;
    point.not_a_tap = !point.is_primary;
    point.pan.ends();
    point.pan = .begin(target, point.point);
    entry.buttons_active = true;
    if (nodeDocument(target)) |document| {
        entry.active_document = pointer_capture.refOf(document);
        dom.pointer_states.set(document, .pointed, target);
        focus.noteInputModality(document, true);
    }
    // A touch does not hover: it enters its target as it touches it.
    point.touch_over = null;
    _ = processPendingPointerCapture(point, target, modifiers);
    goOver(point, target, modifiers);
    // A listener of the boundary events ended the document (it removed or
    // navigated its frame): the contact went with it
    // (`inFullyActiveDocument`).
    if (inFullyActiveDocument(target) == null) return;
    // 3.1.3 / 8.4: a direct manipulation device's pointerdown implicitly
    // captures the pointer to its target, "just before the invocation of
    // any pointerdown listeners" - so hasPointerCapture() is true in them,
    // and gotpointercapture fires before its next event.
    if (isConnected(target)) if (pointerEntry(point, target)) |current| {
        current.pending = pointer_capture.refOf(target);
    };
    // 4.1.3.1: canceling pointerdown prevents the compatibility mouse
    // events; the click still comes (Blink's GestureManager drops a tap's
    // mouse events, not its click, after a canceled pointerdown).
    point.compatibility_suppressed = !firePointerEventOnly(target, "pointerdown", point, modifiers, 0, 0, null);
}

/// Whether a contact has gone too far from where it went down to be a tap: a swipe
/// over one large element is no click on it.
fn leftSlop(point: *const Pointer) bool {
    const from = (point.press_position orelse return false).point() orelse return false;
    const by = (point.point orelse return false).minus(from);
    return std.math.hypot(by.x, by.y) > touch_pan.slop;
}

/// The default action of a touchstart on a slider (forms/range_control.zig): the finger holds
/// it until it lifts, and makes no click on it, in Chrome and Firefox (GitHub #1083).
fn holdSlider(point: *Pointer) void {
    if (point.touch_canceled) return;
    point.slider = range_control.pressed(liveTarget(point.touch_start) orelse return, point.point) orelse return;
    point.not_a_tap = true;
}

/// The page has heard of the move of `point`, or need not: what it scrolls, or slides. Where
/// the user agent takes the gesture now, the pointer's events end first (Pointer Events 4, 7.1).
fn followFinger(point: *Pointer, modifiers: Modifiers) void {
    const at = point.point orelse return;
    if (liveTarget(point.touch_start)) |start| if (nodeDocument(start)) |document| {
        if (point.pan.takes(document, start, at, point.slider != null)) endTouchPointer(point, start, modifiers, true);
    };
    switch (point.pan.state) {
        // What it went down on may be gone by now.
        .scrolls => point.pan.scroll(at),
        .the_pages => if (point.slider) |held| if (!point.touch_canceled) held.move(at),
        .open, .kept => {},
    }
}

/// `hit`, or what is at the point of `point` since it has left the page.
fn stillThere(point: *const Pointer, hit: *Instance) ?*Instance {
    if (isConnected(hit)) return hit;
    return pointer_point.elementAt(focus.topLevelDocumentOf(nodeDocument(hit) orelse return null), point.point orelse return null);
}

fn touchMoved(point: *Pointer, modifiers: Modifiers) void {
    if (!point.in_contact) return;
    const start = liveTarget(point.touch_start);
    const hit = stillThere(point, liveTarget(point.touch_hit) orelse start orelse return) orelse return;
    // Leaving the element it went down on makes it no tap, and so does going far.
    if (start == null or hit != start.? or leftSlop(point)) point.not_a_tap = true;
    // It scrolls, and its pointer events are over.
    if (point.pan.state == .scrolls) return;
    const target = pointerEventTarget(point, hit, modifiers, true);
    if (!isReachable(target)) return;
    point.takeMovement();
    defer point.movement = .{ 0, 0 };
    const heard = rawUpdate(target, point, modifiers, -1) orelse return;
    if (isReachable(heard)) _ = firePointerEventOnly(heard, "pointermove", point, modifiers, -1, 0, null);
}

fn touchLifted(point: *Pointer, modifiers: Modifiers, cancelled: bool) void {
    if (!point.in_contact) return;
    if (liveTarget(point.touch_hit) orelse liveTarget(point.touch_start)) |touched| noteDiscreteInput(touched);
    const start = liveTarget(point.touch_start);
    const hit = liveTarget(point.touch_hit) orelse start orelse {
        point.in_contact = false;
        point.buttons = 0;
        return;
    };
    if (leftSlop(point)) point.not_a_tap = true;
    if (point.pan.state != .scrolls) endTouchPointer(point, stillThere(point, hit) orelse hit, modifiers, cancelled);
    point.buttons = 0;
    point.in_contact = false;
}

/// The pointer events of a contact over `hit` end: it lifts, or (`cancelled`) the user agent takes
/// it. The contact stands in the touch events until it lifts.
fn endTouchPointer(point: *Pointer, hit: *Instance, modifiers: Modifiers, cancelled: bool) void {
    // Out of the active buttons state before its pointerup fires: a
    // setPointerCapture() in a pointerup listener does nothing (8.2 step 5).
    point.buttons = 0;
    point.in_contact = false;
    defer point.in_contact = true;
    const target = pointerEventTarget(point, hit, modifiers, !cancelled);
    if (nodeDocument(target)) |document| dom.pointer_states.set(document, .pointed, null);
    if (cancelled) {
        // 3.1.3.3 "suppress a pointer event stream": pointercancel,
        // pointerout, pointerleave, and the implicit release.
        point.not_a_tap = true;
        _ = firePointerEventOnly(target, "pointercancel", point, modifiers, -1, 0, null);
    } else {
        // HTML 6.4.2: "pointerup, provided the event's pointerType is not
        // mouse" - a touch's - is activation-triggering.
        if (nodeDocument(target)) |document| user_activation.notifyActivation(document);
        _ = firePointerEventOnly(target, "pointerup", point, modifiers, 0, 0, null);
    }
    // 8.5: the implicit release right after pointerup or pointercancel.
    _ = implicitlyReleaseCapture(point, target, modifiers);
    // A touch does not hover: it leaves as it lifts.
    point.touch_over = null;
    if (isReachable(target)) firePointerBoundaries(point, target, null, modifiers, false);
    if (activePointersOf(target)) |pointers| pointer_capture.deactivate(pointers, point.pointer_id);
}

/// The touch events for the points of `points` whose change is `change`:
/// one TouchEvent named `event_type` per target those points started on.
fn fireTouchEvents(points: []const *Pointer, change: TouchChange, comptime event_type: []const u8, modifiers: Modifiers) void {
    var done: [16]*Instance = undefined;
    var done_count: usize = 0;
    for (points) |point| {
        if (point.touch_change != change) continue;
        const target = liveTarget(point.touch_start) orelse continue;
        if (change == .moved and !point.pan.tellsOf(point.point)) continue;
        if (std.mem.indexOfScalar(*Instance, done[0..done_count], target) != null) continue;
        if (done_count < done.len) {
            done[done_count] = target;
            done_count += 1;
        }
        if (!isConnected(target)) continue;
        if (!fireTouchEvent(target, event_type, points, change, modifiers)) {
            // Touch Events: a canceled touchstart, touchmove or touchend
            // prevents "any mouse event that would be a consequential result
            // of the prevented touch event" - the tap's mouse events and
            // click. And the scroll: for good with a touchstart, until the
            // next move with a touchmove.
            for (points) |other| {
                if (other.touch_change != change) continue;
                const other_target = liveTarget(other.touch_start) orelse continue;
                if (other_target != target) continue;
                other.not_a_tap = true;
                other.touch_canceled = true;
                switch (change) {
                    .pressed => other.pan.leaveToThePage(),
                    .moved => other.pan.canceled(other.point),
                    else => {},
                }
            }
        }
    }
}

/// Fire one TouchEvent named `event_type` at `target`: changedTouches the
/// points changed by `change`, wherever they started ("every point of contact
/// which contributed to the event"; Chrome 160, whose event at each of two
/// elements names both), touches every point still in contact, targetTouches
/// those of touches that started on `target`. A contact with another document is
/// none of this one's: its element is not told of (Blink's TouchEventManager
/// keeps a sequence to one document). Whether it was not canceled.
fn fireTouchEvent(target: *Instance, comptime event_type: []const u8, points: []const *Pointer, change: TouchChange, modifiers: Modifiers) bool {
    const allocator = target.ctx.allocator;
    var touches: std.ArrayList(*Instance) = .empty;
    defer touches.deinit(allocator);
    var target_touches: std.ArrayList(*Instance) = .empty;
    defer target_touches.deinit(allocator);
    var changed: std.ArrayList(*Instance) = .empty;
    defer changed.deinit(allocator);
    // Each point's Touch, made once for this event; freed below unless
    // script kept one.
    var made: std.ArrayList(struct { touch: *Instance, generation: u64 }) = .empty;
    defer {
        for (made.items) |m| m.touch.releaseIfUnwrapped(m.generation);
        made.deinit(allocator);
    }
    for (points) |point| {
        const start = liveTarget(point.touch_start) orelse continue;
        if (nodeDocument(start) != nodeDocument(target)) continue;
        const lifted = point.touch_change == .released or point.touch_change == .cancelled;
        const in_list = point.in_contact or point.touch_change == change;
        if (!in_list) continue;
        const touch = makeTouch(point, start) orelse continue;
        made.append(allocator, .{ .touch = touch, .generation = runtime.SlabAllocator.generationOf(touch) }) catch {
            touch.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(touch));
            continue;
        };
        if (point.touch_change == change) changed.append(allocator, touch) catch {};
        // touchend and touchcancel: "must not be included in the touches
        // and targetTouches attributes".
        if (lifted) continue;
        touches.append(allocator, touch) catch {};
        if (start == target) target_touches.append(allocator, touch) catch {};
    }
    // Not once the gesture has been decided (touch_pan.zig).
    const cancelable = change != .cancelled and mayBeCanceled(target, event_type) and for (points) |point| {
        if (point.touch_change == change and liveTarget(point.touch_start) == target and !point.pan.isCancelable()) break false;
    } else true;
    const init: dictionaries.TouchEventInit = .{
        .base = .{
            .base = .{
                .base = .{ .bubbles = true, .cancelable = cancelable, .composed = true },
                .view = viewOf(target),
                .detail = 0,
            },
            .ctrlKey = modifiers.ctrl,
            .shiftKey = modifiers.shift,
            .altKey = modifiers.alt,
            .metaKey = modifiers.meta,
        },
        .touches = touches.items,
        .targetTouches = target_touches.items,
        .changedTouches = changed.items,
    };
    // HTML 6.4.2: touchend is an activation-triggering input event.
    if (comptime std.mem.eql(u8, event_type, "touchend")) {
        if (nodeDocument(target)) |document| user_activation.notifyActivation(document);
    }
    const event = interfaces.TouchEvent.call_constructor(target.ctx, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.TouchEventInit).passed(init)) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        return true;
    };
    return dispatch(target, event);
}

/// A Touch for `point`, which started on `start`, in `start`'s realm.
fn makeTouch(point: *const Pointer, start: *Instance) ?*Instance {
    const tilt = point.tilt();
    const at: Coordinates = .of(point, start);
    const client: [2]f64 = .{ @floor(at.client[0]), @floor(at.client[1]) };
    const window = viewOf(start);
    return interfaces.Touch.call_constructor(start.ctx, .{
        .identifier = point.touch_identifier orelse point.pointer_id,
        .target = start,
        .clientX = client[0],
        .clientY = client[1],
        .screenX = @floor(at.screen[0]),
        .screenY = @floor(at.screen[1]),
        .pageX = client[0] + if (window) |w| interfaces.Window.get_scrollX(w) catch 0 else 0,
        .pageY = client[1] + if (window) |w| interfaces.Window.get_scrollY(w) catch 0 else 0,
        .radiusX = @as(f32, @floatCast(point.width / 2)),
        .radiusY = @as(f32, @floatCast(point.height / 2)),
        .rotationAngle = point.rotation_angle,
        .force = point.pressure orelse if (point.in_contact) 0.5 else 0,
        .altitudeAngle = tilt.altitude,
        .azimuthAngle = tilt.azimuth,
        .touchType = ._direct_,
    }) catch |err| {
        log.debug("touch not made: {}", .{err});
        return null;
    };
}

/// Touch Events, "Interaction with Mouse Events and click": a tap's mouse
/// events at the element under the lifted point - mousemove (after the
/// boundary events of the mouse the page saw last moving there, Pointer
/// Events 10.1), mousedown and its default actions, mouseup and its, and
/// click (a PointerEvent of the touch, Pointer Events 3.3.12) at the target
/// its captured pointerup had.
fn tap(point: *Pointer, modifiers: Modifiers) void {
    const target = stillThere(point, liveTarget(point.touch_start) orelse return) orelse return;
    if (point.compatibility_suppressed) {
        _ = firePointerEventOnly(target, "click", point, modifiers, 0, 1, null);
        return;
    }
    legacyMouseMoveTo(point, target, modifiers);
    if (!isReachable(target)) return;
    _ = fireMouseEvent(target, "mousemove", modifiers, 0, point, 0, null);
    if (!isReachable(target)) return;
    // HTML 6.4.2: mousedown is activation-triggering.
    if (nodeDocument(target)) |document| user_activation.notifyActivation(document);
    // The touch is up; the mouse it stands for goes down now.
    point.buttons = 1;
    const pressed = fireMouseEvent(target, "mousedown", modifiers, 0, point, 1, null);
    point.buttons = 0;
    if (pressed) mousedownDefaults(null, target, 0, modifiers, point);
    const selecting = point.selecting;
    point.selecting = null;
    if (!isReachable(target)) return;
    if (fireMouseEvent(target, "mouseup", modifiers, 0, point, 1, null)) {
        if (isReachable(target)) select_picker.mouseUp(target, 0);
        // What was chosen in a list box (the rest is over for a tap: `mousedownDefaults`).
        if (selecting) |held| if (held == .rows) held.rows.released();
    }
    if (!isReachable(target)) return;
    _ = firePointerEventOnly(target, "click", point, modifiers, 0, 1, null);
}

/// Pointer Events 10.1, "Tracking the effective position of the legacy mouse
/// pointer", for a tap's mouse events: the mouse boundary events of a mouse
/// moving from where the touch's last tap left it to `target` - mouseout and
/// mouseleave at the old element, mouseover and mouseenter at the new, enter
/// and leave stopping at their deepest common ancestor.
fn legacyMouseMoveTo(point: *Pointer, target: *Instance, modifiers: Modifiers) void {
    // The element of a document that has gone is forgotten: the mouse
    // enters `target` from nowhere (`Pointer.currentTarget`).
    const previous = liveTarget(point.legacy_mouse);
    point.legacy_mouse = Weak.of(target);
    if (previous == target) return;
    const old: ?*Instance = if (previous) |element| (if (isConnected(element)) element else null) else null;
    var way: Boundaries = .{};
    defer way.deinit();
    way.between(old, target);
    if (old) |element| {
        _ = fireMouseEvent(element, "mouseout", modifiers, 0, point, 0, target);
        for (way.left()) |each| _ = fireMouseEvent(each, "mouseleave", modifiers, 0, point, 0, target);
    }
    if (!isReachable(target)) return;
    _ = fireMouseEvent(target, "mouseover", modifiers, 0, point, 0, old);
    var entered = std.mem.reverseIterator(way.entered());
    while (entered.next()) |each| _ = fireMouseEvent(each, "mouseenter", modifiers, 0, point, 0, old);
}

// ============================================================================
// Keyboards
// ============================================================================

/// A key, as its KeyboardEvents report it.
pub const Key = struct {
    /// The `key` attribute: a character, or a named key ("Enter").
    key: []const u8,
    code: []const u8 = "",
    location: u32 = 0,
    /// The legacy keyCode for keydown and keyup.
    key_code: u32 = 0,
    /// The character the key produces, if any (keypress and text input).
    text: ?[]const u8 = null,
    repeat: bool = false,
    /// What the key does in the editor, where the platform says so and not the page's
    /// table of keys (editor_command.zig).
    commands: []const EditorCommand = &.{},
};

/// A keyboard's state, owned by the embedder.
pub const Keyboard = struct {
    /// The element a Space keydown armed for keyboard activation: its keyup
    /// clicks it (Blink's HTMLButtonElement / checkbox handling).
    space_armed: ?Weak = null,
    /// The Esc key held while a fullscreen keyboard lock is active
    /// (Fullscreen 6: a long press exits; html.fullscreen.escapeKey).
    escape_hold: fullscreen.EscapeHold = .{},
    /// The Esc key that is down ended a pointer lock: the page hears neither of
    /// its press nor of its release.
    escape_unlocks: bool = false,
    /// The column that the up and down arrows go on in, over a line that is
    /// shorter: the one that the first of them came from, as long as the caret is
    /// where the last one has put it.
    column: ?struct { field: Weak, caret: u32, at: u32 } = null,
};

/// HTML "when a key event is to be routed in a top-level traversable":
/// the DOM anchor of the currently focused area of the top-level traversable
/// `document` is in, the body element or document element standing for a
/// Document. Step 2 asserts the traversable has system focus ("key events
/// are only routed to top-level traversables that have system focus"): the
/// host that sends a key press to a tab routes it there, focused or not, so
/// the area is the one the tab designates (html.focus.designatedFocusedArea)
/// - its currently focused area whenever it has system focus.
pub fn keyTarget(document: *Instance) ?*Instance {
    const area = focus.designatedFocusedArea(document);
    if (isElement(area)) return area;
    return bodyOrDocumentElement(area);
}

fn keyboardInit(target: *Instance, key: Key, modifiers: Modifiers, key_code: u32, char_code: u32) dictionaries.KeyboardEventInit {
    return .{
        .base = .{
            .base = .{
                .base = .{ .bubbles = true, .cancelable = true, .composed = true },
                .view = viewOf(target),
                .which = if (key_code != 0) key_code else char_code,
            },
            .ctrlKey = modifiers.ctrl,
            .shiftKey = modifiers.shift,
            .altKey = modifiers.alt,
            .metaKey = modifiers.meta,
        },
        .key = runtime.DOMString.initInterned(key.key),
        .code = runtime.DOMString.initInterned(key.code),
        .location = key.location,
        .repeat = key.repeat,
        .isComposing = false,
        .charCode = char_code,
        .keyCode = key_code,
    };
}

fn fireKeyboardEvent(target: *Instance, comptime event_type: []const u8, key: Key, modifiers: Modifiers, key_code: u32, char_code: u32) bool {
    const init = keyboardInit(target, key, modifiers, key_code, char_code);
    const event = interfaces.KeyboardEvent.call_constructor(target.ctx, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.KeyboardEventInit).passed(init)) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        return true;
    };
    return dispatch(target, event);
}

/// The first code point of `text`.
fn firstCodePoint(text: []const u8) u32 {
    var points = infra.wtf8.codePoints(text);
    return points.next() orelse 0;
}

fn isKey(key: Key, comptime name: []const u8) bool {
    return std.mem.eql(u8, key.key, name);
}

/// Press `key` with the focus in the top-level traversable `document` is
/// in: keydown, keypress for a key that produces a character (or Enter),
/// and the default action.
pub fn keyDown(keyboard: *Keyboard, document: *Instance, key: Key, modifiers: Modifiers) void {
    const task = if (isFullyActive(document)) beginInputTask(keyTarget(document)) else null;
    defer dom.script_timing.endDocumentTask(task);
    const handling = if (isFullyActive(document) and keyIsUserInput(key)) beginHandlingUserInput(keyTarget(document)) else user_activation.HandlingUserInput{};
    defer handling.end();
    keyDownSteps(keyboard, document, key, modifiers);
}

/// Whether `key`'s events are user input (GitHub #560): not Escape, not a
/// modifier alone - Gecko's WidgetKeyboardEvent::CanTreatAsUserInput
/// (widget/TextEvents.h, FIREFOX_161_0_1_RELEASE), "so that popups can't
/// be opened ... at unexpected time"; HTML 6.4.2 likewise leaves the Esc key
/// out of its activation-triggering keydown.
fn keyIsUserInput(key: Key) bool {
    const not_input = [_][]const u8{
        "Escape",  "Alt",   "AltGraph", "CapsLock",   "Control", "Fn",    "FnLock",     "Meta",
        "NumLock", "Shift", "Symbol",   "SymbolLock", "Hyper",   "Super", "ScrollLock",
    };
    inline for (not_input) |name| if (isKey(key, name)) return false;
    return true;
}

fn keyDownSteps(keyboard: *Keyboard, document: *Instance, key: Key, modifiers: Modifiers) void {
    // A document that is not fully active is in no top-level traversable
    // (HTML 7.3.1: a document's node navigable is the navigable whose active
    // document it is, or null), so no key is routed for it: nothing
    // happens. An embedder that still names one - the WPT runner holds its
    // key document weakly across a navigation - pressed the key in whatever
    // was left of that document's realm (`Pointer.currentTarget` says what
    // that read; tests/html/tl1_key_to_dead_document_test.zig).
    if (!isFullyActive(document)) return;
    noteDiscreteInput(document);
    const target = keyTarget(document) orelse return;
    // HTML 6.10.1: on desktop platforms Esc is a close request, "the key
    // being pressed down" - targeted at the document the key goes to. Its
    // close request steps: step 1 (a fullscreen element ends it before any
    // event), step 3 fires "the single keydown event" below, step 5 returns
    // when it was canceled, and steps 6-9 process the close watchers as the
    // keydown's default action (Blink: KeyboardEventManager::
    // DefaultKeyboardEventHandler -> the window's CloseWatcherStack).
    const escape = isKey(key, "Escape");
    // Pointer Lock 2: "The ESC key is the recommended default unlock gesture",
    // which is the user agent's and not the page's (Chrome's
    // ExclusiveAccessManager takes the press, Gecko's PresShell the press and
    // the release).
    if (escape and !key.repeat) {
        keyboard.escape_unlocks = pointer_lock.escape(document);
        // One press leaves fullscreen too, as in Chrome.
        if (keyboard.escape_unlocks) if (nodeDocument(target)) |d| {
            _ = close_watchers.closeRequestEndsInFullscreen(d);
        };
    }
    if (escape and keyboard.escape_unlocks) return;
    var close_request_document = if (escape) nodeDocument(target) else null;
    if (close_request_document) |d| {
        // Fullscreen 6: while a keyboard lock is active the Esc key is no
        // close request - the page gets it - until it is held for the long
        // press, which exits fullscreen (html.fullscreen.escapeKey). Either
        // way the keydown is still fired below.
        switch (fullscreen.escapeKey(&keyboard.escape_hold, d, if (key.repeat) .repeat else .down)) {
            .locked, .exited => close_request_document = null,
            .not_locked => if (close_watchers.closeRequestEndsInFullscreen(d)) return,
        }
    } else {
        // Another key ends an Esc press's hold (Gecko's
        // PresShell::CleanupFullscreenState for any other key).
        keyboard.escape_hold = .{};
    }
    // HTML 6.4.2: keydown is an activation-triggering input event, "provided
    // the key is neither the Esc key nor a shortcut key reserved by the user
    // agent".
    if (!escape) {
        if (nodeDocument(target)) |d| user_activation.notifyActivation(d);
    }
    // Selectors 4 section 9.4 leaves focus-visible to a UA heuristic.
    // Ctrl/Alt/Meta shortcuts preserve pointer modality; Shift alone does
    // not (Blink KeyboardEventManager::KeyEvent, 97f9cf6fa75f :355-359;
    // wpt.fyi focus-visible-012, ffc4686d11: Chrome/Firefox/Safari 1/1).
    if (!modifiers.ctrl and !modifiers.alt and !modifiers.meta) {
        if (nodeDocument(target)) |d| focus.noteInputModality(d, false);
    }
    // HTML 6.7: a key pressed with the access key combination triggers the
    // command of the element whose assigned access key it is - before the
    // keydown is dispatched, and then the key does nothing else (Blink
    // KeyboardEventManager::KeyEvent, WebKit EventHandler::internalKeyEvent:
    // `matchedAnAccessKey`).
    const access_key_matched = !escape and access_keys.isAccessKeyCombination(modifiers) and
        if (nodeDocument(target)) |d| access_keys.handle(d, key.key, modifiers) else false;
    if (!fireKeyboardEvent(target, "keydown", key, modifiers, key.key_code, 0)) {
        // A cancelled keydown has no default action, and disarms Space.
        keyboard.space_armed = null;
        return;
    }
    if (access_key_matched) return;
    // What is typed for a search goes first, then what the field is in (Chrome 160, Firefox 162 and Safari 27.3 in the same order).
    if (escape) if (keyTarget(document)) |field| if (emptySearchField(field)) return;
    // The close request steps 6-9: the keydown was not canceled. A close
    // watcher that closed something consumed the key.
    if (close_request_document) |d| if (close_watchers.closeRequestSteps(d)) return;
    // The key may have moved the focus: the default action is the focused
    // element's now.
    const focused = keyTarget(document) orelse return;
    if (select_picker.keyDown(focused, key.key, modifiers.ctrl or modifiers.alt or modifiers.meta)) return;
    if (runEditorCommands(keyboard, focused, key.commands)) return;
    const produces_character = key.text != null and !modifiers.ctrl and !modifiers.meta;
    if (produces_character or isKey(key, "Enter")) {
        const char_code: u32 = if (key.text) |t| firstCodePoint(t) else 13;
        // keypress's keyCode is its charCode, as in every browser.
        if (!fireKeyboardEvent(focused, "keypress", key, modifiers, char_code, char_code)) return;
        // Typeahead is a printable-keypress default. Script can cancel it;
        // Ctrl/Alt/Meta shortcuts never enter the select's prefix session.
        if (produces_character and !modifiers.alt) {
            if (isKey(key, " ") and select_keys.space(focused, false)) return;
            if (select_picker.typeAhead(focused, key.text.?)) return;
        }
    }
    // Space clicks what it was pressed on, at its release: an element that has
    // got the focus from its keydown is not that (Chrome, Firefox and Safari:
    // uievents/order-of-events/focus-events/focus-management-expectations.html).
    if (focused != target and isKey(key, " ") and isKeyboardActivatable(focused)) return;
    defaultKeyDownAction(keyboard, focused, key, modifiers);
}

/// Run the editor's commands that came with a key: whether the first of them was
/// carried out, and the key does nothing else then. One that is not ends them, as in
/// Blink (WebFrameWidgetImpl::HandleCurrentKeyboardEvent).
fn runEditorCommands(keyboard: *Keyboard, target: *Instance, commands: []const EditorCommand) bool {
    for (commands, 0..) |command, n| if (!runEditorCommand(keyboard, target, command)) return n > 0;
    return commands.len > 0;
}

fn runEditorCommand(keyboard: *Keyboard, target: *Instance, command: EditorCommand) bool {
    const execcommand = @import("execcommand/root.zig");
    const clipboard = @import("execcommand/clipboard.zig");
    switch (command.does) {
        .copy => clipboard.byKey(target, .copy),
        .cut => clipboard.byKey(target, .cut),
        .paste => clipboard.byKey(target, .paste),
        .undo, .redo => return execcommand.historyByKey(target, command.does == .redo),
        else => {
            const kind = textControlKind(target);
            if (kind != .none) return runInField(keyboard, target, kind, command);
            if (command.does == .select_all) {
                execcommand.selectAllByKey(target);
                return true;
            }
            if (!execcommand.isEditableTarget(target)) return false;
            switch (command.does) {
                .move_character => _ = moveSelectionByKey(target, command.forward, command.extend, if (command.by_side) .{ .to_side = "character" } else .{ .by = "character" }),
                .move_word => _ = moveSelectionByKey(target, command.forward, command.extend, if (command.by_side) .{ .to_side = "word" } else .{ .by = "word" }),
                .move_line => _ = moveSelectionByKey(target, command.forward, command.extend, .{ .by = "line" }),
                .move_to_line_edge => _ = moveSelectionByKey(target, command.forward, command.extend, if (command.by_side) .{ .to_side = "lineboundary" } else .{ .by = "lineboundary" }),
                .move_to_text_edge => _ = moveSelectionByKey(target, command.forward, command.extend, .{ .by = "documentboundary" }),
                .delete_character => execcommand.deleteByKey(target, if (command.forward) .forward_delete else .delete),
                .delete_word => execcommand.deleteWordByKey(target, command.forward),
                .select_all, .undo, .redo, .copy, .cut, .paste => invariant.fail(@src(), "these returned above"),
            }
        },
    }
    return true;
}

/// `command` in the field `target`.
fn runInField(keyboard: *Keyboard, target: *Instance, kind: TextControl, command: EditorCommand) bool {
    switch (command.does) {
        .move_character => moveTextControlByCharacter(target, .of(command), command.extend),
        .move_word => moveTextControlByWord(target, .of(command), command.extend),
        .move_line => moveTextControlByLines(keyboard, target, if (command.forward) .line_down else .line_up, command.extend),
        .move_to_line_edge => moveTextControlByLines(keyboard, target, if (if (command.by_side) isToEnd(target, command.forward) else command.forward) .line_end else .line_start, command.extend),
        .move_to_text_edge => moveTextControlByLines(keyboard, target, if (command.forward) .text_end else .text_start, command.extend),
        .select_all => selectWholeField(target),
        .delete_character => if (isMutable(target)) deleteContent(target, kind, if (command.forward) .forward else .backward, .user),
        .delete_word => if (isMutable(target)) deleteContent(target, kind, if (command.forward) .word_forward else .word_backward, .user),
        .undo, .redo, .copy, .cut, .paste => invariant.fail(@src(), "the history's and the clipboard's returned above"),
    }
    return true;
}

/// HTML 4.10.21.2 "Implicit submission", for Enter in `target`. True when
/// `target` is a field that blocks implicit submission of its form owner
/// (Enter is then consumed), whatever the steps did:
/// - the form's default button - its first submit button in tree order -
///   with activation behaviour and not disabled gets a click event fired at
///   it ("must cause the user agent to fire a click event at that default
///   button");
/// - a disabled default button: nothing ("implicit submission must not
///   occur");
/// - no submit button: if the form has more than one field that blocks
///   implicit submission, nothing; otherwise the form is submitted from the
///   form itself with userInvolvement "activation".
/// Crane did none of it (html/semantics/forms/form-submission-0/
/// implicit-submission.optional.html: Chrome 157, Firefox 160 and Safari
/// 27.2 pass the two submitting cases).
fn implicitSubmission(target: *Instance, modifiers: Modifiers) bool {
    if (!submitsByEnter(target)) return false;
    const form = form_associated.formOwner(target) orelse return false;
    var default_button: ?*Instance = null;
    var blocking_fields: usize = 0;
    var held = form_associated.heldBy(form);
    while (held.next()) |control| {
        if (default_button == null and form_associated.isSubmitButton(control)) default_button = control;
        if (blocksImplicitSubmission(control)) blocking_fields += 1;
    }
    if (default_button) |button| {
        if (!form_associated.isDisabled(button)) fireSyntheticClick(button, modifiers);
        return true;
    }
    // (No other control submits a form without a button, in any of the three.)
    if (!blocksImplicitSubmission(target)) return false;
    if (blocking_fields > 1) return true;
    dom.form_submission.submit(form, form, .activation) catch {};
    return true;
}

/// Whether Enter in `target` submits its form, which HTML 4.10.22.2 leaves to the browser. In all three from a field that is typed in, a checkbox and a radio
/// button (GitHub #1691); from a slider and a list box in Chrome 160 and WebKit 27.2 (Firefox 162 does nothing there).
fn submitsByEnter(target: *Instance) bool {
    if (form_associated.isSelect(target)) return select_picker.isListbox(target) and !select_picker.baseAppearance(target);
    return blocksImplicitSubmission(target) or isCheckable(target) or range_control.isSlider(target);
}

/// "A field that blocks implicit submission of a form element is an input
/// element whose form owner is that form element and whose type attribute is
/// in one of the following states: Text, Search, Telephone, URL, Email,
/// Password, Date, Month, Week, Time, Local Date and Time, Number" - the
/// element half; the caller compares the form owner.
fn blocksImplicitSubmission(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [32]u8 = undefined;
    const t = form_associated.inputType(element, &buffer);
    inline for (.{ "text", "search", "tel", "url", "email", "password", "date", "month", "week", "time", "datetime-local", "number" }) |name| {
        if (std.mem.eql(u8, t, name)) return true;
    }
    return false;
}

/// Release `key`: keyup, then Space's keyboard activation.
pub fn keyUp(keyboard: *Keyboard, document: *Instance, key: Key, modifiers: Modifiers) void {
    const task = if (isFullyActive(document)) beginInputTask(keyTarget(document)) else null;
    defer dom.script_timing.endDocumentTask(task);
    const handling = if (isFullyActive(document) and keyIsUserInput(key)) beginHandlingUserInput(keyTarget(document)) else user_activation.HandlingUserInput{};
    defer handling.end();
    keyUpSteps(keyboard, document, key, modifiers);
}

fn keyUpSteps(keyboard: *Keyboard, document: *Instance, key: Key, modifiers: Modifiers) void {
    // As keyDown: no key is routed for a document that is not fully active.
    if (!isFullyActive(document)) return;
    noteDiscreteInput(document);
    if (keyboard.escape_unlocks and isKey(key, "Escape")) {
        keyboard.escape_unlocks = false;
        return;
    }
    const target = keyTarget(document) orelse return;
    // Fullscreen 6: releasing a held Esc key decides its long press too
    // (html.fullscreen.escapeKey), for a platform that sends no repeats.
    if (isKey(key, "Escape")) if (nodeDocument(target)) |d| {
        _ = fullscreen.escapeKey(&keyboard.escape_hold, d, .up);
    };
    const armed = if (keyboard.space_armed) |weak| weak.get() else null;
    if (isKey(key, " ")) keyboard.space_armed = null;
    const released = fireKeyboardEvent(target, "keyup", key, modifiers, key.key_code, 0);
    if (isKey(key, " ")) {
        if (released) if (armed) |element| {
            if (element == target and isConnected(element)) fireSyntheticClick(element, modifiers);
        };
        // Space's release ends the formal activation state its keydown began
        // (Blink KeyboardClickableInputTypeView / BaseCheckableInputType;
        // html/semantics/forms/the-input-element/radio-double-activate-pseudo.html)
        // - whichever key source pressed it.
        if (nodeDocument(target)) |d| dom.pointer_states.set(d, .activated, null);
        if (armed) |element| if (nodeDocument(element)) |d| dom.pointer_states.set(d, .activated, null);
    }
}

/// What a text control's value can be edited through.
const TextControl = enum { none, selection, value_only };

fn textControlKind(element: *Instance) TextControl {
    if (form_associated.isTextArea(element)) return .selection;
    if (!form_associated.isInput(element)) return .none;
    var buffer: [16]u8 = undefined;
    const input_type = form_associated.inputType(element, &buffer);
    const selection_types = [_][]const u8{ "text", "search", "tel", "url", "password" };
    for (selection_types) |t| if (std.mem.eql(u8, input_type, t)) return .selection;
    if (std.mem.eql(u8, input_type, "email") or std.mem.eql(u8, input_type, "number")) return .value_only;
    return .none;
}

/// Whether the user may edit `element`: not disabled, not readonly.
fn isMutable(element: *Instance) bool {
    if (form_associated.isDisabled(element)) return false;
    return !form_associated.hasAttribute(element, "readonly");
}

fn defaultKeyDownAction(keyboard: *Keyboard, target: *Instance, key: Key, modifiers: Modifiers) void {
    if (keyAsksForMenu(@import("platform").identity.navigator_platform.slice(), key, modifiers)) return askForMenuByKey(target);
    // A date and time control has parts, which Tab goes through (GitHub #1077).
    if (date_parts.keyDown(target, key, modifiers)) return;
    // Tab and Shift+Tab: sequential focus navigation (HTML 6.6.5).
    if (isKey(key, "Tab")) {
        const document = nodeDocument(target) orelse return;
        // Moving the focus with Tab ends :active - the formal activation
        // state Space began, and the press of a pointing device still held:
        // no element matches :active afterwards. Not specified; Chrome and
        // Safari (html/semantics/forms/the-button-element/active-onblur.html),
        // all three (the-input-element/checkable-active-onblur.html) and
        // Chrome and Firefox (checkable-active-onblur-with-click.html) at
        // wpt.fyi cc74d2669f.
        dom.pointer_states.set(document, .activated, null);
        dom.pointer_states.set(document, .pointed, null);
        keyboard.space_armed = null;
        focus.navigateSequentially(document, if (modifiers.shift) .backward else .forward);
        if (modifiers.shift) date_parts.enterFromEnd(focus.designatedFocusedArea(document));
        return;
    }
    if (isKey(key, "Enter") and !modifiers.ctrl and !modifiers.alt and !modifiers.meta) {
        // Enter commits the user's edit of an input: change fires - when
        // the user changed the value since the last change - in the
        // keypress's default action, before the implicit submission, and
        // with no form too (GitHub #516). HTML 4.10.5.5 leaves which
        // actions commit to the user agent ("any time the user commits the
        // change"), and says to queue an element task on the user
        // interaction task source that fires change; Chrome 160, Firefox 162
        // and Safari 27.3 fire it here instead, between keypress and submit
        // (asked December 29, 2026), so a page
        // that takes the value from change has it when submit comes.
        // A queued task would fire change after submit, with the form's
        // navigation already planned (TodoMVC AngularDart's ng-model read
        // nothing; javascript-es5/-es6 added no todo). docs/deviations.md,
        // [ruling flk575-4]. The commit is the focus update's own
        // (focus.commitUserEdit), so the blur after it finds nothing pending.
        if (form_associated.isInput(target)) {
            // First, in a text field the user may edit, the line break Enter
            // asks for is announced (GitHub #593): beforeinput
            // "insertLineBreak", cancelable, data null, no target ranges
            // (Input Events 2: dispatched "when the user has attempted to
            // input"; its default action, updating the DOM, inserts nothing
            // in a single-line field, so no input event follows). A canceled
            // one ends Enter here - no change, no implicit submission, the
            // edit left pending for the blur to commit.
            // Measured (2026-12-17): Chrome 159 and Firefox 161 fire it
            // before change in every text field, and only Chrome stops on a
            // canceled one; Safari 27.3 fires none. Crane
            // takes Chrome's cancel: a page that cancels "insertLineBreak"
            // to take Enter for itself (a chat input, an editor on an input)
            // works as tested in Chrome instead of also submitting its form,
            // a page written for Firefox stops a submission through keydown
            // or submit, which this honours too, and a canceled beforeinput
            // means "the page handled this input" in an input as in a
            // textarea or an editing host ([ruling bin1-1]; HTML leaves the
            // implicit-submission trigger to the user agent). A readonly
            // field is no editing host: no beforeinput, and it still submits
            // (Chrome, Firefox).
            if (textControlKind(target) != .none and isMutable(target)) {
                if (!fireInputEvent(target, "beforeinput", "insertLineBreak", null)) return;
            }
            focus.commitUserEdit(target);
        }
        // HTML 4.10.22.2 implicit submission, from the controls that
        // `submitsByEnter` names. The form owner is read after the change: a listener may
        // have taken the field out of its form, and then nothing is submitted,
        // in the three browsers too.
        if (implicitSubmission(target, modifiers)) return;
    }
    // Undo and redo, wherever the focus is: the platform's bindings - Meta+Z and
    // Meta+Shift+Z where navigator.platform names a Mac, else Ctrl+Z, Ctrl+Y
    // and Ctrl+Shift+Z (Blink editing_behavior.cc's key table: "Undo",
    // "Redo") - run the undo and redo commands, announced by a cancelable
    // beforeinput (historyUndo / historyRedo) at the editing host or the field
    // that the step is of (execcommand/root.zig historyByKey).
    if (historyShortcut(target, key, modifiers)) |redo| {
        _ = @import("execcommand/root.zig").historyByKey(target, redo);
        return;
    }
    const kind = textControlKind(target);
    // The clipboard shortcuts, in a text control or anywhere else: the
    // Clipboard API's copy, cut and paste actions as the user's own
    // (execcommand/clipboard.zig; Blink's "Copy" / "Cut" / "Paste" editor
    // commands from the key bindings, which run in text fields too).
    if (editingShortcut(target, key, modifiers)) |shortcut| switch (shortcut) {
        .copy => return @import("execcommand/clipboard.zig").byKey(target, .copy),
        .cut => return @import("execcommand/clipboard.zig").byKey(target, .cut),
        .paste => return @import("execcommand/clipboard.zig").byKey(target, .paste),
        .select_all => if (kind != .none) return selectWholeField(target) else if (select_keys.selectAll(target)) return,
    };
    if (kind != .none) {
        // Up and down step a number (HTML 4.10.5.1.12 leaves the control to the user agent), whatever
        // is held with them and whichever the platform, as in Chrome 160 (Firefox 162 but for Meta).
        if ((isKey(key, "ArrowUp") or isKey(key, "ArrowDown")) and isNumberInput(target)) return stepNumber(target, isKey(key, "ArrowUp"));
        const moves = alongLines(target, key);
        // Where a key takes the caret by lines, in a read-only field too (GitHub
        // #995).
        if (caretMotion(target, moves, modifiers)) |motion| {
            const to_side = isKey(moves, "ArrowLeft") or isKey(moves, "ArrowRight");
            return moveTextControlByLines(keyboard, target, if (to_side) (if (isToEnd(target, isKey(moves, "ArrowRight"))) .line_end else .line_start) else motion, modifiers.shift);
        }
        // A page of a text area's lines on. Where its caret goes no further, and from a field of one
        // line, the page around it scrolls (GitHub #1036).
        const page_down = isKey(key, "PageDown");
        if ((page_down or isKey(key, "PageUp")) and !modifiers.ctrl and !modifiers.alt and !modifiers.meta) {
            if (form_associated.isTextArea(target) and moveTextControlByPage(keyboard, target, page_down, modifiers.shift)) return;
            return scrollPageByKey(target, key, modifiers);
        }
        // SD1-TEXTCONTROL-WORD-KEYS: navigation also applies to readonly
        // controls. The modifier follows navigator.platform, as WPT's
        // EditorTestUtils does; ordinary keys take no new string lookups.
        if ((modifiers.alt or modifiers.ctrl) and !modifiers.meta and kind == .selection and
            (isKey(moves, "ArrowLeft") or isKey(moves, "ArrowRight")))
        {
            if (form_associated.isDisabled(target)) return;
            const window = viewOf(target) orelse return;
            const navigator = interfaces.Window.get_navigator(window) catch return;
            var platform = interfaces.Navigator.get_platform(navigator) catch return;
            defer platform.deinit(target.ctx.allocator);
            if (isWordModifier(platform.asSlice(), modifiers)) {
                moveTextControlByWord(target, if (isKey(moves, "ArrowRight")) .right else .left, modifiers.shift);
            }
            return;
        }
        if (!modifiers.ctrl and !modifiers.alt and !modifiers.meta and (isKey(moves, "ArrowLeft") or isKey(moves, "ArrowRight"))) {
            if (form_associated.isDisabled(target)) return;
            moveTextControlByCharacter(target, if (isKey(moves, "ArrowRight")) .right else .left, modifiers.shift);
            return;
        }
        if (!isMutable(target)) return;
        if (isKey(key, "Enter")) {
            // Enter is a line break whatever text the key carries - CDP's
            // Input.dispatchKeyEvent, Puppeteer and Playwright send it with
            // "\r" - never the character "\r" typed: a textarea gets its
            // line break, an input nothing (Blink: the key binding's
            // InsertNewline command, never InsertText of the key's text).
            if (form_associated.isTextArea(target)) insertText(target, kind, "\n", "insertLineBreak", .user);
        } else if (key.text) |text| {
            if (!modifiers.ctrl and !modifiers.meta) insertText(target, kind, text, "insertText", .user);
        } else if (isKey(key, "Backspace") or isKey(key, "Delete")) {
            const forward = isKey(key, "Delete");
            const by_word = (modifiers.ctrl or modifiers.alt) and hasWordModifier(target, modifiers);
            deleteContent(target, kind, if (by_word) (if (forward) .word_forward else .word_backward) else if (forward) .forward else .backward, .user);
        }
        return;
    }
    // The editing shortcuts outside text controls: Ctrl+A - Meta+A where
    // navigator.platform names a Mac, as WPT's EditorTestUtils and every
    // browser's key bindings choose (Blink editing_behavior.cc's
    // kKeyboardCodeKeyA with the command modifier, "SelectAll") - runs the
    // selectAll command: the editing host's contents, or the document's
    // (execcommand/select_all.zig).
    if (editingShortcut(target, key, modifiers)) |shortcut| switch (shortcut) {
        .select_all => {
            @import("execcommand/root.zig").selectAllByKey(target);
            return;
        },
        .copy, .cut, .paste => invariant.fail(@src(), "the clipboard shortcuts returned above"),
    };
    // Backspace and Delete in an editing host (Editing spec, "Additional
    // requirements": the key runs the delete / forwardDelete command).
    if ((isKey(key, "Backspace") or isKey(key, "Delete")) and !modifiers.ctrl and !modifiers.alt and !modifiers.meta) {
        const execcommand = @import("execcommand/root.zig");
        if (execcommand.isEditableTarget(target)) {
            execcommand.deleteByKey(target, if (isKey(key, "Backspace")) .delete else .forward_delete);
            return;
        }
    }
    // With the word modifier (Ctrl, Alt where navigator.platform names a
    // Mac - isWordModifier, as WPT's EditorTestUtils.deleteWordModifier),
    // Backspace and Delete delete a word: Blink's key bindings
    // "DeleteWordBackward" / "DeleteWordForward" (editing_behavior.cc),
    // Gecko's cmd_deleteWordBackward, inputType deleteWordBackward /
    // deleteWordForward (Input Events 2). The word is found over the inline
    // formatting context's text, across inline element edges
    // (execcommand/visible_position.zig): "abc <span>def</span>[]" deletes
    // "def" as "abc def[]" does (editing/whitespaces/delete-word-around-
    // span.html compares the two).
    // TODO(renderer): the line forms (Meta+Backspace on a Mac:
    // deleteSoftLineBackward) need line boundaries, a renderer read.
    if ((isKey(key, "Backspace") or isKey(key, "Delete")) and (modifiers.ctrl or modifiers.alt) and !modifiers.meta and !modifiers.shift) {
        const execcommand = @import("execcommand/root.zig");
        if (execcommand.isEditableTarget(target)) {
            const window = viewOf(target) orelse return;
            const navigator = interfaces.Window.get_navigator(window) catch return;
            var platform = interfaces.Navigator.get_platform(navigator) catch return;
            defer platform.deinit(target.ctx.allocator);
            if (isWordModifier(platform.asSlice(), modifiers)) execcommand.deleteWordByKey(target, isKey(key, "Delete"));
            return;
        }
    }
    // Home and End in an editing host: the caret moves (Shift: the
    // selection extends) to the start or end of its line, and with ArrowUp
    // and ArrowDown to the line over it or under it (GitHub #1151) - Blink's
    // key bindings MoveToBeginningOfLine / MoveToEndOfLine, MoveUp / MoveDown
    // and their AndModifySelection forms, Selection.modify(...,
    // "lineboundary") and "line" (page_lines.zig).
    const moves = alongLines(target, key);
    if (!modifiers.ctrl and !modifiers.alt and !modifiers.meta) {
        const is_end = isKey(key, "Home") or isKey(key, "End");
        if ((is_end or isKey(moves, "ArrowUp") or isKey(moves, "ArrowDown")) and @import("execcommand/root.zig").isEditableTarget(target)) {
            _ = moveSelectionByKey(target, isKey(key, "End") or isKey(moves, "ArrowDown"), modifiers.shift, .{ .by = if (is_end) "lineboundary" else "line" });
            return;
        }
        // A page of its lines on. Where its caret goes no further the page
        // around it scrolls, as from a text area (GitHub #1137).
        const page_down = isKey(key, "PageDown");
        if ((page_down or isKey(key, "PageUp")) and @import("execcommand/root.zig").isEditableTarget(target)) {
            if (moveSelectionByKey(target, page_down, modifiers.shift, .{ .page = caret_view.pageOf(target) })) return;
            return scrollPageByKey(target, key, modifiers);
        }
    }
    // Ctrl+Home and Ctrl+End in an editing host, Meta+ArrowUp and
    // Meta+ArrowDown where navigator.platform names a Mac: the caret moves
    // (Shift: the selection extends) to the start or end of the text being
    // edited - Blink's key bindings MoveToBeginningOfDocument /
    // MoveToEndOfDocument and their AndModifySelection forms, WebKit's the
    // same, Gecko's cmd_moveTop / cmd_moveBottom: Selection.modify(...,
    // "documentboundary").
    if (documentBoundaryShortcut(target, moves, modifiers)) |to_end| {
        if (@import("execcommand/root.zig").isEditableTarget(target)) {
            _ = moveSelectionByKey(target, to_end, modifiers.shift, .{ .by = "documentboundary" });
            return;
        }
    }
    // ArrowLeft and ArrowRight in an editing host: the caret moves (Shift:
    // the selection extends) by a character, or by a word with the word
    // modifier - Blink's key bindings MoveLeft / MoveRight /
    // MoveWordLeft / MoveWordRight and their AndModifySelection forms,
    // which run the SelectionModifier that Selection.modify drives (the
    // same here). Without Shift, a character move collapses a selection
    // that is not collapsed to its left or right edge (Blink's
    // SelectionModifier::ModifyMovingLeft / Right "if (selection_.IsRange())",
    // in Selection.modify; Gecko's nsFrameSelection::MoveCaret likewise).
    if ((isKey(moves, "ArrowLeft") or isKey(moves, "ArrowRight")) and !modifiers.meta) {
        const execcommand = @import("execcommand/root.zig");
        if (execcommand.isEditableTarget(target)) {
            const right = isKey(moves, "ArrowRight");
            var granularity: []const u8 = "character";
            if (modifiers.ctrl or modifiers.alt) {
                const window = viewOf(target) orelse return;
                const navigator = interfaces.Window.get_navigator(window) catch return;
                var platform = interfaces.Navigator.get_platform(navigator) catch return;
                defer platform.deinit(target.ctx.allocator);
                if (!isWordModifier(platform.asSlice(), modifiers)) return;
                granularity = "word";
            }
            _ = moveSelectionByKey(target, right, modifiers.shift, .{ .to_side = granularity });
            return;
        }
    }
    // Typing in an editing host (Editing spec, "Additional requirements"):
    // a character runs insertText, Enter insertParagraph and Shift+Enter
    // insertLineBreak, each announced by a cancelable beforeinput at the
    // editing host. Ctrl and Meta combinations are shortcuts, not text.
    {
        const execcommand = @import("execcommand/root.zig");
        if (execcommand.isEditableTarget(target)) {
            if (isKey(key, "Enter")) {
                if (!modifiers.ctrl and !modifiers.alt and !modifiers.meta) {
                    execcommand.lineBreakByKey(target, if (modifiers.shift) "insertLineBreak" else "insertParagraph");
                }
                return;
            }
            if (key.text) |text| {
                if (!modifiers.ctrl and !modifiers.meta) execcommand.typeByKey(target, text);
                return;
            }
        }
    }
    // A radio button: the arrow keys move the checkedness through its group.
    // Blink RadioInputType::HandleKeydownEvent and Gecko HTMLInputElement::
    // PostHandleEvent's eKeyPress radio branch leave modified arrows alone.
    if (isRadio(target) and !form_associated.isDisabled(target) and
        !modifiers.ctrl and !modifiers.alt and !modifiers.meta)
    {
        if (isKey(key, "ArrowDown") or isKey(key, "ArrowRight")) return moveInRadioGroup(target, .forward, modifiers);
        if (isKey(key, "ArrowUp") or isKey(key, "ArrowLeft")) return moveInRadioGroup(target, .backward, modifiers);
    }
    // A slider (forms/range_control.zig).
    if (range_control.keyDown(target, key.key)) return;
    // Buttons, checkboxes and radio buttons: Space arms keyboard activation
    // for its keyup; Enter activates a button now.
    if (isKeyboardActivatable(target) and (isKey(key, " ") or isKey(key, "Enter"))) {
        if (isKey(key, " ")) {
            keyboard.space_armed = Weak.of(target);
            // HTML 4.16.3: a button held by Space is "in a formal activation
            // state" until its keyup. Space only, on buttons, button-like
            // inputs, checkboxes and radio buttons: Blink
            // KeyboardClickableInputTypeView::HandleKeydownEvent and
            // BaseCheckableInputType::HandleKeydownEvent SetActive(true) for
            // " " alone (Enter clicks on keypress, with no :active), and
            // Gecko and WebKit agree (checkable-active-onblur.html passes in
            // all three). A cancelled keydown, an untrusted one, or a control
            // its keydown listener disabled never gets here
            // (checkable-active-space-key-*.html).
            if (nodeDocument(target)) |document| dom.pointer_states.set(document, .activated, target);
        } else if (isKey(key, "Enter") and !isCheckable(target)) {
            fireSyntheticClick(target, modifiers);
        }
        return;
    }
    // A link: Enter follows it.
    if (isKey(key, "Enter") and isHyperlink(target)) {
        fireSyntheticClick(target, modifiers);
        return;
    }
    if (form_associated.isSelect(target)) return select_keys.keyDown(target, key.key, modifiers);
    // Nothing took it: the page scrolls. The keys of an editing host, and of a
    // date or a time, are theirs, those too that move nothing yet.
    if (form_associated.isInput(target) and !isKeyboardActivatable(target)) return;
    if (@import("execcommand/root.zig").isEditableTarget(target)) return;
    scrollPageByKey(target, key, modifiers);
}

fn scrollPageByKey(target: *Instance, key: Key, modifiers: Modifiers) void {
    const document = nodeDocument(target) orelse return;
    user_scroll.byKey(document, scrollStart(document, target), key.key, modifiers.ctrl, modifiers.alt, modifiers.shift, modifiers.meta);
}

/// Where a key's scroll begins (Blink's ScrollManager::LogicalScroll): the
/// element that has the focus, or, with the focus on the page itself, what was
/// pressed last, which the sequential focus navigation starting point is.
fn scrollStart(document: *Instance, target: *Instance) ?*Instance {
    if (dom.focused_area.get(document) != null) return target;
    const range = dom.focused_area.startRange(document) orelse return null;
    const points = dom.range_boundaries.of(range) orelse return null;
    return if (isConnected(points.start_container)) points.start_container else null;
}

fn isCheckable(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    const input_type = form_associated.inputType(element, &buffer);
    return std.mem.eql(u8, input_type, "checkbox") or std.mem.eql(u8, input_type, "radio");
}

fn isRadio(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    return std.mem.eql(u8, form_associated.inputType(element, &buffer), "radio");
}

/// Borrowed during the read-only radio walk, never used after firing script.
fn radioName(element: *Instance) []const u8 {
    const data = dom.element_data.of(element) orelse return "";
    const index = data.indexOfQualifiedName("name") orelse return "";
    return (data.attributeAt(index) orelse return "").value;
}

fn previousInRadioTree(node: *Instance, root: *Instance) ?*Instance {
    if (node == root) return null;
    if (interfaces.Node.get_previousSibling(node) catch null) |sibling| {
        var last = sibling;
        while (interfaces.Node.get_lastChild(last) catch null) |child| last = child;
        return last;
    }
    return form_associated.parentOf(node);
}

/// The arrow keys on a radio button (Blink's RadioInputType and Gecko's
/// HTMLInputElement keyboard handling; HTML 4.10.5.1.15's radio button
/// group): the focus moves to the next (previous) focusable radio button of
/// its group in tree order, wrapping, and that button is activated as a
/// key press activates it - which checks it and fires input and change.
fn moveInRadioGroup(radio: *Instance, direction: focus.Direction, modifiers: Modifiers) void {
    const name = radioName(radio);
    if (name.len == 0) return;
    const owner = form_associated.formOwner(radio);
    const root = form_associated.rootOf(radio);
    // HTML 4.10.5.1.15: same non-empty name, form owner and tree. Walk in
    // the requested direction and wrap without allocating or capping group
    // membership. External form-associated controls can be outside the form.
    var candidate = radio;
    while (true) {
        if (direction == .forward) {
            candidate = form_associated.nextInTree(candidate, root, false) orelse root;
        } else if (previousInRadioTree(candidate, root)) |previous| {
            candidate = previous;
        } else {
            candidate = root;
            while (interfaces.Node.get_lastChild(candidate) catch null) |child| candidate = child;
        }
        if (candidate == radio) return;
        if (!isRadio(candidate) or !std.mem.eql(u8, radioName(candidate), name) or
            form_associated.formOwner(candidate) != owner) continue;
        // Blink FindNextFocusableRadioButtonInGroup and WebKit's radio
        // key handler check full focusability, not just disabledness.
        if (!focus.isFocusableArea(candidate)) continue;
        const candidate_ref = Weak.of(candidate);
        focus.focusInView(candidate, null, .keyboard);
        // A focus listener can remove and collect the candidate. Reuse the
        // device's generation guard instead of reading that old pointer.
        // TODO(refcount step 7): hold a counted reference across both steps;
        // Blink still clicks a removed candidate that its strong hold keeps
        // alive, while this guard skips one that has already been collected.
        if (candidate_ref.get()) |live| fireSyntheticClick(live, modifiers);
        return;
    }
}

fn isKeyboardActivatable(element: *Instance) bool {
    if (form_associated.isDisabled(element)) return false;
    return form_associated.isButtonControl(element) or isCheckable(element) or opensPicker(element) or
        details.isSummaryForParentDetails(element) or details.hasOwnLegend(element);
}

/// Whether `element` is a field that is a button, which asks for a file or a color (HTML 4.10.5.1.17, 4.10.5.1.14: "The input activation behavior for such an
/// element element is to show the picker, if applicable"; GitHub #1690).
fn opensPicker(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    const input_type = form_associated.inputType(element, &buffer);
    return std.mem.eql(u8, input_type, "file") or std.mem.eql(u8, input_type, "color");
}

// ============================================================================
// Text editing
// ============================================================================

fn getValue(element: *Instance) ?runtime.DOMString {
    if (dom.form_controls.editorText(element) catch return null) |text| return text;
    if (form_associated.isTextArea(element)) return interfaces.HTMLTextAreaElement.get_value(element) catch null;
    return interfaces.HTMLInputElement.get_value(element) catch null;
}

fn selectionOf(element: *Instance) ?[2]u32 {
    if (form_associated.isTextArea(element)) {
        const start = interfaces.HTMLTextAreaElement.get_selectionStart(element) catch return null;
        const end = interfaces.HTMLTextAreaElement.get_selectionEnd(element) catch return null;
        return .{ start, end };
    }
    // An email or number input has no selection APIs but still a text
    // control selection (its caret): the input's own, through its hook.
    const selection = dom.form_controls.editorSelection(element) orelse return null;
    return .{ selection.start, selection.end };
}

/// Where a step takes the caret of a field: on in its text or back, or to a side as the letters are seen.
const Way = enum {
    forward,
    backward,
    right,
    left,

    fn of(command: EditorCommand) Way {
        return if (command.by_side) (if (command.forward) .right else .left) else if (command.forward) .forward else .backward;
    }

    fn side(self: Way) ?caret_sides.Side {
        return switch (self) {
            .right => .right,
            .left => .left,
            .forward, .backward => null,
        };
    }
};

/// Whether the right end of the lines of `field`, or the left one, is where they end.
fn isToEnd(field: *Instance, right: bool) bool {
    return caret_sides.isForwardInField(field, "", 0, .line, if (right) .right else .left);
}

/// ArrowLeft / ArrowRight in a text control, without Ctrl, Alt or Meta: a
/// selection collapses to its left or its right end; a caret moves one
/// grapheme cluster (Blink and WebKit move by character granularity, a
/// grapheme cluster), over the one that is seen on that side
/// (field_caret.toSide); with Shift the focus end moves instead, the anchor
/// staying. The control's own text control selection, through
/// its hook (an input's, a textarea's): setSelectionRange would also fire
/// select, which a caret movement does not.
fn moveTextControlByCharacter(target: *Instance, way: Way, extend: bool) void {
    const selection = dom.form_controls.editorSelection(target) orelse return;
    var value = getValue(target) orelse return;
    defer value.deinit(target.ctx.allocator);
    const caret = if (selection.backward) selection.start else selection.end;
    if (!extend and selection.start != selection.end) {
        const is_end = if (way.side()) |side| isToEnd(target, side == .right) else way == .forward;
        return moveCaretTo(target, selection, .{ .offset = if (is_end) selection.end else selection.start }, extend);
    }
    var from = caret;
    var forward = way == .right or way == .forward;
    if (way.side()) |side| if (field_caret.toSide(target, caret, side)) |step| switch (step) {
        .to => |to| {
            // (Over the letter that is seen at the end of a run it may come to another place of the same offset.)
            if (to.offset == caret) return to.taken(target);
            return moveCaretTo(target, selection, to, extend);
        },
        .along => |along| {
            from = along.from;
            forward = along.is_forward;
        },
    };
    const next = graphemeBoundary(value.asSlice(), from, forward);
    // (`from` may be the other end of the line that the caret is at an end of, and the text ends there.)
    moveCaretTo(target, selection, .{ .offset = if (next == from) caret else next }, extend);
}

/// The user takes the end of `selection`, `target`'s, that moves to `next`: with
/// `extend` its anchor stays, without it is a caret there. The field shows it, unless
/// it was there already (Chrome 160).
fn moveCaretTo(target: *Instance, selection: dom.form_controls.EditorSelection, next: field_caret.To, extend: bool) void {
    const anchor = if (!extend) next.offset else if (selection.backward) selection.end else selection.start;
    const to: dom.form_controls.EditorSelection = .{ .start = @min(anchor, next.offset), .end = @max(anchor, next.offset), .backward = next.offset < anchor };
    dom.form_controls.setEditorSelection(target, to);
    if (to.start != selection.start or to.end != selection.end) next.taken(target);
    fireSelected(target, to);
}

/// The user selects `next` in the field `target`, or puts the caret there. `select`
/// fires "at form controls when their text selection is adjusted (whether by an
/// API or by the user)" (HTML's index of events), at once, before the key's keyup,
/// and for a caret not at all: Chrome 160 (wpt-results/lanes/str652/995-evidence/
/// selects.txt; Blink TextControlElement::SelectionChanged), WebKit's
/// HTMLTextFormControlElement::selectionChanged and Gecko's TextInputListener::
/// OnSelectionChange.
pub fn selectInField(target: *Instance, next: dom.form_controls.EditorSelection) void {
    dom.form_controls.setEditorSelection(target, next);
    fireSelected(target, next);
}

/// ... and a press has selected what is selected in `target` now (field_press.zig).
pub fn fireFieldSelected(target: *Instance) void {
    if (isReachable(target)) fireSelected(target, dom.form_controls.editorSelection(target) orelse return);
}

fn fireSelected(target: *Instance, selected: dom.form_controls.EditorSelection) void {
    if (selected.start == selected.end) return;
    const event = interfaces.Event.call_constructor(target.ctx, runtime.DOMString.initInterned("select"), webidl.Opt(dictionaries.EventInit).passed(.{ .bubbles = true })) catch |err| {
        log.debug("select not fired: {}", .{err});
        return;
    };
    _ = dispatch(target, event);
}

/// The key that selects all, in the field `target`: all of its text, whether it can be
/// written to or not. selectstart comes first, as elsewhere (execcommand/root.zig
/// selectAllByKey).
fn selectWholeField(target: *Instance) void {
    const before = dom.form_controls.editorSelection(target) orelse return;
    if (before.start == before.end and !@import("execcommand/root.zig").fireSelectStart(target)) return;
    var value = getValue(target) orelse return;
    defer value.deinit(target.ctx.allocator);
    selectInField(target, .{ .start = 0, .end = form_associated.utf16Length(value.asSlice()), .backward = false });
}

/// `key` as it is for the text of `target` where its lines go across: in a vertical text an arrow points along the lines where it
/// did from one to the next, and the caret goes where it points to.
fn alongLines(target: *Instance, key: Key) Key {
    if (!std.mem.startsWith(u8, key.key, "Arrow")) return key;
    var out = key;
    out.key = line_axes.LineAxes.of(target).arrow(key.key);
    return out;
}

/// Where a key takes the caret of a field, or with Shift the end of the selection
/// that moves.
const CaretMotion = enum { line_start, line_end, text_start, text_end, line_up, line_down };

fn caretMotion(target: *Instance, key: Key, modifiers: Modifiers) ?CaretMotion {
    const names = [_][]const u8{ "Home", "End", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight" };
    for (names) |name| {
        if (std.mem.eql(u8, key.key, name)) break;
    } else return null;
    if (!modifiers.ctrl and !modifiers.meta) return caretBinding("", key, modifiers);
    const window = viewOf(target) orelse return null;
    const navigator = interfaces.Window.get_navigator(window) catch return null;
    var platform = interfaces.Navigator.get_platform(navigator) catch return null;
    defer platform.deinit(target.ctx.allocator);
    return caretBinding(platform.asSlice(), key, modifiers);
}

/// Blink's key table (core/editing/editing_behavior.cc): Home and End go to the ends
/// of the line, and the up and down arrows a line on, on every platform; with Control,
/// elsewhere than on macOS, Home and End go to the ends of the text and the arrows a
/// paragraph on, which is a line here (`lineAround`). On macOS Command with the arrows
/// goes to the ends of the text and of the line, as AppKit binds them.
fn caretBinding(platform: []const u8, key: Key, modifiers: Modifiers) ?CaretMotion {
    if (modifiers.alt) return null;
    if (!modifiers.ctrl and !modifiers.meta) {
        if (isKey(key, "Home")) return .line_start;
        if (isKey(key, "End")) return .line_end;
        if (isKey(key, "ArrowUp")) return .line_up;
        if (isKey(key, "ArrowDown")) return .line_down;
        return null;
    }
    if (modifiers.ctrl and modifiers.meta) return null;
    if (isMac(platform)) {
        if (!modifiers.meta) return null;
        if (isKey(key, "ArrowUp")) return .text_start;
        if (isKey(key, "ArrowDown")) return .text_end;
        if (isKey(key, "ArrowLeft")) return .line_start;
        if (isKey(key, "ArrowRight")) return .line_end;
        return null;
    }
    if (!modifiers.ctrl) return null;
    if (isKey(key, "Home")) return .text_start;
    if (isKey(key, "End")) return .text_end;
    if (isKey(key, "ArrowUp")) return .line_up;
    if (isKey(key, "ArrowDown")) return .line_down;
    return null;
}

test "the keys that take the caret by lines, on each platform" {
    const Row = struct { []const u8, Modifiers, ?CaretMotion, ?CaretMotion };
    for ([_]Row{
        // Linux and Windows, macOS.
        .{ "Home", .{}, .line_start, .line_start },
        .{ "End", .{ .shift = true }, .line_end, .line_end },
        .{ "ArrowUp", .{}, .line_up, .line_up },
        .{ "ArrowDown", .{ .shift = true }, .line_down, .line_down },
        .{ "Home", .{ .ctrl = true }, .text_start, null },
        .{ "End", .{ .ctrl = true, .shift = true }, .text_end, null },
        .{ "ArrowUp", .{ .ctrl = true }, .line_up, null },
        .{ "ArrowUp", .{ .meta = true }, null, .text_start },
        .{ "ArrowDown", .{ .meta = true, .shift = true }, null, .text_end },
        .{ "ArrowLeft", .{ .meta = true }, null, .line_start },
        .{ "ArrowRight", .{ .meta = true }, null, .line_end },
        // By a character and by a word: not by lines.
        .{ "ArrowLeft", .{}, null, null },
        .{ "ArrowLeft", .{ .ctrl = true }, null, null },
        .{ "Home", .{ .alt = true }, null, null },
        .{ "End", .{ .ctrl = true, .meta = true }, null, null },
    }) |row| {
        const name, const modifiers, const elsewhere, const mac = row;
        try std.testing.expectEqual(elsewhere, caretBinding("Linux x86_64", .{ .key = name }, modifiers));
        try std.testing.expectEqual(elsewhere, caretBinding("Win32", .{ .key = name }, modifiers));
        try std.testing.expectEqual(mac, caretBinding("MacIntel", .{ .key = name }, modifiers));
    }
}

/// `motion` in the field `target`: from the end of the selection that moves, as in
/// Chrome, whichever side it is on. The lines are those that the field shows; where
/// nobody lays it out, those of its text.
fn moveTextControlByLines(keyboard: *Keyboard, target: *Instance, motion: CaretMotion, extend: bool) void {
    const selection = dom.form_controls.editorSelection(target) orelse return;
    const caret = if (selection.backward) selection.start else selection.end;
    const shown: ?field_caret.Motion = switch (motion) {
        .text_start, .text_end => null,
        inline else => |by| @field(field_caret.Motion, @tagName(by)),
    };
    if (shown) |by| if (field_caret.along(target, caret, by)) |to| return moveCaretTo(target, selection, to, extend);
    var value = getValue(target) orelse return;
    defer value.deinit(target.ctx.allocator);
    const text = value.asSlice();
    const line: FieldLine = .around(text, caret);
    const next = switch (motion) {
        .line_start => line.start,
        .line_end => line.end,
        .text_start => 0,
        .text_end => form_associated.utf16Length(text),
        .line_up, .line_down => next: {
            const kept: ?u32 = if (keyboard.column) |column| (if (column.field.get() == target and column.caret == caret) column.at else null) else null;
            const column = kept orelse line.columnOf(caret);
            const beside: ?FieldLine = if (motion == .line_up) line.before(text) else line.after(text);
            // Past the first line is the start of the text, and past the last its end.
            const next = if (beside) |to| to.atColumn(column) else if (motion == .line_up) line.start else line.end;
            keyboard.column = .{ .field = Weak.of(target), .caret = next, .at = column };
            break :next next;
        },
    };
    moveCaretTo(target, selection, .{ .offset = next }, extend);
}

/// PageDown (`down`) and PageUp in the text area `target`: its caret goes on by as many lines as a page
/// of it has, and keeps its column; past the first line it goes to that line's start, and past the last
/// to its end. It goes on from the selection's end on the key's side, and with Shift from the end that
/// moves. As Chrome 160 does it (wpt-results/lanes/str652/fields-evidence/pagekeys.txt).
/// False when it is there already.
fn moveTextControlByPage(keyboard: *Keyboard, target: *Instance, down: bool, extend: bool) bool {
    const selection = dom.form_controls.editorSelection(target) orelse return false;
    const from_end = if (extend) !selection.backward else down;
    const caret = if (from_end) selection.end else selection.start;
    if (field_caret.along(target, caret, if (down) .page_down else .page_up)) |there| {
        if (there.offset == caret and (extend or selection.start == selection.end)) return false;
        var to = there;
        // (As in Chrome and Firefox, where what is selected grows: by the least.)
        if (extend) to.page = 0;
        moveCaretTo(target, selection, to, extend);
        return true;
    }
    var value = getValue(target) orelse return false;
    defer value.deinit(target.ctx.allocator);
    const text = value.asSlice();
    var line: FieldLine = .around(text, caret);
    const kept: ?u32 = if (keyboard.column) |column| (if (column.field.get() == target and column.caret == caret) column.at else null) else null;
    const column = kept orelse line.columnOf(caret);
    // By as many as it has rows, less one that stays.
    const rows = @max(interfaces.HTMLTextAreaElement.get_rows(target) catch 2, 2);
    for (1..rows) |_| line = (if (down) line.after(text) else line.before(text)) orelse break;
    const is_last = (if (down) line.after(text) else line.before(text)) == null;
    const next = if (!is_last) line.atColumn(column) else if (down) line.end else line.start;
    if (next == caret and (extend or selection.start == selection.end)) return false;
    keyboard.column = .{ .field = Weak.of(target), .caret = next, .at = column };
    moveCaretTo(target, selection, .{ .offset = next }, extend);
    return true;
}

/// A line of a field's text, without its line break: what there is to go by where no
/// layout says which lines the field shows (field_caret.zig `along`).
const FieldLine = struct {
    text: []const u8,
    /// Where it starts and ends in the field's text, in UTF-16 code units, and where it
    /// starts in bytes.
    start: u32,
    end: u32,
    byte: usize,

    fn at(whole: []const u8, first: usize, last: usize) FieldLine {
        const start: u32 = @intCast(infra.wtf8.codeUnitLength(whole[0..first]));
        const text = whole[first..last];
        return .{ .text = text, .start = start, .end = start + @as(u32, @intCast(infra.wtf8.codeUnitLength(text))), .byte = first };
    }

    /// The line that the UTF-16 offset `offset` is in.
    fn around(whole: []const u8, offset: u32) FieldLine {
        const byte = infra.wtf8.positionOfCodeUnit(whole, offset).byte;
        const first = if (std.mem.lastIndexOfScalar(u8, whole[0..byte], '\n')) |line_break| line_break + 1 else 0;
        return at(whole, first, std.mem.indexOfScalarPos(u8, whole, byte, '\n') orelse whole.len);
    }

    fn before(self: FieldLine, whole: []const u8) ?FieldLine {
        if (self.byte == 0) return null;
        const last = self.byte - 1;
        const first = if (std.mem.lastIndexOfScalar(u8, whole[0..last], '\n')) |line_break| line_break + 1 else 0;
        return at(whole, first, last);
    }

    fn after(self: FieldLine, whole: []const u8) ?FieldLine {
        const last = self.byte + self.text.len;
        if (last == whole.len) return null;
        return at(whole, last + 1, std.mem.indexOfScalarPos(u8, whole, last + 1, '\n') orelse whole.len);
    }

    /// How many characters `offset`, in the line, is from its start.
    fn columnOf(self: FieldLine, offset: u32) u32 {
        var clusters = @import("intl").segmenter.GraphemeIterator.init(self.text);
        var column: u32 = 0;
        var units = self.start;
        while (units < offset) : (column += 1) units += form_associated.utf16Length(clusters.next() orelse break);
        return column;
    }

    /// The offset `column` characters into it, or its end when it is shorter.
    fn atColumn(self: FieldLine, column: u32) u32 {
        var clusters = @import("intl").segmenter.GraphemeIterator.init(self.text);
        var units = self.start;
        for (0..column) |_| units += form_associated.utf16Length(clusters.next() orelse break);
        return units;
    }
};

/// The grapheme cluster boundary before (or after) UTF-16 offset `offset` of
/// `text` (intl's UAX #29 iterator); the offset itself at either end.
fn graphemeBoundary(text: []const u8, offset: u32, forward: bool) u32 {
    var iterator = @import("intl").segmenter.GraphemeIterator.init(text);
    var at: u32 = 0;
    while (iterator.next()) |cluster| {
        const after = at + form_associated.utf16Length(cluster);
        if (forward and after > offset) return after;
        if (!forward and after >= offset) return at;
        at = after;
    }
    return if (forward) at else @min(offset, at);
}

const EditingShortcut = enum { select_all, copy, cut, paste };

/// The editing shortcut `key` with `modifiers` is, or null: the platform's
/// command modifier (Meta on a Mac, else Ctrl; navigator.platform decides,
/// see isCommandModifier) alone with the letter - A select all, C copy, X
/// cut, V paste (Blink editing_behavior.cc's key table: kKeyboardCodeKeyA
/// "SelectAll", C "Copy", X "Cut", V "Paste", each with the command
/// modifier).
fn editingShortcut(target: *Instance, key: Key, modifiers: Modifiers) ?EditingShortcut {
    if (!modifiers.ctrl and !modifiers.meta) return null;
    if (key.key.len != 1) return null;
    const shortcut: EditingShortcut = switch (std.ascii.toLower(key.key[0])) {
        'a' => .select_all,
        'c' => .copy,
        'x' => .cut,
        'v' => .paste,
        else => return null,
    };
    const window = viewOf(target) orelse return null;
    const navigator = interfaces.Window.get_navigator(window) catch return null;
    var platform = interfaces.Navigator.get_platform(navigator) catch return null;
    defer platform.deinit(target.ctx.allocator);
    if (!isCommandModifier(platform.asSlice(), modifiers)) return null;
    return shortcut;
}

/// Whether `key` with `modifiers` is the platform's undo (false) or redo
/// (true) binding, or neither (null): Meta+Z / Meta+Shift+Z where
/// navigator.platform names a Mac, else Ctrl+Z / Ctrl+Y / Ctrl+Shift+Z.
fn historyShortcut(target: *Instance, key: Key, modifiers: Modifiers) ?bool {
    if (!modifiers.ctrl and !modifiers.meta) return null;
    if (modifiers.alt or (modifiers.ctrl and modifiers.meta)) return null;
    if (key.key.len != 1) return null;
    const letter = std.ascii.toLower(key.key[0]);
    if (letter != 'z' and letter != 'y') return null;
    const window = viewOf(target) orelse return null;
    const navigator = interfaces.Window.get_navigator(window) catch return null;
    var platform = interfaces.Navigator.get_platform(navigator) catch return null;
    defer platform.deinit(target.ctx.allocator);
    return historyBinding(platform.asSlice(), letter, modifiers);
}

fn historyBinding(platform: []const u8, letter: u8, modifiers: Modifiers) ?bool {
    const mac = isMac(platform);
    if (mac) {
        if (!modifiers.meta or letter != 'z') return null;
        return modifiers.shift;
    }
    if (!modifiers.ctrl) return null;
    if (letter == 'y') return if (modifiers.shift) null else true;
    return modifiers.shift;
}

/// Whether `key` with `modifiers` is the platform's binding for the start
/// (false) or the end (true) of the text being edited, or neither (null).
fn documentBoundaryShortcut(target: *Instance, key: Key, modifiers: Modifiers) ?bool {
    if (!modifiers.ctrl and !modifiers.meta) return null;
    const window = viewOf(target) orelse return null;
    const navigator = interfaces.Window.get_navigator(window) catch return null;
    var platform = interfaces.Navigator.get_platform(navigator) catch return null;
    defer platform.deinit(target.ctx.allocator);
    return documentBoundaryBinding(platform.asSlice(), key, modifiers);
}

/// Blink's key table (editing_behavior.cc): Ctrl+Home "MoveToBeginningOf-
/// Document" and Ctrl+End "MoveToEndOfDocument", with Shift their
/// "AndModifySelection" forms, on every platform but macOS, where AppKit's
/// standard bindings give Cmd+Up and Cmd+Down the same two commands.
fn documentBoundaryBinding(platform: []const u8, key: Key, modifiers: Modifiers) ?bool {
    if (modifiers.alt or (modifiers.ctrl and modifiers.meta)) return null;
    const mac = isMac(platform);
    if (if (mac) !modifiers.meta else !modifiers.ctrl) return null;
    if (if (mac) isKey(key, "ArrowUp") else isKey(key, "Home")) return false;
    if (if (mac) isKey(key, "ArrowDown") else isKey(key, "End")) return true;
    return null;
}

test "the start and end of the edited text have each platform's own keys" {
    const home: Key = .{ .key = "Home" };
    const end: Key = .{ .key = "End" };
    const up: Key = .{ .key = "ArrowUp" };
    const down: Key = .{ .key = "ArrowDown" };
    for ([_][]const u8{ "Linux x86_64", "Win32" }) |platform| {
        try std.testing.expectEqual(@as(?bool, false), documentBoundaryBinding(platform, home, .{ .ctrl = true }));
        try std.testing.expectEqual(@as(?bool, true), documentBoundaryBinding(platform, end, .{ .ctrl = true, .shift = true }));
        try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding(platform, end, .{}));
        try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding(platform, end, .{ .ctrl = true, .alt = true }));
        try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding(platform, end, .{ .ctrl = true, .meta = true }));
        try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding(platform, down, .{ .ctrl = true }));
        try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding(platform, down, .{ .meta = true }));
    }
    try std.testing.expectEqual(@as(?bool, false), documentBoundaryBinding("MacIntel", up, .{ .meta = true }));
    try std.testing.expectEqual(@as(?bool, true), documentBoundaryBinding("MacIntel", down, .{ .meta = true, .shift = true }));
    try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding("MacIntel", end, .{ .ctrl = true }));
    try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding("MacIntel", end, .{ .meta = true }));
    try std.testing.expectEqual(@as(?bool, null), documentBoundaryBinding("MacIntel", down, .{ .meta = true, .alt = true }));
}

test "undo and redo bindings follow navigator platform" {
    try std.testing.expectEqual(@as(?bool, false), historyBinding("MacIntel", 'z', .{ .meta = true }));
    try std.testing.expectEqual(@as(?bool, true), historyBinding("MacIntel", 'z', .{ .meta = true, .shift = true }));
    try std.testing.expectEqual(@as(?bool, null), historyBinding("MacIntel", 'y', .{ .meta = true }));
    try std.testing.expectEqual(@as(?bool, null), historyBinding("MacIntel", 'z', .{ .ctrl = true }));
    try std.testing.expectEqual(@as(?bool, false), historyBinding("Linux x86_64", 'z', .{ .ctrl = true }));
    try std.testing.expectEqual(@as(?bool, true), historyBinding("Win32", 'y', .{ .ctrl = true }));
    try std.testing.expectEqual(@as(?bool, true), historyBinding("Win32", 'z', .{ .ctrl = true, .shift = true }));
    try std.testing.expectEqual(@as(?bool, null), historyBinding("Win32", 'z', .{ .meta = true }));
}

/// Whether `modifiers` is exactly the platform's command modifier: Meta
/// where navigator.platform names a Mac, Ctrl elsewhere (no Alt, no Shift,
/// not both).
fn isCommandModifier(platform: []const u8, modifiers: Modifiers) bool {
    if (modifiers.alt or modifiers.shift or (modifiers.ctrl and modifiers.meta)) return false;
    return if (isMac(platform)) modifiers.meta else modifiers.ctrl;
}

test "the command modifier follows navigator platform" {
    try std.testing.expect(isCommandModifier("MacIntel", .{ .meta = true }));
    try std.testing.expect(!isCommandModifier("MacIntel", .{ .ctrl = true }));
    try std.testing.expect(isCommandModifier("Linux x86_64", .{ .ctrl = true }));
    try std.testing.expect(!isCommandModifier("Linux x86_64", .{ .meta = true }));
    try std.testing.expect(!isCommandModifier("Linux x86_64", .{ .ctrl = true, .shift = true }));
    try std.testing.expect(!isCommandModifier("Win32", .{ .ctrl = true, .alt = true }));
    try std.testing.expect(!isCommandModifier("MacIntel", .{ .ctrl = true, .meta = true }));
}

/// Whether `modifiers` holds the word modifier of `target`'s navigator.platform.
fn hasWordModifier(target: *Instance, modifiers: Modifiers) bool {
    const window = viewOf(target) orelse return false;
    const navigator = interfaces.Window.get_navigator(window) catch return false;
    var platform = interfaces.Navigator.get_platform(navigator) catch return false;
    defer platform.deinit(target.ctx.allocator);
    return isWordModifier(platform.asSlice(), modifiers);
}

fn isWordModifier(platform: []const u8, modifiers: Modifiers) bool {
    if (modifiers.meta or (modifiers.alt and modifiers.ctrl)) return false;
    return if (isMac(platform)) modifiers.alt else modifiers.ctrl;
}

test "word modifier follows navigator platform and rejects combined shortcuts" {
    for ([_][]const u8{ "MacIntel", "Linux x86_64", "Win32", "Unknown" }) |platform| {
        const is_mac = isMac(platform);
        try std.testing.expectEqual(is_mac, isWordModifier(platform, .{ .alt = true }));
        try std.testing.expectEqual(!is_mac, isWordModifier(platform, .{ .ctrl = true }));
        try std.testing.expectEqual(is_mac, isWordModifier(platform, .{ .alt = true, .shift = true }));
        try std.testing.expectEqual(!is_mac, isWordModifier(platform, .{ .ctrl = true, .shift = true }));
        try std.testing.expect(!isWordModifier(platform, .{}));
        try std.testing.expect(!isWordModifier(platform, .{ .alt = true, .ctrl = true }));
        try std.testing.expect(!isWordModifier(platform, .{ .alt = true, .meta = true }));
        try std.testing.expect(!isWordModifier(platform, .{ .ctrl = true, .meta = true }));
    }
}

/// Blink MoveCommands / SelectionModifier at 8d5ba1795f0c: word commands
/// move the focus endpoint, and extending preserves the selection's anchor.
fn moveTextControlByWord(target: *Instance, way: Way, extend: bool) void {
    const selection = dom.form_controls.editorSelection(target) orelse return;
    var value = getValue(target) orelse return;
    defer value.deinit(target.ctx.allocator);
    const text = value.asSlice();
    const caret = if (selection.backward) selection.start else selection.end;
    const forward = if (way.side()) |side| caret_sides.isForwardInField(target, text, infra.wtf8.positionOfCodeUnit(text, caret).byte, if (isPassword(target)) .line else .word, side) else way == .forward;
    moveCaretTo(target, selection, .{ .offset = wordFrom(target, text, caret, forward) }, extend);
}

/// Where the key of a word takes the caret of `field` from `offset`. The whole of a password is one word: nobody sees where the spaces are in it, and the caret would
/// tell who looks on (Chrome 160, Firefox 162 and WebKit 27.2; GitHub #1720).
fn wordFrom(field: *Instance, value: []const u8, offset: u32, forward: bool) u32 {
    if (isPassword(field)) return if (forward) form_associated.utf16Length(value) else 0;
    return @import("word_navigation.zig").move(value, offset, forward);
}

fn isPassword(field: *Instance) bool {
    if (!form_associated.isInput(field)) return false;
    var buffer: [16]u8 = undefined;
    return std.mem.eql(u8, form_associated.inputType(field, &buffer), "password");
}

/// setRangeText's optional selectMode argument type, as the interface's own
/// signature names it (html imports no enums module).
const SelectionModeArgument = @typeInfo(@TypeOf(interfaces.HTMLInputElement.call_setRangeText__1)).@"fn".param_types[4].?;

fn setRangeText(element: *Instance, replacement: []const u8, start: u32, end: u32) void {
    const text = runtime.DOMString.initInterned(replacement);
    const mode = SelectionModeArgument.passed(._end_);
    if (form_associated.isTextArea(element)) {
        interfaces.HTMLTextAreaElement.call_setRangeText__1(element, text, start, end, mode) catch |err| log.debug("setRangeText: {}", .{err});
    } else {
        interfaces.HTMLInputElement.call_setRangeText__1(element, text, start, end, mode) catch |err| log.debug("setRangeText: {}", .{err});
    }
}

fn setValue(element: *Instance, value: []const u8) void {
    const text = runtime.DOMString.initInterned(value);
    if (form_associated.isTextArea(element)) {
        interfaces.HTMLTextAreaElement.set_value(element, text) catch {};
    } else {
        interfaces.HTMLInputElement.set_value(element, text) catch {};
    }
}

/// The control's maximum allowed value length, where maxlength applies, in
/// UTF-16 code units.
fn maxLengthOf(element: *Instance) ?u32 {
    const max = if (form_associated.isTextArea(element))
        interfaces.HTMLTextAreaElement.get_maxLength(element) catch return null
    else blk: {
        var buffer: [16]u8 = undefined;
        // "maxlength ... does not apply" to number inputs.
        if (std.mem.eql(u8, form_associated.inputType(element, &buffer), "number")) return null;
        break :blk interfaces.HTMLInputElement.get_maxLength(element) catch return null;
    };
    return if (max < 0) null else @intCast(max);
}

/// Fire a beforeinput or input InputEvent at `target`; whether it was not
/// cancelled.
fn fireInputEvent(target: *Instance, comptime event_type: []const u8, input_type: []const u8, data: ?[]const u8) bool {
    const cancelable = comptime std.mem.eql(u8, event_type, "beforeinput");
    const init: dictionaries.InputEventInit = .{
        .base = .{ .base = .{ .bubbles = true, .cancelable = cancelable, .composed = true }, .view = viewOf(target) },
        .data = if (data) |d| runtime.DOMString.initInterned(d) else null,
        .isComposing = false,
        .inputType = runtime.DOMString.initInterned(input_type),
    };
    const event = interfaces.InputEvent.call_constructor(target.ctx, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.InputEventInit).passed(init)) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        return true;
    };
    return dispatch(target, event);
}

/// Whose edit it is: the user's - a client's for them too - or a script's
/// (execCommand). The page is asked about the user's before it is made
/// (beforeinput, and the legacy textInput for what is inserted), and hears of
/// its own when it is, by its input event alone: as in an editing host, and in
/// all three browsers (GitHub #1362).
const By = enum { user, script };

/// The user types `text` into `target`: beforeinput and the legacy
/// textInput, then (unless one was cancelled) the text replaces the
/// selection - cut to the control's maxlength - and input fires.
fn insertText(target: *Instance, kind: TextControl, text_in: []const u8, input_type: []const u8, by: By) void {
    if (by == .user) {
        if (!fireInputEvent(target, "beforeinput", input_type, if (carriesData(input_type)) text_in else null)) return;
        if (!isConnected(target)) return;
        if (!@import("text_input_event.zig").fire(target, text_in) or !isConnected(target)) return;
    }
    var text = text_in;
    var one_line: std.ArrayList(u8) = .empty;
    defer one_line.deinit(target.ctx.allocator);
    if (std.mem.indexOfAny(u8, text, "\r\n") != null and !form_associated.isTextArea(target)) {
        inOneLine(target.ctx.allocator, text, &one_line) catch return;
        text = one_line.items;
    }
    var value = getValue(target) orelse return;
    defer value.deinit(target.ctx.allocator);
    const current = value.asSlice();
    const selection: [2]u32 = selectionOf(target) orelse blk: {
        const length = form_associated.utf16Length(current);
        break :blk .{ length, length };
    };
    // Nothing but line breaks, and nothing that they would take the place of.
    if (text.len == 0 and selection[0] == selection[1]) return;
    // A number input takes only what keeps it a number in the making.
    var filtered: std.ArrayList(u8) = .empty;
    defer filtered.deinit(target.ctx.allocator);
    if (isNumberInput(target)) {
        filterNumberText(target.ctx.allocator, current, selection, text, &filtered) catch return;
        text = filtered.items;
        if (text.len == 0) return;
    }
    // HTML 4.10.18.2: "the user agent must prevent the user from" making the
    // value's length exceed the maximum allowed value length.
    if (maxLengthOf(target)) |max| {
        const kept = form_associated.utf16Length(current) - (selection[1] - selection[0]);
        const room = if (max > kept) max - kept else 0;
        if (form_associated.utf16Length(text) > room) text = text[0..form_associated.byteOffsetOfUtf16(text, room)];
        if (text.len == 0) return;
    }
    // The line breaks of a text area are typed, as its characters are.
    const types = std.mem.eql(u8, input_type, "insertText") or std.mem.eql(u8, input_type, "insertLineBreak");
    if (!editField(target, kind, current, selection, text, if (types) .types else .apart)) return;
    _ = fireInputEvent(target, "input", input_type, if (carriesData(input_type)) text else null);
}

/// `text`, put into an input, as `out`: a line break is a space, CR LF as one,
/// and those at the end are left out.
///
/// The browser prepares what the user puts in before the value sanitization
/// algorithm of an input sees it, which strips newlines (HTML 4.10.5.1.2: what
/// script that sets `value` gets): the words at the ends of two lines would
/// become one. All three do this: Blink and WebKit in TextFieldInputType::
/// HandleBeforeTextInsertedEvent, Gecko in TextEditor::
/// HandleNewLinesInStringForSingleLineEditor (editor.singleLine.pasteNewlines
/// is 2). (GitHub #1361, [ruling cmds1-19].)
fn inOneLine(allocator: std.mem.Allocator, text: []const u8, out: *std.ArrayList(u8)) error{OutOfMemory}!void {
    const kept = std.mem.trimEnd(u8, text, "\r\n");
    try out.ensureTotalCapacity(allocator, kept.len);
    for (kept, 0..) |byte, i| switch (byte) {
        '\r' => if (kept[i + 1] != '\n') out.appendAssumeCapacity(' '),
        '\n' => out.appendAssumeCapacity(' '),
        else => out.appendAssumeCapacity(byte),
    };
}

/// The user's edit of `target`, whose text is `current`: `text` takes the place of what is in
/// `range`, in UTF-16 code units, with the caret behind it. The document's history has it
/// (execcommand/undo.zig; GitHub #1034). False when nothing was written.
fn editField(target: *Instance, kind: TextControl, current: []const u8, range: [2]u32, text: []const u8, by: undo.FieldEdit) bool {
    focus.willEditByUser(target);
    if (kind == .none) return false;
    const allocator = target.ctx.allocator;
    const cut_start = form_associated.byteOffsetOfUtf16(current, range[0]);
    const cut_end = form_associated.byteOffsetOfUtf16(current, range[1]);
    const joined = std.mem.concat(allocator, u8, &.{ current[0..cut_start], text, current[cut_end..] }) catch return false;
    defer allocator.free(joined);
    const caret = range[0] + form_associated.utf16Length(text);
    const before = dom.form_controls.editorSelection(target);
    if (!(dom.form_controls.userEdit(target, .{ .text = joined, .selection_start = caret, .selection_end = caret }) catch return false)) {
        switch (kind) {
            .selection => setRangeText(target, text, range[0], range[1]),
            .value_only => setValue(target, joined),
            .none => invariant.fail(@src(), "a text control with no kind returned above"),
        }
    }
    field_caret.moved(target);
    const was = before orelse return true;
    const is = dom.form_controls.editorSelection(target) orelse return true;
    var value = getValue(target) orelse return true;
    defer value.deinit(allocator);
    // As the field took it: one of a single line has no line breaks.
    const now = value.asSlice();
    const tail = current[cut_end..];
    if (now.len < cut_start + tail.len or !std.mem.startsWith(u8, now, current[0..cut_start]) or !std.mem.endsWith(u8, now, tail)) return true;
    undo.recordField(nodeDocument(target) orelse return true, by, .{
        .field = .to(target),
        .start = range[0],
        .removed = @constCast(current[cut_start..cut_end]),
        .inserted = @constCast(now[cut_start .. now.len - tail.len]),
        .before = .of(current, was),
        .after = .of(now, is),
    });
    return true;
}

/// The text of `field`, a text control, as the user has it: the caller's to end. Null for want of
/// memory.
pub fn fieldText(field: *Instance) ?runtime.DOMString {
    return getValue(field);
}

/// An undo or a redo writes `text` into `field`, with `selection`: an edit of the user's.
pub fn writeField(field: *Instance, text: []const u8, selection: dom.form_controls.EditorSelection) void {
    focus.willEditByUser(field);
    if (!(dom.form_controls.userEdit(field, .{ .text = text, .selection_start = selection.start, .selection_end = selection.end }) catch return)) return;
    if (selection.backward) dom.form_controls.setEditorSelection(field, selection);
}

/// The user steps the number of `target`, a number field, up or down by a key (GitHub #1035).
/// It is an edit that the page hears of and may cancel, and it is committed at once: a
/// `change` at each press.
///
/// HTML leaves the control to the browser, and the two that have such keys say it in two ways.
/// Chrome's beforeinput is an `insertText` that a page can cancel, and its input a plain Event
/// without a kind. Firefox's two are `insertReplacementText` with the new number as their data,
/// which cannot be cancelled. Here it is Firefox's kind, which tells a page that follows the
/// edits of a field what became of the text, with Chrome's cancel, as every other edit of a
/// field has it.
fn stepNumber(target: *Instance, up: bool) void {
    if (stepByUser(target, up) and isReachable(target)) focus.commitUserEdit(target);
}

/// ... and the change is not told of yet (forms/number_arrows.zig). Whether there was a step to take, and the page let it be.
pub fn stepByUser(target: *Instance, up: bool) bool {
    if (!isReachable(target) or !isNumberInput(target) or !isMutable(target)) return false;
    // (Two events are fired here, whose listeners may end the realm of the field.)
    const allocator = target.ctx.allocator;
    var number = (dom.form_controls.steppedValue(target, up) catch return false) orelse return false;
    defer number.deinit(allocator);
    const text = number.asSlice();
    if (!fireInputEvent(target, "beforeinput", "insertReplacementText", text)) return false;
    if (!isReachable(target) or !isNumberInput(target)) return false;
    var value = getValue(target) orelse return false;
    defer value.deinit(allocator);
    const current = value.asSlice();
    if (!editField(target, .value_only, current, .{ 0, form_associated.utf16Length(current) }, text, .apart)) return false;
    _ = fireInputEvent(target, "input", "insertReplacementText", text);
    return true;
}

/// Escape in `target`: a search field that the user may edit and that has something in it is emptied (GitHub #2384), which no standard says and the three browsers do.
/// Whether the key had that to do, also where the page refused it.
///
/// Chrome and Safari fire a plain `input` without a kind, Firefox a `beforeinput` and an `input` that say `insertReplacementText` with nothing in its place, and the page has no
/// say. Here it is Firefox's kind, and the page may refuse it as every other edit of a field (docs/deviations.md; `stepNumber`).
fn emptySearchField(target: *Instance) bool {
    if (!isSearchField(target) or !isMutable(target)) return false;
    // (Two events are fired here, whose listeners may end the realm of the field.)
    const allocator = target.ctx.allocator;
    {
        var value = getValue(target) orelse return false;
        defer value.deinit(allocator);
        if (value.asSlice().len == 0) return false;
    }
    if (!fireInputEvent(target, "beforeinput", "insertReplacementText", "")) return true;
    if (!isReachable(target) or !isSearchField(target)) return true;
    var value = getValue(target) orelse return true;
    defer value.deinit(allocator);
    const current = value.asSlice();
    if (!editField(target, .selection, current, .{ 0, form_associated.utf16Length(current) }, "", .apart)) return true;
    _ = fireInputEvent(target, "input", "insertReplacementText", "");
    return true;
}

fn isSearchField(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    return std.mem.eql(u8, form_associated.inputType(element, &buffer), "search");
}

/// Whether a text control's beforeinput and input of `input_type` carry the
/// inserted text as data: insertText, insertFromPaste and insertFromDrop -
/// Input Events 2's data "for ... insertFromPaste ... insertFromDrop ... in a
/// text control" (its dataTransfer is null there; editing/other/
/// data_transfer_on_input_event_with_insertfrompaste_type.html, all three
/// browsers; Chrome 160 for a drop).
fn carriesData(input_type: []const u8) bool {
    for ([_][]const u8{ "insertText", "insertFromPaste", "insertFromDrop" }) |carries| if (std.mem.eql(u8, input_type, carries)) return true;
    return false;
}

/// The focused area of `document` when it is a text control (an input
/// whose value is edited as text, or a textarea).
pub fn focusedTextControl(document: *Instance) ?*Instance {
    const focused = (interfaces.Document.get_activeElement(document) catch return null) orelse return null;
    return if (textControlKind(focused) != .none) focused else null;
}

/// Whether `element` is a text control: an input whose value is edited as
/// text, or a textarea.
pub fn isTextControl(element: *Instance) bool {
    return textControlKind(element) != .none;
}

/// Whether the user may edit the text control `element`.
pub fn isMutableTextControl(element: *Instance) bool {
    return textControlKind(element) != .none and isMutable(element);
}

/// The paste action into the text control `control` (Clipboard API 8.3
/// step 3.1.1): `text` replaces its selection as typed text does, with
/// beforeinput and input of inputType insertFromPaste.
pub fn pasteIntoTextControl(control: *Instance, text: []const u8) void {
    const kind = textControlKind(control);
    if (kind == .none or !isMutable(control)) return;
    insertText(control, kind, text, "insertFromPaste", .user);
}

/// HTML 6.11.5 step 4's drop default action into the text control
/// `control`: `text` goes in as typed text does - at the control's selection,
/// which the caller put at its end - with beforeinput and input of inputType
/// insertFromDrop (Input Events 2).
pub fn dropIntoTextControl(control: *Instance, text: []const u8) void {
    const kind = textControlKind(control);
    if (kind == .none or !isMutable(control)) return;
    if (kind == .selection) {
        var value = getValue(control) orelse return;
        defer value.deinit(control.ctx.allocator);
        const end: u32 = @intCast(form_associated.utf16Length(value.asSlice()));
        dom.form_controls.setEditorSelection(control, .{ .start = end, .end = end, .backward = false });
    }
    insertText(control, kind, text, "insertFromDrop", .user);
}

/// HTML 6.11.5 step 10: a drag began, so the pointer's event stream is
/// suppressed (Pointer Events 3.1.3.3): pointercancel at its target, the
/// implicit release of its capture, then pointerout and pointerleave; the
/// pointer is over nothing until its next move after the drag.
pub fn suppressPointerStream(pointer: *Pointer, modifiers: Modifiers) void {
    const hit = pointer.currentTarget() orelse return;
    const target = capturedOr(pointer, hit);
    if (isReachable(target)) _ = firePointerEventOnly(target, "pointercancel", pointer, modifiers, -1, 0, null);
    _ = implicitlyReleaseCapture(pointer, target, modifiers);
    if (isReachable(target)) {
        _ = firePointerEventOnly(target, "pointerout", pointer, modifiers, -1, 0, null);
        var chain: Ancestors = .{};
        defer chain.deinit();
        chain.take(target);
        for (chain.items()) |element| _ = firePointerEventOnly(element, "pointerleave", pointer, modifiers, -1, 0, null);
    }
    if (nodeDocument(target)) |document| dom.pointer_states.set(document, .hovered, null);
    pointer.stream_ended = true;
}

/// What `pointer`'s buttons went down on is forgotten: their release makes no click,
/// and nothing is being pressed for `:active`.
pub fn forgetPresses(pointer: *Pointer) void {
    for (&pointer.down_targets) |*down| {
        if (down.*) |weak| if (weak.get()) |pressed| if (nodeDocument(pressed)) |document| dom.pointer_states.set(document, .pointed, null);
        down.* = null;
    }
    pointer.press_click_count = 0;
}

/// `buttons` of `pointer`'s have gone up, and nobody said when: the page is not told.
pub fn releaseButtons(pointer: *Pointer, buttons: u16) void {
    pointer.buttons &= ~buttons;
    if (pointer.buttons != 0) return;
    letGoOfControl(pointer);
    forgetPresses(pointer);
    pointer.drag_press = null;
    pointer.compatibility_suppressed = false;
}

/// The cut action's removal in the text control `control` (8.2 step
/// 3.1.2): its selection goes, with beforeinput and input of inputType
/// deleteByCut. Nothing for a collapsed selection.
pub fn deleteByCut(control: *Instance) void {
    const kind = textControlKind(control);
    if (kind == .none or !isMutable(control)) return;
    deleteContent(control, kind, .cut, .user);
}

/// execCommand("insertText" / "insertHTML") while `document`'s focused area
/// is a text control: the text goes into the control at its selection, as
/// typed text does (the maxlength cut, input). The Editing spec's
/// commands act on editing hosts and do not cover text controls; Chrome and
/// Safari run these two in the control's own editor (Blink's inner editor in
/// the control's UA shadow tree, WebKit's the same):
/// constraints/input-maxlength-emoji.html, where Firefox fails as Crane did.
/// Null when no mutable text control is focused (the editing-host path then
/// runs); otherwise whether the command ran.
pub fn execInsertIntoTextControl(document: *Instance, text: []const u8, input_type: []const u8) ?bool {
    return insertIntoFocusedControl(document, text, input_type, .script);
}

/// The user puts `text` into the text control that has the focus with no key
/// for it, as a client does for them (CDP Input.insertText). Null and the
/// answer as `execInsertIntoTextControl`'s.
pub fn insertIntoTextControl(document: *Instance, text: []const u8) ?bool {
    return insertIntoFocusedControl(document, text, "insertText", .user);
}

fn insertIntoFocusedControl(document: *Instance, text: []const u8, input_type: []const u8, by: By) ?bool {
    const focused = focusedTextControlOf(document) orelse return null;
    const kind = textControlKind(focused);
    if (!isMutable(focused)) return false;
    insertText(focused, kind, text, input_type, by);
    return true;
}

/// execCommand("insertLineBreak") or ("insertParagraph") with a text control
/// focused: a text area's line is broken, and an input has none, where the
/// command has run all the same, as in Chrome. Null as for
/// `execInsertIntoTextControl`.
pub fn execBreakLineInTextControl(document: *Instance, input_type: []const u8) ?bool {
    const focused = focusedTextControlOf(document) orelse return null;
    if (!isMutable(focused)) return false;
    if (form_associated.isTextArea(focused)) insertText(focused, textControlKind(focused), "\n", input_type, .script);
    return true;
}

/// execCommand("delete") or ("forwardDelete") with a text control focused:
/// the control's own editor deletes the selection, or the code point before
/// (after) the caret - Backspace's (Delete's) edit, as Chrome, Firefox and
/// Safari run it (Blink's Editor::ExecuteCommand on the inner editor; Gecko's
/// TextEditor::DeleteSelectionAsAction); null when no text control is
/// focused, for the Editing spec's command in an editing host.
pub fn execDeleteInTextControl(document: *Instance, forward: bool) ?bool {
    const focused = focusedTextControlOf(document) orelse return null;
    if (!isMutable(focused)) return false;
    deleteContent(focused, textControlKind(focused), if (forward) .forward else .backward, .script);
    return true;
}

/// The text control `document`'s focused area is, if it is one: the element
/// itself, inside a shadow tree too - document.activeElement would answer its
/// shadow host (selection/fire-selectionchange-event-on-document-if-
/// textcontrol-element-is-in-shadow-tree.html deletes in an input in a shadow
/// root; Chrome 157, Firefox 160 and Safari 27.2 edit its value).
fn focusedTextControlOf(document: *Instance) ?*Instance {
    const focused = focus.designatedAreaOf(document) orelse return null;
    if (textControlKind(focused) == .none) return null;
    return focused;
}

pub fn isNumberInput(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    return std.mem.eql(u8, form_associated.inputType(element, &buffer), "number");
}

fn isSign(c: u8) bool {
    return c == '+' or c == '-';
}

fn isE(c: u8) bool {
    return c == 'e' or c == 'E';
}

// filterNumberText below is translated statement by statement from
// Chromium's Blink NumberInputType::FilterBeforeTextInserted
// (https://github.com/chromium/chromium, revision
// a7b97d6a9a7f7f897c77e2a6218e4cdcb136a099,
// third_party/blink/renderer/core/html/forms/number_input_type.cc), which its
// BSD-3-Clause license allows; also listed in THIRD_PARTY_NOTICES.md. The
// upstream copyright and license, exactly as upstream has them:
//
//  Copyright (C) 2010 Google Inc. All rights reserved.
//  Copyright (C) 2011 Apple Inc. All rights reserved.
//
//  Redistribution and use in source and binary forms, with or without
//  modification, are permitted provided that the following conditions are
//  met:
//
//      * Redistributions of source code must retain the above copyright
//  notice, this list of conditions and the following disclaimer.
//      * Redistributions in binary form must reproduce the above
//  copyright notice, this list of conditions and the following disclaimer
//  in the documentation and/or other materials provided with the
//  distribution.
//      * Neither the name of Google Inc. nor the names of its
//  contributors may be used to endorse or promote products derived from
//  this software without specific prior written permission.
//
//  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
//  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
//  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
//  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
//  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
//  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
//  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
//  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
//  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
//  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
//  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

/// Typing into a number input (HTML 4.10.5.1.12: "User agents must not
/// allow the user to set the value to a non-empty string that is not a valid
/// floating-point number"): the characters of `text` that may stand, given
/// the editor text `current` and the selection the insertion replaces.
/// Translated from Blink number_input_type.cc
/// NumberInputType::FilterBeforeTextInserted (BSD-3; notice above), one
/// character at a time;
/// WebKit NumberInputType::handleBeforeTextInsertedEvent applies the same
/// rules (the-input-element/number-invalid-scientific-key-events.html: Chrome
/// and Safari 4/4). Where WebKit refuses more (a sign in the middle without an
/// 'e'; an 'e' after a leading '+'), Chrome and Firefox (no filter) accept:
/// the majority, so Blink's set. Full-width digit normalization is not done.
fn filterNumberText(allocator: std.mem.Allocator, current: []const u8, selection: [2]u32, text: []const u8, out: *std.ArrayList(u8)) !void {
    // Left and right of the replaced selection.
    var left: std.ArrayList(u8) = .empty;
    defer left.deinit(allocator);
    try left.appendSlice(allocator, current[0..form_associated.byteOffsetOfUtf16(current, selection[0])]);
    const right = current[form_associated.byteOffsetOfUtf16(current, selection[1])..];
    for (text) |c| {
        // StripInvalidNumberCharacters(text, "0123456789.Ee-+").
        if (!(std.ascii.isDigit(c) or c == '.' or isE(c) or isSign(c))) continue;
        const l = left.items;
        if (c == '.') {
            // Another decimal point; an 'e' before the caret; a sign after
            // the caret that does not follow an 'e'.
            if (std.mem.indexOfScalar(u8, l, '.') != null or std.mem.indexOfScalar(u8, right, '.') != null or
                std.mem.indexOfAny(u8, l, "eE") != null or signNotAfterE(right)) continue;
        } else if (isE(c)) {
            // Another 'e'; a decimal point after the caret.
            if (std.mem.indexOfAny(u8, l, "eE") != null or std.mem.indexOfAny(u8, right, "eE") != null or
                std.mem.indexOfScalar(u8, right, '.') != null) continue;
        } else if (isSign(c)) {
            // Two signs already; with an 'e', the caret neither at the start
            // nor just after the 'e'; a sign right after the caret; a
            // leading '+' with an 'e'.
            const signs = std.mem.count(u8, l, "+") + std.mem.count(u8, l, "-") + std.mem.count(u8, right, "+") + std.mem.count(u8, right, "-");
            const has_e = std.mem.indexOfAny(u8, l, "eE") != null or std.mem.indexOfAny(u8, right, "eE") != null;
            if (signs >= 2 or (has_e and !(l.len == 0 or isE(l[l.len - 1]))) or
                (right.len != 0 and isSign(right[0])) or (c == '+' and has_e and l.len == 0)) continue;
        } else {
            // A digit before a leading sign; a digit between an 'e' and its sign.
            if ((l.len == 0 and right.len != 0 and isSign(right[0])) or
                (l.len != 0 and isE(l[l.len - 1]) and right.len != 0 and isSign(right[0]))) continue;
        }
        try left.append(allocator, c);
        try out.append(allocator, c);
    }
}

/// Blink's HasSignNotAfterE: the first sign of `text` is not just after an 'e'.
fn signNotAfterE(text: []const u8) bool {
    for (text, 0..) |c, i| if (isSign(c)) return i == 0 or !isE(text[i - 1]);
    return false;
}

const DeleteDirection = enum { backward, forward, word_backward, word_forward, cut };

/// The UTF-16 length of the code point that starts (`forward`), or ends, at
/// `offset` of `value`.
fn unitsAt(value: []const u8, offset: u32, forward: bool) u32 {
    const byte = form_associated.byteOffsetOfUtf16(value, offset);
    if (forward) {
        if (byte >= value.len) return 0;
        const len = std.unicode.utf8ByteSequenceLength(value[byte]) catch return 1;
        return if (len == 4) 2 else 1;
    }
    if (byte == 0) return 0;
    var start = byte - 1;
    while (start > 0 and value[start] & 0xC0 == 0x80) start -= 1;
    return if (byte - start == 4) 2 else 1;
}

/// Backspace (backward) or Delete (forward): the selection, or the code
/// point, or the word, before (after) the caret.
fn deleteContent(target: *Instance, kind: TextControl, direction: DeleteDirection, by: By) void {
    const input_type = switch (direction) {
        .backward => "deleteContentBackward",
        .forward => "deleteContentForward",
        .word_backward => "deleteWordBackward",
        .word_forward => "deleteWordForward",
        .cut => "deleteByCut",
    };
    var value = getValue(target) orelse return;
    defer value.deinit(target.ctx.allocator);
    const current = value.asSlice();
    const length = form_associated.utf16Length(current);
    var range: [2]u32 = selectionOf(target) orelse .{ length, length };
    if (range[0] == range[1]) {
        switch (direction) {
            .cut => {},
            .backward => range[0] -= unitsAt(current, range[0], false),
            .forward => range[1] += unitsAt(current, range[1], true),
            // As far as the key of a word takes the caret.
            .word_backward => range[0] = wordFrom(target, current, range[0], false),
            .word_forward => range[1] = wordFrom(target, current, range[1], true),
        }
        if (range[0] == range[1]) return;
    }
    if (by == .user) {
        if (!fireInputEvent(target, "beforeinput", input_type, null)) return;
        if (!isConnected(target)) return;
    }
    // A beforeinput listener may replace the value. Keep the pending
    // deletion range, as the previous setRangeText path did, but apply it
    // to the live editor text with both endpoints clamped (HTML 4.10.20,
    // setRangeText steps 5–6). Preserve the pre-batch pending-range policy;
    // browser behavior when the listener moves the caret is unverified.
    var live_value = getValue(target) orelse return;
    defer live_value.deinit(target.ctx.allocator);
    const live_text = live_value.asSlice();
    const live_length = form_associated.utf16Length(live_text);
    range[0] = @min(range[0], live_length);
    range[1] = @min(range[1], live_length);
    if (!editField(target, kind, live_text, range, "", if (direction == .cut) .apart else .deletes)) return;
    _ = fireInputEvent(target, "input", input_type, null);
}

test "an area's coords parse as a list of numbers" {
    // As in WPT the-area-element/area-coords.html.
    const cases = [_]struct { []const u8, []const f64 }{
        .{ "0,0, 50 ;50", &.{ 0, 0, 50, 50 } },
        .{ "", &.{} },
        .{ ",, ;", &.{} },
        .{ "2\x0c2\r\n10\t10", &.{ 2, 2, 10, 10 } },
        // A line tabulation is no delimiter, and ends the number.
        .{ "2\x0b2,3", &.{ 2, 3 } },
        .{ "='2a2b20,-3.5px,.4,1e1' abc,%7%", &.{ 2, -3.5, 0.4, 10, 0, 7 } },
    };
    for (cases) |case| {
        const coords = try parseCoords(std.testing.allocator, case[0]);
        defer std.testing.allocator.free(coords);
        try std.testing.expectEqualSlices(f64, case[1], coords);
    }
}

test "button bits follow UI Events' buttons" {
    try std.testing.expectEqual(@as(u16, 1), buttonBit(0));
    try std.testing.expectEqual(@as(u16, 4), buttonBit(1));
    try std.testing.expectEqual(@as(u16, 2), buttonBit(2));
    try std.testing.expectEqual(@as(u16, 8), buttonBit(3));
    try std.testing.expectEqual(@as(u16, 16), buttonBit(4));
}

test "the code point before or after a caret, in UTF-16 units" {
    try std.testing.expectEqual(@as(u32, 1), unitsAt("ab", 2, false));
    try std.testing.expectEqual(@as(u32, 0), unitsAt("ab", 0, false));
    try std.testing.expectEqual(@as(u32, 1), unitsAt("ab", 0, true));
    try std.testing.expectEqual(@as(u32, 0), unitsAt("ab", 2, true));
    // U+1F600 is two UTF-16 code units.
    try std.testing.expectEqual(@as(u32, 2), unitsAt("a\u{1F600}", 3, false));
    try std.testing.expectEqual(@as(u32, 2), unitsAt("\u{1F600}b", 0, true));
}

test {
    // Their own tests run with these.
    _ = @import("touch_pan.zig");
    _ = @import("forms/date_parts.zig");
    _ = @import("forms/validity.zig");
}
