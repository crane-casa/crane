//! The Input domain on page sessions (tmp/plans/cdp-part1-design.md 3.7):
//! a device's events, through src/html/user_input.zig - trusted UI Events
//! with their default actions, as a real keyboard's and mouse's - never
//! script on the page (AGENTS.md "No invented paths").
//!
//! Chrome's InputHandler (content/browser/devtools/protocol/
//! input_handler.cc at 1573cd1f5f85, BSD-3-Clause) turns each command into a
//! native input event for the page's widget; Blink's EventHandler then targets
//! it. The checks of a command's parameters follow that file, with the texts of
//! its errors (THIRD_PARTY_NOTICES.md). Here:
//! - dispatchKeyEvent: keyDown / rawKeyDown / keyUp go to user_input's
//!   keyDown / keyUp on the tab's document (the key target is the focused
//!   area); `char` inserts its text as a committed composition does. The
//!   editor's `commands` that a client names - Playwright does on macOS - run in
//!   place of what the key does by itself (html/editor_command.zig).
//! - insertText: the text goes into the focused text control or editing
//!   host with beforeinput/input "insertText", no key events (Chrome:
//!   InputHandler::InsertText -> WidgetInputHandler::ImeCommitText).
//! - dispatchMouseEvent: the event goes where the platform's hit test puts
//!   the point. With no renderer there is nothing at any point, so nothing
//!   is hit and no event fires (decision D7, the user 2026-11-21 6:14 PM ET);
//!   the testing platform keeps its no-layout stand-in - the document's root
//!   element - as the WPT runner's test driver does (the user's ruling of
//!   2026-10-27). A press carries its clickCount as the device's click
//!   count (the events' `detail`; 2 adds a dblclick; 0, CDP's default, is a
//!   press with no click), and mouseWheel turns the wheel: one trusted
//!   `wheel` at the hit (user_input.wheel), deltaMode DOM_DELTA_PIXEL - Chrome
//!   makes a precise-pixel WebMouseWheelEvent of it.
//! - dispatchTouchEvent: the contacts of a touch screen (user_input.touchFrame),
//!   by the client's numbers for them.
//! - setInterceptDrags and dispatchDragEvent (GitHub #720): a drag that the mouse
//!   begins is told to the client and is its own to direct from then on; with none
//!   in progress its commands bring one in from outside, with data and files
//!   (html/drag_and_drop.zig `direct`).

const std = @import("std");
const html = @import("html");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const platform = @import("platform");
const PageSession = @import("../page_session.zig").PageSession;
const protocol = @import("../protocol/root.zig");
const json_rpc = @import("../json_rpc.zig");
const dispatch_mod = @import("../dispatch.zig");
const dom_domain = @import("dom.zig");

const user_input = html.user_input;
const drag_and_drop = html.drag_and_drop;
const Weak = user_input.Weak;
const I = protocol.Input;

/// Per-session state of the domain: the session's keyboard and mouse.
pub const State = struct {
    keyboard: user_input.Keyboard = .{},
    pointer: user_input.Pointer = .{ .stays = true },
    /// The contacts of the session's touch screen, each with the client's number
    /// for it (`Pointer.touch_identifier`), lowest first. OWNED.
    touches: std.ArrayListUnmanaged(*user_input.Pointer) = .empty,
    /// Where the last tap left the legacy mouse (`Pointer.legacy_mouse`): the next
    /// one is another contact's.
    tapped: ?Weak = null,
    /// What drags in from outside the page. A device of its own, for the mouse is
    /// free meanwhile. OWNED, while its drag lasts.
    outside: ?*user_input.Pointer = null,
    /// The input events this session queued that have not run yet
    /// (`InputEvent`): the session's end detaches them.
    queued: std.ArrayListUnmanaged(*InputEvent) = .empty,
};

pub fn sessionEnded(session: *PageSession) void {
    const state = &session.states.Input;
    user_input.pointerGone(&state.pointer);
    while (state.touches.pop()) |touch| letGo(session, touch);
    state.touches.deinit(session.allocator);
    if (state.outside) |pointer| letGo(session, pointer);
    state.outside = null;
    for (state.queued.items) |event| event.session = null;
    state.queued.deinit(session.allocator);
}

/// A device that the session made is gone.
fn letGo(session: *PageSession, pointer: *user_input.Pointer) void {
    user_input.pointerGone(pointer);
    session.allocator.destroy(pointer);
}

