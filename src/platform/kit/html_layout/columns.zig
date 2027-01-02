//! Columns (CSS Multi-column Layout 1; CSS Fragmentation 3; GitHub #1372).
//!
//! WHAT IS IN A CONTAINER IS LAID OUT ONCE, as one column that is as high as all of it: so what
//! changed in it, and what may be kept, is asked of boxes that know nothing of columns, as
//! anywhere else. Then it is shared out here: `column_breaks.Runner` fills the real columns with it,
//! and the container is as high as that comes to (`layOut`, in its layout). When all of the page is
//! laid out, what stands behind such a break is moved to where the next column begins (`share`),
//! and before the next layout it is put back (`gather`), as a sticky box is.
//!
//! A box that is all in one column is moved, and what is in it with it. One that goes on in
//! another column has pieces (`Pieces`): its place and its size are those of the smallest
//! rectangle around them, which is what `getBoundingClientRect` says, and what is in it is moved
//! by itself.
//!
//! A container that is in a column of another one goes on in the next column of that with all of
//! its own again (`Filling.fold`): these are filled each time that the other's are. A positioned
//! box goes on where the box does that holds it, and the columns are as high as that asks for: it
//! is laid out before they are filled (`Filling.takePlaced`), and again when the page is.
//!
//! WebKit lays out one such column too (RenderMultiColumnFlow, a "flow thread"), makes the breaks
//! while it does, and sends every read through the columns. Blink and Gecko lay out each column
//! by itself, with a token that says where the one before it ended (ColumnLayoutAlgorithm,
//! nsColumnSetFrame), and the height of balanced ones by trying: which height, when to try a
//! larger one and by how much is here as in Blink (`balance`). Read for this, and nothing taken.
//! The one column is the choice here because of what a page changes: the boxes in a container are
//! laid out as any others are, a change of one of them leaves the rest as they are, and only where
//! they stand is found again. Laid out column by column all behind a change would be laid out anew.
//!
//! APPROXIMATIONS (docs/deviations.md): what stands beside a float is as wide as in the one
//! column, wherever a break has put the float; a container in more than two others is in one
//! column of these, whole; and the writing mode is horizontal, as everywhere in this layout.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const platform = @import("platform");
const dropping = @import("dropping");
const sorting = @import("sorting");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const style_mod = @import("style.zig");
const breaks = @import("column_breaks.zig");
const column_units = @import("column_units.zig");
const fragments_mod = @import("fragments.zig");
const Slice = @import("sheets.zig").Sheets.Slice;

const Allocator = std.mem.Allocator;
const Arena = @import("scratch_arena.zig").Arena;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;
const Point = platform.Point;
const Rect = platform.Rect;
const Place = column_units.Place;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

const inf = std.math.inf(f64);

/// "The minimum height of a column": one that is none would have none of what is in it.
const least_height = 1;

/// Whether a style makes a block container one of columns: `column-count`, `column-width` or `column-height` is
/// not `auto` (3.1, 3.2; css-multicol-2 4.6).
pub fn asksFor(style: *const LayoutStyle) callconv(hot) bool {
    return style.column_count != 0 or style.column_width == style.column_width or style.column_height == style.column_height;
}

/// Whether `box` lays out what is in it in columns: "a multi-column container" (2), a block
/// container whose style asks for them.
pub fn isContainer(box: *const Box) bool {
    if (!box_tree.StyleStore.Shared.around(box.style).rare.columns) return false;
    const style = box.style;
    if (box.kind != .block and box.kind != .atomic_inline) return false;
    if (box.replaced != .no) return false;
    switch (box.html_role) {
        .input_button, .ticked, .drawing, .frameset, .alternative, .list_box => return false,
        .other, .root, .body, .table, .cell, .column, .button, .word_break, .foreign_object, .fieldset, .legend, .option, .drawn_option, .option_group, .group_label, .turned, .formula, .space => {},
    }
    // (What is in the cell of an `mtable` is a formula, and no block container: MathML Core 3.5.3.)
    if (style.display.box == .internal) return style.display.internal == .table_cell and style.display.inner != .math or style.display.internal == .table_caption;
    return style.display.inner == .flow or style.display.inner == .flow_root;
}

/// How many columns a container has, how wide each is, and what is between two.
pub const Shape = struct {
    count: u32,
    width: f64,
    gap: f64,
    /// How wide the container's content box is, and whether its first column is the one at the
    /// right.
    room: f64,
    from_right: bool,

    /// "The pseudo-algorithm" (3.4) for a container whose content box is `room` wide.
    pub fn of(style: *const LayoutStyle, room: f64) Shape {
        const gap = @max(0, style_mod.resolve(style, style.column_gap, room) orelse 0);
        var count: u32 = @max(1, style.column_count);
        if (!std.math.isNan(style.column_width)) {
            // ("the UA must floor the column size to a UA-specified value to avoid division by
            // zero.")
            const fit = @floor((room + gap) / (@max(least_height, style.column_width) + gap));
            const most: u32 = @intFromFloat(std.math.clamp(fit, 1, std.math.maxInt(u16)));
            count = if (style.column_count == 0) most else @min(style.column_count, most);
        }
        const columns: f64 = @floatFromInt(count);
        return .{ .count = count, .width = @max(0, (room + gap) / columns - gap), .gap = gap, .room = room, .from_right = style.direction == .rtl };
    }

    /// Where column `index` begins, from the left of the content box.
    fn begins(self: *const Shape, index: u32) f64 {
        const n: f64 = @floatFromInt(index);
        // (As many as fill the box take all of it, to the last digit.)
        const along = if (self.width <= 0) n * self.gap else if (index + 1 == self.count) self.room - self.width else (self.room + self.gap) * n / @as(f64, @floatFromInt(self.count));
        return if (self.from_right) self.room - self.width - along else along;
    }

    /// Which of the first `count` columns `x` is in, or nearest to.
    fn at(self: *const Shape, x: f64, count: u32) u32 {
        const step = self.width + self.gap;
        if (step <= 0) return 0;
        const along = if (self.from_right) self.room - x else x;
        return @intFromFloat(std.math.clamp(@floor((along + self.gap / 2) / step), 0, @as(f64, @floatFromInt(count - 1))));
    }
};

/// Columns beside one another: all of a container's, or those between two boxes that stand
/// across.
pub const Row = struct {
    /// From the top of the container's content box, and how high each column is.
    y: f64 = 0,
    height: f64 = inf,
    /// How many have something in them.
    used: u32 = 1,
    /// How high the last ones may be for a positioned box that goes on in them, or in more beside them: those that are filled one after the other are only as
    /// high as their contents, in a column of another container.
    most: f64 = 0,
    /// Of a container that is in columns of another, and goes on in more of these than one: how high its own are in each, all of them again. `fold`: how
    /// many of the other's are before the one that this row begins in, from whose top `y` is then.
    folds: []const f64 = &.{},
    fold: u32 = 0,
    /// Where each line of columns begins if they wrap, and `folds` has how high it is: in how many columns of the container around behind the first, and how far
    /// down there. Of a line that is higher than those are, each part is one.
    tops: []const Top = &.{},
    /// How much of the last line is left below what is in it.
    rest: f64 = 0,

    pub const Top = struct { at: u32, y: f64 };

    /// How high it is, all of it one below the other.
    fn whole(self: *const Row) f64 {
        if (self.folds.len == 0) return self.height;
        var out: f64 = 0;
        for (self.folds) |height| out += height;
        return out;
    }
};

/// What a container's layout keeps for `share`.
pub const Kept = struct {
    shape: Shape,
    /// How high its content box is, where that is definite: a percentage of the height of a box across the columns is of that.
    height: ?f64,
    rows: []Row = &.{},
    /// Everything stands where the one column has it: there is no more than one, at the left, with room for all. `holds_placed`: but for a positioned box,
    /// it may be (`holdsPositioned`); null until that is asked.
    is_plain: bool = false,
    holds_placed: ?bool = null,
    /// What `share` does with what is in it, once that is known: until the container is laid out again, or a positioned box in it is elsewhere.
    moves: ?Moves = null,
    /// It is done.
    is_shared: bool = false,
    /// What its layout was told of what is in it: a container around it lays out its columns again.
    contents: Contents = .{ .height = 0 },
    /// How many others it is in, by which one in its own columns is parted there or not (`column_units.List.isNear`).
    around: u32 = 0,

    pub fn deinit(self: *Kept, allocator: Allocator) void {
        self.dropRows(allocator);
        self.dropMoves();
    }

    fn dropRows(self: *Kept, allocator: Allocator) void {
        for (self.rows) |*row| {
            allocator.free(row.folds);
            allocator.free(row.tops);
        }
        allocator.free(self.rows);
        self.rows = &.{};
    }

    fn dropMoves(self: *Kept) void {
        if (self.moves) |*moves| moves.deinit();
        self.moves = null;
    }

    /// The rows as they are on the page: `rows` has those of the container's own layout, which are parted anew in the columns of another one.
    pub fn rowsNow(self: *const Kept) []const Row {
        if (self.is_shared) if (self.moves.?.rows) |rows| return rows;
        return self.rows;
    }

    /// The gap before column `n` of a row, from the left of the content box.
    pub fn gapBefore(self: *const Kept, n: u32) [2]f64 {
        const shape = &self.shape;
        const x = shape.begins(n);
        return if (shape.from_right) .{ x + shape.width, x + shape.width + shape.gap } else .{ x - shape.gap, x };
    }

    /// The column that `x` is in, or nearest to: from the left of the container's content box, as
    /// `x` is.
    pub fn columnAt(self: *const Kept, x: f64) Reach {
        const shape = &self.shape;
        var used: u32 = 1;
        for (self.rows) |*row| used = @max(used, if (row.tops.len != 0) @min(row.used, shape.count) else row.used);
        const n = shape.at(x, used);
        const from = shape.begins(n) - shape.gap / 2;
        const is_first = n == 0;
        const is_last = n == used - 1;
        return .{
            .from = if (if (shape.from_right) is_last else is_first) -inf else from,
            .to = if (if (shape.from_right) is_first else is_last) inf else from + shape.width + shape.gap,
            .from_right = shape.from_right,
        };
    }
};

/// Positioned box `index` has other insets, and may stand where it did: whether it goes with the flow into the columns that it is in is another question then.
pub noinline fn forgetAround(tree: *Tree, index: Index) void {
    var at = tree.get(index).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) if (tree.columns.getPtr(at)) |kept| {
        invariant.assert(!kept.is_shared, @src());
        kept.dropMoves();
        kept.holds_placed = null;
    };
}

/// What is nearer to a column than to any other of its container: with half of the gaps beside it,
/// and with all that is beyond the first one and the last.
pub const Reach = struct {
    from: f64,
    to: f64,
    from_right: bool,

    /// Whether something begins there that goes from one edge to the other.
    pub fn has(self: *const Reach, left_edge: f64, right_edge: f64) bool {
        const x = if (self.from_right) right_edge else left_edge;
        return if (self.from_right) x > self.from and x <= self.to else x >= self.from and x < self.to;
    }

    pub fn moved(self: Reach, by: f64) Reach {
        return .{ .from = self.from + by, .to = self.to + by, .from_right = self.from_right };
    }
};

/// A line of a block container, from the top of its content box, with its baseline from its own
/// top (NaN where nothing is on it); and the block that it is the line of, for one in an inline box
/// (`inline.Line.block`).
pub const LineBox = struct { top: f64, bottom: f64, baseline: f64, block: Index = box_tree.none };

/// Where a box is that more than one column has something of.
pub const Pieces = struct {
    /// Its border box in each column, from the corner of the smallest rectangle around them. None: it is in one, and something in it is in another one.
    rects: []Rect,
    /// Of an inline box, which of the blocks in it each of them is around, from 1 on; 0 for one that is on a line (`Tree.block_rows`).
    blocks: []const u32 = &.{},
    /// How high it is, its pieces one below the other, and how wide.
    height: f64,
    width: f64,
    /// How far it can be scrolled: what is in it, one below the other too, as in Chrome 160 and Safari 27.3 (Firefox 162: in its first piece). Not
    /// known until it is asked for (`measure`, `Tree.reaches_known`): a transform moves that too, or `overflow`, and nothing is laid out for those.
    reach: platform.Size = .{},
};

/// What is moved for a container, and from where: so that all of it can be put back, and moved again when nothing in the container is another one.
pub const Moves = struct {
    arena: Arena,
    /// Those that stand elsewhere, and are as large as before.
    boxes: []const Moved = &.{},
    /// Those that have another size too: that of the smallest rectangle around their pieces.
    sizes: []const Sized = &.{},
    /// The text and the inline boxes on lines, and all of their fragments, one box after the other.
    runs: []const Run = &.{},
    fragments: []const Shift = &.{},
    pieces: []const InPieces = &.{},
    /// Where each line begins of a block container whose lines are in several columns, from its content box (page_text.zig).
    lines: []const Lines = &.{},
    /// `Tree.repeats`.
    repeats: []const Repeated = &.{},
    /// `Tree.content_ends` of the boxes in pieces, and `Tree.line_areas`.
    ends: []const End = &.{},
    areas: []const Sized = &.{},
    /// `Tree.content_shifts` of the boxes in pieces. What is in one stands at its top, whatever `align-content` says, or `vertical-align` of a cell: how
    /// much room there is beside it is known of none of its columns before all are filled. (Firefox 162 and Safari 27.3 the same with a block, Chrome 160 with a
    /// cell. In a block Chrome has what is in the first column in the middle of that, or at its end; in a cell Safari has it where the one column has it, and
    /// Firefox parts none.)
    shifts: []const Dropped = &.{},
    /// The positioned boxes in the container, and where they were: those may be elsewhere with nothing laid out in it, if one was placed since, or if the
    /// columns around have one elsewhere. `taken`: those that are where a box in it has them, whatever is done with what is around them in the containers in it.
    positioned: []const Stood = &.{},
    taken: []const Index = &.{},
    /// The containers in its columns, whose contents were moved with those of this one; and whether it is in none itself.
    inner: []const Index = &.{},
    is_alone: bool = true,
    /// Of a container in the columns of another: its rows as they are there (`Kept.rowsNow`).
    rows: ?[]const Row = null,
    /// Where the farthest column ends that something stands in, from the left of the container's content box: its left edge, if they go from right to left.
    farthest: f64 = 0,

    const Shift = struct { from: Point, to: Point };
    const Moved = struct { box: Index, by: Shift };
    const Sized = struct { box: Index, from: Rect, to: Rect };
    /// `count` fragments, or none: a line break.
    const Run = struct { box: Index, count: u32, from: Rect, to: Rect };
    const InPieces = struct { box: Index, own: Pieces };
    const Lines = struct { box: Index, places: []const Point };
    const Repeated = struct { box: Index, by: []const Point };
    const End = struct { box: Index, end: box_tree.ContentEnd };
    const Dropped = struct { box: Index, shift: f64 };
    const Stood = struct { box: Index, rect: Rect };

    pub fn deinit(self: *Moves) void {
        self.arena.deinit();
    }

    /// Whether everything in the container is where it was when they were made. (It was not laid out since, or they would be gone.)
    fn hold(self: *const Moves, tree: *const Tree) bool {
        for (self.positioned) |*one| if (!std.meta.eql(one.rect, rectOf(tree.get(one.box)))) return false;
        return true;
    }

    fn do(self: *const Moves, tree: *Tree, general: Allocator) Allocator.Error!void {
        try tree.pieces.ensureUnusedCapacity(general, self.pieces.len);
        try tree.line_places.ensureUnusedCapacity(general, self.lines.len);
        try tree.repeats.ensureUnusedCapacity(general, self.repeats.len);
        for (self.repeats) |*one| tree.repeats.putAssumeCapacity(one.box, one.by);
        for (self.pieces) |*one| tree.pieces.putAssumeCapacity(one.box, one.own);
        for (self.lines) |*one| tree.line_places.putAssumeCapacity(one.box, one.places);
        self.place(tree);
    }

    fn place(self: *const Moves, tree: *Tree) void {
        for (self.ends) |*one| _ = tree.content_ends.swapRemove(one.box);
        for (self.shifts) |*one| tree.dropContentShift(one.box);
        self.put(tree, true);
    }

    fn undo(self: *const Moves, tree: *Tree) void {
        self.put(tree, false);
        // (There was room for each before it was taken out.)
        for (self.ends) |*one| tree.content_ends.putAssumeCapacity(one.box, one.end);
        for (self.shifts) |*one| tree.putContentShift(one.box, one.shift);
    }

    /// Everything goes where it is `shared` out, or back.
    fn put(self: *const Moves, tree: *Tree, shared: bool) void {
        for (self.boxes) |*one| {
            const box = tree.get(one.box);
            const at = if (shared) one.by.to else one.by.from;
            box.x = at.x;
            box.y = at.y;
            tree.invalidateOverflow(box.parent);
        }
        for (self.sizes) |*one| {
            const box = tree.get(one.box);
            setRect(box, if (shared) one.to else one.from);
            tree.invalidateOverflow(box.parent);
            // (What a transform makes of it is of its size.)
            if (tree.moves) |moves| moves.forget(one.box);
        }
        if (tree.moves) |moves| moves.forgetPlaced(tree);
        var fragments = self.fragments;
        for (self.runs) |*run| {
            const box = tree.get(run.box);
            setRect(box, if (shared) run.to else run.from);
            for (tree.fragments.items[box.fragment_start..][0..run.count], fragments[0..run.count]) |*rect, *by| {
                const at = if (shared) by.to else by.from;
                rect.x = at.x;
                rect.y = at.y;
            }
            fragments = fragments[run.count..];
        }
        for (self.areas) |*one| if (tree.line_areas.getPtr(one.box)) |area| {
            area.* = if (shared) one.to else one.from;
        };
    }
};

