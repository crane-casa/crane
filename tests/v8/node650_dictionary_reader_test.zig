//! What is read of a plain options object (GitHub #843; v8_wrapper.cpp "WHAT AN OPTIONS OBJECT GIVES") has the handles that
//! one member's read after another has, and lets them go as they do: tests/html/node650_dictionary_reader_test.zig pins what script sees.
const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const rounds_lib = @import("handle_rounds.zig");

/// Conversions enough for the shapes of the three types' objects, which give what the types keep a handle of.
const often =
    \\globalThis.nothing = () => {};
    \\for (let i = 0; i < 3; i++) {
    \\  new ReadableStream({ start: nothing });
    \\  new WritableStream({ write: nothing });
    \\  new TransformStream({ transform: nothing });
    \\}
    \\'ok'
;

test "#843: a conversion leaves no handle of what was read of its object: one that ends well, one that fails, one at the stack's end" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://node650.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, often, "ok");
    const isolate: *ffi.Isolate = ffi.v8_Isolate_GetCurrent().?;
    try testing.expect(ffi.v8_Debug_DictionaryShapesLearned(isolate) >= 3);
    const threw = "const threw = (make) => { try { make(); return false; } catch { return true; } }; let n = 0; for (let i = 0; i < 10; i++) n += ";
    const scripts = [_][]const u8{
        "(() => { for (let i = 0; i < 10; i++) { new ReadableStream({ cancel() {}, pull() {}, start() {} }); new WritableStream({ abort() {}, close() {}, start() {}, write() {} }); } return 'ok'; })()",
        // A value that is refused, after two that have handles.
        "(() => { " ++ threw ++ "threw(() => new ReadableStream({ cancel() {}, pull() {}, start: 5 })); return n === 10 ? 'ok' : n; })()",
        // An accessor in their midst, whose script throws.
        "(() => { " ++ threw ++ "threw(() => new WritableStream({ abort() {}, close() {}, get start() { throw 1; }, write() {} })); return n === 10 ? 'ok' : n; })()",
        // A conversion here, after them, that fails.
        "(() => { " ++ threw ++ "threw(() => new ReadableStream({ cancel() {}, pull() {}, start() {}, type: 'other' })); return n === 10 ? 'ok' : n; })()",
        \\(() => {
        \\  // Of the frames that unwind, one in fifty makes one, until three were made: the nearest to the stack's end fail in
        \\  // a different place each, and how much stack a conversion takes is the build's.
        \\  // The first time, look() itself is compiled there and throws before it converts anything; the rounds that are counted
        \\  // come after that one, and V8 keeps the functions of a script it has seen (tests/html calls its look() once before).
        \\  let deepest = 0, made = 0;
        \\  const look = () => { try { new WritableStream({ abort: nothing, close: nothing, start: nothing, write: nothing }); made++; } catch {} };
        \\  const down = (depth) => { deepest = depth; try { down(depth + 1); } catch {} if (made < 3 && (deepest - depth) % 50 === 0) look(); };
        \\  down(0);
        \\  return made > 0 ? 'ok' : 'none';
        \\})()
    };
    for (scripts) |script| {
        try rounds_lib.expectEval(page.realm, script, "ok");
        const left = try rounds_lib.handleBytesPerRound(page.agent, page.realm, script, 8);
        testing.expectEqual(@as(i64, 0), left) catch |err| {
            std.debug.print("{s}\n", .{script});
            return err;
        };
    }
}
