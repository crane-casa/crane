//! Lane evt657 round 44 (GitHub #928): what a DOMException costs beside its stack.
//!
//! An exception has a name, a message and a code. The name is most often one of the standard's, and the message a line; the message
//! was a block of its own, the page's `new DOMException()` took the binding's general way because its object gets a `stack`, and every
//! exception ended by the steps of its destruction chain. An aborted request makes one, and so does every failed call: 5,700 of the
//! 16,300 instructions of `new DOMException('m', 'AbortError')` were Crane's own, the engine's capture of the stack the rest.
//!
//! The message is in the exception itself up to a length, its object is linked as any other constructor's is, and it ends plainly
//! (runtime.VTable.ends_plainly). The first two tests count. The third reads messages and names of every length around that one,
//! before and after collections, and the last what a page may do to the constructor while it runs.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");

fn counter(name: []const u8) !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |each| if (std.mem.eql(u8, each.name, name)) return @intCast(each.value);
    return error.CounterMissing;
}

const round_size = 1000;

const Case = struct { what: []const u8, make: []const u8 };

const cases = [_]Case{
    .{ .what = "of a page, with a name of the standard's", .make = "new DOMException('m', 'AbortError');" },
    .{ .what = "of a page, with nothing", .make = "new DOMException();" },
    .{ .what = "of a page, with a name of its own and a long message", .make = "new DOMException('a message that is longer than most of them are: ' + i, 'A name of a page ' + i);" },
    .{ .what = "of a failed call", .make = "try { document.createElement(''); } catch {}" },
    .{ .what = "of abort()", .make = "new AbortController().abort();" },
};

fn endPlainly() !void {
    const page = try h.Page.open();
    defer page.close();
    var failed = false;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(() => {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})(); TestUtils.gc(); TestUtils.gc();", .{ round_size, case.make });
        defer testing.allocator.free(source);
        try page.run(source);
        const before = try counter("plain_object_ends");
        try page.run(source);
        const ended = try counter("plain_object_ends") - before;
        // The controller of abort() ends plainly too.
        const wanted: usize = if (std.mem.eql(u8, case.what, "of abort()")) 2 * round_size else round_size;
        if (ended < wanted * 9 / 10) {
            std.debug.print("an exception {s}: {d} of {d} ended plainly\n", .{ case.what, ended, wanted });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r44: an exception ends with no destruction chain, whoever made it" {
    try h.onFreshThread(endPlainly);
}

fn linkedPlainly() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("new DOMException('first');");
    const before = try counter("plain_object_wraps");
    try page.run("(() => { for (let i = 0; i < 100; i++) new DOMException('m', 'AbortError'); })();");
    try testing.expectEqual(before + 100, try counter("plain_object_wraps"));
}

test "evt657 r44: the object that new DOMException() makes is linked as any other constructor's" {
    try h.onFreshThread(linkedPlainly);
}

fn texts() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\const bodies = ['x', '\u00e9', '\u4e2d', '\u{1f600}'];
        \\const known = { AbortError: 20, SyntaxError: 12, EncodingError: 0, Error: 0, QuotaExceededError: 22 };
        \\const names = [...Object.keys(known), '', 'Mine', 'n'.repeat(39), 'n'.repeat(41), 'AbortErro', 'AbortErrorr', '\u4e2d\u6587'];
        \\globalThis.expected = [];
        \\globalThis.kept = [];
        \\// Every length around that of the place an exception has for a message, in bytes of each kind of character.
        \\for (let length = 0; length < 100; length++) for (const body of bodies) {
        \\  const message = body.repeat(length), name = names[(length + body.codePointAt(0)) % names.length];
        \\  kept.push(new DOMException(message, name));
        \\  expected.push([message, name, known[name] ?? 0]);
        \\}
        \\globalThis.wrong = () => kept.findIndex((e, i) => e.message !== expected[i][0] || e.name !== expected[i][1] || e.code !== expected[i][2] || !(e.stack.length > 0) || String(e) !== (e.message ? (e.name ? e.name + ': ' : '') + e.message : e.name));
        \\{
        \\  const at = wrong();
        \\  if (at >= 0) throw new Error('at ' + at + ': ' + JSON.stringify([kept[at].name, kept[at].message, kept[at].code, String(kept[at])]) + ' for ' + JSON.stringify(expected[at]));
        \\}
    );
    for (0..2) |_| {
        try page.run("(() => { for (let i = 0; i < 2000; i++) new DOMException('another message that comes and goes ' + i, 'Name' + i); })(); TestUtils.gc(); TestUtils.gc();");
        try page.run("{ const at = wrong(); if (at >= 0) throw new Error('at ' + at + ' after a collection'); }");
    }
    // Copies of them, and those that nobody keeps.
    try page.run(
        \\{
        \\  const copies = kept.map((e) => structuredClone(e));
        \\  const at = copies.findIndex((e, i) => e.message !== expected[i][0] || e.name !== expected[i][1] || e.code !== expected[i][2]);
        \\  if (at >= 0) throw new Error('the copy at ' + at);
        \\}
        \\kept.length = 0; expected.length = 0;
        \\TestUtils.gc(); TestUtils.gc();
    );
}

