//! The charts of the archived macOS series' page (report.zig, performance/macos/) as inline SVG,
//! drawn by the generator (the results-site rules: the content is in the HTML and every number is
//! in the HTML beside its chart; site.js only adds the crosshair readout, and each point carries a
//! native tooltip without it). The live page's bars are linux_report.zig's. The classes are the WPT
//! site's chart classes (site.css: .chart-svg, .grid, .axis, .hit) plus the page's own (report.zig
//! `style`), so light and dark both read.
//!
//! - `trendChart`: one measure of Crane over its measurement rounds, as a share of its first
//!   round (1.0 = the same), on a linear scale from 0: ONE line, the first round's level (100%)
//!   the dashed reference line. The user, 2026-11-07, on the chart it replaces (one line per
//!   browser on a log scale): "this graph is confusing for tracking Crane's progress". A point is
//!   a measurement round, never a methodology control (report.zig `progress`). The user,
//!   2026-12-19 (GitHub #646): "the graphs on the progress report are getting to crammed and are
//!   impossible to read" - so the x axis is the round's index, evenly spaced; only the first, the
//!   best and the latest values are written, each where no other label and no part of the line
//!   is; the x labels are thinned the same way; each era of measurement (`Era`) is a shaded band
//!   named above the plot; and `trendCharts` draws the chart at each of `widths`, the page showing
//!   the one its column is wide enough for, so the plot fills the column and its text keeps its
//!   size at every width.
//! - `sparkline`: one workload's figure over the same rounds, for a table row.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const html = @import("site_html");
const W = *Io.Writer;

/// One measurement round on the x axis.
pub const Point = struct {
    /// "Round 14L": the point's name in its tooltip.
    label: []const u8,
    /// "14L": its x label, and its name in the readout.
    short: []const u8 = "",
    date: []const u8 = "",
    commit: []const u8 = "",

    fn name(p: Point) []const u8 {
        return if (p.short.len > 0) p.short else p.label;
    }
};

/// One way of measuring, from its first point to the next era's: drawn as a band, alternately
/// shaded, its name above it, and the line broken where the next one starts - the two sides are
/// never joined by a segment that reads as a change (docs/performance.md, "The Linux series": round
/// 14L follows round 14 on another host and another measure; GitHub #549: from the first round
/// that timed the crane in place of the retired console, a change of instrument).
pub const Era = struct {
    /// The era's first point.
    start: usize,
    /// Its short name ("Linux · instructions"); the page says the rest beside the chart.
    name: []const u8,
};

pub const Trend = struct {
    /// The whole chart's accessible name: what it shows and its range.
    aria: []const u8,
    /// One per point: the share of the first round's figure (1.0 = the same), null where
    /// there is none.
    values: []const ?f64,
    /// One tooltip per point.
    titles: []const []const u8,
    /// What the x labels are, written once under the axis.
    x_title: []const u8 = "Round",
    /// The width the chart is laid out at, in CSS pixels; the height follows (`heightFor`).
    width: f64 = 760,
    /// The eras, in order, the first starting at point 0. None: one era, no band, no name.
    eras: []const Era = &.{},
};

/// The widths `trendCharts` lays a trend out at. The page shows the widest one its column holds
/// (report.zig `style`, a container query per width), so the drawing is scaled up by less than
/// the next width over this one (at most 1.27) and the plot always reaches the column's edge.
pub const widths = [_]f64{ 380, 480, 600, 760, 940, 1100 };

/// The height of a trend `width` wide: 30% of it, from 250 to 320.
pub fn heightFor(width: f64) f64 {
    return @round(std.math.clamp(width * 0.3, 250, 320));
}

/// Measured text, in CSS pixels at the chart's own scale: the advance of one character of a value
/// label (.trend-value, 12px, weight 600), an x label (.x-round, 11px, 600) and an era's name
/// (.era-name, 11px, 400), each rounded up from Public Sans' widest digits, so a box drawn with
/// them holds the text.
pub const value_char = 7.4;
pub const x_char = 6.8;
pub const era_char = 6.2;
/// A value label's box above and below its baseline.
pub const value_ascent = 11.0;
pub const value_descent = 3.0;

/// The space kept clear between two labels.
const label_gap = 4.0;
/// One row of era names above the plot.
const era_row = 18.0;
/// The room above the plot for a value label over its top line.
const label_room = 18.0;

/// A label's box: x0..x1 across, y0..y1 down.
pub const Box = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,

    pub fn overlaps(a: Box, b: Box, gap: f64) bool {
        return a.x0 < b.x1 + gap and b.x0 < a.x1 + gap and a.y0 < b.y1 + gap and b.y0 < a.y1 + gap;
    }

    fn holds(b: Box, x: f64, y: f64, pad: f64) bool {
        return x >= b.x0 - pad and x <= b.x1 + pad and y >= b.y0 - pad and y <= b.y1 + pad;
    }

    /// Whether the segment from (ax, ay) to (bx, by) passes within `pad` of the box: sampled every
    /// half unit, finer than any label's stroke.
    fn crossedBy(b: Box, ax: f64, ay: f64, bx: f64, by: f64, pad: f64) bool {
        const len = @max(@abs(bx - ax), @abs(by - ay));
        const steps: usize = @intFromFloat(@ceil(len * 2) + 1);
        for (0..steps + 1) |k| {
            const t = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
            if (b.holds(ax + (bx - ax) * t, ay + (by - ay) * t, pad)) return true;
        }
        return false;
    }
};

