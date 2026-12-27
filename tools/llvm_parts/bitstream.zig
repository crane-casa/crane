//! LLVM's bitstream, read and written a field at a time
//! (https://llvm.org/docs/BitCodeFormat.html, "Bitstream Format"): fixed and
//! variable-width fields, abbreviations, and blocks that begin and end on a word of
//! 32 bits. No more of it than Zig's compiler writes (std/zig/llvm/bitcode_writer.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Zeros after the text, so that a field is read as a whole word wherever it is.
pub const padding = 16;

/// `text` with the zeros after it, in memory of its own.
pub fn padded(gpa: Allocator, text: []const u8) Allocator.Error![]const u8 {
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

    /// The next `n` bits, at most 64. Past the end: zeros, and `at` says so.
    pub fn bits(self: *Reader, n: u7) u64 {
        if (n == 0) return 0;
        const byte = @min(self.at >> 3, self.bytes.len - padding);
        const skipped: u6 = @intCast(self.at & 7);
        self.at += n;
        var value = std.mem.readInt(u64, self.bytes[byte..][0..8], .little) >> skipped;
        if (@as(u32, skipped) + n > 64) value |= @as(u64, self.bytes[byte + 8]) << @intCast(@as(u7, 64) - skipped);
        return if (n == 64) value else value & ((@as(u64, 1) << @intCast(n)) - 1);
    }

    /// A number in pieces of `n` bits, whose highest bit says that another follows.
    pub fn vbr(self: *Reader, n: u7) error{Malformed}!u64 {
        const more = @as(u64, 1) << @intCast(n - 1);
        var value: u64 = 0;
        var shift: u32 = 0;
        while (true) {
            const piece = self.bits(n);
            const low = piece & (more - 1);
            if (shift >= 64 or (shift > 0 and low >> @intCast(64 - shift) != 0)) return error.Malformed;
            value |= low << @intCast(shift);
            if (piece & more == 0) return value;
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
                2 => .{ .vbr = try width(reader) },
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
        return if (n <= 64) @intCast(n) else error.Malformed;
    }

    /// Reads the record of abbreviation `id`: its code first, then its values. A
    /// blob's bytes are passed over, and `blob` says where they are.
    pub fn read(self: *Abbreviations, reader: *Reader, id: u64, gpa: Allocator, fields: *std.ArrayList(u64)) !void {
        fields.clearRetainingCapacity();
        if (id == 3) {
            try fields.append(gpa, try reader.vbr(6));
            const count = try reader.vbr(6);
            if (count > reader.end()) return error.Malformed;
            for (0..@intCast(count)) |_| try fields.append(gpa, try reader.vbr(6));
            return;
        }
        if (id < 4 or id - 4 >= self.list.items.len) return error.Malformed;
        const operands = self.list.items[@intCast(id - 4)];
        var i: usize = 0;
        while (i < operands.len) : (i += 1) switch (operands[i]) {
            .array => {
                const count = try reader.vbr(6);
                if (count > reader.end() or i + 2 != operands.len) return error.Malformed;
                for (0..@intCast(count)) |_| try fields.append(gpa, try scalar(reader, operands[i + 1]));
                return;
            },
            .blob => {
                const len = try reader.vbr(6);
                if (len > reader.end() / 8) return error.Malformed;
                reader.alignWord();
                self.blob = .{ .from = reader.at >> 3, .to = (reader.at >> 3) + @as(usize, @intCast(len)) };
                if (self.blob.to > reader.end() / 8) return error.Malformed;
                reader.at = self.blob.to * 8;
                reader.alignWord();
            },
            else => try fields.append(gpa, try scalar(reader, operands[i])),
        };
        if (fields.items.len == 0) return error.Malformed;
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

test "a number that never ends or is too long is malformed; past the end there are zeros" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var reader: Reader = .{ .bytes = try padded(arena_state.allocator(), &@as([32]u8, @splat(0xff))) };
    try testing.expectError(error.Malformed, reader.vbr(6));
    reader.at = reader.end();
    try testing.expectEqual(@as(u64, 0), reader.bits(64));
    try testing.expect(reader.at > reader.end());
}
