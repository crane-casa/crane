//! An element whose ID an icon names (`<use href="#a">`) is moved within its parent, comes with others, or goes with all that is there, each in one call. A link and
//! an unlink note that the ID moved (`NodeBase.DocumentBits.use_ids_moved`), and the parent's children changed steps, which run once at the end, ask the icons. A build
//! with all checks looked in between whether a step had changed a fact of the document and not said that it acted, and found the note.
//!
//! The page is sel667_moved_icon.js: after each step the children in their order, the one that has the ID, and how wide the icon is. The answers are those of
//! Chrome 160 and Firefox 162; Safari 27.3's are the same but for the icon after the eleventh step, which goes on showing the one that had the ID before.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(comptime kind: []const u8, comptime wanted: []const u8) fn () anyerror!void {
    return struct {
        fn body() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(@embedFile("sel667_moved_icon.js"));
            try page.run("iconMoves('" ++ kind ++ "').then((said) => { globalThis.said = said; });");
            try page.settle();
            const answer = try page.evaluate("String(globalThis.said)");
            defer testing.allocator.free(answer);
            try testing.expectEqualStrings(wanted, answer);
        }
    }.body;
}

test "an element that an icon names is moved within its parent, comes with others or goes with all of them: HTML's, which the icon cannot show" {
    try helpers.onFreshThread(answers("b", "231/3/0 321/3/0 312/3/0 123/1/0 321/3/0 321/3/0 31/3/0 312/3/0 123/1/0 12345/1/0 6712345/7/0 89/9/0 /-/0 /-/0 7/7/0 92/2/0"));
}

test "... and a rectangle, which the icon shows" {
    try helpers.onFreshThread(answers("rect", "231/3/3 321/3/3 312/3/3 123/1/1 321/3/3 321/3/3 31/3/3 312/3/3 123/1/1 12345/1/1 6712345/7/7 89/9/9 /-/0 /-/0 7/7/7 92/2/2"));
}