/// The scale of a trend: from 0 to its top, 100% or the data's highest point, whichever is
/// higher, rounded up to a whole grid step - 25% up to 150%, 50% up to 300%, 100% beyond.
pub const Scale = struct { top: f64, step: f64 };

pub fn scaleOf(hi: f64) Scale {
    const h = @max(1.0, hi);
    const step: f64 = if (h <= 1.5) 0.25 else if (h <= 3.0) 0.5 else 1.0;
    // The epsilon keeps a top that is already a step (100%) from rounding up a step.
    return .{ .top = @ceil(h / step - 1e-9) * step, .step = step };
}

/// A grid step as a percentage ("75%"); a small one that is not whole keeps its decimal ("12.5%").
fn writePercent(w: W, ratio: f64) !void {
    const pct = ratio * 100;
    if (ratio < 0.2 and @abs(pct - @round(pct)) > 1e-9) return w.print("{d:.1}%", .{pct});
    try w.print("{d}%", .{@as(u64, @intFromFloat(@round(pct)))});
}

/// A point's value as its label and readout write it: one decimal ("31.2%": the daily rounds move
/// by about 1%, which a whole percentage hides), round 0's own level "100%".
pub fn valueText(buf: []u8, v: f64) []const u8 {
    if (@abs(v - 1.0) < 5e-4) return std.fmt.bufPrint(buf, "100%", .{}) catch unreachable;
    return std.fmt.bufPrint(buf, "{d:.1}%", .{v * 100}) catch unreachable;
}

/// Which of the written values a label is.
const Kind = enum { latest, first, best };

/// Every width of `widths`, one after another: the page shows one (report.zig `style`).
pub fn trendCharts(gpa: Allocator, w: W, points: []const Point, t: Trend) !void {
    for (widths) |width| {
        var at = t;
        at.width = width;
        try trendChart(gpa, w, points, at);
    }
}

