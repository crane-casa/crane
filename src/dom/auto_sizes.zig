//! The images that go by the width that they are laid out with: HTML 4.8.4.3, an img that "allows auto-sizes" (`loading=lazy`, and `sizes` is `auto` or begins with `auto,`).
//!
//! "The element starts being rendered, or its concrete object size width changes" is a relevant mutation of such an image (4.8.4.3.2, "reacting to DOM mutations"). A width is there once the
//! page is laid out, so a Document looks at the widths of its own at "update the rendering", right before the lazy load intersection observer does: an image that comes near has the width that
//! its file is chosen for, and no file is fetched before that. No update of an image's data asks for a layout itself: a page may have hundreds, and is still being read.
//!
//! The list is in the document's rare data, of weak links: it keeps no element. What an image does with its width is its impl's (`Moved`).
//!
//! lint-impls: hook for HTMLImageElement

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const same_object = @import("same_object.zig");
const document_internals = @import("document_internals.zig");
const node_holds = @import("node_holds.zig");
const update_the_rendering = @import("update_the_rendering.zig");

/// `element` is being rendered, and its content box is so many CSS px wide. False: it allows no auto-sizes any more, and is watched no longer.
pub const Moved = *const fn (element: *runtime.Instance, width: f64) bool;

pub const Images = std.ArrayListUnmanaged(struct { element: same_object.Link, moved: Moved });

fn imagesOf(document: *runtime.Instance) ?*Images {
    const rare = (document_internals.getInternal(document) orelse return null).rareData() orelse return null;
    return &rare.auto_sized_images;
}

/// `element`, whose node document is `document`, is told its width from the next frame on. Without memory for it, it goes by the rest of its `sizes`.
pub fn watch(document: *runtime.Instance, element: *runtime.Instance, moved: Moved) void {
    const rare = (document_internals.getInternal(document) orelse return).ensureRareData(document) catch return;
    for (rare.auto_sized_images.items) |*own| if (own.element.instance == element and node_holds.nodeStillLive(own.element.instance, own.element.generation)) return;
    rare.auto_sized_images.append(document.ctx.allocator, .{ .element = .to(element), .moved = moved }) catch return;
    update_the_rendering.requestFrame(document);
}

/// Whether `document` has such an image.
pub fn has(document: *runtime.Instance) bool {
    const images = imagesOf(document) orelse return false;
    return images.items.len != 0;
}

/// Tells each of `document`'s its width.
pub fn update(document: *runtime.Instance) void {
    if (@import("platform").capabilities.layout == .unsupported) return;
    const images = imagesOf(document) orelse return;
    const layout_reads = @import("html").layout_reads;
    var kept: usize = 0;
    var i: usize = 0;
    // (What an image does with its width may watch another one.)
    while (i < images.items.len) : (i += 1) {
        const own = images.items[i];
        const element = own.element.instance;
        if (!node_holds.nodeStillLive(element, own.element.generation)) continue;
        // (In its next document it is watched anew: to be adopted is a relevant mutation.)
        if ((interfaces.Node.get_ownerDocument(element) catch null) != document) continue;
        if (layout_reads.contentBox(element)) |box| if (!own.moved(element, box.content.width / @import("zoom.zig").used(element))) continue;
        images.items[kept] = own;
        kept += 1;
    }
    images.shrinkRetainingCapacity(kept);
    if (kept != 0) layout_reads.asked(document);
}
