//! Where the columns of a multi-column container end (CSS Fragmentation 3 3 and 4; columns.zig).
//!
//! What is in the container is a list of units, one below the other (column_units.zig). A column takes as many of these as it has room for, and the next one
//! goes on with the rest (`Walk`). What stands beside them is a list of its own, which begins where it is met and goes on in as many columns as it takes.
//!
//! A column that has no room for the next unit ends at the best place in it (`units.Appeal`), and of two that are as good at the last one: that may be long
//! before the unit, and what was put in the column after it goes to the next one. So do it Blink (block_fragmentation_utils: CalculateBreakAppealBefore,
//! MovePastBreakpoint, UpdateEarlyBreakAtBlockChild; the lines in BlockLayoutAlgorithm::BreakBeforeChildIfNeeded), which lays the column out again with an
//! "early break", and WebKit in part (RenderBlockFlow::adjustLinePositionForPagination). Gecko breaks where the room ends, and moves the line, or the box
//! that it is in, for `orphans` and `avoid` alone. Read for this, and nothing taken: here the places are known beforehand, and a column is filled in one
//! walk over the list.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const platform = @import("platform");
const units_mod = @import("column_units.zig");
const columns = @import("columns.zig");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const style_mod = @import("style.zig");

const Allocator = std.mem.Allocator;
const Appeal = units_mod.Appeal;
const List = units_mod.List;
const Place = units_mod.Place;
const Unit = units_mod.Unit;
const no_unit = units_mod.no_unit;
const tiny = units_mod.tiny;

const top = style_mod.top;
const bottom = style_mod.bottom;

const inf = std.math.inf(f64);

/// The last one goes on without an end: a page can ask for as many as it is high.
const most_columns = 10_000;

/// The unit before which a column ends. `is_early`: it is above all that had no room, and was the best place. (Blink lays the column out again for that, with the
/// break where it is to be, and holds it for as good as any then: no column is made higher for it.)
const Choice = struct { unit: u32, appeal: Appeal, is_early: bool = false };

