//! Where an SVG element is in its drawing (SVG 2): the svg element that it is in, the element that gives it its viewport, and the element
//! of an svg element's content that has an ID. Each reads the nodes' own links, and makes no object (GitHub #1093).

const std = @import("std");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");
const instance_bridge = @import("instance_bridge.zig");
const svg_use_shadow = @import("svg_use_shadow.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");

const NodeReader = element_data.NodeReader;

/// SVG 2 4.4.1, `ownerSVGElement`: "the nearest ancestor 'svg' element"; null for an outermost svg element.
pub fn ownerSvg(element: *NodeBase) ?*NodeBase {
    return nearest(element, .svg);
}

/// SVG 2 4.4.1, `viewportElement`: "the nearest ancestor element that establishes an SVG viewport"; null for an outermost svg element.
///
/// By 8.8 these are an svg element and "a 'symbol' element that is instanced by a 'use' element". What is in a symbol is drawn in the
/// viewport of the symbol wherever it is drawn, so a symbol is one here whether it is instanced or not, as in Chrome 160 and Safari 27.3;
/// Firefox 162 has the svg element around it, but for an instance.
pub fn viewportProvider(element: *NodeBase) ?*NodeBase {
    return nearest(element, .svg_or_symbol);
}

fn nearest(element: *NodeBase, comptime wanted: enum { svg, svg_or_symbol }) ?*NodeBase {
    const reader = NodeReader.of(runtime.BrowserScope.ofInstance(element.instance())) orelse return null;
    var above = elementAbove(element);
    if (isSvg(reader, element, "svg")) {
        // "The outermost svg element" of its fragment (5.1.3): no SVG element holds it, or a foreignObject does, whose content is no part
        // of the drawing around it ("a new 'svg' element must establish an SVG document fragment", 8.8), as in all three browsers.
        const holder = above orelse return null;
        if (reader.viewOf(holder).name.namespace != .svg or isSvg(reader, holder, "foreignObject")) return null;
    }
    while (above) |node| : (above = elementAbove(node)) {
        if (isSvg(reader, node, "svg") or wanted == .svg_or_symbol and isSvg(reader, node, "symbol")) return node;
    }
    return null;
}

/// The parent, when it is an element. Above the root of a use element's shadow tree is the use element, where its instances are drawn.
pub fn elementAbove(node: *const NodeBase) ?*NodeBase {
    const parent = node.parent_node orelse return null;
    if (parent.node_type == NodeBase.ELEMENT_NODE) return parent;
    return instance_bridge.getNodeBase(svg_use_shadow.useHostOfRoot(parent) orelse return null);
}

fn isSvg(reader: NodeReader, element: *const NodeBase, local_name: []const u8) bool {
    const name = reader.viewOf(element).name;
    return name.namespace == .svg and std.mem.eql(u8, name.local_name, local_name);
}

/// SVG 2 5.13.2, `getElementById(elementId)`: "the first element in tree order, within the 'svg' element's descendants, whose ID is
/// `elementId`, or null if there is no such element". Its tree scope knows its IDs, so that a drawing of any size is not walked (Blink's
/// SVGSVGElement::getElementById asks its scope so).
pub fn elementById(svg: *NodeBase, id: []const u8) ?*NodeBase {
    // No element's ID is the empty string (DOM 4.9).
    if (id.len == 0) return null;
    const known = tree_ordered_map.idElements(svg.getRoot(), id, true) orelse return tree_ordered_map.firstWithIdBelow(svg, id);
    if (known.ordered.len == 0) return ifBelow(svg, known.first orelse return null);
    for (known.ordered) |link| {
        if (ifBelow(svg, link.get() orelse continue)) |found| return found;
    }
    return null;
}

fn ifBelow(svg: *NodeBase, element: *runtime.Instance) ?*NodeBase {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    return if (node != svg and svg.contains(node)) node else null;
}