fn rectOf(box: *const Box) Rect {
    return .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
}

fn setRect(box: *Box, rect: Rect) void {
    box.x = rect.x;
    box.y = rect.y;
    box.width = rect.width;
    box.height = rect.height;
    box.flags.overflow_valid = false;
}

// ----------------------------------------------------------------------------
// How high a container is
// ----------------------------------------------------------------------------

/// Box `index`, whose style asks for columns, is laid out, and its content box is `room` wide:
/// how wide its contents are laid out, which is one column's if it is a container. `height`: `Kept.height`.
pub noinline fn begin(tree: *Tree, general: Allocator, index: Index, room: f64, height: ?f64) Allocator.Error!f64 {
    const box = tree.get(index);
    if (!isContainer(box)) return room;
    invariant.assert(tree.has_columns, @src());
    const shape: Shape = .of(box.style, room);
    try tree.columns.put(general, index, .{ .shape = shape, .height = height, .around = countAround(tree, index) });
    // A box that stands across them is as wide as all, and may be so high as a part of the container is: the boxes between would not ask it again, for whom
    // the columns are as before.
    for (tree.across.keys(), tree.across.values()) |spanner, around| if (around == index) {
        var at = spanner;
        while (at != index and at != box_tree.none) : (at = tree.get(at).parent) tree.mark(at);
    };
    return shape.width;
}

/// What a container is laid out by.
pub const Contents = struct {
    /// How far down its contents reach in one column, the margins at their end with them.
    height: f64,
    /// How high its content box may be by its style, if that says it; and whether that is its
    /// height, and not the largest one.
    limit: ?f64 = null,
    definite: bool = false,
    /// The baseline that it is asked for.
    asked: box_tree.AskedBaseline = .first,
};

/// How high its content box is by its contents, and where the baseline is, from its top.
pub const Outcome = struct { height: f64, baseline: ?f64 };

/// The contents of container `index` were laid out in one column of the shape that `begin` has
/// kept: they are shared out.
pub noinline fn layOut(ctx: *block.Context, scratch: Allocator, index: Index, contents: Contents) Allocator.Error!Outcome {
    var filling: Filling = undefined;
    try filling.init(ctx.tree, scratch, index, .{ .counts_placed = true }, ctx);
    const height = try filling.all(&contents, null);
    ctx.tree.column_work += filling.work;
    try filling.commit(ctx.allocator, &contents);
    var baseline: Baseline = .{ .filling = &filling, .asked = contents.asked };
    baseline.ofFlow(0);
    return .{ .height = height, .baseline = baseline.found };
}

/// The container around box `index`, if it is in one.
pub fn containerAround(tree: *const Tree, index: Index) Index {
    var at = tree.get(index).parent;
    while (at != box_tree.none and !tree.columns.contains(at)) at = tree.get(at).parent;
    return at;
}

/// How many containers box `index` is in. (By their styles: one may be laid out before those around it.)
pub fn countAround(tree: *const Tree, index: Index) u32 {
    var out: u32 = 0;
    var at = tree.get(index).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) out += @intFromBool(isContainer(tree.get(at)));
    return out;
}

