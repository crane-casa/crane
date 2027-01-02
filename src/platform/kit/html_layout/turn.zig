//! Lines that cross those of what a box is in (CSS Writing Modes 4 6 and 7), or that run from another side.
//!
//! The layout knows lines from left to right, one below the other, and nothing else. What an element with other lines
//! holds is in one box of nobody in the element's own, the turned box, and is laid out there as if its lines were such;
//! the element's box itself is laid out where it is, by the lines around it. Each of the two is in a space: a box's style
//! is turned into the space that the box is in when the tree takes it (`turnStyle`), its position is kept in it, and who
//! reads where on the page a box is has that turned back in one place (box_tree.Origin). So no other part of the layout
//! asks how lines run, and a page without such an element pays for two compared bytes for each box that is made.
//!
//! Chrome does the layout in logical sizes and turns each child's offset into a physical one when its parent's fragment is made
//! (third_party/blink/renderer/core/layout/geometry/writing_mode_converter.h, BSD-3-Clause, read on December 27, 2026). Nothing here follows it.

const std = @import("std");
const hot = @import("invariant").hot;
const platform = @import("platform");
const style_mod = @import("style.zig");
const box_tree = @import("box_tree.zig");

const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;
const Rect = platform.Rect;
const Point = platform.Point;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// How a space lies in the one around it, which has two sides across and two down: what goes across in it may go down there, and either may begin at
/// the other end. (The eight ways to lay a square on a square.)
pub const Turn = packed struct(u8) {
    /// Across in it is down around it.
    crosses: bool = false,
    /// It begins at the right of what is around it, and not at the left; and at the bottom, not at the top.
    from_right: bool = false,
    from_below: bool = false,
    /// Of `sideways-rl`, whose lines lie as those of `vertical-rl`, and which is another mode all the same.
    sideways: bool = false,
    rest: u4 = 0,

    pub fn isNone(self: Turn) callconv(hot) bool {
        return @as(u8, @bitCast(self)) == 0;
    }

    /// Whether what is over a line lies behind it, where the next line is: so it is in `vertical-lr` alone, whose letters stand as in `vertical-rl`, with
    /// their tops to the right (CSS Writing Modes 4 6.3), while its lines come from the left.
    pub fn overIsLast(self: Turn) callconv(hot) bool {
        return self.crosses and !self.from_right and !self.from_below;
    }

    /// How lines of `mode` lie in horizontal ones.
    pub fn of(lines: LayoutStyle.WritingMode) Turn {
        return switch (lines) {
            .horizontal_tb => .{},
            .vertical_rl => .{ .crosses = true, .from_right = true },
            .sideways_rl => .{ .crosses = true, .from_right = true, .sideways = true },
            .vertical_lr => .{ .crosses = true },
            .sideways_lr => .{ .crosses = true, .from_below = true },
            .horizontal_bt => .{ .from_below = true },
            .mirrored_tb => .{ .from_right = true },
            .mirrored_bt => .{ .from_right = true, .from_below = true },
            .mirrored_vertical_rl => .{ .crosses = true, .from_right = true, .from_below = true },
            .other_tb => .{ .sideways = true },
        };
    }

    /// The mode whose lines lie so.
    pub fn mode(self: Turn) LayoutStyle.WritingMode {
        if (self.crosses) return if (self.from_right) (if (self.from_below) .mirrored_vertical_rl else .vertical_rl) else if (self.from_below) .sideways_lr else .vertical_lr;
        return if (self.from_right) (if (self.from_below) .mirrored_bt else .mirrored_tb) else if (self.from_below) .horizontal_bt else if (self.sideways) .other_tb else .horizontal_tb;
    }

    /// A space that lies so in one that lies `around` in a third: how it lies there.
    pub fn within(self: Turn, around: Turn) Turn {
        const from_right, const from_below = if (around.crosses) .{ self.from_below, self.from_right } else .{ self.from_right, self.from_below };
        var out: Turn = .{ .crosses = self.crosses != around.crosses, .from_right = from_right != around.from_right, .from_below = from_below != around.from_below };
        // (Only where that is all that differs.)
        out.sideways = out.isNone() and self.sideways != around.sideways;
        return out;
    }

    /// How the space around lies in this one.
    pub fn back(self: Turn) Turn {
        return if (self.crosses) .{ .crosses = true, .from_right = self.from_below, .from_below = self.from_right, .sideways = self.sideways } else self;
    }

    /// `own`, a rectangle here, in the space around, where the corner that both count from is the same point.
    pub fn rect(self: Turn, own: Rect) Rect {
        var out: Rect = if (self.crosses) .{ .x = own.y, .y = own.x, .width = own.height, .height = own.width } else own;
        if (self.from_right) out.x = -out.x - out.width;
        if (self.from_below) out.y = -out.y - out.height;
        return out;
    }

    pub fn point(self: Turn, own: Point) Point {
        const out = self.rect(.{ .x = own.x, .y = own.y });
        return .{ .x = out.x, .y = out.y };
    }

    /// Where the corner that this space counts from is in the space around, from the corner of a box there as large as `outside`.
    pub fn corner(self: Turn, around: platform.Size) Point {
        return .{ .x = if (self.from_right) around.width else 0, .y = if (self.from_below) around.height else 0 };
    }

    pub fn size(self: Turn, own: platform.Size) platform.Size {
        return if (self.crosses) .{ .width = own.height, .height = own.width } else own;
    }

    /// `own`, a rectangle here in a box that is `outer` large here, from the corner of that box as it is there.
    pub fn rectIn(self: Turn, own: Rect, outer: platform.Size) Rect {
        if (self.isNone()) return own;
        const out = self.rect(own);
        const from = self.corner(self.size(outer));
        return .{ .x = out.x + from.x, .y = out.y + from.y, .width = out.width, .height = out.height };
    }

    /// Which side around it `side` of this space is.
    pub fn side(self: Turn, own: usize) usize {
        const straight: usize = if (self.crosses) (switch (own) {
            top => left,
            right => bottom,
            bottom => right,
            else => top,
        }) else own;
        return switch (straight) {
            left, right => if (self.from_right) straight ^ 2 else straight,
            else => if (self.from_below) straight ^ 2 else straight,
        };
    }

    /// The sides here of what has `around` there.
    pub fn sidesIn(self: Turn, comptime T: type, around: [4]T) [4]T {
        var out: [4]T = undefined;
        for (&out, 0..) |*one, i| one.* = around[self.side(i)];
        return out;
    }

    /// The sides there of what has `own` here.
    pub fn sidesOut(self: Turn, comptime T: type, own: [4]T) [4]T {
        var out: [4]T = undefined;
        for (own, 0..) |one, i| out[self.side(i)] = one;
        return out;
    }
};

