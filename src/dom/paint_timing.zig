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
//!   them hides it. What is in a hidden element is passed over whole. Where nobody has read a style of the document yet, its markup says that (`markupOf`), for
//!   each element that no rule of its sheets may hide (style/hiding_names.zig): the first styles have the browser's own sheets read, which holds nearly a megabyte
//!   and costs more than a small page's whole load (GitHub #2589). Styles are read where nothing is seen for certain, and something may be.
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
const box_picture = @import("box_picture");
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
const largest_paint = @import("largest_paint.zig");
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
const hiding_names = @import("style/hiding_names.zig");
const HidingNames = hiding_names.HidingNames;
const Instance = runtime.Instance;
const Largest = largest_paint.Largest;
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
    /// Its largest paint was asked for once.
    was_asked: bool = false,
    /// A picture that one of its styles names came since it was looked at.
    pictured: bool = false,
    /// The version that its tree had when it was looked at last (and `DocumentCounts.looks_otherwise`).
    tree: u41 = 0,
    /// What the update that goes on has found.
    found: Found = .{},
    /// The moments, on the Browser's clock: of the first paint and of the first of its content.
    first_ns: ?i64 = null,
    contentful_ns: ?i64 = null,
    /// 5.2, the "set of previously reported paints".
    reported: Which = .{},
    /// Somebody asked for the largest of its paints, and it is not decided yet (dom.largest_paint). OWNED.
    largest: ?*Largest = null,
    /// When what is in it came, for who asks late.
    moments: largest_paint.Moments = .{},
    /// Its user scrolled it, or gave it an input: no later paint is the largest.
    ended_ns: ?i64 = null,
    /// What the Browser's navigation observer was told.
    told: Which = .{},
    /// Which elements the sheets may hide, while nobody has read a style of it (`unread`). OWNED.
    hiding: ?*HidingNames = null,

    pub const Which = packed struct { first: bool = false, contentful: bool = false };

    fn forgetHiding(self: *Paints) void {
        const hiding = self.hiding orelse return;
        self.hiding = null;
        hiding.deinit();
        self.allocator.destroy(hiding);
    }

    pub fn destroy(self: *Paints) void {
        if (self.largest) |largest| largest.destroy();
        self.moments.deinit(self.allocator);
        self.forgetHiding();
        self.allocator.destroy(self);
    }
};

fn paintsOf(document: *Instance) ?*Paints {
    return (document_internals.getInternal(document) orelse return null).paints;
}

/// What is kept of `document` for who asked for the largest of its paints.
pub fn largestOf(document: *Instance) ?*Largest {
    return (paintsOf(document) orelse return null).largest;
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
    looksOtherwise(document);
    refcount.watchRendering(document, true);
}

/// Whether a change of `document` may bring its first content, or a larger one that somebody listens for (who rests between two looks: `Largest.rest`).
pub fn waits(document: *Instance) bool {
    const paints = paintsOf(document) orelse return false;
    return paints.waits or paints.largest != null and paints.largest.?.rest == null;
}

/// Whether an update of the rendering of `document` has anything to mark.
pub fn isToMark(document: *Instance) bool {
    const paints = paintsOf(document) orelse return false;
    return paints.waits or paints.largest != null;
}

/// Whether there is something to look at in `document`, whose tree has the version `tree`: it waits, and has changed since it was looked at. (What an animation
/// does with the time alone has its own frames, and an update looks whoever asked for it.)
pub fn isDue(document: *Instance, tree: u41) bool {
    const paints = paintsOf(document) orelse return false;
    return waits(document) and (paints.tree != tree or (refcount.documentCounts(document) orelse return false).looks_otherwise) and !isBlank(document);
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
    const counts = refcount.documentCounts(document) orelse return;
    const paints = paintsOf(document) orelse return;
    if (!paints.is_bare) counts.looks_otherwise = true;
}

/// Something of `document` may look otherwise with no change of its tree: a style sheet came, or a picture.
pub fn looksOtherwise(document: *Instance) void {
    // (One that is not made whole, or goes, shows nothing.)
    if (refcount.documentCounts(document)) |counts| counts.looks_otherwise = true;
}

/// The page of `document` was scrolled, or a box in it: what was out of sight may be seen.
pub fn scrolled(document: *Instance) void {
    if (largestOf(document)) |largest| largest.looks_whole = true;
    looksOtherwise(document);
}

/// Whether it waits for more than a change of its own: for its frame to be seen.
pub fn waitsForFrame(document: *Instance) bool {
    const paints = paintsOf(document) orelse return false;
    return paints.unseen and waits(document);
}

/// Something in `document` may be seen from here on that no change of its tree says: a canvas has a context, a video its first frame.
pub fn mayShow(document: *Instance) void {
    if (!waits(document)) return;
    looksOtherwise(document);
    update_the_rendering.boxesMayMove(document);
}

/// A font that a style sheet of `document` brings is there: what waited for it is seen.
pub fn fontCame(document: *Instance) void {
    if (largestOf(document)) |largest| largest.looks_whole = largest.looks_whole or largest.waits_for_font;
    mayShow(document);
}

/// A picture that a style of `document` names is there.
pub fn pictureCame(document: *Instance, picture: *const resource_loading.Fetched) void {
    const paints = paintsOf(document) orelse return;
    if (!isToMark(document)) return;
    if (paints.largest) |largest| largest.looks_whole = largest.looks_whole or largest.mayBe(picture.encoded, picture.size.seen());
    paints.pictured = true;
    looksOtherwise(document);
    update_the_rendering.boxesMayMove(document);
}

