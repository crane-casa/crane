//! MathML Core §3.1 math-depth: auto-add | add(<integer>) | <integer>
//! (lane maj1). Specified, add(<integer>) is kept as its canonical text
//! "add(N)"; the computed value is an integer, from the inherited
//! math-depth (and math-style for auto-add) - see `compute`.
//!
//! The browsers agree (wpt.fyi 2358bd4835, mathml/relations/css-styling/
//! parsing/math-depth-{valid,invalid,computed}.html: Chrome, Firefox and
//! Safari pass all).
const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const math_values = @import("math_values.zig");
const tokenizer = @import("tokenizer.zig");

const Value = values.Value;

pub fn parse(options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?Value {
    if (properties.takeKeyword(stream, &.{.auto_add})) |k| return Value.kw(k);
    const token = stream.peek();
    if (token.token_type == .function and tokenizer.nameEql(token.value, "add")) {
        // add(<integer>): one integer token, whitespace around it allowed.
        _ = stream.next();
        if (stream.next().token_type != .left_paren) return null;
        const n = integerToken(stream) orelse return null;
        if (stream.next().token_type != .right_paren) return null;
        var text: [32]u8 = undefined;
        return .{ .text = try values.SharedText.create(options.allocator, std.fmt.bufPrint(&text, "add({d})", .{n}) catch |err| invariant.unexpected(err, @src())) };
    }
    if (math_values.isFunction(token)) return properties.mathValue(options, stream, .{ .kind = .integer, .minimum = std.math.minInt(i32), .maximum = std.math.maxInt(i32), .minimum_kind = .representation, .maximum_kind = .representation });
    const n = integerToken(stream) orelse return null;
    return .{ .integer = n };
}

/// An <integer> token, consumed, clamped to the i32 range.
fn integerToken(stream: *properties.Stream) ?i32 {
    const token = stream.peek();
    if (token.token_type != .number or !token.is_integer) return null;
    const n = token.numeric_value orelse return null;
    _ = stream.next();
    return @intFromFloat(std.math.clamp(n, @as(f64, std.math.minInt(i32)), @as(f64, std.math.maxInt(i32))));
}

/// MathML Core §3.1, the computed value: "If the specified value of
/// math-depth is auto-add and the inherited value of math-style is compact
/// then the computed value of math-depth of the element is its inherited
/// value plus one"; auto-add otherwise is the inherited value; "If the
/// specified value of math-depth is of the form add(<integer>) then the
/// computed value of math-depth of the element is its inherited value plus
/// the specified integer"; "If the specified value of math-depth is of the
/// form <integer> then the computed value of math-depth of the element is
/// the specified integer." Null for a value of another kind.
pub fn compute(specified: Value, inherited_depth: i32, inherited_compact: bool) ?i32 {
    switch (specified) {
        .keyword => |k| if (k == .auto_add) return if (inherited_compact) inherited_depth +| 1 else inherited_depth,
        .integer => |n| return n,
        .text => |t| if (std.mem.startsWith(u8, t.bytes, "add(") and t.bytes.len > 5) {
            const n = std.fmt.parseInt(i32, t.bytes[4 .. t.bytes.len - 1], 10) catch return null;
            return inherited_depth +| n;
        },
        else => {},
    }
    return null;
}

/// How much smaller a font has its scripts, and the scripts of those (MathML Core 5.1, `scriptPercentScaleDown` and `scriptScriptPercentScaleDown`).
pub const Scales = struct {
    script: f64,
    script_script: f64,

    /// "... or 0.71 if ... is null or not available", and 0.5041.
    pub const usual: Scales = .{ .script = 0.71, .script_script = 0.5041 };
};

/// MathML Core 4.5: `size`, the inherited font-size of an element whose own is `math`, where the inherited math-depth is `inherited` and its own is `own`. (A font
/// without a MATH table has the usual scales, whose third step, by which it is not to go, comes to the same as the fifth: 0.5041 is 0.71 twice.)
pub fn scaled(size: f64, inherited: i32, own: i32, scales: Scales) f64 {
    // 1. "Let A be the inherited math-depth value, B the computed math-depth value, C be 0.71 and S be 1.0".
    // 2. "If B < A, swap A and B and set InvertScaleFactor to true."
    const a = @min(inherited, own);
    const b = @max(inherited, own);
    var s: f64 = 1;
    // 3. "Let E be B - A, which is positive."
    var e = @as(f64, @floatFromInt(b)) - @as(f64, @floatFromInt(a));
    if (e == 0) return size;
    // 4.
    if (a <= 0 and b >= 2) {
        s *= scales.script_script;
        e -= 2;
    } else if (a == 1) {
        s *= scales.script_script / scales.script;
        e -= 1;
    } else if (b == 1) {
        s *= scales.script;
        e -= 1;
    }
    // 5. "Multiply S by C^E."
    s *= std.math.pow(f64, Scales.usual.script, e);
    // 6. "Return S if InvertScaleFactor is false and 1/S otherwise."
    return if (own < inherited) size / s else size * s;
}

test "font-size: math goes by the steps that a font has for its scripts, and by 0.71 past them" {
    const near = struct {
        fn near(expected: f64, actual: f64) !void {
            try std.testing.expectApproxEqAbs(expected, actual, 1e-9);
        }
    }.near;
    const font: Scales = .{ .script = 0.8, .script_script = 0.4 };
    try near(100, scaled(100, 1, 1, font));
    try near(80, scaled(100, 0, 1, font));
    try near(40, scaled(100, 0, 2, font));
    try near(50, scaled(100, 1, 2, font));
    try near(40 * 0.71, scaled(100, 0, 3, font));
    try near(71, scaled(100, 2, 3, font));
    // From below 0 to 1: one step of the font's, and the rest by 0.71.
    try near(80 * 0.71, scaled(100, -1, 1, font));
    // And back up.
    try near(125, scaled(100, 1, 0, font));
    try near(250, scaled(100, 2, 0, font));
    try near(71, scaled(100, 0, 1, .usual));
    try near(50.41, scaled(100, 0, 2, .usual));
}

test "math-depth computes from the inherited depth and style" {
    try std.testing.expectEqual(@as(?i32, 3), compute(Value.kw(.auto_add), 2, true));
    try std.testing.expectEqual(@as(?i32, 2), compute(Value.kw(.auto_add), 2, false));
    try std.testing.expectEqual(@as(?i32, 5), compute(.{ .integer = 5 }, 2, true));
}
