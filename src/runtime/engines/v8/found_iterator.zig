//! The @@iterator method that overload resolution got of an argument (WebIDL 3.6 step 12.10: "method be ? GetMethod(V,
//! %Symbol.iterator%)"), for the conversion of that argument, which creates the sequence "from V and method" (step 14; GitHub #608).
//! Got again there, a getter would run twice and could answer another method.
//!
//! The call that resolves its overload has the record on its own stack, and the agent the list of them, the innermost first: the
//! arguments before the sequence are converted first, and their conversion may run script that makes other calls.
//!
//! Firefox 161 gets the method once, as the specification says; Chrome 159 and Safari 27.3 get it twice and iterate by the second
//! (probed with MessagePort.postMessage(message, transfer), 2026-12-23). Once is what a page can expect of its getter.

const v8 = @import("ffi.zig");
const isolate_templates = @import("isolate_templates.zig");

pub const Found = struct {
    /// The call and which of its arguments.
    info: ?*const v8.FunctionCallbackInfo = null,
    index: c_int = 0,
    /// OWNED until the conversion takes it.
    method: ?*v8.Value = null,
    outer: ?*Found = null,

    /// Keep `method` - TAKEN - for the conversion of argument `index` of the call `info`.
    pub fn begin(self: *Found, isolate: *v8.Isolate, info: *const v8.FunctionCallbackInfo, index: c_int, method: *v8.Value) void {
        const storage = isolate_templates.getTemplateStorage(isolate) orelse return v8.v8_Value_Dispose(method);
        self.* = .{ .info = info, .index = index, .method = method, .outer = storage.found_iterator };
        storage.found_iterator = self;
    }

    /// The call is over: `self` leaves the list, with the method that no conversion took.
    pub fn end(self: *Found, isolate: *v8.Isolate) void {
        if (self.info == null) return;
        if (isolate_templates.getTemplateStorage(isolate)) |storage| storage.found_iterator = self.outer;
        if (self.method) |method| v8.v8_Value_Dispose(method);
        self.* = .{};
    }
};

/// The method found of argument `index` of the call `info`, if one was: the caller's to release.
pub fn take(isolate: *v8.Isolate, info: *const v8.FunctionCallbackInfo, index: c_int) ?*v8.Value {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    var at = storage.found_iterator;
    while (at) |found| : (at = found.outer) {
        if (found.info != info or found.index != index) continue;
        defer found.method = null;
        return found.method;
    }
    return null;
}
