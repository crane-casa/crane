//! The browser is a target of its own protocol (GitHub #1548): Puppeteer's `browser.target()` finds it by Target.targetCreated, and asks
//! for a session on it. Target.getTargets does not list it.
//!
//! Chrome 160 has one such target for each client's connection, and one more for each Target.attachToBrowserTarget
//! (wpt-results/lanes/cmds1/evidence/hunt/browsertarget.py); here there is one, as there is one browser, and its id is the one in the
//! address of its socket. Firefox and Safari do not speak this protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Check = @import("cdpr_replay.zig").Check;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

const Kind = struct { type: ?[]const u8 = null, exclude: ?bool = null };

/// What `value` says of the browser, a target like another.
fn isTheBrowser(fx: *events.Fixture, value: ?std.json.Value) !void {
    const info = value orelse return error.NothingSaid;
    errdefer std.debug.print("{f}\n", .{std.json.fmt(info, .{})});
    try testing.expectEqualStrings(fx.server.browser_id.slice(), cdp.stringAt(info, "targetId").?);
    try testing.expectEqualStrings("browser", cdp.stringAt(info, "type").?);
    try testing.expectEqualStrings("", cdp.stringAt(info, "url").?);
    try testing.expectEqualStrings("", cdp.stringAt(info, "title").?);
    try testing.expect(cdp.at(info, "attached").?.bool);
    try testing.expectEqual(null, cdp.at(info, "browserContextId"));
}

test "a client that discovers every kind of target is told of the browser, and one that does not ask for it is not" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const of_browser = [_]Check{.{ .path = "params.targetInfo.type", .equals = "browser" }};
    for ([_]struct { ?[]const Kind, usize }{
        .{ &.{.{}}, 1 },
        .{ &.{.{ .type = "browser" }}, 1 },
        .{ null, 0 },
        .{ &.{ .{ .type = "browser", .exclude = true }, .{} }, 0 },
        .{ &.{.{ .type = "page" }}, 0 },
    }) |asked| {
        const from = fx.rec.log.items.len;
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true, .filter = asked[0] });
        try testing.expectEqual(asked[1], fx.rec.countEvents("Target.targetCreated", "", from, &of_browser));
        if (asked[1] == 1) try isTheBrowser(&fx, cdp.at(fx.rec.at(fx.rec.eventIndex("Target.targetCreated", "", from, &of_browser).?), "params.targetInfo"));
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = false });
        const listed = try browser.ok("Target.getTargets", .{ .filter = asked[0] });
        for (cdp.at(listed, "targetInfos").?.array.items) |info| try testing.expect(!std.mem.eql(u8, cdp.stringAt(info, "type").?, "browser"));
    }
}

test "the browser's target has a session of its own, says what it is, and does not close" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const id = fx.server.browser_id.slice();
    const browser: Tab = .browser(&fx);
    for ([_]Tab{ browser, .first(&fx) }) |who| {
        errdefer std.debug.print("asked by '{s}'\n", .{who.session});
        try isTheBrowser(&fx, cdp.at(try who.ok("Target.getTargetInfo", .{ .targetId = id }), "targetInfo"));
        try who.refused("Target.closeTarget", .{ .targetId = id }, -32602, "Specified target doesn't support closing");
        _ = try who.ok("Target.activateTarget", .{ .targetId = id });
        const from = fx.rec.log.items.len;
        const session = cdp.stringAt(try who.ok("Target.attachToTarget", .{ .targetId = id, .flatten = true }), "sessionId").?;
        const told = fx.rec.at(try who.hears("Target.attachedToTarget", from, &.{.{ .path = "params.sessionId", .equals = session }}));
        try isTheBrowser(&fx, cdp.at(told, "params.targetInfo"));
        // A session on the whole browser: a tab that is opened there, and a session on that.
        const own: Tab = .{ .fx = &fx, .target = id, .session = session };
        try testing.expect(cdp.stringAt(try own.ok("Browser.getVersion", .{}), "product") != null);
        try isTheBrowser(&fx, cdp.at(try own.ok("Target.getTargetInfo", .{}), "targetInfo"));
        try own.refused("Page.enable", .{}, -32601, "'Page.enable' wasn't found");
        const made = cdp.stringAt(try own.ok("Target.createTarget", .{ .url = "about:blank" }), "targetId").?;
        const on_it = cdp.stringAt(try own.ok("Target.attachToTarget", .{ .targetId = made, .flatten = true }), "sessionId").?;
        try (Tab{ .fx = &fx, .target = made, .session = on_it }).expect("about:blank", "location.href");
        // It ends by its target's name too.
        _ = try who.ok("Target.detachFromTarget", .{ .targetId = id });
        _ = try who.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = session }});
    }
    try browser.refused("Target.getTargetInfo", .{ .targetId = "0123456789ABCDEF0123456789ABCDEF" }, -32602, "No target with given id found");
}
