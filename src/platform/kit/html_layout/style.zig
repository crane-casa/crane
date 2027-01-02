//! Computed values to used values (CSS 2 10.1-10.7; CSS Values 4 10.10;
//! CSS Sizing 3 3.1-3.3, 5): percentages against their basis, `auto` left
//! for the formatting context to resolve, box-sizing.

const std = @import("std");
const calculation = @import("calculation");
const Turn = @import("turn.zig").Turn;
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");

const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const LayoutGrid = platform.LayoutGrid;
const LayoutTracks = platform.LayoutTracks;
const LayoutPlacement = platform.LayoutPlacement;
const LayoutAnchors = platform.LayoutAnchors;

pub const top = 0;
pub const right = 1;
pub const bottom = 2;
pub const left = 3;

/// The used value against `basis` of a <length-percentage>, one of `style`'s, one
/// with a percentage in whole 64ths of a px (`platform.wholeLayoutSum`);
/// null for `auto`, `none` and the sizing keywords, and for a percentage whose
/// basis is indefinite (null).
pub fn resolve(style: *const LayoutStyle, length: LayoutLength, basis: ?f64) ?f64 {
    if (length.kind != .length) return null;
    if (!length.has_percent) return length.px;
    const b = basis orelse return null;
    if (length.step_count != 0) return platform.wholeLayoutSum(calculated(style, length, b), 0, 0);
    // (All of what it is in, and nothing beside: as large as that is, which its text may have made.)
    if (length.percent == 100 and length.px == 0) return b;
    return platform.wholeLayoutSum(length.px, length.percent, b);
}

/// `resolve` of a calculation. CSS Values 4 10.9.2 and 10.12: NaN is "censored
/// into a zero value", an infinite value is the nearest that a length has.
noinline fn calculated(style: *const LayoutStyle, length: LayoutLength, basis: f64) f64 {
    const value = calculation.evaluate(style.steps.?[length.first_step..][0..length.step_count], basis);
    return if (std.math.isNan(value)) 0 else bounded(value);
}

/// A length that the layout makes - a percentage's, one from a ratio, a line's
/// height - no longer than the longest there is (platform.max_layout_length): a
/// percentage of a percentage grows without an end, and infinity less infinity
/// is no number.
pub inline fn bounded(length: f64) f64 {
    return @min(@max(length, -platform.max_layout_length), platform.max_layout_length);
}

/// `resolve`, with `fallback` where it has no value.
pub fn resolveOr(style: *const LayoutStyle, length: LayoutLength, basis: ?f64, fallback: f64) f64 {
    return resolve(style, length, basis) orelse fallback;
}

/// How much room a size that is `fit-content` has: `there_is`, or what `fit-content()` says of that, percentages of `basis`, without the `extra` that `box-sizing` adds to it. `cyclic`: where
/// nothing says what a percentage is of, "we treat width as the initial value" (CSS Sizing 3 5.2.1).
pub fn roomToFit(style: *const LayoutStyle, length: LayoutLength, basis: ?f64, extra: f64, there_is: f64, cyclic: f64) f64 {
    if (!length.says_room) return there_is;
    var said = length;
    said.kind = .length;
    return @max(0, (resolve(style, said, basis) orelse return cyclic) - extra);
}

/// How wide `gap` is between two items or two columns: `basis` null, a percentage of it is one of 0 ("cyclic percentages resolve against zero", CSS Box Alignment 3 8.3), which leaves the
/// lengths beside it. `normal` is 0 here.
pub fn gapOf(style: *const LayoutStyle, gap: LayoutLength, basis: ?f64) f64 {
    return @max(0, resolve(style, gap, basis orelse 0) orelse 0);
}

/// Whether one of the sizes of a box of `style` is `stretch`: as large as makes the box's margin
/// box fill what it is in (CSS Sizing 3 4.2), which its layout says (block.zig `stretchedStyle`).
pub fn stretches(style: *const LayoutStyle) bool {
    return style.width.kind == .stretch or style.min_width.kind == .stretch or style.max_width.kind == .stretch or stretchesDown(style);
}

/// The same of its height.
pub fn stretchesDown(style: *const LayoutStyle) bool {
    return style.height.kind == .stretch or style.min_height.kind == .stretch or style.max_height.kind == .stretch;
}

/// Whether a size is `auto`, or a percentage of an indefinite basis, which
/// CSS 2 10.5 and 10.2 treat as auto.
pub fn isAuto(style: *const LayoutStyle, length: LayoutLength, basis: ?f64) bool {
    return resolve(style, length, basis) == null and length.kind != .min_content and length.kind != .max_content and length.kind != .fit_content and length.kind != .stretch;
}

