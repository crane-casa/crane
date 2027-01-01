//! LLVM's bitstream, read and written a field at a time
//! (https://llvm.org/docs/BitCodeFormat.html, "Bitstream Format"): fixed and
//! variable-width fields, abbreviations, and blocks that begin and end on a word of
//! 32 bits. No more of it than Zig's compiler writes (std/zig/llvm/bitcode_writer.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Zeros after the text, so that a field is read as a whole word wherever it is.
pub const padding = 16;

/// `text` with the zeros after it, in memory of its own.
pub fn padded(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    const bytes = try gpa.alloc(u8, text.len + padding);
    @memcpy(bytes[0..text.len], text);
    @memset(bytes[text.len..], 0);
    return bytes;
}

pub const Reader = struct {
    /// The text and `padding` bytes of zeros.
    bytes: []const u8,
    /// The next bit.
    at: usize = 0,

    /// How many bits the text has.
    pub fn end(self: *const Reader) usize {
        return (self.bytes.len - padding) * 8;
    }

    /// What follows: 57 bits, or more. Past the end there are zeros.
    inline fn ahead(self: *const Reader) u64 {
        // A program's file has a billion bits: what cannot go wrong here is not looked at again.
        @setRuntimeSafety(false);
        const byte = @min(self.at >> 3, self.bytes.len - padding);
        return std.mem.readInt(u64, self.bytes[byte..][0..8], .little) >> @intCast(self.at & 7);
    }

    /// The next `n` bits, at most 64. Past the end: zeros, and `at` says so.
    pub inline fn bits(self: *Reader, n: u7) u64 {
        if (n > 57) return self.manyBits(n);
        @setRuntimeSafety(false);
        const value = self.ahead() & ((@as(u64, 1) << @intCast(n)) - 1);
        self.at += n;
        return value;
    }

    fn manyBits(self: *Reader, n: u7) u64 {
        const low = self.bits(32);
        return low | self.bits(n - 32) << 32;
    }

    /// A number in pieces of `n` bits, 2 to 32, whose highest bit says that another follows.
    pub inline fn vbr(self: *Reader, n: u7) error{Malformed}!u64 {
        @setRuntimeSafety(false);
        const more = @as(u64, 1) << @intCast(n - 1);
        const pieces = self.ahead();
        self.at += n;
        // Most numbers are one piece.
        const first = pieces & (more - 1);
        return if (pieces & more == 0) first else self.morePieces(n, first, pieces);
    }

    fn morePieces(self: *Reader, n: u7, first: u64, begun: u64) error{Malformed}!u64 {
        const more = @as(u64, 1) << @intCast(n - 1);
        var pieces = begun;
        var value = first;
        var left: u32 = 57 - n;
        var shift: u32 = n - 1;
        while (true) {
            if (left < n) {
                pieces = self.ahead();
                left = 57;
            } else pieces >>= @intCast(n);
            left -= n;
            self.at += n;
            const low = pieces & (more - 1);
            if (shift >= 64 or low >> @intCast(64 - shift) != 0) return error.Malformed;
            value |= low << @intCast(shift);
            if (pieces & more == 0) return value;
            shift += n - 1;
        }
    }

    pub fn alignWord(self: *Reader) void {
        self.at = std.mem.alignForward(usize, self.at, 32);
    }

    /// Bytes `from`..`to`, given as bits on whole bytes.
    pub fn slice(self: *const Reader, from: usize, to: usize) []const u8 {
        return self.bytes[from >> 3 .. to >> 3];
    }
};

