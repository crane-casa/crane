//! CSS Conditional 5 6.1: a size feature of a container query, parsed once and
//! worked out for the content box of a query container - and which other sizes of
//! it the same answers hold for, so that a container which grows by a pixel has
//! nothing asked again in it (Blink keeps each query's result with the container
//! and evaluates them anew: ContainerQueryEvaluator::SizeContainerChanged; the
//! two sizes between which none of them turns are less to keep and to compare).
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const math = @import("math_values.zig");
const substitution = @import("substitution.zig");
const Truth = @import("if_function.zig").Truth;
const Allocator = std.mem.Allocator;

/// A query container's content box, in px.
pub const Size = struct { width: f64 = 0, height: f64 = 0 };

/// The axes of a container that a query asks of, or that its container-type
/// has a size on.
pub const Axes = packed struct(u4) {
    width: bool = false,
    height: bool = false,
    inline_size: bool = false,
    block_size: bool = false,

    pub fn any(self: Axes) bool {
        return self != Axes{};
    }

    /// The physical ones in a container whose lines run from top to bottom, or not.
    pub fn physical(self: Axes, vertical: bool) struct { width: bool, height: bool } {
        return .{
            .width = self.width or if (vertical) self.block_size else self.inline_size,
            .height = self.height or if (vertical) self.inline_size else self.block_size,
        };
    }

    pub fn with(self: Axes, other: Axes) Axes {
        return @bitCast(@as(u4, @bitCast(self)) | @as(u4, @bitCast(other)));
    }
};

/// Sizes that differ by less are one: what a layout adds up in another order
/// comes out a few bits apart. (Blink: a LayoutUnit's 1/64.)
const tolerance = 1.0 / 1024.0;

/// What a container's width, or its height, may be for what was asked of it to
/// have the same answers.
pub const Range = struct {
    /// More than this, and less than that.
    above: f64 = -std.math.inf(f64),
    below: f64 = std.math.inf(f64),
    /// No other size has them: it was a part of a length, or is what it was
    /// compared with.
    one: bool = false,

    /// `size` was compared with `value`.
    pub fn compared(self: *Range, size: f64, value: f64) void {
        if (std.math.isNan(value)) return;
        if (@abs(size - value) <= 2 * tolerance) {
            self.one = true;
        } else if (value < size) {
            self.above = @max(self.above, value + tolerance);
        } else self.below = @min(self.below, value - tolerance);
    }

    /// Whether the size may go from `was` to `now`.
    pub fn holds(self: Range, was: f64, now: f64) bool {
        return was == now or !self.one and now > self.above and now < self.below;
    }
};

pub const Feature = enum {
    width,
    height,
    inline_size,
    block_size,
    aspect_ratio,
    orientation,

    const names = std.StaticStringMap(Feature).initComptime(.{
        .{ "width", .width },
        .{ "height", .height },
        .{ "inline-size", .inline_size },
        .{ "block-size", .block_size },
        .{ "aspect-ratio", .aspect_ratio },
        .{ "orientation", .orientation },
    });

    pub fn axes(self: Feature) Axes {
        return switch (self) {
            .width => .{ .width = true },
            .height => .{ .height = true },
            .inline_size => .{ .inline_size = true },
            .block_size => .{ .block_size = true },
            .aspect_ratio, .orientation => .{ .width = true, .height = true },
        };
    }
};

pub const Relation = enum {
    less,
    less_or_equal,
    equal,
    greater_or_equal,
    greater,

    /// The one that the feature has to the value when the value is on the left.
    fn turned(self: Relation) Relation {
        return switch (self) {
            .less => .greater,
            .less_or_equal => .greater_or_equal,
            .equal => .equal,
            .greater_or_equal => .less_or_equal,
            .greater => .less,
        };
    }

    /// Whether `size` has it to `value`: two that are one (`near`) are equal.
    fn holds(self: Relation, size: f64, value: f64, near: bool) bool {
        return switch (self) {
            .less => size < value and !near,
            .less_or_equal => size < value or near,
            .equal => near,
            .greater_or_equal => size > value or near,
            .greater => size > value and !near,
        };
    }
};

