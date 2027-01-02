//! Block layout: block formatting contexts, widths, heights and margins
//! (CSS 2 8.3.1, 9.4.1, 10.3.3, 10.4, 10.6.3, 10.7; CSS Sizing 3 3.1-3.3,
//! 5; CSS Box 4), and shrink-to-fit widths (CSS 2 10.3.5, 10.3.7, 10.3.9).
//!
//! Positions are relative: a box's x and y are its border box's offsets from
//! the content box of the box it is laid out in (its block container, or for
//! a box in line boxes the block container of the inline formatting
//! context), and stay so (box_tree.Tree.absolute resolves them on read).
//!
//! A box keeps what it was last laid out in (box_tree.Cache): laid out again
//! in the same, with nothing in its subtree changed, it answers what it
//! answered (`cacheHit`; GitHub #547), so a relayout of a parent walks its
//! children, not their subtrees.
//!
//! Margin collapsing (8.3.1) is carried as margin struts - the largest
//! positive and the most negative adjoining margins (8.3.1's final rule) -
//! as Blink LayoutNG's NGMarginStrut does (third_party/blink/renderer/core/
//! layout/ng/ng_margin_strut.h, read for the design; no code taken): each
//! block reports the strut that collapses at its top edge (its own top
//! margin, and its first child's when no border, padding or BFC separates
//! them) and the one at its bottom edge, and whether its top and bottom
//! adjoin (it collapses through).
//!
//! APPROXIMATIONS (GitHub #512 replaces them): a grid container stacks its items
//! as blocks; an absolutely positioned child of a grid container is where a block
//! would have it. A flex container's items are flex.zig's, and what is in a table
//! is table.zig's. A relatively positioned box is laid out in the flow, then moved
//! (`relativeOffset`): its position stays the flow's (Tree.offsets).

const std = @import("std");
const hot = @import("invariant").hot;
const builtin = @import("builtin");
const sorting = @import("sorting");
const dropping = @import("dropping");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const source_mod = @import("source.zig");
const style_mod = @import("style.zig");
const anchors = @import("anchors.zig");
const replaced = @import("replaced.zig");
const subgrid = @import("subgrid.zig");
const inline_layout = @import("inline.zig");
const flex = @import("flex.zig");
const table = @import("table.zig");
const frames = @import("frames.zig");
const foreign = @import("foreign.zig");
const turned = @import("turned.zig");
const Turn = @import("turn.zig").Turn;
const fitted = @import("fitted.zig");
const grid = @import("grid.zig");
const text_metrics = @import("text_metrics.zig");
const columns = @import("columns.zig");
const list_box = @import("list_box.zig");
const math = @import("math.zig");
const scratch_arena = @import("scratch_arena.zig");

const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;
const Allocator = std.mem.Allocator;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

pub const Strut = box_tree.Strut;
pub const Result = box_tree.Result;
pub const WidthMode = box_tree.WidthMode;

pub const Context = struct {
    tree: *Tree,
    /// What text boxes are read through (box_tree.textOf).
    reader: source_mod.Reader,
    /// The Browser's general allocator: what outlives one formatting
    /// context - the tree's lists (box_tree.Tree), a block formatting
    /// context's floats, the positioned queue.
    allocator: Allocator,
    /// Where a formatting context's working lists go ([rulings geo2-21,
    /// geo2-23]): an arena per nesting depth, reset when the context is done.
    scratch: *Scratch,
    viewport: platform.Size,
    quirks: platform.QuirksMode,
    /// The absolutely positioned box that is laid out now, by `placePositioned`
    /// alone: what its insets make of its automatic sizes.
    placing: Placing = .{},
    /// The box that is laid out between floats now, and what `Tree.rooms` is to have of it (`besideFloats`).
    beside: struct { box: Index = box_tree.none, room: box_tree.RoomBeside = .{} } = .{},
    /// The box whose margins and paddings in percent are of another length now than it has across: of how long the lines are of what holds it, where those go down there (CSS Writing
    /// Modes 4 7.2), or for a turned box that has the paddings of the element, of what these are of there.
    sides: struct { box: Index = box_tree.none, of: f64 = 0 } = .{},
    /// How many positioned boxes it placed (`placePositioned`), for a test.
    placed: u64 = 0,
    /// What an incremental pass laid out; null in a layout of the whole
    /// document, which places every positioned box (`layoutPositioned`).
    fresh: ?*Fresh = null,
    /// How high an item is, is asked, and no more (flex.zig `measure`): a flex
    /// container that is met says how high it is and places nothing, and is laid
    /// out when the item is.
    measuring: bool = false,
    /// How wide those are that stand across the columns of the container whose widths are asked for (`intrinsicContent`).
    across: Intrinsic = .{},
    /// How many were met so.
    unfinished: usize = 0,
    /// The cell that is measured now, or laid out as high as its contents are, if a length says how high it is, or its table: a box right in it that scrolls
    /// and has a percentage of its height takes no room for that ("a 0px height", CSS Tables 3 3.10.2).
    restricted: Index = box_tree.none,
    /// The box whose layout asks how wide contents are: a height that is of what is
    /// around it is looked for no further up than there (`definiteHeight`).
    known: Known = .{},
    /// Something is laid out whose lines are made before anybody asks how wide it is, as something around it will (incremental.zig `layOutRoots`): what is read for the lines is kept for that.
    widths_follow: bool = false,
    /// Set for the text of a control alone (control_text.zig).
    lines_of_text: ?inline_layout.LinesOfText = null,
};

/// The content box of box `box` as far as its layout knows it so far.
pub const Known = struct {
    box: Index = box_tree.none,
    width: ?f64 = null,
    /// How wide, and how high where that is definite, what `box` is in is (`grid.isByRoom`).
    around: [2]?f64 = .{ null, null },
    /// Where it is definite.
    height: ?f64 = null,
    /// What a percentage of its height is of in quirks mode (`Available.quirk_height`).
    quirk_height: ?f64 = null,
};

/// What an absolutely positioned box's insets say of its size (CSS 2 10.3.7,
/// 10.6.4; CSS Position 3 4.1, 4.3), for `layoutBlockLevel`.
pub const Placing = struct {
    /// The width of its margin box where its two insets make it that; null
    /// where its width is its own or its contents'.
    width: ?f64 = null,
    /// The same of its height.
    height: ?f64 = null,
    /// The width there is for its margin box where its contents make its
    /// width: what the one inset leaves, or its static position.
    room: f64 = 0,
    /// The same of its height, for one that is stretched to it.
    room_down: f64 = 0,
};

/// The boxes that an incremental pass laid out, and the positioned ones that
/// it moved: a bit for each of the tree. A positioned box is placed again for
/// those between it and its containing block (`isDue`).
pub const Fresh = struct {
    boxes: std.DynamicBitSetUnmanaged,
    /// Those whose positioned boxes are found: the absolutely positioned ones, and all others.
    followed: [2]std.DynamicBitSetUnmanaged,
    /// The positioned boxes that are asked whether they have to be placed: what is on the way to their containing block is among `boxes`, or they are marked themselves.
    found: std.ArrayList(Index) = .empty,
    scratch: Allocator,
    /// Since `layoutPositioned` looked at the positioned boxes last, one of
    /// these is new, or one of them is marked to be laid out
    /// (incremental.zig `climb`).
    news: bool = false,

    /// Of a tree whose boxes are all made: a pass makes none while it lays out.
    pub fn init(scratch: Allocator, tree: *const Tree) Allocator.Error!Fresh {
        const count = tree.boxes.items.len;
        return .{ .boxes = try .initEmpty(scratch, count), .followed = .{ try .initEmpty(scratch, count), try .initEmpty(scratch, count) }, .scratch = scratch };
    }

    /// Positioned box `index` is to be laid out, whatever it is in.
    pub fn marks(self: *Fresh, index: Index) Allocator.Error!void {
        self.news = true;
        try self.found.append(self.scratch, index);
    }

    /// Finds the positioned boxes whose way to their containing block goes by one of `boxes` (box_tree.Ways): from there down, where the way is.
    fn follow(self: *Fresh, tree: *const Tree) Allocator.Error!void {
        const At = struct { box: Index, ways: [2]bool };
        var open: std.ArrayList(At) = .empty;
        var it = self.boxes.iterator(.{});
        while (it.next()) |from| {
            const index: Index = @intCast(from);
            if (!tree.ways.passes(index)) continue;
            try open.append(self.scratch, .{ .box = index, .ways = .{ tree.ways.absolute.isSet(index), tree.ways.fixed.isSet(index) } });
            while (open.pop()) |at| {
                const absolute = at.ways[0] and !self.followed[0].isSet(at.box);
                const fixed = at.ways[1] and !self.followed[1].isSet(at.box);
                if (!absolute and !fixed) continue;
                if (absolute) self.followed[0].set(at.box);
                if (fixed) self.followed[1].set(at.box);
                var children = tree.children(at.box);
                while (children.next()) |child| {
                    const box = tree.get(child);
                    if (box.out_of_flow.isPositioned() and (if (box.out_of_flow == .absolute) absolute else fixed)) try self.found.append(self.scratch, child);
                    const ways: [2]bool = .{ absolute and tree.ways.absolute.isSet(child) and !box.endsWay(), fixed and tree.ways.fixed.isSet(child) };
                    if (ways[0] or ways[1]) try open.append(self.scratch, .{ .box = child, .ways = ways });
                }
            }
        }
    }

    pub fn note(self: *Fresh, index: Index) void {
        self.boxes.set(index);
        self.news = true;
    }
};

/// The working memory of a layout pass's formatting contexts: one arena per
/// nesting depth. An inline formatting context or an intrinsic measurement
/// takes the arena of its depth (`enter`), allocates its pieces, lines and
/// spans there by bumping, and resets it when it is done (`Level.leave`),
/// keeping at most `retained` bytes for the next context at that depth; a
/// context laid out inside it (an inline-block's own lines) takes the next
/// depth, so the outer context's lists stay where they are. In the
/// document's arena the working lists stayed until the next layout (3.8 KB
/// per element, [ruling geo2-20]); on the general allocator each list was a
/// malloc and a free of its own, tens of thousands a relayout ([ruling
/// geo2-23]). Each depth's arena is an allocation of its own, so a deeper
/// depth's arrival never moves a shallower one's.
pub const Scratch = struct {
    allocator: Allocator,
    levels: std.ArrayList(*scratch_arena.Arena) = .empty,
    depth: usize = 0,
    /// What was read of texts for how wide they are, for their lines.
    readings: inline_layout.Readings = .{},
    /// How many texts were read, and of how many blocks the pieces were kept, for a test.
    texts: u64 = 0,
    kept: u64 = 0,

    /// What an arena keeps for its depth's next context when one is done.
    pub const retained = 64 * 1024;

    pub fn init(allocator: Allocator) Scratch {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Scratch) void {
        for (self.levels.items) |arena| {
            arena.deinit();
            self.allocator.destroy(arena);
        }
        self.levels.deinit(self.allocator);
        self.readings.deinit(self.allocator);
        self.* = .init(self.allocator);
    }

    /// A pass begins, with other texts perhaps, and other boxes at the same numbers.
    pub fn begin(self: *Scratch) void {
        self.readings.forget(self.allocator, inline_layout.Readings.most);
    }

    /// Between passes (DocumentLayout keeps its Scratch): each depth's
    /// arena keeps at most `limit` bytes - enough for the next pass's small
    /// contexts, little for a document that waits.
    pub fn trim(self: *Scratch, limit: usize) void {
        for (self.levels.items) |arena| _ = arena.reset(.{ .retain_with_limit = limit });
        self.readings.forget(self.allocator, limit);
    }

    /// The arena of the next depth, for one formatting context or
    /// measurement: `leave` it when that is done (LIFO, as the contexts
    /// nest).
    pub fn enter(self: *Scratch) Allocator.Error!Level {
        if (self.depth == self.levels.items.len) {
            const arena = try self.allocator.create(scratch_arena.Arena);
            errdefer self.allocator.destroy(arena);
            arena.* = .init(self.allocator);
            try self.levels.append(self.allocator, arena);
        }
        const arena = self.levels.items[self.depth];
        self.depth += 1;
        return .{ .scratch = self, .arena = arena };
    }

    pub const Level = struct {
        scratch: *Scratch,
        arena: *scratch_arena.Arena,

        pub fn allocator(self: Level) Allocator {
            return self.arena.allocator();
        }

        pub fn leave(self: Level) void {
            _ = self.arena.reset(.{ .retain_with_limit = retained });
            self.scratch.depth -= 1;
        }
    };
};

/// What a containing block offers a box laid out in it.
pub const Available = struct {
    width: f64,
    /// Definite height, or null (percentages of it are auto: CSS 2 10.5).
    height: ?f64,
    /// The block formatting context's floats (null: a context of its own).
    floats: ?*FloatContext = null,
    /// Where the containing block's content box's left edge is, in the
    /// float context's coordinates.
    bfc_x: f64 = 0,
    /// Given to layoutBlockLevel: where the box's border box's top is, as far as
    /// it is known (`Top`); given to a box's contents: its content box's top - in
    /// the float context's coordinates.
    bfc_y: f64 = 0,
    /// The margins that decide that, for a box with nothing between its own and
    /// its first block's.
    top: Top = .{},
    /// Quirks Mode 3.5's containing block height for a percentage height:
    /// the content height of the nearest ancestor block container whose
    /// height is not auto, or the initial containing block's; null where
    /// the walk stops at an auto height (an absolutely positioned box, a box
    /// that is not a block container, a table cell's UA-defined value).
    quirk_height: ?f64 = null,
    /// Given to layoutBlockLevel: the baseline that the box is to have, for the
    /// inline-block or the other box on a line that it is in (`askedInside`).
    baseline: box_tree.AskedBaseline = .first,
    /// The line-clamp container whose lines are counted, where the box is in its
    /// formatting context and before the last of them.
    clamp: ?*Clamp = null,
    /// Given to layoutBlockLevel: a box around it asks that its first line, or its last one, ends with its letters (`text-box-trim`); given to a box's contents:
    /// what is so of them.
    trims: box_tree.Trims = .{},
};

/// The lines that a line-clamp container still shows (CSS Overflow 4 5.3.1),
/// counted through the blocks of its formatting context as they are laid out. After
/// the last one the container ends, if something comes there: a line, or a block.
/// What does keeps the place that it has with no clamp, and is `Tree.suppressed`.
///
/// The browsers count in their layouts too: Blink in the constraint space of each
/// block (line_clamp_data.h), Gecko once the container is laid out, whose last line
/// is marked (nsBlockFrame.cpp, LineClampLineIterator), WebKit in the state of the
/// block formatting context (BlockLayoutState::LineClamp). (Read for the design; no
/// code taken.)
///
/// The container makes it, of the general allocator, so that a box that is none has
/// nothing of it on the stack (`Midway`).
pub const Clamp = struct {
    left: u32,
    /// Something came after the last one: what follows it in the tree is cut off.
    cuts: bool = false,
    /// Each box around that place in which something comes after it, the innermost
    /// first.
    ends: std.ArrayList(End) = .empty,

    /// Where the content of `box` ends that is shown, and what a `Stack` had there.
    const End = struct {
        box: Index,
        end: f64,
        trailing: Strut = .{},
        baseline: ?f64 = null,
        /// Where all of it ends.
        whole: f64 = 0,
    };

    /// `box`'s, where something in it is cut off.
    pub fn endOf(self: *const Clamp, box: Index) ?*End {
        var i = self.ends.items.len;
        while (i > 0) {
            i -= 1;
            if (self.ends.items[i].box == box) return &self.ends.items[i];
        }
        return null;
    }
};

/// What the container of an item has decided of its size (flex.zig); nothing for any
/// other box.
pub fn givenTo(tree: *const Tree, index: Index) box_tree.Item.Given {
    return if (tree.itemOf(index)) |item| item.offered else .{};
}

/// By how much two positions near `y` that are one may differ: each is a sum of
/// lengths with fractions, and the same place by two ways differs in its last
/// digits, 2.9 and 0.8 + (2.9 - 0.8). So a thousandth of a px is none here, or
/// more where the digits of `y` end before that. (The browsers count in whole
/// 64ths and 60ths of a px, which add up exactly.)
fn rounding(y: f64) f64 {
    return @max(0.001, @abs(y) * (4 * std.math.floatEps(f64)));
}

/// Whether what ends at `y` is higher than the `height` that it has, and not by the last digits of a sum.
fn isBelow(y: f64, height: f64) bool {
    return y > height + rounding(y);
}

/// Where a loop that goes down from float to float goes on from `y`: at `next`.
/// Null ends it, where that is not below `y`: such a loop comes back to `y`
/// without end (GitHub #1126). `rounding` keeps it from that, so in a Debug build
/// it is a mistake of the caller's.
pub fn goingDown(y: f64, next: f64) ?f64 {
    if (next > y) return next;
    if (builtin.mode == .debug) std.debug.panic("html_layout: a loop from float to float goes from {d} to {d}, which is not below it", .{ y, next });
    return null;
}

/// The top edge that a block has in common with the first block in it, and that
/// one with its own, while nothing stands between their margins (CSS 2 8.3.1): a
/// margin further in may still move it, and with it all that is there so far,
/// which is floats alone.
pub const Top = struct {
    /// Where the margins begin, in the float context's coordinates: the bottom
    /// of what is above.
    from: f64 = 0,
    /// Those met so far.
    margins: Strut = .{},
    /// Clearance is above it, and no margin moves it (9.5.2).
    fixed: bool = false,

    fn at(self: Top) f64 {
        return self.from + self.margins.sum();
    }

    fn with(self: Top, margins: Strut) Top {
        return if (self.fixed) self else .{ .from = self.from, .margins = self.margins.join(margins) };
    }
};

/// A block formatting context's floats (CSS 2 9.5), as the line each side's
/// draw, in the coordinates of the context root's content box: its stretches
/// from the top down, and how far in the floats reach there. A float is never
/// higher than the one before it (9.5.1 rule 5), so a new one changes its
/// side's line below its own top alone; every float so far has begun there, so
/// the stretches reach in less the lower they are, and those it covers are
/// done with. A question is a search by halves and the stretches of its
/// height, whatever the page has above it.
///
/// The browsers keep the floats. Gecko's nsFloatManager::GetFlowArea walks back
/// from the last until the lowest bottom so far is above the band, WebKit's
/// FloatingContext (its Iterator::set) from the last of a side to one that is
/// at the position, and Blink's ExclusionSpaceInternal::DerivedGeometry keeps
/// the room beside them as "shelves" and goes over those for each new float
/// (Add). A float as tall as the page has the first two read every other one
/// to find that it is there. (Read for the design; no code taken.)
pub const FloatContext = struct {
    left: Edge = .{},
    right: Edge = .{},
    /// How many there are, those that are beside nothing too.
    count: usize = 0,
    /// The top of the last one, the lowest top.
    last_top: f64 = -std.math.inf(f64),
    /// The last ones, those met at a `Top` that a margin may still move: they
    /// are where it is now, and are placed again when it moves (Blink keeps
    /// them unpositioned until its "BFC block offset" is resolved).
    waiting: std.ArrayList(Waiting) = .empty,
    /// The top that they are placed for.
    waiting_at: f64 = 0,
    /// What there was before the first of them.
    before_waiting: struct { left: Edge = .{}, right: Edge = .{}, count: usize = 0, last_top: f64 = 0 } = .{},
    /// Null while no float has a shape: few pages have one.
    shapes: ?*Shapes = null,
    /// Null while there is no initial letter (`addInitial`): few pages have one.
    initials: ?*Initials = null,
    /// Debug: how many stretches the answers so far looked at, for the tests.
    looked: Looked = if (counts_floats) 0 else {},

    const Looked = if (counts_floats) usize else void;

    /// There are none, whatever was here: as `.{}`, but for what else is in `before_waiting` than its lists, which nobody reads before one waits.
    fn makeEmpty(self: *FloatContext) void {
        self.left = .{};
        self.right = .{};
        self.count = 0;
        self.last_top = -std.math.inf(f64);
        self.waiting = .empty;
        self.waiting_at = 0;
        self.before_waiting.left.stretches = .empty;
        self.before_waiting.right.stretches = .empty;
        self.shapes = null;
        self.initials = null;
        if (counts_floats) self.looked = 0;
    }

    /// The floats whose shape the lines go around, instead of their margin boxes, which are the edges of everything else (CSS Shapes 1 2).
    const Shapes = struct {
        /// The other floats.
        left: Edge = .{},
        right: Edge = .{},
        list: std.ArrayList(Shaped) = .empty,
        /// Of those that there were before the first one waited.
        before_waiting: struct { left: Edge = .{}, right: Edge = .{}, count: usize = 0 } = .{},

        fn destroy(self: *Shapes, allocator: Allocator) void {
            for ([_]*Edge{ &self.left, &self.right, &self.before_waiting.left, &self.before_waiting.right }) |edge| edge.stretches.deinit(allocator);
            self.list.deinit(allocator);
            allocator.destroy(self);
        }
    };

    /// Where the initial letters end that are at the left side and at the right one, and the floats alone on either: no edge is a letter's alone.
    const Initials = struct {
        ends: [2]f64 = @splat(nowhere),
        floats: [2]f64,
        /// Those of the floats that there were before the first one waited.
        before_waiting: [2]f64 = @splat(nowhere),
    };

    /// One whose margin box is at `x` and `y`. The rows are the pass's.
    const Shaped = struct {
        side: Side,
        x: f64,
        y: f64,
        rows: []const platform.ShapeRow,

        /// The rows between `y0` and `y1`.
        fn between(self: *const Shaped, y0: f64, y1: f64) []const platform.ShapeRow {
            const count: f64 = @floatFromInt(self.rows.len);
            const from = std.math.clamp(@floor(y0 - self.y + rounding(y0)), 0, count);
            const to = std.math.clamp(@ceil(y1 - self.y - rounding(y1)), from, count);
            return self.rows[@intFromFloat(from)..@intFromFloat(to)];
        }
    };

    pub const Side = enum { left, right };

    /// A float's margin box, and the edges of its containing block.
    const Waiting = struct {
        box: Index,
        side: Side,
        clear: LayoutStyle.Clear,
        width: f64,
        height: f64,
        left_edge: f64,
        right_edge: f64,
        shape: ?[]const platform.ShapeRow,
    };

    /// Above everything.
    const nowhere = -std.math.inf(f64);

    /// One side's floats.
    const Edge = struct {
        stretches: std.ArrayList(Stretch) = .empty,
        /// The lowest bottom margin edge of them; `nowhere` while there are none. (No optional: each block formatting context has four of these on the stack, depth_test.zig.)
        bottom: f64 = nowhere,

        /// From `y0` down to `y1` the floats reach in to `inner`: their right
        /// margin edge on the left side, on the right side their left one
        /// negated, so that more is further in on both.
        const Stretch = struct {
            y0: f64,
            y1: f64,
            inner: f64,

            fn isAbove(y: f64, stretch: Stretch) bool {
                return stretch.y1 <= y + rounding(y);
            }
        };

        /// The first stretch that is not above `y`.
        fn at(self: *const Edge, y: f64) usize {
            return std.sort.partitionPoint(Stretch, self.stretches.items, y, Stretch.isAbove);
        }

        /// How far in a float reaches within [y0, y1); null when none is there.
        fn innermost(self: *const Edge, context: *const FloatContext, y0: f64, y1: f64) ?f64 {
            if (self.bottom <= y0 + rounding(y0)) return null;
            var inner: ?f64 = null;
            for (self.stretches.items[self.at(y0)..]) |stretch| {
                context.look(1);
                if (stretch.y0 >= y1 - rounding(y1)) break;
                inner = @max(inner orelse stretch.inner, stretch.inner);
            }
            return inner;
        }

        /// A float from `y0`, which no float before it is below, to `y1`.
        fn add(self: *Edge, allocator: Allocator, context: *const FloatContext, y0: f64, y1: f64, inner: f64) Allocator.Error!void {
            const stretches = self.stretches.items;
            // Those that reach in as far as it does stay, and are the first.
            var from = self.at(y0);
            var begin = if (from > 0) @max(y0, stretches[from - 1].y1) else y0;
            while (from < stretches.len and stretches[from].inner >= inner) : (from += 1) {
                context.look(1);
                begin = stretches[from].y1;
            }
            if (begin >= y1) return;
            // Those it covers go; what is left of one above it and of one
            // below it stays.
            var to = from;
            while (to < stretches.len and stretches[to].y1 <= y1) to += 1;
            context.look(to - from);
            var made: [3]Stretch = undefined;
            var count: usize = 0;
            if (from < stretches.len and stretches[from].y0 < begin) {
                made[count] = .{ .y0 = stretches[from].y0, .y1 = begin, .inner = stretches[from].inner };
                count += 1;
            }
            made[count] = .{ .y0 = begin, .y1 = y1, .inner = inner };
            count += 1;
            if (to < stretches.len) {
                made[count] = .{ .y0 = y1, .y1 = stretches[to].y1, .inner = stretches[to].inner };
                count += 1;
                to += 1;
            }
            try self.stretches.replaceRange(allocator, from, to - from, made[0..count]);
        }

        fn copyFrom(self: *Edge, allocator: Allocator, other: *const Edge) Allocator.Error!void {
            dropping.all(&self.stretches);
            try self.stretches.appendSlice(allocator, other.stretches.items);
            self.bottom = other.bottom;
        }
    };

    pub fn deinit(self: *FloatContext, allocator: Allocator) void {
        self.left.stretches.deinit(allocator);
        self.right.stretches.deinit(allocator);
        self.before_waiting.left.stretches.deinit(allocator);
        self.before_waiting.right.stretches.deinit(allocator);
        if (self.shapes) |shapes| shapes.destroy(allocator);
        if (self.initials) |initials| allocator.destroy(initials);
        self.waiting.deinit(allocator);
    }

    /// Place `float` at `top`, which a margin may still move.
    fn wait(self: *FloatContext, allocator: Allocator, float: Waiting, top_edge: f64) Allocator.Error!struct { f64, f64 } {
        if (self.waiting.items.len == 0) {
            try self.before_waiting.left.copyFrom(allocator, &self.left);
            try self.before_waiting.right.copyFrom(allocator, &self.right);
            self.before_waiting.count = self.count;
            self.before_waiting.last_top = self.last_top;
            if (self.initials) |initials| initials.before_waiting = initials.floats;
            if (self.shapes) |shapes| {
                try shapes.before_waiting.left.copyFrom(allocator, &shapes.left);
                try shapes.before_waiting.right.copyFrom(allocator, &shapes.right);
                shapes.before_waiting.count = shapes.list.items.len;
            }
        }
        self.waiting_at = top_edge;
        try self.waiting.append(allocator, float);
        return self.placeAtTop(allocator, float);
    }

    fn placeAtTop(self: *FloatContext, allocator: Allocator, float: Waiting) Allocator.Error!struct { f64, f64 } {
        const y_min = @max(self.waiting_at, self.clearanceOfFloats(float.clear) orelse self.waiting_at);
        return self.placeShaped(allocator, float.side, float.width, float.height, y_min, float.left_edge, float.right_edge, float.shape);
    }

    /// The top that the waiting floats are at is `top_edge` now: those with none
    /// of the flow above them go there, in their order.
    pub fn moveTop(self: *FloatContext, tree: *Tree, allocator: Allocator, top_edge: f64) Allocator.Error!void {
        if (self.waiting.items.len == 0 or @abs(top_edge - self.waiting_at) <= rounding(top_edge)) return;
        try self.left.copyFrom(allocator, &self.before_waiting.left);
        try self.right.copyFrom(allocator, &self.before_waiting.right);
        self.count = self.before_waiting.count;
        self.last_top = self.before_waiting.last_top;
        if (self.initials) |initials| initials.floats = initials.before_waiting;
        if (self.shapes) |shapes| {
            // (Where the first of them all waits, the others are as they are without it: nothing is kept for that.)
            const none = shapes.before_waiting.count == 0;
            try shapes.left.copyFrom(allocator, if (none) &self.left else &shapes.before_waiting.left);
            try shapes.right.copyFrom(allocator, if (none) &self.right else &shapes.before_waiting.right);
            dropping.from(&shapes.list, shapes.before_waiting.count);
        }
        self.waiting_at = top_edge;
        for (self.waiting.items) |float| {
            const x, const y = try self.placeAtTop(allocator, float);
            const box = tree.get(float.box);
            box.x = x - float.left_edge + box.margin[left];
            box.y = y - top_edge + box.margin[top];
        }
    }

    /// No margin moves the top any more: what comes next in the flow is there.
    pub fn settle(self: *FloatContext) void {
        dropping.all(&self.waiting);
    }

    /// The room between the floats beside [y0, y1), within [left, right), but for
    /// one that ends or begins there but for a `rounding`. One
    /// with no height is beside nothing: a line box is next to a float when a
    /// position is below the float's top margin edge and above its bottom one
    /// (CSS 2 9.5, which adds "floats with zero outer height or negative outer
    /// height do not move line boxes"). Firefox and Safari do so; in Chrome one
    /// within a line's height moves the line.
    pub fn band(self: *const FloatContext, y0: f64, y1: f64, left_edge: f64, right_edge: f64) struct { f64, f64 } {
        const l = self.left.innermost(self, y0, y1) orelse left_edge;
        const r = self.right.innermost(self, y0, y1) orelse -right_edge;
        return .{ @max(left_edge, l), @min(right_edge, -r) };
    }

    /// The same for a line, which goes around the shape of a float that has one.
    pub fn lineBand(self: *const FloatContext, y0: f64, y1: f64, left_edge: f64, right_edge: f64) struct { f64, f64 } {
        const shapes = self.shapes orelse return self.band(y0, y1, left_edge, right_edge);
        var l = @max(left_edge, shapes.left.innermost(self, y0, y1) orelse left_edge);
        var r = @min(right_edge, -(shapes.right.innermost(self, y0, y1) orelse -right_edge));
        for (shapes.list.items) |*one| for (one.between(y0, y1)) |row| {
            if (row.right <= row.left) continue;
            if (one.side == .left) l = @max(l, one.x + row.right) else r = @min(r, one.x + row.left);
        };
        return .{ l, r };
    }

    /// CSS 2 9.5.1: a float of margin box `w` x `h` placed as high as it
    /// can be (no higher than `y_min` nor an earlier float's top), then as
    /// far to its side as it can, below the floats it does not fit beside.
    pub fn place(self: *FloatContext, allocator: Allocator, side: Side, w: f64, h: f64, y_min: f64, left_edge: f64, right_edge: f64) Allocator.Error!struct { f64, f64 } {
        return self.placeShaped(allocator, side, w, h, y_min, left_edge, right_edge, null);
    }

    fn placeShaped(self: *FloatContext, allocator: Allocator, side: Side, w: f64, h: f64, y_min: f64, left_edge: f64, right_edge: f64, shape: ?[]const platform.ShapeRow) Allocator.Error!struct { f64, f64 } {
        const edge = switch (side) {
            .left => &self.left,
            .right => &self.right,
        };
        // (One behind an initial letter is below it where it is on its side, as in Chrome 160.)
        var y = @max(y_min, self.last_top);
        if (self.initials) |initials| y = @max(y, initials.ends[@backingInt(side)]);
        var x: f64 = undefined;
        while (true) {
            const l, const r = self.band(y, y + @max(h, 0.01), left_edge, right_edge);
            // Rule 7: one that has another beside it does not reach over the other side of what it is in, one without a width neither. (Safari; Chrome and
            // Firefox put that one beside a float that is wider than what it is in.)
            const room = r - l;
            x = if (side == .left) l else r - w;
            // One that is wider than what it is in is where no float takes any of that.
            if (room >= w - 0.001 or (l <= left_edge and r >= right_edge)) break;
            y = goingDown(y, self.widerBelow(y) orelse break) orelse break;
        }
        // One with no width takes no room from a line (Blink and Gecko leave
        // it out of theirs too); where the next may begin, it says.
        if (w > 0 and h > 0) {
            if (shape) |rows| {
                const shapes = self.shapes orelse made: {
                    const own = try allocator.create(Shapes);
                    own.* = .{};
                    self.shapes = own;
                    try own.left.copyFrom(allocator, &self.left);
                    try own.right.copyFrom(allocator, &self.right);
                    break :made own;
                };
                try shapes.list.append(allocator, .{ .side = side, .x = x, .y = y, .rows = rows });
            } else if (self.shapes) |shapes| {
                const other = if (side == .left) &shapes.left else &shapes.right;
                try other.add(allocator, self, y, y + h, if (side == .left) x + w else -x);
                other.bottom = @max(other.bottom, y + h);
            }
            try edge.add(allocator, self, y, y + h, if (side == .left) x + w else -x);
        }
        // (9.5.2: what clears it is below its "bottom outer edge", which is above its top one where a negative margin makes it less than nothing high. So
        // it is in Safari; in Chrome and Firefox such a one ends where it begins.)
        edge.bottom = @max(edge.bottom, y + h);
        if (self.initials) |initials| {
            const end = &initials.floats[@backingInt(side)];
            end.* = @max(end.*, y + h);
        }
        self.last_top = y;
        self.count += 1;
        return .{ x, y };
    }

    /// An initial letter stands between `y0` and `y1` on the line that begins there, and takes what is on that side of `inner`: the lines go around it as around a float (CSS Inline 3 7.9.2). It is beside
    /// each float that was there (`Breaker.breakTo`), so none reaches further in.
    pub fn addInitial(self: *FloatContext, allocator: Allocator, side: Side, y0: f64, y1: f64, inner: f64) Allocator.Error!void {
        const edge, const reach = switch (side) {
            .left => .{ &self.left, inner },
            .right => .{ &self.right, -inner },
        };
        const initials = self.initials orelse made: {
            const own = try allocator.create(Initials);
            own.* = .{ .floats = .{ self.left.bottom, self.right.bottom } };
            self.initials = own;
            break :made own;
        };
        const end = &initials.ends[@backingInt(side)];
        end.* = @max(end.*, y1);
        edge.bottom = @max(edge.bottom, y1);
        self.count += 1;
        if (self.shapes) |shapes| {
            const other = if (side == .left) &shapes.left else &shapes.right;
            try other.add(allocator, self, y0, y1, reach);
            other.bottom = @max(other.bottom, y1);
        }
        try edge.add(allocator, self, y0, y1, reach);
    }

    /// Where the initial letters so far end, on both sides.
    pub fn initialsEnd(self: *const FloatContext) ?f64 {
        const initials = self.initials orelse return null;
        return either(.both, initials.ends[0], initials.ends[1]);
    }

    /// The first position below `y`, which no float begins below, where there
    /// is more room; null when no float is beside it. It is below `y` by more
    /// than a `rounding`.
    pub fn widerBelow(self: *const FloatContext, y: f64) ?f64 {
        return self.widerBeside(&self.left, &self.right, y);
    }

    /// The same for a line: beside a shape there may be more room in its next row.
    pub fn widerForLines(self: *const FloatContext, y: f64) ?f64 {
        const shapes = self.shapes orelse return self.widerBelow(y);
        var next = self.widerBeside(&shapes.left, &shapes.right, y);
        for (shapes.list.items) |*one| {
            const row = @floor(y - one.y + rounding(y)) + 1;
            const last: f64 = @floatFromInt(one.rows.len);
            // (A line at its top or above it may reach down to where it is wider.)
            if (row <= last) next = @min(next orelse std.math.inf(f64), one.y + @max(row, 1));
        }
        return next;
    }

    fn widerBeside(self: *const FloatContext, left_side: *const Edge, right_side: *const Edge, y: f64) ?f64 {
        var next: ?f64 = null;
        for ([_]*const Edge{ left_side, right_side }) |edge| {
            const index = edge.at(y);
            self.look(1);
            if (index < edge.stretches.items.len) next = @min(next orelse edge.stretches.items[index].y1, edge.stretches.items[index].y1);
        }
        return next;
    }

    /// The bottom a box with `clear` must clear (CSS 2 9.5.2); null when
    /// no float of those sides is placed.
    ///
    /// An initial letter is cleared by a block: "if the subsequent block starts with an initial letter, establishes an independent formatting context, or specifies clear in the initial letter's containing
    /// block's start direction, then it must clear the previous block's initial letter" (CSS Inline 3 7.9.2).
    pub fn clearance(self: *const FloatContext, clear: LayoutStyle.Clear) ?f64 {
        return either(clear, self.left.bottom, self.right.bottom);
    }

    /// The same for a float, and for a line behind `<br clear>`: "the clear property does not care about initial letters: it neither applies to initial letters nor clears them when applied to nearby floats"
    /// (7.9.3).
    pub fn clearanceOfFloats(self: *const FloatContext, clear: LayoutStyle.Clear) ?f64 {
        const initials = self.initials orelse return self.clearance(clear);
        return either(clear, initials.floats[0], initials.floats[1]);
    }

    fn either(clear: LayoutStyle.Clear, at_left: f64, at_right: f64) ?f64 {
        const end = switch (clear) {
            .none => nowhere,
            .left => at_left,
            .right => at_right,
            .both => @max(at_left, at_right),
        };
        return if (end == nowhere) null else end;
    }

    pub fn lowest(self: *const FloatContext) ?f64 {
        return self.clearance(.both);
    }

    inline fn look(self: *const FloatContext, stretches: usize) void {
        if (counts_floats) @constCast(self).looked += stretches;
    }
};

