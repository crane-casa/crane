//! What two values of a property make between and beyond them (CSS Values 4 3): the last keyframe keeps the form of the
//! mix, a short initial value mixes as the long one, and only the last result is held to the range of the property.
const std = @import("std");
const css = @import("css");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const sweep = @import("root").poisoning.checkAllAllocationFailures;
const Style = css.computed_style.ComputedStyle;
const Block = css.declarations.DeclarationBlock;
const Value = css.style_values.Value;
const Longhand = css.properties.Longhand;
const interpolation = css.interpolation;

const Op = enum { mix, add };

fn styleOf(allocator: Allocator, name: []const u8, text: []const u8) !*Style {
    var block = Block.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, name, text, "")) return error.Rejected;
    return css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
}

/// The text of `value`, the last result for `l`, as `commitStyles()` writes it, or as getComputedStyle() has it (`resolved`).
fn textOf(allocator: Allocator, l: Longhand, value: Value, resolved: bool, out: *std.ArrayList(u8)) !void {
    value.retain();
    const last = try interpolation.clampFinal(allocator, l, value);
    if (!resolved) {
        defer last.release();
        return css.properties.serializeValue(l, last, out, allocator);
    }
    var block = Block.init(allocator);
    defer block.deinit();
    block.entries.append(allocator, .{ .typed = .{ .longhand = l, .value = .{ .value = last }, .important = false } }) catch |err| {
        last.release();
        return err;
    };
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    try style.serializeResolved(l, out, allocator);
}

fn check(allocator: Allocator, op: Op, name: []const u8, from: []const u8, to: []const u8, p: f64, resolved: bool, expected: []const u8) !void {
    const l = (css.properties.lookup(name) orelse return error.Unknown).longhand;
    const a = try styleOf(allocator, name, from);
    defer a.destroy();
    const b = try styleOf(allocator, name, to);
    defer b.destroy();
    const made = switch (op) {
        .mix => try interpolation.interpolate(allocator, l, a.get(l), b.get(l), p),
        .add => try interpolation.add(allocator, l, a.get(l), b.get(l)),
    };
    defer made.release();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try textOf(allocator, l, made, resolved, &out);
    testing.expectEqualStrings(expected, out.items) catch |err| {
        std.debug.print("{s}: {s} to {s} at {d}\n", .{ name, from, to, p });
        return err;
    };
}

fn all(allocator: Allocator, comptime cases: anytype) !void {
    inline for (cases) |c| try check(allocator, c[0], c[1], c[2], c[3], c[4], c[5], c[6]);
}

const ends = .{
    .{ Op.mix, "transform", "rotate(90deg)", "none", 1, true, "matrix(1, 0, 0, 1, 0, 0)" },
    .{ Op.mix, "transform", "rotate(90deg)", "none", 1, false, "rotate(0deg)" },
    .{ Op.mix, "filter", "blur(4px)", "none", 1, true, "blur(0px)" },
    .{ Op.mix, "filter", "brightness(0)", "none", 1, true, "brightness(1)" },
    .{ Op.mix, "scale", "2", "none", 1, true, "1" },
    .{ Op.mix, "translate", "200px 100px", "none", 1, true, "0px" },
    .{ Op.mix, "box-shadow", "rgb(1, 2, 3) 1px 2px 3px 4px", "none", 1, true, "rgba(0, 0, 0, 0) 0px 0px 0px 0px" },
    .{ Op.mix, "text-shadow", "rgb(1, 2, 3) 1px 2px 3px", "none", 1, true, "rgba(0, 0, 0, 0) 0px 0px 0px" },
    .{ Op.mix, "text-indent", "0%", "100px", 1, true, "calc(0% + 100px)" },
    .{ Op.mix, "background-position-x", "0%", "80px, 80px", 1, true, "calc(0% + 80px), calc(0% + 80px)" },
    .{ Op.mix, "stroke-dasharray", "5, 10", "1, 2, 3", 1, true, "1px, 2px, 3px, 1px, 2px, 3px" },
    // What has one form alone is the last value to the last digit.
    .{ Op.mix, "opacity", "0.1", "0.7", 1, true, "0.7" },
    .{ Op.mix, "width", "10px", "50%", 1, true, "50%" },
    .{ Op.mix, "color", "rgb(255, 0, 0)", "rgba(10, 20, 30, 0.3)", 1, true, "rgba(10, 20, 30, 0.3)" },
    .{ Op.mix, "color", "rgb(255, 255, 255)", "color(srgb 0 0 0)", 1, true, "oklab(0 0 0)" },
    .{ Op.mix, "color", "rgb(0, 0, 0)", "color(srgb 1 1 1)", -0.3, true, "oklab(0 0 0)" },
    .{ Op.mix, "float", "left", "right", 1, true, "right" },
};

