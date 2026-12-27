//! A display list as pixels, quickly (GitHub #717): what `src/picture/plain` says slowly.
//!
//! What the others count on:
//! - `draw` makes the picture of a part of a list, for a screenshot and for the judge.
//! - `Canvas` draws on a bitmap that is there - shapes, lines, pictures, letters, under a matrix, a clip and a mode - for a 2D context, and `draw` is made of the same.
//!
//! | File | What |
//! |---|---|
//! | geometry.zig | points, matrices, whole pixels |
//! | pixels.zig | a colour, or a row of them, over a row of pixels |
//! | scan.zig | how much of each pixel a shape has |
//! | shapes.zig | rectangles, round corners, paths and lines as edges |
//! | gradients.zig, pictures.zig | what a shape is filled with, a row at a time |
//! | modes.zig, blur.zig, sheets.zig, shadows.zig | sheets that lie over one another, filters, shadows |
//! | canvas.zig | all of it on a bitmap, with what holds until it ends |
//! | list.zig | a display list on a canvas; tiles |
//!
//! It is right when it is as the plain drawer is: on the ten lists made by hand, on their pixels, and on random lists, within 2 of 255 where no edge is and within 20 at one (raster_test.zig).

const std = @import("std");
const dl = @import("display_list");
const glyphs = @import("glyphs");
const pixels = @import("pixels.zig");
const Allocator = std.mem.Allocator;

const canvas = @import("canvas.zig");
pub const Canvas = canvas.Canvas;
pub const Bitmap = canvas.Bitmap;
pub const Paint = canvas.Paint;
pub const Letters = canvas.Letters;
pub const Matrix = @import("geometry.zig").Matrix;
pub const Path = @import("shapes.zig").Path;
pub const Line = @import("shapes.zig").Line;
pub const Source = @import("pictures.zig").Source;
pub const Layer = @import("sheets.zig").How;
pub const Pixel = pixels.Pixel;
pub const Player = @import("list.zig").Player;

/// Which part of a list, and how large.
pub const Area = struct {
    /// The corner of the picture in the list, in CSS pixels.
    x: f64 = 0,
    y: f64 = 0,
    /// In pixels.
    width: u32,
    height: u32,
    /// How many pixels a CSS pixel has.
    scale: f64 = 1,
    /// What is under everything. Null: nothing, a see-through picture.
    background: ?dl.Color = .white,
    /// The letters of earlier pictures, for who makes several. Null: those of this one go with it.
    masks: ?*glyphs.Masks = null,
};

/// What the masks of one picture's letters may take.
const most_of_masks = 4 << 20;

/// `area.width * area.height * 4` bytes: red, green, blue and alpha, not multiplied with it, rows top down. The caller owns them.
pub fn draw(allocator: Allocator, list: *const dl.List, area: Area) Allocator.Error![]u8 {
    const count = @as(usize, area.width) * area.height;
    const bytes = try allocator.alloc(u8, count * 4);
    errdefer allocator.free(bytes);
    const own = std.mem.bytesAsSlice(Pixel, bytes);
    const under: pixels.Solid = if (area.background) |color| .of(color, 1) else .of(.withAlpha(.black, 0), 1);
    pixels.set(own, under.pixel());
    var on: Canvas = try .init(allocator, .{ .pixels = own, .width = area.width, .height = area.height });
    defer on.deinit();
    on.setMatrix(&.{ .m = .{ area.scale, 0, -area.x * area.scale, 0, area.scale, -area.y * area.scale, 0, 0, 1 } });
    var masks: glyphs.Masks = .init(allocator, most_of_masks);
    defer masks.deinit();
    var player: Player = try .init(allocator, list, &on, area.masks orelse &masks);
    defer player.deinit();
    try player.play(list.main);
    if (!under.isOpaque()) pixels.divide(own);
    return bytes;
}

test {
    _ = @import("geometry.zig");
    _ = pixels;
    _ = @import("scan.zig");
    _ = @import("shapes.zig");
    _ = @import("blur.zig");
    _ = @import("modes.zig");
    _ = @import("raster_test.zig");
}
