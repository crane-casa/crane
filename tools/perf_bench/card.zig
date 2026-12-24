//! /performance/'s social cards (og:image, twitter:image), 1200x630 each.
//! What stays the same from round to round is a picture drawn once from
//! card/source.html with headless Chrome (card/README.md); the numbers and
//! the bars are drawn onto it here. The positions below are that page's
//! constants: change them together. Same numbers, same bytes.
//!
//!   - The live page's (`renderBars`): its first two charts, wall time and
//!     memory, five bars each, on card/base-linux.png. Its glyphs are
//!     card/atlas-linux.png's: the site's sans, in the four cuts the numbers
//!     stand in, a word ("tests", "MB") as one glyph.
//!   - The archived macOS series' (`render`): Crane's time and memory as a
//!     percentage of each browser's, on card/base.png, from the WPT site's own
//!     digit atlas (tools/wpt_site/card.zig: the same glyphs, cuts and
//!     metrics, so the two cards cannot drift apart).

const std = @import("std");
const Allocator = std.mem.Allocator;
const wpt_card = @import("site_card");
const png = wpt_card.png;

pub const width = 1200;
pub const height = 630;

// ---------------------------------------------------------------------------
// The live page's card

/// One browser's bar: how long it is beside the others, and its number.
pub const Bar = struct { value: f64, text: []const u8 };

pub const Bars = struct {
    /// "26L".
    round: []const u8 = "",
    /// How many tests the wall time adds up: "333 tests".
    tests: []const u8 = "",
    /// Crane, Chrome, Firefox, Ladybird, Lightpanda, as base-linux.png names
    /// them; null for a browser without a figure, whose name is taken out.
    time: [5]?Bar = @splat(null),
    memory: [5]?Bar = @splat(null),
};

const base_linux_png = @embedFile("card/base-linux.png");
const atlas_linux_png = @embedFile("card/atlas-linux.png");

/// source.html's `CHART_X`: where the names of each chart begin; a chart's
/// bars begin `bar_dx` after it.
const chart_x = [2]u32{ 80, 630 };
const bar_dx = 134;
/// Its rows: `ROW_0`, `ROW`; a bar is `bar_height` of a row's 54 px.
const row_0 = 252;
const row_height = 54;
const bar_height = 40;
/// The longest bar of a chart, and the least one a value is shown by.
const longest_bar = 232.0;
const least_bar = 3.0;
/// How far the right corners of a bar are rounded.
const corner = 4.0;
const title_baseline = 114;
const chart_title_baseline = 222;
const right_edge = 1120.0;
/// Where the number of tests begins, after "Wall time" (source.html's `tests_x`).
const tests_x = 228.734375;
/// The line the bars stand on, a pixel and a half wide.
const line_top = 244;
const line_height = 272;

const crane_blue = [3]u8{ 0x2a, 0x78, 0xd6 };
const other_grey = [3]u8{ 0x92, 0x9a, 0xa3 };
const line_grey = [3]u8{ 0xb9, 0xbe, 0xc4 };

