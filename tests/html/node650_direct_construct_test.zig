//! `new Event(type)` and `new CustomEvent(type)`, with a plain options object or without one, are answered from the call's
//! own words (GitHub #650, #843; engines/v8 direct_members.zig `tryConstruct`).
//!
//! V8 makes the object, whoever is asked. What the binding did with it cost 5,500 of the 6,400 instructions of the call:
//! the realm and its two contexts, `this` and its prototype, the text, the record, each found again and each through a
//! strong handle. The object V8 made says most of that by itself: its map is the map of one realm's prepared object of
//! the interface, so it is that realm's, of the interface object's own making, for the main world and no subclass.
//!
//! What this file pins:
//! - it engages: no binding entry a call, from the second of the realm on, at the top level and in a hot function;
//! - whatever asks for more is the generic callback's, and answers what it answered;
//! - the event is the one the constructor steps make, to every read of it, and is a whole event whatever is done to it.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const Calls = struct {
    direct: i64,
    entries: u64,

    fn read(fixture: *Fixture) !Calls {
        return .{ .direct = try fixture.counter("direct_member_calls"), .entries = try fixture.bindingEntries() };
    }

    fn since(self: Calls, before: Calls) Calls {
        return .{ .direct = self.direct - before.direct, .entries = self.entries - before.entries };
    }
};

/// Of a hundred calls: a collection or a report may be owed at one, which the generic callback pays.
const nearly_all = 95;

test "from the realm's second on, an event is constructed with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("new Event('first'); 'ok'");
    inline for (.{ "'x'", "'click'", "'DOMContentLoaded'", "'a-type-of-23-bytes-long'", "'type' + (i % 10)" }) |name| {
        const before = try Calls.read(&fixture);
        try fixture.expectOk(comptime loopOf("if (new Event(" ++ name ++ ")) k++;"));
        const made = (try Calls.read(&fixture)).since(before);
        errdefer std.debug.print("{s}: {d} direct, {d} binding entries\n", .{ name, made.direct, made.entries });
        try testing.expect(made.direct >= nearly_all);
        try testing.expectEqual(@as(u64, @intCast(100 - made.direct)), made.entries);
    }
}

test "a CustomEvent that is given a type alone is constructed so too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("new CustomEvent('first'); 'ok'");
    inline for (.{ "'x'", "'click'", "'a-type-of-23-bytes-long'", "'type' + (i % 10)" }) |name| {
        const before = try Calls.read(&fixture);
        try fixture.expectOk(comptime loopOf("if (new CustomEvent(" ++ name ++ ")) k++;"));
        const made = (try Calls.read(&fixture)).since(before);
        errdefer std.debug.print("{s}: {d} direct, {d} binding entries\n", .{ name, made.direct, made.entries });
        try testing.expect(made.direct >= nearly_all);
        try testing.expectEqual(@as(u64, @intCast(100 - made.direct)), made.entries);
    }
}

test "a hot function with captured locals constructs them so too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.emitter = (() => { let n = 0; const make = (type) => { n++; return new Event(type); }; return { round: () => [make('a'), make('b')], count: () => n }; })();
        \\for (let i = 0; i < 20000; i++) emitter.round();
        \\emitter.count() === 40000 ? 'ok' : 'made ' + emitter.count()
    );
    const before = try Calls.read(&fixture);
    try fixture.expectOk("for (let i = 0; i < 100; i++) emitter.round(); 'ok'");
    try testing.expect((try Calls.read(&fixture)).since(before).direct >= 2 * nearly_all);
}

const setup =
    \\globalThis.Mine = class extends Event { constructor(type) { super(type); this.mine = true; } };
    \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
    \\globalThis.Theirs = frame.contentWindow.Event;
    \\new Event('a'); new Mine('b'); new Theirs('c'); new Theirs('d');
    \\'ok'
;

