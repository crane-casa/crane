//! A display list as pixels, quickly (GitHub #717): what `src/picture/plain` says slowly.
//!
//! What the others count on:
//! - `draw` makes the picture of a part of a list, for a screenshot and for the judge. (To come.)
//! - `Canvas` draws on a bitmap that is there - shapes, lines, pictures, letters, under a matrix, a clip and a mode - for a 2D context, and `draw` is made of the same. (To come.)
//! - `coverage` is how much of each pixel a shape has. It is there.
//!
//! It is right when it is as the plain drawer is: on the ten lists made by hand, on their pixels, and on random lists, within 2 of 255 where no edge is and within 20 at one.

const std = @import("std");
const dl = @import("display_list");
const Allocator = std.mem.Allocator;

pub const coverage = @import("coverage.zig");

/// Which part of a list, and how large.
pub const Area = struct {
    /// The corner of the picture in the list.
    x: f64 = 0,
    y: f64 = 0,
    /// In pixels.
    width: u32,
    height: u32,
    /// How many pixels a CSS pixel has.
    scale: f64 = 1,
    /// What is under everything. Null: nothing, a see-through picture.
    background: ?dl.Color = .white,
};

/// `area.width * area.height * 4` bytes: red, green, blue and alpha, not multiplied with it, rows top down. The caller owns them.
pub const Draw = fn (allocator: Allocator, list: *const dl.List, area: Area) Allocator.Error![]u8;

test {
    _ = coverage;
}
