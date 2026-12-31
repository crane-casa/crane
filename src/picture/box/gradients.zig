//! CSS gradients as a list has them (CSS Images 3 3, Images 4 3): the line, the circles or the centre, and the stops with their places worked out.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const colors = @import("colors.zig");
const lengths = @import("lengths.zig");
const root = @import("root.zig");

const Allocator = std.mem.Allocator;
const Asked = root.Asked;
const Error = root.Error;
const Gradient = css.gradient_values.Gradient;
const spaces = css.color_spaces;
const pi = std.math.pi;

/// `gradient` as an image that is where `at` is, for what is painted there. Null: there is nothing to be seen of it.
pub fn paint(asked: *const Asked, gradient: *const Gradient, at: dl.Rect) Error!?dl.Paint {
    const w: f64 = at.width;
    const h: f64 = at.height;
    // Images 4 2.6: a gradient whose box has no width or height draws nothing.
    if (w <= 0 or h <= 0) return null;
    return switch (gradient.function.kind) {
        .linear => linear(asked, gradient, at),
        .radial => radial(asked, gradient, at),
        .conic => conic(asked, gradient, at),
    };
}

/// A stop where it is along the line: 0 at its beginning, 1 at its end.
const Stop = struct { at: f64, color: spaces.Components };

fn linear(asked: *const Asked, gradient: *const Gradient, box: dl.Rect) Error!?dl.Paint {
    const w: f64 = box.width;
    const h: f64 = box.height;
    // Which way it goes, as x and y with y down (3.1.1: "0deg points upward, and positive angles represent clockwise rotation").
    var way: [2]f64 = .{ 0, 1 };
    if (gradient.numbers[0]) |number| {
        const angle = degreesOf(asked, number) catch |err| return err;
        way = turned(if (gradient.function.prefixed) 90 - angle else angle);
    } else if (gradient.corner) |corner| {
        const x: f64 = if (corner.horizontal) |side| (if (side == .right) 1 else -1) else 0;
        const y: f64 = if (corner.vertical) |side| (if (side == .bottom) 1 else -1) else 0;
        // Into a corner: "the 50% point ... intersects the two neighboring corners", so its colours are across the other diagonal.
        // (Of one with a prefix they are across this one.)
        way = if (x == 0 or y == 0) .{ x, y } else if (gradient.function.prefixed) unit(.{ x * w, y * h }) else unit(.{ x * h, y * w });
    }
    // 3.1: from where a line across it meets the corner that is farthest back to where one meets the one farthest ahead.
    const length = @abs(way[0]) * w + @abs(way[1]) * h;
    const middle = [2]f64{ box.x + w / 2, box.y + h / 2 };
    const stops = try placed(asked, gradient, length);
    if (stops.len == 0) return null;
    const line = try spanned(asked, gradient, stops, .free);
    if (line.flat) |color| return .of(color);
    const from = line.from - 0.5;
    const until = line.until - 0.5;
    return try asked.to.gradient(.{
        .kind = .linear,
        .spread = if (gradient.function.repeating) .repeat else .pad,
        .from = point(middle[0] + way[0] * length * from, middle[1] + way[1] * length * from),
        .to = point(middle[0] + way[0] * length * until, middle[1] + way[1] * length * until),
    }, line.stops, 1);
}

