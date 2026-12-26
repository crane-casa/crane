//! Implementation for BluetoothLEScanFilter interface
//!
//! https://bluetooth.spec.whatwg.org/scanning.html#bluetoothlescanfilter

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const BluetoothLEScanFilter = interfaces.BluetoothLEScanFilter;

pub const State = BluetoothLEScanFilter.State;

pub const ImplError = error{
    NotImplemented,
};

/// The two texts, its dictionary's members of their names (dom.dictionary_event).
const Texts = struct { name: ?runtime.DOMString, namePrefix: ?runtime.DOMString };
pub const InternalState = @import("dom").dictionary_event.DictionaryObject(BluetoothLEScanFilter, Texts);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Web Bluetooth Scanning 4.1, "BluetoothLEScanFilter(init)".
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(dictionaries.BluetoothLEScanFilterInit)) !void {
    const given = init_data.getOrDefault(.{});
    // 2. "If no member of init is present, throw a TypeError. A filter can't implicitly allow all advertisements."
    if (given.services == null and given.name == null and given.namePrefix == null and given.manufacturerData == null and given.serviceData == null)
        return runtime.exception_text.fail(error.TypeError, "A filter has to have at least one member.");
    // 3-5 are the steps of `manufacturerData`, `serviceData` and `services`, which are not there yet.
    // 6. "For each other present member in init, set this's attribute with a matching identifier to the value of the member."
    try InternalState.keep(instance, Texts{ .name = given.name, .namePrefix = given.namePrefix });
}

pub fn get_name(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .name);
}

pub fn get_namePrefix(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .namePrefix);
}

/// Getter for services
pub fn get_services(instance: *runtime.Instance) anyerror!runtime.JSValue {
    _ = instance;
    return error.NotImplemented;
}

/// Getter for manufacturerData
pub fn get_manufacturerData(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return error.NotImplemented;
}

/// Getter for serviceData
pub fn get_serviceData(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return error.NotImplemented;
}
