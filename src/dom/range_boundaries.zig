//! DOM § 5.3 "boundary point", as the seam between AbstractRange and the two
//! kinds of range that carry one.
//!
//! `startContainer`, `startOffset`, `endContainer`, `endOffset` and `collapsed`
//! are AbstractRange attributes, so the binding answers them through
//! AbstractRange's impl for every range. The start and end themselves live in
//! the subclass that maintains them - a live Range updates its boundary points
//! on every tree mutation, a StaticRange never does - so AbstractRange cannot
//! own a copy without it going stale, and must not call either impl directly.
//! Each subclass installs a provider instead; the same shape as
//! `abort_algorithms.zig`.
//!
//! lint-impls: hook for Range, StaticRange
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const runtime = @import("runtime");
const invariant = @import("invariant");
const hot = invariant.hot;
const NodeBase = @import("node_base.zig").NodeBase;
/// A document's live ranges, as document_internals has them.
const LiveObjects = @import("live_range_list.zig").LiveList(*runtime.Instance);

/// A range's start and end.
pub const Boundaries = struct {
    start_container: *runtime.Instance,
    start_offset: u32,
    end_container: *runtime.Instance,
    end_offset: u32,
};

/// "If offset is greater than node's length, then throw an "IndexSizeError" DOMException", which the ranges and the selection say of a place.
pub noinline fn noPlace(offset: u32) error{IndexSizeError} {
    return runtime.exception_text.failWith(error.IndexSizeError, "There is no place {d} in this node.", .{offset});
}

/// The same for "If node is a doctype".
pub fn doctypeHasNone() error{InvalidNodeTypeError} {
    return runtime.exception_text.fail(error.InvalidNodeTypeError, "There is no place in a doctype.");
}

/// Answers for the ranges of one kind: null when `range` is not of that kind,
/// or has no boundary points yet.
pub const Provider = *const fn (range: *runtime.Instance) ?Boundaries;

/// One slot per kind of range - Range and StaticRange - with room to spare.
/// Process-wide, written once at start-up (process_start.zig).
var providers: Hook([4]?Provider) = .init(.{ null, null, null, null });

/// Called by each range impl when it creates a range. Idempotent.
pub fn install(provider: Provider) void {
    for (providers.installing()) |*slot| {
        if (slot.*) |existing| {
            if (existing == provider) return;
            continue;
        }
        slot.* = provider;
        return;
    }
}

/// `range`'s start and end, from whichever kind of range it is.
pub fn of(range: *runtime.Instance) ?Boundaries {
    for (providers.read()) |slot| {
        const provider = slot orelse return null;
        if (provider(range)) |b| return b;
    }
    return null;
}

/// `node` is where a live range starts or ends from here on (`NodeBase.ChildFacts.range_point`).
pub inline fn noteContainer(node: *runtime.Instance) void {
    @import("node_base.zig").ofState(node.state).child_facts.range_point = true;
}

/// Whether a live range may start or end in `node`: one did once. Where none ever did a change moves no boundary point, and no
/// range has to be asked: a page keeps each that it dropped until it is collected, and an editor makes one at each key.
pub fn mayBeIn(node: *const NodeBase) callconv(hot) bool {
    return node.child_facts.range_point;
}

/// The nodes in which a change can move an end of a live range, of those where one ever was (`mayBeIn`). A step's pass asks only the ranges with an end in one of
/// them (`next`); the others cost it two comparisons. None of them: no pass.
pub const Places = struct {
    nodes: [most]*runtime.Instance = undefined,
    len: usize = 0,
    /// There are more of them, or `under` has more nodes than the document has ranges, so that it is not looked through: every range is asked.
    every: bool = false,

    /// (A Range has a pass of its own for each number of them.)
    pub const most = 4;

    /// Those of `at`, and of `under`, if there is one, and all that is under it.
    pub fn of(ranges: *const LiveObjects, at: []const ?*NodeBase, under: ?*NodeBase) Places {
        var self: Places = .{};
        for (at) |node| if (node) |one| self.add(one);
        if (under) |tree| self.addTree(tree, ranges.count());
        return self;
    }

    fn add(self: *Places, node: *NodeBase) void {
        if (!mayBeIn(node)) return;
        if (self.len == self.nodes.len) {
            self.every = true;
            return;
        }
        self.nodes[self.len] = node.registeredInstance() orelse {
            self.every = true;
            return;
        };
        self.len += 1;
    }

    fn addTree(self: *Places, tree: *NodeBase, ranges: usize) void {
        self.add(tree);
        var left = ranges;
        var at = tree;
        while (!self.every) {
            if (at.firstChild()) |child| {
                at = child;
            } else while (true) {
                if (at == tree) return;
                if (at.next_sibling) |sibling| {
                    at = sibling;
                    break;
                }
                at = at.parent_node.?;
            }
            if (left == 0) {
                self.every = true;
                return;
            }
            left -= 1;
            self.add(at);
        }
    }

    pub fn isNone(self: *const Places) callconv(hot) bool {
        return self.len == 0 and !self.every;
    }

    /// The next range of `walk` that a step has to ask.
    pub fn next(self: *const Places, live: *const LiveRange, walk: *LiveObjects.Walk) callconv(hot) ?*runtime.Instance {
        return if (self.every) walk.nextEntry() else live.next_in(walk, self.nodes[0..self.len]);
    }
};

