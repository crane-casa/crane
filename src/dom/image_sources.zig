//! HTML's image sources for 2D rendering contexts (4.12.5.1.9) and the 2D
//! context's output bitmap (4.12.5.1, 4.12.5.7): the pixels behind
//! drawImage, getImageData and putImageData, which have no IDL member.
//!
//! An img element's current image, a canvas element's bitmap and a context's
//! output bitmap each belong to their own type, and the CanvasDrawImage and
//! CanvasImageData mixins - implemented once, for every context that
//! includes them - read and write them through this module: each owner
//! installs its steps at process start, and the mixins never name an impl.
//!
//! It also reaches, for the same mixins, the two canvas objects with no IDL
//! member for what they hold: a Path2D's path (CanvasPath and CanvasDrawPath
//! build and read it) and whether a CanvasPattern is origin-clean (the
//! fillStyle and strokeStyle setters' step 2).
//!
//! lint-impls: hook for HTMLImageElement, HTMLVideoElement, SVGImageElement, HTMLCanvasElement, CanvasRenderingContext2D, ImageBitmap, OffscreenCanvas, OffscreenCanvasRenderingContext2D, Path2D, CanvasPattern

const std = @import("std");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const interfaces = @import("interfaces");
const Hook = @import("hook.zig").Hook;
const image_bitmaps = @import("image_bitmaps.zig");
const canvas_2d = @import("canvas_2d.zig");
const canvas_colors = @import("canvas_colors.zig");
const canvas_drawing = @import("canvas_drawing.zig");
const canvas_filters = @import("canvas_filters.zig");
const canvas_path = @import("canvas_path.zig");
const platform = @import("platform");
const KeptDrawing = @import("kept_drawing.zig").KeptDrawing;
const available_images = @import("style/available_images.zig");
const svg_resources = @import("style/svg_resources.zig");
pub const Encoded = available_images.Encoded;

/// Pixels a context can draw: `width` x `height`, RGBA8, rows top down.
/// BORROWED for the call that asked: the source's owner keeps them.
pub const ImageSource = struct {
    width: u32,
    height: u32,
    /// How large the picture is meant to be where its file says a resolution (platform.ImageMetadata.seen_width; HTML 4.8.4.3 "preferred
    /// density-corrected dimensions"): its rectangles are given in that. 0 by 0: as large as its pixels.
    seen: [2]u32 = .{ 0, 0 },
    /// `width * height * 4` bytes - or none, for a bitmap nothing stores (a
    /// canvas with no rendering context): transparent black.
    pixels: []const u8,
    /// A decoded image is straight alpha; a canvas bitmap is premultiplied
    /// (4.12.5.7).
    alpha: enum { straight, premultiplied },
    /// The colour space of the numbers.
    space: canvas_colors.Space = .srgb,
    /// The picture of an element that has none of its pixels here yet (`When.later`): `pixels` is empty.
    later: ?Later = null,
    /// 4.12.5.1.9 "an object image is not origin-clean if ...": false for an
    /// img whose image data is CORS-cross-origin, and for a canvas whose
    /// bitmap's origin-clean flag is false.
    origin_clean: bool,
    /// The file that a decoded image is of, where its numbers mean something else than
    /// sRGB there: they were made sRGB's, or `space` says what they are (GitHub #2011).
    file: ?*const available_images.Encoded = null,
    /// An SVG picture's own drawing, for who wants it in another size than `pixels` have it (GitHub #1798).
    drawing: ?*const KeptDrawing = null,
};

/// When somebody wants the pixels of a picture: a drawing that nobody looks at yet needs none of them.
pub const When = enum { now, later };

/// A picture to be decoded when it is painted.
pub const Later = struct {
    image: *available_images.Image,
    /// Its agent's, which counts what decoded pictures take.
    scope: *runtime.BrowserScope,
    steps: *const Steps,
    /// Of an SVG picture: whose the drawing is that is made when somebody asks for its pixels (`prepare`).
    owner: ?Owner = null,

    /// The document of the element that shows the picture. Not held: one that is gone reads no file any more, and the picture has the pixels of a decoder then.
    pub const Owner = struct {
        document: *runtime.Instance,
        generation: u64,

        fn now(self: Owner) ?*runtime.Instance {
            return if (runtime.SlabAllocator.generationOf(self.document) == self.generation) self.document else null;
        }
    };

    /// An image tells the engine what it keeps: whoever has none has no pictures of elements either, and a list of what was drawn names none of the engine's code.
    pub const Steps = struct {
        /// The picture, decoded where it is not; null where it cannot be.
        source: *const fn (self: Later) ?ImageSource,
        /// An SVG picture has its drawing from here on, if it can have one (`makeDrawing`).
        prepare: *const fn (self: Later) void,
        retain: *const fn (image: *available_images.Image) *available_images.Image,
        release: *const fn (image: *available_images.Image) void,
    };

    const own: Steps = .{ .source = sourceOf, .prepare = prepareOf, .retain = available_images.Image.retain, .release = available_images.Image.release };

    pub fn source(self: Later) ?ImageSource {
        return self.steps.source(self);
    }

    /// For who wants the drawing of an SVG picture: `image.drawing`, which is null of any other.
    pub fn prepare(self: *const Later) void {
        if (self.waits()) self.steps.prepare(self.*);
    }

    /// Whether `prepare` has something to do.
    pub fn waits(self: *const Later) bool {
        return self.image.vector and self.image.drawing == null and !self.image.is_undrawable and self.owner != null and self.owner.?.now() != null;
    }

    fn prepareOf(self: Later) void {
        makeDrawing(self.image, "", self.owner.?.document);
    }

    fn sourceOf(self: Later) ?ImageSource {
        const image = self.image;
        self.prepare();
        // (`empty`: its header is good, and nothing behind it was a pixel.)
        if (!image.decodeNow(self.scope) or image.pixels.len == 0 or image.empty) return null;
        return .{ .width = image.width, .height = image.height, .seen = image.seen, .pixels = image.pixels, .alpha = .straight, .space = if (image.space == .display_p3) .display_p3 else .srgb, .origin_clean = image.cors_same_origin, .drawing = image.drawing, .file = if (image.converted or image.space != .srgb) image.encoded else null };
    }
};