pub const Writer = struct {
    gpa: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    pending: u64 = 0,
    /// How many bits of `pending` are taken, under 64.
    taken: u7 = 0,

    pub fn bits(self: *Writer, value: u64, n: u7) !void {
        if (n == 0) return;
        std.debug.assert(n == 64 or value >> @intCast(n) == 0);
        self.pending |= value << @intCast(self.taken);
        if (@as(u32, self.taken) + n < 64) {
            self.taken += n;
            return;
        }
        var word: [8]u8 = undefined;
        std.mem.writeInt(u64, &word, self.pending, .little);
        try self.bytes.appendSlice(self.gpa, &word);
        self.pending = if (self.taken == 0) 0 else value >> @intCast(@as(u7, 64) - self.taken);
        self.taken = @intCast(@as(u32, self.taken) + n - 64);
    }

    pub fn vbr(self: *Writer, value: u64, n: u7) !void {
        const more = @as(u64, 1) << @intCast(n - 1);
        var rest = value;
        while (rest >= more) {
            try self.bits((rest & (more - 1)) | more, n);
            rest >>= @intCast(n - 1);
        }
        try self.bits(rest, n);
    }

    /// Zeros up to the next word of 32 bits, and all that is pending written.
    pub fn alignWord(self: *Writer) !void {
        if (self.taken == 0) return;
        var word: [8]u8 = undefined;
        std.mem.writeInt(u64, &word, self.pending, .little);
        try self.bytes.appendSlice(self.gpa, word[0..if (self.taken <= 32) 4 else 8]);
        self.pending = 0;
        self.taken = 0;
    }

    /// The reader's bits `from`..`to`.
    pub fn copy(self: *Writer, reader: *const Reader, from: usize, to: usize) !void {
        var source: Reader = .{ .bytes = reader.bytes, .at = from };
        while (source.at < to) {
            const n: u7 = @intCast(@min(64, to - source.at));
            try self.bits(source.bits(n), n);
        }
    }

    /// Whole bytes, on a word.
    pub fn raw(self: *Writer, text: []const u8) !void {
        std.debug.assert(self.taken == 0);
        try self.bytes.appendSlice(self.gpa, text);
    }

    pub fn patchWord(self: *Writer, at: usize, value: u32) void {
        std.mem.writeInt(u32, self.bytes.items[at..][0..4], value, .little);
    }
};

/// One operand of an abbreviation.
pub const Operand = union(enum) { literal: u64, fixed: u7, vbr: u7, array, char6, blob };

