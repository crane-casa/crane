//! kit/html_layout: THE HTML HEADLESS RENDERER'S LAYOUT - an approximate
//! CSS layout behind the platform's layout protocol (docs/platform-
//! protocol.md 6.9; tmp/plans/geo-design.md; GitHub #53, #511).
//!
//! The user, 2026-12-15: approximate geometry is on in every build, and it
//! is the HTML headless renderer's, not Crane's - native UI renderers
//! (SwiftUI, Jetpack Compose) answer the same protocol with their own
//! geometry, and 0.4 lifts this module out as its own engine. So:
//!
//! - Only the platform adapters import this module (`kit_html_layout`); the
//!   build rejects an import from anywhere else (check-impls-boundary's
//!   html_layout cases). Crane core reaches it only through `platform`.
//! - It imports std, `platform` (types only) and nothing of Crane: it reads
//!   the tree and the computed values through the LayoutSource Crane gives
//!   each Browser (source.zig) and keeps node ids, never node pointers.
//! - HTML's rendering section (replaced elements' sizes, form controls,
//!   <br>) is applied here (box_tree.zig, replaced.zig), never in Crane.
//!
//! A Browser's `Layout` keeps, per document, the box tree built from the
//! input revision it was laid out at, and updates it in place: Crane reports
//! each change while the document is laid out (protocol 6.9 invalidateLayout;
//! GitHub #547), and a read lays out again only what the reports reach
//! (incremental.zig) - the whole document when the revision's document part
//! moved (a style sheet, a media query, the viewport) or its tree part moved
//! with nothing reported (the net: `full_passes` counts it). In a Debug
//! build every incremental layout is checked against a whole-document one
//! (verify.zig). A document's state ends with `discardLayout` or the Browser.
//!
//! What there is: box generation, block and inline layout, floats,
//! positioning, flex layout (flex.zig), T1 text, replaced elements and form
//! controls, hit testing. Grids and tables are approximated (block.zig;
//! GitHub #512). The viewport and the elements that are scroll containers
//! scroll (`scrollPosition`, `setScrollPosition`; scroll.zig); a transform
//! moves what is read of a box, and no box (moved.zig).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const dropping = @import("dropping");
const hot = invariant.hot;
const platform = @import("platform");

pub const box_tree = @import("box_tree.zig");
pub const block = @import("block.zig");
pub const flex = @import("flex.zig");
pub const table = @import("table.zig");
const table_borders = @import("table_borders.zig");
pub const inline_layout = @import("inline.zig");
pub const text_metrics = @import("text_metrics.zig");
const text_writer = @import("text_writer.zig");
pub const replaced = @import("replaced.zig");
pub const fragments = @import("fragments.zig");
const grid = @import("grid.zig");
pub const hit_test = @import("hit_test.zig");
const HitMap = @import("hit_map.zig").Map;
pub const scroll = @import("scroll.zig");
const anchoring = @import("anchoring.zig");
pub const source = @import("source.zig");
pub const style = @import("style.zig");
pub const incremental = @import("incremental.zig");
pub const control_text = @import("control_text.zig");
pub const moved = @import("moved.zig");
const sheets = @import("sheets.zig");
const sticky = @import("sticky.zig");
const anchors = @import("anchors.zig");
const columns = @import("columns.zig");
const letters = @import("letters.zig");
const page_text = @import("page_text.zig");
const markers = @import("markers.zig");
const paint = @import("paint.zig");
const NodeTable = @import("node_table.zig").NodeTable;
const scratch_arena = @import("scratch_arena.zig");
pub const verify = @import("verify.zig");

const LayoutNode = platform.LayoutNode;
const BrowserPlatform = platform.BrowserPlatform;
const Allocator = std.mem.Allocator;

/// A change Crane reported (invalidateLayout), read by the next layout.
pub const Report = struct {
    node: LayoutNode,
    reason: platform.InvalidationReason,
    /// `.inserted` and `.removed`: the node inserted into or removed from
    /// `node`; `.none` for one that makes no box, and for every other reason.
    child: LayoutNode = .none,
    /// It is an insertion or a removal that is read one child at a time
    /// (incremental.zig `planChildChanges`).
    alone: bool = false,
};

/// What the incremental layout's checks of reported styles came to, over a
/// Browser's layouts (GitHub #637).
pub const Rechecks = struct {
    /// The node's style, its pseudo-elements' and their generated text read
    /// again in full and compared with its boxes'.
    full: u64 = 0,
    /// The source answered that no value a box reads changed
    /// (LayoutSource.styleChanged): nothing read.
    skipped: u64 = 0,
    /// Debug builds: how often a box was marked to be laid out again, and the
    /// boxes that were looked at to see whether it is among them already
    /// (incremental.zig `markLayout`; GitHub #1121).
    marks: u64 = 0,
    marked_read: u64 = 0,
    /// The absolutely positioned boxes that the incremental layouts placed
    /// (block.zig `placePositioned`; GitHub #1227).
    placed: u64 = 0,
};

/// One document's layout: its box tree and what it was built from.
pub const DocumentLayout = struct {
    /// What a layout pass reads into and works in: child lists, copies, the
    /// incremental pass's sets. Reset when the pass is done.
    scratch: scratch_arena.Arena,
    /// The formatting contexts' working arenas (block.Scratch), kept across
    /// passes: a read after a one-line change lays out one context, and
    /// making its arena again would cost more than laying it out.
    contexts: block.Scratch,
    /// The text of the control that was asked for it last.
    control: control_text.Laid = .{},
    /// The source revision the tree was laid out at; null before the first.
    revision: ?platform.LayoutRevision = null,
    tree: box_tree.Tree = .{},
    frame: fragments.Frame = .{ .viewport = .{}, .quirks = .no_quirks },
    /// The viewport's scroll position (protocol 6.9 scrollPosition and
    /// setScrollPosition for the document): kept here, across layouts, as
    /// Blink keeps it in the viewport's scrollable area, Gecko in the root
    /// ScrollContainerFrame and WebKit in the LocalFrameView - the rendering
    /// side, not the DOM's. The reads lay it into their Frame
    /// (`Layout.frameOf`), so client rects are in viewport coordinates.
    scroll: platform.Point = .{},
    /// The elements' own scroll positions (scroll.zig): an element's for as
    /// long as it is in the document, whether or not it has a box that scrolls
    /// - Blink keeps it so, over boxes that come and go, on the element
    /// (Element::SavedLayerScrollOffset), and Firefox and Safari answer as if
    /// they did - and gone with a removal (`Layout.invalidate`).
    positions: scroll.Positions = .empty,
    /// What each of those is held by when the contents change (anchoring.zig), and whether they were looked at since the last pass.
    anchors: anchoring.Anchors = .{},
    anchored: bool = true,
    /// The changes reported since the last layout, in order.
    reports: std.ArrayList(Report) = .empty,
    /// More were reported than an incremental layout is worth: the next is
    /// the whole document's.
    reports_overflowed: bool = false,
    /// `reportLimit`, where a test sets its own.
    report_limit: ?usize = null,
    /// Those of what is in more size containers than what the round of a pass
    /// reads (incremental.zig `relayout`), until it ends.
    postponed: std.ArrayList(Report) = .empty,
    /// The nodes with no box that a round of the pass found with another style than
    /// the boxes around them are made with, in a document with size containers: the
    /// source has answered then, and their own reports may be a later round's
    /// (incremental.zig `unboxedMoved`). In `scratch`.
    unboxed_moved: NodeTable(void) = .empty,
    /// The reports' `alone` are known, for all the rounds of the pass.
    children_planned: bool = false,
    /// Some child list changed, or what a slot is assigned, for all the rounds of the
    /// pass: a box that a node left may stand until a report of a later one is read.
    lists_moved: bool = false,
    /// What a node left in another place is of no use any more, for all the rounds of the
    /// pass (incremental.zig `stands`).
    leaves_none: bool = false,
    /// The pass makes the boxes of what is in a size container, from the source
    /// as it is: what that reports of the styles that it computes for it is known.
    reading_contents: bool = false,
    /// How large the content box of each size container's box is, by its node,
    /// as the source was told last (protocol 6.9 containerSized). A layout of the
    /// whole document keeps them.
    containers: std.AutoArrayHashMapUnmanaged(u64, platform.Size) = .empty,
    /// Those of them that were laid out in the open pass, which the source knows the sizes of. A document that is made as a whole once more in that pass, as one with a ::first-letter is for each
    /// change, reads what is in them at once: else it would wait for the same sizes, be told of, and be made again.
    said: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// Those of `containers` that are not as large as the source was told, by their nodes: the pass that laid them out last was at the limit of its rounds (`tooMany`). They stay so until they are laid
    /// out again: a pass that leaves them alone has nothing new to say of them.
    unsettled: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// What moves its transformed boxes (`tree.moves`).
    moves: moved.Moves = .{},
    /// A layout pass of this document is running (`ensure`): one never
    /// starts inside another of the same document.
    in_pass: bool = false,
    /// It is being painted: nothing lays it out meanwhile.
    is_painted: bool = false,
    /// What the tree, its boxes and the viewport were made at, or a box was
    /// moved by its transform since (`Layout.boxMoved`): a number of the
    /// Browser's (`Layout.numbers`). No two layouts have one number, a document's
    /// that was discarded and laid out again included.
    epoch: u64 = 0,
    /// The epoch of the last one that has another box than the one before it, or the
    /// same one elsewhere (`currentNumber`): a pass that was told of a colour, and
    /// found that nothing which it knows of is another, leaves this as it was.
    boxes_epoch: u64 = 0,
    /// The same but for what a transform moves, which leaves every box where it is on the page as it is laid out (hit_map.zig).
    places_epoch: u64 = 0,
    /// A box was moved by its transform while a pass was running (`Layout.boxMoved`).
    moved_in_pass: bool = false,
    /// The epoch `scroll` and `positions` were last clamped at (`frameOf`): a
    /// read after no pass clamps nothing again [ruling lazy635-36].
    clamped_epoch: u64 = 0,
    /// How often something was scrolled, and that count and the epoch when the
    /// sticky boxes were moved last (`frameOf`).
    scrolls: u64 = 0,
    stuck_at: [2]u64 = .{ 0, 0 },
    /// The layout is current (GitHub #585): set when a pass succeeds, or
    /// when a read found the revision unmoved with nothing reported, and
    /// only if the source reads `pulledInputs`; cleared by every report for
    /// any document of the Browser (`Layout.invalidate`: an iframe's viewport
    /// is its container's box in its parent's layout), by an input the platform owns
    /// moving (`Layout.inputsMoved`), by a pass of any other document of the Browser (an iframe's viewport
    /// is its container's box in its parent's layout, so a parent's pass may
    /// move a child's input), and by a failed pass. While it is set a read
    /// compares `pulledInputs` alone - the inputs no report names - and
    /// computes no revision. The three engines test such bits, set by the
    /// writers, on each geometry read, and hash no input per read (read for
    /// the design, not the code):
    /// - Blink: Document::UpdateStyleAndLayout's `is_potentially_clean`
    ///   (NeedsLayoutTreeUpdate, LocalFrameView::NeedsLayout), which
    ///   HTMLElement::offsetWidthForBinding reaches through
    ///   UpdateStyleAndLayoutForNode; LocalFrameView::SetLayoutSizeInternal
    ///   sets the bit on a viewport change. https://github.com/chromium/
    ///   chromium/blob/5b79e4ff74ab799786544ac008ccfee2a7b90749/third_party/
    ///   blink/renderer/core/dom/document.cc (and frame/local_frame_view.cc).
    /// - WebKit: Element::offsetWidth calls Document::
    ///   updateLayoutIfDimensionsOutOfDate, which returns at once when
    ///   `layoutContext().needsLayout()` is false. https://github.com/WebKit/
    ///   WebKit/blob/0e6ec28d14f807e30539b137a55a0e4011d03f9b/Source/WebCore/
    ///   dom/Document.cpp (and dom/Element.cpp).
    /// - Gecko: Element's offset reads take GetPrimaryFrame(FlushType::
    ///   Layout), and PresShell flushes only when NeedFlush (mNeedStyleFlush,
    ///   mNeedLayoutFlush) says so. https://github.com/mozilla-firefox/
    ///   firefox/blob/9916acd6c27344b937bb7311902f6718f640a97d/layout/base/
    ///   PresShell.h (and dom/base/Element.cpp).
    /// Owned by this document's layout; set and read on its Browser's
    /// thread, which makes every 6.9 call of the Browser.
    clean: bool = false,
    /// `pulledInputs` when `clean` was set.
    pulled: u64 = 0,
    /// Somebody has asked about the document since `Layout.release` was told the
    /// time last, and the time that it was told behind the last question.
    asked: bool = false,
    asked_at: u64 = 0,

    fn init(allocator: Allocator) DocumentLayout {
        return .{ .scratch = .init(allocator), .contexts = .init(allocator) };
    }

    fn deinit(self: *DocumentLayout, allocator: Allocator) void {
        self.tree.deinit(allocator);
        self.control.deinit(allocator);
        self.positions.deinit(allocator);
        self.anchors.deinit(allocator);
        self.reports.deinit(allocator);
        self.postponed.deinit(allocator);
        self.containers.deinit(allocator);
        self.said.deinit(allocator);
        self.unsettled.deinit(allocator);
        self.moves.deinit(allocator);
        self.scratch.deinit();
        self.contexts.deinit();
    }

    /// Whether there is anything for `giveBack`: boxes, or the room of those of a
    /// pass that failed.
    fn holdsBoxes(self: *const DocumentLayout) bool {
        return self.revision != null or self.tree.boxes.capacity != 0;
    }

    /// Gives back what the next layout, the whole document's, makes again. What
    /// none makes stays: how far the page and its elements are scrolled, and the
    /// sizes that the source was told of the size containers.
    fn giveBack(self: *DocumentLayout, allocator: Allocator) void {
        self.tree.deinit(allocator);
        self.tree = .{};
        self.control.deinit(allocator);
        self.control = .{};
        self.moves.deinit(allocator);
        self.moves = .{};
        Layout.forgetReports(self);
        self.reports.clearAndFree(allocator);
        self.postponed.clearAndFree(allocator);
        _ = self.scratch.reset(.free_all);
        self.contexts.deinit();
        self.revision = null;
        self.clean = false;
    }

    /// The reports past which the next layout is the whole document's.
    pub fn reportLimit(self: *const DocumentLayout) usize {
        return self.report_limit orelse @max(1024, self.tree.liveCount());
    }

    /// The node of a box that is to be laid out still, once a pass is through. None is.
    pub fn stillMarked(self: *const DocumentLayout) ?u64 {
        for (self.tree.boxes.items) |*box| if (!box.flags.free and box.flags.needs_layout and box.flags.laid_out) return box.node.id;
        return null;
    }

    /// After an incremental layout, for a check: a node of which the source
    /// would tell nobody that its children or its text change
    /// (LayoutSource.heldBack), though boxes made from them are kept here. Null
    /// for none, as it has to be: the next change of such a node would be lost
    /// (GitHub #1125).
    pub fn heldBack(self: *const DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode) ?LayoutNode {
        const ask = src.heldBack orelse return null;
        for (self.tree.boxes.items, 0..) |*box, index| {
            if (box.flags.free or box.node.id == 0) continue;
            // What is in a drop-down box, or in a row of a list box, are its labels.
            const has_labels = box.replaced == .select or box.html_role == .option;
            const reads = switch (box.node_kind) {
                .text => true,
                .element => if (box.replaced == .select)
                    // Once they were measured.
                    if (self.tree.naturals.get(@intCast(index))) |own| own.has_width else false
                else if (box.html_role == .option)
                    !box.isBarren() and box.part() != .column_group and !box.more.waits and !self.tree.skips(box.style)
                else
                    !box.holdsNoBox() and !box.more.waits and !self.tree.skips(box.style),
                else => continue,
            };
            if (reads and ask(src.context, box.node, has_labels)) return box.node;
            // It is in the lists of the display: contents elements around it, too.
            var at = src.parent(src.context, box.node);
            while (at.id != 0 and at.id != document.id and self.tree.of(at) == null) : (at = src.parent(src.context, at)) {
                if (ask(src.context, at, false)) return at;
            }
        }
        return null;
    }

    /// The element that box `index` stands in the box of, past an anonymous one.
    fn levelNode(self: *const DocumentLayout, index: box_tree.Index) u64 {
        var at = self.tree.boxes.items[index].parent;
        while (at != box_tree.none and self.tree.boxes.items[at].node.id == 0) at = self.tree.boxes.items[at].parent;
        return if (at == box_tree.none) 0 else self.tree.boxes.items[at].node.id;
    }

    /// How many of the last reports are looked through for one that says a
    /// change already.
    const looked_back = 4;

    /// Whether one of the last few reports says that `node` changed so, or
    /// says it from now on: a child list that one child was put into or taken
    /// out of, and that changes again, is read whole (`.tree`), as the pass
    /// would read each of its reports (`Pass.planChildChanges`). Not while a
    /// pass runs, which may have read the report by now.
    fn isSaid(self: *DocumentLayout, node: LayoutNode, reason: platform.InvalidationReason) bool {
        if (self.in_pass) return false;
        const of_list = switch (reason) {
            .tree, .inserted, .removed => true,
            .text, .style, .attribute, .inherited, .adopted, .transform => false,
        };
        var i = self.reports.items.len;
        const end = i -| looked_back;
        while (i > end) {
            i -= 1;
            const report = &self.reports.items[i];
            if (report.node.id != node.id) continue;
            switch (report.reason) {
                .tree => if (of_list) return true,
                .inserted, .removed => if (of_list and report.child.id != 0) {
                    report.* = .{ .node = node, .reason = .tree };
                    return true;
                },
                else => if (report.reason == reason) return true,
            }
        }
        return false;
    }
};

