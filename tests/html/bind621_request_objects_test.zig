//! Lane bind621 (GitHub #920): `new Request(url)` and `fetch(url)` make what they are asked for. "Set this's signal to the result of creating a
//! dependent abort signal from signals" (Fetch 5.4, the constructor's step 30): with no signal given the new one depends on nothing and
//! nothing can abort it, so no script can tell that it is made when one asks for it.
//!
//! - a request makes no AbortSignal until script reads `signal`, and then one, the same at every read;
//! - a signal that was given is followed from the start, one that is aborted already too, through clones and copies;
//! - fetch() stops by the signal it was given, whichever way it was.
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

test "a request that was given no signal makes one when script reads it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const signals = live(&fixture, "AbortSignal");
    try fixture.expectOk("globalThis.kept = []; for (let i = 0; i < 20; i++) { const r = new Request('x?' + i); kept.push(r, r.clone(), new Request(r), new Request(r, { method: 'POST', signal: null })); } 'ok'");
    try testing.expectEqual(signals, live(&fixture, "AbortSignal"));
    try fixture.expectOk("kept.slice(0, 8).every((r) => r.signal instanceof AbortSignal && r.signal === r.signal && r.signal.aborted === false && r.signal.reason === undefined) && kept[0].signal !== kept[1].signal ? 'ok' : 'another signal'");
    try testing.expectEqual(signals + 8, live(&fixture, "AbortSignal"));
    // One that was read depends on nothing still, and so does what is made of it.
    try fixture.expectOk("const copy = new Request(kept[0]); copy.signal.onabort = () => { throw 1; }; kept[0].signal.dispatchEvent(new Event('abort')); copy.signal.aborted ? 'aborted' : 'ok'");
}

test "a signal that was given is followed, before and after the first read, by the request, its clones and its copies" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ', not ' + String(want)); };
        \\  const ways = { request: (r) => r, clone: (r) => r.clone(), copy: (r) => new Request(r), 'copy with an init': (r) => new Request(r, { method: 'PUT' }), 'a clone of a copy': (r) => new Request(r).clone() };
        \\  for (const [name, way] of Object.entries(ways)) for (const read of [false, true]) {
        \\    const what = name + (read ? ', read before' : ', not read before'), controller = new AbortController(), reason = { name };
        \\    const given = new Request('/x', { signal: controller.signal }); if (read) is(what + ', at first', given.signal.aborted, false);
        \\    const request = way(given); let told = 0; if (read) request.signal.onabort = () => told++;
        \\    controller.abort(reason); is(what + ', aborted', request.signal.aborted, true); is(what + ', its reason', request.signal.reason, reason); is(what + ', told', told, read ? 1 : 0);
        \\    is(what + ', the same signal', request.signal, request.signal); is(what + ', not the given one', request.signal === controller.signal, false);
        \\  }
        \\  const over = AbortSignal.abort('gone'); is('aborted before', new Request('/x', { signal: over }).signal.reason, 'gone'); is('and copied', new Request(new Request('/x', { signal: over })).signal.reason, 'gone');
        \\  is('taken away', new Request(new Request('/x', { signal: over }), { signal: null }).signal.aborted, false); is('given anew', new Request(new Request('/x', { signal: over }), { signal: new AbortController().signal }).signal.aborted, false);
        \\  is('no signal', throwsIn(TypeError, () => new Request('/x', { signal: {} })), '');
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "a request's URL is its input against the document's, absolute or not" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const base = document.createElement('base'); document.head.append(base);
        \\  for (const of of ['https://a.test/b/c?d#e', 'http://u:p@a.test:81/b/', 'ftp://a.test/x']) {
        \\    base.href = of;
        \\    for (const input of ['x', '../x?y', '/x', '//b.test/x', '?q', '#f', '', 'https://b.test', 'HTTPS://b.test/../x', 'https:x', 'https:/x', 'http:x', 'ftp:x', 'ws:y', ' https://b.test/ ', 'ht\ntps://b.test/z', 'foo:bar', 'foo:/bar', 'data:,x', 'blob:x', 'file:x', 'file:///x', 'https://b.test:99999', 'https://', 'http://a b/']) {
        \\      let want, got; try { want = new URL(input, of); want = want.username || want.password ? 'TypeError' : want.href; } catch (e) { want = e.name; }
        \\      try { got = new Request(input).url; } catch (e) { got = e.name; } is(input + ' of ' + of, got, want);
        \\    }
        \\  }
        \\  base.remove(); is('its referrer', new Request('/x', { referrer: '/from' }).referrer, new URL('/from', document.baseURI).href);
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}
