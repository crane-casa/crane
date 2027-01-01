//! W3C WebDriver 15, "Actions": the input state of a top-level browsing
//! context (15.3), "extract an action sequence" from a request's JSON
//! (15.5), and dispatching a tick's actions (15.6) - the events themselves,
//! and every default action they have, are the engine's
//! (src/html/user_input.zig, focus.zig): the remote end decides which input
//! an action is, the user agent what that input does.
//!
//! Moved from the WPT runner's test driver (tests/wpt_runner/test_driver.zig,
//! lanes testdriver, loaf2, quick2), which played the remote end for the
//! page, into Crane's shipped remote end (lane vendor1, GH #283).
//!
//! Pointer input sources (15.2.3): every mouse source moves the one mouse,
//! which then is where that source is and has the buttons down that it holds
//! (`takeMouse`); each pen or touch source is a pointer of its own, its pointerId from "get
//! a pointer id". A tick's touch actions are one touch frame
//! (user_input.touchFrame), as a platform reports all of a touch screen's
//! contacts in one event.
//!
//! A viewport pointerMove, and one from where the pointer is, go to the element
//! that the renderer's hit test finds at the point (html.pointer_point; GitHub
//! #525), and so does one from an element, whose centre says the point and no more (GitHub #643). With no
//! renderer that one goes to the element (user_input.hitTest), and a viewport
//! pointerMove targets the document root at every coordinate (the user's ruling
//! of 2026-10-27), and a move from the pointer needs zero offsets (anything
//! else is "unsupported operation").
//!
//! A wheel source (15.2.4) turns the mouse's wheel at a point and leaves the
//! mouse where it is (`turnWheel`).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const intl = @import("intl");
const keys = @import("keys.zig");
const protocol = @import("protocol.zig");

const Instance = runtime.Instance;
const user_input = html.user_input;
pub const Weak = user_input.Weak;
const ErrorCode = protocol.ErrorCode;

pub const Failure = @import("remote_end.zig").Failure;

/// What "get a WebElement origin" gives: the element, or why there is none.
pub const Resolved = union(enum) { element: *Instance, failure: Failure };

pub fn invalid(message: []const u8) Failure {
    return .{ .code = .invalid_argument, .message = message };
}

pub const out_of_memory: Failure = .{ .code = .unknown_error, .message = "out of memory" };

/// A key input source (15.2.2).
pub const KeySource = struct {
    id: []u8,
    pressed: std.ArrayListUnmanaged([]u8) = .empty,
    alt: bool = false,
    shift: bool = false,
    ctrl: bool = false,
    meta: bool = false,

    fn deinit(self: *KeySource, allocator: std.mem.Allocator) void {
        for (self.pressed.items) |key| allocator.free(key);
        self.pressed.deinit(allocator);
        allocator.free(self.id);
    }

    fn isPressed(self: *const KeySource, key: []const u8) ?usize {
        for (self.pressed.items, 0..) |pressed, i| if (std.mem.eql(u8, pressed, key)) return i;
        return null;
    }
};

/// A pen or touch pointer input source (15.2.3): its id, and the pointer it
/// drives - its subtype (pointer_type), its pointerId and the device's state.
pub const PointerSource = struct {
    id: []u8,
    pointer: user_input.Pointer,

    fn destroy(self: *PointerSource, allocator: std.mem.Allocator) void {
        user_input.pointerGone(&self.pointer);
        allocator.free(self.id);
        allocator.destroy(self);
    }
};

/// The mouse of one top-level browsing context: the device, whose element
/// under it is the browser's own and outlives every input state (Release
/// Actions resets the sources, not where the mouse is: Blink keeps it in
/// EventHandler's last node under the mouse, third_party/blink/renderer/
/// core/input/event_handler.cc; Gecko in EventStateManager's
/// mLastMouseOverElement, dom/events/EventStateManager.cpp). Its remote end
/// owns it, and gives it up when the session ends (`gone`).
pub const Mouse = struct {
    top: u64,
    pointer: user_input.Pointer = .{ .stays = true },

    pub fn gone(self: *Mouse) void {
        user_input.pointerGone(&self.pointer);
    }
};

/// What a mouse source has of its own, while the page has one mouse: "an associated x and y", and "pressed" (15.2.3). A click is so what it is, whatever another source
/// holds (GitHub #2548; Chrome 160, Firefox 162). While the source has the mouse (`InputState.holder`), the mouse's own buttons are its.
const MouseSource = struct {
    id: []u8,
    /// The buttons that it held when another source took the mouse.
    pressed: u16 = 0,
    /// The page on which it pressed them: another one in its place knows of no press. By 15.2.3 they stay pressed, and a press there is none; in Chrome 160 and
    /// Firefox 162 it is one (docs/deviations.md).
    page: ?Weak = null,
    /// Where it is, and over what; null until a move has placed it, which is the corner of the viewport.
    place: ?Place = null,

    const Place = struct { position: user_input.Position, point: ?html.pointer_point.Point, hit: ?Weak };

    fn destroy(self: *MouseSource, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.destroy(self);
    }
};

/// A press of a mouse or a pen: of which source it was, with which button, where, when, and how many at that place it made.
const Press = struct {
    source: u64,
    button: u3,
    /// Null with no renderer, where an element is nowhere.
    at: ?html.pointer_point.Point,
    ns: i64,
    count: u32 = 1,

    const most_ns = 500 * std.time.ns_per_ms;
    const furthest = 2;

    fn sourceOf(id: []const u8) u64 {
        return std.hash.Wyhash.hash(0, id);
    }

    fn isFollowedBy(self: *const Press, next: Press) bool {
        if (next.source != self.source or next.button != self.button or next.ns - self.ns > most_ns) return false;
        const from = self.at orelse return next.at == null;
        const to = next.at orelse return false;
        return @abs(to.x - from.x) <= furthest and @abs(to.y - from.y) <= furthest;
    }
};

