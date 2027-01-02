//! Boxes that are placed by other boxes (CSS Anchor Positioning 1; GitHub #1749): `anchor()` and `anchor-size()` in the insets, the margins and
//! the sizes of an absolutely positioned box.
//!
//! The style of such a box has questions among the steps of its lengths (platform.LayoutAnchors). As the box is placed (block.zig
//! `placePositioned`) its anchors are where they will be: each of them was laid out before (2.3, "laid out strictly before"), and those that are
//! positioned themselves are placed first (`isReady`). So the questions are answered then, and the box is laid out with a style of its own in
//! which the answers stand (`settle`); that of its node is kept beside it (Tree.node_styles). A pass that lays out anything answers all of them
//! again, for every box may have moved an anchor.
//!
//! DEPARTURE from 3.3 (docs/deviations.md): a box with a default anchor is placed by where its anchors are seen as everything is scrolled now, and so again
//! after a scroll, as Chrome 159 has it once the scroll is over. By the text it remembers how far its anchors were scrolled when it was placed by them first,
//! and is moved by the difference (Firefox 162, Safari 27.3): how large it is and which fallback it has hangs on the way that was scrolled then. The text spares
//! a layout for each picture of a scroll that a thread of its own makes; a scroll is at its end at once here. One without a default anchor stays where it was
//! placed first, in all three and here, and so does a side that goes by another anchor in another scroll container. What sticks is where it is once the layout is done (sticky.zig): the box goes with its default anchor then
//! (`shiftOf`).
//!
//! Blink's layout answers the questions while it makes the style again for the box ("interleaved" with the layout),
//! with the anchors' places from the fragments (AnchorQuery); WebKit keeps the anchors' names in a map of the document's
//! (AnchorPositionEvaluator); Gecko has the box's frame ask for each function (AnchorPositioningUtils). (By their documents and their trackers.)

