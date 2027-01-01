//! Gamepad (specs/w3c/gamepad.md): the steps behind navigator.getGamepads(), Gamepad, GamepadButton, GamepadHapticActuator and the two
//! events (GitHub #276). The Gamepad impls answer script; what there is to answer is here.
//!
//! The hardware is the platform's (docs/platform-protocol.md 6.10.9), which in Crane is the embedder: it says which gamepads there are and how
//! they stand, already in the specification's terms - buttons and axes in the order of the "Standard Gamepad" where that is what the pad is,
//! each value normalized - so "initialize axes", "map and normalize axes" and their like are its work, and the mapping of the pad's raw inputs is
//! no state of a Gamepad here.
//!
//! How one list of the platform's comes to the pages:
//!
//! - `changed`, a task of the Browser's window loop, reads the list, and remembers of each device what "contains a gamepad user gesture"
//!   asks: which of its buttons were seen up, and which of its axes at rest.
//! - Each Window that it concerns gets one global task on the gamepad task source, `SyncTask`, which brings that Navigator's [[gamepads]]
//!   to the list: who is gone is disconnected, who is new is connected, who has other values is updated, and a first press shows the page
//!   what there is. The specification queues a task for each of these; here they are the steps of one, in its order, and the events fire
//!   in it. No page can tell: getGamepads() shows no pad before the event that announces it, as the text has it.
//! - A Window that has no Gamepad yet, and whose user did not press anything, is left alone: nothing of it could be seen. It is brought
//!   up to date by the first press. So a page that never asks has nothing of this, and where no embedder supplies a gamepad nothing runs.
//!
//! What a Window has here (`Slot`) goes with its document's unloading cleanup steps.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const platform = @import("platform");
const platform_state = @import("platform_state.zig");
const user_activation = @import("user_activation.zig");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const JSValue = runtime.JSValue;
const Link = dom.same_object.Link;
const exception_text = runtime.exception_text;

/// Whether this build has gamepads at all (`-Dplatform-without=gamepad` takes them out).
const supported = platform.capabilities.gamepad != .unsupported;

/// How far an axis is from its rest before that is somebody's doing ("The axis gesture threshold SHOULD be large enough that random jitter is not
/// considered interaction"): half way, as Chrome has it.
const axis_gesture_threshold = 0.5;

/// "It is RECOMMENDED that the user agent use a maximum of 5 seconds", of the delay and the vibration together.
const longest_effect_ms = 5000;

/// GamepadHapticEffectType, in the order of platform.GamepadEffects.
const effect_names = [_][]const u8{ "dual-rumble", "trigger-rumble" };

// ============================================================================
// The objects
// ============================================================================

/// A Gamepad's internal slots. Its impl's InternalState: the Gamepad owns it.
pub const Pad = struct {
    allocator: Allocator,
    /// [[connected]].
    connected: bool = true,
    /// [[exposed]].
    exposed: bool = false,
    /// [[timestamp]].
    timestamp: f64,
    /// index.
    index: i32,
    /// id, mapping and the values of the axes and buttons, as its platform gave them last.
    state: platform.GamepadState,
    /// [[axes]] and [[buttons]] as script has them: made when it asks, "the same object" until there are other values.
    axes: ?engine.TracedValueHold = null,
    buttons: ?engine.TracedValueHold = null,
    /// The GamepadButtons in `buttons`, which keeps them.
    cells: []Cell = &.{},

    const Cell = struct { object: Link, button: *Button };

    pub fn deinit(self: *Pad) void {
        if (self.axes) |held| held.release();
        if (self.buttons) |held| held.release();
        self.allocator.free(self.cells);
        self.allocator.destroy(self);
    }

    /// runtime.VTable.trace_held_nodes: the two arrays live as long as the Gamepad.
    pub fn traceHeldNodes(instance: *Instance, tracer: *engine.Tracer) void {
        const self = (instance.stateAs(interfaces.Gamepad.State) orelse return).own._internal orelse return;
        if (self.axes) |held| held.trace(tracer);
        if (self.buttons) |held| held.trace(tracer);
    }

    pub fn id(self: *const Pad) []const u8 {
        return self.state.id[0..self.state.id_length];
    }

    /// The axes getter steps.
    pub fn axesArray(self: *Pad, gamepad: *Instance) !JSValue {
        if (self.axes) |held| return (try engine.retainValue(gamepad.ctx, held.value())).take();
        var values: [self_axes]JSValue = undefined;
        const count = self.state.axis_count;
        for (self.state.axes[0..count], values[0..count]) |axis, *value| value.* = .fromNumber(axis);
        return keep(gamepad, &self.axes, try engine.createFrozenArray(gamepad.ctx, values[0..count]));
    }

    const self_axes = @typeInfo(@FieldType(platform.GamepadState, "axes")).array.len;
    const self_buttons = @typeInfo(@FieldType(platform.GamepadState, "buttons")).array.len;

    /// The buttons getter steps.
    pub fn buttonsArray(self: *Pad, gamepad: *Instance) !JSValue {
        if (self.buttons) |held| return (try engine.retainValue(gamepad.ctx, held.value())).take();
        const realm = gamepad.ctx;
        const count = self.state.button_count;
        const cells = try self.allocator.alloc(Cell, count);
        errdefer self.allocator.free(cells);
        var values: [self_buttons]JSValue = undefined;
        var made: usize = 0;
        // (One that has a wrapper is the collector's.)
        errdefer for (cells[0..made]) |cell| cell.object.instance.releaseIfUnwrapped(cell.object.generation);
        for (self.state.buttons[0..count], cells, values[0..count]) |state, *cell, *value| {
            const button = try realm.allocator.create(Button);
            button.* = .{ .allocator = realm.allocator, .state = state };
            const object = interfaces.GamepadButton.initWith(realm.allocator, realm, .{ .button = button }) catch |err| {
                realm.allocator.destroy(button);
                return err;
            };
            cell.* = .{ .object = .to(object), .button = button };
            made += 1;
            value.* = .fromInstance(object);
        }
        const array = try keep(gamepad, &self.buttons, try engine.createFrozenArray(realm, values[0..count]));
        self.allocator.free(self.cells);
        self.cells = cells;
        return array;
    }

    /// "The same object MUST be returned until ...": `array`, OWNED, is the Gamepad's from here, and the answer the caller's.
    fn keep(gamepad: *Instance, place: *?engine.TracedValueHold, array: engine.Owned) !JSValue {
        errdefer array.release();
        place.* = try engine.keepValueTracedFor(gamepad, gamepad.ctx, array.borrow());
        return array.take();
    }

    /// "Update gamepad state": the values of `now`, at `time`.
    fn update(self: *Pad, now: *const platform.GamepadState, time: f64) void {
        // Steps 1-2.
        self.timestamp = time;
        // Step 3, "map and normalize axes".
        if (!std.mem.eql(f64, self.state.axes[0..self.state.axis_count], now.axes[0..now.axis_count])) {
            if (self.axes) |held| held.release();
            self.axes = null;
        }
        // Step 4, "map and normalize buttons": the GamepadButtons are the same ones, and their values change in them.
        if (self.state.button_count != now.button_count) {
            if (self.buttons) |held| held.release();
            self.buttons = null;
            self.allocator.free(self.cells);
            self.cells = &.{};
        } else for (self.cells, now.buttons[0..self.cells.len]) |cell, state| {
            if (cell.object.isLive()) cell.button.state = state;
        }
        // Step 5, "record touches", has nobody to read them yet: no browser has Gamepad.touches.
        self.state = now.*;
    }
};