/// The usability of `own`, a picture that is there (4.12.5.1.9): of a browser's `scope`, for a canvas in `space`.
pub fn usabilityOf(own: *available_images.Image, scope: *runtime.BrowserScope, space: canvas_colors.Space, when: When) Usability {
    const image = own.forCanvas(space == .display_p3 or space == .display_p3_linear);
    const later: Later = .{ .image = image, .scope = scope, .steps = &Later.own };
    // A canvas draws the pixels now: decoded here when nothing has yet. A decode that failed outright draws nothing.
    if (when == .now) return if (later.source()) |source| .{ .good = source } else .bad;
    return .{ .good = .{ .width = image.width, .height = image.height, .seen = own.seen, .pixels = &.{}, .alpha = .straight, .origin_clean = image.cors_same_origin, .later = later } };
}

/// HTML "check the usability of the image argument" (4.12.5.1.9), with the
/// image a good one draws.
pub const Usability = union(enum) {
    good: ImageSource,
    /// Nothing is drawn: an img that is not fully decodable or has a zero
    /// natural size.
    bad,
    /// An "InvalidStateError" DOMException: a broken img, a canvas with a
    /// zero dimension.
    invalid_state,
};

/// A 2D context's output bitmap: premultiplied RGBA8 (4.12.5.7), rows top
/// down, with its origin-clean flag (4.12.5.1.2). The context's: the canvas
/// element shares it (the 2D context creation algorithm, step 4).
pub const OutputBitmap = struct {
    allocator: std.mem.Allocator,
    width: u32 = 0,
    height: u32 = 0,
    /// `width * height * 4` bytes, OWNED by `allocator`.
    /// None before somebody has asked for them, by `painted`, which everybody does who reads or writes any.
    pixels: []u8 = &.{},
    /// Whatever `pixels` has, every one is transparent black, or black where the bitmap `is_opaque`: under what `drawing` has.
    is_blank: bool = true,
    /// What was drawn since (canvas_drawing.zig), and the colour space of all of it.
    drawing: canvas_drawing.Drawing,
    /// `colorType` "float16". `pixels` has the nearest bytes then, which is what is drawn on, and `halves` the pixels themselves.
    is_precise: bool = false,
    halves: [][4]f16 = &.{},
    /// "The alpha component of every pixel in the bitmap must be fixed to 1.0" (4.12.5.1.2, `alpha` false).
    is_opaque: bool = false,
    /// Initially true; false once a source that is not origin-clean is drawn.
    /// Resizing does not reset it.
    origin_clean: bool = true,
    /// Of an OffscreenCanvas's that a canvas element shows (dom.canvas_frames).
    shown_by: ?Watcher = null,
    /// The context whose it is, which has the engine count it again where there are more pixels here, or fewer (`tell`). Null for one of no object.
    counted_by: ?Watcher = null,

    /// Who hears that something else is on the bitmap, or that there is more of it.
    pub const Watcher = struct { context: *anyopaque, changed: *const fn (context: *anyopaque) void };

    pub fn init(allocator: std.mem.Allocator) OutputBitmap {
        return .{ .allocator = allocator, .drawing = .{ .allocator = allocator } };
    }

    /// Resize to `width` x `height` of transparent black (the canvas's "set
    /// bitmap dimensions" step 2).
    pub fn resize(self: *OutputBitmap, width: u32, height: u32) void {
        const held = self.outsideBytes();
        defer self.tell(held);
        self.clear();
        if (width != self.width or height != self.height) self.freePixels();
        self.width = width;
        self.height = height;
    }

    /// Every pixel is as at the beginning, and nothing of what was drawn is ever painted.
    pub fn clear(self: *OutputBitmap) void {
        self.drawing.forget();
        self.is_blank = true;
        self.changed();
    }

    /// It is not what it was: who shows it hears of that.
    pub fn changed(self: *OutputBitmap) void {
        if (self.shown_by) |watcher| watcher.changed(watcher.context);
    }

    /// Whether nothing is on it: what is drawn of it then changes nothing.
    pub fn isTransparent(self: *const OutputBitmap) bool {
        return self.is_blank and self.drawing.isEmpty() and !self.is_opaque;
    }

    /// The pixels, `width * height * 4` bytes, as all that was drawn has made them; until something is drawn, for who reads them or writes some.
    pub fn painted(self: *OutputBitmap) error{OutOfMemory}![]u8 {
        const len = @as(usize, self.width) * self.height * 4;
        if (len == 0) return &.{};
        const held = self.outsideBytes();
        defer self.tell(held);
        if (self.pixels.len == 0) self.pixels = try platform.DecodedImage.allocPixels(self.allocator, len);
        if (self.is_precise and self.halves.len == 0) self.halves = try self.allocator.alloc([4]f16, len / 4);
        if (self.is_blank) {
            @memset(self.pixels, 0);
            if (self.is_opaque) self.close();
            @memset(self.halves, .{ 0, 0, 0, if (self.is_opaque) 1 else 0 });
            self.is_blank = false;
        }
        if (self.drawing.isEmpty()) return self.pixels;
        if (!self.is_precise) try self.drawing.paintOn(self) else {
            const before = try self.allocator.dupe(u8, self.pixels);
            defer self.allocator.free(before);
            const colors = try self.drawing.plainColors(self.allocator);
            defer self.allocator.free(colors);
            try self.drawing.paintOn(self);
            self.keepHalves(asPixels(before), colors);
        }
        return self.pixels;
    }

    /// Each pixel that is another one than `before` is what was drawn there. The drawing is made in bytes, so it has their precision; but where it left one of
    /// `colors` as it is, that is the pixel.
    fn keepHalves(self: *OutputBitmap, before: []const [4]u8, colors: []const [4]f32) void {
        for (self.halves, asPixels(self.pixels), before) |*half, now, was| {
            if (@as(u32, @bitCast(now)) == @as(u32, @bitCast(was))) continue;
            var channels: [4]f32 = undefined;
            for (&channels, now) |*channel, byte| channel.* = canvas_colors.numberOf(byte);
            for (colors) |color| {
                const bytes: [4]u8 = .{ canvas_colors.byteOf(color[0]), canvas_colors.byteOf(color[1]), canvas_colors.byteOf(color[2]), 255 };
                if (@as(u32, @bitCast(bytes)) == @as(u32, @bitCast(now))) channels = color;
            }
            for (half, channels) |*to, channel| to.* = @floatCast(channel);
        }
    }

    pub fn space(self: *const OutputBitmap) canvas_colors.Space {
        return self.drawing.space;
    }

    /// What somebody draws of it. (With no memory for the pixels it is as if nothing had been drawn.)
    pub fn source(self: *OutputBitmap) ImageSource {
        return .{
            .width = self.width,
            .height = self.height,
            .pixels = if (self.isTransparent()) &.{} else self.painted() catch &.{},
            .alpha = .premultiplied,
            .space = self.space(),
            .origin_clean = self.origin_clean,
        };
    }

    /// Something in the colours of `of` is painted on the pixels at once, by `paint`, not by the list: they are there, and are what it makes of them.
    pub fn paintNow(self: *OutputBitmap, of: canvas_colors.Space, context: anytype, comptime paint: fn (@TypeOf(context), *OutputBitmap) error{OutOfMemory}!void) error{OutOfMemory}!void {
        self.changed();
        if (!self.is_precise) return paint(context, self);
        const before = try self.allocator.dupe(u8, self.pixels);
        defer self.allocator.free(before);
        const own = self.space();
        if (of != .display_p3 or (own != .srgb and own != .srgb_linear)) {
            try paint(context, self);
            return self.keepHalves(asPixels(before), &.{});
        }
        // Its space has no bytes for some of these colours, but its halves are numbers that go beyond it: so it is painted in the other space.
        var there: canvas_colors.Exact = .{ .from = own, .to = of };
        for (asPixels(self.pixels), self.halves) |*pixel, half| pixel.* = nearest(&there, half);
        const as_it_was = try self.allocator.dupe(u8, self.pixels);
        defer self.allocator.free(as_it_was);
        self.drawing.space = of;
        defer self.drawing.space = own;
        errdefer @memcpy(self.pixels, before);
        try paint(context, self);
        var back: canvas_colors.Exact = .{ .from = of, .to = own };
        var same: canvas_colors.Exact = .{ .from = own, .to = own };
        for (asPixels(self.pixels), self.halves, asPixels(as_it_was), asPixels(before)) |*pixel, *half, was, first| {
            if (@as(u32, @bitCast(pixel.*)) == @as(u32, @bitCast(was))) {
                pixel.* = first;
                continue;
            }
            const straight = canvas_colors.divided(pixel.*);
            const alpha = canvas_colors.numberOf(straight[3]);
            const color = back.of(.{ canvas_colors.numberOf(straight[0]), canvas_colors.numberOf(straight[1]), canvas_colors.numberOf(straight[2]) });
            half.* = .{ @floatCast(color[0] * alpha), @floatCast(color[1] * alpha), @floatCast(color[2] * alpha), @floatCast(alpha) };
            pixel.* = nearest(&same, half.*);
        }
    }

    /// The bytes of a pixel, multiplied by its alpha as it is.
    fn nearest(to: *canvas_colors.Exact, half: [4]f16) [4]u8 {
        const alpha: f32 = half[3];
        if (!(alpha > 0)) return @splat(0);
        const color = to.of(.{ half[0] / alpha, half[1] / alpha, half[2] / alpha });
        return canvas_colors.multiplied(.{ canvas_colors.byteOf(color[0]), canvas_colors.byteOf(color[1]), canvas_colors.byteOf(color[2]), canvas_colors.byteOf(alpha) });
    }

    /// The pixels from `left`, `top` on, `width` in each row of `out`, whose rows are as many as it has room for: not multiplied by their alpha, in the space `to`, and
    /// transparent black where the bitmap has none (HTML 4.12.5.1.16, getImageData()).
    pub fn read(self: *OutputBitmap, left: i64, top: i64, width: usize, out: canvas_colors.Data, to: canvas_colors.Space) error{OutOfMemory}!void {
        switch (out) {
            inline else => |all| @memset(all, @splat(0)),
        }
        const pixels: []const [4]u8 = if (self.isTransparent()) &.{} else asPixels(try self.painted());
        if (pixels.len == 0) return;
        var converter = canvas_colors.Converter.init(self.space(), to);
        var exact: canvas_colors.Exact = .{ .from = self.space(), .to = to };
        // The columns that both have.
        const first: usize = @intCast(std.math.clamp(-left, 0, @as(i64, @intCast(width))));
        const end: usize = @intCast(std.math.clamp(self.width - left, 0, @as(i64, @intCast(width))));
        if (first >= end) return;
        for (0..out.len() / width) |row| {
            const y = top + @as(i64, @intCast(row));
            if (y < 0 or y >= self.height) continue;
            const from = @as(usize, @intCast(y)) * self.width + @as(usize, @intCast(left + @as(i64, @intCast(first))));
            const at = row * width + first;
            const count = end - first;
            if (self.is_precise) {
                for (self.halves[from..][0..count], at..) |half, i| {
                    const alpha: f32 = half[3];
                    const color = if (alpha == 0) @as([3]f32, @splat(0)) else exact.of(.{ half[0] / alpha, half[1] / alpha, half[2] / alpha });
                    switch (out) {
                        .bytes => |bytes| bytes[i] = .{ canvas_colors.byteOf(color[0]), canvas_colors.byteOf(color[1]), canvas_colors.byteOf(color[2]), canvas_colors.byteOf(alpha) },
                        .halves => |halves| halves[i] = .{ @floatCast(color[0]), @floatCast(color[1]), @floatCast(color[2]), half[3] },
                    }
                }
                continue;
            }
            switch (out) {
                .bytes => |bytes| for (bytes[at..][0..count], pixels[from..][0..count]) |*to_, pixel| {
                    const own = canvas_colors.divided(pixel);
                    to_.* = if (converter) |*its| its.straight(own) else own;
                },
                .halves => |halves| for (halves[at..][0..count], pixels[from..][0..count]) |*to_, pixel| {
                    const own = canvas_colors.divided(pixel);
                    const color = exact.of(.{ canvas_colors.numberOf(own[0]), canvas_colors.numberOf(own[1]), canvas_colors.numberOf(own[2]) });
                    to_.* = .{ @floatCast(color[0]), @floatCast(color[1]), @floatCast(color[2]), @floatCast(canvas_colors.numberOf(own[3])) };
                },
            }
        }
    }

    /// The part of `data` that begins at `from` in it, each row `stride` behind the one before, onto the bitmap at `x`, `y`: `width` by `height`, all of it on the bitmap
    /// (HTML "put pixels from an ImageData onto a bitmap").
    pub fn write(self: *OutputBitmap, data: canvas_colors.Data, of: canvas_colors.Space, from: usize, stride: usize, x: usize, y: usize, width: usize, height: usize) error{OutOfMemory}!void {
        const pixels = asPixels(try self.painted());
        self.changed();
        var converter = canvas_colors.Converter.init(of, self.space());
        var exact: canvas_colors.Exact = .{ .from = of, .to = self.space() };
        for (0..height) |row| {
            const at = (y + row) * self.width + x;
            const start = from + row * stride;
            for (pixels[at..][0..width], start.., at..) |*pixel, i, place| {
                var color: [4]f32 = undefined;
                switch (data) {
                    .bytes => |bytes| {
                        var own = if (converter) |*its| its.straight(bytes[i]) else bytes[i];
                        // "The putImageData() method effectively ignores every fourth byte in its input" where there is no alpha (4.12.5.1.2).
                        if (self.is_opaque) own[3] = 255;
                        pixel.* = canvas_colors.multiplied(own);
                        if (!self.is_precise) continue;
                        const channels = exact.of(.{ canvas_colors.numberOf(bytes[i][0]), canvas_colors.numberOf(bytes[i][1]), canvas_colors.numberOf(bytes[i][2]) });
                        color = channels ++ .{canvas_colors.numberOf(own[3])};
                    },
                    .halves => |halves| {
                        const half = halves[i];
                        color = exact.of(.{ finite(half[0]), finite(half[1]), finite(half[2]) }) ++ .{if (self.is_opaque) 1 else std.math.clamp(finite(half[3]), 0, 1)};
                        pixel.* = canvas_colors.multiplied(.{ canvas_colors.byteOf(color[0]), canvas_colors.byteOf(color[1]), canvas_colors.byteOf(color[2]), canvas_colors.byteOf(color[3]) });
                    },
                }
                if (self.is_precise) self.halves[place] = .{ @floatCast(color[0] * color[3]), @floatCast(color[1] * color[3]), @floatCast(color[2] * color[3]), @floatCast(color[3]) };
            }
        }
    }

    fn finite(half: f16) f32 {
        return if (std.math.isFinite(half)) half else 0;
    }

    /// No pixel lets anything through.
    pub fn close(self: *OutputBitmap) void {
        var i: usize = 3;
        while (i < self.pixels.len) : (i += 4) self.pixels[i] = 255;
    }

    pub fn deinit(self: *OutputBitmap) void {
        self.drawing.deinit();
        self.freePixels();
        self.* = undefined;
    }

    /// Its pixels, which are as good as all that it has: what was drawn since is a list, and short.
    pub fn outsideBytes(self: *const OutputBitmap) usize {
        return self.pixels.len + std.mem.sliceAsBytes(self.halves).len;
    }

    /// It had `held` bytes of pixels: where that is not so any more, the engine counts its context again. Not in the context's own end, whose share the collector has
    /// taken out already.
    fn tell(self: *const OutputBitmap, held: usize) void {
        if (self.outsideBytes() == held) return;
        if (self.counted_by) |context| context.changed(context.context);
    }

    fn freePixels(self: *OutputBitmap) void {
        platform.DecodedImage.freePixels(self.allocator, self.pixels);
        self.pixels = &.{};
        self.allocator.free(self.halves);
        self.halves = &.{};
    }
};

