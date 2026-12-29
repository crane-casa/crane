//! One letter for several as Apple's own fonts have it (`morx`; TrueType Reference Manual, "The 'morx' table", "The 'mort' table" and "Glyph Properties"): state machines that go over the letters of
//! a text, where OpenType has `GSUB`. Read for the emoji of macOS, whose families, flags and skin tones are said there alone, and for its fonts of Malayalam and Tibetan (syllables.zig).
//!
//! What is applied is what a text has without asking for it: each of the five kinds where its feature is on by default. How letters are put into another order and new ones between them is as HarfBuzz has it,
//! after whose code those two are written (src/hb-aat-layout-morx-table.hh of https://github.com/harfbuzz/harfbuzz at 15.2.0; THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers").

const std = @import("std");
const bytes = @import("bytes.zig");
const Error = bytes.Error;
const u16At = bytes.u16At;
const u32At = bytes.u32At;

/// What is in the place of a letter that is a part of another one now.
pub const gone = 0xFFFF;

/// No text that is asked of is longer.
pub const most = 96;

/// Letters on their way, each with the number of the character that it comes from.
pub const Row = struct {
    letters: [most]u16 = undefined,
    from: [most]u8 = undefined,
    len: usize = 0,
    /// Which way the text is read; the letters are as they are read.
    is_right_to_left: bool = false,

    pub fn add(self: *Row, letter: u16, from: u8) void {
        if (self.len == most) return;
        self.letters[self.len], self.from[self.len] = .{ letter, from };
        self.len += 1;
    }

    /// `new` stand at `at` from now on, and come from where `from` does.
    fn insert(self: *Row, at: usize, new: []const u8, from: u8) Error!void {
        const count = new.len / 2;
        if (self.len + count > most) return error.BadFont;
        std.mem.copyBackwards(u16, self.letters[at + count .. self.len + count], self.letters[at..self.len]);
        std.mem.copyBackwards(u8, self.from[at + count .. self.len + count], self.from[at..self.len]);
        for (0..count) |i| self.letters[at + i] = try u16At(new, 2 * i);
        @memset(self.from[at..][0..count], from);
        self.len += count;
    }

    fn turn(self: *Row) void {
        std.mem.reverse(u16, self.letters[0..self.len]);
        std.mem.reverse(u8, self.from[0..self.len]);
    }

    fn rotate(self: *Row, first: usize, end: usize, by: usize) void {
        std.mem.rotate(u16, self.letters[first..end], by);
        std.mem.rotate(u8, self.from[first..end], by);
    }

    fn swap(self: *Row, a: usize, b: usize) void {
        std.mem.swap(u16, &self.letters[a], &self.letters[b]);
        std.mem.swap(u8, &self.from[a], &self.from[b]);
    }
};

/// The letters that `row` is shown by. As it was where the table is damaged.
pub fn show(table: []const u8, row: *Row) void {
    var own = row.*;
    apply(table, &own) catch return;
    row.len = 0;
    for (own.letters[0..own.len], own.from[0..own.len]) |letter, from| if (letter != gone) row.add(letter, from);
}

/// The letters that a text of `letters`, which are as they are read, is shown by, into the front of `letters` itself: how many they are, which is no more than they were.
pub fn applied(table: []const u8, letters: []u16, is_right_to_left: bool) usize {
    if (letters.len == 0 or letters.len > most) return letters.len;
    var row: Row = .{ .is_right_to_left = is_right_to_left };
    for (letters) |letter| row.add(letter, 0);
    show(table, &row);
    if (row.len > letters.len) return letters.len;
    @memcpy(letters[0..row.len], row.letters[0..row.len]);
    return row.len;
}

fn apply(table: []const u8, row: *Row) Error!void {
    // (So that no table makes much of a few letters.)
    var steps: usize = 100_000;
    var chain = try bytes.from(table, 8);
    for (0..@min(try u32At(table, 4), 64)) |_| {
        const flags = try u32At(chain, 0);
        const features = @as(usize, try u32At(chain, 8));
        var part = try bytes.from(chain, 16 +| 12 *| features);
        for (0..@min(try u32At(chain, 12), 1024)) |_| {
            const length = @as(usize, try u32At(part, 0));
            const coverage = try u32At(part, 4);
            const own = try bytes.some(part, 12, length -| 12);
            // (Those for lines that go down alone are none of a line's across.)
            if (try u32At(part, 8) & flags != 0 and coverage >> 31 == 0) {
                // From the left to the right as the letters stand, or the other way ("descending"), or as they are read ("logical order").
                const is_descending = coverage & 0x40000000 != 0;
                const is_turned = if (coverage & 0x10000000 != 0) is_descending else is_descending != row.is_right_to_left;
                if (is_turned) row.turn();
                switch (@as(u8, @truncate(coverage))) {
                    0 => try run(own, row, .order, &steps),
                    1 => try run(own, row, .contextual, &steps),
                    2 => try run(own, row, .ligature, &steps),
                    5 => try run(own, row, .insertion, &steps),
                    4 => for (row.letters[0..row.len]) |*letter| if (letter.* != gone) {
                        letter.* = try valueOf(own, letter.*) orelse continue;
                    },
                    else => {},
                }
                if (is_turned) row.turn();
            }
            part = try bytes.from(part, length);
        }
        chain = try bytes.from(chain, try u32At(chain, 4));
    }
}

