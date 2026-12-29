//! What a counter's value is written as (CSS Counter Styles 3 2.2, "generate a counter representation"): in the predefined styles of its sections
//! 6 and 7, in those of a page's @counter-style rules and in symbols(). The text of counter(), of counters() and of a list item's marker.
//!
//! The predefined styles are rules in the specification, and so they are here (counter_styles.css), each compiled when it is first used. Blink
//! keeps a sheet of them as well (predefined_counter_styles.css); Gecko has a table in its counter style manager (CounterStyleManager.cpp),
//! WebKit a sheet too (counterStyles.css). The four Chinese longhand styles and ethiopic-numeric are algorithms in the specification.

const std = @import("std");
const descriptors = @import("counter_style_descriptors.zig");
const properties = @import("properties.zig");
const rules = @import("rules.zig");
const tokens = @import("tokenizer.zig");
const Allocator = std.mem.Allocator;
const Data = descriptors.Data;

/// CSS Lists 3 4 lets a browser bound the values of counters: 32 bits in Blink, Gecko and WebKit, and here.
pub const Value = i32;

/// A representation of more characters is the fallback style's: some systems repeat a symbol as often as a page's number says (2.2 asks for
/// sixty at the least).
const longest = 2048;

const Weighted = struct { weight: u32, symbol: []const u8 };

const System = union(enum) {
    cyclic,
    numeric,
    alphabetic,
    symbolic,
    additive,
    /// With the value that the first symbol is for.
    fixed: i64,
    chinese: *const Chinese,
    ethiopic,
};

/// A counter style with its descriptors read (3.1 to 3.7).
const Style = struct {
    system: System = .symbolic,
    symbols: []const []const u8 = &.{},
    additive: []const Weighted = &.{},
    /// Around the representation of a value below zero.
    negative: [2][]const u8 = .{ "-", "" },
    prefix: []const u8 = "",
    suffix: []const u8 = ". ",
    /// Null for `auto`: what the system can write.
    ranges: ?[]const [2]i64 = null,
    pad: Weighted = .{ .weight = 0, .symbol = "" },
    fallback: []const u8 = "decimal",
    /// How an additive system goes on past 9,999.
    myriads: ?*const Myriads = null,
    /// It is `disclosure-closed`, or extends that: its symbol points where the lines run (6.3).
    points: bool = false,

    /// Whether the value is in the style's range (3.5).
    fn includes(self: *const Style, value: Value) bool {
        const ranges = self.ranges orelse return switch (self.system) {
            .cyclic, .numeric, .fixed => true,
            .alphabetic, .symbolic, .ethiopic => value >= 1,
            .additive => value >= 0,
            .chinese => true,
        };
        return for (ranges) |range| {
            if (value >= range[0] and value <= range[1]) break true;
        } else false;
    }

    /// Steps 3 to 5 of 2.2, into `out`. False where the system has no representation of the value, or one that is too long.
    fn write(self: *const Style, out: *std.ArrayList(u8), allocator: Allocator, value: Value) Allocator.Error!bool {
        const signs = switch (self.system) {
            .cyclic, .fixed => false,
            else => true,
        };
        const signed = value < 0 and signs;
        if (signed) try out.appendSlice(allocator, self.negative[0]);
        const start = out.items.len;
        if (!try self.writeInitial(out, allocator, value)) return false;
        const length = characters(out.items[start..]);
        const sign = if (signed) characters(self.negative[0]) + characters(self.negative[1]) else 0;
        const missing = self.pad.weight -| @as(u32, @intCast(@min(length + sign, longest)));
        if (length + missing * characters(self.pad.symbol) > longest) return false;
        for (0..missing) |_| try out.insertSlice(allocator, start, self.pad.symbol);
        if (signed) try out.appendSlice(allocator, self.negative[1]);
        return true;
    }

    /// The initial representation of the value, or of its magnitude where the style has a sign for it (3.1).
    fn writeInitial(self: *const Style, out: *std.ArrayList(u8), allocator: Allocator, value: Value) Allocator.Error!bool {
        const count: u32 = @intCast(self.symbols.len);
        var rest: u32 = @abs(value);
        switch (self.system) {
            .cyclic => {
                if (count == 0) return false;
                try out.appendSlice(allocator, self.symbols[@intCast(@mod(@as(i64, value) - 1, count))]);
            },
            .fixed => |first| {
                const at = @as(i64, value) - first;
                if (at < 0 or at >= count) return false;
                try out.appendSlice(allocator, self.symbols[@intCast(at)]);
            },
            .symbolic => {
                if (count == 0 or rest == 0) return false;
                const times = (rest - 1) / count + 1;
                if (times > longest) return false;
                for (0..times) |_| try out.appendSlice(allocator, self.symbols[(rest - 1) % count]);
            },
            .alphabetic, .numeric => {
                const bijective = self.system == .alphabetic;
                if (count < 2 or bijective and rest == 0) return false;
                var digits: [32]u32 = undefined;
                var len: usize = 0;
                while (rest != 0 or len == 0) : (len += 1) {
                    if (bijective) rest -= 1;
                    digits[len] = rest % count;
                    rest /= count;
                }
                while (len != 0) {
                    len -= 1;
                    try out.appendSlice(allocator, self.symbols[digits[len]]);
                }
            },
            .additive => {
                if (self.myriads) |myriads| if (rest > 9999) return myriads.write(self, out, allocator, rest);
                for (self.additive) |pair| {
                    if (rest == 0) {
                        // Zero has a symbol of its own, or none.
                        if (value != 0) break;
                        if (pair.weight != 0) continue;
                        try out.appendSlice(allocator, pair.symbol);
                        return true;
                    }
                    if (pair.weight == 0 or pair.weight > rest) continue;
                    const times = rest / pair.weight;
                    if (times > longest) return false;
                    for (0..times) |_| try out.appendSlice(allocator, pair.symbol);
                    rest -= times * pair.weight;
                }
                return rest == 0 and value != 0;
            },
            .chinese => |set| try set.write(out, allocator, rest),
            .ethiopic => try writeEthiopic(out, allocator, rest),
        }
        return true;
    }
};