const counts_floats = builtin.mode == .debug;

/// How much of `free`, the room beside `box` that neither of its margins takes, is to its left, where the box that it is in aligns it (LayoutStyle.aligns_blocks; HTML
/// 15.2 "align descendants": "those ... that are over-constrained and that have one of those two margins with a used value forced to a greater value").
fn alignedBeside(tree: *const Tree, box: *const Box, free: f64) ?f64 {
    if (box.parent == box_tree.none) return null;
    const around = tree.get(box.parent).style;
    if (!around.aligns_blocks) return null;
    return switch (around.text_align) {
        .center => free / 2,
        .right => free,
        else => 0,
    };
}

/// How block-level `box` is aligned in the room beside it: by its `justify-self`, and where that is `auto` by the `justify-items` of the box that it is in (CSS Align 3 6.1,
/// 6.1.1). An inline box has none for it - Safari 27.3 takes that of the block container around then -, and "anonymous block boxes always behave as normal".
fn asksAcross(tree: *const Tree, box: *const Box) platform.LayoutAlign {
    const own = box.style.justify_self;
    if (own.position == .normal) return .{};
    if (own.position == .auto and (box.parent == box_tree.none or tree.get(box.parent).style.justify_items.position == .normal)) return .{};
    return askedAcross(tree, box);
}

noinline fn askedAcross(tree: *const Tree, box: *const Box) platform.LayoutAlign {
    const part = box.part();
    if (part != .none and part != .table) return .{};
    const own = box.style.justify_self;
    if (own.position != .auto) return own;
    const around = tree.get(box.parent);
    return if (box.kind == .anonymous_block or around.kind == .inline_box) .{} else around.style.justify_items;
}

/// Whether an automatic width is "equivalent to fit-content" with that (CSS Align 3 6.1.1).
fn isOfContents(across: platform.LayoutAlign) bool {
    return across.position != .normal and across.position != .stretch;
}

/// How much of `free`, the room beside `box` that neither of its margins takes, is to its left where it is aligned as `asked`. Where that is less than nothing it stands over
/// the side of what it is in, but for one that is to be `safe` (CSS Align 3 4.4).
noinline fn alignedAcross(tree: *const Tree, box: *const Box, asked: platform.LayoutAlign, free: f64) f64 {
    const to: Alignment = .of(asked, box.style, .{ .x = 0, .y = 0, .width = 0, .height = 0, .direction = containerDirection(tree, box) }, .across);
    return along(if (free < 0 and asked.safe) (if (to.from_last) .last else .first) else to.edge, free);
}

/// What `box` is in, past the inline boxes: its containing block's, where it is in the flow. None is around the root.
fn containerOf(tree: *const Tree, box: *const Box) ?*const Box {
    var at = box.parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const parent = tree.get(at);
        if (parent.kind != .inline_box) return parent;
    }
    return null;
}

/// The direction of that; the root's is ltr.
fn containerDirection(tree: *const Tree, box: *const Box) LayoutStyle.Direction {
    if (containerOf(tree, box)) |around| return around.style.direction;
    // The initial containing block has the root element's (CSS Writing Modes 4 8.1), which is its body's (`Tree.principal`).
    return if (tree.root == box_tree.none) .ltr else tree.get(tree.root).style.direction;
}

/// CSS Sizing 4 aspect-ratio for a non-replaced box: the content width that an
/// automatic width takes from `height`, its content box's, through the ratio,
/// which relates the box-sizing box's sides (`extra_h` and `extra_v`), and where
/// `auto` stands with it "the content box dimensions always".
pub fn ratioWidth(style: *const LayoutStyle, height: f64, extra_h: f64, extra_v: f64) f64 {
    if (style.aspect_ratio_auto) return @max(0, style_mod.bounded(height * style.aspect_ratio));
    return @max(0, style_mod.bounded((height + extra_v) * style.aspect_ratio) - extra_h);
}

/// Whether that is no less than the contents need (CSS Sizing 4 5.1.1): so it is
/// with `min-width: auto`, unless the box scrolls.
pub fn hasRatioMinimum(style: *const LayoutStyle) bool {
    return style.min_width.kind == .auto and !style_mod.scrolls(style.overflow_x);
}

/// `size`, how wide (`across`) or how high the content box of a box of `style` is
/// where its own style does not say: no less and no more than what its least and its
/// largest size on the other axis come to by its aspect ratio (CSS Sizing 4 4.4), whose
/// percentages are of `basis`. What it says itself for this axis has the last word: the
/// caller holds it to that then.
pub fn heldByRatio(style: *const LayoutStyle, size: f64, across: bool, basis: ?f64, extra_h: f64, extra_v: f64) f64 {
    if (style.aspect_ratio <= 0) return size;
    const least = if (across) style.min_height else style.min_width;
    const most = if (across) style.max_height else style.max_width;
    var held = size;
    if (style_mod.resolve(style, most, basis)) |length| held = @min(held, throughRatio(style, length, across, extra_h, extra_v));
    if (style_mod.resolve(style, least, basis)) |length| held = @max(held, throughRatio(style, length, across, extra_h, extra_v));
    return held;
}

/// `heldByRatio` of the two widths that the contents of a box take.
pub fn bothByRatio(style: *const LayoutStyle, widths: Intrinsic, basis: ?f64, extra_h: f64, extra_v: f64) Intrinsic {
    if (style.aspect_ratio <= 0) return widths;
    return .{ .min = heldByRatio(style, widths.min, true, basis, extra_h, extra_v), .max = heldByRatio(style, widths.max, true, basis, extra_h, extra_v) };
}

/// The widths that the columns of a table take, `widths`, as its ratio makes them of its
/// `height` where that is known, and of the ones that it is held to otherwise: never less
/// than the columns need, and one whose own width is `given` hears nothing of its height.
/// (So it is in Chrome 160 and Firefox 162. Safari 27.3 takes no width from a table's height.)
fn tableByRatio(style: *const LayoutStyle, widths: Intrinsic, given: bool, height: ?f64, basis: ?f64, extra_h: f64, extra_v: f64) Intrinsic {
    if (style.aspect_ratio <= 0 or given) return widths;
    const by = if (height) |own| evenly(ratioWidth(style, own, extra_h, extra_v)) else bothByRatio(style, widths, basis, extra_h, extra_v);
    return .{ .min = @max(by.min, widths.min), .max = @max(by.max, widths.min) };
}

/// A `length` on the other axis, as a size of the content box on this one.
fn throughRatio(style: *const LayoutStyle, length: f64, across: bool, extra_h: f64, extra_v: f64) f64 {
    if (style.aspect_ratio_auto) {
        const own = @max(0, length - (if (across) extra_v else extra_h));
        return style_mod.bounded(if (across) own * style.aspect_ratio else own / style.aspect_ratio);
    }
    if (across) return @max(0, style_mod.bounded(@max(length, extra_v) * style.aspect_ratio) - extra_h);
    return @max(0, style_mod.bounded(@max(length, extra_h) / style.aspect_ratio) - extra_v);
}

/// The content height an auto height takes from the content width through
/// the preferred aspect ratio.
pub fn ratioHeight(style: *const LayoutStyle, content_width: f64, extra_h: f64, extra_v: f64) ?f64 {
    if (style.aspect_ratio <= 0) return null;
    // (What is left of a width may be a hair under 0, which is far under it by a small ratio.)
    if (style.aspect_ratio_auto) return @max(0, style_mod.bounded(content_width / style.aspect_ratio));
    return @max(0, style_mod.bounded((content_width + extra_h) / style.aspect_ratio) - extra_v);
}

/// Whether `box` establishes a new block formatting context (CSS 2 9.4.1;
/// CSS Display 4 2.3): its children's margins never collapse with its own.
pub fn establishesBfc(tree: *const Tree, box: *const Box) bool {
    if (box.parent == box_tree.none) return true;
    if (box.out_of_flow != .no or box.kind == .atomic_inline) return true;
    // An inline box, whatever its style says of a block's contents.
    if (box.kind == .inline_box) return false;
    // A button is a block container that behaves "as 'flow-root'" (HTML 15.5.3). A
    // frameset has a layout of its own (frames.zig), and what is in a foreignObject has
    // nothing to do with what is around the drawing. The text of a picture that is not
    // there goes around the sign for that, which nothing after it does.
    if (box.html_role.isButton() or box.html_role == .frameset or box.html_role == .foreign_object or box.html_role == .alternative or box.html_role == .list_box) return true;
    if (box_tree.StyleStore.Shared.around(box.style).rare.is_apart) {
        const style = box.style;
        // (The overflow of the page's body may be the viewport's, and columns are of a block container alone: what else it says is asked for then.)
        if (!style_mod.isScrollContainer(style) and !columns.asksFor(style)) return true;
        if (isApartBut(style, .{ .scrolls = !isViewportsBody(tree, box), .columns = columns.isContainer(box) })) return true;
    }
    // A flex or grid item, or a part of a formula (MathML Core 3.1.2: "margin-collapsing does not apply to MathML elements").
    const parent = tree.get(box.parent);
    if (parent.style.display.inner.holdsItems()) return true;
    return tree.has_turned and isTurnedAgainst(tree, box);
}

/// A block whose writing mode is not its parent's has a formatting context of its own (CSS Writing Modes 4 3.2): also where the lines
/// of the two run the same way, `sideways-rl` in `vertical-rl`, which is all that is asked here: one whose lines run another way has a space of its own (box_tree.zig `Builder.turnsInside`), and a box
/// says of its mode only how it lies in the space around it.
noinline fn isTurnedAgainst(tree: *const Tree, box: *const Box) bool {
    if (box.node_kind != .element) return false;
    var at = box.parent;
    while (tree.get(at).node.id == 0) {
        at = tree.get(at).parent;
        if (at == box_tree.none) return false;
    }
    return tree.get(at).style.is_sideways != box.style.is_sideways;
}

/// Whether something in `style` makes a block one, whatever the box is.
pub fn isApart(style: *const LayoutStyle) bool {
    return isApartBut(style, .{});
}

fn isApartBut(style: *const LayoutStyle, counts: struct { scrolls: bool = true, columns: bool = true }) bool {
    if (style.display.inner != .flow) return true;
    if (style.display.box == .internal) return true;
    // Layout and paint containment (CSS Contain 2 3.3, 3.4, 4).
    if (style.holdsContents()) return true;
    // "... block boxes with 'overflow' other than 'visible' (except when that value has
    // been propagated to the viewport)" (CSS 2 9.4.1).
    if (counts.scrolls and style_mod.isScrollContainer(style)) return true;
    // "If the box is a block container, then it must establish an independent
    // formatting context that also becomes a line-clamp container" (CSS Overflow 4
    // 5.3).
    if (style.line_clamp != 0) return true;
    // "All values other than normal force the block container to establish an independent
    // formatting context" (CSS Align 3 5.1.1).
    if (style.align_content.position != .normal) return true;
    // "A multi-column container establishes a new block formatting context" (CSS Multicol 1 2),
    // and so does an element with `column-span: all`, "whether [it] is a descendant of a multicol
    // or not" (6.1).
    if (counts.columns and columns.asksFor(style)) return true;
    return style.column_span;
}

/// Whether `box` is the body whose overflow is the viewport's.
fn isViewportsBody(tree: *const Tree, box: *const Box) bool {
    if (box.html_role != .body) return false;
    const body = fragments.bodyOfViewport(tree);
    return body != box_tree.none and tree.get(body).node.id == box.node.id;
}

/// Lay out the document from its root box (the initial containing block is
/// the viewport: CSS 2 10.1), then its positioned boxes.
pub fn layoutDocument(ctx: *Context) Allocator.Error!void {
    if (ctx.tree.root == box_tree.none) return;
    ctx.tree.viewport_body = fragments.bodyOfViewport(ctx.tree);
    try layoutRoot(ctx);
    try layoutPositioned(ctx);
}

/// Lay out the root box in the initial containing block.
pub fn layoutRoot(ctx: *Context) Allocator.Error!void {
    const tree = ctx.tree;
    const root = tree.root;
    // One that is absolutely positioned is placed as any such box is (`layoutPositioned`), in the
    // same containing block (CSS 2 10.1): by its insets, else as wide as what it holds.
    if (tree.get(root).out_of_flow.isPositioned() and tree.sheets == null) return recordStatic(ctx, root, .{ .origin_box = box_tree.none, .x = 0, .y = 0 });
    // (What the page begins in, as its lines see it.)
    ctx.tree.window = ctx.viewport;
    const window = ctx.tree.page.size(ctx.viewport);
    const available: Available = .{ .width = window.width, .height = window.height, .quirk_height = window.height };
    if (tree.sheets) |sheets| {
        _ = try layoutBlockLevel(ctx, sheets.container, available, .normal);
        return rootLaidOut(tree);
    }
    _ = try layoutBlockLevel(ctx, root, available, .normal);
    const box = tree.get(root);
    // The root's margins do not collapse (8.3.1).
    box.x = box.margin[left];
    box.y = box.margin[top];
    rootLaidOut(tree);
}

/// Whether a body's overflow is the viewport's is read from the root and
/// its children (fragments.propagatesToViewport), and a body's extent
/// reads that: asked again after a layout of the root.
fn rootLaidOut(tree: *Tree) void {
    var it = tree.children(tree.root);
    while (it.next()) |child| tree.invalidateOverflow(child);
}

/// Whether box `index`, laid out before, may answer what it answered: its
/// subtree unchanged (no `needs_layout` in it reached it: incremental.zig
/// marks the changed box and lays out from there up), offered the same, and
/// not reading what a parent's floats or a quirk would change.
fn cacheHit(ctx: *const Context, index: Index, available: Available, mode: WidthMode) bool {
    const box = ctx.tree.get(index);
    if (ctx.beside.box == index or box.flags.beside_floats) {
        const offered: box_tree.RoomBeside = if (ctx.beside.box == index) ctx.beside.room else .{};
        const kept: box_tree.RoomBeside = ctx.tree.rooms.get(index) orelse .{};
        if (@as(u64, @bitCast(kept.width)) != @as(u64, @bitCast(offered.width))) return false;
    }
    return isAsBefore(ctx, index, available, mode);
}

/// `cacheHit`, whatever room there is between floats.
fn isAsBefore(ctx: *const Context, index: Index, available: Available, mode: WidthMode) bool {
    const box = ctx.tree.get(index);
    if (!box.flags.laid_out or box.flags.needs_layout or (isPressed(ctx, box) and !wasPressed(box))) return false;
    if (box.flags.mode_shrink != (mode == .shrink)) return false;
    if ((ctx.beside.box == index or box.flags.beside_floats) and asksAround(ctx.tree, box)) return false;
    const cache = &box.cache;
    if (cache.width != available.width) return false;
    if (!sameOptional(cache.height, available.height) and !isPressed(ctx, box)) return false;
    if (box.more.asked != available.baseline) return false;
    if (box.flags.beside_floats) {
        if (ctx.tree.trimsOf(index) != available.trims) return false;
    } else if (available.trims.any()) return false;
    if (ctx.tree.itemOf(index)) |item| if (!item.given.eql(&item.offered)) return false;
    if (ctx.quirks == .quirks) {
        if (!sameOptional(cache.quirk_height, available.quirk_height)) return false;
        // Quirks Mode 3.7: the body's fill reads its parent's frame. What is stretched down in the body or
        // the html element reads both (`quirkRoom`).
        if (box.html_role == .body or style_mod.stretchesDown(box.style)) return false;
    }
    // A box in its parent's formatting context, beside floats or placing
    // some: where they are moves it.
    if (available.floats) |floats| if (!establishesBfc(ctx.tree, box)) {
        if (floats.count > 0 or box.flags.placed_floats or box.flags.beside_floats) return false;
        // How many lines there are before it is no part of what is compared.
        if (available.clamp != null) return false;
    };
    return true;
}

/// `cacheHit` for the in-flow block children of a box that offers them `width`
/// and `height` in a context with no floats: the same answer, with no
/// formatting-context test - a box that met no floats and placed none reads
/// none.
const Unchanged = struct {
    /// As bits: what was kept is what `optional` made of it.
    width: u64,
    height: u64,

    const flags_of_one: u16 = @bitCast(box_tree.Flags{ .laid_out = true });
    const flags_asked: u16 = @bitCast(box_tree.Flags{ .laid_out = true, .needs_layout = true, .mode_shrink = true, .placed_floats = true, .beside_floats = true });
    const collapses: u16 = @bitCast(box_tree.Flags{ .collapses_through = true });

    /// Null where a child has to be asked for more: a quirk's height, another
    /// baseline than the first one's, whether its lines are trimmed.
    fn of(ctx: *const Context, parent: *const Box, available: *const Available) ?Unchanged {
        if (ctx.quirks == .quirks or available.baseline != .first or parent.more.asked_inside != .first or available.trims.any()) return null;
        return .{ .width = @bitCast(available.width), .height = @bitCast(optional(available.height)) };
    }

    inline fn holds(self: Unchanged, box: *const Box) bool {
        return self.holdsWithout(box, 0);
    }

    inline fn holdsWithout(self: Unchanged, box: *const Box, comptime others: u16) bool {
        const flags: u16 = @bitCast(box.flags);
        const same = flags & (flags_asked | others) == flags_of_one and @as(u64, @bitCast(box.cache.width)) == self.width and @as(u64, @bitCast(box.cache.height)) == self.height;
        if (builtin.mode == .debug and same and box.more.asked != .first) std.debug.panic("html_layout: a box that did not change was asked for its {t} baseline", .{box.more.asked});
        return same;
    }
};

/// The children from `first` on that did not change, up to the first that did,
/// or that is out of the flow or collapses through: each has its place alone,
/// below the content so far and the margins pending, as the general steps of
/// `settle` would put it (a parent laid out again around one changed child - a
/// thousand siblings' worth a read in layout.thrash-1000). The next one.
fn passUnchanged(tree: *Tree, first: Index, unchanged: Unchanged, stack: *Stack) Index {
    var cursor = stack.cursor;
    var pending = stack.pending;
    var baseline = stack.baseline;
    var at = first;
    while (at != box_tree.none) {
        const c = tree.get(at);
        if (c.out_of_flow != .no or !unchanged.holdsWithout(c, Unchanged.collapses)) break;
        const y = cursor + pending.join(c.cache.top).sum();
        c.x = c.margin[left];
        c.y = y;
        if (baseline == null) if (c.baselineOrNull()) |b| {
            baseline = y + b;
        };
        cursor = y + c.height;
        pending = c.cache.bottom;
        at = c.next_sibling;
    }
    if (at == first) return at;
    stack.cursor = cursor;
    stack.pending = pending;
    stack.baseline = baseline;
    stack.collapses_through = false;
    stack.last_collapsed = false;
    stack.held = false;
    return at;
}

/// Whether `box` takes no room now, for the cell that it is right in (`Context.restricted`).
inline fn isPressed(ctx: *const Context, box: *const Box) bool {
    if (ctx.restricted == box_tree.none or box.parent != ctx.restricted) return false;
    return box.style.height.has_percent and (box.style.overflow_y == .auto or box.style.overflow_y == .scroll);
}

fn sameOptional(stored: f64, offered: ?f64) bool {
    const value = offered orelse return std.math.isNan(stored);
    return !std.math.isNan(stored) and stored == value;
}

pub fn optional(value: ?f64) f64 {
    return value orelse std.math.nan(f64);
}

/// How far relative positioning moves `index` (CSS Position 3 3.3, CSS 2
/// 9.4.3): its insets against its containing block's `width` and `height`
/// (null: auto, of which a percentage computes to auto). Over-constrained,
/// the start side of the containing block wins and the top one: the other
/// inset is its negative.
pub fn relativeOffset(tree: *const Tree, index: Index, width: f64, height: ?f64) platform.Point {
    const style = tree.get(index).style;
    const from_left = style_mod.resolve(style, style.inset[left], width);
    const from_right = style_mod.resolve(style, style.inset[right], width);
    const from_top = style_mod.resolve(style, style.inset[top], height);
    const from_bottom = style_mod.resolve(style, style.inset[bottom], height);
    const frame = tree.frameOf(index);
    const rtl = frame != box_tree.none and tree.get(frame).style.direction == .rtl;
    const right_wins = from_right != null and (rtl or from_left == null);
    return .{
        .x = if (right_wins) -from_right.? else from_left orelse 0,
        .y = from_top orelse if (from_bottom) |b| -b else 0,
    };
}

/// Lay out block-level (or atomic) box `index` in `available`: its used
/// width, margins, borders, paddings, its contents and its height.
///
/// (Of it this has the declaration of what a layout keeps, and nothing else: ReleaseSafe fills
/// what is `undefined` where it is declared, 584 bytes for each box here, and `begin` says all of
/// it. So this declaration alone is without runtime safety there, which is lexical: `layoutWith`,
/// `inline` for the stack, keeps every check, as src/html/inner_text.zig has it.)
pub fn layoutBlockLevel(ctx: *Context, index: Index, available: Available, mode: WidthMode) Allocator.Error!Result {
    @setRuntimeSafety(fills_undefined);
    var level: Midway = undefined;
    return layoutWith(&level, ctx, index, available, mode);
}

/// A Debug build fills what is declared `undefined`, so that a test finds what nobody has said.
pub const fills_undefined = builtin.mode == .debug;

// inline: a Debug build has a frame for each call, and this one stands on the stack once for every box around (depth_test.zig).
inline fn layoutWith(level: *Midway, ctx: *Context, index: Index, available: Available, mode: WidthMode) Allocator.Error!Result {
    if (try isCurrent(ctx, index, &available, mode)) return ctx.tree.get(index).result();
    try level.begin(ctx, index, &available, mode);
    defer level.end(ctx, index);
    switch (level.contents) {
        .none => {},
        .inline_level => try level.layoutLines(ctx, index),
        .blocks => level.flow = try layoutBlockChildren(ctx, index, &level.child_available, level.top_separated, &level.result.top),
        else => try layoutInside(ctx, index, level, &available),
    }
    return level.finish(ctx, index, &available, mode);
}

