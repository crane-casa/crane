//! A ratio that is 0 or infinite as a number of 32 bits is as good as not said (GitHub #2340; CSS Values 4 5.7, "degenerate ratio", CSS Sizing 4 4.1). In Chrome 159 and Firefox 162 all of these are so;
//! Safari 27.3 has the `viewBox` and the block 33,554,432 px high. A drawing whose ratio is no such number, but whose height by it is longer than any length, is as high as the longest: each has its own.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn exercise() !void {
    // (Where nobody lays a page out nothing has a height.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.sizeOf = (html) => { document.body.innerHTML = html; const r = p.getBoundingClientRect(); return [r.width, r.height, getComputedStyle(p).height, (scrollTo(0, 1e9), scrollY < 34e6)].join(' '); };
    );
    const Row = struct { []const u8, []const u8 };
    for ([_]Row{
        .{ "<svg id=p style='aspect-ratio:1e-320;max-width:107px'></svg>", "107 150 150px true" },
        .{ "<svg id=p style='aspect-ratio:1e-30/1e30;max-width:107px'></svg>", "107 150 150px true" },
        .{ "<svg id=p style='aspect-ratio:1e-320;min-width:107px'></svg>", "300 150 150px true" },
        .{ "<svg id=p viewBox='0 0 1e-30 1e30' style='max-width:107px'></svg>", "107 150 150px true" },
        .{ "<div id=p style='aspect-ratio:1e-310;width:100px'></div>", "100 0 0px true" },
        .{ "<svg id=p style='aspect-ratio:1e-20;max-width:107px'></svg>", "107 33554432 33554432px true" },
    }) |row| {
        const html, const wanted = row;
        const ask = try std.fmt.allocPrint(testing.allocator, "sizeOf(`{s}`)", .{html});
        defer testing.allocator.free(ask);
        const said = try page.evaluate(ask);
        defer testing.allocator.free(said);
        errdefer std.debug.print("{s}\n", .{html});
        try testing.expectEqualStrings(wanted, said);
    }
}

test "a ratio that is 0 or infinite as a number of 32 bits is none, and no drawing is without an end" {
    try helpers.onFreshThread(exercise);
}
