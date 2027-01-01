//! The properties whose resolved value is their used value (CSSOM 9: "a
//! resolved value special case property like height", "... like top"): which of
//! them ask the element's box, and what its used values say for each (GitHub
//! #710). The cascade knows no box, so a reader that has a layout hands one in
//! (ComputedStyle.serializeResolvedProperty); without one the computed value
//! stands, as it does for an element that has none.
//!
//! A computed length answers for itself, so a read of `margin-left: 3px` lays
//! nothing out. That makes the margins of an over-constrained box the ones it
//! asks for, as all three browsers have them (Blink's MarginRight::
//! IsLayoutDependent, Gecko's MarginNeedsUsedValue, WebKit's
//! rendererCanHaveTrimmedMargin and marginOrPaddingAreEmptyOrFixed; WPT
//! css/cssom/getComputedStyle-margins-roundtrip.html), where the specification
//! says the used value whatever it is.
//!
//! A transform and the two origins are of the box as well (CSS Transforms 1 3.2,
//! 4, 5; Transforms 2 10): a percentage in one is of its reference box.
//!
//! The two templates of a grid container are its tracks, each with its size (CSS
//! Grid 2 7.2.6), which a reader asks for by themselves (`UsedTracks`). Their
//! shorthands say what the longhands were computed to, as in Firefox 162: that a
//! page may set again. Chrome 160 mixes the two in `grid-template` (`repeat(2, [a]
//! 20px [b])` comes back as `[a] repeat(2, [a] 20px [b a]) [b]`), and has the sizes
//! of implicit rows among what `grid` says.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#resolved-values

const std = @import("std");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const transforms = @import("box_transform_values.zig");
const ComputedStyle = @import("computed_style.zig").ComputedStyle;

const Longhand = properties.Longhand;
const Shorthand = properties.Shorthand;
const Property = properties.Property;

/// A box's used values in px, its sides top, right, bottom and left.
pub const UsedBox = struct {
    /// The content box's size.
    width: f64,
    height: f64,
    margin: [4]f64,
    border: [4]f64,
    padding: [4]f64,
    inset: [4]f64,
    /// A non-replaced inline box, to which `width` and `height` do not apply.
    inline_box: bool,
    /// How wide and how high the reference box of an element in a drawing is (Transforms
    /// 1 7), which is no box of the layout's.
    reference: ?[2]f64 = null,
    /// `min-width`, `min-height`, `max-width` and `max-height` of a box that has them by an anchor.
    limits: [4]Limit = @splat(.{}),

    /// So many px and so many percent; none where there is no such limit. One that is not known in short is what it is computed to.
    pub const Limit = struct { is_there: bool = false, is_known: bool = true, px: f64 = 0, percent: f64 = 0 };

    /// An element in a drawing that has no box: its sizes are what they are computed to.
    pub fn drawn(reference: [2]f64) UsedBox {
        const nan = std.math.nan(f64);
        return .{ .width = nan, .height = nan, .margin = @splat(nan), .border = @splat(nan), .padding = @splat(nan), .inset = @splat(nan), .inline_box = false, .reference = reference };
    }
};

/// The tracks of a grid container on one axis, as they are laid out.
pub const UsedTracks = struct {
    /// How large each is, in px, implicit ones too.
    sizes: []const f64,
    /// How many of them are before the explicit grid.
    before: usize,
    /// How often what the template repeats to fill the container is there.
    repeats: usize,
};

/// What a physical longhand reads of a box.
const Part = union(enum) { none, width, height, margin: u2, padding: u2, inset: u2, limit: u2, transform, transform_origin, perspective_origin, tracks };

