//! A length in ch, ex or cap is made of the font that its element's text is in: the width of the "0", the height of the small letters and of
//! the capitals (CSS Values 4 6.1.1). ch and ex were half an em whatever the font was, and cap was dropped (GitHub #1207, #1200), so a column
//! with `max-width: 65ch` was a tenth too narrow in a sans-serif font, and a box of 80ch did not hold 80 letters of a font of one width.
//!
//! The figures are those of Chrome 160 on Linux; Firefox 162 has the same to a tenth of a px. (Of a "0" set upright in vertical text Firefox
//! has the em, as the specification says for a font that has no height for it, and Chrome the ascent and the descent.)
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// Runs `source` as the body of an async function, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator,
        \\globalThis.said = 'not yet'; (async () => {{ try {{
        \\{s}
        \\said = off.length ? off.join('\n') : 'ok'; }} catch (e) {{ said = String(e && e.stack || e); }} }})(); ''
    , .{source});
    defer testing.allocator.free(script);
    try page.run(script);
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

const tools =
    \\const off = [], make = (parent, css) => { const e = document.createElement('div'); e.style.cssText = css; parent.append(e); return e; };
    \\const width = (css) => { const e = make(document.body, css), is = getComputedStyle(e).width; e.remove(); return is; };
    \\const step = (name, is, want) => { const a = is.split(' '), b = want.split(' '); if (a.length !== b.length || a.some((x, i) => x !== b[i] && !(Math.abs(parseFloat(x) - parseFloat(b[i])) <= 0.05 && x.endsWith('px') && b[i].endsWith('px')))) off.push(name + ': ' + is + ' for ' + want); };
    \\
;