const std = @import("std");
const calculation = @import("calculation");
const dropping = @import("dropping");
const invariant = @import("invariant");
const sorting = @import("sorting");
const platform = @import("platform");
const block = @import("block.zig");
const box_tree = @import("box_tree.zig");
const columns = @import("columns.zig");
const fragments = @import("fragments.zig");
const moved = @import("moved.zig");
const scroll_mod = @import("scroll.zig");
const style_mod = @import("style.zig");
const turn_mod = @import("turn.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const LayoutAnchors = platform.LayoutAnchors;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const Point = platform.Point;
const Rect = platform.Rect;
const Tree = box_tree.Tree;
const Turn = turn_mod.Turn;

const none = box_tree.none;
const nan = std.math.nan(f64);
const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// What a tree knows of anchors.
pub const Known = struct {
    /// The boxes that have a name.
    named: std.AutoArrayHashMapUnmanaged(Index, void) = .empty,
    /// The absolutely positioned boxes that ask for an anchor.
    anchored: std.AutoArrayHashMapUnmanaged(Index, Anchored) = .empty,
    /// By node, for they outlive a box that a pass makes again: how far the anchors of one without a default anchor were scrolled when it was placed first.
    remembered: std.AutoArrayHashMapUnmanaged(u64, Remembered) = .empty,
    /// Which of its fallbacks a box was placed by, by node.
    chosen: std.AutoArrayHashMapUnmanaged(u64, Chosen) = .empty,
    /// By node: where the anchors are that stand in columns, for the boxes that do not: found once those are filled (`findParted`).
    parted: std.AutoArrayHashMapUnmanaged(u64, Rect) = .empty,
    /// Some style has an `anchor-scope`.
    has_scopes: bool = false,
    /// That of each `display: contents` element that has one, by node: no box says it. It counts as long as the element is one (`Tree.contents`).
    boxless: std.AutoArrayHashMapUnmanaged(u64, []const LayoutAnchors.Name) = .empty,
    /// How many of `anchored` nobody sees (`Anchored.is_unseen`).
    unseen: u32 = 0,
    /// What the pass reads the document from: what a box is in that has no box itself.
    source: ?*const platform.LayoutSource = null,
    /// How far everything is scrolled as the pass begins.
    scroll: Point = .{},
    positions: ?*const scroll_mod.Positions = null,
    document: platform.LayoutNode = .none,
    /// The top layer, the lowest element first, as `begin` read it.
    layers: std.ArrayList(platform.LayoutNode) = .empty,

    pub fn deinit(self: *Known, allocator: Allocator) void {
        self.named.deinit(allocator);
        self.anchored.deinit(allocator);
        for (self.remembered.values()) |*own| own.deinit(allocator);
        self.remembered.deinit(allocator);
        self.chosen.deinit(allocator);
        self.parted.deinit(allocator);
        self.forgetBoxless(allocator);
        self.boxless.deinit(allocator);
        self.layers.deinit(allocator);
    }

    /// The tree has no boxes any more. (What is remembered stays, for the same nodes may have some again: `forgetGone`.)
    pub fn clear(self: *Known, allocator: Allocator) void {
        dropping.all(&self.named);
        dropping.all(&self.anchored);
        self.unseen = 0;
        if (self.boxless.count() != 0) self.forgetBoxless(allocator);
        self.has_scopes = false;
    }

    fn forgetBoxless(self: *Known, allocator: Allocator) void {
        for (self.boxless.values()) |names| allocator.free(names);
        dropping.all(&self.boxless);
    }

    /// What `other` remembers, and how far everything is scrolled for it: for a layout of the same document that is compared with it.
    pub fn rememberAs(self: *Known, other: *const Known, allocator: Allocator) Allocator.Error!void {
        self.scroll = other.scroll;
        self.positions = other.positions;
        self.document = other.document;
        self.source = other.source;
        for (other.remembered.keys(), other.remembered.values()) |node, *its| {
            var copy = try its.clone(allocator);
            errdefer copy.deinit(allocator);
            const kept = try self.remembered.getOrPut(allocator, node);
            if (kept.found_existing) kept.value_ptr.deinit(allocator);
            kept.value_ptr.* = copy;
        }
        for (other.parted.keys(), other.parted.values()) |node, at| try self.parted.put(allocator, node, at);
        for (other.chosen.keys(), other.chosen.values()) |node, its| try self.chosen.put(allocator, node, its);
    }

    /// 6.5.1.1: "at the time that ResizeObserver events are determined and delivered, the box must record the last successful position option".
    pub fn note(self: *Known) void {
        for (self.chosen.values()) |*own| own.last = .{ .option = own.now.option, .style = own.now.style };
    }

    /// Box `index` is gone.
    pub fn drop(self: *Known, index: Index) void {
        _ = self.named.swapRemove(index);
        self.dropAnchored(index);
    }

    fn dropAnchored(self: *Known, index: Index) void {
        const gone = self.anchored.fetchSwapRemove(index) orelse return;
        self.unseen -= @intFromBool(gone.value.is_unseen);
    }

    /// Those that have no box now begin anew when they have one (3.3, "anchor recalculation point").
    pub fn forgetGone(self: *Known, tree: *const Tree, allocator: Allocator) void {
        var i = self.remembered.count();
        while (i > 0) {
            i -= 1;
            const index = tree.of(.{ .id = self.remembered.keys()[i] });
            if (index != null and self.anchored.contains(index.?)) continue;
            self.remembered.values()[i].deinit(allocator);
            self.remembered.swapRemoveAt(i);
        }
        i = self.chosen.count();
        while (i > 0) {
            i -= 1;
            const index = tree.of(.{ .id = self.chosen.keys()[i] });
            if (index == null or !self.anchored.contains(index.?)) self.chosen.swapRemoveAt(i);
        }
    }
};

/// A box that asks for anchors, as it was placed last.
pub const Anchored = struct {
    /// The box of its default anchor, and where that was seen as the box was placed.
    default: Index = none,
    at: Rect = .{},
    /// The same once the columns are filled that it may be in, for `shiftOf`.
    seen: Rect = .{},
    /// Which of the columns that it makes on the page are the box's area, from the left, and which of the rows; null without a `position-area`.
    area: ?[2][2]u8 = null,
    /// Which of its options it was placed by, 0 for its own style.
    way: u32 = 0,
    /// On which axes of the page it stands over the middle of it.
    centered: [2]bool = .{ false, false },
    /// Nobody sees it, as the last pass found (`noteSight`).
    is_unseen: bool = false,
};

/// By which option, 0 for the box's own style, it is placed `now`, and by which it was at the `last` frame (`Known.note`), and what the style was then: another one
/// begins anew (6.5.1, "fallback-sensitive changes").
const Chosen = struct {
    now: By,
    last: ?By = null,

    const By = struct { option: u32, style: u64 };
};

/// By the anchor's node: how much less it was scrolled than the box.
/// (Of a type of its own: a second user of the list of scrolled boxes (root.zig `positions`) would take its insertion out of line in every scroll.)
const Remembered = std.AutoArrayHashMapUnmanaged(u64, Offset);
const Offset = struct { x: f64, y: f64 };

/// `style` is box `index`'s from now on.
pub fn hear(tree: *Tree, allocator: Allocator, index: Index, style: *const LayoutStyle) Allocator.Error!void {
    const known = &tree.anchors;
    const says = style.anchors orelse {
        if (known.named.count() + known.anchored.count() != 0) known.drop(index);
        return;
    };
    if (says.name_count != 0) try known.named.put(allocator, index, {}) else _ = known.named.swapRemove(index);
    if (says.scope_count != 0) known.has_scopes = true;
    if ((says.question_count != 0 or says.default != .none or says.option_count != 0 or says.sight.no_overflow) and tree.get(index).out_of_flow.isPositioned()) {
        const own = try known.anchored.getOrPut(allocator, index);
        if (!own.found_existing) own.value_ptr.* = .{};
    } else known.dropAnchored(index);
}

/// `style` is that of `node`, a `display: contents` element, from now on.
pub fn hearBoxless(tree: *Tree, allocator: Allocator, node: u64, style: *const LayoutStyle) Allocator.Error!void {
    const known = &tree.anchors;
    const scopes: []const LayoutAnchors.Name = if (style.anchors) |says| says.scopesOf() else &.{};
    if (scopes.len == 0) {
        if (known.boxless.fetchSwapRemove(node)) |gone| allocator.free(gone.value);
        return;
    }
    const names = try allocator.dupe(LayoutAnchors.Name, scopes);
    errdefer allocator.free(names);
    const kept = try known.boxless.getOrPut(allocator, node);
    if (kept.found_existing) allocator.free(kept.value_ptr.*);
    kept.value_ptr.* = names;
    known.has_scopes = true;
}

/// A pass places the positioned boxes now: what they are asked for is known.
pub fn begin(ctx: *block.Context) Allocator.Error!void {
    const known = &ctx.tree.anchors;
    dropping.all(&known.layers);
    if (!ctx.tree.has_top_layer) return;
    const read = ctx.reader.source.topLayer orelse return;
    try known.layers.ensureTotalCapacity(ctx.allocator, 8);
    while (true) {
        const room = known.layers.allocatedSlice();
        const count = read(ctx.reader.source.context, known.document, room.ptr, @intCast(room.len));
        if (count <= room.len) {
            known.layers.items.len = count;
            return;
        }
        try known.layers.ensureTotalCapacity(ctx.allocator, count);
    }
}

/// The style that box `index` is placed by in its `way`, but for the tactics.
fn styleOf(tree: *const Tree, index: Index, way: u32) *const LayoutStyle {
    const own = tree.nodeStyle(index);
    if (way == 0) return own;
    const options = own.anchors.?.optionsOf();
    return if (way > options.len) own else options[way - 1].style orelse own;
}

const nothing_said: LayoutAnchors = .{};

fn saysOf(tree: *const Tree, index: Index, way: u32) *const LayoutAnchors {
    return styleOf(tree, index, way).anchors orelse &nothing_said;
}

/// The boxes that box `index` asks for, whichever of its options it takes, one after the other: one may come more than once.
const Targets = struct {
    tree: *const Tree,
    index: Index,
    way: u32 = 0,
    question: usize = 0,

    fn next(self: *Targets) ?Index {
        const options = (self.tree.nodeStyle(self.index).anchors orelse return null).optionsOf();
        while (self.way <= options.len) {
            if (self.way != 0 and options[self.way - 1].style == null) {
                self.way += 1;
                continue;
            }
            const says = saysOf(self.tree, self.index, self.way);
            const i = self.question;
            if (i > says.question_count) {
                self.way += 1;
                self.question = 0;
                continue;
            }
            self.question += 1;
            const name = if (i == 0) null else says.questionsOf()[i - 1].name;
            const target = if (name) |own| (if (own.name == 0) null else find(self.tree, self.index, says, own)) else defaultOf(self.tree, self.index, says);
            return target orelse continue;
        }
        return null;
    }
};

/// Whether each positioned box that one of the anchors of `index` is, or is in, is placed as it will be: one that such a box does not hold may stand where it was
/// met in it all the same. `isWaiting` says of one whether it is not.
pub fn isReady(tree: *const Tree, index: Index, waits: anytype) bool {
    var targets: Targets = .{ .tree = tree, .index = index };
    while (targets.next()) |target| {
        var at = target;
        while (at != none) : (at = tree.get(at).parent) {
            if (tree.get(at).out_of_flow.isPositioned() and waits.isWaiting(at)) return false;
        }
    }
    return true;
}

/// The default anchor of box `index` (2.4), which `says` it.
fn defaultOf(tree: *const Tree, index: Index, says: *const LayoutAnchors) ?Index {
    return switch (says.default) {
        .none => null,
        .auto => implicit: {
            const its = tree.of(says.implicit) orelse break :implicit null;
            break :implicit if (isAcceptable(tree, index, its)) its else null;
        },
        .named => find(tree, index, says, says.default_name),
        // "Uses the same default anchor element as the parent ... if any, and if that would be an acceptable anchor element."
        .match_parent => parent: {
            var around = tree.get(index).parent;
            while (around != none and tree.get(around).node.id == 0) around = tree.get(around).parent;
            if (around == none) break :parent null;
            const way = if (tree.anchors.anchored.getPtr(around)) |its| its.way else 0;
            const its = defaultOf(tree, around, saysOf(tree, around, way)) orelse break :parent null;
            break :parent if (isAcceptable(tree, index, its)) its else null;
        },
    };
}

/// 2.3: the anchor of `name` for box `index`, which `says` it: the nearest box around it that is acceptable, or the last one there is.
fn find(tree: *const Tree, index: Index, says: *const LayoutAnchors, name: LayoutAnchors.Name) ?Index {
    var around = tree.get(index).parent;
    while (around != none) : (around = tree.get(around).parent) if (isMatch(tree, index, says, around, name)) return around;
    var found: ?Index = null;
    for (tree.anchors.named.keys()) |box| {
        if (!isMatch(tree, index, says, box, name)) continue;
        if (found == null or isBefore(tree, found.?, box)) found = box;
    }
    return found;
}

fn isMatch(tree: *const Tree, index: Index, asks: *const LayoutAnchors, anchor: Index, name: LayoutAnchors.Name) bool {
    const says = tree.nodeStyle(anchor).anchors orelse return false;
    const own = for (says.namesOf()) |own| {
        // (Each of the two is kept to the same part of the page.)
        if (asks.finds(name, own) and (!tree.anchors.has_scopes and tree.drawings.count() == 0 or scopeOf(tree, anchor, own) == scopeAround(tree, index, own))) break true;
    } else false;
    return own and isAcceptable(tree, index, anchor);
}

/// The same of what is around box `index` alone.
fn scopeAround(tree: *const Tree, index: Index, name: LayoutAnchors.Name) u64 {
    const boxless = boxlessScope(tree, index, name);
    return if (boxless != 0) boxless else scopeOf(tree, tree.get(index).parent, name);
}

/// The nearest element, that of box `index` or around it, that keeps `name` to what is in it (2.2, "strictly matched"): its node; 0 where nothing does.
fn scopeOf(tree: *const Tree, index: Index, name: LayoutAnchors.Name) u64 {
    var at = index;
    while (at != none) : (at = tree.get(at).parent) {
        if (tree.nodeStyle(at).anchors) |says| if (keeps(says.scopesOf(), name)) return tree.get(at).node.id;
        const boxless = boxlessScope(tree, at, name);
        if (boxless != 0) return boxless;
    }
    return 0;
}

/// The nearest element without a box, between box `index` and the box that it is in, that keeps `name` to what is in it.
fn boxlessScope(tree: *const Tree, index: Index, name: LayoutAnchors.Name) u64 {
    const node = tree.get(index).node;
    if (node.id == 0) return 0;
    const parent = tree.get(index).parent;
    if (parent != none and tree.get(parent).isDrawing()) return scopeInDrawing(tree, node, name);
    if (tree.anchors.boxless.count() == 0) return 0;
    const source = tree.anchors.source orelse return 0;
    var around = source.parent(source.context, node);
    while (around.id != 0 and tree.contents.contains(around.id)) : (around = source.parent(source.context, around)) {
        if (tree.anchors.boxless.get(around.id)) |scopes| if (keeps(scopes, name)) return around.id;
    }
    return 0;
}

/// The same between a foreignObject element, `node`, and the svg element whose drawing it is in: nothing in a drawing has a box, and the layout reads no style of it but for this.
/// (So has it Firefox 162. In Chrome 159 what is in a drawing is no anchor of a box outside; Safari 27.3 was not asked.)
noinline fn scopeInDrawing(tree: *const Tree, node: platform.LayoutNode, name: LayoutAnchors.Name) u64 {
    const source = tree.anchors.source orelse return 0;
    var around = source.parent(source.context, node);
    while (around.id != 0 and tree.of(around) == null) : (around = source.parent(source.context, around)) {
        var style: platform.LayoutStyle = .{};
        if (!source.style(source.context, around, &style)) continue;
        if (style.anchors) |says| if (keeps(says.scopesOf(), name)) return around.id;
    }
    return 0;
}

fn keeps(scopes: []const LayoutAnchors.Name, name: LayoutAnchors.Name) bool {
    for (scopes) |own| if (own.tree == name.tree and (own.name == name.name or own.name == 0)) return true;
    return false;
}

/// 2.3, "acceptable anchor element": whether box `anchor` is laid out before the positioned box `index`, whatever is in them. What is skipped has no box.
fn isAcceptable(tree: *const Tree, index: Index, anchor: Index) bool {
    const holder = holderOf(tree, index);
    var at = anchor;
    // "The element generating possible anchor's containing block ... is an acceptable anchor element."
    while (at != holder and at != none) {
        const around = holderOf(tree, at);
        if (around == holder) {
            // "The same original containing block."
            const own = layerOf(tree, index);
            const its = layerOf(tree, at);
            if (own != its) return its < own;
            return !tree.get(at).out_of_flow.isPositioned() or (at != index and isBefore(tree, at, index));
        }
        at = around;
    }
    return false;
}

/// The containing block of box `index`: of one that stands across columns that is their container, whatever is around it there (CSS Multi-column Layout 1 6).
fn holderOf(tree: *const Tree, index: Index) Index {
    const container = if (tree.columns.count() == 0) none else columns.spannedBy(tree, tree.get(index));
    return if (container != none) container else tree.containingBlock(index);
}

/// Which box of the top layer `index` is, or is in: 0 for none, the lowest one 1.
fn layerOf(tree: *const Tree, index: Index) usize {
    const layers = tree.anchors.layers.items;
    if (layers.len == 0) return 0;
    var at = index;
    while (at != none) : (at = tree.get(at).parent) {
        if (!tree.get(at).style.top_layer) continue;
        const node = tree.get(at).node;
        for (layers, 1..) |its, place| if (its.id == node.id) return place;
    }
    return 0;
}

/// Whether box `a` comes before `b` in the tree, one that is around another before that one.
fn isBefore(tree: *const Tree, a: Index, b: Index) bool {
    if (a == b) return false;
    var one = a;
    var other = b;
    const deep = [2]u32{ depthOf(tree, a), depthOf(tree, b) };
    for (0..deep[0] -| deep[1]) |_| one = tree.get(one).parent;
    for (0..deep[1] -| deep[0]) |_| other = tree.get(other).parent;
    if (one == other) return deep[0] < deep[1];
    while (tree.get(one).parent != tree.get(other).parent) {
        one = tree.get(one).parent;
        other = tree.get(other).parent;
    }
    while (one != none) : (one = tree.get(one).next_sibling) if (one == other) return true;
    return false;
}

fn depthOf(tree: *const Tree, index: Index) u32 {
    var depth: u32 = 0;
    var at = tree.get(index).parent;
    while (at != none) : (at = tree.get(at).parent) depth += 1;
    return depth;
}

/// Where `anchor` is on the page for a box that is not in the columns that it is parted among: "the axis-aligned bounding rectangle of its box fragments".
fn placeOf(tree: *const Tree, anchor: Index) Rect {
    const box = tree.get(anchor);
    const on_lines = box.kind == .inline_box or box.kind == .text;
    const pieces: []const Rect = tree.piecesOf(anchor) orelse if (on_lines) tree.fragmentsOf(box) else &.{};
    if (!on_lines and pieces.len == 0) return tree.onPage(anchor);
    const origin = if (tree.piecesOf(anchor) != null) tree.cornerOf(anchor) else tree.flowOrigin(anchor);
    if (pieces.len == 0) return origin.rect(.{ .x = box.x, .y = box.y });
    var out = origin.rect(pieces[0]);
    for (pieces[1..]) |piece| {
        const its = origin.rect(piece);
        const end = [2]f64{ @max(out.x + out.width, its.x + its.width), @max(out.y + out.height, its.y + its.height) };
        out.x = @min(out.x, its.x);
        out.y = @min(out.y, its.y);
        out.width = end[0] - out.x;
        out.height = end[1] - out.y;
    }
    return out;
}

/// Whether box `index` is in the columns of a container, or across them: it stands elsewhere once those are filled. A positioned box that the container itself
/// holds is in none of them. Nor is one on paper that the initial containing block holds: its place says how far down all sheets together it is (columns.zig `placeOf`).
fn isParted(tree: *const Tree, index: Index) bool {
    if (tree.columns.count() == 0) return false;
    if (tree.sheets) |sheets| if (tree.get(index).out_of_flow.isPositioned() and tree.containingBlock(index) == sheets.page) return false;
    var inside = index;
    while (inside != none) {
        const around = holderOf(tree, inside);
        if (around != none and !tree.get(inside).out_of_flow.isPositioned() and tree.columns.contains(around)) return true;
        inside = around;
    }
    return false;
}

/// 2: "If the anchor box is fragmented, and the containing block is outside the relevant fragmentation context, the axis-aligned bounding rectangle of its box
/// fragments is used instead." The columns are filled last of all, and are now: whether an anchor of a box that is in none is elsewhere than that was placed by.
/// (APPROXIMATION: one in the columns of a container in other columns sees an anchor in those as if nothing were parted.)
pub fn findParted(tree: *Tree, allocator: Allocator) Allocator.Error!bool {
    const known = &tree.anchors;
    var any = false;
    for (known.anchored.keys()) |index| {
        if (isParted(tree, index)) continue;
        var targets: Targets = .{ .tree = tree, .index = index };
        while (targets.next()) |target| {
            if (!isParted(tree, target)) continue;
            const own = placeOf(tree, target);
            const at = if (tree.sheets) |sheets| sheets.downPage(tree, target, own) else own;
            const kept = try known.parted.getOrPut(allocator, tree.get(target).node.id);
            if (kept.found_existing and std.meta.eql(kept.value_ptr.*, at)) continue;
            kept.value_ptr.* = at;
            any = true;
        }
    }
    return any;
}

/// The layout is done: where each default anchor is seen from now on, for the boxes that go with it.
pub fn noteSeen(tree: *Tree, frame: fragments.Frame) void {
    const known = &tree.anchors;
    for (known.anchored.keys(), known.anchored.values()) |index, *own| {
        if (own.default == none) continue;
        own.seen = seenBy(tree, frame, index, own.default, null);
    }
}

/// The layout is done, and what sticks is where it sticks: which of the boxes here nobody sees, by their `position-visibility` (6.6). A scroll makes another pass where there are such
/// boxes, so this holds until then.
pub fn noteSight(tree: *Tree, frame: fragments.Frame) void {
    const known = &tree.anchors;
    for (known.anchored.values()) |*own| own.is_unseen = false;
    known.unseen = 0;
    // (The anchor of one may be another one, or in it, and is not seen then either.)
    for (0..known.anchored.count()) |_| {
        const before = known.unseen;
        for (known.anchored.keys(), known.anchored.values()) |index, *own| {
            if (own.is_unseen or !isUnseen(tree, frame, index, own)) continue;
            own.is_unseen = true;
            known.unseen += 1;
        }
        if (known.unseen == before) return;
    }
}

/// Whether nobody sees box `index` for what its own style, or that of a box that it is in, says in `position-visibility`: the "force-hidden" of the text, of which a
/// `visibility: visible` in it says nothing else.
pub fn isOutOfSight(tree: *const Tree, index: Index) bool {
    if (tree.anchors.unseen == 0) return false;
    var at = index;
    while (at != none) : (at = tree.get(at).parent) if (tree.anchors.anchored.getPtr(at)) |own| if (own.is_unseen) return true;
    return false;
}

fn isUnseen(tree: *const Tree, frame: fragments.Frame, index: Index, own: *const Anchored) bool {
    const style = tree.nodeStyle(index);
    const says = style.anchors orelse return false;
    if (own.default != none) {
        if (says.sight.anchor_visible and (tree.nodeStyle(own.default).visibility != .visible or isOutOfSight(tree, own.default) or isCutOff(tree, frame, index, own.default))) return true;
    } else if (says.sight.anchor_valid and asksForDefault(style, says)) return true;
    // (One that no pass has placed has its questions yet, and no place.)
    if (!says.sight.no_overflow or asksStill(tree.get(index).style)) return false;
    return !hasRoom(tree, index, block.roomOf(tree, frame.viewport, index));
}

/// Whether an inset of `style`, a box's, is not answered yet.
fn asksStill(style: *const LayoutStyle) bool {
    for (&style.inset) |*length| {
        if (length.step_count == 0) continue;
        for (style_mod.stepsOf(style)[length.first_step..][0..length.step_count]) |*step| if (step.kind == .question) return true;
    }
    return false;
}

/// "If the box references the default anchor box".
fn asksForDefault(style: *const LayoutStyle, says: *const LayoutAnchors) bool {
    if (says.area.is_said or style.align_self.by_anchor or style.justify_self.by_anchor) return true;
    for (says.questionsOf()) |*question| if (question.name.name == 0) return true;
    return false;
}

/// "Clipped by intervening boxes": whether a box between `anchor` and the containing block of box `index` shows nothing of it. APPROXIMATION: of its border box, where the text has its
/// ink overflow, and of what `overflow` and paint containment cut off, and not `clip-path`.
fn isCutOff(tree: *const Tree, frame: fragments.Frame, index: Index, anchor: Index) bool {
    const holder = tree.containingBlock(index);
    const matrices: moved.Matrices = .{ .tree = tree, .frame = frame };
    const scrolled = frame.scrolledBy(tree, anchor);
    var place = placeOf(tree, anchor);
    place.x -= scrolled.x;
    place.y -= scrolled.y;
    place = matrices.seen(anchor, place);
    var left_, var top_ = .{ place.x, place.y };
    var right_, var bottom_ = .{ place.x + place.width, place.y + place.height };
    var at = tree.scrolledIn(anchor);
    while (at != none and at != holder) : (at = tree.scrolledIn(at)) {
        const box = tree.get(at);
        const shown = scroll_mod.shows(tree, at, .{ .width = box.width, .height = box.height }) orelse continue;
        const edges = matrices.seenEdges(at, tree.cornerOf(at).scrolled(frame.scrolledBy(tree, at)).edges(shown.edges));
        left_ = @max(left_, edges.left);
        top_ = @max(top_, edges.top);
        right_ = @min(right_, edges.right);
        bottom_ = @min(bottom_, edges.bottom);
    }
    // "If anchor has non-zero area, it must also have a non-zero intersection area to be considered not fully clipped."
    return if (place.width > 0 and place.height > 0) right_ <= left_ or bottom_ <= top_ else right_ < left_ or bottom_ < top_;
}

/// Where `anchor` is seen, in the layout that box `index` is in: scrolled as `frame` says, and moved by the transforms between it and the containing block of
/// that one, "the axis-aligned bounding rectangle of the anchor box in the coordinate space of the absolutely positioned element's containing block" (2).
fn seenBy(tree: *const Tree, frame: fragments.Frame, index: Index, anchor: Index, stands: ?Rect) Rect {
    var place = stands orelse placeOf(tree, anchor);
    const own = frame.scrolledBy(tree, index);
    const its = frame.scrolledBy(tree, anchor);
    place.x -= its.x;
    place.y -= its.y;
    const holder = tree.containingBlock(index);
    if (tree.any_moved) {
        var at = anchor;
        const is_moved = while (at != none and at != holder) : (at = tree.get(at).parent) {
            if (tree.get(at).isTransformed()) break true;
        } else false;
        const matrices: moved.Matrices = .{ .tree = tree, .frame = frame };
        if (is_moved) {
            place = matrices.seen(anchor, place);
            // (One that is seen from its edge has no plane to count in.)
            if (holder != none) place = matrices.rectUnder(holder, place) orelse place;
        }
    }
    place.x += own.x;
    place.y += own.y;
    return place;
}

/// How much further `anchor` is scrolled than box `index` is, all scrolled as `frame` says.
fn scrolledBeside(tree: *const Tree, frame: fragments.Frame, index: Index, anchor: Index) Point {
    const own = frame.scrolledBy(tree, index);
    const its = frame.scrolledBy(tree, anchor);
    return .{ .x = its.x - own.x, .y = its.y - own.y };
}

/// What positioned box `index` is placed in and by, all of it as it lies on the page.
const Asking = struct {
    tree: *Tree,
    allocator: Allocator,
    index: Index,
    says: *const LayoutAnchors,
    /// Its containing block.
    room: Rect,
    room_mode: LayoutStyle.WritingMode,
    room_direction: LayoutStyle.Direction,
    own_mode: LayoutStyle.WritingMode,
    own_direction: LayoutStyle.Direction,
    default: ?Index,
    remembered: *Remembered,
    frame: fragments.Frame,
    /// How the option that is tried lies on the page beside the box's own style: a side of the page in that is `flip.side` of it here.
    flip: Turn = .{},

    /// Which side of the page a length is of, for an inset, and which axis it is on.
    const Asks = struct { inset: ?usize = null, axis: usize };

    fn targetOf(self: *const Asking, question: *const LayoutAnchors.Question) ?Index {
        return if (question.name.name == 0) self.default else find(self.tree, self.index, self.says, question.name);
    }

    /// Where it is seen, or was when a box without a default anchor was placed by it first.
    fn seen(self: *Asking, target: Index) Allocator.Error!Rect {
        const parted: ?Rect = if (self.tree.anchors.parted.count() == 0 or isParted(self.tree, self.index)) null else self.tree.anchors.parted.get(self.tree.get(target).node.id);
        var place = seenBy(self.tree, self.frame, self.index, target, parted);
        // (One other than the default anchor is where it is now if the same box scrolls the two, "compensates for scroll".)
        if (self.default) |default| if (target == default or scrollerOf(self.tree, target) == scrollerOf(self.tree, default)) return place;
        const now = scrolledBeside(self.tree, self.frame, self.index, target);
        const kept = try self.remembered.getOrPut(self.allocator, self.tree.get(target).node.id);
        if (!kept.found_existing) kept.value_ptr.* = .{ .x = now.x, .y = now.y };
        // (As it was scrolled then, and not as it is now.)
        place.x += now.x - kept.value_ptr.x;
        place.y += now.y - kept.value_ptr.y;
        return place;
    }

    /// NaN: "unresolvable".
    fn answer(self: *Asking, question: *const LayoutAnchors.Question, asks: Asks) Allocator.Error!f64 {
        const target = self.targetOf(question) orelse return nan;
        const at = try self.seen(target);
        // (6.5.2: "change the specified side in anchor() functions to maintain the same relative relationship to the new direction that they had to the old", and
        // the axis of an anchor-size(). So it is asked as it was said, and what comes of it is turned.)
        const asked_axis: usize = if (self.flip.crosses) 1 - asks.axis else asks.axis;
        if (question.what.isSize()) return self.sizeOf(question.what, at, asked_axis);
        const to = asks.inset orelse return nan;
        const inset = for (0..4) |side| {
            if (self.flip.side(side) == to) break side;
        } else invariant.fail(@src(), "a side is turned to one of the four");
        const axis: block.Axis = if (asked_axis == 0) .across else .down;
        const near: usize = if (asked_axis == 0) left else top;
        const starts_last = switch (question.what) {
            .self_start, .self_end => block.beginsLast(self.own_mode, self.own_direction, axis),
            else => block.beginsLast(self.room_mode, self.room_direction, axis),
        };
        // From its left or its top one to the other: 0 to 1.
        const own_part: f64 = switch (question.what) {
            .part => if (starts_last) 1 - question.part else question.part,
            .self_start => if (starts_last) 1 else 0,
            .self_end => if (starts_last) 0 else 1,
            .inside => if (inset == near) 0 else 1,
            .outside => if (inset == near) 1 else 0,
            .top, .left => if (@as(usize, if (question.what == .top) top else left) == near) 0 else return nan,
            .bottom, .right => if (@as(usize, if (question.what == .bottom) bottom else right) == near ^ 2) 1 else return nan,
            else => invariant.fail(@src(), "only a side of its own is on an axis"),
        };
        const near_here: usize = if (asks.axis == 0) left else top;
        const part = if (self.flip.side(near) == near_here) own_part else 1 - own_part;
        const edge = if (asks.axis == 0) at.x + part * at.width else at.y + part * at.height;
        const from = if (asks.axis == 0) self.room.x else self.room.y;
        const length = if (asks.axis == 0) self.room.width else self.room.height;
        return if (to == near_here) edge - from else from + length - edge;
    }

    /// 5.1: how large it is on the axis that is named, or on that of the length that asks.
    fn sizeOf(self: *const Asking, what: LayoutAnchors.Question.What, at: Rect, axis: usize) f64 {
        const is_across = switch (what) {
            .size => axis == 0,
            .width => true,
            .height => false,
            .@"inline" => block.isAlongLines(self.room_mode, .across),
            .block => !block.isAlongLines(self.room_mode, .across),
            .self_inline => block.isAlongLines(self.own_mode, .across),
            .self_block => !block.isAlongLines(self.own_mode, .across),
            else => invariant.fail(@src(), "only a size is asked of an axis so"),
        };
        return if (is_across != self.flip.crosses) at.width else at.height;
    }
};

/// Positioned box `index` is placed by its anchors, in the first of its ways that has room (6.5).
pub fn putInPlace(ctx: *block.Context, index: Index) Allocator.Error!void {
    const tree = ctx.tree;
    const known = &tree.anchors;
    const node = tree.get(index).node.id;
    const kept = try known.remembered.getOrPut(ctx.allocator, node);
    if (!kept.found_existing) kept.value_ptr.* = .empty;
    const style = tree.nodeStyle(index);
    const options = style.anchors.?.optionsOf();
    if (options.len == 0) {
        try settle(ctx, index, 0, known.remembered.getPtr(node).?);
        return block.placeAsSaid(ctx, index);
    }
    const mark = style_mod.hashStyle(style);
    const was = if (known.chosen.get(node)) |own| own.last else null;
    const last: ?u32 = if (was) |own| (if (own.style == mark and own.option <= options.len) own.option else null) else null;
    // "A hypothetical anchor recalculation point is calculated, and the resulting hypothetical remembered scroll offsets are used."
    var now: Remembered = .empty;
    defer now.deinit(ctx.allocator);
    const ways = try inOrder(ctx, index, options.len, &now);
    defer ctx.allocator.free(ways);
    var found: ?u32 = null;
    if (last) |way| if (try fits(ctx, index, way, &now)) {
        found = way;
    };
    if (found == null) for (ways) |way| {
        if (last != null and way == last.?) continue;
        if (try fits(ctx, index, way, &now)) {
            found = way;
            break;
        }
    };
    // "Return current styles."
    const way = found orelse last orelse 0;
    try known.chosen.put(ctx.allocator, node, .{ .now = .{ .option = way, .style = mark }, .last = was });
    const own = known.remembered.getPtr(node).?;
    if (last == null or way != last.?) {
        std.mem.swap(Remembered, own, &now);
    }
    try settle(ctx, index, way, own);
    return block.placeAsSaid(ctx, index);
}

/// 6.2: the box's own style and its options, as they are tried: those that leave the most room first, where the order says so.
fn inOrder(ctx: *block.Context, index: Index, count: usize, now: *Remembered) Allocator.Error![]u32 {
    const Way = struct { option: u32, room: f64 };
    const out = try ctx.allocator.alloc(u32, count + 1);
    errdefer ctx.allocator.free(out);
    for (out, 0..) |*way, i| way.* = @intCast(i);
    const tree = ctx.tree;
    const order = tree.nodeStyle(index).anchors.?.order;
    if (order == .normal) return out;
    const space = tree.spaceOf(index);
    const lines_across = block.isAlongLines(Turn.of(block.wholeRoomOf(tree, ctx.viewport, index).writing_mode).within(space).mode(), .across);
    const by_width = switch (order) {
        .normal => invariant.fail(@src(), "no order is asked for"),
        .most_width => true,
        .most_height => false,
        .most_inline_size => lines_across,
        .most_block_size => !lines_across,
    };
    const ways = try ctx.allocator.alloc(Way, out.len);
    defer ctx.allocator.free(ways);
    for (ways, 0..) |*way, i| {
        var room: Rect = undefined;
        try settleOr(ctx, index, @intCast(i), now, &room);
        way.* = .{ .option = @intCast(i), .room = if (by_width != space.crosses) room.width else room.height };
    }
    sorting.stable(Way, ways, {}, struct {
        fn lessThan(_: void, a: Way, b: Way) bool {
            return a.room > b.room;
        }
    }.lessThan);
    for (out, ways) |*to, way| to.* = way.option;
    return out;
}

/// The inset-modified containing block of positioned box `index`, "treating auto inset values as zero"; of less than no size where its insets leave less.
fn roomOf(style: *const LayoutStyle, cb: block.Room) Rect {
    var insets: [4]f64 = undefined;
    for (&insets, &style.inset, 0..) |*to, inset, side| to.* = style_mod.resolveOr(style, inset, if (side == left or side == right) cb.width else cb.height, 0);
    return .{ .x = cb.x + insets[left], .y = cb.y + insets[top], .width = cb.width - insets[left] - insets[right], .height = cb.height - insets[top] - insets[bottom] };
}

/// 6.5: whether the margin box of positioned box `index`, placed by `way`, is in its inset-modified containing block. It is placed so.
fn fits(ctx: *block.Context, index: Index, way: u32, now: *Remembered) Allocator.Error!bool {
    const tree = ctx.tree;
    if (way != 0 and tree.nodeStyle(index).anchors.?.optionsOf()[way - 1].is_none) return false;
    try settle(ctx, index, way, now);
    try block.placeAsSaid(ctx, index);
    return hasRoom(tree, index, block.roomOf(tree, ctx.viewport, index));
}

/// The same of where it is, in containing block `cb`.
fn hasRoom(tree: *const Tree, index: Index, cb: block.Room) bool {
    const room = roomOf(tree.get(index).style, cb);
    // "If cb rect was negative-size in either axis and corrected into zero-size, continue."
    if (room.width < 0 or room.height < 0) return false;
    const box = tree.get(index);
    const at = tree.cornerOf(index);
    const x = at.x - box.margin[left];
    const y = at.y - box.margin[top];
    // (What is left of the digits when places are added up: 1/64 px, as the browsers count.)
    const hair = 1.0 / 64.0;
    return x >= room.x - hair and y >= room.y - hair and
        x + box.margin[left] + box.width + box.margin[right] <= room.x + room.width + hair and
        y + box.margin[top] + box.height + box.margin[bottom] <= room.y + room.height + hair;
}

/// How the tactics of `option` turn what is on the page over (6.1), one after the other: "logical directions are resolved against the writing mode of the
/// containing block".
fn flipOf(option: *const LayoutAnchors.Option, mode: LayoutStyle.WritingMode, direction: LayoutStyle.Direction) Turn {
    var all: Turn = .{};
    const lines_across = block.isAlongLines(mode, .across);
    for (option.tactics[0..option.tactic_count]) |tactic| {
        const one: Turn = switch (tactic) {
            .flip_x => .{ .from_right = true },
            .flip_y => .{ .from_below = true },
            .flip_inline => if (lines_across) .{ .from_right = true } else .{ .from_below = true },
            .flip_block => if (lines_across) .{ .from_below = true } else .{ .from_right = true },
            // "Swaps the values of the start properties with each other, and the end properties with each other."
            .flip_start => start: {
                const across: usize = if (block.beginsLast(mode, direction, .across)) right else left;
                const down: usize = if (block.beginsLast(mode, direction, .down)) bottom else top;
                const is_far = (across == right) != (down == bottom);
                break :start .{ .crosses = true, .from_right = is_far, .from_below = is_far };
            },
        };
        all = all.within(one);
    }
    return all;
}

/// `out`, the style of a box whose space lies as `space` on the page, turned over as `flip` says (6.5.2, "execute a try-tactic"). `mode` and `direction` are
/// those of its containing block on the page.
fn flipStyle(out: *LayoutStyle, flip: Turn, space: Turn, mode: LayoutStyle.WritingMode, direction: LayoutStyle.Direction) void {
    if (flip.isNone()) return;
    out.inset = space.sidesIn(LayoutLength, flip.sidesOut(LayoutLength, space.sidesOut(LayoutLength, out.inset)));
    out.margin = space.sidesIn(LayoutLength, flip.sidesOut(LayoutLength, space.sidesOut(LayoutLength, out.margin)));
    if (flip.crosses) {
        std.mem.swap(LayoutLength, &out.width, &out.height);
        std.mem.swap(LayoutLength, &out.min_width, &out.min_height);
        std.mem.swap(LayoutLength, &out.max_width, &out.max_height);
        std.mem.swap(platform.LayoutAlign, &out.justify_self, &out.align_self);
    }
    // An end stays an end where the start of the one axis has come to the start of the other.
    for ([_]block.Axis{ .across, .down }) |axis| {
        const start = startSide(mode, direction, axis);
        const to: block.Axis = if (flip.crosses) (if (axis == .across) .down else .across) else axis;
        const turned = if (block.isAlongLines(mode, to)) &out.justify_self else &out.align_self;
        // (There is neither left nor right on the other axis.)
        if (flip.crosses and axis == .across and (turned.position == .left or turned.position == .right)) {
            turned.position = if (flip.side(if (turned.position == .left) left else right) == startSide(mode, direction, to)) .start else .end;
            continue;
        }
        if (flip.side(start) == startSide(mode, direction, to)) continue;
        turned.position = switch (turned.position) {
            .start => .end,
            .end => .start,
            .self_start => .self_end,
            .self_end => .self_start,
            .flex_start => .flex_end,
            .flex_end => .flex_start,
            .left => .right,
            .right => .left,
            else => |same| same,
        };
    }
}

fn startSide(mode: LayoutStyle.WritingMode, direction: LayoutStyle.Direction, axis: block.Axis) usize {
    const is_last = block.beginsLast(mode, direction, axis);
    return if (axis == .across) (if (is_last) right else left) else if (is_last) bottom else top;
}

/// Positioned box `index` has its lengths by its anchors as those are now, in its `way`: 0 is its own style.
fn settle(ctx: *block.Context, index: Index, way: u32, remembered: *Remembered) Allocator.Error!void {
    return settleOr(ctx, index, way, remembered, null);
}

/// The same; or only how much room it has so, in `room`.
fn settleOr(ctx: *block.Context, index: Index, way: u32, remembered: *Remembered, room_only: ?*Rect) Allocator.Error!void {
    const tree = ctx.tree;
    const own = tree.anchors.anchored.getPtr(index) orelse return;
    const style = tree.nodeStyle(index);
    const option: LayoutAnchors.Option = if (way == 0) .{} else style.anchors.?.optionsOf()[way - 1];
    // What an `@position-try` rule makes of it (6.4), or the box's own.
    const by = styleOf(tree, index, way);
    const says = saysOf(tree, index, way);
    const space = tree.spaceOf(index);
    own.way = way;
    own.default = defaultOf(tree, index, says) orelse none;
    own.area = null;
    const whole = block.wholeRoomOf(tree, ctx.viewport, index);
    var asking: Asking = .{
        .tree = tree,
        .allocator = ctx.allocator,
        .index = index,
        .says = says,
        .room = undefined,
        .room_mode = Turn.of(whole.writing_mode).within(space).mode(),
        .room_direction = whole.direction,
        .own_mode = Turn.of(style.writing_mode).within(space).mode(),
        .own_direction = style.direction,
        .default = if (own.default == none) null else own.default,
        .remembered = remembered,
        .frame = .{ .viewport = ctx.viewport, .quirks = ctx.quirks, .scroll = tree.anchors.scroll, .positions = tree.anchors.positions },
    };
    asking.flip = flipOf(&option, asking.room_mode, asking.room_direction);
    if (asking.default) |default| {
        own.at = try asking.seen(default);
        const area = if (option.area.is_said) &option.area else &says.area;
        if (area.is_said) {
            const tracks = tracksOf(&asking, area);
            // (As it lies on the page once it is turned over.)
            for (0..2) |axis| {
                const to: usize = if (asking.flip.crosses) 1 - axis else axis;
                const is_far = if (to == 0) asking.flip.from_right else asking.flip.from_below;
                if (axis == 0) own.area = .{ .{ 0, 2 }, .{ 0, 2 } };
                own.area.?[to] = if (is_far) .{ 2 - tracks[axis][1], 2 - tracks[axis][0] } else tracks[axis];
            }
        }
    }
    const cb = areaIn(tree, index, whole);
    asking.room = space.rect(.{ .x = cb.x, .y = cb.y, .width = cb.width, .height = cb.height });
    var out = style.*;
    var steps: std.ArrayList(platform.LayoutStep) = .empty;
    defer steps.deinit(ctx.allocator);
    try steps.appendSlice(ctx.allocator, style_mod.stepsOf(style));
    if (by != style) {
        // (As the space sees it that the box is in: box_tree.zig has the box's own so.)
        var turned = by.*;
        if (!space.isNone()) turn_mod.turnStyle(&turned, space);
        // (Its steps come behind those of the box's own style.)
        const behind = steps.items.len;
        try steps.appendSlice(ctx.allocator, style_mod.stepsOf(by));
        inline for (.{ "inset", "margin" }) |name| for (&@field(out, name), &@field(turned, name)) |*to, *from| {
            to.* = movedBehind(from, behind);
        };
        inline for (.{ "width", "min_width", "max_width", "height", "min_height", "max_height" }) |name| @field(out, name) = movedBehind(&@field(turned, name), behind);
        out.justify_self = by.justify_self;
        out.align_self = by.align_self;
    }
    const said_steps = try ctx.allocator.dupe(platform.LayoutStep, steps.items);
    defer ctx.allocator.free(said_steps);
    flipStyle(&out, asking.flip, space, asking.room_mode, asking.room_direction);
    if (tree.collapsing.contains(index)) {
        // (A table's borders are what it and its cells have made of them: table_borders.zig.)
        out.border = tree.get(index).style.border;
        out.border_hidden = tree.get(index).style.border_hidden;
    }
    const answers = try ctx.allocator.alloc(f64, says.question_count);
    defer ctx.allocator.free(answers);
    for (0..4) |i| {
        const side = space.side(i);
        const axis: usize = if (side == left or side == right) 0 else 1;
        try answerIn(&asking, said_steps, &out.inset[i], .{}, .{ .inset = side, .axis = axis }, &steps, answers);
        try answerIn(&asking, said_steps, &out.margin[i], .fixed(0), .{ .axis = axis }, &steps, answers);
    }
    for ([_]*LayoutLength{ &out.width, &out.min_width, &out.max_width, &out.height, &out.min_height, &out.max_height }, 0..) |length, i|
        try answerIn(&asking, said_steps, length, if (i % 3 == 2) .{ .kind = .none } else .{}, .{ .axis = @intFromBool((i >= 3) != space.crosses) }, &steps, answers);
    out.steps = steps.items.ptr;
    out.step_count = std.math.cast(u16, steps.items.len) orelse std.math.maxInt(u16);
    own.centered = .{ false, false };
    if (own.default != none) {
        alignBy(&asking, own.area, cb, &out);
        for ([_]block.Axis{ .across, .down }, 0..) |axis, i| own.centered[if (space.crosses) 1 - i else i] = (if (block.isAlongLines(cb.writing_mode, axis)) out.justify_self else out.align_self).by_anchor;
    }
    if (room_only) |room| {
        room.* = roomOf(&out, cb);
        return;
    }
    const new = try tree.styles.intern(ctx.allocator, &out);
    const was = tree.get(index).style;
    if (new == was) return tree.styles.release(ctx.allocator, new);
    // (What its insets leave is the most that its contents take, and no cache knows of it.)
    var moved_alone = new.*;
    moved_alone.inset = was.inset;
    const is_moved = style_mod.sameStyle(&moved_alone, was);
    tree.mark(index);
    try tree.useStyle(ctx.allocator, index, new);
    if (!is_moved) try outdateIn(ctx, index);
    if (tree.has_columns) columns.forgetAround(tree, index);
}

/// Box `index` has other sizes than it was laid out with last, and may have those again before the pass is over: all that is in it is laid out anew. (What some box
/// answered is held to one question alone, and the one before may have been of the other sizes: a table in a cell of a height that this decides.)
fn outdateIn(ctx: *const block.Context, index: Index) Allocator.Error!void {
    const tree = ctx.tree;
    var it = tree.children(index);
    while (it.next()) |child| {
        // (Those are placed after this one, and look for themselves.)
        if (tree.get(child).out_of_flow.isPositioned()) {
            if (tree.has_turned) _ = try outdateRooms(ctx, child);
            continue;
        }
        tree.mark(child);
        _ = forgetRoom(tree, child);
        try outdateIn(ctx, child);
    }
}

/// How long the lines are of a turned box in `index`, or of this one, may be of a height that is another one now, however far out (incremental.zig `markRooms`).
/// Whether one is laid out again for that, with all that is around it in `index`.
noinline fn outdateRooms(ctx: *const block.Context, index: Index) Allocator.Error!bool {
    const tree = ctx.tree;
    var any = forgetRoom(tree, index);
    var it = tree.children(index);
    // counted recursion: the boxes of a tree, each once.
    while (it.next()) |child| any = try outdateRooms(ctx, child) or any;
    if (!any) return false;
    tree.mark(index);
    // (Positioned boxes are placed one by one, those in one another too.)
    if (tree.get(index).out_of_flow.isPositioned()) if (ctx.fresh) |fresh| try fresh.marks(index);
    return true;
}

fn forgetRoom(tree: *Tree, index: Index) bool {
    if (tree.get(index).html_role != .turned) return false;
    const item = tree.itemOf(index) orelse return false;
    if (std.math.isNan(item.measured.available_height)) return false;
    item.measured.available_height = nan;
    return true;
}

/// `length` with its steps behind `count` others.
fn movedBehind(length: *const LayoutLength, count: usize) LayoutLength {
    var out = length.*;
    if (out.step_count != 0) out.first_step = std.math.cast(u16, out.first_step + count) orelse return .{};
    return out;
}

/// 3.1.2: the columns of the page that `area` has, from the left, and its rows from the top.
fn tracksOf(asking: *const Asking, area: *const LayoutAnchors.Area) [2][2]u8 {
    var out: [2][2]u8 = .{ .{ 0, 2 }, .{ 0, 2 } };
    for ([_]*const LayoutAnchors.Area.Part{ &area.first, &area.second }) |part| {
        const is_across = switch (part.axis) {
            .x => true,
            .y => false,
            .@"inline" => block.isAlongLines(asking.room_mode, .across),
            .block => !block.isAlongLines(asking.room_mode, .across),
            .self_inline => block.isAlongLines(asking.own_mode, .across),
            .self_block => !block.isAlongLines(asking.own_mode, .across),
        };
        const axis: block.Axis = if (is_across) .across else .down;
        const is_last = switch (part.from) {
            .page => false,
            .container => block.beginsLast(asking.room_mode, asking.room_direction, axis),
            .itself => block.beginsLast(asking.own_mode, asking.own_direction, axis),
        };
        out[@intFromBool(!is_across)] = if (is_last) .{ 2 - part.high, 2 - part.low } else .{ part.low, part.high };
    }
    return out;
}

/// 3.1.1: the part of `room`, the containing block of positioned box `index`, that its `position-area` is; all of it where it has none.
pub fn areaIn(tree: *const Tree, index: Index, room: block.Room) block.Room {
    const own = tree.anchors.anchored.getPtr(index) orelse return room;
    const area = own.area orelse return room;
    const space = tree.spaceOf(index);
    const all = space.rect(.{ .x = room.x, .y = room.y, .width = room.width, .height = room.height });
    // "The start edge of the box's pre-modification containing block, or the start edge of the default anchor box if that is more start-ward."
    const lines = [2][4]f64{
        .{ @min(all.x, own.at.x), own.at.x, own.at.x + own.at.width, @max(all.x + all.width, own.at.x + own.at.width) },
        .{ @min(all.y, own.at.y), own.at.y, own.at.y + own.at.height, @max(all.y + all.height, own.at.y + own.at.height) },
    };
    const from = [2]f64{ lines[0][area[0][0]], lines[1][area[1][0]] };
    const to = [2]f64{ lines[0][area[0][1] + 1], lines[1][area[1][1] + 1] };
    const seen = space.back().rect(.{ .x = from[0], .y = from[1], .width = to[0] - from[0], .height = to[1] - from[1] });
    var out = room;
    out.x, out.y, out.width, out.height = .{ seen.x, seen.y, seen.width, seen.height };
    return out;
}

/// Where the middle of the default anchor of positioned box `index` is, as the space sees it that this one is in; null where it has none.
pub fn middleOf(tree: *const Tree, index: Index) ?Point {
    const own = tree.anchors.anchored.getPtr(index) orelse return null;
    if (own.default == none) return null;
    const at = tree.spaceOf(index).back().rect(own.at);
    return .{ .x = at.x + at.width / 2, .y = at.y + at.height / 2 };
}

/// What `position-area` and `anchor-center` make of the insets, the margins and the alignment of a box that has a default anchor (3.1, 4.1, 4.2): `out`, its
/// style, in `room`.
fn alignBy(asking: *const Asking, area: ?[2][2]u8, room: block.Room, out: *LayoutStyle) void {
    const space = asking.tree.spaceOf(asking.index);
    for ([_]block.Axis{ .across, .down }) |axis| {
        const asked = if (block.isAlongLines(room.writing_mode, axis)) &out.justify_self else &out.align_self;
        const near: usize = if (axis == .across) left else top;
        const far = near ^ 2;
        const is_near = out.inset[near].kind == .auto;
        const is_far = out.inset[far].kind == .auto;
        if (area) |tracks| if (asked.position == .normal or asked.position == .auto) {
            // Its first and its last track here, as they come on this axis.
            const on_page: usize = if ((axis == .across) != space.crosses) 0 else 1;
            const is_turned = if (on_page == 0) space.from_right else space.from_below;
            const own: [2]u8 = if (is_turned) .{ 2 - tracks[on_page][1], 2 - tracks[on_page][0] } else tracks[on_page];
            const first: platform.LayoutAlign.Position, const last: platform.LayoutAlign.Position = if (block.beginsLast(room.writing_mode, room.direction, axis)) .{ .end, .start } else .{ .start, .end };
            asked.* = if (is_near != is_far)
                // "The default alignment is instead towards the edge with the non-auto inset; and this is an unsafe alignment."
                .{ .position = if (is_far) first else last, .unsafe = true }
            else if (own[0] == own[1] and own[0] == 1) .{ .position = .center } else if (own[0] == 0 and own[1] == 2) .{ .position = .center, .by_anchor = true } else
                // "Toward the non-specified side track."
                .{ .position = if (own[0] == 0) last else first };
        };
        if (area == null and !asked.by_anchor) continue;
        for ([_]usize{ near, far }) |side| {
            if (out.inset[side].kind == .auto) out.inset[side] = .fixed(0);
            if (out.margin[side].kind == .auto) out.margin[side] = .fixed(0);
        }
    }
}

/// `length`, whose steps are of `said_steps`, has the answers of its questions in it; it is `initial` where one has none (3.2.1, "invalid at computed-value time").
fn answerIn(asking: *Asking, said_steps: []const platform.LayoutStep, length: *LayoutLength, initial: LayoutLength, asks: Asking.Asks, steps: *std.ArrayList(platform.LayoutStep), answers: []f64) Allocator.Error!void {
    if (length.step_count == 0) return;
    const own = said_steps[length.first_step..][0..length.step_count];
    var any = false;
    for (own) |*step| if (step.kind == .question) {
        any = true;
        const number: usize = @intFromFloat(step.px);
        answers[number] = try asking.answer(&asking.says.questionsOf()[number], asks);
    };
    if (!any) return;
    const kind = length.kind;
    const says_room = length.says_room;
    var list: calculation.List = .begin(steps, asking.allocator);
    const is_known = list.answer(own, answers) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooDeep => false,
    };
    length.* = if (is_known) said(&list) else initial;
    if (!is_known) dropping.from(steps, list.start);
    if (is_known and says_room) {
        length.kind = kind;
        length.says_room = true;
    }
}