/// `resolve` of a length where it is, which for most is what it says: a block asks
/// this eight times and more each time that it is laid out.
inline fn resolveAt(style: *const LayoutStyle, length: *const LayoutLength, basis: f64) f64 {
    if (length.kind == .length and !length.has_percent) return length.px;
    return resolveOr(style, length.*, basis, 0);
}

/// The used paddings: percentages of the containing block's width, even
/// vertically (CSS 2 8.4); never negative.
pub fn paddings(style: *const LayoutStyle, cb_width: f64) [4]f64 {
    var out: [4]f64 = undefined;
    for (&style.padding, &out) |*padding, *used| used.* = @max(0, resolveAt(style, padding, cb_width));
    return out;
}

/// Whether a margin or a padding of `style` is one in percent.
pub fn hasPercentSides(style: *const LayoutStyle) bool {
    for (style.margin, style.padding) |margin, padding| if (margin.has_percent or padding.has_percent) return true;
    return false;
}

/// The used margins, with `auto` as null (the formatting context decides).
pub fn margins(style: *const LayoutStyle, cb_width: f64) [4]?f64 {
    var out: [4]?f64 = undefined;
    for (&style.margin, &out) |*margin, *used| used.* = if (margin.kind == .auto) null else resolveAt(style, margin, cb_width);
    return out;
}

/// What `box-sizing` adds to a content size to make the size `width` and
/// `height` set: the paddings and borders of the axis for border-box.
pub fn sizingExtra(style: *const LayoutStyle, pad: [4]f64, border: [4]f64, horizontal: bool) f64 {
    if (style.box_sizing != .border_box) return 0;
    return if (horizontal) pad[left] + pad[right] + border[left] + border[right] else pad[top] + pad[bottom] + border[top] + border[bottom];
}

/// A content size from a `width`/`height`-like value, box-sizing applied
/// (never below 0); null when it is auto.
pub fn contentSize(style: *const LayoutStyle, value: LayoutLength, basis: ?f64, extra: f64) ?f64 {
    const used = resolve(style, value, basis) orelse return null;
    return @max(0, used - extra);
}

/// CSS 2 10.4 and 10.7: `value` clamped by min and max, two of `style`'s (max
/// first, then min wins), each a content size after box-sizing.
pub fn clamp(style: *const LayoutStyle, value: f64, min_value: LayoutLength, max_value: LayoutLength, basis: ?f64, extra: f64) f64 {
    var out = value;
    if (resolve(style, max_value, basis)) |max| out = @min(out, @max(0, max - extra));
    if (resolve(style, min_value, basis)) |min| out = @max(out, @max(0, min - extra));
    return out;
}

/// The used line height (CSS 2 10.8.1; CSS Inline 3 5.1): `normal` is the
/// font's own (text_metrics).
pub fn lineHeight(style: *const LayoutStyle, font: text_metrics.Font) f64 {
    return switch (style.line_height.kind) {
        .normal => font.normalLineHeight(),
        .number => bounded(style.line_height.value * style.font_size),
        .length => style.line_height.value,
    };
}

/// How much of `leading` - what a line is higher by than its letters, or lower - is
/// above them: "Half the leading is added above A and the other half below D" (CSS 2
/// 10.8.1; CSS Inline 3 5.3, the same). So in Gecko and WebKit; Blink cuts it down to
/// whole px (CalculateLeadingSpace).
pub fn leadingAbove(leading: f64) f64 {
    return leading / 2;
}

/// Whether the box's overflow makes it a scroll container (CSS Overflow 3
/// 3.1): hidden, scroll or auto on either axis.
pub fn isScrollContainer(style: *const LayoutStyle) bool {
    return scrolls(style.overflow_x) or scrolls(style.overflow_y);
}

pub fn scrolls(overflow: LayoutStyle.Overflow) bool {
    return overflow == .hidden or overflow == .scroll or overflow == .auto;
}

/// Whether size containment holds the width of a box, whatever is in it
/// (CSS Contain 3 3.1, 3.2): `inline_size` is of the axis that its lines run
/// along.
pub fn holdsWidth(style: *const LayoutStyle) bool {
    return style.size_containment == .size or style.size_containment == .inline_size and !Turn.of(style.writing_mode).crosses;
}

/// The same of its height.
pub fn holdsHeight(style: *const LayoutStyle) bool {
    return style.size_containment == .size or style.size_containment == .inline_size and Turn.of(style.writing_mode).crosses;
}

