//! Lane evt657 round 25 (GitHub #947): an event that was dispatched, and dies, ends as one that was not.
//!
//! An event that nothing was done with ended with no destruction chain, and its two blocks were the next one's (node650). One
//! that was dispatched had a target, which its chain lets go of: so every event a page or the browser sends went through its
//! chain, a click's of three interfaces. The target is let go of as a custom event's detail is now (runtime.VTable.
//! ends_plainly, dom.event_dispatch EventState.letGo), and a click's event, an application's own EventTarget and an AbortSignal
//! that nothing hangs from end so too.
//!
//! The first test counts the plain ends, and what a page asks the heap for where the dead leave their storage to the next
//! (runtime.DeadObjects). The second drops elements that only an event has as its target; the third looks at the events that
//! were written into dead ones.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const engine = @import("engine");

/// Objects a round makes and drops.
const round_size = 5000;

/// How many objects of the agent's ended with no destruction chain so far.
fn plainEnds() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "plain_object_ends")) return @intCast(counter.value);
    return error.CounterMissing;
}

/// The heap's pairs a script asked for.
fn askedOf(page: h.Page, source: []const u8) !usize {
    const scope = page.browser.scope;
    const before = scope.slab.stats().total_allocated;
    try page.run(source);
    return scope.slab.stats().total_allocated - before;
}

/// `again`: the dead ones' storage is the next ones'.
const Made = struct { what: []const u8, make: []const u8, again: bool = true };

const made = [_]Made{
    .{ .what = "an event at an element that does not hear it", .make = "quiet.dispatchEvent(new Event('x'));" },
    .{ .what = "an event at an element that hears it", .make = "loud.dispatchEvent(new Event('x', { bubbles: true }));" },
    .{ .what = "an event at an application's own target", .make = "target.dispatchEvent(new Event('x'));" },
    .{ .what = "an event at the window", .make = "window.dispatchEvent(new Event('x'));" },
    .{ .what = "a custom event with a detail", .make = "loud.dispatchEvent(new CustomEvent('x', { detail: { i } }));" },
    .{ .what = "a mouse event of the page's", .make = "loud.dispatchEvent(new MouseEvent('x'));", .again = false },
    .{ .what = "a click that is heard", .make = "button.click();", .again = false },
    .{ .what = "an EventTarget", .make = "new EventTarget();", .again = false },
    .{ .what = "a signal that is aborted", .make = "AbortSignal.abort(i);", .again = false },
};

const page_start =
    \\globalThis.heard = 0;
    \\globalThis.quiet = document.body.appendChild(document.createElement('i'));
    \\globalThis.loud = document.body.appendChild(document.createElement('b')); loud.addEventListener('x', () => { heard++; });
    \\globalThis.target = new EventTarget(); target.addEventListener('x', () => { heard++; });
    \\globalThis.button = document.body.appendChild(document.createElement('button')); button.type = 'button'; button.onclick = () => { heard++; };
;

fn endAtOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    var failed = false;
    for (made) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})();", .{ round_size, case.make });
        defer testing.allocator.free(source);
        // The first rounds make what the counts begin with.
        for (0..2) |_| {
            try page.run(source);
            try page.run("TestUtils.gc();");
        }
        var asked: usize = 0;
        const before = try plainEnds();
        for (0..3) |_| {
            asked = @max(asked, try askedOf(page, source));
            try page.run("TestUtils.gc();");
        }
        const ended = try plainEnds() - before;
        if (ended < 3 * round_size * 9 / 10) {
            std.debug.print("{s}: {d} of {d} ended plainly\n", .{ case.what, ended, 3 * round_size });
            failed = true;
        }
        // The newest of the dead are not issued again.
        if (case.again and asked > round_size * 3 / 10) {
            std.debug.print("{s}: {d} of {d} asked of the heap\n", .{ case.what, asked, round_size });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r25: the events that a page makes and sends end with no destruction chain" {
    try h.onFreshThread(endAtOnce);
}

