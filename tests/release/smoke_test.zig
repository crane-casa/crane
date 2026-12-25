//! tools/release/smoke.zig: what the release smoke reads in the shipped
//! binary's output.

const std = @import("std");
const testing = std.testing;
const smoke = @import("release_smoke");

test "the smoke page logs ran 42 behind the collection that takes a removed frame's window, and is one argument with no line break" {
    const line = std.mem.indexOf(u8, smoke.page, "console.log(\"ran\",6*7)").?;
    const waits = std.mem.indexOf(u8, smoke.page, "while(!taken)").?;
    const told = std.mem.indexOf(u8, smoke.page, "told.register(f.contentWindow)").?;
    try testing.expect(told < waits and waits < line);
    try testing.expect(std.mem.startsWith(u8, smoke.page, "data:text/html,"));
    // A `#` would end the page, and a `%` begin an escape.
    try testing.expectEqual(null, std.mem.indexOfAny(u8, smoke.page, "#%\n"));
}

test "the page ran when its console line is in the output; the banner is the version line" {
    const output =
        \\crane nightly-2026-11-28 (abc123def)
        \\DevTools listening on ws://127.0.0.1:43211/devtools/browser/1
        \\MCP listening on http://127.0.0.1:43212/mcp
        \\Press Ctrl-C to stop.
        \\Navigated to data:text/html,<script>console.log("ran", 6*7)</script>
        \\[console.log] ran 42
        \\Received SIGINT, shutting down...
        \\
    ;
    try testing.expect(smoke.sawRan(output));
    try testing.expectEqualStrings("crane nightly-2026-11-28 (abc123def)", smoke.bannerOf(output));
    try testing.expect(!smoke.sawRan("crane 9.8.7 (x)\n[console.log] ran 41\n"));
    try testing.expectEqualStrings("", smoke.bannerOf("DevTools listening on ws://x\n"));
}

