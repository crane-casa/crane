//! Lane evt657 round 44 (GitHub #927): `controller.abort()` of a page's script.
//!
//! A page makes a controller for a request that it may cancel, and cancels it. Where nobody has read the controller's signal, abort()
//! made one to keep the reason in, an object with a block of its own that ended with the controller: 4,000 instructions of the 6,600
//! that `new AbortController().abort(1)` took, where Chrome 160 takes 4,850 for all of it. Nobody can tell what is not there: the
//! controller keeps the reason, and the signal is made, aborted, when somebody asks for it.
//!
//! Where the signal has been read, the call went by the binding's general way: a handle of the reason, a strong one of the signal for
//! the length of the steps, though the calling script has the controller in its frame and the controller has the signal.
//!
//! The first two tests count. The others hold what a page reads: the reason, whatever it is, whoever else let go of it and whenever
//! the signal is asked for.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.log = [];
    \\globalThis.told = () => log.splice(0).join(' ');
    \\globalThis.controllers = Array.from({ length: 300 }, () => new AbortController());
    \\globalThis.heard = 0;
    \\'ok'
;

/// How many objects the page's Browser has made so far.
fn objectsMade(fixture: *Fixture) u64 {
    return fixture.browser.scope.slab.generationNow();
}

test "evt657 r44: a controller that is aborted before anybody reads its signal makes none" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    const before = objectsMade(&fixture);
    try fixture.expectOk(comptime loopOf("controllers[i].abort(i); k++;"));
    try testing.expectEqual(before, objectsMade(&fixture));
    // The one exception of each.
    try fixture.expectOk(comptime loopOf("controllers[100 + i].abort(); k++;"));
    try testing.expectEqual(before + 100, objectsMade(&fixture));
    // The one signal of each, however often it is read.
    try fixture.expectOk(comptime loopOf("const c = controllers[i], s = c.signal; if (s.aborted && s.reason === i && c.signal === s) k++;"));
    try testing.expectEqual(before + 200, objectsMade(&fixture));
    try fixture.expectOk(comptime loopOf("const c = controllers[100 + i], s = c.signal; if (s.aborted && s.reason.name === 'AbortError' && c.signal === s && s.reason === s.reason) k++;"));
    try testing.expectEqual(before + 300, objectsMade(&fixture));
}

test "evt657 r44: aborting is a call of the binding's direct kind, heard or not" {
    if (comptime !bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    // Read, and read and heard; and one that nobody asked about.
    try fixture.expectOk("for (let i = 0; i < 100; i++) controllers[i].signal; for (let i = 100; i < 200; i++) controllers[i].signal.onabort = () => heard++; 'ok'");
    inline for (.{ "controllers[i].abort(i)", "controllers[100 + i].abort(i)", "controllers[200 + i].abort(i)", "controllers[i].abort(-i)" }) |call| {
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(call ++ "; k++;"));
        testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls")) catch |err| {
            std.debug.print("the call: {s}\n", .{call});
            return err;
        };
    }
    try fixture.expectOk("heard === 100 ? 'ok' : 'heard ' + heard");
}

/// Scripts whose answer is what a page can tell. `made(reason)` is a controller that was aborted before anybody read its signal.
const stories = [_]struct { []const u8, []const u8 }{
    // The reason is the value it was, whatever it is.
    .{
        "const values = [1, 0, -0, 1.5, 2 ** 40, NaN, '', 'text', 'x'.repeat(5000), null, false, true, 10n, Symbol.iterator, { a: 1 }, () => {}, document.body, window, new Error('e'), new AbortController().signal]; values.map((v) => { const c = new AbortController(); c.abort(v); return Object.is(c.signal.reason, v) && c.signal.aborted; }).join()",
        "true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,true",
    },
    // Undefined is none given.
    .{
        "[(c) => c.abort(), (c) => c.abort(undefined), (c) => c.abort(void 0, 1)].map((f) => { const c = new AbortController(); f(c); const r = c.signal.reason; return r instanceof DOMException && [r.name, r.code, r.message, r === c.signal.reason].join('/'); }).join()",
        "AbortError/20/The operation was aborted./true,AbortError/20/The operation was aborted./true,AbortError/20/The operation was aborted./true",
    },
    // The first abort stands, whether the signal was read between them or not.
    .{
        "const a = new AbortController(), b = new AbortController(); a.abort(1); a.abort(2); b.abort('one'); const s = b.signal; b.abort('two'); [a.signal.reason, s.reason, b.signal.reason, s === b.signal].join()",
        "1,one,one,true",
    },
    // Nobody hears an abort that came first.
    .{
        "const c = new AbortController(); c.abort(1); c.signal.onabort = () => log.push('heard'); c.signal.addEventListener('abort', () => log.push('heard')); c.abort(2); c.signal.dispatchEvent(new Event('abort')); told()",
        "heard heard",
    },
    // A signal that follows one that was aborted before it was read, and what a listener is told of it.
    .{
        "const c = new AbortController(), o = {}; c.abort(o); const any = AbortSignal.any([new AbortController().signal, c.signal]); const t = new EventTarget(); t.addEventListener('x', () => log.push('x'), { signal: c.signal }); t.dispatchEvent(new Event('x')); [any.aborted, any.reason === o, told() === ''].join()",
        "true,true,true",
    },
    // What throwIfAborted() throws is the reason itself.
    .{
        "const c = new AbortController(), o = {}; c.abort(o); try { c.signal.throwIfAborted(); } catch (e) { log.push(e === o); } told()",
        "true",
    },
    // A listener reads the signal aborted, with its reason, and its controller may be aborted again, or let go of, meanwhile.
    .{
        "let c = new AbortController(); const s = c.signal, o = {}; s.addEventListener('abort', (e) => { log.push(e.target === s, s.aborted, s.reason === o, e.isTrusted, e.bubbles, e.cancelable, e.constructor === Event); c.abort(1); c = null; }); s.addEventListener('abort', (e) => log.push(s.reason === o, e.currentTarget === s)); c.abort(o); told()",
        "true true true true false false true true true",
    },
    // A listener that throws stops nobody, and the call returns undefined.
    .{
        "const c = new AbortController(); window.onerror = () => { log.push('error'); return true; }; c.signal.addEventListener('abort', () => { throw new Error('mine'); }); c.signal.addEventListener('abort', () => log.push('next')); const got = c.abort(); window.onerror = null; [told(), got].join()",
        "error next,",
    },
    // Followers take the reason before anybody hears of it, and hear of it after their source.
    .{
        "const c = new AbortController(), a = AbortSignal.any([c.signal]), o = {}; c.signal.onabort = () => log.push('source', a.aborted, a.reason === o); a.onabort = () => log.push('a', c.signal.reason === o); c.abort(o); told()",
        "source true true a true",
    },
    // What the call's receiver has to be.
    .{
        "const abort = AbortController.prototype.abort; [() => abort.call({}), () => abort.call(document.body), () => abort.call(new AbortController().signal), () => abort.call(undefined), () => abort.call(Object.create(new AbortController()))].map((f) => { try { return f(); } catch (e) { return e.constructor === TypeError; } }).join()",
        "true,true,true,true,true",
    },
    // A class of the page's.
    .{
        "class Mine extends AbortController { abort(reason) { super.abort(['mine', reason].join(' ')); } } const c = new Mine(), d = new Mine(); c.abort('r'); d.signal; d.abort('s'); [c.signal.reason, d.signal.reason, c instanceof AbortController].join()",
        "mine r,mine s,true",
    },
};