/// A GamepadButton's internal slots. Its impl's InternalState: the GamepadButton owns it.
pub const Button = struct {
    allocator: Allocator,
    /// [[pressed]], [[touched]] and [[value]].
    state: platform.GamepadButtonState,

    pub fn deinit(self: *Button) void {
        self.allocator.destroy(self);
    }
};

/// A GamepadHapticActuator's internal slots, but for [[playingEffectPromise]] (`Playing`). Its impl's InternalState: the actuator owns it.
pub const Actuator = struct {
    allocator: Allocator,
    /// The pad that it is in.
    device: u64,
    /// [[effects]].
    effects: platform.GamepadEffects,
    /// ... as script has them: [SameObject].
    array: ?engine.TracedValueHold = null,

    pub fn deinit(self: *Actuator) void {
        if (self.array) |held| held.release();
        self.allocator.destroy(self);
    }

    /// runtime.VTable.trace_held_nodes.
    pub fn traceHeldNodes(instance: *Instance, tracer: *engine.Tracer) void {
        const self = (instance.stateAs(interfaces.GamepadHapticActuator.State) orelse return).own._internal orelse return;
        if (self.array) |held| held.trace(tracer);
    }

    /// The effects getter steps.
    pub fn effectsArray(self: *Actuator, object: *Instance) !JSValue {
        if (self.array) |held| return (try engine.retainValue(object.ctx, held.value())).take();
        var names: [2]JSValue = undefined;
        var count: usize = 0;
        for ([_]bool{ self.effects.dual_rumble, self.effects.trigger_rumble }, effect_names) |has, name| if (has) {
            names[count] = .fromStringRef(name);
            count += 1;
        };
        return Pad.keep(object, &self.array, try engine.createFrozenArray(object.ctx, names[0..count]));
    }
};

/// "Constructing a GamepadHapticActuator" for `pad`.
pub fn actuatorOf(gamepad: *Instance, pad: *const Pad) !*Instance {
    const realm = gamepad.ctx;
    const actuator = try realm.allocator.create(Actuator);
    errdefer realm.allocator.destroy(actuator);
    actuator.* = .{ .allocator = realm.allocator, .device = pad.state.device, .effects = pad.state.effects };
    return interfaces.GamepadHapticActuator.initWith(realm.allocator, realm, .{ .actuator = actuator });
}

// ============================================================================
// What a Browser has
// ============================================================================

