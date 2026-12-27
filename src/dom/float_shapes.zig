//! What the lines beside a float go around (CSS Shapes 1; protocol 6.9 LayoutSource.floatShape): how far its `shape-outside` reaches in each row of a pixel, with its
//! `shape-margin`, inside of its margin box.
//!
//! A line of text asks for all the rows that it is as high as, so nothing is lost by counting in rows: Blink has them for a picture (RasterShape), and a list of points for each of the
//! others, with a rule for each to find a line's room among them. Here there is one way for a circle, a polygon and a picture. (Read for the design; no code taken.)

const std = @import("std");
const box_picture = @import("box_picture");
const css = @import("css");
const platform = @import("platform");
const raster = @import("raster");
const runtime = @import("runtime");
const box_paint = @import("box_paint.zig");
const canvas_path = @import("canvas_path.zig");
const clip_shapes = @import("clip_shapes.zig");
const layout_source = @import("layout_source.zig");
const svg_geometry = @import("svg_geometry.zig");

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Rect = platform.Rect;
const Row = platform.ShapeRow;

/// The number of `style`'s shape for the layout (LayoutStyle.float_shape), of what it says; 0 for one that lines go around as they do around any box.
pub fn numberOf(allocator: Allocator, style: *const ComputedStyle) Allocator.Error!u32 {
    const value = style.get(.shape_outside);
    if (value != .shape and !isImage(value)) return 0;
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(allocator);
    try css.properties.serializeValue(.shape_outside, value, &said, allocator);
    try said.append(allocator, ' ');
    try css.properties.serializeValue(.shape_margin, style.get(.shape_margin), &said, allocator);
    if (value != .shape) try css.properties.serializeValue(.shape_image_threshold, style.get(.shape_image_threshold), &said, allocator);
    return @truncate(std.hash.Wyhash.hash(0, said.items) | 1);
}

fn isImage(value: css.style_values.Value) bool {
    return switch (css.image_values.view(value) orelse return false) {
        .none, .other => false,
        else => true,
    };
}

/// The address of the picture that `style` has as a shape; null for one that is none, or a gradient.
pub fn pictureOf(style: *const ComputedStyle) ?css.style_values.ResourceUrl {
    return switch (css.image_values.view(style.get(.shape_outside)) orelse return null) {
        .url => |url| url,
        else => null,
    };
}

/// Whose shape it is.
pub const Of = struct { source: *layout_source.Source, node: *runtime.Instance, pseudo: ?[]const u8 };

/// The rows of `style`'s shape into `out`, from the top of the margin box down: how many. Null: it has none.
pub fn rowsOf(of: *const Of, allocator: Allocator, style: *const ComputedStyle, boxes: *const platform.ClipBoxes, width: f64, out: []Row) Allocator.Error!?usize {
    const value = style.get(.shape_outside);
    const is_image = value != .shape;
    if (is_image and !isImage(value)) return null;
    const count = @min(out.len, @as(usize, @intFromFloat(@ceil(@max(0, boxes.margin.height)))));
    const rows = out[0..count];
    @memset(rows, nothing);
    if (is_image) {
        try markImage(of, allocator, style, boxes, rows);
        try bound(allocator, style, boxes, width, rows);
        return count;
    }
    const shape = value.shape;
    // "margin-box: the default for <basic-shape>" (5.1), which a CSS box alone has.
    const reference: Rect = switch (shape.box orelse .margin_box) {
        .margin_box => boxes.margin,
        .border_box, .stroke_box, .view_box => .{ .width = boxes.width, .height = boxes.height },
        .padding_box => boxes.padding,
        .content_box, .fill_box => boxes.content,
    };
    // From the corner of the margin box.
    const at: clip_shapes.Box = .{ .x = reference.x - boxes.margin.x, .y = reference.y - boxes.margin.y, .width = @max(0, reference.width), .height = @max(0, reference.height) };
    var path: canvas_path.Path = .{};
    defer path.deinit(allocator);
    if (shape.data == .box) {
        const build: canvas_path.Builder = .{ .allocator = allocator, .path = &path, .transform = canvas_path.Transform.identity.translate(at.x, at.y) };
        const radii = try radiiOf(allocator, style, boxes, shape.box orelse .margin_box);
        try build.roundRect(0, 0, at.width, at.height, &radii);
    } else _ = try clip_shapes.outline(allocator, shape, at, &path);
    mark(path.commands.items, rows);
    try bound(allocator, style, boxes, width, rows);
    return count;
}

/// The rows with `shape-margin`, inside of the margin box.
fn bound(allocator: Allocator, style: *const ComputedStyle, boxes: *const platform.ClipBoxes, width: f64, rows: []Row) Allocator.Error!void {
    const margin = switch (style.get(.shape_margin)) {
        .length => |length| if (length.unit == .percent) length.value / 100 * width else length.value,
        else => |given| layout_source.usedLength(allocator, given, width),
    };
    if (margin > 0) try grow(allocator, rows, margin);
    // "The shape is clipped to the float's margin box."
    const right: f32 = @floatCast(boxes.margin.width);
    for (rows) |*row| if (row.right > row.left) {
        row.* = .{ .left = std.math.clamp(row.left, 0, right), .right = std.math.clamp(row.right, 0, right) };
    };
}

