//! Scroll anchoring (CSS Scroll Anchoring 1; GitHub #2249): what one looks at stays where it is when something above it comes, goes or has another size.
//!
//! - A scroll container that is scrolled away from its beginning is held by its anchor, the first box in view that is wholly seen, or the innermost of those that are
//!   seen in part (2.1). It is chosen as a pass begins, from the boxes of the layout before it ("implementations may wait until the anchor node is needed", 2.1.1), and
//!   is the same one until somebody scrolls the container. A page that is not scrolled has none and asks nothing.
//! - Where the anchor is elsewhere in the contents after the pass, the container is scrolled by as much (2.2), before anybody is told where something is: the first such
//!   question ends the "suppression window", and its answer is the one behind the scroll. The page hears of it as of any scroll.
//! - One that has no box any more, or left the tree, holds nothing: the first of what is left was the anchor then. (The specification does not say so. The three browsers let
//!   go of an anchor as its box goes, which is before the pass, and choose another one from the boxes that stand.)
//! - No scroll follows where what moves the anchor is a style of its own or of a box around it, or where a box in the container leaves the flow or comes back to it (2.2.2).
//!
//! What is in a box that scrolls itself is not looked at, but the box is: its own contents have an anchor of their own.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const scroll = @import("scroll.zig");
const style_mod = @import("style.zig");
const Turn = @import("turn.zig").Turn;
const hot = @import("invariant").hot;

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Rect = platform.Rect;
const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;
const LayoutNode = platform.LayoutNode;

/// What is no more than this from one another is at one place: the sums of a layout differ by less.
const hair = 1e-6;

/// The anchors of a document's scroll containers, and what was before the pass that may move them.
pub const Anchors = struct {
    /// By the scroll container's node; the document's is the viewport's.
    held: std.AutoArrayHashMapUnmanaged(u64, Anchor) = .empty,
    /// Whether a box was out of the flow, for those that the pass is told of.
    were_out: std.AutoHashMapUnmanaged(u64, bool) = .empty,
    /// The pass is told of a node that has no box, so what goes may be around any.
    tells_more: bool = false,
    /// The nodes that are transformed otherwise since the anchors were looked at last.
    transformed: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The nodes that left the tree since then, as far as they are known by name: one of them may be back, elsewhere. No more than `most_left`.
    left: std.AutoHashMapUnmanaged(u64, void) = .empty,

    const most_left = 256;

    pub fn deinit(self: *Anchors, allocator: Allocator) void {
        for (self.held.values()) |*anchor| anchor.deinit(allocator);
        self.held.deinit(allocator);
        self.were_out.deinit(allocator);
        self.transformed.deinit(allocator);
        self.left.deinit(allocator);
    }

    /// `node` left the tree, in a document where something is scrolled.
    pub fn leaves(self: *Anchors, allocator: Allocator, node: LayoutNode) void {
        // (One that is not known by name is asked for: only if it is back by then the container goes with it.)
        if (node.id != 0 and self.left.count() < most_left) self.left.put(allocator, node.id, {}) catch {};
    }

    /// Nothing was laid out since the anchors were looked at last.
    pub fn stayed(self: *Anchors) void {
        self.transformed.clearRetainingCapacity();
        self.left.clearRetainingCapacity();
    }

    /// The scroll container of `node` has another position, or no anchor for another reason: the next pass chooses it one.
    pub fn forget(self: *Anchors, allocator: Allocator, node: LayoutNode) void {
        if (self.held.count() == 0) return;
        var gone = (self.held.fetchSwapRemove(node.id) orelse return).value;
        gone.deinit(allocator);
    }

    fn looked(self: *Anchors) void {
        self.were_out.clearRetainingCapacity();
        self.tells_more = false;
        self.stayed();
    }
};

const Anchor = struct {
    node: LayoutNode,
    /// Where its block-start edge was in what is scrolled.
    at: f64,
    /// The styles from it to the scroll container, both among them, when it was chosen. OWNED.
    path: []const Step,
    /// It holds the container for one pass, in the place of what that takes away: it was chosen among boxes that went, and what came with the pass was not there yet.
    /// (WPT css-scroll-anchoring/dirty-contents-reselect-anchor.)
    instead: bool = false,

    fn deinit(self: *Anchor, allocator: Allocator) void {
        allocator.free(self.path);
    }
};

