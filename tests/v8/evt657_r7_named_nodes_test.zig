//! An object that names one node for its life - the submitter of a
//! SubmitEvent, the source of a CommandEvent and a ToggleEvent, the target of
//! a Touch and of a KeyframeEffect, the element of its ElementInternals and
//! its custom states, the document of a Selection - holds it by a counted
//! hold, and writes nothing on its wrapper for it (GitHub #785, after
//! evt657_r7_held_nodes_test.zig; a NavigateEvent's source element:
//! tests/html/refcount_event_holds_test.zig). An Attr and a control's validity
//! keep their element by an edge still: the element keeps them
//! (tests/html/evt657_r7_untouched_owner_test.zig).
//!
//! Where script can read the node back, the object names it to the collector
//! too: it comes back with its own wrapper and the page's property on it.
//! Where script cannot, the count alone keeps it, and what the object answers
//! from it goes on.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// As evt657_r7_held_nodes_test.zig's.
fn collect(page: *fixture.Page) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    ffi.v8_test_Isolate_MinorGC(isolate, 4);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
}

fn expectNoEdge(page: *fixture.Page, owner: []const u8, slot: engine.TracedSlot) !void {
    const edge = engine.tracedValue(try fixture.platformObject(page.realm, owner), slot) orelse return;
    edge.release();
    std.debug.print("{s} keeps its {s} by a private property\n", .{ owner, slot.name });
    return error.EdgeDrawn;
}

const setup =
    \\globalThis.weak = {};
    \\globalThis.made = (name) => {
    \\  const root = document.createElement('section');
    \\  root.innerHTML = '<i></i><button></button>';
    \\  root.lastChild.page = name;
    \\  weak.node = new WeakRef(root.lastChild);
    \\  return root.lastChild;
    \\};
    \\'ok'
;

test "evt657 r7: an event that names an element and a touch keep it, its wrapper and the page's property on it, and draw no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    inline for (.{
        .{ "new SubmitEvent('x', { submitter: made('submitter') })", "submitter" },
        .{ "new CommandEvent('x', { source: made('source') })", "source" },
        .{ "new ToggleEvent('x', { source: made('source') })", "source" },
        .{ "new Touch({ identifier: 1, target: made('target') })", "target" },
    }) |case| {
        errdefer std.debug.print("of {s}\n", .{case[0]});
        try fixture.ok(page.realm, "globalThis.holder = " ++ case[0] ++ "; 'ok'");
        try expectNoEdge(&page, "holder", .{ .name = case[1] });
        collect(&page);
        try fixture.expect(page.realm, "[holder." ++ case[1] ++ ".page, holder." ++ case[1] ++ " === weak.node.deref(), holder." ++ case[1] ++ ".parentNode.localName].join(' ')", case[1] ++ " true section");
        try fixture.ok(page.realm, "globalThis.holder = null; 'ok'");
        collect(&page);
        try fixture.expect(page.realm, "String(weak.node.deref())", "undefined");
    }
}

test "evt657 r7: a keyframe effect keeps its target, lets a replaced one go, and draws no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    try fixture.ok(page.realm, "globalThis.effect = new KeyframeEffect(made('first'), null); 'ok'");
    try expectNoEdge(&page, "effect", .{ .name = "KeyframeEffect:target" });
    collect(&page);
    try fixture.expect(page.realm, "[effect.target.page, effect.target === weak.node.deref()].join(' ')", "first true");
    try fixture.ok(page.realm, "globalThis.first = weak.node; effect.target = made('second'); 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[effect.target.page, String(first.deref())].join(' ')", "second undefined");
    try fixture.ok(page.realm, "effect.target = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[String(effect.target), String(weak.node.deref())].join(' ')", "null undefined");
}

test "evt657 r7: an Attr taken off its element lets it go, and a selection draws no edge to its document" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    try fixture.ok(page.realm,
        \\{
        \\  const node = made('attr');
        \\  node.setAttribute('title', 'x');
        \\  globalThis.attribute = node.removeAttributeNode(node.getAttributeNode('title'));
        \\}
        \\globalThis.selection = document.getSelection();
        \\selection.collapse(document.body, 0);
        \\'ok'
    );
    try expectNoEdge(&page, "selection", .{ .name = "document" });
    collect(&page);
    try fixture.expect(page.realm, "[attribute.value, String(attribute.ownerElement), String(weak.node.deref()), selection.anchorNode === document.body].join(' ')", "x null undefined true");
}

test "evt657 r7: an event the user agent makes keeps the element's wrapper before script hears the event" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    try fixture.ok(page.realm, "globalThis.gone = made('submitter'); globalThis.body = document.body; body.addEventListener('submit', (event) => { globalThis.kept = event; }); 'ok'");
    const event = try interfaces.SubmitEvent.call_constructor(page.realm, runtime.DOMString.initInterned("submit"), .passed(.{
        .base = .{},
        .submitter = try fixture.platformObject(page.realm, "gone"),
    }));
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    try fixture.dropGlobal(page.realm, "gone");
    collect(&page);
    _ = try @import("dom").fire_event.dispatchTrusted(try fixture.platformObject(page.realm, "body"), event);
    try fixture.expect(page.realm, "[kept.submitter.page, kept.submitter === weak.node.deref()].join(' ')", "submitter true");
}

test "evt657 r7: a control's validity answers after the control is gone from script, and the two go together" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, setup);
    try fixture.ok(page.realm,
        \\{
        \\  const input = document.createElement('input');
        \\  input.required = true;
        \\  weak.input = new WeakRef(input);
        \\  globalThis.validity = input.validity;
        \\}
        \\'ok'
    );
    collect(&page);
    try fixture.expect(page.realm, "[validity.valueMissing, validity.valid].join(' ')", "true false");
    try fixture.ok(page.realm, "globalThis.validity = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "String(weak.input.deref())", "undefined");
}
