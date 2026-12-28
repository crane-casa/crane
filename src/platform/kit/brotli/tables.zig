//! The constant tables of Brotli (RFC 7932), for decode.zig: most are the RFC's own, checked by the sums that it gives for them.

const std = @import("std");

/// 5: insert and copy lengths, by the codes that a command's symbol holds.
const insert_base = [24]u16{ 0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090, 2114, 6210, 22594 };
const insert_extra = [24]u5{ 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24 };
const copy_base = [24]u16{ 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326, 582, 1094, 2118 };
const copy_extra = [24]u5{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24 };

/// What a command's symbol says, in one word.
pub const Command = packed struct(u64) {
    insert_base: u16,
    copy_base: u16,
    insert_extra: u5,
    copy_extra: u5,
    /// 7.2: which of the four contexts its distance has.
    context: u2,
    /// Its distance is the last one, and no symbol for it follows.
    same_distance: bool,
    _: u19 = 0,
};

pub const command_symbols = 704;

/// By symbol; a place that no symbol has is never read, and only makes the index one that needs no check.
pub const commands: [1024]Command = made: {
    @setEvalBranchQuota(10_000);
    var all: [1024]Command = @splat(@bitCast(@as(u64, 0)));
    // The table of 5: which insert codes and copy codes each 64 symbols have.
    const cells = [11][2]u8{ .{ 0, 0 }, .{ 0, 8 }, .{ 0, 0 }, .{ 0, 8 }, .{ 8, 0 }, .{ 8, 8 }, .{ 0, 16 }, .{ 16, 0 }, .{ 8, 16 }, .{ 16, 8 }, .{ 16, 16 } };
    for (all[0..command_symbols], 0..) |*command, symbol| {
        const insert = cells[symbol >> 6][0] + (symbol >> 3 & 7);
        const copy = cells[symbol >> 6][1] + (symbol & 7);
        command.* = .{
            .insert_base = insert_base[insert],
            .copy_base = copy_base[copy],
            .insert_extra = insert_extra[insert],
            .copy_extra = copy_extra[copy],
            .context = @min(copy_base[copy] - 2, 3),
            .same_distance = symbol < 128,
        };
    }
    break :made all;
};

/// 6: the lengths of blocks.
pub const Range = struct { base: u16, extra: u5 };
pub const block_lengths: [26]Range = made: {
    const extra = [26]u5{ 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13, 24 };
    var all: [26]Range = undefined;
    var base: u32 = 1;
    for (&all, extra) |*range, bits| {
        range.* = .{ .base = base, .extra = bits };
        base += @as(u32, 1) << bits;
    }
    break :made all;
};

