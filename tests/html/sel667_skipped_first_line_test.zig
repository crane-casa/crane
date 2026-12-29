//! An inline-block that is laid out by a size that it is remembered to have (`content-visibility: auto`, CSS Sizing 4 5.1), on a line whose block has a style for its first one: the change from the one
//! size to the other makes the same page as a layout of all of it, which a Debug build compares (WPT css/css-contain/content-visibility/crashtests/first-line-and-inline-block.html; GitHub #717).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn remember() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>div, span { content-visibility: auto; contain-intrinsic-width: auto 100vw } div::first-line { color: blue }</style>';
        \\document.body.innerHTML = '<div>\n  <span style="display: inline-block">foo</span>\n</div>';
        \\document.body.offsetWidth;
    );
    try page.settle();
    try page.run("document.body.offsetWidth;");
    try page.settle();
    const said = try page.evaluate("document.querySelector('div').offsetHeight + ' ' + document.querySelector('span').offsetHeight");
    defer testing.allocator.free(said);
    // (It has no baseline, so what is under the letters of its line is below it: Chrome 160, Firefox 162 and Safari 27.3.)
    try testing.expectEqualStrings("22 18", said);
}

test "an inline-block of a remembered size on a first line is where the whole layout has it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(remember);
}