/// Whether two computed styles hold the same values, byte for byte over
/// their fields (a float's bits: 0 and -0 differ, as do two NaNs, which only
/// keeps two equal styles apart). An extern struct's padding is undefined,
/// so it never counts: the bytes that hold fields come from the type (`value_masks`).
/// Nor is where the steps of its calculations are, but the steps; so it is with its grid,
/// its place in one, and its pictures.
/// box_tree shares one LayoutStyle between the elements whose computed
/// values are equal ([ruling geo2-21]).
pub fn sameStyle(a: *const LayoutStyle, b: *const LayoutStyle) bool {
    // (All words, whichever differs first: most styles that are compared are equal, and to ask after each piece between
    // two paddings took more than twice as long.)
    const x: *const Words = @ptrCast(a);
    const y: *const Words = @ptrCast(b);
    var differ: Pair = @splat(0);
    inline for (0..value_masks.len / 2) |i| {
        const one: Pair = x[2 * i ..][0..2].*;
        const other: Pair = y[2 * i ..][0..2].*;
        differ |= (one ^ other) & comptime @as(Pair, value_masks[2 * i ..][0..2].*);
    }
    if (@reduce(.Or, differ) != 0) return false;
    if (value_masks.len % 2 != 0) if ((x[x.len - 1] ^ y[y.len - 1]) & value_masks[value_masks.len - 1] != 0) return false;
    if (a.grid != b.grid or a.placement != b.placement or a.anchors != b.anchors) {
        if (!sameGrid(a.grid, b.grid) or !samePlacement(a.placement, b.placement) or !sameAnchors(a.anchors, b.anchors)) return false;
    }
    if (a.picture_count != 0 and !samePictures(a, b)) return false;
    if (a.step_count == 0) return true;
    for (stepsOf(a), stepsOf(b)) |*step, *other| if (!sameStep(step, other)) return false;
    return true;
}

fn sameGrid(one: ?*const LayoutGrid, other: ?*const LayoutGrid) bool {
    const a = one orelse return other == null;
    const b = other orelse return false;
    if (a.area_columns != b.area_columns or a.area_rows != b.area_rows or a.area_count != b.area_count or a.by_columns != b.by_columns or a.dense != b.dense or
        a.lanes != b.lanes or a.fill_reverse != b.fill_reverse or a.track_reverse != b.track_reverse or a.packs != b.packs or !std.meta.eql(a.tolerance, b.tolerance)) return false;
    for ([_]*const LayoutTracks{ &a.columns, &a.rows }, [_]*const LayoutTracks{ &b.columns, &b.rows }) |x, y| {
        if (x.repeat_first != y.repeat_first or x.repeat_count != y.repeat_count or x.fits != y.fits or x.subgrid != y.subgrid or x.subgrid_lines != y.subgrid_lines) return false;
        if (!sameItems(x.explicit(), y.explicit()) or !sameItems(x.implicit(), y.implicit()) or !sameItems(x.lineNames(), y.lineNames())) return false;
    }
    return sameItems(a.areasOf(), b.areasOf());
}

fn samePlacement(one: ?*const LayoutPlacement, other: ?*const LayoutPlacement) bool {
    const a = one orelse return other == null;
    return std.meta.eql(a.*, (other orelse return false).*);
}

pub fn sameAnchors(one: ?*const LayoutAnchors, other: ?*const LayoutAnchors) bool {
    const a = one orelse return other == null;
    const b = other orelse return false;
    if (a.sight != b.sight) return false;
    return a.default == b.default and std.meta.eql(a.default_name, b.default_name) and sameItems(a.aroundOf(), b.aroundOf()) and std.meta.eql(a.area, b.area) and a.order == b.order and sameOptions(a.optionsOf(), b.optionsOf()) and a.implicit.id == b.implicit.id and
        sameItems(a.namesOf(), b.namesOf()) and sameItems(a.scopesOf(), b.scopesOf()) and sameItems(a.questionsOf(), b.questionsOf());
}

fn sameOptions(a: []const LayoutAnchors.Option, b: []const LayoutAnchors.Option) bool {
    if (a.len != b.len) return false;
    for (a, b) |*x, *y| {
        var same = x.*;
        same.style = y.style;
        if (!std.meta.eql(same, y.*)) return false;
        const one = x.style orelse if (y.style == null) continue else return false;
        // counted recursion: the style of an option has no options of its own.
        if (!sameStyle(one, y.style orelse return false)) return false;
    }
    return true;
}