test "at its end an animation has the mixed form of its last value (GitHub #1905)" {
    try all(testing.allocator, ends);
}

const origins = .{
    .{ Op.mix, "transform-origin", "initial", "20px 20px", 0.5, false, "calc(25% + 10px) calc(25% + 10px)" },
    .{ Op.mix, "transform-origin", "10% 10%", "20px 20px", 0.5, false, "calc(5% + 10px) calc(5% + 10px)" },
    .{ Op.mix, "transform-origin", "0% 100%", "initial", 0.5, false, "25% 75%" },
    .{ Op.mix, "mask-position", "initial", "20px 20px", 0.5, false, "calc(0% + 10px) calc(0% + 10px)" },
    .{ Op.mix, "mask-position", "20px 20px", "initial", 0.25, false, "calc(0% + 15px) calc(0% + 15px)" },
    .{ Op.add, "mask-position", "initial", "20px 20px", 0, false, "calc(0% + 20px) calc(0% + 20px)" },
};

test "an initial origin or mask position mixes as the pair that it is (GitHub #1906)" {
    try all(testing.allocator, origins);
}

const directions = .{
    .{ Op.mix, "rotate", "none", "7 -8 9 400grad", 0.5, true, "0.502571 -0.574367 0.646162 180deg" },
    .{ Op.mix, "rotate", "45deg", "-1 1 0 60deg", 1, true, "-0.707107 0.707107 0 60deg" },
    .{ Op.add, "rotate", "7 -8 9 80deg", "7 -8 9 100deg", 0, true, "0.502571 -0.574367 0.646162 180deg" },
};

test "the axis of a rotation that is mixed is a direction of length 1 (GitHub #1907)" {
    try all(testing.allocator, directions);
}

const turns = .{
    .{ Op.mix, "rotate", "1 2 3 360deg", "0 1 0 100deg", 0.25, true, "y 25deg" },
    .{ Op.mix, "rotate", "1 2 3 360deg", "0 1 0 100deg", 2, true, "y 200deg" },
};

test "a whole turn is no turn: mixed with one about another axis it goes the short way (GitHub #2453)" {
    try all(testing.allocator, turns);
}

const functions = .{
    .{ Op.mix, "transform", "rotate(0deg)", "rotateX(90deg)", 0.5, false, "rotate3d(1, 0, 0, 45deg)" },
    .{ Op.mix, "transform", "rotate3d(0, 2, 0, 10deg)", "rotate3d(0, 2, 0, 30deg)", 0.5, false, "rotate3d(0, 1, 0, 20deg)" },
    .{ Op.mix, "transform", "rotateY(0deg)", "rotateX(720deg)", 0.5, true, "matrix(1, 0, 0, 1, 0, 0)" },
};

