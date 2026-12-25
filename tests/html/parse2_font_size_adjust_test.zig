//! `font-size-adjust` (CSS Fonts 5 3.4): the letters of a font are set in the size in which its x-height, or another of its measures, is what the property
//! says, "u = ( m / m′ ) s". It was parsed and computed, and no letter was of another size for it (GitHub #1421).
//!
//! Every row is of Ahem at 100px, whose letters are squares with an x-height and a cap-height of 0.8 em. Chrome 159 and Firefox 162 say the same
//! (wpt-results/lanes/parse2/evidence/font-size-adjust-chrome-firefox.txt), but where a row says otherwise.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\globalThis.sizeOf = (box) => { const r = box.getBoundingClientRect(); return r.width + 'x' + r.height; };
    \\// How large the letters are, and the line that they are on.
    \\globalThis.look = (style, inner = 'XX') => {
    \\  document.body.innerHTML = `<div style="font: 100px Ahem; position: absolute; white-space: nowrap; ${style}"><span>${inner}</span></div>`;
    \\  return sizeOf(document.querySelector('span')) + ' in ' + sizeOf(document.body.firstChild);
    \\};
    \\globalThis.units = (style) => {
    \\  document.body.innerHTML = `<div style="font: 100px Ahem; ${style}"><p>1</p></div>`;
    \\  const p = document.querySelector('p');
    \\  return ['1em', '1ex', '1ch', '1cap'].map((length) => { p.style.width = length; return parseFloat(getComputedStyle(p).width); }).join();
    \\};
;

const rows = [_][2][]const u8{
    .{ "look('')", "200x100 in 200x100" },
    .{ "look('font-size-adjust: 0.8')", "200x100 in 200x100" },
    .{ "look('font-size-adjust: 0.4')", "100x50 in 100x50" },
    .{ "look('font-size-adjust: 1.6')", "400x200 in 400x200" },
    .{ "look('font-size-adjust: 0')", "0x0 in 0x0" },
    .{ "look('font-size-adjust: ex-height 0.4')", "100x50 in 100x50" },
    .{ "look('font-size-adjust: cap-height 0.4')", "100x50 in 100x50" },
    .{ "look('font-size-adjust: ch-width 0.5')", "100x50 in 100x50" },
    .{ "look('font-size-adjust: ic-width 0.5')", "100x50 in 100x50" },
    .{ "look('font-size-adjust: ic-height 0.5')", "100x50 in 100x50" },
    .{ "look('font-size-adjust: from-font')", "200x100 in 200x100" },
    // A number of lines is one of the font size, and so is an em.
    .{ "look('font-size-adjust: 0.4; line-height: 1')", "100x50 in 100x100" },
    .{ "look('font-size-adjust: 0.4; line-height: 30px')", "100x50 in 100x30" },
    .{ "look('font-size-adjust: 0.4; letter-spacing: 0.1em')", "120x50 in 120x50" },
    // It is inherited as it is, and each font size has its own.
    .{ "look('font-size-adjust: 0.4', '<i style=\"font-size: 50px; font-style: normal\">XX</i>')", "50x50 in 50x50" },
    .{ "look('font-size-adjust: 0.4', '<i style=\"font-size-adjust: none; font-style: normal\">XX</i>')", "200x50 in 200x100" },
    // Another font, in the same height of its small letters: Liberation Serif's is 940 of 2048, and its X is 1479 wide.
    .{ "(() => { look('font-family: Times New Roman; font-size-adjust: 0.4', 'X'); return document.querySelector('span').getBoundingClientRect().width.toFixed(1); })()", "62.9" },
    // It changes.
    .{ "(() => { look(''); const box = document.body.firstChild, seen = []; for (const value of ['0.4', 'cap-height 0.2', 'none']) { box.style.fontSizeAdjust = value; seen.push(sizeOf(box)); } return seen.join(); })()", "100x50,50x25,200x100" },
    // In a field and in a drawing.
    .{ "(() => { document.body.innerHTML = '<input size=2 style=\"font: 100px Ahem; font-size-adjust: 0.4; border: 0; padding: 0\">'; const box = document.body.firstChild; return box.offsetWidth + 'x' + box.offsetHeight; })()", "100x50" },
    .{ "(() => { document.body.innerHTML = '<svg width=500 height=200><text y=100 font-family=Ahem font-size=100 style=\"font-size-adjust: 0.4\">XX</text></svg>'; const text = document.querySelector('text'), b = text.getBBox(); return [text.getComputedTextLength(), b.x, b.y, b.width, b.height].join(); })()", "100,0,60,100,50" },
    // The units that are made of a font's figures (Chrome has half an em for an ex of no height).
    .{ "units('')", "100,80,100,80" },
    .{ "units('font-size-adjust: 0.4')", "100,40,50,40" },
    .{ "units('font-size-adjust: cap-height 0.4')", "100,40,50,40" },
    .{ "units('font-size-adjust: 0')", "100,0,0,0" },
};

fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var wrong: usize = 0;
    for (rows) |row| {
        const said = try page.evaluate(row[0]);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

test "parse2_font_size_adjust: a font's letters are set in the size that font-size-adjust makes of it (GitHub #1421)" {
    try helpers.onFreshThread(sizes);
}

/// What a font is like is asked for by a length that is made of it, and by `from-font`, once for each font. A page without the property asks no more than that,
/// and nor does one that has it: the letters are measured by whoever sets them.
fn askedFor() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const adapter = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    try page.run(
        \\globalThis.make = (font, style, width) => { document.body.innerHTML = '<p>X</p>'.repeat(50); for (const p of document.body.children) { p.style.cssText = `font: ${font} 20px Arial; ${style}; width: ${width}`; if (!(p.getBoundingClientRect().height > 0)) throw p; } };
    );
    // (A font of its own for each, for it is asked about once.)
    for ([_]struct { []const u8, []const u8, u64 }{
        .{ "", "2em", 0 },
        .{ "font-size-adjust: 0.4", "2em", 0 },
        .{ "", "2ch", 1 },
        .{ "font-size-adjust: 0.4", "2ch", 1 },
        .{ "font-size-adjust: from-font", "2em", 1 },
    }, 1..) |case, number| {
        const before = platform.adapter.textMetricsAsked(adapter);
        var buffer: [128]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "make('{d}', '{s}', '{s}')", .{ number * 100, case[0], case[1] }));
        try testing.expectEqual(case[2], platform.adapter.textMetricsAsked(adapter) - before);
    }
}

test "parse2_font_size_adjust: a page asks for a font's figures no more often than before (GitHub #1421)" {
    try helpers.onFreshThread(askedFor);
}
