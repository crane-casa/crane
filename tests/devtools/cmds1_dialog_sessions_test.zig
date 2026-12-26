//! Who is told that somebody else can answer a page's dialog: `hasBrowserHandler` of Page.javascriptDialogOpening (GitHub #1680; "True iff
//! browser is capable showing or acting on the given dialog"). DevTools' own code dismisses a dialog that comes without it, for a page that
//! nobody can answer stands still. chrome-devtools-mcp has that code in a session of its own beside Puppeteer's: each question of a page was
//! answered no before the agent could.
//!
//! Chrome 160 always says true. Here it is true where another session of the page hears of the dialog too, and false for one that is alone: a
//! browser without a window shows no dialog that a person at DevTools could answer.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

const Dialog = struct {
    /// Where in the log the evaluation that opened it is answered, once it is.
    asking: i64,
    from: usize,

    /// `page` asks its user, and stands in the dialog.
    fn open(page: Tab) !Dialog {
        const from = page.fx.rec.log.items.len;
        return .{ .asking = try page.tell("Runtime.evaluate", .{ .expression = "String(confirm('Delete it?'))" }), .from = from };
    }

    /// What `session` is told of who can answer.
    fn said(self: Dialog, session: Tab) !bool {
        const index = try session.hears("Page.javascriptDialogOpening", self.from, &.{.{ .path = "params.message", .equals = "Delete it?" }});
        return cdp.at(session.fx.rec.at(index), "params.hasBrowserHandler").?.bool;
    }

    /// The page hears yes from `session`.
    fn accept(self: Dialog, page: Tab, session: Tab) !void {
        _ = try session.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        const answer = page.fx.rec.at(try page.answerAt(self.asking));
        try testing.expectEqualStrings("true", cdp.stringAt(answer, "result.result.value").?);
    }
};

test "a session is told that somebody else can answer a page's dialog where another session hears of it, and only there" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try Tab.first(&fx).opened("/page", null);
    const alone: Dialog = try .open(page);
    try testing.expect(!try alone.said(page));
    try alone.accept(page, page);

    // One that hears nothing of the page's dialogs is nobody who could answer.
    const other = try page.another();
    const unheard: Dialog = try .open(page);
    try testing.expect(!try unheard.said(page));
    try unheard.accept(page, page);

    _ = try other.ok("Page.enable", .{});
    const heard: Dialog = try .open(page);
    try testing.expect(try heard.said(page));
    try testing.expect(try heard.said(other));
    try heard.accept(page, other);

    // The other one goes while the dialog is open: it waits, and whoever is left answers.
    const left: Dialog = try .open(page);
    try testing.expect(try left.said(page));
    try other.detach();
    try left.accept(page, page);

    const again: Dialog = try .open(page);
    try testing.expect(!try again.said(page));
    try again.accept(page, page);
}
