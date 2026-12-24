//! tools/release/smoke.zig: what the release smoke reads in the shipped
//! binary's output.

const std = @import("std");
const testing = std.testing;
const smoke = @import("release_smoke");

test "the smoke page is a one-line page whose script logs ran 42" {
    try testing.expectEqualStrings("data:text/html,<script>console.log(\"ran\", 6*7)</script>", smoke.page);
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

// The crash below a page's script (GitHub #1102). The traces are real ones of
// release cranes, each shortened to a line for what it goes through: of the
// failed check that lane rel805 made inside V8 on each target, its first
// lines replaced by those that the flag's own panic has.
const linux_x86_64 =
    \\========================================================================
    \\Crane crashed unexpectedly!
    \\========================================================================
    \\Version:    crane-nightly 2026-12-24 (74c6c1780)
    \\Cause:      panic: crane --smoke-crash=script test panic
    \\------------------------------------------------------------------------
    \\Stack trace:
    \\/w/tools/crane.zig:812:5: 0x4b47f10 in crashInConsole (crane-nightly)
    \\    @panic("crane --smoke-crash=script test panic");
    \\    ^
    \\/w/src/dom/developer_console.zig:161:16: 0x47c1a02 in report (crane-nightly)
    \\/w/src/webidl/impls/console.zig:139:23: 0x4a92b7f in call_log (crane-nightly)
    \\???:?:?: 0x4a7a13b in Builtins_CallApiCallbackGeneric (???)
    \\Unwind error at address `???:0x4a7a13b` (unwind info unavailable), remaining frames may be incorrect
    \\???:?:?: 0x4a74bd7 in Builtins_InterpreterEntryTrampoline (???)
    \\???:?:?: 0x4a747ab in Builtins_JSEntryTrampoline (???)
    \\???:?:?: 0x4a74447 in Builtins_JSEntry (???)
    \\???:?:?: 0x2b813d3 in _ZN2v88internal12_GLOBAL__N_16InvokeEPNS0_7IsolateERKNS1_12InvokeParamsE.llvm.4092508501346481849 (???)
    \\src/runtime/engines/v8/v8_wrapper.cpp:1696:52: 0x4c0a113 in v8_Script_Run_Safe (src/runtime/engines/v8/v8_wrapper.cpp)
    \\/w/src/runtime/engines/v8/protocol_scripts.zig:317:48: 0x4b0614b in evaluate (crane-nightly)
    \\/w/src/browser/Browser.zig:1389:46: 0x4b35c4b in spinEventLoopUntil (crane-nightly)
    \\/w/tools/crane.zig:845:35: 0x4b480b7 in main (crane-nightly)
    \\/z/lib/zig/std/start.zig:827:30: 0x4b4bf07 in callMain (crane-nightly)
    \\../csu/libc-start.c:360:3: 0xfc8c9f538597 in __libc_start_main_impl (../sysdeps/x86/libc-start.c)
    \\
;
const macos_arm64 =
    \\Crane crashed unexpectedly!
    \\Stack trace:
    \\/w/tools/crane.zig:812:5: 0x100edd211 in crashInConsole (crane)
    \\/w/src/webidl/impls/console.zig:139:23: 0x101b0a4c3 in call_log (crane)
    \\???:?:?: 0x104f1342b in _Builtins_CallApiCallbackGeneric (/w/bin/crane)
    \\???:?:?: 0x104f0e14f in _Builtins_InterpreterEntryTrampoline (/w/bin/crane)
    \\???:?:?: 0x104f0dd43 in _Builtins_JSEntryTrampoline (/w/bin/crane)
    \\???:?:?: 0x104f0da3b in _Builtins_JSEntry (/w/bin/crane)
    \\???:?:?: 0x103da4263 in __ZN2v88internal12_GLOBAL__N_16InvokeEPNS0_7IsolateERKNS1_12InvokeParamsE.llvm.17249799029512489714 (/w/bin/crane)
    \\src/runtime/engines/v8/v8_wrapper.cpp:1678:52: 0x104f22993 in v8_Script_Run_Safe (src/runtime/engines/v8/v8_wrapper.cpp)
    \\/w/tools/crane.zig:845:35: 0x100edd597 in main (crane)
    \\/z/lib/zig/std/start.zig:827:30: 0x100ee1373 in callMain (crane)
    \\???:?:?: 0x187040f8f in start (/usr/lib/dyld)
    \\
;
/// V8's archive for arm64 Macs without an unwind entry for its functions
/// (GitHub #51, build 2, never published), as today's crash handler writes
/// the walk that stands still.
const no_unwind_entries =
    \\Crane crashed unexpectedly!
    \\Stack trace:
    \\/w/tools/crane.zig:812:5: 0x100edd211 in crashInConsole (crane)
    \\/w/src/webidl/impls/console.zig:139:23: 0x101b0a4c3 in call_log (crane)
    \\???:?:?: 0x105631bd3 in __ZN2v88internal13JSArrayBuffer5SetupENS_4base11StrongAliasINS0_13SharedFlagTagEbEE (/w/bin/crane)
    \\(the frame above 1020 more times)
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
        .{ linux_x86_64, null },
        .{ macos_arm64, null },
        .{ no_unwind_entries, .repeats },
        // The walk stopped in the engine's own code, or in Crane's below it.
        .{ macos_arm64[0..std.mem.indexOf(u8, macos_arm64, "???:?:?: 0x104f1342b").?], .not_through_the_engine },
        .{ comptime cutOut(linux_x86_64, "/w/tools/crane.zig:845", "/z/lib"), .not_to_main },
        // `main` above the engine is another trace's: the order counts.
        .{ "Crane crashed unexpectedly!\nStack trace:\nx in crashInConsole (crane)\nx in main (crane)\nx in Builtins_JSEntry (???)\n", .not_to_main },
        // A panic of another kind, before any script ran.
        .{ comptime cutOut(macos_arm64, "/w/tools/crane.zig:812", "/w/src/webidl"), .not_from_crane },
        .{ comptime cutOut(macos_arm64, "Stack trace:", "/w/tools/crane.zig:812"), .no_trace },
        .{ "crane: --smoke-crash=script: the page's script never reached the console\n", .no_crash },
        .{ "", .no_crash },
    }) |c| {
        errdefer std.debug.print("of: {s}\n", .{c[0]});
        try testing.expectEqual(c[1], smoke.traceProblem(c[0]));
    }
    // Each says what it is, for the release's log.
    for (std.enums.values(Problem)) |p| try testing.expect(p.text().len > 20);
}

