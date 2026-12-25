//! The Generic Sensor API (specs/w3c/generic-sensor.md) and the interfaces that are made of it: what tells a page how its device is held and moved, how light it is
//! around it, and what is near (GitHub #1428).
//!
//! The platform says whether there is a sensor (`platform.capabilities.sensors`), and none does yet: a sensor is made and asked to start, and "connect to sensor"
//! answers false, as in Chrome on a machine without one. The page hears of it by an event named `error`, and no sensor ever has a reading.

const std = @import("std");
const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const permissions_policy = @import("html_core").permissions_policy;

const Instance = runtime.Instance;

/// 7.1.3, a Sensor's internal slots. (Its frequency is for what reads the device.)
pub const Slots = struct {
    pub const embedded_in_state = true;

    /// [[state]]. It is never "activated": that is a sensor that is connected.
    state: enum { idle, activating } = .idle,
    /// How often it was started: what start() found out is told while it is that start() which counts still.
    starts: u32 = 0,
};
pub const Own = runtime.OwnState(interfaces.Sensor.State, Slots);

/// "Construct an accelerometer object" and its kin: 1-2. "Let allowed be the result of invoking check sensor policy-controlled features with type. If allowed is
/// false, then throw a SecurityError." (The options have been converted: a frequency that is no finite number is a TypeError already.)
pub fn construct(sensor: *Instance, comptime features: []const permissions_policy.Feature) !void {
    // (A worker has no policy of its own that Crane keeps.)
    const document = dom.animations.registry.documentOfRealm(sensor.ctx) orelse return;
    inline for (features) |feature| if (!(dom.policy_containers.allowedToUse(document, feature) catch false))
        return runtime.exception_text.fail(error.SecurityError, "The permissions policy of the document has no '" ++ comptime feature.toString() ++ "'.");
}

/// 7.1.7, `start()`.
pub fn start(sensor: *Instance) !void {
    const own = Own.get(sensor) orelse return error.InvalidStateError;
    // 1. "If this.[[state]] is either "activating" or "activated", then return."
    if (own.state != .idle) return;
    comptime std.debug.assert(platform.capabilities.sensors == .unsupported);
    // 3.3-3.4. "Let connected be the result of invoking connect to sensor. If connected is false, queue a task to run notify error." (3.1, whether the user lets
    // the page read a sensor, is a question of one that is there.)
    const task = try sensor.ctx.allocator.create(Refusal);
    errdefer sensor.ctx.allocator.destroy(task);
    // 7.1.2: one that is activating is not collected.
    try engine.keepPlatformObjectAliveChecked(sensor);
    // 2.
    own.state = .activating;
    own.starts +%= 1;
    task.* = .{ .allocator = sensor.ctx.allocator, .sensor = sensor, .generation = runtime.SlabAllocator.generationOf(sensor), .number = own.starts };
    // (The text names no task source: HTML 8.1.7.5's generic one.)
    runtime.global_tasks.queueRealmGlobalTask(sensor.ctx, .dom_manipulation, Refusal.run, task, Refusal.drop) catch Refusal.drop(task);
}

/// 7.1.8, `stop()`.
pub fn stop(sensor: *Instance) !void {
    const own = Own.get(sensor) orelse return error.InvalidStateError;
    own.state = .idle;
}

/// The task that tells a sensor that there is none.
const Refusal = struct {
    allocator: std.mem.Allocator,
    sensor: *Instance,
    generation: u64,
    number: u32,

    fn drop(data: ?*anyopaque) void {
        const self: *Refusal = @ptrCast(@alignCast(data.?));
        self.end();
    }

    fn end(self: *Refusal) void {
        if (self.isLive()) engine.releasePlatformObject(self.sensor);
        self.allocator.destroy(self);
    }

    /// A sensor whose realm has ended went with it.
    fn isLive(self: *const Refusal) bool {
        return runtime.SlabAllocator.generationOf(self.sensor) == self.generation and self.sensor.ctx.hasEngine();
    }

    fn run(data: ?*anyopaque) void {
        const self: *Refusal = @ptrCast(@alignCast(data.?));
        defer self.end();
        if (!self.isLive()) return;
        const own = Own.get(self.sensor) orelse return;
        // (One that the page has stopped since hears nothing, as in Chrome.)
        if (own.state != .activating or own.starts != self.number) return;
        notifyError(self.sensor, own) catch {};
    }
};

/// 8.12, "notify error".
fn notifyError(sensor: *Instance, own: *Slots) !void {
    // 1.
    own.state = .idle;
    // 2. "Fire an event named "error" at sensor_instance using SensorErrorEvent with its error attribute initialized to error."
    const exception = try engine.newDOMException(sensor.ctx, "NotReadableError", "Could not connect to a sensor");
    const exception_generation = runtime.SlabAllocator.generationOf(exception);
    defer Instance.releaseIfUnwrapped(exception, exception_generation);
    const event = try interfaces.SensorErrorEvent.call_constructor(sensor.ctx, .initInterned("error"), .{ .base = .{}, .@"error" = exception });
    const event_generation = runtime.SlabAllocator.generationOf(event);
    defer Instance.releaseIfUnwrapped(event, event_generation);
    _ = try dom.fire_event.dispatchTrusted(sensor, event);
}
