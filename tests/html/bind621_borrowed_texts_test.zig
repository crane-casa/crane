//! Lane bind621 (GitHub #829): a USVString argument or attribute value that fits the binding's buffer reaches the member BORROWED from
//! the binding's frame, as a DOMString does since lane qperf1 (qperf1_binding_string_args_test.zig says why that is sound). Each was
//! copied to the heap and freed again: 1,300 of the instructions of `new URL('../x?y=z', 'https://example.test/a/b')`, where Chrome
//! makes the whole object in 5,400.
//!
//! - no copy is made for a constructor's, an operation's, a static operation's or a setter's text, a nullable's, an optional's or a
//!   union's, but for one that is longer than the buffer;
//! - its lone surrogates become U+FFFD, as WebIDL converts to USVString;
//! - a member that keeps a text keeps a copy of its own: a Debug build writes over what it lent when the call ends.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.params = new URLSearchParams('a=1'); globalThis.form = new FormData(); globalThis.url = new URL('https://example.test/a/b');
    \\globalThis.anchor = document.createElement('a'); globalThis.encoder = new TextEncoder(); globalThis.area = document.createElement('area'); 'ok'
;

const calls = [_][]const u8{
    "if (new URL('../x?y=z', 'https://example.test/a/b').href === 'https://example.test/x?y=z') k++;",
    "if (new URL('https://example.test/a').pathname === '/a') k++;",
    "if (URL.parse('/p', 'https://example.test/a').pathname === '/p') k++;",
    "if (URL.canParse('https://example.test/')) k++;",
    "if (!URL.canParse('https://example.test:x/', undefined)) k++;",
    "if (new URLSearchParams('?c=d').get('c') === 'd') k++;",
    "if (params.get('a') === '1') k++;",
    "if (params.has('a', '1')) k++;",
    "params.set('b', 'two'); if (params.get('b') === 'two') k++;",
    "params.append('c', 'x'); params.delete('c', 'x'); if (!params.has('c')) k++;",
    "form.set('n', 'v'); if (form.get('n') === 'v') k++;",
    "if (encoder.encode('abc').length === 3) k++;",
    "url.search = '?q=1'; if (url.search === '?q=1') k++;",
    "url.href = 'https://example.test/h'; if (url.pathname === '/h') k++;",
    "anchor.href = 'https://example.test/z'; if (anchor.pathname === '/z') k++;",
    "anchor.hash = '#top'; if (anchor.hash === '#top') k++;",
    "if (new Request('https://example.test/r').url === 'https://example.test/r') k++;",
    "if (Response.redirect('https://example.test/r').status === 302) k++;",
};

test "a USVString that fits the binding's buffer is not copied for the member that takes it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (calls) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const copies = try fixture.counter("argument_text_copies");
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(copies, try fixture.counter("argument_text_copies"));
    }
    // One that does not fit has a block of its own, and one alone.
    const copies = try fixture.counter("argument_text_copies");
    try fixture.expectOk("globalThis.long = 'x'.repeat(300); for (let i = 0; i < 50; i++) params.set('b', long); params.get('b') === long && new URL('/' + long, 'https://example.test/').pathname === '/' + long ? 'ok' : 'no'");
    try testing.expectEqual(copies + 51, try fixture.counter("argument_text_copies"));
}

