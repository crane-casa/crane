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

/// How the lines beside a float whose margin box is so large lie on it.
pub const Lines = struct {
    turn: platform.ShapeLines = .{},
    width: f64,
    height: f64,

    /// How long the rows are, and how many there are.
    fn along(self: *const Lines) f64 {
        return if (self.turn.crosses) self.height else self.width;
    }

    fn down(self: *const Lines) f64 {
        return if (self.turn.crosses) self.width else self.height;
    }

    /// Where a point of the margin box is for them.
    fn point(self: *const Lines, at: canvas_path.Point) canvas_path.Point {
        const x = if (self.turn.from_right) self.width - at.x else at.x;
        const y = if (self.turn.from_below) self.height - at.y else at.y;
        return if (self.turn.crosses) .{ .x = y, .y = x } else .{ .x = x, .y = y };
    }
};

/// The rows of `style`'s shape into `out`, from the top of the margin box down, or as `turn` has them: how many. Null: it has none.
pub fn rowsOf(of: *const Of, allocator: Allocator, style: *const ComputedStyle, boxes: *const platform.ClipBoxes, width: f64, turn: platform.ShapeLines, out: []Row) Allocator.Error!?usize {
    const value = style.get(.shape_outside);
    const is_image = value != .shape;
    if (is_image and !isImage(value)) return null;
    const lines: Lines = .{ .turn = turn, .width = boxes.margin.width, .height = boxes.margin.height };
    const count = @min(out.len, @as(usize, @intFromFloat(@ceil(@max(0, lines.down())))));
    const rows = out[0..count];
    @memset(rows, nothing);
    if (is_image) {
        try markImage(of, allocator, style, boxes, &lines, rows);
        try cut(allocator, &lines, marginOf(allocator, style, width), rows);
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
    var margin = marginOf(allocator, style, width);
    // (With its margin a circle is a larger one.)
    if (margin > 0 and shape.data == .round and !shape.data.round.ellipse) for (path.commands.items) |*command| if (command.* == .arc and command.arc.transform.a > 0) {
        const own = &command.arc.transform;
        own.* = own.scale(1 + margin / own.a, 1 + margin / own.a);
        margin = 0;
    };
    mark(path.commands.items, &lines, rows);
    try cut(allocator, &lines, margin, rows);
    return count;
}

fn marginOf(allocator: Allocator, style: *const ComputedStyle, width: f64) f64 {
    return switch (style.get(.shape_margin)) {
        .length => |length| if (length.unit == .percent) length.value / 100 * width else length.value,
        else => |given| layout_source.usedLength(allocator, given, width),
    };
}

/// The rows with `margin` around them, inside of the margin box.
fn cut(allocator: Allocator, lines: *const Lines, margin: f64, rows: []Row) Allocator.Error!void {
    if (margin > 0) try grow(allocator, rows, margin);
    // "The shape is clipped to the float's margin box."
    const right: f32 = @floatCast(lines.along());
    for (rows) |*row| if (row.right > row.left) {
        row.* = .{ .left = std.math.clamp(row.left, 0, right), .right = std.math.clamp(row.right, 0, right) };
    };
}

/// No picture as a shape is larger: beyond that a float is as wide as its box.
const most_pixels = 1 << 24;

/// 4.2: "the path or paths that enclose the area(s) where the opacity of the specified image is greater than the shape-image-threshold value", of an image that is "sized and positioned as if
/// it were a replaced element whose specified width and height are the same as the element's used content box size".
fn markImage(of: *const Of, allocator: Allocator, style: *const ComputedStyle, boxes: *const platform.ClipBoxes, lines: *const Lines, rows: []Row) Allocator.Error!void {
    const content = boxes.content;
    if (!(content.width > 0 and content.height > 0 and content.width * content.height < most_pixels)) return;
    var keep: std.heap.ArenaAllocator = .init(allocator);
    defer keep.deinit();
    const nobody: svg_geometry.Host = .{ .measureText = noText };
    var picturing: box_paint.Picturing = .{ .keep = keep.allocator(), .drawing_host = &nobody, .documentIn = noDocument, .only_pixels = true };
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
    // A row of the lines is one of the picture's, or a column of it.
    const crosses = lines.turn.crosses;
    const long, const many = if (crosses) .{ high, wide } else .{ wide, high };
    const at: canvas_path.Point = .{ .x = content.x - boxes.margin.x, .y = content.y - boxes.margin.y };
    for (0..many) |i| {
        const first_byte, const step = if (crosses) .{ i * 4 + 3, wide * 4 } else .{ i * wide * 4 + 3, 4 };
        var first: usize = 0;
        while (first < long and @as(f64, @floatFromInt(pixels[first_byte + first * step])) <= least) first += 1;
        if (first == long) continue;
        var end: usize = long;
        while (@as(f64, @floatFromInt(pixels[first_byte + (end - 1) * step])) <= least) end -= 1;
        const n: f64 = @floatFromInt(i);
        const begins: f64 = @floatFromInt(first);
        const ends = @min(if (crosses) box.height else box.width, @as(f64, @floatFromInt(end)));
        const a = lines.point(if (crosses) .{ .x = at.x + n, .y = at.y + begins } else .{ .x = at.x + begins, .y = at.y + n });
        const b = lines.point(if (crosses) .{ .x = at.x + n + 1, .y = at.y + ends } else .{ .x = at.x + ends, .y = at.y + n + 1 });
        const from = @min(a.y, b.y);
        if (from <= -1) continue;
        var row: usize = @intFromFloat(@max(0, @floor(from + 1.0 / 64.0)));
        while (row < rows.len and @as(f64, @floatFromInt(row)) < from + 1 - 1.0 / 64.0) : (row += 1) {
            rows[row].left = @min(rows[row].left, @as(f32, @floatCast(@min(a.x, b.x))));
            rows[row].right = @max(rows[row].right, @as(f32, @floatCast(@max(a.x, b.x))));
        }
    }
}

fn noText(_: *runtime.Instance, _: *const platform.LayoutStyle, _: []const u8, _: []f64) ?platform.TextMeasure {
    return null;
}

fn noDocument(_: *runtime.Instance) ?*runtime.Instance {
    return null;
}

pub const nothing: Row = .{ .left = std.math.inf(f32), .right = -std.math.inf(f32) };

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
pub fn mark(commands: []const canvas_path.Command, lines: *const Lines, rows: []Row) void {
    var here: canvas_path.Point = .{ .x = 0, .y = 0 };
    var began = here;
    for (commands) |command| switch (command) {
        .move => |p| {
            line(here, began, lines, rows);
            here = p;
            began = p;
        },
        .line => |p| {
            line(here, p, lines, rows);
            here = p;
        },
        .quad => |q| {
            for (1..65) |i| {
                const t = @as(f64, @floatFromInt(i)) / 64;
                const u = 1 - t;
                const before = 1 - (t - 1.0 / 64.0);
                const s = 1 - before;
                line(between(before * before, here, 2 * before * s, q[0], s * s, q[1]), between(u * u, here, 2 * u * t, q[0], t * t, q[1]), lines, rows);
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
                line(last, p, lines, rows);
                last = p;
            }
            here = c[2];
        },
        .arc => |arc| {
            const from = arc.startPoint();
            line(here, from, lines, rows);
            var last = from;
            for (1..257) |i| {
                const p = arc.pointAt(arc.start + arc.sweep * @as(f64, @floatFromInt(i)) / 256);
                line(last, p, lines, rows);
                last = p;
            }
            here = last;
        },
        .close => {
            line(here, began, lines, rows);
            here = began;
        },
    };
    line(here, began, lines, rows);
}

fn between(a: f64, p: canvas_path.Point, b: f64, q: canvas_path.Point, c: f64, r: canvas_path.Point) canvas_path.Point {
    return .{ .x = a * p.x + b * q.x + c * r.x, .y = a * p.y + b * q.y + c * r.y };
}

fn line(from: canvas_path.Point, to: canvas_path.Point, lines: *const Lines, rows: []Row) void {
    const a = lines.point(from);
    const b = lines.point(to);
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
pub fn grow(allocator: Allocator, rows: []Row, margin: f64) Allocator.Error!void {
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
