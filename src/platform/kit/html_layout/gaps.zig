//! Where the gaps of a grid and of a flex container are, for who draws lines in them (CSS Gap Decorations 1 3.1; `platform.GapLines`): each gap with its parts, between which other gaps meet it.
//!
//! Asked for when a picture is made, of a container whose style has such lines (`LayoutStyle.has_rules`): what is not in its boxes any more its layout keeps then - which cells its items have, and
//! where its lines are.

const std = @import("std");
const sorting = @import("sorting");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const columns = @import("columns.zig");
const flex = @import("flex.zig");
const grid = @import("grid.zig");
const Turn = @import("turn.zig").Turn;

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Line = platform.GapLines.Line;
const Part = platform.GapLines.Part;

/// The lines of a flex container, from the left or the top of its content box.
pub const Lines = struct {
    axes: flex.Axes,
    /// How long the main axis is.
    main: f64,
    lines: []const One,
    /// The items, in the order in which they are placed, and what is free above each and below it in its line, where that goes across.
    items: []const Index,
    beside: []const [2]f64,

    pub const One = struct { first: usize, count: usize, from: f64, to: f64 };

    pub fn deinit(self: *const Lines, allocator: Allocator) void {
        allocator.free(self.lines);
        allocator.free(self.items);
        allocator.free(self.beside);
    }
};

/// Which cells item `box` of a grid has: its tracks on side 0 and side 1. In lanes (lanes.zig) it has all of the one track on their side, and there it goes from `at` to `to`; in a grid these are what
/// is free above it and below it in its rows.
pub const Cell = struct { box: Index, first: [2]u32, last: [2]u32, at: f64 = 0, to: f64 = 0 };

const Interval = [2]f64;

