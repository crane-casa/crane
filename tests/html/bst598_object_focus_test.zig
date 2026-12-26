//! Lane bst598 (GitHub #1592): the focus is taken from what is in an object once that shows its resource.
//!
//! What is in an object that shows a picture or a page is not rendered (GitHub #1411), and so is no focusable area any more: HTML 8.1.7.3, "update the rendering",
//! takes the focus from it at the next rendering opportunity, as Firefox 162 does (Chrome 160 and Safari 27.0.1 leave it there for good). The object told the
//! layout alone that it shows something else, so the look at the end of the task found no style that moved, and no frame came for it: the focus stayed until
//! something else changed, and a Debug build ended at its own check (dom.update_the_rendering `look`).
//!
//! - Guarded: each resource that comes when nothing else of the page changes, after the frame that the change of `data` brought: the server holds it until then.
//! - Guarded: those that come with that change, and the object itself once it shows what is in it.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const hc1 = @import("hc1_http_server.zig");

/// A 1x1 GIF.
const gif = "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff\x21\xf9\x04\x01\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x01\x44\x00\x3b";
const gif_url = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7";

const listens = "globalThis.blurs = 0; addEventListener('blur', (e) => { if (e.target === b) blurs++; }, true);";

const Late = struct { name: []const u8, html: []const u8, path: []const u8 };

const late = [_]Late{
    .{ .name = "a picture", .html = "<object id=o><button id=b>x</button></object>", .path = "/picture.gif" },
    .{ .name = "a page", .html = "<object id=o><button id=b>x</button></object>", .path = "/inner.html" },
    .{ .name = "a picture in an object around another", .html = "<object id=o><object id=i><p><button id=b>x</button></p></object></object>", .path = "/picture.gif" },
};

fn goesWhenItComes() !void {
    const routes = [_]hc1.Route{
        .{ .path = "/page.html", .body = "<!doctype html><title>t</title><body></body>", .content_type = "text/html" },
        .{ .path = "/picture.gif", .body = gif, .content_type = "image/gif", .cache_control = "no-store", .hold = true },
        .{ .path = "/inner.html", .body = "<!doctype html><p>in it</p>", .content_type = "text/html", .cache_control = "no-store", .hold = true },
    };
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    const page: helpers.Page = .{ .browser = browser };
    for (late) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        server.rehold();
        try browser.navigate("http://localhost/page.html", .window);
        try until(page, "document.readyState === 'complete' && document.body.childElementCount === 0");
        const begin = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; {s} b.focus();", .{ case.html, listens });
        defer testing.allocator.free(begin);
        try page.run(begin);
        try loop_settle.settle(browser);
        const asked = server.count(case.path);
        const change = try std.fmt.allocPrint(testing.allocator, "globalThis.loaded = false; o.onload = () => {{ loaded = true; }}; globalThis.framed = false; o.data = '{s}'; requestAnimationFrame(() => requestAnimationFrame(() => {{ framed = true; }}));", .{case.path});
        defer testing.allocator.free(change);
        try page.run(change);
        // The frame of that change is made, and the resource is asked for.
        try until(page, "framed");
        const asking: give_up.Deadline = .default();
        while (server.count(case.path) == asked) {
            if (!asking.on("the request of the object's resource")) return error.NothingAskedFor;
            _ = try browser.runEventLoopBlocking(5);
        }
        _ = try browser.runEventLoopBlocking(1);
        try expect(page, "document.activeElement.localName + ' ' + blurs + ' ' + loaded", "button 0 false");
        server.release();
        try until(page, "loaded");
        try loop_settle.settle(browser);
        try expect(page, "document.activeElement.localName + ' ' + blurs", "body 1");
    }
}

test "bst598 object focus: what is in an object loses the focus when the object's resource comes, though nothing else of the page changes" {
    try helpers.onFreshThread(goesWhenItComes);
}

const Case = struct { name: []const u8, html: []const u8, focus: []const u8, change: []const u8, blurs: []const u8 };

const at_once = [_]Case{
    .{ .name = "a picture comes", .html = "<object id=o><button id=b>x</button></object>", .focus = "b", .change = "o.data = '" ++ gif_url ++ "'", .blurs = "body 1" },
    .{ .name = "a page comes", .html = "<object id=o><button id=b>x</button></object>", .focus = "b", .change = "o.data = 'data:text/html,x'", .blurs = "body 1" },
    .{ .name = "its page goes", .html = "<object id=o data='data:text/html,x'><button id=b>x</button></object>", .focus = "o", .change = "o.removeAttribute('data')", .blurs = "body 0" },
};

fn goesWithTheChange() !void {
    for (at_once) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        const page = try helpers.Page.open();
        defer page.close();
        const begin = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = `{s}`; {s}", .{ case.html, listens });
        defer testing.allocator.free(begin);
        try page.run(begin);
        try page.settle();
        const focus = try std.fmt.allocPrint(testing.allocator, "{s}.focus(); if (document.activeElement !== {s}) throw new Error('it does not take the focus');", .{ case.focus, case.focus });
        defer testing.allocator.free(focus);
        try page.run(focus);
        try page.settle();
        try page.run(case.change);
        try page.settle();
        try expect(page, "document.activeElement.localName + ' ' + blurs", case.blurs);
    }
}

test "bst598 object focus: so it does when the resource comes with the change, and the object when it shows what is in it again" {
    try helpers.onFreshThread(goesWithTheChange);
}

fn expect(page: helpers.Page, asked: []const u8, wanted: []const u8) !void {
    const got = try page.evaluate(asked);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(wanted, got);
}

fn until(page: helpers.Page, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const got = page.evaluate(condition) catch try testing.allocator.dupe(u8, "nothing");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    return error.NeverCame;
}
