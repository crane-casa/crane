//! The functions of a CSS calculation (CSS Values 4 10) on plain numbers, and a
//! calculation as a list of steps, for whoever works one out without its tree.
//!
//! A computed value has folded what is known of its calculations
//! (css.math_values; 10.10.1). The rest, `min(100%, 300px)`, waits for the size
//! that its percentages are of. The layout has that size and no CSS: it is given
//! the steps (platform.LayoutStyle.steps), and both sides call the functions
//! here, so that they answer alike.
//!
//! The browsers keep a tree beside the style, which their layout walks (Blink:
//! platform/geometry/calculation_value.h, CalculationExpressionNode; WebKit:
//! platform/calc/CalculationTree.h; Gecko: Stylo's calc::CalcNode, resolved by
//! CalcLengthPercentage::Resolve). A list has no pointers in it: a layout behind
//! the platform protocol copies it with the style, and compares it byte for byte.

const std = @import("std");
const dropping = @import("dropping");
const invariant = @import("invariant");

/// The mathematical functions but min(), max() and clamp() (10.3 to 10.7;
/// Values 5 9.1), as CSS writes them.
pub const Function = enum(u8) { round, mod, rem, sin, cos, tan, asin, acos, atan, atan2, pow, sqrt, hypot, log, exp, abs, sign, progress };

/// round()'s <rounding-strategy>.
pub const Rounding = enum(u8) { nearest, up, down, to_zero };

/// What `function` says beside its name and its arguments.
pub const Options = extern struct {
    rounding: Rounding = .nearest,
    /// The argument of sin(), cos() and tan() is an angle, in degrees, not a
    /// number of radians.
    degrees: bool = false,
    /// progress(no-clamp ...).
    no_clamp: bool = false,
};

/// `function` of up to three arguments: 0 for one it does not take, but that
/// log() has its base then. An angle it answers is in degrees. Of hypot(), which
/// takes any number, the first two; the next ones with its answer in turn.
pub fn apply(function: Function, options: Options, arguments: []const f64) f64 {
    const a = arguments[0];
    const b = if (arguments.len > 1) arguments[1] else @as(f64, 0);
    const to_degrees = 180.0 / std.math.pi;
    return switch (function) {
        .round, .mod, .rem => stepped(function, options.rounding, a, b),
        .sin, .cos, .tan => trigonometric(function, a, options.degrees),
        .asin => std.math.asin(a) * to_degrees,
        .acos => std.math.acos(a) * to_degrees,
        .atan => std.math.atan(a) * to_degrees,
        .atan2 => std.math.atan2(a, b) * to_degrees,
        .pow => power(a, b),
        .sqrt => @sqrt(a),
        .exp => @exp(a),
        .log => logarithm(a, if (arguments.len == 1) std.math.e else b),
        .abs => @abs(a),
        .sign => if (std.math.isNan(a) or a == 0) a else std.math.copysign(@as(f64, 1), a),
        .progress => progress(a, b, if (arguments.len > 2) arguments[2] else 0, options.no_clamp),
        // Q65: NaN is infectious, including alongside infinity. hypot rescales:
        // a sum of squares can overflow before its root is taken.
        .hypot => if (std.math.isNan(a) or std.math.isNan(b)) std.math.nan(f64) else std.math.hypot(a, b),
    };
}

/// Values5 §5: calculating a progress function, including equal endpoints.
fn progress(value: f64, start: f64, end: f64, no_clamp: bool) f64 {
    if (std.math.isNan(value) or std.math.isNan(start) or std.math.isNan(end)) return std.math.nan(f64);
    if (start == end) {
        if (!no_clamp or value == start) return 0;
        return if (value < start) -std.math.inf(f64) else std.math.inf(f64);
    }
    const result = (value - start) / (end - start);
    return if (no_clamp or std.math.isNan(result)) result else std.math.clamp(result, 0, 1);
}

