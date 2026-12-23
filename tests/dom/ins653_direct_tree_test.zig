//! What a direct writer of the tree asks before it writes, and that a no has done nothing (GitHub #653, lane ins653;
//! src/dom/mutation.zig insertDirectly and removeDirectly). The calls from script, and that the generic callback answers
//! what is left to it, are in tests/html/ins653_direct_tree_test.zig; here a node of every kind meets a parent of every kind,
//! in a document and out of it, with no engine. A Debug build runs every step the two left out and fails when one acts, so
//! each pair that is written holds the questions to all the steps there are.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const NodeBase = dom.NodeBase;
const Instance = real_nodes.Instance;
const mutation = dom.mutation;
const refcount = dom.refcount;
const baseOf = real_nodes.baseOf;
const str = real_nodes.str;

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

const Kind = struct { []const u8, []const u8 };

/// Each interface an HTML or SVG element's name chooses that has steps of its own, and some that have none.
const kinds = kinds: {
    const html = [_][]const u8{
        "a",    "area",     "audio",    "b",      "base",   "body",     "br",       "button", "canvas", "caption",  "col",
        "data", "del",      "details",  "dialog", "div",    "embed",    "fieldset", "form",   "frame",  "frameset", "h1",
        "head", "hr",       "iframe",   "img",    "input",  "label",    "legend",   "li",     "link",   "map",      "marquee",
        "menu", "meta",     "meter",    "object", "ol",     "optgroup", "option",   "output", "p",      "param",    "picture",
        "pre",  "progress", "q",        "script", "select", "slot",     "source",   "span",   "style",  "table",    "tbody",
        "td",   "template", "textarea", "time",   "title",  "tr",       "track",    "ul",     "video",  "x",
    };
    const svg = [_][]const u8{ "a", "circle", "feImage", "g", "image", "script", "set", "style", "svg", "text", "use" };
    var all: [html.len + svg.len]Kind = undefined;
    for (html, 0..) |name, i| all[i] = .{ html_namespace, name };
    for (svg, 0..) |name, i| all[html.len + i] = .{ svg_namespace, name };
    break :kinds all;
};

/// Kinds a page's own loops change, which have no step: each pair of them is a direct one.
fn isPlain(kind: Kind) bool {
    for ([_][]const u8{ "b", "div", "h1", "li", "ol", "p", "span", "td", "tr", "ul", "x", "circle", "g" }) |name| {
        if (std.mem.eql(u8, name, kind[1])) return true;
    }
    return false;
}

/// A node of a test, with one holder, as its wrapper is.
fn held(node: *Instance) *Instance {
    refcount.holderRef(baseOf(node));
    return node;
}

test "a leaf of every kind comes to a parent of every kind by the direct writer, and goes, or is left alone" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    _ = try interfaces.Node.call_appendChild(document, html);

    // One of each kind, and a Text and a Comment.
    var leaves: [kinds.len + 2]*Instance = undefined;
    for (kinds, 0..) |kind, i| leaves[i] = held(try interfaces.Document.call_createElementNS(document, str(kind[0]), str(kind[1]), .notPassed()));
    leaves[kinds.len] = held(try interfaces.Document.call_createTextNode(document, str("text")));
    leaves[kinds.len + 1] = held(try interfaces.Document.call_createComment(document, str("comment")));
    defer for (leaves) |leaf| refcount.holderDeref(baseOf(leaf));

    var written: usize = 0;
    for ([_]bool{ true, false }) |connected| for (kinds) |kind| {
        const parent = held(try interfaces.Document.call_createElementNS(document, str(kind[0]), str(kind[1]), .notPassed()));
        defer refcount.holderDeref(baseOf(parent));
        if (connected) _ = try interfaces.Node.call_appendChild(html, parent);
        defer if (connected) {
            _ = interfaces.Node.call_removeChild(html, parent) catch unreachable;
        };
        const parent_base = baseOf(parent);
        for (leaves, 0..) |leaf, i| {
            const node = baseOf(leaf);
            const before = refcount.treeVersion(document).?;
            const last = parent_base.lastChild();
            const plain = isPlain(kind) and (i >= kinds.len or isPlain(kinds[i]));
            mutation.insertDirectly(node, parent_base, null) catch {
                try testing.expect(!plain);
                // Nothing was done.
                try testing.expect(node.parent_node == null and !node.is_connected);
                try testing.expectEqual(last, parent_base.lastChild());
                try testing.expectEqual(before, refcount.treeVersion(document).?);
                continue;
            };
            written += 1;
            try testing.expectEqual(@as(?*NodeBase, parent_base), node.parent_node);
            try testing.expectEqual(@as(?*NodeBase, node), parent_base.lastChild());
            try testing.expectEqual(connected, node.is_connected);
            try testing.expectEqual(before + 1, refcount.treeVersion(document).?);
            mutation.removeDirectly(node, parent_base) catch {
                try testing.expect(!plain);
                try testing.expectEqual(@as(?*NodeBase, parent_base), node.parent_node);
                try testing.expectEqual(before + 1, refcount.treeVersion(document).?);
                _ = try interfaces.Node.call_removeChild(parent, leaf);
                continue;
            };
            try testing.expect(node.parent_node == null and !node.is_connected);
            try testing.expectEqual(last, parent_base.lastChild());
            try testing.expectEqual(before + 2, refcount.treeVersion(document).?);
        }
    };
    // Of all pairs, more than a third: most kinds have no step.
    try testing.expect(written * 3 > 2 * kinds.len * leaves.len);
}

