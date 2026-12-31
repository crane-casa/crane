//! How the controls of a form look that the page leaves to the browser (`appearance: auto`, CSS UI 4 6; HTML 15.5 has none of it: "expected to depict").
//!
//! Each browser has a look of its own, and on each system another. This is Crane's: flat, with one grey line around it, round at the corners by 3 px, and one blue for what is
//! chosen (`accent-color`). It is nearest to what Chrome 160 and Firefox 162 draw on Linux; Safari's is macOS's.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const colors = @import("colors.zig");
const root = @import("root.zig");
const shapes = @import("shapes.zig");
const borders = @import("borders.zig");

const Asked = root.Asked;
const Error = root.Error;

pub const State = struct {
    is_disabled: bool = false,
    is_checked: bool = false,
    /// Neither checked nor not (`indeterminate`).
    is_mixed: bool = false,
};

const Palette = struct {
    line: dl.Color,
    field: dl.Color,
    track: dl.Color,
    accent: dl.Color,
    /// On the accent.
    mark: dl.Color,

    fn of(asked: *const Asked, is_disabled: bool) Palette {
        const is_dark = asked.style.flags.used_color_scheme == .dark;
        const own = asked.style.get(.accent_color);
        var out: Palette = if (is_dark) .{
            .line = .hex(0x858585),
            .field = .hex(0x3B3B3B),
            .track = .hex(0x3B3B3B),
            .accent = .hex(0x99C8FF),
            .mark = .hex(0x3B3B3B),
        } else .{
            .line = .hex(0x767676),
            .field = .white,
            .track = .hex(0xEFEFEF),
            .accent = .hex(0x0075FF),
            .mark = .white,
        };
        if (own == .color) {
            out.accent = colors.over(colors.used(asked.style, .accent_color), if (is_dark) .hex(0x121212) else .white);
            // What is on it is seen on any colour.
            const light = 0.2126 * out.accent.red + 0.7152 * out.accent.green + 0.0722 * out.accent.blue;
            out.mark = if (light > 0.6) .black else .white;
        }
        if (is_disabled) {
            out.accent = .hex(if (is_dark) 0x6B6B6B else 0xBBBBBB);
            out.line = out.accent;
        }
        return out;
    }
};

const radius = 3;

/// Whether the box has the frame that the browser's own sheet gives a control, and no other: that one is drawn as a thin line then.
pub fn hasOwnFrame(asked: *const Asked) bool {
    const style = asked.style;
    const first = style.keyword(.border_top_style);
    if (first != .inset and first != .outset and first != .solid) return false;
    const width = asked.box.borders[0];
    if (width != (if (first == .solid) @as(f64, 1) else 2)) return false;
    const color = style.usedColor(.border_top_color);
    if (color.r != color.g or color.g != color.b or color.a != 1 or !(color.r == 118 or color.r == 133 or first == .outset)) return false;
    for (asked.box.borders) |own| if (own != width) return false;
    inline for (.{ .border_right_style, .border_bottom_style, .border_left_style }) |longhand| if (style.keyword(longhand) != first) return false;
    inline for (.{ .border_right_color, .border_bottom_color, .border_left_color }) |longhand| if (!std.meta.eql(style.usedColor(longhand), color)) return false;
    inline for (.{ .border_top_left_radius, .border_top_right_radius, .border_bottom_right_radius, .border_bottom_left_radius }) |longhand| {
        const value = style.get(longhand);
        if (value == .corner_radius and value.corner_radius != .zero) return false;
    }
    return style.get(.border_image_source) == .keyword;
}

/// The background and the frame of such a one.
pub fn frame(asked: *const Asked, is_disabled: bool) Error!void {
    const own: shapes.Edge = .{ .rect = asked.box.whole, .radii = @splat(.{ .x = radius, .y = radius }) };
    const background = colors.used(asked.style, .background_color);
    const palette: Palette = .of(asked, is_disabled);
    if (background.alpha > 0) try shapes.fill(asked.to, own, .of(background));
    try ring(asked, own, 1, palette.line);
}