/// What a box says that keeps the scroll container where it is when it says something else (2.2.2).
const Step = struct {
    node: LayoutNode,
    position: platform.LayoutStyle.Position,
    lengths: [18]LayoutLength,
    /// Of their calculations.
    steps: u64,
    excluded: bool,
    transformed: bool,

    fn of(box: *const box_tree.Box) Step {
        const style = box.style;
        var out: Step = .{
            .node = box.node,
            .position = style.position,
            .lengths = style.inset ++ style.margin ++ style.padding ++ [_]LayoutLength{ style.width, style.height, style.min_width, style.min_height, style.max_width, style.max_height },
            .steps = 0,
            .excluded = style.overflow_anchor_none,
            .transformed = style.transformed,
        };
        for (&out.lengths) |*length| {
            const own = style_mod.stepsOf(style)[length.first_step..][0..length.step_count];
            for (own) |*step| {
                for ([_]u64{ @backingInt(step.kind), @backingInt(step.function), step.count, @bitCast(step.px), @bitCast(step.percent) }) |word| out.steps = (out.steps ^ word) *% 0x9E3779B97F4A7C15;
            }
            // (Where they are among the steps of the style is no part of it.)
            length.first_step = 0;
        }
        return out;
    }

    fn isAs(self: *const Step, other: *const Step) bool {
        if (self.position != other.position or self.steps != other.steps or self.excluded != other.excluded or self.transformed != other.transformed) return false;
        for (&self.lengths, &other.lengths) |*a, *b| if (!std.meta.eql(a.*, b.*)) return false;
        return true;
    }
};

/// A scroll container as it is scrolled: `none` is the viewport.
const Scroller = struct {
    index: Index,
    node: LayoutNode,
    at: platform.Point,
    /// How its blocks go on the page.
    turn: Turn,

    fn of(tree: *const Tree, index: Index, node: LayoutNode, at: platform.Point) Scroller {
        const inside = if (index == box_tree.none) box_tree.none else tree.turnedIn(index);
        return .{ .index = index, .node = node, .at = at, .turn = if (index == box_tree.none) tree.page else if (inside != box_tree.none) tree.turnOf(inside) else tree.spaceOf(index) };
    }

    /// How far it is scrolled in the direction of its blocks.
    fn blocks(self: *const Scroller) f64 {
        return if (self.turn.crosses) self.at.x else self.at.y;
    }

    /// Where `rect`, on the page as the layout has it, begins for its blocks, from the side of its scrollport `seen` at which they begin: that is the right one with `writing-mode: vertical-rl`, and moves
    /// where the container gets another width (GitHub #2360).
    fn startOf(self: *const Scroller, rect: Rect, seen: Rect) f64 {
        if (!self.turn.crosses) return if (self.turn.from_below) rect.y + rect.height - (seen.y + seen.height) else rect.y - seen.y;
        return if (self.turn.from_right) rect.x + rect.width - (seen.x + seen.width) else rect.x - seen.x;
    }

    /// Its scrollport on the page, as the layout has it: with nothing scrolled.
    fn port(self: *const Scroller, tree: *const Tree, viewport: platform.Size) Rect {
        if (self.index == box_tree.none) return .{ .width = viewport.width, .height = viewport.height };
        return fragments.portOnPage(tree, self.index);
    }
};

/// The pass that begins may move what is scrolled: each container without an anchor is given one, from the boxes of the layout before it, which `tree` still has.
/// `is_settled`: that layout was looked at (`follow`). Out of memory a container goes without an anchor.
pub fn prepare(anchors: *Anchors, tree: *Tree, frame: fragments.Frame, document: LayoutNode, positions: *const scroll.Positions, is_settled: bool, source: *const platform.LayoutSource, allocator: Allocator) Allocator.Error!void {
    if (tree.root == box_tree.none) return;
    if (!is_settled) return;
    try choose(anchors, tree, frame, .of(tree, box_tree.none, document, frame.scroll), &.{}, source, allocator);
    for (positions.keys(), positions.values()) |id, at| {
        const node: LayoutNode = .{ .id = id };
        const index = tree.of(node) orelse continue;
        if (!fragments.isScrollContainer(tree, index)) continue;
        try choose(anchors, tree, frame, .of(tree, index, node, at), &.{}, source, allocator);
    }
}