const matrices = .{
    // The words of the same in matrix() and in matrix3d() go one way.
    .{ Op.mix, "transform", "matrix(1, 0, 0, 7, 0, 0)", "matrix(7, 0, 1, 1, 0, 0)", 0.5, true, "matrix(4, 0, 2, 4, 0, 0)" },
    .{ Op.mix, "transform", "none", "matrix(7, 0, 2, 2, 6, 0)", 0.5, true, "matrix(4, 0, 0.75, 1.5, 3, 0)" },
    .{ Op.mix, "transform", "matrix(0, 7, -1, 0, 6, 0)", "matrix(1, 0, 0, 1, 0, -6)", 2, true, "matrix(0, 5, 1, 0, -6, -12)" },
    .{ Op.mix, "transform", "matrix(1, 0, 0, 1, 0, 0)", "matrix(-3, 0, 0, 1, 0, 0)", 0.25, true, "matrix(0, 0, 0, 1, 0, 0)" },
    .{ Op.mix, "transform", "matrix3d(1.0806046117362795, 0, -1.682941969615793, 0, 0, 3, 0, 0, 3.365883939231586, 0, 2.161209223472559, 0, 0, 0, 0, 1)", "none", 1, true, "matrix(1, 0, 0, 1, 0, 0)" },
    // The short way round: from -90 to -180 degrees, and not to 180.
    .{ Op.mix, "transform", "matrix(0, -1, 1, 0, 0, 0)", "matrix(-1, 0, 0, -1, 0, 0)", 0.5, true, "matrix(-0.707107, -0.707107, 0.707107, -0.707107, 0, 0)" },
    // One that cannot be undone is taken apart by nobody: one step.
    .{ Op.mix, "transform", "matrix(1, 0, 0, 0, 0, 0)", "matrix(1, 0, 0, 3, 0, 0)", 0.4, true, "matrix(1, 0, 0, 0, 0, 0)" },
    .{ Op.mix, "transform", "matrix(1, 0, 0, 0, 0, 0)", "matrix(1, 0, 0, 3, 0, 0)", 0.6, true, "matrix(1, 0, 0, 3, 0, 0)" },
};

test "a matrix is a rotation, a skew and a scale that are mixed each by itself (GitHub #1905)" {
    try all(testing.allocator, matrices);
}

test "two turns of different functions make a rotate3d(), and a whole one is exact (GitHub #1911)" {
    try all(testing.allocator, functions);
}

const percentages = .{
    .{ Op.mix, "translate", "0% 0%", "400px 50%", 0.5, true, "calc(0% + 200px) 25%" },
    .{ Op.mix, "translate", "calc(-50% + 100px) 0%", "calc(50% + 300px) 20px", 0.5, true, "calc(0% + 200px) calc(0% + 10px)" },
    .{ Op.mix, "translate", "none", "50%", 0.5, true, "25%" },
    .{ Op.mix, "transform", "translateX(0%)", "translateX(400px)", 0.5, false, "translateX(calc(0% + 200px))" },
    .{ Op.mix, "transform", "translateX(0px)", "translateX(50%)", 0.5, false, "translateX(25%)" },
    .{ Op.mix, "transform", "translateY(0%)", "translateX(50%)", 0.5, false, "translate(25%)" },
};

test "a percentage of zero beside a length stays (GitHub #1912)" {
    try all(testing.allocator, percentages);
}

const layers = .{
    .{ Op.mix, "background-size", "0px auto, 0px 0px, contain, cover", "40px auto, 40px 40px, contain, cover", 0.25, true, "10px auto, 10px 10px, contain, cover" },
    .{ Op.add, "background-size", "auto 100px, contain", "auto 50px, contain", 0, true, "auto 150px, contain" },
    .{ Op.mix, "background-size", "10px, contain", "50px, cover", 0.25, true, "10px auto, contain" },
};