/// Generic steps of the test's own, and how often they ran.
const Heard = struct {
    var quiet: usize = 0;
    var told: usize = 0;
    var came: usize = 0;
    var went: usize = 0;

    fn coming(_: *NodeBase) bool {
        came += 1;
        return true;
    }
    fn going(_: *NodeBase, _: ?*NodeBase) bool {
        went += 1;
        return true;
    }

    fn quietly(_: *NodeBase, _: mutation.ChildrenChange) bool {
        quiet += 1;
        return true;
    }
    fn telling(_: *NodeBase, _: mutation.ChildrenChange) bool {
        told += 1;
        return false;
    }
};

test "a generic step that tells nobody runs for a direct change, and any other makes it the generic one's" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = held(try nodes.element(document, "html"));
    defer refcount.holderDeref(baseOf(html));
    _ = try interfaces.Node.call_appendChild(document, html);
    const node = held(try nodes.element(document, "p"));
    defer refcount.holderDeref(baseOf(node));

    const registries = mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerChildrenChanged(.{ .run = &Heard.quietly, .filter = .{ .connected = true }, .tells_nobody = true });
    dom.node_steps.registerInsertion(.{ .run = &Heard.coming, .filter = .{ .elements = true, .connected = true }, .tells_nobody = true });
    dom.node_steps.registerRemoving(.{ .run = &Heard.going, .filter = .{ .elements = true, .connected = true }, .tells_nobody = true });
    Heard.quiet = 0;
    Heard.told = 0;
    Heard.came = 0;
    Heard.went = 0;
    try mutation.insertDirectly(baseOf(node), baseOf(html), null);
    try testing.expectEqual([3]usize{ 1, 0, 1 }, [3]usize{ Heard.came, Heard.went, Heard.quiet });
    try mutation.removeDirectly(baseOf(node), baseOf(html));
    try testing.expectEqual([3]usize{ 1, 1, 2 }, [3]usize{ Heard.came, Heard.went, Heard.quiet });

    // One more, that may tell somebody: for a parent it is for, nothing is done.
    dom.node_steps.registerChildrenChanged(.{ .run = &Heard.telling, .filter = .{ .connected = true } });
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(baseOf(node), baseOf(html), null));
    try testing.expect(baseOf(node).parent_node == null);
    try testing.expectEqual(@as(usize, 2), Heard.quiet);
    _ = try interfaces.Node.call_appendChild(html, node);
    try testing.expectError(error.AskGeneric, mutation.removeDirectly(baseOf(node), baseOf(html)));
    try testing.expectEqual(@as(?*NodeBase, baseOf(html)), baseOf(node).parent_node);
    try testing.expectEqual(@as(usize, 3), Heard.quiet);
    try testing.expectEqual(@as(usize, 1), Heard.told);
}

