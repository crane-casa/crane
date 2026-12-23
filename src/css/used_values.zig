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
//! Spec: https://drafts.csswg.org/cssom-1/#resolved-values

const std = @import("std");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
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
};

/// What a physical longhand reads of a box.
const Part = union(enum) { none, width, height, margin: u2, padding: u2, inset: u2 };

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
        else => .none,
    };
}

/// The longhands that may ask, the logical ones too.
const longhands: std.EnumSet(Longhand) = blk: {
    @setEvalBranchQuota(100_000);
    var out: std.EnumSet(Longhand) = .empty;
    for (std.enums.values(Longhand)) |l| {
        const may = if (l.logical()) |logical| switch (logical.group) {
            .margin, .padding, .inset, .size => true,
            else => false,
        } else partOf(l) != .none;
        if (may) out.insert(l);
    }
    break :blk out;
};

/// The shorthands with one of them.
const shorthands: std.EnumSet(Shorthand) = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: std.EnumSet(Shorthand) = .empty;
    for (std.enums.values(Shorthand)) |s| {
        if (s == .all) continue;
        for (s.longhands()) |l| if (longhands.contains(l)) out.insert(s);
    }
    break :blk out;
};

/// Whether only the element's box can tell the resolved value of `property`
/// of `style`: a reader asks before it lays anything out.
pub fn asksForBox(style: *const ComputedStyle, property: Property) bool {
    switch (property) {
        .longhand => |l| return asks(style, l),
        .shorthand => |s| {
            if (!shorthands.contains(s)) return false;
            for (s.longhands()) |l| if (asks(style, l)) return true;
            return false;
        },
    }
}

fn asks(style: *const ComputedStyle, l: Longhand) bool {
    if (!longhands.contains(l)) return false;
    // No box: it, or an element around it, is not displayed.
    if (style.box_context == .suppressed) return false;
    const box = style.display().box;
    if (box == .none or box == .contents) return false;
    const physical = style.physical(l);
    return switch (partOf(physical)) {
        .none => false,
        .width, .height => true,
        .margin, .padding => !isLength(style.get(physical)),
        .inset => inset: {
            const position = style.keyword(.position);
            const value = style.get(physical);
            if (position == .static or isLength(value)) break :inset false;
            // A sticky box's `auto` is that: the box sticks to no such side.
            if (position == .sticky and value.isKeyword(.auto)) break :inset false;
            // The other side's length, or none, answers.
            break :inset style.relativeAutoInset(l) == null;
        },
    };
}

fn isLength(value: values.Value) bool {
    return value == .length and value.length.unit == .px;
}

/// The used value in px of `l` for an element of `style` whose box is `box`;
/// null where the computed value is its resolved one.
pub fn valueOf(style: *const ComputedStyle, l: Longhand, box: *const UsedBox) ?f64 {
    if (!asks(style, l)) return null;
    return switch (partOf(style.physical(l))) {
        .none => null,
        // Of the box that `box-sizing` names, as all three browsers have it
        // (Blink's UsedBoxSize, Gecko's GetAdjustedValuesForBoxSizing).
        .width => if (box.inline_box) null else box.width + sides(style, box, 1),
        .height => if (box.inline_box) null else box.height + sides(style, box, 0),
        .margin => |side| box.margin[side],
        .padding => |side| box.padding[side],
        .inset => |side| box.inset[side],
    };
}

/// The paddings and borders of the sides `first` and the one opposite, where
/// they count in the size.
fn sides(style: *const ComputedStyle, box: *const UsedBox, first: usize) f64 {
    if (style.keyword(.box_sizing) != .border_box) return 0;
    return box.padding[first] + box.padding[first + 2] + box.border[first] + box.border[first + 2];
}