/// What an update of the rendering shows of `document`, once its styles and its boxes are settled (HTML 8.1.7.3 step 16, whose last part this is): the styles that
/// it makes are the update's, as those of the boxes that a browser draws.
pub fn look(document: *Instance) void {
    const paints = paintsOf(document) orelse return;
    paints.found = .{};
    if (!waits(document)) return;
    const has_moved = hasMoved(document, paints);
    if (paints.largest) |largest| largest.has_moved = largest.has_moved or has_moved;
    if (refcount.documentCounts(document)) |counts| {
        counts.looks_otherwise = false;
        paints.tree = counts.version.tree;
    }
    const work = if (isUnstyled(document)) null else script_timing.beginStyleOrLayoutWork(document, .style);
    defer script_timing.endStyleOrLayoutWork(work);
    paints.unseen = !(isSeen(document) catch return);
    // What no one can see paints nothing. (A frame that is shown later is looked at then.)
    if (paints.unseen) {
        if (paints.largest) |largest| largest.has_moved = true;
        return;
    }
    if (isTraced(document)) askLargest(document, paints, false);
    if (paints.waits) {
        const how: How = if (paints.listened or isTraced(document)) .boxes else if (paints.pictured) .styles else .contents;
        // (Without the memory for it the next update looks.)
        paints.found = search(document, how, paints.first_ns == null, null) catch return;
        paints.is_bare = how == .contents and !paints.found.some;
    }
    paints.pictured = false;
    const largest = paints.largest orelse return;
    if (largest.rest != null or !largest.has_moved) return;
    // (What fades in, or comes in from the side, is seen with no change but the time.)
    largest.has_moved = largest.follows(document);
    if (mayBeLarger(document, largest) catch true) gather(document, paints, largest) catch {
        largest.has_moved = true;
    };
    const now_ns: i64 = @intCast(update_the_rendering.loopClock(document.ctx).monotonicNow().ns);
    largest.rests(document, now_ns);
    paints.moments.clear();
}

/// Whether a look at `document` may find what is larger than the largest until now: a text or a picture that has come since the last one, and has the letters or the pixels for it, or something that
/// was hidden then. (Nothing is laid out for the answer, which most looks at a page end with. What comes into sight by a move of its box alone is found by the one look for all that is there, and when the page is scrolled.)
fn mayBeLarger(document: *Instance, largest: *Largest) style_engine.Error!bool {
    if (largest.looksWhole()) return true;
    for (largest.hidden.items) |link| {
        if (!link.isLive()) continue;
        const held = (try style_engine.computedStyle(link.instance, null)) orelse continue;
        defer held.release();
        if (!isHidden(held.style) and !hidesContents(link.instance, instance_bridge.getNodeBase(link.instance) orelse continue, held.style)) {
            largest.looks_whole = true;
            return true;
        }
    }
    dropping.all(&largest.coming_by);
    if (instance_bridge.getNodeBase(document)) |node| if (@import("style/invalidation.zig").engineOfNode(node)) |engine| try largest.generating.read(engine);
    const allocator = runtime.allocatorOf(document);
    var styles: TreeStyleReader = .init(allocator);
    defer styles.deinit();
    var news: largest_paint.News = .{ .largest = largest };
    var it: Search = .{ .allocator = allocator, .document = document, .styles = &styles, .how = .contents, .wants_paint = false, .news = &news, .unread = if (isUnstyled(document)) .{} else null };
    defer it.frames.deinit(allocator);
    try it.run(instance_bridge.getNodeBase(document) orelse return false);
    if (!it.found.content) largest.cameToEnd();
    return it.found.content;
}

/// Whether something of `document` may look otherwise than when it was looked at last.
fn hasMoved(document: *Instance, paints: *const Paints) bool {
    const counts = refcount.documentCounts(document) orelse return false;
    return counts.looks_otherwise or paints.pictured or paints.tree != counts.version.tree;
}

/// The rest between two looks is over (`Largest.rests`).
pub fn rested(document: *Instance) void {
    const paints = paintsOf(document) orelse return;
    const largest = paints.largest orelse return;
    refcount.watchRendering(document, true);
    if (largest.has_moved or hasMoved(document, paints)) update_the_rendering.requestFrame(document);
}

/// The texts and the pictures of `document` that `largest` has not seen.
fn gather(document: *Instance, paints: *Paints, largest: *Largest) style_engine.Error!void {
    if (platform.capabilities.layout == .unsupported) return;
    const layout_reads = @import("html").layout_reads;
    const width, const height = @import("html").visible_area.viewportOf(document) orelse return;
    var it: largest_paint.Gather = .{ .allocator = largest.allocator, .largest = largest, .moments = &paints.moments, .document = document, .now_ns = @intCast(update_the_rendering.loopClock(document.ctx).monotonicNow().ns), .viewport = .{ width, height }, .scrolled = if (paints.ended_ns != null) layout_reads.viewportScrollPosition(document) orelse .{} else .{} };
    defer it.deinit();
    it.is_whole = largest.looksWhole();
    if (it.is_whole) {
        if (largest.givesWhole()) largest.had_whole = true;
        largest.looks_whole = false;
        largest.waits_for_font = false;
        dropping.all(&largest.hidden);
    }
    dropping.all(&largest.coming_by);
    _ = try search(document, .boxes, false, &it);
    largest.cameToEnd();
    try it.finish();
}

/// A script of `realm` observes the largest paint of its document: from now on, and, where `wants_past`, what has been.
pub fn askedLargest(realm: runtime.Context, wants_past: bool) void {
    const window = global_settings.liveGlobalOf(realm) orelse return;
    if (window.stateAs(interfaces.Window.State) == null) return;
    const document = interfaces.Window.get_document(window) catch return;
    askLargest(document, paintsOf(document) orelse return, wants_past);
}

const frame_ns = std.time.ns_per_s / 60;

