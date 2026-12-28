//! What an agent asks of a page that stands in a dialog, and what a DevTools client may ask beside one, needs nothing of the page and does not
//! wait for it (GitHub #1951): the page's window, the scripts for the next documents, what a console message says of its arguments. Each waited
//! 30 s, and said then that it had no answer.
//!
//! Chrome 160's page answers `Page.addScriptToEvaluateOnNewDocument` after the dialog alone, and the other two beside it. Firefox and Safari have
//! no DevTools protocol of their own to ask.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Harness = @import("mcp1_harness.zig").Harness;

fn says(h: *Harness, name: []const u8, arguments: []const u8, words: []const u8) !void {
    const answer = try h.tool(name, arguments);
    errdefer std.debug.print("{s} {s}: {s}\n", .{ name, arguments, answer.text });
    try testing.expect(std.mem.indexOf(u8, answer.text, words) != null);
    try testing.expect(std.mem.indexOf(u8, answer.text, "rror") == null);
}

/// The agent's page asks, and nobody answers: between two calls, for a tool that runs answers the dialogs that it meets.
fn asks(h: *Harness) !void {
    try h.evaluateBetweenCalls("setTimeout(() => confirm('?'))");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("an open dialog")) {
        try h.settle(50);
        const listed = try h.tool("list_pages", "{}");
        if (std.mem.startsWith(u8, listed.text, "# Open dialog")) return;
    }
    return error.NoDialog;
}

test "an agent resizes a page in a dialog, and the page has its size after it" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try says(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => 1\"}", "1");
    try asks(&h);
    try says(&h, "resize_page", "{\"pageId\":1,\"width\":700,\"height\":500}", "## Pages");
    try says(&h, "handle_dialog", "{\"pageId\":1,\"action\":\"accept\"}", "Successfully accepted the dialog");
    try says(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => `${innerWidth} by ${innerHeight}`\"}", "700 by 500");
}

test "a console message beside a dialog says of its arguments what it knows" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try says(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => { console.log({ a: 1 }, [1, 2], 'text'); console.error(new Error('wrong')) }\"}", "undefined");
    try asks(&h);
    const first = try h.tool("get_console_message", "{\"pageId\":1,\"msgid\":1}");
    errdefer std.debug.print("{s}\n", .{first.text});
    try testing.expect(std.mem.indexOf(u8, first.text, "Arg #0: {a: 1}\nArg #1: (2) [1, 2]\nArg #2: text") != null);
    const second = try h.tool("get_console_message", "{\"pageId\":1,\"msgid\":2}");
    errdefer std.debug.print("{s}\n", .{second.text});
    try testing.expect(std.mem.indexOf(u8, second.text, "Error: wrong") != null);
}

test "an agent takes a page in a dialog elsewhere with a script of its own" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try says(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => 1\"}", "1");
    try asks(&h);
    try says(&h, "navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,there\",\"initScript\":\"window.mark = 'marked'\",\"timeout\":120000}", "Successfully navigated");
    try says(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => String(window.mark)\"}", "\"marked\"");
    // The script was for that page alone.
    try says(&h, "navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,next\",\"timeout\":120000}", "Successfully navigated");
    try says(&h, "evaluate_script", "{\"pageId\":1,\"function\":\"() => String(window.mark)\"}", "\"undefined\"");
}

test "a client asks beside an open dialog for the window, and brings and takes back a script for the next page" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{.{ "/page", "<!doctype html><title>page</title>", "" }});
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Page.enable", .{});
    const from = fx.rec.log.items.len;
    const stands = try page.tell("Runtime.evaluate", .{ .expression = "String(confirm('?'))" });
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
    const window = try page.ok("Browser.getWindowForTarget", .{});
    _ = try Tab.browser(&fx).ok("Browser.getWindowBounds", .{ .windowId = cdp.at(window, "windowId").?.integer });
    const taken_back = try page.ok("Page.addScriptToEvaluateOnNewDocument", .{ .source = "taken = 1" });
    _ = try page.ok("Page.addScriptToEvaluateOnNewDocument", .{ .source = "kept = 1" });
    _ = try page.ok("Page.removeScriptToEvaluateOnNewDocument", .{ .identifier = cdp.stringAt(taken_back, "identifier").? });
    // One that is to run now as well waits for the page.
    const now = try page.tell("Page.addScriptToEvaluateOnNewDocument", .{ .source = "now = 1", .runImmediately = true });
    _ = try page.ok("Page.getNavigationHistory", .{});
    try testing.expectEqual(null, fx.rec.responseIndex(now));
    try testing.expectEqual(null, fx.rec.responseIndex(stands));
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    try testing.expectEqualStrings("true", cdp.stringAt(fx.rec.at(try page.answerAt(stands)), "result.result.value").?);
    _ = try page.answerAt(now);
    try page.expect("undefined undefined number", "`${typeof taken} ${typeof kept} ${typeof now}`");
    try page.go("/page?again");
    try page.expect("undefined number number", "`${typeof taken} ${typeof kept} ${typeof now}`");
}

test "a client takes back its script beside a dialog that the next page opens as it loads" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{ .{ "/page", "<!doctype html><title>page</title>", "" }, .{ "/asks", "<!doctype html><title>asks</title><script>window.said = String(confirm(typeof brought))</script>", "" } });
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Page.enable", .{});
    const script = try page.ok("Page.addScriptToEvaluateOnNewDocument", .{ .source = "brought = 1" });
    const from = fx.rec.log.items.len;
    const goes = try page.tell("Page.navigate", .{ .url = try page.format("{s}/asks", .{fx.origin}) });
    const opened = try page.hears("Page.javascriptDialogOpening", from, &.{});
    try testing.expectEqualStrings("number", cdp.stringAt(fx.rec.at(opened), "params.message").?);
    _ = try page.answerAt(goes);
    _ = try page.ok("Page.removeScriptToEvaluateOnNewDocument", .{ .identifier = cdp.stringAt(script, "identifier").? });
    // What asks the page something waits for the dialog, and is asked of the page that has come.
    const stands = try page.tell("Runtime.evaluate", .{ .expression = "`${said} ${document.title}`" });
    _ = try page.ok("Page.getNavigationHistory", .{});
    try testing.expectEqual(null, fx.rec.responseIndex(stands));
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    try testing.expectEqualStrings("true asks", cdp.stringAt(fx.rec.at(try page.answerAt(stands)), "result.result.value").?);
}
