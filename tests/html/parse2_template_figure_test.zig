//! Lane parse2: a template's contents that are freed with their template are
//! freed once in the books too.
//!
//! The contents were made a tree of their own first (dom.refcount.hostGone) -
//! garbage, so queued with their bytes decided dead - and freed by the
//! template's teardown right after. The bytes left the DOM memory figure
//! (runtime.BrowserScope.dom_memory) twice and came back once, at the end of an
//! item that named a freed tree. Where the figure had nothing left to give, at
//! a page's end, the second subtraction stopped at zero and the contents' bytes
//! stayed in the figure for good.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const give_up = @import("give_up");

const DeferredTeardown = runtime.gc.DeferredTeardown;

/// Turns of the event loop until every queued tree is freed.
fn turnUntilFreed(page: h.Page) !void {
    const deadline = give_up.Deadline.default();
    _ = try page.browser.runEventLoopBlocking(20);
    while (!page.browser.agent_host.deferred_teardown.isEmpty()) {
        if (deadline.expired()) return error.TestConditionNeverCame;
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

fn instanceOf(node: *dom.NodeBase) !*runtime.Instance {
    return @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return error.NotANode));
}

fn dropped(comptime read_by_script: bool) !void {
    const page = try h.Page.open();
    defer page.close();
    const templates = 10;
    try page.run("globalThis.host = document.createElement('div'); host.innerHTML = '<section>' + '<template><p>a</p><p>b<template><i>c</i></template></p></template>'.repeat(10) + '</section>';");
    if (read_by_script) try page.run("for (let t = host.firstChild.firstChild; t; t = t.nextSibling) if (!t.content.lastChild.lastChild.content.firstChild) throw new Error();");
    const host = try page.node("host");
    const section = host.firstChild() orelse return error.NoChild;
    // Only a native hold keeps the section.
    dom.refcount.holderRef(section);
    {
        errdefer dom.refcount.holderDeref(section);
        try page.run("host.innerHTML = '';");
        try page.collect();
        try turnUntilFreed(page);
    }
    const memory = &page.browser.scope.dom_memory;
    const queue = &page.browser.agent_host.deferred_teardown;
    const books = dom.refcount_teardown.booksOf(host) orelse return error.NoAgent;
    try testing.expectEqual(@as(usize, 0), memory.dying);

    // What goes: the section's own tree, and each template's contents - the nested one's too.
    const tree = dom.tree_teardown.measureUpTo(section, DeferredTeardown.high_water);
    try testing.expectEqual(@as(usize, 1 + templates), tree.nodes);
    var contents_bytes: usize = 0;
    var contents_nodes: usize = 0;
    var template = section.firstChild();
    while (template) |at| : (template = at.next_sibling) {
        const contents = try contentsOf(at);
        const outer = dom.tree_teardown.measureUpTo(contents, DeferredTeardown.high_water);
        const nested = dom.tree_teardown.measureUpTo(try contentsOf(contents.lastChild().?.lastChild().?), DeferredTeardown.high_water);
        contents_nodes += outer.nodes + nested.nodes;
        contents_bytes += outer.bytes + nested.bytes;
    }
    try testing.expectEqual(@as(usize, templates * (6 + 3)), contents_nodes);

    const alive = memory.live;
    const queued = books.queued;
    const live_nodes = dom.instance_bridge.entryCount(page.browser.scope);
    // Nothing else holds it: what it drops now is garbage.
    try testing.expectEqual(@as(u32, 1), section.subtree_holds);
    dom.refcount.holderDeref(section);
    while (!queue.isEmpty()) {
        _ = queue.runSlice(DeferredTeardown.slice_budget);
        // Never less than what is left: nothing is taken twice, at no moment.
        try testing.expect(memory.held() >= alive - tree.bytes - contents_bytes);
    }
    try testing.expectEqual(live_nodes - tree.nodes - contents_nodes, dom.instance_bridge.entryCount(page.browser.scope));
    // One garbage tree: the contents went with their templates.
    try testing.expectEqual(queued + 1, books.queued);
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive - tree.bytes - contents_bytes, memory.live);
}

fn droppedAfterScriptReadThem() !void {
    try dropped(true);
}

