//! `new Blob(['some text'], { type: 'text/plain' })`: a plain array of texts where a sequence of a Blob's parts is taken (File API 3.1; Web IDL 3.2.21
//! "Sequences").
//!
//! The binding took each part by a handle of its own, read the array's length again before each, and made a list of copies of the texts, of which the Blob made its
//! bytes: more than half of the instructions of `await new Blob(['hello ', 'world']).text()`. Where all of it is plain data nobody can tell how it was read, so it
//! is read in one go (v8_wrapper.cpp "PAIRS OF TEXTS"), and the constructor's steps run outside the binding's bracket (codegen direct_members.zig
//! `plain_constructors`).
//!
//! - It engages: no entry of the binding's.
//! - It gives what the steps one by one give: the oracle is the same content behind a Proxy, whose every step the page could see.
//! - What a page can see is what it was: getters, and an iterator that it put in the place of the arrays'.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

const Fixture = bind621_page.Fixture;

const direct_calls = [_][]const u8{
    "new Blob(['hello ', 'world']).size === 11",
    "new Blob(['hello ' + i], { type: 'text/plain' }).type === 'text/plain'",
    "new Blob([`{\"a\": ${i}, \"b\": \"some more of it\"}`], { type: 'application/json' }).size > 20",
    "new Blob([]).size === 0",
    "new Blob().size === 0",
    "new Blob(undefined, { type: 'A/B' }).type === 'a/b'",
    "new Blob(['a\\r\\nb'], { endings: 'native' }).size === 3",
};

test "a Blob of plain texts is made with no binding entry" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var wrong: usize = 0;
    try fixture.expectOk("new Blob(); new Blob(['a']); 'ok'");
    inline for (direct_calls) |body| {
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime bind621_page.loopOf("if (" ++ body ++ ") k++;"));
        const entered = try fixture.bindingEntries() - entries;
        // Something may be owed at one call's return, which the generic callback pays.
        if (entered > 5) {
            std.debug.print("{s}: {d} of 100 took the generic way\n", .{ body, entered });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

/// `told(blob)`: a promise of its type and its bytes. `compare(lists)`: each list as it is and behind a Proxy, with each of the options.
const setup =
    \\globalThis.told = async (make) => { try { const b = make(); return b.type + ':' + b.size + ':' + JSON.stringify([...new Uint8Array(await b.arrayBuffer())]); } catch (e) { return e.constructor.name; } };
    \\globalThis.behind = (list) => typeof list !== 'object' || list === null ? list : new Proxy(list, {});
    \\globalThis.compare = async (lists) => { const bad = [];
    \\  for (const [what, make] of Object.entries(lists)) for (const options of [undefined, {}, { type: 'Text/Plain' }, { type: 'x'.repeat(60) }, { type: 'h\u00e9' }, { endings: 'native' }, { endings: 'transparent', type: 'a/b' }]) {
    \\    const said = []; for (let i = 0; i < 3; i++) said.push(await told(() => new Blob(make(), options)));
    \\    const want = await told(() => new Blob(behind(make()), options)); if (said.some((one) => one !== want)) bad.push(`${what}, ${JSON.stringify(options)}: ${said.join(' then ')} for ${want}`);
    \\  }
    \\  return bad.slice(0, 12).join('\n') || 'ok'; };
    \\globalThis.answer = ''; globalThis.ask = (promise) => { answer = ''; promise.then((a) => { answer = a; }, (e) => { answer = String(e); }); return 'ok'; };
    \\'ok'
;

fn expectAnswer(fixture: *Fixture, comptime source: []const u8) !void {
    try fixture.expectOk("ask((async () => { " ++ source ++ " })())");
    const waiting: @import("give_up").Deadline = .default();
    while (true) {
        const said = try @import("engine").evaluateClassicScriptToString(try fixture.realm(), .{ .utf8 = "answer" }, "", null, testing.allocator, .{ .report = bind621_page.ignoreReport });
        defer testing.allocator.free(said);
        if (said.len != 0) return testing.expectEqualStrings("ok", said);
        try waiting.check("the Blobs to be read");
        _ = try fixture.browser.runEventLoopBlocking(5);
    }
}

test "a Blob of an array that is read in one go is the one that the steps one by one make" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try expectAnswer(&fixture,
        \\const long = 'x'.repeat(5000), part = (n) => 'part-' + n + '-and-more-of-it-' + (n * 7), bytes = new Uint8Array([1, 2, 3]);
        \\return compare({
        \\  'none': () => [], 'one': () => ['a'], 'three': () => ['a', '', 'bc'], 'lines': () => ['a\r\nb\rc\n', '\r', '\n'], 'numbers': () => [1, 0, -7, 1073741823], 'a fraction': () => ['a', 0.5], 'fractions': () => [0.5, 1.5], 'minus zero': () => [-0], 'others': () => [true, null, undefined],
        \\  'an object': () => ['a', { toString: () => 'made' }], 'an array': () => [['x', 'y'], 'z'], 'one that throws': () => ['a', { toString() { throw new RangeError('mine'); } }], 'a symbol': () => [Symbol('s')], 'a BigInt': () => [10n], 'a String object': () => [new String('ab')],
        \\  'bytes': () => [bytes, 'a'], 'a buffer': () => ['a', bytes.buffer], 'a Blob': () => ['a', new Blob(['b']), 'c'], 'a File': () => [new File(['b'], 'n')],
        \\  'Latin letters': () => ['h\u00e9'], 'beyond Latin': () => ['a', '\u65e5\u672c'], 'half a pair': () => ['\ud800', 'x'], 'a zero': () => ['x\0y'], 'made of parts': () => [part(1), part(2) + part(3), 'x' + part(4)], 'a long one': () => [long, 'b'], 'long together': () => Array.from({ length: 30 }, () => 'y'.repeat(200)), 'many': () => Array.from({ length: 60 }, (_, i) => 'v' + i), 'thirty': () => Array.from({ length: 30 }, (_, i) => 'v' + i),
        \\  'a hole': () => ['a', , 'b'], 'a sparse one': () => { const l = ['a']; l[5] = 'b'; return l; }, 'a very sparse one': () => { const l = ['a']; l[5000] = 'b'; return l; }, 'an accessor': () => Object.defineProperty(['a', 'x'], 1, { get: () => 'got' }), 'frozen': () => Object.freeze(['a', 'b']), 'more to it': () => Object.assign(['a'], { more: 1 }),
        \\  'a class of arrays': () => new (class extends Array {})('a', 'b'), 'one with an iterator': () => Object.assign(['a'], { *[Symbol.iterator]() { yield 'its'; } }), 'a Set': () => new Set(['a', 'b']), 'typed': () => bytes, 'arguments': () => (function () { return arguments; })('a', 'b'),
        \\  'a text': () => 'ab', 'a number': () => 5, 'null': () => null, 'an object with none': () => ({}),
        \\});
    );
}