/// The atlas's glyphs, in its order (source.html `GLYPHS`): a word is one.
const glyphs = [_][]const u8{ "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ".", ",", "s", "L", "MB", "test", "tests", "Round" };
/// Its cells (source.html `cellWidth`, `CELL_H`, `ORIGIN`, `BASELINE`) and the
/// quarters of a pixel a glyph is drawn at (`PHASES`), a row each.
const cell_height = 40;
const cell_origin = 8;
const cell_baseline = 29;
const phases = 4;

fn cellWidth(glyph: usize) u32 {
    return if (glyphs[glyph].len == 1) 32 else 96;
}

fn cellLeft(glyph: usize) u32 {
    var x: u32 = 0;
    for (0..glyph) |g| x += cellWidth(g);
    return x;
}

/// One cut of the atlas: which one it is, and the advances Chrome measured
/// (source.html?linux-metrics).
const Cut = struct {
    index: u32,
    digit: f64,
    /// A point's and a comma's.
    point: f64,
    space: f64,
    s: f64,
    l: f64,
    mb: f64,
    @"test": f64,
    tests: f64,
    round: f64,
    color: [3]u8,

    fn advance(c: Cut, glyph: usize) f64 {
        return switch (glyph) {
            0...9 => c.digit,
            10, 11 => c.point,
            12 => c.s,
            13 => c.l,
            14 => c.mb,
            15 => c.@"test",
            16 => c.tests,
            17 => c.round,
            else => c.space,
        };
    }
};

/// Public Sans: Crane's own number (700, 25 px), another browser's (500, 25
/// px), the round (500, 24 px) and the number of tests (400, 22 px).
const ours_cut: Cut = .{ .index = 0, .digit = 17.5, .point = 7.5, .space = 5.640625, .s = 13.1875, .l = 14.453125, .mb = 40.0625, .@"test" = 47.875, .tests = 60.953125, .round = 76.234375, .color = ink };
const value_cut: Cut = .{ .index = 1, .digit = 17.5, .point = 7.5, .space = 5.953125, .s = 12.796875, .l = 14.4375, .mb = 39.21875, .@"test" = 46.203125, .tests = 58.9375, .round = 75.0625, .color = ink };
const round_cut: Cut = .{ .index = 2, .digit = 16.8125, .point = 7.203125, .space = 5.703125, .s = 12.28125, .l = 13.859375, .mb = 37.640625, .@"test" = 44.359375, .tests = 56.578125, .round = 72.046875, .color = ink_2 };
const note_cut: Cut = .{ .index = 3, .digit = 15.40625, .point = 6.609375, .space = 5.34375, .s = 11.140625, .l = 12.703125, .mb = 34.234375, .@"test" = 40.109375, .tests = 51.203125, .round = 65.65625, .color = ink_2 };

/// The glyphs of a text, one after another: an index into `glyphs`, or
/// `glyphs.len` for a space (and for a character the atlas does not have).
const Run = struct {
    rest: []const u8,

    fn next(r: *Run) ?usize {
        if (r.rest.len == 0) return null;
        // From the end: "tests" before "test", and a word before its letters.
        var g = glyphs.len;
        while (g > 0) {
            g -= 1;
            if (std.mem.startsWith(u8, r.rest, glyphs[g])) {
                r.rest = r.rest[glyphs[g].len..];
                return g;
            }
        }
        r.rest = r.rest[1..];
        return glyphs.len;
    }
};

fn measure(cut: Cut, text: []const u8) f64 {
    var r: Run = .{ .rest = text };
    var w: f64 = 0;
    while (r.next()) |g| w += cut.advance(g);
    return w;
}

/// Mixes `part` (0 to 1) of `color` into a pixel.
fn blend(p: *[3]u8, color: [3]u8, part: f64) void {
    for (p, color) |*c, want| c.* = @intFromFloat(@round(@as(f64, @floatFromInt(c.*)) * (1 - part) + @as(f64, @floatFromInt(want)) * part));
}

/// Sets `text` with its pen at `x`: each glyph from the quarter of a pixel
/// nearest to the pen, as a browser sets it.
fn draw(img: *png.Image, atlas: *const png.Image, cut: Cut, text: []const u8, x: f64, baseline: u32) void {
    var pen = x;
    var r: Run = .{ .rest = text };
    while (r.next()) |g| : (pen += cut.advance(g)) {
        if (g == glyphs.len) continue;
        const quarters: u32 = @intFromFloat(@round(pen * phases));
        const left = quarters / phases - cell_origin;
        const top = baseline - cell_baseline;
        const row = (cut.index * phases + quarters % phases) * cell_height;
        for (0..cell_height) |cy| for (0..cellWidth(g)) |cx| {
            const dark = 255 - atlas.at(@intCast(cellLeft(g) + cx), @intCast(row + cy))[0];
            const px: u32 = @intCast(left + cx);
            const py: u32 = @intCast(top + cy);
            if (dark > 0 and px < img.width and py < img.height) blend(img.at(px, py), cut.color, @as(f64, @floatFromInt(dark)) / 255);
        };
    }
}

/// Whether a bar of width `w` from (`x0`, `y0`) covers a point: its right
/// corners are source.html's quadratic curves.
fn covers(x0: f64, y0: f64, w: f64, x: f64, y: f64) bool {
    const right = x0 + w;
    if (x < x0 or x >= right) return false;
    const u = x - (right - corner);
    const edge = @min(y - y0, y0 + bar_height - y);
    if (edge < 0) return false;
    if (u <= 0 or edge >= corner) return true;
    const t = 1 - @sqrt(1 - u / corner);
    return edge >= corner * t * t;
}

fn fillBar(img: *png.Image, x0: u32, y0: u32, w: f64, color: [3]u8) void {
    const fx: f64 = @floatFromInt(x0);
    const fy: f64 = @floatFromInt(y0);
    const end: u32 = @intFromFloat(@ceil(fx + w));
    for (y0..y0 + bar_height) |y| for (x0..@min(end, img.width)) |x| {
        // As much of the colour as the bar covers of the pixel, by 64 points of it.
        var in: u32 = 0;
        for (0..8) |i| for (0..8) |j| {
            const px = @as(f64, @floatFromInt(x)) + (@as(f64, @floatFromInt(i)) + 0.5) / 8;
            const py = @as(f64, @floatFromInt(y)) + (@as(f64, @floatFromInt(j)) + 0.5) / 8;
            if (covers(fx, fy, w, px, py)) in += 1;
        };
        blend(img.at(@intCast(x), @intCast(y)), color, @as(f64, @floatFromInt(in)) / 64);
    };
}

/// The live page's card, as PNG bytes owned by the caller.
pub fn renderBars(gpa: Allocator, f: Bars) ![]u8 {
    var img = try png.decode(gpa, base_linux_png);
    defer img.deinit(gpa);
    var atlas = try png.decode(gpa, atlas_linux_png);
    defer atlas.deinit(gpa);

    const round = try std.fmt.allocPrint(gpa, "Round {s}", .{f.round});
    defer gpa.free(round);
    draw(&img, &atlas, round_cut, round, right_edge - measure(round_cut, round), title_baseline);
    draw(&img, &atlas, note_cut, f.tests, tests_x, chart_title_baseline);
    for (chart_x, [_][5]?Bar{ f.time, f.memory }) |left, bars| {
        var top: f64 = 0;
        for (bars) |b| if (b) |bar| {
            top = @max(top, bar.value);
        };
        const x0 = left + bar_dx;
        for (bars, 0..) |b, i| {
            const y: u32 = @intCast(row_0 + i * row_height);
            const bar = b orelse {
                blank(&img, left, y, x0 - 2, y + bar_height);
                continue;
            };
            const w = @max(least_bar, if (top > 0) bar.value / top * longest_bar else 0);
            fillBar(&img, x0, y, w, if (i == 0) crane_blue else other_grey);
            draw(&img, &atlas, if (i == 0) ours_cut else value_cut, bar.text, @as(f64, @floatFromInt(x0)) + w + 12, y + 30);
        }
        // The line the bars stand on, over their first half pixel.
        for (line_top..line_top + line_height) |y| {
            blend(img.at(x0 - 1, @intCast(y)), line_grey, 1);
            blend(img.at(x0, @intCast(y)), line_grey, 0.5);
        }
    }

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try png.encodeRgb(gpa, &out.writer, img.width, img.height, img.rgb);
    return out.toOwnedSlice();
}

// ---------------------------------------------------------------------------
// The archived series' card

pub const Figures = struct {
    round: u32 = 0,
    /// Chrome, Firefox, Safari, Lightpanda, Ladybird: Crane's percentage of
    /// each; null where there is no comparison.
    time: [5]?u64 = @splat(null),
    memory: [5]?u64 = @splat(null),
    /// The progress: Crane's time and memory in this round as a percentage of
    /// its first round's (report.zig `sinceFirst`); null in a first round,
    /// whose card then shows no progress line at all.
    since_time: ?u64 = null,
    since_memory: ?u64 = null,
    /// The number of workloads every browser ran, the set the figures above are
    /// computed over (report.zig `commonWorkloads`): "Geometric means over the N
    /// workloads every browser ran"; null blanks the whole line.
    common: ?u64 = null,
};

const base_png = @embedFile("card/base.png");

/// The right edges the numbers end at, one per browser column (each
/// column's "%" is in base.png just right of it), and the rows' baselines.
pub const column_right = [5]f64{ 358, 538, 718, 898, 1078 };
pub const time_baseline = 404;
pub const memory_baseline = 504;
/// The round number's pen and baseline, after base.png's "Round".
pub const round_x = 206;
pub const round_baseline = 178;
/// The progress line, on the round's baseline: "Since round 0:", then
/// "time" and "memory", each number right-aligned at its edge in the small
/// cut, with its "%" in base.png just right of it.
pub const since_time_right = 862;
pub const since_memory_right = 1078;
pub const since_baseline = round_baseline;
/// The progress line's whole box, blanked on a first round.
const since_box = [4]u32{ 455, 140, 1125, 190 };

/// The common-set line (audit I M3): its static words are in base.png, the count
/// is right-aligned at `common_right` on `common_baseline` in the small cut; the
/// box is blanked when there is no count.
pub const common_right = 440;
pub const common_baseline = 280;
const common_box = [4]u32{ 80, 246, 1120, 296 };

/// The box base.png's "%" (serif 40px, at right + 4) sits in, from its
/// column's right edge and its row's baseline.
const percent_width = 44;
const percent_height = 36;
const percent_descent = 8;

/// Paint a box with the paper colour.
fn blank(img: *png.Image, x0: u32, y0: u32, x1: u32, y1: u32) void {
    var y = y0;
    while (y < @min(y1, img.height)) : (y += 1) {
        var x = x0;
        while (x < @min(x1, img.width)) : (x += 1) img.at(x, y).* = .{ 0xff, 0xff, 0xff };
    }
}

const ink = [3]u8{ 0x20, 0x21, 0x24 };
const ink_2 = [3]u8{ 0x5a, 0x5e, 0x63 };

pub fn render(gpa: Allocator, f: Figures) ![]u8 {
    var img = try png.decode(gpa, base_png);
    defer img.deinit(gpa);
    var atlas = try png.decode(gpa, wpt_card.atlas_png);
    defer atlas.deinit(gpa);

    var buf: [24]u8 = undefined;
    const round_text = std.fmt.bufPrint(&buf, "{d}", .{f.round}) catch unreachable;
    _ = wpt_card.draw(&img, &atlas, wpt_card.small, round_text, round_x, round_baseline, ink_2);

    for (column_right, 0..) |right, i| {
        inline for (.{ .{ f.time[i], time_baseline }, .{ f.memory[i], memory_baseline } }) |cell| {
            if (cell[0]) |n| {
                const text = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
                const x = right - wpt_card.measure(wpt_card.of, text);
                _ = wpt_card.draw(&img, &atlas, wpt_card.of, text, x, cell[1], ink);
            } else {
                // No figure: the cell is blank, its "%" too.
                blank(&img, @intFromFloat(right), cell[1] - percent_height, @intFromFloat(right + percent_width), cell[1] + percent_descent);
            }
        }
    }

    if (f.since_time == null and f.since_memory == null) {
        blank(&img, since_box[0], since_box[1], since_box[2], since_box[3]);
    } else {
        for ([_]struct { ?u64, f64 }{ .{ f.since_time, since_time_right }, .{ f.since_memory, since_memory_right } }) |cell| {
            if (cell[0]) |n| {
                const text = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
                const x = cell[1] - wpt_card.measure(wpt_card.small, text);
                _ = wpt_card.draw(&img, &atlas, wpt_card.small, text, x, since_baseline, ink);
            } else blank(&img, @intFromFloat(cell[1]), since_baseline - percent_height, @intFromFloat(cell[1] + percent_width), since_baseline + percent_descent);
        }
    }

    if (f.common) |n| {
        const text = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
        const x = common_right - wpt_card.measure(wpt_card.small, text);
        _ = wpt_card.draw(&img, &atlas, wpt_card.small, text, x, common_baseline, ink);
    } else blank(&img, common_box[0], common_box[1], common_box[2], common_box[3]);

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try png.encodeRgb(gpa, &out.writer, img.width, img.height, img.rgb);
    return out.toOwnedSlice();
}

const testing = std.testing;

/// Dark pixels (any channel under 128) in a box.
fn darkIn(img: png.Image, x0: u32, y0: u32, x1: u32, y1: u32) usize {
    var n: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            if (img.at(x, y)[0] < 128) n += 1;
        }
    }
    return n;
}

