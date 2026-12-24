//! Lane bind621 (GitHub #1065): a text that is not all ASCII is handed to a method many characters at a time.
//!
//! V8 keeps a text in two bytes a character when one of them is beyond Latin-1: a page's text with one curly quote, a style sheet with one icon. It
//! writes such a text as UTF-8 unit by unit, 24 instructions for each, and one of a byte each with an accent in it the same, where a text of ASCII
//! took less than one.
//!
//! - a long text of which one character is not ASCII costs a few instructions a character, whether V8 has it in one byte each or in two;
//! - whatever the text, what a method gets of it is what its code units say, pairs and lone surrogates with it, and `encode()` and `encodeInto()`
//!   write what the Encoding standard says, with room for all of it or for any part.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const instruction_count = @import("instruction_count");
const Fixture = bind621_page.Fixture;

/// The instructions that a method takes for each character of `text`, which has 200,000.
fn perCharacter(fixture: *Fixture, comptime text: []const u8) !u64 {
    const call = "globalThis.e ??= document.createElement('p'); globalThis.t = " ++ text ++ "; if (t.length !== 200000) throw new Error(t.length); 'ok'";
    try fixture.expectOk(call);
    const loop = "for (let i = 0; i < 20; i++) e.setAttribute('title', t); 'ok'";
    try fixture.expectOk(loop);
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk(loop);
    return counter.read() / (20 * 200_000);
}

test "a long text with one character that is not ASCII costs a method a few instructions for each" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const ascii = try perCharacter(&fixture, "'abcdefghij'.repeat(20000)");
    inline for (.{ "'\\u2026bcdefghij' + 'abcdefghij'.repeat(19999)", "'\\xE9bcdefghij' + 'abcdefghij'.repeat(19999)" }) |text| {
        const it = try perCharacter(&fixture, text);
        errdefer std.debug.print("{s}: {d} instructions a character, and {d} of ASCII\n", .{ text, it, ascii });
        try testing.expect(it < ascii + 12);
    }
}

/// Texts of every kind of code unit in any order, and what their UTF-8 is, by the standard's own steps.
const texts =
    \\globalThis.utf8 = (s) => {
    \\  const bytes = [], starts = [];
    \\  for (let i = 0; i < s.length; i++) {
    \\    let c = s.charCodeAt(i), at = i;
    \\    if (c >= 0xD800 && c < 0xDC00 && i + 1 < s.length && s.charCodeAt(i + 1) >= 0xDC00 && s.charCodeAt(i + 1) < 0xE000) c = 0x10000 + ((c & 0x3FF) << 10) + (s.charCodeAt(++i) & 0x3FF);
    \\    else if (c >= 0xD800 && c < 0xE000) c = 0xFFFD;
    \\    const own = c < 0x80 ? [c] : c < 0x800 ? [0xC0 | c >> 6, 0x80 | c & 63] : c < 0x10000 ? [0xE0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63] : [0xF0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63];
    \\    starts.push([at, bytes.length, i + 1, bytes.length + own.length]);
    \\    bytes.push(...own);
    \\  }
    \\  return { bytes, starts };
    \\};
    \\globalThis.next = (() => { let seed = 0x621; return (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }; })();
    \\const kinds = [() => 'abcdefghijklmnopqrstuvwxyz'.slice(0, 1 + next(26)), () => 'a', () => '\0', () => '\x7F', () => '\x80', () => '\xE9', () => '\xFF', () => '\u0100', () => '\u07FF', () => '\u0800', () => '\u2026', () => '\uFFFF', () => '\uD7FF', () => '\uE000', () => '\u{1F600}', () => '\u{10FFFF}', () => '\uD800', () => '\uDC00', () => '\uDBFF', () => '\uDFFF'];
    \\globalThis.made = (most) => { let s = '\u2026'; for (let i = next(most); i > 0; i--) s += kinds[next(next(3) ? kinds.length : 2)](); return next(2) ? s : s.slice(1) + '\u2026'; };
    \\'ok'
;

test "whatever a text is made of, a method gets its characters" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(texts);
    try fixture.expectOk(
        \\(() => {
        \\  const e = document.createElement('p'), text = document.createTextNode(''), encoder = new TextEncoder(), bad = [], hex = (s) => [...s].map((c) => c.codePointAt(0).toString(16)).join(' ');
        \\  for (let i = 0; i < 3000 && bad.length < 3; i++) {
        \\    const s = made(i % 100 === 0 ? 400 : 24), wanted = utf8(s);
        \\    // An attribute, and a text node's data, are the string that they were given.
        \\    e.setAttribute('x', s); if (e.getAttribute('x') !== s) bad.push('an attribute: ' + hex(s));
        \\    text.data = s; if (text.data !== s) bad.push('a text: ' + hex(s));
        \\    // A name that is looked up is found by it.
        \\    e.dataset.a = s; if (e.dataset.a !== s) bad.push('a data attribute: ' + hex(s));
        \\    const bytes = encoder.encode(s); if (bytes.length !== wanted.bytes.length || !bytes.every((b, k) => b === wanted.bytes[k])) bad.push('encode(): ' + hex(s) + ': ' + bytes);
        \\    // As many whole ones as there is room for.
        \\    const room = next(wanted.bytes.length + 3), into = new Uint8Array(room).fill(1), said = encoder.encodeInto(s, into);
        \\    let read = 0, written = 0; for (const [, , units, end] of wanted.starts) { if (end > room) break; read = units; written = end; }
        \\    if (said.read !== read || said.written !== written || !into.every((b, k) => b === (k < written ? wanted.bytes[k] : 1))) bad.push('encodeInto() of ' + room + ': ' + hex(s) + ': ' + said.read + ', ' + said.written + ', not ' + read + ', ' + written);
        \\  }
        \\  return bad.length ? bad.join('\n').slice(0, 900) : 'ok';
        \\})()
    );
}

test "a text of two bytes a character says the same as a style sheet, a document and a URL" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, wanted) => { if (got !== wanted) bad.push(what + ': ' + got + ', not ' + wanted); };
        \\  const long = '.a::before { content: "\u2026"; color: red }' + '.b { top: 1px }'.repeat(500) + '.\u4e2d { left: 0 }';
        \\  const s = new CSSStyleSheet(); s.replaceSync(long);
        \\  is('rules', s.cssRules.length, 502); is('the first', s.cssRules[0].cssText, '.a::before { content: "\u2026"; color: red; }'); is('the last', s.cssRules[501].selectorText, '.\u4e2d');
        \\  const e = document.createElement('div'); e.innerHTML = '<p title="\u201Cq\u201D">' + 'x'.repeat(1000) + '\u{1F600}</p>' + '<i>\u00e9</i>'.repeat(100);
        \\  is('elements', e.children.length, 101); is('its text', e.firstChild.textContent.length, 1002); is('its title', e.firstChild.title, '\u201Cq\u201D');
        \\  is('a URL', new URL('http://bind621.test/\u4e2d?\u{1F600}').href, 'http://bind621.test/%E4%B8%AD?%F0%9F%98%80');
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}
