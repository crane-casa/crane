//! Lane evt657 round 48 (GitHub #927): a target that is no node, and that a page listened to, ends with no destruction chain.
//!
//! An element that a page listened to and dropped ends plainly: its listeners are let go of, and its storage is the next one's. The
//! list of any other target is in its own State, and one that had ever had a listener went through its interface's destruction chain,
//! by itself, and gave its slot and its block back to the heap: 4,200 of the 8,900 instructions of
//! `new AbortController().signal.addEventListener('abort', f)`, where the listener of an element takes 1,700. A page's own bus of
//! events, a signal for each request and `class Store extends EventTarget` are such targets.
//!
//! The first test counts the plain ends, for each way there is to have listeners. The second lets targets go that listen by each
//! other's signals, keep themselves by their listeners or were let go of by them, at random, and holds what is heard to a model.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");

const page_start =
    \\globalThis.f = () => {};
    \\globalThis.o = { handleEvent() {} };
    \\globalThis.kept = new AbortController();
    \\globalThis.types = Array.from({ length: 30 }, (_, i) => 'type-of-its-own-' + i);
    \\globalThis.Bus = class extends EventTarget { constructor() { super(); this.name = 'bus'; } };
;

const Case = struct { what: []const u8, make: []const u8, objects: usize = 1 };

const cases = [_]Case{
    .{ .what = "a target with a listener", .make = "new EventTarget().addEventListener('ping', f);" },
    .{ .what = "with an object that listens, and a type of many letters", .make = "const t = new EventTarget(); t.addEventListener('ping', o); t.addEventListener('a-type-of-many-letters', f, { once: true, capture: true });" },
    .{ .what = "with more listeners than its first block has room for", .make = "const t = new EventTarget(); for (const type of types) t.addEventListener(type, f);" },
    .{ .what = "of a class of the page's", .make = "new Bus().addEventListener('ping', f);" },
    .{ .what = "with a listener that a signal removes", .make = "new EventTarget().addEventListener('ping', f, { signal: kept.signal });" },
    .{ .what = "with a listener that keeps it", .make = "const t = new EventTarget(); t.addEventListener('ping', () => t);" },
    .{ .what = "that heard an event", .make = "const t = new EventTarget(); t.addEventListener('ping', f); t.dispatchEvent(new Event('ping'));", .objects = 2 },
    .{ .what = "whose listener was removed", .make = "const t = new EventTarget(); t.addEventListener('ping', f); t.removeEventListener('ping', f);" },
    .{ .what = "a signal that is listened to, and its controller", .make = "new AbortController().signal.addEventListener('abort', f);", .objects = 2 },
    .{ .what = "a signal with a handler, and its controller", .make = "new AbortController().signal.onabort = f;", .objects = 2 },
    .{ .what = "a signal that told its listener, its controller and the event", .make = "const c = new AbortController(); c.signal.addEventListener('abort', f); c.abort(1);", .objects = 3 },
};

const round_size = 600;

fn plainEnds() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "plain_object_ends")) return @intCast(counter.value);
    return error.CounterMissing;
}

fn endPlainly() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    var failed = false;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})(); TestUtils.gc();", .{ round_size, case.make });
        defer testing.allocator.free(source);
        try page.run(source);
        const before = try plainEnds();
        for (0..3) |_| try page.run(source);
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
        const ended = try plainEnds() - before;
        // (A few of the last are named by an old word of the stack.)
        if (ended >= 3 * round_size * case.objects * 9 / 10) continue;
        std.debug.print("{s}: {d} of {d} objects ended plainly\n", .{ case.what, ended, 3 * round_size * case.objects });
        failed = true;
    }
    // What the signal was to remove is gone, each with its target.
    try page.run("kept.abort();");
    try testing.expect(!failed);
}

test "evt657 r48: a target with listeners that is no node ends with no destruction chain" {
    try h.onFreshThread(endPlainly);
}

