//! Grid layout (CSS Grid Layout 2, sections 8, 11 and 12), and how wide the contents of
//! a grid container are.
//!
//! A container asks its items what a flex container asks its own (flex.zig), and keeps
//! the answers in the same place (box_tree.Item): how wide their contents are, how high
//! each is as wide as its columns make it, and to be laid out in its area. The columns
//! are sized by the first, the rows by the second, and the third is asked once, so that
//! grids in one another, however deep, go over each box once for each question. Where an
//! item's width is of its height - a picture that has a percentage of that, a box with an
//! aspect ratio - the first two are asked once more with the rows known (12.1 step 3).
//!
//! The sides are the page's: side 0 is what lies across it, side 1 what lies down
//! (`Side`). The columns of a container are across in a horizontal writing mode and down
//! in a vertical one, and what is across is sized first in both. (The text sizes the
//! columns first. The two differ for an item whose width is of its height.) What is in
//! an item is laid out as block.zig does it, vertical writing modes as horizontal ones.
//!
//! The steps are the specification's. Where it leaves something open they are what
//! Chrome 160 and Firefox 162 do (grid_test.zig). Blink's grid_track_sizing_algorithm.cc
//! and grid_placement.cc, Gecko's nsGridContainerFrame.cpp and WebKit's
//! GridTrackSizingAlgorithm.cpp were read for the design; no code is taken. All three keep
//! the tracks in lists as here, Blink the equal ones of a repeat() as one entry.

const std = @import("std");
const sorting = @import("sorting");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const turned = @import("turned.zig");
const flex = @import("flex.zig");
const Turn = @import("turn.zig").Turn;
const replaced = @import("replaced.zig");
const style_mod = @import("style.zig");
const Lanes = @import("lanes.zig").Lanes;
const subgrid = @import("subgrid.zig");
const gaps_mod = @import("gaps.zig");

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;
const LayoutTrack = platform.LayoutTrack;
const LayoutTracks = platform.LayoutTracks;
const LayoutLine = platform.LayoutPlacement.Line;
const Place = flex.Place;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

const nan = std.math.nan(f64);
const inf = std.math.inf(f64);

/// Less than this is no space: a rounding of what was given out.
const nothing = 1e-9;

/// The lines of a grid go from `-most_lines` to `most_lines`, counted from the first line
/// of its explicit grid (5.4: "UAs may clamp the possible size of the implicit grid to be
/// within a UA-defined limit (which should accommodate lines in the range [-10000,
/// 10000])").
pub const most_lines = 10_000;

/// A container that says nothing of its tracks.
const no_grid: platform.LayoutGrid = .{};

/// How many grid containers may be around one that asks its items again once its rows are
/// known (12.1 steps 3 and 4). Each of the two rounds asks what is in the grid, at widths and
/// heights that the other one does not, so that no answer is kept that would do for both: of
/// twenty such grids in one another the innermost would be laid out some million times. The
/// text has no end for that. Nor has Chrome 160, where a page of them takes twice as long with
/// each one more: 50 billion instructions for 16. No page is known that has more than four.
const most_again = 8;

/// Whether grid container `index` asks an item whose width is of its height again how wide
/// it is, once it knows how high it makes it.
fn goesAgain(tree: *const Tree, index: Index) bool {
    var count: usize = 0;
    var at = tree.get(index).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        if (tree.get(at).isGridContainer()) count += 1;
        if (count == most_again) return false;
    }
    return true;
}

/// Whether something is among the columns or among the rows of the container.
pub const Axis = enum(u1) { columns, rows };

pub const Track = struct {
    /// The two sizing functions as they are here (12.2): a percentage of a size that is
    /// not known is as `auto`, a `fit-content()` track has a `fit` and is `max-content`.
    min: Min,
    max: Max,
    /// 12.3: its size so far, and how large it is to get.
    base: f64 = 0,
    limit: f64 = inf,
    /// The argument of `fit-content()`.
    fit: f64 = inf,
    /// How many `fr` it has.
    flex: f64 = 0,
    /// "Infinitely growable" (12.5 step 3.5).
    growable: bool = false,
    /// 12.5.1: what the items of a round add to it, and what the one that is looked at does.
    /// Null for one that none of them is in.
    planned: ?f64 = null,
    incurred: f64 = 0,
    /// `find the size of an fr` has it as it is (12.7.1 step 4).
    rigid: bool = false,
    /// An `auto-fit` track with nothing in it: no track, and no gap beside it.
    collapsed: bool = false,
    /// Where it begins, from the start of the side.
    at: f64 = 0,

    const Min = enum { fixed, automatic, min_content, max_content };
    const Max = enum { fixed, automatic, min_content, max_content, flexible };

    fn isContentSized(self: *const Track) bool {
        return self.min != .fixed or (self.max != .fixed and self.max != .flexible);
    }
};

/// The lines of a side by number and by name (8.3).
pub const Names = struct {
    /// How many tracks the explicit grid has: its lines are 0 to that.
    explicit: u32 = 0,
    /// Those with a name, by line.
    named: []const Named = &.{},

    pub const Named = struct { line: i32, name: u64 };

    /// The line `count` lines with that name from the first, or from the last where it is
    /// negative (8.3): "if not enough lines with that name exist, all implicit grid lines
    /// are assumed to have that name".
    fn nth(self: *const Names, name: u64, count: i32) i32 {
        const last: i32 = @intCast(self.explicit);
        var rest = @abs(count);
        var seen: ?i32 = null;
        for (0..self.named.len) |i| {
            const one = &self.named[if (count > 0) i else self.named.len - 1 - i];
            if (one.name != name or seen == one.line) continue;
            seen = one.line;
            rest -= 1;
            if (rest == 0) return one.line;
        }
        return if (count > 0) last + @as(i32, @intCast(rest)) else -@as(i32, @intCast(rest));
    }

    /// The first line that has `name`.
    fn first(self: *const Names, name: u64) ?i32 {
        for (self.named) |*one| if (one.name == name) return one.line;
        return null;
    }

    /// The line that a span of `count` lines, of those called `name` where that is one, goes
    /// to from line `from` (8.3 `span`).
    fn across(self: *const Names, from: i32, name: u64, count: u31, forward: bool) i32 {
        if (name == 0) return if (forward) from + count else from - count;
        const last: i32 = @intCast(self.explicit);
        var rest: i32 = count;
        var seen: ?i32 = null;
        for (0..self.named.len) |i| {
            const one = &self.named[if (forward) i else self.named.len - 1 - i];
            if (one.name != name or seen == one.line or (if (forward) one.line <= from else one.line >= from)) continue;
            seen = one.line;
            rest -= 1;
            if (rest == 0) return one.line;
        }
        return if (forward) @max(from, last) + rest else @min(from, 0) - rest;
    }

    /// The line that `line` names or counts, from the first one of the explicit grid.
    fn lineOf(self: *const Names, line: *const LayoutLine) i32 {
        // "First attempt to match the grid area's edge to a named grid area."
        if (line.name != 0 and line.count == 0) if (self.first(line.edge)) |edge| return edge;
        const count = std.math.clamp(if (line.count == 0) 1 else line.count, -2 * most_lines, 2 * most_lines);
        if (line.name != 0) return self.nth(line.name, count);
        return if (count > 0) count - 1 else @as(i32, @intCast(self.explicit)) + 1 + count;
    }

    /// 8.3, 8.3.1: what the two lines of an item come to.
    pub fn resolve(self: *const Names, start: *const LayoutLine, end: *const LayoutLine) Lines {
        const count = struct {
            fn of(line: *const LayoutLine) u31 {
                return @intCast(std.math.clamp(line.count, 1, 2 * most_lines));
            }
        }.of;
        const a: ?i32 = if (start.kind == .line) self.lineOf(start) else null;
        const b: ?i32 = if (end.kind == .line) self.lineOf(end) else null;
        var lines: [2]i32 = undefined;
        if (a) |from| {
            lines = .{ from, b orelse if (end.kind == .span) self.across(from, end.name, count(end), true) else from + 1 };
            // "If the start line is further end-ward than the end line, swap the two lines. If
            // the start line is equal to the end line, remove the end line."
            if (lines[0] > lines[1]) std.mem.swap(i32, &lines[0], &lines[1]);
            if (lines[0] == lines[1]) lines[1] += 1;
        } else if (b) |to| {
            lines = .{ if (start.kind == .span) self.across(to, start.name, count(start), false) else to - 1, to };
        } else {
            // "If the placement contains two spans, remove the one contributed by the end ...
            // If the placement contains only a span for a named line, replace it with a span
            // of 1."
            const span = if (start.kind == .span) start else end;
            if (span.kind != .span or span.name != 0) return .{};
            return .{ .span = @min(count(span), most_lines) };
        }
        lines[0] = std.math.clamp(lines[0], -most_lines, most_lines - 1);
        lines[1] = std.math.clamp(lines[1], lines[0] + 1, most_lines);
        return .{ .from = lines[0], .span = @intCast(lines[1] - lines[0]), .definite = true };
    }
};

/// The tracks that lie across the page, or down it.
pub const Side = struct {
    axis: Axis,
    /// The first line is at the far side: the right one, or the bottom.
    far: bool,
    template: *const LayoutTracks,
    names: Names = .{},
    /// How many tracks of the explicit grid the template sizes, and how often those repeat
    /// that fill it.
    sized: u32 = 0,
    times: u32 = 1,
    /// How many implicit ones are before it.
    before: u32 = 0,
    tracks: []Track = &.{},
    gap: f64 = 0,
    /// How large the content box is on this side, where that is known.
    size: ?f64 = null,
    /// What its tracks and the gaps between them come to.
    sum: f64 = 0,
    /// Some track, or the gap, is a part of the size.
    of_size: bool = false,
    /// Its tracks are those of the grid around (subgrid.zig), and it has no others; `fixed`: they have their sizes and places.
    given: bool = false,
    fixed: bool = false,

    fn add(self: *Side) void {
        self.sum = self.gaps(self.tracks);
        for (self.tracks) |*track| self.sum += track.base;
    }

    /// What the container says of track `i`; null for one that is `auto`.
    fn specOf(side: *const Side, i: usize) ?*const LayoutTrack {
        const template = side.template;
        const tracks = template.explicit();
        const implicit = template.implicit();
        if (i < side.before) {
            // "The last implicit grid track before the explicit grid receives the last specified
            // size, and so on backwards."
            if (implicit.len == 0) return null;
            return &implicit[implicit.len - 1 - (side.before - 1 - i) % implicit.len];
        }
        const own = i - side.before;
        if (own >= side.sized) return if (implicit.len == 0) null else &implicit[(own - side.sized) % implicit.len];
        const first = template.repeat_first;
        if (template.repeat_count == 0 or own < first) return &tracks[own];
        const repeated = side.times * template.repeat_count;
        if (own < first + repeated) return &tracks[first + (own - first) % template.repeat_count];
        return &tracks[own - repeated + template.repeat_count];
    }

    /// How many gaps are between `tracks`, one less than those that are not collapsed.
    fn gaps(self: *const Side, tracks: []const Track) f64 {
        var count: usize = 0;
        for (tracks) |*track| count += @intFromBool(!track.collapsed);
        return self.gap * @as(f64, @floatFromInt(count -| 1));
    }
};

/// Whether a container of `style` is scrolled from its right, and from its bottom edge:
/// its columns or its rows begin there (CSS Overflow 3 2.3).
pub fn scrollsFrom(style: *const LayoutStyle) struct { right: bool, bottom: bool } {
    return .{ .right = style.direction == .rtl, .bottom = false };
}

/// Where the lines of a grid container are, kept by the tree with its box: for who asks how
/// large its tracks are (`tracksOf`), for the positioned boxes that it is the containing
/// block of (10.1), and for how far it is scrolled, which is to the end of its tracks
/// whatever is in them (5.3).
pub const Kept = struct {
    sides: [2]Edges,
    /// Where its items are, of one that has rules between them (gaps.zig); of lanes, which side has the tracks, and the gap along them.
    cells: []const gaps_mod.Cell = &.{},
    lanes: ?usize = null,
    gap: f64 = 0,
    /// How long the content box is along them, and whether the last track is the first (`track-reverse`).
    length: f64 = 0,
    reversed: bool = false,

    pub const Edges = struct {
        axis: Axis,
        /// The first line is the one farthest to the right, or down.
        far: bool,
        /// (The lines with a name only of one that is the containing block of something.)
        names: Names,
        /// The number of the first line.
        first: i32,
        /// How often the tracks repeat that fill it (`Side.times`).
        times: u32,
        /// Where each track begins and ends, from the left or the top of the content box.
        tracks: []const [2]f64,
        /// Where the only line is of a grid without a track there.
        only: f64 = 0,
        /// Which of them are none (7.2.3.2), of one that has rules.
        collapsed: []const bool = &.{},

        /// Where the area is, from the left or the top, that begins at line `from` and ends at
        /// line `to`, null for those that are the edges of `room`.
        fn between(self: *const Edges, from: ?i32, to: ?i32, room: [2]f64) [2]f64 {
            var edges = if (self.far) [2]f64{ room[1], room[0] } else room;
            // (Between the track that ends at a line and the one that begins there is the gap.)
            if (self.place(from)) |at| edges[0] = if (self.tracks.len == 0) self.only else if (at < self.tracks.len) self.tracks[at][0] else self.tracks[at - 1][1];
            if (self.place(to)) |at| edges[1] = if (self.tracks.len == 0) self.only else if (at > 0) self.tracks[at - 1][1] else self.tracks[at][0];
            if (self.far) std.mem.swap(f64, &edges[0], &edges[1]);
            return .{ edges[0], @max(edges[0], edges[1]) };
        }

        /// How many tracks are before that line, null for one that the grid does not have.
        fn place(self: *const Edges, line: ?i32) ?usize {
            const at = (line orelse return null) - self.first;
            return if (at < 0 or at > self.tracks.len) null else @intCast(at);
        }

        /// The left and the right end, or the top and the bottom one, of all of them; null
        /// where there is none.
        pub fn ends(self: *const Edges) ?[2]f64 {
            if (self.tracks.len == 0) return null;
            const from = self.tracks[0][0];
            const to = self.tracks[self.tracks.len - 1][1];
            return if (self.far) .{ to, from } else .{ from, to };
        }
    };

    pub fn deinit(self: *const Kept, allocator: Allocator) void {
        for (&self.sides) |*side| {
            allocator.free(side.names.named);
            allocator.free(side.tracks);
            allocator.free(side.collapsed);
        }
        allocator.free(self.cells);
    }
};

/// Protocol 6.9 gridTracks: the tracks of box `index` on that axis, if it is a grid
/// container that was laid out.
pub fn tracksOf(tree: *const Tree, index: Index, axis: platform.GridAxis, allocator: Allocator) Allocator.Error!?platform.GridTracks {
    // (Of one whose lines go down they are those of the box in it that has them.)
    const kept = tree.grid_lines.getPtr(tree.insideOf(index)) orelse return null;
    const side = &kept.sides[@intFromBool((kept.sides[0].axis == .columns) != (axis == .columns))];
    const sizes = try allocator.alloc(f64, side.tracks.len);
    for (sizes, side.tracks) |*size, edges| size.* = @abs(edges[1] - edges[0]);
    return .{ .sizes = sizes, .before = @intCast(-side.first), .repeats = side.times };
}

/// `room`, the padding box of grid container `container`, as the containing block of
/// positioned box `index`: the area that its placement names. "auto" is the padding edge
/// there, and so is a line that the grid does not have (10.1). `padding`: how far inside of `room`
/// the tracks begin, by its sides.
pub fn narrow(tree: *const Tree, container: Index, index: Index, padding: *const [4]f64, room: *block.Room) void {
    const placement = tree.get(index).style.placement orelse return;
    const kept = tree.grid_lines.getPtr(container) orelse return;
    for (&kept.sides, 0..) |*side, s| {
        const start, const end = if (side.axis == .columns) .{ &placement.column_start, &placement.column_end } else .{ &placement.row_start, &placement.row_end };
        const lines = side.names.resolve(start, end);
        if (!lines.definite) continue;
        const at, const length = if (s == 0) .{ &room.x, &room.width } else .{ &room.y, &room.height };
        const pad = padding[if (s == 0) left else top];
        // An `auto` line is none that a span of 1 would give the item.
        const area = side.between(
            if (start.kind == .automatic and end.kind != .span) null else lines.from,
            if (end.kind == .automatic and start.kind != .span) null else lines.to(),
            .{ -pad, length.* - pad },
        );
        at.* += pad + area[0];
        length.* = area[1] - area[0];
    }
}

/// Where an item is on one axis: from a line, over so many tracks.
pub const Lines = struct {
    from: i32 = 0,
    span: u31 = 1,
    /// Its lines say where it is; if not, the placement does.
    definite: bool = false,

    pub fn to(self: Lines) i32 {
        return self.from + self.span;
    }
};

/// What an item takes of the tracks on a side, with its margins (12.5): its minimum
/// contribution, its min-content and its max-content one.
pub const Takes = struct {
    least: f64 = 0,
    min: f64 = 0,
    max: f64 = 0,

    fn eql(self: Takes, other: Takes) bool {
        return self.least == other.least and self.min == other.min and self.max == other.max;
    }
};

/// Whether an item with no size of its own on a side is as large as its area there:
/// `normal` leaves that to what the item is (6.2, `Grid.fills`).
const Fill = enum { never, normal, always };

