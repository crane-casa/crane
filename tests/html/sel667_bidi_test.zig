//! Lines whose letters run both ways: the order of what stands on them (UAX #9; CSS Writing Modes 4 2.4; GitHub #1324). On a page in Arabic or Hebrew what is
//! on a line was in the order of its markup from left to right, only pushed to the right edge, and a click by position went to another link.
//!
//! The rows are in sel667_bidi.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn lines() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.style.margin = 0;");
    try page.run(@embedFile("sel667_bidi.js"));
    for ([_][]const u8{ "turned()", "carets()" }) |source| {
        const answer = try page.evaluate(source);
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("{s}\n", .{source});
            return err;
        };
    }
}

test "what stands on a line is where the letters around it run to, and a caret is at the edge of the letter that a point is on" {
    try helpers.onFreshThread(lines);
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>* { margin: 0 } #h { position: absolute; font: 10px/1 Ahem; width: 100px }</style><div id=h><p id=p>aa <b id=b>bb</b> cc</p></div>';
        \\globalThis.at = (e) => [...e.getClientRects()].map((r) => `${Math.round(r.left)}+${Math.round(r.width)}`).join(' ');
        \\globalThis.letter = (text, i) => { const range = document.createRange(); range.setStart(text, i); range.setEnd(text, i + 1); return Math.round(range.getBoundingClientRect().left); };
    );
    // Each after the one before it: a text, an attribute and a style may each have the line run another way, or not any more. (All of it is by UAX #9, as
    // Chrome 160 has it but for the order of two rectangles. Firefox 162 has the last three with letters of both ways otherwise when they come by a
    // change, and as here in a page that begins with them.)
    for ([_][2][]const u8{
        .{ "at(b)", "30+20" },
        .{ "b.firstChild.data = 'אב'; at(b) + ' ' + letter(b.firstChild, 0)", "30+20 40" },
        .{ "p.dir = 'rtl'; at(b) + ' ' + letter(b.firstChild, 0) + ' ' + letter(p.firstChild, 0)", "50+20 60 80" },
        .{ "b.firstChild.data = 'bb'; at(b) + ' ' + letter(p.firstChild, 0)", "50+20 20" },
        .{ "b.dir = 'rtl'; at(b) + ' ' + letter(b.firstChild, 0) + ' ' + letter(p.firstChild, 0)", "50+20 50 20" },
        .{ "b.dir = ''; b.style.cssText = 'unicode-bidi: bidi-override'; at(b) + ' ' + letter(b.firstChild, 0)", "50+20 60" },
        .{ "b.style.cssText = ''; p.dir = 'auto'; at(b) + ' ' + letter(p.firstChild, 0)", "30+20 0" },
        .{ "p.firstChild.data = 'אא '; at(b) + ' ' + letter(p.firstChild, 0)", "20+20 90" },
        // In content order (CSSOM View 6, as Firefox has it): what is read first is at the right.
        .{ "h.style.width = '200px'; p.dir = 'rtl'; b.firstChild.data = 'אא bb'; b.nextSibling.data = ' ccc דד'; at(b) + ' ' + b.offsetLeft", "140+30 80+20 140" },
        .{ "h.style.width = '60px'; at(b)", "10+20 0+20" },
        .{ "h.style.width = '100px'; p.dir = 'ltr'; p.firstChild.data = 'aa '; b.firstChild.data = 'bb'; b.nextSibling.data = ' cc'; at(b) + ' ' + letter(p.firstChild, 0)", "30+20 0" },
        .{ "b.style.cssText = 'direction: rtl; padding: 0 7px 0 3px'; at(b) + ' ' + letter(b.firstChild, 0)", "30+30 33" },
        // A space that ends a line under `break-spaces` stays between its words: Chrome 160 and Firefox 162. (Safari 27.3 has it at the end of the line, -10 and 0.)
        .{ "h.style.width = '30px'; p.style.whiteSpace = 'break-spaces'; p.dir = 'rtl'; p.textContent = 'XXX X'; [0, 3, 4].map((i) => letter(p.firstChild, i)).join()", "-10,20,20" },
        .{ "p.style.whiteSpace = 'pre-wrap'; [0, 4].map((i) => letter(p.firstChild, i)).join()", "0,20" },
    }) |case| {
        const source, const expected = case;
        errdefer std.debug.print("{s}\n", .{source});
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
}

test "a line runs as its letters and its styles say now" {
    try helpers.onFreshThread(changes);
}
