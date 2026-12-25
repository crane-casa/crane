//! A client that closes a page as its user would, with the page's `beforeunload` dialog (GitHub #1309; Playwright's
//! `page.close({ runBeforeUnload: true })`): Page.close is answered at once, and what comes of it after. The client has the dialog to
//! answer, and answers it only once its command is done. Chrome's PageHandler::Close starts the closing and returns
//! (content/browser/devtools/protocol/page_handler.cc).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/asks", "<!doctype html><title>asks</title><script>addEventListener('beforeunload', e => e.preventDefault())</script>", "" },
};

test "Page.close is answered before the dialog that it opens, and the page stays or goes as its client answers that" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    const page = try Tab.first(&fx).opened("/asks", null);
    // A page that nobody has touched is not asked.
    try testing.expectEqualStrings("asks", try page.says("document.title"));
    for ([_]bool{ false, true }) |leaves| {
        const from = fx.rec.log.items.len;
        const closing = try page.tell("Page.close", .{});
        const opened = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
        const answered = fx.rec.responseIndex(closing);
        // Whatever was answered, the page goes on.
        _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = leaves });
        try testing.expect((answered orelse return error.NotAnswered) < opened);
        if (leaves) {
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        } else try testing.expectEqualStrings("asks", try page.says("document.title"));
    }
    // One with nothing to ask goes at once, its command answered first.
    const quiet = try Tab.first(&fx).opened("/page", null);
    const from = fx.rec.log.items.len;
    const answered = try quiet.answerAt(try quiet.tell("Page.close", .{}));
    try testing.expect(cdp.at(fx.rec.at(answered), "result") != null);
    try testing.expect(answered < try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = quiet.target }}));
}
