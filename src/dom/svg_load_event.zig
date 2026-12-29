//! `load` at an svg element (SVG 2 13.2.1): "the load event on 'svg' elements is only dispatched when all resources in the document have been completely loaded", and "load events do not bubble and are not
//! cancelable".
//!
//! At the outermost ones alone, in tree order, right before the window's: as Blink and WebKit do (SVGDocumentExtensions::DispatchSVGLoadEventToOutermostSVGElements from Document::ImplicitClose). Those two send
//! one at an inner svg element as well, when it is parsed; Gecko sends an inline one its event behind its end tag, and holds the document's load for it (nsHtml5SVGLoadDispatcher). (Read for the design; no code
//! taken.) What comes to the document later gets none, in any of the three.

const std = @import("std");
const element_data = @import("element_data.zig");
const fire_event = @import("fire_event.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const runtime = @import("runtime");
const same_object = @import("same_object.zig");
const svg_lengths = @import("svg_lengths.zig");
const tree_helpers = @import("tree_helpers.zig");

const Link = same_object.Link;

/// "Completely finish loading" of `document`, whose readiness is "complete" and whose window has had no `load` yet.
pub fn fireAll(document: *runtime.Instance) void {
    const base = @import("instance_bridge.zig").getNodeBase(document) orelse return;
    if (!base.documentBits().svg_seen) return;
    const allocator = document.ctx.allocator;
    var found: std.ArrayList(Link) = .empty;
    defer found.deinit(allocator);
    var walk = tree_helpers.ShadowIncludingWalk.init(base);
    while (walk.next()) |node| {
        const data = element_data.ofNode(node) orelse continue;
        if (!data.name.is(.svg, "svg")) continue;
        const svg = node.registeredInstance() orelse continue;
        if (svg_lengths.isOutermostSvg(svg)) found.append(allocator, .to(svg)) catch return;
    }
    // (A listener may take another one away.)
    for (found.items) |link| if (link.isLive()) {
        _ = fire_event.fire(link.instance, "load", .{}) catch {};
    };
}