const others = .{
    .{ Op.mix, "filter", "drop-shadow(0px 0px)", "drop-shadow(rgb(0, 128, 0) 20px 10px 30px)", 0.5, true, "drop-shadow(rgb(0, 64, 0) 10px 5px 15px)" },
    .{ Op.add, "aspect-ratio", "2 / 1", "3 / 1", 0, true, "6 / 1" },
    .{ Op.add, "aspect-ratio", "auto 2 / 1", "3 / 1", 0, true, "3 / 1" },
    .{ Op.mix, "font-style", "normal", "oblique 10deg", 0.3, true, "oblique 3deg" },
    .{ Op.mix, "font-style", "normal", "oblique 10deg", -20, true, "oblique -90deg" },
    .{ Op.mix, "font-style", "oblique 10deg", "normal", 1, true, "normal" },
    .{ Op.mix, "font-style", "italic", "oblique 10deg", 0.4, true, "italic" },
    .{ Op.add, "font-style", "normal", "oblique", 0, true, "oblique" },
    .{ Op.mix, "shape-outside", "path(\"M 0 0 L 10 10\")", "path(\"M 0 0 L 30 30\") margin-box", 0.5, true, "path(\"M 0 0 L 20 20\")" },
    .{ Op.mix, "clip-path", "inset(10px)", "inset(30px) border-box", 0.5, true, "inset(20px)" },
};

test "a shadow of the text's colour, two ratios and two slants go together (GitHub #2453)" {
    try all(testing.allocator, others);
}

test "layers of one word go together with layers of lengths (GitHub #1948)" {
    try all(testing.allocator, layers);
    const l: Longhand = .background_size;
    const a = try styleOf(testing.allocator, "background-size", "0px auto, contain");
    defer a.destroy();
    const b = try styleOf(testing.allocator, "background-size", "40px auto, contain");
    defer b.destroy();
    try testing.expect(try interpolation.transitionable(testing.allocator, l, a.get(l), b.get(l)));
}

/// `under` accumulated with each of `from` and `to`, and the two mixed.
fn accumulated(allocator: Allocator, name: []const u8, under: []const u8, from: []const u8, to: []const u8, p: f64, expected: []const u8) !void {
    const l = (css.properties.lookup(name) orelse return error.Unknown).longhand;
    const base = try styleOf(allocator, name, under);
    defer base.destroy();
    const a = try styleOf(allocator, name, from);
    defer a.destroy();
    const b = try styleOf(allocator, name, to);
    defer b.destroy();
    const x = try interpolation.accumulate(allocator, l, base.get(l), a.get(l));
    defer x.release();
    const y = try interpolation.accumulate(allocator, l, base.get(l), b.get(l));
    defer y.release();
    const made = try interpolation.interpolate(allocator, l, x, y, p);
    defer made.release();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try textOf(allocator, l, made, true, &out);
    try testing.expectEqualStrings(expected, out.items);
}

fn accumulations(allocator: Allocator) !void {
    try accumulated(allocator, "filter", "brightness(0.25)", "brightness(0.5)", "brightness(1.5)", 0.5, "brightness(0.25)");
    try accumulated(allocator, "backdrop-filter", "opacity(0.25)", "opacity(0.5)", "opacity(1)", 0.5, "opacity(0)");
    try accumulated(allocator, "filter", "grayscale(0.5)", "grayscale(1)", "grayscale(0)", 0.5, "grayscale(1)");
}

test "amounts of a filter are held to their range at the end alone (GitHub #1947)" {
    try accumulations(testing.allocator);
}

