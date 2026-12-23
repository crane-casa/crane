//! Implementation for DeviceChangeEvent interface
//!
//! https://w3c.github.io/mediacapture-main/#devicechangeevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const DeviceChangeEvent = @import("interfaces").DeviceChangeEvent;

pub const State = DeviceChangeEvent.State;
/// What the attributes are initialized to: devices from the dictionary, and userInsertedDevices, which no member gives -
/// "otherwise, an empty list".
const Members = struct { base: dictionaries.EventInit, devices: []const *runtime.Instance, userInsertedDevices: []const *runtime.Instance = &.{} };
pub const InternalState = dictionary_event.DictionaryEvent(DeviceChangeEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.DeviceChangeEventInit)) !void {
    const given: dictionaries.DeviceChangeEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{} };
    try InternalState.construct(instance, @"type", Members{ .base = given.base, .devices = given.devices orelse &.{} });
}

pub fn get_devices(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .devices);
}

pub fn get_userInsertedDevices(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .userInsertedDevices);
}