/// RGBA bytes as pixels.
pub fn asPixels(bytes: []u8) [][4]u8 {
    return @as([*][4]u8, @ptrCast(bytes.ptr))[0..@divExact(bytes.len, 4)];
}

/// The natural size of a picture (HTML 4.8.4.3, "density-corrected"), and of one that has none its ratio (`platform.ImageMetadata.sizeless`).
pub const Picture = struct {
    width: f64,
    height: f64,
    sizeless: bool = false,
    ratio: f64 = 0,
    lacks: platform.ImageMetadata.Lacks = .nothing,
    is_sideways: bool = false,

    pub fn of(image: *const available_images.Image) Picture {
        return ofSize(&image.sizeOf());
    }

    pub fn ofSize(size: *const available_images.Size) Picture {
        const width, const height = size.seen();
        const its = &size.metadata;
        return .{ .width = width, .height = height, .sizeless = its.sizeless, .ratio = its.ratio, .lacks = its.lacks, .is_sideways = its.is_sideways };
    }

    /// ... as a layout asks for it: each of its width, its height and its ratio that it has of its own (CSS Images 3 5.1), and in the place of a size that it has not the default one.
    pub fn natural(self: Picture) platform.NaturalSize {
        const has_width = !self.sizeless and self.lacks != .width;
        const has_height = !self.sizeless and self.lacks != .height;
        const has_both = has_width and has_height and self.width > 0 and self.height > 0;
        return .{
            .has_width = has_width,
            .has_height = has_height,
            .width = if (has_width) self.width else 300,
            .height = if (has_height) self.height else 150,
            .ratio = if (has_both) 0 else self.ratio,
            .is_sideways = self.is_sideways,
        };
    }
};

