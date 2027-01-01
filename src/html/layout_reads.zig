//! An element's box, read from the renderer (docs/platform-protocol.md 6.9).
//!
//! Crane never computes a box itself (D3, the user 2026-11-09): every box a
//! geometry member reports is a READ on the rendering engine the compiled-in
//! platform plugs in, and with no `layout` capability no element has one. The
//! reads live here, once, so every member that asks gets the same box:
//! Element's client and bounding rects and client sizes, IntersectionObserver's
//! targetRect and ResizeObserver's sizes (GitHub #281, #320; [ruling
//! survey1-18]), HTMLElement's offset metrics, and the hit test that
//! elementFromPoint, elementsFromPoint and CDP Input at a point read
//! (GitHub #511).
//!
//! What is inside an `<svg>` is not the renderer's: it gives the outermost svg
//! element a box, as it does an image, and where the shapes are in it is SVG's
//! own arithmetic, from that box on (dom.svg_geometry; GitHub #1096). The reads
//! here ask that for an element in a drawing (`isDrawn`), and the renderer for
//! every other. (In an SVG document the HTML renderer lays the shapes out as if
//! they were words, and what it says of them is no place either.)
//!
//! No read is compiled into a build whose platform has no `layout`
//! capability (`-Dplatform-without=layout`; every built-in platform has the
//! HTML headless renderer's since GitHub #511): the branches that ask the
//! renderer are comptime-dead there, as the protocol's own gate requires.

const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const dom = @import("dom");
const interfaces = @import("interfaces");
const platform_state = @import("platform_state.zig");
const caret_view = @import("caret_view.zig");
const focus = @import("focus.zig");
const field_caret = @import("field_caret.zig");
const scroll_snap = @import("scroll_snap.zig");
const navigator_reports = @import("navigator/reported.zig");
const host_overrides = @import("html_core").window.host_overrides;
const hot = @import("invariant").hot;

pub const Rect = platform.Rect;
pub const BoxMetrics = platform.BoxMetrics;

/// `element`'s object, for a direct member that reads its box
/// (codegen/direct_members.zig): a box read runs no script and makes no
/// object, so a member that asks nothing else is one. But CSSOM View's reads
/// are of an up-to-date style, and an update starts the transitions and the
/// animations the document declares, which does both: that read is the generic
/// callback's (dom.style.engine.updateStyleForRead).
pub fn measured(element: *const dom.NodeBase) error{AskGeneric}!*runtime.Instance {
    if (dom.style.engine.waitsForStyle(element)) return error.AskGeneric;
    return @constCast(element).instance();
}

/// The element's client rects in content order - CSSOM View's getClientRects()
/// steps 2-3, a border-area rect per box fragment, or the SVG layout box's
/// bounding box - owned by the caller (free with `allocator`). Empty when the
/// element has no box: always, with no renderer, and for an element that is
/// not connected, which no document lays out, or whose document is not its
/// Window's (a document with no browsing context renders nothing: Blink
/// makes no LayoutObject for it), or whose realm has no platform state.
pub fn clientRects(element: *runtime.Instance, allocator: std.mem.Allocator) ![]const Rect {
    if (platform.capabilities.layout == .unsupported) {
        return &.{};
    } else {
        const browser, const document = laidOut(element, .place) orelse return &.{};
        if (isDrawn(element)) return drawnRect(element, .{}, allocator);
        return platform.clientRects(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element), allocator);
    }
}

/// Whether `element` is an SVG element with an svg element around it.
pub fn isDrawn(element: *runtime.Instance) bool {
    const data = dom.element_data.of(element) orelse return false;
    if (data.name.namespace != .svg) return false;
    return dom.svg_fragments.ownerSvg(dom.instance_bridge.getNodeBase(element) orelse return false) != null;
}

/// `clientRects`, and of an element in a drawing with its stroke: where the
/// element is seen, for an IntersectionObserver.
pub fn seenRects(element: *runtime.Instance, allocator: std.mem.Allocator) ![]const Rect {
    if (platform.capabilities.layout == .unsupported) return &.{};
    return if (isDrawn(element)) drawnRect(element, .{ .stroke = true }, allocator) else clientRects(element, allocator);
}

/// The one rectangle of an element that is in a drawing, or none.
fn drawnRect(element: *runtime.Instance, parts: dom.svg_geometry.Parts, allocator: std.mem.Allocator) ![]const Rect {
    const inside = (try drawingOf(element, allocator)) orelse return &.{};
    defer inside.deinit();
    const box = (try inside.drawing.pageBoxOf(inside.node, parts)) orelse return &.{};
    const out = try allocator.alloc(Rect, 1);
    out[0] = .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
    return out;
}

/// The drawing that an SVG element is in, and its node there.
pub const Inside = struct {
    drawing: *dom.svg_geometry.Drawing,
    node: *dom.NodeBase,

    pub fn deinit(self: Inside) void {
        self.drawing.end();
    }
};

/// The drawing around `element`, an SVG element that is in one, for one read,
/// as the renderer places it: null for any other element, and for one in a drawing
/// that has no box. The outermost svg element is in its own.
pub fn drawingOf(element: *runtime.Instance, allocator: std.mem.Allocator) std.mem.Allocator.Error!?Inside {
    if (platform.capabilities.layout == .unsupported) return null;
    const node = dom.instance_bridge.getNodeBase(element) orelse return null;
    const data = dom.element_data.of(element) orelse return null;
    if (data.name.namespace != .svg) return null;
    const svg = dom.svg_geometry.outermostOf(node) orelse return null;
    const element_around = svg.registeredInstance() orelse return null;
    const place, const seen = (try placeOf(element_around, allocator)) orelse return null;
    const drawing = (try dom.svg_geometry.Drawing.begin(allocator, svg, place, &drawing_host)) orelse return null;
    drawing.seen = seen;
    return .{ .drawing = drawing, .node = node };
}

/// How wide and how high the reference box is that the transform of `element` is by, in
/// a drawing that has a box (CSS Transforms 1 7): null of the svg element that this is
/// the box of, and of any element that is in none.
pub fn referenceBoxOf(element: *runtime.Instance) ?[2]f64 {
    const inside = (drawingOf(element, element.ctx.allocator) catch return null) orelse return null;
    defer inside.deinit();
    if (inside.node == inside.drawing.svg) return null;
    return inside.drawing.referenceSize(inside.node) catch null;
}

/// `drawingOf`, and also of an SVG element that no renderer places, in no
/// document or not displayed: what an outline needs no place for.
pub fn shapeOf(element: *runtime.Instance, allocator: std.mem.Allocator) std.mem.Allocator.Error!?Inside {
    if (try drawingOf(element, allocator)) |inside| return inside;
    const node = dom.instance_bridge.getNodeBase(element) orelse return null;
    const svg = dom.svg_geometry.outermostOf(node) orelse node;
    return .{ .drawing = (try dom.svg_geometry.Drawing.beginAlone(allocator, svg, &drawing_host)) orelse return null, .node = node };
}

/// The elements of `svg`, an svg element, of which some or all is within `rect` (SVG 2 5.13.2; dom.svg_geometry `elementsIn`), into `out`, a list of
/// `allocator`'s. None of a drawing that is not rendered.
pub fn elementsWithin(svg: *runtime.Instance, rect: dom.svg_geometry.Rect, part: dom.svg_geometry.Drawing.Part, allocator: std.mem.Allocator, out: *std.ArrayList(*dom.NodeBase)) std.mem.Allocator.Error!void {
    const inside = (try drawingOf(svg, allocator)) orelse return;
    defer inside.deinit();
    try inside.drawing.elementsIn(allocator, inside.node, rect, part, out);
}