pub const Finder = struct {
    allocator: Allocator,
    tree: *const Tree,
    /// Where the content box begins on the page.
    origin: [2]f64,
    /// Which piece of the box is asked of, where it is in several columns of another container; where all of them are, from the corner of the box, and how wide its edges are there.
    piece: usize = 0,
    pieces: []const platform.Rect = &.{},
    edges: [4]f64 = @splat(0),
    lines: std.ArrayList(Line) = .empty,
    parts: std.ArrayList(Part) = .empty,

    /// The gaps of box `index`, if it is a container that has any.
    pub fn of(self: *Finder, index: Index) Allocator.Error!?platform.GapLines {
        var kind: platform.GapLines.Kind = .flex;
        if (self.tree.flex_lines.getPtr(index)) |kept| {
            try self.ofFlex(index, kept);
        } else if (self.tree.grid_lines.getPtr(index)) |kept| {
            kind = if (kept.lanes != null) .lanes else .grid;
            try if (kept.lanes) |side| self.ofLanes(kept, side) else self.ofGrid(kept);
        } else if (self.tree.columns.getPtr(index)) |kept| {
            kind = .columns;
            const rows = kept.rowsNow();
            const end = @min(kept.height orelse 0, self.endOfPiece());
            for (rows, 0..) |*row, i| if (row.height < std.math.inf(f64)) try self.ofColumns(kept, row, if (i + 1 == rows.len and !endsAcross(self.tree, index)) end else 0);
        } else return null;
        if (self.lines.items.len == 0) return null;
        return .{ .kind = kind, .lines = self.lines.items.ptr, .count = @intCast(self.lines.items.len), .parts = self.parts.items.ptr };
    }

    /// How far down what is in the box goes in the piece that is asked of; nowhere where it is in one.
    fn endOfPiece(self: *const Finder) f64 {
        if (self.pieces.len < 2) return std.math.inf(f64);
        const above = if (self.piece == 0) self.edges[0] else 0;
        return self.pieces[self.piece].height - above - if (self.piece + 1 == self.pieces.len) self.edges[2] else 0;
    }

    /// What `of` found, in a space that lies so on the page (turn.zig), as it is there.
    pub fn turn(self: *Finder, found: *platform.GapLines, space: Turn) void {
        // Which way what goes across there goes on the page, and what goes down.
        const ways = [2]f64{ if (if (space.crosses) space.from_below else space.from_right) -1 else 1, if (if (space.crosses) space.from_right else space.from_below) -1 else 1 };
        for (self.lines.items) |*line| {
            const side: usize = if (line.is_upright) 0 else 1;
            for (self.parts.items[line.first_part..][0..line.part_count]) |*one| {
                one.from *= ways[side ^ 1];
                one.to *= ways[side ^ 1];
            }
            line.across = toward(line.across, ways[side]);
            line.before = toward(line.before, ways[side ^ 1]);
            line.behind = toward(line.behind, ways[side ^ 1]);
            line.is_upright = line.is_upright != space.crosses;
        }
        found.* = .{ .kind = found.kind, .lines = self.lines.items.ptr, .count = found.count, .parts = self.parts.items.ptr };
    }

    fn toward(interval: Interval, way: f64) Interval {
        return if (way < 0) .{ -interval[1], -interval[0] } else interval;
    }

    fn moved(self: *const Finder, side: usize, interval: Interval) Interval {
        return .{ interval[0] + self.origin[side], interval[1] + self.origin[side] };
    }

    /// A gap that separates what is beside one another on side `side`. Its parts are the last that were added.
    fn add(self: *Finder, side: usize, is_column: bool, at: usize, count: usize, across: Interval, first: usize) Allocator.Error!*Line {
        const line = try self.lines.addOne(self.allocator);
        line.* = .{
            .is_column = is_column,
            .is_upright = side == 0,
            .index = @intCast(at),
            .count = @intCast(count),
            .across = self.moved(side, across),
            .first_part = @intCast(first),
            .part_count = @intCast(self.parts.items.len - first),
        };
        return line;
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // In columns of another container: "row gaps should be suppressed if [they are] split across fragmentainer breaks or [are] the last content before a break" (CSS Gap Decorations 1 3.1)
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// A place in one of the pieces, from the top of what is in that.
    const Spot = struct { piece: usize, y: f64 };

    /// Where a row begins, and where it ends.
    const Span = struct {
        from: Spot,
        to: Spot,

        fn cover(self: *?Span, other: Span) void {
            const own = &(self.* orelse {
                self.* = other;
                return;
            });
            if (isBefore(other.from, own.from)) own.from = other.from;
            if (isBefore(own.to, other.to)) own.to = other.to;
        }

        fn isBefore(a: Spot, b: Spot) bool {
            return if (a.piece != b.piece) a.piece < b.piece else a.y < b.y;
        }
    };

    fn inPieces(self: *const Finder) bool {
        return self.pieces.len > 1;
    }

    /// How high what is in piece `k` may be.
    fn heightOf(self: *const Finder, k: usize) f64 {
        return self.pieces[k].height - (if (k == 0) self.edges[0] else 0) - (if (k + 1 == self.pieces.len) self.edges[2] else 0);
    }

    /// The piece that a point is in, or that is the nearest one, from the corner of the box.
    fn spotAt(self: *const Finder, x: f64, y: f64) Spot {
        var best: usize = 0;
        var least = std.math.inf(f64);
        for (self.pieces, 0..) |*piece, k| {
            const far = @max(0, piece.x - x, x - piece.x - piece.width) + @max(0, piece.y - y, y - piece.y - piece.height);
            if (far >= least) continue;
            best = k;
            least = far;
        }
        return .{ .piece = best, .y = y - self.pieces[best].y - if (best == 0) self.edges[0] else 0 };
    }

    /// Where box `index` is, with `above` it and `below`.
    fn spanOf(self: *const Finder, index: Index, above: f64, below: f64) Span {
        const box = self.tree.get(index);
        const x = self.edges[3] + box.x;
        const y = self.edges[0] + box.y;
        const own = self.tree.piecesOf(index) orelse &[_]platform.Rect{.{ .width = box.width, .height = box.height }};
        const first = &own[0];
        const last = &own[own.len - 1];
        var out: Span = .{ .from = self.spotAt(x + first.x + first.width / 2, y + first.y), .to = self.spotAt(x + last.x + last.width / 2, y + last.y + last.height) };
        out.from.y = @max(0, out.from.y - above);
        out.to.y += below;
        return out;
    }

    /// The rows that nothing is in are below those before them: `known` has the others, and `rows` where all would be in one piece.
    fn spansOf(self: *const Finder, rows: []const Interval, known: []const ?Span) Allocator.Error![]Span {
        const all = try self.allocator.alloc(Span, rows.len);
        for (rows, known, all, 0..) |row, own, *to, i| {
            to.* = own orelse unknown: {
                var from: Spot = if (i == 0) .{ .piece = 0, .y = row[0] } else .{ .piece = all[i - 1].to.piece, .y = all[i - 1].to.y + row[0] - rows[i - 1][1] };
                // (What is left of a gap behind a break is not there.)
                if (from.y >= self.heightOf(from.piece) and from.piece + 1 < self.pieces.len) from = .{ .piece = from.piece + 1, .y = 0 };
                var end: Spot = .{ .piece = from.piece, .y = from.y + row[1] - row[0] };
                while (end.piece + 1 < self.pieces.len and end.y > self.heightOf(end.piece)) {
                    end.y -= self.heightOf(end.piece);
                    end.piece += 1;
                }
                break :unknown .{ .from = from, .to = end };
            };
        }
        return all;
    }

    /// What of a row is in the piece that is asked of.
    fn seen(self: *const Finder, span: *const Span) ?Interval {
        const k = self.piece;
        if (k < span.from.piece or k > span.to.piece) return null;
        const from = if (k == span.from.piece) span.from.y else 0;
        return .{ from, @max(from, if (k == span.to.piece) span.to.y else self.heightOf(k)) };
    }

    /// The gap between two rows, if both sides of it are in that piece.
    fn gapSeen(self: *const Finder, a: *const Span, b: *const Span) ?Interval {
        return if (a.to.piece == self.piece and b.from.piece == self.piece) .{ @min(a.to.y, b.from.y), @max(a.to.y, b.from.y) } else null;
    }

    // ------------------------------------------------------------------------------------------------------------------------------------

    fn ofFlex(self: *Finder, index: Index, kept: *const Lines) Allocator.Error!void {
        const axes = kept.axes;
        const main_side: usize = if (axes.across) 0 else 1;
        const cross_side = main_side ^ 1;
        _ = index;
        const in_pieces = self.inPieces();
        // Where the lines are, from the top down or from the left, and in pieces what is seen there of each.
        const places = try self.allocator.alloc(?Interval, kept.lines.len);
        for (places, kept.lines) |*to, *line| to.* = .{ line.from, line.to };
        var spans: []Span = &.{};
        if (in_pieces and axes.across) {
            const known = try self.allocator.alloc(?Span, kept.lines.len);
            const rows = try self.allocator.alloc(Interval, kept.lines.len);
            for (kept.lines, known, rows) |*line, *own, *row| {
                own.* = null;
                row.* = .{ line.from, line.to };
                for (kept.items[line.first..][0..line.count], kept.beside[line.first..][0..line.count]) |item, free| Span.cover(own, self.spanOf(item, free[0], free[1]));
            }
            spans = try self.spansOf(rows, known);
            for (places, spans) |*to, *span| to.* = self.seen(span);
        }
        // Between two items of a line, in all of its height.
        const between = try self.allocator.alloc([]Interval, kept.lines.len);
        var total: usize = 0;
        for (kept.lines) |*line| total += line.count -| 1;
        var at: usize = 0;
        for (kept.lines, between, 0..) |*line, *own, k| {
            var found: std.ArrayList(Interval) = .empty;
            defer own.* = found.items;
            const here = places[k] orelse {
                at += line.count -| 1;
                continue;
            };
            for (line.first..line.first + (line.count -| 1)) |i| {
                defer at += 1;
                const interval = if (in_pieces and !axes.across) gap: {
                    const one = self.spanOf(kept.items[i], self.tree.get(kept.items[i]).margin[0], self.tree.get(kept.items[i]).margin[2]);
                    const other = self.spanOf(kept.items[i + 1], self.tree.get(kept.items[i + 1]).margin[0], self.tree.get(kept.items[i + 1]).margin[2]);
                    break :gap self.gapSeen(if (Span.isBefore(one.from, other.from)) &one else &other, if (Span.isBefore(one.from, other.from)) &other else &one) orelse continue;
                } else betweenTwo(self.marginBox(kept.items[i], main_side), self.marginBox(kept.items[i + 1], main_side));
                try found.append(self.allocator, interval);
                const first = self.parts.items.len;
                try self.parts.append(self.allocator, self.part(cross_side, here, axes.cross_start_far));
                const gap = try self.add(main_side, axes.across, at, total, interval, first);
                for ([_]?usize{ if (k > 0) k - 1 else null, if (k + 1 < kept.lines.len) k + 1 else null }) |beside| if (beside) |n| if (places[n]) |other| {
                    if (spans.len != 0 and self.gapSeen(&spans[@min(k, n)], &spans[@max(k, n)]) == null and self.gapSeen(&spans[@max(k, n)], &spans[@min(k, n)]) == null) continue;
                    const junction = self.moved(cross_side, betweenTwo(here, other));
                    if ((other[0] < here[0]) != axes.cross_start_far) gap.before = junction else gap.behind = junction;
                };
            }
        }
        // Between two lines, all along them.
        if (kept.lines.len < 2) return;
        for (0..kept.lines.len - 1) |k| {
            const is_back = kept.lines[k + 1].from < kept.lines[k].from;
            const across = if (spans.len != 0)
                self.gapSeen(&spans[if (is_back) k + 1 else k], &spans[if (is_back) k else k + 1]) orelse continue
            else
                betweenTwo(places[k].?, places[k + 1].?);
            var meets: std.ArrayList(Interval) = .empty;
            try meets.appendSlice(self.allocator, between[k]);
            try meets.appendSlice(self.allocator, between[k + 1]);
            const first = self.parts.items.len;
            const all: Interval = .{ 0, if (in_pieces and !axes.across) self.heightOf(self.piece) else kept.main };
            try self.partsBetween(main_side, all, try joined(meets.items), axes.main_start_far);
            _ = try self.add(cross_side, !axes.across, k, kept.lines.len - 1, across, first);
        }
    }

    fn marginBox(self: *const Finder, index: Index, side: usize) Interval {
        const box = self.tree.get(index);
        if (side == 0 and self.inPieces()) {
            // (What is across is the same in each piece.)
            const width = if (self.tree.piecesOf(index)) |own| own[0].width else box.width;
            const first = if (self.tree.piecesOf(index)) |own| own[0].x else 0;
            const x = box.x + first - self.pieces[self.spanOf(index, 0, 0).from.piece].x;
            return .{ x - box.margin[3], x + width + box.margin[1] };
        }
        return if (side == 0) .{ box.x - box.margin[3], box.x + box.width + box.margin[1] } else .{ box.y - box.margin[0], box.y + box.height + box.margin[2] };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------

    /// The columns between two boxes across them: "column gaps in multicol containers do not overlap row gaps, similar to flex" (3.1), and between two lines of columns there is a row gap.
    ///
    /// `end`: the lines of the last row go down to the end of a container that says how high it is, below the columns that were made as high as one another in it (Chrome 160 and Firefox 162; Safari
    /// 27.3 ends them with the columns).
    fn ofColumns(self: *Finder, kept: *const columns.Kept, row: *const columns.Row, end: f64) Allocator.Error!void {
        const shape = &kept.shape;
        // (Of one that goes on in other columns of the container around: the lines in the one that is asked of, or its part there.)
        const has_lines = row.tops.len != 0;
        const has_parts = !has_lines and row.folds.len != 0;
        var begin: usize = 0;
        var lines: usize = 1;
        if (self.piece < row.fold) return;
        const behind: usize = self.piece - row.fold;
        if (has_lines) {
            while (begin < row.tops.len and row.tops[begin].at < behind) begin += 1;
            lines = begin;
            while (lines < row.tops.len and row.tops[lines].at == behind) lines += 1;
        } else if (behind >= @max(1, row.folds.len)) return;
        for (begin..lines) |n| {
            const before = (if (has_parts) behind else n) * shape.count;
            const used = if (has_lines or has_parts) @min(shape.count, row.used -| before) else row.used;
            // APPROXIMATION: a style may ask for 65,535 columns, and those that hold nothing have lines between them only where `rule-visibility-items` says so: of these no more than anybody sees.
            const count = @max(used, @min(shape.count, 4096));
            const above = if (behind == 0) row.y else 0;
            const range: Interval = if (has_lines) .{ row.tops[n].y, row.tops[n].y + row.folds[n] } else if (has_parts) .{ above, above + row.folds[behind] } else .{ above, @max(end, above + row.height) };
            for (1..count) |i| {
                const first = self.parts.items.len;
                var one = self.part(1, range, false);
                one.has_near = i <= used;
                one.has_far = i < used;
                try self.parts.append(self.allocator, one);
                const line = try self.add(0, true, i - 1, count - 1, kept.gapBefore(@intCast(i)), first);
                if (n > begin) line.before = self.moved(1, betweenLines(row, n - 1));
                if (n + 1 < lines) line.behind = self.moved(1, betweenLines(row, n));
            }
            if (n + 1 == lines) return;
            const first = self.parts.items.len;
            for (0..shape.count) |i| {
                const gap = kept.gapBefore(@intCast(i));
                const x = if (shape.from_right) gap[0] - shape.width else gap[1];
                var one = self.part(0, .{ x, x + shape.width }, shape.from_right);
                one.has_near = i < used;
                one.has_far = i + before + shape.count < row.used;
                try self.parts.append(self.allocator, one);
            }
            _ = try self.add(1, false, n, lines - 1, betweenLines(row, n), first);
        }
    }

    /// Whether the last box in `index`, a container of columns, is one across all of them.
    fn endsAcross(tree: *const Tree, index: Index) bool {
        var at = index;
        while (true) {
            var last: Index = box_tree.none;
            var it = tree.children(at);
            while (it.next()) |child| if (tree.get(child).inFlow()) {
                last = child;
            };
            if (last == box_tree.none or !tree.get(last).isBlockLevel()) return false;
            if (tree.get(last).style.column_span) return true;
            at = last;
        }
    }

    /// The gap between line `n` of columns and the next one.
    fn betweenLines(row: *const columns.Row, n: usize) Interval {
        return .{ row.tops[n].y + row.folds[n], row.tops[n + 1].y };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------

    fn ofGrid(self: *Finder, kept: *const grid.Kept) Allocator.Error!void {
        // (An `auto-fit` track with nothing in it is none, and the gaps beside it are one: "a given set of collapsed gutters consume exactly one gap decoration", 4.6.)
        var tracks: [2][]Interval = undefined;
        var places: [2][]u32 = undefined;
        for (&kept.sides, &tracks, &places) |*side, *own, *place| {
            var all: std.ArrayList(Interval) = .empty;
            place.* = try self.allocator.alloc(u32, side.tracks.len + 1);
            for (side.tracks, side.collapsed, place.*[0..side.tracks.len]) |*track, is_collapsed, *to| {
                to.* = @intCast(all.items.len);
                if (!is_collapsed) try all.append(self.allocator, .{ @min(track[0], track[1]), @max(track[0], track[1]) });
            }
            place.*[side.tracks.len] = @intCast(all.items.len);
            own.* = all.items;
        }
        const wide = tracks[0].len;
        if (wide == 0 or tracks[1].len == 0) return;
        // Which item has each cell.
        const owners = try self.allocator.alloc(u32, wide * tracks[1].len);
        @memset(owners, 0);
        for (kept.cells, 1..) |*cell, n| for (places[1][cell.first[1]]..places[1][cell.last[1]]) |row| {
            for (owners[row * wide ..][places[0][cell.first[0]]..places[0][cell.last[0]]]) |*owner| owner.* = @intCast(n);
        };
        const Cells = struct {
            owners: []const u32,
            wide: usize,
            side: usize,
            /// Who has track `i` of the side at track `j` of the other one.
            fn at(cells: *const @This(), i: usize, j: usize) u32 {
                return cells.owners[if (cells.side == 0) j * cells.wide + i else i * cells.wide + j];
            }
        };
        // (Of a grid in pieces: where its rows are, and what of each is in this one.)
        var spans: []Span = &.{};
        const seen_rows = try self.allocator.alloc(?Interval, tracks[1].len);
        for (seen_rows, tracks[1]) |*to, track| to.* = track;
        if (self.inPieces()) {
            const known = try self.allocator.alloc(?Span, tracks[1].len);
            @memset(known, null);
            for (kept.cells) |*cell| {
                const from = places[1][cell.first[1]];
                const to = places[1][cell.last[1]];
                if (to <= from) continue;
                const span = self.spanOf(cell.box, cell.at, cell.to);
                if (to == from + 1) Span.cover(&known[from], span);
            }
            // (One in several rows says where the first one begins and the last one ends, and those between are below one another.)
            for (kept.cells) |*cell| {
                const from = places[1][cell.first[1]];
                const to = places[1][cell.last[1]];
                if (to <= from + 1 or known[from] != null) continue;
                const span = self.spanOf(cell.box, cell.at, cell.to);
                const high = tracks[1][from][1] - tracks[1][from][0];
                known[from] = .{ .from = span.from, .to = .{ .piece = span.from.piece, .y = @min(span.from.y + high, @max(span.from.y, self.heightOf(span.from.piece))) } };
            }
            spans = try self.spansOf(tracks[1], known);
            for (seen_rows, spans) |*to, *span| to.* = self.seen(span);
        }
        for (0..2) |side| {
            const own = tracks[side];
            const other = tracks[side ^ 1];
            const cells: Cells = .{ .owners = owners, .wide = wide, .side = side };
            if (own.len < 2) continue;
            for (0..own.len - 1) |i| {
                const first = self.parts.items.len;
                const across = if (side == 0 or spans.len == 0) betweenTwo(own[i], own[i + 1]) else self.gapSeen(&spans[i], &spans[i + 1]) orelse continue;
                for (other, 0..) |whole, j| {
                    var track = if (side == 0) seen_rows[j] orelse continue else whole;
                    // (Behind the last one here what is left of the gap goes with it, where the next one is in another piece.)
                    if (side == 0 and spans.len != 0 and j + 1 < other.len and seen_rows[j + 1] == null) track[1] = @max(track[1], self.heightOf(self.piece));
                    var one = self.part(side ^ 1, track, kept.sides[side ^ 1].far);
                    const near = cells.at(i, j);
                    const far = cells.at(i + 1, j);
                    one.is_covered = near != 0 and near == far;
                    one.has_near = near != 0;
                    one.has_far = far != 0;
                    one.is_flanked = j + 1 < other.len and (side == 1 or seen_rows[j + 1] != null) and near != 0 and far != 0 and near == cells.at(i, j + 1) and far == cells.at(i + 1, j + 1);
                    try self.parts.append(self.allocator, one);
                }
                if (self.parts.items.len == first) continue;
                _ = try self.add(side, kept.sides[side].axis == .columns, i, own.len - 1, across, first);
            }
        }
    }

    // ------------------------------------------------------------------------------------------------------------------------------------

    /// Lanes: the gutters between two tracks go all along them, and before each item but the first of a track is one as wide as that alone (CSS Grid 3 6.1).
    fn ofLanes(self: *Finder, kept: *const grid.Kept, s: usize) Allocator.Error!void {
        const side = &kept.sides[s];
        const along = &kept.sides[s ^ 1];
        if (along.tracks.len == 0) return;
        const range = along.tracks[0];
        // (From the start of the lanes to where that is on the page.)
        const far = along.far;
        const order = try self.allocator.alloc(*const Cell, kept.cells.len);
        for (order, kept.cells) |*to, *cell| to.* = cell;
        sorting.stable(*const Cell, order, {}, struct {
            fn lessThan(_: void, a: *const Cell, b: *const Cell) bool {
                return a.at < b.at;
            }
        }.lessThan);
        // Where the gutters between two tracks are, on the page.
        const between = try self.allocator.alloc(?Interval, side.tracks.len);
        var count: usize = 0;
        {
            var before: ?usize = null;
            for (side.tracks, side.collapsed, between, 0..) |*track, is_collapsed, *own, i| {
                own.* = null;
                if (is_collapsed) continue;
                if (before) |last| {
                    own.* = betweenTwo(low(side.tracks[last]), low(track.*));
                    count += 1;
                }
                before = i;
            }
        }
        const gutters = try self.allocator.alloc(std.ArrayList(Interval), side.tracks.len);
        @memset(gutters, .empty);
        const ends = try self.allocator.alloc(f64, side.tracks.len);
        @memset(ends, -1);
        for (side.tracks, gutters, ends, 0..) |*track, *own, *end, i| {
            const first_line = self.lines.items.len;
            for (order) |cell| {
                if (i < cell.first[s] or i >= cell.last[s]) continue;
                // "Each grid item except the first in a grid track": one that was put into a hole before all others is that first one.
                if (end.* >= 0) {
                    const gutter = placed(range[0], far, .{ cell.at - kept.gap, cell.at });
                    try own.append(self.allocator, gutter);
                    const first = self.parts.items.len;
                    var one = self.part(s, low(track.*), side.far);
                    one.has_near = @abs(end.* - (cell.at - kept.gap)) < 1.0 / 64.0;
                    try self.parts.append(self.allocator, one);
                    const line = try self.add(s ^ 1, along.axis == .columns, 0, 0, gutter, first);
                    if (between[i]) |interval| line.before = self.moved(s, interval);
                    for (between[i + 1 ..]) |next| if (next) |interval| {
                        line.behind = self.moved(s, interval);
                        break;
                    };
                }
                end.* = @max(end.*, cell.to);
            }
            // "Values are assigned independently in each grid track" (4.6).
            const lines = self.lines.items[first_line..];
            for (lines, 0..) |*line, n| {
                line.index = @intCast(n);
                line.count = @intCast(lines.len);
            }
        }
        // (They go to the ends of the content box where the lanes do not.)
        const all: Interval = .{ @min(low(range)[0], 0), @max(low(range)[1], kept.length) };
        var n: usize = 0;
        var last: usize = 0;
        for (side.collapsed, between, 0..) |is_collapsed, interval, i| {
            if (is_collapsed) continue;
            defer last = i;
            const across = interval orelse continue;
            var meets: std.ArrayList(Interval) = .empty;
            var edges: std.ArrayList(f64) = .empty;
            for ([_]usize{ last, i }) |one| try meets.appendSlice(self.allocator, gutters[one].items);
            for (kept.cells) |*cell| {
                const is_near = cell.first[s] <= last and cell.last[s] > last;
                const is_far = cell.first[s] <= i and cell.last[s] > i;
                if (!is_near and !is_far) continue;
                const own = placed(range[0], far, .{ cell.at, cell.to });
                try edges.appendSlice(self.allocator, &own);
                if (!is_near or !is_far) continue;
                // An item over both tracks is as far from what is before and behind it as from any other.
                if (own[0] - kept.gap > all[0]) try meets.append(self.allocator, .{ own[0] - kept.gap, own[0] });
                if (own[1] + kept.gap < all[1]) try meets.append(self.allocator, .{ own[1], own[1] + kept.gap });
            }
            const first = self.parts.items.len;
            try self.partsBetween(s ^ 1, all, try joined(meets.items), far);
            try self.splitAt(first, edges.items, self.origin[s ^ 1]);
            for (self.parts.items[first..]) |*one| {
                const middle = (one.from + one.to) / 2 - self.origin[s ^ 1];
                one.has_near = false;
                one.has_far = false;
                for (kept.cells) |*cell| {
                    const own = placed(range[0], far, .{ cell.at, cell.to });
                    if (own[0] > middle or middle > own[1]) continue;
                    const is_near = cell.first[s] <= last and cell.last[s] > last;
                    const is_far = cell.first[s] <= i and cell.last[s] > i;
                    if (is_near) one.has_near = true;
                    if (is_far) one.has_far = true;
                    if (is_near and is_far) one.is_covered = true;
                }
            }
            const line = try self.add(s, side.axis == .columns, if (kept.reversed) count - 1 - n else n, count, across, first);
            line.is_grid_axis = true;
            n += 1;
        }
    }

    /// The parts from `first` on are parts of their own up to each of `edges`: what is beside them is another one there, and nothing meets them.
    fn splitAt(self: *Finder, first: usize, edges: []f64, origin: f64) Allocator.Error!void {
        if (edges.len == 0) return;
        sorting.stable(f64, edges, {}, std.sort.asc(f64));
        const before = try self.allocator.dupe(Part, self.parts.items[first..]);
        self.parts.shrinkRetainingCapacity(first);
        for (before) |*one| {
            const is_back = one.to < one.from;
            var rest = one.*;
            for (0..edges.len) |k| {
                const at = edges[if (is_back) edges.len - 1 - k else k] + origin;
                const is_inside = if (is_back) at < rest.from - 1.0 / 64.0 and at > rest.to + 1.0 / 64.0 else at > rest.from + 1.0 / 64.0 and at < rest.to - 1.0 / 64.0;
                if (!is_inside) continue;
                var piece = rest;
                piece.to = at;
                piece.is_flanked = true;
                try self.parts.append(self.allocator, piece);
                rest.from = at;
            }
            try self.parts.append(self.allocator, rest);
        }
    }

    fn low(edges: [2]f64) Interval {
        return .{ @min(edges[0], edges[1]), @max(edges[0], edges[1]) };
    }

    fn placed(start: f64, far: bool, interval: Interval) Interval {
        return if (far) .{ start - interval[1], start - interval[0] } else .{ start + interval[0], start + interval[1] };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------

    fn part(self: *const Finder, side: usize, interval: Interval, far: bool) Part {
        const own = self.moved(side, interval);
        return if (far) .{ .from = own[1], .to = own[0] } else .{ .from = own[0], .to = own[1] };
    }

    /// What `meets`, in their order, leave of `all`: from the far end where the gap goes from there.
    fn partsBetween(self: *Finder, side: usize, all: Interval, meets: []const Interval, far: bool) Allocator.Error!void {
        for (0..meets.len + 1) |k| {
            const i = if (far) meets.len - k else k;
            const from = if (i == 0) all[0] else meets[i - 1][1];
            const to = if (i == meets.len) all[1] else meets[i][0];
            try self.parts.append(self.allocator, self.part(side, .{ from, @max(from, to) }, far));
        }
    }
};

/// What is between two that do not overlap, or what they have both where they do.
fn betweenTwo(a: Interval, b: Interval) Interval {
    const own: Interval = if (a[0] <= b[0]) .{ a[1], b[0] } else .{ b[1], a[0] };
    return .{ @min(own[0], own[1]), @max(own[0], own[1]) };
}

/// `all` in their order, those that touch as one.
fn joined(all: []Interval) Allocator.Error![]Interval {
    sorting.stable(Interval, all, {}, struct {
        fn lessThan(_: void, a: Interval, b: Interval) bool {
            return a[0] < b[0];
        }
    }.lessThan);
    var count: usize = 0;
    for (all) |interval| {
        if (count != 0 and interval[0] <= all[count - 1][1] + 1.0 / 128.0) {
            all[count - 1][1] = @max(all[count - 1][1], interval[1]);
        } else {
            all[count] = interval;
            count += 1;
        }
    }
    return all[0..count];
}