/// What a feature is compared with.
const Operand = union(enum) {
    /// A length as it was written, or 0.
    dimension: math.Numeric,
    /// A ratio of two plain numbers.
    ratio: f64,
    /// Any other: a math function, or a var() of the container. A ratio's too.
    text: []const u8,
};

const Test = struct { relation: Relation, operand: Operand };

/// One <size-feature>.
pub const Question = struct {
    feature: Feature,
    asks: union(enum) {
        /// Whether it is anything (Media Queries 4 2.4.2, the boolean context).
        any,
        compare: struct { first: Test, second: ?Test = null },
        portrait: bool,
    },

    pub fn axes(self: *const Question) Axes {
        return self.feature.axes();
    }

    /// `self` of `container`, which answers with
    /// - `size() Size`, its content box;
    /// - `vertical() bool`, whether its lines run from top to bottom;
    /// - `length(text) !?f64` and `number(text) !?f64`, what `text` is there: a
    ///   length in px, a number; null where it is none;
    /// - `resolve(math.Numeric) ?f64`, the same of one length;
    /// - `substitute(text) !?[]const u8`, `text` with its var() replaced;
    /// - `range(horizontal: bool) ?*Range`, where it keeps what other sizes of
    ///   it would answer.
    pub fn evaluate(self: *const Question, container: anytype) !Truth {
        const size: Size = container.size();
        const width = switch (self.feature) {
            .width => true,
            .height => false,
            .inline_size => !container.vertical(),
            .block_size => container.vertical(),
            .aspect_ratio, .orientation => return self.ofBoth(container, size),
        };
        const length = if (width) size.width else size.height;
        const range: ?*Range = container.range(width);
        switch (self.asks) {
            .any => {
                if (range) |r| r.compared(length, 0);
                return truth(length != 0);
            },
            .compare => |compare| {
                var all = true;
                for ([_]?Test{ compare.first, compare.second }) |entry| {
                    const one = entry orelse continue;
                    const value = switch (one.operand) {
                        .dimension => |d| container.resolve(d),
                        .ratio => null,
                        .text => |text| try container.length(text),
                    } orelse return .unknown;
                    if (range) |r| r.compared(length, value);
                    if (!one.relation.holds(length, value, @abs(length - value) <= tolerance)) all = false;
                }
                return truth(all);
            },
            .portrait => return .unknown,
        }
    }

    /// 6.1.5 and 6.1.6, of the width and the height: any other of either may
    /// have another answer.
    fn ofBoth(self: *const Question, container: anytype, size: Size) !Truth {
        for ([_]bool{ true, false }) |horizontal| if (container.range(horizontal)) |range| {
            range.one = true;
        };
        switch (self.asks) {
            .any => return truth(self.feature == .orientation or size.width != 0 and size.height != 0),
            // "portrait when the value of the height container feature is greater
            // than or equal to the value of the width container feature."
            .portrait => |portrait| return truth((size.height >= size.width or @abs(size.height - size.width) <= tolerance) == portrait),
            .compare => |compare| {
                var all = true;
                for ([_]?Test{ compare.first, compare.second }) |entry| {
                    const one = entry orelse continue;
                    const value = switch (one.operand) {
                        .dimension => return .unknown,
                        .ratio => |ratio| ratio,
                        .text => |text| try ratioOf(container, text),
                    } orelse return .unknown;
                    if (std.math.isNan(value)) return .unknown;
                    if (!one.relation.holds(quotient(size.width, size.height), value, @abs(size.width - value * size.height) <= tolerance)) all = false;
                }
                return truth(all);
            },
        }
    }

    /// <ratio>: two numbers that are not negative, or one of 1.
    fn ratioOf(container: anytype, text: []const u8) !?f64 {
        const plain = try container.substitute(text) orelse return null;
        const slash = slashOf(plain);
        const over = try sideOf(container, plain[0 .. slash orelse plain.len]) orelse return null;
        const under = if (slash) |at| try sideOf(container, plain[at + 1 ..]) orelse return null else 1;
        return quotient(over, under);
    }

    /// One of them: what is calculated is 0 where it comes to less (CSS Values 4 10.12), and a number that is written so is none.
    fn sideOf(container: anytype, text: []const u8) !?f64 {
        const value = try container.number(text) orelse return null;
        if (value >= 0) return value;
        var tokens = tokenizer.Tokenizer.init(trimmed(text));
        return if (tokens.next().token_type == .number) null else 0;
    }
};

