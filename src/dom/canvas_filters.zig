//! The `filter` elements that the `filter` of a 2D context names: `url(#id)`, of the document that its canvas is in (HTML 4.12.5.1.20; GitHub #717). "If this SVG filter changes, then the changed
//! filter is used for the next draw operation": who draws asks each time. Nobody answers yet (`image_sources.installContext2D`): what such an element does to a picture comes with the picture of
//! a page, and until then a drawing goes through the filters by functions alone.
const std = @import("std");
const box_picture = @import("box_picture");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const dl = platform.display_list;

pub const Found = struct {
    /// Of the list that they were made in.
    filters: dl.Range = .{},
    /// Nothing in them is a colour of a link, which would say whether somebody was there (Filter Effects 1 15.1, "Tainted Filter Primitives").
    is_clean: bool = true,
};

/// What a context of a canvas element asks for; an OffscreenCanvas has no document to look in.
pub const Step = *const fn (context: *runtime.Instance, style: *const css.computed_style.ComputedStyle, size: [2]f64, to: *dl.Builder, scratch: std.mem.Allocator) box_picture.Error!Found;
