//! A display list as pixels, quickly (GitHub #717): what `src/picture/plain` says slowly.
//!
//! What the others count on:
//! - `draw` makes the picture of a part of a list, for a screenshot and for the judge; `Bands` makes it some rows at a time, for a long page.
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
const sheets = @import("sheets.zig");
const Allocator = std.mem.Allocator;

const canvas = @import("canvas.zig");
pub const Canvas = canvas.Canvas;
pub const Bitmap = canvas.Bitmap;
pub const Paint = canvas.Paint;
pub const Letters = canvas.Letters;
const geometry = @import("geometry.zig");
pub const Matrix = geometry.Matrix;
pub const Path = @import("shapes.zig").Path;
pub const Line = @import("shapes.zig").Line;
pub const Source = @import("pictures.zig").Source;
pub const Layer = sheets.How;
pub const Pixel = pixels.Pixel;
pub const Player = @import("list.zig").Player;
/// Lists for the tests of who draws them.
pub const random_lists = @import("random_lists.zig");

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
    /// How many the device has, where the picture is one of a page that is shown there: the sides of boxes are on whole ones of those, and blended where the picture has fewer
    /// (`geometry.Grid`). Null, or no more than `scale`: they are on whole pixels of the picture.
    device_scale: ?f64 = null,
    /// What is under everything. Null: nothing, a see-through picture.
    background: ?dl.Color = .white,
    /// The letters of earlier pictures, for who makes several. Null: those of this one go with it.
    masks: ?*glyphs.Masks = null,
    /// How many bytes the sheets and the clips that are open one in another may have together: a picture that needs more of them is none.
    most: usize = 1 << 30,
};

/// What the masks of one picture's letters may take.
const most_of_masks = 4 << 20;

/// `area.width * area.height * 4` bytes: red, green, blue and alpha, not multiplied with it, rows top down. The caller owns them.
pub fn draw(allocator: Allocator, list: *const dl.List, area: Area) Allocator.Error![]u8 {
    var bands: Bands = try .init(allocator, list, area, area.height);
    defer bands.deinit();
    if (bands.rows != area.height) {
        const out = try allocator.alloc(u8, @as(usize, area.width) * area.height * 4);
        errdefer allocator.free(out);
        var at: usize = 0;
        while (true) {
            const some = try bands.next();
            if (some.len == 0) return out;
            @memcpy(out[at..][0..some.len], some);
            at += some.len;
        }
    }
    const all = try bands.next();
    if (all.len != bands.bytes.len) return allocator.dupe(u8, all);
    bands.bytes = &.{};
    return all;
}

/// The picture of `area` some rows at a time, from the top, so that a long page's is never there whole. The same pixels as `draw`'s: the grid is the whole picture's.
pub const Bands = struct {
    allocator: Allocator,
    list: *const dl.List,
    area: Area,
    /// What a backdrop filter brings in may be outside of the picture: then a larger one is drawn, and its middle taken. So much larger on each side.
    margin: usize,
    /// How many rows are made at a time, and how many are made already.
    rows: u32,
    made: u32 = 0,
    /// Those that `next` gave last.
    bytes: []u8,
    /// What one band has of the letters and the fonts the next has too.
    masks: glyphs.Masks,
    player: ?Player = null,

    /// How many pixels are drawn at once where a filter is: it takes some 16 bytes for each, a few times over.
    const most_with_filters = 1 << 22;

    /// `rows` at a time, or all at once where a sheet of the list has a filter that looks around itself (a blur): each band would draw as much around it again, and
    /// round its sums another way. But one that is larger than most windows is not worth the memory, and has bands all the same.
    pub fn init(allocator: Allocator, list: *const dl.List, area: Area, rows: u32) Allocator.Error!Bands {
        const reach = try reachOf(allocator, list, &area);
        const enough: u32 = @intCast(@max(64, most_with_filters / @max(1, area.width)));
        const at_once = @min(area.height, if (reach.behind != 0 or reach.own != 0) enough else if (reach.has_filters) @min(rows, enough) else rows);
        const margin = if (at_once == area.height) reach.beyond else reach.behind;
        const bytes = try allocator.alloc(u8, (area.width + 2 * margin) * (at_once + 2 * margin) * 4);
        return .{ .allocator = allocator, .list = list, .area = area, .margin = margin, .rows = at_once, .bytes = bytes, .masks = .init(allocator, most_of_masks) };
    }

    pub fn deinit(self: *Bands) void {
        if (self.player) |*player| player.deinit();
        self.masks.deinit();
        self.allocator.free(self.bytes);
        self.* = undefined;
    }

    /// The next rows, until the next call; none after the last.
    pub fn next(self: *Bands) Allocator.Error![]u8 {
        const area = &self.area;
        const rows = @min(self.rows, area.height - self.made);
        if (rows == 0) return &.{};
        const width = area.width + 2 * self.margin;
        const height = rows + 2 * self.margin;
        const own = std.mem.bytesAsSlice(Pixel, self.bytes[0 .. width * height * 4]);
        const under: pixels.Solid = if (area.background) |color| .of(color, 1) else .of(.withAlpha(.black, 0), 1);
        pixels.set(own, under.pixel());
        {
            var on: Canvas = try .init(self.allocator, .{ .pixels = own, .width = @intCast(width), .height = @intCast(height) });
            defer on.deinit();
            on.margin = @intCast(self.margin);
            on.most = area.most;
            const more: f64 = @floatFromInt(self.margin);
            const above: f64 = @floatFromInt(self.made);
            if (area.device_scale) |device| if (area.scale < device) {
                on.grid = .{ .grain = area.scale / device, .x = more, .y = more - above };
            };
            on.setMatrix(&.{ .m = .{ area.scale, 0, more - area.x * area.scale, 0, area.scale, more - area.y * area.scale - above, 0, 0, 1 } });
            if (self.player == null) self.player = try .init(self.allocator, self.list, &on, area.masks orelse &self.masks);
            const player = &self.player.?;
            player.canvas = &on;
            try player.play(self.list.main);
        }
        self.made += rows;
        const stride = area.width * 4;
        const middle = self.bytes[0 .. @as(usize, rows) * stride];
        if (self.margin != 0) for (0..rows) |y| @memmove(middle[y * stride ..][0..stride], self.bytes[((y + self.margin) * width + self.margin) * 4 ..][0..stride]);
        pixels.divide(std.mem.bytesAsSlice(Pixel, middle));
        return middle;
    }
};

