//! What is between two boundary points of a tree, for the algorithms of a range that only read it (DOM 5.5; lane sel667, GitHub
//! #1063): the copies that `cloneContents()` makes where nobody is told of a copy, and the texts that the stringifier joins.
//!
//! The standard says it by children: the first and the last child of the common ancestor that is partly in the range, each with a range of
//! its own inside it, and between them the children that are wholly in it. In tree order that is one run of nodes, those that BEGIN
//! between the two points: the first is the child behind the start, or the next node where there is none, and the run ends before the
//! node that is found the same way behind the end. The last node of the run may be a text that the end is in. What is in the range and
//! began before it is the start node, and those of its ancestors that the end node is not below.
//!
//! Blink copies child by child, `cloneNode(true)` and `appendChild()` for each, and goes up the ancestors of the two points with a
//! copy of each (Range::ProcessContents, ProcessAncestorsAndTheirSiblings), as WebKit does (Range.cpp processContents,
//! processAncestorsAndTheirSiblings); Gecko walks the range with an iterator of subtrees and makes the parents that lack a copy as it
//! comes to them (nsRange::CloneContents, CloneParentsBetween). Blink's and Gecko's stringifiers go over a run of nodes too
//! (Range::toString, nsRange::ToString).
const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const invariant = @import("invariant");
const interfaces = @import("interfaces");
const infra = @import("infra");
const character_data = @import("character_data.zig");
const child_index = @import("child_index.zig");
const mutation = @import("mutation.zig");
const node_base = @import("node_base.zig");
const node_copy = @import("node_copy.zig");
const refcount = @import("refcount.zig");
const NodeBase = node_base.NodeBase;
const Data = character_data.Data;

/// What is between two boundary points: the start, which is not after the end, in one tree with it.
pub const Part = struct {
    start: *NodeBase,
    start_offset: u32,
    end: *NodeBase,
    end_offset: u32,
    /// The node that the start is right before and the end right behind, where a range knows it and has not counted its two offsets
    /// (impls/Range.zig InternalState.around): nothing here reads them then.
    around: ?*NodeBase = null,

    /// The two points are one.
    pub fn isCollapsed(self: *const Part) bool {
        return self.around == null and self.start == self.end and self.start_offset == self.end_offset;
    }

    /// The first node that begins behind the start, and the first behind the end, where the run of nodes stops; null where the tree
    /// ends first.
    fn first(self: *const Part) ?*NodeBase {
        return self.around orelse behind(self.start, self.start_offset);
    }

    fn stop(self: *const Part) ?*NodeBase {
        return if (self.around) |node| after(node) else behind(self.end, self.end_offset);
    }

    /// The code units of the data of `node`, a text or its like, that are in the range; null where a point is between the two halves of
    /// a pair of surrogates, whose bytes are no part of the data's.
    fn dataOf(self: *const Part, node: *NodeBase) ?[]const u8 {
        const data: Data = .ofLeaf(node);
        if (node != self.start and node != self.end) return data.getData();
        return data.between(if (node == self.start) self.start_offset else 0, if (node == self.end) self.end_offset else data.getLength());
    }
};

/// The first node, in tree order, that begins behind the point (`node`, `offset`): the child at `offset`, or, where there is none, what
/// comes after `node`.
fn behind(node: *NodeBase, offset: u32) ?*NodeBase {
    if (!node.child_facts.leaf) if (child_index.item(node, offset)) |child| return child;
    return after(node);
}

/// The first node after `node`, in tree order, that is not under it.
fn after(node: *NodeBase) ?*NodeBase {
    var at = node;
    while (true) {
        if (at.next_sibling) |next| return next;
        at = at.parent_node orelse return null;
    }
}

/// The next node in tree order.
inline fn following(node: *NodeBase) ?*NodeBase {
    return node.firstChild() orelse after(node);
}

/// The node that is an inclusive ancestor of both, and no child of it is (DOM 5.5 "commonAncestorContainer"); null for two trees.
pub fn commonAncestor(one: *NodeBase, other: *NodeBase) ?*NodeBase {
    // A range is most often in one parent, or in one text.
    if (one == other) return one;
    if (one.parent_node) |parent| if (parent == other.parent_node) return parent;
    var a = one;
    var b = other;
    var depth_a = depthOf(a);
    var depth_b = depthOf(b);
    while (depth_a > depth_b) : (depth_a -= 1) a = a.parent_node.?;
    while (depth_b > depth_a) : (depth_b -= 1) b = b.parent_node.?;
    while (a != b) {
        a = a.parent_node orelse return null;
        b = b.parent_node orelse return null;
    }
    return a;
}