/// The pass is open, and has changed no box yet: what is held by something that it takes away is held by the first of what stays.
pub fn letGo(anchors: *Anchors, tree: *Tree, frame: fragments.Frame, document: LayoutNode, positions: *const scroll.Positions, source: *const platform.LayoutSource, allocator: Allocator) Allocator.Error!void {
    try letGoOf(anchors, tree, frame, .of(tree, box_tree.none, document, frame.scroll), source, allocator);
    for (positions.keys(), positions.values()) |id, at| {
        const node: LayoutNode = .{ .id = id };
        if (anchors.held.contains(id)) try letGoOf(anchors, tree, frame, .of(tree, tree.of(node) orelse continue, node, at), source, allocator);
    }
}

fn letGoOf(anchors: *Anchors, tree: *Tree, frame: fragments.Frame, scroller: Scroller, source: *const platform.LayoutSource, allocator: Allocator) Allocator.Error!void {
    var gone: std.ArrayList(u64) = .empty;
    defer gone.deinit(allocator);
    while (anchors.held.getPtr(scroller.node.id)) |anchor| {
        const node = goneOf(anchors, tree, anchor, scroller.node, source) orelse return;
        errdefer anchors.forget(allocator, scroller.node);
        try gone.append(allocator, node.id);
        anchors.forget(allocator, scroller.node);
        try choose(anchors, tree, frame, scroller, gone.items, source, allocator);
    }
}

/// A box around `anchor`, or its own, that is no more behind the pass.
fn goneOf(anchors: *const Anchors, tree: *const Tree, anchor: *const Anchor, container: LayoutNode, source: *const platform.LayoutSource) ?LayoutNode {
    if (anchors.left.count() != 0) {
        if (anchors.left.contains(anchor.node.id)) return anchor.node;
        for (anchor.path) |*step| if (step.node.id != container.id and anchors.left.contains(step.node.id)) return step.node;
    }
    // (What goes says so itself, or what it is in does: a pass that is told of nothing around the anchor takes none of that away.)
    const is_told = anchors.tells_more or anchors.were_out.contains(anchor.node.id) or for (anchor.path) |*step| (if (anchors.were_out.contains(step.node.id)) break true) else false;
    if (!is_told) return null;
    const ask = source.anchorGone orelse return null;
    const node = ask(source.context, container, anchor.node);
    if (node.id == 0) return null;
    // (One that had no box, as with `display: contents`, is no place to look past: what was in it is met one by one.)
    return if (tree.of(node) == null) anchor.node else node;
}

/// The pass is told of `node`, or reads all: whether its box is in the flow is known from here on. (Who has another `position` is told of itself, but for one that has its
/// parent's by `inherit`.)
pub fn note(anchors: *Anchors, tree: *const Tree, node: LayoutNode, allocator: Allocator) Allocator.Error!void {
    const box = tree.get(tree.of(node) orelse {
        anchors.tells_more = true;
        return;
    });
    if (box.node.id == 0) return;
    const known = try anchors.were_out.getOrPut(allocator, box.node.id);
    if (!known.found_existing) known.value_ptr.* = isOut(box);
}

fn isOut(box: *const box_tree.Box) bool {
    return box.style.position == .absolute or box.style.position == .fixed;
}

/// There was a layout: each container that has an anchor is scrolled by as much as that has moved. `moved` is told of those, and where they were.
pub fn follow(anchors: *Anchors, tree: *const Tree, frame: fragments.Frame, document: LayoutNode, positions: *scroll.Positions, page: *platform.Point, allocator: Allocator, context: anytype, comptime moved: fn (@TypeOf(context), LayoutNode, platform.Point) void) void {
    defer anchors.looked();
    var i = anchors.held.count();
    while (i > 0) {
        i -= 1;
        const node: LayoutNode = .{ .id = anchors.held.keys()[i] };
        const anchor = &anchors.held.values()[i];
        const by = stepOf(anchors, tree, frame, document, node, anchor, positions, page.*) orelse {
            anchor.deinit(allocator);
            anchors.held.swapRemoveAt(i);
            continue;
        };
        defer if (anchors.held.values()[i].instead) {
            anchors.held.values()[i].deinit(allocator);
            anchors.held.swapRemoveAt(i);
        };
        if (by.x == 0 and by.y == 0) continue;
        const at = if (node.id == document.id) page else positions.getPtr(node.id) orelse continue;
        const from = at.*;
        at.* = .{ .x = from.x + by.x, .y = from.y + by.y };
        if (at != page and at.x == 0 and at.y == 0) _ = positions.swapRemove(node.id);
        moved(context, node, from);
    }
}