/// A Browser's layout: what the adapter keeps in its per-Browser state.
pub const Layout = struct {
    allocator: Allocator,
    source: ?platform.LayoutSource = null,
    /// Per document id: an array map, which deletes by swapping (documents
    /// come and go all session: a std HashMap would fill with tombstones).
    documents: std.AutoArrayHashMapUnmanaged(u64, *DocumentLayout) = .empty,
    /// How many times a document was laid out, whole or in part. Only a
    /// geometry read lays one out (`ensure`, from the 6.9 reads): never a
    /// rendering update, so a headless page that reads no geometry pays for
    /// no boxes ([ruling geo2-28]). The testing platform's `layoutPasses`
    /// reads it.
    passes: u64 = 0,
    /// The last `DocumentLayout.epoch` that was given.
    numbers: u64 = 0,
    /// The passes that laid out the whole document (the first, a document-
    /// wide change, or a change nothing reported): a test of a reported
    /// change reads that it laid out only what changed.
    full_passes: u64 = 0,
    /// Those of them that began as a layout of what was reported, and met one
    /// report more than are kept (`DocumentLayout.reportLimit`) while they
    /// read the others.
    outgrown_passes: u64 = 0,
    /// Each incremental layout compared with a whole-document one (verify.zig;
    /// a difference panics), and each style taken by its number with a read in
    /// full (box_tree.ReadStyles): on in Debug builds - the tests and the bug-
    /// finding WPT run.
    verify_incremental: bool = builtin.mode == .debug,
    /// The comparisons made.
    verifications: u64 = 0,
    /// How each reported style was checked (incremental.zig `recheck`;
    /// GitHub #637): what a test reads to see that a change reaching no box
    /// value (a colour) costs no style read in full.
    rechecks: Rechecks = .{},
    /// How often the metrics of a font were asked for (`Operations.textMetrics`):
    /// a test's control.
    metrics_asked: u64 = 0,
    /// The document `ensure` found last, and its layout: the next read of
    /// the same document takes it with no lookup in `documents` (GitHub
    /// #585: a loop of reads asks for one document). Cleared with the
    /// layout it names (`discard`). The Browser's thread's, as the rest.
    last_document: u64 = 0,
    last_layout: ?*DocumentLayout = null,
    /// The reads a clean layout answered (`DocumentLayout.clean`): what a
    /// test reads to see that the fast path engaged, and that a read after
    /// each kind of change did not take it.
    clean_reads: u64 = 0,
    /// The clean reads whose revision had moved after all - an input that
    /// moved with no report and no move of `pulledInputs`. Checked only when
    /// `check_clean` is not `.off`: each Debug read with a clean layout
    /// compares the revision too, and in this count's place panics
    /// (`.assert`, Debug's default) or counts and lays out as the revision
    /// says (`.count`, a test that makes it fire).
    stale_clean_reads: u64 = 0,
    /// The reads that built a box's whole metrics (`layoutBox`) and those
    /// that read its sizes alone (`boxSize`, `contentBox`, `usedBox`; GitHub #585): what a test reads
    /// to see that a size read builds no metrics.
    metrics_reads: u64 = 0,
    size_reads: u64 = 0,
    check_clean: CleanCheck = if (builtin.mode == .debug) .assert else .off,
    /// `currentNumber` is asking: a read that it makes lays nothing out, of any
    /// document (`ensure`), and says here that it would have.
    asking: bool = false,
    would_pass: bool = false,
    /// What pictures of its pages are drawn with (paint.zig).
    font_files: text_writer.Files,

    pub const CleanCheck = enum { off, count, assert };

    pub fn init(allocator: Allocator) Layout {
        return .{ .allocator = allocator, .font_files = .{ .allocator = allocator } };
    }

    pub fn deinit(self: *Layout) void {
        self.font_files.deinit();
        for (self.documents.values()) |doc| {
            doc.deinit(self.allocator);
            self.allocator.destroy(doc);
        }
        self.documents.deinit(self.allocator);
    }

    /// (Not a copy of it: it has a function for each thing that is asked, and a script reads boxes in loops.)
    fn sourceNow(self: *const Layout) callconv(hot) ?*const platform.LayoutSource {
        return if (self.source) |*own| own else null;
    }

    pub fn setSource(self: *Layout, layout_source: platform.LayoutSource) void {
        self.source = layout_source;
    }

    /// Crane reported a change (protocol 6.9 invalidateLayout): the next
    /// read lays out what it reaches. Nothing is kept for a document not
    /// laid out yet: its first read lays it all out.
    ///
    /// The answer: whether the pass that read makes reads the node's
    /// children, or the Text's data, from the source, or drops the boxes
    /// that were made from them, however often they change until then. That
    /// is so of a list from its second change on, which the pass reads whole
    /// (`Pass.childrenChanged`); its first may be laid out by itself, and only
    /// if it is the only one (GitHub #584).
    pub fn invalidate(self: *Layout, document: LayoutNode, node: LayoutNode, reason: platform.InvalidationReason, child: LayoutNode) bool {
        const doc = self.documents.get(document.id) orelse return true;
        if (reason == .transform) {
            self.boxMoved(doc, node);
            return false;
        }
        // Every document's: a child navigable's viewport is its container's
        // box in this document's layout, which this change may move before
        // any pass of it (GitHub #585).
        self.inputsMoved();
        if (reason == .removed and (doc.positions.count() != 0 or doc.scroll.x != 0 or doc.scroll.y != 0)) self.leaves(doc, child);
        // Its boxes went back (`giveBack`): as for a document not laid out yet.
        if (doc.revision == null and !doc.in_pass) return true;
        const read_again = switch (reason) {
            .tree, .inserted, .removed, .text => true,
            .style, .attribute, .inherited, .adopted, .transform => false,
        };
        if (doc.reports_overflowed) return read_again;
        if (reason == .adopted) {
            const index = doc.tree.of(node) orelse {
                // The boxes of what is in a `display: contents` one stand among
                // others, and none says whose they are.
                if (doc.tree.contents.get(node.id)) |entry| if (!self.standsIn(doc, node, entry.level)) self.overflow(doc);
                return false;
            };
            // What stands in the box of one that went too goes with that.
            if (self.standsIn(doc, node, doc.levelNode(index))) return false;
        }
        if (doc.reading_contents and (reason == .style or reason == .inherited)) return false;
        const single = reason == .inserted or reason == .removed;
        // A child that makes no box changes nothing, and any other report says
        // that the tree's version moved.
        if (single and child.id == 0 and doc.reports.items.len != 0) return false;
        if (doc.isSaid(node, reason)) return read_again;
        if (doc.reports.items.len >= doc.reportLimit()) {
            self.overflow(doc);
            return read_again;
        }
        doc.reports.append(self.allocator, .{ .node = node, .reason = reason, .child = child }) catch self.overflow(doc);
        return read_again and (!single or doc.reports_overflowed);
    }

    /// `node` is transformed otherwise than it was. Nothing is laid out for it,
    /// and the layout stays as current as it is; but the box is somewhere else,
    /// with what is in it, and reaches elsewhere out of the ones around it. So the
    /// matrices are asked for again, and whoever keeps what it read of this layout
    /// finds another number (`currentNumber`) - as does the clamp of what is
    /// scrolled there (`frameOf`).
    ///
    /// A pseudo-element's change is told of its element.
    fn boxMoved(self: *Layout, doc: *DocumentLayout, node: LayoutNode) void {
        const tree = &doc.tree;
        if (doc.scroll.x != 0 or doc.scroll.y != 0 or doc.positions.count() != 0) doc.anchors.transformed.put(self.allocator, node.id, {}) catch {};
        // (A pass that is running has its own number.)
        if (!doc.in_pass) {
            doc.epoch = self.nextNumber();
            doc.boxes_epoch = doc.epoch;
            // (Where an anchor is seen is where the boxes are that it places.)
            if (doc.tree.anchors.anchored.count() != 0) self.placeAgain(doc, doc.tree.get(doc.tree.anchors.anchored.keys()[0]).node);
        } else doc.moved_in_pass = true;
        const index = tree.of(node) orelse {
            // One with `display: contents` has no box and may have such in it, and
            // so may an element of a drawing (foreign.zig). Any other's next box asks
            // for itself.
            if (tree.has_foreign or tree.contents.contains(node.id)) doc.moves.stale = true;
            return;
        };
        // Told in the middle of a question: the extents are being found.
        if (doc.moves.asking) {
            doc.moves.stale = true;
            return;
        }
        doc.moves.forget(index);
        tree.invalidateOverflow(index);
        self.pseudosMoved(doc, index);
    }

    /// The boxes of the pseudo-elements of `index`'s element: the first in it and
    /// the last, or so in an anonymous box there (LayoutSource.children).
    fn pseudosMoved(self: *Layout, doc: *DocumentLayout, index: box_tree.Index) void {
        const tree = &doc.tree;
        const box = tree.get(index);
        var at = box.first_child;
        while (at != box_tree.none and self.pseudoMoved(doc, at)) at = tree.get(at).next_sibling;
        if (box.last_child != at and box.last_child != box_tree.none) _ = self.pseudoMoved(doc, box.last_child);
        // (Behind ::after there may be the two of a select that the page draws.)
        if (box.style.base_select) while (at != box_tree.none) : (at = tree.get(at).next_sibling) {
            _ = self.pseudoMoved(doc, at);
        };
    }

    fn pseudoMoved(self: *Layout, doc: *DocumentLayout, index: box_tree.Index) bool {
        const box = doc.tree.get(index);
        switch (box.node_kind) {
            .before, .after, .marker, .backdrop, .first_letter, .details_content, .picker, .checkmark, .picker_icon, .legend => {
                doc.moves.forget(index);
                doc.tree.invalidateOverflow(index);
                return true;
            },
            .none => if (box.kind == .anonymous_block) self.pseudosMoved(doc, index),
            else => {},
        }
        return false;
    }

    fn nextNumber(self: *Layout) u64 {
        self.numbers += 1;
        return self.numbers;
    }

    /// Whether the box of element `level` is the one that `node` has its own in
    /// now: that of the nearest element around it that has any.
    fn standsIn(self: *Layout, doc: *const DocumentLayout, node: LayoutNode, level: u64) bool {
        const src = self.sourceNow() orelse return false;
        var up = src.parent(src.context, node);
        while (up.id != 0) : (up = src.parent(src.context, up)) if (doc.tree.of(up) != null) return up.id == level;
        return false;
    }

    /// `removed` has left the document: the elements in it begin again where
    /// they are inserted.
    noinline fn leaves(self: *Layout, doc: *DocumentLayout, removed: LayoutNode) void {
        doc.anchors.leaves(self.allocator, removed);
        if (doc.positions.count() != 0) self.forgetIn(doc, removed);
    }

    fn forgetIn(self: *Layout, doc: *DocumentLayout, removed: LayoutNode) void {
        const src = self.sourceNow() orelse return;
        var i = doc.positions.count();
        while (i > 0) {
            i -= 1;
            var at: LayoutNode = .{ .id = doc.positions.keys()[i] };
            while (at.id != 0 and at.id != removed.id) at = src.parent(src.context, at);
            if (at.id != 0) doc.positions.swapRemoveAt(i);
        }
    }

    fn overflow(self: *Layout, doc: *DocumentLayout) void {
        _ = self;
        doc.reports_overflowed = true;
        dropping.all(&doc.reports);
    }

    /// Every document's layout compares its revision at its next read: an
    /// input the platform owns moved (its CSS environment, which no report
    /// of Crane's names: protocol cssEnvironmentRevision), or a report of a
    /// document that may hold another's container came (`invalidate`).
    pub fn inputsMoved(self: *Layout) void {
        for (self.documents.values()) |doc| doc.clean = false;
    }

    pub fn discard(self: *Layout, document: LayoutNode) void {
        if (self.last_document == document.id) {
            self.last_document = 0;
            self.last_layout = null;
        }
        const entry = self.documents.fetchSwapRemove(document.id) orelse return;
        entry.value.deinit(self.allocator);
        self.allocator.destroy(entry.value);
    }

    /// Protocol 6.9 releaseLayouts: the boxes of each document that nobody has
    /// asked about for `rest` go, and its next read lays it out again. How long it
    /// is until the next document's go; null where none is kept.
    ///
    /// The rest begins at the first call behind the last question: a question
    /// reads no clock, which would cost it more than its answer does (`ensure`).
    /// One about a frame is one about the page around it too, whose box is the
    /// frame's viewport. Not in a pass, which reads the boxes that it makes.
    pub fn release(self: *Layout, now: u64, rest: u64) ?u64 {
        var left: ?u64 = null;
        for (self.documents.values()) |doc| if (doc.in_pass) return rest;
        for (self.documents.values()) |doc| {
            if (doc.asked) doc.asked_at = now;
            doc.asked = false;
            if (!doc.holdsBoxes()) continue;
            const rested = now -| doc.asked_at;
            if (rested >= rest) doc.giveBack(self.allocator) else left = @min(left orelse rest, rest - rested);
        }
        return left;
    }

    /// `document`'s layout, laid out again first if its input moved; null
    /// with no source, or when it cannot be made (out of memory: the
    /// document then reads as having no boxes).
    pub fn ensure(self: *Layout, document: LayoutNode) ?*DocumentLayout {
        const src = self.sourceNow() orelse return null;
        if (document.id == 0) return null;
        const doc = self.layoutOf(document) orelse return null;
        // A pass of this document is running and a read it made asked for
        // the document's layout again (protocol 6.9: a pass nests only
        // inside another document's). Its tree is half made: a Debug build
        // stops here [ruling lazy635-27] - the crash in
        // crane/blk9-svg-use-lifetime.html was such a re-entry, through a
        // child navigable's viewport - and a release build answers no
        // boxes rather than read it.
        if (doc.in_pass) {
            if (builtin.mode == .debug) std.debug.panic("html_layout: a layout pass of document {d} re-entered while one is running for it", .{document.id});
            return null;
        }
        doc.asked = true;
        // Current, and the inputs no report moves did not move: the kept
        // layout, with no revision read (GitHub #585). Those inputs are read
        // first: reading an iframe's viewport reads its container's box,
        // and a pass of the parent that read makes clears this one's `clean`.
        if (doc.clean) clean: {
            const pulled = pulledInputs(src, document) orelse break :clean;
            if (!doc.clean or pulled != doc.pulled) break :clean;
            if (self.check_clean != .off and !self.cleanHolds(doc, src, document)) break :clean;
            self.clean_reads += 1;
            return doc;
        }
        // One of its boxes is being read, and the source reads the layout to say something about it: that has it as it stands (moved.zig `Moves.ask`).
        // Or it is painted, and a frame in it asks how large it is while its own page is: the boxes and their order are being walked (`paintInto`).
        if (doc.moves.asking or doc.is_painted) {
            @branchHint(.cold);
            return doc;
        }
        doc.clean = false;
        const now = source.revision(src, document);
        if (doc.revision) |was| {
            if (was.tree == now.tree and was.document == now.document and doc.reports.items.len == 0 and !doc.reports_overflowed) {
                self.markClean(doc, src, document);
                return doc;
            }
        }
        if (self.asking) {
            @branchHint(.cold);
            self.would_pass = true;
            return null;
        }
        return self.passFor(doc, src, document, now);
    }

    /// The pass that a read makes, and one more where that has moved what boxes are placed by (`withinScroll`).
    noinline fn passFor(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode, now: platform.LayoutRevision) ?*DocumentLayout {
        const out = self.pass(doc, src, document, now);
        return if (doc.tree.anchors.anchored.count() != 0) self.withinScroll(document, src, doc) else out;
    }

    /// `doc` has a new layout, and a box in it that is placed by an anchor, wherever that is scrolled to: that may be farther than there is something to scroll now, and
    /// is known first. So one read is not answered otherwise than the next one.
    noinline fn withinScroll(self: *Layout, document: LayoutNode, src: *const platform.LayoutSource, doc: *DocumentLayout) ?*DocumentLayout {
        const reports = doc.reports.items.len;
        _ = self.frameOf(document, doc);
        if (doc.reports.items.len == reports) return doc;
        return self.pass(doc, src, document, source.revision(src, document));
    }

    /// Protocol 6.9 noteFallbacks (anchors.zig `Known.note`).
    pub fn noteFallbacks(self: *Layout, document: LayoutNode) void {
        if (self.documents.get(document.id)) |doc| doc.tree.anchors.note();
    }

    /// Protocol 6.9 currentLayout: the number of the kept layout of `document`,
    /// or of the last one before it that had other boxes (`DocumentLayout.
    /// boxes_epoch`), if `ensure` would answer with it - its own tests, and never
    /// a pass, nor one of the document around it, whose layout a framed
    /// document's viewport is read from. 0 for a document never laid out,
    /// whose pass is running, or of which something was reported since.
    pub fn currentNumber(self: *Layout, document: LayoutNode) u32 {
        const src = self.sourceNow() orelse return 0;
        const doc = self.documents.get(document.id) orelse return 0;
        const was = doc.revision orelse return 0;
        if (doc.in_pass or self.asking or doc.reports.items.len != 0 or doc.reports_overflowed) return 0;
        self.asking = true;
        self.would_pass = false;
        defer self.asking = false;
        const clean = doc.clean and pulledInputs(src, document) == doc.pulled;
        if (!clean) {
            const now = source.revision(src, document);
            if (now.tree != was.tree or now.document != was.document) return 0;
            // What the question itself brought up to date was reported then: a
            // sheet that came to one tree of the document (dom.layout_source
            // `revision`).
            if (doc.reports.items.len != 0 or doc.reports_overflowed) return 0;
        }
        if (self.would_pass) return 0;
        // (As `ensure` finds it: the next read needs no revision.)
        if (!clean) self.markClean(doc, src, document);
        return numberOf(doc);
    }

    fn numberOf(doc: *const DocumentLayout) u32 {
        return @intCast(1 + doc.boxes_epoch % std.math.maxInt(u32));
    }

    /// Protocol 6.9 layoutStands: nothing was reported of `document` since its layout was found current, which has this number. A question about its boxes
    /// (`release`).
    pub fn stands(self: *Layout, document: LayoutNode, number: u32) bool {
        const doc = self.documents.get(document.id) orelse return false;
        if (!doc.clean or doc.in_pass or self.asking or doc.reports.items.len != 0 or doc.reports_overflowed or numberOf(doc) != number) return false;
        doc.asked = true;
        return true;
    }

    /// `document`'s layout, made empty if it has none yet; null when it
    /// cannot be made. The last one found is taken with no lookup.
    inline fn layoutOf(self: *Layout, document: LayoutNode) ?*DocumentLayout {
        if (self.last_layout) |doc| if (self.last_document == document.id) return doc;
        return self.findLayout(document);
    }

    noinline fn findLayout(self: *Layout, document: LayoutNode) ?*DocumentLayout {
        const entry = self.documents.getOrPut(self.allocator, document.id) catch return null;
        if (!entry.found_existing) {
            const doc = self.allocator.create(DocumentLayout) catch {
                _ = self.documents.swapRemove(document.id);
                return null;
            };
            doc.* = .init(self.allocator);
            doc.tree.font_files = &self.font_files;
            entry.value_ptr.* = doc;
        }
        self.last_document = document.id;
        self.last_layout = entry.value_ptr.*;
        return entry.value_ptr.*;
    }

    /// The source's `pulledInputs` for `document`, or null when it reads
    /// none (a layout is then never kept clean: each read compares the
    /// revision).
    fn pulledInputs(src: *const platform.LayoutSource, document: LayoutNode) ?u64 {
        const read = src.pulledInputs orelse return null;
        return read(src.context, document);
    }

    /// `doc` is current as of now: its revision is the source's, and no
    /// report is pending.
    fn markClean(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode) void {
        _ = self;
        doc.pulled = pulledInputs(src, document) orelse return;
        doc.clean = true;
    }

    /// Debug builds: whether a clean layout's revision is the source's - an
    /// input that moved with no report and no move of `pulledInputs` would
    /// leave the layout clean but its revision moved. Names the part
    /// that moved, then panics (`check_clean` .assert) or counts it and
    /// lets the read lay out as the revision says (.count).
    noinline fn cleanHolds(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode) bool {
        const was = doc.revision orelse return false;
        const now = source.revision(src, document);
        if (now.tree == was.tree and now.document == was.document and doc.reports.items.len == 0 and !doc.reports_overflowed) return true;
        self.stale_clean_reads += 1;
        if (self.check_clean == .assert) std.debug.panic("html_layout: document {d} read as clean, but its revision moved ({s}) with no report and no move of its pulled inputs", .{
            document.id,
            if (now.tree != was.tree) "tree" else if (now.document != was.document) "document" else "reports",
        });
        doc.clean = false;
        return false;
    }

    /// `ensure`'s layout pass of `document`, whose input moved since `doc`
    /// was laid out (or which never was). Kept out of `ensure`, so the
    /// check every geometry read makes - a revision read and a compare -
    /// stays small enough to inline where a read asks [ruling lazy635-36]:
    /// layout.read-1000, reads with nothing written, measured the call.
    noinline fn pass(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode, now: platform.LayoutRevision) ?*DocumentLayout {
        doc.in_pass = true;
        defer doc.in_pass = false;
        const is_held = (doc.scroll.x != 0 or doc.scroll.y != 0 or doc.positions.count() != 0) and self.holdPlaces(doc, src, document, now);
        self.passes += 1;
        doc.epoch = self.nextNumber();
        doc.tree.pass = doc.epoch;
        doc.moved_in_pass = false;
        doc.moves.forgetPlaced(&doc.tree);
        doc.moves.clear();
        doc.moves.in_pass = true;
        defer doc.moves.in_pass = false;
        sticky.unstick(&doc.tree);
        // (What is placed by an anchor is placed by where that is seen: anchors.zig.)
        dropping.all(&doc.tree.anchors.parted);
        doc.tree.anchors.scroll = doc.scroll;
        doc.tree.anchors.positions = &doc.positions;
        doc.tree.anchors.document = document;
        doc.tree.anchors.source = src;
        if (doc.tree.has_columns) columns.gather(&doc.tree);
        // One pass, one extent of reads (protocol 6.9 LayoutSource.beginPass;
        // GitHub #586): the incremental layout, its Debug verification's
        // whole layout, or the whole layout - and the revision read after it.
        if (src.beginPass) |begin| begin(src.context, document);
        defer if (src.endPass) |end| end(src.context, document);
        defer {
            forgetReports(doc);
            dropping.all(&doc.tree.unsaid);
            if (doc.tree.formulas) |formulas| formulas.endPass(self.allocator);
            _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
            doc.contexts.trim(8 * 1024);
        }
        if (is_held) {
            var frame = doc.frame;
            frame.scroll = doc.scroll;
            anchoring.letGo(&doc.anchors, &doc.tree, frame, document, &doc.positions, src, self.allocator) catch {};
        }
        doc.tree.defers = src.containerSized != null;
        dropping.all(&doc.said);
        doc.tree.said = &doc.said;
        // The whole document: its first layout, a document-wide change, more
        // reports than are worth reading, or the tree's version moved with no
        // report (a change went unreported: the net).
        var whole = doc.revision == null or doc.revision.?.document != now.document or doc.reports_overflowed or doc.reports.items.len == 0 or doc.tree.root == box_tree.none;
        var made_whole = false;
        var is_another = false;
        if (doc.tree.too_high.count() != 0) doc.tree.forgetTooHigh(whole);
        // One round, but where there are size containers: what is in one is
        // read, or read again, once the source knows how large it is.
        var rounds: usize = 0;
        while (true) {
            while (true) : (rounds += 1) {
                // (Nothing is changed in a layout for paper: it is made once, and again where its size containers have another size.)
                if (whole or doc.tree.sheets != null) {
                    self.full_passes += 1;
                    made_whole = true;
                    layOut(doc, self.allocator, src, document, self.verify_incremental) catch return self.failed(doc);
                    forgetReports(doc);
                } else is_another = (incremental.relayout(doc, self.allocator, src, document, &self.rechecks, self.verify_incremental) catch |err| switch (err) {
                    // What the pass met is the whole document's to lay out.
                    error.Whole => {
                        if (doc.reports_overflowed) self.outgrown_passes += 1;
                        if (tooMany(doc, rounds)) doc.tree.defers = false;
                        whole = true;
                        continue;
                    },
                    error.OutOfMemory => return self.failed(doc),
                }) or is_another;
                // A read ran out of memory and answered "nothing" (protocol 6.9
                // passRanOutOfMemory): not the document's layout.
                if (ranOutOfMemory(src, document)) return self.failed(doc);
                whole = false;
                const told_more = (doc.tree.containers != 0 or doc.containers.count() != 0) and
                    self.tellContainers(doc, src, document, made_whole) catch return self.failed(doc);
                if (!doc.tree.defers) break;
                if (!told_more) switch (if (src.passEnds) |ends| ends(src.context, document) else .nothing) {
                    .nothing => break,
                    .reported => {},
                    .whole => whole = true,
                };
                // What is left is read as it is now, at once.
                if (tooMany(doc, rounds)) {
                    doc.tree.defers = false;
                    whole = true;
                }
            }
            // (The pass itself may have asked what moves a box that it had yet to put in its place.)
            doc.moves.forgetPlaced(&doc.tree);
            if (made_whole or is_another) doc.places_epoch = doc.epoch;
            if (made_whole or is_another or doc.moved_in_pass) doc.boxes_epoch = doc.epoch;
            // (On paper every round is a whole layout, and the other one would be of a window.)
            if (self.verify_incremental and (!made_whole or rounds > 0) and doc.tree.sheets == null) {
                // (Before the other layout, which reads everything.)
                if (doc.heldBack(src, document)) |node| std.debug.panic("html_layout: a layout of document {d} keeps boxes of what node {d} has, and its next change would not be told", .{ document.id, node.id });
                self.check(doc, src, document);
            }
            // (One whose columns are not filled is not the document's layout.)
            if (doc.tree.has_columns) columns.share(&doc.tree, self.allocator) catch return self.failed(doc);
            if (doc.tree.anchors.anchored.count() == 0) break;
            // (A size container that has another size by that: what is in it is laid out by it.)
            if (!(self.placeByAnchors(doc, src, document) catch return self.failed(doc))) break;
            rounds += 1;
        }
        if (made_whole) {
            doc.revision = laidOutAt(src, document);
            self.passed(doc, src, document, true);
            return doc;
        }
        // An incremental pass reads styles that are built already: the
        // revision it started from is the one it read (a generation it moved
        // anyway lays the next read out whole).
        doc.revision = now;
        // Kept clean only if its reads moved nothing: otherwise the next read
        // compares the revision and lays out whole, as before.
        const after = source.revision(src, document);
        self.passed(doc, src, document, after.tree == now.tree and after.document == now.document);
        return doc;
    }

    /// Something in the document is scrolled: what holds its place is known before the pass that may move it (anchoring.zig).
    /// Whether something is held by what that layout had, and what goes in this pass is asked for (`anchoring.letGo`).
    noinline fn holdPlaces(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode, now: platform.LayoutRevision) bool {
        const was_anchored = doc.anchored;
        doc.anchored = false;
        // (What was held before the boxes were given back is held still.)
        const was = doc.revision orelse return false;
        sticky.unstick(&doc.tree);
        var frame = doc.frame;
        frame.scroll = doc.scroll;
        anchoring.prepare(&doc.anchors, &doc.tree, frame, document, &doc.positions, was_anchored, src, self.allocator) catch {};
        if (doc.anchors.held.count() == 0) return false;
        if (was.document != now.document or doc.reports_overflowed or doc.reports.items.len == 0) {
            var nodes = doc.tree.by_node.iterator();
            while (nodes.next()) |entry| anchoring.note(&doc.anchors, &doc.tree, .{ .id = entry.id }, self.allocator) catch break;
        } else for (doc.reports.items) |*report| anchoring.note(&doc.anchors, &doc.tree, report.node, self.allocator) catch break;
        return was_anchored;
    }

    fn forgetReports(doc: *DocumentLayout) void {
        dropping.all(&doc.reports);
        dropping.all(&doc.postponed);
        doc.unboxed_moved = .empty;
        doc.reports_overflowed = false;
        doc.children_planned = false;
        doc.lists_moved = false;
        doc.leaves_none = false;
    }

    /// Whether the pass of `doc` has had more `rounds` than it can need, each
    /// of which settles one more container: the next lays the document out with
    /// what is in the containers, whose sizes stay as they are, and is the last.
    /// Nothing that a container holds changes the size that is asked for (`size_containment`), but what is around it may be another one for that, and have it be larger:
    /// where a box beside a float is narrower for being higher, which is asked for once (box_tree.Tree.too_high); and where one is as large as the cell that it is in,
    /// whose line goes by that of a text in the container that is a part of its size. Each round comes nearer to an end then, which may be far. (The specification says
    /// nothing of it. An item of a grid that is 100 px high in Chrome 160, 390 px in Firefox 162 and 275 px in Safari 27.3 is 226.8 px here: so high its line fits.)
    fn tooMany(doc: *const DocumentLayout, rounds: usize) bool {
        return rounds > 16 + 2 * doc.containers.count();
    }

    /// Tell the source how large the content boxes of the size containers are
    /// that were laid out since it was told last (protocol 6.9 containerSized),
    /// and which are no more. Whether there is something to read for it: a
    /// report, or what is in a container that has its size now. `whole`: the
    /// pass began with every box made again, so one that is not there now went
    /// without a word.
    noinline fn tellContainers(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode, whole: bool) Allocator.Error!bool {
        const tell = src.containerSized orelse return false;
        const tree = &doc.tree;
        var is_early = false;
        for (tree.sized.items) |node| {
            const index = tree.of(node) orelse {
                _ = doc.unsettled.swapRemove(node.id);
                if (doc.containers.swapRemove(node.id)) tell(src.context, document, node, false, 0, 0);
                continue;
            };
            const box = tree.get(index);
            box.more.sized = false;
            _ = doc.unsettled.swapRemove(node.id);
            if (!box.isSizeContainer()) {
                if (doc.containers.swapRemove(node.id)) tell(src.context, document, node, false, 0, 0);
                continue;
            }
            const size = contentSize(tree, index, asLaidOut);
            try doc.said.put(self.allocator, node.id, {});
            const known = try doc.containers.getOrPut(self.allocator, node.id);
            if (known.found_existing) {
                const was = known.value_ptr;
                // (No size is told finer than the browsers have one: Chrome 160 and Safari 27.3 count in 64ths of a px, Firefox 162 in 60ths.)
                if (@abs(was.width - size.width) < 1.0 / 64.0 and @abs(was.height - size.height) < 1.0 / 64.0) continue;
                // After the last round nothing is laid out by it any more: what is in there goes by the size that it has.
                if (!tree.defers) {
                    try doc.unsettled.put(self.allocator, node.id, {});
                    continue;
                }
            }
            known.value_ptr.* = size;
            // (What is in a drawing was read with it, and waits for nothing: in a window it is reported now, and a layout for paper hears of no report.)
            is_early = is_early or tree.sheets != null and box.isDrawing();
            tell(src.context, document, node, true, size.width, size.height);
        }
        dropping.all(&tree.sized);
        const more = doc.reports.items.len != 0 or doc.reports_overflowed or (tree.defers and (is_early or tree.waiting.items.len != 0));
        if (more or !whole) return more;
        var i = doc.containers.count();
        while (i > 0) {
            i -= 1;
            const node: LayoutNode = .{ .id = doc.containers.keys()[i] };
            if (tree.of(node)) |index| if (tree.get(index).isSizeContainer()) continue;
            doc.containers.swapRemoveAt(i);
            _ = doc.unsettled.swapRemove(node.id);
            tell(src.context, document, node, false, 0, 0);
        }
        return doc.reports.items.len != 0 or doc.reports_overflowed;
    }

    /// How large the content box of size container `index` is on the page. A width or a height that is of what is in the box is nobody's to ask, and
    /// 0 here. The room that a fieldset's legend takes of it counts as the box's: a legend may be so many of its container's units high (Chrome 160).
    /// `whole`: how large a box is, whose pieces in columns are known (`Tree.sizeOf`) or not yet.
    pub fn contentSize(tree: *const box_tree.Tree, index: box_tree.Index, whole: *const fn (tree: *const box_tree.Tree, index: box_tree.Index) platform.Size) platform.Size {
        const box = tree.get(index);
        const framed = tree.framedIn(index);
        const at = if (framed == box_tree.none) index else framed;
        const own = tree.get(at);
        const border = own.border();
        // (A box around one whose lines go down says how large that is: one that knows nothing of what is in it is less wide than its legend, which stands out of it.)
        const all = tree.spaceOf(at).size(tree.spaceOf(index).size(whole(tree, index)));
        // (As large as it is on the page, whichever way the lines there run.)
        const size = tree.spaceOf(at).size(.{
            .width = all.width - border[style.left] - border[style.right] - own.padding[style.left] - own.padding[style.right],
            .height = all.height - border[style.top] - border[style.bottom] - own.padding[style.top] - own.padding[style.bottom] + tree.legendRoom(at),
        });
        const holds = tree.spaceOf(index).size(.{ .width = @floatFromInt(@intFromBool(style.holdsWidth(box.style))), .height = @floatFromInt(@intFromBool(style.holdsHeight(box.style))) });
        return .{ .width = if (holds.width == 0) 0 else @max(0, size.width), .height = if (holds.height == 0) 0 else @max(0, size.height) };
    }

    fn asLaidOut(tree: *const box_tree.Tree, index: box_tree.Index) platform.Size {
        const box = tree.get(index);
        return .{ .width = box.width, .height = box.height };
    }

    /// A pass of `doc` succeeded: it is current, and every other document's
    /// layout compares its revision at its next read - a child navigable's
    /// viewport is its container's box in this layout. Blink's Document::
    /// UpdateStyleAndLayout (`owner->GetDocument().UpdateStyleAndLayout`),
    /// Gecko's Document::FlushPendingNotifications (`mParentDocument->
    /// FlushPendingNotifications`) and WebKit's Document::
    /// updateLayoutIfDimensionsOutOfDate (the owner's document first) bring
    /// the parent's layout up to date before a child's read for the same
    /// reason (at the revisions cited at `DocumentLayout.clean`). Clearing
    /// every other document's bit is the conservative form: a Browser holds
    /// few documents, and only those a read lays out.
    /// `current`: the revision `doc` keeps is the source's as of now - a
    /// generation the pass's own style reads moved is in it.
    fn passed(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode, current: bool) void {
        if (doc.tree.anchors.remembered.count() != 0) doc.tree.anchors.forgetGone(&doc.tree, self.allocator);
        for (self.documents.values()) |other| {
            if (other != doc) other.clean = false;
        }
        if (!current or doc.revision == null) {
            doc.clean = false;
            return;
        }
        self.markClean(doc, src, document);
    }

    /// Whether a read of `document`'s open pass ran out of memory (protocol
    /// 6.9 passRanOutOfMemory; GitHub #635, [ruling lazy635-20]): the source
    /// then answered a node as having nothing - no style, so no box - and a
    /// layout made from that read is not the document's. Kept, it answered
    /// every later read with those boxes missing, as the input it read had
    /// not moved; failed (`failed`), the next read lays the document out
    /// again. A source without the read never runs out.
    fn ranOutOfMemory(src: *const platform.LayoutSource, document: LayoutNode) bool {
        const read = src.passRanOutOfMemory orelse return false;
        return read(src.context, document);
    }

    /// The revision a layout's reads left: a style read builds what it
    /// first needs (the style engine's sheets move its generation then), so
    /// what the layout read is the source as it is after it, not before.
    fn laidOutAt(src: *const platform.LayoutSource, document: LayoutNode) platform.LayoutRevision {
        return source.revision(src, document);
    }

    /// Out of memory part way - in the renderer, or in a read of the source
    /// (`ranOutOfMemory`): no boxes until the next try.
    fn failed(self: *Layout, doc: *DocumentLayout) *DocumentLayout {
        doc.tree.clear(self.allocator);
        doc.revision = null;
        doc.clean = false;
        return doc;
    }

    /// Debug builds: `doc`, laid out incrementally, against a whole-document
    /// layout of the same input. The reads of the second layout resolve no
    /// style the first did not (it read every changed one): what they would
    /// report is dropped.
    fn check(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode) void {
        const kept = doc.reports.items.len;
        defer dropping.from(&doc.reports, kept);
        var whole: DocumentLayout = .init(self.allocator);
        defer whole.deinit(self.allocator);
        whole.tree.lays_out_skipped = doc.tree.lays_out_skipped;
        whole.tree.font_files = doc.tree.font_files;
        whole.tree.anchors.rememberAs(&doc.tree.anchors, self.allocator) catch return;
        hearTooHigh(self.allocator, &whole, doc) catch return;
        whole.moves.in_pass = true;
        layOut(&whole, self.allocator, src, document, true) catch return;
        // The incremental pass read everything it needed (`ensure` asked
        // first); a read of this whole layout ran out of memory, so it is not
        // the document's layout and proves nothing about the incremental one.
        if (ranOutOfMemory(src, document)) return;
        // (Who is seen is said behind this: `stick`.)
        var frame = doc.frame;
        frame.scroll = doc.tree.anchors.scroll;
        frame.positions = doc.tree.anchors.positions;
        for ([_]*box_tree.Tree{ &doc.tree, &whole.tree }) |tree| anchors.noteSight(tree, frame);
        self.verifications += 1;
        if (doc.tree.strayPlace()) |name| std.debug.panic("html_layout: the place of a box that is gone is kept in {s}", .{name});
        // (Such a box would be taken for one that somebody lays out: by the next pass, for the positioned boxes and for what is around it.)
        if (doc.stillMarked()) |node| std.debug.panic("html_layout: node {d} is to be laid out still, after all has been", .{node});
        var message: [512]u8 = undefined;
        var at: verify.At = .{};
        if (verify.differsAt(&doc.tree, &whole.tree, &message, &at)) |difference| {
            const Names = struct {
                src: *const platform.LayoutSource,
                pub fn of(names: @This(), node: LayoutNode) []const u8 {
                    if (node.id == 0) return "(anonymous)";
                    var namespace: platform.LayoutNamespace = .other;
                    return switch (names.src.kind(names.src.context, node)) {
                        .text => "#text",
                        .before => "::before",
                        .after => "::after",
                        .marker => "::marker",
                        .backdrop => "::backdrop",
                        else => names.src.name(names.src.context, node, &namespace).slice(),
                    };
                }
            };
            var detail: [8192]u8 = undefined;
            var writer: std.Io.Writer = .fixed(&detail);
            verify.describe(&doc.tree, &whole.tree, at, Names{ .src = src }, &writer);
            std.debug.panic("html_layout: an incremental layout differs from the whole document's: {s}\n{s}", .{ difference, writer.buffered() });
        }
    }

    /// `whole`, a layout of the same document that `doc` is held to, hears for which rooms a box was too high in that: which of them it stands in is no question of the
    /// sizes of the containers alone (box_tree.Tree.too_high).
    pub fn hearTooHigh(allocator: Allocator, whole: *DocumentLayout, doc: *const DocumentLayout) Allocator.Error!void {
        const heard = try doc.tree.too_high.clone(allocator);
        whole.tree.too_high.deinit(allocator);
        whole.tree.too_high = heard;
        for (whole.tree.too_high.values()) |*one| one.pass = box_tree.TooHigh.heard;
    }

    /// `hearTooHigh` of the first layout of `document` here, for the layout's own tests.
    pub fn holdTo(self: *Layout, document: LayoutNode, doc: *const DocumentLayout) Allocator.Error!void {
        const own = self.layoutOf(document) orelse return error.OutOfMemory;
        try hearTooHigh(self.allocator, own, doc);
        try own.tree.anchors.rememberAs(&doc.tree.anchors, self.allocator);
    }

    fn boxOf(self: *Layout, document: LayoutNode, node: LayoutNode) callconv(hot) ?struct { *DocumentLayout, box_tree.Index } {
        const doc = self.ensure(document) orelse return null;
        return .{ doc, doc.tree.of(node) orelse return self.skippedBoxOf(document, doc, node) };
    }

    /// `boxOf` for a node with no box in `doc`: one in contents that an element around it skips is laid out for whoever asks where
    /// it would be (CSS Contain 2 4, whose example calls getBoundingClientRect() of one; Tree.lays_out_skipped). The browsers lay out
    /// the skipped subtree alone, at each such read: Blink's DisplayLockUtilities::ScopedForcedUpdate, Gecko's
    /// PresShell::EnsureReflowIfFrameHasHiddenContent, WebKit's LayoutOptions::ContentVisibilityForceLayout. Here the document is,
    /// once, and its changes are laid out as any others are.
    noinline fn skippedBoxOf(self: *Layout, document: LayoutNode, doc: *DocumentLayout, node: LayoutNode) ?struct { *DocumentLayout, box_tree.Index } {
        if (doc.tree.lays_out_skipped or doc.tree.root == box_tree.none) return null;
        const src = self.sourceNow() orelse return null;
        const skipped = skipped: {
            var at = node;
            while (true) {
                at = src.parent(src.context, at);
                if (at.id == 0) break :skipped false;
                const around = doc.tree.get(doc.tree.of(at) orelse {
                    if (doc.tree.contents.get(at.id)) |entry| if (entry.skips) break :skipped true;
                    continue;
                }).style;
                break :skipped around.content_visibility_hidden or (around.details and !around.details_open) or (around.details_own and doc.tree.skipsHolder(doc.tree.of(at).?));
            }
        };
        if (!skipped) return null;
        return self.boxOfAll(document, doc, node);
    }

    /// `node`'s box once what is skipped in `doc` is laid out too.
    noinline fn boxOfAll(self: *Layout, document: LayoutNode, doc: *DocumentLayout, node: LayoutNode) ?struct { *DocumentLayout, box_tree.Index } {
        doc.tree.lays_out_skipped = true;
        doc.revision = null;
        doc.clean = false;
        const again = self.ensure(document) orelse return null;
        return .{ again, again.tree.of(node) orelse return null };
    }

    /// `boxOf` for who asks what there is to scroll in the box, or scrolls it: a scroll container that skips its own contents
    /// (`content-visibility: hidden`) has them laid out for that. So a page may put a panel that it hides so to a place, and finds it there when it
    /// shows it (Firefox 162; WPT css/css-contain/content-visibility/content-visibility-090.html. In Chrome 160 it has nothing to scroll while it
    /// is hidden, but keeps the place that it had: docs/deviations.md; GitHub #1405).
    fn scrollerOf(self: *Layout, document: LayoutNode, node: LayoutNode) ?struct { *DocumentLayout, box_tree.Index } {
        const doc, const index = self.boxOf(document, node) orelse return null;
        if (!isUnread(&doc.tree, index)) return .{ doc, index };
        return self.boxOfAll(document, doc, node);
    }

    /// Whether nobody has laid out what `index`'s box, a scroll container, skips.
    fn isUnread(tree: *const box_tree.Tree, index: box_tree.Index) bool {
        return tree.get(index).style.content_visibility_hidden and !tree.lays_out_skipped and fragments.hasScrollPosition(tree, index);
    }

    pub fn layoutBox(self: *Layout, document: LayoutNode, node: LayoutNode) ?platform.BoxMetrics {
        const doc, const index = self.scrollerOf(document, node) orelse return null;
        self.metrics_reads += 1;
        const frame = self.frameOf(document, doc);
        self.measureText(doc, index);
        return fragments.metrics(&doc.tree, frame, index);
    }

    /// The text of `index`'s box, a control, is measured for the scroll sizes that are
    /// read next. Nothing for any other box, and out of memory the control is taken
    /// for one that shows all of its text.
    inline fn measureText(self: *Layout, doc: *DocumentLayout, index: box_tree.Index) void {
        if (control_text.isControl(doc.tree.get(index))) self.measureControl(doc, index);
    }

    noinline fn measureControl(self: *Layout, doc: *DocumentLayout, index: box_tree.Index) void {
        doc.tree.control = null;
        const src = self.sourceNow() orelse return;
        const asked: control_text.Asked = .{ .doc = doc, .allocator = self.allocator, .src = src, .index = index };
        asked.measure() catch {};
    }

    /// Protocol 6.9 textPlace: of a text area and a field, whose text is their own, of a Text
    /// node, of what is in an element's box, and from any place on to the next line.
    pub fn textPlace(self: *Layout, document: LayoutNode, node: LayoutNode, at: platform.TextAt) ?platform.TextPlace {
        const doc, const index = self.boxOf(document, node) orelse return null;
        const src = self.sourceNow() orelse return null;
        const frame = self.frameOf(document, doc);
        if (!control_text.isControl(doc.tree.get(index))) {
            defer _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
            const page: page_text.Asked = .{ .tree = &doc.tree, .frame = frame, .reader = .{ .source = src, .scratch = doc.scratch.allocator() } };
            switch (at.kind) {
                .point => return seenPlace(doc, frame, index, page.nearestTo(index, underPoint(doc, frame, index, at).point) catch null),
                .offset => return seenPlace(doc, frame, index, if (doc.tree.get(index).node_kind == .text) page.placeIn(index, at) catch null else page.placeBesideAt(index, at.offset)),
                else => {},
            }
            const within = if (at.within.id == 0) doc.tree.root else doc.tree.of(at.within) orelse return null;
            return seenPlace(doc, frame, index, switch (at.kind) {
                .below, .above => page.beyond(index, underPoint(doc, frame, index, at), within) catch null,
                .line_start, .line_end => page.endOfLine(index, at, within) catch null,
                else => null,
            });
        }
        if (doc.positions.count() != 0) self.clampText(document, doc, index);
        const asked: control_text.Asked = .{ .doc = doc, .allocator = self.allocator, .src = src, .index = index };
        return seenPlace(doc, frame, index, asked.place(frame, underPoint(doc, frame, index, at)) catch null);
    }

    /// `at` with its point where the layout has what is seen there, by the box
    /// that is asked about: the transformed ones in that one are read as they
    /// stand in it.
    fn underPoint(doc: *const DocumentLayout, frame: fragments.Frame, index: box_tree.Index, at: platform.TextAt) platform.TextAt {
        if (!doc.tree.any_moved) return at;
        var out = at;
        out.point = (moved.Matrices{ .tree = &doc.tree, .frame = frame }).under(index, at.point) orelse at.point;
        return out;
    }

    /// `found` where it is seen: by the box of the node that it is in, `index`
    /// where that has none.
    fn seenPlace(doc: *const DocumentLayout, frame: fragments.Frame, index: box_tree.Index, found: ?platform.TextPlace) ?platform.TextPlace {
        if (!doc.tree.any_moved) return found;
        var out = found orelse return null;
        const matrices: moved.Matrices = .{ .tree = &doc.tree, .frame = frame };
        const box = doc.tree.of(out.node) orelse index;
        out.caret = matrices.seen(box, out.caret);
        out.line = matrices.seen(box, out.line);
        return out;
    }

    /// Protocol 6.9 mapRect.
    pub fn mapRect(self: *Layout, document: LayoutNode, node: LayoutNode, rect: platform.Rect, way: platform.BoxWay) ?platform.Rect {
        const doc, const index = self.boxOf(document, node) orelse return null;
        const frame = self.frameOf(document, doc);
        const corner = fragments.cornerOf(&doc.tree, frame, index);
        const matrices: moved.Matrices = .{ .tree = &doc.tree, .frame = frame };
        const laid_out: platform.Rect = .{ .x = corner.x + rect.x, .y = corner.y + rect.y, .width = rect.width, .height = rect.height };
        if (way == .laid_out) return laid_out;
        if (way == .out_of) return matrices.seen(index, laid_out);
        const under = matrices.rectUnder(index, rect) orelse return null;
        return .{ .x = under.x - corner.x, .y = under.y - corner.y, .width = under.width, .height = under.height };
    }

    /// Protocol 6.9 stickyBoxes.
    pub fn stickyBoxes(self: *Layout, document: LayoutNode, node: LayoutNode, scroller: LayoutNode, allocator: Allocator) platform.Error![]platform.StickyBox {
        const doc, const index = self.boxOf(document, node) orelse return allocator.alloc(platform.StickyBox, 0);
        if (doc.tree.sticky.count() == 0) return allocator.alloc(platform.StickyBox, 0);
        const around = if (scroller.id == document.id) box_tree.none else (self.boxOf(document, scroller) orelse return allocator.alloc(platform.StickyBox, 0))[1];
        return sticky.boxesAround(&doc.tree, self.frameOf(document, doc), index, around, allocator);
    }

    /// Protocol 6.9 textRects.
    pub fn textRects(self: *Layout, document: LayoutNode, node: LayoutNode, first: usize, last: usize, allocator: Allocator) platform.Error![]platform.Rect {
        const doc, const index = self.boxOf(document, node) orelse return allocator.alloc(platform.Rect, 0);
        const src = self.sourceNow() orelse return allocator.alloc(platform.Rect, 0);
        if (doc.tree.get(index).node_kind != .text) return allocator.alloc(platform.Rect, 0);
        const frame = self.frameOf(document, doc);
        defer _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const page: page_text.Asked = .{ .tree = &doc.tree, .frame = frame, .reader = .{ .source = src, .scratch = doc.scratch.allocator() } };
        const rects = page.rectsIn(index, first, last, allocator) catch return error.OutOfMemory;
        const matrices: moved.Matrices = .{ .tree = &doc.tree, .frame = frame };
        if (doc.tree.any_moved) for (rects) |*rect| {
            rect.* = matrices.seen(index, rect.*);
        };
        return rects;
    }

    /// Protocol 6.9 textBoxes.
    pub fn textBoxes(self: *Layout, document: LayoutNode, node: LayoutNode, allocator: Allocator) platform.Error![]platform.TextBox {
        const doc, const index = self.boxOf(document, node) orelse return allocator.alloc(platform.TextBox, 0);
        const src = self.sourceNow() orelse return allocator.alloc(platform.TextBox, 0);
        const frame = self.frameOf(document, doc);
        defer _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const page: page_text.Asked = .{ .tree = &doc.tree, .frame = frame, .reader = .{ .source = src, .scratch = doc.scratch.allocator() } };
        const boxes = page.boxesOf(index, allocator) catch return error.OutOfMemory;
        const matrices: moved.Matrices = .{ .tree = &doc.tree, .frame = frame };
        if (doc.tree.any_moved) for (boxes) |*box| {
            box.rect = matrices.seen(index, box.rect);
        };
        return boxes;
    }

    /// Protocol 6.9 lineEnds.
    pub fn lineEnds(self: *Layout, document: LayoutNode, node: LayoutNode) platform.LineEnds {
        const doc, const index = self.boxOf(document, node) orelse return .{};
        const src = self.sourceNow() orelse return .{};
        if (control_text.isControl(doc.tree.get(index))) {
            const field: control_text.Asked = .{ .doc = doc, .allocator = self.allocator, .src = src, .index = index };
            return .{ .cut = field.isLonger() catch false };
        }
        defer _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const page: page_text.Asked = .{ .tree = &doc.tree, .frame = self.frameOf(document, doc), .reader = .{ .source = src, .scratch = doc.scratch.allocator() } };
        return page.lineEnds(index) catch .{};
    }

    /// Protocol 6.9 displayList (paint.zig).
    pub fn displayList(self: *Layout, document: LayoutNode, canvas: platform.Rect, to: *platform.display_list.Builder) platform.Error!bool {
        const doc = self.ensure(document) orelse return false;
        const src = self.sourceNow() orelse return false;
        if (src.paint == null) return false;
        // (A document whose element is gone, or not displayed, shows its white canvas.)
        if (doc.tree.root == box_tree.none) return true;
        // (Painted by who is in it, it would be painted without an end.)
        if (doc.is_painted) return true;
        self.bringOrder(document, &doc.tree) catch return error.OutOfMemory;
        try self.paintInto(document, doc, canvas, canvas, box_tree.none, to);
        return true;
    }

    /// Protocol 6.9 elementList: asked in the middle of a picture of the document too, of what is shown in that.
    pub fn elementList(self: *Layout, document: LayoutNode, element: LayoutNode, to: *platform.display_list.Builder) platform.Error!bool {
        const doc = self.ensure(document) orelse return false;
        const src = self.sourceNow() orelse return false;
        if (src.paint == null) return false;
        // (One whose element is gone, or not displayed, shows nothing: its picture is an empty one.)
        if (doc.tree.root == box_tree.none) return element.id == document.id;
        self.bringOrder(document, &doc.tree) catch return error.OutOfMemory;
        const index = if (element.id == document.id) box_tree.none else doc.tree.of(element) orelse return false;
        if (index != box_tree.none and !doc.tree.captured_boxes.contains(index)) return false;
        // (The canvas of all that the window may be asked for: it is kept, and nobody knows yet for which part of it.)
        const frame = self.frameOf(document, doc);
        const across, const down = fragments.viewportScrollingArea(&doc.tree, frame);
        const canvas: platform.Rect = .{ .x = -frame.scroll.x, .y = -frame.scroll.y, .width = @max(across, frame.viewport.width), .height = @max(down, frame.viewport.height) };
        // (Of the page, and of its root, nothing is shown but what was in the window. Of any other element all of it: the picture moves, and may come from outside.)
        const is_page = index == box_tree.none or index == doc.tree.root;
        try self.paintInto(document, doc, canvas, if (is_page) .{ .width = frame.viewport.width, .height = frame.viewport.height } else null, index, to);
        return true;
    }

    /// Protocol 6.9 boxPieces.
    pub fn boxPieces(self: *Layout, document: LayoutNode, node: LayoutNode) platform.BoxPieces {
        const doc, const index = self.boxOf(document, node) orelse return .no_box;
        const pieces = doc.tree.piecesOf(index) orelse return .one;
        return if (pieces.len > 1) .several else .one;
    }

    /// Protocol 6.9 paintPlaces.
    pub fn paintPlaces(self: *Layout, document: LayoutNode, nodes: []const LayoutNode, places: []u32) bool {
        const doc = self.ensure(document) orelse return false;
        self.bringOrder(document, &doc.tree) catch return false;
        const order = doc.tree.paint_order orelse return false;
        for (nodes, places) |node, *place| {
            const index = doc.tree.of(node) orelse box_tree.none;
            place.* = if (std.mem.indexOfScalar(box_tree.Index, order, index)) |at| @intCast(at + 1) else 0;
        }
        return true;
    }

    /// `alone`: the box of a captured element, whose picture it is; `none` for the page's.
    fn paintInto(self: *Layout, document: LayoutNode, doc: *DocumentLayout, canvas: platform.Rect, seen: ?platform.Rect, alone: box_tree.Index, to: *platform.display_list.Builder) platform.Error!void {
        const was_painted = doc.is_painted;
        doc.is_painted = true;
        defer doc.is_painted = was_painted;
        // (What it takes is let go of with the picture: a page's fonts are open in it.)
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        var brief: scratch_arena.Arena = .init(self.allocator);
        defer brief.deinit();
        var painter = self.painterOf(document, doc, canvas, to, arena.allocator(), &brief);
        painter.alone = alone;
        // (One that begins a line by a style of its own is not asked how far it is seen.)
        painter.seen = if (doc.tree.has_first_lines) null else seen;
        painter.page(if (alone != box_tree.none) doc.tree.captured_boxes.get(alone).? else orderOf(&doc.tree)) catch return error.OutOfMemory;
    }

    /// The sheets that `doc` is laid out on, as many at a time as `PrintSheet.at_once` says.
    fn paintSheets(self: *Layout, document: LayoutNode, doc: *DocumentLayout, its: *const sheets.Sheets, to: *platform.display_list.Builder) platform.Error!void {
        if (doc.is_painted) return;
        doc.is_painted = true;
        defer doc.is_painted = false;
        self.bringOrder(document, &doc.tree) catch return error.OutOfMemory;
        const canvas = its.canvas(&doc.tree);
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        var brief: scratch_arena.Arena = .init(self.allocator);
        defer brief.deinit();
        const order = order: {
            var painter = self.painterOf(document, doc, canvas, to, arena.allocator(), &brief);
            break :order painter.prepareSheets(orderOf(&doc.tree), its) catch return error.OutOfMemory;
        };
        var some: std.heap.ArenaAllocator = .init(self.allocator);
        defer some.deinit();
        var first: u32 = 0;
        while (first < its.count) {
            if (its.asked.wanted) |wanted| if (!wanted(its.asked.context, first)) {
                first += 1;
                continue;
            };
            var count = if (its.asked.at_once == 0) its.count else @min(its.asked.at_once, its.count - first);
            if (its.asked.wanted) |wanted| for (1..count) |more| if (!wanted(its.asked.context, first + @as(u32, @intCast(more)))) {
                count = @intCast(more);
                break;
            };
            _ = some.reset(.{ .retain_with_limit = 256 * 1024 });
            var painter = self.painterOf(document, doc, canvas, to, some.allocator(), &brief);
            painter.someSheets(its, &order, first, first + count) catch return error.OutOfMemory;
            const written = its.asked.written orelse {
                first += count;
                continue;
            };
            switch (written(its.asked.context, first, count)) {
                .goes_on => first += count,
                .again => {},
                .ends => return,
            }
        }
    }

    /// What is painted of a page: a captured element has its own picture.
    fn orderOf(tree: *const box_tree.Tree) []const box_tree.Index {
        return if (tree.captured_boxes.count() != 0) tree.uncaptured else tree.paint_order.?;
    }

    fn painterOf(self: *Layout, document: LayoutNode, doc: *DocumentLayout, canvas: platform.Rect, to: *platform.display_list.Builder, kept: Allocator, brief: *scratch_arena.Arena) paint.Painter {
        const src = self.sourceNow().?;
        const frame = self.frameOf(document, doc);
        const reader: source.Reader = .{ .source = src, .scratch = brief.allocator() };
        var painter: paint.Painter = .{
            .tree = &doc.tree,
            .frame = frame,
            .reader = reader,
            .brief = brief,
            .kept = kept,
            .cuts = .{ .asked = .{ .tree = &doc.tree, .frame = frame, .reader = .{ .source = src, .scratch = kept } } },
            .to = to,
            .text = .{ .to = to, .scratch = brief.allocator(), .kept = kept, .files = &self.font_files, .font_file = src.fontFile, .font_context = src.context, .has_unseen = doc.tree.sheets != null },
            .doc = doc,
            .doc_allocator = self.allocator,
            .canvas = canvas,
            .corners = .{ .tree = &doc.tree, .allocator = kept },
        };
        var caret: platform.TextCaret = .{};
        if (src.caret) |ask| if (ask(src.context, document, &caret)) {
            painter.caret = caret;
        };
        return painter;
    }

    /// Protocol 6.9 printList (sheets.zig).
    ///
    /// The layout is one of its own, with styles as the source has them now, and the one that scripts ask of stays as it is.
    pub fn printList(self: *Layout, document: LayoutNode, sheet: platform.PrintSheet, to: *platform.display_list.Builder) platform.Error!platform.PrintedSheets {
        const src = self.sourceNow() orelse return .{};
        if (document.id == 0 or src.paint == null) return .{};
        const seen = self.layoutOf(document) orelse return error.OutOfMemory;
        if (seen.in_pass) return .{};
        const allocator = self.allocator;
        var its: sheets.Sheets = .{ .asked = sheet, .source = src, .allocator = allocator };
        defer its.deinit();
        const doc = try allocator.create(DocumentLayout);
        defer allocator.destroy(doc);
        doc.* = .init(allocator);
        defer doc.deinit(allocator);
        doc.tree.font_files = &self.font_files;
        doc.tree.sheets = &its;
        // (Nobody is to lay out the same document meanwhile: `ensure`.)
        seen.in_pass = true;
        defer seen.in_pass = false;
        // The source was told how large the size containers are on paper: that is what it knows now, and it is told what they are in the window by the next layout of that.
        try seen.containers.ensureTotalCapacity(allocator, 64);
        defer if (doc.containers.count() != 0) {
            for (doc.containers.keys(), doc.containers.values()) |node, size| seen.containers.put(allocator, node, size) catch break;
            seen.clean = false;
            seen.revision = null;
        };
        var out: platform.PrintedSheets = .{ .count = 1 };
        while (true) {
            _ = self.pass(doc, src, document, source.revision(src, document));
            if (doc.revision == null) return error.OutOfMemory;
            if (doc.tree.root == box_tree.none) {
                try its.tellAll(&doc.tree);
                return out;
            }
            // A page that is wider than the paper is laid out once more, on larger sheets.
            const width = its.reach(&doc.tree) / sheet.width;
            if (out.times != 1 or !(sheet.most > 1) or width <= 1 + 1e-6) break;
            out.times = @min(width, sheet.most);
            its.times = out.times;
            doc.revision = null;
        }
        seen.in_pass = false;
        try its.findMoved(&doc.tree, self.frameOf(document, doc));
        // (All that is painted is on one of the sheets: a clip ends where the last one does.)
        try its.tellAll(&doc.tree);
        out.count, out.is_vertical = .{ its.count, doc.tree.page.crosses };
        if (sheet.told) |told| if (!told(sheet.context, &out)) return out;
        try self.paintSheets(document, doc, &its, to);
        return out;
    }

    /// Protocol 6.9 boxSize: `layoutBox`'s sizes alone (fragments.sizes):
    /// no position walk, no offsetParent, no scroll extent. It still takes
    /// the frame through `frameOf`, as every read does: its re-clamp of
    /// the viewport's scroll after a pass (one compare at the origin) is
    /// what scrollX and scrollY read next, whichever geometry read made the
    /// pass. Debug builds compare it with `layoutBox`'s answer on every read.
    pub fn boxSize(self: *Layout, document: LayoutNode, node: LayoutNode) callconv(hot) ?platform.BoxSize {
        const doc, const index = self.boxOf(document, node) orelse return null;
        self.size_reads += 1;
        const frame = self.frameOf(document, doc);
        if (builtin.mode == .debug) {
            const size = fragments.sizes(&doc.tree, frame, index);
            const full = fragments.metrics(&doc.tree, frame, index);
            if (full.offset.width != size.offset.width or full.offset.height != size.offset.height or !std.meta.eql(full.client, size.client))
                std.debug.panic("html_layout: boxSize of node {d} differs from layoutBox's sizes", .{node.id});
        }
        return fragments.sizes(&doc.tree, frame, index);
    }

    /// Protocol 6.9 contentBox (fragments.contentOf): a size read, as `boxSize`
    /// is, and like it one that takes the frame.
    pub fn contentBox(self: *Layout, document: LayoutNode, node: LayoutNode) ?platform.ContentBox {
        const doc, const index = self.boxOf(document, node) orelse return null;
        self.size_reads += 1;
        _ = self.frameOf(document, doc);
        return fragments.contentOf(&doc.tree, index);
    }

    /// Protocol 6.9 usedBox (fragments.usedBox), another of them.
    pub fn usedBox(self: *Layout, document: LayoutNode, node: LayoutNode) ?platform.UsedBox {
        const doc, const index = self.boxOf(document, node) orelse return self.usedMarker(document, node);
        self.size_reads += 1;
        return fragments.usedBox(&doc.tree, self.frameOf(document, doc), index);
    }

    /// The same of `node` where that is the marker which stands beside a list item (markers.zig): it has no box of its own.
    noinline fn usedMarker(self: *Layout, document: LayoutNode, node: LayoutNode) ?platform.UsedBox {
        const src = self.sourceNow() orelse return null;
        const ask_marker = src.markerOf orelse return null;
        const item = src.parent(src.context, node);
        if (item.id == 0 or ask_marker(src.context, item).id != node.id) return null;
        const doc, const index = self.boxOf(document, item) orelse return null;
        self.size_reads += 1;
        const own = markers.of(.{ .tree = &doc.tree, .frame = self.frameOf(document, doc), .reader = .{ .source = src, .scratch = doc.scratch.allocator() } }, index) orelse return null;
        const none: [4]f64 = @splat(0);
        const size = doc.tree.spaceOf(doc.tree.insideOf(index)).size(.{ .width = own.width, .height = own.above + own.below });
        return .{ .content = size, .margin = none, .border = none, .padding = none, .inset = none, .inline_box = false };
    }

    /// Protocol 6.9 gridTracks (grid.tracksOf).
    pub fn gridTracks(self: *Layout, document: LayoutNode, node: LayoutNode, axis: platform.GridAxis, allocator: Allocator) platform.Error!?platform.GridTracks {
        const doc, const index = self.boxOf(document, node) orelse return null;
        self.size_reads += 1;
        return grid.tracksOf(&doc.tree, index, axis, allocator) catch error.OutOfMemory;
    }

    pub fn clientRects(self: *Layout, document: LayoutNode, node: LayoutNode, allocator: Allocator) platform.Error![]platform.Rect {
        const doc, const index = self.boxOf(document, node) orelse return allocator.alloc(platform.Rect, 0);
        return fragments.clientRects(&doc.tree, self.frameOf(document, doc), index, allocator) catch error.OutOfMemory;
    }

    /// The scroll position of `node`'s scrolling box (protocol 6.9
    /// scrollPosition). The viewport's when `node` is the document: that lays
    /// nothing out at the origin; elsewhere what a layout moves may take the
    /// position with it (anchoring.zig). An element's is the origin for
    /// one with no box, or whose box does not scroll, and clamped to its
    /// contents as they are now: with no element scrolled that lays nothing out
    /// either.
    pub fn scrollPosition(self: *Layout, document: LayoutNode, node: LayoutNode) platform.Point {
        const kept = self.documents.get(document.id) orelse return .{};
        if (node.id == document.id) {
            // (At its beginning it is held by nothing, and stays there.)
            if (kept.scroll.x == 0 and kept.scroll.y == 0) return .{};
            // (Nor are the boxes made again for it that were given back.)
            if (kept.revision == null) return kept.scroll;
            const page = self.ensure(document) orelse return kept.scroll;
            return self.frameOf(document, page).scroll;
        }
        if (kept.positions.count() == 0) return .{};
        const doc, const index = self.boxOf(document, node) orelse return .{};
        if (self.frameOf(document, doc).positions == null) return .{};
        self.clampText(document, doc, index);
        return scroll.positionOf(&doc.tree, &doc.positions, index);
    }

    /// The position of a control within its text as it is now: what is typed or set
    /// there moves no box, so no layout came after it (`clampAll`).
    fn clampText(self: *Layout, document: LayoutNode, doc: *DocumentLayout, index: box_tree.Index) void {
        const box = doc.tree.get(index);
        if (control_text.isControl(box)) if (doc.positions.getIndex(box.node.id)) |i| self.clampOne(document, doc, i, index);
    }

    /// CSSOM View 1 "perform a scroll" of `node`'s scrolling box to `point`
    /// (protocol 6.9 setScrollPosition): the viewport's when `node` is the
    /// document, else that of its box, where that is a scroll container -
    /// clamped as "scroll an element" steps 2-3 clamp, to the ends of the
    /// scrolling area (`clampScroll`, `scroll.clamped`). Every scroll is
    /// instant: no frame paints a smooth one.
    pub fn setScrollPosition(self: *Layout, document: LayoutNode, node: LayoutNode, point: platform.Point, behavior: platform.ScrollBehavior) void {
        _ = behavior;
        if (node.id != document.id) return self.scrollElement(document, node, point);
        // The origin needs no layout to clamp to: it is never past an end.
        // (A place to the left of it may be one of a right-to-left page.)
        if (point.x == 0 and point.y <= 0) {
            if (self.documents.get(document.id)) |doc| {
                doc.scroll = .{};
                doc.scrolls += 1;
                doc.anchors.forget(self.allocator, document);
                self.tryAgain(doc);
            }
            return;
        }
        const doc = self.ensure(document) orelse return;
        // The elements' positions with it, once in this epoch.
        _ = self.frameOf(document, doc);
        const to = clampScroll(doc, point);
        if (!std.meta.eql(to, doc.scroll)) doc.anchors.forget(self.allocator, document);
        doc.scroll = to;
        doc.scrolls += 1;
        doc.clamped_epoch = doc.epoch;
        self.tryAgain(doc);
    }

    /// The columns of `doc` are filled. What is placed by an anchor in them, and is in none, is placed again (anchors.zig `findParted`). Whether there is something to
    /// lay out by that: the columns are as they were before then.
    noinline fn placeByAnchors(self: *Layout, doc: *DocumentLayout, src: *const platform.LayoutSource, document: LayoutNode) Allocator.Error!bool {
        const tree = &doc.tree;
        // (One such box may have columns with the anchor of another one in them: a round for each at the most.)
        if (tree.has_columns) for (0..tree.anchors.anchored.count()) |_| {
            if (!try anchors.findParted(tree, self.allocator)) break;
            columns.gather(tree);
            var ctx: block.Context = .{ .tree = tree, .reader = .{ .source = src, .scratch = doc.scratch.allocator() }, .allocator = self.allocator, .scratch = &doc.contexts, .viewport = doc.frame.viewport, .quirks = doc.frame.quirks };
            try block.layoutPositioned(&ctx);
            if (tree.defers and (tree.containers != 0 or doc.containers.count() != 0) and try self.tellContainers(doc, src, document, false)) return true;
            try columns.share(tree, self.allocator);
        };
        var frame = doc.frame;
        frame.scroll = tree.anchors.scroll;
        frame.positions = tree.anchors.positions;
        anchors.noteSeen(tree, frame);
        return false;
    }

    /// Something was scrolled: what is placed by an anchor is placed again by the next pass, that has nothing else to do for it (anchors.zig).
    fn tryAgain(self: *Layout, doc: *DocumentLayout) callconv(hot) void {
        // (All that a scroll costs where nothing is placed so.)
        if (doc.tree.anchors.anchored.count() != 0) self.placeWhatIsAnchored(doc);
    }

    noinline fn placeWhatIsAnchored(self: *Layout, doc: *DocumentLayout) void {
        if (!doc.in_pass) self.placeAgain(doc, doc.tree.get(doc.tree.anchors.anchored.keys()[0]).node);
    }

    /// The next read has a pass, though nothing says that something is laid out otherwise: `node`, a box that is placed by an anchor, may be elsewhere.
    fn placeAgain(self: *Layout, doc: *DocumentLayout, node: LayoutNode) void {
        if (doc.revision == null) return;
        self.inputsMoved();
        doc.clean = false;
        doc.reports.append(self.allocator, .{ .node = node, .reason = .transform }) catch self.overflow(doc);
    }

    /// Protocol 6.9 scrollRange.
    pub fn scrollRange(self: *Layout, document: LayoutNode, node: LayoutNode) platform.ScrollRange {
        // (Longer than any page.)
        const before: platform.Point = .{ .x = -1e9, .y = -1e9 };
        const behind: platform.Point = .{ .x = 1e9, .y = 1e9 };
        if (node.id == document.id) {
            const doc = self.ensure(document) orelse return .{};
            _ = self.frameOf(document, doc);
            return .{ .least = clampScroll(doc, before), .most = clampScroll(doc, behind) };
        }
        const doc, const index = self.scrollerOf(document, node) orelse return .{};
        if (!fragments.hasScrollPosition(&doc.tree, index)) return .{};
        _ = self.frameOf(document, doc);
        self.measureText(doc, index);
        return .{ .least = scroll.clamped(&doc.tree, index, before), .most = scroll.clamped(&doc.tree, index, behind) };
    }

    fn scrollElement(self: *Layout, document: LayoutNode, node: LayoutNode, point: platform.Point) void {
        const doc, const index = self.scrollerOf(document, node) orelse return;
        if (!fragments.hasScrollPosition(&doc.tree, index)) return;
        _ = self.frameOf(document, doc);
        self.measureText(doc, index);
        // Out of memory: it stays where it is.
        self.keepPosition(doc, node, scroll.clamped(&doc.tree, index, point)) catch {};
    }

    fn keepPosition(self: *Layout, doc: *DocumentLayout, node: LayoutNode, point: platform.Point) Allocator.Error!void {
        doc.scrolls += 1;
        if (!std.meta.eql(point, doc.positions.get(node.id) orelse platform.Point{})) doc.anchors.forget(self.allocator, node);
        if (point.x == 0 and point.y == 0) {
            _ = doc.positions.swapRemove(node.id);
        } else {
            try doc.positions.put(self.allocator, node.id, point);
        }
        self.tryAgain(doc);
    }

    /// Protocol 6.9 clipAround: the nearest box around `node`'s in its
    /// containing block chain that does not show all of what is in it
    /// (`scroll.shows`), with what it shows, in viewport coordinates, as far as
    /// a rectangle can say it of a box that is turned; none at
    /// `within`'s box, nor past it.
    pub fn clipAround(self: *Layout, document: LayoutNode, node: LayoutNode, within: LayoutNode) ?platform.Clip {
        const doc, const index = self.boxOf(document, node) orelse return null;
        const tree = &doc.tree;
        const last = if (within.id != 0) tree.of(within) orelse box_tree.none else box_tree.none;
        var at = tree.scrolledIn(index);
        while (at != box_tree.none and at != last) : (at = tree.scrolledIn(at)) {
            const box = tree.get(at);
            if (box.parent == box_tree.none and !box.style.paint_containment) break;
            const shown = scroll.shows(tree, at, .{ .width = box.width, .height = box.height }) orelse continue;
            const frame = self.frameOf(document, doc);
            const corner = tree.cornerOf(at).scrolled(frame.scrolledBy(tree, at));
            const edges = (moved.Matrices{ .tree = tree, .frame = frame }).seenEdges(at, corner.edges(shown.edges));
            return .{
                .node = box.node,
                .left = edges.left,
                .top = edges.top,
                .right = edges.right,
                .bottom = edges.bottom,
                .scroll_container = shown.scroll_container,
            };
        }
        return null;
    }

    /// `tree`'s painting order as it is now. Nobody reports that the top layer
    /// has another order, or that an animation makes a layer of its element, which
    /// move no box: the source is asked where a box is in it, and which those are.
    fn bringOrder(self: *Layout, document: LayoutNode, tree: *box_tree.Tree) Allocator.Error!void {
        const src = self.source;
        var some: [3]Some = undefined;
        const top_layer = try self.nodesOf(document, if (src != null and tree.has_top_layer) src.?.topLayer else null, &some[0]);
        defer if (top_layer.len > some[0].len) self.allocator.free(top_layer);
        const animated = try self.nodesOf(document, if (src != null) src.?.animatedLayers else null, &some[1]);
        defer if (animated.len > some[1].len) self.allocator.free(animated);
        const captured = try self.nodesOf(document, if (src != null) src.?.captured else null, &some[2]);
        defer if (captured.len > some[2].len) self.allocator.free(captured);
        if (tree.paint_order != null and !(areSame(top_layer, tree.top_order.items) and areSame(animated, tree.animated.items) and areSame(captured, tree.captured.items))) tree.invalidatePaintOrder(self.allocator);
        if (tree.paint_order != null) return;
        dropping.all(&tree.top_order);
        try tree.top_order.appendSlice(self.allocator, top_layer);
        dropping.all(&tree.animated);
        dropping.all(&tree.animated_boxes);
        try tree.animated.appendSlice(self.allocator, animated);
        for (animated) |node| if (tree.of(node)) |index| try tree.animated_boxes.put(self.allocator, index, {});
        dropping.all(&tree.captured);
        dropping.all(&tree.captured_boxes);
        try tree.captured.appendSlice(self.allocator, captured);
        tree.shows_captured = if (captured.len == 0) box_tree.none else tree.of(captured[0]) orelse box_tree.none;
        for (captured[@min(1, captured.len)..]) |node| if (tree.of(node)) |index| try tree.captured_boxes.put(self.allocator, index, &.{});
        tree.paint_order = try hit_test.paintOrder(tree, top_layer, self.allocator);
        errdefer tree.invalidatePaintOrder(self.allocator);
        try tree.partOrder(self.allocator);
    }

    const Some = [16]LayoutNode;

    /// What `ask` has of `document`: in `some`, or if they are more, in memory of their own.
    fn nodesOf(self: *Layout, document: LayoutNode, ask: ?*const fn (?*anyopaque, LayoutNode, [*]LayoutNode, u32) callconv(.c) u32, some: *Some) Allocator.Error![]LayoutNode {
        const asked = ask orelse return some[0..0];
        const context = self.source.?.context;
        const count = asked(context, document, some, some.len);
        if (count <= some.len) return some[0..count];
        const all = try self.allocator.alloc(LayoutNode, count);
        invariant.assert(asked(context, document, all.ptr, count) == count, @src());
        return all;
    }

    fn areSame(a: []const LayoutNode, b: []const LayoutNode) bool {
        return std.mem.eql(u64, std.mem.bytesAsSlice(u64, std.mem.sliceAsBytes(a)), std.mem.bytesAsSlice(u64, std.mem.sliceAsBytes(b)));
    }

    /// Where the boxes of `doc` are, whose painting order is known: made by the first question after one of them moved.
    fn placesOf(doc: *DocumentLayout, frame: fragments.Frame, allocator: Allocator) Allocator.Error!*HitMap {
        const tree = &doc.tree;
        if (tree.hit_map) |map| if (map.epoch == doc.places_epoch) return map;
        const map = tree.hit_map orelse new: {
            const own = try allocator.create(HitMap);
            own.* = .{};
            tree.hit_map = own;
            break :new own;
        };
        errdefer tree.forgetPlaces(allocator);
        try map.make(tree, tree.paint_order.?, doc.places_epoch, frame, allocator);
        return map;
    }

    pub fn hitTest(self: *Layout, document: LayoutNode, point: platform.Point, targets: platform.HitTargets, allocator: Allocator) platform.Error![]LayoutNode {
        const doc = self.ensure(document) orelse return allocator.alloc(LayoutNode, 0);
        // CSSOM View 5 step 1: a point outside the viewport hits nothing.
        if (point.x < 0 or point.y < 0 or point.x >= doc.frame.viewport.width or point.y >= doc.frame.viewport.height or doc.tree.root == box_tree.none)
            return allocator.alloc(LayoutNode, 0);
        self.bringOrder(document, &doc.tree) catch return error.OutOfMemory;
        var hits: std.ArrayList(LayoutNode) = .empty;
        defer hits.deinit(allocator);
        const src = self.sourceNow() orelse return allocator.alloc(LayoutNode, 0);
        const frame = self.frameOf(document, doc);
        const map = placesOf(doc, frame, self.allocator) catch return error.OutOfMemory;
        hit_test.hit(&doc.tree, .{ .source = src, .scratch = doc.scratch.allocator() }, map, point, targets, frame, allocator, &hits) catch return error.OutOfMemory;
        return hits.toOwnedSlice(allocator) catch error.OutOfMemory;
    }

    /// `doc`'s Frame for a read: its layout's, with the viewport's scroll
    /// position and the elements' - clamped again to this layout, as a layout
    /// that shrank the scrolling area moves the position back (Blink's
    /// PaintLayerScrollableArea::ClampScrollOffsetAfterOverflowChange).
    fn frameOf(self: *Layout, document: LayoutNode, doc: *DocumentLayout) callconv(hot) fragments.Frame {
        if (doc.moves.stale) forgetMoves(doc);
        var frame = doc.frame;
        // The clamp reads the scrolling area - the root's scrollable overflow,
        // a walk of its changed boxes after any write - so it runs at most once
        // per layout pass, not per read [ruling lazy635-36]: done per read, a
        // geometry read after each write paid a walk of the body's children
        // (style.geometry-read-text-3000 1.52x the instructions). A scroll at
        // the origin stays there under any clamp: it skips the read entirely.
        const elements = doc.positions.count() != 0;
        if ((doc.scroll.x != 0 or doc.scroll.y != 0 or elements) and doc.clamped_epoch != doc.epoch) self.clampAll(document, doc);
        frame.scroll = doc.scroll;
        if (elements and doc.positions.count() != 0) frame.positions = &doc.positions;
        if (doc.tree.isStuck() and (doc.stuck_at[0] != doc.epoch or doc.stuck_at[1] != doc.scrolls)) self.stick(doc, frame);
        return frame;
    }

    noinline fn forgetMoves(doc: *DocumentLayout) void {
        @branchHint(.cold);
        doc.moves.clear();
        doc.tree.outdateOverflow();
    }

    noinline fn stick(self: *Layout, doc: *DocumentLayout, frame: fragments.Frame) void {
        doc.stuck_at = .{ doc.epoch, doc.scrolls };
        sticky.stick(&doc.tree, frame, self.allocator) catch {};
        // (An anchor that sticks is seen where it sticks.)
        if (doc.tree.anchors.anchored.count() != 0) anchors.noteSight(&doc.tree, frame);
        // (Elsewhere what is at a point is asked as it sticks: hit_map.zig `Plane.stuck_by`.)
        if (doc.tree.has_turned) doc.tree.forgetPlaces(self.allocator);
    }

    /// Protocol 6.9 forceLayout: with what is scrolled within what there is now (`frameOf`).
    pub fn makeCurrent(self: *Layout, document: LayoutNode) void {
        if (self.ensure(document)) |doc| _ = self.frameOf(document, doc);
    }

    noinline fn clampAll(self: *Layout, document: LayoutNode, doc: *DocumentLayout) void {
        doc.clamped_epoch = doc.epoch;
        doc.scrolls += 1;
        // What was looked at stays where it is, as far as there is something to scroll.
        if (!doc.anchored) {
            doc.anchored = true;
            const Told = struct { layout: *Layout, document: LayoutNode };
            anchoring.follow(&doc.anchors, &doc.tree, doc.frame, document, &doc.positions, &doc.scroll, self.allocator, Told{ .layout = self, .document = document }, struct {
                fn moved(told: Told, node: LayoutNode, from: platform.Point) void {
                    told.layout.scrolledByLayout(told.document, node, from);
                }
            }.moved);
        } else doc.anchors.stayed();
        // (A page in a frame that is not displayed has no boxes and no room, and is where it was when the frame is displayed again, as in Chrome 160, Firefox 162 and
        // Safari 27.3.)
        const is_away = doc.tree.root == box_tree.none and doc.frame.viewport.width == 0 and doc.frame.viewport.height == 0;
        const page = if (is_away) doc.scroll else clampScroll(doc, doc.scroll);
        if (page.x != doc.scroll.x or page.y != doc.scroll.y) {
            const from = doc.scroll;
            doc.scroll = page;
            self.scrolledByLayout(document, document, from);
        }
        var i = doc.positions.count();
        while (i > 0) {
            i -= 1;
            const node: LayoutNode = .{ .id = doc.positions.keys()[i] };
            // One with no box that scrolls keeps its position until it has one, or
            // is no more.
            const index = doc.tree.of(node) orelse {
                const src = self.sourceNow() orelse continue;
                if (src.kind(src.context, node) == .none) doc.positions.swapRemoveAt(i);
                continue;
            };
            // (Nor is it known how far one scrolls whose contents nobody has laid out.)
            if (fragments.hasScrollPosition(&doc.tree, index) and !isUnread(&doc.tree, index)) self.clampOne(document, doc, i, index);
        }
    }

    /// Position `i` of `doc`, that of `index`'s box, within what there is to scroll.
    fn clampOne(self: *Layout, document: LayoutNode, doc: *DocumentLayout, i: usize, index: box_tree.Index) void {
        const node: LayoutNode = .{ .id = doc.positions.keys()[i] };
        const was = doc.positions.values()[i];
        self.measureText(doc, index);
        const now = scroll.clamped(&doc.tree, index, was);
        if (now.x == was.x and now.y == was.y) return;
        doc.scrolls += 1;
        if (now.x == 0 and now.y == 0) doc.positions.swapRemoveAt(i) else doc.positions.values()[i] = now;
        self.scrolledByLayout(document, node, was);
    }

    /// Crane fires the scroll events of a position that a layout moved, `from`
    /// where it was (LayoutSource.scrolled).
    fn scrolledByLayout(self: *Layout, document: LayoutNode, node: LayoutNode, from: platform.Point) void {
        if (self.documents.get(document.id)) |doc| self.tryAgain(doc);
        const src = self.sourceNow() orelse return;
        const tell = src.scrolled orelse return;
        tell(src.context, document, node, from);
    }

    /// Whether `node` has a box that is shown: one in contents that are skipped (`skippedBoxOf`) is not.
    pub fn isRendered(self: *Layout, document: LayoutNode, node: LayoutNode) bool {
        const doc = self.ensure(document) orelse return false;
        return !doc.tree.isSkipped(doc.tree.of(node) orelse return false);
    }
};

