//! Where a pointer is, and what an event says of it (CSSOM View 10, Pointer Events 4 11.1.1, Pointer Lock 2; GitHub #525).
//!
//! A pointer has one point: in CSS pixels from the origin of the page's viewport, the viewport of the top-level traversable's active
//! document. Each event has that point as its target's document sees it, so an event that leaves a frame says where the pointer went,
//! from that frame. Blink keeps the same one point (PointerEventFactory, WebPointerProperties::PositionInWidget) and converts it for the
//! target's frame (MouseEvent::SetCoordinatesFromWebPointerProperties).
//!
//! The boxes are the renderer's. With no renderer an element is nowhere, and an event's coordinates are 0.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const platform = @import("platform");
const dom = @import("dom");
const focus = @import("focus.zig");
const form_associated = @import("form_associated.zig");
const layout_reads = @import("layout_reads.zig");

const Instance = runtime.Instance;

pub const Point = struct {
    x: f64 = 0,
    y: f64 = 0,

    pub fn plus(a: Point, b: Point) Point {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }

    pub fn minus(a: Point, b: Point) Point {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }

    pub fn pair(a: Point) [2]f64 {
        return .{ a.x, a.y };
    }

    /// The point as an event's `long` attributes have it: the pixel it is in, as in Chrome.
    pub fn pixel(a: Point) [2]i32 {
        return .{ toLong(@floor(a.x)), toLong(@floor(a.y)) };
    }
};

fn toLong(value: f64) i32 {
    return std.math.lossyCast(i32, value);
}

/// How deep frames go here, as in `focus.topLevelDocumentOf`.
const frame_depth = 64;

/// `point` of the viewport of `document` in the page's viewport.
pub fn toPage(document: *Instance, point: Point) Point {
    const at = rectToPage(document, .{ .x = point.x, .y = point.y });
    return .{ .x = at.x, .y = at.y };
}

/// `point` of the page's viewport in that of `document`.
pub fn fromPage(document: *Instance, point: Point) Point {
    const at = rectFromPage(document, .{ .x = point.x, .y = point.y });
    return .{ .x = at.x, .y = at.y };
}

/// `rect` of the viewport of `document` in the page's: the viewport is the content box of its navigable's container, wherever the transforms of
/// the page around have that, and so on outward.
pub fn rectToPage(document: *Instance, rect: platform.Rect) platform.Rect {
    var at = rect;
    var current = document;
    for (0..frame_depth) |_| {
        const container = focus.containerOf(current) orelse break;
        at = outOfContentBox(container, at) orelse break;
        current = ownerDocument(container) orelse break;
    }
    return at;
}

/// The other way.
pub fn rectFromPage(document: *Instance, rect: platform.Rect) platform.Rect {
    return fromPageIn(document, rect, frame_depth);
}

fn fromPageIn(document: *Instance, rect: platform.Rect, frames: usize) platform.Rect {
    if (frames == 0) return rect;
    const container = focus.containerOf(document) orelse return rect;
    const around = fromPageIn(ownerDocument(container) orelse return rect, rect, frames - 1);
    return intoContentBox(container, around) orelse around;
}

/// Where the page's viewport starts on the screen: its window's place, under what the window has above its viewport (as Chrome says it,
/// whose toolbar is there).
pub fn screenOrigin(document: *Instance) Point {
    const window = (interfaces.Document.get_defaultView(focus.topLevelDocumentOf(document)) catch null) orelse return .{};
    const above = (interfaces.Window.get_outerHeight(window) catch 0) - (interfaces.Window.get_innerHeight(window) catch 0);
    return .{
        .x = @floatFromInt(interfaces.Window.get_screenX(window) catch 0),
        .y = @floatFromInt((interfaces.Window.get_screenY(window) catch 0) + @max(above, 0)),
    };
}

/// Whether `element` has a box with a size: a point of any other is nowhere in it. (Without a layout nobody knows, and each may have one.)
pub fn hasSize(element: *Instance) bool {
    if (platform.capabilities.layout == .unsupported) return true;
    const box = borderBox(element) orelse return false;
    return box.width != 0 and box.height != 0;
}

