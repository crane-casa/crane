//! Lane evt657 round 15 (GitHub #873): an event that nobody hears, and a
//! listener added with an options object.
//!
//! dispatchEvent() ran in the bracket of an algorithm, with a pseudo task to
//! end and three questions of the event's holds, when the target had no
//! listener and nothing of the page could run: 580 instructions, 335 in
//! Chrome. And `{ once: true }`, or any other options object, sent
//! addEventListener() to the generic callback, which reads a dictionary member
//! by member with getters in mind: 3,900 of the 6,200 instructions of such a
//! listener added and removed.
//!
//! The first test of each pair counts the calls; the other holds what a page
//! can tell of them to what the general way does.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.log = [];
    \\globalThis.told = () => log.splice(0).join(' ');
    \\class Store extends EventTarget {}
    \\globalThis.targets = { plain: new EventTarget(), store: new Store(), signal: new AbortController().signal, port: new MessageChannel().port1 };
    \\globalThis.ev = new Event('ping', { cancelable: true });
    \\globalThis.f = (e) => log.push(e.type);
    \\'ok'
;

test "evt657 r15: an event that nobody hears at a target of an application's own takes no bracket" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    inline for (.{ "plain", "store", "signal", "port" }) |name| {
        errdefer std.debug.print("target: {s}\n", .{name});
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (targets." ++ name ++ ".dispatchEvent(ev) && ev.target === targets." ++ name ++ " && ev.eventPhase === 0) k++;"));
        try testing.expectEqual(before, try fixture.bindingEntries());
        // A listener for another type is one to ask.
        try fixture.expectOk("targets." ++ name ++ ".addEventListener('other', f); 'ok'");
        const heard = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (targets." ++ name ++ ".dispatchEvent(ev)) k++;"));
        try testing.expect(try fixture.bindingEntries() >= heard + 100);
    }
}

/// Statements that add listeners with an options object, and the direct calls
/// of one run of each.
const added = [_]struct { []const u8, i64 }{
    .{ "el.addEventListener('ping', f, { once: true }); el.removeEventListener('ping', f); k++;", 2 },
    .{ "el.addEventListener('ping', f, { capture: true }); el.removeEventListener('ping', f, { capture: true }); k++;", 2 },
    .{ "el.addEventListener('ping', f, { passive: true, capture: false }); el.removeEventListener('ping', f, {}); k++;", 2 },
    .{ "el.addEventListener('ping', f, null); el.removeEventListener('ping', f, null); k++;", 2 },
    .{ "el.addEventListener('ping', f, { signal: targets.signal }); el.removeEventListener('ping', f); k++;", 2 },
};

test "evt657 r15: a listener added with a plain options object is one direct call" {
    return areDirect(&added);
}

/// Targets that are no node, by their wrappers and by the global object.
const elsewhere = [_]struct { []const u8, i64 }{
    .{ "targets.plain.addEventListener('ping', f); targets.plain.removeEventListener('ping', f); k++;", 2 },
    .{ "targets.store.addEventListener('a type of a page', f, true); targets.store.removeEventListener('a type of a page', f, true); k++;", 2 },
    .{ "targets.signal.addEventListener('abort', f, { once: true }); targets.signal.removeEventListener('abort', f); k++;", 2 },
    .{ "targets.store.addEventListener('ping', f, { signal: targets.signal }); targets.store.removeEventListener('ping', f); k++;", 2 },
    .{ "window.addEventListener('ping', f); window.removeEventListener('ping', f); k++;", 2 },
    .{ "addEventListener('ping', f, { passive: true }); removeEventListener('ping', f, {}); k++;", 2 },
};

test "evt657 r15: a listener of a target that is no node is one direct call" {
    return areDirect(&elsewhere);
}