/// An input state (15.3) of one top-level browsing context.
pub const InputState = struct {
    allocator: std.mem.Allocator,
    /// The top-level browsing context it is the input state of.
    top: u64,
    /// Every mouse source moves the one mouse (a page has one): the
    /// context's, BORROWED from the remote end.
    mouse: *user_input.Pointer,
    mouse_sources: std.ArrayListUnmanaged(*MouseSource) = .empty,
    /// The one of them that has the mouse: whose action was the last.
    holder: ?*MouseSource = null,
    /// It has taken the mouse from another one, and the page has not heard yet that the mouse is elsewhere: it does before the next press or release, as of a move.
    holder_came: bool = false,
    pointer_sources: std.ArrayListUnmanaged(*PointerSource) = .empty,
    keyboard: user_input.Keyboard = .{},
    key_sources: std.ArrayListUnmanaged(KeySource) = .empty,
    /// The last press of a mouse or a pen, which the next one may follow.
    last_press: ?Press = null,
    /// The input cancel list: an undo action for each keyDown and
    /// pointerDown dispatched (15.6 "dispatch tick actions" steps 9-10),
    /// which Release Actions dispatches in reverse order.
    cancel_list: std.ArrayListUnmanaged(Action) = .empty,

    pub fn create(allocator: std.mem.Allocator, top: u64, mouse: *user_input.Pointer) error{OutOfMemory}!*InputState {
        const self = try allocator.create(InputState);
        self.* = .{ .allocator = allocator, .top = top, .mouse = mouse };
        return self;
    }

    /// "Reset the input state": every source goes, and with a pen or touch
    /// source its device. The mouse stays over what it was over; only where
    /// WebDriver last put it, for the drag threshold, is forgotten.
    pub fn destroy(self: *InputState) void {
        for (self.cancel_list.items) |*action| action.deinit(self.allocator);
        self.cancel_list.deinit(self.allocator);
        for (self.key_sources.items) |*source| source.deinit(self.allocator);
        self.key_sources.deinit(self.allocator);
        for (self.pointer_sources.items) |source| source.destroy(self.allocator);
        self.pointer_sources.deinit(self.allocator);
        for (self.mouse_sources.items) |source| source.destroy(self.allocator);
        self.mouse_sources.deinit(self.allocator);
        self.mouse.position = null;
        self.allocator.destroy(self);
    }

    /// The pen or touch source `id`, made with "get a pointer id" (the
    /// smallest id >= 2 no source has; 0 and 1 are the mouse's) when new.
    /// Null: out of memory.
    pub fn pointerSource(self: *InputState, id: []const u8, kind: user_input.PointerType) ?*PointerSource {
        for (self.pointer_sources.items) |source| if (std.mem.eql(u8, source.id, id)) return source;
        var pointer_id: i32 = 2;
        while (true) : (pointer_id += 1) {
            const taken = for (self.pointer_sources.items) |source| {
                if (source.pointer.pointer_id == pointer_id) break true;
            } else false;
            if (!taken) break;
        }
        const source = self.allocator.create(PointerSource) catch return null;
        source.* = .{
            .id = self.allocator.dupe(u8, id) catch {
                self.allocator.destroy(source);
                return null;
            },
            .pointer = .{ .pointer_id = pointer_id, .pointer_type = kind },
        };
        self.pointer_sources.append(self.allocator, source) catch {
            source.destroy(self.allocator);
            return null;
        };
        return source;
    }

    pub fn existingPointerSource(self: *InputState, id: []const u8) ?*PointerSource {
        for (self.pointer_sources.items) |source| if (std.mem.eql(u8, source.id, id)) return source;
        return null;
    }

    fn mouseSource(self: *InputState, id: []const u8) error{OutOfMemory}!*MouseSource {
        for (self.mouse_sources.items) |source| if (std.mem.eql(u8, source.id, id)) return source;
        const source = try self.allocator.create(MouseSource);
        errdefer self.allocator.destroy(source);
        source.* = .{ .id = try self.allocator.dupe(u8, id) };
        errdefer self.allocator.free(source.id);
        try self.mouse_sources.append(self.allocator, source);
        return source;
    }

    /// Whether a move has placed the source that has the mouse. A pointer input source starts at the viewport's (0, 0) (15.2.3), wherever the device was left: until a
    /// move places it, a press is at that origin.
    fn isMousePlaced(self: *const InputState) bool {
        return if (self.holder) |source| source.place != null else false;
    }

    /// The mouse is where the action of its source has put it.
    fn mouseIsPlaced(self: *InputState) void {
        self.holder_came = false;
        const source = self.holder orelse return;
        const mouse = self.mouse;
        source.place = .{ .position = mouse.position orelse return, .point = mouse.device_point, .hit = mouse.hit };
    }

    fn keySource(self: *InputState, id: []const u8) ?*KeySource {
        for (self.key_sources.items) |*source| if (std.mem.eql(u8, source.id, id)) return source;
        const copy = self.allocator.dupe(u8, id) catch return null;
        self.key_sources.append(self.allocator, .{ .id = copy }) catch {
            self.allocator.free(copy);
            return null;
        };
        return &self.key_sources.items[self.key_sources.items.len - 1];
    }

    /// How many presses there have been at that place, with this one: UI Events' `detail` and Pointer Events' "number of consecutive clicks of
    /// a pointing device button within a specific time", which is the device's to count - and WebDriver, which leaves the press itself to the
    /// implementation, is the device. The rule is chromedriver's (chrome/test/chromedriver/window_commands.cc GetMouseClickCount, BSD-3-Clause: THIRD_PARTY_NOTICES.md): the same
    /// button, 2 pixels away at most, 500 ms after the last press at most. Gecko's (remote/shared/webdriver/Actions.sys.mjs ClickTracker) begins
    /// anew with each move, which a hand that trembles makes too, and WebKit's (WebAutomationSession::updateClickCount) knows the left button
    /// alone. Each command begins anew (`beginActions`).
    fn countPress(self: *InputState, press: Press) u32 {
        var counted = press;
        if (self.last_press) |last| {
            if (last.isFollowedBy(press)) counted.count = last.count +| 1;
        }
        self.last_press = counted;
        return counted.count;
    }

    /// A command of Perform Actions begins: its first press follows no other. (Two clicks that a client sends one by one are no double click
    /// in Chrome 160, nor in Firefox 162 where the pointer is moved to the place first; GitHub #2168.)
    pub fn beginActions(self: *InputState) void {
        self.last_press = null;
    }

    /// "Remove an input source": a command's own source (Element Send
    /// Keys', Element Click's), with the undo actions it left.
    pub fn removeSource(self: *InputState, id: []const u8) void {
        // A click of Element Click is one, however soon the next one comes.
        if (self.last_press) |last| {
            if (last.source == Press.sourceOf(id)) self.last_press = null;
        }
        var i: usize = 0;
        while (i < self.cancel_list.items.len) {
            if (std.mem.eql(u8, self.cancel_list.items[i].source_id, id)) {
                var removed = self.cancel_list.orderedRemove(i);
                removed.deinit(self.allocator);
            } else i += 1;
        }
        for (self.mouse_sources.items, 0..) |source, k| {
            if (!std.mem.eql(u8, source.id, id)) continue;
            if (self.holder == source) self.holder = null;
            _ = self.mouse_sources.orderedRemove(k);
            source.destroy(self.allocator);
            return;
        }
        for (self.key_sources.items, 0..) |*source, k| {
            if (!std.mem.eql(u8, source.id, id)) continue;
            source.deinit(self.allocator);
            _ = self.key_sources.orderedRemove(k);
            return;
        }
    }

    /// "Get the global key state": every key source's modifiers.
    pub fn globalModifiers(self: *const InputState) user_input.Modifiers {
        var modifiers: user_input.Modifiers = .{};
        for (self.key_sources.items) |source| {
            modifiers.alt = modifiers.alt or source.alt;
            modifiers.shift = modifiers.shift or source.shift;
            modifiers.ctrl = modifiers.ctrl or source.ctrl;
            modifiers.meta = modifiers.meta or source.meta;
        }
        return modifiers;
    }

    /// Steps 9-10 of "dispatch tick actions": a keyDown's keyUp, a
    /// pointerDown's pointerUp, to the input cancel list.
    fn appendUndo(self: *InputState, action: *const Action) void {
        const subtype: Subtype = switch (action.subtype) {
            .key_down => .key_up,
            .pointer_down => .pointer_up,
            else => return,
        };
        var copy = action.clone(self.allocator) catch return;
        copy.subtype = subtype;
        self.cancel_list.append(self.allocator, copy) catch copy.deinit(self.allocator);
    }
};

