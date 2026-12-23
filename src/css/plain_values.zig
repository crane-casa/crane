//! A longhand's value that one look at its text tells (GitHub #766): a number
//! with its unit or alone, one keyword, a color's name or its hex digits.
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

const Longhand = properties.Longhand;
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
            .scroll_padding => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{.auto} },
            .gap => .{ .lengths = .nonnegative, .percentages = true, .keywords = &.{.normal} },
            .opacity => .{ .numbers = .opacity },
            .z_index => .{ .numbers = .integer, .keywords = &.{.auto} },
            .color => .{ .colors = true },
            .display => .{ .display = true },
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
    if (text.len == 0) return null;
    const takes = &takes_of[@backingInt(l)];
    const value = switch (text[0]) {
        '0'...'9', '.', '+', '-' => numeric(takes, text),
        '#' => if (takes.colors) hexColor(text[1..]) else null,
        'a'...'z' => word(takes, text),
        else => null,
    } orelse return null;
    if (builtin.mode == .debug) properties.checkPlain(l, text, value);
    return value;
}

fn numeric(takes: *const Takes, text: []const u8) ?Value {
    var at: usize = @intFromBool(text[0] == '-' or text[0] == '+');
    var digits: u64 = 0;
    const whole = at;
    while (at < text.len and text[at] -% '0' < 10) : (at += 1) digits = digits *% 10 +% (text[at] - '0');
    var count = at - whole;
    var fraction: usize = 0;
    // A point is the number's when a digit follows (CSS Syntax 3 4.3.12).
    if (at + 1 < text.len and text[at] == '.' and text[at + 1] -% '0' < 10) {
        at += 1;
        const first = at;
        while (at < text.len and text[at] -% '0' < 10) : (at += 1) digits = digits *% 10 +% (text[at] - '0');
        fraction = at - first;
        count += fraction;
    }
    // A double holds an integer of this many digits, and this power of ten:
    // their quotient is the number, rounded once, as a parser rounds it.
    if (count == 0 or count > 15) return null;
    var n: f64 = @floatFromInt(digits);
    if (fraction != 0) n /= powers_of_ten[fraction];
    if (text[0] == '-') n = -n;

    const unit = text[at..];
    if (unit.len == 0) return switch (takes.numbers) {
        // 0 is a length without its unit. Another number is one in quirks
        // mode, for the grammar to say.
        .none => if (n == 0 and takes.lengths != .none) .{ .length = Length.px(0) } else null,
        .opacity => .{ .number = n },
        .integer => if (fraction == 0) .{ .integer = @intFromFloat(std.math.clamp(n, std.math.minInt(i32), std.math.maxInt(i32))) } else null,
        .weight => if (n >= 1 and n <= 1000) .{ .number = n } else null,
        .line_height => if (n >= 0) .{ .number = n } else null,
    };
    if (unit.len == 1 and unit[0] == '%') {
        if (takes.numbers == .opacity) return .{ .number = n / 100 };
        if (!takes.percentages) return null;
    } else if (takes.lengths == .none) return null;
    if (takes.lengths == .nonnegative and n < 0) return null;
    // An exponent's `e` begins no unit's name with a digit in it.
    const known: LengthUnit = if (unit.len == 2 and unit[0] == 'p' and unit[1] == 'x') .px else LengthUnit.fromString(unit) orelse return null;
    return .{ .length = Length.init(n, known) };
}

const powers_of_ten = blk: {
    var out: [16]f64 = undefined;
    var power: f64 = 1;
    for (&out) |*slot| {
        slot.* = power;
        power *= 10;
    }
    break :blk out;
};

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
    };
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
        .{ .color, &.{ "red", "#0af", "#a1b2c3", "transparent", "currentcolor" } },
        .{ .background_color, &.{ "blue", "#ffffff80" } },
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
