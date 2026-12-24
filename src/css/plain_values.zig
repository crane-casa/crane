//! A value that one look at its text tells (GitHub #766): a number with its unit
//! or alone, one keyword, a color's name or its hex digits. And what scripts
//! write at each frame of an animation (GitHub #918): an rgb() or an hsl(), a
//! transform's functions, and the shorthands made of such values, `1px 2px` and
//! `1px solid red`.
//!
//! Nearly every value a script writes is one of these - `10px`, `0.5`,
//! `none`, `red` - and what a property takes of them is a line of a table.
//! `properties.parseLonghandDeclaration` finds the same in several hundred
//! instructions of tokens and grammar, a frame's animation at each write.
//! Null says nothing about a text: its grammar reads it, valid or not.
//!
//! Blink reads a declaration's value with a smaller grammar for each kind of
//! value first too (CSSParserFastPaths::MaybeParseValue,
//! core/css/parser/css_parser_fast_paths.cc). Here the table is held to the
//! grammars: Debug builds read each value both ways, and the tests below do
//! for every longhand.

const std = @import("std");
const builtin = @import("builtin");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const color_mod = @import("values/color.zig");
const tokenizer = @import("tokenizer.zig");
const box_transform_values = @import("box_transform_values.zig");
const color_values = @import("color_values.zig");
const font_family = @import("font_family.zig");
const transform_values = @import("transform_values.zig");
const filter_values = @import("filter_values.zig");
const math_values = @import("math_values.zig");
const animation_values = @import("animation_values.zig");
const gradient_values = @import("gradient_values.zig");
const image_values = @import("image_values.zig");
const border_radius = @import("border_radius.zig");
const box_shadow_values = @import("box_shadow_values.zig");
const text_shadow_values = @import("text_shadow_values.zig");
const owned_room = @import("owned_room.zig");

const Longhand = properties.Longhand;
const Shorthand = properties.Shorthand;
const Value = values.Value;
const Keyword = values.Keyword;
const Display = values.Display;
const Color = values.Color;
const Length = values.Length;
const LengthUnit = values.LengthUnit;

/// What a longhand's grammar (properties.parseLonghand) takes of such a text.
const Takes = struct {
    /// A number with a unit, and 0 alone.
    lengths: enum(u8) { none, nonnegative, any } = .none,
    /// With `%` as well.
    percentages: bool = false,
    /// A number alone, by what it is to the property. `.stroke`'s is of the
    /// sign of its lengths, and 0 is one of them.
    numbers: enum(u8) { none, opacity, integer, weight, nonnegative, stroke } = .none,
    colors: bool = false,
    display: bool = false,
    keywords: []const Keyword = &.{},

    fn of(comptime l: Longhand) Takes {
        const def = l.info();
        return switch (def.grammar) {
            .keywords => .{ .keywords = def.keywords },
            .length_percentage_auto => .{ .lengths = .any, .percentages = true, .keywords = &.{.auto} },
            .length_percentage_nonneg => .{ .lengths = .nonnegative, .percentages = true },
            .size, .max_size => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{ def.initial.keyword, .min_content, .max_content, .fit_content, .stretch } },
            .flex_basis => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{ def.initial.keyword, .content, .min_content, .max_content, .fit_content, .stretch } },
            .line_width => .{ .lengths = .nonnegative, .keywords = &.{ .thin, .medium, .thick } },
            .font_size => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{ .xx_small, .x_small, .small, .medium, .large, .x_large, .xx_large, .xxx_large, .larger, .smaller } },
            .font_weight => .{ .numbers = .weight, .keywords = &.{ .normal, .bold, .bolder, .lighter } },
            .line_height => .{ .lengths = .nonnegative, .percentages = true, .numbers = .nonnegative, .keywords = &.{.normal} },
            .flex_factor => .{ .numbers = .nonnegative },
            .box => if (l == .order) .{ .numbers = .integer } else .{},
            .stroke_width => .{ .lengths = .nonnegative, .percentages = true, .numbers = .stroke },
            .dashoffset => .{ .lengths = .any, .percentages = true, .numbers = .stroke },
            .letter_spacing => .{ .lengths = .any, .percentages = true, .keywords = &.{.normal} },
            .signed_length => .{ .lengths = .any },
            .scroll_padding => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{.auto} },
            .gap => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{.normal} },
            .opacity => .{ .numbers = .opacity },
            .z_index => .{ .numbers = .integer, .keywords = &.{.auto} },
            .color => .{ .colors = true },
            .display => .{ .display = true },
            .perspective, .block_step_size => .{ .lengths = .nonnegative, .keywords = &.{.none} },
            .column_size => .{ .lengths = .nonnegative, .keywords = &.{.auto} },
            .motion_distance => .{ .lengths = .any, .percentages = true },
            .content => .{ .keywords = &.{ .normal, .none } },
            .cursor => .{ .keywords = &@import("cursor_values.zig").keywords },
            .box_overflow => if (l == .overflow_x or l == .overflow_y) .{ .keywords = &.{ .visible, .hidden, .clip, .scroll, .auto, .overlay } } else initial(l),
            else => initial(l),
        };
    }

    /// The word of its initial value alone: `none` for a filter, a shadow, a
    /// background's image, whose other values are their grammars'.
    fn initial(comptime l: Longhand) Takes {
        const value = l.info().initial;
        return switch (l) {
            // Of the word too these make a list, a pair or a set of words.
            .font_family, .grid_auto_columns, .grid_auto_rows, .mask_size, .mask_border_width, .background_size, .hyphenate_limit_chars => .{},
            // `center` stands for a position (properties.serializeValue).
            else => if (value == .keyword and value.keyword != .center) .{ .keywords = &.{value.keyword} } else .{},
        };
    }
};

const takes_of: [Longhand.count]Takes = blk: {
    @setEvalBranchQuota(100_000);
    var out: [Longhand.count]Takes = undefined;
    for (&out, 0..) |*takes, i| takes.* = Takes.of(@fromBackingInt(@intCast(i)));
    break :blk out;
};

/// The value `text` gives `l`, whichever way it is written: it holds nothing
/// that is counted, and neither quirks mode nor a base URL changes it.
pub fn read(l: Longhand, text: []const u8) ?Value {
    return readHere(l, text);
}

/// `read` in the caller's own code, for the write of one declaration by a script
/// (declarations.zig `setPlainText`): the value goes from the text to its place.
pub inline fn readHere(l: Longhand, text: []const u8) ?Value {
    const value = look(l, text) orelse return null;
    if (builtin.mode == .debug) properties.checkPlain(l, text, value);
    return value;
}

inline fn look(l: Longhand, text: []const u8) ?Value {
    if (text.len == 0) return null;
    const takes = &takes_of[@backingInt(l)];
    return switch (text[0]) {
        '0'...'9', '.', '+', '-' => numeric(takes, text),
        '#' => if (takes.colors) hexColor(text[1..]) else null,
        'a'...'z' => if (text[text.len - 1] == ')')
            if (takes.colors) .{ .color = .{ .rgba = color_values.readPlain(text) orelse return null } } else null
        else
            word(takes, text),
        else => null,
    };
}

/// What a text gives a longhand whose declaration has a value already: another, one
/// reference, the caller's; or the one it has, which `was` is, with what the text says
/// `written` over it, or the `same` as it was (owned_room.Over).
pub const Over = union(enum) { new: Value, written, same };

/// `read`, and what takes a block of `allocator`: a transform's functions, one of
/// its parts by itself, a filter's functions, a font's families, a length that is a
/// sum in calc(), a background's gradient, a corner's radius.
///
/// `was` is the value that the declaration has now, if it has one.
pub fn readOver(allocator: std.mem.Allocator, l: Longhand, text: []const u8, was: ?Value) std.mem.Allocator.Error!?Over {
    if (read(l, text)) |plain| return .{ .new = plain };
    return readBlock(allocator, l, text, was);
}

