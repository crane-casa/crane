//! The content of a foreignObject is laid out in its rectangle, in the units of the drawing (SVG 2 12.1; GitHub #1117): nothing in one had a box, so no client
//! could read where a diagram's labels and buttons are, or click them.
//!
//! The rows are in sel667_foreign_objects.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_foreign_objects.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("foreignObjects()", "ok");
}

test "what is in a foreignObject is where the drawing puts it, is clipped by it, and is hit between the shapes before it and behind it" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers("foreignSteps()",
        \\first: 10 25 100 20 (100 20) hit
        \\x: 30 25 100 20 (100 20) hit
        \\width: 30 25 50 20 (50 20) hit
        \\in it: 30 30 50 20 (50 20) hit
        \\g: 65 65 100 40 (50 20) hit
        \\viewBox: 32.5 32.5 50 20 (50 20) hit
        \\svg: 65 65 100 40 (50 20) hit
        \\hidden: 0 0 0 0 (0 0) no
        \\shown: 65 65 100 40 (50 20) hit
        \\css: 40 30 50 20 (50 20) hit
        \\no css: 65 65 100 40 (50 20) hit
        \\rule: 70 30 50 20 (50 20) hit
        \\no rule: 65 65 100 40 (50 20) hit
        \\percent: 65 65 200 40 (100 20) hit
        \\css width: 65 65 120 40 (60 20) hit
        \\text before: 65 101 120 40 (60 20) hit
        \\text gone: 65 65 120 40 (60 20) hit
        \\one more: 65 65 120 40 (60 20) no
        \\it is gone: 65 65 120 40 (60 20) hit
        \\elsewhere: 330 30 60 20 (60 20) hit
        \\in defs: 0 0 0 0 (0 0) no
        \\back: 65 65 120 40 (60 20) hit
        \\in a frame of its own: 85 65 120 40 (60 20) hit
        \\no box: 0 0 0 0 (0 0) no
        \\a box: 85 65 120 40 (60 20) hit
        \\animated: 100 30 60 20 (60 20) hit
        \\later: 125 30 60 20 (60 20) hit
        \\over: 85 65 120 40 (60 20) hit
        \\letters: 85 65 120 60 (60 30) hit
        \\smaller ones: 85 65 120 40 (60 20) hit
        \\of the svg: 85 65 120 48 (60 24) hit
        \\in px: 85 65 120 40 (60 20) hit
        \\scrolled: 85 55 120 40 (60 20) no
    );
}

test "what is in a foreignObject follows every change of the drawing" {
    try helpers.onFreshThread(steps);
}

fn late() !void {
    try answers("foreignLate()", "50 50 50 50 50 50 50");
}

test "a foreignObject that comes to a drawing after other elements has what is in it laid out, whatever the layout was told of before" {
    try helpers.onFreshThread(late);
}

fn seen() !void {
    try answers("foreignSeen()", "svg false, g true, foreignObject true, div false, span true 10, table true 10, contents true, flex false");
}

test "an svg element with `content-visibility: hidden` skips what is in it; nothing in a drawing skips anything, nor does an inline box or a table" {
    try helpers.onFreshThread(seen);
}

fn pseudos() !void {
    try answers("pseudosSeen()", "inline 48, block 0, inline-block 0, table 48, flex 0, table-cell 48, inline 48");
}

test "a pseudo-element with `content-visibility: hidden` skips its text only where size containment can apply to its box (CSS Containment 2 4)" {
    try helpers.onFreshThread(pseudos);
}