fn contentsOf(template: *dom.NodeBase) !*dom.NodeBase {
    const contents = dom.template_contents.contentOf(try instanceOf(template)) orelse return error.NoContents;
    return dom.instance_bridge.getNodeBase(contents) orelse error.NotANode;
}

test "parse2: a dropped template's contents are freed with it, queued as no tree of their own, and leave the figure once" {
    try h.onFreshThread(droppedAfterScriptReadThem);
}

/// A template dropped while `keeps` (a script expression) or, without one, a native hold on a node
/// inside holds its contents: they and it are one host-including tree, so both stay, and go once.
fn heldContentsLeaveOnce(comptime keeps: []const u8) !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.host = document.createElement('div'); host.innerHTML = '<template><p>a</p><p>b</p></template>'; globalThis.t = host.firstChild;");
    const template = try page.node("t");
    const contents = try contentsOf(template);
    const kept = contents.lastChild().?;
    if (keeps.len != 0) try page.run("globalThis.kept = " ++ keeps ++ ";") else dom.refcount.holderRef(kept);
    const instances = [2]*runtime.Instance{ try instanceOf(template), try instanceOf(contents) };
    const generations = [2]u64{ runtime.SlabAllocator.generationOf(instances[0]), runtime.SlabAllocator.generationOf(instances[1]) };

    const memory = &page.browser.scope.dom_memory;
    const books = dom.refcount_teardown.booksOf(contents) orelse return error.NoAgent;
    const live_nodes = dom.instance_bridge.entryCount(page.browser.scope);
    try page.run("globalThis.t = null; host.innerHTML = '';");
    try page.collect();
    try turnUntilFreed(page);
    try testing.expect(template.parent_node == null);
    for (instances, generations) |instance, generation| try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(instance));
    try testing.expectEqual(live_nodes, dom.instance_bridge.entryCount(page.browser.scope));
    try testing.expectEqual(@as(usize, 0), memory.dying);

    const tree = dom.tree_teardown.measureUpTo(template, DeferredTeardown.high_water);
    const inside = dom.tree_teardown.measureUpTo(contents, DeferredTeardown.high_water);
    try testing.expectEqual([2]usize{ 1, 5 }, [2]usize{ tree.nodes, inside.nodes });
    const alive = memory.live;
    const queued = books.queued;
    if (keeps.len != 0) try page.run("globalThis.kept = null;") else dom.refcount.holderDeref(kept);
    try page.collect();
    try turnUntilFreed(page);
    for (instances, generations) |instance, generation| try testing.expect(runtime.SlabAllocator.generationOf(instance) != generation);
    try testing.expectEqual(live_nodes - 6, dom.instance_bridge.entryCount(page.browser.scope));
    // The last reference of a dead wrapper takes the tree with it, contents and all (GitHub #963); a native hold's queues it.
    try testing.expectEqual(queued + @intFromBool(keeps.len == 0), books.queued);
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive - tree.bytes - inside.bytes, memory.live);
}

fn heldByScript() !void {
    try heldContentsLeaveOnce("t.content");
    try heldContentsLeaveOnce("t.content.lastChild");
}

test "parse2: contents that script still holds outlive the drop of their template, and leave the figure once when they go" {
    try h.onFreshThread(heldByScript);
}

fn heldNatively() !void {
    try heldContentsLeaveOnce("");
}

test "parse2: contents only a native holder holds outlive the drop of their template too, and leave the figure once when they go" {
    try h.onFreshThread(heldNatively);
}

fn repeat(comptime text: []const u8, comptime times: usize) []const u8 {
    comptime {
        var all: []const u8 = "";
        for (0..times) |_| all = all ++ text;
        return all;
    }
}

/// The figure once three pages of `html`, one after the other in a Browser of their own, have ended.
fn heldAfterPagesOf(html: []const u8) !usize {
    const page = try h.Page.open();
    defer page.close();
    const memory = &page.browser.scope.dom_memory;
    for (0..3) |_| {
        const current = page.browser.current_context orelse return error.NoPage;
        try current.loadHTML(html, .{ .base_url = "about:blank" });
        try page.browser.navigate("about:blank", .window);
        try page.collect();
        try turnUntilFreed(page);
        try testing.expectEqual(@as(usize, 0), memory.dying);
    }
    return memory.held();
}

