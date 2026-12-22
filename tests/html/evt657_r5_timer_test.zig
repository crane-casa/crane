//! setTimeout() and setInterval() on a real page (lane evt657 round 5, GitHub
//! #657, #665): what a timer's handler is called with and what the timers it
//! sets inherit, whichever way the engine makes the call.
//!
//! - The nesting level (HTML timer initialization steps 3 and 5): a timer set
//!   by a handler nests one deeper and is clamped to 4 ms past the fifth
//!   level; one set by a microtask - the handler's own, a promise job's, an
//!   async function's rest - does not, because the task's callback is over
//!   by then - in a page and in a worker (GitHub #778). Told apart by order,
//!   not by time: a page's timeout of 0 is queued at the call, ahead of a
//!   message posted after it, and a clamped one waits.
//! - The callback this value (the WindowProxy of the timer's window), the
//!   arguments, the realm an exception is reported for and its place.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Browser = browser_mod.Browser;

const page_url = "http://evt657-r5-timers.test/page.html";

fn open(body: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    const source = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><body><script>globalThis.log = [];</script>", body });
    defer testing.allocator.free(source);
    try page.loadHTML(source, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    return browser;
}

fn expectString(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const got = try page.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// The engine's Debug counter `name`, read in the page's realm.
fn counter(browser: *Browser, comptime name: []const u8) !i64 {
    const Read = struct {
        value: ?i64 = null,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(browser.getRealm() orelse return error.NoPage, Read.steps, &read);
    return read.value orelse error.NoSuchCounter;
}

/// `deep(f)`: runs `f` from a timer's handler at nesting level 8. `order(name,
/// arm)`: calls `arm(g)`, which sets a timer of 0 ms for `g` some way, then
/// posts a message, and logs which of the two comes first.
const helpers =
    \\<script>
    \\function deep(f, level = 8) { setTimeout(level > 1 ? () => deep(f, level - 1) : f, 0); }
    \\function order(name) {
    \\  let first = null;
    \\  const channel = new MessageChannel();
    \\  const saw = (what) => { if (first === null) { first = what; log.push(name + ': ' + what); } };
    \\  channel.port1.onmessage = () => { saw('clamped'); channel.port1.close(); };
    \\  return { timer: () => saw('not clamped'), post: () => channel.port2.postMessage(0) };
    \\}
    \\</script>
;

test "evt657 r5: a timer set by a timer's handler nests and is clamped; one set by a microtask is not" {
    const browser = try open(helpers ++
        \\<script>
        \\deep(() => { const o = order('handler'); setTimeout(o.timer, 0); o.post(); });
        \\deep(() => queueMicrotask(() => { const o = order('microtask'); setTimeout(o.timer, 0); o.post(); }));
        \\deep(() => { Promise.resolve().then(() => { const o = order('promise job'); setTimeout(o.timer, 0); o.post(); }); });
        \\deep(async () => { await null; const o = order('async rest'); setTimeout(o.timer, 0); o.post(); });
        \\deep(() => { const p = document.createElement('p'); new MutationObserver(() => { const o = order('observer'); setTimeout(o.timer, 0); o.post(); }).observe(p, { attributes: true }); p.id = 'a'; });
        \\deep(() => { const o = order('listener in handler'); addEventListener('x', () => { setTimeout(o.timer, 0); o.post(); }, { once: true }); dispatchEvent(new Event('x')); });
        \\deep(((o) => { setTimeout(o.timer, 0); o.post(); }).bind(null, order('bound handler')));
        \\// After the microtasks: the next task is no timer's.
        \\deep(() => { const c = new MessageChannel(); c.port1.onmessage = () => { c.port1.close(); const o = order('next task'); setTimeout(o.timer, 0); o.post(); }; c.port2.postMessage(0); });
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.sort().join('; ')", "async rest: not clamped; bound handler: clamped; handler: clamped; listener in handler: clamped; " ++
        "microtask: not clamped; next task: not clamped; observer: not clamped; promise job: not clamped");
}

test "evt657 r5: the nesting level is the agent's: a frame of another agent queue follows the same rule" {
    // sandbox without allow-same-origin: an opaque origin, a window agent -
    // and a microtask queue - of its own.
    const browser = try open(
        \\<script>addEventListener('message', (e) => log.push(e.data));</script>
        \\<iframe sandbox="allow-scripts" srcdoc="<script>
        \\  function deep(f, level = 8) { setTimeout(level > 1 ? () => deep(f, level - 1) : f, 0); }
        \\  function order(name) {
        \\    let first = null;
        \\    const channel = new MessageChannel();
        \\    const saw = (what) => { if (first === null) { first = what; parent.postMessage(name + ': ' + what, '*'); } };
        \\    channel.port1.onmessage = () => { saw('clamped'); channel.port1.close(); };
        \\    return { timer: () => saw('not clamped'), post: () => channel.port2.postMessage(0) };
        \\  }
        \\  deep(() => { const o = order('handler'); setTimeout(o.timer, 0); o.post(); });
        \\  deep(() => queueMicrotask(() => { const o = order('microtask'); setTimeout(o.timer, 0); o.post(); }));
        \\  deep(() => { Promise.resolve().then(() => { const o = order('promise job'); setTimeout(o.timer, 0); o.post(); }); });
        \\</script>"></iframe>
    );
    defer browser.deinit();
    try loop_settle.settle(browser);
    try expectString(browser, "log.sort().join('; ')", "handler: clamped; microtask: not clamped; promise job: not clamped");
}

test "evt657 r5: a worker's timers follow the same rule: one that a microtask sets does not nest (#778)" {
    // A worker's timers of 0 ms are armed, not queued at the call, so the
    // two are told apart by a timer of 3 ms set just before one of 0 ms:
    // clamped, both are 4 ms and the first set fires first, always; not
    // clamped, the 0 ms one fires first unless the thread stood still for 3
    // ms between the two calls, so one try in fifty is asked for.
    const browser = try open(
        \\<script>
        \\const source = `
        \\  const deep = (f, level = 8) => setTimeout(level > 1 ? () => deep(f, level - 1) : f, 0);
        \\  const pair = (done) => { let first = null; const saw = (what) => { if (first === null) first = what; else done(first); }; setTimeout(() => saw('clamped'), 3); setTimeout(() => saw('not clamped'), 0); };
        \\  const cases = {
        \\    'handler': (done) => deep(() => pair(done)),
        \\    'microtask': (done) => deep(() => queueMicrotask(() => pair(done))),
        \\    'promise job': (done) => deep(() => { Promise.resolve().then(() => pair(done)); }),
        \\    'async rest': (done) => deep(async () => { await null; pair(done); }),
        \\    'interval': (done) => { let n = 0; const id = setInterval(() => { if (++n === 8) { clearInterval(id); queueMicrotask(() => pair(done)); } }, 0); },
        \\  };
        \\  (async () => {
        \\    for (const [name, run] of Object.entries(cases)) {
        \\      let seen = '';
        \\      for (let i = 0; i < (name === 'handler' ? 3 : 50) && seen !== 'not clamped'; i++) seen = await new Promise(run);
        \\      postMessage(name + ': ' + seen);
        \\    }
        \\  })();
        \\`;
        \\const worker = new Worker(URL.createObjectURL(new Blob([source])));
        \\worker.onmessage = (e) => log.push(e.data);
        \\worker.onerror = (e) => log.push('error ' + e.message);
        \\</script>
    );
    defer browser.deinit();
    for (0..3000) |_| {
        const page = browser.current_context orelse return error.NoPage;
        const count = try page.evaluateScriptToString("String(log.length)", testing.allocator);
        defer testing.allocator.free(count);
        if (std.mem.eql(u8, count, "5")) break;
        _ = try browser.runEventLoopBlocking(10);
    }
    try expectString(browser, "log.join('; ')", "handler: clamped; microtask: not clamped; promise job: not clamped; async rest: not clamped; interval: not clamped");
}

test "evt657 r5: an error handler's timer is the timer task's own and nests, a microtask between them or not" {
    const browser = try open(helpers ++
        \\<script>
        \\let next = null;
        \\onerror = () => { const f = next; next = null; f(); return true; };
        \\const arm = (name) => () => { const o = order(name); setTimeout(o.timer, 0); o.post(); };
        \\deep(() => { next = arm('error event'); throw 1; });
        \\deep(() => { next = arm('error event after a microtask'); queueMicrotask(() => {}); throw 1; });
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.sort().join('; ')", "error event after a microtask: clamped; error event: clamped");
}

test "evt657 r5: a timer queues no microtask of the engine's own" {
    const browser = try open("");
    defer browser.deinit();
    const before = try counter(browser, "native_microtasks");
    try expectString(browser, "globalThis.runs = 0; for (let i = 0; i < 100; i++) setTimeout(() => { runs++; }, 0); 'set'", "set");
    try loop_settle.settle(browser);
    try expectString(browser, "String(runs)", "100");
    // A few of the loop's own at most: one a timer was 100.
    const queued = try counter(browser, "native_microtasks") - before;
    try testing.expect(queued < 20);
}

test "evt657 r5: a plain handler of its timer's own window is called by the one call, and no other" {
    const browser = try open("<iframe id=f srcdoc='<script>function g() { parent.runs++; }</script>'></iframe>");
    defer browser.deinit();
    const Case = struct { set: []const u8, one_call: bool };
    // A handler the one call may not make (another realm's, a bound function
    // or a proxy, whose realm the call cannot confirm) takes the generic path,
    // which counts nothing; so does an argument it would have to make.
    for ([_]Case{
        .{ .set = "setTimeout(() => { runs++; }, 0)", .one_call = true },
        .{ .set = "setTimeout((a, b) => { runs++; }, 0, {}, document)", .one_call = true },
        .{ .set = "setTimeout(frame.g, 0)", .one_call = false },
        .{ .set = "frame.setTimeout(() => { runs++; }, 0)", .one_call = false },
        .{ .set = "setTimeout('runs++', 0)", .one_call = false },
    }) |case| {
        errdefer std.debug.print("case: {s}\n", .{case.set});
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.runs = 0; globalThis.frame = document.getElementById('f').contentWindow; for (let i = 0; i < 100; i++) {s}; 'set'", .{case.set});
        defer testing.allocator.free(source);
        const before = try counter(browser, "callback_one_call_invokes");
        try expectString(browser, source, "set");
        try loop_settle.settle(browser);
        try expectString(browser, "String(runs)", "100");
        const calls = try counter(browser, "callback_one_call_invokes") - before;
        // The loop may make a few of its own.
        try testing.expect(if (case.one_call) calls >= 100 else calls < 20);
    }
}

test "evt657 r5: a timer's handler gets the window as this and the arguments it was set with, each time" {
    const browser = try open(
        \\<iframe id=f srcdoc="<script>function sloppy() { parent.log.push('frame sloppy ' + (this === window)); } function strict() { 'use strict'; parent.log.push('frame strict ' + (this === window)); }</script>"></iframe>
        \\<script>
        \\const object = { n: 1 }, symbol = Symbol('s'), text = 'a string';
        \\setTimeout(function (...args) { log.push('1 ' + (this === window) + ' ' + args.length); }, 0);
        \\setTimeout(function (...args) { 'use strict'; log.push('2 ' + (this === window) + ' ' + args.length); }, 0);
        \\setTimeout((a, b, c, d, e, f, g) => log.push(['3', a === object, b === symbol, c, d, e, f, g].join(' ')), 0, object, symbol, text, 1.5, true, null, undefined);
        \\setTimeout(function (a) { log.push('4 ' + (this === window) + ' ' + a); }.bind(object), 0, 'bound');
        \\setTimeout(new Proxy(function (a) { log.push('5 ' + (this === window) + ' ' + a); }, {}), 0, 'proxy');
        \\let runs = 0;
        \\const id = setInterval((a, b) => { log.push('6 ' + (a === object) + ' ' + b + ' ' + ++runs); if (runs === 3) clearInterval(id); }, 0, object, -0);
        \\// What the handler returns is not looked at.
        \\setTimeout(() => ({ get then() { log.push('read'); }, valueOf() { log.push('read'); } }), 0);
        \\setTimeout('log.push("7 " + (this === window))', 0);
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.sort().join('; ')", "1 true 0; 2 true 0; 3 true true a string 1.5 true  ; 4 false bound; 5 true proxy; 6 true 0 1; 6 true 0 2; 6 true 0 3; 7 true");
    // The timer's window and the function's are two: this is the timer's.
    try expectString(browser,
        \\log.length = 0;
        \\const f = document.getElementById('f').contentWindow;
        \\f.setTimeout(f.sloppy, 0); f.setTimeout(f.strict, 0);
        \\setTimeout(f.strict, 0);
        \\f.setTimeout(function () { log.push('page function, frame timer ' + (this === f)); }, 0);
        \\setTimeout.call(f, function () { 'use strict'; log.push('page function, frame receiver ' + (this === f)); }, 0);
        \\'set'
    , "set");
    try loop_settle.settle(browser);
    try expectString(browser, "log.join('; ')", "frame sloppy true; frame strict true; frame strict false; page function, frame timer true; page function, frame receiver true");
}

test "evt657 r5: what a timer's handler throws is reported where it was thrown, for the window of the function" {
    const browser = try open(
        \\<iframe id=f srcdoc="<script>
        \\onerror = (m, u, l, c) => { parent.log.push('frame: ' + m); return true; };
        \\function g() { throw 'of the frame'; }
        \\</script>"></iframe>
        \\<script>
        \\onerror = (m, u, l, c, e) => { log.push(['page:', m, u === location.href, l - first, c > 0, typeof e].join(' ')); return true; };
        \\const first = (() => { try { throw new Error(); } catch (e) { return +/:(\d+):\d+\)?$/m.exec(e.stack)[1]; } })();
        \\setTimeout(() => {
        \\  throw 42; }, 0);
        \\setTimeout((a) => {
        \\  throw a; }, 0, 'an argument');
        \\setTimeout(() => {
        \\  throw new TypeError('an Error'); }, 0);
        \\setTimeout(() => { queueMicrotask(() => log.push('microtask')); Promise.reject('r'); }, 0);
        \\addEventListener('unhandledrejection', (e) => { log.push('rejected ' + e.reason); e.preventDefault(); });
        \\setTimeout(() => log.push('ran'), 0);
        \\let n = 0; const id = setInterval(() => { if (++n === 2) clearInterval(id); throw 'interval ' + n; }, 0);
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.join('; ')", "page: 42 true 2 true number; page: an argument true 4 true string; page: TypeError: an Error true 6 true object; microtask; rejected r; ran; " ++
        "page: interval 1 true 10 true string; page: interval 2 true 10 true string");
    try expectString(browser, "log.length = 0; const f = document.getElementById('f').contentWindow; setTimeout(f.g, 0); f.setTimeout(f.g, 0); f.setTimeout(() => { throw 'of the page'; }, 0); 'set'", "set");
    try loop_settle.settle(browser);
    try expectString(browser, "log.map((l) => l.slice(0, 22)).join('; ')", "frame: Uncaught of the f; frame: Uncaught of the f; page: Uncaught of the pa");
}

test "evt657 r5: a handler may end its own timer, its frame or its page's realm" {
    const browser = try open(
        \\<iframe id=f srcdoc="<script>function g(a) { parent.document.getElementById('f').remove(); parent.log.push('removed ' + a.n); }</script>"></iframe>
        \\<iframe id=h srcdoc="<script>function g() { parent.log.push('never'); }</script>"></iframe>
        \\<script>
        \\const own = setTimeout(() => { clearTimeout(own); log.push('cleared itself'); }, 0);
        \\const interval = setInterval(() => { clearInterval(interval); log.push('interval cleared itself'); }, 0);
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser,
        \\const f = document.getElementById('f').contentWindow, h = document.getElementById('h');
        \\f.setTimeout(f.g, 0, { n: 7 });
        \\f.setTimeout(() => log.push('never: its window is gone'), 0);
        \\const g = h.contentWindow.g; setTimeout(g, 0); h.remove();
        \\'set'
    , "set");
    try loop_settle.settle(browser);
    try expectString(browser, "log.join('; ')", "cleared itself; interval cleared itself; removed 7");
}