/// What is in a box and is no line and no block of its flow: the items of a flex or a grid
/// container, the parts of a table; or the frames of a frameset and what is in the foreignObjects of a
/// drawing, in the room that the box has, which they make no larger. (No part of
/// `layoutBlockLevel`: each level of a page has the frame of that on the stack, with a place
/// for each call that is in it.)
noinline fn layoutInside(ctx: *Context, index: Index, level: *Midway, available: *const Available) Allocator.Error!void {
    const width = level.child_available.width;
    const height = level.child_available.height orelse 0;
    switch (level.contents) {
        // (One `try` for the three: each has a place of its own on the stack, once for each box around, depth_test.zig.)
        .items => try switch (ctx.tree.get(index).style.display.inner) {
            .flex => flex.layout(ctx, index, level, available),
            .grid => grid.layout(ctx, index, level, available),
            else => math.layout(ctx, index, level, available),
        },
        .table => try table.layout(ctx, index, level, available),
        // (As high as the drawing will be: a container may give it another height than its own style does.)
        .foreign => try foreign.layout(ctx, index, width, level.usedHeight(ctx, index, available, level.content_height)),
        .frames => {
            level.content_height = height;
            try frames.layout(ctx, index, width, height);
        },
        .turned => try turned.layout(ctx, index, level, available),
        .none, .inline_level, .blocks => {},
    }
}

/// Whether box `index` answers from its last layout (`cacheHit`), if only with
/// another height (`takesHeight`).
noinline fn isCurrent(ctx: *Context, index: Index, available: *const Available, mode: WidthMode) Allocator.Error!bool {
    const tree = ctx.tree;
    // A box that answers from its cache too: which of two opposite insets
    // moves it is the direction's of the box that holds it to say
    // (`relativeOffset`), and that may be another one now with nothing the
    // cache compares changed - an inline-block in an inline box of an element
    // whose direction changed, a float under an element that is a block now.
    if (tree.get(index).style.position == .relative) try tree.setOffset(ctx.allocator, index, relativeOffset(tree, index, available.width, available.height));
    if (tree.itemOf(index) == null) return cacheHit(ctx, index, available.*, mode);
    // An item of a grid is measured before the height of its area is known, and laid out in
    // that: another one is nothing to an item that has no size of it.
    if (ctx.quirks != .quirks and !isOfHeight(tree.get(index))) tree.get(index).cache.height = optional(available.height);
    return cacheHit(ctx, index, available.*, mode) or try takesHeight(ctx, index, available, mode);
}

/// Whether a size of `box`, or of something in it that ignores it, is a part of the height
/// that it is offered, or its lines go as far down as that.
fn isOfHeight(box: *const Box) bool {
    const style = box.style;
    return style.height.has_percent or style.height.kind == .stretch or style.min_height.has_percent or style.max_height.has_percent or box.kind == .anonymous_block or
        crossesLines(style);
}

/// Whether the lines of a box of `style` go down where it stands (turn.zig).
pub fn crossesLines(style: *const LayoutStyle) callconv(hot) bool {
    return style.writing_mode != .horizontal_tb and Turn.of(style.writing_mode).crosses;
}

/// Item `index` is given another height than in its last layout, and nothing else:
/// where nothing in it is by its height its contents stay as they are, and this
/// is all of its layout. So an item that is measured and then stretched, which
/// most are, is laid out once. (Blink reuses the layout of a box whose block-size
/// changed so, where no descendant depends on a percentage of it:
/// layout_utils.cc, CalculateSizeBasedLayoutCacheStatusWithGeometry; Gecko does
/// where the item has no percentage and is no scroll container:
/// FlexItem::NeedsFinalReflow.)
noinline fn takesHeight(ctx: *Context, index: Index, available: *const Available, mode: WidthMode) Allocator.Error!bool {
    const tree = ctx.tree;
    const item = tree.itemOf(index).?;
    const box = tree.get(index);
    const offered = item.offered;
    if (std.math.isNan(offered.height)) return false;
    if (item.reads_height or box.replaced != .no or box.html_role.isButton() or box.html_role == .frameset or ctx.quirks == .quirks) return false;
    // (Its width may be of its height. Or where its contents are is, or how long their lines are.)
    if (box.style.aspect_ratio > 0 or alignsContents(box.style) or box.style.writing_mode != .horizontal_tb) return false;
    if (box.style.display.inner != .flow and box.style.display.inner != .flow_root) return false;
    // The baseline of a scroll container is held to its height (`onItself`): where that
    // did so, only a layout says where its line is.
    const held = style_mod.isScrollContainer(box.style) and !std.math.isNan(box.baseline);
    if (held and (box.baseline <= 0 or box.baseline >= box.height)) return false;
    item.offered.height = item.given.height;
    item.offered.definite = item.given.definite;
    item.offered.held = item.given.held;
    item.offered.by_contents = item.given.by_contents;
    const as_before = cacheHit(ctx, index, available.*, mode);
    item.offered = offered;
    if (!as_before) return false;
    const border = box.border();
    // (The room of a legend is in the paddings, but for a fieldset whose height knows nothing of it that is of what is in it: `Midway.legend_inside`.)
    const legend_room = if (style_mod.holdsHeight(box.style)) tree.legendRoom(index) else 0;
    const frame = border[top] + border[bottom] + box.padding[top] + box.padding[bottom] - legend_room;
    const content_height = @max(0, offered.height - frame);
    const end = item.contents.end;
    try tree.setContentEnd(ctx.allocator, index, if (isBelow(end.all, content_height - legend_room)) end else null);
    box.height = content_height + frame;
    if (held) box.baseline = onItself(box, box.baseline);
    box.flags.overflow_valid = false;
    item.given = offered;
    if (box.isSizeContainer()) tree.noteSized(index);
    if (ctx.fresh) |fresh| fresh.note(index);
    return true;
}

/// An item of whose height box `index` has a percentage, or is moved by one, or has lines
/// that go as far down as there is room (turned.zig), is told so (`takesHeight`).
pub fn readsHeight(ctx: *const Context, index: Index) void {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    if (!asksForHeight(style) and !style_mod.stretchesDown(style) and
        (style.position != .relative or (!style.inset[top].has_percent and !style.inset[bottom].has_percent)) and
        !(crossesLines(style) and (style.height.kind != .length or style.min_height.kind == .fit_content or style.max_height.kind == .fit_content))) return;
    var at = tree.get(index).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const around = tree.get(at);
        if (tree.itemOf(at)) |item| if (!item.reads_height) {
            item.reads_height = true;
            tree.heights_read +%= 1;
        };
        // An anonymous block and an inline box are ignored by a percentage in them. (It is of
        // what such an item is offered: the height of an area is known after it was measured.)
        if (around.kind == .anonymous_block or around.kind == .inline_box) continue;
        // Quirks Mode 3.5: a `height` goes past a block that has none of its own, and so do its limits.
        if (ctx.quirks != .quirks or !asksForHeight(style) or !passesQuirkHeight(ctx.tree, around)) return;
        if (around.style.height.kind == .length and !around.style.height.has_percent) return;
    }
}

/// The rendered legend of fieldset `index`, if it has one, laid out in `width`, that of the contents, and put on the border (HTML 15.3.12): how much room it takes below
/// that (`Tree.legend_rooms`).
///
/// Across it is where a block of its width would be, but that of `justify-self` counts what the `align` attribute stands for alone: an author's has no effect on a legend
/// in Chrome 160, Firefox 162 and Safari 27.3 (docs/deviations.md). Down it is in the middle of the border, as far as its margins let it: its margin box stays within the
/// room that the border has, and begins where that does if there is none, as in Firefox. (The text has "its border box [...] centered over the border", and a room "whichever
/// is greater" of the border and the margin box: with one margin alone the two are not both possible. In Chrome the margin above it counts for nothing, and in Safari it is
/// outside of the fieldset.)
noinline fn layOutLegend(ctx: *Context, index: Index, width: f64, height: ?f64, quirk_height: ?f64) Allocator.Error!f64 {
    const tree = ctx.tree;
    const legend = tree.legendOf(index);
    if (legend == box_tree.none) {
        try tree.setLegendRoom(ctx.allocator, index, 0);
        return 0;
    }
    _ = try layoutBlockLevel(ctx, legend, .{ .width = width, .height = height, .quirk_height = quirk_height }, .shrink);
    const box = tree.get(index);
    const own = tree.get(legend);
    const margins = style_mod.margins(own.style, width);
    const rest = width - own.width - (margins[left] orelse 0) - (margins[right] orelse 0);
    const rtl = box.style.direction == .rtl;
    var before: f64 = 0;
    if ((margins[left] == null or margins[right] == null) and rest >= 0) {
        if (margins[left] == null) own.margin[left] = if (margins[right] == null) rest / 2 else rest;
        if (margins[right] == null) own.margin[right] = rest - own.margin[left];
    } else {
        // (One that is wider than the contents begins where they do, whatever side it is asked to be at: else nobody could scroll to its beginning.)
        const side: LegendSide = if (rest < 0) .start else try legendSide(ctx, legend);
        before = switch (side) {
            .start => if (rtl) rest else 0,
            .left => 0,
            .center => rest / 2,
            .right => rest,
        };
    }
    const border_top = box.border()[top];
    const above = margins[top] orelse 0;
    const taken = above + own.height + (margins[bottom] orelse 0);
    const room = @max(0, taken - border_top);
    const to_middle = @max(0, @min((border_top - own.height) / 2 - above, border_top - taken));
    own.x = own.margin[left] + before;
    own.y = above + to_middle - border_top - box.padding[top] - room;
    try tree.setLegendRoom(ctx.allocator, index, room);
    return room;
}

/// What is asked of the lines of `index` by its own `text-box-trim`, and by that of a box around it, `asked`. "This property does not apply to, or propagate through, flex, grid, or
/// table formatting contexts", and "if there is intervening non-zero padding or borders, there is no effect" (CSS Inline 3 6.2): a cell and a caption are block containers of their own,
/// and one with a formatting context of its own among others in its parent's is passed (Chrome 160, and WPT css/css-inline/text-box-trim/new-fc-001.html; Firefox 162 passes one that clips
/// and no `flow-root`, Safari 27.3 neither, and Firefox a flex container, a grid and a table too). In a multi-column container "every column" is trimmed by its own property, and none by that
/// of a box around it (Firefox and Safari; Chrome trims the start of the first).
noinline fn trimsInside(tree: *const Tree, index: Index, asked: box_tree.Trims) box_tree.Trims {
    const box = tree.get(index);
    const style = box.style;
    var inside: box_tree.Trims = .{};
    const display = style.display;
    const holds_lines = box.replaced == .no and box.html_role != .list_box and if (display.box == .internal) (display.internal == .table_cell or display.internal == .table_caption) else display.inner == .flow or display.inner == .flow_root;
    if (!holds_lines) return .{};
    if (!columns.asksFor(style)) {
        const border = box.border();
        inside.start = asked.start and border[top] == 0 and box.padding[top] == 0;
        inside.end = asked.end and border[bottom] == 0 and box.padding[bottom] == 0;
    }
    inside.start = inside.start or style.text_box_trim_start;
    inside.end = inside.end or style.text_box_trim_end;
    return inside;
}

const LegendSide = enum { start, left, center, right };

/// Which side of the contents `legend` is at (HTML 15.3.12's rules for its `align` attribute).
fn legendSide(ctx: *Context, legend: Index) Allocator.Error!LegendSide {
    const named = (try ctx.reader.attribute(ctx.tree.get(legend).node, "align")) orelse return .start;
    inline for (.{ .left, .center, .right }) |side| if (std.ascii.eqlIgnoreCase(named, @tagName(side))) return side;
    return .start;
}

