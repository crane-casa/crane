//! Grid lanes (CSS Grid Layout 3): a grid with tracks on one axis alone. Along the other the items are one behind the other in their tracks, each where the tracks that it takes are filled least.
//!
//! It is a grid as grid.zig lays one out, whose other side has one track, as long as all of the lanes: how large the tracks are is found there, with a copy of each item that may be anywhere in every
//! place where it may be (3.4, `copies`). Which tracks an item takes is found here (4.4), and what is free behind it (6.4).
//!
//! In columns an item has its tracks before it is measured, for how high it is, is of how wide they are; and the next one has its own after that. In rows how wide the items are is known first, and
//! all of them have their places when the rows have their heights.
//!
//! Blink's grid_lanes_layout_algorithm.cc and WebKit's GridMasonryLayout.cpp were read for the design; no code is taken. What the text leaves open is as in Chrome 160: `normal` is `start` along the
//! lanes, and an item that says where it is does not move the cursor.

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");
const block = @import("block.zig");
const flex = @import("flex.zig");
const grid_mod = @import("grid.zig");
const subgrid = @import("subgrid.zig");
const style_mod = @import("style.zig");

const Allocator = std.mem.Allocator;
const Grid = grid_mod.Grid;
const Item = grid_mod.Item;

const inf = std.math.inf(f64);
const nan = std.math.nan(f64);

/// What is nothing: a sum of lengths is off by less.
const nothing = 1.0 / 256.0;

