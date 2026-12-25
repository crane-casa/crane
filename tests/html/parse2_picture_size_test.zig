//! The natural size of a picture, which a layout sizes an <img> by: its header's over the density that srcset chose it for (HTML 4.8.4.3,
//! "density-corrected natural width and height"; GitHub #1320), with nothing of it decoded (GitHub #1193); and a drawing that says no size of its own
//! has its viewBox's ratio alone, or nothing (GitHub #1277).
//!
//! The rows are Chrome 160's and Firefox 162's, which agree (wpt-results/lanes/parse2/evidence/svg-viewbox-sizes-chrome-firefox-crane.txt,
//! picture-density-chrome-firefox-crane.txt).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { []const u8, []const u8 };

/// `V` is a drawing with a viewBox of 200 by 100 and no size, `N` one with neither, `W` one with that viewBox and a width of 80, `P` a picture
/// of 4 by 2 pixels, `C` the beginning of it: the header, and less than its pixels.
const rows = [_]Row{
    .{ "<img src=V>", "400 x 200" },
    .{ "text <img src=V> more", "400 x 200" },
    .{ "<img src=V style='display: block'>", "400 x 200" },
    .{ "<img src=V style='display: inline-block'>", "400 x 200" },
    .{ "<div style='display: inline-block'><img src=V></div>", "0 x 0" },
    .{ "<div style='float: left'><img src=V></div>", "0 x 0" },
    .{ "<img src=V style='float: left'>", "400 x 200" },
    .{ "<div style='position: relative; height: 300px'><img src=V style='position: absolute'></div>", "400 x 200" },
    .{ "<div style='position: relative; height: 300px'><img src=V style='position: absolute; left: 0; right: 0'></div>", "400 x 200" },
    .{ "<table cellpadding=0 cellspacing=0><td><img src=V></table>", "0 x 0" },
    .{ "<img src=V style='height: 50px'>", "100 x 50" },
    .{ "<img src=V style='width: 50%'>", "200 x 100" },
    .{ "<img src=V style='max-width: 100px'>", "100 x 50" },
    .{ "<img src=V style='max-height: 50px'>", "100 x 50" },
    .{ "<img src=V style='height: 100%'>", "400 x 200" },
    .{ "<img src=V style='padding: 10px'>", "400 x 210" },
    .{ "<span><img src=V></span>", "400 x 200" },
    .{ "<button style='padding: 0; border: 0'><img src=V></button>", "0 x 0" },
    .{ "<div style='width: 120px'><img src=V></div>", "120 x 60" },
    .{ "<img src=V style='margin: 0 20px'>", "360 x 180" },
    .{ "<img src=V width=60>", "60 x 30" },
    .{ "<img src=V style='aspect-ratio: 1'>", "400 x 400" },
    .{ "<img srcset='V 2x'>", "400 x 200" },
    .{ "<input type=image src=V>", "400 x 200" },
    .{ "<img src=N>", "300 x 150" },
    .{ "<img src=N style='width: 100px'>", "100 x 150" },
    .{ "<img src=W>", "80 x 40" },
    .{ "<img src=P>", "4 x 2" },
    .{ "<img srcset='P 2x'>", "2 x 1" },
    .{ "<img srcset='P 4w' sizes='16px'>", "16 x 8" },
    .{ "<img srcset='P 4w' sizes='2px' style='width: 8px'>", "8 x 4" },
    .{ "<img srcset='P 3x'>", "1.33 x 0.67" },
    .{ "<img srcset='P 0.5x'>", "8 x 4" },
    .{ "<picture><source srcset='P 2x'><img src=N></picture>", "2 x 1" },
    .{ "<img src=C>", "4 x 2" },
};

fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    for (rows) |row| {
        try markup.appendSlice(testing.allocator, "<section>");
        try markup.appendSlice(testing.allocator, row[0]);
        try markup.appendSlice(testing.allocator, "</section>");
    }
    const code = try std.fmt.allocPrint(testing.allocator,
        \\const drawing = (attributes) => 'data:image/svg+xml,' + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" ' + attributes + '><rect width="200" height="100"/></svg>');
        \\const files = {{ V: drawing('viewBox="0 0 200 100"'), N: drawing(''), W: drawing('width="80" viewBox="0 0 200 100"'), P: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==', C: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4' }};
        \\document.head.innerHTML = '<style>* {{ margin: 0 }} body {{ font: 10px/20px Ahem }} section {{ width: 400px; overflow: hidden }}</style>';
        \\document.body.innerHTML = `{s}`.replace(/(src=|srcset=')([VNWPC])/g, (all, name, file) => name === 'src=' ? 'src="' + files[file] + '"' : name + files[file]);
        \\const plain = n => Math.round(n * 100) / 100;
        \\globalThis.size = i => {{ const r = document.querySelectorAll('section')[i].querySelector('img, input').getBoundingClientRect(); return plain(r.width) + ' x ' + plain(r.height); }};
    , .{markup.items});
    defer testing.allocator.free(code);
    try page.run(code);
    try page.settle();
    var failures: usize = 0;
    for (rows, 0..) |row, i| {
        var buffer: [32]u8 = undefined;
        const got = try page.evaluate(try std.fmt.bufPrint(&buffer, "size({d})", .{i}));
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, row[1], got)) continue;
        failures += 1;
        std.debug.print("{s}: expected {s}, got {s}\n", .{ row[0], row[1], got });
    }
    try testing.expectEqual(0, failures);
    // The default size of a drawing is not the file's, and no density divides it.
    const natural = try page.evaluate("[...document.querySelectorAll('img')].filter(e => e.srcset).map(e => e.naturalWidth + 'x' + e.naturalHeight).join()");
    defer testing.allocator.free(natural);
    try testing.expectEqualStrings("300x150,2x1,16x8,2x1,1x0,8x4", natural);
    // Nothing was decoded for all this.
    const decodes = dom.image_decodes.of(page.browser.scope) orelse return error.NoDecodes;
    try testing.expectEqual(@as(u32, 0), decodes.probe.agent.load(.monotonic));
    try testing.expectEqual(@as(u32, 0), decodes.probe.thread.load(.monotonic));
}

test "a picture is laid out by its header, its density and its viewBox, and nothing is decoded for it" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(sizes);
}
