//! What the iterations of an accumulating effect come to (Web Animations 2 3.2.1 step 12.2, GitHub #2324) is what the text has, which adds the last keyframe's value once for each of
//! them: for each kind of value here, and for two keyframes that do not go together, as two lists of other functions do not and two rotations about other axes.
const std = @import("std");

const dom = @import("dom");
const css = dom.style.css;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const interpolation = css.interpolation;
const Block = css.declarations.DeclarationBlock;
const Longhand = css.properties.Longhand;
const Style = css.computed_style.ComputedStyle;
const Value = css.style_values.Value;
const ev = dom.animations.effect_values;

const Ops = struct {
    allocator: Allocator,
    longhand: Longhand,

    pub fn interpolate(self: Ops, a: Value, b: Value, p: f64) Allocator.Error!Value {
        return interpolation.interpolate(self.allocator, self.longhand, a, b, p);
    }
    pub fn add(self: Ops, a: Value, b: Value) Allocator.Error!Value {
        return interpolation.add(self.allocator, self.longhand, a, b);
    }
    pub fn accumulate(self: Ops, a: Value, b: Value) Allocator.Error!Value {
        return interpolation.accumulate(self.allocator, self.longhand, a, b);
    }
    pub fn isMatrix(_: Ops, v: Value) bool {
        return interpolation.isMatrix(v);
    }
    pub fn retain(_: Ops, v: Value) Value {
        v.retain();
        return v;
    }
    pub fn release(_: Ops, v: Value) void {
        v.release();
    }
};

const Kind = struct { []const u8, []const []const u8 };

/// The values of a property, each of which is a keyframe before each other one.
const kinds = [_]Kind{
    .{ "transform", &.{
        "none",                        "translateX(10px)",         "translate(3px, 4px) scale(2)", "scale(3) translateX(10px)", "rotate(30deg)",                 "rotate(20deg) translateY(5px)",
        "skewX(10deg)",                "matrix(2, 0, 0, 2, 1, 1)", "rotateX(20deg)",               "translateZ(4px) scale(2)",  "perspective(100px) scale(1.5)", "rotate3d(1, 1, 0, 15deg)",
        "scale(2) scale(.5) scale(2)", "translateX(10%) scale(2)",
    } },
    .{ "rotate", &.{ "none", "20deg", "x 30deg", "0 1 1 40deg", "1 0 0 10deg" } },
    .{ "scale", &.{ "none", "2", "3 1", "1 2 3" } },
    .{ "translate", &.{ "none", "10px", "3px 4px", "1px 2px 3px" } },
    .{ "filter", &.{ "none", "blur(2px)", "blur(1px) opacity(.5)", "opacity(.5) blur(1px)", "brightness(2)", "drop-shadow(1px 2px 3px red)" } },
    .{ "color", &.{ "rgb(10 2 3)", "rgb(1 20 3 / .5)", "color(display-p3 .1 .2 .3)", "oklab(.1 .02 .01)", "lch(5 3 20)", "hsl(20 50% 5%)" } },
    .{ "box-shadow", &.{ "none", "1px 2px 3px red", "1px 2px 3px 4px rgb(1 2 3)", "inset 1px 2px red", "1px 1px rgb(1 2 3), 2px 2px rgb(4 5 6)" } },
    .{ "text-shadow", &.{ "none", "1px 2px 3px rgb(1 2 3)", "1px 1px rgb(1 2 3), 2px 2px rgb(4 5 6)" } },
    .{ "clip-path", &.{ "none", "circle(5px at 1px 2px)", "inset(1px 2px)", "polygon(1px 2px, 3px 4px, 5px 6px)", "polygon(1px 2px, 3px 4px)" } },
    .{ "border-top-left-radius", &.{ "1px", "2px 3px" } },
    .{ "background-position-x", &.{ "1px", "2px, 3px" } },
    .{ "opacity", &.{ ".01", ".002" } },
    .{ "line-height", &.{ "2", "3px", "normal" } },
    .{ "font-weight", &.{ "100", "3" } },
    .{ "grid-template-columns", &.{ "1px 2px", "3px 4px", "3px" } },
    .{ "visibility", &.{ "visible", "hidden" } },
    .{ "aspect-ratio", &.{ "2", "3 / 2", "auto" } },
};