pub fn trendChart(gpa: Allocator, w: W, points: []const Point, t: Trend) !void {
    const n = points.len;
    std.debug.assert(t.values.len == n and t.titles.len == n);
    const width = t.width;
    const height = heightFor(width);
    var hi: f64 = 0;
    for (t.values) |v| if (v) |x| {
        hi = @max(hi, x);
    };
    const s = scaleOf(hi);
    // The plot runs from the y labels to the chart's right edge; the first and the last point sit
    // inside it, so their labels fit.
    const pad_l: f64 = if (width < 500) 40 else 48;
    const pad_r: f64 = 1;
    const x_first = pad_l + 14;
    const x_last = width - pad_r - (if (width < 500) @as(f64, 24) else 32);
    const step = if (n <= 1) x_last - x_first else (x_last - x_first) / @as(f64, @floatFromInt(n - 1));
    const Geo = struct {
        x_first: f64,
        step: f64,
        n: usize,
        mid: f64,
        top_y: f64,
        ih: f64,
        top: f64,
        fn x(g: @This(), i: usize) f64 {
            if (g.n <= 1) return g.mid;
            return g.x_first + g.step * @as(f64, @floatFromInt(i));
        }
        fn y(g: @This(), v: f64) f64 {
            return g.top_y + g.ih * (1 - v / g.top);
        }
    };

    // The eras' bands: each from halfway between its first point and the one before to halfway
    // to the next era's; the first from the plot's left edge, the last to its right edge.
    // An era that starts after the last point has nothing to draw.
    const eras = blk: {
        var k = t.eras.len;
        while (k > 0 and t.eras[k - 1].start >= n) k -= 1;
        break :blk t.eras[0..k];
    };
    const bands = try gpa.alloc([2]f64, eras.len);
    defer gpa.free(bands);
    const proto: Geo = .{ .x_first = x_first, .step = step, .n = n, .mid = (x_first + x_last) / 2, .top_y = 0, .ih = 0, .top = 1 };
    for (eras, 0..) |e, k| {
        const a = if (k == 0 or e.start == 0) pad_l else (proto.x(e.start - 1) + proto.x(e.start)) / 2;
        const b = if (k + 1 >= eras.len) width - pad_r else (proto.x(eras[k + 1].start - 1) + proto.x(eras[k + 1].start)) / 2;
        bands[k] = .{ a, b };
    }
    // Their names: each at its band's start, or ending at the chart's right edge when it would run
    // past it, on the first row where it is clear of every name already placed.
    const name_at = try gpa.alloc(struct { x: f64, row: usize }, eras.len);
    defer gpa.free(name_at);
    var rows: usize = 0;
    for (eras, 0..) |e, k| {
        const nw = @as(f64, @floatFromInt(std.unicode.utf8CountCodepoints(e.name) catch e.name.len)) * era_char;
        var x0 = bands[k][0] + 5;
        if (x0 + nw > width - pad_r) x0 = @max(0, width - pad_r - nw);
        var row: usize = 0;
        while (true) : (row += 1) {
            const clear = for (name_at[0..k], eras[0..k]) |p, pe| {
                if (p.row != row) continue;
                const pw = @as(f64, @floatFromInt(std.unicode.utf8CountCodepoints(pe.name) catch pe.name.len)) * era_char;
                if (x0 < p.x + pw + 2 * label_gap and p.x < x0 + nw + 2 * label_gap) break false;
            } else true;
            if (clear) break;
        }
        name_at[k] = .{ .x = x0, .row = row };
        rows = @max(rows, row + 1);
    }
    // Under the eras' names, room for a value label above a point at the top of the plot (round 0's
    // 100%), so the first point's label need not sit on the line.
    const strip_bottom = 8 + era_row * @as(f64, @floatFromInt(rows));
    const top_y = strip_bottom + 8 + label_room;
    const pad_b = 40.0;
    const ih = height - top_y - pad_b;
    const geo: Geo = .{ .x_first = x_first, .step = step, .n = n, .mid = (x_first + x_last) / 2, .top_y = top_y, .ih = ih, .top = s.top };
    const base = top_y + ih;

    try w.print("<svg class=\"chart-svg trend-svg trend-w{d}\" viewBox=\"0 0 {d} {d}\" role=\"img\" data-plot=\"{d:.1} {d:.1}\" aria-label=\"", .{ width, width, height, top_y, base });
    try html.text(w, t.aria);
    try w.writeAll("\">");
    // The bands, every other one shaded from the first.
    for (bands, 0..) |b, k| if (k % 2 == 0 and eras.len > 1) {
        try w.print("<rect class=\"era\" x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\"/>", .{ b[0], top_y - 4, b[1] - b[0], ih + 4 });
    };
    if (eras.len > 1) for (eras, name_at) |e, p| {
        try w.print("<text class=\"era-name\" x=\"{d:.1}\" y=\"{d:.1}\">", .{ p.x, 8 + 12 + era_row * @as(f64, @floatFromInt(p.row)) });
        try html.text(w, e.name);
        try w.writeAll("</text>");
    };
    // The grid, every step from 0 to the top, labelled; 0 is the axis, and 100% - the first
    // round's own level - the dashed reference line.
    const steps: usize = @intFromFloat(@round(s.top / s.step));
    for (0..steps + 1) |k| {
        const v = s.step * @as(f64, @floatFromInt(k));
        const y = geo.y(v);
        const class = if (k == 0) "axis" else if (@abs(v - 1.0) < 1e-9) "ref" else "grid";
        try w.print("<line class=\"{s}\" x1=\"{d:.1}\" x2=\"{d:.1}\" y1=\"{d:.1}\" y2=\"{d:.1}\"/>", .{ class, pad_l, width - pad_r, y, y });
        try w.print("<text class=\"y-tick\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"end\">", .{ pad_l - 6, y + 4 });
        try writePercent(w, v);
        try w.writeAll("</text>");
    }
    // ONE line through every round with a figure; a round without one breaks it, and so does the
    // start of an era.
    try w.writeAll("<path class=\"trend-line\" d=\"");
    var pen = false;
    var first_move = true;
    for (t.values, 0..) |v, i| {
        if (eraStarts(eras, i)) pen = false;
        const x = v orelse {
            pen = false;
            continue;
        };
        try w.print("{s}{d:.1} {d:.1}", .{ if (pen) " L" else if (first_move) "M" else " M", geo.x(i), geo.y(x) });
        pen = true;
        first_move = false;
    }
    try w.writeAll("\"/>");

    // The x labels: the latest, the first and each era's first, then every other round counted
    // back from the latest, each where it is clear of the ones already placed.
    const labelled = try gpa.alloc(bool, n);
    defer gpa.free(labelled);
    @memset(labelled, false);
    {
        var placed: std.ArrayList(Box) = .empty;
        defer placed.deinit(gpa);
        var order: std.ArrayList(usize) = .empty;
        defer order.deinit(gpa);
        if (n > 0) try order.append(gpa, n - 1);
        try order.append(gpa, 0);
        for (eras) |e| if (e.start < n) try order.append(gpa, e.start);
        var i = n;
        while (i > 1) {
            i -= 1;
            if (i < n - 1) try order.append(gpa, i);
        }
        for (order.items) |idx| {
            if (idx >= n or labelled[idx]) continue;
            const half = @as(f64, @floatFromInt(points[idx].name().len)) * x_char / 2;
            const box: Box = .{ .x0 = geo.x(idx) - half, .y0 = 0, .x1 = geo.x(idx) + half, .y1 = 1 };
            if (box.x0 < 0 or box.x1 > width) continue;
            const clear = for (placed.items) |p| {
                if (p.overlaps(box, 2 * label_gap)) break false;
            } else true;
            if (!clear) continue;
            try placed.append(gpa, box);
            labelled[idx] = true;
        }
    }
    for (points, 0..) |p, i| if (labelled[i]) {
        try w.print("<line class=\"tick\" x1=\"{d:.1}\" x2=\"{d:.1}\" y1=\"{d:.1}\" y2=\"{d:.1}\"/>", .{ geo.x(i), geo.x(i), base, base + 4 });
        try w.print("<text class=\"x-round\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"middle\">", .{ geo.x(i), base + 17 });
        try html.text(w, p.name());
        try w.writeAll("</text>");
    };
    if (t.x_title.len > 0) {
        try w.print("<text class=\"x-title\" x=\"{d:.1}\" y=\"{d:.1}\">", .{ pad_l, height - 6 });
        try html.text(w, t.x_title);
        try w.writeAll("</text>");
    }

    // The values written: the latest, the first and the best (the lowest; the latest of equals).
    var first: ?usize = null;
    var last: ?usize = null;
    var best: ?usize = null;
    for (t.values, 0..) |v, i| if (v) |x| {
        if (first == null) first = i;
        last = i;
        if (best == null or x <= t.values[best.?].?) best = i;
    };
    const Label = struct { i: usize, kind: Kind, x: f64, y: f64, text: []const u8 };
    var labels: [3]Label = undefined;
    var nlabels: usize = 0;
    var text_buf: [3][24]u8 = undefined;
    if (last) |li| {
        const wanted = [_]struct { usize, Kind }{ .{ li, .latest }, .{ first.?, .first }, .{ best.?, .best } };
        var boxes: [3]Box = undefined;
        for (wanted) |want| {
            const i, const kind = want;
            const dup = for (labels[0..nlabels]) |l| {
                if (l.i == i) break true;
            } else false;
            if (dup) continue;
            const v = t.values[i].?;
            var vbuf: [16]u8 = undefined;
            const vt = valueText(&vbuf, v);
            const txt = if (i == best.? and n > 1) std.fmt.bufPrint(&text_buf[nlabels], "{s} best", .{vt}) catch unreachable else std.fmt.bufPrint(&text_buf[nlabels], "{s}", .{vt}) catch unreachable;
            const tw = @as(f64, @floatFromInt(txt.len)) * value_char;
            const cx = geo.x(i);
            const cy = geo.y(v);
            // Above the point, centred, then leaning right or left of it, then clear of it to the
            // right or the left; the same below; then beside it, right or left. The first that is
            // inside the chart, clear of the labels placed and clear of the line and its dots - and
            // where none is clear of the line, the first clear of the other labels.
            const Place = struct { dy: f64, lean: f64, shift: f64 };
            const places = [_]Place{
                .{ .dy = -12, .lean = -0.5, .shift = 0 }, .{ .dy = -12, .lean = -0.12, .shift = 0 }, .{ .dy = -12, .lean = -0.88, .shift = 0 },
                .{ .dy = -12, .lean = 0, .shift = 7 },    .{ .dy = -12, .lean = -1, .shift = -7 },   .{ .dy = 22, .lean = -0.5, .shift = 0 },
                .{ .dy = 22, .lean = -0.12, .shift = 0 }, .{ .dy = 22, .lean = -0.88, .shift = 0 },  .{ .dy = 22, .lean = 0, .shift = 7 },
                .{ .dy = 22, .lean = -1, .shift = -7 },   .{ .dy = 4, .lean = 0, .shift = 9 },       .{ .dy = 4, .lean = -1, .shift = -9 },
            };
            var chosen: ?Box = null;
            for ([_]bool{ true, false }) |strict| {
                for (places) |pl| {
                    if (chosen != null) break;
                    const x0 = cx + tw * pl.lean + pl.shift;
                    const box: Box = .{ .x0 = x0, .y0 = cy + pl.dy - value_ascent, .x1 = x0 + tw, .y1 = cy + pl.dy + value_descent };
                    if (box.x0 < pad_l or box.x1 > width - pad_r or box.y0 < strip_bottom + 2 or box.y1 > base - 2) continue;
                    const clear = for (boxes[0..nlabels]) |b| {
                        if (b.overlaps(box, label_gap)) break false;
                    } else true;
                    if (!clear) continue;
                    if (strict and lineNear(geo, t.values, eras, box)) continue;
                    chosen = box;
                }
                if (chosen != null) break;
            }
            const box = chosen orelse continue;
            boxes[nlabels] = box;
            labels[nlabels] = .{ .i = i, .kind = kind, .x = box.x0, .y = box.y1 - value_descent, .text = txt };
            nlabels += 1;
        }
    }

    // Each round: a hit column the height of the plot, its dot (every round's where they are 9
    // units apart or more, else the written ones' alone), the facts the readout shows, and its
    // tooltip.
    const every_dot = step >= 9;
    for (t.values, points, 0..) |v, p, i| {
        const x = v orelse continue;
        const cx = geo.x(i);
        const cy = geo.y(x);
        var vbuf: [16]u8 = undefined;
        try w.print("<g class=\"pt\" data-x=\"{d:.1}\" data-y=\"{d:.1}\" data-round=\"", .{ cx, cy });
        try html.text(w, p.name());
        try w.writeAll("\" data-date=\"");
        try html.text(w, p.date);
        try w.writeAll("\" data-commit=\"");
        try html.text(w, p.commit);
        try w.print("\" data-value=\"{s}\">", .{valueText(&vbuf, x)});
        const hw = if (n <= 1) x_last - x_first else step;
        try w.print("<rect class=\"hit\" x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\"/>", .{ cx - hw / 2, top_y, hw, ih });
        const key = for (labels[0..nlabels]) |l| {
            if (l.i == i) break true;
        } else false;
        if (key) {
            try w.print("<circle class=\"trend-dot key\" cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"4.5\"/>", .{ cx, cy });
        } else if (every_dot) {
            try w.print("<circle class=\"trend-dot\" cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"3\"/>", .{ cx, cy });
        }
        try w.writeAll("<title>");
        try html.text(w, t.titles[i]);
        try w.writeAll("</title></g>");
    }
    for (labels[0..nlabels]) |l| {
        try w.print("<text class=\"trend-value {t}\" data-at=\"{d}\" x=\"{d:.1}\" y=\"{d:.1}\">{s}</text>", .{ l.kind, l.i, l.x, l.y, l.text });
    }
    try w.writeAll("</svg>");
}

