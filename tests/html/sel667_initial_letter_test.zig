//! `initial-letter` (CSS Inline 3 7; GitHub #1496): Crane said that it is supported, and laid such a letter out as any other. The places are asked as a page asks them, of a rule for the ::first-letter that
//! comes, changes and goes; src/platform/kit/html_layout/first_letter_test.zig has them one by one.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn places() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const rule = document.head.appendChild(document.createElement('style'));
        \\const p = document.body.appendChild(document.createElement('div'));
        \\p.style.cssText = 'font: 20px/24px serif; width: 230px; position: absolute; top: 0; left: 0';
        \\p.innerHTML = 'H<i>bc</i><br><i>def</i><br><i>ghi</i><br><i>jkl</i><br><i>mno</i>';
        \\const said = [], ask = (what) => {
        \\  const at = [...p.querySelectorAll('i')].map((e) => e.getBoundingClientRect());
        \\  const first = at[0].left, beside = at.filter((r) => r.left === first).length;
        \\  // The letter is 24 (N - 1) px higher than a capital of the text, which is 20 * 1341 / 2048 px, and as wide as its H.
        \\  said.push(`${what}: ${p.offsetHeight} high, the text from ${Math.round(at[0].top - at[0].height / 2 + 11.5)} and ${first.toFixed(1)} on, ${beside} lines beside it`);
        \\};
        \\const letter = (value) => { rule.textContent = `div::first-letter { initial-letter: ${value}; font-size: 100px; line-height: 50px }`; };
        \\for (const value of ['3', '3 2', '3 raise', '3 drop', '2']) { letter(value); ask(value); }
        \\p.style.lineHeight = '30px'; ask('on higher lines'); p.style.lineHeight = '24px';
        \\p.firstChild.data = 'I'; ask('another letter'); p.firstChild.data = 'H';
        \\rule.textContent = 'div::first-letter { initial-letter: normal }'; ask('normal');
        \\rule.textContent = ''; ask('none');
    );
    const answer = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\3: 120 high, the text from 1 and 62.0 on, 3 lines beside it
        \\3 2: 144 high, the text from 25 and 62.0 on, 2 lines beside it
        \\3 raise: 168 high, the text from 49 and 62.0 on, 1 lines beside it
        \\3 drop: 120 high, the text from 1 and 62.0 on, 3 lines beside it
        \\2: 120 high, the text from 1 and 37.6 on, 2 lines beside it
        \\on higher lines: 150 high, the text from 4 and 43.7 on, 2 lines beside it
        \\another letter: 120 high, the text from 1 and 14.8 on, 2 lines beside it
        \\normal: 120 high, the text from 1 and 14.4 on, 1 lines beside it
        \\none: 120 high, the text from 1 and 14.4 on, 1 lines beside it
    , answer);
}

test "an initial letter is as high as its lines, and the lines beside it go around it, whatever becomes of its rule" {
    try helpers.onFreshThread(places);
}

fn inWebFont() !void {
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
    try page.run(
        \\var said = 'nothing';
        \\const ask = async () => {
        \\  const face = new FontFace('own', Uint8Array.from(atob(file), (c) => c.charCodeAt(0))); document.fonts.add(face); await face.load();
        \\  document.head.appendChild(document.createElement('style')).textContent = 'div { font: 20px/24px own; width: 230px } div::first-letter { initial-letter: 3 }';
        \\  const out = [];
        \\  for (const letter of 'HJQg') {
        \\    document.body.innerHTML = `<div>${letter}<i>bc</i><br><i>def</i><br><i>ghi</i><br><i>jkl</i><br><i>mno</i></div>`;
        \\    const at = [...document.querySelectorAll('i')].map((e) => e.getBoundingClientRect().left - document.body.firstChild.getBoundingClientRect().left);
        \\    out.push(`${letter}: ${Math.round(at[0])} px, ${at.filter((x) => x === at[0]).length} lines`);
        \\  }
        \\  return out.join('\n');
        \\};
        \\ask().then((text) => { said = text; }, (e) => { said = String(e); });
    );
    try page.settle();
    const answer = try page.evaluate("said");
    defer allocator.free(answer);
    // (Chrome 160, whose boxes end at whole px: 52, 29, 66 and 42 px; 3, 3, 4 and 4 lines.)
    try testing.expectEqualStrings(
        \\H: 51 px, 3 lines
        \\J: 29 px, 3 lines
        \\Q: 65 px, 4 lines
        \\g: 41 px, 4 lines
    , answer);
}

test "an initial letter in a font of the page's own is as large as what is seen of it, and a tail has the next line beside it" {
    try helpers.onFreshThread(inWebFont);
}