fn computed(allocator: Allocator, name: []const u8, text: []const u8) !*Style {
    var block = Block.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, name, text, "")) return error.Rejected;
    return css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
}

/// `value`, as a page reads it. Consumes it.
fn textOf(allocator: Allocator, l: Longhand, value: Value) ![]u8 {
    const result = try interpolation.clampFinal(allocator, l, value);
    var block = Block.init(allocator);
    defer block.deinit();
    block.entries.append(allocator, .{ .typed = .{ .longhand = l, .value = .{ .value = result }, .important = false } }) catch |err| {
        result.release();
        return err;
    };
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try style.serializeResolved(l, &out, allocator);
    return out.toOwnedSlice(allocator);
}

/// Whether two texts are the same but for the last places of their numbers.
fn isSame(a: []const u8, b: []const u8) bool {
    var x: usize = 0;
    var y: usize = 0;
    while (x < a.len and y < b.len) {
        const one = numberAt(a[x..]);
        const other = numberAt(b[y..]);
        if (one > 0 and other > 0) {
            const p = std.fmt.parseFloat(f64, a[x..][0..one]) catch return false;
            const q = std.fmt.parseFloat(f64, b[y..][0..other]) catch return false;
            if (@abs(p - q) > 1e-4 * @max(1, @abs(p), @abs(q))) return false;
            x += one;
            y += other;
        } else {
            if (a[x] != b[y]) return false;
            x += 1;
            y += 1;
        }
    }
    return x == a.len and y == b.len;
}

fn numberAt(text: []const u8) usize {
    var end: usize = 0;
    var digits: usize = 0;
    while (end < text.len) : (end += 1) switch (text[end]) {
        '0'...'9' => digits += 1,
        '.' => {},
        '-', '+' => if (end != 0 and text[end - 1] != 'e') break,
        'e' => if (digits == 0 or end + 1 == text.len or std.mem.indexOfScalar(u8, "+-0123456789", text[end + 1]) == null) break,
        else => break,
    };
    return if (digits == 0) 0 else end;
}

test "each kind of value is after any iteration what adding the last one so many times makes it" {
    const allocator = testing.allocator;
    var wrong: std.ArrayList(u8) = .empty;
    defer wrong.deinit(allocator);
    for (kinds) |kind| {
        const l = (css.properties.lookup(kind[0]) orelse return error.Unknown).longhand;
        const ops: Ops = .{ .allocator = allocator, .longhand = l };
        for (kind[1]) |from| for (kind[1]) |to| {
            const a = try computed(allocator, kind[0], from);
            defer a.destroy();
            const b = try computed(allocator, kind[0], to);
            defer b.destroy();
            const frames = [_]ev.PropertyKeyframe(Value){ .{ .offset = 0, .value = a.get(l) }, .{ .offset = 1, .value = b.get(l) } };
            for ([_]f64{ 1, 2, 3, 12 }) |iteration| for ([_]f64{ 0, 0.5 }) |progress| {
                var ends = [_]Value{ ops.retain(a.get(l)), ops.retain(b.get(l)) };
                defer for (ends) |end| end.release();
                for (&ends) |*end| for (0..@trunc(iteration)) |_| {
                    const next = try ops.accumulate(b.get(l), end.*);
                    end.release();
                    end.* = next;
                };
                const by_text = try textOf(allocator, l, try ops.interpolate(ends[0], ends[1], progress));
                defer allocator.free(by_text);
                const value = (try ev.effectValue(Value, ops, &frames, .{ .progress = progress, .current_iteration = iteration }, .{ .iteration_accumulate = true }, a.get(l))) orelse return error.NoValue;
                const is = try textOf(allocator, l, value);
                defer allocator.free(is);
                if (!isSame(by_text, is)) try wrong.print(allocator, "{s} from {s} to {s}, iteration {d} at {d}: {s}, not {s}\n", .{ kind[0], from, to, iteration, progress, is, by_text });
            };
        };
    }
    try testing.expectEqualStrings("", wrong.items);
}
