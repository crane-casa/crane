//! What a dictionary's conversion costs follows what script gave, not what the interface names (GitHub #843; v8_wrapper.cpp
//! "DICTIONARY READERS").
//!
//! MouseEventInit names some thirty members, its inherited dictionaries' among them, and `new MouseEvent(type, {
//! relatedTarget })` asked the object for each: thirty property reads, 22,000 of the 36,000 instructions of the event and its
//! dispatch. A dictionary type that is converted often has a function that asks a plain object for all of them at once.
//!
//! What this file pins:
//! - it engages: once a type is converted often, a plain object is asked one by one for nothing it has not;
//! - what runs the page's script is read as it was: an accessor, an inherited member, a number given as an object, a proxy,
//!   an instance of a class. The order is WebIDL 3.2.18's, each member sees what the script of those before it did, and what
//!   script throws, and what the binding throws, is the page's;
//! - a page that converts few pays for none, a type has one for the agent's life, and an agent with a debugger has none;
//! - at the stack's end the page sees its own RangeError or its event, and nothing of the function's.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Conversions enough for a reader of MouseEventInit, and of whatever else a test names: of the smallest here each has two
/// members that are not given, and the agent's first reader waits for some 4,100 of them.
fn often(comptime made: []const u8) []const u8 {
    return "for (let i = 0; i < 3000; i++) " ++ made ++ "; 'ok'";
}

const often_mouse = often("new MouseEvent('x', { button: 1 })");

test "#843: a plain object is asked one by one for nothing it does not give" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(often_mouse);
    inline for (.{
        "{}",                                                 "{ relatedTarget: el }",                    "{ bubbles: true, cancelable: true }",
        "{ detail: 3, view: window, clientX: i }",            "{ button: 1, buttons: 4, altKey: true }",  "Object.create(null)",
        "Object.defineProperty({}, 'clientX', { value: 8 })", "{ relatedTarget: undefined, clientY: 5 }", "{ detail: '7', relatedTarget: el, screenX: 1 }",
    }) |given| {
        const before = try fixture.counter("dictionary_member_gets");
        try fixture.expectOk(comptime loopOf("if (new MouseEvent('x', " ++ given ++ ").type === 'x') k++;"));
        const asked = try fixture.counter("dictionary_member_gets") - before;
        errdefer std.debug.print("{s}: {d} members asked one by one\n", .{ given, asked });
        try testing.expectEqual(@as(i64, 0), asked);
    }
}

test "#843: a page's first options objects are not asked for each member either" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const before = try fixture.counter("dictionary_member_gets");
    try fixture.expectOk("for (let i = 0; i < 20; i++) new MouseEvent('x', { button: 1, clientX: i }); 'ok'");
    const asked = try fixture.counter("dictionary_member_gets") - before;
    errdefer std.debug.print("{d} members asked one by one\n", .{asked});
    // No more than one conversion's.
    try testing.expect(asked <= 40);
}

test "#843: the small dictionaries of every page have one too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        "new Event('x', { bubbles: true })",
        "new CustomEvent('x', { detail: i })",
        "new MutationObserver(() => {}).observe(el, { attributes: true })",
    }) |made| {
        try fixture.expectOk(comptime often(made));
        const before = try fixture.counter("dictionary_member_gets");
        try fixture.expectOk(comptime loopOf(made ++ "; k++;"));
        const asked = try fixture.counter("dictionary_member_gets") - before;
        errdefer std.debug.print("{s}: {d} members asked one by one\n", .{ made, asked });
        try testing.expectEqual(@as(i64, 0), asked);
    }
}

