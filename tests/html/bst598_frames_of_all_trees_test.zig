//! Lane bst598 (GitHub #1121): the frames of a document are found from their containers, and not by a walk over the document.
//!
//! Each `<style>` element has a load event, and at the end of each the document's frames are asked whether they waited for a sheet (HTML 4.2.7;
//! html.style_sheet_loading `blockingMayHaveEnded`). For that every node of every tree of the document was visited until all containers were found: on a news
//! site's page of 3,607 shadow trees, with a style element in each and its frames near the end, 87 percent of the thread's time while it loads, and a client
//! waited up to 24 seconds for an answer. (window.length finds its frames from the containers since #119.)
//!
//! - Counted: what it takes beside 5,000 elements.
//! - Guarded: the frames, and their order, are those of the walk, whatever tree they are in and wherever they are moved.
const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn documentOf(page: helpers.Page) !*runtime.Instance {
    return page.browser.current_context.?.document_instance orelse error.NoDocument;
}

/// In a buffer of its own: the leak-checking allocator takes a stack trace of each allocation, for which a thread-checked build on macOS reads the
/// program's unwind tables, four million instructions a call and nothing of the search.
fn find(document: *runtime.Instance) void {
    var buffer: [1024]u8 = undefined;
    var room: std.heap.FixedBufferAllocator = .init(&buffer);
    var found = dom.navigables.childNavigablesInAllTreesOf(document, room.allocator());
    std.debug.assert(found.items.len == 2);
    found.deinit(room.allocator());
}

fn besideManyElements() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\for (let i = 0; i < 500; i++) document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open' }).innerHTML = '<p>a</p><p>b</p><p>c</p><section><b>d</b><b>e</b><b>f</b><b>g</b></section>';
        \\for (let i = 0; i < 2; i++) document.body.append(document.createElement('iframe'));
    );
    const document = try documentOf(page);
    {
        var found = dom.navigables.childNavigablesInAllTreesOf(document, a);
        defer found.deinit(a);
        try std.testing.expectEqual(@as(usize, 2), found.items.len);
    }
    const count = try instruction_count.perCall(10, 5, find, .{document});
    if (count > instruction_count.budget(40_000)) std.debug.print("{d} instructions to find 2 frames beside 5,000 elements\n", .{count});
    try std.testing.expect(count <= instruction_count.budget(40_000));
}

test "a document's frames are found for a few instructions each, however many elements stand before them" {
    try helpers.onFreshThread(besideManyElements);
}

/// The names of the frames that are found, in their order.
fn names(page: helpers.Page) ![]u8 {
    var found = dom.navigables.childNavigablesInAllTreesOf(try documentOf(page), a);
    defer found.deinit(a);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    for (found.items) |child| try out.print(a, "{s} ", .{dom.element_data.of(child.container).?.findValue(null, "id") orelse "-"});
    return out.toOwnedSlice(a);
}

fn eachPlace() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<iframe id="first"></iframe><div id="host"><iframe id="light"></iframe></div><p><b><iframe id="deep"></iframe></b></p><iframe id="last"></iframe>';
        \\const host = document.getElementById('host'); host.attachShadow({ mode: 'closed' }).innerHTML = '<section><iframe id="shadow"></iframe></section><slot></slot>';
        \\globalThis.frame = (id) => document.getElementById(id);
    );
    const Step = struct { script: []const u8, want: []const u8 };
    for ([_]Step{
        // A host's shadow tree comes before its children.
        .{ .script = "", .want = "first shadow light deep last " },
        // One that leaves the document, and one that is in a box that does.
        .{ .script = "globalThis.kept = frame('light'); kept.remove()", .want = "first shadow deep last " },
        .{ .script = "globalThis.box = document.querySelector('p'); box.remove()", .want = "first shadow last " },
        // Back in other places: the box before all, the frame into its shadow tree.
        .{ .script = "document.body.prepend(box)", .want = "deep first shadow last " },
        .{ .script = "box.attachShadow({ mode: 'open' }).append(kept)", .want = "light deep first shadow last " },
        // The container moved since, with the box around it, which keeps its frame's place in no list.
        .{ .script = "document.body.append(box)", .want = "first shadow last light deep " },
        .{ .script = "document.body.insertBefore(frame('last'), document.getElementById('host'))", .want = "first last shadow light deep " },
        .{ .script = "document.body.replaceChildren()", .want = "" },
    }) |step| {
        errdefer std.debug.print("{s}\n", .{step.script});
        try page.run(step.script);
        const got = try names(page);
        defer a.free(got);
        try std.testing.expectEqualStrings(step.want, got);
    }
}

test "a frame in a shadow tree, one that left the document and one that moved with its box are found where they are" {
    try helpers.onFreshThread(eachPlace);
}

/// The iframes in the document's trees, in shadow-including tree order.
fn walked(document: *runtime.Instance) !std.ArrayList(*dom.NodeBase) {
    var out: std.ArrayList(*dom.NodeBase) = .empty;
    errdefer out.deinit(a);
    var nodes: dom.tree_helpers.ShadowIncludingWalk = .init(dom.instance_bridge.getNodeBase(document) orelse return error.NoNode);
    while (nodes.next()) |node| if (node.node_type == dom.NodeBase.ELEMENT_NODE and std.mem.eql(u8, dom.element_data.ofElement(node).name.local_name, "iframe")) try out.append(a, node);
    return out;
}

/// `step()` puts a frame somewhere, moves a box or a frame, or takes one out: light and shadow trees in each other, siblings many and few.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const boxes = [document.body], frames = [];
    \\const put = (node) => { const into = one(boxes), at = next(into.childNodes.length + 1); try { into.insertBefore(node, into.childNodes[at] ?? null); } catch {} };
    \\for (let i = 0; i < 24; i++) { const box = document.createElement('div'); put(box); boxes.push(box); if (next(3) === 0) boxes.push(box.attachShadow({ mode: 'open' })); for (let j = next(4); j > 0; j--) box.append('text'); }
    \\globalThis.step = () => { const what = next(6); if (what < 2 && frames.length < 6) { const frame = document.createElement('iframe'); frames.push(frame); put(frame); } else if (what === 2 && frames.length) put(one(frames)); else if (what === 3 && frames.length) one(frames).remove();
    \\  else { const box = one(boxes); if (box.host === undefined && box !== document.body) put(box); } }; }
;

fn asWalked() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1121);
    var most: usize = 0;
    for (0..3) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        const document = try documentOf(page);
        for (0..60) |step| {
            errdefer std.debug.print("step {d}\n", .{step});
            try page.run("step();");
            var want = try walked(document);
            defer want.deinit(a);
            var got = dom.navigables.childNavigablesInAllTreesOf(document, a);
            defer got.deinit(a);
            try std.testing.expectEqual(want.items.len, got.items.len);
            for (want.items, got.items) |node, child| try std.testing.expectEqual(node, dom.instance_bridge.getNodeBase(child.container).?);
            most = @max(most, want.items.len);
        }
    }
    try std.testing.expect(most >= 3);
}

test "a document's frames are those of a walk over all of its trees, in the same order" {
    try helpers.onFreshThread(asWalked);
}