/// What a layout has in the place of an element's picture (HTML 15.4.2 "Images"; GitHub #1505).
pub const Instead = enum {
    /// A box that has only what size it is given: the picture may still come, or nothing stands for it.
    nothing,
    /// The element's alternative text: there is no picture, and nothing says that one will come.
    text,
    /// The sign for a picture that is not there, and nothing else: its source gave none, and nobody said a text for it.
    sign,
};

/// The steps each owner installs.
pub const Implementation = struct {
    /// HTMLImageElement: its usability as an image source.
    image_usability: ?*const fn (image: *runtime.Instance, canvas_colors.Space, When) Usability = null,
    shown_image: ?*const fn (image: *runtime.Instance) Usability = null,
    /// HTMLImageElement: the natural size of its image, where there is one to show.
    image_file: ?*const fn (*runtime.Instance) ?File = null,
    image_size: ?*const fn (image: *runtime.Instance) ?Picture = null,
    /// HTMLImageElement: what stands there where there is none.
    image_instead: ?*const fn (image: *runtime.Instance) Instead = null,
    /// HTMLImageElement: run the image update for a relevant mutation.
    update_image_data: ?*const fn (image: *runtime.Instance) void = null,
    /// HTMLImageElement: its dimension attribute source, where that is not the element itself.
    dimension_source: ?*const fn (image: *runtime.Instance) ?*runtime.Instance = null,
    /// Makes the drawing that a canvas has of an SVG picture (html/image_drawings.zig): of `image`, whose URL is `url`, for `document`, an element of which shows it.
    image_drawing: ?*const fn (image: *available_images.Image, url: []const u8, document: *runtime.Instance) void = null,
    /// SVGImageElement: the width and the height of its picture, once that is there.
    svg_picture: ?*const fn (image: *runtime.Instance) ?*const available_images.Image = null,
    /// ... and its usability as an image source.
    svg_usability: ?*const fn (image: *runtime.Instance, canvas_colors.Space, When) Usability = null,
    /// HTMLInputElement: the same of an image button (HTML 4.10.5.1.19).
    button_picture: ?*const fn (input: *runtime.Instance) ?*const available_images.Image = null,
    button_instead: ?*const fn (input: *runtime.Instance) Instead = null,
    /// HTMLObjectElement and HTMLEmbedElement: the image that one of them represents (HTML 4.8.6, 4.8.7).
    object_picture: ?*const fn (object: *runtime.Instance) ?*const available_images.Image = null,
    embed_picture: ?*const fn (embed: *runtime.Instance) ?*const available_images.Image = null,
    /// HTMLVideoElement: the same of a poster frame (HTML 4.8.8).
    poster: ?*const fn (video: *runtime.Instance) ?*const available_images.Image = null,
    /// HTMLCanvasElement: its usability as an image source - its bitmap.
    canvas_usability: ?*const fn (canvas: *runtime.Instance) Usability = null,
    canvas_bitmap: ?*const fn (canvas: *runtime.Instance) ?*OutputBitmap = null,
    /// ... the size of its bitmap where that is not what its attributes say: it shows an OffscreenCanvas's (dom.canvas_frames).
    canvas_shown_size: ?*const fn (canvas: *runtime.Instance) ?[2]u32 = null,
    /// ... and a new one, which it takes.
    show_frame: ?*const fn (canvas: *runtime.Instance, frame: *image_bitmaps.Bitmap) void = null,
    /// ImageBitmap: its usability as an image source - its bitmap data.
    image_bitmap_usability: ?*const fn (image_bitmap: *runtime.Instance) Usability = null,
    /// OffscreenCanvas: its usability as an image source - its bitmap.
    offscreen_canvas_usability: ?*const fn (canvas: *runtime.Instance) Usability = null,
    /// ... and that something else is on it, for a context whose bitmap is not an `OutputBitmap`.
    offscreen_canvas_changed: ?*const fn (canvas: *runtime.Instance) void = null,
    /// ImageBitmap: its transfer steps (dom.image_bitmaps).
    image_bitmap_transfer: ?image_bitmaps.ImageBitmapSteps = null,
    /// OffscreenCanvas: its transfer steps (dom.image_bitmaps).
    offscreen_canvas_transfer: ?image_bitmaps.OffscreenCanvasSteps = null,
    /// CanvasRenderingContext2D: its state (dom.canvas_2d).
    element_context_state: ?canvas_2d.StateOf = null,
    /// OffscreenCanvasRenderingContext2D: its state and resize (dom.canvas_2d).
    offscreen_context: ?canvas_2d.OffscreenSteps = null,
    /// CanvasRenderingContext2D (its output bitmap is its dom.canvas_2d
    /// state's): the 2D context creation algorithm's steps 3, 5 and 6 for a
    /// context just made for `canvas` - its canvas attribute, its bitmap
    /// dimensions, and its settings.
    attach_context: ?*const fn (context: *runtime.Instance, canvas: *runtime.Instance, width: u32, height: u32, settings: canvas_2d.Settings) anyerror!void = null,
    /// CanvasRenderingContext2D: "set bitmap dimensions" steps 1 and 2 -
    /// reset the context to its default state and resize its output bitmap.
    set_bitmap_dimensions: ?*const fn (context: *runtime.Instance, width: u32, height: u32) anyerror!void = null,
    /// ... and the `filter` elements that its `filter` names.
    canvas_filters: ?canvas_filters.Step = null,
    /// ImageBitmapRenderingContext: its output bitmap.
    bitmap_renderer: ?BitmapRendererSteps = null,
    /// Path2D: its path, or null for an object that is not a Path2D.
    path2d_path: ?*const fn (path: *runtime.Instance) ?*canvas_path.Owned = null,
    /// CanvasPattern: what it paints with; null for an object that is not a pattern.
    pattern: ?*const fn (pattern: *runtime.Instance) ?canvas_2d.Pattern = null,
    /// CanvasGradient: its geometry and its stops; null for an object that is not a gradient.
    gradient: ?*const fn (gradient: *runtime.Instance) ?canvas_2d.GradientStyle = null,
};

