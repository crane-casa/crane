//! Lane bind621 (GitHub #621): an attribute that is a field of its object's State - where a pointer was, which key was held, a
//! rectangle's width - is read from the State by the binding itself (codegen field_attributes.zig).
//!
//! - each read is answered once, by the direct member;
//! - a double comes back as it is, -0, NaN and a number no Smi holds too, from the interpreter and from optimized code, which
//!   reads it with no callback;
//! - the fields are the values the object was made or initialized with, and a DOMRect's are the ones script gave it.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.mouse = new MouseEvent('move', { clientX: 5, clientY: -7, screenX: 70000, ctrlKey: true, button: 2, buttons: 3, movementX: 4, detail: 2 });
    \\globalThis.pointer = new PointerEvent('down', { pointerId: 9, width: 1.5, pressure: 0.25, isPrimary: true, clientX: 11 });
    \\globalThis.wheel = new WheelEvent('wheel', { deltaY: -120.5, deltaMode: 1 }); globalThis.rect = new DOMRect(1.5, -0, 640, 480); globalThis.point = new DOMPoint(1, 2, 3);
    \\globalThis.read = new DOMRectReadOnly(3, 4, 5, 6); globalThis.matrix = new DOMMatrix([1, 0, 0, 1, 20, 30]); globalThis.close = new CloseEvent('close', { code: 1001, wasClean: true });
    \\'ok'
;

const reads = [_][]const u8{
    "if (mouse.clientX === 5) k++;",
    "if (mouse.clientY === -7) k++;",
    "if (mouse.screenX === 70000) k++;",
    "if (mouse.ctrlKey) k++;",
    "if (!mouse.shiftKey) k++;",
    "if (mouse.button === 2) k++;",
    "if (mouse.buttons === 3) k++;",
    "if (mouse.detail === 2) k++;",
    "if (mouse.bubbles === false) k++;",
    "if (mouse.timeStamp > 0) k++;",
    "if (pointer.pointerId === 9) k++;",
    "if (pointer.width === 1.5) k++;",
    "if (pointer.pressure === 0.25) k++;",
    "if (pointer.isPrimary) k++;",
    "if (pointer.clientX === 11) k++;",
    "if (wheel.deltaY === -120.5) k++;",
    "if (wheel.deltaMode === 1) k++;",
    "if (rect.x === 1.5) k++;",
    "if (rect.width === 640) k++;",
    "if (read.height === 6) k++;",
    "if (get(DOMRectReadOnly.prototype, 'width').call(rect) === 640) k++;",
};

test "each read of a field attribute is answered from the State, once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "a double is read as it was given, by the interpreter and by optimized code" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], values = [0, -0, 1, -1, 0.5, -0.5, NaN, Infinity, -Infinity, 1073741823, 1073741824, -1073741824, -1073741825, 2147483647, 2147483648, -2147483648, -2147483649, 4294967295, 1e300, -1e300, 5e-324, 9007199254740993, 0.1];
        \\  const rects = values.map((value) => new DOMRect(value, 1, 2, 3)), points = values.map((value) => new DOMPointReadOnly(0, value));
        \\  const x = new Function('o', 'return o.x'), y = new Function('o', 'return o.y');
        \\  // The last rounds are optimized code's.
        \\  for (let round = 0; round < 4000; round++) for (let i = 0; i < values.length; i++) {
        \\    if (!Object.is(x(rects[i]), values[i])) { bad.push('x of ' + values[i] + ' is ' + x(rects[i]) + ' in round ' + round); return bad.join(); }
        \\    if (!Object.is(y(points[i]), values[i])) { bad.push('y of ' + values[i] + ' is ' + y(points[i]) + ' in round ' + round); return bad.join(); }
        \\  }
        \\  const rect = rects[4]; rect.x = -0; rect.width = 1e10; rect.height = -2.5;
        \\  for (let i = 0; i < 100; i++) if (!Object.is(x(rect), -0) || rect.width !== 1e10 || rect.height !== -2.5 || rect.left !== 0 || rect.right !== 1e10) bad.push('a rectangle script changed');
        \\  return bad.length === 0 ? 'ok' : bad[0];
        \\})()
    );
}

test "an event's fields are what it was made with, and what init...Event gives it after" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], same = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const bare = new MouseEvent('x');
        \\  for (const name of ['screenX', 'screenY', 'clientX', 'clientY', 'button', 'buttons', 'movementX', 'movementY', 'pageX', 'pageY', 'x', 'y', 'detail']) same(name, bare[name], 0);
        \\  for (const name of ['ctrlKey', 'shiftKey', 'altKey', 'metaKey', 'bubbles', 'cancelable', 'composed']) same(name, bare[name], false);
        \\  const old = document.createEvent('MouseEvent');
        \\  for (let i = 0; i < 40; i++) {
        \\    old.initMouseEvent('m' + i, i % 2 === 0, i % 3 === 0, window, i, i + 1, i + 2, i + 3, i + 4, i % 2 === 1, false, true, i % 5 === 0, i % 4, null);
        \\    same('type', old.type, 'm' + i); same('bubbles', old.bubbles, i % 2 === 0); same('cancelable', old.cancelable, i % 3 === 0); same('detail', old.detail, i); same('screenX', old.screenX, i + 1);
        \\    same('clientY', old.clientY, i + 4); same('ctrlKey', old.ctrlKey, i % 2 === 1); same('shiftKey', old.shiftKey, true); same('metaKey', old.metaKey, i % 5 === 0); same('button', old.button, i % 4);
        \\    same('getModifierState', old.getModifierState('Control'), i % 2 === 1);
        \\  }
        \\  const before = new Event('a').timeStamp, after = new Event('b').timeStamp;
        \\  // wall-clock: lower bound: the page's clock is not behind the time of an event that was made before it is read.
        \\  if (!(before > 0 && after >= before && after <= performance.now() + 1)) bad.push('timeStamp');
        \\  const m = new DOMMatrix([1, 2, 3, 4, 5, 6]); same('m41', m.m41, 5); same('is2D', m.is2D, true); m.m13 = 1; same('is2D after m13', m.is2D, false); same('m13', m.m13, 1);
        \\  for (const other of [{}, bare, Object.create(m)]) if (throwsIn(TypeError, () => get(DOMRectReadOnly.prototype, 'x').call(other))) bad.push('a stranger');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
        \\})()
    );
}
