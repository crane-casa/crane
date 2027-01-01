//! Paint Timing: when a page first showed something, and when it first showed something of its content.
//!
//! Spec: https://w3c.github.io/paint-timing/ (specs/w3c/paint-timing.md): 2 for what is contentful and what is paintable, 5.3.2 "mark paint timing".
//!
//! Crane draws a page when somebody wants its picture, and lays it out when somebody asks for a box: as a rule nobody has done either when a page first
//! has something to show. So the two moments are found without them.
//!
//! WHO WAITS. A document of a navigable waits for its first content from its start (`begins`), as an observer waits for a change of a box
//! (dom.update_the_rendering `somebodyWaits`): its next change is noted once, and looked at when its task is over, and an update of the rendering comes. What
//! holds the rendering back, a style sheet above all, holds the update back, so that nothing is seen before it. Once the content is there nobody waits any more, and
//! from then on a change of the page costs nothing here.
//!
//! WHAT IS LOOKED FOR, when the styles and the boxes of such an update are settled (`look`; `mark` has the moment), in one of three ways (`How`):
//! - `contents`, where nobody listens: in the order of the tree the first text, picture or drawing, and the styles of its line of parents alone: whether one of
//!   them hides it. What is in a hidden element is passed over whole. Where the document has no style sheet, as the page of a tool often has none, the markup
//!   says that (`markupOf`): the first style of a process costs more than such a page's whole load.
//! - `styles`, once, where a picture that a style names has come: the style of each element too.
//! - `boxes`, where somebody listens: a script that asked for the entries or observes them, or a client that records a trace. Then it is the specification's
//!   question whole: every element, with its pseudo-elements, and where its boxes are.
//!
//! WHO ASKS LATER. The first two keep the moment and make no entry. When a script asks (`asked`), the page is looked at in the third way, and where that
//! finds nothing the moment goes: what had been found lies outside the page, or has no size. docs/deviations.md has what differs by that.

