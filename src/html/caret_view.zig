//! The caret is in view after each step of its user: a letter, a deletion, a paste, a key that moves it (GitHub #1137). The boxes
//! around it that scroll and the window show its line, moved by the least that does; what a script does to a caret, and an undo,
//! scroll nothing. HTML leaves that to the user agent. It is what Chrome 160 and Firefox 162 do
//! (wpt-results/lanes/str652/1137-evidence/views.txt and views2.txt), but for a page key: here what is shown goes on by as much as
//! the caret does (`goAlong`; docs/deviations.md).
//!
//! The browsers lay the page out at each step. Most pages that a user types into never ask where anything is, so here a step
//! leaves word (`moved`), and the first one who asks is told after the scroll (`settle`, in layout_reads.zig): a script or a client that
//! reads a box or a scroll position, a pointer, an observer. A listener for scrolls asks for nothing: an update of the
//! rendering is asked for in its place, and scrolls first (`settleHeard`).
//!
//! What a field shows of its own text is field_caret.zig's.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const platform = @import("platform");
const field_caret = @import("field_caret.zig");
const focus = @import("focus.zig");
const form_associated = @import("form_associated.zig");
const option_view = @import("forms/option_view.zig");
const layout_reads = @import("layout_reads.zig");
const line_axes = @import("line_axes.zig");
const page_lines = @import("page_lines.zig");
const scrolling = @import("scrolling.zig");
const user_scroll = @import("user_scroll.zig");

const Instance = runtime.Instance;
const Link = dom.same_object.Link;

const has_layout = platform.capabilities.layout != .unsupported;

/// The carets of a Browser that nobody has asked about since their user moved them, in the order of the last steps.
const Unseen = struct {
    allocator: std.mem.Allocator,
    carets: std.ArrayList(Caret) = .empty,
    /// One of them is being shown, which asks where things are.
    settles: bool = false,

    pub fn init(allocator: std.mem.Allocator) Unseen {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Unseen) void {
        self.carets.deinit(self.allocator);
    }

    fn note(self: *Unseen, caret: Caret) void {
        var kept: usize = 0;
        for (self.carets.items) |one| if (one.of.isLive() and one.of.instance != caret.of.instance) {
            self.carets.items[kept] = one;
            kept += 1;
        };
        self.carets.shrinkRetainingCapacity(kept);
        // Out of memory: nothing scrolls.
        self.carets.append(self.allocator, caret) catch {};
    }

    /// The first one in `document`, or in a page in it.
    fn take(self: *Unseen, document: *Instance) ?Caret {
        return for (self.carets.items, 0..) |caret, i| {
            if (caret.isIn(document)) break self.carets.orderedRemove(i);
        } else null;
    }
};

const Caret = struct {
    /// The text field, or the document whose selection it is.
    of: Link,
    /// The latter's: where the step has left it.
    at: Link,
    offset: u32 = 0,
    upstream: bool = false,

    fn isField(self: Caret) bool {
        return self.of.instance == self.at.instance;
    }

    fn isIn(self: Caret, document: *Instance) bool {
        if (!self.of.isLive()) return false;
        var at = if (self.isField()) documentOf(self.of.instance) else self.of.instance;
        while (at) |one| : (at = documentOf(focus.containerOf(one) orelse return false)) if (one == document) return true;
        return false;
    }
};

fn documentOf(node: *Instance) ?*Instance {
    return interfaces.Node.get_ownerDocument(node) catch null;
}

fn existing(document: *Instance) ?*Unseen {
    return runtime.BrowserScope.ofInstance(document).existing(Unseen);
}

/// A step of the user's has moved the caret of `in`, a text field, or a document whose selection it is.
pub fn moved(in: *Instance) void {
    if (!has_layout) return;
    const is_field = form_associated.isTextArea(in) or form_associated.isInput(in);
    const document = if (is_field) documentOf(in) orelse return else in;
    // One that is seen as a whole, with every page laid out as it is now, shows its caret by itself.
    if (is_field and !isUnseen(document) and layout_reads.boxesAround(document) != 0 and scrolling.isSeen(in)) return;
    const caret: Caret = if (is_field) .{ .of = .to(in), .at = .to(in) } else caret: {
        const selection = (interfaces.Document.call_getSelection(document) catch return) orelse return;
        const now = dom.selection.caretOf(selection) orelse return;
        break :caret .{ .of = .to(document), .at = .to(now.position.node), .offset = now.position.offset, .upstream = now.upstream };
    };
    const unseen = runtime.BrowserScope.ofInstance(document).of(Unseen) catch return;
    unseen.note(caret);
    leaveWord(document);
    if (isHeard(caret.at.instance)) dom.update_the_rendering.requestFrame(document);
}