fn ring(asked: *const Asked, shape: shapes.Edge, width: f64, color: dl.Color) Error!void {
    const fitted = shapes.fitted(shape);
    return shapes.ring(asked.to, &fitted, &shapes.within(fitted, @splat(width)), .of(color));
}

/// The largest square in the middle of the content box.
fn square(asked: *const Asked) Error!?dl.Rect {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    const side = @min(area.width, area.height);
    if (side <= 0) return null;
    return .of(area.x + (area.width - side) / 2, area.y + (area.height - side) / 2, side, side);
}

/// A box to tick.
pub fn checkbox(asked: *const Asked, state: State) Error!void {
    const box = try square(asked) orelse return;
    const palette: Palette = .of(asked, state.is_disabled);
    const side = box.width;
    const round = side * 0.18;
    const shape: shapes.Edge = .{ .rect = box, .radii = @splat(.{ .x = round, .y = round }) };
    if (!state.is_checked and !state.is_mixed) {
        try shapes.fill(asked.to, shape, .of(palette.field));
        return ring(asked, shape, @max(1, @round(side / 13)), palette.line);
    }
    try shapes.fill(asked.to, shape, .of(palette.accent));
    if (state.is_mixed) return asked.to.add(.fill_rect, .{ .rect = .of(box.x + side * 0.25, box.y + side * 0.42, side * 0.5, side * 0.16), .paint = .of(palette.mark) });
    const to = asked.to;
    try to.beginPath();
    try to.moveTo(box.x + side * 0.21, box.y + side * 0.53);
    try to.lineTo(box.x + side * 0.41, box.y + side * 0.73);
    try to.lineTo(box.x + side * 0.79, box.y + side * 0.28);
    try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(palette.mark), .width = side * 0.15 });
}

pub fn radio(asked: *const Asked, state: State) Error!void {
    const box = try square(asked) orelse return;
    const palette: Palette = .of(asked, state.is_disabled);
    const side = box.width;
    const line = @max(1, @round(side / 13));
    const shape: shapes.Edge = .{ .rect = box, .radii = @splat(.{ .x = side / 2, .y = side / 2 }) };
    try shapes.fill(asked.to, shape, .of(palette.field));
    try ring(asked, shape, line, if (state.is_checked) palette.accent else palette.line);
    if (!state.is_checked) return;
    const by = side * 0.25;
    try shapes.fill(asked.to, .{ .rect = .of(box.x + by, box.y + by, side - 2 * by, side - 2 * by), .radii = @splat(.{ .x = side / 2 - by, .y = side / 2 - by }) }, .of(palette.accent));
}

/// Which way something grows in a control: along the lines that the control's box has, from where these begin (CSS Writing Modes 4 6.4, HTML 15.5.14: "Its lowest value is on the right if the
/// direction property on this element has a computed value of 'rtl', and on the left otherwise", and at the top or the bottom where the lines go down).
const Way = struct {
    /// It goes down the page, or up it.
    is_high: bool,
    /// From the right, or from below.
    from_end: bool,

    fn of(asked: *const Asked) Way {
        const is_rtl = asked.style.keyword(.direction) == .rtl;
        return switch (asked.style.keyword(.writing_mode)) {
            .horizontal_tb => .{ .is_high = false, .from_end = is_rtl },
            .sideways_lr => .{ .is_high = true, .from_end = !is_rtl },
            else => .{ .is_high = true, .from_end = is_rtl },
        };
    }

    /// Of `area` what is from `from` on along it, `long`, and `off` from its near side across, `wide`.
    fn part(self: Way, area: dl.Rect, from: f32, off: f32, long: f32, wide: f32) dl.Rect {
        const all = if (self.is_high) area.height else area.width;
        const at = if (self.from_end) all - from - long else from;
        return if (self.is_high) .of(area.x + off, area.y + at, wide, long) else .of(area.x + at, area.y + off, long, wide);
    }

    fn longOf(self: Way, area: dl.Rect) f32 {
        return if (self.is_high) area.height else area.width;
    }

    fn wideOf(self: Way, area: dl.Rect) f32 {
        return if (self.is_high) area.width else area.height;
    }
};

