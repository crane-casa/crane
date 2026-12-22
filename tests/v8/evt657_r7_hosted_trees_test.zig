//! A shadow root and its host, a template and its contents and the document
//! that owns them, are one tree to the collector, which its walk names from
//! any wrapped node of it (dom.wrapper_tracing): none of them writes a
//! private property on another's wrapper to be kept (GitHub #785).
//!
//! Each pair drew an edge both ways, at 4,500 instructions an edge, and an
//! edge wraps what it names: a page's parser wrapped the host and the shadow
//! root of every declarative shadow root it met, for nobody. What script can
//! see stays: either end keeps the other, with its own wrapper and the page's
//! property on it, and both go once script holds neither.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const dom = @import("dom");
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

test "evt657 r7: a shadow root and its host keep each other, and draw no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.weak = {};
        \\globalThis.host = document.createElement('div');
        \\globalThis.shadow = host.attachShadow({ mode: 'open' });
        \\host.page = 'host'; shadow.page = 'shadow';
        \\weak.host = new WeakRef(host); weak.shadow = new WeakRef(shadow);
        \\'ok'
    );
    try expectNoEdge(&page, "host", .{ .name = "shadowRoot" });
    try expectNoEdge(&page, "shadow", .{ .name = "host" });
    // The shadow root alone is held.
    try fixture.ok(page.realm, "globalThis.host = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[shadow.host.page, shadow.host === weak.host.deref()].join(' ')", "host true");
    // The host alone.
    try fixture.ok(page.realm, "globalThis.host = shadow.host; globalThis.shadow = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[host.shadowRoot.page, host.shadowRoot === weak.shadow.deref()].join(' ')", "shadow true");
    // A node of the shadow tree alone.
    try fixture.ok(page.realm, "globalThis.inner = host.shadowRoot.appendChild(document.createElement('i')); globalThis.host = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[inner.getRootNode().page, inner.getRootNode({ composed: true }).page].join(' ')", "shadow host");
    try fixture.ok(page.realm, "globalThis.inner = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[weak.host, weak.shadow].map((ref) => String(ref.deref())).join(' ')", "undefined undefined");
}

test "evt657 r7: a closed shadow root's host is there for whoever holds the root" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.shadow = document.createElement('div').attachShadow({ mode: 'closed' });
        \\shadow.host.page = 'host';
        \\'ok'
    );
    collect(&page);
    try fixture.expect(page.realm, "[shadow.host.page, String(shadow.host.shadowRoot)].join(' ')", "host null");
}

test "evt657 r7: a template, its contents and their document keep each other, and draw no edge" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.weak = {};
        \\globalThis.template = document.createElement('template');
        \\template.innerHTML = '<b></b>';
        \\template.page = 'template';
        \\globalThis.content = template.content; content.page = 'content';
        \\globalThis.owner = content.ownerDocument; owner.page = 'owner';
        \\weak.content = new WeakRef(content); weak.owner = new WeakRef(owner);
        \\'ok'
    );
    try expectNoEdge(&page, "template", .{ .name = "content" });
    try expectNoEdge(&page, "content", .{ .name = "template owner document" });
    try expectNoEdge(&page, "document", .{ .name = "template owner document" });
    // The template alone.
    try fixture.ok(page.realm, "globalThis.content = globalThis.owner = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[template.content.page, template.content.firstChild.localName, template.content === weak.content.deref(), template.content.ownerDocument.page].join(' ')", "content b true owner");
    // Its contents alone: they keep their document.
    try fixture.ok(page.realm, "globalThis.content = template.content; globalThis.template = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[content.page, content.ownerDocument.page, content.ownerDocument === weak.owner.deref(), content.firstChild.localName].join(' ')", "content owner true b");
    // Neither: the page's document keeps the owner of its templates' contents.
    try fixture.ok(page.realm, "globalThis.content = null; 'ok'");
    collect(&page);
    try fixture.expect(page.realm, "[String(weak.content.deref()), document.createElement('template').content.ownerDocument.page].join(' ')", "undefined owner");
}

test "evt657 r7: the parser wraps neither a shadow root nor its host, neither a template nor its contents" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.body = document.body;
        \\body.setHTMLUnsafe('<p><template shadowrootmode=open><i></i></template></p><template><b></b></template>');
        \\'ok'
    );
    const body = dom.instance_bridge.getNodeBase(try fixture.platformObject(page.realm, "body")) orelse return error.NotANode;
    const host = body.firstChild().?.registeredInstance().?;
    const shadow = dom.shadow_hosts.rootForHost(host) orelse return error.NoShadowRoot;
    try testing.expect(!engine.hasWrapper(host) and !engine.hasWrapper(shadow));
    const template = body.firstChild().?.next_sibling.?.registeredInstance().?;
    const content = dom.template_contents.contentOf(template) orelse return error.NoContents;
    const content_base = dom.instance_bridge.getNodeBase(content) orelse return error.NotANode;
    const owner = content_base.getNodeDocument().?.registeredInstance().?;
    try testing.expect(!engine.hasWrapper(template) and !engine.hasWrapper(content) and !engine.hasWrapper(owner));
    collect(&page);
    try fixture.expect(page.realm, "[body.firstChild.shadowRoot.firstChild.localName, body.lastChild.content.firstChild.localName].join(' ')", "i b");
}
