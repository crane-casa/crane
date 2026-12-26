//! DOM.scrollIntoViewIfNeeded, which Playwright and Puppeteer send before they click, hover or show an element (GitHub #1687).
//!
//! An element without a box of its own, `display: contents`, was refused though its content has boxes: Playwright said of a component with
//! `:host { display: contents }` that it was not visible, until the time was up. And of an element that is cut off across, 32 px in view
//! were enough. Where each one goes is what Chrome for Testing 160.0.8195.19 answered, for the same page of 800 by 600
//! (wpt-results/lanes/cmds1/evidence/names/contents-boxes2.txt); with Playwright, Firefox 162 and WebKit 27.2 bring them into view too
//! (contents-all.txt and ifneeded-all.txt there).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const method = "DOM.scrollIntoViewIfNeeded";
const no_box = "Node does not have a layout object";
const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title><body>", "" }};

const Scene = struct {
    page: Tab,

    fn start(fx: *events.Fixture) !Scene {
        try fx.start(.{}, &pages);
        errdefer fx.stop();
        const page: Tab = .first(fx);
        try page.go("/page");
        _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 800, .height = 600, .deviceScaleFactor = 1, .mobile = false });
        return .{ .page = page };
    }

    /// `html` at 3,000 px of a page that is 3,000 wide and 6,000 high. `data-shadow` is the markup of an element's shadow root.
    fn put(self: Scene, html: []const u8) !void {
        try self.page.run(try self.page.format(
            \\document.documentElement.innerHTML = {f};
            \\for (const host of document.querySelectorAll('[data-shadow]')) host.attachShadow({{ mode: 'open' }}).innerHTML = host.dataset.shadow;
            \\scrollTo(0, 0);
        , .{std.json.fmt(try self.page.format("<head><style>body {{ margin: 0; font: 20px/20px monospace }} p {{ margin: 0; width: 50px }} .c {{ display: contents }} #far {{ position: absolute; left: 0; top: 3000px }}</style></head><body><div style='position: absolute; width: 3000px; height: 6000px'></div><div id=far>{s}</div></body>", .{html}), .{})}));
    }

    fn object(self: Scene, expression: []const u8) ![]const u8 {
        return cdpString(try self.page.ok("Runtime.evaluate", .{ .expression = expression }), "result.objectId");
    }

    /// The command for what `expression` gives, and where the page is scrolled to then.
    fn goes(self: Scene, to: []const u8, expression: []const u8, rect: ?Rect) !void {
        errdefer std.debug.print("{s} {any}\n", .{ expression, rect });
        try self.page.run("scrollTo(0, 0)");
        _ = try self.page.ok(method, .{ .objectId = try self.object(expression), .rect = rect });
        try self.page.expect(to, "scrollX + ' ' + scrollY");
    }

    fn refused(self: Scene, expression: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{expression});
        try self.page.refused(method, .{ .objectId = try self.object(expression) }, -32000, no_box);
    }
};

const Rect = struct { x: f64, y: f64, width: f64, height: f64 };

fn cdpString(value: std.json.Value, path: []const u8) ![]const u8 {
    return @import("cdp_client.zig").stringAt(value, path) orelse error.NoValue;
}

test "an element without a box is scrolled to by the first box in it, and is refused where there is none" {
    var fx: events.Fixture = .{};
    const scene = try Scene.start(&fx);
    defer fx.stop();
    const t = "document.querySelector('#t')";
    for ([_]struct { []const u8, []const u8 }{
        // The middle of the box in the middle of the window: 3,000 and a half of the box, less 300.
        .{ "<div id=t class=c><p style='height: 10px'></p><p style='height: 700px'></p></div>", "0 2705" },
        .{ "<div id=t class=c><div class=c><p style='height: 40px'></p></div></div>", "0 2720" },
        .{ "<div id=t class=c data-shadow='<p style=\"height: 40px; margin: 0\"></p>'></div>", "0 2720" },
        .{ "<div id=t class=c data-shadow='<div style=\"height: 60px\"><slot></slot></div>'>text</div>", "0 2730" },
        // One that is out of the flow, and one that is empty.
        .{ "<div id=t class=c><p style='position: absolute; top: 500px; height: 10px'></p>text</div>", "0 3205" },
        .{ "<div id=t class=c><p style='height: 0'></p><p style='height: 90px'></p></div>", "0 2700" },
        .{ "<div id=t class=c><p hidden>no</p><p style='height: 40px'></p></div>", "0 2720" },
        // What comes before it in the markup and shows nothing.
        .{ "<div id=t class=c><!-- a comment --> <div class=c></div> <p style='height: 20px'></p></div>", "0 2710" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try scene.put(row[0]);
        try scene.goes(row[1], t, null);
    }
    // A text alone is as high as its font says.
    try scene.put("<div id=t class=c>text</div>");
    _ = try scene.page.ok(method, .{ .objectId = try scene.object(t) });
    try scene.page.expect("true", "scrollY > 2700 && scrollY < 2730");
    // `rect` is a part of that box.
    try scene.put("<div id=t class=c><p style='height: 10px'></p></div>");
    try scene.goes("0 3208", t, .{ .x = 10, .y = 500, .width = 1, .height = 16 });

    for ([_][]const u8{ "<div id=t class=c></div>", "<div id=t class=c><p hidden>x</p></div>", "<div id=t class=c><!-- none --></div>", "<div id=t hidden><p>x</p></div>" }) |markup| {
        errdefer std.debug.print("{s}\n", .{markup});
        try scene.put(markup);
        try scene.refused(t);
    }
}

test "what is cut off across is brought into view, however much of it is there" {
    var fx: events.Fixture = .{};
    const scene = try Scene.start(&fx);
    defer fx.stop();
    try scene.put("<div id=t style='position: absolute; top: -2990px; width: 100px; height: 20px'></div>");
    // No scroll bar takes any of the 800.
    try scene.page.expect("800", "document.documentElement.clientWidth");
    // So far to the right of where all of it would be seen: by as much, and to the middle once nothing of it is.
    for ([_][2]i32{ .{ 0, 0 }, .{ 1, 1 }, .{ 40, 40 }, .{ 68, 68 }, .{ 99, 99 }, .{ 100, 450 }, .{ 1000, 1350 } }) |row| {
        errdefer std.debug.print("{d} px\n", .{row[0]});
        try scene.page.run(try scene.page.format("t.style.left = '{d}px'", .{700 + row[0]}));
        try scene.goes(try scene.page.format("{d} 0", .{row[1]}), "t", null);
    }
    // One that is wider than the window: its left edge, and nothing where it is on both sides of it.
    try scene.page.run("t.style.width = '1000px'");
    for ([_][2]i32{ .{ -300, 0 }, .{ -1, 0 }, .{ 0, 0 }, .{ 100, 100 }, .{ 790, 790 } }) |row| {
        errdefer std.debug.print("{d} px, wide\n", .{row[0]});
        try scene.page.run(try scene.page.format("t.style.left = '{d}px'", .{row[0]}));
        try scene.goes(try scene.page.format("{d} 0", .{row[1]}), "t", null);
    }
}
