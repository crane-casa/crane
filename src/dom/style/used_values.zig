//! The box that a computed declaration's read of a used value asks for
//! (CSSOM 9; css.used_values; GitHub #710): the style engine knows none, the
//! renderer does.

const std = @import("std");
const css = @import("css");
const runtime = @import("runtime");
const layout_source = @import("../layout_source.zig");

pub const UsedBox = css.used_values.UsedBox;

/// The used values of the box of `element`, or of its pseudo-element, where
/// `property` of `style`, its computed style, asks for them: the document is
/// laid out then, and for no other read. Null where the computed value stands,
/// or it has no box.
pub fn boxFor(element: *runtime.Instance, pseudo: ?[]const u8, style: *const css.computed_style.ComputedStyle, property: css.properties.Property) ?UsedBox {
    if (!css.used_values.asksForBox(style, property)) return null;
    return boxWith(element, pseudo, css.used_values.isOfReferenceBox(property));
}

/// ComputedStyle.serializeResolvedProperty of a property that may ask
/// (css.used_values.mayAsk), with the box where it does: not in line, for the
/// size of a box in the frame of every other property's read.
pub noinline fn serialize(element: *runtime.Instance, pseudo: ?[]const u8, style: *const css.computed_style.ComputedStyle, property: css.properties.Property, out: *std.ArrayList(u8), out_allocator: std.mem.Allocator, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
    if (try serializeTracks(element, pseudo, style, property, out, out_allocator, allocator)) return;
    const box = boxFor(element, pseudo, style, property);
    return style.serializeResolvedProperty(property, if (box) |*b| b else null, out, out_allocator, allocator);
}

/// The resolved value of `property`, if the tracks of a grid container are it and the element,
/// or its pseudo-element, is one with a box (css.used_values.asksForTracks); false, with
/// nothing serialized, for any other: its computed value or its box says that.
pub fn serializeTracks(element: *runtime.Instance, pseudo: ?[]const u8, style: *const css.computed_style.ComputedStyle, property: css.properties.Property, out: *std.ArrayList(u8), out_allocator: std.mem.Allocator, allocator: std.mem.Allocator) std.mem.Allocator.Error!bool {
    const l = switch (property) {
        .longhand => |l| l,
        .shorthand => return false,
    };
    if (!css.used_values.asksForTracks(style, l)) return false;
    const which: layout_source.Pseudo = if (pseudo) |name| pseudoOf(name) orelse return false else .none;
    const tracks = (try @import("html").layout_reads.gridTracks(element, which, if (l == .grid_template_columns) .columns else .rows, allocator)) orelse return false;
    defer allocator.free(tracks.sizes);
    const zoom = @import("../zoom.zig").used(element);
    if (zoom != 1) for (@constCast(tracks.sizes)) |*size| {
        size.* /= zoom;
    };
    try style.serializeUsedTracks(l, &.{ .sizes = tracks.sizes, .before = tracks.before, .repeats = tracks.repeats }, out, out_allocator);
    return true;
}

/// Those values, whatever they are for: a reader of many properties asks once.
pub fn boxOf(element: *runtime.Instance, pseudo: ?[]const u8) ?UsedBox {
    return boxWith(element, pseudo, true);
}

/// `with_reference`: for a transform or an origin too, which of an element in a drawing
/// are by a box of the drawing's (GitHub #1405).
noinline fn boxWith(element: *runtime.Instance, pseudo: ?[]const u8, with_reference: bool) ?UsedBox {
    const which: layout_source.Pseudo = if (pseudo) |name| pseudoOf(name) orelse return null else .none;
    const reads = @import("html").layout_reads;
    const reference = if (with_reference and pseudo == null) reads.referenceBoxOf(element) else null;
    var box = reads.usedBox(element, which) orelse return inDrawing(reference, if (pseudo == null) reads.sizeInDrawing(element) else null);
    // (Resolved values are in px of the element's own.)
    const zoom = @import("../zoom.zig").used(element);
    if (zoom != 1) {
        box.content.width /= zoom;
        box.content.height /= zoom;
        inline for (.{ &box.margin, &box.border, &box.padding, &box.inset }) |sides| for (sides) |*side| {
            side.* /= zoom;
        };
    }
    var limits: [4]UsedBox.Limit = undefined;
    // (One whose percentage is in a comparison is none that can be said in short: it is known to nobody but the layout.)
    for (&limits, &box.limits) |*limit, *length| limit.* = .{ .is_there = length.kind == .length, .is_known = length.step_count == 0, .px = length.px / zoom, .percent = length.percent };
    return .{
        .width = box.content.width,
        .height = box.content.height,
        .margin = box.margin,
        .border = box.border,
        .padding = box.padding,
        .inset = box.inset,
        .inline_box = box.inline_box,
        .reference = reference,
        .limits = limits,
    };
}

/// What there is of an element in a drawing: its reference box, and its size, if it has one.
fn inDrawing(reference: ?[2]f64, size: ?[2]f64) ?UsedBox {
    if (reference == null and size == null) return null;
    var box: UsedBox = .drawn(reference orelse .{ 0, 0 });
    box.reference = reference;
    if (size) |sides| box.width, box.height = sides;
    return box;
}

/// The pseudo-element whose box a layout names; no other one's has a name.
fn pseudoOf(name: []const u8) ?layout_source.Pseudo {
    return std.meta.stringToEnum(layout_source.Pseudo, name);
}
