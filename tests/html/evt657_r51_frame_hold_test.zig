//! Lane evt657 round 51 (GitHub #927, #947): the frame that fires an event keeps the event's wrapper (engine.FrameHold), and is left
//! as it was entered.
//!
//! The first test holds a Debug build to what it refuses. The others go through those who make an event, send it and forget it: a
//! port, a window, a Worker, a worker's own global, a broadcast channel and a slot. A listener keeps the event and the page reads it
//! when the dispatch is long over; nobody keeps it, and every listener collects; a listener throws, ends its own worker, or takes its
//! own window away.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");
const builtin = @import("builtin");
const give_up = @import("give_up");

/// How many of the page's agent's holds stand: none between tasks. (Counted in Debug builds.)
fn standing() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "frame_holds")) return @intCast(counter.value);
    return error.CounterMissing;
}

fn refusals() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.one = new Event('ping'); globalThis.two = new Event('ping');");
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    var events: [2]*engine.Instance = undefined;
    for ([_][]const u8{ "one", "two" }, &events) |name, *event| {
        const held = try page.browser.evaluateScript(name);
        defer held.release();
        event.* = @ptrCast(engine.convertToPlatformObject(realm, held.borrow()) orelse return error.NotAPlatformObject);
    }
    try testing.expectEqual(@as(usize, 0), try standing());
    var first: engine.FrameHold = .{};
    var second: engine.FrameHold = .{};
    try testing.expect(first.of.refused() != null);
    try testing.expect(first.enter(events[0]));
    try testing.expectEqual(null, first.of.refused());
    try testing.expect(second.enter(events[1]));
    try testing.expectEqual(@as(usize, 2), try standing());
    // The one below may not be left before the one above it, nor may a copy of either.
    try testing.expect(first.of.refused() != null);
    const moved = second;
    try testing.expect(moved.of.refused() != null);
    try testing.expectEqual(null, second.of.refused());
    second.leave();
    try testing.expect(second.of.refused() != null);
    try testing.expectEqual(null, first.of.refused());
    first.leave();
    try testing.expectEqual(@as(usize, 0), try standing());
}

test "evt657 r51: a Debug build refuses a frame's hold that is left before the one above it, that moved, or that was left" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(refusals);
}

/// Two listeners of one event, the page's and a worker's: the first marks the event, keeps it or not, and lets go of it; the second
/// has to be given the same one. Both collect. `read`: what one that was kept is when the dispatch is long over. (A slot's, whose
/// tree is a shadow tree, has no target then: DOM dispatch's "clear targets".)
const hearing =
    \\const log = globalThis.log = [], kept = globalThis.kept = new Map(), gone = globalThis.gone = [], held = globalThis.held = [];
    \\const collect = () => TestUtils.gc();
    \\const hearOn = globalThis.hearOn = (target, type, name, keep, right = () => true) => {
    \\  target.addEventListener(type, (e) => { collect(); e.mark = name; if (keep) kept.set(name, e); else gone.push(new WeakRef(e)); e = null; collect(); });
    \\  target.addEventListener(type, function (e) { collect(); log.push(name + ' ' + (this === target && e.mark === name && e.target === target && e.currentTarget === target && e.isTrusted && right(e))); });
    \\};
    \\const read = globalThis.read = (name, type, target, right = () => true) => {
    \\  const e = kept.get(name);
    \\  collect(); collect();
    \\  if (e.type !== type || e.mark !== name || !e.isTrusted || e.eventPhase !== 0 || e.currentTarget !== null || e.target !== target || !right(e)) return name + ' was read wrong';
    \\  let again = 0;
    \\  const other = new EventTarget();
    \\  other.addEventListener(type, (sent) => { again += sent === e && !sent.isTrusted && sent.target === other; });
    \\  other.dispatchEvent(e);
    \\  return name + ' read ' + (again === 1 && e.target === other);
    \\};
;