fn beyond(allocator: Allocator) !void {
    // Far before the first keyframe, then added to what stands: the blur that went below nothing comes back.
    inline for (.{
        .{ "box-shadow", "rgb(0, 0, 0) 0px 0px 10px 0px", "rgb(0, 0, 0) 0px 0px 30px 0px", "rgb(0, 0, 0) 0px 0px 15px 0px", "rgb(0, 0, 0) 0px 0px 5px 0px" },
        .{ "text-shadow", "rgb(0, 0, 0) 0px 0px 10px", "rgb(0, 0, 0) 0px 0px 30px", "rgb(0, 0, 0) 0px 0px 15px", "rgb(0, 0, 0) 0px 0px 5px" },
        .{ "background-size", "10px 10px", "30px 30px", "15px 15px", "5px 5px" },
        .{ "border-top-left-radius", "10px 10px", "30px 30px", "15px 15px", "5px" },
    }) |c| {
        const l = (css.properties.lookup(c[0]) orelse return error.Unknown).longhand;
        const a = try styleOf(allocator, c[0], c[1]);
        defer a.destroy();
        const b = try styleOf(allocator, c[0], c[2]);
        defer b.destroy();
        const other = try styleOf(allocator, c[0], c[3]);
        defer other.destroy();
        const below = try interpolation.interpolate(allocator, l, a.get(l), b.get(l), -1);
        defer below.release();
        const sum = try interpolation.accumulate(allocator, l, below, other.get(l));
        defer sum.release();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try textOf(allocator, l, sum, true, &out);
        try testing.expectEqualStrings(c[4], out.items);
    }
}

test "a length below nothing that is added to counts as it is (GitHub #1947)" {
    try beyond(testing.allocator);
}

test "every property that takes numbers from a range stays in it, far before its first keyframe (GitHub #1909)" {
    const allocator = testing.allocator;
    var asked: usize = 0;
    var beyond_range: usize = 0;
    for (std.enums.values(Longhand)) |l| {
        if (interpolation.animationType(l) != .by_computed_value) continue;
        const name = l.name();
        for ([_][2][]const u8{ .{ "1px", "10px" }, .{ "1", "10" }, .{ "50%", "100%" }, .{ "1deg", "10deg" }, .{ "1s", "2s" } }) |pair| {
            const a = styleOf(allocator, name, pair[0]) catch |err| if (err == error.Rejected) continue else return err;
            defer a.destroy();
            const b = styleOf(allocator, name, pair[1]) catch |err| if (err == error.Rejected) continue else return err;
            defer b.destroy();
            for ([_]f64{ -30, 30 }) |p| {
                const made = try interpolation.interpolate(allocator, l, a.get(l), b.get(l), p);
                defer made.release();
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                try textOf(allocator, l, made, false, &out);
                asked += 1;
                // A value out of the range does not parse.
                const back = styleOf(allocator, name, out.items) catch |err| {
                    if (err != error.Rejected) return err;
                    std.debug.print("{s}: {s} to {s} at {d} is {s}\n", .{ name, pair[0], pair[1], p, out.items });
                    beyond_range += 1;
                    continue;
                };
                back.destroy();
            }
        }
    }
    try testing.expect(asked > 200);
    try testing.expectEqual(@as(usize, 0), beyond_range);
}

test "a line's width is cut to whole pixels, but not for a last digit that a computer lost (GitHub #1913)" {
    inline for (.{ .{ "calc(100px * 0.29)", "29px" }, .{ "calc(100px * 0.57)", "57px" }, .{ "calc(3px - 0.0000001px)", "3px" }, .{ "2.99px", "2px" }, .{ "0.1px", "1px" } }) |c| {
        inline for (.{ "outline-width", "column-rule-width", "row-rule-width" }) |name| {
            const l = (css.properties.lookup(name) orelse return error.Unknown).longhand;
            const style = try styleOf(testing.allocator, name, c[0]);
            defer style.destroy();
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(testing.allocator);
            try style.serializeResolved(l, &out, testing.allocator);
            try testing.expectEqualStrings(c[1], out.items);
        }
    }
}

test "nothing is lost where memory runs out in between" {
    // (A sweep for each. One of them all goes through the first ones again for each allocation of the later ones, and asks no more.)
    inline for (.{ ends, origins, directions, turns, functions, percentages, layers, others }) |cases| inline for (cases) |c| try sweep("web1_animated_values_test", struct {
        fn one(allocator: Allocator) !void {
            try check(allocator, c[0], c[1], c[2], c[3], c[4], c[5], c[6]);
        }
    }.one, .{});
    try sweep("web1_animated_values_test", accumulations, .{});
    try sweep("web1_animated_values_test", beyond, .{});
}