/// The abbreviations of one block, by their numbers from 4 on.
pub const Abbreviations = struct {
    arena: Allocator,
    list: std.ArrayList([]const Operand) = .empty,
    /// Where the bytes of the last blob that was read stand.
    blob: struct { from: usize = 0, to: usize = 0 } = .{},

    /// Reads a definition, whose number (2) was read.
    pub fn define(self: *Abbreviations, reader: *Reader) !void {
        const count = try reader.vbr(5);
        if (count > 64) return error.Malformed;
        const operands = try self.arena.alloc(Operand, @intCast(count));
        for (operands) |*operand| {
            if (reader.bits(1) == 1) {
                operand.* = .{ .literal = try reader.vbr(8) };
                continue;
            }
            operand.* = switch (reader.bits(3)) {
                1 => .{ .fixed = try width(reader) },
                // One bit of each piece says that another follows: pieces of one have no room for a number, and never move on in it.
                2 => .{ .vbr = switch (try width(reader)) {
                    1 => return error.Malformed,
                    else => |n| n,
                } },
                3 => .array,
                4 => .char6,
                5 => .blob,
                else => return error.Malformed,
            };
        }
        try self.list.append(self.arena, operands);
    }

    fn width(reader: *Reader) !u7 {
        const n = try reader.vbr(5);
        return if (n <= 32) @intCast(n) else error.Malformed;
    }

    /// What `operands[i]` is written as. The compiler gives the number of an entry of a table
    /// just the bits that the table of the whole file asks for. A part is not to say how long
    /// that one is, so such a field is written with as many bits as its own number needs. It
    /// looks like any other with more than five bits, or eight in a list, so all of these are.
    fn written(operands: []const Operand, i: usize) Operand {
        const most: u7 = if (i > 0 and operands[i - 1] == .array) 8 else 5;
        return if (operands[i] == .fixed and operands[i].fixed > most) .{ .vbr = 6 } else operands[i];
    }

    /// Whether a record of abbreviation `id` is written with the bits that it was read from.
    pub fn sameBits(self: *const Abbreviations, id: u64) !bool {
        if (id == 3) return true;
        const operands = try self.of(id);
        return for (operands, 0..) |operand, i| {
            if (std.meta.activeTag(operand) != std.meta.activeTag(written(operands, i))) break false;
        } else true;
    }

    /// Writes the definitions of all of them, each with its number (2) of `block_width` bits.
    pub fn writeDefinitions(self: *const Abbreviations, writer: *Writer, block_width: u7) !void {
        for (self.list.items) |operands| {
            try writer.bits(2, block_width);
            try writer.vbr(operands.len, 5);
            for (0..operands.len) |i| {
                const operand = written(operands, i);
                try writer.bits(@intFromBool(operand == .literal), 1);
                switch (operand) {
                    .literal => |value| try writer.vbr(value, 8),
                    .fixed => |n| {
                        try writer.bits(1, 3);
                        try writer.vbr(n, 5);
                    },
                    .vbr => |n| {
                        try writer.bits(2, 3);
                        try writer.vbr(n, 5);
                    },
                    .array => try writer.bits(3, 3),
                    .char6 => try writer.bits(4, 3),
                    .blob => try writer.bits(5, 3),
                }
            }
        }
    }

    /// Reads the record of abbreviation `id`: its code first, then its values. A
    /// blob's bytes are passed over, and `blob` says where they are.
    pub fn read(self: *Abbreviations, from: *Reader, id: u64, gpa: Allocator, fields: *std.ArrayList(u64)) !void {
        // Nearly all of the tool's work is here.
        @setRuntimeSafety(false);
        fields.clearRetainingCapacity();
        var reader = from.*;
        defer from.at = reader.at;
        if (id == 3) {
            const first = try reader.vbr(6);
            const count = try reader.vbr(6);
            if (count > reader.end()) return error.Malformed;
            const values = try fields.addManyAsSlice(gpa, 1 + @as(usize, @intCast(count)));
            values[0] = first;
            for (values[1..]) |*value| value.* = try reader.vbr(6);
            return;
        }
        const operands = try self.of(id);
        try fields.ensureUnusedCapacity(gpa, operands.len);
        for (operands, 0..) |operand, i| switch (operand) {
            .literal => |value| fields.appendAssumeCapacity(value),
            .fixed => |n| fields.appendAssumeCapacity(reader.bits(n)),
            .vbr => |n| fields.appendAssumeCapacity(if (n == 0) 0 else try reader.vbr(n)),
            .char6 => fields.appendAssumeCapacity(reader.bits(6)),
            .array => {
                const count = try reader.vbr(6);
                if (count > reader.end() or i + 2 != operands.len) return error.Malformed;
                const values = try fields.addManyAsSlice(gpa, @intCast(count));
                switch (operands[i + 1]) {
                    .literal => |value| @memset(values, value),
                    .fixed => |n| for (values) |*value| {
                        value.* = reader.bits(n);
                    },
                    .vbr => |n| for (values) |*value| {
                        value.* = if (n == 0) 0 else try reader.vbr(n);
                    },
                    .char6 => for (values) |*value| {
                        value.* = reader.bits(6);
                    },
                    .array, .blob => return error.Malformed,
                }
                break;
            },
            .blob => try self.passBlob(&reader),
        };
        if (fields.items.len == 0) return error.Malformed;
    }

    /// The code of the record that begins where `reader` is, with its abbreviation's number of
    /// `block_width` bits.
    pub fn code(self: *const Abbreviations, reader: Reader, block_width: u7) !u64 {
        var r = reader;
        const id = r.bits(block_width);
        if (id == 3) return r.vbr(6);
        const operands = try self.of(id);
        return if (operands.len > 0) try scalar(&r, operands[0]) else error.Malformed;
    }

    /// The code of the record of abbreviation `id`, which is passed over.
    pub fn pass(self: *Abbreviations, reader: *Reader, id: u64) !u64 {
        if (id == 3) {
            const first = try reader.vbr(6);
            const count = try reader.vbr(6);
            if (count > reader.end()) return error.Malformed;
            for (0..@intCast(count)) |_| _ = try reader.vbr(6);
            return first;
        }
        const operands = try self.of(id);
        var first: ?u64 = null;
        for (operands, 0..) |operand, i| switch (operand) {
            .array => {
                const count = try reader.vbr(6);
                if (count > reader.end() or i + 2 != operands.len) return error.Malformed;
                if (first == null and count == 0) return error.Malformed;
                switch (operands[i + 1]) {
                    .fixed => |n| {
                        if (first == null) return error.Malformed;
                        reader.at += @as(usize, @intCast(count)) * n;
                    },
                    else => |each| for (0..@intCast(count)) |_| {
                        const value = try scalar(reader, each);
                        if (first == null) first = value;
                    },
                }
                break;
            },
            .blob => try self.passBlob(reader),
            else => {
                const value = try scalar(reader, operand);
                if (first == null) first = value;
            },
        };
        return first orelse error.Malformed;
    }

    fn of(self: *const Abbreviations, id: u64) ![]const Operand {
        return if (id >= 4 and id - 4 < self.list.items.len) self.list.items[@intCast(id - 4)] else error.Malformed;
    }

    fn passBlob(self: *Abbreviations, reader: *Reader) !void {
        const len = try reader.vbr(6);
        if (len > reader.end() / 8) return error.Malformed;
        reader.alignWord();
        self.blob = .{ .from = reader.at >> 3, .to = (reader.at >> 3) + @as(usize, @intCast(len)) };
        if (self.blob.to > reader.end() / 8) return error.Malformed;
        reader.at = self.blob.to * 8;
        reader.alignWord();
    }

    /// Writes the record `fields`, its code first, in abbreviation `id` and with that number
    /// of `block_width` bits before it. A value that the abbreviation has no room for is
    /// malformed.
    pub fn write(self: *const Abbreviations, writer: *Writer, block_width: u7, id: u64, fields: []const u64) !void {
        return self.writeWithBlob(writer, block_width, id, fields, null);
    }

    /// The same for a record that ends with bytes.
    pub fn writeWithBlob(self: *const Abbreviations, writer: *Writer, block_width: u7, id: u64, fields: []const u64, blob: ?[]const u8) !void {
        try writer.bits(id, block_width);
        if (id == 3) {
            try writer.vbr(fields[0], 6);
            try writer.vbr(fields.len - 1, 6);
            for (fields[1..]) |value| try writer.vbr(value, 6);
            return;
        }
        const operands = try self.of(id);
        var next: usize = 0;
        for (operands, 0..) |operand, i| {
            if (operand == .array) {
                if (i + 2 != operands.len) return error.Malformed;
                try writer.vbr(fields.len - next, 6);
                const each = written(operands, i + 1);
                for (fields[next..]) |value| try writeScalar(writer, each, value);
                return;
            }
            if (operand == .blob) {
                const bytes = blob orelse return error.Malformed;
                try writer.vbr(bytes.len, 6);
                try writer.alignWord();
                try writer.raw(bytes);
                try writer.raw((&[_]u8{ 0, 0, 0 })[0 .. (4 - bytes.len % 4) % 4]);
                continue;
            }
            if (next >= fields.len) return error.Malformed;
            try writeScalar(writer, written(operands, i), fields[next]);
            next += 1;
        }
        if (next != fields.len) return error.Malformed;
    }

    fn writeScalar(writer: *Writer, operand: Operand, value: u64) !void {
        switch (operand) {
            .literal => |is| if (is != value) return error.Malformed,
            .fixed => |n| {
                if (n < 64 and value >> @intCast(n) != 0) return error.Malformed;
                try writer.bits(value, n);
            },
            .vbr => |n| if (n == 0) {
                if (value != 0) return error.Malformed;
            } else try writer.vbr(value, n),
            .char6 => {
                if (value >> 6 != 0) return error.Malformed;
                try writer.bits(value, 6);
            },
            .array, .blob => return error.Malformed,
        }
    }

    fn scalar(reader: *Reader, operand: Operand) !u64 {
        return switch (operand) {
            .literal => |value| value,
            .fixed => |n| reader.bits(n),
            .vbr => |n| if (n == 0) 0 else try reader.vbr(n),
            .char6 => reader.bits(6),
            .array, .blob => error.Malformed,
        };
    }
};

