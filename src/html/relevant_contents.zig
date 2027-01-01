//! CSS Contain 2, 4: which elements whose `content-visibility` says `auto` are relevant to the user, and which skip their contents (GitHub #1396).
//!
//! What is known of each is in the document's list of those that remember how large they were (dom.style.remembered_sizes `Relevance`), since each of them does that too. The layout
//! puts them there as it reads their styles (dom.layout_source `rememberedSize`), and leaves out what is in them until somebody here says that they are relevant: what is skipped
//! costs a page no box and no style.
//!
//! - An element is close to the viewport where what the boxes around it show of it is in the window, or no further than half a window from it: "A margin of 50% is suggested as a
//!   reasonable default" (4). So it is in Firefox 162; Chrome 160 has one window and a half, and that around each scrolling box too, Safari 27.3 has none.
//! - It is looked at in each update of the rendering in which a box may be elsewhere (HTML 8.1.7.3, step 16.2), once the page is laid out. One that is found close and was never
//!   looked at is there at once, in the same frame. What else is found takes effect when the update is over: the page meets it in the next frame, as in Firefox and Safari (in
//!   Chrome a frame later). The text has it "at the next rendering opportunity", behind the animation frame callbacks of that.
//! - One in which the focus or the selection is, or an element of the top layer, is relevant for as long, wherever it is (`heed`): what is asked next finds its boxes. So is one that
//!   something in it is brought into view of (`reveal`), until the next update looks where it is.
//! - What is in one that skips its contents has no state of its own while it does: it is not looked at, and the page hears nothing of it (Chrome; Firefox and Safari tell of the
//!   inner one that it skips its contents too).
//! - `contentvisibilityautostatechange` tells of each change, in a task, and of what was found first. One that is close when it is looked at first hears of that alone (Firefox and
//!   Safari, https://github.com/w3c/csswg-drafts/issues/9803; Chrome tells before that it is skipped).
//!
//! Blink keeps this in a DisplayLockContext for each element and has an IntersectionObserver of its own look (core/display_lock/display_lock_document_state.cc), WebKit so too
//! (dom/ContentVisibilityDocumentState.cpp); Gecko goes over a list of the frames in its presentation shell (PresShell::DetermineProximityToViewport), as here.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const platform = @import("platform");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const visible_area = @import("visible_area.zig");

const Instance = runtime.Instance;
const RememberedSizes = dom.style.remembered_sizes.RememberedSizes;
const Relevance = dom.style.remembered_sizes.Relevance;

/// How much more than the window counts as close, on each side, as a part of it.
const margin = 0.5;

/// The elements of `document` that this is about; null where there are none, which is all that a document pays that has none.
fn listOf(document: *Instance) ?*RememberedSizes {
    const sizes = dom.style.engine.rememberedSizes(document) orelse return null;
    return if (sizes.relevances == 0) null else sizes;
}

/// Whether there is any in the document of `node`.
pub fn areThere(node: *Instance) bool {
    const base = dom.instance_bridge.getNodeBase(node) orelse return false;
    return listOf((if (base.documentIsLive()) base.documentInstance() else null) orelse return false) != null;
}

fn elementAt(document: *Instance, sizes: *const RememberedSizes, at: usize) ?*Instance {
    const element = dom.layout_source.nodeOf(document, .{ .id = sizes.elements.keys()[at] }) orelse return null;
    const node = dom.instance_bridge.getNodeBase(element) orelse return null;
    return if (node.is_connected and node.documentInstance() == document) element else null;
}

