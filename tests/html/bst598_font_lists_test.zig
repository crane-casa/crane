//! Lane bst598 (GitHub #1367): the font of a text is looked for by the names of its families once for as long as its style stands.
//!
//! The layout took the list of families apart, name by name, each time that it wanted the font of a text, a line or a box: 650 M of the 2,340 M instructions
//! of rottentomatoes.com's layouts while it loads. Nearly every page's list begins with names that no table here has.
//!
//! - Counted: the instructions of a layout of 750 paragraphs and of the place of a letter in each, whose list has seven names, beside one of two: what a name more costs, however cheap the rest is (GitHub #2315).
//! - Guarded: how wide a text is with each kind of list. (platform/kit/html_layout/text_metrics.zig holds each list against the faces that its names mean.)
const std = @import("std");
const html = @import("html");
const instruction_count = @import("instruction_count");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const long = "\"Franklin Gothic\", -apple-system, BlinkMacSystemFont, \"PT Sans\", \"Segoe UI\", Arial, sans-serif";

/// A layout with a new width keeps how wide its words are and asks for no font any more. Where a letter is in its text does ask, once a text:
/// with the lists taken apart each time (as before #1367) that is 107 M instructions with two families and 146 M with seven.
fn layOut(page: helpers.Page) void {
    page.run("big.style.width = 600 + (k++ % 2) + 'px'; big.offsetHeight; for (const p of big.children) { range.setStart(p.firstChild, 1); range.setEnd(p.firstChild, 2); range.getBoundingClientRect(); }") catch @panic("a layout");
}

fn costOf(comptime families: []const u8) !u64 {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.k = 0; globalThis.range = document.createRange(); document.body.innerHTML = '<div id=big></div>'; globalThis.big = document.getElementById('big'); big.style.fontFamily = '" ++ families ++ "'; big.innerHTML = '<p>one <b>two</b> three <i>four</i> five</p>'.repeat(750); big.offsetHeight;");
    // A Debug build lays the whole page out again behind each layout, to compare, and reads the list of every element for that: that is no cost of the layout, and was all that the test had seen.
    const its = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    const was = platform.adapter.setLayoutVerification(its, false);
    defer _ = platform.adapter.setLayoutVerification(its, was);
    // One layout at a time, and the fewest of twelve. Of three times four together one alone was without a layout behind which rectangles are freed that the script has let go of,
    // which is 20 M to 80 M more, and on a Mac the count was then that of four layouts in a row, with whatever the system did beside them (GitHub #2338).
    return instruction_count.perCall(1, 12, layOut, .{page});
}

fn byTheList() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const short = try costOf("Arial, sans-serif");
    const many = try costOf(long);
    // Five names more, taken apart once and not for each of 750 texts, which took 39 M. Two counts of the same differ by some 0.02 M, and by up to 0.3 M on a Mac of eight cores beside eight and
    // sixteen busy programs (12,000 for each time that another one has its turn; GitHub #2338).
    const five_names = instruction_count.budget(5_000_000);
    if (many > short + five_names) std.debug.print("a layout of 750 paragraphs and a letter of each: {d} instructions with two families, {d} with seven\n", .{ short, many });
    try std.testing.expect(many <= short + five_names);
}

test "a layout costs the same however many families its texts name" {
    try helpers.onFreshThread(byTheList);
}

/// The list, and the family alone whose text is as wide.
const lists = [_][2][]const u8{
    .{ long, "Arial" },
    .{ "Nobody, sans-serif", "sans-serif" },
    .{ "Nobody, 'Courier New', Arial", "'Courier New'" },
    .{ "Nobody", "serif" },
    // (As wide as the font by its name, and not as `monospace` alone, whose text is 13 px large: GitHub #1490. Chrome 160: 115.59, and 93.92.)
    .{ "Nobody, monospace", "'DejaVu Sans Mono'" },
    .{ "aRiAl, serif", "Arial" },
    .{ "serif, Arial", "serif" },
    // A name of one letter, and one that is a number of the table's.
    .{ "x, Arial", "Arial" },
    .{ "\\\\1 , Arial", "Arial" },
};

fn widths() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<span id=one>Wide mm illi</span><br><b id=two>Wide mm illi</b>'; globalThis.wide = (f) => { document.body.style.fontFamily = f; return one.getBoundingClientRect().width + ' ' + two.getBoundingClientRect().width; };");
    for (lists) |list| {
        errdefer std.debug.print("{s}\n", .{list[0]});
        const script = try std.fmt.allocPrint(a, "(() => {{ const got = wide(`{s}`), want = wide(`{s}`); return got === want && !want.startsWith('0') ? 'the same' : got + ', not ' + want; }})()", .{ list[0], list[1] });
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        try std.testing.expectEqualStrings("the same", said);
    }
}

test "a text has the font of the first family in its list that there is one for" {
    try helpers.onFreshThread(widths);
}