fn askLargest(document: *Instance, paints: *Paints, wants_past: bool) void {
    if (paints.largest) |largest| {
        largest.wants_past = largest.wants_past or wants_past;
        return;
    }
    if (paints.was_asked) return;
    const next = runtime.SlabAllocator.ownerOf(document).generationNow();
    // (What the task that asks has made, and those before it since the last moment.)
    const now_ns: i64 = @intCast(update_the_rendering.loopClock(document.ctx).monotonicNow().ns);
    if (paints.ended_ns == null) paints.moments.add(runtime.allocatorOf(document), next, now_ns);
    // (A page that has shown nothing yet has no past, and what came in the last frame is in the next.)
    const past_ns = if (paints.contentful_ns == null) std.math.minInt(i64) else now_ns - frame_ns;
    paints.largest = Largest.create(runtime.allocatorOf(document), next, past_ns, wants_past) catch return;
    paints.was_asked = true;
    refcount.watchRendering(document, true);
    update_the_rendering.requestFrame(document);
}

/// A task of `document` ended at `at_ns`: what is there now came no later.
// inline: every task of a page ends here.
pub inline fn taskEnded(document: *Instance, at_ns: i64) void {
    const paints = paintsOf(document) orelse return;
    if (paints.was_asked and paints.largest == null or paints.ended_ns != null) return;
    paints.moments.note(runtime.allocatorOf(document), runtime.SlabAllocator.ownerOf(document).generationNow(), at_ns);
}

/// Largest Contentful Paint 4.1 and 4.2 step 2: the user has scrolled `target`, or given its page an input. (The specification says each trusted scroll event. One that the page brings about itself,
/// as a row of pictures that it turns does while it loads, says nothing of a user: docs/deviations.md.)
pub fn interacted(target: *Instance) void {
    const window = global_settings.liveGlobalOf(target.ctx) orelse return;
    if (window.stateAs(interfaces.Window.State) == null) return;
    const document = interfaces.Window.get_document(window) catch return;
    const paints = paintsOf(document) orelse return;
    if (paints.ended_ns != null) return;
    paints.ended_ns = @intCast(update_the_rendering.loopClock(document.ctx).monotonicNow().ns);
    const largest = paints.largest orelse return;
    if (!largest.has_moved and !hasMoved(document, paints)) return endLargest(document, paints);
    // (What came before it and nobody has looked at yet is looked at still.)
    largest.goesOn();
    refcount.watchRendering(document, true);
    update_the_rendering.requestFrame(document);
}

fn endLargest(document: *Instance, paints: *Paints) void {
    if (paints.largest) |largest| largest.destroy();
    paints.largest = null;
    paints.moments.deinit(runtime.allocatorOf(document));
    update_the_rendering.waitsNoMore(document);
}

