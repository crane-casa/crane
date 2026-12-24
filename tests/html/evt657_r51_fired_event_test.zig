//! Lane evt657 round 51 (GitHub #927, #947): an event that the browser makes, fires and forgets is kept by the frame that fires it.
//!
//! "Fire an event" makes an event, sends it, and never looks at it again: the event has to have its wrapper for as long as the
//! dispatch hands it to one listener after another, and no longer. The engine kept it by a strong handle of its own, to the end of the
//! page's call or of the task below: 390 of the 11,200 instructions of a controller that is made, listened to and aborted. A local of
//! the frame that fires the event does the same (engine.FrameHold).
//!
//! The first test counts the handles. The others let go of all they can while they hear such an event, and collect there.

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

const Fired = struct {
    what: []const u8,
    /// What makes two hundred, and what has the browser fire an event at each.
    make: []const u8,
    fire: []const u8,
    /// The handles of each one, with the event's.
    before: usize,
    /// The browser fires them in tasks of their own.
    later: bool = false,
};

const fired = [_]Fired{
    .{ .what = "a signal's abort", .make = "all.push(...Array.from({ length: 200 }, () => { const c = new AbortController(); c.signal.addEventListener('abort', hear); return c; }));", .fire = "for (const c of all) c.abort(1);", .before = 3 },
    .{ .what = "an element's click()", .make = "all.push(...Array.from({ length: 200 }, () => { const e = document.createElement('div'); e.addEventListener('click', hear); return e; }));", .fire = "for (const e of all) e.click();", .before = 3 },
    .{ .what = "a box's change", .make = "all.push(...Array.from({ length: 200 }, () => { const e = document.body.appendChild(document.createElement('input')); e.type = 'checkbox'; e.addEventListener('change', hear); return e; }));", .fire = "for (const e of all) e.click();", .before = 3 },
    .{ .what = "a port's message", .make = "for (let i = 0; i < 200; i++) { const { port1, port2 } = new MessageChannel(); port1.onmessage = hear; all.push(port2, port1); }", .fire = "for (let i = 0; i < 400; i += 2) all[i].postMessage(1);", .before = 7, .later = true },
};

