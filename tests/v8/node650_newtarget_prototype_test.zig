//! What NewTarget gives a constructed object (GitHub #747; lane node650).
//!
//! ECMA-262 10.1.14 GetPrototypeFromConstructor reads NewTarget's
//! `prototype` once, and V8 does it when it makes the receiver. The binding
//! read it a second time, on every construction, only to learn whether the
//! first answer had been an object; and when it had not, it found WebIDL's
//! fallback - the interface prototype object of GetFunctionRealm(NewTarget) -
//! through the realm's global property of the interface's name, which a page
//! may replace, delete or put a getter on.
//!
//! The page for browsers is tests/wpt/crane/node650-newtarget-prototype.html.
//! This file holds what a page cannot see: that a construction leaves no
//! handle behind on any of these paths, and that a realm whose interface
//! object nothing asked for yet gives the one it will give later.

const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const Page = @import("evt657_page.zig").Page;
const page_module = @import("evt657_page.zig");
const ok = page_module.ok;

const prelude =
    \\globalThis.counting = (answer, kind) => {
    \\  const target = {reads: 0};
    \\  if (kind === "getter") {
    \\    target.newTarget = function () {}.bind();
    \\    Object.defineProperty(target.newTarget, "prototype", {get() { return answer(++target.reads); }});
    \\  } else target.newTarget = new Proxy(function () {}, {get(t, key, receiver) {
    \\    return key === "prototype" ? answer(++target.reads) : Reflect.get(t, key, receiver); }});
    \\  return target;
    \\};
    \\globalThis.cases = {Event: ["x"], CustomEvent: ["x"], EventTarget: [], Document: [], Text: ["a"],
    \\  MutationObserver: [() => {}], AbortController: [], Headers: [], Blob: []};
    \\"ok";
;

test "a construction reads NewTarget's prototype once, from a getter and from a Proxy" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, prelude);
    try ok(page.realm,
        \\(() => {
        \\  for (const name in cases) for (const kind of ["getter", "proxy"]) {
        \\    const prototype = Object.create(globalThis[name].prototype), target = counting(() => prototype, kind);
        \\    const made = Reflect.construct(globalThis[name], cases[name], target.newTarget);
        \\    if (Object.getPrototypeOf(made) !== prototype) return name + " " + kind + ": another prototype";
        \\    if (target.reads !== 1) return name + " " + kind + ": " + target.reads + " reads";
        \\  }
        \\  return "ok";
        \\})()
    );
}

test "a NewTarget with no object as its prototype gives the interface prototype object, whatever the global's property names" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, prelude);
    try ok(page.realm,
        \\(() => {
        \\  const plain = function () {};
        \\  plain.prototype = null;
        \\  for (const name in cases) {
        \\    const original = globalThis[name], prototype = original.prototype;
        \\    let ran = 0;
        \\    const swaps = {
        \\      untouched() {},
        \\      replaced() { globalThis[name] = class Other {}; },
        \\      deleted() { delete globalThis[name]; },
        \\      getter() { Object.defineProperty(globalThis, name, {configurable: true, get() { ran++; return class Other {}; }}); },
        \\    };
        \\    for (const how in swaps) {
        \\      swaps[how]();
        \\      for (const newTarget of [plain, counting(() => 7, "getter").newTarget, counting(() => undefined, "proxy").newTarget]) {
        \\        const made = Reflect.construct(original, cases[name], newTarget);
        \\        if (Object.getPrototypeOf(made) !== prototype) return name + " " + how + ": another prototype";
        \\      }
        \\      if (ran) return name + ": the page's getter ran";
        \\    }
        \\  }
        \\  return "ok";
        \\})()
    );
}