fn areDirect(comptime cases: []const struct { []const u8, i64 }) !void {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (cases) |case| {
        // The first options object of a shape is read the general way, which learns where its members are.
        try fixture.expectOk(comptime loopOf(case[0]));
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(case[0]));
        const made = try fixture.counter("direct_member_calls") - before;
        if (made != case[1] * 100) {
            std.debug.print("{d} direct calls, not {d}: {s}\n", .{ made, case[1] * 100, case[0] });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

/// Scripts whose answer is what a page can tell; each runs with the direct
/// members and without them.
const stories = [_]struct { []const u8, []const u8 }{
    // An event's flags after a dispatch that nobody heard.
    .{
        "const e = new Event('x', { cancelable: true }), t = new EventTarget(); const before = [e.target, e.eventPhase]; const answer = t.dispatchEvent(e); [before.join(), answer, e.target === t, e.currentTarget, e.srcElement === t, e.eventPhase, e.composedPath().length, e.isTrusted, e.defaultPrevented].join()",
        ",0,true,true,,true,0,0,false,false",
    },
    // One that was canceled before says so again, and one that was stopped is
    // heard the next time.
    .{
        "const e = new Event('x', { cancelable: true }), t = new EventTarget(); e.preventDefault(); const first = t.dispatchEvent(e); e.stopImmediatePropagation(); const second = t.dispatchEvent(e); t.addEventListener('x', f); t.dispatchEvent(e); [first, second, told()].join()",
        "false,false,x",
    },
    // It leaves one target for another.
    .{
        "const e = new Event('x'), a = new EventTarget(), b = new EventTarget(); a.dispatchEvent(e); const first = e.target === a; b.dispatchEvent(e); const second = e.target === b; document.body.dispatchEvent(e); const third = e.target === document.body; a.dispatchEvent(e); [first, second, third, e.target === a].join()",
        "true,true,true,true",
    },
    // One that is being dispatched cannot be, nor one that was never made whole.
    .{
        "const e = new Event('x'), t = new EventTarget(), quiet = new EventTarget(); const names = []; const say = (call) => { try { call(); names.push('fine'); } catch (error) { names.push(error.name); } }; t.addEventListener('x', () => { say(() => quiet.dispatchEvent(e)); names.push(e.target === t); }); t.dispatchEvent(e); say(() => quiet.dispatchEvent(e)); say(() => quiet.dispatchEvent(document.createEvent('Event'))); say(() => quiet.dispatchEvent({})); say(() => quiet.dispatchEvent()); names.join()",
        "InvalidStateError,true,fine,InvalidStateError,TypeError,TypeError",
    },
    // An event with a related target, and a target with a parent of its own.
    .{
        "const related = document.body, e = new FocusEvent('x', { relatedTarget: related }), t = new EventTarget(); t.dispatchEvent(e); [e.relatedTarget === related, e.target === t].join()",
        "true,true",
    },
    // What the options say.
    .{
        "const t = document.createElement('p'); t.addEventListener('x', f, { once: true }); t.dispatchEvent(new Event('x')); t.dispatchEvent(new Event('x')); told()",
        "x",
    },
    .{
        "const t = document.createElement('p'), g = () => log.push('g'); t.addEventListener('x', f, { capture: true }); t.addEventListener('x', f); t.addEventListener('x', g, { capture: true }); t.removeEventListener('x', f, { capture: true }); t.dispatchEvent(new Event('x')); t.removeEventListener('x', g); t.removeEventListener('x', f, { capture: false }); t.dispatchEvent(new Event('x')); told()",
        "g x g",
    },
    .{
        "const t = document.createElement('p'); t.addEventListener('x', (e) => { e.preventDefault(); log.push(e.defaultPrevented); }, { passive: true }); t.addEventListener('x', (e) => { e.preventDefault(); log.push(e.defaultPrevented); }, { passive: false }); t.dispatchEvent(new Event('x', { cancelable: true })); told()",
        "false true",
    },
    .{
        "const t = document.createElement('p'), c = new AbortController(), gone = AbortSignal.abort(); t.addEventListener('x', f, { signal: c.signal }); t.addEventListener('x', () => log.push('never'), { signal: gone }); t.dispatchEvent(new Event('x')); c.abort(); t.dispatchEvent(new Event('x')); told()",
        "x",
    },
    // A second one that is the same but for what does not count.
    .{
        "const t = document.createElement('p'); t.addEventListener('x', f, { once: true }); t.addEventListener('x', f, { once: false, passive: true }); t.dispatchEvent(new Event('x')); t.dispatchEvent(new Event('x')); told()",
        "x",
    },
    // Targets that are no node hear in the same order, and the window's, whose
    // listeners are kept another way.
    .{
        "class Store extends EventTarget {} const answers = []; for (const t of [new Store(), new EventTarget(), new AbortController().signal, new MessageChannel().port1, window]) { const g = { handleEvent(e) { log.push(this === g, e.target === t); } }; t.addEventListener('x', f, { once: true }); t.addEventListener('x', g); t.addEventListener('x', g); t.addEventListener('x', f, true); t.dispatchEvent(new Event('x')); t.removeEventListener('x', f, true); t.dispatchEvent(new Event('x')); t.removeEventListener('x', g); t.dispatchEvent(new Event('x')); answers.push(told()); } answers.join('|')",
        "x x true true true true|x x true true true true|x x true true true true|x x true true true true|x x true true true true",
    },
    // Objects that say it another way: getters, in their order; an instance;
    // no prototype; a proxy; values that convert.
    .{
        "const t = document.createElement('p'); const order = []; const get = (name, value) => ({ get() { order.push(name); return value; } }); t.addEventListener('x', f, Object.defineProperties({}, { signal: get('signal', undefined), passive: get('passive', true), once: get('once', true), capture: get('capture', true) })); t.removeEventListener('x', f, true); t.dispatchEvent(new Event('x')); order.join() + told()",
        "capture,once,passive,signal",
    },
    .{
        "const t = document.createElement('p'); class Options { get once() { return true; } } t.addEventListener('x', f, new Options()); t.addEventListener('y', f, Object.assign(Object.create(null), { once: true })); t.addEventListener('z', f, new Proxy({}, { get: (o, name) => name === 'once' || undefined })); t.addEventListener('v', f, { once: 'yes' }); t.addEventListener('w', f, { once: 0 }); for (const n of 'xyzvwxyzvw') t.dispatchEvent(new Event(n)); told()",
        "x y z v w w",
    },
    .{
        "const t = document.createElement('p'), names = []; for (const o of [{ signal: null }, { signal: {} }, { signal: 1 }, { signal: undefined }, 1, 'capture', '', Symbol.iterator]) try { t.addEventListener('x', f, o); names.push('fine'); } catch (error) { names.push(error.name); } t.dispatchEvent(new Event('x')); names.join() + ' ' + told()",
        "TypeError,TypeError,TypeError,fine,fine,fine,fine,fine x x",
    },
    // A null callback adds nothing, once the options are read; one that is no
    // object is refused before they are.
    .{
        "const t = document.createElement('p'); let read = 0; const o = { get once() { read++; } }; t.addEventListener('x', null, o); let name = ''; try { t.addEventListener('x', 1, o); } catch (error) { name = error.name; } t.addEventListener('x', null, { once: true }); [read, name, t.dispatchEvent(new Event('x'))].join()",
        "1,TypeError,true",
    },
};

test "evt657 r15: what a page can tell of a quiet dispatch and of a listener's options is the same by the direct members" {
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        var failed = false;
        for (stories) |case| {
            var source: [4096]u8 = undefined;
            fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const got = (0, eval)({f}), want = {f}; return String(got) === want ? 'ok' : got; }})()", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) })) catch {
                std.debug.print("direct: {}\n", .{direct});
                failed = true;
            };
        }
        try testing.expect(!failed);
    }
}

test "evt657 r15: an event keeps the target nobody listened at through a collection" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk("globalThis.last = new Event('x'); (() => { const t = new Store(); t.mine = 7; t.dispatchEvent(last); })(); 'ok'");
    try fixture.collect();
    try fixture.expectOk("last.target instanceof Store && last.target.mine === 7 && last.target.dispatchEvent(last) ? 'ok' : String(last.target)");
}
