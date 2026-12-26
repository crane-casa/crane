//! Lane bst598 (GitHub #1321): a page of many style elements that waits for its deferred script asks once whether the wait is over, not once for each.
//!
//! While the parser is done and a deferred script is on its way, the end of each style element's load queued a task that looks at the document again. A page
//! of components has one in each shadow tree, and some thousand of those tasks stood in the queue at once. tests/html/script_delivery_continuation_test.zig
//! counts them by themselves; here is a page, with the script before the sheets, behind them, and never.
const std = @import("std");
const browser_mod = @import("browser");
const dom = @import("dom");
const hc1 = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

/// How many of the document's own tasks wait.
fn pendingTasks(browser: *browser_mod.Browser) usize {
    const document = browser.current_context.?.document_instance orelse return 0;
    const pending = dom.document_state.PendingLifecycleTasks.of(document) orelse return 0;
    return pending.countFor(document);
}

/// OWNED.
fn componentPage() ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(a);
    try text.appendSlice(a, "<!doctype html><script>window.log = []; for (const e of ['DOMContentLoaded', 'load']) addEventListener(e, () => log.push(e)); document.addEventListener('readystatechange', () => log.push(document.readyState));</script><script defer src='/deferred.js'></script>");
    for (0..400) |_| try text.appendSlice(a, "<div><template shadowrootmode=open><style>p { color: red }</style><p>x</p></template></div>");
    try text.appendSlice(a, "<script>log.push('the last inline')</script>");
    return text.toOwnedSlice(a);
}

fn whenItComes(held: bool) !void {
    const page = try componentPage();
    defer a.free(page);
    const server = try hc1.Server.start(a, &.{
        .{ .path = "/", .body = page, .content_type = "text/html" },
        .{ .path = "/deferred.js", .body = "log.push('deferred ' + document.querySelectorAll('div').length + ' ' + (document.querySelector('div').shadowRoot !== null))", .content_type = "text/javascript", .hold = held },
    });
    defer server.stop();
    var proxy: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(a, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://components.test/", .window);
    var most: usize = 0;
    if (held) {
        // All sheets have had their event, and the script has not come.
        for (0..200) |_| {
            _ = try browser.runEventLoopBlocking(5);
            most = @max(most, pendingTasks(browser));
        }
        const waiting = try browser.current_context.?.evaluateScriptToString("log.join()", a);
        defer a.free(waiting);
        try std.testing.expectEqualStrings("the last inline,interactive", waiting);
        server.release();
    }
    try loop_settle.settle(browser);
    const log = try browser.current_context.?.evaluateScriptToString("log.join()", a);
    defer a.free(log);
    try std.testing.expectEqualStrings("the last inline,interactive,deferred 400 true,DOMContentLoaded,complete,load", log);
    if (most > 4) std.debug.print("{d} of the document's tasks waited at once\n", .{most});
    try std.testing.expect(most <= 4);
}

fn both() !void {
    try whenItComes(true);
    try whenItComes(false);
}

test "a page of 400 style elements that waits for its deferred script looks at itself a few times, and its events come in their order" {
    try helpers.onFreshThread(both);
}