/// `readOver` of a text that `read` says nothing about: what takes a block of `allocator`.
pub fn readBlock(allocator: std.mem.Allocator, l: Longhand, text: []const u8, was: ?Value) std.mem.Allocator.Error!?Over {
    const over: Over = switch (l) {
        .transform => if (endsAsFunction(text))
            overOf(.transform_list, try box_transform_values.readPlain(allocator, text, if (was) |value| if (value == .transform_list) value.transform_list else null else null) orelse return null)
        else
            return null,
        .translate, .rotate, .scale => if (text.len != 0 and text[0] < 'A')
            overOf(.transform, try transform_values.readPlain(allocator, if (l == .translate) .translate else if (l == .rotate) .rotate else .scale, text, if (was) |value| if (value == .transform) value.transform else null else null) orelse return null)
        else
            return null,
        .filter, .backdrop_filter => if (endsAsFunction(text))
            .{ .new = .{ .filter = try filter_values.readPlain(allocator, text) orelse return null } }
        else
            return null,
        .font_family => overOf(.font_family, try font_family.readPlain(allocator, text, if (was) |value| if (value == .font_family) value.font_family else null else null) orelse return null),
        .background_image => if (endsAsFunction(text))
            .{ .new = try gradient(allocator, text) orelse return null }
        else
            return null,
        .border_top_left_radius, .border_top_right_radius, .border_bottom_right_radius, .border_bottom_left_radius => .{ .new = try radius(allocator, text) orelse return null },
        // A shadow has two lengths, and so a space.
        .box_shadow => if (std.mem.indexOfScalar(u8, text, ' ') != null) shadow: {
            var room = owned_room.unfilled([4]box_shadow_values.Shadow);
            const items = shadows(box_shadow_values.Shadow, text, &room) orelse return null;
            if (was) |value| if (value == .box_shadow) if (value.box_shadow.writeOver(items)) |changed| break :shadow if (changed) .written else .same;
            break :shadow .{ .new = .{ .box_shadow = try box_shadow_values.BoxShadow.create(allocator, items) } };
        } else return null,
        .text_shadow => if (std.mem.indexOfScalar(u8, text, ' ') != null) shadow: {
            var room = owned_room.unfilled([4]text_shadow_values.Shadow);
            const items = shadows(text_shadow_values.Shadow, text, &room) orelse return null;
            if (was) |value| if (value == .text_shadow) if (value.text_shadow.writeOver(items)) |changed| break :shadow if (changed) .written else .same;
            break :shadow .{ .new = .{ .text_shadow = try text_shadow_values.Shadows.create(allocator, items, false) } };
        } else return null,
        else => if (calculationsOf(l, text)) |grammar|
            overOf(.calculation, try math_values.readPlain(allocator, text, grammar, if (was) |value| if (value == .calculation) value.calculation else null else null) orelse return null)
        else
            return null,
    };
    return checked(l, text, was, over);
}

fn endsAsFunction(text: []const u8) bool {
    return text.len != 0 and text[text.len - 1] == ')';
}

/// What `l` takes of a calculation, when `text` begins and ends as one and the property
/// is one of lengths (properties.lengthPercentage). One that takes a number as well has
/// a kind of its own.
fn calculationsOf(l: Longhand, text: []const u8) ?math_values.Grammar {
    const takes = &takes_of[@backingInt(l)];
    if (takes.lengths == .none or takes.numbers != .none or text.len == 0 or text[0] != 'c' or text[text.len - 1] != ')') return null;
    return .{
        .kind = if (takes.percentages) .length_percentage else .length,
        .minimum = if (takes.lengths == .any) -std.math.floatMax(f64) else 0,
    };
}

/// `over`, in a Debug build once the grammar has said the same of `text`.
inline fn checked(l: Longhand, text: []const u8, was: ?Value, over: Over) Over {
    if (builtin.mode == .debug) properties.checkPlain(l, text, if (over == .new) over.new else was.?);
    return over;
}

/// `readOver` for a declaration that is not there yet. One reference, the caller's.
pub fn readIn(allocator: std.mem.Allocator, l: Longhand, text: []const u8) std.mem.Allocator.Error!?Value {
    // (Most texts are a word or a number, whichever property they are of.)
    if (read(l, text)) |value| return value;
    const over = try readOver(allocator, l, text, null) orelse return null;
    return over.new;
}

/// What a reader says of the `kind` of value, about a value of it.
inline fn overOf(comptime kind: std.meta.Tag(Value), over: anytype) Over {
    return switch (over) {
        .new => |value| .{ .new = @unionInit(Value, @tagName(kind), value) },
        .written => .written,
        .same => .same,
    };
}

/// The value that the text of the script Number `n` gives `l` (ECMA-262
/// Number::toString), as `read` reads it, with no text made: a frame's
/// `opacity = 0.5`. Null for a text that `read` leaves to the grammar.
pub fn ofNumber(l: Longhand, n: f64) ?Value {
    // From 1e21 and below 1e-6 a text has an exponent, and NaN and the
    // infinities are words. The digits are the shortest that name the Number,
    // so it is what they are read as.
    const size = @abs(n);
    if (!(size < 1e15) or (size != 0 and size < 1e-6)) return null;
    // The text of -0 is "0".
    return alone(&takes_of[@backingInt(l)], if (n == 0) 0 else n, n == @trunc(n));
}

/// What a shorthand's text gives its longhands, each one's value read at one look.
pub const Set = struct {
    values: [5]Value,
    /// How many of them, from the first, hold a reference: the set's (`release`).
    counted: usize = 0,
    /// Which of them each of the shorthand's longhands has, in their order, or
    /// `initial`; those past its end have their initial values too (`border` resets
    /// `border-image`).
    of: []const u8,

    const initial = 0xff;

    /// Borrowed from the set.
    pub inline fn valueAt(self: *const Set, l: Longhand, index: usize) Value {
        return if (index < self.of.len and self.of[index] != initial) self.values[self.of[index]] else l.info().initial;
    }

    pub fn release(self: *const Set) void {
        for (self.values[0..self.counted]) |value| value.release();
    }
};

/// The values `text` gives the longhands of `s`: of a shorthand for the sides of a
/// box, one to four of them (properties.fourSides, twoSides), of a border's, one of
/// its sides' or an outline's, a width, a style and a color in any order (borderSide),
/// of the radius of a box's corners, of flex's two factors and basis, of a background
/// that is a color, none or a gradient, and of one transition. Null for another
/// shorthand, and where one part is none that is read at one look. The caller owes the
/// set its `release`.
pub fn readSet(allocator: std.mem.Allocator, s: Shorthand, text: []const u8) std.mem.Allocator.Error!?Set {
    const set = switch (s) {
        .margin, .padding, .scroll_margin, .scroll_padding, .inset, .border_width, .border_style, .border_color => sides(s, text, 4),
        .margin_block, .margin_inline, .padding_block, .padding_inline, .inset_block, .inset_inline, .gap, .overflow => sides(s, text, 2),
        .border, .border_top, .border_right, .border_bottom, .border_left, .outline => border(s, text),
        .border_radius => try corners(allocator, text),
        .flex => flex(text),
        .background => try background(allocator, text),
        .transition => if (try animation_values.readPlain(allocator, text)) |all| Set{ .values = all, .counted = all.len, .of = &.{ 0, 1, 2, 3, 4 } } else null,
        else => null,
    } orelse return null;
    if (builtin.mode == .debug) properties.checkPlainSet(s, text, &set);
    return set;
}

