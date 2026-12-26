//! What the elements of an SVG picture have, for NanoSVG (svg.c): their attributes,
//! and what the drawing's style sheets say of their classes, as one list.
//!
//! NanoSVG reads styles itself, and is given none. It takes each declaration for an
//! attribute, whatever its name is, so a class whose style names the class was read
//! for ever (GitHub #1566, memononen/nanosvg#296); it reads the text of a class
//! again for each element that has it; and which of two values wins depends on where
//! they stand. Here the sheets are read once, and first, for they hold for what
//! stands before them too. A class is the values that it has for the few properties
//! that the library draws, and an element is given one value for each: the one that
//! CSS Cascading 5, 6.1, chooses, with an attribute as SVG 2, 6.6, has it, before
//! every rule.
//!
//! A selector is one class; of one with more in it what stands last is looked at,
//! if that is a class. What stands in an at-rule, as `@media`, is for some other
//! place than a picture.
//!
//! A transform that is none is left out (`isTransform`; GitHub #1573): of one with
//! too few numbers the library takes the rest from what lies on the stack.

const std = @import("std");
const sorting = @import("sorting");
const Allocator = std.mem.Allocator;

/// The properties that NanoSVG draws, by their names. The font's size stands first,
/// for lengths are given in it.
const Property = enum {
    @"font-size",
    display,
    fill,
    @"fill-opacity",
    @"fill-rule",
    opacity,
    @"paint-order",
    @"stop-color",
    @"stop-opacity",
    stroke,
    @"stroke-dasharray",
    @"stroke-dashoffset",
    @"stroke-linecap",
    @"stroke-linejoin",
    @"stroke-miterlimit",
    @"stroke-opacity",
    @"stroke-width",
    transform,
};

/// What an element or a class has for each property.
const Values = struct {
    of: std.EnumArray(Property, Value) = .initFill(.{}),

    const Value = struct {
        text: ?[*:0]const u8 = null,
        weight: u64 = 0,
    };

    /// Which of two values an element has: that of the larger weight, and of equal
    /// ones the later. An attribute has none; a rule has its place in the sheets.
    const own_style = 1 << 40;
    const important = 1 << 41;

    fn set(self: *Values, property: Property, value: Value) void {
        const at = self.of.getPtr(property);
        if (at.text == null or value.weight >= at.weight) at.* = value;
    }

    fn add(self: *Values, other: *const Values) void {
        for (std.enums.values(Property)) |property| {
            const value = other.of.getPtrConst(property);
            if (value.text != null) self.set(property, value.*);
        }
    }

    /// The declarations of a block. Their names and values are ended where they
    /// stand, so `text` is the caller's own, with a byte of its own behind it.
    fn read(self: *Values, text: []u8, weight: u64) void {
        var rest = text;
        while (rest.len != 0) {
            const end = std.mem.indexOfScalar(u8, rest, ';') orelse rest.len;
            const one = rest[0..end];
            rest = rest[@min(end + 1, rest.len)..];
            const colon = std.mem.indexOfScalar(u8, one, ':') orelse continue;
            const name = trimmed(one[0..colon]);
            for (name) |*byte| byte.* = std.ascii.toLower(byte.*);
            const property = std.meta.stringToEnum(Property, name) orelse continue;
            var value = trimmed(one[colon + 1 ..]);
            var with: u64 = weight;
            if (std.mem.lastIndexOfScalar(u8, value, '!')) |mark| {
                if (!std.ascii.eqlIgnoreCase(trimmed(value[mark + 1 ..]), "important")) continue;
                value = trimmed(value[0..mark]);
                with |= important;
            }
            if (value.len == 0) continue;
            if (property == .transform) {
                if (std.ascii.eqlIgnoreCase(value, "none")) value = value[0..0] else if (!isTransform(value, true)) continue;
            }
            value.ptr[value.len] = 0;
            self.set(property, .{ .text = value.ptr[0..value.len :0].ptr, .weight = with });
        }
    }
};

