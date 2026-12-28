//! `box-shadow` (CSS Backgrounds 3 7.1).

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const colors = @import("colors.zig");
const lengths = @import("lengths.zig");
const root = @import("root.zig");
const shapes = @import("shapes.zig");

const Asked = root.Asked;
const Error = root.Error;

pub fn outer(asked: *const Asked, own: *const shapes.Shapes) Error!void {
    return each(asked, false, own.border);
}

/// Above the background and below the borders.
pub fn inner(asked: *const Asked, own: *const shapes.Shapes) Error!void {
    return each(asked, true, own.padding);
}

/// 7.1: "The shadow effects are applied front-to-back: the first shadow is on top". So the last one is painted first.
fn each(asked: *const Asked, inset: bool, edge: shapes.Edge) Error!void {
    const value = asked.style.get(.box_shadow);
    if (value != .box_shadow) return;
    const items = value.box_shadow.items;
    var i = items.len;
    while (i != 0) {
        i -= 1;
        const shadow = &items[i];
        if (shadow.inset != inset) continue;
        const color = if (shadow.color) |own| try colors.within(asked.scratch, asked.style, own) else colors.used(asked.style, .color);
        if (color.alpha == 0) continue;
        var numbers: [4]f64 = @splat(0);
        for (shadow.lengths[0..shadow.count], numbers[0..shadow.count]) |length, *to| to.* = try lengths.of(asked.scratch, length, 0) orelse 0;
        const x, const y, const blur, const spread = numbers;
        // "Spread distance ... Positive values cause the shadow to expand in all directions": of an inset one what is not in it gets smaller.
        var shape = shapes.around(edge, if (inset) -spread else spread);
        if (!inset and (shape.rect.width <= 0 or shape.rect.height <= 0)) continue;
        shape.move(x, y);
        if (edge.contour != null) {
            try cutOut(asked.to, inset, &edge, &shape, color, @floatCast(@max(0, blur) / 2));
            continue;
        }
        try asked.to.add(.shadow, .{ .shape = shape.round(), .box = edge.round(), .color = color, .sigma = @floatCast(@max(0, blur) / 2), .inset = if (inset) .yes else .no });
    }
}

/// A shadow of a box with other corners than round ones: what throws it is a path, blurred on a sheet of its own.
fn cutOut(to: *dl.Builder, inset: bool, edge: *const shapes.Edge, shape: *const shapes.Edge, color: dl.Color, sigma: f32) Error!void {
    if (inset) try edge.clip(to) else try edge.clipOut(to);
    if (sigma > 0) try to.add(.layer, .{ .bounds = shapes.everywhere, .filters = try to.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, @splat(sigma)) ++ @as([18]f32, @splat(0)) }}) });
    if (inset) {
        try to.beginPath();
        try @import("borders.zig").addRound(to, &.{ .rect = shapes.around(edge.*, 4 * sigma + 1000).rect });
        try shape.addTo(to);
        try to.add(.fill_path, .{ .path = try to.endPath(), .rule = .evenodd, .paint = .of(color) });
    } else try shapes.fill(to, shape.*, .of(color));
    if (sigma > 0) try to.pop();
    try to.pop();
}