/// Fills the columns of a row with the units of a list, and knows where each of them stands.
pub const Runner = struct {
    list: *List,
    /// Where each unit begins and ends.
    places: []Place,
    ends: []Place,
    /// The last column that anything beside the flow of a box is in that is in the box, as a place
    /// at its top; and where the last of the floats ends that it holds (`.begin`).
    far: []Place,
    lows: []Place,
    /// How much of a box's own height is in the rows of columns above this one (`.begin`).
    taken: []f64,
    /// For how many units there is room in these.
    capacity: usize,
    /// The columns' own height; none has an end while the contents are measured.
    height: f64 = inf,
    /// Of a container that is in columns of another: how high its own are in the first of those that they are in, in the next one and so on, `per_fold` of
    /// them in each.
    folds: []const f64 = &.{},
    per_fold: u32 = 1,
    /// What is in the containers in its columns (`List.inner`).
    inner: []columns.Filling = &.{},
    row: u32 = 0,
    /// Whether the columns of the row begin with a line that is trimmed, and end with one: not those below a box across, or above one (Firefox 162).
    trims: box_tree.Trims = .{},
    measuring: bool = false,
    /// The highest of what is not to be parted.
    tallest: f64 = 0,
    /// How far down each column is filled, as far as nothing has ended one yet; how many have
    /// something in them.
    filled: std.ArrayList(f64) = .empty,
    used: u32 = 1,
    /// What each lacked for what did not fit in it, and whether it ended where it should not.
    tallies: std.ArrayList(Tally) = .empty,
    /// The same of all of them for the positioned boxes, which are put in the columns when these are filled: no break in one is a wrong one, but what sticks
    /// out of a column asks for a higher one, or a menu in a short list would be cut in two. (So do Chrome 160, Firefox 162 and Safari 27.3 have it.)
    placed: Tally = .{},
    is_placing: bool = false,
    /// The last column that these make fuller: while the contents are measured the one that each begins in.
    fills_to: u32 = std.math.maxInt(u32),
    /// How often a unit was looked at for the container around all others, whose columns are not tried again without an end (`isSpent`).
    work: *u64 = undefined,
    /// How often a unit was looked at, and how often one may be before each is taken where it is: a
    /// row that is moved for what is in it, or behind it, is filled again, and so is each in that.
    steps: usize = 0,
    most_steps: usize = 0,
    /// The units that stick out of a column, and how many of them there were when each box began (`.begin`); and room to add up in, for as many columns as
    /// have one (`takenOf`).
    stuck: std.ArrayList(u32) = .empty,
    stuck_from: []u32,
    beyond: std.ArrayList(f64) = .empty,
    /// In which column each box ends that says how high it is and has its borders in each (`knowsEnd`).
    ends_in: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    /// The first column that goes on without an end, for what is in a box that ends in it and clips the rest.
    endless: u32 = most_columns,
    /// Of a container in a column of another one: how high the columns may be in the next one of that, for what has no room at the top of one here (`Walk.leaps`), and whether something had none. Null: nothing goes there for that.
    higher: ?f64 = null,
    wants_higher: bool = false,
    /// How high that is which did, and began in the next one.
    leapt: f64 = 0,
    /// `columns.Folded.first_lack`.
    first_lack: f64 = 0,
    /// Where each float ends, its margin with it, and where that is in the one column.
    floats: std.ArrayList(struct { y: f64, place: Place }) = .empty,

    pub const Tally = struct {
        lack: f64 = inf,
        violates: bool = false,
        appeal: Appeal = .perfect,

        pub fn with(self: Tally, other: Tally) Tally {
            return .{ .lack = @min(self.lack, other.lack), .violates = self.violates or other.violates, .appeal = self.appeal.worst(other.appeal) };
        }
    };

    pub fn of(list: *List) Allocator.Error!Runner {
        const scratch = list.scratch;
        const count = list.units.items.len;
        const self: Runner = .{
            .list = list,
            .capacity = count,
            .places = try scratch.alloc(Place, count),
            .ends = try scratch.alloc(Place, count),
            .far = try scratch.alloc(Place, count),
            .lows = try scratch.alloc(Place, count),
            .taken = try scratch.alloc(f64, count),
            .stuck_from = try scratch.alloc(u32, count),
        };
        @memset(self.far, .{});
        @memset(self.taken, 0);
        @memset(self.stuck_from, 0);
        // (No row was filled yet.)
        @memset(self.places, .{ .row = units_mod.across });
        @memset(self.ends, .{ .row = units_mod.across });
        return self;
    }

    /// The list has more units than it had.
    pub fn grow(self: *Runner) Allocator.Error!void {
        const count = self.list.units.items.len;
        const had = self.places.len;
        const more = count > self.capacity;
        if (more) self.capacity = 2 * count;
        inline for (.{ "places", "ends", "far", "lows", "taken", "stuck_from" }) |name| {
            const own = &@field(self, name);
            const Each = @typeInfo(@TypeOf(own.*)).pointer.child;
            if (more) {
                const all = try self.list.scratch.alloc(Each, self.capacity);
                @memcpy(all[0..had], own.*);
                own.* = all;
            }
            own.* = own.ptr[0..count];
            @memset(own.*[had..], if (Each == Place) .{} else 0);
        }
    }

    /// Flow `id`, of a positioned box that was put in the list after all others had their places, begins at `here`: in the columns of this container, or
    /// (`rooms`) in those of another one that the box across them is in that holds it (`runAcross`).
    pub fn runPositioned(self: *Runner, id: u32, here: Place, rooms: ?[]const f64) Allocator.Error!void {
        try self.grow();
        const own = .{ self.folds, self.per_fold, self.row };
        defer self.folds, self.per_fold, self.row = own;
        if (rooms) |heights| self.folds, self.per_fold, self.row = .{ heights, 1, here.row };
        self.measuring = false;
        self.steps = 0;
        self.most_steps = 4096 + 32 * self.list.units.items.len;
        _ = try self.runBeside(id, self.settled(here, self.isFlat(id)), self.list.flows.items[id].top);
    }

    /// Whether nothing of the positioned box that flow `id` is of has a height: it has room at the very end of a column. (Not one that `top` puts there and
    /// whose height is that of its contents: what is in it may be put elsewhere.)
    fn isFlat(self: *const Runner, id: u32) bool {
        const box = self.list.tree.get(self.list.flows.items[id].box);
        return box.height == 0 and (box.style.height.kind != .auto or box.style.inset[top].kind == .auto);
    }

    /// The column that `at` is in, which may be above the top of its own or below the end of that: what holds it ends in a column before it, or begins in
    /// one behind it. (Above the first one there is none.) `is_flat`: what begins there has no height, and has room at the very end of one.
    pub fn settled(self: *const Runner, at: Place, is_flat: bool) Place {
        var out = at;
        while (out.y < -tiny and out.column > 0) {
            const above = self.heightAt(.{ .row = out.row, .column = out.column - 1 });
            if (above == inf) break;
            out.column -= 1;
            out.y += above;
        }
        while (out.y > 0 and out.y >= self.heightAt(out) - tiny and out.column < most_columns) {
            if (is_flat and out.y <= self.heightAt(out) + tiny) break;
            out.y = @max(0, out.y - self.heightAt(out));
            out.column += 1;
        }
        return out;
    }

    /// Flow `id`, of a box that stands across the columns, begins at `here`, in the first of the columns of another container that `rooms` has the heights of. `endless`: the one of these that
    /// goes on without an end, which no break ends either. `measures`: no column has an end, and the highest of what is not to be parted is asked for (`tallest`).
    pub fn runAcross(self: *Runner, id: u32, here: Place, rooms: []const f64, endless: u32, measures: bool) Allocator.Error!Flowed {
        const own = .{ self.folds, self.per_fold, self.row, self.endless };
        defer self.folds, self.per_fold, self.row, self.endless = own;
        self.folds, self.per_fold, self.row, self.endless = .{ rooms, 1, here.row, @min(self.endless, endless) };
        self.measuring, self.tallest = .{ measures, 0 };
        defer self.measuring = false;
        return self.runBeside(id, here, self.list.flows.items[id].top);
    }

    /// The same of a positioned box that such a one holds: where it ends. `tallest` and `placed` are what it asks of the columns.
    pub fn runHeld(self: *Runner, id: u32, here: Place, rooms: []const f64, measures: bool) Allocator.Error!Place {
        const own = .{ self.folds, self.per_fold, self.row };
        defer self.folds, self.per_fold, self.row = own;
        self.folds, self.per_fold, self.row = .{ rooms, 1, here.row };
        self.measuring, self.tallest, self.placed, self.is_placing = .{ measures, 0, .{}, true };
        defer self.measuring, self.is_placing = .{ false, false };
        return (try self.runBeside(id, self.settled(here, self.isFlat(id)), self.list.flows.items[id].top)).end;
    }

    /// What a flow comes to.
    pub const Flowed = struct {
        end: Place,
        /// Where that is in the one column.
        y: f64,
        /// A break was made in the column that it begins in: the worst one, and what the column
        /// lacked for what came next.
        broke: bool = false,
        appeal: Appeal = .perfect,
        lack: f64 = inf,

        fn breaks(self: *Flowed, at: Place, start: Place, appeal: Appeal, lack: f64) void {
            if (!at.isIn(start)) return;
            self.broke = true;
            self.appeal = self.appeal.worst(appeal);
            self.lack = @min(self.lack, lack);
        }
    };

    /// Whether no other height is tried any more. (Containers in one another are tried for each height of those around them.)
    pub fn isSpent(self: *const Runner) bool {
        return self.work.* > 1_000_000 + 256 * @as(u64, self.list.units.items.len);
    }

    /// Units `first` to `last` of the list's first flow fill row `row`, whose columns are `height`
    /// high, from `from` on in the one column. Of the breaks of that flow `count` are in other rows.
    pub fn fillRow(self: *Runner, row: u32, first: u32, last: u32, height: f64, from: f64, count: usize) Allocator.Error!Flowed {
        self.height = height;
        self.row = row;
        self.measuring = height == inf;
        self.tallest = 0;
        self.wants_higher, self.first_lack, self.leapt = .{ false, 0, 0 };
        self.filled.clearRetainingCapacity();
        self.used = 1;
        self.tallies.clearRetainingCapacity();
        self.floats.clearRetainingCapacity();
        self.stuck.clearRetainingCapacity();
        self.ends_in.clearRetainingCapacity();
        self.placed = .{};
        self.steps = 0;
        self.most_steps = 4096 + 32 * self.list.units.items.len;
        self.list.flows.items[0].breaks.shrinkRetainingCapacity(count);
        const main = &self.list.flows.items[0];
        self.trims = if (self.list.trimmed.count() == 0) .{} else .{ .start = first == main.first, .end = last == main.last };
        const out = try self.walk(0, first, last, .{ .row = row, .y = self.list.frames(self.list.units.items[first].parent)[0] }, from);
        // (What a box that stands across parts ends above that with its border and its padding below, if it has these in each column.)
        if (self.list.has_frames and last < self.list.flows.items[0].last) try self.fill(out.end.down(self.list.frames(self.list.units.items[last].parent)[1]));
        return out;
    }

    /// `List.frames`, in column `column`: a box that says how high it is ends in one that is known before all in it has its place (`ends_in`). There its border below is where it ends, and in what is
    /// in it behind that is none of it.
    ///
    /// Nothing of what tables around it say again is in it (`repeated`).
    pub fn framesIn(self: *const Runner, begin: u32, column: u32) [2]f64 {
        if (self.ends_in.count() == 0) return self.list.frames(begin);
        const units = self.list.units.items;
        var out: [2]f64 = @splat(0);
        var at = begin;
        while (at != no_unit) : (at = units[at].parent) if (units[at].kind == .begin and self.list.tree.get(units[at].box).style.frames_each_piece) {
            const last = self.ends_in.get(at) orelse std.math.maxInt(u32);
            if (column <= last) out[0] += units[at].size();
            if (column < last) out[1] += units[units[at].link].size();
        };
        return out;
    }

    /// What the headers and the footers of the tables around unit `i` take of the top and of the end of a column that it is in, or goes on in: of those that it is a row of, or is in one.
    pub fn repeated(self: *const Runner, i: u32) [2]f64 {
        return if (self.list.repeats.count() == 0) .{ 0, 0 } else self.addRepeated(i);
    }

    noinline fn addRepeated(self: *const Runner, i: u32) [2]f64 {
        const units = self.list.units.items;
        var out: [2]f64 = @splat(0);
        var child = i;
        var at = units[i].parent;
        while (at != no_unit) : (at = units[at].parent) {
            defer child = at;
            const own = self.list.repeats.getPtr(at) orelse continue;
            if (!self.list.isOfRows(own, child)) continue;
            if (own.head) |unit| if (self.isRepeated(at, unit)) {
                out[0] += own.above;
            };
            if (own.foot) |unit| if (self.isRepeated(at, unit)) {
                out[1] += own.below;
            };
        }
        return out;
    }

    /// Whether the group of rows that begins with `unit` is said again in the columns of the table that begins with `table`: not where it takes more than a quarter of one, as in Chrome 160.
    pub fn isRepeated(self: *const Runner, table: u32, unit: u32) bool {
        return 4 * self.list.tree.get(self.list.units.items[unit].box).height <= self.heightAt(self.places[table]) + tiny;
    }

    /// `List.frames` of the box that unit `begin` begins, with what the tables around it say again: what of each column that it is in is no height of it.
    fn frames(self: *const Runner, begin: u32) [2]f64 {
        const own = self.list.frames(begin);
        const more = self.repeated(begin);
        return .{ own[0] + more[0], own[1] + more[1] };
    }

    /// Box `begin`, whose contents begin at `here`, says how high these are: the column that it ends in, with its border and its padding in each.
    fn knowsEnd(self: *Runner, begin: u32, here: Place) Allocator.Error!void {
        const units = self.list.units.items;
        const rest = &units[units[begin].link - 1];
        if (rest.kind != .rest) return;
        const frames_ = self.frames(begin);
        var left = rest.margin - self.taken[begin];
        var at = here;
        while (at.column < most_columns) {
            const height = self.heightAt(at) - frames_[1] - at.y;
            if (left <= height + tiny or height <= 0 and at.column != here.column) break;
            left -= @max(0, height);
            at = .{ .row = at.row, .column = at.column + 1, .y = frames_[0] };
        }
        try self.ends_in.put(self.list.scratch, begin, at.column);
    }

    /// How far down a column begins for unit `i` behind a break, and how much of its end is not the unit's: what the boxes around it take that have their borders and paddings in each column
    /// (`List.frames`). Of the top of such a box its own at the end is too; that is what the unit at its bottom is.
    pub fn framesAround(self: *const Runner, i: u32, column: u32) [2]f64 {
        const has_paper_repeats = self.list.paper_repeats.items.len != 0;
        if (!self.list.has_frames and !has_paper_repeats) return .{ 0, 0 };
        const units = self.list.units.items;
        const unit = &units[i];
        const more = self.repeated(i);
        const around = [2]f64{ more[0] + self.framesIn(unit.parent, column)[0], more[1] + self.framesIn(if (unit.kind == .begin) i else if (unit.kind == .end) units[unit.link].parent else unit.parent, column)[1] };
        // (On paper what is said there once more: `List.paper_repeats`.)
        return if (has_paper_repeats) .{ around[0] + self.list.headroom(i), around[1] + self.list.footroom(i) } else around;
    }

    /// What is no further down than this has nothing of the column above it but what is there in each.
    fn topFor(self: *const Runner, i: u32, column: u32) f64 {
        return self.framesAround(i, column)[0] + tiny;
    }

    /// Where unit `i` begins behind a break in the column of `at`.
    fn behind(self: *const Runner, at: Place, i: u32) Place {
        return at.nextColumn().down(self.framesAround(i, at.column + 1)[0]);
    }

    pub fn heightAt(self: *const Runner, at: Place) f64 {
        return if (at.column >= self.endless) inf else self.wholeAt(at);
    }

    /// How high the column of `at` is itself, whatever is clipped in it.
    fn wholeAt(self: *const Runner, at: Place) f64 {
        if (self.folds.len == 0) return self.height;
        const fold = at.column / self.per_fold;
        if (fold < self.folds.len) return self.folds[fold];
        return if (self.list.is_paper) self.list.tree.sheets.?.heightOf(fold) else self.folds[self.folds.len - 1];
    }

    /// How far down the box goes that unit `begin` begins, in the column of `at`: as far as something in it does that sticks out of that. (What stands in a
    /// box that says how high it is takes that much of its height, and what is below it is not further down for a break. Chrome 160 and Firefox 162 the same;
    /// Safari 27.3 parts that thing too.) `frame`: what is at the end of each column besides (`framesAround`).
    fn heightFor(self: *const Runner, begin: u32, at: Place, frame: f64) f64 {
        var out = self.heightAt(at) - frame;
        for (self.stuckSince(begin, at.row)) |unit| if (self.ends[unit].isIn(at) and self.ends[unit].y > out and self.isInside(unit, begin)) {
            out = self.ends[unit].y;
        };
        return out;
    }

    /// Unit `i` sticks out of the column that `end` is in.
    fn sticks(self: *Runner, i: u32, end: Place) Allocator.Error!void {
        try self.stuck.append(self.list.scratch, i);
        if (self.beyond.items.len <= end.column) try self.beyond.resize(self.list.scratch, end.column + 1);
    }

    /// Those in row `row` that were met since the box did that unit `begin` begins.
    fn stuckSince(self: *const Runner, begin: u32, row: u32) []const u32 {
        const from = if (self.places[begin].row == row) self.stuck_from[begin] else 0;
        return self.stuck.items[@min(from, self.stuck.items.len)..];
    }

    /// Whether the first thing in the row that begins with unit `first` sticks out of the `room` that there is: a line or a box, not the border of one.
    pub fn sticksOut(self: *const Runner, first: u32, room: f64) bool {
        for (self.stuck.items) |unit| switch (self.list.units.items[unit].kind) {
            .begin, .end => {},
            else => if (unit >= first and self.places[unit].column == 0 and self.places[unit].y <= tiny and self.ends[unit].y > room + tiny) return true,
        };
        return false;
    }

    /// Whether nothing is above `here` in its column but the borders and the padding of the boxes that it is in, of which `begin` is the innermost one.
    fn isFirstIn(self: *const Runner, begin: u32, here: Place) bool {
        var at = begin;
        var y = here.y;
        while (at != no_unit and self.places[at].isIn(here)) : (at = self.list.units.items[at].parent) {
            if (y > self.ends[at].y + tiny) return false;
            y = self.places[at].y;
        }
        return y <= (if (at == no_unit) 0 else self.framesAround(begin, here.column)[0]) + tiny;
    }

    fn isInside(self: *const Runner, unit: u32, begin: u32) bool {
        var at = self.list.units.items[unit].parent;
        while (at != no_unit) : (at = self.list.units.items[at].parent) if (at == begin) return true;
        return false;
    }

    /// Whether what is in the box that unit `begin` begins is in a flow of its own: it says itself how high it is.
    fn isHigh(self: *const Runner, begin: u32) bool {
        const next = &self.list.units.items[begin + 1];
        return next.kind == .beside and next.how == .inside and next.parent == begin;
    }

    /// The column that a box ends in which begins at `here` and is `size` high.
    fn lastOf(self: *const Runner, here: Place, size: f64) u32 {
        var at = here;
        var rest = size;
        while (at.y + rest > self.heightAt(at) + tiny) : (at = at.nextColumn()) rest -= self.heightAt(at) - at.y;
        return at.column;
    }

    pub fn fill(self: *Runner, at: Place) Allocator.Error!void {
        if (at.column > self.fills_to) return;
        self.used = @max(self.used, at.column + 1);
        while (self.filled.items.len <= at.column) try self.filled.append(self.list.scratch, 0);
        self.filled.items[at.column] = @max(self.filled.items[at.column], at.y);
    }

    /// The column of `at` ends, and lacks `by` for what comes next.
    fn tally(self: *Runner, at: Place, by: f64, appeal: Appeal) Allocator.Error!void {
        if (self.is_placing) {
            if (by > 0) self.placed.lack = @min(self.placed.lack, by);
            return;
        }
        while (self.tallies.items.len <= at.column) try self.tallies.append(self.list.scratch, .{});
        const own = &self.tallies.items[at.column];
        if (by > 0) own.lack = @min(own.lack, by);
        own.violates = own.violates or appeal != .perfect;
        own.appeal = own.appeal.worst(appeal);
    }

    /// The worst break that ends one of the first `count` columns.
    pub fn worstOf(self: *const Runner, count: usize) Appeal {
        var out: Appeal = .perfect;
        for (self.tallies.items[0..@min(count, self.tallies.items.len)]) |*own| out = out.worst(own.appeal);
        return out;
    }

    fn unless(is_avoided: bool, appeal: Appeal) Appeal {
        return if (is_avoided) appeal.worst(.avoided) else appeal;
    }

    /// Whether some column ended where it should not.
    pub fn violates(self: *const Runner) bool {
        return self.placed.violates or self.violatesIn(0, self.tallies.items.len);
    }

    /// The same of those from `from` to `to`.
    pub fn violatesIn(self: *const Runner, from: usize, to: usize) bool {
        const all = self.tallies.items;
        for (all[@min(from, all.len)..@min(to, all.len)]) |*own| if (own.violates) return true;
        return false;
    }

    /// The least that a column of the first `count` lacked. (Blink lays out no more of them than
    /// that once one has ended where it should not, and does not count what the last one lacks.)
    pub fn lacking(self: *const Runner, count: u32) f64 {
        return @min(self.placed.lack, self.lackingFrom(0, count));
    }

    /// The same of the columns from `from` on.
    pub fn lackingFrom(self: *const Runner, from: usize, count: u32) f64 {
        var out = inf;
        var violated = false;
        for (self.tallies.items[@min(from, self.tallies.items.len)..], 1..) |*own, n| {
            if (violated and n >= count) break;
            violated = violated or own.violates;
            out = @min(out, own.lack);
        }
        return out;
    }

    /// What is in the boxes around unit `unit` goes on as far as the column of `place`.
    fn reaches(self: *Runner, unit: u32, place: Place) void {
        const column: Place = .{ .row = place.row, .column = place.column };
        var at = unit;
        while (at != no_unit and self.far[at].isBefore(column)) : (at = self.list.units.items[at].parent) self.far[at] = column;
    }

    /// Whether something in the box that unit `i` begins goes on in a column behind that of `place`.
    pub fn goesOn(self: *const Runner, i: u32, place: Place) bool {
        return self.far[i].row == place.row and self.far[i].column > place.column;
    }

    /// Flow `id`, or what is from `first` to `last` of it, begins at `start`, which is `from` in the one column.
    fn walk(self: *Runner, id: u32, first: u32, last: u32, start: Place, from: f64) Allocator.Error!Flowed {
        var on_way: Walk = .{
            .runner = self,
            .units = self.list.units.items,
            .id = id,
            .start = start,
            .around = self.list.flows.items[id].avoid,
            .out = .{ .end = start, .y = from },
            .i = first,
            .at = start,
            .y = from,
            .fresh = first,
            .early = .{ .unit = first, .appeal = .none },
        };
        while (on_way.i < last) try on_way.next();
        on_way.out.end = on_way.at;
        on_way.out.y = on_way.y;
        return on_way.out;
    }

    /// Flow `id`, which stands beside something that begins at `here`, `from` in the one column.
    fn runBeside(self: *Runner, id: u32, here: Place, from: f64) Allocator.Error!Flowed {
        const flow = &self.list.flows.items[id];
        flow.breaks.clearRetainingCapacity();
        flow.least = 0;
        var out = try self.walk(id, flow.first, flow.last, here.down(flow.top - from), flow.top);
        out.end = out.end.down(@max(0, flow.below));
        flow.end = out.end;
        return out;
    }

    /// The item that flow `id` is grows by `more` with its row, once what is in it is in its columns:
    /// its height does, and what is below that is further down.
    fn stretch(self: *Runner, id: u32, more: f64) Allocator.Error!void {
        const flow = &self.list.flows.items[id];
        const units = self.list.units.items;
        if (units[flow.first].kind != .begin) return;
        const rest = self.list.restOf(flow.first);
        if (units[rest].kind != .rest) return;
        while (flow.breaks.items.len != 0 and flow.breaks.items[flow.breaks.items.len - 1].unit >= rest) flow.breaks.items.len -= 1;
        flow.least = self.takenOf(flow.first, self.ends[rest]) + more;
        flow.end = (try self.walk(id, rest, flow.last, flow.filled_to, flow.filled_y)).end;
    }

    /// A break has made row `unit` higher, which ends at `end` now: so are the items that are as high as it.
    fn stretchRow(self: *Runner, unit: *const Unit, end: Place) Allocator.Error!void {
        for (unit.link..unit.link + unit.count) |n| {
            const flow = &self.list.flows.items[n];
            if (!flow.stretches) continue;
            // (There is no such distance between two columns that have no end. And a cell has no piece in a column behind the one that it ends in: it is as
            // high as its row is in that. Chrome 160 and Safari 27.3 the same; Firefox 162 parts no table.)
            const is_cell = self.list.tree.get(flow.box).part() == .cell;
            // (Of a column that something in it sticks out of nothing is left.)
            var from = flow.end;
            if (from.column < end.column) from.y = @min(from.y, self.heightAt(from));
            const more = if (is_cell and from.column < end.column) self.heightAt(from) - from.y else (self.between(from, end, self.frames(unit.parent)) orelse continue) - flow.short;
            if (more > tiny and more < inf) try self.stretch(@intCast(n), more);
        }
    }

    /// Something in row `unit`, which begins at `here` and ends at `end`, may stick out of a column: that is of the height of the row, and the items that are as high as it go on for so much less. Where the row ends then.
    /// (So in Chrome 160. The row is as high as it says in all its columns together, in Firefox 162 and Safari 27.3 too.)
    fn shrinkRow(self: *Runner, unit: *const Unit, here: Place, end: Place) Allocator.Error!Place {
        var over: f64 = 0;
        for (try self.lowsOf(unit, here, end), here.column..) |low, column| {
            const height = self.heightAt(.{ .row = here.row, .column = @intCast(column) });
            if (height != inf) over += @max(0, low - height);
        }
        if (over <= tiny) return end;
        const units = self.list.units.items;
        var out = here;
        for (self.list.flows.items[unit.link..][0..unit.count], unit.link..) |*flow, n| {
            if (flow.end.column > here.column and units[flow.first].kind == .begin) {
                const rest = &units[self.list.restOf(flow.first)];
                if (rest.kind == .rest and rest.most == null) {
                    const taken = self.takenOf(flow.first, self.ends[self.list.restOf(flow.first)]);
                    const whole = if (flow.least > 0) flow.least else rest.margin;
                    try self.stretch(@intCast(n), @max(tiny, whole - over) - taken);
                }
            }
            out = out.later(flow.end);
        }
        return out;
    }

    /// How far down row `unit` goes in each column from that of `here` to the one before that of `end`: to the end of the column, or as far as an item in it does. (One without an end, in what a box
    /// clips, has nothing but these.)
    fn lowsOf(self: *const Runner, unit: *const Unit, here: Place, end: Place) Allocator.Error![]f64 {
        const out = try self.list.scratch.alloc(f64, end.column - here.column);
        for (out, here.column..) |*low, column| {
            const height = self.heightAt(.{ .column = @intCast(column) });
            low.* = if (height != inf) height else if (column == here.column) here.y else 0;
        }
        for (self.list.flows.items[unit.link..][0..unit.count]) |*flow| {
            for (flow.breaks.items) |*one| if (one.to.column <= end.column) {
                const low = &out[one.to.column - 1 - here.column];
                low.* = @max(low.*, one.bottom);
            };
            if (flow.end.column < end.column) out[flow.end.column - here.column] = @max(out[flow.end.column - here.column], flow.end.y);
        }
        return out;
    }

    /// How good `choice` is for who sees it from a place whose innermost box that is not to be
    /// parted is `from`: what is in another such one breaks that first. ("If we need to break
    /// inside the child (even if it should be avoided), we'll at least break at the most appealing
    /// location inside": Blink, CalculateBreakAppealInside.)
    fn appealIn(self: *const Runner, choice: Choice, from: u32) Appeal {
        return if (self.isClamped(self.list.units.items[choice.unit].avoid, from)) choice.appeal.worst(.avoided) else choice.appeal;
    }

    /// Whether `avoid` is, or is in, a box that is not to be parted: none that a box across the
    /// columns has parted already, whose `.begin` is in another row.
    fn isAvoided(self: *const Runner, avoid: u32) bool {
        return avoid != no_unit and self.places[avoid].row == self.row;
    }

    /// Whether `avoid` is a box that is not around `from`, one that is itself such a box.
    fn isClamped(self: *const Runner, avoid: u32, from: u32) bool {
        if (!self.isAvoided(avoid)) return false;
        var at = from;
        while (at != no_unit) : (at = self.list.units.items[at].avoid) if (at == avoid) return false;
        return true;
    }

    fn isBetter(self: *const Runner, one: Choice, other: Choice) bool {
        const units = self.list.units.items;
        return self.appealIn(one, units[other.unit].avoid).isBetterThan(self.appealIn(other, units[one.unit].avoid));
    }

    /// The highest of what is not to be parted among units `first` to `last` and begins in column `from` or behind it.
    pub fn tallestFrom(self: *const Runner, first: u32, last: u32, from: usize) f64 {
        var out: f64 = 0;
        for (first..last) |i| switch (self.list.units.items[i].kind) {
            .begin, .solid, .frame, .line => if (self.places[i].row == self.row and self.places[i].column >= from) {
                out = @max(out, self.list.wholeFrom(@intCast(i), last).height);
            },
            else => {},
        };
        return out;
    }

    /// The highest piece of a box from `begins` to `ends`, while no column has an end but that
    /// which is asked for.
    fn highestPiece(self: *const Runner, begins: Place, ends: Place) f64 {
        if (begins.isIn(ends) or begins.row != ends.row) return ends.y - begins.y;
        var out = @max(ends.y, self.filled.items[begins.column] - begins.y);
        for (self.filled.items[begins.column + 1 .. ends.column]) |filled| out = @max(out, filled);
        return out;
    }

    /// Positioned box `id`, whose flow is that, begins at `here` in the row that was filled just now. `around`: the unit of the box around it that holds it.
    pub fn putPlaced(self: *Runner, id: u32, around: u32, here: Place) Allocator.Error!void {
        self.is_placing = true;
        self.floats.clearRetainingCapacity();
        const at = self.settled(here, self.isFlat(id));
        if (self.measuring) self.fills_to = at.column;
        defer self.is_placing, self.fills_to = .{ false, std.math.maxInt(u32) };
        const end = (try self.runBeside(id, at, self.list.flows.items[id].top)).end;
        if (self.measuring and around != no_unit) self.holdsWhole(around, end);
    }

    /// What is in the box that unit `begin` begins goes on to `end`: a box that is not to be parted is as high as that.
    fn holdsWhole(self: *Runner, begin: u32, end: Place) void {
        const units = self.list.units.items;
        var at = if (self.list.avoidsBreak(self.list.tree.get(units[begin].box))) begin else units[begin].avoid;
        while (at != no_unit) : (at = units[at].avoid) if (self.places[at].isIn(end)) {
            self.tallest = @max(self.tallest, end.y - self.places[at].y);
        };
    }

    /// The column of `at` ends, where unit `unit` would have stood.
    fn endColumn(self: *Runner, id: u32, unit: u32, at: Place, filled: f64, from: f64) Allocator.Error!void {
        try self.fill(at.nextColumn());
        if (self.list.is_paper) try self.list.openSheet(id, unit, at.column + 1, from);
        try self.list.flows.items[id].breaks.append(self.list.scratch, .{ .unit = unit, .bottom = filled, .stops = @min(at.y, filled), .to = at.nextColumn(), .from = from });
    }

    /// Unit `i` begins at `here`, is `size` high and goes on in the columns behind it: its end.
    fn part(self: *Runner, id: u32, i: u32, here: Place, size: f64, is_avoided: bool) Allocator.Error!Place {
        const unit = &self.list.units.items[i];
        var rest = size;
        var at = here;
        while (true) {
            const frame = self.framesAround(i, at.column)[1];
            const height = if (unit.link != no_unit) self.heightFor(unit.parent, at, frame) else self.heightAt(at) - frame;
            if (at.y + rest <= height + tiny) return at.down(rest);
            // (Once it is parted it is, wherever the next column ends.)
            try self.tally(at, at.y + rest - height + self.frameBelow(i), unless(is_avoided and at.column == here.column, .perfect));
            rest -= height - at.y;
            try self.endColumn(id, i, at, height + frame, unit.bottom - rest);
            at = self.behind(at, i);
        }
    }

    /// Unit `i`, which nobody parts, begins at `here` and is higher than what is left of its sheet of paper: it is cut there, and goes on at the very top of the next one, whatever a table around it says
    /// again there. What comes behind it is below that too. Its end.
    fn slice(self: *Runner, id: u32, i: u32, here: Place, size: f64) Allocator.Error!Place {
        const unit = &self.list.units.items[i];
        var rest = size;
        var at = here;
        while (at.y + rest > self.heightAt(at) + tiny) {
            const height = self.heightAt(at);
            rest -= height - at.y;
            try self.endColumn(id, i, at, height, unit.bottom - rest);
            at = at.nextColumn();
        }
        const end = at.down(rest);
        return if (at.column == here.column) end else .{ .row = end.row, .column = end.column, .y = @max(end.y, self.framesAround(i, end.column)[0]) };
    }

    /// What a column that ends in `.rest` unit `i` lacks for what is below that: the border and the padding of a box that has nothing in it (Blink's
    /// FinishFragmentation, where a box with something in it leaves these out).
    fn frameBelow(self: *const Runner, i: u32) f64 {
        const units = self.list.units.items;
        return if (units[i].kind == .rest and units[i].parent + 1 == i) units[i + 1].size() else 0;
    }

    /// What a column lacks whose end float `unit` is moved behind, for its margin: the first thing in it that no break is in, or its own height.
    fn lackOfFloat(self: *const Runner, unit: *const Unit, height: f64) f64 {
        const flow = &self.list.flows.items[unit.link];
        const first = &self.list.units.items[flow.first];
        if (first.kind == .solid) return self.unparted(unit.link, first);
        var inside: Innermost = .{ .box_y = height, .height = height };
        return self.lackIn(flow.first, flow.last, &inside) orelse inf;
    }

    /// How high `unit` of flow `id` is that no column ends in: a float that is not parted with its margins.
    fn unparted(self: *const Runner, id: u32, unit: *const Unit) f64 {
        const flow = &self.list.flows.items[id];
        if (unit.kind != .solid or !flow.floats or unit.box != flow.box) return unit.size();
        const margin = &self.list.tree.get(unit.box).margin;
        return margin[top] + unit.size() + margin[bottom];
    }

    /// How much less high unit `i`, a line, is where a column begins with it, and where one ends with it.
    fn trimmedOf(self: *const Runner, i: u32) [2]f64 {
        if (!self.trims.any()) return .{ 0, 0 };
        const own = self.list.trimmed.get(i) orelse return .{ 0, 0 };
        return .{ if (self.trims.start) own[0] else 0, if (self.trims.end) own[1] else 0 };
    }

    /// How much of its height the box that unit `i` begins has had at `place`, which is in it: in each column as far as that goes, or as what sticks out of it.
    fn takenOf(self: *const Runner, i: u32, place: Place) f64 {
        const begins = self.ends[i];
        const around = self.frames(i);
        const from: Place = if (begins.row == place.row) begins else .{ .row = place.row, .y = around[0] };
        const stuck = self.stuckSince(i, place.row);
        var out = self.between(from, place, around) orelse 0;
        const last = @min(place.column, self.beyond.items.len);
        if (stuck.len != 0 and from.column < last) {
            const more = self.beyond.items[from.column..last];
            @memset(more, 0);
            // (Its own border and its padding above are none of that.)
            more[0] = @max(0, from.y + around[1] - self.heightAt(from));
            for (stuck) |unit| {
                const end = self.ends[unit];
                if (end.row == place.row and end.column >= from.column and end.column < last and self.isInside(unit, i)) more[end.column - from.column] = @max(more[end.column - from.column], end.y - self.heightAt(end));
            }
            for (more) |one| out += one;
        }
        return self.taken[i] + @max(0, out);
    }

    /// A row ends at `place`, above a box in the boxes around unit `i` that stands across.
    pub fn endRow(self: *Runner, i: u32, place: Place) void {
        var at = i;
        while (at != no_unit) : (at = self.list.units.items[at].parent) self.taken[at] = self.takenOf(at, place);
    }

    /// `by` further up than `place`, in the columns of its row; `place` for nothing.
    fn back(self: *const Runner, place: Place, by: f64, around: [2]f64) Place {
        if (by == inf) return place;
        var out = place;
        var rest = @max(0, by);
        while (rest > out.y - around[0] + tiny and out.column > 0) {
            rest -= out.y - around[0];
            out.column -= 1;
            out.y = self.heightAt(out) - around[1];
        }
        out.y = @max(0, out.y - rest);
        return out;
    }

    /// How far it is from one place to another in the columns between, of which `frames` is not what is asked for (`List.frames`); null for one in another row.
    fn between(self: *const Runner, one: Place, other: Place, around: [2]f64) ?f64 {
        if (one.row != other.row) return null;
        if (one.column == other.column) return other.y - one.y;
        const count: f64 = @floatFromInt(@as(i64, other.column) - one.column);
        const apart = other.y - one.y - count * (around[0] + around[1]);
        if (self.folds.len == 0) return count * self.height + apart;
        var out = apart;
        for (one.column..other.column) |column| out += self.heightAt(.{ .column = @intCast(column) });
        return out;
    }

    /// Whether `unit` is what a table has of its own below its rows.
    fn isBelowRows(self: *const Runner, unit: *const Unit) bool {
        const box = self.list.tree.get(unit.box);
        // (One that is not to be parted is as high as it is.)
        if (box.part() != .table or self.list.avoidsBreak(box)) return false;
        return unit.kind == .end or (unit.kind == .frame and unit.appeal == .last_resort);
    }

    /// Whether float `unit`, which begins at `here`, would end in the column, but not its margin: then all of it is in the next one, if it is not to be
    /// parted. The margin of any other ends with the column, as one between two blocks does (CSS Fragmentation 4 5.2: it is truncated "to the remaining
    /// fragmentainer extent"). The text of a float is csswg-drafts issue 9191. (Firefox 162 the same, Safari 27.3 but for a picture; Chrome 160 moves each.)
    fn pastEnd(self: *const Runner, unit: *const Unit, here: Place, height: f64) bool {
        const box = self.list.tree.get(unit.box);
        if (!self.list.avoidsBreak(box) and box.replaced == .no) return false;
        const ends = here.y + box.margin[top] + box.height;
        return here.y > tiny and box.margin[bottom] > 0 and ends <= height + tiny and ends + box.margin[bottom] > height + tiny;
    }

    /// Where something begins that is at `y` of the one column, below the floats that end there, and
    /// no higher than `at`. Null: none of them does.
    fn belowFloats(self: *const Runner, y: f64, at: Place) ?Place {
        var out: ?Place = null;
        for (self.floats.items) |*one| if (@abs(one.y - y) <= tiny and one.place.row == at.row) {
            out = (out orelse at).later(one.place);
        };
        return out;
    }

    /// A float in the box of unit `unit` ends at `place`: the box around that holds it hears so.
    fn holds(self: *Runner, unit: u32, place: Place) void {
        var at = unit;
        while (at != no_unit) : (at = self.list.units.items[at].parent) if (self.list.units.items[at].fills) {
            self.lows[at] = self.lows[at].later(place);
            return;
        };
    }

    /// Unit `i` has no room at `here`, in a column that began with unit `fresh`: before which one
    /// the column ends. Null where nothing is above that: another column has no more room.
    fn choose(self: *const Runner, id: u32, i: u32, here: Place, height: f64, fresh: u32, pushed: u32, early: Choice) ?Choice {
        const units = self.list.units.items;
        if (self.steps >= self.most_steps) return if (here.y <= units[i].marginKept() + self.topFor(i, here.column)) null else .{ .unit = i, .appeal = .last_resort };
        var out = self.ownPlace(i, fresh, pushed);
        var y = if (out.unit == i) here.y else self.places[out.unit].y;
        // What begins at the very end of the column has nothing in it. (And no column ends between the top of a container and its own columns, where it has
        // nothing there.)
        while (true) {
            const parent = units[out.unit].parent;
            const is_bare = units[out.unit].kind == .columns and units[parent].size() <= 0;
            if (parent == no_unit or parent < fresh or (self.places[parent].y < height - tiny and !is_bare)) break;
            // (But for a box that nothing is above: that is parted before anything of it.)
            if (self.places[parent].y <= units[parent].marginKept() + self.topFor(parent, here.column)) {
                if (is_bare) return null;
                break;
            }
            out = .{ .unit = parent, .appeal = units[parent].appeal };
            y = self.places[parent].y;
        }
        // The floats beside a line go with it, where something is above them.
        if (units[out.unit].kind == .line) {
            var first = out.unit;
            while (first > fresh and units[first - 1].kind == .beside and units[first - 1].on_line) first -= 1;
            if (first != fresh or self.places[first].y > self.topFor(first, here.column)) out.unit = first;
        }
        if (y <= units[out.unit].marginKept() + self.topFor(out.unit, here.column) or units[out.unit].stays) return null;
        if (out.appeal == .last_resort and self.isAtTop(id, y, height)) return null;
        return if (self.isBetter(early, out)) self.asEarly(early, i) else out;
    }

    /// Whether `y` is the top of a box that says how high it is, whose contents flow `id` has, and which has room for that: its first thing sticks out of it
    /// where that is higher, for no other column would show more of the box. (csswg-drafts issue 6056.)
    fn isAtTop(self: *const Runner, id: u32, y: f64, height: f64) bool {
        const begin = self.list.flows.items[id].parent;
        if (begin == no_unit or id == 0 or !self.isHigh(begin) or self.list.units.items[begin + 1].link != id) return false;
        const units = self.list.units.items;
        const rest = &units[units[begin].link - 1];
        const from = self.ends[begin].y;
        return y <= from + tiny and rest.kind == .rest and rest.most == null and from + rest.margin <= height + tiny;
    }

    /// `early`, for what unit `i` has no room for: before a box that this one is in the column ends where it does anyway.
    fn asEarly(self: *const Runner, early: Choice, i: u32) Choice {
        const units = self.list.units.items;
        var out = early;
        out.is_early = early.unit != i;
        var at = units[i].parent;
        while (at != no_unit and at >= early.unit) : (at = units[at].parent) if (at == early.unit) {
            out.is_early = false;
        };
        return out;
    }

    /// The place for a break before unit `i`, or among the lines before it (CSS Fragmentation 3
    /// 3.3): "orphans" are to be before it, and as many "widows" behind it. Where these would be
    /// too few it is further up, as far as that leaves enough orphans.
    ///
    /// Behind another break those above it are its widows too: `needed`. Else one
    /// line of a paragraph would begin a column alone.
    fn ownPlace(self: *const Runner, i: u32, fresh: u32, pushed: u32) Choice {
        const unit = &self.list.units.items[i];
        if (unit.kind == .rest or unit.kind == .end and self.isBelowHeight(i)) return .{ .unit = i, .appeal = .perfect };
        // The padding below its last line takes that along. (Of an item nothing is left then of the height that it has besides.)
        const units = self.list.units.items;
        const last = if (unit.kind == .end and i > fresh + 1 and units[i - 1].kind == .rest) i - 2 else i -| 1;
        if (unit.kind == .end and i > fresh and units[last].kind == .line and units[last].parent == unit.link) {
            const own = &self.list.runs.items[units[last].link];
            const first = own.from(fresh);
            const all = own.units.len - first;
            // (It is as good as any, however few lines are above it: a border alone in a column is
            // worse than one line more there. Of a box whose last line has nothing on it there may be no line here that is kept with others.)
            if (all > 1) return self.before(own.units[first + if (all -| own.widows >= @max(1, own.orphans)) all - own.widows else all - 1]);
        }
        // (The first in a column has nothing above it.)
        if (unit.kind != .line) return .{ .unit = i, .appeal = if (i == fresh and !unit.starts) .last_resort else unit.appeal };
        const lines = &self.list.runs.items[unit.link];
        const first = lines.from(fresh);
        const own = lines.from(i);
        if (own == lines.units.len) return .{ .unit = i, .appeal = unit.appeal };
        const above = own - first;
        if (above == 0) return .{ .unit = i, .appeal = unit.appeal };
        const needed = if (first == 0 and pushed != unit.parent) lines.orphans else @max(lines.orphans, lines.widows);
        if (above < needed) return .{ .unit = i, .appeal = .few_lines };
        if (lines.units.len - own >= lines.widows) return self.before(i);
        const all = lines.units.len - first;
        const place = first + @min(above, @max(all -| lines.widows, @min(all, lines.orphans)));
        // (No line takes one of two blocks along: it is in an anonymous block of its own behind them, CSS 2 9.2.1.1.)
        if (place > first and units[lines.units[place]].kind != .line and units[lines.units[place - 1]].kind != .line) return self.before(i);
        return self.before(lines.units[place]);
    }

    /// The place above line `unit`, which there are enough lines above and below of; or above a block among them, which may say that none is wanted there.
    fn before(self: *const Runner, unit: u32) Choice {
        return .{ .unit = unit, .appeal = self.list.units.items[unit].appeal };
    }

    /// Line `i` is the last one of its block, or a block is next in that: the last place among them
    /// for a break that something below would have, where that leaves enough on both sides if any
    /// does. None where the block began in another column.
    fn amongLines(self: *const Runner, i: u32, fresh: u32) ?Choice {
        const units = self.list.units.items;
        const lines = &self.list.runs.items[units[i].link];
        const all = lines.units.len;
        const own = lines.from(i);
        // (One with nothing on it is not counted with them, and those behind it have no place yet.)
        if (all < 2 or own == all or lines.units[own] != i or (own + 1 < all and units[lines.units[own + 1]].kind == .line) or lines.units[0] < fresh) return null;
        var above = @min(own, all -| lines.widows);
        while (above > 0 and units[lines.units[above]].kind != .line) above -= 1;
        if (above > 0 and above >= lines.orphans) return self.before(lines.units[above]);
        return .{ .unit = i, .appeal = .few_lines };
    }

    /// Whether `.end` unit `i` is right below a height that a break may be in.
    fn isBelowHeight(self: *const Runner, i: u32) bool {
        if (!self.list.units.items[i].fills) return false;
        const from = self.places[i - 1];
        const to = self.ends[i - 1];
        return !from.isIn(to) or to.y > from.y;
    }

    /// How much higher the column would have to be for unit `i`, which has no room at `here`. This
    /// says how high the columns are that are tried next (columns.zig `balance`).
    fn lackOf(self: *const Runner, i: u32, here: Place, height: f64) f64 {
        const units = self.list.units.items;
        switch (units[i].kind) {
            .end => return here.y + units[i].size() - height,
            .line => return @min(here.y, height) + units[i].size() - self.trimmedOf(i)[1] - height,
            .solid, .frame => return @min(here.y, height) + units[i].size() - height,
            else => {},
        }
        // For a box that nothing of is in it: the first thing in that which no break is in, or the
        // height of the innermost one with its own border and padding above that.
        var inside: Innermost = .{ .box_y = here.y, .height = height };
        const last = if (units[i].kind == .begin) units[i].link + 1 else i + 1;
        return self.lackIn(i, last, &inside) orelse here.y - height;
    }

    /// Where the innermost box begins that is looked into, and how high its border and its padding
    /// above are.
    const Innermost = struct { box_y: f64, own: f64 = 0, height: f64 };

    fn lackIn(self: *const Runner, first: u32, last: u32, inside: *Innermost) ?f64 {
        for (self.list.units.items[first..last], first..) |*unit, i| switch (unit.kind) {
            .begin => {
                inside.box_y += inside.own;
                inside.own = unit.size();
            },
            .met, .below => {},
            .beside => for (self.list.flows.items[unit.link..][0..unit.count]) |*flow| {
                if (self.lackIn(flow.first, flow.last, inside)) |found| return found;
            },
            .line => return @min(inside.box_y + inside.own, inside.height) + unit.size() - self.trimmedOf(@intCast(i))[1] - inside.height,
            .solid, .frame => return @min(inside.box_y + inside.own, inside.height) + unit.size() - inside.height,
            // (Its own border and padding above are not counted.)
            .rest => return unit.size() + self.frameBelow(@intCast(i)),
            .end => return if (inside.own + unit.size() > 0) @min(inside.box_y, inside.height) + inside.own + unit.size() - inside.height else null,
            .columns => {
                const inner = &self.inner[unit.link].runner;
                const main = &inner.list.flows.items[0];
                if (inner.lackIn(main.first, main.last, inside)) |found| return found;
            },
            .across => return null,
        };
        return null;
    }
};

