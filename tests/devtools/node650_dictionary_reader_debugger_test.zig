//! A debugger is never led into a dictionary reader (GitHub #843; v8_wrapper.cpp "DICTIONARY READERS"): it is script of the
//! engine's own, and a step into `new MouseEvent(type, init)` would enter it and lose the page. An agent whose debugger was
//! enabled reads its dictionaries member by member.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// The adapter's diagnostics counter `name`, read where the page runs: on the Browser's thread, in the page's realm.
fn counter(h: *Harness, name: []const u8) !i64 {
    const Read = struct {
        name: []const u8,
        value: i64 = -1,

        fn onItsThread(context: ?*anyopaque, browser: *Browser) void {
            engine.runInRealm(browser.getRealm() orelse return, steps, context) catch return;
        }

        fn steps(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            var buffer: [32 * 1024]u8 = undefined;
            var fixed = std.heap.FixedBufferAllocator.init(&buffer);
            const counters = engine.diagnosticCounters(fixed.allocator()) catch return;
            for (counters) |c| if (std.mem.eql(u8, c.name, self.name)) {
                self.value = c.value;
            };
        }
    };
    var read: Read = .{ .name = name };
    try h.host.call(&read, Read.onItsThread);
    return if (read.value < 0) error.CounterMissing else read.value;
}

const often = "for (let i = 0; i < 2000; i++) new MouseEvent('x', { button: 1 });";

test "#843: stepping into a constructor that has a reader stays in the page's script" {
    // Counted in Debug builds (engine.diagnosticCounters).
    if (builtin.mode != .debug) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    try h.run(often);
    try testing.expectEqual(@as(i64, 1), try counter(&h, "dictionary_readers_made"));
    _ = try h.call("Debugger.enable", "{}");
    // A page left paused would be ended under the command that waits in the pause: this lets it go on.
    errdefer _ = h.call("Debugger.disable", "{}") catch {};
    var from = h.seen.items.len;
    const run = try h.sendOn(0, "Runtime.evaluate", "{\"expression\":\"debugger;\\nnew MouseEvent('x', { button: 1 });\\nglobalThis.after = 1;\"}");
    // The script the page paused in by its own statement; where a frame is says so by its script's id (V8 fills in no `url`).
    var page_script: []const u8 = "";
    for (0..3) |line| {
        const at = try h.waitEvent("Debugger.paused", from);
        const frame = h.seen.items[at].value.object.get("params").?.object.get("callFrames").?.array.items[0].object;
        const location = frame.get("location").?.object;
        if (line == 0) page_script = location.get("scriptId").?.string;
        try testing.expectEqualStrings(page_script, location.get("scriptId").?.string);
        try testing.expectEqual(@as(i64, @intCast(line)), location.get("lineNumber").?.integer);
        from = at + 1;
        _ = try h.sendOn(0, if (line < 2) "Debugger.stepInto" else "Debugger.resume", "{}");
    }
    _ = try h.result(run);
    // Read member by member from here on: some thirty a conversion.
    const before = try counter(&h, "dictionary_member_gets");
    try h.run("for (let i = 0; i < 10; i++) new MouseEvent('x', { button: 1 });");
    try testing.expect(try counter(&h, "dictionary_member_gets") - before >= 200);
}

test "#843: an agent with a debugger makes no reader" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("Debugger.enable", "{}");
    try h.run(often);
    try testing.expectEqual(@as(i64, 0), try counter(&h, "dictionary_readers_made"));
}