/// A gamepad that is connected, and what was seen of it.
const Device = struct {
    state: platform.GamepadState,
    /// `Registry.version` when its values last changed.
    changed_at: u64,
    /// The buttons that were up once: "If a button has never reported a pressed value of false then it SHOULD NOT be considered interaction",
    /// as a toggle switch that is on.
    was_up: std.StaticBitSet(max_buttons) = .empty,
    /// The axes that were near their rest once: a joystick that stays where it is put says nothing by being there.
    was_at_rest: std.StaticBitSet(max_axes) = .empty,

    const max_buttons = Pad.self_buttons;
    const max_axes = Pad.self_axes;

    /// "Contains a gamepad user gesture": somebody has a hand on it.
    fn containsGesture(self: *const Device) bool {
        for (self.state.buttons[0..self.state.button_count], 0..) |button, i| if (button.pressed and self.was_up.isSet(i)) return true;
        for (self.state.axes[0..self.state.axis_count], 0..) |axis, i| if (@abs(axis) > axis_gesture_threshold and self.was_at_rest.isSet(i)) return true;
        return false;
    }

    fn remember(self: *Device) void {
        for (self.state.buttons[0..self.state.button_count], 0..) |button, i| if (!button.pressed) self.was_up.set(i);
        for (self.state.axes[0..self.state.axis_count], 0..) |axis, i| if (@abs(axis) < axis_gesture_threshold) self.was_at_rest.set(i);
    }
};

/// A Navigator's internal slots.
const Slot = struct {
    window: Link,
    navigator: Link,
    /// [[gamepads]]: an index no pad has is null, and the last one is none.
    pads: std.ArrayListUnmanaged(?Entry) = .empty,
    /// [[hasGamepadGesture]].
    has_gesture: bool = false,
    /// A press that the task on its way has to show the page.
    gesture_comes: bool = false,
    /// A task for it is on its way.
    queued: bool = false,
    /// `Registry.version` that it was brought to.
    seen: u64 = 0,

    const Entry = struct {
        object: Link,
        pad: *Pad,

        /// The Navigator keeps them (`keepPads`); a realm that was torn down has freed them.
        fn live(self: Entry) ?*Pad {
            return if (self.object.isLive()) self.pad else null;
        }
    };

    fn find(self: *const Slot, device: u64) ?usize {
        for (self.pads.items, 0..) |item, i| {
            const pad = (item orelse continue).live() orelse continue;
            if (pad.state.device == device) return i;
        }
        return null;
    }
};

/// The one name under which a Navigator keeps its Gamepads, all of them in an array that nobody sees.
const pads_slot: engine.TracedSlot = .{ .name = "gamepads" };

/// An effect that plays: an actuator's [[playingEffectPromise]], until it is settled.
const Playing = struct {
    id: u64,
    actuator: Link,
    device: u64,
    realm: runtime.Context,
    promise: engine.PromiseCapability,
    timer: runtime.TimerId = 0,
    end: ?*EndOfEffect = null,
};

/// A Browser's gamepads (a BrowserScope supplement; the window thread).
pub const Registry = struct {
    allocator: Allocator,
    devices: std.ArrayListUnmanaged(Device) = .empty,
    slots: std.ArrayListUnmanaged(*Slot) = .empty,
    playing: std.ArrayListUnmanaged(Playing) = .empty,
    /// One more with each list of the platform's.
    version: u64 = 0,
    next_effect: u64 = 1,

    pub fn init(allocator: Allocator) Registry {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Registry) void {
        while (self.playing.items.len != 0) {
            var one = self.take(self.playing.items.len - 1);
            engine.releasePromiseCapability(&one.promise);
        }
        self.playing.deinit(self.allocator);
        for (self.slots.items) |slot| self.free(slot);
        self.slots.deinit(self.allocator);
        self.devices.deinit(self.allocator);
    }

    fn free(self: *Registry, slot: *Slot) void {
        slot.pads.deinit(self.allocator);
        self.allocator.destroy(slot);
    }

    fn slotOf(self: *const Registry, window: *const Instance) ?*Slot {
        for (self.slots.items) |slot| if (slot.window.instance == window and slot.window.isLive()) return slot;
        return null;
    }

    fn deviceOf(self: *const Registry, name: u64) ?*const Device {
        for (self.devices.items) |*device| if (device.state.device == name) return device;
        return null;
    }

    /// Take the platform's list in. True where somebody has a hand on one of them.
    fn read(self: *Registry, browser: *platform.BrowserPlatform) !bool {
        var states: std.ArrayListUnmanaged(platform.GamepadState) = .empty;
        defer states.deinit(self.allocator);
        while (true) {
            const count = platform.gamepads(browser, states.allocatedSlice());
            if (count <= states.capacity) {
                states.items.len = count;
                break;
            }
            try states.ensureTotalCapacity(self.allocator, count);
        }
        try self.devices.ensureTotalCapacity(self.allocator, self.devices.items.len + states.items.len);
        self.version += 1;
        // Who is gone: what was seen of it goes too, so that the same pad begins anew.
        var i: usize = 0;
        while (i < self.devices.items.len) {
            const name = self.devices.items[i].state.device;
            for (states.items) |*state| {
                if (state.device == name) break;
            } else {
                _ = self.devices.orderedRemove(i);
                continue;
            }
            i += 1;
        }
        var gesture = false;
        for (states.items) |*state| {
            const device = for (self.devices.items) |*device| {
                if (device.state.device == state.device) break device;
            } else blk: {
                self.devices.appendAssumeCapacity(.{ .state = state.*, .changed_at = self.version });
                break :blk &self.devices.items[self.devices.items.len - 1];
            };
            if (!std.meta.eql(device.state, state.*)) device.changed_at = self.version;
            device.state = state.*;
            gesture = device.containsGesture() or gesture;
            device.remember();
        }
        return gesture;
    }

    /// Out of the list, its timer ended. The caller settles or releases its promise.
    fn take(self: *Registry, index: usize) Playing {
        const one = self.playing.swapRemove(index);
        if (one.timer != 0) if (one.realm.getTimer()) |timer| {
            // `clearTimeout` hands a pending timer's data back.
            if (timer.clearTimeout(one.timer)) one.end.?.allocator.destroy(one.end.?);
        } else |_| {};
        return one;
    }

    fn playingOf(self: *const Registry, actuator: *const Instance) ?usize {
        for (self.playing.items, 0..) |*one, i| if (one.actuator.instance == actuator and one.actuator.isLive()) return i;
        return null;
    }
};