fn partOf(l: Longhand) Part {
    return switch (l) {
        .width => .width,
        .height => .height,
        .margin_top => .{ .margin = 0 },
        .margin_right => .{ .margin = 1 },
        .margin_bottom => .{ .margin = 2 },
        .margin_left => .{ .margin = 3 },
        .padding_top => .{ .padding = 0 },
        .padding_right => .{ .padding = 1 },
        .padding_bottom => .{ .padding = 2 },
        .padding_left => .{ .padding = 3 },
        .top => .{ .inset = 0 },
        .right => .{ .inset = 1 },
        .bottom => .{ .inset = 2 },
        .left => .{ .inset = 3 },
        .min_width => .{ .limit = 0 },
        .min_height => .{ .limit = 1 },
        .max_width => .{ .limit = 2 },
        .max_height => .{ .limit = 3 },
        .transform => .transform,
        .transform_origin => .transform_origin,
        .perspective_origin => .perspective_origin,
        .grid_template_columns, .grid_template_rows => .tracks,
        else => .none,
    };
}

/// By longhand, whether it may ask, the logical ones too: one load for the many
/// that a script reads and that never do.
const longhands: [std.enums.values(Longhand).len]bool = blk: {
    @setEvalBranchQuota(100_000);
    var out: [std.enums.values(Longhand).len]bool = @splat(false);
    for (std.enums.values(Longhand)) |l| {
        const may = if (l.logical()) |logical| switch (logical.group) {
            .margin, .padding, .inset, .size, .min_size, .max_size => true,
            else => false,
        } else partOf(l) != .none;
        if (may) out[@backingInt(l)] = true;
    }
    break :blk out;
};

/// By shorthand, whether it has one of them.
const shorthands: [std.enums.values(Shorthand).len]bool = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: [std.enums.values(Shorthand).len]bool = @splat(false);
    for (std.enums.values(Shorthand)) |s| {
        if (s == .all) continue;
        for (s.longhands()) |l| if (longhands[@backingInt(l)] and partOf(l) != .tracks) {
            out[@backingInt(s)] = true;
        };
    }
    break :blk out;
};

/// Whether `property` of some style asks for the box: of most none does.
pub inline fn mayAsk(property: Property) bool {
    return switch (property) {
        .longhand => |l| longhands[@backingInt(l)],
        .shorthand => |s| shorthands[@backingInt(s)],
    };
}

/// Whether `property` is a transform or one of the two origins, which are of the
/// reference box.
pub fn isOfReferenceBox(property: Property) bool {
    return property == .longhand and switch (partOf(property.longhand)) {
        .transform, .transform_origin, .perspective_origin => true,
        else => false,
    };
}

/// Whether only the element's box can tell the resolved value of `property`
/// of `style`: a reader asks before it lays anything out.
pub fn asksForBox(style: *const ComputedStyle, property: Property) bool {
    if (!mayAsk(property)) return false;
    switch (property) {
        .longhand => |l| return asks(style, l),
        .shorthand => |s| {
            for (s.longhands()) |l| if (asks(style, l)) return true;
            return false;
        },
    }
}

fn asks(style: *const ComputedStyle, l: Longhand) bool {
    if (!longhands[@backingInt(l)]) return false;
    // No box: it, or an element around it, is not displayed.
    if (style.flags.box_context == .suppressed) return false;
    const display = style.display();
    if (display.box == .none or display.box == .contents) return false;
    const physical = style.physical(l);
    return switch (partOf(physical)) {
        .none => false,
        .width, .height => !isOfContainer(style.get(physical)),
        .margin => margin: {
            const value = style.get(physical);
            break :margin (!isLength(value) or fallsBack(style)) and !isOfContainer(value);
        },
        .padding => padding: {
            const value = style.get(physical);
            break :padding (!isLength(value) or mayIgnore(style, value)) and !isOfContainer(value);
        },
        .inset => inset: {
            const position = style.keyword(.position);
            const value = style.get(physical);
            if (position == .static or (isLength(value) and !fallsBack(style)) or isOfContainer(value)) break :inset false;
            // CSS Position 3 2: `position` applies to all elements "except
            // table-column-group and table-column".
            if (display.box == .internal and (display.internal == .table_column or display.internal == .table_column_group)) break :inset false;
            // A sticky box's `auto` is that: the box sticks to no such side.
            if (position == .sticky and value.isKeyword(.auto)) break :inset false;
            // The other side's length, or none, answers.
            break :inset style.relativeAutoInset(l) == null;
        },
        // (A limit is what it is computed to, but for one that is by an anchor: CSS Anchor Positioning 1 5.1.)
        .limit => asksAnchor(style, l) or fallsBack(style),
        .transform => of: {
            const value = style.get(l);
            break :of value == .transform_list and value.transform_list.needsBox();
        },
        .transform_origin => of: {
            const value = style.get(l);
            break :of value.isKeyword(.center) or (value == .transform_origin and value.transform_origin.needsBox());
        },
        .perspective_origin => of: {
            const value = style.get(l);
            break :of value.isKeyword(.center) or (value == .image_position and transforms.perspectiveNeedsBox(value.image_position));
        },
        // Asked for by `asksForTracks`.
        .tracks => false,
    };
}

