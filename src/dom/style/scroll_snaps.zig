//! CSS Scroll Snap 1 3: what in a document snaps when it is scrolled, and what it snaps to, by the numbers that the layout has for elements and pseudo-elements
//! (layout_source.idOf); and what each scroll container was snapped to when it came to rest (GitHub #1656).
//!
//! - Nothing is kept of a document until a declaration in it says `scroll-snap-type` (css.declarations.Says), or a style does that its layout reads. From then on
//!   whoever asks where something is, or how far it is scrolled, is told after the scroll containers were snapped anew (html.scroll_snap `settle`).
//! - The layout reads the style of each element that has a box, and dom.layout_source says here what the style has (`read`). Where the boxes are, and so which
//!   container has which snap areas and where they are aligned, html.scroll_snap asks of the layout each time that something is to snap.
//!
//! The three engines have the lists too: Blink's of a scroll container's snap areas (SnapCoordinator, core/page/scrolling/snap_coordinator.cc, PaintLayerScrollableArea's
//! RareData), WebKit's of a RenderBox's (FrameView's boxes with scroll snap positions), Gecko's of the frames with a snap position (ScrollContainerFrame, ScrollSnap.cpp).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What a scroll container was snapped to when it came to rest, on the horizontal and the vertical axis.
pub const Container = struct {
    /// The snap area that it stays with when the layout changes (6.2.1), 0 where it was snapped to none.
    to: [2]u64 = .{ 0, 0 },
    /// All that are aligned with it, as it was looked at last. OWNED.
    aligned: [2]std.ArrayListUnmanaged(u64) = .{ .empty, .empty },
    /// The focused element and the target of the URL then (html.scroll_snap): one that becomes it is gone with from there on, if it is aligned.
    special: [2]u64 = .{ 0, 0 },

    fn deinit(self: *Container, allocator: Allocator) void {
        for (&self.aligned) |*list| list.deinit(allocator);
    }
};

/// What the style of an element that has a box says.
pub const Read = struct {
    /// It snaps (`scroll-snap-type`), where it is a scroll container.
    container: bool,
    /// It is snapped to (`scroll-snap-align`).
    area: bool,
};

pub const ScrollSnaps = struct {
    /// The style engine's, whoever writes here.
    allocator: Allocator,
    containers: std.AutoArrayHashMapUnmanaged(u64, Container) = .empty,
    areas: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// What the document was like when its containers were snapped last.
    settled: ?Moment = null,
    /// A snap area is transformed: the layout does not say when that changes.
    any_moved: bool = false,
    /// They are being snapped: what asks where something is meanwhile is told at once.
    is_settling: bool = false,

    pub const Moment = struct {
        /// The layout's number (platform.currentLayout).
        layout: u32,
        /// With `any_moved`: moves with every change of the document (refcount.treeVersion), one of which may transform a snap area. Else 0.
        tree: u64,
    };

    pub fn create(allocator: Allocator) Allocator.Error!*ScrollSnaps {
        const self = try allocator.create(ScrollSnaps);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn destroy(self: *ScrollSnaps) void {
        for (self.containers.values()) |*container| container.deinit(self.allocator);
        self.containers.deinit(self.allocator);
        self.areas.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn has(self: *const ScrollSnaps, id: u64) bool {
        return self.areas.contains(id) or self.containers.contains(id);
    }

    /// The layout reads the style of `id`.
    pub fn read(self: *ScrollSnaps, id: u64, style: Read) Allocator.Error!void {
        if (style.container) {
            const entry = try self.containers.getOrPut(self.allocator, id);
            if (!entry.found_existing) entry.value_ptr.* = .{};
        } else self.forgetContainer(id);
        if (style.area) try self.areas.put(self.allocator, id, {}) else self.forgetArea(id);
    }

    pub fn forgetContainer(self: *ScrollSnaps, id: u64) void {
        var gone = (self.containers.fetchSwapRemove(id) orelse return).value;
        gone.deinit(self.allocator);
    }

    pub fn forgetArea(self: *ScrollSnaps, id: u64) void {
        _ = self.areas.swapRemove(id);
    }
};

test "an element snaps, and is snapped to, for as long as its style says so" {
    const snaps: *ScrollSnaps = try .create(std.testing.allocator);
    defer snaps.destroy();
    try snaps.read(1, .{ .container = true, .area = false });
    try snaps.read(2, .{ .container = false, .area = true });
    try snaps.read(3, .{ .container = true, .area = true });
    try snaps.containers.getPtr(1).?.aligned[0].append(snaps.allocator, 2);
    try std.testing.expect(snaps.has(1) and snaps.has(2) and snaps.has(3) and !snaps.has(4));
    // What it was snapped to stays when its style is read again.
    try snaps.read(1, .{ .container = true, .area = false });
    try std.testing.expectEqual(@as(usize, 1), snaps.containers.getPtr(1).?.aligned[0].items.len);
    try snaps.read(1, .{ .container = false, .area = false });
    try snaps.read(3, .{ .container = false, .area = true });
    try std.testing.expect(!snaps.has(1) and snaps.has(3));
    try std.testing.expectEqual(@as(usize, 0), snaps.containers.count());
}