// ============================================================================
// Actions (15.5 "Processing actions")
// ============================================================================

pub const SourceType = enum { none, key, pointer, wheel };
pub const Subtype = enum { pause, key_down, key_up, pointer_down, pointer_up, pointer_move, pointer_cancel, scroll };

/// A pointer action's properties (15.5 "process a pointer up or pointer down
/// action" steps 4-30, "process a pointer move action"): null where the
/// action has none.
pub const PointerProperties = struct {
    width: ?f64 = null,
    height: ?f64 = null,
    pressure: ?f64 = null,
    tangential_pressure: ?f64 = null,
    tilt_x: ?i32 = null,
    tilt_y: ?i32 = null,
    twist: ?i32 = null,
    altitude_angle: ?f64 = null,
    azimuth_angle: ?f64 = null,
};

pub const Origin = union(enum) {
    viewport,
    pointer,
    /// A web element reference (its id, OWNED), resolved when the action
    /// is dispatched ("get a WebElement origin").
    reference: []u8,
    /// An element itself (Element Click's), weakly.
    element: Weak,
};

pub const Action = struct {
    source_type: SourceType,
    /// The input source's id. OWNED.
    source_id: []u8,
    subtype: Subtype,
    /// A key action's raw key, one code point, UTF-8. OWNED.
    value: []u8 = &.{},
    button: u3 = 0,
    origin: Origin = .viewport,
    x: f64 = 0,
    y: f64 = 0,
    /// How far a scroll turns the wheel.
    delta_x: f64 = 0,
    delta_y: f64 = 0,
    duration: ?f64 = null,
    /// A pointer action's source's subtype ("pointerType").
    pointer_type: user_input.PointerType = .mouse,
    properties: PointerProperties = .{},
    /// Of a move that takes time, from where to where it goes in the page's viewport, once it has begun and where that is known.
    way: ?[2]html.pointer_point.Point = null,

    /// Whether it takes time and goes on in it: it is dispatched in parts then.
    fn isMotion(self: *const Action) bool {
        return (self.subtype == .pointer_move or self.subtype == .scroll) and (self.duration orelse 0) > 0;
    }

    pub fn deinit(self: *Action, allocator: std.mem.Allocator) void {
        allocator.free(self.source_id);
        allocator.free(self.value);
        if (self.origin == .reference) allocator.free(self.origin.reference);
    }

    fn clone(self: *const Action, allocator: std.mem.Allocator) error{OutOfMemory}!Action {
        var copy = self.*;
        copy.source_id = try allocator.dupe(u8, self.source_id);
        errdefer allocator.free(copy.source_id);
        copy.value = try allocator.dupe(u8, self.value);
        errdefer allocator.free(copy.value);
        if (self.origin == .reference) copy.origin = .{ .reference = try allocator.dupe(u8, self.origin.reference) };
        return copy;
    }
};

pub const Tick = struct {
    actions: std.ArrayListUnmanaged(Action) = .empty,

    pub fn deinit(self: *Tick, allocator: std.mem.Allocator) void {
        for (self.actions.items) |*action| action.deinit(allocator);
        self.actions.deinit(allocator);
    }

    /// "Compute the tick duration".
    pub fn duration(self: *const Tick) f64 {
        var max: f64 = 0;
        for (self.actions.items) |action| {
            const counts = action.subtype == .pause or action.subtype == .pointer_move or action.subtype == .scroll;
            if (counts) {
                if (action.duration) |d| max = @max(max, d);
            }
        }
        return max;
    }

    /// How long its longest move or turn of the wheel takes.
    pub fn motion(self: *const Tick) f64 {
        var max: f64 = 0;
        for (self.actions.items) |*action| if (action.isMotion()) {
            max = @max(max, action.duration.?);
        };
        return max;
    }

    /// In how many parts that is dispatched, an equal time apart: 60 a second, a frame of the screen each, as in Firefox 162 (15.6.3 and
    /// 15.6.4, "perform a pointer move" and "perform a scroll", leave it to the implementation; Chrome 160 has one). None where nothing moves.
    pub fn parts(self: *const Tick) u32 {
        return std.math.lossyCast(u32, @ceil(self.motion() * 60 / std.time.ms_per_s));
    }
};

/// Which part of a tick is dispatched: 0 is what happens at once, and each after it a part of what takes time.
pub const Part = struct { at: u32 = 0, of: u32 = 0 };

pub fn freeTicks(allocator: std.mem.Allocator, ticks: *std.ArrayListUnmanaged(Tick)) void {
    for (ticks.items) |*tick| tick.deinit(allocator);
    ticks.deinit(allocator);
}

/// "Extract an action sequence" (15.5) from Perform Actions' parameters,
/// into `ticks`: the actions by tick. Sources it names are made in `state`
/// ("get or create an input source").
pub fn extractActionSequence(state: *InputState, allocator: std.mem.Allocator, parameters: std.json.Value, ticks: *std.ArrayListUnmanaged(Tick)) ?Failure {
    const object = switch (parameters) {
        .object => |o| o,
        else => return invalid("the parameters are not an object"),
    };
    // Steps 1-2: "actions" is a list.
    const sources = switch (object.get("actions") orelse return invalid("actions is missing")) {
        .array => |a| a.items,
        else => return invalid("actions is not a list"),
    };
    for (sources) |source_value| {
        // "Process an input source action sequence".
        const source = switch (source_value) {
            .object => |o| o,
            else => return invalid("an input source action sequence is not an object"),
        };
        const source_type_name = stringOf(source.get("type")) orelse return invalid("an input source has no type");
        const source_type = std.meta.stringToEnum(SourceType, source_type_name) orelse return invalid("unknown input source type");
        const id = stringOf(source.get("id")) orelse return invalid("an input source has no id");
        var pointer_type: user_input.PointerType = .mouse;
        if (source_type == .pointer) {
            // "Process pointer parameters": pointerType is mouse (the
            // default), pen or touch.
            if (source.get("parameters")) |parameters_value| switch (parameters_value) {
                .object => |p| if (p.get("pointerType")) |name_value| {
                    const name = stringOf(name_value) orelse return invalid("pointerType is not a string");
                    pointer_type = std.meta.stringToEnum(user_input.PointerType, name) orelse return invalid("pointerType is not mouse, pen or touch");
                },
                else => return invalid("parameters is not an object"),
            };
            // "Get or create an input source": a source with the same id
            // keeps its subtype.
            if (pointer_type == .mouse) {
                if (state.existingPointerSource(id) != null) return invalid("an input source changed its pointerType");
            } else {
                const pointer_source = state.pointerSource(id, pointer_type) orelse return out_of_memory;
                if (pointer_source.pointer.pointer_type != pointer_type) return invalid("an input source changed its pointerType");
            }
        }
        const items = switch (source.get("actions") orelse return invalid("an input source has no actions")) {
            .array => |a| a.items,
            else => return invalid("an input source's actions is not a list"),
        };
        for (items, 0..) |item, index| {
            while (ticks.items.len <= index) {
                const tick = ticks.addOne(allocator) catch return out_of_memory;
                tick.* = .{};
            }
            var action = parseAction(item, source_type, id, allocator) catch |err| switch (err) {
                error.Invalid => return invalid("an action is not well formed"),
                error.OutOfMemory => return out_of_memory,
            };
            action.pointer_type = pointer_type;
            ticks.items[index].actions.append(allocator, action) catch {
                action.deinit(allocator);
                return out_of_memory;
            };
        }
    }
    return null;
}

