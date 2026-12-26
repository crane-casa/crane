//! Implementation for NDEFMessage interface
//!
//! https://w3c-cg.github.io/web-nfc/#the-ndefmessage-interface

const dictionaries = @import("dictionaries");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const web_nfc = @import("html").web_nfc;
const NDEFMessage = interfaces.NDEFMessage;

pub const State = NDEFMessage.State;

pub const InternalState = web_nfc.MessageState;
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, messageInit: dictionaries.NDEFMessageInit) !void {
    return web_nfc.initializeMessage(instance, messageInit);
}

pub fn get_records(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .records);
}