test "the card: 1200x630, a number where each figure is, none where there is none" {
    const bytes = try render(testing.allocator, .{ .round = 3, .time = .{ 54, 61, null, 112, 48 }, .memory = .{ 23, 19, null, 88, 31 } });
    defer testing.allocator.free(bytes);
    var img = try png.decode(testing.allocator, bytes);
    defer img.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, width), img.width);
    try testing.expectEqual(@as(u32, height), img.height);

    const empty_bytes = try render(testing.allocator, .{});
    defer testing.allocator.free(empty_bytes);
    var empty = try png.decode(testing.allocator, empty_bytes);
    defer empty.deinit(testing.allocator);

    // Chrome's time cell has ink in the figures' card and less in the empty one.
    const cx0: u32 = @intFromFloat(column_right[0] - 100);
    const cx1: u32 = @intFromFloat(column_right[0]);
    try testing.expect(darkIn(img, cx0, time_baseline - 50, cx1, time_baseline + 5) > darkIn(empty, cx0, time_baseline - 50, cx1, time_baseline + 5) + 50);
    // Ladybird's memory cell (5th column) has ink and keeps its "%".
    const lx0: u32 = @intFromFloat(column_right[4] - 100);
    const lx1: u32 = @intFromFloat(column_right[4]);
    try testing.expect(darkIn(img, lx0, memory_baseline - 50, lx1, memory_baseline + 5) > darkIn(empty, lx0, memory_baseline - 50, lx1, memory_baseline + 5) + 50);
    // Safari has no figure: its cell is blank, "%" and all.
    const sx0: u32 = @intFromFloat(column_right[2] - 100);
    const sx1: u32 = @intFromFloat(column_right[2] + percent_width);
    try testing.expectEqual(@as(usize, 0), darkIn(img, sx0, memory_baseline - 50, sx1, memory_baseline + 5));
    // A cell with a figure keeps its "%".
    const px0: u32 = @intFromFloat(column_right[0]);
    try testing.expect(darkIn(img, px0, time_baseline - percent_height, px0 + percent_width, time_baseline + percent_descent) > 20);
    const lpx0: u32 = @intFromFloat(column_right[4]);
    try testing.expect(darkIn(img, lpx0, memory_baseline - percent_height, lpx0 + percent_width, memory_baseline + percent_descent) > 20);
    // Same figures, same bytes.
    const again = try render(testing.allocator, .{ .round = 3, .time = .{ 54, 61, null, 112, 48 }, .memory = .{ 23, 19, null, 88, 31 } });
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, bytes, again);
}