/// How far the container of `node` is to be scrolled for its anchor; null where it has that no more.
fn stepOf(anchors: *const Anchors, tree: *const Tree, frame: fragments.Frame, document: LayoutNode, node: LayoutNode, anchor: *Anchor, positions: *const scroll.Positions, page: platform.Point) ?platform.Point {
    if (tree.root == box_tree.none) return null;
    const is_page = node.id == document.id;
    const index = if (is_page) box_tree.none else tree.of(node) orelse return null;
    if (!is_page and !fragments.isScrollContainer(tree, index)) return null;
    const scroller: Scroller = .of(tree, index, node, if (is_page) page else positions.get(node.id) orelse return null);
    if (scroller.blocks() == 0) return null;
    const at = tree.of(anchor.node) orelse return null;
    // The boxes around it are the same ones, and say what they said.
    var box = at;
    var k: usize = 0;
    while (box != box_tree.none) : (box = tree.get(box).parent) {
        if (!isElement(tree, box)) {
            if (box == index) break;
            continue;
        }
        if (k == anchor.path.len) return null;
        const now: Step = .of(tree.get(box));
        if (now.node.id != anchor.path[k].node.id or !now.isAs(&anchor.path[k]) or anchors.transformed.contains(now.node.id)) return null;
        k += 1;
        if (box == index) break;
    }
    if (box != index or k != anchor.path.len) return null;
    if (flowMoved(anchors, tree, index)) return null;
    const port = scroller.port(tree, frame.viewport);
    const start = scroller.startOf(rectOf(tree, at), port);
    const by = start - anchor.at;
    anchor.at = start;
    if (@abs(by) <= hair) return .{};
    return if (scroller.turn.crosses) .{ .x = by } else .{ .y = by };
}

/// Whether a box in `container`'s, or anywhere for the viewport, left the flow or came into it since the anchors were looked at.
fn flowMoved(anchors: *const Anchors, tree: *const Tree, container: Index) bool {
    var it = anchors.were_out.iterator();
    while (it.next()) |entry| {
        const index = tree.of(.{ .id = entry.key_ptr.* }) orelse continue;
        if (isOut(tree.get(index)) == entry.value_ptr.*) continue;
        if (container == box_tree.none) return true;
        var at = tree.get(index).parent;
        while (at != box_tree.none) : (at = tree.get(at).parent) if (at == container) return true;
    }
    return false;
}

fn isElement(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    return box.node_kind == .element and box.node.id != 0 and tree.of(box.node) == index;
}

/// The anchor node selection algorithm (2.1) for `scroller`, if it has no anchor.
/// `gone`: boxes that hold nothing, with what is in them.
fn choose(anchors: *Anchors, tree: *Tree, frame: fragments.Frame, scroller: Scroller, gone: []const u64, source: *const platform.LayoutSource, allocator: Allocator) Allocator.Error!void {
    if (anchors.held.contains(scroller.node.id)) return;
    // 1. None for one that says `overflow-anchor: none`. (The viewport's elements are asked where they are met.)
    if (scroller.index != box_tree.none and tree.get(scroller.index).style.overflow_anchor_none) return;
    // 2. "If S is not scrolled away from the origin of its scrolling area in its block flow direction, then do not select an anchor node for S."
    if (scroller.blocks() == 0) return;
    const port = scroller.port(tree, frame.viewport);
    var hints: platform.AnchorHints = .{};
    if (source.anchorHints) |ask| ask(source.context, scroller.node, .{ .width = port.width, .height = port.height }, &hints);
    // The optimal viewing region, where the contents have it.
    const region: fragments.Edges = .{
        .left = port.x + scroller.at.x + hints.padding[style_mod.left],
        .top = port.y + scroller.at.y + hints.padding[style_mod.top],
        .right = port.x + port.width + scroller.at.x - hints.padding[style_mod.right],
        .bottom = port.y + port.height + scroller.at.y - hints.padding[style_mod.bottom],
    };
    const search: Search = .{ .tree = tree, .scroller = scroller, .gone = gone };
    const found = found: {
        // 3. What is edited comes first, if it is seen, and no part of it or of what is around it is left out.
        if (hints.preferred.id != 0) if (search.priorityOf(hints.preferred, region)) |first| break :found first;
        // 4. Otherwise the first that is found among the children.
        break :found search.within(if (scroller.index == box_tree.none) box_tree.none else scroller.index, region) orelse return;
    };
    // What is around it, with what it says.
    var path: std.ArrayList(Step) = .empty;
    errdefer path.deinit(allocator);
    var at = found;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        if (isElement(tree, at)) try path.append(allocator, .of(tree.get(at)));
        if (at == scroller.index) break;
    }
    const steps = try path.toOwnedSlice(allocator);
    errdefer allocator.free(steps);
    try anchors.held.put(allocator, scroller.node.id, .{
        .node = tree.get(found).node,
        .at = scroller.startOf(rectOf(tree, found), port),
        .path = steps,
        .instead = gone.len != 0,
    });
}