/// Only the event has the element: the one goes with the other.
fn targetsGo() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const round = "(function () { for (let i = 0; i < 1000; i++) { const p = document.createElement('p'); p.append(document.createElement('i'), 'text'); p.lastChild.data; p.firstChild.dispatchEvent(new Event('x', { bubbles: true })); } })();";
    for (0..2) |_| {
        try page.run(round);
        try page.run("TestUtils.gc(); TestUtils.gc();");
        _ = try page.browser.runEventLoopBlocking(20);
    }
    const live = h.dom.instance_bridge.entryCount(page.browser.scope);
    const held = page.browser.scope.dom_memory.held();
    for (0..3) |_| {
        try page.run(round);
        try page.run("TestUtils.gc(); TestUtils.gc();");
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
        try testing.expectEqual(live, h.dom.instance_bridge.entryCount(page.browser.scope));
        try testing.expectEqual(held, page.browser.scope.dom_memory.held());
    }
    // And one that script has keeps its target, whatever else goes.
    try page.run(
        \\globalThis.kept = [];
        \\(function () { for (let i = 0; i < 300; i++) { const p = document.createElement('p'), e = new Event('x'); p.id = 'p' + i; p.dispatchEvent(e); if (i % 3 === 0) kept.push(e); } })();
        \\TestUtils.gc(); TestUtils.gc();
        \\(function () { for (let i = 0; i < 300; i++) document.createElement('p').dispatchEvent(new Event('y')); })();
        \\if (!kept.every((e, i) => e.type === 'x' && e.target.id === 'p' + 3 * i && e.eventPhase === 0)) throw new Error('a target went');
    );
}

test "evt657 r25: an element that only an event has as its target goes with the event" {
    try h.onFreshThread(targetsGo);
}

/// What an event is when it was written into a dead one, whatever that was.
fn newOnes() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\globalThis.wear = (function () {
        \\  for (let i = 0; i < 4000; i++) {
        \\    const e = i % 2 ? new MouseEvent('worn', { bubbles: true, cancelable: true, composed: true, clientX: 5, button: 2, shiftKey: true, detail: 7 }) : new Event('worn', { bubbles: true, cancelable: true });
        \\    e.expando = i; loud.addEventListener('worn', (heard) => { heard.preventDefault(); heard.stopImmediatePropagation(); }, { once: true });
        \\    loud.dispatchEvent(e);
        \\  }
        \\});
        \\wear(); TestUtils.gc(); wear(); TestUtils.gc();
        \\const wrong = [];
        \\(function () {
        \\  for (let i = 0; i < 4000; i++) {
        \\    const e = new Event('new'), m = new MouseEvent('new');
        \\    if (e.type !== 'new' || e.bubbles || e.cancelable || e.composed || e.defaultPrevented || e.cancelBubble || e.isTrusted || e.eventPhase !== 0 || e.target !== null || e.currentTarget !== null || e.expando !== undefined || e.composedPath().length || !(e.timeStamp > 0)) wrong.push('Event');
        \\    if (m.clientX || m.button || m.shiftKey || m.detail || m.view !== null || m.relatedTarget !== null || m.target !== null || m.defaultPrevented || m.expando !== undefined || m.getModifierState('CapsLock')) wrong.push('MouseEvent');
        \\  }
        \\  button.onclick = (e) => { if (!e.isTrusted && !(e instanceof PointerEvent) || e.type !== 'click' || e.target !== button || e.defaultPrevented || e.detail > 1 || !e.bubbles || e.pointerType !== '') wrong.push('click'); };
        \\  for (let i = 0; i < 4000; i++) button.click();
        \\})();
        \\if (wrong.length) throw new Error(wrong.length + ' ' + wrong[0]);
    );
}

test "evt657 r25: an event made in a dead one's storage is a new event, a mouse event and a click with it" {
    try h.onFreshThread(newOnes);
}