const testing = std.testing;

test "what is written is read back: fields across words, long numbers, copies that begin anywhere" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng: std.Random.DefaultPrng = .init(1453);
    const random = prng.random();
    const Field = struct { value: u64, n: u7, variable: bool };
    const fields = try arena.alloc(Field, 4000);
    var writer: Writer = .{ .gpa = arena };
    for (fields) |*f| {
        const variable = random.boolean();
        const n = if (variable) random.intRangeAtMost(u7, 2, 8) else random.intRangeAtMost(u7, 1, 64);
        f.* = .{ .n = n, .variable = variable, .value = random.int(u64) >> random.int(u6) };
        if (variable) {
            try writer.vbr(f.value, n);
        } else {
            if (n < 64) f.value &= (@as(u64, 1) << @intCast(n)) - 1;
            try writer.bits(f.value, n);
        }
    }
    const length = writer.bytes.items.len * 8 + writer.taken;
    try writer.alignWord();
    try testing.expectEqual(@as(usize, 0), writer.bytes.items.len % 4);
    var reader: Reader = .{ .bytes = try padded(arena, writer.bytes.items) };
    for (fields) |f| try testing.expectEqual(f.value, if (f.variable) try reader.vbr(f.n) else reader.bits(f.n));
    try testing.expectEqual(length, reader.at);

    for (0..200) |_| {
        const from = random.uintLessThan(usize, length);
        const to = random.intRangeAtMost(usize, from, length);
        var copy: Writer = .{ .gpa = arena };
        const before = random.intRangeAtMost(u7, 0, 63);
        try copy.bits(0, before);
        try copy.copy(&reader, from, to);
        try copy.alignWord();
        var again: Reader = .{ .bytes = try padded(arena, copy.bytes.items), .at = before };
        reader.at = from;
        while (reader.at < to) {
            const n: u7 = @intCast(@min(13, to - reader.at));
            try testing.expectEqual(reader.bits(n), again.bits(n));
        }
    }
}