fn radial(asked: *const Asked, gradient: *const Gradient, box: dl.Rect) Error!?dl.Paint {
    const w: f64 = box.width;
    const h: f64 = box.height;
    const center = try centerOf(asked, gradient, w, h);
    const x = [2]f64{ @abs(center[0]), @abs(w - center[0]) };
    const y = [2]f64{ @abs(center[1]), @abs(h - center[1]) };
    var across: f64 = 0;
    var down: f64 = 0;
    if (gradient.numbers[1]) |first| {
        across = @max(0, try lengthOf(asked, first, w));
        down = if (gradient.numbers[2]) |second| @max(0, try lengthOf(asked, second, h)) else across;
    } else if (gradient.circle) {
        across = switch (gradient.extent) {
            .closest_side => @min(@min(x[0], x[1]), @min(y[0], y[1])),
            .farthest_side => @max(@max(x[0], x[1]), @max(y[0], y[1])),
            .closest_corner => std.math.hypot(@min(x[0], x[1]), @min(y[0], y[1])),
            .farthest_corner => std.math.hypot(@max(x[0], x[1]), @max(y[0], y[1])),
        };
        down = across;
    } else {
        const near = gradient.extent == .closest_side or gradient.extent == .closest_corner;
        across = if (near) @min(x[0], x[1]) else @max(x[0], x[1]);
        down = if (near) @min(y[0], y[1]) else @max(y[0], y[1]);
        // 3.2.2: that of a corner has "the same aspect ratio it would have" for the sides, and goes through it: larger by the root of 2.
        if (gradient.extent == .closest_corner or gradient.extent == .farthest_corner) {
            across *= std.math.sqrt2;
            down *= std.math.sqrt2;
        }
    }
    // 3.2.3: one without a size is as good as one that is hardly there. An ellipse of no width is so narrow that all beside it is its last colour, and one of no height too.
    const least = 1e-4;
    const flat = across < least or down < least;
    if (flat) {
        across = if (gradient.circle or across >= least) @max(across, least) else least;
        down = if (gradient.circle) across else least;
        across = down;
    }
    const stops = try placed(asked, gradient, across);
    if (stops.len == 0) return null;
    const line = try spanned(asked, gradient, stops, .from_zero);
    if (line.flat) |color| return .of(color);
    const own = point(box.x + center[0], box.y + center[1]);
    // An ellipse is a circle that was made higher or lower.
    const ratio = down / across;
    return try asked.to.gradient(.{
        .kind = .radial,
        .spread = if (gradient.function.repeating) .repeat else .pad,
        .from_radius = @floatCast(line.from * across),
        .to_radius = @floatCast(line.until * across),
        .matrix = .{ .d = @floatCast(ratio), .e = own.x, .f = own.y },
    }, line.stops, 1);
}

fn conic(asked: *const Asked, gradient: *const Gradient, box: dl.Rect) Error!?dl.Paint {
    const center = try centerOf(asked, gradient, box.width, box.height);
    const from = if (gradient.numbers[0]) |number| try degreesOf(asked, number) else 0;
    const stops = try placed(asked, gradient, null);
    if (stops.len == 0) return null;
    const line = try spanned(asked, gradient, stops, .turn);
    if (line.flat) |color| return .of(color);
    return try asked.to.gradient(.{
        .kind = .conic,
        .from = point(box.x + center[0], box.y + center[1]),
        // A list's angles begin at the right, and CSS's at the top.
        .angle = @floatCast((@mod(from, 360) - 90) * pi / 180),
    }, line.stops, 1);
}

/// The middle of a radial or a conic gradient, from the corner of its box.
fn centerOf(asked: *const Asked, gradient: *const Gradient, w: f64, h: f64) Error![2]f64 {
    const position = gradient.position orelse return .{ w / 2, h / 2 };
    if (position.data != .computed) return .{ w / 2, h / 2 };
    const axes = &position.data.computed;
    return .{ try offsetOf(asked, &axes[0], w), try offsetOf(asked, &axes[1], h) };
}

/// Where a position is on an axis so `long`.
pub fn offsetOf(asked: *const Asked, offset: *const css.position_values.Offset, long: f64) Error!f64 {
    const own = try lengths.of(asked.scratch, offset.value, long) orelse 0;
    return if (offset.complement) long - own else own;
}

