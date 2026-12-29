//! Where `offset-path` has an element (Motion Path 1): the point of its path at `offset-distance`, on which its anchor stands, and the way that it is turned there. A CSS box has its path in
//! the boxes of what it is in; an element of a drawing in the drawing's view box.

const std = @import("std");
const css = @import("css");
const canvas_path = @import("canvas_path.zig");
const clip_shapes = @import("clip_shapes.zig");
const layout_source = @import("layout_source.zig");
const path_length = @import("path_length.zig");
const svg_geometry = @import("svg_geometry.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Offset = css.used_transform.Offset;
const Point = canvas_path.Point;
const Rect = svg_geometry.Rect;
const Value = css.style_values.Value;

/// What the path is in, in the coordinates of the element's own border box.
pub const Around = struct {
    border: Rect,
    padding: Rect,
    content: Rect,
    /// The round corners of the first, for a path that is no more than the box: `null` for square ones.
    corners: ?css.used_corners.Corners = null,

    /// The view box of a drawing is each of them (2.1, "In SVG contexts").
    pub fn of(rect: Rect) Around {
        return .{ .border = rect, .padding = rect, .content = rect };
    }
};

/// How `node`'s element is moved by its `style`, which has an `offset-path`, whose reference box is `box`; null where the path is none.
pub fn offsetOf(allocator: Allocator, node: *NodeBase, style: *const ComputedStyle, box: css.used_transform.Reference, around: *const Around) Allocator.Error!?Offset {
    const value = style.get(.offset_path);
    if (value != .motion_path) return null;
    const own = value.motion_path;
    const size: Rect = switch (own.box) {
        .padding_box => around.padding,
        .content_box, .fill_box => around.content,
        else => around.border,
    };
    // 2.3: `auto` is the corner of the box itself, `normal` leaves it to the path.
    const given = style.get(.offset_position);
    const start: ?Point = switch (given) {
        .image_position => |position| if (try css.box_transform_values.usedPerspectiveOrigin(position, allocator, .{ size.width, size.height })) |at| .{ .x = at[0], .y = at[1] } else null,
        else => if (given.isKeyword(.auto)) .{ .x = -size.x, .y = -size.y } else null,
    };
    var path: canvas_path.Path = .{};
    defer path.deinit(allocator);
    const about: clip_shapes.Box = .{ .x = size.x, .y = size.y, .width = size.width, .height = size.height };
    var place: path_length.Place = undefined;
    if (own.data == .ray) place = try alongRay(allocator, style, &own.data.ray, size, start, @max(box.width, box.height)) else {
        switch (own.data) {
            // "inset(0 round X), where X is the value of border-radius on the element that establishes the containing block".
            .box => {
                const build: canvas_path.Builder = .{ .allocator = allocator, .path = &path, .transform = canvas_path.Transform.identity.translate(size.x, size.y) };
                var radii: [4]Point = @splat(.{ .x = 0, .y = 0 });
                if (around.corners) |corners| for (&radii, corners.radii) |*to, r| {
                    to.* = .{ .x = r[0], .y = r[1] };
                };
                try build.roundRect(0, 0, size.width, size.height, &radii);
            },
            // DEPARTURE (docs/deviations.md): a path() that names no box begins in the corner of the element's own, wherever that stands. By 2.1 its 0, 0 is the corner of what the element is in, but for
            // `offset-position: auto`; Chrome 160, Firefox 162 and Safari 27.3 have it here (WPT css/motion/offset-path-string-*, offset-distance-*).
            .shape => |shape| _ = try clip_shapes.outlineFrom(allocator, shape, if (shape.data == .path and own.box == .border_box) .{ .x = 0, .y = 0, .width = size.width, .height = size.height } else about, start, &path),
            .url => |url| try elementsPath(allocator, node, url, size, &path),
            .ray => {},
        }
        if (path.commands.items.len == 0) try path.commands.append(allocator, .{ .move = .{ .x = size.x, .y = size.y } });
        const commands = path.commands.items;
        const total = path_length.total(commands);
        const distance = lengthOf(allocator, style.get(.offset_distance), total);
        // 2.2.1: a closed one goes round and round, and an open one ends at its ends.
        // (Behind the end of one the next could begin, where nothing does.)
        const last = if (commands.len > 1 and commands[commands.len - 1] == .move) commands.len - 2 else commands.len - 1;
        const is_closed = commands[last] == .close;
        const used = if (is_closed and total > 0 and (distance < 0 or distance > total)) @mod(distance, total) else std.math.clamp(distance, 0, total);
        place = path_length.placeAt(commands, used) orelse .{ .point = .{ .x = size.x, .y = size.y }, .angle = 0 };
    }
    const anchor = style.get(.offset_anchor);
    const at: [2]f64 = (if (anchor == .image_position) try css.box_transform_values.usedPerspectiveOrigin(anchor.image_position, allocator, .{ box.width, box.height }) else null) orelse
        try css.used_transform.originOf(allocator, style, box);
    const rotation = style.get(.offset_rotate);
    const turn = switch (rotation) {
        .motion_rotation => |r| angleOf(allocator, r.angle) + (if (r.mode != null) place.angle else 0) + @as(f64, if (r.mode == .reverse) 180 else 0),
        else => place.angle,
    };
    return .{ .to = .{ place.point.x, place.point.y }, .turn = turn, .anchor = .{ box.x + at[0], box.y + at[1] } };
}

fn lengthOf(allocator: Allocator, value: Value, whole: f64) f64 {
    return switch (value) {
        .length => |length| if (length.unit == .percent) length.value / 100 * whole else length.value,
        else => layout_source.usedLength(allocator, value, whole),
    };
}

fn angleOf(allocator: Allocator, angle: css.numeric_values.Number) f64 {
    const computed = angle.compute(allocator, .{}) catch return 0;
    defer computed.unref();
    return if (computed == .literal) computed.literal.value else 0;
}

/// 2.1.1: a line from the start at a bearing, as long as its box says.
fn alongRay(allocator: Allocator, style: *const ComputedStyle, ray: *const css.motion_values.Ray, box: Rect, given: ?Point, side: f64) Allocator.Error!path_length.Place {
    var start: Point = given orelse .{ .x = box.width / 2, .y = box.height / 2 };
    if (ray.position) |position| if (try css.box_transform_values.usedPerspectiveOrigin(position, allocator, .{ box.width, box.height })) |at| {
        start = .{ .x = at[0], .y = at[1] };
    };
    const bearing = angleOf(allocator, ray.angle);
    const way = std.math.degreesToRadians(bearing - 90);
    const cos = if (@mod(bearing, 180) == 0) 0 else @cos(way);
    const sin = if (@mod(bearing - 90, 180) == 0) 0 else @sin(way);
    const across = [2]f64{ @abs(start.x), @abs(box.width - start.x) };
    const down = [2]f64{ @abs(start.y), @abs(box.height - start.y) };
    const long = switch (ray.size) {
        .closest_side => @min(across[0], across[1], down[0], down[1]),
        .farthest_side => @max(across[0], across[1], down[0], down[1]),
        .closest_corner => std.math.hypot(@min(across[0], across[1]), @min(down[0], down[1])),
        .farthest_corner => std.math.hypot(@max(across[0], across[1]), @max(down[0], down[1])),
        // Where it meets the edge: nowhere for one that begins outside. (One on an edge goes through the box to the other one, or is of no length: offset-path-ray-019.)
        .sides => if (start.x < 0 or start.y < 0 or start.x > box.width or start.y > box.height) 0 else @min(
            if (cos > 0) (box.width - start.x) / cos else if (cos < 0) -start.x / cos else std.math.inf(f64),
            if (sin > 0) (box.height - start.y) / sin else if (sin < 0) -start.y / sin else std.math.inf(f64),
        ),
    };
    const total = if (ray.contain) @max(0, long - side / 2) else long;
    const distance = lengthOf(allocator, style.get(.offset_distance), total);
    return .{ .point = .{ .x = box.x + start.x + cos * distance, .y = box.y + start.y + sin * distance }, .angle = bearing - 90 };
}

/// The path of the shape element that `url` names, from the corner of `box`; none where it names another.
fn elementsPath(allocator: Allocator, node: *NodeBase, url: Value, box: Rect, out: *canvas_path.Path) Allocator.Error!void {
    const element = svg_geometry.Drawing.referenced(node, url, .use) orelse return;
    const svg = svg_geometry.outermostOf(element) orelse return;
    const drawing = (try svg_geometry.Drawing.beginInside(allocator, svg, .{ box.width, box.height })) orelse return;
    defer drawing.end();
    const kind = drawing.kindOf(element);
    if (!kind.isShape()) return;
    const held = (try drawing.styleOf(element)) orelse return;
    defer held.release();
    var room: canvas_path.Path = .{};
    defer room.deinit(allocator);
    const commands = (try drawing.commandsOf(element, kind, held.style, &room)) orelse return;
    try out.appendTransformed(allocator, commands, canvas_path.Transform.identity.translate(box.x, box.y));
}
