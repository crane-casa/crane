//! How large the size query containers of a document are, as its layout said
//! last, and what its styles asked of that (CSS Conditional 5 5.1, 6.1 and 7;
//! GitHub #1046).
//!
//! What is in a size container and the layout of the container need each other:
//! `@container (width > 400px)` and `10cqw` are answered by its content box, and
//! that by the styles. There is an order in it, since nothing that is in the
//! container makes its box another one (its size containment): the styles around
//! it, then its box, then the styles in it. The renderer keeps that order within
//! one pass (platform protocol 6.9: LayoutStyle.size_container, LayoutSource.
//! containerSized and passEnds). This is what the style engine has of it:
//!
//! - Nothing, until a style of the document asks for the size of a container for
//!   the first time. No box is said to be a container before, and no style waits
//!   for a layout.
//! - The style that asks first cannot be made (engine.ResolveError.Unsized):
//!   nothing is kept of it, and no transition begun by it. Whoever reads it has the
//!   document laid out and reads it again (`engine.readUnsized`); the renderer, where
//!   it is the reader, lays the document out again, whole (`outdated`).
//! - From then on the document's layout is made current before the style of an
//!   element in a size container is read, and before an update of its styles or a
//!   walk of them (`engine.settleContainers`), so that each answers for the page as
//!   it is. In a pass, a style that depends on a box that is not laid out yet is left
//!   out until it is (`waiting`).
//! - Another size makes the styles in the container stale that asked for it, and of
//!   those none where every answer that was given is the same for it (`Record`).
//!
//! What the browsers do: Blink computes the styles in a container in the middle of
//! its layout (StyleEngine::UpdateStyleAndLayoutTreeForSizeContainer), WebKit resolves
//! styles down to the containers, lays out, and goes on below them
//! (Style::TreeResolver's `hasUnresolvedQueryContainers`), and Gecko lays all of it
//! out and restyles what a size changed (nsPresContext::UpdateContainerQueryStyles),
//! so that a transition begins from a style that was never the page's. The order of
//! the first two, with the renderer behind a protocol that keeps it.

const std = @import("std");
const css = @import("css");
const LayoutNode = @import("platform").LayoutNode;

const Allocator = std.mem.Allocator;
pub const Size = css.container_sizes.Size;
const Range = css.container_sizes.Range;

/// A container that has a box.
pub const Record = struct {
    /// Its content box, in px of its own.
    size: Size,
    /// How many px of the page one of those is (dom.zoom).
    zoom: f64 = 1,
    /// The widths and the heights with which every answer given since stays.
    width: Range = .{},
    height: Range = .{},

    pub fn range(self: *Record, horizontal: bool) *Range {
        return if (horizontal) &self.width else &self.height;
    }

    /// It is so many px long on the axis: a part of a length, which any other
    /// size makes another.
    pub fn length(self: *Record, horizontal: bool) f64 {
        self.range(horizontal).one = true;
        return if (horizontal) self.size.width else self.size.height;
    }

    /// Its content box is `now`: whether what was asked of it has another answer.
    fn moves(self: *Record, now: Size, zoom: f64) bool {
        self.zoom = zoom;
        const same = self.width.holds(self.size.width, now.width) and self.height.holds(self.size.height, now.height);
        self.size = now;
        if (same) return false;
        self.width = .{};
        self.height = .{};
        return true;
    }
};

pub const Containers = struct {
    /// By the number that the renderer has for the element (layout_source.idOf).
    records: std.AutoArrayHashMapUnmanaged(u64, Record) = .empty,
    /// A style was told that a container has no size, as it has no box: the first
    /// size of one may change it.
    refused: bool = false,
    /// The elements, or their pseudo-elements, whose style the open pass asked for
    /// before it had said how large the container is that decides it. They had none
    /// then, and are reported when it says another size.
    waiting: std.ArrayList(LayoutNode) = .empty,
    /// Nothing else is left to read of the open pass: a container without a record
    /// has no box.
    last: bool = false,
    /// The open pass read the first style that asked. What it read before does not
    /// say which boxes are containers.
    outdated: bool = false,
    /// The document is laid out for a style that is read: what that reads on its
    /// way asks for no other layout.
    settling: bool = false,
    /// A style that nobody keeps asked for a size: that of a first letter or of a first line (`engine.styleUnder`), which the layout alone has. No element is stale by it, so
    /// the document is laid out as a whole again when a container says another size, or its first.
    unkept: bool = false,
    /// The `zoom` of an element is another one than it was (layout_source.zoomMoved). The layout says a size where a box is another one on the page, and one that is not
    /// may be of more px of its own now, or of fewer: the sizes are counted again at the end of the next pass (GitHub #2286).
    zoom_moved: bool = false,

    pub fn create(allocator: Allocator) Allocator.Error!*Containers {
        const self = try allocator.create(Containers);
        self.* = .{};
        return self;
    }

    pub fn destroy(self: *Containers, allocator: Allocator) void {
        self.records.deinit(allocator);
        self.waiting.deinit(allocator);
        allocator.destroy(self);
    }

    /// The layout says that the content box of container `id` is `size` now, in px of which
    /// each is `zoom` of the page, or that it has no box (null). Whether a style that asked for it may be another.
    pub fn told(self: *Containers, allocator: Allocator, id: u64, size: ?Size, zoom: f64) Allocator.Error!bool {
        const now = size orelse return self.records.swapRemove(id);
        const entry = try self.records.getOrPut(allocator, id);
        if (entry.found_existing) return entry.value_ptr.moves(now, zoom);
        entry.value_ptr.* = .{ .size = now, .zoom = zoom };
        return self.refused;
    }
};

test "a container's other size is news only where an answer changes" {
    const allocator = std.testing.allocator;
    const containers: *Containers = try .create(allocator);
    defer containers.destroy(allocator);
    // Its first size changes nothing, unless a style was told that it has none.
    try std.testing.expect(!try containers.told(allocator, 1, .{ .width = 100, .height = 50 }, 1));
    containers.refused = true;
    try std.testing.expect(try containers.told(allocator, 2, .{ .width = 100, .height = 50 }, 1));
    containers.records.getPtr(1).?.range(true).compared(100, 80);
    try std.testing.expect(!try containers.told(allocator, 1, .{ .width = 300, .height = 10 }, 1));
    try std.testing.expect(try containers.told(allocator, 1, .{ .width = 70, .height = 10 }, 1));
    // The styles are made again and ask again: until then nobody did.
    try std.testing.expect(!try containers.told(allocator, 1, .{ .width = 300, .height = 10 }, 1));
    // (A size that is told may move the records.)
    try std.testing.expectEqual(@as(f64, 10), containers.records.getPtr(1).?.length(false));
    try std.testing.expect(!try containers.told(allocator, 1, .{ .width = 200, .height = 10 }, 1));
    try std.testing.expect(try containers.told(allocator, 1, .{ .width = 200, .height = 11 }, 1));
    try std.testing.expect(try containers.told(allocator, 1, null, 1));
    try std.testing.expect(!try containers.told(allocator, 1, null, 1));
}
