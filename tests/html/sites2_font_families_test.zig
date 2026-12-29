//! A list of families asks for the page's fonts one after the other (GitHub #1661): the next one when the one before has come and has not a letter of the text, or could not be had.
//!
//! CSS Fonts 4 4.8.1 would let a browser ask for every family that the list names. The three browsers do not, and pages are written for that: a list goes on with a family for each script.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}\n  answered {s}, not {s}\n", .{ source, got, want });
    return error.TestExpectedEqual;
}

fn everyRow() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(@embedFile("sites2_font_families.js"));
    try page.run("fontFamilies.show()");
    try page.settle();
    const wrong = try page.evaluate("fontFamilies.wrong()");
    defer testing.allocator.free(wrong);
    if (wrong.len == 0) return;
    std.debug.print("{s}\n", .{wrong});
    return error.OtherFonts;
}

test "a list of families asks for the fonts that its text needs, one after the other" {
    try helpers.onFreshThread(everyRow);
}

/// What comes later: other texts, styles and faces.
fn later() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(@embedFile("sites2_font_families.js"));
    try page.run("fontFamilies.one(['latin', 'arabic', 'gone', 'latin'], 'abc')");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+...");
    // A text with a letter that the first has not, and then one that only the last may have.
    try page.run("p.textContent = 'abc \\u0639'");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "++..");
    try page.run("p.textContent = 'abc \\u6f22'");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "++-+");
    // The first goes, and the text has the next of the list.
    try page.run("fontFamilies.one(['latin', 'low', 'latin'], 'abc'); document.head.firstChild.remove()");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+..");
    try page.run("document.fonts.values().next().value; document.styleSheets[0].deleteRule(0)");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+.");
    // Its next weight has only the letters of another script.
    try page.run("document.head.innerHTML = ''; document.body.innerHTML = '<p id=p style=\"font-family: W, X\">abc</p>'; for (const [family, file, weight] of [['W', 'latin', '400'], ['W', 'arabic', '700'], ['X', 'latin', '400']]) document.fonts.add(new FontFace(family, fontFamilies.file(file), { weight }))");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+..");
    try page.run("p.style.fontWeight = 'bold'");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+++");
}

test "a text, a style and a face that come later ask for the font that they need then" {
    try helpers.onFreshThread(later);
}

/// A script asks for a face itself, and the text that waits for it hears what it has.
fn byScript() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(@embedFile("sites2_font_families.js"));
    try page.run("document.body.innerHTML = '<p id=p style=\"font-family: W, X, Y\">abc \\u0639</p>'; for (const [family, file] of [['W', 'latin'], ['X', 'latin'], ['Y', 'arabic']]) document.fonts.add(new FontFace(family, fontFamilies.file(file))); document.fonts.values().next().value.load()");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+++");
    // One that a script has the bytes of is there without being asked for.
    try page.run("document.fonts.clear(); for (const [family, file] of [['W', 'arabic'], ['X', 'latin'], ['Y', 'arabic']]) document.fonts.add(new FontFace(family, family === 'W' ? fontFamilies.bytes(file) : fontFamilies.file(file)))");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "++.");
    // load() and check() go by the ranges, as before.
    try expect(page, "document.fonts.check('16px X, Y', 'a') + ' ' + document.fonts.check('16px Y', 'a')", "false false");
    try page.run("document.fonts.load('16px X, Y', 'a')");
    try page.settle();
    try expect(page, "fontFamilies.asked()", "+++");
}

test "a font that a script asks for is one that a text has waited for" {
    try helpers.onFreshThread(byScript);
}
