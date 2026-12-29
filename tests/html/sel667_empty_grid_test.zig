//! A grid with size containment, or `container-type`, is as large as if nothing were in it (CSS Contain 2 3.2): that is as large as the tracks that it has all the same (GitHub #1488). It was 0 wide
//! in a flex container, a float or a table, and what is in it stood over what came after it.
//!
//! The rows are in sel667_empty_grid.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_empty_grid.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

/// As in Chrome 160 and Safari 27.3 (which lets the items of a `1fr` or an `auto` column make it wider under `inline-size`). Firefox 162 has 0 for each side that is contained.
fn rows() !void {
    try answers("emptyGrids()",
        \\50x50 50x83
        \\100x100 100x100
        \\50x50 50x83
        \\60x60 60x99
        \\50x50 50x50
        \\50x50 50x116
        \\20x20 20x99
        \\0x0 0x99
        \\60x60 60x126
        \\60x60 60x60
        \\50x50 50x116
        \\0x0 0x116
        \\80x80 80x80
        \\0x0 0x99
        \\60x60 60x60
        \\40x40 40x40
        \\70x70 70x70
        \\50x50 50x116
        \\0x0 0x116
        \\150x150 150x150
        \\200x200 200x200
        \\170x170 170x170
        \\62x62 62x128
        \\200x40 200x40
        \\50x200 50x200
        \\12x13 12x116
        \\0x0 0x66
        \\30x32 30x32
        \\3x3 3x69
        \\27x11 27x44
        \\25x50 25x50
        \\65x50 65x50
        \\65x65 65x65
        \\65x65 65x65
        \\100x90 100x90
    );
}

test "a grid that is sized as if nothing were in it is as large as its own tracks" {
    try helpers.onFreshThread(rows);
}

/// As in both, but for the item of a column, which has no height in Chrome: there its automatic minimum is that of its contents (CSS Flexbox 1 4.5).
fn places() !void {
    try answers("places()",
        \\54x44
        \\54x44
        \\54x44
        \\500x44
        \\44x54
        \\121x54
        \\54x44 in 500x44
        \\54x44 in 500x44
        \\54x44 in 54x44
        \\54x44 in 54x44
        \\54x44
        \\131x77
        \\114 114 114 0 0 18
    );
}

test "it is so in a float, on a line, in a cell and in other grids, and after its tracks changed" {
    try helpers.onFreshThread(places);
}