/// The columns of a container, filled with what is in it, one row after the other.
pub const Filling = struct {
    tree: *Tree,
    index: Index,
    shape: Shape,
    list: column_units.List,
    runner: breaks.Runner,
    rows: std.ArrayList(Row),
    /// How high all of them are.
    height: f64 = 0,
    /// The containers in its columns.
    inner: []Filling = &.{},
    /// How often a unit was looked at, of the container around all others (`breaks.Runner.work`).
    work: u64 = 0,
    /// The highest of what is not to be parted, in all of its rows.
    tallest: f64 = 0,
    /// Of a container in a column of another: who fills those, and where this one begins (`fold`); in how many of them it goes on, and `Folded`.
    around: ?*const breaks.Runner = null,
    here: Place = .{},
    frames: [2]f64 = .{ 0, 0 },
    at_fold: u32 = 0,
    lack: f64 = inf,
    is_empty: bool = false,
    /// `Folded.low` and `Folded.placed_low`.
    low: Place = .{ .row = column_units.across },
    placed_low: Place = .{ .row = column_units.across },
    first_lack: f64 = 0,
    placed_asks: breaks.Runner.Tally = .{},
    appeal: column_units.Appeal = .perfect,
    /// And where what of it is in each of them begins, from the corner of its content box.
    corners: []const Point = &.{},
    /// The positioned boxes that were met in its columns and that a box in these holds; and how many columns of the row that is filled now have something
    /// else in them.
    placed: std.ArrayList(Placed) = .empty,
    used: u32 = 1,
    /// The same of those that were met in the columns of a container in these (`takeInside`), by their boxes; and how many of the list's own were looked at.
    inside: std.AutoArrayHashMapUnmanaged(Index, Placed) = .empty,
    taken: usize = 0,
    /// Of a container in a column of another: the positioned boxes that a box holds which stands across its columns, `across`, or that is in one which does (`noteAcross`).
    placed_across: std.AutoArrayHashMapUnmanaged(Index, struct { across: Index, own: Placed }) = .empty,
    /// The unit that each box begins with, and that where each positioned box was met, of the first `known` units.
    begun: std.AutoArrayHashMapUnmanaged(Index, u32) = .empty,
    met: std.AutoArrayHashMapUnmanaged(Index, u32) = .empty,
    known: u32 = 0,
    /// All of its columns, one after the other (`stitch`).
    columns: []const Place = &.{},
    /// Of columns that wrap.
    lines: ?Lines = null,

    /// A positioned box: what holds it, and the unit that this one begins with, or the nearest box around it that has one; its flow, the unit where it was
    /// met, or that of the container that it was met in, and how far down it is in the one column.
    const Placed = struct { box: Index, holder: Index, around: u32, flow: u32, met: u32, y: f64 };

    /// The lines of columns below one another (css-multicol-2 3, "multi-col row"): how high each is, whatever is in it, and how far the next one is below it; how
    /// much is left of the one that is being filled, which is less than nothing where a box across the columns has gone over its end; and whether something is
    /// in that.
    const Lines = struct {
        height: f64,
        gap: f64,
        rest: f64,
        begun: bool = false,

        /// Nobody says how high they are: each is as high as what is in it (`linesByBreaks`).
        fn areFree(self: *const Lines) bool {
            return self.height == inf;
        }

        /// Something `size` high is in the line.
        fn take(self: *Lines, size: f64) void {
            if (size == 0) return;
            self.rest -= size;
            self.begun = true;
            // "The row geometry will be maintained, and the spanner will overflow into the next row, crossing any row-gap."
            const step = self.height + self.gap;
            const beyond = -(self.rest + self.gap);
            if (step <= 0 or beyond < -column_units.tiny) return;
            self.rest += (@floor((beyond + column_units.tiny) / step) + 1) * step;
            self.begun = self.rest < self.height - column_units.tiny;
        }
    };

    /// The lines that the columns make, if they wrap: "the height of each column is defined by the column-height property" (3), or, where that says
    /// nothing, by how high the container is by its style, "thus honoring the 'wrap' value" (the open question in 4.4, and what Chrome 160 does). With
    /// neither each is as high as what is in it, and there is another one where breaks are asked for.
    fn linesFor(self: *const Filling, contents: *const Contents) ?Lines {
        const style = self.tree.get(self.index).style;
        if (!style.columns_wrap) return null;
        const height = if (!std.math.isNan(style.column_height)) style.column_height else contents.limit orelse inf;
        return .{ .height = height, .gap = @max(0, style_mod.resolve(style, style.row_gap, if (contents.definite) contents.limit.? else 0) orelse 0), .rest = height };
    }

    /// The next line of columns begins, below the gap or, if it has no room there, in the next column of the container around.
    fn nextLine(self: *Filling, y: *f64) void {
        const lines = &self.lines.?;
        var rest = lines.rest;
        while (y.* + rest > self.roomIn(self.at_fold) + column_units.tiny and self.at_fold < most_folds) {
            rest -= self.roomIn(self.at_fold) - y.*;
            self.at_fold += 1;
            y.* = 0;
        }
        y.* += rest + lines.gap;
        const more = y.* + lines.height - self.roomIn(self.at_fold);
        if (more > column_units.tiny and y.* > 0) {
            if (self.at_fold == 0) self.lack = @min(self.lack, more);
            self.at_fold += 1;
            y.* = 0;
        }
        lines.rest = lines.height;
        lines.begun = false;
    }

    /// Row `row` of a container whose columns wrap (`rowOf`): as many lines of columns as what is in it asks for. The last one is as high as the others and
    /// has its contents balanced, or is no higher than those before a box across the columns: "the columns before the spanning element are balanced
    /// and shortened to fit their content".
    fn linesOf(self: *Filling, row: u32, first: u32, last: u32, from: f64, y: f64) Allocator.Error!Row {
        const runner = &self.runner;
        const scratch = self.list.scratch;
        const per = self.shape.count;
        const count = self.list.flows.items[0].breaks.items.len;
        const begun_at = self.at_fold;
        var heights: std.ArrayList(f64) = .empty;
        var tops: std.ArrayList(Row.Top) = .empty;
        // What is left of its line where each begins.
        var rests: std.ArrayList(f64) = .empty;
        var at = y;
        while (true) {
            const asked = if (heights.items.len == 0) 1 else (runner.used + per - 1) / per;
            if (heights.items.len != 0 and (asked <= heights.items.len or heights.items.len >= most_folds)) break;
            while (heights.items.len < @min(asked, most_folds)) {
                const lines = &self.lines.?;
                if (heights.items.len != 0) {
                    if (lines.rest > column_units.tiny) {
                        self.at_fold += 1;
                        at = 0;
                    } else self.nextLine(&at);
                }
                const room = self.roomIn(self.at_fold) - at;
                const height = @min(lines.rest, @max(least_height, room));
                if (lines.rest > room + column_units.tiny and self.at_fold == 0) self.lack = @min(self.lack, lines.rest - room);
                try tops.append(scratch, .{ .at = self.at_fold, .y = at });
                try heights.append(scratch, @max(least_height, height));
                try rests.append(scratch, lines.rest);
                at += height;
                lines.rest -= height;
                lines.begun = true;
            }
            runner.folds = heights.items;
            _ = try self.fillRow(row, first, last, heights.items[0], from, count);
            if (runner.isSpent()) break;
        }
        self.tallest = @max(self.tallest, runner.tallest);
        // (What is left of one line was all that was known of those that came first.)
        const n = @min(heights.items.len, (runner.used + per - 1) / per) - 1;
        heights.shrinkRetainingCapacity(n + 1);
        tops.shrinkRetainingCapacity(n + 1);
        runner.folds = heights.items;
        const balances = self.balancesLast(last);
        if (balances) {
            // What is in a line whose columns all end where a break is asked for is as high as the highest of them.
            for (heights.items[0..n], 0..) |*own, k| {
                if (self.endsByBreaks(row, count, k * per)) own.* = @min(own.*, @max(least_height, longest(runner.filled.items[k * per ..][0..per])));
            }
            try self.balanceLast(row, first, last, from, count, heights.items);
        }
        // (The first one has no room below what is above the container.)
        if (self.around != null and begun_at == 0 and y <= column_units.tiny and tops.items[0].at == 0 and rests.items[0] > self.roomIn(0) + column_units.tiny) self.appeal = .last_resort;
        self.at_fold = tops.items[n].at;
        self.lines.?.rest = rests.items[n];
        return .{ .height = heights.items[0], .used = runner.used, .most = if (balances) heights.items[n] else self.lines.?.height, .folds = heights.items, .tops = tops.items, .rest = rests.items[n] - heights.items[n] };
    }

    /// Whether the last line of columns of a row that ends before unit `last` has them about as high as one another.
    fn balancesLast(self: *const Filling, last: u32) bool {
        const is_asked = if (self.around) |outer| outer.measuring else false;
        return !self.tree.get(self.index).style.column_fill_auto or last != self.list.flows.items[0].last or is_asked;
    }

    /// The columns of the last of the lines in row `row`, which are `heights` high, are about as high as each other, and no higher than that says.
    fn balanceLast(self: *Filling, row: u32, first: u32, last: u32, from: f64, count: usize, heights: []f64) Allocator.Error!void {
        const runner = &self.runner;
        const per = self.shape.count;
        const begins = (heights.len - 1) * per;
        const own = &heights[heights.len - 1];
        const most = own.*;
        // (What is between two breaks that are asked for is in one column without an end.)
        own.* = inf;
        _ = try self.fillRow(row, first, last, heights[0], from, count);
        own.* = @min(most, @max(least_height, evenly(runner.filled.items[@min(begins, runner.filled.items.len)..], per)));
        for (0..most_tries) |_| {
            _ = try self.fillRow(row, first, last, heights[0], from, count);
            if (own.* >= most or runner.isSpent() or (!runner.violatesIn(begins, begins + per) and runner.used <= begins + per)) break;
            const lacking = runner.lackingFrom(begins, per);
            own.* = if (lacking == inf) most else @min(most, own.* + lacking);
        }
    }

    /// Whether each column of the line that begins with column `begins` of row `row` ends where a break is asked for. `count`: of the breaks before the row.
    fn endsByBreaks(self: *const Filling, row: u32, count: usize, begins: usize) bool {
        const units = self.list.units.items;
        var found: usize = 0;
        for (self.list.flows.items[0].breaks.items[count..]) |*one| {
            if (one.to.row != row or one.to.column <= begins or one.to.column > begins + self.shape.count) continue;
            if (!units[one.unit].forced) return false;
            found += 1;
        }
        return found == self.shape.count;
    }

    /// Row `row` of a container whose columns wrap where nobody says how high they are (`rowOf`): "overflow columns create a new multicol row in the block
    /// direction" (4.4), and breaks that are asked for make such columns. Each line is as high as what is in it. One that has no room in the column of
    /// the container around this one is in the next one of those, and is not parted.
    fn linesByBreaks(self: *Filling, row: u32, first: u32, last: u32, from: f64, at: struct { y: f64, above: f64 }, ends: f64, contents: *const Contents) Allocator.Error!Row {
        const runner = &self.runner;
        const scratch = self.list.scratch;
        const per = self.shape.count;
        const count = self.list.flows.items[0].breaks.items.len;
        const measured = try self.fillRow(row, first, last, inf, from, count);
        if (runner.used <= per) {
            // (The breaks of what was measured, in columns without an end, are none of the row's.)
            self.list.flows.items[0].breaks.shrinkRetainingCapacity(count);
            return self.rowOf(row, first, last, from, .{ .y = at.y, .above = at.above }, ends, contents);
        }
        try runner.fill(measured.end.down(@max(0, ends - measured.y)));
        self.tallest = @max(self.tallest, runner.tallest);
        const heights = try scratch.alloc(f64, @min(most_folds, (runner.used + per - 1) / per));
        for (heights, 0..) |*height, n| height.* = @max(least_height, longest(runner.filled.items[@min(n * per, runner.filled.items.len)..@min((n + 1) * per, runner.filled.items.len)]));
        runner.folds = heights;
        const balances = self.balancesLast(last);
        if (balances) try self.balanceLast(row, first, last, from, count, heights) else _ = try self.fillRow(row, first, last, heights[0], from, count);
        const tops = try scratch.alloc(Row.Top, heights.len);
        var y = at.y;
        for (tops, heights) |*corner, height| {
            if (y > 0 and y + height > self.roomIn(self.at_fold) + column_units.tiny and self.at_fold < most_folds) {
                self.at_fold += 1;
                y = 0;
            }
            corner.* = .{ .at = self.at_fold, .y = y };
            y += height + self.lines.?.gap;
        }
        return .{ .height = heights[0], .used = runner.used, .most = heights[heights.len - 1], .folds = heights, .tops = tops };
    }

    /// `counts_placed`: its columns may be as high as the positioned boxes in them ask for. These have their places before, by `ctx` if this is its layout, or
    /// that of a container around it.
    /// `is_inner`: `List.is_inner`.
    fn init(self: *Filling, tree: *Tree, scratch: Allocator, index: Index, how: struct { counts_placed: bool = false, is_inner: bool = false }, ctx: ?*block.Context) Allocator.Error!void {
        self.* = .{ .tree = tree, .index = index, .shape = tree.columns.getPtr(index).?.shape, .list = try .of(tree, scratch, index, how.is_inner), .runner = undefined, .rows = .empty };
        if (how.counts_placed) try self.takePlaced(ctx);
        self.runner = try .of(&self.list);
        self.runner.per_fold = self.shape.count;
        self.runner.work = &self.work;
        try self.takeIn(ctx);
        if (how.counts_placed) try self.takeInside(ctx);
    }

    /// The containers that the list has since, too. (The positioned boxes in one of them have their places from its own layout, but for those in a box that
    /// stands across its columns: that is a row of its own there, and is parted with what is in it here alone.)
    fn takeIn(self: *Filling, ctx: ?*block.Context) Allocator.Error!void {
        const boxes = self.list.inner.items;
        const had = self.inner.len;
        if (had == boxes.len) return;
        const all_inner = try self.list.scratch.alloc(Filling, boxes.len);
        @memcpy(all_inner[0..had], self.inner);
        // (Each runner has its list beside it, which stays where it is.)
        for (all_inner[0..had]) |*inner| inner.runner.list = &inner.list;
        for (all_inner[had..], boxes[had..]) |*inner, box| try inner.init(self.tree, self.list.scratch, box, .{ .counts_placed = true, .is_inner = true }, ctx);
        self.inner = all_inner;
        self.runner.inner = all_inner;
        self.counts(self.runner.work);
    }

    /// The unit that the nearest box around box `index` in the container, or that itself, begins with that columns may part: `no_unit` for the container's
    /// own contents. None where that is in a box that is whole.
    fn unitAround(self: *Filling, index: Index) Allocator.Error!?u32 {
        const units = self.list.units.items;
        try self.learn();
        var at = index;
        while (at != self.index) : (at = self.tree.get(at).parent) if (self.begun.get(at)) |unit| return if (units[unit].kind == .begin) unit else null;
        return column_units.no_unit;
    }

    fn learn(self: *Filling) Allocator.Error!void {
        const units = self.list.units.items;
        while (self.known < units.len) : (self.known += 1) switch (units[self.known].kind) {
            .begin, .solid, .across => try self.begun.put(self.list.scratch, units[self.known].box, self.known),
            .met => try self.met.put(self.list.scratch, units[self.known].box, self.known),
            else => {},
        };
    }

    /// The unit of the box around box `index` that no column parts, if there is one.
    fn wholeAround(self: *const Filling, index: Index) ?u32 {
        const units = self.list.units.items;
        var at = self.tree.get(index).parent;
        while (at != self.index) : (at = self.tree.get(at).parent) if (self.begun.get(at)) |unit| return if (units[unit].kind == .solid) unit else null;
        return null;
    }

    /// Whether box `index` is in one that stands across the columns, which is in `holder`.
    fn isInAcross(self: *const Filling, index: Index, holder: Index) bool {
        var at = self.tree.get(index).parent;
        while (at != holder and at != self.index) : (at = self.tree.get(at).parent) if (self.list.isAcross(at)) return true;
        return false;
    }

    /// The box in the container that holds positioned box `index`, which is in it, if one does.
    fn holderIn(self: *const Filling, index: Index) ?Index {
        const holder = self.tree.containingBlock(index);
        if (holder == box_tree.none or holder == self.index) return null;
        var at = self.tree.get(index).parent;
        while (at != self.index) : (at = self.tree.get(at).parent) if (at == holder) return holder;
        return null;
    }

    /// Where the border box of box `index`, which is in the container, has its corner in the one column, from that of the container's content box: moved as
    /// relative positioning moves it, and what is around it.
    fn cornerIn(self: *const Filling, index: Index) Point {
        const tree = self.tree;
        const own = tree.get(index);
        var out: Point = .{ .x = own.x, .y = own.y };
        var at = tree.moveInFrame(index, &out);
        while (at != self.index) : (at = tree.moveInFrame(at, &out)) {
            const frame = tree.get(at);
            const border = frame.border();
            out.x += frame.x + border[left] + frame.padding[left];
            out.y += frame.y + border[top] + frame.padding[top] + tree.contentShift(at);
        }
        return out;
    }

    /// The same of positioned box `index`, which `holder` holds. (Relative positioning moves what is in a box when all of that is in its columns.)
    fn cornerOfPlaced(self: *const Filling, index: Index, holder: Index) Point {
        var out = self.cornerIn(index);
        var at = holder;
        while (at != self.index) : (at = self.tree.get(at).parent) {
            const by = self.tree.offsetOf(at);
            out = .{ .x = out.x - by.x, .y = out.y - by.y };
        }
        return out;
    }

    /// The positioned boxes that were met are flows of their own, those in one of them too. They have their places before the columns have theirs: what one of
    /// them is as high as may make these higher. (Blink lays them out with the contents once these are measured, and again
    /// for each height that is tried: ColumnLayoutAlgorithm::LayoutLine.)
    fn takePlaced(self: *Filling, ctx: ?*block.Context) Allocator.Error!void {
        while (self.taken < self.list.mets.items.len) : (self.taken += 1) {
            const met = self.list.mets.items[self.taken];
            const holder = self.holderIn(self.list.units.items[met].box) orelse continue;
            if (self.list.is_inner) try self.noteAcross(self.list.units.items[met].box, holder, met, ctx);
            if (try self.asPlaced(self.list.units.items[met].box, holder, met, ctx)) |one| try self.placed.append(self.list.scratch, one);
        }
    }

    /// Positioned box `index`, which `holder` holds, makes the columns of the container around this one as high as it asks for where the holder is in a box that stands across the columns here, or is that: it goes on in
    /// those of the other one, with that box (`putAcross`, `Moving.goesOnAcross`). None where that is whole.
    fn noteAcross(self: *Filling, index: Index, holder: Index, met: u32, ctx: ?*block.Context) Allocator.Error!void {
        var across = holder;
        while (across != self.index and !self.list.isAcross(across)) across = self.tree.get(across).parent;
        if (across == self.index or self.tree.anchors.anchored.contains(index)) return;
        const around = try self.unitAround(holder) orelse return;
        if (ctx) |one| try block.placePositioned(one, index);
        const corner = self.cornerOfPlaced(index, holder);
        const own: Placed = .{ .box = index, .holder = holder, .around = around, .flow = try self.list.putPositioned(index, corner), .met = met, .y = corner.y };
        try self.placed_across.put(self.list.scratch, index, .{ .across = across, .own = own });
    }

    /// How far down from its top what is in box `across` goes that is positioned there.
    fn reachOfPlaced(self: *const Filling, across: Index, from: f64) f64 {
        var out: f64 = 0;
        for (self.placed_across.values()) |*one| if (one.across == across) {
            out = @max(out, one.own.y - from + @max(self.tree.get(one.own.box).height, self.list.reachOf(one.own.flow)));
        };
        return out;
    }

    /// The positioned boxes in box `across`, which has its places in the columns of the container around this one, have theirs there. What sticks out of a column of that, or is not to be parted, asks it for higher ones.
    fn putAcross(self: *Filling, across: Index) Allocator.Error!void {
        const runner = &self.runner;
        for (self.placed_across.values()) |*one| if (one.across == across) {
            const own = &one.own;
            const begins = self.placeOf(own.box, own.holder, own.around, own.y);
            const rooms = try self.roomsFor(begins.column, self.tree.get(own.box).height);
            const end = try runner.runHeld(own.flow, begins, rooms, self.isMeasured());
            self.tallest = @max(self.tallest, runner.tallest);
            self.placed_asks = self.placed_asks.with(runner.placed);
            self.placed_low = self.placed_low.later(end);
        };
    }

    /// Whether the container around this one asks how high all of it is in columns without an end.
    fn isMeasured(self: *const Filling) bool {
        return if (self.around) |outer| outer.measuring else false;
    }

    /// The positioned boxes that were met in the columns of the containers in these, and that one of these containers holds, or a box around it: they go on in
    /// the columns of this one, which are as high as they ask for. (The others are taken by those.) What they have in them may be more of either kind.
    fn takeInside(self: *Filling, ctx: ?*block.Context) Allocator.Error!void {
        var n: usize = 0;
        while (n < self.inner.len) : (n += 1) {
            const had = self.inside.count();
            try self.takeMetIn(&self.inner[n], self.list.inner_units.items[n], ctx);
            if (self.inside.count() == had) continue;
            try self.takePlaced(ctx);
            try self.takeIn(ctx);
        }
        try self.runner.grow();
    }

    fn takeMetIn(self: *Filling, inner: *const Filling, unit: u32, ctx: ?*block.Context) Allocator.Error!void {
        for (inner.list.mets.items) |met| {
            const index = inner.list.units.items[met].box;
            const holder = self.holderIn(index) orelse continue;
            if (containerAround(self.tree, holder) != self.index) continue;
            if (try self.asPlaced(index, holder, unit, ctx)) |one| try self.inside.put(self.list.scratch, index, one);
        }
        for (inner.inner) |*further| try self.takeMetIn(further, unit, ctx);
    }

    /// Positioned box `index`, which `holder` holds, with a flow of its own; null of one that no column parts.
    fn asPlaced(self: *Filling, index: Index, holder: Index, met: u32, ctx: ?*block.Context) Allocator.Error!?Placed {
        const around = try self.unitAround(holder) orelse return null;
        if (self.isInAcross(index, holder)) return null;
        // APPROXIMATION: no column is higher for a box that is placed by an anchor, and none parts it: where that is nobody knows before all of the flow has its place (anchors.zig).
        if (self.tree.anchors.anchored.contains(index)) return null;
        if (ctx) |one| try block.placePositioned(one, index);
        const corner = self.cornerOfPlaced(index, holder);
        return .{ .box = index, .holder = holder, .around = around, .flow = try self.list.putPositioned(index, corner), .met = met, .y = corner.y };
    }

    /// The flow of positioned box `index`, if the columns were filled with it. (They are in the order in which they were met.)
    fn flowOfPlaced(self: *const Filling, index: Index) ?u32 {
        const met = self.met.get(index) orelse return if (self.inside.getPtr(index)) |one| one.flow else null;
        const placed = self.placed.items;
        var low: usize = 0;
        var high: usize = placed.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (placed[middle].met < met) low = middle + 1 else high = middle;
        }
        return if (low < placed.len and placed[low].met == met) placed[low].flow else null;
    }

    /// Where positioned box `index`, which is at `y` in the one column, was met in the columns of a container that is in one of these; and how far to the
    /// right of its own first one.
    fn metIn(self: *Filling, index: Index, y: f64) Allocator.Error!?struct { Place, f64 } {
        const around = containerAround(self.tree, index);
        for (self.inner, 0..) |*inner, n| if (inner.index == around) {
            try inner.learn();
            const met = inner.met.get(index) orelse return null;
            const place = inner.runner.places[met];
            const at, _, _ = inner.foldAt(place);
            const begins = self.runner.places[self.list.inner_units.items[n]];
            const top_of = self.list.units.items[self.list.inner_units.items[n]].top;
            const down = inner.absolute(place) + y - top_of - inner.list.units.items[met].top;
            return .{ .{ .row = begins.row, .column = begins.column + at, .y = down + if (at == 0) begins.y else 0 }, inner.leftOf(place) };
        };
        return null;
    }

    /// Where positioned box `index` begins, which is at `y` in the one column and which `holder` holds, whose unit is `around` (`unitAround`): from where it
    /// was met, or as far below the top of its holder, or above its end, as its insets say. That goes through the pieces of the holder, one below the other,
    /// with the room that is left at the end of each. The place may be above its column, or below it (`breaks.Runner.settled`).
    fn placeOf(self: *const Filling, index: Index, holder: Index, around: u32, y: f64) Place {
        const units = self.list.units.items;
        const inset = &self.tree.get(index).style.inset;
        const is_static = inset[top].kind == .auto and inset[bottom].kind == .auto;
        if (is_static) if (self.met.get(index)) |unit| return self.placeMet(unit, y);
        // (It was met in a box that is whole.)
        if (is_static) if (self.wholeAround(index)) |unit| return self.runner.places[unit].down(y - units[unit].top);
        // (The lines of a grid go where what is between them does.)
        if (self.isInArea(index, holder)) return self.placeIn(around, y);
        if (around != column_units.no_unit and units[around].box == holder) {
            if (inset[top].kind != .auto or self.isOfPage(holder)) return self.runner.places[around].down(y - units[around].top);
            return self.runner.ends[units[around].link].down(y - units[around].top - self.tree.get(holder).height);
        }
        const from = self.cornerOfPlaced(holder, holder).y;
        return self.placeIn(around, from).down(y - from);
    }

    /// Whether `holder` stands for the initial containing block, which is one sheet of paper high whatever is in it.
    fn isOfPage(self: *const Filling, holder: Index) bool {
        return self.list.is_paper and holder == self.tree.sheets.?.page;
    }

    /// Whether `holder` is a grid that says in which area of it positioned box `index` is placed.
    fn isInArea(self: *const Filling, index: Index, holder: Index) bool {
        return self.tree.get(holder).isGridContainer() and self.tree.get(index).style.placement != null;
    }

    /// Where a positioned box is, at `y` of the one column, that was met at unit `unit`. (A child of a flex or a grid container is where its alignment has it
    /// in all of that, as by an inset.)
    fn placeMet(self: *const Filling, unit: u32, y: f64) Place {
        const own = &self.list.units.items[unit];
        const from = if (own.how == .row) own.parent else unit;
        return self.runner.places[from].down(y - self.list.units.items[from].top);
    }

    /// Where `y` of the one column is, in the box that begins with unit `i`: in the flow that this is in. (`no_unit`: in all that is in the container.)
    fn placeIn(self: *const Filling, i: u32, y: f64) Place {
        const units = self.list.units.items;
        const is_box = i != column_units.no_unit;
        var out: Place = if (is_box) self.runner.places[i] else .{};
        var from = if (is_box) units[i].top else 0;
        for (self.list.flowOf(if (is_box) i else 0).breaks.items) |*one| {
            if (is_box and (one.unit <= i or one.unit > units[i].link)) continue;
            if (one.from > y + column_units.tiny) continue;
            out = one.to;
            from = one.from;
        }
        return out.down(y - from);
    }

    /// Row `row` is filled again (`breaks.Runner.fillRow`), and then the positioned boxes are put in it that were met there. With columns of a height only
    /// those whose holder ends there: before that nobody knows how high it is.
    fn fillRow(self: *Filling, row: u32, first: u32, last: u32, height: f64, from: f64, count: usize) Allocator.Error!breaks.Runner.Flowed {
        const runner = &self.runner;
        const out = try runner.fillRow(row, first, last, height, from, count);
        self.used = runner.used;
        for (self.placed.items) |*one| try self.putPlaced(one, row);
        for (self.inside.values()) |*one| try self.putPlaced(one, row);
        return out;
    }

    fn putPlaced(self: *Filling, one: *const Placed, row: u32) Allocator.Error!void {
        const runner = &self.runner;
        if (runner.places[one.met].row != row) return;
        const units = self.list.units.items;
        const has_unit = one.around != column_units.no_unit;
        const ends_here = !has_unit or runner.ends[units[one.around].link].row == row;
        if (!runner.measuring and !ends_here) return;
        const inset = &self.tree.get(one.box).style.inset;
        const met = if (inset[top].kind == .auto and inset[bottom].kind == .auto and units[one.met].kind == .columns) try self.metIn(one.box, one.y) else null;
        const here = if (met) |place|
            place[0]
        else if (ends_here or inset[top].kind != .auto) self.placeOf(one.box, one.holder, one.around, one.y) else if (inset[bottom].kind == .auto) runner.places[one.met] else return;
        // (Where a box across the columns has parted the holder it is as far below the top of what is here of that, and the columns are so much higher, in
        // Chrome 160 and Firefox 162. Safari 27.3 makes them no higher for it, and it goes on in the next one.)
        const is_apart = runner.measuring and inset[top].kind != .auto and (!ends_here or has_unit and runner.places[one.around].row != row);
        try runner.putPlaced(one.flow, one.around, if (is_apart) .{ .row = row, .y = one.y - units[one.around].top } else self.fromRow(here, row));
    }

    /// `place`, from the top of the first column of row `row`, which it may be above.
    fn fromRow(self: *const Filling, place: Place, row: u32) Place {
        var y = place.y;
        for (@min(place.row, row)..row) |n| {
            const own = &self.rows.items[n];
            for (if (n == place.row) @min(place.column, own.used) else 0..own.used) |column| y -= self.heightIn(own, @intCast(column));
        }
        return .{ .row = row, .column = if (place.row == row) place.column else 0, .y = y };
    }

    fn heightIn(self: *const Filling, row: *const Row, column: u32) f64 {
        if (self.list.is_paper) return self.tree.sheets.?.heightOf(column);
        const fold_of = column / self.shape.count;
        return if (fold_of + 1 >= row.folds.len) row.most else row.folds[fold_of];
    }

    /// All that is in this one is counted in `work`.
    fn counts(self: *Filling, work: *u64) void {
        self.runner.work = work;
        for (self.inner) |*inner| inner.counts(work);
    }

    /// How high the columns are for who asks the runner.
    const Seen = struct { height: f64, folds: []const f64, per_fold: u32, row: u32 };

    fn seen(self: *const Filling) Seen {
        return .{ .height = self.runner.height, .folds = self.runner.folds, .per_fold = self.runner.per_fold, .row = self.runner.row };
    }

    fn see(self: *Filling, those: Seen) void {
        self.runner.height, self.runner.folds, self.runner.per_fold, self.runner.row = .{ those.height, those.folds, those.per_fold, those.row };
    }

    /// Once all rows are filled the runner has the columns of the last one: those of row `row` from here on.
    fn seeRow(self: *Filling, row: u32) void {
        if (row >= self.rows.items.len) return;
        const own = &self.rows.items[row];
        self.see(.{ .height = own.height, .folds = own.folds, .per_fold = self.shape.count, .row = row });
    }

    fn setHeights(self: *Filling, row: u32, heights: []const f64) void {
        self.runner.row = row;
        self.runner.folds = heights;
        self.runner.per_fold = 1;
    }

    /// The columns down to row `last` are one after the other from here on, for the positioned boxes: from the last one of a row these go on in the first
    /// one of the next, and from the last of all in more of them, beside that. One with no height parts nothing. (There is one row at least: that of the box
    /// which holds them.)
    fn stitch(self: *Filling, last: u32) Allocator.Error!void {
        const scratch = self.list.scratch;
        const count = @min(@as(usize, last) + 1, self.rows.items.len);
        // (They are already: the rows are what they were.)
        if (self.columns.len != 0 and self.columns[self.columns.len - 1].row + 1 == count) return;
        var places: std.ArrayList(Place) = .empty;
        var heights: std.ArrayList(f64) = .empty;
        for (self.rows.items[0..count], 0..) |*row, n| for (0..row.used) |column| {
            const height = self.heightIn(row, @intCast(column));
            try places.append(scratch, .{ .row = @intCast(n), .column = @intCast(column) });
            try heights.append(scratch, if (height > column_units.tiny) height else inf);
        };
        self.columns = places.items;
        self.setHeights(column_units.stitched, heights.items);
    }

    /// `place`, in all columns one after the other; and the other way around.
    fn inAll(self: *const Filling, place: Place) Place {
        if (place.row == column_units.stitched or place.row >= self.rows.items.len) return place;
        var out: Place = .{ .row = column_units.stitched, .column = place.column, .y = place.y };
        for (self.rows.items[0..place.row]) |*row| out.column += row.used;
        return out;
    }

    fn inRow(self: *const Filling, place: Place) Place {
        if (place.row != column_units.stitched) return place;
        const last: u32 = @intCast(self.columns.len - 1);
        var out = self.columns[@min(place.column, last)];
        out.column += place.column -| last;
        out.y = place.y;
        return out;
    }

    /// In which column of the container around this one `place` is, counted from the one that this begins in; in which of its own there, and how far down that
    /// begins.
    fn foldAt(self: *const Filling, place: Place) struct { u32, u32, f64 } {
        if (place.row == column_units.across) return .{ place.column, 0, 0 };
        if (self.list.is_paper) return .{ 0, 0, @as(f64, @floatFromInt(place.column)) * self.tree.sheets.?.step() };
        if (place.row >= self.rows.items.len) return .{ self.at_fold, place.column, self.height };
        const row = &self.rows.items[place.row];
        if (row.folds.len == 0) return .{ row.fold, place.column, row.y };
        const wanted = place.column / self.shape.count;
        const n: u32 = @intCast(@min(wanted, row.folds.len - 1));
        if (row.tops.len == 0) return .{ row.fold + n, place.column - n * self.shape.count, if (n == 0) row.y else 0 };
        const lines = &self.lines.?;
        const more: f64 = @floatFromInt(wanted - n);
        return .{ row.tops[n].at, place.column - wanted * self.shape.count, row.tops[n].y + more * ((if (lines.areFree()) row.most else lines.height) + lines.gap) };
    }

    fn cornerOf(self: *const Filling, at: u32) Point {
        return if (at < self.corners.len) self.corners[at] else .{};
    }

    /// How far `place` is from the top of the content box. (What stands across is in no row, and
    /// behind the last such box there may be none.)
    fn absolute(self: *const Filling, any: Place) f64 {
        const place = self.inRow(any);
        const at, _, const down = self.foldAt(place);
        return self.cornerOf(at).y + down + place.y;
    }

    /// Where the column of `place` begins, from the left of the content box.
    fn leftOf(self: *const Filling, any: Place) f64 {
        const place = self.inRow(any);
        const at, const column, _ = self.foldAt(place);
        return self.cornerOf(at).x + if (place.row == column_units.across) 0 else self.shape.begins(column);
    }

    /// The columns are filled in those that `around` fills, the ones of the container around this one, from `here` on.
    /// `frames`: what of each of them is not this one's (`breaks.Runner.framesAround`).
    pub fn fold(self: *Filling, around: *const breaks.Runner, here: Place, frames: [2]f64) Allocator.Error!Folded {
        self.around = around;
        self.frames = frames;
        self.here = here;
        self.rows.clearRetainingCapacity();
        self.list.flows.items[0].breaks.clearRetainingCapacity();
        for (self.list.flows.items) |*own| own.end = .{};
        @memset(self.runner.taken, 0);
        const kept = self.tree.columns.getPtr(self.index).?;
        const y = try self.all(&kept.contents, null);
        return .{ .folds = self.at_fold, .y = y, .lack = self.lack, .appeal = if (self.is_empty) .last_resort else self.appeal, .low = self.low, .placed_low = self.placed_low, .placed_asks = self.placed_asks, .first_lack = self.first_lack };
    }

    /// How high all of them are: as high as `known` says, or for who does not know it yet by
    /// `contents`. Of a container in another's columns: how far down they are in the last of these.
    fn all(self: *Filling, contents: *const Contents, known: ?[]const Row) Allocator.Error!f64 {
        const units = self.list.units.items;
        const main = &self.list.flows.items[0];
        // Where the next row begins, from the top of the content box (of what of it is in that column), and in the one column; and how high those above are.
        var y: f64 = 0;
        var from: f64 = 0;
        var above: f64 = 0;
        self.at_fold = 0;
        self.lack = inf;
        self.placed_asks, self.first_lack = .{ .{}, 0 };
        self.is_empty = false;
        self.appeal = .perfect;
        self.low, self.placed_low = .{ .{ .row = column_units.across }, .{ .row = column_units.across } };
        self.tallest = 0;
        var is_below_across = false;
        var first = main.first;
        self.lines = self.linesFor(contents);
        while (true) {
            var last = first;
            while (last < main.last and units[last].kind != .across) last += 1;
            const across = if (last == main.last) box_tree.none else units[last].box;
            // (Between two boxes that stand across there may be nothing.)
            if (first != last) {
                // (Contents that end above the top of the box are none of its height, but all of them are shared out.)
                const ends = if (across != box_tree.none) units[last].top - self.tree.get(across).margin[top] else if (contents.height > 0) contents.height else @min(contents.height, units[last - 1].bottom);
                const row: u32 = @intCast(self.rows.items.len);
                const count = main.breaks.items.len;
                self.runner.folds, self.runner.higher = .{ &.{}, null };
                if (self.lines) |*lines| if (lines.begun and lines.rest <= column_units.tiny) self.nextLine(&y);
                const begins_in = self.at_fold;
                var own: Row = if (known) |rows| rows[row] else if (self.lines) |*lines| (if (lines.areFree()) try self.linesByBreaks(row, first, last, from, .{ .y = y, .above = above }, ends, contents) else try self.linesOf(row, first, last, from, y)) else try self.rowOf(row, first, last, from, .{ .y = y, .above = above }, ends, contents);
                own.y = y;
                own.fold = begins_in;
                if (known != null) {
                    self.runner.folds, self.runner.higher = .{ own.folds, if (own.folds.len > 1 and own.tops.len == 0) inf else null };
                    _ = try self.runner.fillRow(row, first, last, own.height, from, count);
                    own.used = self.runner.used;
                }
                try self.rows.append(self.list.scratch, own);
                above += own.whole();
                if (own.tops.len != 0) {
                    const lines = &self.lines.?;
                    const end = &own.tops[own.tops.len - 1];
                    self.at_fold = end.at;
                    y = end.y + own.folds[own.folds.len - 1];
                    if (!lines.areFree()) lines.rest = own.rest;
                    lines.begun = true;
                    // "Even if there's not enough content to fill a row", it is as high as the others.
                    if (across == box_tree.none) y = self.withRest(y, own.rest);
                } else if (own.folds.len == 0) y += own.height else {
                    self.at_fold += @intCast(own.folds.len - 1);
                    y = own.folds[own.folds.len - 1];
                }
                is_below_across = false;
            }
            self.height = y;
            // (A box across with a negative margin may end above the top of the first row, or above its own.)
            if (across == box_tree.none) return @max(0, self.wholeLine(y));
            if (first != last) self.runner.endRow(units[last].parent, self.runner.ends[last - 1]);
            const box = self.tree.get(across);
            // Its margins are one with nothing but those of another such box right above it. (The container may trim those at its own ends: `margin-trim`.)
            const trims = self.tree.get(self.index).style;
            const margin = if (last == main.first and trims.margin_trim_block_start) 0 else if (!is_below_across) box.margin[top] else units[last].top - units[last - 1].bottom;
            // One that has no room in what is left of a line begins the next one.
            if (self.lines) |*lines| {
                const takes = margin + box.height;
                if (lines.begun and takes != 0 and lines.rest < @max(column_units.tiny, takes - column_units.tiny)) self.nextLine(&y);
                lines.take(margin + box.height);
            }
            above += margin + box.height;
            const here: Place = .{ .row = column_units.across, .column = self.at_fold, .y = y + margin };
            self.runner.places[last] = here;
            // (What is in it may go over its end, and has its breaks too: beside what is below the box, which begins where that ends.)
            const link = units[last].link;
            const height = if (link == column_units.no_unit) box.height else @max(box.height, self.list.reachOf(link));
            const reach = @max(height, self.reachOfPlaced(across, units[last].top));
            if (link != column_units.no_unit and (self.isMeasured() or here.y + reach > self.roomIn(self.at_fold) + column_units.tiny)) {
                try self.partAcross(last, reach, y > 0);
                // (Without an end of a column no break says how far it goes.)
                if (self.isMeasured() and height > box.height) self.low = self.low.later(here.down(height));
                try self.putAcross(across);
            } else {
                y = here.y + box.height;
                // (What sticks out of it is in the columns of the container around this one, which are as high as that asks for.)
                if (height > box.height) self.low = self.low.later(here.down(height));
                if (reach > height) self.placed_low = self.placed_low.later(here.down(reach));
            }
            if (self.isParted(last)) {
                y = self.runner.ends[last].y;
                self.at_fold = self.runner.ends[last].column;
            } else self.runner.ends[last] = here;
            from = units[last].bottom;
            first = last + 1;
            is_below_across = true;
            if (first == main.last or units[first].kind != .across) {
                const below = if (first == main.last and trims.margin_trim_block_end) 0 else box.margin[bottom];
                y += below;
                if (self.lines) |*lines| lines.take(below);
                from += box.margin[bottom];
                above += below;
            }
            // (What goes on below it ends above it with its contents.)
            const ends = if (last == main.first) 0 else self.runner.ends[last - 1].y;
            if (first - 1 == last and main.breaks.items.len != 0 and main.breaks.items[main.breaks.items.len - 1].unit == last) {
                // (Nothing is between it and the one above.)
                main.breaks.items[main.breaks.items.len - 1].unit = first;
                main.breaks.items[main.breaks.items.len - 1].from = from;
            } else try main.breaks.append(self.list.scratch, .{ .unit = first, .bottom = ends + self.list.frames(units[last].parent)[1], .stops = ends, .to = .{ .row = @intCast(self.rows.items.len) }, .from = from });
        }
    }

    /// How far down the container goes that has nothing below `y`: columns that have a height are as high as that, and a line of them that a box
    /// across them ends in.
    fn wholeLine(self: *const Filling, y: f64) f64 {
        if (self.lines) |*lines| return if (!lines.areFree() and lines.begun and self.list.units.items[self.list.flows.items[0].last - 1].kind == .across) self.withRest(y, @max(0, lines.rest)) else y;
        const height = self.tree.get(self.index).style.column_height;
        return if (std.math.isNan(height) or self.rows.items.len == 0 or self.around != null) y else @max(y, height);
    }

    /// What ends at `y` in a line that has `rest` left: the container goes down to the end of that, but not over the end of a column of the container around it.
    /// (Less than nothing is left of one that is lower than what every column takes.)
    fn withRest(self: *const Filling, y: f64, rest: f64) f64 {
        return if (rest <= 0) y + rest else @max(y, @min(y + rest, self.roomIn(self.at_fold)));
    }

    /// Unit `i`, a box that stands across the columns and has no room in the one of the container around this one that it begins in, goes on in the next
    /// ones of that, or begins there. `height`: with what is in it. `has_above`: something is above it.
    fn partAcross(self: *Filling, i: u32, height: f64, has_above: bool) Allocator.Error!void {
        const runner = &self.runner;
        const unit = &self.list.units.items[i];
        const here = runner.places[i];
        const rooms = try self.roomsFor(here.column, height);
        const flow = &self.list.flows.items[unit.link];
        self.list.units.items[flow.first].appeal = if (has_above) .perfect else .last_resort;
        const stuck = runner.stuck.items.len;
        const out = try runner.runAcross(unit.link, here, rooms, self.around.?.endless -| self.here.column, self.isMeasured());
        // The first thing in it has no room, and nothing is above: all of it is better off in the next column of the other container.
        if (!has_above and here.column == 0) for (runner.stuck.items[stuck..]) |one| if (runner.places[one].column == 0 and runner.places[one].y <= here.y + column_units.tiny) {
            self.is_empty = true;
            self.lack = @min(self.lack, runner.ends[one].y - rooms[0]);
        };
        self.tallest = @max(self.tallest, runner.tallest);
        runner.places[i] = runner.places[flow.first];
        runner.ends[i] = out.end;
        self.low = self.low.later(runner.far[flow.first]);
        if (here.column == 0 and out.broke) {
            self.lack = @min(self.lack, out.lack);
            self.appeal = self.appeal.worst(out.appeal);
        }
    }

    /// How much room there is in each column of the container around this one that something may be in which is `height` high and begins in the one that is
    /// `at` behind the first.
    fn roomsFor(self: *const Filling, at: u32, height: f64) Allocator.Error![]const f64 {
        const least = @max(least_height, self.roomIn(at + 1));
        const rooms = try self.list.scratch.alloc(f64, at + 2 + @as(usize, @intFromFloat(@min(most_folds, @ceil(@max(0, height) / least)))));
        for (rooms, 0..) |*room, n| room.* = self.roomIn(@intCast(n));
        return rooms;
    }

    /// The unit of the box across the columns that box `index` is, or is in, if that is parted.
    fn partedAround(self: *const Filling, index: Index) ?u32 {
        if (!self.list.is_inner) return null;
        var at = index;
        while (at != self.index) : (at = self.tree.get(at).parent) if (self.list.isAcross(at)) {
            for (self.list.units.items, 0..) |*unit, i| if (unit.kind == .across and unit.box == at) return if (self.isParted(@intCast(i))) @intCast(i) else null;
        };
        return null;
    }

    /// Whether unit `i`, a box that stands across the columns, is in several of the container around this one, or in another than it would begin in.
    fn isParted(self: *const Filling, i: u32) bool {
        const link = self.list.units.items[i].link;
        return link != column_units.no_unit and self.list.flows.items[link].end.row == column_units.across;
    }

    /// How much room there is in the column of the container around this one that is `at` behind the one that it begins in.
    fn roomIn(self: *const Filling, at: u32) f64 {
        const around = self.around orelse return inf;
        return around.heightAt(.{ .row = self.here.row, .column = self.here.column + at }) - self.frames[1] - if (at == 0) self.here.y else self.frames[0];
    }

    /// Row `row`, which has units `first` to `last` in it, from `from` to `ends` in the one column: how high its columns are. It begins at `at.y`, below
    /// others that are `at.above` high together.
    fn rowOf(self: *Filling, row: u32, first: u32, last: u32, from: f64, at: struct { y: f64, above: f64 }, ends: f64, contents: *const Contents) Allocator.Error!Row {
        const runner = &self.runner;
        const count = self.list.flows.items[0].breaks.items.len;
        // Sheets of paper are filled one after the other, each as high as its page is.
        if (self.list.is_paper) {
            const sheets = self.tree.sheets.?;
            try sheets.open(0, .{ .name = try self.list.pageAt(first) }, true);
            const height = sheets.heightOf(0);
            runner.folds, runner.per_fold = .{ try self.list.scratch.dupe(f64, &.{height}), 1 };
            _ = try self.fillRow(row, first, last, height, from, count);
            return .{ .height = height, .used = self.used, .folds = runner.folds, .most = height };
        }
        // What it comes to in columns without an end: one, and one more for each break that is
        // asked for. (The margins at the end count, and do not go on in another column.)
        const measured = try self.fillRow(row, first, last, inf, from, count);
        try runner.fill(measured.end.down(@max(0, ends - measured.y)));
        const style = self.tree.get(self.index).style;
        const has_height = !std.math.isNan(style.column_height);
        const own = if (if (has_height) style.column_height else contents.limit) |most| @max(least_height, most - at.above) else inf;
        const definite = has_height or contents.definite;
        const around = self.roomIn(self.at_fold) - at.y;
        const room = @min(own, @max(least_height, around));
        // "Content that appears before the element is automatically balanced" (6.1). (And all of it while nobody knows how high the columns around these are,
        // which would be too high for what goes on in several of them.)
        const is_asked = if (self.around) |outer| outer.measuring else false;
        const fills = style.column_fill_auto and last == self.list.flows.items[0].last and !is_asked;
        const tallest = runner.tallest;
        self.tallest = @max(self.tallest, tallest);
        // (What has no room in a column here may have it in those that are in the next column of the other container.)
        const next_room = if (around != inf and self.lines == null and !is_asked) self.roomIn(self.at_fold + 1) else 0;
        runner.higher = if (next_room > around + column_units.tiny) @min(@max(least_height, next_room), @max(least_height, own - room)) else null;
        const height = if (fills) (if (definite) room else @min(room, longest(runner.filled.items))) else try self.balance(row, first, last, from, room, count);
        if (fills) _ = try self.fillRow(row, first, last, height, from, count);
        const per = self.shape.count;
        const alone: Row = .{ .height = height, .used = self.used, .most = if (fills and around != inf) room else height };
        if (around == inf) return alone;
        // What has no room here, or is parted where it should not be, may be better off in the next column of the other container.
        const wants_higher = runner.wants_higher and runner.higher != null and runner.higher.? > around + column_units.tiny;
        const goes_on = self.used > per or wants_higher;
        const has_none = goes_on and around <= column_units.tiny or runner.sticksOut(first, around);
        const appeal = runner.worstOf(per);
        const appeal_before = self.appeal;
        if (at.above == 0 and runner.higher != null) self.first_lack = runner.first_lack;
        if (goes_on or has_none or appeal != .perfect) {
            // (Where one thing that is higher than the room is all that there is, no column has ended for another.)
            const more = if (has_none) @max(0, tallest - around) else inf;
            self.lack = @min(self.lack, @min(more, runner.lackingFrom(0, per)));
        }
        self.is_empty = self.is_empty or (at.above == 0 and has_none);
        self.appeal = self.appeal.worst(appeal);
        if (!goes_on or own <= around + column_units.tiny) return alone;
        // It goes on in the next column of the other container, with all of its own again.
        var folds: std.ArrayList(f64) = .empty;
        try folds.append(self.list.scratch, room);
        var rests = own - room;
        var is_leaping = true;
        while (true) {
            const begins = folds.items.len * per;
            const next = self.roomIn(self.at_fold + @as(u32, @intCast(folds.items.len)));
            const most = @min(@max(least_height, next), @max(least_height, rests));
            try folds.append(self.list.scratch, inf);
            runner.folds, runner.higher = .{ folds.items, most };
            _ = try runner.fillRow(row, first, last, room, from, count);
            const own_height = &folds.items[folds.items.len - 1];
            const filled = runner.filled.items[@min(begins, runner.filled.items.len)..];
            // Those of many are full: as many as what is left would fill half of, or all of it where enough was tried, are counted at once.
            // (Things higher than their columns take fewer than that: then it is one after the other from the last that has something.)
            if (is_leaping and runner.used <= begins) {
                is_leaping = false;
                folds.shrinkRetainingCapacity(@max(1, (runner.used + per - 1) / per) - 1);
                if (folds.items.len == 0) try folds.append(self.list.scratch, room);
                rests = own;
                for (folds.items) |full| rests -= full;
                continue;
            }
            const more = evenly(filled, per) / most / @as(f64, if (runner.isSpent()) 1 else 2);
            if (is_leaping and more >= 2 and rests > next and folds.items.len < most_folds) {
                var leap: usize = @intFromFloat(@min(more, most_folds));
                own_height.* = most;
                rests -= most;
                while (leap > 1 and folds.items.len < most_folds - 1) : (leap -= 1) {
                    const after = self.roomIn(self.at_fold + @as(u32, @intCast(folds.items.len)));
                    if (rests <= after) break;
                    const full = @min(@max(least_height, after), @max(least_height, rests));
                    try folds.append(self.list.scratch, full);
                    rests -= full;
                }
                continue;
            }
            own_height.* = @min(most, if (fills) (if (definite) most else longest(filled)) else @max(runner.leapt, @min(tallest, runner.tallestFrom(first, last, begins)), evenly(filled, per)));
            for (0..most_tries) |_| {
                _ = try runner.fillRow(row, first, last, room, from, count);
                if (fills or own_height.* >= most or runner.isSpent() or (!runner.violatesIn(begins, begins + per) and runner.used <= begins + per)) break;
                const lacking = runner.lackingFrom(begins, per);
                if (lacking == inf) break;
                own_height.* = @min(most, own_height.* + lacking);
            }
            if (runner.used <= begins + per or rests <= next or folds.items.len >= most_folds) break;
            own_height.* = most;
            rests -= most;
        }
        runner.folds = folds.items;
        // (That was of the columns as they would be without the ones that are higher.)
        if (wants_higher) self.appeal = appeal_before.worst(runner.worstOf(per));
        const next = self.roomIn(self.at_fold + @as(u32, @intCast(folds.items.len)) - 1);
        return .{ .height = room, .used = runner.used, .folds = folds.items, .most = if (fills) @min(@max(least_height, next), @max(least_height, rests)) else folds.items[folds.items.len - 1] };
    }

    /// The columns of a row whose contents were measured just now are about as high as each other,
    /// and no higher than `room` (7.1).
    ///
    /// The first height that is tried is that at which what stands between two breaks that are
    /// asked for would fill its columns evenly, if it could be parted anywhere, and no less than
    /// the highest thing in it that cannot be parted. What does not fit then says how much it
    /// lacks, and the least of these is added until all of it is in as many columns as there are,
    /// and none ends where it should not (Blink's ColumnLayoutAlgorithm::
    /// ResolveColumnAutoBlockSize and LayoutRow, and WebKit's RenderMultiColumnSet::
    /// calculateBalancedHeight; Gecko halves the interval between two heights, and
    /// so finds a smaller one where a height is parted: 75 for 83). Few heights are tried so, and for
    /// lines and boxes that keep together the first that is enough is the least one. Where the breaks that are asked for take as many
    /// columns as there are, higher ones are no fewer, and the first height stands.
    fn balance(self: *Filling, row: u32, first: u32, last: u32, from: f64, room: f64, count: usize) Allocator.Error!f64 {
        const runner = &self.runner;
        const is_taken = self.used > 1 and self.used >= self.shape.count;
        // (Each column but one has a line less high than in the one, where they are trimmed.)
        const columns_count: f64 = @floatFromInt(self.shape.count);
        const trimmed = self.list.most_trimmed * (columns_count - 1) / columns_count;
        var height = @min(room, @max(runner.tallest, evenly(runner.filled.items, self.shape.count) - trimmed));
        var tries: usize = 0;
        while (true) : (tries += 1) {
            _ = try self.fillRow(row, first, last, height, from, count);
            if (is_taken or (!runner.violates() and runner.used <= self.shape.count)) return height;
            const lacking = runner.lacking(self.shape.count);
            if (height >= room or lacking == inf or tries == most_tries or runner.isSpent()) return height;
            height = @min(room, height + lacking);
        }
    }

    /// The rows are what its container keeps.
    fn commit(self: *Filling, general: Allocator, contents: *const Contents) Allocator.Error!void {
        const kept = self.tree.columns.getPtr(self.index).?;
        const rows = try general.alloc(Row, self.rows.items.len);
        var done: usize = 0;
        errdefer {
            for (rows[0..done]) |*row| {
                general.free(row.folds);
                general.free(row.tops);
            }
            general.free(rows);
        }
        for (rows, self.rows.items) |*row, *own| {
            row.* = own.*;
            row.folds = try general.dupe(f64, own.folds);
            errdefer general.free(row.folds);
            row.tops = try general.dupe(Row.Top, own.tops);
            done += 1;
        }
        kept.dropRows(general);
        kept.rows = rows;
        kept.contents = contents.*;
        kept.holds_placed = null;
        kept.is_plain = self.inner.len == 0 and (rows.len == 0 or (rows.len == 1 and rows[0].used == 1 and rows[0].folds.len == 0 and !kept.shape.from_right and rows[0].height >= contents.height - column_units.tiny));
        kept.dropMoves();
    }
};

