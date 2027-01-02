//! A LayoutSource over an in-memory tree, for html_layout's own tests: the
//! layout algorithms pinned per case, with no browser and no Crane.

const std = @import("std");
const invariant = @import("invariant");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const style_mod = @import("style.zig");

const LayoutNode = platform.LayoutNode;
const LayoutStyle = platform.LayoutStyle;
const Allocator = std.mem.Allocator;

pub const Node = struct {
    kind: platform.LayoutNodeKind,
    /// The flat-tree parent's id; 0 for the document and a removed node.
    parent: u64 = 0,
    name: []const u8 = "",
    namespace: platform.LayoutNamespace = .html,
    text: []const u8 = "",
    style: LayoutStyle = .{},
    has_style: bool = true,
    children: std.ArrayList(u64) = .empty,
    attributes: std.ArrayList(struct { []const u8, []const u8 }) = .empty,
    natural: platform.NaturalSize = .{},
    /// Of its ::first-letter (LayoutSource.letterStyle), whose node is `letter_node` with the element's id.
    letter: ?*const LayoutStyle = null,
    /// Of its ::first-line (LayoutSource.onFirstLine).
    line: ?*const LayoutStyle = null,
    /// Freed (`free`): its id names nothing, as a LayoutNode kept past its
    /// node's end does in Crane.
    freed: bool = false,
    /// What `style` last answered of it - its style, and an element's
    /// pseudo-element children's styles and text - as a fingerprint
    /// (`fingerprint`): what `styleChanged` compares (GitHub #637); null
    /// before the first answer.
    answered: ?u64 = null,
    /// The style `TestTree.resolves` was last told of, as a fingerprint.
    resolved: ?u64 = null,
    /// The layout said that it reads the node's children, or its text, again
    /// anyway (protocol 6.9 invalidateLayout), and it has not since: as Crane,
    /// the test tells it of no other change there (`Fixture.tell`).
    marked: bool = false,
    /// The incremental layout has had its style once, so it may have boxes: one
    /// that nobody ever asked for has none, and in no document it is told of
    /// nothing (`Fixture.tell`; NodeBase.ChildFacts.styled in Crane).
    styled: bool = false,
    /// It inherited other values while it was in no document, where nobody is told of that: who puts it into one says so then,
    /// wherever it is by that time (incremental_test.zig `insertedStyle`).
    inherited_outside: bool = false,
    /// Its width is so many percent of the content box of the size container
    /// (LayoutStyle.size_container) that it is in, as the layout said last.
    of_container: ?f64 = null,
    /// How often `style` answered one that has another width than before.
    widths_given: u32 = 0,
    width_given: ?f64 = null,
    /// What moves its box where it is seen (LayoutSource.transform), of a style that says so.
    moves: platform.BoxTransforms = .{},
    /// ... or half a turn about its middle, however large it is.
    half_turn: bool = false,
    /// ... and that from the middle of the box that contains it, as `offset-path: circle()` has it.
    on_path: bool = false,
    /// How many values of it changed that a layout reads and that are the same to it here (`list-style` of what is no list item): `styleChanged` says that
    /// something did.
    other_values: u32 = 0,
    /// Its round corners (LayoutSource.corners), whatever its style.
    corners: ?platform.BoxCorners = null,
    /// What its clip path leaves (LayoutSource.clipPathAt), of a style that has one, from the corner of its border box.
    clip: platform.Rect = .{},
    /// What it says of its layout as an element of MathML (LayoutSource.math).
    math: platform.LayoutMath = .{},
    /// It is a foreignObject where it is in a drawing (`TestTree.isForeign`), and nothing out of one. Null: a `g` there.
    foreign: ?struct { width: f64, height: f64, in_percent: bool = false, matrix: @FieldType(platform.ForeignBox, "matrix") } = null,

    fn isSvg(self: *const Node) bool {
        return self.namespace == .svg and std.mem.eql(u8, self.name, "svg");
    }

    fn isBreak(self: *const Node) bool {
        return self.namespace == .html and (std.mem.eql(u8, self.name, "br") or std.mem.eql(u8, self.name, "wbr"));
    }
};