/// What an ImageBitmapRenderingContext's canvas asks of it (HTML 4.12.5.2).
pub const BitmapRendererSteps = struct {
    /// Its output bitmap.
    source: *const fn (context: *runtime.Instance) ImageSource,
    /// "If the context's bitmap mode is set to blank, run the steps to set an ImageBitmapRenderingContext's output bitmap": the canvas has another size.
    resized: *const fn (context: *runtime.Instance, width: u32, height: u32) error{OutOfMemory}!void,
    /// Its output bitmap, which has nothing on it from here on (transferToImageBitmap(), steps 3 and 4). OWNED by the caller.
    take: *const fn (context: *runtime.Instance) error{OutOfMemory}!*image_bitmaps.Bitmap,
};

// process-wide: hook table written only by its owners at process start (B0); immutable while Browsers run, comptime in B9
var implementation: Hook(Implementation) = .init(.{});

/// The installed steps, for dom.image_bitmaps and dom.canvas_2d, whose
/// owners install them into this one table.
pub fn installed() *const Implementation {
    return implementation.read();
}

/// dom.image_bitmaps.installImageBitmap's slot.
pub fn installImageBitmapTransfer(steps: image_bitmaps.ImageBitmapSteps) void {
    implementation.installField("image_bitmap_transfer", steps);
}

