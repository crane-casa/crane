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
    return boxOf(element, pseudo);
}

/// ComputedStyle.serializeResolvedProperty of a property that may ask
/// (css.used_values.mayAsk), with the box where it does: not in line, for the
/// size of a box in the frame of every other property's read.
pub noinline fn serialize(element: *runtime.Instance, pseudo: ?[]const u8, style: *const css.computed_style.ComputedStyle, property: css.properties.Property, out: *std.ArrayList(u8), out_allocator: std.mem.Allocator, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
    const box = boxFor(element, pseudo, style, property);
    return style.serializeResolvedProperty(property, if (box) |*b| b else null, out, out_allocator, allocator);
}

/// Those values, whatever they are for: a reader of many properties asks once.
pub noinline fn boxOf(element: *runtime.Instance, pseudo: ?[]const u8) ?UsedBox {
    const which: layout_source.Pseudo = if (pseudo) |name| pseudoOf(name) orelse return null else .none;
    const box = @import("html").layout_reads.usedBox(element, which) orelse return null;
    return .{
        .width = box.content.width,
        .height = box.content.height,
        .margin = box.margin,
        .border = box.border,
        .padding = box.padding,
        .inset = box.inset,
        .inline_box = box.inline_box,
    };
}

/// The pseudo-element whose box a layout names; no other one's has a name.
fn pseudoOf(name: []const u8) ?layout_source.Pseudo {
    return std.meta.stringToEnum(layout_source.Pseudo, name);
}