pub const Item = struct {
    box: Index,
    order: i32,
    /// Its tracks on each side: the first, and the one after its last.
    first: [2]u32 = .{ 0, 0 },
    last: [2]u32 = .{ 0, 0 },
    /// Where it stands in its area, on each side; at the start where it has no room and is
    /// `safe`.
    place: [2]Place = .{ .start, .start },
    safe: [2]bool = .{ false, false },
    /// How high its area was, where that was known, when it was asked how wide it is.
    asked_in: ?f64 = null,
    fill: [2]Fill = .{ .never, .never },
    /// Which of its margins are automatic.
    auto: [4]bool = @splat(false),
    takes: [2]Takes = .{ .{}, .{} },
    /// How wide its contents are, as the grid was told. (Its record says what it was asked last, which may have been by itself, and for another height.)
    contents: block.Intrinsic = .{},
    /// How wide it is, is of how high it is, and what it took of the columns before that was
    /// known.
    by_height: bool = false,
    before: Takes = .{},
    /// How far the baseline that it is aligned by, with others of its row, is from the start of
    /// its area, or from the end where it is their last one.
    line: f64 = 0,
    /// ... and how far its own is.
    from: f64 = 0,
    /// What it takes of the columns by itself, without what the baseline moves it by (`shimColumns`).
    own: Takes = .{},
    /// Of an item in lanes (lanes.zig): whether it goes where there is room, over how many tracks, and how wide it said that it is, with its margins.
    is_free: bool = false,
    wide: u32 = 1,
    outer: block.Intrinsic = .{},
    /// Where it begins along its lanes, how long it is there, and what is free behind it.
    at: f64 = 0,
    long: f64 = 0,
    behind: f64 = 0,
    /// It is to be as long as there is room.
    grows: bool = false,

    pub fn span(self: *const Item, side: usize) u32 {
        return self.last[side] - self.first[side];
    }
};

