//! `font-variant-caps` with the installed fonts, which have no small capitals of their own (CSS Fonts 4 6.6, `font-synthesis-small-caps`), and `font-kerning: none`: how wide a text is with
//! them, on a line, in a canvas and where a script changes it (GitHub #717).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn capitals() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>span { font: 2048px serif }</style><span id=t>Ab</span>';
        \\const t = document.getElementById('t'), wide = () => Math.round(t.getBoundingClientRect().width);
        \\const is = (what, want) => { if (Math.abs(wide() - want) > 1) throw new Error(what + ': ' + wide() + ' and not ' + want); };
        \\// Liberation Serif: A is 1479 of 2048 units wide, B 1366 and b 1024; a small capital is seven tenths of one.
        \\is('as written', 1479 + 1024);
        \\for (const [value, want] of [['small-caps', 1479 + 956], ['petite-caps', 1479 + 956], ['all-small-caps', 1035 + 956], ['all-petite-caps', 1035 + 956], ['unicase', 1035 + 1024], ['titling-caps', 1479 + 1024], ['normal', 1479 + 1024]]) {
        \\  t.style.fontVariantCaps = value;
        \\  is(value, want);
        \\}
        \\t.style.font = 'small-caps 2048px serif'; is('by the shorthand', 1479 + 956);
        \\t.style.fontSynthesisSmallCaps = 'none'; is('none is made', 1479 + 1024);
        \\t.style.fontSynthesisSmallCaps = ''; is('one is made', 1479 + 956);
        \\// The text is what it was.
        \\if (t.innerText !== 'Ab') throw new Error(t.innerText);
        \\t.style.font = ''; t.textContent = 'AV'; const pair = wide();
        \\t.style.fontKerning = 'none'; is('without kerning', 1479 + 1479);
        \\if (!(pair < 1479 + 1479 - 100)) throw new Error('a pair: ' + pair);
        \\t.style.fontKerning = 'normal'; is('with it again', pair);
    );
    try page.run(
        \\{ const c = document.createElement('canvas').getContext('2d'), wide = (text) => Math.round(c.measureText(text).width);
        \\const is = (what, own, want) => { if (Math.abs(own - want) > 1) throw new Error('canvas, ' + what + ': ' + own + ' and not ' + want); };
        \\c.font = '2048px serif'; is('as written', wide('Ab'), 1479 + 1024);
        \\c.fontVariantCaps = 'small-caps'; is('small-caps', wide('Ab'), 1479 + 956);
        \\c.fontVariantCaps = 'unicase'; is('unicase', wide('Ab'), 1035 + 1024);
        \\c.fontVariantCaps = 'normal'; is('normal', wide('Ab'), 1479 + 1024);
        \\c.font = 'small-caps 2048px serif'; is('by the font', wide('Ab'), 1479 + 956);
        \\c.fontVariantCaps = 'all-small-caps'; is('all', wide('Ab'), 1035 + 956);
        \\c.fontVariantCaps = 'normal'; c.font = '2048px serif'; c.fontKerning = 'none'; is('without kerning', wide('AV'), 1479 + 1479);
        \\c.fontKerning = 'auto'; if (!(wide('AV') < 1479 + 1479 - 100)) throw new Error('canvas, a pair: ' + wide('AV')); }
    );
}

test "small capitals are made of the capitals where a font has none, and no kerning is none" {
    try helpers.onFreshThread(capitals);
}