fn truth(value: bool) Truth {
    return if (value) .true else .false;
}

/// A width by a height, as Media Queries 4 has it: endless where that is 0.
fn quotient(over: f64, under: f64) f64 {
    if (under == 0) return if (over == 0) std.math.nan(f64) else std.math.inf(f64);
    return over / under;
}

/// Where the `/` of a ratio is, outside every function.
fn slashOf(text: []const u8) ?usize {
    var tokens = tokenizer.Tokenizer.init(text);
    var depth: usize = 0;
    while (true) {
        tokens.skipWhitespace();
        const at = tokens.pos;
        const token = tokens.next();
        switch (token.token_type) {
            .eof => return null,
            // (A function's parenthesis is a token of its own.)
            .left_paren => depth += 1,
            .right_paren => depth -|= 1,
            .delim => if (depth == 0 and std.mem.eql(u8, token.value, "/")) return at,
            else => {},
        }
    }
}

/// The <size-feature> `text`, as container_queries.parse serialized it; the
/// text it keeps is `text`'s. Null for one that is none.
pub fn parse(text: []const u8) ?Question {
    var parts: [3][]const u8 = undefined;
    var relations: [2]Relation = undefined;
    var count: usize = 0;
    var start: usize = 0;
    var colon: ?usize = null;
    var depth: usize = 0;
    var tokens = tokenizer.Tokenizer.init(text);
    while (true) {
        tokens.skipWhitespace();
        const at = tokens.pos;
        const token = tokens.next();
        switch (token.token_type) {
            .eof => break,
            .left_paren, .left_bracket, .left_brace => depth += 1,
            .right_paren, .right_bracket, .right_brace => depth -|= 1,
            .colon => if (depth == 0 and count == 0 and colon == null) {
                colon = at;
            },
            .delim => {
                if (depth != 0 or colon != null) continue;
                const relation: Relation = switch (token.value[0]) {
                    '<' => .less,
                    '>' => .greater,
                    '=' => .equal,
                    else => continue,
                };
                if (count == 2) return null;
                parts[count] = trimmed(text[start..at]);
                relations[count] = relation;
                if (relation != .equal and tokens.pos < text.len and text[tokens.pos] == '=') {
                    relations[count] = if (relation == .less) .less_or_equal else .greater_or_equal;
                    tokens.pos += 1;
                }
                count += 1;
                start = tokens.pos;
            },
            else => {},
        }
    }
    if (colon) |at| {
        const name = trimmed(text[0..at]);
        const relation: Relation = if (startsWith(name, "min-")) .greater_or_equal else if (startsWith(name, "max-")) .less_or_equal else .equal;
        const feature = Feature.names.get(if (relation == .equal) name else name[4..]) orelse return null;
        const value = trimmed(text[at + 1 ..]);
        if (feature == .orientation) {
            if (relation != .equal) return null;
            const portrait = std.mem.eql(u8, value, "portrait");
            if (!portrait and !std.mem.eql(u8, value, "landscape")) return null;
            return .{ .feature = feature, .asks = .{ .portrait = portrait } };
        }
        return .{ .feature = feature, .asks = .{ .compare = .{ .first = .{ .relation = relation, .operand = operandOf(feature, value) } } } };
    }
    if (count == 0) return .{ .feature = Feature.names.get(trimmed(text)) orelse return null, .asks = .any };
    parts[count] = trimmed(text[start..]);
    if (count == 2) {
        const feature = Feature.names.get(parts[1]) orelse return null;
        return .{ .feature = feature, .asks = .{ .compare = .{
            .first = .{ .relation = relations[0].turned(), .operand = operandOf(feature, parts[0]) },
            .second = .{ .relation = relations[1], .operand = operandOf(feature, parts[2]) },
        } } };
    }
    if (Feature.names.get(parts[0])) |feature| return .{ .feature = feature, .asks = .{ .compare = .{ .first = .{ .relation = relations[0], .operand = operandOf(feature, parts[1]) } } } };
    const feature = Feature.names.get(parts[1]) orelse return null;
    return .{ .feature = feature, .asks = .{ .compare = .{ .first = .{ .relation = relations[0].turned(), .operand = operandOf(feature, parts[0]) } } } };
}

