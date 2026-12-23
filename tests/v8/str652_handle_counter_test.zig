//! GitHub #802: V8 counts each isolate's global handles in a place of that isolate's own. Without one every isolate of the process counts in one
//! variable, and browsers on threads of their own wait for each other at every handle.

const std = @import("std");
const testing = std.testing;
const ffi = @import("v8").ffi;
const test_process = @import("test_process.zig");

/// `n` handles made in `isolate`: how far they move its counter and `other`'s, and that their end takes them back.
fn expectCounted(isolate: *ffi.Isolate, other: *ffi.Isolate, comptime n: comptime_int) !void {
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    const before = ffi.v8_Debug_GlobalHandleCounter(isolate);
    const other_before = ffi.v8_Debug_GlobalHandleCounter(other);
    var handles: [n]*ffi.Number = undefined;
    for (&handles, 0..) |*handle, i| handle.* = ffi.v8_Number_New(isolate, @floatFromInt(i));
    try testing.expectEqual(before + n, ffi.v8_Debug_GlobalHandleCounter(isolate));
    try testing.expectEqual(other_before, ffi.v8_Debug_GlobalHandleCounter(other));
    for (handles) |handle| ffi.v8_Global_Dispose(@ptrCast(handle));
    try testing.expectEqual(before, ffi.v8_Debug_GlobalHandleCounter(isolate));
}

test "V8 counts the global handles of each isolate apart" {
    test_process.start();
    const first = ffi.v8_Isolate_New() orelse return error.NoIsolate;
    defer ffi.v8_Isolate_Dispose(first);
    const second = ffi.v8_Isolate_New() orelse return error.NoIsolate;
    defer ffi.v8_Isolate_Dispose(second);
    try expectCounted(first, second, 100);
    try expectCounted(second, first, 50);
}
