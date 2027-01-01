//! A font's own rules for the language of a text (CSS Fonts 4 7.1, "language-specific display"; HTML 4.12.5.1.5, steps 4 to 6; GitHub #2439), of a page's text and of a canvas's. A font was read by what
//! it does for any language.
//!
//! The rows are in sel667_font_languages.js, which a browser runs as it stands, with WPT's Lato Medium.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// Within two hundredths of a px as in Chrome 160 and in Firefox 162. Safari 27.3 has no `lang` on a context and no `font-language-override`.
fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const allocator = testing.allocator;
    const page = try helpers.Page.open();
    defer page.close();
    const font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Lato-Medium.ttf", allocator, .limited(1 << 20));
    defer allocator.free(font);
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(font.len));
    defer allocator.free(text);
    const source = try std.mem.concat(allocator, u8, &.{ "globalThis.file = '", encoder.encode(text, font), "';" });
    defer allocator.free(source);
    try page.run(source);
    try page.run(@embedFile("sel667_font_languages.js"));
    try page.run("var said = 'nothing'; languages().then((text) => { said = text; }, (e) => { said = String(e); })");
    try page.settle();
    const answer = try page.evaluate("said");
    defer allocator.free(answer);
    try testing.expectEqualStrings(
        \\en: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\tr: 29.81 29.76 44.17 65.41 | 29.81 29.76 44.17 65.41 | 29.81 29.76 44.17 65.41
        \\TR-tr: 29.81 29.76 44.17 65.41 | 29.81 29.76 44.17 65.41 | 29.81 29.76 44.17 65.41
        \\az: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\az-Latn: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\ro: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\mo: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\sr: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\x-nothing: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\: 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41 | 28.98 29.76 44.17 65.41
        \\around it, tr: 65.41 29.81 29.76 44.17 65.41
        \\and then 29.81
        \\around it, en: 28.98 28.98 29.76 44.17 65.41
        \\and then 28.98
        \\around it, tr: 29.81 29.81 29.76 44.17 65.41
        \\and then 29.81
        \\around it, : 29.81 29.81 29.76 44.17 65.41
        \\and then 29.81
        \\around it, : 28.98 28.98 29.76 44.17 65.41
        \\and then 28.98
        \\changed: 29.81 28.98
        \\font-language-override: "TRK": 29.81
        \\font-language-override: normal: 28.98
        \\font-variant-ligatures: none: 29.81
        \\font-feature-settings: "liga" 1; font-language-override: "TRK": 29.81
    , answer);
}

test "a text is as wide as its font has it for its language, on the page and on a canvas" {
    try helpers.onFreshThread(rows);
}