/// How many there are as a reader counts them, for `pad` ("grapheme clusters", 3.6).
fn characters(text: []const u8) usize {
    const letters = std.unicode.utf8CountCodepoints(text) catch return text.len;
    if (letters == text.len) return letters;
    var clusters = @import("intl").segmenter.GraphemeIterator.init(text);
    var count: usize = 0;
    while (clusters.next() != null) count += 1;
    return count;
}

/// The Japanese and the Korean styles past 9,999 (7.1.2, which is optional): each group of four digits as the style writes it alone, with the sign of the ten thousands or of the hundred millions behind it.
///
/// Chrome and Safari have such a range for some of the seven styles, Firefox for none; here all have it.
const Myriads = struct {
    marks: [2][]const u8,
    /// Between two groups.
    space: []const u8 = "",
    /// The ten thousand has no digit of one before its sign: 萬 (but 一億).
    drops_one: bool = false,

    fn write(self: *const Myriads, style: *const Style, out: *std.ArrayList(u8), allocator: Allocator, value: u32) Allocator.Error!bool {
        const start = out.items.len;
        for ([_]u32{ 100_000_000, 10_000, 1 }, 0..) |unit, i| {
            const group = value / unit % 10_000;
            if (group == 0) continue;
            if (out.items.len != start) try out.appendSlice(allocator, self.space);
            if (!(self.drops_one and i == 1 and group == 1 and value < 100_000_000) and !try style.writeInitial(out, allocator, @intCast(group))) return false;
            if (i < 2) try out.appendSlice(allocator, self.marks[1 - i]);
        }
        return true;
    }

    const all = [_]struct { []const u8, Myriads }{
        .{ "japanese-informal", .{ .marks = .{ "万", "億" } } },
        .{ "japanese-formal", .{ .marks = .{ "萬", "億" } } },
        .{ "korean-hangul-formal", .{ .marks = .{ "만", "억" }, .space = " " } },
        .{ "korean-hanja-informal", .{ .marks = .{ "萬", "億" }, .space = " ", .drops_one = true } },
        .{ "korean-hanja-formal", .{ .marks = .{ "萬", "億" }, .space = " " } },
    };

    fn of(name: []const u8) ?*const Myriads {
        for (&all) |*known| if (std.mem.eql(u8, known[0], name)) return &known[1];
        return null;
    }
};

const decimal: Style = .{ .system = .numeric, .symbols = &.{ "0", "1", "2", "3", "4", "5", "6", "7", "8", "9" } };