fn eraStarts(eras: []const Era, i: usize) bool {
    for (eras[if (eras.len > 0) 1 else 0..]) |e| if (e.start == i) return true;
    return false;
}

/// Whether the line or any of its dots passes through `box` (grown by a dot's radius).
fn lineNear(geo: anytype, values: []const ?f64, eras: []const Era, box: Box) bool {
    var prev: ?[2]f64 = null;
    for (values, 0..) |v, i| {
        if (eraStarts(eras, i)) prev = null;
        const x = v orelse {
            prev = null;
            continue;
        };
        const cur = [2]f64{ geo.x(i), geo.y(x) };
        if (box.holds(cur[0], cur[1], 5)) return true;
        if (prev) |p| if (box.crossedBy(p[0], p[1], cur[0], cur[1], 2)) return true;
        prev = cur;
    }
    return false;
}

/// The days since 1970-01-01 of an ISO date ("2026-12-10"); null for anything else.
pub fn dayOf(date: []const u8) ?i64 {
    if (date.len < 10 or date[4] != '-' or date[7] != '-') return null;
    const y = std.fmt.parseInt(i64, date[0..4], 10) catch return null;
    const mo = std.fmt.parseInt(i64, date[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, date[8..10], 10) catch return null;
    if (mo < 1 or mo > 12 or d < 1 or d > 31) return null;
    // Howard Hinnant's days_from_civil: the proleptic Gregorian calendar.
    const yy = if (mo <= 2) y - 1 else y;
    const era = @divFloor(yy, 400);
    const yoe = yy - era * 400;
    const mp = @mod(mo + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// One row's figure over the rounds: its own scale (min to max, widened to span at least 20% of
/// the largest figure - the 10% noise band either side, report.zig `noiseBand` - so a move within
/// noise draws nearly flat instead of the sparkline's full height) and a dot on the latest round.
/// Nothing when fewer than two rounds have a figure.
const sw: f64 = 96;
const sh: f64 = 26;
const sp: f64 = 3;

pub fn sparkline(w: W, aria: []const u8, values: []const ?f64) !void {
    var lo: f64 = std.math.floatMax(f64);
    var hi: f64 = -std.math.floatMax(f64);
    var n: usize = 0;
    var last: usize = 0;
    for (values, 0..) |v, i| if (v) |x| {
        lo = @min(lo, x);
        hi = @max(hi, x);
        n += 1;
        last = i;
    };
    if (n < 2) return;
    const span = @max(@abs(hi) * 0.2, 1e-9);
    if (hi - lo < span) {
        const mid = (hi + lo) / 2;
        lo = mid - span / 2;
        hi = mid + span / 2;
    }
    const step = (sw - 2 * sp) / @as(f64, @floatFromInt(@max(values.len, 2) - 1));
    try w.print("<svg class=\"chart-svg spark\" viewBox=\"0 0 {d} {d}\" width=\"{d}\" height=\"{d}\" role=\"img\" aria-label=\"", .{ sw, sh, sw, sh });
    try html.text(w, aria);
    try w.writeAll("\">");
    const y = struct {
        fn f(v: f64, l: f64, h: f64) f64 {
            return sp + (sh - 2 * sp) * (1 - (v - l) / (h - l));
        }
    }.f;
    var prev: ?usize = null;
    for (values, 0..) |v, i| {
        const x = v orelse continue;
        if (prev) |j| try w.print("<line class=\"spark-line\" x1=\"{d:.1}\" x2=\"{d:.1}\" y1=\"{d:.1}\" y2=\"{d:.1}\"/>", .{
            sp + step * @as(f64, @floatFromInt(j)),
            sp + step * @as(f64, @floatFromInt(i)),
            y(values[j].?, lo, hi),
            y(x, lo, hi),
        });
        prev = i;
    }
    try w.print("<circle class=\"spark-dot\" cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"2.5\"/>", .{ sp + step * @as(f64, @floatFromInt(last)), y(values[last].?, lo, hi) });
    try w.writeAll("</svg>");
}

const testing = std.testing;

/// A label as the SVG writes it: its class, its box and its text.
const Drawn = struct { box: Box, text: []const u8, at: ?usize = null };

/// Every `<text class="<class>..."` of an SVG, with its box measured as the chart measures it:
/// value labels start at x with their ascent and descent; x labels are centred; era names start
/// at x.
fn drawn(gpa: Allocator, svg: []const u8, comptime class: []const u8) ![]Drawn {
    var out: std.ArrayList(Drawn) = .empty;
    errdefer out.deinit(gpa);
    const open = "<text class=\"" ++ class;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, svg, at, open)) |i| {
        const tag_end = std.mem.indexOfScalarPos(u8, svg, i, '>').?;
        const tag = svg[i..tag_end];
        const te = std.mem.indexOfPos(u8, svg, tag_end, "</text>").?;
        const txt = svg[tag_end + 1 .. te];
        const x = try attrOf(tag, " x=\"");
        const y = try attrOf(tag, " y=\"");
        const chars: f64 = @floatFromInt(std.unicode.utf8CountCodepoints(txt) catch txt.len);
        const box: Box = if (comptime std.mem.eql(u8, class, "trend-value"))
            .{ .x0 = x, .y0 = y - value_ascent, .x1 = x + chars * value_char, .y1 = y + value_descent }
        else if (comptime std.mem.eql(u8, class, "x-round"))
            .{ .x0 = x - chars * x_char / 2, .y0 = y - 10, .x1 = x + chars * x_char / 2, .y1 = y + 2 }
        else
            .{ .x0 = x, .y0 = y - 10, .x1 = x + chars * era_char, .y1 = y + 2 };
        const data_at: ?usize = if (std.mem.indexOf(u8, tag, "data-at=\"")) |d| blk: {
            const s = d + "data-at=\"".len;
            break :blk try std.fmt.parseInt(usize, tag[s..std.mem.indexOfScalarPos(u8, tag, s, '"').?], 10);
        } else null;
        try out.append(gpa, .{ .box = box, .text = txt, .at = data_at });
        at = te;
    }
    return out.toOwnedSlice(gpa);
}

fn attrOf(tag: []const u8, name: []const u8) !f64 {
    const s = (std.mem.indexOf(u8, tag, name) orelse return error.NoAttribute) + name.len;
    return std.fmt.parseFloat(f64, tag[s..std.mem.indexOfScalarPos(u8, tag, s, '"').?]);
}

/// No two of `labels` overlap.
fn expectApart(labels: []const Drawn, what: []const u8) !void {
    for (labels, 0..) |a, i| for (labels[i + 1 ..]) |b| if (a.box.overlaps(b.box, 0)) {
        std.debug.print("{s} '{s}' and '{s}' overlap: {any} {any}\n", .{ what, a.text, b.text, a.box, b.box });
        return error.LabelsOverlap;
    };
}

/// `n` rounds: 0..14, then 14L on, as the page names them.
fn roundsOf(gpa: Allocator, n: usize) ![]Point {
    const points = try gpa.alloc(Point, n);
    for (points, 0..) |*p, i| {
        const short = if (i < 15) try std.fmt.allocPrint(gpa, "{d}", .{i}) else try std.fmt.allocPrint(gpa, "{d}L", .{i - 1});
        p.* = .{ .label = try std.fmt.allocPrint(gpa, "Round {s}", .{short}), .short = short, .date = "2026-12-19", .commit = "edd19f9040e" };
    }
    return points;
}

const Shape = enum { falling, rising, alternating, flat_then_dip };

fn valuesOf(gpa: Allocator, n: usize, shape: Shape) ![]?f64 {
    const values = try gpa.alloc(?f64, n);
    for (values, 0..) |*v, i| {
        const f: f64 = @floatFromInt(i);
        v.* = switch (shape) {
            // Each round 1% under the one before.
            .falling => 1.0 * std.math.pow(f64, 0.99, f),
            .rising => 0.3 * std.math.pow(f64, 1.01, f),
            // 30% and 31% in turn: the labels' worst case, every neighbour 1% apart.
            .alternating => if (i == 0) 1.0 else if (i % 2 == 0) 0.30 else 0.31,
            // The best one round before the latest, 1% under it.
            .flat_then_dip => if (i == 0) 1.0 else if (i == n - 2) 0.297 else 0.30,
        };
    }
    return values;
}

const Drawing = struct {
    arena: std.heap.ArenaAllocator,
    svg: []const u8,
    fn deinit(d: *Drawing) void {
        d.arena.deinit();
    }
};

fn draw(n: usize, shape: Shape, width: f64, eras: []const Era) !Drawing {
    var d: Drawing = .{ .arena = .init(testing.allocator), .svg = "" };
    errdefer d.arena.deinit();
    const a = d.arena.allocator();
    const titles = try a.alloc([]const u8, n);
    for (titles) |*t| t.* = "t";
    var out: Io.Writer.Allocating = .init(a);
    try trendChart(testing.allocator, &out.writer, try roundsOf(a, n), .{ .aria = "t", .values = try valuesOf(a, n, shape), .titles = titles, .width = width, .eras = eras });
    d.svg = out.written();
    return d;
}

/// The page's three eras, placed at round 14L and at the eighth Linux round.
fn erasOf(n: usize) []const Era {
    _ = n;
    return &.{ .{ .start = 0, .name = "macOS · wall time" }, .{ .start = 15, .name = "Linux · instructions" }, .{ .start = 23, .name = "timed as crane" } };
}

test "the trend: one line, round 0's level the dashed reference, the first and latest values written, every round a dot and a tooltip" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const points = [_]Point{
        .{ .label = "Round 0", .short = "0", .date = "2026-11-06", .commit = "9b0f1b1f382" },
        .{ .label = "Round 1", .short = "1", .date = "2026-11-06", .commit = "0b6101f5f65" },
    };
    try trendChart(testing.allocator, &out.writer, &points, .{ .aria = "Crane's time as a share of round 0's", .values = &.{ 1.0, 0.812 }, .titles = &.{ "a", "b" } });
    const svg = out.written();
    try testing.expect(std.mem.startsWith(u8, svg, "<svg class=\"chart-svg trend-svg trend-w760\" viewBox=\"0 0 760 250\""));
    try testing.expect(std.mem.endsWith(u8, svg, "</svg>"));
    try testing.expect(std.mem.indexOf(u8, svg, "aria-label=\"Crane&#39;s time as a share of round 0&#39;s\"") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, svg, "<path"));
    // The first round's level and the latest's, one decimal; the latest is also the best.
    try testing.expect(std.mem.indexOf(u8, svg, ">100%</text>") != null);
    try testing.expect(std.mem.indexOf(u8, svg, ">81.2% best</text>") != null);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "<text class=\"trend-value"));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "class=\"trend-dot"));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "<title>"));
    // The readout's facts on each round.
    try testing.expect(std.mem.indexOf(u8, svg, "data-round=\"1\" data-date=\"2026-11-06\" data-commit=\"0b6101f5f65\" data-value=\"81.2%\"") != null);
    // 0% to 100% in steps of 25%; 100% is the reference line.
    try testing.expect(std.mem.indexOf(u8, svg, ">25%</text>") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, svg, "class=\"ref\""));
    // No marker line, no hollow point: a point is a round.
    try testing.expect(std.mem.indexOf(u8, svg, "class=\"break") == null);
    try testing.expect(std.mem.indexOf(u8, svg, "hollow") == null);
}

