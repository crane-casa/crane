//! A stack trace goes through the engine's frames and out on the other side.
//!
//! Whatever Crane does for a page it does below V8: a panic's trace, a
//! crash's banner and log, an allocation's trace in a test all start in a
//! function that a script called and have to reach the Zig that ran the
//! script. Zig's walker finds a frame's caller by the program's unwind table,
//! or, where the table has nothing, by the frame pointers.
//!
//! V8 with its profiles, build 2, had no entry there on arm64 Macs: clang
//! makes no unwind table there for C++ without exceptions, and Zig's linker
//! left the whole of V8 to the entry of the function that stood before it,
//! zlib's adler32, which has no frame. A trace that met V8's C++ said that
//! one frame ten thousand times and nothing more (GitHub #51). Until then the
//! function before V8 happened to be one that the walker checks and refuses.
//!
//! Two ways lead from Zig to a native function: V8's C++ alone, where a host
//! calls the function itself, and C++, the builtins and the interpreter,
//! where a script does.

const std = @import("std");
const builtin = @import("builtin");
const test_process = @import("test_process.zig");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;

var test_agent: test_process.TestAgent = .{};

/// The trace the native function took of the call it was in.
const Trace = struct {
    addresses: [256]usize = undefined,
    len: usize = 0,

    /// Where in the trace the walk is back in the function that `address`
    /// returns to; null: it never got there.
    fn reaches(self: *const Trace, address: usize) ?usize {
        return std.mem.indexOfScalar(usize, self.addresses[0..self.len], address);
    }
};
var taken: Trace = .{};

fn takeTrace(_: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    // As the crash handler asks (tools/crash_handler.zig).
    taken.len = std.debug.captureCurrentStackTrace(.{ .allow_unsafe_unwind = true }, &taken.addresses).return_addresses.len;
}

/// Calls the native function as a host does, and says where it returns to.
noinline fn callDirectly(context: *ffi.Context, function: *ffi.Function, receiver: *ffi.Object) !usize {
    var none: [1]*ffi.Value = undefined;
    const result = ffi.v8_Function_Call(function, context, @ptrCast(receiver), 0, &none) orelse return error.CallThrew;
    ffi.v8_Value_Dispose(result);
    return @returnAddress();
}

/// Calls it from a script.
noinline fn callFromScript(context: *ffi.Context, isolate: *ffi.Isolate) !usize {
    const source = "(function outer() { return (function inner() { return takeTrace(); })(); })()";
    const text = ffi.v8_String_NewFromUtf8(isolate, source.ptr, source.len) orelse return error.NoString;
    defer ffi.v8_String_Dispose(text);
    const script = ffi.v8_Script_Compile(context, text) orelse return error.NoScript;
    defer ffi.v8_Script_Dispose(script);
    const result = ffi.v8_Script_Run(context, script) orelse return error.ScriptThrew;
    ffi.v8_Value_Dispose(result);
    return @returnAddress();
}

test "a trace taken in a native function reaches the Zig below the engine, called by a host and by a script" {
    if (builtin.strip_debug_info) {
        std.debug.print("SKIPPED: this program has no debug information (-Dstrip-tests), and Zig's walker takes no trace in such a program\n", .{});
        return error.SkipZigTest;
    }
    const isolate = try test_agent.open(.{});
    defer test_agent.close();
    const context = test_agent.context.?;

    const template = ffi.v8_FunctionTemplate_New(isolate, takeTrace, null) orelse return error.NoTemplate;
    defer ffi.v8_FunctionTemplate_Dispose(template);
    const function = ffi.v8_FunctionTemplate_GetFunction(template, context) orelse return error.NoFunction;
    defer ffi.v8_Function_Dispose(function);
    const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const name = "takeTrace";
    const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, name.len) orelse return error.NoString;
    defer ffi.v8_String_Dispose(key);
    try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), @ptrCast(function)));

    taken = .{};
    const host = try callDirectly(context, function, global);
    const by_host = taken.reaches(host);
    taken = .{};
    const script = try callFromScript(context, isolate);
    const by_script = taken.reaches(script);

    // More than the function itself and its caller: V8 lies between them.
    try testing.expect(by_host != null and by_host.? > 3);
    // The interpreter's and the builtins' frames as well.
    try testing.expect(by_script != null and by_script.? > by_host.?);
}