/// Whether the lines of a box of `style` lie as those around it.
pub fn liesAlike(style: *const LayoutStyle) callconv(hot) bool {
    return style.writing_mode == .horizontal_tb or style.writing_mode == .other_tb;
}

/// The style of a box, which its element says by the page's sides, as the space sees it that the box is in and that lies `space` on the page: sizes and
/// sides are those that are there, and its own lines run as they do from there.
pub fn turnStyle(style: *LayoutStyle, space: Turn) void {
    style.writing_mode = Turn.of(style.writing_mode).within(space.back()).mode();
    style.space = @bitCast(space);
    style.margin = space.sidesIn(LayoutLength, style.margin);
    style.padding = space.sidesIn(LayoutLength, style.padding);
    style.inset = space.sidesIn(LayoutLength, style.inset);
    style.border = space.sidesIn(f64, style.border);
    var hidden: u8 = 0;
    for (0..4) |side| if (style.border_hidden & @as(u8, 1) << @intCast(space.side(side)) != 0) {
        hidden |= @as(u8, 1) << @intCast(side);
    };
    style.border_hidden = hidden;
    if (!space.crosses) return;
    std.mem.swap(LayoutLength, &style.width, &style.height);
    std.mem.swap(LayoutLength, &style.min_width, &style.min_height);
    std.mem.swap(LayoutLength, &style.max_width, &style.max_height);
    std.mem.swap(LayoutStyle.Overflow, &style.overflow_x, &style.overflow_y);
    std.mem.swap(f64, &style.contain_intrinsic_width, &style.contain_intrinsic_height);
    if (style.aspect_ratio > 0) style.aspect_ratio = 1 / style.aspect_ratio;
}