fn units() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try check(page, tools ++
        \\for (const [font, want] of [['"Times New Roman"', '50px 45.89px 65.47px 100px'], ['Arial', '55.61px 52.83px 68.8px 100px'], ['bold Arial', '55.61px 52.83px 68.8px 100px'], ['"Courier New"', '60.01px 52.83px 65.86px 100px'], ['monospace', '60.2px 54.69px 72.9px 100px'],
        \\  ['no-such-family, Arial', '55.61px 52.83px 68.8px 100px'], ['no-such-family', '50px 45.89px 65.47px 100px'], ['bold "DejaVu Sans"', '69.58px 54.69px 72.9px 100px']]) { const bold = font.startsWith('bold ');
        \\  step(font, ['ch', 'ex', 'cap', 'ic'].map((unit) => width('font: ' + (bold ? 'bold ' : '') + '100px ' + font.slice(bold ? 5 : 0) + '; width: 1' + unit)).join(' '), want); }
        \\step('calc', width('font: 100px Arial; width: calc(1ch + 2ex - 10px)'), '151.27px'); step('min', width('font: 100px Arial; width: min(1ch, 20px)'), '20px');
        \\step('a column', width('font: 16px Arial; max-width: 65ch'), '578.4px');
        // The font of a font is its parent's; what is inherited is a length.
        \\const box = make(document.body, 'font: 20px Arial');
        \\{ const e = make(box, 'font: 2ch "Courier New"; width: 1ch'); step('of its parent', getComputedStyle(e).fontSize + ' ' + getComputedStyle(e).width, '22.25px 13.35px'); }
        \\{ const e = make(box, 'font: 20px "Courier New"; line-height: 2ch; letter-spacing: 1ex; text-indent: 1ch'), i = make(e, 'font: 40px Arial');
        \\  step('inherited', [getComputedStyle(e).lineHeight, getComputedStyle(e).letterSpacing, getComputedStyle(i).letterSpacing, getComputedStyle(i).textIndent].join(' '), '24px 10.57px 10.57px 12px'); }
        // Of the root element's font.
        \\document.documentElement.style.font = '20px Arial'; step('of the root', ['rch', 'rex', 'rcap', 'ric'].map((unit) => width('font: 30px "Courier New"; width: 10' + unit)).join(' '), '111.23px 105.66px 137.6px 200px');
        \\document.documentElement.style.font = '20px "Courier New"'; step('of another root', ['rch', 'rex', 'rcap'].map((unit) => width('font: 30px Arial; width: 10' + unit)).join(' '), '120.02px 105.66px 131.73px');
        \\document.documentElement.style.width = '10rch'; step('the root itself', getComputedStyle(document.documentElement).width, '120.02px'); document.documentElement.style.cssText = '';
        \\CSS.registerProperty({ name: '--l', syntax: '<length>', inherits: true, initialValue: '0px' });
        \\{ const e = make(document.body, 'font: 100px Arial; --l: 2ch; --m: 1ch'), i = make(e, 'font: 100px "Courier New"; width: var(--l); min-width: var(--m)'); step('a custom property', [getComputedStyle(e).getPropertyValue('--l'), getComputedStyle(i).width, getComputedStyle(i).minWidth].join(' '), '111.23px 111.23px 60.01px'); }
        \\{ const e = make(document.body, 'font: 100px Arial; width: 1ch'), is = [getComputedStyle(e).width]; e.style.fontFamily = '"Courier New"'; is.push(getComputedStyle(e).width); e.style.font = 'bold 100px "DejaVu Sans"'; is.push(getComputedStyle(e).width); step('another font', is.join(' '), '55.61px 60.01px 69.58px'); }
        \\{ const e = make(document.body, 'writing-mode: vertical-rl; font: 100px Arial; height: 1ch'), u = make(document.body, 'writing-mode: vertical-rl; text-orientation: upright; font: 100px Arial; height: 1ch'); step('vertical', getComputedStyle(e).height + ' ' + getComputedStyle(u).height, '55.61px 100px'); }
        \\{ const s = document.createElement('style'); s.textContent = '.p { font: 100px Arial } .p::before { content: "x"; display: block; width: 1ch; font-family: "Courier New" }'; document.head.append(s); const e = make(document.body, ''); e.className = 'p'; step('::before', getComputedStyle(e, '::before').width, '60.01px'); }
        \\{ const e = make(document.body, 'font: 100px "Times New Roman"; font-size-adjust: from-font'); const is = [getComputedStyle(e).fontSizeAdjust]; for (const metric of ['cap-height', 'ch-width']) { e.style.fontSizeAdjust = metric + ' from-font'; is.push(getComputedStyle(e).fontSizeAdjust); } if (is.join(', ') !== '0.458984, cap-height 0.654785, ch-width 0.5') off.push('from-font ' + is.join(', ')); }
        \\{ const e = make(document.body, 'width: 1cap'); if (e.style.width !== '1cap') off.push('the declaration ' + e.style.width); }
        \\const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), rect = document.createElementNS('http://www.w3.org/2000/svg', 'rect'); svg.style.font = '100px Arial'; svg.append(rect); document.body.append(svg);
        \\step('SVG', ['ex', 'ch', 'cap'].map((unit) => { rect.setAttribute('width', '1' + unit); return rect.width.baseVal.value + 'px'; }).join(' '), '52.83px 55.61px 68.8px');
        \\const tenOf = (style, root) => { document.documentElement.style.cssText = root || ''; const b = make(document.body, style), s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), r = document.createElementNS('http://www.w3.org/2000/svg', 'rect'); b.append(s); s.append(r); return ['lh', 'rlh'].map((unit) => { r.setAttribute('width', '10' + unit); const css = make(b, 'width: 10' + unit).getBoundingClientRect().width, svg = r.width.baseVal.value; r.width.baseVal.value = css * 2; return `${svg} ${Math.abs(svg - css) < 0.01} ${r.width.baseVal.valueInSpecifiedUnits}`; }).join(', '); };
        \\step('SVG, a line of the font', tenOf('font: 20px "Times New Roman"'), '230 true 20, 180 true 20');
        \\step('SVG, a line that is said', tenOf('font: 20px/1.5 Arial', 'font: 10px Arial; line-height: 17px'), '300 true 20, 170 true 20'); document.documentElement.style.cssText = '';
        // As many letters as the box has room for, and one more.
        \\const p = make(document.body, 'font: 20px "Courier New"; line-height: 20px; width: 8ch'); p.textContent = 'aa aa aa'; const lines = [p.getBoundingClientRect().height]; p.textContent = 'aa aa aaa'; lines.push(p.getBoundingClientRect().height); if (lines.join(' ') !== '20 40') off.push('lines ' + lines.join(' '));
    );
}