/// The letters of an element of a drawing's text, for as long as the read of the drawing goes on.
pub const InText = struct {
    inside: Inside,
    letters: dom.svg_text.Letters,

    pub fn deinit(self: InText) void {
        self.inside.deinit();
    }
};

/// The letters of `element`, a text content element of SVG (SVG 2 11.13.1), in a drawing that the renderer places. Null for one that is not
/// rendered.
pub fn lettersOf(element: *runtime.Instance, allocator: std.mem.Allocator) std.mem.Allocator.Error!?InText {
    const inside = (try drawingOf(element, allocator)) orelse return null;
    errdefer inside.deinit();
    const letters = (try inside.drawing.lettersOf(inside.node)) orelse {
        inside.deinit();
        return null;
    };
    return .{ .inside = inside, .letters = letters };
}

/// The content box of `svg` on the page, or null where it has no box. Where it, or a box around it, is transformed, from the corner of its border
/// box, and what takes that to the page: of a transform in space, how it is at that corner.
fn placeOf(svg: *runtime.Instance, allocator: std.mem.Allocator) std.mem.Allocator.Error!?struct { dom.svg_geometry.Rect, ?dom.svg_geometry.Matrix } {
    const browser, const document = laidOut(svg, .place) orelse return null;
    const id = dom.layout_source.nodeId(svg);
    const box = platform.usedBox(browser, dom.layout_source.nodeId(document), id) orelse return null;
    const rects = platform.clientRects(browser, dom.layout_source.nodeId(document), id, allocator) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer allocator.free(rects);
    if (rects.len == 0) return null;
    var place: dom.svg_geometry.Rect = .{ .x = box.border[3] + box.padding[3], .y = box.border[0] + box.padding[0], .width = box.content.width, .height = box.content.height };
    var seen: [3]platform.Rect = undefined;
    for (&seen, [_]platform.Rect{ .{}, .{ .x = 1 }, .{ .y = 1 } }) |*at, point| at.* = platform.mapRect(browser, dom.layout_source.nodeId(document), id, point, .out_of) orelse return null;
    const corner, const across, const down = seen;
    // (A drawing is in px of its own, and what takes those to the page has its zoom.)
    const zoom = dom.zoom.used(svg);
    const steps = [_]f64{ (across.x - corner.x) * zoom, (across.y - corner.y) * zoom, (down.x - corner.x) * zoom, (down.y - corner.y) * zoom };
    if (zoom != 1) place = .{ .x = place.x / zoom, .y = place.y / zoom, .width = place.width / zoom, .height = place.height / zoom };
    for (steps, [_]f64{ 1, 0, 0, 1 }) |step, plain| {
        if (@abs(step - plain) > 1e-9) return .{ place, .{ .a = steps[0], .b = steps[1], .c = steps[2], .d = steps[3], .e = corner.x, .f = corner.y } };
    }
    place.x += rects[0].x;
    place.y += rects[0].y;
    return .{ place, null };
}

pub const drawing_host: dom.svg_geometry.Host = .{ .measureText = &measureText };

/// How far the letters of a style go (protocol 6.9 measureText), in the Browser of `svg`. Null with no renderer.
fn measureText(svg: *runtime.Instance, style: *const platform.LayoutStyle, text: []const u8, advances: []f64) ?platform.TextMeasure {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        return platform.measureText(platform_state.of(svg.ctx) orelse return null, style, text, advances);
    }
}

/// Hands SVG's conditions the languages of the user, once, at process start.
pub fn installHooks() void {
    dom.svg_conditions.install(&prefersLanguage);
}

/// SVG 2 5.6.5, "to evaluate the systemLanguage attribute", steps 4 to 6 for
/// one of its tags (dom.svg_conditions): "if tag is an ASCII case-insensitive match for user-lang",
/// or "if user-lang is an ASCII case-insensitive prefix of tag and the code
/// point in tag immediately following the prefix is U+002D HYPHEN-MINUS".
fn prefersLanguage(element: *runtime.Instance, tag: []const u8) bool {
    const allocator = element.ctx.allocator;
    var list = languages: {
        if (navigator_reports.tabOverrides(element.ctx)) |overrides| {
            if (overrides.languages(allocator) catch null) |list| break :languages list;
        }
        break :languages host_overrides.platformLanguages(allocator) catch return false;
    };
    defer list.deinit(allocator);
    for (list.tags) |language| {
        if (tag.len < language.len or !std.ascii.eqlIgnoreCase(tag[0..language.len], language)) continue;
        if (tag.len == language.len or tag[language.len] == '-') return true;
    }
    return false;
}

/// The element's layout box (offset, client and scroll metrics), or null when
/// it has none - always, with no renderer.
pub fn layoutBox(element: *runtime.Instance) ?BoxMetrics {
    if (platform.capabilities.layout == .unsupported) return null;
    return layoutBoxOf(element, dom.instance_bridge.getNodeBase(element) orelse return null);
}

/// `layoutBox` for who has `element`'s node already, as a direct member does: the way from the
/// object to its node is not gone again.
pub fn layoutBoxOf(element: *runtime.Instance, node: *const dom.NodeBase) ?BoxMetrics {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOutNode(node, .size) orelse return null;
        return platform.layoutBox(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element));
    }
}

/// Whether the element has a box that is shown. The reads around this one
/// also answer for an element in contents that something skips - `content-
/// visibility: hidden`, a closed details - with the geometry it would have,
/// for script that asks for it (CSS Contain 2 4); what Crane does by itself
/// where an element is asks this first: nothing skipped is observed, loaded
/// when it comes near, or captured. Nor is anything in the document of a frame
/// that is skipped, or in one of those.
pub fn isShown(element: *runtime.Instance) bool {
    if (platform.capabilities.layout == .unsupported) {
        return false;
    } else {
        const browser, const document = laidOut(element, .size) orelse return false;
        if (!dom.style.documentIsShown(document)) return false;
        if (!isDrawn(element)) return platform.isRendered(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element));
        // Of what is inside an svg element that is shown.
        const found = (drawingOf(element, element.ctx.allocator) catch return false) orelse return false;
        defer found.deinit();
        if (!platform.isRendered(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(found.drawing.svg.instance()))) return false;
        return found.drawing.isShown(found.node) catch false;
    }
}

/// The element's box's sizes - its border box's (offsetWidth and
/// offsetHeight) and its client box (clientTop, clientLeft, clientWidth,
/// clientHeight) - or null when it has none, as `layoutBox`. The renderer
/// answers them with no position, offsetParent or scroll extent (protocol
/// 6.9 boxSize; GitHub #585): a size read needs none.
pub fn boxSize(element: *runtime.Instance) ?platform.BoxSize {
    if (platform.capabilities.layout == .unsupported) return null;
    return boxSizeOf(element, dom.instance_bridge.getNodeBase(element) orelse return null);
}

/// A length in px as a `long`: the nearest, as Blink's HTMLElement::offset* round their LayoutUnit (Element::OffsetLeft and siblings call
/// AdjustForAbsoluteZoom::AdjustLayoutUnit then Round). Of two that are as near the one that is farther from 0; the last one there is where it goes past that, and 0 for what is no length.
///
/// (Not `@round`, a call of some hundred instructions where the processor is any x86-64, which is a tenth of what a read of `offsetWidth` takes.)
pub fn wholePx(value: f64) callconv(hot) i32 {
    // (What is no number is less than none.)
    if (!(@abs(value) < 1 << 31)) return farPx(value);
    const whole: i64 = @intFromFloat(value);
    const rest = value - @as(f64, @floatFromInt(whole));
    return std.math.lossyCast(i32, whole + @intFromBool(rest >= 0.5) - @intFromBool(rest <= -0.5));
}

