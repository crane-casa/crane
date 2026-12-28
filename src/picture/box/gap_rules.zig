//! `column-rule` and `row-rule`: lines in the gaps of a grid, a flex, a grid lanes and a multi-column container (CSS Gap Decorations 1). Where the gaps are the layout says (`dl`'s caller, `Gaps`); which pieces of
//! them have a line, how far each goes and how it looks is here.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const borders = @import("borders.zig");
const colors = @import("colors.zig");
const lengths = @import("lengths.zig");
const root = @import("root.zig");

const Asked = root.Asked;
const Error = root.Error;
const Keyword = css.style_values.Keyword;
const Longhand = css.properties.Longhand;
const Value = css.style_values.Value;

pub const Kind = enum { grid, flex, lanes, columns };

/// One gap. Its parts are from its start to its end, and between two of them others meet it.
pub const Gap = struct {
    is_column: bool,
    /// The line goes down the page.
    is_upright: bool,
    /// Of lanes: it is between two tracks, and not before an item.
    is_grid_axis: bool = false,
    index: usize,
    count: usize,
    /// Where it begins and ends on the other axis.
    across: [2]f64,
    /// What meets it before its first part, and behind its last one: nothing where the two are one.
    before: [2]f64 = .{ 0, 0 },
    behind: [2]f64 = .{ 0, 0 },
    parts: []const Part,

    pub const Part = struct {
        /// Where it begins and ends: the end may be before the start, in a page that goes the other way.
        from: f64,
        to: f64,
        /// An item lies over it, from one side to the other.
        is_covered: bool = false,
        /// Something is on the one side of it, and on the other.
        has_near: bool = true,
        has_far: bool = true,
        /// Between this part and the next one is an item on each side that goes on.
        is_flanked: bool = false,
    };
};

/// A piece of a gap that has one line.
const Segment = struct {
    gap: usize,
    from: f64,
    to: f64,
    /// What meets it where it begins and where it ends.
    start: ?[2]f64 = null,
    end: ?[2]f64 = null,

    fn low(self: *const Segment) f64 {
        return @min(self.from, self.to);
    }
    fn high(self: *const Segment) f64 {
        return @max(self.from, self.to);
    }
};

const Rule = struct { width: f64 = 0, style: Keyword = .none, color: dl.Color = .black };

const near = 1.0 / 64.0;

pub fn draw(asked: *const Asked, kind: Kind, gaps: []const Gap) Error!void {
    const scratch = asked.scratch;
    const rules = try scratch.alloc(Rule, gaps.len);
    for (rules, gaps) |*rule, *gap| rule.* = try ruleOf(asked, gap);
    var segments: std.ArrayList(Segment) = .empty;
    for (gaps, rules, 0..) |*gap, *rule, i| if (rule.width > 0) try segmentsOf(asked, kind, gap, i, &segments);
    const ends = try scratch.dupe(Segment, segments.items);
    for (ends) |*segment| try offset(asked, gaps, rules, segments.items, segment);
    // 3.5: `rule-overlap` says which are over the others.
    const columns_last = asked.style.keyword(.rule_overlap) == .column_over_row;
    for ([_]bool{ !columns_last, columns_last }) |is_column| for (ends) |*segment| {
        const gap = &gaps[segment.gap];
        if (gap.is_column != is_column) continue;
        const rule = &rules[segment.gap];
        // (An end that was moved past the other one leaves nothing.)
        const parts = gap.parts;
        const is_back = parts[parts.len - 1].to < parts[0].from;
        if (if (is_back) segment.to >= segment.from else segment.to <= segment.from) continue;
        const across: f32 = @floatCast((gap.across[0] + gap.across[1]) / 2 - rule.width / 2);
        const begin: f32 = @floatCast(segment.low());
        const long: f32 = @floatCast(segment.high() - segment.low());
        const width: f32 = @floatCast(rule.width);
        var it = asked.*;
        it.box.border = if (gap.is_upright) .of(across, begin, width, long) else .of(begin, across, long, width);
        try borders.drawLine(&it, rule.style, rule.color, !gap.is_upright);
    };
}

// ------------------------------------------------------------------------------------------------------------------------------------------
// 4: how a line looks
// ------------------------------------------------------------------------------------------------------------------------------------------