/// What sends each its event. KEEP is true or false.
const send =
    \\const inWorker = (text) => { const w = new Worker(URL.createObjectURL(new Blob([text]))); w.onerror = (e) => { log.push('a worker threw ' + e.message); }; held.push(w); return w; };
    \\const seven = (e) => e.data.n === 7;
    \\const { port1, port2 } = new MessageChannel();
    \\hearOn(port1, 'message', 'port', KEEP, seven); port1.start(); port2.postMessage({ n: 7 });
    \\hearOn(window, 'message', 'window', KEEP, (e) => e.data.n === 7 && e.source === window); postMessage({ n: 7 }, '*');
    \\const worker = inWorker('onmessage = (e) => { postMessage({ n: e.data }); };');
    \\hearOn(worker, 'message', 'worker', KEEP, seven); worker.postMessage(7);
    \\const a = new BroadcastChannel('evt657 r51'), b = new BroadcastChannel('evt657 r51');
    \\hearOn(b, 'message', 'channel', KEEP, seven); a.postMessage({ n: 7 });
    \\const host = document.createElement('div'), slot = host.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
    \\hearOn(slot, 'slotchange', 'slot', KEEP); host.append('text');
    \\held.push(port1, port2, a, b, host);
    \\const own = inWorker(HEARING + `
    \\  hearOn(self, 'message', 'global', KEEP, (e) => e.data.n === 7);
    \\  addEventListener('message', () => setTimeout(async () => {
    \\    if (KEEP) log.push(read('global', 'message', self, (e) => e.data.n === 7));
    \\    else {
    \\      // What deref() gives stays to the end of the job: each look is in a job of its own, behind a collection.
    \\      let stays = true;
    \\      for (let i = 0; i < 50 && stays; i++) { await new Promise((done) => setTimeout(done)); collect(); stays = gone.some((one) => one.deref()); }
    \\      if (stays) log.push('an event of the worker stays');
    \\    }
    \\    postMessage(log.join());
    \\  }, 0));
    \\`);
    \\own.onmessage = (e) => { log.push(...e.data.split(',')); };
    \\own.postMessage({ n: 7 });
;

/// `hearing` and `send`, for a page's script.
fn sources(comptime keep: []const u8) ![]u8 {
    const kept = try std.mem.replaceOwned(u8, testing.allocator, send, "KEEP", keep);
    defer testing.allocator.free(kept);
    return std.fmt.allocPrint(testing.allocator, "const HEARING = {f}; (0, eval)(HEARING); (function () {{ {s} }})();", .{ std.json.fmt(hearing, .{}), kept });
}

fn answerOf(page: h.Page, source: []const u8) ![]u8 {
    const context = page.browser.current_context orelse return error.NoPage;
    return context.evaluateScriptToString(source, testing.allocator);
}

fn until(page: h.Page, what: []const u8, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (true) {
        const answer = try answerOf(page, source);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, "true")) return;
        if (!waiting.on(what)) {
            const log = try answerOf(page, "log.join()");
            defer testing.allocator.free(log);
            std.debug.print("still waiting for {s}: {s}\n", .{ what, log });
            return error.TestUnexpectedResult;
        }
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

fn keptByAListener() !void {
    const page = try h.Page.open();
    defer page.close();
    const source = try sources("true");
    defer testing.allocator.free(source);
    try page.run(source);
    try until(page, "seven answers", "String(log.length >= 7)");
    try page.run(
        \\const seven = (e) => e.data.n === 7;
        \\log.push(read('port', 'message', held.find((one) => one instanceof MessagePort), seven), read('window', 'message', window, seven), read('worker', 'message', held[0], seven));
        \\log.push(read('channel', 'message', held.filter((one) => one instanceof BroadcastChannel)[1], seven), read('slot', 'slotchange', null));
        \\const want = ['channel read true', 'channel true', 'global read true', 'global true', 'port read true', 'port true', 'slot read true', 'slot true', 'window read true', 'window true', 'worker read true', 'worker true'];
        \\if (log.sort().join() !== want.join()) throw new Error(log.join());
    );
    try testing.expectEqual(@as(usize, 0), try standing());
}

test "evt657 r51: an event that a listener keeps is what it was when its dispatch is long over, whoever fired it" {
    try h.onFreshThread(keptByAListener);
}

fn collectedMeanwhile() !void {
    const page = try h.Page.open();
    defer page.close();
    const source = try sources("false");
    defer testing.allocator.free(source);
    try page.run(source);
    try until(page, "six answers", "String(log.length >= 6)");
    try page.run("const want = ['channel true', 'global true', 'port true', 'slot true', 'window true', 'worker true']; if (log.sort().join() !== want.join()) throw new Error(log.join());");
    // Nobody has them: nothing that fired one keeps it.
    try until(page, "the end of five events that nobody has", "TestUtils.gc(); String(gone.length === 5 && !gone.some((one) => one.deref()))");
    try testing.expectEqual(@as(usize, 0), try standing());
}

test "evt657 r51: a collection under a dispatch leaves the listeners one event, and none stays, whoever fired it" {
    try h.onFreshThread(collectedMeanwhile);
}

