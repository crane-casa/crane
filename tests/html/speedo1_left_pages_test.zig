//! What a page that is left makes for its last events, when nobody listens (dom/navigation_api.zig): a crawl leaves a page every few milliseconds, and its
//! `navigation` object, with the entries of its history, was made for each only to say in a PageSwapEvent where it went.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

fn answers(page: helpers.Page, comptime want: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// The frame shows `address`, and has loaded.
fn go(page: helpers.Page, comptime address: []const u8) !void {
    try page.run("globalThis.shown = false; frame.onload = () => { shown = true; }; frame.src = '" ++ address ++ "';");
    const waiting: give_up.Deadline = .default();
    while (waiting.on(address)) {
        const come = try page.evaluate("String(shown)");
        defer testing.allocator.free(come);
        if (std.mem.eql(u8, come, "true")) return;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    return error.NeverShown;
}

fn leavePages() !void {
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.frame = document.body.appendChild(document.createElement('iframe')); globalThis.heard = [];");
    try go(page, "data:text/html,<p>one");
    try go(page, "data:text/html,<p>two");
    try go(page, "data:text/html,<p>three");
    try testing.expectEqual(0, counts.pageswaps_made);
    // One that is heard is made, by a listener and by a handler, and says as before that no entry is to be told.
    try go(page, "about:blank?a");
    try page.run("frame.contentWindow.addEventListener('pageswap', e => heard.push(`${e.type} ${e.activation}`));");
    try go(page, "about:blank?b");
    try testing.expectEqual(1, counts.pageswaps_made);
    try page.run("frame.contentWindow.onpageswap = e => heard.push(`${e.constructor.name}`);");
    try go(page, "about:blank?c");
    try testing.expectEqual(2, counts.pageswaps_made);
    try answers(page, "2 pageswap", "heard.length + ' ' + heard[0].split(' ')[0]");
}

test "a page that is left with nobody to hear its pageswap makes none" {
    try helpers.onFreshThread(leavePages);
}
