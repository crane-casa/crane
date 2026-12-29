//! A tab whose page's process has ended is made again with the history that the browser holds of it, and that may be without the markup of a srcdoc document in
//! a page further away (GitHub #691; devtools/held_tab.zig): its frame has the markup as its attribute still, and loads that when the page is gone back to.

const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;

const page = "data:text/html,<title>page</title><iframe srcdoc=\"<p>the attribute's\"></iframe>";
const next = "data:text/html,<title>next</title>";

/// A traversal or a navigation that began with `before` has its document, and that has loaded.
const Ready = struct {
    browser: *Browser,
    tab: Browser.TabId,
    before: Browser.TraversableState,

    fn met(context: *anyopaque) bool {
        const self: *Ready = @ptrCast(@alignCast(context));
        const state = self.browser.traversableState(self.tab) orelse return true;
        return !state.navigating and state.loaded and (state.document != self.before.document or state.document_generation != self.before.document_generation);
    }
};

fn waitReady(browser: *Browser, tab: Browser.TabId, before: Browser.TraversableState) !void {
    var ready: Ready = .{ .browser = browser, .tab = tab, .before = before };
    try testing.expectEqual(Browser.SpinOutcome.met, try browser.spinEventLoopUntil(.{ .context = &ready, .met = Ready.met }, 15_000));
}

fn goTo(browser: *Browser, tab: Browser.TabId, url: []const u8) !void {
    const before = browser.traversableState(tab) orelse return error.NoSuchTab;
    try browser.navigateTraversable(tab, url);
    try waitReady(browser, tab, before);
}

fn expectValue(browser: *Browser, tab: Browser.TabId, source: []const u8, expected: []const u8) !void {
    const Answer = struct {
        json: ?[]u8 = null,

        fn done(context: *anyopaque, result: anyerror!Browser.EvaluateResult) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            const answer = result catch return;
            self.json = testing.allocator.dupe(u8, answer.json) catch null;
        }
    };
    var answer: Answer = .{};
    browser.evaluateInTab(tab, source, .{}, .{ .context = &answer, .done = Answer.done });
    const json = answer.json orelse return error.NoAnswer;
    defer testing.allocator.free(json);
    errdefer std.debug.print("\n{s} is {s}\n", .{ source, json });
    try testing.expect(std.mem.indexOf(u8, json, expected) != null);
}

test "a frame of a page further away loads the markup that was held for it, or its attribute where none was" {
    for ([_]bool{ false, true }) |left_out| {
        errdefer std.debug.print("\nleft out: {}\n", .{left_out});
        const browser = try Browser.init(testing.allocator, .{ .back_forward_cache_size = 0 });
        defer browser.deinit();
        const tab = try browser.createTab(.{});
        try goTo(browser, tab, page);
        try goTo(browser, tab, next);

        var saved = try browser.saveSessionHistory(tab, testing.allocator);
        defer saved.deinit(testing.allocator);
        var found: usize = 0;
        for (saved.entries) |*entry| if (entry.resource) |markup| {
            try testing.expectEqualStrings("<p>the attribute's", markup);
            testing.allocator.free(markup);
            entry.resource = if (left_out) null else try testing.allocator.dupe(u8, "<p>the held");
            entry.markup_left_out = left_out;
            found += 1;
        };
        try testing.expectEqual(1, found);

        const again = try browser.createTab(.{ .restore = &saved, .restore_current = .kept });
        const before = browser.traversableState(again) orelse return error.NoSuchTab;
        try testing.expect(try browser.traverseHistoryByDelta(again, -1));
        try waitReady(browser, again, before);
        try expectValue(browser, again, "document.title + ': ' + frames[0].document.body.textContent", if (left_out) "page: the attribute's" else "page: the held");
    }
}
