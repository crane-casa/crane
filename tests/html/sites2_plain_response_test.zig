//! `new Response('some text', { status: 404 })`: its constructor's steps make an object and write it, no more, so for a call whose arguments are plain the binding runs
//! them outside its bracket (codegen direct_members.zig `plain_constructors`; GitHub #2034). What it gives, and what it throws, is what the generic callback does.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

const Fixture = bind621_page.Fixture;

const direct_calls = [_][]const u8{
    "new Response().status === 200",
    "new Response(undefined, { status: 201 }).status === 201",
    "new Response('text ' + i).headers.get('content-type') === 'text/plain;charset=UTF-8'",
    "new Response('text', { status: 404 }).status === 404",
    "new Response('').body !== null",
};

test "a Response of a text, or of nothing, is made with no binding entry" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var wrong: usize = 0;
    try fixture.expectOk("new Response(); new Response('a').headers.get('b'); new Response('a').body; 'ok'");
    inline for (direct_calls) |body| {
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime bind621_page.loopOf("if (" ++ body ++ ") k++;"));
        const entered = try fixture.bindingEntries() - entries;
        // The attribute of the first three may take one, and something may be owed at one call's return, which the generic callback pays.
        const others: i64 = if (std.mem.indexOf(u8, body, ".headers") != null or std.mem.indexOf(u8, body, ".body") != null) 200 else 0;
        if (entered > others + 5) {
            std.debug.print("{s}: {d} of 100 took the generic way\n", .{ body, entered });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a Response that is made so is what it was, and what it refuses it refuses" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const told = (make) => { try { const r = make(); return [r.status, r.statusText, r.ok, r.type, r.url, r.redirected, r.bodyUsed, r.body === null, JSON.stringify([...r.headers])].join('|'); } catch (e) { return e.constructor.name + ' ' + e.message; } };
        \\  // Another order of its options' members reads them one by one: a getter is seen.
        \\  const slow = (init) => init && Object.defineProperties({}, Object.fromEntries(Object.entries(init).map(([k, v]) => [k, { get: () => v, enumerable: true }])));
        \\  const bad = [], bodies = [undefined, null, '', 'a', 'h\u00e9', '\ud800', 'x'.repeat(5000), 5, true, {}, new String('b'), ['a', 'b']], inits = [undefined, {}, { status: 404 }, { status: 204 }, { status: 99 }, { status: 600 }, { status: 200.7 }, { statusText: 'Mine' }, { statusText: 'a\nb' }, { headers: { 'Content-Type': 'a/b', X: 'y' } }, { status: 500, statusText: 'No', headers: [['a', 'b']] }, { status: '201' }, { status: NaN }];
        \\  for (const body of bodies) for (const init of inits) for (let i = 0; i < 3; i++) { const said = told(() => new Response(body, init)), want = told(() => new Response(body, slow(init) ?? { get status() { return undefined; } })); if (said !== want) bad.push(`${String(body).slice(0, 9)}, ${JSON.stringify(init)}: ${said} for ${want}`); }
        \\  class Mine extends Response { constructor(...given) { super(...given); this.mine = given.length; } } const mine = new Mine('a', { status: 201 }); if (mine.mine !== 2 || mine.status !== 201 || !(mine instanceof Mine)) bad.push('a class of the page');
        \\  try { Response('a'); bad.push('no new'); } catch (e) { if (!(e instanceof TypeError)) bad.push('no new: ' + e); }
        \\  return bad.slice(0, 12).join('\n') || 'ok';
        \\})()
    );
    try fixture.expectOk("globalThis.texts = ''; (async () => { for (let i = 0; i < 300; i++) if (await new Response('text ' + i).text() !== 'text ' + i) return i; return 'all'; })().then((t) => { texts = String(t); }); 'ok'");
    const waiting: @import("give_up").Deadline = .default();
    while (true) {
        const said = try @import("engine").evaluateClassicScriptToString(try fixture.realm(), .{ .utf8 = "texts" }, "", null, testing.allocator, .{ .report = bind621_page.ignoreReport });
        defer testing.allocator.free(said);
        if (said.len != 0) return testing.expectEqualStrings("all", said);
        try waiting.check("the texts to be read");
        _ = try fixture.browser.runEventLoopBlocking(5);
    }
}
