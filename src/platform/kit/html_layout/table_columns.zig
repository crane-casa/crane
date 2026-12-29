//! How wide the columns of a table are (CSS Tables 3 3.8, 3.9; CSS 2 17.5.2): what its
//! cells and its `col` elements ask for, and how the table's width is shared among
//! them. Numbers alone: the boxes are table.zig's.
//!
//! The text leaves out most of it ("the algorithm ... is not defined by this
//! specification", CSS 2 17.5.2.2) or has it as an issue. The steps here are what
//! Chrome 160 and Firefox 162 do, which agree in all but a few of the tables that
//! tests/html/sel667_tables.js asks for. They follow Blink's
//! third_party/blink/renderer/core/layout/table/table_layout_utils.cc at 5a0afccdbac6
//! (ComputeColumnConstraints, DistributeInlineSizeToComputedInlineSizeAuto,
//! DistributeColspanCellToColumnsFixed,
//! SynchronizeAssignableTableInlineSizeAndColumnsFixed) and its record of a column in
//! table_layout_algorithm_types.cc beside it, BSD-3-Clause: THIRD_PARTY_NOTICES.md.
//! Gecko's BasicTableLayoutStrategy.cpp and FixedTableLayoutStrategy.cpp (MPL-2.0) were
//! read for where the two differ.

const std = @import("std");
const sorting = @import("sorting");
const block = @import("block.zig");

const Allocator = std.mem.Allocator;

/// What a cell asks of the width of its border box, or a column of its own.
pub const Asked = struct {
    min: f64 = 0,
    max: f64 = 0,
    /// Of what all columns have together.
    percent: ?f64 = null,
    /// What `percent` leaves out of the cell: its borders and paddings, in fixed mode.
    frame: f64 = 0,
    /// A length says it.
    constrained: bool = false,

    /// The two of one column (3.8.3).
    fn join(self: *Asked, other: Asked) void {
        self.min = @max(self.min, other.min);
        self.max = if (self.constrained == other.constrained)
            @max(self.max, other.max)
        else if (self.constrained)
            @max(self.max, other.min)
        else
            @max(self.min, other.max);
        if (isMore(other.percent, self.percent)) {
            self.percent = other.percent;
            self.frame = other.frame;
        }
        self.constrained = self.constrained or other.constrained;
    }
};

fn isMore(a: ?f64, b: ?f64) bool {
    return (a orelse return false) > (b orelse return true);
}

pub const Column = struct {
    /// Null until something says it.
    min: ?f64 = null,
    max: ?f64 = null,
    percent: ?f64 = null,
    frame: f64 = 0,
    constrained: bool = false,
    /// `visibility: collapse`.
    hidden: bool = false,
    /// No cell begins in it and nothing says how wide it is: it is no column, and has
    /// no spacing (3.4 "Track merging"). In automatic mode alone.
    merges: bool = true,
    /// Of the cells that are in it alone.
    cells: ?Asked = null,

    /// As a `col` says it, or the `colgroup` that it is in (`width`): "outer min-content and outer max-content widths for" them (3.8.1).
    pub fn of(min: ?f64, own: ?f64, percent: ?f64, hidden: bool, fixed: bool) Column {
        const width: ?f64 = if (own) |w| @max(w, min orelse 0) else null;
        const part: ?f64 = if (percent) |p| (if (p > 0) p else null) else null;
        return .{ .min = min orelse 0, .max = width, .percent = part, .constrained = width != null, .hidden = hidden, .merges = !fixed and (width orelse 0) == 0 and part == null };
    }

    /// The cells that are in it alone ask for as much.
    fn hear(self: *Column, fixed: bool) void {
        const cell = self.cells orelse return;
        // "A cell in the first row with a value other than 'auto' for the 'width' property determines the width for that column", where no column element does
        // (CSS 2 17.5.2.1).
        if (self.constrained and fixed) return;
        self.merges = false;
        if (self.min) |min| {
            self.min = @max(min, cell.min);
            self.max = @max(self.max orelse 0, if (self.constrained and !cell.constrained) cell.min else cell.max, self.min.?);
        } else {
            self.min = cell.min;
            self.max = @max(cell.min, cell.max);
        }
        if (isMore(cell.percent, self.percent)) {
            self.percent = cell.percent;
            self.frame = cell.frame;
        }
        self.constrained = self.constrained or cell.constrained;
    }

    /// Its share of `width`, which all have together, and no less than its least width.
    fn shareOf(self: *const Column, width: f64) f64 {
        return @max(self.min orelse 0, self.percent.? * width / 100 + self.frame);
    }

    fn isFixed(self: *const Column) bool {
        return self.constrained and self.percent == null and self.max != null;
    }
};

