//! Lane evt657 round 45 (GitHub #927): `AbortSignal.any([a, b])` of a page's script.
//!
//! A page makes one of its own signal and a timeout's for a request. The list was read by the general way: the realm's own Array made
//! to be asked for its prototype, each signal by a handle of its own, held by another to the end of the call, and a block for the list
//! of them; 2,000 of the 6,900 instructions of `AbortSignal.any([signal])`, where Chrome 160 takes 2,900 for all of it. An Array of a
//! few signals that iterates by default is read where its items are, in one entry into the engine.
//!
//! The first test counts such calls. The second asks for what a page can tell of any(), by the direct way and by the generic callback,
//! of every kind of list; the third makes signals of lists at random, aborts some and holds each to what the standard's steps say.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.controllers = Array.from({ length: 12 }, () => new AbortController());
    \\globalThis.signals = controllers.map((c) => c.signal);
    \\globalThis.log = [];
    \\'ok'
;

test "evt657 r45: any() of a few signals is a call of the binding's direct kind" {
    if (comptime !bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk("AbortSignal.any([signals[0]]) instanceof AbortSignal ? 'ok' : 'none'");
    inline for (.{ "AbortSignal.any([signals[i % 12]])", "AbortSignal.any([signals[1], signals[2], signals[i % 12]])", "AbortSignal.any(signals.slice(0, 8))", "AbortSignal.any(lists[i % 3])" }) |call| {
        try fixture.expectOk("globalThis.lists = [[signals[3]], [signals[4], signals[5]], new Array(2).fill(signals[6])]; 'ok'");
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (" ++ call ++ ") k++;"));
        testing.expect(try fixture.counter("direct_member_calls") >= direct + 100) catch |err| {
            std.debug.print("the call: {s}\n", .{call});
            return err;
        };
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

/// Scripts whose answer is what a page can tell; `told(list)` is what any() makes of one, or what it throws.
const told_of =
    \\globalThis.told = (list) => {
    \\  let s; try { s = AbortSignal.any(list); } catch (e) { return e.constructor.name; }
    \\  if (!(s instanceof AbortSignal) || Object.getPrototypeOf(s) !== AbortSignal.prototype) return 'no signal';
    \\  return s.aborted ? 'aborted ' + String(s.reason) : 'waits';
    \\};
    \\globalThis.aborted = (reason) => { const c = new AbortController(); c.abort(reason); return c.signal; };
    \\globalThis.fresh = () => new AbortController().signal;
    \\'ok'
;

const stories = [_]struct { []const u8, []const u8 }{
    .{ "[[], [fresh()], [fresh(), fresh()], [aborted(1)], [fresh(), aborted('two'), aborted(3)], Array.from({ length: 30 }, fresh)].map(told).join()", "waits,waits,waits,aborted 1,aborted two,waits" },
    // What is no list of signals.
    .{ "[undefined, null, 1, {}, [1], [1.5], [null], [undefined], [{}], [document.body], [fresh(), 1], [fresh(), new AbortController()], [new EventTarget()], 'x', [Object.create(fresh())]].map(told).filter((said) => said !== 'TypeError').length", "0" },
    // A hole is undefined, and what the prototype has there is found.
    .{ "const holes = [fresh(), , fresh()]; const first = told(holes); Array.prototype[1] = aborted('found'); const second = told(holes); delete Array.prototype[1]; [first, second].join()", "TypeError,aborted found" },
    // Any iterable.
    .{ "[new Set([fresh(), aborted('set')]), (function* () { yield fresh(); yield aborted('gen'); })(), new Map(), { [Symbol.iterator]: () => [aborted('mine')][Symbol.iterator]() }].map(told).join()", "aborted set,aborted gen,waits,aborted mine" },
    // An Array of a class of the page's, one of another realm, one with a getter among its items, a frozen one, a Proxy.
    .{ "class List extends Array {} const inside = document.body.appendChild(document.createElement('iframe')).contentWindow; const lists = [List.of(fresh(), aborted('list')), inside.Array.of(aborted('inside')), Object.freeze([aborted('frozen')]), new Proxy([aborted('proxy')], {})]; let asked = 0; const got = [fresh()]; Object.defineProperty(got, 1, { get() { asked++; return aborted('got'); } }); [...lists.map(told), told(got), asked].join()", "aborted list,aborted inside,aborted frozen,aborted proxy,aborted got,1" },
    // Signals of another realm.
    .{ "const inside = document.body.appendChild(document.createElement('iframe')).contentWindow; const c = new inside.AbortController(), s = AbortSignal.any([c.signal]), t = inside.AbortSignal.any([fresh()]); c.abort('there'); [s instanceof AbortSignal, s.aborted, s.reason, t instanceof inside.AbortSignal].join()", "true,true,there,true" },
    // More arguments than one are not looked at, and the function has no need of a receiver.
    .{ "const any = AbortSignal.any; [any([fresh()], 1).aborted, any.call(null, [aborted(1)]).reason, any.call(document, [aborted(2)]).reason, any.length].join()", "false,1,2,1" },
    // A list twice the same signal follows it once.
    .{ "const c = new AbortController(), s = AbortSignal.any([c.signal, c.signal, c.signal]); let heard = 0; s.onabort = () => heard++; c.abort(); [heard, s.aborted].join()", "1,true" },
    // What a page puts in the iterator's place is seen: last, as it is so for the agent from here.
    .{ "const saved = Array.prototype[Symbol.iterator]; let ran = 0; Array.prototype[Symbol.iterator] = function () { ran++; return saved.call([aborted('patched')]); }; const got = told([fresh()]); Array.prototype[Symbol.iterator] = saved; [got, ran, told([aborted('after')])].join()", "aborted patched,1,aborted after" },
};

test "evt657 r45: what a page can tell of any(), whatever it is given" {
    for ([_]bool{ true, false }) |by_direct| {
        const how = dom.node_steps.overrideDirectForTest(by_direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        try fixture.expectOk(told_of);
        var failed = false;
        for (stories) |case| {
            var source: [4096]u8 = undefined;
            fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const got = (0, eval)({f}), want = {f}; return String(got) === want ? 'ok' : got; }})()", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) })) catch {
                std.debug.print("by the direct way: {}\n", .{by_direct});
                failed = true;
            };
        }
        try testing.expect(!failed);
    }
}