// ============================================================================
// From the embedder to the platform
// ============================================================================

pub const SupplyError = error{
    /// A value out of its range, more of something than there is room for, or a device twice (`check`).
    InvalidArgument,
    /// This build has no gamepads.
    NotSupported,
    OutOfMemory,
};

/// The embedder's gamepads, as they stand now. Any thread, while `scope` lives.
pub fn supply(scope: *runtime.BrowserScope, pads: []const platform.GamepadState) SupplyError!void {
    if (comptime !supported) return error.NotSupported;
    const browser = platform_state.in(scope) orelse return error.NotSupported;
    try check(pads);
    platform.supplyGamepads(browser, pads) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.NotSupported;
}

/// "All axis values MUST be linearly normalized to the range [-1 .. 1]", "All button values ... to the range [0 .. 1]"; an id is UTF-8, no count is
/// more than there is room for, and no two pads have one name.
fn check(pads: []const platform.GamepadState) error{InvalidArgument}!void {
    for (pads, 0..) |*pad, i| {
        if (pad.id_length > pad.id.len or pad.axis_count > pad.axes.len or pad.button_count > pad.buttons.len) return error.InvalidArgument;
        if (pad.touch_count > pad.touches.len or pad.touch_surface_count > pad.touch_surfaces.len) return error.InvalidArgument;
        if (!std.unicode.utf8ValidateSlice(pad.id[0..pad.id_length])) return error.InvalidArgument;
        for (pad.axes[0..pad.axis_count]) |axis| if (!(axis >= -1 and axis <= 1)) return error.InvalidArgument;
        for (pad.buttons[0..pad.button_count]) |button| if (!(button.value >= 0 and button.value <= 1)) return error.InvalidArgument;
        for (pad.touches[0..pad.touch_count]) |touch| if (!(@abs(touch.x) <= 1 and @abs(touch.y) <= 1)) return error.InvalidArgument;
        for (pads[0..i]) |*other| if (other.device == pad.device) return error.InvalidArgument;
    }
}

// ============================================================================
// From the platform to the pages
// ============================================================================

/// The platform's `gamepads_changed`, a task of the Browser's window loop: "When a gamepad becomes available on the system", "... unavailable",
/// and "When the system receives new button or axis input values", for each Window of the Browser.
pub fn changed(scope: *runtime.BrowserScope) void {
    if (comptime !supported) return;
    const browser = platform_state.in(scope) orelse return;
    const registry = scope.of(Registry) catch return;
    const gesture = registry.read(browser) catch return;
    const navigables = dom.browser_state.existingNavigablesIn(scope) orelse return;
    for (navigables.contexts()) |traversable| {
        if (traversable.parent != null or traversable.is_closed) continue;
        const active: *Instance = @ptrCast(@alignCast(traversable.getActiveDocument() orelse continue));
        // "A fully active descendant of a top-level traversable with user attention": each tab has system focus in Crane (html.focus), so
        // its visibility says it.
        const attended = gesture and traversable.traversableSystemVisibility() == .visible;
        var documents = dom.navigables.inclusiveDescendantDocuments(active, scope.allocator);
        defer documents.deinit(scope.allocator);
        for (documents.items) |entry| {
            if (runtime.SlabAllocator.generationOf(entry.document) != entry.generation) continue;
            tellDocument(registry, entry.document, attended);
        }
    }
}

fn tellDocument(registry: *Registry, document: *Instance, gesture: bool) void {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    const slot = registry.slotOf(window) orelse blk: {
        // Nothing that it could see.
        if (!gesture) return;
        // "If document is not null and is not allowed to use the "gamepad" permission, then abort these steps." (No report: the page asked
        // for nothing.)
        if (!(dom.policy_containers.allowedToUseWith(document, .gamepad, .{ .report = false }) catch false)) return;
        break :blk makeSlot(registry, window) catch return;
    };
    if (gesture) slot.gesture_comes = true;
    queueSync(registry, slot);
}

