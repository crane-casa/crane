//! The images that may take another file in another environment: each img that uses `srcset` or `picture` (HTML 4.8.4.3.13, "reacting to environment changes").
//!
//! The environment is what media queries ask for: how large the window is, how many pixels it has, the color scheme. A Document compares it with the one before at "update the rendering", right before
//! its MediaQueryLists are told (10), so that what a listener of one reads of an image is of the same environment. An img in no document hears of it too, in Chrome, Firefox and Safari: it is its
//! node document's.
//!
//! The list is in the document's rare data, of weak links: it keeps no element. What an image does is its impl's (`Moved`).
//!
//! lint-impls: hook for HTMLImageElement

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const css = @import("css");
const document_internals = @import("document_internals.zig");
const node_holds = @import("node_holds.zig");
const hooks = @import("style/hooks.zig");
const update_the_rendering = @import("update_the_rendering.zig");

/// The environment is another one. False: the image does not go by it any more, and is watched no longer.
pub const Moved = *const fn (element: *runtime.Instance) bool;

pub const Images = struct {
    /// By the slot that each is in, with its generation: one that comes into the slot of one that is gone takes its place, so there are never more than there were images at once.
    elements: std.AutoArrayHashMapUnmanaged(*runtime.Instance, u64) = .empty,
    moved: ?Moved = null,
    /// What they were chosen for.
    seen: css.media_queries.MediaValues = .{},

    pub fn deinit(self: *Images, allocator: std.mem.Allocator) void {
        self.elements.deinit(allocator);
    }
};

fn imagesOf(document: *runtime.Instance) ?*Images {
    const rare = (document_internals.getInternal(document) orelse return null).rareData() orelse return null;
    return &rare.environment_images;
}

/// `element`, whose node document is `document`, has chosen its file, and is told of another environment from now on. Without memory for it, it stays with the one that it has.
pub fn watch(document: *runtime.Instance, element: *runtime.Instance, moved: Moved) void {
    const rare = (document_internals.getInternal(document) orelse return).ensureRareData(document) catch return;
    const images = &rare.environment_images;
    const is_first = images.elements.count() == 0;
    images.elements.put(document.ctx.allocator, element, runtime.SlabAllocator.generationOf(element)) catch return;
    if (!is_first) return;
    images.moved = moved;
    images.seen = hooks.mediaValues(document);
    // (Whoever lays out the documents around it is to say how large it is: `update_the_rendering.viewportIsHeard`.)
    update_the_rendering.requestFrame(document);
}

/// Whether `document` has such an image.
pub fn has(document: *runtime.Instance) bool {
    const images = imagesOf(document) orelse return false;
    return images.elements.count() != 0;
}

/// Tells `document`'s where the environment is another than it was at the last frame.
pub fn update(document: *runtime.Instance) void {
    const images = imagesOf(document) orelse return;
    if (images.elements.count() == 0) return;
    const now = hooks.mediaValues(document);
    if (now.eql(images.seen)) return;
    images.seen = now;
    const moved = images.moved orelse return;
    // (What an image does with it runs no script, and adds none but itself.)
    var i: usize = 0;
    while (i < images.elements.count()) {
        const element = images.elements.keys()[i];
        if (node_holds.nodeStillLive(element, images.elements.values()[i]) and
            // In its next document it is watched anew: to be adopted is a relevant mutation.
            (interfaces.Node.get_ownerDocument(element) catch null) == document and moved(element)) i += 1 else images.elements.swapRemoveAt(i);
    }
}
