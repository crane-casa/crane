//! `:active-view-transition` and `:active-view-transition-type()` (View Transitions 2 9.3) are the document element's while its document has an active view transition, one
//! that has the type; and the selectors that match nothing here are valid all the same, so that a rule stands with the others of its list. The rows are those of Chrome 160 and
//! Safari 27.3, and of Firefox 162, which has no `:past` and `:future`.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { []const u8, []const u8 };

fn check(page: helpers.Page, rows: []const Row) !void {
    for (rows) |row| {
        const got = try page.evaluate(row[0]);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqualStrings(row[1], got);
    }
}

fn matching() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>
        \\  :active-view-transition { letter-spacing: 1px }
        \\  :root:active-view-transition-type(slide, b) { word-spacing: 2px }
        \\  html:active-view-transition-type(slide) p { text-indent: 3px }
        \\  p:active-view-transition { color: red }
        \\</style>`;
        \\document.body.innerHTML = '<p>x</p>';
        \\const root = document.documentElement, p = document.querySelector('p');
        \\globalThis.now = () => [getComputedStyle(root).letterSpacing, getComputedStyle(root).wordSpacing, getComputedStyle(p).textIndent, getComputedStyle(p).color, root.matches(':active-view-transition'), !!document.querySelector(':active-view-transition-type(slide)')].join(' ');
        \\globalThis.begin = () => { globalThis.one = document.startViewTransition({ update() {}, types: ['slide'] }); one.ready.catch(() => {}); return now(); };
    );
    const black = " rgb(0, 0, 0) ";
    try check(page, &.{
        .{ "now()", "normal 0px 0px" ++ black ++ "false false" },
        .{ "begin()", "1px 2px 3px" ++ black ++ "true true" },
        .{ "one.types.delete('slide'), now()", "1px 0px 0px" ++ black ++ "true false" },
        .{ "one.types.add('b'), now()", "1px 2px 0px" ++ black ++ "true false" },
        .{ "one.types.add('slide'), now()", "1px 2px 3px" ++ black ++ "true true" },
        .{ "one.types.clear(), now()", "1px 0px 0px" ++ black ++ "true false" },
        .{ "globalThis.two = document.startViewTransition(() => {}), two.ready.catch(() => {}), now()", "1px 0px 0px" ++ black ++ "true false" },
        // (The first is none of the document's any more.)
        .{ "one.types.add('slide'), now()", "1px 0px 0px" ++ black ++ "true false" },
        .{ "two.skipTransition(), now()", "normal 0px 0px" ++ black ++ "false false" },
        .{ "two.types.add('slide'), now()", "normal 0px 0px" ++ black ++ "false false" },
    });
}

test "a view transition of the document and its types are states of the document element" {
    try helpers.onFreshThread(matching);
}

fn parsing() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.is = (selector) => CSS.supports(`selector(${selector})`);");
    try check(page, &.{
        .{ "[':active-view-transition', ':ACTIVE-view-transition', ':active-view-transition-type(a)', ':active-view-transition-type(a, none)', '::part(a):active-view-transition-type(a)', ':picture-in-picture', ':past', ':future', '::part(a):picture-in-picture'].filter((one) => !is(one)).join()", "" },
        .{ "[':active-view-transition()', ':active-view-transition-type', ':active-view-transition-type()', ':active-view-transition-type(a, )', ':active-view-transition-type(a b)', ':active-view-transition-type(*)', ':active-view-transition-type(inherit)', ':active-view-transition-type(\"a\")', '::before:active-view-transition', '::slotted(a):active-view-transition'].filter(is).join()", "" },
        .{ "document.head.innerHTML = '<style>:active-view-transition-type(  a ,b\\n) {} p:picture-in-picture, p:past, p:future, p { color: rgb(1, 2, 3) }</style>', document.styleSheets[0].cssRules[0].selectorText", ":active-view-transition-type(a, b)" },
        .{ "document.body.innerHTML = '<p></p>', getComputedStyle(document.querySelector('p')).color + document.querySelectorAll(':picture-in-picture, :past, :future').length", "rgb(1, 2, 3)0" },
    });
}

test "the selectors of view transitions, of picture-in-picture and of time are valid" {
    try helpers.onFreshThread(parsing);
}
