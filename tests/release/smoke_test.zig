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
    try testing.expect((smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 1, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = null, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = false, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    // GitHub #1394: every page ran, and no client could evaluate anything.
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = false, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = false, .pictured = true, .printed = true, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    // GitHub #2553: a browser that draws nothing, or prints nothing, is no release.
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = false, .printed = true, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = false, .exit_status = 0, .snapshot = true, .banner = "" }).passed());
    // GitHub #211: the program carries its snapshot, so one that started
    // without it is broken even when its page ran.
    try testing.expect(!(smoke.Result{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 0, .snapshot = false, .banner = "" }).passed());
}

test "the smoke asks for an evaluation over MCP, a line for each message, and reads the answer to it alone (GitHub #1394)" {
    for (smoke.mcp_messages) |line| {
        try testing.expectEqual(null, std.mem.indexOfScalar(u8, line, '\n'));
        const message = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
        defer message.deinit();
        try testing.expectEqualStrings("2.0", message.value.object.get("jsonrpc").?.string);
    }
    // What the program prints: its own words among them, and the answers.
    const before =
        \\warning(process): said on stderr {"id":3}
        \\{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}
        \\{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"## Pages\n1: about:blank\n2: data:text/html,<p>6<p>7 [selected]"}]}}
        \\
    ;
    try testing.expectEqual(null, smoke.mcpAnswer(before));
    const right = "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"Script ran on page and returned:\\n```json\\n42\\n```\"}]}}";
    try testing.expectEqualStrings(right, smoke.mcpAnswer(before ++ right ++ "\n").?);
    try testing.expect(smoke.mcpAnsweredRight(right));
    // The nightly for macOS of December 25, 2026.
    try testing.expect(!smoke.mcpAnsweredRight("{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"Error: Protocol error (Runtime.callFunctionOn): Invalid parameters\"}],\"isError\":true}}"));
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

test "a program that ships must die of a failed check in a hot function, and say so (GitHub #790)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const dir = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    for ([_]struct { script: []const u8, passes: bool }{
        .{ .script = "[ \"$1 $CRANE_CRASH_REPORTS\" = \"--smoke-crash=hot-check 0\" ] || exit 0; echo 'Cause:      panic: index out of bounds: index 9, len 4'; kill -ABRT $$", .passes = true },
        // The check is gone, and what it guarded runs on.
        .{ .script = "exit 0", .passes = false },
        // It died of what came after the check.
        .{ .script = "echo 'Cause:      signal 11'; kill -SEGV $$", .passes = false },
        // It said it, and went on.
        .{ .script = "echo 'Cause:      panic: index out of bounds: index 9, len 4'", .passes = false },
    }, 0..) |case, i| {
        const name = try std.fmt.allocPrint(testing.allocator, "crane-{d}", .{i});
        defer testing.allocator.free(name);
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = case.script });
        const program = try std.fs.path.join(testing.allocator, &.{ dir, name });
        defer testing.allocator.free(program);
        const log = try std.fs.path.join(testing.allocator, &.{ dir, "log" });
        defer testing.allocator.free(log);
        const crash = try smoke.runHotCheck(testing.allocator, io, &.{"/bin/sh"}, program, log);
        try testing.expectEqual(case.passes, crash.passed());
    }
}

