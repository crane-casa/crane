//! /performance/'s charts as inline SVG, drawn by the generator (the results-site rules: the
//! content is in the HTML and every number is in the HTML beside its chart; no script is needed,
//! and each point carries a native tooltip). The classes are the WPT site's chart classes
//! (site.css: .chart-svg, .grid, .axis, .hit) plus the page's own (report.zig `style`), so light
//! and dark both read.
//!
//! - `trendChart`: one measure of Crane over its measurement rounds, as a share of its first
//!   round (1.0 = the same), on a linear scale from 0: ONE line, each point labelled with its
//!   value, the first round's level (100%) drawn as the reference line. The user, 2026-11-07,
//!   on the chart it replaces (one line per browser on a log scale, with a CPU-target point and
//!   a dashed step): "this graph is confusing for tracking Crane's progress". A point is a
//!   measurement round, never a methodology control (report.zig `progress`).
//! - `sparkline`: one workload's figure over the same rounds, for a table row.

const std = @import("std");
const Io = std.Io;
const html = @import("site_html");
const W = *Io.Writer;
const Allocator = std.mem.Allocator;

/// One measurement round on the x axis: "Round 1", and under it the window's date and Crane's
/// commit.
pub const Point = struct {
    label: []const u8,
    /// The label where the whole one would collide with its neighbours: the round's number.
    short: []const u8 = "",
    date: []const u8 = "",
    commit: []const u8 = "",
};

pub const Trend = struct {
    aria: []const u8,
    values: []const ?f64,
    titles: []const []const u8,
    x_title: []const u8 = "Round",
    width: f64 = 760,
    eras: []const Era = &.{},
};

// TODO(chart1 red): the new API's names over the old drawing, so the new tests compile and fail.
pub const Era = struct { start: usize, name: []const u8 };
pub const widths = [_]f64{ 380, 480, 600, 760, 940, 1100 };
pub fn heightFor(width: f64) f64 {
    return @round(std.math.clamp(width * 0.3, 250, 320));
}
pub const x_char = 6.8;
pub const era_char = 6.2;
pub const value_ascent = 11.0;
pub const value_descent = 3.0;
pub const Box = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    pub fn overlaps(a: Box, b: Box, gap: f64) bool {
        return a.x0 < b.x1 + gap and b.x0 < a.x1 + gap and a.y0 < b.y1 + gap and b.y0 < a.y1 + gap;
    }
};
pub fn valueText(buf: []u8, v: f64) []const u8 {
    return std.fmt.bufPrint(buf, "{d:.0}%", .{v * 100}) catch unreachable;
}
pub fn trendCharts(gpa: Allocator, w: W, points: []const Point, t: Trend) !void {
    for (widths) |width| {
        var at = t;
        at.width = width;
        try trendChart(gpa, w, points, at);
    }
}

/// A change of method just before a point (docs/performance.md, "The Linux series": round 14L
/// follows round 14 on another host and another measure; and from the first round that timed the
/// crane in place of the retired console, a change of instrument, GitHub #549): a marker between
/// the point and the one before, labelled, and the line broken there - the two sides are joined
/// only through their common point, never by a segment that reads as a change.
pub const Break = struct {
    before: usize,
    label: []const u8,
};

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

/// Each date's place between the first and the last (0 to 1), for `Trend.x_at`: a date scale, so
/// that a week of daily points and five weekly rounds take the room their days took. All on one
/// day (or one point): evenly spaced instead. Null when a date does not read.
pub fn dateScale(arena: std.mem.Allocator, dates: []const []const u8) !?[]const f64 {
    const out = try arena.alloc(f64, dates.len);
    var first: i64 = std.math.maxInt(i64);
    var last: i64 = std.math.minInt(i64);
    for (dates) |d| {
        const day = dayOf(d) orelse return null;
        first = @min(first, day);
        last = @max(last, day);
    }
    for (dates, out, 0..) |d, *x, i| {
        if (last == first) {
            x.* = if (dates.len <= 1) 0 else @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(dates.len - 1));
        } else x.* = @as(f64, @floatFromInt(dayOf(d).? - first)) / @as(f64, @floatFromInt(last - first));
    }
    return out;
}

/// The height of one change of method's label line above a trend's plot.
const break_row = 12.0;

const pad = struct {
    const l = 42.0;
    const r = 10.0;
    const t = 24.0;
    /// Three lines of x label: the round, the date, the commit.
    const b = 60.0;
    /// The first and the last point sit this far inside the plot, so their labels fit.
    const inset = 40.0;
};

/// Below this many units between two points, an x label is the round alone (no date, no
/// commit: they would collide).
const full_label_spacing = 84.0;

/// The width of one character of an x label (.x-round: 12px, weight 600) and of a value label
/// (.trend-value: 12px, weight 600), in the chart's units, with room to breathe: what the
/// spacing rules below and their tests measure with.
const x_round_char = 7.4;
const value_char = 7.4;

