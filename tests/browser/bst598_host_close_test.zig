//! A tab that its embedder closes (`BrowserHost.closeTab`, crane_tab_close) has gone soon after, whatever its page does about it (GitHub #2191): the
//! page has BrowserConfig.close_wait_ms for its listeners of `beforeunload`, and again for those of `visibilitychange`, `pagehide` and `unload`. What has
//! not begun by then does not begin, whosever function it is, and a script that keeps the tab from being closed is stopped as soon.
//!
//! tests/devtools/bst598_ends_test.zig has the same of a tab that a client closes, and what the browsers do.

const std = @import("std");
const give_up = @import("give_up");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;

/// A poisoning leak-checker (tests/AGENTS.md: never a bare std.heap.DebugAllocator).
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 });

const Case = struct {
    name: []const u8,
    /// What the page that opened the tab, `opened`, does before it is closed.
    script: []const u8,
    prompt_unload: bool = false,
    /// What that page has counted afterwards: the listeners that began, and whether the tab's page had its end.
    counted: []const u8,
};

const cases = [_]Case{
    .{ .name = "its own listeners", .script = "opened.eval(\"for (let i = 0; i < 300; i++) addEventListener('pagehide', () => { opener.begun++; for (;;); })\")", .counted = "1 0" },
    .{ .name = "another page's functions", .script = "for (let i = 0; i < 300; i++) opened.addEventListener('pagehide', () => { begun++; for (;;); })", .counted = "1 0" },
    .{
        .name = "a page that is asked",
        .prompt_unload = true,
        .script = "opened.eval(\"for (let i = 0; i < 300; i++) addEventListener('beforeunload', () => { opener.begun++; for (;;); }); addEventListener('pagehide', () => opener.ended++)\")",
        .counted = "1 1",
    },
};

fn says(host: *BrowserHost, tab: Browser.TabId, script: []const u8) ![]u8 {
    const result = try host.evaluate(testing.allocator, tab, script, .{ .user_activation = true }, give_up.hostCall(give_up.default_ms));
    defer result.deinit(testing.allocator);
    if (result.kind != .success) {
        std.debug.print("{s}: {s}\n", .{ script, result.json });
        return error.ScriptThrew;
    }
    return testing.allocator.dupe(u8, result.json);
}

fn expectSays(host: *BrowserHost, tab: Browser.TabId, expected: []const u8, script: []const u8) !void {
    const said = try says(host, tab, script);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

/// The one tab beside `opener` and the first that is there.
fn openedBeside(host: *BrowserHost, first: Browser.TabId, opener: Browser.TabId) !Browser.TabId {
    const tabs = try host.listTabs(testing.allocator);
    defer Browser.freeTabs(testing.allocator, tabs);
    for (tabs) |tab| if (tab.id != first and tab.id != opener) return tab.id;
    return error.NothingOpened;
}

test "a tab that its embedder closes goes soon, whatever its page does about it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const host = try BrowserHost.start(gpa.allocator(), .{});
    defer host.stop();
    const first = first: {
        const tabs = try host.listTabs(testing.allocator);
        defer Browser.freeTabs(testing.allocator, tabs);
        break :first tabs[0].id;
    };
    const opener = try host.createTab(.{});
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        testing.allocator.free(try says(host, opener, "begun = 0; ended = 0; opened = open('about:blank'); 1"));
        const tab = try openedBeside(host, first, opener);
        const script = try std.fmt.allocPrint(testing.allocator, "{s}; 1", .{case.script});
        defer testing.allocator.free(script);
        testing.allocator.free(try says(host, opener, script));
        try host.closeTab(tab, .{ .prompt_unload = case.prompt_unload });
        try testing.expectError(error.NoSuchTab, host.closeTab(tab, .{}));
        const expected = try std.fmt.allocPrint(testing.allocator, "{{\"type\":\"string\",\"value\":\"{s}\"}}", .{case.counted});
        defer testing.allocator.free(expected);
        try expectSays(host, opener, expected, "`${begun} ${ended}`");
    }
}

test "a script that runs in a tab does not keep its embedder from closing it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const host = try BrowserHost.start(gpa.allocator(), .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    // It runs on behind this.
    try testing.expectError(error.Timeout, host.evaluate(testing.allocator, tab, "for (;;);", .{}, give_up.assertedTimeout(50, "the script runs, and does not end")));
    try host.closeTab(tab, .{});
    try testing.expectError(error.NoSuchTab, host.closeTab(tab, .{}));
}
