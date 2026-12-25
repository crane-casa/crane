//! The `stack` of an exception that a script made (GitHub #928).
//!
//! `new DOMException(message, name)` keeps where it was made, and the accessor of Error.prototype makes the text when somebody reads it.
//! V8's half, how a stack is known again and what the text is, is v8_wrapper.cpp's ("WHERE A SCRIPT MADE AN EXCEPTION"); the exception's,
//! webidl/impls/DOMException.zig's.

const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");

/// `instance`, an exception that the construct call `info` has made, keeps the calls that led there.
pub inline fn keep(info: *const ffi.FunctionCallbackInfo, instance: *runtime.Instance) void {
    if (ffi.v8_FunctionCallbackInfo_TakeTrace(info)) |trace| dom.dom_exceptions.keepTrace(instance, trace);
}

/// What the `stack` of `object`, a platform object's instance, is made of (v8_Isolate_SetExceptionTexts): false for one that is no exception.
pub fn textsOf(object: *anyopaque, texts: *ffi.ExceptionTexts) callconv(.c) bool {
    const instance: *runtime.Instance = @ptrCast(@alignCast(object));
    if (!instance.implements(@import("interfaces").DOMException.State)) return false;
    const said = dom.dom_exceptions.textsOf(instance) orelse return false;
    texts.* = .{ .name = said.name.ptr, .name_length = said.name.len, .message = said.message.ptr, .message_length = said.message.len, .trace = said.trace };
    return true;
}
