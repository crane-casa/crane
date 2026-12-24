//! Lane evt657 round 28 (GitHub #947, #927): a static operation makes no object of its own.
//!
//! An operation's function is given the object it is called on, for its realm and its Browser if nothing else. A static one
//! has none (WebIDL 3.7.6), and each call made an object to give it, a slot and a block of the heap's, and freed it after:
//! `AbortSignal.timeout()`, `AbortSignal.abort()`, `URL.canParse()`, `Response.json()`. A realm keeps one for all its static
//! operations now (engines/v8 context_manager.zig staticReceiver), and a static operation runs the steps that every other
//! one does (binding_plumbing.zig).
//!
//! The first test counts what a page's static calls ask the heap for. The second calls them where a realm is not the page's:
//! a frame's, one that a call's own argument removes, and one that is gone.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;

const calls = 3000;

/// How many objects each call of a static operation makes that script gets, or keeps.
const Static = struct { call: []const u8, makes: usize };

const statics = [_]Static{
    .{ .call = "if (!URL.canParse('https://a.test/')) throw new Error();", .makes = 0 },
    .{ .call = "if (URL.canParse('a b')) throw new Error();", .makes = 0 },
    .{ .call = "AbortSignal.abort(i);", .makes = 1 },
    .{ .call = "AbortSignal.any([given]);", .makes = 1 },
    .{ .call = "DOMRect.fromRect(rect);", .makes = 1 },
    .{ .call = "try { URL.canParse(); throw 1; } catch (e) { if (!(e instanceof TypeError)) throw e; }", .makes = 0 },
};

fn makeNothing() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.given = new AbortController().signal; globalThis.rect = { x: 1, y: 2, width: 3, height: 4 };");
    var failed = false;
    for (statics) |static| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})();", .{ calls, static.call });
        defer testing.allocator.free(source);
        try page.run(source);
        const scope = page.browser.scope;
        const before = scope.slab.stats().total_allocated;
        try page.run(source);
        const asked = scope.slab.stats().total_allocated - before;
        if (asked > static.makes * calls + calls / 20) {
            std.debug.print("{s}: {d} asked of the heap for {d} calls\n", .{ static.call, asked, calls });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r28: a static operation asks the heap for nothing of its own" {
    try h.onFreshThread(makeNothing);
}

fn whereverItsRealm() !void {
    const page = try h.Page.open();
    defer page.close();
    for (0..3) |_| try page.run(
        \\(function () {
        \\  const wrong = [];
        \\  const say = (what, ok) => { if (!ok) wrong.push(what); };
        \\  const open = () => document.body.appendChild(document.createElement('iframe'));
        \\  const frame = open(), w = frame.contentWindow;
        \\  // The function's realm makes what the operation makes.
        \\  say('the frame makes its own', w.AbortSignal.abort() instanceof w.AbortSignal && !(w.AbortSignal.abort() instanceof AbortSignal));
        \\  say('whatever this is', w.AbortSignal.abort.call(null) instanceof w.AbortSignal && w.AbortSignal.abort.call(AbortSignal) instanceof w.AbortSignal);
        \\  say('its reason is of its realm', w.AbortSignal.abort().reason instanceof w.DOMException);
        \\  say('its errors are of its realm', (() => { try { w.URL.canParse(); } catch (e) { return e instanceof w.TypeError && !(e instanceof TypeError); } })());
        \\  // An argument whose conversion removes the frame: the rest of the call runs with the realm gone.
        \\  const last = open(), lw = last.contentWindow, any = lw.AbortSignal.any, signal = new AbortController().signal;
        \\  let came = null;
        \\  try { came = any.call(null, { *[Symbol.iterator]() { last.remove(); yield signal; } }); } catch (e) { came = e; }
        \\  say('a frame that goes under its own call', came !== null);
        \\  // A function of a frame that is gone.
        \\  const canParse = w.URL.canParse, abort = w.AbortSignal.abort;
        \\  frame.remove();
        \\  for (let i = 0; i < 20; i++) { try { say('a gone frame still parses', canParse('https://a.test/') === true); } catch (e) { say('or throws', e !== null); } }
        \\  try { abort(1); } catch (e) { say('an abort of a gone frame', e !== null); }
        \\  if (wrong.length) throw new Error(wrong.join('; '));
        \\})();
        \\TestUtils.gc(); TestUtils.gc();
    );
}

test "evt657 r28: a static operation runs in its function's realm, whatever becomes of that" {
    try h.onFreshThread(whereverItsRealm);
}