fn pagesLeaveNothing() !void {
    const templates = comptime repeat("<template><div><span>a</span></div><p>b</p></template>", 30);
    try testing.expectEqual(try heldAfterPagesOf("<!doctype html><body></body>"), try heldAfterPagesOf("<!doctype html><body>" ++ templates ++ "</body>"));
}

test "parse2: ended pages leave none of their template contents' bytes in the figure" {
    try h.onFreshThread(pagesLeaveNothing);
}

fn droppedUntouched() !void {
    try dropped(false);
}

test "parse2: templates that no script touched go with the tree they were parsed into, and their contents with them" {
    try h.onFreshThread(droppedUntouched);
}

/// The Browser's live objects that some script's wrapper was ever made for.
fn wrappedObjects(page: h.Page) usize {
    var wrapped: usize = 0;
    var it = page.browser.scope.slab.iterateLive();
    while (it.next()) |instance| wrapped += @intFromBool(runtime.instance_lifecycle.wasWrapped(instance));
    return wrapped;
}

fn parsedUnwrapped() !void {
    const page = try h.Page.open();
    defer page.close();
    // The document keeps the owner document of its templates' contents from its own wrapper: made with the first.
    try page.run("globalThis.host = document.createElement('div'); host.innerHTML = '<template></template>';");
    const before = wrappedObjects(page);
    try page.run("host.innerHTML = '<template><p>a</p></template>'.repeat(100);");
    try testing.expectEqual(before, wrappedObjects(page));
    const template = (try page.node("host")).firstChild() orelse return error.NoChild;
    try testing.expect(!runtime.instance_lifecycle.wasWrapped(try instanceOf(try contentsOf(template))));
    try testing.expectEqual(@as(u32, 0), template.subtree_holds);
}

test "parse2: parsing templates makes no wrapper" {
    try h.onFreshThread(parsedUnwrapped);
}

fn identity() !void {
    // What script keeps, and what it still reaches from there with the marks it left.
    const Case = struct { keeps: []const u8, reaches: []const u8 };
    const cases = [_]Case{
        // A node of the main tree above the template.
        .{ .keeps = "host", .reaches = "const t = kept.firstChild; ok(t.content, 1); ok(t.content.ownerDocument, 2); ok(t.content.firstChild, 3); if (weak.get(t.content) !== 'v') throw new Error('the WeakMap lost its key');" },
        .{ .keeps = "t.content", .reaches = "ok(kept, 1); ok(kept.ownerDocument, 2); ok(kept.firstChild, 3); if (weak.get(kept) !== 'v') throw new Error('the WeakMap lost its key');" },
        .{ .keeps = "t.content.firstChild", .reaches = "ok(kept.parentNode, 1); ok(kept.getRootNode(), 1); ok(kept.ownerDocument, 2); ok(kept, 3); if (weak.get(kept.parentNode) !== 'v') throw new Error('the WeakMap lost its key');" },
        .{ .keeps = "t.content.ownerDocument", .reaches = "ok(kept, 2);" },
    };
    inline for (.{ "", "globalThis.other = document.implementation.createHTMLDocument(''); other.adoptNode(host); if (host.firstChild.content.ownerDocument.defaultView !== null) throw new Error();" }) |adoption| {
        inline for (cases) |case| {
            const page = try h.Page.open();
            defer page.close();
            try page.run("globalThis.weak = new WeakMap(); globalThis.host = document.createElement('div'); host.innerHTML = '<template><p>a</p></template>';");
            try page.run(adoption);
            try page.run("globalThis.t = host.firstChild; t.content.mark = 1; t.content.ownerDocument.mark = 2; t.content.firstChild.mark = 3; weak.set(t.content, 'v'); globalThis.kept = " ++ case.keeps ++ "; globalThis.host = globalThis.t = null; globalThis.other = null;");
            for (0..2) |_| {
                try page.collect();
                try turnUntilFreed(page);
            }
            try page.run("(() => { const ok = (node, mark) => { if (node.mark !== mark) throw new Error('a wrapper was collected: ' + mark); }; " ++ case.reaches ++ " })();");
        }
    }
}

test "parse2: a template's contents and their owner document keep their identity, expandos and WeakMap entries while script holds one node of either tree" {
    try h.onFreshThread(identity);
}