/// dom.image_bitmaps.installOffscreenCanvas's slot.
pub fn installOffscreenCanvasTransfer(steps: image_bitmaps.OffscreenCanvasSteps) void {
    implementation.installField("offscreen_canvas_transfer", steps);
}

/// dom.canvas_2d.installElementContext's slot.
pub fn installElementContextState(state_of: canvas_2d.StateOf) void {
    implementation.installField("element_context_state", state_of);
}

/// dom.canvas_2d.installOffscreenContext's slot.
pub fn installOffscreenContextSteps(steps: canvas_2d.OffscreenSteps) void {
    implementation.installField("offscreen_context", steps);
}

pub fn installImageElement(
    usability: *const fn (*runtime.Instance, canvas_colors.Space, When) Usability,
    shown: *const fn (*runtime.Instance) Usability,
    size: *const fn (*runtime.Instance) ?Picture,
    instead: *const fn (*runtime.Instance) Instead,
    update_image_data: *const fn (*runtime.Instance) void,
    dimension_source: *const fn (*runtime.Instance) ?*runtime.Instance,
    file: *const fn (*runtime.Instance) ?File,
) void {
    implementation.installField("image_usability", usability);
    implementation.installField("shown_image", shown);
    implementation.installField("image_size", size);
    implementation.installField("image_instead", instead);
    implementation.installField("update_image_data", update_image_data);
    implementation.installField("dimension_source", dimension_source);
    implementation.installField("image_file", file);
}

/// A picture's file and its URL, whose fragment may say what of it is shown (svg_view.zig). BORROWED.
/// `request`: a number that the element's request for it has, and no other of the element's.
pub const File = struct { encoded: *available_images.Encoded, url: []const u8, is_drawing: bool, size: [2]u32, request: u64 };

/// The file of an img element's image; null for one that shows none, or that was made of pixels.
pub fn imageFile(image: *runtime.Instance) ?File {
    const step = implementation.read().image_file orelse return null;
    return step(image);
}

/// HTML relevant mutations: the source element notifies following img
/// siblings through the image owner's installed step.
pub fn updateImageData(image: *runtime.Instance) void {
    const steps = implementation.read().update_image_data orelse return;
    steps(image);
}

/// The source element that `image` has its width and height attributes from (HTML 4.8.4.3.9 "update the source set": the image's
/// *dimension attribute source*), or null where they are its own.
pub fn dimensionSource(image: *runtime.Instance) ?*runtime.Instance {
    const source_of = implementation.read().dimension_source orelse return null;
    return source_of(image);
}

/// SVGImageElement's installHooks.
pub fn installImageDrawings(make: *const fn (*available_images.Image, []const u8, *runtime.Instance) void) void {
    implementation.installField("image_drawing", make);
}

/// `usability`, of a picture that `element` shows, for a call of a page's script that draws it. An SVG picture has the drawing itself, when its pixels are asked for: here where that is now, or a fragment of
/// its URL says what of it is shown.
fn drawable(usability: Usability, element: *runtime.Instance, when: When) Usability {
    var own = usability;
    const later = if (own == .good) &(own.good.later orelse return usability) else return usability;
    if (later.image.vector) {
        const url = if (imageFile(element)) |file| file.url else svg_resources.href(element) orelse "";
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return usability;
        const has_fragment = std.mem.indexOfScalar(u8, url, '#') != null;
        if (when == .now or has_fragment or later.image.drawing != null) makeDrawing(later.image, url, document) else own.good.later.?.owner = .{ .document = document, .generation = runtime.SlabAllocator.generationOf(document) };
    }
    if (when == .later) return own;
    return if (later.source()) |source| .{ .good = source } else .bad;
}

noinline fn makeDrawing(image: *available_images.Image, url: []const u8, document: *runtime.Instance) void {
    if (implementation.read().image_drawing) |make| make(image, url, document);
}

/// The bitmap of a canvas element with a 2D context.
pub fn canvasBitmap(canvas: *runtime.Instance) ?*OutputBitmap {
    const bitmap = implementation.read().canvas_bitmap orelse return null;
    return bitmap(canvas);
}

pub fn installSvgImageElement(picture: *const fn (*runtime.Instance) ?*const available_images.Image, usability: *const fn (*runtime.Instance, canvas_colors.Space, When) Usability) void {
    implementation.installField("svg_picture", picture);
    implementation.installField("svg_usability", usability);
}

/// The picture of `image`, an SVG image element, BORROWED; null while it has none.
pub fn svgPicture(image: *runtime.Instance) ?*const available_images.Image {
    const step = implementation.read().svg_picture orelse return null;
    return step(image);
}

/// The size of that (dom.svg_geometry), from its header.
pub fn svgPictureSize(image: *runtime.Instance) ?PictureSize {
    return .of(svgPicture(image) orelse return null);
}

pub const PictureSize = struct {
    size: [2]u32,
    /// One side says how long the other is.
    has_ratio: bool,

    pub fn of(picture: *const available_images.Image) PictureSize {
        return .{ .size = .{ picture.width, picture.height }, .has_ratio = if (picture.sizeless or picture.lacks != .nothing) picture.ratio > 0 else true };
    }
};

/// HTMLInputElement's installHooks.
pub fn installImageButton(picture: *const fn (*runtime.Instance) ?*const available_images.Image, instead: *const fn (*runtime.Instance) Instead) void {
    implementation.installField("button_instead", instead);
    implementation.installField("button_picture", picture);
}

