//! Lane bst598 (GitHub #598): held objects - platform objects with no instance (src/runtime/engines/v8/held_objects.zig) -
//! in isolated worlds.
//!
//! An agent's automation reads computed styles from an isolated world: Puppeteer's and Playwright's visibility checks run
//! there. So a world makes held objects of its own, in its own realm, whose field holds the node's own wrapper as the
//! page's do. An object that reaches another world's script - an event's detail - is given there as a new one of the same
//! node. What a debugger's heap query says of them: bst598_query_objects_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const markup = "document.body.innerHTML = '<p id=t style=\"color: rgb(1, 2, 3); --own: x\">text</p>'; 'ok'";

/// Whether `globalThis[name]` of `realm` is a held object.
fn isHeld(realm: runtime.Context, name: []const u8) !bool {
    const value = try fixture.global(realm, name);
    defer ffi.v8_Global_Dispose(value);
    return ffi.v8_Object_HeldInstance(ffi.v8_Isolate_GetCurrent().?, @ptrCast(value)) != null;
}

fn collect(realm: runtime.Context) !void {
    // Out of the script that dropped a reference, and of its job's WeakRefs.
    try fixture.ok(realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    while (ffi.v8_Platform_PumpMessageLoop(ffi.v8_Isolate_GetCurrent().?)) {}
}

test "bst598: an isolated world's getComputedStyle answers a held object of the world's own" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, markup);
    const world = try page.world(1);
    try fixture.expect(world, "globalThis.t = document.getElementById('t'); globalThis.cs = getComputedStyle(t); [cs instanceof CSSStyleProperties, Object.getPrototypeOf(cs) === CSSStyleProperties.prototype, cs === getComputedStyle(t)].join()", "true,true,false");
    try testing.expect(try isHeld(world, "cs"));
    try fixture.expect(world, "[cs.color, cs.getPropertyValue('--own'), cs.length > 300, cs[0], cs.item(0), 0 in cs, cs.nope].join()", "rgb(1, 2, 3),x,true,accent-color,accent-color,true,");
    try fixture.expect(world, "try { cs.color = 'red'; 'nothing' } catch (e) { e.name + (e instanceof DOMException) }", "NoModificationAllowedErrortrue");
    // One of a pseudo-element has an instance there too.
    try fixture.ok(world, "globalThis.before = getComputedStyle(t, '::before'); before.length > 300 ? 'ok' : before.length");
    try testing.expect(!try isHeld(world, "before"));
    // The page makes its own beside it, and sees the world's change of the element.
    try fixture.ok(page.realm, "globalThis.cs = getComputedStyle(document.getElementById('t')); cs instanceof CSSStyleProperties ? 'ok' : 'no'");
    try testing.expect(try isHeld(page.realm, "cs"));
    try fixture.ok(world, "t.style.color = 'rgb(4, 5, 6)'; 'ok'");
    try fixture.expect(page.realm, "cs.color", "rgb(4, 5, 6)");
    try fixture.expect(world, "cs.color", "rgb(4, 5, 6)");
}

test "bst598: an element only a world has reached has a computed style there" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, markup);
    const world = try page.world(1);
    // The page's script never had a wrapper of `made`.
    try fixture.expect(world, "globalThis.made = document.createElement('i'); globalThis.cs = getComputedStyle(made); [cs.length, '[' + cs.color + ']'].join()", "0,[]");
    try testing.expect(try isHeld(world, "cs"));
    try fixture.expect(world, "document.getElementById('t').append(made); [cs.length > 300, cs.color].join()", "true,rgb(1, 2, 3)");
    try fixture.expect(page.realm, "document.getElementById('t').lastChild.localName", "i");
}

test "bst598: a held object keeps its element for the world that has it, and goes with the last reference to it" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try fixture.ok(world, "(() => { const e = document.createElement('i'); globalThis.cs = getComputedStyle(e); globalThis.element = new WeakRef(e); globalThis.style = new WeakRef(cs); })(); 'ok'");
    try collect(world);
    try fixture.expect(world, "[element.deref() instanceof HTMLElement, style.deref() === cs, cs.length].join()", "true,true,0");
    try fixture.ok(world, "delete globalThis.cs; 'ok'");
    try collect(world);
    try collect(world);
    try fixture.expect(world, "[String(element.deref()), String(style.deref())].join()", "undefined,undefined");
}

test "bst598: a computed style that crosses to another world is a held object of the same element there" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, markup);
    const world = try page.world(1);
    const other = try page.world(2);
    for ([_]runtime.Context{ world, other }) |to| try fixture.ok(to, "document.body.addEventListener('hand', (event) => { globalThis.got = event.detail; }); 'ok'");
    try fixture.ok(page.realm, "document.body.addEventListener('hand', (event) => { globalThis.got = event.detail; }); 'ok'");
    const describe = "[got instanceof CSSStyleProperties, Object.getPrototypeOf(got) === CSSStyleProperties.prototype, got.color].join()";
    const hand = "globalThis.cs = getComputedStyle(document.getElementById('t')); document.body.dispatchEvent(new CustomEvent('hand', { detail: cs })); 'ok'";
    for ([_]runtime.Context{ page.realm, world, other }) |from| {
        try fixture.ok(from, hand);
        for ([_]runtime.Context{ page.realm, world, other }) |to| {
            try fixture.expect(to, describe, "true,true,rgb(1, 2, 3)");
            try testing.expect(try isHeld(to, "got"));
        }
        // The world that made it is given the object itself.
        try fixture.expect(from, "String(got === cs)", "true");
        for ([_]runtime.Context{ page.realm, world, other }) |to| try fixture.ok(to, "delete globalThis.got; 'ok'");
    }
    // Inside another object it is a platform object no clone carries: the
    // whole value is null, as with one that has an instance.
    for ([_][]const u8{ "getComputedStyle(document.body)", "document.body.style" }) |inner| {
        var buffer: [128]u8 = undefined;
        try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer, "document.body.dispatchEvent(new CustomEvent('hand', {{ detail: {{ a: {s} }} }})); 'ok'", .{inner}));
        try fixture.expect(world, "String(got)", "null");
    }
}
