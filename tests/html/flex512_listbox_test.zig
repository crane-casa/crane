//! The rows of a list box, through the whole browser: where they are and how large they make the box, what is at a point, how it scrolls, and which of them a
//! script's choice brings into view (HTML 15.5.16; GitHub #1403). What the box is made of is asked in full in
//! src/platform/kit/html_layout/list_box_test.zig, and what a mouse does in tests/devtools.
//!
//! The rows are in flex512_listbox.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime question: []const u8, comptime wanted: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_listbox.js"));
    const answer = try page.evaluate(question);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(wanted, answer);
}

// (Chrome 160 has the same, but for how high an `<hr>` is. In Firefox 162 a row is 3 px higher, with 1 px more above the first and below the last, and the
// borders are of 2 px; in Safari 27.3 a row is a line of the select's font, a hidden option has one too, and a box among the options is none.)
fn rows() !void {
    try check("listBoxRows()",
        \\s 0,0,120,41 | a 1,1,118,13 | b 1,14,118,13 | c 1,27,118,13
        \\s 0,0,120,28 | a 1,1,118,13 | b 1,14,118,13 | c 1,27,118,13
        \\s 0,0,120,54 | a 1,1,118,13
        \\s 0,0,120,67 | g 1,1,118,39 | a 1,14,118,13 | b 1,27,118,13 | c 1,40,118,13
        \\s 0,0,120,41 | a 1,1,118,13 | b none | c 1,14,118,13
        \\s 0,0,120,41 | a 1,1,118,13 | x 1,26,118,23 | b 1,36,118,13
        \\s 0,0,120,41 | k none | a 1,1,118,13
        \\s 0,0,120,36 | a 5,5,110,13 | b 5,18,110,13 | c 5,31,110,13
        \\s 0,0,120,66 | a 1,1,118,32 | b 1,33,118,13
        \\s 0,0,120,41 | a 1,1,118,13 | b 1,14,118,13 | c 1,27,118,13
        \\s 0,0,120,41 | a 1,1,118,13 | g 1,14,118,26 | b 1,27,118,13
        \\s 200,0,120,41 | a 201,1,118,13 | b 201,14,118,13 | c 201,27,118,13
    );
}

// (The widest label, its padding, the borders and 15 px for a scrollbar, as the text says and as Chrome has it where its scrollbars are seen. The browsers were
// asked where they lie over the contents: Chrome 160 has 15 px less for the first four there, and Firefox 162 and Safari 27.3 have none of them either.)
fn widths() !void {
    try check("listBoxWidths()", "71x41 17x35 69x41 17x24 57x68");
}

// (Chrome 160. Firefox 162 the same with rows of 16 px, and no innerText of an option in a group; Safari 27.3 has no offsets for an option.)
fn asked() !void {
    try check("listBoxAsked()",
        \\sizes 118x65 118x78 120x67, an option 1,27,118,13 in div
        \\rendered a true, g true, b true, o false, p false, q false
        \\at a a g b s html
        \\style hidden scroll nowrap text-bottom | block 0px 2px 1px 12px 114px 12px | 20px 400 | 700 26px
        \\text ["one\ntwo\nthree\nfour\nfive","two","two"]
    );
}

// (Chrome 160, which does not scroll any more with `overflow: visible`: Firefox 162 and Safari 27.3 do.)
fn scrolled() !void {
    try check("listBoxScrolled()",
        \\sizes 52 260
        \\at first: 0 0, 66, at the first row option 0
        \\scrollTop = 26: 26 0, 40, at the first row option 2
        \\... = 10000: 208 0, -142, at the first row option 16
        \\... = -4: 0 0, 66, at the first row option 0
        \\scrollLeft = 9: 0 0, 66, at the first row option 0
        \\scrollBy(0, 13): 13 0, 53, at the first row option 1
        \\15 into view: 156 0, -90, at the first row option 12
        \\2 into view: 26 0, 40, at the first row option 2
        \\overflow: visible, scrollTop = 39: 39 0, 27, at the first row option 3
        \\size = 18: 26 0, 40, at the first row option 2
    );
}

