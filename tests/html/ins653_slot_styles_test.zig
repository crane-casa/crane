//! What a change of a slot's nodes makes stale among the styles is the same whichever way the styles hear of it (lane ins653,
//! GitHub #653): of each node by itself, as they do where the slot's nodes are its host's children of its name
//! (dom.style SlotChange), or of all of them in lists, as assign() tells them.
//!
//! Random walks over components (component_walk.js), each of which begins in the document, are taken in two pages, one of which
//! tells them by lists (dom.shadow_dom_algorithms styles_by_list). An odd seed's reads the color of a random element after each
//! step, which most often comes through a slot. After every few steps each page has to say the same of what script sees, of what
//! every element of its document keeps of its style - whether there is one, whether it is stale and as what, and where the next
//! update of the rendering would walk - and of how often every style of the document was keyed again.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const engine = h.engine;

const walk = @embedFile("component_walk.js");
const seeds = [_]u32{ 1, 653, 921, 77 };
/// Few steps a round, so that nothing that one of them made stale is read before it is compared.
const steps = 3;
const rounds = 60;

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// What script saw in a round.
fn roundOf(page: h.Page) ![]u8 {
    try page.run(std.fmt.comptimePrint("globalThis.said = walk.round({d});", .{steps}));
    return engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = "said" }, "", null, testing.allocator, .{ .report = ignore });
}

/// What the elements of the page's document keep of their styles, a word for each, in shadow-including tree order.
fn marksOf(page: h.Page, styles: *const dom.style.engine.StyleEngine, first_version: u64) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    try out.print(testing.allocator, "keyed again {d} times:", .{styles.slotVersion() - first_version});
    var nodes: dom.tree_helpers.ShadowIncludingWalk = .init(try page.node("document"));
    while (nodes.next()) |node| {
        if (node.node_type != dom.NodeBase.ELEMENT_NODE) continue;
        try out.print(testing.allocator, " {s}", .{dom.element_data.ofElement(node).name.local_name});
        const state = dom.style.element_style.existingOfNode(node) orelse continue;
        try out.print(testing.allocator, "[{s}{s}", .{ if (state.walk.subtree) "s" else "", if (state.walk.descendants) "d" else "" });
        if (state.cached) |cached| try out.appendSlice(testing.allocator, if (!cached.invalidated) "fresh" else if (cached.keep_serial) "stale alone" else "stale");
        for (state.pseudo.items) |pseudo| try out.appendSlice(testing.allocator, if (pseudo.cached.invalidated) "-" else "+");
        try out.append(testing.allocator, ']');
    }
    return out.toOwnedSlice(testing.allocator);
}

/// The walks of a page, one after another.
const Walks = struct {
    said: [seeds.len * rounds][]u8 = undefined,
    marks: [seeds.len * rounds][]u8 = undefined,
    kept: usize = 0,
    /// How often the styles heard of a change that did not make every one of them stale.
    heard: u64 = 0,

    fn deinit(self: *Walks) void {
        for (self.said[0..self.kept], self.marks[0..self.kept]) |said, marks| {
            testing.allocator.free(said);
            testing.allocator.free(marks);
        }
    }

    fn take(self: *Walks) !void {
        const page = try h.Page.open();
        defer page.close();
        try page.run(walk);
        // Rules of the document's own: with none, the styles have nothing that a slot could make stale.
        try page.run("document.head.appendChild(document.createElement('style')).textContent = 'section { color: rgb(9, 9, 9) } p > div { color: rgb(8, 8, 8) } #top ~ main { color: rgb(7, 7, 7) }'; getComputedStyle(document.body).color;");
        const styles = dom.style.engine.engineOf((try page.node("document")).instance()) orelse return error.NoStyleEngine;
        const version = styles.slotVersion();
        const heard = styles.dynamicStateChanges();
        for (seeds) |seed| {
            var buffer: [64]u8 = undefined;
            try page.run(try std.fmt.bufPrint(&buffer, "walk.begin({d}, {{ placed: true }});", .{seed}));
            for (0..rounds) |_| {
                const said = try roundOf(page);
                errdefer testing.allocator.free(said);
                self.marks[self.kept] = try marksOf(page, styles, version);
                self.said[self.kept] = said;
                self.kept += 1;
            }
            try page.run("walk.end();");
        }
        self.heard = styles.dynamicStateChanges() - heard;
    }
};

fn expectSame(seed: u32, round: usize, what: []const u8, lists: []const u8, each: []const u8) !void {
    if (std.mem.eql(u8, lists, each)) return;
    const at = std.mem.indexOfDiff(u8, lists, each).?;
    const from = at -| 200;
    std.debug.print("seed {d}, round {d}, {s}: told by lists\n{s}\nand each by itself\n{s}\n", .{ seed, round, what, lists[from..@min(lists.len, at + 200)], each[from..@min(each.len, at + 200)] });
    return error.TheTwoFormsDiffer;
}

fn compare() !void {
    var by_lists: Walks = .{};
    defer by_lists.deinit();
    {
        const lists = dom.shadow_dom_algorithms.styles_by_list.overrideForTest();
        defer lists.restore();
        try by_lists.take();
    }
    var by_node: Walks = .{};
    defer by_node.deinit();
    try by_node.take();
    for (0..seeds.len * rounds) |at| {
        const seed = seeds[at / rounds];
        try expectSame(seed, at % rounds, "what script sees", by_lists.said[at], by_node.said[at]);
        try expectSame(seed, at % rounds, "what the elements keep", by_lists.marks[at], by_node.marks[at]);
    }
    errdefer std.debug.print("the styles heard of {d} changes and of {d}; the last page: {s}\n", .{ by_lists.heard, by_node.heard, by_node.marks[by_node.kept - 1] });
    try testing.expect(by_node.heard >= 200);
    try testing.expectEqual(by_lists.heard, by_node.heard);
}

test "the styles that a slot's change makes stale are the same whether they hear of each node or of lists" {
    try h.onFreshThread(compare);
}