/// WebDriver "in-view center point" of `element`, in the page's viewport: the middle of what its document's viewport shows of its first
/// box that has a size, or of that box when nothing of it is shown. Null when it has no box.
pub fn centreOf(element: *Instance) ?Point {
    const document = ownerDocument(element) orelse return null;
    const box = borderBox(element) orelse return null;
    var left, var right = .{ box.x, box.x + box.width };
    var top, var bottom = .{ box.y, box.y + box.height };
    if (interfaces.Document.get_defaultView(document) catch null) |window| {
        const width: f64 = @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0);
        const height: f64 = @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0);
        if (right > 0 and bottom > 0 and left < width and top < height) {
            left, right = .{ @max(left, 0), @min(right, width) };
            top, bottom = .{ @max(top, 0), @min(bottom, height) };
        }
    }
    const centre: Point = .{ .x = @floor((left + right) / 2), .y = @floor((top + bottom) / 2) };
    return toPage(document, centre);
}

/// The topmost element at `point` of the page whose top-level document is `document`, going on into the frame that is there: null with no
/// renderer, and where there is nothing.
pub fn elementAt(document: *Instance, point: Point) ?*Instance {
    return elementOf(document, point, .pointer);
}

/// `elementAt` among `targets`.
pub fn elementOf(document: *Instance, point: Point, targets: platform.HitTargets) ?*Instance {
    if (platform.capabilities.layout == .unsupported) return null;
    var current = document;
    var at = point;
    var found: ?*Instance = null;
    for (0..frame_depth) |_| {
        const allocator = current.ctx.allocator;
        const hits = layout_reads.hitTestOf(current, at.x, at.y, targets, .shown_in, allocator) catch return found;
        defer allocator.free(hits);
        // A frame's root is under its whole viewport.
        const hit = if (hits.len != 0) hits[0] else (if (found == null) null else interfaces.Document.get_documentElement(current) catch null) orelse return found;
        found = hit;
        if (!isFrame(hit)) return inImageMap(hit, at);
        const inner = focus.contentDocumentOf(hit) orelse return hit;
        const inside = intoContentBox(hit, .{ .x = at.x, .y = at.y }) orelse return hit;
        at = .{ .x = inside.x, .y = inside.y };
        // On its border or in its padding.
        if (at.x < 0 or at.y < 0) return hit;
        if (layout_reads.contentBox(hit)) |box| if (at.x >= box.content.width or at.y >= box.content.height) return hit;
        current = inner;
    }
    return found;
}

/// What is at `point` of the viewport of its document where `hit` is the topmost element: of an image with an image map the area that has
/// the point, and any other element itself (HTML 4.8.14 "image maps": events are "first fired to the top-most shape covering the point ...,
/// or to the image element itself, if there is no shape covering that point"; GitHub #1282).
pub fn inImageMap(hit: *Instance, point: Point) *Instance {
    if (!form_associated.isElementNamed(hit, "img")) return hit;
    const user_input = @import("user_input.zig");
    const map = user_input.imageMapOf(hit) orelse return hit;
    // A shape is measured from the image itself, in the size that it has where nothing turns or scales it.
    const inside = intoContentBox(hit, .{ .x = point.x, .y = point.y }) orelse return hit;
    const box = layout_reads.contentBox(hit) orelse return hit;
    return user_input.areaOf(map, .{ inside.x, inside.y }, .{ box.content.width, box.content.height }) orelse hit;
}

fn isFrame(element: *Instance) bool {
    return form_associated.isElementNamed(element, "iframe") or form_associated.isElementNamed(element, "frame") or form_associated.isElementNamed(element, "object");
}

/// Whether `point` of the page's viewport is outside the border box of `element`: false for one that has none.
pub fn isOutside(element: *Instance, point: Point) bool {
    if (platform.capabilities.layout == .unsupported) return false;
    const at = into(element, fromPage(ownerDocument(element) orelse return false, point)) orelse return false;
    const size = (layout_reads.boxSize(element) orelse return false).offset;
    return at.x < 0 or at.y < 0 or at.x >= size.width or at.y >= size.height;
}

/// A point of its document's viewport as `target` sees it.
pub const Relative = struct {
    /// From the padding edge of the target's box (CSSOM View 10, offsetX and offsetY), of the outermost svg's for an element in one, as in
    /// all three browsers.
    offset: Point,
    /// From the layer it is in (Pointer Events 4 11.1.1, layerX and layerY): the border edge of the nearest positioned element, itself
    /// among them. Null when there is none: the page's origin is the layer's then.
    layer: ?Point,
};

