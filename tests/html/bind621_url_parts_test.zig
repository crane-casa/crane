//! Lane bind621 (GitHub #621): `url.pathname`, `url.search`, `a.hash` and the other parts of a url are answered by the binding from the
//! url serialized once, of which each is a stretch (url_serializer.Text).
//!
//! `new URL(...).href` was 4,300 instructions at every read, `host` 3,850 and `pathname` 1,470, where Chrome's `href` is 590: each put its
//! part together anew.
//!
//! - each read is answered once, outside the DOM-algorithm bracket;
//! - the parts are the text's, for every kind of url, and follow each setter, the query object's changes, and a link's href and base;
//! - a url and its query object outlive each other, whichever script keeps.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.whole = new URL('https://user:pw@example.org:8080/a/b%20c?q=1&r=2#top'); globalThis.plain = new URL('http://example.org/x');
    \\document.body.insertAdjacentHTML('beforeend', '<a id=link href="https://user:pw@example.org:8080/a/b?q=1#top">x</a><area id=spot href="http://other.test/p?z"><a id=none>y</a>');
    \\for (const id of ['link', 'spot', 'none']) globalThis[id] = document.getElementById(id);
    \\'ok'
;

const reads = [_][]const u8{
    "if (whole.href === 'https://user:pw@example.org:8080/a/b%20c?q=1&r=2#top') k++;",
    "if (whole.protocol === 'https:') k++;",
    "if (whole.username === 'user') k++;",
    "if (whole.password === 'pw') k++;",
    "if (whole.host === 'example.org:8080') k++;",
    "if (whole.hostname === 'example.org') k++;",
    "if (whole.port === '8080') k++;",
    "if (whole.pathname === '/a/b%20c') k++;",
    "if (whole.search === '?q=1&r=2') k++;",
    "if (whole.hash === '#top') k++;",
    "if (plain.origin === 'http://example.org') k++;",
    "if (plain.port === '') k++;",
    "if (plain.search === '') k++;",
    "if (link.protocol === 'https:') k++;",
    "if (link.username === 'user') k++;",
    "if (link.password === 'pw') k++;",
    "if (link.host === 'example.org:8080') k++;",
    "if (link.hostname === 'example.org') k++;",
    "if (link.port === '8080') k++;",
    "if (link.pathname === '/a/b') k++;",
    "if (link.search === '?q=1') k++;",
    "if (link.hash === '#top') k++;",
    "if (spot.host === 'other.test') k++;",
    "if (spot.origin === 'http://other.test') k++;",
    "if (none.origin === '') k++;",
    "if (none.protocol === ':') k++;",
    "if (none.pathname === '') k++;",
};

test "each part of a URL and of a link's url is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