/// HTML "update the rendering", steps 16.2.2 to 16.2.4 for `document`: its proximity to the viewport is found for each element. Whether one that nobody had looked at is relevant:
/// then the page is to be laid out again, with its contents, before anything else is found.
pub fn look(document: *Instance) bool {
    if (platform.capabilities.layout == .unsupported) return false;
    // The layout reads the styles, which say which these are.
    if (dom.style.engine.rememberedSizes(document) == null or !layout_reads.forStyles(document, .make_current)) return false;
    const sizes = listOf(document) orelse return false;
    layout_reads.asked(document);
    // (Where no box is elsewhere, none is nearer or farther away.)
    const now = layout_reads.boxesAround(document);
    if (now != 0 and sizes.looked_at == now) return false;
    sizes.looked_at = now;
    sizes.is_found = true;
    sizes.looks +%= 1;
    var again = false;
    for (0..sizes.elements.count()) |at| {
        if (!sizes.elements.values()[at].relevance.applies) continue;
        const element = elementAt(document, sizes, at) orelse continue;
        // (Not what is in one that skips its contents, nor one with no box.)
        if (!layout_reads.isShown(element)) continue;
        const is_close = isClose(document, element);
        const its = &sizes.elements.values()[at].relevance;
        const is_first = its.proximity == .not_determined and !(its.current orelse false);
        its.proximity = if (is_close) .close else .far;
        if (!is_first or !is_close) continue;
        become(element, its, true);
        again = true;
    }
    return again;
}

/// The update of `document`'s rendering is over: what it found out takes effect.
pub fn settle(document: *Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const sizes = listOf(document) orelse return;
    if (!sizes.is_found) return;
    sizes.is_found = false;
    judge(document, sizes, .all) catch return;
}

/// The focus of `document`, its selection or its top layer is another one: what is in it from now on is relevant to the user, and what was so by the one before is not, unless it is
/// near the window.
pub fn heed(document: *Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const sizes = listOf(document) orelse return;
    judge(document, sizes, .held) catch return;
}

fn judge(document: *Instance, sizes: *RememberedSizes, which: enum { all, held }) !void {
    var held: Held = .{ .allocator = document.ctx.allocator };
    defer held.nodes.deinit(held.allocator);
    try held.find(document);
    // Where none was relevant by what is in it, and no selection goes over some of them, only those around these may be others than before.
    if (which == .held and held.range == null and sizes.held == 0) {
        for (held.nodes.keys()) |element| if (sizes.elements.getPtr(dom.layout_source.nodeId(element).id)) |its| if (its.relevance.applies) judgeOne(sizes, element, &its.relevance, true);
        return;
    }
    for (0..sizes.elements.count()) |at| {
        if (!sizes.elements.values()[at].relevance.applies) continue;
        const element = elementAt(document, sizes, at) orelse continue;
        const is_held = held.isIn(element);
        judgeOne(sizes, element, &sizes.elements.values()[at].relevance, is_held);
    }
}

/// `its` is what is known of `element`, and `is_held` whether something in it, or itself, makes it relevant to the user, wherever it is.
fn judgeOne(sizes: *RememberedSizes, element: *Instance, its: *Relevance, is_held: bool) void {
    sizes.setHeld(its, is_held);
    // (Where nobody has looked at it yet the next update does, and says then what it is. It skips its contents until then, also when it had the focus or the selection meanwhile.)
    if (!is_held and its.proximity == .not_determined and !(its.current orelse false)) return;
    become(element, its, is_held or its.proximity == .close);
}

/// `element` is relevant to the user from now on, or not, and `its` is what is known of it.
fn become(element: *Instance, its: *Relevance, is_relevant: bool) void {
    const was = its.current;
    if (was != null and was.? == is_relevant) return;
    its.current = is_relevant;
    if ((was orelse false) != is_relevant) dom.layout_source.relevanceMoved(element);
    if (is_relevant) if (element.ctx.hasEngine()) if (interfaces.Node.get_ownerDocument(element) catch null) |document| dom.animations.registry.mayBeSeen(document);
    if (!StateChange.queue(.{element}, .{ .skipped = !is_relevant })) return;
}

/// Whether `element`, which has a box, is in the window or near it.
fn isClose(document: *Instance, element: *Instance) bool {
    const allocator = document.ctx.allocator;
    // (Out of memory: there rather than never.)
    const rects = layout_reads.clientRects(element, allocator) catch return true;
    defer allocator.free(rects);
    if (rects.len == 0) return false;
    const box = dom.client_rects.boundingRect(rects);
    const shown = visible_area.shownOf(element, .of(.{ .x = box.x, .y = box.y, .width = box.width, .height = box.height }), .top, .{ .values = .{ 0, 0, 0, 0 } }) orelse return false;
    const width, const height = visible_area.viewportOf(focus.topLevelDocumentOf(document)) orelse return true;
    // (Whose page is another site's has none: `visible_area.isOfTopOrigin`.)
    const beyond: f64 = if (visible_area.isOfTopOrigin(document)) margin else 0;
    return shown.area.within(visible_area.Area.size(width, height).movedOut(beyond * width, beyond * height, beyond * width, beyond * height)) != null;
}

