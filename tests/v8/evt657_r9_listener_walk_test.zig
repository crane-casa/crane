//! Lane evt657 round 9 (GitHub #657): the walk of a target's listeners
//! without the reads that repeat for each of them.
//!
//! What an event calls at a target in one pass is known when the pass begins:
//! a listener's type and capture never change, so it is the listeners of the
//! clone that match both, less those a callback removes first
//! (dom.event_listener_list `List.calls`). The pass reads the list once for
//! it, once more after a callback that another listener to call follows, and
//! not again after the last. A visit that calls nothing ends there.
//!
//! The first tests count the reads (DispatchCounts.list_reads, Debug builds).
//! The others pin what a walk that ends early could get wrong: DOM 2.9 inner
//! invoke's clone while callbacks add, remove and replace listeners, and the
//! `found` it returns, which is true for a listener of the type whatever its
//! pass and decides on the legacy event name.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const fixture = @import("evt657_page.zig");

const DispatchCounts = dom.event_listener_list.DispatchCounts;

/// `el.dispatchEvent(new Event('ping'))` on `globalThis[target]` calls
/// `calls` listeners and reads its list `reads` times.
fn expectReads(page: *fixture.Page, comptime target: []const u8, comptime calls: []const u8, reads: u64) !void {
    const before = DispatchCounts.read(page.browser, .list_reads);
    try fixture.expect(page.realm, "n = 0; " ++ target ++ ".dispatchEvent(new Event('ping')); String(n)", calls);
    if (builtin.mode != .debug) return;
    testing.expectEqual(before + reads, DispatchCounts.read(page.browser, .list_reads)) catch |err| {
        std.debug.print("target: {s}\n", .{target});
        return err;
    };
}

test "evt657 r9: a pass reads its target's listeners once, and again only after a callback another one follows" {
    var page = try fixture.Page.make();
    defer page.end();
    // A detached element's path is itself, visited in the capturing and in
    // the bubbling pass.
    try fixture.ok(page.realm,
        \\globalThis.n = 0;
        \\const listen = (...listeners) => {
        \\  const el = document.createElement('div');
        \\  for (const [type, capture] of listeners) el.addEventListener(type, () => { n++; }, capture);
        \\  return el;
        \\};
        \\globalThis.none = listen();
        \\globalThis.other = listen(['pong', false], ['pong', true]);
        \\globalThis.one = listen(['ping', false]);
        \\globalThis.captured = listen(['ping', true]);
        \\globalThis.both = listen(['ping', true], ['ping', false]);
        \\globalThis.two = listen(['ping', false], ['ping', false]);
        \\globalThis.mixed = listen(['ping', true], ['ping', false], ['ping', true], ['pong', false], ['ping', false], ['pong', true]);
        \\'ok'
    );
    // One with no listener is not visited (round 12).
    try expectReads(&page, "none", "0", 0);
    try expectReads(&page, "other", "0", 2);
    try expectReads(&page, "one", "1", 2);
    try expectReads(&page, "captured", "1", 2);
    try expectReads(&page, "both", "2", 2);
    try expectReads(&page, "two", "2", 3);
    try expectReads(&page, "mixed", "4", 4);
}

test "evt657 r9: a pass that calls none of a target's listeners sets no currentTarget and leaves the next target's alone" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const outer = document.createElement('div');
        \\const inner = outer.appendChild(document.createElement('div'));
        \\const seen = [];
        \\const at = (e) => (e.currentTarget === outer ? 'outer' : e.currentTarget === inner ? 'inner' : String(e.currentTarget)) + e.eventPhase;
        \\inner.addEventListener('pong', () => seen.push('never'));
        \\inner.addEventListener('ping', (e) => seen.push(at(e)), true);
        \\outer.addEventListener('ping', (e) => seen.push(at(e)));
        \\const event = new Event('ping', { bubbles: true });
        \\inner.dispatchEvent(event);
        \\seen.push(at(event));
        \\seen.join(' ')
    , "inner2 outer3 null0");
}