fn stringOf(value: ?std.json.Value) ?[]const u8 {
    return switch (value orelse return null) {
        .string => |s| s,
        else => null,
    };
}

fn numberOf(value: ?std.json.Value) error{Invalid}!?f64 {
    return switch (value orelse return null) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        // One that a double has no room for (`1e400`) is no Number.
        .number_string => |s| if (std.fmt.parseFloat(f64, s)) |f| (if (std.math.isFinite(f)) f else error.Invalid) else |_| error.Invalid,
        // (null is a value of another kind, and not one that is left out.)
        else => error.Invalid,
    };
}

/// The largest Integer that WebDriver takes (6.7, "maximum safe integer").
const largest_integer = 9007199254740991;

/// The `duration` of an action: absent, or "an Integer greater than or equal to 0" ("process a pause action" step 2, "process a pointer move
/// action" step 2, "process a wheel action" step 6).
fn durationOf(object: std.json.ObjectMap) error{Invalid}!?f64 {
    const duration = (try integerOf(object, "duration")) orelse return null;
    return if (duration >= 0 and duration <= largest_integer) duration else error.Invalid;
}

const element_identifier = "element-6066-11e4-a52e-4f735466cecf";

fn parseAction(value: std.json.Value, source_type: SourceType, id: []const u8, allocator: std.mem.Allocator) error{ Invalid, OutOfMemory }!Action {
    const object = switch (value) {
        .object => |o| o,
        else => return error.Invalid,
    };
    const subtype_name = stringOf(object.get("type")) orelse return error.Invalid;
    const Name = struct { []const u8, Subtype };
    const names = [_]Name{
        .{ "pause", .pause },                  .{ "keyDown", .key_down },     .{ "keyUp", .key_up },
        .{ "pointerDown", .pointer_down },     .{ "pointerUp", .pointer_up }, .{ "pointerMove", .pointer_move },
        .{ "pointerCancel", .pointer_cancel }, .{ "scroll", .scroll },
    };
    const subtype: Subtype = for (names) |n| {
        if (std.mem.eql(u8, subtype_name, n[0])) break n[1];
    } else return error.Invalid;
    // Each subtype belongs to its source type.
    const allowed = switch (subtype) {
        .pause => true,
        .key_down, .key_up => source_type == .key,
        .pointer_down, .pointer_up, .pointer_move, .pointer_cancel => source_type == .pointer,
        .scroll => source_type == .wheel,
    };
    if (!allowed) return error.Invalid;
    var action: Action = .{
        .source_type = source_type,
        .source_id = try allocator.dupe(u8, id),
        .subtype = subtype,
    };
    errdefer action.deinit(allocator);
    switch (subtype) {
        .pause => action.duration = try durationOf(object),
        .key_down, .key_up => {
            const key = stringOf(object.get("value")) orelse return error.Invalid;
            if (firstCodePoint(key) == null and !isOneLetter(key)) return error.Invalid;
            action.value = try allocator.dupe(u8, key);
        },
        .pointer_cancel => {},
        .pointer_down, .pointer_up => {
            const button = (try numberOf(object.get("button"))) orelse return error.Invalid;
            if (button < 0 or button > 4 or @floor(button) != button) return error.Invalid;
            action.button = std.math.lossyCast(@TypeOf(action.button), button);
            action.properties = try pointerProperties(object);
        },
        .pointer_move => {
            action.properties = try pointerProperties(object);
            action.x = (try numberOf(object.get("x"))) orelse return error.Invalid;
            action.y = (try numberOf(object.get("y"))) orelse return error.Invalid;
            action.duration = try durationOf(object);
            action.origin = try originOf(object, allocator);
        },
        .scroll => {
            // "Process a wheel action" steps 5-23.
            action.duration = try durationOf(object);
            action.origin = try originOf(object, allocator);
            // Step 10: from the viewport, or from an element.
            if (action.origin == .pointer) return error.Invalid;
            action.x = (try integerOf(object, "x")) orelse return error.Invalid;
            action.y = (try integerOf(object, "y")) orelse return error.Invalid;
            action.delta_x = (try integerOf(object, "deltaX")) orelse return error.Invalid;
            action.delta_y = (try integerOf(object, "deltaY")) orelse return error.Invalid;
        },
    }
    return action;
}

/// An action's origin: "viewport", which an absent one is too ("process a
/// pointer move action" step 6, "process a wheel action" step 9), "pointer",
/// or a web element reference object.
fn originOf(object: std.json.ObjectMap, allocator: std.mem.Allocator) error{ Invalid, OutOfMemory }!Origin {
    switch (object.get("origin") orelse return .viewport) {
        .string => |name| {
            if (std.mem.eql(u8, name, "viewport")) return .viewport;
            return if (std.mem.eql(u8, name, "pointer")) .pointer else error.Invalid;
        },
        .object => |o| {
            const reference = stringOf(o.get(element_identifier)) orelse return error.Invalid;
            return .{ .reference = try allocator.dupe(u8, reference) };
        },
        else => return error.Invalid,
    }
}

/// The Integer `name` of `object`; null where there is none.
fn integerOf(object: std.json.ObjectMap, name: []const u8) error{Invalid}!?f64 {
    const number = (try numberOf(object.get(name))) orelse return null;
    return if (@floor(number) == number and @abs(number) <= largest_integer) number else error.Invalid;
}

/// 15.5 "process a pointer up or pointer down action" steps 4-30 (and
/// "process a pointer move action"'s): each property absent, or a number in
/// its range - an integer for the tilts and twist.
fn pointerProperties(object: std.json.ObjectMap) error{Invalid}!PointerProperties {
    const Range = struct { min: f64, max: f64, integer: bool = false };
    const Get = struct {
        fn number(o: std.json.ObjectMap, name: []const u8, range: Range) error{Invalid}!?f64 {
            const n = (try numberOf(o.get(name))) orelse return null;
            if (!(n >= range.min and n <= range.max)) return error.Invalid;
            if (range.integer and @floor(n) != n) return error.Invalid;
            return n;
        }
    };
    const pi = std.math.pi;
    const inf = std.math.inf(f64);
    const tilt_x = try Get.number(object, "tiltX", .{ .min = -90, .max = 90, .integer = true });
    const tilt_y = try Get.number(object, "tiltY", .{ .min = -90, .max = 90, .integer = true });
    const twist = try Get.number(object, "twist", .{ .min = 0, .max = 359, .integer = true });
    return .{
        .width = try Get.number(object, "width", .{ .min = 0, .max = inf }),
        .height = try Get.number(object, "height", .{ .min = 0, .max = inf }),
        .pressure = try Get.number(object, "pressure", .{ .min = 0, .max = 1 }),
        .tangential_pressure = try Get.number(object, "tangentialPressure", .{ .min = -1, .max = 1 }),
        .tilt_x = if (tilt_x) |t| std.math.lossyCast(i32, t) else null,
        .tilt_y = if (tilt_y) |t| std.math.lossyCast(i32, t) else null,
        .twist = if (twist) |t| std.math.lossyCast(i32, t) else null,
        .altitude_angle = try Get.number(object, "altitudeAngle", .{ .min = 0, .max = pi / 2.0 }),
        .azimuth_angle = try Get.number(object, "azimuthAngle", .{ .min = 0, .max = 2 * pi }),
    };
}

