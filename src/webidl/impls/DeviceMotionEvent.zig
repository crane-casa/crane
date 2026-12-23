//! Implementation for DeviceMotionEvent interface
//!
//! https://w3c.github.io/deviceorientation/#devicemotionevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const dictionary_event = @import("dom").dictionary_event;
const DeviceMotionEvent = @import("interfaces").DeviceMotionEvent;

pub const State = DeviceMotionEvent.State;
/// What the attributes are initialized to: each dictionary of numbers as the object that shows them.
const Members = struct {
    base: dictionaries.EventInit,
    acceleration: ?*runtime.Instance = null,
    accelerationIncludingGravity: ?*runtime.Instance = null,
    rotationRate: ?*runtime.Instance = null,
    interval: f64,
};
pub const InternalState = dictionary_event.DictionaryEvent(DeviceMotionEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.DeviceMotionEventInit)) !void {
    const given: dictionaries.DeviceMotionEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{} };
    const ctx = instance.ctx;
    var made: dictionary_event.MadeObjects(3) = .{};
    errdefer made.release();
    var members: Members = .{ .base = given.base, .interval = given.interval orelse 0 };
    if (given.acceleration) |values| members.acceleration = made.add(try interfaces.DeviceMotionEventAcceleration.initWith(ctx.allocator, ctx, .{ .values = values }));
    if (given.accelerationIncludingGravity) |values| members.accelerationIncludingGravity = made.add(try interfaces.DeviceMotionEventAcceleration.initWith(ctx.allocator, ctx, .{ .values = values }));
    if (given.rotationRate) |values| members.rotationRate = made.add(try interfaces.DeviceMotionEventRotationRate.initWith(ctx.allocator, ctx, .{ .values = values }));
    try InternalState.construct(instance, @"type", members);
}

pub fn get_acceleration(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .acceleration);
}

pub fn get_accelerationIncludingGravity(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .accelerationIncludingGravity);
}

pub fn get_rotationRate(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .rotationRate);
}

pub fn get_interval(instance: *runtime.Instance) anyerror!f64 {
    return InternalState.get(instance, .interval);
}

/// Operation: requestPermission
pub fn call_static_requestPermission(instance: *runtime.Instance) anyerror!runtime.JSValue {
    _ = instance;
    return error.NotImplemented;
}