/// `point` clamped to `doc`'s viewport scrolling area (CSSOM View 1 "scroll
/// an element" steps 2-3): x within 0 and the scrolling area's width less the
/// viewport's - to the left where the page is right-to-left - y the same for
/// heights.
/// The scrolling area is the root element box's scrollable overflow, at
/// least the viewport (fragments.metrics' scroll_width and scroll_height,
/// what documentElement.scrollWidth and scrollHeight read); a document with
/// no box does not scroll.
fn clampScroll(doc: *DocumentLayout, point: platform.Point) platform.Point {
    if (doc.tree.root == box_tree.none) return .{};
    const scroll_width, const scroll_height = fragments.viewportScrollingArea(&doc.tree, doc.frame);
    const max_x = @max(0, scroll_width - doc.frame.viewport.width);
    const max_y = @max(0, scroll_height - doc.frame.viewport.height);
    // A right-to-left page's run from 0 to the left (CSSOM View 1).
    const from_right, const from_below = if (doc.tree.has_turned) fragments.beginsAtEnd(&doc.tree, doc.tree.root, .{}) else [2]bool{ fragments.scrollsTo(.left, &doc.tree, doc.tree.root), false };
    const min_x = if (from_right) 0 - max_x else 0;
    const min_y = if (from_below) 0 - max_y else 0;
    return .{ .x = std.math.clamp(point.x, min_x, min_x + max_x), .y = std.math.clamp(point.y, min_y, min_y + max_y) };
}