/// Whether `text` is one letter of a person's (a grapheme cluster), of however many code points.
fn isOneLetter(text: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(text)) return false;
    var letters: intl.segmenter.GraphemeIterator = .init(text);
    return letters.next() != null and letters.next() == null;
}

pub fn firstCodePoint(text: []const u8) ?u21 {
    if (text.len == 0) return null;
    var view = std.unicode.Utf8View.init(text) catch return null;
    var it = view.iterator();
    const cp = it.nextCodepoint() orelse return null;
    if (it.nextCodepoint() != null) return null;
    return cp;
}

// ============================================================================
// Dispatching a tick (15.6)
// ============================================================================

/// What a tick's dispatch reads: the input state, where key events go and
/// where a viewport move lands, and how an element origin is found.
pub const DispatchContext = struct {
    state: *InputState,
    /// The document whose top-level traversable key events are routed in,
    /// and whose root a viewport move targets.
    document: ?*Instance,
    /// "Get a WebElement origin" for a reference: the known element, or a
    /// failure (no such element, stale element reference).
    resolver: *const fn (context: *anyopaque, reference: []const u8) Resolved,
    resolver_context: *anyopaque,
    /// The Browser's clock, for presses that follow each other.
    now_ns: i64,
    /// Whether the dispatched keyDowns and pointerDowns join the input
    /// cancel list (Release Actions' own undo actions do not).
    record_undo: bool = true,
};

/// "Dispatch tick actions" for one tick, `part` of it.
pub fn dispatchTick(ctx: DispatchContext, tick: *Tick, part: Part) ?Failure {
    var touched = false;
    for (tick.actions.items) |*action| {
        var over: f64 = 1;
        var before: f64 = 0;
        if (action.isMotion()) {
            if (part.at == 0) {
                if (action.source_type == .pointer and action.pointer_type == .mouse) if (takeMouse(ctx, action)) |failure| return failure;
                if (beginMotion(ctx, action)) |failure| return failure;
                continue;
            }
            const each = tick.motion() / @as(f64, @floatFromInt(part.of));
            before = @as(f64, @floatFromInt(part.at - 1)) * each / action.duration.?;
            // A shorter one than the tick's longest has ended.
            if (before >= 1) continue;
            over = if (part.at == part.of) 1 else @min(1, before + each / action.duration.?);
        } else if (part.at != 0) continue;
        if (action.source_type == .pointer and action.pointer_type == .mouse) if (takeMouse(ctx, action)) |failure| return failure;
        if (action.source_type == .pointer and action.pointer_type == .touch) {
            if (touchAction(ctx, action, over)) |failure| return failure;
            touched = true;
        } else if (dispatchAction(ctx, action, before, over)) |failure| return failure;
        // Steps 9-10: the undo action, for Release Actions.
        if (ctx.record_undo) ctx.state.appendUndo(action);
    }
    // The tick's touch actions happen at one moment: one touch frame, every
    // touch source's contact in it, as a touch screen reports them.
    if (touched) deliverTouchFrame(ctx.state);
    return null;
}

/// The mouse is that of the source of `action` now: where that is, with the buttons down that it holds. What the mouse did for the source before is at its end, without a
/// word to the page: a release of it later is told, and is no click (Chrome 160, Firefox 162).
fn takeMouse(ctx: DispatchContext, action: *const Action) ?Failure {
    if (action.subtype == .pause or action.subtype == .pointer_cancel) return null;
    const state = ctx.state;
    const mouse = state.mouse;
    // A drag is the mouse's, whoever moves it.
    if (mouse.drag != null and state.holder != null) return null;
    const source = state.mouseSource(action.source_id) catch return out_of_memory;
    const page = if (ctx.document) |document| html.focus.topLevelDocumentOf(document) else null;
    if (state.holder != source) {
        if (state.holder) |last| last.pressed = mouse.buttons;
        user_input.releaseButtons(mouse, mouse.buttons);
        mouse.buttons = source.pressed;
        state.holder = source;
        state.holder_came = source.place != null;
        if (source.place) |*place| {
            // It is at the same point of the window, whatever page that has by now.
            const root = if (page) |document| interfaces.Document.get_documentElement(document) catch null else null;
            if (place.point) |point| if (root) |element| {
                place.position = .{ .origin = Weak.of(element), .x = point.x, .y = point.y, .from_viewport = true };
            };
            mouse.place(place.position);
        }
    }
    if (mouse.buttons != 0 and (if (source.page) |weak| weak.get() else null) != page) user_input.releaseButtons(mouse, mouse.buttons);
    if (action.subtype == .pointer_down) source.page = if (page) |document| Weak.of(document) else null;
    return null;
}

/// The page hears where the mouse is, which another source had before: the boundary events, and of no move (Chrome 160, Firefox 162).
fn findHolder(ctx: DispatchContext) void {
    const state = ctx.state;
    if (!state.holder_came) return;
    state.holder_came = false;
    const source = state.holder orelse return;
    const place = source.place orelse return;
    const root = viewportRoot(ctx) orelse return;
    const document = (interfaces.Node.get_ownerDocument(root) catch null) orelse return;
    const there = if (place.point) |point| html.pointer_point.elementAt(html.focus.topLevelDocumentOf(document), point) else null;
    const before = if (place.hit) |hit| knownElement(hit) else null;
    user_input.pointerFound(state.mouse, there orelse before orelse root, state.globalModifiers());
}

/// The pointer a pointer action of a mouse or pen source drives.
fn actionPointer(state: *InputState, action: *const Action) ?*user_input.Pointer {
    if (action.pointer_type == .mouse) return state.mouse;
    const source = state.existingPointerSource(action.source_id) orelse return null;
    return &source.pointer;
}

const Target = union(enum) { target: struct { hit: *Instance, at: user_input.Position }, stay, failure: Failure };

const out_of_bounds: Failure = .{ .code = .move_target_out_of_bounds, .message = "the point is outside the viewport" };

/// A move or a turn of the wheel that takes time begins: where it goes is known, or refused, before anything of it is told.
fn beginMotion(ctx: DispatchContext, action: *Action) ?Failure {
    switch (moveTarget(ctx, action)) {
        .failure => |failure| return failure,
        .stay => {},
        .target => |t| if (action.subtype == .pointer_move) {
            const pointer = actionPointer(ctx.state, action) orelse return out_of_memory;
            const from = startOf(ctx, pointer) orelse return noSuchWindow();
            if (t.at.point()) |to| action.way = .{ from, to };
        },
    }
    return null;
}

