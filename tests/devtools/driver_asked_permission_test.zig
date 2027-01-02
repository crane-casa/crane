//! A page's `navigator.permissions.query()` is answered with what was said of the permission when it asked, and hears of every change since, whoever makes it: WebDriver's Set
//! Permission, or Browser.setPermission, which Puppeteer's overridePermissions and Playwright's grantPermissions are made of (GitHub #2672). Chrome's browser process
//! has the page's question first, for it was sent first. (WPT's permissions/event-model.https.html)

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

const ask = "if (globalThis.kept) kept.onchange = null; heard = []; navigator.permissions.query({ name: 'geolocation' }).then(status => { kept = status; heard.push(status.state); status.onchange = () => heard.push(status.state); }); 0";

test "a page that has asked for a permission hears of one that is set behind that" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        var was: []const u8 = "prompt";
        for (0..40) |round| {
            const state: []const u8 = if (round % 2 == 0) "granted" else "denied";
            const asked = try page.tell("Runtime.evaluate", .{ .expression = ask });
            if (round < 20) {
                // The two go out together: the answer to the page waits in a task of its own when the command comes.
                const set = try page.tell("Crane.webDriverCommand", .{ .command = "set_permission", .parameters = .{ .descriptor = .{ .name = "geolocation" }, .state = state } });
                try testing.expect(cdp.at(fx.rec.at(try page.answerAt(set)), "result.value") != null);
            } else {
                _ = try page.answerAt(asked);
                _ = try Tab.browser(&fx).ok("Browser.setPermission", .{ .permission = .{ .name = "geolocation" }, .setting = state, .origin = fx.origin });
            }
            try page.expect(try page.format("{s} {s}", .{ was, state }), "new Promise(done => { const look = () => heard.length > 1 ? done(heard.join(' ')) : setTimeout(look, 1); look(); setTimeout(() => done(heard.join(' ')), 2000); })");
            was = state;
        }
    }
}