/// One radius for every corner of a box, of nonnegative lengths or percentages: one to
/// four of them.
fn corners(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?Set {
    var set: Set = .{ .values = undefined, .of = &.{} };
    var kept = false;
    defer if (!kept) set.release();
    var parts: Parts = .{ .text = text };
    while (parts.next()) |part| {
        if (set.counted == 4) return null;
        set.values[set.counted] = try radius(allocator, part) orelse return null;
        set.counted += 1;
    }
    set.of = quad(set.counted) orelse return null;
    kept = true;
    return set;
}

/// A corner that is as wide as it is high.
fn radius(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?Value {
    const length = look(.padding_top, text) orelse return null;
    return .{ .corner_radius = try border_radius.Corner.create(allocator, length, length) };
}

/// The shadows that `text` is a list of, `room`'s: each two lengths or more behind one
/// another, the third no less than 0, with a color before or behind them, if any, and
/// a box's with `inset` so too (box_shadow_values.parse, text_shadow_values.parse).
fn shadows(comptime Shadow: type, text: []const u8, room: *[4]Shadow) ?[]Shadow {
    const of_box = @hasField(Shadow, "inset");
    var parts: gradient_values.Parts = .{ .text = text };
    var count: usize = 0;
    while (count < room.len) {
        const item = &room[count];
        item.* = .{};
        // Something else stood behind the lengths.
        var ended = false;
        while (true) {
            const part = parts.next() orelse return null;
            switch (part[0]) {
                '0'...'9', '.', '-', '+' => {
                    const value = look(.outline_offset, part) orelse return null;
                    if (value != .length or ended or item.count == item.lengths.len or (item.count == 2 and value.length.value < 0)) return null;
                    // A text's of another unit is a calculation (numeric_values.Number.consume).
                    if (!of_box and value.length.unit != .px) return null;
                    item.lengths[item.count] = value;
                    item.count += 1;
                },
                else => {
                    ended = item.count != 0;
                    if (of_box and std.mem.eql(u8, part, "inset")) {
                        if (item.inset) return null;
                        item.inset = true;
                    } else {
                        if (item.color != null) return null;
                        item.color = (look(.color, part) orelse return null).color;
                    }
                },
            }
            if (parts.ends != .space) break;
        }
        if (item.count < 2) return null;
        count += 1;
        if (parts.ends == .last) return room[0..count];
    }
    return null;
}

fn gradient(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?Value {
    var stops = gradient_values.PlainStops.init();
    return .{ .image = try image_values.Image.ofPlain(allocator, gradient_values.readPlain(text, &stops) orelse return null) };
}

/// A background of one layer, all of it initial but for its color or its image.
fn background(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?Set {
    const none = Set.initial;
    if (look(.background_color, text)) |color| {
        var set: Set = .{ .values = undefined, .of = &.{ none, none, none, none, none, none, none, none, 0 } };
        set.values[0] = color;
        return set;
    }
    if (std.mem.eql(u8, text, "none")) return .{ .values = undefined, .of = &.{} };
    var set: Set = .{ .values = undefined, .counted = 1, .of = &.{0} };
    set.values[0] = if (text.len != 0 and text[text.len - 1] == ')') try gradient(allocator, text) orelse return null else return null;
    return set;
}

/// Flexbox 1 7.1.1: `none`, or a grow factor with a shrink factor behind it, if any,
/// before a basis or after it (flex_values.consumeShorthand).
fn flex(text: []const u8) ?Set {
    var set: Set = .{ .values = undefined, .of = &.{ 0, 1, 2 } };
    set.values[0..3].* = .{ .{ .number = 1 }, .{ .number = 1 }, .{ .length = Length.percent(0) } };
    if (std.mem.eql(u8, text, "none")) {
        set.values[0..3].* = .{ .{ .number = 0 }, .{ .number = 0 }, Value.kw(.auto) };
        return set;
    }
    var parts: Parts = .{ .text = text };
    var factors: usize = 0;
    // Which part the basis is, from 1.
    var basis: usize = 0;
    while (parts.next()) |part| {
        // The factors stand together: none follows a basis that another precedes.
        if (factors < 2 and (factors == 0 or basis < 2)) if (look(.flex_grow, part)) |factor| {
            set.values[factors] = factor;
            factors += 1;
            continue;
        };
        if (basis != 0) return null;
        set.values[2] = look(.flex_basis, part) orelse return null;
        basis = parts.count;
    }
    return if (parts.count != 0) set else null;
}

fn sides(s: Shorthand, text: []const u8, comptime most: usize) ?Set {
    const longhands = s.longhands();
    var set: Set = .{ .values = undefined, .of = &.{} };
    var parts: Parts = .{ .text = text };
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (count == most) return null;
        set.values[count] = look(longhands[count], part) orelse return null;
    }
    set.of = (quad(count) orelse return null)[0..most];
    return set;
}

/// Which of `count` values each side of a box has, in the order that shorthands name
/// them; of two values, each axis's of `block` and `inline` in its first two.
inline fn quad(count: usize) ?*const [4]u8 {
    return switch (count) {
        1 => &.{ 0, 0, 0, 0 },
        2 => &.{ 0, 1, 0, 1 },
        3 => &.{ 0, 1, 2, 1 },
        4 => &.{ 0, 1, 2, 3 },
        else => null,
    };
}

fn border(s: Shorthand, text: []const u8) ?Set {
    // Of `border`, the first longhand of each kind; the four sides take the same.
    const one: [3]Longhand = if (s == .border) .{ .border_top_width, .border_top_style, .border_top_color } else s.longhands()[0..3].*;
    var found: [3]?Value = @splat(null);
    var parts: Parts = .{ .text = text };
    while (parts.next()) |part| {
        for (&found, one) |*value, l| {
            if (value.* != null) continue;
            value.* = look(l, part) orelse continue;
            break;
        } else return null;
    }
    if (parts.count == 0) return null;
    var set: Set = .{ .values = undefined, .of = if (s == .border) &.{ 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2 } else &.{ 0, 1, 2 } };
    for (set.values[0..3], found, one) |*value, own, l| value.* = own orelse l.info().initial;
    return set;
}

/// The parts of a text between its spaces, but for those in brackets.
const Parts = struct {
    text: []const u8,
    at: usize = 0,
    count: usize = 0,

    fn next(self: *Parts) ?[]const u8 {
        const text = self.text;
        var i = self.at;
        while (i < text.len and text[i] == ' ') i += 1;
        if (i == text.len) return null;
        const start = i;
        var depth: usize = 0;
        while (i < text.len) : (i += 1) switch (text[i]) {
            ' ' => if (depth == 0) break,
            '(' => depth += 1,
            ')' => depth -|= 1,
            else => {},
        };
        self.at = i;
        self.count += 1;
        return text[start..i];
    }
};

fn numeric(takes: *const Takes, text: []const u8) ?Value {
    const decimal = tokenizer.Decimal.ofDigits(text) orelse tokenizer.Decimal.at(text) orelse return null;
    const n = decimal.value;
    const unit = text[decimal.len..];
    if (unit.len == 0) return alone(takes, n, decimal.is_integer);
    if (unit.len == 1 and unit[0] == '%') {
        if (takes.numbers == .opacity) return .{ .number = n / 100 };
        if (!takes.percentages) return null;
    } else if (takes.lengths == .none) return null;
    if (takes.lengths == .nonnegative and n < 0) return null;
    const known: LengthUnit = if (unit.len == 2 and unit[0] == 'p' and unit[1] == 'x') .px else LengthUnit.fromString(unit) orelse return null;
    return .{ .length = Length.init(n, known) };
}

/// A number with no unit.
fn alone(takes: *const Takes, n: f64, is_integer: bool) ?Value {
    return switch (takes.numbers) {
        // 0 is a length without its unit. Another number is one in quirks
        // mode, for the grammar to say.
        .none => if (n == 0 and takes.lengths != .none) .{ .length = Length.px(0) } else null,
        .opacity => .{ .number = n },
        .integer => if (is_integer) .{ .integer = @intFromFloat(std.math.clamp(n, std.math.minInt(i32), std.math.maxInt(i32))) } else null,
        .weight => if (n >= 1 and n <= 1000) .{ .number = n } else null,
        .nonnegative => if (n >= 0) .{ .number = n } else null,
        .stroke => if (n == 0) .{ .length = Length.px(0) } else if (n > 0 or takes.lengths == .any) .{ .number = n } else null,
    };
}

/// A keyword in lower case, as nearly every one is written.
fn word(takes: *const Takes, text: []const u8) ?Value {
    for (takes.keywords) |keyword| if (std.mem.eql(u8, spelled[@backingInt(keyword)], text)) return Value.kw(keyword);
    if (takes.colors) {
        if (Color.ofName(text)) |color| return .{ .color = color };
        if (std.mem.eql(u8, text, "currentcolor")) return .{ .color = .current };
    }
    if (takes.display) return .{ .display = display_words.get(text) orelse return null };
    return null;
}

const spelled = blk: {
    @setEvalBranchQuota(100_000);
    const names = @typeInfo(Keyword).@"enum".field_names;
    var out: [names.len][]const u8 = undefined;
    for (&out, 0..) |*name, i| name.* = @as(Keyword, @fromBackingInt(@intCast(i))).name();
    break :blk out;
};

/// The one-word values of `display` (properties.displayValue, Display 3 2.7).
const display_words = std.StaticStringMap(Display).initComptime(.{
    .{ "none", Display.none },
    .{ "block", Display.block_flow },
    .{ "inline", Display.inline_flow },
    .{ "flex", Display{ .outer = .block, .inner = .flex } },
    .{ "grid", Display{ .outer = .block, .inner = .grid } },
    .{ "inline-block", Display{ .inner = .flow_root } },
    .{ "inline-flex", Display{ .inner = .flex } },
    .{ "inline-grid", Display{ .inner = .grid } },
    .{ "contents", Display.contents },
    .{ "flow-root", Display{ .outer = .block, .inner = .flow_root } },
    .{ "list-item", Display{ .outer = .block, .list_item = true } },
    .{ "table", Display{ .outer = .block, .inner = .table } },
    .{ "inline-table", Display{ .inner = .table } },
    .{ "table-row", Display{ .box = .internal, .internal = .table_row } },
    .{ "table-cell", Display{ .box = .internal, .internal = .table_cell } },
});

fn hexColor(digits: []const u8) ?Value {
    return .{ .color = .{ .rgba = color_mod.ofHexDigits(digits) orelse return null } };
}

const testing = std.testing;

/// The value the grammar gives `l` for `text`; null for none.
fn byGrammar(l: Longhand, text: []const u8, quirks: bool) !?properties.Assigned {
    var out: std.ArrayList(properties.Assignment) = .empty;
    defer out.deinit(testing.allocator);
    if (!try properties.parseDeclaration(.{ .allocator = testing.allocator, .quirks = quirks, .closes_at_eof = true }, .{ .longhand = l }, text, &out)) return null;
    try testing.expectEqual(@as(usize, 1), out.items.len);
    return out.items[0].value;
}

test "each word that a longhand takes at one look is its grammar's" {
    // Before `read` is asked, which ends the process at the first that is not.
    var wrong: usize = 0;
    for (std.meta.tags(Longhand)) |l| for (takes_of[@backingInt(l)].keywords) |keyword| {
        // A prefixed one begins as a number does: the grammar's.
        if (keyword.name()[0] == '-') continue;
        const whole = try byGrammar(l, keyword.name(), false);
        defer if (whole) |value| value.release();
        if (whole != null and whole.? == .value and whole.?.value.isKeyword(keyword)) continue;
        std.debug.print("{s}: {s} is {s}\n", .{ l.name(), keyword.name(), if (whole) |value| (if (value == .value) @tagName(value.value) else "a CSS-wide keyword") else "no value" });
        wrong += 1;
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "every longhand's value that is read at one look is its grammar's, in both modes" {
    const texts = [_][]const u8{
        "0",                     "-0",                  "+0",           "0.0",                "0px",                  "-0px",        "10px",                "+10px",
        "-10px",                 "1.5px",               ".5px",         "-.5px",              "1.px",                 "1e2px",       "1em",                 "1E2",
        "1e2",                   "12",                  "-3",           "3.0",                "3.7",                  "0.1",         "0.30000000000000004", "123456789012345px",
        "1234567890123456789px", "0.000000000000001px", "99999999999",  "1.7976931348623157", "4503599627370497.5px", "50%",         "-50%",                "0%",
        "33.333333%",            "12.5rem",             "2vw",          "3Q",                 "3q",                   "2PX",         "7foo",                "7px7",
        "7px ",                  " 7px",                "7 px",         "7px/**/",            "7px;",                 "--7px",       "-",                   "+",
        ".",                     "%",                   "px",           "1/2",                "10px 20px",            "calc(1px)",   "red",                 "RED",
        "transparent",           "currentcolor",        "currentColor", "rebeccapurple",      "lightgoldenrodyellow", "CanvasText",  "canvastext",          "#000",
        "#0af",                  "#0AF8",               "#12345",       "#a1b2c3",            "#a1b2c3d4",            "#a1b2c3d",    "#ggg",                "#",
        "abc",                   "12a",                 "000000",       "fade",               "auto",                 "Auto",        "none",                "normal",
        "block",                 "inline",              "flex",         "grid",               "inline-block",         "list-item",   "contents",            "table-cell",
        "run-in",                "flow",                "flow-root",    "math",               "ruby",                 "-webkit-box", "hidden",              "visible",
        "collapse",              "absolute",            "relative",     "fixed",              "sticky",               "static",      "left",                "right",
        "center",                "start",               "end",          "baseline",           "stretch",              "bold",        "bolder",              "medium",
        "thin",                  "small",               "larger",       "solid",              "min-content",          "max-content", "fit-content",         "content",
        "inherit",               "initial",             "unset",        "revert",             "revert-layer",         "default",     "au\\74o",             "r\\65 d",
        "auto ",                 "-moz-none",           "_x",           "\u{e9}",             "",                     " ",           "translate(1px)",      "url(a)",
        "var(--x)",              "\"a\"",               "row",          "column",             "scroll",               "pointer",
    } ++ color_texts;
    for (std.meta.tags(Longhand)) |l| {
        for (texts) |text| try expectGrammars(l, text);
        // The word of its initial value, which each is read at one look by.
        if (l.info().initial == .keyword) try expectGrammars(l, l.info().initial.keyword.name());
        for (takes_of[@backingInt(l)].keywords) |keyword| {
            try expectGrammars(l, keyword.name());
            // A prefixed one begins as a number does: the grammar's.
            try testing.expectEqual(keyword.name()[0] != '-', read(l, keyword.name()) != null);
        }
    }
}

/// Where `read` gives `l` a value for `text`, its grammar gives it that one.
fn expectGrammars(l: Longhand, text: []const u8) !void {
    const plain = read(l, text) orelse return;
    errdefer std.debug.print("{s}: {s}\n", .{ l.name(), text });
    for ([_]bool{ false, true }) |quirks| {
        const whole = try byGrammar(l, text, quirks) orelse return error.TheGrammarTakesNone;
        defer whole.release();
        try testing.expect(whole == .value and whole.value.eql(plain) and std.meta.activeTag(whole.value) == std.meta.activeTag(plain));
        var a: std.ArrayList(u8) = .empty;
        defer a.deinit(testing.allocator);
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(testing.allocator);
        try properties.serializeAssigned(l, whole, &a, testing.allocator);
        try properties.serializeAssigned(l, .{ .value = plain }, &b, testing.allocator);
        try testing.expectEqualStrings(a.items, b.items);
    }
}

test "a Number gives every longhand what its text does, and one whose text has an exponent is left to it" {
    var taken: usize = 0;
    for ([_]struct { f64, []const u8 }{
        .{ 0, "0" },                                     .{ -0.0, "0" },                  .{ 1, "1" },       .{ 0.5, "0.5" },              .{ -3, "-3" },             .{ 7.25, "7.25" },
        .{ -2.5, "-2.5" },                               .{ 1000, "1000" },               .{ 1001, "1001" }, .{ 1e14, "100000000000000" }, .{ 0.000001, "0.000001" }, .{ 123456.789, "123456.789" },
        .{ 0.30000000000000004, "0.30000000000000004" }, .{ 99999999999, "99999999999" },
    }) |row| for (std.meta.tags(Longhand)) |l| {
        errdefer std.debug.print("{s}: {s}\n", .{ l.name(), row[1] });
        const value = ofNumber(l, row[0]);
        taken += @intFromBool(value != null);
        const whole = try byGrammar(l, row[1], false);
        defer if (whole) |held| held.release();
        if (value) |plain| {
            try testing.expect(whole.?.value.eql(plain) and std.meta.activeTag(whole.?.value) == std.meta.activeTag(plain));
        } else {
            // It says nothing: the text is asked.
            try testing.expectEqual(null, read(l, row[1]));
        }
    };
    try testing.expect(taken > 100);
    for ([_]f64{ 1e15, 1e21, 1e-7, -1e300, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |n|
        for (std.meta.tags(Longhand)) |l| try testing.expectEqual(null, ofNumber(l, n));
}

/// rgb() and hsl() as scripts write them, and as the grammar alone reads them or refuses them.
const color_texts = [_][]const u8{
    "rgb(1, 2, 3)",           "rgb(1,2,3)",          "rgb( 1 , 2 , 3 )",   "rgba(1, 2, 3, 0.5)",            "rgba(1, 2, 3, .25)",    "rgba(1,2,3,50%)",           "rgb(1, 2, 3, 0)",      "rgb(1 2 3)",
    "rgb(1 2 3 / 0.5)",       "rgb(1 2 3/50%)",      "rgb(10%, 20%, 30%)", "rgb(10% 20 30%)",               "rgb(10%, 20, 30%)",     "rgb(300, -5, 1.5)",         "rgb(0.5, 1.5, 2.5)",   "rgb(127.5 127.5 127.5)",
    "rgb(1, 2, 3, 7)",        "rgb(1, 2, 3, -1)",    "rgb(1, 2, 3, 200%)", "hsl(120, 50%, 50%)",            "hsl(120deg, 50%, 50%)", "hsla(120, 50%, 50%, 0.25)", "hsl(120 50% 50%)",     "hsl(120 50 50 / 25%)",
    "hsl(-30, 33.3%, 66.6%)", "hsl(750, 100%, 50%)", "hsl(120, 50, 50)",   "hsl(120, -50%, 50%)",           "hsl(120, 150%, 50%)",   "hsl(50%, 50%, 50%)",        "hsl(2rad, 50%, 50%)",  "rgb(1, 2)",
    "rgb(1, 2, 3, 4, 5)",     "rgb(1 2 3 4)",        "rgb(1 2, 3)",        "rgb(1, 2, 3 / 0.5)",            "rgb(1 2 3, 0.5)",       "rgb(none 1 2)",             "rgb(1, 2, 3",          "rgb (1, 2, 3)",
    "rgb(from red r g b)",    "rgb(1px, 2px, 3px)",  "rgb(1deg, 2, 3)",    "RGB(1, 2, 3)",                  "rgb(1, 2, 3) ",         "rgb(1,\n2, 3)",             "rgb(calc(1), 2, 3)",   "rgb(1e2, 2, 3)",
    "rgb(1-2-3)",             "rgb(1 -2 3)",         "rgb(1.2.3.4)",       "rgb(123456789012345678, 2, 3)", "rgb()",                 "rgb(,,)",                   "rgbx(1, 2, 3)",        "hwb(120 10% 20%)",
    "rgb(1, 2, 3))",          "rgb((1, 2, 3)",       "rgb(1% 2% 3% / 4%)", "rgb(+1 +2 +3)",                 "rgb(1 / 2 / 3)",        "hsl(120deg 50% 50%)",       "hsl(120dega 50% 50%)", "color(srgb 1 0 0)",
};

/// A text, and what its value is written as: null for one that `readIn` leaves to the grammar.
const Row = struct { []const u8, ?[]const u8 };

/// Whether `readIn` reads each text to the value that its row says, in `blocks` blocks of memory. (To the grammar's value: it
/// compares the two for every text it reads, properties.checkPlain.)
fn expectReadIn(l: Longhand, blocks: usize, rows: []const Row) !void {
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        const value = try readIn(counting.allocator(), l, row[0]) orelse {
            try testing.expect(row[1] == null);
            continue;
        };
        defer value.release();
        try testing.expectEqual(blocks, counting.allocations);
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try properties.serializeAssigned(l, .{ .value = value }, &text, testing.allocator);
        try testing.expectEqualStrings(row[1] orelse return error.TheGrammarsToRead, text.items);
        // Without memory there is no value, and nothing is left behind.
        for (0..blocks) |fails| {
            var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = fails });
            try testing.expectError(error.OutOfMemory, readIn(none.allocator(), l, row[0]));
        }
    }
}

test "a transform read at one look is its grammar's, and takes one block of memory" {
    try expectReadIn(.transform, 1, &.{
        .{ "translate(10px, 2px)", "translate(10px, 2px)" },
        .{ "translate(10px,2px)", "translate(10px, 2px)" },
        .{ " translate( 10px , -2.5px ) ", null },
        .{ "translate( 10px , -2.5px )", "translate(10px, -2.5px)" },
        .{ "translate(50%)", "translate(50%)" },
        .{ "translate(0, 0)", "translate(0px, 0px)" },
        .{ "translateX(10px)", "translateX(10px)" },
        .{ "TRANSLATEX(10px)", "translateX(10px)" },
        .{ "translate3d(10px, 2px, 0)", "translate3d(10px, 2px, 0px)" },
        .{ "translate3d(10px, 50%, 0px)", "translate3d(10px, 50%, 0px)" },
        .{ "translateZ(0)", "translateZ(0px)" },
        .{ "scale(1.5)", "scale(1.5)" },
        .{ "scale(1.5, 50%)", "scale(1.5, 0.5)" },
        .{ "scale3d(1, 2, 3)", "scale3d(1, 2, 3)" },
        .{ "rotate(45deg)", "rotate(45deg)" },
        .{ "rotate(0)", "rotate(0deg)" },
        .{ "rotate(-0.5deg)", "rotate(-0.5deg)" },
        .{ "rotate3d(1, 0, 0, 45deg)", "rotate3d(1, 0, 0, 45deg)" },
        .{ "skew(10deg, 0)", "skew(10deg, 0deg)" },
        .{ "matrix(1, 0, 0, 1, 10, 20)", "matrix(1, 0, 0, 1, 10, 20)" },
        .{ "matrix3d(1,0,0,0,0,1,0,0,0,0,1,0,10,20,0,1)", "matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 20, 0, 1)" },
        .{ "perspective(100px)", "perspective(100px)" },
        .{ "translate(10px, 2px) scale(1.5) rotate(45deg)", "translate(10px, 2px) scale(1.5) rotate(45deg)" },
        .{ "translate(10px, 2px)scale(2)", "translate(10px, 2px) scale(2)" },
        // The grammar's to read, or to refuse.
        .{ "translate(10px 2px)", null },
        .{ "translate(10px, 2px, 3px)", null },
        .{ "translate(10px,)", null },
        .{ "translate()", null },
        .{ "translate(10px", null },
        .{ "translate(10)", null },
        .{ "translate(1em)", null },
        .{ "translate(calc(1px))", null },
        .{ "translate(var(--x))", null },
        .{ "translate(10px)/", null },
        .{ "translate (10px)", null },
        .{ "translateZ(50%)", null },
        .{ "rotate(5)", null },
        .{ "rotate(5px)", null },
        .{ "rotate(1turn)", null },
        .{ "scale(1px)", null },
        .{ "matrix(1, 0, 0, 1, 10)", null },
        .{ "perspective(-1px)", null },
        .{ "perspective(none)", null },
        .{ "spin(1deg)", null },
        .{ "scale(1) scale(1) scale(1) scale(1) scale(1)", null },
        .{ "(10px)", null },
        .{ ")", null },
    });
}

test "a transform's part by itself is read so too" {
    try expectReadIn(.translate, 1, &.{
        .{ "10px", "10px" },
        .{ "10px 2px", "10px 2px" },
        .{ " -1.5px  50% ", "-1.5px 50%" },
        .{ "10px 2px 3px", "10px 2px 3px" },
        .{ "0", "0px" },
        .{ "0 0 0", "0px" },
        .{ "10px 0", "10px" },
        // The grammar's to read, or to refuse.
        .{ "10px 2px 50%", null },
        .{ "10px 2px 3px 4px", null },
        .{ "10px, 2px", null },
        .{ "10", null },
        .{ "1em", null },
        .{ "10px/2px", null },
        .{ "\t10px", null },
        .{ " ", null },
    });
    try expectReadIn(.scale, 1, &.{
        .{ "1.5", "1.5" },
        .{ "1.5 2", "1.5 2" },
        .{ "50% 2 3", "0.5 2 3" },
        .{ "-1", "-1" },
        .{ "0", "0" },
        .{ "1px", null },
        .{ "1 2 3 4", null },
        .{ "1.5,2", null },
    });
    try expectReadIn(.rotate, 1, &.{
        .{ "45deg", "45deg" },
        .{ "-0.5deg", "-0.5deg" },
        .{ "0deg", "0deg" },
        .{ "0", null },
        .{ "45", null },
        .{ "1turn", null },
        .{ "45deg 45deg", null },
        .{ "0 0 1 45deg", null },
    });
    // The words are read with no block.
    for ([_]Longhand{ .translate, .scale, .rotate, .filter }) |l| try testing.expect((try readIn(testing.failing_allocator, l, "none")).?.isKeyword(.none));
}

test "a filter read at one look is its grammar's, and takes one block of memory" {
    try expectReadIn(.filter, 1, &.{
        .{ "blur(4px)", "blur(4px)" },
        .{ "blur(0)", "blur(0px)" },
        .{ "blur(4px) brightness(1.2)", "blur(4px) brightness(1.2)" },
        .{ " BLUR(4px)brightness(120%)", "blur(4px) brightness(120%)" },
        .{ "grayscale(100%)", "grayscale(100%)" },
        .{ "grayscale(3)", "grayscale(1)" },
        .{ "opacity(0.5)", "opacity(0.5)" },
        .{ "contrast(3)", "contrast(3)" },
        .{ "hue-rotate(90deg)", "hue-rotate(90deg)" },
        .{ "invert(1) sepia(1) saturate(2) opacity(1)", "invert(1) sepia(1) saturate(2) opacity(1)" },
        // The grammar's to read, or to refuse.
        .{ "blur()", null },
        .{ "blur(4)", null },
        .{ "blur(-4px)", null },
        .{ "blur( 4px )", null },
        .{ "blur(1em)", null },
        .{ "blur(4px, 2px)", null },
        .{ "blur (4px)", null },
        .{ "brightness(-1)", null },
        .{ "brightness(1px)", null },
        .{ "hue-rotate(0)", null },
        .{ "hue-rotate(1turn)", null },
        .{ "drop-shadow(1px 1px red)", null },
        .{ "blur(1px) blur(1px) blur(1px) blur(1px) blur(1px)", null },
        .{ "blur(calc(1px))", null },
        .{ "blur(4px))", null },
        .{ "blur((4px)", null },
        .{ "url(#a) blur(4px)", null },
        .{ "4px)", null },
        .{ ")", null },
    });
}

test "a length that is a sum in calc() read at one look is its grammar's, and takes one block of memory" {
    const rows = [_]Row{
        .{ "calc(100% - 10px)", "calc(100% - 10px)" },
        .{ "calc(100% + 10px)", "calc(100% + 10px)" },
        .{ "calc( 50%  -  1.5em )", "calc(50% - 1.5em)" },
        .{ "calc(10px)", "calc(10px)" },
        .{ "calc(1in + 4px)", "calc(100px)" },
        .{ "calc(10px + 1em - 4px)", "calc(1em + 6px)" },
        .{ "calc(10PX - -5px)", "calc(15px)" },
        .{ "calc(1px + 2em - 3% + 4vw)", "calc(-3% + 2em + 1px + 4vw)" },
        .{ "calc(1px - 1px)", "calc(0px)" },
        .{ "calc(0px - 0px)", "calc(0px)" },
        // The grammar's to read, or to refuse.
        .{ "calc(1px + 2em - 3% + 4vw + 5vh)", null },
        .{ "calc(1px + 0)", null },
        .{ "calc(5)", null },
        .{ "calc(1px+ 2px)", null },
        .{ "calc(1px +2px)", null },
        .{ "calc(1px+2px)", null },
        .{ "calc(1px * 2)", null },
        .{ "calc((1px + 2px) * 2)", null },
        .{ "calc(1px + (2px))", null },
        .{ "calc(1px + var(--x))", null },
        .{ "calc(1px + 2foo)", null },
        .{ "calc(1px + 2deg)", null },
        .{ "calc(1px, 2px)", null },
        .{ "calc()", null },
        .{ "calc(+)", null },
        .{ "calc(1px + )", null },
        .{ "calc(1px + 2px))", null },
        .{ "calc(1px) 2px)", null },
        .{ "CALC(1px)", null },
        .{ "calc(1px\t+ 2px)", null },
    };
    for ([_]Longhand{ .left, .width, .margin_top, .font_size }) |l| try expectReadIn(l, 1, &rows);
    // No percentage, and nothing of a property with a number.
    try expectReadIn(.border_top_width, 1, &.{ .{ "calc(1px + 1em)", "calc(1em + 1px)" }, .{ "calc(1px + 1%)", null } });
    for ([_]Longhand{ .line_height, .stroke_width, .opacity, .color, .display }) |l| try expectReadIn(l, 0, &.{.{ "calc(1px + 1em)", null }});
}

test "a font's families read at one look are its grammar's, and take one block of memory" {
    // The grammar's: readIn compares the two for every text it reads (properties.checkPlain).
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "Arial", "Arial" },
        .{ "Arial, sans-serif", "Arial, sans-serif" },
        .{ " Arial ,sans-serif ", "Arial, sans-serif" },
        .{ "\"Helvetica Neue\", Helvetica, 'Segoe UI', Arial, sans-serif", "Helvetica Neue, Helvetica, Segoe UI, Arial, sans-serif" },
        .{ "Helvetica Neue, SERIF", "Helvetica Neue, serif" },
        .{ "-apple-system, BlinkMacSystemFont, system-ui", "-apple-system, BlinkMacSystemFont, system-ui" },
        .{ "\"\"", "\"\"" },
        .{ "\"serif\", 'a, b', \"1st\"", "\"serif\", \"a, b\", \"1st\"" },
        .{ "Foo serif", "Foo serif" },
        .{ "a, b, c, d, e, f, g, h, i, j, k, l", "a, b, c, d, e, f, g, h, i, j, k, l" },
        // The grammar's to read, or to refuse.
        .{ "a, b, c, d, e, f, g, h, i, j, k, l, m", null },
        .{ "Foo  Bar", null },
        .{ "serif Foo", null },
        .{ "inherit", null },
        .{ "default", null },
        .{ "Foo, inherit", null },
        .{ "Foo,", null },
        .{ ", Foo", null },
        .{ "", null },
        .{ " ", null },
        .{ "1st", null },
        .{ "Foo 1st", null },
        .{ "Foo/Bar", null },
        .{ "\"Foo", null },
        .{ "\"Foo' ", null },
        .{ "\"Foo\" Bar", null },
        .{ "F\\6f o", null },
        .{ "\"F\\6f o\"", null },
        .{ "\u{e9}t\u{e9}", null },
        .{ "var(--x)", null },
        .{ "Foo !important", null },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        const value = try readIn(counting.allocator(), .font_family, row[0]) orelse {
            try testing.expect(row[1] == null);
            continue;
        };
        defer value.release();
        try testing.expectEqual(@as(usize, 1), counting.allocations);
        try testing.expectEqualStrings(row[1] orelse return error.TheGrammarsToRead, value.font_family.text);
        var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
        try testing.expectError(error.OutOfMemory, readIn(none.allocator(), .font_family, row[0]));
    }
}

test "a shorthand read at one look gives its longhands what its grammar gives them" {
    // The grammar's: readSet compares the two for every text it reads (properties.checkPlainSet).
    for ([_]struct { Shorthand, []const u8, bool }{
        .{ .margin, "1px", true },
        .{ .margin, "1px 2px", true },
        .{ .margin, "1px 2px 3px", true },
        .{ .margin, "1px  2px 3px  4px", true },
        .{ .margin, "0 auto", true },
        .{ .margin, " 0 auto ", true },
        .{ .margin, "-1em 50%", true },
        .{ .margin, "1px 2px 3px 4px 5px", false },
        .{ .margin, "1px, 2px", false },
        .{ .margin, "", false },
        .{ .margin, " ", false },
        .{ .margin, "inherit", false },
        .{ .margin, "1px inherit", false },
        .{ .margin, "5", false },
        .{ .margin, "calc(1px)", false },
        .{ .padding, "4px 8px", true },
        .{ .padding, "-4px 8px", false },
        .{ .padding, "auto", false },
        .{ .inset, "0", true },
        .{ .inset, "0 auto auto 5px", true },
        .{ .scroll_margin, "1px 2px", true },
        .{ .border_width, "thin 2px", true },
        .{ .border_style, "solid dashed", true },
        .{ .border_color, "red #0af rgb(1, 2, 3) rgba(0, 0, 0, 0.5)", true },
        .{ .margin_inline, "1px", true },
        .{ .margin_inline, "1px auto", true },
        .{ .margin_inline, "1px 2px 3px", false },
        .{ .gap, "4px 8px", true },
        .{ .gap, "normal", true },
        .{ .overflow, "hidden", true },
        .{ .overflow, "hidden scroll", true },
        .{ .overflow, "hidden scroll auto", false },
        .{ .overflow, "none", false },
        .{ .border, "1px solid red", true },
        .{ .border, "red 1px solid", true },
        .{ .border, "solid", true },
        .{ .border, "none", true },
        .{ .border, "0", true },
        .{ .border, "1px solid rgba(0, 0, 0, 0.5)", true },
        .{ .border, "1px solid red blue", false },
        .{ .border, "1px 2px", false },
        .{ .border, "1px solid nothing", false },
        .{ .border, "", false },
        .{ .border_top, "1px solid #0af", true },
        .{ .border_left, "thick double currentcolor", true },
        .{ .outline, "none", true },
        .{ .outline, "2px solid blue", true },
        .{ .outline, "auto", true },
        .{ .outline, "2px 2px", false },
        .{ .flex, "1", true },
        .{ .flex, "0", true },
        .{ .flex, "1 1 0", true },
        .{ .flex, "1 1 0%", true },
        .{ .flex, "0 0 auto", true },
        .{ .flex, "2 1", true },
        .{ .flex, "1 30px", true },
        .{ .flex, "30px 2 3", true },
        .{ .flex, "30px 2", true },
        .{ .flex, "auto", true },
        .{ .flex, "none", true },
        .{ .flex, "content", true },
        .{ .flex, "1 30px 1", false },
        .{ .flex, "1 2 3", false },
        .{ .flex, "1 1 0 0", false },
        .{ .flex, "30px 30px", false },
        .{ .flex, "-1", false },
        .{ .flex, "none 1", false },
        .{ .flex, "", false },
        .{ .background, "red", true },
        .{ .background, "#0af", true },
        .{ .background, "rgba(0, 0, 0, 0.5)", true },
        .{ .background, "transparent", true },
        .{ .background, "none", true },
        .{ .background, "red none", false },
        .{ .background, "NONE", false },
        .{ .background, "0", false },
        .{ .background, "", false },
        .{ .font, "12px serif", false },
    }) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0].name(), row[1] });
        try expectReadSet(0, row[0], row[1], row[2]);
    }
}