/// `node` is to be brought into view: what is around it has its contents, so that it is known where that is.
pub fn reveal(node: *Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    const base = dom.instance_bridge.getNodeBase(node) orelse return;
    if (!base.is_connected) return;
    const document = (if (base.documentIsLive()) base.documentInstance() else null) orelse return;
    const sizes = listOf(document) orelse return;
    var at: ?*Instance = if (base.node_type == dom.NodeBase.ELEMENT_NODE) node else dom.style.engine.flatTreeParentElement(node);
    while (at) |element| : (at = dom.style.engine.flatTreeParentElement(element)) {
        const its = sizes.elements.getPtr(dom.layout_source.nodeId(element).id) orelse continue;
        if (!its.relevance.applies) continue;
        // Until the next update looks where it is.
        its.relevance.proximity = .close;
        become(element, &its.relevance, true);
    }
}

/// The nodes by which what is around them is relevant to the user.
const Held = struct {
    allocator: std.mem.Allocator,
    /// The elements around the focus, the ends of the selection, and what is in the top layer.
    nodes: std.AutoArrayHashMapUnmanaged(*Instance, void) = .empty,
    /// The selection, where some of the elements may be in it.
    range: ?*Instance = null,

    fn find(self: *Held, document: *Instance) !void {
        if (focus.designatedAreaOf(document)) |area| try self.note(area);
        if (try dom.top_layer.ofDocument(document, false)) |state| for (state.entries.items) |entry| {
            if (!(entry.showing or entry.modal or entry.fullscreen or entry.pending_removal)) continue;
            if (dom.style.engine.flatTreeParentElement(entry.node() orelse continue)) |around| try self.note(around);
        };
        const selection = (try interfaces.Document.call_getSelection(document)) orelse return;
        const ends = dom.selection.boundsOf(selection) orelse return;
        // (TODO(GitHub #2106): what lies between two ends in two trees is not asked for: no range has both.)
        if (!dom.selection.isCollapsed(selection)) self.range = dom.selection.rangeOf(selection);
        for ([_]*Instance{ ends.start_container, ends.end_container }) |end| try self.note(end);
    }

    fn note(self: *Held, node: *Instance) !void {
        var at: ?*Instance = node;
        while (at) |element| : (at = dom.style.engine.flatTreeParentElement(element)) {
            if ((try self.nodes.getOrPut(self.allocator, element)).found_existing) return;
        }
    }

    fn isIn(self: *const Held, element: *Instance) bool {
        if (self.nodes.contains(element)) return true;
        const range = self.range orelse return false;
        return interfaces.Range.call_intersectsNode(range, element) catch false;
    }
};

/// "The contentvisibilityautostatechange event is fired [...] by posting a task at the time when the state change occurs" (4.4).
const Change = struct {
    pub const held_count = 1;
    pub const task_source: runtime.EventLoopTask.Source = .dom_manipulation;

    skipped: bool,

    pub fn steps(self: *Change, held: []const dom.node_holds.TaskHold) void {
        const element = held[0].get() orelse return;
        // (One that has left the document since hears nothing: WebKit.)
        if (!(interfaces.Node.get_isConnected(element) catch false)) return;
        const event = interfaces.ContentVisibilityAutoStateChangeEvent.call_constructor(element.ctx, runtime.DOMString.initInterned("contentvisibilityautostatechange"), webidl.Opt(dictionaries.ContentVisibilityAutoStateChangeEventInit).passed(.{ .base = .{}, .skipped = self.skipped })) catch return;
        const generation = runtime.SlabAllocator.generationOf(event);
        _ = dom.fire_event.dispatchTrusted(element, event) catch {};
        event.releaseIfUnwrapped(generation);
    }
};
const StateChange = dom.node_holds.ElementTask(Change);