/// A PNG of 200 by 100: red on its left half, white on the other, each row with another filter.
const right_picture = "iVBORw0KGgoAAAANSUhEUgAAAMgAAABkCAYAAADDhn8LAAAAt0lEQVR42u3XvQ1AABSFUX+9RilqG1hIqbGB8WygNgkxAPVNnC+5C7xXnWIfxstypqzK5ymFYprOwxGCqpxAeq+e225zhpz6dXGEoBonkD4CY0gXpEO6IF2CdEgXpEuQbpAO6YJ0SJcgXZAO6ZIgHdIF6ZAuSJcgHdIF6RKkG6RDuiAd0iVIF6RDuiRIh3RBOqQL0iVIh3RBugTpBumQLkiHdAnSBemCdAnSIV2QDumCdAnSBemQLkG6QTo75LJYAAAAt0lEQVSkC9IhXYJ0QbogXYJ0SBekQ7ogXYJ0QTqkS5BukA7pgnRIlwTpkC5IlyAd0gXpkC5IlyBdkA7pEqQbpEO6IB3SJUE6pAvSJUiHdEE6pAvSJUgXpEO6BOkG6ZAuSBekS5AO6YJ0CdIhXZAO6YJ0CdIF6ZAuQbpBOqQL0gXpEqRDuiBdgnRIF6QL0iFdgnRBOqRLkG6QDumQDumCdAnSIV2QLkE6pAvSBemQLkG6IB3Spf91AyFjoYoRuXz1AAAAAElFTkSuQmCC";
/// The same in blue, and one that is a row less high.
const wrong_colour = "iVBORw0KGgoAAAANSUhEUgAAAMgAAABkCAYAAADDhn8LAAAAdUlEQVR42u3TMQ0AIAwAQYbqYK4D/G84YEYJVUHS4U7CJx859xu0ce4SoZGQAAwCBgGDgEHAIGAQMAgYBAwCGAQMAgYBg4BBwCBgEDAIGAQMAhgEDAIGAYOAQcAgYBAwCBgEMAgYBAwCBgGDgEHAIGAQMAgYBDAIGARO97FUAAAAdklEQVQMAgYBg4BBwCBgEDAIYBAwCBgEDAIGAYOAQcAgYBAwCGAQMAgYBAwCBgGDgEHAIGAQwCBgEDAIGAQMAgYBg4BBwCBgEMAgYBAwCBgEDAIGAYOAQcAgYBAJwCBgEDAIGAQMAgYBg4BBwCCAQcAgYBD4qQARQgWN6upoTgAAAABJRU5ErkJggg==";
const wrong_size = "iVBORw0KGgoAAAANSUhEUgAAAMgAAABjCAIAAABR4djkAAAAl0lEQVR42u3SMREAIAwAMWqEGQf43+qgc51goQNjXsJfIvdZmnW7TBgWYIEFFlhggQWWC2CBBRZYYIElsMACCyywwBJYYIEFFlhgCSywwAILLLAEFlhggQUWWAILLLDAAgssgQUWWGCBBZbAAgsssMACS2CBBRZYYIElsMACCyywwBJYYIEFFlhgCSywwAILLLAEFlhggQUWWAIL4xwlXQAAAJhJREFULLDAAgsssEwACyywwAILLIEFFlhggQWWwAILLLDAAktggQUWWGCBJbDAAgsssMASWGCBBRZYYAkssMACCyywBBZYYIEFFlgCCyywwAILLIEFFlhggQWWwAILLLDAAktggQUWWGCBJbDAAgsssMASWGCBBRZYYIEFFlhggQUWWGAJLLDAAgsssAQWWGCBBRZYAutbDxXbKEpL5n3GAAAAAElFTkSuQmCC";

fn bytesOf(comptime base64: []const u8) [std.base64.standard.Decoder.calcSizeForSlice(base64) catch unreachable]u8 {
    @setEvalBranchQuota(100_000);
    var out: [std.base64.standard.Decoder.calcSizeForSlice(base64) catch unreachable]u8 = undefined;
    std.base64.standard.Decoder.decode(&out, base64) catch unreachable;
    return out;
}