fn ruleOf(asked: *const Asked, gap: *const Gap) Error!Rule {
    const style = asked.style;
    const width, const line, const color = if (gap.is_column) .{ Longhand.column_rule_width, Longhand.column_rule_style, Longhand.column_rule_color } else .{ Longhand.row_rule_width, Longhand.row_rule_style, Longhand.row_rule_color };
    var out: Rule = .{};
    const word = valueFor(style.get(line), gap.index, gap.count);
    out.style = if (word == .keyword) word.keyword else .none;
    if (out.style == .none or out.style == .hidden) return .{};
    out.width = try lengths.of(asked.scratch, valueFor(style.get(width), gap.index, gap.count), 0) orelse 0;
    const own = valueFor(style.get(color), gap.index, gap.count);
    out.color = if (own == .color) try colors.within(asked.scratch, style, own.color) else colors.used(style, if (gap.is_column) .column_rule_color else .row_rule_color);
    return out;
}

/// 4.6, "assign gap decoration values": the one of `value`, a list with repetitions, that gap `index` of `count` has.
fn valueFor(value: Value, index: usize, count: usize) Value {
    if (value != .gap_list) return value;
    const items = value.gap_list.items;
    var leading: usize = 0;
    var trailing: usize = 0;
    var filling: ?[]const Value = null;
    for (items) |*item| if (item.repeat == .auto) {
        filling = item.values;
    } else if (filling == null) {
        leading += lengthOf(item);
    } else {
        trailing += lengthOf(item);
    };
    const repeated = filling orelse return nth(items, index % @max(1, leading));
    if (index < leading) return nth(items, index);
    // "Let trailing gaps contain the last trailing count items in gaps, excluding any items in leading gaps", which take the first values behind the repeater.
    const last = @min(trailing, count - @min(count, leading));
    const from_last = count - last;
    if (index >= from_last) return nth(items, leading + (index - from_last));
    return repeated[(index - leading) % repeated.len];
}

const Item = css.gap_decorations.Item;

fn lengthOf(item: *const Item) usize {
    const times: usize = if (item.repeat == .integer and item.count == .integer) @intCast(std.math.clamp(item.count.integer, 1, 10_000)) else 1;
    return times * item.values.len;
}

/// Value `index` of those that are not of the filling repeater.
fn nth(items: []const Item, index: usize) Value {
    var left = index;
    for (items) |*item| {
        if (item.repeat == .auto) continue;
        const own = lengthOf(item);
        if (left < own) return item.values[left % item.values.len];
        left -= own;
    }
    return items[0].values[0];
}

// ------------------------------------------------------------------------------------------------------------------------------------------
// 3.1.2: which pieces have a line
// ------------------------------------------------------------------------------------------------------------------------------------------

fn segmentsOf(asked: *const Asked, kind: Kind, gap: *const Gap, at: usize, out: *std.ArrayList(Segment)) Error!void {
    const parts = gap.parts;
    if (parts.len == 0) return;
    var how = asked.style.keyword(if (gap.is_column) .column_rule_break else .row_rule_break);
    // 3.2: `normal` is of the kind of the container.
    if (how == .normal and (kind == .flex or kind == .lanes and !gap.is_grid_axis)) how = .none;
    if (how == .normal and kind == .columns) how = if (gap.is_column) .intersection else .none;
    var shows: Keyword = if (kind != .flex) asked.style.keyword(if (gap.is_column) .column_rule_visibility_items else .row_rule_visibility_items) else .normal;
    // 3.4: between two columns there is a line where both have something in them.
    if (shows == .normal and kind == .columns and gap.is_column) shows = .between;
    var i: usize = 0;
    while (i < parts.len) {
        if (!isSeen(&parts[i], how, shows)) {
            i += 1;
            continue;
        }
        const first = i;
        i += 1;
        // "If candidate's endpoints are discontiguous, exit this loop. If break is intersection and candidate is not flanked by spanning items, exit this loop."
        while (i < parts.len and isSeen(&parts[i], how, shows) and (how != .intersection or parts[i - 1].is_flanked)) i += 1;
        try out.append(asked.scratch, .{
            .gap = at,
            .from = parts[first].from,
            .to = parts[i - 1].to,
            .start = existing(if (first == 0) gap.before else .{ parts[first - 1].to, parts[first].from }),
            .end = existing(if (i == parts.len) gap.behind else .{ parts[i - 1].to, parts[i].from }),
        });
    }
}

