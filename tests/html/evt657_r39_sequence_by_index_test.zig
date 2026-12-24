//! Lane evt657 round 39 (GitHub #948): an Array that a page gives where a sequence is wanted is read by its index.
//!
//! WebIDL 3.2.21 creates a sequence by the value's @@iterator: a method got, an iterator made, and for each item a call of its
//! `next`, an object made for the answer and two properties read of it. For an Array whose iteration nobody changed that is, step
//! for step, the length read again and the item at the next index got. `AbortSignal.any([a, b])` took 22,000 instructions, 14,900
//! of them for that walk of two signals, where Chrome 160, Firefox 161 and Safari 27.3 make no iterator.
//!
//! The first test counts which way each kind of argument, member and element goes, and holds what comes of them to the same answers
//! in a page whose own script has put an iterator on some array, where every one goes the long way. The second replaces what an
//! Array iterates by, each way there is, and looks for the replacement in what each binding makes.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const Fixture = @import("bind621_page.zig").Fixture;

/// A statement whose last expression reads `is`, and how many Arrays its conversions read by index.
const Case = struct { []const u8, []const u8, i64 };

const cases = [_]Case{
    // An argument, a dictionary's member, a union's, a sequence in a sequence, and the argument that chose the overload.
    .{ "AbortSignal.any([new AbortController().signal, new AbortController().signal]).aborted", "false", 1 },
    .{ "AbortSignal.any([new AbortController().signal, AbortSignal.abort()]).aborted", "true", 1 },
    .{ "AbortSignal.any([]).aborted", "false", 1 },
    .{ "new Blob(['ab', 'c', new Blob(['de'])]).size", "5", 2 },
    .{ "new File(['ab', 'c'], 'name').size", "3", 1 },
    // (Each with a fraction: pairs of texts and of small integers are read in one go, node650_plain_pairs_test.)
    .{ "new URLSearchParams([['a', 1.5], ['b', '2']]).toString()", "a=1.5&b=2", 3 },
    .{ "const h = new Headers([['a', 1.5], ['b', '2']]); [h.get('a'), h.get('b')]", "1.5,2", 3 },
    .{ "new IntersectionObserver(() => {}, { threshold: [0, 0.5, 1] }).thresholds.join()", "0,0.5,1", 1 },
    .{ "const o = new MutationObserver(() => {}), e = document.createElement('i'); o.observe(e, { attributeFilter: ['class', 'id'] }); e.id = e.title = e.className = 'x'; o.takeRecords().map((r) => r.attributeName)", "class,id", 1 },
    .{ "const b = new ArrayBuffer(8), c = structuredClone(b, { transfer: [b] }); [b.byteLength, c.byteLength]", "0,8", 1 },
    .{ "const b = new ArrayBuffer(4), c = new MessageChannel(); c.port1.postMessage(b, [b]); b.byteLength", "0", 1 },
    .{ "const c = new MessageChannel(), e = new MessageEvent('m', { ports: [c.port1, c.port2] }); [e.ports.length, e.ports[1] === c.port2]", "2,true", 1 },
    // The length is read before each item, and an item in its turn.
    .{ "const a = ['x', { toString() { a.push('zz'); return 'y'; } }]; new Blob(a).size", "4", 1 },
    .{ "const a = ['x', { toString() { a.length = 2; return 'y'; } }, 'z']; new Blob(a).size", "2", 1 },
    .{ "const a = [{ toString() { a[1] = 'long'; return 'y'; } }, 'z']; new Blob(a).size", "5", 1 },
    .{ "const log = [], a = ['x', 0, 'z']; Object.defineProperty(a, 1, { get() { log.push('got'); a.length = 2; return 'abc'; } }); [new Blob(a).size, ...log]", "4,got", 1 },
    // A hole is what the prototypes have there.
    .{ "const a = ['x', , 'y'], bare = new Blob(a).size; Array.prototype[1] = 'abcd'; const had = new Blob(a).size; delete Array.prototype[1]; [bare, had]", "11,6", 2 },
    .{ "const a = []; a[40] = 'x'; new Blob(a).size", "361", 1 },
    .{ "[new Blob(Object.freeze(['a', 'b'])).size, new Blob(Array(3000).fill('ab')).size, new Blob([1.5, 2, true, null]).size]", "2,6000,12", 3 },
    // What is thrown there comes out, and nothing after it is read.
    .{ "const log = [], item = (name) => ({ toString() { log.push(name); return name; } }); const a = [item('a'), { toString() { throw new RangeError('no'); } }, item('c')]; let threw; try { new Blob(a); } catch (e) { threw = e.name; } [threw, ...log]", "RangeError,a", 1 },
    .{ "const log = [], a = [new AbortController().signal, {}]; Object.defineProperty(a, 2, { get() { log.push('read'); } }); let threw; try { AbortSignal.any(a); } catch (e) { threw = e.name; } [threw, ...log]", "TypeError", 1 },
    .{ "const a = ['x']; Object.defineProperty(a, 1, { get() { throw new RangeError('no'); } }); let threw; try { new Blob(a); } catch (e) { threw = e.name; } threw", "RangeError", 1 },
    .{ "[() => new Blob([Symbol()]), () => new Headers([['a', '1'], ['b']]), () => AbortSignal.any([null]), () => new URLSearchParams([['a', '1'], 7])].map((f) => throwsIn(TypeError, f)).join()", ",,,", 7 },
    // What is no Array of this page's, or iterates by something of its own, is iterated.
    .{ "[new Blob(new Set(['a', 'bc'])).size, new Blob((function* () { yield 'a'; yield 'bc'; })()).size, new Blob(new Proxy(['a', 'bc'], {})).size, new Blob(new String('abc')).size, new Blob(new Uint8Array([10, 20])).size]", "3,3,3,3,4", 0 },
    .{ "class Own extends Array {} class Other extends Array { *[Symbol.iterator]() { yield 'abcd'; } } [new Blob(Own.of('a', 'bc')).size, new Blob(Other.of('a', 'bc')).size]", "3,4", 0 },
    .{ "const w = document.body.appendChild(document.createElement('iframe')).contentWindow; [new Blob(w.Array.of('a', 'bc')).size, new w.Blob(w.Array.of('a', 'bc')).size]", "3,3", 1 },
    .{ "[() => new Blob(Object.setPrototypeOf(['a'], null)), () => new Blob({ length: 1, 0: 'a' }), () => AbortSignal.any(7), () => AbortSignal.any()].map((f) => throwsIn(TypeError, f)).join()", ",,,", 0 },
    .{ "[new Headers({ a: '1' }).get('a'), new URLSearchParams({ b: '2' }).toString()]", "1,b=2", 0 },
};