/// `seen(name)`: what one conversion shows of itself: what script it ran, in what order, and what it made or threw.
const scenarios =
    \\globalThis.log = [];
    \\const say = (name, value) => { log.push(name); return value; };
    \\const spy = { has(t, k) { log.push('has ' + String(k)); return Reflect.has(t, k); }, get(t, k, r) { log.push('get ' + String(k)); return Reflect.get(t, k, r); }, getOwnPropertyDescriptor(t, k) { log.push('own ' + String(k)); return Reflect.getOwnPropertyDescriptor(t, k); }, getPrototypeOf(t) { log.push('proto'); return Reflect.getPrototypeOf(t); } };
    \\class Init { get bubbles() { return say('bubbles', true); } get clientX() { return say('clientX', 11); } }
    \\const event = new MouseEvent('y', { clientX: 15, relatedTarget: el });
    \\const inPrototype = (descriptor) => { Object.defineProperty(Object.prototype, 'clientX', { configurable: true, ...descriptor }); return { bubbles: true, clientY: 2 }; };
    \\const mouse = {
    \\  nothing: () => ({}),
    \\  everyKind: () => ({ bubbles: 1, detail: '4', view: window, altKey: true, button: 2.9, clientX: -7.5, relatedTarget: el }),
    \\  undefinedAndNull: () => ({ bubbles: undefined, detail: null, view: null, clientX: undefined, relatedTarget: null }),
    \\  accessors: () => ({ get altKey() { return say('altKey', 1); }, clientX: 3, get bubbles() { return say('bubbles', 1); }, get clientY() { return say('clientY', 4); } }),
    \\  accessorChangesLater: () => ({ clientY: 9, get bubbles() { log.push('bubbles'); this.clientX = 7; delete this.clientY; return 1; } }),
    \\  accessorChangesPrototype: () => ({ get bubbles() { log.push('bubbles'); Object.setPrototypeOf(this, { get clientX() { return say('up', 5); } }); return 1; } }),
    \\  accessorPutsAccessor: () => ({ get bubbles() { log.push('bubbles'); Object.defineProperty(this, 'clientX', { get: () => say('clientX', 8) }); return 1; } }),
    \\  numberChangesLater: () => { const o = { button: { valueOf() { log.push('button'); o.clientY = 5; delete o.clientX; return 2; } }, clientX: 1 }; return o; },
    \\  numbersByScript: () => ({ clientX: { valueOf: () => say('clientX', 3) }, detail: { [Symbol.toPrimitive]: () => say('detail', '6') }, clientY: { toString: () => say('clientY', '9') } }),
    \\  inherited: () => inPrototype({ value: 4 }),
    \\  inheritedAccessor: () => inPrototype({ get() { return say(this.clientY === 2 ? 'clientX of it' : 'of another', 6); } }),
    \\  setterAlone: () => Object.defineProperty({ clientY: 1 }, 'clientX', { set() {} }),
    \\  notEnumerable: () => Object.defineProperty({}, 'clientX', { value: 8 }),
    \\  noPrototype: () => Object.assign(Object.create(null), { clientX: 12 }),
    \\  instance: () => new Init(),
    \\  proxy: () => new Proxy({ clientX: 13, bubbles: true }, spy),
    \\  aboveAProxy: () => Object.assign(Object.create(new Proxy({ clientX: 13 }, spy)), { clientY: 14 }),
    \\  anEvent: () => event,
    \\  anArray: () => Object.assign([1, 2], { clientX: 16 }),
    \\  aFunction: () => Object.assign(() => {}, { clientX: 17 }),
    \\  theArguments: () => (function () { arguments.clientX = 18; return arguments; })(1, 2),
    \\  accessorThrows: () => ({ get clientX() { return say('clientX'), notThere; }, get clientY() { return say('clientY', 1); } }),
    \\  numberThrows: () => ({ clientX: { valueOf() { log.push('clientX'); throw 'thrown'; } }, get clientY() { return say('clientY', 1); } }),
    \\  numberIsNone: () => ({ clientX: Symbol('s'), get clientY() { return say('clientY', 1); } }),
    \\  numberIsBig: () => ({ clientX: 1n, get clientY() { return say('clientY', 1); } }),
    \\  noNumber: () => ({ clientX: Object.create(null), get clientY() { return say('clientY', 1); } }),
    \\  noTarget: () => ({ relatedTarget: 5, get screenX() { return say('screenX', 1); }, get bubbles() { return say('bubbles', 1); } }),
    \\  noWindow: () => ({ view: {}, get which() { return say('which', 1); } }),
    \\  noWindowThenAThrow: () => ({ view: {}, clientX: { valueOf() { return say('clientX', 1); } }, screenX: Symbol('s') }),
    \\  textByScript: () => ({ view: window, detail: { valueOf: () => say('detail', 3) }, relatedTarget: el, screenX: { valueOf: () => say('screenX', 4) } }),
    \\  aNumber: () => 5,
    \\};
    \\const rejection = {
    \\  required: () => ({ promise: Promise.resolve(1), reason: 'r' }),
    \\  requiredByAccessor: () => ({ get promise() { return say('promise', Promise.resolve(1)); }, get bubbles() { return say('bubbles', 1); }, get reason() { return say('reason', 'r'); } }),
    \\  requiredMissing: () => ({ get reason() { return say('reason', 1); } }),
    \\  requiredUndefined: () => ({ promise: undefined, get reason() { return say('reason', 1); } }),
    \\};
    \\const key = {
    \\  texts: () => ({ key: 'a', code: 'KeyA', location: 2, repeat: true }),
    \\  textsOfOthers: () => ({ key: 5, code: true, location: '3' }),
    \\  textsByScript: () => { const o = { key: { toString() { log.push('key'); o.location = 7; return 'b'; } }, code: { toString: () => say('code', 'C') }, location: 1 }; return o; },
    \\  aText: () => ({ code: Symbol('s'), key: { toString: () => say('key', 'b') } }),
    \\};
    \\const pointer = {
    \\  finite: () => ({ height: 2.5, pressure: 0.5, get twist() { return say('twist', 3); } }),
    \\  notFinite: () => ({ height: NaN, get twist() { return say('twist', 3); } }),
    \\  notFiniteThenAThrow: () => ({ height: Infinity, twist: { valueOf() { return say('twist', 3); } } }),
    \\};
    \\const seen = (make, given, show) => {
    \\  log.length = 0;
    \\  let made;
    \\  try { made = show(make(given())); }
    \\  catch (e) { made = (typeof e === 'string' ? '' : e instanceof TypeError ? 'TypeError of this realm: ' : e instanceof ReferenceError ? 'ReferenceError of this realm: ' : 'of another: ') + (e.message ?? e); }
    \\  finally { delete Object.prototype.clientX; }
    \\  return log.join(',') + ' -> ' + made;
    \\};
    \\const showMouse = (e) => [e.bubbles, e.cancelable, e.detail, e.view === window, e.altKey, e.button, e.clientX, e.clientY, e.relatedTarget === el].join();
    \\globalThis.all = () => {
    \\  const lines = {};
    \\  for (const name of Object.keys(mouse)) lines[name] = seen((init) => new MouseEvent('x', init), mouse[name], showMouse);
    \\  for (const name of Object.keys(rejection)) lines[name] = seen((init) => new PromiseRejectionEvent('x', init), rejection[name], (e) => [e.bubbles, e.promise instanceof Promise, e.reason].join());
    \\  for (const name of Object.keys(key)) lines[name] = seen((init) => new KeyboardEvent('x', init), key[name], (e) => [e.key, e.code, e.location, e.repeat].join());
    \\  for (const name of Object.keys(pointer)) lines[name] = seen((init) => new PointerEvent('x', init), pointer[name], (e) => [e.height, e.pressure, e.twist].join());
    \\  return lines;
    \\};
    \\globalThis.different = (before, after) => { const which = Object.keys(before).filter((name) => before[name] !== after[name]).map((name) => name + ': ' + before[name] + ' | ' + after[name]); return which.length ? which.join('\n') : 'ok'; };
    \\'ok'