fn makeSlot(registry: *Registry, window: *Instance) !*Slot {
    const navigator = try interfaces.Window.get_navigator(window);
    try registry.slots.ensureUnusedCapacity(registry.allocator, 1);
    const slot = try registry.allocator.create(Slot);
    slot.* = .{ .window = .to(window), .navigator = .to(navigator) };
    registry.slots.appendAssumeCapacity(slot);
    return slot;
}

fn queueSync(registry: *Registry, slot: *Slot) void {
    if (slot.queued) return;
    const task = registry.allocator.create(SyncTask) catch return;
    task.* = .{ .allocator = registry.allocator, .registry = registry, .window = slot.window };
    runtime.global_tasks.queueGlobalTask(slot.window.instance, .gamepad, SyncTask.run, task, SyncTask.drop) catch return SyncTask.drop(task);
    slot.queued = true;
}

const SyncTask = struct {
    allocator: Allocator,
    registry: *Registry,
    window: Link,

    fn run(data: ?*anyopaque) void {
        const self: *SyncTask = @ptrCast(@alignCast(data orelse return));
        defer self.allocator.destroy(self);
        if (!self.window.isLive()) return;
        sync(self.registry, self.window.instance);
    }

    /// The Window's document is gone, and its slot with it, or the loop has ended.
    fn drop(data: ?*anyopaque) void {
        const self: *SyncTask = @ptrCast(@alignCast(data orelse return));
        self.allocator.destroy(self);
    }
};

/// Bring `window`'s Navigator to the platform's list. An event's listeners may do anything, its own frame's removal among it: what is behind
/// one begins with the slot again.
fn sync(registry: *Registry, window: *Instance) void {
    const realm = window.ctx;
    const first = registry.slotOf(window) orelse return;
    first.queued = false;
    const now = dom.performance_timeline.now(realm) orelse 0;
    // "When a gamepad becomes unavailable on the system", for each that is not in the list.
    while (true) {
        const slot = registry.slotOf(window) orelse return;
        const index = for (slot.pads.items, 0..) |item, i| {
            const entry = item orelse continue;
            const pad = entry.live() orelse break i;
            if (registry.deviceOf(pad.state.device) == null) break i;
        } else break;
        disconnect(registry, slot, index);
    }
    const slot = registry.slotOf(window) orelse return;
    // "When a gamepad becomes available on the system", up to the event.
    var fresh: std.ArrayListUnmanaged(Link) = .empty;
    defer fresh.deinit(registry.allocator);
    fresh.ensureTotalCapacity(registry.allocator, registry.devices.items.len) catch return;
    for (registry.devices.items) |*device| {
        if (slot.find(device.state.device)) |index| {
            // "Receives new button or axis input values": "update gamepad state", steps 1 to 5.
            if (device.changed_at > slot.seen) slot.pads.items[index].?.pad.update(&device.state, now);
            continue;
        }
        const gamepad = connect(registry, slot, &device.state, now) catch continue;
        // 3.4. "If navigator.[[hasGamepadGesture]] is true: 1. Set gamepad.[[exposed]] to true", and the event, below.
        if (slot.has_gesture) fresh.appendAssumeCapacity(gamepad);
    }
    slot.seen = registry.version;
    // "Update gamepad state", step 9: the first press shows the page every pad that there is.
    if (slot.gesture_comes and !slot.has_gesture) {
        // 9.1.
        slot.has_gesture = true;
        // 9.2. "For each connectedGamepad of navigator.[[gamepads]]":
        for (slot.pads.items) |item| fresh.appendAssumeCapacity((item orelse continue).object);
    }
    slot.gesture_comes = false;
    for (fresh.items) |gamepad| {
        const pad = (entryOf(slot, gamepad) orelse continue).pad;
        // 9.2.1.1-2.
        pad.exposed = true;
        pad.timestamp = now;
    }
    // 9.2.1.3. "... fire an event named gamepadconnected at gamepad's relevant global object ..."
    for (fresh.items) |gamepad| {
        const standing = registry.slotOf(window) orelse return;
        if (entryOf(standing, gamepad) == null) continue;
        fire(window, "gamepadconnected", gamepad.instance);
    }
}

fn entryOf(slot: *const Slot, gamepad: Link) ?Slot.Entry {
    for (slot.pads.items) |item| {
        const entry = item orelse continue;
        if (entry.object.instance == gamepad.instance and entry.object.generation == gamepad.generation and gamepad.isLive()) return entry;
    }
    return null;
}

/// "When a gamepad becomes available on the system", step 3.1 to 3.3, with "a new Gamepad" representing `state`.
fn connect(registry: *Registry, slot: *Slot, state: *const platform.GamepadState, now: f64) !Link {
    const realm = slot.window.instance.ctx;
    // "Selecting an unused gamepad index": the lowest that is free, or one more.
    const index = for (slot.pads.items, 0..) |item, i| {
        if (item == null) break i;
    } else slot.pads.items.len;
    try slot.pads.ensureTotalCapacity(registry.allocator, index + 1);
    const pad = try realm.allocator.create(Pad);
    pad.* = .{ .allocator = realm.allocator, .timestamp = now, .index = @intCast(index), .state = state.* };
    const gamepad = interfaces.Gamepad.initWith(realm.allocator, realm, .{ .pad = pad }) catch |err| {
        realm.allocator.destroy(pad);
        return err;
    };
    const link: Link = .to(gamepad);
    if (index == slot.pads.items.len) slot.pads.appendAssumeCapacity(null);
    slot.pads.items[index] = .{ .object = link, .pad = pad };
    keepPads(registry, slot) catch |err| {
        slot.pads.items[index] = null;
        trim(slot);
        gamepad.releaseIfUnwrapped(link.generation);
        return err;
    };
    return link;
}