test "the colour of a place is read out of a picture, whatever filter its row has" {
    inline for ([_]struct { base64: []const u8, channels: usize }{
        .{ .base64 = "iVBORw0KGgoAAAANSUhEUgAAAAcAAAAKCAIAAAD3rtNaAAAAT0lEQVR42mNgYGBQZWXw4mLI52eYIsKwU5LhnhwDI3c0UJQdDTEBRbmj2bmj+bijRbmjZbijlbmjtZjFtjFIbOCT2CAksUFUYoOkxAYZiQ0KLCC1UNxPnAAAAE9JREFUrOzcrHzcrKLcrDIQxGB+nCHmjHLjRbdl1zJP3+758GC96NNLjE5KQNu00BAO24xmMUgYKEgYKEsYqEsYaM0w0JMwMMS0TZmbVQsAvYAm/vgB7sIAAAAASUVORK5CYII=", .channels = 3 },
        .{ .base64 = "iVBORw0KGgoAAAANSUhEUgAAAAcAAAAKCAYAAAB4zEQNAAAAW0lEQVR42mNgYGD4r8rK8M+Li+FvPj/DnykiDL93SjL8uifH8JORO5rhnyor+39smAko+Z87mh2I+YBYFIhlgFgZiLX+M4ttY6iT2MD3X2KDEBCLArEkEMsAscJ/FrBO2+3yLwAAAFxJREFUoBHcrECdrECdrDJwzGB+nOFXzBnln40X3X4su5b5/fTtnm8fHqz/Kvr00hdGJyWGn6qsWv+xYfwOMprFUC1hoPBfwkAZiNWBWOv/DAM9IG2Iy0FAnUBjAYU9a1+H3eWbAAAAAElFTkSuQmCC", .channels = 4 },
    }) |case| {
        const file = bytesOf(case.base64);
        for (0..10) |y| for (0..7) |x| {
            const found = try smoke.colourAt(testing.allocator, &file, x, y);
            try testing.expectEqual([2]u32{ 7, 10 }, found.size);
            try testing.expectEqual([3]u8{ @truncate(x * 37 + y * 11), @truncate(x * 5 + y * 91), @truncate(x * y * 7) }, found.colour);
        };
        try testing.expectError(error.NoSuchPlace, smoke.colourAt(testing.allocator, &file, 7, 0));
        // Cut off anywhere it is no picture, and no crash.
        for (0..file.len) |n| try testing.expect(std.meta.isError(smoke.colourAt(testing.allocator, file[0..n], 3, 9)));
    }
}

test "the sheets of a PDF are counted, and it has to have its letters" {
    const two = "%PDF-1.7\n1 0 obj\n<< /Type /Pages /Count 2 >>\nendobj\n2 0 obj\n<< /Type /Page /Parent 1 0 R >>\nendobj\n3 0 obj\n<</Type/Page>>\nendobj\n4 0 obj\n<< /FontFile2 5 0 R >>\nendobj\n%%EOF\n";
    try testing.expectEqual(2, smoke.sheetsOf(two));
    try testing.expect(smoke.isRightPrint(two));
    try testing.expect(!smoke.isRightPrint(two[0 .. two.len - 6]));
    try testing.expect(!smoke.isRightPrint(two[1..]));
    for ([_][2][]const u8{ .{ "/FontFile2", "/Nothing" }, .{ "<</Type/Page>>", "<</Type/Pages>>" } }) |change| {
        const other = try std.mem.replaceOwned(u8, testing.allocator, two, change[0], change[1]);
        defer testing.allocator.free(other);
        try testing.expect(!smoke.isRightPrint(other));
    }
}

test "the release has to take a picture of a page and to print one on two sheets (GitHub #2553)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const dir = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    for ([_]struct { []const u8, []const u8 }{ .{ "right.png", &bytesOf(right_picture) }, .{ "colour.png", &bytesOf(wrong_colour) }, .{ "size.png", &bytesOf(wrong_size) }, .{ "two.pdf", "%PDF-1.7\n<< /Type /Page >>\n<< /Type /Page >>\n/FontFile3\n%%EOF\n" }, .{ "one.pdf", "%PDF-1.7\n<< /Type /Page >>\n/FontFile3\n%%EOF\n" } }) |file| try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });
    // What stands for the program: it copies a file to where it is told to write one.
    for ([_]struct { picture: []const u8, pdf: []const u8, status: u8 = 0, pictured: bool, printed: bool }{
        .{ .picture = "right.png", .pdf = "two.pdf", .pictured = true, .printed = true },
        .{ .picture = "colour.png", .pdf = "one.pdf", .pictured = false, .printed = false },
        .{ .picture = "size.png", .pdf = "nothing.pdf", .pictured = false, .printed = false },
        .{ .picture = "two.pdf", .pdf = "right.png", .pictured = false, .printed = false },
        // It wrote them, and ended as one that failed.
        .{ .picture = "right.png", .pdf = "two.pdf", .status = 3, .pictured = false, .printed = false },
    }, 0..) |case, i| {
        const name = try std.fmt.allocPrint(testing.allocator, "crane-{d}", .{i});
        defer testing.allocator.free(name);
        const script = try std.fmt.allocPrint(testing.allocator, "case \"$1\" in --screenshot=*) cp \"${{0%/*}}/{s}\" \"${{1#--screenshot=}}\";; --print-to-pdf=*) cp \"${{0%/*}}/{s}\" \"${{1#--print-to-pdf=}}\";; *) exit 9;; esac; exit {d}", .{ case.picture, case.pdf, case.status });
        defer testing.allocator.free(script);
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = script });
        const program = try std.fs.path.join(testing.allocator, &.{ dir, name });
        defer testing.allocator.free(program);
        const log = try std.fs.path.join(testing.allocator, &.{ dir, "log" });
        defer testing.allocator.free(log);
        const drawn = try smoke.runDrawn(testing.allocator, io, &.{"/bin/sh"}, program, log);
        try testing.expectEqual(case.pictured, drawn.pictured);
        try testing.expectEqual(case.printed, drawn.printed);
        // Nothing of it stays.
        try testing.expectError(error.FileNotFound, tmp.dir.access(io, "log.png", .{}));
        try testing.expectError(error.FileNotFound, tmp.dir.access(io, "log.pdf", .{}));
    }
}