fn endings() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.log = []; globalThis.held = [];
        \\const collect = () => TestUtils.gc();
        \\const inWorker = (text) => { const w = new Worker(URL.createObjectURL(new Blob([text]))); held.push(w); return w; };
        \\onerror = (text) => { log.push('reported ' + text.replace(/.*: /, '')); return true; };
        \\const throws = (target, type, name) => {
        \\  target.addEventListener(type, () => { collect(); throw new Error(name); });
        \\  target.addEventListener(type, () => { collect(); log.push('heard ' + name); });
        \\};
        \\(function () {
        \\  // Listeners that throw, each event's others heard after them.
        \\  const { port1, port2 } = new MessageChannel();
        \\  throws(port1, 'message', 'port'); port1.start(); port2.postMessage(1);
        \\  throws(window, 'message', 'window'); postMessage(1, '*');
        \\  const worker = inWorker('postMessage(1);');
        \\  throws(worker, 'message', 'worker');
        \\  const a = new BroadcastChannel('evt657 r51 ends'), b = new BroadcastChannel('evt657 r51 ends');
        \\  throws(b, 'message', 'channel'); a.postMessage(1);
        \\  const host = document.createElement('div'), slot = host.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
        \\  throws(slot, 'slotchange', 'slot'); host.append('text');
        \\  held.push(port1, port2, a, b, host);
        \\  const global = inWorker(`addEventListener('message', () => { TestUtils.gc(); throw new Error('global'); }); addEventListener('message', () => { TestUtils.gc(); postMessage('heard global'); });`);
        \\  global.onmessage = (e) => { log.push(e.data); };
        \\  global.onerror = (e) => { log.push('reported ' + e.message.replace(/.*: /, '')); e.preventDefault(); };
        \\  global.postMessage(1);
        \\})();
    );
    try until(page, "six events, each with a listener that throws", "String(log.length >= 12)");
    try page.run("const names = ['channel', 'global', 'port', 'slot', 'window', 'worker'], want = [...names.map((name) => 'heard ' + name), ...names.map((name) => 'reported ' + name)]; if (log.sort().join() !== want.join()) throw new Error(log.join()); log.length = 0;");
    try testing.expectEqual(@as(usize, 0), try standing());

    try page.run(
        \\(function () {
        \\  // Workers that end in the middle of their own event, and one that is ended in the middle of its event here.
        \\  const closes = inWorker(`onmessage = () => { postMessage('closes'); close(); TestUtils.gc(); }; addEventListener('message', () => { TestUtils.gc(); postMessage('after its close'); });`);
        \\  closes.onmessage = (e) => { log.push(e.data); };
        \\  closes.postMessage(1);
        \\  const spins = inWorker(`onmessage = () => { postMessage('spins'); for (;;) {} };`);
        \\  spins.onmessage = (e) => { log.push(e.data); spins.terminate(); };
        \\  spins.postMessage(1);
        \\  const ended = inWorker(`postMessage('is ended'); postMessage('is not heard');`);
        \\  ended.addEventListener('message', (e) => { ended.terminate(); TestUtils.gc(); log.push(e.data); });
        \\  ended.addEventListener('message', (e) => { TestUtils.gc(); log.push(e.data + ' again'); });
        \\  // Frames that take themselves away in the middle of theirs: a window's message, a port's, a slot's change.
        \\  const frame = (name, start) => {
        \\    const f = document.body.appendChild(document.createElement('iframe')), win = f.contentWindow;
        \\    win.leaves = () => { log.push(name + ' leaves'); f.remove(); TestUtils.gc(); };
        \\    win.stays = () => { TestUtils.gc(); log.push(name + ' stays'); };
        \\    start(win, win.eval(`(target, type) => { target.addEventListener(type, () => { leaves(); }); target.addEventListener(type, () => { stays(); }); }`));
        \\  };
        \\  frame('window', (win, hear) => { hear(win, 'message'); win.postMessage(1, '*'); });
        \\  frame('port', (win, hear) => { const { port1, port2 } = new win.MessageChannel(); hear(port1, 'message'); port1.start(); port2.postMessage(1); held.push(port1, port2); });
        \\  frame('slot', (win, hear) => { const doc = win.document, host = doc.createElement('div'), slot = host.attachShadow({ mode: 'open' }).appendChild(doc.createElement('slot')); hear(slot, 'slotchange'); host.append('text'); held.push(host); });
        \\  // A window that is closed in the middle of its own.
        \\  const popup = open('about:blank');
        \\  if (popup) { popup.told = () => { log.push('popup closes'); }; popup.eval(`addEventListener('message', () => { told(); close(); TestUtils.gc(); });`); popup.postMessage(1, '*'); } else log.push('popup closes');
        \\})();
    );
    try until(page, "every ending", "String(['closes', 'spins', 'is ended', 'is ended again', 'window leaves', 'port leaves', 'slot leaves', 'popup closes'].every((one) => log.includes(one)))");
    try testing.expectEqual(@as(usize, 0), try standing());
    // Events go on as before, and the page's agent ends with no hold that stands (isolate_templates.zig `deinit`).
    try page.run("log.length = 0; const c = new AbortController(); c.signal.addEventListener('abort', (e) => { TestUtils.gc(); log.push(e.type); }); c.abort(); if (log.join() !== 'abort') throw new Error(log.join());");
    try testing.expectEqual(@as(usize, 0), try standing());
}

test "evt657 r51: a listener that throws, ends its worker or takes its window away leaves the frame's hold as it was" {
    try h.onFreshThread(endings);
}