/// The length that is made of the steps of `list` (platform.LayoutLength), whose last ones they are.
fn said(list: *calculation.List) LayoutLength {
    const made = list.made();
    const has_percent = for (made) |*step| {
        if (step.kind == .value and step.percent != 0) break true;
    } else false;
    if (made.len > 1 and has_percent and list.start + made.len <= std.math.maxInt(u16)) return .{ .kind = .length, .has_percent = true, .first_step = @intCast(list.start), .step_count = @intCast(made.len) };
    const sum: platform.LayoutStep = if (made.len == 1) made[0] else .{ .px = calculation.evaluate(made, 0) };
    dropping.from(list.steps, list.start);
    if (std.math.isNan(sum.px + sum.percent)) return .{ .kind = .length, .has_percent = has_percent };
    const most = platform.max_layout_length;
    return .{ .kind = .length, .has_percent = has_percent, .px = std.math.clamp(sum.px, -most, most), .percent = std.math.clamp(sum.percent, -most, most) };
}

/// Whether a scroll moves a box that is placed by an anchor.
pub fn moves(tree: *const Tree) bool {
    return tree.anchors.anchored.count() != 0;
}

/// 3.3, the default scroll shift: how far positioned box `index` is from where the layout has it, as `frame` is scrolled. What its default anchor has been moved
/// by since the layout, as a sticky box or as one that is placed by an anchor, is in it.
pub fn shiftOf(tree: *Tree, frame: fragments.Frame, index: Index, own: *const Anchored) Point {
    if (own.default == none) return .{};
    const now = seenBy(tree, frame, index, own.default, null);
    // (Its containing block may have been moved itself, with the box in it.)
    const around = movedBy(tree, tree.containingBlock(index));
    const by: Point = .{ .x = now.x - own.seen.x - around.x, .y = now.y - own.seen.y - around.y };
    if (by.x == 0 and by.y == 0) return by;
    return tree.spaceOf(index).back().point(.{
        .x = if (followsOn(tree, index, own.default, .across)) by.x else 0,
        .y = if (followsOn(tree, index, own.default, .down)) by.y else 0,
    });
}

