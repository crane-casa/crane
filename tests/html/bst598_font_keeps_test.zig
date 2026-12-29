//! A text keeps the font of the page's own that it has (GitHub #514): one with an axis for optical sizes when a better face of its family came and went again,
//! and one that a frame's script made for the page when the frame goes.
//!
//! Beside Crane three browsers were asked, with fonts of WPT's: Chrome 160.0.8195.19, Firefox 162.0 and Safari 27.3. All three keep a face of a frame that is gone,
//! and its font. Firefox and Safari take the font with sizes again at once, and Chrome not at all. A face that could not be loaded hides the others of its family in all
//! three, in their own pages and in a frame's; in Crane it does not (CSS Fonts 4 5.2 step 3, "treated as not present in the family"; evt657_web_fonts_test.zig).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

/// `file`: base64 of a font with the axes `wght` and `opsz`. `said`: what is wrong, or "ok".
const before =
    \\globalThis.said = null;
    \\const bytes = Uint8Array.from(atob(file), (c) => c.charCodeAt(0)), text = document.body.appendChild(document.createElement('span')); text.textContent = 'three'; text.style.font = '40px monospace';
    \\const wide = () => text.getBoundingClientRect().width.toFixed(2), none = wide(), turns = async () => { for (let i = 0; i < 4; i++) await new Promise((r) => setTimeout(r)); };
    \\const rows = [], is = (what, want) => { const got = wide(); if (got !== want) rows.push(`${what}: ${got} for ${want}`); };
;

const sizes = before ++
    \\
    \\(async () => {
    \\  text.style.font = '40px sizes, monospace'; document.fonts.add(await new FontFace('sizes', bytes, { weight: '700' }).load()); const own = wide(); if (own === none) rows.push('the font is not there');
    \\  // One of the text's own weight goes before it, and is not loaded: the text has the next font of its list.
    \\  const better = new FontFace('sizes', 'url(nowhere.woff)'); document.fonts.add(better); is('a better face', none); document.fonts.delete(better); is('which goes', own);
    \\  // So it is of a text that has another size meanwhile.
    \\  text.style.fontSize = '20px'; const small = wide(); document.fonts.add(better); text.style.fontSize = '40px'; is('again, and larger', none); document.fonts.delete(better); is('which goes, too', own); text.style.fontSize = '20px'; is('and small again', small);
    \\  said = rows.join('; ') || 'ok';
    \\})().catch((x) => { said = 'threw ' + x; });
;

const frames = before ++
    \\
    \\(async () => {
    \\  const to = (frame, page) => new Promise((r) => { frame.onload = r; frame.srcdoc = page; });
    \\  for (const [how, go] of [['a frame that is removed', (frame) => frame.remove()], ['a frame that shows another page', (frame) => to(frame, '<p>another')]]) {
    \\    const frame = document.body.appendChild(document.createElement('iframe')); await to(frame, '<p>one'); text.style.font = `40px "${how}", monospace`;
    \\    await (async () => { document.fonts.add(await new frame.contentWindow.FontFace(how, bytes).load()); })(); const own = wide(), size = document.fonts.size; if (own === none) rows.push(how + ': the font is not there');
    \\    await go(frame); is(how, own); await turns(); collectNow(); await turns(); collectNow(); is(how + ', later', own);
    \\    // Each text is asked for its fonts again where another one comes, and where it is laid out anew.
    \\    document.fonts.add(await new FontFace('another', bytes).load()); is(how + ', when another font comes', own); document.body.style.display = 'none'; document.body.offsetWidth; document.body.style.display = ''; is(how + ', laid out anew', own);
    \\    if (document.fonts.size !== size + 1) rows.push(`${how}: ${document.fonts.size} faces for ${size + 1}`); if (!document.fonts.check(`40px "${how}"`)) rows.push(how + ': its font is to be loaded');
    \\  }
    \\  // One that has no font by then gets none any more: it is as one that cannot be loaded, and the text has the family's next.
    \\  const frame = document.body.appendChild(document.createElement('iframe')); await to(frame, '<p>one'); text.style.font = '40px late, monospace'; document.fonts.add(await new FontFace('late', bytes, { weight: '700' }).load()); const own = wide();
    \\  document.fonts.add(new frame.contentWindow.FontFace('late', 'url(nowhere.woff)')); is('one of a frame that is not loaded', none); frame.remove(); is('whose frame goes', own); await turns(); collectNow(); is('whose frame went', own);
    \\  said = rows.join('; ') || 'ok';
    \\})().catch((x) => { said = 'threw ' + x; });
;

// (WPT css/css-fonts/variations/variable-opsz-size-adjust.html, by the widths alone.)
const adjusted = before ++
    \\
    \\(async () => {
    \\  // (The font has no "h".)
    \\  text.textContent = 'tree'; const url = `url(data:font/ttf;base64,${file})`; document.head.appendChild(document.createElement('style')).textContent = `@font-face { font-family: plain; src: ${url} } @font-face { font-family: adjusted; src: ${url}; size-adjust: 200% }`;
    \\  await Promise.all([document.fonts.load('40px plain'), document.fonts.load('20px adjusted')]); text.style.font = '40px plain'; const own = wide(); if (own === none) rows.push('the font is not there');
    \\  text.style.font = '20px adjusted'; is('drawn twice as large', own); text.style.fontVariationSettings = '"opsz" 14'; const set = wide(); text.style.font = '40px plain'; text.style.fontVariationSettings = '"opsz" 14'; is('with a size of its own', set);
    \\  said = rows.join('; ') || 'ok';
    \\})().catch((x) => { said = 'threw ' + x; });
;

fn says(script: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/platform/fixtures/fonts/inter-headline.ttf", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const text = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer testing.allocator.free(text);
    const source = try std.fmt.allocPrint(testing.allocator, "globalThis.file = '{s}';", .{encoder.encode(text, bytes)});
    defer testing.allocator.free(source);
    try page.run(source);
    try page.run(script);
    const give: give_up.Deadline = .default();
    while (true) {
        const said = try page.evaluate("String(said)");
        defer testing.allocator.free(said);
        if (!std.mem.eql(u8, said, "null")) return testing.expectEqualStrings("ok", said);
        try give.check("the page's widths");
        try page.turn();
    }
}

fn ofSizes() !void {
    try says(sizes);
}

fn ofFrames() !void {
    try says(frames);
}

test "bst598 font keeps: a font with sizes is the text's again when a better face of its family has gone" {
    try helpers.onFreshThread(ofSizes);
}

test "bst598 font keeps: a face that a frame made for the page keeps its font when the frame goes" {
    try helpers.onFreshThread(ofFrames);
}

fn ofAdjusted() !void {
    try says(adjusted);
}

test "a font with an axis for optical sizes has the letters of the size that `size-adjust` has it drawn in (CSS Fonts 5 4.2; GitHub #717)" {
    try helpers.onFreshThread(ofAdjusted);
}
