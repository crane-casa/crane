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

/// With the Debug audit on, as in every run of a page: the step for documents that have style resources is skipped at the
/// change that brings the first one, and the style element's own step has made the selection stale by then.
fn firstResourceOfAStyle() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    const seen = dom.instance_bridge.getNodeBase(document).?.documentBits();
    try std.testing.expect(!seen.style_resources_seen);
    try page.run("document.head.appendChild(document.createElement('style')).textContent = 'b { background-image: url(data:,) }'");
    try std.testing.expect(seen.style_resources_seen);
    const engine = dom.style.hooks.engineOf(document) orelse return error.NoStyleEngine;
    const state = engine.resourceState() orelse return error.NoResourceState;
    try std.testing.expect(state.pending);
    // And the ways a parser and the other setters bring one.
    try page.run(
        \\document.body.insertAdjacentHTML('beforeend', '<style>i { background-image: url(data:,) }</style>');
        \\document.querySelector('style').append('u { background-image: url(data:,) }');
        \\document.querySelector('style').replaceChildren('s { background-image: url(data:,) }');
    );
}

test "a style element's first url() is no step the audit finds skipped" {
    try helpers.onFreshThread(firstResourceOfAStyle);
}

/// Steps for the documents that have style resources, one of each phase, and how often each was called.
const Heard = struct {
    var before: usize = 0;
    var after: usize = 0;

    fn beforeKind(_: *dom.NodeBase, _: dom.mutation.ChildrenChange) bool {
        before += 1;
        return false;
    }

    fn afterKind(_: *dom.NodeBase, _: dom.mutation.ChildrenChange) bool {
        after += 1;
        return false;
    }
};

/// What an element's own step gives the document is there for the steps after it, in the same change.
fn laterPhaseHearsIt() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerChildrenChanged(.{ .run = &Heard.beforeKind, .filter = .{ .style_resources_seen = true }, .phase = .before_kind });
    dom.node_steps.registerChildrenChanged(.{ .run = &Heard.afterKind, .filter = .{ .style_resources_seen = true }, .phase = .after_kind });
    Heard.before = 0;
    Heard.after = 0;
    try page.run("globalThis.sheet = document.head.appendChild(document.createElement('style')); sheet.textContent = 'b { color: red }'");
    try std.testing.expectEqual(@as(usize, 0), Heard.before);
    try std.testing.expectEqual(@as(usize, 0), Heard.after);
    try page.run("sheet.textContent = 'b { background-image: url(data:,) }'");
    try std.testing.expectEqual(@as(usize, 0), Heard.before);
    try std.testing.expectEqual(@as(usize, 1), Heard.after);
    try page.run("document.body.append('x')");
    try std.testing.expectEqual(@as(usize, 1), Heard.before);
    try std.testing.expectEqual(@as(usize, 2), Heard.after);
}

test "a step after the element's own is chosen by what the document has then" {
    try helpers.onFreshThread(laterPhaseHearsIt);
}