;

test "#843: the page's script runs in the order it did, and sees and throws what it did" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("(() => { " ++ scenarios ++ "; })(); 'ok'");
    try fixture.expectOk("globalThis.before = all(); 'ok'");
    try testing.expectEqual(@as(i64, 0), try fixture.counter("dictionary_readers_made"));
    // What the specification says of some of them, so that both are not wrong alike.
    try fixture.expectOk(
        \\different({
        \\  accessors: 'bubbles,altKey,clientY -> true,false,0,false,true,0,3,4,false',
        \\  accessorChangesLater: 'bubbles -> true,false,0,false,false,0,7,0,false',
        \\  accessorChangesPrototype: 'bubbles,up -> true,false,0,false,false,0,5,0,false',
        \\  accessorPutsAccessor: 'bubbles,clientX -> true,false,0,false,false,0,8,0,false',
        \\  numberChangesLater: 'button -> false,false,0,false,false,2,0,5,false',
        \\  numbersByScript: 'detail,clientX,clientY -> false,false,6,false,false,0,3,9,false',
        \\  inherited: ' -> true,false,0,false,false,0,4,2,false',
        \\  inheritedAccessor: 'clientX of it -> true,false,0,false,false,0,6,2,false',
        \\  notEnumerable: ' -> false,false,0,false,false,0,8,0,false',
        \\  noPrototype: ' -> false,false,0,false,false,0,12,0,false',
        \\  instance: 'bubbles,clientX -> true,false,0,false,false,0,11,0,false',
        \\  accessorThrows: 'clientX -> ReferenceError of this realm: notThere is not defined',
        \\  numberThrows: 'clientX -> thrown',
        \\  requiredByAccessor: 'bubbles,promise,reason -> true,true,r',
        \\  texts: ' -> a,KeyA,2,true',
        \\  textsOfOthers: ' -> 5,true,3,false',
        \\  textsByScript: 'code,key -> b,C,7,false',
        \\  finite: 'twist -> 2.5,0.5,3',
        \\}, before)
    );
    try fixture.expectOk("before.requiredMissing.startsWith(' -> TypeError of this realm') && before.requiredUndefined.startsWith(' -> TypeError of this realm') && before.numberIsNone.startsWith(' -> TypeError of this realm') && before.notFinite.startsWith(' -> TypeError of this realm') && before.notFiniteThenAThrow.startsWith(' -> TypeError of this realm') && before.noWindow.startsWith(' -> TypeError of this realm') && before.noTarget.startsWith('bubbles -> TypeError of this realm') && before.proxy.startsWith('get bubbles,get cancelable,get composed,') && !before.proxy.includes('has ') ? 'ok' : JSON.stringify(before)");
    try fixture.expectOk(often_mouse);
    try fixture.expectOk(often("new PromiseRejectionEvent('x', { promise: Promise.resolve() })"));
    try fixture.expectOk(often("new KeyboardEvent('x', { key: 'k' })"));
    try fixture.expectOk(often("new PointerEvent('x', { button: 1 })"));
    try testing.expectEqual(@as(i64, 4), try fixture.counter("dictionary_readers_made"));
    for (0..3) |_| try fixture.expectOk("different(before, all())");
    // And when the reader has seen more shapes than V8 keeps for one place.
    try fixture.expectOk("for (let i = 0; i < 4000; i++) new MouseEvent('x', { ['k' + i % 40]: 1, button: 1 }); different(before, all())");
}