/// The characters of a Chinese longhand style (7.1.1.3).
const Chinese = struct {
    digits: [10][]const u8,
    /// Of the tens, the hundreds and the thousands.
    markers: [3][]const u8,
    /// Of the ten thousands and of the hundred millions.
    groups: [2][]const u8,
    informal: bool,
    minus: []const u8,

    /// The algorithm's steps 1 and 3 to 6, and those of 7.1.2 past 9,999, which is optional (Chrome and Safari have it too).
    fn write(self: *const Chinese, out: *std.ArrayList(u8), allocator: Allocator, value: u32) Allocator.Error!void {
        if (value == 0) return out.appendSlice(allocator, self.digits[0]);
        const start = out.items.len;
        var zero = false;
        for ([_]u32{ 100_000_000, 10_000, 1 }, 0..) |size, g| {
            const group = value / size % 10_000;
            for ([_]u32{ 1000, 100, 10, 1 }, 0..) |unit, i| {
                const digit = group / unit % 10;
                if (digit == 0) {
                    // Trailing zeros go, and others come to one.
                    zero = out.items.len != start;
                    continue;
                }
                if (zero) try out.appendSlice(allocator, self.digits[0]);
                zero = false;
                // Ten to nineteen are written without the one of the ten.
                if (!(self.informal and unit == 10 and group < 20)) try out.appendSlice(allocator, self.digits[digit]);
                if (unit != 1) try out.appendSlice(allocator, self.markers[2 - i]);
            }
            if (group == 0 or g == 2) continue;
            try out.appendSlice(allocator, self.groups[1 - g]);
            // (Those behind the last digit of a group are trailing ones.)
            zero = false;
        }
    }

    const informal_digits: [10][]const u8 = .{ "零", "一", "二", "三", "四", "五", "六", "七", "八", "九" };
    const simplified_informal: Chinese = .{ .digits = informal_digits, .markers = .{ "十", "百", "千" }, .groups = .{ "万", "亿" }, .informal = true, .minus = "负" };
    const traditional_informal: Chinese = .{ .digits = informal_digits, .markers = .{ "十", "百", "千" }, .groups = .{ "萬", "億" }, .informal = true, .minus = "負" };
    const simplified_formal: Chinese = .{ .digits = .{ "零", "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖" }, .markers = .{ "拾", "佰", "仟" }, .groups = .{ "万", "亿" }, .informal = false, .minus = "负" };
    const traditional_formal: Chinese = .{ .digits = .{ "零", "壹", "貳", "參", "肆", "伍", "陸", "柒", "捌", "玖" }, .markers = .{ "拾", "佰", "仟" }, .groups = .{ "萬", "億" }, .informal = false, .minus = "負" };

    fn style(comptime set: *const Chinese) Style {
        return .{ .system = .{ .chinese = set }, .negative = .{ set.minus, "" }, .suffix = "、", .fallback = "cjk-decimal" };
    }
};

/// 7.2: groups of two digits, each with the sign of its place behind it.
fn writeEthiopic(out: *std.ArrayList(u8), allocator: Allocator, value: u32) Allocator.Error!void {
    if (value == 1) return out.appendSlice(allocator, "፩");
    var groups: [5]u32 = undefined;
    var len: usize = 0;
    var rest = value;
    while (rest != 0) : (rest /= 100) {
        groups[len] = rest % 100;
        len += 1;
    }
    var i = len;
    while (i > 0) {
        i -= 1;
        const group = groups[i];
        const odd = i % 2 == 1;
        if (!(group == 0 or group == 1 and (i == len - 1 or odd))) {
            if (group >= 10) try appendCharacter(out, allocator, @intCast(0x1372 + group / 10 - 1));
            if (group % 10 != 0) try appendCharacter(out, allocator, @intCast(0x1369 + group % 10 - 1));
        }
        if (odd) {
            if (group != 0) try out.appendSlice(allocator, "፻");
        } else if (i != 0) try out.appendSlice(allocator, "፼");
    }
}

fn appendCharacter(out: *std.ArrayList(u8), allocator: Allocator, character: u21) Allocator.Error!void {
    var bytes: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(character, &bytes) catch return;
    try out.appendSlice(allocator, bytes[0..len]);
}

