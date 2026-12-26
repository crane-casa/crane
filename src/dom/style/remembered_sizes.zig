//! CSS Sizing 4 5.2.1: the last remembered size of an element whose `contain-intrinsic-size` says `auto`: how large it was, for as long as it skips its contents
//! (5.1; `content-visibility: hidden`), so that what is around it stays where it is (GitHub #1397).
//!
//! - Nothing is kept of a document until a declaration in it says `auto` (css.block_text.mayRemember, css.declarations.Entry.remembers), or a style does that its
//!   layout reads. From then on its boxes are waited for as a ResizeObserver waits for them (dom.update_the_rendering.boxesAreWaitedFor), since a size is
//!   remembered "at the time that ResizeObserver events are determined and delivered": html.layout_reads.rememberSizes, right before the observers are told.
//! - The layout reads the style of such an element from dom.layout_source, which says here what the style has (`read`) and takes what is remembered from here.
//! - The axes are those of the flow: a box that was 100px wide is 100px high where its text goes from top to bottom (css-sizing/contain-intrinsic-size/auto-006.html).
//!
//! The three engines have a list of the elements too, and look at it at that moment: Gecko one of its own (Document::UpdateLastRememberedSizes, dom/base/Document.cpp;
//! an element is put in and taken out where its frame gets a style, nsIFrame::HandleLastRememberedSize), Blink and WebKit a ResizeObserver of their own
//! (Document::ObserveForIntrinsicSize, core/dom/document.cc; Document::observeForContainIntrinsicSize, dom/Document.cpp). The size is the element's in all three;
//! here it is found by its number, so that nothing is asked of the elements of a document that says nothing of it.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The inline and the block axis.
pub const Axes = [2]Axis;

pub const Axis = struct {
    /// Its `contain-intrinsic-*` says `auto`.
    auto: bool = false,
    /// What it was, in px.
    size: ?f64 = null,
};

pub const Remembered = struct {
    axes: Axes = .{ .{}, .{} },
    /// The inline axis goes from top to bottom.
    vertical: bool = false,
    /// It has a content box, and does not skip what is in it.
    records: bool = false,

    /// How large it is now.
    pub fn record(self: *Remembered, width: f64, height: f64) void {
        if (!self.records) return;
        const sizes: [2]f64 = if (self.vertical) .{ height, width } else .{ width, height };
        for (&self.axes, sizes) |*axis, size| if (axis.auto) {
            axis.size = size;
        };
    }
};

/// What the style of an element that has a box says: of the inline and the block axis, and as `Remembered` has it.
pub const Read = struct {
    auto: [2]bool,
    records: bool,
    vertical: bool,
};

pub const RememberedSizes = struct {
    /// The style engine's, whoever writes here.
    allocator: Allocator,
    /// By the number that the layout has for the element (layout_source.idOf).
    elements: std.AutoArrayHashMapUnmanaged(u64, Remembered) = .empty,
    /// What the document was like when they were gone over last: until it is another, each remembers what it did then, and none left.
    gone_over: ?Moment = null,

    pub const Moment = struct {
        /// The layout's number (platform.currentLayout).
        layout: u32,
        /// Moves with every change of the document's tree (refcount.treeVersion).
        tree: u64,
        /// The document is seen: what is around its frame may skip it.
        is_shown: bool,
    };

    pub fn create(allocator: Allocator) Allocator.Error!*RememberedSizes {
        const self = try allocator.create(RememberedSizes);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn destroy(self: *RememberedSizes) void {
        self.elements.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// The layout reads the style of element `id`: what it remembers on the axes that say `auto`, null where neither does. On the others it forgets what it
    /// remembered, at once (Chrome, css-sizing/contain-intrinsic-size/auto-006.html; the text has it at the next update).
    pub fn read(self: *RememberedSizes, id: u64, style: Read) Allocator.Error!?*Remembered {
        if (!style.auto[0] and !style.auto[1]) {
            if (self.elements.count() != 0) _ = self.elements.swapRemove(id);
            return null;
        }
        const entry = try self.elements.getOrPut(self.allocator, id);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        const its = entry.value_ptr;
        its.vertical = style.vertical;
        its.records = style.records;
        for (&its.axes, style.auto) |*axis, auto| {
            axis.auto = auto;
            if (!auto) axis.size = null;
        }
        return its;
    }
};

test "an element remembers its size on the axes that say `auto`, and forgets it where one does not any more" {
    const sizes: *RememberedSizes = try .create(std.testing.allocator);
    defer sizes.destroy();
    const its = (try sizes.read(1, .{ .auto = .{ true, true }, .records = true, .vertical = false })).?;
    try std.testing.expectEqual(@as(?f64, null), its.axes[0].size);
    its.record(100, 50);
    // While it skips its contents it is what it was.
    const held = (try sizes.read(1, .{ .auto = .{ true, true }, .records = false, .vertical = false })).?;
    held.record(7, 8);
    try std.testing.expectEqual(@as(?f64, 100), held.axes[0].size);
    try std.testing.expectEqual(@as(?f64, 50), held.axes[1].size);
    // Of a text from top to bottom the width is the block axis.
    const turned = (try sizes.read(1, .{ .auto = .{ true, true }, .records = true, .vertical = true })).?;
    turned.record(30, 40);
    try std.testing.expectEqual(@as(?f64, 40), turned.axes[0].size);
    const one = (try sizes.read(1, .{ .auto = .{ false, true }, .records = true, .vertical = false })).?;
    try std.testing.expectEqual(@as(?f64, null), one.axes[0].size);
    try std.testing.expectEqual(@as(?f64, 30), one.axes[1].size);
    try std.testing.expectEqual(@as(?*Remembered, null), try sizes.read(1, .{ .auto = .{ false, false }, .records = true, .vertical = false }));
    try std.testing.expectEqual(@as(usize, 0), sizes.elements.count());
}
