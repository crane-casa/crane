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
    /// A number alone, by what it is to the property.
    numbers: enum(u8) { none, opacity, integer, weight, line_height } = .none,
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
            .line_height => .{ .lengths = .nonnegative, .percentages = true, .numbers = .line_height, .keywords = &.{.normal} },
            .letter_spacing => .{ .lengths = .any, .percentages = true, .keywords = &.{.normal} },
            .signed_length => .{ .lengths = .any },
            .scroll_padding => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{.auto} },
            .gap => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{.normal} },
            .opacity => .{ .numbers = .opacity },
            .z_index => .{ .numbers = .integer, .keywords = &.{.auto} },
            .color => .{ .colors = true },
            .display => .{ .display = true },
            .transform_list => .{ .keywords = &.{.none} },
            else => .{},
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

/// `read`, and a transform's functions or a font's families, which take one block
/// of `allocator`: one reference, the caller's.
pub fn readIn(allocator: std.mem.Allocator, l: Longhand, text: []const u8) std.mem.Allocator.Error!?Value {
    const value: Value = switch (l) {
        .transform => if (text.len != 0 and text[text.len - 1] == ')')
            .{ .transform_list = try box_transform_values.readPlain(allocator, text) orelse return null }
        else
            return read(l, text),
        .font_family => .{ .font_family = try font_family.readPlain(allocator, text) orelse return null },
        else => return read(l, text),
    };
    if (builtin.mode == .debug) properties.checkPlain(l, text, value);
    return value;
}

/// What a shorthand's text gives its longhands, each one's value read as `read`
/// reads a longhand's: nothing here is counted.
pub const Set = struct {
    values: [4]Value,
    /// Which of them each of the shorthand's longhands has, in their order; those
    /// past its end have their initial values (`border` resets `border-image`).
    of: []const u8,

    pub inline fn valueAt(self: *const Set, l: Longhand, index: usize) Value {
        return if (index < self.of.len) self.values[self.of[index]] else l.info().initial;
    }
};

/// The values `text` gives the longhands of `s`: of a shorthand for the sides of a
/// box, one to four of them (properties.fourSides, twoSides), and of a border's or
/// one of its sides', a width, a style and a color in any order (borderSide). Null
/// for another shorthand, and where one part is none that `read` takes.
pub fn readSet(s: Shorthand, text: []const u8) ?Set {
    const set = switch (s) {
        .margin, .padding, .scroll_margin, .scroll_padding, .inset, .border_width, .border_style, .border_color => sides(s, text, 4),
        .margin_block, .margin_inline, .padding_block, .padding_inline, .inset_block, .inset_inline, .gap => sides(s, text, 2),
        .border, .border_top, .border_right, .border_bottom, .border_left => border(s, text),
        else => null,
    } orelse return null;
    if (builtin.mode == .debug) properties.checkPlainSet(s, text, &set);
    return set;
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
    set.of = switch (count) {
        1 => &[4]u8{ 0, 0, 0, 0 },
        2 => &[4]u8{ 0, 1, 0, 1 },
        3 => &[4]u8{ 0, 1, 2, 1 },
        4 => &[4]u8{ 0, 1, 2, 3 },
        else => return null,
    }[0..most];
    return set;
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
    const decimal = tokenizer.Decimal.at(text) orelse return null;
    const n = decimal.value;
    const unit = text[decimal.len..];
    if (unit.len == 0) return switch (takes.numbers) {
        // 0 is a length without its unit. Another number is one in quirks
        // mode, for the grammar to say.
        .none => if (n == 0 and takes.lengths != .none) .{ .length = Length.px(0) } else null,
        .opacity => .{ .number = n },
        .integer => if (decimal.is_integer) .{ .integer = @intFromFloat(std.math.clamp(n, std.math.minInt(i32), std.math.maxInt(i32))) } else null,
        .weight => if (n >= 1 and n <= 1000) .{ .number = n } else null,
        .line_height => if (n >= 0) .{ .number = n } else null,
    };
    if (unit.len == 1 and unit[0] == '%') {
        if (takes.numbers == .opacity) return .{ .number = n / 100 };
        if (!takes.percentages) return null;
    } else if (takes.lengths == .none) return null;
    if (takes.lengths == .nonnegative and n < 0) return null;
    const known: LengthUnit = if (unit.len == 2 and unit[0] == 'p' and unit[1] == 'x') .px else LengthUnit.fromString(unit) orelse return null;
    return .{ .length = Length.init(n, known) };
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
    for (std.meta.tags(Longhand)) |l| for (texts) |text| {
        const plain = read(l, text) orelse continue;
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
    };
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

test "a transform read at one look is its grammar's, and takes one block of memory" {
    // The grammar's: readIn compares the two for every text it reads (properties.checkPlain).
    for ([_]struct { []const u8, ?[]const u8 }{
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
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        const value = try readIn(counting.allocator(), .transform, row[0]) orelse {
            try testing.expect(row[1] == null);
            continue;
        };
        defer value.release();
        try testing.expectEqual(@as(usize, 1), counting.allocations);
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try properties.serializeAssigned(.transform, .{ .value = value }, &text, testing.allocator);
        try testing.expectEqualStrings(row[1] orelse return error.TheGrammarsToRead, text.items);
        // Without memory there is no value, and nothing is left behind.
        var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
        try testing.expectError(error.OutOfMemory, readIn(none.allocator(), .transform, row[0]));
    }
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
        .{ .background, "red", false },
        .{ .font, "12px serif", false },
    }) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ row[0].name(), row[1] });
        try testing.expectEqual(row[2], readSet(row[0], row[1]) != null);
    }
}

test "texts of any functions and any parts are read at one look as by their grammars" {
    const pieces = [_][]const u8{
        "translate", "translateX", "translate3d", "scale", "rotate", "skewY", "matrix", "perspective", "rgb",     "rgba", "hsl",    "hsla", "calc", "var",  "(",  "(",      "(",    ")",          ")",
        ")",         ",",          ",",           ", ",    " ",      " ",     " ",      "/",           "0",       "-0",   "1",      "2.5",  "-3",   "100",  "50", "255",    "1e2",  "px",         "px",
        "px",        "%",          "%",           "deg",   "deg",    "em",    "turn",   "solid",       "red",     "none", "dashed", "thin", "auto", "#0af", "\t", "rgb(1,", "2,3)", "10px, 2px)", "\\",
        "\u{e9}",    "/**/",       "x",           "serif", "Foo",    "\"",    "'",      "-",           "inherit",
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
        for ([_]Shorthand{ .margin, .border, .border_color, .gap }) |s| if (readSet(s, text.items) != null) {
            found += 1;
        };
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