/// "Compensates for scroll" on `axis` of the page: "at least one anchor() function on abspos's used inset properties in the axis refers to a target anchor element
/// with the same nearest scroll container ancestor with that axis as a scrollable axis as abspos's default anchor box."
fn followsOn(tree: *const Tree, index: Index, default: Index, axis: block.Axis) bool {
    const own = tree.anchors.anchored.getPtr(index).?;
    const style = styleOf(tree, index, own.way);
    const says = saysOf(tree, index, own.way);
    if (own.area != null or own.centered[@intFromBool(axis == .down)]) return true;
    const scroller = scrollerOf(tree, default);
    for (tree.spaceOf(index).sidesOut(LayoutLength, style.inset), 0..) |length, side| {
        if ((side == left or side == right) != (axis == .across) or length.step_count == 0) continue;
        for (style_mod.stepsOf(style)[length.first_step..][0..length.step_count]) |*step| {
            if (step.kind != .question) continue;
            const question = &says.questionsOf()[@as(usize, @intFromFloat(step.px))];
            if (question.what.isSize()) continue;
            const target = if (question.name.name == 0) default else find(tree, index, says, question.name) orelse continue;
            if (target == default or scrollerOf(tree, target) == scroller) return true;
        }
    }
    return false;
}

/// Whether a scroll of the viewport moves fixed box `index`, across and down: where its default anchor is what that moves, or is in another fixed box which goes with one.
pub fn goesWithPage(tree: *const Tree, index: Index) [2]bool {
    var out = [2]bool{ true, true };
    var at = index;
    for (0..tree.anchors.anchored.count()) |_| {
        const own = tree.anchors.anchored.getPtr(at) orelse break;
        if (own.default == none) break;
        out = .{ out[0] and followsOn(tree, at, own.default, .across), out[1] and followsOn(tree, at, own.default, .down) };
        at = own.default;
        while (at != none and tree.get(at).out_of_flow != .fixed) at = tree.containingBlock(at);
        if (at == none) return out;
    }
    return .{ false, false };
}

/// The nearest scroll container around `index`; `none` for the viewport. (On both axes: none of them scrolls on one alone here.)
fn scrollerOf(tree: *const Tree, index: Index) Index {
    var at = tree.scrolledIn(index);
    while (at != none and !fragments.isScrollContainer(tree, at)) at = tree.scrolledIn(at);
    return at;
}

/// How far what sticks, or goes with an anchor, has moved box `index` and those around it on the page.
fn movedBy(tree: *const Tree, index: Index) Point {
    var sum: Point = .{};
    var at = index;
    while (at != none) : (at = tree.containingBlock(at)) {
        const box = tree.get(at);
        if (!box.flags.offset or box.style.position == .relative) continue;
        const by = tree.spaceOf(at).point(tree.offsetOf(at));
        sum.x += by.x;
        sum.y += by.y;
    }
    return sum;
}