/// The scale of a trend: from 0 to its top, 100% or the data's highest point, whichever is
/// higher, rounded up to a whole grid step - 25% up to 150%, 50% up to 300%, 100% beyond.
pub const Scale = struct { top: f64, step: f64 };

pub fn scaleOf(hi: f64) Scale {
    const h = @max(1.0, hi);
    const step: f64 = if (h <= 1.5) 0.25 else if (h <= 3.0) 0.5 else 1.0;
    // The epsilon keeps a top that is already a step (100%) from rounding up a step.
    return .{ .top = @ceil(h / step - 1e-9) * step, .step = step };
}

/// How many points apart two labels of `width` must be when neighbouring points are `spacing`
/// apart: 1 where each point's label fits.
fn strideFor(width: f64, spacing: f64) usize {
    if (spacing <= 0 or spacing >= width) return 1;
    return @intFromFloat(@ceil(width / spacing));
}

/// A share as a whole percentage ("81%", "0%"); a small one that is not whole keeps its decimal
/// ("12.5%").
fn writePercent(w: W, ratio: f64) !void {
    const pct = ratio * 100;
    if (ratio < 0.2 and @abs(pct - @round(pct)) > 1e-9) return w.print("{d:.1}%", .{pct});
    try w.print("{d}%", .{@as(u64, @intFromFloat(@round(pct)))});
}