fn fire(page: h.Page, case: Fired) !void {
    try page.run(case.fire);
    const waiting: give_up.Deadline = .default();
    while (case.later) {
        const context = page.browser.current_context orelse return error.NoPage;
        const all = try context.evaluateScriptToString("String(heard === 200)", testing.allocator);
        defer testing.allocator.free(all);
        if (std.mem.eql(u8, all, "true")) return;
        if (!waiting.on("two hundred events")) return error.TestUnexpectedResult;
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

fn countHandles() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.heard = 0; globalThis.hear = () => { heard++; }; globalThis.all = [];");
    var failed = false;
    for (fired) |case| {
        const make = try std.fmt.allocPrint(testing.allocator, "all.length = 0; heard = 0; {s}", .{case.make});
        defer testing.allocator.free(make);
        // The first round makes what the counts begin with.
        try page.run(make);
        try fire(page, case);
        try page.run(make);
        const before = try handlesMade();
        try fire(page, case);
        const count = try handlesMade() - before;
        try page.run("if (heard !== 200) throw new Error('heard ' + heard);");
        if (count > (case.before - 1) * 200 + 20) {
            std.debug.print("{s}: {d} handles for 200 events\n", .{ case.what, count });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r51: the browser makes no handle of an event that it fires and forgets" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(countHandles);
}

fn oneEvent() !void {
    const page = try h.Page.open();
    defer page.close();
    // Every listener has the same event, with what the ones before wrote on it, though nobody keeps it and all of them collect.
    try page.run(
        \\globalThis.told = [];
        \\const collect = () => TestUtils.gc();
        \\const hears = (name) => function (e) { collect(); told.push(name + ':' + (e.mark ?? 'new') + ':' + (this === e.currentTarget)); e.mark = name; e = null; collect(); };
        \\(function () {
        \\  const c = new AbortController();
        \\  c.signal.addEventListener('abort', hears('first'));
        \\  c.signal.onabort = hears('second');
        \\  c.signal.addEventListener('abort', { handleEvent: hears('third') }, { once: true });
        \\  c.abort();
        \\  const f = document.createElement('form'), inner = document.createElement('form');
        \\  document.body.append(f);
        \\  f.addEventListener('reset', hears('own'));
        \\  document.addEventListener('reset', hears('document'), { once: true });
        \\  window.addEventListener('reset', hears('window'), { once: true, capture: true });
        \\  f.reset();
        \\  f.remove();
        \\  const x = new XMLHttpRequest();
        \\  x.onreadystatechange = hears('state');
        \\  x.addEventListener('readystatechange', hears('state again'));
        \\  x.open('GET', 'about:blank');
        \\})();
        \\const want = 'first:new:true second:first:true third:second:false window:new:true own:window:true document:own:true state:new:true state again:state:true';
        \\if (told.join(' ') !== want) throw new Error(told.join(' '));
    );
}

test "evt657 r51: every listener is given the one event, whoever let go of it and collected" {
    try h.onFreshThread(oneEvent);
}

fn nested() !void {
    const page = try h.Page.open();
    defer page.close();
    // Events fired while others are: each is its own, to the end of its own dispatch, whatever is thrown between and however deep.
    try page.run(
        \\globalThis.told = [];
        \\onerror = () => true;
        \\const deep = (n) => {
        \\  const c = new AbortController();
        \\  c.signal.addEventListener('abort', (e) => { e.depth = n; if (n) deep(n - 1); TestUtils.gc(); if (n % 3 === 0) throw new Error('thrown at ' + n); });
        \\  c.signal.addEventListener('abort', (e) => { told.push(e.depth === n && e.target.reason === n && e.target === c.signal); });
        \\  c.abort(n);
        \\};
        \\deep(20);
        \\if (told.length !== 21 || told.includes(false)) throw new Error(told.join());
        \\// One that a page keeps is what it was, with its target; one that it does not goes.
        \\let kept;
        \\globalThis.gone = [];
        \\(function () {
        \\  for (let i = 0; i < 8; i++) {
        \\    const c = new AbortController();
        \\    c.signal.addEventListener('abort', (e) => { if (i === 5) kept = e; else gone.push(new WeakRef(e)); });
        \\    c.abort(i);
        \\  }
        \\})();
        \\globalThis.keptEvent = () => kept.type === 'abort' && kept.isTrusted && kept.eventPhase === 0 && kept.currentTarget === null && kept.target.reason === 5;
    );
    const waiting: give_up.Deadline = .default();
    while (true) {
        try page.collect();
        const context = page.browser.current_context orelse return error.NoPage;
        const left = try context.evaluateScriptToString("String(gone.filter((one) => one.deref()).length)", testing.allocator);
        defer testing.allocator.free(left);
        if (std.mem.eql(u8, left, "0")) break;
        if (!waiting.on("seven events that nobody has")) return error.TheEventsStay;
    }
    try page.run("if (!keptEvent()) throw new Error('the kept event changed');");
}

test "evt657 r51: events fired while others are, and what is left of one after it" {
    try h.onFreshThread(nested);
}

fn fromTasks() !void {
    const page = try h.Page.open();
    defer page.close();
    // The browser's own tasks fire them too, with no script below: a signal whose time is over, a slot's change, a request's end.
    try page.run(
        \\globalThis.told = [];
        \\(function () {
        \\  const again = (name, wants) => function (e) { TestUtils.gc(); told.push(name); if (e.count) told.push('counted ' + e.count); e.count = 1; e = null; TestUtils.gc(); };
        \\  for (let i = 0; i < 3; i++) {
        \\    const s = AbortSignal.timeout(0);
        \\    s.addEventListener('abort', again('time'));
        \\    s.addEventListener('abort', again('time'));
        \\  }
        \\  const host = document.createElement('div'), root = host.attachShadow({ mode: 'open' }), slot = root.appendChild(document.createElement('slot'));
        \\  slot.addEventListener('slotchange', again('slot'));
        \\  root.addEventListener('slotchange', again('slot'));
        \\  host.append('text');
        \\  const x = new XMLHttpRequest();
        \\  x.open('GET', 'data:text/plain,text');
        \\  x.onload = again('load'); x.addEventListener('load', again('load'));
        \\  x.send();
        \\})();
    );
    const waiting: give_up.Deadline = .default();
    const context = page.browser.current_context orelse return error.NoPage;
    while (true) {
        const count = try context.evaluateScriptToString("String(told.length >= 15)", testing.allocator);
        defer testing.allocator.free(count);
        if (std.mem.eql(u8, count, "true")) break;
        if (!waiting.on("five events of tasks")) return error.TestUnexpectedResult;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.run("if (told.filter((one) => one === 'counted 1').length !== 5) throw new Error(told.join());");
}

test "evt657 r51: an event that a task fires is one event to all who hear it" {
    try h.onFreshThread(fromTasks);
}
