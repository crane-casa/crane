//! HTML 15.3.12: the rendered legend of a fieldset, which stands on its border, and whose `display` "is expected to behave as if its computed value was
//! blockified. This does not change the computed value" (GitHub #1630, #1432).
//!
//! So `getComputedStyle()` says what the page does, as in Firefox 162 (Chrome 160 and Safari 27.3 make a block of every legend, where no fieldset is too), and the
//! layout has its box (platform/kit/html_layout/box_tree.zig `Builder.isRendered`). Who else asks whether an element is a block, for the text of a page, asks here.

const runtime = @import("runtime");
const css = @import("css");
const Display = css.style_values.Display;
const ComputedStyle = css.computed_style.ComputedStyle;
const NodeBase = @import("../node_base.zig").NodeBase;
const instance_bridge = @import("../instance_bridge.zig");
const element_data = @import("../element_data.zig");

/// Whether `element` is a fieldset, which acts as a flow-root whatever its `display` says of a list item: it has no marker.
pub fn isFieldset(element: *runtime.Instance) bool {
    const data = element_data.of(element) orelse return false;
    return data.name.is(.html, "fieldset");
}

/// The used `display` of `element`, whose computed style is `style`.
pub fn usedDisplay(element: *runtime.Instance, style: *const ComputedStyle) Display {
    const display = style.display();
    // (One that floats or is positioned is a block already.)
    if (display.box == .none or display.box == .contents or display.isBlockLevel()) return display;
    const node = instance_bridge.getNodeBase(element) orelse return display;
    return if (isRendered(node)) display.blockified() else display;
}

/// Whether `node`, which is neither floated nor out of the flow, is the rendered legend of the fieldset that it is a child of: no legend before it is
/// "in-flow", and has a box.
pub fn isRendered(node: *NodeBase) bool {
    const own = element_data.ofNode(node) orelse return false;
    if (!own.name.is(.html, "legend")) return false;
    const around = element_data.ofNode(node.parent_node orelse return false) orelse return false;
    if (!around.name.is(.html, "fieldset")) return false;
    var it = node.previousElementSibling();
    while (it) |before| : (it = before.previousElementSibling()) {
        const data = element_data.ofNode(before) orelse continue;
        if (!data.name.is(.html, "legend")) continue;
        const held = (@import("engine.zig").computedStyle(before.registeredInstance() orelse continue, null) catch return false) orelse continue;
        defer held.release();
        const box = held.style.display().box;
        const position = held.style.keyword(.position);
        if (box != .none and box != .contents and held.style.keyword(.float) == .none and position != .absolute and position != .fixed) return false;
    }
    return true;
}