/// "When a gamepad becomes unavailable on the system", step 2, for the one at `index`.
fn disconnect(registry: *Registry, slot: *Slot, index: usize) void {
    const entry = slot.pads.items[index].?;
    const window = slot.window;
    if (entry.live()) |pad| {
        // 2.1.
        pad.connected = false;
        // 2.2-2.3. (A task of the Window runs while its document is fully active.)
        if (pad.exposed) fire(window.instance, "gamepaddisconnected", entry.object.instance);
    }
    const standing = registry.slotOf(window.instance) orelse return;
    // 2.4-2.5.
    for (standing.pads.items) |*item| {
        if (item.* != null and item.*.?.object.instance == entry.object.instance and item.*.?.object.generation == entry.object.generation) item.* = null;
    }
    // 2.6. "While navigator.[[gamepads]] is not empty and the last item of it is null, remove the last item."
    trim(standing);
    keepPads(registry, standing) catch {};
}

fn trim(slot: *Slot) void {
    while (slot.pads.items.len != 0 and slot.pads.items[slot.pads.items.len - 1] == null) _ = slot.pads.pop();
}

/// The Navigator keeps the Gamepads of its list, and no other.
fn keepPads(registry: *Registry, slot: *const Slot) !void {
    if (!slot.navigator.isLive()) return error.InvalidState;
    const navigator = slot.navigator.instance;
    const values = try registry.allocator.alloc(JSValue, slot.pads.items.len);
    defer registry.allocator.free(values);
    for (slot.pads.items, values) |item, *value| value.* = if (item) |entry| .fromInstance(entry.object.instance) else .null;
    const array = try engine.createSequenceOfValues(navigator.ctx, values);
    defer array.release();
    try engine.traceValueChecked(navigator, array.borrow(), pads_slot);
}

/// "Fire an event named `event_type` at `window` using GamepadEvent with its gamepad attribute initialized to gamepad."
fn fire(window: *Instance, comptime event_type: []const u8, gamepad: *Instance) void {
    // No event is made that nobody can hear, as in dom.fire_event.
    if (!dom.event_path.mayHear(window, dom.event_listener_types.known(event_type))) return;
    const event = interfaces.GamepadEvent.initWith(window.ctx.allocator, window.ctx, .{
        .gamepad_event_type = runtime.DOMString.initInterned(event_type),
        .gamepad_event_init = dictionaries.GamepadEventInit{ .base = .{}, .gamepad = gamepad },
    }) catch return;
    _ = dom.fire_event.dispatchForgotten(window, event, .{}) catch {};
}

// ============================================================================
// navigator.getGamepads()
// ============================================================================

/// The getGamepads() method steps of `navigator`: a sequence, OWNED.
pub fn getGamepads(navigator: *Instance) !JSValue {
    const realm = navigator.ctx;
    const nothing: []const JSValue = &.{};
    // 1. "Let doc be the current global object's associated Document."
    // 2. "If doc is null or doc is not fully active, then return an empty list."
    const window = user_activation.windowOfRealm(realm) orelse return (try engine.createSequenceOfValues(realm, nothing)).take();
    const document = try interfaces.Window.get_document(window);
    if (!dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document))) return (try engine.createSequenceOfValues(realm, nothing)).take();
    // 3. "If doc is not allowed to use the "gamepad" permission, then throw a "SecurityError" DOMException and abort these steps."
    if (!try dom.policy_containers.allowedToUse(document, .gamepad))
        return exception_text.fail(error.SecurityError, "The document may not use gamepads, by its permissions policy.");
    if (comptime !supported) return (try engine.createSequenceOfValues(realm, nothing)).take();
    const registry = (realm.browserScope() orelse return (try engine.createSequenceOfValues(realm, nothing)).take()).existing(Registry);
    const slot = if (registry) |some| some.slotOf(window) else null;
    // 4. "If this.[[hasGamepadGesture]] is false, then return an empty list."
    if (slot == null or !slot.?.has_gesture) return (try engine.createSequenceOfValues(realm, nothing)).take();
    // 5. "Let now be the current high resolution time given the current global object."
    const now = dom.performance_timeline.now(realm) orelse 0;
    // 6-7.
    const values = try registry.?.allocator.alloc(JSValue, slot.?.pads.items.len);
    defer registry.?.allocator.free(values);
    for (slot.?.pads.items, values) |item, *value| {
        value.* = .null;
        const entry = item orelse continue;
        const pad = entry.live() orelse continue;
        // 7.1. (One that came since the press is exposed by its event; this is the one whose event is still to come.)
        if (!pad.exposed) {
            pad.exposed = true;
            pad.timestamp = now;
        }
        // 7.2.
        value.* = .fromInstance(entry.object.instance);
    }
    // 8.
    return (try engine.createSequenceOfValues(realm, values)).take();
}

