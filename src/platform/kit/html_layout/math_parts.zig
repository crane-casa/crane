//! Where the parts of a formula stand, and what that makes of it (MathML Core 3.3 and 3.4, specs/w3c/mathml-core.md): the sums of each element's layout, with no box and no font in them.
//!
//! Everything is from the side that the lines begin at, and from the baseline: `Spot.raised` is over it. So one sum is that of the layout, and of its widths before that: of the narrowest boxes and of the
//! widest ("The min-content inline size (respectively max-content inline size) ... is calculated like the inline size of the math content").
//!
//! Where the text may be read in two ways it is read as Blink has it (core/layout/mathml at b04f4abb56c0, BSD-3-Clause, THIRD_PARTY_NOTICES.md).

const std = @import("std");
const platform = @import("platform");
const Lengths = @import("math_fonts.zig").Lengths;

const inf = std.math.inf(f64);

/// A box in a formula, by its margin box. Of two numbers one is over the baseline and one under it.
pub const Part = struct {
    width: f64 = 0,
    /// Its line-ascent and its line-descent, and those of what is drawn in it.
    line: [2]f64 = .{ 0, 0 },
    ink: [2]f64 = .{ 0, 0 },
    italic: f64 = 0,
    /// It is an embellished operator, and what its core operator is there.
    operator: ?Operator = null,

    pub const Operator = struct { lspace: f64, rspace: f64, largeop: bool, stretches_along: bool };

    fn largeItalic(self: *const Part) f64 {
        return if (self.operator) |own| (if (own.largeop) self.italic else 0) else 0;
    }

    fn smallItalic(self: *const Part) f64 {
        return if (self.operator) |own| (if (own.largeop) 0 else self.italic) else self.italic;
    }
};

pub const Spot = struct { along: f64 = 0, raised: f64 = 0 };

/// A line that a formula draws itself: its middle is `raised` over the baseline.
pub const Bar = struct { along: f64, raised: f64, width: f64, thickness: f64 };

/// What a math content box comes to (3.1.2, step 2.2).
pub const Extent = struct {
    width: f64 = 0,
    line: [2]f64 = .{ 0, 0 },
    ink: [2]f64 = .{ 0, 0 },
    italic: f64 = 0,
    bar: ?Bar = null,
    /// Where the root sign stands.
    sign: Spot = .{},

    fn ofLine(width: f64, line: [2]f64) Extent {
        return .{ .width = width, .line = line, .ink = line };
    }
};

/// How the children of an element are laid out: by its name, where it has as many of them as that asks for and each is what it is to be, and else as a row.
pub const Shape = enum { row, fraction, square_root, root, sub, super, sub_super, under, over, under_over, multiscripts };

/// What the element says and what its fonts do.
pub const Given = struct {
    lengths: *const Lengths,
    /// `math-style: compact`, `math-shift: compact`.
    is_compact: bool = false,
    is_cramped: bool = false,
    /// It is a `math`, or no embellished operator (3.3.1.2, step 1).
    adds_space: bool = true,
    /// Of an `mfrac`.
    line_thickness: f64 = 0,
    accent: bool = false,
    accent_under: bool = false,
    /// The root sign, as large as it is to be.
    sign: Part = .{},
    /// Where the prescripts of an `mmultiscripts` begin: the place of its `mprescripts` among its children.
    prescripts: usize = std.math.maxInt(usize),
};

/// `parts` as `shape` has them, and where each goes.
pub fn compose(shape: Shape, parts: []const Part, given: *const Given, spots: []Spot) Extent {
    return switch (shape) {
        .row => row(parts, given.adds_space, spots),
        .fraction => fraction(parts, given, spots),
        .square_root => square: {
            const base = row(parts, true, spots);
            const out = root(&.{ .width = base.width, .line = base.line, .ink = base.ink }, given);
            for (spots[0..parts.len]) |*spot| spot.along += given.sign.width;
            break :square out;
        },
        .root => degree(parts, given, spots),
        .sub, .super, .sub_super => scripts(shape, parts, given, spots),
        .under, .over, .under_over => limits(shape, parts, given, spots),
        .multiscripts => multiscripts(parts, given, spots),
    };
}

fn larger(a: [2]f64, b: [2]f64) [2]f64 {
    return .{ @max(a[0], b[0]), @max(a[1], b[1]) };
}