/// HTMLObjectElement's installHooks, and HTMLEmbedElement's.
pub fn installEmbedded(comptime which: enum { object_picture, embed_picture }, picture: *const fn (*runtime.Instance) ?*const available_images.Image) void {
    implementation.installField(@tagName(which), picture);
}

/// The image that `element`, an object or an embed element, represents, BORROWED; null for one that shows something else.
pub fn embeddedPicture(element: *runtime.Instance, comptime which: enum { object, embed }) ?*const available_images.Image {
    const step = (if (which == .object) implementation.read().object_picture else implementation.read().embed_picture) orelse return null;
    return step(element);
}

pub fn installVideoElement(poster: *const fn (video: *runtime.Instance) ?*const available_images.Image) void {
    implementation.installField("poster", poster);
}

/// The poster frame of `video`, BORROWED; null while it has none.
pub fn posterOf(video: *runtime.Instance) ?*const available_images.Image {
    const step = implementation.read().poster orelse return null;
    return step(video);
}

/// The size of that.
pub fn posterSize(video: *runtime.Instance) ?Picture {
    return .of(posterOf(video) orelse return null);
}

/// The picture of `input`, BORROWED; null while it has none, and for an input that is no image button.
pub fn buttonPicture(input: *runtime.Instance) ?*const available_images.Image {
    const step = implementation.read().button_picture orelse return null;
    return step(input);
}

/// The size of that.
pub fn buttonPictureSize(input: *runtime.Instance) ?Picture {
    return .of(buttonPicture(input) orelse return null);
}

/// What stands in the place of the picture of `input` where `buttonPictureSize` is null.
pub fn buttonInstead(input: *runtime.Instance) Instead {
    const step = implementation.read().button_instead orelse return .nothing;
    return step(input);
}

pub fn installCanvasElement(
    usability: *const fn (*runtime.Instance) Usability,
    bitmap: *const fn (*runtime.Instance) ?*OutputBitmap,
    shown_size: *const fn (*runtime.Instance) ?[2]u32,
    show_frame: *const fn (*runtime.Instance, *image_bitmaps.Bitmap) void,
) void {
    implementation.installField("canvas_usability", usability);
    implementation.installField("canvas_bitmap", bitmap);
    implementation.installField("canvas_shown_size", shown_size);
    implementation.installField("show_frame", show_frame);
}

/// The size of the bitmap of `canvas`, a canvas element, where it shows an OffscreenCanvas's: its attributes do not say it. Null for any other.
pub fn canvasShownSize(canvas: *runtime.Instance) ?[2]u32 {
    const step = implementation.read().canvas_shown_size orelse return null;
    return step(canvas);
}

pub fn installContext2D(
    attach_context: *const fn (*runtime.Instance, *runtime.Instance, u32, u32, canvas_2d.Settings) anyerror!void,
    set_bitmap_dimensions: *const fn (*runtime.Instance, u32, u32) anyerror!void,
    filters: canvas_filters.Step,
) void {
    implementation.installField("canvas_filters", filters);
    implementation.installField("attach_context", attach_context);
    implementation.installField("set_bitmap_dimensions", set_bitmap_dimensions);
}

/// ImageBitmapRenderingContext's installHooks.
pub fn installBitmapRenderer(steps: BitmapRendererSteps) void {
    implementation.installField("bitmap_renderer", steps);
}

/// The steps of the context of a canvas whose context mode is bitmaprenderer.
pub fn bitmapRenderer() BitmapRendererSteps {
    return implementation.read().bitmap_renderer.?;
}

/// Path2D's installHooks.
pub fn installPath2D(path_of: *const fn (*runtime.Instance) ?*canvas_path.Owned) void {
    implementation.installField("path2d_path", path_of);
}

/// CanvasPattern's installHooks.
pub fn installCanvasPattern(pattern: *const fn (*runtime.Instance) ?canvas_2d.Pattern) void {
    implementation.installField("pattern", pattern);
}

/// CanvasGradient's installHooks.
pub fn installCanvasGradient(gradient: *const fn (*runtime.Instance) ?canvas_2d.GradientStyle) void {
    implementation.installField("gradient", gradient);
}

/// `path`'s path when it is a Path2D; null for anything else (or when no
/// owner installed the step).
pub fn path2dPath(path: *runtime.Instance) ?*canvas_path.Owned {
    const step = implementation.read().path2d_path orelse return null;
    return step(path);
}

/// What `pattern`, a CanvasPattern, paints with; null for anything else.
pub fn patternOf(pattern: *runtime.Instance) ?canvas_2d.Pattern {
    const step = implementation.read().pattern orelse return null;
    return step(pattern);
}

/// The geometry and the stops of `gradient`, a CanvasGradient; null for anything else.
pub fn gradientOf(gradient: *runtime.Instance) ?canvas_2d.GradientStyle {
    const step = implementation.read().gradient orelse return null;
    return step(gradient);
}

pub fn installImageBitmap(usability: *const fn (*runtime.Instance) Usability) void {
    implementation.installField("image_bitmap_usability", usability);
}

pub fn installOffscreenCanvas(usability: *const fn (*runtime.Instance) Usability, changed: *const fn (*runtime.Instance) void) void {
    implementation.installField("offscreen_canvas_usability", usability);
    implementation.installField("offscreen_canvas_changed", changed);
}

/// `canvas`, an OffscreenCanvas, has something else on its bitmap.
pub fn offscreenCanvasChanged(canvas: *runtime.Instance) void {
    const step = implementation.read().offscreen_canvas_changed orelse return;
    step(canvas);
}

/// An ImageBitmap's usability; an InvalidStateError when no owner installed
/// one (no ImageBitmap has bitmap data then).
pub fn imageBitmapUsability(image_bitmap: *runtime.Instance) Usability {
    const steps = implementation.read().image_bitmap_usability orelse return .invalid_state;
    return steps(image_bitmap);
}

/// An OffscreenCanvas's usability; `bad` when no owner installed one.
pub fn offscreenCanvasUsability(canvas: *runtime.Instance) Usability {
    const steps = implementation.read().offscreen_canvas_usability orelse return .bad;
    return steps(canvas);
}