fn depthOf(node: *const NodeBase) usize {
    var depth: usize = 0;
    var at = node.parent_node;
    while (at) |parent| : (at = parent.parent_node) depth += 1;
    return depth;
}

/// DOM 5.5 "clone the contents of a live range", for one whose points are `part`'s, in `document`, their node document: a new fragment with
/// the copies. `error.AskGeneric`, with nothing made, where a clone has a step for one of the nodes (node_copy.Destination.plainKindOf:
/// a doctype too, for which the standard throws), where a pair of surrogates is cut, and with no memory.
///
/// Two passes over the range. The first asks each node; the second makes the copies, and no question is left. The copy of an ancestor
/// that began before the range is made when the copies under it are done, so that no list of the ancestors is kept however deep the start
/// is: nobody sees an order.
pub fn clonePlain(part: Part, document: *runtime.Instance) error{AskGeneric}!*NodeBase {
    const owner = node_base.ofLiveNode(document) orelse return error.AskGeneric;
    if (part.isCollapsed()) return node_copy.newIn(interfaces.DocumentFragment, owner, .{}) orelse error.AskGeneric;
    const last = node_copy.Last.of(document, part.start, null) orelse return error.AskGeneric;
    const destination = &last.destination;
    const links = if (last.links) |*links| links else return error.AskGeneric;
    const common = commonAncestor(part.start, part.end) orelse return error.AskGeneric;
    const first = part.first();
    const stop = part.stop();

    // A text that both points are in is its own common ancestor, and what is copied of it is under the fragment.
    const in_one_text = common.child_facts.leaf;
    var began = part.start;
    while (began != common) : (began = began.parent_node.?) _ = destination.plainKindOf(began) orelse return error.AskGeneric;
    if (in_one_text) _ = destination.plainKindOf(common) orelse return error.AskGeneric;
    var asked = first;
    while (asked) |node| : (asked = following(node)) {
        if (node == stop) break;
        _ = destination.plainKindOf(node) orelse return error.AskGeneric;
    }
    if (part.start.child_facts.leaf) _ = part.dataOf(part.start) orelse return error.AskGeneric;
    if (part.end.child_facts.leaf) _ = part.dataOf(part.end) orelse return error.AskGeneric;

    const fragment = node_copy.newIn(interfaces.DocumentFragment, owner, .{}) orelse return error.AskGeneric;
    var copies: Copies = .{
        .part = &part,
        .destination = destination,
        .links = links,
        .owner = owner,
        .common = common,
        .fragment = fragment,
        .source = common,
        .copy = fragment,
    };
    errdefer copies.drop();
    // Before the fragment of a failed clone goes: its copies are counted, and their links told.
    defer {
        destination.settle();
        links.end(fragment);
    }
    // (Nothing begins between two points in one text.)
    if (in_one_text) links.append(try copies.make(common), fragment);
    if (part.start != common) {
        copies.copy = try copies.make(part.start);
        copies.source = part.start;
    }
    var at = first;
    while (at) |node| : (at = following(node)) {
        if (node == stop) break;
        while (copies.source != node.parent_node) try copies.goUp();
        const copy = try copies.make(node);
        links.append(copy, copies.copy);
        copies.copy = copy;
        copies.source = node;
    }
    while (copies.source != common) try copies.goUp();
    links.childrenCopied(fragment, .{});
    if (builtin.mode == .debug and refcount.treeChecksOn()) refcount.checkAround(fragment);
    return fragment;
}

/// A clone of `node`, a text or a comment, whose data is `count` code units of its own from `offset` on (DOM 5.5, "extract" steps 4, 16 and
/// 19). Null for any other node, where a pair of surrogates is cut, and with no memory: the caller takes the steps, which clone the
/// node with all its data first.
pub fn clonePartOf(node: *NodeBase, offset: u32, count: u32) ?*NodeBase {
    if (node.node_type != NodeBase.TEXT_NODE and node.node_type != NodeBase.COMMENT_NODE) return null;
    const document = node.documentBase() orelse return null;
    const data = Data.ofLeaf(node).between(offset, offset +| count) orelse return null;
    return if (node.node_type == NodeBase.TEXT_NODE)
        node_copy.newIn(interfaces.Text, document, .{ .data = data })
    else
        node_copy.newIn(interfaces.Comment, document, .{ .data = data });
}

