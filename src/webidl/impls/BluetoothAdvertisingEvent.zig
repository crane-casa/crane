//! Implementation for BluetoothAdvertisingEvent interface
//!
//! https://webbluetoothcg.github.io/web-bluetooth/#bluetoothadvertisingevent

const std = @import("std");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const dictionaries = @import("dictionaries");
const interfaces = @import("interfaces");
const dictionary_event = @import("dom").dictionary_event;
const BluetoothAdvertisingEvent = @import("interfaces").BluetoothAdvertisingEvent;

pub const State = BluetoothAdvertisingEvent.State;
/// What the attributes are initialized to: every service as its UUID, and both maps present.
const Members = struct {
    base: dictionaries.EventInit,
    device: *runtime.Instance,
    uuids: []const runtime.DOMString,
    name: ?runtime.DOMString,
    appearance: ?u16,
    txPower: ?i8,
    rssi: ?i8,
    manufacturerData: *runtime.Instance,
    serviceData: *runtime.Instance,
};
pub const InternalState = dictionary_event.DictionaryEvent(BluetoothAdvertisingEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Web Bluetooth 5.2.3, the constructor steps. No page reaches them in Crane yet: `device` is required, and nothing makes a
/// BluetoothDevice.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, init_data: dictionaries.BluetoothAdvertisingEventInit) !void {
    const ctx = instance.ctx;
    var arena: std.heap.ArenaAllocator = .init(ctx.allocator);
    defer arena.deinit();
    // 2. uuids: BluetoothUUID.getService() of each, or none.
    const given = init_data.uuids orelse &.{};
    const uuids = try arena.allocator().alloc(runtime.DOMString, given.len);
    for (given, uuids) |service, *uuid| uuid.* = .initInterned(try serviceUuid(arena.allocator(), service));
    var made: dictionary_event.MadeObjects(2) = .{};
    errdefer made.release();
    // 3-4. The maps. One that is given is kept as it is, not copied: a map in Crane has no entry to copy, since only a device's
    // advertisement makes one. TODO: copy the mappings when Web Bluetooth reads advertisements.
    const manufacturer_data = init_data.manufacturerData orelse made.add(try interfaces.BluetoothManufacturerDataMap.init(ctx.allocator, ctx));
    const service_data = init_data.serviceData orelse made.add(try interfaces.BluetoothServiceDataMap.init(ctx.allocator, ctx));
    // 1. The members the event constructing steps set.
    try InternalState.construct(instance, @"type", Members{
        .base = init_data.base,
        .device = init_data.device,
        .uuids = uuids,
        .name = init_data.name,
        .appearance = init_data.appearance,
        .txPower = init_data.txPower,
        .rssi = init_data.rssi,
        .manufacturerData = manufacturer_data,
        .serviceData = service_data,
    });
}

/// BluetoothUUID.getService(`service`): a 16- or 32-bit alias as its 128-bit UUID, a valid UUID as it is.
fn serviceUuid(arena: std.mem.Allocator, service: typedefs.DOMStringOrUnsignedLong) ![]const u8 {
    switch (service) {
        .ulong => |alias| return std.fmt.allocPrint(arena, "{x:0>8}-0000-1000-8000-00805f9b34fb", .{alias}),
        .domstring => |name| {
            const text = name.asSlice();
            // A valid UUID is 36 characters of lowercase hexadecimal digits, with four hyphens.
            if (text.len != 36) return error.TypeError;
            for (text, 0..) |c, i| {
                const valid = switch (i) {
                    8, 13, 18, 23 => c == '-',
                    else => std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'),
                };
                // TODO: a valid name of the assigned services ("heart_rate") is its UUID; Crane has no table of them.
                if (!valid) return error.TypeError;
            }
            return text;
        },
    }
}

pub fn get_device(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .device);
}

pub fn get_uuids(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .uuids);
}

pub fn get_name(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .name);
}

pub fn get_appearance(instance: *runtime.Instance) anyerror!?u16 {
    return InternalState.get(instance, .appearance);
}

pub fn get_txPower(instance: *runtime.Instance) anyerror!?i8 {
    return InternalState.get(instance, .txPower);
}

pub fn get_rssi(instance: *runtime.Instance) anyerror!?i8 {
    return InternalState.get(instance, .rssi);
}

pub fn get_manufacturerData(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .manufacturerData);
}

pub fn get_serviceData(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .serviceData);
}
