//! Lane evt657 round 16 (GitHub #927): aborting a signal.
//!
//! `controller.abort()` made an `abort` event whether anybody listened or not,
//! held the signal for steps that ran nothing, and kept the reason by a
//! private property of the signal's wrapper: found by its name, and the first
//! one moves the wrapper to another map. Nobody hears most aborts of a page's
//! own - a request that was answered already, a search that the next key press
//! replaced - so that event is not made now, and the reason is a value the
//! signal itself names to the collector.
//!
//! The first test counts the objects a page's abort makes. The rest hold what
//! a page reads: the reason as it was given, whatever it is and whoever else
//! let go of it, and the order in which the steps run.

const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.log = [];
    \\globalThis.told = () => log.splice(0).join(' ');
    \\globalThis.controllers = Array.from({ length: 300 }, () => new AbortController());
    \\globalThis.signals = controllers.map((c) => c.signal);
    \\'ok'
;

/// How many objects the page's Browser has made so far.
fn objectsMade(fixture: *Fixture) u64 {
    return fixture.browser.scope.slab.generationNow();
}

test "evt657 r16: an abort that nobody hears makes no event" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    const before = objectsMade(&fixture);
    try fixture.expectOk(comptime loopOf("controllers[i].abort(i); if (signals[i].aborted && signals[i].reason === i) k++;"));
    try testing.expectEqual(before, objectsMade(&fixture));
    // One listener, one event.
    try fixture.expectOk(comptime loopOf("const s = signals[100 + i]; s.onabort = (e) => { if (e.type === 'abort' && e.isTrusted && e.target === s && !e.bubbles && !e.cancelable) k++; }; controllers[100 + i].abort();"));
    try testing.expect(objectsMade(&fixture) >= before + 100);
}

/// Scripts whose answer is what a page can tell of an abort.
const stories = [_]struct { []const u8, []const u8 }{
    // The reason is the value it was, whatever it is.
    .{
        "const values = [1, 0, '', 'text', null, false, NaN, 10n, Symbol.iterator, { a: 1 }, () => {}, document.body, new Error('e')]; values.map((v) => { const c = new AbortController(); c.abort(v); const s = AbortSignal.abort(v); return [c.signal, s].every((x) => x.aborted && Object.is(x.reason, v)); }).join()",
        "true,true,true,true,true,true,true,true,true,true,true,true,true",
    },
    // Undefined is none given.
    .{
        "[undefined].concat([[]]).map((v, i) => { const c = new AbortController(); i ? c.abort() : c.abort(v); return c.signal.reason instanceof DOMException && c.signal.reason === c.signal.reason && c.signal.reason.name; }).join()",
        "AbortError,AbortError",
    },
    // The first abort's stands, and nothing is told twice.
    .{
        "const c = new AbortController(); c.signal.addEventListener('abort', () => log.push('heard')); c.abort(1); c.abort(2); [c.signal.reason, told()].join()",
        "1,heard",
    },
    // What throwIfAborted() throws is the reason itself.
    .{
        "const c = new AbortController(), o = {}; c.signal.throwIfAborted(); c.abort(o); try { c.signal.throwIfAborted(); } catch (e) { log.push(e === o); } told()",
        "true",
    },
    // A listener that comes with the abort's own steps under way hears nothing,
    // one that was there before a later one goes hears it; the signal is
    // aborted, with its reason, when the first is called.
    .{
        "const c = new AbortController(), s = c.signal; const late = () => log.push('late'); s.addEventListener('abort', () => { log.push(s.aborted, s.reason); s.addEventListener('abort', late); s.removeEventListener('abort', gone); }); const gone = () => log.push('gone'); s.addEventListener('abort', gone); s.onabort = () => log.push('on'); c.abort('r'); told()",
        "true r on",
    },
    // Dependent signals take the reason before anybody hears of it, and hear
    // of it after their source; one with no listener has it too.
    .{
        "const c = new AbortController(), a = AbortSignal.any([c.signal]), b = AbortSignal.any([a, new AbortController().signal]), quiet = AbortSignal.any([c.signal]); const o = {}; c.signal.onabort = () => log.push('source', a.aborted, b.reason === o); a.onabort = () => log.push('a'); b.onabort = () => log.push('b'); c.abort(o); told() + ' ' + (quiet.aborted && quiet.reason === o) + ' ' + (AbortSignal.any([quiet]).reason === o)",
        "source true true a b true true",
    },
    // A dependent signal with a listener whose source has none.
    .{
        "const c = new AbortController(), a = AbortSignal.any([c.signal]); a.addEventListener('abort', (e) => log.push(e.target === a, a.reason)); c.abort('far'); told()",
        "true far",
    },
    // Listeners that were given the signal go with it, though nobody hears
    // the abort itself.
    .{
        "const c = new AbortController(), t = new EventTarget(); t.addEventListener('x', () => log.push('x'), { signal: c.signal }); t.dispatchEvent(new Event('x')); c.abort(); t.dispatchEvent(new Event('x')); told()",
        "x",
    },
    // A reason that throws nothing away: a listener that aborts another.
    .{
        "const first = new AbortController(), second = new AbortController(); first.signal.onabort = () => { second.abort(first.signal.reason); log.push('first'); }; second.signal.onabort = () => log.push('second', second.signal.reason === first.signal.reason); first.abort(); told()",
        "second true first",
    },
};

test "evt657 r16: what a page can tell of an abort" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    for (stories) |case| {
        var source: [4096]u8 = undefined;
        fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const got = (0, eval)({f}), want = {f}; return String(got) === want ? 'ok' : got; }})()", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) })) catch {
            failed = true;
        };
    }
    try testing.expect(!failed);
}

test "evt657 r16: a signal keeps its reason through collections, and lets it go with itself" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    // Signals that script reads before the abort, after it, and never; and a
    // reason that reaches its own signal, which nothing keeps.
    try fixture.expectOk(
        \\globalThis.seen = new AbortController(); seen.signal; seen.abort({ mine: 'seen' });
        \\globalThis.unseen = new AbortController(); unseen.abort({ mine: 'unseen' });
        \\globalThis.made = AbortSignal.abort({ mine: 'made' });
        \\globalThis.source = new AbortController(); globalThis.dependent = AbortSignal.any([source.signal]); source.abort({ mine: 'dependent' }); source = null;
        \\globalThis.loops = Array.from({ length: 20 }, (_, i) => { const c = new AbortController(), reason = { c }; if (i & 1) reason.signal = c.signal; c.abort(reason); return new WeakRef(reason); });
        \\'ok'
    );
    try fixture.collect();
    try fixture.expectOk("[seen.signal, unseen.signal, made, dependent].map((s) => s.reason?.mine).join() === 'seen,unseen,made,dependent' ? 'ok' : 'a reason went'");
    try fixture.collect();
    try fixture.expectOk("const left = loops.filter((ref) => ref.deref()).length; left === 0 ? 'ok' : left + ' reasons stay'");
}