/// Build `doc`'s box tree from the source and lay it all out. `allocator`
/// is the Browser's general allocator; `verify_numbers`: ReadStyles.verify.
fn layOut(doc: *DocumentLayout, allocator: Allocator, src: *const platform.LayoutSource, document: LayoutNode, verify_numbers: bool) Allocator.Error!void {
    if (doc.tree.sheets) |its| its.begin();
    doc.tree.clear(allocator);
    doc.moves.source = src.*;
    doc.moves.allocator = allocator;
    doc.tree.moves = &doc.moves;
    const reader: source.Reader = .{ .source = src, .scratch = doc.scratch.allocator() };
    const viewport: platform.Size = if (doc.tree.sheets) |its| its.window() else reader.viewportSize(document);
    const quirks = reader.quirksMode(document);
    doc.frame = .{ .viewport = viewport, .quirks = quirks };
    doc.moves.viewport = viewport;
    var read: box_tree.ReadStyles = .{ .verify = verify_numbers };
    defer read.deinit(&doc.tree, allocator);
    var builder: box_tree.Builder = .{ .allocator = allocator, .reader = reader, .tree = &doc.tree, .quirks = quirks, .read = &read };
    try builder.build(document);
    reader.boxesMade(document);
    _ = try table_borders.resolveAll(&doc.tree, allocator, reader.scratch);
    doc.tree.passes +%= 1;
    doc.contexts.begin();
    var ctx: block.Context = .{ .tree = &doc.tree, .reader = reader, .allocator = allocator, .scratch = &doc.contexts, .viewport = viewport, .quirks = quirks };
    try block.layoutDocument(&ctx);
}