/// What of a container is in columns of another: in how many more than the first, how far down it goes in the last of them, what that first one lacks for
/// all of it, and how good the place is where what is in it is parted there: the worst one where nothing has room. `low`: how far what is in a box across it
/// goes that goes over its end, in the columns of the other one; `placed_low`: the same of the positioned boxes that it holds,
/// for which the container has no piece there (Chrome 160 and Safari 27.3; it has one in Firefox 162), and
/// `placed_asks` what these ask of the columns (`breaks.Runner.placed`).
/// `first_lack`: what the first of them lacks for the first thing in it, which is not to be parted and that no other one would have more room for.
pub const Folded = struct { folds: u32, y: f64, lack: f64, appeal: column_units.Appeal, low: Place, placed_low: Place, placed_asks: breaks.Runner.Tally, first_lack: f64 };

/// How often a height is tried, and in how many columns of another a container may go on.
const most_tries = 200;
const most_folds = 1000;

fn longest(runs: []const f64) f64 {
    var out: f64 = 0;
    for (runs) |run| out = @max(out, run);
    return out;
}

/// How high the columns are if each of `runs` is parted evenly, the breaks that are left over
/// given to the longest one after the other.
fn evenly(runs: []const f64, count: u32) f64 {
    const out = longest(runs);
    // (Few have more than one: it is asked once for each column.)
    if (runs.len <= 1) return out / @as(f64, @floatFromInt(count));
    if (runs.len >= count) return out;
    // The least height at which all of them fit is that of one of them in so many parts: the one
    // for which there are enough columns. (For more parts they need more of these, or as many.)
    var least: f64 = out;
    for (runs) |run| {
        if (run <= 0) continue;
        var parts: u32 = @intFromFloat(@floor(run / least) + 1);
        if (!fitIn(runs, run / @as(f64, @floatFromInt(parts)), count)) continue;
        var most = count + 1;
        while (most - parts > 1) {
            const middle = parts + (most - parts) / 2;
            if (fitIn(runs, run / @as(f64, @floatFromInt(middle)), count)) parts = middle else most = middle;
        }
        least = run / @as(f64, @floatFromInt(parts));
    }
    return least;
}