const by_algorithm = [_]struct { []const u8, Style }{
    .{ "simp-chinese-informal", Chinese.style(&Chinese.simplified_informal) },
    .{ "simp-chinese-formal", Chinese.style(&Chinese.simplified_formal) },
    .{ "trad-chinese-informal", Chinese.style(&Chinese.traditional_informal) },
    .{ "cjk-ideographic", Chinese.style(&Chinese.traditional_informal) },
    .{ "trad-chinese-formal", Chinese.style(&Chinese.traditional_formal) },
    .{ "ethiopic-numeric", .{ .system = .ethiopic, .suffix = "/ " } },
};

/// The rules of the predefined styles.
const predefined_rules = @embedFile("counter_styles.css");

/// The predefined styles that no rule of a page redefines (3).
const not_redefined = [_][]const u8{ "decimal", "disc", "circle", "square", "disclosure-open", "disclosure-closed" };

/// The counter styles that a document's texts use, each compiled once. What it hands out stands until `deinit`.
pub const Styles = struct {
    arena: std.heap.ArenaAllocator,
    compiled: std.ArrayList(Entry) = .empty,
    page: ?Page = null,
    /// Where the lines run that the next value is written on.
    pointer: Pointer = .right,

    const Entry = struct { name: []const u8, scope: u64, style: *const Style };

    pub const Pointer = enum { right, left, down, up };

    /// The page's own @counter-style rules.
    pub const Page = struct {
        context: *anyopaque,
        /// The one that `name` means in the tree `scope` (CSS Scoping 1 3.5, tree-scoped names); null for none.
        find: *const fn (context: *anyopaque, name: []const u8, scope: u64) ?*const Data,
    };

    pub fn init(allocator: Allocator, page: ?Page) Styles {
        return .{ .arena = .init(allocator), .page = page };
    }

    pub fn deinit(self: *Styles) void {
        self.arena.deinit();
    }

    /// Adds to `out` what `value` is written as in the style `name` - a name or a symbols() - that a declaration in the tree `scope` names. An
    /// unknown style is `decimal` (2.2 step 1).
    pub fn write(self: *Styles, out: *std.ArrayList(u8), allocator: Allocator, value: Value, name: []const u8, scope: u64) Allocator.Error!void {
        return self.writeIn(out, allocator, value, try self.styleOf(name, scope, 0) orelse &decimal, scope);
    }

    /// The same with the style's prefix and suffix around it: the text of a list item's marker (CSS Lists 3 3.4).
    pub fn writeMarker(self: *Styles, out: *std.ArrayList(u8), allocator: Allocator, value: Value, name: []const u8, scope: u64) Allocator.Error!void {
        const style = try self.styleOf(name, scope, 0) orelse &decimal;
        try out.appendSlice(allocator, style.prefix);
        try self.writeIn(out, allocator, value, style, scope);
        try out.appendSlice(allocator, style.suffix);
    }

    fn writeIn(self: *Styles, out: *std.ArrayList(u8), allocator: Allocator, value: Value, first: *const Style, scope: u64) Allocator.Error!void {
        var style = first;
        const start = out.items.len;
        // 3.7: a style whose fallbacks come round to it falls back to decimal, which writes every value.
        for (0..16) |_| {
            if (style.points) return out.appendSlice(allocator, switch (self.pointer) {
                .right => "\u{25B8}",
                .left => "\u{25C2}",
                .down => "\u{25BE}",
                .up => "\u{25B4}",
            });
            if (style.includes(value) and try style.write(out, allocator, value)) return;
            out.shrinkRetainingCapacity(start);
            style = try self.styleOf(style.fallback, scope, 0) orelse &decimal;
        }
        _ = try decimal.write(out, allocator, value);
    }

    /// The style, compiled now if it was not; null where none has the name. `depth`: how many styles extend one another down to it.
    fn styleOf(self: *Styles, name: []const u8, scope: u64, depth: usize) Allocator.Error!?*const Style {
        for (self.compiled.items) |entry| if (entry.scope == scope and std.mem.eql(u8, entry.name, name)) return entry.style;
        const a = self.arena.allocator();
        const style = try a.create(Style);
        style.* = try self.compile(a, name, scope, depth) orelse return null;
        try self.compiled.append(a, .{ .name = try a.dupe(u8, name), .scope = scope, .style = style });
        return style;
    }

    fn compile(self: *Styles, a: Allocator, name: []const u8, scope: u64, depth: usize) Allocator.Error!?Style {
        if (std.mem.eql(u8, name, "decimal")) return decimal;
        if (std.mem.startsWith(u8, name, "symbols(")) return try anonymous(a, name);
        const redefined = for (not_redefined) |fixed| {
            if (std.mem.eql(u8, name, fixed)) break false;
        } else true;
        if (redefined) if (self.page) |page| if (page.find(page.context, name, scope)) |data| return try self.fromData(a, data, scope, depth);
        for (by_algorithm) |known| if (std.mem.eql(u8, known[0], name)) return known[1];
        const text = ruleText(name) orelse return null;
        var parsed = try rules.parseStyleSheetContents(self.arena.child_allocator, text);
        defer parsed.deinit();
        var data = try descriptors.fromOwn(self.arena.child_allocator, &parsed.items[0]) orelse return null;
        defer data.deinit();
        var style = try self.fromData(a, &data, scope, depth);
        style.myriads = Myriads.of(name);
        style.points = std.mem.eql(u8, name, "disclosure-closed");
        if (style.myriads != null) style.ranges = &.{.{ std.math.minInt(Value), std.math.maxInt(Value) }};
        return style;
    }

    /// Whether the page's style `name` extends itself, by others or none: "all of the counter styles participating in the cycle must be treated as if they were extending the decimal counter style
    /// instead" (3.1.7). One that extends one of them is not among them.
    fn isInRing(self: *const Styles, name: []const u8, scope: u64) bool {
        const page = self.page orelse return false;
        var at = name;
        for (0..64) |_| {
            const data = page.find(page.context, at, scope) orelse return false;
            const system = data.get(.system);
            if (!std.mem.startsWith(u8, system, "extends ")) return false;
            at = std.mem.trim(u8, system["extends ".len..], " ");
            if (std.mem.eql(u8, at, name)) return true;
        }
        return false;
    }

    /// The style that a rule defines (3). Of a descriptor that is a calculation without a value here, the initial one stands.
    fn fromData(self: *Styles, a: Allocator, data: *const Data, scope: u64, depth: usize) Allocator.Error!Style {
        var style: Style = .{};
        var words: std.mem.TokenIterator(u8, .scalar) = std.mem.tokenizeScalar(u8, data.get(.system), ' ');
        const system = std.meta.stringToEnum(descriptors.Algorithm, words.next() orelse "symbolic") orelse .symbolic;
        switch (system) {
            // 3.1.7: what it leaves out is as in the other one, or as in `decimal` where that is not there.
            .extends => style = if (depth < 32 and !self.isInRing(data.name, scope)) (try self.styleOf(words.next() orelse "decimal", scope, depth + 1) orelse &decimal).* else decimal,
            .fixed => style.system = .{ .fixed = std.fmt.parseInt(i64, words.next() orelse "1", 10) catch 1 },
            inline else => |tag| style.system = @field(System, @tagName(tag)),
        }
        if (data.get(.symbols).len != 0 and system != .extends) style.symbols = try symbolsOf(a, data.get(.symbols));
        if (data.get(.additive_symbols).len != 0 and system != .extends) style.additive = try weightedOf(a, data.get(.additive_symbols));
        if (data.get(.negative).len != 0) {
            const both = try symbolsOf(a, data.get(.negative));
            style.negative = .{ if (both.len > 0) both[0] else "", if (both.len > 1) both[1] else "" };
        }
        if (data.get(.prefix).len != 0) style.prefix = try firstOf(a, data.get(.prefix));
        if (data.get(.suffix).len != 0) style.suffix = try firstOf(a, data.get(.suffix));
        if (data.get(.fallback).len != 0) style.fallback = try a.dupe(u8, data.get(.fallback));
        if (data.get(.pad).len != 0) {
            const pads = try weightedOf(a, data.get(.pad));
            if (pads.len != 0) style.pad = pads[0];
        }
        if (data.get(.range).len != 0) style.ranges = try rangesOf(a, data.get(.range));
        return style;
    }
};