test "evt657 r44: an exception has its message and its name, whatever their length, until it goes" {
    try h.onFreshThread(texts);
}

fn conversions() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\new DOMException('first');
        \\const log = [];
        \\const say = (what, back) => ({ toString() { log.push(what); return back; } });
        \\const wants = (got, want, what) => { if (String(got) !== String(want)) throw new Error(what + ': ' + got + ' for ' + want); };
        \\// The message is converted before the name, each once, and undefined is none given.
        \\const e = new DOMException(say('message', 'm'), say('name', 'DataError'));
        \\wants([log.join(), e.message, e.name, e.code], 'message,name,m,DataError,0', 'converted');
        \\const f = new DOMException(undefined, undefined);
        \\wants([f.message, f.name, f.code], ',Error,0', 'undefined');
        \\wants([new DOMException(null).message, new DOMException(1.5, null).name], 'null,null', 'null');
        \\// One that throws makes none, and what it throws is what the page gets.
        \\const mine = {};
        \\try { new DOMException({ toString() { throw mine; } }); throw 0; } catch (err) { if (err !== mine) throw new Error('not mine'); }
        \\try { new DOMException(Symbol()); throw 0; } catch (err) { if (!(err instanceof TypeError)) throw new Error('not a TypeError'); }
        \\try { DOMException('m'); throw 0; } catch (err) { if (!(err instanceof TypeError)) throw new Error('called without new'); }
        \\// The stack is of the constructor's call, of a class of the page's too, whose prototype the object has.
        \\class Mine extends DOMException { constructor(m) { super(m, 'AbortError'); this.more = 1; } get name() { return 'Mine'; } }
        \\function caller() { return [new DOMException('m'), new Mine('n')]; }
        \\const [plain, derived] = caller();
        \\const line = (err, i) => /at (?:new )?(\w+)/.exec(err.stack.split('\n')[i])?.[1];
        \\wants([line(plain, 1), line(derived, 1), line(derived, 2)], 'caller,Mine,caller', 'the stack');
        \\wants([derived.name, derived.code, derived.more, derived instanceof Mine, Object.getPrototypeOf(derived) === Mine.prototype, derived.message], 'Mine,20,1,true,true,n', 'derived');
        \\wants(Object.getOwnPropertyNames(plain), '', 'its own properties');
        \\const d = Object.getOwnPropertyDescriptor(Error.prototype, 'stack');
        \\wants([d.enumerable, d.configurable], 'false,true', 'the property');
        \\plain.stack = 'set'; wants(plain.stack, 'set', 'written');
        \\// No limit, no lines.
        \\Error.stackTraceLimit = 0; wants(new DOMException('m').stack.split('\n').length, 1, 'no lines'); Error.stackTraceLimit = 10;
        \\// Another realm's.
        \\const inside = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\const theirs = new inside.DOMException('m', 'AbortError'), reflected = Reflect.construct(DOMException, ['m'], inside.DOMException);
        \\wants([theirs instanceof inside.DOMException, theirs instanceof DOMException, reflected instanceof inside.DOMException, reflected.message], 'true,false,true,m', 'the realm');
        \\wants([Error.isError(plain), Error.isError(derived), Error.isError(theirs)], 'true,true,true', 'Error.isError');
    );
}

test "evt657 r44: what a page can tell of the constructor of an exception" {
    try h.onFreshThread(conversions);
}