noinline fn farPx(value: f64) i32 {
    if (!std.math.isFinite(value)) return 0;
    return if (value < 0) std.math.minInt(i32) else std.math.maxInt(i32);
}

test "a length in whole px is the nearest one" {
    const slow = struct {
        fn of(value: f64) i32 {
            if (!std.math.isFinite(value)) return 0;
            return @intFromFloat(std.math.clamp(@round(value), @as(f64, std.math.minInt(i32)), @as(f64, std.math.maxInt(i32))));
        }
    };
    const least: f64 = std.math.minInt(i32);
    const most: f64 = std.math.maxInt(i32);
    for ([_]f64{ 0, 0.5, 0.49999999999999994, 1.5, 2.5, 7.999, most, most + 0.5, most + 0.4, most + 1, least, least - 0.5, least - 1, 1e300, std.math.inf(f64), std.math.nan(f64), std.math.floatTrueMin(f64) }) |size| {
        for ([_]f64{ size, -size }) |value| try std.testing.expectEqual(slow.of(value), wholePx(value));
    }
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    for (0..100_000) |i| {
        const value: f64 = if (i & 1 == 0) @bitCast(random.int(u64)) else @as(f64, @floatFromInt(random.int(i33))) / @as(f64, if (i & 2 == 0) 2 else 64);
        errdefer std.debug.print("{d}\n", .{value});
        try std.testing.expectEqual(slow.of(value), wholePx(value));
    }
}

/// `boxSize` for who has `element`'s node already (`layoutBoxOf`), in px of the element's own: a `zoom` has one of these as several of the page (dom.zoom).
pub fn boxSizeOf(element: *runtime.Instance, node: *const dom.NodeBase) ?platform.BoxSize {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOutNode(node, .size) orelse return null;
        const size = platform.boxSize(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element)) orelse return null;
        // (Scripts ask for boxes in loops, and nearly no page has a zoom.)
        if (dom.node_base.ofState(document.state).documentBitsConst().zoom_laid_out) return ownPx(element, node, size);
        return size;
    }
}

noinline fn ownPx(element: *runtime.Instance, node: *const dom.NodeBase, size: platform.BoxSize) platform.BoxSize {
    const zoom = dom.zoom.usedOf(element, node);
    const client = size.client;
    return .{
        .offset = .{ .width = size.offset.width / zoom, .height = size.offset.height / zoom },
        .client = .{ .x = client.x / zoom, .y = client.y / zoom, .width = client.width / zoom, .height = client.height / zoom },
    };
}

/// The element's content box, in its padding box, and its border box's size -
/// an img's width and height, a ResizeObserver's boxes (protocol 6.9 contentBox;
/// GitHub #875) - or null when it has none, as `layoutBox`.
pub fn contentBox(element: *runtime.Instance) ?platform.ContentBox {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(element, .size) orelse return null;
        if (!isDrawn(element)) return platform.contentBox(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element));
        // An element in a drawing "that does not have an associated CSS layout
        // box" has its bounding box for both (Resize Observer 3.4.8).
        const inside = (drawingOf(element, element.ctx.allocator) catch return null) orelse return null;
        defer inside.deinit();
        const box = (inside.drawing.boxOf(inside.node, .{}) catch return null) orelse return null;
        return .{ .offset = .{ .width = box.width, .height = box.height }, .content = .{ .width = box.width, .height = box.height }, .inline_box = false };
    }
}

/// The used values of the element's box, or of its pseudo-element's: its size,
/// margins, borders, paddings and insets in px (protocol 6.9 usedBox; GitHub
/// #710). Null when it has none, as `layoutBox`, and for an element in a
/// drawing: none of these is for it.
pub fn usedBox(element: *runtime.Instance, pseudo: dom.layout_source.Pseudo) ?platform.UsedBox {
    return usedBoxOf(element, dom.layout_source.idOf(element, pseudo));
}

/// ... of `box`, which is the element's or one of a pseudo-element of it.
pub fn usedBoxOf(element: *runtime.Instance, box: platform.LayoutNode) ?platform.UsedBox {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(element, .size) orelse return null;
        if (isDrawn(element)) return null;
        return platform.usedBox(browser, dom.layout_source.nodeId(document), box);
    }
}

/// How wide and high a `rect`, an `image` or a `foreignObject` in a drawing is, in the drawing's units (dom.svg_geometry `resolvedSizeOf`); null for any other element, and for one that is not rendered.
pub fn sizeInDrawing(element: *runtime.Instance) ?[2]f64 {
    if (platform.capabilities.layout == .unsupported) return null;
    if (!isDrawn(element)) return null;
    const inside = (drawingOf(element, element.ctx.allocator) catch return null) orelse return null;
    defer inside.deinit();
    // (One in a `pattern` or a `defs` is never rendered: SVG 2 3.2.)
    if (!dom.svg_geometry.isDrawable(inside.node)) return null;
    const held = (dom.style.computedStyle(element, null) catch return null) orelse return null;
    defer held.release();
    return inside.drawing.resolvedSizeOf(inside.node, held.style) catch null;
}

/// The tracks of the grid container that `box` is, the element's or one of a pseudo-element of it
/// (protocol 6.9 gridTracks; CSS Grid 2 7.2.6), with sizes that are the caller's. Null when it
/// has no such box, as `usedBox`.
pub fn gridTracksOf(element: *runtime.Instance, box: platform.LayoutNode, axis: platform.GridAxis, allocator: std.mem.Allocator) std.mem.Allocator.Error!?platform.GridTracks {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(element, .size) orelse return null;
        if (isDrawn(element)) return null;
        return platform.gridTracks(browser, dom.layout_source.nodeId(document), box, axis, allocator) catch error.OutOfMemory;
    }
}

/// `layoutBox`, saying why there is none (`readLayoutBox`).
pub const BoxRead = union(enum) {
    box: BoxMetrics,
    /// The element has no box: no renderer, not connected, its document
    /// shown by no Window, or it is not being rendered.
    none,
    /// The element is being rendered and the renderer answered no box: its
    /// document's layout could not be made (out of memory part way - a pass
    /// that ran out keeps no boxes, protocol 6.9 passRanOutOfMemory), or the
    /// being-rendered check itself ran out of memory. What the box is, is
    /// not known.
    unknown,
};

/// The element's layout box, as `layoutBox`, or why it has none: a reader
/// that must not take a read that failed for "no box" - the resize steps,
/// which would otherwise see an iframe's viewport jump to its default size
/// and back (GitHub #635, [ruling lazy635-20]) - tells `.unknown` apart.
pub fn readLayoutBox(element: *runtime.Instance) BoxRead {
    if (platform.capabilities.layout == .unsupported) {
        return .none;
    } else {
        const browser, const document = laidOut(element, .size) orelse return .none;
        if (platform.layoutBox(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element))) |box| return .{ .box = box };
        const rendered = dom.style.isBeingRendered(element) catch return .unknown;
        return if (rendered) .unknown else .none;
    }
}

/// Whether `element`, which has no box (`readLayoutBox`), has none because no
/// renderer lays it out: its style has it rendered.
pub fn isUnplaced(element: *runtime.Instance) bool {
    return dom.style.isBeingRendered(element) catch true;
}

/// Whether `element`'s document has been laid out: a geometry read laid it
/// out, and its mutations are reported to the layout since (dom.refcount's
/// layout watch, set for the document's life). Reads nothing and lays
/// nothing out: what lets a reader that would lay a document out on every
/// rendering update ask only where geometry is in play already ([ruling
/// geo2-28]: a page that reads no geometry pays for no boxes).
pub fn documentLaidOut(element: *runtime.Instance) bool {
    const counts = countsAround(element) orelse return false;
    return counts.version.layout_watch;
}