/// 5.3.2 "mark paint timing", steps 10.1 and 10.2, for `document`, whose browsing context is eligible: `now_ns` is the rendering update end time of its paint
/// timing info.
pub fn mark(document: *Instance, now_ns: i64) void {
    const paints = paintsOf(document) orelse return;
    defer if (paints.largest) |largest| {
        // 10.3.
        largest.report(document, now_ns, paints.contentful_ns, paints.ended_ns);
        if (paints.ended_ns != null) endLargest(document, paints);
    };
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
        paints.forgetHiding();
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
        const found = search(document, .boxes, true, null) catch Found{ .paint = true, .content = true };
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
        if (try Unread.of(around)) |unread| {
            // (The names are kept while it waits itself.)
            defer if (paintsOf(around)) |paints| if (!paints.waits) paints.forgetHiding();
            if (unread.shows(container)) {
                at = around;
                continue;
            }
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

/// Who says of a document whose styles nobody has read what is seen in it: its markup, and for the elements that its sheets may hide nobody does.
const Unread = struct {
    /// Null: it has no sheet but the browser's own.
    hiding: ?*HidingNames = null,

    /// Null: its styles have been read, and say it.
    fn of(document: *Instance) Allocator.Error!?Unread {
        const internal = document_internals.getInternal(document) orelse return null;
        const engine = &internal.style_engine;
        if (engine.isUnstyled(document)) return .{};
        const paints = internal.paints orelse return null;
        if (engine.hasActiveSheets()) {
            paints.forgetHiding();
            return null;
        }
        const hiding = paints.hiding orelse made: {
            const made = try paints.allocator.create(HidingNames);
            made.* = .init(paints.allocator);
            paints.hiding = made;
            break :made made;
        };
        try hiding.read(engine, document);
        return .{ .hiding = hiding };
    }

    fn says(self: Unread, node: *const NodeBase, data: element_data.View) Markup {
        const own = markupOf(node, data);
        const hiding = self.hiding orelse return own;
        return switch (own) {
            .asks => .asks,
            // (A sheet may show what has the attribute. What no page shows, a title or a script, is taken for hidden whatever they say.)
            .hidden => if (element_data.hasAttribute(data, "hidden")) .asks else .hidden,
            .shown, .replaced => if (hiding.mayHide(data, node.is_shadow_host, if (node.parent_node) |parent| parent.is_shadow_host else false)) .asks else own,
        };
    }

    /// Whether `container` is shown for certain. (Where it is not, the styles say it.)
    fn shows(self: Unread, container: *Instance) bool {
        var node = instance_bridge.getNodeBase(container) orelse return false;
        if (!node.is_connected) return false;
        var is_container = true;
        while (true) {
            const data = element_data.ofNode(node) orelse return false;
            switch (self.says(node, data)) {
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

    /// What is painted behind the whole page, whose own two elements `page` are.
    fn background(self: Unread, document: *Instance, page: [2]?*Instance) Allocator.Error!HidingNames.Background {
        var of_sheets: HidingNames.Background = .none;
        if (self.hiding) |hiding| of_sheets = try hiding.background(&document_internals.getInternal(document).?.style_engine, document, .{ if (page[0]) |its| element_data.of(its) else null, if (page[1]) |its| element_data.of(its) else null });
        for (page) |one| {
            const own = one orelse continue;
            const data = element_data.of(own) orelse continue;
            if (!hasNoColor(data)) return .asks;
            if (of_sheets == .painted and self.hiding.?.mayHide(data, false, false)) return .asks;
        }
        return of_sheets;
    }
};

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
    if (data.name.is(.svg, "svg")) return if (isDrawnPlainly(data)) .replaced else .asks;
    if (data.name.namespace != .html) return .asks;
    const name = data.name.local_name;
    if (data.name.is(.html, "input") and std.ascii.eqlIgnoreCase(element_data.getAttributeValue(data, "type", null), "hidden")) return .hidden;
    const own: Markup = if (std.mem.indexOfScalar(u8, name, '-') != null) .shown else markup_names.get(name) orelse return if (data.name.is(.html, "noscript") and runsScripts(node)) .hidden else .asks;
    // What says something else than the name does; and the two rules of the sheet for an element in another (a form in a table, a button in a select).
    if (hiding_names.mayHideItself(element_data.getAttributeValue(data, "style", null))) return .asks;
    for ([_][]const u8{ "hidden", "popover", "face" }) |attribute| if (element_data.hasAttribute(data, attribute)) {
        return if (own != .hidden and std.mem.eql(u8, attribute, "hidden") and !std.ascii.eqlIgnoreCase(element_data.getAttributeValue(data, "hidden", null), "until-found")) .hidden else .asks;
    };
    if (data.name.is(.html, "form") or data.name.is(.html, "button")) {
        const parent = node.parent_node orelse return .asks;
        const around = element_data.ofNode(parent) orelse return own;
        if (around.name.namespace != .html or markup_parents.has(around.name.local_name)) return .asks;
    }
    return own;
}

/// Whether nothing that an element of a drawing says of itself may hide it.
fn isDrawnPlainly(data: element_data.View) bool {
    for ([_][]const u8{ "display", "visibility", "opacity" }) |attribute| if (element_data.hasAttribute(data, attribute)) return false;
    return !hiding_names.mayHideItself(element_data.getAttributeValue(data, "style", null));
}

/// `@media (scripting)`, in which the sheet hides a noscript.
fn runsScripts(node: *const NodeBase) bool {
    return @import("style/hooks.zig").mediaValues(node.documentInstance() orelse return false).scripting == .enabled;
}

const markup_parents: std.StaticStringMap(void) = .initComptime(.{ .{"table"}, .{"thead"}, .{"tbody"}, .{"tfoot"}, .{"tr"}, .{"select"} });

/// The names that a page's first content is likely to stand in, and those that hide it always.
pub const markup_names: std.StaticStringMap(Markup) = .initComptime(.{
    .{ "html", .shown },      .{ "body", .shown },       .{ "div", .shown },      .{ "p", .shown },         .{ "span", .shown },
    .{ "a", .shown },         .{ "b", .shown },          .{ "strong", .shown },   .{ "i", .shown },         .{ "em", .shown },
    .{ "u", .shown },         .{ "s", .shown },          .{ "small", .shown },    .{ "big", .shown },       .{ "sub", .shown },
    .{ "sup", .shown },       .{ "code", .shown },       .{ "kbd", .shown },      .{ "samp", .shown },      .{ "tt", .shown },
    .{ "pre", .shown },       .{ "blockquote", .shown }, .{ "q", .shown },        .{ "cite", .shown },      .{ "mark", .shown },
    .{ "abbr", .shown },      .{ "time", .shown },       .{ "center", .shown },   .{ "font", .shown },      .{ "label", .shown },
    .{ "h1", .shown },        .{ "h2", .shown },         .{ "h3", .shown },       .{ "h4", .shown },        .{ "h5", .shown },
    .{ "h6", .shown },        .{ "hgroup", .shown },     .{ "header", .shown },   .{ "footer", .shown },    .{ "main", .shown },
    .{ "nav", .shown },       .{ "aside", .shown },      .{ "section", .shown },  .{ "article", .shown },   .{ "address", .shown },
    .{ "figure", .shown },    .{ "figcaption", .shown }, .{ "ul", .shown },       .{ "ol", .shown },        .{ "li", .shown },
    .{ "dl", .shown },        .{ "dt", .shown },         .{ "dd", .shown },       .{ "menu", .shown },      .{ "form", .shown },
    .{ "fieldset", .shown },  .{ "legend", .shown },     .{ "button", .shown },   .{ "details", .shown },   .{ "summary", .shown },
    .{ "table", .shown },     .{ "thead", .shown },      .{ "tbody", .shown },    .{ "tfoot", .shown },     .{ "tr", .shown },
    .{ "td", .shown },        .{ "th", .shown },         .{ "caption", .shown },  .{ "img", .shown },       .{ "picture", .shown },
    .{ "textarea", .shown },  .{ "input", .replaced },   .{ "video", .replaced }, .{ "select", .replaced }, .{ "iframe", .replaced },
    .{ "canvas", .replaced }, .{ "head", .hidden },      .{ "title", .hidden },   .{ "script", .hidden },   .{ "style", .hidden },
    .{ "template", .hidden }, .{ "link", .hidden },      .{ "meta", .hidden },    .{ "base", .hidden },     .{ "datalist", .hidden },
    .{ "noembed", .hidden },  .{ "noframes", .hidden },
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
    /// The element whose box is the block that a text in it stands in.
    block: ?*Instance = null,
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
    /// It looks for each text and each picture, and tells them, in place of the first.
    gather: ?*largest_paint.Gather = null,
    /// It looks only whether something has come that may be larger (`mayBeLarger`), with `contents`.
    news: ?*largest_paint.News = null,
    /// Nobody has read a style of the page: its markup is asked before a style is.
    unread: ?Unread = null,
    /// No style is read at all. What only one would say is passed over, and `is_unsure` then.
    is_sure: bool = false,
    is_unsure: bool = false,
    /// A font is on its way whose letters nobody sees until it is there.
    waits_for_font: bool = false,
    /// A rule is for a ::first-letter or a ::first-line.
    has_first_letters: bool = false,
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

    /// It tells of what has come since the last look, and reads the styles of nothing else but what that stands in.
    fn isPart(self: *const Search) bool {
        return if (self.gather) |its| !its.is_whole else false;
    }

    fn lookedFor(self: *const Search) ?*Largest {
        if (self.news) |its| return its.largest;
        return if (self.gather) |its| its.largest else null;
    }

    /// Whether the elements around the next node show what is in them. Where one does not, the search goes on behind it.
    fn isOpen(self: *Search) style_engine.Error!bool {
        for (self.frames.items, 0..) |*frame, i| {
            if (frame.is_open) continue;
            const of = frame.element.?;
            if (try self.opens(frame, of, if (i == 0) null else self.frames.items[i - 1].block)) continue;
            // (What has come is in it, and is looked at when it is shown.)
            if (self.lookedFor()) |largest| try largest.hides(of);
            dropping.from(&self.frames, i);
            return false;
        }
        return true;
    }

    fn opens(self: *Search, frame: *Frame, of: *Instance, around: ?*Instance) style_engine.Error!bool {
        if (self.gather == null) if (self.unread) |unread| switch (unread.says(frame.node, element_data.ofNode(frame.node) orelse return false)) {
            .hidden, .replaced => return false,
            .shown => {
                frame.is_open = true;
                // (Nothing of the browser's own changes the visibility, and a style above says it for what is under it.)
                frame.by_markup = true;
                return true;
            },
            .asks => if (self.isLeftOpen()) return false,
        };
        const held = (try self.styles.computedStyle(of)) orelse return false;
        defer held.release();
        if (isHidden(held.style) or hidesContents(of, frame.node, held.style)) return false;
        frame.is_visible = held.style.keyword(.visibility) == .visible;
        frame.is_open = true;
        if (self.gather != null) frame.block = blockOf(of, element_data.ofNode(frame.node) orelse return false, held.style, around);
        return true;
    }

    /// Whether what only a style says is left open.
    fn isLeftOpen(self: *Search) bool {
        self.is_unsure = self.is_unsure or self.is_sure;
        return self.is_sure;
    }

    /// The element whose box is the block that a text in `own` stands in; `around` is that of a text beside `own`.
    fn blockOf(own: *Instance, data: element_data.View, style: *const ComputedStyle, around: ?*Instance) *Instance {
        // (A token of a formula has its text for itself.)
        if (data.name.namespace == .mathml) return own;
        const display = style.display();
        return if (display.box == .contents or display.box == .normal and display.outer == .inline_ and display.inner == .flow) around orelse own else own;
    }

    /// 2: "has a text node child, representing non-empty text".
    fn text(self: *Search, node: *NodeBase) style_engine.Error!void {
        const own = node.registeredInstance() orelse return;
        const data = character_data.dataOf(own) orelse return;
        if (!isNonEmpty(data)) return;
        if (!isOfMetadata(node)) self.found.some = true;
        if (self.lookedFor()) |largest| try largest.comesBy(own);
        if (self.news != null or self.isPart()) if (!self.lookedFor().?.isNew(own)) return;
        if (!try self.isOpen()) return;
        const frame = &self.frames.items[self.frames.items.len - 1];
        if (!frame.is_visible) return;
        if (self.gather) |its| if (frame.block) |block| if (its.largest.hasSeen(block, 0)) return;
        const parent = frame.element orelse if (style_engine.flatTreeParentElement(own)) |host| host else return;
        if ((!frame.by_markup or self.waits_for_font) and (self.isLeftOpen() or !try self.hasLetters(parent, data))) return;
        if (self.news) |its| {
            const held = (try self.styles.computedStyle(parent)) orelse return;
            defer held.release();
            self.found.content = its.hasText(data.len, try box_picture.lengths.of(self.allocator, held.style.get(.font_size), 0) orelse 16);
            return;
        }
        if (self.gather != null and !try self.hasInk(parent)) return;
        if (self.how == .boxes) {
            const rects = try self.rectsOfText(own, data.len, frame.control);
            defer self.allocator.free(rects);
            if (self.gather) |its| return its.text(frame.control orelse frame.block orelse parent, own, rects);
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
        if (drawn == 0) {
            if (self.lookedFor()) |largest| largest.waits_for_font = true;
            return false;
        }
        if (letters != 1) return true;
        // "This covers the case where a typographical pseudo-element would override the opacity of the text node."
        const state = element_style.existingOf(parent) orelse return true;
        if (!(state.cached orelse return true).generated.first_letter) return true;
        const first = (try style_engine.computedStyle(parent, "first-letter")) orelse return true;
        defer first.release();
        return !isZero(first.style.get(.opacity));
    }

    /// Whether the styles bring a text with `own` that may be larger.
    fn hasNewText(self: *Search, its: *largest_paint.News, own: *Instance) style_engine.Error!bool {
        const around = (try self.styles.computedStyle(own)) orelse return false;
        defer around.release();
        const pseudos = try style_engine.generatedPseudosForLayoutChecked(own, around.style, self.styles);
        for ([_]layout_source.Pseudo{ .before, .after }, [_]bool{ pseudos.before, pseudos.after }) |pseudo, is_there| {
            if (!is_there) continue;
            const held = (try style_engine.computedStyle(own, @tagName(pseudo))) orelse continue;
            defer held.release();
            const content = held.style.get(.content);
            if (content != .content) continue;
            var letters: usize = 0;
            for (content.content.items) |*item| letters += item.text.len;
            if (its.hasText(letters, try box_picture.lengths.of(self.allocator, held.style.get(.font_size), 0) orelse 16)) return true;
        }
        return false;
    }

    /// Whether the letters of a text in `parent` have a color, a line around them or a shadow. (A transparent one lies above a picture for who copies it, and is not what a page shows as its largest.)
    fn hasInk(self: *Search, parent: *Instance) style_engine.Error!bool {
        const held = (try self.styles.computedStyle(parent)) orelse return false;
        defer held.release();
        return held.style.usedColor(._webkit_text_fill_color).a != 0 or held.style.get(.text_shadow) == .text_shadow or !isZero(held.style.get(._webkit_text_stroke_width));
    }

    fn element(self: *Search, node: *NodeBase) style_engine.Error!void {
        const own = node.registeredInstance() orelse return;
        const data = element_data.ofNode(node) orelse return;
        if (self.lookedFor()) |largest| try largest.comesBy(own);
        const what: What = if (self.news) |its| (if (its.hasPicture(own, data)) .content else .nothing) else if (self.gather != null) .nothing else whatOf(self, own, node, data);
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
            if (self.news) |its| if (its.largest.isNew(own) and its.largest.generating.mayName(data) and try self.hasNewText(its, own)) {
                self.found.content = true;
                return;
            };
            const is_paint = what == .frame and self.wants_paint and !self.found.paint;
            if (what != .content and !is_paint) return self.frames.append(self.allocator, frame);
            if (!try self.isOpen()) return;
            if (!try self.isShown(own, node, data)) {
                if (self.news) |its| try its.largest.hides(own);
                return;
            }
            if (what == .content) self.found.content = true;
            self.found.paint = true;
            return;
        }
        if (self.isPart()) {
            const largest = self.lookedFor().?;
            const news: largest_paint.News = .{ .largest = largest };
            if (!largest.isNew(own) and !news.hasPicture(own, data)) return self.frames.append(self.allocator, frame);
            if (!try self.isOpen()) return;
        }
        const held = (try self.styles.computedStyle(own)) orelse return;
        defer held.release();
        if (isHidden(held.style)) {
            if (self.lookedFor()) |largest| if (self.isPart()) try largest.hides(own) else try largest.hidden.append(largest.allocator, .to(own));
            return;
        }
        frame.is_visible = held.style.keyword(.visibility) == .visible;
        frame.is_open = true;
        frame.block = blockOf(own, data, held.style, self.frames.items[self.frames.items.len - 1].block);
        if (self.gather) |its| {
            if (frame.is_visible) try self.pictures(its, own, node, data, held.style);
            try self.generated(own, held.style);
            if (hidesContents(own, node, held.style)) return;
            return self.frames.append(self.allocator, frame);
        }
        if (frame.is_visible and held.style.display().box != .contents) {
            const is_content = what == .content or self.hasPicture(held.style) or self.isNamed(held.style.get(.content));
            const is_paint = is_content or self.wants_paint and !self.found.paint and (what == .frame or self.hasLook(held.style) or held.style.display().list_item or control_paint.kindOf(own) != null);
            if (is_paint and try self.isOnPage(own, held.style)) {
                self.found.paint = true;
                if (is_content) self.found.content = true;
            }
        }
        if (self.found.content) return;
        try self.generated(own, held.style);
        if (self.found.content or hidesContents(own, node, held.style)) return;
        try self.frames.append(self.allocator, frame);
    }

    /// Whether `own`, in what is shown, is shown itself.
    fn isShown(self: *Search, own: *Instance, node: *const NodeBase, data: element_data.View) style_engine.Error!bool {
        if (self.unread) |unread| switch (unread.says(node, data)) {
            .shown, .replaced => return true,
            .hidden => return false,
            .asks => if (self.isLeftOpen()) return false,
        };
        const held = (try self.styles.computedStyle(own)) orelse return false;
        defer held.release();
        return !isHidden(held.style) and held.style.keyword(.visibility) == .visible;
    }

    /// 2: "an originating element for a paintable pseudo-element that represents a contentful image or non-empty text".
    fn generated(self: *Search, own: *Instance, style: *const ComputedStyle) style_engine.Error!void {
        const pseudos = try style_engine.generatedPseudosForLayoutChecked(own, style, self.styles);
        for ([_]layout_source.Pseudo{ .before, .after }, [_]bool{ pseudos.before, pseudos.after }) |pseudo, is_there| {
            if (!is_there) continue;
            const held = (try style_engine.computedStyle(own, @tagName(pseudo))) orelse continue;
            defer held.release();
            if (held.style.keyword(.visibility) != .visible or isZero(held.style.get(.opacity))) continue;
            if (self.gather) |its| {
                try self.generatedFor(its, own, pseudo, held.style);
                continue;
            }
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

    /// The text or the picture of the pseudo-element `pseudo` of `own`, for `its`.
    fn generatedFor(self: *const Search, its: *largest_paint.Gather, own: *Instance, pseudo: layout_source.Pseudo, style: *const ComputedStyle) style_engine.Error!void {
        const box = (@import("html").layout_reads.pseudoBox(own, pseudo, self.allocator) catch return error.OutOfMemory) orelse return;
        defer self.allocator.free(box[1]);
        if (box[1].len == 0) return;
        const content = style.get(.content);
        if (self.hasText(content)) {
            const around = self.frames.items[self.frames.items.len - 1].block;
            const display = (try self.styles.computedStyle(own)) orelse return;
            defer display.release();
            const is_inline = display.style.display().box == .normal and display.style.display().outer == .inline_ and display.style.display().inner == .flow;
            const block = if (is_inline) around orelse own else own;
            if (!its.largest.hasSeen(block, 0)) try its.text(block, own, box[1]);
        }
        for (content.resourceUrls()) |url| if (resource_loading.pictureOf(self.document, url)) |found| {
            // (It stands in the box as it is, however wide that is.)
            const natural = found.size.seen();
            const at: platform.Rect = .{ .x = box[1][0].x, .y = box[1][0].y, .width = @min(box[1][0].width, natural[0]), .height = @min(box[1][0].height, natural[1]) };
            try its.pictureAt(own, &.{ .encoded = found.encoded, .url = url.url, .natural = natural, .at = at }, at);
        };
    }

    /// Those that `own` shows itself, and behind its contents.
    fn pictures(self: *Search, its: *largest_paint.Gather, own: *Instance, node: *NodeBase, data: element_data.View, style: *const ComputedStyle) style_engine.Error!void {
        const name = data.name;
        if (name.is(.svg, "svg")) return self.picturesIn(its, node);
        if (name.is(.html, "img")) if (image_sources.imageFile(own)) |file| if (image_sources.imageSize(own)) |size| {
            try self.replaced(its, own, style, file.encoded, file.request, file.url, size);
        };
        if (name.is(.html, "video")) if (image_sources.posterOf(own)) |poster| if (poster.encoded) |encoded| {
            const url = interfaces.HTMLVideoElement.get_poster(own) catch return;
            defer own.ctx.allocator.free(url);
            try self.replaced(its, own, style, encoded, 0, url, .of(poster));
        };
        if (style.get(.content) != .keyword) for (style.get(.content).resourceUrls()) |url| if (resource_loading.pictureOf(self.document, url)) |found| {
            try self.replaced(its, own, style, found.encoded, 0, url.url, .ofSize(&found.size));
        };
        for (style.get(.background_image).resourceUrls()) |url| {
            const found = resource_loading.pictureOf(self.document, url) orelse continue;
            if (its.largest.hasSeen(own, largest_paint.identityOf(found.encoded, 0))) continue;
            const box = @import("html").layout_reads.layoutBox(own) orelse continue;
            const at = try self.tileOf(style, found.size.seen(), box.client);
            try its.picture(own, &.{ .encoded = found.encoded, .url = url.url, .natural = found.size.seen(), .at = at });
        }
    }

    /// What a replaced element shows: its "concrete object size", in the place that `object-fit` and `object-position` give it.
    fn replaced(self: *const Search, its: *largest_paint.Gather, own: *Instance, style: *const ComputedStyle, encoded: *const image_sources.Encoded, request: u64, url: []const u8, size: image_sources.Picture) style_engine.Error!void {
        const layout_reads = @import("html").layout_reads;
        if (its.largest.hasSeen(own, largest_paint.identityOf(encoded, request))) return;
        const inside = layout_reads.contentBox(own) orelse return;
        const box = layout_reads.layoutBox(own) orelse return;
        const area: platform.Rect = .{ .x = box.client.x + inside.content.x, .y = box.client.y + inside.content.y, .width = inside.content.width, .height = inside.content.height };
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        // (Nothing is painted: only its style and the scratch memory are read.)
        const box_asked: box_picture.Asked = .{ .style = style, .box = .of(.{}), .to = undefined, .scratch = arena.allocator() };
        const place = box_asked.placeOfObject(.{ .x = @floatCast(area.x), .y = @floatCast(area.y), .width = @floatCast(area.width), .height = @floatCast(area.height) }, .{ .width = if (size.width > 0) size.width else null, .height = if (size.height > 0) size.height else null, .ratio = if (size.height > 0) size.width / size.height else if (size.ratio > 0) size.ratio else null }) catch return error.OutOfMemory;
        const cut = @import("html").visible_area.Area.of(.{ .x = place.x, .y = place.y, .width = place.width, .height = place.height }).within(.of(area)) orelse return;
        try its.picture(own, &.{ .encoded = encoded, .url = url, .natural = .{ size.width, size.height }, .at = cut.rect(), .request = request });
    }

    /// The image elements of a drawing.
    fn picturesIn(self: *Search, its: *largest_paint.Gather, svg: *NodeBase) style_engine.Error!void {
        var at = svg.firstChild();
        while (at) |node| {
            const drawn = try drawnIn(self, node);
            at = if (drawn != .hidden) refcount.nextInTree(svg, node) else behind(svg, node);
            if (drawn != .drawn) continue;
            const own = node.registeredInstance() orelse continue;
            const shown = image_sources.svgPicture(own) orelse continue;
            const encoded = shown.encoded orelse continue;
            if (its.largest.hasSeen(own, largest_paint.identityOf(encoded, 0))) continue;
            const rects = @import("html").layout_reads.clientRects(own, self.allocator) catch return error.OutOfMemory;
            defer self.allocator.free(rects);
            if (rects.len == 0) continue;
            const size = shown.sizeOf().seen();
            const url = try urlOf(self.allocator, own, node);
            defer self.allocator.free(url);
            try its.pictureAt(own, &.{ .encoded = encoded, .url = url, .natural = size, .at = rects[0] }, rects[0]);
        }
    }

    /// What the image element `own` of a drawing names, whole. OWNED.
    fn urlOf(allocator: Allocator, own: *Instance, node: *const NodeBase) Allocator.Error![]u8 {
        const said = @import("style/svg_resources.zig").href(own) orelse "";
        const whole = @import("reflection.zig").resolved(node, said) catch return allocator.dupe(u8, said);
        const buffer = try allocator.alloc(u8, whole.len());
        _ = whole.copy(buffer);
        return buffer;
    }

    /// CSS Backgrounds 3 2.9: where in `area`, the padding box, the first layer's picture is painted: all of an axis that it is repeated in.
    ///
    /// APPROXIMATION: the sizes and the repeats of the first layer are those of each, and a picture that is there once stands in the middle of its axis.
    fn tileOf(self: *const Search, style: *const ComputedStyle, natural: [2]f64, area: platform.Rect) style_engine.Error!platform.Rect {
        const all = [2]f64{ area.width, area.height };
        const ratio: ?f64 = if (natural[1] > 0) natural[0] / natural[1] else null;
        var size = natural;
        const says = firstLayer(style.get(.background_size));
        if (says == .image_keyword) {
            if (ratio) |r| size = box_picture.images.fitted(r, all, if (says.image_keyword == .cover) .cover else .contain);
        } else if (says == .image_size) {
            var given: [2]?f64 = .{ null, null };
            for (&given, &says.image_size.axes, all) |*to, *value, whole| to.* = try box_picture.lengths.of(self.allocator, value.*, whole);
            size = box_picture.images.sizeOf(.{ .width = natural[0], .height = natural[1], .ratio = ratio }, given[0], given[1], all);
        }
        const how = firstLayer(style.get(.background_repeat));
        const repeats: css.image_keywords.Repeat = if (how == .image_repeat) how.image_repeat else .{ .x = .repeat, .y = .repeat };
        var at = [2]f64{ 0, 0 };
        for (&at, &size, all, [_]css.image_keywords.Keyword{ repeats.x, repeats.y }) |*from, *long, whole, keyword| {
            if (keyword != .no_repeat or long.* >= whole) long.* = whole else from.* = (whole - long.*) / 2;
        }
        return .{ .x = area.x + at[0], .y = area.y + at[1], .width = size[0], .height = size[1] };
    }

    fn firstLayer(value: Value) Value {
        return if (value == .layers and value.layers.items.len != 0) value.layers.items[0] else value;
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
        const node = instance_bridge.getNodeBase(own) orelse return &.{};
        const around = if (node.parent_node) |parent| element_data.ofNode(parent) else null;
        // (Of a whole text outside of a drawing that is where its boxes are, and no letter is measured for it. A first letter with a style of its own has another box.)
        if (around != null and around.?.name.namespace != .svg and !self.has_first_letters) return layout_reads.clientRects(own, self.allocator) catch error.OutOfMemory;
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

fn search(document: *Instance, how: How, wants_paint: bool, its: ?*largest_paint.Gather) style_engine.Error!Found {
    const allocator = runtime.allocatorOf(document);
    var styles: TreeStyleReader = .init(allocator);
    defer styles.deinit();
    var it: Search = .{
        .allocator = allocator,
        .document = document,
        .styles = &styles,
        .how = if (how == .boxes and platform.capabilities.layout == .unsupported) .styles else how,
        .wants_paint = wants_paint,
        .gather = its,
        .has_first_letters = if (instance_bridge.getNodeBase(document)) |node| (if (@import("style/invalidation.zig").engineOfNode(node)) |engine| engine.stylesFirstText() else false) else false,
    };
    defer it.frames.deinit(allocator);
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return .{};
    if (it.how == .contents) {
        const page = [2]?*Instance{ root, bodyOf(document) };
        it.unread = try .of(document);
        if (it.unread) |unread| {
            it.is_sure = true;
            it.waits_for_font = (if (unread.hiding) |hiding| hiding.fonts else false) or if (instance_bridge.getNodeBase(document)) |node| layout_fonts.isWaitedFor(node) else false;
            try it.run(instance_bridge.getNodeBase(document) orelse return .{});
            if (it.found.content) return it.found;
            if (wants_paint and !it.found.paint) switch (try unread.background(document, page)) {
                .none => {},
                .painted => it.found.paint = true,
                .asks => it.is_unsure = true,
            };
            if (!it.is_unsure) return it.found;
            it.is_sure = false;
            it.found = .{};
        }
        // The background of the page, which needs the style of no more than the elements that are around all of its content.
        if (wants_paint) for (page) |one| {
            if (it.unread) |unread| if (unread.hiding == null) if (element_data.of(one orelse continue)) |data| if (hasNoColor(data)) continue;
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
fn whatOf(by: *Search, own: *Instance, node: *NodeBase, data: element_data.View) What {
    const name = data.name;
    if (name.namespace == .svg) return if (name.is(.svg, "svg") and hasDrawing(by, node)) .content else .nothing;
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
fn hasDrawing(by: *Search, svg: *NodeBase) bool {
    var at = svg.firstChild();
    while (at) |node| {
        const goes_in = switch (drawnIn(by, node) catch return false) {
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

fn drawnIn(by: *Search, node: *NodeBase) style_engine.Error!enum { drawn, hidden, holds } {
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
    const is_drawn = switch (kind) {
        .holds, .shape => true,
        .picture => image_sources.svgPicture(own) != null,
        .text => hasTextWithin(node),
    };
    if (!is_drawn) return .hidden;
    const is_plain = if (by.gather == null and by.unread != null) isDrawnPlainly(data) and !(if (by.unread.?.hiding) |hiding| hiding.mayHide(data, false, false) else false) else false;
    if (!is_plain) {
        if (by.isLeftOpen()) return .hidden;
        const held = (try by.styles.computedStyle(own)) orelse return .hidden;
        defer held.release();
        if (isHidden(held.style)) return .hidden;
        if (kind != .holds and held.style.keyword(.visibility) != .visible) return .hidden;
    }
    return if (kind == .holds) .holds else .drawn;
}

fn hasTextWithin(root: *NodeBase) bool {
    var at: ?*NodeBase = root;
    while (at) |node| : (at = refcount.nextInTree(root, node)) {
        if (node.node_type != NodeBase.TEXT_NODE) continue;
        if (isNonEmpty(character_data.dataOf(node.registeredInstance() orelse continue) orelse continue)) return true;
    }
    return false;
}
