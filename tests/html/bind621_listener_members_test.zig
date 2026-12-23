//! Lane bind621 (GitHub #621): a node's addEventListener and removeEventListener with a function and at most a boolean are
//! direct members (engines/v8 direct_members.zig `answerListener`): the list is changed with no DOM-algorithm bracket and
//! no handle for the call.
//!
//! The first two tests count that the path engaged and that it did not where it must not (`direct_member_calls`, a Debug
//! build's counter). The rest pin what a listener is - its type, its callback, its capture (DOM 2.7) - and the order they
//! are called in, against a list kept by script, in every build: over thousands of changes in any order, with collections
//! between them, while a dispatch walks the list, and from another realm.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const performance_monitor = @import("dom").performance_monitor;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.calls = 0;
    \\globalThis.f = () => { calls++; };
    \\globalThis.g = () => { calls++; };
    \\globalThis.o = { handleEvent() { calls++; } };
    \\el.addEventListener('ping', f);
    \\'ok'
;

/// Two calls each: 200 counts a loop.
const direct_pairs = [_][]const u8{
    "el.addEventListener('ping', f); el.addEventListener('ping', f); k++;",
    "el.addEventListener('ping', g); el.removeEventListener('ping', g); k++;",
    "el.addEventListener('ping', g, true); el.removeEventListener('ping', g, true); k++;",
    "el.addEventListener('ping', g, false); el.removeEventListener('ping', g, undefined); k++;",
    "el.addEventListener('ping', o); el.removeEventListener('ping', o); k++;",
    "el.addEventListener('a type of a page', g); el.removeEventListener('a type of a page', g); k++;",
    "text.addEventListener('ping', g); text.removeEventListener('ping', g); k++;",
    "doc.addEventListener('ping', g); doc.removeEventListener('ping', g); k++;",
    "loose.addEventListener('ping', g); loose.removeEventListener('ping', g); k++;",
    // Not there: nothing to remove.
    "el.removeEventListener('ping', g); el.removeEventListener('ping', f, true); k++;",
};

test "a node's listener added or removed with a callback and at most a boolean is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (direct_pairs) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        errdefer std.debug.print("calls: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 200), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
    try fixture.expectOk("el.dispatchEvent(new Event('ping')); calls === 1 ? 'ok' : 'calls ' + calls");
}

/// What the operations' own steps are for: a dictionary, whose getters run; a callback that is null or no object; a type with
/// a conversion to run; a target that is no node.
const generic_calls = [_][]const u8{
    "el.addEventListener('ping', g, {}); k++;",
    "el.removeEventListener('ping', g, {}); k++;",
    "el.addEventListener('ping', g, { once: true }); k++;",
    "el.addEventListener('ping', g, null); k++;",
    "el.addEventListener('ping', g, 1); k++;",
    "el.addEventListener('ping', null); k++;",
    "el.removeEventListener('ping', undefined); k++;",
    "el.addEventListener(5, g); k++;",
    "try { el.addEventListener('ping'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { el.addEventListener('ping', 5); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { el.addEventListener('ping', 'f', true); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { el.addEventListener.call({}, 'ping', f); } catch (e) { if (e instanceof TypeError) k++; }",
    "addEventListener('ping', f); k++;",
    "target.addEventListener('ping', f); k++;",
};

test "any other listener change is the operation's own" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("globalThis.target = new EventTarget(); 'ok'");
    inline for (generic_calls) |body| {
        const before = try fixture.counter("direct_member_calls");
        errdefer std.debug.print("call: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(before, try fixture.counter("direct_member_calls"));
    }
}

/// A host that asked for performance violations (CDP's Log.startViolationsReport), and what it was told.
const Host = struct {
    told: u32 = 0,

    fn report(context: *anyopaque, violation: performance_monitor.Violation, _: []const u8, _: []const u8) void {
        const host: *Host = @ptrCast(@alignCast(context));
        if (violation == .discouraged_api_use) host.told += 1;
    }
};

test "a host that asked for violations hears of a listener that can block scrolling, and any other is added as before" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    const monitor = try performance_monitor.Monitor.of(fixture.browser.scope);
    var host: Host = .{};
    try monitor.subscribe(.{ .context = &host, .tab = fixture.page, .report = Host.report }, .discouraged_api_use, -1);
    defer monitor.unsubscribeAll(&host);
    const direct = if (counts) try fixture.counter("direct_member_calls") else 0;
    try fixture.expectOk(comptime loopOf("el.addEventListener('ping', g); el.removeEventListener('ping', g); k++;"));
    if (counts) try testing.expectEqual(@as(i64, 200), try fixture.counter("direct_member_calls") - direct);
    try testing.expectEqual(@as(u32, 0), host.told);
    try fixture.expectOk("el.addEventListener('touchstart', g); el.addEventListener('wheel', g, true); el.addEventListener('touchmove', g, { passive: true }); el.addEventListener('click', g); 'ok'");
    try testing.expectEqual(@as(u32, 2), host.told);
}

