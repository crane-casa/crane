//! The letters of formulas as Unicode has them, U+1D400 to U+1D7FF ("Mathematical Alphanumeric Symbols"): which plain letter each is, and of which cut. No built-in font has one of them, and a bold
//! "x" is a letter that the bold one has (GitHub #2435): `<mi>x</mi>` is shown as U+1D465 (MathML Core 4.2), on a machine without a font for formulas too.
//!
//! By the charts of Unicode 17: each alphabet is in the order of its plain one. (Where a letter was there before, U+210E for the italic "h" and those like it, its place is empty.)

const std = @import("std");

pub const Plain = struct {
    letter: u21,
    bold: bool = false,
    italic: bool = false,
    family: enum { as_the_text, sans, mono } = .as_the_text,
    /// Of script, Fraktur and double-struck letters no plain font has one that looks so: the letter says what is meant, and is for a machine where no font has it either.
    is_alike: bool = true,
};

const Cut = struct { bold: bool = false, italic: bool = false, family: @FieldType(Plain, "family") = .as_the_text, is_alike: bool = true };

const latin = [13]Cut{
    .{ .bold = true },                                    .{ .italic = true },                .{ .bold = true, .italic = true },    .{ .italic = true, .is_alike = false },
    .{ .bold = true, .italic = true, .is_alike = false }, .{ .is_alike = false },             .{ .is_alike = false },               .{ .bold = true, .is_alike = false },
    .{ .family = .sans },                                 .{ .bold = true, .family = .sans }, .{ .italic = true, .family = .sans }, .{ .bold = true, .italic = true, .family = .sans },
    .{ .family = .mono },
};

const greek = [5]Cut{ latin[0], latin[1], latin[2], latin[9], latin[11] };
const digits = [5]Cut{ latin[0], latin[6], latin[8], latin[9], latin[12] };

/// Behind "Ω" and behind "ω".
const greek_signs = [_]u21{ 0x3F5, 0x3D1, 0x3F0, 0x3D5, 0x3F1, 0x3D6 };

/// What `character` is; null for one that is none of these.
pub fn of(character: u21) ?Plain {
    if (character < 0x1D400 or character > 0x1D7FF) return null;
    const at: u32 = character - 0x1D400;
    if (at < 0x2A4) return made(latin[at / 52], @intCast(if (at % 52 < 26) 'A' + at % 52 else 'a' + at % 52 - 26));
    if (at < 0x2A6) return made(latin[1], if (at == 0x2A4) 0x131 else 0x237);
    if (at < 0x2A8) return null;
    if (at < 0x3CA) {
        const own = (at - 0x2A8) % 58;
        return made(greek[(at - 0x2A8) / 58], switch (own) {
            // (In the place of a final capital sigma, which there is none of.)
            17 => 0x3F4,
            0...16, 18...24 => @intCast(0x391 + own),
            25 => 0x2207,
            26...50 => @intCast(0x3B1 + own - 26),
            51 => 0x2202,
            else => greek_signs[own - 52],
        });
    }
    if (at < 0x3CC) return made(latin[0], if (at == 0x3CA) 0x3DC else 0x3DD);
    if (at < 0x3CE) return null;
    return made(digits[(at - 0x3CE) / 10], @intCast('0' + (at - 0x3CE) % 10));
}

fn made(cut: Cut, letter: u21) Plain {
    return .{ .letter = letter, .bold = cut.bold, .italic = cut.italic, .family = cut.family, .is_alike = cut.is_alike };
}

test "a letter of a formula is its plain letter in another cut" {
    const Row = struct { u21, u21, bool, bool };
    for ([_]Row{
        .{ 0x1D400, 'A', true, false },    .{ 0x1D419, 'Z', true, false },    .{ 0x1D433, 'z', true, false },   .{ 0x1D434, 'A', false, true },   .{ 0x1D465, 'x', false, true },   .{ 0x1D468, 'A', true, true },
        .{ 0x1D5A0, 'A', false, false },   .{ 0x1D6A3, 'z', false, false },   .{ 0x1D6A4, 0x131, false, true }, .{ 0x1D6A8, 0x391, true, false }, .{ 0x1D6B9, 0x3F4, true, false }, .{ 0x1D6FC, 0x3B1, false, true },
        .{ 0x1D6C1, 0x2207, true, false }, .{ 0x1D715, 0x2202, false, true }, .{ 0x1D71B, 0x3D6, false, true }, .{ 0x1D7C9, 0x3D6, true, true },  .{ 0x1D7CB, 0x3DD, true, false }, .{ 0x1D7CE, '0', true, false },
        .{ 0x1D7FF, '9', false, false },
    }) |row| {
        const own = of(row[0]).?;
        errdefer std.debug.print("U+{X}\n", .{row[0]});
        try std.testing.expectEqual(row[1], own.letter);
        try std.testing.expectEqual([2]bool{ row[2], row[3] }, [2]bool{ own.bold, own.italic });
        try std.testing.expect(own.is_alike);
    }
    for ([_]u21{ 0x1D49C, 0x1D504, 0x1D538, 0x1D56C, 0x1D7D8 }) |own| try std.testing.expect(!of(own).?.is_alike);
    for ([_]u21{ 'x', 0x1D3FF, 0x1D6A6, 0x1D7CC, 0x1D800 }) |own| try std.testing.expectEqual(null, of(own));
}
