//! In which order the texts of a line are written. Few readers look where letters stand: most take the order of the drawing for that of the text, and some (PDFKit, which Preview and Safari read with)
//! expect a line that is read from right to left as it stands, its left end first, and make a heap of its words otherwise. A list has the texts in the order of the page, the first one at the right then.
//! So where one of them goes to the left, the texts of its line are written from the left end on: a link, a number and what else stands among them where they stand, as browsers paint such a line.
//! What is drawn below them, a line under a link, stays below, and what goes over them stays over them.

const std = @import("std");
const dl = @import("display_list");
const sorting = @import("sorting");
const letters = @import("letters.zig");
const Reach = @import("reach.zig").Reach;
const Allocator = std.mem.Allocator;

pub const Line = struct {
    /// How many commands belong to it.
    len: usize,
    /// They, by their numbers in `commands`, as they are to be drawn; null: as they are. OWNED.
    order: ?[]const usize = null,
};

/// More commands than any line has: what is longer is written as it is.
const most = 512;

/// The line that begins with the text at `from`. `reaches`: how far each of `commands` goes.
pub fn of(allocator: Allocator, list: *const dl.List, commands: []const dl.Command, reaches: []const Reach, from: usize) Allocator.Error!Line {
    const first = &list.tables.glyphs[commands[from].index];
    const y = startOf(list, first).y;
    // (Almost every text goes to the right: that is seen without writing anything down.)
    var end = from;
    var count: usize = 0;
    var goes_left = false;
    var is_sorted = true;
    var before = -std.math.inf(f32);
    for (commands[from..@min(commands.len, from + most)], from..) |command, i| switch (command.op) {
        .glyphs => {
            const run = &list.tables.glyphs[command.index];
            // (What is raised or lowered in a line is on it. The next line is as far down as the letters are high, or nearly.)
            if (run.glyphs.len == 0 or @abs(startOf(list, run).y - y) >= 0.6 * @min(run.size, first.size)) break;
            const left = startOf(list, run).x;
            goes_left = goes_left or letters.runGoesLeft(list, run);
            is_sorted = is_sorted and left >= before;
            before = left;
            count += 1;
            end = i + 1;
        },
        .fill_rect, .fill_round_rect, .fill_ring, .fill_path, .stroke_path, .image, .link => {},
        else => break,
    };
    const len = end - from;
    if (!goes_left or is_sorted) return .{ .len = len };

    const order = try allocator.alloc(usize, len);
    errdefer allocator.free(order);
    var rest: std.ArrayList(usize) = .empty;
    defer rest.deinit(allocator);
    try rest.ensureTotalCapacity(allocator, len - count);
    // What is under all texts that it meets goes first, and what is over one of them last. What is over one and under another says that the line ends before that one.
    var under: usize = 0;
    var kept: usize = 0;
    const own = try allocator.alloc(usize, count);
    defer allocator.free(own);
    for (commands[from..end], reaches[from..end], from..) |command, *reach, i| {
        const is_over = for (rest.items) |other| {
            if (reaches[other].isUnder(reach)) break true;
        } else false;
        if (command.op == .glyphs) {
            if (is_over) {
                allocator.free(order);
                return .{ .len = 1 };
            }
            own[kept] = i;
            kept += 1;
        } else if (is_over or for (own[0..kept]) |text| {
            if (reaches[text].isUnder(reach)) break true;
        } else false) {
            rest.appendAssumeCapacity(i);
        } else {
            order[under] = i;
            under += 1;
        }
    }
    const By = struct {
        list: *const dl.List,
        commands: []const dl.Command,

        fn isBefore(self: @This(), a: usize, b: usize) bool {
            return self.leftOf(a) < self.leftOf(b);
        }

        fn leftOf(self: @This(), i: usize) f32 {
            return startOf(self.list, &self.list.tables.glyphs[self.commands[i].index]).x;
        }
    };
    // (Two at the same place, letters and the line around them, stay one on the other.)
    sorting.stable(usize, own, By{ .list = list, .commands = commands }, By.isBefore);
    @memcpy(order[under..][0..count], own);
    @memcpy(order[under + count ..], rest.items);
    return .{ .len = len, .order = order };
}

/// Where the leftmost letter of `run` stands, or the last one: a run goes one way.
fn startOf(list: *const dl.List, run: *const dl.GlyphRun) dl.Point {
    const places = dl.some(list.tables.glyph_places, run.glyphs);
    const a, const b = .{ places[0], places[places.len - 1] };
    return if (b.x < a.x) b else a;
}