/// The places of the stops, by the steps of Images 4 3.5.3; `length` is that of the line in px, null for a turn.
fn placed(asked: *const Asked, gradient: *const Gradient, length: ?f64) Error![]const Stop {
    const Found = struct { at: ?f64, color: ?spaces.Components };
    var all: std.ArrayList(Found) = .empty;
    for (gradient.stops) |*stop| {
        const color = if (stop.color) |own| try componentsOf(asked, own) else null;
        var any = false;
        for (stop.offsets) |given| {
            const number = given orelse continue;
            any = true;
            const at = if (length) |long| (if (long > 0) try lengthOf(asked, number, long) / long else 0) else try turnOf(asked, number);
            try all.append(asked.scratch, .{ .at = at, .color = color });
        }
        if (!any) try all.append(asked.scratch, .{ .at = null, .color = color });
    }
    const items = all.items;
    if (items.len == 0) return &.{};
    // "If the first color stop does not have a position, set its position to 0%. If the last color stop does not have a position, set its position to 100%."
    if (items[0].at == null) items[0].at = 0;
    if (items[items.len - 1].at == null) items[items.len - 1].at = 1;
    // "If a color stop or transition hint has a position that is less than the specified position of any color stop or transition hint before it in the list, set its position
    // to be equal to the largest specified position of any color stop or transition hint before it."
    var most = items[0].at.?;
    for (items) |*item| if (item.at) |at| {
        most = @max(most, at);
        item.at = most;
    };
    // "If any color stop still does not have a position, then, for each run of adjacent color stops without positions, set their positions so that they are evenly spaced
    // between the preceding and following color stops with positions."
    var i: usize = 0;
    while (i < items.len) : (i += 1) {
        if (items[i].at != null) continue;
        var end = i;
        while (items[end].at == null) end += 1;
        const before = items[i - 1].at.?;
        const step = (items[end].at.? - before) / @as(f64, @floatFromInt(end - i + 1));
        for (items[i..end], 1..) |*item, k| item.at = before + step * @as(f64, @floatFromInt(k));
        i = end;
    }
    // The colours between two stops, as many as it takes to have them right where they go over into one another in sRGB.
    var out: std.ArrayList(Stop) = .empty;
    const space: spaces.Space = if (gradient.method) |method| method.space else if (gradient.legacy) .srgb else .oklab;
    const hue: spaces.HueMethod = if (gradient.method) |method| method.hue else .shorter;
    i = 0;
    while (i < items.len) : (i += 1) {
        const color = items[i].color orelse continue;
        try out.append(asked.scratch, .{ .at = items[i].at.?, .color = color });
        const is_hinted = i + 2 < items.len and items[i + 1].color == null;
        const next = i + @as(usize, if (is_hinted) 2 else 1);
        if (next >= items.len) continue;
        const other = items[next].color orelse continue;
        const from = items[i].at.?;
        const long = items[next].at.? - from;
        if (long <= 0) continue;
        const middle: f64 = if (is_hinted) (items[i + 1].at.? - from) / long else 0.5;
        if (space == .srgb and middle == 0.5) continue;
        // A hint at an end is a hard edge there.
        if (middle <= 0 or middle >= 1) {
            try out.append(asked.scratch, if (middle <= 0) .{ .at = from, .color = other } else .{ .at = from + long, .color = color });
            continue;
        }
        const way: Way = .{ .color = color, .other = other, .space = space, .hue = hue, .middle = middle, .from = from, .long = long };
        // A hue that goes the long way round comes back to where it was: so none is asked for the middle alone.
        const parts: usize = if (space.hue() != null) 8 else 2;
        var before = way.at(0);
        for (1..parts + 1) |k| {
            const t = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(parts));
            const behind = way.at(t);
            try way.fill(asked.scratch, &out, before, t - 1 / @as(f64, @floatFromInt(parts)), behind, t, 0);
            if (k != parts) try out.append(asked.scratch, behind);
            before = behind;
        }
    }
    return out.items;
}

