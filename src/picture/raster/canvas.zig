//! What can be drawn on a bitmap, and what holds while it is: a matrix, a clip, a sheet that lies over what is under it. A page's display list is played on one (list.zig), and a
//! 2D context may draw on its own bitmap with one.
//!
//! An error is always one of memory; after one the canvas is good for `deinit` alone.
//!
//! Every shape goes the same way: how much of each pixel it has (scan.zig, or a letter's mask), times what the clip lets through, and then a row of the paint's colours over the bitmap (`Brush`). A rectangle on whole
//! pixels in one colour, which most of a page is, needs none of that and is written at once.

const std = @import("std");
const dl = @import("display_list");
const glyphs = @import("glyphs");
const invariant = @import("invariant");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const shapes = @import("shapes.zig");
const pictures = @import("pictures.zig");
const sheets = @import("sheets.zig");
const blurs = @import("blur.zig");
const shadows = @import("shadows.zig");
const Gradient = @import("gradients.zig").Gradient;
const Scan = @import("scan.zig").Scan;
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const Matrix = geometry.Matrix;
const P = geometry.P;
const Pixel = pixels.Pixel;
const Solid = pixels.Solid;
const Pen = shapes.Pen;
const Sheet = sheets.Sheet;

/// A bitmap of somebody else's: red, green, blue, alpha, multiplied with it.
pub const Bitmap = struct {
    pixels: pixels.Pixels,
    width: u32,
    height: u32,
};

pub const Paint = union(enum) {
    color: dl.Color,
    gradient: struct { of: *const dl.Gradient, stops: []const dl.Stop, alpha: f32 = 1 },
    /// Pixels that lie where they are, or again and again.
    tiles: struct { of: *const Tiles, alpha: f32 = 1 },
    /// A picture, once or again and again, under a matrix of its own (a canvas's pattern).
    picture: struct { of: pictures.Source, matrix: dl.Matrix = .identity, repeats: [2]bool, sampling: dl.Sampling = .smooth, alpha: f32 = 1 },
};

/// Pixels on the bitmap's own grid, `box` of them, which begin again past its end or not.
pub const Tiles = struct {
    pixels: pixels.Read,
    box: Box,
    repeats: bool,

    fn row(self: *const Tiles, y: i32, x: i32, out: pixels.Pixels) pixels.Read {
        const width = self.box.width();
        const line = if (self.repeats) @mod(y - self.box.top, self.box.bottom - self.box.top) else y - self.box.top;
        const own = self.pixels[@as(usize, @intCast(line)) * width ..][0..width];
        if (!self.repeats) return own[@intCast(x - self.box.left)..][0..out.len];
        var at: usize = @intCast(@mod(x - self.box.left, self.box.right - self.box.left));
        if (at + out.len <= width) return own[at..][0..out.len];
        var done: usize = 0;
        while (done < out.len) {
            const n = @min(width - at, out.len - done);
            @memcpy(out[done..][0..n], own[at..][0..n]);
            done += n;
            at = 0;
        }
        return out;
    }
};

/// What a clip lets through of each pixel in its box, where that is not all.
pub const ClipMask = struct {
    box: Box,
    amounts: []u8,
    /// Of each row: from where to where it lets all through, the longest such piece.
    whole: [][2]i32,

    /// One that lets nothing through.
    pub fn init(allocator: Allocator, box: Box) Allocator.Error!ClipMask {
        const amounts = try allocator.alloc(u8, box.width() * box.height());
        errdefer allocator.free(amounts);
        @memset(amounts, 0);
        const whole = try allocator.alloc([2]i32, box.height());
        @memset(whole, .{ box.left, box.left });
        return .{ .box = box, .amounts = amounts, .whole = whole };
    }

    pub fn deinit(self: *ClipMask, allocator: Allocator) void {
        allocator.free(self.amounts);
        allocator.free(self.whole);
        self.* = undefined;
    }

    pub fn row(self: *const ClipMask, y: i32) []u8 {
        const width = self.box.width();
        return self.amounts[@as(usize, @intCast(y - self.box.top)) * width ..][0..width];
    }

    // What the scan tells it (scan.zig).

    pub fn run(self: *ClipMask, y: i32, rows: usize, from: i32, to: i32, amount: u8) void {
        for (0..rows) |i| {
            const at = y + @as(i32, @intCast(i));
            @memset(self.row(at)[@intCast(from - self.box.left)..@intCast(to - self.box.left)], amount);
            const whole = &self.whole[@intCast(at - self.box.top)];
            if (amount == 255 and to - from > whole[1] - whole[0]) whole.* = .{ from, to };
        }
    }

    pub fn mask(self: *ClipMask, y: i32, rows: usize, from: i32, amounts: []const u8) void {
        for (0..rows) |i| @memcpy(self.row(y + @as(i32, @intCast(i)))[@intCast(from - self.box.left)..][0..amounts.len], amounts);
    }

    /// Lets through what `other` does as well.
    fn times(self: *ClipMask, other: *const ClipMask) void {
        for (self.whole, 0..) |*whole, i| {
            const y = self.box.top + @as(i32, @intCast(i));
            const theirs = other.row(y)[@intCast(self.box.left - other.box.left)..][0..self.box.width()];
            const own = self.row(y);
            pixels.both(own, own, theirs);
            const both = other.whole[@intCast(y - other.box.top)];
            whole.* = .{ @max(whole[0], both[0]), @min(whole[1], both[1]) };
            if (whole[1] < whole[0]) whole[1] = whole[0];
        }
    }
};

pub const Clip = struct {
    box: Box,
    /// Null: all of the box.
    mask: ?*ClipMask = null,
};

const State = struct {
    matrix: Matrix,
    clip: Clip,
    sheet: Sheet,
    /// What ends with this state.
    layer: ?sheets.Layer = null,
    owns_mask: bool = false,
    owns_sheet: bool = false,
    /// The same of pixels that are a tile's (`beginSheet`).
    owns_tile: bool = false,
    /// The bitmap that all of it is for, or the tile.
    whole: Box,
    /// How many bytes the sheets under this one and the masks up to here have.
    held: usize = 0,
};