test "the card names the progress since the first round, and a first round's card has no progress line" {
    const with = try render(testing.allocator, .{ .round = 1, .time = .{ 510, 440, 505, 470, 290 }, .memory = .{ 40, 23, 84, 220, 65 }, .since_time = 71, .since_memory = 63 });
    defer testing.allocator.free(with);
    var img = try png.decode(testing.allocator, with);
    defer img.deinit(testing.allocator);
    const first = try render(testing.allocator, .{ .round = 0, .time = .{ 510, 440, 505, 470, 290 }, .memory = .{ 40, 23, 84, 220, 65 } });
    defer testing.allocator.free(first);
    var none = try png.decode(testing.allocator, first);
    defer none.deinit(testing.allocator);
    // Each progress number lands left of its edge, on the round's baseline.
    for ([_]f64{ since_time_right, since_memory_right }) |right| {
        const x0: u32 = @intFromFloat(right - 50);
        const x1: u32 = @intFromFloat(right);
        try testing.expect(darkIn(img, x0, since_baseline - 34, x1, since_baseline + 2) > 30);
    }
    // A first round: the whole line is blank, labels and all.
    try testing.expectEqual(@as(usize, 0), darkIn(none, since_box[0], since_box[1], since_box[2], since_box[3]));
    // One figure missing: its number and "%" blank, the other drawn.
    const half = try render(testing.allocator, .{ .round = 1, .since_time = 71 });
    defer testing.allocator.free(half);
    var h = try png.decode(testing.allocator, half);
    defer h.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), darkIn(h, since_memory_right - 50, since_baseline - 34, since_memory_right + percent_width, since_baseline + 2));
    try testing.expect(darkIn(h, since_time_right - 50, since_baseline - 34, since_time_right, since_baseline + 2) > 30);
}

