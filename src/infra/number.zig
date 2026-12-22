//! A number's text as ECMAScript writes it. Not Infra's own: here because the
//! engine adapter writes numbers as well as the DOM does, and both import Infra.

const std = @import("std");
const invariant = @import("invariant");

/// ECMA-262 Number::toString(x) (radix 10): "the best representation of the
/// number as a floating-point number" (HTML 2.3.4.3). The digits are the
/// shortest that round-trip, the closest of those to `x` - which is what
/// Ryu, behind `std.fmt.float`, produces; the layout is ECMAScript's, which
/// `{d}` is not (1e21 is "1e+21", 1e-7 is "1e-7").
pub fn numberToString(buffer: *[32]u8, x: f64) []const u8 {
    // Steps 1-3.
    if (std.math.isNan(x)) return "NaN";
    if (x == 0) return "0";
    if (std.math.isInf(x)) return if (x < 0) "-Infinity" else "Infinity";

    // Step 5: k digits, and n with x = 0.d1..dk * 10^n.
    var scientific: [std.fmt.float.bufferSize(.scientific, f64)]u8 = undefined;
    const rendered = std.fmt.float.render(&scientific, @abs(x), .{ .mode = .scientific }) catch |err| invariant.unexpected(err, @src());
    const e_at = std.mem.indexOfScalar(u8, rendered, 'e').?;
    var digits: [20]u8 = undefined;
    var k: usize = 0;
    for (rendered[0..e_at]) |c| {
        if (c == '.') continue;
        digits[k] = c;
        k += 1;
    }
    while (k > 1 and digits[k - 1] == '0') k -= 1;
    const n: i32 = (std.fmt.parseInt(i32, rendered[e_at + 1 ..], 10) catch |err| invariant.unexpected(err, @src())) + 1;

    var w = std.Io.Writer.fixed(buffer);
    // Step 4.
    if (x < 0) w.writeByte('-') catch |err| invariant.unexpected(err, @src());
    const kk: i32 = @intCast(k);
    if (kk <= n and n <= 21) {
        // Step 6: the digits, then n - k zeros.
        w.writeAll(digits[0..k]) catch |err| invariant.unexpected(err, @src());
        w.splatByteAll('0', @intCast(n - kk)) catch |err| invariant.unexpected(err, @src());
    } else if (0 < n and n <= 21) {
        // Step 7: the first n digits, a point, the rest.
        const point: usize = @intCast(n);
        w.writeAll(digits[0..point]) catch |err| invariant.unexpected(err, @src());
        w.writeByte('.') catch |err| invariant.unexpected(err, @src());
        w.writeAll(digits[point..k]) catch |err| invariant.unexpected(err, @src());
    } else if (-6 < n and n <= 0) {
        // Step 8: "0.", -n zeros, the digits.
        w.writeAll("0.") catch |err| invariant.unexpected(err, @src());
        w.splatByteAll('0', @intCast(-n)) catch |err| invariant.unexpected(err, @src());
        w.writeAll(digits[0..k]) catch |err| invariant.unexpected(err, @src());
    } else {
        // Steps 9-10: exponential, with the exponent's sign always written.
        const e = n - 1;
        w.writeByte(digits[0]) catch |err| invariant.unexpected(err, @src());
        if (k > 1) {
            w.writeByte('.') catch |err| invariant.unexpected(err, @src());
            w.writeAll(digits[1..k]) catch |err| invariant.unexpected(err, @src());
        }
        w.print("e{c}{d}", .{ @as(u8, if (e < 0) '-' else '+'), @abs(e) }) catch |err| invariant.unexpected(err, @src());
    }
    return w.buffered();
}

test "a number's text is the shortest that reads back as it, laid out as ECMAScript does" {
    const cases = [_]struct { f64, []const u8 }{
        .{ 0, "0" },                                           .{ -0.0, "0" },
        .{ 42, "42" },                                         .{ -1.5, "-1.5" },
        .{ 0.1, "0.1" },                                       .{ 1.0 / 3.0, "0.3333333333333333" },
        .{ 123456789.125, "123456789.125" },                   .{ 1e20, "100000000000000000000" },
        .{ 123456789012345680000.0, "123456789012345680000" }, .{ 1e21, "1e+21" },
        .{ -1.25e25, "-1.25e+25" },                            .{ 0.000001, "0.000001" },
        .{ 1e-7, "1e-7" },                                     .{ 1.25e-10, "1.25e-10" },
        .{ 5e-324, "5e-324" },                                 .{ 1.7976931348623157e308, "1.7976931348623157e+308" },
        .{ 9007199254740993.0, "9007199254740992" },           .{ std.math.nan(f64), "NaN" },
        .{ std.math.inf(f64), "Infinity" },                    .{ -std.math.inf(f64), "-Infinity" },
    };
    for (cases) |case| {
        var buffer: [32]u8 = undefined;
        try std.testing.expectEqualStrings(case[1], numberToString(&buffer, case[0]));
    }
}