test "a program that is built with one process for every page must refuse the switch for the others, and say why (GitHub #2149)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const dir = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    for ([_]struct { script: []const u8, passes: bool }{
        .{ .script = "[ \"$1\" = --process-per-tab ] || exit 0; echo 'crane: " ++ smoke.refusal_of_processes ++ "' >&2; exit 2", .passes = true },
        // It starts processes all the same, or has another reason, or says it and starts.
        .{ .script = "echo 'DevTools listening on ws://127.0.0.1:1/devtools/browser/1'", .passes = false },
        .{ .script = "echo 'crane: --process-per-tab: unknown option' >&2; exit 2", .passes = false },
        .{ .script = "echo 'crane: " ++ smoke.refusal_of_processes ++ "' >&2", .passes = false },
    }, 0..) |case, i| {
        const name = try std.fmt.allocPrint(testing.allocator, "crane-{d}", .{i});
        defer testing.allocator.free(name);
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = case.script });
        const program = try std.fs.path.join(testing.allocator, &.{ dir, name });
        defer testing.allocator.free(program);
        const log = try std.fs.path.join(testing.allocator, &.{ dir, "log" });
        defer testing.allocator.free(log);
        const one = try smoke.runOneProcess(testing.allocator, io, &.{"/bin/sh"}, program, log);
        try testing.expectEqual(case.passes, one.passed());
    }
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
/// Under qemu-aarch64, stripped, its `.debug` file beside it. V8's functions
/// have no debug information, and had no name there before GitHub #1103.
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
    \\/w/tools/crane.zig:821:5: 0x10395c893 in crashInConsole (crane-nightly)
    \\/w/src/webidl/impls/console.zig:139:23: 0x10353e69b in call_log (crane-nightly)
    \\???:?:?: 0x1051c1d17 in __ZN2v88internal8Builtins17InvokeApiFunctionEPNS0_7IsolateEbNS0_12DirectHandleINS0_20FunctionTemplateInfoEEENS4_INS0_6ObjectEEENS_4base6VectorIKS8_EENS4_INS0_10HeapObjectEEE (/w/bin/crane-nightly)
    \\???:?:?: 0x1051eab1f in __ZN2v88internal21Builtin_JsonStringifyEiPmPNS0_7IsolateE (/w/bin/crane-nightly)
    \\???:?:?: 0x10642b42b in _Builtins_CEntry_Return1_ArgvOnStack_BuiltinExit (/w/bin/crane-nightly)
    \\???:?:?: 0x10642614f in _Builtins_InterpreterEntryTrampoline (/w/bin/crane-nightly)
    \\???:?:?: 0x106425a3b in _Builtins_JSEntry (/w/bin/crane-nightly)
    \\???:?:?: 0x1052bdbe3 in __ZN2v88internal12_GLOBAL__N_16InvokeEPNS0_7IsolateERKNS1_12InvokeParamsE.llvm.1791973206908092154 (/w/bin/crane-nightly)
    \\src/runtime/engines/v8/v8_wrapper.cpp:1697:52: 0x10643a993 in v8_Script_Run_Safe (src/runtime/engines/v8/v8_wrapper.cpp)
    \\/w/src/runtime/engines/v8/protocol_scripts.zig:317:48: 0x10273f7ff in evaluate (crane-nightly)
    \\/w/src/html/script_execution.zig:1462:27: 0x10273f213 in runClassicScript (crane-nightly)
    \\/w/src/browser/Browser.zig:1398:46: 0x1022920a3 in spinEventLoopUntil (crane-nightly)
    \\/w/tools/crane.zig:956:34: 0x1022ae4bf in main (crane-nightly)
    \\/z/lib/zig/std/start.zig:827:30: 0x1022b234b in callMain (crane-nightly)
    \\???:?:?: 0x1953b0f8f in start (/usr/lib/dyld)
    \\
