//! How large a tab is that a client makes, and a window that a page opens (GitHub #1539): as large as the browser's window, `--viewport`, or as
//! the client has said since, or has asked for with the tab. It was 1024 by 768 whatever was said, so that a client that starts the browser with
//! a size and opens its own tabs read another page than it had asked for: other media queries, other menus.
//!
//! Asked on December 29, 2026 (wpt-results/lanes/cmds1/t48-tabsize/evidence): Chrome 160 over DevTools and with its driver, Firefox 162 with
//! geckodriver. In both a new tab is in the window that the client had last, and as large; a new window of Chrome's has the size of its
//! command line, one of Firefox's a size of its own. Safari's driver gave no session.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/listens", "<!doctype html><title>listens</title><script>said = 'no resize'; addEventListener('resize', () => said = 'resize')</script>", "" },
};

/// The page's size, and its window's.
const size = "[innerWidth, innerHeight, outerWidth, outerHeight].join()";

/// A tab as `Target.createTarget` with `params` makes it, before it goes anywhere.
fn made(fx: *events.Fixture, params: anytype) !Tab {
    const answer = try Tab.browser(fx).ok("Target.createTarget", params);
    return (Tab{ .fx = fx, .target = cdp.stringAt(answer, "targetId").? }).another();
}

fn windowOf(tab: Tab) !std.json.Value {
    return Tab.browser(tab.fx).ok("Browser.getWindowForTarget", .{ .targetId = tab.target });
}

fn newContext(fx: *events.Fixture) ![]const u8 {
    return cdp.stringAt(try Tab.browser(fx).ok("Target.createBrowserContext", .{}), "browserContextId").?;
}