/// 3.5: the order in which the lengths of the codes for lengths come, and how each is written: by the next four bits, its value and how many of them it takes.
pub const code_length_order = [18]u8{ 1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
pub const code_length_value = [16]u8{ 0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5 };
pub const code_length_bits = [16]u8{ 2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4 };

/// 4: the first 16 distance codes: which of the last four distances, the last first, and what is added.
pub const short_distances = [16]struct { which: u2, add: i8 }{
    .{ .which = 0, .add = 0 },  .{ .which = 1, .add = 0 }, .{ .which = 2, .add = 0 },  .{ .which = 3, .add = 0 },
    .{ .which = 0, .add = -1 }, .{ .which = 0, .add = 1 }, .{ .which = 0, .add = -2 }, .{ .which = 0, .add = 2 },
    .{ .which = 0, .add = -3 }, .{ .which = 0, .add = 3 }, .{ .which = 1, .add = -1 }, .{ .which = 1, .add = 1 },
    .{ .which = 1, .add = -2 }, .{ .which = 1, .add = 2 }, .{ .which = 1, .add = -3 }, .{ .which = 1, .add = 3 },
};

/// Appendix A: how many bits the index of a word of each length has, 0 for a length that no word has; where the words of a length begin is the sum of those
/// before.
pub const word_index_bits = [25]u5{ 0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5 };
pub const word_offsets: [25]u32 = made: {
    var all: [25]u32 = undefined;
    var at: u32 = 0;
    for (&all, word_index_bits, 0..) |*offset, bits, length| {
        offset.* = at;
        if (bits != 0) at += length << bits;
    }
    if (at != 122_784) @compileError("the dictionary is of another size");
    break :made all;
};

/// RFC 7932 Appendix B: the ways to use a word of the dictionary.
pub const Transform = struct {
    prefix: []const u8 = "",
    omit_first: u8 = 0,
    omit_last: u8 = 0,
    ferment: enum { none, first, all } = .none,
    suffix: []const u8 = "",
};
pub const transforms = [121]Transform{
    .{},                                                   .{ .suffix = " " },                                    .{ .prefix = " ", .suffix = " " },                    .{ .omit_first = 1 },                                 .{ .ferment = .first, .suffix = " " },                  .{ .suffix = " the " },
    .{ .prefix = " " },                                    .{ .prefix = "s ", .suffix = " " },                    .{ .suffix = " of " },                                .{ .ferment = .first },                               .{ .suffix = " and " },                                 .{ .omit_first = 2 },
    .{ .omit_last = 1 },                                   .{ .prefix = ", ", .suffix = " " },                    .{ .suffix = ", " },                                  .{ .prefix = " ", .ferment = .first, .suffix = " " }, .{ .suffix = " in " },                                  .{ .suffix = " to " },
    .{ .prefix = "e ", .suffix = " " },                    .{ .suffix = "\"" },                                   .{ .suffix = "." },                                   .{ .suffix = "\">" },                                 .{ .suffix = "\n" },                                    .{ .omit_last = 3 },
    .{ .suffix = "]" },                                    .{ .suffix = " for " },                                .{ .omit_first = 3 },                                 .{ .omit_last = 2 },                                  .{ .suffix = " a " },                                   .{ .suffix = " that " },
    .{ .prefix = " ", .ferment = .first },                 .{ .suffix = ". " },                                   .{ .prefix = "." },                                   .{ .prefix = " ", .suffix = ", " },                   .{ .omit_first = 4 },                                   .{ .suffix = " with " },
    .{ .suffix = "'" },                                    .{ .suffix = " from " },                               .{ .suffix = " by " },                                .{ .omit_first = 5 },                                 .{ .omit_first = 6 },                                   .{ .prefix = " the " },
    .{ .omit_last = 4 },                                   .{ .suffix = ". The " },                               .{ .ferment = .all },                                 .{ .suffix = " on " },                                .{ .suffix = " as " },                                  .{ .suffix = " is " },
    .{ .omit_last = 7 },                                   .{ .omit_last = 1, .suffix = "ing " },                 .{ .suffix = "\n\t" },                                .{ .suffix = ":" },                                   .{ .prefix = " ", .suffix = ". " },                     .{ .suffix = "ed " },
    .{ .omit_first = 9 },                                  .{ .omit_first = 7 },                                  .{ .omit_last = 6 },                                  .{ .suffix = "(" },                                   .{ .ferment = .first, .suffix = ", " },                 .{ .omit_last = 8 },
    .{ .suffix = " at " },                                 .{ .suffix = "ly " },                                  .{ .prefix = " the ", .suffix = " of " },             .{ .omit_last = 5 },                                  .{ .omit_last = 9 },                                    .{ .prefix = " ", .ferment = .first, .suffix = ", " },
    .{ .ferment = .first, .suffix = "\"" },                .{ .prefix = ".", .suffix = "(" },                     .{ .ferment = .all, .suffix = " " },                  .{ .ferment = .first, .suffix = "\">" },              .{ .suffix = "=\"" },                                   .{ .prefix = " ", .suffix = "." },
    .{ .prefix = ".com/" },                                .{ .prefix = " the ", .suffix = " of the " },          .{ .ferment = .first, .suffix = "'" },                .{ .suffix = ". This " },                             .{ .suffix = "," },                                     .{ .prefix = ".", .suffix = " " },
    .{ .ferment = .first, .suffix = "(" },                 .{ .ferment = .first, .suffix = "." },                 .{ .suffix = " not " },                               .{ .prefix = " ", .suffix = "=\"" },                  .{ .suffix = "er " },                                   .{ .prefix = " ", .ferment = .all, .suffix = " " },
    .{ .suffix = "al " },                                  .{ .prefix = " ", .ferment = .all },                   .{ .suffix = "='" },                                  .{ .ferment = .all, .suffix = "\"" },                 .{ .ferment = .first, .suffix = ". " },                 .{ .prefix = " ", .suffix = "(" },
    .{ .suffix = "ful " },                                 .{ .prefix = " ", .ferment = .first, .suffix = ". " }, .{ .suffix = "ive " },                                .{ .suffix = "less " },                               .{ .ferment = .all, .suffix = "'" },                    .{ .suffix = "est " },
    .{ .prefix = " ", .ferment = .first, .suffix = "." },  .{ .ferment = .all, .suffix = "\">" },                 .{ .prefix = " ", .suffix = "='" },                   .{ .ferment = .first, .suffix = "," },                .{ .suffix = "ize " },                                  .{ .ferment = .all, .suffix = "." },
    .{ .prefix = "\xc2\xa0" },                             .{ .prefix = " ", .suffix = "," },                     .{ .ferment = .first, .suffix = "=\"" },              .{ .ferment = .all, .suffix = "=\"" },                .{ .suffix = "ous " },                                  .{ .ferment = .all, .suffix = ", " },
    .{ .ferment = .first, .suffix = "='" },                .{ .prefix = " ", .ferment = .first, .suffix = "," },  .{ .prefix = " ", .ferment = .all, .suffix = "=\"" }, .{ .prefix = " ", .ferment = .all, .suffix = ", " },  .{ .ferment = .all, .suffix = "," },                    .{ .ferment = .all, .suffix = "(" },
    .{ .ferment = .all, .suffix = ". " },                  .{ .prefix = " ", .ferment = .all, .suffix = "." },    .{ .ferment = .all, .suffix = "='" },                 .{ .prefix = " ", .ferment = .all, .suffix = ". " },  .{ .prefix = " ", .ferment = .first, .suffix = "=\"" }, .{ .prefix = " ", .ferment = .all, .suffix = "='" },
    .{ .prefix = " ", .ferment = .first, .suffix = "='" },
};

/// RFC 7932 7.1: Lut0, Lut1 and Lut2.
pub const lut0 = [256]u8{
    0,  0,  0,  0,  0,  0,  0,  0,  0,  4,  4,  0,  0,  4,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,  0,
    8,  12, 16, 12, 12, 20, 12, 16, 24, 28, 12, 12, 32, 12, 36, 12, 44, 44, 44, 44, 44, 44, 44, 44, 44, 44, 32, 32, 24, 40, 28, 12,
    12, 48, 52, 52, 52, 48, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 48, 52, 52, 52, 52, 52, 24, 12, 28, 12, 12,
    12, 56, 60, 60, 60, 56, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 56, 60, 60, 60, 60, 60, 24, 12, 28, 12, 0,
    0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,
    0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,  0,  1,
    2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,
    2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,  2,  3,
};
pub const lut1 = [256]u8{
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1,
    1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1,
    1, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 1, 1, 1, 1, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
};
pub const lut2 = [256]u8{
    0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
    3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
    4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
    4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
    5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
    5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 7,
};

test "the RFC's own sums of its tables: 7.1, and Appendix B's of the transforms" {
    for ([_]*const [256]u8{ &lut0, &lut1, &lut2 }, [_]u32{ 0x8e91_efb7, 0xd01a_32f4, 0x0dd7_a0d6 }) |table, sum| try std.testing.expectEqual(sum, std.hash.Crc32.hash(table));
    var crc: std.hash.Crc32 = .init();
    for (transforms) |transform| {
        crc.update(transform.prefix);
        const kind: u8 = if (transform.omit_first != 0) transform.omit_first + 2 else if (transform.omit_last != 0) transform.omit_last + 11 else @backingInt(transform.ferment);
        crc.update(&.{ 0, kind });
        crc.update(transform.suffix);
        crc.update(&.{0});
    }
    try std.testing.expectEqual(0x3d96_5f81, crc.final());
}

test "the lengths of commands and blocks have no gap, and the last ones reach what 5 and 6 say" {
    for ([_][24]u16{ insert_base, copy_base }, [_][24]u5{ insert_extra, copy_extra }) |base, extra| {
        for (base[1..], base[0..23], extra[0..23]) |next, this, bits| try std.testing.expectEqual(next, this + (@as(u32, 1) << bits));
    }
    try std.testing.expectEqual(16_625, block_lengths[25].base);
    // 5's examples of cells: symbol 0 (insert 0, copy 2, the last distance) and symbol 703 (the largest codes).
    try std.testing.expectEqual(Command{ .insert_base = 0, .copy_base = 2, .insert_extra = 0, .copy_extra = 0, .context = 0, .same_distance = true }, commands[0]);
    try std.testing.expectEqual(Command{ .insert_base = 22_594, .copy_base = 2_118, .insert_extra = 24, .copy_extra = 24, .context = 3, .same_distance = false }, commands[703]);
}