/// Whether only the tracks of the element's grid can tell the resolved value of `l` of
/// `style`: "when an element generates a grid container box" (CSS Grid 2 7.2.6.1). Of a subgrid they
/// tell how many lines it has.
pub fn asksForTracks(style: *const ComputedStyle, l: Longhand) bool {
    if (partOf(l) != .tracks or style.flags.box_context == .suppressed) return false;
    const display = style.display();
    if (display.box != .normal or display.inner != .grid) return false;
    const value = style.get(l);
    return value != .grid_tracks or !value.grid_tracks.subgrid or !style.flags.subgrid_ineligible;
}

/// Whether the value of `l` in `style` has an `anchor()` or an `anchor-size()` in it.
pub fn asksAnchor(style: *const ComputedStyle, l: Longhand) bool {
    const value = style.get(style.physical(l));
    return value == .calculation and value.calculation.asksAnchor();
}

/// Whether the box may be placed by another style than this one, which only the layout knows (CSS Anchor Positioning 1 6.5: "the resulting styles ... affect computed
/// values").
fn fallsBack(style: *const ComputedStyle) bool {
    const position = style.keyword(.position);
    return (position == .absolute or position == .fixed) and style.get(.position_try_fallbacks) == .try_fallbacks;
}

/// Whether the element is a control that has its own look, which may have no padding whatever the page says: a check (GitHub #2571; "0px" in Chrome 160, Firefox 162 and Safari
/// 27.3).
fn mayIgnore(style: *const ComputedStyle, padding: values.Value) bool {
    return padding.length.value != 0 and style.keyword(.appearance) != .none;
}

fn isLength(value: values.Value) bool {
    return value == .length and value.length.unit == .px;
}

/// A length of a query container's size: the layout does not know which one the
/// style found, and takes such a value for `auto`. What it was computed to says
/// more than what is laid out for that.
fn isOfContainer(value: values.Value) bool {
    return value == .calculation and value.calculation.needsContainer();
}

/// The used value in px of `l` for an element of `style` whose box is `box`;
/// null where the computed value is its resolved one.
pub fn valueOf(style: *const ComputedStyle, l: Longhand, box: *const UsedBox) ?f64 {
    if (!asks(style, l) or std.math.isNan(box.width)) return null;
    return switch (partOf(style.physical(l))) {
        .none, .limit, .transform, .transform_origin, .perspective_origin, .tracks => null,
        // Of the box that `box-sizing` names, as all three browsers have it
        // (Blink's UsedBoxSize, Gecko's GetAdjustedValuesForBoxSizing).
        .width => if (box.inline_box) null else box.width + sides(style, box, 1),
        .height => if (box.inline_box) null else box.height + sides(style, box, 0),
        .margin => |side| box.margin[side],
        // (What it asked for, unless it has none.)
        .padding => |side| if (isLength(style.get(style.physical(l))) and box.padding[side] != 0) null else box.padding[side],
        .inset => |side| box.inset[side],
    };
}