const Search = struct {
    tree: *Tree,
    scroller: Scroller,
    gone: []const u64,

    const Seen = enum { nothing, part, all };

    /// Where the boxes of one parent are from. A long page has most of its boxes before the first that is seen, and each of those is passed by its own place and size alone.
    const Level = struct {
        parent: Index = box_tree.none,
        origin: ?box_tree.Origin = null,

        /// Whether nothing of a plain block is seen in `region`, nor of what is in it: `look` would say so, and nothing in it has its place by what is around it.
        fn isPassed(self: *Level, tree: *const Tree, index: Index, region: fragments.Edges) callconv(hot) bool {
            const box = tree.get(index);
            if (box.kind != .block or box.out_of_flow != .no or box.flags.offset or box.flags.escapes or !box.flags.overflow_valid or tree.has_turned) return false;
            if (self.origin == null or self.parent != box.parent) self.* = .{ .parent = box.parent, .origin = tree.flowOrigin(index) };
            const top = self.origin.?.y + box.y;
            return top + @max(box.height, box.extent_bottom) <= region.top or top >= region.bottom;
        }
    };

    /// The first anchor among what is in `parent`, none for the page: the candidate examination algorithm for each child. (The first element that is seen in part is it, or
    /// has it: so nothing behind that is looked at.)
    fn within(self: *const Search, parent: Index, region: fragments.Edges) ?Index {
        const tree = self.tree;
        var best: ?Index = null;
        var limit = parent;
        var at = if (parent == box_tree.none) tree.root else tree.get(parent).first_child;
        var shown = region;
        var level: Level = .{};
        while (true) {
            if (at == box_tree.none) return best;
            var goes_in = false;
            // (What has the contents of a box with other lines is as large as it is in its own space, and stands for nothing on the page.)
            if (level.isPassed(tree, at, shown)) {} else if (tree.get(at).html_role == .turned) goes_in = true else if (!self.isExcluded(at)) {
                const is_candidate = self.isCandidate(at);
                switch (self.look(at, shown)) {
                    // (What is positioned by a box around this one may be in view all the same. In one that clips, the browsers do not look for it.)
                    .nothing => goes_in = tree.get(at).flags.escapes and tree.get(at).style.overflow_x == .visible and tree.get(at).style.overflow_y == .visible,
                    .all => if (is_candidate) return at else {
                        goes_in = true;
                    },
                    .part => {
                        goes_in = !self.scrollsItself(at);
                        if (is_candidate) {
                            best = at;
                            limit = at;
                            if (scroll.shows(tree, at, tree.sizeOf(at))) |own| shown = common(shown, tree.cornerOf(at).edges(own.edges));
                        }
                    },
                }
            }
            if (goes_in and tree.get(at).first_child != box_tree.none) {
                at = tree.get(at).first_child;
                continue;
            }
            while (at != limit and tree.get(at).next_sibling == box_tree.none) {
                at = tree.get(at).parent;
                if (at == box_tree.none) return best;
            }
            if (at == limit) return best;
            at = tree.get(at).next_sibling;
        }
    }

    /// The anchor in `node`, or itself, if it is a viable candidate: in view, in the container, and nothing around it is left out. "If the priority candidate is a
    /// non-atomic inline element, then instead consider its nearest ancestor element that is not."
    fn priorityOf(self: *const Search, node: LayoutNode, region: fragments.Edges) ?Index {
        const tree = self.tree;
        var at = tree.of(node) orelse return null;
        while (!self.isCandidate(at)) {
            at = tree.get(at).parent;
            if (at == box_tree.none or at == self.scroller.index) return null;
        }
        var holder = at;
        while (holder != self.scroller.index) {
            if (holder == box_tree.none or self.isExcluded(holder)) return null;
            if (holder != at and self.scrollsItself(holder)) return null;
            holder = tree.get(holder).parent;
        }
        return switch (self.look(at, region)) {
            .nothing => null,
            .all => at,
            .part => if (self.scrollsItself(at)) at else self.within(at, region) orelse at,
        };
    }

    /// Whether the box may be an anchor: an element's that is no inline box, or a text's.
    fn isCandidate(self: *const Search, index: Index) bool {
        const box = self.tree.get(index);
        if (box.node_kind == .text) return box.node.id != 0;
        return box.kind != .inline_box and isElement(self.tree, index);
    }

    /// "An excluded subtree": one that says so, is fixed or sticks, or is positioned by what is around the container; and one that is gone.
    fn isExcluded(self: *const Search, index: Index) bool {
        const tree = self.tree;
        const box = tree.get(index);
        if (self.gone.len != 0 and box.node.id != 0 and std.mem.indexOfScalar(u64, self.gone, box.node.id) != null) return true;
        if (box.kind == .text) return false;
        if (box.style.overflow_anchor_none or box.style.position == .fixed or box.style.position == .sticky) return true;
        if (box.style.position != .absolute) return false;
        var at = tree.scrolledIn(index);
        while (at != box_tree.none and at != self.scroller.index) : (at = tree.scrolledIn(at)) {
            if (self.scrollsItself(at)) return true;
        }
        return at != self.scroller.index;
    }

    /// Whether what is in the box may be scrolled apart from the container that is looked at.
    fn scrollsItself(self: *const Search, index: Index) bool {
        const box = self.tree.get(index);
        if (box.style.content_visibility_hidden) return true;
        if (box.style.overflow_x == .visible and box.style.overflow_y == .visible) return false;
        if (!fragments.isScrollContainer(self.tree, index)) return false;
        const width, const height, const client = fragments.scrollingArea(self.tree, index);
        return width > client.width + 1 or height > client.height + 1;
    }

    /// How much of the box, and of what sticks out of it, is seen in `region`.
    fn look(self: *const Search, index: Index, region: fragments.Edges) Seen {
        const rect = boundsOf(self.tree, index);
        const right = rect.x + rect.width;
        const bottom = rect.y + rect.height;
        // (What takes no room is not seen: a space between two boxes, which has no line, or an empty element.)
        if (rect.width <= 0 or rect.height <= 0 or bottom <= region.top or rect.y >= region.bottom or right <= region.left or rect.x >= region.right) return .nothing;
        return if (rect.y >= region.top and bottom <= region.bottom and rect.x >= region.left and right <= region.right) .all else .part;
    }
};

