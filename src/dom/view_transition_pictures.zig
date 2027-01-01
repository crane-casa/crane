//! What a captured element of a view transition looked like (CSS View Transitions 1 7.3.1, "capture the image"), kept from the capture to the end of the transition.
//!
//! TODO (GitHub #2506): nobody takes one yet. It is to be a display list: the element's own, its border box at 0, 0, its effects and no transform, no effect of what is around it, and nothing in it that is
//! captured itself (view_transitions.isCaptured). It owns what it slices, since the page goes on.
const std = @import("std");
const runtime = @import("runtime");
const Named = @import("view_transitions.zig").Named;

/// Puts `elements`, which come in tree order, into the order in which they are painted: that of their groups from then on.
///
/// TODO (GitHub #2506): they stay in tree order.
pub fn sortByPaint(document: *runtime.Instance, elements: []Named) void {
    _ = .{ document, elements };
}

pub const Picture = struct {
    /// The picture of `element` as it is now, or null where nothing paints the page. Called for one after the other, in the order of their groups, while the page stands still. TooLarge: past what the
    /// painter takes (8 million commands or 1 GB), and the transition is skipped.
    pub fn take(allocator: std.mem.Allocator, element: *runtime.Instance) error{ OutOfMemory, TooLarge }!?Picture {
        _ = .{ allocator, element };
        return null;
    }

    /// Once, when the transition ends or its document does.
    pub fn deinit(self: *Picture) void {
        self.* = undefined;
    }
};