/// The 6.9 operations over a Browser's `Layout`, for an adapter to alias:
/// `layoutOf` finds the Browser's Layout in its per-Browser state.
pub fn Operations(comptime layoutOf: fn (*BrowserPlatform) *Layout) type {
    return struct {
        pub fn layoutBox(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?platform.BoxMetrics {
            return layoutOf(browser).layoutBox(document, node);
        }

        pub fn boxSize(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) callconv(hot) ?platform.BoxSize {
            return layoutOf(browser).boxSize(document, node);
        }

        pub fn currentLayout(browser: *BrowserPlatform, document: LayoutNode) u32 {
            return layoutOf(browser).currentNumber(document);
        }

        pub fn noteFallbacks(browser: *BrowserPlatform, document: LayoutNode) void {
            layoutOf(browser).noteFallbacks(document);
        }

        pub fn layoutStands(browser: *BrowserPlatform, document: LayoutNode, number: u32) bool {
            return layoutOf(browser).stands(document, number);
        }

        pub fn contentBox(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?platform.ContentBox {
            return layoutOf(browser).contentBox(document, node);
        }

        pub fn usedBox(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) ?platform.UsedBox {
            return layoutOf(browser).usedBox(document, node);
        }

        pub fn gridTracks(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, axis: platform.GridAxis, allocator: Allocator) platform.Error!?platform.GridTracks {
            return layoutOf(browser).gridTracks(document, node, axis, allocator);
        }

        pub fn clientRects(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, allocator: Allocator) platform.Error![]platform.Rect {
            return layoutOf(browser).clientRects(document, node, allocator);
        }

        pub fn mapRect(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, rect: platform.Rect, way: platform.BoxWay) ?platform.Rect {
            return layoutOf(browser).mapRect(document, node, rect, way);
        }

        pub fn stickyBoxes(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, scroller: LayoutNode, allocator: Allocator) platform.Error![]platform.StickyBox {
            return layoutOf(browser).stickyBoxes(document, node, scroller, allocator);
        }

        pub fn scrollPosition(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) platform.Point {
            return layoutOf(browser).scrollPosition(document, node);
        }

        pub fn lastScrollPosition(browser: *BrowserPlatform, document: LayoutNode) platform.Point {
            return if (layoutOf(browser).documents.get(document.id)) |doc| doc.scroll else .{};
        }

        pub fn setScrollPosition(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, point: platform.Point, behavior: platform.ScrollBehavior) void {
            layoutOf(browser).setScrollPosition(document, node, point, behavior);
        }

        pub fn scrollRange(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) platform.ScrollRange {
            return layoutOf(browser).scrollRange(document, node);
        }

        pub fn clipAround(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, within: LayoutNode) ?platform.Clip {
            return layoutOf(browser).clipAround(document, node, within);
        }

        pub fn textPlace(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, at: platform.TextAt) ?platform.TextPlace {
            return layoutOf(browser).textPlace(document, node, at);
        }

        pub fn textRects(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, first: usize, last: usize, allocator: Allocator) platform.Error![]platform.Rect {
            return layoutOf(browser).textRects(document, node, first, last, allocator);
        }

        pub fn textBoxes(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, allocator: Allocator) platform.Error![]platform.TextBox {
            return layoutOf(browser).textBoxes(document, node, allocator);
        }

        pub fn lineEnds(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) platform.LineEnds {
            return layoutOf(browser).lineEnds(document, node);
        }

        pub fn displayList(browser: *BrowserPlatform, document: LayoutNode, canvas: platform.Rect, to: *platform.display_list.Builder) platform.Error!bool {
            return layoutOf(browser).displayList(document, canvas, to);
        }

        pub fn elementList(browser: *BrowserPlatform, document: LayoutNode, element: LayoutNode, to: *platform.display_list.Builder) platform.Error!bool {
            return layoutOf(browser).elementList(document, element, to);
        }

        pub fn boxPieces(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) platform.BoxPieces {
            return layoutOf(browser).boxPieces(document, node);
        }

        pub fn paintPlaces(browser: *BrowserPlatform, document: LayoutNode, nodes: []const LayoutNode, places: []u32) bool {
            return layoutOf(browser).paintPlaces(document, nodes, places);
        }

        pub fn printList(browser: *BrowserPlatform, document: LayoutNode, sheet: platform.PrintSheet, to: *platform.display_list.Builder) platform.Error!platform.PrintedSheets {
            return layoutOf(browser).printList(document, sheet, to);
        }

        pub fn textMetrics(browser: *BrowserPlatform, family: platform.Str, generic: platform.LayoutGenericFamily, request: platform.FontRequest) ?platform.FontMetrics {
            layoutOf(browser).metrics_asked += 1;
            return text_metrics.metricsOf(family.slice(), generic, text_metrics.Cut.isBold(request.weight));
        }

        /// Of no document: nothing is laid out for it.
        pub fn measureText(browser: *BrowserPlatform, text_style: *const platform.LayoutStyle, text: []const u8, advances: []f64) ?platform.TextMeasure {
            _ = browser;
            return letters.measure(text_style, text, advances);
        }

        /// Of no document either, and of no layout's state: a worker asks it too.
        pub fn textInk(browser: *BrowserPlatform, text_style: *const platform.LayoutStyle, text: []const u8) ?platform.TextInk {
            _ = browser;
            return letters.ink(text_style, text);
        }

        /// Nor of any document, or a layout's state but the built-in fonts (text_writer.zig `Files`).
        pub fn textGlyphs(browser: *BrowserPlatform, font_file: @FieldType(platform.LayoutSource, "fontFile"), text_style: *const platform.LayoutStyle, text: []const u8, paint_of: platform.display_list.Paint, outline: f32, to: *platform.display_list.Builder) platform.Error!bool {
            const files = &layoutOf(browser).font_files;
            var arena = std.heap.ArenaAllocator.init(files.allocator);
            defer arena.deinit();
            var writer: text_writer.Writer = .{ .to = to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = files, .font_file = font_file };
            writer.oneLine(text_style, text, paint_of, outline) catch return error.OutOfMemory;
            return true;
        }

        pub fn withLetterWriter(browser: *BrowserPlatform, font_file: @FieldType(platform.LayoutSource, "fontFile"), to: *platform.display_list.Builder, context: *anyopaque, draw: *const fn (context: *anyopaque, writer: *const platform.LetterWriter) callconv(.c) bool) bool {
            const files = &layoutOf(browser).font_files;
            var arena = std.heap.ArenaAllocator.init(files.allocator);
            defer arena.deinit();
            var writer: text_writer.Writer = .{ .to = to, .scratch = arena.allocator(), .kept = arena.allocator(), .files = files, .font_file = font_file };
            return draw(context, &.{ .context = &writer, .write = &text_writer.Writer.writeLetters });
        }

        pub fn hitTest(browser: *BrowserPlatform, document: LayoutNode, point: platform.Point, targets: platform.HitTargets, allocator: Allocator) platform.Error![]LayoutNode {
            return layoutOf(browser).hitTest(document, point, targets, allocator);
        }

        pub fn isRendered(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode) bool {
            return layoutOf(browser).isRendered(document, node);
        }

        /// innerText needs no line geometry (geo-design 2.7): Crane's own
        /// rendered-text steps run on computed style.
        pub fn renderedText(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, allocator: Allocator) platform.Error!?[]u8 {
            _ = .{ browser, document, node, allocator };
            return null;
        }

        /// Kept for the next read, which lays out what it reaches.
        pub fn invalidateLayout(browser: *BrowserPlatform, document: LayoutNode, node: LayoutNode, reason: platform.InvalidationReason, child: LayoutNode) bool {
            return layoutOf(browser).invalidate(document, node, reason, child);
        }

        pub fn forceLayout(browser: *BrowserPlatform, document: LayoutNode) void {
            layoutOf(browser).makeCurrent(document);
        }

        pub fn setLayoutSource(browser: *BrowserPlatform, layout_source: platform.LayoutSource) void {
            layoutOf(browser).setSource(layout_source);
        }

        pub fn discardLayout(browser: *BrowserPlatform, document: LayoutNode) void {
            layoutOf(browser).discard(document);
        }

        pub fn releaseLayouts(browser: *BrowserPlatform, now: platform.Instant, rest_ns: u64) ?u64 {
            return layoutOf(browser).release(now.ns, rest_ns);
        }
    };
}

test {
    _ = text_metrics;
    _ = style;
    _ = replaced;
    _ = @import("inline.zig");
    _ = @import("layout_test.zig");
    _ = @import("incremental_test.zig");
    _ = @import("smallest_page.zig");
    _ = @import("depth_test.zig");
    _ = @import("scroll_test.zig");
    _ = @import("anchors_test.zig");
    _ = @import("anchoring_test.zig");
    _ = @import("moved_test.zig");
    _ = @import("corners.zig");
    _ = @import("corners_test.zig");
    _ = @import("clip_paths_test.zig");
    _ = @import("control_text_test.zig");
    _ = letters;
    _ = @import("few.zig");
    _ = @import("node_table.zig");
    _ = @import("page_text.zig");
    _ = @import("page_text_test.zig");
    _ = @import("paint_test.zig");
    _ = @import("inv1_pass_hooks_test.zig");
    _ = @import("lazy635_oom_pass_test.zig");
    _ = @import("flex_test.zig");
    _ = @import("table_test.zig");
    _ = @import("grid_test.zig");
    _ = @import("column_rows_test.zig");
    _ = @import("columns_test.zig");
    _ = @import("sheets_test.zig");
    _ = @import("list_box_test.zig");
    _ = @import("scratch_arena_test.zig");
    _ = @import("frames.zig");
    _ = @import("foreign.zig");
    _ = @import("ratio_test.zig");
    _ = @import("math_test.zig");
    _ = @import("math_parts.zig");
    _ = @import("operators.zig");
    _ = @import("math_letters.zig");
    _ = @import("justify_test.zig");
    _ = @import("turn.zig");
    _ = @import("alternative_test.zig");
    _ = @import("turned_test.zig");
    _ = @import("pictures_test.zig");
    _ = @import("floats_test.zig");
    _ = @import("text_box_test.zig");
    _ = @import("text_box_pages_test.zig");
    _ = @import("heights_test.zig");
    _ = @import("breaks_test.zig");
    _ = @import("segment_breaks.zig");
    _ = @import("first_letter.zig");
    _ = @import("first_letter_test.zig");
    _ = @import("first_line_test.zig");
    _ = @import("machine_fonts.zig");
    _ = @import("syllabic.zig");
    _ = @import("fractions.zig");
    _ = @import("trims.zig");
    _ = @import("conjuncts.zig");
    _ = @import("unspaced.zig");
}
