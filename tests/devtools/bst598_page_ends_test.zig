//! A page whose process ends, ends alone (GitHub #691): in whatever way, the page beside it runs on, that one's client hears of the end once and
//! goes on, the browser takes more, and the ended tab comes back when it is loaded again.
//!
//! Chrome 160.0.8195.19 on Linux (raw CDP): `Inspector.targetCrashed` on each session of the page, then `Target.targetCrashed` to whoever hears of
//! targets, "killed" with 9 and 15 for SIGKILL and SIGTERM (which a page's process here leaves to the browser), "crashed" with the signal's number for SEGV, ABRT, BUS, ILL and TRAP, and with 5 for
//! `Page.crash` and for a heap that is full. What the page was asked before stays without an answer until the tab is loaded again, and is
//! "Target crashed" then. Firefox 162.0.2 (WebDriver BiDi) says that the tab is at about:blank; Safari 27.3 ends its driver's session, and with it
//! the client's way to every other page.
//!
//! The scripts are ends that V8 makes by itself, one or two of each kind (GitHub #1945, #1612): Crane has no hand in them, and Chrome loses the page
//! by them as well. Firefox gives the arrays, and a RangeError for the others.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const ends = @import("bst598_page_ends.zig");

const Way = struct {
    how: union(enum) {
        signal: std.posix.SIG,
        command: []const u8,
        script: []const u8,
    },
    status: []const u8 = "crashed",
    /// Null: that of the signal by which V8 ends a process, which is not the same on each system.
    code: ?i64 = null,
};

/// A loop that hears of no end.
const small_arrays = "const keep = []; for (;;) keep.push(new Array(100).fill(0))";
/// The same, which keeps nothing until V8 has optimized it.
const small_arrays_later = "const keep = []; for (let i = 0; ; i++) { if (i < 3e5) keep.length = 0; keep.push(new Array(100).fill(0.5)); }";

fn endsAlone(way: Way) !void {
    if (!ends.supported) return error.SkipZigTest;
    errdefer std.debug.print("\nthe way was {any}\n", .{way.how});
    var two: ends.Two = .{};
    try two.start();
    defer two.stop();
    const page = &two.mine;
    const second = try page.attach();
    const process = try two.processOf(page.target);
    const asked = try page.send("Runtime.evaluate", "{\"expression\":\"new Promise(() => {})\",\"awaitPromise\":true}");
    const from = page.rec.log.items.len;
    switch (way.how) {
        .signal => |signal| try std.posix.kill(@intCast(process), signal),
        .command => |method| _ = try page.send(method, "{}"),
        .script => |script| try page.begin(script),
    }

    // Who has the page, and how it ended.
    const told = page.rec.at(try page.untilEnded(from));
    _ = try page.rec.awaitEvent("Inspector.targetCrashed", second, from, &.{});
    try testing.expectEqualStrings(way.status, cdp.stringAt(told, "params.status").?);
    const code = cdp.at(told, "params.errorCode").?.integer;
    if (way.code) |expected| try testing.expectEqual(expected, code) else for ([_]std.posix.SIG{ .ABRT, .ILL, .TRAP, .SEGV }) |signal| {
        if (code == @backingInt(signal)) break;
    } else return error.NoSignalOfACrash;

    // Who has not.
    try two.othersGoOn(&.{page.target});
    try two.untilGone(process);

    // What was asked waits for the tab to be loaded again.
    const later = try page.send("Runtime.evaluate", "{\"expression\":\"1\"}");
    const info = try page.rec.result(try page.rec.send("Target.getTargetInfo", try two.format("{{\"targetId\":\"{s}\"}}", .{page.target}), ""));
    try testing.expect(std.mem.endsWith(u8, cdp.stringAt(info, "targetInfo.url").?, "/plain"));
    for ([_]i64{ asked, later }) |id| try testing.expectEqual(null, page.rec.responseIndex(id));
    try page.comesBack("/plain");
    for ([_]i64{ asked, later }) |id| try testing.expectEqualStrings("Target crashed", cdp.stringAt(page.rec.at(try page.rec.awaitResponse(id)), "error.message").?);
    try testing.expect(process != try two.processOf(page.target));
    try two.othersGoOn(&.{});

    // Nor has the machine: whatever it did, it never had the 4 GB that V8 takes where nobody ends it. (The most that any process had which this one has
    // waited for: the expression below has more than 2. The thread checker has several times as much beside it.)
    if (builtin.sanitize_thread) return;
    const most: u64 = @intCast(std.posix.getrusage(std.posix.rusage.CHILDREN).maxrss);
    try testing.expectEqual(0, (if (builtin.os.tag.isDarwin()) most else most * 1024) >> 32);
}

test "a page that the system ends, ends alone" {
    // (SIGTERM is the browser's to answer: src/platform/kit/posix/page_processes.zig.)
    try endsAlone(.{ .how = .{ .signal = .KILL }, .status = "killed", .code = 9 });
}

test "a page with a fault, ends alone" {
    for ([_]std.posix.SIG{ .SEGV, .ABRT, .BUS, .ILL, .TRAP }) |signal| try endsAlone(.{ .how = .{ .signal = signal }, .code = @backingInt(signal) });
}