/// Where a move of `pointer` starts, in the page's viewport: where the input state's last one has put it, else the corner of the viewport that
/// the actions are for (15.2.3: a source's x and y are 0 at first). Null: that document's window is gone.
fn startOf(ctx: DispatchContext, pointer: *const user_input.Pointer) ?html.pointer_point.Point {
    if (pointer.pointer_type != .mouse or ctx.state.isMousePlaced()) if (pointer.point) |at| return at;
    return html.pointer_point.toPage(ctx.document orelse return null, .{});
}

/// Where `action`, a move, has its pointer once `over` of its time is over.
fn targetAt(ctx: DispatchContext, action: *const Action, over: f64) Target {
    const from, const to = action.way orelse return if (over == 1) moveTarget(ctx, action) else .stay;
    // (What the offset is from has moved meanwhile, where that is the pointer.)
    if (over == 1 and action.origin != .pointer) return moveTarget(ctx, action);
    return viewportTarget(ctx, .{ .x = from.x + (to.x - from.x) * over, .y = from.y + (to.y - from.y) * over }, true);
}

/// What is at the in-view centre of `element` plus the offset: "let x and y be the result of calculating the element's in-view center point", and no more (WebDriver
/// 15.2.3), so what lies over the element is under the pointer, as in Chrome 159, Firefox 162 and Safari 27.3. The element itself where nothing says what is there, and for
/// Element Click (`is_click`) of one without a size: a browser clicks none, and Crane lays out no MathML (TODO(GitHub #2435)), whose links would have one. A place before the start of the page
/// is outside of every window; one beyond its end is taken, where a browser refuses what is not in view: how far down an element is, Crane
/// guesses (docs/deviations.md).
fn elementTarget(element: *Instance, action: *const Action, is_click: bool) Target {
    const at: user_input.Position = .{ .origin = Weak.of(element), .x = action.x, .y = action.y };
    if (at.point()) |on_page| {
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return .{ .failure = noSuchWindow() };
        const point = html.pointer_point.fromPage(document, on_page);
        if (point.x < 0 or point.y < 0) return .{ .failure = out_of_bounds };
        if (!is_click or html.pointer_point.hasSize(element)) if (html.pointer_point.elementAt(html.focus.topLevelDocumentOf(document), on_page)) |hit| return .{ .target = .{ .hit = hit, .at = at } };
    }
    return .{ .target = .{ .hit = user_input.hitTest(element, action.x, action.y), .at = at } };
}

/// The element a pointerMove action's origin and offset put the pointer
/// over, or null to stay where it is (a pointer origin with no offset).
fn moveTarget(ctx: DispatchContext, action: *const Action) Target {
    switch (action.origin) {
        .reference => |reference| {
            const element = switch (ctx.resolver(ctx.resolver_context, reference)) {
                .element => |e| e,
                .failure => |f| return .{ .failure = f },
            };
            return elementTarget(element, action, false);
        },
        .element => |weak| {
            const element = knownElement(weak) orelse return .{ .failure = staleElement() };
            return elementTarget(element, action, true);
        },
        .pointer => {
            if (action.x == 0 and action.y == 0) return .stay;
            // "Let x equal start x + x offset", start x the source's x.
            const pointer = actionPointer(ctx.state, action) orelse return .{ .failure = out_of_memory };
            const start = startOf(ctx, pointer) orelse return .{ .failure = noSuchWindow() };
            return viewportTarget(ctx, start.plus(.{ .x = action.x, .y = action.y }), true);
        },
        .viewport => return viewportTarget(ctx, .{ .x = action.x, .y = action.y }, false),
    }
}

/// The element at `point` of the viewport of `ctx.document`, or of the page
/// (`of_page`): the renderer's hit test's, and the document element where it
/// finds none or there is no renderer (the user's ruling, 2026-10-27).
fn viewportTarget(ctx: DispatchContext, point: html.pointer_point.Point, of_page: bool) Target {
    const own = ctx.document orelse return .{ .failure = noSuchWindow() };
    const document = if (of_page) html.focus.topLevelDocumentOf(own) else own;
    const root = (interfaces.Document.get_documentElement(document) catch return .{ .failure = out_of_memory }) orelse
        return .{ .failure = .{ .code = .no_such_element, .message = "the document has no root element" } };
    // "Dispatch a pointerMove action" steps 5 and 6, and of a scroll action too.
    if (isOutsideViewport(document, point) orelse return .{ .failure = noSuchWindow() }) return .{ .failure = out_of_bounds };
    return .{ .target = .{
        .hit = html.pointer_point.elementAt(document, point) orelse root,
        .at = .{ .origin = Weak.of(root), .x = point.x, .y = point.y, .from_viewport = true },
    } };
}

/// Null: the document's window is gone.
fn isOutsideViewport(document: *Instance, point: html.pointer_point.Point) ?bool {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    const width: f64 = @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0);
    const height: f64 = @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0);
    return point.x < 0 or point.y < 0 or point.x > width or point.y > height;
}

/// `action`, of whose time `before` was over with the last part of it, and `over` is with this one: all of it, where it takes none.
fn dispatchAction(ctx: DispatchContext, action: *Action, before: f64, over: f64) ?Failure {
    const state = ctx.state;
    switch (action.subtype) {
        .pause => return null,
        .pointer_move => {
            const pointer = actionPointer(state, action) orelse return out_of_memory;
            if (action.pointer_type != .mouse) applyProperties(pointer, action.properties);
            switch (targetAt(ctx, action, over)) {
                .target => |t| {
                    if (isThere(state, pointer, t.at, t.hit)) return null;
                    pointer.place(t.at);
                    user_input.pointerMove(pointer, t.hit, state.globalModifiers());
                    if (action.pointer_type == .mouse) state.mouseIsPlaced();
                },
                // The source stays where it is: for a mouse no move of
                // this input state has placed, the viewport's origin.
                .stay => if (action.pointer_type == .mouse and !state.isMousePlaced()) {
                    if (placeAtViewportOrigin(ctx, pointer, .moved)) |failure| return failure;
                },
                .failure => |failure| return failure,
            }
            return null;
        },
        .pointer_down => {
            const pointer = actionPointer(state, action) orelse return out_of_memory;
            // A source no move has placed is at the viewport's origin: a
            // pointer input source's x and y start at 0 (15.2.3), and every
            // action sequence after a local end's first follows a Release
            // Actions, which resets the sources (wptrunner's
            // ActionSequenceAction). The press lands on what is there.
            // The mouse a previous input state left over an element is no
            // placed source either: its press moves it to the origin first,
            // with the boundary events a browser's hit test there fires.
            const unplaced = if (action.pointer_type == .mouse) !state.isMousePlaced() else pointer.currentTarget() == null;
            // No move event comes before such a press: nobody moved it (Chrome
            // 160 and Firefox 162; a page that has the pointer lock would take
            // it for one with no button).
            if (unplaced) if (placeAtViewportOrigin(ctx, pointer, .found)) |failure| return failure;
            if (action.pointer_type == .mouse) findHolder(ctx);
            if (action.pointer_type != .mouse) applyProperties(pointer, action.properties);
            // A button that is down already is not pressed again (step 5).
            if (pointer.buttons & user_input.buttonBit(action.button) == 0) pointer.click_count = state.countPress(.{ .source = Press.sourceOf(action.source_id), .button = action.button, .at = pointer.device_point, .ns = ctx.now_ns });
            user_input.pointerDown(pointer, action.button, state.globalModifiers());
            return null;
        },
        .pointer_up => {
            const pointer = actionPointer(state, action) orelse return out_of_memory;
            if (action.pointer_type == .mouse and pointer.buttons & user_input.buttonBit(action.button) != 0) findHolder(ctx);
            user_input.pointerUp(pointer, action.button, state.globalModifiers());
            return null;
        },
        // A mouse or a hovering pen has no contact to cancel: the
        // pointerCancel of a source that is not touch changes nothing here
        // (WebDriver leaves "cancelling any action of the pointer" to the
        // implementation).
        .pointer_cancel => return null,
        .key_down, .key_up => return dispatchKeyAction(ctx, action),
        .scroll => return turnWheel(ctx, action, before, over),
    }
}

