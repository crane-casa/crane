//! The tracks of a grid combine one by one (CSS Grid 2 7.2.5, 7.2.3.3; Web Animations 1 5.2 "by computed value"): `grid-template-rows: 0fr` to `1fr` is how pages open what is folded. They were
//! `0fr` for half of the time and `1fr` for the other, and no transition ran.
//!
//! The rows are those of WPT css/css-grid/animation/grid-template-columns-{interpolation,composition}.html, which Chrome, Firefox and Safari pass.
const std = @import("std");
const css = @import("css");
const testing = std.testing;
const Allocator = std.mem.Allocator;

/// Allocation-failure sweeps run on a churn test's allocator
/// (tests/test_runner/poisoning.zig, `checkAllAllocationFailures`): the same
/// sweep as std.testing's, every injected failure required to be released,
/// without std.testing.allocator's per-allocation stack capture, which made
/// these sweeps 13-34x slower on aarch64 macOS than on server1 (lane flk4
/// item 8, 2026-11-23).
const sweep = @import("root").poisoning.checkAllAllocationFailures;
const Style = css.computed_style.ComputedStyle;
const Block = css.declarations.DeclarationBlock;
const interpolation = css.interpolation;

const Op = enum { interpolate, add, accumulate };

fn computeOne(allocator: Allocator, name: []const u8, text: []const u8) !*Style {
    var block = Block.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, name, text, "")) return error.Rejected;
    return css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
}

fn combined(allocator: Allocator, op: Op, name: []const u8, from: []const u8, to: []const u8, p: f64, expected: []const u8) !void {
    const l = (css.properties.lookup(name) orelse return error.Unknown).longhand;
    const a = try computeOne(allocator, name, from);
    defer a.destroy();
    const b = try computeOne(allocator, name, to);
    defer b.destroy();
    const raw = switch (op) {
        .interpolate => try interpolation.interpolate(allocator, l, a.get(l), b.get(l), p),
        .add => try interpolation.add(allocator, l, a.get(l), b.get(l)),
        .accumulate => try interpolation.accumulate(allocator, l, a.get(l), b.get(l)),
    };
    const result = try interpolation.clampFinal(allocator, l, raw);
    var block = Block.init(allocator);
    defer block.deinit();
    block.entries.append(allocator, .{ .typed = .{ .longhand = l, .value = .{ .value = result }, .important = false } }) catch |err| {
        result.release();
        return err;
    };
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try style.serializeResolved(l, &out, allocator);
    testing.expectEqualStrings(expected, out.items) catch |err| {
        std.debug.print("case: {s} {s} {s} -> {s} at {d}\n", .{ @tagName(op), name, from, to, p });
        return err;
    };
}