test "a page that its client crashes, ends alone" {
    try endsAlone(.{ .how = .{ .command = "Page.crash" }, .code = 5 });
}

test "a page whose heap is full, ends alone" {
    try endsAlone(.{ .how = .{ .script = "const keep = []; for (;;) keep.push(new Array(8192).fill(0))" }, .code = 5 });
}

test "a page whose heap is full before its script hears of it, ends alone" {
    // V8 takes the check for interrupts out of this loop: its script would go on until V8 has 4 GB, and ends the process itself (GitHub #1612).
    try endsAlone(.{ .how = .{ .script = small_arrays }, .code = 5 });
}

test "a page with an array that V8 has no room for, ends alone" {
    try endsAlone(.{ .how = .{ .script = "const list = new Array(3e7).fill(1); list[list.length + 5000] = 1" } });
    try endsAlone(.{ .how = .{ .script = "globalThis.list = [...new Uint8Array(2 ** 27 + 1)]" } });
}

test "a page with an expression that V8 cannot compile, ends alone" {
    try endsAlone(.{ .how = .{ .script = "new RegExp('[' + 'x'.repeat(2 ** 28) + ']').test('x')" } });
}

/// Two modules with a million types each, and ten types more. V8 holds two million for the whole process and gives none back. The types of a
/// module are one recursion group, and all alike in it: a group is told from another as a whole, here by its length. (With types that
/// are each unlike every other the test held 809 MB on macOS, where this one holds 306; GitHub #2301.)
const many_types =
    \\const leb = (n) => [n & 127 | 128, n >> 7 & 127 | 128, n >> 14 & 127 | 128, n >> 21];
    \\globalThis.modules = [1e6, 1e6 - 1, 10].map((count) => {
    \\  const bytes = new Uint8Array(19 + 3 * count);
    \\  bytes.set([0, 97, 115, 109, 1, 0, 0, 0, 1, ...leb(6 + 3 * count), 1, 78, ...leb(count)]);
    \\  for (let at = 19; at < bytes.length; at += 3) bytes[at] = 96;
    \\  return new WebAssembly.Module(bytes);
    \\});
;

test "a page with more types of WebAssembly than V8 has room for, ends alone" {
    try endsAlone(.{ .how = .{ .script = many_types } });
}

test "a process that went before its page began is no crash: another one takes its place" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.start();
    defer two.stop();
    // One waits ready from the next tab on.
    two.server.options.page_processes.?.keeps_one_ready = true;
    var third = try two.connect();
    defer third.close();
    try third.open("/plain");
    const waiting: give_up.Deadline = .default();
    const ready = while (true) {
        if (try two.find(.ready)) |process| break process;
        if (!waiting.on("a process that waits ready")) return error.NoneReady;
    };
    @import("platform").killPageProcess(ready);
    var fourth = try two.connect();
    defer fourth.close();
    try fourth.open("/plain");
    try testing.expect(ready != try two.processOf(fourth.target));
    try two.othersGoOn(&.{});
}

test "a page whose process cannot start has crashed, once, and comes when it is loaded again" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{ .are_copies = false };
    try two.start();
    defer two.stop();
    two.server.options.page_processes.?.path = "/usr/bin/false";
    var page = try two.connect();
    defer page.close();
    const from = page.rec.log.items.len;
    page.target = (try page.rec.result(try page.rec.send("Target.createTarget", "{\"url\":\"about:blank\"}", ""))).object.get("targetId").?.string;
    const told = page.rec.at(try page.rec.awaitEvent("Target.targetCrashed", "", from, &.{.{ .path = "params.targetId", .equals = page.target }}));
    try testing.expectEqualStrings("abnormal", cdp.stringAt(told, "params.status").?);
    try testing.expectEqual(1, cdp.at(told, "params.errorCode").?.integer);

    two.server.options.page_processes.?.path = null;
    page.session = try page.attach();
    _ = try page.call("Page.reload", "{}");
    try testing.expectEqualStrings("42", try page.evaluate("String(6 * 7)"));
    try two.othersGoOn(&.{page.target});
}

fn workerThat(comptime script: []const u8) []const u8 {
    return "globalThis.w = new Worker(URL.createObjectURL(new Blob([" ++ std.fmt.comptimePrint("{f}", .{std.json.fmt(script, .{})}) ++ "])))";
}

test "a page whose worker ends its process, ends alone" {
    // A dedicated worker is in its page's process in all three browsers.
    try endsAlone(.{ .how = .{ .script = comptime workerThat("const list = new Array(3e7).fill(1); list[list.length + 5000] = 1") } });
}

test "a page whose worker does not hear that it is over, ends alone" {
    // A worker whose heap is full is ended by itself. One that goes on has the room for one more piece, 1 GB, and no more. (V8
    // takes the check out of the loop as it optimizes that, which a busy machine may do too late: the worker hears of its end then
    // and goes alone, its lock is free, and the page makes another.)
    try endsAlone(.{ .how = .{ .script = "(function again() { " ++ comptime workerThat("navigator.locks.request('its own', () => { postMessage('has it'); " ++ small_arrays_later ++ " })") ++
        "; w.onmessage = () => navigator.locks.request('its own', again) })()" } });
}
