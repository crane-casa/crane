//! What stands in a multi-column container, written down for the columns to be filled with (column_breaks.zig; CSS Fragmentation 3 4.1).
//!
//! What is in the container was laid out in one column. Here that is a list of what stands in it one below the other (`Unit`): the top of a box, a line, a
//! box that cannot be parted, a height that may be parted anywhere, the bottom of a box. Each says how good a place for a break is above it (`Appeal`).
//! What stands beside them is a list of its own (`Flow`), which begins where it is met: a float, each item in a row of a flex container or a grid, each cell
//! in a row of a table, and what is in a box whose height is none of its contents'. So is a positioned box, which begins wherever its insets say, and a box
//! across the columns, for the columns of another container.

const std = @import("std");
const sorting = @import("sorting");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block_mod = @import("block.zig");
const columns = @import("columns.zig");
const style_mod = @import("style.zig");
const inline_layout = @import("inline.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;
const Point = platform.Point;

const top = style_mod.top;
const bottom = style_mod.bottom;
const left = style_mod.left;
const right = style_mod.right;

pub const no_unit = std.math.maxInt(u32);

/// What adding up lengths may be off by.
pub const tiny = 1.0 / 1024.0;

/// `Place.row` of a box that stands across the columns: how far that is from the top of all of them.
pub const across = std.math.maxInt(u32);

/// And of a positioned box, when all columns are filled: these are one after the other for it, whatever row they are in (columns.Filling.stitch).
pub const stitched = across - 1;

/// Where something stands: in which row of columns and which of these, and how far from its top.
pub const Place = struct {
    row: u32 = 0,
    column: u32 = 0,
    y: f64 = 0,

    pub fn down(self: Place, by: f64) Place {
        return .{ .row = self.row, .column = self.column, .y = self.y + by };
    }

    pub fn isBefore(self: Place, other: Place) bool {
        if (self.row != other.row) return self.row < other.row;
        if (self.column != other.column) return self.column < other.column;
        return self.y < other.y;
    }

    pub fn later(self: Place, other: Place) Place {
        return if (self.isBefore(other)) other else self;
    }

    pub fn isIn(self: Place, other: Place) bool {
        return self.row == other.row and self.column == other.column;
    }

    pub fn nextColumn(self: Place) Place {
        return .{ .row = self.row, .column = self.column + 1 };
    }
};

/// How good a place is for a break, the worst first.
pub const Appeal = enum(u8) {
    /// None is made there.
    none,
    /// The text allows none: before the first thing in a box, or between the last one and the
    /// padding behind it. It is taken where there is no other: better than what sticks out.
    last_resort,
    /// `avoid` is said of it (CSS Fragmentation 3 3.1, 3.2).
    avoided,
    /// Fewer lines are before it than `orphans` says (3.3).
    few_lines,
    perfect,

    pub fn isBetterThan(self: Appeal, other: Appeal) bool {
        return @backingInt(self) > @backingInt(other);
    }

    pub fn worst(self: Appeal, other: Appeal) Appeal {
        return if (self.isBetterThan(other)) other else self;
    }
};

pub const Unit = struct {
    kind: Kind,
    /// Of a break before it; and whether one is asked for there.
    appeal: Appeal = .none,
    forced: bool = false,
    /// The innermost box that a break before it is in, and that is not to be parted: its `.begin`.
    avoid: u32 = no_unit,
    /// `.beside`: what its flows are; and a float that stands beside the line behind it. `.met`: `row` for a child of a flex or a grid container. `.begin`:
    /// the same for an item that is alone on a line of a flex container.
    how: How = .float,
    on_line: bool = false,
    box: Index = box_tree.none,
    /// The `.begin` of the box that it is in.
    parent: u32 = no_unit,
    /// `.begin`: its `.end`, and the other way around. `.line`: its `Run`. `.beside`: its first
    /// flow. `.rest`: the `.beside` that has what is in the box, if one has. `.across`: its flow, in a container in another one.
    link: u32 = no_unit,
    /// `.beside`, of a float: that of the one before it in the box that holds both.
    earlier: u32 = no_unit,
    /// `.beside`: how many flows it has. `.begin`: one more than its `Block`, if it has lines.
    /// `.line`: which of its block's it is.
    count: u32 = 0,
    /// From the content box of the container, in the one column.
    x: f64 = 0,
    top: f64,
    bottom: f64,
    /// What of the distance to what is above it is kept behind a break that is asked for, and of a
    /// float behind any (`keeps`). `.rest`: how high the box is at the least.
    margin: f64 = 0,
    keeps: bool = false,
    /// It is the first of a flow: what is above it is in the one that this stands beside. `stays`: no break puts it elsewhere.
    starts: bool = false,
    stays: bool = false,
    /// `.rest`: the margins at the end of what is in the box.
    margin_above: f64 = 0,
    /// `.solid`: how far below the box the floats in it go that a box around it holds.
    floats_below: f64 = 0,
    /// That distance is of margins: they are "truncated" at the top of a column (CSS Fragmentation
    /// 3 5.2). Or it is what a float takes that the box is below: that goes on in the next one. So
    /// does the margin of an item of a flex container that begins above the column's end.
    /// (`space`: what an alignment leaves above it, which goes on too.)
    above: enum(u8) { other, margins, float, item, space } = .other,
    /// `.rest`: the box is no higher than it says either, wherever its contents end, which are not
    /// beside what follows as those of other such boxes are. `.begin`: it holds its floats.
    fills: bool = false,
    /// `.rest`: as high as its contents come to, and no higher than that; and what is below the last row of a grid, which is as high as it is.
    most: ?f64 = null,
    is_below: bool = false,
    /// `.begin`: the margins in the box are none of what is above it.
    holds: bool = false,

    pub const Kind = enum(u8) {
        /// The top of a box: its border and its padding there, which no break is in.
        begin,
        /// And its bottom.
        end,
        line,
        /// A box that is not parted.
        solid,
        /// The borders and the padding of a table that has captions, above its rows or below them.
        frame,
        /// A height that nothing is in: any break may be in it.
        rest,
        beside,
        /// A box that stands across the columns: they end above it.
        across,
        /// Where a positioned box was met.
        met,
        /// What comes next is below the floats in the box.
        below,
        /// What is in a container that is in a column of another one: it is in columns of its own there. `link`: which of these it is (`List.inner`).
        columns,
    };

    pub const How = enum(u8) {
        float,
        /// What is in a box whose height is its own, which ends where that does.
        inside,
        /// The items of a row: what comes next is below all of them.
        row,
    };

    pub fn size(self: *const Unit) f64 {
        return self.bottom - self.top;
    }

    pub fn marginKept(self: *const Unit) f64 {
        return if (self.keeps) self.margin else 0;
    }
};

/// The lines of a block, one below the other, and the blocks that are in its inline boxes.
pub const Run = struct {
    /// The unit of each.
    units: []const u32,
    orphans: usize,
    widows: usize,

    /// The first of them that is not before unit `first`.
    pub fn from(self: *const Run, first: u32) usize {
        var low: usize = 0;
        var high: usize = self.units.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (self.units[middle] < first) low = middle + 1 else high = middle;
        }
        return low;
    }
};

/// A block container with lines: the unit of each line, which is the block's that has it to
/// itself (columns.LineBox.block).
pub const Block = struct { box: Index, corner: Point, lines: []const columns.LineBox, units: []u32 };

/// The header and the footer of a table that are said again in each column that its rows go on in (CSS Tables 3 6.2): the unit of each, how high it is with the spacing between it and the rows, and
/// the first and the last unit of the rows.
pub const Repeated = struct { head: ?u32 = null, foot: ?u32 = null, above: f64 = 0, below: f64 = 0, first: u32, last: u32 };

/// Where a column of a flow ends.
pub const Break = struct {
    /// The unit that the next one begins with, or goes on in.
    unit: u32,
    /// How far down the boxes go that go on in the next one, and where that is; and how far down it would have stood.
    bottom: f64,
    stops: f64,
    to: Place,
    /// Where in the one column that is.
    from: f64,
};

pub const Flow = struct {
    /// `items`: a line of a flex container whose lines go down, `line`.
    what: enum { contents, box, items },
    box: Index,
    line: []Index = &.{},
    /// Of the box's content box, or of its border box.
    corner: Point,
    parent: u32 = no_unit,
    /// The `.beside` that has it, on paper.
    beside: u32 = no_unit,
    /// `Unit.avoid` of a break before it.
    avoid: u32 = no_unit,
    appeal: Appeal = .none,
    margin: f64 = 0,
    /// It is a float; it is a positioned box, which is where it is whatever is above it; and an item that has a margin above it.
    floats: bool = false,
    stays: bool = false,
    has_margin: bool = false,
    /// The margin below an item, which is in its row.
    below: f64 = 0,
    /// It is as high as its row, whatever makes that higher: how high what is in it is to be then,
    /// and where the column was filled to, and to where in the one column, when its height came
    /// (`.rest`).
    stretches: bool = false,
    /// How far above the end of what is beside it its area ends, in a grid whose items are in several rows.
    short: f64 = 0,
    least: f64 = 0,
    filled_to: Place = .{},
    filled_y: f64 = 0,
    /// Its units, one after the other, and where it begins in the one column.
    first: u32 = 0,
    last: u32 = 0,
    top: f64,
    breaks: std.ArrayList(Break) = .empty,
    end: Place = .{},
};

// ----------------------------------------------------------------------------
// The list
// ----------------------------------------------------------------------------

