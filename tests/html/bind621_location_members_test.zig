//! Lane bind621 (GitHub #621): `location.href` and the eight other parts of a Location's url, which a router reads at every step, are
//! answered from the Location by the binding itself where a page reads its own (engines/v8 direct_members.zig, Receiver.own_location).
//!
//! A read made the security check on the proxy script has for a Location, found the object behind it twice, copied the document's URL to
//! compare it and serialized the url anew: 7,000 instructions of the 9,100 were Crane's.
//!
//! - each read of one's own Location is answered once, from the text made for the url;
//! - the texts follow the document's URL, whatever changed it;
//! - a Location of another realm, a getter of another realm's and a `this` that is none have the generic callback's answers.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const own_reads = [_][]const u8{
    "if (here.href === 'http://bind621.test/a/b%20c?q=1&r=2#top') k++;",
    "if (here.origin === 'http://bind621.test') k++;",
    "if (here.protocol === 'http:') k++;",
    "if (here.host === 'bind621.test') k++;",
    "if (here.hostname === 'bind621.test') k++;",
    "if (here.port === '') k++;",
    "if (here.pathname === '/a/b%20c') k++;",
    "if (here.search === '?q=1&r=2') k++;",
    "if (here.hash === '#top') k++;",
};

test "each part of a page's own Location is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("history.replaceState(null, '', '/a/b c?q=1&r=2#top'); globalThis.here = location; 'ok'");
    inline for (own_reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

/// `parts(l)`: the nine of a Location, or of a URL.
const helpers =
    \\globalThis.names = ['href', 'origin', 'protocol', 'host', 'hostname', 'port', 'pathname', 'search', 'hash'];
    \\globalThis.parts = (l) => names.map((name) => l[name]).join(' | ');
    \\'ok'
;

test "a Location's parts are its document's URL's, whatever changed it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], file = location.protocol === 'file:';
        \\  const check = (what) => {
        \\    // A file: URL's origin is no matter of this test.
        \\    const want = parts(new URL(document.URL)).split(' | '), got = parts(location).split(' | ');
        \\    if (file) want[1] = got[1];
        \\    if (got.join() !== want.join()) bad.push(what + ': ' + got.join() + ', not ' + want.join());
        \\    if (location.href !== document.URL || String(location) !== document.URL || location + '' !== document.URL) bad.push(what + ': its text');
        \\  };
        \\  check('at first'); check('again');
        \\  history.pushState(null, '', '?q=1'); check('pushState, a query');
        \\  history.pushState(null, '', '#one'); check('pushState, a fragment');
        \\  history.replaceState(null, '', '?'); check('replaceState, an empty query');
        \\  history.replaceState(null, '', '#'); check('replaceState, an empty fragment');
        \\  location.hash = 'two'; check('the hash'); if (location.hash !== '#two') bad.push('no #two');
        \\  location.hash = 'a b'; check('a hash with a space'); if (location.hash !== '#a%20b') bad.push('no #a%20b');
        \\  if (!file) for (const url of ['/a/b?c#d', 'c/../d', '//' + location.host + '/x/./y;z', '/\u00e9?\u00e9#\u00e9']) { history.pushState(null, '', url); check(url); }
        \\  // The same text twice is one value; another's, another.
        \\  const first = location.href; history.pushState(null, '', '#three'); const second = location.href; history.pushState(null, '', first);
        \\  if (location.href !== first || first === second || !second.endsWith('#three')) bad.push('there and back');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 4).join('; ');
        \\})()
    );
}

test "a Location of another realm, a getter of another realm's and a this that is no Location" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], frame = document.body.appendChild(document.createElement('iframe')), other = frame.contentWindow, blank = 'about:blank | null | about: |  |  |  | blank |  | ';
        \\  const getter = (l, name) => Object.getOwnPropertyDescriptor(l, name).get;
        \\  if (parts(other.location) !== blank) bad.push("a frame's: " + parts(other.location));
        \\  if (other.eval('parts = ' + parts + '; names = parent.names; parts(location)') !== blank) bad.push('a frame of its own: ' + other.parts(other.location));
        \\  for (const name of names) {
        \\    if (getter(location, name).call(other.location) !== other.location[name] || getter(other.location, name).call(location) !== location[name]) bad.push(name + ' borrowed');
        \\    if (other.parent.location[name] !== location[name] || other.eval('parent.location.' + name) !== location[name]) bad.push(name + " of a frame's parent");
        \\    for (const wrong of [{}, null, 'text', window, document, Object.create(location), new Proxy(location, {}), Object.create(Location.prototype)]) {
        \\      let threw = null; try { getter(location, name).call(wrong); } catch (error) { threw = error; }
        \\      if (!(threw instanceof TypeError)) bad.push(name + ' of ' + Object.prototype.toString.call(wrong) + ': ' + threw);
        \\    }
        \\    if (new Proxy(location, { get: (l, key) => l[key] })[name] !== location[name]) bad.push(name + ' by a proxy');
        \\  }
        \\  const kept = other.location; frame.remove();
        \\  if (kept.href !== 'about:blank' || kept.protocol !== 'about:') bad.push('a frame that went: ' + kept.href);
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 4).join('; ');
        \\})()
    );
}

test "an isolated world reads the page's URL" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_location__", false);
    try fixture.expectOk("history.replaceState(null, '', '/here?a#b'); 'ok'");
    try Fixture.expectOkIn(world, "(() => { for (let i = 0; i < 3; i++) if (location.href !== 'http://bind621.test/here?a#b' || location.pathname + location.search + location.hash !== '/here?a#b') return location.href; return 'ok'; })()");
    try fixture.expectOk("history.replaceState(null, '', '/there'); 'ok'");
    try Fixture.expectOkIn(world, "location.href === 'http://bind621.test/there' && location.search === '' ? 'ok' : location.href");
}