/// A copy of `anchors`, all of it, for who keeps the style: `freeAnchors` lets it go.
pub fn copyAnchors(allocator: std.mem.Allocator, anchors: *const LayoutAnchors) std.mem.Allocator.Error!*const LayoutAnchors {
    const copy = try allocator.create(LayoutAnchors);
    copy.* = .{ .default = anchors.default, .default_name = anchors.default_name, .implicit = anchors.implicit, .area = anchors.area, .order = anchors.order, .sight = anchors.sight };
    errdefer freeAnchors(allocator, copy);
    if (anchors.name_count != 0) copy.names = (try allocator.dupe(LayoutAnchors.Name, anchors.namesOf())).ptr;
    copy.name_count = anchors.name_count;
    if (anchors.scope_count != 0) copy.scopes = (try allocator.dupe(LayoutAnchors.Name, anchors.scopesOf())).ptr;
    copy.scope_count = anchors.scope_count;
    if (anchors.question_count != 0) copy.questions = (try allocator.dupe(LayoutAnchors.Question, anchors.questionsOf())).ptr;
    copy.question_count = anchors.question_count;
    if (anchors.around_count != 0) copy.around = (try allocator.dupe(LayoutAnchors.Name, anchors.aroundOf())).ptr;
    copy.around_count = anchors.around_count;
    if (anchors.option_count == 0) return copy;
    const options = try allocator.dupe(LayoutAnchors.Option, anchors.optionsOf());
    for (options) |*option| option.style = null;
    copy.options = options.ptr;
    copy.option_count = anchors.option_count;
    for (options, anchors.optionsOf()) |*to, *from| if (from.style) |style| {
        to.style = try copyOptionStyle(allocator, style);
    };
    return copy;
}

/// The same of the style of an option: of what it says of the box, its lengths and its `anchors`.
fn copyOptionStyle(allocator: std.mem.Allocator, style: *const LayoutStyle) std.mem.Allocator.Error!*const LayoutStyle {
    const copy = try allocator.create(LayoutStyle);
    copy.* = style.*;
    copy.anchors = null;
    copy.step_count = 0;
    errdefer freeOptionStyle(allocator, copy);
    if (style.step_count != 0) {
        copy.steps = (try allocator.dupe(platform.LayoutStep, stepsOf(style))).ptr;
        copy.step_count = style.step_count;
    }
    // counted recursion: the style of an option has no options of its own.
    if (style.anchors) |anchors| copy.anchors = try copyAnchors(allocator, anchors);
    return copy;
}

fn freeOptionStyle(allocator: std.mem.Allocator, style: *const LayoutStyle) void {
    if (style.step_count != 0) allocator.free(stepsOf(style));
    if (style.anchors) |anchors| freeAnchors(allocator, anchors);
    allocator.destroy(style);
}

pub fn freeAnchors(allocator: std.mem.Allocator, anchors: *const LayoutAnchors) void {
    if (anchors.name_count != 0) allocator.free(anchors.namesOf());
    if (anchors.scope_count != 0) allocator.free(anchors.scopesOf());
    if (anchors.question_count != 0) allocator.free(anchors.questionsOf());
    if (anchors.around_count != 0) allocator.free(anchors.aroundOf());
    for (anchors.optionsOf()) |*option| if (option.style) |style| freeOptionStyle(allocator, style);
    if (anchors.option_count != 0) allocator.free(anchors.optionsOf());
    allocator.destroy(anchors);
}

fn sameItems(a: anytype, b: @TypeOf(a)) bool {
    if (a.len != b.len) return false;
    for (a, b) |*x, *y| if (!std.meta.eql(x.*, y.*)) return false;
    return true;
}

/// A copy of `grid`, all of it, for who keeps the style: `freeGrid` lets it go.
pub fn copyGrid(allocator: std.mem.Allocator, grid: *const LayoutGrid) std.mem.Allocator.Error!*const LayoutGrid {
    const copy = try allocator.create(LayoutGrid);
    copy.* = .{ .area_columns = grid.area_columns, .area_rows = grid.area_rows, .by_columns = grid.by_columns, .dense = grid.dense, .lanes = grid.lanes, .fill_reverse = grid.fill_reverse, .track_reverse = grid.track_reverse, .packs = grid.packs, .tolerance = grid.tolerance };
    errdefer freeGrid(allocator, copy);
    for ([_]*LayoutTracks{ &copy.columns, &copy.rows }, [_]*const LayoutTracks{ &grid.columns, &grid.rows }) |to, from| {
        to.repeat_first = from.repeat_first;
        to.repeat_count = from.repeat_count;
        to.fits = from.fits;
        to.subgrid = from.subgrid;
        to.subgrid_lines = from.subgrid_lines;
        if (from.track_count != 0) {
            to.tracks = (try allocator.dupe(platform.LayoutTrack, from.explicit())).ptr;
            to.track_count = from.track_count;
        }
        if (from.automatic_count != 0) {
            to.automatic = (try allocator.dupe(platform.LayoutTrack, from.implicit())).ptr;
            to.automatic_count = from.automatic_count;
        }
        if (from.name_count != 0) {
            to.names = (try allocator.dupe(platform.LayoutLineName, from.lineNames())).ptr;
            to.name_count = from.name_count;
        }
    }
    if (grid.area_count != 0) {
        copy.areas = (try allocator.dupe(LayoutGrid.Area, grid.areasOf())).ptr;
        copy.area_count = grid.area_count;
    }
    return copy;
}