/// How far `line` goes over the baseline and under it where its own baseline is `raised`.
fn moved(line: [2]f64, raised: f64) [2]f64 {
    return .{ line[0] + raised, line[1] - raised };
}

/// 3.3.1.2.
fn row(parts: []const Part, adds_space: bool, spots: []Spot) Extent {
    var out: Extent = .{};
    // 2 and 3.
    var along: f64 = 0;
    var before: f64 = 0;
    // 4.
    for (parts, spots[0..parts.len], 0..) |*part, *spot, i| {
        // 4.1. "A child box is slanted if it is not an embellished operator and has nonzero italic correction."
        const is_slanted = part.italic != 0 and part.operator == null;
        if (!is_slanted) along += before;
        // 4.2.
        const operator = if (adds_space) part.operator else null;
        if (operator) |own| along += own.lspace;
        // 4.3.
        spot.* = .{ .along = along };
        out.line = if (i == 0) part.line else larger(out.line, part.line);
        out.ink = if (i == 0) part.ink else larger(out.ink, part.ink);
        // 4.4.
        along += part.width;
        // 4.5.
        before = if (is_slanted) part.italic else 0;
        // 4.6.
        if (operator) |own| along += own.rspace;
    }
    // 5.
    out.width = along + before;
    out.italic = before;
    return out;
}

/// 3.3.2.
fn fraction(parts: []const Part, given: *const Given, spots: []Spot) Extent {
    const above = &parts[0];
    const below = &parts[1];
    const lengths = given.lengths;
    const compact = given.is_compact;
    const width = @max(above.width, below.width);
    var up: f64 = undefined;
    var down: f64 = undefined;
    var least: [2]f64 = .{ -inf, 0 };
    var bar: ?Bar = null;
    if (given.line_thickness > 0) {
        // 3.3.2.1.
        const axis = lengths.of(.axisHeight);
        const half = given.line_thickness / 2;
        up = @max(lengths.of(if (compact) .fractionNumeratorShiftUp else .fractionNumeratorDisplayStyleShiftUp), axis + half + lengths.of(if (compact) .fractionNumeratorGapMin else .fractionNumDisplayStyleGapMin) + above.ink[1]);
        down = @max(lengths.of(if (compact) .fractionDenominatorShiftDown else .fractionDenominatorDisplayStyleShiftDown), half + lengths.of(if (compact) .fractionDenominatorGapMin else .fractionDenomDisplayStyleGapMin) + below.ink[0] - axis);
        least = .{ axis + half, @max(0, half - axis) };
        bar = .{ .along = 0, .raised = axis, .width = width, .thickness = given.line_thickness };
    } else {
        // 3.3.2.2.
        up = lengths.of(if (compact) .stackTopShiftUp else .stackTopDisplayStyleShiftUp);
        down = lengths.of(if (compact) .stackBottomShiftDown else .stackBottomDisplayStyleShiftDown);
        const gap = (down - below.ink[0]) + (up - above.ink[1]);
        const lack = lengths.of(if (compact) .stackGapMin else .stackDisplayStyleGapMin) - gap;
        if (lack > 0) {
            up += lack / 2;
            down += lack / 2;
        }
    }
    spots[0] = .{ .along = (width - above.width) / 2, .raised = up };
    spots[1] = .{ .along = (width - below.width) / 2, .raised = -down };
    var out: Extent = .ofLine(width, larger(least, larger(moved(above.line, up), moved(below.line, -down))));
    out.bar = bar;
    return out;
}

/// 3.3.3.2: `base` with the root sign before it and the bar over it.
fn root(base: *const Part, given: *const Given) Extent {
    const lengths = given.lengths;
    const rule = lengths.of(.radicalRuleThickness);
    const extra = lengths.of(.radicalExtraAscender);
    const gap = gapOf(given);
    const ascent = @max(base.line[0], base.ink[0] + gap + rule + extra);
    const descent = @max(base.line[1], given.sign.ink[0] + given.sign.ink[1] + extra - ascent);
    var out: Extent = .ofLine(given.sign.width + base.width, .{ ascent, descent });
    out.bar = .{ .along = given.sign.width, .raised = ascent - extra - rule / 2, .width = base.width, .thickness = rule };
    // "At block offset shifted away from the line-over edge of the overbar towards the line-under by a distance given by the ascent of the box metrics of the radical glyph."
    out.sign = .{ .raised = ascent - extra - given.sign.ink[0] };
    return out;
}