test "what is above its parent, or no child of it, is left alone; what has a child or a parent, or is in another document, is not" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    _ = try interfaces.Node.call_appendChild(document, html);
    const list = held(try nodes.element(document, "ul"));
    defer refcount.holderDeref(baseOf(list));
    _ = try interfaces.Node.call_appendChild(html, list);
    const item = held(try nodes.element(document, "li"));
    defer refcount.holderDeref(baseOf(item));
    const word = held(try interfaces.Document.call_createTextNode(document, str("word")));
    defer refcount.holderDeref(baseOf(word));

    const parent = baseOf(list);
    const node = baseOf(item);
    // Itself, the document, a Text, and before a node that is no child of the parent.
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(parent, parent, null));
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(node, baseOf(document), null));
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(node, baseOf(word), null));
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(node, parent, baseOf(html)));
    // No child of the parent.
    try testing.expectError(error.AskGeneric, mutation.removeDirectly(node, parent));

    // A node that has a parent goes from there first, and one that has children comes and goes with them.
    try mutation.insertDirectly(node, parent, null);
    try mutation.insertDirectly(node, parent, null);
    try testing.expect(parent.firstChild() == node and parent.lastChild() == node);
    const line = held(try nodes.element(document, "p"));
    defer refcount.holderDeref(baseOf(line));
    try mutation.insertDirectly(baseOf(line), node, null);
    try mutation.insertDirectly(baseOf(word), baseOf(line), null);
    // Under itself, by way of its child, and that where no document holds the two.
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(node, baseOf(line), null));
    try mutation.removeDirectly(node, parent);
    try testing.expect(!baseOf(word).is_connected and baseOf(word).parent_node == baseOf(line) and parent.firstChild() == null);
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(node, baseOf(line), null));
    try mutation.insertDirectly(node, parent, null);
    try testing.expect(baseOf(word).is_connected);
    // Out of the middle of it, to its parent's end.
    try mutation.insertDirectly(baseOf(line), parent, null);
    try testing.expect(node.firstChild() == null and parent.lastChild() == baseOf(line));
    try mutation.removeDirectly(baseOf(word), baseOf(line));
    try mutation.removeDirectly(baseOf(line), parent);
    try mutation.removeDirectly(node, parent);

    // Before each child of two, and between them.
    const other = held(try nodes.element(document, "li"));
    defer refcount.holderDeref(baseOf(other));
    try mutation.insertDirectly(node, parent, null);
    try mutation.insertDirectly(baseOf(other), parent, node);
    try mutation.insertDirectly(baseOf(word), parent, node);
    try testing.expectEqual(@as(?*NodeBase, baseOf(other)), parent.firstChild());
    try testing.expectEqual(@as(?*NodeBase, baseOf(word)), baseOf(other).next_sibling);
    try testing.expectEqual(@as(?*NodeBase, node), baseOf(word).next_sibling);
    try testing.expectEqual(@as(?*NodeBase, node), parent.lastChild());
    for ([_]*Instance{ word, other, item }) |child| try mutation.removeDirectly(baseOf(child), parent);
    try testing.expect(parent.firstChild() == null);

    // A tree of another document is adopted as it comes, and is in the books of its new one from then on.
    const elsewhere = try nodes.document();
    const foreign = held(try nodes.element(elsewhere, "li"));
    defer refcount.holderDeref(baseOf(foreign));
    const under = try interfaces.Document.call_createTextNode(elsewhere, str("under"));
    try mutation.insertDirectly(baseOf(under), baseOf(foreign), null);
    const old = refcount.documentCounts(elsewhere).?;
    const new = refcount.documentCounts(document).?;
    const before = .{ old.referencing_nodes, new.referencing_nodes, old.foreign_roots, new.foreign_roots, old.foreign_holds, new.foreign_holds };
    try mutation.insertDirectly(baseOf(foreign), parent, null);
    try testing.expect(baseOf(foreign).documentInstance() == document and baseOf(under).documentInstance() == document and baseOf(under).is_connected);
    try testing.expectEqual(.{ before[0] - 2, before[1] + 2, before[2] - 1, before[3], before[4] - 1, before[5] }, .{ old.referencing_nodes, new.referencing_nodes, old.foreign_roots, new.foreign_roots, old.foreign_holds, new.foreign_holds });
    // One that has a parent there goes from it by the generic insertion, and so does one with more to it than a word.
    const stays = held(try nodes.element(elsewhere, "ul"));
    defer refcount.holderDeref(baseOf(stays));
    const within = held(try nodes.element(elsewhere, "li"));
    defer refcount.holderDeref(baseOf(within));
    try mutation.insertDirectly(baseOf(within), baseOf(stays), null);
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(baseOf(within), parent, null));
    const pattern = held(try nodes.element(elsewhere, "template"));
    defer refcount.holderDeref(baseOf(pattern));
    try testing.expectError(error.AskGeneric, mutation.insertDirectly(baseOf(pattern), parent, null));
    try mutation.removeDirectly(baseOf(foreign), parent);

    // A tree that only the node that goes holds is torn down by the generic removal.
    const section = try nodes.element(document, "section");
    try mutation.insertDirectly(node, baseOf(section), null);
    refcount.releaseCreatorReference(baseOf(section));
    try testing.expect(!refcount.isHeld(baseOf(section)));
    try testing.expectError(error.AskGeneric, mutation.removeDirectly(node, baseOf(section)));
    try testing.expectEqual(@as(?*NodeBase, baseOf(section)), node.parent_node);
}
