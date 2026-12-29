//! Boxes in columns, through the whole browser: what the style says of columns and of the breaks between them, the client rectangles of a box in several,
//! hits and sizes there, and the same after a change of what is in them (CSS Multi-column Layout 1, CSS Fragmentation 3; GitHub #1372). Where a column ends is
//! asked in full in src/platform/kit/html_layout/columns_test.zig.
//!
//! The rows are in flex512_columns.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime question: []const u8, comptime wanted: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_columns.js"));
    const answer = try page.evaluate(question);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(wanted, answer);
}

fn columns() !void {
    try check("columns()", "ok");
}

// (Chrome 160. Firefox 162 has the size of the first piece for `clientHeight`, `scrollHeight` and `getComputedStyle().height`, and Safari 27.3 the size in one
// column for `offsetWidth` and `offsetHeight`; all else is the same in the three: docs/deviations.md.)
fn asked() !void {
    try check("columnsAsked()",
        \\b 0 30 320 40 100 60 100 60
        \\d 220 10 320 40 100 90 100 90
        \\c 100 50 320 40 320 40 540 40
        \\at a b c b b d d
        \\style 60px 100px 3 10px
        \\lines 0/2 | 1/0 1/1
        \\range 0/1 0/2 0/2 0/2 1/0 1/1 1/0 1/1 1/2, lines 0 to 3
        \\around d 220 0 320 40
        \\b 110 10 210 40 100 60 100 60
        \\c 100 50 320 40 320 40 650 40
        \\d 110 10 320 40 100 90 100 90
        \\rects 3
        \\d 330 10 980 40 320 90 320 90
        \\rects 3
        \\c 100 50 320 40 320 40 1310 40
        \\d 0 50 320 90 320 90 320 90
        \\c 100 50 320 40 320 40 320 140
    );
}

// (Chrome 160 and Firefox 162. Safari 27.3 the same, but that it does not scroll to a box in another column that is focused.)
fn turned() !void {
    try check("columnsTurned()",
        \\sizes 300 2860 100 100
        \\to 17: 960,0 shows 15
        \\to the third: 640,0 shows 10
        \\to the last: 2560,0 shows 40
        \\as far as it goes: 2560,0 shows 40
        \\to 3: 0,0 shows 0
        \\no focus: 0,0 shows 0
        \\focus of 22: 1280,0 shows 20
        \\22 is higher: 1280,0 shows 20
        \\22 0,40,300,45 offset 1280,40
        \\a narrower one: 1280,0 shows 20
        \\sizes 260 2500
    );
}

// (The rectangles are Chrome 160's. What is at a point it looks for with each piece about a point of its own, as Firefox 162 does and says for the rectangles
// too: `c div c` for the second to the fourth here. Safari 27.3 moves the box in one column and parts what comes of that. See docs/deviations.md.)
fn moved() !void {
    try check("columnsMoved()",
        \\scale(.5): m 50,90,100,20 + 150,60,100,40 | n 50,90,100,20 + 150,60,100,15 | o 150,75,100,25
        \\the same after 200 120
        \\translate(10%, 10%): m 20,72,200,40 + 220,12,200,80 | n 20,72,200,40 + 220,12,200,30 | o 220,42,200,50
        \\the same after 200 120
        \\rotate(90deg): m 120,20,40,200 + 140,220,80,200 | n 120,20,40,200 + 190,220,30,200 | o 140,220,50,200
        \\the same after 200 120
        \\from its corner: m 0,60,100,20 + 100,30,100,40 | n 0,60,100,20 + 100,30,100,15 | o 100,45,100,25
        \\at n c n o c
        \\n is less high: m 0,60,100,20 + 100,30,100,25 | n 0,60,100,15 | o 100,30,100,25
    );
}

test "a box in a multi-column container has a client rectangle in each column that it is in, by the style of both" {
    try helpers.onFreshThread(columns);
}

test "a box in several columns: its sizes, what is hit in each, and where all of it is after a change" {
    try helpers.onFreshThread(asked);
}

test "a transformed box in several columns is moved as one, whatever was asked of it before" {
    try helpers.onFreshThread(moved);
}

test "a book that is read a page at a time: columns as wide as the box, which is scrolled from one to the next" {
    try helpers.onFreshThread(turned);
}

// (Chrome 160, but for the last row: it has `3 / 1em` there, which says nothing of the `nowrap` that is said too. A shorthand that cannot say all that is said is
// serialized as nothing, CSSOM 6.7.2. Firefox 162 and Safari 27.3 know neither property, and have the three in one column, 150 high.)
fn below() !void {
    try check("columnsBelow()",
        \\as it comes: 110 | 0,60,100,25 + 100,60,100,25 | d | auto
        \\nowrap: 50 | 200,0,100,50 | none | nowrap
        \\columns again: 110 | 0,60,100,25 + 100,60,100,25 | d | auto
        \\a gap of 20: 120 | 0,70,100,25 + 100,70,100,25 | null | auto
        \\columns of 30: 130 | 100,60,100,20 + 0,100,100,15 + 100,100,100,15 | d | auto
        \\of no height: 75 | 100,25,100,50 | d | auto
        \\the box has one: 50 | 200,0,100,50 | none | auto
        \\wrap: 50 | 0,70,100,25 + 100,70,100,25 | none | wrap
        \\a height alone: 220 | 0,120,200,20 + 0,160,200,30 | null | auto
        \\true true false true
        \\3 / 1em ; auto
        \\ ; nowrap
    );
}

test "columns that have no room beside the others stand in a row below them, and what is said of that is another thing by script (GitHub #1602)" {
    try helpers.onFreshThread(below);
}