/// The resolved value of a least or a largest size that is by an anchor, serialized into `out`; false where `l` is none, or is not.
pub fn serializeLimit(style: *const ComputedStyle, l: Longhand, box: *const UsedBox, out: *std.ArrayList(u8), allocator: std.mem.Allocator) std.mem.Allocator.Error!bool {
    const which = switch (partOf(style.physical(l))) {
        .limit => |which| which,
        else => return false,
    };
    if (!asks(style, l) or std.math.isNan(box.width)) return false;
    const limit = &box.limits[which];
    if (!limit.is_known) return false;
    if (!limit.is_there) {
        // (As it is computed to: `auto` is that of an item.)
        if (style.get(style.physical(l)) == .keyword) return false;
        try out.appendSlice(allocator, if (which < 2) "0px" else "none");
        return true;
    }
    const both = limit.percent != 0 and limit.px != 0;
    if (both) try out.appendSlice(allocator, "calc(");
    if (limit.percent != 0) {
        try values.appendNumber(limit.percent, out, allocator);
        try out.append(allocator, '%');
    }
    if (both) try out.appendSlice(allocator, if (limit.px < 0) " - " else " + ");
    if (limit.percent == 0 or both) {
        try values.appendNumber(if (both) @abs(limit.px) else limit.px, out, allocator);
        try out.appendSlice(allocator, "px");
    }
    if (both) try out.append(allocator, ')');
    return true;
}

/// The resolved value of a transform or of one of the two origins that asks for
/// the box, serialized into `out`; false where `l` is none of them, or does not.
pub fn serializeTransform(style: *const ComputedStyle, l: Longhand, box: *const UsedBox, out: *std.ArrayList(u8), allocator: std.mem.Allocator) std.mem.Allocator.Error!bool {
    const part = partOf(l);
    switch (part) {
        .transform, .transform_origin, .perspective_origin => {},
        else => return false,
    }
    if (!asks(style, l)) return false;
    // An inline box is not transformable, and has a reference box of no size
    // (Chrome and Safari; Firefox measures its first fragment). A box in no SVG
    // has no other than these two (Transforms 1 7: fill-box is the content box,
    // stroke-box and view-box the border box). That of an element in a drawing is
    // known by its `transform-box`, and a perspective's origin is in it as well, as in
    // Firefox (Chrome 160 has it 0px 0px in a shape, which has no box there).
    const inner = switch (style.keyword(.transform_box)) {
        .content_box, .fill_box => true,
        else => false,
    };
    const size: [2]f64 = if (box.reference) |own| own else if (box.inline_box) .{ 0, 0 } else if (inner) .{ box.width, box.height } else .{ box.width + around(box, 1), box.height + around(box, 0) };
    const value = style.get(l);
    // The initial value of both origins.
    if (value.isKeyword(.center)) {
        for (size, 0..) |side, i| {
            if (i != 0) try out.append(allocator, ' ');
            try values.appendNumber(side / 2, out, allocator);
            try out.appendSlice(allocator, "px");
        }
        return true;
    }
    switch (part) {
        .transform => try value.transform_list.serializeUsed(size, out, allocator),
        .transform_origin => try value.transform_origin.serializeUsed(size, out, allocator),
        .perspective_origin => try transforms.serializePerspectiveUsed(value.image_position, size, out, allocator),
        else => {},
    }
    return true;
}

/// The paddings and borders of the sides `first` and the one opposite, where
/// they count in the size.
fn sides(style: *const ComputedStyle, box: *const UsedBox, first: usize) f64 {
    return if (style.keyword(.box_sizing) == .border_box) around(box, first) else 0;
}

fn around(box: *const UsedBox, first: usize) f64 {
    return box.padding[first] + box.padding[first + 2] + box.border[first] + box.border[first + 2];
}