/// No picture as a shape is larger: beyond that a float is as wide as its box.
const most_pixels = 1 << 24;

/// 4.2: "the path or paths that enclose the area(s) where the opacity of the specified image is greater than the shape-image-threshold value", of an image that is "sized and positioned as if
/// it were a replaced element whose specified width and height are the same as the element's used content box size".
fn markImage(of: *const Of, allocator: Allocator, style: *const ComputedStyle, boxes: *const platform.ClipBoxes, rows: []Row) Allocator.Error!void {
    const content = boxes.content;
    if (!(content.width > 0 and content.height > 0 and content.width * content.height < most_pixels)) return;
    var keep: std.heap.ArenaAllocator = .init(allocator);
    defer keep.deinit();
    const nobody: svg_geometry.Host = .{ .measureText = noText };
    var picturing: box_paint.Picturing = .{ .keep = keep.allocator(), .drawing_host = &nobody, .documentIn = noDocument };
    defer picturing.deinit();
    var to: platform.display_list.Builder = .init(allocator);
    defer to.deinit();
    const box: Rect = .{ .width = content.width, .height = content.height };
    const what: platform.BoxToPaint = .{ .part = .contents, .box = box, .whole = box, .viewport = box };
    box_paint.shapeImage(&.{ .source = of.source, .picturing = &picturing, .node = of.node, .pseudo = of.pseudo, .what = &what, .to = &to, .scratch = keep.allocator() }, style) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory;
    var list = to.finish(.{ .x = @floatCast(box.width), .y = @floatCast(box.height) }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory;
    defer list.deinit();
    const wide: u32 = @intFromFloat(@ceil(box.width));
    const high: u32 = @intFromFloat(@ceil(box.height));
    const pixels = try raster.draw(allocator, &list.list, .{ .width = wide, .height = high, .background = null });
    defer allocator.free(pixels);
    const threshold = style.get(.shape_image_threshold);
    const least = std.math.clamp(if (threshold == .number) threshold.number else 0, 0, 1) * 255;
    const at_x = content.x - boxes.margin.x;
    const at_y = content.y - boxes.margin.y;
    for (0..high) |y| {
        const own = pixels[y * wide * 4 ..][0 .. wide * 4];
        var first: usize = 0;
        while (first < wide and @as(f64, @floatFromInt(own[first * 4 + 3])) <= least) first += 1;
        if (first == wide) continue;
        var end: usize = wide;
        while (@as(f64, @floatFromInt(own[(end - 1) * 4 + 3])) <= least) end -= 1;
        const from = at_y + @as(f64, @floatFromInt(y));
        if (from <= -1) continue;
        const left: f32 = @floatCast(at_x + @as(f64, @floatFromInt(first)));
        const right: f32 = @floatCast(at_x + @min(box.width, @as(f64, @floatFromInt(end))));
        var row: usize = @intFromFloat(@max(0, @floor(from + 1.0 / 64.0)));
        while (row < rows.len and @as(f64, @floatFromInt(row)) < from + 1 - 1.0 / 64.0) : (row += 1) {
            rows[row].left = @min(rows[row].left, left);
            rows[row].right = @max(rows[row].right, right);
        }
    }
}

fn noText(_: *runtime.Instance, _: *const platform.LayoutStyle, _: []const u8, _: []f64) ?platform.TextMeasure {
    return null;
}

fn noDocument(_: *runtime.Instance) ?*runtime.Instance {
    return null;
}

const nothing: Row = .{ .left = std.math.inf(f32), .right = -std.math.inf(f32) };

/// 5.1: the corners of each box: of the margin box "the corner radius (...) of the border box, plus the margin" where that is at least as large as the margin, and less of it for a small one.
fn radiiOf(allocator: Allocator, style: *const ComputedStyle, boxes: *const platform.ClipBoxes, box: anytype) Allocator.Error![4]canvas_path.Point {
    const used = try css.used_corners.of(allocator, style, boxes.width, boxes.height) orelse return @splat(.{ .x = 0, .y = 0 });
    const inner: Rect = switch (box) {
        .margin_box => boxes.margin,
        .border_box, .stroke_box, .view_box => .{ .width = boxes.width, .height = boxes.height },
        .padding_box => boxes.padding,
        .content_box, .fill_box => boxes.content,
    };
    // How far each side is inside of the border box: top, right, bottom, left.
    const by = [4]f64{ inner.y, boxes.width - inner.x - inner.width, boxes.height - inner.y - inner.height, inner.x };
    var out: [4]canvas_path.Point = undefined;
    // From the top left round.
    for (&out, used.radii, [4][2]usize{ .{ 3, 0 }, .{ 1, 0 }, .{ 1, 2 }, .{ 3, 2 } }) |*to, own, sides| to.* = .{ .x = moved(own[0], by[sides[0]]), .y = moved(own[1], by[sides[1]]) };
    return out;
}

fn moved(radius: f64, by: f64) f64 {
    if (by >= 0) return @max(0, radius - by);
    const margin = -by;
    if (radius <= 0) return 0;
    // "If the ratio is less than one, then the margin is multiplied by the sum of 1 + (r-1)^3".
    const ratio = radius / margin;
    return radius + (if (ratio < 1) margin * (1 + std.math.pow(f64, ratio - 1, 3)) else margin);
}

/// How far the outline `commands` reaches in each row.
fn mark(commands: []const canvas_path.Command, rows: []Row) void {
    var here: canvas_path.Point = .{ .x = 0, .y = 0 };
    var began = here;
    for (commands) |command| switch (command) {
        .move => |p| {
            line(here, began, rows);
            here = p;
            began = p;
        },
        .line => |p| {
            line(here, p, rows);
            here = p;
        },
        .quad => |q| {
            for (1..65) |i| {
                const t = @as(f64, @floatFromInt(i)) / 64;
                const u = 1 - t;
                const before = 1 - (t - 1.0 / 64.0);
                const s = 1 - before;
                line(between(before * before, here, 2 * before * s, q[0], s * s, q[1]), between(u * u, here, 2 * u * t, q[0], t * t, q[1]), rows);
            }
            here = q[1];
        },
        .cubic => |c| {
            var last = here;
            for (1..65) |i| {
                const t = @as(f64, @floatFromInt(i)) / 64;
                const u = 1 - t;
                const p: canvas_path.Point = .{
                    .x = u * u * u * here.x + 3 * u * u * t * c[0].x + 3 * u * t * t * c[1].x + t * t * t * c[2].x,
                    .y = u * u * u * here.y + 3 * u * u * t * c[0].y + 3 * u * t * t * c[1].y + t * t * t * c[2].y,
                };
                line(last, p, rows);
                last = p;
            }
            here = c[2];
        },
        .arc => |arc| {
            const from = arc.startPoint();
            line(here, from, rows);
            var last = from;
            for (1..257) |i| {
                const p = arc.pointAt(arc.start + arc.sweep * @as(f64, @floatFromInt(i)) / 256);
                line(last, p, rows);
                last = p;
            }
            here = last;
        },
        .close => {
            line(here, began, rows);
            here = began;
        },
    };
    line(here, began, rows);
}

fn between(a: f64, p: canvas_path.Point, b: f64, q: canvas_path.Point, c: f64, r: canvas_path.Point) canvas_path.Point {
    return .{ .x = a * p.x + b * q.x + c * r.x, .y = a * p.y + b * q.y + c * r.y };
}

fn line(a: canvas_path.Point, b: canvas_path.Point, rows: []Row) void {
    const low = if (a.y <= b.y) a else b;
    const high = if (a.y <= b.y) b else a;
    if (!(high.y > low.y) or high.y <= 0 or low.y >= @as(f64, @floatFromInt(rows.len))) return;
    const slope = (high.x - low.x) / (high.y - low.y);
    const first: usize = @intFromFloat(@max(0, @floor(low.y)));
    const end = @min(rows.len, @as(usize, @intFromFloat(@min(@ceil(high.y), 1 << 20))));
    for (first..end) |i| {
        const y: f64 = @floatFromInt(i);
        for ([2]f64{ @max(y, low.y), @min(y + 1, high.y) }) |at| {
            const x: f32 = @floatCast(low.x + (at - low.y) * slope);
            rows[i].left = @min(rows[i].left, x);
            rows[i].right = @max(rows[i].right, x);
        }
    }
}

/// All that is no farther than `margin` from what is in the rows (6.1).
fn grow(allocator: Allocator, rows: []Row, margin: f64) Allocator.Error!void {
    const own = try allocator.dupe(Row, rows);
    defer allocator.free(own);
    const reach: usize = @intFromFloat(@min(@ceil(margin), 1 << 16));
    for (rows, 0..) |*row, i| {
        for (own[i -| reach..@min(own.len, i + reach + 1)], i -| reach..) |other, j| {
            if (!(other.right > other.left)) continue;
            const far: f64 = @floatFromInt((@max(i, j) - @min(i, j)) -| 1);
            if (far >= margin) continue;
            const more: f32 = @floatCast(@sqrt(margin * margin - far * far));
            row.left = @min(row.left, other.left - more);
            row.right = @max(row.right, other.right + more);
        }
    }
}

test "a circle, its margin, and what is outside of the box" {
    var path: canvas_path.Path = .{};
    defer path.deinit(std.testing.allocator);
    const build: canvas_path.Builder = .{ .allocator = std.testing.allocator, .path = &path, .transform = .identity };
    try build.ellipse(50, 50, 50, 50, 0, 0, 2 * std.math.pi, false);
    var rows: [100]Row = @splat(nothing);
    mark(path.commands.items, &rows);
    try std.testing.expectApproxEqAbs(@as(f32, 100), rows[49].right, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0), rows[50].left, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 50 + @sqrt(50.0 * 50.0 - 40.0 * 40.0)), rows[9].right, 0.05);
    try grow(std.testing.allocator, &rows, 10);
    try std.testing.expectApproxEqAbs(@as(f32, 110), rows[49].right, 0.05);
}