/// Constructions whose options are data that nothing of the page's runs for, and what each must come to.
const plain_options = [_][]const u8{
    "if (new Event('x', {}).bubbles === false) k++;",
    "if (new Event('x', undefined).bubbles === false) k++;",
    "if (new Event('x', null).composed === false) k++;",
    "if (new Event('x', { bubbles: true }).bubbles === true) k++;",
    "{ const e = new Event('x', { cancelable: 1, composed: 'y', bubbles: '' }); if (e.cancelable && e.composed && !e.bubbles) k++; }",
    "if (new Event('x', { bubbles: { no: 'valueOf is called' }, cancelable: undefined, composed: null }).bubbles === true) k++;",
    "if (new Event('x', { nobody: 1, knows: 2 }).bubbles === false) k++;",
    "if (new CustomEvent('x', undefined).detail === null) k++;",
    "if (new CustomEvent('x', { detail: i }).detail === i) k++;",
    "if (new CustomEvent('x', { detail: 'text ' + i, bubbles: true }).detail === 'text ' + i) k++;",
    "{ const detail = { i }; const e = new CustomEvent('x', { detail }); if (e.detail === detail && !e.bubbles) k++; }",
    "{ const detail = () => i; if (new CustomEvent('x', { detail }).detail() === i) k++; }",
    "if (new CustomEvent('x', { detail: null }).detail === null) k++;",
    "if (Object.is(new CustomEvent('x', { detail: -0 }).detail, -0)) k++;",
    "if (new CustomEvent('x', { detail: el }).detail === el) k++;",
};

test "a plain options object is read from the call's own words too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("new Event('first'); new CustomEvent('first'); 'ok'");
    inline for (plain_options) |body| {
        // Once and twice: dictionaries of so few members learn a shape at its second sight.
        try fixture.expectOk("(() => { let k = 0; for (let i = 0; i < 2; i++) { " ++ body ++ " } return k === 2 ? 'ok' : 'k=' + k; })()");
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const entries = try fixture.bindingEntries() - before;
        errdefer std.debug.print("call: {s}: {d} binding entries\n", .{ body, entries });
        // A detail that is read back enters the bracket: one a call.
        try testing.expect(entries <= 100 - nearly_all + if (std.mem.indexOf(u8, body, "detail") != null) @as(u64, 100) else 0);
    }
}

/// Constructions that ask for more than a type of a few bytes and plain options, or for none, and what each must come to.
const generic_calls = [_][]const u8{
    "if (new Event('x', { get bubbles() { return true; } }).bubbles === true) k++;",
    "if (new Event('x', Object.create({ bubbles: true })).bubbles === true) k++;",
    "if (new Event('x', new Proxy({ bubbles: true }, {})).bubbles === true) k++;",
    "if (new Event('x', Object.assign([], { bubbles: true })).bubbles === true) k++;",
    "{ class Init { get cancelable() { return true; } } if (new Event('x', new Init()).cancelable === true) k++; }",
    "{ Object.prototype.composed = true; try { if (new Event('x', {}).composed === true) k++; } finally { delete Object.prototype.composed; } }",
    "try { new Event('x', 5); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new CustomEvent('x', 'y'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new CustomEvent('x', { get detail() { throw i; } }); } catch (e) { if (e === i) k++; }",
    "if (new Event(null).type === 'null') k++;",
    "if (new Event(i).type === String(i)) k++;",
    "if (new Event({ toString() { return 'made'; } }).type === 'made') k++;",
    "if (new Event('a type that is longer than twenty-three bytes').type.length === 45) k++;",
    // Another NewTarget: a subclass, another function, another realm's.
    "{ const e = new Mine('x'); if (e.mine && e instanceof Mine && Object.getPrototypeOf(e) === Mine.prototype) k++; }",
    "{ const e = Reflect.construct(Event, ['x'], Mine); if (!e.mine && Object.getPrototypeOf(e) === Mine.prototype) k++; }",
    "{ function F() {} F.prototype = null; const e = Reflect.construct(Event, ['x'], F); if (Object.getPrototypeOf(e) === Event.prototype) k++; }",
    "{ class Custom extends CustomEvent {} const e = new Custom('x'); if (e.detail === null && Object.getPrototypeOf(e) === Custom.prototype) k++; }",
    // What throws.
    "try { new Event(); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new Event(Symbol()); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { Event('x'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { Event.call(new Event('y', {}), 'x'); } catch (e) { if (e instanceof TypeError) k++; }",
};

