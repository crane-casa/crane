//! A mouse that stands still, and the page that moves under it (GitHub #1030).
//!
//! Pointer Events 4, 3.1.4 "Boundary events caused by layout changes": for a pointing device that did not move
//! "the user agent MUST fire certain boundary events after a layout change that affected the hit test target for
//! the pointer", and "MAY delay the firing". They come with the next update of the rendering, once its layout is
//! made: the pointer's boundary events and the mouse's, and no move; `:hover` follows them. As in Firefox 162, for
//! every change of the layout. (Chrome 160 looks after a scroll, and after the element under the mouse has left the
//! page: wpt-results/lanes/str652/1030-evidence/still.txt.)
//!
//! An element that leaves the page while the pointer is over it hears nothing more. The pointer is over what was
//! around it from then on, and the next element that it is over hears of an over, the same one too: 3.1.3, "If the
//! previousTarget at any point will no longer be connected, update the previousTarget to the nearest still connected
//! parent ..., and set the needsOverEvent flag to true".
//!
//! A button that goes down or up where the mouse stands waits for no update: the page hears first what is under the mouse now (`lookBefore`). Nor does a move
//! away from an element that has left the page.
//!
//! Who has a pointer that stays says so (`Pointer.stays`), and says when it is gone (user_input.pointerGone). Only a
//! page with such a pointer over it is looked at, and only when its boxes or a scroll position changed: it is one of
//! those who wait for a change of the boxes (dom/update_the_rendering.zig).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const platform = @import("platform");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const pointer_point = @import("pointer_point.zig");
const user_input = @import("user_input.zig");

const Instance = runtime.Instance;
const Pointer = user_input.Pointer;

/// The pointers of a Browser that stay over its pages: BORROWED, each until it is gone.
pub const Standing = struct {
    allocator: std.mem.Allocator,
    pointers: std.ArrayListUnmanaged(*Pointer) = .empty,

    pub fn init(allocator: std.mem.Allocator) Standing {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Standing) void {
        for (self.pointers.items) |pointer| pointer.standing = null;
        self.pointers.deinit(self.allocator);
    }
};

fn existing(document: *Instance) ?*Standing {
    return runtime.BrowserScope.ofInstance(document).existing(Standing);
}

/// `pointer` is over `target`, as the layout is now, and no script has run since it was looked at.
pub fn placed(pointer: *Pointer, target: *Instance) void {
    if (platform.capabilities.layout == .unsupported or !pointer.stays) return;
    const document = (interfaces.Node.get_ownerDocument(target) catch null) orelse return;
    if (pointer.standing == null) {
        const standing = runtime.BrowserScope.ofInstance(document).of(Standing) catch return;
        standing.pointers.append(standing.allocator, pointer) catch return;
        pointer.standing = standing;
    }
    pointer.found_in = layout_reads.boxesAround(document);
    waitsFor(document);
}

/// What is at the point of `pointer` in the place of `hit`, on which its driver has put it "whatever lies over it" (user_input.hitTest): of an open picker, or of a page that is laid out otherwise here
/// than in a browser, that may be another element from the start. Null where `hit` itself is there, and for a pointer that was put at a point of the viewport, which is over what is there.
pub fn coverOf(pointer: *const Pointer, hit: *Instance) ?user_input.Weak {
    if (platform.capabilities.layout == .unsupported or !pointer.stays) return null;
    if ((pointer.position orelse return null).from_viewport) return null;
    const document = (interfaces.Node.get_ownerDocument(hit) catch null) orelse return null;
    const found = pointer_point.elementAt(focus.topLevelDocumentOf(document), pointer.point orelse return null) orelse return null;
    return if (found == hit) null else .of(found);
}

/// The pointer is no more.
pub fn gone(pointer: *Pointer) void {
    const standing = pointer.standing orelse return;
    pointer.standing = null;
    for (standing.pointers.items, 0..) |one, i| if (one == pointer) {
        _ = standing.pointers.swapRemove(i);
        break;
    };
}