/// What the document of `element` counts.
fn countsAround(element: *runtime.Instance) ?*dom.refcount.DocumentCounts {
    const base = dom.instance_bridge.getNodeBase(element) orelse return null;
    return dom.refcount.documentCounts((base.getNodeDocument() orelse return null).registeredInstance() orelse return null);
}

/// What a read asks for: how large something is, or where in the window. A
/// caret that its user moved is in view before the second is answered
/// (caret_view.zig); the first is asked by the styles of a frame too, while they
/// are made.
pub const Asks = enum { size, place };

/// The Browser and the document `node` is laid out in: a connected node of
/// the document its Window shows.
fn laidOut(node: *runtime.Instance, comptime asks: Asks) ?LaidOut {
    return laidOutNode(dom.instance_bridge.getNodeBase(node) orelse return null, asks);
}

const LaidOut = struct { *platform.BrowserPlatform, *runtime.Instance };

fn laidOutNode(base: *const dom.NodeBase, comptime asks: Asks) callconv(hot) ?LaidOut {
    // The node's own state, not its getters (isConnected, ownerDocument): a
    // read pays these on every call (GitHub #547). A Document has no owner
    // document: it is laid out by no read of its own.
    if (!base.is_connected or base.node_type == dom.NodeBase.DOCUMENT_NODE) return null;
    const document = @constCast(base.getNodeDocumentConst() orelse return null).registeredInstance() orelse return null;
    const browser = shownDocument(document, asks) orelse return null;
    return .{ browser, document };
}

/// The Browser of `document` when its Window shows it (a document with no
/// browsing context is laid out by no renderer). A read about it lays it
/// out: from here on its mutations are reported to the layout as they
/// happen (dom.refcount's layout watch; GitHub #547), so the next read lays
/// out what they reach. One that was destroyed (HTML 7.4.2: its frame was
/// removed, or shows another) has no browsing context any more, though its
/// Window still has it: Blink's Document::Shutdown detaches its layout tree,
/// and Gecko's presentation shell goes with the frame.
pub fn shownDocument(document: *runtime.Instance, comptime asks: Asks) ?*platform.BrowserPlatform {
    if ((dom.document_state.ofBase(dom.node_base.ofState(document.state)) orelse return null).destroyed) return null;
    const browser = platform_state.of(document.ctx) orelse return null;
    const window = dom.global_settings.liveGlobalOf(document.ctx) orelse return null;
    if (window.stateAs(interfaces.Window.State) == null) return null;
    const shown = interfaces.Window.get_document(window) catch return null;
    if (shown != document) return null;
    const counts = dom.refcount.watchLayout(document) orelse return browser;
    if (asks == .place) {
        if (counts.caret_unseen) caret_view.settle(document);
        if (counts.may_snap) scroll_snap.settle(document);
    }
    return browser;
}

/// Somebody who waits for a change of a box - a ResizeObserver, an IntersectionObserver, a lazy load, or what in a frame hears
/// of the size that the page gives it (dom.update_the_rendering.viewportIsHeard) - was asked in this update of the rendering
/// about boxes of `document`, and no script has run since: which layout had them is remembered, and which one each document
/// around it had, where the viewports of those inside are boxes. The first of an update to ask counts, not the last: what moves
/// a box between the two is news for the first.
///
/// A box may change and no layout be due when somebody asks whether there is anything to tell (`boxesMoved`): script changed it
/// and read it in one task, or the callback of an observer did. That the layout is current does not say who was asked by it.
/// Blink, WebKit and Gecko keep no such number: there a change asks for the frame where it is made, whatever comes of it.
pub fn asked(document: *runtime.Instance) void {
    var at = document;
    while (true) {
        const counts = dom.refcount.documentCounts(at) orelse return;
        if (counts.boxes_asked) return;
        counts.boxes_asked = true;
        counts.boxes_layout = currentLayout(at);
        const container = @import("focus.zig").containerOf(at) orelse return;
        at = (interfaces.Node.get_ownerDocument(container) catch null) orelse return;
    }
}

/// `asked` for the box that is the viewport of `document`, a frame's: something in the frame was told of its size.
pub fn askedForViewport(document: *runtime.Instance) void {
    const container = @import("focus.zig").containerOf(document) orelse return;
    asked((interfaces.Node.get_ownerDocument(container) catch null) orelse return);
}

/// `asked` for the documents of an observer's targets: `observations` are whatever has a `target`, a dom.same_object.Link.
pub fn askedOf(observations: anytype) void {
    var last: ?*dom.NodeBase = null;
    for (observations) |observation| {
        if (!observation.target.isLive()) continue;
        const node = dom.instance_bridge.getNodeBase(observation.target.instance) orelse continue;
        const its = node.getNodeDocument() orelse continue;
        if (its == last) continue;
        last = its;
        asked(its.registeredInstance() orelse continue);
    }
}

/// Whether the boxes of `document` may be others than the ones that somebody was asked about last (`asked`). Lays nothing out,
/// and says yes where that would be needed to know. No where nobody was asked about any: an observer of another begins with an
/// update of its own.
pub fn boxesMoved(document: *runtime.Instance) bool {
    const counts = dom.refcount.documentCounts(document) orelse return false;
    if (!counts.boxes_asked) return false;
    return counts.boxes_layout == 0 or counts.boxes_layout != currentLayout(document);
}

/// The layout that a read of a box of `document` made now would answer from (platform.currentLayout), 0 where the read would
/// lay the document out first or no renderer can say.
pub fn currentLayout(document: *runtime.Instance) u32 {
    if (platform.capabilities.layout == .unsupported) {
        return 0;
    } else {
        if (!dom.refcount.layoutWatched(document)) return 0;
        const browser = platform_state.of(document.ctx) orelse return 0;
        return platform.currentLayout(browser, dom.layout_source.nodeId(document));
    }
}

fn noteFallbacks(document: *runtime.Instance) void {
    if (platform.capabilities.layout == .unsupported) {
        return;
    } else {
        platform.noteFallbacks(platform_state.of(document.ctx) orelse return, dom.layout_source.nodeId(document));
    }
}

/// Whether a read of a box of `document` would lay nothing out.
pub fn isCurrent(document: *runtime.Instance) bool {
    return currentLayout(document) != 0;
}

/// Lays `document` out where that is to do, and has what is scrolled in it moved
/// back that there is less of (dom.scroll_events.settle), or snapped.
pub fn settleScrolls(document: *runtime.Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const browser = shownDocument(document, .place) orelse return;
    platform.forceLayout(browser, dom.layout_source.nodeId(document));
}

/// Which layouts say now what is at a point of the page around every frame, where that is in `document`, and how far
/// their pages are scrolled: a number that is another one when one of them is. 0 where one of the layouts is due.
pub fn boxesAround(document: *runtime.Instance) u64 {
    var number: u64 = dom.scroll_events.count(document);
    var at = document;
    while (true) {
        const layout = currentLayout(at);
        if (layout == 0) return 0;
        number = number *% 0x9e37_79b9_7f4a_7c15 +% layout;
        const container = @import("focus.zig").containerOf(at) orelse return @max(number, 1);
        at = (interfaces.Node.get_ownerDocument(container) catch null) orelse return 0;
    }
}

/// What the styles of `document` that ask how large a size container is ask of
/// its layout (dom.style.container_sizes): whether there is one, whether it is
/// current, and to make it so.
pub fn forStyles(document: *runtime.Instance, question: dom.style.hooks.LayoutQuestion) bool {
    if (platform.capabilities.layout == .unsupported) {
        return false;
    } else {
        const browser = shownDocument(document, .size) orelse return false;
        if (question == .is_made or currentLayout(document) != 0) return true;
        // (While a picture is made its boxes are held, and a style that is read for it is by the sizes that they have.)
        if (platform_state.layoutSourceOf(document.ctx)) |source| if (source.picturing != null) return true;
        if (question == .is_current) return false;
        platform.forceLayout(browser, dom.layout_source.nodeId(document));
        return true;
    }
}