fn trimmed(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\n");
}

fn startsWith(name: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, name, prefix);
}

/// `text`, the value of `feature`: a plain one is worked out here.
fn operandOf(feature: Feature, text: []const u8) Operand {
    if (feature == .aspect_ratio) {
        const slash = std.mem.indexOfScalar(u8, text, '/');
        const over = plainNumber(text[0 .. slash orelse text.len]) orelse return .{ .text = text };
        const under = if (slash) |at| plainNumber(text[at + 1 ..]) orelse return .{ .text = text } else 1;
        return .{ .ratio = quotient(over, under) };
    }
    var tokens = tokenizer.Tokenizer.init(text);
    const token = tokens.next();
    if (tokens.next().token_type != .eof) return .{ .text = text };
    const value = token.numeric_value orelse return .{ .text = text };
    return switch (token.token_type) {
        .number => if (value == 0) .{ .dimension = .{ .value = 0, .unit = .px } } else .{ .text = text },
        .dimension => .{ .dimension = .{ .value = value, .unit = math.Unit.parse(token.unit orelse return .{ .text = text }) orelse return .{ .text = text } } },
        else => .{ .text = text },
    };
}

/// `text` where it is one number, and not a negative one.
fn plainNumber(text: []const u8) ?f64 {
    var tokens = tokenizer.Tokenizer.init(trimmed(text));
    const token = tokens.next();
    if (token.token_type != .number or tokens.next().token_type != .eof) return null;
    const value = token.numeric_value orelse return null;
    return if (value < 0) null else value;
}

const TestContainer = struct {
    box: Size,
    lines_run_down: bool = false,
    ranges: *[2]Range,

    fn size(self: *const TestContainer) Size {
        return self.box;
    }
    fn vertical(self: *const TestContainer) bool {
        return self.lines_run_down;
    }
    fn resolve(_: *const TestContainer, value: math.Numeric) ?f64 {
        const out = (math.Context{ .font_size = 20 }).resolve(value);
        return if (out.unit == .px) out.value else null;
    }
    fn length(_: *const TestContainer, text: []const u8) !?f64 {
        return if (std.mem.eql(u8, text, "calc(2em + 1px)")) 41 else null;
    }
    fn number(_: *const TestContainer, text: []const u8) !?f64 {
        if (std.mem.eql(u8, trimmed(text), "calc(-1)")) return -1;
        return if (std.mem.eql(u8, trimmed(text), "calc(4 / 2)")) 2 else plainNumber(text);
    }
    fn substitute(_: *const TestContainer, text: []const u8) !?[]const u8 {
        return text;
    }
    fn range(self: *const TestContainer, horizontal: bool) ?*Range {
        return &self.ranges[@intFromBool(!horizontal)];
    }
};