/// A slider that is so far along, 0 to 1, with a mark below its bar for each of `ticks`. Of one whose look the page has taken over the thumb alone is there, which has one of its own (Chrome, Safari; Firefox draws a bar too).
pub fn slider(asked: *const Asked, given: f64, ticks: []const f64, state: State) Error!void {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    if (area.width <= 0 or area.height <= 0) return;
    const palette: Palette = .of(asked, state.is_disabled);
    const way: Way = .of(asked);
    const long = way.longOf(area);
    const wide = way.wideOf(area);
    const thumb = @min(16, wide);
    const along: f32 = @floatCast(std.math.clamp(given, 0, 1) * (long - thumb));
    const track = @min(6, wide);
    const across = (wide - track) / 2;
    const half = track / 2;
    if (asked.is_native) {
        const all: shapes.Edge = .{ .rect = way.part(area, 0, across, long, track), .radii = @splat(.{ .x = half, .y = half }) };
        try shapes.fill(asked.to, all, .of(palette.track));
        try ring(asked, all, 1, palette.line.withAlpha(0.6));
        try shapes.fill(asked.to, .{ .rect = way.part(area, 0, across, along + thumb / 2, track), .radii = @splat(.{ .x = half, .y = half }) }, .of(palette.accent));
        for (ticks) |tick| try asked.to.add(.fill_rect, .{ .rect = way.part(area, @round(@as(f32, @floatCast(tick * (long - thumb))) + thumb / 2 - 0.5), across + track + 1, 1, 4), .paint = .of(palette.line) });
    }
    try shapes.fill(asked.to, .{ .rect = way.part(area, along, (wide - thumb) / 2, thumb, thumb), .radii = @splat(.{ .x = thumb / 2, .y = thumb / 2 }) }, .of(palette.accent));
}

/// What a recording is started with: a bar with a sign and a line for how far it is, or over a video the sign alone, in its middle. (Each browser has its own; the bar is about Chrome's, the sign in the
/// middle Firefox's and Safari's.)
pub fn player(asked: *const Asked, is_video: bool) Error!void {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    const small = @min(area.width, area.height);
    if (small < 12) return;
    const to = asked.to;
    const is_dark = asked.style.flags.used_color_scheme == .dark;
    var middle: dl.Point = .{ .x = area.x + area.width / 2, .y = area.y + area.height / 2 };
    const half = if (is_video) @min(30, small / 3) else small / 2;
    const sign: dl.Color = if (is_video or is_dark) .white else .hex(0x5F6368);
    if (is_video) {
        try shapes.fill(to, .{ .rect = .of(middle.x - half, middle.y - half, 2 * half, 2 * half), .radii = @splat(.{ .x = half, .y = half }) }, .of(dl.Color.black.withAlpha(0.55)));
    } else {
        try shapes.fill(to, .{ .rect = area, .radii = @splat(.{ .x = half, .y = half }) }, .of(.hex(if (is_dark) 0x3C4043 else 0xF1F3F4)));
        const line = @max(2, @round(small / 14));
        const from = area.x + 2 * half;
        const long = area.width - 3 * half;
        if (long > 0) try shapes.fill(to, .{ .rect = .of(from, middle.y - line / 2, long, line), .radii = @splat(.{ .x = line / 2, .y = line / 2 }) }, .of(.hex(if (is_dark) 0x8A8D91 else 0xBDC1C6)));
        middle.x = area.x + half;
    }
    const s = half * 0.42;
    try to.beginPath();
    try to.moveTo(middle.x - 0.7 * s, middle.y - s);
    try to.lineTo(middle.x + s, middle.y);
    try to.lineTo(middle.x - 0.7 * s, middle.y + s);
    try to.close();
    try to.add(.fill_path, .{ .path = try to.endPath(), .paint = .of(sign) });
}