/// The natural size of the image that an img element shows, null where it has
/// none. It decodes nothing: the size is in its header.
pub fn imageSize(image: *runtime.Instance) ?Picture {
    const step = implementation.read().image_size orelse return null;
    return step(image);
}

/// What stands in the place of an img element's image where `imageSize` is null.
pub fn imageInstead(image: *runtime.Instance) Instead {
    const step = implementation.read().image_instead orelse return .nothing;
    return step(image);
}

/// An img element's usability; `bad` when no owner installed one. A good one
/// has its pixels, decoded here where nothing has yet: in sRGB, or with all the
/// colours that its file has, where `space`, which it is drawn in, has more.
pub fn imageUsability(image: *runtime.Instance, space: canvas_colors.Space, when: When) Usability {
    const steps = implementation.read().image_usability orelse return .bad;
    return steps(image, space, when);
}

/// The image that an img element shows, with its pixels in sRGB; `bad` where it shows none. It is the one that it had until the one that its source names now is there (HTML 4.8.4.3.5), which a canvas draws
/// nothing of (`imageUsability`).
pub fn shownImage(image: *runtime.Instance) Usability {
    const step = implementation.read().shown_image orelse return .bad;
    return step(image);
}

/// A canvas element's usability; `bad` when no owner installed one.
pub fn canvasUsability(canvas: *runtime.Instance) Usability {
    const steps = implementation.read().canvas_usability orelse return .bad;
    return steps(canvas);
}

/// "Check the usability of the image argument" (4.12.5.1.9) for a
/// CanvasImageSource, switching on its type; null for a VideoFrame, which no
/// owner answers yet (TODO: its display size and [[Detached]]). A video's
/// readyState is not modelled past HAVE_NOTHING: bad. `space` and `when`: of an element's
/// picture (`imageUsability`).
pub fn canvasImageUsability(image: typedefs.CanvasImageSource, space: canvas_colors.Space, when: When) ?Usability {
    return switch (image) {
        .htmlor_svgimage_element => |element| switch (element) {
            .htmlimage_element => |img| drawable(imageUsability(img, space, .later), img, when),
            .svgimage_element => |svg| if (implementation.read().svg_usability) |usability| drawable(usability(svg, space, .later), svg, when) else .bad,
        },
        .htmlcanvas_element => |canvas| canvasUsability(canvas),
        .image_bitmap => |image_bitmap| imageBitmapUsability(image_bitmap),
        .offscreen_canvas => |canvas| offscreenCanvasUsability(canvas),
        .htmlvideo_element => .bad,
        .video_frame => null,
    };
}

/// `context`'s output bitmap, if it has one: a CanvasRenderingContext2D's
/// or an OffscreenCanvasRenderingContext2D's (dom.canvas_2d).
pub fn outputBitmap(context: *runtime.Instance) ?*OutputBitmap {
    const state = canvas_2d.stateOf(context) orelse return null;
    return &state.bitmap;
}

pub fn attachContext(context: *runtime.Instance, canvas: *runtime.Instance, width: u32, height: u32, settings: canvas_2d.Settings) !void {
    const steps = implementation.read().attach_context orelse return error.NotSupported;
    return steps(context, canvas, width, height, settings);
}

pub fn setBitmapDimensions(context: *runtime.Instance, width: u32, height: u32) !void {
    const steps = implementation.read().set_bitmap_dimensions orelse return error.NotSupported;
    return steps(context, width, height);
}

// ---------------------------------------------------------------------------
// Pixel arithmetic shared by the context's operations
// ---------------------------------------------------------------------------

/// `component` * `alpha` / 255, rounded: straight to premultiplied.
pub fn premultiply(component: u8, alpha: u8) u8 {
    const product = @as(u32, component) * alpha + 128;
    return @intCast((product + (product >> 8)) >> 8);
}

/// `component` * 255 / `alpha`, rounded and clamped: premultiplied to
/// straight. Alpha 0 is transparent black.
pub fn unpremultiply(component: u8, alpha: u8) u8 {
    if (alpha == 0) return 0;
    if (alpha == 255) return component;
    const value = (@as(u32, component) * 255 + alpha / 2) / alpha;
    return @intCast(@min(value, 255));
}

/// Source-over (Compositing 9.1.4 with the default operator) of one
/// premultiplied pixel onto another: co = cs + cb x (1 - as).
pub fn sourceOver(destination: *[4]u8, source: [4]u8) void {
    const inverse = 255 - source[3];
    for (destination, source) |*d, s| {
        d.* = @intCast(@min(@as(u32, s) + premultiply(d.*, inverse), 255));
    }
}

test "premultiply and unpremultiply round opaque and transparent pixels exactly" {
    for (0..256) |c| {
        try std.testing.expectEqual(@as(u8, @intCast(c)), premultiply(@intCast(c), 255));
        try std.testing.expectEqual(@as(u8, 0), premultiply(@intCast(c), 0));
        try std.testing.expectEqual(@as(u8, @intCast(c)), unpremultiply(@intCast(c), 255));
    }
    try std.testing.expectEqual(@as(u8, 0), unpremultiply(200, 0));
    // round(224 * 41 / 255) = 36; back: round(36 * 255 / 41) = 224.
    try std.testing.expectEqual(@as(u8, 36), premultiply(224, 41));
    try std.testing.expectEqual(@as(u8, 224), unpremultiply(36, 41));
}

test "source-over: an opaque source replaces, a transparent one leaves the destination" {
    var d: [4]u8 = .{ 10, 20, 30, 255 };
    sourceOver(&d, .{ 1, 2, 3, 255 });
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255 }, &d);
    sourceOver(&d, .{ 0, 0, 0, 0 });
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255 }, &d);
    // Half-transparent red over opaque blue: (128, 0, 0, 128) + blue x 127/255.
    var blue: [4]u8 = .{ 0, 0, 255, 255 };
    sourceOver(&blue, .{ 128, 0, 0, 128 });
    try std.testing.expectEqualSlices(u8, &.{ 128, 0, 127, 255 }, &blue);
}