/// The rule of the predefined style `name`.
fn ruleText(name: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, predefined_rules, '\n');
    const at = "@counter-style ";
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, at)) continue;
        const rest = line[at.len..];
        if (rest.len > name.len and rest[name.len] == ' ' and std.mem.startsWith(u8, rest, name)) return line;
    }
    return null;
}

/// symbols() (4): an anonymous style whose suffix is a space.
fn anonymous(a: Allocator, text: []const u8) Allocator.Error!Style {
    var inner = text["symbols(".len..];
    if (std.mem.endsWith(u8, inner, ")")) inner = inner[0 .. inner.len - 1];
    var style: Style = .{ .suffix = " " };
    inline for (.{ "cyclic", "numeric", "alphabetic", "symbolic", "fixed" }) |system| if (std.mem.startsWith(u8, inner, system ++ " ")) {
        style.system = if (comptime std.mem.eql(u8, system, "fixed")) .{ .fixed = 1 } else @field(System, system);
        inner = inner[system.len..];
        break;
    };
    style.symbols = try symbolsOf(a, inner);
    return style;
}

/// The strings and identifiers of `text`, in their order (3.8); an image, which no browser has here, is nothing.
fn symbolsOf(a: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var stream = properties.Stream.init(text);
    while (!stream.atEnd()) if (try symbolOf(a, stream.next())) |symbol| try out.append(a, symbol);
    return out.items;
}

