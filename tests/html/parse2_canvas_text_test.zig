//! measureText() (HTML 4.12.5.1.5, "text preparation algorithm", and 4.12.5.1.12): a canvas said that every text is 0 wide, where the layout knows how wide it
//! is (GitHub #1442).
//!
//! The widths are Chrome 160's and Firefox 162's on Linux, whose fonts the layout measures with (wpt-results/lanes/parse2/evidence/canvas-measure-linux.txt).
//! Both set each letter on whole pixels there and say so - 2, 65 and 69 for the edges of an "X" - where these are the edges of the letters themselves, as
//! Chrome has them on macOS: the figures of the font files. The two have baselines of their own (html.canvas_text), and these are the specification's.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\globalThis.context = document.createElement('canvas').getContext('2d');
    \\const round = (n) => Math.round(n * 1000) / 1000 || 0;
    \\globalThis.measure = (text, style, names) => {
    \\  context.save(), context.font = '100px Arial', Object.assign(context, style);
    \\  const metrics = context.measureText(text);
    \\  context.restore();
    \\  return names.map((name) => round(metrics[name])).join();
    \\};
    \\globalThis.width = (text, style) => measure(text, style, ['width']);
    \\// What the letters cover: from the point where the text is set to the left, to the right, up and down.
    \\globalThis.covers = (text, style) => measure(text, style, ['Left', 'Right', 'Ascent', 'Descent'].map((side) => 'actualBoundingBox' + side));
    \\globalThis.lines = (text, style) => measure(text, style, ['fontBoundingBoxAscent', 'fontBoundingBoxDescent', 'emHeightAscent', 'emHeightDescent', 'hangingBaseline', 'alphabeticBaseline', 'ideographicBaseline']);
;