/// The copies of `clonePlain`, on their way from the start to the end.
const Copies = struct {
    part: *const Part,
    destination: *node_copy.Destination,
    links: *const mutation.DetachedCopies,
    owner: *NodeBase,
    common: *NodeBase,
    fragment: *NodeBase,
    /// The node copied last, or an ancestor of it whose children are being copied, and its copy: the common ancestor's is the fragment.
    source: *NodeBase,
    copy: *NodeBase,

    /// The copy of `node`, under nothing yet: with its part of the data where the range begins or ends in it.
    fn make(self: *const Copies, node: *NodeBase) error{AskGeneric}!*NodeBase {
        if (node.child_facts.leaf and (node == self.part.start or node == self.part.end)) {
            const data = self.part.dataOf(node) orelse return error.AskGeneric;
            const ctx = self.destination.ctx;
            const cut = if (node.node_type == NodeBase.TEXT_NODE)
                node_copy.newUnplaced(interfaces.Text, self.owner, ctx, .{ .data = data })
            else
                node_copy.newUnplaced(interfaces.Comment, self.owner, ctx, .{ .data = data });
            return cut orelse error.AskGeneric;
        }
        const kind = self.destination.interfaces.find(node.instance().vtable.interface_key) orelse return error.AskGeneric;
        return self.destination.make(kind, node) orelse error.AskGeneric;
    }

    /// To the parent of `source`, all of whose children in the range are copied: its copy, made here where it began before the range.
    fn goUp(self: *Copies) error{AskGeneric}!void {
        // (Only a range that ended before it began would lead out of the common ancestor.)
        if (self.source == self.common) return error.AskGeneric;
        const above = self.source.parent_node orelse return error.AskGeneric;
        if (self.copy.firstChild() != null) self.links.childrenCopied(self.copy, .{});
        if (self.copy.parent_node == null) {
            const parent = if (above == self.common) self.fragment else try self.make(above);
            self.links.append(self.copy, parent);
        }
        self.copy = self.copy.parent_node.?;
        self.source = above;
    }

    /// The clone failed: what is made goes, the copies that are not under the fragment yet too.
    fn drop(self: *Copies) void {
        var top = self.copy;
        while (top.parent_node) |parent| top = parent;
        if (top != self.fragment) runtime.Instance.deinit(top.instance());
        runtime.Instance.deinit(self.fragment.instance());
    }
};

/// DOM 5.5, the steps of a range's stringifier: the data of the texts in the range, one after another. "A Text node includes a CDATASection,
/// which inherits Text", as in all three browsers. The texts are counted first and read again by whoever has room for them: the tree does
/// not change in between.
pub const Joined = struct {
    part: Part,
    /// The first text, and how many there are and of how many bytes.
    first: ?*NodeBase = null,
    texts: usize = 0,
    bytes: usize = 0,

    /// Null where a point is between the halves of a pair of surrogates (`Part.dataOf`), and where one text ends with half of one and the
    /// next begins with the other: the two are one character of the result.
    pub fn of(part: Part) ?Joined {
        var joined: Joined = .{ .part = part };
        if (part.isCollapsed()) return joined;
        // (A point in a text stops the run before what comes after the text.)
        const stop = part.stop();
        var half = false;
        var at = if (isText(part.start)) part.start else part.first();
        while (at) |node| : (at = following(node)) {
            if (node == stop) break;
            if (!isText(node)) continue;
            const data = part.dataOf(node) orelse return null;
            if (data.len == 0) continue;
            if (half and infra.wtf8.startsWithLowSurrogate(data)) return null;
            half = infra.wtf8.endsWithHighSurrogate(data);
            if (joined.first == null) joined.first = node;
            joined.texts += 1;
            joined.bytes += data.len;
        }
        return joined;
    }

    pub inline fn len(self: *const Joined) usize {
        return self.bytes;
    }

    /// The text in `buffer`, which is as long as it or longer.
    pub fn copy(self: *const Joined, buffer: []u8) []const u8 {
        var written: usize = 0;
        var left = self.texts;
        var at = self.first;
        while (left != 0) : (at = following(at.?)) {
            const node = at.?;
            if (!isText(node)) continue;
            const data = self.part.dataOf(node).?;
            if (data.len == 0) continue;
            @memcpy(buffer[written..][0..data.len], data);
            written += data.len;
            left -= 1;
        }
        return buffer[0..written];
    }
};

fn isText(node: *const NodeBase) bool {
    return node.node_type == NodeBase.TEXT_NODE or node.node_type == NodeBase.CDATA_SECTION_NODE;
}
