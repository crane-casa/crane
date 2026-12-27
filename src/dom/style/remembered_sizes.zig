//! CSS Sizing 4 5.2.1: the last remembered size of an element whose `contain-intrinsic-size` says `auto`: how large it was, for as long as it skips its contents
//! (5.1; `content-visibility: hidden`), so that what is around it stays where it is (GitHub #1397).
//!
//! - Nothing is kept of a document until a declaration in it says `auto` (css.declarations.Says), or a style does that its
//!   layout reads. From then on its boxes are waited for as a ResizeObserver waits for them (dom.update_the_rendering.boxesAreWaitedFor), since a size is
//!   remembered "at the time that ResizeObserver events are determined and delivered": html.layout_reads.rememberSizes, right before the observers are told.
//! - The layout reads the style of such an element from dom.layout_source, which says here what the style has (`read`) and takes what is remembered from here.
//! - The axes are those of the flow: a box that was 100px wide is 100px high where its text goes from top to bottom (css-sizing/contain-intrinsic-size/auto-006.html).
//!
//! The three engines have a list of the elements too, and look at it at that moment: Gecko one of its own (Document::UpdateLastRememberedSizes, dom/base/Document.cpp;
//! an element is put in and taken out where its frame gets a style, nsIFrame::HandleLastRememberedSize), Blink and WebKit a ResizeObserver of their own
//! (Document::ObserveForIntrinsicSize, core/dom/document.cc; Document::observeForContainIntrinsicSize, dom/Document.cpp). The size is the element's in all three;
//! here it is found by its number, so that nothing is asked of the elements of a document that says nothing of it.
//!
//! An element whose `content-visibility` says `auto` is one of them too, whatever its `contain-intrinsic-size` says (https://github.com/w3c/csswg-drafts/issues/8407;
//! Chrome 160, Firefox 162, Safari 27.3), and beside its size stands whether it is relevant to the user (`Relevance`; html.relevant_contents, GitHub #1396).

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

/// Whether what is in an element whose `content-visibility` says `auto` is laid out, or skipped (CSS Contain 2, 4).
pub const Relevance = struct {
    /// Its style says so, as its layout read it last: else it is as it was, for the day that its style does again.
    applies: bool = false,
    /// Its "proximity to the viewport".
    proximity: enum { not_determined, close, far } = .not_determined,
    /// The focus, the selection or an element of the top layer is in it.
    is_held: bool = false,
    /// It is "currently relevant to the user": null before it was ever looked at, when it is not, and no event has said so.
    current: ?bool = null,

    pub fn isSkipped(self: Relevance) bool {
        return self.applies and !(self.current orelse false);
    }
};

pub const Remembered = struct {
    axes: Axes = .{ .{}, .{} },
    /// The inline axis goes from top to bottom.
    vertical: bool = false,
    /// It has a content box, and does not skip what is in it.
    records: bool = false,
    relevance: Relevance = .{},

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
    /// `content-visibility: auto`, which counts as `auto` on both axes.
    relevance: bool = false,
};