/// Whoever asks where something is in `document`, or in a page around it, is told after something in it has scrolled (`settle`).
pub fn leaveWord(document: *Instance) void {
    var at: ?*Instance = document;
    while (at) |page| : (at = documentOf(focus.containerOf(page) orelse break)) {
        (dom.refcount.documentCounts(page) orelse break).caret_unseen = true;
    }
}

/// The document that `node` is in the tree of.
pub fn shownIn(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    return if (base.is_connected) documentOf(node) else null;
}

/// Whether `node` is in the tree of `document`, or of a page in it.
pub fn isShownIn(node: *Instance, document: *Instance) bool {
    var at = shownIn(node);
    while (at) |one| : (at = documentOf(focus.containerOf(one) orelse return false)) if (one == document) return true;
    return false;
}

/// Somebody asks where something in `document` is, or how far it is scrolled, and `DocumentCounts.caret_unseen` says that a
/// caret is to be shown first, or what is chosen in a list box (forms/option_view.zig).
pub noinline fn settle(document: *Instance) void {
    const carets = existing(document);
    if (carets) |unseen| if (unseen.settles) return;
    if (dom.refcount.documentCounts(document)) |counts| counts.caret_unseen = false;
    option_view.settle(document);
    const unseen = carets orelse return;
    unseen.settles = true;
    defer unseen.settles = false;
    while (unseen.take(document)) |caret| show(caret);
}

fn isUnseen(document: *Instance) bool {
    const counts = dom.refcount.documentCounts(document) orelse return false;
    return counts.caret_unseen;
}

/// HTML's "update the rendering", before anybody is told of what has scrolled: `settle` where somebody hears of it.
pub fn settleHeard(document: *Instance) void {
    if (!has_layout or !isUnseen(document)) return;
    if (option_view.isHeardIn(document)) return settle(document);
    const unseen = existing(document) orelse return;
    for (unseen.carets.items) |caret| {
        if (caret.isIn(document) and isHeard(if (caret.at.isLive()) caret.at.instance else caret.of.instance)) return settle(document);
    }
}

/// Whether anybody hears with an update of the rendering, and not before, that something around `node` has scrolled.
fn isHeard(node: *Instance) bool {
    var at: ?*Instance = node;
    while (at) |one| {
        const base = dom.instance_bridge.getNodeBase(one) orelse return false;
        if (base.hasEventListenerBlock() and hearsScrolls(one)) return true;
        if (base.node_type == dom.NodeBase.DOCUMENT_NODE) {
            if (dom.update_the_rendering.boxesAreWaitedFor(one)) return true;
            if (interfaces.Document.get_defaultView(one) catch null) |window| if (hearsScrolls(window)) return true;
            at = focus.containerOf(one);
        } else {
            at = if (base.parent_node) |parent| parent.instance() else if (one.stateAs(interfaces.ShadowRoot.State) == null) null else interfaces.ShadowRoot.get_host(one) catch null;
        }
    }
    return false;
}

fn hearsScrolls(target: *Instance) bool {
    const types = dom.event_listener_types;
    return types.hears(target, types.known("scroll")) or types.hears(target, types.known("scrollend"));
}