/// What the lines of `node`, an element or a text, end with (protocol 6.9 lineEnds), for whoever asks for the page's fonts (dom.style.font_loading `selectLineEnds`). Lays the page out
/// where that is to do.
pub fn lineEnds(node: *runtime.Instance) platform.LineEnds {
    if (platform.capabilities.layout == .unsupported) return .{};
    const browser, const document = laidOut(node, .size) orelse return .{};
    return platform.lineEnds(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(node));
}

/// CSS Sizing 4 5.2.1, "at the time that ResizeObserver events are determined and
/// delivered": each element of `document` whose `contain-intrinsic-size` says `auto`
/// remembers how large its content box is, where it has one that is shown and does
/// not skip what is in it, and one that is in the document no more forgets what it
/// was (dom.style.remembered_sizes). A document that says nothing of it is not asked.
pub fn rememberSizes(document: *runtime.Instance) void {
    const sizes = dom.style.engine.rememberedSizes(document) orelse return;
    // The layout reads the styles, which say who remembers (dom.layout_source).
    if (!forStyles(document, .make_current)) return;
    asked(document);
    const now: @TypeOf(sizes.*).Moment = .{ .layout = currentLayout(document), .tree = dom.refcount.treeVersion(document) orelse 0, .is_shown = dom.style.documentIsShown(document) };
    if (now.layout != 0 and std.meta.eql(sizes.gone_over, now)) return;
    sizes.gone_over = now;
    // (And which of its fallbacks a box is placed by: "the timing of this recording/removal is intentionally identical", CSS Anchor Positioning 1 6.5.1.1.)
    noteFallbacks(document);
    var at: usize = 0;
    while (at < sizes.elements.count()) {
        const element = dom.layout_source.nodeOf(document, .{ .id = sizes.elements.keys()[at] });
        const node = if (element) |its| dom.instance_bridge.getNodeBase(its) else null;
        if (node == null or !node.?.is_connected or node.?.documentInstance() != document) {
            sizes.forget(at);
            continue;
        }
        if (sizes.elements.values()[at].records and isShown(element.?)) if (contentBox(element.?)) |box| if (!box.inline_box) {
            const zoom = dom.zoom.used(element.?);
            sizes.elements.values()[at].record(box.content.width / zoom, box.content.height / zoom);
        };
        at += 1;
    }
}

/// Tell the platform's layout that `element`'s box changed with nothing
/// in the DOM or the style moving (protocol 6.9 invalidateLayout): an
/// image's natural size arriving, an object deciding what it represents.
pub fn invalidate(element: *runtime.Instance) void {
    if (platform.capabilities.layout == .unsupported) {
        return;
    } else {
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
        const browser = platform_state.of(document.ctx) orelse return;
        _ = platform.invalidateLayout(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element), .attribute, .none);
        dom.update_the_rendering.changed(document);
    }
}

/// The scroll position of `document`'s viewport, the renderer's (protocol
/// 6.9 scrollPosition for the document): null with no renderer - the
/// Window keeps its own then - and the origin for a document no Window
/// shows. At the origin nothing is laid out for it, unless the user has moved a
/// caret since anybody asked: its line is in view first (caret_view.zig). A page
/// that is scrolled follows what it is held by, wherever a change of its contents
/// put that (CSS Scroll Anchoring 1; GitHub #2249): the renderer lays that out.
pub fn viewportScrollPosition(document: *runtime.Instance) ?platform.Point {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser = platform_state.of(document.ctx) orelse return .{};
        if (dom.refcount.documentCounts(document)) |counts| {
            if (counts.caret_unseen) caret_view.settle(document);
            // (One that does not snap is where it is, and nothing is laid out for the question.)
            if (counts.may_snap and scroll_snap.pageSnaps(document)) _ = shownDocument(document, .place);
        }
        return platform.scrollPosition(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(document));
    }
}

/// Where `document`'s viewport was scrolled to as it was laid out last, for one
/// who only writes it down: a session history entry that is left (HTML 7.4.6.5,
/// "save persisted state"). What a script has changed since, and where the page
/// would snap to for it, is no reason to lay it out: the place is one to scroll
/// to again, and it snaps then. Null with no renderer, as above.
pub fn lastViewportScrollPosition(document: *runtime.Instance) ?platform.Point {
    if (platform.capabilities.layout == .unsupported) return null;
    const browser = platform_state.of(document.ctx) orelse return .{};
    return platform.lastScrollPosition(browser, dom.layout_source.nodeId(document));
}

/// CSSOM View 1 "perform a scroll" of `document`'s viewport to (`x`, `y`)
/// through the renderer (protocol 6.9 setScrollPosition), which clamps it to
/// the viewport's scrolling area: the position it took, or null with no
/// renderer (the Window keeps its own then). A document no Window shows has
/// no viewport and stays at the origin.
pub fn scrollViewportTo(document: *runtime.Instance, x: f64, y: f64) ?platform.Point {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser = shownDocument(document, .place) orelse return .{};
        const id = dom.layout_source.nodeId(document);
        platform.setScrollPosition(browser, id, id, .{ .x = x, .y = y }, .instant);
        return platform.scrollPosition(browser, id, id);
    }
}

/// The scroll position of `element`'s own scrolling box (protocol 6.9
/// scrollPosition): the origin for one that has none, and with no renderer. A
/// page that was never laid out has nothing scrolled: it is not laid out for
/// this, but where the user has moved a caret (field_caret.zig, caret_view.zig)
/// and for a box that snaps, which may rest somewhere else (scroll_snap.zig).
pub fn scrollPosition(element: *runtime.Instance) platform.Point {
    if (platform.capabilities.layout == .unsupported) {
        return .{};
    } else {
        field_caret.settle(element);
        const counts = countsAround(element) orelse return .{};
        if (!counts.version.layout_watch and !counts.caret_unseen and !(counts.may_snap and scroll_snap.snapsItself(element))) return .{};
        const browser, const document = laidOut(element, .place) orelse return .{};
        return platform.scrollPosition(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element));
    }
}

/// Whether `element`'s own scrolling box is where it began, or it has none.
/// Where no element of the document was ever scrolled, no layout is asked: one
/// moves a box only back, to the end of what is in it now. What a focus() asks of
/// each field that it comes to (field_caret.zig `focused`).
pub fn isAtItsStart(element: *runtime.Instance) bool {
    if (platform.capabilities.layout == .unsupported) return true;
    const base = dom.instance_bridge.getNodeBase(element) orelse return true;
    if (base.getNodeDocument()) |document| if (!document.documentBits().scrolled_seen) return true;
    return std.meta.eql(scrollPosition(element), .{});
}

/// Move `element`'s own scrolling box, where it has one, to `point` or as near
/// as its scrolling area lets it (protocol 6.9 setScrollPosition). The scroll
/// events are the caller's (html.scrolling).
pub fn setScrollPosition(element: *runtime.Instance, point: platform.Point) void {
    if (platform.capabilities.layout == .unsupported) {
        return;
    } else {
        const browser, const document = laidOut(element, .place) orelse return;
        if (point.x != 0 or point.y != 0) dom.layout_source.markScrolled(document, element);
        platform.setScrollPosition(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element), point, .instant);
    }
}

/// Where `element` of `document`, or its page, is scrolled to. Null for a page that no window shows, and with no renderer.
pub fn positionOf(document: *runtime.Instance, element: ?*runtime.Instance) ?platform.Point {
    return if (element) |box| scrollPosition(box) else viewportScrollPosition(document);
}