test "a run passes only when the page ran from the built-in snapshot and Ctrl-C ended it with status 0" {
    try testing.expect((smoke.Result{ .ran = true, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = true, .exit_status = 1, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = true, .exit_status = null, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = false, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    // GitHub #211: the program carries its snapshot, so one that started
    // without it is broken even when its page ran.
    try testing.expect(!(smoke.Result{ .ran = true, .exit_status = 0, .snapshot = false, .banner = "" }).passed());
}

test "the smoke reads a start without the snapshot from the program's own warning (GitHub #211)" {
    // What the process says when it starts without a snapshot (browser
    // process.zig), and what a program from before #211 said with no
    // snapshot file beside it.
    const without =
        \\crane-nightly 2026-12-08 (abc123def)
        \\warning(process): starting without a snapshot: built for ios on a macos machine, which runs no snapshot generator for it (each page's realm is built from scratch: a slower start)
        \\[console.log] ran 42
        \\
    ;
    try testing.expect(smoke.startedWithoutSnapshot(without));
    try testing.expect(smoke.startedWithoutSnapshot("warning(crane): no snapshot file beside this executable; starting without a snapshot (each page's realm is built from scratch: a slower start)\n"));
    const with =
        \\crane-nightly 2026-12-08 (abc123def)
        \\DevTools listening on ws://127.0.0.1:43211/devtools/browser/1
        \\[console.log] ran 42
        \\
    ;
    try testing.expect(!smoke.startedWithoutSnapshot(with));
}

test "a nightly's banner is its own name's version line: crane-nightly <date> (<sha>)" {
    const output =
        \\crane-nightly 2026-12-03 (abc123def)
        \\DevTools listening on ws://127.0.0.1:43211/devtools/browser/1
        \\[console.log] ran 42
        \\
    ;
    try testing.expectEqualStrings("crane-nightly 2026-12-03 (abc123def)", smoke.bannerOf(output));
    try testing.expectEqualStrings("", smoke.bannerOf("crane-nightly: the browser could not start: x (y)\n"));
}

// The crash below a page's script (GitHub #1102). The traces are those of
// real programs of the release tool's targets, each shortened to some lines
// of what it goes through (2026-12-24, 8286292e6).
/// Under qemu-aarch64, stripped, its `.debug` file beside it: V8's functions
/// have no debug information, and so no name here.
const linux_arm64 =
    \\========================================================================
    \\Crane crashed unexpectedly!
    \\========================================================================
    \\Version:    crane-nightly 2026-12-24 (8286292e61ceaba4b2f056a41d92050fff8e760a)
    \\Build:      ReleaseSafe (linux-aarch64, Zig 0.17.1-dev+77c319a0f0)
    \\Command:    crane-nightly --smoke-crash=script
    \\Cause:      panic: crane --smoke-crash=script test panic
    \\------------------------------------------------------------------------
    \\Stack trace:
    \\/w/tools/crane.zig:821:5: 0x6d5b4a7 in crashInConsole (crane-nightly)
    \\    @panic("crane --smoke-crash=script test panic");
    \\    ^
    \\/w/src/dom/developer_console.zig:161:16: 0x4f37cb3 in report (crane-nightly)
    \\/w/src/webidl/impls/console.zig:139:23: 0x60268e3 in call_log (crane-nightly)
    \\???:?:?: 0x4cc627b in ??? (???)
    \\???:?:?: 0x4cc4bd7 in ??? (???)
    \\???:?:?: 0x4cc47ab in ??? (???)
    \\???:?:?: 0x4cc4447 in ??? (???)
    \\???:?:?: 0x2dc13d3 in ??? (???)
    \\src/runtime/engines/v8/v8_wrapper.cpp:1697:52: 0x39a3d53 in v8_Script_Run_Safe (src/runtime/engines/v8/v8_wrapper.cpp)
    \\/w/src/runtime/engines/v8/protocol_scripts.zig:317:48: 0x5229ab3 in evaluate (crane-nightly)
    \\/w/src/html/script_execution.zig:1462:27: 0x52294b7 in runClassicScript (crane-nightly)
    \\/w/src/html/script_execution.zig:1393:29: 0x522508f in executeScriptElement (crane-nightly)
    \\/w/src/browser/Browser.zig:1398:46: 0x4d7c7df in spinEventLoopUntil (crane-nightly)
    \\/w/tools/crane.zig:956:34: 0x4d98caf in main (crane-nightly)
    \\/z/lib/zig/std/start.zig:827:30: 0x4d9cb1b in callMain (crane-nightly)
    \\???:?:?: 0x790989252f1b in ??? (/lib/libc.so.6)
    \\
;
const macos_arm64 =
    \\Crane crashed unexpectedly!
    \\Stack trace:
    \\/w/tools/crane.zig:821:5: 0x10613c893 in crashInConsole (crane-nightly)
    \\/w/src/webidl/impls/console.zig:139:23: 0x105d1e69b in call_log (crane-nightly)
    \\???:?:?: 0x108c076eb in _Builtins_CallApiCallbackGeneric (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x108c0614f in _Builtins_InterpreterEntryTrampoline (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x108c05d43 in _Builtins_JSEntryTrampoline (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x108c05a3b in _Builtins_JSEntry (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x107a9dbe3 in __ZN2v88internal12_GLOBAL__N_16InvokeEPNS0_7IsolateERKNS1_12InvokeParamsE.llvm.1791973206908092154 (/w/zig-out/bin/crane-nightly)
    \\src/runtime/engines/v8/v8_wrapper.cpp:1697:52: 0x108c1a993 in v8_Script_Run_Safe (src/runtime/engines/v8/v8_wrapper.cpp)
    \\/w/src/runtime/engines/v8/protocol_scripts.zig:317:48: 0x104f1f7ff in evaluate (crane-nightly)
    \\/w/src/html/script_execution.zig:1462:27: 0x104f1f213 in runClassicScript (crane-nightly)
    \\/w/src/browser/Browser.zig:1398:46: 0x104a7ad2b in spinEventLoopUntil (crane-nightly)
    \\/w/tools/crane.zig:956:34: 0x104a8d0b7 in main (crane-nightly)
    \\/z/lib/zig/std/start.zig:827:30: 0x104a90e33 in callMain (crane-nightly)
    \\???:?:?: 0x187040f8f in start (/usr/lib/dyld)
    \\
;
/// The same program with V8's archive for arm64 Macs in which its functions
/// have no unwind entry (GitHub #51, build 2, never published): the walk
/// takes them all for zlib's adler32, and stands still in the first.
const no_unwind_entries =
    \\Crane crashed unexpectedly!
    \\Stack trace:
    \\/w/tools/crane.zig:821:5: 0x101bd4893 in crashInConsole (crane-nightly)
    \\/w/src/webidl/impls/console.zig:139:23: 0x1017b669b in call_log (crane-nightly)
    \\???:?:?: 0x103439d17 in __ZN2v88internal8Builtins17InvokeApiFunctionEPNS0_7IsolateEbNS0_12DirectHandleINS0_20FunctionTemplateInfoEEENS4_INS0_6ObjectEEENS_4base6VectorIKS8_EENS4_INS0_10HeapObjectEEE (/w/bin/crane-nightly)
    \\(the frame above 1018 more times)
    \\(the walk ended here, after 1024 frames: there may be more)
    \\
;

fn cutOut(comptime trace: []const u8, comptime from: []const u8, comptime to: []const u8) []const u8 {
    comptime {
        const at = std.mem.indexOf(u8, trace, from).?;
        const end = std.mem.indexOfPos(u8, trace, at, to).?;
        return trace[0..at] ++ trace[end..];
    }
}

test "a trace from below a page's script is whole when it goes through the engine and out again, down to main; else the first thing that it lacks is named (GitHub #1102)" {
    @setEvalBranchQuota(200_000);
    const Problem = smoke.TraceProblem;
    for ([_]struct { []const u8, ?Problem }{
        .{ linux_arm64, null },
        .{ macos_arm64, null },
        .{ no_unwind_entries, .repeats },
        // The walk stopped in the engine's own code, or in Crane's below it.
        .{ macos_arm64[0..std.mem.indexOf(u8, macos_arm64, "???:?:?: 0x108c076eb").?], .not_through_the_engine },
        .{ linux_arm64[0..std.mem.indexOf(u8, linux_arm64, "???:?:?: 0x2dc13d3").?], .not_through_the_engine },
        .{ comptime cutOut(linux_arm64, "/w/tools/crane.zig:956", "/z/lib"), .not_to_main },
        // `main` above the engine is another trace's: the order counts.
        .{ "Crane crashed unexpectedly!\nStack trace:\nx in crashInConsole (crane)\nx in main (crane)\n/w/src/html/script_execution.zig:1:1: 0x1 in run (crane)\n", .not_to_main },
        // A panic of another kind, before any script ran.
        .{ comptime cutOut(macos_arm64, "/w/tools/crane.zig:821", "/w/src/webidl"), .not_from_crane },
        .{ comptime cutOut(macos_arm64, "Stack trace:", "/w/tools/crane.zig:821"), .no_trace },
        .{ "crane: --smoke-crash=script: the page's script never reached the console\n", .no_crash },
        .{ "", .no_crash },
    }) |c| {
        errdefer std.debug.print("of: {s}\n", .{c[0]});
        try testing.expectEqual(c[1], smoke.traceProblem(c[0]));
    }
    // Each says what it is, for the release's log.
    for (std.enums.values(Problem)) |p| try testing.expect(p.text().len > 20);
}

test "the crash smoke starts the program with a home of its own and no report of its crash, and reads how it ended and its trace; one that goes on is ended (GitHub #1102)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    const home = try std.fs.path.join(a, &.{ dir, "home" });
    var environ: std.process.Environ.Map = .init(a);
    try environ.put("PATH", "/usr/bin:/bin");
    try environ.put("HOME", "/home/of/the/host");
    try environ.put("XDG_STATE_HOME", "/home/of/the/host/state");
    try environ.put("CRANE_CRASH_REPORTS", "1");
    try environ.put("WANTED_HOME", home);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "trace", .data = linux_arm64 });
    // A script stands in for the program; its crash log would go below its home.
    const head = try std.fmt.allocPrint(a,
        \\#!/bin/sh
        \\[ "$*" = --smoke-crash=script ] && [ "$HOME" = "$WANTED_HOME" ] && [ -d "$HOME" ] && [ -z "$XDG_STATE_HOME" ] && [ "$CRANE_CRASH_REPORTS" = 0 ] || {{ echo "started with $* in $HOME, $XDG_STATE_HOME, $CRANE_CRASH_REPORTS"; exit 9; }}
        \\
    , .{});
    for ([_]struct { body: []const u8, timeout_s: u32 = smoke.crash_timeout_s, expected: smoke.ScriptCrash }{
        .{ .body = try std.fmt.allocPrint(a, "cat '{s}/trace' >&2\nkill -ABRT $$\n", .{dir}), .expected = .{ .status = 128 + 6, .problem = null } },
        .{ .body = "echo 'crane 9.8.7 (abc123def)'\nexit 0\n", .expected = .{ .status = 0, .problem = .no_crash } },
        .{ .body = "exec sleep 600\n", .timeout_s = 0, .expected = .{ .status = null, .problem = .no_crash } },
    }, 0..) |c, i| {
        const name = try std.fmt.allocPrint(a, "crane{d}", .{i});
        try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = try std.mem.concat(a, u8, &.{ head, c.body }), .flags = .{ .permissions = .executable_file } });
        const log = try std.fmt.allocPrint(a, "{s}/{s}.log", .{ dir, name });
        errdefer std.debug.print("{s}: {s}\n", .{ name, std.Io.Dir.cwd().readFileAlloc(testing.io, log, a, .limited(1 << 20)) catch "" });
        try testing.expectEqual(c.expected, try smoke.crashInScript(testing.allocator, testing.io, .{
            .environ = &environ,
            .binary = try std.fs.path.join(a, &.{ dir, name }),
            .home = home,
            .log_path = log,
            .timeout_s = c.timeout_s,
        }));
    }
}