pub fn freeGrid(allocator: std.mem.Allocator, grid: *const LayoutGrid) void {
    for ([_]*const LayoutTracks{ &grid.columns, &grid.rows }) |tracks| {
        if (tracks.track_count != 0) allocator.free(tracks.explicit());
        if (tracks.automatic_count != 0) allocator.free(tracks.implicit());
        if (tracks.name_count != 0) allocator.free(tracks.lineNames());
    }
    if (grid.area_count != 0) allocator.free(grid.areasOf());
    allocator.destroy(grid);
}

/// Whether a line of text is as wide in the two: their font and what is added to
/// its advances, and the letters that it is written in.
pub fn sameText(a: *const LayoutStyle, b: *const LayoutStyle) bool {
    return a.font_size == b.font_size and a.font_weight == b.font_weight and a.font_generic == b.font_generic and
        std.mem.eql(u8, a.family(), b.family()) and a.letter_spacing == b.letter_spacing and a.word_spacing == b.word_spacing and
        a.text_transform == b.text_transform and a.font_size_adjust == b.font_size_adjust and a.font_size_adjust_by == b.font_size_adjust_by and a.fonts == b.fonts and a.letters == b.letters and a.capitals == b.capitals and a.emojis == b.emojis and
        a.without_kerning == b.without_kerning;
}

/// Bit by bit, as the rest: a NaN is itself.
fn sameStep(a: *const calculation.Step, b: *const calculation.Step) bool {
    return a.kind == b.kind and a.function == b.function and std.meta.eql(a.options, b.options) and a.count == b.count and
        @as(u64, @bitCast(a.px)) == @as(u64, @bitCast(b.px)) and @as(u64, @bitCast(a.percent)) == @as(u64, @bitCast(b.percent));
}

/// The steps of all calculations of `style`.
pub fn stepsOf(style: *const LayoutStyle) []const calculation.Step {
    return if (style.step_count == 0) &.{} else style.steps.?[0..style.step_count];
}

/// The pictures among what is written in a pseudo-element of `style` (LayoutStyle.pictures).
pub fn picturesOf(style: *const LayoutStyle) []const platform.LayoutPicture {
    return if (style.picture_count == 0) &.{} else style.pictures.?[0..style.picture_count];
}

pub fn samePictures(a: *const LayoutStyle, b: *const LayoutStyle) bool {
    return sameItems(picturesOf(a), picturesOf(b));
}

/// The first value that tells two styles apart, for the message of a check that
/// found them so.
pub fn firstDifference(a: *const LayoutStyle, b: *const LayoutStyle) []const u8 {
    inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| {
        // (As `sameStyle` compares them: a number that is none is the same as itself.)
        var other = a.*;
        @field(other, name) = @field(b, name);
        if (!sameStyle(a, &other)) return name;
    }
    return "nothing";
}

