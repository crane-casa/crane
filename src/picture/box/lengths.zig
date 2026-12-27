//! Computed lengths and percentages in px.

const std = @import("std");
const css = @import("css");

const Allocator = std.mem.Allocator;
const Value = css.style_values.Value;

/// More than any box is long, and few enough for the numbers of a list: `calc(infinity * 1px)` is as good.
const farthest = 1e8;

/// `value` in px, a percentage of `whole`; null where it is none of the two (`auto`).
pub fn of(allocator: Allocator, value: Value, whole: f64) Allocator.Error!?f64 {
    const px = switch (value) {
        .length => |length| if (length.unit == .percent) length.value * whole / 100 else length.value,
        .calculation => |expression| px: {
            const computed = try expression.compute(allocator, .{ .percentage_basis = whole });
            defer computed.unref();
            break :px (computed.computedNumber() orelse return null).value;
        },
        else => return null,
    };
    return if (std.math.isNan(px)) 0 else std.math.clamp(px, -farthest, farthest);
}

/// `value` where it is a number, and nothing where it is none.
pub fn number(allocator: Allocator, value: Value) Allocator.Error!?f64 {
    const n = switch (value) {
        .number => |n| n,
        .integer => |n| @as(f64, @floatFromInt(n)),
        .length => |length| if (length.unit == .percent) length.value / 100 else return null,
        .calculation => |expression| n: {
            const computed = try expression.compute(allocator, .{});
            defer computed.unref();
            const n = computed.computedNumber() orelse return null;
            break :n if (n.unit == .percent) n.value / 100 else n.value;
        },
        else => return null,
    };
    return if (std.math.isNan(n)) 0 else n;
}