/// Values 4 §10.3.1: special values precede arithmetic. The finite round
/// path uses remainders to avoid overflowing A/B; this is also the design
/// used by Blink platform/geometry/math_functions.h, independently written.
fn stepped(function: Function, strategy: Rounding, a: f64, b: f64) f64 {
    const nan = std.math.nan(f64);
    if (std.math.isNan(a) or std.math.isNan(b) or b == 0) return nan;
    if (function != .round) {
        if (std.math.isInf(a)) return nan;
        const opposite = std.math.signbit(a) != std.math.signbit(b);
        if (std.math.isInf(b)) return if (function == .mod and opposite) nan else a;
        const rem = @rem(a, b);
        if (function == .rem) return if (rem == 0) std.math.copysign(@as(f64, 0), a) else rem;
        if (rem == 0) return std.math.copysign(@as(f64, 0), b);
        return if (opposite) rem + b else rem;
    }
    if (std.math.isInf(a)) return if (std.math.isInf(b)) nan else a;
    if (a == 0) return a;
    if (std.math.isInf(b)) return switch (strategy) {
        .nearest, .to_zero => std.math.copysign(@as(f64, 0), a),
        .up => if (a > 0) std.math.inf(f64) else -@as(f64, 0),
        .down => if (a < 0) -std.math.inf(f64) else @as(f64, 0),
    };
    const remainder = @rem(a, @abs(b));
    if (remainder == 0) return a;
    const towards_zero = a - remainder;
    // Add the small quantities before A to preserve the step's fraction.
    const away_zero = a + (std.math.copysign(@abs(b), a) - remainder);
    const lo = if (a < 0) away_zero else towards_zero;
    const hi = if (a < 0) towards_zero else away_zero;
    const result = switch (strategy) {
        .up => hi,
        .down => lo,
        .to_zero => towards_zero,
        .nearest => if (a - lo < hi - a) lo else hi,
    };
    return if (result == 0) std.math.copysign(@as(f64, 0), a) else result;
}

/// §10.4: exact quadrants preserve zero and the specified degree asymptotes;
/// other inputs use the platform trigonometry, with radians for numbers.
fn trigonometric(function: Function, a: f64, degrees: bool) f64 {
    if (!std.math.isFinite(a)) return std.math.nan(f64);
    if (a == 0) return if (function == .cos) 1 else a;
    if (degrees) {
        const turned = @rem(a, 360);
        if (@rem(turned, 90) == 0) {
            if (function == .sin) return if (turned == 90 or turned == -270) 1 else if (turned == -90 or turned == 270) -1 else 0;
            if (function == .cos) return if (turned == 0) 1 else if (@abs(turned) == 180) -1 else 0;
            return if (turned == 90 or turned == -270) std.math.inf(f64) else if (turned == -90 or turned == 270) -std.math.inf(f64) else 0;
        }
        if (function == .tan and @rem(turned, 45) == 0) return if (@rem(turned, 180) == 45 or @rem(turned, 180) == -135) 1 else -1;
    }
    const radians = if (degrees) @rem(a, 360) * (std.math.pi / 180.0) else a;
    return switch (function) {
        .sin => @sin(radians),
        .cos => @cos(radians),
        .tan => std.math.tan(radians),
        else => invariant.fail(@src(), "only sin, cos and tan call trigonometric"),
    };
}

fn power(a: f64, b: f64) f64 {
    // Q65: aligned C156/F158/S27 agree on these 1 results despite the
    // infectious-NaN rule, csswg-drafts bfdc89260c (2019-07-30), tested by
    // wpt ab1720909f (2026-09-25). Recheck as browser results change:
    // Chromium main math_functions.h has since adopted the spec rule.
    if (b == 0 or a == 1 or (@abs(a) == 1 and std.math.isInf(b))) return 1;
    return std.math.pow(f64, a, b);
}

fn logarithm(a: f64, base: f64) f64 {
    // Q68: C156/F158/S27 agree on ordinary log(A)/log(B), including
    // base 1 and the sign of zero for A=1, 0<B<1. The spec tables are
    // from 2019 (f1a62a0805, e9e7587b7d), not a newer-rule lag.
    // Recheck when two shipping browsers adopt the spec special values.
    if (std.math.isNan(a) or std.math.isNan(base) or a < 0 or base <= 0) return std.math.nan(f64);
    return @log(a) / @log(base);
}