/// One Input.dispatchKeyEvent, dispatchMouseEvent, dispatchTouchEvent,
/// dispatchDragEvent or cancelDragging, queued as an input event's task on the
/// page's window event loop (TaskSource.user_input) and answered once it ran, as
/// Chrome answers it: its InputHandler sends the event through the widget to the
/// renderer's input queue and replies when the renderer acknowledged it
/// (content/browser/devtools/protocol/input_handler.cc DispatchKeyEvent/
/// DispatchMouseEvent with their callbacks; the renderer's queue:
/// third_party/blink/renderer/platform/widget/input/
/// widget_input_handler_manager.cc, the widget scheduler's InputTaskRunner).
/// The loop orders it by its input rule (src/browser/event_loop.zig
/// `inputFirst`; lane loop1). OWNED by the loop's task until it runs or is
/// dropped; the session's end detaches it (it then answers nothing).
const InputEvent = struct {
    allocator: std.mem.Allocator,
    session: ?*PageSession,
    what: What,
    /// What `what` borrows, and what running it needs.
    arena: std.heap.ArenaAllocator,
    /// A key's `commands` (user_input.Key.commands), as many as a key has.
    commands: [4]user_input.EditorCommand = undefined,
    command_count: usize = 0,

    const What = union(enum) {
        key: Command(I.dispatchKeyEvent),
        mouse: Command(I.dispatchMouseEvent),
        touch: Command(I.dispatchTouchEvent),
        drag: Command(I.dispatchDragEvent),
        cancel_drag: Command(I.cancelDragging),
    };

    fn Command(comptime C: type) type {
        return struct { params: C.Params, reply: dispatch_mod.Reply(C) };
    }

    /// `params` live in the command's arena: the event keeps a copy.
    fn create(session: *PageSession, comptime kind: std.meta.Tag(What), params: anytype, reply: anytype) !*InputEvent {
        const allocator = eventAllocator(session) orelse return session.fail("Target closed");
        const event = try allocator.create(InputEvent);
        event.* = .{ .allocator = allocator, .session = session, .arena = .init(allocator), .what = undefined };
        errdefer event.destroy();
        event.what = @unionInit(What, @tagName(kind), .{ .params = try copy(event.arena.allocator(), params), .reply = reply });
        return event;
    }

    /// `value` with the slices that it names, of `arena`'s own.
    fn copy(arena: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!@TypeOf(value) {
        const T = @TypeOf(value);
        switch (@typeInfo(T)) {
            .optional => return if (value) |some| try copy(arena, some) else null,
            .pointer => |pointer| {
                const out = try arena.alloc(pointer.child, value.len);
                for (out, value) |*to, from| to.* = if (pointer.child == u8) from else try copy(arena, from);
                return out;
            },
            .@"struct" => |info| {
                var out = value;
                inline for (info.field_names) |name| @field(out, name) = try copy(arena, @field(value, name));
                return out;
            },
            else => return value,
        }
    }

    fn queue(session: *PageSession, event: *InputEvent) !void {
        const document = tabDocument(session) orelse return session.fail("Target closed");
        const loop = document.ctx.getOptionalEventLoop() orelse return session.fail("Target closed");
        try session.states.Input.queued.append(session.allocator, event);
        loop.queueTask(.{ .callback = run, .context = event, .drop = drop, .source = .user_input });
    }

    fn forget(self: *InputEvent) void {
        const session = self.session orelse return;
        const queued = &session.states.Input.queued;
        for (queued.items, 0..) |event, i| {
            if (event != self) continue;
            _ = queued.swapRemove(i);
            break;
        }
    }

    fn run(context: ?*anyopaque) void {
        const self: *InputEvent = @ptrCast(@alignCast(context.?));
        defer self.destroy();
        self.forget();
        const session = self.session orelse return self.dropReply();
        session.enter();
        defer session.leave();
        const arena = self.arena.allocator();
        switch (self.what) {
            .key => |k| answer(session, k.reply, dispatchKeyNow(session, k.params, self.commands[0..self.command_count])),
            .mouse => |m| answer(session, m.reply, dispatchMouseNow(session, m.params, arena)),
            .touch => |t| answer(session, t.reply, dispatchTouchNow(session, t.params)),
            .drag => |d| answer(session, d.reply, dispatchDragNow(session, d.params, arena)),
            .cancel_drag => |c| answer(session, c.reply, cancelDraggingNow(session)),
        }
    }

    fn answer(session: *PageSession, reply: anytype, result: anytype) void {
        if (result) |value| reply.ok(value) else |_| answerFailure(session, reply);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *InputEvent = @ptrCast(@alignCast(context.?));
        self.forget();
        self.dropReply();
        self.destroy();
    }

    fn dropReply(self: *InputEvent) void {
        switch (self.what) {
            inline else => |w| w.reply.drop(),
        }
    }

    fn destroy(self: *InputEvent) void {
        self.arena.deinit();
        self.allocator.destroy(self);
    }
};

/// The allocator a queued input event comes from: its Browser's, which
/// outlives every task of the Browser's loop (the loop's end drops them),
/// where the session may end first.
fn eventAllocator(session: *PageSession) ?std.mem.Allocator {
    const b = session.browser orelse return null;
    return b.allocator;
}

/// Answer `reply` with the failure the dispatch recorded on `session`, as the
/// dispatcher answers a handler's error.
fn answerFailure(session: *PageSession, reply: anytype) void {
    defer session.failure.len = 0;
    const message = if (session.failure.len != 0) session.failure.message() else "Input dispatch failed";
    dispatch_mod.sendError(reply.link, reply.id, session.failure.code, message, null);
    reply.link.release();
}

/// CDP's modifiers bit field: Alt=1, Ctrl=2, Meta/Command=4, Shift=8.
fn modifiersOf(bits: ?i64) user_input.Modifiers {
    const m = bits orelse 0;
    return .{ .alt = m & 1 != 0, .ctrl = m & 2 != 0, .meta = m & 4 != 0, .shift = m & 8 != 0 };
}

/// The tab's active document (its top-level traversable's).
fn tabDocument(session: *PageSession) ?*runtime.Instance {
    const b = session.browser orelse return null;
    const navigables = dom.browser_state.existingNavigablesIn(b.scope) orelse return null;
    const bc = navigables.byId(session.tab) orelse return null;
    const document = bc.getActiveDocument() orelse return null;
    return @ptrCast(@alignCast(document));
}

pub fn dispatchKeyEvent(session: *PageSession, params: I.dispatchKeyEvent.Params, reply: dispatch_mod.Reply(I.dispatchKeyEvent)) !void {
    const event = try InputEvent.create(session, .key, params, reply);
    errdefer event.destroy();
    // One that is not carried out ends them, as in Blink.
    for (params.commands orelse &.{}) |name| {
        if (event.command_count == event.commands.len) break;
        event.commands[event.command_count] = user_input.EditorCommand.named(name) orelse break;
        event.command_count += 1;
    }
    try InputEvent.queue(session, event);
}

fn dispatchKeyNow(session: *PageSession, params: I.dispatchKeyEvent.Params, commands: []const user_input.EditorCommand) !I.dispatchKeyEvent.Result {
    const document = tabDocument(session) orelse return session.fail("Target closed");
    const modifiers = modifiersOf(params.modifiers);
    // Chrome's InputHandler: a key named nowhere is "Unidentified".
    const key: user_input.Key = .{
        .key = params.key orelse "Unidentified",
        .code = params.code orelse "",
        .location = std.math.lossyCast(u32, params.location orelse 0),
        .key_code = std.math.lossyCast(u32, params.windowsVirtualKeyCode orelse 0),
        // keyDown carries its text (keypress, insertion); rawKeyDown does
        // not - a `char` event brings it.
        .text = switch (params.type) {
            .keyDown => if (params.text) |t| (if (t.len > 0) t else null) else null,
            else => null,
        },
        .repeat = params.autoRepeat orelse false,
        .commands = commands,
    };
    const keyboard = &session.states.Input.keyboard;
    switch (params.type) {
        .keyDown, .rawKeyDown => user_input.keyDown(keyboard, document, key, modifiers),
        .keyUp => user_input.keyUp(keyboard, document, key, modifiers),
        .char => if (params.text) |text| insert(document, text),
    }
    return .{};
}

pub fn insertText(session: *PageSession, params: I.insertText.Params) !I.insertText.Result {
    const document = tabDocument(session) orelse return session.fail("Target closed");
    if (params.text.len > 0) insert(document, params.text);
    return .{};
}

/// Committed text goes where a key would: into the text control that has the
/// focus, in the tab's document or in a frame's, else into the editing host that
/// the key target is in (beforeinput/input "insertText").
fn insert(document: *runtime.Instance, text: []const u8) void {
    const target = user_input.keyTarget(document) orelse return;
    const focused = (interfaces.Node.get_ownerDocument(target) catch null) orelse document;
    if (user_input.insertIntoTextControl(focused, text) != null) return;
    if (html.execcommand.isEditableTarget(target)) html.execcommand.typeByKey(target, text);
}

/// Chrome's checks, in its order (content/browser/devtools/protocol/
/// input_handler.cc CreateWebMouseEvent, BSD-3; its messages): a wheel needs
/// both deltas and float-sized ones; any other event's pointer properties
/// must be in their ranges.
fn checkMouseParams(session: *PageSession, params: I.dispatchMouseEvent.Params) !void {
    if (params.type == .mouseWheel) {
        const dx = params.deltaX orelse return session.failWithCode(.invalid_params, "'deltaX' and 'deltaY' are expected for mouseWheel event");
        const dy = params.deltaY orelse return session.failWithCode(.invalid_params, "'deltaX' and 'deltaY' are expected for mouseWheel event");
        const max: f64 = std.math.floatMax(f32);
        if (!(@abs(dx) <= max) or !(@abs(dy) <= max)) return session.failWithCode(.invalid_params, "Wheel deltas exceed the supported range");
        return;
    }
    try checkContact(session, params);
}

/// ValidatePointerEventProperties of the same file, for a mouse event or a touch
/// point.
fn checkContact(session: *PageSession, contact: anytype) !void {
    if (contact.force) |f| if (!(f >= 0 and f <= 1)) return session.failWithCode(.invalid_params, "'force' should be in the range of [0,1]");
    if (contact.tangentialPressure) |t| if (!(t >= -1 and t <= 1)) return session.failWithCode(.invalid_params, "'tangential_pressure' should be in the range of [-1,1]");
    if (contact.tiltX) |t| if (!(t >= -90 and t <= 90)) return session.failWithCode(.invalid_params, "'tilt_x' should be in the range of [-90,90]");
    if (contact.tiltY) |t| if (!(t >= -90 and t <= 90)) return session.failWithCode(.invalid_params, "'tilt_y' should be in the range of [-90,90]");
    if (contact.twist) |t| if (!(t >= 0 and t <= 359)) return session.failWithCode(.invalid_params, "'twist' should be in the range of [0,359]");
}

pub fn dispatchMouseEvent(session: *PageSession, params: I.dispatchMouseEvent.Params, reply: dispatch_mod.Reply(I.dispatchMouseEvent)) !void {
    // Chrome checks the params before it sends the event.
    try checkMouseParams(session, params);
    const event = try InputEvent.create(session, .mouse, params, reply);
    errdefer event.destroy();
    try InputEvent.queue(session, event);
}

fn dispatchMouseNow(session: *PageSession, params: I.dispatchMouseEvent.Params, arena: std.mem.Allocator) !I.dispatchMouseEvent.Result {
    const document = tabDocument(session) orelse return session.fail("Target closed");
    const root = dom.document_internals.getDocumentElement(document) orelse return .{};
    const modifiers = modifiersOf(params.modifiers);
    const pointer = &session.states.Input.pointer;
    const hit = hitAt(document, params.x, params.y) orelse outside: {
        // Past the edge of the page. A press, a release, and a move with a button down are the root element's there (GitHub #2381; all three browsers): the button
        // holds the mouse, so that a selection, a slider and what a page drags itself go on, and end where they are let go of. Without one the page is left.
        if (platform.capabilities.layout == .unsupported or params.type == .mouseWheel or pointer.drag != null) return .{};
        if (params.type != .mouseMoved or (pointer.buttons != 0 and (params.buttons orelse 1) != 0)) break :outside root;
        pointer.place(.{ .origin = Weak.of(root), .x = params.x, .y = params.y, .from_viewport = true });
        user_input.releaseButtons(pointer, pointer.buttons);
        user_input.pointerLeft(pointer, modifiers);
        return .{};
    };
    // The device's report with the event (input_handler.cc: pointer_type,
    // force, tangential pressure, tilt, twist on the WebMouseEvent; a mouse
    // by default, whose pressure Pointer Events gives as 0.5 while a button
    // is down).
    pointer.pointer_type = if (params.pointerType) |t| switch (t) {
        .pen => .pen,
        .mouse => .mouse,
    } else .mouse;
    pointer.pressure = if (params.force) |f| @floatCast(f) else null;
    pointer.tangential_pressure = if (params.tangentialPressure) |t| @floatCast(t) else 0;
    pointer.tilt_x = if (params.tiltX) |t| std.math.lossyCast(i32, @round(t)) else null;
    pointer.tilt_y = if (params.tiltY) |t| std.math.lossyCast(i32, @round(t)) else null;
    pointer.twist = std.math.lossyCast(i32, params.twist orelse 0);
    const button = buttonIndex(params.button orelse .none);
    const bit: u16 = if (button) |b| user_input.buttonBit(b) else 0;
    if (params.type == .mousePressed) {
        // A client that directs a drag and presses again has given it up (Chrome
        // cancels it for a press of the user's, InputHandler::DragController::
        // OnInputEvent; for a client's the page would hear no mouse any more).
        if (drag_and_drop.isDirected(pointer)) drag_and_drop.cancel(pointer, modifiers, .both);
        // What is pressed has come up before: a client need not say so. Playwright
        // does not, of the button whose drag it has dropped.
        user_input.releaseButtons(pointer, pointer.buttons & bit);
    } else if (params.type == .mouseMoved and pointer.drag == null) {
        // Its `buttons`, where it gives any, says it too.
        if (params.buttons) |down| user_input.releaseButtons(pointer, pointer.buttons & ~@as(u16, @truncate(@as(u64, @bitCast(down)))));
    }
    pointer.place(.{ .origin = Weak.of(root), .x = params.x, .y = params.y, .from_viewport = true });
    switch (params.type) {
        .mouseMoved => {
            user_input.pointerMove(pointer, hit, modifiers);
            if (drag_and_drop.takeHandedOver(pointer)) |drag| try tellOfDrag(session, drag, arena);
        },
        .mousePressed, .mouseReleased => {
            // A press or release where the pointer is not yet: Chrome finds
            // the element there, and tells the page of no move.
            const over = pointer.currentTarget();
            // (A drag has the pointer where it was moved to: its stream of
            // events has ended for the page alone, and the release is no move.)
            if (over == null or over.? != hit or (pointer.stream_ended and pointer.drag == null)) {
                // The events that bring it there say of the button what the press says, or the release.
                const before = pointer.buttons;
                defer pointer.buttons = before;
                if (params.type == .mousePressed) pointer.buttons |= bit else pointer.buttons &= ~bit;
                user_input.pointerFound(pointer, hit, modifiers);
            } else if (!pointer.needs_over) html.still_pointer.placed(pointer, hit);
            if (button == null) return .{};
            if (params.type == .mousePressed) {
                // The click count the press reports: its mousedown's,
                // mouseup's and click's detail (input_handler.cc
                // "click_count = click_count.value_or(0)"; Blink's
                // SetClickCount at the press).
                pointer.click_count = std.math.lossyCast(u31, params.clickCount orelse 0);
                user_input.pointerDown(pointer, button.?, modifiers);
            } else user_input.pointerUp(pointer, button.?, modifiers);
        },
        // One wheel event at the hit: Chrome's precise-pixel
        // WebMouseWheelEvent (delta_units kScrollByPrecisePixel ->
        // DOM_DELTA_PIXEL), its deltas negated there and back again by
        // Blink's WheelEvent (delta_x = -deltaX; WheelEvent deltaX =
        // -delta_x), so the DOM sees CDP's deltaX and deltaY; the phase-ended
        // event Chrome adds has no deltas and makes no DOM event. Its
        // default action, scrolling, is geometry: the renderer's.
        .mouseWheel => _ = user_input.wheel(pointer, hit, .{ .x = params.deltaX.?, .y = params.deltaY.?, .mode = 0 }, modifiers),
    }
    return .{};
}

// ============================================================================
// Touches
// ============================================================================

/// The contacts that one touch event has (blink::WebTouchEvent::kTouchesLengthCap).
const most_contacts = 16;

/// The largest number that a client may give a contact (ui::MotionEvent::
/// MAX_POINTER_ID).
const largest_contact = 31;

/// Chrome's checks (input_handler.cc CreateWebTouchEvents, BSD-3; its messages),
/// but those that depend on what is down (`dispatchTouchNow`). Its touchEnd may
/// name the contacts that end, though the protocol says that it must not:
/// Puppeteer's does.
fn checkTouchParams(session: *PageSession, params: I.dispatchTouchEvent.Params) !void {
    const points = params.touchPoints;
    switch (params.type) {
        .touchStart, .touchMove => if (points.len == 0) return session.failWithCode(.invalid_params, "TouchStart and TouchMove must have at least one touch point."),
        .touchCancel => if (points.len != 0) return session.failWithCode(.invalid_params, "TouchCancel must not have any touch points."),
        .touchEnd => {},
    }
    var numbered: usize = 0;
    for (points, 0..) |point, i| {
        const id = point.id orelse @as(f64, @floatFromInt(i));
        numbered += @intFromBool(point.id != null);
        if (!(id >= 0 and id <= largest_contact)) return session.failWithCode(.invalid_params, "TouchPoint id is out of valid range.");
        if (!isFloat(point.x) or !isFloat(point.y)) return session.failWithCode(.invalid_params, "Invalid coordinates");
        if (!isFloat(point.radiusX orelse 1) or !isFloat(point.radiusY orelse 1) or !isFloat(point.rotationAngle orelse 0)) return session.failWithCode(.invalid_params, "Invalid touch point dimensions");
        try checkContact(session, point);
    }
    if (numbered != 0 and numbered != points.len) return session.failWithCode(.invalid_params, "All or none of the provided TouchPoints must supply ids.");
}

fn isFloat(value: f64) bool {
    return @abs(value) <= std.math.floatMax(f32);
}

pub fn dispatchTouchEvent(session: *PageSession, params: I.dispatchTouchEvent.Params, reply: dispatch_mod.Reply(I.dispatchTouchEvent)) !void {
    try checkTouchParams(session, params);
    const event = try InputEvent.create(session, .touch, params, reply);
    errdefer event.destroy();
    try InputEvent.queue(session, event);
}

/// What a touch screen reports: each contact that the command presses or lifts is
/// a touch event of its own, in the order of their numbers, as in Chrome ("One event
/// per any changed point ... is generated"); those that it moves are one, for a
/// browser gives a frame's moves to the page together.
fn dispatchTouchNow(session: *PageSession, params: I.dispatchTouchEvent.Params) !I.dispatchTouchEvent.Result {
    const document = tabDocument(session) orelse return session.fail("Target closed");
    const modifiers = modifiersOf(params.modifiers);
    const touches = &session.states.Input.touches;
    if (params.type != .touchStart and touches.items.len == 0) return session.failWithCode(.invalid_params, "Must send a TouchStart first to start a new touch.");
    if (params.type == .touchCancel) {
        for (touches.items) |touch| touch.touch_change = .cancelled;
        deliver(session, modifiers);
        return .{};
    }
    if (params.touchPoints.len == 0) {
        while (touches.items.len != 0) {
            touches.items[0].touch_change = .released;
            deliver(session, modifiers);
        }
        return .{};
    }
    var moved = false;
    for (0..largest_contact + 1) |number| {
        // The last that has the number, as in Chrome.
        const point = for (0..params.touchPoints.len) |i| {
            const at = params.touchPoints.len - 1 - i;
            const id: i64 = if (params.touchPoints[at].id) |given| std.math.lossyCast(i64, given) else @intCast(at);
            if (id == number) break params.touchPoints[at];
        } else continue;
        const down = contactOf(session, @intCast(number));
        const change: user_input.TouchChange = if (params.type == .touchEnd) .released else if (down != null) .moved else .pressed;
        if (change != .moved and moved) {
            deliver(session, modifiers);
            moved = false;
        }
        const touch = down orelse made: {
            if (change == .released) return session.failWithCode(.invalid_params, "There is no touch with that id to end.");
            if (touches.items.len == most_contacts) return session.fail("Exceeded maximum touch points limit of 16");
            break :made try newContact(session, document, @intCast(number));
        };
        if (!put(touch, document, point) and change == .moved) continue;
        touch.touch_change = change;
        if (change == .moved) moved = true else deliver(session, modifiers);
    }
    if (moved) deliver(session, modifiers);
    return .{};
}

fn contactOf(session: *PageSession, number: i32) ?*user_input.Pointer {
    for (session.states.Input.touches.items) |touch| if (touch.touch_identifier == number) return touch;
    return null;
}

fn newContact(session: *PageSession, document: *runtime.Instance, number: i32) !*user_input.Pointer {
    const touches = &session.states.Input.touches;
    const touch = try session.allocator.create(user_input.Pointer);
    errdefer session.allocator.destroy(touch);
    touch.* = .{ .pointer_id = user_input.unusedPointerId(document), .pointer_type = .touch, .touch_identifier = number };
    const at = for (touches.items, 0..) |other, i| {
        if (other.touch_identifier.? > number) break i;
    } else touches.items.len;
    try touches.insert(session.allocator, at, touch);
    return touch;
}

/// `touch` is where the client says, with what it says of it. Whether it is
/// elsewhere than it was.
fn put(touch: *user_input.Pointer, document: *runtime.Instance, point: I.TouchPoint) bool {
    if (touch.position) |before| if (before.x == point.x and before.y == point.y) return false;
    const root = dom.document_internals.getDocumentElement(document) orelse return false;
    touch.touch_hit = if (hitAt(document, point.x, point.y)) |hit| Weak.of(hit) else null;
    touch.place(.{ .origin = Weak.of(root), .x = point.x, .y = point.y, .from_viewport = true });
    // The protocol's defaults: a radius of 1 and the whole force.
    touch.width = 2 * (point.radiusX orelse 1);
    touch.height = 2 * (point.radiusY orelse 1);
    touch.pressure = @floatCast(point.force orelse 1);
    touch.rotation_angle = @floatCast(point.rotationAngle orelse 0);
    touch.tangential_pressure = @floatCast(point.tangentialPressure orelse 0);
    touch.tilt_x = if (point.tiltX) |t| std.math.lossyCast(i32, @round(t)) else null;
    touch.tilt_y = if (point.tiltY) |t| std.math.lossyCast(i32, @round(t)) else null;
    touch.twist = std.math.lossyCast(i32, point.twist orelse 0);
    return true;
}

/// One touch event of every contact, each with the change that it has; those that
/// have lifted are gone after it.
fn deliver(session: *PageSession, modifiers: user_input.Modifiers) void {
    const state = &session.states.Input;
    // Those of now: script runs, and may wait.
    var buffer: [most_contacts]*user_input.Pointer = undefined;
    const contacts = buffer[0..state.touches.items.len];
    @memcpy(contacts, state.touches.items);
    for (contacts) |touch| touch.legacy_mouse = state.tapped;
    user_input.touchFrame(contacts, modifiers);
    var i: usize = 0;
    while (i < state.touches.items.len) {
        const touch = state.touches.items[i];
        if (touch.legacy_mouse) |over| state.tapped = over;
        if (touch.in_contact) {
            i += 1;
            continue;
        }
        _ = state.touches.orderedRemove(i);
        letGo(session, touch);
    }
}

// ============================================================================
// Drags that the client directs
// ============================================================================

/// The operations of a drag, as CDP counts them (blink::DragOperationsMask), and
/// as effectAllowed names them.
const Effects = struct { mask: i64, name: []const u8 };
const effects = [_]Effects{
    .{ .mask = 0, .name = "none" },     .{ .mask = 1, .name = "copy" },      .{ .mask = 2, .name = "link" },      .{ .mask = 16, .name = "move" },
    .{ .mask = 3, .name = "copyLink" }, .{ .mask = 17, .name = "copyMove" }, .{ .mask = 18, .name = "linkMove" }, .{ .mask = 19, .name = "all" },
};

/// Every operation: what a drag allows whose source has not said.
const every_operation = -1;

fn maskOf(name: []const u8) i64 {
    for (effects[0 .. effects.len - 1]) |effect| if (std.mem.eql(u8, effect.name, name)) return effect.mask;
    return every_operation;
}

fn effectsOf(mask: i64) []const u8 {
    for (effects) |effect| if (effect.mask == mask & 19) return effect.name;
    return "none";
}

pub fn setInterceptDrags(session: *PageSession, params: I.setInterceptDrags.Params) !I.setInterceptDrags.Result {
    session.states.Input.pointer.hands_drags_over = params.enabled;
    return .{};
}

/// Input.dragIntercepted: the strings that the page drags. A File that a page put
/// among them is not told of, as in Chrome (InputHandler::StartDragging).
fn tellOfDrag(session: *PageSession, drag: drag_and_drop.HandedOver, arena: std.mem.Allocator) !void {
    var items: std.ArrayList(I.DragDataItem) = .empty;
    for (drag.store.items.items) |item| if (item.kind == .text) try items.append(arena, .{ .mimeType = item.type_string, .data = item.data.text });
    session.emit(I.dragIntercepted, .{ .data = .{ .items = items.items, .dragOperationsMask = maskOf(drag.allowed_effects) } });
}

pub fn dispatchDragEvent(session: *PageSession, params: I.dispatchDragEvent.Params, reply: dispatch_mod.Reply(I.dispatchDragEvent)) !void {
    // The browser reads the files that the client names, as for
    // DOM.setFileInputFiles.
    if (comptime platform.capabilities.file_picker == .unsupported) {
        if (params.data.files) |files| if (files.len != 0) return session.failWithCode(.invalid_params, "Not allowed");
    }
    const event = try InputEvent.create(session, .drag, params, reply);
    errdefer event.destroy();
    try InputEvent.queue(session, event);
}

fn dispatchDragNow(session: *PageSession, params: I.dispatchDragEvent.Params, arena: std.mem.Allocator) !I.dispatchDragEvent.Result {
    const document = tabDocument(session) orelse return session.fail("Target closed");
    const root = dom.document_internals.getDocumentElement(document) orelse return .{};
    const state = &session.states.Input;
    const modifiers = modifiersOf(params.modifiers);
    const at: user_input.Position = .{ .origin = Weak.of(root), .x = params.x, .y = params.y, .from_viewport = true };
    if (params.type == .dragCancel) {
        const pointer = if (state.pointer.drag != null) &state.pointer else state.outside orelse return .{};
        pointer.place(at);
        drag_and_drop.cancel(pointer, modifiers, .source_only);
        endOutside(session);
        return .{};
    }
    const hit = hitAt(document, params.x, params.y) orelse return .{};
    const texts = try arena.alloc(drag_and_drop.Given.Text, params.data.items.len);
    for (texts, params.data.items) |*text, item| text.* = .{ .type = item.mimeType, .data = item.data };
    const pointer = if (state.pointer.drag != null) &state.pointer else state.outside orelse made: {
        const made = try session.allocator.create(user_input.Pointer);
        made.* = .{};
        state.outside = made;
        break :made made;
    };
    defer endOutside(session);
    pointer.place(at);
    try drag_and_drop.direct(pointer, hit, .{ .texts = texts, .files = params.data.files orelse &.{}, .effects = effectsOf(params.data.dragOperationsMask) }, modifiers, switch (params.type) {
        .drop => .drop,
        else => .over,
    });
    return .{};
}

/// What dragged from outside is gone with its drag.
fn endOutside(session: *PageSession) void {
    const pointer = session.states.Input.outside orelse return;
    if (pointer.drag != null) return;
    session.states.Input.outside = null;
    letGo(session, pointer);
}

pub fn cancelDragging(session: *PageSession, params: I.cancelDragging.Params, reply: dispatch_mod.Reply(I.cancelDragging)) !void {
    const event = try InputEvent.create(session, .cancel_drag, params, reply);
    errdefer event.destroy();
    try InputEvent.queue(session, event);
}

/// Chrome: DragTargetDragLeave, then DragSourceEndedAt with no operation.
fn cancelDraggingNow(session: *PageSession) !I.cancelDragging.Result {
    const state = &session.states.Input;
    drag_and_drop.cancel(&state.pointer, .{}, .both);
    if (state.outside) |pointer| drag_and_drop.cancel(pointer, .{}, .both);
    endOutside(session);
    return .{};
}

/// UI Events' `button` numbering.
fn buttonIndex(button: I.MouseButton) ?u3 {
    return switch (button) {
        .none => null,
        .left => 0,
        .middle => 1,
        .right => 2,
        .back => 3,
        .forward => 4,
    };
}

/// What the platform's hit test puts at (x, y) in the tab's viewport.
fn hitAt(document: *runtime.Instance, x: f64, y: f64) ?*runtime.Instance {
    if (comptime platform.capabilities.layout != .unsupported) {
        // The renderer's hit test, in a frame that is there too - the HTML
        // headless renderer's estimated boxes (the D7 reversal,
        // tmp/plans/geo-design.md 0; GitHub #511).
        return html.pointer_point.elementAt(document, .{ .x = x, .y = y });
    }
    // Decision D7: no renderer, nothing at any point - except on the
    // testing platform, whose stand-in is the root element.
    if (comptime std.mem.eql(u8, platform.name, "testing")) {
        return dom.document_internals.getDocumentElement(document);
    }
    return null;
}

// ============================================================================
// In-process MCP element-targeted trusted input (User Ruling Option 2,
// 2026-11-23 12:51 PM ET, tmp/plans/mcp1-design.md §6 & §11)
// ============================================================================

const private_methods = [_]struct { name: []const u8, handle: *const fn (session: *PageSession, params: std.json.ObjectMap) anyerror!void }{
    .{ .name = "Input._craneCheckElement", .handle = handleCheckElement },
    .{ .name = "Input._craneClickElement", .handle = handleClickElement },
    .{ .name = "Input._craneHoverElement", .handle = handleHoverElement },
    .{ .name = "Input._craneDragStart", .handle = handleDragStart },
    .{ .name = "Input._craneDragDrop", .handle = handleDragDrop },
};

/// What `dispatchRaw` may take: a command of the domain that has no function here is refused at once (dispatch.handles).
pub const raw_methods = names: {
    var names: [private_methods.len][]const u8 = undefined;
    for (&names, private_methods) |*name, private| name.* = private.name;
    break :names names;
};

/// Local-only commands invoked exclusively by Crane's in-process MCP server
/// (`SessionLink.is_local == true`). External WebSocket/pipe CDP clients
/// always receive standard method-not-found (-32601).
///
/// Why private methods (lane mcp4, 2026-12-01): no public CDP method can
/// target an element without geometry. Puppeteer's ElementHandle.click
/// (what chrome-devtools-mcp v1.13.0's click, hover, drag and fill run)
/// takes the centre of the element's first getClientRects() box and sends
/// Input.dispatchMouseEvent there for the browser to hit-test; with no
/// layout capability Crane's getClientRects is empty, DOM.getContentQuads
/// and getBoxModel cannot compute a box, and dispatchMouseEvent hits
/// nothing (`hitAt`, decision D7). Every other CDP input method is
/// point-based too. These methods give the element-targeted trusted input
/// the user's ruling of 2026-11-23 (option 2) requires. The user's ruling
/// [ruling mcp4-8] (2026-12-01, superseding [ruling mcp4-3]'s removal for
/// 0.1) keeps them until approximate geometry lands (roadmap approx-layout,
/// 0.2); then they are removed and the MCP tools send Puppeteer's public
/// sequence.
pub fn dispatchRaw(session: *PageSession, _: std.mem.Allocator, command: *const json_rpc.Command) bool {
    if (!session.link.is_local) return false;
    const outcome = for (private_methods) |private| {
        if (std.mem.eql(u8, command.method, private.name)) break private.handle(session, command.params.object);
    } else return false;
    outcome catch |err| {
        const code: i32 = if (err == error.Protocol) session.failure.code else @backingInt(json_rpc.Code.server_error);
        const message: []const u8 = if (err == error.Protocol and session.failure.len != 0) session.failure.message() else @errorName(err);
        dispatch_mod.sendError(session.link, command.id, code, message, null);
        session.failure.len = 0;
        return true;
    };
    const reply = json_rpc.encodeRawResult(session.link.allocator, command.id, "{}", session.link.sessionId()) catch return true;
    session.link.send(reply);
    return true;
}

fn optString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn optInt(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const v = obj.get(key) orelse return null;
    return if (v == .integer) v.integer else null;
}

fn optBool(obj: std.json.ObjectMap, key: []const u8) ?bool {
    const v = obj.get(key) orelse return null;
    return if (v == .bool) v.bool else null;
}

/// Option 2 hit-testability & enabledness validation: refuses elements that
/// computed style or HTML state says cannot be interacted with, naming why.
fn validateElement(session: *PageSession, node: *runtime.Instance, check_enabled: bool, check_pointer_events: bool) !void {
    if ((interfaces.Node.get_nodeType(node) catch 0) != 1) return session.fail("Node is not an Element.");
    if (!(interfaces.Node.get_isConnected(node) catch false)) return session.fail("Node is detached from document.");
    const doc = (interfaces.Node.get_ownerDocument(node) catch null) orelse return session.fail("Node is detached from document.");
    if (!dom.document_activity.fullyActive(doc, runtime.SlabAllocator.generationOf(doc))) return session.fail("Element's document is not active.");
    if (!(dom.style.isBeingRendered(node) catch false)) return session.fail("Element is not visible (display: none).");
    if (dom.style.computedStyle(node, null) catch null) |held| {
        defer held.release();
        const style = held.style;
        if (style.keyword(.visibility) != .visible) return session.fail("Element is not visible (visibility: hidden).");
        if (check_pointer_events and style.keyword(.pointer_events) == .none) return session.fail("Element cannot receive pointer events (pointer-events: none).");
    }
    if (html.focus.isInertNode(node)) return session.fail("Element is inert and cannot be interacted with.");
    if (check_enabled and html.accessibility_host.options.is_disabled(node)) return session.fail("Element is disabled and cannot be interacted with.");
}

fn handleCheckElement(session: *PageSession, obj: std.json.ObjectMap) !void {
    const node = try dom_domain.nodeNamed(session, null, optInt(obj, "backendNodeId"), optString(obj, "objectId"));
    try validateElement(session, node, optBool(obj, "checkEnabled") orelse true, optBool(obj, "checkPointerEvents") orelse false);
}

fn handleHoverElement(session: *PageSession, obj: std.json.ObjectMap) !void {
    const node = try dom_domain.nodeNamed(session, null, optInt(obj, "backendNodeId"), optString(obj, "objectId"));
    // Puppeteer's Locator.hover does not wait for enabled, only visible/hit-testable.
    try validateElement(session, node, false, true);
    const pointer = &session.states.Input.pointer;
    const hit = user_input.hitTest(node, 0, 0);
    pointer.pointer_type = .mouse;
    pointer.place(.{ .origin = user_input.Weak.of(node), .x = 0, .y = 0 });
    user_input.pointerMove(pointer, hit, .{});
}

fn handleClickElement(session: *PageSession, obj: std.json.ObjectMap) !void {
    const node = try dom_domain.nodeNamed(session, null, optInt(obj, "backendNodeId"), optString(obj, "objectId"));
    try validateElement(session, node, optBool(obj, "checkEnabled") orelse true, true);
    const click_count: u32 = @intCast(std.math.clamp(optInt(obj, "clickCount") orelse 1, 1, 2));
    const pointer = &session.states.Input.pointer;
    const hit = user_input.hitTest(node, 0, 0);
    pointer.pointer_type = .mouse;
    pointer.place(.{ .origin = user_input.Weak.of(node), .x = 0, .y = 0 });
    user_input.pointerMove(pointer, hit, .{});
    defer pointer.click_count = 1;
    var c: u32 = 1;
    while (c <= click_count) : (c += 1) {
        pointer.click_count = c;
        user_input.pointerDown(pointer, 0, .{});
        user_input.pointerUp(pointer, 0, .{});
    }
}

fn handleDragStart(session: *PageSession, obj: std.json.ObjectMap) !void {
    const from = try dom_domain.nodeNamed(session, null, optInt(obj, "fromBackendNodeId"), optString(obj, "fromObjectId"));
    const to = try dom_domain.nodeNamed(session, null, optInt(obj, "toBackendNodeId"), optString(obj, "toObjectId"));
    try validateElement(session, from, false, true);
    try validateElement(session, to, false, true);
    const pointer = &session.states.Input.pointer;
    const from_hit = user_input.hitTest(from, 0, 0);
    const to_hit = user_input.hitTest(to, 0, 0);
    pointer.pointer_type = .mouse;
    pointer.place(.{ .origin = user_input.Weak.of(from), .x = 0, .y = 0 });
    user_input.pointerMove(pointer, from_hit, .{});
    pointer.click_count = 1;
    user_input.pointerDown(pointer, 0, .{});
    // Ensure drag threshold (>= 4 CSS px) is exceeded even when from == to.
    pointer.place(.{ .origin = user_input.Weak.of(to), .x = if (from == to) 10 else 0, .y = 0 });
    user_input.pointerMove(pointer, to_hit, .{});
}

fn handleDragDrop(session: *PageSession, obj: std.json.ObjectMap) !void {
    const pointer = &session.states.Input.pointer;
    defer user_input.pointerUp(pointer, 0, .{});
    const to = dom_domain.nodeNamed(session, null, optInt(obj, "toBackendNodeId"), optString(obj, "toObjectId")) catch return;
    if ((interfaces.Node.get_nodeType(to) catch 0) != 1) return;
    if (!(interfaces.Node.get_isConnected(to) catch false)) return;
    const to_hit = user_input.hitTest(to, 0, 0);
    pointer.place(.{ .origin = user_input.Weak.of(to), .x = 0, .y = 0 });
    user_input.pointerMove(pointer, to_hit, .{});
}