/// A live range's boundary points as it keeps them. A container is null only
/// before the range has boundary points.
pub const LivePoints = struct {
    start_container: ?*runtime.Instance,
    start_offset: u32,
    end_container: ?*runtime.Instance,
    end_offset: u32,
    /// The range is a Selection's, which is told of each change of these.
    selected: bool,
};

/// What a live Range supplies beyond its boundary points: the step
/// `createRange()` takes - "a new live range whose start and end are
/// (this, 0)" - which sets a Range's state and registers it with its node
/// document, neither of which Document may reach into; and the live-range
/// steps of the mutation algorithms (insert step 5, remove steps 4-7, "split
/// a Text node" steps 7.2-7.5, src/dom/mutation.zig), which read and move
/// the boundary points of each of a document's live ranges in place.
///
/// Those steps set a boundary point itself ("set its start to (parent,
/// index)", "decrease its start offset by 1"), not through "set the start or
/// end": no validation and no collapse - the steps keep the range valid.
/// Blink's and WebKit's Document walks its ranges the same way and calls each
/// Range's own boundary steps (Range::NodeWillBeRemoved, nodeChildrenChanged,
/// didSplitTextNode); a Range here also redraws the edges that hold its
/// boundary nodes, and tells a Selection it belongs to, as its own methods do.
pub const LiveRange = struct {
    /// Set the start and end of `range`, which has just been made, to (node,
    /// offset), and make it a live range of node's node document.
    start: *const fn (range: *runtime.Instance, node: *NodeBase, offset: u32) anyerror!void,
    /// Move `range` to the live-range list of its start node's node document,
    /// if adoption has changed which document that is.
    update_owner_document: *const fn (range: *runtime.Instance) anyerror!void,
    /// `range`'s boundary points, or null for an object with no Range state.
    points: *const fn (range: *runtime.Instance) ?LivePoints,
    /// The next range of `walk` that starts or ends in one of `nodes`; the others are passed over, and nothing more is read of them.
    next_in: *const fn (walk: *LiveObjects.Walk, nodes: []const *runtime.Instance) ?*runtime.Instance,
    /// Set `range`'s start to (node, offset).
    set_start: *const fn (range: *runtime.Instance, node: *runtime.Instance, offset: u32) void,
    /// Set `range`'s end to (node, offset).
    set_end: *const fn (range: *runtime.Instance, node: *runtime.Instance, offset: u32) void,
    /// Set `range`'s start offset, its start node unchanged.
    set_start_offset: *const fn (range: *runtime.Instance, offset: u32) void,
    /// Set `range`'s end offset, its end node unchanged.
    set_end_offset: *const fn (range: *runtime.Instance, offset: u32) void,
};

/// Process-wide, written once at start-up (process_start.zig).
var live_range: Hook(?LiveRange) = .init(null);

/// Called by Range's installHooks, once, at process start (process_start.zig).
pub fn installLiveRange(impl: LiveRange) void {
    live_range.install(impl);
}

/// Collapse a just-created live `range` at (node, offset) and register it.
pub fn startLive(range: *runtime.Instance, node: *NodeBase, offset: u32) !void {
    const impl = live_range.get() orelse return error.NotSupported;
    return impl.start(range, node, offset);
}

/// A tree moved to another document: `range`, one of the old document's
/// live ranges, follows its start node if that moved with the tree.
pub fn updateOwnerDocument(range: *runtime.Instance) !void {
    const impl = live_range.get() orelse return;
    return impl.update_owner_document(range);
}

/// The live-range steps' reach into live ranges: taken once per mutation and
/// asked once per range. Null before Range has installed it, when no
/// document can have a live range.
pub fn liveRange() ?*const LiveRange {
    // In place: the caller keeps the pointer for the mutation.
    if (live_range.read().*) |*impl| return impl;
    return null;
}

test "install is idempotent and `of` asks each provider in turn" {
    const std = @import("std");
    const override = providers.overrideForTest(.{ null, null, null, null });
    defer override.restore();

    var a: runtime.Instance = undefined;
    var b: runtime.Instance = undefined;
    const Fake = struct {
        var target: ?*runtime.Instance = null;
        fn never(_: *runtime.Instance) ?Boundaries {
            return null;
        }
        fn only(range: *runtime.Instance) ?Boundaries {
            if (range != target) return null;
            return .{ .start_container = range, .start_offset = 1, .end_container = range, .end_offset = 2 };
        }
    };
    Fake.target = &a;

    try std.testing.expect(of(&a) == null);
    install(&Fake.never);
    install(&Fake.only);
    install(&Fake.never);
    try std.testing.expect(providers.get()[2] == null);

    const got = of(&a) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), got.start_offset);
    try std.testing.expectEqual(@as(u32, 2), got.end_offset);
    try std.testing.expect(of(&b) == null);
}
