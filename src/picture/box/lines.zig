//! Lines with gaps: a dotted or dashed side of a box, and a line under a text (CSS Backgrounds 3 3.2, Text Decoration 4 2.3).

const std = @import("std");
const dl = @import("display_list");

const Error = @import("root.zig").Error;

pub const Gaps = enum { dotted, dashed };

/// How a line, `length` long and `width` thick, is stroked; `closed` one that ends where it began.
///
/// The texts leave the length of a dash and of a gap open ("implementation-defined"). A dash is two times as long as it is thick (three times one that is thinner than 3 px) and a gap as
/// long as a dot is, as Blink has them (platform/graphics/styled_stroke_data.cc `SetupPaintDashPathEffect`; BSD), and the gaps are made a little longer or shorter so that a
/// side ends as it begins, in a whole dash: so both sides at a corner have one there. Gecko (nsCSSRenderingBorders.cpp `CalculateDashedOptions`) and WebKit
/// (BorderPainter::drawLineForBoxSide) fit them too. A dot is round, but for one of 3 px or less, which is a square in Blink and WebKit, and as good as a round one.
pub const Stroke = struct {
    dash: f64,
    gap: f64,
    round: bool = false,

    /// Null: it is too short for a gap.
    pub fn of(gaps: Gaps, length: f64, width: f64, closed: bool) ?Stroke {
        if (width <= 0 or length <= 0) return null;
        if (gaps == .dotted and width > 3) {
            // From the middle of a dot to that of the next one.
            const count = @max(1, @round(length / (2 * width)));
            // (A hair less, so that the last one is on the line and not at its end.)
            return .{ .dash = 0, .gap = length / count * @as(f64, if (closed) 1 else 0.999999), .round = true };
        }
        const dash = if (gaps == .dotted) width else if (width >= 3) 2 * width else 3 * width;
        const gap = if (gaps == .dotted or width >= 3) width else 2 * width;
        const all = if (closed) length else length + gap;
        const count = @max(1, @round(all / (dash + gap)));
        const own = (length - count * dash) / (if (closed) count else count - 1);
        if ((count == 1 and !closed) or own <= 0) return null;
        return .{ .dash = dash, .gap = own };
    }

    pub fn add(self: ?Stroke, to: *dl.Builder, path: u32, width: f64, color: dl.Color) Error!void {
        const own = self orelse return to.add(.stroke_path, .{ .path = path, .paint = .of(color), .width = @floatCast(width) });
        try to.add(.stroke_path, .{
            .path = path,
            .paint = .of(color),
            .width = @floatCast(width),
            .cap = if (own.round) .round else .butt,
            .dashes = try to.numbersOf(&.{ @floatCast(own.dash), @floatCast(own.gap) }),
        });
    }
};

/// A straight line from one point to another, `width` thick, with its ends where it is asked for: a round dot is inside of them.
pub fn straight(to: *dl.Builder, from: [2]f64, end: [2]f64, width: f64, gaps: Gaps, color: dl.Color) Error!void {
    const length = std.math.hypot(end[0] - from[0], end[1] - from[1]);
    if (length <= 0) return;
    const is_round = gaps == .dotted and width > 3;
    // (Half a dot is beyond the line's end.)
    const short = if (is_round) @min(width / 2, length / 2) else 0;
    const x = (end[0] - from[0]) / length * short;
    const y = (end[1] - from[1]) / length * short;
    try to.beginPath();
    try to.moveTo(@floatCast(from[0] + x), @floatCast(from[1] + y));
    try to.lineTo(@floatCast(end[0] - x), @floatCast(end[1] - y));
    const path = try to.endPath();
    try Stroke.add(.of(gaps, length - 2 * short, width, false), to, path, width, color);
}