/// The classes that are none of a letter's own.
const end_of_text = 0;
const out_of_bounds = 1;
const deleted = 2;

const Kind = enum { order, contextual, ligature, insertion };

fn run(table: []const u8, row: *Row, kind: Kind, steps: *usize) Error!void {
    const count = @as(usize, try u32At(table, 0));
    const classes = try bytes.from(table, try u32At(table, 4));
    const states = try bytes.from(table, try u32At(table, 8));
    const entries = try bytes.from(table, try u32At(table, 12));
    if (count < 4) return error.BadFont;
    var state: usize = 0;
    var i: usize = 0;
    var mark: ?usize = null;
    var stack: [most]usize = undefined;
    var depth: usize = 0;
    var last: usize = 0;
    while (true) {
        if (steps.* == 0) return error.BadFont;
        steps.* -= 1;
        const letters = row.letters[0..row.len];
        const class: usize = if (i == letters.len) end_of_text else if (letters[i] == gone) deleted else class: {
            const own = try valueOf(classes, letters[i]) orelse out_of_bounds;
            break :class if (own < count) own else out_of_bounds;
        };
        const size: usize = switch (kind) {
            .order => 4,
            .ligature => 6,
            .contextual, .insertion => 8,
        };
        const entry = try bytes.some(entries, size * @as(usize, try u16At(states, 2 * (state * count + class))), size);
        const flags = try u16At(entry, 2);
        switch (kind) {
            .order => {
                if (flags & 0x8000 != 0) mark = i;
                if (flags & 0x2000 != 0) last = @min(i + 1, letters.len);
                if (flags & 0xF != 0 and (mark orelse 0) < last) exchange(row, mark orelse 0, last, @truncate(flags));
            },
            .insertion => {
                const all = try bytes.from(table, try u32At(table, 16));
                const here = i;
                for ([2]usize{ 6, 4 }, [2]u16{ flags & 0x1F, flags >> 5 & 0x1F }, [2]bool{ flags & 0x400 != 0, flags & 0x800 != 0 }) |at, how_many, is_before| {
                    const which = try u16At(entry, at);
                    if (which == 0xFFFF) continue;
                    // The first is where the mark is, the second where the machine is.
                    const place = if (at == 6) mark orelse 0 else i;
                    const is_there = place < row.len;
                    const new = try bytes.some(all, 2 * @as(usize, which), 2 * @as(usize, how_many));
                    try row.insert(if (is_there and !is_before) place + 1 else @min(place, row.len), new, if (row.len == 0) 0 else row.from[@min(place, row.len - 1)]);
                    if (at == 6) {
                        i += how_many;
                        if (flags & 0x8000 != 0) mark = here;
                    } else if (flags & 0x4000 == 0) i += how_many;
                }
                if (flags & 0x8000 != 0) mark = here;
            },
            .contextual => {
                const lookups = try bytes.from(table, try u32At(table, 16));
                for ([2]?usize{ mark, if (i < letters.len) i else null }, [2]usize{ 4, 6 }) |place, at| {
                    const which = try u16At(entry, at);
                    if (which == 0xFFFF) continue;
                    const letter = &letters[place orelse continue];
                    if (letter.* == gone) continue;
                    letter.* = try valueOf(try bytes.from(lookups, try u32At(lookups, 4 * @as(usize, which))), letter.*) orelse continue;
                }
                if (flags & 0x8000 != 0 and i < letters.len) mark = i;
            },
            .ligature => {
                if (flags & 0x8000 != 0 and i < letters.len) {
                    // (The same letter is not taken twice.)
                    if (depth == 0 or stack[depth - 1] != i) {
                        if (depth == stack.len) return error.BadFont;
                        stack[depth] = i;
                        depth += 1;
                    }
                }
                if (flags & 0x2000 != 0) try join(table, letters, stack[0..depth], &depth, try u16At(entry, 4), steps);
            },
        }
        if (i == row.len) return;
        state = try u16At(entry, 0);
        if (flags & 0x4000 == 0) i += 1;
    }
}