pub const List = struct {
    tree: *Tree,
    scratch: Allocator,
    container: Index,
    /// It is filled with the columns of another one, that it is in: what stands across its own may be parted there. (One that is in a box that is whole
    /// there, or that no column of the other one parts, is filled by itself.)
    is_inner: bool,
    /// Its columns are sheets of paper.
    is_paper: bool,
    /// How far down the floats reach of the box around that holds them, and the unit of the last one.
    floats_end: f64 = 0,
    last_float: u32 = no_unit,
    units: std.ArrayList(Unit) = .empty,
    flows: std.ArrayList(Flow) = .empty,
    runs: std.ArrayList(Run) = .empty,
    blocks: std.ArrayList(Block) = .empty,
    /// The containers that are in columns of this one, but for those in one of them; and the unit of each.
    inner: std.ArrayList(Index) = .empty,
    inner_units: std.ArrayList(u32) = .empty,
    /// The units that say where a positioned box was met.
    mets: std.ArrayList(u32) = .empty,
    /// A box with a border or a padding above or below has that in each of its columns (LayoutStyle.frames_each_piece; `frames`), or a table has its header there (`repeats`).
    has_frames: bool = false,
    /// The tables with a header or a footer that may be said again, by the unit that begins each.
    repeats: std.AutoArrayHashMapUnmanaged(u32, Repeated) = .empty,
    /// How much less high each line is that a column begins with, and that it ends with, in a container that trims them (CSS Inline 3 6.2: `text-box-trim` is
    /// "on each column of a multi-column container"); and the most that one is.
    trimmed: std.AutoArrayHashMapUnmanaged(u32, [2]f64) = .empty,
    most_trimmed: f64 = 0,
    /// The tables whose header or footer is said again on each sheet of paper that they are on, a table before those in it (`repeats` is of columns, where what is seen of a table's own borders is less).
    paper_repeats: std.ArrayList(Repeat) = .empty,
    /// The units that are to begin a sheet of one side: whether that is a right one (`noteSide`).
    sides: std.AutoHashMapUnmanaged(u32, bool) = .empty,

    /// The unit that the table begins with; its header, the last unit of that, and how far below the top of the header the next rows begin; its footer, the first unit of that, and how far below
    /// the end of the rows it ends, and begins (`border-spacing`).
    pub const Repeat = struct {
        table: u32,
        header: Index = box_tree.none,
        last: u32 = 0,
        above: f64 = 0,
        footer: Index = box_tree.none,
        first: u32 = no_unit,
        below: f64 = 0,
        apart: f64 = 0,
    };

    /// What is in `container`. The first flow is that of its contents.
    pub fn of(tree: *Tree, scratch: Allocator, container: Index, is_inner: bool) Allocator.Error!List {
        var self: List = .{ .tree = tree, .scratch = scratch, .container = container, .is_inner = is_inner, .is_paper = if (tree.sheets) |sheets| sheets.container == container else false };
        try self.flows.append(scratch, .{ .what = .contents, .box = container, .corner = .{}, .top = 0 });
        try self.fill(0);
        return self;
    }

    /// Positioned box `index`, whose border box has its corner at `corner`, and all that is in it: its flow.
    pub fn putPositioned(self: *List, index: Index, corner: Point) Allocator.Error!u32 {
        const flow = try self.addFlow(.{ .what = .box, .box = index, .corner = corner, .appeal = .perfect, .stays = true, .top = corner.y });
        try self.fill(flow);
        return flow;
    }

    /// The box whose flow is `id` says that it is `more` higher.
    pub fn grow(self: *List, id: u32, more: f64) void {
        const first = self.flows.items[id].first;
        const units = self.units.items;
        if (units[first].kind != .begin) return;
        const rest = &units[self.restOf(first)];
        if (rest.kind == .rest) rest.margin += more;
    }

    /// What `wholeFrom` says; `least`: and how high the first of the lines is alone.
    pub const Whole = struct {
        height: f64 = 0,
        least: f64 = 0,

        fn both(height: f64) Whole {
            return .{ .height = height, .least = height };
        }
    };

    /// How high that is which begins with unit `from` and that no column parts unless it has to: a box that is whole or is not to be parted, and as many lines as are to be together. `to`: where the flow ends that it is in, which may have
    /// nothing in it.
    pub fn wholeFrom(self: *const List, from: u32, to: u32) Whole {
        if (from >= to) return .{};
        const units = self.units.items;
        const begins = units[from].top;
        var i = from;
        while (i < to) : (i += 1) switch (units[i].kind) {
            .begin => if (self.avoidsBreak(self.tree.get(units[i].box))) return .both(units[units[i].link].bottom - begins),
            .solid, .frame => return .both(units[i].bottom - begins),
            .line => {
                const run = &self.runs.items[units[i].link];
                const all = run.units.len;
                const count = if (all < run.orphans + run.widows) all else run.orphans;
                return .{ .height = units[if (count > 0 and run.from(i) == 0) run.units[count - 1] else i].bottom - begins, .least = units[i].bottom - begins };
            },
            .beside => {
                var out: Whole = .{};
                for (self.flows.items[units[i].link..][0..units[i].count]) |*flow| {
                    const one = self.wholeFrom(flow.first, flow.last);
                    const down = units[i].top - begins;
                    out = .{ .height = @max(out.height, down + one.height), .least = @max(out.least, down + one.least) };
                }
                return out;
            },
            else => return .{},
        };
        return .{};
    }

    /// The unit before the bottom of the box that unit `begin` begins, where its `.rest` is if it has one: the padding of a fieldset is between the two.
    pub fn restOf(self: *const List, begin: u32) u32 {
        const before = self.units.items[begin].link - 1;
        const unit = &self.units.items[before];
        return if (unit.kind == .frame and unit.parent == begin and self.units.items[before - 1].kind == .rest) before - 1 else before;
    }

    /// The units of the flows from `from` on, and of those that are met in them.
    fn fill(self: *List, from: u32) Allocator.Error!void {
        var i = from;
        while (i < self.flows.items.len) : (i += 1) {
            const flow = self.flows.items[i];
            const first: u32 = @intCast(self.units.items.len);
            self.last_float = no_unit;
            switch (flow.what) {
                .contents => _ = try self.contents(flow.box, flow.corner, flow.parent, flow.avoid),
                .items => _ = try self.stack(flow.box, flow.line, flow.corner, flow.parent, flow.avoid),
                .box => {
                    try self.putBox(flow.box, flow.corner, flow.parent, flow.avoid, .{ .appeal = flow.appeal });
                    self.units.items[first].margin = flow.margin;
                    self.units.items[first].keeps = true;
                    self.units.items[first].starts = true;
                    self.units.items[first].stays = flow.stays;
                    const is_aligned = !flow.floats and !flow.stays and flow.corner.y - self.tree.get(flow.box).margin[top] > flow.top + tiny;
                    if (is_aligned) self.units.items[first].above = .space else if (flow.has_margin) self.units.items[first].above = .item;
                },
            }
            self.flows.items[i].first = first;
            self.flows.items[i].last = @intCast(self.units.items.len);
        }
    }

    /// How much of a column those of the boxes take that have their borders and paddings in each, at its top and at its end: the box that unit `begin` begins, and those around it.
    pub fn frames(self: *const List, begin: u32) [2]f64 {
        return if (self.has_frames) self.addFrames(begin) else .{ 0, 0 };
    }

    noinline fn addFrames(self: *const List, begin: u32) [2]f64 {
        const units = self.units.items;
        var out: [2]f64 = @splat(0);
        var at = begin;
        while (at != no_unit) : (at = units[at].parent) if (units[at].kind == .begin and self.tree.get(units[at].box).style.frames_each_piece) {
            out[0] += units[at].size();
            out[1] += units[units[at].link].size();
        };
        return out;
    }

    /// The table that begins with unit `begin` has a header or a footer to say again in each column: a group of rows that says `break-inside: avoid`, as it does on paper in each browser's own sheet.
    /// CSS Tables 3 6.2 asks for it there alone, and says nothing of columns. (Chrome 160 and Safari 27.3 have it in both; Firefox 162 on paper.)
    noinline fn repeats_(self: *List, begin: u32) Allocator.Error!void {
        const units = self.units.items;
        const table = self.tree.get(units[begin].box);
        if (table.style.avoids_break) return;
        var own: Repeated = .{ .first = no_unit, .last = 0 };
        var ends: f64 = 0;
        var k = begin + 1;
        while (k < units.len) : (k += 1) {
            const unit = &units[k];
            // (Cells that are in no row, side by side in the table, are one.)
            const are_cells = unit.kind == .beside and unit.box == units[begin].box;
            if (unit.kind != .begin and unit.kind != .solid and !are_cells) continue;
            const box = self.tree.get(unit.box);
            const last = if (unit.kind == .begin) unit.link else k;
            defer k = last;
            if (!are_cells and box.part() != .row_group and box.part() != .row) continue;
            const group: @TypeOf(box.style.display.internal) = if (are_cells) .table_row else box.style.display.internal;
            if (own.first == no_unit and own.head == null and group == .table_header_group and box.style.avoids_break) {
                own.head = k;
                own.above = unit.top;
                continue;
            }
            // (Behind it there is nothing of the table but its captions.)
            if (own.first != no_unit and group == .table_footer_group and box.style.avoids_break) {
                own.foot = k;
                own.below = units[last].bottom - ends;
                break;
            }
            if (own.first == no_unit) {
                own.first = k;
                own.above = if (own.head != null) unit.top - own.above else 0;
            }
            own.last = last;
            ends = units[last].bottom;
        }
        if (own.first == no_unit or own.head == null and own.foot == null) return;
        try self.repeats.put(self.scratch, begin, own);
        self.has_frames = true;
    }

    /// Whether unit `child`, which is in the table that `own` is of, is one of its rows, and no header, footer or caption. (A cell in no row is a flow of its own, behind all of these.)
    pub fn isOfRows(self: *const List, own: *const Repeated, child: u32) bool {
        return child >= own.first and child <= own.last or self.tree.get(self.units.items[child].box).part() == .cell;
    }

    /// The flow that unit `i` is in. (Their units are one after the other as they are.)
    pub fn flowOf(self: *const List, i: u32) *Flow {
        var low: usize = 0;
        var high: usize = self.flows.items.len;
        while (high - low > 1) {
            const middle = low + (high - low) / 2;
            if (self.flows.items[middle].first <= i) low = middle else high = middle;
        }
        return &self.flows.items[low];
    }

    /// How far down flow `id` goes from its top, and what goes over the end of a box in it.
    pub fn reachOf(self: *const List, id: u32) f64 {
        const flow = &self.flows.items[id];
        var out = flow.top;
        for (self.units.items[flow.first..flow.last]) |*unit| {
            out = @max(out, unit.bottom);
            if (unit.kind == .beside) for (self.flows.items[unit.link..][0..unit.count], unit.link..) |*inner, inner_id| {
                out = @max(out, inner.top + self.reachOf(@intCast(inner_id)));
            };
        }
        return out - flow.top;
    }

    /// How much of the top of a sheet is taken by the headers of the tables that unit `i` is in, if it is behind these.
    pub fn headroom(self: *const List, i: u32) f64 {
        return self.taken(i, .above);
    }

    /// And how much of its end by the footers of those that it is before.
    pub fn footroom(self: *const List, i: u32) f64 {
        return self.taken(i, .below);
    }

    fn taken(self: *const List, i: u32, comptime which: enum { above, below }) f64 {
        if (self.paper_repeats.items.len == 0) return 0;
        const units = self.units.items;
        var out: f64 = 0;
        // (What is in a cell is a flow of its own, whose units are behind all of these: what is asked is which rows it is in.)
        var inside = i;
        var at = if (i < units.len) units[i].parent else no_unit;
        while (at != no_unit) {
            // (A cell in no row is a flow of the table's.)
            const flow = self.flowOf(inside);
            if (at < flow.first and flow.beside != no_unit) inside = flow.beside;
            for (self.paper_repeats.items) |*one| {
                if (one.table == at) switch (which) {
                    .above => if (inside > one.last) {
                        out += one.above;
                    },
                    .below => if (inside < one.first) {
                        out += one.below;
                    },
                };
            }
            inside = at;
            at = units[at].parent;
        }
        return out;
    }

    /// The header group of table `index`, whose rows `items` are, or its footer group, if it is said again on each sheet: "user agents must repeat header rows and footer rows [...] if avoiding breaks inside [them] [...] and if
    /// they take up to one quarter of the page area" (CSS Tables 3 6.2), and all that is below them has room. Null: these are no such rows.
    fn repeated(self: *const List, index: Index, items: []const Index, which: End) ?Index {
        if (!self.is_paper or items.len < 2 or self.tree.get(index).part() != .table) return null;
        const its = items[if (which == .first) 0 else items.len - 1];
        const box = self.tree.get(its);
        if (box.style.display.box != .internal or box.style.display.internal != @as(@TypeOf(box.style.display.internal), if (which == .first) .table_header_group else .table_footer_group)) return null;
        return if (box.height <= self.tree.page.size(self.tree.sheets.?.window()).height / 4) its else null;
    }

    fn append(self: *List, unit: Unit) Allocator.Error!u32 {
        try self.units.append(self.scratch, unit);
        const own: u32 = @intCast(self.units.items.len - 1);
        if (unit.kind == .beside and self.is_paper) for (self.flows.items[unit.link..][0..unit.count]) |*flow| {
            flow.beside = own;
        };
        return own;
    }

    const Before = struct { appeal: Appeal, forced: bool = false, margin: f64 = 0 };

    /// Box `index`, whose border box has its corner at `corner`.
    fn putBox(self: *List, index: Index, corner: Point, parent: u32, avoid: u32, before: Before) Allocator.Error!void {
        const tree = self.tree;
        const box = tree.get(index);
        const what = self.insideOf(index);
        const ends = corner.y + box.height;
        if (what == .whole) {
            _ = try self.append(.{ .kind = .solid, .appeal = before.appeal, .forced = before.forced, .avoid = avoid, .box = index, .parent = parent, .x = corner.x, .top = corner.y, .bottom = ends, .margin = before.margin, .floats_below = if (box.flags.placed_floats) @max(0, self.lowestFloatIn(index, corner) - ends) else 0 });
            self.floats_end = @max(self.floats_end, ends + self.units.items[self.units.items.len - 1].floats_below);
            return;
        }
        const border = box.border();
        // (Those of a table are inside of its captions: `tableIn`.)
        const has_frame = what != .table or !tree.captions.contains(index);
        const above = if (has_frame) border[top] + box.padding[top] else 0;
        const below = if (has_frame) border[bottom] + box.padding[bottom] else 0;
        const begin = try self.append(.{ .kind = .begin, .appeal = before.appeal, .forced = before.forced, .avoid = avoid, .box = index, .parent = parent, .x = corner.x, .top = corner.y, .bottom = corner.y + above, .margin = before.margin });
        // (What is in a box that is parted stands at its top, whatever has it elsewhere in one that is not: columns.Moves.shifts.)
        const inner: Point = .{ .x = corner.x + border[left] + box.padding[left], .y = corner.y + border[top] + box.padding[top] };
        const inner_top = corner.y + above;
        const inner_bottom = @max(inner_top, ends - below);
        // One that is as high as something else says ends there, wherever its contents do. (But
        // those of one with a box in it that stands across the columns are parted by that.)
        // (What a table or a part of one says of its height is the least of it.)
        const is_high = what != .nothing and switch (box.part()) {
            .none, .caption => self.hasOwnHeight(index) or tree.contentEnd(index) != null,
            .cell => self.isOverRows(index),
            else => false,
        };
        const is_held = is_high or box.style.max_height.kind == .length;
        const holds_across = is_held and what != .columns and tree.breaks_columns and self.holdsAcross(index);
        const is_parted = is_high and holds_across;
        // (One that a largest height holds may be as high as that only with the breaks in it.)
        const most = if (is_high or holds_across or what == .nothing or what == .columns) null else self.mostHeight(index, above + below);
        const is_own = is_high and !is_parted and what != .columns or most != null;
        var beside: u32 = no_unit;
        const in_it = if (self.avoidsBreak(box)) begin else avoid;
        const holds_floats = box.flags.bfc_floats;
        self.units.items[begin].fills = holds_floats;
        self.units.items[begin].holds = block_mod.establishesBfc(tree, box);
        const around = .{ self.floats_end, self.last_float };
        if (holds_floats) self.floats_end, self.last_float = .{ inner_top, no_unit };
        if (is_own) {
            const flow = try self.addFlow(.{ .what = .contents, .box = index, .corner = inner, .parent = begin, .avoid = in_it, .top = inner_top });
            beside = try self.append(.{ .kind = .beside, .how = .inside, .appeal = .last_resort, .avoid = in_it, .box = index, .parent = begin, .link = flow, .count = 1, .top = inner_top, .bottom = inner_top });
        }
        // How far down what is in it goes, without the margins at its end.
        const content_end = if (what == .nothing or is_own) inner_bottom else try self.contents(index, inner, begin, in_it);
        const low = @max(content_end, self.floats_end);
        if (holds_floats) {
            // (Those of a container are in its own columns.)
            if (!is_own and what != .columns) _ = try self.append(.{ .kind = .below, .box = index, .parent = begin, .top = low, .bottom = low });
            self.floats_end, self.last_float = around;
        }
        // (Nor does one end above the floats that its last line is cleared of: `<br clear="all">`.)
        if (!holds_floats and !is_own and !is_high and what == .lines and inner_bottom > content_end + tiny and @abs(inner_bottom - self.floats_end) < 0.01)
            _ = try self.append(.{ .kind = .below, .box = index, .parent = begin, .top = inner_bottom, .bottom = inner_bottom });
        const is_grid = what == .beside and !is_high and box.isGridContainer();
        const least = if (is_high or what == .nothing) inner_bottom - inner_top else if (is_grid) inner_bottom - content_end else @min(inner_bottom - inner_top, self.leastHeight(index, above + below));
        const rests = least > tiny or is_parted or most != null;
        // (What an alignment leaves below the items of a container is no margin.)
        const margins = if (is_grid) 0 else margins: {
            const own = if (box.isItemContainer()) self.marginBelow(index) else if (tree.itemOf(index)) |item| inner.y + item.contents.height - low else self.marginHeld(index, what, below);
            // (One that is less than nothing has the box end above the end of its last item.)
            if (box.isItemContainer() and own < 0) break :margins @min(0, @max(own, inner_bottom - low));
            break :margins @max(0, @min(inner_bottom - low, own));
        };
        if (rests) _ = try self.append(.{ .kind = .rest, .avoid = in_it, .box = index, .parent = begin, .link = beside, .top = if (is_grid) content_end else inner_top, .bottom = inner_bottom, .margin = least, .margin_above = margins, .fills = is_parted, .most = most, .is_below = is_grid });
        // "Between the block-end content edge ... and the block-end edge" there is no place for a
        // break (CSS Fragmentation 3 4.1), but behind a height that may be parted.
        // (The padding of a fieldset is of the box that its contents are in, "the anonymous fieldset content box", and the border is its own: HTML 15.3.12. So a column may end between the two. Chrome 160, Firefox 162 and
        // Safari 27.3.)
        const in_contents = if (box.html_role == .fieldset and !is_high and !is_parted and most == null and !box.style.frames_each_piece and border[bottom] > 0) box.padding[bottom] else 0;
        if (in_contents > 0) _ = try self.append(.{ .kind = .frame, .appeal = .last_resort, .avoid = in_it, .box = index, .parent = begin, .top = ends - below, .bottom = ends - border[bottom] });
        const end = try self.append(.{ .kind = .end, .fills = rests, .appeal = .last_resort, .avoid = in_it, .box = index, .parent = begin, .link = begin, .top = ends - below + in_contents, .bottom = ends });
        self.units.items[begin].link = end;
        if (what == .table and !self.is_paper) try self.repeats_(begin);
        if (box.style.frames_each_piece and (above != 0 or below != 0)) self.has_frames = true;
    }

    /// How far down the floats go that are in box `index`, whose corner is at `corner`, and that are of a formatting context around it: they may stick out of
    /// it, and what holds them is as high as they are (CSS 2 10.6.7), also where the box is not parted.
    fn lowestFloatIn(self: *const List, index: Index, corner: Point) f64 {
        const box = self.tree.get(index);
        const border = box.border();
        var out = -std.math.inf(f64);
        var it = self.tree.children(index);
        while (it.next()) |child| {
            const c = self.tree.get(child);
            const own: Point = .{ .x = corner.x + border[left] + box.padding[left] + c.x, .y = corner.y + border[top] + box.padding[top] + c.y };
            if (c.out_of_flow.isFloat()) out = @max(out, own.y + c.height + c.margin[bottom]) else if (c.flags.placed_floats) out = @max(out, self.lowestFloatIn(child, own));
        }
        return out;
    }

    /// How far below the last of its items their margins go in container `index`.
    fn marginBelow(self: *const List, index: Index) f64 {
        var ends: f64 = 0;
        var low: f64 = 0;
        var it = self.tree.children(index);
        while (it.next()) |child| {
            const c = self.tree.get(child);
            if (!c.inFlow()) continue;
            ends = @max(ends, c.y + c.height);
            low = @max(low, c.y + c.height + c.margin[bottom]);
        }
        return low - ends;
    }

    /// How far below the last of its contents their margins go in box `index`, which is no item: it holds them if its border or its padding is below, or if
    /// it has a formatting context of its own.
    fn marginHeld(self: *const List, index: Index, what: Inside, below: f64) f64 {
        if (what != .blocks or (below <= 0 and !block_mod.establishesBfc(self.tree, self.tree.get(index)))) return 0;
        var last: f64 = 0;
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.tree.get(child).inFlow()) {
            last = self.tree.get(child).result().bottom.sum();
        };
        return last;
    }

    /// How high the content box of box `index` may be at the most, by its style. `frame`: its border and padding above and below.
    fn mostHeight(self: *const List, index: Index, frame: f64) ?f64 {
        const box = self.tree.get(index);
        if (box.style.max_height.kind != .length or box.part() != .none) return null;
        const basis = block_mod.heightAround(box);
        return style_mod.contentSize(box.style, box.style.max_height, basis, if (box.style.box_sizing == .border_box) frame else 0);
    }

    /// How high the content box of box `index` is at the least, whatever is in it: by its style, its ratio (`aspect-ratio`) too, or
    /// as an item of a flex or a grid container. `frame`: its border and padding above and below.
    fn leastHeight(self: *const List, index: Index, frame: f64) f64 {
        const box = self.tree.get(index);
        if (self.tree.itemOf(index)) |item| if (!std.math.isNan(item.given.height)) return item.given.height - frame;
        switch (box.part()) {
            // As high as its cells are, if one is in it alone.
            .row => return if (self.isHeldUp(index)) 0 else box.height,
            .table, .row_group => return 0,
            else => {},
        }
        const basis = block_mod.heightAround(box);
        const least = style_mod.contentSize(box.style, box.style.min_height, basis, if (box.style.box_sizing == .border_box) frame else 0) orelse 0;
        return @max(least, self.heightByRatio(index) orelse 0);
    }

    /// How high the content box of box `index` is by its width, if nothing else says it: no less than that where its contents are less high, and no higher
    /// where these may go over its end.
    fn heightByRatio(self: *const List, index: Index) ?f64 {
        const box = self.tree.get(index);
        if (box.style.aspect_ratio <= 0) return null;
        const border = box.border();
        const width = @max(0, box.width - border[left] - border[right] - box.padding[left] - box.padding[right]);
        return block_mod.ratioHeight(box.style, width, style_mod.sizingExtra(box.style, box.padding, border, true), style_mod.sizingExtra(box.style, box.padding, border, false));
    }

    fn addFlow(self: *List, flow: Flow) Allocator.Error!u32 {
        try self.flows.append(self.scratch, flow);
        return @intCast(self.flows.items.len - 1);
    }

    /// A float, whose border box has its corner at `corner`: it begins where its margin does. It
    /// stands beside a line, or below what ends at `after`, its margins with it, if not below others.
    fn putFloat(self: *List, index: Index, corner: Point, parent: u32, avoid: u32, after: ?f64) Allocator.Error!void {
        const box = self.tree.get(index);
        const margin = box.margin[top];
        const from = corner.y - margin;
        self.floats_end = @max(self.floats_end, corner.y + box.height + box.margin[bottom]);
        const flow = try self.addFlow(.{ .what = .box, .box = index, .corner = corner, .parent = parent, .avoid = avoid, .appeal = .perfect, .margin = margin, .floats = true, .top = from });
        self.last_float = try self.append(.{ .kind = .beside, .how = .float, .on_line = after == null, .above = if (after) |y| if (from > y + tiny) .float else .margins else .other, .box = index, .parent = parent, .link = flow, .count = 1, .earlier = self.last_float, .top = from, .bottom = from });
    }

    /// How the contents of a box may be parted.
    const Inside = enum { nothing, whole, lines, blocks, beside, table, columns };

    fn insideOf(self: *const List, index: Index) Inside {
        const tree = self.tree;
        const box = tree.get(index);
        const style = box.style;
        if (index != self.container) {
            if (box.replaced != .no or box.kind == .atomic_inline) return .whole;
            switch (box.html_role) {
                .input_button, .button, .ticked, .drawing, .frameset, .foreign_object, .list_box => return .whole,
                .other, .root, .body, .table, .cell, .column, .word_break, .alternative, .fieldset, .legend, .option, .drawn_option, .option_group, .group_label, .turned => {},
                // (A formula is one thing to look at, and its parts stand by one baseline.)
                .formula, .space => return .whole,
            }
            // "Scrollable elements", which "the UA may treat as monolithic" (CSS Fragmentation 3
            // 4.1), as Chrome 160 and Firefox 162 do; Safari 27.3 parts one. (No row of a table is
            // one, nor a group of them.)
            // On paper nobody can scroll, and Chrome 160 and Firefox 162 part one there (Safari 27.3 too).
            if ((style_mod.isScrollContainer(style) and !box.part().isBare() and tree.sheets == null) or style.line_clamp != 0 or style.size_containment == .size or style.writing_mode != .horizontal_tb) return .whole;
        }
        // (A list item and an editing host with nothing in them have a line.)
        if (box.first_child == box_tree.none) return if (tree.line_boxes.contains(index)) .lines else .nothing;
        if (index != self.container and tree.columns.contains(index)) return if (self.isNear(index)) .columns else .whole;
        if (box.part() == .table) return .table;
        if (box.isItemContainer() or box.part().isBare()) return .beside;
        var has_inline = false;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (!c.inFlow()) continue;
            if (c.isBlockLevel()) return .blocks;
            has_inline = true;
        }
        return if (has_inline or tree.line_boxes.contains(index)) .lines else .blocks;
    }

    /// Whether container `index` is in no more than two others: the columns of each are tried for every height of those around it.
    fn isNear(self: *const List, index: Index) bool {
        return columns.countAround(self.tree, index) <= 2;
    }

    /// Whether something says how high `box` is.
    fn hasOwnHeight(self: *const List, index: Index) bool {
        const box = self.tree.get(index);
        const style = box.style;
        // (Or its insets do.)
        if (box.out_of_flow.isPositioned() and style.height.kind == .auto) return style.inset[top].kind != .auto and style.inset[bottom].kind != .auto;
        // (An item whose `flex-basis` is its contents' height is as high as those come to.)
        if (style.flex_basis.kind == .content and box.parent != box_tree.none and self.tree.get(box.parent).isFlexContainer()) return false;
        if (style.height.kind == .length and (!style.height.has_percent or !std.math.isNan(box.cache.height))) return true;
        // (Or its width, where its contents may go over its end: `heightByRatio`.)
        return style.aspect_ratio > 0 and style.min_height.kind != .auto;
    }

    /// What is in box `index`, whose content box has its corner at `corner`: where it ends.
    fn contents(self: *List, index: Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        return switch (self.insideOf(index)) {
            .nothing, .whole => corner.y,
            .lines => self.linesIn(index, corner, parent, avoid),
            .blocks => self.blocksIn(index, corner, parent, avoid),
            .beside => self.rowsIn(index, corner, parent, avoid),
            .table => self.tableIn(index, corner, parent, avoid),
            .columns => columns: {
                const box = self.tree.get(index);
                const ends = corner.y + @max(0, box.height - box.border()[top] - box.border()[bottom] - box.padding[top] - box.padding[bottom]);
                try self.inner.append(self.scratch, index);
                try self.inner_units.append(self.scratch, try self.append(.{ .kind = .columns, .appeal = .last_resort, .avoid = avoid, .box = index, .parent = parent, .link = @intCast(self.inner.items.len - 1), .top = corner.y, .bottom = ends }));
                break :columns ends;
            },
        };
    }

    fn blocksIn(self: *List, index: Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        const tree = self.tree;
        var out = corner.y;
        var before = box_tree.none;
        // The break that is asked for behind that one is made before a float, or a positioned box.
        var is_broken = false;
        // Nothing with a height is above, nor a border or a padding, or a formatting context of the box's own.
        var is_nowhere = parent != no_unit and self.units.items[parent].size() <= 0 and !self.units.items[parent].holds;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            const own: Point = .{ .x = corner.x + c.x, .y = corner.y + c.y };
            if (!c.inFlow()) {
                const margin = if (before == box_tree.none) 0 else @max(0, tree.get(before).result().bottom.sum());
                const unit = self.units.items.len;
                if (c.out_of_flow.isFloat()) try self.putFloat(child, own, parent, avoid, out + margin) else try self.meet(child, corner, parent, .inside);
                if (is_broken or before == box_tree.none or !tree.breaks_columns or self.units.items.len == unit) continue;
                if (try self.asks(before, .last) == .always) {
                    self.units.items[unit].forced = true;
                    is_broken = true;
                }
                continue;
            }
            if (self.isAcross(child)) {
                try self.putAcross(child, own, parent);
                before = box_tree.none;
                is_broken = false;
            } else {
                const strut = c.result().top;
                const margins = @max(0, (if (before == box_tree.none) strut else tree.get(before).result().bottom.join(strut)).sum());
                const first: u32 = @intCast(self.units.items.len);
                try self.putBox(child, own, parent, avoid, if (before == box_tree.none) .{ .appeal = .last_resort } else if (is_broken) .{ .appeal = .perfect } else try self.betweenBlocks(before, child));
                // (What has no height there is no place for a break that is asked for: so in Chrome 160, Firefox 162 and Safari 27.3.)
                if (is_nowhere and c.flags.collapses_through) self.units.items[first].forced = false;
                is_nowhere = is_nowhere and c.flags.collapses_through;
                is_broken = false;
                const is_below_float = own.y - out > margins + tiny and (c.style.clear != .none or block_mod.establishesBfc(tree, c));
                self.units.items[first].above = if (is_below_float) .float else .margins;
                // ("If there is a (non-zero) gap": CSS Fragmentation 3 4.1, class C.)
                if (is_below_float and before == box_tree.none) self.units.items[first].appeal = .perfect;
                if (self.is_paper and self.units.items[first].forced) try self.noteSide(first, before, child);
                before = child;
            }
            out = own.y + c.height;
        }
        return out;
    }

    /// Box `index`, whose border box has its corner at `corner`, stands across the columns.
    fn putAcross(self: *List, index: Index, corner: Point, parent: u32) Allocator.Error!void {
        const flow = if (self.is_inner) try self.addFlow(.{ .what = .box, .box = index, .corner = corner, .appeal = .last_resort, .top = corner.y }) else no_unit;
        _ = try self.append(.{ .kind = .across, .box = index, .parent = parent, .link = flow, .x = corner.x, .top = corner.y, .bottom = corner.y + self.tree.get(index).height });
    }

    /// A positioned box is met in the flow of a box whose content box has its corner at `corner`.
    fn meet(self: *List, index: Index, corner: Point, parent: u32, how: Unit.How) Allocator.Error!void {
        const static = self.tree.positioned.get(index) orelse return;
        try self.mets.append(self.scratch, try self.append(.{ .kind = .met, .how = how, .box = index, .parent = parent, .top = corner.y + static.y, .bottom = corner.y + static.y }));
    }

    /// What there is between two boxes, one below the other, or two rows of items.
    fn between(self: *const List, above: []const Index, below: []const Index) Allocator.Error!Before {
        if (!self.tree.breaks_columns) return .{ .appeal = .perfect };
        const after = try self.askedBy(above, .last);
        const before = try self.askedBy(below, .first);
        // "Adjoining margins before the break are truncated, but margins after the break are
        // preserved" (CSS Fragmentation 3 5.2), with those in the box that are one with its own.
        // (So in Firefox 162 and Safari 27.3; in Chrome 160 the columns are as high as with the
        // margins above.)
        if (after == .always or before == .always) return .{
            .appeal = .perfect,
            .forced = true,
            .margin = self.tree.get(below[0]).result().top.sum(),
        };
        return .{ .appeal = if (after == .avoid or before == .avoid) .avoided else .perfect };
    }

    /// `between` of two blocks: on paper "if [...] the end page value of the preceding sibling is not the same as the start page value of the following one, a page break must be generated between them"
    /// (CSS Paged Media 3 8.1).
    fn betweenBlocks(self: *List, above: Index, below: Index) Allocator.Error!Before {
        const out = try self.between(&.{above}, &.{below});
        if (!self.is_paper or out.forced or try self.pageOf(above, .last) == try self.pageOf(below, .first)) return out;
        return .{ .appeal = .perfect, .forced = true, .margin = self.tree.get(below).result().top.sum() };
    }

    /// The page that box `index` begins on, or ends on: that of the first block in it, or of the last one, if it has blocks (8.1, "start page value").
    fn pageOf(self: *List, index: Index, which: End) Allocator.Error!u32 {
        const tree = self.tree;
        var at = index;
        while (tree.get(at).isFrame() and !tree.get(at).style.layout_containment) at = switch (self.insideOf(at)) {
            .lines => lines: {
                const block = self.blockAt(at, which);
                break :lines if (block == box_tree.none) break else block;
            },
            .blocks => blocks: {
                var found = box_tree.none;
                var it = tree.children(at);
                while (it.next()) |child| if (tree.get(child).inFlow()) {
                    found = child;
                    if (which == .first) break;
                };
                break :blocks if (found == box_tree.none) break else found;
            },
            .nothing, .whole, .columns, .beside, .table => break,
        };
        return tree.sheets.?.nameOf(tree, at);
    }

    /// The side of a bound book that the sheet is on which begins with unit `first`, where the box above that or the one below says so: `break-before: right` and its like (CSS Fragmentation 3 3.1).
    fn noteSide(self: *List, first: u32, above: Index, below: Index) Allocator.Error!void {
        const side = self.sideOf(below, .first) orelse self.sideOf(above, .last) orelse return;
        try self.sides.put(self.scratch, first, side);
    }

    /// (By itself, or by the first or the last block in it: `asks`.)
    fn sideOf(self: *const List, index: Index, which: End) ?bool {
        var at = index;
        while (true) {
            const box = self.tree.get(at);
            switch (if (which == .first) box.style.break_before else box.style.break_after) {
                .left => return false,
                .right => return true,
                else => {},
            }
            if (!box.isFrame() or box.style.layout_containment or self.insideOf(at) != .blocks) return null;
            var found = box_tree.none;
            var it = self.tree.children(at);
            while (it.next()) |child| if (self.tree.get(child).inFlow()) {
                found = child;
                if (which == .first) break;
            };
            if (found == box_tree.none) return null;
            at = found;
        }
    }

    /// The page that unit `i` is on where a sheet begins with it.
    pub fn pageAt(self: *List, i: u32) Allocator.Error!u32 {
        const unit = &self.units.items[i];
        if (unit.kind == .begin or unit.kind == .solid) return self.pageOf(unit.box, .first);
        return self.tree.sheets.?.nameOf(self.tree, if (unit.parent != no_unit) self.units.items[unit.parent].box else self.tree.sheets.?.page);
    }

    /// Sheet `n` begins with unit `i`, or that goes on on it from `from` in the one column. What is beside others does not say it for those that come after them in the page.
    pub fn openSheet(self: *List, flow: u32, i: u32, n: u32, from: f64) Allocator.Error!void {
        const unit = &self.units.items[i];
        const begins = (unit.kind == .begin or unit.kind == .solid) and from <= unit.top + tiny;
        try self.tree.sheets.?.open(n, .{ .name = try self.pageAt(i), .begins = if (begins) unit.box + 1 else 0 }, flow == 0);
    }

    const End = enum { first, last };

    /// What is asked for before or after boxes that stand beside one another.
    fn askedBy(self: *const List, boxes: []const Index, which: End) Allocator.Error!LayoutStyle.ColumnBreak {
        var out: LayoutStyle.ColumnBreak = .auto;
        for (boxes) |index| switch (try self.asks(index, which)) {
            .always => return .always,
            .avoid => out = .avoid,
            else => {},
        };
        return out;
    }

    /// Whether no break of these columns is to be in `box`.
    pub fn avoidsBreak(self: *const List, box: *const box_tree.Box) bool {
        return if (self.is_paper) box.style.avoids_page_break else box.style.avoids_break;
    }

    /// What is said of the break of these columns: `break-before: page` is of paper alone, and `column` of any other.
    fn askedHere(self: *const List, own: LayoutStyle.ColumnBreak) LayoutStyle.ColumnBreak {
        return switch (own) {
            .auto, .avoid, .always => own,
            .column => if (self.is_paper) .auto else .always,
            .avoid_column => if (self.is_paper) .auto else .avoid,
            .page, .left, .right => if (self.is_paper) .always else .auto,
            .avoid_page => if (self.is_paper) .avoid else .auto,
        };
    }

    /// What is asked for before or after a box: by itself, or by the first or the last box in it,
    /// or the first or the last row of them, which say it for what they are in (CSS Fragmentation 3
    /// 3.1).
    fn asks(self: *const List, index: Index, which: End) Allocator.Error!LayoutStyle.ColumnBreak {
        const box = self.tree.get(index);
        const own = self.askedHere(if (which == .first) box.style.break_before else box.style.break_after);
        if (own == .always or !box.isFrame() or box.style.layout_containment) return own;
        const inner = switch (self.insideOf(index)) {
            .nothing, .whole, .columns => return own,
            .lines => lines: {
                const block = self.blockAt(index, which);
                break :lines if (block == box_tree.none) return own else try self.asks(block, which);
            },
            .blocks => blocks: {
                var found = box_tree.none;
                var it = self.tree.children(index);
                while (it.next()) |child| if (self.tree.get(child).inFlow()) {
                    found = child;
                    if (which == .first) break;
                };
                break :blocks if (found == box_tree.none) return own else try self.asks(found, which);
            },
            .beside, .table => beside: {
                if (box.part() == .table) if (self.captionAt(index, which)) |caption| break :beside try self.asks(caption, which);
                const items = try self.itemsOf(index);
                if (items.len == 0) return own;
                break :beside try self.askedBy(try self.rowOf(index, items, which), which);
            },
        };
        return if (inner == .auto) own else inner;
    }

    /// The block that the first line of box `index` is, or its last one: none for a line of text.
    fn blockAt(self: *const List, index: Index, which: End) Index {
        const list: []const columns.LineBox = self.tree.line_boxes.get(index) orelse return box_tree.none;
        for (0..list.len) |n| {
            const line = &list[if (which == .first) n else list.len - 1 - n];
            if (line.block != box_tree.none or line.bottom > line.top) return line.block;
        }
        return box_tree.none;
    }

    /// What there is between a line of box `index`, which block `above` is if it is one, and the one below it.
    fn betweenLines(self: *List, index: Index, above: Index, below: Index) Allocator.Error!Before {
        if (self.is_paper and (above != box_tree.none or below != box_tree.none)) {
            const own = try self.tree.sheets.?.nameOf(self.tree, index);
            if ((if (above == box_tree.none) own else try self.pageOf(above, .last)) != if (below == box_tree.none) own else try self.pageOf(below, .first)) return .{ .appeal = .perfect, .forced = true };
        }
        if (!self.tree.breaks_columns or (above == box_tree.none and below == box_tree.none)) return .{ .appeal = .perfect };
        const after: LayoutStyle.ColumnBreak = if (above == box_tree.none) .auto else try self.asks(above, .last);
        const before: LayoutStyle.ColumnBreak = if (below == box_tree.none) .auto else try self.asks(below, .first);
        return .{ .appeal = if (after != .always and before != .always and (after == .avoid or before == .avoid)) .avoided else .perfect, .forced = after == .always or before == .always };
    }

    /// What the container trims of the lines of block container `index`, in each of its columns. "If multiple ancestors specify trimming on the same line box,
    /// the metric used is that of the innermost block container that requests trimming on that side" (CSS Inline 3 6.2): and that one trims its own first and
    /// last line alone, for it is parted by the columns, but where it is a box of its own in each (`box-decoration-break: clone`). Nothing does through a flex or a grid
    /// container, or a table.
    fn trimsAround(self: *const List, index: Index) box_tree.Trims {
        const tree = self.tree;
        const container = tree.get(self.container).style;
        var start: ?bool = null;
        var end: ?bool = null;
        var at = index;
        while (at != self.container) : (at = tree.get(at).parent) {
            const around = tree.get(at);
            if (around.isItemContainer() or around.part() != .none) return .{};
            if (around.style.text_box_trim_start and start == null) start = around.style.frames_each_piece;
            if (around.style.text_box_trim_end and end == null) end = around.style.frames_each_piece;
        }
        return .{ .start = start orelse container.text_box_trim_start, .end = end orelse container.text_box_trim_end };
    }

    pub fn isAcross(self: *const List, index: Index) bool {
        const box = self.tree.get(index);
        return box.style.column_span and columns.spannedBy(self.tree, box) == self.container;
    }

    /// Whether a box in box `index` stands across the columns.
    fn holdsAcross(self: *const List, index: Index) bool {
        if (self.insideOf(index) == .lines) {
            for (self.tree.line_boxes.get(index) orelse &.{}) |*line| if (line.block != box_tree.none and self.isOrHoldsAcross(line.block)) return true;
            return false;
        }
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.isOrHoldsAcross(child)) return true;
        return false;
    }

    fn isOrHoldsAcross(self: *const List, index: Index) bool {
        const box = self.tree.get(index);
        if (box.kind != .block and box.kind != .anonymous_block) return false;
        if (box.style.column_span) return self.isAcross(index);
        return switch (self.insideOf(index)) {
            .blocks, .lines => self.holdsAcross(index),
            else => false,
        };
    }

    /// The caption that table `index` begins or ends with, if one does.
    fn captionAt(self: *const List, index: Index, which: End) ?Index {
        var out: ?Index = null;
        if (!self.tree.captions.contains(index)) return null;
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.isCaption(child, which == .last)) {
            out = child;
            if (which == .first) break;
        };
        return out;
    }

    fn isCaption(self: *const List, index: Index, below: bool) bool {
        const box = self.tree.get(index);
        return box.inFlow() and box.part() == .caption and box.style.caption_bottom == below;
    }

    /// Table `index`, whose content box would have its corner at `corner` without captions: those above it, its own frame with the rows in it, and those
    /// below.
    ///
    /// (Its header may be said again in each column: `repeats_`.)
    fn tableIn(self: *List, index: Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        const tree = self.tree;
        const box = tree.get(index);
        if (!tree.captions.contains(index)) return self.rowsIn(index, corner, parent, avoid);
        const border = box.border();
        const above, const below = tree.captionsOf(index);
        const outer_top = corner.y - border[top] - box.padding[top];
        const rows_top = corner.y + above;
        const items = try self.itemsOf(index);
        const before = try self.captionsIn(index, corner, parent, avoid, &.{}, false);
        const at_break: Before = if (before) |caption| (if (items.len == 0) .{ .appeal = .perfect } else try self.between(&.{caption}, try self.rowOf(index, items, .first))) else .{ .appeal = .last_resort };
        _ = try self.append(.{ .kind = .frame, .appeal = at_break.appeal, .forced = at_break.forced, .avoid = avoid, .box = index, .parent = parent, .top = outer_top + above, .bottom = rows_top, .above = .margins });
        _ = try self.rowsIn(index, corner, parent, avoid);
        const ends = outer_top + box.height - below;
        _ = try self.append(.{ .kind = .frame, .appeal = .last_resort, .avoid = avoid, .box = index, .parent = parent, .top = ends - border[bottom] - box.padding[bottom], .bottom = ends });
        _ = try self.captionsIn(index, corner, parent, avoid, try self.rowOf(index, items, .last), true);
        return outer_top + box.height;
    }

    /// The captions of table `index` that are above it or below it: the last of them. `above`: what the first one is below.
    fn captionsIn(self: *List, index: Index, corner: Point, parent: u32, avoid: u32, above: []const Index, below: bool) Allocator.Error!?Index {
        const tree = self.tree;
        var last: ?Index = null;
        var it = tree.children(index);
        while (it.next()) |child| if (self.isCaption(child, below)) {
            const c = tree.get(child);
            const unit: u32 = @intCast(self.units.items.len);
            const before: []const Index = if (last) |caption| &.{caption} else above;
            try self.putBox(child, .{ .x = corner.x + c.x, .y = corner.y + c.y }, parent, avoid, if (before.len == 0) .{ .appeal = .last_resort } else try self.between(before, &.{child}));
            // (The table holds the margin of the first one.)
            if (before.len != 0) self.units.items[unit].above = .margins;
            last = child;
        };
        return last;
    }

    /// Whether a cell of row `index` is in no other one.
    fn isHeldUp(self: *const List, index: Index) bool {
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.tree.get(child).inFlow() and !self.isOverRows(child)) return true;
        return false;
    }

    /// The items of flex or grid container `index`, or the rows or cells of a table or of a part of one, from the top down.
    fn itemsOf(self: *const List, index: Index) Allocator.Error![]Index {
        const tree = self.tree;
        var items: std.ArrayList(Index) = .empty;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            switch (c.part()) {
                .caption, .column_group, .column => {},
                else => if (c.inFlow()) try items.append(self.scratch, child),
            }
        }
        sorting.stable(Index, items.items, tree, struct {
            fn lessThan(in: *Tree, a: Index, b: Index) bool {
                return in.get(a).y < in.get(b).y;
            }
        }.lessThan);
        return items.items;
    }

    /// Items that stand beside one another: where the highest of them begins, without its margin and with it, and where they end, without theirs and with them.
    const Beside = struct { items: []const Index, y: f64, begins: f64, ends: f64, low: f64 };

    fn besideOf(self: *const List, items: []const Index) Beside {
        const inf = std.math.inf(f64);
        var out: Beside = .{ .items = items, .y = inf, .begins = inf, .ends = -inf, .low = -inf };
        for (items) |item| {
            const c = self.tree.get(item);
            out.y = @min(out.y, c.y);
            out.begins = @min(out.begins, c.y - c.margin[top]);
            out.ends = @max(out.ends, c.y + c.height);
            out.low = @max(out.low, c.y + c.height + c.margin[bottom]);
        }
        return out;
    }

    /// The rows that `items` of box `index` make, from the top down: the lines of a flex container whose lines go across, and elsewhere those that begin before
    /// the ones above them end.
    fn rowsOf(self: *const List, index: Index, items: []Index) Allocator.Error![]const Beside {
        var out: std.ArrayList(Beside) = .empty;
        const box = self.tree.get(index);
        if (box.isFlexContainer() and !goesDown(box.style)) {
            for (try self.itemLinesOf(index)) |line| try out.append(self.scratch, self.besideOf(line));
            sorting.stable(Beside, out.items, {}, struct {
                fn lessThan(_: void, a: Beside, b: Beside) bool {
                    return a.y < b.y;
                }
            }.lessThan);
            return out.items;
        }
        // (An item of a grid is as large as its area, with its margins.)
        const is_grid = box.isGridContainer();
        if (is_grid) sorting.stable(Index, items, self.tree, struct {
            fn lessThan(in: *Tree, a: Index, b: Index) bool {
                return in.get(a).y - in.get(a).margin[top] < in.get(b).y - in.get(b).margin[top];
            }
        }.lessThan);
        var first: usize = 0;
        while (first < items.len) {
            var ends = -std.math.inf(f64);
            var last = first;
            while (last < items.len) : (last += 1) {
                const c = self.tree.get(items[last]);
                const margins: [2]f64 = if (is_grid) .{ c.margin[top], c.margin[bottom] } else .{ 0, 0 };
                if (last != first and c.y - margins[0] >= ends - tiny) break;
                ends = @max(ends, c.y + c.height + margins[1]);
            }
            try out.append(self.scratch, self.besideOf(items[first..last]));
            first = last;
        }
        return out.items;
    }

    /// The first row of `items`, which box `index` has, or the last one.
    fn rowOf(self: *const List, index: Index, items: []Index, which: End) Allocator.Error![]const Index {
        const rows = try self.rowsOf(index, items);
        return if (rows.len == 0) items else rows[if (which == .first) 0 else rows.len - 1].items;
    }

    fn goesDown(style: *const LayoutStyle) bool {
        return style.flex_direction == .column or style.flex_direction == .column_reverse;
    }

    /// The items of a flex or a grid container, or the rows or cells of a table or of a part of one: those beside one another are flows of their own.
    fn rowsIn(self: *List, index: Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        const tree = self.tree;
        const box = tree.get(index);
        const part = box.part();
        var it = tree.children(index);
        while (it.next()) |child| if (tree.get(child).out_of_flow.isPositioned()) try self.meet(child, corner, parent, .row);
        if (box.isFlexContainer() and box.style.flex_wrap != .nowrap and goesDown(box.style)) {
            const lines = try self.itemLinesOf(index);
            if (lines.len > 1) return self.besideLines(index, lines, corner, parent, avoid);
        }
        const items = if (part == .row) try self.cellsIn(index, corner, parent, avoid) else try self.itemsOf(index);
        return self.stack(index, items, corner, parent, avoid);
    }

    /// The items of flex container `index` in its lines: those of each from the top, or from the left.
    fn itemLinesOf(self: *const List, index: Index) Allocator.Error![]const []Index {
        const tree = self.tree;
        const style = tree.get(index).style;
        const goes_down = goesDown(style);
        const is_reversed = if (goes_down) style.flex_direction == .column_reverse else (style.flex_direction == .row_reverse) != (style.direction == .rtl);
        var items: std.ArrayList(Index) = .empty;
        var it = tree.children(index);
        while (it.next()) |child| if (tree.get(child).inFlow()) try items.append(self.scratch, child);
        sorting.stable(Index, items.items, tree, struct {
            fn lessThan(in: *Tree, a: Index, b: Index) bool {
                const one, const other = .{ in.get(a).style, in.get(b).style };
                return if (in.get(in.get(a).parent).style.is_webkit_box) one.box_order < other.box_order else one.order < other.order;
            }
        }.lessThan);
        // Where a box is along the lines, and across them.
        const Extent = struct {
            from: f64,
            to: f64,

            fn of(box: *const box_tree.Box, down: bool) @This() {
                return if (down) .{ .from = box.y, .to = box.y + box.height } else .{ .from = box.x, .to = box.x + box.width };
            }
        };
        var out: std.ArrayList([]Index) = .empty;
        var first: usize = 0;
        var line: Extent = undefined;
        for (items.items, 0..) |item, n| {
            const own: Extent = .of(tree.get(item), goes_down);
            const beside: Extent = .of(tree.get(item), !goes_down);
            if (n == first) line = beside;
            if (n != first and style.flex_wrap != .nowrap) {
                const before: Extent = .of(tree.get(items.items[n - 1]), goes_down);
                const goes_back = if (is_reversed) own.to > before.from + tiny else own.from < before.to - tiny;
                if (goes_back and (beside.from >= line.to - tiny or beside.to <= line.from + tiny)) {
                    try out.append(self.scratch, items.items[first..n]);
                    first = n;
                    line = beside;
                }
            }
            line = .{ .from = @min(line.from, beside.from), .to = @max(line.to, beside.to) };
        }
        if (first < items.items.len) try out.append(self.scratch, items.items[first..]);
        if (is_reversed) for (out.items) |own| std.mem.reverse(Index, own);
        return out.items;
    }

    /// Lines of items that go down stand beside one another: a flow each.
    fn besideLines(self: *List, index: Index, lines: []const []Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        const first: u32 = @intCast(self.flows.items.len);
        var ends: f64 = 0;
        for (lines) |line| {
            _ = try self.addFlow(.{ .what = .items, .box = index, .line = line, .corner = corner, .parent = parent, .avoid = avoid, .appeal = .last_resort, .top = corner.y });
            for (line) |item| ends = @max(ends, self.tree.get(item).y + self.tree.get(item).height);
        }
        _ = try self.append(.{ .kind = .beside, .how = .row, .appeal = .last_resort, .avoid = avoid, .box = index, .parent = parent, .link = first, .count = @intCast(lines.len), .top = corner.y, .bottom = corner.y + ends });
        return corner.y + ends;
    }

    /// `items` of box `index`, from the top down.
    fn stack(self: *List, index: Index, items: []Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        const tree = self.tree;
        const box = tree.get(index);
        const part = box.part();
        const is_grid = box.isGridContainer();
        var out = corner.y;
        var above: ?*const Beside = null;
        const header = self.repeated(index, items, .first);
        const footer = self.repeated(index, items, .last);
        const repeat = self.paper_repeats.items.len;
        if (header != null or footer != null) try self.paper_repeats.append(self.scratch, .{ .table = parent });
        for (try self.rowsOf(index, items)) |*own| {
            const row = own.items;
            if (header) |its| if (above) |other| if (other.items[0] == its) {
                const one = &self.paper_repeats.items[repeat];
                one.header, one.last, one.above = .{ its, @intCast(self.units.items.len - 1), own.y - other.y };
            };
            if (footer) |its| if (above) |other| if (row[0] == its) {
                const one = &self.paper_repeats.items[repeat];
                one.footer, one.first, one.below, one.apart = .{ its, @intCast(self.units.items.len), own.ends - other.ends, own.y - other.ends };
            };
            // (The cells of a row are beside one another even if there is one of them: no column ends among its lines for what is below the row.)
            const is_alone = row.len == 1 and tree.get(row[0]).part() != .cell;
            // (An item of a grid stands in its area, with its margins, wherever that goes; and so do those on a line of a flex container.)
            const y = if (is_grid or (part == .none and !is_alone)) own.begins else own.y;
            // "Between the block-start content edge ... and the block-start margin edge of its first
            // ... child" there is a place for a break "if there is a (non-zero) gap" (CSS
            // Fragmentation 3 4.1).
            // (But not above the first row of a table, whose spacing is a part of its frame. Chrome 160 and
            // Firefox 162 the same; Safari 27.3 ends the column there.)
            var before: Before = if (above != null or (y > tiny and part == .none)) try self.between(if (above) |other| other.items else &.{}, row) else .{ .appeal = .last_resort };
            // (A header by itself is nothing's, and no more a footer.)
            if (above) |other| if (!before.forced and (header != null and other.items[0] == header.? or footer != null and row[0] == footer.?)) {
                before.appeal = before.appeal.worst(.avoided);
            };
            // (Behind a break that is asked for they keep their margins.)
            before.margin = y - own.begins;
            // (What an alignment puts above all of them goes on in the next column.)
            const is_aligned = above == null and part == .none and y > tiny;
            if (is_alone) {
                const c = tree.get(row[0]);
                const first: u32 = @intCast(self.units.items.len);
                try self.putBox(row[0], .{ .x = corner.x + c.x, .y = corner.y + c.y }, parent, avoid, before);
                const unit = &self.units.items[first];
                if (is_grid) {
                    unit.margin = c.y - y;
                    // (In lanes no area goes on in the next column: an item stands at the top there as a block does.)
                    unit.keeps = if (box.style.grid) |its| its.lanes == .none else true;
                } else {
                    if (c.margin[top] > 0) unit.above = .item;
                    if (box.isFlexContainer() and !goesDown(box.style)) unit.how = .row;
                }
                if (is_aligned and own.begins > tiny) unit.above = .space;
            } else {
                const first: u32 = @intCast(self.flows.items.len);
                for (row) |child| {
                    const c = tree.get(child);
                    // (An item on a line of a flex container that begins below the top of that may go on alone.)
                    const is_apart = part == .none and !is_grid and c.y > y + tiny;
                    _ = try self.addFlow(.{ .what = .box, .box = child, .corner = .{ .x = corner.x + c.x, .y = corner.y + c.y }, .parent = parent, .avoid = avoid, .appeal = if (is_apart) .perfect else .last_resort, .top = corner.y + y, .below = c.margin[bottom], .has_margin = !is_grid and c.margin[top] > 0, .stretches = self.isStretched(child), .short = if (is_grid) @max(0, own.low - c.y - c.height - c.margin[bottom]) else 0 });
                }
                _ = try self.append(.{ .kind = .beside, .how = .row, .appeal = before.appeal, .forced = before.forced, .margin = before.margin, .avoid = avoid, .box = index, .parent = parent, .link = first, .count = @intCast(row.len), .top = corner.y + y, .bottom = corner.y + own.low, .above = if (is_aligned) .space else .other });
            }
            out = @max(out, corner.y + own.ends);
            above = own;
        }
        return out;
    }

    /// Whether cell `index` goes on in the rows below its own.
    fn isOverRows(self: *const List, index: Index) bool {
        const box = self.tree.get(index);
        const row = self.tree.get(box.parent);
        return row.part() == .row and box.height > row.height + tiny;
    }

    /// The cells of row `index` that are in no other. One that is over more rows ends where it does, whatever they come to: it stands beside
    /// the others and holds nothing up that is below them.
    fn cellsIn(self: *List, index: Index, corner: Point, parent: u32, avoid: u32) Allocator.Error![]Index {
        const tree = self.tree;
        const items = try self.itemsOf(index);
        const own = try self.scratch.alloc(Index, items.len);
        var count: usize = 0;
        for (items) |cell| {
            const c = tree.get(cell);
            if (!self.isOverRows(cell)) {
                own[count] = cell;
                count += 1;
                continue;
            }
            const at = corner.y + c.y;
            const flow = try self.addFlow(.{ .what = .box, .box = cell, .corner = .{ .x = corner.x + c.x, .y = at }, .parent = parent, .avoid = avoid, .appeal = .last_resort, .top = at });
            _ = try self.append(.{ .kind = .beside, .how = .inside, .appeal = .last_resort, .avoid = avoid, .box = index, .parent = parent, .link = flow, .count = 1, .top = at, .bottom = at });
        }
        return own[0..count];
    }

    /// Whether item `index` is as high as its row is, and no less if that grows.
    fn isStretched(self: *const List, index: Index) bool {
        const item = self.tree.itemOf(index) orelse return false;
        const box = self.tree.get(index);
        if (box.part() == .cell) return true;
        return !std.math.isNan(item.given.height) and box.style.height.kind == .auto and box.style.max_height.kind == .none;
    }

    /// The lines of block container `index`, and the blocks and floats among them.
    fn linesIn(self: *List, index: Index, corner: Point, parent: u32, avoid: u32) Allocator.Error!f64 {
        const tree = self.tree;
        const style = tree.get(index).style;
        const list: []const columns.LineBox = tree.line_boxes.get(index) orelse &.{};
        var aside: std.ArrayList(Index) = .empty;
        var placed: std.ArrayList(Index) = .empty;
        try self.asideOf(index, &aside, &placed);
        var next_placed: usize = 0;
        sorting.stable(Index, placed.items, tree, struct {
            fn lessThan(in: *Tree, a: Index, b: Index) bool {
                return in.positioned.get(a).?.y < in.positioned.get(b).?.y;
            }
        }.lessThan);
        sorting.stable(Index, aside.items, tree, struct {
            fn lessThan(in: *Tree, a: Index, b: Index) bool {
                return in.get(a).y - in.get(a).margin[top] < in.get(b).y - in.get(b).margin[top];
            }
        }.lessThan);
        const units = try self.scratch.alloc(u32, list.len);
        try self.keepBlock(.{ .box = index, .corner = corner, .lines = list, .units = units }, parent);
        // The lines of the block for `orphans` and `widows`: a block in an inline box among them is one, as if it stood on a line, if there is anything of it.
        // (By CSS 2 9.2.1.1 those before it and those behind it are in anonymous blocks of their own. In Chrome 160, Firefox 162 and Safari 27.3 one line
        // behind such a block stays with it where there is room for one.)
        const run = try self.scratch.alloc(u32, list.len);
        const of_run = self.runs.items.len;
        const trims = self.trimsAround(index);
        const edges = if (trims.any()) inline_layout.edgesOf(tree, index) else [2]f64{ 0, 0 };
        if (list.len != 0) try self.runs.append(self.scratch, .{ .units = &.{}, .orphans = style.orphans, .widows = style.widows });
        var counted: usize = 0;
        var empty: std.ArrayList(struct { unit: u32, above: usize }) = .empty;
        var next: usize = 0;
        var end: f64 = 0;
        // (A line with nothing on it is above nothing: that before a block in an inline box.)
        var is_first = true;
        var above = box_tree.none;
        for (list, 0..) |line, n| {
            // (A positioned box is met on the line where it would be, or below the last one.)
            defer end = line.bottom;
            while (next_placed < placed.items.len and n != 0 and tree.positioned.get(placed.items[next_placed]).?.y < end - tiny) : (next_placed += 1) try self.meet(placed.items[next_placed], corner, parent, .inside);
            const before: Before = if (is_first) .{ .appeal = .last_resort } else try self.betweenLines(index, above, line.block);
            is_first = is_first and line.block == box_tree.none and line.bottom <= line.top;
            if (!is_first) above = line.block;
            // (A line that has no room beside a float is below it, and a break may be above the first
            // one then: CSS Fragmentation 3 4.1, "if there is a (non-zero) gap".)
            const is_below_float = line.top > end + tiny;
            // A float goes with the line that it is beside.
            while (next < aside.items.len) : (next += 1) {
                const c = tree.get(aside.items[next]);
                if (c.y - c.margin[top] >= line.bottom - tiny) break;
                const unit = self.units.items.len;
                try self.putFloat(aside.items[next], .{ .x = corner.x + c.x, .y = corner.y + c.y }, parent, avoid, null);
                // (Not where that is below it.)
                self.units.items[unit].on_line = c.y + c.height + c.margin[bottom] > line.top + tiny;
            }
            units[n] = @intCast(self.units.items.len);
            if (line.block != box_tree.none) {
                const c = tree.get(line.block);
                if (self.isAcross(line.block)) {
                    try self.putAcross(line.block, .{ .x = corner.x + c.x, .y = corner.y + c.y }, parent);
                    is_first = true;
                    above = box_tree.none;
                    continue;
                }
                try self.putBox(line.block, .{ .x = corner.x + c.x, .y = corner.y + c.y }, parent, avoid, before);
                if (c.height > 0) {
                    run[counted] = units[n];
                    counted += 1;
                } else try empty.append(self.scratch, .{ .unit = units[n], .above = counted });
                continue;
            }
            _ = try self.append(.{ .kind = .line, .appeal = if (is_below_float) .perfect else before.appeal, .forced = before.forced, .avoid = avoid, .box = index, .parent = parent, .link = @intCast(of_run), .count = @intCast(n), .top = corner.y + line.top, .bottom = corner.y + line.bottom, .above = if (is_below_float) .float else .other });
            if (trims.any() and !std.math.isNan(line.baseline)) {
                const own: [2]f64 = .{ if (trims.start) line.baseline - edges[0] else 0, if (trims.end) line.bottom - line.top - line.baseline - edges[1] else 0 };
                try self.trimmed.put(self.scratch, units[n], own);
                self.most_trimmed = @max(self.most_trimmed, own[0] + own[1]);
            }
            // (One with nothing on it, before a block or where a float is behind a line break, is none that is to be kept with others.)
            if (line.bottom > line.top or list.len == 1) {
                run[counted] = units[n];
                counted += 1;
            }
        }
        if (list.len != 0) self.runs.items[of_run].units = run[0..counted];
        // (Before a block that nothing is of is between the two lines that it stands between, with enough of them on both sides or not. The three browsers.)
        for (empty.items) |one| {
            const unit = &self.units.items[one.unit];
            if (one.above < style.orphans or (one.above < counted and counted - one.above < style.widows)) unit.appeal = unit.appeal.worst(.few_lines);
        }
        for (aside.items[next..]) |child| {
            const c = tree.get(child);
            try self.putFloat(child, .{ .x = corner.x + c.x, .y = corner.y + c.y }, parent, avoid, corner.y);
        }
        for (placed.items[next_placed..]) |child| try self.meet(child, corner, parent, .inside);
        return if (list.len == 0) corner.y else corner.y + list[list.len - 1].bottom;
    }

    fn keepBlock(self: *List, one: Block, parent: u32) Allocator.Error!void {
        try self.blocks.append(self.scratch, one);
        if (parent != no_unit and self.units.items[parent].box == one.box) self.units.items[parent].count = @intCast(self.blocks.items.len);
    }

    /// The floats in `index` that stand among its lines, those in its inline boxes too; and the positioned boxes that are met there.
    fn asideOf(self: *List, index: Index, out: *std.ArrayList(Index), placed: *std.ArrayList(Index)) Allocator.Error!void {
        const tree = self.tree;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.kind == .inline_box) try self.asideOf(child, out, placed);
            if (c.out_of_flow.isFloat()) try out.append(self.scratch, child);
            if (c.out_of_flow.isPositioned() and tree.positioned.contains(child)) try placed.append(self.scratch, child);
        }
    }
};