/// A cell that is over more than one column.
pub const Wide = struct {
    asked: Asked,
    first: usize,
    count: usize,
};

pub const Columns = struct {
    list: []Column,
    /// `table-layout: fixed`, with a width.
    fixed: bool,
    /// `border-spacing` across.
    spacing: f64,

    /// A cell that is in column `index` alone asks for `asked`.
    pub fn hearCell(self: Columns, index: usize, asked: Asked) void {
        const own = &self.list[index].cells;
        if (own.*) |*before| before.join(asked) else own.* = asked;
    }

    /// What the columns are asked for together: by the cells in one alone (`hearCell`), and by those over more, each heard once those over fewer were.
    pub fn hear(self: Columns, wide: []Wide, scratch: Allocator) Allocator.Error!void {
        if (!self.fixed) for (wide) |*cell| self.keepOne(cell);
        for (self.list) |*column| column.hear(self.fixed);
        sorting.stable(Wide, wide, {}, struct {
            fn lessThan(_: void, a: Wide, b: Wide) bool {
                return if (a.count != b.count) a.count < b.count else a.first < b.first;
            }
        }.lessThan);
        const sizes = try scratch.alloc(f64, self.list.len);
        for (wide) |*cell| if (self.fixed) self.spreadEvenly(cell) else self.spread(cell, sizes);
        // They are no more than 100% together: those that come last give way (3.8.2), or all of them in fixed mode.
        var sum: f64 = 0;
        for (self.list) |*column| {
            if (column.percent) |percent| {
                if (!self.fixed) column.percent = @min(percent, 100 - sum);
                sum += column.percent.?;
            }
            column.min = column.min orelse 0;
            column.max = column.max orelse 0;
        }
        if (self.fixed and sum > 100) for (self.list) |*column| if (column.percent) |percent| {
            column.percent = percent * 100 / sum;
        };
    }

    /// One of the columns under a cell that is over several has to be there: the first that is not hidden.
    fn keepOne(self: Columns, cell: *const Wide) void {
        const own = self.under(cell);
        for (own) |*column| if (!column.hidden) {
            column.merges = false;
            return;
        };
        if (own.len != 0) own[0].merges = false;
    }

    fn under(self: Columns, cell: *const Wide) []Column {
        return self.list[@min(cell.first, self.list.len)..@min(cell.first + cell.count, self.list.len)];
    }

    /// The spacing between those columns, and how many they are.
    fn between(self: Columns, own: []const Column) struct { f64, f64 } {
        var count: f64 = 0;
        for (own) |*column| count += if (column.merges) 0 else 1;
        return .{ @max(0, count - 1) * self.spacing, count };
    }

    /// What `cell` asks for is shared among the columns under it as the width of a table is among all (3.8.3 has formulas of its own for it, which no
    /// browser has).
    fn spread(self: Columns, cell: *const Wide, sizes: []f64) void {
        const own = self.under(cell);
        const spacing, _ = self.between(own);
        for (own) |*column| {
            column.min = column.min orelse 0;
            column.max = column.max orelse 0;
        }
        if (cell.asked.percent) |percent| {
            // What the columns' own percentages leave of it goes to the ones without, by their largest widths.
            var rest = percent;
            var others: f64 = 0;
            var widths: f64 = 0;
            for (own) |*column| if (!column.merges) {
                if (column.percent) |p| rest -= p else {
                    others += 1;
                    widths += column.max.?;
                }
            };
            if (rest > 0 and others > 0) for (own) |*column| if (!column.merges and column.percent == null) {
                column.percent = if (widths > 0) rest * column.max.? / widths else rest / others;
            };
        }
        share(own, @max(0, cell.asked.min - spacing), true, sizes);
        for (own, sizes[0..own.len]) |*column, size| column.min = @max(column.min.?, size);
        share(own, @max(0, cell.asked.max - spacing), cell.asked.constrained, sizes);
        for (own, sizes[0..own.len]) |*column, size| column.max = @max(column.min.?, column.max.?, size);
    }

    /// The same in fixed mode: evenly, to those of which nothing else says it.
    fn spreadEvenly(self: Columns, cell: *const Wide) void {
        const own = self.under(cell);
        const spacing, const count = self.between(own);
        if (count == 0) return;
        const asked = &cell.asked;
        const min = if (asked.constrained) @max(0, asked.min - spacing) / count else 0;
        const max = @max(0, asked.max - spacing) / count;
        for (own) |*column| {
            if (column.min == null) {
                column.constrained = column.constrained or asked.constrained;
                column.min = min;
            }
            if (column.max == null) {
                column.constrained = column.constrained or asked.constrained;
                column.max = max;
            }
            if (column.percent == null and !column.constrained) if (asked.percent) |percent| {
                column.percent = percent / count;
            };
        }
    }

    /// The spacing around and between all of them.
    pub fn undivided(self: Columns) f64 {
        _, const count = self.between(self.list);
        return if (count == 0) 0 else (count + 1) * self.spacing;
    }

    /// How narrow the columns can be and how wide they are at the most, with their spacing (3.9.2: GRIDMIN and GRIDMAX). `by_percent`: a table is as wide as
    /// makes its percentages true, for the largest width.
    pub fn limits(self: Columns, by_percent: bool) block.Intrinsic {
        var out: block.Intrinsic = .{};
        // As wide as makes a column with a percentage as wide as it is at the most.
        var by_one: f64 = 0;
        var others: f64 = 0;
        var percents: f64 = 0;
        for (self.list) |*column| {
            const max = column.max.?;
            out.min += if (self.fixed and column.isFixed()) max else column.min.?;
            out.max += max;
            if (column.percent) |percent| {
                percents += percent;
                if (percent > 0 and max > 0) {
                    by_one = @max(by_one, (max - column.frame) * 100 / percent);
                    continue;
                }
            }
            others += max;
        }
        if (by_percent and percents > 0) {
            // ... and what is without one the rest.
            if (others > 0) by_one = @max(by_one, if (percents >= 100) as_wide_as_can_be else others * 100 / (100 - percents));
            out.max = @max(out.max, @min(by_one, as_wide_as_can_be));
        }
        const spacing = self.undivided();
        return .{ .min = out.min + spacing, .max = @max(out.min, out.max) + spacing };
    }

    /// Shares `width`, that of the grid with its spacing, among the columns (3.9.3).
    pub fn divide(self: Columns, width: f64, sizes: []f64) void {
        const room = @max(0, width - self.undivided());
        if (self.fixed) self.divideFixed(room, sizes) else share(self.list, room, true, sizes);
    }

    /// In fixed mode: those with a length first, then the ones with a percentage, and the rest evenly. Without such a rest they grow to the width. (One of no
    /// width is as an automatic one there: "columns of width 0 are treated as auto by all browsers", Blink.)
    fn divideFixed(self: Columns, width: f64, sizes: []f64) void {
        const Kind = enum { length, percent, nothing, automatic };
        const kindOf = struct {
            fn f(column: *const Column) Kind {
                if (column.percent != null) return .percent;
                if (!column.constrained) return .automatic;
                return if (column.max.? != 0) .length else .nothing;
            }
        }.f;
        var lengths: f64 = 0;
        var percents: f64 = 0;
        var counts: std.EnumArray(Kind, f64) = .initFill(0);
        for (self.list) |*column| {
            const kind = kindOf(column);
            counts.getPtr(kind).* += 1;
            switch (kind) {
                .length => lengths += column.max.?,
                .percent => percents += column.shareOf(width),
                .nothing, .automatic => {},
            }
        }
        const all: f64 = @floatFromInt(self.list.len);
        const grows = counts.get(.automatic) == 0;
        var left = width;
        if (lengths > 0) {
            const room = @max(0, width - percents);
            const scale = if (lengths > width or (grows and lengths < room)) room / lengths else 1;
            for (self.list, sizes) |*column, *size| if (kindOf(column) == .length) {
                size.* = column.max.? * scale;
                left -= size.*;
            };
        }
        // (What there is no room for has none.)
        left = @max(0, left);
        if (counts.get(.percent) > 0) {
            const room = left;
            const scale = if (percents > 0 and (percents > room or (grows and percents < room))) room / percents else 1;
            for (self.list, sizes) |*column, *size| if (kindOf(column) == .percent) {
                size.* = if (percents > 0) column.shareOf(width) * scale else room / counts.get(.percent);
                left -= size.*;
            };
        }
        const rest = @max(0, left);
        // (Asked once: a stripped test program on x86-64 loses a comparison of two floats that is used twice, GitHub #1861.)
        const of_nothing = if (counts.get(.nothing) == all) rest / all else 0;
        for (self.list, sizes) |*column, *size| switch (kindOf(column)) {
            .length, .percent => {},
            .nothing => size.* = of_nothing,
            .automatic => size.* = rest / counts.get(.automatic),
        };
    }
};