/// The colours from one stop to the next one.
const Way = struct {
    color: spaces.Components,
    other: spaces.Components,
    space: spaces.Space,
    hue: spaces.HueMethod,
    /// Where the colour in the middle is, between the two ends.
    middle: f64,
    from: f64,
    long: f64,

    fn at(self: *const Way, t: f64) Stop {
        // 3.5.2: "Let C be the color weighting: P^(log(.5)/log(H))".
        const weight = std.math.pow(f64, t, @log(0.5) / @log(self.middle));
        return .{ .at = self.from + self.long * t, .color = spaces.interpolate(self.color, self.other, self.space, self.hue, weight).convert(.srgb) };
    }

    /// Puts stops between `a` and `b` where the colour is not the one that sRGB has there, by half a step of 255 or more: one that is mixed in light goes up steeply from black.
    fn fill(self: *const Way, scratch: Allocator, out: *std.ArrayList(Stop), a: Stop, from: f64, b: Stop, until: f64, depth: u8) Error!void {
        if (depth == 7) return;
        const t = (from + until) / 2;
        const half = self.at(t);
        var off: f64 = 0;
        for (0..4) |i| off = @max(off, @abs(half.color.channel(i) - (a.color.channel(i) + b.color.channel(i)) / 2));
        if (off * 510 < 1) return;
        try self.fill(scratch, out, a, from, half, t, depth + 1);
        try out.append(scratch, half);
        try self.fill(scratch, out, half, t, b, until, depth + 1);
    }
};

/// `stops`, whose colours go over into one another by their light (`color-interpolation: linearRGB`, SVG 2 13.9), with as many between them as show that; how much is seen of each goes on evenly.
pub fn byLight(scratch: Allocator, stops: []const dl.Stop) Error![]const dl.Stop {
    var out: std.ArrayList(dl.Stop) = .empty;
    for (stops, 0..) |stop, i| {
        const before = if (i == 0) stop else stops[i - 1];
        const long = stop.offset - before.offset;
        if (long > 0) {
            const way: Way = .{ .color = opaqueOf(before.color), .other = opaqueOf(stop.color), .space = .srgb_linear, .hue = .shorter, .middle = 0.5, .from = before.offset, .long = long };
            var between_: std.ArrayList(Stop) = .empty;
            try way.fill(scratch, &between_, way.at(0), 0, way.at(1), 1, 0);
            for (between_.items) |one| {
                const at: f32 = @floatCast(one.at);
                try out.append(scratch, .{ .offset = at, .color = listed(one.color).withAlpha(before.color.alpha + (stop.color.alpha - before.color.alpha) * (at - before.offset) / long) });
            }
        }
        try out.append(scratch, stop);
    }
    return out.items;
}

fn opaqueOf(color: dl.Color) spaces.Components {
    return .{ .space = .srgb, .channels = .{ color.red, color.green, color.blue } };
}

const Line = struct {
    /// Where the list's line begins and ends, as `Stop.at` has it.
    from: f64 = 0,
    until: f64 = 1,
    stops: []const dl.Stop = &.{},
    /// It is one colour.
    flat: ?dl.Color = null,
};

