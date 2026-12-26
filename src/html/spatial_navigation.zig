//! The low level members of spatial navigation (CSS Spatial Navigation 1, 5.2 and 8.4; GitHub #223): the box a search stays
//! in, the focusable areas in an element, and which of them is next to an element in a direction.
//!
//! No browser has the members. Chrome moves its own focus so where its user turns that on (Blink's spatial_navigation.cc), by
//! the numbers that the draft took over from it, and Safari's engine has an older one (WebKit's page/SpatialNavigation.cpp).
//!
//! Where the draft's steps come out at what nobody can mean, they are read as Blink and the draft's own polyfill do
//! (docs/deviations.md): each place says so.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const scrolling = @import("scrolling.zig");
const visible_area = @import("visible_area.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const Area = visible_area.Area;
pub const Direction = enum { up, down, left, right };

/// Far less than a browser can place a box by (1/64 px in Blink and WebKit): boxes that share an edge do whatever the last digits
/// of two sums are.
const last_digits = 1.0 / 1024.0;

/// getSpatialNavigationContainer(): "the nearest ancestor of the element that is a spatial navigation container, or the document if
/// the nearest spatial navigation container is the viewport". From a shadow tree it goes on with the host; the scroll container
/// that a slot is in is of a tree that the slotted element's page may not know, and is passed over.
pub fn containerAround(node: *Instance) ?*Instance {
    var at = node;
    while (dom.retarget.parentElementOrHost(at)) |around| : (at = around) if (isScrollContainer(around)) return around;
    return documentOf(node);
}

/// 8.2: "spatial navigation containers are established by the viewport of a browsing context, scroll containers".
fn isContainer(node: *Instance) bool {
    return isDocument(node) or isScrollContainer(node);
}

/// Whether the box of `element` scrolls what is in it. (The root's does not: its overflow is the viewport's.)
fn isScrollContainer(element: *Instance) bool {
    const box = layout_reads.layoutBox(element) orelse return false;
    if (!box.flags.scroll_container) return false;
    const document = documentOf(element) orelse return false;
    return (interfaces.Document.get_documentElement(document) catch null) != element;
}

/// "Find focusable areas within `container`", an element or a document, in tree order. OWNED by the caller.
pub fn areasIn(allocator: std.mem.Allocator, container: *Instance, visible_only: bool) ![]*Instance {
    var areas: std.ArrayList(*Instance) = .empty;
    errdefer areas.deinit(allocator);
    const root = dom.instance_bridge.getNodeBase(container) orelse return areas.toOwnedSlice(allocator);
    const region = if (visible_only) insideOf(container) orelse return areas.toOwnedSlice(allocator) else null;
    // 1. "Let focusables be the set of all the focusable areas whose DOM anchor are descendants of C." An element whose box is in
    // several fragments is one area: a page is given nodes.
    var at = dom.refcount.nextInTree(root, root);
    while (at) |node| : (at = dom.refcount.nextInTree(root, node)) {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        const element = node.instance();
        if (!focus.isFocusableArea(element)) continue;
        // 2. "Remove items that have a DOM anchor whose tabindex attribute is set to a negative value."
        if ((focus.tabindexValue(element) orelse 0) < 0) continue;
        // 3 to 5. "Let visibles be the subset of items whose boundary box is at least partly within the inside area of C."
        if (region) |seen| if (!try showsIn(allocator, element, container, seen)) continue;
        try areas.append(allocator, element);
    }
    return areas.toOwnedSlice(allocator);
}

/// Whether a part of `element` is in `region`, the inside area of `container`, that the boxes between the two show. (The step asks for
/// the first alone. The draft's example below focusableAreas() has the second too: what a scroller between them does not show is no
/// visible area.)
fn showsIn(allocator: std.mem.Allocator, element: *Instance, container: *Instance, region: Area) !bool {
    const boxes = try layout_reads.clientRects(element, allocator);
    defer allocator.free(boxes);
    for (boxes) |box| {
        const whole = Area.of(box);
        const shown = visible_area.shownOf(element, whole, if (isDocument(container)) .page else .{ .element = container }, .{}) orelse continue;
        const part = shown.area.within(region) orelse continue;
        // More than an edge of it, where it is more than a line.
        if ((part.right > part.left or whole.right == whole.left) and (part.bottom > part.top or whole.bottom == whole.top)) return true;
    }
    return false;
}

/// spatialNavigationSearch(): what is next to `element` in `direction` in the container around `container`, or itself where it is one, or
/// in the one around `element` with none given; of `candidates` where these are given.
pub fn search(allocator: std.mem.Allocator, element: *Instance, direction: Direction, container: ?*Instance, candidates: ?[]const *Instance) !?*Instance {
    // 2. "Let container be."
    const within = (if (container) |given| (if (isContainer(given)) given else containerAround(given)) else containerAround(element)) orelse return null;
    // 3. "Let areas be."
    const found = if (candidates == null) try areasIn(allocator, within, true) else null;
    defer if (found) |areas| allocator.free(areas);
    // 4. "Return the result of selecting the best candidate among areas within container in direction from the element."
    var choice: Choice = .{ .allocator = allocator, .origin = element, .direction = direction, .box = (try boundaryOf(allocator, element)) orelse return null };
    defer choice.deinit();
    choice.inside = insideOf(element) orelse choice.box;
    for (candidates orelse found.?) |area| if (isIn(area, within)) try choice.consider(area);
    return choice.best();
}

/// "Select the best candidate", from `origin` in `direction`.
const Choice = struct {
    allocator: std.mem.Allocator,
    origin: *Instance,
    direction: Direction,
    /// The boundary box of the origin, and its inside area.
    box: Area,
    inside: Area = undefined,
    /// Whether one of those that are left is an insider: then the others are none.
    has_insider: bool = false,
    /// How far the nearest are, and those that are as far as it.
    distance: f64 = std.math.inf(f64),
    nearest: std.ArrayList(Candidate) = .empty,

    const Candidate = struct { element: *Instance, box: Area };

    fn deinit(self: *Choice) void {
        self.nearest.deinit(self.allocator);
    }

    /// Weighs `area`, each fragment of its box by itself ("in the case of boxes with several box fragments, each box fragment is
    /// considered separately").
    ///
    /// The origin is not one: its box is in its inside area, and every search would end where it began (8.3 step 6 leaves out what the
    /// search is from). Nor is an element around it that is no larger, or the search would go back and forth between the two (Blink's
    /// IsRectInDirection). And step 2, "if candidates contains a single item, return that item", is not taken: with one other button
    /// on a page, that would be next to an element in all four directions.
    fn consider(self: *Choice, area: *Instance) !void {
        if (area == self.origin or !isElement(area)) return;
        const boxes = try layout_reads.clientRects(area, self.allocator);
        defer self.allocator.free(boxes);
        for (boxes) |rect| {
            const box = Area.of(rect);
            // 3. "Let insiders be the subset of candidates", and 4's first branch: only these where there is one.
            if (self.isInsider(box) and !(holds(box, self.box) and isIn(self.origin, area))) {
                if (!self.has_insider) {
                    self.has_insider = true;
                    self.distance = std.math.inf(f64);
                }
                try self.keep(.{ .element = area, .box = box }, self.toEdge(box));
            } else if (!self.has_insider and self.isBeyond(box)) {
                try self.keep(.{ .element = area, .box = box }, self.toBox(box));
            }
        }
    }

    fn keep(self: *Choice, candidate: Candidate, distance: f64) !void {
        if (distance > self.distance + last_digits) return;
        if (distance < self.distance - last_digits) {
            self.nearest.clearRetainingCapacity();
            self.distance = distance;
        }
        try self.nearest.append(self.allocator, candidate);
    }

    /// Step 3: "whose boundary box fully overlaps with inside area of searchOrigin", or partially, with the edge that the direction
    /// comes from past the origin's own.
    fn isInsider(self: *const Choice, box: Area) bool {
        if (holds(self.inside, box)) return true;
        if (!overlap(self.inside, box)) return false;
        return switch (self.direction) {
            .down => box.top > self.box.top + last_digits,
            .up => box.bottom < self.box.bottom - last_digits,
            .left => box.right < self.box.right - last_digits,
            .right => box.left > self.box.left + last_digits,
        };
    }

    /// Step 4, the first branch: how far the edge of `box` is from the edge of the inside area that the direction starts at.
    fn toEdge(self: *const Choice, box: Area) f64 {
        return @abs(switch (self.direction) {
            .down => box.top - self.inside.top,
            .up => box.bottom - self.inside.bottom,
            .left => box.right - self.inside.right,
            .right => box.left - self.inside.left,
        });
    }

    /// The second branch, 1.: "the item doesn't overlap with searchOrigin", and is past the edge that the direction goes to. (On it too:
    /// rows of buttons with nothing between them share their edges.)
    fn isBeyond(self: *const Choice, box: Area) bool {
        if (overlap(self.box, box)) return false;
        return switch (self.direction) {
            .down => box.top >= self.box.bottom - last_digits,
            .up => box.bottom <= self.box.top + last_digits,
            .left => box.right <= self.box.left + last_digits,
            .right => box.left >= self.box.right - last_digits,
        };
    }

    /// The second branch, 2.: "find the shortest distance" from the origin to `box`.
    ///
    /// The bias is that of a box which is not in line with the origin. The draft's words add it to all of them, which would change
    /// nothing; Blink (ComputeDistanceDataForNode) and the polyfill, from whose trials the numbers are, add it to these.
    fn toBox(self: *const Choice, box: Area) f64 {
        const from = self.box;
        const x = between(from.left, from.right, box.left, box.right);
        const y = between(from.top, from.bottom, box.top, box.bottom);
        const sideways = self.direction == .left or self.direction == .right;
        const size = if (sideways) from.bottom - from.top else from.right - from.left;
        const in_line = if (sideways) shared(from.top, from.bottom, box.top, box.bottom) else shared(from.left, from.right, box.left, box.right);
        // "displacement = (absolute distance on the axis orthogonal to dir between P1 and P2 + orthogonalBias) * orthogonalWeight"
        const orthogonal_bias = if (in_line > 0) 0 else size / 2;
        const orthogonal_weight: f64 = if (sideways) 30 else 2;
        const displacement = ((if (sideways) y else x) + orthogonal_bias) * orthogonal_weight;
        // "alignment = alignBias * alignWeight"
        const align_weight = 5;
        const alignment = if (size > 0) in_line / size * align_weight else 0;
        // "distance = euclidean + displacement - alignment - sqrt(Overlap)": and none of those that come here overlaps.
        return std.math.hypot(x, y) + displacement - alignment;
    }

    /// Step 4's last ones: "return the first one in document order, unless its boundary box overlaps with the boundary box of another item
    /// at the same distance, and that item is higher in the CSS painting order. In that case, return that item instead, unless it too is
    /// overlapped with another higher item at the same distance, recursively."
    fn best(self: *const Choice) !?*Instance {
        if (self.nearest.items.len == 0) return null;
        var chosen = self.nearest.items[0];
        for (self.nearest.items[1..]) |other| if (other.element != chosen.element and try isBefore(other.element, chosen.element)) {
            chosen = other;
        };
        // (Each round goes up in the painting order, which has an end.)
        for (0..self.nearest.items.len) |_| {
            chosen = for (self.nearest.items) |other| {
                if (other.element != chosen.element and try self.isAbove(other, chosen)) break other;
            } else return chosen.element;
        }
        return chosen.element;
    }

    /// Whether the two overlap and `one` is painted over `other` where they do: what the page is asked at the middle of that.
    fn isAbove(self: *const Choice, one: Candidate, other: Candidate) !bool {
        if (!overlap(one.box, other.box)) return false;
        const both = one.box.within(other.box) orelse return false;
        const document = documentOf(self.origin) orelse return false;
        const there = try layout_reads.hitTestOf(document, (both.left + both.right) / 2, (both.top + both.bottom) / 2, .all, .of_the_box, self.allocator);
        defer self.allocator.free(there);
        for (there) |element| {
            if (element == one.element) return true;
            if (element == other.element) return false;
        }
        return false;
    }
};

/// "The boundary box" of an element: its border box, one around all of them where it is in several fragments.
fn boundaryOf(allocator: std.mem.Allocator, element: *Instance) !?Area {
    const boxes = try layout_reads.clientRects(element, allocator);
    defer allocator.free(boxes);
    if (boxes.len == 0) return null;
    const box = dom.client_rects.boundingRect(boxes);
    return Area.of(.{ .x = box.x, .y = box.y, .width = box.width, .height = box.height });
}

/// "The inside area" (8.1): a scroll container's optimal viewing region, a document's viewport, any other box's own.
fn insideOf(node: *Instance) ?Area {
    if (isDocument(node)) {
        const width, const height = visible_area.viewportOf(node) orelse return null;
        return Area.size(width, height);
    }
    if (!isScrollContainer(node)) return boundaryOf(node.ctx.allocator, node) catch null;
    const region = scrolling.viewingRegionOf(node) orelse return null;
    return .{ .left = region.left, .top = region.top, .right = region.right, .bottom = region.bottom };
}

/// Whether all of `box` is in `area`.
fn holds(area: Area, box: Area) bool {
    return box.left >= area.left - last_digits and box.right <= area.right + last_digits and box.top >= area.top - last_digits and box.bottom <= area.bottom + last_digits;
}

/// Whether the two have more in common than an edge.
fn overlap(one: Area, other: Area) bool {
    return shared(one.left, one.right, other.left, other.right) > last_digits and shared(one.top, one.bottom, other.top, other.bottom) > last_digits;
}

/// How much of a line both spans have.
fn shared(from: f64, to: f64, other_from: f64, other_to: f64) f64 {
    return @max(0, @min(to, other_to) - @max(from, other_from));
}

/// How far it is from one span to the other, 0 where they meet.
fn between(from: f64, to: f64, other_from: f64, other_to: f64) f64 {
    return @max(0, other_from - to, from - other_to);
}

/// Whether `node` is in `container`, an element or a document, in a shadow tree of an element in it too.
fn isIn(node: *Instance, container: *Instance) bool {
    if (isDocument(container)) return documentOf(node) == container and (dom.instance_bridge.getNodeBase(node) orelse return false).is_connected;
    var at = node;
    while (dom.retarget.parentElementOrHost(at)) |around| : (at = around) if (around == container) return true;
    return false;
}

fn isBefore(one: *Instance, other: *Instance) !bool {
    const preceding = 0x02;
    return (try interfaces.Node.call_compareDocumentPosition(other, one)) & preceding != 0;
}

fn isElement(node: *Instance) bool {
    return (dom.instance_bridge.getNodeBase(node) orelse return false).node_type == NodeBase.ELEMENT_NODE;
}

fn isDocument(node: *Instance) bool {
    return (dom.instance_bridge.getNodeBase(node) orelse return false).node_type == NodeBase.DOCUMENT_NODE;
}

/// The node document, which a document is of itself.
fn documentOf(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    if (base.node_type == NodeBase.DOCUMENT_NODE) return node;
    return if (base.documentIsLive()) base.documentInstance() else null;
}