test "the x axis is the round's index: evenly spaced whatever the dates" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const points = [_]Point{ .{ .label = "Round 0", .date = "2026-11-06" }, .{ .label = "Round 13", .date = "2026-12-03" }, .{ .label = "Round 15L", .date = "2026-12-12" }, .{ .label = "Round 16L", .date = "2026-12-13" } };
    try trendChart(testing.allocator, &out.writer, &points, .{ .aria = "t", .values = &.{ 1.0, 0.4, 0.35, 0.34 }, .titles = &.{ "a", "b", "c", "d" } });
    const svg = out.written();
    var xs: [4]f64 = undefined;
    var at: usize = 0;
    for (&xs) |*x| {
        at = std.mem.indexOfPos(u8, svg, at, "<g class=\"pt\" data-x=\"").? + "<g class=\"pt\" data-x=\"".len;
        x.* = try std.fmt.parseFloat(f64, svg[at..std.mem.indexOfScalarPos(u8, svg, at, '"').?]);
    }
    try testing.expectApproxEqAbs(xs[1] - xs[0], xs[2] - xs[1], 0.11);
    try testing.expectApproxEqAbs(xs[2] - xs[1], xs[3] - xs[2], 0.11);
}

test "value labels never overlap and the first, best and latest are always written: 30, 60 and 120 rounds 1% apart, at every width" {
    for ([_]usize{ 30, 60, 120 }) |n| for ([_]Shape{ .falling, .rising, .alternating, .flat_then_dip }) |shape| for (widths) |width| {
        var d = try draw(n, shape, width, erasOf(n));
        defer d.deinit();
        const a = d.arena.allocator();
        const vals = try drawn(a, d.svg, "trend-value");
        try expectApart(vals, "value labels");
        const values = try valuesOf(a, n, shape);
        var best: usize = 0;
        for (values, 0..) |v, i| if (v.? <= values[best].?) {
            best = i;
        };
        for ([_]usize{ 0, best, n - 1 }) |want| {
            const found = for (vals) |v| {
                if (v.at == want) break true;
            } else false;
            if (!found) {
                std.debug.print("{d} rounds, {t}, width {d}: round {d} is not written\n", .{ n, shape, width, want });
                return error.TestUnexpectedResult;
            }
        }
        // Nothing but the three.
        try testing.expect(vals.len <= 3);
    };
}

