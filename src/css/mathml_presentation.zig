//! The attributes of MathML's elements that are presentational hints (MathML Core 2.1.4 to 2.1.6, 3.2.2, 3.2.5, 3.3.6): each says a value of a CSS property, in
//! a grammar of its own that is smaller than the property's. A value that is none of those says nothing.
//!
//! The other attributes of its elements (`lspace`, `linethickness`, `minsize` and their like) are no property's: the layout asks for them
//! (platform.LayoutMath).

const std = @import("std");
const dropping = @import("dropping");
const properties = @import("properties.zig");
const Allocator = std.mem.Allocator;
const Assignment = properties.Assignment;

/// The property of `attribute` on an element of MathML's called `element`; null for one that is no such hint there.
pub fn lookup(element: []const u8, attribute: []const u8) ?properties.Property {
    const map = std.StaticStringMap([]const u8).initComptime(.{
        .{ "dir", "direction" },      .{ "mathcolor", "color" },        .{ "mathbackground", "background-color" },
        .{ "mathsize", "font-size" }, .{ "scriptlevel", "math-depth" }, .{ "displaystyle", "math-style" },
    });
    if (map.get(attribute)) |name| return properties.lookup(name);
    const eql = std.mem.eql;
    if (eql(u8, element, "mi") and eql(u8, attribute, "mathvariant")) return properties.lookup("text-transform");
    if (eql(u8, attribute, "width") and (eql(u8, element, "mspace") or eql(u8, element, "mpadded"))) return properties.lookup("width");
    if (eql(u8, element, "mspace") and (eql(u8, attribute, "height") or eql(u8, attribute, "depth"))) return properties.lookup("height");
    return null;
}

/// Adds what `attribute` says with `text` to `out`, whose values are the caller's then; false for nothing. `beside`: what the other one of `height` and `depth` says, for
/// an mspace has both in one property.
pub fn parse(options: properties.ParseOptions, element: []const u8, attribute: []const u8, text: []const u8, beside: ?[]const u8, out: *std.ArrayList(Assignment)) Allocator.Error!bool {
    const property = lookup(element, attribute) orelse return false;
    const isWord = std.ascii.eqlIgnoreCase;
    const eql = std.mem.eql;
    // 2.1.4: "an ASCII case-insensitive match to ltr or rtl".
    if (eql(u8, attribute, "dir")) return said(options, property, if (isWord(text, "ltr")) "ltr" else if (isWord(text, "rtl")) "rtl" else return false, out);
    // 2.1.6: "an ASCII case-insensitive match to true is mapped to normal while an ASCII case-insensitive match to false is mapped to compact".
    if (eql(u8, attribute, "displaystyle")) return said(options, property, if (isWord(text, "true")) "normal" else if (isWord(text, "false")) "compact" else return false, out);
    // 3.2.2: "an ASCII case-insensitive match of normal. In that case ... setting the element's text-transform property to none."
    if (eql(u8, attribute, "mathvariant")) return said(options, property, if (isWord(text, "normal")) "none" else return false, out);
    if (eql(u8, attribute, "scriptlevel")) {
        var storage: [64]u8 = undefined;
        return said(options, property, depthOf(text, &storage) orelse return false, out);
    }
    // 2.1.5: "a valid <length-percentage>", which no word of `font-size` is.
    if (eql(u8, attribute, "mathsize")) return length(options, property, text, .with_percentages, out);
    if (eql(u8, attribute, "mathcolor") or eql(u8, attribute, "mathbackground")) return said(options, property, text, out);
    const own = try isLength(options, property, text);
    if (eql(u8, attribute, "width")) return if (own) said(options, property, text, out) else false;
    // 3.2.5: "If both the height and depth attributes are present, valid and not a percentage then they are used as a presentational hint setting the element's
    // height property to the concatenation of the strings "calc(", the height attribute value, " + ", the depth attribute value, and ")". If only one of
    // these attributes is present, valid and not a percentage then it is treated as a presentational hint setting the element's height property".
    const other = beside orelse return if (own) said(options, property, text, out) else false;
    const has_other = try isLength(options, property, other);
    if (!own or !has_other) return if (own) said(options, property, text, out) else if (has_other) said(options, property, other, out) else false;
    const both = try std.fmt.allocPrint(options.allocator, "calc({s} + {s})", .{ text, other });
    defer options.allocator.free(both);
    return said(options, property, both, out);
}

/// 2.1.6: "value +<U>, -<U> or <U> where <U> is an unsigned-integer ... respectively mapped to add(<U>) add(<-U>) and <U>", as a value of `math-depth`.
fn depthOf(text: []const u8, storage: *[64]u8) ?[]const u8 {
    const is_step = text.len != 0 and (text[0] == '+' or text[0] == '-');
    const digits = if (is_step) text[1..] else text;
    if (digits.len == 0) return null;
    for (digits) |c| if (!std.ascii.isDigit(c)) return null;
    // (One that no i32 has comes to the largest, as in the property.)
    const number = std.fmt.parseInt(i32, digits, 10) catch std.math.maxInt(i32);
    if (!is_step) return std.fmt.bufPrint(storage, "{d}", .{number}) catch null;
    return std.fmt.bufPrint(storage, "add({s}{d})", .{ if (text[0] == '-') "-" else "", number }) catch null;
}

