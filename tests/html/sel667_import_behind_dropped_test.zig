//! "Any @import rules must precede all other valid at-rules and style rules in a style sheet" (CSS Cascade 5 2): what CSS drops is none of these, so an @import may stand behind it. The pages are
//! those of WPT css/CSS2/cascade/at-import-009 and 010.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn stand() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.said = [];
        \\for (const text of [
        \\  '@media; @page; @charset; @import "data:text/css,"; a { color: red }',
        \\  '# { color: red } :unknownpseudo { color: red } @import "data:text/css,";',
        \\  '@unknown { a { color: red } } @import "data:text/css,";',
        \\  '@layer a; @import "data:text/css,"; @layer b { } @import "data:text/css,";',
        \\  'a { color: red } @import "data:text/css,";',
        \\  '@media print { } @import "data:text/css,";',
        \\  '@font-face; @supports; @import "data:text/css,"; # { } @import "data:text/css,"; @namespace "x"; @import "data:text/css,";',
        \\]) {
        \\  const sheet = document.createElement('style');
        \\  sheet.textContent = text;
        \\  document.head.append(sheet);
        \\  said.push([...sheet.sheet.cssRules].map((rule) => rule.constructor.name.slice(3, -4)).join(' '));
        \\}
    );
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\Import Style
        \\Import
        \\Import
        \\LayerStatement Import LayerBlock
        \\Style
        \\Media
        \\Import Import Namespace
    , said);
}

test "an @import may stand behind what CSS drops, and behind nothing else" {
    try helpers.onFreshThread(stand);
}
