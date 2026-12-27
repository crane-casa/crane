//! Implementation for InputDeviceCapabilities interface
//!
//! https://wicg.github.io/input-device-capabilities/#the-inputdevicecapabilities-interface

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const InputDeviceCapabilities = interfaces.InputDeviceCapabilities;

pub const State = InputDeviceCapabilities.State;

pub const InternalState = dom.dictionary_event.DictionaryObject(InputDeviceCapabilities, dictionaries.InputDeviceCapabilitiesInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, deviceInitDict: webidl.Opt(dictionaries.InputDeviceCapabilitiesInit)) !void {
    return InternalState.keep(instance, deviceInitDict);
}

/// "Indicates whether this device dispatches touch events."
pub fn get_firesTouchEvents(instance: *runtime.Instance) anyerror!bool {
    return InternalState.get(instance, .firesTouchEvents);
}

/// "Indicates whether the pointer's movement scrolls".
pub fn get_pointerMovementScrolls(instance: *runtime.Instance) anyerror!bool {
    return InternalState.get(instance, .pointerMovementScrolls);
}