fn said(options: properties.ParseOptions, property: properties.Property, value: []const u8, out: *std.ArrayList(Assignment)) Allocator.Error!bool {
    return properties.parseDeclaration(options, property, value, out);
}

const Percentages = enum { with_percentages, without };

/// `text` where it is a length, and not one of the words that the property has beside lengths.
fn length(options: properties.ParseOptions, property: properties.Property, text: []const u8, percentages: Percentages, out: *std.ArrayList(Assignment)) Allocator.Error!bool {
    const before = out.items.len;
    if (!try properties.parseDeclaration(options, property, text, out)) return false;
    for (out.items[before..]) |*one| {
        const is_one = one.value == .value and switch (one.value.value) {
            .length => |own| percentages == .with_percentages or own.unit != .percent,
            .calculation => |own| percentages == .with_percentages or own.typ.hint == null,
            else => false,
        };
        if (is_one) continue;
        for (out.items[before..]) |*all| all.value.release();
        dropping.from(out, before);
        return false;
    }
    return true;
}

fn isLength(options: properties.ParseOptions, property: properties.Property, text: []const u8) Allocator.Error!bool {
    var found: std.ArrayList(Assignment) = .empty;
    defer {
        for (found.items) |*one| one.value.release();
        found.deinit(options.allocator);
    }
    return length(options, property, text, .without, &found);
}

const testing = std.testing;

fn expectHint(expected: ?[]const u8, element: []const u8, attribute: []const u8, text: []const u8, beside: ?[]const u8) !void {
    var found: std.ArrayList(Assignment) = .empty;
    defer {
        for (found.items) |*one| one.value.release();
        found.deinit(testing.allocator);
    }
    const is_said = try parse(.{ .allocator = testing.allocator }, element, attribute, text, beside, &found);
    try testing.expectEqual(expected != null, is_said);
    const wanted = expected orelse return testing.expectEqual(@as(usize, 0), found.items.len);
    try testing.expectEqual(@as(usize, 1), found.items.len);
    var written: std.ArrayList(u8) = .empty;
    defer written.deinit(testing.allocator);
    try properties.serializeAssigned(found.items[0].longhand, found.items[0].value, &written, testing.allocator);
    try testing.expectEqualStrings(wanted, written.items);
}

test "an attribute of a formula says what its grammar has, and no other value of the property" {
    try expectHint("rtl", "mrow", "dir", "RtL", null);
    try expectHint(null, "mrow", "dir", "auto", null);
    try expectHint("normal", "mstyle", "displaystyle", "TRUE", null);
    try expectHint("compact", "mstyle", "displaystyle", "false", null);
    try expectHint(null, "mstyle", "displaystyle", " true", null);
    try expectHint("2", "mstyle", "scriptlevel", "2", null);
    try expectHint("add(1)", "mstyle", "scriptlevel", "+1", null);
    try expectHint("add(-3)", "mstyle", "scriptlevel", "-3", null);
    try expectHint(null, "mstyle", "scriptlevel", "+-1", null);
    try expectHint(null, "mstyle", "scriptlevel", "1.5", null);
    try expectHint(null, "mstyle", "scriptlevel", "", null);
    try expectHint("none", "mi", "mathvariant", "Normal", null);
    try expectHint(null, "mi", "mathvariant", "bold", null);
    try expectHint(null, "mn", "mathvariant", "normal", null);
    try expectHint("2em", "mi", "mathsize", "2em", null);
    try expectHint("150%", "mi", "mathsize", "150%", null);
    try expectHint(null, "mi", "mathsize", "big", null);
    try expectHint(null, "mi", "mathsize", "larger", null);
    try expectHint(null, "mi", "mathsize", "math", null);
}

test "an mspace is as high as its height and its depth together, and no percentage counts" {
    try expectHint("5px", "mspace", "width", " 5px ", null);
    try expectHint(null, "mspace", "width", "50%", null);
    try expectHint(null, "mspace", "width", "auto", null);
    try expectHint(null, "mrow", "width", "5px", null);
    try expectHint("5px", "mspace", "height", "5px", null);
    try expectHint("calc(8px)", "mspace", "height", "5px", "3px");
    try expectHint("5px", "mspace", "height", "5px", "30%");
    try expectHint("3px", "mspace", "height", "thick", "3px");
    try expectHint(null, "mspace", "height", "10%", "30%");
    try expectHint(null, "mpadded", "height", "5px", null);
}