/// Whether every pixel of a box is paper.
fn isBlank(img: png.Image, x0: u32, y0: u32, x1: u32, y1: u32) bool {
    for (y0..y1) |y| for (x0..x1) |x| for (img.at(@intCast(x), @intCast(y))) |c| if (c != 0xff) return false;
    return true;
}

test "the live card's glyphs: each one of the atlas has ink in every cut and quarter, a word is one glyph, and a space is an advance" {
    var atlas = try png.decode(testing.allocator, atlas_linux_png);
    defer atlas.deinit(testing.allocator);
    try testing.expectEqual(cellLeft(glyphs.len), atlas.width);
    try testing.expectEqual(@as(u32, 4 * phases * cell_height), atlas.height);
    for (0..4 * phases) |row| for (0..glyphs.len) |g| {
        const y: u32 = @intCast(row * cell_height);
        try testing.expect(darkIn(atlas, cellLeft(g), y, cellLeft(g) + cellWidth(g), y + cell_height) > 3);
    };
    var r: Run = .{ .rest = "1.0 tests" };
    for ([_]usize{ 1, 10, 0, glyphs.len, 16 }) |g| try testing.expectEqual(g, r.next().?);
    try testing.expectEqual(@as(?usize, null), r.next());
    try testing.expectApproxEqAbs(@as(f64, 17.5 * 3 + 7.5 + 5.640625 + 13.1875), measure(ours_cut, "4.14 s"), 1e-9);
}

