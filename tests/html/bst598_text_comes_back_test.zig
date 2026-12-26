//! An image that has no picture shows its text (HTML 15.4.2, GitHub #1505), and shows it still once an address that it was given meanwhile turned out to be none
//! (GitHub #1755). While a source is looked for nobody says that a picture will not come, and the element is an image of no size; when none is found nothing of the
//! page changes, so the layout has to be told. A Debug build compares each layout in part with a whole one, and ends where the two differ.
//!
//! Chrome 160, Firefox 162 and Safari 27.3 show the text again after each of the addresses. (After `stop()` Safari does, and the other two load the picture all
//! the same: the update that they had put off begins behind it.)
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// The picture is 4 by 2. `size(e)` lays the page out.
const prelude =
    \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==', bad = 'http://[';
    \\const size = (e) => e.offsetWidth + 'x' + e.offsetHeight, image = (d) => d.querySelector('img, input');
    \\
;

const Case = struct { what: []const u8, from: []const u8 = "<img alt=\"some text\">", change: []const u8, later: []const u8 = "", to: []const u8 = "<img alt=\"some text\">" };
/// `from`, laid out; `change`, laid out in the same task; `later`, once all is quiet. It is as large then as `to`, which was never another.
const cases = [_]Case{
    .{ .what = "an empty srcset", .change = "e.srcset = '';" },
    .{ .what = "a srcset that has none to use", .change = "e.srcset = 'x 0w';" },
    .{ .what = "a src that cannot be parsed", .change = "e.src = bad;" },
    .{ .what = "the same with nobody who asks in between", .change = "e.src = bad; return;" },
    .{ .what = "one that has no text, and the sign for a picture", .from = "<img>", .change = "e.src = bad;", .to = "<img src=\"http://[\">" },
    .{ .what = "a source of the picture element's, which has none either", .from = "<picture><img alt=\"some text\"></picture>", .change = "const s = document.createElement('source'); s.srcset = ''; e.before(s);" },
    .{ .what = "two addresses in one task, the second none", .change = "e.src = png; size(e); e.src = bad;" },
    .{ .what = "and the second a good one", .change = "e.src = bad; size(e); e.src = png;", .to = "<img src=\"$\">" },
    .{ .what = "a good picture that comes afterwards", .change = "e.src = bad;", .later = "e.src = png;", .to = "<img src=\"$\">" },
    .{ .what = "and is taken away again", .change = "e.src = png;", .later = "e.src = bad;" },
    .{ .what = "a load that is stopped before it began, after one that failed", .from = "<img alt=\"some text\" src=\"data:image/png,no\">", .change = "e.src = png; size(e); stop();" },
    .{ .what = "an image button", .from = "<input type=image alt=\"some text\">", .change = "e.src = bad;", .to = "<input type=image alt=\"some text\">" },
    .{ .what = "an image button whose load is stopped", .from = "<input type=image alt=\"some text\">", .change = "e.src = png; size(e); stop();", .to = "<input type=image alt=\"some text\">" },
};

fn run(case: Case) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try step(page, &.{ "document.body.innerHTML = ('<div>", case.from, "</div><div>", case.to, "</div>').replaceAll('$', png);" });
    try step(page, &.{ "const e = image(document.body.firstChild), before = size(e); if (e.alt && before.startsWith('0x')) throw new Error('nothing is shown: ' + before); (() => { ", case.change, " size(e); })();" });
    if (case.later.len != 0) try step(page, &.{ "const e = image(document.body.firstChild); size(e); ", case.later, " size(e);" });
    const said = try page.evaluate("[...document.body.children].map((d) => d.querySelector('img, input')).map((e) => e.offsetWidth + 'x' + e.offsetHeight).join(' ')");
    defer testing.allocator.free(said);
    const at = std.mem.indexOfScalar(u8, said, ' ') orelse return error.NoSize;
    try testing.expectEqualStrings(said[at + 1 ..], said[0..at]);
}

/// Runs a script in a block of its own, and all that comes of it.
fn step(page: helpers.Page, parts: []const []const u8) !void {
    const inner = try std.mem.concat(testing.allocator, u8, parts);
    defer testing.allocator.free(inner);
    const script = try std.mem.concat(testing.allocator, u8, &.{ "{ ", prelude, inner, " }" });
    defer testing.allocator.free(script);
    try page.run(script);
    try page.settle();
}

fn all() !void {
    var wrong: usize = 0;
    for (cases) |case| run(case) catch |err| {
        std.debug.print("{s}: {t}\n", .{ case.what, err });
        wrong += 1;
    };
    try testing.expectEqual(0, wrong);
}

test "an image whose new address cannot be had shows its text again" {
    try helpers.onFreshThread(all);
}
