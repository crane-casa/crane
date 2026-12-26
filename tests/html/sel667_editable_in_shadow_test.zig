//! An empty element that says itself that it is editable keeps a line for the caret, in the shadow tree of an editable host too: nothing there is editable for its
//! host's sake (HTML 6.8.1; GitHub #1261). An editor in a component under an editable host was 0 px high, and could not be clicked.
//!
//! The rows are in sel667_editable_in_shadow.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_editable_in_shadow.js"));
    const answer = try page.evaluate("editableInShadow()");
    defer testing.allocator.free(answer);
    // Chrome 160 and Firefox 162 have all of these but the last step or, in Firefox, the last and the fourth: neither lays the element out again when it is editable no more.
    try testing.expectEqualStrings(
        \\no attribute: 20 editable, 20 editable, 0, 0, 0, 20 editable, 0 editable, 0 editable, 20 editable, 20 editable
        \\contenteditable: 20 editable, 20 editable, 0, 0, 0, 20 editable, 0 editable, 0 editable, 20 editable, 20 editable
        \\contenteditable=plaintext-only: 20 editable, 20 editable, 0, 0, 0, 20 editable, 0 editable, 0 editable, 20 editable, 20 editable
        \\contenteditable=false: 20 editable, 20 editable, 0, 0, 0, 20 editable, 0 editable, 0 editable, 20 editable, 20 editable
        \\steps: 20,20,20,0,20,20,20,20,0
    , answer);
}

test "an empty editable element in a shadow tree has a line, whether its host is editable or not" {
    try helpers.onFreshThread(rows);
}
