//! Lane bst598 (GitHub #1367): the font of a text is looked for by the names of its families once for as long as its style stands.
//!
//! The layout took the list of families apart, name by name, each time that it wanted the font of a text, a line or a box: 650 M of the 2,340 M instructions
//! of rottentomatoes.com's layouts while it loads. Nearly every page's list begins with names that no table here has.
//!
//! - Counted: the instructions of a layout of 750 paragraphs whose list has seven names, beside one of two.
//! - Guarded: how wide a text is with each kind of list. (platform/kit/html_layout/text_metrics.zig holds each list against the faces that its names mean.)
const std = @import("std");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const long = "\"Franklin Gothic\", -apple-system, BlinkMacSystemFont, \"PT Sans\", \"Segoe UI\", Arial, sans-serif";

fn layOut(page: helpers.Page) void {
    page.run("big.style.width = 600 + (k++ % 2) + 'px'; big.offsetHeight;") catch @panic("a layout");
}

fn costOf(comptime families: []const u8) !u64 {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.k = 0; document.body.innerHTML = '<div id=big></div>'; globalThis.big = document.getElementById('big'); big.style.fontFamily = '" ++ families ++ "'; big.innerHTML = '<p>one <b>two</b> three <i>four</i> five</p>'.repeat(750); big.offsetHeight;");
    return instruction_count.perCall(4, 3, layOut, .{page});
}

fn byTheList() !void {
    const short = try costOf("Arial, sans-serif");
    const many = try costOf(long);
    if (many > short + short / 10) std.debug.print("a layout of 750 paragraphs: {d} instructions with two families, {d} with seven\n", .{ short, many });
    try std.testing.expect(many <= short + short / 10);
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