/// Whether `count` columns that are `height` high are enough for `runs`.
fn fitIn(runs: []const f64, height: f64, count: u32) bool {
    var needed: f64 = 0;
    for (runs) |run| needed += @max(1, @ceil(run / height - column_units.tiny));
    return needed <= @as(f64, @floatFromInt(count));
}

/// The baseline of a container: the first one is the highest of those that its columns begin with,
/// and the last one the lowest of those that they end with: what stands beside it is on a line with
/// what is read first in it, or last. (Chrome 160 and Firefox 162 the same; Safari 27.3 has its
/// lower edge there.)
const Baseline = struct {
    filling: *Filling,
    asked: box_tree.AskedBaseline,
    found: ?f64 = null,

    fn ofFlow(self: *Baseline, id: u32) void {
        const list = &self.filling.list;
        const flow = &list.flows.items[id];
        var i = flow.first;
        while (i < flow.last) : (i += 1) {
            const unit = &list.units.items[i];
            switch (unit.kind) {
                .line => {
                    const lines = list.tree.line_boxes.get(unit.box).?;
                    const line = &lines[unit.count];
                    // (One of text has a baseline though it is no pixel high: `line-height: 0`.)
                    if (line.bottom > line.top or line.block == box_tree.none and !std.math.isNan(line.baseline)) self.hears(i, line.baseline);
                },
                .solid, .across => if (block.baselineGiven(list.tree, unit.box, self.asked)) |down| self.hears(i, down),
                .begin => if (list.tree.get(unit.box).isItemContainer() or list.tree.get(unit.box).part() == .table or list.tree.columns.contains(unit.box)) {
                    if (block.baselineGiven(list.tree, unit.box, self.asked)) |down| self.hears(i, down);
                    i = unit.link;
                },
                .beside => if (unit.how == .inside) self.ofFlow(unit.link),
                .end, .rest, .met, .below, .frame, .columns => {},
            }
        }
    }

    /// It is `down` below the top of unit `unit`.
    fn hears(self: *Baseline, unit: u32, down: f64) void {
        const y = self.filling.absolute(self.filling.runner.places[unit]) + down;
        const before = self.found orelse y;
        self.found = if (self.asked == .first) @min(before, y) else @max(before, y);
    }
};

/// The contents of `index` are as wide as `out` says, at the least and at the most, if they are in
/// one column: how wide it is, if it is a container. No text says it now: it is as an earlier draft
/// had it (CSS Sizing 3 of May 2016, "Intrinsic Sizes of Multi-column Containers"), and as
/// Chrome 160 and Safari 27.3 do. With a `column-width` the least width is of one column alone, and
/// no wider than that. (Firefox 162 the same, but the most is one column too then.)
pub noinline fn widen(tree: *const Tree, index: Index, out: *block.Intrinsic) void {
    if (!isContainer(tree.get(index))) return;
    const style = tree.get(index).style;
    const count: f64 = @floatFromInt(@max(1, style.column_count));
    const gaps = (count - 1) * @max(0, style_mod.resolve(style, style.column_gap, 0) orelse 0);
    if (std.math.isNan(style.column_width)) {
        out.min = out.min * count + gaps;
    } else {
        out.min = @min(out.min, style.column_width);
        out.max = @max(out.max, style.column_width);
    }
    out.max = out.max * count + gaps;
}

/// The container that `box` stands across, if it does: the nearest one, in whose block formatting
/// context it is, with nothing between them that would hold a fixed box (6.1). A foreignObject is in
/// that of no page: its drawing has it where it says itself.
pub fn spannedBy(tree: *const Tree, box: *const Box) Index {
    if (!box.style.column_span or !box.inFlow() or box.kind != .block or box.html_role == .foreign_object) return box_tree.none;
    var at = box.parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const around = tree.get(at);
        if (isContainer(around)) return if (tree.sheets != null and tree.sheets.?.container == at) box_tree.none else at;
        // (One in an inline box does too: it is a block of the container's, CSS 2 9.2.1.1.)
        if (around.kind != .block and around.kind != .anonymous_block and around.kind != .inline_box) return box_tree.none;
        // (One that stands across has a formatting context of its own; and where such a one does
        // not, there is no container around it, nor around this one.)
        if (around.style.column_span or around.holdsFixed() or block.establishesBfc(tree, around)) return box_tree.none;
    }
    return box_tree.none;
}

// ----------------------------------------------------------------------------
// Moving what is in them
// ----------------------------------------------------------------------------

