//! What a picture shows as :visited, and what a script sees of it, which is nothing (GitHub #2595; Selectors 4 8.2). What counts is Crane's own: the page itself, and what the same site has
//! shown in this tab (docs/deviations.md).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const events = @import("page_events.zig");
const cdp = @import("cdp_client.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const head = "<!doctype html><title>page</title><style>body { margin: 0 } a, b { position: absolute; left: 0; width: 20px; height: 20px; background: #0000ff; color: #0000ff } i { display: block; width: 20px; height: 20px } " ++
    "a:visited { background: #00ff00; color: #00ff00 }" ++
    ".only { background: none } .wide:visited { width: 60px; left: 30px } .order:visited { background: #00ff00 } .order:link { background: #ff0000 } .inner { background: none; color: #ff0000 } .inner:visited { background: none } " ++
    ".inner i { background: currentcolor } .before { background: none } .before::before { content: ''; display: block; width: 20px; height: 20px; background: #0000ff } .before:visited { background: none } " ++
    ".before:visited::before { background: #00ff00 } .half { background: rgb(0 0 255 / .5) } a:visited + b { background: #ff0000 } svg { position: absolute; left: 0 } " ++
    "svg a { position: static; fill: #0000ff } svg a:visited { fill: #00ff00 } :has(a:visited) { background: #ff0000 }</style>";

/// One of twenty pixels' height for each, and the color that a picture has of it.
const Row = struct { markup: []const u8, color: []const u8 };
const rows = [_]Row{
    .{ .markup = "<a href=\"\" ", .color = "00ff00" },
    .{ .markup = "<a href=\"/links\" ", .color = "00ff00" },
    .{ .markup = "<a href=\"#part\" ", .color = "0000ff" },
    .{ .markup = "<a href=\"/links?other\" ", .color = "0000ff" },
    .{ .markup = "<a href=\"/before\" ", .color = "00ff00" },
    .{ .markup = "<a href=\"/before#part\" ", .color = "0000ff" },
    .{ .markup = "<a href=\"/never\" ", .color = "0000ff" },
    .{ .markup = "<a class=other ", .color = "0000ff" },
    .{ .markup = "<a ", .color = "0000ff" },
    // The transparency is that of an unvisited link.
    .{ .markup = "<a href=\"\" class=only ", .color = "ffffff" },
    .{ .markup = "<a href=\"\" class=half ", .color = "7fff7f" },
    // A color alone is another: the link stays where it is.
    .{ .markup = "<a href=\"\" class=wide ", .color = "00ff00" },
    .{ .markup = "<a href=\"\" class=order ", .color = "00ff00" },
    .{ .markup = "<a href=\"\" class=before ", .color = "00ff00" },
};

const links = links: {
    @setEvalBranchQuota(20_000);
    var out: []const u8 = head;
    for (rows, 0..) |row, i| out = out ++ std.fmt.comptimePrint("{s}style=\"top: {d}px\"></a>", .{ row.markup, 20 * i });
    break :links out ++ std.fmt.comptimePrint("<a href='' class=inner style='top: {d}px'><i></i></a><b style='top: {d}px'></b><svg style='top: {d}px' width=20 height=20><a href=''><rect width=20 height=20 /></a></svg>", .{ 20 * rows.len, 20 * rows.len + 20, 20 * rows.len + 40 }) ++
        "<script>const other = document.querySelector('.other'); other.href = `http://localhost:${location.port}/other`;</script>";
};
const later = [_]Row{ .{ .markup = "", .color = "00ff00" }, .{ .markup = "", .color = "0000ff" }, .{ .markup = "", .color = "00ff00" } };

const site_pages = [_]events.Page{
    .{ "/before", "<!doctype html><title>before</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/links", links, "" },
};

/// The color that the window has in the middle of each row, and right of the links, where there is none.
fn expectRows(tab: Tab) !void {
    const answer = try tab.ok("Page.captureScreenshot", .{ .format = "png" });
    const data = cdp.stringAt(answer, "data") orelse return error.NoPicture;
    const decoder = std.base64.standard.Decoder;
    const file = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    defer testing.allocator.free(file);
    try decoder.decode(file, data);
    const decoded = try platform.decodeImage(testing.allocator, .from("image/png"), .from(file), .{ .max_dimension = 1 << 13, .max_pixels = 1 << 24 });
    defer testing.allocator.free(decoded.pixels.slice());
    var failed: usize = 0;
    for (rows ++ later, 0..) |row, i| for ([_]usize{ 10, 40 }, [_][]const u8{ row.color, "ffffff" }) |x, want| {
        const at = decoded.pixels.slice()[((20 * i + 10) * decoded.width + x) * 4 ..][0..3];
        var said: [6]u8 = undefined;
        const is = try std.fmt.bufPrint(&said, "{x:0>2}{x:0>2}{x:0>2}", .{ at[0], at[1], at[2] });
        if (std.mem.eql(u8, want, is)) continue;
        std.debug.print("row {d}, {s}>, at {d}: {s}, not {s}\n", .{ i, row.markup, x, is, want });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

test "a link to the page itself, and to one that its site has shown in this tab, is seen as visited, and no script can tell (GitHub #2595)" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &site_pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        _ = try tab.ok("Emulation.setDeviceMetricsOverride", .{ .width = 100, .height = 400, .deviceScaleFactor = 1, .mobile = false });
        try tab.go("/before");
        try tab.goOn(try tab.format("http://localhost:{d}/other", .{fx.site.listener.port()}));
        try tab.goOn("/links");
        const asked = "JSON.stringify([...document.querySelectorAll('a')].map((a) => [a.matches(':visited'), a.matches(':link'), getComputedStyle(a).backgroundColor, getComputedStyle(a).color, " ++
            "getComputedStyle(a).fill, getComputedStyle(a, '::before').backgroundColor, a.offsetWidth, a.offsetLeft]).concat([document.querySelectorAll(':visited').length, " ++
            "getComputedStyle(document.querySelector('b')).backgroundColor, getComputedStyle(document.querySelector('i')).backgroundColor, getComputedStyle(document.body).backgroundColor]))";
        const before = try tab.says(asked);
        errdefer std.debug.print("script saw {s}\n", .{before});
        try testing.expect(std.mem.find(u8, before, "rgb(0, 255, 0)") == null);
        try testing.expect(std.mem.startsWith(u8, before, "[[false,true,\"rgb(0, 0, 255)\""));
        try expectRows(tab);
        try testing.expectEqualStrings(before, try tab.says(asked));
        // The page is another one by its address alone, and its links lead elsewhere.
        try tab.run("history.pushState(null, '', '/links?other')");
        try tab.expect("true", "document.querySelector('a').href.endsWith('/links?other')");
        const answer = try tab.ok("Page.printToPDF", .{});
        try testing.expect(cdp.stringAt(answer, "data") != null);
    }
}