/// `check(bad, what, u)`: that every part `u` gives is where RFC 3986's own expression finds it in `u.href`.
const helpers =
    \\globalThis.names = ['protocol', 'username', 'password', 'host', 'hostname', 'port', 'pathname', 'search', 'hash'];
    \\globalThis.partsOf = (href) => {
    \\  const [, scheme, authority, path, search = '', hash = ''] = /^([^:\/?#]+:)(?:\/\/([^\/?#]*))?([^?#]*)(\?[^#]*)?(#.*)?$/.exec(href);
    \\  const [, username = '', password = '', host = '', port = ''] = /^(?:([^:@]*)(?::([^@]*))?@)?(\[[^\]]*\]|[^:]*)(?::(\d+))?$/.exec(authority || '');
    \\  // "If url's host is null [...] append U+002F (/) followed by U+002E (.)": the two are no part of the path.
    \\  return [scheme, username, password, host + (port && ':' + port), host, port, authority === undefined && path.startsWith('/.//') ? path.slice(2) : path, search === '?' ? '' : search, hash === '#' ? '' : hash];
    \\};
    \\globalThis.check = (bad, what, u) => { const want = partsOf(u.href); names.forEach((name, i) => { for (let n = 0; n < 2; n++) if (u[name] !== want[i]) bad.push(what + ', ' + name + ': ' + u[name] + ', not ' + want[i]); }); };
    \\'ok'
;

test "the parts of every kind of url are in its text" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], origins = { 'http://example.org/': 'http://example.org', 'https://user:pw@example.org:8080/a?b#c': 'https://example.org:8080', 'http://[::1]:3000/x': 'http://[::1]:3000',
        \\    'blob:https://example.org:81/8c6c1bb0-6d0a-4cf4-a5b1-6d3a1f0d8d6e': 'https://example.org:81', 'data:text/plain,hello?x#y': 'null', 'web+demo://host': 'null', 'ws://example.org:0/': 'ws://example.org:0' };
        \\  for (const text of [...Object.keys(origins), 'https://user@example.org/', 'https://:pw@example.org/', 'http://192.168.0.1:0/', 'ftp://example.org:65535/', 'https://example.org:9/', 'file:///a/b?c', 'file://host/a',
        \\    'mailto:a@b.c', 'mailto:', 'web+demo:/.//p', 'web+demo:/.//p?q#h', 'web+demo:/p//q', 'web+demo://host:99?q', 'web+demo://', 'web+demo:///', 'web+demo:', 'about:blank', 'javascript:1', 'http://example.org/?', 'http://example.org/#',
        \\    'http://example.org/?#', 'http://example.org/??a#?b', 'web+demo://user:p%40@h/x:y/z@?a:b@/#c:d@/', 'http://example.org/\u00e9?\u00e9#\u00e9', 'https://\u00e9.test/a b']) {
        \\    const u = new URL(text); check(bad, text, u);
        \\    if (text in origins && (u.origin !== origins[text] || u.origin !== origins[text])) bad.push(text + ', origin: ' + u.origin);
        \\    const a = document.createElement('a'); a.href = text; if (a.href !== u.href) bad.push(text + ', a link: ' + a.href); check(bad, text + ', a link', a);
        \\    if (a.origin !== u.origin || a.origin !== u.origin) bad.push(text + ', origin of a link: ' + a.origin + ', not ' + u.origin);
        \\  }
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "the parts of a URL follow its setters and its query object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], u = new URL('https://user:pw@example.org:8080/a/b?q=1#top'), said = [];
        \\  check(bad, 'at first', u);
        \\  for (const [name, value] of [['hash', 'x y'], ['hash', ''], ['search', '?a=b c'], ['search', ''], ['pathname', '/p/../q'], ['host', 'other.test:90'], ['hostname', 'third.test'], ['port', '443'], ['port', '81'], ['port', ''],
        \\    ['username', 'me'], ['password', 's:e'], ['username', ''], ['password', ''], ['protocol', 'http'], ['protocol', 'no scheme'], ['host', ''], ['port', 'x'], ['href', 'ws://w.test/z?k=1#l']]) {
        \\    u[name] = value; check(bad, name + ' = ' + value, u); said.push(u.href);
        \\  }
        \\  const want = ['https://user:pw@example.org:8080/a/b?q=1#x%20y', 'https://user:pw@example.org:8080/a/b?q=1', 'https://user:pw@example.org:8080/a/b?a=b%20c', 'https://user:pw@example.org:8080/a/b', 'https://user:pw@example.org:8080/q',
        \\    'https://user:pw@other.test:90/q', 'https://user:pw@third.test:90/q', 'https://user:pw@third.test/q', 'https://user:pw@third.test:81/q', 'https://user:pw@third.test/q', 'https://me:pw@third.test/q', 'https://me:s%3Ae@third.test/q',
        \\    'https://:s%3Ae@third.test/q', 'https://third.test/q', 'http://third.test/q', 'http://third.test/q', 'http://third.test/q', 'http://third.test/q', 'ws://w.test/z?k=1#l'];
        \\  want.forEach((href, i) => { if (said[i] !== href) bad.push('step ' + i + ': ' + said[i] + ', not ' + href); });
        \\  const q = u.searchParams; if (q.get('k') !== '1' || u.searchParams !== q) bad.push('its query object');
        \\  for (const [what, change, search] of [['append', () => q.append('n', 'v w'), '?k=1&n=v+w'], ['set', () => q.set('k', '2'), '?k=2&n=v+w'], ['sort', () => (q.append('a', '3'), q.sort()), '?a=3&k=2&n=v+w'],
        \\    ['delete', () => ['a', 'k'].forEach((n) => q.delete(n)), '?n=v+w'], ['the last', () => q.delete('n'), '']]) {
        \\    void u.href; change(); check(bad, what, u); if (u.search !== search || u.href !== 'ws://w.test/z' + search + '#l') bad.push(what + ': ' + u.href);
        \\  }
        \\  for (const [search, size] of [['?k=2', 1], ['', 0], ['a&b', 2], ['?', 0]]) { u.search = search; check(bad, 'search = ' + search, u); if (q.size !== size || [...q].length !== size) bad.push('search = ' + search + ': ' + q.size + ' of them'); }
        \\  u.href = 'http://last.test/?one=1'; if (q.get('one') !== '1' || q.size !== 1) bad.push('href: its query object');
        \\  let threw = ''; try { u.href = 'no url'; } catch (e) { threw = e.name; } if (threw !== 'TypeError' || u.href !== 'http://last.test/?one=1' || q.size !== 1) bad.push('an href that is no url: ' + threw + ', ' + u.href);
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "a link's parts follow its href, the document's base and its document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], a = document.createElement('a'), is = (what, href) => { check(bad, what, a); if (a.href !== href) bad.push(what + ': ' + a.href); };
        \\  document.body.append(a); if (names.some((n) => a[n] !== (n === 'protocol' ? ':' : ''))) bad.push('no href');
        \\  const base = document.createElement('base'); base.href = 'http://one.test/dir/file?x'; document.head.append(base);
        \\  a.setAttribute('href', 'page?q#h'); is('a relative one', 'http://one.test/dir/page?q#h');
        \\  base.href = 'https://two.test:81/'; is('another base', 'https://two.test:81/page?q#h'); base.remove(); base.href = 'http://three.test/'; document.head.append(base); is('a base put back', 'http://three.test/page?q#h');
        \\  a.hash = 'z'; is('its hash set', 'http://three.test/page?q#z'); a.search = ''; is('its search set', 'http://three.test/page#z'); a.host = 'four.test:8'; is('its host set', 'http://four.test:8/page#z'); a.pathname = '/'; is('its path set', 'http://four.test:8/#z');
        \\  a.setAttribute('href', 'rel'); const doc = document.implementation.createHTMLDocument(''); const far = doc.createElement('base'); far.href = 'http://five.test/'; doc.head.append(far); doc.body.append(a); is('in another document', 'http://five.test/rel');
        \\  a.setAttribute('href', 'http://['); if (a.href !== 'http://[' || a.protocol !== ':' || a.host !== '' || a.hash !== '') bad.push('one that does not parse: ' + a.href + ' ' + a.protocol);
        \\  a.removeAttribute('href'); if (a.href !== '' || a.protocol !== ':') bad.push('and no more');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "a URL and its query object outlive each other, whichever script keeps" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.kept = Array.from({ length: 60 }, (_, i) => { const u = new URL('http://a.test/p?i=' + i); void u.href; return i % 3 === 0 ? u.searchParams : i % 3 === 1 ? u : [u, u.searchParams][0]; }); 'ok'");
    try fixture.collect();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  kept.forEach((k, i) => {
        \\    if (k instanceof URL) { if (k.search !== '?i=' + i || k.searchParams.get('i') !== String(i)) bad.push('url ' + i); k.searchParams.append('n', i); if (k.href !== 'http://a.test/p?i=' + i + '&n=' + i) bad.push('url ' + i + ': ' + k.href); }
        \\    else { if (k.get('i') !== String(i)) bad.push('query ' + i); k.append('n', i); if (String(k) !== 'i=' + i + '&n=' + i) bad.push('query ' + i + ': ' + k); }
        \\  });
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
        \\})()
    );
    try fixture.collect();
}