/// A hash of the values `sameStyle` compares: equal styles hash alike. Each two words of the
/// style, without its padding, are multiplied with one another, each changed by a number of its
/// place first, and the products are added up: a style is a thousand bytes, most of them zero, and
/// a hash of all of its bytes that carries each piece into the next one takes three times as long.
pub fn hashStyle(style: *const LayoutStyle) u64 {
    const words: *const Words = @ptrCast(style);
    var sum: u64 = 0;
    inline for (0..value_masks.len / 2) |i| {
        const one = (words[2 * i] & value_masks[2 * i]) ^ comptime numberOf(2 * i);
        const other = (words[2 * i + 1] & value_masks[2 * i + 1]) ^ comptime numberOf(2 * i + 1);
        const product = @as(u128, one) * other;
        sum +%= @as(u64, @truncate(product)) ^ @as(u64, @truncate(product >> 64));
    }
    if (value_masks.len % 2 != 0) sum +%= numberOf(words[words.len - 1] & value_masks[value_masks.len - 1]);
    const values = numberOf(sum);
    if (style.step_count == 0 and style.grid == null and style.placement == null and style.anchors == null and style.picture_count == 0) return values;
    var hasher = std.hash.Wyhash.init(values);
    if (style.grid) |grid| {
        std.hash.autoHash(&hasher, .{ grid.area_columns, grid.area_rows, grid.by_columns, grid.dense, grid.lanes, grid.fill_reverse, grid.track_reverse, grid.packs, grid.tolerance.kind, @as(u64, @bitCast(grid.tolerance.px)), @as(u64, @bitCast(grid.tolerance.percent)) });
        for ([_]*const LayoutTracks{ &grid.columns, &grid.rows }) |tracks| {
            std.hash.autoHash(&hasher, .{ tracks.repeat_first, tracks.repeat_count, tracks.fits, tracks.subgrid, tracks.subgrid_lines, tracks.track_count, tracks.automatic_count });
            for ([_][]const platform.LayoutTrack{ tracks.explicit(), tracks.implicit() }) |list| for (list) |*track| {
                std.hash.autoHash(&hasher, .{ track.kind, @as(u64, @bitCast(track.flex)) });
                for ([_]*const LayoutLength{ &track.min, &track.max }) |length| std.hash.autoHash(&hasher, .{ length.kind, length.first_step, length.step_count, @as(u64, @bitCast(length.px)), @as(u64, @bitCast(length.percent)) });
            };
            for (tracks.lineNames()) |name| std.hash.autoHash(&hasher, .{ name.name, name.line, name.repeated });
        }
        for (grid.areasOf()) |area| std.hash.autoHash(&hasher, .{ area.start_name, area.first_column, area.last_column, area.first_row, area.last_row });
    }
    if (style.placement) |placement| for ([_]*const LayoutPlacement.Line{ &placement.row_start, &placement.row_end, &placement.column_start, &placement.column_end }) |line| {
        std.hash.autoHash(&hasher, .{ line.kind, line.count, line.name });
    };
    if (style.anchors) |anchors| {
        std.hash.autoHash(&hasher, .{ anchors.default, anchors.default_name.name, anchors.default_name.tree, anchors.implicit.id, anchors.order, @as(u8, @bitCast(anchors.sight)) });
        hashArea(&hasher, &anchors.area);
        for (anchors.optionsOf()) |*option| {
            hashArea(&hasher, &option.area);
            // counted recursion: the style of an option has no options of its own.
            std.hash.autoHash(&hasher, .{ option.is_none, if (option.style) |its| hashStyle(its) else 0 });
            for (option.tactics[0..option.tactic_count]) |tactic| std.hash.autoHash(&hasher, tactic);
        }
        // (With how many there are of each: a name of its own is no scope, nor one of those around it.)
        std.hash.autoHash(&hasher, .{ anchors.name_count, anchors.scope_count, anchors.around_count });
        for ([_][]const LayoutAnchors.Name{ anchors.namesOf(), anchors.scopesOf(), anchors.aroundOf() }) |names| for (names) |name| std.hash.autoHash(&hasher, .{ name.name, name.tree });
        for (anchors.questionsOf()) |*question| std.hash.autoHash(&hasher, .{ question.name.name, question.name.tree, question.what, @as(u64, @bitCast(question.part)) });
    }
    for (picturesOf(style)) |*picture| {
        const size = &picture.size;
        std.hash.autoHash(&hasher, .{ picture.at, size.has_width, size.has_height, @as(u64, @bitCast(size.width)), @as(u64, @bitCast(size.height)), @as(u64, @bitCast(size.ratio)) });
    }
    for (stepsOf(style)) |*step| {
        std.hash.autoHash(&hasher, .{ step.kind, step.function, step.options.rounding, step.options.degrees, step.options.no_clamp, step.count });
        hasher.update(std.mem.asBytes(&step.px));
        hasher.update(std.mem.asBytes(&step.percent));
    }
    return hasher.final();
}

fn hashArea(hasher: *std.hash.Wyhash, area: *const LayoutAnchors.Area) void {
    for ([_]*const LayoutAnchors.Area.Part{ &area.first, &area.second }) |part| std.hash.autoHash(hasher, .{ area.is_said, part.axis, part.low, part.high, part.from });
}

const ByteRange = struct { start: usize, end: usize };

/// LayoutStyle's bytes that hold fields, in order, the touching ones
/// merged: everything but its padding, and `steps`, `grid`, `placement` and `pictures`,
/// each a place and no value. (`fonts` is both: other fonts are at another place, and those
/// that a style keeps stay where they are.)
const value_ranges = ranges: {
    @setEvalBranchQuota(100_000);
    var found: [512]ByteRange = undefined;
    var count: usize = 0;
    addRanges(LayoutStyle, 0, &found, &count);
    var merged: [512]ByteRange = undefined;
    var kept: usize = 0;
    for (found[0..count]) |r| {
        if (kept > 0 and merged[kept - 1].end == r.start) {
            merged[kept - 1].end = r.end;
        } else {
            merged[kept] = r;
            kept += 1;
        }
    }
    const final = merged[0..kept].*;
    break :ranges final;
};