fn show(caret: Caret) void {
    if (!caret.of.isLive()) return;
    const by_the_least: scrolling.Reveal = .{ .x = .nearest, .y = .nearest, .across_origins = true };
    const of = caret.of.instance;
    if (caret.isField()) {
        // (Its text is not laid out for one that is seen as a whole.)
        if (!scrolling.isSeen(of)) scrolling.revealArea(of, field_caret.lineOf(of) orelse return, by_the_least);
        return;
    }
    // The page may have written the text anew since: where its selection is now.
    const is_there = caret.at.isLive() and if (dom.instance_bridge.getNodeBase(caret.at.instance)) |base| base.is_connected and base.documentInstance() == of else false;
    const at: page_lines.Caret = if (is_there)
        .{ .position = .{ .node = caret.at.instance, .offset = caret.offset }, .upstream = caret.upstream }
    else
        dom.selection.caretOf((interfaces.Document.call_getSelection(of) catch return) orelse return) orelse return;
    const line = page_lines.lineOf(at) orelse return;
    scrolling.revealArea(line.node, line_axes.areaOf(&line.caret, &line.line), by_the_least);
}

/// The line of the caret in the editor `host`, which gets the focus, is brought into view as `how` says. False where `host` is none, or nothing in it has a line.
///
/// Chrome 159 and Safari 27.3 do so, for focus() and the Tab key: an editor of 3,000 px whose caret is seen moves nothing, and one that is not is
/// scrolled to the caret, in the middle of the window. (Firefox 161 brings the editor's box there.)
pub fn revealIn(host: *Instance, how: scrolling.Reveal) bool {
    if (!has_layout or form_associated.isTextArea(host) or form_associated.isInput(host) or !@import("selection_focus.zig").isEditor(host)) return false;
    const document = documentOf(host) orelse return false;
    const caret = dom.selection.caretOf((interfaces.Document.call_getSelection(document) catch return false) orelse return false) orelse return false;
    var at: ?*Instance = caret.position.node;
    while (at) |node| : (at = interfaces.Node.get_parentNode(node) catch null) {
        if (node == host) break;
    } else return false;
    const line = page_lines.lineOf(caret) orelse return false;
    scrolling.revealArea(line.node, line_axes.areaOf(&line.caret, &line.line), how);
    return true;
}

/// How far a page key takes the caret of the editing host `host`: as far as it scrolls the box that shows the least of it.
pub fn pageOf(host: *Instance) f64 {
    if (!has_layout) return 0;
    const document = documentOf(host) orelse return 0;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return 0;
    // (Its lines stand beside one another in a vertical text.)
    const across = line_axes.LineAxes.of(host) == .across;
    var size: f64 = @floatFromInt((if (across) interfaces.Window.get_innerHeight(window) else interfaces.Window.get_innerWidth(window)) catch 0);
    // (A host in a line has no client box.)
    if (layout_reads.boxSize(host)) |box| {
        const own = if (across) box.client.height else box.client.width;
        if (own > 0) size = @min(size, own);
    }
    var at = host;
    while (layout_reads.clipAround(at, null)) |clip| : (at = clip.element) size = @min(size, if (across) clip.bottom - clip.top else clip.right - clip.left);
    return user_scroll.pageStep(size);
}

/// A page key has taken the caret of the selection of `document` `distance` pixels down, or in a vertical text to its side: the nearest box around it that has more
/// than it shows scrolls by as much, or else the window, and the caret stays where its user looks. So the next page of the text
/// is seen with the first press. (Chrome 160 has the line of the caret at the top of the box, and leaves out a line that was not
/// seen yet; Firefox 162 scrolls a text area by the least, and an editing host by a page with its caret left behind.)
pub fn goAlong(document: *Instance, distance: f64) void {
    if (!has_layout) return;
    const caret = dom.selection.caretOf((interfaces.Document.call_getSelection(document) catch return) orelse return) orelse return;
    const line = page_lines.lineOf(caret) orelse return;
    const across = !line_axes.crosses(&line.caret);
    var at = line.node;
    while (layout_reads.clipAround(at, null)) |clip| : (at = clip.element) {
        const box = layout_reads.layoutBox(clip.element) orelse continue;
        if ((if (across) box.scroll_top_max else box.scroll_left_max) == 0) continue;
        const scrolled = layout_reads.scrollPosition(clip.element);
        _ = if (across) scrolling.scrollElement(clip.element, null, scrolled.y + distance) else scrolling.scrollElement(clip.element, scrolled.x + distance, null);
        return;
    }
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    const before = layout_reads.viewportScrollPosition(document) orelse return;
    dom.window_globals.performScroll(window, if (across) before.x else before.x + distance, if (across) before.y + distance else before.y, .user, .instant);
}