test "the live card: a bar as long as its value beside the longest, its number after it, and nothing for a browser without a figure" {
    const f: Bars = .{
        .round = "26L",
        .tests = "333 tests",
        .time = .{ .{ .value = 4143, .text = "4.14 s" }, .{ .value = 7429, .text = "7.43 s" }, .{ .value = 6058, .text = "6.06 s" }, .{ .value = 16093, .text = "16.09 s" }, .{ .value = 10734, .text = "10.73 s" } },
        .memory = .{ .{ .value = 1, .text = "1 MB" }, .{ .value = 412e6, .text = "412 MB" }, .{ .value = 585e6, .text = "585 MB" }, null, .{ .value = 121e6, .text = "121 MB" } },
    };
    const bytes = try renderBars(testing.allocator, f);
    defer testing.allocator.free(bytes);
    var img = try png.decode(testing.allocator, bytes);
    defer img.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, width), img.width);
    try testing.expectEqual(@as(u32, height), img.height);
    const middle = row_0 + bar_height / 2;
    // Ladybird's is the longest; Crane's is 4143 / 16093 of it, 59.7 px: 59 whole ones and most of the next.
    const x = chart_x[0] + bar_dx;
    try testing.expectEqualSlices(u8, &other_grey, img.at(x + 231, middle + 3 * row_height));
    try testing.expectEqualSlices(u8, &crane_blue, img.at(x + 58, middle));
    const last = img.at(x + 59, middle)[0];
    try testing.expect(last > crane_blue[0] and last < 0x90);
    try testing.expectEqualSlices(u8, &.{ 0xff, 0xff, 0xff }, img.at(x + 60, middle));
    // A corner is round: its pixel is nearly paper, the one a radius below it whole.
    try testing.expect(img.at(x + 231, row_0 + 3 * row_height)[0] > 0xd0);
    try testing.expectEqualSlices(u8, &other_grey, img.at(x + 231, row_0 + 3 * row_height + 5));
    // The number stands 12 px after its bar, and nothing after it.
    try testing.expect(darkIn(img, x + 71, middle - 12, x + 71 + 80, middle + 12) > 100);
    try testing.expect(isBlank(img, x + 61, middle - 12, x + 71, middle + 12));
    // The least value has a bar of three pixels.
    try testing.expectEqualSlices(u8, &crane_blue, img.at(chart_x[1] + bar_dx + 1, middle));
    try testing.expectEqualSlices(u8, &.{ 0xff, 0xff, 0xff }, img.at(chart_x[1] + bar_dx + 4, middle));
    // No figure: neither name nor bar nor number.
    try testing.expect(isBlank(img, chart_x[1], row_0 + 3 * row_height, chart_x[1] + bar_dx - 1, row_0 + 3 * row_height + bar_height));
    try testing.expect(isBlank(img, chart_x[1] + bar_dx + 1, row_0 + 3 * row_height, 1120, row_0 + 3 * row_height + bar_height));
    // The round, right-aligned beside the title; the number of tests after "Wall time".
    try testing.expect(darkIn(img, 1000, title_baseline - 20, 1120, title_baseline + 1) > 100);
    try testing.expect(isBlank(img, 1121, title_baseline - 20, 1150, title_baseline + 1));
    try testing.expect(darkIn(img, 229, chart_title_baseline - 18, 340, chart_title_baseline + 1) > 60);
    // Same numbers, same bytes; no numbers, a card of its own.
    const again = try renderBars(testing.allocator, f);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, bytes, again);
    const none = try renderBars(testing.allocator, .{ .round = "26L" });
    defer testing.allocator.free(none);
    try testing.expect(!std.mem.eql(u8, bytes, none));
}

