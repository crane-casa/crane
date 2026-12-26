//! With a client's emulation of a phone (`mobile: true` of Emulation.setDeviceMetricsOverride, which Playwright and Puppeteer send for
//! each of their phones) a page is laid out as wide as its `<meta name="viewport">` says, and 980 pixels wide without one, and is shown
//! as much smaller as makes it fit (GitHub #1280). Crane laid it out as wide as the device, whatever its tag.
//!
//! What stands here is what Chrome for Testing 160.0.8195.19 gives (wpt-results/lanes/evt657/clients/phone-viewport-chrome.txt and
//! phone-events-chrome.txt). The tags one by one, and the devices, are tests/html/evt657_viewport_tag_test.zig's.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const body = "<style>body{margin:0;height:3000px}#wide{width:100vw}#link{position:absolute;left:300px;top:500px;width:80px;height:40px}</style><div id=wide></div><button id=link onclick='pressed = true'>b</button>";

fn page(comptime tag: ?[]const u8) []const u8 {
    return "<!doctype html>" ++ (if (tag) |content| "<meta name=viewport content='" ++ content ++ "'>" else "") ++ body;
}

const pages = [_]events.Page{
    .{ "/none", page(null), "" },
    .{ "/device", page("width=device-width"), "" },
    .{ "/device1", page("width=device-width, initial-scale=1"), "" },
    .{ "/600", page("width=600"), "" },
    .{ "/600at1", page("width=600, initial-scale=1"), "" },
    .{ "/at2", page("width=device-width, initial-scale=2"), "" },
    .{ "/two", "<!doctype html><meta name=viewport content='width=500'><meta NAME=ViewPort CONTENT='width=700'>" ++ body, "" },
    .{ "/inert", "<!doctype html><template><meta name=viewport content='width=500'></template><meta name=' viewport' content='width=700'><meta content='width=700'>" ++ body, "" },
    .{ "/watch", "<!doctype html><script>said = []; note = (what) => said.push(what + ' ' + innerWidth); addEventListener('resize', () => note('resize')); matchMedia('(min-width: 900px)').onchange = () => note('media'); note('before')</script>" ++
        "<meta name=viewport content='width=device-width'><script>note('after')</script>" ++ body, "" },
    .{ "/frame", "<!doctype html><meta name=viewport content='width=600'><iframe src='/none' style='width:300px;height:200px;border:0'></iframe>", "" },
};

/// The layout viewport, the visual one with its scale, the width that media queries go by, and 100vw.
const sizes = "((n) => [document.documentElement.clientWidth, document.documentElement.clientHeight, '|', n(visualViewport.width), n(visualViewport.height), n(visualViewport.scale), '|', " ++
    "[400, 500, 600, 700, 980].filter((w) => matchMedia(`(min-width: ${w}px)`).matches).pop() || 0, n(wide.getBoundingClientRect().width)].join(' '))((v) => Math.round(v * 1000) / 1000)";

fn emulate(tab: Tab, width: i64, height: i64, mobile: bool) !void {
    _ = try tab.ok("Emulation.setDeviceMetricsOverride", .{ .width = width, .height = height, .deviceScaleFactor = 2, .mobile = mobile });
}