fn atRandom() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\globalThis.seed = 48;
        \\globalThis.next = (n) => { seed = (seed * 48271) % 2147483647; return seed % n; };
        \\globalThis.names = ['a', 'ping', 'a-type-of-many-letters'];
        \\globalThis.controllers = Array.from({ length: 5 }, () => new AbortController());
        \\/// Each: the target, its listeners as they should be, and what was heard and should have been.
        \\globalThis.targets = [];
        \\globalThis.made = 0;
        \\globalThis.fires = (one, type) => {
        \\  const heard = one.listeners.filter((l) => l.type === type);
        \\  one.wants += heard.length;
        \\  one.listeners = one.listeners.filter((l) => l.type !== type || !l.once);
        \\};
        \\globalThis.listen = (one) => {
        \\  const by = next(8), type = one.signal && next(2) ? 'abort' : names[next(3)];
        \\  const held = { one: next(2) ? one : null, hears: one.hears };
        \\  const callback = next(3) ? () => { held.hears.count++; } : { handleEvent() { held.hears.count++; } };
        \\  const l = { type, callback, once: next(4) === 0, capture: next(3) === 0, by: by < 5 ? by : -1, controller: by < 5 ? controllers[by] : null };
        \\  one.target.addEventListener(type, callback, { once: l.once, capture: l.capture, ...(l.controller ? { signal: l.controller.signal } : {}) });
        \\  one.listeners.push(l);
        \\};
        \\globalThis.steps = (count) => {
        \\  const wrong = [];
        \\  for (let i = 0; i < count && wrong.length < 3; i++) {
        \\    const what = next(16);
        \\    if (what < 5 || targets.length === 0) {
        \\      const kind = next(4), controller = kind > 1 ? new AbortController() : null;
        \\      const one = { target: kind === 0 ? new EventTarget() : kind === 1 ? new Bus() : controller.signal, controller, signal: !!controller, listeners: [], hears: { count: 0 }, wants: 0 };
        \\      for (let n = next(5); n > 0; n--) listen(one);
        \\      targets.push(one); made++;
        \\    } else if (what < 7) listen(targets[next(targets.length)]);
        \\    else if (what < 10) {
        \\      const one = targets[next(targets.length)], type = names[next(3)];
        \\      fires(one, type);
        \\      one.target.dispatchEvent(new Event(type));
        \\    } else if (what < 11) {
        \\      const one = targets[next(targets.length)];
        \\      if (one.controller && !one.target.aborted) { fires(one, 'abort'); one.controller.abort(i); }
        \\    } else if (what < 12) {
        \\      // Every listener that this signal removes goes, of each target that is left.
        \\      const k = next(5), was = controllers[k];
        \\      for (const one of targets) one.listeners = one.listeners.filter((l) => l.controller !== was);
        \\      was.abort();
        \\      controllers[k] = new AbortController();
        \\    } else if (what < 14) {
        \\      const one = targets[next(targets.length)];
        \\      if (one.listeners.length) { const [l] = one.listeners.splice(next(one.listeners.length), 1); one.target.removeEventListener(l.type, l.callback, l.capture); }
        \\    } else if (targets.length > 40) targets.splice(next(targets.length - 20), 1 + next(20));
        \\    for (const one of targets) if (one.hears.count !== one.wants) { wrong.push([i, what, one.hears.count, one.wants].join('/')); break; }
        \\  }
        \\  if (wrong.length) throw new Error('heard and wanted: ' + wrong.join('; '));
        \\};
    );
    for (0..8) |round| {
        try page.run("steps(500);");
        if (round % 2 == 0) try page.run("TestUtils.gc();");
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
    }
    // Aborted, the five have nobody of those to let go of any more.
    try page.run("targets.length = 0; TestUtils.gc(); for (const c of controllers) c.abort(); controllers = controllers.map(() => new AbortController()); steps(200);");
}

test "evt657 r48: targets that listen by each other's signals, some of them let go of, hear what is theirs" {
    try h.onFreshThread(atRandom);
}

fn letGoOf() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    // What a listener reaches goes with its target, and a target that others reach stays with its listeners.
    try page.run(
        \\globalThis.refs = []; globalThis.stay = [];
        \\(function () {
        \\  for (let i = 0; i < 200; i++) {
        \\    const t = i % 2 ? new EventTarget() : new AbortController().signal, big = { i };
        \\    t.addEventListener(i % 2 ? 'ping' : 'abort', () => { globalThis.last = big.i; return t; }, i % 3 === 0 ? { signal: kept.signal } : {});
        \\    if (i % 4 === 1) stay.push(t); else refs.push(new WeakRef(big));
        \\  }
        \\})();
    );
    for (0..3) |_| {
        try page.run("TestUtils.gc();");
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.run(
        \\const left = refs.filter((ref) => ref.deref()).length;
        \\if (left > 4) throw new Error(left + ' of what the listeners reached stay');
        \\for (let i = 0; i < stay.length; i++) { stay[i].dispatchEvent(new Event('ping')); if (last !== i * 4 + 1) throw new Error('heard ' + last + ' of ' + (i * 4 + 1)); }
        \\kept.abort(); globalThis.last = -1;
        \\stay.forEach((t, i) => { t.dispatchEvent(new Event('ping')); const wants = (i * 4 + 1) % 3 === 0 ? -1 : i * 4 + 1; if (last !== wants) throw new Error('after the abort ' + last + ' for ' + wants); globalThis.last = -1; });
    );
}

test "evt657 r48: what a listener reaches goes with its target, whose signal lets go of it" {
    try h.onFreshThread(letGoOf);
}
