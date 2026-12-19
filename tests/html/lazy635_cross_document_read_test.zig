//! A layout pass reads its own document's nodes only (protocol 6.9).
//!
//! A renderer keeps the changes reported to a document's layout by node id
//! and reads them at its next layout. A node reported to the page's layout
//! that has moved into an iframe's document since - adopted with the subtree
//! it was built in, or moved after a style change - is in no flat tree of
//! the page. Read as the page's, its style was resolved in the iframe's
//! document; that resolution evaluates the iframe's media queries, which
//! read the iframe's viewport, its container's box - a layout of the page,
//! inside the page's own layout pass. Debug builds panicked ("computedStyle
//! re-entered while it resolves the same document"); the production build
//! aborted on crane/blk9-svg-use-lifetime.html's last case at lane
//! lazy635's a9a935453, where a <use> tree built in the page moves into a
//! srcdoc frame and the resize steps lay the page out.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const Browser = browser_mod.Browser;

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var state: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&state});
    thread.join();
    if (state.failure) |err| return err;
}

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const context = browser.current_context orelse return error.NoPage;
    return context.evaluateScriptToString(source, testing.allocator);
}

fn expectEval(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const got = try evaluate(browser, source);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn run(browser: *Browser, source: []const u8) !void {
    const got = try evaluate(browser, source);
    testing.allocator.free(got);
}

fn until(browser: *Browser, condition: []const u8) !void {
    var turns: usize = 0;
    while (turns < 200) : (turns += 1) {
        const got = try evaluate(browser, condition);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        try loop_settle.settle(browser);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

/// One rendering update: its resize steps read the iframe's box, which lays
/// the page out with the changes reported to it.
fn nextFrame(browser: *Browser) !void {
    try run(browser, "globalThis.framed = false; requestAnimationFrame(() => { globalThis.framed = true; })");
    try until(browser, "globalThis.framed");
}

const page_html =
    \\<!doctype html><body style="margin:0">
    \\<iframe id=f width=300 height=150 srcdoc="<!doctype html><body style='margin:0'></body>"></iframe>
    \\<div id=moved style="height:20px">moved</div>
    \\<script>globalThis.f = document.getElementById('f');</script>
;

fn movedNodesAreNotThePagesToRead() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page_html, .{ .base_url = "http://lazy635.test/moved.html" });
    try until(browser, "f.contentDocument !== null && f.contentDocument.readyState === 'complete' && f.contentDocument.body !== null");
    // The page is laid out (a geometry read), so its changes are reported
    // to its layout and the resize steps read the iframe's box each frame.
    try expectEval(browser, "String(document.documentElement.offsetHeight > 0)", "true");
    try nextFrame(browser);
    // 1. A subtree built in the page while it was in no tree, then appended
    // to the iframe's body: adopted, with its insertions reported to the
    // page's layout. 2. A laid-out node of the page restyled, then moved
    // into the iframe: its style change reported to the page's layout.
    try run(browser,
        \\const holder = document.createElement('div');
        \\holder.innerHTML = '<p style="height:30px">built in the page</p><span>and moved</span>';
        \\f.contentDocument.body.appendChild(holder);
        \\const moved = document.getElementById('moved');
        \\moved.style.height = '40px';
        \\f.contentDocument.body.appendChild(moved);
    );
    // The frame's rendering update lays the page out with those reports:
    // the moved nodes are the iframe document's, not the page's to read.
    try nextFrame(browser);
    try nextFrame(browser);
    try expectEval(browser, "String(document.documentElement.offsetHeight > 0)", "true");
    // And the iframe's document lays them out as its own.
    try expectEval(browser, "[f.contentDocument.querySelector('p').getBoundingClientRect().height, f.contentDocument.getElementById('moved').getBoundingClientRect().height].join()", "30,40");
}

test "a node reported to the page's layout that moved into an iframe's document since is not the page's to read: no re-entered layout, and the iframe lays it out" {
    try onFreshThread(movedNodesAreNotThePagesToRead);
}
