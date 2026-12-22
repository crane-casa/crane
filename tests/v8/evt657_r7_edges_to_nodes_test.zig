//! An edge that keeps a node says why (engine.TracedSlot.to_node; GitHub
//! #785).
//!
//! An object that keeps a node for script holds it by a counted hold it names
//! to the collector. A private property to the node's wrapper stays only where
//! the node keeps the object itself, so that a count back would be a cycle,
//! and where it is written once. In Debug the engine protocol panics at an
//! edge to a node whose slot gives no reason, which every test of an object
//! that keeps one runs through; `zig build lint-traced-edges` counts the slots
//! that give one.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const fixture = @import("evt657_page.zig");

test "evt657 r7: a slot admits a node only where it says why, and any other object always" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, "globalThis.element = document.createElement('p'); globalThis.text = document.createTextNode('t'); globalThis.other = new Headers(); 'ok'");
    const other = try fixture.platformObject(page.realm, "other");
    for ([_][]const u8{ "element", "text" }) |name| {
        const node = try fixture.platformObject(page.realm, name);
        try testing.expect(!(engine.TracedSlot{ .name = "kept" }).admits(node));
        try testing.expect((engine.TracedSlot{ .name = "kept", .to_node = .kept_by_the_node }).admits(node));
        try testing.expect((engine.TracedSlot{ .name = "kept", .to_node = .written_once }).admits(node));
    }
    try testing.expect((engine.TracedSlot{ .name = "kept" }).admits(other));
    try testing.expect((engine.TracedSlot{ .name = "kept", .to_node = .written_once }).admits(other));
}

test "evt657 r7: every object a node keeps itself, and every edge to a node written once, says so" {
    var page = try fixture.Page.make();
    defer page.end();
    // Each makes the object, which draws its edge to the node.
    inline for (.{
        "document.createElement('p').attachShadow({ mode: 'open' }).host.localName",
        "(() => { const p = document.createElement('p'); p.id = 'p'; return p.getAttributeNode('id').ownerElement.localName; })()",
        "(() => { const input = document.createElement('input'); return input.validity.valid && 'p'; })()",
        "document.createElement('track').track.kind && 'p'",
        "(() => { const p = document.createElement('p'); return new KeyframeEffect(p, null).target.localName; })()",
        "(() => { const canvas = document.createElement('canvas'); return canvas.getContext('2d').canvas === canvas && 'p'; })()",
    }) |source| {
        errdefer std.debug.print("of {s}\n", .{source});
        try fixture.expect(page.realm, source, "p");
    }
}