/// Scrolls `element` of `document`, or its page, to `point` or as near as it can be, and tells nobody. Where it is then, or null as `positionOf`.
pub fn putAt(document: *runtime.Instance, element: ?*runtime.Instance, point: platform.Point) ?platform.Point {
    const box = element orelse return scrollViewportTo(document, point.x, point.y);
    setScrollPosition(box, point);
    return scrollPosition(box);
}

/// Where in the text that `node` shows the place `at` is, and which line it is on
/// (protocol 6.9 textPlace): of a text area and a field, of a Text node, of what is in
/// an element, and from there on to another line. Null where it has no box, and with no
/// renderer.
pub fn textPlace(node: *runtime.Instance, at: platform.TextAt) ?platform.TextPlace {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(node, .place) orelse return null;
        if (at.kind == .point and isDrawn(node)) if (placeInDrawing(node, at.point)) |place| return place;
        return platform.textPlace(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(node), at);
    }
}

/// The place between two letters of `element`, a text of a drawing or a part of one, that is nearest to `point`.
fn placeInDrawing(element: *runtime.Instance, point: platform.Point) ?platform.TextPlace {
    const inside = (drawingOf(element, element.ctx.allocator) catch return null) orelse return null;
    defer inside.deinit();
    const place = (inside.drawing.placeNear(inside.node, point.x, point.y) catch return null) orelse return null;
    return .{
        .node = dom.layout_source.nodeId(place.node.registeredInstance() orelse return null),
        .offset = place.offset,
        .caret = .{ .x = place.caret.x, .y = place.caret.y, .width = place.caret.width, .height = place.caret.height },
        .line = .{ .x = place.line.x, .y = place.line.y, .width = place.line.width, .height = place.line.height },
        .last = place.last,
    };
}

/// Where the letters from `first` to `last` of the Text node `text` are, in bytes of its data (protocol 6.9
/// textRects): owned by the caller. Empty where it has no box, and with no renderer.
pub fn textRects(text: *runtime.Instance, first: usize, last: usize, allocator: std.mem.Allocator) ![]platform.Rect {
    if (platform.capabilities.layout == .unsupported) {
        return allocator.alloc(platform.Rect, 0);
    } else {
        const browser, const document = laidOut(text, .place) orelse return allocator.alloc(platform.Rect, 0);
        if (holderInDrawing(text)) |holder| return rectsInDrawing(holder, dom.instance_bridge.getNodeBase(text).?, first, last, allocator);
        return platform.textRects(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(text), first, last, allocator);
    }
}

/// The pieces on the lines of the Text node `node`, or, with a `pseudo`, of the text that this pseudo-element of the element `node` generates
/// (protocol 6.9 textBoxes): owned by the caller. Empty where it has no box, and with no renderer.
pub fn textBoxes(node: *runtime.Instance, pseudo: dom.layout_source.Pseudo, allocator: std.mem.Allocator) ![]platform.TextBox {
    if (platform.capabilities.layout == .unsupported) {
        return allocator.alloc(platform.TextBox, 0);
    } else {
        const browser, const document = laidOut(node, .place) orelse return allocator.alloc(platform.TextBox, 0);
        if (pseudo == .none) if (holderInDrawing(node)) |holder| return boxesInDrawing(holder, dom.instance_bridge.getNodeBase(node).?, allocator);
        return platform.textBoxes(browser, dom.layout_source.nodeId(document), dom.layout_source.idOf(node, pseudo), allocator);
    }
}

/// What the pseudo-element of `element` has written in its box: until the next read of the layout.
pub fn generatedText(element: *runtime.Instance, pseudo: dom.layout_source.Pseudo) []const u8 {
    const source = platform_state.layoutSourceOf(element.ctx) orelse return "";
    return dom.layout_source.generatedTextOf(source, element, pseudo);
}

/// What a pseudo-element's box has beside its text: `layoutBox` and `clientRects` of it, the second owned by the caller. Null where it has none.
pub fn pseudoBox(element: *runtime.Instance, pseudo: dom.layout_source.Pseudo, allocator: std.mem.Allocator) !?struct { BoxMetrics, []const Rect } {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(element, .place) orelse return null;
        const id = dom.layout_source.idOf(element, pseudo);
        const metrics = platform.layoutBox(browser, dom.layout_source.nodeId(document), id) orelse return null;
        return .{ metrics, try platform.clientRects(browser, dom.layout_source.nodeId(document), id, allocator) };
    }
}

/// `rect` of the viewport of `element`'s document from the corner of the element's border box, or a part of that box in the viewport
/// (protocol 6.9 mapRect): as if nothing were transformed. What an svg element draws is not laid out, and is where its rectangle is. Null where
/// it has no box, and with no renderer.
pub fn mapRect(element: *runtime.Instance, rect: platform.Rect, way: platform.BoxWay) ?platform.Rect {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(element, .place) orelse return null;
        if (isDrawn(element)) {
            const allocator = element.ctx.allocator;
            const rects = clientRects(element, allocator) catch return null;
            defer allocator.free(rects);
            if (rects.len == 0) return null;
            const sign: f64 = if (way == .into) -1 else 1;
            return .{ .x = rect.x + sign * rects[0].x, .y = rect.y + sign * rects[0].y, .width = rect.width, .height = rect.height };
        }
        return platform.mapRect(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element), rect, way);
    }
}

/// The boxes with `position: sticky` that `element`'s box is, or is in, and that stick in `scroller`'s, or in the viewport of the page for null: the outermost first, as they are with
/// nothing scrolled (protocol 6.9 stickyBoxes). OWNED. What an svg element draws sticks to nothing by itself: those that its drawing is in.
pub fn stickyBoxes(element: *runtime.Instance, scroller: ?*runtime.Instance, allocator: std.mem.Allocator) ![]platform.StickyBox {
    if (platform.capabilities.layout == .unsupported) {
        return allocator.alloc(platform.StickyBox, 0);
    } else {
        var at = element;
        while (isDrawn(at)) at = (interfaces.Node.get_parentElement(at) catch null) orelse break;
        const browser, const document = laidOut(at, .place) orelse return allocator.alloc(platform.StickyBox, 0);
        const page = dom.layout_source.nodeId(document);
        return platform.stickyBoxes(browser, page, dom.layout_source.nodeId(at), if (scroller) |box| dom.layout_source.nodeId(box) else page, allocator);
    }
}

/// How many pixels of the viewport one of `element`'s box is long, across and down: 1 where nothing around it is transformed. (Of one that is
/// turned, along its own edges.)
pub fn stretchOf(element: *runtime.Instance) [2]f64 {
    const from = mapRect(element, .{}, .out_of) orelse return .{ 1, 1 };
    var out: [2]f64 = undefined;
    for (&out, [_]platform.Rect{ .{ .x = 1 }, .{ .y = 1 } }) |*stretch, step| {
        const to = mapRect(element, step, .out_of) orelse return .{ 1, 1 };
        const length = std.math.hypot(to.x - from.x, to.y - from.y);
        // (Nothing can be scrolled to in one that is scaled away.)
        stretch.* = if (length > 1e-6) length else 1;
    }
    return out;
}

/// `textRects` of the Text node `text` in `holder`, an element of a drawing: the renderer has no box for it.
fn rectsInDrawing(holder: *runtime.Instance, text: *dom.NodeBase, first: usize, last: usize, allocator: std.mem.Allocator) ![]platform.Rect {
    const inside = (try drawingOf(holder, allocator)) orelse return allocator.alloc(platform.Rect, 0);
    defer inside.deinit();
    const stretches = try inside.drawing.stretchesIn(allocator, text, first, last, false);
    defer allocator.free(stretches);
    const out = try allocator.alloc(platform.Rect, stretches.len);
    for (out, stretches) |*rect, its| rect.* = .{ .x = its.rect.x, .y = its.rect.y, .width = its.rect.width, .height = its.rect.height };
    return out;
}