fn symbolOf(a: Allocator, token: tokens.Token) Allocator.Error!?[]const u8 {
    return switch (token.token_type) {
        .string => try tokens.decode(a, token.stringContents()),
        .ident => try tokens.decode(a, token.value),
        else => null,
    };
}

fn firstOf(a: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const all = try symbolsOf(a, text);
    return if (all.len != 0) all[0] else "";
}

/// Pairs of a number and a symbol: `additive-symbols`, and `pad`, which is one.
fn weightedOf(a: Allocator, text: []const u8) Allocator.Error![]const Weighted {
    var out: std.ArrayList(Weighted) = .empty;
    var stream = properties.Stream.init(text);
    var weight: ?u32 = null;
    while (!stream.atEnd()) {
        const token = stream.next();
        if (token.token_type == .number) {
            weight = @trunc(std.math.clamp(token.numeric_value orelse 0, 0, std.math.maxInt(i32)));
        } else if (try symbolOf(a, token)) |symbol| if (weight) |number| {
            try out.append(a, .{ .weight = number, .symbol = symbol });
            weight = null;
        };
    }
    return out.items;
}

/// `range`: null for `auto`.
fn rangesOf(a: Allocator, text: []const u8) Allocator.Error!?[]const [2]i64 {
    var out: std.ArrayList([2]i64) = .empty;
    var stream = properties.Stream.init(text);
    var bounds: [2]i64 = undefined;
    var known: usize = 0;
    while (!stream.atEnd()) {
        const token = stream.next();
        bounds[known] = switch (token.token_type) {
            .ident => if (std.mem.eql(u8, token.value, "infinite")) (if (known == 0) std.math.minInt(i64) else std.math.maxInt(i64)) else return null,
            .number => @trunc(std.math.clamp(token.numeric_value orelse 0, std.math.minInt(i32), std.math.maxInt(i32))),
            .comma => continue,
            else => return null,
        };
        known += 1;
        if (known < 2) continue;
        known = 0;
        try out.append(a, bounds);
    }
    return out.items;
}

const testing = std.testing;

fn expectWritten(styles: *Styles, name: []const u8, value: Value, want: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try styles.write(&out, testing.allocator, value, name, 0);
    testing.expectEqualStrings(want, out.items) catch |err| {
        std.debug.print("{d} in {s}\n", .{ value, name });
        return err;
    };
}