/// Whether `text` is read for `s` at one look, in at most `most` blocks of memory: with
/// less there is no set, and nothing is left behind.
fn expectReadSet(most: usize, s: Shorthand, text: []const u8, is_read: bool) !void {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const set = try readSet(counting.allocator(), s, text) orelse return testing.expect(!is_read);
    defer set.release();
    try testing.expect(is_read);
    try testing.expectEqual(most, counting.allocations);
    for (0..most) |fails| {
        var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = fails });
        try testing.expectError(error.OutOfMemory, readSet(none.allocator(), s, text));
    }
}

test "a transition, the radius of corners and a background's gradient are read at one look" {
    // To their grammars' values (properties.checkPlainSet).
    for ([_]struct { Shorthand, usize, []const u8, bool }{
        .{ .transition, 0, "none", true },
        .{ .transition, 0, "all", true },
        .{ .transition, 0, "all 0.3s ease", true },
        .{ .transition, 0, "all 0s ease 0s", true },
        .{ .transition, 0, "0.3s", true },
        .{ .transition, 0, " .3s  ease 1s normal ", true },
        .{ .transition, 0, "none 1s allow-discrete", true },
        .{ .transition, 1, "opacity 0.3s ease", true },
        .{ .transition, 1, "ease opacity 0.3s -1s", true },
        .{ .transition, 1, "transform", true },
        .{ .transition, 1, "-webkit-transform 1s", true },
        .{ .transition, 1, "margin 1s", true },
        .{ .transition, 2, "opacity 300ms", true },
        .{ .transition, 3, "opacity 300ms ease 50ms", true },
        .{ .transition, 2, "all 0.3s ease-in-out", true },
        .{ .transition, 5, "opacity 300ms linear 50ms", true },
        // The grammar's to read, or to refuse.
        .{ .transition, 0, "opacity 0.3s ease, transform 1s", false },
        .{ .transition, 0, "opacity 0.3s cubic-bezier(0, 0, 1, 1)", false },
        .{ .transition, 0, "opacity 0.3s step-end", false },
        .{ .transition, 0, "Opacity 0.3s", false },
        .{ .transition, 0, "opacity 0.3S", false },
        .{ .transition, 0, "opacity 0.3", false },
        .{ .transition, 0, "opacity -0.3s", false },
        .{ .transition, 0, "opacity 1s -0s", false },
        .{ .transition, 0, "opacity 1s 1s 1s", false },
        .{ .transition, 0, "opacity transform 1s", false },
        .{ .transition, 0, "none all", false },
        .{ .transition, 0, "ease ease", false },
        .{ .transition, 0, "ease linear", false },
        .{ .transition, 0, "normal normal", false },
        .{ .transition, 0, "--mine 1s", false },
        .{ .transition, 0, "nothing 1s", false },
        .{ .transition, 0, "inherit", false },
        .{ .transition, 0, "inherit 1s", false },
        .{ .transition, 0, "", false },
        .{ .transition, 0, "  ", false },
        .{ .border_radius, 0, "0", true },
        .{ .border_radius, 1, "10px", true },
        .{ .border_radius, 1, "50%", true },
        .{ .border_radius, 2, "10px 5px", true },
        .{ .border_radius, 3, "1px 2px 3px", true },
        .{ .border_radius, 4, " 1px 2px 3px 4em", true },
        .{ .border_radius, 0, "10px / 5px", false },
        .{ .border_radius, 0, "1px 2px 3px 4px 5px", false },
        .{ .border_radius, 0, "-1px", false },
        .{ .border_radius, 0, "auto", false },
        .{ .border_radius, 0, "10", false },
        .{ .border_radius, 0, "", false },
        .{ .background, 1, "linear-gradient(red, blue)", true },
        .{ .background, 0, "linear-gradient(red, blue) no-repeat", false },
        .{ .background, 0, "url(a.png)", false },
    }) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0].name(), row[2] });
        try expectReadSet(row[1], row[0], row[2], row[3]);
    }
}