fn holds(fixture: *Fixture, case: Case) !void {
    var source: [3600]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&source, "{{ const got = String(eval({f})); got === {f} ? 'ok' : got }}", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) }));
}

test "evt657 r39: an Array that iterates by default is read by index wherever a sequence is wanted, and comes out as its iterator has it" {
    for ([_]bool{ true, false }) |by_default| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        // An iterator that some array has for its own, the one it had: from here the engine does not know what any iterates by.
        if (!by_default) try fixture.expectOk("const some = []; some[Symbol.iterator] = Array.prototype[Symbol.iterator]; 'ok'");
        var failed = false;
        for (cases) |case| {
            const before = try fixture.counter("sequence_array_fast_reads");
            holds(&fixture, case) catch |err| {
                std.debug.print("by default: {}, {s}: {t}\n", .{ by_default, case[0], err });
                failed = true;
                continue;
            };
            if (builtin.mode != .debug) continue;
            const read = try fixture.counter("sequence_array_fast_reads") - before;
            if (read == if (by_default) case[2] else 0) continue;
            std.debug.print("by default: {}, {s}: {d} arrays read by index, not {d}\n", .{ by_default, case[0], read, case[2] });
            failed = true;
        }
        try testing.expect(!failed);
    }
}

/// Each is run in a page of its own, whose Arrays iterate by default until then.
const replaced = [_][]const u8{
    "Array.prototype[Symbol.iterator] = function* () { yield* items; };",
    "Object.defineProperty(Array.prototype, Symbol.iterator, { configurable: true, get() { return function* () { yield* items; }; } });",
    "delete Array.prototype[Symbol.iterator]; Object.prototype[Symbol.iterator] = function* () { yield* items; };",
    "list[Symbol.iterator] = function* () { yield* items; };",
    "Object.defineProperty(list, Symbol.iterator, { get() { return function* () { yield* items; }; } });",
    "const walk = items.values(); Object.getPrototypeOf([][Symbol.iterator]()).next = () => walk.next();",
};

/// What each makes of `list`, an Array with nothing in it, when its iterator has the `items` of a Set, which keeps them out of the
/// reach of what is done to Arrays.
const readers = [_]struct { []const u8, []const u8, []const u8 }{
    .{ "add(AbortSignal.abort())", "AbortSignal.any(list).aborted", "true" },
    .{ "add('ab').add('cde')", "new Blob(list).size", "5" },
    .{ "add(new Set().add('a').add('1'))", "new URLSearchParams(list).toString()", "a=1" },
    .{ "add(new Set().add('a').add('1'))", "new Headers(list).get('a')", "1" },
    .{ "add('id')", "const o = new MutationObserver(() => {}), e = document.createElement('i'); o.observe(e, { attributeFilter: list }); e.id = e.title = 'x'; o.takeRecords().length", "1" },
    .{ "add(new ArrayBuffer(8))", "new MessageChannel().port1.postMessage(0, list); items.values().next().value.byteLength", "0" },
    .{ "add(new ArrayBuffer(8))", "structuredClone(0, { transfer: list }); items.values().next().value.byteLength", "0" },
};

test "evt657 r39: what a page puts in the place of an Array's iterator is what each sequence is made by" {
    var failed = false;
    for (replaced) |how| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        for (readers) |reader| {
            var source: [1200]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "globalThis.list = []; globalThis.items = new Set().{s}; {{ {s} }} 'ok'", .{ reader[0], how }));
            holds(&fixture, .{ reader[1], reader[2], 0 }) catch |err| {
                std.debug.print("{s} for {s}: {t}\n", .{ how, reader[1], err });
                failed = true;
            };
        }
    }
    try testing.expect(!failed);
}

test "evt657 r39: an iterator whose walk has begun is not asked again for its next()" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The engine read `next` before the first item, whose conversion puts another there: that one is for the walks after it.
    try holds(&fixture, .{ "const proto = Object.getPrototypeOf([][Symbol.iterator]()), own = proto.next; const a = [{ toString() { proto.next = () => ({ done: true }); return 'ab'; } }, 'cd']; const sizes = [new Blob(a).size, new Blob(['ab', 'cd']).size]; proto.next = own; sizes.join()", "4,0", 1 });
}