/// Lay out the items of grid container `index`, whose own width, and height where that is
/// definite, are in `level`: how high its rows are, how far down its items go, and its
/// baseline. (What is on the stack: flex.zig `layout`.)
pub noinline fn layout(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!void {
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const grid = try Grid.begin(ctx, index, scratch, .{ level.child_available.width, level.child_available.height }, .{ available.width, available.height }, level.child_available.baseline, .none);
    grid.level = level;
    grid.available = available;
    if (grid.sides[0].far or grid.sides[1].far) try ctx.tree.keepNear(ctx.allocator, grid.sides[0].far, grid.sides[1].far);
    while (true) switch (try grid.next()) {
        .widths => {
            // (One with a width of its own is not asked for that of its contents: a subgrid says there what is in it takes.)
            if (subgrid.isOn(ctx.tree, grid.current.box, 0)) _ = try block.intrinsicContent(ctx, grid.current.box);
            grid.answer = try block.intrinsicOuter(ctx, grid.current.box);
        },
        .layout => _ = try block.layoutBlockLevel(ctx, grid.current.box, grid.offer, .shrink),
        .nothing => return,
    };
}

/// How wide the contents of grid container `index` are, at the least and at the most
/// (5.2: "the sum of the grid container's track sizes (including gutters) in the
/// appropriate axis, when the grid is sized under a max-content constraint").
pub noinline fn intrinsic(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const box = ctx.tree.get(index);
    // Items that go down its columns make as many of those as its rows make necessary, which
    // may be as many as its height has room for.
    const height = if (repeats(box, 1)) block.definiteHeight(ctx, index) else null;
    const around: [2]?f64 = if (ctx.known.box == index) ctx.known.around else .{ null, if (isByRoom(box, 1) or isByRatio(box)) block.definiteHeight(ctx, box.parent) else null };
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const grid = try Grid.begin(ctx, index, scratch, .{ null, height }, around, .first, .least);
    while (true) switch (try grid.next()) {
        .widths => {
            if (subgrid.isOn(ctx.tree, grid.current.box, 0)) _ = try block.intrinsicContent(ctx, grid.current.box);
            grid.answer = try block.intrinsicOuter(ctx, grid.current.box);
        },
        .layout => _ = try block.layoutBlockLevel(ctx, grid.current.box, grid.offer, .shrink),
        .nothing => {
            // (What a subgrid was handed for the question is of no size that the gaps are a part of: it is laid out again, and its container with it, also where that is
            // asked nothing new.)
            if (grid.has_handed) try flex.layOutAfter(ctx, index);
            return grid.widths;
        },
    };
}

/// How large grid container `index` is on side `s` with nothing in it, at the least and at the most: as the tracks of its explicit grid are, with the gaps between them. A box that size
/// containment sizes "as if it was empty" has these all the same (CSS Contain 2 3.2; GitHub #1488). What is a part of a size is of none here, as in one that goes by its contents. Null for a box
/// that is no grid container.
pub noinline fn sizeOfNone(tree: *const Tree, index: Index, s: usize) ?block.Intrinsic {
    // (Of one whose lines go down the box in it has the grid.)
    const inside = tree.get(tree.insideOf(index));
    if (!inside.isGridContainer()) return null;
    const style = inside.style;
    const definition = style.grid orelse return .{ .min = 0, .max = 0 };
    const is_across = s == 0;
    // (Lanes have tracks on one axis.)
    if (definition.lanes != .none and (definition.lanes == .columns) != is_across) return .{ .min = 0, .max = 0 };
    const template = if (is_across) &definition.columns else &definition.rows;
    if (template.subgrid) return .{ .min = 0, .max = 0 };
    var side: Side = .{ .axis = if (is_across) .columns else .rows, .far = false, .template = template, .gap = style_mod.gapOf(style, if (is_across) style.column_gap else style.row_gap, null) };
    if (template.repeat_count != 0) if (Grid.knownTracks(style, &side)) |known| {
        const box = tree.get(index);
        side.times = Grid.timesOf(box, &side, if (block.crossesLines(box.style)) s ^ 1 else s, !is_across, .{ null, null }, known[0], known[1]);
    };
    side.sized = @min(template.track_count + (side.times - 1) * template.repeat_count, most_lines);
    // `auto-fit`: nothing is in them.
    const collapsed: [2]usize = if (template.fits) .{ template.repeat_first, template.repeat_first + side.times * template.repeat_count } else .{ 0, 0 };
    var count: usize = 0;
    var out: block.Intrinsic = .{ .min = 0, .max = 0 };
    // 12.7.1: an `fr` is as large as the track needs that needs the most.
    var fr: f64 = 0;
    for (0..2) |round| for (0..@max(side.sized, if (is_across) definition.area_columns else definition.area_rows)) |i| {
        if (i >= collapsed[0] and i < collapsed[1]) continue;
        const track = Grid.trackIn(style, &side, side.specOf(i) orelse &Grid.automatic_track);
        if (round == 0) {
            if (track.max == .flexible) fr = @max(fr, track.base / @max(1, track.flex));
            continue;
        }
        count += 1;
        out.min += track.base;
        out.max += switch (track.max) {
            .flexible => @max(track.base, fr * track.flex),
            .fixed => track.limit,
            else => track.base,
        };
    };
    const gaps = side.gap * @as(f64, @floatFromInt(count -| 1));
    return .{ .min = out.min + gaps, .max = out.max + gaps };
}

/// Whether `box` is a grid container that has as many tracks on side `s` as there is room for
/// (`repeat(auto-fill)` and `repeat(auto-fit)`, 7.2.3.2).
fn repeats(box: *const Box, s: usize) bool {
    const definition = (if (box.isGridContainer()) box.style.grid else null) orelse return false;
    const tracks = if (s == 0) &definition.columns else &definition.rows;
    return tracks.repeat_count != 0 and !tracks.subgrid;
}

/// ... and how many those are is of how large the box is on that side that it is in: a limit
/// of its own is in percent. (Of a width that size containment holds nothing in it is a part.)
pub fn isByRoom(box: *const Box, s: usize) bool {
    const style = box.style;
    return !style_mod.holdsWidth(style) and (if (s == 0) style.min_width.has_percent or style.max_width.has_percent else style.min_height.has_percent or style.max_height.has_percent) and repeats(box, s);
}

/// Whether how many columns grid container `box` has is of a part of the height that it is in, by its ratio (`Grid.timesIn`).
fn isByRatio(box: *const Box) bool {
    const style = box.style;
    return style.aspect_ratio > 0 and (style.min_height.has_percent or style.max_height.has_percent) and repeats(box, 0);
}

/// Whether `index` is an item that is as high as its area where nothing else says how high
/// it is: one with an aspect ratio too, whose width is of that then (Chrome 160 and Firefox
/// 162, for how wide the columns are), but no picture.
pub fn isStretched(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    const style = box.style;
    if (box.parent == box_tree.none or (style.height.kind != .auto and style.height.kind != .stretch) or box.out_of_flow.isApart()) return false;
    const container = tree.get(box.parent);
    if (!container.isGridContainer()) return false;
    if (style.height.kind == .stretch) return true;
    if (style.margin[top].kind == .auto or style.margin[bottom].kind == .auto) return false;
    return switch (alignOf(container.style, style, .rows).position) {
        .normal, .auto => !hasNaturalSize(box),
        .stretch => true,
        else => false,
    };
}

/// Whether `normal` leaves `box` the size that it has by itself: a picture, in either axis.
fn hasNaturalSize(box: *const Box) bool {
    return box.replaced != .no and !box.replaced.isControl();
}

/// 9: whether the rows of `box`, an item of a grid, are those of that grid.
fn isSubgrid(box: *const Box) bool {
    return subgrid.says(box, 1);
}

/// 11.3, 11.4: `justify-self` or `align-self` of an item of `style`, and the container's
/// `justify-items` or `align-items` where that is `auto`.
fn alignOf(container: *const LayoutStyle, style: *const LayoutStyle, axis: Axis) platform.LayoutAlign {
    const own = if (axis == .columns) style.justify_self else style.align_self;
    if (own.position != .auto) return own;
    return if (axis == .columns) container.justify_items else container.align_items;
}

const Question = enum { nothing, widths, layout };

/// What the tracks of a side are sized for (12.3, 12.2 "available grid space").
const Constraint = enum { none, least, most };

/// What a side has for who is not to be told of its own.
const no_tracks: LayoutTracks = .{};

pub const Grid = struct {
    ctx: *block.Context,
    index: Index,
    allocator: Allocator,
    style: *const LayoutStyle,
    definition: *const platform.LayoutGrid,
    sides: [2]Side,
    /// The size of what it is in, which its own least and largest size in percent are of,
    /// where that is known.
    around: [2]?f64,
    /// In order-modified document order.
    items: []Item = &.{},
    /// Which baseline the container is asked for.
    asked: box_tree.AskedBaseline,
    known_before: block.Known,
    /// Its own layout, and what that is offered; none where its widths are asked.
    level: *block.Midway = undefined,
    available: *const block.Available = undefined,
    /// What its columns are sized for, and the two widths of its contents.
    constraint: Constraint = .none,
    widths: block.Intrinsic = .{},
    /// How high its rows make its content box, or its own least or largest height.
    used: f64 = 0,
    /// Below the lowest margin edge of an item, from the content box's top.
    end: f64 = 0,
    /// Which step comes next, and of which item (`next`): 12.1, and the items in their areas.
    step: enum { across, down, across_again, down_again, along, place, done } = .across,
    at_item: usize = 0,
    /// Some item is `by_height`, and takes something else of the columns with that known.
    depends: bool = false,
    /// Some item stands by its first line.
    by_line: bool = false,
    moved: bool = false,
    /// The item that is asked something now, and for what; the answer where that is two
    /// widths, else what it is laid out in.
    current: *Item = undefined,
    asked_for: enum { nothing, widths, height, place } = .nothing,
    /// A subgrid in it has other tracks than it was laid out with last (`handSide`).
    has_handed: bool = false,
    answer: block.Intrinsic = .{},
    offer: block.Available,
    /// `grid-lanes`: null for a grid with rows and columns.
    lanes: ?Lanes = null,
    /// Some item is a subgrid.
    has_subgrids: bool = false,
    /// What those of each row share of their first baselines, and of their last ones (`shareBaselines`), as they were measured.
    shared: [2][]f64 = .{ &.{}, &.{} },
    /// `Context.measuring` as it was before the item is measured, and how wide it is made.
    measuring: bool = false,
    measured_width: f64 = nan,

    noinline fn begin(ctx: *block.Context, index: Index, scratch: block.Scratch.Level, sizes: [2]?f64, around: [2]?f64, asked: box_tree.AskedBaseline, constraint: Constraint) Allocator.Error!*Grid {
        const tree = ctx.tree;
        const allocator = scratch.allocator();
        const style = tree.get(index).style;
        const definition = style.grid orelse &no_grid;
        const self = try allocator.create(Grid);
        self.* = .{
            .ctx = ctx,
            .index = index,
            .allocator = allocator,
            .style = style,
            .definition = definition,
            .sides = undefined,
            .around = around,
            .asked = asked,
            .known_before = ctx.known,
            .offer = .{ .width = 0, .height = null },
            .constraint = constraint,
        };
        for (&self.sides, sizes, 0..) |*side, size, i| {
            const axis: Axis = if (i == 0) .columns else .rows;
            const gap = if (axis == .columns) style.column_gap else style.row_gap;
            side.* = .{
                .axis = axis,
                .far = axis == .columns and style.direction == .rtl,
                .template = if (axis == .columns) &definition.columns else &definition.rows,
                .size = size,
                .gap = style_mod.gapOf(style, gap, size),
                .of_size = gap.has_percent,
            };
            if (side.template.subgrid) {
                side.given = subgrid.isItself(tree, index, i) and self.handed(i) != null;
                side.template = &no_tracks;
                side.gap = self.gapOf(side, i);
            }
        }
        if (definition.lanes != .none) {
            const own: usize = @intFromBool((self.sides[0].axis == .columns) != (definition.lanes == .columns));
            self.lanes = .{ .side = own, .reversed = definition.track_reverse, .packs = definition.packs, .has_size = sizes[own ^ 1] != null };
            // (What the other axis is given for tracks is for nobody: 3.1.)
            const along = &self.sides[own ^ 1];
            along.template = &no_tracks;
            along.far = along.far != definition.fill_reverse;
        }
        var count: usize = 0;
        var it = tree.children(index);
        while (it.next()) |child| count += @intFromBool(!tree.get(child).out_of_flow.isApart());
        self.items = try allocator.alloc(Item, count);
        var in_order = true;
        var at: usize = 0;
        it = tree.children(index);
        while (it.next()) |child| {
            // (Nor does a grid cut any of its items off: flex.zig.)
            tree.showAll(child);
            if (tree.get(child).out_of_flow.isApart()) continue;
            _ = try tree.keepItem(ctx.allocator, child);
            self.items[at] = self.describe(child);
            for (0..2) |s| if (subgrid.isOn(tree, child, s)) {
                self.has_subgrids = true;
            };
            if (!self.has_subgrids) tree.dropSubgrid(ctx.allocator, subgrid.Inside.of(tree, child).box);
            if (self.items[at].order != self.items[0].order) in_order = false;
            if (self.items[at].place[1] == .first_baseline) self.by_line = true;
            at += 1;
        }
        if (!in_order) sorting.stable(Item, self.items, {}, struct {
            fn lessThan(_: void, a: Item, b: Item) bool {
                return a.order < b.order;
            }
        }.lessThan);
        if (self.lanes) |*lanes| {
            try self.makeExplicit(&self.sides[lanes.side], lanes.side);
            try lanes.begin(self);
            try self.makeTracks(&self.sides[lanes.side], lanes.side);
            if (self.has_subgrids) try self.handDown();
            return self;
        }
        for (&self.sides, 0..) |*side, i| try self.makeExplicit(side, i);
        try self.placeItems();
        for (&self.sides, 0..) |*side, i| try self.makeTracks(side, i);
        if (self.has_subgrids) try self.handDown();
        return self;
    }

    // ------------------------------------------------------------------
    // 9: subgrids
    // ------------------------------------------------------------------

    /// What the grid around has told of side `s`, if its tracks are this one's there.
    fn handed(self: *const Grid, s: usize) ?*subgrid.Handed {
        const kept = self.ctx.tree.subgrids.getPtr(self.index) orelse return null;
        return if (kept.sides[s].is) &kept.sides[s] else null;
    }

    fn gapOf(self: *const Grid, side: *const Side, s: usize) f64 {
        const own = if (side.axis == .columns) self.style.column_gap else self.style.row_gap;
        if (self.definition.columns.subgrid or self.definition.rows.subgrid) if (own.kind == .auto) if (self.handed(s)) |it| return it.gap;
        return style_mod.gapOf(self.style, own, side.size);
    }

    /// Whether the tracks of side `s` have their sizes already. (Asked how wide its contents are the subgrid says what they take of the columns; how high the rows are it may know then.)
    fn hasSizes(self: *const Grid, s: usize) bool {
        if (self.constraint != .none and s == 0) return false;
        return if (self.handed(s)) |it| it.known and it.places.len == it.tracks.len else false;
    }

    /// The tracks of side `s`, which are the grid's around: as they are at the beginning, or where they are.
    fn takeOver(self: *Grid, side: *Side, s: usize) void {
        const it = self.handed(s).?;
        side.fixed = self.hasSizes(s);
        side.of_size = false;
        side.gap = self.gapOf(side, s);
        for (side.tracks, 0..) |*track, i| {
            if (i >= it.tracks.len) {
                track.* = .{ .min = .fixed, .max = .fixed, .limit = 0 };
                continue;
            }
            track.* = it.tracks[i];
            if (!side.fixed) continue;
            const size = it.places[i][1];
            track.* = .{ .min = .fixed, .max = .fixed, .base = size, .limit = size, .at = it.places[i][0] };
        }
    }

    /// Each subgrid hears what the tracks are that it is in.
    noinline fn handDown(self: *Grid) Allocator.Error!void {
        const tree = self.ctx.tree;
        for (self.items) |*item| {
            const own: subgrid.Inside = .of(tree, item.box);
            const on = [2]bool{ subgrid.isOn(tree, item.box, 0), subgrid.isOn(tree, item.box, 1) };
            if (!on[0] and !on[1]) {
                tree.dropSubgrid(self.ctx.allocator, own.box);
                continue;
            }
            const kept = try tree.subgridOf(self.ctx.allocator, own.box);
            for (on, 0..) |is, s| {
                const it = &kept.sides[own.side(s)];
                if (is) try self.handSide(item, it, s) else if (it.is) it.forget(self.ctx.allocator);
            }
        }
    }

    /// Whether the first line of the subgrid that item `index` is is this one's last on side `s`.
    fn isTurned(self: *const Grid, index: Index, s: usize) bool {
        const own: subgrid.Inside = .of(self.ctx.tree, index);
        const is_far = own.side(s) == 0 and self.ctx.tree.get(own.box).style.direction == .rtl;
        return (is_far != own.reverses(s)) != (s == 0 and self.sides[0].far);
    }

    /// Track `i` of side `s` as it is before anything is known of what is in it.
    fn firstTrack(self: *const Grid, side: *const Side, s: usize, i: usize) Track {
        const now = side.tracks[i];
        if (now.collapsed) return now;
        if (side.given) return if (side.fixed or i >= self.handed(s).?.tracks.len) now else self.handed(s).?.tracks[i];
        return self.trackOf(side, self.specOf(side, i) orelse &automatic_track);
    }

    fn handSide(self: *Grid, item: *const Item, it: *subgrid.Handed, s: usize) Allocator.Error!void {
        const general = self.ctx.allocator;
        const side = &self.sides[s];
        const box = self.ctx.tree.get(item.box);
        const is_turned = self.isTurned(item.box, s);
        // (One that may be anywhere in lanes has the tracks of the first place, and none of the names.)
        const count = if (item.is_free) @min(item.wide, side.tracks.len) else item.span(s);
        const tracks = try self.allocator.alloc(Track, count);
        for (tracks, item.first[s]..) |*track, i| track.* = self.firstTrack(side, s, i);
        // (Where they are of one size, whatever is in them, the subgrid knows what is left of that beside its edges, before it knows where they are.)
        if (count != 0) for ([2]usize{ 0, count - 1 }, self.edgesOf(box, s, self.sides[0].size orelse 0, side.far)) |at, edge| if (tracks[at].min == .fixed and tracks[at].max == .fixed) {
            tracks[at].base = @max(0, tracks[at].base - edge);
            tracks[at].limit = @max(0, tracks[at].limit - edge);
        };
        if (is_turned) std.mem.reverse(Track, tracks);
        var names: std.ArrayList(Names.Named) = .empty;
        if (!item.is_free) {
            const first = @as(i32, @intCast(item.first[s])) - @as(i32, @intCast(side.before));
            const last = first + @as(i32, @intCast(count));
            for (side.names.named) |*name| if (name.line >= first and name.line <= last) try names.append(self.allocator, .{ .line = if (is_turned) last - name.line else name.line - first, .name = name.name });
            // "If a named grid area only partially overlaps the subgrid, its implicitly-assigned line names will be assigned to the first and/or last line of the subgrid".
            for (self.definition.areasOf()) |*area| {
                const from = @max(first, @as(i32, @intCast(if (side.axis == .columns) area.first_column else area.first_row)));
                const to = @min(last, @as(i32, @intCast(if (side.axis == .columns) area.last_column else area.last_row)));
                if (from >= to) continue;
                try names.append(self.allocator, .{ .line = if (is_turned) last - from else from - first, .name = area.start_name });
                try names.append(self.allocator, .{ .line = if (is_turned) last - to else to - first, .name = area.end_name });
            }
        }
        var number: std.hash.Wyhash = .init(s);
        std.hash.autoHash(&number, @as(u64, @bitCast(side.gap)));
        for (tracks) |*track| {
            std.hash.autoHash(&number, .{ track.min, track.max, track.collapsed });
            for ([_]f64{ track.base, track.limit, track.fit, track.flex }) |n| std.hash.autoHash(&number, @as(u64, @bitCast(n)));
        }
        for (names.items) |*name| std.hash.autoHash(&number, .{ name.line, name.name });
        const before = number.final();
        if (it.is and it.before == before) return;
        it.forget(general);
        it.is = true;
        it.before = before;
        it.gap = side.gap;
        it.tracks = try general.dupe(Track, tracks);
        it.names = try general.dupe(Names.Named, names.items);
        self.has_handed = true;
        self.ctx.tree.mark(item.box);
        const own = subgrid.Inside.of(self.ctx.tree, item.box).box;
        if (own != item.box) self.ctx.tree.mark(own);
    }

    /// How wide the edges of `box` are on side `s`, at the start of this grid's tracks and at their end: "the subgrid's margin, border and padding".
    fn edgesOf(self: *const Grid, box: *const Box, s: usize, width: f64, far: bool) [2]f64 {
        _ = self;
        const near: usize = if (s == 0) left else top;
        const pad = style_mod.paddings(box.style, width);
        const margins = style_mod.margins(box.style, width);
        const border = box.border();
        var out: [2]f64 = undefined;
        for (&out, [2]usize{ near, near ^ 2 }) |*to, edge| to.* = pad[edge] + border[edge] + (margins[edge] orelse 0);
        if (far) std.mem.swap(f64, &out[0], &out[1]);
        return out;
    }

    /// Where the tracks of side `s` are that `item`, a subgrid, is in is known no longer.
    fn forgetPlaces(self: *Grid, item: *const Item, s: usize) void {
        const tree = self.ctx.tree;
        if (subgrid.Inside.of(tree, item.box).handed(tree, s)) |it| it.known = false;
    }

    /// The tracks of side `s` have their sizes: `item`, a subgrid, hears where those are that it is in.
    fn handPlaces(self: *Grid, item: *const Item, s: usize) Allocator.Error!void {
        const tree = self.ctx.tree;
        const inside: subgrid.Inside = .of(tree, item.box);
        const it = inside.handed(tree, s) orelse return;
        const count = item.span(s);
        if (!it.is or it.tracks.len != count) return;
        const box = tree.get(item.box);
        const side = &self.sides[s];
        const own = side.tracks[item.first[s]..item.last[s]];
        const all = self.areaOf(item, s);
        const edges = self.edgesOf(box, s, self.areaOf(item, 0), side.far);
        const content = @max(0, all - edges[0] - edges[1]);
        const gap = gap: {
            const style = tree.get(inside.box).style;
            const given = if (inside.side(s) == 0) style.column_gap else style.row_gap;
            break :gap if (given.kind == .auto) it.gap else style_mod.gapOf(style, given, content);
        };
        // "The gutters of the subgrid are centered on those of its parent": the tracks beside them are so much smaller, or larger.
        const half = (gap - it.gap) / 2;
        // (Nothing of a row stands by a baseline across it.)
        const has_lines = s == 1 and !inside.turn.crosses;
        const lines: [][2]f64 = if (has_lines) try self.ctx.allocator.alloc([2]f64, count) else &.{};
        errdefer self.ctx.allocator.free(lines);
        const places = try self.ctx.allocator.alloc([2]f64, count);
        errdefer comptime unreachable;
        const is_turned = self.isTurned(item.box, s);
        for (own, 0..) |*track, i| {
            const from = if (i == 0) 0 else track.at - own[0].at + half - edges[0];
            // (By its own size, to the last digit, as `areaOf`: each of three cards has it at another place. Where the gaps are larger than the tracks it is less than
            // nothing, so that an item over all of them ends with the last of the grid around: Chrome 160 and Safari 27.3. Firefox 162 has each at nothing, and the
            // item over the edge by what is missing.)
            const size = if (count == 1) content else track.base - (if (i == 0) edges[0] else half) - (if (i + 1 == count) edges[1] else half);
            places[if (is_turned) count - 1 - i else i] = .{ if (is_turned) content - from - size else from, size };
        }
        self.ctx.allocator.free(it.places);
        it.places = places;
        if (has_lines) {
            for (lines, 0..) |*line, i| line.* = .{
                if (self.shared[0].len == 0) -inf else self.shared[0][item.first[1] + i] - if (i == 0) edges[0] else half,
                if (self.shared[1].len == 0) -inf else self.shared[1][item.first[1] + i] - if (i + 1 == count) edges[1] else half,
            };
            self.ctx.allocator.free(it.lines);
            it.lines = lines;
        }
        it.placed = std.hash.Wyhash.hash(s + 1, std.mem.sliceAsBytes(places)) ^ std.hash.Wyhash.hash(3, std.mem.sliceAsBytes(it.lines));
        it.known = true;
    }

    /// This one is a subgrid, and its items said what they take of the tracks of side `s`: what the grid around hears.
    noinline fn tell(self: *Grid, s: usize) Allocator.Error!void {
        const it = self.handed(s).?;
        const side = &self.sides[s];
        const count: u32 = @intCast(side.tracks.len);
        // (The frame of a turned one is that of the box around it, in the space of the grid.)
        const tree = self.ctx.tree;
        const holder = subgrid.itemOf(tree, self.index);
        const inside: subgrid.Inside = .of(tree, holder);
        // Its sides in percent are of nothing while the columns are asked for (CSS Sizing 3 5.2.1): what the box was in before says nothing of it. (Of its rows it is asked as it is laid out.)
        const around = if (holder == self.index) self.around[0] else if (inside.side(s) == 0) null else if (self.ctx.sides.box == self.index) self.ctx.sides.of else null;
        const edges = self.edgesOf(tree.get(holder), inside.side(s), around orelse 0, side.far != inside.reverses(inside.side(s)));
        const half = (side.gap - it.gap) / 2;
        var told: std.ArrayList(subgrid.Told) = .empty;
        for (self.items) |*item| {
            if (!self.isAsked(item, s)) continue;
            const more = (if (item.first[s] == 0) edges[0] else half) + (if (item.last[s] == count) edges[1] else half);
            const takes = &item.takes[s];
            const by_line = s == 1 and !inside.turn.crosses and isByBaseline(item);
            const shim = if (by_line) item.line - item.from else 0;
            try told.append(self.allocator, .{
                .first = item.first[s],
                .last = item.last[s],
                .takes = .{ .least = takes.least - shim + more, .min = takes.min - shim + more, .max = takes.max - shim + more },
                .by = if (!by_line) .nothing else if (item.place[1] == .first_baseline) .first else .last,
                .line = if (!by_line) 0 else item.from + if (item.place[1] == .first_baseline) (if (item.first[1] == 0) edges[0] else half) else if (item.last[1] == count) edges[1] else half,
            });
        }
        // "(If the subgrid has no items there) its margin, border and padding at each edge are taken into account all the same."
        for ([2]u32{ 0, count - 1 }, edges, 0..) |at, edge, k| {
            const more = if (count == 1) edges[0] + edges[1] else edge;
            if (more <= 0 or (count == 1 and k == 1)) continue;
            try told.append(self.allocator, .{ .first = at, .last = at + 1, .takes = .{ .least = more, .min = more, .max = more } });
        }
        const own = try self.ctx.allocator.dupe(subgrid.Told, told.items);
        self.ctx.allocator.free(it.told);
        it.told = own;
    }

    /// The items as the tracks of side `s` are sized by them: in the place of a subgrid what is in it.
    pub fn flattened(self: *Grid, s: usize) Allocator.Error![]Item {
        const tree = self.ctx.tree;
        var out: std.ArrayList(Item) = .empty;
        for (self.items) |*item| {
            const it = found: {
                if (subgrid.isOn(tree, item.box, s)) if (subgrid.Inside.of(tree, item.box).handed(tree, s)) |its| if (its.is) break :found its;
                try out.append(self.allocator, item.*);
                continue;
            };
            if (!self.isAsked(item, s)) continue;
            const count = item.span(s);
            const is_turned = self.isTurned(item.box, s);
            for (it.told) |*told| {
                if (told.last > count) continue;
                var one = item.*;
                one.first[s] = item.first[s] + if (is_turned) count - told.last else told.first;
                one.last[s] = item.first[s] + if (is_turned) count - told.first else told.last;
                one.takes[s] = told.takes;
                if (told.by != .nothing and self.shared[@intFromBool(told.by == .last)].len != 0) {
                    one.place[1] = if (told.by == .first) .first_baseline else .last_baseline;
                    one.from = told.line;
                    one.line = self.shared[@intFromBool(told.by == .last)][if (told.by == .first) one.first[1] else one.last[1] - 1];
                    inline for (.{ "least", "min", "max" }) |name| @field(one.takes[1], name) += one.line - one.from;
                }
                try out.append(self.allocator, one);
            }
        }
        return out.items;
    }

    /// 9: what lines the explicit grid of a subgrid has: those of the grid around with their names, and its own names for them.
    fn makeGiven(self: *Grid, side: *Side, s: usize) Allocator.Error!void {
        const it = self.handed(s).?;
        const template = if (side.axis == .columns) &self.definition.columns else &self.definition.rows;
        const count: u32 = @intCast(it.tracks.len);
        side.names.explicit = count;
        side.sized = count;
        side.times = 1;
        var named: std.ArrayList(Names.Named) = .empty;
        try named.appendSlice(self.allocator, it.names);
        const each = template.repeat_count;
        const times = subgrid.timesOf(count + 1, template.subgrid_lines, each);
        for (template.lineNames()) |name| {
            const is_after = each != 0 and !name.repeated and name.line >= template.repeat_first + each;
            for (0..if (name.repeated) times else 1) |time| {
                const line = @as(i64, name.line) + @as(i64, @intCast(time)) * each + if (is_after) @as(i64, each) * (@as(i64, times) - 1) else 0;
                if (line <= count) try named.append(self.allocator, .{ .line = @intCast(line), .name = name.name });
            }
        }
        for (self.definition.areasOf()) |*area| {
            const first = if (side.axis == .columns) area.first_column else area.first_row;
            const last = if (side.axis == .columns) area.last_column else area.last_row;
            if (first >= count) continue;
            try named.append(self.allocator, .{ .line = @intCast(first), .name = area.start_name });
            try named.append(self.allocator, .{ .line = @intCast(@min(last, count)), .name = area.end_name });
        }
        sorting.stable(Names.Named, named.items, {}, struct {
            fn lessThan(_: void, a: Names.Named, b: Names.Named) bool {
                return a.line < b.line;
            }
        }.lessThan);
        side.names.named = named.items;
    }

    /// 9: "the subgrid ... does not have any implicit grid tracks": what is placed beyond its lines is at the last of them.
    pub fn within(side: *const Side, lines: *Lines) void {
        const count: i32 = @intCast(side.names.explicit);
        if (!lines.definite) {
            lines.span = @intCast(@min(@as(i32, lines.span), count));
            if (lines.from + lines.span > count) lines.from = count - lines.span;
            return;
        }
        const from = std.math.clamp(lines.from, 0, count - 1);
        const to = std.math.clamp(lines.to(), from + 1, count);
        lines.from = from;
        lines.span = @intCast(to - from);
    }

    /// What was asked last is heard, and the steps go on to where an item is asked again:
    /// `current`. Nothing once each has its place, or where no more than the container's own
    /// height, or the widths of its contents, are asked.
    noinline fn next(self: *Grid) Allocator.Error!Question {
        try self.hear();
        while (true) switch (self.step) {
            .across, .across_again => {
                if (try self.askAcross()) return .widths;
                self.ctx.known = self.known_before;
                self.at_item = 0;
                try self.columnsAsked();
            },
            .down, .down_again => {
                while (self.at_item < self.items.len) {
                    const item = &self.items[self.at_item];
                    self.at_item += 1;
                    // (How high an item is in columns is of which it is in, and that of how high those before it are.)
                    if (self.lanes) |*lanes| if (lanes.side == 0) lanes.choose(self, item);
                    if (self.asksDown(item) and try self.toMeasure(item)) return .layout;
                    if (self.lanes) |*lanes| if (lanes.side == 0) try lanes.take(self, item, self.outerHeight(item));
                }
                self.at_item = 0;
                try self.rowsAsked();
            },
            .along => {
                const lanes = &self.lanes.?;
                while (self.at_item < self.items.len) {
                    const item = &self.items[self.at_item];
                    self.at_item += 1;
                    lanes.choose(self, item);
                    if (try self.toMeasureInRow(item)) return .layout;
                    try lanes.take(self, item, self.outerWidth(item));
                }
                self.at_item = 0;
                try lanes.settle(self);
                self.step = .place;
            },
            .place => {
                if (self.at_item < self.items.len) {
                    self.current = &self.items[self.at_item];
                    self.at_item += 1;
                    try self.give(self.current);
                    self.asked_for = .place;
                    return .layout;
                }
                try self.standByBaselines();
                try self.finish();
                self.step = .done;
            },
            .done => return .nothing,
        };
    }

    /// The next item that is asked how wide it is, if there is one. How high its area is, is
    /// known of rows that say so, and of all once they are sized: "assume the available space
    /// that it would have if any row with a definite max track sizing function had that size"
    /// (12.1 step 1).
    fn askAcross(self: *Grid) Allocator.Error!bool {
        const again = self.step == .across_again;
        while (self.at_item < self.items.len) {
            const item = &self.items[self.at_item];
            self.at_item += 1;
            // (An item in rows has its place in them before it is asked, where how long the lanes are is what is wanted.)
            const in_rows = if (self.lanes) |*lanes| lanes.side == 1 else false;
            const is_placed = in_rows and self.constraint != .none;
            if (is_placed) self.lanes.?.choose(self, item);
            if (if (again) !item.by_height else !self.asksAcross(item)) {
                if (is_placed) try self.takeAlong(item);
                continue;
            }
            if (self.ctx.tree.get(item.box).replaced != .no) _ = try self.ctx.tree.naturalOf(self.ctx.reader, item.box);
            if (is_placed) try self.handChosen(item);
            if (self.has_subgrids) {
                if (again) try self.handPlaces(item, 1) else self.forgetPlaces(item, 1);
                // (The rows of one that is turned are laid out to say how wide they are, and know not where they are as long as that is asked.)
                if (subgrid.Inside.of(self.ctx.tree, item.box).turn.crosses) self.forgetPlaces(item, 0);
            }
            const height = if (again) self.areaOf(item, 1) else if (self.lanes != null and !in_rows)
                // (4.4.1: along the lanes it is in all of the container.)
                self.sides[1].size orelse if (self.constraint != .none) block.definiteHeight(self.ctx, self.index) else null
            else if (in_rows and item.is_free and self.constraint == .none) null else self.mostOf(item, 1);
            item.asked_in = height;
            self.ctx.known = .{ .box = self.index, .width = self.sides[0].size, .height = height, .quirk_height = height };
            self.current = item;
            self.asked_for = .widths;
            return true;
        }
        return false;
    }

    /// `item` is in its rows as wide as its contents need, at the least or at the most.
    fn takeAlong(self: *Grid, item: *Item) Allocator.Error!void {
        return self.lanes.?.take(self, item, if (self.constraint == .most) item.outer.max else item.outer.min);
    }

    /// `current` answered what it was asked for.
    fn hear(self: *Grid) Allocator.Error!void {
        const item = self.current;
        switch (self.asked_for) {
            .nothing => {},
            .widths => {
                const takes: Takes = .{ .least = self.leastAcross(item, self.answer.min, 0), .min = self.answer.min, .max = self.answer.max };
                if (self.step == .across) {
                    item.before = takes;
                    item.by_height = self.isByHeight(item) and (self.depends or goesAgain(self.ctx.tree, self.index));
                    self.depends = self.depends or item.by_height;
                } else if (!takes.eql(item.own)) self.moved = true;
                item.own = takes;
                item.outer = self.answer;
                const record = self.ctx.tree.itemOf(item.box).?;
                item.contents = .{ .min = record.least, .max = record.most };
                if (self.constraint != .none) if (self.lanes) |*lanes| if (lanes.side == 1) try self.takeAlong(item);
            },
            .height => {
                try flex.keepMeasure(self.ctx, item.box, &self.offer, self.measured_width, !self.ctx.measuring);
                self.ctx.measuring = self.measuring;
                if (self.lanes) |*lanes| if (lanes.side == 0) {
                    try lanes.take(self, item, self.outerHeight(item));
                } else if (self.step == .along) try lanes.take(self, item, self.outerWidth(item));
            },
            .place => self.stand(item),
        }
        self.asked_for = .nothing;
    }

    /// Whether the width that `item` was asked for is of how high it is.
    fn isByHeight(self: *const Grid, item: *const Item) bool {
        const box = self.ctx.tree.get(item.box);
        // (In lanes it is laid out once their tracks are sized: `toMeasureInRow`. Where only their length is asked, and the rows that it is in say how high they are, it was asked with that.)
        if (self.lanes) |*lanes| {
            if (lanes.side == 0 or self.constraint == .none or self.mostOf(item, 1) != null) return false;
            if (self.has_subgrids and subgrid.isOn(self.ctx.tree, item.box, 1)) return true;
        }
        if (self.ctx.tree.itemOf(item.box).?.widths_by_height) return true;
        const style = box.style;
        return box.replaced != .no and (style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent);
    }

    /// Every item has said how wide it is: the columns are sized, or the widths of the
    /// container's contents are known.
    noinline fn columnsAsked(self: *Grid) Allocator.Error!void {
        if (self.lanes) |*lanes| if (lanes.side == 1 and self.constraint != .none) {
            // 5: how wide the lanes are with items as wide as their contents need, at the least and at the most.
            const long = lanes.end;
            lanes.restart();
            if (self.step == .across and self.depends) {
                // What is in them is of their height: the rows are sized first, with each item as wide as it wants to be.
                self.sides[1].size = block.definiteHeight(self.ctx, self.index);
                self.remake(1);
                self.step = .down;
                lanes.wholeWidth(self);
                for (self.items) |*item| self.sides[0].tracks[0].base = @max(self.sides[0].tracks[0].base, item.outer.max);
                return;
            }
            if (self.constraint == .least) {
                self.widths.min = long;
                self.constraint = .most;
                return;
            }
            self.widths.max = @max(self.widths.min, long);
            if (self.step == .across_again) try flex.layOutAfter(self.ctx, self.index);
            self.step = .done;
            return;
        };
        if (self.step == .across) {
            self.step = .down;
            if (self.lanes) |*lanes| if (lanes.side == 1) return lanes.wholeWidth(self);
            if (self.lanes) |*lanes| if (lanes.counts) try lanes.recount(self);
            if (self.constraint == .none) return self.sizeColumns();
            if (!self.depends) {
                try self.sizeColumns();
                self.widths.min = self.sides[0].sum;
                self.constraint = .most;
                try self.sizeColumns();
                self.widths.max = @max(self.widths.min, self.sides[0].sum);
                self.step = .done;
                return;
            }
            // What is in it is of its height: the rows are sized too, for each of the widths.
            self.sides[1].size = block.definiteHeight(self.ctx, self.index);
            self.remake(1);
            return self.sizeColumns();
        }
        if (self.constraint == .none) {
            // 12.1 step 3: "if the min-content contribution of any grid item has changed based
            // on the row sizes ... re-resolve the sizes of the grid columns", and step 4, the
            // rows once more.
            if (self.moved) {
                self.sides[1].size = self.used;
                self.step = .down_again;
                return self.sizeColumns();
            }
            self.step = .place;
            return self.fitRows();
        }
        try self.sizeColumns();
        const width = self.sides[0].sum;
        if (self.constraint == .most) {
            self.widths.max = @max(self.widths.min, width);
            self.step = .done;
            try flex.layOutAfter(self.ctx, self.index);
            return;
        }
        self.widths.min = width;
        self.constraint = .most;
        for (self.items) |*item| item.own = item.before;
        self.sides[1].size = block.definiteHeight(self.ctx, self.index);
        self.remake(1);
        try self.sizeColumns();
        self.step = .down;
    }

    fn sizeColumns(self: *Grid) Allocator.Error!void {
        self.remake(0);
        try self.shimColumns();
        try self.sizeTracks(0);
        self.alignTracks(&self.sides[0]);
    }

    /// The tracks of side `s` as they are before anything is known of what is in them, and the
    /// gaps between them.
    fn remake(self: *Grid, s: usize) void {
        const side = &self.sides[s];
        if (side.given) return self.takeOver(side, s);
        side.gap = self.gapOf(side, s);
        for (side.tracks, 0..) |*track, i| if (!track.collapsed) {
            track.* = self.trackOf(side, self.specOf(side, i) orelse &automatic_track);
        };
    }

    // ------------------------------------------------------------------
    // What an item says of itself
    // ------------------------------------------------------------------

    fn describe(self: *const Grid, index: Index) Item {
        const box = self.ctx.tree.get(index);
        const style = box.style;
        var item: Item = .{ .box = index, .order = style.order };
        for (&item.auto, &style.margin) |*automatic, *margin| automatic.* = margin.kind == .auto;
        for (0..2) |side| self.alignItem(box, &item, side);
        if (self.lanes) |*lanes| {
            // 6.4: along its lane an item is as long as it is, and stands where it begins, but where there is a gap behind it. (`normal` is as `start` there: Chrome 160.) "Baseline alignment is
            // not supported in the stacking axis": the values are treated as their fallback alignment (6.5).
            const along = lanes.side ^ 1;
            item.grows = item.fill[along] == .always and isStretched_(self.style, style, self.sides[along].axis);
            item.fill[along] = .never;
            if (self.definition.track_reverse) switch (alignOf(self.style, style, self.sides[lanes.side].axis).position) {
                .flex_start => item.place[lanes.side] = .end,
                .flex_end => item.place[lanes.side] = .start,
                else => {},
            };
            // (`start` is the writing mode's, and the lanes may begin at its end.)
            if (self.definition.fill_reverse) switch (alignOf(self.style, style, self.sides[along].axis).position) {
                .start => item.place[along] = .end,
                .end => item.place[along] = .start,
                else => {},
            };
            item.place[along] = switch (item.place[along]) {
                .first_baseline => .start,
                .last_baseline => .end,
                else => |place| place,
            };
        }
        return item;
    }

    /// Whether an item says `stretch` itself, or the container does for all, or its length is that word.
    fn isStretched_(container: *const LayoutStyle, style: *const LayoutStyle, axis: Axis) bool {
        const length = if (axis == .columns) &style.width else &style.height;
        return length.kind == .stretch or alignOf(container, style, axis).position == .stretch;
    }

    /// 11.2 to 11.4, 6.2: where `item` stands on side `s`, and whether it is as large as its
    /// area.
    fn alignItem(self: *const Grid, box: *const Box, item: *Item, s: usize) void {
        const side = &self.sides[s];
        const style = box.style;
        const near: usize = if (s == 0) left else top;
        const length = if (s == 0) &style.width else &style.height;
        // 9: "The subgrid is always stretched in its subgridded dimension(s): the align-self/justify-self properties on it are ignored, as are any specified
        // width/height constraints."
        if (subgrid.isOn(self.ctx.tree, item.box, s)) {
            item.auto[near] = false;
            item.auto[near ^ 2] = false;
            item.fill[s] = .always;
            return;
        }
        if (item.auto[near] or item.auto[near ^ 2]) return;
        const own = alignOf(self.style, style, side.axis);
        item.safe[s] = own.safe;
        const automatic = length.kind == .auto;
        switch (own.position) {
            // "If the grid item has no preferred aspect ratio, and no natural size in the
            // relevant axis (if it is a replaced element), the grid item is sized as for
            // align-self: stretch. Otherwise, the grid item is sized consistent with the size
            // calculation rules for block-level elements for the corresponding axis."
            .normal, .auto => item.fill[s] = if (!automatic or hasNaturalSize(box)) .never else if (style.aspect_ratio > 0) .normal else .always,
            .stretch => item.fill[s] = if (automatic) .always else .never,
            .baseline => item.place[s] = .first_baseline,
            .last_baseline => item.place[s] = .last_baseline,
            .center => item.place[s] = .middle,
            .start, .flex_start, .space_between, .space_around, .space_evenly => {},
            .end, .flex_end => item.place[s] = .end,
            .self_start, .self_end => {
                const far = block.beginsLast(style.writing_mode, style.direction, if (s == 0) .across else .down);
                if ((far == side.far) != (own.position == .self_start)) item.place[s] = .end;
            },
            // "If the property's axis is not parallel with either left↔right axis, this value
            // behaves as start."
            .left, .right => if (s == 0 and side.axis == .columns and (own.position == .left) == side.far) {
                item.place[s] = .end;
            },
        }
        if (length.kind == .stretch) {
            item.fill[s] = .always;
            if (item.place[s] == .middle or item.place[s] == .end) item.place[s] = .start;
        }
    }

    /// Whether `item` is as large as its area on side `s`, where the height of that is `known`
    /// or not yet. A box with an aspect ratio is as wide as its area, and its height is of that (one whose lines go down is as high as it, and its width is of that);
    /// but its width is of its height where that is known: of its own, or its area's for one
    /// that says `stretch`. One that is not as wide as its area is as large as what is in it.
    pub fn fills(self: *const Grid, item: *const Item, s: usize, known: bool) bool {
        if (item.fill[s] != .normal) return item.fill[s] == .always;
        // (Until its row has a height one whose lines go down is as wide as its area, and asks for as much as its ratio makes of that: Chrome 160 and Firefox 162.)
        if (!self.isAlongItsLines(item, s)) return s == 0 and !known and (item.fill[1] != .never or self.ctx.tree.get(item.box).style.height.has_percent);
        const style = self.ctx.tree.get(item.box).style;
        const other = item.fill[s ^ 1];
        const length = if (s == 0) &style.height else &style.width;
        // (The width of an area is known first.)
        const is_known = known or s == 1;
        if (length.kind == .length) return length.has_percent and !is_known;
        return other != .always or !is_known;
    }

    /// Whether the lines of `item` lie along side `s`: a block-level element is as long as it has room there, and across them of its ratio or as its contents are.
    fn isAlongItsLines(self: *const Grid, item: *const Item, s: usize) bool {
        return (self.sides[s].axis == .columns) != block.crossesLines(self.ctx.tree.get(item.box).style);
    }

    // ------------------------------------------------------------------
    // 7: the explicit grid
    // ------------------------------------------------------------------

    /// How many tracks the explicit grid has on a side, and the names of its lines.
    pub noinline fn makeExplicit(self: *Grid, side: *Side, s: usize) Allocator.Error!void {
        if (side.given) return self.makeGiven(side, s);
        const template = side.template;
        const areas = self.definition.areasOf();
        if (template.repeat_count != 0) side.times = (if (self.lanes) |*lanes| lanes.times else null) orelse self.repetitions(side, s);
        side.sized = template.track_count + (side.times - 1) * template.repeat_count;
        side.sized = @min(side.sized, most_lines);
        // 7.1: "the size of the explicit grid is determined by the larger of the number of
        // rows/columns defined by grid-template-areas and the number ... sized by
        // grid-template-rows/grid-template-columns".
        side.names.explicit = @max(side.sized, if (side.axis == .columns) self.definition.area_columns else self.definition.area_rows);
        const names = template.lineNames();
        if (names.len == 0 and areas.len == 0) return;
        var named: std.ArrayList(Names.Named) = .empty;
        const after = template.repeat_first + template.repeat_count;
        for (names) |name| {
            const line: i32 = @intCast(name.line);
            const each: i32 = @intCast(template.repeat_count);
            if (name.repeated) {
                for (0..side.times) |time| try named.append(self.allocator, .{ .line = line + @as(i32, @intCast(time)) * each, .name = name.name });
            } else {
                const is_after = template.repeat_count != 0 and name.line >= after;
                try named.append(self.allocator, .{ .line = if (is_after) line + @as(i32, @intCast(side.times - 1)) * each else line, .name = name.name });
            }
        }
        // 7.3.2: "each named grid area contributes four implicitly-assigned line names".
        for (areas) |*area| {
            const first = if (side.axis == .columns) area.first_column else area.first_row;
            const last = if (side.axis == .columns) area.last_column else area.last_row;
            try named.append(self.allocator, .{ .line = @intCast(first), .name = area.start_name });
            try named.append(self.allocator, .{ .line = @intCast(last), .name = area.end_name });
        }
        sorting.stable(Names.Named, named.items, {}, struct {
            fn lessThan(_: void, a: Names.Named, b: Names.Named) bool {
                return a.line < b.line;
            }
        }.lessThan);
        side.names.named = named.items;
    }

    /// 7.2.3.2: how often the tracks of `repeat(auto-fill)` or `repeat(auto-fit)` repeat.
    fn repetitions(self: *Grid, side: *const Side, s: usize) u32 {
        const others, const each = knownTracks(self.style, side) orelse {
            // Of lanes it is counted once the items have said how large they are.
            if (self.lanes) |*lanes| lanes.counts = true;
            return 1;
        };
        return self.timesIn(side, s, others, each);
    }

    /// How large the explicit tracks of `side` are that do not repeat, and those that do, with a gap for each; null where one of them does not say.
    fn knownTracks(style: *const LayoutStyle, side: *const Side) ?[2]f64 {
        const template = side.template;
        var out: [2]f64 = .{ 0, 0 };
        for (template.explicit(), 0..) |*track, i| {
            const size_of = definiteOf(style, track, side.size) orelse return null;
            if (i >= template.repeat_first and i < template.repeat_first + template.repeat_count) out[1] += @max(1, size_of) + side.gap else out[0] += size_of + side.gap;
        }
        return out;
    }

    /// The same where `each` is how large the repeated tracks are, and `others` the others, with a gap for each of them.
    pub fn timesIn(self: *const Grid, side: *const Side, s: usize, others: f64, each: f64) u32 {
        return timesOf(self.ctx.tree.get(self.index), side, s, self.sides[0].size != null, self.around, others, each);
    }

    /// The same of the grid container `box`, whose width is known or not, in a room of `around`.
    fn timesOf(box: *const Box, side: *const Side, s: usize, has_width: bool, around: [2]?f64, others: f64, each: f64) u32 {
        const style = box.style;
        // (Asked how wide its contents are, its paddings in percent are none: CSS Sizing 3 5.2.1.)
        const pad = if (has_width) box.padding else style_mod.paddings(style, 0);
        const extra = style_mod.sizingExtra(style, pad, box.border(), s == 0);
        // "If the grid container has a definite preferred size or maximum size ... the largest
        // possible positive integer that does not cause the grid to overflow the content box";
        // else for a definite minimum size "the smallest possible positive integer that
        // fulfills that minimum requirement".
        var least = style_mod.contentSize(style, if (s == 0) style.min_width else style.min_height, around[s], extra);
        var largest = style_mod.contentSize(style, if (s == 0) style.max_width else style.max_height, around[s], extra);
        // (A least or a largest height is one of the width too, by the ratio of the two: CSS Sizing 4 4.4.)
        if (s == 0 and style.aspect_ratio > 0) {
            const extra_v = style_mod.sizingExtra(style, pad, box.border(), false);
            if (style_mod.contentSize(style, style.min_height, around[1], extra_v)) |height| least = @max(least orelse 0, block.ratioWidth(style, height, extra, extra_v));
            if (style_mod.contentSize(style, style.max_height, around[1], extra_v)) |height| largest = @min(largest orelse inf, block.ratioWidth(style, height, extra, extra_v));
        }
        // ("Definite size ... uses intrinsic-size for the available space": what `contain: size` holds the box to is its size here, CSS Sizing 4 5.1.)
        if (side.size == null and style.size_containment == .size) {
            const own = if (s == 0) style.contain_intrinsic_width else style.contain_intrinsic_height;
            if (own >= 0) largest = @min(largest orelse inf, own);
        }
        const most = side.size orelse if (largest) |length| @max(length, least orelse 0) else null;
        const room = most orelse least orelse return 1;
        // (One gap less than tracks.)
        const times = (room + side.gap - others) / each;
        const count = if (most != null) @floor(times + nothing) else @ceil(times - nothing);
        return @trunc(std.math.clamp(count, 1, most_lines));
    }

    /// "Each track is treated as its max track sizing function if that is definite or else its
    /// min track sizing function if that is definite. If both are definite, floor the max track
    /// sizing function by the min track sizing function. If neither are definite, the number
    /// of repetitions is one."
    pub fn definiteOf(style: *const LayoutStyle, track: *const LayoutTrack, basis: ?f64) ?f64 {
        const min = style_mod.resolve(style, track.min, basis);
        const max = if (track.kind == .plain) style_mod.resolve(style, track.max, basis) else null;
        if (max) |size_of| return @max(size_of, min orelse 0);
        return min;
    }

    // ------------------------------------------------------------------
    // 8.5: where each item is
    // ------------------------------------------------------------------

    /// Which cells of the grid are occupied, by lines of the axis that the items go along
    /// (`minor`), each as many bits as that has tracks.
    const Cells = struct {
        allocator: Allocator,
        words: usize,
        rows: std.ArrayList(u64) = .empty,

        fn mask(word: usize, from: usize, to: usize) u64 {
            const low = @max(from, word * 64) - word * 64;
            const high = @min(to, (word + 1) * 64) - word * 64;
            const upper: u64 = if (high == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(high)) - 1;
            return upper & ~((@as(u64, 1) << @intCast(low)) - 1);
        }

        fn taken(self: *const Cells, row: usize, rows: usize, from: usize, to: usize) bool {
            const lines = self.rows.items.len / self.words;
            for (@min(row, lines)..@min(row + rows, lines)) |line| {
                for (from / 64..(to - 1) / 64 + 1) |word| if (self.rows.items[line * self.words + word] & mask(word, from, to) != 0) return true;
            }
            return false;
        }

        fn take(self: *Cells, row: usize, rows: usize, from: usize, to: usize) Allocator.Error!void {
            const needed = (row + rows) * self.words;
            if (needed > self.rows.items.len) try self.rows.appendNTimes(self.allocator, 0, needed - self.rows.items.len);
            for (row..row + rows) |line| {
                for (from / 64..(to - 1) / 64 + 1) |word| self.rows.items[line * self.words + word] |= mask(word, from, to);
            }
        }
    };

    /// The placement algorithm, `row` and `column` as with `grid-auto-flow: row`: the other
    /// way round where the items go along the columns.
    noinline fn placeItems(self: *Grid) Allocator.Error!void {
        const columns = &self.sides[0];
        const rows = &self.sides[1];
        // Which axis the items go along, and the one that has a line more when that is full.
        const along: usize = if (self.definition.by_columns) 1 else 0;
        const over = along ^ 1;
        const spots = try self.allocator.alloc([2]Lines, self.items.len);
        var low: [2]i32 = .{ 0, 0 };
        var high: [2]i32 = .{ @intCast(columns.names.explicit), @intCast(rows.names.explicit) };
        // The room that those locked to a row may take beside one another, and the widest
        // that has no column.
        var locked: i32 = 0;
        var widest: i32 = 1;
        var placed = true;
        for (self.items, spots) |*item, *spot| {
            const placement = self.ctx.tree.get(item.box).style.placement;
            spot.* = if (placement) |p| .{ columns.names.resolve(&p.column_start, &p.column_end), rows.names.resolve(&p.row_start, &p.row_end) } else .{ .{}, .{} };
            for (spot, [2]*Side{ columns, rows }) |*lines, side| if (side.given) within(side, lines);
            for (spot, &low, &high) |*lines, *least, *most| if (lines.definite) {
                least.* = @min(least.*, lines.from);
                most.* = @max(most.*, lines.to());
            };
            if (!spot[along].definite) {
                widest = @max(widest, spot[along].span);
                if (spot[over].definite) locked = @min(locked + spot[along].span, 2 * most_lines);
            }
            if (!spot[0].definite or !spot[1].definite) placed = false;
        }
        if (!placed) try self.placeAutomatic(spots, along, &low, &high, @max(high[along] - low[along] + locked, widest));
        for ([2]*Side{ columns, rows }, &high, 0..) |side, *most, axis| if (side.given) {
            most.* = @intCast(side.names.explicit);
            for (spots) |*spot| within(side, &spot[axis]);
        };
        for (self.items, spots) |*item, *spot| for ([_]usize{ 0, 1 }, spot, low) |s, *lines, least| {
            item.first[s] = @intCast(lines.from - least);
            item.last[s] = @intCast(lines.to() - least);
        };
        for ([_]*Side{ columns, rows }, low, high) |side, least, most| {
            side.before = @intCast(-least);
            side.tracks = try self.allocator.alloc(Track, @intCast(most - least));
        }
    }

    /// Steps 1 to 4: `low` and `high` are the first and the last line on each axis so far,
    /// `room` how many tracks there may be along the one that the items go along.
    noinline fn placeAutomatic(self: *Grid, spots: [][2]Lines, along: usize, low: *[2]i32, high: *[2]i32, room: i32) Allocator.Error!void {
        const over = along ^ 1;
        const dense = self.definition.dense;
        var cells: Cells = .{ .allocator = self.allocator, .words = @intCast(@divFloor(room + 63, 64)) };
        const first = low[along];
        const top_line = low[over];
        const at = struct {
            fn offset(line: i32, from: i32) usize {
                return @intCast(line - from);
            }
        }.offset;
        // 1. "Position anything that's not auto-positioned."
        for (spots) |*spot| if (spot[0].definite and spot[1].definite) {
            try cells.take(at(spot[over].from, top_line), spot[over].span, at(spot[along].from, first), at(spot[along].to(), first));
        };
        // 2. "Process the items locked to a given row": each at "the earliest ... line index
        // that ensures this item's grid area will not overlap any occupied grid cells and that
        // is past any grid items previously placed in this row by this step".
        var after: std.AutoHashMapUnmanaged(i32, usize) = .empty;
        for (spots) |*spot| {
            if (spot[along].definite or !spot[over].definite) continue;
            const behind = try after.getOrPut(self.allocator, spot[over].from);
            if (!behind.found_existing) behind.value_ptr.* = 0;
            var column: usize = if (dense) 0 else behind.value_ptr.*;
            const span: usize = spot[along].span;
            while (cells.taken(at(spot[over].from, top_line), spot[over].span, column, column + span)) column += 1;
            behind.value_ptr.* = column + span;
            try cells.take(at(spot[over].from, top_line), spot[over].span, column, column + span);
            spot[along].from = first + @as(i32, @intCast(column));
            high[along] = @max(high[along], spot[along].to());
        }
        // 3. "Determine the columns in the implicit grid": as many as the widest of the others
        // has.
        for (spots) |*spot| if (!spot[along].definite and !spot[over].definite) {
            high[along] = @max(high[along], first + spot[along].span);
        };
        const count = at(high[along], first);
        // 4. "Position the remaining grid items."
        var row: usize = 0;
        var column: usize = 0;
        // (Those before it are full: a dense item need not look there.)
        var full: usize = 0;
        for (spots) |*spot| {
            if (spot[over].definite) continue;
            const span: usize = spot[along].span;
            const height: usize = spot[over].span;
            if (dense) {
                while (full < cells.rows.items.len / cells.words and isFull(&cells, full, count)) full += 1;
                row = full;
                column = 0;
            }
            if (spot[along].definite) {
                const own = at(spot[along].from, first);
                if (own < column) row += 1;
                column = own;
                while (cells.taken(row, height, own, own + span)) row += 1;
            } else {
                while (true) {
                    while (column + span <= count and cells.taken(row, height, column, column + span)) column += 1;
                    if (column + span <= count) break;
                    row += 1;
                    column = 0;
                }
                spot[along].from = first + @as(i32, @intCast(column));
            }
            try cells.take(row, height, column, column + span);
            // (None goes past the last line that there may be.)
            row = @min(row, at(most_lines - 1, top_line));
            spot[over].from = top_line + @as(i32, @intCast(row));
            spot[over].span = @intCast(@min(@as(i32, spot[over].span), most_lines - spot[over].from));
            high[over] = @max(high[over], spot[over].to());
        }
    }

    fn isFull(cells: *const Cells, row: usize, count: usize) bool {
        for (0..(count + 63) / 64) |word| {
            const all = Cells.mask(word, 0, count);
            if (cells.rows.items[row * cells.words + word] & all != all) return false;
        }
        return true;
    }

    // ------------------------------------------------------------------
    // 12.3 to 12.8: how large the tracks are
    // ------------------------------------------------------------------

    /// 7.2, 7.6: the sizing functions of the tracks on a side.
    pub noinline fn makeTracks(self: *Grid, side: *Side, s: usize) Allocator.Error!void {
        if (side.given) return self.takeOver(side, s);
        const template = side.template;
        // 7.2.3.2: "after grid item placement any empty repeated tracks are collapsed".
        var used: []bool = &.{};
        if (template.fits and template.repeat_count != 0) {
            used = try self.allocator.alloc(bool, side.tracks.len);
            @memset(used, false);
            for (self.items) |*item| if (!item.is_free) @memset(used[item.first[s]..item.last[s]], true);
            if (self.lanes != null) Lanes.occupy(self.items, used);
        }
        const filled = template.repeat_first + side.times * template.repeat_count;
        for (side.tracks, 0..) |*track, i| {
            const own = self.specOf(side, i);
            const spec = own orelse &automatic_track;
            if (spec.min.has_percent or spec.max.has_percent) side.of_size = true;
            track.* = self.trackOf(side, spec);
            if (used.len == 0 or i < side.before + template.repeat_first or i >= side.before + filled or used[i]) continue;
            // "Treated as having a fixed track sizing function of 0px, and the gutters on either
            // side of it ... collapse."
            track.* = .{ .min = .fixed, .max = .fixed, .limit = 0, .collapsed = true };
        }
    }

    pub const automatic_track: LayoutTrack = .{};

    /// What the container says of track `i`; null for one that is `auto`.
    pub fn specOf(_: *const Grid, side: *const Side, i: usize) ?*const LayoutTrack {
        return side.specOf(i);
    }

    /// 12.4: a track at the beginning, its percentages of the size of the side where that is
    /// known ("if the size of the grid container depends on the size of its tracks, then the
    /// percentage must be treated as auto").
    pub fn trackOf(self: *const Grid, side: *const Side, spec: *const LayoutTrack) Track {
        return trackIn(self.style, side, spec);
    }

    fn trackIn(style: *const LayoutStyle, side: *const Side, spec: *const LayoutTrack) Track {
        var track: Track = .{ .min = .automatic, .max = .automatic };
        switch (spec.min.kind) {
            .length => if (style_mod.resolve(style, spec.min, side.size)) |length| {
                track.min = .fixed;
                track.base = @max(0, length);
            },
            .min_content => track.min = .min_content,
            .max_content => track.min = .max_content,
            else => {},
        }
        switch (spec.kind) {
            .flexible => {
                track.max = .flexible;
                track.flex = spec.flex;
            },
            .fit_content => {
                track.max = .max_content;
                if (style_mod.resolve(style, spec.max, side.size)) |length| track.fit = @max(0, length);
            },
            .plain => switch (spec.max.kind) {
                .length => if (style_mod.resolve(style, spec.max, side.size)) |length| {
                    track.max = .fixed;
                    track.limit = @max(track.base, length);
                },
                .min_content => track.max = .min_content,
                .max_content => track.max = .max_content,
                else => {},
            },
        }
        return track;
    }

    /// Whether the tracks of `item` are of how large it is.
    fn isAsked(self: *const Grid, item: *const Item, s: usize) bool {
        const side = &self.sides[s];
        if (self.lanes) |*lanes| if (lanes.side != s) return true;
        for (side.tracks[item.first[s]..item.last[s]]) |*track| {
            if (track.isContentSized()) return true;
            // 12.7: with no size to fill, an `fr` is as large as the items need.
            // (How large the grid around is a subgrid cannot tell by its own size.)
            if (track.max == .flexible and (side.size == null or side.given)) return true;
        }
        return false;
    }

    fn asksAcross(self: *const Grid, item: *const Item) bool {
        return self.isAsked(item, 0) or block.isHeldByContents(self.ctx.tree.get(item.box).style);
    }

    fn asksDown(self: *const Grid, item: *const Item) bool {
        const box = self.ctx.tree.get(item.box);
        // (Lanes that go across are as long as the items are wide.)
        if (self.lanes != null) return true;
        return isByBaseline(item) or self.mayLend(item) or self.isAsked(item, 1) or (item.fill[1] != .never and block.isHeldHigh(box.style));
    }

    /// 9: "The grid items of subgrids participate in alignment, including baseline alignment, together with their parent grid's items." Whether `item` is a
    /// subgrid beside something that stands by its first line: whether it has such ones in its first row too, its own layout says (`Item.lends_line`). They are
    /// not moved themselves to a line that is lower than theirs (GitHub #1486).
    fn mayLend(self: *const Grid, item: *const Item) bool {
        return self.by_line and self.asked == .first and isSubgrid(self.ctx.tree.get(item.box));
    }

    fn lends(self: *const Grid, item: *const Item) bool {
        return self.asked == .first and isSubgrid(self.ctx.tree.get(item.box)) and self.ctx.tree.itemOf(item.box).?.lends_line;
    }

    /// The sum of the largest sizes of the tracks that `item` is in, and of the gaps between
    /// them, where all of those are fixed.
    fn mostOf(self: *const Grid, item: *const Item, s: usize) ?f64 {
        const side = &self.sides[s];
        const tracks = side.tracks[item.first[s]..item.last[s]];
        var sum = side.gaps(tracks);
        for (tracks) |*track| sum += if (track.max == .fixed) track.limit else return null;
        return sum;
    }

    /// How high the area of `item` is where nothing in it, and nothing that is free, has a part
    /// in that.
    fn heightAlone(self: *const Grid, item: *const Item) ?f64 {
        return if (self.isAlone(item, 1)) self.mostOf(item, 1) else null;
    }

    /// Whether how high the area of `item` is goes by what is in its rows: in those of a subgrid also once the grid around has them sized, so that an item stands there as it did when it was measured.
    fn isByContents(self: *const Grid, item: *const Item) bool {
        if (!self.sides[1].fixed) return self.heightAlone(item) == null;
        const it = self.handed(1) orelse return self.heightAlone(item) == null;
        return for (it.tracks[@min(item.first[1], it.tracks.len)..@min(item.last[1], it.tracks.len)]) |*track| {
            if (track.min != .fixed or track.max != .fixed or track.base != track.limit) break true;
        } else false;
    }

    /// Whether nothing in it, and nothing that is free, has a part in how large its area is on side `s`.
    fn isAlone(self: *const Grid, item: *const Item, s: usize) bool {
        return for (self.sides[s].tracks[item.first[s]..item.last[s]]) |*track| {
            if (track.min != .fixed or track.max != .fixed or track.base != track.limit) break false;
        } else true;
    }

    /// 6.6: whether the automatic least size of `item` is that of its contents on side `s`.
    fn hasContentMinimum(self: *const Grid, item: *const Item, s: usize) bool {
        const style = self.ctx.tree.get(item.box).style;
        if (style_mod.scrolls(if (s == 0) style.overflow_x else style.overflow_y)) return false;
        const tracks = self.sides[s].tracks[item.first[s]..item.last[s]];
        var automatic = false;
        for (tracks) |*track| {
            // "If it spans more than one track in that axis, none of those tracks are flexible."
            if (track.max == .flexible and tracks.len > 1) return false;
            automatic = automatic or track.min == .automatic;
        }
        return automatic;
    }

    /// The minimum contribution of `item` (12.5): `outer`, its min-content one, where it has a
    /// size of its own, else what its least size makes it. `around`: its margins, borders and
    /// paddings; `extra`: what `box-sizing` has of those in its sizes.
    fn leastOf(self: *const Grid, item: *const Item, s: usize, outer: f64, around: f64, extra: f64) f64 {
        const style = self.ctx.tree.get(item.box).style;
        const own = if (s == 0) &style.width else &style.height;
        // (No size that a table says makes it narrower than its columns, or lower than its rows. With a ratio `outer` can be what that makes of its other side, and
        // is no least size then.)
        if (style.aspect_ratio <= 0 and (block.isTable(style) or block.holdsTable(self.ctx.tree, item.box))) return outer;
        switch (own.kind) {
            .length => if (!own.has_percent) return outer,
            // (Across its lines a size that is called so is an automatic one, CSS Sizing 3 3.2.)
            .min_content, .max_content, .fit_content => if ((s == 0) != block.crossesLines(style)) return outer,
            else => {},
        }
        const min = if (s == 0) &style.min_width else &style.min_height;
        if (min.kind != .auto) {
            if (block.isNamed(min.*)) return outer;
            return around + @max(0, (style_mod.resolve(style, min.*, null) orelse 0) - extra);
        }
        if (!self.hasContentMinimum(item, s)) return around;
        // "If in a given dimension the grid item spans only grid tracks that have a fixed max
        // track sizing function, then its specified size suggestion and content size suggestion
        // in that dimension ... are further clamped to less than or equal to the stretch fit
        // into the grid area's maximum size in that dimension."
        const most = self.mostOf(item, s) orelse return outer;
        return @min(outer, @max(most, around));
    }

    /// What `item` takes of the columns, whose contents are so wide.
    pub fn takesAcross(self: *const Grid, item: *const Item, outer: block.Intrinsic) Takes {
        return .{ .least = self.leastAcross(item, outer.min, 0), .min = outer.min, .max = outer.max };
    }

    /// The least that `item` takes of the columns, whose contents are `outer` wide at the least, with `shim` beside it for where it stands (`shimColumns`): that is as a margin of it.
    fn leastAcross(self: *const Grid, item: *const Item, outer: f64, shim: f64) f64 {
        const style = self.ctx.tree.get(item.box).style;
        const pad = style_mod.paddings(style, 0);
        const margins = style_mod.margins(style, 0);
        const around = shim + pad[left] + pad[right] + style.border[left] + style.border[right] + (margins[left] orelse 0) + (margins[right] orelse 0);
        return self.leastOf(item, 0, outer + shim, around, style_mod.sizingExtra(style, pad, style.border, true));
    }

    /// How high the item is that was measured last, with its margins.
    fn outerHeight(self: *const Grid, item: *const Item) f64 {
        const margins = style_mod.margins(self.ctx.tree.get(item.box).style, self.areaOf(item, 0));
        return self.ctx.tree.itemOf(item.box).?.measured.height + (margins[top] orelse 0) + (margins[bottom] orelse 0);
    }

    /// What it takes of the rows: it was measured.
    pub fn takesDown(self: *const Grid, item: *Item) Allocator.Error!void {
        const box = self.ctx.tree.get(item.box);
        const style = box.style;
        const width = self.areaOf(item, 0);
        const pad = style_mod.paddings(style, width);
        const margins = style_mod.margins(style, width);
        const outside = (margins[top] orelse 0) + (margins[bottom] orelse 0);
        const measured = &self.ctx.tree.itemOf(item.box).?.measured;
        const along = self.alongRow(item, measured.baseline, measured.height);
        // 12.5 step 1: "Shim baseline-aligned items so their intrinsic size contributions
        // reflect their baseline alignment."
        const outer = if (!isByBaseline(item))
            measured.height + outside
        else if (self.standsByFirst(item))
            item.line - along + measured.height + (margins[bottom] orelse 0)
        else
            item.line + along + (margins[top] orelse 0);
        // (The shim is as a margin of it, whatever its least size is.)
        const around = pad[top] + pad[bottom] + style.border[top] + style.border[bottom] + outer - measured.height;
        const extra = style_mod.sizingExtra(style, pad, style.border, false);
        item.takes[1] = .{ .least = self.leastOf(item, 1, outer, around, extra), .min = outer, .max = outer };
        if (!block.crossesLines(style) or (style.height.kind != .auto and style.height.kind != .fit_content and !style.height.has_percent)) return;
        // One whose lines go down takes as much as these want there, as any does across. (A part of a row that is by what is in it is no height yet: CSS Sizing 3 5.2.1.)
        const lines = try turned.linesOf(self.ctx, item.box) orelse return;
        const beside = outer - measured.height + pad[top] + pad[bottom] + style.border[top] + style.border[bottom];
        // (No size that a table says makes its columns narrower than what is in them.)
        const needs = if (block.holdsTable(self.ctx.tree, item.box)) lines.min else 0;
        const least = beside + @max(needs, style_mod.clamp(style, lines.min, style.min_height, style.max_height, null, extra));
        item.takes[1] = .{ .least = self.leastOf(item, 1, least, around, extra), .min = least, .max = beside + @max(needs, style_mod.clamp(style, lines.max, style.min_height, style.max_height, null, extra)) };
    }

    /// 12.3: the track sizing algorithm, for the tracks of side `s` as `trackOf` has them.
    noinline fn sizeTracks(self: *Grid, s: usize) Allocator.Error!void {
        const side = &self.sides[s];
        const constraint: Constraint = if (s == 0) self.constraint else .none;
        const own = self.items;
        defer self.items = own;
        if (self.lanes) |*lanes| self.items = try lanes.copies(self);
        if (self.has_subgrids) self.items = try self.flattened(s);
        if (side.fixed) {
            const tracks = side.tracks;
            side.sum = if (tracks.len == 0) 0 else tracks[tracks.len - 1].at + tracks[tracks.len - 1].base;
            return;
        }
        if (side.given) try self.tell(s);
        try self.fitContents(s);
        maximize(side, constraint);
        self.expand(s, constraint);
        if (constraint == .none) self.stretch(side);
        side.add();
    }

    /// 12.5: "Resolve Intrinsic Track Sizes".
    ///
    /// DEPARTURE from its steps for a container that is asked how wide its contents are, which
    /// put the items' min-content or max-content contributions, limited, in place of their
    /// minimum ones (docs/deviations.md): Chrome 160 and Firefox 162 take those in both cases. A
    /// container that is as wide as the least of its contents is then no wider than an item in it
    /// that scrolls, or that says `min-width: 0`, may be, as a flex container is; by the text it
    /// is as wide as the longest word in there.
    pub fn fitContents(self: *Grid, s: usize) Allocator.Error!void {
        const side = &self.sides[s];
        var spanning: std.ArrayList(*Item) = .empty;
        var flexing: std.ArrayList(*Item) = .empty;
        // 2. "Size tracks to fit non-spanning items." (`limit` is -1 less than nothing for one
        // that has no item yet.)
        for (side.tracks) |*track| {
            track.growable = false;
            if (track.max != .fixed and track.max != .flexible) track.limit = -inf;
        }
        for (self.items) |*item| {
            if (!self.isAsked(item, s)) continue;
            const tracks = side.tracks[item.first[s]..item.last[s]];
            const is_flexible = for (tracks) |*track| (if (track.max == .flexible) break true) else false;
            if (is_flexible) {
                try flexing.append(self.allocator, item);
                continue;
            }
            if (tracks.len > 1) {
                try spanning.append(self.allocator, item);
                continue;
            }
            const track = &tracks[0];
            const takes = &item.takes[s];
            switch (track.min) {
                .fixed => {},
                .automatic => track.base = @max(track.base, takes.least),
                .min_content => track.base = @max(track.base, takes.min),
                .max_content => track.base = @max(track.base, takes.max),
            }
            switch (track.max) {
                .fixed, .flexible => {},
                .min_content => track.limit = @max(track.limit, takes.min),
                .automatic, .max_content => track.limit = @max(track.limit, @min(takes.max, track.fit)),
            }
        }
        for (side.tracks) |*track| track.limit = if (track.limit == -inf) inf else @max(track.limit, track.base);
        // 3. "Increase sizes to accommodate spanning items crossing content-sized tracks": those
        // of two tracks, then of three, and so on.
        sorting.stable(*Item, spanning.items, s, struct {
            fn lessThan(on: usize, a: *Item, b: *Item) bool {
                return a.span(on) < b.span(on);
            }
        }.lessThan);
        var from: usize = 0;
        while (from < spanning.items.len) {
            var to = from + 1;
            while (to < spanning.items.len and spanning.items[to].span(s) == spanning.items[from].span(s)) to += 1;
            self.accommodate(s, spanning.items[from..to], false);
            from = to;
        }
        // 4. "Increase sizes to accommodate spanning items crossing flexible tracks": all of them
        // together.
        if (flexing.items.len != 0) self.accommodate(s, flexing.items, true);
        // 5. "If any track still has an infinite growth limit ... set its growth limit to its
        // base size."
        for (side.tracks) |*track| if (track.limit == inf) {
            track.limit = track.base;
        };
    }

    /// Which tracks a round is for, and what it makes larger (12.5 step 3).
    const Round = enum {
        /// "For intrinsic minimums", "content-based minimums", "max-content minimums".
        least,
        min_content,
        max_content,
        /// "For intrinsic maximums", "max-content maximums".
        limits,
        max_limits,

        fn isOfLimits(self: Round) bool {
            return self == .limits or self == .max_limits;
        }

        /// "Affected tracks": where the items cross flexible tracks, those alone.
        fn affects(self: Round, track: *const Track, flexible: bool) bool {
            if (flexible and track.max != .flexible) return false;
            return switch (self) {
                .least => track.min != .fixed,
                .min_content => track.min == .min_content or track.min == .max_content,
                .max_content => track.min == .max_content,
                .limits => track.max == .automatic or track.max == .min_content or track.max == .max_content,
                .max_limits => track.max == .automatic or track.max == .max_content,
            };
        }

        fn sizeOf(self: Round, track: *const Track) f64 {
            if (!self.isOfLimits()) return track.base;
            return if (track.limit == inf) track.base else track.limit;
        }

        /// How much an item may add to the track before it is at its limit.
        fn room(self: Round, track: *const Track) f64 {
            const now = self.sizeOf(track) + track.incurred;
            if (!self.isOfLimits()) return @min(track.limit, track.fit) - now;
            // "If the affected size was a growth limit and the track is not marked infinitely
            // growable, then each item-incurred increase will be zero."
            if (track.limit != inf and !track.growable) return 0;
            return track.fit - now;
        }
    };

    /// Step 3, for the `items` of one span; step 4 where they cross flexible tracks.
    fn accommodate(self: *Grid, s: usize, items: []const *Item, flexible: bool) void {
        const side = &self.sides[s];
        for ([_]Round{ .least, .min_content, .max_content }) |round| distribute(side, s, items, round, flexible);
        for (side.tracks) |*track| track.limit = @max(track.limit, track.base);
        for ([_]Round{ .limits, .max_limits }) |round| distribute(side, s, items, round, flexible);
        for (side.tracks) |*track| track.growable = false;
    }

    /// 12.5.1: "To distribute extra space."
    fn distribute(side: *Side, s: usize, items: []const *Item, round: Round, flexible: bool) void {
        // 1. "Maintain separately for each affected track a planned increase."
        for (side.tracks) |*track| track.planned = null;
        for (items) |item| {
            const tracks = side.tracks[item.first[s]..item.last[s]];
            const takes = &item.takes[s];
            // 2.1. "Find the space to distribute."
            var space = switch (round) {
                .least => takes.least,
                .min_content, .limits => takes.min,
                .max_content, .max_limits => takes.max,
            } - side.gaps(tracks);
            var affected = false;
            for (tracks) |*track| {
                track.incurred = 0;
                space -= round.sizeOf(track);
                if (round.affects(track, flexible)) affected = true;
            }
            if (!affected) continue;
            if (space > nothing) {
                if (flexible) spreadByFlex(tracks, space, round) else {
                    // 2.2. "Distribute space up to limits."
                    space = spread(tracks, space, round, .affected);
                    // DEPARTURE from 2.3, "Distribute space to non-affected tracks" up to their limits
                    // before the affected ones go past theirs (docs/deviations.md): Chrome 160 and
                    // Firefox 162 have no such step. An item of 200px over `minmax(10px, 50px)
                    // minmax(auto, 100px)` makes them 50px and 140px, by the text 50px and 100px. So
                    // it is in the browsers that a page was made for.
                    // 2.4. "Distribute space beyond limits."
                    if (space > nothing) _ = spread(tracks, space, round, if (hasBeyond(tracks, round)) .beyond else .all);
                }
            }
            // 2.5. "If the track's item-incurred increase is larger than the track's planned
            // increase set the track's planned increase to that value."
            for (tracks) |*track| {
                if (round.affects(track, flexible)) track.planned = @max(track.planned orelse 0, track.incurred);
            }
        }
        // 3. "Update the tracks' affected sizes."
        for (side.tracks) |*track| {
            const planned = track.planned orelse continue;
            if (!round.isOfLimits()) {
                track.base += planned;
                continue;
            }
            // "Mark any tracks whose growth limit changed from infinite to finite in this step as
            // infinitely growable for the next step."
            if (track.limit == inf) {
                track.growable = round == .limits;
                track.limit = track.base + planned;
            } else track.limit += planned;
        }
    }

    /// Which tracks get something: those that are affected, up to their limits; of them those
    /// that are sized by their contents, beyond those (2.4); or, "if there are no such
    /// tracks, then all affected tracks".
    const Which = enum { affected, beyond, all };

    fn hasBeyond(tracks: []const Track, round: Round) bool {
        for (tracks) |*track| if (isBeyond(track, round)) return true;
        return false;
    }

    /// "Any affected track that happens to also have an intrinsic max track sizing function",
    /// for max-content contributions a max-content one.
    fn isBeyond(track: *const Track, round: Round) bool {
        return round.affects(track, false) and track.max != .fixed and (round != .max_content or track.max != .min_content);
    }

    /// `space` in equal parts to those of `tracks` that are meant, none of them past its limit
    /// before 2.4: what is left.
    fn spread(tracks: []Track, space: f64, round: Round, which: Which) f64 {
        const Room = struct {
            fn of(track: *const Track, on: Round, of_which: Which) f64 {
                return switch (of_which) {
                    .affected => if (on.affects(track, false)) on.room(track) else 0,
                    // DEPARTURE for a fit-content() one, "until it reaches the limit specified as
                    // the fit-content() argument" (docs/deviations.md): in Chrome 160 and Firefox
                    // 162 it is among them however large it is, when its base size grows. A word of
                    // 120px over `fit-content(30px) auto` makes them 60px each, by the text 30px
                    // and 90px. What it is to get stops there in them too.
                    .beyond => if (!isBeyond(track, on)) 0 else if (on.isOfLimits()) track.fit - on.sizeOf(track) - track.incurred else inf,
                    .all => if (on.affects(track, false)) inf else 0,
                };
            }
        };
        var rest = space;
        // (Each round fills one of them at the least, or gives out what is left.)
        for (0..tracks.len + 1) |_| {
            var count: usize = 0;
            for (tracks) |*track| count += @intFromBool(Room.of(track, round, which) > nothing);
            if (count == 0 or rest <= nothing) break;
            const each = rest / @as(f64, @floatFromInt(count));
            for (tracks) |*track| {
                const room = Room.of(track, round, which);
                if (room <= nothing) continue;
                const given = @min(each, room);
                track.incurred += given;
                rest -= given;
            }
        }
        return rest;
    }

    /// Step 4: "if the sum of the flexible sizing functions of all flexible tracks spanned by
    /// the item is greater than or equal to one, distributing space to such tracks according to
    /// the ratios of their flexible sizing functions rather than distributing space equally; and
    /// if the sum is less than one, distributing that proportion of space according to the
    /// ratios of their flexible sizing functions and the rest equally".
    fn spreadByFlex(tracks: []Track, space: f64, round: Round) void {
        var sum: f64 = 0;
        var count: f64 = 0;
        for (tracks) |*track| if (round.affects(track, true)) {
            sum += track.flex;
            count += 1;
        };
        const by_ratio = space * @min(1, sum);
        for (tracks) |*track| if (round.affects(track, true)) {
            track.incurred = (if (sum > 0) by_ratio * track.flex / sum else 0) + (space - by_ratio) / count;
        };
    }

    /// 12.6: "Maximize Tracks".
    fn maximize(side: *Side, constraint: Constraint) void {
        if (constraint == .least) return;
        const whole = side.size orelse {
            for (side.tracks) |*track| track.base = @max(track.base, track.limit);
            return;
        };
        if (constraint == .most) {
            for (side.tracks) |*track| track.base = @max(track.base, track.limit);
            return;
        }
        var free = whole - side.gaps(side.tracks);
        for (side.tracks) |*track| free -= track.base;
        for (0..side.tracks.len + 1) |_| {
            if (free <= nothing) return;
            var count: usize = 0;
            for (side.tracks) |*track| count += @intFromBool(track.limit - track.base > nothing);
            if (count == 0) return;
            const each = free / @as(f64, @floatFromInt(count));
            for (side.tracks) |*track| {
                const given = @min(each, track.limit - track.base);
                if (given <= nothing) continue;
                track.base += given;
                free -= given;
            }
        }
    }

    /// 12.7: "Expand Flexible Tracks".
    fn expand(self: *Grid, s: usize, constraint: Constraint) void {
        const side = &self.sides[s];
        const is_flexible = for (side.tracks) |*track| (if (track.max == .flexible) break true) else false;
        // "If the free space is zero or if sizing the grid container under a min-content
        // constraint: the used flex fraction is zero."
        if (!is_flexible or constraint == .least) return;
        var fraction: f64 = 0;
        if (if (constraint == .none) side.size else null) |whole| {
            fraction = sizeOfFr(side.tracks, whole - side.gaps(side.tracks));
        } else {
            for (side.tracks) |*track| if (track.max == .flexible) {
                fraction = @max(fraction, track.base / @max(1, track.flex));
            };
            for (self.items) |*item| {
                const tracks = side.tracks[item.first[s]..item.last[s]];
                const crosses = for (tracks) |*track| (if (track.max == .flexible) break true) else false;
                if (crosses) fraction = @max(fraction, sizeOfFr(tracks, item.takes[s].max - side.gaps(tracks)));
            }
        }
        for (side.tracks) |*track| if (track.max == .flexible) {
            track.base = @max(track.base, fraction * track.flex);
        };
    }

    /// 12.7.1: "Find the Size of an fr", with `space` to fill.
    fn sizeOfFr(tracks: []Track, space: f64) f64 {
        for (tracks) |*track| track.rigid = track.max != .flexible;
        while (true) {
            var rest = space;
            var sum: f64 = 0;
            for (tracks) |*track| if (track.rigid) {
                rest -= track.base;
            } else {
                sum += track.flex;
            };
            const fr = @max(0, rest / @max(1, sum));
            var again = false;
            for (tracks) |*track| if (!track.rigid and fr * track.flex < track.base - nothing) {
                track.rigid = true;
                again = true;
            };
            if (!again) return fr;
        }
    }

    /// 12.8: "Stretch auto Tracks".
    fn stretch(self: *const Grid, side: *Side) void {
        const own = if (side.axis == .columns) self.style.justify_content else self.style.align_content;
        if (own.position != .normal and own.position != .stretch) return;
        var free = (side.size orelse return) - side.gaps(side.tracks);
        var count: usize = 0;
        for (side.tracks) |*track| {
            free -= track.base;
            count += @intFromBool(track.max == .automatic);
        }
        if (free <= 0 or count == 0) return;
        const each = free / @as(f64, @floatFromInt(count));
        for (side.tracks) |*track| if (track.max == .automatic) {
            track.base += each;
        };
    }

    // ------------------------------------------------------------------
    // 11.5: where the tracks are
    // ------------------------------------------------------------------

    /// `justify-content` or `align-content` puts the tracks in the content box.
    pub fn alignTracks(self: *const Grid, side: *Side) void {
        if (side.fixed) return;
        var own = if (side.axis == .columns) self.style.justify_content else self.style.align_content;
        const is_automatic = own.position == .normal or own.position == .stretch;
        // `flow-start` is where the first item is placed: at the last track of `track-reverse`.
        if (self.definition.track_reverse) if (self.lanes) |*lanes| if (side == &self.sides[lanes.side]) {
            own.position = switch (own.position) {
                .flex_start => .end,
                .flex_end => .start,
                else => |position| position,
            };
        };
        switch (own.position) {
            .left, .right => own.position = if (side.axis == .columns and side == &self.sides[0] and (own.position == .left) == side.far) .end else .start,
            .normal, .stretch, .baseline, .auto => own.position = .start,
            .last_baseline => own.position = .end,
            else => {},
        }
        var count: usize = 0;
        for (side.tracks) |*track| count += @intFromBool(!track.collapsed);
        // The lanes of `fill-reverse` begin at the end of the writing mode's axis, and `start` is that one's.
        const is_reversed = self.definition.fill_reverse and (if (self.lanes) |*lanes| side == &self.sides[lanes.side ^ 1] else false);
        if (is_reversed and is_automatic) own.position = .flex_start;
        // (Where all of them are collapsed there is a line all the same, and it stands as one track
        // of no size would.)
        const free = (side.size orelse side.sum) - side.sum;
        var shared: flex.Shared = .of(own, free, @max(1, count), is_reversed);
        // (What has no room and is `safe` begins where the lanes do, and not at the start of the page's direction, from which nobody could scroll to it.)
        if (is_reversed and own.safe and free < 0) shared.first = 0;
        var at = shared.first;
        var after_one = false;
        for (side.tracks) |*track| {
            if (track.collapsed) {
                track.at = at;
                continue;
            }
            if (after_one) at += side.gap + shared.between;
            track.at = at;
            at += track.base;
            after_one = true;
        }
    }

    /// How large the area of `item` is on side `s`, and where it begins.
    pub fn areaOf(self: *const Grid, item: *const Item, s: usize) f64 {
        const tracks = self.sides[s].tracks;
        const last = &tracks[item.last[s] - 1];
        // (One track is as large as it is, to the last digit, wherever it stands: three cards beside one another are as high as one another.)
        if (item.last[s] == item.first[s] + 1) return @max(0, last.base);
        return @max(0, last.at + last.base - tracks[item.first[s]].at);
    }

    // ------------------------------------------------------------------
    // How high an item is as wide as its columns make it
    // ------------------------------------------------------------------

    /// The border box of `item` on side `s` where it is as large as its area, which is `height`
    /// high where that is known. `asked`: how high its contents are was asked in this layout, or is what its own layout
    /// is to say (`block.isHeldInside`).
    pub fn stretched(self: *const Grid, item: *const Item, s: usize, height: ?f64, asked: enum { no, yes, inside }) f64 {
        const tree = self.ctx.tree;
        const box = tree.get(item.box);
        const style = box.style;
        const width = self.areaOf(item, 0);
        const pad = style_mod.paddings(style, width);
        const margins = style_mod.margins(style, width);
        const border = box.border();
        const extra = [2]f64{ style_mod.sizingExtra(style, pad, border, true), style_mod.sizingExtra(style, pad, border, false) };
        const near: usize = if (s == 0) left else top;
        const frame = pad[near] + pad[near ^ 2] + border[near] + border[near ^ 2];
        const area = if (s == 0) width else height.?;
        var own = @max(0, area - (margins[near] orelse 0) - (margins[near ^ 2] orelse 0) - frame);
        if (self.has_subgrids and subgrid.isOn(tree, item.box, s)) return frame + own;
        // (One whose least size is `stretch` is no less, whatever the largest one is: CSS Sizing 4 4.2, CSS 2 10.4.)
        if ((if (s == 0) style.min_width.kind else style.min_height.kind) == .stretch) return frame + own;
        // The limits of its other size are those of this one too, by its aspect ratio; but not
        // of one that says `stretch`, which "can distort the aspect ratio of an item with a
        // preferred aspect ratio" (6.2), nor of a height that is its area's. (Chrome 160 the
        // same; Firefox 162 and Safari 27.3 hold a stretched width by them, Safari a height too.)
        if (item.fill[s] == .normal and self.isAlongItsLines(item, s)) own = block.heldByRatio(style, own, s == 0, if (s == 0) height else width, extra[0], extra[1]);
        if (s == 0) {
            // (A table is no narrower than its columns need where it is as high as it will be, and sees to that itself.)
            const sizes: ?block.Intrinsic = if (box.replaced != .no or !block.isHeldByContents(style) or (asked == .yes and !block.isNamed(style.min_width) and !block.isNamed(style.max_width))) null else item.contents;
            return frame + block.within(style, own, area, extra[0], sizes, own);
        }
        // (What is in it is laid out in what the limit that is known before them, and not of them, lets it be: GitHub #2352.)
        if (asked == .inside) return frame + block.withinHeight(style, own, area, extra[1], null);
        const contents = tree.itemOf(item.box).?.measured.contents;
        const itself: ?f64 = if (asked == .yes and block.isHeldHigh(style) and !std.math.isNan(contents)) contents else null;
        return frame + block.withinHeight(style, own, area, extra[1], itself);
    }

    /// Whether `item` has to be laid out for how high it is: it was not asked before
    /// (`flex.wasMeasured`). One that is aligned by its baseline is laid out for good: only
    /// that says where the baseline is.
    fn toMeasure(self: *Grid, item: *Item) Allocator.Error!bool {
        const by_baseline = isByBaseline(item) or self.mayLend(item);
        // (One that is as high as its area, as far as its contents let it be, says how high those
        // are first.)
        const is_held = item.fill[1] != .never and block.isHeldHigh(self.ctx.tree.get(item.box).style);
        const height = if (if (self.lanes) |*lanes| lanes.side == 0 else false) (if (self.lanes.?.has_size) self.sides[1].size else null) else if (by_baseline and !is_held) self.heightAlone(item) else null;
        const width = if (self.fills(item, 0, height != null)) self.stretched(item, 0, height, .no) else nan;
        self.offer = .{ .width = self.areaOf(item, 0), .height = height, .quirk_height = height, .baseline = self.baselineAsked(item) };
        var tracks: u64 = 0;
        if (self.has_subgrids) {
            try self.handPlaces(item, 0);
            self.forgetPlaces(item, 1);
            tracks = self.ctx.tree.subgridNumber(item.box);
        }
        const record = self.ctx.tree.itemOf(item.box).?;
        const question: box_tree.Item.Measure = .{
            .available_width = self.offer.width,
            .available_height = height orelse nan,
            .given_width = width,
            .asked = self.offer.baseline,
            .placed = by_baseline,
            .tracks = tracks,
        };
        if (self.hasSaid(item, &question)) return false;
        if (self.step == .down_again or self.constraint != .none) record.measured_before = true;
        record.offered = .{ .width = width, .definite = height != null, .tracks = tracks };
        if (height) |high| if (self.fills(item, 1, true)) {
            // (What its record says of its contents may be of an earlier layout. `give` holds it to them once they are known.)
            record.offered.height = self.stretched(item, 1, high, .no);
        };
        self.current = item;
        self.asked_for = .height;
        self.measured_width = width;
        self.measuring = self.ctx.measuring;
        self.ctx.measuring = !by_baseline;
        return true;
    }

    /// Whether `item` answered what `question` asks. What a subgrid told the tracks around it is what it said last (`Inside.told`), and no answer from before that is kept with it.
    fn hasSaid(self: *const Grid, item: *const Item, question: *const box_tree.Item.Measure) bool {
        const tree = self.ctx.tree;
        if (question.tracks == 0 and !(self.has_subgrids and subgrid.isOn(tree, item.box, 1))) return flex.wasMeasured(tree, item.box, question);
        const record = tree.itemOf(item.box).?;
        return record.measure_holds and record.measured.isOf(question);
    }

    fn isByBaseline(item: *const Item) bool {
        return item.place[1] == .first_baseline or item.place[1] == .last_baseline;
    }

    /// (One whose lines go down has none in its row: they are beside those of its column.)
    pub fn baselineAsked(self: *const Grid, item: *const Item) box_tree.AskedBaseline {
        return switch (item.place[if (block.crossesLines(self.ctx.tree.get(item.box).style)) 0 else 1]) {
            .first_baseline => .first,
            .last_baseline => .last,
            else => self.asked,
        };
    }

    /// Whether `item`, which stands by a baseline in its row, shares that with those that stand by their first lines. One whose lines come the other way
    /// (`vertical-lr` in `vertical-rl`) has its first line where they have their last ones ("compatible baseline alignment preferences", CSS Align 3 9.2).
    fn standsByFirst(self: *const Grid, item: *const Item) bool {
        return (item.place[1] == .first_baseline) != self.comesOtherWay(item);
    }

    /// The same of `item` in its column, whose first side is that of the container's direction. Its own is the one where its first line is. (And on a page's vertical side it is
    /// the upper one, whatever the direction is, for one whose lines run along the column's: Chrome 160 and Firefox 162.)
    fn beginsAtTheEnd(self: *const Grid, item: *const Item) bool {
        const turn: Turn = .of(self.ctx.tree.get(item.box).style.writing_mode);
        const far = self.sides[0].far;
        return if (turn.crosses) turn.from_right != far else far and self.ctx.tree.spaceOf(self.index).crosses;
    }

    fn comesOtherWay(self: *const Grid, item: *const Item) bool {
        const turn: Turn = .of(self.ctx.tree.get(item.box).style.writing_mode);
        return !turn.crosses and turn.from_below;
    }

    /// How far below its upper edge the line of `item` is that it stands by in its row, where it is `height` high: `own`, its baseline (`Tree.baselineOf`), or what is made of its edges.
    fn alongRow(self: *const Grid, item: *const Item, own: f64, height: f64) f64 {
        const tree = self.ctx.tree;
        if (self.comesOtherWay(item)) return block.standOf(tree, self.index, item.box, .down, own, height).at;
        return flex.alongLine(tree.get(item.box).style, own, block.edgeBaseline(tree, self.index, height));
    }

    /// Those that share a row, by their first line or by their last one, share the baseline
    /// that is the farthest from the edge of the row (11.6): as they were measured, or as
    /// they are once each is `placed`.
    fn shareBaselines(self: *Grid, placed: bool) Allocator.Error!void {
        const tree = self.ctx.tree;
        const rows = self.sides[1].tracks.len;
        var most: [2][]f64 = .{ &.{}, &.{} };
        for (self.items) |*item| {
            const is_lender = !isByBaseline(item);
            if (is_lender and !(self.by_line and self.lends(item))) continue;
            const box = tree.get(item.box);
            const style = box.style;
            const measured = &tree.itemOf(item.box).?.measured;
            const height = if (placed) box.height else measured.height;
            const baseline = if (placed) tree.baselineOf(item.box) else measured.baseline;
            const group = @intFromBool(!is_lender and !self.standsByFirst(item));
            // "If a box's size on the axis depends on the size of an intrinsically-sized track ...
            // such an item does not participate in baseline alignment, and instead uses its
            // fallback alignment": so it is where its edge is what it would stand by, in Chrome and
            // Firefox. One with a line in it does. (That is a `safe` one: CSS Align 3 9.3.)
            if (!is_lender and (style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent) and
                (block.crossesLines(style) or std.math.isNan(baseline)) and self.isByContents(item))
            {
                item.place[1] = if (group == 0) .start else .end;
                item.safe[1] = true;
                continue;
            }
            const margins = style_mod.margins(style, self.areaOf(item, 0));
            const along = self.alongRow(item, baseline, height);
            const own = if (group == 0) (margins[top] orelse 0) + along else height - along + (margins[bottom] orelse 0);
            if (most[group].len == 0) {
                most[group] = try self.allocator.alloc(f64, rows);
                @memset(most[group], -inf);
            }
            const shared = &most[group][if (group == 0) item.first[1] else item.last[1] - 1];
            shared.* = @max(shared.*, own);
            item.from = own;
        }
        // (9: "the grid items of the subgrid participate" in it, with those of the grid around.)
        if (self.has_subgrids) for (self.items) |*item| {
            if (!subgrid.isOn(tree, item.box, 1)) continue;
            const its = subgrid.Inside.of(tree, item.box).handed(tree, 1) orelse continue;
            for (its.told) |*told| if (told.by != .nothing and told.last <= item.span(1)) try self.share(&most, @intFromBool(told.by == .last), item.first[1] + if (told.by == .first) told.first else told.last - 1, told.line);
        };
        if (self.sides[1].given) if (self.handed(1)) |it| if (it.known and it.lines.len == rows) for (it.lines, 0..) |line, row| for (line, 0..) |from, group| {
            if (from > -inf) try self.share(&most, group, row, from);
        };
        if (!placed) self.shared = most;
        for (self.items) |*item| if (isByBaseline(item)) {
            item.line = if (self.standsByFirst(item)) most[0][item.first[1]] else most[1][item.last[1] - 1];
        };
    }

    fn share(self: *Grid, most: *[2][]f64, group: usize, row: usize, from: f64) Allocator.Error!void {
        if (most[group].len == 0) {
            most[group] = try self.allocator.alloc(f64, self.sides[1].tracks.len);
            @memset(most[group], -inf);
        }
        if (row < most[group].len) most[group][row] = @max(most[group][row], from);
    }

    /// Every item that has to be is measured: the rows are sized, and the container is as
    /// high as they are.
    noinline fn rowsAsked(self: *Grid) Allocator.Error!void {
        const side = &self.sides[1];
        if (self.step == .down_again) {
            // 12.1 step 4. How high the container is, was said with the rows before.
            self.remake(1);
            try self.shareBaselines(false);
            try self.sizeRows();
            self.alignTracks(side);
            self.step = .place;
            return;
        }
        if (self.lanes) |*lanes| if (lanes.side == 1 and lanes.counts) try lanes.recount(self);
        try self.shareBaselines(false);
        try self.sizeRows();
        // An empty editing host has a line of its own (LayoutStyle.line_if_empty).
        if (self.items.len == 0 and self.style.line_if_empty) side.sum = @max(side.sum, style_mod.lineHeight(self.style, block.fontOf(self.style)));
        const contents = side.sum;
        const used = if (self.constraint == .none) self.level.usedHeight(self.ctx, self.index, self.available, contents) else side.size orelse self.held(contents);
        self.used = used;
        if (self.constraint == .none) {
            const ctx = self.ctx;
            self.level.flow = .{ .end = contents, .trailing = .{}, .collapses_through = false, .baseline = null };
            self.level.content_height = contents;
            if (ctx.measuring and self.items.len != 0) {
                ctx.unfinished += 1;
                // It has one, wherever that is (block.Midway.finish asks for a list item).
                self.level.flow.baseline = 0;
                self.step = .done;
                return;
            }
        }
        if (!self.depends) {
            self.step = .place;
            return self.fitRows();
        }
        // (With the rows as they are now: a percentage of the height that they make is none yet.)
        self.step = .across_again;
        self.alignTracks(side);
    }

    fn sizeRows(self: *Grid) Allocator.Error!void {
        if (self.lanes) |*lanes| if (lanes.side == 0) return lanes.wholeHeight(self);
        for (self.items) |*item| if (self.asksDown(item)) try self.takesDown(item);
        try self.sizeTracks(1);
    }

    /// The rows fill the container, as high as they made it or as its least or its largest
    /// height does. A percentage is of that (7.2.1), an `fr` is a part of it (12.7 "redo this
    /// step ... when it's sized to its min-width/height"; Chrome and Firefox find it anew in any
    /// case, and give out no more than there is where a factor is less than 1), and `auto` rows
    /// are stretched to it where they leave some of it (12.8). Rows that a largest height cuts
    /// stay as they are.
    fn fitRows(self: *Grid) Allocator.Error!void {
        const side = &self.sides[1];
        if (side.size == null) {
            side.size = self.used;
            const is_flexible = for (side.tracks) |*track| (if (track.max == .flexible) break true) else false;
            if (if (self.lanes) |*lanes| lanes.side == 0 else false) {
                // (The items are where they are: a gap in percent is none of what they come to.)
            } else if (side.of_size or is_flexible) {
                self.remake(1);
                try self.sizeRows();
            } else if (self.used > side.sum) {
                self.stretch(side);
                side.add();
            }
        } else if (self.constraint == .none and self.used > side.size.?) {
            // (By its aspect ratio it is lower than what is in it, and as high as that: CSS Sizing 4 5.1.1.)
            side.size = self.used;
        }
        self.alignTracks(side);
        if (self.lanes) |*lanes| {
            if (lanes.side == 0) return lanes.settle(self);
            lanes.restart();
            self.step = .along;
        }
    }

    /// `item`, which may be anywhere in the lanes, has its place: where it is a subgrid its tracks are those that it is in now.
    fn handChosen(self: *Grid, item: *const Item) Allocator.Error!void {
        if (!self.has_subgrids or !item.is_free) return;
        const s = self.lanes.?.side;
        const tree = self.ctx.tree;
        const own: subgrid.Inside = .of(tree, item.box);
        if (subgrid.isOn(tree, item.box, s)) try self.handSide(item, &(try tree.subgridOf(self.ctx.allocator, own.box)).sides[own.side(s)], s);
    }

    /// 4.4: an item in rows is as wide as it is in those that it has its place in: whether it has to be laid out there to say so, for that is of how high they are.
    fn toMeasureInRow(self: *Grid, item: *Item) Allocator.Error!bool {
        const box = self.ctx.tree.get(item.box);
        const style = box.style;
        const record = self.ctx.tree.itemOf(item.box).?;
        const by_height = by_height: {
            if (record.widths_by_height or self.has_subgrids and subgrid.isOn(self.ctx.tree, item.box, 1)) break :by_height true;
            if (box.replaced == .no and style.aspect_ratio <= 0) break :by_height false;
            break :by_height item.fill[1] != .never or style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent;
        };
        if (!by_height) return false;
        try self.handChosen(item);
        item.behind = 0;
        try self.give(item);
        const question: box_tree.Item.Measure = .{
            .available_width = self.offer.width,
            .available_height = self.offer.height orelse nan,
            .given_width = record.offered.width,
            .asked = self.offer.baseline,
            .placed = false,
            .tracks = record.offered.tracks,
        };
        if (self.hasSaid(item, &question)) return false;
        record.measured_before = true;
        self.current = item;
        self.asked_for = .height;
        self.measured_width = record.offered.width;
        self.measuring = self.ctx.measuring;
        self.ctx.measuring = true;
        return true;
    }

    /// How wide the item is that was measured last, with its margins.
    fn outerWidth(self: *const Grid, item: *const Item) f64 {
        const margins = style_mod.margins(self.ctx.tree.get(item.box).style, self.sides[0].size orelse 0);
        return self.ctx.tree.itemOf(item.box).?.measured.width + (margins[right] orelse 0) + (margins[left] orelse 0);
    }

    /// `height`, of the contents of a container that is asked how wide those are, held by its
    /// own least and largest height.
    fn held(self: *const Grid, height: f64) f64 {
        const box = self.ctx.tree.get(self.index);
        const style = self.style;
        return style_mod.clamp(style, height, style.min_height, style.max_height, null, style_mod.sizingExtra(style, style_mod.paddings(style, 0), box.border(), false));
    }

    // ------------------------------------------------------------------
    // 11: each item in its area
    // ------------------------------------------------------------------

    noinline fn give(self: *Grid, item: *const Item) Allocator.Error!void {
        const record = self.ctx.tree.itemOf(item.box).?;
        if (self.has_subgrids) for (0..2) |s| try self.handPlaces(item, s);
        defer if (self.has_subgrids) {
            record.offered.tracks = self.ctx.tree.subgridNumber(item.box);
        };
        if (self.lanes) |*lanes| return lanes.give(self, item, record);
        const height = self.areaOf(item, 1);
        record.offered = .{
            .width = if (self.fills(item, 0, true)) self.stretched(item, 0, height, .yes) else nan,
            .definite = true,
        };
        if (self.fills(item, 1, true)) self.offerHeight(item, record, height);
        self.offer = .{ .width = self.areaOf(item, 0), .height = height, .quirk_height = height, .baseline = self.baselineAsked(item) };
    }

    /// `item` is as high as its area, `height`, as far as its limits let it be.
    pub fn offerHeight(self: *const Grid, item: *const Item, record: *box_tree.Item, height: f64) void {
        record.offered.held = block.isHeldInside(self.ctx.tree, item.box);
        record.offered.height = self.stretched(item, 1, height, if (record.offered.held) .inside else .yes);
    }

    /// `item`, laid out, has its place in its area.
    noinline fn stand(self: *Grid, item: *const Item) void {
        const tree = self.ctx.tree;
        const box = tree.get(item.box);
        const found = style_mod.margins(box.style, self.areaOf(item, 0));
        var margin: [4]f64 = undefined;
        for (found, &margin) |own, *used| used.* = own orelse 0;
        for ([_]*f64{ &box.x, &box.y }, [_]f64{ box.width, box.height }, 0..) |to, own, s| {
            const side = &self.sides[s];
            const near: usize = if (s == 0) left else top;
            const start = if (side.far) near ^ 2 else near;
            const is_along = if (self.lanes) |*lanes| lanes.side != s else false;
            const area = if (is_along) item.long + item.behind else self.areaOf(item, s);
            const at = side.tracks[item.first[s]].at + if (is_along) item.at else 0;
            if (item.place[s] == .first_baseline or item.place[s] == .last_baseline) continue;
            const free = area - own - margin[near] - margin[near ^ 2];
            var offset: f64 = 0;
            if (item.auto[near] or item.auto[near ^ 2]) {
                // 11.2: "auto margins in either axis absorb positive free space prior to alignment".
                const both = item.auto[near] and item.auto[near ^ 2];
                if (free > 0) for ([_]usize{ near, near ^ 2 }) |edge| if (item.auto[edge]) {
                    margin[edge] = if (both) free / 2 else free;
                };
            } else offset = switch (item.place[s]) {
                .middle => if (item.safe[s] and free < 0) 0 else free / 2,
                .end => if (item.safe[s] and free < 0) 0 else free,
                else => 0,
            };
            const from_start = at + offset + margin[start];
            to.* = if (side.far) side.size.? - from_start - own else from_start;
        }
        box.margin = margin;
        tree.itemOf(item.box).?.widths_moved = false;
        if (!isByBaseline(item)) self.end = @max(self.end, box.y + box.height + margin[bottom]);
    }

    /// Those that are aligned by a baseline, once all of them have their heights: one that is of
    /// the height of its row has its last line farther from its end now than when the row was
    /// sized.
    fn standByBaselines(self: *Grid) Allocator.Error!void {
        try self.standAcrossByBaselines();
        const side = &self.sides[1];
        if (for (self.items) |*item| (if (isByBaseline(item)) break false) else true) return;
        try self.shareBaselines(true);
        for (self.items) |*item| if (isByBaseline(item)) {
            const box = self.ctx.tree.get(item.box);
            const area = self.areaOf(item, 1);
            const at = side.tracks[item.first[1]].at;
            const along = self.alongRow(item, self.ctx.tree.baselineOf(item.box), box.height);
            const from_top = if (side.far) side.size.? - at - area else at;
            box.y = from_top + if (self.standsByFirst(item)) item.line - along else area - item.line - along;
            self.end = @max(self.end, box.y + box.height + box.margin[bottom]);
        };
    }

    fn isByBaselineAcross(item: *const Item) bool {
        return item.place[0] == .first_baseline or item.place[0] == .last_baseline;
    }

    /// The baseline of `item`, which is `width` wide, on the side of the columns: how far it is from the edge of its area that it stands by, with its margin
    /// there, and whether that is the one at the start. `own`: `Tree.baselineOf`.
    const AcrossLine = struct { from: f64, by_first: bool, from_left: bool };

    fn acrossLineOf(self: *const Grid, item: *const Item, width: f64, own: f64, margins: *const [4]f64) AcrossLine {
        const place = block.standOf(self.ctx.tree, self.index, item.box, .across, own, width);
        const by_first = (item.place[0] == .first_baseline) != self.beginsAtTheEnd(item);
        const from_left = by_first != self.sides[0].far;
        return .{ .from = if (from_left) margins[left] + place.at else margins[right] + width - place.at, .by_first = by_first, .from_left = from_left };
    }

    /// Those of a column that stand by a baseline share the one that is the farthest from the edge that it is counted from (11.6), and take more of the column by as much as that moves
    /// them (12.5 step 1), at the least and at the most.
    fn shimColumns(self: *Grid) Allocator.Error!void {
        for (self.items) |*item| item.takes[0] = item.own;
        if (for (self.items) |*item| (if (isByBaselineAcross(item)) break false) else true) return;
        const tree = self.ctx.tree;
        // (Those with lines down the column were asked how wide they are by their contents, if at all: where the line is when they are as wide as they will be nobody knows yet.)
        for (self.items) |*item| if (isByBaselineAcross(item) and block.crossesLines(tree.get(item.box).style) and tree.turnedIn(item.box) != box_tree.none) {
            const box = tree.get(item.box);
            const margin = style_mod.margins(box.style, 0);
            const pad = style_mod.paddings(box.style, 0);
            const border = box.border();
            const around = (margin[left] orelse 0) + (margin[right] orelse 0) + border[left] + border[right] + pad[left] + pad[right];
            // (In the height that it was asked in for that.)
            const known = self.ctx.known;
            defer self.ctx.known = known;
            const height = item.asked_in orelse self.mostOf(item, 1);
            self.ctx.known = .{ .box = self.index, .width = self.sides[0].size, .height = height, .quirk_height = height };
            // (Where a line is, is of the height, and says nothing of the width: `isByHeight` is of that.)
            const by_height = tree.itemOf(item.box).?.widths_by_height;
            defer tree.itemOf(item.box).?.widths_by_height = by_height;
            _ = try turned.widths(self.ctx, item.box, .{ .baseline = self.baselineAsked(item), .width = @max(0, item.own.max - around) });
        };
        const most = try self.allocator.alloc([2]f64, self.sides[0].tracks.len);
        for ([_]bool{ false, true }) |is_most| {
            @memset(most, @splat(-inf));
            for ([_]bool{ true, false }) |is_asked| for (self.items) |*item| if (isByBaselineAcross(item)) {
                const style = tree.get(item.box).style;
                const own = tree.askedBaselineOf(item.box);
                // (As for rows: `shareBaselines`.)
                if (std.math.isNan(own) and (style.width.has_percent or style.min_width.has_percent or style.max_width.has_percent) and !self.isAlone(item, 0)) {
                    item.place[0] = if ((item.place[0] == .first_baseline) != self.beginsAtTheEnd(item)) .start else .end;
                    item.safe[0] = true;
                    continue;
                }
                const found = style_mod.margins(style, 0);
                const margins: [4]f64 = .{ found[top] orelse 0, found[right] orelse 0, found[bottom] orelse 0, found[left] orelse 0 };
                const outer = if (is_most) item.own.max else item.own.min;
                const line = self.acrossLineOf(item, outer - margins[left] - margins[right], own, &margins);
                const shared = &most[if (line.by_first) item.first[0] else item.last[0] - 1][@intFromBool(line.by_first)];
                if (is_asked) {
                    shared.* = @max(shared.*, line.from);
                    continue;
                }
                const more = shared.* - line.from;
                if (is_most) item.takes[0].max += more else {
                    item.takes[0].min += more;
                    item.takes[0].least = self.leastAcross(item, item.own.min, more);
                }
            };
        }
    }

    /// ... and stand there, once each is as wide as it is.
    noinline fn standAcrossByBaselines(self: *Grid) Allocator.Error!void {
        if (for (self.items) |*item| (if (isByBaselineAcross(item)) break false) else true) return;
        const tree = self.ctx.tree;
        const side = &self.sides[0];
        const most = try self.allocator.alloc([2]f64, side.tracks.len);
        @memset(most, @splat(-inf));
        for ([_]bool{ true, false }) |is_asked| for (self.items) |*item| if (isByBaselineAcross(item)) {
            const box = tree.get(item.box);
            const line = self.acrossLineOf(item, box.width, tree.baselineOf(item.box), &box.margin);
            const shared = &most[if (line.by_first) item.first[0] else item.last[0] - 1][@intFromBool(line.by_first)];
            if (is_asked) {
                shared.* = @max(shared.*, line.from);
                continue;
            }
            const area = self.areaOf(item, 0);
            const at = side.tracks[item.first[0]].at;
            const from_left = if (side.far) side.size.? - at - area else at;
            const moved = shared.* - line.from;
            box.x = if (line.from_left) from_left + box.margin[left] + moved else from_left + area - box.margin[right] - moved - box.width;
        };
    }

    /// The container's own baseline, and the places of the children that are absolutely
    /// positioned.
    noinline fn finish(self: *Grid) Allocator.Error!void {
        const level = self.level;
        // 5.3: "the edges of the grid" are in what is scrolled to.
        const rows = &self.sides[1];
        for (rows.tracks) |*track| self.end = @max(self.end, if (rows.far) rows.size.? - track.at else track.at + track.base);
        level.content_height = self.end;
        if (self.items.len != 0) level.flow.baseline = self.ownBaseline();
        if (isSubgrid(self.ctx.tree.get(self.index))) if (self.ctx.tree.itemOf(self.index)) |record| {
            record.lends_line = for (self.items) |*item| {
                if (item.first[1] == 0 and (item.place[1] == .first_baseline or self.lends(item))) break true;
            } else false;
        };
        try self.keepLines();
        try self.standPositioned();
    }

    /// 11.6: of the first row that has something in it, or the last one for who asks for that:
    /// the baseline that items share there, else that of its first item in grid order.
    fn ownBaseline(self: *const Grid) f64 {
        const tree = self.ctx.tree;
        const first = self.asked == .first;
        if (self.lanes) |*lanes| if (lanes.side == 0) if (lanes.baseline(self, first)) |own| return own;
        const rows = self.sides[1];
        // (The one at the top is the first in a page's direction, whatever comes first in it.)
        const from_top = first != rows.far;
        var row: ?u32 = null;
        for (self.items) |*item| {
            const own = if (from_top) item.first[1] else item.last[1] - 1;
            row = if (row) |found| (if (from_top) @min(found, own) else @max(found, own)) else own;
        }
        var chosen: ?*const Item = null;
        for ([_]Place{ if (first) .first_baseline else .last_baseline, if (first) .last_baseline else .first_baseline }) |shared| {
            for (self.items) |*item| {
                const own = if (shared == .first_baseline) item.first[1] else item.last[1] - 1;
                if ((isByBaseline(item) and self.standsByFirst(item) == (shared == .first_baseline) or shared == .first_baseline and self.lends(item)) and own == row.? and chosen == null) chosen = item;
            }
        }
        if (chosen == null) for (self.items) |*item| {
            if ((if (from_top) item.first[1] else item.last[1] - 1) != row.?) continue;
            const before = chosen orelse {
                chosen = item;
                continue;
            };
            if (if (first) item.first[0] < before.first[0] else item.last[0] > before.last[0]) chosen = item;
        };
        const box = tree.get(chosen.?.box);
        return box.y + self.alongRow(chosen.?, tree.baselineOf(chosen.?.box), box.height);
    }

    /// 10.2: where a positioned child without insets stands is asked when it is placed
    /// (block.zig `standsIn`): in the content box, or in the area that its placement names.
    fn standPositioned(self: *const Grid) Allocator.Error!void {
        const tree = self.ctx.tree;
        var it = tree.children(self.index);
        while (it.next()) |child| {
            if (!tree.get(child).out_of_flow.isPositioned()) continue;
            try block.recordStatic(self.ctx, child, .{ .origin_box = self.index, .x = 0, .y = 0, .aligns = true, .width = self.sides[0].size.? });
        }
    }

    /// Where its lines are (`Kept`).
    fn keepLines(self: *const Grid) Allocator.Error!void {
        const tree = self.ctx.tree;
        const allocator = self.ctx.allocator;
        const has_names = tree.get(self.index).holdsPositioned();
        var kept: Kept = .{ .sides = undefined };
        var count: usize = 0;
        errdefer {
            for (kept.sides[0..count]) |*side| {
                allocator.free(side.names.named);
                allocator.free(side.tracks);
                allocator.free(side.collapsed);
            }
            allocator.free(kept.cells);
        }
        if (self.style.has_rules) {
            const cells = try allocator.alloc(gaps_mod.Cell, self.items.len);
            for (cells, self.items) |*to, *item| to.* = .{ .box = item.box, .first = item.first, .last = item.last, .at = item.at, .to = item.at + @max(0, item.long) };
            kept.cells = cells;
            if (self.lanes == null) for (cells, self.items) |*to, *item| {
                const box = tree.get(item.box);
                const rows = &self.sides[1];
                const high = self.areaOf(item, 1);
                const from = rows.tracks[item.first[1]].at;
                to.at = box.y - if (rows.far) rows.size.? - from - high else from;
                to.to = high - to.at - box.height;
            };
            if (self.lanes) |*lanes| {
                kept.lanes = lanes.side;
                kept.gap = self.sides[lanes.side ^ 1].gap;
                kept.length = self.sides[lanes.side ^ 1].size orelse 0;
                kept.reversed = lanes.reversed;
            }
        }
        for (&self.sides, &kept.sides) |*side, *to| {
            const tracks = try allocator.alloc([2]f64, side.tracks.len);
            errdefer allocator.free(tracks);
            for (side.tracks, tracks) |*track, *place| {
                place.* = .{ track.at, track.at + track.base };
                if (side.far) for (place) |*edge| {
                    edge.* = side.size.? - edge.*;
                };
            }
            to.* = .{
                .axis = side.axis,
                .far = side.far,
                .first = -@as(i32, @intCast(side.before)),
                .times = side.times,
                .tracks = tracks,
                .only = if (side.far) side.size orelse 0 else 0,
                .collapsed = collapsed: {
                    if (!self.style.has_rules) break :collapsed &.{};
                    const all = try allocator.alloc(bool, side.tracks.len);
                    for (all, side.tracks) |*is, *track| is.* = track.collapsed;
                    break :collapsed all;
                },
                .names = .{ .explicit = side.names.explicit, .named = try allocator.dupe(Names.Named, if (has_names) side.names.named else &.{}) },
            };
            count += 1;
        }
        try tree.keepGridLines(allocator, self.index, kept);
    }
};