test "shadows read at one look are their grammars', and take one block of memory" {
    const both = [_]Row{
        .{ "1px 2px", "1px 2px" },
        .{ "0 1px 2px rgba(0, 0, 0, 0.5)", "rgba(0, 0, 0, 0.5) 0px 1px 2px" },
        .{ "red -1px .5px", "red -1px 0.5px" },
        .{ "1px 1px 2px black, 0 0 1px  #0af ,2px 2px", "black 1px 1px 2px, rgb(0, 170, 255) 0px 0px 1px, 2px 2px" },
        .{ " 1px 1px currentcolor ", "currentcolor 1px 1px" },
        // The grammar's to read, or to refuse.
        .{ "1px", null },
        .{ "1px red", null },
        .{ "1px red 2px", null },
        .{ "red 1px 2px red", null },
        .{ "1px 2px -1px", null },
        .{ "1px 50%", null },
        .{ "1px 2px,", null },
        .{ ", 1px 2px", null },
        .{ "1px 2px none", null },
        .{ "none, 1px 2px", null },
        .{ "calc(1px) 2px", null },
        .{ "1px 2px / 3px", null },
        .{ "1px 1px, 1px 1px, 1px 1px, 1px 1px, 1px 1px", null },
        .{ "1px 5", null },
    };
    for ([_]Longhand{ .box_shadow, .text_shadow }) |l| {
        try expectReadIn(l, 1, &both);
        try testing.expect((try readIn(testing.failing_allocator, l, "none")).?.isKeyword(.none));
    }
    try expectReadIn(.box_shadow, 1, &.{
        .{ "inset 1px 2px 3px 4px red", "red 1px 2px 3px 4px inset" },
        .{ "1px 2px 3px -4px inset", "1px 2px 3px -4px inset" },
        .{ "red inset 1px 2px", "red 1px 2px inset" },
        .{ "red -1px 2em", "red -1px 2em" },
        .{ "inset 1px 2px inset", null },
        .{ "1px inset 2px", null },
        .{ "1px 2px 3px 4px 5px", null },
    });
    try expectReadIn(.text_shadow, 1, &.{ .{ "1px 2px 3px 4px", null }, .{ "inset 1px 2px", null }, .{ "red -1px 2em", null } });
}

