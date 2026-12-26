//! The elements that wait for a definition of their name, for the custom element registry that they would find it in (HTML 4.13.4).
//!
//! `define()` steps 17 and 18 upgrade "all elements that are shadow-including descendants of document, whose namespace is the HTML namespace and whose local
//! name is localName, in shadow-including tree order". They were looked for by a walk over every node of every tree, once for each definition whose name some
//! element has. A page that comes from its server with its components in it and defines them afterwards makes a walk for each: rottentomatoes.com 67, over
//! 22,000 elements at the end, 15 percent of the longest stretch in which its thread answers nobody (GitHub #1286).
//!
//! Blink keeps them by their names in the registry (CustomElementRegistry::upgrade_candidates_, AddCandidate where an element comes into a document) and puts
//! the ones of a definition in order by the paths of their ancestors (CustomElementUpgradeSorter). Gecko keeps them too (CustomElementRegistry::mCandidatesMap);
//! one is upgraded with no walk, and for more the document is walked until each was met (CandidateFinder). WebKit asks its document whether an element of the
//! name was ever made, and walks it then (Document::mayHaveCustomElementUpgradeCandidate).
//!
//! Crane's `List` begins with the first definition that an element may wait for, with one walk that takes the elements of every name: a page that defines
//! nothing notes nothing. From then on each name says that its elements are noted (element_name.ElementName.listed), so an element that comes into a document
//! and finds no definition is (mutation.connectCustomElement, the registry's `try_upgrade`).
//!
//! It holds an element weakly. One that is freed is out by that. One that left its document or went to another is asked where it stands when a definition
//! comes, and is out then, or when the list of its name has grown to twice what waited there at the last look. If it comes back it is inserted anew, and noted
//! anew or upgraded.
const std = @import("std");
const runtime = @import("runtime");
const element_data = @import("element_data.zig");
const element_name = @import("element_name.zig");
const instance_bridge = @import("instance_bridge.zig");
const refcount = @import("refcount.zig");
const tree_helpers = @import("tree_helpers.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const ElementName = element_name.ElementName;

pub const List = struct {
    /// By the records of their names, each of which the list keeps (`element_name.retain`). Null until the first definition that an element may wait for.
    names: ?std.AutoArrayHashMapUnmanaged(*const ElementName, Elements) = null,

    /// Those of one name, in the order in which they came. One that has moved is there more than once.
    const Elements = struct {
        links: std.ArrayListUnmanaged(Link) = .empty,
        /// How long the list may grow before it is looked through.
        room: usize = least_room,
    };

    const least_room = 32;

    /// A weak link (refcount.weakLinkLive).
    const Link = struct {
        element: *runtime.Instance,
        generation: u64,

        /// The element, if it waits in some document still.
        fn waiting(self: Link) ?*NodeBase {
            if (!refcount.weakLinkLive(self.element, self.generation)) return null;
            const node = instance_bridge.getNodeBase(@ptrCast(self.element)) orelse return null;
            return if (waits(node)) node else null;
        }
    };

    /// The registry ends, or its elements are to be looked for again (`take`).
    pub fn clear(self: *List, scope: *runtime.BrowserScope, allocator: std.mem.Allocator) void {
        var names = self.names orelse return;
        self.names = null;
        for (names.keys(), names.values()) |name, *elements| {
            elements.links.deinit(allocator);
            if (!name.is_static) element_name.release(scope, name);
        }
        names.deinit(allocator);
    }

    /// `element` came into a document and there is no definition for it. A list that has not begun has the first definition look at the whole document, and so
    /// has one that there was no memory for.
    pub fn note(self: *List, allocator: std.mem.Allocator, element: *runtime.Instance) void {
        if (self.names == null) return;
        const node = instance_bridge.getNodeBase(@ptrCast(element)) orelse return;
        if (waits(node)) self.add(allocator, node) catch self.clear(runtime.BrowserScope.ofInstance(element), allocator);
    }

    fn add(self: *List, allocator: std.mem.Allocator, node: *NodeBase) error{OutOfMemory}!void {
        const name = element_data.ofElement(node).name;
        const entry = try self.names.?.getOrPut(allocator, name);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{};
            if (!name.is_static) element_name.retain(name);
        }
        const elements = entry.value_ptr;
        if (elements.links.items.len >= elements.room) {
            try dropTheRest(allocator, elements);
            elements.room = @max(least_room, 2 * elements.links.items.len);
        }
        const element = node.instance();
        try elements.links.append(allocator, .{ .element = element, .generation = runtime.SlabAllocator.generationOf(element) });
    }

    /// Leaves those that wait, each once.
    fn dropTheRest(allocator: std.mem.Allocator, elements: *Elements) error{OutOfMemory}!void {
        var known: std.AutoHashMapUnmanaged(*NodeBase, void) = .empty;
        defer known.deinit(allocator);
        var kept: usize = 0;
        for (elements.links.items) |link| {
            const node = link.waiting() orelse continue;
            if ((try known.getOrPut(allocator, node)).found_existing) continue;
            elements.links.items[kept] = link;
            kept += 1;
        }
        elements.links.shrinkRetainingCapacity(kept);
    }

    /// How many links it has, for a test of how it grows.
    pub fn length(self: *const List) usize {
        const names = self.names orelse return 0;
        var all: usize = 0;
        for (names.values()) |elements| all += elements.links.items.len;
        return all;
    }

    /// Takes the elements off the list whose name is `local_name` in the HTML namespace, and puts those of them that wait in the document `root` into `out`, in
    /// shadow-including tree order. The caller gives back one that it has no use for (`note`). `mine.has` says of an element whether the registry is its own.
    pub fn take(self: *List, allocator: std.mem.Allocator, root: *NodeBase, local_name: []const u8, mine: anytype, out: *std.ArrayListUnmanaged(*NodeBase)) error{OutOfMemory}!void {
        const scope = runtime.BrowserScope.ofInstance(root.instance());
        errdefer self.clear(scope, allocator);
        if (self.names == null) try self.begin(scope, allocator, root, mine);
        const names = &self.names.?;
        // One with a prefix has a name of its own.
        var at = names.count();
        while (at > 0) {
            at -= 1;
            const name = names.keys()[at];
            if (!name.is(.html, local_name)) continue;
            const elements = &names.values()[at];
            for (elements.links.items) |link| if (link.waiting()) |node| try out.append(allocator, node);
            elements.links.deinit(allocator);
            names.swapRemoveAt(at);
            if (!name.is_static) element_name.release(scope, name);
        }
        try inTreeOrder(allocator, root, out);
    }

    /// The first definition: every element that waits in the document `root` for some definition of this registry.
    fn begin(self: *List, scope: *runtime.BrowserScope, allocator: std.mem.Allocator, root: *NodeBase, mine: anytype) error{OutOfMemory}!void {
        try element_name.listFromNowOn(scope);
        self.names = .empty;
        var walk = tree_helpers.ShadowIncludingWalk.init(root);
        while (walk.next()) |node| if (node.node_type == NodeBase.ELEMENT_NODE and waits(node) and mine.has(node)) try self.add(allocator, node);
    }
};

