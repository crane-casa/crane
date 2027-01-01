//! What is seen of a view transition from page to page (GitHub #2505, #2506): the picture of the old page's element goes over to the new page, with the images that it shows, and is there when the old page
//! is gone.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const events = @import("page_events.zig");
const cdp = @import("cdp_client.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const rule = "<!doctype html><title>page</title><style>@view-transition { navigation: auto } body { margin: 0 } :root { view-transition-name: none } #a { view-transition-name: a; width: 100px; height: 100px } ";

const site_pages = [_]events.Page{
    .{ "/from", rule ++ "#a { background: #ff0000 } canvas, img { float: left; width: 50px; height: 50px }</style><div id=a><canvas id=c width=1 height=1></canvas><img src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='50' height='50'><rect fill='lime' width='50' height='50'/></svg>\"></div>" ++
        "<script>const on = c.getContext('2d'); on.fillStyle = '#0000ff'; on.fillRect(0, 0, 1, 1); globalThis.go = () => requestAnimationFrame(() => requestAnimationFrame(() => { location.href = '/to'; }));</script>", "" },
    .{ "/to", rule ++ "body { background: #ffff00 } #a { background: #ff00ff; margin-left: 200px } ::view-transition-group(a) { animation-play-state: paused } ::view-transition-old(a) { animation: none; opacity: 1 } ::view-transition-new(a) { animation: none; opacity: 0 }</style>" ++
        "<script>addEventListener('pagereveal', (e) => { globalThis.shown = e.viewTransition ? e.viewTransition.ready.then(() => 'shown', String) : Promise.resolve('no transition'); });</script><div id=a></div>", "" },
};

/// The colors of the tab's window at `points`, as `rrggbb`, with a space between them.
fn expectColors(tab: Tab, points: []const [2]usize, want: []const u8) !void {
    const answer = try tab.ok("Page.captureScreenshot", .{ .format = "png" });
    const data = cdp.stringAt(answer, "data") orelse return error.NoPicture;
    const decoder = std.base64.standard.Decoder;
    const file = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    defer testing.allocator.free(file);
    try decoder.decode(file, data);
    const decoded = try platform.decodeImage(testing.allocator, .from("image/png"), .from(file), .{ .max_dimension = 1 << 13, .max_pixels = 1 << 24 });
    defer testing.allocator.free(decoded.pixels.slice());
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    for (points, 0..) |point, i| {
        const at = decoded.pixels.slice()[(point[1] * decoded.width + point[0]) * 4 ..][0..3];
        try out.print(testing.allocator, "{s}{x:0>2}{x:0>2}{x:0>2}", .{ if (i == 0) "" else " ", at[0], at[1], at[2] });
    }
    try testing.expectEqualStrings(want, out.items);
}

test "a view transition from page to page shows what the old page looked like (GitHub #2506)" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &site_pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        _ = try tab.ok("Emulation.setDeviceMetricsOverride", .{ .width = 400, .height = 300, .deviceScaleFactor = 1, .mobile = false });
        try tab.go("/from");
        try tab.run("go()");
        const wait = "new Promise((done) => { const ask = () => globalThis.shown ? shown.then(done) : setTimeout(ask, 10); ask(); })";
        // (The page that is asked may go meanwhile.)
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on("the new page")) {
            const answer = try tab.ask("Runtime.evaluate", .{ .expression = wait, .awaitPromise = true, .returnByValue = true });
            try testing.expectEqualStrings("shown", cdp.stringAt(answer, "result.result.value") orelse continue);
            break;
        }
        // The old one, in its old place, and the new page around it.
        try expectColors(tab, &.{ .{ 25, 25 }, .{ 75, 25 }, .{ 25, 75 }, .{ 250, 50 }, .{ 300, 200 } }, "0000ff 00ff00 ff0000 ffff00 ffff00");
        try tab.run("document.activeViewTransition.skipTransition()");
        try expectColors(tab, &.{ .{ 25, 25 }, .{ 250, 50 } }, "ffff00 ff00ff");
    }
}
