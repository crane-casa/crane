//! Text in Armenian, Georgian, Hebrew, Greek with its breathings, the phonetic alphabet, Braille and old Cyrillic has the width of its own
//! letters (GitHub #514). Each of them was as wide as an "n", in a font that has the letter and in one for which another stands in.
//!
//! The figures are Chrome 160's on Linux, with the fonts that the kit has the widths of (Liberation 2.1.5, DejaVu 2.37). Firefox 162 and Safari
//! 27.3's WebKit have the same with these fonts, to 0.2 px and to 0.4 px. What a face takes away between a Greek letter with a breathing and its
//! neighbour is not known here, nor what Liberation Sans does between two Hebrew ones: less than a hundredth of such a text.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn widths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const answer = try page.evaluate(
        \\(() => { const phrases = ['Բոլոր մարդիկ ծնվում են ազատ ու հավասար', 'ყველა ადამიანი იბადება თავისუფალი', 'כל בני האדם נולדו בני חורין ושווים', 'Ἐν ἀρχῇ ἦν ὁ λόγος, καὶ ὁ λόγος ἦν πρὸς τὸν θεόν', '/ðə ˈnɔːθ wɪnd ænd ðə ˈsʌn wɚ dɪsˈpjuːtɪŋ/', 'ᴀ ʙ ᴄ ᴅ ᴇ ᵃ ᵇ ᶜ ᴬ ᴮ', '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏ ⣾⣽⣻', 'Ԛ ԛ Ԝ ԝ Ԥ ԥ'];
        \\const widths = { '16px "Times New Roman"': [376.31, 295.59, 206.06, 322.86, 273.14, 101.11, 156.34, 89.83], 'bold 16px "Times New Roman"': [377.86, 315.5, 206.73, 333.84, 286.02, 105.39, 166.5, 97.13],
        \\  '16px Arial': [378.98, 296.94, 224.83, 356.86, 304.61, 112.64, 156.8, 93.84], 'bold 16px Arial': [380.53, 316.84, 243.7, 384.67, 326.83, 118.78, 166.95, 100.22],
        \\  '16px "Courier New"': [409.92, 312.41, 326.45, 460.88, 403.27, 182.44, 161.95, 110.03], '16px monospace': [366.05, 317.89, 239.86, 462.38, 404.58, 175.69, 161.98, 110.31],
        \\  '16px "DejaVu Sans"': [382.83, 298.86, 230.39, 404.86, 339.36, 123.69, 157.44, 100.7], '16px "DejaVu Serif"': [386.03, 319.59, 212.58, 408.73, 338.08, 123.8, 157.44, 102.55] };
        \\const span = document.createElement('span'); span.style.whiteSpace = 'pre'; document.body.append(span); const off = [];
        \\for (const font in widths) { span.style.font = font; phrases.forEach((phrase, i) => { span.textContent = phrase; const is = span.getBoundingClientRect().width, want = widths[font][i], pairs = i === 2 || i === 3 ? want * 0.006 : 0;
        \\  if (Math.abs(is - want) > 0.05 + pairs) off.push(font + ' ' + phrase + ': ' + is.toFixed(2) + ' for ' + want); }); }
        // Its marks stand on a letter and take no room.
        \\span.style.font = '100px Arial'; const wide = (text) => { span.textContent = text; return span.getBoundingClientRect().width; };
        \\if (wide('שָׁלוֹם') !== wide('שלום')) off.push('marks: ' + wide('שָׁלוֹם') + ' for ' + wide('שלום'));
        \\return off.length ? off.length + ' of 65 off: ' + off.slice(0, 12).join('; ') : 'ok'; })()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "evt657 script widths: text in seven more scripts is as wide as its own letters" {
    try helpers.onFreshThread(widths);
}