pub const RememberedSizes = struct {
    /// The style engine's, whoever writes here.
    allocator: Allocator,
    /// By the number that the layout has for the element (layout_source.idOf).
    elements: std.AutoArrayHashMapUnmanaged(u64, Remembered) = .empty,
    /// What the document was like when they were gone over last: until it is another, each remembers what it did then, and none left.
    gone_over: ?Moment = null,

    /// How many of them have a `relevance` that applies: no more than there are. And how many of these are relevant by what is in them.
    relevances: usize = 0,
    held: usize = 0,
    /// Which layouts these were looked at in last, and how far they were scrolled (html.layout_reads.boxesAround), 0 before that, and whether what was
    /// found then has not taken effect yet (html.relevant_contents `look`, `settle`).
    looked_at: u64 = 0,
    is_found: bool = false,
    /// How many times they were looked at.
    looks: u32 = 0,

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
        if (!style.auto[0] and !style.auto[1] and !style.relevance) {
            const at = if (self.elements.count() == 0) return null else self.elements.getIndex(id) orelse return null;
            const its = &self.elements.values()[at];
            // One that was looked at is as it was when its style says `auto` again: nothing has said another thing to the page (the three browsers).
            if (its.relevance.current == null) self.forget(at) else {
                self.setApplies(&its.relevance, false);
                its.* = .{ .relevance = .{ .current = false } };
            }
            return null;
        }
        const entry = try self.elements.getOrPut(self.allocator, id);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        const its = entry.value_ptr;
        if (its.relevance.applies != style.relevance) {
            self.setApplies(&its.relevance, style.relevance);
            its.relevance.proximity = .not_determined;
            if (its.relevance.current != null) its.relevance.current = false;
        }
        its.vertical = style.vertical;
        its.records = style.records;
        for (&its.axes, style.auto) |*axis, auto| {
            axis.auto = auto or style.relevance;
            if (!axis.auto) axis.size = null;
        }
        return its;
    }

    /// The `at`th of them is one no more.
    pub fn forget(self: *RememberedSizes, at: usize) void {
        self.setApplies(&self.elements.values()[at].relevance, false);
        self.elements.swapRemoveAt(at);
    }

    /// `its` is one of these.
    fn setApplies(self: *RememberedSizes, its: *Relevance, applies: bool) void {
        if (its.applies == applies) return;
        self.setHeld(its, false);
        its.applies = applies;
        if (applies) self.relevances += 1 else self.relevances -= 1;
    }

    /// `its` is one of these, and something in it makes it relevant, or does no more.
    pub fn setHeld(self: *RememberedSizes, its: *Relevance, is_held: bool) void {
        if (its.is_held == is_held) return;
        its.is_held = is_held;
        if (is_held) self.held += 1 else self.held -= 1;
    }

    /// Whether element `id` skips its contents, whose `content-visibility` says `auto`. One that no layout has read yet does, and one that did not say so when a layout
    /// read it last (`read`).
    pub fn isSkipped(self: *const RememberedSizes, id: u64) bool {
        const its = self.elements.getPtr(id) orelse return true;
        return !its.relevance.applies or its.relevance.isSkipped();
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

test "what an element whose `content-visibility` says `auto` was found to be stays when its style says so no more, and its size does not" {
    const sizes: *RememberedSizes = try .create(std.testing.allocator);
    defer sizes.destroy();
    const auto: Read = .{ .auto = .{ false, false }, .records = false, .vertical = false, .relevance = true };
    try std.testing.expect(sizes.isSkipped(1));
    const its = (try sizes.read(1, auto)).?;
    try std.testing.expect(its.relevance.isSkipped() and its.axes[0].auto and its.axes[1].auto);
    try std.testing.expectEqual(@as(usize, 1), sizes.relevances);
    its.relevance.proximity = .close;
    its.relevance.current = true;
    sizes.setHeld(&its.relevance, true);
    try std.testing.expectEqual(@as(usize, 1), sizes.held);
    its.records = true;
    its.record(30, 10);
    try std.testing.expect(!sizes.isSkipped(1));
    // Without `auto` it is no more than one that nobody sees: no event says so when it is one again.
    const visible: Read = .{ .auto = .{ false, false }, .records = true, .vertical = false };
    try std.testing.expectEqual(@as(?*Remembered, null), try sizes.read(1, visible));
    try std.testing.expectEqual(@as(usize, 0), sizes.relevances);
    try std.testing.expectEqual(@as(usize, 0), sizes.held);
    const again = (try sizes.read(1, auto)).?;
    try std.testing.expect(again.relevance.proximity == .not_determined and again.relevance.current.? == false and again.axes[0].size == null);
    sizes.forget(sizes.elements.getIndex(1).?);
    try std.testing.expectEqual(@as(usize, 0), sizes.relevances);
    try std.testing.expectEqual(@as(usize, 0), sizes.elements.count());
}
