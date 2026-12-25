//! Who calls a native function that a script names: V8's C++, or the code
//! that V8 compiled. The page of `crane --smoke-crash=script` rests on the
//! difference (tools/crane.zig `smoke_crash_page`, GitHub #1102).
//!
//! A walk of the stack goes by the program's unwind table until it comes to a
//! function without an entry, and V8's compiled code has none. So it asks the
//! table for V8's C++ only where C++ made the call. The day compiled code
//! calls a script's `toJSON`, the release tool sees no fault of that table in
//! its crash any more, and the page needs another call. This test says so.
//!
//! It asks for the return address and takes no trace, so it runs in a
//! stripped test program too.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const ffi = @import("v8").ffi;

var test_agent: test_process.TestAgent = .{};

/// The code that V8 compiled for itself, its builtins, is one piece of the
/// program (V8's src/snapshot/embedded/embedded-file-writer.cc).
extern const v8_Default_embedded_blob_code_: u8;
extern const v8_Default_embedded_blob_code_size_: u32;

/// Where the last call of the native function came from.
var called_from: usize = 0;

fn noteCaller(_: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    called_from = @returnAddress();
}

/// Whether `address` is in C++: in the program, and not in the compiled piece
/// of it. V8 may run a copy of that piece, which is in no file.
fn isNative(address: usize) bool {
    const compiled = @intFromPtr(&v8_Default_embedded_blob_code_);
    if (address >= compiled and address - compiled < v8_Default_embedded_blob_code_size_) return false;
    const files = std.debug.getSelfDebugInfo() catch return false;
    _ = files.getModuleSlide(testing.io, address) catch return false;
    return true;
}

test "V8's C++ calls the toJSON of what a script writes, and compiled code what the script calls itself (GitHub #1102)" {
    const isolate = try test_agent.open(.{});
    defer test_agent.close();
    const context = test_agent.context.?;

    const template = ffi.v8_FunctionTemplate_New(isolate, noteCaller, null) orelse return error.NoTemplate;
    defer ffi.v8_FunctionTemplate_Dispose(template);
    const function = ffi.v8_FunctionTemplate_GetFunction(template, context) orelse return error.NoFunction;
    defer ffi.v8_Function_Dispose(function);
    const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const name = "noteCaller";
    const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, name.len) orelse return error.NoString;
    defer ffi.v8_String_Dispose(key);
    try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), @ptrCast(function)));

    for ([_]struct { []const u8, bool }{
        .{ "JSON.stringify({toJSON:noteCaller})", true },
        .{ "noteCaller()", false },
    }) |case| {
        const source, const native = case;
        errdefer std.debug.print("{s}: called from 0x{x}\n", .{ source, called_from });
        called_from = 0;
        const text = ffi.v8_String_NewFromUtf8(isolate, source.ptr, @intCast(source.len)) orelse return error.NoString;
        defer ffi.v8_String_Dispose(text);
        const script = ffi.v8_Script_Compile(context, text) orelse return error.NoScript;
        defer ffi.v8_Script_Dispose(script);
        const result = ffi.v8_Script_Run(context, script) orelse return error.ScriptThrew;
        ffi.v8_Value_Dispose(result);
        try testing.expect(called_from != 0);
        try testing.expectEqual(native, isNative(called_from));
    }
}
