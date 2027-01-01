//! A client gives the browser a second screen, puts a window on it, and takes it away again (GitHub #2377): Emulation.getScreenInfos, addScreen and
//! removeScreen. The members and the refusals are those of Chrome 160.0.8195.19; Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

/// What script sees of its window and its screen.
const seen = "[screenX, screenY, outerWidth, outerHeight, screen.width, screen.height, screen.availLeft, screen.availTop, screen.availWidth, screen.availHeight, devicePixelRatio, screen.orientation.type].join()";

fn expectScreen(info: std.json.Value, expected: anytype) !void {
    inline for (@typeInfo(@TypeOf(expected)).@"struct".field_names) |name| {
        errdefer std.debug.print("{s} in {f}\n", .{ name, std.json.fmt(info, .{}) });
        const value = cdp.at(info, name).?;
        switch (@typeInfo(@TypeOf(@field(expected, name)))) {
            .bool => try testing.expectEqual(@field(expected, name), value.bool),
            .comptime_int => try testing.expectEqual(@field(expected, name), value.integer),
            .comptime_float => try testing.expectEqual(@field(expected, name), if (value == .integer) @as(f64, @floatFromInt(value.integer)) else value.float),
            else => try testing.expectEqualStrings(@field(expected, name), value.string),
        }
    }
}

test "a client adds a screen, and a window on it has its size as it is maximized" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        const page: Tab = .first(&fx);
        const own = try page.says(seen);
        const alone = cdp.at(try browser.ok("Emulation.getScreenInfos", .{}), "screenInfos").?.array.items;
        try testing.expectEqual(1, alone.len);
        // The one that script sees.
        try expectScreen(alone[0], .{ .left = 0, .top = 0, .width = 1920, .height = 1080, .availLeft = 0, .availTop = 0, .availWidth = 1920, .availHeight = 1040, .devicePixelRatio = 1.0, .colorDepth = 24, .isExtended = false, .isInternal = false, .isPrimary = true, .label = "" });
        try testing.expectEqualStrings("1920,1080", try page.says("[screen.width, screen.height].join()"));

        const added = cdp.at(try page.ok("Emulation.addScreen", .{ .left = 1920, .top = 0, .width = 1600, .height = 1200, .colorDepth = 32, .workAreaInsets = .{ .bottom = 80, .left = 20 }, .label = "secondary" }), "screenInfo").?;
        try expectScreen(added, .{ .left = 1920, .top = 0, .width = 1600, .height = 1200, .availLeft = 1940, .availTop = 0, .availWidth = 1580, .availHeight = 1120, .devicePixelRatio = 1.0, .colorDepth = 32, .isExtended = true, .isInternal = false, .isPrimary = false, .label = "secondary" });
        // One of a phone that is held sideways, whose size is said in its own pixels.
        const phone = cdp.at(try browser.ok("Emulation.addScreen", .{ .left = -1000, .top = -50, .width = 2000, .height = 1000, .devicePixelRatio = 2, .rotation = 270, .isInternal = true }), "screenInfo").?;
        try expectScreen(phone, .{ .left = -1000, .top = -50, .width = 1000, .height = 500, .availWidth = 1000, .devicePixelRatio = 2.0, .colorDepth = 24, .isInternal = true });
        try testing.expectEqualStrings("landscapeSecondary", cdp.stringAt(phone, "orientation.type").?);
        const three = cdp.at(try page.ok("Emulation.getScreenInfos", .{}), "screenInfos").?.array.items;
        try testing.expectEqual(3, three.len);
        try testing.expectEqual(true, cdp.at(three[0], "isExtended").?.bool);
        // The page that is there is on the first still.
        try testing.expectEqualStrings(own, try page.says(seen));

        // A window on the second, of a browser context that is made now.
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const target = cdp.stringAt(try browser.ok("Target.createTarget", .{ .url = "about:blank", .browserContextId = context, .newWindow = true, .left = 1970, .top = 50, .width = 1500, .height = 1000 }), "targetId").?;
        const other = try (Tab{ .fx = &fx, .target = target }).another();
        try testing.expectEqualStrings("1970,50,1500,1000,1600,1200,1940,0,1580,1120,1,landscape-primary", try other.says(seen));
        const window = cdp.at(try other.ok("Browser.getWindowForTarget", .{}), "windowId").?.integer;
        for ([_]struct { []const u8, []const u8 }{
            .{ "maximized", "1940,0,1580,1120,1600,1200,1940,0,1580,1120,1,landscape-primary" },
            .{ "normal", "1970,50,1500,1000,1600,1200,1940,0,1580,1120,1,landscape-primary" },
            .{ "fullscreen", "1920,0,1600,1200,1600,1200,1940,0,1580,1120,1,landscape-primary" },
        }) |row| {
            const state, const expected = row;
            _ = try other.ok("Browser.setWindowBounds", .{ .windowId = window, .bounds = .{ .windowState = state } });
            try testing.expectEqualStrings(expected, try other.says(seen));
        }
        // It goes: the window stays where it is, and its page is on the first again.
        _ = try browser.ok("Emulation.removeScreen", .{ .screenId = cdp.stringAt(added, "id").? });
        try testing.expectEqualStrings("1920,0,1600,1200,1920,1080,0,0,1920,1040,1,landscape-primary", try other.says(seen));
        try testing.expectEqual(2, cdp.at(try page.ok("Emulation.getScreenInfos", .{}), "screenInfos").?.array.items.len);

        try browser.refused("Emulation.removeScreen", .{ .screenId = cdp.stringAt(added, "id").? }, -32602, try page.format("Invalid screen id: {s}", .{cdp.stringAt(added, "id").?}));
        try browser.refused("Emulation.removeScreen", .{ .screenId = cdp.stringAt(alone[0], "id").? }, -32602, "Cannot remove the primary screen");
        try page.refused("Emulation.addScreen", .{ .left = 0, .top = 0, .width = 9, .height = 9, .rotation = 45 }, -32602, "Invalid screen rotation: 45");
        try page.refused("Emulation.addScreen", .{ .left = 0, .top = 0, .width = 0, .height = 9 }, -32602, "Invalid screen size: 0x9");
        try page.refused("Emulation.addScreen", .{ .left = 1 << 25, .top = 0, .width = 9, .height = 9 }, -32602, "Invalid screen position: 33554432,0");
        try page.refused("Emulation.addScreen", .{ .left = 0, .top = 0, .width = 9, .height = 9, .devicePixelRatio = 0 }, -32602, "Invalid screen device pixel ratio: 0");
        try page.refused("Emulation.addScreen", .{ .left = 0, .top = 0, .width = 9, .height = 9, .colorDepth = -1 }, -32602, "Invalid screen color depth: -1");
    }
}
