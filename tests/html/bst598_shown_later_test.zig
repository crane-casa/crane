//! A text comes to be shown in many ways that change no style of its own and no letter of it, and each has its web font asked for then: a frame looks for the
//! fonts of the elements alone that a change says something of (GitHub #1332). An object that gives its picture up and a popover that opens said nothing
//! (GitHub #1717, #1718; bst598_object_font_test.zig, bst598_popover_pictures_test.zig). These are the others.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const text = "<p style=\"font-family: Own\">x</p>";

/// Each on a page of its own: a look at every text, which one way may bring, finds what the others wait for.
const Way = struct { what: []const u8, markup: []const u8, before: []const u8 = "", show: []const u8 };
const ways = [_]Way{
    .{ .what = "a details that is opened", .markup = "<details><summary>s</summary>" ++ text ++ "</details>", .show = "q('details').open = true;" },
    .{ .what = "a second summary that becomes the first", .markup = "<details><summary>s</summary><summary>" ++ text ++ "</summary></details>", .show = "q('summary').remove();" },
    .{ .what = "a dialog that is shown", .markup = "<dialog>" ++ text ++ "</dialog>", .show = "q('dialog').show();" },
    .{ .what = "a modal dialog", .markup = "<dialog>" ++ text ++ "</dialog>", .show = "q('dialog').showModal();" },
    .{ .what = "hidden=until-found that is taken away", .markup = "<div hidden=until-found>" ++ text ++ "</div>", .show = "q('div').hidden = false;" },
    .{ .what = "content-visibility", .markup = "<div style=\"content-visibility: hidden\">" ++ text ++ "</div>", .show = "q('div').style.contentVisibility = 'visible';" },
    .{ .what = "display", .markup = "<div style=\"display: none\">" ++ text ++ "</div>", .show = "q('div').style.display = 'block';" },
    .{ .what = "a rule that goes", .markup = "<style>div { display: none }</style><div>" ++ text ++ "</div>", .show = "q('body style').sheet.deleteRule(0);" },
    .{ .what = "a box that is checked", .markup = "<style>div { display: none } :checked + div { display: block }</style><input type=checkbox><div>" ++ text ++ "</div>", .show = "q('input').checked = true;" },
    .{ .what = "a slot that comes", .markup = "<div>" ++ text ++ "</div>", .before = "q('div').attachShadow({ mode: 'open' });", .show = "q('div').shadowRoot.innerHTML = '<slot></slot>';" },
    .{ .what = "a text that leaves a video", .markup = "<video>" ++ text ++ "</video>", .show = "document.body.append(q('p'));" },
    .{ .what = "a text that leaves a template", .markup = "<template>" ++ text ++ "</template>", .show = "document.body.append(q('template').content.firstChild);" },
};

fn all() !void {
    var wrong: usize = 0;
    for (ways) |way| {
        const page = try helpers.Page.open();
        defer page.close();
        // No font: it fails once it was asked for.
        try page.run("document.head.innerHTML = '<style>@font-face { font-family: Own; src: url(data:font/ttf,x) }</style>'; globalThis.q = (s) => document.querySelector(s); globalThis.own = () => [...document.fonts][0].status;");
        const markup = try std.mem.concat(testing.allocator, u8, &.{ "document.body.innerHTML = `", way.markup, "`; ", way.before });
        defer testing.allocator.free(markup);
        try page.run(markup);
        try page.settle();
        const first = try page.evaluate("own()");
        defer testing.allocator.free(first);
        try page.run(way.show);
        try page.settle();
        const then = try page.evaluate("own()");
        defer testing.allocator.free(then);
        if (std.mem.eql(u8, first, "unloaded") and std.mem.eql(u8, then, "error")) continue;
        std.debug.print("{s}: {s}, and then {s}\n", .{ way.what, first, then });
        wrong += 1;
    }
    try testing.expectEqual(0, wrong);
}

test "a text that comes to be shown has its web font asked for, whatever shows it" {
    try helpers.onFreshThread(all);
}