test "the card names the size of the common workload set, and blanks its line without one" {
    const with = try render(testing.allocator, .{ .round = 1, .common = 45 });
    defer testing.allocator.free(with);
    var img = try png.decode(testing.allocator, with);
    defer img.deinit(testing.allocator);
    const without = try render(testing.allocator, .{ .round = 1 });
    defer testing.allocator.free(without);
    var none = try png.decode(testing.allocator, without);
    defer none.deinit(testing.allocator);
    // The count lands left of its edge, on the line's baseline.
    try testing.expect(darkIn(img, common_right - 50, common_baseline - 34, common_right, common_baseline + 2) > 30);
    // No set: the whole line, words and all, is blank.
    try testing.expectEqual(@as(usize, 0), darkIn(none, common_box[0], common_box[1], common_box[2], common_box[3]));
    // The words are in base.png, so the line has ink beyond the count.
    try testing.expect(darkIn(img, common_box[0], common_box[1], common_right - 60, common_box[3]) > 100);
    // A wider count (three digits) still ends at the edge.
    const wide = try render(testing.allocator, .{ .round = 1, .common = 123 });
    defer testing.allocator.free(wide);
    var w3 = try png.decode(testing.allocator, wide);
    defer w3.deinit(testing.allocator);
    try testing.expect(darkIn(w3, common_right - 70, common_baseline - 34, common_right, common_baseline + 2) > darkIn(img, common_right - 70, common_baseline - 34, common_right, common_baseline + 2));
}