test "a gradient read at one look is its grammar's, and takes one block of memory" {
    try expectReadIn(.background_image, 1, &.{
        .{ "linear-gradient(red, blue)", "linear-gradient(red, blue)" },
        .{ "linear-gradient( red , blue )", "linear-gradient(red, blue)" },
        .{ "linear-gradient(red,blue)", "linear-gradient(red, blue)" },
        .{ "linear-gradient(to right, red, blue)", "linear-gradient(to right, red, blue)" },
        .{ "linear-gradient(to bottom, red, blue)", "linear-gradient(red, blue)" },
        .{ "linear-gradient(to top left, red, blue)", "linear-gradient(to left top, red, blue)" },
        .{ "linear-gradient(45deg, red, blue)", "linear-gradient(45deg, red, blue)" },
        .{ "linear-gradient(-22.5deg, rgba(1, 2, 3, 0.5) 10px 20%, #0af 50%, transparent)", "linear-gradient(-22.5deg, rgba(1, 2, 3, 0.5) 10px, rgba(1, 2, 3, 0.5) 20%, rgb(0, 170, 255) 50%, transparent)" },
        .{ "linear-gradient(red 0, currentcolor 100%)", "linear-gradient(red 0px, currentcolor 100%)" },
        .{ "linear-gradient(red)", "linear-gradient(red)" },
        .{ "linear-gradient(tomato, teal)", "linear-gradient(tomato, teal)" },
        // The grammar's to read, or to refuse.
        .{ "linear-gradient(red, 50%, blue)", null },
        .{ "linear-gradient(0, red, blue)", null },
        .{ "linear-gradient(1turn, red, blue)", null },
        .{ "linear-gradient(45deg red, blue)", null },
        .{ "linear-gradient(45deg)", null },
        .{ "linear-gradient(45deg,)", null },
        .{ "linear-gradient(to, red, blue)", null },
        .{ "linear-gradient(to left right, red, blue)", null },
        .{ "linear-gradient(to left top left, red, blue)", null },
        .{ "linear-gradient(to left red, blue)", null },
        .{ "linear-gradient(to left)", null },
        .{ "linear-gradient(in oklab, red, blue)", null },
        .{ "linear-gradient(red, blue 1px 2px 3px)", null },
        .{ "linear-gradient(red, blue auto)", null },
        .{ "linear-gradient(red, blue 5)", null },
        .{ "linear-gradient(red,, blue)", null },
        .{ "linear-gradient(red, )", null },
        .{ "linear-gradient(, red)", null },
        .{ "linear-gradient()", null },
        .{ "linear-gradient(red, blue", null },
        .{ "linear-gradient(red, blue))", null },
        .{ "linear-gradient(red, blue) linear-gradient(red)", null },
        .{ "linear-gradient(red, blue), linear-gradient(red)", null },
        .{ "linear-gradient(red, color-mix(in srgb, red, blue))", null },
        .{ "linear-gradient(a, b, c)", null },
        .{ "linear-gradient(red, red, red, red, red, red, red, red, red)", null },
        .{ "Linear-Gradient(red, blue)", null },
        .{ "radial-gradient(red, blue)", null },
        .{ "repeating-linear-gradient(red, blue)", null },
        .{ "url(a.png)", null },
        .{ ")", null },
    });
}