// (Chrome 160's, but for two. In a list of many choices an option that comes chosen has the box go back to the first that is chosen there: in Firefox 162 and
// Safari 27.3 it stays where the user has it. And after a reset of the form the chosen option is in view in Firefox alone.)
fn chosen() !void {
    try check("straight(listBoxChosen())",
        \\size=4
        \\12 chosen in the page: 9
        \\3, 7 and 12: 9
        \\selectedIndex = 18, 17, 3, -1, 0: 0 15 15 3 3 0
        \\value = option 9, none: 0 6 6
        \\selected = true of 15, then of 16: 0 12 13
        \\scrolled to 10, selected = true of the chosen 2, selectedIndex = 2: 0 10 10 2
        \\scrolled to 10, one comes at the end, and one that is chosen: 0 10 10 18
        \\scrolled to 10, a class, a width, hidden, shown: 0 10 10 10 0 10
        \\scrolled to 10, taken out, put back: 12 10 0 0
        \\hidden, 15 chosen, shown: 0 0 0 0
        \\scrolled to 10, focus(): 0 10 10
        \\2 chosen, the form reset to 15: 12 2 0 12
        \\size=4 multiple
        \\12 chosen in the page: 9
        \\3, 7 and 12: 0
        \\selectedIndex = 18, 17, 3, -1, 0: 0 15 15 3 3 0
        \\value = option 9, none: 0 6 6
        \\selected = true of 15, then of 16: 0 12 12
        \\scrolled to 10, selected = true of the chosen 2, selectedIndex = 2: 0 10 10 2
        \\scrolled to 10, one comes at the end, and one that is chosen: 0 10 10 10
        \\scrolled to 10, a class, a width, hidden, shown: 0 10 10 10 0 10
        \\scrolled to 10, taken out, put back: 12 10 0 0
        \\hidden, 15 chosen, shown: 0 0 0 0
        \\scrolled to 10, focus(): 0 10 10
        \\2 chosen, the form reset to 15: 12 2 0 12
    );
}

fn changes() !void {
    try check("listBoxChanges()",
        \\at first: s 0,0,120,54 | a 1,1,118,13 | b 1,14,118,13 | c 1,27,118,13
        \\a label: s 0,0,120,54 | a 1,1,118,13 | b 1,14,118,13 | c 1,27,118,13
        \\no text: s 0,0,120,54 | a 1,1,118,13 | b 1,14,118,13 | c 1,27,118,13
        \\b hidden: s 0,0,120,54 | a 1,1,118,13 | b none | c 1,14,118,13
        \\an empty group: s 0,0,120,54 | g 1,1,118,13 | a 1,14,118,13 | b 1,27,118,13 | c 1,40,118,13
        \\b in it: s 0,0,120,54 | g 1,1,118,26 | b 1,14,118,13 | a 1,27,118,13 | c 1,40,118,13
        \\c before that: s 0,0,120,54 | g 1,1,118,39 | c 1,14,118,13 | b 1,27,118,13 | a 1,40,118,13
        \\no label: s 0,0,120,54 | g 1,1,118,39 | c 1,14,118,13 | b 1,27,118,13 | a 1,40,118,13
        \\b out of it: s 0,0,120,54 | g 1,1,118,26 | c 1,14,118,13 | a 1,27,118,13 | b 1,40,118,13
        \\a legend: s 0,0,120,54 | g 1,1,118,13 | d 1,1,118,13 | c 1,1,118,13 | a 1,14,118,13 | b 1,27,118,13
        \\none: s 0,0,120,54 | g 1,1,118,26 | d 1,14,118,13 | c 1,14,118,13 | a 1,27,118,13 | b 1,40,118,13
        \\no group: s 0,0,120,54 | c 1,1,118,13 | a 1,14,118,13 | b 1,27,118,13
        \\text: s 0,0,120,54 | c 1,1,118,13 | a 1,14,118,13 | b 1,27,118,13
        \\c is higher: s 0,0,120,86 | c 1,1,118,21 | a 1,22,118,13 | b 1,35,118,13
        \\two rows: s 0,0,120,44 | c 1,1,118,21 | a 1,22,118,13 | b 1,35,118,13
        \\a drop-down box: s 0,0,120,14 | c none | a none | b none
        \\a popup of many: s 0,0,120,14 | c none | a none | b none
        \\two rows again: s 0,0,120,44 | c 1,1,118,21 | a 1,22,118,13 | b 1,35,118,13
        \\c is gone: s 0,0,120,28 | a 1,1,118,13 | b 1,14,118,13
        \\nothing: s 0,0,120,24
    );
}

// (HTML 4.10.7, 4.10.21.)
fn oneByOne() !void {
    try check("listBoxOneByOne()",
        \\at first: 4, there, valid
        \\4 let go of: none, missing, invalid
        \\1, which was not chosen: none, missing, invalid
        \\all chosen: 0 1 2 3 4 5, there, valid
        \\the first five let go of: 5, there, valid
        \\0 at the end: 4, there, valid
        \\5 taken out: none, missing, invalid
        \\0 chosen: 4, there, valid
        \\one that comes chosen: 5, there, valid
        \\one choice: 5, there, valid
    );
}

test "the options of a list box and its groups have a row each, and the box is as high as its size says" {
    try helpers.onFreshThread(rows);
}

test "a list box is as wide as its widest row" {
    try helpers.onFreshThread(widths);
}

test "what a script reads of a list box, its options and its groups, and what is at a point" {
    try helpers.onFreshThread(asked);
}

test "a list box scrolls its rows" {
    try helpers.onFreshThread(scrolled);
}

test "a list box shows the option that the page has chosen" {
    try helpers.onFreshThread(chosen);
}

test "a list box after each change is what it is made anew" {
    try helpers.onFreshThread(changes);
}

test "a list of many choices knows whether one is chosen, however its options were let go of" {
    try helpers.onFreshThread(oneByOne);
}