test "x labels never overlap; the first and the latest round are always labelled" {
    for ([_]usize{ 5, 30, 60, 120 }) |n| for (widths) |width| {
        var d = try draw(n, .falling, width, erasOf(n));
        defer d.deinit();
        const a = d.arena.allocator();
        const xs = try drawn(a, d.svg, "x-round");
        try expectApart(xs, "x labels");
        try testing.expectEqualStrings("0", xs[0].text);
        const last = (try roundsOf(a, n))[n - 1].short;
        try testing.expectEqualStrings(last, xs[xs.len - 1].text);
        // Thinned, never empty: at least the two ends and something between at every width.
        try testing.expect(xs.len >= @min(n, 3));
    };
}

test "eras: a shaded band each, their names clear of each other and inside the chart, the line broken at each era's start" {
    for ([_]usize{ 25, 120 }) |n| for (widths) |width| {
        var d = try draw(n, .falling, width, erasOf(n));
        defer d.deinit();
        const a = d.arena.allocator();
        const names = try drawn(a, d.svg, "era-name");
        try testing.expectEqual(@as(usize, 3), names.len);
        try expectApart(names, "era names");
        for (names) |nm| try testing.expect(nm.box.x0 >= 0 and nm.box.x1 <= width);
        // Every other band shaded, from the first.
        try testing.expectEqual(@as(usize, 2), std.mem.count(u8, d.svg, "<rect class=\"era\""));
        // The line: three pieces.
        const d_start = std.mem.indexOf(u8, d.svg, "class=\"trend-line\" d=\"").? + "class=\"trend-line\" d=\"".len;
        const path = d.svg[d_start..std.mem.indexOfScalarPos(u8, d.svg, d_start, '"').?];
        try testing.expectEqual(@as(usize, 2), std.mem.count(u8, path, " M"));
        // No era name over the plot: all of them above its top.
        const plot_at = std.mem.indexOf(u8, d.svg, "data-plot=\"").? + "data-plot=\"".len;
        const plot_top = try std.fmt.parseFloat(f64, d.svg[plot_at..std.mem.indexOfScalarPos(u8, d.svg, plot_at, ' ').?]);
        for (names) |nm| try testing.expect(nm.box.y1 <= plot_top);
    };
}