test "a value in each kind of predefined style" {
    var styles: Styles = .init(testing.allocator, null);
    defer styles.deinit();
    for ([_]struct { []const u8, Value, []const u8 }{
        .{ "decimal", 0, "0" },                              .{ "decimal", 120, "120" },           .{ "decimal", -7, "-7" },
        .{ "decimal", std.math.minInt(i32), "-2147483648" }, .{ "decimal-leading-zero", 7, "07" }, .{ "decimal-leading-zero", 100, "100" },
        .{ "decimal-leading-zero", -7, "-7" },               .{ "lower-alpha", 1, "a" },           .{ "lower-alpha", 26, "z" },
        .{ "lower-alpha", 27, "aa" },                        .{ "lower-latin", 703, "aaa" },       .{ "upper-alpha", 0, "0" },
        .{ "upper-latin", -3, "-3" },                        .{ "lower-roman", 4, "iv" },          .{ "upper-roman", 1994, "MCMXCIV" },
        .{ "upper-roman", 4000, "4000" },                    .{ "upper-roman", 0, "0" },
        .{ "disc", 5, "•" },
        .{ "square", -5, "▪" },
        .{ "disclosure-open", 1, "▾" },
        .{ "arabic-indic", 98, "٩٨" },
        .{ "khmer", 10, "១០" },
        .{ "cjk-decimal", 120, "一二〇" },
        .{ "cjk-decimal", -1, "-1" },
        .{ "hebrew", 15, "טו" },
        .{ "hebrew", 116, "קטז" },
        .{ "georgian", 19999, "ჵჰშჟთ" },
        .{ "cjk-earthly-branch", 12, "亥" },
        .{ "cjk-earthly-branch", 13, "一三" },
        .{ "japanese-informal", 0, "〇" },
        .{ "japanese-informal", 111, "百十一" },
        .{ "japanese-formal", -10, "マイナス壱拾" },
        .{ "korean-hangul-formal", 21, "이십일" },
        .{ "korean-hangul-formal", -12345, "마이너스 일만 이천삼백사십오" },
        .{ "korean-hanja-informal", 10001, "萬 一" },
        .{ "korean-hanja-informal", 100000000, "一億" },
        .{ "korean-hanja-informal", 110000000, "一億 千萬" },
        .{ "japanese-informal", 100010100, "一億一万百" },
        .{ "japanese-formal", 1000000, "壱百萬" },
        .{ "nothing-of-the-kind", 3, "3" },
    }) |case| try expectWritten(&styles, case[0], case[1], case[2]);
}

test "the Chinese longhand styles and ethiopic-numeric, as their algorithms give them" {
    var styles: Styles = .init(testing.allocator, null);
    defer styles.deinit();
    for ([_]struct { []const u8, Value, []const u8 }{
        .{ "simp-chinese-informal", 0, "零" },
        .{ "simp-chinese-informal", 10, "十" },
        .{ "simp-chinese-informal", 19, "十九" },
        .{ "simp-chinese-informal", 20, "二十" },
        .{ "simp-chinese-informal", 101, "一百零一" },
        .{ "simp-chinese-informal", 110, "一百一十" },
        .{ "simp-chinese-informal", 1001, "一千零一" },
        .{ "simp-chinese-informal", 1111, "一千一百一十一" },
        .{ "simp-chinese-formal", 1111, "壹仟壹佰壹拾壹" },
        .{ "simp-chinese-formal", 10, "壹拾" },
        .{ "trad-chinese-formal", -23, "負貳拾參" },
        .{ "trad-chinese-informal", -11, "負十一" },
        .{ "cjk-ideographic", 9000, "九千" },
        .{ "simp-chinese-informal", 10000, "一万" },
        .{ "simp-chinese-informal", 10010, "一万零十" },
        .{ "simp-chinese-informal", 100001000, "一亿零一千" },
        .{ "trad-chinese-informal", 100100000, "一億零十萬" },
        .{ "trad-chinese-informal", 110000000, "一億一千萬" },
        .{ "simp-chinese-formal", -2147483648, "负贰拾壹亿肆仟柒佰肆拾捌万叁仟陆佰肆拾捌" },
        .{ "ethiopic-numeric", 1, "፩" },
        .{ "ethiopic-numeric", 100, "፻" },
        .{ "ethiopic-numeric", 78010092, "፸፰፻፩፼፺፪" },
        .{ "ethiopic-numeric", 0, "0" },
    }) |case| try expectWritten(&styles, case[0], case[1], case[2]);
}

test "symbols() of each system, and what it falls back to" {
    var styles: Styles = .init(testing.allocator, null);
    defer styles.deinit();
    for ([_]struct { []const u8, Value, []const u8 }{
        .{ "symbols(cyclic \"○\" \"●\")", 3, "○" },
        .{ "symbols(\"*\" \"†\")", 3, "**" },
        .{ "symbols(\"*\" \"†\")", 4, "††" },
        .{ "symbols(\"*\")", 2049, "2049" },
        .{ "symbols(fixed \"a\" \"b\")", 2, "b" },
        .{ "symbols(fixed \"a\" \"b\")", 3, "3" },
        .{ "symbols(numeric \"0\" \"1\")", 5, "101" },
        .{ "symbols(alphabetic \"a\" \"b\")", 5, "ba" },
    }) |case| try expectWritten(&styles, case[0], case[1], case[2]);
}