test "evt657 phone: a page is laid out as wide as its viewport tag says, 980 pixels without one, and as wide as the view where no phone is emulated" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try emulate(tab, 400, 800, true);
    for ([_][2][]const u8{
        .{ "/none", "980 1960 | 980 1960 0.408 | 980 980" },
        .{ "/device", "400 800 | 400 800 1 | 400 400" },
        .{ "/device1", "400 800 | 400 800 1 | 400 400" },
        .{ "/600", "600 1200 | 600 1200 0.667 | 600 600" },
        .{ "/600at1", "600 1200 | 400 800 1 | 600 600" },
        .{ "/at2", "400 800 | 200 400 2 | 400 400" },
        .{ "/two", "700 1400 | 700 1400 0.571 | 700 700" },
        .{ "/inert", "980 1960 | 980 1960 0.408 | 980 980" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try tab.go(case[0]);
        try tab.expect(case[1], sizes);
        try tab.expect("400 800 400 800", "[outerWidth, outerHeight, screen.width, screen.height].join(' ')");
    }
    try emulate(tab, 400, 800, false);
    for ([_][]const u8{ "/none", "/600at1" }) |path| {
        errdefer std.debug.print("{s}, no phone\n", .{path});
        try tab.go(path);
        try tab.expect("400 800 | 400 800 1 | 400 400", sizes);
    }
}

test "evt657 phone: the page follows its tag as it changes, the emulation as it comes and goes, and history" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    // Emulated only once the page is there: its tag counts from then on.
    try tab.go("/600");
    try emulate(tab, 400, 800, true);
    try tab.expect("600 1200 | 600 1200 0.667 | 600 600", sizes);
    for ([_][2][]const u8{
        .{ "document.querySelector('meta').content = 'width=500'", "500 1000 | 500 1000 0.8 | 500 500" },
        // The one that was put in last counts, wherever it stands.
        .{ "document.head.prepend(Object.assign(document.createElement('meta'), { name: 'viewport', content: 'width=700' }))", "700 1400 | 700 1400 0.571 | 700 700" },
        // One that goes takes nothing with it, in Chrome and in Safari.
        .{ "document.querySelector('meta').remove()", "700 1400 | 700 1400 0.571 | 700 700" },
        .{ "document.querySelector('meta').setAttribute('content', 'width=device-width')", "400 800 | 400 800 1 | 400 400" },
        .{ "document.querySelector('meta').name = 'other'; document.querySelector('meta').content = 'width=600'", "400 800 | 400 800 1 | 400 400" },
        .{ "document.querySelector('meta').name = 'viewport'", "600 1200 | 600 1200 0.667 | 600 600" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step[0]});
        try tab.run(step[0]);
        try tab.expect(step[1], sizes);
    }
    try emulate(tab, 800, 400, true);
    try tab.expect("600 300 | 600 300 1.333 | 600 600", sizes);
    try emulate(tab, 800, 400, false);
    try tab.expect("800 400 | 800 400 1 | 700 800", sizes);
    try emulate(tab, 400, 800, true);
    try tab.expect("600 1200 | 600 1200 0.667 | 600 600", sizes);
    // Another document has its own tag, and the first one, which the back/forward cache kept, has its own again.
    try tab.go("/none");
    try tab.expect("980 1960 | 980 1960 0.408 | 980 980", sizes);
    _ = try tab.ask("Runtime.evaluate", .{ .expression = "history.back()" });
    const waiting: give_up.Deadline = .default();
    while (true) {
        // (Asked of whichever document is there: none answers while the one takes the place of the other.)
        const answer = try tab.ask("Runtime.evaluate", .{ .expression = "document.querySelector('meta') ? " ++ sizes ++ " : ''", .returnByValue = true });
        const said = cdp.stringAt(answer, "result.result.value") orelse "";
        if (std.mem.eql(u8, said, "600 1200 | 600 1200 0.667 | 600 600")) break;
        if (!waiting.on("the page that history has kept")) {
            std.debug.print("back: {s}\n", .{said});
            return error.TestUnexpectedResult;
        }
    }
    _ = try tab.ok("Emulation.clearDeviceMetricsOverride", .{});
    try tab.expect("1 false", "[visualViewport.scale, innerWidth === 600].join(' ')");
}

test "evt657 phone: a script hears of the width that a tag brings, a frame has its own, and a click reaches the place that DevTools tells" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try emulate(tab, 400, 800, true);
    try tab.go("/watch");
    try tab.expect("before 980,after 400", "said.slice(0, 2).join()");
    // The media query that was asked at 980 pixels hears of 400. Whether there is a `resize` hangs on whether the page was drawn before
    // its tag came (CSSOM View 13.1: "since the last time these steps were run"); Chrome has one after any layout.
    try tab.expect("true", "new Promise((there) => { const look = () => said.includes('media 400') ? there(String(said.splice(0).slice(2).every((what) => what.endsWith(' 400')))) : setTimeout(look, 5); look(); })");
    try tab.run("document.querySelector('meta').content = 'width=1000'");
    try tab.expect("media 1000,resize 1000", "new Promise((there) => { const look = () => said.length > 1 ? there(said.splice(0).sort().join()) : setTimeout(look, 5); look(); })");

    // A frame's viewport is its container's box; its document's tag, or that it has none, is nothing to it.
    try tab.go("/frame");
    try tab.expect("600 300 200 1", "((f) => [innerWidth, f.innerWidth, f.innerHeight, f.visualViewport.scale].join(' '))(frames[0])");

    try tab.go("/none");
    const metrics = try tab.ok("Page.getLayoutMetrics", .{});
    try testing.expectEqual(980, cdp.at(metrics, "cssLayoutViewport.clientWidth").?.integer);
    try testing.expectEqual(1960, cdp.at(metrics, "cssLayoutViewport.clientHeight").?.integer);
    try testing.expectApproxEqAbs(0.408, cdp.at(metrics, "cssVisualViewport.scale").?.float, 0.001);
    try tab.go("/600at1");
    const zoomed = try tab.ok("Page.getLayoutMetrics", .{});
    try testing.expectEqual(600, cdp.at(zoomed, "cssLayoutViewport.clientWidth").?.integer);
    const visual = cdp.at(zoomed, "cssVisualViewport.clientWidth").?;
    try testing.expectEqual(400, switch (visual) {
        .integer => |v| @as(f64, @floatFromInt(v)),
        .float => |v| v,
        else => return error.NoNumber,
    });

    // The place of the link is in the page's own pixels, and so are those of a click.
    try tab.go("/none");
    const link = cdp.stringAt(try tab.ok("Runtime.evaluate", .{ .expression = "document.querySelector('#link')" }), "result.objectId").?;
    const quad = cdp.at(try tab.ok("DOM.getContentQuads", .{ .objectId = link }), "quads").?.array.items[0].array.items;
    const x = number(quad[0]) + 40;
    const y = number(quad[1]) + 20;
    try testing.expectEqual(340, x);
    try testing.expectEqual(520, y);
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = x, .y = y, .button = "left", .clickCount = 1 });
    try tab.expect("true", "String(pressed)");
}

fn number(value: std.json.Value) f64 {
    return switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => std.math.nan(f64),
    };
}