/// How many pixels around one of theirs `filters` look at.
fn around(list: *const dl.List, filters: []const dl.Filter, matrix: *const Matrix) i32 {
    const needed = sheets.neededFor(list, filters, matrix, .{ .right = 1, .bottom = 1 });
    return @max(-needed.left, -needed.top, needed.right - 1, needed.bottom - 1);
}

/// How far around the picture its backdrop filters look, and around itself the filters of a sheet, in pixels: nowhere with most lists. `beyond` is how much of `behind` there is anything to look at in: one
/// sees as much as it covers, and what covers no more than the picture nothing outside of that.
fn reachOf(allocator: Allocator, list: *const dl.List, area: *const Area) Allocator.Error!struct { behind: usize = 0, beyond: usize = 0, own: usize = 0, has_filters: bool = false } {
    const scale = area.scale;
    const t = &list.tables;
    for (t.layer) |*layer| {
        if (layer.backdrop_filters.len != 0 or layer.filters.len != 0) break;
    } else return .{};
    const left: f64 = area.x * scale;
    const top: f64 = area.y * scale;
    const picture: geometry.Box = .around(.{ .x = left, .y = top }, .{ .x = left + @as(f64, @floatFromInt(area.width)), .y = top + @as(f64, @floatFromInt(area.height)) });
    var behind: i32 = 0;
    var beyond: i32 = 0;
    var its_own: i32 = 0;
    // (What a filter of a sheet asks for, a backdrop filter on that sheet is asked for too.)
    const Level = struct { matrix: Matrix, more: i32 };
    var outer: std.ArrayList(Level) = .empty;
    defer outer.deinit(allocator);
    var now: Level = .{ .matrix = .{ .m = .{ scale, 0, 0, 0, scale, 0, 0, 0, 1 } }, .more = 0 };
    for (list.commandsOf(list.main)) |command| {
        if (command.op.holds()) try outer.append(allocator, now);
        switch (list.item(command)) {
            .transform => |m| now.matrix = now.matrix.multiply(&.of(m.*)),
            .projection => |p| now.matrix = now.matrix.multiply(&.projection(p)),
            .layer => |layer| {
                const own = around(list, dl.some(t.filters, layer.filters), &now.matrix.near(.{}));
                now.more +|= own;
                if (layer.backdrop_filters.len != 0) {
                    const far = now.more +| around(list, dl.some(t.filters, layer.backdrop_filters), &now.matrix.near(.{}));
                    const covered: geometry.Box = .ofRect(&layer.behind.rect, &now.matrix);
                    behind = @max(behind, far);
                    if (!covered.isEmpty()) beyond = @max(beyond, @min(far, 1 +| @max(picture.left -| covered.left, picture.top -| covered.top, covered.right -| picture.right, covered.bottom -| picture.bottom)));
                }
                its_own = @max(its_own, own);
            },
            .pop => now = outer.pop().?,
            else => {},
        }
    }
    return .{ .behind = @intCast(@min(behind, 512)), .beyond = @intCast(@min(beyond, 512)), .own = @intCast(its_own), .has_filters = true };
}

test {
    _ = geometry;
    _ = pixels;
    _ = @import("scan.zig");
    _ = @import("shapes.zig");
    _ = @import("blur.zig");
    _ = @import("modes.zig");
    _ = @import("steps.zig");
    _ = @import("pictures.zig");
    _ = @import("raster_test.zig");
}