const rows = [_][2][]const u8{
    .{ "width('X')", "66.699" },
    .{ "width('')", "0" },
    .{ "width('Hello World')", "514.99" },
    .{ "width('AV')", "125.977" },
    // White space is spaces, and each of them counts.
    .{ "width(' ')", "27.783" },
    .{ "width(' X ')", "122.266" },
    .{ "width('a  b')", "166.797" },
    .{ "width('a\\t\\n\\f\\rb')", "222.363" },
    .{ "width('a\\vb')", "139.014" },
    // What nobody sees has no width.
    .{ "width('\\0') + ' ' + width('a\\0b')", "0 111.23" },
    .{ "width('a\\u00adb') + ' ' + width('a\\u200bb')", "111.23 111.23" },
    .{ "width('e\\u0301')", "55.615" },
    .{ "width('\\u201cX\\u201d')", "133.301" },
    .{ "width('Xx', { font: '16px serif' })", "19.555" },
    .{ "width('Xx', { font: '16px monospace' })", "19.266" },
    .{ "width('Xx', { font: '16px no-such-font, sans-serif' })", "18.672" },
    .{ "width('Xx', { font: 'bold 16px sans-serif' })", "19.555" },
    .{ "width('Xx', { font: '12pt Arial' })", "18.672" },
    .{ "width('Xx', { font: '20px/3 Arial' })", "23.34" },
    .{ "width('Xx', { font: '0px Arial' })", "0" },
    .{ "width('Xx', { font: 'none of that' })", "116.699" },
    .{ "width('Hello World', { letterSpacing: '3px' })", "547.99" },
    .{ "width('Hello World', { letterSpacing: '0.1em' })", "624.99" },
    .{ "width('Hello World', { letterSpacing: '-2px' })", "492.99" },
    .{ "width('Hello World', { wordSpacing: '3px' })", "517.99" },
    .{ "width('Hello World', { wordSpacing: '1em' })", "614.99" },
    // An em is one of the font that the text is set in, whichever was said first.
    .{ "width('Hello World', { letterSpacing: '1em', font: '50px Arial' })", "807.495" },
    // The state that restore() brings back has its own font.
    .{ "(() => { context.save(); context.font = '100px Arial'; const wide = context.measureText('X').width; context.restore(); return round(wide) + ' ' + round(context.measureText('X').width); })()", "66.699 6.67" },
    .{ "covers('X')", "-2.246,64.6,68.799,0" },
    .{ "covers('x')", "-1.123,48.926,52.832,0" },
    .{ "covers('gjp')", "-4.199,129.248,72.461,20.752" },
    .{ "covers('Hello World')", "-8.203,508.545,72.461,0.977" },
    .{ "covers('_')", "1.514,56.738,-13.525,19.873" },
    .{ "covers('\\u00c5')", "-0.195,66.504,87.256,0" },
    .{ "covers('\\u2026')", "-13.574,86.426,10.693,0" },
    .{ "covers('\\u201cX')", "-3.662,97.9,68.799,0" },
    .{ "covers('\\u20ac')", "-0.781,54.199,69.824,0.977" },
    // A space covers nothing, and moves what is behind it.
    .{ "covers('') + ' ' + covers(' ')", "0,0,0,0 0,0,0,0" },
    .{ "covers(' X') + ' ' + covers('X ')", "-30.029,92.383,68.799,0 -2.246,64.6,68.799,0" },
    .{ "covers('X', { font: '100px serif' })", "-2.197,70.41,65.479,0" },
    .{ "covers('X', { font: '100px monospace' })", "-0.879,59.277,72.9,0" },
    .{ "covers('X', { font: 'bold 100px Arial' })", "-0.879,65.82,68.799,0" },
    // Where the text is set, and which way it goes.
    .{ "covers('Xx', { textAlign: 'right' })", "114.453,-1.074,68.799,0" },
    .{ "covers('Xx', { textAlign: 'center' })", "56.104,57.275,68.799,0" },
    .{ "covers('Xx', { textAlign: 'end' })", "114.453,-1.074,68.799,0" },
    .{ "covers('Xx', { direction: 'rtl' })", "114.453,-1.074,68.799,0" },
    .{ "covers('Xx', { direction: 'rtl', textAlign: 'end' })", "-2.246,115.625,68.799,0" },
    .{ "covers('Xx', { direction: 'rtl', textAlign: 'left' })", "-2.246,115.625,68.799,0" },
    .{ "covers('Xx', { letterSpacing: '10px', textAlign: 'right' })", "134.453,-11.074,68.799,0" },
    .{ "covers(' ', { textAlign: 'right' })", "27.783,-27.783,0,0" },
    .{ "(() => { context.canvas.dir = 'rtl'; const said = covers('Xx') + ' ' + covers('Xx', { direction: 'ltr' }); context.canvas.removeAttribute('dir'); return said; })()", "114.453,-1.074,68.799,0 -2.246,115.625,68.799,0" },
    .{ "covers('Xx', { textBaseline: 'top' })", "-2.246,115.625,-12.233,81.031" },
    .{ "covers('Xx', { textBaseline: 'hanging' })", "-2.246,115.625,8.799,60" },
    .{ "covers('Xx', { textBaseline: 'middle' })", "-2.246,115.625,37.767,31.031" },
    .{ "covers('Xx', { textBaseline: 'ideographic' })", "-2.246,115.625,89.799,-21" },
    .{ "covers('Xx', { textBaseline: 'bottom' })", "-2.246,115.625,87.767,-18.969" },
    // The font's own figures, whatever the text is.
    .{ "lines('X') + ' ' + lines('')", "91,21,81.031,18.969,60,0,-21 91,21,81.031,18.969,60,0,-21" },
    .{ "lines('X', { font: '16px serif' })", "14,3,12.875,3.125,9.6,0,-3" },
    .{ "lines('X', { font: '0px Arial' })", "0,0,0,0,0,0,0" },
    .{ "lines('X', { textBaseline: 'top' })", "9.969,102.031,0,100,-21.031,-81.031,-102.031" },
    .{ "lines('X', { textBaseline: 'hanging' })", "31,81,21.031,78.969,0,-60,-81" },
    .{ "lines('X', { textBaseline: 'middle' })", "59.969,52.031,50,50,28.969,-31.031,-52.031" },
    .{ "lines('X', { textBaseline: 'ideographic' })", "112,0,102.031,-2.031,81,21,0" },
    .{ "lines('X', { textBaseline: 'bottom' })", "109.969,2.031,100,0,78.969,18.969,-2.031" },
    // The fonts of web-platform-tests, whose letters are squares, but for a space, a "p", which is under the baseline, and an "É", which is over it.
    .{ "[covers('X', { font: '100px Ahem' }), covers('p', { font: '100px Ahem' }), covers('\\u00c9', { font: '100px Ahem' }), covers(' ', { font: '100px Ahem' })].join(' ')", "0,100,80,20 0,100,0,20 0,100,80,0 0,0,0,0" },
    // A canvas that is no element.
    .{ "(() => { const other = new OffscreenCanvas(9, 9).getContext('2d'); other.font = '100px Arial'; const m = other.measureText('X'); return [m.width, m.fontBoundingBoxAscent].map(round).join(); })()", "66.699,91" },
    // The same text in a box.
    .{ "(() => { const box = document.body.appendChild(document.createElement('span')); box.style.cssText = 'font: 100px Arial; white-space: pre; position: absolute'; const seen = ['X', 'Hello  World', 'Wo, AV'].map((text) => { box.textContent = text; return box.getBoundingClientRect().width === (context.font = '100px Arial', context.measureText(text).width); }); box.remove(); return seen.join(); })()", "true,true,true" },
};

fn measured() !void {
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

test "parse2_canvas_text: a canvas says how wide a text is, and where its letters are (GitHub #1442)" {
    try helpers.onFreshThread(measured);
}
