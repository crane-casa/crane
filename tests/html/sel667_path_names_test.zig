//! Lane sel667 (GitHub #1086): what two elements of a page may differ in
//! without any rule of its sheets telling them apart keeps neither from the
//! other's match (dom.style.match_sharing).
//!
//! Of seven saved public pages the links of one list differ in their address
//! and their title, a table's rows in their ID, its cells in their width, an
//! icon's shapes in their fill, and a word or two of their class attribute are
//! a script's. Each such element was matched against every rule again: 3,272 of
//! 5,404 elements of a web reference, of which 446 are left, 2,405 of an
//! encyclopedia's 3,971 (818) and 581 of a forum's 791 (97).
//!
//! Debug builds count the paths that a walk made and the elements that took an
//! earlier one's answers, and match each of those in full as well: an answer
//! that is not its own panics.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

/// `rows` times `row` in the body, under `sheet`, and what a walk of the page's
/// text made of them.
const Case = struct {
    sheet: []const u8 = "",
    /// A function of the row's number, in the page's script.
    row: []const u8,
    /// What the rows are in.
    open: []const u8 = "<div>",
    quirks: bool = false,
    /// The most paths the page has, its own elements' among them, and the
    /// fewest of the rows' elements that took an answer.
    paths: usize,
    shared: usize,
};

const rows = 200;

fn walk(comptime case: Case) !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = if (case.quirks) try openQuirks() else try helpers.Page.open();
    defer page.close();
    try page.run("const row = " ++ case.row ++ ", open = `" ++ case.open ++ "`, sheet = `" ++ case.sheet ++ "`;\n" ++ std.fmt.comptimePrint("const rows = {d};\n", .{rows}) ++
        \\document.head.innerHTML = '<style>' + sheet + '</style>';
        \\let html = open;
        \\for (let i = 0; i < rows; i++) html += row(i);
        \\document.body.innerHTML = html;
        \\document.body.innerText;
    );
    const document = page.browser.current_context.?.document_instance.?;
    const rare = (dom.style.engine.engineOf(document) orelse return error.NoStyleEngine).rare orelse return error.NoRareState;
    if (rare.made_paths > case.paths or rare.shared_matches < case.shared)
        std.debug.print("{s}: {d} paths, {d} elements shared a match\n", .{ case.row, rare.made_paths, rare.shared_matches });
    try std.testing.expect(rare.made_paths <= case.paths);
    try std.testing.expect(rare.shared_matches >= case.shared);
}

fn openQuirks() !helpers.Page {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<html><body></body></html>", .{ .base_url = "about:blank" });
    const opened: helpers.Page = .{ .browser = browser };
    try opened.run("if (document.compatMode !== 'BackCompat') throw new Error('not quirks'); 0");
    return opened;
}

fn names() !void {
    // An address that a few rules ask for, a title that one asks for the
    // presence of, and an attribute that none names, which only some have.
    try walk(.{
        .sheet = "a[href^=\"https:\"] { color: rgb(1, 2, 3) } a[href$=\"7\"] { color: rgb(4, 5, 6) } a[title] { top: 1px }",
        .row = "(i) => '<a href=\"' + (i % 3 ? 'https' : 'http') + '://site.test/' + i + '\" title=\"' + i + '\"' + (i % 5 ? '' : ' data-seen') + '>x</a> '",
        .paths = 12,
        .shared = 180,
    });
    // Words of a class attribute that no class selector names.
    try walk(.{
        .sheet = ".card { color: rgb(1, 2, 3) } [class*=\"box-7\"] { color: rgb(4, 5, 6) }",
        .row = "(i) => '<p class=\"card box-' + i + (i % 2 ? ' open' : '') + '\">x</p>'",
        .paths = 12,
        .shared = 180,
    });
    // Rows with an ID each, in a page with no doctype too, of which a rule
    // names two.
    inline for (.{ false, true }) |quirks| try walk(.{
        .sheet = "#Row7 td, #row9 { color: rgb(1, 2, 3) }",
        .open = "<table>",
        .row = "(i) => '<tr id=row' + i + '><td>x</td></tr>'",
        .quirks = quirks,
        .paths = 20,
        .shared = 360,
    });
}

test "elements that differ in what no rule asks for share a match" {
    try helpers.onFreshThread(names);
}

fn hints() !void {
    // Cells with a width of their own, in a table with a padding for them.
    try walk(.{
        .open = "<table cellpadding=3 border=1>",
        .row = "(i) => '<tr><td width=' + (i + 1) + ' valign=top>x</td><td background=\"b' + i + '.png\">y</td></tr>'",
        .paths = 14,
        .shared = 540,
    });
    // An icon's box and its shape.
    try walk(.{
        .row = "(i) => '<svg width=' + (i + 1) + ' height=9><path fill=\"rgb(' + i + ', 0, 0)\" d=\"M0 0\"></path></svg>'",
        .paths = 12,
        .shared = 360,
    });
    // HTML's font element, and an image's size.
    try walk(.{
        .row = "(i) => '<font color=\"rgb(' + i + ', 0, 0)\" size=' + (i % 7) + '>x</font><img width=' + i + ' alt=\"\">'",
        .paths = 12,
        .shared = 360,
    });
}

test "an element with a presentational hint of its own takes the rules that an earlier one matched" {
    try helpers.onFreshThread(hints);
}
