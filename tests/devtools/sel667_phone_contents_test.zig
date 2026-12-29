//! A phone shows a page whose viewport tag says no scale as small as makes all of its width fit, and that is the width of its contents where they are wider than what the page is laid out at
//! (GitHub #2245). Crane had shown such a page from its left edge, as wide as the layout viewport, and cut off the rest.
//!
//! The numbers are those of Chrome for Testing 160.0.8195.19 on a device of 390 by 844 (wpt-results/lanes/sel667/t2245). Firefox and Safari emulate no phone on a desktop. `innerWidth` is another
//! matter: Crane has the layout viewport's there, which CSSOM View 4 says (html/window/viewport_tag.zig).
const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

fn page(comptime tag: ?[]const u8, comptime width: []const u8, comptime more: []const u8) []const u8 {
    return "<!doctype html>" ++ (if (tag) |content| "<meta name=viewport content='" ++ content ++ "'>" else "") ++ "<style>body { margin: 0 }" ++ more ++ "</style><div id=w style='width: " ++ width ++ "px; height: 20px'></div>";
}

const pages = [_]events.Page{
    .{ "/beside", page("width=device-width", "1265", ""), "" },
    .{ "/hidden", page("width=device-width", "1265", "html { overflow-x: hidden }"), "" },
    .{ "/left", page("width=device-width", "300", "#w { position: absolute; left: -300px }"), "" },
    .{ "/scale", page("width=device-width, initial-scale=1", "1265", ""), "" },
    .{ "/least", page("width=device-width, minimum-scale=1", "1265", ""), "" },
    .{ "/fixed", page("width=device-width, user-scalable=no", "1265", ""), "" },
    .{ "/none", page(null, "1001", ""), "" },
    .{ "/narrow", page(null, "500", ""), "" },
    .{ "/600", page("width=600", "800", ""), "" },
};

/// The scale and the visual viewport's width: when the page is there; with contents of 2,000 px, of 200 px, and again as at first; and how often the visual viewport and the window said that they
/// had changed.
const Row = struct { []const u8, []const u8 };
const rows = [_]Row{
    .{ "/beside", "0.308 1265 | 0.25 1560 | 1 390 | 0.308 1265 | 3 0" },
    .{ "/hidden", "0.308 1265 | 0.25 1560 | 1 390 | 0.308 1265 | 3 0" },
    // (What nobody can scroll to counts for nothing.)
    .{ "/left", "1 390 | 0.25 1560 | 1 390 | 1 390 | 2 0" },
    .{ "/scale", "1 390 | 1 390 | 1 390 | 1 390 | 0 0" },
    .{ "/least", "1 390 | 1 390 | 1 390 | 1 390 | 0 0" },
    .{ "/fixed", "1 390 | 1 390 | 1 390 | 1 390 | 0 0" },
    .{ "/none", "0.39 1001 | 0.25 1560 | 0.398 980 | 0.39 1001 | 3 0" },
    .{ "/narrow", "0.398 980 | 0.25 1560 | 0.398 980 | 0.398 980 | 2 0" },
    .{ "/600", "0.488 800 | 0.25 1560 | 0.65 600 | 0.488 800 | 3 0" },
};

/// (Three frames: one lays the page out, the next tells of its new scale, and nothing comes behind that.)
const steps =
    \\(async () => {
    \\  const frames = async () => { for (let i = 0; i < 3; i++) await new Promise(requestAnimationFrame); }, heard = [0, 0], out = [];
    \\  const say = () => out.push(Math.round(visualViewport.scale * 1000) / 1000 + ' ' + Math.round(visualViewport.width)), first = w.style.width;
    \\  await frames(); say();
    \\  visualViewport.addEventListener('resize', () => heard[0]++); addEventListener('resize', () => heard[1]++);
    \\  for (const width of ['2000px', '200px', first]) { w.style.width = width; await frames(); say(); }
    \\  return out.join(' | ') + ' | ' + heard.join(' ');
    \\})()
;

test "a phone shows all of a page's width where its viewport tag says no scale" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Emulation.setDeviceMetricsOverride", .{ .width = 390, .height = 844, .deviceScaleFactor = 2, .mobile = true });
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try tab.go(row[0]);
        try tab.expect(row[1], steps);
    }
}