test "what a page can see of the making of a Blob is what it was" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try expectAnswer(&fixture,
        \\const bad = [], is = (what, got, want) => { if (got !== want) bad.push(`${what}: ${got} for ${want}`); };
        \\for (let i = 0; i < 3; i++) {
        \\  const seen = [], log = (what, value) => { seen.push(what); return value; }, list = [{ toString() { list.push('late'); return log('part', 'a'); } }, 'b'];
        \\  is('the order', await new Blob(list, { get type() { return log('type', 'x/y'); }, get endings() { return log('endings', 'native'); } }).text(), 'ablate'); is('what was seen', seen.join(), 'part,endings,type');
        \\  class Mine extends Blob { constructor(...given) { super(...given); this.mine = given.length; } } const mine = new Mine(['a', 'b'], { type: 'c/d' }); is('a class of the page', mine.mine + mine.type + (mine instanceof Mine) + await mine.text(), '2c/dtrueab');
        \\  const kept = []; for (let k = 0; k < 300; k++) kept.push(new Blob(['one ' + k, ' two'], { type: 'k/' + k })); is('three hundred', (await Promise.all(kept.map((b) => b.text()))).every((t, k) => t === `one ${k} two` && kept[k].type === 'k/' + k), true);
        \\}
        \\const was = Array.prototype[Symbol.iterator]; let asked = 0; Array.prototype[Symbol.iterator] = function () { asked++; return was.call(this); };
        \\const replaced = new Blob(['a', 'b']); const times = asked; Array.prototype[Symbol.iterator] = was; is('an iterator of the page', times + await replaced.text(), '1ab'); is('and after', await new Blob(['a', 'b']).text(), 'ab');
        \\return bad.join('\n') || 'ok';
    );
}