test "a length in ch, ex or cap is made of its element's font" {
    try helpers.onFreshThread(units);
}

fn laterFont() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const encoded = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer testing.allocator.free(encoded);
    const page = try helpers.Page.open();
    defer page.close();
    const font = try std.fmt.allocPrint(testing.allocator, "globalThis.ahem = Uint8Array.from(atob('{s}'), (c) => c.charCodeAt(0));", .{encoder.encode(encoded, bytes)});
    defer testing.allocator.free(font);
    try page.run(font);
    try check(page, tools ++
        \\const e = make(document.body, 'font: 100px late, "Courier New"; width: 1ch'), i = make(e, 'width: 1cap'), h = make(document.body, 'display: none; font: 100px late; width: 1ex'), b = make(document.body, 'font: 100px Arial; width: 1ch');
        \\const s = document.createElement('style'); s.textContent = '.p::before { content: "x"; display: block; width: 1ch }'; document.head.append(s); const p = make(document.body, 'font: 100px late'); p.className = 'p';
        \\const all = () => [...[e, i, h, b].map((x) => getComputedStyle(x).width), getComputedStyle(p, '::before').width, e.getBoundingClientRect().width + 'px'].join(' ');
        \\step('before the font', all(), '60.01px 65.86px 45.89px 55.61px 50px 60.01px');
        \\const face = new FontFace('late', ahem); document.fonts.add(face); await face.load(); step('loaded', all(), '100px 80px 80px 55.61px 100px 100px');
        \\const greek = new FontFace('greek', ahem, { unicodeRange: 'U+370-3FF' }); document.fonts.add(greek); await greek.load(); step('one without a space', width('font: 100px greek, Arial; width: 1ch'), '55.61px');
        \\document.fonts.delete(face); step('taken away', all(), '60.01px 65.86px 45.89px 55.61px 50px 60.01px');
        // One that a style sheet names.
        \\const rule = document.createElement('style'); const src = 'src: url(data:font/ttf;base64,' + btoa(String.fromCharCode(...ahem)) + ')'; rule.textContent = `@font-face { font-family: ruled; ${src} } @font-face { font-family: half; ${src}; size-adjust: 50% }`; document.head.append(rule);
        // It is at hand, its address being its data, and so it is this length's as it would be a text's (GitHub #2334). Chrome 160, Firefox 162 and Safari 27.3 have Arial's until the script is over,
        // though a text in the same font has it at once in each of them; and of a file that is kept from before Chrome and Safari have the length at once too.
        \\const r = make(document.body, 'font: 100px ruled, Arial; width: 1ch'); step('named', getComputedStyle(r).width, '100px'); document.body.offsetWidth; step('named, and a box asked for', getComputedStyle(r).width, '100px');
        \\await document.fonts.load('100px ruled'); step('asked for', getComputedStyle(r).width, '100px'); await document.fonts.load('100px half'); step('half as large', width('font: 100px half; width: 1ch'), '50px'); rule.remove(); step('and its rule gone', getComputedStyle(r).width, '55.61px');
        // A box without a text has the font loaded that a length of it is made of (CSS Fonts 4 5.1).
        \\const bare = document.createElement('style'); bare.textContent = `@font-face { font-family: bare; ${src} } @font-face { font-family: idle; ${src} }`; document.head.append(bare);
        \\const q = make(document.body, 'font: 100px bare, Arial; width: 1ch'); make(document.body, 'font: 100px idle; width: 10px'); for (let n = 0; n < 50 && getComputedStyle(q).width !== '100px'; n++) await new Promise((r) => requestAnimationFrame(() => setTimeout(r)));
        \\step('without a text', getComputedStyle(q).width, '100px'); if ([...document.fonts].map((f) => f.family + ' ' + f.status).join(', ') !== 'bare loaded, idle unloaded, greek loaded') off.push([...document.fonts].map((f) => f.family + ' ' + f.status).join(', '));
    );
}

