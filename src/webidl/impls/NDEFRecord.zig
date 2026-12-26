//! Implementation for NDEFRecord interface
//!
//! https://w3c-cg.github.io/web-nfc/#the-ndefrecord-interface

const dictionaries = @import("dictionaries");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const web_nfc = @import("html").web_nfc;
const NDEFRecord = interfaces.NDEFRecord;

pub const State = NDEFRecord.State;

pub const InternalState = web_nfc.RecordState;
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, recordInit: dictionaries.NDEFRecordInit) !void {
    return web_nfc.initializeRecord(instance, recordInit);
}

pub fn get_recordType(instance: *runtime.Instance) anyerror!runtime.USVString {
    return InternalState.get(instance, .recordType);
}

pub fn get_mediaType(instance: *runtime.Instance) anyerror!?runtime.USVString {
    return InternalState.get(instance, .mediaType);
}

pub fn get_id(instance: *runtime.Instance) anyerror!?runtime.USVString {
    return InternalState.get(instance, .id);
}

pub fn get_data(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .data);
}

pub fn get_encoding(instance: *runtime.Instance) anyerror!?runtime.USVString {
    return InternalState.get(instance, .encoding);
}

pub fn get_lang(instance: *runtime.Instance) anyerror!?runtime.USVString {
    return InternalState.get(instance, .lang);
}

pub fn call_toRecords(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return web_nfc.recordsIn(instance);
}