;
/// Since the programs are optimized by a counted profile (GitHub #790), under
/// Rosetta: `main` has no line of its own. All that it calls on the way here is
/// inlined into it, and a trace names the innermost function of a frame alone,
/// here the Browser's. What calls `main` is there, in Zig's start.zig.
const macos_x86_64 =
    \\Crane crashed unexpectedly!
    \\Stack trace:
    \\/w/tools/crane.zig:842:5: 0x105854c7b in crashInConsole (crane-nightly)
    \\/w/src/webidl/impls/console.zig:139:23: 0x103b96d9f in call_log (crane-nightly)
    \\???:?:?: 0x106ecc815 in __ZN2v88internal8Builtins17InvokeApiFunctionEPNS0_7IsolateEbNS0_12DirectHandleINS0_20FunctionTemplateInfoEEENS4_INS0_6ObjectEEENS_4base6VectorIKS8_EENS4_INS0_10HeapObjectEEE (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x106ef445b in __ZN2v88internal21Builtin_JsonStringifyEiPmPNS0_7IsolateE (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x10823f3b5 in _Builtins_CEntry_Return1_ArgvOnStack_BuiltinExit (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x108237faa in _Builtins_JSEntry (/w/zig-out/bin/crane-nightly)
    \\???:?:?: 0x106fd666a in __ZN2v88internal12_GLOBAL__N_16InvokeEPNS0_7IsolateERKNS1_12InvokeParamsE.llvm.12174012465697429402 (/w/zig-out/bin/crane-nightly)
    \\/w/src/runtime/engines/v8/v8_wrapper.cpp:1702:52: 0x1038c5b30 in v8_Script_Run_Safe (crane-nightly)
    \\/w/src/html/script_execution.zig:1462:27: 0x1038c13f9 in runClassicScript (crane-nightly)
    \\/w/src/browser/Context.zig:1836:39: 0x105812785 in spinEventLoopUntil (crane-nightly)
    \\/w/src/browser/Browser.zig:1449:46: 0x102c63a1e in spinEventLoopUntil (crane-nightly)
    \\/z/lib/zig/std/start.zig:827:30: 0x102c5a3d8 in callMain (crane-nightly)
    \\???:?:?: 0x20b4b5224 in ??? (???)
    \\
;
/// V8's archive for arm64 Macs in which its functions have no unwind entry
/// (GitHub #51, build 2, never published): the walk takes them all for zlib's
/// adler32, and stands still in the first.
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

/// The program for x86-64 Linux as it was packed for two nights, its debug file
/// beside it (GitHub #1213): what this check found the first time it ran there.
const no_names =
    \\Crane crashed unexpectedly!
    \\Stack trace:
    \\???:?:?: 0x6fb92f7 in ??? (???)
    \\???:?:?: 0x5d3f6d7 in ??? (???)
    \\???:?:?: 0x5ca1944 in ??? (???)
    \\???:?:?: 0x7e0dacc2a600 in ??? (/usr/lib/x86_64-linux-gnu/libc.so.6)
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
        .{ macos_x86_64, null },
        .{ no_unwind_entries, .repeats },
        .{ no_names, .not_from_crane },
        // The walk stopped in the engine's own code, or in Crane's below it.
        .{ macos_arm64[0..std.mem.indexOf(u8, macos_arm64, "???:?:?: 0x1051eab1f").?], .not_through_the_engine },
        .{ linux_arm64[0..std.mem.indexOf(u8, linux_arm64, "???:?:?: 0x2dc13d3").?], .not_through_the_engine },
        // It stopped below the script, and never came to main or to what calls it.
        .{ linux_arm64[0..std.mem.indexOf(u8, linux_arm64, "/w/tools/crane.zig:956").?], .not_to_main },
        .{ macos_x86_64[0..std.mem.indexOf(u8, macos_x86_64, "/z/lib").?], .not_to_main },
        // It came to what calls main, with frames of Crane's missing above that.
        .{ comptime cutOut(macos_x86_64, "/w/src/browser/Context.zig", "/z/lib"), .not_to_main },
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
    // Whoever builds a release may have reports on: this crash is no report.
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

test "the smoke finds the port of the program's DevTools server in the line that it prints for its clients" {
    try testing.expectEqual(@as(?u16, 51234), smoke.devtoolsPort("crane 9.8.7 (abc)\nDevTools listening on ws://127.0.0.1:51234/devtools/browser/0f-1\nran 42\n"));
    try testing.expectEqual(null, smoke.devtoolsPort("crane 9.8.7 (abc)\nDevTools listening on ws://127.0.0.1:"));
    try testing.expectEqual(null, smoke.devtoolsPort("ran 42\n"));
}

test "a smoke says in a line what did not pass" {
    const text = try smoke.words(testing.allocator, .{ .ran = true, .evaluated_by_devtools = false, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 0, .snapshot = true, .banner = "" });
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("ran 42, from its built-in snapshot; an evaluation with arguments over the DevTools port NOT ANSWERED RIGHT, over MCP answered right; a picture of a page, one printed on two sheets; exit status after SIGINT: 0", text);
}

/// A Mach-O program that loads `library` (<mach-o/loader.h>: the header of 32 bytes and one LC_LOAD_DYLIB).
fn programLoading(comptime library: []const u8) [32 + 24 + library.len + 1]u8 {
    const command = 24 + library.len + 1;
    var bytes: [32 + command]u8 = @splat(0);
    std.mem.writeInt(u32, bytes[0..4], 0xfeedfacf, .little); // MH_MAGIC_64
    std.mem.writeInt(u32, bytes[12..16], 2, .little); // MH_EXECUTE
    std.mem.writeInt(u32, bytes[16..20], 1, .little); // ncmds
    std.mem.writeInt(u32, bytes[20..24], command, .little); // sizeofcmds
    std.mem.writeInt(u32, bytes[32..36], 0xc, .little); // LC_LOAD_DYLIB
    std.mem.writeInt(u32, bytes[36..40], command, .little);
    std.mem.writeInt(u32, bytes[40..44], 24, .little); // dylib.name
    @memcpy(bytes[56..][0..library.len], library);
    return bytes;
}

test "a program that loads a library that is not the system's does not pass, whatever it does when it runs, and the smoke names it" {
    // The programs with V8 16.0's first archives took the C++ exception runtime from macOS. Every test, every web test and this smoke passed
    // on them, and the release tool refused them, a night later.
    const foreign = try smoke.foreignLibraries(testing.allocator, &programLoading("/usr/lib/libc++.1.dylib"));
    defer testing.allocator.free(foreign);
    const refused: smoke.Result = .{ .ran = true, .evaluated_by_devtools = true, .evaluated_by_mcp = true, .pictured = true, .printed = true, .exit_status = 0, .snapshot = true, .banner = "", .foreign_libraries = foreign };
    try testing.expect(!refused.passed());
    const text = try smoke.words(testing.allocator, refused);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "loads /usr/lib/libc++.1.dylib, which is not the system's") != null);

    const none = try smoke.foreignLibraries(testing.allocator, &programLoading("/usr/lib/libSystem.B.dylib"));
    defer testing.allocator.free(none);
    try testing.expectEqualStrings("", none);
}