test "the two answers V8 gives alike are told apart: %Object.prototype% itself stays" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, prelude);
    try ok(page.realm,
        \\(() => {
        \\  const data = function () {};
        \\  data.prototype = Object.prototype;
        \\  // Found on the way up, not on NewTarget itself.
        \\  const inherits = Object.setPrototypeOf(function () {}.bind(), data);
        \\  const bare = Object.create(null), odd = function () {};
        \\  odd.prototype = bare;
        \\  const proxied = Object.create(new Proxy({}, {})), over = function () {};
        \\  over.prototype = proxied;
        \\  for (const [newTarget, want, what] of [
        \\    [data, Object.prototype, "data"], [inherits, Object.prototype, "inherited data"],
        \\    [counting(() => Object.prototype, "getter").newTarget, Object.prototype, "getter"],
        \\    [counting(() => Object.prototype, "proxy").newTarget, Object.prototype, "proxy"],
        \\    [odd, bare, "no prototype of its own"], [over, proxied, "a proxy above"],
        \\  ]) if (Object.getPrototypeOf(Reflect.construct(Event, ["x"], newTarget)) !== want) return what;
        \\  // Inherited and no object: an ordinary function's own property wins, so the bound one has only the inherited.
        \\  data.prototype = 1;
        \\  if (Object.getPrototypeOf(Reflect.construct(Event, ["x"], inherits)) !== Event.prototype) return "inherited, no object";
        \\  return "ok";
        \\})()
    );
}

test "a second read, where there is one, throws nothing into the construction" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, prelude);
    try ok(page.realm,
        \\(() => {
        \\  for (const kind of ["getter", "proxy"]) {
        \\    const target = counting(n => { if (n > 1) throw new Error("second"); return null; }, kind);
        \\    if (Object.getPrototypeOf(Reflect.construct(Event, ["x"], target.newTarget)) !== Event.prototype) return kind;
        \\    let thrown;
        \\    try { Reflect.construct(Event, ["x"], counting(() => { throw "first"; }, kind).newTarget); } catch (e) { thrown = e; }
        \\    if (thrown !== "first") return kind + ": the first read's exception";
        \\  }
        \\  const revocable = Proxy.revocable(function () {}, {get(t, key, r) { if (key === "prototype") revocable.revoke(); return null; }});
        \\  try { Reflect.construct(Event, ["x"], revocable.proxy); return "revoked: made"; } catch (e) { if (!(e instanceof TypeError)) return "revoked: " + e; }
        \\  return "ok";
        \\})()
    );
}

test "a realm nothing asked for its interface object gives the one it gives afterwards" {
    var page = try Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    const frame_global = try page_module.global(frame, "globalThis");
    defer ffi.v8_Global_Dispose(frame_global);
    try page_module.setGlobal(page.realm, "frame", frame_global);
    try ok(page.realm, prelude);
    try ok(page.realm,
        \\(() => {
        \\  const theirs = new frame.Function();
        \\  theirs.prototype = null;
        \\  for (const name in cases) for (const newTarget of [theirs, theirs.bind(), Function.prototype.bind.call(theirs), new Proxy(theirs.bind(), {})]) {
        \\    const made = Reflect.construct(globalThis[name], cases[name], newTarget);
        \\    const prototype = Object.getPrototypeOf(made);
        \\    if (prototype !== frame[name].prototype) return name;
        \\    if (prototype === globalThis[name].prototype) return name + ": one realm";
        \\  }
        \\  theirs.prototype = frame.Object.prototype;
        \\  if (Object.getPrototypeOf(Reflect.construct(Event, ["x"], theirs)) !== frame.Object.prototype) return "its %Object.prototype%";
        \\  theirs.prototype = Object.prototype;
        \\  if (Object.getPrototypeOf(Reflect.construct(Event, ["x"], theirs)) !== Object.prototype) return "this realm's %Object.prototype%";
        \\  return "ok";
        \\})()
    );
}

/// V8's used global handle bytes of the entered isolate.
fn handleBytes() usize {
    return ffi.v8_Isolate_GetGlobalHandleBytes(ffi.v8_Isolate_GetCurrent().?);
}

test "no construction leaves a handle behind, whatever NewTarget gave it" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, prelude);
    try ok(page.realm,
        \\globalThis.rounds = n => {
        \\  const none = function () {}, bare = function () {}, own = function () {};
        \\  none.prototype = 7; bare.prototype = Object.create(null); own.prototype = Object.prototype;
        \\  for (let i = 0; i < n; i++) for (const newTarget of [none, bare, own, counting(() => null, "getter").newTarget, counting(() => null, "proxy").newTarget]) {
        \\    try { Reflect.construct(Event, [{toString() { throw 1; }}], newTarget); return "made"; } catch (e) { if (e !== 1) return String(e); }
        \\  }
        \\  return "ok";
        \\};
        \\rounds(4);
    );
    const before = handleBytes();
    try ok(page.realm, "rounds(64)");
    try testing.expectEqual(before, handleBytes());
}
