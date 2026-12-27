//! GitHub #831: an MCP tool whose page runs out of memory ends then, and says so.
//!
//! The browser holds what a crashed tab was asked until the tab is reloaded (crash420_reload_after_crash_test.zig, as in Chrome), and the MCP
//! server waited with it: each call for its whole time limit, 30 seconds, which it then named as the reason. DevTools tells every session of
//! the tab of the crash (Inspector.targetCrashed); the server listens now.
//!
//! No test here looks at a clock: a call that waited out its limit has another text, and each is given one (`limit`) that is there to give up at,
//! since a busy machine takes its time to fill a heap.

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;
const Site = @import("mcp_two_pages_site.zig").Site;
const ways = @import("page_ways.zig").ways;

const crashed = "Error: The page crashed: its script ran out of memory. Reload it with navigate_page (type \"reload\"), or open another page.";

/// The tabs' memory limit. A page here keeps 64 KB more at each step, so the limit is less than 800 steps away on any machine; a page that
/// kept small things took 175 seconds to get there on a busy one (GitHub #967).
const memory_limit = 48 * 1024 * 1024;

/// A tool's `timeout`, in milliseconds: under the launcher's own for a test.
const limit = "\"timeout\":120000";

const fills_the_heap = "() => { const keep = []; for (;;) keep.push(new Array(8192).fill(0)); }";
/// The same in the microtasks behind the function, whose promise never settles.
const fills_it_later = "() => { function step() { const next = Promise.resolve().then(step); next.held = new Array(8192).fill(0); return next; } step(); return new Promise(() => {}); }";

fn call(h: *Harness, name: []const u8, comptime arguments: []const u8, args: anytype, text: []const u8, is_error: bool) !void {
    const r = try h.tool(name, try std.fmt.allocPrint(h.arena.allocator(), "{{\"pageId\":1" ++ arguments ++ "}}", args));
    testing.expectEqualStrings(text, r.text[0..@min(text.len, r.text.len)]) catch |err| {
        std.debug.print("from {s}: {s}\n", .{ name, r.text });
        return err;
    };
    try testing.expectEqual(is_error, r.is_error);
}

test "a call whose page runs out of memory ends with the crash, and so do the next ones, until the page is reloaded" {
    for (ways) |way| {
        errdefer std.debug.print("\nthe pages have {t}\n", .{way});
        var h: Harness = .{ .config = .{ .js_memory_limit = memory_limit }, .way = way };
        try h.start();
        defer h.stop();
        for ([_][]const u8{ fills_the_heap, fills_it_later }) |function| {
            errdefer std.debug.print("after {s}\n", .{function});
            try call(&h, "evaluate_script", "," ++ limit ++ ",\"waitForStableDom\":false,\"function\":{f}", .{std.json.fmt(function, .{})}, crashed, true);
            // It is asked nothing more: these wait for nothing.
            try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"", .{}, crashed, true);
            try call(&h, "take_snapshot", "", .{}, crashed, true);
            // What the server recorded of the page is there to read.
            const messages = try h.tool("list_console_messages", "{\"pageId\":1}");
            try testing.expect(!messages.is_error);
            try call(&h, "navigate_page", "," ++ limit ++ ",\"type\":\"reload\"", .{}, "Successfully reloaded the page.", false);
            try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"", .{}, "Script ran on page and returned:\n```json\n2\n```", false);
        }
    }
}

test "a page whose process ended for another reason says which, and comes back the same way" {
    if (ways.len == 1) return error.SkipZigTest;
    // (Where the process is the test's own program, a signal of a fault is reported as one of the test's.)
    var h: Harness = .{ .way = .processes, .ends_on_purpose = true };
    try h.start();
    defer h.stop();
    for ([_]struct { std.posix.SIG, []const u8 }{
        .{ .KILL, "the system ended its process (signal 9), as it does when it is short of memory." },
        .{ .TERM, "the system ended its process (signal 15), as it does when it is short of memory." },
        .{ .SEGV, "its process had a fault (signal 11)." },
    }) |way| {
        try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"", .{}, "Script ran on page and returned:\n```json\n2\n```", false);
        for (h.server.target_list.items) |target| if (target.type == .page) try std.posix.kill(@intCast(target.context.side.remote.?.process), way[0]);
        const text = try std.fmt.allocPrint(h.arena.allocator(), "Error: The page crashed: {s} Reload it with navigate_page (type \"reload\"), or open another page.", .{way[1]});
        try call(&h, "evaluate_script", "," ++ limit ++ ",\"waitForStableDom\":false,\"function\":\"() => new Promise(() => {{}})\"", .{}, text, true);
        try call(&h, "navigate_page", "," ++ limit ++ ",\"type\":\"reload\"", .{}, "Successfully reloaded the page.", false);
    }
}

