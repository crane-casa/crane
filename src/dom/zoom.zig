//! The zoom of an element (CSS Viewport 1 4): "the product of its computed value of zoom and all flat tree ancestors' computed values of zoom."
//! CSSOM View's `currentCSSZoom` answers it, and what is measured in the pixels of the device counts it (Resize Observer 3.4.8).
const std = @import("std");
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
        const parent = engine.flatTreeParentElement(element) orelse return limited(try own(element));
        if (self.parent != parent) {
            self.parent = null;
            self.above = try all(parent);
            self.parent = parent;
        }
        return limited(self.above * try own(element));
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
    const above = product(element) catch return 1;
    const mine = style.get(.zoom);
    return if (is_pseudo and mine == .number) limited(above * mine.number) else above;
}

/// The zoom of `element`; 1 when it is not being rendered.
pub fn of(element: *runtime.Instance) engine.Error!f64 {
    return if (try engine.isBeingRendered(element)) product(element) else 1;
}

fn product(element: *runtime.Instance) engine.Error!f64 {
    return limited(try all(element));
}

fn all(element: *runtime.Instance) engine.Error!f64 {
    var zoom: f64 = 1;
    var at: ?*runtime.Instance = element;
    while (at) |one| : (at = engine.flatTreeParentElement(one)) zoom *= try own(one);
    return zoom;
}

/// No zoom is larger than a million, nor smaller than a millionth, whatever a page says: a length times it is a number that boxes are counted with, and so is one that is divided by it. (The
/// specification says no end, and CSS Values 4 5 has the range of a number "implementation-defined". Chrome 159 and Safari 27.3 have these two; Firefox 162 goes on to Infinity, and measures
/// nothing there. docs/deviations.md.)
fn limited(zoom: f64) f64 {
    return if (std.math.isNan(zoom)) 1 else std.math.clamp(zoom, 1e-6, 1e6);
}

fn own(element: *runtime.Instance) engine.Error!f64 {
    const held = (try engine.computedStyle(element, null)) orelse return 1;
    defer held.release();
    return switch (held.style.get(.zoom)) {
        .number => |zoom| zoom,
        else => 1,
    };
}