pub fn trendChart(gpa: Allocator, w: W, points: []const Point, t: Trend) !void {
    _ = gpa;
    const breaks: []const Break = &.{};
    const x_at: ?[]const f64 = null;
    const height = heightFor(t.width);
    var hi: f64 = 0;
    for (t.values) |v| if (v) |x| {
        hi = @max(hi, x);
    };
    const s = scaleOf(hi);
    // Each change of method's label has a line of its own above the plot: the plot starts one
    // line lower for each beyond the first.
    const extra_rows: f64 = @floatFromInt(if (breaks.len > 1) breaks.len - 1 else 0);
    const top_pad = pad.t + break_row * extra_rows;
    const ih = height - top_pad - pad.b;
    const x0 = pad.l + pad.inset;
    const x1 = t.width - pad.r - pad.inset;
    const n = points.len;
    const even = if (n <= 1) x1 - x0 else (x1 - x0) / @as(f64, @floatFromInt(n - 1));
    const geo = struct {
        x0: f64,
        x1: f64,
        spacing: f64,
        n: usize,
        ih: f64,
        top: f64,
        t0: f64,
        at: ?[]const f64,
        fn x(g: @This(), i: usize) f64 {
            if (g.at) |at| return g.x0 + (g.x1 - g.x0) * at[i];
            if (g.n <= 1) return g.x0 + g.spacing / 2;
            return g.x0 + g.spacing * @as(f64, @floatFromInt(i));
        }
        fn y(g: @This(), v: f64) f64 {
            return g.t0 + g.ih * (1 - v / g.top);
        }
    }{ .x0 = x0, .x1 = x1, .spacing = even, .n = n, .ih = ih, .top = s.top, .t0 = top_pad, .at = if (x_at) |at| (if (at.len == n) at else null) else null };
    // On a date scale the labels' room is the closest two DISTINCT places' (two rounds of one
    // day share a place, and one label).
    const spacing = if (geo.at) |at| blk: {
        var closest: f64 = x1 - x0;
        for (1..n) |i| {
            const gap = (at[i] - at[i - 1]) * (x1 - x0);
            if (gap > 1e-9) closest = @min(closest, gap);
        }
        break :blk closest;
    } else even;

    try w.print("<svg class=\"chart-svg trend-svg\" viewBox=\"0 0 {d} {d}\" width=\"{d}\" height=\"{d}\" role=\"img\" aria-label=\"", .{ t.width, height, t.width, height });
    try html.text(w, t.aria);
    try w.writeAll("\">");
    // The grid, every step from 0 to the top, labelled; 0 is the axis, and 100% - the first
    // round's own level - the reference line.
    const steps: usize = @intFromFloat(@round(s.top / s.step));
    for (0..steps + 1) |k| {
        const v = s.step * @as(f64, @floatFromInt(k));
        const y = geo.y(v);
        const class = if (k == 0) "axis" else if (@abs(v - 1.0) < 1e-9) "ref" else "grid";
        try w.print("<line class=\"{s}\" x1=\"{d:.1}\" x2=\"{d:.1}\" y1=\"{d:.1}\" y2=\"{d:.1}\"/>", .{ class, pad.l, t.width - pad.r, y, y });
        try w.print("<text x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"end\">", .{ pad.l - 6, y + 4 });
        try writePercent(w, v);
        try w.writeAll("</text>");
    }
    // The x labels: the round; under it its date and Crane's commit, where they fit. Where the
    // whole label ("Round 6") would run into its neighbour, each point carries its short label
    // (the round's number) and the axis says once what the numbers are; where even those would
    // collide, every k-th round is labelled, counted back from the latest, which always is.
    const full = n <= 1 or spacing >= full_label_spacing;
    const base = top_pad + ih;
    var longest: usize = 0;
    var longest_short: usize = 0;
    for (points) |p| {
        longest = @max(longest, p.label.len);
        longest_short = @max(longest_short, if (p.short.len > 0) p.short.len else p.label.len);
    }
    const whole = n <= 1 or spacing >= @as(f64, @floatFromInt(longest)) * x_round_char;
    const x_stride = if (whole) 1 else strideFor(@as(f64, @floatFromInt(longest_short)) * x_round_char, spacing);
    if (!whole and t.x_title.len > 0) {
        try w.print("<text class=\"x-title\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"middle\">", .{ (x0 + x1) / 2, base + 32 });
        try html.text(w, t.x_title);
        try w.writeAll("</text>");
    }
    for (points, 0..) |p, i| {
        if ((n - 1 - i) % x_stride != 0) continue;
        // Two rounds in one place (14 and 14L, one day): the later one's label alone.
        if (i + 1 < n and @abs(geo.x(i + 1) - geo.x(i)) < 1e-9) continue;
        const x = geo.x(i);
        try w.print("<text class=\"x-round\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"middle\">", .{ x, base + 17 });
        try html.text(w, if (!whole and p.short.len > 0) p.short else p.label);
        try w.writeAll("</text>");
        if (!full) continue;
        if (p.date.len > 0) {
            try w.print("<text class=\"x-date\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"middle\">", .{ x, base + 32 });
            try html.text(w, p.date);
            try w.writeAll("</text>");
        }
        if (p.commit.len > 0) {
            try w.print("<text class=\"x-commit\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"middle\">", .{ x, base + 46 });
            try html.text(w, p.commit);
            try w.writeAll("</text>");
        }
    }
    // Each change of method: a marker between the two points, labelled at its top - the first
    // change's label on the top line, each later one's a line lower, nearer the plot.
    for (breaks, 0..) |b, k| if (b.before > 0 and b.before < n) {
        const bx = (geo.x(b.before - 1) + geo.x(b.before)) / 2;
        const label_y = pad.t - 12 + break_row * @as(f64, @floatFromInt(k));
        try w.print("<line class=\"break\" x1=\"{d:.1}\" x2=\"{d:.1}\" y1=\"{d:.1}\" y2=\"{d:.1}\"/>", .{ bx, bx, label_y + 4, base });
        try w.print("<text class=\"break-label\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"{s}\">", .{ bx, label_y, if (bx > t.width / 2) "end" else "start" });
        try html.text(w, b.label);
        try w.writeAll("</text>");
    };
    // ONE line through every round with a figure; a round without one breaks it, and so does a
    // change of method.
    try w.writeAll("<path class=\"trend-line\" d=\"");
    var pen = false;
    for (t.values, 0..) |v, i| {
        for (breaks) |b| if (i == b.before) {
            pen = false;
        };
        const x = v orelse {
            pen = false;
            continue;
        };
        try w.print("{s}{d:.1} {d:.1}", .{ if (pen) " L" else if (i == 0) "M" else " M", geo.x(i), geo.y(x) });
        pen = true;
    }
    try w.writeAll("\"/>");
    // Each round's dot, its value above it, and its tooltip. Every round keeps its dot and its
    // tooltip; the value is written above the first round, the latest, and every k-th counted
    // back from the latest, as many as fit side by side (every number is in the HTML beside
    // the chart: report.zig lists each round).
    const value_width = 4 * value_char; // "100%"
    const v_stride = if (n <= 1) 1 else strideFor(value_width, spacing);
    for (t.values, 0..) |v, i| {
        const x = v orelse continue;
        const cx = geo.x(i);
        const cy = geo.y(x);
        try w.print("<g><circle class=\"hit\" cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"10\"/><circle class=\"trend-dot\" cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"4.5\"/>", .{ cx, cy, cx, cy });
        const last = i == n - 1;
        const on_stride = (n - 1 - i) % v_stride == 0;
        // The first round's value is always written, so a strided one too close to it is not.
        const clear_of_first = last or @as(f64, @floatFromInt(i)) * spacing >= value_width;
        const shares_place = i + 1 < n and @abs(geo.x(i + 1) - cx) < 1e-9 and t.values[i + 1] != null;
        if (!shares_place and (i == 0 or (on_stride and clear_of_first))) {
            try w.print("<text class=\"trend-value\" x=\"{d:.1}\" y=\"{d:.1}\" text-anchor=\"middle\">", .{ cx, cy - 10 });
            try writePercent(w, x);
            try w.writeAll("</text>");
        }
        try w.writeAll("<title>");
        try html.text(w, t.titles[i]);
        try w.writeAll("</title></g>");
    }
    try w.writeAll("</svg>");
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
