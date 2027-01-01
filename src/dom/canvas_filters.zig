//! The `filter` elements that the `filter` of a 2D context names: `url(#id)`, of the document that its canvas is in (HTML 4.12.5.1.20; GitHub #717). "If this SVG filter changes, then the changed
//! filter is used for the next draw operation": who draws asks each time.
const std = @import("std");
const box_picture = @import("box_picture");
const canvas_2d = @import("canvas_2d.zig");
const css = @import("css");
const instance_bridge = @import("instance_bridge.zig");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const svg_filter = @import("svg_filter.zig");
const svg_geometry = @import("svg_geometry.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const dl = platform.display_list;

pub const Found = struct {
    /// Of the list that they were made in.
    filters: dl.Range = .{},
    /// Nothing in them is a colour of a link, which would say whether somebody was there (Filter Effects 1 15.1, "Tainted Filter Primitives").
    is_clean: bool = true,
};

/// What a filter is of: the bitmap with what was drawn on it so far.
pub const Of = struct {
    size: [2]f64,
    /// Its origin-clean flag: what is on one that is not, and what such a context paints with, moves nothing where a filter displaces by it (Filter Effects 1 9.9: a map that is tainted makes the
    /// step "act as a pass through filter").
    is_clean: bool,
    /// The fill and the stroke of the context.
    paints: svg_filter.Filtered.Paints,
};

/// What a context of a canvas element asks for; an OffscreenCanvas has no document to look in.
pub const Step = *const fn (context: *runtime.Instance, style: *const css.computed_style.ComputedStyle, of: *const Of, to: *dl.Builder, scratch: std.mem.Allocator) box_picture.Error!Found;

/// The filters of `style`, a style of nothing but the context's own `filter` and `font`: "one pixel is equivalent to one SVG user space unit and to one canvas coordinate
/// space unit", and the box that a filter's rectangle is a part of is all of the bitmap.
pub fn find(context: *runtime.Instance, style: *const css.computed_style.ComputedStyle, of: *const Of, to: *dl.Builder, scratch: std.mem.Allocator) box_picture.Error!Found {
    const canvas = canvas_2d.elementOf(context) orelse return .{};
    var is_tainted = false;
    const asked: Asked = .{ .node = scopeOf(canvas) orelse return .{}, .of = of, .scratch = scratch, .is_tainted = &is_tainted };
    const filters = try box_picture.filtersOf(style, to, scratch, .{ .context = &asked, .find = Asked.made });
    return .{ .filters = filters, .is_clean = !is_tainted };
}

/// A node of the tree that an id is looked for in: the canvas's own, or its document's for a canvas that is in none, as in Chrome and in Firefox.
fn scopeOf(canvas: *runtime.Instance) ?*NodeBase {
    const node = instance_bridge.getNodeBase(canvas) orelse return null;
    if (node.isConnected()) return node;
    return instance_bridge.getNodeBase((interfaces.Node.get_ownerDocument(canvas) catch null) orelse return null);
}

const Asked = struct {
    node: *NodeBase,
    of: *const Of,
    scratch: std.mem.Allocator,
    is_tainted: *bool,

    fn made(context: ?*const anyopaque, reference: *const css.style_values.Value, source_is_tainted: bool, to: *dl.Builder) box_picture.Error!?dl.Filter {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        const filter = svg_geometry.Drawing.referenced(self.node, reference.*, .filter) orelse return null;
        return svg_filter.make(&.{
            .styles = .page,
            .box = .{ .x = 0, .y = 0, .width = self.of.size[0], .height = self.of.size[1] },
            .viewport = self.of.size,
            .to = to,
            .scratch = self.scratch,
            // (No feImage has a picture here: nothing brings one for a drawing that is made at once.)
            .picturing = null,
            .is_tainted = self.is_tainted,
            .source_is_tainted = source_is_tainted or !self.of.is_clean,
            .paints = self.of.paints,
        }, filter) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
    }
};
