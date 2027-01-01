//! What a captured element of a view transition looked like (CSS View Transitions 1 7.3.1, "capture the image"), kept from the capture to the end of the transition.
//!
//! A display list, and not its pixels: the element's own (`platform.elementList`), with its effects and nothing that is around it, its transform neither, and nothing in it that is captured itself. So a
//! transition that nobody looks at costs a walk over the boxes and no drawing, and it is as sharp in a group that grows. The page goes on meanwhile, and the list holds what it shows of that: the files
//! of its pictures, which are decoded when it is drawn for the first time, a copy of each canvas, and the page's fonts (box_paint.zig `Held`).
const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const box_paint = @import("box_paint.zig");
const layout_source = @import("layout_source.zig");
const page_picture = @import("html").page_picture;
const Named = @import("view_transitions.zig").Named;

/// Puts `elements`, which come in tree order, into the order in which they are painted: that of their groups from then on. Without a renderer they stay as they are.
pub fn sortByPaint(document: *runtime.Instance, elements: []Named) void {
    if (platform.capabilities.layout == .unsupported or elements.len < 2) return;
    const browser = @import("html").layout_reads.shownDocument(document, .place) orelse return;
    const allocator = document.ctx.getAllocator();
    const nodes = allocator.alloc(platform.LayoutNode, elements.len) catch return;
    defer allocator.free(nodes);
    for (nodes, elements) |*node, *one| node.* = layout_source.nodeId(one.element);
    const places = allocator.alloc(u32, elements.len) catch return;
    defer allocator.free(places);
    if (!platform.paintPlaces(browser, layout_source.nodeId(document), nodes, places)) return;
    // (A few dozens at the most: each goes to where it belongs among those before it.)
    for (1..elements.len) |end| {
        var at = end;
        while (at > 0 and places[at - 1] > places[at]) : (at -= 1) {
            std.mem.swap(u32, &places[at - 1], &places[at]);
            std.mem.swap(Named, &elements[at - 1], &elements[at]);
        }
    }
}

/// Whether `element`, which is rendered, has a box that is in one piece. Without a renderer nothing is in pieces.
pub fn isWhole(document: *runtime.Instance, element: *runtime.Instance) bool {
    if (platform.capabilities.layout == .unsupported) return true;
    const reads = @import("html").layout_reads;
    // (One in a drawing has no box of its own.)
    if (reads.isDrawn(element)) return true;
    const browser = reads.shownDocument(document, .place) orelse return true;
    return platform.boxPieces(browser, layout_source.nodeId(document), layout_source.nodeId(element)) == .one;
}

pub const Picture = struct {
    its: page_picture.Picture,
    held: *box_paint.Held,

    /// The picture of `element`, or of the page of a document (page_picture.ofElement), as it is now, or null where nothing paints the page. Called for one after the other, in the order of their groups, while the page stands still. TooLarge: past what the
    /// painter takes (8 million commands or 1 GB), and the transition is skipped.
    pub fn take(allocator: std.mem.Allocator, element: *runtime.Instance) error{ OutOfMemory, TooLarge }!?Picture {
        const document = (@import("interfaces").Node.get_ownerDocument(element) catch null) orelse element;
        const held = try allocator.create(box_paint.Held);
        held.* = .init(allocator);
        errdefer {
            held.deinit();
            allocator.destroy(held);
        }
        const made = page_picture.ofElement(document, element, held, allocator) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return error.TooLarge,
            else => null,
        };
        if (made) |its| return .{ .its = its, .held = held };
        held.deinit();
        allocator.destroy(held);
        return null;
    }

    /// Writes it into `to`, its border box at 0, 0.
    pub fn draw(self: *const Picture, picturing: *box_paint.Picturing, scratch: std.mem.Allocator, to: *platform.display_list.Builder) error{ OutOfMemory, TooLarge }!void {
        return picturing.insert(&self.its.list.list, self.held, scratch, to);
    }

    /// Once, when the transition ends or its document does.
    pub fn deinit(self: *Picture) void {
        self.its.deinit();
        const allocator = self.held.allocator;
        self.held.deinit();
        allocator.destroy(self.held);
        self.* = undefined;
    }
};