/// How far something has come: 0 to 1, or null where nobody knows.
pub fn progress(asked: *const Asked, given: ?f64) Error!void {
    if (!asked.is_native) return plainBar(asked, given, 1, .hex(0x808080), .hex(0x008000));
    return bar(asked, given, Palette.of(asked, false).accent);
}

/// How much there is of something, and whether that is good.
pub fn meter(asked: *const Asked, given: f64, how: enum { good, so_so, bad }) Error!void {
    if (!asked.is_native) return plainBar(asked, given, 0.5, .hex(0xCCCCCC), .hex(switch (how) {
        .good => 0x77AA33,
        .so_so => 0xDDBB33,
        .bad => 0xDD4444,
    }));
    return bar(asked, given, .hex(switch (how) {
        .good => 0x107C10,
        .so_so => 0xFFB900,
        .bad => 0xD83B01,
    }));
}

/// One whose look the page has taken over: a bar without a frame, whose colours are about those that Chrome and Safari have there.
fn plainBar(asked: *const Asked, given: ?f64, share: f32, under: dl.Color, color: dl.Color) Error!void {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    if (area.width <= 0 or area.height <= 0) return;
    const way: Way = .of(asked);
    const wide = way.wideOf(area);
    const long = way.longOf(area);
    try asked.to.add(.fill_rect, .{ .rect = way.part(area, 0, wide * (1 - share) / 2, long, wide * share), .paint = .of(under) });
    const done = given orelse return;
    try asked.to.add(.fill_rect, .{ .rect = way.part(area, 0, wide * (1 - share) / 2, long * @as(f32, @floatCast(std.math.clamp(done, 0, 1))), wide * share), .paint = .of(color) });
}

fn bar(asked: *const Asked, given: ?f64, color: dl.Color) Error!void {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    if (area.width <= 0 or area.height <= 0) return;
    const palette: Palette = .of(asked, false);
    const way: Way = .of(asked);
    const wide = way.wideOf(area);
    const long = way.longOf(area);
    const high = @min(wide, @max(4, @round(wide / 2)));
    const all: shapes.Edge = .{ .rect = way.part(area, 0, (wide - high) / 2, long, high), .radii = @splat(.{ .x = high / 2, .y = high / 2 }) };
    try shapes.fill(asked.to, all, .of(palette.track));
    try all.clip(asked.to);
    // (One that says nothing has a piece in the middle, which stands still in a picture.)
    const from, const length = if (given) |share| .{ 0, long * @as(f32, @floatCast(std.math.clamp(share, 0, 1))) } else .{ long / 3, long / 3 };
    try asked.to.add(.fill_rect, .{ .rect = way.part(area, from, (wide - high) / 2, length, high), .paint = .of(color) });
    try asked.to.pop();
    try ring(asked, all, 1, palette.line.withAlpha(0.6));
}

/// The arrow of a drop-down box, at its end.
pub fn arrow(asked: *const Asked, is_rtl: bool, is_disabled: bool) Error!void {
    const area = (try shapes.Shapes.of(asked)).padding.rect;
    if (area.width < 16) return;
    var color = colors.used(asked.style, .color);
    if (is_disabled) color.alpha *= 0.6;
    const x = if (is_rtl) area.x + 4 else area.x + area.width - 13;
    const y = @round(area.y + area.height / 2) - 2;
    const to = asked.to;
    try to.beginPath();
    try to.moveTo(x, y);
    try to.lineTo(x + 4.5, y + 4.5);
    try to.lineTo(x + 9, y);
    try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(color), .width = 1.8 });
}

/// The two lines in the corner of a box that a page's reader may make larger (`resize`).
pub fn grip(asked: *const Asked) Error!void {
    const area = shapes.onPixels((try shapes.Shapes.of(asked)).padding.rect, asked.zoom);
    if (area.width < 16 or area.height < 16) return;
    const x = area.x + area.width - 2;
    const y = area.y + area.height - 2;
    const to = asked.to;
    try to.beginPath();
    for ([2]f32{ 8, 4 }) |far| {
        try to.moveTo(x - far, y);
        try to.lineTo(x, y - far);
    }
    try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(.hex(0x909090)), .width = 1 });
}