/// "The radical gap."
fn gapOf(given: *const Given) f64 {
    return given.lengths.of(if (given.is_compact) .radicalVerticalGap else .radicalDisplayStyleVerticalGap);
}

/// "The radical target size for the stretchy radical glyph" (3.3.3.1) over what is drawn `ink` high.
pub fn rootSize(ink: [2]f64, given: *const Given) f64 {
    return given.lengths.of(.radicalRuleThickness) + gapOf(given) + ink[0] + ink[1];
}

/// 3.3.3.3. (The offset of the base is said there without the kerning behind the index and the width of the sign; the width of the whole has both, and so has the figure.)
fn degree(parts: []const Part, given: *const Given, spots: []Spot) Extent {
    const index = &parts[1];
    const inner = root(&parts[0], given);
    const before = @max(0, given.lengths.of(.radicalKernBeforeDegree));
    const behind = @max(-index.width, given.lengths.of(.radicalKernAfterDegree));
    const at = before + index.width + behind;
    const height = inner.line[0] + inner.line[1];
    // "The alphabetic baseline of the index is shifted away from the line-under edge by a distance of RadicalDegreeBottomRaisePercent × the block size of B + the line-descent of the index's margin box."
    const raised = given.lengths.degreeRaise() * height + index.line[1] - inner.line[1];
    spots[0] = .{ .along = at + given.sign.width };
    spots[1] = .{ .along = before, .raised = raised };
    var out: Extent = .ofLine(at + inner.width, larger(inner.line, moved(index.line, raised)));
    out.bar = inner.bar;
    out.bar.?.along += at;
    out.sign = .{ .along = at, .raised = inner.sign.raised };
    return out;
}

const Shifts = struct {
    down: f64 = 0,
    up: f64 = 0,

    /// `SubShift` and `SuperShift` of one pair of scripts on `base` (3.4.1.2 to 3.4.1.4), of which one may be missing.
    fn of(base: *const Part, sub: ?*const Part, super: ?*const Part, given: *const Given) Shifts {
        const lengths = given.lengths;
        var out: Shifts = .{};
        if (sub) |own| out.down = @max(lengths.of(.subscriptShiftDown), own.ink[0] - lengths.of(.subscriptTopMax), lengths.of(.subscriptBaselineDropMin) + base.ink[1]);
        if (super) |own| out.up = @max(lengths.of(if (given.is_cramped) .superscriptShiftUpCramped else .superscriptShiftUp), lengths.of(.superscriptBottomMin) + own.ink[1], base.ink[0] - lengths.of(.superscriptBaselineDropMax));
        const low = sub orelse return out;
        const high = super orelse return out;
        // 3.4.1.4.
        const least = lengths.of(.subSuperscriptGapMin);
        var gap = (out.down - low.ink[0]) + (out.up - high.ink[1]);
        if (gap >= least) return out;
        // 1.
        const room = lengths.of(.superscriptBottomMaxWithSubscript) - (out.up - high.ink[1]);
        if (room > 0) {
            const more = @min(room, least - gap);
            out.up += more;
            gap += more;
        }
        // 2.
        out.down += @max(0, least - gap);
        return out;
    }
};

/// 3.4.1: a base with a subscript, a superscript, or both.
fn scripts(shape: Shape, parts: []const Part, given: *const Given, spots: []Spot) Extent {
    const base = &parts[0];
    const sub: ?usize = if (shape == .super) null else 1;
    const super: ?usize = if (shape == .sub) null else parts.len - 1;
    const shifts: Shifts = .of(base, if (sub) |i| &parts[i] else null, if (super) |i| &parts[i] else null, given);
    const space = given.lengths.of(.spaceAfterScript);
    var out: Extent = .{ .width = 0, .line = base.line, .ink = base.ink };
    spots[0] = .{};
    for ([_]?usize{ sub, super }, [_]f64{ base.width - base.largeItalic(), base.width + base.smallItalic() }, [_]f64{ -shifts.down, shifts.up }) |which, along, raised| {
        const i = which orelse continue;
        spots[i] = .{ .along = along, .raised = raised };
        out.width = @max(out.width, along + parts[i].width + space);
        out.line = larger(out.line, moved(parts[i].line, raised));
        out.ink = larger(out.ink, moved(parts[i].ink, raised));
    }
    return out;
}

