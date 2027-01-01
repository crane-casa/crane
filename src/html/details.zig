//! HTML details and summary algorithms shared by input and fragment navigation.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const form_associated = @import("form_associated.zig");

fn isSummary(node: *runtime.Instance) bool {
    const names = dom.node_creation.elementNames(node) orelse return false;
    return std.mem.eql(u8, names.local_name, "summary") and
        std.mem.eql(u8, names.namespace orelse "", "http://www.w3.org/1999/xhtml");
}

/// A summary represents its parent details' legend only when it is the first
/// summary child. Other elements before that summary do not disqualify it.
pub fn isSummaryForParentDetails(element: *runtime.Instance) bool {
    if (!isSummary(element)) return false;
    const parent = form_associated.parentOf(element) orelse return false;
    if (parent.stateAs(interfaces.HTMLDetailsElement.State) == null) return false;
    var child = interfaces.Node.get_firstChild(parent) catch null;
    while (child) |node| : (child = interfaces.Node.get_nextSibling(node) catch null) {
        if (isSummary(node)) return node == element;
    }
    return false;
}

/// Whether `element` is a details element without a summary: it shows a line of its own in the place of one (HTML 4.11.1, "the user agent should provide
/// its own legend"), which opens and closes it, and has the focus for it. In a browser that line is in a shadow tree, whose events come from the element.
pub fn hasOwnLegend(element: *runtime.Instance) bool {
    if (element.stateAs(interfaces.HTMLDetailsElement.State) == null) return false;
    return dom.details_contents.firstSummary(dom.instance_bridge.getNodeBase(element) orelse return false) == null;
}

/// Whether the point (`x`, `y`) of the viewport is on that line of `details`.
pub fn isOnLegend(details: *runtime.Instance, x: f64, y: f64) bool {
    const allocator = details.ctx.allocator;
    const box = (@import("layout_reads.zig").pseudoBox(details, .legend, allocator) catch return false) orelse return false;
    defer allocator.free(box[1]);
    for (box[1]) |rect| if (x >= rect.x and x < rect.x + rect.width and y >= rect.y and y < rect.y + rect.height) return true;
    return false;
}

pub fn installHooks() void {
    dom.ancestor_revealing.install(&reveal);
}

fn flatParent(node: *runtime.Instance) ?*runtime.Instance {
    if (dom.shadow_dom_algorithms.assignedSlotOf(node)) |slot| return slot;
    const parent = form_associated.parentOf(node) orelse return null;
    if (parent.stateAs(interfaces.ShadowRoot.State) != null) return interfaces.ShadowRoot.get_host(parent) catch null;
    if (dom.instance_bridge.getNodeBase(parent)) |base| {
        // Unassigned light children and hidden slot fallback are absent
        // from the flat tree (CSS Scoping 2.1).
        if (base.is_shadow_host) return null;
        if (dom.slot_helpers.slotState(base)) |slot| if (slot.hasAssignedNodes()) return null;
    }
    return parent;
}

fn reveal(target: *runtime.Instance) void {
    revealWithAllocator(target.ctx.allocator, target) catch {};
}

/// HTML 6.1 "ancestor revealing algorithm", given `target`.
pub fn revealWithAllocator(allocator: std.mem.Allocator, target: *runtime.Instance) !void {
    const Pair = struct { element: dom.same_object.Link, hidden_by: enum { until_found, details } };
    // 1-3. What hides it is noted first, for a listener may change the tree. (The target alone is asked what it is: a node that has no attribute may be it.)
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(allocator);
    var ancestor = target;
    while (flatParent(ancestor)) |parent| : (ancestor = parent) {
        if (isHiddenUntilFound(ancestor)) try pairs.append(allocator, .{ .element = .to(ancestor), .hidden_by = .until_found });
        // The details UA shadow tree's second slot contains every child
        // except its first summary. Crane represents those slots implicitly.
        if (parent.stateAs(interfaces.HTMLDetailsElement.State) != null and
            !isSummaryForParentDetails(ancestor) and
            !form_associated.hasAttribute(parent, "open"))
        {
            try pairs.append(allocator, .{ .element = .to(parent), .hidden_by = .details });
        }
    }
    // 4. Each, the innermost first: one that has left the page, or is hidden so no longer, ends it.
    for (pairs.items) |pair| {
        if (!isStillThere(pair.element)) return;
        const element = pair.element.instance;
        switch (pair.hidden_by) {
            .until_found => {
                if (!isHiddenUntilFound(element)) return;
                _ = try dom.fire_event.fire(element, "beforematch", .{ .bubbles = true });
                if (!isStillThere(pair.element) or !isHiddenUntilFound(element)) return;
                dom.element_attributes.remove(element, null, "hidden");
            },
            .details => {
                if (form_associated.hasAttribute(element, "open")) return;
                try dom.element_attributes.set(element, "open", "", .{});
            },
        }
    }
}

fn isStillThere(link: dom.same_object.Link) bool {
    return link.isLive() and (interfaces.Node.get_isConnected(link.instance) catch false);
}

/// The `hidden` attribute of `node`, an HTML element, "in the Hidden Until Found state".
fn isHiddenUntilFound(node: *runtime.Instance) bool {
    if (!form_associated.isElement(node) or node.stateAs(interfaces.HTMLElement.State) == null) return false;
    const data = dom.element_data.of(node) orelse return false;
    return std.ascii.eqlIgnoreCase(dom.element_data.getAttributeValue(data, "hidden", null), "until-found");
}
