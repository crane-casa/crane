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
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const ElementName = @import("element_name.zig").ElementName;
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");
const element_data = @import("element_data.zig");
const ValueId = attribute_values.ValueId;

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

/// Call `context.visit(node)` for each element below `root`, in tree order, until it answers false.
pub inline fn forEach(root: *NodeBase, context: anytype) void {
    var at = root.firstChild();
    while (at) |node| : (at = following(node, root)) {
        if (node.node_type == NodeBase.ELEMENT_NODE and !context.visit(node)) return;
    }
}

/// What `filter` says of each element's name, asked once for a name and not once for an element. A name is a record its
/// Browser has one of for all the elements with it, so its address is the name for as long as the walk. `Filter` compares
/// bytes - the name it wants may be no element's, and then has no record - with `matches(*const ElementName) bool`.
pub fn Judged(comptime Filter: type) type {
    return struct {
        const Self = @This();

        filter: *const Filter,
        /// The names asked about: each in the place its address gives it, or in the next free one.
        names: [places]?*const ElementName = @splat(null),
        passed: [places]bool = @splat(false),
        kept: usize = 0,
        /// How many times the filter was asked.
        asked: usize = 0,

        /// A page has a few dozen names. A walk that meets more than `most` asks about the rest at each element.
        const places = 64;
        const place_shift = 58;
        comptime {
            std.debug.assert(places == 1 << (64 - place_shift));
        }
        const most = 48;

        pub inline fn passes(self: *Self, name: *const ElementName) bool {
            var place: usize = @intCast((@as(u64, @intFromPtr(name)) *% 0x9E3779B97F4A7C15) >> place_shift);
            // Ends: a place in four is free.
            while (self.names[place]) |kept| : (place = (place + 1) % places) {
                if (kept == name) return self.passed[place];
            }
            return self.ask(place, name);
        }

        noinline fn ask(self: *Self, place: usize, name: *const ElementName) bool {
            self.asked += 1;
            const answer = self.filter.matches(name);
            if (self.kept < most) {
                self.names[place] = name;
                self.passed[place] = answer;
                self.kept += 1;
            }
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
    const element_name = @import("element_name.zig");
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
