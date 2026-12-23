//! Lane bind621 (GitHub #621): `atob(text)` and `btoa(text)` are answered by the binding from the characters V8 has. Each made the text's
//! UTF-8 of them, a block of it, another of the bytes, one of the result and a String of that: 48 and 140 instructions a character of a
//! long text, and 3,859 and 3,310 for eleven characters, where Chrome 160 takes 6.5 and 14, 1,831 and 1,339.
//!
//! - such a call is answered once, outside the DOM-algorithm bracket;
//! - each answer is the standard's, however V8 has the String and however long it is;
//! - what the two throw for, they throw for.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "atob() and btoa() of a String are answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // A long one, one of parts, and one that is part of another.
    try fixture.expectOk("globalThis.long = 'x'.repeat(5000); globalThis.parts = 'hello wide world of '; parts += held.length; globalThis.slice = ('-' + 'hello world, hello'.repeat(2)).slice(1); 'ok'");
    inline for (.{
        "if (btoa('hello world') === 'aGVsbG8gd29ybGQ=') k++;",
        "if (atob('aGVsbG8gd29ybGQ=') === 'hello world') k++;",
        "if (atob(' aGVsbG8g\\nd29ybGQ') === 'hello world') k++;",
        "if (btoa('\\xff\\x00\\x80') === '/wCA') k++;",
        "if (atob('/wCA') === '\\xff\\x00\\x80') k++;",
        "if (window.btoa(long).length === 6668) k++;",
        "if (btoa(parts).length === 32) k++;",
        "if (btoa(slice).length === 48) k++;",
    }) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "atob() and btoa() answer as the standard has it, whatever String they are given" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + JSON.stringify(String(got).slice(0, 60)) + ', not ' + JSON.stringify(String(want).slice(0, 60))); };
        \\  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
        \\  // RFC 4648, a character of the text at a time.
        \\  const encode = (text) => { let out = '', bits = 0, count = 0; for (let i = 0; i < text.length; i++) { bits = bits << 8 | text.charCodeAt(i); count += 8; while (count >= 6) { count -= 6; out += alphabet[bits >> count & 63]; } bits &= 63; } if (count) out += alphabet[bits << 6 - count & 63]; while (out.length % 4) out += '='; return out; };
        \\  const every = Array.from({ length: 256 }, (_, i) => String.fromCharCode(i)).join('');
        \\  const texts = ['', every, every.repeat(20), 'a'.repeat(767), 'a'.repeat(768), 'a'.repeat(769)];
        \\  for (let n = 0; n < 40; n++) texts.push(every.slice(n * 6, n * 6 + n));
        \\  // As V8 has them: made of parts, a part of another, and of two bytes a character though none needs them.
        \\  const wide = ('\u4e2d' + every).slice(1); texts.push(wide, wide.slice(100, 140), 'left ' + every + ' right', every.repeat(2).slice(30, 300));
        \\  for (const text of texts) for (let round = 0; round < 2; round++) {
        \\    const encoded = btoa(text); is('btoa of ' + text.length, encoded, encode(text)); is('atob of ' + encoded.length, atob(encoded), text);
        \\    is('atob without padding', atob(encoded.replace(/=+$/, '')), text); is('atob in lines', atob(encoded.replace(/.{1,7}/g, '$&\r\n\t \f')), text);
        \\  }
        \\  // What is not a String is made one, and the bits past the last byte are let go.
        \\  is('null', btoa(null), 'bnVsbA=='); is('undefined', btoa(undefined), 'dW5kZWZpbmVk'); is('a number', btoa(12.5), 'MTIuNQ=='); is('an object', btoa({ toString: () => 'hi' }), 'aGk=');
        \\  is('a number decoded', atob(1234), '\xd7\x6d\xf8'); is('null decoded', atob(null), '\x9e\xe9\x65'); is('loose bits', atob('YR'), 'a'); is('loose bits and padding', atob('YR=='), 'a');
        \\  const throwsName = (f) => { try { f(); return 'nothing'; } catch (e) { return e instanceof DOMException ? e.name + ' ' + e.code : 'another: ' + e; } };
        \\  for (const text of ['\u0100', 'a\u4e2d', '\u{1f600}', 'long enough to be made of parts ' + '\u0100']) is('btoa of ' + text, throwsName(() => btoa(text)), 'InvalidCharacterError 5');
        \\  for (const text of ['a', 'abcde', '=', '==', 'ab=', 'abc==', 'abcd=', 'ab===', 'a=b=', 'ab-_', 'ab\xa0cd', 'ab\u3000cd', '\0', 'ab\0d', 'ab.d']) is('atob of ' + text, throwsName(() => atob(text)), 'InvalidCharacterError 5');
        \\  is('no argument', throwsIn(TypeError, () => btoa()), ''); is('no argument', throwsIn(TypeError, () => atob()), ''); is('a symbol', throwsIn(TypeError, () => btoa(Symbol())), '');
        \\  is('no window', throwsIn(TypeError, () => btoa.call({}, 'a')), ''); is('more arguments', btoa('a', 'b'), 'YQ=='); is('no receiver', (0, atob)('YQ'), 'a');
        \\  const of = document.body.appendChild(document.createElement('iframe')).contentWindow; is('a frame', of.btoa('a'), 'YQ=='); is('their function here', of.atob.call(window, 'YQ=='), 'a');
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "what atob() and btoa() answer outlives the collections between the calls" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  let wrong = 0; const kept = [];
        \\  for (let i = 0; i < 20000; i++) {
        \\    const text = 'text number ' + i + '\xe9'.repeat(i % 50), encoded = btoa(text);
        \\    if (atob(encoded) !== text) wrong++;
        \\    if (i % 1000 === 0) kept.push([text, encoded]);
        \\  }
        \\  for (const [text, encoded] of kept) if (atob(encoded) !== text) wrong++;
        \\  return wrong ? wrong + ' wrong' : 'ok';
        \\})()
    );
}
