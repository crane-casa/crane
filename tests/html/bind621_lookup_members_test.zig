//! Lane bind621 (GitHub #621): `headers.get(name)`, `params.get(name)`, `data.get(name)` and their `has` are answered from the list by the
//! binding itself, as `map.getNamedItem(name)` and `storage.getItem(key)` are.
//!
//! `headers.get` was 4,014 instructions and Chrome's 1,046: the values of a name were joined for the call, and copied for it.
//!
//! - each lookup by an ASCII name is answered once, outside the DOM-algorithm bracket;
//! - a name or a value with other characters, a name that is none, a second argument, two values to join and a File have the generic
//!   callback's answers, and the lists' changes show: rules in the page's own script, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.headers = new Headers({ 'Content-Type': 'text/plain', 'X-One': '1' }); headers.append('x-two', 'a'); headers.append('X-Two', 'b'); headers.append('x-other', '\u00e9');
    \\globalThis.query = new URLSearchParams('a=1&b=two words&a=3&e=&n=%C3%A9'); globalThis.data = new FormData(); data.append('a', '1'); data.append('a', '2'); data.append('f', new File(['x'], 'f'));
    \\'ok'
;

const lookups = [_][]const u8{
    "if (headers.get('Content-Type') === 'text/plain') k++;",
    "if (headers.get('content-type') === 'text/plain') k++;",
    "if (headers.get('x-none') === null) k++;",
    "if (headers.has('X-ONE')) k++;",
    "if (headers.has('x-two')) k++;",
    "if (!headers.has('x-none')) k++;",
    "if (query.get('a') === '1') k++;",
    "if (query.get('b') === 'two words') k++;",
    "if (query.get('e') === '') k++;",
    "if (query.get('n') === '\\u00e9') k++;",
    "if (query.get('none') === null) k++;",
    "if (query.has('b')) k++;",
    "if (!query.has('none')) k++;",
    "if (query.size === 5) k++;",
    "if (data.get('a') === '1') k++;",
    "if (data.get('none') === null) k++;",
    "if (data.has('f')) k++;",
    "if (!data.has('none')) k++;",
};

/// The generic callback's: an answer that is put together or no text, a name to convert or to refuse, a second argument.
const others = [_][]const u8{
    "if (headers.get('x-two') === 'a, b') k++;",
    "if (headers.get('x-other') === '\\u00e9') k++;",
    "try { headers.get('no name'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { headers.get('\\u0100'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { headers.has(''); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (query.has('a', '3')) k++;",
    "if (query.has('a', undefined)) k++;",
    "if (query.get('\\u00e9') === null) k++;",
    "if (query.get(5) === null) k++;",
    "if (data.get('f') instanceof File) k++;",
    "if (!data.has('\\ud800')) k++;",
};

test "each lookup by an ASCII name is answered once, outside the DOM-algorithm bracket, and what has to be made or converted is not" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (lookups) |body| {
        errdefer std.debug.print("lookup: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    inline for (others) |body| {
        errdefer std.debug.print("lookup: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
    }
}

test "a list's lookups follow its changes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const h = new Headers(); is('none', h.get('a'), null); h.set('a', ' x '); is('stripped', h.get('A'), 'x'); h.append('A', 'y'); is('joined', h.get('a'), 'x, y'); h.set('a', 'z'); is('set', h.get('a'), 'z'); h.delete('a'); is('deleted', h.get('a') + '' + h.has('a'), 'nullfalse');
        \\  h.append('Set-Cookie', 'p=1'); h.append('set-cookie', 'q=2'); is('cookies', h.get('set-cookie'), 'p=1, q=2'); h.append('empty', ''); is('an empty value', h.get('empty'), ''); is('and is there', h.has('empty'), true);
        \\  const r = new Response('x', { headers: { 'x-a': '1' } }); is("an answer's", r.headers.get('x-a'), '1'); is('its type', r.headers.get('content-type'), 'text/plain;charset=UTF-8'); const q = new Request('http://a.test/', { headers: [['x-b', '2']] }); is("a request's", q.headers.get('X-B'), '2');
        \\  const u = new URL('http://a.test/?k=1'), p = u.searchParams; is('a parameter', p.get('k'), '1'); u.search = '?k=2&k=3&z'; is('after its url', p.get('k') + p.size + p.get('z'), '23'); p.delete('k'); is('deleted', p.get('k') + '' + p.has('k') + p.size, 'nullfalse1'); p.set('\u00e9', '\u{1f600}'); is('other characters', p.get('\u00e9'), '\u{1f600}');
        \\  p.append('s', '\ud800'); is('a lone surrogate', p.get('s'), '\ufffd'); p.append('\ud800', 'x'); is('and in a name', p.get('\ufffd') + p.get('\ud800'), 'xx'); is('of a value', p.has('s', '\ud800'), true);
        \\  const f = new FormData(); is('no entry', f.get('a'), null); f.append('a', 'x'); f.append('a', new Blob(['y'])); is('the first', f.get('a'), 'x'); f.delete('a'); f.set('a', new Blob(['y'])); is('a file', f.get('a').size, 1); is('is the same', f.get('a') === f.get('a'), true); f.set('a', 'z'); is('a string again', f.get('a') + f.has('a'), 'ztrue');
        \\  for (const [list, name] of [[h, 'x'], [p, 'x'], [f, 'x']]) for (const [what, call] of [['get', () => list.get()], ['has', () => list.has()], ['a symbol', () => list.get(Symbol())], ["another's", () => list.constructor.prototype.get.call({}, name)]]) { let threw; try { call(); } catch (e) { threw = e; } if (!(threw instanceof TypeError)) bad.push(what + ' of a ' + list.constructor.name + ' threw ' + threw); }
        \\  const long = 'n'.repeat(400); p.set(long, 'v'); f.set(long, 'v'); h.set(long, 'v'); is('a long name', p.get(long) + f.get(long) + h.get(long), 'vvv');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 8).join('; ');
        \\})()
    );
}