/// The colour that a field for one shows.
pub fn swatch(asked: *const Asked, color: dl.Color) Error!void {
    const area = (try shapes.Shapes.of(asked)).content.rect;
    const by = @min(4, area.height / 4);
    const own: dl.Rect = .of(area.x + by, area.y + by, @max(0, area.width - 2 * by), @max(0, area.height - 2 * by));
    if (own.width <= 0 or own.height <= 0) return;
    try asked.to.add(.fill_rect, .{ .rect = own, .paint = .of(color) });
    try ring(asked, .{ .rect = own }, 1, .hex(0x767676));
}

/// What stands before a list item, or a summary: `box` is as high as the letters are and begins where the item does; `inside`, it is the marker's own and the symbol begins there.
///
/// No specification says how large they are. Blink's are taken (`RelativeSymbolMarkerRect` and `InlineMarginsForOutside` of core/layout/list/list_marker.cc, BSD-3-Clause, at Chromium 737cb2dcd43e;
/// THIRD_PARTY_NOTICES.md), which the layout's room for one inside goes by
/// (dom.layout_source `markerRoom`): half of two thirds of the letters' height above the baseline, and three quarters of the last third below their top. It ends 7px before the item, however far that is
/// zoomed.
pub fn bullet(asked: *const Asked, which: enum { disc, circle, square, open, closed }, inside: bool, is_rtl: bool) Error!void {
    const box = asked.box.border;
    const size = try @import("lengths.zig").of(asked.scratch, asked.style.get(.font_size), 0) orelse 16;
    // (It stands for a letter: Chrome 160, Firefox 162 and Safari 27.3.)
    const color = colors.used(asked.style, ._webkit_text_fill_color);
    if (color.alpha == 0) return;
    // (In px of the page, which are whole ones there.)
    const zoom = asked.zoom;
    const ascent = @round(size * zoom * 0.9);
    const two_thirds = @floor(ascent * 2 / 3);
    const to = asked.to;
    const paint: dl.Paint = .of(color);
    if (which == .open or which == .closed) {
        const wide = size * 0.66;
        const x: f32 = @floatCast(if (inside) box.x else if (is_rtl) box.x + size * 0.4 else box.x - size * 0.4 - wide);
        const middle: f32 = @floatCast(box.y + ascent / zoom - size * 0.35);
        const s: f32 = @floatCast(size * 0.3);
        const left = x + s * 0.3;
        try to.beginPath();
        if (which == .open) {
            try to.moveTo(left, middle - s * 0.5);
            try to.lineTo(left + 2 * s, middle - s * 0.5);
            try to.lineTo(left + s, middle + s * 0.9);
        } else {
            try to.moveTo(left, middle - s);
            try to.lineTo(left + s * 1.4, middle);
            try to.lineTo(left, middle + s);
        }
        try to.close();
        return to.add(.fill_path, .{ .path = try to.endPath(), .paint = paint });
    }
    const side: f32 = @floatCast(@floor((two_thirds + 1) / 2));
    if (side <= 0) return;
    const y: f32 = @floatCast(box.y * zoom + @floor(3 * (ascent - two_thirds) / 2));
    const start = box.x * zoom;
    const x: f32 = @floatCast(if (inside) (if (is_rtl) start + box.width * zoom - 1 - side else start + 1) else if (is_rtl) start + two_thirds + 7 - side else start - two_thirds - 7);
    const rect: dl.Rect = .of(@round(x) / zoom, @round(y) / zoom, side / zoom, side / zoom);
    const shape: shapes.Edge = .{ .rect = rect, .radii = @splat(.{ .x = rect.width / 2, .y = rect.width / 2 }) };
    return switch (which) {
        .square => to.add(.fill_rect, .{ .rect = rect, .paint = paint }),
        .circle => ring(asked, shape, @max(1, side / 8) / zoom, color),
        else => shapes.fill(to, shape, paint),
    };
}