const std = @import("std");
const css = @import("css");
const dropping = @import("dropping");
const html_core = @import("html_core");
const infra = @import("infra");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const browser_state = @import("browser_state.zig");
const character_data = @import("character_data.zig");
const control_paint = @import("control_paint.zig");
const details_contents = @import("details_contents.zig");
const document_internals = @import("document_internals.zig");
const element_data = @import("element_data.zig");
const frame_timing = @import("frame_timing.zig");
const global_settings = @import("global_settings.zig");
const image_sources = @import("image_sources.zig");
const instance_bridge = @import("instance_bridge.zig");
const layout_source = @import("layout_source.zig");
const navigable_container = @import("navigable_container.zig");
const performance_timeline = @import("performance_timeline.zig");
const refcount = @import("refcount.zig");
const script_timing = @import("script_timing.zig");
const shadow_hosts = @import("shadow_hosts.zig");
const slot_helpers = @import("slot_helpers.zig");
const content_visibility = @import("style/content_visibility.zig");
const element_style = @import("style/element_style.zig");
const layout_fonts = @import("style/layout_fonts.zig");
const resource_loading = @import("style/resource_loading.zig");
const style_engine = @import("style/engine.zig");
const trace = @import("trace.zig");
const update_the_rendering = @import("update_the_rendering.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Instance = runtime.Instance;
const Longhand = css.properties.Longhand;
const TreeStyleReader = style_engine.TreeStyleReader;
const Value = css.style_values.Value;
const Painted = @FieldType(html_core.navigation.observer.Event, "painted");

/// What a document that a navigable shows knows of its first paints, kept by its own state (dom.document_state).
pub const Paints = struct {
    allocator: Allocator,
    /// Its first content has not been seen yet, and each of its changes may bring it.
    waits: bool = false,
    /// A script of it asked for the entries: they are made as the moments come.
    listened: bool = false,
    /// Nothing is in its tree that could be content, seen or not.
    is_bare: bool = false,
    /// It waits in a frame that nobody sees.
    unseen: bool = false,
    /// A picture that one of its styles names came since it was looked at.
    pictured: bool = false,
    /// Something may be seen that was not when it was looked at last, with no change of its tree: its tree had the version `tree` then.
    is_due: bool = true,
    tree: u41 = 0,
    /// What the update that goes on has found.
    found: Found = .{},
    /// The moments, on the Browser's clock: of the first paint and of the first of its content.
    first_ns: ?i64 = null,
    contentful_ns: ?i64 = null,
    /// 5.2, the "set of previously reported paints".
    reported: Which = .{},
    /// What the Browser's navigation observer was told.
    told: Which = .{},

    pub const Which = packed struct { first: bool = false, contentful: bool = false };

    pub fn destroy(self: *Paints) void {
        self.allocator.destroy(self);
    }
};

fn paintsOf(document: *Instance) ?*Paints {
    return (document_internals.getInternal(document) orelse return null).paints;
}

/// `document` is the one that a navigable shows from now on, and nothing is in it yet.
pub fn begins(document: *Instance) void {
    const internal = document_internals.getInternal(document) orelse return;
    if (internal.paints) |old| old.destroy();
    internal.paints = null;
    // (One that there is no memory for tells no first paint.)
    const allocator = runtime.allocatorOf(document);
    const paints = allocator.create(Paints) catch return;
    paints.* = .{ .allocator = allocator, .waits = true };
    internal.paints = paints;
    refcount.watchRendering(document, true);
}

/// Whether a change of `document` may bring its first content.
pub fn waits(document: *Instance) bool {
    return (paintsOf(document) orelse return false).waits;
}

/// Whether there is something to look at in `document`, whose tree has the version `tree`: it waits, and has changed since it was looked at. (What an animation
/// does with the time alone has its own frames, and an update looks whoever asked for it.)
pub fn isDue(document: *Instance, tree: u41) bool {
    const paints = paintsOf(document) orelse return false;
    return paints.waits and (paints.is_due or paints.tree != tree) and !isBlank(document);
}

/// Whether nothing can be seen of `document` yet, which waits for its first content: its parser has not come to its body, or nothing is in that, nor a color on
/// it, as in the page of a new tab.
pub fn isBlank(document: *Instance) bool {
    if (!waits(document)) return false;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return true;
    const its = element_data.of(root) orelse return true;
    if (!its.name.is(.html, "html")) return false;
    const body = bodyOf(document) orelse return true;
    const node = instance_bridge.getNodeBase(body) orelse return true;
    return node.firstChild() == null and isUnstyled(document) and hasNoColor(its) and hasNoColor(element_data.of(body) orelse return true);
}

/// Whether the background of the page's own element, which no style sheet is for, is the one that every page has.
fn hasNoColor(data: element_data.View) bool {
    return !element_data.hasAttribute(data, "style") and !element_data.hasAttribute(data, "bgcolor");
}

/// A state that selectors read has changed in `document`: the focus, or where the pointer is. What is there may look otherwise. (A page with nothing in it that a style could show is not looked
/// at for it: an update of the rendering for each click would be one that no page sees in a browser, which Long Animation Frames tells of.)
pub fn stateMoved(document: *Instance) void {
    if (refcount.documentCounts(document) == null) return;
    const paints = paintsOf(document) orelse return;
    if (!paints.is_bare) paints.is_due = true;
}

/// Something of `document` may look otherwise with no change of its tree: a style sheet came, or a picture.
pub fn looksOtherwise(document: *Instance) void {
    // (One that is not made whole, or goes, shows nothing.)
    if (refcount.documentCounts(document) == null) return;
    if (paintsOf(document)) |paints| paints.is_due = true;
}

/// Whether it waits for more than a change of its own: for its frame to be seen.
pub fn waitsForFrame(document: *Instance) bool {
    const paints = paintsOf(document) orelse return false;
    return paints.waits and paints.unseen;
}

/// Something in `document` may be seen from here on that no change of its tree says: a canvas has a context, a video its first frame.
pub fn mayShow(document: *Instance) void {
    if (!waits(document)) return;
    looksOtherwise(document);
    update_the_rendering.boxesMayMove(document);
}

/// A picture that a style of `document` names is there.
pub fn pictureCame(document: *Instance) void {
    const paints = paintsOf(document) orelse return;
    if (!paints.waits) return;
    paints.pictured = true;
    paints.is_due = true;
    update_the_rendering.boxesMayMove(document);
}

/// What an update of the rendering shows of `document`, once its styles and its boxes are settled (HTML 8.1.7.3 step 16, whose last part this is): the styles that
/// it makes are the update's, as those of the boxes that a browser draws.
pub fn look(document: *Instance) void {
    const paints = paintsOf(document) orelse return;
    paints.found = .{};
    if (!paints.waits) return;
    paints.is_due = false;
    if (refcount.documentCounts(document)) |counts| paints.tree = counts.version.tree;
    const work = if (isUnstyled(document)) null else script_timing.beginStyleOrLayoutWork(document, .style);
    defer script_timing.endStyleOrLayoutWork(work);
    paints.unseen = !(isSeen(document) catch return);
    // What no one can see paints nothing. (A frame that is shown later is looked at then.)
    if (paints.unseen) return;
    const how: How = if (paints.listened or isTraced(document)) .boxes else if (paints.pictured) .styles else .contents;
    // (Without the memory for it the next update looks.)
    paints.found = search(document, how, paints.first_ns == null) catch return;
    paints.is_bare = how == .contents and !paints.found.some;
    paints.pictured = false;
}

/// 5.3.2 "mark paint timing", steps 10.1 and 10.2, for `document`, whose browsing context is eligible: `now_ns` is the rendering update end time of its paint
/// timing info.
pub fn mark(document: *Instance, now_ns: i64) void {
    const paints = paintsOf(document) orelse return;
    if (!paints.waits) return;
    const found = paints.found;
    paints.found = .{};
    if (found.paint and paints.first_ns == null) {
        paints.first_ns = now_ns;
        tell(document, paints, .first, now_ns);
    }
    if (found.content) {
        paints.contentful_ns = now_ns;
        paints.waits = false;
        // (The update began with a watch for this.)
        update_the_rendering.waitsNoMore(document);
        tell(document, paints, .contentful, now_ns);
    }
    if (paints.listened) report(document, paints);
}

/// Who watches the page's navigations from outside hears of it: a client's `Page.lifecycleEvent`. Once, though what a script asks for later may be another moment
/// (`asked`).
fn tell(document: *Instance, paints: *Paints, comptime what: @FieldType(Painted, "what"), at_ns: i64) void {
    if (@field(paints.told, @tagName(what))) return;
    @field(paints.told, @tagName(what)) = true;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    const navigable = browser_state.browsingContextOf(window) orelse return;
    const observer = html_core.navigation.observer;
    observer.notify(navigable.navigables, .{ .navigable_id = navigable.id, .event = .{ .painted = .{
        .document = .{ .document = document, .generation = runtime.SlabAllocator.generationOf(document) },
        .what = what,
        .at_ns = at_ns,
    } } });
}

/// Whether a client records a trace with the moments in it.
fn isTraced(document: *Instance) bool {
    return trace.on(runtime.BrowserScope.ofInstance(document), .first_contentful_paint) != null;
}

/// A script of `realm` asks for the paint entries of its document, or observes them.
pub fn asked(realm: runtime.Context) void {
    const window = global_settings.liveGlobalOf(realm) orelse return;
    if (window.stateAs(interfaces.Window.State) == null) return;
    const document = interfaces.Window.get_document(window) catch return;
    const paints = paintsOf(document) orelse return;
    if (paints.listened) return;
    paints.listened = true;
    if (paints.first_ns != null or paints.contentful_ns != null) {
        if (interfaces.Document.get_documentElement(document) catch null) |root| style_engine.updateStyleForRead(root);
        const found = search(document, .boxes, true) catch Found{ .paint = true, .content = true };
        if (!found.paint) paints.first_ns = null;
        if (!found.content and paints.contentful_ns != null) {
            paints.contentful_ns = null;
            paints.waits = true;
        }
        report(document, paints);
    }
    if (!paints.waits) return;
    // What only a box says may be there already.
    refcount.watchRendering(document, true);
    update_the_rendering.requestFrame(document);
}

/// 5.3.3 "report paint timing", for each of the moments that are known and that nobody was told.
fn report(document: *Instance, paints: *Paints) void {
    if (paints.contentful_ns) |at| if (paints.first_ns == null) {
        paints.first_ns = at;
    };
    if (paints.first_ns) |at| if (!paints.reported.first) {
        paints.reported.first = true;
        queue(document, "first-paint", at) catch {};
    };
    if (paints.contentful_ns) |at| if (!paints.reported.contentful) {
        paints.reported.contentful = true;
        queue(document, "first-contentful-paint", at) catch {};
    };
}

fn queue(document: *Instance, paint_type: []const u8, at_ns: i64) !void {
    const realm = document.ctx;
    if (!realm.hasEngine()) return;
    const timeline = performance_timeline.timelineOf(realm) orelse return;
    // 1. "Create a new PerformancePaintTiming object newEntry with document's relevant realm": its name is paintType, its entryType "paint", its startTime the
    // default paint timestamp, and its duration 0.
    const entry = try interfaces.PerformancePaintTiming.init(realm.allocator, realm);
    const generation = runtime.SlabAllocator.generationOf(entry);
    defer entry.releaseIfUnwrapped(generation);
    const at = frame_timing.relativeTimeMs(realm, at_ns);
    try performance_timeline.initializeEntry(entry, at, .paint, paint_type, at);
    // 2. Its paint timing info is its startTime (performance_timeline.paintTimesOf). 3. Queue it.
    try performance_timeline.queueEntry(timeline, entry);
}

// ============================================================================
// What is there
// ============================================================================

const How = enum { contents, styles, boxes };

/// `paint`: something but the page's own white. `content`: something contentful (2), which is a paint too.
/// `some`: a text or a picture is in the tree, whether it is seen or not.
const Found = struct { paint: bool = false, content: bool = false, some: bool = false };

/// Whether somebody who sees the page of `document` sees it: each frame that it is in is shown.
fn isSeen(document: *Instance) style_engine.Error!bool {
    var at = document;
    while (true) {
        const window = (interfaces.Document.get_defaultView(at) catch null) orelse return false;
        const container = navigable_container.of(window) orelse return true;
        const around = (interfaces.Node.get_ownerDocument(container) catch null) orelse return false;
        if (isUnstyled(around) and isShownByMarkup(container)) {
            at = around;
            continue;
        }
        var element = container;
        var is_container = true;
        while (true) {
            const held = (try style_engine.computedStyle(element, null)) orelse return false;
            defer held.release();
            if (is_container) {
                if (held.style.keyword(.visibility) != .visible) return false;
            } else if (content_visibility.skipsNow(element, held.style)) return false;
            if (isHidden(held.style)) return false;
            is_container = false;
            element = style_engine.flatTreeParentElement(element) orelse break;
        }
        at = around;
    }
}

/// Whether its markup alone says that `container`, in a document without a style sheet, is shown. (Where it does not, the styles say it.)
fn isShownByMarkup(container: *Instance) bool {
    var node = instance_bridge.getNodeBase(container) orelse return false;
    if (!node.is_connected) return false;
    var is_container = true;
    while (true) {
        const data = element_data.ofNode(node) orelse return false;
        switch (markupOf(node, data)) {
            .shown => {},
            .replaced => if (!is_container) return false,
            .hidden, .asks => return false,
        }
        const parent = node.parent_node orelse return false;
        if (parent.node_type == NodeBase.DOCUMENT_NODE) return true;
        if (parent.node_type != NodeBase.ELEMENT_NODE or parent.is_shadow_host or details_contents.isDetails(parent)) return false;
        is_container = false;
        node = parent;
    }
}

/// Neither it nor anything in it is seen.
fn isHidden(style: *const ComputedStyle) bool {
    return style.display().box == .none or isZero(style.get(.opacity));
}

/// What the browser's own style sheet alone does with an element (html.css), by its name and its attributes.
const Markup = enum {
    shown,
    /// Shown, and nothing of what is in it: it stands there for who cannot show the element.
    replaced,
    hidden,
    /// Its style says it.
    asks,
};

/// As its style would say, in a document with no other sheet (StyleEngine.isUnstyled): tests/html/cmds1_first_paint_test.zig compares the two for each name.
pub fn markupOf(node: *const NodeBase, data: element_data.View) Markup {
    if (data.name.namespace != .html) return .asks;
    const name = data.name.local_name;
    const own: Markup = if (std.mem.indexOfScalar(u8, name, '-') != null) .shown else markup_names.get(name) orelse return if (data.name.is(.html, "noscript") and runsScripts(node)) .hidden else .asks;
    // What says something else than the name does; and the two rules of the sheet for an element in another (a form in a table, a button in a select).
    for ([_][]const u8{ "style", "hidden", "popover", "face" }) |attribute| if (element_data.hasAttribute(data, attribute)) {
        return if (own != .hidden and std.mem.eql(u8, attribute, "hidden") and !std.ascii.eqlIgnoreCase(element_data.getAttributeValue(data, "hidden", null), "until-found")) .hidden else .asks;
    };
    if (data.name.is(.html, "form") or data.name.is(.html, "button")) {
        const parent = node.parent_node orelse return .asks;
        const around = element_data.ofNode(parent) orelse return own;
        if (around.name.namespace != .html or markup_parents.has(around.name.local_name)) return .asks;
    }
    return own;
}

/// `@media (scripting)`, in which the sheet hides a noscript.
fn runsScripts(node: *const NodeBase) bool {
    return @import("style/hooks.zig").mediaValues(node.documentInstance() orelse return false).scripting == .enabled;
}

const markup_parents: std.StaticStringMap(void) = .initComptime(.{ .{"table"}, .{"thead"}, .{"tbody"}, .{"tfoot"}, .{"tr"}, .{"select"} });

/// The names that a page's first content is likely to stand in, and those that hide it always.
pub const markup_names: std.StaticStringMap(Markup) = .initComptime(.{
    .{ "html", .shown },     .{ "body", .shown },       .{ "div", .shown },       .{ "p", .shown },         .{ "span", .shown },
    .{ "a", .shown },        .{ "b", .shown },          .{ "strong", .shown },    .{ "i", .shown },         .{ "em", .shown },
    .{ "u", .shown },        .{ "s", .shown },          .{ "small", .shown },     .{ "big", .shown },       .{ "sub", .shown },
    .{ "sup", .shown },      .{ "code", .shown },       .{ "kbd", .shown },       .{ "samp", .shown },      .{ "tt", .shown },
    .{ "pre", .shown },      .{ "blockquote", .shown }, .{ "q", .shown },         .{ "cite", .shown },      .{ "mark", .shown },
    .{ "abbr", .shown },     .{ "time", .shown },       .{ "center", .shown },    .{ "font", .shown },      .{ "label", .shown },
    .{ "h1", .shown },       .{ "h2", .shown },         .{ "h3", .shown },        .{ "h4", .shown },        .{ "h5", .shown },
    .{ "h6", .shown },       .{ "hgroup", .shown },     .{ "header", .shown },    .{ "footer", .shown },    .{ "main", .shown },
    .{ "nav", .shown },      .{ "aside", .shown },      .{ "section", .shown },   .{ "article", .shown },   .{ "address", .shown },
    .{ "figure", .shown },   .{ "figcaption", .shown }, .{ "ul", .shown },        .{ "ol", .shown },        .{ "li", .shown },
    .{ "dl", .shown },       .{ "dt", .shown },         .{ "dd", .shown },        .{ "menu", .shown },      .{ "form", .shown },
    .{ "fieldset", .shown }, .{ "legend", .shown },     .{ "button", .shown },    .{ "details", .shown },   .{ "summary", .shown },
    .{ "table", .shown },    .{ "thead", .shown },      .{ "tbody", .shown },     .{ "tfoot", .shown },     .{ "tr", .shown },
    .{ "td", .shown },       .{ "th", .shown },         .{ "caption", .shown },   .{ "img", .shown },       .{ "picture", .shown },
    .{ "textarea", .shown }, .{ "select", .replaced },  .{ "iframe", .replaced }, .{ "canvas", .replaced }, .{ "head", .hidden },
    .{ "title", .hidden },   .{ "script", .hidden },    .{ "style", .hidden },    .{ "template", .hidden }, .{ "link", .hidden },
    .{ "meta", .hidden },    .{ "base", .hidden },      .{ "datalist", .hidden }, .{ "noembed", .hidden },  .{ "noframes", .hidden },
});

fn isZero(value: Value) bool {
    return switch (value) {
        .number => |number| number == 0,
        .integer => |number| number == 0,
        .length => |length| length.value == 0,
        else => false,
    };
}

/// 2: "non-empty if it contains at least one character excluding document white space characters".
fn isNonEmpty(text: []const u8) bool {
    for (text) |byte| switch (byte) {
        ' ', '\t', '\n', '\r', '\x0c' => {},
        else => return true,
    };
    return false;
}

const Children = union(enum) { siblings: ?*NodeBase, assigned: struct { slot: *NodeBase, index: usize = 0 } };

const Frame = struct {
    node: *NodeBase,
    /// Null for the document and a shadow root.
    element: ?*Instance,
    children: Children,
    /// Its style was read, and hides nothing of what is in it.
    is_open: bool,
    /// ... and a text of its own is visible.
    is_visible: bool = true,
    /// ... as its markup says, with no style read.
    by_markup: bool = false,
    is_details: bool = false,
    /// The control that shows what is in it, as its label or its value.
    control: ?*Instance = null,

    fn next(self: *Frame) ?*NodeBase {
        switch (self.children) {
            .siblings => |*at| {
                const node = at.* orelse return null;
                at.* = node.next_sibling;
                return node;
            },
            .assigned => |*at| {
                const state = slot_helpers.slotState(at.slot) orelse return null;
                while (at.index < state.assigned_nodes.items.len) {
                    const ref = state.assigned_nodes.items[at.index];
                    at.index += 1;
                    if (ref.get()) |node| return node;
                }
                return null;
            },
        }
    }
};

const Search = struct {
    allocator: Allocator,
    document: *Instance,
    /// The styles are read through it: each below the nearest element around it that was read.
    styles: *TreeStyleReader,
    how: How,
    frames: std.ArrayList(Frame) = .empty,
    /// What is found goes by the first paint too.
    wants_paint: bool,
    found: Found = .{},
    /// Nobody has styled the page: the markup is asked before a style is.
    is_unstyled: bool = false,
    /// The page's scrolling area (`boxes`): where the page is scrolled to, and how wide its view is where it goes on to the left.
    scrolled: platform.Point = .{},
    left_of: ?f64 = null,

    fn run(self: *Search, root: *NodeBase) style_engine.Error!void {
        try self.frames.append(self.allocator, .{ .node = root, .element = null, .children = .{ .siblings = root.firstChild() }, .is_open = true });
        while (self.frames.items.len != 0) {
            const top = &self.frames.items[self.frames.items.len - 1];
            const node = top.next() orelse {
                _ = self.frames.pop();
                continue;
            };
            if (top.is_details and details_contents.skips(top.node, node)) continue;
            switch (node.node_type) {
                NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE => try self.text(node),
                NodeBase.ELEMENT_NODE => try self.element(node),
                else => {},
            }
            if (self.found.content) return;
        }
    }

    /// Whether the elements around the next node show what is in them. Where one does not, the search goes on behind it.
    fn isOpen(self: *Search) style_engine.Error!bool {
        for (self.frames.items, 0..) |*frame, i| {
            if (frame.is_open) continue;
            const of = frame.element.?;
            if (try self.opens(frame, of)) continue;
            dropping.from(&self.frames, i);
            return false;
        }
        return true;
    }

    fn opens(self: *const Search, frame: *Frame, of: *Instance) style_engine.Error!bool {
        if (self.is_unstyled) switch (markupOf(frame.node, element_data.ofNode(frame.node) orelse return false)) {
            .hidden, .replaced => return false,
            .shown => {
                frame.is_open = true;
                // (Nothing of the browser's own changes the visibility, and a style above says it for what is under it.)
                frame.by_markup = true;
                return true;
            },
            .asks => {},
        };
        const held = (try self.styles.computedStyle(of)) orelse return false;
        defer held.release();
        if (isHidden(held.style) or hidesContents(of, frame.node, held.style)) return false;
        frame.is_visible = held.style.keyword(.visibility) == .visible;
        frame.is_open = true;
        return true;
    }

    /// 2: "has a text node child, representing non-empty text".
    fn text(self: *Search, node: *NodeBase) style_engine.Error!void {
        const own = node.registeredInstance() orelse return;
        const data = character_data.dataOf(own) orelse return;
        if (!isNonEmpty(data)) return;
        if (!isOfMetadata(node)) self.found.some = true;
        if (!try self.isOpen()) return;
        const frame = &self.frames.items[self.frames.items.len - 1];
        if (!frame.is_visible) return;
        const parent = frame.element orelse if (style_engine.flatTreeParentElement(own)) |host| host else return;
        if (!frame.by_markup and !try self.hasLetters(parent, data)) return;
        if (self.how == .boxes) {
            const rects = try self.rectsOfText(own, data.len, frame.control);
            defer self.allocator.free(rects);
            if (!self.areOnPage(rects)) return;
        }
        self.found = .{ .paint = true, .content = true, .some = true };
    }

    /// Whether letters of `data`, a text in `parent`, are drawn.
    fn hasLetters(self: *Search, parent: *Instance, data: []const u8) style_engine.Error!bool {
        const held = (try self.styles.computedStyle(parent)) orelse return false;
        defer held.release();
        // 5.2.2: "If text will not be painted due to the font face being in its font block period, then return."
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const waiting = try layout_fonts.waitsOf(arena.allocator(), instance_bridge.getNodeBase(parent) orelse return false, held.style);
        var letters: usize = 0;
        var drawn: usize = 0;
        var each = infra.wtf8.codePoints(data);
        while (each.next()) |letter| {
            if (letter <= ' ') continue;
            letters += 1;
            const waits_for_font = for (waiting) |range| {
                if (range.first <= letter and letter <= range.last) break true;
            } else false;
            if (!waits_for_font) drawn += 1;
            if (drawn > 1) return true;
        }
        if (drawn == 0) return false;
        if (letters != 1) return true;
        // "This covers the case where a typographical pseudo-element would override the opacity of the text node."
        const state = element_style.existingOf(parent) orelse return true;
        if (!(state.cached orelse return true).generated.first_letter) return true;
        const first = (try style_engine.computedStyle(parent, "first-letter")) orelse return true;
        defer first.release();
        return !isZero(first.style.get(.opacity));
    }

    fn element(self: *Search, node: *NodeBase) style_engine.Error!void {
        const own = node.registeredInstance() orelse return;
        const data = element_data.ofNode(node) orelse return;
        const what = whatOf(own, node, data, self.styles);
        const around = self.frames.items[self.frames.items.len - 1].control;
        var frame: Frame = .{
            .node = node,
            .element = own,
            .children = childrenOf(node, own),
            .is_open = false,
            .is_details = details_contents.isDetails(node),
            .control = if (isLabelled(data)) own else around,
        };
        if (what == .content) self.found.some = true;
        if (self.how == .contents) {
            const is_paint = what == .frame and self.wants_paint and !self.found.paint;
            if (what != .content and !is_paint) return self.frames.append(self.allocator, frame);
            if (!try self.isOpen() or !try self.isShown(own, node, data)) return;
            if (what == .content) self.found.content = true;
            self.found.paint = true;
            return;
        }
        const held = (try self.styles.computedStyle(own)) orelse return;
        defer held.release();
        if (isHidden(held.style)) return;
        frame.is_visible = held.style.keyword(.visibility) == .visible;
        frame.is_open = true;
        if (frame.is_visible and held.style.display().box != .contents) {
            const is_content = what == .content or self.hasPicture(held.style) or self.isNamed(held.style.get(.content));
            const is_paint = is_content or self.wants_paint and !self.found.paint and (what == .frame or self.hasLook(held.style) or held.style.display().list_item or control_paint.kindOf(own) != null);
            if (is_paint and try self.isOnPage(own, held.style)) {
                self.found.paint = true;
                if (is_content) self.found.content = true;
            }
        }
        if (self.found.content) return;
        try self.generated(own);
        if (self.found.content or hidesContents(own, node, held.style)) return;
        try self.frames.append(self.allocator, frame);
    }

    /// Whether `own`, in what is shown, is shown itself.
    fn isShown(self: *const Search, own: *Instance, node: *const NodeBase, data: element_data.View) style_engine.Error!bool {
        if (self.is_unstyled) switch (markupOf(node, data)) {
            .shown, .replaced => return true,
            .hidden => return false,
            .asks => {},
        };
        const held = (try self.styles.computedStyle(own)) orelse return false;
        defer held.release();
        return !isHidden(held.style) and held.style.keyword(.visibility) == .visible;
    }

    /// 2: "an originating element for a paintable pseudo-element that represents a contentful image or non-empty text".
    fn generated(self: *Search, own: *Instance) style_engine.Error!void {
        const pseudos = style_engine.generatedPseudosForLayout(own);
        for ([_]layout_source.Pseudo{ .before, .after }, [_]bool{ pseudos.before, pseudos.after }) |pseudo, is_there| {
            if (!is_there) continue;
            const held = (try style_engine.computedStyle(own, @tagName(pseudo))) orelse continue;
            defer held.release();
            if (held.style.keyword(.visibility) != .visible or isZero(held.style.get(.opacity))) continue;
            const is_content = self.hasText(held.style.get(.content)) or self.isNamed(held.style.get(.content)) or self.hasPicture(held.style);
            if (!is_content and (!self.wants_paint or self.found.paint or !self.hasLook(held.style))) continue;
            if (self.how == .boxes) {
                const box = (@import("html").layout_reads.pseudoBox(own, pseudo, self.allocator) catch return error.OutOfMemory) orelse continue;
                defer self.allocator.free(box[1]);
                if (!self.areOnPage(box[1])) continue;
            }
            self.found.paint = true;
            if (is_content) self.found.content = true;
        }
    }

    fn hasText(_: *const Search, content: Value) bool {
        if (content != .content) return false;
        const items = if (content.content.alternate) |alternate| content.content.items[0..alternate] else content.content.items;
        for (items) |*item| switch (item.kind) {
            .text => if (isNonEmpty(item.text)) return true,
            .counter, .quote, .leader, .target => return true,
            else => {},
        };
        return false;
    }

    /// 2: "has a background-image which is a contentful image, and its used background-size has non-zero width and height values", and so its border's.
    fn hasPicture(self: *const Search, style: *const ComputedStyle) bool {
        if (self.isNamed(style.get(.background_image))) {
            const size = style.get(.background_size);
            if (size != .image_size or !isZero(size.image_size.axes[0]) and !isZero(size.image_size.axes[1])) return true;
        }
        if (!self.isNamed(style.get(.border_image_source))) return false;
        const width = style.get(.border_image_width);
        if (width != .image_quad) return !isZero(width);
        for (width.image_quad.sides) |side| if (!isZero(side)) return true;
        return false;
    }

    /// Whether `value` names a picture that is there ("url valued" and "available").
    fn isNamed(self: *const Search, value: Value) bool {
        for (value.resourceUrls()) |url| if (resource_loading.pictureOf(self.document, url) != null) return true;
        return false;
    }

    /// Whether the box of an element with `style` is seen by itself.
    fn hasLook(_: *const Search, style: *const ComputedStyle) bool {
        if (style.usedColor(.background_color).a != 0) return true;
        const picture = style.get(.background_image);
        // (A gradient. One that names a picture is asked for apart.)
        if (picture != .keyword and picture.resourceUrls().len == 0) return true;
        if (style.get(.box_shadow) == .box_shadow or style.keyword(.outline_style) != .none) return true;
        inline for (.{ .{ .border_top_style, .border_top_width, .border_top_color }, .{ .border_right_style, .border_right_width, .border_right_color }, .{ .border_bottom_style, .border_bottom_width, .border_bottom_color }, .{ .border_left_style, .border_left_width, .border_left_color } }) |side| {
            const line = style.keyword(side[0]);
            if (line != .none and line != .hidden and !isZero(style.get(side[1])) and style.usedColor(side[2]).a != 0) return true;
        }
        return false;
    }

    /// 2: "paintable bounding rect intersects with the scrolling area of the document".
    fn isOnPage(self: *Search, own: *Instance, style: *const ComputedStyle) style_engine.Error!bool {
        if (self.how != .boxes) return true;
        // (What the page's own background is has no edge, CSS Backgrounds 3 2.11.1.)
        if (isPageItself(own) and (style.usedColor(.background_color).a != 0 or style.get(.background_image) != .keyword)) return true;
        const rects = @import("html").layout_reads.clientRects(own, self.allocator) catch return error.OutOfMemory;
        defer self.allocator.free(rects);
        return self.areOnPage(rects);
    }

    fn rectsOfText(self: *Search, own: *Instance, len: usize, control: ?*Instance) style_engine.Error![]const platform.Rect {
        const layout_reads = @import("html").layout_reads;
        if (control) |of| return layout_reads.clientRects(of, self.allocator) catch error.OutOfMemory;
        return layout_reads.textRects(own, 0, len, self.allocator) catch error.OutOfMemory;
    }

    fn areOnPage(self: *const Search, rects: []const platform.Rect) bool {
        for (rects) |rect| {
            if (rect.width <= 0 or rect.height <= 0) continue;
            const x = rect.x + self.scrolled.x;
            if (rect.y + self.scrolled.y + rect.height <= 0) continue;
            if (if (self.left_of) |width| x < width else x + rect.width > 0) return true;
        }
        return false;
    }
};

fn search(document: *Instance, how: How, wants_paint: bool) style_engine.Error!Found {
    const allocator = runtime.allocatorOf(document);
    var styles: TreeStyleReader = .init(allocator);
    defer styles.deinit();
    var it: Search = .{
        .allocator = allocator,
        .document = document,
        .styles = &styles,
        .how = if (how == .boxes and platform.capabilities.layout == .unsupported) .styles else how,
        .wants_paint = wants_paint,
    };
    defer it.frames.deinit(allocator);
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return .{};
    if (it.how == .contents) {
        // The background of the page, which needs the style of no more than the elements that are around all of its content.
        it.is_unstyled = isUnstyled(document);
        if (wants_paint) for ([_]?*Instance{ root, bodyOf(document) }) |one| {
            if (it.is_unstyled) if (element_data.of(one orelse continue)) |data| if (hasNoColor(data)) continue;
            const held = (try styles.computedStyle(one orelse continue)) orelse break;
            defer held.release();
            if (isHidden(held.style)) break;
            if (held.style.keyword(.visibility) == .visible and held.style.usedColor(.background_color).a != 0) it.found.paint = true;
        };
    } else if (it.how == .boxes) {
        it.scrolled = @import("html").layout_reads.viewportScrollPosition(document) orelse .{};
        it.left_of = try leftOf(document, root);
        // (Nothing of the styles moves for the boxes once the page is laid out.)
        _ = @import("html").layout_reads.layoutBox(root);
    }
    try it.run(instance_bridge.getNodeBase(document) orelse return .{});
    return it.found;
}

fn isUnstyled(document: *Instance) bool {
    return (document_internals.getInternal(document) orelse return false).style_engine.isUnstyled(document);
}

/// Where the view of `document` ends on the right, if its page goes on to the left (CSS Writing Modes 4 8, "the principal writing mode": the body's).
fn leftOf(document: *Instance, root: *Instance) style_engine.Error!?f64 {
    const held = (try style_engine.computedStyle(bodyOf(document) orelse root, null)) orelse return null;
    defer held.release();
    if (held.style.keyword(.direction) != .rtl) return null;
    return (@import("html").layout_reads.layoutBox(root) orelse return null).client.width;
}

fn bodyOf(document: *Instance) ?*Instance {
    return interfaces.Document.get_body(document) catch null;
}

fn isPageItself(own: *Instance) bool {
    const node = instance_bridge.getNodeBase(own) orelse return false;
    const parent = node.parent_node orelse return false;
    if (parent.node_type == NodeBase.DOCUMENT_NODE) return true;
    const data = element_data.ofNode(node) orelse return false;
    return data.name.is(.html, "body") and (parent.parent_node orelse return false).node_type == NodeBase.DOCUMENT_NODE;
}

fn childrenOf(node: *NodeBase, own: *Instance) Children {
    if (node.is_shadow_host) if (shadow_hosts.rootForHost(own)) |shadow| return .{ .siblings = if (instance_bridge.getNodeBase(shadow)) |root| root.firstChild() else null };
    if (slot_helpers.slotState(node)) |state| if (state.hasAssignedNodes()) return .{ .assigned = .{ .slot = node } };
    return .{ .siblings = node.firstChild() };
}

/// A control whose text stands in the tree, and is in its own box.
fn isLabelled(data: element_data.View) bool {
    return data.name.is(.html, "textarea");
}

/// Whether nothing of what is in `own` is seen: it is skipped, or stands there for who cannot show the element.
fn hidesContents(own: *Instance, node: *const NodeBase, style: *const ComputedStyle) bool {
    const data = element_data.ofNode(node) orelse return false;
    // (An option is a select's that is shown with what is chosen, or with a part of its list, whatever its options' own styles are.)
    if (data.name.is(.html, "select")) return true;
    if (isLabelled(data)) return content_visibility.skipsNow(own, style);
    return layout_source.skipsContents(own, node, style);
}

/// Whether `text` stands in an element whose text no page shows: what one says there is not for a reader.
fn isOfMetadata(text: *const NodeBase) bool {
    const data = element_data.ofNode(text.parent_node orelse return false) orelse return false;
    return data.name.namespace == .html and (markup_names.get(data.name.local_name) == .hidden or data.name.is(.html, "noscript"));
}

const What = enum {
    /// Nothing by itself: what is in it may be something.
    nothing,
    /// "The enclosing box of a paintable iframe", and the controls of a player: a paint, and no content of this page.
    frame,
    content,
};

/// 2: the kinds of contentful elements, apart from a text and from what a style brings.
fn whatOf(own: *Instance, node: *NodeBase, data: element_data.View, styles: *TreeStyleReader) What {
    const name = data.name;
    if (name.namespace == .svg) return if (name.is(.svg, "svg") and hasDrawing(node, styles)) .content else .nothing;
    if (name.namespace != .html) return .nothing;
    const is_content = if (name.is(.html, "img"))
        image_sources.imageSize(own) != null
    else if (name.is(.html, "canvas"))
        // "With its context mode set to any value other than none."
        hasContext(own)
    else if (name.is(.html, "video"))
        if (image_sources.posterOf(own) != null or hasFrame(own)) true else if (element_data.hasAttribute(data, "controls")) return .frame else false
    else if (name.is(.html, "input"))
        image_sources.buttonPicture(own) != null or hasValue(own)
    else if (name.is(.html, "object"))
        image_sources.embeddedPicture(own, .object) != null
    else if (name.is(.html, "embed"))
        image_sources.embeddedPicture(own, .embed) != null
    else if (name.is(.html, "select"))
        hasTextWithin(node)
    else if (name.is(.html, "textarea"))
        hasPlaceholder(data) and (interfaces.HTMLTextAreaElement.get_textLength(own) catch 1) == 0
    else if (name.is(.html, "iframe") or name.is(.html, "frame"))
        return .frame
    else
        false;
    return if (is_content) .content else .nothing;
}

fn hasContext(canvas: *Instance) bool {
    if (image_sources.canvasBitmap(canvas) != null or image_sources.canvasShownSize(canvas) != null) return true;
    // (One that shows the bitmaps it is given.)
    return switch (image_sources.canvasUsability(canvas)) {
        .good => |source| source.pixels.len != 0,
        else => false,
    };
}

/// "The first video frame and the frame is available."
fn hasFrame(video: *Instance) bool {
    const ready = interfaces.HTMLMediaElement.get_readyState(video) catch return false;
    return ready >= interfaces.HTMLMediaElement.get_HAVE_CURRENT_DATA() and (interfaces.HTMLVideoElement.get_videoWidth(video) catch 0) != 0;
}

/// "An input element with a non-empty value attribute", where it shows that: its value, and where it has none its placeholder, a text as good as any, which Chrome
/// 160 and Firefox 162 count too.
fn hasValue(input: *Instance) bool {
    const kind = control_paint.kindOf(input) orelse return false;
    switch (kind) {
        .text, .date, .button => {},
        else => return false,
    }
    var value = interfaces.HTMLInputElement.get_value(input) catch return false;
    defer value.deinit(input.ctx.allocator);
    if (value.asSlice().len == 0 and kind == .text) return hasPlaceholder(element_data.of(input) orelse return false);
    return isNonEmpty(value.asSlice());
}

fn hasPlaceholder(data: element_data.View) bool {
    return isNonEmpty(element_data.getAttributeValue(data, "placeholder", null));
}

/// "An svg element with rendered descendants."
fn hasDrawing(svg: *NodeBase, styles: *TreeStyleReader) bool {
    var at = svg.firstChild();
    while (at) |node| {
        const goes_in = switch (drawnIn(node, styles) catch return false) {
            .drawn => return true,
            .hidden => false,
            .holds => true,
        };
        at = if (goes_in) refcount.nextInTree(svg, node) else behind(svg, node);
    }
    return false;
}

/// The node behind `node` and all that is in it, in the tree of `root`.
fn behind(root: *NodeBase, node: *NodeBase) ?*NodeBase {
    var at = node;
    while (at != root) : (at = at.parent_node orelse return null) if (at.next_sibling) |sibling| return sibling;
    return null;
}

fn drawnIn(node: *NodeBase, styles: *TreeStyleReader) style_engine.Error!enum { drawn, hidden, holds } {
    if (node.node_type != NodeBase.ELEMENT_NODE) return .hidden;
    const data = element_data.ofNode(node) orelse return .hidden;
    if (data.name.namespace != .svg) return .hidden;
    const Kind = enum { shape, text, picture, holds };
    const kinds: std.StaticStringMap(Kind) = .initComptime(.{
        .{ "rect", .shape },    .{ "circle", .shape },   .{ "ellipse", .shape }, .{ "line", .shape },          .{ "path", .shape },
        .{ "polygon", .shape }, .{ "polyline", .shape }, .{ "use", .shape },     .{ "foreignObject", .shape }, .{ "text", .text },
        .{ "image", .picture }, .{ "g", .holds },        .{ "a", .holds },       .{ "svg", .holds },           .{ "switch", .holds },
    });
    // (What is in a definition, a pattern or a mask is rendered where something names it.)
    const kind = kinds.get(data.name.local_name) orelse return .hidden;
    const own = node.registeredInstance() orelse return .hidden;
    const held = (try styles.computedStyle(own)) orelse return .hidden;
    defer held.release();
    if (isHidden(held.style)) return .hidden;
    const is_drawn = switch (kind) {
        .holds => return .holds,
        .shape => true,
        .picture => image_sources.svgPicture(own) != null,
        .text => hasTextWithin(node),
    };
    return if (is_drawn and held.style.keyword(.visibility) == .visible) .drawn else .hidden;
}

fn hasTextWithin(root: *NodeBase) bool {
    var at: ?*NodeBase = root;
    while (at) |node| : (at = refcount.nextInTree(root, node)) {
        if (node.node_type != NodeBase.TEXT_NODE) continue;
        if (isNonEmpty(character_data.dataOf(node.registeredInstance() orelse continue) orelse continue)) return true;
    }
    return false;
}