test "#843: few conversions make no reader, and a type has one for the agent's life" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("for (let i = 0; i < 20; i++) new MouseEvent('x', { button: 1 }); 'ok'");
    try testing.expectEqual(@as(i64, 0), try fixture.counter("dictionary_readers_made"));
    for (0..3) |_| {
        try fixture.expectOk(often_mouse);
        try testing.expectEqual(@as(i64, 1), try fixture.counter("dictionary_readers_made"));
    }
    try fixture.expectOk(
        \\const frame = document.body.appendChild(document.createElement('iframe'));
        \\for (let i = 0; i < 2000; i++) new frame.contentWindow.MouseEvent('x', { button: 1 });
        \\frame.remove(); 'ok'
    );
    try testing.expectEqual(@as(i64, 1), try fixture.counter("dictionary_readers_made"));
}

test "#843: at the stack's end the page sees its event or its own RangeError" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(often_mouse);
    try fixture.expectOk(
        \\(() => {
        \\  let deepest = 0, made = 0, refused = 0;
        \\  const odd = [];
        \\  const look = () => {
        \\    try { const e = new MouseEvent('x', { button: 1, clientX: 5 }); if (e.button === 1 && e.clientX === 5) made++; else odd.push('an event of ' + e.button); }
        \\    catch (e) { if (e instanceof RangeError) refused++; else odd.push(String(e)); }
        \\  };
        \\  const down = (depth) => {
        \\    deepest = depth;
        \\    try { down(depth + 1); } catch (e) { if (!(e instanceof RangeError)) odd.push(String(e)); }
        \\    if (deepest - depth < 400) look();
        \\  };
        \\  down(0);
        \\  return odd.length === 0 && made > 0 ? 'ok' : odd.slice(0, 3).join() + ' made ' + made + ' refused ' + refused;
        \\})()
    );
}