test "evt657 r45: signals made of lists of others, some of them aborted, some let go of" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.seed = 11;
        \\globalThis.next = (n) => { seed = (seed * 48271) % 2147483647; return seed % n; };
        \\/// Each: a signal, the numbers of the controllers it follows, and how often it was heard.
        \\globalThis.controllers = Array.from({ length: 6 }, () => ({ c: new AbortController(), reason: undefined }));
        \\globalThis.made = [];
        \\globalThis.steps = (count) => {
        \\  const wrong = [];
        \\  for (let i = 0; i < count; i++) {
        \\    const what = next(10);
        \\    if (what < 5) {
        \\      const list = [], from = new Set(); let reason;
        \\      for (let n = next(11); n > 0; n--) {
        \\        if (made.length && next(2)) { const one = made[next(made.length)]; list.push(one.s); for (const f of one.from) from.add(f); reason ??= one.reason; }
        \\        else { const k = next(6); list.push(controllers[k].c.signal); from.add(k); reason ??= controllers[k].reason; }
        \\      }
        \\      const one = { s: AbortSignal.any(next(4) ? list : new Set(list)), from: reason ? new Set() : from, reason, heard: 0, wants: 0 };
        \\      if (next(2)) { one.s.addEventListener('abort', (e) => { if (e.target === one.s) one.heard++; }); one.listens = !reason; }
        \\      if (one.s.reason !== reason) wrong.push('the reason of a new one');
        \\      made.push(one);
        \\    } else if (what < 6) {
        \\      const k = next(6);
        \\      if (!controllers[k].reason) {
        \\        const reason = controllers[k].reason = { k };
        \\        controllers[k].c.abort(reason);
        \\        for (const one of made) if (!one.reason && one.from.has(k)) { one.reason = reason; if (one.listens) one.wants++; }
        \\      } else controllers[k] = { c: new AbortController(), reason: undefined, was: made.forEach((one) => one.from.delete(k)) };
        \\    } else if (made.length > 20) made.splice(next(made.length), 5);
        \\    for (const one of made) if (one.s.aborted !== !!one.reason || one.s.reason !== one.reason || one.heard !== one.wants) { wrong.push([i, one.s.aborted, one.heard, one.wants].join('/')); break; }
        \\  }
        \\  return wrong.slice(0, 3).join('; ') || 'ok';
        \\};
        \\'ok'
    );
    for (0..6) |_| {
        try fixture.expectOk("steps(400)");
        try fixture.collect();
    }
    try fixture.expectOk("steps(50)");
}