/// Node 1 is the document; ids are indexes + 1.
pub const TestTree = struct {
    /// How far down the stack was when a layout read a text (`textOf`): what the
    /// tests of a deep page ask (depth_test.zig).
    lowest_frame: usize = std.math.maxInt(usize),
    allocator: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    viewport: platform.Size = .{ .width = 800, .height = 600 },
    quirks: platform.QuirksMode = .no_quirks,
    revision_value: u64 = 1,
    /// LayoutRevision.document: what lays the whole document out.
    document_revision: u64 = 1,
    /// Told of a node whose style is asked for the first time since it
    /// changed: Crane resolves it there, and reports that its children
    /// inherit another style (`.inherited`), in the middle of a pass. None:
    /// the source reports nothing by itself.
    resolves: ?struct { context: *anyopaque, tell: *const fn (context: *anyopaque, node: LayoutNode) void } = null,
    /// How often the source answered a style, a text, a flat-tree parent, and a list
    /// of children.
    styles_read: u64 = 0,
    texts_read: u64 = 0,
    parents_asked: u64 = 0,
    lists_read: u64 = 0,
    /// Whether the source has a number for each style of a pass, as Crane's
    /// has (LayoutSource.styleNumber); set before the layout is given it.
    numbers: bool = false,
    /// The styles the open pass gave one, by what each hashes to.
    numbered: std.ArrayList(u64) = .empty,
    in_pass: bool = false,
    /// A read ends no mark (`Node.marked`): that of the whole layout that an
    /// incremental one is compared with, which Crane's page never makes.
    keeps_marks: bool = false,
    /// How often a layout moved a scroll position (LayoutSource.scrolled).
    scrolled_by_layout: u64 = 0,
    /// What it says of a scroll container (LayoutSource.anchorHints), and how often it was asked.
    hints: platform.AnchorHints = .{},
    hints_asked: u64 = 0,
    /// The elements in the top layer, the lowest first (LayoutSource.topLayer).
    top_layer: std.ArrayList(u64) = .empty,
    /// Those that something is animated on that makes a stacking context (LayoutSource.animatedLayers).
    animated: std.ArrayList(u64) = .empty,
    /// How large the size containers are, as the layout said last
    /// (LayoutSource.containerSized), and how often it said so.
    told: std.AutoArrayHashMapUnmanaged(u64, platform.Size) = .empty,
    times_told: u64 = 0,
    /// The nodes whose style a pass asked for while it had not said yet how large
    /// the container is that decides it: they have none until it does
    /// (LayoutSource.containerSized), and are reported then.
    waiting: std.ArrayList(u64) = .empty,
    /// How often that was.
    asked_early: u64 = 0,
    /// Where the source reports what it finds changed by itself: a style that a
    /// container's new size decides, and that the pseudo-elements of a container
    /// may be others.
    reports: ?struct { context: *anyopaque, tell: *const fn (context: *anyopaque, node: LayoutNode, reason: platform.InvalidationReason) void } = null,
    /// The next pass has to begin again (LayoutSource.passEnds).
    outdated: bool = false,
    /// A style that has a container whose size was not said waits for none: the
    /// pass has nothing else to read (LayoutSource.passEnds), or it is not the
    /// layout that says.
    all_told: bool = false,
    /// What a select's text was made in last (`labelsOf`).
    labels: std.ArrayList(u8) = .empty,
    /// What was shown for a text last, and where in it each byte's letter is (`shownTextOf`).
    shown: std.ArrayList(u8) = .empty,
    /// The block whose first line is asked of (`onFirstLine`).
    line_of: ?[2]u64 = null,
    starts: std.ArrayList(u32) = .empty,
    /// How often a transform was asked for (LayoutSource.transform), and the corners
    /// of a box (LayoutSource.corners).
    transforms_asked: u64 = 0,
    /// Every other element is on a path in its container, whatever its own node says (`Node.on_path`).
    paths: bool = false,
    /// And how large the box was that it was asked for last.
    transform_size: platform.Size = .{},
    corners_asked: u64 = 0,
    /// How often a clip path was (LayoutSource.clipPathAt), and what it was told the
    /// last time.
    clips_asked: u64 = 0,
    clip_boxes: platform.ClipBoxes = undefined,
    /// Whether the source says what is in the foreignObjects of a drawing
    /// (LayoutSource.foreignObjects): set before the layout is given it.
    draws: bool = false,
    /// What the source does before it says what moves a box, how round its corners are, what its clip path
    /// leaves or which foreignObjects a drawing has: Crane's reads a style, which may want the layout itself.
    answers: ?struct { context: *anyopaque, reads: *const fn (context: *anyopaque) void } = null,

    pub const document: LayoutNode = .{ .id = 1 };

    pub fn init(allocator: Allocator) !TestTree {
        var tree: TestTree = .{ .allocator = allocator };
        try tree.nodes.append(allocator, .{ .kind = .document, .has_style = false });
        return tree;
    }

    pub fn deinit(self: *TestTree) void {
        for (self.nodes.items) |*node| {
            node.children.deinit(self.allocator);
            node.attributes.deinit(self.allocator);
        }
        self.nodes.deinit(self.allocator);
        self.numbered.deinit(self.allocator);
        self.top_layer.deinit(self.allocator);
        self.animated.deinit(self.allocator);
        self.told.deinit(self.allocator);
        self.waiting.deinit(self.allocator);
        self.labels.deinit(self.allocator);
        self.shown.deinit(self.allocator);
        self.starts.deinit(self.allocator);
    }

    pub fn add(self: *TestTree, parent: u64, node: Node) !u64 {
        var added = node;
        added.parent = parent;
        try self.nodes.append(self.allocator, added);
        const id: u64 = self.nodes.items.len;
        try self.nodes.items[parent - 1].children.append(self.allocator, id);
        return id;
    }

    /// Move `node` (not in a tree) under `parent`, before `before` (a child
    /// of `parent`; 0: last).
    pub fn insertBefore(self: *TestTree, parent: u64, node: u64, before: u64) !void {
        const list = &self.nodes.items[parent - 1].children;
        const position = if (before == 0) list.items.len else std.mem.indexOfScalar(u64, list.items, before).?;
        try list.insert(self.allocator, position, node);
        self.nodes.items[node - 1].parent = parent;
    }

    /// Take `node` out of its parent's children (its subtree goes with it).
    pub fn remove(self: *TestTree, node: u64) void {
        const parent = self.nodes.items[node - 1].parent;
        if (parent == 0) return;
        const list = &self.nodes.items[parent - 1].children;
        const position = std.mem.indexOfScalar(u64, list.items, node).?;
        _ = list.orderedRemove(position);
        self.nodes.items[node - 1].parent = 0;
    }

    /// Free `node` and its subtree (out of every tree: `remove` first): their
    /// ids name nothing from here on - a report read lazily may name a node
    /// freed since (protocol 6.9 `.removed`).
    pub fn free(self: *TestTree, node: u64) void {
        const n = &self.nodes.items[node - 1];
        n.freed = true;
        for (n.children.items) |child| self.free(child);
    }

    /// A node made out of any tree, to insert later (insertBefore).
    pub fn create(self: *TestTree, node: Node) !u64 {
        try self.nodes.append(self.allocator, node);
        return self.nodes.items.len;
    }

    /// An HTML element under `parent` with `style`.
    pub fn element(self: *TestTree, parent: u64, name: []const u8, style: LayoutStyle) !u64 {
        return self.add(parent, .{ .kind = .element, .name = name, .style = style });
    }

    pub fn text(self: *TestTree, parent: u64, data: []const u8) !u64 {
        return self.add(parent, .{ .kind = .text, .text = data, .has_style = false });
    }

    pub fn pseudo(self: *TestTree, parent: u64, kind: platform.LayoutNodeKind, content: []const u8, style: LayoutStyle) !u64 {
        return self.add(parent, .{ .kind = kind, .text = content, .style = style });
    }

    pub fn setAttribute(self: *TestTree, node: u64, name: []const u8, value: []const u8) !void {
        const attributes = &self.nodes.items[node - 1].attributes;
        for (attributes.items) |*attribute| if (std.mem.eql(u8, attribute[0], name)) {
            attribute[1] = value;
            return;
        };
        try attributes.append(self.allocator, .{ name, value });
    }

    /// The value of an attribute of `node`; null where it has none of that name.
    pub fn attributeValue(self: *TestTree, node: u64, name: []const u8) ?[]const u8 {
        for (self.nodes.items[node - 1].attributes.items) |attribute| if (std.mem.eql(u8, attribute[0], name)) return attribute[1];
        return null;
    }

    pub fn setNatural(self: *TestTree, node: u64, natural: platform.NaturalSize) void {
        self.nodes.items[node - 1].natural = natural;
    }

    /// The node itself, to change it between layouts (then `touch`).
    /// Whether `node` is in the document's tree.
    pub fn isIn(self: *TestTree, node: u64) bool {
        var up = node;
        while (up != 0) : (up = self.at(up).parent) if (up == document.id) return true;
        return false;
    }

    pub fn at(self: *TestTree, node: u64) *Node {
        return &self.nodes.items[node - 1];
    }

    /// Move the revision's tree part, as a DOM mutation does: the next 6.9
    /// call lays out again - what the reports since name, or the whole
    /// document when nothing was reported.
    pub fn touch(self: *TestTree) void {
        self.revision_value += 1;
    }

    /// Move the revision's document part, as a style sheet or the viewport
    /// does: the next 6.9 call lays out the whole document.
    pub fn touchDocument(self: *TestTree) void {
        self.document_revision += 1;
    }

    pub fn source(self: *TestTree) platform.LayoutSource {
        return .{
            .context = self,
            .children = childrenOf,
            .kind = kindOf,
            .text = textOf,
            .name = nameOf,
            .attribute = attributeOf,
            .style = styleOf,
            .naturalSize = naturalOf,
            .viewportSize = viewportOf,
            .quirksMode = quirksOf,
            .revision = revisionOf,
            .parent = parentOf,
            .beginPass = if (self.numbers) beginPass else null,
            .endPass = if (self.numbers) endPass else null,
            .styleChanged = styleChangedOf,
            .styleNumber = if (self.numbers) styleNumberOf else null,
            .scrolled = scrolledOf,
            .anchorHints = hintsOf,
            .anchorGone = goneOf,
            .heldBack = heldBackOf,
            .topLayer = topLayerOf,
            .animatedLayers = animatedOf,
            .transform = transformOf,
            .corners = cornersOf,
            .clipPathAt = clipPathAt,
            .foreignObjects = if (self.draws) foreignObjects else null,
            .containerSized = containerSizedOf,
            .passEnds = passEndsOf,
            .shownText = shownTextOf,
            .isIdeographic = isIdeographicOf,
            .hanOf = hanOfNode,
            .letterStyle = letterStyleOf,
            .onFirstLine = onFirstLine,
            .math = mathOf,
        };
    }

    /// By the `lang` of the nearest element around it that has one.
    fn isIdeographicOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) bool {
        const han = hanOfNode(context, node);
        return han != .unsaid and han != .korean;
    }

    fn hanOfNode(context: ?*anyopaque, node: LayoutNode) callconv(.c) platform.LayoutHan {
        const self = of(context);
        var around = node;
        while (self.nodeOf(around) != null) : (around = parentOf(context, around)) return .of(self.attributeValue(around.id, "lang") orelse continue);
        return .unsaid;
    }

    fn onFirstLine(context: ?*anyopaque, holder: LayoutNode, blocks: ?[*]const LayoutNode, count: u32) callconv(.c) void {
        of(context).line_of = if (count == 0) null else .{ holder.id, blocks.?[count - 1].id };
    }

    /// The style of `n`, which is `style` anywhere else, on the line that is asked of: what it has from the block there is the ::first-line's.
    fn onLine(self: *TestTree, n: *const Node, style: LayoutStyle) LayoutStyle {
        const holder, const whose = self.line_of orelse return style;
        const its = self.at(whose);
        // (One that a test says nothing of has larger letters.)
        var larger = its.style;
        larger.font_size *= 1.5;
        const line = its.line orelse if (its.style.has_first_line) &larger else return style;
        const here = box_tree.anonymousStyle(&style);
        const around = box_tree.anonymousStyle(&self.at(holder).style);
        const before = box_tree.anonymousStyle(&its.style);
        const there = box_tree.anonymousStyle(line);
        var out = style;
        inline for (@typeInfo(LayoutStyle).@"struct".field_names) |field| {
            const is_said = !std.meta.eql(@field(before, field), @field(there, field));
            if (is_said and (n == self.at(holder) or std.meta.eql(@field(here, field), @field(around, field)))) @field(out, field) = @field(there, field);
        }
        return out;
    }

    pub const letter_node: u64 = 1 << 40;

    fn letterStyleOf(context: ?*anyopaque, of_block: LayoutNode, _: LayoutNode, out: *LayoutStyle) callconv(.c) LayoutNode {
        const n = of(context).nodeOf(of_block) orelse return .none;
        out.* = if (n.letter) |own| own.* else if (n.style.first_letter != .as_it_is) box_tree.anonymousStyle(&n.style) else return .none;
        if (n.letter == null) {
            out.font_size *= 2;
            // (What the style of the block says of it is its letter's here, for `initial-letter` is none of the block's.)
            out.initial_size = n.style.initial_size;
            out.initial_sink = n.style.initial_sink;
        }
        return .{ .id = of_block.id | letter_node };
    }

    fn heldBackOf(context: ?*anyopaque, node: LayoutNode, all: bool) callconv(.c) bool {
        const self = of(context);
        const n = self.nodeOf(node) orelse return false;
        return n.marked or all and self.marksIn(n);
    }

    fn isSelect(n: *const Node) bool {
        return n.kind == .element and std.mem.eql(u8, n.name, "select");
    }

    /// Whether something in `n` has a mark.
    fn marksIn(self: *TestTree, n: *const Node) bool {
        for (n.children.items) |child| {
            const in = self.nodeOf(.{ .id = child }) orelse continue;
            if (in.marked or self.marksIn(in)) return true;
        }
        return false;
    }

    /// The layout read what is in `n`, for one box.
    fn unmark(self: *TestTree, n: *Node) void {
        n.marked = false;
        for (n.children.items) |child| if (self.nodeOf(.{ .id = child })) |in| self.unmark(in);
    }

    fn passEndsOf(context: ?*anyopaque, _: LayoutNode) callconv(.c) platform.LayoutRest {
        const self = of(context);
        defer self.outdated = false;
        if (self.outdated) return .whole;
        if (self.waiting.items.len == 0) return .nothing;
        self.all_told = true;
        self.reportWaiting();
        return .reported;
    }

    fn reportWaiting(self: *TestTree) void {
        const waiting = self.allocator.dupe(u64, self.waiting.items) catch @panic("out of memory");
        defer self.allocator.free(waiting);
        self.waiting.clearRetainingCapacity();
        for (waiting) |id| if (self.nodeOf(.{ .id = id })) |n| self.reportStyle(id, n);
    }

    /// Each style in `node` that its size decides is reported, as Crane's style
    /// engine reports those that it makes stale, and those that waited for it.
    fn containerSizedOf(context: ?*anyopaque, _: LayoutNode, node: LayoutNode, has_box: bool, width: f64, height: f64) callconv(.c) void {
        const self = of(context);
        self.times_told += 1;
        if (!has_box) {
            _ = self.told.swapRemove(node.id);
        } else self.told.put(self.allocator, node.id, .{ .width = width, .height = height }) catch @panic("out of memory");
        if (self.nodeOf(node) != null) self.reportReaders(node.id, node.id);
        self.reportWaiting();
    }

    fn reportReaders(self: *TestTree, in: u64, of_node: u64) void {
        for (self.at(in).children.items) |child| {
            const n = self.nodeOf(.{ .id = child }) orelse continue;
            if (n.of_container != null and self.containerOf(n) == of_node) self.reportStyle(child, n);
            self.reportReaders(child, of_node);
        }
    }

    /// `n` may have another style: a pseudo-element's is told as its element's, or
    /// as one of what is in the element where that is a container.
    fn reportStyle(self: *TestTree, id: u64, n: *const Node) void {
        const to = self.reports orelse return;
        if (n.kind == .element) return to.tell(to.context, .{ .id = id }, .style);
        const owner = self.nodeOf(.{ .id = n.parent }) orelse return;
        to.tell(to.context, .{ .id = n.parent }, if (self.isContainer(owner)) .inherited else .style);
    }

    /// The nearest element around `n` that is a size container; null when there
    /// is none.
    fn containerOf(self: *TestTree, n: *const Node) ?u64 {
        var up = n.parent;
        while (up != 0) : (up = self.at(up).parent) if (self.isContainer(self.at(up))) return up;
        return null;
    }

    /// The size that decides the width of `n` was not said yet.
    fn isEarly(self: *TestTree, n: *const Node) bool {
        if (n.of_container == null or self.all_told) return false;
        return !self.told.contains(self.containerOf(n) orelse return false);
    }

    /// `node` waits for it.
    fn waits(self: *TestTree, node: LayoutNode, n: *const Node) bool {
        if (!self.isEarly(n)) return false;
        self.asked_early += 1;
        self.waiting.append(self.allocator, node.id) catch @panic("out of memory");
        return true;
    }

    /// The style of `n` as it is now.
    fn valueOf(self: *TestTree, n: *const Node) LayoutStyle {
        var out = self.ownValueOf(n);
        if (n.isBreak()) out.size_container = false;
        if (isListBox(n)) asListBox(&out);
        // (Nor is one of these in one space with what is in it: CSS Transforms 2 4.1, the "grouping property values", and the clips, as Crane's source has them.)
        if (out.overflow_x != .visible or out.overflow_y != .visible or out.paint_containment or out.clip_path or out.blends) out.preserves_3d = false;
        // As Crane's source has the box of a foreignObject.
        if (!self.isForeign(n)) return out;
        if (out.display.box != .none) out.display = .{ .outer = .block };
        out.position = .static;
        out.float = .none;
        out.holds = .any;
        out.stacks = true;
        out.transformed = true;
        out.preserves_3d = false;
        out.hides_back = false;
        out.clip_path = false;
        out.size_container = false;
        return out;
    }

    /// Whether `n` is a select that shows its options in rows.
    fn isListBox(n: *const Node) bool {
        if (!isSelect(n)) return false;
        var is_of_many = false;
        var rows: u32 = 0;
        for (n.attributes.items) |attribute| {
            if (std.mem.eql(u8, attribute[0], "multiple")) is_of_many = true;
            if (std.mem.eql(u8, attribute[0], "size")) rows = std.fmt.parseInt(u32, attribute[1], 10) catch 0;
        }
        return rows > 1 or rows == 0 and is_of_many;
    }

    /// As Crane's source has the box of one (dom.layout_source `asListBox`).
    fn asListBox(out: *LayoutStyle) void {
        const display = &out.display;
        if (display.box == .none or display.box == .contents) return;
        const on_a_line = display.box == .internal or display.outer == .inline_;
        display.* = .{ .outer = if (on_a_line) .inline_ else .block, .inner = .flow_root, .was_inline = display.was_inline };
        if (out.overflow_x == .visible and out.overflow_y == .visible) {
            // (Its rows are along its own blocks: html.css, `overflow-block`.)
            const goes_down = @import("turn.zig").Turn.of(out.writing_mode).crosses;
            out.overflow_x = if (goes_down) .scroll else .hidden;
            out.overflow_y = if (goes_down) .hidden else .scroll;
        }
        out.column_count = 0;
        out.column_width = std.math.nan(f64);
        out.column_height = std.math.nan(f64);
        out.line_clamp = 0;
    }

    fn ownValueOf(self: *TestTree, n: *const Node) LayoutStyle {
        var out = n.style;
        const percent = n.of_container orelse return out;
        const size = self.told.get(self.containerOf(n) orelse return out) orelse return out;
        out.width = platform.LayoutLength.fixed(size.width * percent / 100);
        return out;
    }

    fn topLayerOf(context: ?*anyopaque, _: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
        return give(of(context).top_layer.items, out[0..capacity]);
    }

    fn animatedOf(context: ?*anyopaque, _: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
        return give(of(context).animated.items, out[0..capacity]);
    }

    fn give(list: []const u64, out: []LayoutNode) u32 {
        const some = @min(list.len, out.len);
        for (list[0..some], out[0..some]) |id, *node| node.* = .{ .id = id };
        return @intCast(list.len);
    }

    fn readsFirst(self: *TestTree) void {
        const answers = self.answers orelse return;
        answers.reads(answers.context);
    }

    fn transformOf(context: ?*anyopaque, node: LayoutNode, box: *const platform.TransformBox, out: *platform.BoxTransforms) callconv(.c) bool {
        const self = of(context);
        self.transforms_asked += 1;
        self.readsFirst();
        self.transform_size = .{ .width = box.width, .height = box.height };
        const n = self.nodeOf(node) orelse return false;
        out.* = if (n.half_turn) .{ .own = .{ -1, 0, 0, 0, 0, -1, 0, 0, 0, 0, 1, 0, box.width, box.height, 0, 1 } } else n.moves;
        if (n.on_path or self.paths and node.id % 2 == 0) {
            out.own[12] += box.holder_content.x + box.holder_content.width / 2;
            out.own[13] += box.holder_content.y + box.holder_content.height / 2;
            out.of_holder = true;
        }
        return true;
    }

    fn cornersOf(context: ?*anyopaque, node: LayoutNode, _: f64, _: f64, out: *platform.BoxCorners) callconv(.c) bool {
        const self = of(context);
        self.corners_asked += 1;
        self.readsFirst();
        out.* = (self.nodeOf(node) orelse return false).corners orelse return false;
        return true;
    }

    fn clipPathAt(context: ?*anyopaque, node: LayoutNode, boxes: *const platform.ClipBoxes, x: f64, y: f64) callconv(.c) platform.ClipPathAt {
        const self = of(context);
        self.clips_asked += 1;
        self.readsFirst();
        self.clip_boxes = boxes.*;
        const left = (self.nodeOf(node) orelse return .shown).clip;
        return if (x >= left.x and x < left.x + left.width and y >= left.y and y < left.y + left.height) .shown else .cut_off;
    }

    fn foreignObjects(context: ?*anyopaque, svg: LayoutNode, size: platform.Size, out: [*]platform.ForeignBox, capacity: u32) callconv(.c) u32 {
        const self = of(context);
        const n = self.nodeOf(svg) orelse return 0;
        if (n.kind == .document) return 1;
        self.readsFirst();
        // No drawing any more (`isInDrawing`), though its box may still be there: the report that says so is read by a later round.
        if (n.style.display.box == .contents) return 0;
        var count: u32 = 0;
        self.foreignIn(n, size, out[0..capacity], &count);
        return count;
    }

    fn foreignIn(self: *TestTree, n: *Node, size: platform.Size, out: []platform.ForeignBox, count: *u32) void {
        if (!self.keeps_marks) n.marked = false;
        for (n.children.items) |id| {
            const child = self.nodeOf(.{ .id = id }) orelse continue;
            if (child.kind != .element) continue;
            // The layout hears of what it was told of.
            if (!self.keeps_marks) child.styled = true;
            if (child.style.display.box == .none) continue;
            const its = child.foreign orelse {
                self.foreignIn(child, size, out, count);
                continue;
            };
            if (child.style.display.box == .contents) continue;
            const scale: [2]f64 = if (its.in_percent) .{ size.width / 100, size.height / 100 } else .{ 1, 1 };
            if (count.* < out.len) out[count.*] = .{ .node = .{ .id = id }, .width = its.width * scale[0], .height = its.height * scale[1], .matrix = its.matrix };
            count.* += 1;
        }
    }

    /// Whether `n` is a foreignObject of a drawing.
    fn isForeign(self: *TestTree, n: *const Node) bool {
        return n.foreign != null and self.isInDrawing(n);
    }

    /// Whether `n` is a size container: nothing in a drawing is one, nor is a line break.
    fn isContainer(self: *TestTree, n: *const Node) bool {
        return n.kind == .element and n.style.size_container and !n.isBreak() and !self.isInDrawing(n);
    }

    /// Whether `n` is an element of a drawing: no foreignObject is between it and the
    /// svg element, which has a box. (One with `display: contents` draws nothing: what is
    /// in it is in the level that the element is in, and nothing says that it went from
    /// there to another element of that level.)
    fn isInDrawing(self: *TestTree, n: *const Node) bool {
        if (!self.draws) return false;
        var up = n.parent;
        while (up != 0) {
            const around = self.at(up);
            if (around.isSvg() and around.style.display.box != .contents) return true;
            if (around.foreign != null) return false;
            up = around.parent;
        }
        return false;
    }

    fn hintsOf(context: ?*anyopaque, _: LayoutNode, _: platform.Size, out: *platform.AnchorHints) callconv(.c) void {
        out.* = of(context).hints;
        of(context).hints_asked += 1;
    }

    fn goneOf(context: ?*anyopaque, container: LayoutNode, anchor: LayoutNode) callconv(.c) LayoutNode {
        const self = of(context);
        var gone: LayoutNode = .none;
        var node = anchor;
        while (node.id != container.id) {
            const n = self.nodeOf(node) orelse return node;
            if (n.kind == .element and self.valueOf(n).display.box == .none) gone = node;
            if (n.parent == 0) return node;
            node = .{ .id = n.parent };
        }
        return gone;
    }

    fn scrolledOf(context: ?*anyopaque, _: LayoutNode, _: LayoutNode, _: platform.Point) callconv(.c) void {
        of(context).scrolled_by_layout += 1;
    }

    fn of(context: ?*anyopaque) *TestTree {
        return @ptrCast(@alignCast(context.?));
    }

    fn nodeOf(self: *TestTree, node: LayoutNode) ?*Node {
        if (node.id == 0 or node.id > self.nodes.items.len) return null;
        const n = &self.nodes.items[node.id - 1];
        if (n.freed) return null;
        return n;
    }

    fn childrenOf(context: ?*anyopaque, node: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
        const self = of(context);
        self.lists_read += 1;
        const n = self.nodeOf(node) orelse return 0;
        if (!self.keeps_marks) n.marked = false;
        // A ::marker is a list item's, which has a box: Crane lists none of an element without one.
        const has_no_marker = n.kind == .element and self.valueOf(n).display.box == .contents;
        var count: u32 = 0;
        for (n.children.items) |child| {
            if (has_no_marker and kindOf(self, .{ .id = child }) == .marker) continue;
            if (count < capacity) out[count] = .{ .id = child };
            count += 1;
        }
        return count;
    }

    fn kindOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) platform.LayoutNodeKind {
        const n = of(context).nodeOf(node) orelse return .none;
        return n.kind;
    }

    fn textOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) platform.Str {
        const self = of(context);
        self.texts_read += 1;
        self.lowest_frame = @min(self.lowest_frame, @frameAddress());
        const n = self.nodeOf(node) orelse return .empty;
        if (!self.keeps_marks and n.kind == .text) n.marked = false;
        if (isSelect(n)) {
            if (!self.keeps_marks) self.unmark(n);
            return platform.Str.from(self.labelsOf(node.id));
        }
        // An option's label: its attribute's (`text`), or the texts in it.
        if (n.kind == .element and std.mem.eql(u8, n.name, "option")) {
            if (!self.keeps_marks) self.unmark(n);
            if (n.text.len != 0) return platform.Str.from(n.text);
            self.labels.clearRetainingCapacity();
            self.textsIn(node.id);
            return platform.Str.from(self.labels.items);
        }
        return platform.Str.from(n.text);
    }

    /// What a text shows here: the letters of ASCII in their other case, and three that say how long such a letter may be. In capitals an "\u{E9}",
    /// of two bytes, is "EE'", and an "\u{4E00}", of three, is "1"; in small letters the first of them is not shown at all.
    fn shownTextOf(context: ?*anyopaque, node: LayoutNode, by: LayoutNode) callconv(.c) platform.LayoutShownText {
        const self = of(context);
        const own = textOf(context, node);
        const n = self.nodeOf(node) orelse return .{};
        const styled = if (n.kind == .text) self.nodeOf(.{ .id = n.parent }) orelse return .{ .text = own, .shown = own } else n;
        const of_letter = if (by.id & letter_node == 0) null else if (self.nodeOf(.{ .id = by.id & ~letter_node })) |its| its.letter else null;
        const how = self.onLine(styled, (of_letter orelse &styled.style).*).text_transform;
        if (how == .none or how == .other) return .{ .text = own, .shown = own };
        const letters = own.slice();
        self.shown.clearRetainingCapacity();
        self.starts.clearRetainingCapacity();
        self.shown.ensureTotalCapacity(self.allocator, 3 * letters.len) catch @panic("out of memory");
        self.starts.ensureTotalCapacity(self.allocator, letters.len + 1) catch @panic("out of memory");
        var offset: usize = 0;
        while (offset < letters.len) {
            const length = std.unicode.utf8ByteSequenceLength(letters[offset]) catch |err| invariant.unexpected(err, @src());
            const letter = letters[offset..][0..length];
            self.starts.appendNTimesAssumeCapacity(@intCast(self.shown.items.len), length);
            const first = offset == 0 or letters[offset - 1] == ' ' or letters[offset - 1] == '\n';
            // (A label's first byte says what it is.)
            const is_mark = isSelect(n) and (offset == 0 or letters[offset - 1] == '\n');
            offset += length;
            if (is_mark or how == .capitalize and !first) {
                self.shown.appendSliceAssumeCapacity(letter);
            } else if (length == 1) {
                self.shown.appendAssumeCapacity(if (how == .lowercase) std.ascii.toLower(letter[0]) else std.ascii.toUpper(letter[0]));
            } else if (how == .lowercase) {
                if (length != 2) self.shown.appendSliceAssumeCapacity(letter);
            } else self.shown.appendSliceAssumeCapacity(if (length == 2) "EE'" else "1");
        }
        self.starts.appendAssumeCapacity(@intCast(self.shown.items.len));
        return .{ .text = own, .shown = platform.Str.from(self.shown.items), .starts = self.starts.items.ptr };
    }

    /// A select's labels: every element in it is an option, by the texts in that,
    /// and one in an "optgroup" is in a group that is called what that one's `text`
    /// says.
    fn labelsOf(self: *TestTree, select: u64) []const u8 {
        self.labels.clearRetainingCapacity();
        for (self.nodes.items[select - 1].children.items) |child| {
            const n = &self.nodes.items[child - 1];
            if (n.kind != .element) continue;
            const group = std.mem.eql(u8, n.name, "optgroup");
            if (!group) {
                self.label(platform.LayoutLabel.option, child);
                continue;
            }
            self.say(&.{platform.LayoutLabel.group});
            self.say(n.text);
            self.say("\n");
            for (n.children.items) |inner| if (self.nodes.items[inner - 1].kind == .element) self.label(platform.LayoutLabel.option_in_group, inner);
        }
        return self.labels.items;
    }

    fn label(self: *TestTree, kind: u8, option: u64) void {
        self.say(&.{kind});
        self.textsIn(option);
        self.say("\n");
    }

    fn textsIn(self: *TestTree, node: u64) void {
        for (self.nodes.items[node - 1].children.items) |child| switch (self.nodes.items[child - 1].kind) {
            .text => self.say(self.nodes.items[child - 1].text),
            .element => self.textsIn(child),
            else => {},
        };
    }

    fn say(self: *TestTree, bytes: []const u8) void {
        self.labels.appendSlice(self.allocator, bytes) catch @panic("a test's labels");
    }

    fn mathOf(context: ?*anyopaque, node: LayoutNode, out: *platform.LayoutMath) callconv(.c) bool {
        const n = of(context).nodeOf(node) orelse return false;
        if (n.namespace != .mathml) return false;
        out.* = n.math;
        // (A token is one by its style too: src/dom/layout_source.zig has both from its name.)
        if ((n.style.display.inner == .math_text) != out.kind.isToken()) out.kind = if (out.kind.isToken()) .row else .token;
        if (out.kind == .table) out.kind = .row;
        if (n.style.display.box == .normal and n.style.display.inner == .table) out.kind = .table;
        return true;
    }

    fn nameOf(context: ?*anyopaque, node: LayoutNode, namespace: *platform.LayoutNamespace) callconv(.c) platform.Str {
        const n = of(context).nodeOf(node) orelse return .empty;
        namespace.* = n.namespace;
        return platform.Str.from(n.name);
    }

    fn attributeOf(context: ?*anyopaque, node: LayoutNode, name: platform.Str, present: *bool) callconv(.c) platform.Str {
        present.* = false;
        const n = of(context).nodeOf(node) orelse return .empty;
        for (n.attributes.items) |attribute| {
            if (std.mem.eql(u8, attribute[0], name.slice())) {
                present.* = true;
                return platform.Str.from(attribute[1]);
            }
        }
        return .empty;
    }

    fn styleOf(context: ?*anyopaque, node: LayoutNode, out: *LayoutStyle) callconv(.c) bool {
        const self = of(context);
        const n = self.nodeOf(node) orelse return false;
        if (!n.has_style) return false;
        if (self.waits(node, n)) return false;
        self.styles_read += 1;
        if (!self.keeps_marks) n.styled = true;
        self.resolve(node, n);
        out.* = self.valueOf(n);
        if (self.line_of != null) {
            out.* = self.onLine(n, out.*);
            return true;
        }
        self.gives(n);
        n.answered = self.fingerprint(n);
        return true;
    }

    /// Exactly what Crane's answer approximates from above: whether the node
    /// differs from what `style` last answered of it (GitHub #637).
    fn styleChangedOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) bool {
        const self = of(context);
        const n = self.nodeOf(node) orelse return true;
        self.resolve(node, n);
        // The pseudo-elements of a size container are in it.
        if (self.isContainer(n)) if (self.reports) |to| to.tell(to.context, node, .inherited);
        const answered = n.answered orelse return true;
        return self.isEarly(n) or self.hasEarlyPseudo(n) or self.fingerprint(n) != answered;
    }

    /// Whether `n` has a pseudo-element that has no style yet (`isEarly`): nobody knows
    /// whether that is another one, so Crane answers that something is.
    fn hasEarlyPseudo(self: *TestTree, n: *const Node) bool {
        if (n.kind != .element or self.isContainer(n)) return false;
        for (n.children.items) |child| {
            const c = self.nodeOf(.{ .id = child }) orelse continue;
            switch (c.kind) {
                .backdrop, .before, .after, .marker, .picker, .checkmark, .picker_icon, .legend => if (self.isEarly(c)) return true,
                else => {},
            }
        }
        return false;
    }

    fn gives(self: *TestTree, n: *Node) void {
        if (n.of_container == null) return;
        const width = self.valueOf(n).width.px;
        if (n.width_given == width) return;
        n.width_given = width;
        n.widths_given += 1;
    }

    fn beginPass(context: ?*anyopaque, document_node: LayoutNode) callconv(.c) void {
        _ = document_node;
        const self = of(context);
        self.numbered.clearRetainingCapacity();
        self.in_pass = true;
    }

    fn endPass(context: ?*anyopaque, document_node: LayoutNode) callconv(.c) void {
        _ = document_node;
        const self = of(context);
        self.in_pass = false;
        self.all_told = false;
    }

    /// One number for all the elements with one style; none for a
    /// pseudo-element's, as Crane's source has none.
    fn styleNumberOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) u32 {
        const self = of(context);
        if (!self.in_pass) return 0;
        const n = self.nodeOf(node) orelse return 0;
        if (n.kind != .element or !n.has_style or self.waits(node, n)) return 0;
        // (It has a style then, as in Crane after any read of it: element_style.of.)
        if (!self.keeps_marks) n.styled = true;
        self.resolve(node, n);
        const value = self.valueOf(n);
        self.gives(n);
        const own = style_mod.hashStyle(&value);
        const place = std.mem.indexOfScalar(u64, self.numbered.items, own) orelse new: {
            self.numbered.append(self.allocator, own) catch return 0;
            break :new self.numbered.items.len - 1;
        };
        n.answered = self.fingerprint(n);
        return @intCast(place + 1);
    }

    fn resolve(self: *TestTree, node: LayoutNode, n: *Node) void {
        const told = self.resolves orelse return;
        const now = self.fingerprint(n);
        if (n.resolved == now) return;
        n.resolved = now;
        told.tell(told.context, node);
    }

    /// `id` is moved otherwise, together with another value that is the same to the layout: one report, `.style`, is told of both.
    pub fn movedBeside(self: *TestTree, id: u64, moves: platform.BoxTransforms) void {
        const n = self.at(id);
        n.moves = moves;
        n.other_values += 1;
    }

    /// A node's style - and an element's pseudo-element children's, with
    /// their text - as a number that moves when any moves.
    fn fingerprint(self: *TestTree, n: *const Node) u64 {
        var hasher = std.hash.Wyhash.init(0);
        self.mix(&hasher, n);
        if (n.kind == .element and !self.isContainer(n)) for (n.children.items) |child| {
            const c = self.nodeOf(.{ .id = child }) orelse continue;
            switch (c.kind) {
                .backdrop, .before, .after, .marker, .picker, .checkmark, .picker_icon, .legend => {
                    hasher.update(std.mem.asBytes(&child));
                    self.mix(&hasher, c);
                },
                else => {},
            }
        };
        return hasher.final();
    }

    fn mix(self: *TestTree, hasher: *std.hash.Wyhash, n: *const Node) void {
        // (One whose style waits for the size of its container has none yet. The
        // first that it has is another answer than that.)
        const has_style: u8 = @intFromBool(n.has_style and !self.isEarly(n));
        hasher.update(std.mem.asBytes(&has_style));
        const value = self.valueOf(n);
        const style_hash = style_mod.hashStyle(&value);
        hasher.update(std.mem.asBytes(&style_hash));
        hasher.update(std.mem.asBytes(&n.other_values));
        hasher.update(n.text);
    }

    fn naturalOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) platform.NaturalSize {
        const n = of(context).nodeOf(node) orelse return .{};
        return n.natural;
    }

    fn viewportOf(context: ?*anyopaque, document_node: LayoutNode) callconv(.c) platform.Size {
        _ = document_node;
        return of(context).viewport;
    }

    fn quirksOf(context: ?*anyopaque, document_node: LayoutNode) callconv(.c) platform.QuirksMode {
        _ = document_node;
        return of(context).quirks;
    }

    fn revisionOf(context: ?*anyopaque, document_node: LayoutNode, out: *platform.LayoutRevision) callconv(.c) void {
        _ = document_node;
        const self = of(context);
        out.* = .{ .tree = self.revision_value, .document = self.document_revision };
    }

    fn parentOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) LayoutNode {
        const self = of(context);
        self.parents_asked += 1;
        const n = self.nodeOf(node) orelse return .none;
        return .{ .id = n.parent };
    }
};