test "a tab that a client makes is as large as the browser's window, or as it is asked for" {
    for (events.forms) |own| {
        errdefer std.debug.print("a process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own, .first_window = .{ .size = .{ .width = 1280, .height = 800 } } };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const plain = try made(&fx, .{ .url = "about:blank" });
        try plain.expect("1280,800,1280,800", size);
        try plain.go("/page");
        try plain.expect("1280,800,1280,800", size);
        // Nobody has made it larger: it began so.
        const listens = try made(&fx, .{ .url = "about:blank" });
        try listens.go("/listens");
        try listens.expect("no resize", "new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(said))))");
        const context = try newContext(&fx);
        for (0..2) |_| try (try made(&fx, .{ .url = "about:blank", .browserContextId = context })).expect("1280,800,1280,800", size);
        try (try made(&fx, .{ .url = "about:blank", .newWindow = true })).expect("1280,800,1280,800", size);
        try (try made(&fx, .{ .url = "about:blank", .newWindow = true, .width = 700, .height = 500 })).expect("700,500,700,500", size);
        try (try made(&fx, .{ .url = "about:blank", .newWindow = true, .width = 700 })).expect("700,800,700,800", size);
        // No size of a window: as if nobody had asked.
        try (try made(&fx, .{ .url = "about:blank", .newWindow = true, .width = 0, .height = -5 })).expect("1280,800,1280,800", size);
        const placed = try made(&fx, .{ .url = "about:blank", .newWindow = true, .left = 30, .top = 40, .width = 700, .height = 500 });
        try placed.expect("30,40,700,500", "[screenX, screenY, innerWidth, innerHeight].join()");
        const maximized = try made(&fx, .{ .url = "about:blank", .newWindow = true, .windowState = "maximized" });
        try testing.expectEqualStrings("maximized", cdp.stringAt(try windowOf(maximized), "bounds.windowState").?);
        // Each tab of Crane's is a window of its own, so its size can be asked for without the word, as with Chrome's headless shell.
        try (try made(&fx, .{ .url = "about:blank", .width = 640, .height = 480 })).expect("640,480,640,480", size);
        // And the next one is as large as the browser's window again.
        try (try made(&fx, .{ .url = "about:blank" })).expect("1280,800,1280,800", size);
    }
}

test "a tab that a client makes is as large as the client has made the windows of its context" {
    for (events.forms) |own| {
        errdefer std.debug.print("a process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &pages);
        defer fx.stop();
        try (try made(&fx, .{ .url = "about:blank" })).expect("1024,768,1024,768", size);
        const context = try newContext(&fx);
        const first = try made(&fx, .{ .url = "about:blank", .browserContextId = context });
        const window = cdp.at(try windowOf(first), "windowId").?.integer;
        _ = try Tab.browser(&fx).ok("Browser.setWindowBounds", .{ .windowId = window, .bounds = .{ .width = 900, .height = 700 } });
        try (try made(&fx, .{ .url = "about:blank", .browserContextId = context })).expect("900,700,900,700", size);
        // Puppeteer's page.resize(), and the MCP server's resize_page.
        _ = try Tab.browser(&fx).ok("Browser.setContentsSize", .{ .windowId = window, .width = 390, .height = 844 });
        try (try made(&fx, .{ .url = "about:blank", .browserContextId = context })).expect("390,844,390,844", size);
        _ = try Tab.browser(&fx).ok("Browser.setWindowBounds", .{ .windowId = window, .bounds = .{ .width = 500 } });
        try (try made(&fx, .{ .url = "about:blank", .browserContextId = context })).expect("500,844,500,844", size);
        // What a client has a page show is that page's alone, and no other context is asked.
        _ = try first.ok("Emulation.setDeviceMetricsOverride", .{ .width = 1600, .height = 900, .deviceScaleFactor = 1, .mobile = false });
        try (try made(&fx, .{ .url = "about:blank", .browserContextId = context })).expect("500,844,500,844", size);
        try (try made(&fx, .{ .url = "about:blank" })).expect("1024,768,1024,768", size);
    }
}

test "a window that a page opens is as large as the page's own, or as the page asks" {
    for (events.forms) |own| {
        errdefer std.debug.print("a process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own, .first_window = .{ .size = .{ .width = 1280, .height = 800 } } };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try made(&fx, .{ .url = "about:blank" });
        try page.go("/page");
        for ([_][2][]const u8{
            .{ "open('/other')", "1280,800,1280,800" },
            .{ "open('/other', '', 'noopener')", "1280,800,1280,800" },
            .{ "open('/other', '', 'width=300,height=200')", "300,200,300,200" },
            .{ "open('/other', '', 'width=300,height=200,noopener')", "300,200,300,200" },
        }) |case| {
            errdefer std.debug.print("{s}\n", .{case[0]});
            _ = try page.says(try page.format("({s}, 1)", .{case[0]}));
            const opened = try page.popup("/other");
            try opened.expect(case[1], "new Promise(r => document.readyState == 'complete' ? r() : onload = r).then(() => " ++ size ++ ")");
            _ = try Tab.browser(&fx).ok("Target.closeTarget", .{ .targetId = opened.target });
            try page.expect("1280,800,1280,800", size);
            const gone: @import("give_up").Deadline = .default();
            while (gone.on("the window to go")) if (!try isListed(&fx, opened.target)) break;
        }
    }
}

fn isListed(fx: *events.Fixture, target: []const u8) !bool {
    const listed = try Tab.browser(fx).ok("Target.getTargets", .{});
    for (cdp.at(listed, "targetInfos").?.array.items) |info| if (std.mem.eql(u8, cdp.stringAt(info, "targetId").?, target)) return true;
    return false;
}

test "a tab whose page has crashed is as large as it was when it is loaded again" {
    for (events.forms) |own| {
        errdefer std.debug.print("a process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try made(&fx, .{ .url = "about:blank", .browserContextId = try newContext(&fx), .newWindow = true, .width = 700, .height = 500 });
        try page.go("/page");
        try page.expect("700,500,700,500", size);
        const from = fx.rec.log.items.len;
        _ = try page.tell("Page.navigate", .{ .url = "chrome://crash" });
        _ = try page.hears("Inspector.targetCrashed", from, &.{});
        try page.goOn("/page");
        try page.expect("700,500,700,500", size);
    }
}

test "a client that asks at once for the window of a tab that it has made is told of it once the tab is there, though a script of another holds that up" {
    for ([_][]const u8{ "Browser.getWindowForTarget", "Browser.getWindowBounds" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        // (The two are on one thread.)
        var fx: events.Fixture = .{ .renderer_limit = 1, .first_window = .{ .size = .{ .width = 1280, .height = 800 } } };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        const browser: Tab = .browser(&fx);
        try page.go("/page");
        const own = cdp.at(try page.ok("Browser.getWindowForTarget", .{}), "windowId").?.integer;
        const from = fx.rec.log.items.len;
        _ = try page.ok("Runtime.enable", .{});
        try page.run("setTimeout(() => { console.log('in it'); for (;;) (() => 0)(); })");
        _ = try page.hears("Runtime.consoleAPICalled", from, &.{});
        // The thread that makes the tab is at work.
        const made_tab = cdp.stringAt(try browser.ok("Target.createTarget", .{ .url = "about:blank" }), "targetId").?;
        const asked = if (std.mem.endsWith(u8, method, "ForTarget")) try browser.tell(method, .{ .targetId = made_tab }) else try browser.tell(method, .{ .windowId = own + 1 });
        // The page's own is told beside the script, after the other was asked for.
        _ = try page.ok("Browser.getWindowForTarget", .{});
        _ = try page.ok("Runtime.terminateExecution", .{});
        const answer = fx.rec.at(try browser.answerAt(asked));
        errdefer std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
        try testing.expectEqual(1280, (cdp.at(answer, "result.bounds.width") orelse return error.NoWindow).integer);
    }
}
