//! The syntax of the transform, gradientTransform and patternTransform attributes (CSS Transforms 1 6.2), and what each function is in
//! the `transform` property (6.3), whose presentation attributes they are.
//!
//! It is not the property's syntax: a number has no unit, white space separates numbers as well as a comma does, rotate() may
//! have a center, and there are six functions and no other. `translateX(1)`, `rotate(90deg)` and `inherit` are no transform here.
const std = @import("std");
const testing = std.testing;
const svg_scanner = @import("svg_scanner.zig");
const Allocator = std.mem.Allocator;

/// One function, with the numbers it leaves out as the specification fills them in.
pub const Function = struct {
    kind: Kind,
    numbers: [6]f32,
    count: usize,

    pub const Kind = enum {
        matrix,
        translate,
        scale,
        rotate,
        skewX,
        skewY,

        /// How many numbers it takes: so many, or so many.
        fn counts(self: Kind) [2]usize {
            return switch (self) {
                .matrix => .{ 6, 6 },
                .translate, .scale => .{ 1, 2 },
                .rotate => .{ 1, 3 },
                .skewX, .skewY => .{ 1, 1 },
            };
        }
    };
};

/// The functions of an attribute's text, one after another.
pub const Reader = struct {
    scanner: svg_scanner.Scanner,
    first: bool = true,

    pub fn init(text: []const u8) Reader {
        return .{ .scanner = .init(text) };
    }

    /// The next one; null after the last. `error.Invalid` where the text is no list, and then nothing of it is one.
    pub fn next(self: *Reader) error{Invalid}!?Function {
        const s = &self.scanner;
        s.skipWhitespace();
        if (!self.first and s.peek() == ',') {
            s.pos += 1;
            s.skipWhitespace();
            // "transforms: transform comma-wsp? transforms": a function follows a comma.
            if (s.atEnd()) return error.Invalid;
        }
        if (s.atEnd()) return null;
        self.first = false;
        const kind = std.meta.stringToEnum(Function.Kind, s.letters()) orelse return error.Invalid;
        s.skipWhitespace();
        if (s.peek() != '(') return error.Invalid;
        s.pos += 1;
        s.skipWhitespace();
        var function: Function = .{ .kind = kind, .numbers = @splat(0), .count = 0 };
        const least, const most = kind.counts();
        while (function.count < most) {
            function.numbers[function.count] = svg_scanner.toFloat(s.number() orelse break) orelse return error.Invalid;
            function.count += 1;
            if (function.count == most) break;
            s.skipWhitespace();
            if (s.peek() != ',') continue;
            s.pos += 1;
            s.skipWhitespace();
            // A number follows a comma (Blink ParseTransformArgumentsForType: a "trailing delimiter" is an error).
            const at = s.pos;
            if (s.number() == null) return error.Invalid;
            s.pos = at;
        }
        if (function.count != least and function.count != most) return error.Invalid;
        s.skipWhitespace();
        if (s.peek() != ')') return error.Invalid;
        s.pos += 1;
        // "If <sy> is not provided, sy is equal to sx", and any other number is zero.
        if (kind == .scale and function.count == 1) function.numbers[1] = function.numbers[0];
        return function;
    }
};

/// The list that `text` is, as the property writes it: the caller's; null when it is none.
pub fn asProperty(allocator: Allocator, text: []const u8) Allocator.Error!?[]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var functions: Reader = .init(text);
    while (functions.next() catch {
        out.deinit(allocator);
        return null;
    }) |function| {
        const n = function.numbers;
        if (out.items.len != 0) try out.append(allocator, ' ');
        switch (function.kind) {
            .matrix => try out.print(allocator, "matrix({d}, {d}, {d}, {d}, {d}, {d})", .{ n[0], n[1], n[2], n[3], n[4], n[5] }),
            .translate => try out.print(allocator, "translate({d}px, {d}px)", .{ n[0], n[1] }),
            .scale => try out.print(allocator, "scale({d}, {d})", .{ n[0], n[1] }),
            // "an initial translation by cx, cy, a rotation ... followed by a translation by -cx, -cy".
            .rotate => if (n[1] == 0 and n[2] == 0)
                try out.print(allocator, "rotate({d}deg)", .{n[0]})
            else
                try out.print(allocator, "translate({d}px, {d}px) rotate({d}deg) translate({d}px, {d}px)", .{ n[1], n[2], n[0], -n[1], -n[2] }),
            .skewX, .skewY => try out.print(allocator, "{t}({d}deg)", .{ function.kind, n[0] }),
        }
    }
    if (out.items.len == 0) try out.appendSlice(allocator, "none");
    return try out.toOwnedSlice(allocator);
}

test "each function is written as the property has it, and what is no list is none" {
    const allocator = testing.allocator;
    for ([_][2][]const u8{
        .{ "translate(10 20)", "translate(10px, 20px)" },
        .{ " translate ( 10,20 ) ", "translate(10px, 20px)" },
        .{ "translate(1e1-.5)", "translate(10px, -0.5px)" },
        .{ "translate(10)", "translate(10px, 0px)" },
        .{ "scale(2)", "scale(2, 2)" },
        .{ "scale(2 .5)", "scale(2, 0.5)" },
        .{ "rotate(30)", "rotate(30deg)" },
        .{ "rotate(30 5 -6)", "translate(5px, -6px) rotate(30deg) translate(-5px, 6px)" },
        .{ "skewX(1),skewY(2)", "skewX(1deg) skewY(2deg)" },
        .{ "matrix(1 2,3 4 , 5,6)scale(3)", "matrix(1, 2, 3, 4, 5, 6) scale(3, 3)" },
        .{ "", "none" },
        .{ " \n", "none" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const text = (try asProperty(allocator, case[0])).?;
        defer allocator.free(text);
        try testing.expectEqualStrings(case[1], text);
    }
    for ([_][]const u8{
        "none",       "inherit",        "translate(10px)", "translate(10%)", "translateX(1)", "rotate(1 2)",        "rotate(1deg)", "skew(1)", "scale()",  "scale(1,)",
        "scale(,1)",  "scale(1 2 3)",   "matrix(1 2 3)",   "scale(1),",      ",scale(1)",     "scale(1),,scale(1)", "scale(1",      "scale 1", "Scale(1)", "translate(1e400)",
        "scale(1) x", "scale(calc(1))", "var(--x)",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expectEqual(null, try asProperty(allocator, text));
    }
}