/// One or two of the letters from `first` to `end` go from its beginning to its end, and one or two the other way, as `verb` says it.
fn exchange(row: *Row, first: usize, end: usize, verb: u4) void {
    // How many from the beginning, and how many from the end; 3: two that change places.
    const how = [16][2]u8{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 }, .{ 2, 0 }, .{ 3, 0 }, .{ 0, 2 }, .{ 0, 3 }, .{ 1, 2 }, .{ 1, 3 }, .{ 2, 1 }, .{ 3, 1 }, .{ 2, 2 }, .{ 3, 2 }, .{ 2, 3 }, .{ 3, 3 } };
    const left: usize, const right: usize = .{ @min(2, how[verb][0]), @min(2, how[verb][1]) };
    if (end - first < left + right) return;
    // "AB x CD": all of it to the left by two, and what was in the middle back.
    row.rotate(first, end, left);
    row.rotate(first, end - left, end - left - first - right);
    if (how[verb][0] == 3) row.swap(end - 1, end - 2);
    if (how[verb][1] == 3) row.swap(first, first + 1);
}

/// The letters of `stack` from the last one back, as the actions from `first` on have them: their numbers together say which letter stands for them.
fn join(table: []const u8, letters: []u16, stack: []const usize, depth: *usize, first: u16, steps: *usize) Error!void {
    const actions = try bytes.from(table, try u32At(table, 16));
    const components = try bytes.from(table, try u32At(table, 20));
    const ligatures = try bytes.from(table, try u32At(table, 24));
    var left = stack.len;
    var number: usize = 0;
    var action = @as(usize, first);
    while (true) : (action += 1) {
        if (steps.* == 0) return error.BadFont;
        steps.* -= 1;
        // (One that asks for more than there are has none.)
        if (left == 0) {
            depth.* = 0;
            return;
        }
        left -= 1;
        const own = try u32At(actions, 4 * action);
        const place = stack[left];
        if (letters[place] == gone) return error.BadFont;
        // (30 bits with a sign.)
        const offset: i32 = @as(i32, @bitCast(own << 2)) >> 2;
        const at = std.math.cast(usize, @as(i64, offset) + letters[place]) orelse return error.BadFont;
        number += try u16At(components, 2 * at);
        const is_last = own >> 31 != 0;
        if (is_last or own & 0x40000000 != 0) {
            letters[place] = try u16At(ligatures, 2 * number);
            // It is what may be a part of the next one.
            for (stack[left + 1 ..]) |other| letters[other] = gone;
            if (is_last) break;
        }
    }
    depth.* = left + 1;
}

/// What a lookup table has for `letter`; null for nothing.
fn valueOf(table: []const u8, letter: u16) Error!?u16 {
    const format = try u16At(table, 0);
    switch (format) {
        0 => return try u16At(table, 2 + 2 * @as(usize, letter)),
        2, 4, 6 => {
            const size = @as(usize, try u16At(table, 2));
            var least: usize = 0;
            var end: usize = try u16At(table, 4);
            if (size < if (format == 6) @as(usize, 4) else 6) return error.BadFont;
            while (least < end) {
                const middle = (least + end) / 2;
                if (try u16At(table, 12 + size * middle) < letter) least = middle + 1 else end = middle;
            }
            const unit = bytes.some(table, 12 + size * least, size) catch return null;
            if (least >= try u16At(table, 4)) return null;
            if (format == 6) return if (try u16At(unit, 0) == letter) try u16At(unit, 2) else null;
            const from = try u16At(unit, 2);
            if (from > letter) return null;
            const value = try u16At(unit, 4);
            return if (format == 2) value else try u16At(table, @as(usize, value) + 2 * @as(usize, letter - from));
        },
        8 => {
            const from = try u16At(table, 2);
            return if (letter < from or letter - from >= try u16At(table, 4)) null else try u16At(table, 6 + 2 * @as(usize, letter - from));
        },
        10 => {
            if (try u16At(table, 2) != 2) return error.BadFont;
            const from = try u16At(table, 4);
            return if (letter < from or letter - from >= try u16At(table, 6)) null else try u16At(table, 8 + 2 * @as(usize, letter - from));
        },
        else => return error.BadFont,
    }
}

test "two letters are one by a state machine, a third is taken away, and a damaged table changes nothing" {
    const testing = std.testing;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const table = try @import("made_fonts.zig").machine(arena);
    const Case = struct { []const u16, []const u16 };
    for ([_]Case{
        .{ &.{ 5, 6 }, &.{13} },
        .{ &.{ 5, 6, 5, 6, 7 }, &.{ 13, 13, 7 } },
        // Letter 4 is nothing.
        .{ &.{ 7, 4, 5, 4 }, &.{ 7, 5 } },
        .{ &.{ 6, 5 }, &.{ 6, 5 } },
        .{ &.{5}, &.{5} },
    }) |case| {
        var letters: [8]u16 = undefined;
        @memcpy(letters[0..case[0].len], case[0]);
        try testing.expectEqualSlices(u16, case[1], letters[0..applied(table, letters[0..case[0].len], false)]);
    }
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    for (0..2000) |_| {
        const copy = try testing.allocator.dupe(u8, table);
        defer testing.allocator.free(copy);
        var letters = [_]u16{ 5, 6, 4, rand.int(u16), 5, 6 };
        const count = applied(@import("damage_test.zig").damage(copy, rand), &letters, false);
        try testing.expect(count <= letters.len);
    }
}