test "a number in pieces of one bit is refused, for there is no room beside the mark that another follows" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { u64, bool }{ .{ 1, false }, .{ 2, true }, .{ 32, true }, .{ 33, false } }) |case| {
        const n, const is_taken = case;
        // One operand: no literal, a number in pieces, of `n` bits.
        var writer: Writer = .{ .gpa = arena };
        try writer.vbr(1, 5);
        try writer.bits(0, 1);
        try writer.bits(2, 3);
        try writer.vbr(n, 5);
        try writer.alignWord();
        var reader: Reader = .{ .bytes = try padded(arena, writer.bytes.items) };
        var abbreviations: Abbreviations = .{ .arena = arena };
        if (is_taken) try abbreviations.define(&reader) else try testing.expectError(error.Malformed, abbreviations.define(&reader));
    }
}

test "a record is written in the abbreviation that it was read in" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var abbreviations: Abbreviations = .{ .arena = arena };
    try abbreviations.list.append(arena, &.{ .{ .literal = 34 }, .{ .fixed = 5 }, .{ .vbr = 6 }, .array, .{ .vbr = 6 } });
    try abbreviations.list.append(arena, &.{ .{ .literal = 9 }, .array, .{ .fixed = 8 } });
    const records = [_]struct { u64, []const u64 }{ .{ 4, &.{ 34, 31, 1 << 40 } }, .{ 4, &.{ 34, 0, 5, 77, 0, 1 << 33 } }, .{ 5, &.{ 9, 'a', 'b', 255 } }, .{ 5, &.{9} }, .{ 3, &.{ 12, 1, 2, std.math.maxInt(u64) } } };
    var writer: Writer = .{ .gpa = arena };
    for (records) |r| try abbreviations.write(&writer, 3, r[0], r[1]);
    // No room for it, no place for it, and too few.
    var other: Writer = .{ .gpa = arena };
    try testing.expectError(error.Malformed, abbreviations.write(&other, 3, 4, &.{ 34, 32, 1 }));
    try testing.expectError(error.Malformed, abbreviations.write(&other, 3, 4, &.{ 35, 1, 1 }));
    try testing.expectError(error.Malformed, abbreviations.write(&other, 3, 4, &.{34}));
    try writer.alignWord();
    var reader: Reader = .{ .bytes = try padded(arena, writer.bytes.items) };
    var fields: std.ArrayList(u64) = .empty;
    for (records) |r| {
        const id = reader.bits(3);
        try testing.expectEqual(r[0], id);
        try abbreviations.read(&reader, id, arena, &fields);
        try testing.expectEqualSlices(u64, r[1], fields.items);
    }
}

test "a field as wide as a table of the file is long is written the same for every file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const values = [_]u64{ 12, 300, 1, 2, 511 };
    var first: ?[]const u8 = null;
    // The file's type numbers have 9, 14 and 17 bits.
    for ([_]u7{ 9, 14, 17 }) |width| {
        var abbreviations: Abbreviations = .{ .arena = arena };
        try abbreviations.list.append(arena, &.{ .{ .literal = 12 }, .{ .fixed = width }, .{ .fixed = 1 }, .array, .{ .fixed = width } });
        try abbreviations.list.append(arena, &.{ .{ .fixed = 5 }, .array, .{ .fixed = 8 } });
        try testing.expect(!try abbreviations.sameBits(4) and try abbreviations.sameBits(5) and try abbreviations.sameBits(3));
        var writer: Writer = .{ .gpa = arena };
        try abbreviations.writeDefinitions(&writer, 4);
        try abbreviations.write(&writer, 4, 4, &values);
        try writer.alignWord();
        const text = writer.bytes.items;
        if (first) |of_another| try testing.expectEqualSlices(u8, of_another, text) else first = text;
        // And it is read back.
        var reader: Reader = .{ .bytes = try padded(arena, text) };
        var again: Abbreviations = .{ .arena = arena };
        for (0..2) |_| {
            try testing.expectEqual(@as(u64, 2), reader.bits(4));
            try again.define(&reader);
        }
        var fields: std.ArrayList(u64) = .empty;
        try again.read(&reader, reader.bits(4), arena, &fields);
        try testing.expectEqualSlices(u64, &values, fields.items);
    }
}

test "a number that never ends or is too long is malformed; past the end there are zeros" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var reader: Reader = .{ .bytes = try padded(arena_state.allocator(), &@as([32]u8, @splat(0xff))) };
    try testing.expectError(error.Malformed, reader.vbr(6));
    reader.at = reader.end();
    try testing.expectEqual(@as(u64, 0), reader.bits(64));
    try testing.expect(reader.at > reader.end());
}
