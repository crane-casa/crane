//! The images of a style, drawn (CSS Images 3 and 4): a picture behind an address, a gradient, one colour, and what chooses or mixes them.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const colors = @import("colors.zig");
const gradients = @import("gradients.zig");
const root = @import("root.zig");

const Asked = root.Asked;
const Error = root.Error;
const ResourceUrl = css.style_values.ResourceUrl;
const Value = css.style_values.Value;

/// A picture that is there.
pub const Picture = struct {
    /// How large it is by itself, in CSS px, and how wide for its height; null where it says nothing about it, as a drawing may (Images 3 4.1).
    width: ?f64 = null,
    height: ?f64 = null,
    ratio: ?f64 = null,
    what: union(enum) {
        /// One of the list's, so many of its own pixels wide and high.
        pixels: struct { image: u32, width: u32, height: u32 },
        /// Something that `Pictures.draw` draws.
        drawing: *const anyopaque,
    },
};

/// Who has the pictures of a page.
pub const Pictures = struct {
    context: ?*anyopaque = null,
    /// The picture behind an address, added to `to`; null: it is not there, or is none.
    find: *const fn (context: ?*anyopaque, url: *const ResourceUrl, to: *dl.Builder) Error!?Picture,
    /// Draws one that is a `drawing`, as large as `at` is and there.
    draw: *const fn (context: ?*anyopaque, drawing: *const anyopaque, to: *dl.Builder, at: dl.Rect) Error!void,
    /// Which one of an image-set() the page asked for: by the types that it knows, and by how dense its px are. Null: the nearest to 1x.
    choose: ?*const fn (context: ?*anyopaque, set: *const css.image_values.Set) ?*const css.image_values.Candidate = null,

    pub const none: Pictures = .{ .find = noPicture, .draw = noDrawing };

    fn noPicture(_: ?*anyopaque, _: *const ResourceUrl, _: *dl.Builder) Error!?Picture {
        return null;
    }
    fn noDrawing(_: ?*anyopaque, _: *const anyopaque, _: *dl.Builder, _: dl.Rect) Error!void {}
};

pub const Image = union(enum) {
    color: dl.Color,
    gradient: *const css.gradient_values.Gradient,
    picture: Picture,

    /// What `value` shows; null where that is nothing.
    pub fn of(asked: *const Asked, value: Value) Error!?Image {
        const seen = css.image_values.view(value) orelse return null;
        switch (seen) {
            .none, .other => return null,
            .gradient => |gradient| return .{ .gradient = gradient },
            .solid_color => |color| return .{ .color = try colors.within(asked.scratch, asked.style, color) },
            .url => |url| return .{ .picture = try asked.pictures.find(asked.pictures.context, &url, asked.to) orelse return null },
            .light_dark => |pair| return of(asked, pair[if (asked.style.flags.used_color_scheme == .dark) 1 else 0]),
            .image_set => |set| {
                const candidate = if (asked.pictures.choose) |choose|
                    choose(asked.pictures.context, &set) orelse return null
                else
                    &set.candidates[css.image_values.select(set.candidates, 1, .{ .context = &.{}, .supports = anyType }) orelse return null];
                var image = try of(asked, candidate.image) orelse return null;
                // 2.4: "the image's natural resolution is that one": a picture at 2x is half as large.
                if (image == .picture and candidate.resolution_explicit) if (candidate.resolutionDppx()) |scale| if (scale > 0) {
                    if (image.picture.width) |*width| width.* /= scale;
                    if (image.picture.height) |*height| height.* /= scale;
                };
                return image;
            },
            // (Mixed pictures are to come: what most of the mix is.)
            .cross_fade => |cross| return of(asked, cross.inputs[if ((cross.normalizedWeight() orelse 0) > 0.5) 1 else 0]),
            .standard_cross_fade => |cross| {
                var most: ?usize = null;
                for (0..cross.items.len) |i| if (most == null or (cross.effectivePercentage(i) orelse 0) > (cross.effectivePercentage(most.?) orelse 0)) {
                    most = i;
                };
                return of(asked, cross.items[most orelse return null].image);
            },
        }
    }

    fn anyType(_: *const anyopaque, _: []const u8) bool {
        return true;
    }

    pub const Natural = struct { width: ?f64 = null, height: ?f64 = null, ratio: ?f64 = null };

    pub fn natural(self: *const Image) Natural {
        return switch (self.*) {
            .picture => |*picture| .{ .width = picture.width, .height = picture.height, .ratio = picture.ratio },
            else => .{},
        };
    }

    /// Draws it, as large as `at` is and there.
    pub fn draw(self: *const Image, asked: *const Asked, at: dl.Rect) Error!void {
        if (at.width <= 0 or at.height <= 0) return;
        switch (self.*) {
            .color, .gradient => if (try self.paint(asked, at)) |paint_| try asked.to.add(.fill_rect, .{ .rect = at, .paint = paint_ }),
            .picture => |*picture| switch (picture.what) {
                .pixels => |own| try asked.to.add(.image, .{
                    .image = own.image,
                    .source = .of(0, 0, @floatFromInt(own.width), @floatFromInt(own.height)),
                    .target = at,
                    .sampling = samplingOf(asked.style),
                }),
                .drawing => |drawing| try asked.pictures.draw(asked.pictures.context, drawing, asked.to, at),
            },
        }
    }

    /// The paint that shows it where `at` is, for one that has no pixels.
    pub fn paint(self: *const Image, asked: *const Asked, at: dl.Rect) Error!?dl.Paint {
        return switch (self.*) {
            .color => |color| .of(color),
            .gradient => |gradient| try gradients.paint(asked, gradient, at),
            .picture => null,
        };
    }
};

/// `image-rendering` (Images 3 5.2).
pub fn samplingOf(style: *const css.computed_style.ComputedStyle) dl.Sampling {
    return switch (style.keyword(.image_rendering)) {
        .pixelated, .crisp_edges => .nearest,
        else => .smooth,
    };
}

/// How large an object is that says `natural` of itself and is asked for `width` and `height`, in a box of `area` (Images 3 4.3.1, "the default sizing algorithm").
pub fn sizeOf(natural: Image.Natural, width: ?f64, height: ?f64, area: [2]f64) [2]f64 {
    const ratio = ratioOf(natural);
    if (width) |w| {
        if (height) |h| return .{ w, h };
        return .{ w, if (ratio) |r| w / r else natural.height orelse area[1] };
    }
    if (height) |h| return .{ if (ratio) |r| h * r else natural.width orelse area[0], h };
    if (natural.width) |w| {
        return .{ w, natural.height orelse if (ratio) |r| w / r else area[1] };
    }
    if (natural.height) |h| return .{ if (ratio) |r| h * r else area[0], h };
    // "If it has only a natural aspect ratio but no dimensions, it must be sized as if ... contain".
    return if (ratio) |r| fitted(r, area, .contain) else area;
}

pub fn ratioOf(natural: Image.Natural) ?f64 {
    if (natural.ratio) |r| return if (r > 0 and std.math.isFinite(r)) r else null;
    const w = natural.width orelse return null;
    const h = natural.height orelse return null;
    return if (w > 0 and h > 0) w / h else null;
}

/// The largest of its ratio that is in `area`, or the smallest that covers it.
pub fn fitted(ratio: f64, area: [2]f64, how: enum { contain, cover }) [2]f64 {
    const by_width = [2]f64{ area[0], area[0] / ratio };
    const by_height = [2]f64{ area[1] * ratio, area[1] };
    const is_wide = by_width[1] <= area[1];
    return if (is_wide == (how == .contain)) by_width else by_height;
}