/// The next change of the boxes of `document`, or of a page around it, is looked at when its task is over.
fn waitsFor(document: *Instance) void {
    layout_reads.asked(document);
    var at = document;
    while (true) {
        dom.refcount.watchRendering(at, true);
        const container = focus.containerOf(at) orelse return;
        at = (interfaces.Node.get_ownerDocument(container) catch null) orelse return;
    }
}

/// Whether a pointer stays over `document`, or over a page in it.
pub fn isOver(document: *Instance) bool {
    if (platform.capabilities.layout == .unsupported) return false;
    const standing = existing(document) orelse return false;
    for (standing.pointers.items) |pointer| if (pointer.isOverPage(document)) return true;
    return false;
}

/// `from`, the element of `document` that a pointer designates, leaves the page, and `to` was around it
/// (dom.pointer_states).
pub fn passedOn(document: *Instance, from: *Instance, to: ?*Instance) void {
    const standing = existing(document) orelse return;
    for (standing.pointers.items) |pointer| pointer.loses(from, to orelse continue);
}

/// HTML's "update the rendering", after the layout of the page of `top` and of those in it is made.
pub fn lookUnder(top: *Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const standing = existing(top) orelse return;
    var i: usize = 0;
    while (i < standing.pointers.items.len) : (i += 1) lookUnderOne(standing.pointers.items[i], top, .{});
}

/// `pointer` is about to be pressed or released where it is, or to go on from there: what a change of the page makes due is heard before that, for no frame may have come
/// since (GitHub #2335).
pub fn lookBefore(pointer: *Pointer, modifiers: user_input.Modifiers) void {
    if (platform.capabilities.layout == .unsupported or pointer.standing == null) return;
    const target = pointer.currentTarget() orelse return;
    const document = (interfaces.Node.get_ownerDocument(target) catch null) orelse return;
    // Nothing moved since it was looked at.
    if (!pointer.needs_over and pointer.found_in != 0 and layout_reads.boxesAround(document) == pointer.found_in) return;
    lookUnderOne(pointer, focus.topLevelDocumentOf(document), modifiers);
}

/// `pointer` is no more over what it was told of last, though nothing has moved.
pub fn look(pointer: *Pointer, modifiers: user_input.Modifiers) void {
    pointer.found_in = 0;
    lookBefore(pointer, modifiers);
}

fn lookUnderOne(pointer: *Pointer, top: *Instance, modifiers: user_input.Modifiers) void {
    // (With no page left to be over, it is over nothing until its next move.)
    const target = pointer.currentTarget() orelse return;
    const document = (interfaces.Node.get_ownerDocument(target) catch null) orelse return;
    if (focus.topLevelDocumentOf(document) != top) return;
    // HTML 6.11.5: while it drags something the page hears of the drag alone, and with a pointer lock of no
    // boundary (Pointer Lock 2). With a button down and no drag it hears of what comes under the pointer (as in both
    // browsers).
    if (pointer.drag != null or pointer.locked() != null) return waitsFor(document);
    const point = pointer.point orelse return;
    const boxes = layout_reads.boxesAround(document);
    if (boxes != 0 and boxes == pointer.found_in and !pointer.needs_over) return waitsFor(document);
    const found = pointer_point.elementAt(top, point) orelse return waitsFor(document);
    if (!pointer.needs_over) if (pointer.lies_over) |cover| if (cover.get() == found) {
        // It lay there when the driver put the pointer on what is under it: nothing has come (GitHub #2382).
        pointer.found_in = layout_reads.boxesAround(document);
        return waitsFor(document);
    };
    user_input.pointerIsOver(pointer, found, modifiers);
    // What the page makes of that is nothing that it is told of: an element that its own `:hover` rule takes from
    // under the pointer would be there again without it, and so on with every update (flicker.txt: neither browser
    // does so).
    const now = pointer.currentTarget() orelse return;
    const its = (interfaces.Node.get_ownerDocument(now) catch null) orelse return;
    _ = layout_reads.layoutBox(now);
    pointer.found_in = layout_reads.boxesAround(its);
}
