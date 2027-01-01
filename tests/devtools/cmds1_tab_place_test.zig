//! Where a tab stands among those of its window, and which of them is seen (GitHub #2376): TargetInfo.embedderData of a tab target, which Puppeteer's
//! `page.tabInfo()` reads. Asked of Chrome 160.0.8195.19, with a window and without, whose members and numbers these are; Firefox and Safari have no such
//! protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

/// "index", with a "*" behind it for the one that is seen, of each tab of `context`, in the order in which they were made.
fn placesIn(browser: Tab, context: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const arena = browser.fx.arena_state.allocator();
    const listed = try browser.ok("Target.getTargets", .{ .filter = [_]struct { type: []const u8 }{ .{ .type = "tab" }, .{ .type = "page" } } });
    for (cdp.at(listed, "targetInfos").?.array.items) |info| {
        const place = cdp.at(info, "embedderData");
        try testing.expectEqual(std.mem.eql(u8, cdp.stringAt(info, "type").?, "tab"), place != null);
        if (place == null or !std.mem.eql(u8, cdp.stringAt(info, "browserContextId").?, context)) continue;
        try testing.expectEqual(false, cdp.at(place.?, "tabPinned").?.bool);
        try out.print(arena, "{s}{d}{s}", .{ if (out.items.len == 0) "" else " ", cdp.at(place.?, "tabStripIndex").?.integer, if (cdp.at(place.?, "tabActive").?.bool) "*" else "" });
        // The same of the one alone.
        const alone = try browser.ok("Target.getTargetInfo", .{ .targetId = cdp.stringAt(info, "targetId").? });
        try testing.expectEqual(cdp.at(place.?, "tabStripIndex").?.integer, cdp.at(alone, "targetInfo.embedderData.tabStripIndex").?.integer);
    }
    return out.items;
}

test "a tab's target says where it stands and whether it is the one that is seen" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        var made: [3][]const u8 = undefined;
        for (&made) |*id| id.* = cdp.stringAt(try browser.ok("Target.createTarget", .{ .url = "about:blank", .browserContextId = context }), "targetId").?;
        try testing.expectEqualStrings("0 1 2*", try placesIn(browser, context));
        _ = try browser.ok("Target.activateTarget", .{ .targetId = made[0] });
        try testing.expectEqualStrings("0* 1 2", try placesIn(browser, context));
        const second = try (Tab{ .fx = &fx, .target = made[1] }).another();
        _ = try second.ok("Page.bringToFront", .{});
        try testing.expectEqualStrings("0 1* 2", try placesIn(browser, context));
        // One behind the others, and one with a window of its own.
        _ = try browser.ok("Target.createTarget", .{ .url = "about:blank", .browserContextId = context, .background = true });
        try testing.expectEqualStrings("0 1* 2 3", try placesIn(browser, context));
        _ = try browser.ok("Target.createTarget", .{ .url = "about:blank", .browserContextId = context, .newWindow = true });
        try testing.expectEqualStrings("0 1* 2 3 0*", try placesIn(browser, context));
        // The one that is seen goes: the one that was before it comes.
        const from = fx.rec.log.items.len;
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        _ = try browser.ok("Target.closeTarget", .{ .targetId = made[1] });
        _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = made[1] }});
        try testing.expectEqualStrings("0* 1 2 0*", try placesIn(browser, context));
        // A tab that a page opens stands behind the last, and is seen.
        const first = try (Tab{ .fx = &fx, .target = made[0] }).another();
        const before = fx.rec.log.items.len;
        try first.run("window.open('about:blank')");
        _ = try browser.hears("Target.targetCreated", before, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
        try testing.expectEqualStrings("0 1 2 0* 3*", try placesIn(browser, context));
    }
}