/// Changes in any order, against a list of (type, callback, capture) that script keeps by DOM 2.7: what is called, and when.
const walk =
    \\globalThis.log = [];
    \\globalThis.nodes = [el, text, doc.createElement('i')];
    \\el.append(nodes[2]);
    \\globalThis.lists = nodes.map(() => []);
    \\globalThis.types = ['click', 'ping', 'touchstart', 'a type of a page', ''];
    \\globalThis.callbacks = [0, 1, 2, 3, 4].map((n) => n < 3 ? (ev) => log.push(n) : { n, handleEvent(ev) { log.push(this.n); } });
    \\globalThis.seed = 99;
    \\globalThis.random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
    \\globalThis.change = () => {
    \\  const at = random(3), type = types[random(5)], n = random(5), capture = random(2) === 0;
    \\  const list = lists[at], has = list.findIndex((l) => l.type === type && l.n === n && l.capture === capture);
    \\  if (random(2)) {
    \\    if (has < 0) list.push({ type, n, capture });
    \\    if (capture) nodes[at].addEventListener(type, callbacks[n], random(3) ? true : { capture }); else random(2) ? nodes[at].addEventListener(type, callbacks[n]) : nodes[at].addEventListener(type, callbacks[n], false);
    \\  } else {
    \\    if (has >= 0) list.splice(has, 1);
    \\    nodes[at].removeEventListener(type, callbacks[n], capture);
    \\  }
    \\};
    \\globalThis.checkCalls = () => {
    \\  for (const [at, node] of nodes.entries()) for (const type of types) {
    \\    log.length = 0;
    \\    node.dispatchEvent(new Event(type));
    \\    const own = lists[at].filter((l) => l.type === type);
    \\    const above = node !== el && el.contains(node) ? lists[0].filter((l) => l.type === type && l.capture) : [];
    \\    const wanted = [...above, ...own.filter((l) => l.capture), ...own.filter((l) => !l.capture)].map((l) => l.n).join();
    \\    if (log.join() !== wanted) return 'node ' + at + ', ' + type + ': ' + log.join() + ', not ' + wanted;
    \\  }
    \\  return 'ok';
    \\};
    \\'ok'
;

test "a node's listeners are the ones added and not removed, in the order they were added, after every change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(walk);
    for (0..40) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try fixture.expectOk("for (let i = 0; i < 25; i++) change(); checkCalls()");
        if (round % 8 == 7) {
            try fixture.collect();
            try fixture.expectOk("checkCalls()");
        }
    }
}

test "a listener lives as long as its node, and no longer than it is in the list" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.kept = doc.createElement('div');
        \\globalThis.seen = 0;
        \\globalThis.refs = [];
        \\(() => {
        \\  const stays = () => { seen++; }, goes = () => { seen += 100; };
        \\  refs.push(new WeakRef(stays), new WeakRef(goes));
        \\  kept.addEventListener('ping', stays);
        \\  kept.addEventListener('ping', goes, true);
        \\  kept.removeEventListener('ping', goes, true);
        \\})();
        \\// A cycle by way of the listener, in a scope of its own: `stays` keeps what the functions beside it name.
        \\(() => {
        \\  const loose = doc.createElement('div'), closure = () => loose;
        \\  loose.addEventListener('ping', closure);
        \\  refs.push(new WeakRef(closure), new WeakRef(loose));
        \\})();
        \\'ok'
    );
    try fixture.collect();
    try fixture.expectOk("refs.map((r) => r.deref() === undefined).join() === 'false,true,true,true' ? 'ok' : refs.map((r) => r.deref() === undefined).join()");
    try fixture.expectOk("kept.dispatchEvent(new Event('ping')); seen === 1 ? 'ok' : 'seen ' + seen");
}

test "listeners added and removed while they are called follow DOM 2.9, step 8's clone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const log = [], node = doc.createElement('div');
        \\  const later = () => log.push('later'), gone = () => log.push('gone');
        \\  const first = () => {
        \\    log.push('first');
        \\    node.addEventListener('ping', later);
        \\    node.removeEventListener('ping', gone);
        \\    node.removeEventListener('ping', first);
        \\    node.addEventListener('ping', first);
        \\  };
        \\  node.addEventListener('ping', first);
        \\  node.addEventListener('ping', gone);
        \\  node.dispatchEvent(new Event('ping'));
        \\  log.push('|');
        \\  node.dispatchEvent(new Event('ping'));
        \\  return log.join(' ') === 'first | later first' ? 'ok' : log.join(' ');
        \\})()
    );
}

test "an isolated world's listener is its own, and the page cannot remove it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_listeners__", false);
    try Fixture.expectOkIn(world,
        \\globalThis.heard = 0;
        \\globalThis.hear = () => { heard++; };
        \\for (let i = 0; i < 20; i++) document.getElementById('a').addEventListener('ping', hear);
        \\'ok'
    );
    try fixture.expectOk("calls = 0; el.removeEventListener('ping', g); el.dispatchEvent(new Event('ping')); calls === 1 ? 'ok' : 'calls ' + calls");
    try Fixture.expectOkIn(world, "document.getElementById('a').removeEventListener('ping', hear); heard === 1 ? 'ok' : 'heard ' + heard");
    try fixture.expectOk("el.dispatchEvent(new Event('ping')); calls === 2 ? 'ok' : 'calls ' + calls");
    try Fixture.expectOkIn(world, "heard === 1 ? 'ok' : 'heard ' + heard");
}