test "a construction that asks for anything more is the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    inline for (generic_calls) |body| {
        const before = try Calls.read(&fixture);
        try fixture.expectOk(comptime loopOf(body));
        // (A type read back is a direct member's: only the constructions enter the bracket, one each.)
        const made = (try Calls.read(&fixture)).since(before);
        errdefer std.debug.print("call: {s}: {d} binding entries\n", .{ body, made.entries });
        try testing.expect(made.entries >= 100);
    }
}

test "a frame's constructor makes the frame's events directly, and each realm keeps its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    if (counts) {
        const before = try Calls.read(&fixture);
        try fixture.expectOk(comptime loopOf("if (new Theirs('x')) k++;"));
        try testing.expect((try Calls.read(&fixture)).since(before).direct >= nearly_all);
    }
    try fixture.expectOk(
        \\const bad = [];
        \\for (let i = 0; i < 5; i++) for (const [name, Type] of [['this', Event], ['the frame', Theirs]]) {
        \\  const event = new Type('x');
        \\  if (Object.getPrototypeOf(event) !== Type.prototype) bad.push(name + "'s: another prototype");
        \\  if (!(event instanceof Type) || event.constructor !== Type) bad.push(name + "'s: another constructor");
        \\}
        \\bad.length ? bad.join('; ') : 'ok'
    );
}

test "a page with a dozen realms constructs each one's events directly, in turn and after a realm has gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.frames12 = Array.from({ length: 12 }, () => document.body.appendChild(document.createElement('iframe')));
        \\globalThis.Types = frames12.map((frame) => frame.contentWindow.Event);
        \\// A round makes one event of each realm that is left, and says how many were not that realm's.
        \\globalThis.round = () => { let wrong = 0; for (const Type of Types) if (Object.getPrototypeOf(new Type('x')) !== Type.prototype) wrong++; return wrong; };
        \\round() + round() === 0 ? 'ok' : 'wrong'
    );
    const rounds = "(() => { let wrong = 0; for (let i = 0; i < 20; i++) wrong += round(); return wrong === 0 ? 'ok' : wrong + ' wrong'; })()";
    {
        const before = if (counts) try Calls.read(&fixture) else undefined;
        try fixture.expectOk(rounds);
        // Two of the twelve may want one place and take turns at it.
        if (counts) try testing.expect((try Calls.read(&fixture)).since(before).direct >= 20 * 10 * nearly_all / 100);
    }
    // Five realms go, first, last and between, and a full collection may move the maps of the seven others.
    try fixture.expectOk("for (const at of [11, 7, 4, 3, 0]) { frames12[at].remove(); Types.splice(at, 1); } round() === 0 ? 'ok' : 'wrong'");
    try fixture.collect();
    try fixture.expectOk("round() === 0 ? 'ok' : 'wrong'");
    {
        const before = if (counts) try Calls.read(&fixture) else undefined;
        try fixture.expectOk(rounds);
        if (counts) try testing.expect((try Calls.read(&fixture)).since(before).direct >= 20 * 5 * nearly_all / 100);
    }
}