/// `textBoxes`, of the Text node `text` in an element of a drawing: its pieces are where its letters stand side by side.
fn boxesInDrawing(holder: *runtime.Instance, text: *dom.NodeBase, allocator: std.mem.Allocator) ![]platform.TextBox {
    const inside = (try drawingOf(holder, allocator)) orelse return allocator.alloc(platform.TextBox, 0);
    defer inside.deinit();
    const stretches = try inside.drawing.stretchesIn(allocator, text, 0, std.math.maxInt(usize), true);
    defer allocator.free(stretches);
    const out = try allocator.alloc(platform.TextBox, stretches.len);
    for (out, stretches) |*box, its| {
        box.* = .{ .rect = .{ .x = its.rect.x, .y = its.rect.y, .width = its.rect.width, .height = its.rect.height }, .first = @intCast(its.first), .last = @intCast(its.last) };
    }
    return out;
}

/// The element that the Text node `text` is in, where that is one of a drawing: the drawing has its text's place (protocol 6.9).
fn holderInDrawing(text: *runtime.Instance) ?*runtime.Instance {
    const node = dom.instance_bridge.getNodeBase(text) orelse return null;
    const holder = (node.parent_node orelse return null).registeredInstance() orelse return null;
    return if (isDrawn(holder)) holder else null;
}

/// An element whose box shows only a part of what is in it (platform.Clip).
pub const Clip = struct { element: *runtime.Instance, left: f64, top: f64, right: f64, bottom: f64, scroll_container: bool };

/// The nearest such element around `element` in its containing block chain,
/// before `within` (protocol 6.9 clipAround), or of the drawing that it is in.
pub fn clipAround(element: *runtime.Instance, within: ?*runtime.Instance) ?Clip {
    if (platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        const browser, const document = laidOut(element, .place) orelse return null;
        if (isDrawn(element)) {
            const inside = (drawingOf(element, element.ctx.allocator) catch return null) orelse return null;
            defer inside.deinit();
            const end = if (within) |root| dom.instance_bridge.getNodeBase(root) else null;
            if (inside.drawing.clipAround(inside.node, end) catch return null) |clip| {
                return .{ .element = clip.node.registeredInstance() orelse return null, .left = clip.box.left, .top = clip.box.top, .right = clip.box.right, .bottom = clip.box.bottom, .scroll_container = false };
            }
            const svg = inside.drawing.svg;
            if (end) |root| if (dom.svg_geometry.outermostOf(root) == svg) return null;
            return clipAround(svg.registeredInstance() orelse return null, within);
        }
        const clip = platform.clipAround(browser, dom.layout_source.nodeId(document), dom.layout_source.nodeId(element), dom.layout_source.nodeId(within)) orelse return null;
        const around = dom.layout_source.nodeOf(document, clip.node) orelse return null;
        return .{ .element = around, .left = clip.left, .top = clip.top, .right = clip.right, .bottom = clip.bottom, .scroll_container = clip.scroll_container };
    }
}

/// CSSOM View 5's hit test at (`x`, `y`) of `document`'s viewport: the
/// elements whose boxes are there, topmost first, the root element last -
/// the renderer's answer (platform 6.9 hitTest), its ids resolved back to
/// nodes (dom.layout_source) - owned by the caller (free with `allocator`).
/// Empty with no renderer, for a document no Window shows, and for a point
/// outside the viewport.
pub fn hitTest(document: *runtime.Instance, x: f64, y: f64, allocator: std.mem.Allocator) ![]*runtime.Instance {
    return hitTestOf(document, x, y, .pointer, .of_the_box, allocator);
}

/// Which element a text at the point is hit for, beside the one whose box it is in: it may be in one that has none
/// (`display: contents`), and a click on the text of such a link is one on the link.
pub const TextTarget = enum {
    /// No other: who asks reads the box.
    of_the_box,
    /// Its parent as the page is shown, a slot among them: where a pointer's events go, past what the shadow tree around a slot
    /// listens to (Blink's MouseEventManager::SetElementUnderMouse, FlatTreeTraversal::Parent).
    shown_in,
    /// The element that it is a child of, or the host of the shadow root: elementFromPoint() (Blink's TreeScope::HitTestPointInternal,
    /// ParentOrShadowHostElement).
    child_of,
    /// `child_of`, in its place among the others: elementsFromPoint(). A text that a slot shows is a child of the component and shown in what has the slot,
    /// a button: the component is around that, and comes after it (GitHub #1677).
    child_of_in_order,

    fn of(self: TextTarget, text: *runtime.Instance) ?*runtime.Instance {
        return switch (self) {
            .of_the_box => null,
            .shown_in => dom.style.engine.flatTreeParentElement(text),
            .child_of, .child_of_in_order => dom.retarget.parentElementOrHost(text),
        };
    }
};

/// `hitTest` of `targets`: those with `pointer-events: none` too, and the inert
/// ones, for a debugger that asks for them.
pub fn hitTestOf(document: *runtime.Instance, x: f64, y: f64, targets: platform.HitTargets, text_target: TextTarget, allocator: std.mem.Allocator) ![]*runtime.Instance {
    if (platform.capabilities.layout == .unsupported) {
        return allocator.alloc(*runtime.Instance, 0);
    } else {
        // CSS View Transitions 1 7.1.1: while the page stands still for one, "all pointer hit testing must target its document element, ignoring all other elements".
        if (targets != .all and dom.view_transitions.isHeld(document)) if (interfaces.Document.get_documentElement(document) catch null) |root| return allocator.dupe(*runtime.Instance, &.{root});
        const browser = shownDocument(document, .place) orelse return allocator.alloc(*runtime.Instance, 0);
        const nodes = nodes: {
            const id = dom.layout_source.nodeId(document);
            // The layout asks for the round corners of each box at the point (GitHub #1199), which are in its element's style: one reader for all of them
            // looks once at what the styles depend on. A layout that is to be made first has a reader of its own.
            var reader: dom.style.engine.TreeStyleReader = .init(allocator);
            defer reader.deinit();
            const scope: ?dom.style.engine.ReadScope = if (platform.currentLayout(browser, id) != 0) reader.open(document) else null;
            defer if (scope) |open| open.close();
            break :nodes try platform.hitTest(browser, id, .{ .x = x, .y = y }, targets, allocator);
        };
        defer allocator.free(nodes);
        var out: std.ArrayList(*runtime.Instance) = .empty;
        errdefer out.deinit(allocator);
        // HTML 6.3: an inert element is not hit, "as if the 'pointer-events' CSS
        // property were set to 'none'". The last one is the root, which is
        // there whatever it is (CSSOM View 5, elementsFromPoint() step 4).
        // Asked here and not of the layout: a dialog that opens makes the whole
        // page inert and moves no box.
        var inert: focus.InertWalk = .{};
        // Those that a text of theirs was named for, before the box that it is in: that stands for their own boxes too.
        var of_texts: std.ArrayList(*runtime.Instance) = .empty;
        defer of_texts.deinit(allocator);
        // The components whose slotted texts are there, and which have no box there themselves: each comes once nothing of what is in it is left.
        var components: std.ArrayList(*runtime.Instance) = .empty;
        defer components.deinit(allocator);
        var drawings: Drawings = .{ .document = document, .x = x, .y = y, .targets = targets, .allocator = allocator };
        defer drawings.deinit();
        for (nodes, 1..) |id, count| {
            if (targets == .topmost and out.items.len != 0) break;
            const found = dom.layout_source.nodeOf(document, id) orelse continue;
            while (components.getLastOrNull()) |component| : (_ = components.pop()) {
                if (isIn(found, component)) break;
                if (targets == .all or !inert.isInert(component)) try out.append(allocator, component);
            }
            const is_text = if (dom.instance_bridge.getNodeBase(found)) |base| base.node_type == dom.NodeBase.TEXT_NODE else false;
            const node = if (is_text) text_target.of(found) orelse continue else found;
            if (is_text and text_target == .child_of_in_order and dom.style.engine.flatTreeParentElement(found) != node) {
                const own = dom.layout_source.nodeId(node);
                const has_box = for (nodes) |other| {
                    if (other.id == own.id) break true;
                } else false;
                if (!has_box and std.mem.indexOfScalar(*runtime.Instance, components.items, node) == null) try components.append(allocator, node);
                continue;
            }
            if (out.items.len != 0 and out.items[out.items.len - 1] == node) continue;
            if (std.mem.indexOfScalar(*runtime.Instance, of_texts.items, node) != null) continue;
            if (isDrawn(node)) continue;
            const is_root = targets != .topmost and count == nodes.len;
            if (targets != .all and !is_root and inert.isInert(node)) continue;
            try drawings.goTo(found, &out);
            const is_hit = try drawings.tellRest(node, &out);
            if (is_hit or is_root) try out.append(allocator, node);
            if (is_text) try of_texts.append(allocator, node);
        }
        return out.toOwnedSlice(allocator);
    }
}