/// Whether `pointer` is at `at`, over `hit`, already: a move that is none is told to nobody (15.6.3, "perform a pointer move", step 5: "If x
/// is not equal to current x or y is not equal to current y"; Firefox 162 the same, and Chrome 160 tells of it).
fn isThere(state: *const InputState, pointer: *user_input.Pointer, at: user_input.Position, hit: *Instance) bool {
    if (pointer.pointer_type == .mouse and !state.isMousePlaced()) return false;
    const is = pointer.device_point orelse return false;
    const to = at.point() orelse return false;
    return is.x == to.x and is.y == to.y and pointer.currentTarget() == hit;
}

/// How much of `whole` turns between two times of it, in whole pixels that come to `whole` at the end.
fn turnOf(whole: f64, before: f64, over: f64) f64 {
    if (before == 0 and over == 1) return whole;
    return (if (over == 1) whole else @round(whole * over)) - @round(whole * before);
}

/// "Dispatch a scroll action" (15.6.4): the wheel turns over what is at the
/// point, by the part of the turn that is between `before` and `over`.
fn turnWheel(ctx: DispatchContext, action: *const Action, before: f64, over: f64) ?Failure {
    // Step 4.
    const target = switch (moveTarget(ctx, action)) {
        .target => |found| found,
        .stay => return null,
        .failure => |failure| return failure,
    };
    var hit = target.hit;
    // With no renderer an element is nowhere, and is what its own origin hits.
    if (target.at.point()) |on_page| {
        const document = (interfaces.Node.get_ownerDocument(hit) catch null) orelse return noSuchWindow();
        const point = html.pointer_point.fromPage(document, on_page);
        // Steps 5 and 6.
        if (isOutsideViewport(document, point) orelse return noSuchWindow()) return .{ .code = .move_target_out_of_bounds, .message = "the point to scroll at is outside the viewport" };
        hit = html.pointer_point.elementAt(document, point) orelse hit;
    }
    // "Perform a scroll" step 5: "If delta x is not equal to 0 or delta y is
    // not equal to 0".
    const turn: user_input.WheelDelta = .{ .x = turnOf(action.delta_x, before, over), .y = turnOf(action.delta_y, before, over) };
    if (turn.x == 0 and turn.y == 0) return null;
    var turned: user_input.Pointer = .{ .buttons = ctx.state.mouse.buttons };
    turned.place(target.at);
    _ = user_input.wheel(&turned, hit, turn, ctx.state.globalModifiers());
    return null;
}

/// What is in the corner of the viewport whose root element is `root`: that one without layout (the user's ruling, 2026-10-27).
fn atViewportOrigin(root: *Instance) *Instance {
    const document = (interfaces.Node.get_ownerDocument(root) catch null) orelse return root;
    return html.pointer_point.elementAt(html.focus.topLevelDocumentOf(document), html.pointer_point.toPage(document, .{})) orelse root;
}

/// Move `pointer` to the viewport's (0, 0), where a source starts.
fn placeAtViewportOrigin(ctx: DispatchContext, pointer: *user_input.Pointer, how: enum { moved, found }) ?Failure {
    const root = viewportRoot(ctx) orelse return noSuchWindow();
    pointer.place(.{ .origin = Weak.of(root), .x = 0, .y = 0, .from_viewport = true });
    switch (how) {
        .moved => user_input.pointerMove(pointer, atViewportOrigin(root), ctx.state.globalModifiers()),
        .found => user_input.pointerFound(pointer, atViewportOrigin(root), ctx.state.globalModifiers()),
    }
    if (pointer.pointer_type == .mouse) ctx.state.mouseIsPlaced();
    if (pointer.currentTarget() == null) return unsupportedMove();
    return null;
}

/// A touch source's action in this tick: its contact's change in the tick's
/// touch frame (`deliverTouchFrame`), and the element under it.
fn touchAction(ctx: DispatchContext, action: *Action, over: f64) ?Failure {
    const source = ctx.state.existingPointerSource(action.source_id) orelse return out_of_memory;
    const pointer = &source.pointer;
    switch (action.subtype) {
        .pause, .key_down, .key_up, .scroll => {},
        .pointer_move => {
            applyProperties(pointer, action.properties);
            switch (targetAt(ctx, action, over)) {
                .target => |t| {
                    pointer.touch_hit = Weak.of(t.hit);
                    pointer.place(t.at);
                },
                .stay => {},
                .failure => |failure| return failure,
            }
            // A touch out of contact has no hover: moving it only says where
            // it will touch.
            if (pointer.in_contact) pointer.touch_change = .moved;
        },
        .pointer_down => {
            // "If the source's pressed property contains button": a touch
            // already in contact.
            if (pointer.in_contact) return null;
            // A touch no move has placed is at the viewport's origin (as a
            // mouse's press, above).
            if ((if (pointer.touch_hit) |weak| weak.get() else null) == null) {
                const root = viewportRoot(ctx) orelse return noSuchWindow();
                pointer.touch_hit = Weak.of(atViewportOrigin(root));
                pointer.place(.{ .origin = Weak.of(root), .x = 0, .y = 0, .from_viewport = true });
            }
            applyProperties(pointer, action.properties);
            pointer.touch_change = .pressed;
        },
        .pointer_up => {
            if (!pointer.in_contact) return null;
            pointer.touch_change = .released;
        },
        .pointer_cancel => {
            if (!pointer.in_contact) return null;
            pointer.touch_change = .cancelled;
        },
    }
    return null;
}

/// The touch sources one touch frame carries (a touch screen's contacts).
const touch_points = 16;

/// Deliver the tick's touch frame: every touch source's contact.
fn deliverTouchFrame(state: *InputState) void {
    var points: [touch_points]*user_input.Pointer = undefined;
    var count: usize = 0;
    for (state.pointer_sources.items) |source| {
        if (source.pointer.pointer_type != .touch or count == points.len) continue;
        points[count] = &source.pointer;
        count += 1;
    }
    user_input.touchFrame(points[0..count], state.globalModifiers());
}