/// One flow on its way through the columns of a row: each unit has its place below the one before it, or the column ends and it begins the next one.
const Walk = struct {
    runner: *Runner,
    units: []Unit,
    id: u32,
    start: Place,
    /// The innermost box around the flow that is not to be parted.
    around: u32,
    out: Runner.Flowed,
    /// The unit that comes next, and where the one above it ends; and where that is in the one column.
    i: u32,
    at: Place,
    y: f64,
    /// The first unit of this column, where nothing has a height yet (`is_empty`). `pushed`: the unit that the column before had no room for.
    fresh: u32,
    is_empty: bool = false,
    /// The column began behind a break, and nothing has a height in it yet, whichever break that was.
    is_new: bool = false,
    pushed: u32 = no_unit,
    /// The unit that a break was asked for before, and how many floats there were then: its margin is above it in the column that it begins.
    asked: u32 = no_unit,
    asked_floats: usize = 0,
    /// The best place for the end of this column so far; and what that was where each item began that is on a line of a flex container alone and is not
    /// done: no place in one is for what comes after it, since the items beside it do not end there.
    early: Choice,
    items: std.ArrayList(struct { begin: u32, early: Choice }) = .empty,

    /// The unit that comes next has no room at `here`: where the column ends, and what it lacks for the unit.
    const Full = struct { here: Place, choice: Choice, lack: f64 };

    fn next(self: *Walk) Allocator.Error!void {
        const runner = self.runner;
        runner.steps += 1;
        runner.work.* += 1;
        if (runner.higher != null and self.i == self.fresh and (self.is_empty or self.at.column == 0) and try self.leaps()) return;
        const unit = &self.units[self.i];
        // (Nor in a positioned box while nobody knows how high the columns are: what is first tried is what all of it takes in them.)
        if (unit.forced and self.i != self.fresh and self.at.column < runner.endless and !(runner.measuring and runner.is_placing)) {
            try self.breakAsked(unit);
            if (runner.higher != null and try self.leaps()) return;
        }
        const frame = runner.framesAround(self.i, self.at.column)[1];
        var height = runner.heightAt(self.at) - frame;
        var here = self.at.down(unit.top - self.y);
        if (self.is_empty and unit.above == .margins) here.y = self.at.y;
        const below: ?Place = if (unit.above == .float) runner.belowFloats(unit.top, self.at) else null;
        if (self.leavesTooFew(unit, below, here, height)) |choice| return self.endColumn(.{ .here = here, .choice = choice, .lack = inf });
        if (unit.kind == .beside and unit.above != .space) {
            if (below) |place| here = place;
        } else if (below) |place| {
            while (self.at.column < place.column) try self.leaveColumn(unit, runner.heightAt(self.at) - frame);
            here = place;
            self.at = place;
            self.y = unit.top;
            height = runner.heightAt(here) - frame;
        } else if (here.y > height + tiny and self.goesOnAbove(unit, here, height)) while (here.y > height + tiny) {
            try self.leaveColumn(unit, height);
            here = self.at.down(unit.top - self.y);
            height = runner.heightAt(here) - frame;
        };
        switch (unit.kind) {
            .begin, .line, .solid, .frame, .end => try self.putWhole(unit, here, height),
            .rest => try self.putRest(unit, height),
            .beside => if (unit.how == .float) try self.putFloat(unit, here) else try self.putBeside(unit, here, height),
            .below => try self.putBelow(unit),
            .columns => try self.putColumns(unit, here, height),
            .met => {
                runner.places[self.i] = here;
                runner.ends[self.i] = here;
                self.i += 1;
            },
            .across => invariant.fail(@src(), "a box that stands across the columns is between two rows of them, and in none"),
        }
    }

    /// The unit that comes next is at the top of a column, and is not to be parted, or what it begins with is not. If it has no room there, and the next column of the container around this one is higher, it begins in the first
    /// column there, and those between have nothing in them. "A page break within a multi-column container is always both a page break and a column break" (CSS Fragmentation 3 2.2), so there is a place for a break before it,
    /// and `avoid` is only given up where the others do "not lead to sufficient break points" (4.4). That says too that a UA "must place at least some content on each fragmentainer", and why: "in order to guarantee progress
    /// through the content". There is some in the column of the other container, and so there is progress.
    ///
    /// Chrome 160 has it so of a box, a picture and lines, and Firefox 162 of a box that says `break-inside: avoid`; Safari 27.3 lets them stick out. Not from the first of these columns: then all of the container is better off
    /// in the next one (`putColumns`), or the other container's are to be higher (`first_lack`).
    fn leaps(self: *Walk) Allocator.Error!bool {
        const runner = self.runner;
        if (runner.is_placing or runner.measuring) return false;
        const room = runner.heightAt(self.at) - runner.framesAround(self.i, self.at.column)[1] - self.at.y;
        const own = runner.list.wholeFrom(self.i, runner.list.flows.items[self.id].last);
        const whole = own.height;
        if (whole <= room + tiny) return false;
        // (Lines are parted where a box that is not to be parted was already, beside them: that is the worse break, and what keeps lines together is given up first (4.4). Chrome 160, and WPT css-multicol/multicol-nested-015.html.)
        if (own.least <= room + tiny) {
            const begins = self.at.column - self.at.column % runner.per_fold;
            const tallies = runner.tallies.items;
            for (tallies[@min(begins, tallies.len)..@min(self.at.column, tallies.len)]) |*one| if (Appeal.few_lines.isBetterThan(one.appeal)) return false;
        }
        if (self.at.column % runner.per_fold == 0) {
            if (self.at.column == 0 and self.id == 0) runner.first_lack = whole - room;
            return false;
        }
        const fold = self.at.column / runner.per_fold + 1;
        const to: Place = .{ .row = self.at.row, .column = fold * runner.per_fold };
        if (fold >= @max(1, runner.folds.len)) {
            runner.wants_higher = true;
            return false;
        }
        if (@min(runner.heightAt(to), if (fold + 1 == runner.folds.len) runner.higher.? else inf) <= runner.heightAt(self.at) + tiny) return false;
        const breaks = runner.list.flows.items[self.id].breaks.items;
        if (breaks.len == 0) return false;
        const last = &breaks[breaks.len - 1];
        if (last.unit != self.i or !last.to.isIn(self.at)) return false;
        last.to = to;
        runner.leapt = @max(runner.leapt, whole);
        try runner.fill(to);
        self.at = to.down(runner.framesAround(self.i, to.column)[0]);
        return true;
    }

    /// A break is asked for before `unit`.
    fn breakAsked(self: *Walk, unit: *const Unit) Allocator.Error!void {
        const runner = self.runner;
        const from = unit.top - unit.margin;
        const above = self.at.down(@max(0, from - self.y));
        const height = runner.heightAt(self.at);
        const frames = [2]f64{ runner.framesAround(self.i, self.at.column + 1)[0], runner.framesAround(self.i, self.at.column)[1] };
        try runner.fill(self.at.down(frames[1]));
        // (One without a height ends nowhere, and is as high as what is in it: columns.zig `stitch`.)
        try runner.endColumn(self.id, self.i, above, if (height == inf) above.y + frames[1] else @max(height, self.at.y + frames[1]), from);
        self.out.breaks(self.at, self.start, .perfect, inf);
        self.at = self.at.nextColumn();
        if (runner.list.is_paper and self.id == 0) if (runner.list.sides.get(self.i)) |is_right| if (runner.list.tree.sheets.?.isRight(self.at.column) != is_right) {
            runner.list.tree.sheets.?.leaveBlank(self.at.column);
            try runner.endColumn(self.id, self.i, self.at, runner.heightAt(self.at), from);
            self.at = self.at.nextColumn();
        };
        self.at = self.at.down(frames[0]);
        self.y = from;
        self.fresh = self.i;
        self.asked = self.i;
        self.asked_floats = runner.floats.items.len;
        self.is_empty = false;
        self.is_new = true;
        self.early.appeal = .none;
    }

    /// Whether the distance above `unit` goes on in the next column, where the unit would begin at `here`, behind the end of this one: what a float takes
    /// that it is below, and the margin of an item that begins in this column.
    fn goesOnAbove(self: *const Walk, unit: *const Unit, here: Place, height: f64) bool {
        return switch (unit.above) {
            .float, .space => true,
            .item => here.y - self.runner.list.tree.get(unit.box).margin[top] <= height + tiny,
            .other, .margins => false,
        };
    }

    /// The column ends in the distance above `unit`.
    fn leaveColumn(self: *Walk, unit: *const Unit, height: f64) Allocator.Error!void {
        self.y = @min(unit.top, self.y + height - self.at.y);
        const whole = self.runner.heightAt(self.at);
        try self.runner.endColumn(self.id, self.i, self.at, if (whole == inf) self.at.y + self.runner.framesAround(self.i, self.at.column)[1] else whole, self.y);
        self.out.breaks(self.at, self.start, .perfect, inf);
        self.at = self.runner.behind(self.at, self.i);
        self.fresh = self.i;
        self.early.appeal = .none;
    }

    /// A line that goes to the next column for a float may leave too few above it, as one does that has no room: where the column ends then (CSS
    /// Fragmentation 3 3.3).
    fn leavesTooFew(self: *const Walk, unit: *const Unit, below: ?Place, here: Place, height: f64) ?Choice {
        if (unit.kind != .line or unit.above != .float) return null;
        if (!(if (below) |place| place.column > self.at.column else here.y > height + tiny)) return null;
        // (There is no gap above the first one if the float is not in this column: it is where a break above the first thing in a box would be.)
        const last_resort: Choice = .{ .unit = self.i, .appeal = .last_resort };
        const float = self.i -| 1;
        if (unit.count == 0 and self.units[float].kind == .beside and self.runner.places[float].column > self.at.column and self.at.y > self.runner.topFor(self.i, self.at.column) and self.runner.isBetter(self.early, last_resort)) return self.runner.asEarly(self.early, self.i);
        const choice = self.choose(self.at, height) orelse return null;
        return if (choice.unit == self.i) null else choice;
    }

    fn choose(self: *const Walk, here: Place, height: f64) ?Choice {
        return self.runner.choose(self.id, self.i, here, height, self.fresh, self.pushed, self.early);
    }

    /// `choice` is the best place so far, if none is better: of two that are as good it is the last one.
    fn offer(self: *Walk, choice: Choice) void {
        if (!self.runner.isBetter(self.early, choice)) self.early = choice;
    }

    /// The column ends, and the next one begins with the unit that it ends before.
    fn endColumn(self: *Walk, full: Full) Allocator.Error!void {
        const runner = self.runner;
        const chosen = full.choice.unit;
        const unit = &self.units[chosen];
        if (chosen == self.asked and chosen == self.fresh) return self.cutMargin(full.here, unit);
        const appeal: Appeal = if (full.choice.is_early) .perfect else full.choice.appeal;
        try runner.tally(full.here, full.lack, Runner.unless(runner.isAvoided(unit.avoid), appeal));
        self.out.breaks(full.here, self.start, runner.appealIn(.{ .unit = chosen, .appeal = appeal }, self.around), full.lack);
        const height = runner.heightAt(full.here);
        const stops = if (chosen == self.i) full.here.y else runner.places[chosen].y;
        // What goes on in the next column fills this one, but where its last padding does not fit: it ends where its contents do.
        const above = if (chosen > self.fresh) runner.ends[chosen - 1].y else self.at.y;
        const frame = runner.framesAround(chosen, full.here.column)[1];
        const filled = @max(above + frame, if (unit.kind == .end) @min(stops + frame, height) else height);
        const column: Place = .{ .row = full.here.row, .column = full.here.column, .y = stops };
        self.y = unit.top - unit.marginKept();
        try runner.endColumn(self.id, chosen, column, filled, self.y);
        self.at = runner.behind(column, chosen);
        self.i = chosen;
        self.fresh = chosen;
        self.pushed = chosen;
        self.is_empty = true;
        self.is_new = true;
        self.early.appeal = .none;
    }

    /// `unit` has no room below its margin, which is kept behind the break that was asked for before it ("margins after the break are preserved", CSS
    /// Fragmentation 3 5.2), and nothing else is above it. The text ends there: the margin goes, as at any other break, and the unit begins where the column
    /// does. So no column is left empty, and none ends in a box that is not to be parted. (Firefox 162 and Safari 27.3 have it there too, for they keep no
    /// such margin; Chrome 160 leaves the column empty for a picture, and parts a box that says `break-inside: avoid`.)
    fn cutMargin(self: *Walk, here: Place, unit: *const Unit) void {
        const breaks = self.runner.list.flows.items[self.id].breaks.items;
        breaks[breaks.len - 1].from = unit.top;
        self.runner.floats.shrinkRetainingCapacity(self.asked_floats);
        self.at = .{ .row = here.row, .column = here.column, .y = self.runner.framesAround(self.asked, here.column)[0] };
        self.y = unit.top;
        self.i = self.asked;
        self.asked = no_unit;
        self.early.appeal = .none;
    }

    /// The unit that comes next stands from `here` to `end`.
    fn keep(self: *Walk, unit: *const Unit, here: Place, end: Place) Allocator.Error!void {
        const runner = self.runner;
        const i = self.i;
        runner.places[i] = here;
        runner.ends[i] = end;
        if (unit.kind == .begin) {
            runner.lows[i] = end;
            runner.far[i] = .{ .row = here.row, .column = here.column };
            runner.stuck_from[i] = @intCast(runner.stuck.items.len);
        }
        if (unit.kind == .solid and unit.floats_below > 0) {
            const low = end.down(unit.floats_below);
            try runner.floats.append(runner.list.scratch, .{ .y = unit.bottom + unit.floats_below, .place = low });
            try runner.fill(low);
            runner.holds(unit.parent, low);
            // (They are parted as little as the box is, and stick out of the column as that would.)
            if (low.y > runner.heightAt(low) + tiny and !runner.is_placing) {
                runner.ends[i] = low;
                try runner.sticks(i, low);
            }
        }
        // For what is below a box that began in another column no place in it is one for a break any more.
        if (unit.kind == .end) {
            if (unit.link < self.fresh) self.early.appeal = .none else if (self.units[unit.link].how == .row) self.leaveItem(unit.link);
        }
        // (The margins in a formatting context of its own are at no break above it.)
        if (end.y > here.y or (unit.kind == .begin and unit.holds)) self.is_empty = false;
        if (end.y > here.y) self.is_new = false;
        const frame = runner.framesAround(i, end.column)[1];
        if (end.y > runner.heightAt(end) - frame + tiny) switch (unit.kind) {
            .line, .solid, .frame => if (runner.is_placing) {
                try runner.tally(end, end.y - runner.heightAt(end) + frame, .last_resort);
                runner.placed.violates = true;
            } else try runner.sticks(i, end),
            .begin, .end => if (!runner.is_placing and end.y > here.y) try runner.sticks(i, end),
            else => {},
        };
        try runner.fill(end);
        self.at = end;
        self.y = unit.bottom;
        self.i += 1;
        // (No box that is all here is parted later for what comes after it, but between two that are in it.)
        switch (unit.kind) {
            .begin, .solid, .frame => if (here.y > unit.marginKept() + runner.topFor(i, here.column) and !unit.stays) self.offer(.{ .unit = i, .appeal = unit.appeal }),
            // (None is at the top of a column: the next one would begin with the same line, and end there too.)
            .line => if (runner.amongLines(i, self.fresh)) |place| if (runner.places[place.unit].y > runner.topFor(place.unit, here.column)) self.offer(place),
            else => {},
        }
        if (unit.kind == .begin and unit.how == .row) try self.items.append(runner.list.scratch, .{ .begin = i, .early = self.early });
    }

    /// The item that unit `begin` begins is done. (Those that a column has ended before began again since.)
    fn leaveItem(self: *Walk, begin: u32) void {
        while (self.items.pop()) |one| if (one.begin == begin) {
            self.early = one.early;
            return;
        };
    }

    /// A unit that no column ends in.
    fn putWhole(self: *Walk, unit: *const Unit, from: Place, column: f64) Allocator.Error!void {
        const runner = self.runner;
        const height = if (unit.kind == .end and runner.isHigh(unit.link)) runner.heightFor(unit.link, from, runner.framesAround(self.i, from.column)[1]) else column;
        const box = runner.list.tree.get(unit.box);
        const size = unit.size();
        var here = from;
        // CSS Inline 3 6.2: `text-box-trim` is of the first line and the last one "of every column in the multi-column container".
        const is_trimmed = runner.trims.any() and unit.kind == .line and self.id == 0;
        const trimmed = if (is_trimmed) runner.trimmedOf(self.i) else .{ 0, 0 };
        if (is_trimmed and self.is_new and here.y <= tiny) here.y -= trimmed[0];
        // (The spacing below the last row ends with the column, as a margin does: the table's own frame is right above that then.)
        if (here.y > self.at.y and here.y + size > height and runner.isBelowRows(unit)) here.y = @max(self.at.y, height - size);
        var end = here.down(size);
        if (runner.measuring) {
            const frames = runner.framesAround(self.i, here.column);
            runner.tallest = @max(runner.tallest, runner.unparted(self.id, unit) + frames[0] + frames[1]);
            // (One that a box across has parted is parted. And what is in it may go on below its own height.)
            if (unit.kind == .end and runner.list.avoidsBreak(box) and runner.places[unit.link].row == here.row) {
                const begins = runner.places[unit.link];
                runner.tallest = @max(runner.tallest, runner.highestPiece(begins, end));
                if (runner.isHigh(unit.link) and runner.ends[unit.link + 1].isIn(begins)) runner.tallest = @max(runner.tallest, runner.ends[unit.link + 1].y - begins.y);
            }
        }
        if (unit.kind == .end and size <= 0) {
            // The margins at the end of a box that has nothing below them end with the column. (But one of an item is in its row, which
            // goes on in the next one with it. So in Chrome 160, Firefox 162 and Safari 27.3.)
            if (here.y > height and !box.isItemContainer()) {
                here.y = @max(self.at.y, height);
                end = here;
            }
        } else if (end.y - trimmed[1] > height + tiny) {
            if (unit.kind == .end and box.part() == .cell) {
                // A cell is not parted for its border and its padding below: it sticks out with them, and its row goes to the next column if that may be. So a
                // row of two lines stays one. (Chrome 160 and Firefox 162 the same; Safari 27.3 parts it there.)
                self.out.breaks(here, self.start, .last_resort, end.y - height);
            } else {
                // (What is below something of the box that goes on in the next column goes there too.)
                const goes_on = unit.kind == .end and runner.goesOn(unit.link, here);
                const choice: ?Choice = if (goes_on) .{ .unit = self.i, .appeal = .perfect } else self.choose(here, height);
                if (choice) |own| return self.endColumn(.{ .here = here, .choice = own, .lack = runner.lackOf(self.i, here, height) });
                // What is higher than a sheet of paper goes on in the next one all the same, as Chrome 160, Firefox 162 and Safari 27.3 print it.
                if (runner.list.is_paper and (unit.kind == .solid or unit.kind == .line)) end = try runner.slice(self.id, self.i, here, size);
            }
        }
        // (The column ends with a line that has room for its letters alone.)
        if (is_trimmed and trimmed[1] > 0 and end.y > height) end.y = @max(height, end.y - trimmed[1]);
        return self.keep(unit, here, end);
    }

    /// What there is of a box's height below its contents: a column may end anywhere in it.
    fn putRest(self: *Walk, unit: *const Unit, column: f64) Allocator.Error!void {
        const runner = self.runner;
        const height = if (unit.link != no_unit) runner.heightFor(unit.parent, self.at, runner.framesAround(self.i, self.at.column)[1]) else column;
        const i = self.i;
        const flow = &runner.list.flows.items[self.id];
        const is_item = unit.parent == flow.first;
        // (Not behind a break before all of it, which a higher one has too: `Runner.stretch`.)
        const is_parted = flow.breaks.items.len != 0 and flow.breaks.items[flow.breaks.items.len - 1].unit == i;
        if (is_item and !is_parted) flow.filled_to, flow.filled_y = .{ self.at, self.y };
        const least = if (is_item and flow.least > 0) flow.least else if (unit.most) |most| @max(unit.margin, @min(most, runner.takenOf(unit.parent, runner.ends[unit.link]))) else unit.margin;
        const margins = if (self.is_empty and self.fresh == i) 0 else unit.margin_above;
        // (What ends its contents may stick out of it. And the margins there end with the column.)
        var here = if (unit.fills) runner.back(self.at, runner.takenOf(unit.parent, self.at) - unit.margin, runner.frames(unit.parent)) else self.at.down(@min(margins, unit.bottom - self.y));
        if (margins > 0 and here.y > height) here.y = @max(self.at.y, height);
        if (margins < 0) here.y = @max(here.y, @min(0, self.at.y));
        const end = here.down(@max(0, if (unit.is_below) least else least - runner.takenOf(unit.parent, here)));
        // (Where nothing of it is left there is no break in it, whatever sticks out above.)
        if (end.y <= height + tiny or end.y <= here.y + tiny) return self.keep(unit, here, end);
        const lack = end.y - @max(here.y, height) + runner.frameBelow(i);
        if (here.y >= height - tiny) {
            const choice = self.choose(here, height) orelse return self.keep(unit, here, end);
            return self.endColumn(.{ .here = here, .choice = choice, .lack = lack });
        }
        const inside: Choice = .{ .unit = i, .appeal = .perfect };
        if (runner.isBetter(self.early, inside) and runner.steps < runner.most_steps) return self.endColumn(.{ .here = here, .choice = runner.asEarly(self.early, i), .lack = lack });
        self.out.breaks(here, self.start, runner.appealIn(inside, self.around), lack);
        runner.places[i] = here;
        runner.ends[i] = try runner.part(self.id, i, here, end.y - here.y, runner.isAvoided(unit.avoid));
        self.at = runner.ends[i];
        self.y = unit.bottom;
        try runner.fill(self.at);
        self.fresh = i;
        self.is_empty = false;
        self.is_new = false;
        self.early.appeal = .none;
        self.i += 1;
    }

    /// What is in a container in this one's columns fills its own there: as far as this column goes, and then as far as the next one does.
    fn putColumns(self: *Walk, unit: *const Unit, here: Place, height: f64) Allocator.Error!void {
        const runner = self.runner;
        const i = self.i;
        const inner = &runner.inner[unit.link];
        const frames = runner.framesAround(i, here.column);
        const out = try inner.fold(runner, here, frames);
        if (runner.measuring) runner.tallest = @max(runner.tallest, inner.tallest);
        const lack = out.lack;
        if ((out.folds != 0 or out.appeal != .perfect) and here.y > frames[0] + tiny and runner.steps < runner.most_steps) {
            // Before all of it, if nothing of it has room here, or if there is a better place than those in it.
            const inside: Choice = .{ .unit = i, .appeal = out.appeal };
            if (out.appeal == .last_resort or runner.isBetter(self.early, inside)) if (self.choose(here, height)) |choice| return self.endColumn(.{ .here = here, .choice = choice, .lack = lack });
        }
        runner.places[i] = here;
        var at = here;
        // (A column of the inner container that ends where it should not asks for no higher one of this: four lines in two columns of two are one in each, in
        // Chrome 160, Firefox 162 and Safari 27.3.)
        for (0..out.folds) |_| {
            try runner.tally(at, lack, Runner.unless(runner.isAvoided(unit.avoid), .perfect));
            self.out.breaks(at, self.start, runner.appealIn(.{ .unit = i, .appeal = out.appeal }, self.around), lack);
            try runner.endColumn(self.id, i, at, runner.heightAt(at), unit.bottom);
            at = at.nextColumn();
        }
        at.y = if (out.folds == 0) here.y + out.y else frames[0] + out.y;
        runner.ends[i] = at;
        try runner.fill(at);
        // (The container has a piece in each column that something in it is in, with no height where it has ended.)
        if (out.low.column > out.folds) {
            const low: Place = .{ .row = here.row, .column = here.column + out.low.column };
            try runner.fill(low);
            runner.reaches(unit.parent, low);
        } else if (out.low.column == out.folds and out.low.y > out.y) try runner.fill(at.down(out.low.y - out.y));
        runner.placed = runner.placed.with(out.placed_asks);
        if (out.first_lack > tiny and runner.isFirstIn(unit.parent, here)) try runner.tally(here, out.first_lack, .avoided);
        if (out.placed_low.column > out.folds or out.placed_low.y > out.y) try runner.fill(.{ .row = here.row, .column = here.column + out.placed_low.column, .y = if (out.placed_low.column == 0) here.y + out.placed_low.y else frames[0] + out.placed_low.y });
        self.at = at;
        self.y = unit.bottom;
        if (out.folds != 0) {
            self.fresh = i + 1;
            self.early.appeal = .none;
        }
        self.is_empty = false;
        self.is_new = false;
        self.i += 1;
    }

    /// The floats in a box that holds them: it goes on in as many columns as they do, and is in each down to the end of that.
    fn putBelow(self: *Walk, unit: *const Unit) Allocator.Error!void {
        const runner = self.runner;
        var here = self.at;
        // (Those that the box holds, or the ones that its last line is cleared of: column_units.zig `putBox`.)
        const low = if (runner.list.units.items[unit.parent].fills) runner.lows[unit.parent] else runner.belowFloats(unit.top, here) orelse here;
        while (low.row == here.row and here.column < low.column) : (here = runner.behind(here, self.i)) {
            // (Or as far as what is in it, where nothing says how high that is, or where it is clipped and so goes on below the end.)
            const whole = runner.wholeAt(here);
            const filled = here.y + runner.framesAround(self.i, here.column)[1];
            try runner.endColumn(self.id, self.i, here, if (whole == inf) filled else if (runner.heightAt(here) == inf) @max(whole, filled) else whole, unit.top);
            self.out.breaks(here, self.start, .perfect, inf);
            self.fresh = self.i;
            self.early.appeal = .none;
        }
        return self.keep(unit, here, here.later(low));
    }

    /// A float begins at `from`, or in the next column, and what is below it in the list stands beside it.
    fn putFloat(self: *Walk, unit: *const Unit, from: Place) Allocator.Error!void {
        const runner = self.runner;
        const flow = &runner.list.flows.items[unit.link];
        const box = runner.list.tree.get(unit.box);
        var here = from;
        // (Below another float that may be a column behind what the text is in, and that has a height of its own.)
        const height = runner.heightAt(here) - runner.framesAround(self.i, here.column)[1];
        // One whose margin is not all there begins in the next one, with all of it; and one that nothing of has room, if there is something of it.
        if (here.y > runner.topFor(self.i, here.column) and (here.y + @max(0, box.margin[top]) > height + tiny or (here.y >= height - tiny and box.margin[top] + box.height + box.margin[bottom] > 0))) {
            try runner.tally(here, runner.lackOfFloat(unit, height), .perfect);
            here = runner.behind(here, self.i);
        }
        if (runner.pastEnd(unit, here, height)) here = runner.behind(here, self.i);
        // "The outer top of a floating box may not be higher than the top of any ... floated box generated by an element earlier in the source document" (CSS
        // 2 9.5.1), wherever a break has put that.
        if (unit.earlier != no_unit) here = here.later(runner.places[unit.earlier]);
        const own = (try runner.runBeside(unit.link, here, unit.top)).end;
        const end = here.later(own);
        runner.places[self.i] = here;
        runner.ends[self.i] = end;
        // (Its margin below ends with the column. One that a margin has above the top of that may end there with all of it.)
        var low = here.later(own.down(box.margin[bottom]));
        low.y = @min(low.y, @max(end.y, runner.heightAt(low)));
        try runner.floats.append(runner.list.scratch, .{ .y = flow.corner.y + box.height + box.margin[bottom], .place = low });
        try runner.fill(low);
        runner.holds(unit.parent, low);
        if (end.column != self.at.column) runner.reaches(unit.parent, end);
        self.i += 1;
    }

    /// The items of a row, or what is in a box whose height is its own, begin at `here`.
    fn putBeside(self: *Walk, unit: *const Unit, here: Place, height: f64) Allocator.Error!void {
        const runner = self.runner;
        // (Before the first of them, if that is as good.)
        if (here.y > runner.topFor(self.i, here.column)) self.offer(.{ .unit = self.i, .appeal = unit.appeal });
        const before = .{ if (here.column < runner.tallies.items.len) runner.tallies.items[here.column] else Runner.Tally{}, runner.used };
        const floats = runner.floats.items.len;
        const endless = runner.endless;
        errdefer runner.endless = endless;
        if (unit.how == .inside and runner.list.tree.get(self.units[unit.parent].box).style.frames_each_piece) try runner.knowsEnd(unit.parent, here);
        // "Fragmentation does not occur" in what a box clips below its end: what is there is seen nowhere. (So in Chrome 160, Firefox 162 and Safari 27.3.)
        if (unit.how == .inside) {
            var around_it = unit.parent;
            while (around_it != no_unit) : (around_it = self.units[around_it].parent) if (fragments.endsContents(runner.list.tree, self.units[around_it].box)) {
                runner.endless = @min(runner.endless, runner.lastOf(here, self.units[self.units[around_it].link].top - unit.top));
            };
        }
        var all: Runner.Flowed = .{ .end = here, .y = unit.bottom };
        var longest: u32 = unit.link;
        for (unit.link..unit.link + unit.count) |n| {
            const one = try runner.runBeside(@intCast(n), here, unit.top);
            if (all.end.isBefore(one.end)) {
                all.end = one.end;
                longest = @intCast(n);
            }
            if (one.broke) all.breaks(here, here, one.appeal, one.lack);
        }
        // (The columns that are chosen from now are those around what is clipped, and have an end.)
        runner.endless = endless;
        if (all.broke and runner.steps < runner.most_steps and (here.y >= height - tiny or runner.isBetter(self.early, .{ .unit = self.i, .appeal = all.appeal }))) {
            if (self.choose(here, height)) |choice| {
                // (What was in the columns behind this one is not, nor do the floats in it end where they did.)
                runner.floats.shrinkRetainingCapacity(floats);
                if (here.column < runner.tallies.items.len) {
                    runner.tallies.shrinkRetainingCapacity(here.column + 1);
                    runner.tallies.items[here.column], runner.used = before;
                }
                return self.endColumn(.{ .here = here, .choice = choice, .lack = all.lack });
            }
        }
        if (unit.how == .row and all.end.column != here.column) all.end = try runner.shrinkRow(unit, here, all.end);
        const goes_on = all.end.column != here.column;
        if (unit.how == .row and goes_on) try runner.stretchRow(unit, all.end);
        runner.places[self.i] = here;
        runner.ends[self.i] = all.end;
        if (all.end.column != self.at.column) runner.reaches(unit.parent, all.end);
        if (all.broke) self.out.breaks(here, self.start, if (runner.isClamped(unit.avoid, self.around)) all.appeal.worst(.avoided) else all.appeal, all.lack);
        if (unit.how == .row) {
            // It goes on in the columns that the longest of them does, and as far down in each as any.
            const breaks = &runner.list.flows.items[self.id].breaks;
            const lows = if (goes_on) try runner.lowsOf(unit, here, all.end) else &.{};
            for (runner.list.flows.items[longest].breaks.items) |one| if (one.to.column <= all.end.column) {
                const down = lows[one.to.column - 1 - here.column];
                try breaks.append(runner.list.scratch, .{ .unit = self.i, .bottom = down, .stops = down, .to = one.to, .from = one.from });
            };
            if (goes_on) {
                self.fresh = self.i + 1;
                self.early.appeal = .none;
            }
            self.at = all.end;
            self.y = unit.bottom;
            self.is_empty = false;
            self.is_new = false;
        }
        self.i += 1;
    }
};