test "evt657 r44: what a page can tell of an abort before and after its signal is read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    // Twice: the first wrapper of an interface, and the first call of a constructor, go another way.
    for (0..2) |_| for (stories) |case| {
        var source: [8192]u8 = undefined;
        fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const got = (0, eval)({f}), want = {f}; return String(got) === want ? 'ok' : got; }})()", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) })) catch {
            failed = true;
        };
    };
    try testing.expect(!failed);
}

test "evt657 r44: the reason that abort() makes says where it was called, not where the signal was read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\const c = new AbortController(), d = new AbortController(); d.signal;
        \\function stopping() { c.abort(); d.abort(); }
        \\stopping();
        \\const first = (e) => /at (\w+)/.exec(e.stack.split('\n')[1])?.[1];
        \\const got = (function reading() { return [c, d].map((each) => first(each.signal.reason)).join(); })();
        \\got === 'stopping,stopping' ? 'ok' : got
    );
}

test "evt657 r44: a reason is of the realm of the controller, whoever calls" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\const inside = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\const theirs = new inside.AbortController(), ours = new AbortController(), read = new inside.AbortController(); read.signal;
        \\theirs.abort(); AbortController.prototype.abort.call(read); inside.AbortController.prototype.abort.call(ours);
        \\const got = [theirs.signal.reason instanceof inside.DOMException, read.signal.reason instanceof inside.DOMException, ours.signal.reason instanceof DOMException, theirs.signal instanceof inside.AbortSignal, ours.signal instanceof AbortSignal].join();
        \\got === 'true,true,true,true,true' ? 'ok' : got
    );
}

test "evt657 r44: a controller keeps its reason through collections, and lets it go with itself" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\globalThis.kept = Array.from({ length: 40 }, (_, i) => { const c = new AbortController(); if (i % 4 === 1) c.signal; c.abort(i % 4 === 2 ? undefined : { mine: i }); return c; });
        \\globalThis.loops = Array.from({ length: 40 }, (_, i) => { const c = new AbortController(), reason = { c, self: null }; reason.self = reason; if (i & 1) reason.signal = c.signal; c.abort(reason); return new WeakRef(reason); });
        \\'ok'
    );
    for (0..2) |_| {
        try fixture.collect();
        try fixture.expectOk("(() => { const wrong = kept.filter((c, i) => i % 8 > 3 && !(i % 4 === 2 ? c.signal.reason.name === 'AbortError' : c.signal.reason.mine === i)).length; return wrong === 0 ? 'ok' : wrong + ' lost their reason'; })()");
    }
    // Those that nobody has read until now.
    try fixture.expectOk("(() => { const wrong = kept.filter((c, i) => !(i % 4 === 2 ? c.signal.reason.name === 'AbortError' : c.signal.reason.mine === i)).length; return wrong === 0 ? 'ok' : wrong + ' lost their reason'; })()");
    try fixture.expectOk("(() => { const left = loops.filter((ref) => ref.deref()).length; return left === 0 ? 'ok' : left + ' reasons stay'; })()");
}

test "evt657 r44: a listener may let everything go while it hears of an abort" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\for (let i = 0; i < 200; i++) {
        \\  let c = new AbortController(), follower = AbortSignal.any([c.signal]);
        \\  const o = { i };
        \\  c.signal.addEventListener('abort', (e) => { c = null; const junk = []; for (let j = 0; j < 50; j++) junk.push(new AbortController(), { j }, document.createElement('b')); if (e.target.reason === o) heard++; });
        \\  follower.addEventListener('abort', (e) => { follower = null; if (e.target.reason === o) heard++; });
        \\  c.abort(o);
        \\}
        \\heard === 400 ? 'ok' : 'heard ' + heard
    );
    try fixture.collect();
    try fixture.expectOk("heard === 400 ? 'ok' : 'heard ' + heard");
}