test "texts of any functions and any parts are read at one look as by their grammars" {
    const pieces = [_][]const u8{
        "translate", "translateX", "translate3d", "scale", "rotate", "skewY", "matrix", "perspective", "rgb",     "rgba",                  "hsl",                 "hsla", "calc", "var",  "(",    "(",      "(",       ")",          ")",
        ")",         ",",          ",",           ", ",    " ",      " ",     " ",      "/",           "0",       "-0",                    "1",                   "2.5",  "-3",   "100",  "50",   "255",    "1e2",     "px",         "px",
        "px",        "%",          "%",           "deg",   "deg",    "em",    "turn",   "solid",       "red",     "none",                  "dashed",              "thin", "auto", "#0af", "\t",   "rgb(1,", "2,3)",    "10px, 2px)", "\\",
        "\u{e9}",    "/**/",       "x",           "serif", "Foo",    "\"",    "'",      "-",           "inherit", "linear-gradient(red, ", "linear-gradient(to ", "left", "blue", "1s",   "20ms", "ease",   "opacity", "all",        "normal",
    };
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var found: usize = 0;
    for (0..60_000) |_| {
        text.clearRetainingCapacity();
        for (0..1 + random.random().uintLessThan(usize, 9)) |_| try text.appendSlice(testing.allocator, pieces[random.random().uintLessThan(usize, pieces.len)]);
        errdefer std.debug.print("{s}\n", .{text.items});
        if (try readIn(testing.allocator, .transform, text.items)) |value| {
            value.release();
            found += 1;
        }
        if (read(.color, text.items) != null) found += 1;
        if (try readIn(testing.allocator, .font_family, text.items)) |value| {
            value.release();
            found += 1;
        }
        for ([_]Shorthand{ .margin, .border, .border_color, .gap, .outline, .flex, .background, .border_radius, .transition }) |s| if (try readSet(testing.allocator, s, text.items)) |set| {
            set.release();
            found += 1;
        };
        if (try readIn(testing.allocator, .background_image, text.items)) |value| {
            value.release();
            found += 1;
        }
    }
    try testing.expect(found > 300);
}

