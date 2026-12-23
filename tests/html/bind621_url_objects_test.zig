//! Lane bind621 (GitHub #829): `new URL(url, base)` makes one object. "Set url's query object to a new URLSearchParams object" (URL 6.1,
//! "initialize a URL object") was done for every url, with its list parsed of the url's query; few pages ask a url for its searchParams,
//! and no script can tell that the object is made when one does.
//!
//! - a url makes its query object at the first `searchParams`, once;
//! - its list is of the query the url has then, however that query came to be, and from there on each changes the other;
//! - a url of a frame that is gone makes one too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

/// The page's objects of the interface `name`, by the Browser's slab.
fn live(fixture: *Fixture, name: []const u8) usize {
    var count: usize = 0;
    var slots = fixture.browser.scope.slab.iterateLive();
    while (slots.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

test "a URL is one object until script asks for its searchParams" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const urls = live(&fixture, "URL");
    const queries = live(&fixture, "URLSearchParams");
    try fixture.expectOk("globalThis.kept = []; for (let i = 0; i < 50; i++) kept.push(new URL('../x?y=' + i, 'https://example.test/a/b'), URL.parse('https://example.test/?' + i)); 'ok'");
    try testing.expectEqual(urls + 100, live(&fixture, "URL"));
    try testing.expectEqual(queries, live(&fixture, "URLSearchParams"));
    // Reading, writing and serializing the url needs none either.
    try fixture.expectOk("for (const url of kept) { url.search = '?z=' + url.search.length; url.href += '&more'; url.hash = url.search; JSON.stringify(url); } 'ok'");
    try testing.expectEqual(queries, live(&fixture, "URLSearchParams"));
    try fixture.expectOk("kept.slice(0, 10).every((url) => url.searchParams === url.searchParams && url.searchParams instanceof URLSearchParams && url.searchParams.has('more')) ? 'ok' : 'no'");
    try testing.expectEqual(queries + 10, live(&fixture, "URLSearchParams"));
}

test "a query object asked for late says what one asked for at once does, and each changes the other" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  // What may have happened to a url before its query object is asked for.
        \\  const steps = {
        \\    nothing: (u) => {},
        \\    search: (u) => { u.search = '?e=%C3%A9&f=1+2&g'; },
        \\    'search of raw text': (u) => { u.search = '?\u00e9=a b\t\n&"=\'<>#'; },
        \\    'an empty search': (u) => { u.search = ''; },
        \\    'a lone ?': (u) => { u.search = '?'; },
        \\    href: (u) => { u.href = 'https://other.test/?h=1&h=2'; },
        \\    'href with no query': (u) => { u.href = 'https://other.test/x'; },
        \\    'an href that fails': (u) => { try { u.href = 'https://a b'; } catch {} },
        \\    others: (u) => { u.protocol = 'http:'; u.host = 'x.test:81'; u.port = ''; u.pathname = '/p?q'; u.username = 'u'; u.password = 'p'; u.hash = 'h'; },
        \\  };
        \\  for (const text of ['https://example.test/a?b=c&b=d%20e', 'https://example.test/', 'https://example.test/?', 'foo:bar?b=\'&c', 'https://example.test/?\u00e9=%FF']) {
        \\    for (const [name, step] of Object.entries(steps)) {
        \\      const early = new URL(text), late = new URL(text), query = early.searchParams;
        \\      step(early); step(late);
        \\      const same = (what) => {
        \\        if (JSON.stringify([...query]) !== JSON.stringify([...late.searchParams])) bad.push(text + ', ' + name + ', ' + what + ': ' + JSON.stringify([...late.searchParams]) + ', not ' + JSON.stringify([...query]));
        \\        if (early.href !== late.href) bad.push(text + ', ' + name + ', ' + what + ': ' + late.href + ', not ' + early.href);
        \\      };
        \\      same('asked');
        \\      if (query !== early.searchParams || late.searchParams !== late.searchParams) bad.push(name + ': another object');
        \\      query.append('new', '\u00e9 &='); late.searchParams.append('new', '\u00e9 &='); same('appended');
        \\      step(early); step(late); same('changed again');
        \\      for (const params of [query, late.searchParams]) for (const key of [...params.keys()]) params.delete(key);
        \\      same('emptied');
        \\      if (late.search !== '') bad.push(text + ', ' + name + ': a query is left, ' + late.search);
        \\    }
        \\  }
        \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
        \\})()
    );
}

test "a query object outlives its url, and a url its query object, whenever it was made" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.queries = []; for (let i = 0; i < 40; i++) { const url = new URL('https://example.test/?n=' + i); queries.push(url.searchParams); } 'ok'");
    try fixture.collect();
    try fixture.expectOk("queries.every((query, i) => { query.append('m', 1); return query.toString() === 'n=' + i + '&m=1'; }) ? 'ok' : 'no'");
    try fixture.expectOk("queries = null; globalThis.urls = []; for (let i = 0; i < 40; i++) { const url = new URL('https://example.test/?n=' + i); if (i % 2) url.searchParams.append('m', 1); urls.push(url); } 'ok'");
    try fixture.collect();
    try fixture.expectOk("urls.every((url, i) => { url.searchParams.append('l', 2); return url.href === 'https://example.test/?n=' + i + (i % 2 ? '&m=1' : '') + '&l=2'; }) ? 'ok' : 'no'");
}

test "a url of a frame that is gone gives its query object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')), of = frame.contentWindow;
        \\  globalThis.left = [new of.URL('https://example.test/?a=1'), new of.URL('/b?a=1', 'https://example.test/')]; left[0].searchParams;
        \\  frame.remove();
        \\  return left.every((url) => url.searchParams.get('a') === '1' && (url.searchParams.set('a', '2'), url.search === '?a=2')) ? 'ok' : 'no';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("left.every((url) => { url.search = 'c=3'; return [...url.searchParams].join() === 'c,3' && url.href.endsWith('?c=3'); }) ? 'ok' : 'no'");
}