const TestPage = struct {
    data: []Data,

    fn find(context: *anyopaque, name: []const u8, scope: u64) ?*const Data {
        const self: *TestPage = @ptrCast(@alignCast(context));
        if (scope != 0) return null;
        for (self.data) |*data| if (std.mem.eql(u8, data.name, name)) return data;
        return null;
    }
};

fn testRules(sheet: []const u8, data: *std.ArrayList(Data)) !void {
    var parsed = try rules.parseStyleSheetContents(testing.allocator, sheet);
    defer parsed.deinit();
    for (parsed.items) |*rule| try data.append(testing.allocator, (try descriptors.fromParsed(testing.allocator, rule)).?);
}

test "a page's own rules: each descriptor, extends, rings of them, and a name that a rule may not have" {
    var data: std.ArrayList(Data) = .empty;
    defer {
        for (data.items) |*one| one.deinit();
        data.deinit(testing.allocator);
    }
    try testRules(
        \\@counter-style signed { system: numeric; symbols: "0" "1" "2"; negative: "(" ")"; prefix: "<"; suffix: ">"; pad: 4 "_"; }
        \\@counter-style some { system: extends upper-roman; range: 2 4, 10 infinite; fallback: lower-alpha; suffix: "! "; }
        \\@counter-style thumbs { system: fixed 5; symbols: A B; fallback: some; }
        \\@counter-style one { system: extends other; suffix: "1"; }
        \\@counter-style other { system: extends one; suffix: "2"; }
        \\@counter-style beside { system: extends one; prefix: "0"; }
        \\@counter-style marked { system: alphabetic; symbols: a\0304  a\0301; pad: 3 o; suffix: ""; }
        \\@counter-style lower-roman { system: cyclic; symbols: "r"; }
        \\@counter-style round { system: fixed; symbols: "x"; fallback: again; }
        \\@counter-style again { system: fixed; symbols: "y"; fallback: round; }
        \\@counter-style dice { system: additive; additive-symbols: 6 "⚅", 5 "⚄", 1 "⚀"; }
        \\@counter-style long { system: symbolic; symbols: "z"; }
    , &data);
    var page: TestPage = .{ .data = data.items };
    var styles: Styles = .init(testing.allocator, .{ .context = &page, .find = TestPage.find });
    defer styles.deinit();
    for ([_]struct { []const u8, Value, []const u8 }{
        .{ "signed", 5, "__12" }, .{ "signed", -5, "(12)" },                  .{ "signed", -1, "(_1)" },  .{ "some", 3, "III" },        .{ "some", 1, "a" },
        .{ "some", 5, "e" },      .{ "some", 12, "XII" },                     .{ "thumbs", 6, "B" },      .{ "thumbs", 3, "III" },      .{ "thumbs", 1, "a" },
        .{ "one", 12, "12" },     .{ "other", 12, "12" },                     .{ "lower-roman", 4, "r" }, .{ "round", 1, "x" },         .{ "round", 2, "2" },
        .{ "dice", 17, "⚅⚅⚄" },
        .{ "dice", 0, "0" },      .{ "long", 60, &@as([60]u8, @splat('z')) }, .{ "long", 2049, "2049" },  .{ "upper-roman", 3, "III" },
    }) |case| try expectWritten(&styles, case[0], case[1], case[2]);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    for ([_]struct { []const u8, Value, []const u8 }{
        .{ "signed", 1, "<___1>" },            .{ "some", 1, "a! " },                 .{ "decimal", 9, "9. " },
        .{ "one", 1, "11" },                   .{ "other", 1, "12" },                 .{ "beside", 1, "011" },
        .{ "marked", 4, "oa\u{304}a\u{301}" },
        .{ "disc", 1, "• " },
        .{ "cjk-decimal", 1, "一、" },
        .{ "unknown", 2, "2. " },              .{ "symbols(cyclic \"-\")", 2, "- " },
        .{ "ethiopic-numeric", 2, "፪/ " },
    }) |case| {
        out.clearRetainingCapacity();
        try styles.writeMarker(&out, testing.allocator, case[1], case[0], 0);
        try testing.expectEqualStrings(case[2], out.items);
    }
}

test "every predefined name has a style" {
    var styles: Styles = .init(testing.allocator, null);
    defer styles.deinit();
    for (descriptors.predefined) |name| try testing.expect(try styles.styleOf(name, 0, 0) != null);
}