/// What is moved, kept until all of it is known: each box by how much from where the one column
/// has it.
const Moving = struct {
    tree: *Tree,
    scratch: Allocator,
    container: Index,
    filling: *Filling,
    /// From the content box of the container.
    boxes: std.AutoArrayHashMapUnmanaged(Index, Move) = .empty,
    /// What stands on lines, and the block container whose they are, in whose coordinates it is; and
    /// how far each fragment of it goes, those of one box after the other, with the line that it is on.
    runs: std.ArrayList(struct { block: Index, box: Index, by: Point }) = .empty,
    fragments: std.ArrayList(struct { by: Point, place: Place, line: Index }) = .empty,
    /// On paper, of the lines that are looked at now: whether one is higher than what is left of its sheet.
    has_tall_line: bool = false,
    /// Whose lines are in several columns, and how far each was moved.
    lined: std.ArrayList(struct { block: column_units.Block, by: []const Point }) = .empty,
    /// The positioned boxes in the container, and those that a box in it has where it is (`Moves.taken`): with the last row of columns that each is in
    /// (`Filling.stitch`).
    placed: std.ArrayList(Moves.Stood) = .empty,
    taken: std.AutoArrayHashMapUnmanaged(Index, u32) = .empty,
    /// How far what is moved now goes to the right with where it was met; and how far down it stood by a shift that the box around it has no more
    /// (`droppedAround`).
    slide: Point = .{},
    /// `Moves.farthest`.
    farthest: f64 = 0,

    const Move = struct {
        by: Point,
        /// The rectangle around its pieces, for one that has some; and in which columns these are.
        size: ?platform.Size = null,
        pieces: []const Rect = &.{},
        places: []const Place = &.{},
    };

    /// How far what stands at `place` is from where the one column has it, at `y`.
    fn shiftOf(self: *Moving, place: Place, y: f64) Point {
        return .{ .x = self.leftOf(place) + self.slide.x, .y = self.filling.absolute(place) - y + self.slide.y };
    }

    /// The same of a box that has its place elsewhere, or stays where it was met: no column is there for it.
    fn whereMet(self: *const Moving, place: Place, y: f64) Point {
        return .{ .x = self.filling.leftOf(place) + self.slide.x, .y = self.filling.absolute(place) - y + self.slide.y };
    }

    /// Something stands in the column of `place`.
    fn leftOf(self: *Moving, place: Place) f64 {
        const shape = &self.filling.shape;
        const out = self.filling.leftOf(place);
        if (self.filling.list.is_paper) self.tree.sheets.?.uses(self.filling.inRow(place).column);
        if (place.row != column_units.across) self.farthest = if (shape.from_right) @min(self.farthest, out) else @max(self.farthest, out + shape.width);
        return out;
    }

    fn keep(self: *Moving, index: Index, by: Point) Allocator.Error!void {
        // (The first column is where the one is.)
        if (by.x == 0 and by.y == 0 and self.tree.get(index).parent == self.container) return;
        try self.boxes.put(self.scratch, index, .{ .by = by });
    }

    fn flow(self: *Moving, id: u32) Allocator.Error!void {
        const list = &self.filling.list;
        const runner = &self.filling.runner;
        const own = &list.flows.items[id];
        var i = own.first;
        while (i < own.last) : (i += 1) {
            const unit = &list.units.items[i];
            const place = runner.places[i];
            switch (unit.kind) {
                .begin => {
                    const end = runner.ends[unit.link];
                    // (One that is in one column may have another height there: its row is higher, or the margins at its end were cut off.)
                    const is_as_high = @abs(end.y - place.y - (list.units.items[unit.link].bottom - unit.top)) <= column_units.tiny;
                    if (place.isIn(end) and is_as_high and !runner.goesOn(i, place)) {
                        try self.keep(unit.box, self.shiftOf(place, unit.top));
                        if (list.is_paper and place.y < -column_units.tiny) try self.keepTall(unit.box, place, end);
                        // (What goes over the end of something in it may be on the next sheets.)
                        if (list.is_paper) for (list.units.items[i..unit.link], i..) |*one, k| if (one.kind == .solid) try self.keepTall(one.box, runner.places[k], runner.ends[k]);
                        i = unit.link;
                        continue;
                    }
                    try self.parted(own.breaks.items, i);
                    // (On the border of its first piece, which may begin further down than another one: the corner of the box is that of all of them.)
                    const legend = self.tree.legendOf(unit.box);
                    if (legend != box_tree.none) try self.boxes.put(self.scratch, legend, .{ .by = self.shiftOf(place, unit.top) });
                    if (self.tree.get(unit.box).part() == .table) try self.tracks(own.breaks.items, i);
                    if (unit.count != 0) try self.lines(&list.blocks.items[unit.count - 1]);
                },
                .solid => {
                    try self.keep(unit.box, self.shiftOf(place, unit.top));
                    if (list.is_paper) try self.keepTall(unit.box, place, runner.ends[i]);
                },
                // (From the left of the container's content box, whatever it is in there.)
                .across => {
                    const x = self.tree.get(unit.box).margin[left] - unit.x;
                    if (self.filling.isParted(i)) {
                        self.slide.x = x;
                        defer self.slide.x = 0;
                        try self.flow(unit.link);
                    } else try self.keep(unit.box, .{ .x = self.filling.leftOf(place) + x, .y = self.filling.absolute(place) - unit.top });
                },
                .beside => for (unit.link..unit.link + unit.count) |n| try self.flow(@intCast(n)),
                .line, .rest, .end, .met, .below, .frame, .columns => {},
            }
        }
    }

    /// The box that begins with unit `i` is in more than one column.
    fn parted(self: *Moving, all: []const column_units.Break, i: u32) Allocator.Error!void {
        const runner = &self.filling.runner;
        const units = self.filling.list.units.items;
        const unit = &units[i];
        const box = self.tree.get(unit.box);
        var rects: std.ArrayList(Rect) = .empty;
        var places: std.ArrayList(Place) = .empty;
        var here = runner.places[i];
        // (Those around it that have their borders in each column have them around its piece there.)
        const framesIn = breaks.Runner.framesIn;
        const before = self.filling.seen();
        defer self.filling.see(before);
        if (self.filling.list.repeats.count() != 0) self.filling.seeRow(here.row);
        // One that says how high it is, and has a box in it that stands across, is no higher for the columns above and below that.
        const rest = &units[unit.link - 1];
        var remains = if (rest.kind == .rest and rest.fills) box.height else inf;
        for (all) |*one| {
            if (one.unit <= i) continue;
            if (one.unit > unit.link) break;
            const more = runner.repeated(i);
            const piece = @min(remains, (if (self.endsAbove(i, one.unit)) one.stops else one.bottom - more[1] - framesIn(runner, unit.parent, here.column)[1] - self.filling.list.footroom(i)) - here.y);
            remains -= @max(0, piece);
            if (box.style.frames_each_piece) remains += unit.size() + units[unit.link].size();
            try rects.append(self.scratch, self.pieceAt(here, unit.x, box.width, piece));
            try places.append(self.scratch, here);
            // (What the box is in may have a header above that on paper, and the box itself one in it.)
            here = one.to.down(more[0] + framesIn(runner, unit.parent, one.to.column)[0] + self.filling.list.headroom(i));
        }
        try rects.append(self.scratch, self.pieceAt(here, unit.x, box.width, @min(remains, runner.ends[unit.link].y - here.y)));
        try places.append(self.scratch, here);
        // What is in it goes on where it has ended: it has a piece there that has no height.
        while (runner.goesOn(i, here)) {
            here = .{ .row = here.row, .column = here.column + 1 };
            try rects.append(self.scratch, self.pieceAt(here, unit.x, box.width, 0));
            try places.append(self.scratch, here);
        }
        for (self.filling.list.paper_repeats.items) |*one| if (one.table == i) try self.repeatRows(all, one);
        try self.keepPieces(unit.box, rects.items, places.items, .{ .x = unit.x, .y = unit.top });
    }

    /// Where the headers and the footers are that are said again in each column (`List.repeats`): from where each is itself.
    fn repeats(self: *Moving, out: *std.ArrayList(Moves.Repeated), general: Allocator) Allocator.Error!void {
        const runner = &self.filling.runner;
        const list = &self.filling.list;
        const units = list.units.items;
        for (list.repeats.keys(), list.repeats.values()) |table, *own| {
            const before = self.filling.seen();
            defer self.filling.see(before);
            self.filling.seeRow(runner.places[table].row);
            var seen: std.AutoArrayHashMapUnmanaged([2]u32, void) = .empty;
            // A break in one of its rows, or between two of them: the column behind it has the header, and that before it the footer.
            for (list.flows.items) |*own_flow| for (own_flow.breaks.items) |*one| {
                // (Behind the last thing of a flow there is a break too, and the unit there is of another flow, or none.)
                if (one.unit >= own_flow.last) continue;
                var child = one.unit;
                var at = units[child].parent;
                while (at != column_units.no_unit and at != table) : (at = units[at].parent) child = at;
                if (at == column_units.no_unit or !list.isOfRows(own, child)) continue;
                try seen.put(self.scratch, .{ one.to.row, one.to.column }, {});
            };
            for ([_]?u32{ own.head, own.foot }, 0..) |which, side| {
                const unit = which orelse continue;
                if (seen.count() == 0 or !runner.isRepeated(table, unit)) continue;
                const from = runner.places[unit];
                const by = try general.alloc(Point, seen.count());
                for (by, seen.keys()) |*to, key| {
                    var place: Place = .{ .row = key[0], .column = key[1] };
                    if (side == 1) place.column -= 1;
                    const more = runner.repeated(table);
                    const around_ = breaks.Runner.framesIn(runner, table, place.column);
                    place.y = if (side == 0) more[0] + around_[0] else runner.heightAt(place) - more[1] - around_[1] - own.below;
                    to.* = .{ .x = self.leftOf(place) - self.filling.leftOf(from), .y = self.filling.absolute(place) - self.filling.absolute(from) };
                }
                try out.append(self.scratch, .{ .box = units[unit].box, .by = by });
            }
        }
    }

    /// The header of a table is on each sheet that begins with some of what is behind it in the table, and its footer on each that ends with some of what is before it, right below that.
    /// Both within the borders and the paddings that are there on every sheet (`framesIn`).
    noinline fn repeatRows(self: *Moving, all: []const column_units.Break, one: *const column_units.List.Repeat) Allocator.Error!void {
        const filling = self.filling;
        const table = &filling.list.units.items[one.table];
        try filling.learn();
        for ([_]Index{ one.header, one.footer }, 0..) |box, which| if (box != box_tree.none) {
            const its = filling.absolute(filling.runner.places[filling.begun.get(box) orelse continue]);
            var here = filling.runner.places[one.table];
            for (all) |*own| {
                if (own.unit <= one.table or own.unit > table.link) continue;
                defer here = own.to;
                if (which == 0) {
                    if (own.unit <= one.last) continue;
                    const top_of: Place = .{ .row = own.to.row, .column = own.to.column, .y = filling.list.headroom(one.table) + breaks.Runner.framesIn(&filling.runner, one.table, own.to.column)[0] };
                    try self.tree.sheets.?.repeat(box, filling.absolute(top_of) - its);
                } else {
                    if (own.unit >= one.first) continue;
                    // (Between two rows the space above the footer is that between them. A row that goes on on the next sheet is as high as this one is, but for the footer's own room, in which that space is.)
                    const ends = @min(own.stops, filling.runner.heightAt(here) - filling.list.footroom(own.unit) - breaks.Runner.framesIn(&filling.runner, one.table, here.column)[1] + one.apart);
                    try self.tree.sheets.?.repeat(box, filling.absolute(.{ .row = here.row, .column = here.column, .y = ends }) - its);
                }
            }
        };
    }

    /// Whether the box that begins with unit `i` does not go on to the end of a column that ends above unit `next`: a group of rows between two of them, and
    /// a table that a caption is above or below.
    fn endsAbove(self: *const Moving, i: u32, next: u32) bool {
        const units = self.filling.list.units.items;
        if (units[next].parent != i) return false;
        return switch (self.tree.get(units[i].box).part()) {
            .row_group => true,
            .table => units[next].kind == .frame or self.tree.get(units[next].box).part() == .caption,
            else => false,
        };
    }

    /// The pieces of box `index`, which had its corner at `corner` in the one column.
    fn keepPieces(self: *Moving, index: Index, rects: []Rect, places: []const Place, corner: Point) Allocator.Error!void {
        const whole = aroundAreas(rects);
        for (rects) |*rect| {
            rect.x -= whole.x;
            rect.y -= whole.y;
        }
        try self.boxes.put(self.scratch, index, .{
            .by = .{ .x = whole.x - corner.x, .y = whole.y - corner.y + self.slide.y },
            .size = .{ .width = whole.width, .height = whole.height },
            .pieces = if (rects.len > 1) rects else &.{},
            .places = places,
        });
    }

    /// The boxes of columns of the table that begins with unit `i`, which is in more than one column of the container: each is as high as the rows are
    /// that are there.
    fn tracks(self: *Moving, all: []const column_units.Break, i: u32) Allocator.Error!void {
        const tree = self.tree;
        const units = self.filling.list.units.items;
        const table = tree.get(units[i].box);
        var it = tree.children(units[i].box);
        const has_columns = while (it.next()) |child| switch (tree.get(child).part()) {
            .column_group, .column => break true,
            else => {},
        } else false;
        if (!has_columns) return;
        var first: ?u32 = null;
        var last: u32 = i;
        var k = i + 1;
        while (k < units[i].link) : (k += 1) {
            const is_rows = switch (units[k].kind) {
                .begin => tree.get(units[k].box).part() != .caption,
                .beside => units[k].how == .row,
                else => continue,
            };
            const ends = if (units[k].kind == .begin) units[k].link else k;
            if (is_rows) {
                if (first == null) first = k;
                last = ends;
            }
            k = ends;
        }
        const from = first orelse return;
        const corner: Point = .{ .x = units[i].x + table.border()[left] + table.padding[left], .y = units[i].top + table.border()[top] + table.padding[top] };
        it = tree.children(units[i].box);
        while (it.next()) |child| {
            const part = tree.get(child).part();
            if (part != .column_group and part != .column) continue;
            try self.track(all, from, last, child, corner);
            var inner = tree.children(child);
            const x = corner.x + tree.get(child).x;
            const y = corner.y + tree.get(child).y;
            while (inner.next()) |column| try self.track(all, from, last, column, .{ .x = x, .y = y });
        }
    }

    /// Box of columns `index`, in what has its corner at `corner`: beside units `first` to `last`.
    fn track(self: *Moving, all: []const column_units.Break, first: u32, last: u32, index: Index, corner: Point) Allocator.Error!void {
        const runner = &self.filling.runner;
        const box = self.tree.get(index);
        const x = corner.x + box.x;
        var rects: std.ArrayList(Rect) = .empty;
        var here = runner.places[first];
        for (all) |*one| {
            if (one.unit <= first) continue;
            if (one.unit > last) break;
            const is_between = self.filling.list.units.items[one.unit].parent == self.filling.list.units.items[first].parent or self.endsAbove(self.filling.list.units.items[one.unit].parent, one.unit);
            try rects.append(self.scratch, self.pieceAt(here, x, box.width, (if (is_between) one.stops else one.bottom) - here.y));
            here = one.to;
        }
        try rects.append(self.scratch, self.pieceAt(here, x, box.width, runner.ends[last].y - here.y));
        try self.keepPieces(index, rects.items, &.{}, .{ .x = x, .y = corner.y + box.y });
    }

    fn pieceAt(self: *Moving, place: Place, x: f64, width: f64, height: f64) Rect {
        // (One that is a hair high has no area: the box is not as wide as two columns for it.)
        return .{ .x = self.leftOf(place) + x + self.slide.x, .y = self.filling.absolute(place), .width = width, .height = if (height > column_units.tiny) height else 0 };
    }

    /// What stands on the lines of a block container goes where they go.
    fn lines(self: *Moving, own: *const column_units.Block) Allocator.Error!void {
        if (own.lines.len == 0) return;
        const by = try self.scratch.alloc(Point, own.lines.len);
        for (by, own.units) |*shift, unit| shift.* = self.shiftOf(self.filling.runner.places[unit], self.filling.list.units.items[unit].top);
        try self.lined.append(self.scratch, .{ .block = own.*, .by = by });
        self.has_tall_line = self.filling.list.is_paper and for (own.units) |unit| {
            if (self.sheetsOfLine(unit)[0] != self.sheetsOfLine(unit)[1]) break true;
        } else false;
        var from: usize = 0;
        try self.onLines(own.box, own, by, &from);
    }

    /// The sheet that the line of unit `unit` begins on, and the one that it ends on.
    fn sheetsOfLine(self: *const Moving, unit: u32) [2]u32 {
        const runner = &self.filling.runner;
        return .{ self.filling.inRow(runner.places[unit]).column, self.filling.inRow(runner.ends[unit]).column };
    }

    /// What is in `index`, an inline box or the block container whose lines `own` has. `from`: the line that what was before it ended on.
    fn onLines(self: *Moving, index: Index, own: *const column_units.Block, by: []const Point, from: *usize) Allocator.Error!void {
        const tree = self.tree;
        const holder = own.box;
        const list = own.lines;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            switch (c.kind) {
                .text, .inline_box, .line_break => {
                    // (What is in the box begins on the line that this one does, and what is behind it on that where it ends.)
                    var next = from.*;
                    var last = next;
                    const rows: []const bool = if (c.flags.block_line) tree.block_rows.get(child).? else &.{};
                    var slices: std.ArrayList(Slice) = .empty;
                    for (tree.fragmentsOf(c), 0..) |rect, k| {
                        const is_block = k < rows.len and rows[k];
                        last = lineOf(list, rect.y + rect.height / 2, next, is_block);
                        if (k == 0) from.* = last;
                        // (One with no height is before the block's line, or behind it.)
                        try self.fragments.append(self.scratch, .{ .by = by[last], .place = self.filling.runner.places[own.units[last]], .line = if (rect.height > 0 and is_block) list[last].block else box_tree.none });
                        // (On a line that a block has to itself the box has one, and so it has on one with nothing on it.)
                        next = if (list[last].block != box_tree.none or isBare(&list[last])) @min(last + 1, list.len - 1) else last;
                        if (self.has_tall_line and !is_block) {
                            const on = self.sheetsOfLine(own.units[last]);
                            for (on[0]..on[1] + 1) |sheet| {
                                const own_slice: Slice = .{ .at = on[0], .sheet = @intCast(sheet) };
                                // (Those of the lines before on the same sheet are the last ones.)
                                var k_th = slices.items.len;
                                const is_known = while (k_th > 0 and slices.items[k_th - 1].at == on[0]) {
                                    k_th -= 1;
                                    if (slices.items[k_th].sheet == sheet) break true;
                                } else false;
                                if (!is_known) try slices.append(self.scratch, own_slice);
                            }
                        }
                    }
                    for (slices.items) |*slice| if (slice.at != slice.sheet) break try tree.sheets.?.keepLines(child, slices.items);
                    try self.runs.append(self.scratch, .{ .block = holder, .box = child, .by = by[lineAt(list, c.y + c.height / 2)] });
                    if (c.kind == .inline_box) try self.onLines(child, own, by, from);
                    from.* = @max(from.*, last);
                },
                .atomic_inline => if (c.inFlow()) {
                    const middle = c.y + c.height / 2;
                    const n = ofKind(list, lineAt(list, middle), 0, middle, false);
                    try self.keep(child, by[n]);
                    const runner = &self.filling.runner;
                    if (self.filling.list.is_paper) try self.keepTall(child, runner.places[own.units[n]], runner.ends[own.units[n]]);
                },
                .block, .anonymous_block => {},
            }
        }
    }

    /// Box `index`, which is not parted, is on more sheets of paper than one if it does not end where it begins, nor does what is in it.
    noinline fn keepTall(self: *Moving, index: Index, begins: Place, ends: Place) Allocator.Error!void {
        var first = self.filling.inRow(begins).column;
        var end = self.filling.inRow(ends);
        const more = if (fragments_mod.clipsAt(self.tree, index)[1] or fragments_mod.isScrollContainer(self.tree, index)) 0 else fragments_mod.extent(self.tree, index)[1] - self.tree.get(index).height;
        if (more > column_units.tiny) {
            end.y += more;
            // counted walk: a box is no higher than the page is allowed to be.
            while (end.y > self.filling.runner.heightAt(end) + column_units.tiny) end = .{ .row = end.row, .column = end.column + 1, .y = end.y - self.filling.runner.heightAt(end) };
        }
        const last = end.column;
        // (A margin of less than nothing behind a break that was asked for may have it over the top of its sheet: there it is on the one before.)
        const at = first;
        var above = begins.y;
        while (above < -column_units.tiny and first > 0) {
            first -= 1;
            above += self.filling.runner.heightAt(.{ .row = end.row, .column = first, .y = 0 });
        }
        if (first != last) try self.tree.sheets.?.keepTall(index, first, last, at);
    }

    /// The line that is at `y`, of those from `first` on that a block has to itself, or of the others: one with nothing on it may be right there, and others below it.
    fn lineOf(list: []const LineBox, y: f64, first: usize, of_block: bool) usize {
        var n = ofKind(list, @max(first, lineAt(list, y)), first, y, of_block);
        while (n > first and isBare(&list[n - 1]) and @abs(list[n - 1].top - y) <= column_units.tiny) n -= 1;
        return n;
    }

    /// Line `n`, or the nearest one to `y` that is of this kind: letters are higher than a line of `line-height: 0`, and their middle may be where a block is that comes next.
    fn ofKind(list: []const LineBox, n: usize, first: usize, y: f64, of_block: bool) usize {
        if ((list[n].block != box_tree.none) == of_block) return n;
        var before = n;
        const above: ?usize = while (before > first) {
            before -= 1;
            if ((list[before].block != box_tree.none) == of_block) break before;
        } else null;
        const below: ?usize = for (list[n..], n..) |*line, at| {
            if ((line.block != box_tree.none) == of_block) break at;
        } else null;
        const one = above orelse return below orelse n;
        const other = below orelse return one;
        return if (y - list[one].bottom <= list[other].top - y) one else other;
    }

    fn isBare(line: *const LineBox) bool {
        return line.bottom <= line.top;
    }

    /// The line that is at `y`: the first that ends below it.
    fn lineAt(list: []const LineBox, y: f64) usize {
        var low: usize = 0;
        var high: usize = list.len - 1;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (y < list[middle].bottom) high = middle else low = middle + 1;
        }
        return low;
    }

    /// The positioned boxes in the container. One that a box in the container holds goes on from column to column as that does ("absolutely-positioned boxes
    /// belonging to a containing block will fragment across fragmentainers in the same fragmentation flow as the containing block", CSS Fragmentation 3 5.5):
    /// from where it was met, or from what is of its holder at its height. One that the container holds, or something around that, stays, or goes with the
    /// place where it was met.
    fn positioned(self: *Moving) Allocator.Error!void {
        const tree = self.tree;
        if (tree.positioned.count() == 0) return;
        const filling = self.filling;
        // (One that is in another goes with that: the outer ones first.)
        const Ours = struct {
            box: Index,
            depth: u32,

            fn isOuter(_: void, one: @This(), other: @This()) bool {
                return one.depth < other.depth;
            }
        };
        var ours: std.ArrayList(Ours) = .empty;
        for (tree.positioned.keys()) |index| if (self.depthOf(index)) |depth| try ours.append(self.scratch, .{ .box = index, .depth = depth });
        if (ours.items.len > 1) {
            // (Of those that are as deep the first one in the document first, for what is put in the columns moves what comes after it: `Tree.positioned` has them as they came into it.)
            dropping.all(&ours);
            var at = tree.following(self.container, self.container);
            while (at != box_tree.none) : (at = tree.following(at, self.container)) if (tree.positioned.contains(at)) {
                try ours.append(self.scratch, .{ .box = at, .depth = self.depthOf(at).? });
            };
            sorting.stable(Ours, ours.items, {}, Ours.isOuter);
        }
        for (ours.items) |one| {
            const index = one.box;
            const holder = filling.holderIn(index);
            // (One that a box in a container in this one holds is where it is in that. But for one in a positioned box that was met there and goes on in these
            // columns.)
            if (holder) |own| if (containerAround(tree, own) != self.container) {
                const outer = self.positionedAround(own) orelse continue;
                if (!self.taken.contains(outer) or containerAround(tree, outer) != containerAround(tree, own)) continue;
            };
            try self.placed.append(self.scratch, .{ .box = index, .rect = rectOf(tree.get(index)) });
            if (self.isTaken(index)) {
                try self.boxes.put(self.scratch, index, .{ .by = .{} });
                continue;
            }
            if (holder) |own| {
                try self.taken.put(self.scratch, index, 0);
                if (filling.partedAround(own)) |across| if (try self.goesOnAcross(index, own, across)) continue;
                if (!filling.isInAcross(index, own) and self.isInFlow(own) and !self.isInTall(own)) if (try filling.unitAround(own)) |around_it| {
                    try self.goesOn(index, own, around_it);
                    continue;
                };
                // (What it is in went there as a whole.)
                try self.boxes.put(self.scratch, index, .{ .by = if (self.boxes.getPtr(own)) |move| move.by else self.around(own) });
                continue;
            }
            const style = tree.get(index).style;
            const by_top = style.inset[top].kind == .auto and style.inset[bottom].kind == .auto;
            const by_left = style.inset[left].kind == .auto and style.inset[right].kind == .auto;
            // (Those that were met in one that was put there since are known now.)
            try filling.learn();
            const static = if (filling.met.get(index)) |unit| where: {
                const own = &filling.list.units.items[unit];
                const y = if (by_top) filling.cornerIn(index).y - self.droppedAround(index) else own.top;
                if (own.how != .row) {
                    // (Its place is among all columns as the positioned box has them that it was met in: `goesOn`.)
                    if (self.positionedAround(tree.get(index).parent)) |outer| if (self.taken.get(outer)) |last| try filling.stitch(last);
                    break :where self.whereMet(filling.runner.places[unit], own.top);
                }
                try filling.stitch(filling.runner.places[unit].row);
                break :where self.whereMet(filling.runner.settled(filling.inAll(filling.placeMet(unit, y)), false), y);
            } else self.around(index);
            // (Where an inset says it, it stands where it stood: also in a container that begins further down now, for the one around that has kept its place.)
            try self.boxes.put(self.scratch, index, .{ .by = .{ .x = if (by_left) static.x else 0, .y = if (by_top) static.y else self.droppedAround(index) } });
        }
    }

    /// Whether box `index` is in the columns with all that is around it: a positioned box that no box in the container holds is whole.
    fn isInFlow(self: *const Moving, index: Index) bool {
        if (self.filling.rows.items.len == 0) return false;
        return if (self.positionedAround(index)) |at| self.taken.contains(at) else true;
    }

    /// Whether box `index` is one that is on several sheets of paper as it is, parted by none, or is in such a one: what it holds goes on there with it (sheets.zig `Copies`).
    fn isInTall(self: *const Moving, index: Index) bool {
        const sheets = self.tree.sheets orelse return false;
        return sheets.tallAround(self.tree, index) != null;
    }

    /// The nearest positioned box around box `index` in the container, or that itself.
    fn positionedAround(self: *const Moving, index: Index) ?Index {
        var at = index;
        while (at != self.container) : (at = self.tree.get(at).parent) if (self.tree.get(at).out_of_flow.isPositioned()) return at;
        return null;
    }

    /// Whether a container around this one has put positioned box `index` where it is.
    fn isTaken(self: *const Moving, index: Index) bool {
        var at = containerAround(self.tree, self.container);
        while (at != box_tree.none) : (at = containerAround(self.tree, at)) if (self.tree.columns.getPtr(at).?.moves) |*own| {
            if (std.mem.indexOfScalar(Index, own.taken, index) != null) return true;
        };
        return false;
    }

    /// Positioned box `index`, which `holder` holds, whose unit is `around_it`, goes on in the columns from where it is there.
    fn goesOn(self: *Moving, index: Index, holder: Index, around_it: u32) Allocator.Error!void {
        const filling = self.filling;
        const inset = &self.tree.get(index).style.inset;
        const corner = filling.cornerOfPlaced(index, holder);
        self.slide = .{ .y = self.droppedAround(index) };
        defer self.slide = .{};
        var begins = filling.placeOf(index, holder, around_it, corner.y - self.slide.y);
        if (inset[top].kind == .auto and inset[bottom].kind == .auto or inset[left].kind == .auto and inset[right].kind == .auto) {
            if (try filling.metIn(index, corner.y - self.slide.y)) |met| {
                if (inset[top].kind == .auto and inset[bottom].kind == .auto) begins = met[0];
                if (inset[left].kind == .auto and inset[right].kind == .auto) self.slide.x = met[1];
            }
        }
        // (It ends in the row that its holder does, or in columns beside that.)
        const units = filling.list.units.items;
        const last = if (self.positionedAround(holder)) |outer| self.taken.get(outer).? else if (around_it == column_units.no_unit) begins.row else @max(begins.row, filling.runner.ends[units[around_it].link].row);
        self.taken.getPtr(index).?.* = last;
        try filling.stitch(last);
        const here = filling.inAll(begins);
        const id = filling.flowOfPlaced(index) orelse try filling.list.putPositioned(index, corner);
        try filling.takeIn(null);
        // (Its insets are of its holder as high as all of that comes to. But an area of a grid is none higher for a break in another.)
        const more = if (inset[bottom].kind == .auto or filling.isInArea(index, holder) or filling.isOfPage(holder)) 0 else self.grownBy(holder);
        if (self.tree.get(index).style.height.kind == .auto and inset[top].kind != .auto) filling.list.grow(id, more);
        const runner = &filling.runner;
        const endless = runner.endless;
        defer runner.endless = endless;
        runner.endless = @min(endless, self.clippedIn(holder));
        try runner.runPositioned(id, here, null);
        try self.flow(id);
    }

    /// The same of one in a box that stands across the columns, unit `across`, which goes on in those of the container around this one: with that.
    fn goesOnAcross(self: *Moving, index: Index, holder: Index, across: u32) Allocator.Error!bool {
        const filling = self.filling;
        const around_it = try filling.unitAround(holder) orelse return false;
        const corner = filling.cornerOfPlaced(index, holder);
        const begins = filling.placeOf(index, holder, around_it, corner.y);
        const units = filling.list.units.items;
        self.slide = .{ .x = self.tree.get(units[across].box).margin[left] - units[across].x };
        defer self.slide = .{};
        const rooms = try filling.roomsFor(begins.column, self.tree.get(index).height);
        const id = filling.flowOfPlaced(index) orelse if (filling.placed_across.getPtr(index)) |one| one.own.flow else try filling.list.putPositioned(index, corner);
        try filling.takeIn(null);
        try filling.runner.runPositioned(id, begins, rooms);
        try self.flow(id);
        return true;
    }

    /// In how many boxes box `index` is that are in the container; null if it is not in that.
    fn depthOf(self: *const Moving, index: Index) ?u32 {
        var depth: u32 = 0;
        var at = self.tree.get(index).parent;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) {
            if (at == self.container) return depth;
            depth += 1;
        }
        return null;
    }

    /// The column that the first one ends in of box `index` and those around it that clip what is below them: that is not parted there.
    fn clippedIn(self: *const Moving, index: Index) u32 {
        const units = self.filling.list.units.items;
        var out: u32 = std.math.maxInt(u32);
        var at = index;
        while (at != self.container) : (at = self.tree.get(at).parent) {
            if (!fragments_mod.endsContents(self.tree, at)) continue;
            const unit = self.filling.begun.get(at) orelse continue;
            // (One that has nothing but a positioned box in it is whole.)
            const ends = switch (units[unit].kind) {
                .begin => self.filling.runner.ends[units[unit].link],
                .solid => self.filling.runner.ends[unit],
                else => continue,
            };
            if (ends.row == column_units.stitched or ends.row <= self.filling.columns[self.filling.columns.len - 1].row) out = @min(out, self.filling.inAll(ends).column);
        }
        return out;
    }

    /// How much higher box `index` is with the breaks in it than it was in the one column.
    fn grownBy(self: *const Moving, index: Index) f64 {
        const move = self.boxes.getPtr(index) orelse return 0;
        if (move.size == null) return 0;
        var height: f64 = 0;
        for (move.pieces) |*piece| height += piece.height;
        return if (move.pieces.len == 0) move.size.?.height - self.tree.get(index).height else height - self.tree.get(index).height;
    }

    /// How far down what is in the boxes in pieces around box `index` stood by their `Tree.content_shifts`, which these have no more.
    fn droppedAround(self: *const Moving, index: Index) f64 {
        var out: f64 = 0;
        var at = self.tree.get(index).parent;
        while (at != self.container) : (at = self.tree.get(at).parent) {
            const shift = self.tree.contentShift(at);
            if (shift != 0) if (self.boxes.getPtr(at)) |move| if (move.size != null) {
                out += shift;
            };
        }
        return out;
    }

    /// How far what box `index`'s place is from was moved: the nearest box around it that was.
    fn around(self: *const Moving, index: Index) Point {
        var at = self.tree.get(index).parent;
        while (at != self.container) : (at = self.tree.get(at).parent) if (self.boxes.getPtr(at)) |move| return move.by;
        return .{};
    }

    /// How far the block container was moved whose lines `index` is.
    fn ofBlock(self: *const Moving, index: Index) Point {
        if (index == self.container) return .{};
        return if (self.boxes.getPtr(index)) |move| move.by else self.around(index);
    }

    /// Where an inline box is that has a line which is a block's, in more than one column: its fragments, and one for each piece of that block where
    /// that stood, in the order of the columns. `own`: the fragments of box `index` as they were, which go to `to`, and `from` is how far the container of the lines went.
    /// Null where each such block is in one column.
    fn aroundBlocks(self: *const Moving, general: Allocator, index: Index, own: []const Rect, to: []const Moves.Shift, goes: anytype, from: Point) Allocator.Error!?struct { rects: []Rect, blocks: []const u32 } {
        const Piece = struct {
            rect: Rect,
            place: Place,
            block: u32,

            fn isBefore(_: void, one: @This(), other: @This()) bool {
                return if (one.place.row != other.place.row) one.place.row < other.place.row else one.place.column < other.place.column;
            }
        };
        var all: std.ArrayList(Piece) = .empty;
        var is_parted = false;
        var count: u32 = 0;
        for (own, to, goes, self.tree.block_rows.get(index).?) |*rect, *shift, *line, is_block| {
            count += @intFromBool(is_block);
            const move = if (line.line == box_tree.none) null else self.boxes.getPtr(line.line);
            if (move == null or move.?.pieces.len == 0) {
                try all.append(self.scratch, .{ .rect = .{ .x = shift.to.x, .y = shift.to.y, .width = rect.width, .height = rect.height }, .place = line.place, .block = if (is_block) count else 0 });
                continue;
            }
            is_parted = true;
            // (The block's own rectangle is less than its line: its margins are in that.)
            const block_box = self.tree.get(line.line);
            const x = rect.x + move.?.by.x - from.x;
            const y = block_box.y + move.?.by.y - from.y;
            const pieces = move.?.pieces;
            for (pieces, move.?.places, 0..) |*piece, place, n| {
                const above = if (n == 0) block_box.y - rect.y else 0;
                const below = if (n == pieces.len - 1) rect.y + rect.height - block_box.y - block_box.height else 0;
                try all.append(self.scratch, .{ .rect = .{ .x = x + piece.x, .y = y + piece.y - above, .width = rect.width, .height = above + piece.height + below }, .place = place, .block = count });
            }
        }
        if (!is_parted) return null;
        sorting.stable(Piece, all.items, {}, Piece.isBefore);
        const out = try general.alloc(Rect, all.items.len);
        const blocks = try general.alloc(u32, all.items.len);
        for (out, blocks, all.items) |*rect, *nth, *piece| rect.*, nth.* = .{ piece.rect, piece.block };
        return .{ .rects = out, .blocks = blocks };
    }

    /// Box `index` stands in another column than what is around it, as a menu may below the last item of one, or in several: how far a box around it can be
    /// scrolled that is in one column itself is asked in the one column too (`measure`).
    fn holders(self: *const Moving, index: Index, known: *std.AutoHashMapUnmanaged(Index, void), pieces: *std.ArrayList(Moves.InPieces)) Allocator.Error!void {
        const tree = self.tree;
        var holds = !tree.get(index).out_of_flow.isPositioned();
        const holder = if (holds) box_tree.none else tree.containingBlock(index);
        var at = tree.get(index).parent;
        while (at != self.container) : (at = tree.get(at).parent) {
            const move = self.boxes.getPtr(at);
            if (move) |own| if (own.pieces.len != 0) return;
            const box = tree.get(at);
            holds = holds or at == holder;
            if (!holds or !box.isFrame() or tree.columns.contains(at)) continue;
            if ((try known.getOrPut(self.scratch, at)).found_existing) return;
            const size = (if (move) |own| own.size else null) orelse platform.Size{ .width = box.width, .height = box.height };
            try pieces.append(self.scratch, .{ .box = at, .own = .{ .rects = &.{}, .width = size.width, .height = size.height } });
        }
    }

    /// All of it: each box as far as what it is in does not take it there. In memory of `general`, an arena.
    fn moves(self: *Moving, general: Allocator) Allocator.Error!Moves {
        const tree = self.tree;
        const scratch = self.scratch;
        var boxes: std.ArrayList(Moves.Moved) = .empty;
        var sizes: std.ArrayList(Moves.Sized) = .empty;
        var pieces: std.ArrayList(Moves.InPieces) = .empty;
        var ends: std.ArrayList(Moves.End) = .empty;
        var shifts: std.ArrayList(Moves.Dropped) = .empty;
        var known: std.AutoHashMapUnmanaged(Index, void) = .empty;
        for (self.boxes.keys(), self.boxes.values()) |index, *move| {
            const from = self.around(index);
            const x = move.by.x - from.x;
            const y = move.by.y - from.y;
            const rect = rectOf(tree.get(index));
            if (x != 0 or y != 0 or move.pieces.len != 0) try self.holders(index, &known, &pieces);
            const size = move.size orelse {
                if (x != 0 or y != 0) try boxes.append(scratch, .{ .box = index, .by = .{ .from = .{ .x = rect.x, .y = rect.y }, .to = .{ .x = rect.x + x, .y = rect.y + y } } });
                continue;
            };
            try sizes.append(scratch, .{ .box = index, .from = rect, .to = .{ .x = rect.x + x, .y = rect.y + y, .width = size.width, .height = size.height } });
            if (tree.contentEnd(index)) |end| try ends.append(scratch, .{ .box = index, .end = end });
            const shift = tree.contentShift(index);
            if (shift != 0) try shifts.append(scratch, .{ .box = index, .shift = shift });
            if (move.pieces.len == 0) continue;
            var height: f64 = 0;
            for (move.pieces) |piece| height += piece.height;
            try pieces.append(scratch, .{ .box = index, .own = .{ .rects = try general.dupe(Rect, move.pieces), .width = rect.width, .height = height } });
        }
        const runs = try general.alloc(Moves.Run, self.runs.items.len);
        const fragments = try general.alloc(Moves.Shift, self.fragments.items.len);
        var areas: std.ArrayList(Moves.Sized) = .empty;
        var at: usize = 0;
        for (runs, self.runs.items) |*out, *run| {
            const from = self.ofBlock(run.block);
            const box = tree.get(run.box);
            const rect = rectOf(box);
            const x = run.by.x - from.x;
            const y = run.by.y - from.y;
            const own = tree.fragmentsOf(box);
            out.* = .{ .box = run.box, .count = @intCast(own.len), .from = rect, .to = .{ .x = rect.x + x, .y = rect.y + y, .width = rect.width, .height = rect.height } };
            const goes = self.fragments.items[at..][0..own.len];
            for (own, fragments[at..][0..own.len], goes, 0..) |*one, *shift, *to, i| {
                shift.* = .{ .from = .{ .x = one.x, .y = one.y }, .to = .{ .x = one.x + to.by.x - from.x, .y = one.y + to.by.y - from.y } };
                const moved: Rect = .{ .x = shift.to.x, .y = shift.to.y, .width = one.width, .height = one.height };
                out.to = if (i == 0) moved else boundsOf(&.{ out.to, moved });
            }
            if (box.flags.block_line) if (try self.aroundBlocks(general, run.box, own, fragments[at..][0..own.len], goes, from)) |around_blocks| {
                const rects = around_blocks.rects;
                out.to = boundsOf(rects);
                for (rects) |*piece| {
                    piece.x -= out.to.x;
                    piece.y -= out.to.y;
                }
                try pieces.append(scratch, .{ .box = run.box, .own = .{ .rects = rects, .blocks = around_blocks.blocks, .width = rect.width, .height = rect.height } });
            };
            at += own.len;
            // (Without the lines that the blocks in it have to themselves, which are as wide as the
            // column.)
            if (box.flags.block_line and own.len != 0) if (tree.line_areas.get(run.box)) |area| {
                // (The first may be in another column than the last.)
                var to: ?Rect = null;
                for (own, fragments[at - own.len ..][0..own.len], tree.block_rows.get(run.box).?) |*one, *shift, is_block| if (!is_block) {
                    const moved: Rect = .{ .x = shift.to.x, .y = shift.to.y, .width = one.width, .height = one.height };
                    to = if (to) |found| boundsOf(&.{ found, moved }) else moved;
                };
                try areas.append(scratch, .{ .box = run.box, .from = area, .to = to orelse area });
            };
        }
        var again: std.ArrayList(Moves.Repeated) = .empty;
        if (self.filling.list.repeats.count() != 0) try self.repeats(&again, general);
        const lines_out = try general.alloc(Moves.Lines, self.lined.items.len);
        for (lines_out, self.lined.items) |*out, *one| {
            const from = self.ofBlock(one.block.box);
            const places = try general.alloc(Point, one.by.len);
            for (places, one.by, one.block.lines) |*place, by, *line| place.* = .{ .x = by.x - from.x, .y = line.top + by.y - from.y };
            out.* = .{ .box = one.block.box, .places = places };
        }
        return .{
            .arena = undefined,
            .boxes = try general.dupe(Moves.Moved, boxes.items),
            .sizes = try general.dupe(Moves.Sized, sizes.items),
            .runs = runs,
            .fragments = fragments,
            .pieces = try general.dupe(Moves.InPieces, pieces.items),
            .lines = lines_out,
            .repeats = try general.dupe(Moves.Repeated, again.items),
            .ends = try general.dupe(Moves.End, ends.items),
            .areas = try general.dupe(Moves.Sized, areas.items),
            .shifts = try general.dupe(Moves.Dropped, shifts.items),
            .positioned = try general.dupe(Moves.Stood, self.placed.items),
            .taken = try general.dupe(Index, self.taken.keys()),
            .farthest = self.farthest,
        };
    }
};

