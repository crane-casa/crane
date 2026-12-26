//! The mode of a page that an iframe has in its `srcdoc` (HTML 13.2.6.4.1, the "initial" insertion mode; GitHub #1470): it is in quirks mode for no doctype
//! that it has or lacks. The parser knew such a page by an address that the page did not have yet, and laid out most previews and mails as old pages.
//!
//! The rows are in sel667_srcdoc_mode.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn modes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_srcdoc_mode.js"));
    try page.run("globalThis.said = 'nothing'; srcdocModes().then((modes) => { said = modes; }, (e) => { said = String(e); });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\nothing: CSS1Compat
        \\text: CSS1Compat
        \\an element: CSS1Compat
        \\a script: CSS1Compat, in the script CSS1Compat
        \\a comment: CSS1Compat
        \\the doctype: CSS1Compat
        \\an old doctype: CSS1Compat
        \\a transitional one: CSS1Compat
        \\another one: CSS1Compat
        \\loaded again: CSS1Compat
        \\about:blank: BackCompat
        \\written: BackCompat
    , answer);
}

test "the page of an iframe's srcdoc is in no quirks mode, whatever doctype it has, and an empty one that a script writes is" {
    try helpers.onFreshThread(modes);
}