test "a borrowed USVString has U+FFFD for each lone surrogate, and every other character is itself" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  // A leading, a trailing, a pair, the wrong way about, at both ends of a buffer's lengths, and what begins with the same byte.
        \\  const of = { '\ud800': '\ufffd', '\udfff': '\ufffd', 'a\ud800b': 'a\ufffdb', '\ud83d\ude00': '\ud83d\ude00', '\ude00\ud83d': '\ufffd\ufffd', '\ud7ff\ue000': '\ud7ff\ue000', '\ud55c\uad6d': '\ud55c\uad6d', '\u00e9\u4e2d': '\u00e9\u4e2d', '\u0000a': '\u0000a', '': '' };
        \\  for (const pad of ['', 'x'.repeat(13), 'x'.repeat(14), 'x'.repeat(15), 'x'.repeat(16), 'x'.repeat(17), 'x'.repeat(33), 'x'.repeat(124), 'x'.repeat(125), 'x'.repeat(126), 'x'.repeat(200)]) for (const [given, want] of Object.entries(of)) for (const [text, right] of [[pad + given, pad + want], [given + pad, want + pad]]) {
        \\    params.set('k', text); if (params.get('k') !== right) bad.push('set: ' + escape(params.get('k')));
        \\    params.append(text, '1'); if (!params.has(right)) bad.push('append: ' + escape(text)); params.delete(right);
        \\    form.set('k', text); if (form.get('k') !== right) bad.push('form: ' + escape(form.get('k')));
        \\    if (new TextDecoder().decode(encoder.encode(text)) !== (right.startsWith('\ufeff') ? right.slice(1) : right)) bad.push('encode: ' + escape(text));
        \\    if (new URLSearchParams('k=' + text).get('k') !== right) bad.push('new: ' + escape(text));
        \\  }
        \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
        \\})()
    );
}

test "a member that keeps a USVString keeps its own: the next call's text does not change it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // Each stores one, calls again with another of the same length - the same frame, the same buffer - and reads the first.
    try fixture.expectOk(
        \\(async () => {})(), (() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  params.append('key-1', 'val-1'); params.append('key-2', 'val-2'); params.set('key-3', 'val-3'); is('params', params.toString(), 'a=1&key-1=val-1&key-2=val-2&key-3=val-3');
        \\  const p = new URLSearchParams('first=1'), q = new URLSearchParams('other=2'); is('new params', p.toString(), 'first=1');
        \\  form.append('name-1', 'text-1'); form.append('name-2', 'text-2'); is('form', [...form].join(), 'name-1,text-1,name-2,text-2');
        \\  const a = new File(['x'], 'first.txt'), b = new File(['y'], 'other.txt'); is('file', a.name, 'first.txt');
        \\  form.append('file-1', new Blob(['x']), 'blob-1'); form.append('file-2', new Blob(['x']), 'blob-2'); is('form file', form.get('file-1').name, 'blob-1');
        \\  const u = new URL('https://first.test/a'), v = new URL('https://other.test/b'); is('url', u.href, 'https://first.test/a');
        \\  const one = document.createElement('a'), two = document.createElement('a'); one.href = 'https://first.test/'; two.href = 'https://other.test/'; is('href', one.getAttribute('href'), 'https://first.test/');
        \\  const img = document.createElement('img'), other = document.createElement('img'); img.longDesc = 'aaaa'; other.longDesc = 'bbbb'; is('longDesc', img.getAttribute('longdesc'), 'aaaa');
        \\  const r = new Request('https://first.test/r'), s = new Request('https://other.test/s'); is('request', r.url, 'https://first.test/r');
        \\  const to = Response.redirect('https://first.test/r'); Response.redirect('https://other.test/s'); is('redirect', to.headers.get('location'), 'https://first.test/r');
        \\  const ev = new MessageEvent('m', { origin: 'https://first.test' }); new MessageEvent('m', { origin: 'https://other.test' }); is('origin', ev.origin, 'https://first.test');
        \\  history.replaceState(null, '', '#first'); is('replaceState', location.hash, '#first'); history.pushState(null, '', '#other'); is('pushState', location.hash, '#other');
        \\  const sheet = new CSSStyleSheet(); sheet.replaceSync('p { color: red }'); new CSSStyleSheet().replaceSync('q { color: tan }'); is('sheet', sheet.cssRules[0].selectorText, 'p');
        \\  const px = new CSSUnitValue(1, 'px'), em = new CSSUnitValue(1, 'em'); is('unit', px.unit, 'px');
        \\  const word = new CSSKeywordValue('auto'); new CSSKeywordValue('none'); is('keyword', word.value, 'auto');
        \\  const xhr = new XMLHttpRequest(); xhr.open('GET', 'https://first.test/x'); new XMLHttpRequest().open('GET', 'https://other.test/x'); is('xhr', xhr.readyState, 1);
        \\  const parts = new URLPattern('https://first.test/:id'); new URLPattern('https://other.test/:no'); is('pattern', parts.pathname, '/:id');
        \\  return bad.length ? bad.join('\n') : 'ok';
        \\})()
    );
}