/// A LayoutStyle in words, two of which are taken at a time, and a last one where they are odd.
const Words = [@divExact(@sizeOf(LayoutStyle), @sizeOf(u64))]u64;
const Pair = @Vector(2, u64);

/// The bits of each word that are of `value_ranges`.
const value_masks: Words = masks: {
    @setEvalBranchQuota(100_000);
    var bytes: [@sizeOf(LayoutStyle)]u8 = @splat(0);
    for (value_ranges) |r| for (bytes[r.start..r.end]) |*byte| {
        byte.* = 0xFF;
    };
    break :masks @bitCast(bytes);
};

/// Another number for each `n`, with bits all over it (Steele, Lea and Flood, "Fast Splittable Pseudorandom Number Generators", 2014).
fn numberOf(n: u64) u64 {
    var x = (n +% 1) *% 0x9E3779B97F4A7C15;
    x = (x ^ (x >> 30)) *% 0xBF58476D1CE4E5B9;
    x = (x ^ (x >> 27)) *% 0x94D049BB133111EB;
    return x ^ (x >> 31);
}

/// Whether an optional field of a LayoutStyle, the address of something, is a value itself: whoever adds one says it here.
fn isValue(comptime name: []const u8) bool {
    for ([_][]const u8{ "steps", "grid", "placement", "anchors", "pictures" }) |place| if (std.mem.eql(u8, name, place)) return false;
    if (std.mem.eql(u8, name, "fonts")) return true;
    @compileError("LayoutStyle." ++ name ++ ": are two styles the same where it is at another place? (style.zig sameStyle, hashStyle)");
}

fn addRanges(comptime T: type, comptime base: usize, comptime found: *[512]ByteRange, comptime count: *usize) void {
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            inline for (info.field_names) |name| {
                if (T == LayoutStyle and @typeInfo(@FieldType(T, name)) == .optional and !isValue(name)) continue;
                addRanges(@FieldType(T, name), base + @offsetOf(T, name), found, count);
            }
        },
        .array => |info| {
            if (@typeInfo(info.child) == .@"struct") {
                inline for (0..info.len) |i| addRanges(info.child, base + i * @sizeOf(info.child), found, count);
            } else {
                found[count.*] = .{ .start = base, .end = base + @sizeOf(T) };
                count.* += 1;
            }
        },
        else => {
            found[count.*] = .{ .start = base, .end = base + @sizeOf(T) };
            count.* += 1;
        },
    }
}

const testing = std.testing;

/// A style with no calculation.
const none: LayoutStyle = .{};

test "a percentage resolves against its basis; against none it is auto" {
    try testing.expectEqual(@as(?f64, 50), resolve(&none, LayoutLength.percentage(25), 200));
    try testing.expectEqual(@as(?f64, null), resolve(&none, LayoutLength.percentage(25), null));
    try testing.expectEqual(@as(?f64, 30), resolve(&none, .{ .kind = .length, .has_percent = true, .px = 10, .percent = 10 }, 200));
    try testing.expectEqual(@as(?f64, null), resolve(&none, .{}, 200));
    try testing.expect(isAuto(&none, LayoutLength.percentage(50), null));
    try testing.expect(!isAuto(&none, LayoutLength.fixed(0), null));
}

test "a percentage is no longer than the longest length" {
    try testing.expectEqual(@as(?f64, platform.max_layout_length), resolve(&none, LayoutLength.percentage(platform.max_layout_length), platform.max_layout_length));
    try testing.expectEqual(@as(?f64, -platform.max_layout_length), resolve(&none, LayoutLength.percentage(-1000), platform.max_layout_length));
}

test "min wins over max, each after box-sizing" {
    try testing.expectEqual(@as(f64, 100), clamp(&none, 150, LayoutLength.fixed(100), LayoutLength.fixed(80), 0, 0));
    try testing.expectEqual(@as(f64, 70), clamp(&none, 150, .{}, LayoutLength.fixed(80), 0, 10));
}