/// One selector of a rule, and which of `Styles.values` its class has.
const Class = struct {
    name: []const u8,
    values: u32,

    fn before(_: void, a: Class, b: Class) bool {
        return switch (std.mem.order(u8, a.name, b.name)) {
            .lt => true,
            .eq => a.values < b.values,
            .gt => false,
        };
    }

    fn compare(name: []const u8, class: Class) std.math.Order {
        return std.mem.order(u8, name, class.name);
    }
};

const white = " \t\r\n\x0c";

fn trimmed(text: []u8) []u8 {
    var from: usize = 0;
    var to = text.len;
    while (from < to and std.mem.indexOfScalar(u8, white, text[from]) != null) from += 1;
    while (to > from and std.mem.indexOfScalar(u8, white, text[to - 1]) != null) to -= 1;
    return text[from..to];
}

/// The styles of one drawing. What it allocates is the decode's, and goes with it
/// (svg.zig).
pub const Styles = struct {
    allocator: Allocator,
    /// The sheet that is being read.
    text: std.ArrayList(u8) = .empty,
    /// How many rules there were before: the place of the next one.
    rules: u32 = 0,
    values: std.ArrayList(Values) = .empty,
    /// By their names, each once, when all sheets are read (`settle`).
    classes: std.ArrayList(Class) = .empty,
    /// The element's own style, and the list that it was given last.
    own: std.ArrayList(u8) = .empty,
    list: std.ArrayList(?[*:0]const u8) = .empty,

    fn addText(self: *Styles, text: []const u8) Allocator.Error!void {
        try self.text.appendSlice(self.allocator, text);
    }

    /// The text until here is a whole sheet: its rules come after those of the sheets
    /// before it.
    fn endSheet(self: *Styles) Allocator.Error!void {
        // A byte behind the last block, which may have no end of its own.
        try self.text.append(self.allocator, 0);
        const text = self.text.items[0 .. self.text.items.len - 1];
        // The classes and their values stand in it from now on.
        self.text = .empty;
        var rest = trimmed(withoutComments(text));
        while (rest.len != 0) : (rest = trimmed(rest)) {
            const other = rest[0] == '@';
            const open = std.mem.indexOfAny(u8, rest, if (other) "{;" else "{") orelse return;
            if (rest[open] == ';') {
                rest = rest[open + 1 ..];
                continue;
            }
            const end = blockEnd(rest, open);
            if (!other) try self.addRule(rest[0..open], rest[open + 1 .. end]);
            rest = rest[@min(end + 1, rest.len)..];
        }
    }

    fn addRule(self: *Styles, selectors: []const u8, block: []u8) Allocator.Error!void {
        self.rules += 1;
        var values: Values = .{};
        values.read(block, self.rules);
        for (values.of.values) |value| {
            if (value.text != null) break;
        } else return;
        const at: u32 = @intCast(self.values.items.len);
        const before = self.classes.items.len;
        var it = std.mem.splitScalar(u8, selectors, ',');
        while (it.next()) |selector| {
            const whole = std.mem.trim(u8, selector, white);
            const last = whole[if (std.mem.lastIndexOfAny(u8, whole, white ++ ">+~")) |i| i + 1 else 0..];
            if (last.len < 2 or last[0] != '.' or std.mem.indexOfAny(u8, last[1..], ".#:[*\\") != null) continue;
            try self.classes.append(self.allocator, .{ .name = last[1..], .values = at });
        }
        if (self.classes.items.len != before) try self.values.append(self.allocator, values);
    }

    /// After the last sheet: the classes in the order of their names, one of each.
    fn settle(self: *Styles) Allocator.Error!void {
        const classes = self.classes.items;
        sorting.unstable(Class, classes, {}, Class.before);
        const rules = self.values.items.len;
        var kept: usize = 0;
        for (classes) |class| {
            if (kept == 0 or !std.mem.eql(u8, classes[kept - 1].name, class.name)) {
                classes[kept] = class;
                kept += 1;
                continue;
            }
            const one = &classes[kept - 1];
            // (A rule's values are those of each of its selectors.)
            if (one.values < rules) {
                const copy = self.values.items[one.values];
                one.values = @intCast(self.values.items.len);
                try self.values.append(self.allocator, copy);
            }
            self.values.items[one.values].add(&self.values.items[class.values]);
        }
        self.classes.shrinkRetainingCapacity(kept);
    }

    /// What an element has: names and values by turns, with a null behind the last
    /// one. The list stands until the next one is asked for. `length` is that of all
    /// that is read for it here, and of what is given to the library.
    fn attributes(self: *Styles, given: [*:null]const ?[*:0]const u8, length: *usize) Allocator.Error![*:null]const ?[*:0]const u8 {
        var values: Values = .{};
        var class: ?[*:0]const u8 = null;
        var style: ?[*:0]const u8 = null;
        var href: ?[*:0]const u8 = null;
        self.list.clearRetainingCapacity();
        // Room for the size of the font.
        try self.list.appendNTimes(self.allocator, null, 2);
        var at: usize = 0;
        while (given[at]) |name| : (at += 2) {
            const value = given[at + 1].?;
            const key = std.mem.span(name);
            length.* += key.len + std.mem.len(value);
            if (std.mem.eql(u8, key, "class")) {
                class = value;
            } else if (std.mem.eql(u8, key, "style")) {
                style = value;
            } else if (std.mem.eql(u8, key, "href")) {
                href = value;
            } else if (std.mem.eql(u8, key, "http://www.w3.org/1999/xlink\x1fhref")) {
                if (href == null) href = value;
            } else if (std.meta.stringToEnum(Property, key)) |property| {
                if (property != .transform or isTransform(std.mem.span(value), false)) values.set(property, .{ .text = value });
            } else if (!std.mem.eql(u8, key, "gradientTransform") or isTransform(std.mem.span(value), false)) {
                try self.list.appendSlice(self.allocator, &.{ name, value });
            }
        }
        if (class) |names| {
            var words = std.mem.tokenizeAny(u8, std.mem.span(names), white);
            while (words.next()) |word| {
                const found = std.sort.binarySearch(Class, self.classes.items, word, Class.compare) orelse continue;
                values.add(&self.values.items[self.classes.items[found].values]);
            }
        }
        if (style) |text| {
            self.own.clearRetainingCapacity();
            try self.own.appendSlice(self.allocator, std.mem.span(text));
            try self.own.append(self.allocator, 0);
            values.read(withoutComments(self.own.items[0 .. self.own.items.len - 1]), Values.own_style);
        }
        // (The library skips the first byte without looking at it.)
        if (href) |it| if (it[0] == '#') try self.list.appendSlice(self.allocator, &.{ "xlink:href", it });
        for (std.enums.values(Property)[1..]) |property| if (values.of.get(property).text) |value| {
            length.* += std.mem.len(value);
            try self.list.appendSlice(self.allocator, &.{ @tagName(property).ptr, value });
        };
        try self.list.append(self.allocator, null);
        const size = values.of.get(.@"font-size").text orelse return self.list.items[2 .. self.list.items.len - 1 :null].ptr;
        self.list.items[0..2].* = .{ @tagName(Property.@"font-size").ptr, size };
        return self.list.items[0 .. self.list.items.len - 1 :null].ptr;
    }
};