test "a navigation to a page that runs out of memory as it loads ends with the crash, and one to another page brings the tab back" {
    for (ways) |way| {
        errdefer std.debug.print("\nthe pages have {t}\n", .{way});
        var h: Harness = .{ .config = .{ .js_memory_limit = memory_limit }, .way = way };
        try h.start();
        defer h.stop();
        try call(&h, "navigate_page", "," ++ limit ++ ",\"url\":\"data:text/html,<title>full</title><script>const keep = []; for (;;) keep.push(new Array(8192).fill(0));</script>\"", .{}, crashed, true);
        try call(&h, "navigate_page", "," ++ limit ++ ",\"url\":\"data:text/html,<title>back</title>\"", .{}, "Successfully navigated to data:text/html,<title>back</title>.", false);
        try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => document.title\"", .{}, "Script ran on page and returned:\n```json\n\"back\"\n```", false);
    }
}

/// Open the first page of `site`, and leave it loading.
fn openFirst(h: *Harness, site: *Site) !void {
    try h.evaluateBetweenCalls(try std.fmt.allocPrint(h.arena.allocator(), "location = '{s}'", .{try site.url(h.arena.allocator(), "/first.html")}));
    site.wait(&site.first_loads);
}

test "a navigation ends with the load of its own page, not with one of the page before that comes late" {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try openFirst(&h, site);
    const url = try site.url(h.arena.allocator(), "/hang.html");
    try call(&h, "navigate_page", ",\"timeout\":1000,\"url\":\"{s}\"", .{url}, "Unable to navigate in the selected page: Navigation timeout of 1000 ms exceeded.", false);
    // The page before did load, on a slow machine after the call.
    site.wait(&site.first_loaded);
}

test "a navigation to a page that crashes ends with the crash, when the page before finishes loading meanwhile" {
    for (ways) |way| {
        errdefer std.debug.print("\nthe pages have {t}\n", .{way});
        const site = try Site.start(testing.allocator);
        defer site.stop();
        var h: Harness = .{ .config = .{ .js_memory_limit = memory_limit }, .way = way };
        try h.start();
        defer h.stop();
        try openFirst(&h, site);
        try call(&h, "navigate_page", "," ++ limit ++ ",\"url\":\"{s}\"", .{try site.url(h.arena.allocator(), "/crash.html")}, crashed, true);
        try testing.expect(site.first_loaded.load(.acquire));
    }
}

test "a call that did what it was asked, and whose page crashes before it is over, says both" {
    for (ways) |way| {
        errdefer std.debug.print("\nthe pages have {t}\n", .{way});
        const site = try Site.start(testing.allocator);
        defer site.stop();
        var h: Harness = .{ .config = .{ .js_memory_limit = memory_limit }, .way = way };
        try h.start();
        defer h.stop();
        const a = h.arena.allocator();
        const plain = try site.url(a, "/plain.html");
        try call(&h, "navigate_page", ",\"url\":\"{s}\"", .{plain}, try std.fmt.allocPrint(a, "Successfully navigated to {s}.", .{plain}), false);
        // The script ends when its navigation is on its way, and the page it goes to is held until then. The call waits for that page's load: three
        // seconds times the page's CPU throttling, which is only named here, so that a busy machine has the time to fill a heap.
        h.hold().pages.items[0].emulation.cpu_throttling_rate = 40;
        h.letGo();
        const function = "async () => { location = '/crash.html?go'; await fetch('/asked'); setTimeout(() => fetch('/go')); return 'gone'; }";
        const r = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"" ++ function ++ "\"}");
        errdefer std.debug.print("{s}\n", .{r.text});
        try testing.expect(std.mem.startsWith(u8, r.text, "Script ran on page and returned:\n```json\n\"gone\"\n```\n"));
        try testing.expect(std.mem.endsWith(u8, r.text, "\n" ++ crashed));
        try testing.expect(r.is_error);
    }
}