fn common(a: fragments.Edges, b: fragments.Edges) fragments.Edges {
    return .{ .left = @max(a.left, b.left), .top = @max(a.top, b.top), .right = @min(a.right, b.right), .bottom = @min(a.bottom, b.bottom) };
}

/// The box on the page as the layout has it: around all of its lines, or of its pieces in columns.
fn rectOf(tree: *const Tree, index: Index) Rect {
    const box = tree.get(index);
    if (tree.piecesOf(index)) |pieces| return around(tree.cornerOf(index), pieces);
    if (box.kind != .inline_box and box.kind != .text) return tree.onPage(index);
    const frags = tree.fragmentsOf(box);
    return if (frags.len != 0) around(tree.flowOrigin(index), frags) else tree.flowOrigin(index).rect(.{ .x = box.x, .y = box.y });
}

fn around(origin: box_tree.Origin, rects: []const Rect) Rect {
    var out = origin.rect(rects[0]);
    for (rects[1..]) |own| {
        const one = origin.rect(own);
        const right = @max(out.x + out.width, one.x + one.width);
        const bottom = @max(out.y + out.height, one.y + one.height);
        out.x = @min(out.x, one.x);
        out.y = @min(out.y, one.y);
        out.width = right - out.x;
        out.height = bottom - out.y;
    }
    return out;
}

/// "The scroll anchoring bounding rect of a DOM node is its scrollable overflow rectangle": with what sticks out of it at its right and its bottom.
fn boundsOf(tree: *Tree, index: Index) Rect {
    const own = rectOf(tree, index);
    const box = tree.get(index);
    if (box.kind == .text) return own;
    const right, const bottom = fragments.reachesTo(tree, index);
    if (right <= box.width and bottom <= box.height) return own;
    const all = tree.cornerOf(index).rect(.{ .width = @max(box.width, right), .height = @max(box.height, bottom) });
    return around(.{}, &.{ own, all });
}
