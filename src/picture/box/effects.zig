//! What all of a stacking context is seen through: `opacity`, `filter`, `mix-blend-mode`, `isolation`, `backdrop-filter` (Color 4 3.2, Filter Effects 1, Compositing 1).

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const backgrounds = @import("backgrounds.zig");
const colors = @import("colors.zig");
const lengths = @import("lengths.zig");
const root = @import("root.zig");
const shapes = @import("shapes.zig");

const Asked = root.Asked;
const Error = root.Error;
const Keyword = css.style_values.Keyword;
const Value = css.style_values.Value;

/// What is in a group may be anywhere: who draws has a sheet as large as what is seen of it.
const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);

pub fn open(asked: *const Asked) Error!u32 {
    const style = asked.style;
    const given = style.get(.opacity);
    const opacity: f32 = @floatCast(std.math.clamp(try lengths.number(asked.scratch, given) orelse 1, 0, 1));
    const mode = modeOf(style.keyword(.mix_blend_mode));
    const filters = try filtersOf(asked, style.get(.filter));
    // (Behind the root there is nothing: "backdrop-filter has no effect on the root element".)
    const below = if (asked.is_root) dl.Range{} else try filtersOf(asked, style.get(.backdrop_filter));
    // (What a mask leaves is cut out of a sheet of its own.)
    const is_apart = opacity != 1 or mode != .normal or filters.len != 0 or below.len != 0 or isCut(asked);
    // (The canvas is the root element's own, and what is on it is on the canvas's sheet; it has a name in view transitions, by the browser's own sheet.)
    const root_: dl.Layer.BackdropRoot = if (is_apart) .is else if (!asked.is_root and isRoot(style)) .alone else .passes;
    if (root_ == .passes and style.keyword(.isolation) != .isolate) return 0;
    // "First any filter effect is applied, then any clipping, masking and opacity" (Filter Effects 1 5): the sheet of the filters lies on that of the others.
    const is_split = isSplit(asked);
    // (What is behind the box is seen through its border box with the corners that it has. The sheet knows round ones: where another shape stands alone, it is a sheet of its own before the box.)
    const edge: shapes.Edge = if (below.len != 0) (try shapes.Shapes.of(asked)).border else .{};
    const is_before = edge.contour != null and opacity == 1 and mode == .normal and filters.len == 0 and !isCut(asked);
    if (is_before) {
        try edge.clip(asked.to);
        try asked.to.add(.layer, .{ .bounds = everywhere, .backdrop_filters = below, .behind = .{ .rect = edge.rect }, .root = .passes });
        try asked.to.pop();
        try asked.to.pop();
    }
    if (is_split) try asked.to.add(.layer, .{ .bounds = everywhere, .opacity = opacity, .mode = mode, .root = .passes });
    try asked.to.add(.layer, .{
        .bounds = everywhere,
        .opacity = if (is_split) 1 else opacity,
        .mode = if (is_split) .normal else mode,
        .filters = filters,
        .backdrop_filters = if (is_before) .{} else below,
        .behind = if (below.len != 0 and !is_before) edge.round() else .{},
        .root = root_,
    });
    return if (is_split) 2 else 1;
}

/// Whether something is cut out of its sheet.
fn isCut(asked: *const Asked) bool {
    return asked.cut != null or backgrounds.hasMask(asked);
}

fn isSplit(asked: *const Asked) bool {
    return asked.style.get(.filter) == .filter and isCut(asked);
}

/// Whether a backdrop filter in it sees nothing beyond it by a property that needs no sheet itself (Filter Effects 2 2.1): `clip-path`, a name in view transitions (CSS View Transitions 1 3.1), and
/// `will-change` with a property that would make one.
fn isRoot(style: *const css.computed_style.ComputedStyle) bool {
    if (style.get(.clip_path) != .keyword or !style.get(.view_transition_name).isKeyword(.none)) return true;
    const will = style.get(.will_change);
    if (will != .text) return false;
    var names = std.mem.tokenizeAny(u8, will.text.bytes, ", ");
    while (names.next()) |name| for ([_][]const u8{ "opacity", "filter", "backdrop-filter", "mix-blend-mode", "clip-path", "mask", "mask-image", "mask-border", "view-transition-name" }) |one| {
        if (std.ascii.eqlIgnoreCase(name, one)) return true;
    };
    return false;
}

/// Before the group is closed: what its clip path and its mask leave of it. The answer is how many sheets are open, of a box whose pieces have a mask each.
pub fn close(asked: *const Asked, in_pieces: bool) Error!u32 {
    if (!isCut(asked)) return 0;
    // (What `open` opened is closed by who asked for it: something is to be there in the place of the filters' sheet.)
    if (isSplit(asked)) {
        try asked.to.pop();
        try asked.to.add(.transform, .identity);
    }
    const inside: dl.Layer = .{ .bounds = everywhere, .mode = .destination_in };
    if (asked.cut) |*cut| {
        try asked.to.add(.layer, inside);
        try cut.draw(cut.context, asked.to);
        try asked.to.pop();
    }
    if (!backgrounds.hasMask(asked)) return 0;
    try asked.to.add(.layer, inside);
    if (in_pieces) return 1;
    try backgrounds.mask(asked);
    try asked.to.pop();
    return 0;
}

pub fn modeOf(keyword: Keyword) dl.Mode {
    return switch (keyword) {
        .plus_lighter => .plus_lighter,
        inline .multiply, .screen, .overlay, .darken, .lighten, .color_dodge, .color_burn, .hard_light, .soft_light, .difference, .exclusion, .hue, .saturation, .color, .luminosity => |k| @field(dl.Mode, @tagName(k)),
        else => .normal,
    };
}

