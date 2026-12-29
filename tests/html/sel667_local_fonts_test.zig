//! A font that a rule names with `local()` is found by its full name and by its PostScript name (CSS Fonts 4 4.3.3.1; GitHub #1725). Site builders write such a rule beside each web font, with a
//! `size-adjust` and the overrides, so that a text is as wide before that font comes as with it: Crane had no local font at all, and the face ended in an error.
//!
//! The rows are in sel667_local_fonts.js, which a browser runs as it stands: Chrome 160, Firefox 162 and Safari 27.3 on a Mac have each of them.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_local_fonts.js"));
    try page.run("locals().then((said) => { globalThis.said = said; }, (e) => { globalThis.said = String(e); });");
    try page.settle();
    const answer = try page.evaluate("globalThis.said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("loaded\nNetworkError error", answer);
}

test "a font that a rule names with local() is found by its full name and by its PostScript name" {
    try helpers.onFreshThread(rows);
}