/// A box's layout while its contents are laid out: what its end needs of its
/// beginning.
///
/// A page has a thousand boxes in one another (box_tree.max_depth), and the
/// functions that call themselves for what is in a box are on the stack once for
/// each: `layoutBlockLevel` with `layoutBlockChildren` or `inline_layout.layout`,
/// `intrinsicContent` with `intrinsicOuter`, and the builder's `element` with
/// `childrenOf`. So what such a function needs on the way down and back is all that
/// it has there, and what it does before and after are functions of their own,
/// `noinline`, which have returned before the next box is entered. (With all of it
/// in `layoutBlockLevel` and `layoutBlockChildren` those took 9,300 bytes a box in a
/// Debug build, which has a place for every local and every value in between, and a
/// page 900 deep filled 8 MB. depth_test.zig says what each kind of box may take.)
pub const Midway = struct {
    /// What its contents are laid out in.
    child_available: Available,
    /// A box that establishes a formatting context keeps its own floats
    /// (CSS 2 9.4.1), the rest share their context's.
    own_floats: FloatContext,
    result: Result,
    contents: enum { none, inline_level, blocks, items, table, frames, foreign, turned },
    /// What its block-level children left (`.blocks`), or its items (`.items`: how
    /// high their lines are, and its baseline), or a table's parts.
    flow: FlowResult,
    /// How wide the content box of a table would be with the columns that it hides.
    grid_width: f64,
    /// It is `Context.restricted`'s, and takes no room.
    pressed: bool,
    frame_v: f64,
    /// The room of the rendered legend of a fieldset that is as high as if nothing were in it: a part of its height, and not of its contents' room.
    legend_inside: f64,
    extra_v: f64,
    /// A replaced box's, or its lines'; how far down its items go.
    content_height: f64,
    /// Its last line's end, where a block in an inline box comes after it.
    lines_end: ?f64,
    /// The margin that ends its blocks and that is in it for its own height alone: it is
    /// below what it would be of itself.
    margin_below: f64,
    specified_height: ?f64,
    ratio_height: ?f64,
    /// How long the lines of its turned box are, held by what its height says of its contents: turned.zig.
    turned_line: ?f64,
    /// Its style, with a length for each size that is `stretch`: `end` frees it then.
    style: *const LayoutStyle,
    floats_before: usize,
    bfc: bool,
    shares: bool,
    top_separated: bool,
    bottom_separated: bool,
    may_collapse_through: bool,
    /// `Context.measuring` and `unfinished` as they were.
    measuring: bool,
    unfinished: usize,

    /// Its width and margins, and what its contents are laid out in.
    noinline fn begin(level: *Midway, ctx: *Context, index: Index, offered: *const Available, mode: WidthMode) Allocator.Error!void {
        const available = offered.*;
        const tree = ctx.tree;
        tree.layouts += 1;
        tree.dropLineTops(ctx.allocator, index);
        const box = tree.get(index);
        var style = box.style;
        if (tree.has_columns) tree.dropColumns(ctx.allocator, index);
        level.measuring = ctx.measuring;
        level.unfinished = ctx.unfinished;
        // The line that it is on is by its baseline, which only a layout says; where the columns of
        // a container end is of where everything in it is; and a list box is as high as so many of
        // its rows.
        const rare = box_tree.StyleStore.Shared.around(style).rare;
        if (box.kind == .atomic_inline or rare.columns or box.html_role == .list_box or box.style.display.inner == .math) ctx.measuring = false;
        if (tree.items.items.len != 0) readsHeight(ctx, index);
        if (box.html_role == .frameset) try frames.fillWindow(ctx, index);
        const given = givenTo(tree, index);
        const given_width: ?f64 = numberOrNull(given.width);
        const given_height: ?f64 = numberOrNull(given.height);
        if (style.direction == .rtl and !tree.keeps_lefts) try tree.keepNear(ctx.allocator, true, false);
        const cb_width = available.width;
        const beside: ?f64 = if (ctx.beside.box == index) numberOrNull(ctx.beside.room.width) else null;
        if (ctx.beside.box == index or box.flags.beside_floats) try tree.setRoom(ctx.allocator, index, if (ctx.beside.box == index) ctx.beside.room else null);
        const border = box.border();
        const sides_of = if (ctx.sides.box == index) ctx.sides.of else cb_width;
        box.padding = style_mod.paddings(style, sides_of);
        const part = box.part();
        // A cell is as large as its table says: its margins count for nothing (CSS 2 8.3), nor does an aspect ratio, a least or a largest size (CSS
        // Sizing 4 4, CSS 2 10.7; the three browsers).
        const is_cell = part == .cell;
        const margins: [4]?f64 = if (is_cell) @splat(0) else style_mod.margins(style, sides_of);
        // (The paddings of a table or a fieldset whose lines run another way are in there: those in percent count beside what it says of its size, and what its contents take, from here on.)
        const framed: [2]f64 = if (tree.has_turned) turned.percentSides(tree, index, sides_of) else @splat(0);
        const extra_h = style_mod.sizingExtra(style, box.padding, border, true) - if (style.box_sizing == .content_box) framed[0] else 0;
        var extra_v = style_mod.sizingExtra(style, box.padding, border, false) - if (style.box_sizing == .content_box) framed[1] else 0;
        const frame_h = box.padding[left] + box.padding[right] + border[left] + border[right];
        var frame_v = box.padding[top] + box.padding[bottom] + border[top] + border[bottom];
        box.flags.shrink = false;

        var content_width: f64 = undefined;
        var replaced_height: ?f64 = null;
        const placing: ?*const Placing = if (box.out_of_flow.isPositioned()) &ctx.placing else null;
        const placed_height: ?f64 = if (placing) |p| if (p.height) |h| @max(0, h - (margins[top] orelse 0) - (margins[bottom] orelse 0) - frame_v) else null else null;
        // What there is for an automatic width, and what its contents would take where
        // they say how narrow or how wide it may be.
        const stretched = if (placing) |p| p.width else null;
        const room = stretched orelse if (placing) |p| p.room else beside orelse cb_width;
        const fill = @max(0, room - (margins[left] orelse 0) - (margins[right] orelse 0) - frame_h);
        const across: platform.LayoutAlign = if (mode == .normal and box.out_of_flow == .no) asksAcross(tree, box) else .{};
        // One that is to `stretch` is as wide as there is room for it, a table and a picture too, and with automatic margins (as in Chrome 160: docs/deviations.md).
        const is_stretched = across.position == .stretch and style.width.kind == .auto;
        if (is_stretched or rare.stretches) {
            style = try stretchedStyle(ctx, index, offered, fill + extra_h, frame_v, extra_v, is_stretched);
            if (style_mod.stretchesDown(box.style)) tree.stretches_down = true;
        }
        level.style = style;
        errdefer level.freeStyle(ctx, index);
        // Its height as far as it is not by its contents or its width, and whether
        // a percentage in it is of that.
        const height_basis = percentHeightBasis(ctx, box, available);
        level.pressed = isPressed(ctx, box);
        var own_height: ?f64 = if (given_height) |h| @max(0, h - frame_v) else if (given.by_contents) null else if (level.pressed) 0 else style_mod.contentSize(style, style.height, height_basis, extra_v) orelse placed_height;
        var known_height: ?f64 = if (given_height != null) (if (given.definite) own_height else null) else if (own_height) |h| style_mod.clamp(style, h, style.min_height, style.max_height, height_basis, extra_v) else null;
        // (An anonymous box is ignored by a percentage in it, CSS 2 9.2.1.1: that is of
        // what the box is in.)
        const ignored = box.kind == .anonymous_block;
        const around: [2]?f64 = .{ available.width, available.height };
        const known: Known = if (ignored) .{ .box = index, .around = around, .height = available.height, .quirk_height = available.quirk_height } else .{ .box = index, .around = around, .height = known_height, .quirk_height = known_height orelse if (ctx.quirks == .quirks and passesQuirkHeight(tree, box)) passedHeight(tree, index, available.quirk_height, margins, frame_v) else null };
        const holds_table = holdsTable(tree, index);
        const sizes: ?Intrinsic = if (holds_table)
            (try widthsAs(ctx, known)).with(framed[0])
        else if (part == .table)
            tableByRatio(style, try widthsAs(ctx, known), given_width != null or style_mod.contentSize(style, style.width, cb_width, extra_h) != null, known_height, height_basis, extra_h, extra_v)
        else if (box.replaced == .no and !is_cell and rare.held_by_contents and given_width == null)
            // (What its contents take where its height is known is what the ratio says.)
            (if (style.aspect_ratio > 0 and known_height != null) evenly(ratioWidth(style, known_height.?, extra_h, extra_v)) else bothByRatio(style, try (if (box.style.display.inner.isInFormula()) math.widthsBefore(ctx, index, known, mode == .shrink and stretched == null) else widthsAs(ctx, known)), height_basis, extra_h, extra_v))
        else
            null;
        if (box.replaced != .no) {
            const is_fitted = fitted.isFitted(box);
            var own = if (is_fitted) try fitted.naturalOf(ctx, index, fill) else try tree.naturalOf(ctx.reader, index);
            // What its container makes of its sizes, or its insets; where that is one of
            // them the other is by its ratio.
            const width: ?f64 = if (given_width) |w| @max(0, w - frame_h) else if (stretched != null) style_mod.clamp(style, fill, style.min_width, style.max_width, cb_width, extra_h) else null;
            const height_around = heightOfCell(tree, box) orelse available.height;
            // (In quirks mode a percentage of a height further up is one that is given.)
            const further_up: ?f64 = if (height_around == null and height_basis != null) known_height else null;
            const height: ?f64 = if (given_height) |h| @max(0, h - frame_v) else if (placed_height) |h| style_mod.clamp(style, h, style.min_height, style.max_height, height_around, extra_v) else further_up;
            for (0..3) |_| {
                const size = if (style != box.style)
                    sizeAsStretched(box, style, own, .{ cb_width, height_around }, .{ extra_h, extra_v }, fill, .{ width, height })
                else if (width == null and height == null)
                    replaced.contentSize(box, own, cb_width, height_around, extra_h, extra_v, fill)
                else
                    replaced.sizeOfItem(box, own, cb_width, height_around, extra_h, extra_v, width, height, fill);
                content_width = size[0];
                replaced_height = size[1];
                // (A text area is as high as its lines are in the width that it has come to.)
                if (!is_fitted or !fitted.wraps(box) or own.?.width == content_width) break;
                own = try fitted.naturalIn(ctx, index, content_width);
            }
        } else if (given_width) |w| {
            content_width = @max(0, w - frame_h, if (sizes) |of| of.min else 0);
        } else if (style_mod.contentSize(style, style.width, cb_width, extra_h)) |w| {
            // (Across its lines its contents make a box with a ratio as wide as that makes it of them, and that is what it says: CSS Sizing 4 5.1.)
            const is_by_ratio = sizes != null and style.aspect_ratio > 0 and known_height == null and !holds_table and crossesLines(style);
            content_width = within(style, w, cb_width, extra_h, if (is_by_ratio) evenly(w) else sizes, fill);
        } else if (style.aspect_ratio > 0 and known_height != null and stretched == null and style.width.kind != .stretch) {
            // CSS Sizing 4 aspect-ratio: an auto width from a definite height
            // through the preferred aspect ratio (the box-sizing box's).
            // (A table in it whose lines go down has them as long as they need to be, however low it is to be.)
            // (And any other's are as long as its least and its largest height say of what is in it.)
            const line = if ((holds_table or isHeldHigh(style)) and crossesLines(style)) try turned.lineOf(ctx, index, known_height.?, around) else known_height.?;
            content_width = ratioWidth(style, line, extra_h, extra_v);
            // (Not of one that a grid makes as high as its area, Chrome, but where that is how long its lines are.)
            if (hasRatioMinimum(style) and (given_height == null or !tree.get(box.parent).isGridContainer() or crossesLines(style))) {
                content_width = @max(content_width, (try widthsAs(ctx, known)).min);
                box.flags.shrink = true;
            }
            content_width = within(style, content_width, cb_width, extra_h, sizes, fill);
        } else {
            // A table's auto width is its content's (CSS Tables 3 3.9.1):
            // shrink-to-fit, but between two insets where its alignment says `stretch`. So is a button's: "if the computed value of
            // 'inline-size' is 'auto', then the used value is the fit-content inline size"
            // (HTML 15.5.3), but between two insets (Chrome and Firefox); and a list box's, of
            // which the text says nothing, in all three browsers. And so is that
            // of a flex or a grid container whose lines are vertical: it is how high the lines,
            // or the rows, make it, its "block size" (CSS Writing Modes 4 7.3); and of what is aligned
            // in the room beside it.
            const of_contents = isOfContents(across) or box.html_role.isButton() or box.html_role == .list_box or (crossesLines(style) and (box.isItemContainer() or tree.turnedIn(index) != box_tree.none));
            const width_mode: WidthMode = if (stretched != null) .normal else if (part == .table or of_contents or holds_table) .shrink else mode;
            // From its content: a change inside it may change its width
            // (incremental.zig lays it out again).
            box.flags.shrink = width_mode == .shrink or isNamed(style.width);
            content_width = if (box.flags.shrink) ofContents(sizes orelse (try widthsAs(ctx, known)).with(framed[0]), style_mod.roomToFit(style, style.width, cb_width, extra_h, fill, fill), if (isNamed(style.width)) style.width.kind else .fit_content) else fill;
            // (Where its lines go down they were held by that, and made this width: turned.zig `widths`.)
            if (style.width.kind != .stretch and !crossesLines(style)) content_width = heldByRatio(style, content_width, true, height_basis, extra_h, extra_v);
            content_width = within(style, content_width, cb_width, extra_h, sizes, fill);
        }
        // (It is as wide as its columns need, or as its rows do, whatever width it has.)
        if (holds_table) content_width = @max(content_width, sizes.?.min);
        // (The lines of a turned box are as long as the box around it says, which asks what is in it: turned.zig.)
        if (sizes != null or box.html_role == .turned) box.flags.shrink = true;
        level.grid_width = content_width;
        if (part == .table) content_width = try table.shownWidth(ctx, index, content_width, &known);
        var legend_room: f64 = 0;
        level.legend_inside = 0;
        if (tree.isFieldset(index)) {
            // "if the computed 'block-size' is not 'auto', the space allocated for the rendered legend's margin box that spills out past the border, if any, is
            // expected to be subtracted from the 'block-size'. If the content box's block-size would be negative, then let the content box's block-size be 0"
            // (HTML 15.3.12). So with each other height that its style says.
            // (What is a percentage of its height in the legend is of all of that.)
            legend_room = try layOutLegend(ctx, index, content_width, known_height, known.quirk_height);
            box.padding[top] += legend_room;
            // One that is as high as if nothing were in it (CSS Contain 2 3.2) has no legend for that either: its contents begin below it, and it is as high as it says, or as its
            // container does, however little that is (Chrome 160 and Firefox 162; Safari 27.3 only of itself).
            if (style_mod.holdsHeight(style)) {
                level.legend_inside = legend_room;
                legend_room = 0;
            }
            frame_v += legend_room;
            extra_v += legend_room;
            if (own_height) |h| own_height = @max(0, h - legend_room);
            if (known_height) |h| known_height = @max(0, h - legend_room);
        }
        // 10.3.3's constraint: auto margins take what is left (both: centred), and
        // are 0 where that is less than nothing; over-constrained, the end margin
        // gives (ltr: the right one).
        box.margin = .{ margins[top] orelse 0, margins[right] orelse 0, margins[bottom] orelse 0, margins[left] orelse 0 };
        if (mode == .normal and box.out_of_flow == .no) {
            const rest = (beside orelse cb_width) - content_width - frame_h;
            const left_over = rest - box.margin[left] - box.margin[right];
            const automatic = margins[left] == null or margins[right] == null;
            if (automatic and left_over >= 0) {
                if (margins[left] == null) box.margin[left] = if (margins[right] == null) left_over / 2 else left_over;
                if (margins[right] == null) box.margin[right] = rest - box.margin[left];
            } else if (if (automatic) null else if (across.position != .normal) alignedAcross(tree, box, across, left_over) else if (left_over > 0) alignedBeside(tree, box, left_over) else null) |before| {
                box.margin[left] += before;
                box.margin[right] = rest - box.margin[left];
            } else if (containerDirection(tree, box) == .rtl) {
                // Over-constrained: the containing block's direction says which
                // margin gives (CSS 2 10.3.3) - not the box's own.
                box.margin[left] = rest - box.margin[right];
            } else {
                box.margin[right] = rest - box.margin[left];
            }
        }
        box.width = content_width + frame_h;

        // The height a percentage of the children resolves against; an auto
        // height with a preferred aspect ratio is the width's through it (CSS
        // Sizing 4), as a minimum the content may exceed (its automatic minimum).
        // One that is called after its contents (`max-content`) is an automatic one.
        // (`auto` with a ratio is of the content box, whatever `box-sizing` says, and that has the room of a legend in it.)
        // (Of a table whose lines go down it goes from what is said of its width, however much more its rows need.)
        const of_width = if (holds_table and style.aspect_ratio > 0 and crossesLines(style)) @min(content_width, turned.saidOfTable(tree, index, style, cb_width, sides_of) orelse content_width) else content_width;
        const by_ratio = if (replaced_height == null and own_height == null and !is_cell) ratioHeight(style, of_width, extra_h, extra_v) else null;
        const ratio_height = if (by_ratio) |h| (if (style.aspect_ratio_auto) @max(0, h - legend_room) else h) else null;
        const specified_height = replaced_height orelse own_height;
        const bfc = establishesBfc(tree, box);
        const shares = !bfc and available.floats != null;
        const floats_before = if (shares) available.floats.?.count else 0;
        const definite_height = if (replaced_height == null and (given_height != null or own_height != null))
            known_height
        else if (specified_height orelse ratio_height) |h| style_mod.clamp(style, h, style.min_height, style.max_height, height_basis, extra_v) else null;
        const height_inside = if (definite_height) |h| (if (level.legend_inside == 0) h else @max(0, h - level.legend_inside)) else null;
        level.child_available = .{
            .width = if (rare.columns) try columns.begin(tree, ctx.allocator, index, content_width, height_inside) else content_width,
            .height = if (ignored) available.height else height_inside,
            .floats = if (shares) available.floats else &level.own_floats,
            .bfc_x = if (shares) available.bfc_x + box.margin[left] + border[left] + box.padding[left] else 0,
            .bfc_y = if (shares) available.bfc_y + border[top] + box.padding[top] else 0,
            .top = available.top,
            // Quirks Mode 3.5 steps 3-5: a height that is not auto ends the
            // walk here; an auto-height block container passes its own
            // ancestor's on; anything else (absolutely positioned, not a block
            // container, a table cell) stops it at auto.
            .quirk_height = if (ignored) available.quirk_height else height_inside orelse known.quirk_height,
            .baseline = askedInside(box, available.baseline),
            .clamp = if (shares) available.clamp else null,
        };
        if (available.trims.any() or box.flags.beside_floats) try tree.setTrimmed(ctx.allocator, index, available.trims);
        if (available.trims.any() or style.text_box_trim_start or style.text_box_trim_end) level.child_available.trims = trimsInside(tree, index, available.trims);

        level.own_floats.makeEmpty();
        level.result = .{ .top = Strut.of(box.margin[top]), .bottom = Strut.of(box.margin[bottom]) };
        const top_separated = bfc or border[top] > 0 or box.padding[top] > 0 or box.replaced != .no;
        const bottom_separated = bfc or border[bottom] > 0 or box.padding[bottom] > 0 or specified_height != null or box.replaced != .no;
        // The floats that waited are at this box's top (`offerOf`), and no margin of what is below its own border or padding moves that (CSS 2 8.3.1).
        // (But a picture's may be below them yet, once it is known how high it is: `offeredLess`. It has nothing in it that is beside them.)
        if (top_separated and shares and box.replaced == .no) available.floats.?.settle();
        // CSS 2 8.3.1: a box collapses through - its own top and bottom margins
        // adjoin - when it establishes no formatting context, has zero
        // min-height, a zero or auto height, no border or padding and no in-flow
        // content. A zero height does not stop it, though any height stops the
        // last child's bottom margin adjoining the box's (bottom_separated).
        const zero_height = (specified_height orelse 0) == 0 and style_mod.resolveOr(style, style.min_height, height_basis, 0) <= 0;
        const may_collapse_through = !top_separated and zero_height and frame_v == 0;
        box.baseline = std.math.nan(f64);

        level.contents = if (tree.turnedIn(index) != box_tree.none) .turned else if (box.isDrawing()) (if (box.first_child == box_tree.none) .none else .foreign) else if (box.replaced != .no) .none else if (box.laysOutItself()) .items else if (part == .table) .table else if (box.html_role == .frameset) .frames else if (hasOnlyInlineChildren(tree, index)) .inline_level else .blocks;
        level.content_height = replaced_height orelse 0;
        if (box.replaced != .no) {
            box.baseline = replaced.baseline(box, replaced_height.?) orelse std.math.nan(f64);
            // (The popup of a select, which is in the top layer.)
            if (box.replaced == .select and box.first_child != box_tree.none) try recordStatic(ctx, box.first_child, .{ .origin_box = index, .x = 0, .y = 0 });
        }
        level.lines_end = null;
        level.margin_below = 0;
        level.frame_v = frame_v;
        level.extra_v = extra_v;
        level.specified_height = specified_height;
        level.ratio_height = ratio_height;
        level.turned_line = null;
        level.floats_before = floats_before;
        level.bfc = bfc;
        level.shares = shares;
        level.top_separated = top_separated;
        level.bottom_separated = bottom_separated;
        level.may_collapse_through = may_collapse_through;
        // (The last that may fail: `end` has it back.)
        if (style.line_clamp != 0) {
            const clamp = try ctx.allocator.create(Clamp);
            clamp.* = .{ .left = style.line_clamp };
            level.child_available.clamp = clamp;
        }
    }

    /// What the box had of its own while its contents were laid out.
    fn end(level: *Midway, ctx: *Context, index: Index) void {
        level.own_floats.deinit(ctx.allocator);
        level.freeStyle(ctx, index);
        if (ctx.tree.get(index).style.line_clamp == 0) return;
        const clamp = level.child_available.clamp.?;
        clamp.ends.deinit(ctx.allocator);
        ctx.allocator.destroy(clamp);
    }

    fn freeStyle(level: *Midway, ctx: *Context, index: Index) void {
        if (level.style != ctx.tree.get(index).style) ctx.allocator.destroy(level.style);
    }

    /// The lines of a token, or its blocks (math.zig), and whether it has these.
    pub fn layoutFlow(level: *Midway, ctx: *Context, index: Index) Allocator.Error!bool {
        if (hasOnlyInlineChildren(ctx.tree, index)) {
            try level.layoutLines(ctx, index);
            return false;
        }
        level.flow = try layoutBlockChildren(ctx, index, &level.child_available, level.top_separated, &level.result.top);
        const box = ctx.tree.get(index);
        level.content_height = level.flowEnds(index, box, &level.flow);
        box.baseline = if (level.flow.baseline) |own| own + box.border()[top] + box.padding[top] else std.math.nan(f64);
        return true;
    }

    /// The lines of a box with inline-level children, and the blocks between them.
    fn layoutLines(level: *Midway, ctx: *Context, index: Index) Allocator.Error!void {
        var lines: inline_layout.Lines = .{};
        try inline_layout.layout(ctx, index, &level.child_available, level.top_separated, &level.result.top, &lines);
        try level.linesLaidOut(ctx, index, &lines);
    }

    noinline fn linesLaidOut(level: *Midway, ctx: *Context, index: Index, lines: *const inline_layout.Lines) Allocator.Error!void {
        const box = ctx.tree.get(index);
        const style = box.style;
        const border = box.border();
        level.content_height = lines.height;
        if (lines.baseline) |b| box.baseline = border[top] + box.padding[top] + b;
        if (lines.flow) |*flow| {
            level.content_height = level.flowEnds(index, box, flow);
            level.lines_end = lines.lines_end;
        } else if (level.cutOff(index)) |cut| {
            cut.whole = lines.height;
            level.content_height = cut.end;
        } else if (!lines.has_lines and (style.line_if_empty or box.html_role == .input_button or isLineOfMarker(ctx.tree, index))) {
            // An empty editing host keeps one line, the strut's (its
            // out-of-flow children are no content): Blink's
            // LayoutBlock::HasLineIfEmpty; Gecko and WebKit give an empty
            // editable block a line too, for the caret. So does a button made
            // with <input> that says nothing, and a list item, whose marker is on
            // that line.
            var line = loneLine(ctx.tree, index);
            if (level.child_available.trims.any()) {
                const edges = inline_layout.edgesOf(ctx.tree, index);
                if (level.child_available.trims.start) line.above = edges[0];
                if (level.child_available.trims.end) line.below = edges[1];
            }
            level.content_height = line.above + line.below;
            if (level.child_available.clamp) |clamp| clamp.left -|= 1;
            box.baseline = border[top] + box.padding[top] + line.above;
            if (ctx.tree.has_columns) try keepLine(ctx, index, .{ .top = 0, .bottom = level.content_height, .baseline = line.above });
        } else if (lines.height <= 0 and !lines.has_lines and level.may_collapse_through) {
            // Line boxes separate the top margin from the bottom one; with
            // none (or only zero-height ones: CSS 2 9.4.2) the box may
            // collapse through.
            level.result.collapses_through = true;
        }
    }

    /// `line` is the one that box `index` has with nothing on it: no column ends in that (columns.zig).
    noinline fn keepLine(ctx: *Context, index: Index, line: columns.LineBox) Allocator.Error!void {
        const own = try ctx.allocator.dupe(columns.LineBox, &.{line});
        errdefer ctx.allocator.free(own);
        try ctx.tree.keepLineBoxes(ctx.allocator, index, own);
    }

    /// Where the box `index` is cut off, if a line-clamp container does so in it.
    fn cutOff(level: *const Midway, index: Index) ?*Clamp.End {
        const clamp = level.child_available.clamp orelse return null;
        return clamp.endOf(index);
    }

    /// How high the content of `box` is whose blocks came to `flow`: what of it is shown, where a line-clamp container cuts it off.
    fn flowEnds(level: *Midway, index: Index, box: *const Box, flow: *const FlowResult) f64 {
        if (level.specified_height != null and !level.bfc and box.padding[bottom] == 0 and box.border()[bottom] == 0) level.margin_below = flow.trailing.sum();
        const cut = level.cutOff(index) orelse return endFlow(flow.*, level.bottom_separated, level.may_collapse_through, &level.result);
        var result = level.result;
        cut.whole = endFlow(flow.*, level.bottom_separated, level.may_collapse_through, &result);
        return endFlow(.{ .end = cut.end, .trailing = cut.trailing, .collapses_through = false, .baseline = cut.baseline }, level.bottom_separated, false, &level.result);
    }

    /// Whether `box` is the turned one that has all of a cell in it, whose lines run in another way than those of the table (turned.zig): `vertical-align` moves it by how high its contents are.
    fn isAllOfCell(tree: *const Tree, box: *const Box) bool {
        return box.html_role == .turned and box.parent != box_tree.none and tree.get(box.parent).part() == .cell;
    }

    /// Its height and its baseline, and what a later layout compares.
    noinline fn finish(level: *Midway, ctx: *Context, index: Index, offered: *const Available, mode: WidthMode) Allocator.Error!Result {
        const available = offered.*;
        const tree = ctx.tree;
        const box = tree.get(index);
        const style = level.style;
        const border = box.border();
        const frame_v = level.frame_v;
        const bfc = level.bfc;
        const own_floats = &level.own_floats;
        const result = &level.result;
        var content_height = level.content_height;
        if (level.contents == .items or level.contents == .table) {
            content_height = level.flow.end;
            box.baseline = if (level.flow.baseline) |b| b + border[top] + box.padding[top] else std.math.nan(f64);
        } else if (level.contents == .blocks) {
            const flow = &level.flow;
            content_height = level.flowEnds(index, box, flow);
            const baseline = if (level.cutOff(index)) |cut| cut.baseline else flow.baseline;
            box.baseline = if (baseline) |b| b + border[top] + box.padding[top] else std.math.nan(f64);
            // A list item that has blocks and none of them a line: the box is as
            // high as its marker's line, its own edges among that. CSS Lists 3 3.5
            // leaves it open ("The size or contents of the marker box may affect
            // the height of the principal block box ... this interaction is also not
            // defined"). It is Chrome's way (Blink's UnpositionedListMarker::
            // AddToBoxWithoutLineBoxes); in Firefox and Safari the box has no
            // height for it, and the text of the next item is on the line of this
            // one's marker. (GitHub #1156.)
            if (flow.baseline == null and style.list_style_position == .outside and isLineOfMarker(tree, index)) {
                const line = loneLine(tree, index);
                content_height = @max(content_height, line.above + line.below - frame_v);
            }
        }
        // Where the content ends in the flow, whatever height the box gets. What a
        // line-clamp container cuts off is in it: by CSS Overflow 4 5.3 it would not
        // "extend the scrollable overflow area", and in Chrome and Firefox
        // scrollHeight has all of the lines (docs/deviations.md).
        var content_end = if (level.contents == .items) level.content_height else if (level.cutOff(index)) |cut| cut.whole else content_height;
        // CSS 2 10.6.7: a formatting context root's auto height contains its
        // floats; but those of a line-clamp container "do not introduce any
        // clearance that would make the line-clamp container increase its height"
        // (CSS Overflow 4 5.3.1), whether it cuts anything off or not (Chrome, and
        // WPT css-overflow/line-clamp/line-clamp-with-floats-016 and -017). (What a
        // box would be of itself contains them too, for one that is held by that; and
        // so do the contents that are moved as one.)
        if (tree.has_columns and tree.columns.contains(index)) {
            content_height = try level.shareOut(ctx, index, offered, content_height);
            content_end = content_height;
        } else if (bfc and (level.specified_height == null or isHeldHigh(style) or alignsContents(style) or box.part() == .cell or isAllOfCell(tree, box)) and style.line_clamp == 0) if (own_floats.lowest()) |bottom_edge| {
            content_height = @max(content_height, bottom_edge);
        };
        const contents_height = if (box.html_role == .list_box and !crossesLines(style)) list_box.heightOf(tree, index) else content_height;
        const contained_height = contained(tree, index, contents_height);
        // 3.3: a box with layout containment has no baseline for anything outside
        // it; size containment alone leaves it one (WPT css/css-contain/
        // contain-layout-baseline-001.html, contain-size-baseline-001.html).
        const no_baseline = style.layout_containment;
        content_height = @max(level.heightWithLegend(ctx, index, offered, contents_height), level.leastHeight(tree, index, contents_height));
        // The margins that end what is in it are below it where it is as high as
        // that. One that min-height makes higher has them in the room which that
        // gives, and those of one that max-height cuts, or that has its height from
        // its width, are nowhere: Chrome and Firefox, for each ("The block-size
        // differs from the intrinsic size", Blink's BlockLayoutAlgorithm::
        // FinishLayout); Safari with min-height alone. (CSS 2 10.7 has them no part
        // in which margins adjoin: docs/deviations.md. GitHub #1155.)
        // (Those of a body that fills the page in quirks mode are taken off its height: they are below it.)
        if (!level.bottom_separated and (content_height != contained_height or level.ratio_height != null) and !(ctx.quirks == .quirks and level.fillsPage(ctx, index, offered, content_height)))
            result.bottom = .of(box.margin[bottom]);
        // Button layout (HTML 15.5.3), of which the text says that the contents are
        // in a box of their own, and nothing of where that is: in the middle of the
        // button where it leaves them room, in Chrome, Firefox and Safari, all of
        // them together. A <button> that is a flex or a grid container puts them
        // where that says. One with no line in it has no baseline (on a line:
        // inline.zig `atomicBaseline`).
        var shift: f64 = 0;
        if (box.html_role.isButton()) {
            const places_them = box.html_role == .button and (style.display.inner == .flex or style.display.inner == .grid);
            if (!places_them) shift = @max(0, (content_height - contents_height) / 2);
            box.baseline += shift;
        } else if (level.contents == .blocks or level.contents == .inline_level) {
            shift = belowTop(style, content_height - level.legend_inside - contents_height);
            box.baseline += shift;
        }
        // (Of a token its own layout has said it: math.zig.)
        if ((shift != 0 or box.more.contents_shifted) and box.style.display.inner != .math_text) try tree.setContentShift(ctx.allocator, index, shift);
        // (A legend is none of the contents.)
        if (shift != 0 and tree.isFieldset(index)) {
            const legend = tree.legendOf(index);
            if (legend != box_tree.none) tree.get(legend).y -= shift;
        }
        if (level.contents == .table and box.html_role == .formula) box.baseline = try math.baselineOfTable(ctx, index, content_height + frame_v);
        if (no_baseline) box.baseline = std.math.nan(f64);
        const ends: box_tree.ContentEnd = .{ .all = content_end + shift, .lines = (level.lines_end orelse content_end) + shift, .cut = style.line_clamp != 0 and level.cutOff(index) != null };
        try tree.setContentEnd(ctx.allocator, index, if (box.replaced == .no and isBelow(ends.all, content_height - level.legend_inside)) ends else null);
        box.height = content_height + frame_v;
        if (style_mod.isScrollContainer(style) and box.replaced == .no and !std.math.isNan(box.baseline)) box.baseline = onItself(box, box.baseline);
        if (box.height > 0 or frame_v > 0) result.collapses_through = false;
        box.flags.placed_floats = level.shares and available.floats.?.count > level.floats_before;
        // (One that is cut off is looked at by its parent's next layout too, which may show it.)
        box.flags.beside_floats = (level.shares and (level.floats_before > 0 or level.child_available.clamp != null)) or (tree.rooms.count() != 0 and tree.rooms.contains(index)) or
            (tree.suppressed.count() != 0 and tree.suppressed.contains(index)) or asksAround(tree, box) or available.trims.any() or (style.column_span and columns.spannedBy(tree, box) != box_tree.none);
        box.flags.bfc_floats = bfc and own_floats.count > 0;
        box.flags.laid_out = true;
        box.flags.needs_layout = false;
        box.flags.overflow_valid = false;
        box.flags.mode_shrink = mode == .shrink;
        box.more.asked = available.baseline;
        box.more.asked_inside = level.child_available.baseline;
        box.flags.collapses_through = result.collapses_through;
        box.cache = .{ .width = available.width, .height = optional(available.height), .quirk_height = optional(available.quirk_height), .top = result.top, .bottom = result.bottom };
        // (It has another height when its cell has one.)
        if (level.pressed) box.cache.height = pressed;
        if (tree.itemOf(index)) |item| {
            item.given = item.offered;
            item.contents = .{ .height = contents_height, .end = ends };
            // (Its container asked for its widths: a change in it may change them.)
            if (!std.math.isNan(item.least)) box.flags.shrink = true;
        }
        // Measured, it has a container in it that has placed nothing yet, or is one:
        // it is laid out again when it is no measure that is asked for. (Once it is,
        // everything in it is.)
        if (ctx.unfinished != level.unfinished) {
            if (ctx.measuring) box.cache.width = std.math.nan(f64) else ctx.unfinished = level.unfinished;
        }
        ctx.measuring = level.measuring;
        if (box.isSizeContainer()) tree.noteSized(index);
        if (ctx.fresh) |fresh| fresh.note(index);
        return result.*;
    }

    /// The contents of `index`, a multi-column container, are `contents` high in the one column
    /// that they were laid out in, its floats apart: how high its columns are, one row below the
    /// other.
    noinline fn shareOut(level: *Midway, ctx: *Context, index: Index, offered: *const Available, contents: f64) Allocator.Error!f64 {
        const tree = ctx.tree;
        // (Where its columns end is of its height: an item that is given one after it was measured
        // is laid out again, as one with a percentage of it in it is.)
        if (tree.itemOf(index)) |item| if (!item.reads_height) {
            item.reads_height = true;
            tree.heights_read +%= 1;
        };
        // (Its own height, where what is in it says how high it is at the least: that is asked here.)
        const largest = level.usedHeight(ctx, index, offered, std.math.inf(f64));
        // (One whose ratio makes its height is as high as that says, as if nothing were in it: what has no room goes on to the side, so its contents take no
        // more. The three browsers.)
        const by_ratio = if (level.specified_height == null and level.ratio_height != null) level.usedHeight(ctx, index, offered, 0) else null;
        const most = by_ratio orelse if (largest < std.math.inf(f64)) largest else level.specified_height;
        const scratch = try ctx.scratch.enter();
        defer scratch.leave();
        // (The columns of a fieldset that says 0 are as high as if it said nothing: they are in the box of its contents, and would be 1 px high, with what cannot be parted over that. Chrome 160, and Firefox 162 and Safari 27.3
        // in most of it: columns_test.zig.)
        const says_none = tree.get(index).html_role == .fieldset and level.specified_height == 0;
        const out = try columns.layOut(ctx, scratch.allocator(), index, .{
            .height = contents,
            .limit = if (says_none) null else most,
            .definite = !says_none and (level.specified_height != null or by_ratio != null),
            .asked = level.child_available.baseline,
        });
        const box = tree.get(index);
        box.baseline = if (out.baseline) |b| b + box.border()[top] + box.padding[top] else std.math.nan(f64);
        level.lines_end = null;
        return out.height;
    }

    /// How high the content box of the box is, if its contents are `contents` high.
    pub fn usedHeight(level: *const Midway, ctx: *const Context, index: Index, available: *const Available, contents: f64) f64 {
        return @max(0, level.heightWithLegend(ctx, index, available, contents) - level.legend_inside, level.leastHeight(ctx.tree, index, contents));
    }

    /// A table whose lines run another way is no lower than its columns or its rows need, `contents`: turned.zig `longEnough`.
    fn leastHeight(level: *const Midway, tree: *const Tree, index: Index, contents: f64) f64 {
        return if (level.contents == .turned and holdsTable(tree, index)) contents else 0;
    }

    /// The same with the room of a legend that its height does not know of (`legend_inside`), and without `leastHeight`.
    pub fn heightWithLegend(level: *const Midway, ctx: *const Context, index: Index, available: *const Available, contents: f64) f64 {
        // A table's height is that of its rows, whatever is said of it.
        if (level.contents == .table) return contents;
        const box = ctx.tree.get(index);
        // Its container has said it.
        if (ctx.tree.itemOf(index)) |item| if (!std.math.isNan(item.offered.height)) {
            const said = level.specified_height.?;
            // (By its own style: as a limit `stretch` is the line or the area here, which is what it is given, and no more the container that there was before these.)
            return if (item.offered.held) withinHeight(box.style, said, percentHeightBasis(ctx, box, available.*), level.extra_v, level.ofItself(ctx.tree, index, contents)) else said;
        };
        if (box.part() == .cell) return contents;
        const style = level.style;
        var height = level.specified_height orelse contained(ctx.tree, index, contents);
        // CSS Sizing 4 4.3: its automatic minimum is what its contents take.
        if (level.ratio_height) |h| height = if (style.min_height.kind == .auto and !style_mod.scrolls(style.overflow_y)) @max(height, h) else h;
        height = withinHeight(style, height, percentHeightBasis(ctx, box, available.*), level.extra_v, level.ofItself(ctx.tree, index, contents));
        // Quirks Mode 3.6 and 3.7: the root fills the viewport, the body the
        // root - each at least its normal size.
        if (ctx.quirks == .quirks) if (quirkFill(ctx, index, available.*, level)) |high| {
            height = @max(height, high - level.frame_v);
        };
        return height;
    }

    /// Whether the content box is `height` high because it is the body's, or the html element's, that
    /// fills the page (`quirkFill`), and some margin of its contents may be below it.
    noinline fn fillsPage(level: *const Midway, ctx: *const Context, index: Index, available: *const Available, height: f64) bool {
        if (level.result.collapses_through) return false;
        return if (quirkFill(ctx, index, available.*, level)) |high| height == high - level.frame_v else false;
    }

    /// What `min-content` and its like say of its least or its largest height, null for a
    /// box that has none of them: as high as it would be of itself, with `contents` so high.
    fn ofItself(level: *const Midway, tree: *const Tree, index: Index, contents: f64) ?f64 {
        const style = level.style;
        const box = tree.get(index);
        // (A replaced one's height is held by its own: replaced.zig.)
        if (!isHeldHigh(style) or box.replaced != .no) return null;
        if (level.turned_line) |line| if (style.aspect_ratio > 0) return line;
        const extra_h = style_mod.sizingExtra(style, box.padding, box.border(), true);
        // (Its contents may be laid out in a column of it, and no wider than that.)
        const width = if (box_tree.StyleStore.Shared.around(box.style).rare.columns) box.width - box.padding[left] - box.padding[right] - box.border()[left] - box.border()[right] else level.child_available.width;
        return level.ratio_height orelse ratioHeight(style, width, extra_h, level.extra_v) orelse contained(tree, index, contents - level.margin_below);
    }

    /// CSS Contain 2 3.2: size containment lays the contents out but sizes the box
    /// as if it had none - its auto height is contain-intrinsic-height (CSS Sizing
    /// 4 5.1), else 0; that of a list box is of its rows, and that of a grid of those that it has.
    pub fn contained(tree: *const Tree, index: Index, contents: f64) f64 {
        const box = tree.get(index);
        if (!box_tree.StyleStore.Shared.around(box.style).rare.holds_height or box.replaced != .no) return contents;
        const said = box.style.contain_intrinsic_height;
        if (said < 0) if (grid.sizeOfNone(tree, index, @intFromBool(!crossesLines(box.style)))) |own| return own.max;
        return if (said < 0 and box.html_role == .list_box) (if (crossesLines(box.style)) list_box.besideLines(box) else list_box.heightOfNone(tree, index)) else @max(0, said);
    }
};

/// Whether the contents of a block container of that style may begin below its top (`belowTop`). (Its table moves those of a cell: table.zig.)
pub fn alignsContents(style: *const LayoutStyle) bool {
    return style.align_content.position != .normal and !isCell(style);
}

fn isCell(style: *const LayoutStyle) bool {
    return style.display.box == .internal and style.display.internal == .table_cell;
}

/// How far below the top of a block container's content box its contents begin, "the entire
/// contents of the block, as a unit", which that is `free` higher than (CSS Align 3 5.1.1).
/// What is shared out between items elsewhere is as its "fallback alignment": there is one.
///
/// Where there is no room for them they begin at the top, but with `unsafe`: "If no
/// <overflow-position> is specified, and the block container is not a block-axis scroll
/// container, then alignment is safe". In Chrome and Firefox it is safe in a scroll
/// container too, whose first lines nobody could scroll to otherwise; in Safari it is not
/// (RenderBlockFlow::shiftForAlignContent). docs/deviations.md.
pub fn belowTop(style: *const LayoutStyle, free: f64) f64 {
    if (style.display.box != .normal or (style.display.inner != .flow and style.display.inner != .flow_root)) return 0;
    if (free < 0 and !style.align_content.unsafe) return 0;
    return switch (style.align_content.position) {
        .center, .space_around, .space_evenly => free / 2,
        .end, .flex_end, .last_baseline => free,
        else => 0,
    };
}

/// The style of box `index`, some of whose sizes are `stretch`, with lengths for them (CSS
/// Sizing 3 4.2 "Stretch-fit Sizing"): `width` for one across, and for one down what makes
/// its margin box as high as what it is in. Where that has no definite height, the size
/// "behaves as auto" as a preferred one, as 0 as the least and as `none` as the largest.
/// The caller's to destroy.
///
/// Blink has it in the length functions of its layout (BlockLengthUnresolvable and
/// ResolveBlockLengthInternal with kStretch, `line_length_utils`; the margins that count for
/// nothing in ConstraintSpace::BlockAxisStretchMarginStrut), Servo's layout beside them; Gecko
/// has `-moz-available` in nsIFrame::ComputeISizeValue. Here the box is laid out as if its style
/// said the length: everything that reads a size after this reads that one.
noinline fn stretchedStyle(ctx: *Context, index: Index, available: *const Available, width: f64, frame_v: f64, extra_v: f64, is_stretched: bool) Allocator.Error!*const LayoutStyle {
    const box = ctx.tree.get(index);
    const out = try ctx.allocator.create(LayoutStyle);
    out.* = box.style.*;
    if (is_stretched) out.width = .fixed(width);
    for ([_]*LayoutLength{ &out.width, &out.min_width, &out.max_width }) |size| if (size.kind == .stretch) {
        size.* = .fixed(width);
    };
    const height: ?LayoutLength = if (roomDown(ctx, index, available)) |room| .fixed(@max(0, room - frame_v) + extra_v) else null;
    if (out.height.kind == .stretch) out.height = height orelse .{};
    if (out.min_height.kind == .stretch) out.min_height = height orelse .{};
    if (out.max_height.kind == .stretch) out.max_height = height orelse .{ .kind = .none };
    return out;
}

/// What a percentage of the height of replaced box `box` is of where a length says how high the cell is that it is in: that length, however high the cell gets by what is beside it, so that the
/// picture makes its row as high as it is in the end. (No text says so: Chrome 160, Firefox 162 and Safari 27.3; WPT css-tables/percent-height-replaced-in-percent-cell-002.html to -004.html.) Null for any other.
fn heightOfCell(tree: *const Tree, box: *const Box) ?f64 {
    if (!box.style.height.has_percent and !box.style.min_height.has_percent and !box.style.max_height.has_percent) return null;
    var at = box.parent;
    while (at != box_tree.none and (tree.get(at).kind == .anonymous_block or tree.get(at).kind == .inline_box)) at = tree.get(at).parent;
    if (at == box_tree.none or tree.get(at).part() != .cell or box.out_of_flow.isPositioned()) return null;
    const style = tree.get(at).style;
    if (style.height.has_percent) return null;
    const frame = Frame.of(style, 0);
    const own = style_mod.contentSize(style, style.height, null, frame.extra) orelse return null;
    return style_mod.clamp(style, own, style.min_height, style.max_height, null, frame.extra);
}

/// The size of replaced box `box` as if its style were `style` (`stretchedStyle`).
noinline fn sizeAsStretched(box: *const Box, style: *const LayoutStyle, natural: ?platform.NaturalSize, basis: struct { f64, ?f64 }, extra: [2]f64, fill: f64, given: [2]?f64) [2]f64 {
    var as = box.*;
    as.style = style;
    if (given[0] == null and given[1] == null) return replaced.contentSize(&as, natural, basis[0], basis[1], extra[0], extra[1], fill);
    return replaced.sizeOfItem(&as, natural, basis[0], basis[1], extra[0], extra[1], given[0], given[1], fill);
}

/// Whether what is around box `index` says how high it is in a way that no cache knows: its
/// margins count or not by the border and the padding there (`roomDown`). So of an anonymous
/// block, which may have such a box in it.
fn asksAround(tree: *const Tree, box: *const Box) bool {
    if (!tree.stretches_down) return false;
    if (box.kind == .anonymous_block) return true;
    return box.out_of_flow == .no and box.kind != .atomic_inline and style_mod.stretchesDown(box.style);
}

/// How high the border box of box `index` is if its margin box fills what it is in; null where
/// that has no definite height.
fn roomDown(ctx: *const Context, index: Index, available: *const Available) ?f64 {
    const tree = ctx.tree;
    const box = tree.get(index);
    const above, const below = marginsDown(tree, index, style_mod.margins(box.style, available.width));
    const room = if (box.out_of_flow.isPositioned()) ctx.placing.room_down else available.height orelse quirkRoom(ctx, index) orelse return null;
    return room - above - below;
}

/// How much of the room down of box `index` its margins take, above it and below it: "For in-flow
/// block-level boxes ...: if the ancestor element percentages resolve against does not have a
/// block-start border or padding and is not an independent formatting context, treat the element's
/// block-start margin as zero ... Do the same for the block-end margin" (CSS Sizing 3 4.2). An
/// automatic one is none.
fn marginsDown(tree: *const Tree, index: Index, margins: [4]?f64) struct { f64, f64 } {
    const above = margins[top] orelse 0;
    const below = margins[bottom] orelse 0;
    const box = tree.get(index);
    if (box.out_of_flow != .no or box.kind == .atomic_inline) return .{ above, below };
    const around = tree.get(elementAround(tree, index) orelse return .{ above, below });
    if (establishesBfc(tree, around)) return .{ above, below };
    // (Its padding as its style has it, for whoever asks before it is laid out.)
    const border = around.border();
    const is_open = [2]bool{ border[top] == 0 and isNothing(around.style.padding[top]), border[bottom] == 0 and isNothing(around.style.padding[bottom]) };
    return .{ if (is_open[0]) 0 else above, if (is_open[1]) 0 else below };
}