/// 3.4.2: what is under a base and over it. (`UnderExtraAscender` is the name that the text has for `UnderExtraDescender` in two places, and `OverExtraDescender` for `OverExtraAscender`.)
fn limits(shape: Shape, parts: []const Part, given: *const Given, spots: []Spot) Extent {
    const lengths = given.lengths;
    const base = &parts[0];
    const under: ?usize = if (shape == .over) null else 1;
    const over: ?usize = if (shape == .under) null else parts.len - 1;
    const half_italic = base.largeItalic() / 2;
    const is_large = base.operator != null and base.operator.?.largeop;
    const is_stretched = base.operator != null and base.operator.?.stretches_along;
    // (Over and under a stretched base the text has the two gaps the other way round than the fonts that they are of: "StretchStackGapBelowMin" is to the top of what is below, OpenType says. So Chrome 159
    // has them, Firefox 161 and Safari 27.3, and WPT mathml/presentation-markup/scripts/underover-parameters-2.html.)
    var ends: [2]f64 = .{ -base.width / 2, base.width / 2 };
    var line = base.line;
    if (under) |i| {
        const own = &parts[i];
        const begins = -own.width / 2 - half_italic;
        ends = .{ @min(ends[0], begins), @max(ends[1], begins + own.width) };
        const shift, const extra = if (is_large)
            .{ @max(lengths.of(.lowerLimitBaselineDropMin), lengths.of(.lowerLimitGapMin) + own.line[0]), 0 }
        else if (is_stretched)
            .{ @max(lengths.of(.stretchStackBottomShiftDown), lengths.of(.stretchStackGapBelowMin) + own.line[0]), 0 }
        else
            // (The shift of a script is that of its baseline, below what is drawn of the base. In this case the text has the gap alone, which would put the script into the base; Chrome 159 adds the ascent.)
            .{ (if (given.accent_under) 0 else lengths.of(.underbarVerticalGap)) + own.line[0], lengths.of(.underbarExtraDescender) };
        const raised = -(base.ink[1] + shift);
        spots[i] = .{ .along = begins, .raised = raised };
        const its = moved(own.line, raised);
        line = larger(line, .{ its[0], its[1] + extra });
    }
    if (over) |i| {
        const own = &parts[i];
        // (3.4.2.3 to 3.4.2.5 would have the script's own "top accent attachment" over the middle, which MathML Core has as a feature at risk: it is that of the accent alone, whose middle it is in
        // the fonts, and never that of the slanted letter below it.)
        const begins = -own.width / 2 + half_italic;
        ends = .{ @min(ends[0], begins), @max(ends[1], begins + own.width) };
        const shift, const extra = if (is_large)
            .{ @max(lengths.of(.upperLimitBaselineRiseMin), lengths.of(.upperLimitGapMin) + own.line[1]), 0 }
        else if (is_stretched)
            .{ @max(lengths.of(.stretchStackTopShiftUp), lengths.of(.stretchStackGapAboveMin) + own.line[1]), 0 }
        else
            .{ (if (given.accent) @max(0, lengths.of(.accentBaseHeight) - base.line[0]) else lengths.of(.overbarVerticalGap)) + own.line[1], lengths.of(.overbarExtraAscender) };
        const raised = base.ink[0] + shift;
        spots[i] = .{ .along = begins, .raised = raised };
        const its = moved(own.line, raised);
        line = larger(line, .{ its[0] + extra, its[1] });
    }
    spots[0] = .{ .along = -base.width / 2 };
    for (spots[0..parts.len]) |*spot| spot.along -= ends[0];
    return .ofLine(ends[1] - ends[0], line);
}

