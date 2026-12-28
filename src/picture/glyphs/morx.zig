//! One letter for several as Apple's own fonts have it (`morx`; TrueType Reference Manual, "The 'morx' table", "The 'mort' table" and "Glyph Properties"): state machines that go over the letters of
//! a text, where OpenType has `GSUB`. Read for the emoji of macOS, whose families, flags and skin tones are said there alone.
//!
//! What is applied is what a text has without asking for it: contextual substitution, ligatures, and plain substitution, each where its feature is on by default. (TODO: the two others, which put
//! letters into another order and new ones between them; no emoji has them.)

const std = @import("std");
const bytes = @import("bytes.zig");
const Error = bytes.Error;
const u16At = bytes.u16At;
const u32At = bytes.u32At;

/// What is in the place of a letter that is a part of another one now.
const gone = 0xFFFF;

/// No text that is asked of is longer.
pub const most = 32;

/// The letters that a text of `letters` is shown by, into the front of `letters` itself: how many they are. As it was where the table is damaged.
pub fn applied(table: []const u8, letters: []u16) usize {
    if (letters.len == 0 or letters.len > most) return letters.len;
    var room: [most]u16 = undefined;
    const own = room[0..letters.len];
    @memcpy(own, letters);
    apply(table, own) catch return letters.len;
    var count: usize = 0;
    for (own) |letter| if (letter != gone) {
        letters[count] = letter;
        count += 1;
    };
    return count;
}

fn apply(table: []const u8, letters: []u16) Error!void {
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
            if (try u32At(part, 8) & flags != 0 and coverage >> 31 == 0) switch (@as(u8, @truncate(coverage))) {
                1, 2 => |kind| try run(own, letters, if (kind == 1) .contextual else .ligature, &steps),
                4 => for (letters) |*letter| if (letter.* != gone) {
                    letter.* = try valueOf(own, letter.*) orelse continue;
                },
                else => {},
            };
            part = try bytes.from(part, length);
        }
        chain = try bytes.from(chain, try u32At(chain, 4));
    }
}

/// The classes that are none of a letter's own.
const end_of_text = 0;
const out_of_bounds = 1;
const deleted = 2;

const Kind = enum { contextual, ligature };

fn run(table: []const u8, letters: []u16, kind: Kind, steps: *usize) Error!void {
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
    while (true) {
        if (steps.* == 0) return error.BadFont;
        steps.* -= 1;
        const class: usize = if (i == letters.len) end_of_text else if (letters[i] == gone) deleted else class: {
            const own = try valueOf(classes, letters[i]) orelse out_of_bounds;
            break :class if (own < count) own else out_of_bounds;
        };
        const size: usize = if (kind == .contextual) 8 else 6;
        const entry = try bytes.some(entries, size * @as(usize, try u16At(states, 2 * (state * count + class))), size);
        const flags = try u16At(entry, 2);
        switch (kind) {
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
        if (i == letters.len) return;
        state = try u16At(entry, 0);
        if (flags & 0x4000 == 0) i += 1;
    }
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
        try testing.expectEqualSlices(u16, case[1], letters[0..applied(table, letters[0..case[0].len])]);
    }
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    for (0..2000) |_| {
        const copy = try testing.allocator.dupe(u8, table);
        defer testing.allocator.free(copy);
        var letters = [_]u16{ 5, 6, 4, rand.int(u16), 5, 6 };
        const count = applied(@import("damage_test.zig").damage(copy, rand), &letters);
        try testing.expect(count <= letters.len);
    }
}