/// Whether `text` is a list of transforms, as an attribute has them (SVG 2, 8.5) or
/// a style (CSS Transforms 1, 8), and written so that the library reads what it says.
/// With an error in it, it is as if it was not there. (A style's units are those that
/// the library may skip: pixels and degrees.)
fn isTransform(text: []const u8, in_style: bool) bool {
    const Function = enum { matrix, translate, scale, rotate, skewX, skewY };
    var rest = std.mem.trim(u8, text, white);
    while (rest.len != 0) {
        const open = std.mem.indexOfScalar(u8, rest, '(') orelse return false;
        const function = std.meta.stringToEnum(Function, std.mem.trimEnd(u8, rest[0..open], if (in_style) "" else white)) orelse return false;
        rest = rest[open + 1 ..];
        var count: usize = 0;
        while (true) {
            // Behind the bracket there is a number, and behind a comma.
            rest = std.mem.trimStart(u8, rest, white);
            const number = rest[0..numberLength(rest)];
            if (number.len == 0) return false;
            rest = rest[number.len..];
            count += 1;
            if (in_style) {
                const unit: []const u8 = switch (function) {
                    .matrix, .scale => "",
                    .translate => "px",
                    .rotate, .skewX, .skewY => "deg",
                };
                if (std.mem.startsWith(u8, rest, unit)) {
                    rest = rest[unit.len..];
                } else if (std.mem.indexOfAny(u8, number, "123456789") != null) return false;
            }
            rest = std.mem.trimStart(u8, rest, white);
            if (rest.len == 0) return false;
            if (rest[0] == ')') break;
            if (rest[0] == ',') rest = rest[1..] else if (in_style) return false;
        }
        switch (function) {
            .matrix => if (count != 6) return false,
            .translate, .scale => if (count > 2) return false,
            .rotate => if (count != 1 and (count != 3 or in_style)) return false,
            .skewX, .skewY => if (count != 1) return false,
        }
        rest = std.mem.trimStart(u8, rest[1..], white);
        if (!in_style and rest.len != 0 and rest[0] == ',') {
            rest = std.mem.trimStart(u8, rest[1..], white);
            if (rest.len == 0) return false;
        }
    }
    return true;
}