/// `stops`, whose places may be anywhere, as a list has them: between 0 and 1 of a line that begins at the first one and ends at the last.
fn spanned(asked: *const Asked, gradient: *const Gradient, stops: []const Stop, may_begin: enum { free, from_zero, turn }) Error!Line {
    const repeats = gradient.function.repeating;
    const first = stops[0].at;
    const last = stops[stops.len - 1].at;
    var out: std.ArrayList(dl.Stop) = .empty;
    const scratch = asked.scratch;
    if (repeats) {
        // One whose stops are all at one place repeats nothing: it is in the last one's color, in Chrome 160, Firefox 162 and Safari 27.3 (WPT css/css-images/normalization-linear-degenerate.html and
        // its neighbours). (3.6 had the average of all.)
        if (last - first < 1e-6) return .{ .flat = listed(stops[stops.len - 1].color) };
        if (may_begin == .turn) {
            // A list's turn is one turn: so it has all of them in it.
            const period = last - first;
            var turn = @floor(-last / period);
            if (1 / period > 4096) return .{ .flat = averageOf(stops) };
            while (first + turn * period < 1) : (turn += 1) for (stops, 0..) |stop, i| {
                const at = stop.at + turn * period;
                // What is over an end is cut there.
                const before = if (i == 0) null else stops[i - 1];
                if (before) |other| for ([2]f64{ 0, 1 }) |end| {
                    if (other.at + turn * period < end and at > end) try out.append(scratch, .{ .offset = @floatCast(end), .color = between(other, stop, end - turn * period) });
                };
                if (at >= 0 and at <= 1) try out.append(scratch, .{ .offset = @floatCast(at), .color = listed(stop.color) });
            };
            return if (out.items.len == 0) .{ .flat = averageOf(stops) } else .{ .stops = out.items };
        }
        for (stops) |stop| try out.append(scratch, .{ .offset = @floatCast(std.math.clamp((stop.at - first) / (last - first), 0, 1)), .color = listed(stop.color) });
        // A circle has no radius below 0, and what repeats is the same some lengths on.
        const on = if (may_begin == .from_zero and first < 0) @ceil(-first / (last - first)) * (last - first) else 0;
        return .{ .from = first + on, .until = last + on, .stops = out.items };
    }
    if (may_begin == .free) {
        // (All at one place: a hard edge there.)
        const long = last - first;
        for (stops) |stop| try out.append(scratch, .{ .offset = if (long > 0) @floatCast(std.math.clamp((stop.at - first) / long, 0, 1)) else 0, .color = listed(stop.color) });
        if (long <= 0) {
            // Nothing that is before the first stop is at 0, but for a line that begins there.
            const edge = 1e-5;
            var two: std.ArrayList(dl.Stop) = .empty;
            try two.appendSlice(scratch, &.{ .{ .offset = 0, .color = out.items[0].color }, .{ .offset = 0, .color = out.items[out.items.len - 1].color } });
            return .{ .from = first, .until = first + edge, .stops = two.items };
        }
        return .{ .from = first, .until = last, .stops = out.items };
    }
    // From 0 on, and of a turn up to 1.
    const end = if (may_begin == .turn) 1 else @max(last, 1e-6);
    if (last <= 0) return .{ .flat = listed(stops[stops.len - 1].color) };
    for (stops, 0..) |stop, i| {
        if (i != 0) for ([2]f64{ 0, end }) |edge| {
            if (stops[i - 1].at < edge and stop.at > edge) try out.append(scratch, .{ .offset = @floatCast(edge / end), .color = between(stops[i - 1], stop, edge) });
        };
        if (stop.at >= 0 and stop.at <= end) try out.append(scratch, .{ .offset = @floatCast(stop.at / end), .color = listed(stop.color) });
    }
    if (out.items.len == 0) return .{ .flat = listed(stops[0].color) };
    return .{ .from = 0, .until = end, .stops = out.items };
}

/// The colour at `at` between two stops, mixed as the list does it: in sRGB, multiplied with the alpha.
fn between(a: Stop, b: Stop, at: f64) dl.Color {
    const t: f32 = @floatCast((at - a.at) / (b.at - a.at));
    const x = listed(a.color);
    const y = listed(b.color);
    const alpha = x.alpha * (1 - t) + y.alpha * t;
    if (alpha <= 0) return .{ .alpha = 0 };
    var out: dl.Color = .{ .alpha = alpha };
    inline for (.{ "red", "green", "blue" }) |name| @field(out, name) = (@field(x, name) * x.alpha * (1 - t) + @field(y, name) * y.alpha * t) / alpha;
    return out;
}

