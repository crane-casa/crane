//! The elements below a node, in tree order, for a live collection's list (getElementsByTagName, getElementsByClassName,
//! getElementsByName: HTMLCollection, NodeList): each asked one question whose answer is a load or two of the element's
//! own (lane sel667 round 7, GitHub #595).
//!
//! A list is made again whenever its document changed since, by a walk of everything below its root, so what the walk does
//! at an element the list does not take is what the list costs. It read each element through its Instance, with a call for
//! its names or its attribute, and compared their bytes: 183 instructions an element for a tag name, 228 for a name
//! attribute, where Chrome's took 90 and 66. Here an element is its node and what is asked is a number or an address: Blink
//! and WebKit compare AtomicStrings' addresses in the same walks (TagCollection::ElementMatches, NameNodeList::
//! ElementMatches; WebKit CachedLiveNodeList over ElementDescendantIterator).
//!
//! No script runs and nothing is made or freed while a walk runs.
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const element_name = @import("element_name.zig");
const ElementName = element_name.ElementName;
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");
const element_data = @import("element_data.zig");
const ValueId = attribute_values.ValueId;

const debug_checks = builtin.mode == .debug;

/// The node after `node` in tree order among `root`'s descendants (its light tree: no shadow tree, no template contents).
pub inline fn following(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var at = node;
    while (at != root) {
        if (at.next_sibling) |sibling| return sibling;
        at = at.parent_node orelse return null;
    }
    return null;
}

/// The element after `node` - `root`, or an element below it - in tree order among `root`'s descendants.
///
/// Of the nodes below a root only an element has children (DOM 4.2: a document's, a fragment's and an element's child is an
/// element, a doctype or character data), so a node that is no element is passed by its sibling, and asked nothing but its
/// type. More than half of a page's nodes are text, and the walk that asked each for its first child took 25 instructions an
/// element. Each way on is taken where it is found: one loop that held the next node, or none, for both ways took 27.
pub inline fn elementAfter(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (debug_checks) invariant.assert(node == root or node.node_type == NodeBase.ELEMENT_NODE, @src());
    var at = node;
    if (node.firstChild()) |child| {
        if (child.node_type == NodeBase.ELEMENT_NODE) return child;
        at = child;
    } else if (node == root) return null;
    // `at` is passed, and what is below it: after it come its siblings, then its parent's.
    while (true) {
        if (debug_checks) invariant.assert(at.node_type == NodeBase.ELEMENT_NODE or at.firstChild() == null, @src());
        while (at.next_sibling) |sibling| {
            if (sibling.node_type == NodeBase.ELEMENT_NODE) return sibling;
            at = sibling;
        }
        at = at.parent_node orelse return null;
        if (at == root) return null;
    }
}

/// Call `context.visit(node)` for each element below `root`, in tree order, until it answers false.
pub inline fn forEach(root: *NodeBase, context: anytype) void {
    forEachAfter(root, root, context);
}

/// `forEach` from the one after `from` on, an element below `root`, or `root` itself for all of them.
pub inline fn forEachAfter(from: *NodeBase, root: *NodeBase, context: anytype) void {
    var at = elementAfter(from, root);
    while (at) |node| : (at = elementAfter(node, root)) {
        if (!context.visit(node)) return;
    }
}

/// The element after `node`, one of `root`'s descendants, and all that is below it, in tree order among them.
pub fn elementPast(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    var at = node;
    while (at != root) {
        while (at.next_sibling) |sibling| {
            if (sibling.node_type == NodeBase.ELEMENT_NODE) return sibling;
            at = sibling;
        }
        at = at.parent_node orelse return null;
    }
    return null;
}

/// What `filter` says of each element's name, asked once for a name and not once for an element. A name is a record its
/// Browser has one of for all the elements with it, so its address is the name for as long as the walk. `Filter` compares
/// bytes - the name it wants may be no element's, and then has no record - with `matches(*const ElementName) bool`.
pub fn Judged(comptime Filter: type) type {
    return struct {
        const Self = @This();

        filter: *const Filter,
        /// The names asked about, each record's address in the name's own place (`ElementName.place`) or in the next free one,
        /// with the answer in its low bit. 0 for none.
        kept: [places]usize = @splat(0),
        /// How many times the filter was asked.
        asked: usize = 0,
        /// How many places were looked at, in a Debug build.
        looks: if (debug_checks) usize else void = if (debug_checks) 0 else {},

        /// A page has a few dozen names. A walk that meets more than `most` asks about the rest at each element.
        const places = element_name.places;
        const most = 48;
        comptime {
            std.debug.assert(places == 64 and @alignOf(ElementName) > 1);
        }

        pub inline fn passes(self: *Self, name: *const ElementName) bool {
            const address = @intFromPtr(name);
            var place: usize = name.place();
            // Ends: a place in four is free.
            while (true) : (place = (place + 1) % places) {
                if (debug_checks) self.looks += 1;
                const kept = self.kept[place];
                const answer = kept ^ address;
                if (answer < 2) return answer != 0;
                if (kept == 0) return self.ask(place, name);
            }
        }

        noinline fn ask(self: *Self, place: usize, name: *const ElementName) bool {
            self.asked += 1;
            const answer = self.filter.matches(name);
            // Each of the first `most` is kept the first time it is asked about.
            if (self.asked <= most) self.kept[place] = @intFromPtr(name) | @intFromBool(answer);
            return answer;
        }
    };
}

/// Whether `data`'s element has an attribute named `name` in no namespace, one of the static names, whose value is the one
/// numbered `value` (`.empty`: the attribute is there, and is ""). Two numbers compared an attribute, and no bytes: a
/// Browser has one number a name and one a value.
pub inline fn hasValue(data: element_data.View, comptime name: []const u8, value: ValueId) bool {
    const wanted = comptime attribute_names.comptimeLocalId(name);
    const found = for (data.data.stored()) |entry| {
        if (entry.name == wanted) break entry.value == value;
    } else false;
    if (builtin.mode == .debug) {
        const own = if (data.indexOfLocal(name)) |index| data.valueIdAt(index).? == value else false;
        @import("invariant").assert(own == found, @src());
    }
    return found;
}

test "a filter is asked of each name once, and of those past the last kept at each element" {
    const Filter = struct {
        wanted: []const u8,
        pub fn matches(self: *const @This(), name: *const ElementName) bool {
            return std.mem.eql(u8, name.qualified_name, self.wanted);
        }
    };
    var scope = runtime.BrowserScope.init(std.testing.allocator);
    defer scope.deinit();
    var records: [60]*const ElementName = undefined;
    var taken: usize = 0;
    defer for (records[0..taken]) |record| element_name.release(&scope, record);
    var buffer: [16]u8 = undefined;
    for (&records, 0..) |*record, i| {
        record.* = try element_name.intern(&scope, "http://www.w3.org/1999/xhtml", null, try std.fmt.bufPrint(&buffer, "x-{d}", .{i}));
        taken += 1;
    }
    for ([_]usize{ 1, 4, 48, 60 }) |count| {
        var judged: Judged(Filter) = .{ .filter = &.{ .wanted = "x-3" } };
        for (0..10) |_| for (records[0..count], 0..) |record, i| {
            try std.testing.expectEqual(i == 3, judged.passes(record));
        };
        try std.testing.expectEqual(if (count <= 48) count else 48 + 10 * (count - 48), judged.asked);
    }
}
