//! ins653 D17 (GitHub #653, [ruling ins653-30]): `style_resources_seen`, set where a document's
//! style resources get their state (StyleEngine.ensureResourceState), gates the children changed step
//! that makes their selection stale. In a document an engine shows, with the Debug audit off: a
//! missing bit fails here by the step it lost. That the document is marked at all, and what it starts
//! with: tests/dom/ins653_document_facts_test.zig.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn childrenChangeStales() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const document = page.browser.current_context.?.document_instance.?;
    const body = (try interfaces.Document.get_body(document)) orelse return error.NoBody;

    const engine = dom.style.hooks.engineOf(document) orelse return error.NoStyleEngine;
    const state = try engine.ensureResourceState(document);
    state.css_interested = true;
    // No task runs from here on: nothing but the step sets `pending`, and nothing takes it.
    state.pending = false;
    const child = try interfaces.Document.call_createElement(document, runtime.DOMString.initInterned("p"), .notPassed());
    _ = try interfaces.Node.call_appendChild(body, child);
    try std.testing.expect(state.pending);
    state.pending = false;
    _ = try interfaces.Node.call_removeChild(body, child);
    try std.testing.expect(state.pending);
}

test "a children change makes the selection of a document's style resources stale" {
    try helpers.onFreshThread(childrenChangeStales);
}
