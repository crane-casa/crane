//! Lane evt657 round 49 (GitHub #927): a signal that a page aborts is not held again for its listeners.
//!
//! What the browser hands to a listener has to stay to the end of the dispatch, whatever the listener lets go of: the engine made a
//! strong handle of the event for it, and one of the target. A page's script that calls `controller.abort()` has the controller in its
//! frame until the call returns, and the controller's wrapper names the signal's; a signal whose time is over is held by the task that
//! says so. The one who fires the event says that now (dom.fire_event `TargetKept`).
//!
//! The first test counts the handles of a heard abort. The second lets go of all it can while it hears one, and collects there.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");
const builtin = @import("builtin");
const give_up = @import("give_up");

fn handlesMade() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "globals_created")) return @intCast(counter.value);
    return error.CounterMissing;
}

fn countHandles() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = 0;
        \\globalThis.make = () => { globalThis.controllers = Array.from({ length: 200 }, () => { const c = new AbortController(); c.signal.addEventListener('abort', () => { heard++; }); return c; }); };
        \\globalThis.abortAll = () => { for (const c of controllers) c.abort(1); };
        \\make(); abortAll(); make();
    );
    const nothing = try handlesMade();
    try page.run("void 0;");
    const before = try handlesMade();
    try page.run("abortAll();");
    const made = (try handlesMade() - before) - (before - nothing);
    try page.run("if (heard !== 400) throw new Error('heard ' + heard);");
    errdefer std.debug.print("{d} handles for 200 aborts\n", .{made});
    // The event's own, and the one that keeps it for the listeners.
    try testing.expect(made <= 2 * 200 + 20);
}

test "evt657 r49: an abort of a page's that is heard makes no handle of the signal" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(countHandles);
}

fn collectInside() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.told = [];
        \\globalThis.wants = 0;
        \\(function () {
        \\  for (let i = 0; i < 12; i++) {
        \\    let c = new AbortController();
        \\    const reason = { i }, kept = i % 3 === 0 ? c.signal : null;
        \\    c.signal.addEventListener('abort', function (e) { c = null; TestUtils.gc(); if (this === e.target && this.aborted && this.reason === reason) told.push('first'); }, { once: i % 2 === 0 });
        \\    c.signal.addEventListener('abort', function (e) { TestUtils.gc(); if (this === e.currentTarget && e.eventPhase === 2 && this.reason === reason && (!kept || kept === this)) told.push('second'); });
        \\    c.signal.onabort = { handleEvent() {} };
        \\    c.signal.onabort = function (e) { TestUtils.gc(); if (this === e.target && e.isTrusted) told.push('handler'); };
        \\    if (i % 4 === 3) { const other = AbortSignal.any([c.signal]); other.addEventListener('abort', function (e) { TestUtils.gc(); if (this === e.target && this.reason === reason) told.push('follower'); }); wants++; }
        \\    wants += 3;
        \\    c.abort(reason);
        \\  }
        \\})();
        \\if (told.length !== wants) throw new Error(told.length + ' of ' + wants + ': ' + told.join());
        \\// A signal whose time is over, which nobody has but its timer.
        \\told.length = 0;
        \\for (let i = 0; i < 5; i++) {
        \\  AbortSignal.timeout(0).addEventListener('abort', function (e) { TestUtils.gc(); if (this === e.target && this.reason.name === 'TimeoutError') told.push('time'); });
        \\}
    );
    const waiting: give_up.Deadline = .default();
    while (try toldBy(page) < 5) {
        if (!waiting.on("five signals whose time is over")) return error.TestUnexpectedResult;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.run("TestUtils.gc(); if (told.length !== 5) throw new Error(told.join());");
}

fn toldBy(page: h.Page) !usize {
    const context = page.browser.current_context orelse return error.NoPage;
    const count = try context.evaluateScriptToString("String(told.length)", testing.allocator);
    defer testing.allocator.free(count);
    return std.fmt.parseInt(usize, count, 10);
}

test "evt657 r49: a listener that lets go of the controller and collects is still called with its signal, and so is the next one" {
    try h.onFreshThread(collectInside);
}