/// The smallest rectangle around those of `rects` that have an area, or the first where none has: as large as `getBoundingClientRect()` and `offsetWidth` say
/// that a box is (CSSOM View 1 6, 7). One that has ended has a piece of no height in each column that what is in it goes on in.
fn aroundAreas(rects: []const Rect) Rect {
    var out: ?Rect = null;
    for (rects) |*rect| {
        if (rect.width == 0 or rect.height == 0) continue;
        out = if (out) |all| boundsOf(&.{ all, rect.* }) else rect.*;
    }
    return out orelse rects[0];
}

/// The smallest rectangle around `rects`, of which there is one.
fn boundsOf(rects: []const Rect) Rect {
    var out = rects[0];
    for (rects[1..]) |rect| {
        const end_x = @max(out.x + out.width, rect.x + rect.width);
        const end_y = @max(out.y + out.height, rect.y + rect.height);
        out.x = @min(out.x, rect.x);
        out.y = @min(out.y, rect.y);
        out.width = end_x - out.x;
        out.height = end_y - out.y;
    }
    return out;
}

/// What is in every container of `tree` goes to its column. Out of memory it is where the one column has it, and the
/// layout is none that anybody may keep.
pub noinline fn share(tree: *Tree, general: Allocator) Allocator.Error!void {
    var arena: Arena = .init(general);
    defer arena.deinit();
    errdefer gather(tree);
    for (0..tree.columns.count()) |n| try shareIn(tree, general, &arena, tree.columns.keys()[n]);
}