/// What a shape is filled with, ready to be asked for rows of pixels.
const Source = union(enum) {
    solid: Solid,
    gradient: Gradient,
    tiles: *const Tiles,
    /// The same, but not over what is there: in its place.
    instead: *const Tiles,
    straight: pictures.Straight,
    aslant: pictures.Aslant,
};

pub const Letters = struct {
    ids: []const u16,
    places: []const dl.Point,
    /// Units to the em, and the rest as in `dl.GlyphRun`.
    size: f32,
    embolden: f32 = 0,
    slant: f32 = 0,
    outline: f32 = 0,
    /// How the line around them is drawn, where that is not as a page's text has it. `outline` is as wide as it.
    line: ?*const shapes.Line = null,
};

pub const Canvas = struct {
    allocator: Allocator,
    now: State,
    stack: std.ArrayList(State) = .empty,
    scan: Scan,
    /// Goes with the command that needed it.
    scratch: std.heap.ArenaAllocator,
    letter: glyphs.Outline = .{},
    room: shapes.Room,
    /// So many pixels more has a sheet around what is seen of it that backdrop filters look at, which bring in what is beside them.
    margin: i32 = 0,
    /// The device's pixels, where they are finer than these: the sides of a box go to those (`dl.Edges.snapped`). Null: to these.
    grid: ?geometry.Grid = null,
    /// How many bytes the sheets and the masks that are open may have together.
    most: usize = 1 << 30,
    /// A row of what the clip leaves of a mask, and one of a paint's colours.
    amounts: []u8 = &.{},
    colors: []Pixel = &.{},

    pub fn init(allocator: Allocator, bitmap: Bitmap) Allocator.Error!Canvas {
        const box: Box = .{ .right = @intCast(bitmap.width), .bottom = @intCast(bitmap.height) };
        invariant.assert(bitmap.pixels.len == @as(usize, bitmap.width) * bitmap.height, @src());
        var out: Canvas = .{
            .allocator = allocator,
            .now = .{ .matrix = .identity, .clip = .{ .box = box.within(box) }, .sheet = .{ .box = box, .pixels = bitmap.pixels }, .whole = box },
            .scan = .{ .allocator = allocator },
            .room = .{ .allocator = allocator },
            .scratch = .init(allocator),
        };
        errdefer out.deinit();
        try out.makeRoom(bitmap.width);
        return out;
    }

    pub fn deinit(self: *Canvas) void {
        self.drop();
        while (self.stack.pop()) |state| {
            self.now = state;
            self.drop();
        }
        self.stack.deinit(self.allocator);
        self.scan.deinit();
        self.room.deinit();
        self.scratch.deinit();
        self.letter.deinit(self.allocator);
        self.allocator.free(self.amounts);
        self.allocator.free(self.colors);
        self.* = undefined;
    }

    /// Frees what the state that ends has of its own.
    fn drop(self: *Canvas) void {
        const state = &self.now;
        if (state.owns_mask) {
            state.clip.mask.?.deinit(self.allocator);
            self.allocator.destroy(state.clip.mask.?);
        }
        if (state.owns_sheet) state.sheet.deinit(self.allocator);
        if (state.owns_tile) self.allocator.free(state.sheet.pixels);
    }

    fn makeRoom(self: *Canvas, width: usize) Allocator.Error!void {
        if (self.colors.len >= width) return;
        const amounts = try self.allocator.alloc(u8, width);
        errdefer self.allocator.free(amounts);
        const colors = try self.allocator.alloc(Pixel, width);
        self.allocator.free(self.amounts);
        self.allocator.free(self.colors);
        self.amounts = amounts;
        self.colors = colors;
    }

    // What holds.

    /// What is set from now on ends with the `restore` that goes with it.
    pub fn save(self: *Canvas) Allocator.Error!void {
        try self.stack.append(self.allocator, self.now);
        self.now.layer = null;
        self.now.owns_mask = false;
        self.now.owns_sheet = false;
        self.now.owns_tile = false;
    }

    pub fn restore(self: *Canvas) Allocator.Error!void {
        const state = &self.now;
        if (state.layer) |*layer| try self.finishLayer(layer);
        self.drop();
        self.now = self.stack.pop().?;
    }

    pub fn setMatrix(self: *Canvas, matrix: *const Matrix) void {
        self.now.matrix = matrix.*;
    }

    pub fn transform(self: *Canvas, matrix: *const Matrix) void {
        self.now.matrix = self.now.matrix.multiply(matrix);
    }

    /// Which pixels `rect` may touch, in what the clip lets through.
    pub fn seen(self: *const Canvas, rect: *const dl.Rect) Box {
        return Box.ofRect(rect, &self.now.matrix).wider(1, 1).within(self.now.clip.box);
    }

    /// The same for a line along `path`.
    pub fn seenLine(self: *const Canvas, path: shapes.Path, line: *const shapes.Line) Box {
        const bounds = path.bounds() orelse return .{};
        const reach: f32 = @floatCast(@min(line.reach(), 1e9));
        return self.seen(&.of(bounds.x - reach, bounds.y - reach, bounds.width + 2 * reach, bounds.height + 2 * reach));
    }

    pub fn isAllClipped(self: *const Canvas) bool {
        return self.now.clip.box.isEmpty();
    }

    pub fn clipRect(self: *Canvas, shape: *const dl.RoundRect, edges: dl.Edges) Allocator.Error!void {
        // (Two such clips beside one another share a side: on finer pixels than these it goes to the nearest of these, so that nothing shines through between them.)
        const on = self.onPixels(shape, edges) orelse if (self.sidesOn(&shape.rect, edges)) |sides| nearest(sides) else null;
        if (on) |box| if (!shape.isRound()) {
            self.now.clip.box = self.now.clip.box.within(box);
            return;
        };
        const box = self.seen(&shape.rect);
        self.scan.begin(box);
        if (!box.isEmpty()) try self.addRoundRect(shape, edges);
        return self.clipScan(.nonzero);
    }

    pub fn clipPath(self: *Canvas, path: shapes.Path, rule: dl.FillRule) Allocator.Error!void {
        const box: Box = if (path.bounds()) |bounds| self.seen(&bounds) else .{};
        self.scan.begin(box);
        if (!box.isEmpty()) {
            var pen: Pen = .init(&self.scan, &self.now.matrix);
            try pen.path(path);
            self.scan.is_simple = pen.isSimple();
        }
        return self.clipScan(rule);
    }

    /// Only what is in the shape on the scan is let through from now on.
    fn clipScan(self: *Canvas, rule: dl.FillRule) Allocator.Error!void {
        const box = self.scan.box;
        const before = self.now.clip.mask;
        if (box.isEmpty()) {
            self.now.clip.box = .{};
            return;
        }
        const more = if (self.now.owns_mask) 0 else box.width() * box.height();
        if (self.now.held + more > self.most) return error.OutOfMemory;
        const own = try self.allocator.create(ClipMask);
        errdefer self.allocator.destroy(own);
        own.* = try .init(self.allocator, box);
        errdefer own.deinit(self.allocator);
        try self.scan.finish(rule, own);
        if (before) |mask| {
            own.times(mask);
            if (self.now.owns_mask) {
                mask.deinit(self.allocator);
                self.allocator.destroy(mask);
            }
        }
        self.now.clip = .{ .box = box, .mask = own };
        self.now.owns_mask = true;
        self.now.held += more;
    }

    // Sheets.

    /// How many pixels a sheet may have for what its filters bring in from beside the picture: eight times those of the picture itself, and never more than 16 million, which a filter counts with in
    /// planes of 256 MB.
    fn mostOfSheet(self: *const Canvas) usize {
        const whole = &self.now.whole;
        return std.math.clamp(8 * whole.width() * whole.height(), 1 << 22, 1 << 24);
    }

    /// What comes is drawn on a sheet of its own, until the `restore` that goes with this. The filters are borrowed until then.
    pub fn beginLayer(self: *Canvas, how: *const sheets.How) Allocator.Error!void {
        const clip = self.now.clip;
        const matrix = &self.now.matrix.near(middleOf(&how.bounds));
        const bounds = Box.ofRect(&how.bounds, &self.now.matrix).wider(1, 1);
        // What of it is seen, and what of the rest its filters bring in there.
        const margin = if (how.is_looked_at) self.margin else 0;
        var box = sheets.neededFor(how.list, how.filters, matrix, clip.box).wider(margin, margin).within(bounds);
        // (A shadow that falls so far that all between it and what throws it is larger than any page has nothing to fall from. And of many sheets in one another, each of which looks farther than the
        // one that it is on, the last look at the picture alone.)
        const held = self.now.held + self.now.sheet.bytesUsed();
        if (held > self.most) return error.OutOfMemory;
        const pixels_of_it = box.width() * box.height();
        if (pixels_of_it > self.mostOfSheet() or held + 4 * pixels_of_it > self.most / 8) box = clip.box.within(bounds).within(self.now.whole);
        const behind: ?Sheet = if (how.backdrop.len != 0) try self.behindOf(how, box) else null;
        defer if (behind) |sheet| self.allocator.free(sheet.pixels);
        try self.save();
        errdefer self.now = self.stack.pop().?;
        try self.makeRoom(box.width());
        var own: Sheet = try .init(self.allocator, box);
        errdefer own.deinit(self.allocator);
        self.now.layer = .{ .how = how.*, .clip = clip, .under = self.now.sheet, .matrix = matrix.* };
        self.now.sheet = own;
        self.now.owns_sheet = true;
        self.now.held = held;
        self.now.clip = .{ .box = box };
        if (behind) |sheet| {
            const tiles: Tiles = .{ .pixels = sheet.pixels, .box = sheet.box, .repeats = false };
            own.ready(sheet.box);
            self.scan.begin(sheet.box);
            try self.addRoundRect(&how.behind, .snapped);
            var brush: Brush = .{ .canvas = self, .source = .{ .instead = &tiles }, .amount = amountOf(1) };
            try self.scan.finish(.nonzero, &brush);
        }
    }

    /// What is behind a sheet to come, which is of `sheet`, its backdrop filters done to it; null where nothing of that is seen.
    fn behindOf(self: *Canvas, how: *const sheets.How, sheet: Box) Allocator.Error!?Sheet {
        const rect = &how.behind.rect;
        const whole = self.onPixels(&.{ .rect = rect.* }, .snapped) orelse self.touched(rect);
        // The sheets that it looks at, from the one that it lies on to that of the root.
        var under: std.ArrayList(Sheet) = .empty;
        defer under.deinit(self.allocator);
        try under.append(self.allocator, self.now.sheet);
        var state = &self.now;
        var i = self.stack.items.len;
        while (true) {
            if (state.layer) |*layer| {
                if (layer.how.root != .passes) break;
                try under.append(self.allocator, layer.under);
            }
            if (i == 0) break;
            i -= 1;
            state = &self.stack.items[i];
        }
        const all = whole.within(under.items[under.items.len - 1].box);
        const box = all.within(sheet);
        if (box.isEmpty() or all.width() * all.height() > self.mostOfSheet()) return null;
        for (under.items) |*one| one.ready(all);
        return try sheets.behind(self.allocator, how.list, under.items, all, how.backdrop, &self.now.matrix.near(middleOf(&how.bounds)), box, how.drawer);
    }

    fn finishLayer(self: *Canvas, its: *const sheets.Layer) Allocator.Error!void {
        // (A filter may have something drawn, and `now` is of that then.)
        const layer = its.*;
        const how = &layer.how;
        const clip = &layer.clip;
        if (clip.box.isEmpty()) return;
        var sheet = self.now.sheet;
        if (how.filters.len != 0) sheet = try sheets.filtered(self.allocator, how.list, &sheet, how.filters, &layer.matrix, clip.box, how.drawer);
        defer if (how.filters.len != 0) self.allocator.free(sheet.pixels);
        const opacity: u16 = @intFromFloat(@round(std.math.clamp(how.opacity, 0, 1) * 65535));
        // What a mode does beside the sheet it does in all that the clip lets through, as if the sheet were empty there: to what is there.
        const all = sheets.changesBeside(how.mode);
        const own = sheet.box.within(clip.box);
        var parts: sheets.Used = .init(if (all) clip.box else own, &sheet, if (all) &layer.under else null);
        while (parts.next()) |box| {
            const both = box.within(own);
            layer.under.ready(box);
            sheet.ready(both);
            var y = box.top;
            while (y < box.bottom) : (y += 1) {
                const under = layer.under.row(y, box.left, box.right);
                const colors: pixels.Read = if (!all) sheet.row(y, box.left, box.right) else blk: {
                    const row: pixels.Pixels = self.colors[0..under.len];
                    pixels.set(row, 0);
                    if (y >= both.top and y < both.bottom) @memcpy(row[@intCast(both.left - box.left)..@intCast(both.right - box.left)], sheet.row(y, both.left, both.right));
                    break :blk row;
                };
                const mask: ?[]const u8 = if (clip.mask) |mask| mask.row(y)[@intCast(box.left - mask.box.left)..][0..under.len] else null;
                if (how.mode == .normal) pixels.put(under, colors, mask, opacity) else sheets.mix(how.mode, under, colors, mask, how.opacity);
            }
        }
    }

    /// What comes is drawn on pixels of its own, `box` of them, which are nobody's until `endSheet`: under `matrix` alone, and clipped by nothing.
    pub fn beginSheet(self: *Canvas, box: Box, matrix: *const Matrix) Allocator.Error!void {
        try self.save();
        errdefer self.now = self.stack.pop().?;
        try self.makeRoom(box.width());
        const own = try pixels.alloc(self.allocator, box.width() * box.height());
        pixels.set(own, 0);
        self.now = .{ .matrix = matrix.*, .clip = .{ .box = box }, .sheet = .{ .box = box, .pixels = own }, .owns_tile = true, .whole = box, .held = self.now.held + self.now.sheet.bytesUsed() + 4 * own.len };
    }

    /// The pixels, which are the caller's from now on.
    pub fn endSheet(self: *Canvas) pixels.Pixels {
        const own = self.now.sheet.pixels;
        self.now.owns_tile = false;
        self.drop();
        self.now = self.stack.pop().?;
        return own;
    }

    // Shapes.

    /// `paint` on all that `box` has.
    pub fn fillAll(self: *Canvas, box: Box, paint: Paint) Allocator.Error!void {
        const all = box.within(self.now.clip.box);
        if (all.isEmpty()) return;
        defer _ = self.scratch.reset(.retain_capacity);
        var own = try self.brushOf(paint, all) orelse return;
        own.run(all.top, all.height(), all.left, all.right, 255);
    }

    pub fn fillRect(self: *Canvas, rect: *const dl.Rect, edges: dl.Edges, paint: Paint) Allocator.Error!void {
        return self.fillRoundRect(&.{ .rect = rect.* }, edges, paint);
    }

    /// Nothing is in `rect` any more, as far as the clip lets that be; and less than there was in a pixel that it has a part of.
    pub fn clearRect(self: *Canvas, rect: *const dl.Rect) Allocator.Error!void {
        if (self.onPixels(&.{ .rect = rect.* }, .exact)) |own| if (self.now.clip.mask == null) {
            const all = own.within(self.now.clip.box);
            self.now.sheet.ready(all);
            var y = all.top;
            while (y < all.bottom) : (y += 1) pixels.set(self.now.sheet.row(y, all.left, all.right), 0);
            return;
        };
        try self.beginLayer(&.{ .bounds = rect.*, .mode = .destination_out });
        try self.fillRect(rect, .exact, .{ .color = .black });
        return self.restore();
    }

    pub fn fillRoundRect(self: *Canvas, shape: *const dl.RoundRect, edges: dl.Edges, paint: Paint) Allocator.Error!void {
        const box = self.seen(&shape.rect);
        if (box.isEmpty()) return;
        if (!shape.isRound()) if (self.onPixels(shape, edges)) |own| {
            const all = own.within(self.now.clip.box);
            if (all.isEmpty()) return;
            var brush = try self.brushOf(paint, all) orelse return;
            return brush.run(all.top, all.height(), all.left, all.right, 255);
        } else if (paint == .color and self.now.matrix.keepsRectangles()) return self.fillBetween(self.sidesOn(&shape.rect, edges) orelse self.sidesOf(&shape.rect), box, paint);
        self.scan.begin(box);
        try self.addRoundRect(shape, edges);
        return self.fillScan(.nonzero, paint);
    }

    /// A rectangle whose `sides` (left, top, right, bottom) are between pixels, in one colour, as far as it is in `box`: a pixel at a side has as much of it as is on that pixel. The scan would say the same, and
    /// needs more for it than for the pixels.
    fn fillBetween(self: *Canvas, sides: [4]f64, box: Box, paint: Paint) Allocator.Error!void {
        const columns: Stretches = .between(sides[0], sides[2], box.left, box.right);
        const rows: Stretches = .between(sides[1], sides[3], box.top, box.bottom);
        var brush = try self.brushOf(paint, box) orelse return;
        for (rows.all[0..rows.count]) |*down| for (columns.all[0..columns.count]) |*across| {
            const amount = pixels.byteOf(down.much * across.much);
            if (amount != 0) brush.run(down.from, @intCast(down.to - down.from), across.from, across.to, amount);
        };
    }

    /// The pixels in one direction that a side of a rectangle is on: the one that it begins in, those that it is all over, and the one that it ends in.
    const Stretches = struct {
        all: [3]struct { from: i32, to: i32, much: f32 } = undefined,
        count: usize = 0,

        /// From `a` to `b`, of `first` to `end`.
        fn between(a: f64, b: f64, first: i32, end: i32) Stretches {
            const from = @max(a, @as(f64, @floatFromInt(first)));
            const to = @min(b, @as(f64, @floatFromInt(end)));
            var out: Stretches = .{};
            if (!(from < to)) return out;
            const begins = @floor(from);
            const ends = @floor(to);
            if (begins == ends) {
                out.add(begins, begins + 1, to - from);
                return out;
            }
            const inner = @ceil(from);
            if (from > begins) out.add(begins, inner, inner - from);
            if (ends > inner) out.add(inner, ends, 1);
            if (to > ends) out.add(ends, ends + 1, to - ends);
            return out;
        }

        fn add(self: *Stretches, from: f64, to: f64, much: f64) void {
            self.all[self.count] = .{ .from = @intFromFloat(from), .to = @intFromFloat(to), .much = @floatCast(much) };
            self.count += 1;
        }
    };

    /// What is between two of them.
    pub fn fillRing(self: *Canvas, outer: *const dl.RoundRect, inner: *const dl.RoundRect, paint: Paint) Allocator.Error!void {
        const box = self.seen(&outer.rect);
        const other = self.seen(&inner.rect);
        if (box.isEmpty() and other.isEmpty()) return;
        self.scan.begin(if (box.isEmpty()) other else if (other.isEmpty()) box else .{ .left = @min(box.left, other.left), .top = @min(box.top, other.top), .right = @max(box.right, other.right), .bottom = @max(box.bottom, other.bottom) });
        try self.addRoundRect(outer, .snapped);
        try self.addPlaced(inner, self.holeSides(&outer.rect, &inner.rect));
        return self.fillScan(.evenodd, paint);
    }

    pub fn fillPath(self: *Canvas, path: shapes.Path, rule: dl.FillRule, paint: Paint) Allocator.Error!void {
        const bounds = path.bounds() orelse return;
        const box = self.seen(&bounds);
        if (box.isEmpty()) return;
        self.scan.begin(box);
        var pen: Pen = .init(&self.scan, &self.now.matrix);
        try pen.path(path);
        self.scan.is_simple = pen.isSimple();
        return self.fillScan(rule, paint);
    }

    pub fn strokePath(self: *Canvas, path: shapes.Path, line: *const shapes.Line, paint: Paint) Allocator.Error!void {
        const box = self.seenLine(path, line);
        if (box.isEmpty()) return;
        self.scan.begin(box);
        var pen: Pen = .init(&self.scan, &self.now.matrix);
        try pen.stroke(path, line, &self.room);
        self.scan.is_simple = pen.isSimple();
        return self.fillScan(.nonzero, paint);
    }

    /// The part `source` has of a picture on `target`.
    pub fn drawImage(self: *Canvas, source: *const pictures.Source, target: *const dl.Rect, sampling: dl.Sampling, edges: dl.Edges, opacity: f32) Allocator.Error!void {
        const box = self.seen(target);
        if (box.isEmpty() or !(source.part.width > 0 and source.part.height > 0) or !(opacity > 0)) return;
        self.now.sheet.ready(box);
        const matrix = &self.now.matrix;
        const shape: dl.RoundRect = .{ .rect = target.* };
        const amount: u8 = @intFromFloat(@round(@min(opacity, 1) * 255));
        const scratch = self.scratch.allocator();
        defer _ = self.scratch.reset(.retain_capacity);
        const straight = matrix.keepsRectangles() and matrix.m[1] == 0;
        if (straight) {
            const own = self.onPixels(&shape, edges);
            const near = matrix.apply(.{ .x = target.x, .y = target.y });
            const far = matrix.apply(.{ .x = @as(f64, target.x) + target.width, .y = @as(f64, target.y) + target.height });
            var on: [4]f64 = .{ near.x, near.y, far.x, far.y };
            // Where it is on whole pixels, the picture is as large as they are, and turned over as it was.
            if (if (own) |o| sidesOfBox(o) else self.sidesOn(target, edges)) |sides| {
                const l, const t, const r, const b = sides;
                on = .{ if (matrix.m[0] > 0) l else r, if (matrix.m[4] > 0) t else b, if (matrix.m[0] > 0) r else l, if (matrix.m[4] > 0) b else t };
            }
            const all = (own orelse box).within(self.now.clip.box);
            if (all.isEmpty() or on[0] == on[2] or on[1] == on[3]) return;
            var brush: Brush = .{ .canvas = self, .source = .{ .straight = try .init(scratch, source.*, on, all, sampling) } };
            if (own != null) return brush.run(all.top, all.height(), all.left, all.right, amount);
            brush.amount = amount;
            self.scan.begin(all);
            try self.addRoundRect(&shape, edges);
            return self.scan.finish(.nonzero, &brush);
        }
        const own = self.onPixels(&shape, edges);
        var place: [4]f64 = .{ target.x, target.y, @as(f64, target.x) + target.width, @as(f64, target.y) + target.height };
        if (if (own) |o| sidesOfBox(o) else self.sidesOn(target, edges)) |sides| {
            const back = matrix.inverse() orelse return;
            const a = back.apply(.{ .x = sides[0], .y = sides[1] });
            const b = back.apply(.{ .x = sides[2], .y = sides[3] });
            place = .{ @min(a.x, b.x), @min(a.y, b.y), @max(a.x, b.x), @max(a.y, b.y) };
        }
        var brush: Brush = .{ .canvas = self, .source = .{ .aslant = try pictures.Aslant.init(scratch, source.*, place, matrix, sampling, box) orelse return }, .amount = amount };
        self.scan.begin(box);
        try self.addRoundRect(&shape, edges);
        return self.scan.finish(.nonzero, &brush);
    }

    /// The shadow of a box, which itself is not painted on.
    pub fn drawShadow(self: *Canvas, shadow: *const dl.Shadow) Allocator.Error!void {
        const m = &self.now.matrix.near(middleOf(&shadow.shape.rect));
        // (Softer than that it is the same grey on any page.)
        const sigma = @min(4096, shadow.sigma * @sqrt(@abs(m.m[0] * m.m[4] - m.m[1] * m.m[3])));
        const reach = blurs.reachOf(sigma);
        const is_inside = shadow.inset == .yes;
        const thrown = self.onPixels(&shadow.shape, .snapped);
        const area = if (is_inside) self.seen(&shadow.box.rect) else (thrown orelse self.touched(&shadow.shape.rect)).wider(reach, reach).within(self.now.clip.box);
        if (area.isEmpty()) return;
        var own = try self.brushOf(.{ .color = shadow.color }, area) orelse return;
        const scratch = self.scratch.allocator();
        defer _ = self.scratch.reset(.retain_capacity);
        const dark: shadows.Dark = try .init(self, &shadow.shape, thrown, sigma, area);
        var box: ClipMask = try .init(scratch, area);
        self.scan.begin(area);
        try self.addRoundRect(&shadow.box, .snapped);
        try self.scan.finish(.nonzero, &box);
        const row = try scratch.alloc(u8, area.width());
        var y = area.top;
        while (y < area.bottom) : (y += 1) {
            // Outside of the box, where it lets nothing through; or in it.
            const whole = box.whole[@intCast(y - area.top)];
            const parts: [2][2]i32 = if (is_inside) .{ .{ area.left, area.right }, .{ 0, 0 } } else .{ .{ area.left, whole[0] }, .{ whole[1], area.right } };
            for (parts) |part| {
                if (part[0] >= part[1]) continue;
                const amounts = row[0..@intCast(part[1] - part[0])];
                dark.row(y, part[0], amounts);
                const theirs = box.row(y)[@intCast(part[0] - area.left)..][0..amounts.len];
                if (is_inside) {
                    for (amounts) |*a| a.* = 255 - a.*;
                    pixels.both(amounts, amounts, theirs);
                } else pixels.without(amounts, amounts, theirs);
                own.mask(y, 1, part[0], amounts);
            }
        }
    }

    // Letters.

    /// Larger than that, in pixels to the em, a letter is drawn as a path: its mask is large, and seldom asked for again.
    const most_of_mask = 128;

    /// `key` is the font's (`dl.Font.key`), as `masks` knows it.
    pub fn drawLetters(self: *Canvas, font: *const glyphs.Font, key: u64, masks: *glyphs.Masks, run: *const Letters, paint: Paint) Allocator.Error!void {
        const clip = self.now.clip.box;
        if (clip.isEmpty() or !(run.size > 0)) return;
        const m = &self.now.matrix;
        const size = m.m[0] * run.size;
        var brush = try self.brushOf(paint, .{}) orelse return;
        defer if (paint == .gradient) {
            _ = self.scratch.reset(.retain_capacity);
        };
        if (m.isUpright() and m.m[0] == m.m[4] and run.outline == 0 and size <= most_of_mask) {
            // No letter is larger than so many of its size around its origin that anybody has seen.
            const high: i32 = @intFromFloat(@ceil(size * 4));
            const wide: i32 = @intFromFloat(@ceil(size * 24));
            const there = clip.wider(wide, high);
            for (run.ids, run.places) |id, place| {
                const origin = m.apply(.of(place));
                const x = geometry.whole(@floor(origin.x));
                const y = geometry.whole(@floor(origin.y));
                if (x < there.left or x > there.right or y < there.top or y > there.bottom) continue;
                const mask = try masks.at(font, key, id, @floatCast(size), .{ .slant = run.slant, .embolden = run.embolden }, .{ .x = @floatCast(origin.x), .y = @floatCast(origin.y) }) orelse continue;
                if (mask.block) |own| {
                    // One that is a block has its sides on whole pixels as any box has, so that two of them beside one another touch (`dl.GlyphRun`).
                    const down = @floor(origin.y + 0.5) - m.m[5];
                    try self.fillRect(&.of(@floatCast(place.x + own.x / m.m[0]), @floatCast((down + own.y) / m.m[4]), @floatCast(own.width / m.m[0]), @floatCast(own.height / m.m[4])), .snapped, paint);
                    continue;
                }
                const box: Box = .{ .left = mask.left, .top = mask.top, .right = mask.left + @as(i32, @intCast(mask.width)), .bottom = mask.top + @as(i32, @intCast(mask.height)) };
                const part = box.within(clip);
                if (part.isEmpty()) continue;
                self.now.sheet.ready(part);
                const first: usize = @intCast(part.left - box.left);
                if (self.now.clip.mask == null and brush.source == .solid) {
                    const sheet = &self.now.sheet;
                    pixels.stamp(sheet.pixels[@as(usize, @intCast(part.top - sheet.box.top)) * sheet.box.width() + @as(usize, @intCast(part.left - sheet.box.left)) ..], sheet.box.width(), brush.source.solid, mask.coverage[@as(usize, @intCast(part.top - box.top)) * mask.width + first ..], mask.width, part.width(), part.height());
                    continue;
                }
                for (@intCast(part.top - box.top)..@intCast(part.bottom - box.top)) |line| {
                    brush.mask(box.top + @as(i32, @intCast(line)), 1, part.left, mask.coverage[line * mask.width + first ..][0..part.width()]);
                }
            }
            return;
        }
        const is_level = m.isAffine() and m.m[1] == 0 and m.m[3] == 0 and m.m[4] != 0;
        const is_upright = m.isAffine() and m.m[0] == 0 and m.m[4] == 0 and m.m[1] != 0;
        for (run.ids, run.places) |id, place| {
            // A line of text that is level stands on a whole pixel, and one that goes straight down or up (`dl.GlyphRun`).
            const y = if (is_level) (@floor(m.m[4] * place.y + m.m[5] + 0.5) - m.m[5]) / m.m[4] else if (is_upright) (@floor(m.m[1] * place.y + m.m[2] + 0.5) - m.m[2]) / m.m[1] else place.y;
            const letter = &self.letter;
            letter.clear();
            try font.outline(self.allocator, id, run.size, .{ .slant = run.slant, .embolden = if (run.outline > 0) 0 else run.embolden }, letter);
            if ((is_level or is_upright) and run.outline == 0) if (font.blockOf(id, run.size, letter)) |own| {
                try self.fillRect(&.of(@floatCast(place.x + own.x), @floatCast(y + own.y), own.width, own.height), .snapped, paint);
                continue;
            };
            const path: shapes.Path = .{ .verbs = letter.verbs.items, .points = letter.points.items };
            const bounds = path.bounds() orelse continue;
            const line: shapes.Line = if (run.line) |line| line.* else .{ .width = run.outline, .miter_limit = 4 };
            const reach: f64 = if (run.outline > 0) line.reach() else 0;
            const box = self.seen(&.of(@floatCast(bounds.x + place.x - reach), @floatCast(bounds.y + y - reach), @floatCast(bounds.width + 2 * reach), @floatCast(bounds.height + 2 * reach)));
            if (box.isEmpty()) continue;
            self.now.sheet.ready(box);
            self.scan.begin(box);
            var pen: Pen = .init(&self.scan, &m.moved(place.x, y));
            if (run.outline > 0) try pen.stroke(path, &line, &self.room) else try pen.path(path);
            try self.scan.finish(.nonzero, &brush);
        }
    }

    // The way of all of them.

    fn middleOf(rect: *const dl.Rect) P {
        return .{ .x = @as(f64, rect.x) + rect.width / 2, .y = @as(f64, rect.y) + rect.height / 2 };
    }

    /// The whole pixels that a shape's rectangle is on, where it is to be on whole ones or is, and the matrix leaves it a rectangle.
    fn onPixels(self: *const Canvas, shape: *const dl.RoundRect, edges: dl.Edges) ?Box {
        const m = &self.now.matrix;
        if (!m.keepsRectangles()) return null;
        const r = &shape.rect;
        const a = m.apply(.{ .x = r.x, .y = r.y });
        const b = m.apply(.{ .x = @as(f64, r.x) + r.width, .y = @as(f64, r.y) + r.height });
        // (On the device's: `sidesOn`.)
        if (edges == .snapped and self.grid != null) return null;
        if (edges != .snapped) {
            // One that stands on whole pixels as it is, or by so little beside them that no pixel at its edge has another number of 255.
            for ([_]f64{ a.x, a.y, b.x, b.y }) |side| if (!(@abs(@round(side) - side) < 1.0 / 1024.0)) return null;
        }
        const left, const right = geometry.snapped(@min(a.x, b.x), @max(a.x, b.x));
        const top, const bottom = geometry.snapped(@min(a.y, b.y), @max(a.y, b.y));
        return .{ .left = geometry.whole(left), .top = geometry.whole(top), .right = geometry.whole(right), .bottom = geometry.whole(bottom) };
    }

    /// Its edges on the scan.
    pub fn addRoundRect(self: *Canvas, shape: *const dl.RoundRect, edges: dl.Edges) Allocator.Error!void {
        return self.addPlaced(shape, if (self.onPixels(shape, edges)) |box| sidesOfBox(box) else self.sidesOn(&shape.rect, edges));
    }

    /// Where the matrix, which keeps rectangles, has the sides of `rect`: left, top, right, bottom.
    fn sidesOf(self: *const Canvas, rect: *const dl.Rect) [4]f64 {
        const m = &self.now.matrix;
        const a = m.apply(.{ .x = rect.x, .y = rect.y });
        const b = m.apply(.{ .x = @as(f64, rect.x) + rect.width, .y = @as(f64, rect.y) + rect.height });
        return .{ @min(a.x, b.x), @min(a.y, b.y), @max(a.x, b.x), @max(a.y, b.y) };
    }

    /// Where a shape's rectangle has its sides that are to be on whole pixels, where the device's are finer than these and it is one still. Null: `onPixels` says it, or nobody moves them.
    fn sidesOn(self: *const Canvas, rect: *const dl.Rect, edges: dl.Edges) ?[4]f64 {
        const grid = self.grid orelse return null;
        if (edges != .snapped or !self.now.matrix.keepsRectangles()) return null;
        const sides = self.sidesOf(rect);
        const left, const right = grid.snappedFrom(sides[0], sides[2], grid.x);
        const top, const bottom = grid.snappedFrom(sides[1], sides[3], grid.y);
        return .{ left, top, right, bottom };
    }

    fn sidesOfBox(box: Box) [4]f64 {
        return .{ @floatFromInt(box.left), @floatFromInt(box.top), @floatFromInt(box.right), @floatFromInt(box.bottom) };
    }

    /// The nearest of these pixels to `sides`.
    fn nearest(sides: [4]f64) Box {
        const left, const right = geometry.snapped(sides[0], sides[2]);
        const top, const bottom = geometry.snapped(sides[1], sides[3]);
        return .{ .left = geometry.whole(left), .top = geometry.whole(top), .right = geometry.whole(right), .bottom = geometry.whole(bottom) };
    }

    /// All the pixels that a box may be on whose sides are to be on whole ones.
    fn touched(self: *const Canvas, rect: *const dl.Rect) Box {
        const box: Box = .ofRect(rect, &self.now.matrix);
        return if (self.grid == null) box else box.wider(1, 1);
    }

    /// Where the hole `inner` of `outer` has its sides (`geometry.holeSnapped`), on these pixels or on the device's. Null: the matrix leaves it no rectangle.
    fn holeSides(self: *const Canvas, outer: *const dl.Rect, inner: *const dl.Rect) ?[4]f64 {
        const m = &self.now.matrix;
        if (!m.keepsRectangles()) return null;
        var x: [2][2]f64 = undefined;
        var y: [2][2]f64 = undefined;
        for ([2]*const dl.Rect{ outer, inner }, &x, &y) |r, *across, *down| {
            const a = m.apply(.{ .x = r.x, .y = r.y });
            const b = m.apply(.{ .x = @as(f64, r.x) + r.width, .y = @as(f64, r.y) + r.height });
            across.* = .{ @min(a.x, b.x), @max(a.x, b.x) };
            down.* = .{ @min(a.y, b.y), @max(a.y, b.y) };
        }
        const left, const right = if (self.grid) |grid| grid.holeSnappedFrom(x[0], x[1], grid.x) else geometry.holeSnapped(x[0], x[1]);
        const top, const bottom = if (self.grid) |grid| grid.holeSnappedFrom(y[0], y[1], grid.y) else geometry.holeSnapped(y[0], y[1]);
        const most: f64 = Box.most;
        return .{ std.math.clamp(left, -most, most), std.math.clamp(top, -most, most), std.math.clamp(right, -most, most), std.math.clamp(bottom, -most, most) };
    }

    /// Its edges on the scan, with its sides at `on` (left, top, right, bottom), or where it is.
    fn addPlaced(self: *Canvas, shape: *const dl.RoundRect, on: ?[4]f64) Allocator.Error!void {
        const m = &self.now.matrix;
        const r = &shape.rect;
        var x0: f64 = r.x;
        var y0: f64 = r.y;
        var x1 = x0 + r.width;
        var y1 = y0 + r.height;
        if (on) |sides| {
            if (!(sides[0] < sides[2] and sides[1] < sides[3])) return;
            // The same corners, on the box as it now is: seen back through the matrix, whose scale the radii have.
            const back = m.inverse() orelse return;
            const a = back.apply(.{ .x = sides[0], .y = sides[1] });
            const b = back.apply(.{ .x = sides[2], .y = sides[3] });
            x0 = @min(a.x, b.x);
            y0 = @min(a.y, b.y);
            x1 = @max(a.x, b.x);
            y1 = @max(a.y, b.y);
        }
        const is_first = self.scan.edges.items.len == 0;
        var pen: Pen = .init(&self.scan, m);
        try if (shape.isRound()) pen.roundRect(x0, y0, x1, y1, &shape.radii) else pen.rect(x0, y0, x1, y1);
        // (A row between the corners is like the one before it: many such go faster all at once.)
        self.scan.is_simple = is_first and shape.isRound() and pen.isSimple() and self.scan.box.width() * self.scan.box.height() < 1024;
    }

    fn fillScan(self: *Canvas, rule: dl.FillRule, paint: Paint) Allocator.Error!void {
        if (self.scan.edges.items.len == 0) return;
        var own = try self.brushOf(paint, self.scan.box) orelse return;
        defer _ = self.scratch.reset(.retain_capacity);
        return self.scan.finish(rule, &own);
    }

    /// To draw in `box`, or in what the sheet was made ready for. Null: with it nothing would be seen. What it needs is in the scratch until that is reset.
    fn brushOf(self: *Canvas, paint: Paint, box: Box) Allocator.Error!?Brush {
        self.now.sheet.ready(box);
        const matrix = &self.now.matrix;
        return switch (paint) {
            .color => |color| blk: {
                const solid: Solid = .of(color, 1);
                break :blk if (solid.isNothing()) null else .{ .canvas = self, .source = .{ .solid = solid } };
            },
            .gradient => |g| .{ .canvas = self, .source = .{ .gradient = try Gradient.init(self.scratch.allocator(), g.of, g.stops, matrix, g.alpha) orelse return null } },
            .tiles => |t| .{ .canvas = self, .source = .{ .tiles = t.of }, .amount = amountOf(t.alpha) },
            .picture => |p| blk: {
                const own = matrix.multiply(&.of(p.matrix));
                const part = p.of.part;
                var aslant = try pictures.Aslant.init(self.scratch.allocator(), p.of, .{ part.x, part.y, @as(f64, part.x) + part.width, @as(f64, part.y) + part.height }, &own, p.sampling, box) orelse return null;
                aslant.repeats = p.repeats;
                aslant.is_alone = true;
                break :blk .{ .canvas = self, .source = .{ .aslant = aslant }, .amount = amountOf(p.alpha) };
            },
        };
    }

    fn amountOf(alpha: f32) u8 {
        return @intFromFloat(@round(std.math.clamp(alpha, 0, 1) * 255));
    }
};

