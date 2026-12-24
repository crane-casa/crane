//! Lane bind621 (GitHub #829): a static operation of an interface, as `URL.parse()`, `AbortSignal.abort()` and `Response.json()` are, is called with
//! nothing made for the call.
//!
//! Each made a handle of the engine's of its context, looked that context's realm up in a map, and made an object to say which realm it was, two
//! blocks of the heap that it gave back as it returned: 1,370 of the 6,400 instructions of `URL.parse()`. The realm of the function is the
//! last call's, and has the object.
//!
//! - no handle and no block is made for a call;
//! - what the operation makes and what it throws is of its function's realm, whatever the function is called on, and one can be called while the
//!   arguments of another are converted;
//! - an argument may end the realm that the call runs in, and an operation of an ended realm can still be called.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

test "a static operation's call makes no handle of the engine's for itself" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    for ([_][]const u8{
        loopOf("if (URL.canParse('https://a.test/x')) k++;"),
        loopOf("if (URL.parse('https://a.test/x') !== null) k++;"),
        loopOf("if (URL.parse('/x', 'https://a.test/') !== null) k++;"),
        loopOf("if (URL.parse('/x') === null) k++;"),
    }) |loop| {
        // What the page keeps for them once is made.
        try fixture.expectOk(loop);
        const before = try fixture.counter("globals_created");
        try fixture.expectOk(loop);
        const made = try fixture.counter("globals_created") - before;
        errdefer std.debug.print("{d} handles of {s}\n", .{ made, loop });
        try testing.expect(made < 50);
    }
}

test "what a static operation makes and throws is of its function's realm, on any receiver, one in another and as the realm ends" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // (Chrome 160 takes a space in a host for "%20", and throws the error of `ReadableStream.from(5)` in the page's realm.)
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (name, got, wanted) => { if (got !== wanted) bad.push(`${name}: [${got}], not [${wanted}]`); };
        \\  const thrown = (f, type) => { try { return 'gave ' + f(); } catch (e) { return e instanceof type ? e.name : 'another realm\'s ' + e.name; } };
        \\  const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow;
        \\  for (let i = 0; i < 3; i++) {
        \\    // Its object is of the function's realm, whatever it is called on.
        \\    const url = w.URL.parse('https://a.test/x?' + i);
        \\    is('of the frame', [url instanceof w.URL, url instanceof URL, Object.getPrototypeOf(url) === w.URL.prototype, url.href].join(), 'true,false,true,https://a.test/x?' + i);
        \\    is('called on another', w.URL.parse.call(URL, '../y', url) instanceof w.URL, true);
        \\    is('called on nothing', Reflect.apply(w.URL.parse, undefined, ['../y', 'https://a.test/x/z']).href, 'https://a.test/y');
        \\    is('the page\'s', URL.parse('https://a.test/x') instanceof URL, true);
        \\    is('a signal', [w.AbortSignal.abort() instanceof w.AbortSignal, w.AbortSignal.abort().reason instanceof w.DOMException, AbortSignal.abort(i).reason].join(), 'true,true,' + i);
        \\    is('any', [AbortSignal.any([AbortSignal.abort(i)]).reason, AbortSignal.any([]).aborted].join(), i + ',false');
        \\    is('a response', [w.Response.json(i) instanceof w.Response, w.Response.error().type, w.Response.redirect('https://a.test/', 302).status].join(), 'true,error,302');
        \\    is('points and matrices', [w.DOMPoint.fromPoint({ x: i }).x, w.DOMPoint.fromPoint() instanceof w.DOMPoint, DOMRect.fromRect({ width: 2 }).width, DOMMatrix.fromMatrix().isIdentity].join(), i + ',true,2,true');
        \\    is('a yes and a no', [URL.canParse('https://a.test/'), URL.canParse('/x'), URL.canParse('/x', 'https://a.test/')].join(), 'true,false,true');
        \\    is('no url', [URL.parse('/x'), URL.parse('https://a b/'), URL.parse('/x', 'https://a b/')].join(), ',,');
        \\    // What it throws is of its realm.
        \\    is('no argument', thrown(() => w.URL.parse(), w.TypeError), 'TypeError');
        \\    is('an argument that throws', thrown(() => w.URL.parse({ toString() { throw new RangeError('mine'); } }), RangeError), 'RangeError');
        \\    is('a symbol', thrown(() => w.URL.parse(Symbol()), w.TypeError), 'TypeError');
        \\    is('no signals', thrown(() => w.AbortSignal.any(5), w.TypeError), 'TypeError');
        \\    is('a status', thrown(() => w.Response.redirect('https://a.test/', 200), w.RangeError), 'RangeError');
        \\    is('no iterable', thrown(() => w.ReadableStream.from(5), w.TypeError), 'TypeError');
        \\    is('a static attribute', w.PerformanceObserver.supportedEntryTypes === w.PerformanceObserver.supportedEntryTypes && w.PerformanceObserver.supportedEntryTypes !== PerformanceObserver.supportedEntryTypes, true);
        \\    // One in the conversion of the arguments of another.
        \\    is('one in another', URL.parse({ toString() { return w.URL.parse('https://a.test/in').href + URL.parse('https://b.test/').host; } }).href, 'https://a.test/inb.test');
        \\  }
        \\  const kept = [w.URL.parse('https://a.test/kept'), w.AbortSignal.abort('why')];
        \\  // An argument that ends the realm that the call runs in.
        \\  const { parse, canParse } = w.URL, { abort } = w.AbortSignal;
        \\  const ending = { toString() { frame.remove(); return 'https://a.test/gone'; } };
        \\  let gone; try { gone = canParse(ending); } catch (e) { gone = e.name; }
        \\  is('a realm that ends', gone, true);
        \\  is('what it made', [kept[0].href, kept[1].reason].join(), 'https://a.test/kept,why');
        \\  is('after it', canParse('https://a.test/'), true);
        \\  is('after it, no', canParse('/x'), false);
        \\  const left = (f) => { try { const o = f(); return o === undefined ? 'undefined' : o === null ? 'null' : typeof o; } catch (e) { return e.name; } };
        \\  globalThis.leftOver = [left(() => parse('https://a.test/')), left(() => abort())].join();
        \\  return bad.length ? bad.length + ': ' + bad.join('; ') : 'ok';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("URL.parse('https://a.test/x').href === 'https://a.test/x' && URL.canParse('https://a.test/') ? 'ok' : 'no'");
}