/// How long the number is that `text` begins with, 0 where there is none.
fn numberLength(text: []const u8) usize {
    var at: usize = @intFromBool(text.len != 0 and (text[0] == '+' or text[0] == '-'));
    const whole = digits(text[at..]);
    at += whole;
    if (at < text.len and text[at] == '.') {
        const part = digits(text[at + 1 ..]);
        if (part != 0) at += 1 + part else if (whole == 0) return 0;
    } else if (whole == 0) return 0;
    if (at < text.len and (text[at] == 'e' or text[at] == 'E')) {
        const sign: usize = @intFromBool(at + 1 < text.len and (text[at + 1] == '+' or text[at + 1] == '-'));
        const exponent = digits(text[at + 1 + sign ..]);
        if (exponent != 0) at += 1 + sign + exponent;
    }
    return at;
}

fn digits(text: []const u8) usize {
    for (text, 0..) |byte, i| if (!std.ascii.isDigit(byte)) return i;
    return text.len;
}

/// `text` without its comments, moved together where it stands. One without an end
/// goes to the end of the text (CSS Syntax 3, 4.3.2), and each is a white space, for
/// what stands on its sides is no one word.
fn withoutComments(text: []u8) []u8 {
    var to = std.mem.indexOf(u8, text, "/*") orelse return text;
    var from = to;
    while (true) {
        const end = std.mem.indexOfPos(u8, text, from + 2, "*/") orelse return text[0..to];
        text[to] = ' ';
        to += 1;
        const next = std.mem.indexOfPos(u8, text, end + 2, "/*") orelse text.len;
        std.mem.copyForwards(u8, text[to..], text[end + 2 .. next]);
        to += next - (end + 2);
        if (next == text.len) return text[0..to];
        from = next;
    }
}

/// Where the block that begins at `open` ends: at its `}`, or with the text.
fn blockEnd(text: []const u8, open: usize) usize {
    var depth: usize = 0;
    for (text[open..], open..) |byte, i| switch (byte) {
        '{' => depth += 1,
        '}' => {
            depth -= 1;
            if (depth == 0) return i;
        },
        else => {},
    };
    return text.len;
}

// What svg.c calls (svg_styles.h). A 0 or a null says that there was no memory.

export fn crane_svg_sheet_text(styles: *Styles, text: [*]const u8, len: c_int) callconv(.c) c_int {
    return @intFromBool(if (styles.addText(text[0..@intCast(len)])) true else |_| false);
}

export fn crane_svg_sheet_end(styles: *Styles) callconv(.c) c_int {
    return @intFromBool(if (styles.endSheet()) true else |_| false);
}

export fn crane_svg_sheets_read(styles: *Styles) callconv(.c) c_int {
    return @intFromBool(if (styles.settle()) true else |_| false);
}

export fn crane_svg_attributes(styles: *Styles, given: [*:null]const ?[*:0]const u8, length: *usize) callconv(.c) ?[*:null]const ?[*:0]const u8 {
    return styles.attributes(given, length) catch null;
}
