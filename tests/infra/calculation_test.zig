//! The functions of CSS's calculations and their steps (src/base/calculation.zig; GitHub #1047).

const std = @import("std");
const calculation = @import("calculation");

const Step = calculation.Step;
const List = calculation.List;
const evaluate = calculation.evaluate;
const apply = calculation.apply;
const max_waiting = calculation.max_waiting;
const testing = std.testing;

fn expectSteps(expected: f64, basis: f64, steps: []const Step) !void {
    try testing.expectEqual(expected, evaluate(steps, basis));
}

test "steps answer for the size that percentages are of" {
    var steps: std.ArrayList(Step) = .empty;
    defer steps.deinit(testing.allocator);
    // calc(min(100%, 300px) - 20px)
    var list: List = .begin(&steps, testing.allocator);
    try list.value(0, 100);
    try list.value(300, 0);
    try list.compare(.min);
    try list.value(20, 0);
    try list.negate();
    try list.add();
    try testing.expectEqual(@as(usize, 5), list.made().len);
    try expectSteps(280, 740, list.made());
    try expectSteps(80, 100, list.made());
    // clamp(100px, 50%, 300px), after it in the same list.
    var second: List = .begin(&steps, testing.allocator);
    try second.value(100, 0);
    try second.value(0, 50);
    try second.value(300, 0);
    try second.clamp();
    try expectSteps(300, 740, second.made());
    try expectSteps(200, 400, second.made());
    try expectSteps(100, 0, second.made());
}

test "what is known is one value: a sum of lengths and percentages, times a number, less another" {
    var steps: std.ArrayList(Step) = .empty;
    defer steps.deinit(testing.allocator);
    var list: List = .begin(&steps, testing.allocator);
    // (10px + 50%) * 2 / 4 - 5px
    try list.value(10, 0);
    try list.value(0, 50);
    try list.add();
    try list.value(2, 0);
    try list.multiply();
    try list.value(4, 0);
    try list.invert();
    try list.multiply();
    try list.value(5, 0);
    try list.negate();
    try list.add();
    try testing.expectEqual(@as(usize, 1), list.made().len);
    try testing.expectEqual(Step{ .px = 0, .percent = 25 }, list.made()[0]);
}

test "a function takes its arguments from the last values, hypot() any number of them" {
    var steps: std.ArrayList(Step) = .empty;
    defer steps.deinit(testing.allocator);
    // round(down, 100%, 30px) + hypot(3px, 4px, 12px) * sign(50% - 60px)
    var list: List = .begin(&steps, testing.allocator);
    try list.value(0, 100);
    try list.value(30, 0);
    try list.call(.round, .{ .rounding = .down }, 2);
    try list.value(3, 0);
    try list.value(4, 0);
    try list.call(.hypot, .{}, 2);
    try list.value(12, 0);
    try list.call(.hypot, .{}, 2);
    try list.value(0, 50);
    try list.value(-60, 0);
    try list.add();
    try list.call(.sign, .{}, 1);
    try list.multiply();
    try list.add();
    try expectSteps(180 + 13, 200, list.made());
    try expectSteps(90 - 13, 100, list.made());
}

test "NaN is infectious, and more values than there is room for are refused" {
    var steps: std.ArrayList(Step) = .empty;
    defer steps.deinit(testing.allocator);
    var list: List = .begin(&steps, testing.allocator);
    try list.value(std.math.nan(f64), 0);
    try list.value(0, 100);
    try list.compare(.max);
    try testing.expect(std.math.isNan(evaluate(list.made(), 100)));
    var deep: List = .begin(&steps, testing.allocator);
    for (0..max_waiting) |_| try deep.value(1, 100);
    try testing.expectError(error.TooDeep, deep.value(1, 100));
    for (1..max_waiting) |_| try deep.compare(.max);
    try expectSteps(101, 100, deep.made());
}

test "the functions' own values" {
    const nan = std.math.nan(f64);
    try testing.expectEqual(@as(f64, 20), apply(.round, .{}, &.{ 17, 10 }));
    try testing.expectEqual(@as(f64, -20), apply(.round, .{ .rounding = .down }, &.{ -17, 10 }));
    try testing.expectEqual(@as(f64, 3), apply(.mod, .{}, &.{ -17, 10 }));
    try testing.expectEqual(@as(f64, -7), apply(.rem, .{}, &.{ -17, 10 }));
    try testing.expectEqual(@as(f64, 1), apply(.sin, .{ .degrees = true }, &.{90}));
    try testing.expectEqual(@sin(@as(f64, 90)), apply(.sin, .{}, &.{90}));
    try testing.expectEqual(@as(f64, 45), apply(.atan2, .{}, &.{ 1, 1 }));
    try testing.expectEqual(@as(f64, 3), apply(.log, .{}, &.{ 8, 2 }));
    try testing.expectEqual(@as(f64, 1), apply(.log, .{}, &.{std.math.e}));
    try testing.expectEqual(@as(f64, 1), apply(.progress, .{}, &.{ 30, 10, 20 }));
    try testing.expectEqual(@as(f64, 2), apply(.progress, .{ .no_clamp = true }, &.{ 30, 10, 20 }));
    try testing.expect(std.math.isNan(apply(.hypot, .{}, &.{ std.math.inf(f64), nan })));
    try testing.expect(std.math.signbit(calculation.minimum(0, -0.0)));
    try testing.expect(!std.math.signbit(calculation.maximum(0, -0.0)));
}