test "the event is the one the constructor steps make, to every read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The oracle is the same construction with options kept in a dictionary, which the generic callback answers.
    try fixture.expectOk(
        \\new Event('first'); new CustomEvent('first');
        \\const bad = [];
        \\const facts = {
        \\  prototype: Object.getPrototypeOf, tag: (e) => Object.prototype.toString.call(e), keys: (e) => Reflect.ownKeys(e).join(), extensible: Object.isExtensible,
        \\  type: (e) => e.type, target: (e) => e.target, srcElement: (e) => e.srcElement, currentTarget: (e) => e.currentTarget, path: (e) => e.composedPath().length,
        \\  phase: (e) => e.eventPhase, bubbles: (e) => e.bubbles, cancelable: (e) => e.cancelable, composed: (e) => e.composed, trusted: (e) => e.isTrusted,
        \\  prevented: (e) => e.defaultPrevented, returnValue: (e) => e.returnValue, cancelBubble: (e) => e.cancelBubble, detail: (e) => e.detail,
        \\  descriptor: (e) => { const d = Object.getOwnPropertyDescriptor(e, 'isTrusted'); return [typeof d.get, d.configurable, d.enumerable].join(); },
        \\};
        \\// wall-clock: lower bound: two readings of the one clock an event's time is read on, before and after it was made: the later is no smaller, however long that took
        \\const now = () => performance.now();
        \\for (const Type of [Event, CustomEvent]) for (const type of ['x', 'click', '', 'é', '日本', 'a-type-of-23-bytes-long', 'DOMContentLoaded', 'with space']) {
        \\  const compare = (got, want, given) => { for (const [what, read] of Object.entries(facts)) if (!Object.is(read(got), read(want))) bad.push(Type.name + ' ' + JSON.stringify(type) + ' ' + given + ' ' + what + ': ' + String(read(got)) + ' for ' + String(read(want))); };
        \\  const before = now(), got = new Type(type), after = now();
        \\  compare(got, new Type(type, Object.create(null)), 'alone');
        \\  if (!(before <= got.timeStamp && got.timeStamp <= after)) bad.push('time ' + got.timeStamp + ' between ' + before + ' and ' + after);
        \\  for (const init of [{}, { bubbles: true }, { cancelable: true, composed: true }, { bubbles: 0, cancelable: 'x', composed: {} }, { detail: 5 }, { detail: got, bubbles: true }, { bubbles: undefined, detail: undefined }])
        \\    for (let i = 0; i < 3; i++) compare(new Type(type, { ...init }), new Type(type, Object.assign(Object.create(null), init)), JSON.stringify(Object.keys(init)));
        \\}
        \\bad.length ? bad.slice(0, 12).join('; ') : 'ok'
    );
}

test "it is a whole event, whatever is done to it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\new Event('first');
        \\const bad = [];
        \\const same = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\const heard = [];
        \\const note = (e) => heard.push([e, e.currentTarget, e.target, e.eventPhase]);
        \\span.addEventListener('ping', note); el.addEventListener('ping', note, true); el.addEventListener('ping', note);
        \\const event = new Event('ping');
        \\same('answer', span.dispatchEvent(event), true);
        \\same('heard', heard.length, 2);
        \\same('one object', heard.every(([e]) => e === event), true);
        \\same('target after', event.target, span);
        \\same('phase after', event.eventPhase, 0);
        \\// Dispatched again, renamed, dispatched while it is dispatched.
        \\span.dispatchEvent(event); same('heard again', heard.length, 4);
        \\event.initEvent('pong', true, true); same('renamed', event.type + event.bubbles + event.cancelable, 'pongtruetrue');
        \\span.addEventListener('pong', (e) => { e.preventDefault(); try { span.dispatchEvent(e); } catch (x) { heard.push(x.name); } }, { once: true });
        \\same('prevented', span.dispatchEvent(event), false);
        \\same('refused', heard.at(-1), 'InvalidStateError');
        \\// A custom one, given its detail after it was made.
        \\const custom = new CustomEvent('ping'), detail = { of: custom };
        \\span.dispatchEvent(custom); same('no detail', heard.at(-1)[0].detail, null);
        \\custom.initCustomEvent('pung', false, true, detail); same('its detail', custom.detail, detail); same('its type', custom.type, 'pung');
        \\globalThis.given = new CustomEvent('given'); given.initCustomEvent('given', true, false, { number: 7 });
        \\// An expando, and a hundred kept.
        \\globalThis.kept = Array.from({ length: 200 }, (_, i) => Object.assign(new Event('kept'), { number: i }));
        \\globalThis.dispatched = event;
        \\bad.length ? bad.join('; ') : 'ok'
    );
    try fixture.collect();
    try fixture.expectOk("kept.every((e, i) => e.number === i && e.type === 'kept') && dispatched.type === 'pong' && dispatched.target === span && given.detail.number === 7 && given.bubbles ? 'ok' : 'lost'");
}
