//! Table layout (CSS Tables 3; CSS 2 17; GitHub #512): the grid that a table's rows and
//! cells make, how wide its columns and how high its rows are, and where each part is.
//!
//! ONE BOX IS THE TABLE'S, that of its wrapper (CSS 2 17.4): the captions and the table
//! itself, one below the other. The table's own borders and paddings are the box's, though
//! the captions are outside of them: so what is in the box is placed from its content box
//! as in any other, and a caption that is above the table is above that corner. The box has
//! no border for who asks for its padding edge (`Box.edges`; CSSOM View, CSS Tables 3 4.1).
//!
//! A table asks its cells three things, as a flex container asks its items (flex.zig says
//! why each is kept, `box_tree.Item`): how wide their contents are, how high they are at the
//! width that their columns come to, and to be laid out as high as their rows are. A table
//! in a cell that is measured says how high it is, and places nothing.
//!
//! What a row, a group of rows or a column is comes from its cells: such a box is given its
//! place and its size, and no function lays it out. Cells right in a table or in a group are
//! in a row that is no box, and rows right in a table in such a group.
//!
//! APPROXIMATION: the writing mode is horizontal, as everywhere in this layout
//! (GitHub #1431).
//!
//! Read for this, and nothing taken: Blink's table_layout_algorithm.cc and
//! table_layout_utils.cc (BSD), which have the text's algorithm with what it leaves open;
//! Gecko's nsTableFrame.cpp, nsTableRowGroupFrame.cpp and BasicTableLayoutStrategy.cpp (MPL);
//! WebKit's AutoTableLayout.cpp (LGPL).

const std = @import("std");
const sorting = @import("sorting");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const flex = @import("flex.zig");
const style_mod = @import("style.zig");
const table_columns = @import("table_columns.zig");

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Item = box_tree.Item;
const Part = box_tree.Part;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;
const Column = table_columns.Column;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

const nan = std.math.nan(f64);

