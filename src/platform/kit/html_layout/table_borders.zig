//! The borders of a table whose cells have one between two of them (CSS Tables 3 3.7;
//! CSS 2 17.6.2): `border-collapse: collapse`.
//!
//! Each edge of the grid has one border: of all boxes that end there - cells, rows,
//! groups, columns, and the table - the widest one's, and none where one of them says
//! `hidden`. (Whose colour and whose style it has of two that are as wide is no matter to
//! a layout.) Half of it is in the cell on each side, and at the outer edges in the table.
//!
//! So such a table and its cells have other borders than their styles say. They are laid
//! out with styles that say those (`Tree.useStyle`), and whatever reads a border of theirs
//! reads the right one; the node's own is kept beside (`Tree.nodeStyle`). It is all worked
//! out before a pass lays anything out, for the tables that something changed in
//! (`Tree.collapsing`). Blink has the edges in a list beside its table
//! (table_borders.cc, read for this; BSD), and asks that for a cell's borders wherever it
//! lays one out; Gecko a cell map with them (nsTableFrame::CalcBCBorders).

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const table = @import("table.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;

/// Works out the borders of each table that something changed in: those of which a border
/// is another one than it was, in `scratch`, whose boxes are laid out again. `allocator` is
/// the tree's.
pub fn resolveAll(tree: *Tree, allocator: Allocator, scratch: Allocator) Allocator.Error![]const Index {
    if (tree.collapsing.count() == 0 and !tree.parts_moved) return &.{};
    var changed: std.ArrayList(Index) = .empty;
    for (try scratch.dupe(Index, tree.collapsing.keys())) |index| if (tree.collapsing.get(index).?) {
        if (!tree.nodeStyle(index).border_collapse) {
            _ = tree.collapsing.swapRemove(index);
            tree.parts_moved = true;
        } else if (try resolve(tree, allocator, scratch, index)) try changed.append(scratch, index);
    };
    if (tree.parts_moved) try forget(tree, allocator, scratch, &changed);
    return changed.items;
}

/// The borders of table `index` and of its cells: whether any of them is another one.
fn resolve(tree: *Tree, allocator: Allocator, scratch: Allocator, index: Index) Allocator.Error!bool {
    tree.collapsing.getPtr(index).?.* = false;
    const grid = try table.gridOf(tree, allocator, scratch, index);
    const tracks: Tracks = try .of(tree, scratch, index, &grid);
    var edges: Edges = try .init(scratch, grid.rows.len, tracks.count, tree.nodeStyle(index).direction == .rtl);
    for (grid.rows, 0..) |*row, at| for (grid.cells[row.first..][0..row.count]) |*cell| {
        const area = tracks.under(cell, at);
        edges.add(area, tree.nodeStyle(cell.box));
        edges.leaveInside(area);
    };
    const across = tracks.count;
    for (grid.rows, 0..) |*row, at| if (row.box != box_tree.none) edges.add(.{ .row = at, .column = 0, .rows = 1, .columns = across }, tree.nodeStyle(row.box));
    for (grid.groups) |*group| if (group.box != box_tree.none) edges.add(.{ .row = group.first, .column = 0, .rows = group.count, .columns = across }, tree.nodeStyle(group.box));
    try addColumns(tree, index, &edges, &tracks, .column, null);
    try addColumns(tree, index, &edges, &tracks, .column_group, null);
    edges.add(.{ .row = 0, .column = 0, .rows = grid.rows.len, .columns = across }, tree.nodeStyle(index));

    var user: User = .{ .tree = tree, .allocator = allocator, .scratch = scratch };
    for (grid.rows, 0..) |*row, at| for (grid.cells[row.first..][0..row.count]) |*cell| {
        try user.use(cell.box, edges.half(tracks.under(cell, at)), false);
    };
    try user.use(index, edges.half(.{ .row = 0, .column = 0, .rows = grid.rows.len, .columns = across }), true);
    return user.changed;
}

/// The boxes that have the borders of a table that they are in no longer, or of one whose borders do not collapse any more, have their own again.
fn forget(tree: *Tree, allocator: Allocator, scratch: Allocator, changed: *std.ArrayList(Index)) Allocator.Error!void {
    tree.parts_moved = false;
    var i = tree.node_styles.count();
    // (`useNodeStyle` moves the last one to the place of the one that goes.)
    while (i > 0) {
        i -= 1;
        const box = tree.node_styles.keys()[i];
        // (One that is placed by an anchor has its own from there: anchors.zig.)
        if (tree.anchors.anchored.contains(box)) continue;
        const around = tree.tableOf(box) orelse box;
        if (tree.collapsing.contains(around)) continue;
        tree.useNodeStyle(allocator, box);
        tree.mark(box);
        const is_told = changed.items.len != 0 and changed.items[changed.items.len - 1] == around;
        if (!is_told) try changed.append(scratch, around);
    }
}

/// What the columns of table `index` say, those that are `part`: "COL borders have precedence over COLGROUP borders" where they are as wide, which is no matter
/// here, and both are of all rows.
fn addColumns(tree: *const Tree, index: Index, edges: *Edges, tracks: *const Tracks, part: box_tree.Part, places: anytype) Allocator.Error!void {
    var at: usize = 0;
    var it = tree.children(index);
    while (it.next()) |child| {
        const own = tree.get(child).part();
        if (own != .column and own != .column_group) continue;
        const from = at;
        var inner = tree.children(child);
        while (inner.next()) |column| {
            const count = tree.spanOf(column).columns;
            // (One `col` over many columns is as many, each with its borders.)
            try edges.of(column, places);
            if (part == .column) edges.addEach(tracks, at, count, tree.nodeStyle(column));
            at += count;
        }
        if (at == from) at += tree.spanOf(child).columns;
        if (own != part) continue;
        try edges.of(child, places);
        if (part == .column) edges.addEach(tracks, from, at - from, tree.nodeStyle(child)) else edges.addColumns(tracks, from, at - from, tree.nodeStyle(child));
    }
}

/// A border between two cells as it is drawn (paint.zig): side `side` of box `box`, `thick`, along the middle of `rect`'s place.
pub const Strip = struct { box: Index, side: u8, rect: platform.Rect };

/// The borders of table `index`, whose borders collapse, each once: from `places`, the border boxes of its cells, which meet in the middle of them, and of a table in several columns or on several
/// sheets of paper the pieces of its rows, each of which is closed where it ends. In `scratch`.
///
/// Whose a border is: the widest one's, of two that are as wide the one's whose style is the first of "double, solid, dashed, dotted, ridge, outset, groove, inset" (`places.ranksOf`), and of two of
/// one style the one's that comes first of a cell, a row, a group of them, a column, a group of these and the table (3.7.1.2).
pub fn strips(tree: *Tree, allocator: Allocator, scratch: Allocator, index: Index, places: anytype) Allocator.Error![]const Strip {
    const grid = try table.gridOf(tree, allocator, scratch, index);
    const tracks: Tracks = try .of(tree, scratch, index, &grid);
    if (tracks.count == 0 or grid.rows.len == 0) return &.{};
    var edges: Edges = try .init(scratch, grid.rows.len, tracks.count, tree.nodeStyle(index).direction == .rtl);
    edges.owners = .{ try scratch.alloc(Edges.Owner, edges.across.len), try scratch.alloc(Edges.Owner, edges.down.len) };
    for (edges.owners.?) |list| @memset(list, .{});
    const nan = std.math.nan(f64);
    const xs = try scratch.alloc(f64, tracks.count + 1);
    const ys = try scratch.alloc(f64, grid.rows.len + 1);
    @memset(xs, nan);
    @memset(ys, nan);
    for (grid.rows, 0..) |*row, at| for (grid.cells[row.first..][0..row.count]) |*cell| {
        const area = tracks.under(cell, at);
        try edges.of(cell.box, places);
        edges.add(area, tree.nodeStyle(cell.box));
        edges.leaveInside(area);
        const place = try places.of(cell.box);
        const begins, const ends = if (edges.rtl) .{ place.x + place.width, place.x } else .{ place.x, place.x + place.width };
        xs[area.column] = begins;
        xs[@min(tracks.count, area.column + area.columns)] = ends;
        ys[area.row] = place.y;
        ys[@min(grid.rows.len, area.row + area.rows)] = place.y + place.height;
    };
    // (No cell may begin in a row, where all that it has are of rows above it.)
    for (grid.rows, 0..) |*row, at| if (row.box != box_tree.none and std.math.isNan(ys[at])) {
        ys[at] = (try places.of(row.box)).y;
    };
    const across = tracks.count;
    for (grid.rows, 0..) |*row, at| if (row.box != box_tree.none) {
        try edges.of(row.box, places);
        edges.add(.{ .row = at, .column = 0, .rows = 1, .columns = across }, tree.nodeStyle(row.box));
    };
    for (grid.groups) |*group| if (group.box != box_tree.none) {
        try edges.of(group.box, places);
        edges.add(.{ .row = group.first, .column = 0, .rows = group.count, .columns = across }, tree.nodeStyle(group.box));
    };
    try addColumns(tree, index, &edges, &tracks, .column, places);
    try addColumns(tree, index, &edges, &tracks, .column_group, places);
    try edges.of(index, places);
    edges.add(.{ .row = 0, .column = 0, .rows = grid.rows.len, .columns = across }, tree.nodeStyle(index));

    if (tree.piecesOf(index) != null) return inPieces(scratch, &grid, &edges, &tracks, xs, places);
    var out: std.ArrayList(Strip) = .empty;
    for (0..grid.rows.len) |row| for (0..across + 1) |column| {
        const wide = Edges.seen(edges.before(row, column).*);
        const owner = edges.owners.?[1][row * (across + 1) + column];
        // (A row that is moved may be above the one before it: nothing is between the two.)
        if (wide <= 0 or owner.box == box_tree.none or std.math.isNan(xs[column]) or !(ys[row + 1] > ys[row])) continue;
        try out.append(scratch, .{ .box = owner.box, .side = owner.side, .rect = .{ .x = xs[column] - wide / 2, .y = ys[row], .width = wide, .height = ys[row + 1] - ys[row] } });
    };
    for (0..grid.rows.len + 1) |row| for (0..across) |column| {
        const high = Edges.seen(edges.above(row, column).*);
        const owner = edges.owners.?[0][row * across + column];
        if (high <= 0 or owner.box == box_tree.none or std.math.isNan(ys[row]) or std.math.isNan(xs[column])) continue;
        const from, const until = reach(&edges, xs, row, column, grid.rows.len) orelse continue;
        try out.append(scratch, .{ .box = owner.box, .side = owner.side, .rect = .{ .x = from, .y = ys[row] - high / 2, .width = until - from, .height = high } });
    };
    return out.items;
}

/// From where to where the border goes that is above row `row` in `column`: up to the outer edge of those that it meets, so that no corner is left out. Null: the grid ends there.
fn reach(edges: *const Edges, xs: []const f64, row: usize, column: usize, rows: usize) ?[2]f64 {
    // (Columns that no cell begins behind are one here. APPROXIMATION: what a `col` among them says of its own is not seen.)
    var next = column + 1;
    while (next < xs.len - 1 and std.math.isNan(xs[next])) next += 1;
    if (std.math.isNan(xs[next])) return null;
    var ends: [2]f64 = undefined;
    for (&ends, [2]usize{ column, next }) |*end, at| {
        var most: f64 = 0;
        if (row != 0) most = @max(most, Edges.seen(edges.before(row - 1, at).*));
        if (row != rows) most = @max(most, Edges.seen(edges.before(row, at).*));
        end.* = most / 2;
    }
    return .{ @min(xs[column], xs[next]) - if (edges.rtl) ends[1] else ends[0], @max(xs[column], xs[next]) + if (edges.rtl) ends[0] else ends[1] };
}

/// `strips` of a table in pieces. A border between two rows that are not one below the other is there twice, at the end of the one and above the other.
noinline fn inPieces(scratch: Allocator, grid: *const table.Grid, edges: *const Edges, tracks: *const Tracks, xs: []f64, places: anytype) Allocator.Error![]const Strip {
    var out: std.ArrayList(Strip) = .empty;
    const rows = try scratch.alloc([]const platform.Rect, grid.rows.len);
    for (rows, grid.rows) |*own, *row| own.* = if (row.box == box_tree.none) &.{} else try places.pieces(row.box);
    const across = tracks.count;
    // From the left of the row, which may be in another column than the one above it.
    @memset(xs, std.math.nan(f64));
    for (grid.rows, rows, 0..) |*row, own, at| if (own.len != 0) for (grid.cells[row.first..][0..row.count]) |*cell| {
        const area = tracks.under(cell, at);
        const all = try places.pieces(cell.box);
        if (all.len == 0) continue;
        const from = all[0].x - own[0].x;
        const begins, const ends = if (edges.rtl) .{ from + all[0].width, from } else .{ from, from + all[0].width };
        xs[area.column] = begins;
        xs[@min(across, area.column + area.columns)] = ends;
    };
    for (rows, 0..) |own, row| for (own) |*piece| for (0..across + 1) |column| {
        const wide = Edges.seen(edges.before(row, column).*);
        const owner = edges.owners.?[1][row * (across + 1) + column];
        if (wide <= 0 or owner.box == box_tree.none or std.math.isNan(xs[column])) continue;
        try out.append(scratch, .{ .box = owner.box, .side = owner.side, .rect = .{ .x = piece.x + xs[column] - wide / 2, .y = piece.y, .width = wide, .height = piece.height } });
    };
    for (0..rows.len + 1) |row| {
        const above: ?platform.Rect = if (row == 0 or rows[row - 1].len == 0) null else rows[row - 1][rows[row - 1].len - 1];
        const below: ?platform.Rect = if (row == rows.len or rows[row].len == 0) null else rows[row][0];
        const is_one = if (above) |one| if (below) |other| @abs(one.x - other.x) < 0.01 and @abs(one.y + one.height - other.y) < 0.01 else false else false;
        for ([_]?platform.Rect{ if (is_one) null else above, below }, 0..) |found, side| if (found) |piece| for (0..across) |column| {
            const high = Edges.seen(edges.above(row, column).*);
            const owner = edges.owners.?[0][row * across + column];
            if (high <= 0 or owner.box == box_tree.none or std.math.isNan(xs[column])) continue;
            const from, const until = reach(edges, xs, row, column, rows.len) orelse continue;
            try out.append(scratch, .{ .box = owner.box, .side = owner.side, .rect = .{ .x = piece.x + from, .y = piece.y + (if (side == 0) piece.height else 0) - high / 2, .width = until - from, .height = high } });
        };
    }
    return out.items;
}

/// Some rows and columns of the grid.
const Area = struct { row: usize, column: usize, rows: usize, columns: usize };

/// The columns between two of which something begins or ends, those in between as one: a cell may be over a thousand, and the table has as many then, in each
/// of its rows.
const Tracks = struct {
    count: usize,
    /// In which of them each column is.
    of_column: []const u32,

    fn of(tree: *const Tree, scratch: Allocator, index: Index, grid: *const table.Grid) Allocator.Error!Tracks {
        const out = try scratch.alloc(u32, grid.columns.len);
        @memset(out, 0);
        for (grid.cells) |*cell| {
            begin(out, cell.column);
            begin(out, cell.column + cell.columns);
        }
        var at: usize = 0;
        var it = tree.children(index);
        while (it.next()) |child| {
            const part = tree.get(child).part();
            if (part != .column and part != .column_group) continue;
            const from = at;
            var inner = tree.children(child);
            while (inner.next()) |column| {
                begin(out, at);
                at += tree.spanOf(column).columns;
            }
            if (at == from) at += tree.spanOf(child).columns;
            begin(out, from);
            begin(out, at);
        }
        var last: u32 = 0;
        for (out, 0..) |*track, column| {
            if (column != 0) last += track.*;
            track.* = last;
        }
        return .{ .count = if (out.len == 0) 0 else last + 1, .of_column = out };
    }

    /// Something begins in column `at`, or ends before it.
    fn begin(out: []u32, at: usize) void {
        if (at < out.len) out[at] = 1;
    }

    /// What `cell`, which begins in row `row`, is over.
    fn under(self: *const Tracks, cell: *const table.Cell, row: usize) Area {
        const from, const count = self.across(cell.column, cell.columns);
        return .{ .row = row, .column = from, .rows = cell.rows, .columns = count };
    }

    /// `count` columns from `first` on, one of the table's.
    fn across(self: *const Tracks, first: usize, count: usize) struct { usize, usize } {
        const from = self.of_column[first];
        const end = if (first + count < self.of_column.len) self.of_column[first + count] else self.count;
        return .{ from, end - from };
    }
};

/// How wide the border is on each edge of each slot of the grid.
const Edges = struct {
    rows: usize,
    columns: usize,
    rtl: bool,
    /// Above each slot of a row, and below the last row; and before each column of a row, and after the last one.
    across: []f64,
    down: []f64,
    /// Whose border each of them is, for who draws them (`strips`): the box that is added is `box`.
    owners: ?[2][]Owner = null,
    box: Index = box_tree.none,
    /// How strong the style of each side of `box` is, by the page's sides.
    ranks: [4]u8 = @splat(0),

    const Owner = struct { box: Index = box_tree.none, side: u8 = 0, rank: u8 = 0 };

    /// What is added from here on is box `index`'s.
    fn of(self: *Edges, index: Index, places: anytype) Allocator.Error!void {
        self.box = index;
        if (@TypeOf(places) != @TypeOf(null)) self.ranks = try places.ranksOf(index);
    }

    /// Wider than any: `hidden`, which "takes precedence over all other conflicting borders" (3.7.1.1).
    const hidden = std.math.inf(f64);
    /// In a cell, where there is none.
    const inside = std.math.nan(f64);

    fn init(scratch: Allocator, rows: usize, columns: usize, rtl: bool) Allocator.Error!Edges {
        const self: Edges = .{ .rows = rows, .columns = columns, .rtl = rtl, .across = try scratch.alloc(f64, (rows + 1) * columns), .down = try scratch.alloc(f64, rows * (columns + 1)) };
        @memset(self.across, 0);
        @memset(self.down, 0);
        return self;
    }

    fn above(self: *const Edges, row: usize, column: usize) *f64 {
        return &self.across[row * self.columns + column];
    }

    fn before(self: *const Edges, row: usize, column: usize) *f64 {
        return &self.down[row * (self.columns + 1) + column];
    }

    /// The sides of a style, top, bottom, and those where a row begins and ends.
    fn sides(self: *const Edges) [4]usize {
        return .{ 0, 2, if (self.rtl) 1 else 3, if (self.rtl) 3 else 1 };
    }

    fn widthOf(style: *const LayoutStyle, side: usize) f64 {
        return if (style.border_hidden >> @intCast(side) & 1 != 0) hidden else style.border[side];
    }

    fn join(self: *Edges, edge: *f64, width: f64, side: usize) void {
        if (std.math.isNan(edge.*) or width < edge.*) return;
        const is_wider = width > edge.*;
        edge.* = width;
        const owners = self.owners orelse return;
        const at = @intFromPtr(edge);
        const first = @intFromPtr(self.across.ptr);
        const owner = if (at >= first and at < first + self.across.len * @sizeOf(f64)) &owners[0][(at - first) / @sizeOf(f64)] else &owners[1][(at - @intFromPtr(self.down.ptr)) / @sizeOf(f64)];
        if (is_wider or self.ranks[side] > owner.rank and owner.box != box_tree.none) owner.* = .{ .box = self.box, .side = @intCast(side), .rank = self.ranks[side] };
    }

    /// The box of `style` is around `area`.
    fn add(self: *Edges, area: Area, style: *const LayoutStyle) void {
        if (area.rows == 0 or area.columns == 0) return;
        const top, const bottom, const start, const end = self.sides();
        for (area.column..area.column + area.columns) |column| {
            self.join(self.above(area.row, column), widthOf(style, top), top);
            self.join(self.above(area.row + area.rows, column), widthOf(style, bottom), bottom);
        }
        for (area.row..area.row + area.rows) |row| {
            self.join(self.before(row, area.column), widthOf(style, start), start);
            self.join(self.before(row, area.column + area.columns), widthOf(style, end), end);
        }
    }

    fn addEach(self: *Edges, tracks: *const Tracks, first: usize, count: usize, style: *const LayoutStyle) void {
        if (first >= tracks.of_column.len) return;
        const from, const across = tracks.across(first, count);
        for (from..from + across) |track| self.add(.{ .row = 0, .column = track, .rows = self.rows, .columns = 1 }, style);
    }

    fn addColumns(self: *Edges, tracks: *const Tracks, first: usize, count: usize, style: *const LayoutStyle) void {
        if (first >= tracks.of_column.len) return;
        const from, const across = tracks.across(first, count);
        self.add(.{ .row = 0, .column = from, .rows = self.rows, .columns = across }, style);
    }

    /// There are no edges in a cell that is over `area` (but where another one, which it goes over too, has said so).
    fn leaveInside(self: *Edges, area: Area) void {
        if (area.rows == 1 and area.columns == 1) return;
        for (area.row..area.row + area.rows) |row| for (area.column..area.column + area.columns) |column| {
            const ups = self.above(row, column);
            if (row != area.row and ups.* == 0) ups.* = inside;
            const beside = self.before(row, column);
            if (column != area.column and beside.* == 0) beside.* = inside;
        };
    }

    /// The borders of the box around `area`: half of the widest one on each of its sides, "the width of the table's ... border is half" of it too.
    fn half(self: *const Edges, area: Area) [4]f64 {
        var out: [4]f64 = @splat(0);
        if (area.rows == 0 or area.columns == 0) return out;
        const top, const bottom, const start, const end = self.sides();
        for (area.column..area.column + area.columns) |column| {
            out[top] = @max(out[top], seen(self.above(area.row, column).*));
            out[bottom] = @max(out[bottom], seen(self.above(area.row + area.rows, column).*));
        }
        for (area.row..area.row + area.rows) |row| {
            out[start] = @max(out[start], seen(self.before(row, area.column).*));
            out[end] = @max(out[end], seen(self.before(row, area.column + area.columns).*));
        }
        for (&out) |*side| side.* /= 2;
        return out;
    }

    fn seen(edge: f64) f64 {
        return if (std.math.isFinite(edge)) edge else 0;
    }
};

/// Gives boxes styles with other borders.
const User = struct {
    tree: *Tree,
    allocator: Allocator,
    scratch: Allocator,
    changed: bool = false,
    /// The last styles that were made: most cells of a table have the same as the one before them, or as the one above.
    // tombstones: none - nothing is removed.
    made: std.AutoHashMapUnmanaged(Key, *const LayoutStyle) = .empty,

    const Key = struct { style: usize, sides: [4]u64 };

    /// Box `index` has the borders `sides`; the table itself has no spacing and no padding then (3.6.2).
    fn use(self: *User, index: Index, sides: [4]f64, is_table: bool) Allocator.Error!void {
        const tree = self.tree;
        const own = tree.nodeStyle(index);
        const now = tree.get(index).style;
        const has_used = now != own;
        if (std.meta.eql(now.border, sides) and (has_used or !is_table)) return;
        self.changed = true;
        tree.mark(index);
        if (!is_table and std.meta.eql(own.border, sides)) return tree.useNodeStyle(self.allocator, index);
        const entry = try self.made.getOrPut(self.scratch, .{ .style = @intFromPtr(own), .sides = @bitCast(sides) });
        if (entry.found_existing) {
            tree.styles.retain(entry.value_ptr.*);
            return tree.useStyle(self.allocator, index, entry.value_ptr.*);
        }
        errdefer _ = self.made.remove(entry.key_ptr.*);
        var value = own.*;
        value.border = sides;
        if (is_table) {
            value.padding = @splat(.fixed(0));
            value.border_spacing = @splat(0);
        }
        const style = try tree.styles.intern(self.allocator, &value);
        entry.value_ptr.* = style;
        try tree.useStyle(self.allocator, index, style);
    }
};