fn isNothing(length: LayoutLength) bool {
    return length.px == 0 and length.percent == 0 and length.step_count == 0;
}

/// The box of the element that block `index` is in, past what is anonymous and what is on a line.
fn elementAround(tree: *const Tree, index: Index) ?Index {
    var at = tree.get(index).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) switch (tree.get(at).kind) {
        .anonymous_block, .inline_box => {},
        else => return at,
    };
    return null;
}

/// Quirks Mode 3.6 and 3.7 for what is stretched in the root or in the body: they fill the window, or
/// the body the html element that says how high it is, though what their own height says is `auto`; and
/// no less and no more of it than their least and largest heights say (Chrome 160, Safari 27.3; Firefox
/// 162 has no such size of a height; WPT css-sizing/stretch/stretch-quirk-001.html and -002.html).
fn quirkRoom(ctx: *const Context, index: Index) ?f64 {
    if (ctx.quirks != .quirks) return null;
    const around = elementAround(ctx.tree, index) orelse return null;
    const box = ctx.tree.get(around);
    const outside = if (box.html_role == .body and box.parent != box_tree.none) definiteHeight(ctx, box.parent) else null;
    const high = quirkFill(ctx, around, .{ .width = 0, .height = outside }, null) orelse return null;
    return heldInside(box, high - frameDown(box), null);
}

/// The baseline of scroll container `box`, whose first or last line is at `baseline`: it
/// is on the box, wherever the line is (Chrome and Firefox; CSS Align 3 9 leaves it
/// open).
fn onItself(box: *const Box, baseline: f64) f64 {
    return @min(@max(0, baseline), box.height);
}

pub fn numberOrNull(value: f64) ?f64 {
    return if (std.math.isNan(value)) null else value;
}

/// In `Cache.height`: the box is `Context.restricted`'s, and was laid out to take no room. (No height that a percentage is of is less than nothing.)
const pressed: f64 = -1;

pub fn wasPressed(box: *const Box) bool {
    return box.cache.height == pressed;
}

/// The height that a percentage of box `index`'s was of when it was laid out.
pub fn heightAround(box: *const Box) ?f64 {
    return if (box.cache.height >= 0) box.cache.height else null;
}

/// Whether a box of `style` has a ::marker, inside it or beside it (CSS Lists 3 3).
pub fn hasMarker(style: *const LayoutStyle) bool {
    return style.display.list_item and !style.list_style_none;
}

/// Whether box `index` is as high as the line of its marker where nothing else has
/// one. (Not a container of columns: its marker is in none of them, and Chrome 160, Firefox
/// 162 and Safari 27.3 all have it without a height.)
fn isLineOfMarker(tree: *const Tree, index: Index) bool {
    const style = tree.get(index).style;
    return (hasMarker(style) or tree.markerOn(index) != null) and !columns.asksFor(style);
}

/// How far a line of box `index` goes above and below its baseline that nothing is on: its strut, and the pictures of the marker beside it.
pub fn loneLine(tree: *const Tree, index: Index) box_tree.Marker {
    const style = tree.get(index).style;
    const font: text_metrics.Font = .of(style);
    const height = style_mod.lineHeight(style, font);
    const above = font.ascent() + style_mod.leadingAbove(height - (font.ascent() + font.descent()));
    const marker = tree.markerOn(index) orelse return .{ .above = above, .below = height - above };
    return .{ .above = @max(above, marker.above), .below = @max(height - above, marker.below) };
}

/// The baseline that what is in `box` is asked for, where `box` is asked for
/// `asked`. One on a line is asked for none: `baseline-source` says it (CSS
/// Inline 3 4.2.1), whose `auto` is the last line's of an inline-block and the
/// first one's of everything else - of a flex or a grid container and a table in
/// an inline-block too. Cells stand on their first lines beside one another.
fn askedInside(box: *const Box, asked: box_tree.AskedBaseline) box_tree.AskedBaseline {
    const style = box.style;
    if (style.display.box == .internal) return switch (style.display.internal) {
        .table_row_group, .table_header_group, .table_footer_group => asked,
        else => .first,
    };
    const flows = style.display.inner == .flow or style.display.inner == .flow_root;
    const own: box_tree.AskedBaseline = if (box.kind != .atomic_inline) asked else switch (style.baseline_source) {
        .auto => .last_line,
        .first => .first,
        .last => .last,
    };
    return if (flows or own != .last_line) own else .first;
}

/// Whether a percentage in its height, or in what that is held to, is of the height of what is around the box.
pub fn asksForHeight(style: *const LayoutStyle) bool {
    return style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent;
}

/// The basis a percentage `height` of `box` resolves against, and one of `min-height` and `max-height` (Chrome 160 and Safari 27.3 have these too, of which Quirks Mode 3.5 says nothing): its
/// containing block's definite height, or in quirks mode, for a box that is
/// not absolutely positioned or table-internal, Quirks Mode 3.5's walk to
/// the nearest ancestor whose height is not auto (Available.quirk_height).
fn percentHeightBasis(ctx: *const Context, box: *const Box, available: Available) ?f64 {
    if (available.height) |h| return h;
    // (Of a picture's limits alone Chrome 160 has nothing.)
    if (ctx.quirks != .quirks or !(box.style.height.has_percent or box.replaced == .no and asksForHeight(box.style))) return null;
    if (box.out_of_flow.isPositioned()) return null;
    if (box.style.display.box == .internal) return null;
    return available.quirk_height;
}

/// Whether Quirks Mode 3.5's walk goes on past auto-height `box`: a block
/// container (not replaced, flow or flow-root inside) that is not
/// absolutely positioned and not a table cell. Nor one right in a cell, of which the text says nothing: what is in it has no
/// percentage of the cell's height (Chrome 160, Firefox 162 and Safari 27.3).
fn passesQuirkHeight(tree: *const Tree, box: *const Box) bool {
    if (box.replaced != .no) return false;
    if (box.parent != box_tree.none and tree.get(box.parent).part() == .cell) return false;
    if (box.out_of_flow.isPositioned()) return false;
    if (box.style.display.box == .internal) return false;
    return box.style.display.inner == .flow or box.style.display.inner == .flow_root;
}

/// What of `height`, which a percentage in auto-height box `index` is of in quirks mode, goes on to
/// what is in the box (Quirks Mode 3.5). What the html element and its body have around their
/// contents - margins, borders, paddings - is taken off it, so that a box of 100% fills the page
/// and makes it no higher. The text says which box a percentage is of, and nothing of these. Chrome
/// 160 and Safari 27.3 have it so, and Firefox 162 for the two outermost blocks, whatever elements
/// they are (WPT quirks/percentage-height-calculation.html; GitHub #1746).
fn passedHeight(tree: *const Tree, index: Index, height: ?f64, margins: [4]?f64, frame_v: f64) ?f64 {
    const all = height orelse return null;
    const box = tree.get(index);
    const is_page = switch (box.html_role) {
        .root => true,
        .body => box.kind == .block and box.out_of_flow == .no and tree.get(box.parent).html_role == .root,
        else => false,
    };
    return if (is_page) @max(0, all - (margins[top] orelse 0) - (margins[bottom] orelse 0) - frame_v) else all;
}

/// The border-box height Quirks Mode 3.6 or 3.7 gives box `index` (its
/// margins already resolved), or null where neither applies. Horizontal
/// writing modes only: a vertical one would fill the width (TODO: phase 3
/// lays out vertical writing modes). `laid_out`: the box, once its contents have
/// their places.
fn quirkFill(ctx: *const Context, index: Index, available: Available, laid_out: ?*const Midway) ?f64 {
    if (ctx.quirks != .quirks) return null;
    const tree = ctx.tree;
    const box = tree.get(index);
    const style = box.style;
    if (style.height.kind != .auto or style.writing_mode != .horizontal_tb) return null;
    switch (box.html_role) {
        // 3.6 The html element fills the viewport quirk: 1. margins, its
        // top and bottom; 2. size, the initial containing block's height
        // less them; 3. the bigger of size and the normal height (the
        // caller's max).
        .root => return rootFill(ctx, box),
        // 3.7 The body element fills the html element quirk: the document's
        // body (the root's body child) when it is not positioned out of
        // flow, not floated and not inline-level (a multi-column spanner
        // cannot be one here: no multicol yet).
        .body => {
            if (box.parent == box_tree.none or tree.get(box.parent).html_role != .root) return null;
            if (box.out_of_flow != .no or box.kind != .block) return null;
            // 1. margins; 2. size, the parent's content box height less
            // them - the root's, which is its own quirk's fill, else its
            // definite height; 3. the caller's max.
            const parent = tree.get(box.parent);
            const parent_content = available.height orelse (rootFill(ctx, parent) orelse return null) - frameDown(parent);
            // DEPARTURE from step 1, whose margins are "the used values of the margin-top and
            // margin-bottom properties of body": those of its contents that came through it are
            // taken off too (Chrome 160, Safari 27.3; Firefox 162 does not have the quirk). With
            // them the page would be higher than its window, and could be scrolled where nothing
            // is (docs/deviations.md; GitHub #1732).
            const level = laid_out orelse return parent_content - box.margin[top] - box.margin[bottom];
            // (None goes through it once it is as high as this.)
            const below = if (level.result.collapses_through) box.margin[bottom] else level.result.bottom.sum();
            return parent_content - level.result.top.sum() - below;
        },
        else => return null,
    }
}

/// How much of `box`'s height its paddings and borders are.
fn frameDown(box: *const Box) f64 {
    const border = box.border();
    return border[top] + border[bottom] + box.padding[top] + box.padding[bottom];
}

/// `height`, that of `box`'s content box, no less and no more than its style says; a percentage in that
/// is of `basis`.
fn heldInside(box: *const Box, height: f64, basis: ?f64) f64 {
    const style = box.style;
    return style_mod.clamp(style, @max(0, height), style.min_height, style.max_height, basis, style_mod.sizingExtra(style, box.padding, box.border(), false));
}

/// Quirks Mode 3.6's size for the root `box`, when it applies, no less and no more than its own style
/// says: what is in it has the room of its content box (3.7 step 2; Chrome 160).
fn rootFill(ctx: *const Context, box: *const Box) ?f64 {
    if (ctx.quirks != .quirks or box.html_role != .root) return null;
    // Nor one that is absolutely positioned (Chrome 160).
    if (box.style.height.kind != .auto or box.style.writing_mode != .horizontal_tb or box.out_of_flow.isPositioned()) return null;
    const frame = frameDown(box);
    return frame + heldInside(box, ctx.tree.page.size(ctx.viewport).height - box.margin[top] - box.margin[bottom] - frame, ctx.tree.page.size(ctx.viewport).height);
}

/// What the end of the blocks in a box gives it: how high its content is, and
/// the margins that are its own too.
fn endFlow(flow: FlowResult, bottom_separated: bool, may_collapse_through: bool, result: *Result) f64 {
    var height = flow.end;
    const through = flow.collapses_through and may_collapse_through;
    if (!bottom_separated or through) {
        result.bottom = result.bottom.join(flow.trailing);
    } else {
        height += flow.trailing.sum();
    }
    if (through) {
        result.collapses_through = true;
        result.bottom = result.bottom.join(result.top);
    }
    return @max(0, height);
}

pub const FlowResult = struct {
    /// Where the last in-flow child's bottom border edge is (or 0), from the
    /// content box's top.
    end: f64,
    /// The margins below that edge, not yet resolved.
    trailing: Strut,
    /// No child separated the box's top from its bottom.
    collapses_through: bool,
    /// The one child's that gives the box its own (Available.baseline).
    baseline: ?f64,
};

/// How far the blocks of a box, one below the other, have come (CSS 2 9.4.1).
pub const Stack = struct {
    /// Where the last one with content ends, from the content box's top.
    cursor: f64 = 0,
    /// The margins below that, and those of the ones after it that collapse
    /// through.
    pending: Strut = .{},
    /// Nothing is above but margins, which are the box's own.
    at_top: bool,
    collapses_through: bool = true,
    baseline: ?f64 = null,
    /// `margin-trim: block-start` of the first ones is not done.
    trimming_start: bool = false,
    /// The last one placed collapses through.
    last_collapsed: bool = false,
    /// It stands across the columns that it is in (columns.zig).
    across: bool = false,
    /// `pending` has the margins of one that has clearance and collapses through:
    /// they join those of what comes next, "but that resulting margin does not
    /// collapse with the bottom margin of the parent block" (8.3.1), which is so
    /// much higher.
    held: bool = false,

    /// What comes next in `box` is cut off by the line-clamp container of `clamp`.
    pub fn cutOff(self: *const Stack, allocator: Allocator, clamp: *Clamp, box: Index) Allocator.Error!void {
        if (clamp.endOf(box) != null) return;
        try clamp.ends.append(allocator, .{ .box = box, .end = self.cursor, .trailing = if (self.at_top) .{} else self.pending, .baseline = self.baseline });
    }

    /// Where what comes next begins, if it has no margin.
    pub fn next(self: Stack) f64 {
        return self.cursor + self.pending.sum();
    }

    /// What comes next has no margin that is one with those above it.
    fn endMargins(self: *Stack) void {
        self.cursor = self.next();
        self.pending = .{};
    }

    /// `margin-trim: block-end` (CSS Box 4 3.3.1): the margins below the last one with content are discarded, and in a box that has none all but its `own` at the
    /// top, which they are one with.
    pub fn trimEnd(self: *Stack, parent_top: *Strut, own: Strut) void {
        self.pending = .{};
        self.held = false;
        if (self.collapses_through) parent_top.* = own;
    }

    pub fn finish(self: Stack) FlowResult {
        // A box collapsed through at the top keeps its strut with the
        // parent's top: nothing trails.
        return .{ .end = if (self.held) self.next() else self.cursor, .trailing = if (self.at_top or self.held) .{} else self.pending, .collapses_through = self.collapses_through, .baseline = self.baseline };
    }

    /// `child`, which has its place, gives the box its baseline: the first that
    /// has one, or the last.
    fn takeBaseline(self: *Stack, tree: *const Tree, child: Index, asked: box_tree.AskedBaseline) void {
        if (asked != .last_line) {
            // (Of itself, which `baselineGiven` says too: nothing else is asked of most blocks.)
            const box = tree.get(child);
            if (std.math.isNan(box.baseline) or (asked == .first and self.baseline != null)) return;
            self.baseline = box.y + box.baseline;
            return;
        }
        if (baselineGiven(tree, child, asked)) |b| self.baseline = tree.get(child).y + b;
    }
};

/// The baseline that `child`, which is in the flow of a box that is asked for `asked`,
/// has for that box, from its own top. For an inline-block, whose baseline is its last
/// line's, a table has none; and what scrolls has its bottom margin edge: "for legacy
/// reasons if its baseline-source is auto ... a block container that is a block-axis
/// scroll container always has a last baseline set, whose baselines all correspond to its
/// block-end margin edge" (CSS Align 3 9.1), contained or not. The text says so of any
/// box that asks for the last one, but the last baselines of flex items go by the line in
/// the scroller, in Chrome and in Firefox.
pub fn baselineGiven(tree: *const Tree, child: Index, asked: box_tree.AskedBaseline) ?f64 {
    const box = tree.get(child);
    if (asked == .last_line) {
        if (isOfTable(box.style)) return null;
        // (One whose lines go down here has none that lines across could stand on.)
        if (endsOnEdge(tree, child) and !crossesLines(box.style)) return box.height + box.margin[bottom];
    }
    return box.baselineOrNull();
}

/// Whether box `index` stands on its bottom margin edge where a line, or the last line of
/// an inline-block, asks for its baseline: a block container that scrolls, unless its
/// `baseline-source` says otherwise, and a control that shows several lines of its own.
/// A button and a field have their text's whatever their overflow is, as in the three
/// browsers, and so has a flex or a grid container.
pub fn endsOnEdge(tree: *const Tree, index: Index) bool {
    const b = tree.get(index);
    // (A text area: on its first line where it says so, WPT css-inline/baseline-source/baseline-source-first-textarea-001.)
    if (b.replaced != .no) return b.replaced == .textarea and b.style.baseline_source != .first;
    if (b.html_role.isButton() or b.style.baseline_source != .auto or !style_mod.isScrollContainer(b.style)) return false;
    return b.style.display.inner == .flow or b.style.display.inner == .flow_root;
}

/// Lay out the block-level children of `index` (CSS 2 9.4.1): stacked
/// from the content box's top, their adjoining margins collapsed. When the
/// box's top is not separated from its first child's, the first child's
/// top strut joins `parent_top` and the child sits at the content box's
/// top. (`available` learns where that is: `follow`.)
fn layoutBlockChildren(ctx: *Context, index: Index, available: *Available, top_separated: bool, parent_top: *Strut) Allocator.Error!FlowResult {
    // (The declaration alone, as in `layoutBlockLevel`: 264 bytes that `begin` says right away.)
    @setRuntimeSafety(fills_undefined);
    var children: Children = undefined;
    return layoutChildrenWith(&children, ctx, index, available, top_separated, parent_top);
}

// inline: a Debug build has a frame for each call, and this one stands on the stack once for every box around (depth_test.zig).
inline fn layoutChildrenWith(children: *Children, ctx: *Context, index: Index, available: *Available, top_separated: bool, parent_top: *Strut) Allocator.Error!FlowResult {
    children.begin(ctx, index, available, top_separated, parent_top.*);
    defer children.trailing_through.deinit(ctx.allocator);
    while (true) switch (try children.next(ctx, index, available, parent_top)) {
        .block => while (true) {
            const result = try layoutBlockLevel(ctx, children.child, children.offer.available, .normal);
            if (try reachesLower(ctx, children.child, available, &children.offer)) continue;
            try children.place(ctx, index, &result, available, parent_top);
            break;
        },
        .float => try placeFloat(ctx, children.child, available, children.stack.next(), children.stack.at_top),
        .none => return children.finish(ctx, index, parent_top),
    };
}

/// `layoutBlockChildren` between two children, or while one is laid out (`Midway`
/// says why).
const Children = struct {
    stack: Stack,
    /// The box's own margins at its top, without any of its children's.
    own_top: Strut,
    /// The self-collapsing children after the last child with content: where
    /// margin-trim block-end puts them when it discards their margins.
    trailing_through: std.ArrayList(Index),
    unchanged: ?Unchanged,
    it: box_tree.ChildIterator,
    /// What is asked of the first line and the last one in the box, the first until a child was met that is in the flow: "the first formatted line of its first in-flow block-level
    /// child" is the box's (CSS Pseudo-Elements 4 2.1.1), and no other where that has none (so it is in the three browsers).
    trims: box_tree.Trims,
    /// The last child in the flow, where that matters for them.
    last: Index,
    /// The next child, and what it is laid out in.
    child: Index,
    offer: Offer,

    noinline fn begin(self: *Children, ctx: *Context, index: Index, available: *const Available, top_separated: bool, own_top: Strut) void {
        self.* = .{
            .stack = .{ .at_top = !top_separated, .trimming_start = ctx.tree.get(index).style.margin_trim_block_start },
            .own_top = own_top,
            .trailing_through = .empty,
            .unchanged = if (available.clamp == null and ctx.restricted != index) Unchanged.of(ctx, ctx.tree.get(index), available) else null,
            .it = ctx.tree.children(index),
            .trims = available.trims,
            .last = if (available.trims.end) lastInFlow(ctx.tree, index) else box_tree.none,
            .child = box_tree.none,
            .offer = undefined,
        };
    }

    /// The next child that is laid out, a block's with what in; those before it
    /// that are not have their places. None after the last.
    noinline fn next(self: *Children, ctx: *Context, index: Index, available: *Available, parent_top: *Strut) Allocator.Error!enum { none, block, float } {
        const tree = ctx.tree;
        while (true) {
            const no_floats = if (available.floats) |floats| floats.count == 0 else true;
            if (self.unchanged) |offered| if (no_floats and !self.stack.at_top and !self.stack.trimming_start and !self.stack.across) {
                const at = passUnchanged(tree, self.it.at, offered, &self.stack);
                if (at != self.it.at) dropping.all(&self.trailing_through);
                self.it.at = at;
            };
            self.child = self.it.next() orelse return .none;
            const c = tree.get(self.child);
            tree.showAll(self.child);
            if (c.out_of_flow.isFloat()) {
                if (available.clamp) |clamp| if (clamp.cuts) try tree.suppressed.put(ctx.allocator, self.child, 0);
                return .float;
            }
            if (c.out_of_flow != .no) {
                if (c.out_of_flow != .legend) try meetPositioned(ctx, self.child, index, available, self.stack.next());
                continue;
            }
            const trims: box_tree.Trims = .{ .start = self.trims.start, .end = self.trims.end and self.child == self.last };
            self.trims.start = false;
            if (c.style.column_span or self.stack.across) if (try standsAcross(ctx, self.child, available, &self.stack, &self.offer)) {
                self.offer.available.trims = trims;
                return .block;
            };
            if (no_floats and self.unchanged != null and self.unchanged.?.holds(c)) {
                self.offer.shift = 0;
                self.offer.clears = null;
                const result = c.result();
                try self.place(ctx, index, &result, available, parent_top);
                continue;
            }
            try offerOf(ctx, self.child, available, parent_top, &self.stack, &self.offer);
            self.offer.available.trims = trims;
            if (available.clamp) |clamp| if (clamp.left == 0) {
                try self.cutOff(ctx, index, clamp);
                // One that is cut off is laid out as if nothing were.
                self.offer.available.clamp = null;
            };
            return .block;
        }
    }

    /// The child, a block in the flow, comes after the last line that a line-clamp container shows, and so do the floats that are between the two:
    /// "Any out-of-flow boxes in between are considered to be after the clamp point" (CSS Overflow 4 5.3.1).
    noinline fn cutOff(self: *Children, ctx: *Context, index: Index, clamp: *Clamp) Allocator.Error!void {
        const tree = ctx.tree;
        try self.stack.cutOff(ctx.allocator, clamp, index);
        if (!clamp.cuts) {
            clamp.cuts = true;
            var between = tree.get(index).first_child;
            var at = between;
            while (at != self.child) : (at = tree.get(at).next_sibling) {
                if (tree.get(at).out_of_flow == .no) between = tree.get(at).next_sibling;
            }
            while (between != self.child) : (between = tree.get(between).next_sibling) {
                if (tree.get(between).out_of_flow.isFloat()) try tree.suppressed.put(ctx.allocator, between, 0);
            }
        }
        try tree.suppressed.put(ctx.allocator, self.child, 0);
    }

    /// The child was laid out in what it was offered, and answered `result`.
    noinline fn place(self: *Children, ctx: *Context, index: Index, result: *const Result, available: *Available, parent_top: *Strut) Allocator.Error!void {
        try childPlaced(ctx, self.child, result, &self.offer, available, parent_top, &self.stack);
        // Whether it is cut off is asked again whenever its parent is laid out.
        if (available.clamp != null) ctx.tree.get(self.child).flags.beside_floats = true;
        if (!self.stack.last_collapsed) {
            if (self.trailing_through.items.len != 0) dropping.all(&self.trailing_through);
        } else if (ctx.tree.get(index).style.margin_trim_block_end) try self.trailing_through.append(ctx.allocator, self.child);
    }

    noinline fn finish(self: *Children, ctx: *Context, index: Index, parent_top: *Strut) FlowResult {
        if (self.stack.across) self.stack.endMargins();
        // margin-trim block-end: the last block-level child's block-end margin
        // and those collapsed with it - what trails, the self-collapsing
        // children's margins too - are discarded (3.3.1): those children sit at
        // the last content edge.
        if (ctx.tree.get(index).style.margin_trim_block_end) {
            self.stack.trimEnd(parent_top, self.own_top);
            if (!self.stack.at_top) for (self.trailing_through.items) |t| {
                ctx.tree.get(t).y = self.stack.cursor;
            };
        }
        return self.stack.finish();
    }
};

/// The last child of `index` that is in its flow; `none` without one.
fn lastInFlow(tree: *const Tree, index: Index) Index {
    var last = box_tree.none;
    var it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).out_of_flow == .no) {
        last = child;
    };
    return last;
}

/// Whether `child` stands across the columns that it is in: columns end above such a box
/// and others begin below it, so no margin of what is in them is one with its own (CSS
/// Multicol 1 6.1), and it is as wide as their container, beside no float of theirs: `offer` is what it has.
noinline fn standsAcross(ctx: *Context, child: Index, available: *const Available, stack: *Stack, offer: *Offer) Allocator.Error!bool {
    const tree = ctx.tree;
    const c = tree.get(child);
    const around = columns.spannedBy(tree, c);
    const across = around != box_tree.none;
    if (tree.across.getPtr(child)) |was| was.* = around;
    if (across != stack.across) stack.endMargins();
    stack.across = across;
    if (!across) return false;
    if (available.floats) |floats| if (floats.count > 0) {
        try floats.moveTop(tree, ctx.allocator, available.bfc_y + stack.cursor);
        floats.settle();
        if (floats.lowest()) |lowest| stack.cursor = @max(stack.cursor, lowest - available.bfc_y);
    };
    stack.at_top = false;
    stack.collapses_through = false;
    const container = tree.get(around);
    const border = container.border();
    ctx.beside.box = box_tree.none;
    offer.* = .{
        .available = .{
            .width = container.width - border[left] - border[right] - container.padding[left] - container.padding[right],
            // (One that is a container since now is laid out later, and has this one laid out again: `columns.begin`.)
            .height = if (tree.columns.getPtr(around)) |kept| kept.height else null,
            .quirk_height = available.quirk_height,
            .baseline = available.baseline,
        },
        .shift = 0,
        .clears = null,
        .reach = std.math.nan(f64),
    };
    return true;
}

/// `offerOf`, the layout and the place of a block that is no child of the box
/// that lays it out: one in an inline box (inline.zig), below what `stack` has.
pub fn placeChild(ctx: *Context, child: Index, available: *Available, parent_top: *Strut, stack: *Stack) Allocator.Error!void {
    var offer: Offer = undefined;
    const is_across = (ctx.tree.get(child).style.column_span or stack.across) and try standsAcross(ctx, child, available, stack, &offer);
    if (!is_across) try offerOf(ctx, child, available, parent_top, stack, &offer);
    while (true) {
        const result = try layoutBlockLevel(ctx, child, offer.available, .normal);
        if (try reachesLower(ctx, child, available, &offer)) continue;
        return childPlaced(ctx, child, &result, &offer, available, parent_top, stack);
    }
}

/// Whether `child`, laid out in `offer`, reaches down to a float that leaves it less room than those at its top: it is offered then what there is beside all that it
/// reaches down to, or below them. The room goes from the widest to the narrowest at one place and then further down, and never back, as in Blink
/// (BlockLayoutAlgorithm::LayoutNewFormattingContext, over the layout opportunities) and in Gecko (nsBlockFrame::ReflowBlockFrame): so it ends, also where the box is
/// lower in less room. (WebKit looks at the wider room again for such a one: floats_test.zig.)
fn reachesLower(ctx: *Context, child: Index, available: *const Available, offer: *Offer) callconv(hot) Allocator.Error!bool {
    return !std.math.isNan(offer.reach) and try offeredLess(ctx, child, available, offer);
}

noinline fn offeredLess(ctx: *Context, child: Index, available: *const Available, offer: *Offer) Allocator.Error!bool {
    const floats = available.floats.?;
    const high = ctx.tree.get(child).height;
    if (!isNarrower(floats, available, offer, high)) return false;
    // The next layout of what it is in need not find that out again, as long as nothing in it is another.
    var room: box_tree.RoomBeside = ctx.tree.rooms.get(child) orelse .{};
    if (!(room.width <= room.first_width)) {
        room.first_width = room.width;
        room.first_height = high;
    }
    try ctx.tree.setTooHigh(ctx.allocator, child, offeredBeside(ctx, child, offer, room.width), high);
    try besideFloats(ctx, child, available, floats, offer, high, room);
    return true;
}

/// Whether there is less room for what is offered `offer` where it is `high` high than it has there.
fn isNarrower(floats: *const FloatContext, available: *const Available, offer: *const Offer, high: f64) bool {
    const y = offer.available.bfc_y;
    const from = available.bfc_x;
    const to = from + available.width;
    const has_l, const has_r = floats.band(y, y + offer.reach, from, to);
    const l, const r = floats.band(y, y + high, from, to);
    return l > has_l + rounding(has_l) or r < has_r - rounding(has_r);
}

/// What `child` is laid out in where it stands between floats, `width` wide: how high it comes out there is of all of it (GitHub #2213).
fn offeredBeside(ctx: *const Context, child: Index, offer: *const Offer, width: f64) box_tree.TooHigh.Room {
    return .{ .width = width, .height = offer.available.height, .quirk_height = offer.available.quirk_height, .pressed = isPressed(ctx, ctx.tree.get(child)) };
}