/// Lay out table `index`, whose own width is in `level`, and its height where that says
/// something.
///
/// (This is on the stack once for each table around, with a call for what is in a cell, and
/// `Table.next` in between: block.Midway says why.)
pub noinline fn layout(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!void {
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const table = try Table.begin(ctx, index, scratch);
    while (true) switch (try table.next(level, available)) {
        .widths => _ = try block.intrinsicContent(ctx, table.asked),
        .layout => _ = try block.layoutBlockLevel(ctx, table.asked, table.offer, table.mode),
        .nothing => return,
    };
}

/// How wide the contents of table `index` are, at the least and at the most (3.9.1: its
/// GRIDMIN and GRIDMAX, and no less than its captions need).
pub noinline fn intrinsic(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const table = try Table.begin(ctx, index, scratch);
    while (try table.toAsk()) |cell| _ = try block.intrinsicContent(ctx, cell);
    var caption: f64 = 0;
    for (table.captions) |box| caption = @max(caption, (try block.intrinsicOuter(ctx, box)).min);
    return table.limits(caption);
}

/// How wide the content box of table `index` is that would be `width` wide with its hidden
/// columns: `visibility: collapse` "causes the entire row or column to be removed from the
/// display" (CSS 2 17.5.5), once all of them have their widths.
/// `known`: of the table, as its own widths were asked.
pub noinline fn shownWidth(ctx: *block.Context, index: Index, width: f64, known: *const block.Known) Allocator.Error!f64 {
    if (!ctx.tree.hides_columns) return width;
    const known_before = ctx.known;
    ctx.known = known.*;
    defer ctx.known = known_before;
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const table = try Table.begin(ctx, index, scratch);
    const hidden = for (table.columns.list) |*column| {
        if (column.hidden) break true;
    } else false;
    if (!hidden) return width;
    while (try table.toAsk()) |cell| _ = try block.intrinsicContent(ctx, cell);
    var caption: f64 = 0;
    for (table.captions) |box| caption = @max(caption, (try block.intrinsicOuter(ctx, box)).min);
    try table.divide(width);
    table.placeColumns(true);
    return @max(table.columnsEnd() + table.spacing[0], table.besideFrame(caption));
}

/// Something in the cell or the caption `index` is another one than when its table was laid
/// out: whether it answers all that it was asked then as it did, so that the table has
/// nothing new to hear. It is laid out then as it was.
pub noinline fn answersAsBefore(ctx: *block.Context, index: Index) Allocator.Error!bool {
    const tree = ctx.tree;
    const before = (tree.itemOf(index) orelse return false).*;
    const box = tree.get(index).*;
    if (!box.flags.laid_out or before.widths_by_height or before.widths_moved or before.measured_before) return false;
    // (Nor does a caption know what it was at another width, as a cell does: `Item.measured_before`.)
    if (box.part() == .caption and isMeasuredElsewhere(tree, box.parent)) return false;
    // (One that was given no place of its own is as large as nothing.)
    if (!std.math.isNan(before.given.height) and (box.width != before.given.width or box.height != before.given.height)) return false;
    const shift = tree.contentShift(index);
    // (A turned box that was made since has no layout to go by.)
    const own = if (box.part() == .cell) tree.turnedIn(index) else box_tree.none;
    const inside: ?Contents = if (own != box_tree.none and tree.itemOf(own) != null) .of(tree, index) else null;
    if (!std.math.isNan(before.least)) {
        const known = ctx.known;
        ctx.known = .{ .box = index };
        const now = try block.intrinsicContent(ctx, index);
        ctx.known = known;
        if (tree.itemOf(index).?.widths_by_height or now.min != before.least or now.max != before.most) return false;
    }
    var offer: block.Available = .{ .width = box.cache.width, .height = null };
    const measured = &before.measured;
    if (box.part() == .cell) {
        tree.itemOf(index).?.offered = .{ .width = measured.given_width, .by_contents = true };
        const measuring = ctx.measuring;
        const restricted = ctx.restricted;
        ctx.measuring = !isOnBaseline(box.style);
        ctx.restricted = if (measured.restricted) index else box_tree.none;
        _ = try block.layoutBlockLevel(ctx, index, offer, .shrink);
        ctx.measuring = measuring;
        ctx.restricted = restricted;
        try keepMeasure(ctx, index, &offer, measured.given_width, measured.restricted);
        // (The table has not heard it.)
        tree.itemOf(index).?.measured_in = 0;
        const now = &tree.itemOf(index).?.measured;
        if (now.width != measured.width or now.height != measured.height or !Item.same(now.baseline, measured.baseline)) return false;
    }
    offer.height = block.numberOrNull(box.cache.height);
    tree.itemOf(index).?.offered = before.given;
    const restricted = ctx.restricted;
    ctx.restricted = if (box.part() == .cell and measured.restricted and !before.given.definite) index else box_tree.none;
    _ = try block.layoutBlockLevel(ctx, index, offer, if (box.flags.mode_shrink) .shrink else .normal);
    ctx.restricted = restricted;
    const now = tree.get(index);
    if (now.width != box.width or now.height != box.height or !std.meta.eql(now.margin, box.margin)) return false;
    if (tree.itemOf(index).?.contents.height != before.contents.height or !Item.same(now.baseline, box.baseline)) return false;
    if (box.part() == .cell and isOnBaseline(box.style) and hasContents(tree, index) != before.held_contents) return false;
    if (own != box_tree.none and (inside == null or !inside.?.isLike(&.of(tree, index)))) return false;
    try tree.setContentShift(ctx.allocator, index, shift);
    return true;
}

/// Whether anything in cell `index` is in its flow: else nothing in it is moved, and a positioned box in it stays where it would be at its top (Chrome 160, Firefox 162 and Safari 27.3).
fn hasContents(tree: *const Tree, index: Index) bool {
    var it = tree.children(tree.insideOf(index));
    while (it.next()) |child| {
        const box = tree.get(child);
        if (!box.out_of_flow.isPositioned() and (box.kind != .text or tree.shownFragments(child).len != 0)) return true;
    }
    return false;
}

/// Whether a cell, or a flex or a grid container, is around table `index`.
pub fn isInContainer(tree: *const Tree, index: Index) bool {
    var up = tree.get(index).parent;
    while (up != box_tree.none) : (up = tree.get(up).parent) {
        const around = tree.get(up);
        if (around.part() == .cell or around.isItemContainer()) return true;
    }
    return false;
}

/// Whether the container of table `index` measured it at another width than it has now, as its item.
fn isMeasuredElsewhere(tree: *const Tree, index: Index) bool {
    const item = tree.itemOf(index) orelse return false;
    return item.measured_before or (!std.math.isNan(item.measured.height) and item.measured.width != tree.get(index).width);
}

/// The rows and the cells of a table, and how many columns they make, for who asks what is beside what (table_borders.zig).
pub const Grid = struct { groups: []const Group, rows: []const Row, cells: []const Cell, columns: []const Column };

/// `general` is the tree's.
pub fn gridOf(tree: *Tree, general: Allocator, scratch: Allocator, index: Index) Allocator.Error!Grid {
    var maker: GridMaker = .{ .tree = tree, .general = general, .allocator = scratch, .fixed = isFixed(tree.nodeStyle(index)) };
    try maker.make(index);
    return .{ .groups = maker.groups.items, .rows = maker.rows.items, .cells = maker.cells.items, .columns = maker.columns.items };
}

/// Whether table `index` has a row, or a cell that has one made for it: `GridMaker` finds one.
pub fn hasRow(tree: *const Tree, index: Index) bool {
    var it = tree.children(index);
    while (it.next()) |child| switch (tree.get(child).part()) {
        .row, .cell => return true,
        .row_group => {
            var rows = tree.children(child);
            while (rows.next()) |row| switch (tree.get(row).part()) {
                .row, .cell => return true,
                else => {},
            };
        },
        else => {},
    };
    return false;
}

/// Cell `index`, just laid out in `offer` with no height given, is so high.
fn keepMeasure(ctx: *const block.Context, index: Index, offer: *const block.Available, width: f64, restricted: bool) Allocator.Error!void {
    const box = ctx.tree.get(index);
    const inside: Contents = .of(ctx.tree, index);
    return flex.remember(ctx, index, .{
        .available_width = offer.width,
        .given_width = width,
        .by_contents = true,
        .restricted = restricted,
        .placed = isOnBaseline(box.style),
        .width = box.width,
        .height = box.height - (inside.laid_out - inside.height),
        .contents = inside.height,
        .baseline = inside.baseline,
    });
}

/// What is in a cell as it was laid out last.
const Contents = struct {
    /// How high it is, and how high the content box was made for it: that is more where the lines of the cell run beside those of the table in another way, whose turned
    /// box is as high as its style says (turned.zig).
    height: f64,
    laid_out: f64,
    /// Where the turned box ends that begins below, from the top of the content box.
    lower_edge: f64 = 0,
    /// How far from the cell's edge at its start the baseline is that the cell is aligned by with others of its row; NaN where nothing is in it. "If there is no
    /// such line box or table-row, the baseline is the bottom of content edge of the cell box" (3.10.2).
    baseline: f64,
    /// Whether that start is the lower edge: its next line is where the table has the one before (`vertical-rl` in `vertical-lr`). `vertical-align` goes by its own lines.
    from_below: bool = false,

    fn of(tree: *const Tree, index: Index) Contents {
        const box = tree.get(index);
        const height = tree.itemOf(index).?.contents.height;
        const own = tree.turnedIn(index);
        const is_beside = own != box_tree.none and !tree.turnOf(own).crosses;
        const inside = if (own == box_tree.none) box else tree.get(own);
        var out: Contents = .{ .height = if (is_beside) tree.itemOf(own).?.contents.height else height, .laid_out = height, .baseline = nan, .from_below = beginsBelow(tree, index) };
        if (out.from_below) out.lower_edge = inside.y + inside.height;
        const start: usize = if (out.from_below) bottom else top;
        const frame = box.padding[start] + box.style.border[start];
        if (hasContents(tree, index)) out.baseline = if (is_beside) frame + (inside.baselineOrNull() orelse out.height) else box.baselineOrNull() orelse frame + height;
        return out;
    }

    /// Whether something in `box` is of its flow. One that holds what is positioned alone is as empty as one that holds nothing, and what is in it stands at its start: Chrome 160 and
    /// Firefox 162.
    fn holdsFlow(tree: *const Tree, box: *const Box) bool {
        var child = box.first_child;
        while (child != box_tree.none) : (child = tree.get(child).next_sibling) if (!tree.get(child).out_of_flow.isPositioned()) return true;
        return false;
    }

    fn beginsBelow(tree: *const Tree, index: Index) bool {
        const own = tree.turnedIn(index);
        return own != box_tree.none and !tree.turnOf(own).crosses and tree.turnOf(own).from_below;
    }

    fn isLike(self: *const Contents, other: *const Contents) bool {
        return self.height == other.height and self.from_below == other.from_below and Item.same(self.baseline, other.baseline);
    }
};

/// Where the contents of a cell stand that is higher than they are: "the behavior of
/// align-content: normal depends on the computed value of vertical-align" (CSS Align 3 5.1.1).
const Place = enum { start, middle, end, baseline };

fn placeOf(style: *const LayoutStyle) Place {
    return switch (style.align_content.position) {
        .normal => switch (style.vertical_align.kind) {
            .top => .start,
            .middle => .middle,
            .bottom => .end,
            // "all other values make it behave as baseline".
            else => .baseline,
        },
        .center, .space_around, .space_evenly => .middle,
        .end, .flex_end, .last_baseline => .end,
        .baseline => .baseline,
        else => .start,
    };
}

fn isOnBaseline(style: *const LayoutStyle) bool {
    return placeOf(style) == .baseline;
}

/// Whether what is in a cell of `style` that is moved up by `align-content` may leave it.
fn isUnsafe(style: *const LayoutStyle) bool {
    return style.align_content.position != .normal and style.align_content.unsafe;
}

/// Whether the columns of a table of `style` are as wide as it and its first row say, not as
/// their contents need (3.5.1: "in fixed mode").
fn isFixed(style: *const LayoutStyle) bool {
    return style.table_layout_fixed and style.width.kind != .auto and style.width.kind != .max_content;
}

/// The px of `length`, if it is one of them alone.
fn lengthOf(length: LayoutLength) ?f64 {
    return if (length.kind == .length and !length.has_percent) @max(0, length.px) else null;
}

/// The percentage that `length` is, if it is no more.
fn percentOf(length: LayoutLength) ?f64 {
    return if (length.kind == .length and length.has_percent and length.step_count == 0 and length.px == 0) @max(0, length.percent) else null;
}

/// How many columns a table has at the most. A cell is over a thousand of them at the most, and a row of a thousand such cells would have a million: what comes
/// after these is in the last one.
const most_columns = 1 << 16;

/// What is asked for next.
const Question = enum { nothing, widths, layout };

pub const Cell = struct {
    box: Index,
    /// Its first column, and how many of them there are under it.
    column: u32,
    columns: u32,
    /// How many of the rows of its group it is over.
    rows: u32,
    /// Its border box: as high as its contents make it, and as a length of its own says.
    contents: f64 = 0,
    own: f64 = 0,
    /// It has such a length.
    is_held: bool = false,
};

const Row = struct {
    /// None for cells that are in no row's box.
    box: Index = box_tree.none,
    group: u32,
    /// Its cells: those that begin in it.
    first: u32,
    count: u32 = 0,
    height: f64 = 0,
    percent: ?f64 = null,
    /// A length or a percentage says how high it is, or a cell of it.
    is_held: bool = false,
    /// A cell begins in it that goes over more rows.
    begins_tall: bool = false,
    hidden: bool = false,
    /// From the top of the table's content box.
    y: f64 = 0,
    /// From its own top.
    baseline: f64 = 0,

    fn isEmpty(self: *const Row) bool {
        return self.height == 0;
    }
};

const Group = struct {
    /// None for rows that are in no group's box.
    box: Index = box_tree.none,
    first: u32,
    count: u32 = 0,
    height: f64 = 0,
    percent: ?f64 = null,
    is_held: bool = false,
    /// It is no header or footer.
    is_body: bool = true,
    hidden: bool = false,
    y: f64 = 0,

    /// Whether there is spacing between it and what is before it: a group without a row takes none (Chrome; Firefox has it), nor does one that is hidden
    /// (Firefox; Chrome has it). The text has the spacing around "visible tracks", which neither has any of (3.11).
    fn isSpaced(self: *const Group) bool {
        return self.count != 0 and !self.hidden;
    }
};

/// A cell that is over more than one row, and how high it is to be.
const Tall = struct {
    first: u32,
    count: u32,
    height: f64,

    /// Those over fewer rows first, inside of others, and else from the top down; the higher one of two over the same.
    fn lessThan(_: void, a: Tall, b: Tall) bool {
        if (a.first == b.first and a.count == b.count) return a.height > b.height;
        if (a.isIn(b)) return true;
        if (b.isIn(a)) return false;
        return a.first < b.first;
    }

    fn isIn(self: Tall, other: Tall) bool {
        return self.first >= other.first and self.first + self.count <= other.first + other.count;
    }
};

/// A table's grid, in the arena of the depth that the table is at.
const Table = struct {
    ctx: *block.Context,
    index: Index,
    allocator: Allocator,
    style: *const LayoutStyle,
    captions: []Index,
    /// Boxes of columns are among its children.
    has_columns: bool = false,
    /// In the order that they stand in: the first header group, the others, the first footer group (3.3.1, 3.10.5).
    groups: []Group,
    rows: []Row,
    cells: []Cell,
    columns: table_columns.Columns,
    /// How wide each column is, and where it begins, from the left of the content box if they go to the right.
    sizes: []f64 = &.{},
    places: []f64 = &.{},
    /// `border-spacing`, across and down.
    spacing: [2]f64,
    /// How wide the content box is.
    width: f64 = 0,
    /// How high the captions are together, above the table and below it.
    above: f64 = 0,
    below: f64 = 0,
    /// It has a height of its own, so that its cells are "considered to have [theirs] specified explicitly" (3.10.6): a percentage of one is of it.
    has_height: bool,

    step: enum { widths, divide, captions, measure, rows, cells } = .widths,
    /// Which cell, caption or row comes next.
    at: usize = 0,
    row: usize = 0,
    /// The box that is asked now, and for what.
    asked: Index = box_tree.none,
    asked_for: enum { nothing, caption, height, place } = .nothing,
    offer: block.Available = .{ .width = 0, .height = null },
    mode: block.WidthMode = .shrink,
    /// `Context.known` as it was.
    known_before: block.Known,
    /// `Context.measuring` and `restricted` as they were before a cell is measured, or laid out.
    measuring: bool = false,
    restricted: Index = box_tree.none,

    /// The grid (3.3.1: "HTML Algorithm", with the parts by their `display`).
    noinline fn begin(ctx: *block.Context, index: Index, scratch: block.Scratch.Level) Allocator.Error!*Table {
        const tree = ctx.tree;
        const allocator = scratch.allocator();
        const style = tree.get(index).style;
        const self = try allocator.create(Table);
        self.* = .{
            .ctx = ctx,
            .index = index,
            .allocator = allocator,
            .style = style,
            .captions = &.{},
            .groups = &.{},
            .rows = &.{},
            .cells = &.{},
            .columns = .{ .list = &.{}, .fixed = isFixed(style), .spacing = style.border_spacing[0] },
            .spacing = style.border_spacing,
            .has_height = style.height.kind != .auto,
            .known_before = ctx.known,
        };
        var maker: GridMaker = .{ .tree = tree, .general = ctx.allocator, .allocator = allocator, .fixed = self.columns.fixed, .ctx = ctx };
        try maker.make(index);
        self.captions = maker.captions.items;
        self.groups = maker.groups.items;
        self.rows = maker.rows.items;
        self.cells = maker.cells.items;
        self.columns.list = maker.columns.items;
        self.has_columns = maker.has_columns;
        return self;
    }

    // ------------------------------------------------------------------
    // How wide the columns are (3.8, 3.9)
    // ------------------------------------------------------------------

    /// The next cell that is asked how wide its contents are; null once the columns have heard all of them (`heard`).
    fn toAsk(self: *Table) Allocator.Error!?Index {
        const tree = self.ctx.tree;
        const cells = self.telling();
        while (self.at < cells.len) {
            const cell = &cells[self.at];
            self.at += 1;
            if (!self.asksWidths(cell)) continue;
            const item = tree.itemOf(cell.box).?;
            // (`intrinsicContent` asks again whether it holds.)
            if (item.widths_hold and !item.widths_by_height) continue;
            return cell.box;
        }
        self.at = 0;
        try self.hear();
        return null;
    }

    /// The cells that say something of their columns: all of them, and in fixed mode those of the first row.
    fn telling(self: *const Table) []const Cell {
        if (!self.columns.fixed) return self.cells;
        return if (self.rows.len == 0) &.{} else self.cells[self.rows[0].first..][0..self.rows[0].count];
    }

    /// Whether that is of its contents: never in fixed mode, but where the table's width is of them.
    fn asksWidths(self: *const Table, cell: *const Cell) bool {
        if (!self.columns.fixed) return true;
        return self.style.width.kind != .length and lengthOf(self.ctx.tree.get(cell.box).style.width) == null;
    }

    /// The columns hear what each cell asks for.
    noinline fn hear(self: *Table) Allocator.Error!void {
        var wide: std.ArrayList(table_columns.Wide) = .empty;
        for (self.telling()) |*cell| {
            const asked = self.askedBy(cell);
            if (cell.columns > 1) {
                try wide.append(self.allocator, .{ .asked = asked, .first = cell.column, .count = cell.columns });
                continue;
            }
            self.columns.hearCell(cell.column, asked);
        }
        try self.columns.hear(wide.items, self.allocator);
    }

    /// 3.8.2: the "outer min-content" and "outer max-content" widths of `cell`, and the percentage it asks for. (Its paddings in percent are none
    /// here, CSS Sizing 3 5.2.1.)
    fn askedBy(self: *const Table, cell: *const Cell) table_columns.Asked {
        const tree = self.ctx.tree;
        const style = tree.get(cell.box).style;
        const pad = style_mod.paddings(style, 0);
        const frame = pad[left] + pad[right] + style.border[left] + style.border[right];
        const border_box = style.box_sizing == .border_box;
        const width = outer(lengthOf(style.width), frame, border_box);
        const least = outer(lengthOf(style.min_width), frame, border_box);
        const most: ?f64 = if (outer(lengthOf(style.max_width), frame, border_box)) |m| @max(m, least orelse 0) else null;
        var percent = percentOf(style.width);
        if (percent != null) if (percentOf(style.max_width)) |p| {
            percent = @min(percent.?, p);
        };
        const contents: block.Intrinsic = if (self.asksWidths(cell)) contents: {
            const item = tree.itemOf(cell.box).?;
            break :contents .{ .min = item.least + frame, .max = item.most + frame };
        } else .{ .min = frame, .max = frame };
        var min: f64 = 0;
        if (!self.columns.fixed) {
            min = @max(contents.min, least orelse 0);
            // The table cell nowrap minimum width calculation quirk (Quirks Mode 3.9).
            if (width) |w| if (tree.spanOf(cell.box).nowrap) {
                min = @max(min, w);
            };
        }
        const max = @min(width orelse contents.max, most orelse std.math.inf(f64));
        min = @min(min, most orelse min);
        return .{
            .min = min,
            .max = @max(min, max),
            .percent = percent,
            .frame = if (self.columns.fixed and percent != null and !border_box) frame else 0,
            .constrained = width != null,
        };
    }

    fn outer(length: ?f64, frame: f64, border_box: bool) ?f64 {
        const own = length orelse return null;
        return if (border_box) @max(own, frame) else own + frame;
    }

    /// Of the content box; the captions need `caption` for theirs, with their margins.
    fn limits(self: *const Table, caption: f64) Allocator.Error!block.Intrinsic {
        const has_percent = for (self.columns.list) |*column| {
            if (column.percent != null) break true;
        } else false;
        const grid = self.columns.limits(has_percent and try self.isByPercent());
        const least = self.besideFrame(caption);
        // (A table in fixed mode whose width is a percentage is as wide as it can be where what it is in is as wide as it.)
        const most = if (self.columns.fixed and self.style.width.has_percent) table_columns.as_wide_as_can_be else grid.max;
        return .{ .min = @max(grid.min, least), .max = @max(most, grid.min, least) };
    }

    /// `width`, that of the wrapper, without the borders and the paddings of the table.
    fn besideFrame(self: *const Table, width: f64) f64 {
        const pad = style_mod.paddings(self.style, 0);
        return @max(0, width - pad[left] - pad[right] - self.style.border[left] - self.style.border[right]);
    }

    /// Whether the largest width of the table makes the percentages of its columns true: not where a cell, or a flex or a grid container around it
    /// asks for that ("in order to avoid cyclic percentages", Blink's TableNode::AllowColumnPercentages; Gecko's IntrinsicISizes has the same).
    fn isByPercent(self: *const Table) Allocator.Error!bool {
        if (self.style.width.kind == .max_content) return false;
        const tree = self.ctx.tree;
        const up = tree.get(self.index).parent;
        // (An item has one answer, for its container and for itself: it is kept, `box_tree.Item`. So has a turned box.)
        if (self.ctx.known.box == self.index and (up == box_tree.none or !tree.get(up).isItemContainer()) and tree.get(self.index).html_role != .turned) return true;
        const is_inside = isInContainer(tree, self.index);
        // (Should that change it is asked again: incremental.zig `markPercentTables`.)
        try tree.percent_tables.put(self.ctx.allocator, self.index, is_inside);
        return !is_inside;
    }

    /// The columns share the content box, which is `width` with those that are hidden, and each has its place without them.
    fn divide(self: *Table, width: f64) Allocator.Error!void {
        self.sizes = try self.allocator.alloc(f64, self.columns.list.len);
        self.places = try self.allocator.alloc(f64, self.columns.list.len);
        self.columns.divide(width, self.sizes);
        self.placeColumns(false);
    }

    /// Where each column begins. One that nothing begins in, and with `hide` a hidden one, has no room and no spacing.
    fn placeColumns(self: *Table, hide: bool) void {
        var x = self.spacing[0];
        var first = true;
        for (self.columns.list, self.sizes, self.places) |*column, *size, *begins| {
            if ((column.merges and size.* == 0) or (hide and column.hidden)) {
                size.* = 0;
                begins.* = x;
                continue;
            }
            if (!first) x += self.spacing[0];
            first = false;
            begins.* = x;
            x += size.*;
        }
    }

    fn widthOfRows(self: *const Table) f64 {
        return if (self.columns.list.len == 0) self.width else @max(0, self.width - 2 * self.columns.spacing);
    }

    fn columnsEnd(self: *const Table) f64 {
        const count = self.places.len;
        return if (count == 0) 0 else self.places[count - 1] + self.sizes[count - 1];
    }

    /// Where the columns from `first` on begin, `count` of them, and how wide they are with what is between them.
    fn across(self: *const Table, first: usize, count: usize) struct { f64, f64 } {
        const last = @min(first + count, self.places.len) - 1;
        return .{ self.places[first], self.places[last] + self.sizes[last] - self.places[first] };
    }

    // ------------------------------------------------------------------
    // The steps
    // ------------------------------------------------------------------

    /// What was asked last is heard, and the steps go on to where a box is asked again: `asked`. Nothing once each part has its place, or where no more
    /// than the table's own height is asked.
    noinline fn next(self: *Table, level: *block.Midway, available: *const block.Available) Allocator.Error!Question {
        const tree = self.ctx.tree;
        try self.listen();
        while (true) switch (self.step) {
            .widths => {
                // A height that is of what is around a cell is looked for no further up than here, and no box above this one is laid out again for what a
                // cell was asked (`flex.layOutAfter`).
                self.ctx.known = .{ .box = self.index, .height = level.child_available.height, .quirk_height = level.child_available.quirk_height };
                if (try self.toAsk()) |cell| {
                    self.asked = cell;
                    return .widths;
                }
                self.ctx.known = self.known_before;
                self.step = .divide;
            },
            .divide => {
                self.width = level.child_available.width;
                try self.divide(level.grid_width);
                // (The columns are as wide as the cells say now. Who only asks how wide the table's contents are leaves it at that: `intrinsic`.)
                for (self.cells) |*cell| tree.itemOf(cell.box).?.widths_moved = false;
                self.offer = .{ .width = tree.get(self.index).width, .height = null };
                self.mode = .normal;
                self.step = .captions;
            },
            .captions => {
                if (self.at < self.captions.len) {
                    self.asked = self.captions[self.at];
                    self.at += 1;
                    self.asked_for = .caption;
                    tree.itemOf(self.asked).?.offered = .{};
                    return .layout;
                }
                self.at = 0;
                // A percentage of a cell's is of how wide its row is (Chrome and Firefox).
                self.offer = .{ .width = self.widthOfRows(), .height = null };
                self.mode = .shrink;
                self.step = .measure;
            },
            .measure => {
                while (self.at < self.cells.len) {
                    const cell = &self.cells[self.at];
                    if (self.toMeasure(cell)) return .layout;
                    self.measured(cell);
                    self.at += 1;
                }
                self.at = 0;
                self.step = .rows;
            },
            .rows => {
                try self.measureRows();
                if (try self.finishHeights(level, available)) return .nothing;
                self.placeColumns(true);
                try self.placeTracks();
                self.step = .cells;
            },
            .cells => {
                while (self.row < self.rows.len) {
                    const row = &self.rows[self.row];
                    if (self.at < row.first + row.count) {
                        self.give(&self.cells[self.at]);
                        self.asked_for = .place;
                        return .layout;
                    }
                    try self.alignCells(row);
                    self.row += 1;
                }
                level.flow.baseline = self.ownBaselineOf(level.child_available.baseline);
                return .nothing;
            },
        };
    }

    fn listen(self: *Table) Allocator.Error!void {
        const ctx = self.ctx;
        const asked_for = self.asked_for;
        self.asked_for = .nothing;
        switch (asked_for) {
            .nothing => {},
            .caption => self.stackCaption(self.asked),
            .height => {
                ctx.measuring = self.measuring;
                ctx.restricted = self.restricted;
                try keepMeasure(ctx, self.asked, &self.offer, ctx.tree.itemOf(self.asked).?.offered.width, self.isRestricted(ctx.tree.get(self.asked).style));
            },
            .place => {
                ctx.restricted = self.restricted;
                self.place(&self.cells[self.at]);
                self.at += 1;
            },
        }
    }

    /// 3.11: a caption is below those before it on its side. Its place from there is told when the table has its height (`placeCaptions`).
    fn stackCaption(self: *Table, index: Index) void {
        const box = self.ctx.tree.get(index);
        self.ctx.tree.itemOf(index).?.widths_moved = false;
        const side = if (box.style.caption_bottom) &self.below else &self.above;
        box.y = side.* + box.margin[top];
        side.* += box.margin[top] + box.height + box.margin[bottom];
    }

    // ------------------------------------------------------------------
    // How high the rows are (3.10)
    // ------------------------------------------------------------------

    /// Whether `cell` is laid out to know how high it is at its width: if so, `asked` and `offer` say how.
    fn toMeasure(self: *Table, cell: *const Cell) bool {
        const ctx = self.ctx;
        const record = ctx.tree.itemOf(cell.box).?;
        const style = ctx.tree.get(cell.box).style;
        _, const width = self.across(cell.column, cell.columns);
        const restricted = self.isRestricted(style);
        if (flex.wasMeasured(ctx.tree, cell.box, &.{ .available_width = self.offer.width, .given_width = width, .by_contents = true, .restricted = restricted, .placed = isOnBaseline(style) })) return false;
        self.asked = cell.box;
        self.asked_for = .height;
        record.offered = .{ .width = width, .by_contents = true };
        self.measuring = ctx.measuring;
        self.restricted = ctx.restricted;
        // (Where its line is only a layout says.)
        ctx.measuring = !isOnBaseline(style);
        ctx.restricted = if (restricted) cell.box else box_tree.none;
        return true;
    }

    /// Whether a length says how high a cell of `style` is, or the table: what scrolls in it and has a percentage of its height takes no room then.
    fn isRestricted(self: *const Table, style: *const LayoutStyle) bool {
        return self.has_height or lengthOf(style.height) != null;
    }

    /// `cell` is as high as its measure and its style say.
    fn measured(self: *Table, cell: *Cell) void {
        const box = self.ctx.tree.get(cell.box);
        const style = box.style;
        cell.contents = self.ctx.tree.itemOf(cell.box).?.measured.height;
        const height = lengthOf(style.height) orelse return;
        const pad = style_mod.paddings(style, self.offer.width);
        const frame = pad[top] + pad[bottom] + style.border[top] + style.border[bottom];
        // The table cell height box sizing quirk (Quirks Mode 3.8).
        cell.own = outer(height, frame, style.box_sizing == .border_box or self.ctx.quirks == .quirks).?;
        cell.is_held = true;
    }

    /// "The minimum height of a row", of each of them (3.10.2), and of the groups.
    noinline fn measureRows(self: *Table) Allocator.Error!void {
        const tree = self.ctx.tree;
        var tall: std.ArrayList(Tall) = .empty;
        for (self.groups) |*group| {
            tall.clearRetainingCapacity();
            var percents: f64 = 0;
            for (self.rows[group.first..][0..group.count], group.first..) |*row, at| {
                try self.measureRow(row, @intCast(at), &tall);
                if (row.percent) |*percent| {
                    percent.* = @min(percent.*, 100 - percents);
                    percents += percent.*;
                }
            }
            sorting.stable(Tall, tall.items, {}, Tall.lessThan);
            for (tall.items) |*cell| self.grow(self.rows[cell.first..][0..cell.count], cell.height, true, null);
            group.height = self.heightOf(group);
            if (group.box == box_tree.none) continue;
            const height = tree.get(group.box).style.height;
            group.percent = percentOf(height);
            group.is_held = group.percent != null or lengthOf(height) != null;
            const own = lengthOf(height) orelse continue;
            if (own <= group.height) continue;
            self.grow(self.rows[group.first..][0..group.count], own, false, own);
            group.height = own;
        }
    }

    /// The rows of `group`, and what is between them.
    fn heightOf(self: *const Table, group: *const Group) f64 {
        var height: f64 = 0;
        for (self.rows[group.first..][0..group.count]) |*row| height += row.height;
        return height + self.between(group.count);
    }

    /// The spacing between `count` rows. (There is none in a table without a column.)
    fn between(self: *const Table, count: usize) f64 {
        if (count == 0) return 0;
        return @as(f64, @floatFromInt(count - 1)) * self.down();
    }

    fn down(self: *const Table) f64 {
        return if (self.columns.list.len == 0) 0 else self.spacing[1];
    }

    fn measureRow(self: *Table, row: *Row, index: u32, tall: *std.ArrayList(Tall)) Allocator.Error!void {
        const tree = self.ctx.tree;
        var height: f64 = 0;
        // (Of those that begin above, and of those that begin below: they share none, "baseline-sharing group", CSS Align 3 9.3.)
        var ascent: [2]?f64 = .{ null, null };
        var descent: [2]?f64 = .{ null, null };
        for (self.cells[row.first..][0..row.count]) |*cell| {
            const style = tree.get(cell.box).style;
            const least = @max(cell.contents, cell.own);
            if (baselineOf(tree, cell)) |baseline| {
                const at = @intFromBool(Contents.beginsBelow(tree, cell.box));
                ascent[at] = @max(ascent[at] orelse baseline, baseline);
                // (What is below its baseline may go on in the next row.)
                if (cell.rows == 1) descent[at] = @max(descent[at] orelse cell.contents - baseline, cell.contents - baseline);
            }
            if (cell.rows > 1) {
                row.begins_tall = true;
                try tall.append(self.allocator, .{ .first = index, .count = cell.rows, .height = least });
                continue;
            }
            height = @max(height, least);
            if (cell.is_held) row.is_held = true;
            if (percentOf(style.height)) |percent| {
                row.is_held = true;
                row.percent = @max(row.percent orelse 0, percent);
            }
        }
        if (row.box != box_tree.none) {
            const own = tree.get(row.box).style.height;
            if (percentOf(own)) |percent| {
                row.is_held = true;
                row.percent = @max(row.percent orelse 0, percent);
            } else if (lengthOf(own)) |length| {
                row.is_held = true;
                height = @max(height, length);
            }
        }
        for (ascent, descent) |above, below| if (above) |a| {
            // (Less than nothing where a line leaves its cell: the row need not reach down to that.)
            height = @max(height, a + (below orelse 0));
        };
        row.height = height;
    }

    /// The baseline of `cell` as it was measured, if it is aligned by that.
    fn baselineOf(tree: *const Tree, cell: *const Cell) ?f64 {
        if (!isOnBaseline(tree.get(cell.box).style)) return null;
        const baseline = tree.itemOf(cell.box).?.measured.baseline;
        return if (std.math.isNan(baseline)) null else baseline;
    }

    /// Makes `rows` as high as `height` together, with what is between them (3.10.5; the text has no more of it than a "TODO", and the browsers do as
    /// csswg-drafts#4418 has it): those with a percentage of `basis` up to that, then, for a cell that is `over` them, the ones where others begin, evenly;
    /// then those that nothing is said of, by how high they are; empty ones, if the rest has its height said; and else all of them.
    fn grow(self: *const Table, rows: []Row, height: f64, over: bool, basis: ?f64) void {
        if (rows.len == 0) return;
        var sum: f64 = 0;
        var missing: f64 = 0;
        var begins: f64 = 0;
        var free_height: f64 = 0;
        var empty: f64 = 0;
        var free_empty: f64 = 0;
        var held: f64 = 0;
        for (rows, 0..) |*row, i| {
            sum += row.height;
            if (over and i != 0 and row.begins_tall) begins += 1;
            const lacks = lacksOf(row, basis);
            missing += lacks;
            if (row.isEmpty() and lacks == 0) {
                empty += 1;
                if (!isHeld(row, basis)) free_empty += 1;
            } else if (isHeld(row, basis)) held += 1 else free_height += row.height;
        }
        var rest = height - self.between(rows.len) - sum;
        if (rest <= 0) return;
        if (missing > 0) {
            const some = @min(rest, missing);
            for (rows) |*row| row.height += some * lacksOf(row, basis) / missing;
            sum += some;
            rest -= some;
            if (rest <= 0) return;
        }
        const count: f64 = @floatFromInt(rows.len);
        if (begins > 0) {
            for (rows[1..]) |*row| if (row.begins_tall) {
                row.height += rest / begins;
            };
        } else if (free_height > 0) {
            for (rows) |*row| if (!isHeld(row, basis)) {
                row.height += rest * row.height / free_height;
            };
        } else if (over and empty == count) {
            rows[rows.len - 1].height += rest;
        } else if (!over and empty > 0 and empty + held == count) {
            for (rows) |*row| if (row.isEmpty() and (free_empty == 0 or !isHeld(row, basis))) {
                row.height = rest / if (free_empty == 0) empty else free_empty;
            };
        } else if (sum > 0) for (rows) |*row| {
            row.height += rest * row.height / sum;
        };
    }

    /// How much `row` lacks of its percentage of `basis`.
    fn lacksOf(row: *const Row, basis: ?f64) f64 {
        const whole = basis orelse return 0;
        return @max(0, (row.percent orelse return 0) * whole / 100 - row.height);
    }

    fn isHeld(row: *const Row, basis: ?f64) bool {
        return row.is_held and (row.percent == null or basis != null);
    }

    /// 3.10.1: the table is as high as its rows, or as it is said to be if that is more, which the rows have then. Whether that is all that is asked.
    noinline fn finishHeights(self: *Table, level: *block.Midway, available: *const block.Available) Allocator.Error!bool {
        const ctx = self.ctx;
        var sum: f64 = 0;
        var around: f64 = 0;
        for (self.groups) |*group| {
            sum += group.height;
            if (group.isSpaced()) around += self.down() + if (around == 0) self.down() else 0;
        }
        // (A table without a column is as high as its rows are, which stand one below the other; but the spacing that they would have is none of theirs where the
        // table is higher. The text has such a table as high as it says itself, 3.2 step 2 B: docs/deviations.md.)
        if (self.columns.list.len == 0 and self.groups.len != 0) {
            around = self.spacing[1];
            for (self.groups) |*group| around += self.spacing[1] * @as(f64, @floatFromInt(@max(1, group.count)));
        }
        var asked = self.askedHeight(level, available);
        // In quirks mode a table with nothing in it has no height of its own (Chrome, Firefox and Safari).
        if (ctx.quirks == .quirks and self.groups.len == 0) asked = 0;
        if (self.groups.len != 0 and asked - around > sum) self.growGroups(asked - around, sum);
        // What is hidden takes no room, nor what is between it and the next, and the table is so much less high.
        for (self.rows) |*row| if (row.hidden) {
            asked = @max(0, asked - row.height - if (self.rows.len > 1) self.down() else 0);
            row.height = 0;
        };
        const height = @max(self.placeRows(), asked);
        const caption = self.above + self.below;
        level.content_height = caption + height;
        level.flow = .{ .end = level.content_height, .trailing = .{}, .collapses_through = false, .baseline = null };
        if (caption != 0 or self.captions.len != 0) try ctx.tree.captions.put(ctx.allocator, self.index, .{ self.above, self.below }) else if (ctx.tree.captions.count() != 0) _ = ctx.tree.captions.swapRemove(self.index);
        self.placeCaptions(level.frame_v + height);
        if (!ctx.measuring or self.cells.len == 0) return false;
        ctx.unfinished += 1;
        // It has one, wherever that is (block.Midway.finish asks for a list item).
        level.flow.baseline = 0;
        return true;
    }

    /// How high the content box of the table itself is to be, without its captions: at the least, whatever its rows come to.
    fn askedHeight(self: *const Table, level: *const block.Midway, available: *const block.Available) f64 {
        if (self.ctx.tree.itemOf(self.index)) |item| if (!std.math.isNan(item.offered.height)) return @max(0, level.specified_height.? - self.above - self.below);
        // (What its ratio makes of its width is one of these: CSS Sizing 4 4.)
        return block.withinHeight(self.style, level.specified_height orelse level.ratio_height orelse 0, available.height, level.extra_v, null);
    }

    /// The groups are as high as `height` together, `sum` without that: those with a percentage up to it first, and what is left goes to the bodies, if
    /// there are any - to those that nothing is said of, else the ones with a length, else the ones with a percentage, by how high they are.
    fn growGroups(self: *Table, height: f64, sum: f64) void {
        var used = sum;
        var by_percent: f64 = 0;
        for (self.groups) |*group| by_percent += @max(0, (group.percent orelse 0) * height / 100 - group.height);
        if (by_percent > 0) {
            const some = @min(by_percent, height - used);
            for (self.groups) |*group| group.height += some * @max(0, (group.percent orelse 0) * height / 100 - group.height) / by_percent;
            used += some;
        }
        const rest = height - used;
        if (rest > 0) {
            const has_body = for (self.groups) |*group| {
                if (group.is_body) break true;
            } else false;
            const Kind = enum { automatic, length, percent };
            const kindOf = struct {
                fn f(group: *const Group) Kind {
                    return if (group.percent != null) .percent else if (group.is_held) .length else .automatic;
                }
            }.f;
            for ([_]Kind{ .automatic, .length, .percent }) |kind| {
                var count: f64 = 0;
                var heights: f64 = 0;
                for (self.groups) |*group| if (kindOf(group) == kind and (group.is_body or !has_body)) {
                    count += 1;
                    heights += group.height;
                };
                if (count == 0) continue;
                for (self.groups) |*group| if (kindOf(group) == kind and (group.is_body or !has_body)) {
                    group.height += if (heights > 0) rest * group.height / heights else rest / count;
                };
                break;
            }
        }
        for (self.groups) |*group| self.grow(self.rows[group.first..][0..group.count], group.height, false, group.height);
    }

    // ------------------------------------------------------------------
    // Where each part is (3.11)
    // ------------------------------------------------------------------

    /// The rows and the groups have their places, from the top of the content box: how high that is with what is around them.
    fn placeRows(self: *Table) f64 {
        var y: f64 = 0;
        var end: f64 = 0;
        var has_spacing = false;
        for (self.groups) |*group| {
            const spaced = group.isSpaced();
            if (spaced) has_spacing = true;
            group.y = y + if (spaced) self.down() else 0;
            var at = group.y;
            var first = true;
            for (self.rows[group.first..][0..group.count]) |*row| {
                if (!row.hidden and !first) at += self.down();
                if (!row.hidden) first = false;
                row.y = at + self.above;
                at += row.height;
            }
            if (group.count != 0) group.height = at - group.y;
            y = group.y + group.height;
            end = y;
            group.y += self.above;
        }
        return end + if (has_spacing) self.down() else 0;
    }

    /// The captions stand above the table and below it, whose borders and paddings are the box's: `height` is that of the table with them.
    fn placeCaptions(self: *Table, height: f64) void {
        const tree = self.ctx.tree;
        const around = tree.get(self.index);
        const border = around.border();
        for (self.captions) |index| {
            const box = tree.get(index);
            box.x = box.margin[left] - border[left] - around.padding[left];
            box.y += (if (box.style.caption_bottom) self.above + height else 0) - border[top] - around.padding[top];
        }
    }

    fn isRightToLeft(self: *const Table) bool {
        return self.style.direction == .rtl;
    }

    /// Where something begins that is `width` wide and `x` from where the columns begin, from the left of the content box.
    fn fromLeft(self: *const Table, x: f64, width: f64) f64 {
        return if (self.isRightToLeft()) self.width - x - width else x;
    }

    /// The rows, the groups and the columns are boxes too, and the parent of each says where it is from.
    noinline fn placeTracks(self: *Table) Allocator.Error!void {
        const tree = self.ctx.tree;
        const x = if (self.columns.list.len == 0) 0 else self.columns.spacing;
        const wide = self.widthOfRows();
        for (self.groups) |*group| {
            if (group.box != box_tree.none) try self.settle(group.box, .{ .x = x, .y = group.y, .width = wide, .height = group.height });
            for (self.rows[group.first..][0..group.count]) |*row| if (row.box != box_tree.none) {
                const in_group = group.box != box_tree.none;
                try self.settle(row.box, .{ .x = if (in_group) 0 else x, .y = row.y - if (in_group) group.y else 0, .width = wide, .height = row.height });
            };
        }
        if (self.has_columns) {
            const last = if (self.groups.len == 0) null else &self.groups[self.groups.len - 1];
            const first_y = if (self.groups.len == 0) self.above else self.groups[0].y;
            const height = if (last) |group| group.y + group.height - first_y else 0;
            var it = tree.children(self.index);
            var at: usize = 0;
            while (it.next()) |child| switch (tree.get(child).part()) {
                .column => {
                    const count = tree.spanOf(child).columns;
                    try self.settle(child, self.columnRect(at, count, first_y, height));
                    at += count;
                },
                .column_group => {
                    const from = at;
                    var inner = tree.children(child);
                    while (inner.next()) |column| at += tree.spanOf(column).columns;
                    if (at == from) at += tree.spanOf(child).columns;
                    const rect = self.columnRect(from, at - from, first_y, height);
                    try self.settle(child, rect);
                    var column_at = from;
                    inner = tree.children(child);
                    while (inner.next()) |column| {
                        const count = tree.spanOf(column).columns;
                        var own = self.columnRect(column_at, count, first_y, height);
                        // (One that no cell goes to stands where its group begins, as in Chrome.)
                        if (column_at >= self.places.len) own.x = rect.x;
                        own.x -= rect.x;
                        own.y -= rect.y;
                        try self.settle(column, own);
                        column_at += count;
                    }
                },
                else => {},
            };
        }
    }

    fn columnRect(self: *const Table, first: usize, count: usize, y: f64, height: f64) platform.Rect {
        // (One that no cell goes to has no size.)
        const x, const width = if (first < self.places.len) self.across(first, count) else .{ if (self.places.len == 0) 0 else self.spacing[0], 0 };
        return .{ .x = self.fromLeft(x, width), .y = y, .width = width, .height = if (width == 0) 0 else height };
    }

    /// Box `index`, which no function lays out, is at `rect` from the content box of its parent.
    fn settle(self: *Table, index: Index, rect: platform.Rect) Allocator.Error!void {
        const ctx = self.ctx;
        const tree = ctx.tree;
        const box = tree.get(index);
        box.x = rect.x;
        box.y = rect.y;
        box.width = rect.width;
        box.height = rect.height;
        box.margin = @splat(0);
        box.padding = @splat(0);
        box.baseline = nan;
        box.cache = .{ .width = self.width };
        box.flags.laid_out = true;
        box.flags.needs_layout = false;
        box.flags.overflow_valid = false;
        tree.showAll(index);
        if (box.style.position == .relative) try tree.setOffset(ctx.allocator, index, block.relativeOffset(tree, index, self.width, saidAround(tree, box)));
        if (ctx.fresh) |fresh| fresh.note(index);
    }

    /// How high the row group or the table around `box`, a row or a group, says that it is: a percentage of `top` is of that, and not of how high it comes to be (Chrome 160 and Firefox 162: WPT
    /// css/css-position/position-relative-011.html, -012.html). Null where it says no length.
    fn saidAround(tree: *const Tree, box: *const Box) ?f64 {
        var at = box.parent;
        while (at != box_tree.none and tree.get(at).node.id == 0) at = tree.get(at).parent;
        if (at == box_tree.none) return null;
        const said = tree.get(at).style.height;
        return if (said.kind == .length and !said.has_percent) said.px else null;
    }

    /// `cell`, of the row that is laid out now, is as large as its columns and its rows are.
    fn give(self: *Table, cell: *const Cell) void {
        const item = self.ctx.tree.itemOf(cell.box).?;
        _, const width = self.across(cell.column, cell.columns);
        const height = self.heightUnder(cell);
        self.asked = cell.box;
        // (One without room is as large as it was measured, and nothing is seen of it: `place`.)
        item.offered = .{
            .width = if (width == 0) item.measured.given_width else width,
            .height = if (height == 0) cell.contents else height,
            // "the computed height of the cell is a length, or ... of its table-root ancestor is a length or percentage" (3.10.6): of one that is higher
            // than what is in it (Chrome).
            .definite = cell.is_held or (self.has_height and (height > cell.contents or (height == 0 and cell.contents == 0))),
        };
        // (Where it is as high as what is in it, what took no room for that takes none either: Chrome 160 and Safari 27.3.)
        self.restricted = self.ctx.restricted;
        self.ctx.restricted = if (!item.offered.definite and self.isRestricted(self.ctx.tree.get(cell.box).style)) cell.box else box_tree.none;
    }

    /// The rows that `cell`, of the one that is laid out now, is over, and what is between them: nothing if that one is hidden.
    fn heightUnder(self: *const Table, cell: *const Cell) f64 {
        const rows = self.rows[self.row..][0..cell.rows];
        if (rows[0].hidden) return 0;
        var height = rows[0].height;
        for (rows[1..]) |*row| if (!row.hidden) {
            height += row.height + self.down();
        };
        return height;
    }

    /// `cell` was laid out, and has its place.
    fn place(self: *Table, cell: *const Cell) void {
        const box = self.ctx.tree.get(cell.box);
        const row = &self.rows[self.row];
        const x, const width = self.across(cell.column, cell.columns);
        const height = self.heightUnder(cell);
        const group = &self.groups[row.group];
        // From the content box of what it is in.
        const in_row = row.box != box_tree.none;
        const in_group = !in_row and group.box != box_tree.none;
        box.x = self.fromLeft(x, width) - if (in_row or in_group) self.columns.spacing else 0;
        box.y = if (in_row) 0 else row.y - if (in_group) group.y else 0;
        // (No less than its paddings and borders as it was laid out; and one without room was laid out as it was measured.)
        if (width == box.width and height == box.height) return;
        box.width = width;
        box.height = height;
        self.noteCell(cell.box);
    }

    /// Cell `index` has another size than it was laid out with, or its contents stand elsewhere in it: what is positioned in it does too (block.zig `isDue`).
    fn noteCell(self: *Table, index: Index) void {
        self.ctx.tree.get(index).flags.overflow_valid = false;
        if (self.ctx.fresh) |fresh| fresh.note(index);
    }

    /// The contents of the cells of `row`, which all have been laid out, stand where `vertical-align` has them. (3.10.2: they are aligned by the baseline
    /// of the row, "the baseline of the hypothetical linebox", wherever a percentage of the cell's height has moved their own.)
    fn alignCells(self: *Table, row: *Row) Allocator.Error!void {
        const tree = self.ctx.tree;
        const cells = self.cells[row.first..][0..row.count];
        var ascent: [2]?f64 = .{ null, null };
        // Of the cells that are aligned by none: the least room below their contents' box.
        var below: ?f64 = null;
        for (cells) |*cell| {
            const box = tree.get(cell.box);
            tree.itemOf(cell.box).?.held_contents = hasContents(tree, cell.box);
            const end = box.padding[bottom] + box.style.border[bottom];
            const inside: Contents = .of(tree, cell.box);
            if (isOnBaseline(box.style) and !std.math.isNan(inside.baseline)) {
                const group = &ascent[@intFromBool(inside.from_below)];
                group.* = @max(group.* orelse inside.baseline, inside.baseline);
            } else below = @min(below orelse end, end);
        }
        row.baseline = ascent[0] orelse if (below) |end| @max(0, row.height - end) else 0;
        for (cells) |*cell| {
            const box = tree.get(cell.box);
            const inside: Contents = .of(tree, cell.box);
            const room = box.height - (box.padding[top] + box.padding[bottom] + box.style.border[top] + box.style.border[bottom]);
            const free = room - inside.height;
            const shift: f64 = switch (placeOf(box.style)) {
                .start => 0,
                .middle => free / 2,
                .end => free,
                .baseline => if (std.math.isNan(inside.baseline)) 0 else ascent[@intFromBool(inside.from_below)].? - inside.baseline,
            };
            const from_start = if (isUnsafe(box.style)) shift else @max(0, shift);
            const moved = if (inside.from_below) room - from_start - inside.lower_edge else from_start;
            if (moved == tree.contentShift(cell.box)) continue;
            try tree.setContentShift(self.ctx.allocator, cell.box, moved);
            self.noteCell(cell.box);
        }
    }

    /// 3.11 has it as CSS 2 17.5.3: the baseline of a table is that of its first row, or of its last one for who asks for that.
    fn ownBaselineOf(self: *const Table, asked: box_tree.AskedBaseline) ?f64 {
        if (self.rows.len == 0) return null;
        const row = &self.rows[if (asked == .last) self.rows.len - 1 else 0];
        return row.y + row.baseline;
    }
};

/// Walks the parts of a table, and gives each cell its place in the grid (3.3.1, whose elements are boxes here).
const GridMaker = struct {
    tree: *Tree,
    /// What the tree's lists are of, and the arena.
    general: Allocator,
    allocator: Allocator,
    fixed: bool,
    /// Null where nothing is laid out.
    ctx: ?*block.Context = null,
    captions: std.ArrayList(Index) = .empty,
    groups: std.ArrayList(Group) = .empty,
    rows: std.ArrayList(Row) = .empty,
    cells: std.ArrayList(Cell) = .empty,
    columns: std.ArrayList(Column) = .empty,
    /// Of the group that is made now: the first row, of all of them, in which each column is free again.
    taken: std.ArrayList(u32) = .empty,
    /// What comes next goes on in the last group, or in the last row, as nobody's box around it.
    open: enum { nothing, group, row } = .nothing,
    /// A cell of that group is over more rows than one.
    has_tall: bool = false,
    has_columns: bool = false,
    /// How many columns the cells need.
    count: usize = 0,

    fn make(self: *GridMaker, index: Index) Allocator.Error!void {
        const tree = self.tree;
        var head: ?Index = null;
        var foot: ?Index = null;
        var it = tree.children(index);
        while (it.next()) |child| {
            const box = tree.get(child);
            switch (box.part()) {
                .caption => {
                    _ = try tree.keepItem(self.general, child);
                    try self.captions.append(self.allocator, child);
                },
                .column, .column_group => try self.addColumns(child),
                .row_group => switch (box.style.display.internal) {
                    .table_header_group => head = head orelse child,
                    .table_footer_group => foot = foot orelse child,
                    else => {},
                },
                else => {},
            }
        }
        if (head) |group| try self.addGroup(group, false);
        it = tree.children(index);
        while (it.next()) |child| {
            const part = tree.get(child).part();
            switch (part) {
                .row_group => if (child != head and child != foot) try self.addGroup(child, true) else self.closeGroup(),
                .row, .cell => {
                    if (self.open == .nothing) try self.openGroup(box_tree.none, true);
                    try self.addTo(child, part);
                },
                .column, .column_group, .caption => self.closeGroup(),
                else => try self.passBy(child, index),
            }
        }
        self.closeGroup();
        if (foot) |group| try self.addGroup(group, false);
        try self.fitColumns();
    }

    fn openGroup(self: *GridMaker, box: Index, is_body: bool) Allocator.Error!void {
        self.closeGroup();
        const hidden = box != box_tree.none and self.tree.get(box).style.visibility == .collapse;
        try self.groups.append(self.allocator, .{ .box = box, .first = @intCast(self.rows.items.len), .is_body = is_body, .hidden = hidden });
        self.taken.clearRetainingCapacity();
        self.open = .group;
    }

    /// A cell goes no further down than its group.
    fn closeGroup(self: *GridMaker) void {
        self.open = .nothing;
        if (!self.has_tall) return;
        self.has_tall = false;
        const group = &self.groups.items[self.groups.items.len - 1];
        const end = group.first + group.count;
        for (self.rows.items[group.first..end], group.first..) |*row, at| for (self.cells.items[row.first..][0..row.count]) |*cell| {
            const left_over: u32 = end - @as(u32, @intCast(at));
            cell.rows = if (cell.rows == 0) left_over else @min(cell.rows, left_over);
        };
    }

    fn addGroup(self: *GridMaker, index: Index, is_body: bool) Allocator.Error!void {
        const tree = self.tree;
        try self.openGroup(index, is_body);
        var it = tree.children(index);
        while (it.next()) |child| {
            const part = tree.get(child).part();
            if (part == .row or part == .cell) try self.addTo(child, part) else try self.passBy(child, index);
        }
        self.closeGroup();
    }

    /// `index`, a row, or a cell that is in none's box, is in the last group.
    fn addTo(self: *GridMaker, index: Index, part: Part) Allocator.Error!void {
        const tree = self.tree;
        if (part == .row or self.open != .row) {
            const group = &self.groups.items[self.groups.items.len - 1];
            try self.rows.append(self.allocator, .{
                .box = if (part == .row) index else box_tree.none,
                .group = @intCast(self.groups.items.len - 1),
                .first = @intCast(self.cells.items.len),
                .hidden = group.hidden or (part == .row and tree.get(index).style.visibility == .collapse),
            });
            group.count += 1;
        }
        if (part == .cell) {
            self.open = .row;
            return self.addCell(index);
        }
        self.open = .group;
        var it = tree.children(index);
        while (it.next()) |child| if (tree.get(child).part() == .cell) try self.addCell(child) else try self.passBy(child, index);
    }

    /// What is in the top layer is no part of the table: it stands at the page's corner where nothing says where.
    fn passBy(self: *GridMaker, index: Index, parent: Index) Allocator.Error!void {
        if (self.tree.get(index).out_of_flow.isPositioned()) if (self.ctx) |ctx| try block.recordStatic(ctx, index, .{ .origin_box = parent, .x = 0, .y = 0 });
    }

    /// Steps 11 to 14 of 3.3.1: the cell is in the first column that is free after the cells before it.
    fn addCell(self: *GridMaker, index: Index) Allocator.Error!void {
        const tree = self.tree;
        _ = try tree.keepItem(self.general, index);
        const at: u32 = @intCast(self.rows.items.len - 1);
        const row = &self.rows.items[at];
        var column: u32 = 0;
        if (row.count != 0) {
            const before = &self.cells.items[self.cells.items.len - 1];
            column = before.column + before.columns;
        }
        while (column < self.taken.items.len and self.taken.items[column] > at) column += 1;
        column = @min(column, most_columns - 1);
        var span = tree.spanOf(index);
        span.columns = @intCast(@min(span.columns, most_columns - column));
        try self.cells.append(self.allocator, .{ .box = index, .column = column, .columns = span.columns, .rows = span.rows });
        row.count += 1;
        // "Track merging" (3.3.2): of the columns that no cell begins in there are none in automatic mode, but what a `col` says of them.
        self.count = @max(self.count, column + if (self.fixed) span.columns else 1);
        if (span.rows == 1) return;
        self.has_tall = true;
        const end = column + span.columns;
        if (self.taken.items.len < end) try self.taken.appendNTimes(self.allocator, 0, end - self.taken.items.len);
        for (self.taken.items[column..end]) |*taken| taken.* = @max(taken.*, if (span.rows == 0) std.math.maxInt(u32) else at + span.rows);
    }

    /// The columns that `index`, a `col` or a `colgroup`, is for (3.3.1, steps 1 and 2; 3.8.2: "outer min-content and outer max-content widths for
    /// table-column and table-column-group").
    fn addColumns(self: *GridMaker, index: Index) Allocator.Error!void {
        self.has_columns = true;
        const tree = self.tree;
        const box = tree.get(index);
        if (box.part() == .column) return self.addColumn(index, null);
        if (box.first_child == box_tree.none) return self.addColumn(index, null);
        // "the width of the column group is for each of its columns that has none"; in fixed mode it says nothing.
        const width = if (self.fixed) null else lengthOf(box.style.width);
        var it = tree.children(index);
        while (it.next()) |child| try self.addColumn(child, width);
    }

    fn addColumn(self: *GridMaker, index: Index, width: ?f64) Allocator.Error!void {
        const tree = self.tree;
        const style = tree.get(index).style;
        const column: Column = .of(lengthOf(style.min_width), lengthOf(style.width) orelse width, percentOf(style.width), style.visibility == .collapse, self.fixed);
        try self.columns.appendNTimes(self.allocator, column, @min(tree.spanOf(index).columns, most_columns - self.columns.items.len));
    }

    /// There are as many columns as cells need, and more where a `col` says something of them; and none in a table without a row, which is an empty one
    /// (3.2, step 2 B; Chrome and Firefox have those of a `col` there).
    fn fitColumns(self: *GridMaker) Allocator.Error!void {
        const list = &self.columns;
        if (self.rows.items.len == 0) return list.clearRetainingCapacity();
        if (list.items.len < self.count) try list.appendNTimes(self.allocator, .{ .merges = !self.fixed }, self.count - list.items.len);
        while (list.items.len > self.count and list.items[list.items.len - 1].merges) list.items.len -= 1;
    }
};