/// min() of two: NaN is infectious (10.9.2), and of two zeros it is the
/// negative one.
pub fn minimum(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == 0 and b == 0) return if (std.math.signbit(a) or std.math.signbit(b)) -@as(f64, 0.0) else 0;
    return @min(a, b);
}

/// max() of two (`minimum`).
pub fn maximum(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
    if (a == 0 and b == 0) return if (std.math.signbit(a) and std.math.signbit(b)) -@as(f64, 0.0) else 0;
    return @max(a, b);
}

/// One step of a calculation: a value put on a stack, or the values on top of it
/// replaced by what comes of them (reverse Polish notation). What is left at the
/// end is the answer.
pub const Step = extern struct {
    kind: Kind = .value,
    /// Of a `.function`: which, what it says besides, and how many of the last
    /// values it takes (1 to 3).
    function: Function = .abs,
    options: Options = .{},
    count: u8 = 0,
    /// Of a `.value`: `px`, a number or degrees too, and `percent` hundredths of
    /// the size that percentages are of.
    px: f64 = 0,
    percent: f64 = 0,

    pub const Kind = enum(u8) {
        value,
        /// The last two values.
        add,
        multiply,
        min,
        max,
        /// The last one.
        negate,
        invert,
        /// The last three: the least, the value, the most.
        clamp,
        function,
        /// What a layout knows alone and a list of answers has (`answer`): the one of the number `px`. `count` is 1 where the last value is what it is
        /// instead when there is none, and 0 where nothing is said for that.
        question,
    };
};

/// The most values a list of steps may have waiting (`List`).
pub const max_waiting = 256;

/// What `steps` come to where percentages are of `basis`: NaN and infinity too
/// (the caller's to censor: 10.12).
pub fn evaluate(steps: []const Step, basis: f64) f64 {
    // A step puts one value on the stack at most. Most lists are short, and a
    // safe build fills the stack before it is used.
    return if (steps.len <= 12) evaluateIn(12, steps, basis) else evaluateIn(max_waiting, steps, basis);
}

noinline fn evaluateIn(comptime room: usize, steps: []const Step, basis: f64) f64 {
    var values: [room]f64 = undefined;
    var count: usize = 0;
    for (steps) |*step| {
        const taken: usize = switch (step.kind) {
            .value => 0,
            .negate, .invert => 1,
            .add, .multiply, .min, .max => 2,
            .clamp => 3,
            .function, .question => step.count,
        };
        count -= taken;
        const last = values[count..][0..taken];
        values[count] = switch (step.kind) {
            .value => step.px + step.percent / 100 * basis,
            .add => last[0] + last[1],
            .multiply => last[0] * last[1],
            .min => minimum(last[0], last[1]),
            .max => maximum(last[0], last[1]),
            .negate => -last[0],
            .invert => 1 / last[0],
            // Values 4 10.2: "clamp(MIN, VAL, MAX) ... is resolved exactly as max(MIN, min(VAL, MAX))".
            .clamp => maximum(last[0], minimum(last[1], last[2])),
            .function => apply(step.function, step.options, last),
            // (Nobody has answered: what is said for that.)
            .question => if (taken == 1) last[0] else 0,
        };
        count += 1;
    }
    return values[0];
}