/// Styles the tests build trees from: UA-like defaults in Ahem, so text
/// measures exactly (every glyph 1 em).
/// `anchors` of the ::picker(select) of `select`, as HTML's style sheet has them (15.5.16), and the style of it: beside the select, on the side where there is
/// room, and as wide as that at the least.
pub fn picker(select: u64, anchors: *platform.LayoutAnchors) LayoutStyle {
    const itself = struct {
        const question = [1]platform.LayoutAnchors.Question{.{ .what = .self_inline }};
        const steps = [1]platform.LayoutStep{.{ .kind = .question }};
        const options: [3]platform.LayoutAnchors.Option = all: {
            @setEvalBranchQuota(20_000);
            break :all .{ .{ .area = .of("self-start", "span-self-end") }, .{ .area = .of("self-end", "span-self-start") }, .{ .area = .of("self-start", "span-self-start") } };
        };
    };
    anchors.* = .{ .default = .auto, .implicit = .{ .id = select }, .area = .of("self-end", "span-self-end"), .order = .most_block_size, .questions = &itself.question, .question_count = 1, .options = &itself.options, .option_count = 3 };
    var style = block();
    style.position = .fixed;
    style.top_layer = true;
    style.anchors = anchors;
    style.steps = &itself.steps;
    style.step_count = 1;
    style.min_width = .{ .kind = .length, .has_percent = true, .step_count = 1 };
    style.max_height = .{ .kind = .stretch };
    style.width = .{ .kind = .fit_content };
    return style;
}

pub fn block() LayoutStyle {
    var style: LayoutStyle = .{};
    style.display = .{ .outer = .block };
    style.font_family_len = 4;
    @memcpy(style.font_family[0..4], "ahem");
    style.font_size = 10;
    return style;
}

pub fn inlineBox() LayoutStyle {
    var style = block();
    style.display = .{ .outer = .inline_ };
    return style;
}

pub fn inlineBlock() LayoutStyle {
    var style = block();
    style.display = .{ .outer = .inline_, .inner = .flow_root };
    return style;
}

pub fn none() LayoutStyle {
    var style = block();
    style.display = .{ .box = .none };
    return style;
}

pub fn contents() LayoutStyle {
    var style = block();
    style.display = .{ .box = .contents };
    return style;
}

/// A root element and a body (each display block, no margins) under the
/// test tree's document: the ids of html and body.
pub fn page(tree: *TestTree) !struct { u64, u64 } {
    const html = try tree.element(TestTree.document.id, "html", block());
    const body = try tree.element(html, "body", block());
    return .{ html, body };
}