/// The same of container `index`, and of the one around it before, which may move what is in this one too.
fn shareIn(tree: *Tree, general: Allocator, arena: *Arena, index: Index) Allocator.Error!void {
    const kept = tree.columns.getPtr(index).?;
    if (kept.is_shared) return;
    const around = containerAround(tree, index);
    if (around != box_tree.none) try shareIn(tree, general, arena, around);
    if (kept.is_shared) return;
    // (On paper what goes over the end of a box may come to another sheet all the same: `Moving.keepTall`.)
    if (kept.is_plain and (tree.sheets == null or tree.sheets.?.container != index)) {
        // (Which box holds which is another thing only where the container is laid out again.)
        if (kept.holds_placed == null) kept.holds_placed = holdsPositioned(tree, index);
        if (!kept.holds_placed.?) return;
    }
    if (kept.moves) |*moves| {
        const count = tree.shared.items.len;
        if (moves.is_alone and try moveAgain(tree, general, index)) return;
        undoAfter(tree, count);
    }
    _ = arena.reset(.retain_capacity);
    const scratch = arena.allocator();
    if (tree.sheets) |sheets| if (sheets.container == index) sheets.fill();
    var filling: Filling = undefined;
    try filling.init(tree, scratch, index, .{}, null);
    _ = try filling.all(&kept.contents, kept.rows);
    try moveIn(tree, general, scratch, &filling, true);
}

/// What is in the container that `filling` has filled goes to its columns, and then what is in the containers in these goes to theirs.
fn moveIn(tree: *Tree, general: Allocator, scratch: Allocator, filling: *Filling, is_alone: bool) Allocator.Error!void {
    const kept = tree.columns.getPtr(filling.index).?;
    var own = try movesOf(tree, general, scratch, filling);
    own.is_alone = is_alone;
    if (!is_alone) {
        errdefer own.deinit();
        const rows = try own.arena.allocator().dupe(Row, filling.rows.items);
        for (rows) |*row| {
            row.folds = try own.arena.allocator().dupe(f64, row.folds);
            row.tops = try own.arena.allocator().dupe(Row.Top, row.tops);
        }
        own.rows = rows;
    }
    kept.dropMoves();
    kept.moves = own;
    try doMoves(tree, general, filling.index);
    for (filling.inner, 0..) |*inner, n| {
        inner.corners = try cornersOf(tree, scratch, inner.index);
        if (inner.corners.len <= inner.placed_low.column) inner.corners = try withPlaced(scratch, filling, @intCast(n), inner.placed_low.column + 1);
        // (What goes on in it is in the columns of the row that it is in, which are as high as that one's.)
        const before = filling.seen();
        defer filling.see(before);
        filling.seeRow(filling.runner.places[filling.list.inner_units.items[n]].row);
        try moveIn(tree, general, scratch, inner, false);
    }
}

fn doMoves(tree: *Tree, general: Allocator, index: Index) Allocator.Error!void {
    const kept = tree.columns.getPtr(index).?;
    try tree.shared.ensureUnusedCapacity(general, 1);
    try kept.moves.?.do(tree, general);
    tree.shared.appendAssumeCapacity(index);
    kept.is_shared = true;
    tree.invalidateOverflow(index);
}

/// The same is moved as before, in the containers in the columns of this one too: false where some of it is not as it was then.
fn moveAgain(tree: *Tree, general: Allocator, index: Index) Allocator.Error!bool {
    const moves = &(tree.columns.getPtr(index).?.moves orelse return false);
    if (!moves.hold(tree)) return false;
    try doMoves(tree, general, index);
    for (moves.inner) |inner| if (!try moveAgain(tree, general, inner)) return false;
    return true;
}

/// The containers that were shared out last go back, all but the first `count`. (The inner ones first: both may have moved the same positioned box.)
fn undoAfter(tree: *Tree, count: usize) void {
    while (tree.shared.items.len > count) {
        const index = tree.shared.pop().?;
        const kept = tree.columns.getPtr(index).?;
        kept.is_shared = false;
        kept.moves.?.undo(tree);
        tree.invalidateOverflow(index);
    }
}

/// Whether a box in container `index` holds a positioned one, which may go on in more columns than there are.
fn holdsPositioned(tree: *const Tree, index: Index) bool {
    for (tree.positioned.keys()) |placed| {
        var at = tree.containingBlock(placed);
        if (at == index) continue;
        while (at != box_tree.none) : (at = tree.get(at).parent) if (at == index) return true;
    }
    return false;
}

/// Where what of container `index` is in each column of the one around it begins, from the corner of its content box: null for one that is in one of them.
fn cornersOf(tree: *const Tree, scratch: Allocator, index: Index) Allocator.Error![]const Point {
    const pieces = tree.piecesOf(index) orelse return &.{};
    const box = tree.get(index);
    const above = box.border()[top] + box.padding[top];
    const out = try scratch.alloc(Point, pieces.len);
    for (out, pieces, 0..) |*corner, *piece, n| corner.* = .{ .x = piece.x, .y = piece.y - if (n == 0 or box.style.frames_each_piece) 0 else above };
    return out;
}

/// The same of container `n` in those of `filling`, and where it would begin in each column behind, up to `count` of them: it has no piece there, and a positioned box in one that stands across it has some.
noinline fn withPlaced(scratch: Allocator, filling: *const Filling, n: u32, count: u32) Allocator.Error![]const Point {
    const own = &filling.inner[n];
    const out = try scratch.alloc(Point, count);
    @memcpy(out[0..own.corners.len], own.corners);
    const begins = filling.runner.places[filling.list.inner_units.items[n]];
    const first = if (own.corners.len == 0) Point{} else own.corners[0];
    for (out[own.corners.len..], own.corners.len..) |*corner, at| {
        const here: Place = if (at == 0) begins else .{ .row = begins.row, .column = begins.column + @as(u32, @intCast(at)), .y = own.frames[0] };
        corner.* = .{ .x = first.x + filling.leftOf(here) - filling.leftOf(begins), .y = first.y + filling.absolute(here) - filling.absolute(begins) };
    }
    return out;
}

/// How what is in the container of `filling` is shared out.
fn movesOf(tree: *Tree, general: Allocator, scratch: Allocator, filling: *Filling) Allocator.Error!Moves {
    var moving: Moving = .{ .tree = tree, .scratch = scratch, .container = filling.index, .filling = filling };
    const blocks = filling.list.blocks.items;
    if (blocks.len != 0 and blocks[0].box == filling.index) try moving.lines(&blocks[0]);
    try moving.flow(0);
    try moving.positioned();
    var arena: Arena = .init(general);
    errdefer arena.deinit();
    var out = try moving.moves(arena.allocator());
    const inner = try arena.allocator().alloc(Index, filling.inner.len);
    for (inner, filling.inner) |*index, *own| index.* = own.index;
    out.inner = inner;
    out.arena = arena;
    return out;
}

/// Where the farthest column of container `index` ends that something stands in (`Moves.farthest`): a container is scrolled over its columns, whatever is at
/// their ends, so that a page of a book is one column however short its last line is (Chrome 160, Firefox 162 and Safari 27.3). Null for any other box.
pub fn farthestOf(tree: *const Tree, index: Index) ?f64 {
    if (tree.columns.count() == 0) return null;
    const kept = tree.columns.getPtr(index) orelse return null;
    return if (kept.is_shared) kept.moves.?.farthest else null;
}

/// How far each box in pieces can be scrolled: as all of it stands in the one column. Everything goes back there for that, and then to its columns again.
/// (A container in another one's columns has what is in it in its own. And the positioned boxes in a box count, by the text: CSS Overflow 3 3.3. So it is in
/// Safari 27.3; in Chrome 160 and Firefox 162 those that columns part, or that stand in another one, do not.)
pub noinline fn measure(tree: *Tree) void {
    const pieces = tree.pieces;
    tree.pieces = .empty;
    var it = std.mem.reverseIterator(tree.shared.items);
    while (it.next()) |index| {
        tree.columns.getPtr(index).?.moves.?.undo(tree);
        tree.invalidateOverflow(index);
    }
    // (A box across the columns is the container's, and what it is in ends above it and goes on below: that is no larger for it. So in Chrome 160 and Safari 27.3,
    // and in Firefox 162, which has the first piece alone.)
    tree.leaves_across = true;
    for (tree.across.keys()) |index| tree.invalidateOverflow(tree.get(index).parent);
    for (pieces.keys(), pieces.values()) |index, *own| if (isMeasured(tree, index)) {
        const width, const height = fragments_mod.overflow(tree, index);
        own.reach = .{ .width = width, .height = height };
    };
    tree.leaves_across = false;
    for (tree.across.keys(), tree.across.values()) |index, holder| {
        const box = tree.get(index);
        tree.invalidateOverflow(box.parent);
        var at = if (holder == box_tree.none) holder else box.parent;
        // (Of those alone that were measured just now: any other would have it taken off once more each time.)
        while (at != holder) : (at = tree.get(at).parent) if (isMeasured(tree, at)) if (pieces.getPtr(at)) |own| {
            own.reach.height -= box.margin[top] + box.height + box.margin[bottom];
        };
    }
    for (tree.shared.items) |index| {
        tree.columns.getPtr(index).?.moves.?.place(tree);
        tree.invalidateOverflow(index);
    }
    tree.pieces = pieces;
    tree.reaches_known = true;
}

/// Whether how far box `index` can be scrolled is found by `measure`, where it is in pieces: an inline box is not scrolled, and a container of columns has what is in it in those.
fn isMeasured(tree: *const Tree, index: Index) bool {
    return tree.get(index).isFrame() and !tree.columns.contains(index);
}

/// Everything is where the one column has it.
pub fn gather(tree: *Tree) void {
    tree.pieces.clearRetainingCapacity();
    tree.line_places.clearRetainingCapacity();
    tree.repeats.clearRetainingCapacity();
    undoAfter(tree, 0);
}