/// Makes a list of steps, one after the other. Two values that are known meet at
/// once: a sum of lengths and percentages, or one times a number, is one value.
pub const List = struct {
    steps: *std.ArrayList(Step),
    allocator: std.mem.Allocator,
    /// Where this one begins in `steps`.
    start: usize,
    /// How many values wait on the stack here.
    waiting: usize = 0,

    pub const Error = std.mem.Allocator.Error || error{TooDeep};

    pub fn begin(steps: *std.ArrayList(Step), allocator: std.mem.Allocator) List {
        return .{ .steps = steps, .allocator = allocator, .start = steps.items.len };
    }

    pub fn made(self: *const List) []Step {
        return self.steps.items[self.start..];
    }

    pub fn value(self: *List, px: f64, percent: f64) Error!void {
        if (self.waiting == max_waiting) return error.TooDeep;
        try self.steps.append(self.allocator, .{ .px = px, .percent = percent });
        self.waiting += 1;
    }

    /// The last two values, one after the other, are both known.
    fn known(self: *const List) ?*[2]Step {
        const steps = self.made();
        if (steps.len < 2) return null;
        const last = steps[steps.len - 2 ..][0..2];
        return if (last[0].kind == .value and last[1].kind == .value) last else null;
    }

    pub fn add(self: *List) Error!void {
        self.waiting -= 1;
        if (self.known()) |last| {
            last[0].px += last[1].px;
            last[0].percent += last[1].percent;
            self.steps.items.len -= 1;
        } else try self.steps.append(self.allocator, .{ .kind = .add });
    }

    pub fn multiply(self: *List) Error!void {
        self.waiting -= 1;
        if (self.known()) |last| if (last[0].percent == 0 or last[1].percent == 0) {
            const factor = if (last[1].percent == 0) last[1].px else last[0].px;
            const product = if (last[1].percent == 0) last[0] else last[1];
            last[0].px = product.px * factor;
            // 0% of infinity is no number that a size makes.
            last[0].percent = if (product.percent == 0) 0 else product.percent * factor;
            self.steps.items.len -= 1;
            return;
        };
        try self.steps.append(self.allocator, .{ .kind = .multiply });
    }

    pub fn negate(self: *List) Error!void {
        const last = &self.steps.items[self.steps.items.len - 1];
        if (last.kind != .value) return self.steps.append(self.allocator, .{ .kind = .negate });
        last.px = -last.px;
        last.percent = -last.percent;
    }

    pub fn invert(self: *List) Error!void {
        const last = &self.steps.items[self.steps.items.len - 1];
        if (last.kind != .value or last.percent != 0) return self.steps.append(self.allocator, .{ .kind = .invert });
        last.px = 1 / last.px;
    }

    /// `.min` or `.max` of the last two values.
    pub fn compare(self: *List, kind: Step.Kind) Error!void {
        self.waiting -= 1;
        try self.steps.append(self.allocator, .{ .kind = kind });
    }

    pub fn clamp(self: *List) Error!void {
        self.waiting -= 2;
        try self.steps.append(self.allocator, .{ .kind = .clamp });
    }

    /// Question `number` (`Step.Kind.question`), `instead`: the last value is what it is without an answer.
    pub fn ask(self: *List, number: usize, instead: bool) Error!void {
        if (!instead) {
            if (self.waiting == max_waiting) return error.TooDeep;
            self.waiting += 1;
        }
        try self.steps.append(self.allocator, .{ .kind = .question, .px = @floatFromInt(number), .count = @intFromBool(instead) });
    }

    /// `steps`, whose questions have `answers` by their numbers, NaN for one that has none: false where nothing is said for that.
    pub fn answer(self: *List, steps: []const Step, answers: []const f64) Error!bool {
        // Where what each of the waiting values is made of begins.
        var begins: [max_waiting]usize = undefined;
        for (steps) |*step| {
            const at = self.steps.items.len;
            switch (step.kind) {
                .value => {
                    try self.value(step.px, step.percent);
                    begins[self.waiting - 1] = at;
                },
                .add => try self.add(),
                .multiply => try self.multiply(),
                .min, .max => try self.compare(step.kind),
                .negate => try self.negate(),
                .invert => try self.invert(),
                .clamp => try self.clamp(),
                .function => try self.call(step.function, step.options, step.count),
                .question => {
                    const own = answers[@trunc(step.px)];
                    if (std.math.isNan(own)) {
                        if (step.count == 0) return false;
                        continue;
                    }
                    if (step.count != 0) {
                        self.waiting -= 1;
                        dropping.from(self.steps, begins[self.waiting]);
                    }
                    const from = self.steps.items.len;
                    try self.value(own, 0);
                    begins[self.waiting - 1] = from;
                },
            }
        }
        return true;
    }

    pub fn call(self: *List, function: Function, options: Options, count: u8) Error!void {
        self.waiting -= count - 1;
        try self.steps.append(self.allocator, .{ .kind = .function, .function = function, .options = options, .count = count });
    }
};
