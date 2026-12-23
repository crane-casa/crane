//! Lane bind621 (GitHub #621): `performance` and `navigator` are read from the global itself, as `document` is (GitHub #556,
//! docfast1_read_paths_test.zig).
//!
//! V8 caches no API getter on a realm's global object, so each read of a Window attribute goes through its runtime and back into
//! the binding: 2,200 of the 3,100 instructions of a `performance.now()` were the read of `performance`. The value is one object
//! for as long as the Window lives, so the realm keeps it on its global, where V8 reads it as it reads a variable.
//!
//! - a read runs no getter, the first one neither, and a call of the getter gives the same object;
//! - what a page can do with the property it can do as before: replace it, delete it, read it of another window.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

test "performance and navigator are read with no getter call, from the first read on" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const before = try fixture.counter("window_cached_getter_calls");
    try fixture.expectOk("(() => { let k = 0; for (let i = 0; i < 100; i++) { if (performance.timeOrigin > 0) k++; if (navigator.onLine) k++; } return k === 200 ? 'ok' : 'k=' + k; })()");
    try testing.expectEqual(before, try fixture.counter("window_cached_getter_calls"));
    // A call of the getter is one, and gives the same object.
    try fixture.expectOk("['performance', 'navigator'].every((name) => Object.getOwnPropertyDescriptor(window, name).get.call(window) === window[name]) ? 'ok' : 'another object'");
    try testing.expectEqual(before + 2, try fixture.counter("window_cached_getter_calls"));
}

test "performance and navigator are the accessors they were" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], own = (name) => Object.getOwnPropertyDescriptor(window, name);
        \\  for (const name of ['performance', 'navigator']) {
        \\    const d = own(name);
        \\    if (!d || typeof d.get !== 'function' || d.get.name !== 'get ' + name || 'value' in d || !d.enumerable || !d.configurable) bad.push(name + "'s property");
        \\    if (window[name] !== window[name] || window[name] !== d.get.call(undefined)) bad.push(name + ' twice');
        \\    if (Object.getOwnPropertySymbols(window).length || Object.keys(window).filter((key) => key === name).length !== 1) bad.push('its keys');
        \\  }
        \\  if (!(performance instanceof Performance) || !(navigator instanceof Navigator)) bad.push('what they are');
        \\  // A window of another realm has its own.
        \\  const frame = document.body.appendChild(document.createElement('iframe')), other = frame.contentWindow;
        \\  if (other.performance === performance || other.navigator === navigator) bad.push("a frame's");
        \\  if (!(other.performance instanceof other.Performance) || other.performance !== other.eval('performance')) bad.push("a frame's own");
        \\  if (own('performance').get.call(other) !== other.performance) bad.push("this window's getter on a frame");
        \\  const kept = other.navigator; frame.remove();
        \\  if (other.navigator !== kept) bad.push('a frame that went');
        \\  // [Replaceable], and a getter alone.
        \\  const performance_was = performance;
        \\  performance = 5; if (performance !== 5 || window.performance !== 5 || own('performance').value !== 5) bad.push('replaced');
        \\  window.performance = performance_was; if (performance !== performance_was) bad.push('and back');
        \\  let refused = false; try { (() => { 'use strict'; navigator = 5; })(); } catch (error) { refused = error instanceof TypeError; }
        \\  if (!refused || navigator === 5) bad.push('no setter');
        \\  const get = own('navigator').get;
        \\  if (!delete window.navigator || 'navigator' in window || typeof navigator !== 'undefined') bad.push('deleted');
        \\  Object.defineProperty(window, 'navigator', { get, configurable: true, enumerable: true });
        \\  if (!(navigator instanceof Navigator) || navigator !== get.call(window)) bad.push('defined again');
        \\  return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
}

test "an isolated world has the objects as its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("performance.mine = 'page'; navigator.mine = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_window_objects__", false);
    try Fixture.expectOkIn(world, "(() => { for (let i = 0; i < 3; i++) if (performance.mine !== undefined || navigator.mine !== undefined || performance !== performance || !(performance.timeOrigin > 0)) return 'the page\\'s'; return 'ok'; })()");
}
