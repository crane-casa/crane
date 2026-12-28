//! `crane --html-dump=<formats> --wait-until=networkidle` (lane idle3,
//! GitHub #529; #465 "When the dump happens"): each page is dumped once its
//! document's network has been idle for 500 ms - the engine's network_idle
//! milestone (html.navigation.idleness, Blink's IdlenessDetector), which
//! Puppeteer's page.goto(waitUntil: 'networkidle0') waits for - so content a
//! page fetches after its load is in the dump. Until #529 the CLI refused
//! the value ([ruling md1-10]): the idleness was DevTools' alone. Local
//! pages only (tests/cli/md1_site.zig).

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const cli = crane.browser_cli;
const Site = @import("md1_site.zig").Site;
const dump_run = @import("dump_run.zig");
const both_ways = dump_run.both_ways;
const runDump = dump_run.runDump;

/// The run's one JSON line, parsed. OWNED: deinit.
fn jsonLine(run: *dump_run.Run) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, testing.allocator, std.mem.trimEnd(u8, run.out.written(), "\n"), .{});
}

fn field(value: std.json.Value, name: []const u8) std.json.Value {
    return value.object.get(name) orelse .null;
}

/// Its content comes by fetch() after its load: a task after the load
/// event starts the fetch, and its answer fills the paragraph.
const late_page =
    \\<!doctype html><html lang="en"><head><title>Late</title></head>
    \\<body><main><h1>Late</h1><p id="late">loading</p></main>
    \\<script>
    \\  addEventListener('load', () => setTimeout(() => {
    \\    fetch('/late.txt').then(r => r.text()).then(t => { document.getElementById('late').textContent = t; });
    \\  }, 50));
    \\</script></body></html>
;

test "--wait-until=networkidle is taken, and named in the refusal of a value it is not" {
    var bad: []const u8 = "";
    const o = try cli.parse(&.{ "--html-dump=markdown", "--wait-until=networkidle", "https://a.test/" }, &bad);
    try testing.expectEqual(cli.WaitUntil.networkidle, o.wait_until);
    const s = try cli.parse(&.{ "--dump-dom", "--wait-until", "networkidle" }, &bad);
    try testing.expectEqual(cli.WaitUntil.networkidle, s.wait_until);
    try testing.expectError(error.InvalidWaitUntil, cli.parse(&.{ "--dump-dom", "--wait-until=networkidle2" }, &bad));
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try cli.writeOptionsError(&out.writer, "crane", error.InvalidWaitUntil, "networkidle2", "");
    try testing.expectEqualStrings("crane: networkidle2: expected load, domcontentloaded or networkidle\n", out.written());
}

test "crane --html-dump=markdown --wait-until=networkidle dumps a page whose content arrives by fetch() after its load; --wait-until=load dumps it before" {
    const site = try Site.start(testing.allocator, &.{
        .{ .path = "/late", .body = late_page },
        .{ .path = "/late.txt", .content_type = "text/plain", .body = "arrived by fetch" },
    });
    defer site.stop();
    const url = try site.url(testing.allocator, "/late");
    defer testing.allocator.free(url);

    for (both_ways) |processes| {
        const before = site.count("/late.txt");
        var run = try runDump(processes, &.{ "--html-dump=markdown", "--json", "--wait-until=networkidle", "--timeout=20000", url });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 0), run.code);
        const line = try jsonLine(&run);
        defer line.deinit();
        try testing.expect(!field(line.value, "timed_out").bool);
        try testing.expectEqualStrings("# Late\n\narrived by fetch\n", field(line.value, "markdown").string);
        try testing.expectEqual(before + 1, site.count("/late.txt"));
    }
    for (both_ways) |processes| {
        // At its load the fetch has not even started.
        var run = try runDump(processes, &.{ "--html-dump=markdown", "--json", url });
        defer run.deinit();
        const line = try jsonLine(&run);
        defer line.deinit();
        try testing.expect(!field(line.value, "timed_out").bool);
        try testing.expectEqualStrings("# Late\n\nloading\n", field(line.value, "markdown").string);
    }
}

test "crane --dump-dom --wait-until=networkidle with no URL: the first window's about:blank goes network-idle and is dumped" {
    for (both_ways) |processes| {
        var run = try runDump(processes, &.{ "--dump-dom", "--json", "--wait-until=networkidle", "--timeout=20000" });
        defer run.deinit();
        try testing.expectEqual(@as(u8, 0), run.code);
        const line = try jsonLine(&run);
        defer line.deinit();
        try testing.expect(!field(line.value, "timed_out").bool);
        try testing.expectEqualStrings("<html><head></head><body></body></html>\n", field(line.value, "html").string);
    }
}