/// `document` is shown again out of the back/forward cache: it was told of nothing that happened meanwhile.
pub fn resumed(document: *Instance) void {
    const registry = runtime.BrowserScope.ofInstance(document).existing(Registry) orelse return;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    const slot = registry.slotOf(window) orelse return;
    if (slot.seen != registry.version) queueSync(registry, slot);
}

/// HTML's unloading document cleanup steps (dom.unloading_cleanup.installDocumentOnly): what `environment`'s Window had.
pub fn unloadingCleanup(environment: runtime.Context) void {
    const registry = (environment.browserScope() orelse return).existing(Registry) orelse return;
    var i: usize = 0;
    while (i < registry.playing.items.len) {
        if (registry.playing.items[i].realm != environment) {
            i += 1;
            continue;
        }
        // The page that asked for it is gone: nobody is there to end it.
        const device = registry.playing.items[i].device;
        var one = registry.take(i);
        engine.releasePromiseCapability(&one.promise);
        stop(environment, device);
    }
    var j: usize = 0;
    while (j < registry.slots.items.len) {
        const slot = registry.slots.items[j];
        if (slot.window.isLive() and slot.window.instance.ctx != environment) {
            j += 1;
            continue;
        }
        _ = registry.slots.swapRemove(j);
        registry.free(slot);
    }
}

// ============================================================================
// Haptics
// ============================================================================

/// GamepadHapticsResult.
const Outcome = enum {
    complete,
    preempted,

    fn word(self: Outcome) JSValue {
        return .fromStringRef(@tagName(self));
    }
};

/// The playEffect() method steps of `object`, whose slots are `actuator`: the promise, OWNED.
pub fn playEffect(object: *Instance, actuator: *const Actuator, kind: platform.GamepadEffectKind, params: dictionaries.GamepadEffectParameters) !JSValue {
    const realm = object.ctx;
    // 1. "If params does not describe a valid effect of type type, return a promise rejected with a TypeError."
    const effect = validEffect(kind, params) orelse
        return exception_text.fail(error.TypeError, "An effect's magnitudes are from 0 to 1, and its delay and its duration are 5,000 milliseconds together at the most.");
    // 2-3.
    try expectShown(realm);
    if (comptime !supported) return exception_text.fail(error.NotSupportedError, "There are no gamepads.");
    const scope = runtime.BrowserScope.ofInstance(object);
    const registry = try scope.of(Registry);
    // 4. "If this.[[playingEffectPromise]] is not null": it is preempted, from a task.
    if (registry.playingOf(object)) |index| {
        var previous = registry.take(index);
        settleLater(registry.allocator, &previous, .preempted);
    }
    // 5. "If this GamepadHapticActuator cannot play effects with type type, return a promise rejected with reason NotSupportedError." A pad
    // that is gone plays nothing.
    const plays = switch (effect.kind) {
        .dual_rumble => actuator.effects.dual_rumble,
        .trigger_rumble => actuator.effects.trigger_rumble,
    };
    if (!plays or registry.deviceOf(actuator.device) == null) return exception_text.fail(error.NotSupportedError, "The gamepad has no such effect, or is gone.");
    const browser = platform_state.of(realm) orelse return error.NotSupportedError;
    // 6. "Let [[playingEffectPromise]] be a new promise."
    try registry.playing.ensureUnusedCapacity(registry.allocator, 1);
    var promise = try engine.createPromise(realm);
    errdefer engine.releasePromiseCapability(&promise);
    const answer = try engine.retainValue(realm, promise.promiseValue() orelse return error.InvalidStateError);
    errdefer answer.release();
    // 7-8. "Issue a haptic effect", and its end, whose time is known: the delay and the duration.
    const timer = try realm.getTimer();
    const end = try registry.allocator.create(EndOfEffect);
    end.* = .{ .allocator = registry.allocator, .registry = registry, .id = registry.next_effect };
    const timer_id = timer.setTimeoutOwned(@as(u64, effect.start_delay) + effect.duration, EndOfEffect.run, end, EndOfEffect.drop);
    if (timer_id == 0) {
        registry.allocator.destroy(end);
        return error.OutOfMemory;
    }
    registry.next_effect += 1;
    registry.playing.appendAssumeCapacity(.{ .id = end.id, .actuator = .to(object), .device = actuator.device, .realm = realm, .promise = promise, .timer = timer_id, .end = end });
    _ = platform.playGamepadEffect(browser, actuator.device, &effect);
    // 9.
    return answer.take();
}