/// How high `child` will be in what it is offered, as far as that is known before it is laid out in it: as high as its style says, or 0; and as high as it was in the same
/// room before, where it was too high for that and nothing in it is another now (`room` keeps that then).
///
/// A box in others that stand between floats too is taken for as high as can be. Each of them may be laid out twice, and what is in twenty of them a million times: a page of
/// such boxes takes Chrome 160 6 seconds and Firefox 162 5 (Safari 27.3 a millisecond). It has less room than it could have where it ends above a wider float, docs/deviations.md.
noinline fn heightBefore(ctx: *const Context, child: Index, available: *const Available, offer: *const Offer, room: *box_tree.RoomBeside) f64 {
    const tree = ctx.tree;
    var between: usize = 0;
    var at = tree.get(child).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) between += @intFromBool(tree.rooms.contains(at));
    if (between >= most_between) return as_high_as_can_be;
    if (tree.tooHighFor(child, offeredBeside(ctx, child, offer, room.width))) |high| return high;
    const c = tree.get(child);
    if (tree.rooms.get(child)) |kept| if (kept.first_width == room.width and isAsBefore(ctx, child, offer.available, .normal)) {
        room.first_width = kept.first_width;
        room.first_height = kept.first_height;
        return kept.first_height;
    };
    if (c.replaced != .no) return 0;
    const style = c.style;
    const pad = style_mod.paddings(style, available.width);
    const border = c.border();
    const extra = style_mod.sizingExtra(style, pad, border, false);
    const own = style_mod.contentSize(style, style.height, available.height, extra) orelse 0;
    return pad[top] + pad[bottom] + border[top] + border[bottom] + style_mod.clamp(style, own, style.min_height, style.max_height, available.height, extra);
}

/// How many boxes in one another may each be laid out in more than one room between floats (`heightBefore`).
const most_between = 4;

/// Farther down than any float.
const as_high_as_can_be = 1e30;

/// `child`, laid out in `offer`, has its place, and what comes next is told.
noinline fn childPlaced(ctx: *Context, child: Index, result: *const Result, offer: *const Offer, available: *Available, parent_top: *Strut, stack: *Stack) Allocator.Error!void {
    const was_at_top = stack.at_top;
    settle(ctx.tree, child, result, offer, available, parent_top, stack);
    try follow(ctx, child, available, parent_top.*, was_at_top, stack.at_top);
}

/// Block-level `child` has its place: where the top of the box that it is in is,
/// if the child's margins were a part of that, and the floats that waited for it.
inline fn follow(ctx: *Context, child: Index, available: *Available, parent_top: Strut, was_at_top: bool, at_top: bool) Allocator.Error!void {
    if (was_at_top) available.bfc_y = available.top.with(parent_top).at();
    const floats = available.floats orelse return;
    if (floats.waiting.items.len == 0) return;
    // (At the top `child` is where the box is, but for clearance above it.)
    try floats.moveTop(ctx.tree, ctx.allocator, available.bfc_y + ctx.tree.get(child).y);
    if (!at_top) floats.settle();
}

/// What a block-level child is laid out in.
const Offer = struct {
    available: Available,
    /// How far to the right of the content box's left side that is.
    shift: f64,
    /// The bottom of the floats that it clears, in the float context's
    /// coordinates: of those before it, not of one that is in it.
    clears: ?f64,
    /// How far below its top the floats are looked at that it stands between (`besideFloats`); NaN for a box that is laid out as if there were none.
    reach: f64,
};

/// What block-level `child` is laid out in below what `before` has, in a box
/// whose own top margins are `parent_top` so far. Its top is where its margins
/// put it; what may still move it is a larger one of the first block in it, which
/// asks for itself (GitHub #1134).
noinline fn offerOf(ctx: *Context, child: Index, offering: *const Available, parent_top: *const Strut, before: *const Stack, offer: *Offer) Allocator.Error!void {
    const tree = ctx.tree;
    const c = tree.get(child);
    const available = offering.*;
    // (`margin-trim` discards it: `settle`.)
    const own: Strut = if (before.trimming_start) .{} else .of(style_mod.resolveOr(c.style, c.style.margin[top], available.width, 0));
    const offered = &offer.available;
    offered.* = available;
    offered.top = if (before.at_top) available.top.with(parent_top.join(own)) else .{ .from = available.bfc_y + before.cursor, .margins = before.pending.join(own) };
    offered.bfc_y = offered.top.at();
    offer.shift = 0;
    offer.clears = null;
    offer.reach = std.math.nan(f64);
    ctx.beside.box = box_tree.none;
    if (available.floats) |floats| if (floats.count > 0) {
        // (On paper the one that a sheet begins with is below them all: sheets.zig `findBegins`.)
        const clear = if (tree.sheets != null and tree.sheets.?.begins.contains(child)) .both else c.style.clear;
        if (clear != .none) {
            offer.clears = try clearanceOf(ctx, child, clear, floats, offered.top, available);
            // CSS 2 9.5.2: below the floats that it clears, where `settle` puts
            // it, so that what is in it is beside none of them (GitHub #1128).
            if (offer.clears) |bottom_edge| {
                offered.top = .{ .from = bottom_edge, .fixed = true };
                offered.bfc_y = bottom_edge;
            }
        }
        if (offer.clears == null) try floats.moveTop(tree, ctx.allocator, offered.bfc_y);
    };
    if (available.floats) |floats| if (floats.count > 0 and (c.replaced != .no or establishesBfc(tree, c))) try besideFloats(ctx, child, offering, floats, offer, 0, .{});
}

/// CSS 2 9.5: "The border box of a table, a block-level replaced element, or an
/// element in the normal flow that establishes a new block formatting context ... must
/// not overlap the margin box of any floats in the same block formatting context as the
/// element itself. If necessary, implementations should clear the said element by placing
/// it below any preceding floats, but may place it adjacent to such floats if there is
/// sufficient space." `child` stands between them where there is room for it, its margins
/// under them, and else below as many of them as it takes. What is as wide as its room
/// may be narrower there; percentages stay those of the box that it is in. (Chrome and
/// Firefox; Blink's BlockLayoutAlgorithm::LayoutNewFormattingContext.) `high`: how high it
/// came out in what it was offered before (`offeredLess`), and what is known of that; 0 at first:
/// nobody knows it then.
noinline fn besideFloats(ctx: *Context, child: Index, available: *const Available, floats: *FloatContext, offer: *Offer, high: f64, known_of_it: box_tree.RoomBeside) Allocator.Error!void {
    const tree = ctx.tree;
    const c = tree.get(child);
    const margins = style_mod.margins(c.style, available.width);
    const at_left = margins[left] orelse 0;
    const at_right = margins[right] orelse 0;
    const from = available.bfc_x;
    const to = from + available.width;
    const rtl = containerDirection(tree, c) == .rtl;
    const offered = &offer.available;
    var least: ?f64 = null;
    var below = false;
    var room = known_of_it;
    // How far down it reaches, as far as that is known; and whether what is known before it is laid out was asked for.
    offer.reach = @max(1, high);
    var is_asked = high != 0;
    offer.shift = 0;
    while (true) {
        const y = offered.bfc_y;
        const l, const r = floats.band(y, y + offer.reach, from, to);
        // The sides of its border box. A negative margin has it go over a side of the box that it is in only where no float is
        // beside it, on either side. (Chrome and Firefox; BlockLayoutAlgorithm::LayoutNewFormattingContext, nsBlockFrame::
        // ReplacedElementISizeToClear's caller. The text leaves open where it stands beside one.)
        var own_l = @max(l, from + @max(0, at_left));
        const own_r = @min(r, to - @max(0, at_right));
        const is_alone = l <= from and r >= to;
        const initials_end = floats.initialsEnd();
        const clears_initial = if (initials_end) |end| end > y + rounding(y) else false;
        const fits = !clears_initial and (is_alone or fits: {
            const needed = least orelse try leastWidth(ctx, child, available);
            least = needed;
            // (The margin at the line's end is out of the room if it has to be: the box is at the line's start then.)
            if (rtl) own_l = @min(own_l, own_r - needed);
            break :fits needed <= (if (rtl) own_r - l else r - own_l) + rounding(needed);
        });
        if (fits) {
            room.width = if (is_alone) std.math.nan(f64) else @max(0, own_r - own_l) + at_left + at_right;
            offer.shift = if (is_alone) 0 else own_l - from - at_left;
            // Some float further down leaves it less, if it reaches down to that.
            if (is_asked or !isNarrower(floats, available, offer, as_high_as_can_be)) break;
            is_asked = true;
            const known = heightBefore(ctx, child, available, offer, &room);
            if (known <= offer.reach or !isNarrower(floats, available, offer, known)) break;
            offer.reach = known;
            // (It may have been too high for the next one too.)
            if (tree.too_high.count() != 0) is_asked = false;
            continue;
        }
        below = true;
        // (There it has another room, and may be of another height.)
        room.width = std.math.nan(f64);
        offer.reach = 1;
        is_asked = false;
        if (floats.waiting.items.len != 0) {
            // Below them its margins join none above it, and the floats that waited for
            // those are at the top of the box that they are in (`clearanceOf`).
            try floats.moveTop(tree, ctx.allocator, available.bfc_y);
            floats.settle();
            offered.bfc_y = available.bfc_y;
            continue;
        }
        offered.bfc_y = if (clears_initial) initials_end.? else goingDown(y, floats.widerBelow(y) orelse break) orelse break;
    }
    ctx.beside = .{ .box = if (std.math.isNan(room.width) and std.math.isNan(room.first_width)) box_tree.none else child, .room = room };
    if (!below) return;
    offer.clears = offered.bfc_y;
    offered.top = .{ .from = offered.bfc_y, .fixed = true };
}

/// How wide the border box of `child` is at the least in a room between floats: a width of
/// its own has to fit, one that is automatic does wherever there is room for its frame and
/// its least width, a table's where its contents fit.
fn leastWidth(ctx: *Context, child: Index, available: *const Available) Allocator.Error!f64 {
    const box = ctx.tree.get(child);
    const style = box.style;
    const border = box.border();
    const pad = style_mod.paddings(style, available.width);
    const frame = pad[left] + pad[right] + border[left] + border[right] + if (ctx.tree.has_turned) turned.percentSides(ctx.tree, child, available.width)[0] else 0;
    const extra_h = style_mod.sizingExtra(style, pad, border, true);
    const extra_v = style_mod.sizingExtra(style, pad, border, false);
    if (box.replaced != .no) {
        // (As wide as there is room for it, wherever that is.)
        const across = asksAcross(ctx.tree, box);
        if (style.width.kind == .stretch or (style.width.kind == .auto and across.position == .stretch)) return frame;
        const own = if (fitted.isFitted(box)) try fitted.naturalOf(ctx, child, available.width - frame) else try ctx.tree.naturalOf(ctx.reader, child);
        // (One with a ratio and no size fits wherever there is room for its frame, as a block
        // whose width is automatic, and is as wide as that room. So it is in Chrome 160; in
        // Firefox 162 it is below the floats, as wide as what it is in.)
        return frame + replaced.contentSize(box, own, available.width, available.height, extra_h, extra_v, 0)[0];
    }
    const height: ?f64 = if (style_mod.contentSize(style, style.height, available.height, extra_v)) |h| style_mod.clamp(style, h, style.min_height, style.max_height, available.height, extra_v) else null;
    const own = style_mod.contentSize(style, style.width, available.width, extra_h);
    // (One that is to `stretch` is as wide as there is room for it, whatever is in it, its alignment and its ratio say: CSS Sizing 3 4.2, "use the space available to line boxes (i.e. excluding floats) in place
    // of the containing block". So its layout has it, and Chrome 159. Safari 27.3 puts one whose lines go down below the float; Firefox 162 does not know the value.)
    const stretches = style.width.kind == .stretch;
    const asks = isHeldByContents(style) or (own == null and (isNamed(style.width) or isTable(style) or holdsTable(ctx.tree, child) or (!stretches and (crossesLines(style) or (isOfContents(asksAcross(ctx.tree, box)) and (style.aspect_ratio <= 0 or height == null))))));
    const sizes: ?Intrinsic = if (asks) try widthsAs(ctx, .{ .box = child, .height = height, .quirk_height = height }) else null;
    const width = own orelse if (sizes) |of| (if (style.width.kind == .max_content) of.max else if (style.width.says_room) ofContents(of, style_mod.roomToFit(style, style.width, available.width, extra_h, 0, 0), .fit_content) else of.min) else if (style.aspect_ratio > 0 and height != null and !stretches) ratioWidth(style, height.?, extra_h, extra_v) else narrowest: {
        // One whose width is automatic is so wide at the least that it and its margins come to nothing (CSS 2 10.3.3): with negative ones it does not fit where that is more than there is
        // (WPT css/CSS2/floats/floats-wrap-bfc-with-margin-001.html; Chrome, Firefox and Safari).
        const sides = style_mod.margins(style, available.width);
        break :narrowest @max(0, -(sides[left] orelse 0) - (sides[right] orelse 0) - frame);
    };
    return frame + within(style, width, available.width, extra_h, sizes, width);
}

/// The bottom of the floats that `child`, a block with `clear`, is put below, or
/// null: where it is anyway by its margins, `top_edge` and those in it, it needs
/// no clearance (CSS 2 9.5.2: "its hypothetical position"). The floats that wait
/// at that top are there then, and where the box that they are in has its top
/// without those margins, if there is clearance: they join none above it.
fn clearanceOf(ctx: *Context, child: Index, clear: LayoutStyle.Clear, floats: *FloatContext, top_edge: Top, available: Available) Allocator.Error!?f64 {
    const tree = ctx.tree;
    const hypothetical = top_edge.with(marginsInside(tree, child, available.width)).at();
    try floats.moveTop(tree, ctx.allocator, hypothetical);
    const bottom_edge = floats.clearance(clear) orelse return null;
    if (bottom_edge <= hypothetical + rounding(hypothetical)) return null;
    try floats.moveTop(tree, ctx.allocator, available.bfc_y);
    floats.settle();
    return floats.clearance(clear);
}

/// The margins in block `index` that are one with its own top margin (CSS 2
/// 8.3.1), for whoever asks before it is laid out: as its styles say them,
/// percentages of `width`.
fn marginsInside(tree: *const Tree, index: Index, width: f64) Strut {
    var margins: Strut = .{};
    var at = index;
    // counted walk: a box this deep has its margins without what is in it.
    within: for (0..64) |_| {
        const box = tree.get(at);
        const padding = style_mod.paddings(box.style, width);
        if (box.border()[top] > 0 or padding[top] > 0 or box.replaced != .no or establishesBfc(tree, box)) return margins;
        if (hasOnlyInlineChildren(tree, at)) return margins;
        var it = tree.children(at);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.out_of_flow != .no) continue;
            if (c.style.clear != .none) return margins;
            margins = margins.join(Strut.of(style_mod.resolveOr(c.style, c.style.margin[top], width, 0)));
            // One with nothing in it has its bottom margin there too.
            if (!isHollow(tree, child)) {
                at = child;
                continue :within;
            }
            margins = margins.join(Strut.of(style_mod.resolveOr(c.style, c.style.margin[bottom], width, 0)));
        }
        return margins;
    }
    return margins;
}

/// Whether a block has nothing in the flow, and no height, border or padding.
fn isHollow(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    const border = box.border();
    const padding = style_mod.paddings(box.style, 0);
    if (box.replaced != .no or establishesBfc(tree, box) or border[top] + border[bottom] + padding[top] + padding[bottom] > 0) return false;
    if (style_mod.resolveOr(box.style, box.style.height, null, 0) > 0) return false;
    if (style_mod.resolveOr(box.style, box.style.min_height, null, 0) > 0) return false;
    var it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).out_of_flow == .no) return false;
    return true;
}

/// Put block-level `child`, which its layout answered `result` for, below what
/// `stack` has, its top margin collapsed with those above it (8.3.1); at the
/// top of a box that has nothing to separate them they join `parent_top`, the
/// box's own. (By reference all: of every block this is a good part of the work, and
/// `Available` and `Stack` are twenty words that nobody else needs a copy of, GitHub #1834.)
fn settle(tree: *Tree, child: Index, result: *const Result, offer: *const Offer, available: *const Available, parent_top: *Strut, stack: *Stack) void {
    stack.last_collapsed = false;
    var r = result.*;
    // CSS Box 4 3.3.1 margin-trim: block-start discards the first
    // block-level child's block-start margin and every margin collapsed
    // with it - its strut; a self-collapsing child's bottom collapses
    // with its top, and the next child's top with both, so the trim goes
    // on through a run of self-collapsing children to the first child
    // with content.
    if (stack.trimming_start) {
        r.top = .{};
        if (r.collapses_through) r.bottom = .{} else stack.trimming_start = false;
    }
    const cb = tree.get(child);
    cb.x = cb.margin[left] + offer.shift;
    // CSS 2 9.5.2: clearance puts the border box below the floats it
    // clears; the margins above it then do not collapse with it.
    if (offer.clears) |bottom_edge| {
        cb.y = bottom_edge - available.bfc_y;
        stack.takeBaseline(tree, child, available.baseline);
        stack.at_top = false;
        stack.collapses_through = false;
        stack.last_collapsed = r.collapses_through;
        stack.held = r.collapses_through;
        // Its bottom margin adjoins its top one, which is above it by now.
        stack.cursor = if (r.collapses_through) cb.y - r.top.sum() else cb.y + cb.height;
        stack.pending = if (r.collapses_through) r.top.join(r.bottom) else r.bottom;
        return;
    }
    if (r.collapses_through) {
        const through = r.top.join(r.bottom);
        if (stack.at_top) {
            parent_top.* = parent_top.join(through);
            cb.y = 0;
        } else {
            // Placed as if it had a bottom border (8.3.1).
            cb.y = stack.cursor + stack.pending.join(r.top).sum();
            stack.pending = stack.pending.join(through);
        }
        stack.last_collapsed = true;
        return;
    }
    if (stack.at_top) {
        parent_top.* = parent_top.join(r.top);
        cb.y = 0;
    } else {
        cb.y = stack.cursor + stack.pending.join(r.top).sum();
    }
    stack.takeBaseline(tree, child, available.baseline);
    stack.at_top = false;
    stack.held = false;
    stack.collapses_through = false;
    stack.cursor = cb.y + cb.height;
    stack.pending = r.bottom;
}

/// An absolutely positioned child of block container `parent`, met at `static_y`
/// of its content box.
pub fn meetPositioned(ctx: *Context, child: Index, parent: Index, available: *const Available, static_y: f64) Allocator.Error!void {
    const tree = ctx.tree;
    const box = tree.get(parent);
    // An inline box's place is the one of a line with nothing else on it.
    if (tree.get(child).style.display.was_inline) {
        const x = inline_layout.aloneOnLine(tree, parent, child, available.*, static_y);
        return recordStatic(ctx, child, .{ .origin_box = parent, .x = x, .y = static_y, .x_edge = if (box.style.direction == .rtl) .last else .first });
    }
    try recordStatic(ctx, child, .{ .origin_box = parent, .x = 0, .y = static_y, .aligns = true, .width = available.width });
}

/// The side that the blocks and the lines of a block container of `style`
/// begin at, from the left one of its content box, which is `width` wide.
pub fn startSide(style: *const LayoutStyle, width: f64) f64 {
    return if (style.direction == .rtl) width else 0;
}

/// A float met at `static_y` of its containing block's content box (whose
/// content-box top, in the float context, is `available.bfc_y`): its
/// shrink-to-fit size, then its place beside the floats before it (CSS 2
/// 9.5.1); x and y relative to the containing block's content box. At the top of
/// a box that a margin may still move (`at_top`) it goes along with that.
pub fn placeFloat(ctx: *Context, child: Index, available: *const Available, static_y: f64, at_top: bool) Allocator.Error!void {
    var inside = available.*;
    inside.floats = null;
    inside.clamp = null;
    inside.trims = .{};
    _ = try layoutBlockLevel(ctx, child, inside, .shrink);
    try floatPlaced(ctx, child, available, static_y, at_top);
}

/// `placeFloat` once the float has its size.
noinline fn floatPlaced(ctx: *Context, child: Index, available: *const Available, static_y: f64, at_top: bool) Allocator.Error!void {
    const f = ctx.tree.get(child);
    const w = f.width + f.margin[left] + f.margin[right];
    const h = f.height + f.margin[top] + f.margin[bottom];
    const side: FloatContext.Side = if (f.out_of_flow == .float_left) .left else .right;
    const shape = if (f.style.float_shape != 0 and available.floats != null and w > 0 and h > 0) try shapeOf(ctx, f, available.width) else null;
    if (available.floats) |floats| {
        const x, const y = placed: {
            if (at_top and static_y == 0) break :placed try floats.wait(ctx.allocator, .{ .box = child, .side = side, .clear = f.style.clear, .width = w, .height = h, .left_edge = available.bfc_x, .right_edge = available.bfc_x + available.width, .shape = shape }, available.bfc_y);
            // Those that waited are above what this one is beside.
            floats.settle();
            // A float's own clear keeps it below the floats it clears (CSS 2
            // 9.5.1 rule 10).
            var y_min = available.bfc_y + static_y;
            if (floats.clearanceOfFloats(f.style.clear)) |bottom_edge| y_min = @max(y_min, bottom_edge);
            break :placed try floats.placeShaped(ctx.allocator, side, w, h, y_min, available.bfc_x, available.bfc_x + available.width, shape);
        };
        f.x = x - available.bfc_x + f.margin[left];
        f.y = y - available.bfc_y + f.margin[top];
    } else {
        f.y = static_y + f.margin[top];
        f.x = if (side == .left) f.margin[left] else available.width - f.width - f.margin[right];
    }
}

/// What the lines beside float `f` go around (CSS Shapes 1); null: its margin box.
noinline fn shapeOf(ctx: *Context, f: *const Box, width: f64) Allocator.Error!?[]const platform.ShapeRow {
    const border = f.border();
    const padding: platform.Rect = .{ .x = border[left], .y = border[top], .width = f.width - border[left] - border[right], .height = f.height - border[top] - border[bottom] };
    const content: platform.Rect = .{ .x = padding.x + f.padding[left], .y = padding.y + f.padding[top], .width = @max(0, padding.width - f.padding[left] - f.padding[right]), .height = @max(0, padding.height - f.padding[top] - f.padding[bottom]) };
    const margin: platform.Rect = .{ .x = -f.margin[left], .y = -f.margin[top], .width = f.width + f.margin[left] + f.margin[right], .height = f.height + f.margin[top] + f.margin[bottom] };
    // (Its boxes as the page has them, and the rows as the lines do.)
    const space: box_tree.Turn = @bitCast(f.style.space);
    const own: platform.Size = .{ .width = f.width, .height = f.height };
    const seen = space.size(own);
    return ctx.reader.floatShape(f.node, &.{ .width = seen.width, .height = seen.height, .margin = space.rectIn(margin, own), .padding = space.rectIn(padding, own), .content = space.rectIn(content, own) }, width, @bitCast(f.style.space));
}

fn hasOnlyInlineChildren(tree: *const Tree, index: Index) bool {
    var it = tree.children(index);
    while (it.next()) |child| {
        const c = tree.get(child);
        if (c.out_of_flow == .no and c.isBlockLevel()) return false;
    }
    return true;
}

/// Shrink-to-fit (CSS 2 10.3.5): min(max(min-content, available),
/// max-content); `fit-content`, `min-content` and `max-content` widths
/// (CSS Sizing 3 3.2) take the one they name.
pub fn ofContents(sizes: Intrinsic, available: f64, kind: platform.LayoutLength.Kind) f64 {
    return switch (kind) {
        .min_content => sizes.min,
        .max_content => sizes.max,
        else => @min(@max(sizes.min, available), sizes.max),
    };
}

/// Whether the least or the largest width of a box of `style` is of what is in
/// it: it is named so, or the box is a table, which is as wide as its columns need,
/// whatever width it has (CSS Tables 3 3.9.1; table_columns.zig `limits`).
pub fn isHeldByContents(style: *const LayoutStyle) bool {
    return isTable(style) or isNamed(style.min_width) or isNamed(style.max_width);
}

pub fn isTable(style: *const LayoutStyle) bool {
    return style.display.box == .normal and style.display.inner == .table;
}

/// Whether box `index` is a table whose lines do not run as those around it: the box of nobody in it is that then (turn.zig).
pub fn holdsTable(tree: *const Tree, index: Index) bool {
    const own = tree.turnedIn(index);
    return own != box_tree.none and isTable(tree.get(own).style);
}

/// Whether a box of `style` is a table, or a part of one that has no box here.
pub fn isOfTable(style: *const LayoutStyle) bool {
    return isTable(style) or style.display.box == .internal;
}

pub fn isNamed(length: platform.LayoutLength) bool {
    return switch (length.kind) {
        .min_content, .max_content, .fit_content => true,
        else => false,
    };
}

/// `width`, of the content box of a box of `style`, held to its largest and then
/// to its least one (CSS 2 10.4), percentages of `basis`. `sizes`: its contents',
/// for one that `isHeldByContents`; `room` is what `fit-content` may take.
pub fn within(style: *const LayoutStyle, width: f64, basis: ?f64, extra: f64, sizes: ?Intrinsic, room: f64) f64 {
    const own = sizes orelse return style_mod.clamp(style, width, style.min_width, style.max_width, basis, extra);
    const most = if (isNamed(style.max_width)) ofContents(own, style_mod.roomToFit(style, style.max_width, basis, extra, room, std.math.inf(f64)), style.max_width.kind) else style_mod.clamp(style, width, .{}, style.max_width, basis, extra);
    const held = @min(width, most);
    const least = if (isNamed(style.min_width)) ofContents(own, style_mod.roomToFit(style, style.min_width, basis, extra, room, 0), style.min_width.kind) else style_mod.clamp(style, held, style.min_width, .{ .kind = .none }, basis, extra);
    return @max(held, least, if (isTable(style)) own.min else 0);
}

/// Whether the least or the largest height of a box of `style` is of what is in it.
pub fn isHeldHigh(style: *const LayoutStyle) bool {
    return isNamed(style.min_height) or isNamed(style.max_height);
}

/// Whether item `index`, which is to be as high as its line or its area, is laid out in that before its contents hold it, as a box that says its height itself is. They may be another height in that than they are of
/// themselves: a percentage is of it, a grid stretches its rows to it, a flex container its items, columns are filled as far, and a table is as high. (Chrome 160; in a grid container Firefox 162 and Safari 27.3 have as much for all three. No text says
/// of which height they are while the limit is looked for: GitHub #1601.) What is in a block and has nothing of its height is as high in the one as in the other, and says it once (`takesHeight`). (And a box whose lines run
/// another way than those around it has its contents in one of their own, which is as high as it is given: turned.zig.)
pub fn isHeldInside(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    const style = box.style;
    if (!isHeldHigh(style) or box.replaced != .no or style.min_height.kind == .stretch or tree.turnedIn(index) != box_tree.none) return false;
    // (One with a ratio is as high of itself as that says, not as its contents are, and an empty container of columns has nothing yet that is told so.)
    return style.aspect_ratio > 0 or tree.itemOf(index).?.reads_height or (style.display.inner != .flow and style.display.inner != .flow_root) or box_tree.StyleStore.Shared.around(style).rare.columns;
}

/// `height`, of the content box of a box of `style`, held to its largest and then to its
/// least one (CSS 2 10.7), percentages of `basis`. `own`, for one that `isHeldHigh`: how
/// high it is of itself, which `min-content`, `max-content` and `fit-content` are (CSS
/// Sizing 3 3.2: "for a box's block size ... equivalent to its automatic size"; Chrome.
/// Firefox has no limit there).
pub fn withinHeight(style: *const LayoutStyle, height: f64, basis: ?f64, extra: f64, own: ?f64) f64 {
    const itself = own orelse return style_mod.clamp(style, height, style.min_height, style.max_height, basis, extra);
    const held = if (isNamed(style.max_height)) @min(height, itself) else style_mod.clamp(style, height, .{}, style.max_height, basis, extra);
    return if (isNamed(style.min_height)) @max(held, itself) else style_mod.clamp(style, held, style.min_height, .{ .kind = .none }, basis, extra);
}

pub const Intrinsic = struct {
    min: f64 = 0,
    max: f64 = 0,

    pub fn with(self: Intrinsic, more: f64) Intrinsic {
        return .{ .min = self.min + more, .max = self.max + more };
    }
};

pub fn evenly(width: f64) Intrinsic {
    return .{ .min = width, .max = width };
}

/// `intrinsicContent` of the box that is laid out now, of which so much is known.
pub fn widthsAs(ctx: *Context, known: Known) Allocator.Error!Intrinsic {
    const before = ctx.known;
    ctx.known = known;
    const widths = if (grid.isByRoom(ctx.tree.get(known.box), 0))
        try grid.intrinsic(ctx, known.box)
    else if (isOfItsRoom(ctx, known.box))
        try turned.widths(ctx, known.box, null)
    else
        try intrinsicContent(ctx, known.box);
    ctx.known = before;
    return widths;
}

/// Whether box `index`, which is laid out now, has other widths for that than for who is around it, by the lines that go across in it: in its own layout it is known how wide the room is. A percentage of that is one
/// then, of its margins and its paddings, which leave so much less of the room along its lines, and where it has a ratio of its width too, which that makes its lines of. (A table whose lines go down is no narrower
/// than its rows, where it is as wide as its ratio makes it for a container that asks how wide its contents are.) What is remembered is the answer for who is around it, and this one is not kept: else its container
/// has it as if it was its own, once it is asked after a change (GitHub #1483, #2663).
fn isOfItsRoom(ctx: *const Context, index: Index) bool {
    const style = ctx.tree.get(index).style;
    if (ctx.known.around[0] == null or !crossesLines(style) or ctx.tree.turnedIn(index) == box_tree.none or style_mod.holdsWidth(style)) return false;
    return style_mod.hasPercentSides(style) or (style.aspect_ratio > 0 and (style.width.has_percent or style.min_width.has_percent or style.max_width.has_percent));
}

/// The height of the content box of `index` where that is definite before
/// anything in it is laid out (CSS Sizing 3 3.2), for who asks how wide its
/// contents are: a picture may be as wide as a height makes it, and a column goes
/// on beside itself where that ends. It is the box's own, or one that is of what
/// it is in - a percentage, an item that is stretched to the only line of a row -
/// up to the box that is laid out now (`Context.known`). Null for none.
pub fn definiteHeight(ctx: *const Context, index: Index) ?f64 {
    return heightOf(ctx, index, false);
}