/// 3.6: "the average color ... of the gradient": the stops' colours, each as long as it is wide in it; here all count as much, for they are at one place.
fn averageOf(stops: []const Stop) dl.Color {
    var sum: [4]f32 = @splat(0);
    for (stops) |stop| {
        const own = listed(stop.color);
        for (&sum, [4]f32{ own.red * own.alpha, own.green * own.alpha, own.blue * own.alpha, own.alpha }) |*all, part| all.* += part;
    }
    if (sum[3] <= 0) return .{ .alpha = 0 };
    return .{ .red = sum[0] / sum[3], .green = sum[1] / sum[3], .blue = sum[2] / sum[3], .alpha = sum[3] / @as(f32, @floatFromInt(stops.len)) };
}

fn listed(color: spaces.Components) dl.Color {
    const own = color.convert(.srgb);
    return .{ .red = @floatCast(own.channel(0)), .green = @floatCast(own.channel(1)), .blue = @floatCast(own.channel(2)), .alpha = @floatCast(std.math.clamp(own.channel(3), 0, 1)) };
}

fn componentsOf(asked: *const Asked, given: css.style_values.Color) Error!spaces.Components {
    const resolved = try given.resolveComputed(asked.scratch, .{ .scheme = asked.style.flags.used_color_scheme, .current = .{ .rgba = asked.style.usedColor(.color) } });
    defer resolved.release();
    if (resolved == .expression and resolved.expression.data == .resolved) return resolved.expression.data.resolved.value;
    const own = colors.of(resolved.absolute() orelse asked.style.usedColor(.color));
    return .{ .space = .srgb, .channels = .{ own.red, own.green, own.blue }, .alpha = own.alpha };
}

// The numbers of a gradient: a length or a percentage, or an angle.

fn lengthOf(asked: *const Asked, number: anytype, whole: f64) Error!f64 {
    return switch (number) {
        .value => |value| try lengths.of(asked.scratch, value, whole) orelse 0,
        .angle => 0,
    };
}

fn degreesOf(asked: *const Asked, number: anytype) Error!f64 {
    return switch (number) {
        .angle => |angle| finite(angle.degrees()),
        .value => |value| if (value == .calculation) degrees: {
            const computed = try value.calculation.compute(asked.scratch, .{});
            defer computed.unref();
            break :degrees if (computed.computedNumber()) |own| finite(own.value) else 0;
        } else 0,
    };
}

/// A place around a conic gradient, in turns.
fn turnOf(asked: *const Asked, number: anytype) Error!f64 {
    if (number == .value and number.value == .length) return number.value.length.value / 100;
    if (number == .value and number.value == .calculation) {
        const computed = try number.value.calculation.compute(asked.scratch, .{ .percentage_basis = 360, .percentage_unit = .deg });
        defer computed.unref();
        return if (computed.computedNumber()) |own| finite(own.value) / @as(f64, if (own.unit == .percent) 100 else 360) else 0;
    }
    return try degreesOf(asked, number) / 360;
}

fn finite(n: f64) f64 {
    return if (std.math.isNan(n)) 0 else std.math.clamp(n, -1e8, 1e8);
}

/// Where an angle of CSS's points: 0 is up, and it goes with the clock.
fn turned(degrees: f64) [2]f64 {
    const quarter_turns = degrees / 90;
    // (Exact where it goes along an axis, as most do.)
    if (quarter_turns == @floor(quarter_turns)) return switch (@as(u2, @intFromFloat(@mod(quarter_turns, 4)))) {
        0 => .{ 0, -1 },
        1 => .{ 1, 0 },
        2 => .{ 0, 1 },
        3 => .{ -1, 0 },
    };
    const angle = @mod(degrees, 360) * pi / 180;
    return .{ @sin(angle), -@cos(angle) };
}

fn unit(v: [2]f64) [2]f64 {
    const long = std.math.hypot(v[0], v[1]);
    return if (long == 0) .{ 0, 1 } else .{ v[0] / long, v[1] / long };
}

fn point(x: f64, y: f64) dl.Point {
    return .{ .x = @floatCast(x), .y = @floatCast(y) };
}