/// Puts a paint where a shape is, as the clip lets it through: what a scan tells of it (scan.zig), and a letter's mask.
const Brush = struct {
    canvas: *Canvas,
    source: Source,
    /// So much of all of it.
    amount: u8 = 255,

    pub fn run(self: *Brush, y: i32, rows: usize, from: i32, to: i32, amount: u8) void {
        const clip = self.canvas.now.clip.mask;
        if (clip == null and self.source == .solid) {
            const much = self.muchOf(amount);
            const solid = self.source.solid;
            return pixels.fillBlock(self.canvas.now.sheet.block(y, rows, from, to), self.canvas.now.sheet.box.width(), @intCast(to - from), rows, if (much == 255) solid else solid.times(much));
        }
        for (0..rows) |i| {
            const at = y + @as(i32, @intCast(i));
            const through = clip orelse {
                self.lay(at, from, to, amount, null);
                continue;
            };
            // Where the clip lets all through nothing is asked twice.
            const whole = through.whole[@intCast(at - through.box.top)];
            const first = std.math.clamp(whole[0], from, to);
            const last = std.math.clamp(whole[1], first, to);
            for ([2][2]i32{ .{ from, first }, .{ last, to } }) |part| {
                if (part[0] < part[1]) self.lay(at, part[0], part[1], amount, through.row(at)[@intCast(part[0] - through.box.left)..@intCast(part[1] - through.box.left)]);
            }
            if (first < last) self.lay(at, first, last, amount, null);
        }
    }

    pub fn mask(self: *Brush, y: i32, rows: usize, from: i32, amounts: []const u8) void {
        const to = from + @as(i32, @intCast(amounts.len));
        for (0..rows) |i| {
            const at = y + @as(i32, @intCast(i));
            var own = amounts;
            if (self.canvas.now.clip.mask) |clip| {
                const whole = clip.whole[@intCast(at - clip.box.top)];
                if (from < whole[0] or to > whole[1]) {
                    const both = self.canvas.amounts[0..amounts.len];
                    pixels.both(both, amounts, clip.row(at)[@intCast(from - clip.box.left)..][0..amounts.len]);
                    own = both;
                }
            }
            self.lay(at, from, to, 255, own);
        }
    }

    fn muchOf(self: *const Brush, amount: u8) u8 {
        return if (self.amount == 255) amount else if (amount == 255) self.amount else @intCast((@as(u32, amount) * self.amount + 127) / 255);
    }

    /// One row, `amount` of it, and of each pixel as much as `amounts` says.
    fn lay(self: *Brush, y: i32, from: i32, to: i32, amount: u8, amounts: ?[]const u8) void {
        const row = self.canvas.now.sheet.row(y, from, to);
        const much = self.muchOf(amount);
        const colors: pixels.Pixels = self.canvas.colors[0..row.len];
        const own: pixels.Read = switch (self.source) {
            .solid => |solid| {
                const color = if (much == 255) solid else solid.times(much);
                return if (amounts) |some| pixels.fillMasked(row, color, some) else pixels.fill(row, color);
            },
            .gradient => |*gradient| blk: {
                gradient.row(y, from, colors);
                break :blk colors;
            },
            .tiles => |tiles| tiles.row(y, from, colors),
            .instead => |tiles| return pixels.between(row, tiles.row(y, from, colors), amounts, much),
            .straight => |*straight| blk: {
                if (much == 255 and amounts == null and straight.source.is_opaque) {
                    _ = straight.row(y, from, row);
                    return;
                }
                break :blk straight.row(y, from, colors);
            },
            .aslant => |*aslant| blk: {
                aslant.row(y, from, colors);
                break :blk colors;
            },
        };
        pixels.put(row, own, amounts, @as(u16, much) * 257);
    }
};