pub fn filtersOf(asked: *const Asked, value: Value) Error!dl.Range {
    if (value != .filter) return .{};
    var out: std.ArrayList(dl.Filter) = .empty;
    // Whether what comes out has the colour of the text (Filter Effects 1 15.1): a link's says whether somebody was there.
    var is_tainted = false;
    for (value.filter.items) |*item| {
        if (item.* == .reference) {
            // 5: "A url reference to a non-existent or non-filter element" and all that stands beside it do nothing.
            try out.append(asked.scratch, try asked.filters.find(asked.filters.context, &item.reference, is_tainted, asked.to) orelse return .{});
            continue;
        }
        const function = &item.function;
        switch (function.kind) {
            .blur => {
                const sigma: f32 = @floatCast(@max(0, if (function.argument == .scalar) try lengths.of(asked.scratch, function.argument.scalar, 0) orelse 0 else 0));
                if (sigma > 0) try out.append(asked.scratch, .{ .kind = .blur, .numbers = .{ sigma, sigma } ++ @as([18]f32, @splat(0)) });
            },
            .drop_shadow => {
                if (function.argument != .shadow) continue;
                const shadow = &function.argument.shadow;
                var numbers: [20]f32 = @splat(0);
                for (shadow.lengths[0..shadow.count], numbers[0..shadow.count]) |length, *to| to.* = @floatCast(try lengths.of(asked.scratch, length, 0) orelse 0);
                if (if (shadow.color) |own| own.containsCurrentColor() else true) is_tainted = true;
                const color = if (shadow.color) |own| try colors.within(asked.scratch, asked.style, own) else colors.used(asked.style, .color);
                numbers[4..8].* = .{ color.red, color.green, color.blue, color.alpha };
                try out.append(asked.scratch, .{ .kind = .drop_shadow, .numbers = numbers });
            },
            .hue_rotate => {
                const degrees: f64 = if (function.argument == .angle) switch (function.argument.angle) {
                    .literal => |angle| angle.degrees(),
                    .value => |own| if (own == .calculation) angle: {
                        const computed = try own.calculation.compute(asked.scratch, .{});
                        defer computed.unref();
                        break :angle if (computed.computedNumber()) |n| n.value else 0;
                    } else 0,
                } else 0;
                try out.append(asked.scratch, .{ .kind = .color_matrix, .numbers = turned(degrees) });
            },
            else => {
                const amount: f64 = if (function.argument == .scalar) try lengths.number(asked.scratch, function.argument.scalar) orelse 1 else 1;
                try out.append(asked.scratch, .{ .kind = .color_matrix, .numbers = matrixOf(function.kind, amount) orelse continue });
            },
        }
    }
    return asked.to.filtersOf(out.items);
}

/// Filter Effects 1 10: what each short one is as a matrix.
fn matrixOf(kind: css.filter_values.Kind, given: f64) ?[20]f32 {
    const amount: f32 = @floatCast(@max(0, given));
    const less = 1 - @min(1, amount);
    return switch (kind) {
        .brightness => same(amount, 0),
        .contrast => same(amount, 0.5 - 0.5 * amount),
        .invert => same(1 - 2 * @min(1, amount), @min(1, amount)),
        .opacity => .{ 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, @min(1, amount), 0 },
        .saturate => saturated(amount),
        .grayscale => .{
            0.2126 + 0.7874 * less, 0.7152 - 0.7152 * less, 0.0722 - 0.0722 * less, 0, 0,
            0.2126 - 0.2126 * less, 0.7152 + 0.2848 * less, 0.0722 - 0.0722 * less, 0, 0,
            0.2126 - 0.2126 * less, 0.7152 - 0.7152 * less, 0.0722 + 0.9278 * less, 0, 0,
            0,                      0,                      0,                      1, 0,
        },
        .sepia => .{
            0.393 + 0.607 * less, 0.769 - 0.769 * less, 0.189 - 0.189 * less, 0, 0,
            0.349 - 0.349 * less, 0.686 + 0.314 * less, 0.168 - 0.168 * less, 0, 0,
            0.272 - 0.272 * less, 0.534 - 0.534 * less, 0.131 + 0.869 * less, 0, 0,
            0,                    0,                    0,                    1, 0,
        },
        else => null,
    };
}

/// Each of the three colours by itself: so many times, and so much more.
fn same(times: f32, more: f32) [20]f32 {
    return .{ times, 0, 0, 0, more, 0, times, 0, 0, more, 0, 0, times, 0, more, 0, 0, 0, 1, 0 };
}

pub fn saturated(s: f32) [20]f32 {
    return .{
        0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0, 0,
        0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0, 0,
        0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0, 0,
        0,                 0,                 0,                 1, 0,
    };
}

pub fn turned(degrees: f64) [20]f32 {
    const angle = @mod(if (std.math.isFinite(degrees)) degrees else 0, 360) * std.math.pi / 180;
    const c: f32 = @floatCast(@cos(angle));
    const s: f32 = @floatCast(@sin(angle));
    return .{
        0.213 + c * 0.787 - s * 0.213, 0.715 - c * 0.715 - s * 0.715, 0.072 - c * 0.072 + s * 0.928, 0, 0,
        0.213 - c * 0.213 + s * 0.143, 0.715 + c * 0.285 + s * 0.140, 0.072 - c * 0.072 - s * 0.283, 0, 0,
        0.213 - c * 0.213 - s * 0.787, 0.715 - c * 0.715 + s * 0.715, 0.072 + c * 0.928 + s * 0.072, 0, 0,
        0,                             0,                             0,                             1, 0,
    };
}