/// `client`, a point of the viewport of `target`'s document, relative to `target`. Null when it has no box.
pub fn relativeTo(target: *Instance, client: Point) ?Relative {
    if (platform.capabilities.layout == .unsupported) return null;
    const base = dom.instance_bridge.getNodeBase(target) orelse return null;
    if (base.node_type != dom.NodeBase.ELEMENT_NODE) return null;
    // CSSOM View: update style first, as browsers do.
    dom.style.engine.updateStyleForRead(target);
    const element = outermostSvg(target) orelse target;
    const own = into(element, client) orelse return null;
    const edge: Point = if (layout_reads.boxSize(element)) |size| .{ .x = size.client.x, .y = size.client.y } else .{};
    var layer: ?Point = null;
    var at: ?*Instance = target;
    while (at) |ancestor| : (at = dom.style.engine.flatTreeParentElement(ancestor)) {
        if (!isPositioned(ancestor)) continue;
        layer = into(ancestor, client);
        break;
    }
    return .{ .offset = own.minus(edge), .layer = layer };
}

fn outermostSvg(element: *Instance) ?*Instance {
    var found: ?*Instance = null;
    var at: ?*Instance = element;
    while (at) |ancestor| : (at = interfaces.Node.get_parentElement(ancestor) catch null) {
        const data = dom.element_data.of(ancestor) orelse break;
        if (!std.mem.eql(u8, data.namespaceSlice() orelse "", "http://www.w3.org/2000/svg")) break;
        if (std.mem.eql(u8, data.localName(), "svg")) found = ancestor;
    }
    return found;
}

fn isPositioned(element: *Instance) bool {
    const held = (dom.style.computedStyle(element, null) catch return false) orelse return false;
    defer held.release();
    return held.style.keyword(.position) != .static;
}

/// Where the content box of `container` starts in its border box. (By its border, and not by its client box: that of a field of one line begins behind its padding.)
fn contentStart(container: *Instance) ?Point {
    const used = layout_reads.usedBox(container, .none) orelse return null;
    const inner = layout_reads.contentBox(container) orelse return null;
    // (Top, right, bottom, left.)
    return .{ .x = used.border[3] + inner.content.x, .y = used.border[0] + inner.content.y };
}

/// `rect` of the viewport of `container`'s document from the corner of its content box: what a frame's own page has there. Null where it has no
/// box, and where nothing of it can be seen.
pub fn intoContentBox(container: *Instance, rect: platform.Rect) ?platform.Rect {
    const start = contentStart(container) orelse return null;
    var at = layout_reads.mapRect(container, rect, .into) orelse return null;
    at.x -= start.x;
    at.y -= start.y;
    return at;
}

/// The other way: `rect` of a frame's page in the page around it.
pub fn outOfContentBox(container: *Instance, rect: platform.Rect) ?platform.Rect {
    const start = contentStart(container) orelse return null;
    return layout_reads.mapRect(container, .{ .x = start.x + rect.x, .y = start.y + rect.y, .width = rect.width, .height = rect.height }, .out_of);
}

/// `point` of the viewport of `element`'s document from the corner of its border box, as if nothing were transformed.
pub fn into(element: *Instance, point: Point) ?Point {
    const at = layout_reads.mapRect(element, .{ .x = point.x, .y = point.y }, .into) orelse return null;
    return .{ .x = at.x, .y = at.y };
}

/// The first of the element's boxes in its document's viewport.
fn borderBox(element: *Instance) ?platform.Rect {
    const allocator = element.ctx.allocator;
    const rects = layout_reads.clientRects(element, allocator) catch return null;
    defer allocator.free(rects);
    // The text takes "the first DOMRect" (WebDriver 12.1). That of a link with a block in it is the line before the block, which is empty: the middle of that is
    // outside of the link, so Chrome 159 (chromedriver) and Firefox 162 go on to the first one that has a size. Safari 27.3 was not asked.
    for (rects) |rect| if (rect.width != 0 and rect.height != 0) return rect;
    return if (rects.len != 0) rects[0] else null;
}

pub fn ownerDocument(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    return if (base.documentIsLive()) base.documentInstance() else null;
}
