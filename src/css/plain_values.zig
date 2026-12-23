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
const properties = @import("properties.zig");
const values = @import("style_values.zig");

const Longhand = properties.Longhand;
const Value = values.Value;

/// The value `text` gives `l`, whichever way it is written: it holds nothing
/// that is counted, and neither quirks mode nor a base URL changes it.
pub fn read(l: Longhand, text: []const u8) ?Value {
    _ = l;
    _ = text;
    return null;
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
                .number => |number| try testing.expectEqual(@as(u64, @bitCast(whole.value.number)), @as(u64, @bitCast(number))),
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
