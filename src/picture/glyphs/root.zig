//! The letters of a font, as shapes (GitHub #717): what the raster draws, what a PDF puts in, and which letter of a font a character is.
//!
//! What the others count on is this file. Everything in it is there, for TrueType fonts without settings, so that who draws need not wait; what each has yet to do says so.
//!
//! - `Face` is a font's file that was opened: characters to letters, widths, outlines. It keeps nothing and frees nothing: the file is its owner's.
//! - `BuiltIn` are the fonts that Crane's layout measures with, which are in the program. (To come.)
//! - `Masks` keeps a letter as the pixels that it covers, for who draws the same one again and again. (To come.)
//!
//! A page's font is a stranger's file. It has been through kit/sfnt, which looks at the tables that a width needs, and at none of the outlines: so nothing here believes a number that it
//! reads. A letter that cannot be read is empty; a file that is no font is `BadFont`.

const std = @import("std");
const glyf = @import("glyf.zig");
const Allocator = std.mem.Allocator;

/// A variable font's setting: `wght` 650. One that the font has not got says nothing; one that it has and that is not said is as the font has it.
pub const Axis = extern struct { tag: [4]u8, value: f32 };

pub const Face = struct {
    /// How many of its units an em has. (A CSS pixel of a letter is `font-size / units_per_em` of them.)
    units_per_em: f64,
    /// How many letters it has.
    count: u16,
    outlines: glyf.Face,

    /// The font `index` of a file (0 but in a collection), at the place that `axes` say. `data` and `axes` stay the caller's, as long as the face is used.
    /// (Yet to do: CFF, CFF2, collections, settings, and files that lie.)
    pub fn open(data: []const u8, index: u32) error{BadFont}!Face {
        _ = index;
        const outlines = glyf.Face.of(data) orelse return error.BadFont;
        return .{ .units_per_em = outlines.units_per_em, .count = outlines.glyphs, .outlines = outlines };
    }

    /// The outline of `letter`, told to `to` in the font's units, with y going up from the baseline: `to.move(x, y)`, `to.line(x, y)`, `to.quad(cx, cy, x, y)`,
    /// `to.cubic(ax, ay, bx, by, x, y)` and `to.close()`, all f64, each of which may fail with OutOfMemory. Every part begins with a move and ends with a close; what is inside
    /// says the winding (`nonzero`).
    pub fn outline(self: *const Face, letter: u16, to: anytype) Allocator.Error!void {
        return self.outlines.outline(letter, to);
    }
};

test {
    _ = glyf;
}