/// "Dispatch a keyDown action" / "dispatch a keyUp action".
fn dispatchKeyAction(ctx: DispatchContext, action: *Action) ?Failure {
    const state = ctx.state;
    const allocator = state.allocator;
    const source = state.keySource(action.source_id) orelse return out_of_memory;
    // A letter of several code points is on no key of a keyboard.
    const raw = firstCodePoint(action.value) orelse std.unicode.replacement_character;
    // Steps 1-2: the normalized key.
    const plain = keys.normalizedKey(raw, action.value);
    // And with Shift held what the same key types then, as on a keyboard and in every browser (docs/deviations.md).
    var shifted: [4]u8 = undefined;
    const typed: ?[]const u8 = if (state.globalModifiers().shift) if (keys.withShift(raw)) |letter| shifted[0 .. std.unicode.utf8Encode(letter, &shifted) catch 0] else null else null;
    const key = typed orelse plain;
    const down = action.subtype == .key_down;
    // Keyup step 3: "If the source's pressed item does not contain key,
    // return."
    const pressed_index = source.isPressed(plain);
    if (!down and pressed_index == null) return null;
    // Keydown step 3: repeat.
    const repeat = down and pressed_index != null;
    // Steps 4-6: code, location, keyCode.
    const code = keys.code(raw);
    const location = keys.location(raw);
    const key_code = keys.keyCode(key, code);
    // Steps 7-10: the modifiers.
    if (std.mem.eql(u8, key, "Alt")) source.alt = down;
    if (std.mem.eql(u8, key, "Shift")) source.shift = down;
    if (std.mem.eql(u8, key, "Control")) source.ctrl = down;
    if (std.mem.eql(u8, key, "Meta")) source.meta = down;
    // Step 11: pressed.
    if (down) {
        if (pressed_index == null) {
            const copy = allocator.dupe(u8, plain) catch return out_of_memory;
            source.pressed.append(allocator, copy) catch {
                allocator.free(copy);
                return out_of_memory;
            };
        }
    } else if (pressed_index) |i| {
        allocator.free(source.pressed.orderedRemove(i));
    }
    // Step 12: the events, where key events are routed.
    const document = ctx.document orelse return .{ .code = .no_such_window, .message = "the document to type into is gone" };
    const is_character = plain.ptr == action.value.ptr or (std.unicode.utf8CountCodepoints(key) catch 0) == 1;
    const input_key: user_input.Key = .{
        .key = key,
        .code = code orelse "",
        .location = location,
        .key_code = key_code,
        .text = if (is_character) key else null,
        .repeat = repeat,
    };
    if (down) {
        user_input.keyDown(&state.keyboard, document, input_key, state.globalModifiers());
    } else {
        user_input.keyUp(&state.keyboard, document, input_key, state.globalModifiers());
    }
    return null;
}

/// A pen's or touch's pointer properties from the action that moves or
/// presses it (15.6 "dispatch a pointerDown action" steps 7-15, "dispatch a
/// pointerMove action"): each the action's, or "the default value specified
/// for hardware that doesn't support that property".
fn applyProperties(pointer: *user_input.Pointer, properties: PointerProperties) void {
    pointer.width = properties.width orelse 1;
    pointer.height = properties.height orelse 1;
    pointer.pressure = if (properties.pressure) |p| @floatCast(p) else null;
    pointer.tangential_pressure = if (properties.tangential_pressure) |p| @floatCast(p) else 0;
    pointer.tilt_x = properties.tilt_x;
    pointer.tilt_y = properties.tilt_y;
    pointer.twist = properties.twist orelse 0;
    pointer.altitude_angle = properties.altitude_angle;
    pointer.azimuth_angle = properties.azimuth_angle;
}

/// The element a viewport point hits without layout: the document element
/// of the document key events go to (the user's 2026-10-27 ruling).
fn viewportRoot(ctx: DispatchContext) ?*Instance {
    const document = ctx.document orelse return null;
    return (interfaces.Document.get_documentElement(document) catch null) orelse null;
}

pub fn staleElement() Failure {
    return .{ .code = .stale_element_reference, .message = "the element is not connected to its document" };
}

pub fn unsupportedMove() Failure {
    return .{ .code = .unsupported_operation, .message = "Crane has no layout: relative pointer offsets and actions without a target are unsupported" };
}

pub fn noSuchWindow() Failure {
    return .{ .code = .no_such_window, .message = "the window is gone" };
}

/// An element held weakly, while it is alive, connected and in a document
/// some browsing context shows.
pub fn knownElement(weak_in: ?Weak) ?*Instance {
    const weak = weak_in orelse return null;
    const element = weak.get() orelse return null;
    if (!(interfaces.Node.get_isConnected(element) catch false)) return null;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    if (@import("dom").browser_state.browsingContextOf(window) == null) return null;
    return element;
}

test "a move that takes time has a part for each frame, and a turn of the wheel comes to all of it" {
    var tick: Tick = .{};
    defer tick.deinit(std.testing.allocator);
    const allocator = std.testing.allocator;
    try std.testing.expectEqual(0, tick.parts());
    for ([_]struct { Subtype, ?f64, u32 }{ .{ .pause, 1000, 0 }, .{ .pointer_move, 0, 0 }, .{ .pointer_move, 1, 1 }, .{ .scroll, 200, 12 }, .{ .pointer_move, null, 12 } }) |one| {
        try tick.actions.append(allocator, .{ .source_type = .none, .source_id = try allocator.dupe(u8, "a"), .subtype = one[0], .duration = one[1] });
        try std.testing.expectEqual(one[2], tick.parts());
    }
    var turned: f64 = 0;
    for (0..12) |i| turned += turnOf(150, @as(f64, @floatFromInt(i)) / 12, if (i == 11) 1 else @as(f64, @floatFromInt(i + 1)) / 12);
    try std.testing.expectEqual(150, turned);
    try std.testing.expectEqual(1.5, turnOf(1.5, 0, 1));
}

test "a tick's duration is its longest pause, pointerMove or scroll" {
    var tick: Tick = .{};
    defer tick.deinit(std.testing.allocator);
    const allocator = std.testing.allocator;
    try tick.actions.append(allocator, .{ .source_type = .none, .source_id = try allocator.dupe(u8, "a"), .subtype = .pause, .duration = 40 });
    try tick.actions.append(allocator, .{ .source_type = .pointer, .source_id = try allocator.dupe(u8, "b"), .subtype = .pointer_move, .duration = 90 });
    try tick.actions.append(allocator, .{ .source_type = .key, .source_id = try allocator.dupe(u8, "c"), .subtype = .key_down, .duration = 500 });
    try std.testing.expectEqual(@as(f64, 90), tick.duration());
    try tick.actions.append(allocator, .{ .source_type = .wheel, .source_id = try allocator.dupe(u8, "d"), .subtype = .scroll, .duration = 120 });
    try std.testing.expectEqual(@as(f64, 120), tick.duration());
}
