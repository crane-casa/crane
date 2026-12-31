//! An SVG picture as a canvas draws it (HTML 4.12.5.1.15; GitHub #1798): the drawing's display list, made once from its document as a page's picture is (box_paint.zig `Picturing.drawFile`), kept with
//! the image and played under the canvas's matrix, so that it is sharp at every size and nobody keeps any size of it.
//!
//! "If the original image data is a bitmap image, then ...": a drawing is none, and has a value at each point that is painted. Chrome 160, Firefox 162 and Safari 27.3 draw it so too.
//!
//! Who makes one is html/image_drawings.zig, when somebody asks for pixels that have the image in them. Reading a file makes a document, which nobody may while styles are read, as they are where a page's
//! picture asks a canvas for its pixels: such a canvas is asked again behind that (box_paint.zig `Picturing.waitForCanvas`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const dl = @import("display_list");
const glyphs = @import("glyphs");
const raster = @import("raster");

pub const KeptDrawing = struct {
    allocator: Allocator,
    list: dl.Owned,
    /// What the list has slices of: the pixels of pictures in it, and the fonts that it brings.
    keep: std.heap.ArenaAllocator,
    /// How large the list has the picture.
    width: f32,
    height: f32,
    /// Of the fragment that the picture's URL has, which says what of it is shown (svg_view.zig).
    fragment: u64,

    /// What the masks of its letters may take while it is drawn.
    const most_of_masks = 1 << 20;

    pub fn destroy(self: *KeptDrawing) void {
        self.list.deinit();
        self.keep.deinit();
        self.allocator.destroy(self);
    }

    /// What it takes, for whoever counts that (`Image.bytes`).
    pub fn bytes(self: *const KeptDrawing) usize {
        var all: usize = @sizeOf(KeptDrawing) + self.keep.queryCapacity();
        inline for (@typeInfo(dl.Tables).@"struct".field_names) |name| all += std.mem.sliceAsBytes(@field(self.list.list.tables, name)).len;
        return all;
    }

    /// The part `from` of it on the rectangle `on` of `canvas`, under the matrix that this has: as much of it as `opacity` says.
    pub fn draw(self: *const KeptDrawing, canvas: *raster.Canvas, from: *const dl.Rect, on: *const dl.Rect, opacity: f32) Allocator.Error!void {
        const list = &self.list.list;
        var masks: glyphs.Masks = .init(self.allocator, most_of_masks);
        defer masks.deinit();
        var player: raster.Player = try .init(self.allocator, list, canvas, &masks);
        defer player.deinit();
        try canvas.save();
        try canvas.clipRect(&.{ .rect = on.* }, .exact);
        const across = @as(f64, on.width) / from.width;
        const down = @as(f64, on.height) / from.height;
        canvas.transform(&.{ .m = .{ across, 0, on.x - from.x * across, 0, down, on.y - from.y * down, 0, 0, 1 } });
        if (opacity < 1) try canvas.beginLayer(&.{ .bounds = from.*, .opacity = opacity, .list = list });
        try player.play(list.main);
        if (opacity < 1) try canvas.restore();
        try canvas.restore();
    }

    /// `width` by `height` pixels of the part `from` of it, RGBA, multiplied with their alpha, rows from the top. OWNED.
    pub fn pixels(self: *const KeptDrawing, allocator: Allocator, from: *const dl.Rect, width: u32, height: u32) Allocator.Error![]u8 {
        const out = try allocator.alloc(u8, @as(usize, width) * height * 4);
        errdefer allocator.free(out);
        @memset(out, 0);
        const all: []align(1) raster.Pixel = std.mem.bytesAsSlice(raster.Pixel, out);
        var canvas: raster.Canvas = try .init(allocator, .{ .pixels = all, .width = width, .height = height });
        defer canvas.deinit();
        try self.draw(&canvas, from, &.of(0, 0, @floatFromInt(width), @floatFromInt(height)), 1);
        return out;
    }
};