test "a number of any digits is read as the tokenizer reads it" {
    var prng: std.Random.DefaultPrng = .init(0x766);
    const random = prng.random();
    var buffer: [48]u8 = undefined;
    for (0..4000) |_| {
        var writer: std.Io.Writer = .fixed(&buffer);
        if (random.uintLessThan(u8, 4) == 0) try writer.writeByte("+-"[random.uintLessThan(usize, 2)]);
        for (0..random.uintLessThan(usize, 18)) |_| try writer.writeByte('0' + random.uintLessThan(u8, 10));
        if (random.boolean()) {
            try writer.writeByte('.');
            for (0..random.uintLessThan(usize, 18)) |_| try writer.writeByte('0' + random.uintLessThan(u8, 10));
        }
        try writer.writeAll(([_][]const u8{ "px", "%", "em", "" })[random.uintLessThan(usize, 4)]);
        const text = writer.buffered();
        for ([_]Longhand{ .left, .opacity, .z_index }) |l| {
            const plain = read(l, text) orelse continue;
            errdefer std.debug.print("{s}: {s}\n", .{ l.name(), text });
            const whole = try byGrammar(l, text, false) orelse return error.TheGrammarTakesNone;
            defer whole.release();
            switch (plain) {
                .length => |length| try testing.expectEqual(@as(u64, @bitCast(whole.value.length.value)), @as(u64, @bitCast(length.value))),
                .number => |n| try testing.expectEqual(@as(u64, @bitCast(whole.value.number)), @as(u64, @bitCast(n))),
                else => try testing.expect(whole.value.eql(plain)),
            }
        }
    }
}

test "what a script writes over and over is read at one look" {
    for ([_]struct { Longhand, []const []const u8 }{
        .{ .left, &.{ "10px", "-3.5px", "50%", "0", "2em", "auto" } },
        .{ .width, &.{ "10px", "33.3%", "auto", "min-content", "0" } },
        .{ .margin_top, &.{ "-4px", "auto", "1.5rem" } },
        .{ .padding_left, &.{ "4px", "2%" } },
        .{ .border_top_width, &.{ "1px", "thin" } },
        .{ .color, &.{ "red", "#0af", "#a1b2c3", "transparent", "currentcolor", "rgb(1, 2, 3)", "hsl(120, 50%, 50%)" } },
        .{ .background_color, &.{ "blue", "#ffffff80", "rgba(1, 2, 3, 0.5)", "rgb(1 2 3 / 50%)", "hsla(120deg, 50%, 50%, 1)" } },
        .{ .transform, &.{"none"} },
        .{ .opacity, &.{ "0", "0.5", "1", "50%" } },
        .{ .z_index, &.{ "1", "-1", "auto" } },
        .{ .display, &.{ "none", "block", "inline", "flex", "grid", "inline-block" } },
        .{ .visibility, &.{ "hidden", "visible" } },
        .{ .position, &.{ "absolute", "relative", "fixed", "static" } },
        .{ .font_size, &.{ "12px", "1.2em" } },
        .{ .font_weight, &.{ "bold", "700", "normal" } },
        .{ .line_height, &.{ "1.5", "20px", "normal" } },
        .{ .text_align, &.{ "center", "left" } },
    }) |row| for (row[1]) |text| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0].name(), text });
        try testing.expect(read(row[0], text) != null);
    };
    // And not what is no value of theirs, or needs more than its text.
    for ([_]struct { Longhand, []const u8 }{
        .{ .width, "-1px" }, .{ .border_top_width, "5%" },         .{ .opacity, "1px" },  .{ .color, "12px" },
        .{ .left, "5" },     .{ .color, "abc" },                   .{ .left, "inherit" }, .{ .color, "canvastext" },
        .{ .width, "red" },  .{ .left, "1e2px" },                  .{ .z_index, "1.5" },  .{ .font_weight, "0" },
        .{ .left, "10PX " }, .{ .left, "12345678901234567890px" },
    }) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0].name(), row[1] });
        try testing.expect(read(row[0], row[1]) == null);
    }
}
