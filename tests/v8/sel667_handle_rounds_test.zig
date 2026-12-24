//! What a script keeps is counted by the handles that are left once all that nobody holds was collected (handle_rounds.zig).
//! Nobody holds an object because a word of the machine's stack reads like its address (GitHub #1056).
//!
//! V8 takes each word of the stack that reads like the address of an object of the C++ heap for a reference to it, when a
//! collection runs under a task's native code: there a caller may have one. A word that a call left behind in a frame above does
//! the same, and a test that counts handles failed for one object that nobody held.

const std = @import("std");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");
const ffi = @import("v8").ffi;

/// Where the address of an object is written, once: in the test's own frame. (`note` is a function of the engine's, which hands it
/// no data of the test's.)
var word: ?*volatile usize = null;
/// How many calls of `note` come before the one whose object it is.
var calls_before: usize = 0;

/// `note(object)`: the address that a word of a frame would have to read like to keep `object`, which this gives back to nobody.
fn note(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    if (calls_before != 0) {
        calls_before -= 1;
        return;
    }
    const at = word orelse return;
    word = null;
    const object = info.get(0);
    defer ffi.v8_Value_Dispose(object);
    const watch = ffi.v8_test_PlatformAnchorWatch_New(info.getIsolate(), @ptrCast(object)) orelse return;
    defer ffi.v8_test_PlatformAnchorWatch_Delete(watch);
    at.* = ffi.v8_test_PlatformAnchorWatch_Address(watch);
}

test "GH1056: an object that nobody holds is not counted because a word of the stack reads like its address" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://rounds.test");
    defer page.end();
    try collect_now.installFunction(&page, "note", note);

    var in_frame: usize = 0;
    std.mem.doNotOptimizeAway(&in_frame);
    word = &in_frame;
    defer word = null;
    // The script runs once before what stands is read, and once in the round that is counted: the second object is dropped then.
    calls_before = 1;
    const left = try rounds_lib.handleBytesLeftBy(page.agent, page.realm, "note(new URLSearchParams('a=b')); 'ok'", 1);
    std.mem.doNotOptimizeAway(&in_frame);
    // The address was there while all was collected.
    try testing.expect(@as(*volatile usize, &in_frame).* != 0);
    try testing.expectEqual(@as(i64, 0), left);
}