test "equal computed values are the same style whatever their padding bytes; any field's value tells two apart" {
    var a: LayoutStyle = .{};
    a.width = LayoutLength.fixed(10);
    var b = a;
    // A LayoutLength's says_room is followed by padding before its first_step: flip
    // that byte.
    const padding = @offsetOf(LayoutStyle, "width") + @offsetOf(LayoutLength, "says_room") + @sizeOf(bool);
    try testing.expect(padding < @offsetOf(LayoutStyle, "width") + @offsetOf(LayoutLength, "first_step"));
    std.mem.asBytes(&b)[padding] ^= 0xFF;
    try testing.expect(sameStyle(&a, &b));
    try testing.expectEqual(hashStyle(&a), hashStyle(&b));
    b.width = LayoutLength.fixed(11);
    try testing.expect(!sameStyle(&a, &b));
    var c = a;
    c.font_family[c.font_family.len - 1] = 'x';
    try testing.expect(!sameStyle(&a, &c));
    var d = a;
    d.picker_open = true;
    try testing.expect(!sameStyle(&a, &d));
    // Other fonts of the page's own are another style, though all else is as it was: a layout keeps the ones that it has, so no others are at their place.
    var fonts: [2]platform.LayoutFonts = undefined;
    var e = a;
    e.fonts = &fonts[0];
    var f = e;
    try testing.expect(sameStyle(&e, &f) and !sameStyle(&a, &e));
    f.fonts = &fonts[1];
    try testing.expect(!sameStyle(&e, &f));
}

test "each byte of a value tells two styles apart, and gives another hash; a byte between two of them does neither" {
    const plain: LayoutStyle = .{};
    var hashes: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer hashes.deinit(testing.allocator);
    try hashes.put(testing.allocator, hashStyle(&plain), {});
    var is_value: [@sizeOf(LayoutStyle)]bool = @splat(false);
    for (value_ranges) |r| @memset(is_value[r.start..r.end], true);
    var values: usize = 0;
    for (is_value, 0..) |of_value, at| {
        // (The places of the steps and the pictures are asked with their numbers alone, those of the grid, of the place in one and of the anchors where they are read.)
        var other = plain;
        std.mem.asBytes(&other)[at] ^= 0x40;
        if (at / @sizeOf(usize) == @offsetOf(LayoutStyle, "grid") / @sizeOf(usize) or at / @sizeOf(usize) == @offsetOf(LayoutStyle, "placement") / @sizeOf(usize) or at / @sizeOf(usize) == @offsetOf(LayoutStyle, "anchors") / @sizeOf(usize)) continue;
        if (at / 2 == @offsetOf(LayoutStyle, "step_count") / 2 or at / 2 == @offsetOf(LayoutStyle, "picture_count") / 2) continue;
        errdefer std.debug.print("byte {d}\n", .{at});
        try testing.expectEqual(!of_value, sameStyle(&plain, &other));
        if (!of_value) {
            try testing.expectEqual(hashStyle(&plain), hashStyle(&other));
        } else {
            values += 1;
            // (As one number of 32 bits too, which a table takes of it.)
            try testing.expect(@as(u32, @truncate(hashStyle(&plain))) != @as(u32, @truncate(hashStyle(&other))));
            try testing.expect(!(try hashes.getOrPut(testing.allocator, hashStyle(&other))).found_existing);
        }
    }
    try testing.expect(values > 800);
}

test "a calculation is worked out against its basis, and no number is 0" {
    const steps = [_]calculation.Step{
        // An unused one before it: min(100%, 300px) is the second.
        .{ .px = 7 },
        .{ .percent = 100 },
        .{ .px = 300 },
        .{ .kind = .min },
        .{ .px = std.math.nan(f64) },
        .{ .percent = 100 },
        .{ .kind = .add },
    };
    const style: LayoutStyle = .{ .steps = &steps, .step_count = steps.len };
    const least: LayoutLength = .{ .kind = .length, .has_percent = true, .first_step = 1, .step_count = 3 };
    try testing.expectEqual(@as(?f64, 300), resolve(&style, least, 740));
    try testing.expectEqual(@as(?f64, 200), resolve(&style, least, 200));
    try testing.expectEqual(@as(?f64, null), resolve(&style, least, null));
    try testing.expectEqual(@as(?f64, 0), resolve(&style, .{ .kind = .length, .has_percent = true, .first_step = 4, .step_count = 3 }, 740));
}

test "two styles with calculations of the same steps are the same, wherever those are; other steps tell them apart" {
    const steps = [_]calculation.Step{ .{ .percent = 100 }, .{ .px = 300 }, .{ .kind = .min } };
    var elsewhere = steps;
    var a: LayoutStyle = .{ .steps = &steps, .step_count = steps.len };
    a.width = .{ .kind = .length, .has_percent = true, .step_count = steps.len };
    var b = a;
    b.steps = &elsewhere;
    try testing.expect(sameStyle(&a, &b));
    try testing.expectEqual(hashStyle(&a), hashStyle(&b));
    elsewhere[1].px = 301;
    try testing.expect(!sameStyle(&a, &b));
}