test "the crash smoke starts the program with a home of its own, and reads how it ended and its trace; one that goes on is ended (GitHub #1102)" {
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
    try environ.put("WANTED_HOME", home);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "trace", .data = linux_x86_64 });
    // A script stands in for the program; its crash log would go below its home.
    const head = try std.fmt.allocPrint(a,
        \\#!/bin/sh
        \\[ "$*" = --smoke-crash=script ] && [ "$HOME" = "$WANTED_HOME" ] && [ -d "$HOME" ] && [ -z "$XDG_STATE_HOME" ] || {{ echo "started with $* in $HOME, $XDG_STATE_HOME"; exit 9; }}
        \\
    , .{});
    for ([_]struct { body: []const u8, timeout_s: u32 = smoke.crash_timeout_s, expected: smoke.Crash }{
        .{ .body = try std.fmt.allocPrint(a, "cat '{s}/trace' >&2\nkill -ABRT $$\n", .{dir}), .expected = .{ .status = 128 + 6, .problem = null } },
        .{ .body = "echo 'crane 9.8.7 (abc123def)'\nexit 0\n", .expected = .{ .status = 0, .problem = .no_crash } },
        .{ .body = "exec sleep 600\n", .timeout_s = 0, .expected = .{ .status = null, .problem = .no_crash } },
    }, 0..) |c, i| {
        const name = try std.fmt.allocPrint(a, "crane{d}", .{i});
        try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = try std.mem.concat(a, u8, &.{ head, c.body }), .flags = .{ .permissions = .executable_file } });
        const log = try std.fmt.allocPrint(a, "{s}/{s}.log", .{ dir, name });
        errdefer std.debug.print("{s}: {s}\n", .{ name, std.Io.Dir.cwd().readFileAlloc(testing.io, log, a, .limited(1 << 20)) catch "" });
        try testing.expectEqual(c.expected, try smoke.crash(testing.allocator, testing.io, .{
            .environ = &environ,
            .binary = try std.fs.path.join(a, &.{ dir, name }),
            .home = home,
            .log_path = log,
            .timeout_s = c.timeout_s,
        }));
    }
}