test "evt657 r9: a listener removed, added again or appended by a callback of its own walk" {
    var page = try fixture.Page.make();
    defer page.end();
    // The last listener of the clone is removed before it is reached: the
    // walk ends without it, and what is added after it - itself once more,
    // and another - is past the clone. The second dispatch's clone ends with
    // `late`, which is reached; `last` was added again behind it.
    try fixture.expect(page.realm,
        \\const el = document.createElement('div');
        \\const log = [];
        \\const last = () => log.push('last');
        \\const late = () => log.push('late');
        \\el.addEventListener('ping', () => { log.push('first'); el.removeEventListener('ping', last); });
        \\el.addEventListener('ping', () => { log.push('second'); el.addEventListener('ping', last); el.addEventListener('ping', late); });
        \\el.addEventListener('ping', last);
        \\el.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "first second | first second late");
    // Listeners before the walk's place leave, and the list shifts under it.
    try fixture.expect(page.realm,
        \\const target = document.createElement('div');
        \\const calls = [];
        \\const a = () => calls.push('a');
        \\const b = () => calls.push('b');
        \\target.addEventListener('ping', a);
        \\target.addEventListener('ping', b);
        \\target.addEventListener('ping', () => { calls.push('c'); target.removeEventListener('ping', a); target.removeEventListener('ping', b); });
        \\target.addEventListener('pong', () => calls.push('pong'));
        \\target.addEventListener('ping', () => calls.push('d'));
        \\target.dispatchEvent(new Event('ping'));
        \\calls.join(' ')
    , "a b c d");
    // Every listener leaves, the one that runs included.
    try fixture.expect(page.realm,
        \\const emptied = document.createElement('div');
        \\const ran = [];
        \\const all = [() => { ran.push('one'); for (const f of all) emptied.removeEventListener('ping', f); }, () => ran.push('two'), () => ran.push('three')];
        \\for (const f of all) emptied.addEventListener('ping', f);
        \\emptied.dispatchEvent(new Event('ping'));
        \\emptied.dispatchEvent(new Event('ping'));
        \\ran.join(' ')
    , "one");
}

test "evt657 r9: capturing listeners run first at the target, once listeners once, and nothing after stopImmediatePropagation" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const el = document.createElement('div');
        \\const log = [];
        \\el.addEventListener('ping', () => log.push('capture1'), true);
        \\el.addEventListener('ping', () => log.push('bubble'));
        \\el.addEventListener('ping', () => log.push('capture2'), { capture: true, once: true });
        \\el.addEventListener('ping', () => log.push('once'), { once: true });
        \\el.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "capture1 capture2 bubble once | capture1 bubble");
    try fixture.expect(page.realm,
        \\const stopped = document.createElement('div');
        \\const ran = [];
        \\stopped.addEventListener('ping', () => ran.push('before'));
        \\stopped.addEventListener('ping', (e) => { ran.push('stops'); e.stopImmediatePropagation(); });
        \\stopped.addEventListener('ping', () => ran.push('never'));
        \\stopped.dispatchEvent(new Event('ping'));
        \\ran.join(' ')
    , "before stops");
    // Each listener's own passive flag, set for its call and unset after it.
    try fixture.expect(page.realm,
        \\const quiet = document.createElement('div');
        \\const prevented = [];
        \\const prevent = (e) => { e.preventDefault(); prevented.push(e.defaultPrevented); };
        \\quiet.addEventListener('ping', prevent, { passive: true });
        \\quiet.addEventListener('ping', (e) => prevent(e));
        \\prevented.push(quiet.dispatchEvent(new Event('ping', { cancelable: true })));
        \\prevented.join(' ')
    , "false true false");
}

test "evt657 r9: an event handler keeps its place in the walk when it is replaced, and leaves it when it is unset" {
    var page = try fixture.Page.make();
    defer page.end();
    // The handler is the clone's last listener, so the walk's bound: a new
    // value runs in its place, and one unset before it is reached does not.
    try fixture.expect(page.realm,
        \\const el = document.createElement('div');
        \\const log = [];
        \\el.addEventListener('click', () => { log.push('listener'); el.onclick = el.next; });
        \\el.onclick = () => log.push('old');
        \\el.next = () => log.push('new');
        \\el.dispatchEvent(new Event('click'));
        \\el.next = null;
        \\el.dispatchEvent(new Event('click'));
        \\log.join(' ')
    , "listener new listener");
}

test "evt657 r9: a listener of the type that this pass does not call keeps the legacy event name's listeners out" {
    var page = try fixture.Page.make();
    defer page.end();
    // DOM "invoke" step 11 runs only when inner invoke found no listener of
    // the event's type, and its `found` asks before it looks at the pass
    // (steps 2.1 to 2.4). `both` has a bubbling listener of the type, so its
    // capturing pass, which calls nothing, must not call the capturing
    // listener of the legacy name.
    try fixture.ok(page.realm,
        \\globalThis.log = [];
        \\globalThis.both = document.createElement('div');
        \\both.addEventListener('animationend', (e) => log.push('standard:' + e.type));
        \\both.addEventListener('webkitAnimationEnd', (e) => log.push('legacy:' + e.type), true);
        \\globalThis.legacy = document.createElement('div');
        \\legacy.addEventListener('click', () => log.push('never'));
        \\legacy.addEventListener('webkitAnimationEnd', (e) => log.push('capture:' + e.type + ':' + (e.currentTarget === legacy)), true);
        \\legacy.addEventListener('webkitAnimationEnd', (e) => log.push('bubble:' + e.type));
        \\globalThis.first = new Event('animationend');
        \\globalThis.second = new Event('animationend');
        \\'ok'
    );
    try testing.expect(try fixture.fireFromNative(page.realm, "both", "first"));
    try testing.expect(try fixture.fireFromNative(page.realm, "legacy", "second"));
    try fixture.expect(page.realm, "[log.join(' '), second.type].join(' | ')", "standard:animationend capture:webkitAnimationEnd:true bubble:webkitAnimationEnd | animationend");
}