const cases = .{
    .{ Op.interpolate, "grid-template-columns", "10px 20px 30px", "20px 30px 40px", 0.4, "14px 24px 34px" },
    .{ Op.interpolate, "grid-template-columns", "10px 20px 30px", "20px 30px 40px", -1, "0px 10px 20px" },
    .{ Op.interpolate, "grid-template-columns", "10px 20px 30px", "20% 30% 40px", 0.4, "calc(8% + 6px) calc(12% + 12px) 34px" },
    .{ Op.interpolate, "grid-template-rows", "0fr", "1fr", 0.25, "0.25fr" },
    .{ Op.interpolate, "grid-template-columns", "1fr 1fr 1fr", "2fr auto 2fr", 0.4, "1.4fr 1fr 1.4fr" },
    .{ Op.interpolate, "grid-template-columns", "1fr 1fr 1fr", "2fr auto 2fr", 0.6, "1.6fr auto 1.6fr" },
    .{ Op.interpolate, "grid-template-columns", "1fr [a b] 1fr [d] 1fr", "2fr [c] auto 2fr", 0.4, "1.4fr [a b] 1fr [d] 1.4fr" },
    .{ Op.interpolate, "grid-template-columns", "1fr [a b] 1fr [d] 1fr", "2fr [c] auto 2fr", 0.6, "1.6fr [c] auto 1.6fr" },
    .{ Op.interpolate, "grid-template-columns", "fit-content(10px) fit-content(20px)", "fit-content(20px) max-content", 0.4, "fit-content(14px) fit-content(20px)" },
    .{ Op.interpolate, "grid-template-columns", "minmax(10px, 1fr) minmax(20px, 2fr)", "minmax(20px, 2fr) minmax(30px, auto)", 0.6, "minmax(16px, 1.6fr) minmax(26px, auto)" },
    .{ Op.interpolate, "grid-template-columns", "10px 10px", "1fr minmax(20px, 2fr)", 0.4, "10px 10px" },
    .{ Op.interpolate, "grid-template-columns", "1fr repeat(2, 2fr auto 30px) 1fr", "2fr repeat(2, 3fr 30px 40px) 2fr", 0.6, "1.6fr repeat(2, 2.6fr 30px 36px) 1.6fr" },
    // The tracks that nothing in the template has jump from the one list to the other, in Chrome 160, Firefox 162 and Safari 27.3 (web-animations/animation-model/
    // animation-types/interpolation-per-property-001.html).
    .{ Op.interpolate, "grid-auto-columns", "10px 1fr", "20px 3fr", 0.4, "10px 1fr" },
    .{ Op.interpolate, "grid-auto-columns", "10px 1fr", "20px 3fr", 0.5, "20px 3fr" },
    .{ Op.interpolate, "grid-auto-rows", "1px", "5px", 0.25, "1px" },
    .{ Op.interpolate, "grid-auto-rows", "1px", "5px", 0.75, "5px" },
    .{ Op.add, "grid-auto-rows", "1px", "5px", 0, "5px" },
    .{ Op.accumulate, "grid-auto-columns", "1px", "5px", 0, "5px" },
    // None of these is a list of as many.
    .{ Op.interpolate, "grid-template-columns", "10px 20px 30px", "20px 30px", 0.4, "10px 20px 30px" },
    .{ Op.interpolate, "grid-template-columns", "10px 20px", "none", 0.6, "none" },
    .{ Op.interpolate, "grid-template-columns", "1fr repeat(2, 2fr 30px) 1fr", "2fr repeat(3, 3fr 40px) 2fr", 0.4, "1fr repeat(2, 2fr 30px) 1fr" },
    .{ Op.interpolate, "grid-template-columns", "10px repeat(auto-fill, minmax(25px, 1fr))", "20px repeat(auto-fill, minmax(35px, 1fr))", 0.6, "20px repeat(auto-fill, minmax(35px, 1fr))" },
    .{ Op.add, "grid-template-columns", "50px 10%", "100px 100px", 0, "150px calc(10% + 100px)" },
    .{ Op.add, "grid-template-columns", "1fr 1fr", "3fr auto", 0, "4fr auto" },
    .{ Op.accumulate, "grid-template-rows", "1fr", "1fr", 0, "2fr" },
};

test "the tracks of a grid combine one by one, and lists of another length not at all" {
    inline for (cases) |case| try combined(testing.allocator, case[0], case[1], case[2], case[3], case[4], case[5]);
}

fn one(allocator: Allocator) !void {
    try combined(allocator, .interpolate, "grid-template-columns", "[a] 10px repeat(2, 1fr minmax(1px, 2fr)) fit-content(3px)", "[a] 20% repeat(2, 2fr minmax(3px, 2fr)) fit-content(5px)", 0.5, "[a] calc(10% + 5px) repeat(2, 1.5fr minmax(2px, 2fr)) fit-content(4px)");
}

test "every failed allocation of it is released" {
    try sweep("sel667_grid_interpolation_test", one, .{});
}

test "a change of as many tracks is one that a transition runs for" {
    const allocator = testing.allocator;
    for ([_]struct { []const u8, []const u8, bool }{ .{ "0fr", "1fr", true }, .{ "0fr", "1fr 1fr", false }, .{ "none", "1fr", false } }) |row| {
        const a = try computeOne(allocator, "grid-template-rows", row[0]);
        defer a.destroy();
        const b = try computeOne(allocator, "grid-template-rows", row[1]);
        defer b.destroy();
        try testing.expectEqual(row[2], try interpolation.transitionable(allocator, .grid_template_rows, a.get(.grid_template_rows), b.get(.grid_template_rows)));
    }
    // (That of what jumps does with `transition-behavior: allow-discrete` alone.)
    const a = try computeOne(allocator, "grid-auto-rows", "1px");
    defer a.destroy();
    const b = try computeOne(allocator, "grid-auto-rows", "5px");
    defer b.destroy();
    try testing.expect(!try interpolation.transitionable(allocator, .grid_auto_rows, a.get(.grid_auto_rows), b.get(.grid_auto_rows)));
}