/// What a percentage of the height of what it is in is of, for something in `index`: the
/// height of that box, or in quirks mode one further up (Quirks Mode 3.5).
fn heightIn(ctx: *const Context, index: Index) ?f64 {
    return heightOf(ctx, index, ctx.quirks == .quirks);
}

/// The two heights that the widths of item `index` may be of.
fn heightsOf(ctx: *const Context, index: Index) box_tree.Item.Heights {
    // (Lines that go down are as long as there is room in what is around them, and in their own layout that is what was offered: turned.zig `widths`.)
    if (crossesLines(ctx.tree.get(index).style)) return .{ .own = optional(turned.definiteLines(ctx, index)), .passed = optional(if (ctx.known.box == index) ctx.known.around[1] else definiteHeight(ctx, ctx.tree.get(index).parent)) };
    const own = optional(definiteHeight(ctx, index));
    // (Nothing in a grid container has a percentage of what is around that.)
    if (grid.isByRoom(ctx.tree.get(index), 1)) return .{ .own = own, .passed = optional(definiteHeight(ctx, ctx.tree.get(index).parent)) };
    return .{ .own = own, .passed = if (ctx.quirks == .quirks) optional(heightIn(ctx, index)) else own };
}

noinline fn heightOf(ctx: *const Context, index: Index, passes: bool) ?f64 {
    const tree = ctx.tree;
    // Those whose height is of what is around them, up to the first whose is not; and in quirks mode
    // the html element and its body, which take something off it (`passedHeight`).
    var inside: [64]Index = undefined;
    var count: usize = 0;
    var at = index;
    var height: ?f64 = while (at != box_tree.none) : (at = tree.get(at).parent) {
        if (tree.itemOf(at)) |item| item.widths_by_height = true;
        const goes_past = ctx.quirks == .quirks and if (count == 0) passes else goesPast(tree, inside[count - 1], at);
        if (at == ctx.known.box) break if (goes_past) ctx.known.quirk_height else ctx.known.height;
        // (Whose lines only begin at other sides is as high as what it is in says.)
        if (tree.get(at).html_role == .turned and !tree.turnOf(at).crosses) continue;
        if (tree.get(at).html_role == .turned) break if (tree.itemOf(at)) |item| (if (item.offered.definite) numberOrNull(item.offered.height) else null) else null;
        const box = tree.get(at);
        const style = box.style;
        // CSS 2 9.2.1.1: a percentage is of what an anonymous block is in.
        if (box.kind == .anonymous_block or box.kind == .inline_box) continue;
        // (A cell is asked before its row has a height: a percentage makes none, whatever height the table is given. Chrome and Firefox. Nor does `stretch`, and as
        // its least or its largest height that says nothing: Chrome 160 and Firefox 162; in Safari 27.3 no height that a cell says has a part in this.)
        const is_cell = box.part() == .cell;
        if (is_cell and (style.height.has_percent or style.height.kind == .stretch)) break null;
        if (!style.height.has_percent and !isStretched(tree, at) and style.height.kind != .stretch) {
            const frame = Frame.of(style, 0);
            const own = style_mod.contentSize(style, style.height, null, frame.extra) orelse {
                // Quirks Mode 3.5: a percentage goes past a block with none.
                if (goes_past and passesQuirkHeight(tree, box)) {
                    if (box.html_role != .root and box.html_role != .body) continue;
                    if (count == inside.len) break null;
                    inside[count] = at;
                    count += 1;
                    continue;
                }
                break null;
            };
            // (Else what is around it says how low or how high that may be.)
            if (is_cell or (!style.min_height.has_percent and !style.max_height.has_percent and !style_mod.stretchesDown(style))) break style_mod.clamp(style, own, style.min_height, style.max_height, null, frame.extra);
        }
        // counted walk: a percentage of so many percentages is of nothing.
        if (count == inside.len) break null;
        inside[count] = at;
        count += 1;
        if (box.out_of_flow.isPositioned()) break roomOf(tree, ctx.viewport, at).height;
    } else tree.page.size(ctx.viewport).height;
    while (count > 0) {
        count -= 1;
        const box = tree.get(inside[count]);
        const style = box.style;
        const width = if (box.parent == ctx.known.box) ctx.known.width orelse 0 else 0;
        const frame = Frame.of(style, width);
        if (style.height.kind == .auto and !isStretched(tree, inside[count]) and (box.html_role == .root or box.html_role == .body)) {
            height = passedHeight(tree, inside[count], height, style_mod.margins(style, width), frame.height);
            continue;
        }
        // What there is for it, where it is stretched.
        const fill: ?f64 = if (height) |room| fill: {
            const margins = style_mod.margins(style, width);
            const above, const below = marginsDown(tree, inside[count], margins);
            break :fill @max(0, room - above - below - frame.height);
        } else null;
        var own = style_mod.contentSize(style, style.height, height, frame.extra) orelse fill orelse {
            // Nobody knows how high it is. What is in it may have a height of its own all the same.
            height = null;
            continue;
        };
        if (style.max_height.kind == .stretch) own = @min(own, fill orelse own);
        if (style.min_height.kind == .stretch) own = @max(own, fill orelse 0);
        height = style_mod.clamp(style, own, style.min_height, style.max_height, height, frame.extra);
    }
    return height;
}

/// Whether the height of box `inside` is, in quirks mode, of something farther out where box `around` has none of its own: that is said of a percentage (Quirks Mode 3.5), and not of `stretch`, which is
/// automatic there (Chrome 159; Firefox 162 has no such height, and Safari 27.3 was not asked). But in the root and in the body, which fill the window or the html element (`quirkRoom`).
fn goesPast(tree: *const Tree, inside: Index, around: Index) bool {
    const style = tree.get(inside).style;
    if (style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent) return true;
    return isPage(tree.get(inside)) or isPage(tree.get(around));
}

fn isPage(box: *const Box) bool {
    return box.html_role == .root or box.html_role == .body;
}

/// Whether `index` is an item that is as high as the line, or the area, that it is in,
/// where that is known before the items are laid out.
fn isStretched(tree: *const Tree, index: Index) bool {
    return flex.isStretched(tree, index) or grid.isStretched(tree, index);
}

/// What is above and below the content box of a box of `style`, and how much of
/// it is in its height (`box-sizing`); percentages of `basis`.
const Frame = struct {
    height: f64,
    extra: f64,

    fn of(style: *const LayoutStyle, basis: f64) Frame {
        const pad = style_mod.paddings(style, basis);
        const height = pad[top] + pad[bottom] + style.border[top] + style.border[bottom];
        return .{ .height = height, .extra = if (style.box_sizing == .border_box) height else 0 };
    }
};

/// The min-content and max-content widths of `index`'s content box (CSS
/// Sizing 3 5.1). (It is on the stack, as `intrinsicOuter` is, once for each box
/// around: block.Midway.)
pub fn intrinsicContent(ctx: *Context, index: Index) Allocator.Error!Intrinsic {
    var out: Intrinsic = .{};
    if (try intrinsicOfItself(ctx, index, &out)) return try remembered(ctx, index, out);
    const across = ctx.across;
    if (columns.asksFor(ctx.tree.get(index).style)) ctx.across = .{};
    if (ctx.tree.turnedIn(index) != box_tree.none) {
        out = try turned.widths(ctx, index, null);
    } else if (ctx.tree.get(index).isFlexContainer()) {
        out = try flex.intrinsic(ctx, index);
    } else if (ctx.tree.get(index).part() == .table) {
        out = try table.intrinsic(ctx, index);
    } else if (ctx.tree.get(index).isItemContainer()) {
        out = try (if (ctx.tree.get(index).isGridContainer()) grid.intrinsic(ctx, index) else math.intrinsic(ctx, index));
    } else if (hasOnlyInlineChildren(ctx.tree, index)) {
        out = try inline_layout.intrinsic(ctx, index);
    } else {
        var beside: BesideFloats = .{};
        var it = ctx.tree.children(index);
        while (it.next()) |child| {
            const c = ctx.tree.get(child);
            if (c.out_of_flow.isApart()) continue;
            const outer = try intrinsicOuter(ctx, child);
            // (What stands across the columns is in none of them.)
            if (c.style.column_span and columns.spannedBy(ctx.tree, c) != box_tree.none) {
                ctx.across = .{ .min = @max(ctx.across.min, outer.min), .max = @max(ctx.across.max, outer.max) };
                continue;
            }
            out.min = @max(out.min, outer.min);
            out.max = @max(out.max, beside.widthOf(ctx.tree, child, outer.max));
        }
    }
    const more = list_box.beside(ctx.tree.get(index));
    out = .{ .min = out.min + more, .max = out.max + more };
    if (columns.asksFor(ctx.tree.get(index).style)) {
        columns.widen(ctx.tree, index, &out);
        out = .{ .min = @max(out.min, ctx.across.min), .max = @max(out.max, ctx.across.max) };
        ctx.across = across;
    }
    // "use the greater of the [...] inline size of the rendered legend and the [...] inline size of the anonymous fieldset content box" (HTML 15.3.12).
    const legend = ctx.tree.legendOf(index);
    if (legend != box_tree.none) {
        const outer = try intrinsicOuter(ctx, legend);
        out.min = @max(out.min, outer.min);
        out.max = @max(out.max, outer.max);
    }
    return try remembered(ctx, index, out);
}

/// How wide a block container is at the most whose block-level children have floats
/// among them: one that establishes a formatting context, or is a picture or another
/// replaced element, stands beside those before it, and no line of it is under them, so
/// that the container has room for both (CSS 2 9.5, 10.3.5; Chrome and Firefox).
const BesideFloats = struct {
    /// Those since the last child that is none.
    at_left: f64 = 0,
    at_right: f64 = 0,

    /// ... for `child`, which is `width` wide with its margins, and the floats before it.
    fn widthOf(self: *BesideFloats, tree: *const Tree, child: Index, width: f64) f64 {
        const box = tree.get(child);
        const style = box.style;
        if (style.clear == .left or style.clear == .both) self.at_left = 0;
        if (style.clear == .right or style.clear == .both) self.at_right = 0;
        if (box.out_of_flow.isFloat()) {
            if (box.out_of_flow == .float_left) self.at_left += width else self.at_right += width;
            return self.at_left + self.at_right;
        }
        const floats = self.*;
        self.* = .{};
        if (floats.at_left == 0 and floats.at_right == 0) return width;
        if (box.replaced == .no and !establishesBfc(tree, box)) return width;
        // Its margins are under the floats, but for one that is less than nothing: that draws it over them.
        const margins = style_mod.margins(style, 0);
        const at_left = margins[left] orelse 0;
        const at_right = margins[right] orelse 0;
        return width - @max(0, at_left) - @max(0, at_right) + @max(floats.at_left, at_left) + @max(floats.at_right, at_right);
    }
};

/// `widths` of item `index` are kept until something in it is another one.
/// (Nobody needs them of one with a size of its own: `replaced.contentSize`.)
fn remembered(ctx: *const Context, index: Index, widths: Intrinsic) Allocator.Error!Intrinsic {
    const tree = ctx.tree;
    if (tree.itemOf(index)) |item| if (tree.get(index).replaced == .no) {
        if (!item.widths_hold) if (tree.keptAnswers(index)) |kept| {
            dropping.all(&kept.widths);
        };
        if (item.widths_by_height) {
            const heights = heightsOf(ctx, index);
            // (What it said of another height is as good as it was.)
            if (item.widths_hold and !item.widths_of.eql(&heights)) {
                try box_tree.Answers.keep(ctx.allocator, &(try tree.answersOf(ctx.allocator, index)).widths, .{ .of = item.widths_of, .least = item.least, .most = item.most });
            }
            item.widths_of = heights;
        }
        if (item.least != widths.min or item.most != widths.max) item.widths_moved = true;
        item.least = widths.min;
        item.most = widths.max;
        item.widths_hold = true;
        tree.get(index).flags.shrink = true;
    };
    return widths;
}

/// `intrinsicContent` of a box whose children have no part in it, or that knows
/// it already.
noinline fn intrinsicOfItself(ctx: *Context, index: Index, out: *Intrinsic) Allocator.Error!bool {
    const box = ctx.tree.get(index);
    if (ctx.tree.itemOf(index)) |item| {
        const is_known = item.widths_hold and (!item.widths_by_height or of_height: {
            const heights = heightsOf(ctx, index);
            // (What a subgrid told the columns around it is what it said last, `subgrid.Inside.told`: an answer from before that has none of it, as in `Grid.hasSaid`.)
            break :of_height item.widths_of.eql(&heights) or (!subgrid.isOn(ctx.tree, index, 0) and ctx.tree.recallWidths(index, &heights));
        });
        if (is_known) {
            out.* = .{ .min = item.least, .max = item.most };
            return true;
        }
        item.widths_by_height = false;
    }
    const style = box.style;
    if (box.replaced != .no) {
        // CSS Sizing 3 5.2.2: a percentage of its container's width is of none for
        // the least width, down to which such a box can be pressed, and says
        // nothing of the largest.
        const widths: ?Intrinsic = if (fitted.isFitted(box)) try fitted.widthsOf(ctx, index) else null;
        const own = if (widths) |its| try fitted.naturalIn(ctx, index, its.max) else try ctx.tree.naturalOf(ctx.reader, index);
        const least = if (widths) |its| if (its.min != its.max) try fitted.naturalIn(ctx, index, its.min) else own else own;
        const pad = style_mod.paddings(style, 0);
        const extra_h = style_mod.sizingExtra(style, pad, style.border, true);
        const extra_v = style_mod.sizingExtra(style, pad, style.border, false);
        const around = if (style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent) heightOfCell(ctx.tree, box) orelse definiteHeight(ctx, box.parent) else null;
        // (One that is stretched has its width of that, and in quirks mode one of a
        // percentage of a height further up has it of that.)
        const further_up = if (around == null and ctx.quirks == .quirks and style.height.has_percent) heightIn(ctx, box.parent) else null;
        const given = if (isStretched(ctx.tree, index))
            definiteHeight(ctx, index)
        else if (further_up) |basis|
            // (None where what has the percentage is no height by itself: what it is in its own layout, `level.specified_height`.)
            if (style_mod.contentSize(style, style.height, basis, extra_v)) |height| style_mod.clamp(style, height, style.min_height, style.max_height, basis, extra_v) else null
        else
            null;
        out.* = .{
            // (But for one that goes along its blocks there, which a line does not press: Chrome 160, Firefox 162 and Safari 27.3.)
            .min = replaced.sizeOfItem(box, least, if (crossesLines(style)) null else 0, around, extra_h, extra_v, null, given, null)[0],
            .max = replaced.sizeOfItem(box, own, null, around, extra_h, extra_v, null, given, null)[0],
        };
        return true;
    }
    // CSS Contain 2 3.2, 3.3: under size or inline-size containment the
    // inline size is the empty box's - contain-intrinsic-width (CSS Sizing
    // 4 5.1), else 0.
    if (!style_mod.holdsWidth(style)) return false;
    const width = if (style.contain_intrinsic_width < 0) (if (box.html_role == .list_box and crossesLines(style)) list_box.heightOfNone(ctx.tree, index) else list_box.beside(box)) else style.contain_intrinsic_width;
    out.* = .{ .min = width, .max = width };
    if (style.contain_intrinsic_width >= 0) return true;
    // (The columns of an empty one are as many and as wide all the same, and those of a grid. One whose lines go down is as wide as its rows are high.)
    if (columns.asksFor(style)) columns.widen(ctx.tree, index, out);
    if (grid.sizeOfNone(ctx.tree, index, @intFromBool(crossesLines(style)))) |own| out.* = if (crossesLines(style)) .{ .min = own.max, .max = own.max } else own;
    return true;
}

/// A box's min- and max-content contributions (CSS Sizing 3 5.2): its margin
/// box's, within its least and its largest width where those are no percentages.
/// (Its contents are measured once: tables may stand in one another.)
pub fn intrinsicOuter(ctx: *Context, index: Index) Allocator.Error!Intrinsic {
    const box = ctx.tree.get(index);
    const asks = box.replaced != .no or style_mod.resolve(box.style, box.style.width, null) == null or isHeldByContents(box.style) or holdsTable(ctx.tree, index) or
        // (It tells the grid that it is in what its items take, however wide it says that it is.)
        ctx.tree.subgridNumber(index) != 0;
    const sizes: Intrinsic = if (asks) try intrinsicContent(ctx, index) else .{};
    return outerOf(ctx, index, if (asks) &sizes else null);
}

/// The same by what is in the box alone, whatever it says of its width.
pub noinline fn contentsOuter(ctx: *Context, index: Index) Allocator.Error!Intrinsic {
    const sizes = try intrinsicContent(ctx, index);
    const style = ctx.tree.get(index).style;
    const pad = style_mod.paddings(style, 0);
    return sizes.with(pad[left] + pad[right] + style.border[left] + style.border[right]);
}

/// `intrinsicOuter` of a box whose contents' widths are `sizes`, if they are asked for.
noinline fn outerOf(ctx: *const Context, index: Index, sizes: ?*const Intrinsic) Intrinsic {
    const box = ctx.tree.get(index);
    const style = box.style;
    const pad = style_mod.paddings(style, 0);
    const margins = style_mod.margins(style, 0);
    const frame = pad[left] + pad[right] + style.border[left] + style.border[right];
    const outer_margins = (margins[left] orelse 0) + (margins[right] orelse 0);
    const extra = style_mod.sizingExtra(style, pad, style.border, true);
    // (`replaced.contentSize` clamps a replaced one's.)
    var inner = if (sizes) |of| of.* else undefined;
    if (box.replaced == .no) {
        const extra_v = style_mod.sizingExtra(style, pad, style.border, false);
        // Where its height is known its contents take what the ratio makes of that.
        const by_ratio: ?f64 = if (if (style.aspect_ratio > 0) definiteHeight(ctx, index) else null) |height| ratioWidth(style, height, extra, extra_v) else null;
        const basis = if (style.aspect_ratio > 0 and (style.min_height.has_percent or style.max_height.has_percent)) definiteHeight(ctx, box.parent) else null;
        if (style_mod.contentSize(style, style.width, null, extra)) |w| {
            inner = evenly(w);
        } else if (by_ratio) |w| {
            // (One whose lines go down is no wider for its contents where it says a width in percent: Chrome 160 and Firefox 162.)
            inner = evenly(if (hasRatioMinimum(style) and !(style.width.has_percent and crossesLines(style))) @max(w, inner.min) else w);
        } else {
            switch (style.width.kind) {
                .min_content => inner.max = inner.min,
                .max_content => inner.min = inner.max,
                // (As wide as that in whatever it is, but by a percentage: css/css-sizing/fit-content-length-percentage-011.html and -012.html.)
                .fit_content => if (style.width.says_room) {
                    inner = .{
                        .min = ofContents(inner, style_mod.roomToFit(style, style.width, null, extra, 0, 0), .fit_content),
                        .max = ofContents(inner, style_mod.roomToFit(style, style.width, null, extra, 0, std.math.inf(f64)), .fit_content),
                    };
                },
                else => {},
            }
            if (!crossesLines(style)) inner = bothByRatio(style, inner, basis, extra, extra_v);
        }
        const held: ?Intrinsic = if (isTable(style))
            tableByRatio(style, sizes.?.*, style_mod.contentSize(style, style.width, null, extra) != null, if (by_ratio != null) definiteHeight(ctx, index) else null, basis, extra, extra_v)
        else if (isHeldByContents(style)) (if (by_ratio) |w| evenly(w) else bothByRatio(style, sizes.?.*, basis, extra, extra_v)) else null;
        inner.min = within(style, inner.min, null, extra, held, 0);
        inner.max = within(style, inner.max, null, extra, held, std.math.inf(f64));
        // (As wide as its rows make it, whatever width it has: `layoutBlockLevel`.)
        if (holdsTable(ctx.tree, index)) inner = .{ .min = @max(inner.min, sizes.?.min), .max = @max(inner.max, sizes.?.min) };
    }
    return .{ .min = inner.min + frame + outer_margins, .max = inner.max + frame + outer_margins };
}

/// Where positioned box `box` was met in its flow this pass (CSS 2 10.3.7's
/// static position): its record (Tree.positioned) takes it.
pub fn recordStatic(ctx: *Context, box: Index, static: box_tree.Static) Allocator.Error!void {
    const record = try ctx.tree.positioned.getOrPut(ctx.allocator, box);
    const before: box_tree.Static = if (record.found_existing) record.value_ptr.* else static;
    record.value_ptr.* = static;
    // (What it was placed with last is its last layout's.)
    record.value_ptr.room = before.room;
    record.value_ptr.filled = before.filled;
    // (One that is met for the first time has no place yet, wherever it was met.)
    if (!record.found_existing) if (ctx.fresh) |fresh| try fresh.marks(box);
}

/// CSS 2 10.3.7 and 10.6.4: each absolutely positioned box, after the flow is
/// laid out, in the padding box of its containing block -
/// the nearest positioned ancestor, else the initial containing block
/// (fixed: the nearest that holds it, else the viewport, which is the initial
/// containing block until scrolling, phase 4) - at its static position where
/// its insets are auto.
/// Every one that the pass has to place again (`isDue`: in a layout of the
/// whole document, all of them), in rounds: a box once every positioned box it
/// is in and that is placed again has been, in an earlier round - whose layout
/// may move the boxes it is placed from, or meet it for the first time - and
/// by depth within a round. A box a pass placed before kept its static
/// position, so a round never takes it before its positioned ancestors'
/// layouts (the order a whole layout, which meets it only in their layouts,
/// has).
pub fn layoutPositioned(ctx: *Context) Allocator.Error!void {
    const tree = ctx.tree;
    if (tree.positioned.count() == 0) return;
    const by_anchors = tree.anchors.anchored.count() != 0;
    if (by_anchors) try anchors.begin(ctx);
    const Order = struct { depth: u32, box: Index };
    var order: std.ArrayList(Order) = .empty;
    defer order.deinit(ctx.allocator);
    var placed: std.AutoHashMapUnmanaged(Index, void) = .empty;
    defer placed.deinit(ctx.allocator);
    var waiting = false;
    while (true) {
        // None is due where nothing is new.
        if (ctx.fresh) |fresh| {
            if (!fresh.news and !waiting and !(by_anchors and placed.count() == 0)) {
                if (builtin.mode == .debug) for (tree.positioned.keys()) |box| {
                    if (isDue(ctx, box) and !placed.contains(box)) std.debug.panic("html_layout: a positioned box is to be placed, and nobody said so", .{});
                };
                return;
            }
            fresh.news = false;
        }
        dropping.all(&order);
        waiting = false;
        if (ctx.fresh) |fresh| try fresh.follow(tree);
        // (Whatever was laid out may have moved an anchor.)
        if (by_anchors) if (ctx.fresh) |fresh| try fresh.found.appendSlice(fresh.scratch, tree.anchors.anchored.keys());
        const all = if (ctx.fresh) |fresh| fresh.found.items else tree.positioned.keys();
        const waits: Waits = .{ .ctx = ctx, .placed = &placed };
        if (builtin.mode == .debug) if (ctx.fresh) |fresh| for (tree.positioned.keys()) |box| {
            const asked = tree.asked;
            defer tree.asked = asked;
            if (isDue(ctx, box) and !placed.contains(box) and std.mem.indexOfScalar(Index, fresh.found.items, box) == null) std.debug.panic("html_layout: a positioned box is to be placed, and nothing that was laid out led to it", .{});
        };
        for (all) |box| {
            if (!waits.isWaiting(box) or !tree.positioned.contains(box)) continue;
            var depth: u32 = 0;
            var ready = !by_anchors or !tree.anchors.anchored.contains(box) or anchors.isReady(tree, box, waits);
            var at = tree.get(box).parent;
            while (at != box_tree.none) : (at = tree.get(at).parent) {
                depth += 1;
                if (ready and tree.get(at).out_of_flow.isPositioned() and waits.isWaiting(at)) ready = false;
            }
            if (!ready) {
                waiting = true;
                continue;
            }
            try order.append(ctx.allocator, .{ .depth = depth, .box = box });
        }
        // A box under a positioned one no layout met (none: every positioned
        // box is recorded when its parent lays out) is placed as it is.
        if (order.items.len == 0 and waiting) for (all) |box| {
            if (!waits.isWaiting(box) or !tree.positioned.contains(box)) continue;
            var depth: u32 = 0;
            var at = tree.get(box).parent;
            while (at != box_tree.none) : (at = tree.get(at).parent) depth += 1;
            try order.append(ctx.allocator, .{ .depth = depth, .box = box });
        };
        if (order.items.len == 0) return;
        sorting.stable(Order, order.items, {}, struct {
            fn lessThan(_: void, a: Order, b: Order) bool {
                if (a.depth != b.depth) return a.depth < b.depth;
                return a.box < b.box;
            }
        }.lessThan);
        for (order.items) |entry| {
            // (One may be found twice: by what it is in, and by itself.)
            if ((try placed.getOrPut(ctx.allocator, entry.box)).found_existing) continue;
            ctx.placed += 1;
            try placePositioned(ctx, entry.box);
        }
    }
}

/// Which positioned boxes a pass is to place still.
const Waits = struct {
    ctx: *const Context,
    placed: *const std.AutoHashMapUnmanaged(Index, void),

    pub fn isWaiting(self: Waits, index: Index) bool {
        if (self.placed.contains(index)) return false;
        return isDue(self.ctx, index) or self.ctx.tree.anchors.anchored.contains(index);
    }
};

/// Whether a pass has to place the positioned box `index` again. What decides
/// its place and size is its own, or lies between it and its containing block,
/// that one included: how large that is, where it is in the flow (its static
/// position), and where the box is that its own place is relative to. A box's
/// size is written by its own layout and its place by its parent's, a
/// positioned one's by `placePositioned`, so nothing there is another one where
/// none of those boxes was laid out or moved. Above the containing block
/// everything moves with it.
///
/// A containing block lays out the positioned boxes in it in the browsers, and
/// is not asked where it was not laid out: Blink's OutOfFlowLayoutPart, run by
/// the containing block's algorithm, Gecko's AbsoluteContainingBlock::Reflow
/// (which leaves the clean ones that FrameDependsOnContainer finds to depend on
/// nothing that changed), WebKit's RenderBlock::layoutOutOfFlowBoxes behind
/// `outOfFlowChildNeedsLayout`. Here those are asked that what the pass laid out
/// leads to (`Fresh.follow`; GitHub #1227: each pass placed all of them, GitHub
/// #2285: and asked all of them after that).
fn isDue(ctx: *const Context, index: Index) bool {
    const fresh = ctx.fresh orelse return true;
    const tree = ctx.tree;
    tree.asked += 1;
    const box = tree.get(index);
    if (box.flags.needs_layout or !box.flags.laid_out) return true;
    const to_viewport = box.out_of_flow == .fixed or box.out_of_flow == .page;
    var held = false;
    var at = box.parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        if (fresh.boxes.isSet(at)) return true;
        held = held or (!to_viewport and holds(tree.get(at), box.out_of_flow));
        // (Where an inline box is, the layout of the block says that it is in.)
        if (held and tree.get(at).kind != .inline_box) return false;
    }
    return false;
}

/// Whether `around` is the containing block of a box that is positioned as
/// `positioned` in it, not the viewport's.
fn holds(around: *const Box, positioned: box_tree.OutOfFlow) bool {
    return if (positioned == .fixed_held) around.holdsFixed() else around.holdsPositioned();
}

/// The containing block of a positioned box: the padding box of the one that holds
/// it, or the viewport, from the initial containing block's origin.
pub const Room = struct { x: f64, y: f64, width: f64, height: f64, direction: LayoutStyle.Direction, writing_mode: LayoutStyle.WritingMode = .horizontal_tb };

pub fn roomOf(tree: *const Tree, viewport: platform.Size, index: Index) Room {
    const all = wholeRoomOf(tree, viewport, index);
    return if (tree.anchors.anchored.count() == 0) all else anchors.areaIn(tree, index, all);
}

/// The same without `position-area`: "the box's pre-modification containing block" (CSS Anchor Positioning 1 3.1.1).
pub fn wholeRoomOf(tree: *const Tree, viewport: platform.Size, index: Index) Room {
    const placed_as = tree.get(index).out_of_flow;
    if (placed_as != .fixed and placed_as != .page) {
        var at = tree.get(index).parent;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            const a = tree.get(at);
            if (!holds(a, placed_as)) continue;
            var room = if (a.kind == .inline_box) roomOfInline(tree, at) else roomOfFrame(tree, at);
            // "If an element has a default anchor element, then the scrollable containing block is used" (CSS Anchor Positioning 1 2.4).
            if (tree.anchors.anchored.count() != 0) if (tree.anchors.anchored.get(index)) |its| if (its.default != box_tree.none and fragments.isScrollContainer(tree, at)) {
                const all = tree.cornerOf(at).seenRect(fragments.scrollableRoom(tree, at));
                room.x, room.y, room.width, room.height = .{ all.x, all.y, all.width, all.height };
            };
            if (tree.has_turned) return roomSeen(tree, at, index, &room);
            if (a.isGridContainer()) grid.narrow(tree, at, index, &a.padding, &room);
            return room;
        }
    }
    const root = tree.get(tree.root).style;
    var room: Room = .{ .x = 0, .y = 0, .width = viewport.width, .height = viewport.height, .direction = root.direction, .writing_mode = root.writing_mode };
    // "The scrollable containing block established by the document is the union of the initial containing block and the margin box of the root element's generated
    // box" (CSS Position 4 2).
    if (placed_as == .absolute and tree.anchors.anchored.count() != 0) if (tree.anchors.anchored.get(index)) |its| if (its.default != box_tree.none) {
        const own = tree.get(tree.root);
        const margin = tree.spaceOf(tree.root).sidesOut(f64, own.margin);
        const at = tree.onPage(tree.root);
        const x, const y = .{ @min(0, at.x - margin[left]), @min(0, at.y - margin[top]) };
        room.width = @max(room.width, at.x + at.width + margin[right]) - x;
        room.height = @max(room.height, at.y + at.height + margin[bottom]) - y;
        room.x, room.y = .{ x, y };
    };
    if (!tree.has_turned) return room;
    return roomTurned(&room, .{}, tree.page, tree.spaceOf(index));
}

