//! The sign for a picture that is not there (HTML 15.4.2, "optionally with an icon indicating that an image is missing"): a small frame with hills and a sun in it, torn across. The
//! layout has 16 by 16 px for it (dom.layout_source `standsFor`), beside the text or alone.
//!
//! Chrome 160 shows a sign of its own there, Safari 27.3 a question mark where there is no text, and Firefox 162 one beside no text.

const std = @import("std");
const dl = @import("display_list");
const root = @import("root.zig");
const shapes = @import("shapes.zig");

const line: dl.Color = .hex(0x8A8F98);
const hills: dl.Color = .hex(0x6B9E78);
const sun: dl.Color = .hex(0xD9A441);

/// Into the upper left corner of the content box, or the right one for a text from the right; as much of it as there is room for.
pub fn sign(asked: *const root.Asked, is_rtl: bool) root.Error!void {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    const side = @min(16, @min(area.width, area.height));
    if (!(side >= 4)) return;
    const to = asked.to;
    const x = if (is_rtl) area.x + area.width - side else area.x;
    const y = area.y;
    const u = side / 16;
    const paper: dl.Rect = .of(x + 1.5 * u, y + 2.5 * u, 13 * u, 11 * u);
    try to.add(.fill_rect, .{ .rect = paper, .paint = .of(.white) });
    try polygon(to, x, y, u, &.{ .{ 2, 13 }, .{ 2, 11 }, .{ 5.5, 7 }, .{ 8.5, 10.5 }, .{ 10.5, 8.5 }, .{ 14, 12 }, .{ 14, 13 } }, hills);
    try shapes.fill(to, .{ .rect = .of(x + 9.5 * u, y + 4 * u, 3 * u, 3 * u), .radii = @splat(.{ .x = 1.5 * u, .y = 1.5 * u }) }, .of(sun));
    // The tear: what is under the paper is seen through it.
    try to.beginPath();
    try to.moveTo(x + 1 * u, y + 9 * u);
    try to.lineTo(x + 6 * u, y + 5.5 * u);
    try to.lineTo(x + 7.5 * u, y + 7.5 * u);
    try to.lineTo(x + 15 * u, y + 2 * u);
    try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(.white), .width = 1.5 * u });
    try to.beginPath();
    try to.moveTo(paper.x, paper.y);
    try to.lineTo(paper.x + paper.width, paper.y);
    try to.lineTo(paper.x + paper.width, paper.y + paper.height);
    try to.lineTo(paper.x, paper.y + paper.height);
    try to.close();
    try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(line), .width = u });
}

fn polygon(to: *dl.Builder, x: f32, y: f32, u: f32, points: []const [2]f32, color: dl.Color) root.Error!void {
    try to.beginPath();
    for (points, 0..) |p, i| if (i == 0) try to.moveTo(x + p[0] * u, y + p[1] * u) else try to.lineTo(x + p[0] * u, y + p[1] * u);
    try to.close();
    try to.add(.fill_path, .{ .path = try to.endPath(), .paint = .of(color) });
}