/// 3.4.3.1. (`parts` has the `mprescripts` among them.)
fn multiscripts(parts: []const Part, given: *const Given, spots: []Spot) Extent {
    const base = &parts[0];
    const space = given.lengths.of(.spaceAfterScript);
    const end = @min(parts.len, given.prescripts);
    var shifts: Shifts = .{};
    var i: usize = 1;
    while (i < parts.len) : (i += 2) {
        if (i == end) i += 1;
        if (i >= parts.len) break;
        const own: Shifts = .of(base, &parts[i], &parts[i + 1], given);
        shifts = .{ .down = @max(shifts.down, own.down), .up = @max(shifts.up, own.up) };
    }
    var out: Extent = .{ .line = base.line, .ink = base.ink };
    var along: f64 = 0;
    // "Finally, the placement of the in-flow children", 2.
    i = end + 1;
    while (i < parts.len) : (i += 2) {
        along += space;
        const wide = @max(parts[i].width, parts[i + 1].width);
        for ([2]usize{ i, i + 1 }, [2]f64{ -shifts.down, shifts.up }) |which, raised| {
            spots[which] = .{ .along = along + wide - parts[which].width, .raised = raised };
            out.line = larger(out.line, moved(parts[which].line, raised));
            out.ink = larger(out.ink, moved(parts[which].ink, raised));
        }
        along += wide;
    }
    // 3.
    spots[0] = .{ .along = along };
    if (end < parts.len) {
        spots[end] = .{ .along = along };
        out.line = larger(out.line, parts[end].line);
    }
    along += base.width;
    out.width = along;
    // 4.
    i = 1;
    while (i < end) : (i += 2) {
        for ([2]usize{ i, i + 1 }, [2]f64{ -shifts.down, shifts.up }, [2]f64{ -base.largeItalic(), base.smallItalic() }) |which, raised, lean| {
            spots[which] = .{ .along = along + lean, .raised = raised };
            out.width = @max(out.width, along + lean + parts[which].width + space);
            out.line = larger(out.line, moved(parts[which].line, raised));
            out.ink = larger(out.ink, moved(parts[which].ink, raised));
        }
        along += @max(parts[i].width, parts[i + 1].width) + space;
    }
    return out;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

fn square(size: f64) Part {
    return .{ .width = size, .line = .{ 0.8 * size, 0.2 * size }, .ink = .{ 0.8 * size, 0.2 * size } };
}

test "the scripts of a base stand apart, and the ones before it end where it begins" {
    const lengths: Lengths = .{ .em = 24, .x_height = 10, .rule = 1, .sub = 4, .super = 6 };
    const given: Given = .{ .lengths = &lengths, .prescripts = 3 };
    const parts = [_]Part{ square(20), square(5), square(10), .{}, square(10), square(5) };
    var spots: [6]Spot = undefined;
    const out = compose(.multiscripts, &parts, &given, &spots);
    // 24 / 24 behind each pair.
    try testing.expectEqual(1 + 10 + 20 + 10 + 1, out.width);
    for (spots, [_]f64{ 11, 31, 31, 11, 1, 6 }) |spot, along| try testing.expectEqual(along, spot.along);
    // The one above stands over the one below by four times as much as a line is thick, at the least.
    try testing.expect((spots[2].raised - 2) - (spots[1].raised + 4) >= 4 - 1e-9);
    // One pair alone is as one of its own.
    var others: [3]Spot = undefined;
    const pair = compose(.sub_super, parts[0..3], &given, &others);
    const alone = compose(.multiscripts, parts[0..3], &.{ .lengths = &lengths }, spots[0..3]);
    try testing.expectEqual(pair, alone);
    try testing.expectEqualSlices(Spot, &others, spots[0..3]);
}

test "a fraction has its bar on the axis, and without one the two are apart as much as they are to be" {
    const lengths: Lengths = .{ .em = 20, .x_height = 10, .rule = 1 };
    const parts = [_]Part{ square(10), square(20) };
    var spots: [2]Spot = undefined;
    const out = compose(.fraction, &parts, &.{ .lengths = &lengths, .is_compact = true, .line_thickness = 2 }, &spots);
    try testing.expectEqual(20, out.width);
    try testing.expectEqual(Bar{ .along = 0, .raised = 5, .width = 20, .thickness = 2 }, out.bar.?);
    // 5 + 1 + 1 + 2 up; 1 + 1 + 16 - 5 down.
    try testing.expectEqual([2]Spot{ .{ .along = 5, .raised = 9 }, .{ .along = 0, .raised = -13 } }, spots);
    try testing.expectEqual([2]f64{ 17, 17 }, out.line);
    const stack = compose(.fraction, &parts, &.{ .lengths = &lengths, .is_compact = true }, &spots);
    try testing.expectEqual(null, stack.bar);
    try testing.expectEqual(3, (spots[0].raised - 2) - (spots[1].raised + 16));
}