pub const Lanes = struct {
    /// Which side of the grid has the tracks, 0 for what lies across the page: the items go along the other one.
    side: usize,
    /// `track-reverse`: from the last track to the first.
    reversed: bool,
    /// `dense`.
    packs: bool,
    /// How long the lanes are was known before anything in them was.
    has_size: bool,
    /// How often the tracks of `repeat(auto-fill)` repeat is of how large the items are (3.1.1), and how often that is once they have said it.
    counts: bool = false,
    times: ?u32 = null,
    /// Where the next item of each track begins, from the start of the lanes: 0, or behind the last one and the gap.
    running: []f64 = &.{},
    /// Where the last item ends that ends last.
    end: f64 = 0,
    /// The line behind the last item that was placed, "the auto-placement cursor", and the same before that one was.
    cursor: usize = 0,
    cursor_before: usize = 0,
    /// What was left free between two items of a track: the later one takes other tracks too.
    holes: std.ArrayList(Hole) = .empty,

    const Hole = struct { track: usize, from: f64, to: f64 };

    /// Where the items say that they are, and how many tracks there are.
    pub fn begin(self: *Lanes, grid: *Grid) Allocator.Error!void {
        const side = &grid.sides[self.side];
        const allocator = grid.allocator;
        var low: i32 = 0;
        var high: i32 = @intCast(side.names.explicit);
        var widest: i32 = 0;
        const lines = try allocator.alloc(grid_mod.Lines, grid.items.len);
        for (grid.items, lines) |*item, *own| {
            const placement = grid.ctx.tree.get(item.box).style.placement;
            own.* = if (placement) |p| (if (side.axis == .columns) side.names.resolve(&p.column_start, &p.column_end) else side.names.resolve(&p.row_start, &p.row_end)) else .{};
            if (side.given) Grid.within(side, own);
            if (own.definite) {
                low = @min(low, own.from);
                high = @max(high, own.to());
            } else widest = @max(widest, own.span);
        }
        high = @max(high, low + widest);
        side.before = @intCast(-low);
        side.tracks = try allocator.alloc(grid_mod.Track, @intCast(high - low));
        self.running = try allocator.alloc(f64, side.tracks.len);
        const along = &grid.sides[self.side ^ 1];
        // 8: "there exist only two lines ... for placement: line 1 ... the start edge of the stacking range, line 2 ... the end edge".
        along.names.explicit = 1;
        along.tracks = try allocator.alloc(grid_mod.Track, 1);
        along.tracks[0] = .{ .min = .automatic, .max = .automatic };
        for (grid.items, lines) |*item, *own| {
            item.is_free = !own.definite;
            item.wide = own.span;
            // (One that may be anywhere is asked for all of them.)
            item.first[self.side] = if (item.is_free) 0 else @intCast(own.from - low);
            item.last[self.side] = if (item.is_free) @intCast(side.tracks.len) else @intCast(own.to() - low);
            item.first[self.side ^ 1] = 0;
            item.last[self.side ^ 1] = 1;
        }
        self.restart();
    }

    fn restart(self: *Lanes) void {
        @memset(self.running, 0);
        self.end = 0;
        self.cursor = if (self.reversed) self.running.len else 0;
        self.holes.clearRetainingCapacity();
    }

    /// 3.3.1: which tracks of `repeat(auto-fit)` count as having something in them: those of the items that say where they are, which are in `used`, and of the others as many as all the free items
    /// take, from the first one.
    pub fn occupy(items: []const Item, used: []bool) void {
        var count: usize = 0;
        for (items) |*item| if (item.is_free) {
            count += item.wide;
        };
        for (used) |*is| {
            if (count == 0) return;
            if (is.*) continue;
            is.* = true;
            count -= 1;
        }
    }

    /// Whether an item may be in so many tracks from `first` on: "a collapsed grid track cannot accept placement of auto-placed items".
    fn takesAny(grid: *const Grid, s: usize, first: usize, wide: usize) bool {
        for (grid.sides[s].tracks[first..][0..wide]) |*track| if (track.collapsed) return false;
        return true;
    }

    /// 3.4: the items as the tracks are sized for them: each one that may be anywhere is in every place where it may be. Those of one place are one, with the most that any of them takes (3.4.2).
    pub fn copies(self: *const Lanes, grid: *Grid) Allocator.Error![]Item {
        const s = self.side;
        const count = grid.sides[s].tracks.len;
        const any = for (grid.items) |*item| {
            if (item.is_free) break true;
        } else false;
        if (!any and self.times == null) return grid.items;
        var out: std.ArrayList(Item) = .empty;
        var known: std.AutoHashMapUnmanaged(u64, usize) = .empty;
        for (grid.items) |*item| {
            if (!item.is_free) {
                try out.append(grid.allocator, item.*);
                if (s == 0) out.items[out.items.len - 1].takes[0] = grid.takesAcross(item, item.outer);
                continue;
            }
            const wide = @min(item.wide, count);
            for (0..count + 1 - wide) |first| {
                if (!takesAny(grid, s, first, wide)) continue;
                var one = item.*;
                one.first[s] = @intCast(first);
                one.last[s] = @intCast(first + wide);
                if (s == 0) {
                    one.takes[0] = grid.takesAcross(&one, one.outer);
                } else try grid.takesDown(&one);
                // (What is in a subgrid is there for it.)
                if (grid.has_subgrids and subgrid.isOn(grid.ctx.tree, grid.ctx.tree.get(item.box), s)) {
                    try out.append(grid.allocator, one);
                    continue;
                }
                const place = try known.getOrPut(grid.allocator, @as(u64, first) << 32 | wide);
                if (!place.found_existing) {
                    place.value_ptr.* = out.items.len;
                    try out.append(grid.allocator, one);
                    continue;
                }
                const takes = &out.items[place.value_ptr.*].takes[s];
                takes.least = @max(takes.least, one.takes[s].least);
                takes.min = @max(takes.min, one.takes[s].min);
                takes.max = @max(takes.max, one.takes[s].max);
            }
        }
        return out.items;
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // 4.4: which tracks, and where in them
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// 3.1.1: how often tracks repeat that are as large as what is in them. A hypothetical size is found for each, with every item in every place that it may have among so many of them that the widest
    /// may begin at each.
    pub fn recount(self: *Lanes, grid: *Grid) Allocator.Error!void {
        const s = self.side;
        const side = &grid.sides[s];
        const template = side.template;
        const each = template.repeat_count;
        self.counts = false;
        var widest: u32 = 1;
        const all = try grid.allocator.dupe(Item, grid.items);
        for (all) |*item| {
            item.is_free = true;
            widest = @max(widest, item.wide);
        }
        const before = side.*;
        const items = grid.items;
        side.times = @min((2 * each + widest - 2) / each, grid_mod.most_lines);
        side.sized = template.track_count + (side.times - 1) * each;
        side.before = 0;
        side.tracks = try grid.allocator.alloc(grid_mod.Track, side.sized);
        for (side.tracks, 0..) |*track, i| track.* = grid.trackOf(side, grid.specOf(side, i) orelse &Grid.automatic_track);
        grid.items = all;
        grid.items = try self.copies(grid);
        if (grid.has_subgrids) grid.items = try grid.flattened(s);
        try grid.fitContents(s);
        var others: f64 = 0;
        const sizes = try grid.allocator.alloc(f64, each);
        @memset(sizes, 1);
        for (side.tracks, 0..) |*track, i| {
            const first = template.repeat_first;
            if (i >= first and i < first + side.times * each) {
                const size = &sizes[(i - first) % each];
                size.* = @max(size.*, track.base);
            } else others += track.base + side.gap;
        }
        var sum: f64 = 0;
        for (sizes) |size| sum += size + side.gap;
        side.* = before;
        grid.items = items;
        self.times = grid.timesIn(side, s, others, sum);
        try grid.makeExplicit(side, s);
        try self.begin(grid);
        try grid.makeTracks(side, s);
    }

    /// How far all of so many tracks are filled.
    fn filled(self: *const Lanes, first: usize, wide: usize) f64 {
        var most: f64 = 0;
        for (self.running[first..][0..wide]) |at| most = @max(most, at);
        return most;
    }

    /// 4.2: how much farther the tracks may be filled that count as filled the least.
    fn toleranceOf(self: *const Lanes, grid: *const Grid) f64 {
        const own = grid.definition.tolerance;
        return if (own.kind == .none) inf else @max(0, style_mod.resolveOr(grid.style, own, grid.sides[self.side].size, 0));
    }

    /// The tracks of `item`, and where it begins in them.
    pub fn choose(self: *Lanes, grid: *const Grid, item: *Item) void {
        const s = self.side;
        self.cursor_before = self.cursor;
        if (item.is_free) {
            const count = self.running.len;
            const wide = @min(item.wide, count);
            var least = inf;
            for (0..count + 1 - wide) |first| if (takesAny(grid, s, first, wide)) {
                least = @min(least, self.filled(first, wide));
            };
            const most = least + self.toleranceOf(grid);
            var chosen: ?usize = null;
            var behind_cursor = false;
            for (0..count + 1 - wide) |i| {
                const first = if (self.reversed) count - wide - i else i;
                if (behind_cursor or !takesAny(grid, s, first, wide) or self.filled(first, wide) > most) continue;
                behind_cursor = if (self.reversed) first + wide <= self.cursor else first >= self.cursor;
                if (chosen == null or behind_cursor) chosen = first;
            }
            const first = chosen orelse 0;
            self.cursor = if (self.reversed) first else first + wide;
            item.first[s] = @intCast(first);
            item.last[s] = @intCast(first + wide);
        }
        item.at = self.filled(item.first[s], item.span(s));
    }

    /// `item`, which was chosen a place, is so long, with its margins.
    pub fn take(self: *Lanes, grid: *const Grid, item: *Item, long: f64) Allocator.Error!void {
        const s = self.side;
        const gap = grid.sides[s ^ 1].gap;
        item.long = long;
        // "The outer sizes of the box are floored at zero."
        const length = @max(0, long);
        if (self.packs and try self.fillHole(grid, item, length)) return;
        for (self.running[item.first[s]..item.last[s]], item.first[s]..) |*at, track| {
            if (self.packs and item.at - gap > at.* + nothing) try self.holes.append(grid.allocator, .{ .track = track, .from = at.*, .to = item.at - gap });
            at.* = item.at + length + gap;
        }
        self.end = @max(self.end, item.at + length);
    }

    /// 4.4 step 4: whether `item` goes into what was left free before, "where the spanned tracks have the same total used size as the tracks into which it is currently placed": into the highest such
    /// place, or of those that are as good as that, the first.
    fn fillHole(self: *Lanes, grid: *const Grid, item: *Item, length: f64) Allocator.Error!bool {
        const s = self.side;
        const count = self.running.len;
        const wide = item.span(s);
        const size = grid.areaOf(item, s);
        var least = inf;
        const starts = if (item.is_free) count + 1 - wide else 1;
        const best = try grid.allocator.alloc(f64, starts);
        for (best, 0..) |*at, i| {
            const first = if (item.is_free) i else item.first[s];
            at.* = inf;
            if (item.is_free and !takesAny(grid, s, first, wide)) continue;
            var one = item.*;
            one.first[s] = @intCast(first);
            one.last[s] = @intCast(first + wide);
            if (@abs(grid.areaOf(&one, s) - size) > nothing) continue;
            for (self.holes.items) |*hole| if (hole.track >= first and hole.track < first + wide and hole.from < at.* and self.fits(first, wide, hole.from, length)) {
                at.* = hole.from;
            };
            least = @min(least, at.*);
        }
        if (least == inf or least > item.at) return false;
        const most = least + self.toleranceOf(grid);
        for (0..starts) |k| {
            const i = if (self.reversed) starts - 1 - k else k;
            if (best[i] > most or best[i] == inf) continue;
            const first = if (item.is_free) i else item.first[s];
            item.at = best[i];
            item.first[s] = @intCast(first);
            item.last[s] = @intCast(first + wide);
            break;
        }
        try self.cut(grid, item, length);
        self.cursor = self.cursor_before;
        return true;
    }

    fn fits(self: *const Lanes, first: usize, wide: usize, at: f64, length: f64) bool {
        for (first..first + wide) |track| {
            for (self.holes.items) |*hole| {
                if (hole.track == track and hole.from <= at + nothing and at + length <= hole.to + nothing) break;
            } else return false;
        }
        return true;
    }

    /// What is left of the holes that `item` goes into.
    fn cut(self: *Lanes, grid: *const Grid, item: *const Item, length: f64) Allocator.Error!void {
        const s = self.side;
        const gap = grid.sides[s ^ 1].gap;
        for (item.first[s]..item.last[s]) |track| for (0..self.holes.items.len) |i| {
            const hole = &self.holes.items[i];
            if (hole.track != track or hole.from > item.at + nothing or item.at + length > hole.to + nothing) continue;
            const behind: Hole = .{ .track = track, .from = item.at + length + gap, .to = hole.to };
            hole.to = item.at - gap;
            if (behind.to > behind.from + nothing) try self.holes.append(grid.allocator, behind);
            break;
        };
        var i = self.holes.items.len;
        while (i != 0) {
            i -= 1;
            if (self.holes.items[i].to <= self.holes.items[i].from + nothing) _ = self.holes.swapRemove(i);
        }
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // How long all of it is
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// In columns, once each item has its place.
    pub fn wholeHeight(self: *const Lanes, grid: *Grid) void {
        self.setLength(grid);
    }

    fn setLength(self: *const Lanes, grid: *Grid) void {
        const along = &grid.sides[self.side ^ 1];
        along.tracks[0].base = self.end;
        along.tracks[0].limit = self.end;
        along.sum = self.end;
    }

    /// In rows: an item is measured in all of the container's width.
    pub fn wholeWidth(_: *const Lanes, grid: *Grid) void {
        const across = &grid.sides[0];
        across.tracks[0].at = 0;
        across.tracks[0].base = across.size orelse 0;
        across.tracks[0].limit = across.tracks[0].base;
    }

    /// 5: how wide the lanes of a container with rows are with items as wide as their contents need, at the least and at the most.
    pub fn widths(self: *Lanes, grid: *Grid) Allocator.Error!block.Intrinsic {
        var out: block.Intrinsic = .{};
        for ([_]*f64{ &out.min, &out.max }, 0..) |to, k| {
            self.restart();
            for (grid.items) |*item| {
                self.choose(grid, item);
                try self.take(grid, item, if (k == 0) item.outer.min else item.outer.max);
            }
            to.* = self.end;
        }
        out.max = @max(out.min, out.max);
        return out;
    }

    /// The tracks have their sizes, and all lanes their length: in rows the items have their places now, and each item what is free behind it.
    pub fn settle(self: *Lanes, grid: *Grid) Allocator.Error!void {
        const s = self.side;
        if (s == 1) {
            self.restart();
            const width = grid.sides[0].size orelse 0;
            for (grid.items) |*item| {
                const margins = style_mod.margins(grid.ctx.tree.get(item.box).style, width);
                self.choose(grid, item);
                try self.take(grid, item, grid.ctx.tree.itemOf(item.box).?.measured.width + (margins[3] orelse 0) + (margins[1] orelse 0));
            }
            self.setLength(grid);
            grid.alignTracks(&grid.sides[0]);
        }
        // 6.4: "The alignment container is that box plus the adjacent gap. For the last item in a track, the alignment container extends to the lowest bottom outer edge among all the last items".
        const gap = grid.sides[s ^ 1].gap;
        const next = try grid.allocator.alloc(f64, self.running.len);
        // (Of lanes that are longer than what is in them, and stand where they do by themselves, it goes on to where those end: Chrome 160.)
        const along = &grid.sides[s ^ 1];
        const content = if (along.axis == .columns) grid.style.justify_content.position else grid.style.align_content.position;
        const end = if (content == .normal or content == .stretch) @max(self.end, along.size orelse 0) else self.end;
        @memset(next, end + gap);
        const order = try grid.allocator.alloc(*Item, grid.items.len);
        for (order, grid.items) |*to, *item| to.* = item;
        sorting.stable(*Item, order, {}, struct {
            fn lessThan(_: void, a: *Item, b: *Item) bool {
                return a.at > b.at;
            }
        }.lessThan);
        for (order) |item| {
            var nearest = inf;
            for (next[item.first[s]..item.last[s]]) |*at| {
                nearest = @min(nearest, at.*);
                at.* = item.at;
            }
            item.behind = @max(0, nearest - gap - item.at - @max(0, item.long));
        }
    }

    // ------------------------------------------------------------------------------------------------------------------------------------
    // Each item in its place
    // ------------------------------------------------------------------------------------------------------------------------------------

    /// 4.4.1: the containing block of an item is its area across the lanes, and "the grid container's content box in the stacking axis".
    pub fn give(self: *const Lanes, grid: *Grid, item: *const Item, record: anytype) void {
        const grows = item.grows and item.behind > nothing;
        const room = @max(0, item.long) + item.behind;
        if (self.side == 0) {
            const height: ?f64 = if (self.has_size) grid.sides[1].size else null;
            record.offered = .{
                .width = if (grid.fills(item, 0, height != null)) grid.stretched(item, 0, height, true) else nan,
                .height = if (grows) grid.stretched(item, 1, room, true) else nan,
                .definite = height != null or grows,
            };
            grid.offer = .{ .width = grid.areaOf(item, 0), .height = height, .quirk_height = height, .baseline = grid.baselineAsked(item) };
            return;
        }
        const height = grid.areaOf(item, 1);
        var width = nan;
        if (grows) {
            // (What it may be as wide as is what is free there, and no track.)
            const track = &grid.sides[0].tracks[0];
            const before = track.*;
            track.at = 0;
            track.base = room;
            width = grid.stretched(item, 0, height, true);
            track.* = before;
        }
        record.offered = .{ .width = width, .height = if (grid.fills(item, 1, true)) grid.stretched(item, 1, height, true) else nan, .definite = true };
        grid.offer = .{ .width = grid.sides[0].size orelse 0, .height = height, .quirk_height = height, .baseline = grid.baselineAsked(item) };
    }

    /// 6.5: "The first baseline set of the grid container in this axis is generated from the highest alignment baseline among the grid items placed first in each track, and the last baseline set from
    /// the lowest alignment baseline among the grid items placed last in each track." Null where there is no item.
    pub fn baseline(self: *const Lanes, grid: *const Grid, is_first: bool) ?f64 {
        const tree = grid.ctx.tree;
        var found: ?f64 = null;
        for (0..self.running.len) |track| {
            var own: ?*const Item = null;
            for (grid.items) |*item| {
                if (track < item.first[0] or track >= item.last[0]) continue;
                if (own == null or (if (is_first) item.at < own.?.at else item.at > own.?.at)) own = item;
            }
            const box = tree.get((own orelse continue).box);
            const at = box.y + flex.alongLine(box.style, box.baseline, box.height);
            found = if (found) |before| (if (is_first) @min(before, at) else @max(before, at)) else at;
        }
        return found;
    }
};
