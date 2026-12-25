//! A link that the user opens in a tab of its own: with the platform's command key held,
//! with Shift, or with the middle button. What it opens, and what the page hears, is
//! Chrome for Testing 160.0.8195.19's (wpt-results/lanes/cmds1/evidence/popups/
//! newtab-chrome160.txt).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// A page with `inside` at its corner, which keeps what it hears.
fn page(comptime title: []const u8, comptime inside: []const u8) []const u8 {
    return "<!doctype html><title>" ++ title ++ "</title><style>body { margin: 0 } a, svg, img { display: block; width: 200px; height: 40px }</style><body>" ++
        "<script>said = []; for (const type of ['click', 'auxclick']) addEventListener(type, e => said.push(type)); navigation.onnavigate = () => said.push('navigate'); onbeforeunload = () => { said.push('beforeunload') }</script>" ++ inside;
}

const pages = [_]events.Page{
    .{ "/link", page("link", "<a href=/to>link</a>"), "" },
    .{ "/named", page("named", "<a href=/to target=mine rel=opener>link</a>"), "" },
    .{ "/svg", page("svg", "<svg><a href=/to><rect width=200 height=40></rect></a></svg>"), "" },
    .{ "/area", page("area", "<map name=m><area shape=rect coords=0,0,200,40 href=/to></map><img usemap=#m src=\"data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7\">"), "" },
    .{ "/canceled", page("canceled", "<a href=/to onclick=\"return false\" onauxclick=\"return false\">link</a>"), "" },
    .{ "/script", page("script", "<a href=\"javascript:said.push('it ran')\">link</a>"), "" },
    .{ "/saved", page("saved", "<a href=/to download>link</a>"), "" },
    .{ "/to", "<!doctype html><title>to</title>", "" },
};

const alt = 1;
const shift = 8;

/// The platform's command key, and the other of the two.
fn command() struct { u8, u8 } {
    const meta = 4;
    const control = 2;
    return if (std.mem.indexOf(u8, platform.identity.navigator_platform.slice(), "Mac") != null) .{ meta, control } else .{ control, meta };
}

/// The user clicks at the page's corner.
fn press(tab: Tab, button: []const u8, modifiers: u8) !void {
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = 10, .y = 10, .button = button, .clickCount = 1, .modifiers = modifiers });
}

/// The page has opened a tab at /to, which has no opener, for a client too, and names its
/// referrer. It is as it was itself, with `said` heard.
fn expectOpened(tab: Tab, said: []const u8) !void {
    const opened = try tab.popup("/to");
    try opened.expect(try tab.format("null  {s}", .{try tab.says("location.href")}), "`${opener} ${name} ${document.referrer}`");
    try tab.expect(said, "said");
    const client: Tab = .browser(tab.fx);
    try testing.expectEqual(null, cdp.at(try client.ok("Target.getTargetInfo", .{ .targetId = opened.target }), "targetInfo.openerId"));
    _ = try client.ok("Target.closeTarget", .{ .targetId = opened.target });
    _ = try client.hears("Target.targetDestroyed", 0, &.{.{ .path = "params.targetId", .equals = opened.target }});
}

test "a click with the command key or Shift, and one of the middle button, open a link in a tab of its own" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try Tab.browser(&fx).ok("Target.setDiscoverTargets", .{ .discover = true });
    const key, const other_key = command();
    for ([_][]const u8{ "/link", "/named", "/svg", "/area" }) |path| for ([_]struct { []const u8, u8 }{ .{ "left", key }, .{ "left", shift }, .{ "left", key | shift }, .{ "left", alt | shift }, .{ "middle", 0 }, .{ "middle", shift } }) |click| {
        errdefer std.debug.print("{s}, {s} button, modifiers {d}\n", .{ path, click[0], click[1] });
        // One is enough of the others.
        if (!std.mem.eql(u8, path, "/link") and click[1] & shift != 0) continue;
        try tab.go(path);
        try press(tab, click[0], click[1]);
        try expectOpened(tab, if (click[0][0] == 'm') "auxclick" else "click");
    };
    // Enter clicks what has the focus.
    for ([_][]const u8{ "/link", "/area" }) |path| {
        errdefer std.debug.print("{s}, Enter\n", .{path});
        try tab.go(path);
        try tab.run("document.querySelector('a, area').focus()");
        for ([_][]const u8{ "rawKeyDown", "keyUp" }) |kind| _ = try tab.ok("Input.dispatchKeyEvent", .{ .type = kind, .key = "Enter", .code = "Enter", .windowsVirtualKeyCode = 13, .modifiers = key });
        try expectOpened(tab, "click");
    }
    // Without them, and with the key that is another platform's, the page itself goes.
    for ([_]u8{ 0, if (key == 4) 0 else other_key }) |modifiers| {
        try tab.go("/link");
        const from = fx.rec.log.items.len;
        try press(tab, "left", modifiers);
        _ = try tab.hears("Page.loadEventFired", from, &.{});
        try tab.expect("to", "document.title");
    }
}

test "no tab opens where the page has canceled the click, for a script's address, or for what is saved" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    const client: Tab = .browser(&fx);
    _ = try client.ok("Browser.setDownloadBehavior", .{ .behavior = "deny", .eventsEnabled = true });
    const key, _ = command();
    const from = fx.rec.log.items.len;
    _ = try client.ok("Target.setDiscoverTargets", .{ .discover = true });
    for ([_][]const u8{ "/canceled", "/script", "/saved" }) |path| for ([_][]const u8{ "left", "middle" }) |button| {
        errdefer std.debug.print("{s}, {s} button\n", .{ path, button });
        try tab.go(path);
        const heard = fx.rec.log.items.len;
        try press(tab, button, if (button[0] == 'm') 0 else key);
        if (path[2] == 'a' and path[1] == 's') {
            _ = try client.hears("Browser.downloadWillBegin", heard, &.{});
            try tab.expect(if (button[0] == 'm') "auxclick,navigate" else "click,navigate", "said");
        } else try tab.expect(if (button[0] == 'm') "auxclick" else "click", "new Promise(done => setTimeout(() => done(said)))");
        try tab.expect(path, "location.pathname");
    };
    // The tab that was there, and its page.
    try testing.expectEqual(2, fx.rec.countEvents("Target.targetCreated", "", from, &.{}));
}