/// Whether `node`, an element, is in a document and has met no definition of its name.
pub fn waits(node: *const NodeBase) bool {
    return node.is_connected and node.element.customElementState() == .undefined;
}

/// Puts `nodes` in shadow-including tree order (DOM 4.2.2), each once, without those that are not in the document `root`: goes from the root down to them, and
/// looks at no node but the ones that they are in and the children of these.
fn inTreeOrder(allocator: std.mem.Allocator, root: *NodeBase, nodes: *std.ArrayListUnmanaged(*NodeBase)) error{OutOfMemory}!void {
    const Of = packed struct { wanted: bool = false, holds: bool = false };
    var paths: std.AutoHashMapUnmanaged(*NodeBase, Of) = .empty;
    defer paths.deinit(allocator);
    var left: usize = 0;
    for (nodes.items) |node| {
        const own = try paths.getOrPut(allocator, node);
        if (!own.found_existing) own.value_ptr.* = .{};
        if (own.value_ptr.wanted) continue;
        own.value_ptr.wanted = true;
        left += 1;
        if (own.found_existing) continue;
        var at = above(node);
        while (at) |parent| : (at = above(parent)) {
            const known = try paths.getOrPut(allocator, parent);
            if (!known.found_existing) known.value_ptr.* = .{};
            known.value_ptr.holds = true;
            if (known.found_existing) break;
        }
    }
    if (!paths.contains(root)) return nodes.clearRetainingCapacity();
    // One, however often it is there: no walk.
    if (left == 1) return nodes.shrinkRetainingCapacity(1);
    nodes.clearRetainingCapacity();
    var walk = tree_helpers.ShadowIncludingWalk.init(root);
    while (left > 0) {
        const node = walk.next() orelse break;
        const of = paths.get(node) orelse Of{};
        if (of.wanted) {
            nodes.appendAssumeCapacity(node);
            left -= 1;
        }
        if (!of.holds) walk.passOver(node);
    }
}

/// The parent of `node`, or the host of a shadow root.
fn above(node: *NodeBase) ?*NodeBase {
    return node.parent_node orelse tree_helpers.hostOfShadowRoot(node);
}