/// "Valid effect", with `params` as the platform takes them; null where it is none.
fn validEffect(kind: platform.GamepadEffectKind, params: dictionaries.GamepadEffectParameters) ?platform.GamepadEffect {
    const duration = params.duration orelse 0;
    const start_delay = params.startDelay orelse 0;
    if (duration > longest_effect_ms or start_delay > longest_effect_ms or duration + start_delay > longest_effect_ms) return null;
    var effect: platform.GamepadEffect = .{
        .kind = kind,
        .duration = @intCast(duration),
        .start_delay = @intCast(start_delay),
        .strong_magnitude = params.strongMagnitude orelse 0,
        .weak_magnitude = params.weakMagnitude orelse 0,
    };
    // "... none of which are required": the triggers are a trigger-rumble's alone.
    if (kind == .trigger_rumble) {
        effect.left_trigger = params.leftTrigger orelse 0;
        effect.right_trigger = params.rightTrigger orelse 0;
    }
    for ([_]f64{ effect.strong_magnitude, effect.weak_magnitude, effect.left_trigger, effect.right_trigger }) |magnitude| {
        if (!(magnitude >= 0 and magnitude <= 1)) return null;
    }
    return effect;
}

/// "If document is null or document is not fully active or document's visibility state is "hidden", return a promise rejected with an
/// "InvalidStateError" DOMException."
fn expectShown(realm: runtime.Context) !void {
    if (user_activation.windowOfRealm(realm)) |window| {
        const document = try interfaces.Window.get_document(window);
        if (dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document)) and !(try interfaces.Document.get_hidden(document))) return;
    }
    return exception_text.fail(error.InvalidStateError, "A gamepad vibrates for a document that is shown.");
}

/// The reset() method steps of `object`: the promise, OWNED.
pub fn reset(object: *Instance) !JSValue {
    const realm = object.ctx;
    // 1-2.
    try expectShown(realm);
    // 3-4. "... Stop haptic effects on this's gamepad's actuator. If the effect has been successfully stopped ...: effectPromise with
    // "preempted"", from a task.
    if (realm.browserScope()) |scope| if (scope.existing(Registry)) |registry| if (registry.playingOf(object)) |index| {
        var previous = registry.take(index);
        stop(realm, previous.device);
        settleLater(registry.allocator, &previous, .preempted);
    };
    // "Resolve resetResultPromise with "complete"". 5. "Return resetResultPromise."
    return (try engine.createResolvedPromise(realm, Outcome.complete.word())).take();
}

/// "Handling visibility change": `document`'s visibility state is "hidden" now.
pub fn hidden(document: *Instance) void {
    const registry = runtime.BrowserScope.ofInstance(document).existing(Registry) orelse return;
    var i: usize = 0;
    while (i < registry.playing.items.len) {
        if (registry.playing.items[i].realm != document.ctx) {
            i += 1;
            continue;
        }
        // 1-2. The promise, from a task, with "preempted". 3. "Stop haptic effects on actuator."
        var one = registry.take(i);
        stop(one.realm, one.device);
        settleLater(registry.allocator, &one, .preempted);
    }
}

fn stop(realm: runtime.Context, device: u64) void {
    if (comptime !supported) return;
    platform.stopGamepadEffect(platform_state.of(realm) orelse return, device);
}

/// An effect's time is over: a timer's.
const EndOfEffect = struct {
    allocator: Allocator,
    registry: *Registry,
    id: u64,

    /// playEffect() step 8.2, which is a task of its own here.
    fn run(data: ?*anyopaque) void {
        const self: *EndOfEffect = @ptrCast(@alignCast(data orelse return));
        defer self.allocator.destroy(self);
        const index = for (self.registry.playing.items, 0..) |*one, i| {
            if (one.id == self.id) break i;
        } else return;
        // Its timer has fired.
        self.registry.playing.items[index].timer = 0;
        var one = self.registry.take(index);
        settleLater(self.registry.allocator, &one, .complete);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *EndOfEffect = @ptrCast(@alignCast(data orelse return));
        self.allocator.destroy(self);
    }
};

/// "Queue a global task on the gamepad task source with the relevant global object of this to resolve effectPromise with" `outcome`. TAKES the promise.
fn settleLater(allocator: Allocator, one: *Playing, outcome: Outcome) void {
    engine.promiseAnswerComes(&one.promise);
    const task = allocator.create(SettleTask) catch return engine.releasePromiseCapability(&one.promise);
    task.* = .{ .allocator = allocator, .realm = one.realm, .promise = one.promise, .outcome = outcome };
    runtime.global_tasks.queueAnswer(one.realm, .gamepad, SettleTask.run, task, SettleTask.drop) catch SettleTask.drop(task);
}

const SettleTask = struct {
    allocator: Allocator,
    realm: runtime.Context,
    promise: engine.PromiseCapability,
    outcome: Outcome,

    fn run(data: ?*anyopaque) void {
        const self: *SettleTask = @ptrCast(@alignCast(data orelse return));
        defer drop(self);
        _ = runtime.global_tasks.answerInRealm(self.realm, settle, self);
    }

    fn settle(data: ?*anyopaque) void {
        const self: *SettleTask = @ptrCast(@alignCast(data orelse return));
        engine.resolvePromise(&self.promise, self.outcome.word()) catch {};
    }

    fn drop(data: ?*anyopaque) void {
        const self: *SettleTask = @ptrCast(@alignCast(data orelse return));
        engine.releasePromiseCapability(&self.promise);
        self.allocator.destroy(self);
    }
};
