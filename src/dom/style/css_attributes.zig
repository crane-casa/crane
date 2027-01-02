//! CSSOM 6.6.2: the CSS property attributes of CSSStyleProperties - for each
//! supported CSS property, its camel-cased attribute, its webkit-cased
//! attribute (a -webkit- property's), and its dashed attribute (a property
//! with a "-" in its name) - as one comptime table: each attribute's name and
//! the CSS property its getter and setter pass to getPropertyValue() and
//! setProperty(). The binding defines one accessor per entry (Gecko generates
//! CSS2Properties.webidl from its property list; WebKit generates
//! CSSStyleProperties+PropertyNames.idl), reaching an entry by its index.
//!
//! The supported CSS properties are the style declaration's
//! (CSSStyleDeclaration's supported property names): the longhands, the
//! shorthands and the legacy aliases.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssstyleproperties-interface

const std = @import("std");
const css = @import("css");
const properties = css.properties;

pub const Attribute = struct {
    /// The IDL attribute's name (the property key on the prototype).
    name: [:0]const u8,
    /// The CSS property it stands for.
    property: []const u8,
    /// The same, looked up.
    is: properties.Property,
};

/// CSSOM "CSS property to IDL attribute", optionally with the lowercase
/// first flag: each "-" makes the next character uppercase and is dropped.
fn idlAttribute(comptime property: []const u8, comptime lowercase_first: bool) [:0]const u8 {
    comptime {
        const source = if (lowercase_first) property[1..] else property;
        var out: [source.len:0]u8 = undefined;
        var n: usize = 0;
        var upper = false;
        for (source) |c| {
            if (c == '-') {
                upper = true;
                continue;
            }
            out[n] = if (upper) std.ascii.toUpper(c) else c;
            n += 1;
            upper = false;
        }
        out[n] = 0;
        const final = out;
        return final[0..n :0];
    }
}

const Supported = struct { name: []const u8, is: properties.Property };

const supported_count = properties.lexicographic.len + @typeInfo(properties.Shorthand).@"enum".field_values.len + properties.legacy_alias_names.len;

fn supportedProperties() [supported_count]Supported {
    comptime {
        @setEvalBranchQuota(10_000_000);
        // (Into one array: a list that grows by one is made anew each time.)
        var list: [supported_count]Supported = undefined;
        var n: usize = 0;
        for (properties.lexicographic) |l| {
            list[n] = .{ .name = l.name(), .is = .{ .longhand = l } };
            n += 1;
        }
        for (@typeInfo(properties.Shorthand).@"enum".field_values) |value| {
            const s: properties.Shorthand = @fromBackingInt(@intCast(value));
            list[n] = .{ .name = s.name(), .is = .{ .shorthand = s } };
            n += 1;
        }
        for (properties.legacy_alias_names) |name| {
            list[n] = .{ .name = name, .is = properties.lookup(name).? };
            n += 1;
        }
        return list;
    }
}

/// Every CSS property attribute: each supported property's camel-cased and
/// webkit-cased one, in the properties' order, and then the dashed ones, as
/// CSSOM 6.6.1 has them in three partial interfaces. The three forms never
/// collide (a camel-cased name has no "-", a dashed one does, and only a
/// -webkit- property's lowercase-first name starts "webkit"), and each
/// supported property is listed once, so no name repeats (the test checks).
/// That the dashed ones are together is the binding's: an engine may have no
/// room for all of them on one object (engines/v8/interface.zig, "CSS property
/// attributes").
pub const attributes: []const Attribute = blk: {
    @setEvalBranchQuota(10_000_000);
    var list: [2 * supported_count]Attribute = undefined;
    var count: usize = 0;
    var dashed: [supported_count]Attribute = undefined;
    var dashed_count: usize = 0;
    for (supportedProperties()) |supported| {
        const property = supported.name;
        list[count] = .{ .name = idlAttribute(property, false), .property = property, .is = supported.is };
        count += 1;
        if (std.mem.startsWith(u8, property, "-webkit-")) {
            list[count] = .{ .name = idlAttribute(property, true), .property = property, .is = supported.is };
            count += 1;
        }
        if (std.mem.indexOfScalar(u8, property, '-') != null) {
            dashed[dashed_count] = .{ .name = (property ++ "\x00")[0..property.len :0], .property = property, .is = supported.is };
            dashed_count += 1;
        }
    }
    break :blk list[0..count] ++ dashed[0..dashed_count];
};

test "camel-cased, webkit-cased and dashed attributes" {
    // idlAttribute is comptime-only: the table is built at compile time.
    try std.testing.expectEqualStrings("fontSize", comptime idlAttribute("font-size", false));
    try std.testing.expectEqualStrings("WebkitTransform", comptime idlAttribute("-webkit-transform", false));
    try std.testing.expectEqualStrings("webkitTransform", comptime idlAttribute("-webkit-transform", true));
    try std.testing.expectEqualStrings("color", comptime idlAttribute("color", false));
    var font_size = false;
    var dashed = false;
    var color: usize = 0;
    var webkit = false;
    for (attributes) |a| {
        if (std.mem.eql(u8, a.name, "fontSize")) font_size = std.mem.eql(u8, a.property, "font-size");
        if (std.mem.eql(u8, a.name, "font-size")) dashed = std.mem.eql(u8, a.property, "font-size");
        if (std.mem.eql(u8, a.name, "color")) color += 1;
        if (std.mem.eql(u8, a.name, "webkitTransform")) webkit = std.mem.eql(u8, a.property, "-webkit-transform");
    }
    try std.testing.expect(font_size);
    try std.testing.expect(dashed);
    try std.testing.expectEqual(@as(usize, 1), color);
    try std.testing.expect(webkit);
    // Each stands for the property its name is looked up as.
    for (attributes) |a| try std.testing.expectEqual(properties.lookup(a.property).?, a.is);
    // The dashed ones are the last.
    var seen_dash = false;
    for (attributes) |a| {
        const has_dash = std.mem.indexOfScalar(u8, a.name, '-') != null;
        try std.testing.expect(has_dash or !seen_dash);
        seen_dash = has_dash;
    }
    // No property without a dash has a dashed attribute of its own name twice.
    for (attributes, 0..) |a, i| for (attributes[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a.name, b.name));
}