/// Wider than any table is.
pub const as_wide_as_can_be: f64 = 1_000_000;

/// Shares `asked` among `columns` in automatic mode (3.9.3 "Width distribution algorithm"): each of the "guesses" is a width that they have together - all at
/// their least, those with a percentage at that, those with a length at that, all at their most - and what is between two of them is shared by how far each
/// column is from the one to the other. What is more than the most goes to the automatic columns, else to those with a length (where `grows`), else to those
/// with a percentage, each by how wide it is.
fn share(columns: []const Column, asked: f64, grows: bool, sizes: []f64) void {
    var guesses: [4]f64 = @splat(0);
    var percents: f64 = 0;
    var lengths: f64 = 0;
    var automatic: f64 = 0;
    var counts: struct { percent: f64 = 0, length: f64 = 0, automatic: f64 = 0 } = .{};
    for (columns) |*column| if (!column.merges) {
        const min = column.min.?;
        const max = column.max.?;
        const shared = if (column.percent != null) column.shareOf(asked) else 0;
        guesses[0] += min;
        guesses[1] += if (column.percent != null) shared else min;
        guesses[2] += if (column.percent != null) shared else if (column.constrained) max else min;
        guesses[3] += if (column.percent != null) shared else max;
        if (column.percent) |percent| {
            percents += percent;
            counts.percent += 1;
        } else if (column.constrained) {
            lengths += max;
            counts.length += 1;
        } else {
            automatic += max;
            counts.automatic += 1;
        }
    };
    const width = @max(asked, guesses[0]);
    // What a sum is less than another by its last digits alone is as much.
    const hair = 1e-6;
    const above: ?usize = for (guesses, 0..) |guess, i| {
        if (guess >= width - hair) break i;
    } else null;
    for (columns, sizes[0..columns.len]) |*column, *size| {
        size.* = 0;
        if (column.merges) continue;
        const min = column.min.?;
        const max = column.max.?;
        const shared = if (column.percent != null) column.shareOf(width) else 0;
        const at = above orelse {
            const rest = width - guesses[3];
            size.* = if (column.percent != null) shared else max;
            if (counts.automatic > 0) {
                if (column.percent == null and !column.constrained) size.* += if (automatic > 0) rest * max / automatic else rest / counts.automatic;
            } else if (counts.length > 0 and grows) {
                if (column.percent == null) size.* += if (lengths > 0) rest * max / lengths else rest / counts.length;
            } else if (counts.percent > 0) {
                if (column.percent) |percent| size.* += if (percents > 0) rest * percent / percents else rest / counts.percent;
            }
            continue;
        };
        const values = [4]f64{
            min,
            if (column.percent != null) shared else min,
            if (column.percent != null) shared else if (column.constrained) max else min,
            if (column.percent != null) shared else max,
        };
        // (At the guess itself each is as wide as that says, to the last digit: a text has room for its last word.)
        if (at == 0 or width >= guesses[at] - hair) {
            size.* = values[at];
            continue;
        }
        const from = guesses[at - 1];
        size.* = values[at - 1] + (values[at] - values[at - 1]) * (width - from) / (guesses[at] - from);
    }
}