test "the plot reaches the chart's right edge: grid, bands and axis end at its width" {
    var d = try draw(30, .falling, 940, erasOf(30));
    defer d.deinit();
    try testing.expect(std.mem.indexOf(u8, d.svg, "<line class=\"axis\" x1=\"48.0\" x2=\"939.0\"") != null);
    const last_band = std.mem.lastIndexOf(u8, d.svg, "<rect class=\"era\"").?;
    const tag = d.svg[last_band..std.mem.indexOfScalarPos(u8, d.svg, last_band, '>').?];
    try testing.expectApproxEqAbs(@as(f64, 939), try attrOf(tag, " x=\"") + try attrOf(tag, " width=\""), 0.11);
}

test "every width at once: one drawing per width, each a class of its own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: Io.Writer.Allocating = .init(a);
    const titles: [20][]const u8 = @splat("t");
    try trendCharts(testing.allocator, &out.writer, try roundsOf(a, 20), .{ .aria = "t", .values = try valuesOf(a, 20, .falling), .titles = &titles, .eras = erasOf(20) });
    for (widths) |width| {
        const class = try std.fmt.allocPrint(a, "trend-w{d}\" viewBox=\"0 0 {d} {d}\"", .{ width, width, heightFor(width) });
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.written(), class));
    }
}