test "a font that loads later gives the lengths that are made of it their size, and one that goes takes it" {
    try helpers.onFreshThread(laterFont);
}

/// How many styles were made in the document so far (Debug builds: the engine's `resolutions`).
fn stylesOf(page: helpers.Page) usize {
    const engine = dom.style.hooks.engineOf(page.browser.current_context.?.document_instance.?) orelse return 0;
    return if (builtin.mode == .debug) (engine.rare orelse return 0).resolutions else 0;
}

/// How many styles `source` had made, and how often the layout was asked what a font is like.
fn worksOf(page: helpers.Page, source: []const u8) !struct { styles: usize, asked: u64 } {
    const adapter = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    const styles = stylesOf(page);
    const asked = platform.adapter.textMetricsAsked(adapter);
    try check(page, source);
    return .{ .styles = stylesOf(page) - styles, .asked = platform.adapter.textMetricsAsked(adapter) - asked };
}

fn whoAsks() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (platform.capabilities.font_decoding == .unsupported) return error.SkipZigTest;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const encoded = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer testing.allocator.free(encoded);
    const page = try helpers.Page.open();
    defer page.close();
    const font = try std.fmt.allocPrint(testing.allocator, "globalThis.ahem = Uint8Array.from(atob('{s}'), (c) => c.charCodeAt(0));", .{encoder.encode(encoded, bytes)});
    defer testing.allocator.free(font);
    try page.run(font);
    // 300 elements in twenty fonts, none with a length made of one: nobody asks for their styles. (Whether `late0` is an installed font's name is asked when a
    // face of it comes, and once for the texts whose list names it: it would hide that one, GitHub #514.)
    const plain = try worksOf(page, tools ++
        \\globalThis.box = make(document.body, 'font: 16px/1.5 Arial'); for (let i = 0; i < 300; i++) make(box, `font: ${10 + i % 20}px late${i % 20}, Arial; width: 10em; height: 2rem; margin: 1vw`).textContent = 'x';
        \\if (!(box.getBoundingClientRect().height > 0)) off.push('no height'); const face = new FontFace('late0', ahem); document.fonts.add(face); await face.load(); if (!(box.getBoundingClientRect().height > 0)) off.push('no height');
    );
    errdefer std.debug.print("asked {d} times\n", .{plain.asked});
    try testing.expect(plain.asked <= 3);
    // One font for a hundred lengths is asked for once, by the few that have such a length.
    const some = try worksOf(page, tools ++
        \\const list = box.children; for (let i = 0; i < 30; i++) list[i * 10].style.width = '20ch'; if (getComputedStyle(list[10]).width !== '222.461px' && Math.abs(parseFloat(getComputedStyle(list[10]).width) - 222.46) > 0.05) off.push(getComputedStyle(list[10]).width); void box.getBoundingClientRect().height;
    );
    // (Two families, `late0` and `late10`, that the layout is asked for in vain, and Arial once for each list.)
    try testing.expect(some.asked >= 2 and some.asked <= 6);
    // Another font that loads has those thirty made again and no other.
    const later = try worksOf(page, tools ++
        \\const face = new FontFace('late10', ahem); document.fonts.add(face); await face.load(); void box.getBoundingClientRect().height; const is = getComputedStyle(box.children[10]).width; if (is !== '400px') off.push('with the font ' + is);
    );
    if (builtin.mode == .debug) try testing.expect(later.styles >= 30 and later.styles <= 70);
}

test "a font's figures are asked for by a length that is made of them and by nothing else" {
    try helpers.onFreshThread(whoAsks);
}