test "one or two letters go from the beginning to the end and back" {
    const testing = std.testing;
    const wanted = [16][]const u8{ "ABxCD", "BxCDA", "DABxC", "DBxCA", "xCDAB", "xCDBA", "CDABx", "DCABx", "CDBxA", "DCBxA", "DxCAB", "DxCBA", "CDxAB", "CDxBA", "DCxAB", "DCxBA" };
    for (wanted, 0..) |own, verb| {
        errdefer std.debug.print("{d}\n", .{verb});
        var row: Row = .{};
        for ("-ABxCD-", 0..) |letter, i| row.add(letter, @intCast(i));
        exchange(&row, 1, 6, @intCast(verb));
        for (own, row.letters[1..6], row.from[1..6]) |letter, found, from| {
            try testing.expectEqual(letter, found);
            try testing.expectEqual(letter, "-ABxCD-"[from]);
        }
    }
    // Of fewer letters than it asks for it does nothing.
    var row: Row = .{};
    for ("AB") |letter| row.add(letter, 0);
    exchange(&row, 0, 2, 15);
    try testing.expectEqualSlices(u16, &.{ 'A', 'B' }, row.letters[0..row.len]);
}

test "a letter is put behind another one, or before it, and comes from where that does" {
    const testing = std.testing;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const Bytes = @import("made_fonts.zig").Bytes;
    // Letter 5 is of class 4, and gets letter 9, or 9 and 8.
    for ([_]u16{ 1 << 5, 1 << 5 | 0x800, 2 << 5, 2 << 5 | 0x800 }, [_][]const u16{ &.{ 7, 5, 9, 7 }, &.{ 7, 9, 5, 7 }, &.{ 7, 5, 9, 8, 7 }, &.{ 7, 9, 8, 5, 7 } }) |flags, wanted| {
        var table: Bytes = .{ .arena = state.allocator() };
        try table.int(u32, &.{ 5, 20, 40, 60, 76 });
        try table.int(u16, &.{ 6, 4, 1, 4, 0, 0, 5, 4, 0xFFFF, 0xFFFF });
        try table.int(u16, &.{ 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 });
        try table.int(u16, &.{ 0, 0, 0xFFFF, 0xFFFF, 0, flags, 0, 0xFFFF, 9, 8 });
        var row: Row = .{};
        for ([_]u16{ 7, 5, 7 }, 0..) |letter, i| row.add(letter, @intCast(i));
        var steps: usize = 1000;
        try run(table.all.items, &row, .insertion, &steps);
        try testing.expectEqualSlices(u16, wanted, row.letters[0..row.len]);
        for (row.letters[0..row.len], row.from[0..row.len], 0..) |letter, from, i| try testing.expectEqual(@as(u8, if (i == 0) 0 else if (i == row.len - 1) 2 else 1), if (letter == 0) 9 else from);
        for (0..table.all.items.len) |end| {
            var again = row;
            run(table.all.items[0..end], &again, .insertion, &steps) catch {};
        }
    }
}

test "a machine goes over a text the way that it says: as it is read, or from the left to the right" {
    const testing = std.testing;
    const made = @import("made_fonts.zig");
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    // A beh, a lam and an alef, joined where the first of them comes first to the machine.
    const Case = struct { coverage: u32, is_right_to_left: bool, wanted: []const u16 };
    for ([_]Case{
        .{ .coverage = 0x40000000, .is_right_to_left = true, .wanted = &.{ 21, 51 } },
        .{ .coverage = 0, .is_right_to_left = true, .wanted = &.{ 23, 31, 40 } },
        .{ .coverage = 0, .is_right_to_left = false, .wanted = &.{ 21, 51 } },
        .{ .coverage = 0x40000000, .is_right_to_left = false, .wanted = &.{ 23, 31, 40 } },
        // "Logical order": as it is read, whichever way that is.
        .{ .coverage = 0x10000000, .is_right_to_left = true, .wanted = &.{ 21, 51 } },
        .{ .coverage = 0x50000000, .is_right_to_left = true, .wanted = &.{ 23, 31, 40 } },
    }) |case| {
        var letters = [_]u16{ 20, 30, 40 };
        const count = applied(try made.joinedLetters(state.allocator(), case.coverage), &letters, case.is_right_to_left);
        try testing.expectEqualSlices(u16, case.wanted, letters[0..count]);
    }
}