/// Whether the turned box in an element of `role` and `style` has the border and the paddings of that, `display` being what it says of its contents: the
/// captions of a table stand outside of its border, and the legend of a fieldset on it, at the sides that the lines in there say. (A fieldset that scrolls has
/// its own: they are not scrolled. Its legend is a block among the others then.)
pub fn framesInside(role: box_tree.HtmlRole, display: platform.LayoutDisplay.Inner, style: *const LayoutStyle) bool {
    return display == .table or (role == .fieldset and style.overflow_x == .visible and style.overflow_y == .visible);
}

/// `style`, of an element's box as the space sees it that it is in, says nothing of what is in the box any more, but how that lies (`writing_mode`): it is
/// a block, or stands on a line, where the box of nobody in it is a flex container or a table.
pub fn outside(style: *LayoutStyle, role: box_tree.HtmlRole) void {
    const initial: LayoutStyle = .{};
    if (style.display.box == .normal and framesInside(role, style.display.inner, style)) {
        // (What it says of its size is of all of the turned box. APPROXIMATION: a border that is one with those of the cells is taken for half of its own,
        // and an aspect ratio goes by the size with the borders and the paddings, that of a content box too.
        // What a padding in percent adds is known in the layout: turned.zig `percentSides`.)
        if (style.box_sizing == .content_box) {
            const part: f64 = if (style.border_collapse and style.display.inner == .table) 0.5 else 1;
            const pad: [4]f64 = if (part != 1) @splat(0) else style_mod.paddings(style, 0);
            const frame: [2]f64 = .{ pad[left] + pad[right] + part * (style.border[left] + style.border[right]), pad[top] + pad[bottom] + part * (style.border[top] + style.border[bottom]) };
            inline for (.{ "width", "min_width", "max_width" }, .{ "height", "min_height", "max_height" }) |across, down| {
                if (@field(style, across).kind == .length) @field(style, across).px += frame[0];
                if (@field(style, down).kind == .length) @field(style, down).px += frame[1];
            }
        }
        // (And so is the size of one that is as if it were empty, which is of its content box.)
        if (style.size_containment != .none) {
            const pad = style_mod.paddings(style, 0);
            style.contain_intrinsic_width = @max(0, style.contain_intrinsic_width) + pad[left] + pad[right] + style.border[left] + style.border[right];
            style.contain_intrinsic_height = @max(0, style.contain_intrinsic_height) + pad[top] + pad[bottom] + style.border[top] + style.border[bottom];
        }
        style.border = initial.border;
        style.border_hidden = 0;
        style.padding = initial.padding;
    }
    if (style.display.box == .normal) style.display.inner = .flow_root;
    // (The box of nobody has its contents where these say, down its own lines: `Builder.insideStyle`. A button is no cell, whatever its display is, and stands on a line.)
    if (style.display.box == .internal and !role.isButton() and Turn.of(style.writing_mode).crosses) style.vertical_align = .{ .kind = .top };
    inline for (.{ "is_webkit_box", "flex_direction", "flex_wrap", "flex_line_count", "justify_content", "align_content", "align_items", "justify_items", "column_gap", "row_gap", "column_count", "column_width", "column_height", "columns_wrap", "column_fill_auto", "line_clamp", "grid", "margin_trim_block_start", "margin_trim_block_end", "line_if_empty" }) |name| @field(style, name) = @field(initial, name);
}