fn expect(text: []const u8, container: TestContainer, expected: Truth) !void {
    const question = parse(text) orelse return error.TestUnexpectedResult;
    std.testing.expectEqual(expected, try question.evaluate(&container)) catch |err| {
        std.debug.print("({s})\n", .{text});
        return err;
    };
}

test "a size feature compares the content box, in the container's own units" {
    var ranges: [2]Range = @splat(.{});
    const box: TestContainer = .{ .box = .{ .width = 100, .height = 200 }, .ranges = &ranges };
    for ([_][]const u8{
        "width",              "width: 100px",                "width = 100px",                  "width >= 100px",          "width <= 100px",                 "min-width: 100px", "max-width: 100px",   "width > 99px",
        "99px < width < 5in", "100px <= width",              "width = 5em",                    "width >= 0",              "0px < width",                    "height > 40px",    "inline-size: 100px", "block-size > 199px",
        "aspect-ratio",       "aspect-ratio: 1/2",           "aspect-ratio = 0.5",             "orientation",             "orientation: portrait",          "width > -1px",     "min-height: 0",      "width > calc(2em + 1px)",
        "aspect-ratio < 1",   "0.4 < aspect-ratio <= 1 / 2", "aspect-ratio < calc(4 / 2) / 1", "aspect-ratio > calc(-1)", "min-aspect-ratio: calc(-1) / 2",
    }) |text| try expect(text, box, .true);
    for ([_][]const u8{ "width < 100px", "width > 100px", "min-width: 101px", "max-width: 99px", "100px < width", "150px > width > 100px", "orientation: landscape", "aspect-ratio: 2/1", "aspect-ratio > 0.5", "aspect-ratio < calc(-1)", "max-aspect-ratio: calc(-1)/2" }) |text| try expect(text, box, .false);
    for ([_][]const u8{ "width > 1deg", "width > min(1px, 1deg)", "width > 1", "aspect-ratio > -1" }) |text| try expect(text, box, .unknown);
    var down = box;
    down.lines_run_down = true;
    try expect("inline-size: 200px", down, .true);
    try expect("block-size: 100px", down, .true);
    var other = box;
    other.box = .{ .width = 100.00000000000001, .height = 0 };
    try expect("width = 100px", other, .true);
    try expect("width > 100px", other, .false);
    try expect("height", other, .false);
    try expect("aspect-ratio > 100", other, .true);
    try expect("aspect-ratio", other, .false);
    other.box.width = 0;
    try expect("orientation: portrait", other, .true);
    for ([_][]const u8{ "depth", "orientation: sideways", "min-orientation: portrait", "1px < 2px", "width < 1px < 2px < 3px" }) |text| try std.testing.expect(parse(text) == null);
}

test "the sizes between which every answer stays" {
    var ranges: [2]Range = @splat(.{});
    const box: TestContainer = .{ .box = .{ .width = 100, .height = 200 }, .ranges = &ranges };
    try std.testing.expect(ranges[0].holds(100, 9000));
    try expect("width > 50px", box, .true);
    try expect("min-width: 80px", box, .true);
    try expect("width < 400px", box, .true);
    try std.testing.expect(ranges[0].holds(100, 81) and ranges[0].holds(100, 399));
    try std.testing.expect(!ranges[0].holds(100, 80) and !ranges[0].holds(100, 60) and !ranges[0].holds(100, 400));
    try std.testing.expect(ranges[1].holds(200, 1));
    try expect("height = 200px", box, .true);
    try std.testing.expect(ranges[1].holds(200, 200) and !ranges[1].holds(200, 201));
    ranges[0] = .{};
    try expect("orientation: portrait", box, .true);
    try std.testing.expect(!ranges[0].holds(100, 101));
    ranges[0] = .{};
    try expect("width", box, .true);
    try std.testing.expect(ranges[0].holds(100, 1) and !ranges[0].holds(100, 0));
}