/// The padding box of `at`.
fn roomOfFrame(tree: *const Tree, at: Index) Room {
    const a = tree.get(at);
    const corner = tree.cornerOf(at);
    const framed = tree.framedIn(at);
    var edges = if (framed == box_tree.none) a.edges() else tree.turnOf(framed).sidesOut(f64, tree.framedEdges(framed));
    // (Of a fieldset it is the box of its contents, which begins below the legend.)
    edges[top] += tree.legendRoom(at);
    return .{
        .x = corner.x + edges[left],
        .y = corner.y + edges[top],
        .width = a.width - edges[left] - edges[right],
        .height = a.height - edges[top] - edges[bottom],
        .direction = a.style.direction,
        .writing_mode = a.style.writing_mode,
    };
}

/// `room`, that box `at` is of positioned box `index`, as the space sees it that this one is in: each place is said as it is seen from there, and whose lines
/// run how is too.
noinline fn roomSeen(tree: *const Tree, at: Index, index: Index, room: *const Room) Room {
    const inside = tree.insideOf(at);
    const own = tree.spaceOf(at);
    const from = tree.spaceOf(index);
    var out = roomTurned(room, own, tree.spaceOf(inside), from);
    // (The tracks are those of the turned box, which has all that is in the container but for its paddings.)
    if (tree.get(inside).isGridContainer()) grid.narrow(tree, inside, index, &from.sidesIn(f64, own.sidesOut(f64, tree.get(at).padding)), &out);
    return out;
}

/// `room`, in a space that lies as `own` on the page, whose lines run as `lines` there, as the space `from` sees it.
fn roomTurned(room: *const Room, own: Turn, lines: Turn, from: Turn) Room {
    const seen = from.back().rect(own.rect(.{ .x = room.x, .y = room.y, .width = room.width, .height = room.height }));
    return .{ .x = seen.x, .y = seen.y, .width = seen.width, .height = seen.height, .direction = room.direction, .writing_mode = lines.within(from.back()).mode() };
}

/// The containing block that inline box `index` is: "the bounding box around the
/// padding boxes of the first and the last inline boxes generated for that element"
/// (CSS 2 10.1, point 4), from the corner where the first begins to the opposite
/// one where the last ends (CSS Position 3 2.1). On two lines the last may end
/// before the first begins: it has no width then, in Chrome and Firefox too (Blink:
/// OutOfFlowLayoutPart, InlineContainingBlockGeometry).
fn roomOfInline(tree: *const Tree, index: Index) Room {
    const box = tree.get(index);
    const origin = tree.flowOrigin(index);
    const pieces = tree.fragmentsOf(box);
    // On no line it is where it would be, and has no size.
    const place: platform.Rect = .{ .x = box.x, .y = box.y };
    const first = if (pieces.len != 0) pieces[0] else place;
    const last = if (pieces.len != 0) pieces[pieces.len - 1] else place;
    const border = box.border();
    const frame = tree.frameOf(index);
    const begins_right = frame != box_tree.none and tree.get(frame).style.direction == .rtl;
    const begin = if (begins_right) first.x + first.width - border[right] else first.x + border[left];
    const end = if (begins_right) last.x + border[left] else last.x + last.width - border[right];
    const width = @max(0, if (begins_right) begin - end else end - begin);
    return .{
        .x = origin.x + if (begins_right) begin - width else begin,
        .y = origin.y + first.y + border[top],
        .width = width,
        .height = @max(0, last.y + last.height - border[bottom] - first.y - border[top]),
        .direction = box.style.direction,
        .writing_mode = box.style.writing_mode,
    };
}

/// Where an absolutely positioned box is to be on one axis of what it is aligned in,
/// its containing block between its insets or its static-position rectangle, by its
/// self-alignment there (CSS Position 3 4.3; CSS Align 3 6.1.2, 6.2.2):
/// `justify-self` along the lines of `container` and `align-self` across them.
const Alignment = struct {
    /// Whose edge is at the same one of that: the left or the top one, the middle, the
    /// right or the bottom one.
    edge: Edge,
    /// What fills the insets where its size is automatic (4.1).
    fills: enum { what_has_no_size, all, nothing } = .nothing,
    /// What is where there is no room for it.
    overflow: enum { held, safe, unsafe } = .held,
    /// `container` begins at its right or its bottom edge there.
    from_last: bool,

    const Edge = box_tree.Static.Edge;

    fn of(asked: platform.LayoutAlign, own: *const LayoutStyle, container: Room, axis: Axis) Alignment {
        const from_last = beginsLast(container.writing_mode, container.direction, axis);
        const first: Edge = if (from_last) .last else .first;
        const last: Edge = if (from_last) .first else .last;
        const own_first: Edge = if (beginsLast(own.writing_mode, own.direction, axis)) .last else .first;
        // "If the property's axis is not parallel with either left/right axis, this value behaves as start" (4.1): to its left is where a line begins.
        const left_edge: Edge = if (!isAlongLines(container.writing_mode, axis)) first else if (beginsLast(container.writing_mode, .ltr, axis)) .last else .first;
        const edge: Edge = switch (asked.position) {
            .normal, .auto, .stretch, .start, .flex_start, .space_between => first,
            // Baselines are of what is beside one another ("fallback alignment", 4.2).
            .baseline => first,
            .last_baseline, .end, .flex_end => last,
            .center, .space_around, .space_evenly => .middle,
            .self_start => own_first,
            .self_end => if (own_first == .last) .first else .last,
            .left => left_edge,
            .right => if (!isAlongLines(container.writing_mode, axis)) first else if (left_edge == .first) .last else .first,
        };
        return .{
            .edge = edge,
            .fills = switch (asked.position) {
                .normal, .auto => .what_has_no_size,
                .stretch => .all,
                else => .nothing,
            },
            .overflow = if (asked.safe) .safe else if (asked.unsafe) .unsafe else .held,
            .from_last = from_last,
        };
    }

    /// The alignment of a box of `own` in `container`, between two insets.
    fn between(own: *const LayoutStyle, container: Room, axis: Axis) Alignment {
        return .of(askedOn(own, container, axis), own, container, axis);
    }

    pub fn askedOn(own: *const LayoutStyle, container: Room, axis: Axis) platform.LayoutAlign {
        return if (isAlongLines(container.writing_mode, axis)) own.justify_self else own.align_self;
    }

    /// Whether the size of `box` is what its insets leave where it is automatic: not one with a natural size, nor a table, unless it says `stretch`. The
    /// form controls that have a size of HTML's own are stretched (Chrome, Firefox, Safari), and so are the bars of a progress and a meter, whose sizes are those of
    /// HTML's style sheet, where a page says `auto`.
    fn isFilledBy(self: Alignment, tree: *const Tree, index: Index) bool {
        const box = tree.get(index);
        return switch (self.fills) {
            .nothing => false,
            .all => true,
            .what_has_no_size => switch (box.replaced) {
                .no => box.style.display.inner != .table and !holdsTable(tree, index),
                .text_input, .date_input, .checkbox, .radio, .range, .color, .file, .textarea, .select, .meter, .progress => true,
                .image, .video, .canvas, .iframe, .frame, .embed, .object, .svg, .audio, .image_input => false,
            },
        };
    }

    /// Where a margin box `size` long begins in a containing block `length` long, `low` and `high` being its insets, from that one's edge at the left or
    /// the top. `aligns`: neither of its margins is automatic. `ends`: from where to where what is in the containing block can be scrolled to
    /// (`scrollableTo`). `middle`: where the middle of its default anchor is, for `anchor-center`.
    fn beginsAt(self: Alignment, low: f64, high: f64, length: f64, size: f64, aligns: bool, ends: [2]f64, middle: ?f64) f64 {
        // One of `normal` is over-constrained there: the inset at the end of the containing block is ignored (CSS 2 10.3.7, 10.6.4).
        if (!aligns or self.fills == .what_has_no_size) return if (self.from_last) length - high - size else low;
        // 3.5.2: where the insets leave less than nothing, the one at the end gives.
        var from = low;
        var to = length - high;
        if (to < from) {
            if (self.from_last) from = to else to = from;
        }
        const free = to - from - size;
        const place = if (middle) |its| its - size / 2 else from + along(self.edge, free);
        // (CSS Anchor Positioning 1 4.2: "centered (insofar as possible) over the default anchor box".)
        if (middle != null and free >= 0 and self.overflow != .unsafe) return @min(@max(place, from), to - size);
        if (free >= 0 or self.overflow == .unsafe) return place;
        if (self.overflow == .safe) return if (self.from_last) to - size else from;
        // CSS Align 3 4.4.1.2: "align the alignment subject such that it fully covers the inset-modified containing block and is otherwise aligned as
        // specified to the extent possible without overflowing the overflow limit rect"; and what has no room there "start-align".
        const least = @min(from, ends[0]);
        const most = @max(to, ends[1]);
        if (size > most - least) return if (self.from_last) most - size else least;
        return @min(@max(place, least), most - size);
    }
};

pub const Axis = enum { across, down };

/// Whether the lines of a box go along `axis`.
pub fn isAlongLines(mode: LayoutStyle.WritingMode, axis: Axis) bool {
    return Turn.of(mode).crosses == (axis == .down);
}

/// Where a box that has no baseline stands on a line of the items of `container`, or of what is on it: at its lower edge, or in its middle where the lines go
/// by that (CSS Align 3 9.1, "synthesize baselines"; `LayoutStyle.letters`). `height` is that of the box.
pub fn edgeBaseline(tree: *const Tree, container: Index, height: f64) f64 {
    if (tree.get(container).style.letters != .along_lines) return height / 2;
    return if (tree.has_turned and tree.spaceOf(container).overIsLast()) 0 else height;
}

/// Where an item stands by its baseline among those that it shares one with (CSS Align 3 9): how far that is from its left border edge, or its top one.
pub const Stand = struct {
    at: f64,
    /// Its blocks go the other way than those of what it is in, so that its first line is beside the last one of any other: those that want the one stand
    /// with those that want the other (9.2, "compatible baseline alignment preferences").
    is_opposite: bool = false,
};

/// That of `item`, `size` large on `axis`, in `container`: `own` is its baseline (`Tree.baselineOf`), NaN for none. One without, or whose lines do not lie
/// along those of the others, has it made of its border box (9.1, "synthesize baselines"): in the middle where lines go by that, and else on the side under
/// them: how the letters of the container stand says which, and not those of the item (Chrome 160 and Firefox 162). (For one whose lines lie across the context "an
/// axis-compatible writing mode must be assumed": along the columns of a grid that is the page's horizontal one.)
pub fn standOf(tree: *const Tree, container: Index, item: Index, axis: Axis, own: f64, size: f64) Stand {
    const style = tree.get(item).style;
    const by_middle = tree.get(container).style.letters != .along_lines;
    const turn: Turn = .of(style.writing_mode);
    if (turn.crosses == (axis == .across)) {
        const is_opposite = if (axis == .across) turn.from_right else turn.from_below;
        if (!std.math.isNan(own)) return .{ .at = if (style_mod.isScrollContainer(style)) @min(@max(0, own), size) else own, .is_opposite = is_opposite };
        if (by_middle) return .{ .at = size / 2, .is_opposite = is_opposite };
        // (Of a control too, which has no turned box in it.)
        const over_is_last = turn.within(tree.spaceOf(item)).overIsLast();
        return .{ .at = if (is_opposite == over_is_last) size else 0, .is_opposite = is_opposite };
    }
    if (axis == .down) return .{ .at = edgeBaseline(tree, container, size) };
    if (by_middle) return .{ .at = size / 2 };
    // (Under vertical lines of the page is to their left, under horizontal ones below them.)
    const space = tree.spaceOf(container);
    return .{ .at = if (!space.crosses or space.from_below) 0 else size };
}

/// Whether a box begins at its right edge, or at its bottom one (CSS Writing Modes 4 6.4).
pub fn beginsLast(mode: LayoutStyle.WritingMode, direction: LayoutStyle.Direction, axis: Axis) bool {
    const turn: Turn = .of(mode);
    const is_far = if (axis == .across) turn.from_right else turn.from_below;
    return if (isAlongLines(mode, axis)) (direction == .rtl) != is_far else is_far;
}

/// Whether the insets of absolutely positioned box `index`, both of them given, make its height where that is automatic.
pub fn fillsDown(tree: *const Tree, viewport: platform.Size, index: Index) bool {
    const box = tree.get(index);
    return Alignment.between(box.style, roomOf(tree, viewport, index), .down).isFilledBy(tree, index);
}

/// Where positioned box `index` stands that has no inset on an axis, `static` being where it was met: the edges of the static-position rectangle that its
/// self-alignment names, and where they are.
fn standsIn(tree: *const Tree, index: Index, static: box_tree.Static) box_tree.Static {
    if (!static.aligns) return static;
    const box = tree.get(index);
    const container = tree.get(static.origin_box);
    const style = container.style;
    // What is asked of a line or a block, which are horizontal ones yet.
    var room: Room = .{ .x = static.x, .y = static.y, .width = static.width, .height = static.height, .direction = style.direction };
    var down = box.style.align_self;
    if (style.display.inner == .grid) {
        // "By default, the static-position rectangle of the child of a grid container corresponds to the content edges of the grid container. However, if
        // that grid container also establishes the box's actual containing block, then the grid area specified by the grid-placement properties" (3.5.3):
        // its padding box, where those say nothing (CSS Grid 1 9).
        const border = container.border();
        const is_turned = container.html_role == .turned;
        const its_box = if (is_turned) container.parent else static.origin_box;
        const is_held = holderOf(tree, index) == its_box;
        const own_pad: [4]f64 = if (is_held) tree.ownPaddings(its_box) else @splat(0);
        const pad = if (is_turned) tree.turnOf(static.origin_box).sidesIn(f64, own_pad) else own_pad;
        room = .{
            .x = -pad[left],
            .y = -pad[top],
            .width = container.width - border[left] - border[right] - container.padding[left] - container.padding[right] + pad[left] + pad[right],
            .height = container.height - border[top] - border[bottom] - container.padding[top] - container.padding[bottom] + pad[top] + pad[bottom],
            .direction = style.direction,
            .writing_mode = style.writing_mode,
        };
        if (is_held) grid.narrow(tree, static.origin_box, index, if (is_turned) &pad else &container.padding, &room);
        if (down.position == .auto) down = style.align_items;
    }
    var across = box.style.justify_self;
    if (across.position == .auto and static.width != 0) across = style.justify_items;
    var on_x: Alignment = .of(if (isAlongLines(room.writing_mode, .across)) across else down, box.style, room, .across);
    var on_y: Alignment = .of(if (isAlongLines(room.writing_mode, .down)) across else down, box.style, room, .down);
    if (if (style.display.inner == .grid) style.grid else null) |own| if (own.lanes != .none) {
        // (Where the first item would be placed: at the far end of lanes that are filled from there, and at the last track of those that begin with that.)
        const is_across = isAlongLines(room.writing_mode, .across);
        const along_lines, const along_blocks = if (is_across) .{ &on_x, &on_y } else .{ &on_y, &on_x };
        if (startsItself(across) and (if (own.lanes == .columns) own.track_reverse else own.fill_reverse)) along_lines.edge = opposite(along_lines.edge);
        if (startsItself(down) and (if (own.lanes == .columns) own.fill_reverse else own.track_reverse)) along_blocks.edge = opposite(along_blocks.edge);
    };
    var out = static;
    out.x_edge = on_x.edge;
    out.y_edge = on_y.edge;
    out.x = room.x + along(on_x.edge, room.width);
    out.y = room.y + along(on_y.edge, room.height);
    for (&out.safe, [2]*const Alignment{ &on_x, &on_y }, [2]f64{ room.width, room.height }) |*safe, alignment, length| {
        // (In a rectangle that is no room at all everything is unsafe: a block's own, between what is above it and what is below it. Chrome 160 and Firefox 162.)
        safe.* = if (alignment.overflow == .safe and length > 0) .{ .room = length, .edge = if (alignment.from_last) .last else .first } else null;
    }
    return out;
}

/// Whether nothing says where it stands, but the flow.
fn startsItself(asked: platform.LayoutAlign) bool {
    return switch (asked.position) {
        .normal, .auto, .stretch, .flex_start => true,
        else => false,
    };
}

fn opposite(edge: box_tree.Static.Edge) box_tree.Static.Edge {
    return switch (edge) {
        .first => .last,
        .middle => .middle,
        .last => .first,
    };
}

/// Where the `edge` of something `length` long is, from its left or its top one.
fn along(edge: box_tree.Static.Edge, length: f64) f64 {
    return switch (edge) {
        .first => 0,
        .middle => length / 2,
        .last => length,
    };
}

/// Which box is the containing block of positioned box `index`; none where it is the initial one or the viewport.
fn holderOf(tree: *const Tree, index: Index) Index {
    const placed_as = tree.get(index).out_of_flow;
    if (placed_as == .fixed or placed_as == .page) return box_tree.none;
    var above = tree.get(index).parent;
    while (above != box_tree.none) : (above = tree.get(above).parent) if (holds(tree.get(above), placed_as)) return above;
    return box_tree.none;
}

/// How far what is in the containing block `holder` can be scrolled to on `axis`, from its padding box's left or top edge, before it and after it: its own
/// edges, but that a scroll container goes on to the side that it is scrolled to (CSS Align 3 4.4.1.2, "extended to infinity").
fn scrollableTo(tree: *const Tree, holder: Index, from: Turn, axis: Axis, length: f64) [2]f64 {
    const endless = std.math.inf(f64);
    if (holder == box_tree.none or !fragments.isScrollContainer(tree, holder)) return .{ 0, length };
    const back = if (tree.has_turned) fragments.beginsAtEnd(tree, holder, from)[if (axis == .across) 0 else 1] else fragments.scrollsTo(if (axis == .across) .left else .up, tree, holder);
    return if (back) .{ -endless, length } else .{ 0, endless };
}

pub fn placePositioned(ctx: *Context, index: Index) Allocator.Error!void {
    // (Its anchors say its insets and its sizes first, and which of its fallbacks has room: anchors.zig.)
    if (ctx.tree.anchors.anchored.contains(index)) return anchors.putInPlace(ctx, index);
    return placeAsSaid(ctx, index);
}

/// `placePositioned` by the style that the box has.
pub fn placeAsSaid(ctx: *Context, index: Index) Allocator.Error!void {
    const tree = ctx.tree;
    const cb = roomOf(tree, ctx.viewport, index);
    const box = tree.get(index);
    const old = .{ box.x, box.y, box.width, box.height };
    const style = box.style;
    const inset_left = style_mod.resolve(style, style.inset[left], cb.width);
    const inset_right = style_mod.resolve(style, style.inset[right], cb.width);
    const inset_top = style_mod.resolve(style, style.inset[top], cb.height);
    const inset_bottom = style_mod.resolve(style, style.inset[bottom], cb.height);
    const across = inset_left != null and inset_right != null;
    const down = inset_top != null and inset_bottom != null;
    // The static position: where it was met in its parent's flow. (A copy: its
    // own layout records the positioned boxes in it, which may move the list.)
    // The top layer's are zero from its containing block, the window's (CSS Position 4 3.1).
    var static = tree.positioned.get(index).?;
    var origin: platform.Point = .{ .x = cb.x, .y = cb.y };
    if (style.top_layer) {
        const x_edge: box_tree.Static.Edge = if (beginsLast(cb.writing_mode, cb.direction, .across)) .last else .first;
        const y_edge: box_tree.Static.Edge = if (beginsLast(cb.writing_mode, cb.direction, .down)) .last else .first;
        static = .{ .origin_box = box_tree.none, .x = along(x_edge, cb.width), .y = along(y_edge, cb.height), .x_edge = x_edge, .y_edge = y_edge, .room = static.room, .filled = static.filled };
    } else {
        const from = tree.contentOrigin(static.origin_box);
        origin = .{ .x = from.x, .y = from.y };
    }
    // Moved with the relatively positioned inline boxes it was met in.
    var moved_with: platform.Point = .{};
    if (!style.top_layer) _ = tree.moveInFrame(index, &moved_with);
    const stands = standsIn(tree, index, static);
    const static_x = origin.x + moved_with.x + stands.x;
    const static_y = origin.y + moved_with.y + stands.y;

    // What its insets make of a size that is automatic (`Placing`): all that
    // they leave where both are given, unless the other size and an aspect
    // ratio make it; else the most that its contents may take, beside the one
    // inset or from the static position on.
    const on_x: Alignment = .between(style, cb, .across);
    const on_y: Alignment = .between(style, cb, .down);
    const leaves_width = cb.width - (inset_left orelse 0) - (inset_right orelse 0);
    const leaves_height = cb.height - (inset_top orelse 0) - (inset_bottom orelse 0);
    // (`stretch` does so whatever the ratio says, on each axis: Chrome, and WPT css-align/abspos/stretch-intrinsic-size-htb-htb.html.)
    var fills_width = across and on_x.isFilledBy(tree, index) and style.width.kind == .auto and
        (style.aspect_ratio <= 0 or on_x.fills == .all or style_mod.isAuto(style, style.height, cb.height));
    var fills_height = down and on_y.isFilledBy(tree, index) and style.height.kind == .auto;
    if (style.aspect_ratio <= 0) {} else if (crossesLines(style)) {
        // (The ratio goes from how long its lines are, and those go down.)
        fills_height = fills_height and (on_y.fills == .all or style_mod.isAuto(style, style.width, cb.width));
        fills_width = across and on_x.isFilledBy(tree, index) and style.width.kind == .auto and (on_x.fills == .all or !(fills_height or !style_mod.isAuto(style, style.height, cb.height)));
    } else fills_height = fills_height and (on_y.fills == .all or !(fills_width or !style_mod.isAuto(style, style.width, cb.width)));
    const from_static = inset_left == null and inset_right == null;
    // (In the middle of a flex container as much as there is to both sides.)
    const before_static = static_x - cb.x;
    const before_down = static_y - cb.y;
    const room_down = if (inset_top != null or inset_bottom != null) leaves_height else switch (stands.y_edge) {
        .first => cb.height - before_down,
        .middle => 2 * @min(before_down, cb.height - before_down),
        .last => before_down,
    };
    const beside = if (!from_static) leaves_width else @max(0, switch (stands.x_edge) {
        .first => cb.width - before_static,
        .middle => 2 * @min(before_static, cb.width - before_static),
        .last => before_static,
    });
    // (A table that stands out of what holds it has no more room for it than there is in that: Chrome 160 and Safari 27.3, css/css-tables/absolute-tables-008.tentative.html. CSS Tables 3 says nothing
    // of it, and Firefox 162 has it as wide as any other box there.)
    const room = if (box.part() == .table) @min(beside, cb.width) else beside;
    if (from_static and room != static.room) {
        // The layout cache does not know of it.
        tree.positioned.getPtr(index).?.room = room;
        box.flags.needs_layout = true;
    }
    // (Nor of what a height is stretched to, or lines go down in.)
    if (style_mod.stretchesDown(style) or crossesLines(style)) box.flags.needs_layout = true;
    // (Nor whether its insets make a size at all.)
    const filled: box_tree.Static.Filled = .{ .across = fills_width, .down = fills_height };
    if (filled != static.filled) {
        tree.positioned.getPtr(index).?.filled = filled;
        box.flags.needs_layout = true;
    }
    // (It may be in a container whose columns are filled now: columns.zig, `takePlaced`.)
    const before = .{ ctx.placing, ctx.known, ctx.beside, ctx.sides };
    defer ctx.placing, ctx.known, ctx.beside, ctx.sides = before;
    const sides_of = if (isAlongLines(cb.writing_mode, .across)) cb.width else cb.height;
    ctx.sides = .{ .box = index, .of = sides_of };
    // (The layout cache does not know of it.)
    if (sides_of != cb.width and style_mod.hasPercentSides(style)) box.flags.needs_layout = true;
    ctx.placing = .{
        .width = if (fills_width) leaves_width else null,
        .height = if (fills_height) leaves_height else null,
        .room = room,
        .room_down = room_down,
    };
    _ = try layoutBlockLevel(ctx, index, .{ .width = cb.width, .height = cb.height }, .shrink);
    const placed = tree.get(index);

    // Automatic margins take what is left between two insets: both of them
    // half of it each, but the start one none where there is less than
    // nothing along the lines. The insets leave no less than nothing (CSS
    // Position 3 3.5.2: the one at the end gives).
    const margins = style_mod.margins(style, sides_of);
    for (&placed.margin, margins) |*used, margin| used.* = margin orelse 0;
    if (across) {
        const rest = @max(0, leaves_width) - placed.width - placed.margin[left] - placed.margin[right];
        const start: usize, const end: usize = if (on_x.from_last) .{ right, left } else .{ left, right };
        if (margins[left] == null and margins[right] == null) {
            placed.margin[start] = if (isAlongLines(cb.writing_mode, .across)) @max(0, rest) / 2 else rest / 2;
            placed.margin[end] = rest - placed.margin[start];
        } else if (margins[left] == null) {
            placed.margin[left] = rest;
        } else if (margins[right] == null) {
            placed.margin[right] = rest;
        }
    }
    if (down) {
        const rest = @max(0, leaves_height) - placed.height - placed.margin[top] - placed.margin[bottom];
        const start: usize, const end: usize = if (on_y.from_last) .{ bottom, top } else .{ top, bottom };
        if (margins[top] == null and margins[bottom] == null) {
            placed.margin[start] = if (isAlongLines(cb.writing_mode, .down)) @max(0, rest) / 2 else rest / 2;
            placed.margin[end] = rest - placed.margin[start];
        } else if (margins[top] == null) {
            placed.margin[top] = rest;
        } else if (margins[bottom] == null) {
            placed.margin[bottom] = rest;
        }
    }
    // Between two insets its alignment says where it is, unless its margins took what was left.
    const holder = holderOf(tree, index);
    // (What has a `position-area` is kept in all of its containing block, not in that area: CSS Anchor Positioning 1 4.1.)
    const whole = if (tree.anchors.anchored.count() == 0) cb else wholeRoomOf(tree, ctx.viewport, index);
    const middle = if (tree.anchors.anchored.count() == 0) null else anchors.middleOf(tree, index);
    const x = if (across)
        cb.x + placed.margin[left] + on_x.beginsAt(inset_left.?, inset_right.?, cb.width, placed.margin[left] + placed.width + placed.margin[right], margins[left] != null and margins[right] != null, endsIn(whole.x - cb.x, scrollableTo(tree, holder, tree.spaceOf(index), .across, whole.width)), if (Alignment.askedOn(style, cb, .across).by_anchor) (if (middle) |its| its.x - cb.x else null) else null)
    else if (inset_left) |l|
        cb.x + l + placed.margin[left]
    else if (inset_right) |r|
        cb.x + cb.width - r - placed.width - placed.margin[right]
    else
        fromStatic(stands.x_edge, stands.safe[0], static_x, placed.margin[left], placed.width, placed.margin[right]);
    const y = if (down)
        cb.y + placed.margin[top] + on_y.beginsAt(inset_top.?, inset_bottom.?, cb.height, placed.margin[top] + placed.height + placed.margin[bottom], margins[top] != null and margins[bottom] != null, endsIn(whole.y - cb.y, scrollableTo(tree, holder, tree.spaceOf(index), .down, whole.height)), if (Alignment.askedOn(style, cb, .down).by_anchor) (if (middle) |its| its.y - cb.y else null) else null)
    else if (inset_top) |t|
        cb.y + t + placed.margin[top]
    else if (inset_bottom) |b|
        cb.y + cb.height - b - placed.height - placed.margin[bottom]
    else
        fromStatic(stands.y_edge, stands.safe[1], static_y, placed.margin[top], placed.height, placed.margin[bottom]);
    // Kept relative to its frame, as every box.
    const from = tree.flowOrigin(index);
    placed.x = x - from.x;
    placed.y = y - from.y;
    const moved = old[0] != placed.x or old[1] != placed.y or old[2] != placed.width or old[3] != placed.height;
    // A fixed box in it stands from the viewport still.
    if (moved) if (ctx.fresh) |fresh| fresh.note(index);
    if (moved or !placed.flags.overflow_valid) if (placed.parent != box_tree.none) tree.invalidateOverflow(placed.parent) else rootLaidOut(tree);
}

/// `ends`, of something that begins `at`.
fn endsIn(at: f64, ends: [2]f64) [2]f64 {
    return .{ at + ends[0], at + ends[1] };
}

/// Where a positioned box is on an axis on which it has no inset: `at` is the
/// `edge` of its margin box there. One that is `safe` stands at the edge that says where there is no room for it.
fn fromStatic(edge: box_tree.Static.Edge, safe: ?box_tree.Static.Start, at: f64, before: f64, size: f64, after: f64) f64 {
    if (safe) |start| if (before + size + after > start.room) return fromStatic(start.edge, null, at - along(edge, start.room) + along(start.edge, start.room), before, size, after);
    return switch (edge) {
        .first => at + before,
        .middle => at - (before + size + after) / 2 + before,
        .last => at - after - size,
    };
}

/// The font of a box's text: text_metrics' face for its style.
pub fn fontOf(style: *const LayoutStyle) text_metrics.Font {
    return text_metrics.Font.of(style);
}