/// The first of those that a pointer finds, and nothing asked of the ones below it: what `elementFromPoint()` answers.
pub fn topmostAt(document: *runtime.Instance, x: f64, y: f64, allocator: std.mem.Allocator) !?*runtime.Instance {
    // The first box that the layout finds is nearly always the one. (It is none where it is inert, or a drawing whose shapes are elsewhere.)
    for ([_]platform.HitTargets{ .topmost, .pointer }) |targets| {
        const hits = try hitTestOf(document, x, y, targets, .child_of, allocator);
        defer allocator.free(hits);
        if (hits.len != 0) return hits[0];
    }
    return null;
}

/// Whether `node` is below `component`, in its shadow tree or in a slot of that.
fn isIn(node: *runtime.Instance, component: *runtime.Instance) bool {
    if (node == component) return false;
    return dom.pointer_states.isShadowIncludingInclusiveDescendant(dom.instance_bridge.getNodeBase(node) orelse return false, dom.instance_bridge.getNodeBase(component) orelse return false);
}

/// What the drawings of a page have at a point, for what the layout found there from the top down.
///
/// The layout answers for the box of each outermost svg element, and for what is in a foreignObject of it, which it has above that box (SVG 2 12.1; GitHub
/// #1117). What the drawing paints over one, and under it, stands among those.
const Drawings = struct {
    document: *runtime.Instance,
    x: f64,
    y: f64,
    targets: platform.HitTargets,
    allocator: std.mem.Allocator,
    asked: std.ArrayList(Asked) = .empty,
    /// The svg elements whose foreignObjects hold what was found last, the outermost one first.
    within: std.ArrayList(*runtime.Instance) = .empty,

    const Asked = struct {
        svg: *runtime.Instance,
        /// What is at the point, topmost first, and how many of them are among those found by now.
        found: std.ArrayList(*dom.NodeBase) = .empty,
        told: usize = 0,
        /// Whether the svg element is hit too, which the layout does not say (`visibility`, `pointer-events`; protocol 6.9 hitTest).
        is_hit: bool = true,
    };

    /// A foreignObject, and the outermost svg element that it is drawn in.
    const Island = struct { foreign: *dom.NodeBase, svg: *runtime.Instance };

    fn deinit(self: *Drawings) void {
        for (self.asked.items) |*one| one.found.deinit(self.allocator);
        self.asked.deinit(self.allocator);
        self.within.deinit(self.allocator);
    }

    /// `next`, which the layout found below the ones before it: what the drawings have between the two goes to `out`.
    fn goTo(self: *Drawings, next: *runtime.Instance, out: *std.ArrayList(*runtime.Instance)) !void {
        const page = dom.instance_bridge.getNodeBase(self.document) orelse return;
        if (page.node_type != dom.NodeBase.DOCUMENT_NODE or !page.documentBits().foreign_objects_seen) return;
        var islands: std.ArrayList(Island) = .empty;
        defer islands.deinit(self.allocator);
        try self.islandsAround(next, &islands);
        std.mem.reverse(Island, islands.items);
        var kept: usize = 0;
        while (kept < @min(self.within.items.len, islands.items.len) and self.within.items[kept] == islands.items[kept].svg) kept += 1;
        while (self.within.items.len > kept) _ = try self.tellRest(self.within.pop().?, out);
        for (islands.items, 0..) |island, i| {
            if (i == self.within.items.len) try self.within.append(self.allocator, island.svg);
            const one = (try self.ask(island.svg)) orelse continue;
            while (one.told < one.found.items.len) : (one.told += 1) {
                const node = one.found.items[one.told];
                if (node == island.foreign or dom.boundary_points.sideInTree(dom.boundary_points.Links, island.foreign, node) != .after) break;
                try self.tell(node, out);
            }
        }
    }

    /// What is left of the drawing `element` goes to `out`; whether that element itself is hit, as any other element is that the layout found.
    fn tellRest(self: *Drawings, element: *runtime.Instance, out: *std.ArrayList(*runtime.Instance)) !bool {
        const one = (try self.ask(element)) orelse return true;
        while (one.told < one.found.items.len) : (one.told += 1) try self.tell(one.found.items[one.told], out);
        return one.is_hit;
    }

    fn tell(self: *Drawings, node: *dom.NodeBase, out: *std.ArrayList(*runtime.Instance)) !void {
        if (node.registeredInstance()) |element| try out.append(self.allocator, element);
    }

    /// The foreignObjects that hold `found`, the innermost one first. What is in the top layer is above every drawing, whatever it is in.
    fn islandsAround(self: *Drawings, found: *runtime.Instance, out: *std.ArrayList(Island)) !void {
        const top_layer = dom.top_layer.ofDocument(self.document, false) catch null;
        var at = found;
        while (true) {
            if (top_layer) |state| if (state.inTopLayer(at)) return;
            at = dom.style.engine.flatTreeParentElement(at) orelse return;
            const data = dom.element_data.of(at) orelse continue;
            if (!data.name.is(.svg, "foreignObject")) continue;
            const foreign = dom.instance_bridge.getNodeBase(at) orelse continue;
            const svg = (dom.svg_geometry.outermostOf(foreign) orelse continue).registeredInstance() orelse continue;
            try out.append(self.allocator, .{ .foreign = foreign, .svg = svg });
            at = svg;
        }
    }

    /// What is there of the drawing `element`, or null of one that is none.
    fn ask(self: *Drawings, element: *runtime.Instance) !?*Asked {
        for (self.asked.items) |*one| if (one.svg == element) return one;
        const inside = (try drawingOf(element, self.allocator)) orelse return null;
        defer inside.deinit();
        if (inside.node != inside.drawing.svg) return null;
        const one = try self.asked.addOne(self.allocator);
        one.* = .{ .svg = element };
        const held = (try dom.style.engine.computedStyle(element, null)) orelse return one;
        defer held.release();
        one.is_hit = held.style.keyword(.visibility) == .visible and (self.targets == .all or held.style.keyword(.pointer_events) != .none);
        // (What it skips is not seen: CSS Contain 2 4.)
        if (dom.style.content_visibility.contentsSkipped(element, held.style)) return one;
        try inside.drawing.elementsAt(self.allocator, self.x, self.y, switch (self.targets) {
            .pointer, .topmost => .pointer,
            .all => .all,
        }, &one.found);
        return one;
    }
};