fn existing(meets: [2]f64) ?[2]f64 {
    return if (meets[0] == meets[1]) null else meets;
}

/// Whether a line may be there: nothing lies over it, but where it does not mind, and there is as much beside it as `rule-visibility-items` asks for (3.4).
fn isSeen(part: *const Gap.Part, how: Keyword, shows: Keyword) bool {
    if (part.is_covered and how != .none) return false;
    return switch (shows) {
        .around => part.has_near or part.has_far,
        .between => part.has_near and part.has_far,
        else => true,
    };
}

// ------------------------------------------------------------------------------------------------------------------------------------------
// 3.3: how far each goes
// ------------------------------------------------------------------------------------------------------------------------------------------

/// Moves the ends of `segment` by `rule-inset`: another one for an end where others are too, "a junction segment endpoint", than for one that is alone, "a cap".
fn offset(asked: *const Asked, gaps: []const Gap, rules: []const Rule, all: []const Segment, segment: *Segment) Error!void {
    const gap = &gaps[segment.gap];
    const style = asked.style;
    const own = segment.*;
    const parts = gap.parts;
    const way: f64 = if (parts[parts.len - 1].to < parts[0].from) -1 else 1;
    for ([_]?[2]f64{ own.start, own.end }, [_]*f64{ &segment.from, &segment.to }, [_]f64{ way, -way }, 0..) |meets, to, inwards, k| {
        var crossing: f64 = 0;
        const is_junction = if (meets) |interval| isMet(gaps, rules, all, &own, interval, &crossing) else false;
        const width: f64 = if (meets) |interval| @abs(interval[1] - interval[0]) else 0;
        const value = style.get(longhandOf(gap.is_column, is_junction, k == 0));
        if (value == .keyword and value.keyword == .overlap_join) {
            // "At a junction segment endpoint, the gap decoration extends into the gap junction by half the crossing gap width, plus half the used value of the crossing gap's rule width"; at a cap it
            // is as 0.
            if (is_junction) to.* -= inwards * (width / 2 + crossing / 2);
            continue;
        }
        to.* += inwards * (try lengths.of(asked.scratch, value, width) orelse 0);
    }
}

fn longhandOf(is_column: bool, is_junction: bool, is_start: bool) Longhand {
    if (is_column) {
        if (is_junction) return if (is_start) .column_rule_inset_junction_start else .column_rule_inset_junction_end;
        return if (is_start) .column_rule_inset_cap_start else .column_rule_inset_cap_end;
    }
    if (is_junction) return if (is_start) .row_rule_inset_junction_start else .row_rule_inset_junction_end;
    return if (is_start) .row_rule_inset_cap_start else .row_rule_inset_cap_end;
}

/// Whether another line comes to where `segment` ends, at what `meets` it there; `crossing`: how wide the lines in that gap are.
fn isMet(gaps: []const Gap, rules: []const Rule, all: []const Segment, segment: *const Segment, meets: [2]f64, crossing: *f64) bool {
    const gap = &gaps[segment.gap];
    const low = @min(meets[0], meets[1]);
    const high = @max(meets[0], meets[1]);
    for (gaps, rules) |*other, *rule| {
        if (other.is_upright == gap.is_upright) continue;
        if (overlaps(other.across, .{ low, high })) crossing.* = @max(crossing.*, rule.width);
    }
    for (all) |*other| {
        if (other.gap == segment.gap and other.from == segment.from and other.to == segment.to) continue;
        const its = &gaps[other.gap];
        if (its.is_upright == gap.is_upright) {
            // Another piece of this gap, or of one that ends on the other side.
            if (!overlaps(its.across, gap.across)) continue;
            if (other.high() < low - near or other.low() > high + near) continue;
            if (other.gap != segment.gap and !(@abs(other.low() - high) < near or @abs(other.high() - low) < near)) continue;
            return true;
        }
        if (overlaps(its.across, .{ low, high }) and other.high() >= gap.across[0] - near and other.low() <= gap.across[1] + near) return true;
    }
    return false;
}

fn overlaps(a: [2]f64, b: [2]f64) bool {
    return @min(a[1], b[1]) - @max(a[0], b[0]) > near or @abs(a[0] - b[0]) < near and @abs(a[1] - b[1]) < near;
}
