//! The zoom of an element (CSS Viewport 1 4): "the product of its computed value of zoom and all flat tree ancestors' computed values of zoom."
//! CSSOM View's `currentCSSZoom` answers it, and what is measured in the pixels of the device counts it (Resize Observer 3.4.8).
const runtime = @import("runtime");
const engine = @import("style/engine.zig");
const hot = @import("invariant").hot;
const NodeBase = @import("node_base.zig").NodeBase;

/// The zoom of elements asked for one after another, with nothing changed between: of the children of one element, what is above them is worked
/// out once.
pub const Reader = struct {
    /// The parent of the element read last, and the zoom of it.
    parent: ?*runtime.Instance = null,
    above: f64 = 1,

    /// The zoom of `element`, which is being rendered.
    pub fn of(self: *Reader, element: *runtime.Instance) engine.Error!f64 {
        const parent = engine.flatTreeParentElement(element) orelse return own(element);
        if (self.parent != parent) {
            self.parent = null;
            self.above = try product(parent);
            self.parent = parent;
        }
        return self.above * try own(element);
    }
};

/// How many px of the page one of `element`'s own is long, for who measures its box: asked of a document that has a `zoom` alone.
pub fn used(element: *runtime.Instance) f64 {
    return usedOf(element, @import("instance_bridge.zig").getNodeBase(element) orelse return 1);
}

/// The same for who has the element's node at hand. (Scripts ask for boxes in loops, and nearly no page has a zoom.)
pub fn usedOf(element: *runtime.Instance, node: *const NodeBase) callconv(hot) f64 {
    const document = node.getNodeDocumentConst() orelse return 1;
    if (!document.documentBitsConst().zoom_laid_out) return 1;
    return product(element) catch 1;
}

/// The same of the box of `element`, or of its pseudo-element's whose own style is `style`, where that is known to be zoomed.
pub fn ofStyle(element: *runtime.Instance, style: *const @import("css").computed_style.ComputedStyle, is_pseudo: bool) f64 {
    const all = product(element) catch return 1;
    const mine = style.get(.zoom);
    return if (is_pseudo and mine == .number) all * mine.number else all;
}

/// The zoom of `element`; 1 when it is not being rendered.
pub fn of(element: *runtime.Instance) engine.Error!f64 {
    return if (try engine.isBeingRendered(element)) product(element) else 1;
}

fn product(element: *runtime.Instance) engine.Error!f64 {
    var zoom: f64 = 1;
    var at: ?*runtime.Instance = element;
    while (at) |one| : (at = engine.flatTreeParentElement(one)) zoom *= try own(one);
    return zoom;
}

fn own(element: *runtime.Instance) engine.Error!f64 {
    const held = (try engine.computedStyle(element, null)) orelse return 1;
    defer held.release();
    return switch (held.style.get(.zoom)) {
        .number => |zoom| zoom,
        else => 1,
    };
}
