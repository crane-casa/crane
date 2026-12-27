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
    /// The items, in the order in which they are placed.
    items: []const Index,

    pub const One = struct { first: usize, count: usize, from: f64, to: f64 };

    pub fn deinit(self: *const Lines, allocator: Allocator) void {
        allocator.free(self.lines);
        allocator.free(self.items);
    }
};

/// Which cells an item of a grid has: its tracks on side 0 and side 1. In lanes (lanes.zig) it has all of the one track on their side, and there it goes from `at` to `to`.
pub const Cell = struct { first: [2]u32, last: [2]u32, at: f64 = 0, to: f64 = 0 };

const Interval = [2]f64;

pub const Finder = struct {
    allocator: Allocator,
    tree: *const Tree,
    /// Where the content box begins on the page.
    origin: [2]f64,
    /// Which piece of the box is asked of, where it is in several columns of another container.
    piece: usize = 0,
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
            for (kept.rows) |*row| if (row.height < std.math.inf(f64)) try self.ofColumns(kept, row);
        } else return null;
        if (self.lines.items.len == 0) return null;
        return .{ .kind = kind, .lines = self.lines.items.ptr, .count = @intCast(self.lines.items.len), .parts = self.parts.items.ptr };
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

    fn ofFlex(self: *Finder, index: Index, kept: *const Lines) Allocator.Error!void {
        const axes = kept.axes;
        const main_side: usize = if (axes.across) 0 else 1;
        const cross_side = main_side ^ 1;
        _ = index;
        // Between two items of a line, in all of its height.
        const between = try self.allocator.alloc([]Interval, kept.lines.len);
        var total: usize = 0;
        for (kept.lines) |*line| total += line.count -| 1;
        var at: usize = 0;
        for (kept.lines, between, 0..) |*line, *own, k| {
            own.* = try self.allocator.alloc(Interval, line.count -| 1);
            for (own.*, line.first..) |*interval, i| {
                interval.* = betweenTwo(self.marginBox(kept.items[i], main_side), self.marginBox(kept.items[i + 1], main_side));
                const first = self.parts.items.len;
                try self.parts.append(self.allocator, self.part(cross_side, .{ line.from, line.to }, axes.cross_start_far));
                const gap = try self.add(main_side, axes.across, at, total, interval.*, first);
                at += 1;
                for ([_]?*const Lines.One{ if (k > 0) &kept.lines[k - 1] else null, if (k + 1 < kept.lines.len) &kept.lines[k + 1] else null }) |beside| if (beside) |other| {
                    const junction = self.moved(cross_side, betweenTwo(.{ line.from, line.to }, .{ other.from, other.to }));
                    if ((other.from < line.from) != axes.cross_start_far) gap.before = junction else gap.behind = junction;
                };
            }
        }
        // Between two lines, all along them.
        if (kept.lines.len < 2) return;
        for (0..kept.lines.len - 1) |k| {
            const one = &kept.lines[k];
            const other = &kept.lines[k + 1];
            var meets: std.ArrayList(Interval) = .empty;
            try meets.appendSlice(self.allocator, between[k]);
            try meets.appendSlice(self.allocator, between[k + 1]);
            const first = self.parts.items.len;
            try self.partsBetween(main_side, .{ 0, kept.main }, try joined(meets.items), axes.main_start_far);
            _ = try self.add(cross_side, !axes.across, k, kept.lines.len - 1, betweenTwo(.{ one.from, one.to }, .{ other.from, other.to }), first);
        }
    }

    fn marginBox(self: *const Finder, index: Index, side: usize) Interval {
        const box = self.tree.get(index);
        return if (side == 0) .{ box.x - box.margin[3], box.x + box.width + box.margin[1] } else .{ box.y - box.margin[0], box.y + box.height + box.margin[2] };
    }

    // ------------------------------------------------------------------------------------------------------------------------------------

    /// The columns between two boxes across them: "column gaps in multicol containers do not overlap row gaps, similar to flex" (3.1), and between two lines of columns there is a row gap.
    fn ofColumns(self: *Finder, kept: *const columns.Kept, row: *const columns.Row) Allocator.Error!void {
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
            const count = @max(used, shape.count);
            const above = if (behind == 0) row.y else 0;
            const range: Interval = if (has_lines) .{ row.tops[n].y, row.tops[n].y + row.folds[n] } else .{ above, above + if (has_parts) row.folds[behind] else row.height };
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
        for (0..2) |side| {
            const own = tracks[side];
            const other = tracks[side ^ 1];
            const cells: Cells = .{ .owners = owners, .wide = wide, .side = side };
            if (own.len < 2) continue;
            for (0..own.len - 1) |i| {
                const first = self.parts.items.len;
                for (other, 0..) |track, j| {
                    var one = self.part(side ^ 1, track, kept.sides[side ^ 1].far);
                    const near = cells.at(i, j);
                    const far = cells.at(i + 1, j);
                    one.is_covered = near != 0 and near == far;
                    one.has_near = near != 0;
                    one.has_far = far != 0;
                    one.is_flanked = j + 1 < other.len and near != 0 and far != 0 and near == cells.at(i, j + 1) and far == cells.at(i + 1, j + 1);
                    try self.parts.append(self.allocator, one);
                }
                _ = try self.add(side, kept.sides[side].axis == .columns, i, own.len - 1, betweenTwo(own[i], own[i + 1]), first);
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