/// The style of the box of nobody that holds what is in an element of `own` style, in a space that lies `space` on the page: all that the element says of
/// what is in it, and of its text. How large it is the element's box says (turned.zig).
pub fn inside(own: *const LayoutStyle, space: Turn, role: box_tree.HtmlRole) LayoutStyle {
    var turned = own.*;
    turnStyle(&turned, space);
    var out = box_tree.anonymousStyle(&turned);
    if (own.display.box == .normal and framesInside(role, own.display.inner, own)) {
        out.border = turned.border;
        out.border_hidden = turned.border_hidden;
        out.padding = turned.padding;
        // (A table with a width of its own may go by that alone, `table-layout: fixed`.)
        if (own.display.inner == .table) out.width = turned.width;
    }
    out.display.inner = if (own.display.box == .normal and own.display.inner != .flow) own.display.inner else .flow_root;
    out.space = @bitCast(space);
    inline for (.{ "is_webkit_box", "flex_direction", "flex_wrap", "flex_line_count", "justify_content", "align_content", "align_items", "justify_items", "column_gap", "row_gap", "column_count", "column_width", "column_height", "columns_wrap", "column_fill_auto", "line_clamp", "grid", "margin_trim_block_start", "margin_trim_block_end", "line_if_empty", "table_layout_fixed", "border_spacing", "details", "details_open", "has_rules", "combines" }) |name| @field(out, name) = @field(own, name);
    out.steps = own.steps;
    out.step_count = own.step_count;
    return out;
}

/// The natural size of a picture, whose style is `style`, as its space sees it: it is as wide on the page as it is, whichever way the lines run. That of a
/// control has as many letters along its own lines.
pub fn turnNatural(own: platform.NaturalSize, style: *const LayoutStyle, is_control: bool) platform.NaturalSize {
    return pictureIn(own, if (is_control) .of(style.writing_mode) else @bitCast(style.space));
}

/// The natural size of a picture as a space sees it that lies `space` on the page.
pub fn pictureIn(own: platform.NaturalSize, space: Turn) platform.NaturalSize {
    if (!space.crosses) return own;
    var out = own;
    std.mem.swap(f64, &out.width, &out.height);
    std.mem.swap(bool, &out.has_width, &out.has_height);
    if (own.ratio > 0) out.ratio = 1 / own.ratio;
    return out;
}

const testing = std.testing;

test "a turn and its way back" {
    const own: Rect = .{ .x = 3, .y = 5, .width = 20, .height = 10 };
    for (0..8) |a| {
        const one: Turn = @bitCast(@as(u8, @intCast(a)));
        try testing.expectEqual(own, one.back().rect(one.rect(own)));
        try testing.expect(one.within(one.back()).isNone() and one.back().within(one).isNone());
        try testing.expectEqual(one, Turn.of(one.mode()));
        for (0..4) |side| try testing.expectEqual(side, one.back().side(one.side(side)));
        for (0..8) |b| {
            const other: Turn = @bitCast(@as(u8, @intCast(b)));
            try testing.expectEqual(other.rect(one.rect(own)), one.within(other).rect(own));
            for (0..4) |side| try testing.expectEqual(other.side(one.side(side)), one.within(other).side(side));
        }
    }
}

test "the sides of the four modes (CSS Writing Modes 4 6.4)" {
    // Where a line begins and where the first one is, from left to right in the line.
    const Row = struct { LayoutStyle.WritingMode, usize, usize };
    for ([_]Row{
        .{ .horizontal_tb, left, top },
        .{ .vertical_rl, top, right },
        .{ .sideways_rl, top, right },
        .{ .vertical_lr, top, left },
        .{ .sideways_lr, bottom, left },
    }) |row| {
        const turn: Turn = .of(row[0]);
        try testing.expectEqual(row[1], turn.side(left));
        try testing.expectEqual(row[2], turn.side(top));
    }
    // 100 wide and 60 high around it: the box of the first letter of the first line.
    const letter: Rect = .{ .width = 10, .height = 20 };
    const around: platform.Size = .{ .width = 100, .height = 60 };
    const right_top = Turn.of(.vertical_rl).rect(letter);
    try testing.expectEqual(Rect{ .x = -20, .y = 0, .width = 20, .height = 10 }, right_top);
    try testing.expectEqual(Point{ .x = 100, .y = 0 }, Turn.of(.vertical_rl).corner(around));
    try testing.expectEqual(Rect{ .x = 0, .y = -10, .width = 20, .height = 10 }, Turn.of(.sideways_lr).rect(letter));
    try testing.expectEqual(Point{ .x = 0, .y = 60 }, Turn.of(.sideways_lr).corner(around));
}