test "a dense series keeps a dot on each written point and a hit column and tooltip on every round" {
    var d = try draw(120, .falling, 380, erasOf(120));
    defer d.deinit();
    try testing.expectEqual(@as(usize, 120), std.mem.count(u8, d.svg, "<rect class=\"hit\""));
    try testing.expectEqual(@as(usize, 120), std.mem.count(u8, d.svg, "<title>"));
    // 2.6 units apart: only the written points are dotted.
    try testing.expectEqual(std.mem.count(u8, d.svg, "<text class=\"trend-value"), std.mem.count(u8, d.svg, "class=\"trend-dot"));
}

test "the scale: from 0 to 100% or the data's top, in whole steps" {
    try testing.expectEqual(Scale{ .top = 1.0, .step = 0.25 }, scaleOf(0.7));
    try testing.expectEqual(Scale{ .top = 1.0, .step = 0.25 }, scaleOf(1.0));
    try testing.expectEqual(Scale{ .top = 1.25, .step = 0.25 }, scaleOf(1.2));
    try testing.expectEqual(Scale{ .top = 2.0, .step = 0.5 }, scaleOf(1.7));
    try testing.expectEqual(Scale{ .top = 5.0, .step = 1.0 }, scaleOf(4.2));
    // A round that got slower reaches above 100%: the axis goes to its step.
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const points = [_]Point{ .{ .label = "Round 0" }, .{ .label = "Round 1" }, .{ .label = "Round 2" } };
    try trendChart(testing.allocator, &out.writer, &points, .{ .aria = "m", .values = &.{ 1.0, 1.16, null }, .titles = &.{ "a", "b", "" } });
    const svg = out.written();
    try testing.expect(std.mem.indexOf(u8, svg, ">125%</text>") != null);
    try testing.expect(std.mem.indexOf(u8, svg, ">116.0%</text>") != null);
    // A round with no figure has no dot, no label, no tooltip.
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "class=\"trend-dot"));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "<title>"));
}

test "a date reads as its days since 1970-01-01, and nothing else does" {
    try testing.expectEqual(@as(?i64, 20_432), dayOf("2025-12-10"));
    try testing.expectEqual(@as(?i64, 0), dayOf("1970-01-01"));
    try testing.expectEqual(@as(?i64, 59), dayOf("1970-03-01"));
    try testing.expectEqual(@as(?i64, null), dayOf("2026-13-01"));
    try testing.expectEqual(@as(?i64, null), dayOf("12/10/2026"));
}

test "a sparkline: two rounds or more, the latest dotted, no dashed step" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try sparkline(&out.writer, "dom.a time", &.{ 40, 44, 20 });
    const svg = out.written();
    try testing.expect(std.mem.startsWith(u8, svg, "<svg class=\"chart-svg spark\""));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, svg, "<line class=\"spark-line\""));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, svg, "<circle"));
    try testing.expect(std.mem.indexOf(u8, svg, "step-target") == null);
    try testing.expect(std.mem.indexOf(u8, svg, "hollow") == null);
    try testing.expect(std.mem.indexOf(u8, svg, "mark-line") == null);
    // One figure: nothing to draw.
    var none: Io.Writer.Allocating = .init(testing.allocator);
    defer none.deinit();
    try sparkline(&none.writer, "x", &.{ 40, null, null });
    try testing.expectEqual(@as(usize, 0), none.written().len);
    // A flat row still draws, mid-height.
    var flat: Io.Writer.Allocating = .init(testing.allocator);
    defer flat.deinit();
    try sparkline(&flat.writer, "x", &.{ 10, 10 });
    try testing.expect(std.mem.indexOf(u8, flat.written(), "<line class=\"spark-line") != null);
}

test "a sparkline's scale spans at least the noise band: a 1% move draws nearly flat, a halving the full height" {
    const rise = struct {
        /// The line's drop from its first point to its second, in units of the sparkline.
        fn f(values: []const ?f64) !f64 {
            var out: Io.Writer.Allocating = .init(testing.allocator);
            defer out.deinit();
            try sparkline(&out.writer, "x", values);
            const svg = out.written();
            const y1 = try attr(svg, "y1=\"");
            const y2 = try attr(svg, "y2=\"");
            return y2 - y1;
        }
        fn attr(svg: []const u8, name: []const u8) !f64 {
            const i = std.mem.indexOf(u8, svg, name).? + name.len;
            const j = std.mem.indexOfScalarPos(u8, svg, i, '"').?;
            return std.fmt.parseFloat(f64, svg[i..j]);
        }
    }.f;
    // 100 -> 101: under a tenth of the height (20 units of drawing).
    try testing.expect(@abs(try rise(&.{ 100, 101 })) < 2.0);
    // 40 -> 20: top to bottom.
    try testing.expectApproxEqAbs(@as(f64, sh - 2 * sp), try rise(&.{ 40, 20 }), 0.05);
}
