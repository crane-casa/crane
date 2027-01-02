//! HTML 3.2.7: the innerText and outerText properties.
//! Spec: https://html.spec.whatwg.org/multipage/dom.html#the-innertext-and-outertext-properties

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const infra = @import("infra");
const interfaces = @import("interfaces");
const dom = @import("dom");
const NodeBase = dom.NodeBase;
const text_runs = @import("text_runs.zig");
const css = dom.style.css;
const TextTransform = css.style_values.TextTransform;
const TextFacts = dom.style.TextFacts;
const hot = invariant.hot;
const Whitespace = TextFacts.Whitespace;
const UserSelect = enum { auto, text, none, contain, all };

/// What one innerText call kept besides its answer (GitHub #669), for the
/// tests that pin the collection's structure.
pub const Stats = struct {
    /// The list entries (strings, required line break counts, separators)
    /// the collection materialized: only a table's (`Collector.placeSeparator`).
    tokens: usize = 0,
    /// Debug builds: the steps in which its strings were read (`Steps`).
    steps: usize = 0,
};

/// Debug builds count the steps in which a walk's strings go into its answer: a
/// piece that is copied in one go, a run of white space, a character that is looked
/// at by itself (GitHub #1147).
const Steps = if (builtin.mode == .debug) usize else void;
const no_steps: Steps = if (builtin.mode == .debug) 0 else {};

/// HTML "get the text steps". The traversal and its scratch storage exist
/// only during this call; ordinary DOM mutation pays no innerText cost.
pub fn getText(element: *runtime.Instance) !runtime.DOMString {
    return getTextCounting(element, null);
}

/// `getText`, counting what the call kept into `stats` (tests).
///
/// GitHub #669: the rendered text collection's list (steps 3-7) is never
/// made whole. Each item goes into the result as the walk reaches it - a
/// string through CSS white-space processing, a required line break count
/// into the one pending count step 5 folds a run of them to - as in all
/// three browsers: Blink's ElementInnerTextCollector::Result keeps one
/// required_line_break_count_ (core/editing/element_inner_text.cc), Gecko's
/// InnerTextAccumulator one mRequiredLineBreakCount (dom/base/nsRange.cpp,
/// GetInnerTextNoFlush), WebKit's TextIterator one pending collapsed space
/// (editing/TextIterator.cpp). Only the items after a table separator that
/// a later sibling decides wait in the list (`Collector.placeSeparator`).
pub fn getTextCounting(element: *runtime.Instance, stats: ?*Stats) !runtime.DOMString {
    // The walk's buffers, and nothing else: ReleaseSafe writes 0xAA over an
    // `undefined` buffer where it is declared, 2 KB a call. Runtime safety
    // is off for this declaration only - the user's approval, 2026-11-06
    // 18:04 UTC ("ok to turn off ReleaseSafe's safety around the buffer"):
    // renderedText and all it calls keep every check (@setRuntimeSafety is
    // lexically scoped).
    @setRuntimeSafety(false);
    var buffers: Buffers = undefined;
    return renderedText(&buffers, element, stats);
}

/// Where a walk's open elements and its answer begin (GitHub #598): on the
/// stack of the call, so a small element's innerText allocates its answer
/// and nothing else. A larger one moves to the heap (`Collector.grow`,
/// `TextResult.grow`).
const Buffers = struct {
    frames: [16]Frame,
    bytes: [256]u8,
};

fn renderedText(buffers: *Buffers, element: *runtime.Instance, stats: ?*Stats) !runtime.DOMString {
    const node = dom.instance_bridge.getNodeBase(element) orelse return .empty;
    // What `content-visibility: auto` skips while nobody sees it has no text either (as below), and is rendered for all else.
    if (dom.style.content_visibility.isInIrrelevant(element) and try dom.style.engine.isSkipped(element)) return .empty;
    // GitHub #598: a walk whose every style, and everything a style read
    // reads, is where the last one left it: nothing is prepared and no
    // reader opened. Debug builds walk again prepared, and compare.
    if (try dom.style.engine.provenWalk(element)) if (try unpreparedTextOf(buffers, element, node, stats)) |text| {
        errdefer element.ctx.allocator.free(text);
        if (builtin.mode == .debug) try checkUnprepared(element, node, text);
        return .initOwned(text);
    };
    return .initOwned((try preparedText(buffers, element, node, stats, null)) orelse {
        // What `content-visibility: hidden` or a closed details skips is not being
        // rendered, and its text content is no text that anybody sees: it is empty in
        // Chrome 160, Firefox 162 and Safari 27.3 (WPT css/css-contain/
        // content-visibility/content-visibility-029.html; GitHub #1405).
        if (try dom.style.engine.isSkipped(element)) return .empty;
        return (try interfaces.Node.get_textContent(element)) orelse .empty;
    });
}

/// `unpreparedText` by the walk that the page needs: the one for pseudo-elements only where one was met in its document.
fn unpreparedTextOf(buffers: *Buffers, element: *runtime.Instance, node: *NodeBase, stats: ?*Stats) !?[]u8 {
    const generates = dom.style.engine.walksGenerate(element);
    if (!generates.*) if (unpreparedText(buffers, element, node, stats, .unprepared)) |text| return text else |err| if (err != error.Generates) return err;
    generates.* = true;
    return unpreparedText(buffers, element, node, stats, .generating);
}

/// The collection from `node`, a walk `provenWalk` answered for: steps 1-2
/// passed when the walk that made the proof took them, and every input they
/// read - the root's and its ancestors' styles and attributes - is in the
/// proof. OWNED. Null: a style of the walk does not stand after all; the
/// walk begins again, prepared. A function for each of its two walks: with the
/// way of the pseudo-elements in it, the loop of every other walk kept a value
/// more on the stack for each element, 4 % of an `innerText`.
noinline fn unpreparedText(buffers: *Buffers, element: *runtime.Instance, node: *NodeBase, stats: ?*Stats, comptime reads: Reads) !?[]u8 {
    if (comptime !reads.isUnprepared()) @compileError("a walk that prepares nothing has no reader");
    const allocator = element.ctx.allocator;
    var result: TextResult = .initBuffer(allocator, &buffers.bytes);
    defer result.deinit();
    var collector: Collector = .{
        .allocator = allocator,
        .frames = .initBuffer(&buffers.frames),
        .frames_lent = true,
        .result = &result,
        .styles = dom.style.engine.WalkedStyles.find() orelse return null,
        .elements = elementsOf(element),
    };
    defer collector.deinit();
    collector.collect(node, reads) catch |err| switch (err) {
        error.NotProven => return null,
        else => return err,
    };
    invariant.assert(collector.pending == 0 and collector.tokens.items.len == 0, @src());
    if (stats) |s| {
        s.tokens = collector.kept;
        if (builtin.mode == .debug) s.steps = result.steps;
    }
    return try result.take();
}

/// Debug builds: `text`, an unprepared walk's answer, is the prepared one's,
/// and that walk resolved no style: every one stood.
fn checkUnprepared(element: *runtime.Instance, node: *NodeBase, text: []const u8) !void {
    var buffers: Buffers = undefined;
    var proved = false;
    const full = (try preparedText(&buffers, element, node, null, &proved)) orelse
        invariant.fail(@src(), "innerText of an element that is not being rendered was collected by a walk that prepared nothing");
    defer element.ctx.allocator.free(full);
    if (!proved) invariant.fail(@src(), "a walk that prepared nothing took a style that does not stand: the walk's proof misses an input");
    if (!std.mem.eql(u8, full, text)) invariant.fail(@src(), "a walk that prepared nothing collected another text than the prepared one");
}

/// The collection from `node` through a reader of its own, OWNED; null when
/// steps 1-2 answer the text content instead. `proved`: whether it resolved
/// no style, which the check of an unprepared walk asks.
fn preparedText(buffers: *Buffers, element: *runtime.Instance, node: *NodeBase, stats: ?*Stats, proved: ?*bool) !?[]u8 {
    // GitHub #597: every style the collection reads, through one reader.
    var styles = dom.style.engine.TreeStyleReader.init(element.ctx.allocator);
    defer styles.deinit();
    const styles_scope = openStyles(&styles, element);
    defer if (styles_scope) |s| s.close();
    const reader = if (styles_scope) |scope| scope.reader() else null;
    // GitHub #669 B1: a walk the document proved, when its proof for this
    // root still holds, reads every style by pointer from its cache; a walk
    // that resolved nothing leaves the proof (TreeStyleReader.beginWalk).
    const walk: ?dom.style.engine.Walk = if (reader) |r| try r.beginWalk(element, node) else null;
    const proven = if (walk) |w| w.proven else false;
    // Step 1. display:contents uses collection too: all three browsers do
    // this (WHATWG/html#1837), even though the element has no box of its own.
    // A proven walk's root took these steps when its proof was made, and
    // every input they read - the root's and its ancestors' styles and
    // attributes - is in the proof's stamp (GitHub #669 B2); Debug builds
    // take them anyway and check they still pass.
    if (!proven) {
        if (!try rootParticipates(element, node)) return null;
    } else if (builtin.mode == .debug) {
        invariant.assert(try rootParticipates(element, node), @src());
    }
    const allocator = element.ctx.allocator;
    var result: TextResult = .initBuffer(allocator, &buffers.bytes);
    defer result.deinit();
    var collector: Collector = .{
        .allocator = allocator,
        .frames = .initBuffer(&buffers.frames),
        .frames_lent = true,
        .result = &result,
        .reader = reader,
        .proven = proven,
        .elements = elementsOf(element),
    };
    defer collector.deinit();
    try collector.collect(node, .reader);
    if (reader) |r| {
        const resolved_nothing = r.endWalk(walk.?, !collector.asked_slots);
        if (proved) |p| p.* = resolved_nothing;
    }
    // Every separator is decided when its context closes, the root's last.
    invariant.assert(collector.pending == 0 and collector.tokens.items.len == 0, @src());
    if (stats) |s| {
        s.tokens = collector.kept;
        if (builtin.mode == .debug) s.steps = result.steps;
    }
    if (builtin.mode == .debug) try checkStream(allocator, reader, node, result.bytes.items);
    return try result.take();
}

/// Steps 3-7 as written, OWNED: the list made whole, every item kept, then
/// folded - the stream's reference (`checkStream`).
fn listText(allocator: Allocator, reader: ?*dom.style.engine.TreeStyleReader, node: *NodeBase) ![]u8 {
    var collector = Collector{ .allocator = allocator, .reader = reader, .elements = elementsOf(instanceOf(node).?) };
    defer collector.deinit();
    try collector.collect(node, .reader);
    try collector.transformText();
    var result = TextResult{ .allocator = allocator };
    defer result.deinit();
    for (collector.tokens.items) |token| try result.apply(token);
    return result.bytes.toOwnedSlice(allocator);
}

/// Debug builds (GitHub #669, [ruling itext669-1]: kept for good): the
/// streamed answer is the list's, read again through the same reader, or
/// the build fails here - in every Debug test and in the bug-finding WPT
/// runner, whose Crane modules are Debug.
fn checkStream(allocator: Allocator, reader: ?*dom.style.engine.TreeStyleReader, node: *NodeBase, streamed: []const u8) !void {
    const listed = try listText(allocator, reader, node);
    defer allocator.free(listed);
    if (std.mem.eql(u8, listed, streamed)) return;
    std.log.scoped(.inner_text).err("innerText streamed \"{s}\"; its list gives \"{s}\"", .{ streamed, listed });
    invariant.fail(@src(), "innerText's stream answered another text than its list");
}

/// The rendered-text collection algorithm with optional DOM Range bounds.
/// Selection stringification uses rendered text, not Range's raw descendant
/// text. Blink DomSelection::toString -> TextIterator::HandleTextNodeInRange
/// applies the offsets to rendered runs; CSS collapsing and casing still see
/// the original surrounding text. No range metadata is allocated by innerText.
pub fn getRenderedText(common: *runtime.Instance, bounds: ?dom.range_boundaries.Boundaries) !runtime.DOMString {
    const selected = bounds orelse return getText(common);
    if (selected.start_container == selected.end_container and selected.start_offset == selected.end_offset) return .empty;
    // GitHub #597: every style the collection reads, through one reader.
    var styles = dom.style.engine.TreeStyleReader.init(common.ctx.allocator);
    defer styles.deinit();
    const styles_scope = openStyles(&styles, common);
    defer if (styles_scope) |s| s.close();
    const range = TextRange.from(selected) orelse return .empty;
    const context = try selectionContext(common) orelse return .empty;
    const element = instanceOf(context.style_node) orelse return .empty;
    if (!try rootParticipates(element, context.style_node)) return .empty;
    var collector = Collector{ .allocator = common.ctx.allocator, .range = range, .reader = if (styles_scope) |scope| scope.reader() else null, .elements = elementsOf(element) };
    defer collector.deinit();
    if (context.node == context.style_node) {
        try collector.enter(context.node, null, .bounded);
    } else {
        const style = (try Style.read(element, true)) orelse return .empty;
        try collector.frames.append(collector.allocator, .{
            .node = context.node,
            .style = style,
            .next_child = if (style.skips_contents) null else context.node.firstChild(),
            .language = ownLanguage(element) orelse inheritedLanguage(context.style_node),
            .flags = .{ .language_known = true },
            .used_user_select = usedUserSelect(element, style.user_select, try inheritedUserSelect(context.style_node)),
        });
    }
    try collector.collectFrames(.bounded);
    try collector.transformTextForRange(true);
    var result = TextResult{ .allocator = common.ctx.allocator };
    defer result.deinit();
    for (collector.tokens.items, collector.spans.items) |token, span| switch (token) {
        .nothing => {},
        .required => |boundary| if (span.empty()) result.lineBoundary() else result.requireBreaks(boundary.count),
        .literal => |byte| if (span.empty()) result.lineBoundary() else try result.literal(byte),
        .open_atomic => try result.openAtomic(),
        .close_atomic => result.closeAtomic(),
        .context_break => result.lineBoundary(),
        .text => |text| try renderBoundedText(&result, text, span),
    };
    return .initOwned(try result.bytes.toOwnedSlice(result.allocator));
}

/// A walk's reader of computed style, open on `node`'s document for the
/// collection's extent (dom.style.engine.TreeStyleReader.open: no script
/// runs in it): null for a node in no document.
fn openStyles(styles: *dom.style.engine.TreeStyleReader, node: *runtime.Instance) ?dom.style.engine.ReadScope {
    // An element's node document from its own node word (GitHub #669 B2:
    // ownerDocument asks the impl's registry, about 200 instructions).
    if (dom.instance_bridge.getNodeBase(node)) |base| if (base.node_type == NodeBase.ELEMENT_NODE and base.documentIsLive()) {
        if (base.documentInstance()) |document| return styles.open(document);
    };
    const document = if (node.implements(interfaces.Document.State)) node else (interfaces.Node.get_ownerDocument(node) catch null) orelse return null;
    return styles.open(document);
}

const TextSpan = struct {
    start: usize = 0,
    end: usize = std.math.maxInt(usize),

    fn empty(self: TextSpan) bool {
        return self.start == self.end;
    }
};

const TextRange = struct {
    start: *NodeBase,
    start_offset: u32,
    end: *NodeBase,
    end_offset: u32,

    fn from(bounds: dom.range_boundaries.Boundaries) ?TextRange {
        return .{
            .start = dom.instance_bridge.getNodeBase(bounds.start_container) orelse return null,
            .start_offset = bounds.start_offset,
            .end = dom.instance_bridge.getNodeBase(bounds.end_container) orelse return null,
            .end_offset = bounds.end_offset,
        };
    }

    fn textSpan(self: TextRange, node: *NodeBase, data: []const u8) TextSpan {
        const length: u32 = @intCast(infra.wtf8.codeUnitLength(data));
        if (dom.boundary_points.position(TextTree, self.end, self.end_offset, node, 0) != .after or
            dom.boundary_points.position(TextTree, self.start, self.start_offset, node, length) != .before) return .{ .end = 0 };
        return .{
            .start = if (self.start == node) @min(self.start_offset, length) else 0,
            .end = if (self.end == node) @min(self.end_offset, length) else length,
        };
    }

    fn boundarySpan(self: TextRange, node: *NodeBase, after: bool) TextSpan {
        const parent = node.parent_node orelse return .{ .end = 0 };
        const offset = TextTree.index(node) + @as(u32, @intFromBool(after));
        const starts = dom.boundary_points.position(TextTree, self.start, self.start_offset, parent, offset);
        const ends = dom.boundary_points.position(TextTree, parent, offset, self.end, self.end_offset);
        return if (starts != .after and ends == .before) .{} else .{ .end = 0 };
    }
};

const TextTree = struct {
    pub const Node = *NodeBase;
    pub fn parent(node: Node) ?Node {
        return node.parent_node;
    }
    pub fn index(node: Node) u32 {
        var count: u32 = 0;
        var previous = node.previousSibling();
        while (previous) |sibling| : (previous = sibling.previousSibling()) count += 1;
        return count;
    }
};

/// An inline common ancestor needs its surrounding block's text context.
/// A Document or ShadowRoot supplies children, with its element/host style.
fn selectionContext(common: *runtime.Instance) !?struct { node: *NodeBase, style_node: *NodeBase } {
    var node = dom.instance_bridge.getNodeBase(common) orelse return null;
    while (true) {
        if (node.node_type == NodeBase.ELEMENT_NODE) {
            const element = instanceOf(node) orelse return null;
            const style = (try Style.read(element, false)) orelse return null;
            if (style.facts.box == .none or style.facts.block or node.parent_node == null)
                return .{ .node = node, .style_node = node };
        } else if (node.node_type == NodeBase.DOCUMENT_NODE) {
            var child = node.firstChild();
            while (child) |element| : (child = element.next_sibling) {
                if (element.node_type == NodeBase.ELEMENT_NODE) return .{ .node = node, .style_node = element };
            }
            return null;
        } else if (node.node_type == NodeBase.DOCUMENT_FRAGMENT_NODE) {
            const root = instanceOf(node) orelse return null;
            if (root.stateAs(interfaces.ShadowRoot.State) == null) return null;
            const host = try interfaces.ShadowRoot.get_host(root);
            return .{ .node = node, .style_node = dom.instance_bridge.getNodeBase(host) orelse return null };
        }
        node = node.parent_node orelse return null;
    }
}

fn renderBoundedText(result: *TextResult, text: @FieldType(Token, "text"), span: TextSpan) !void {
    const start = infra.wtf8.positionOfCodeUnit(text.bytes, span.start);
    const end = infra.wtf8.positionOfCodeUnit(text.bytes, span.end);
    var pieces: infra.wtf8.Pieces = .{};
    pieces.substring(text.bytes, .{ .byte = 0 }, start);
    for (pieces.items[0..pieces.count]) |part| try result.textRun(part, text.whitespace, false);
    pieces.substring(text.bytes, start, end);
    for (pieces.items[0..pieces.count]) |part| try result.textRun(part, text.whitespace, text.visible);
    pieces.substring(text.bytes, end, .{ .byte = text.bytes.len });
    for (pieces.items[0..pieces.count]) |part| try result.textRun(part, text.whitespace, false);
}

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return dom.instance_bridge.getInstanceTyped(runtime.Instance, node);
}

fn isHtml(element: *runtime.Instance, name: []const u8) bool {
    const names = dom.node_creation.elementNames(element) orelse return false;
    return std.mem.eql(u8, names.namespace orelse "", html_namespace) and std.mem.eql(u8, names.local_name, name);
}

/// Where a walk from `element` reads its elements' names and attributes from
/// their nodes: a tree is of one Browser.
fn elementsOf(element: *runtime.Instance) ?dom.element_data.NodeReader {
    return dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(element));
}

fn hasAttribute(element: *runtime.Instance, name: []const u8) bool {
    const data = dom.element_data.of(element) orelse return false;
    return dom.element_data.hasAttribute(data, name);
}

fn parentElement(node: *NodeBase) ?*NodeBase {
    if (dom.slot_helpers.slottable(node)) |slottable| {
        if (slottable.state.assignedSlot()) |slot| return slot;
    }
    const parent = node.parent_node orelse return null;
    if (parent.node_type == NodeBase.ELEMENT_NODE) return parent;
    if (parent.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const instance = instanceOf(parent) orelse return null;
    if (instance.vtable != &interfaces.ShadowRoot.vtable) return null;
    const host = interfaces.ShadowRoot.get_host(instance) catch return null;
    return dom.instance_bridge.getNodeBase(host);
}

/// CSS UI 4 section 6.1's editable element is an editing host or a mutable
/// textual form control, rather than every descendant inheriting editability.
fn editableElement(element: *runtime.Instance) bool {
    if (isHtml(element, "input") or isHtml(element, "textarea"))
        return dom.html_pseudo_classes.matches(element, .read_write);
    if (element.stateAs(interfaces.HTMLElement.State) == null) return false;
    if (dom.element_data.of(element)) |data| {
        if (dom.element_data.hasAttribute(data, "contenteditable")) {
            const value = dom.element_data.getAttributeValue(data, "contenteditable", null);
            if (value.len == 0 or std.ascii.eqlIgnoreCase(value, "true") or
                std.ascii.eqlIgnoreCase(value, "plaintext-only")) return true;
        }
    }
    const node = dom.instance_bridge.getNodeBase(element) orelse return false;
    const parent = node.parent_node orelse return false;
    if (parent.node_type != NodeBase.DOCUMENT_NODE) return false;
    const document = instanceOf(parent) orelse return false;
    var mode = interfaces.Document.get_designMode(document) catch return false;
    defer mode.deinit(document.ctx.allocator);
    return std.mem.eql(u8, mode.asSlice(), "on");
}

/// Whether a user may select what `element` shows (CSS UI 4 6.1, and 6.3 for what is inert): page_press.zig.
pub fn isSelectable(element: *runtime.Instance) bool {
    const node = dom.instance_bridge.getNodeBase(element) orelse return false;
    const style = (Style.read(element, true) catch return false) orelse return false;
    return style.selectable and usedUserSelect(element, style.user_select, inheritedUserSelect(node) catch return false) != .none;
}

fn usedUserSelect(element: *runtime.Instance, specified: UserSelect, parent: UserSelect) UserSelect {
    // Used-value exceptions 1-2; contain/all constrain interactive selection
    // but do not expand an explicit script-created Range (row 118 Q11).
    if (editableElement(element)) return .contain;
    if (specified != .auto) return specified;
    return if (parent == .none or parent == .all) parent else .text;
}

/// The starting frame can be below an unvisited none/all ancestor, and a
/// slotted node's inheritance parent can differ from its DOM traversal parent.
fn inheritedUserSelect(node: *NodeBase) !UserSelect {
    var ancestor = parentElement(node);
    while (ancestor) |parent| : (ancestor = parentElement(parent)) {
        const element = instanceOf(parent) orelse return .text;
        if (editableElement(element)) return .text; // contain is not inherited
        const style = (try Style.read(element, true)) orelse return .text;
        switch (style.user_select) {
            .auto => {},
            .none, .all => |used| return used,
            else => return .text,
        }
    }
    return .text;
}

fn firstSummary(details: *NodeBase) ?*NodeBase {
    var child = details.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (instanceOf(node)) |element| if (isHtml(element, "summary")) return node;
    }
    return null;
}

fn ignoresChildren(element: *runtime.Instance) bool {
    const data = dom.element_data.of(element) orelse return false;
    return kindAt(dom.instance_bridge.getNodeBase(element) orelse return false, data.name).ignoresChildren();
}

/// What the collection asks of an element's name, found once per element
/// from its name record (GitHub #655): an HTML element the steps name, an
/// SVG element - one of SVG's text content elements or another - or any
/// other. Each `isHtml` asked the name hook and compared the namespace and
/// local name strings; the collection asked it up to twenty times an
/// element, a fifth of a warm innerText (Blink's Element::HasTagName
/// compares one QualifiedName record the same way).
const Kind = enum {
    other,
    input,
    textarea,
    img,
    canvas,
    video,
    audio,
    iframe,
    embed,
    object,
    progress,
    meter,
    p,
    br,
    wbr,
    details,
    option,
    optgroup,
    select,
    legend,
    svg,
    svg_text,

    /// The replaced and embedded elements whose children render no text
    /// (the collection's own list).
    fn ignoresChildren(self: Kind) bool {
        return switch (self) {
            .input, .textarea, .img, .canvas, .video, .audio, .iframe, .embed, .object, .progress, .meter => true,
            else => false,
        };
    }

    /// Whether nothing in such an element has a box, so none of it is
    /// rendered text: those, and a line break and a `<wbr>`, which hold
    /// nothing (HTML 4.5.27, 4.5.28) and are no boxes of their own (GitHub
    /// #1642).
    fn showsNoChildren(self: Kind) bool {
        return self.ignoresChildren() or self == .br or self == .wbr;
    }
};

const html_kinds = std.StaticStringMap(Kind).initComptime(.{
    .{ "input", .input },       .{ "textarea", .textarea }, .{ "img", .img },
    .{ "canvas", .canvas },     .{ "video", .video },       .{ "audio", .audio },
    .{ "iframe", .iframe },     .{ "embed", .embed },       .{ "object", .object },
    .{ "progress", .progress }, .{ "meter", .meter },       .{ "p", .p },
    .{ "br", .br },             .{ "details", .details },   .{ "option", .option },
    .{ "optgroup", .optgroup }, .{ "select", .select },     .{ "wbr", .wbr },
    .{ "legend", .legend },
});

/// The kind of the element `node`, whose name is `name`. An object that has
/// nothing to show but its contents is an element as any other (HTML 4.8.7,
/// 15.4.1; GitHub #1411).
inline fn kindAt(node: *NodeBase, name: *const dom.element_name.ElementName) Kind {
    const kind = kindOf(name);
    if (kind != .object) return kind;
    return if (dom.embedded_rendering.showsNestedContent(instanceOf(node) orelse return kind)) .other else kind;
}

inline fn kindOf(name: *const dom.element_name.ElementName) Kind {
    return switch (name.namespace) {
        .html => htmlKind(name.local_name),
        // SVG 2's text content elements, the ones whose text renders.
        .svg => if (std.mem.eql(u8, name.local_name, "text") or std.mem.eql(u8, name.local_name, "tspan") or
            std.mem.eql(u8, name.local_name, "textPath")) .svg_text else .svg,
        else => .other,
    };
}

/// `html_kinds.get(local_name) orelse .other`, decided by the name's length
/// and first letter before one compare (GitHub #669 B2: nearly every
/// element is none of these names, and most are told so by their
/// length or first letter alone; a test pins it against the map for every
/// HTML tag name).
inline fn htmlKind(local_name: []const u8) Kind {
    const Candidate = struct { name: []const u8, kind: Kind };
    const candidate: Candidate = switch (local_name.len) {
        1 => return if (local_name[0] == 'p') .p else .other,
        2 => return if (local_name[0] == 'b' and local_name[1] == 'r') .br else .other,
        3 => switch (local_name[0]) {
            'i' => .{ .name = "img", .kind = .img },
            'w' => .{ .name = "wbr", .kind = .wbr },
            else => return .other,
        },
        5 => switch (local_name[0]) {
            'i' => .{ .name = "input", .kind = .input },
            'v' => .{ .name = "video", .kind = .video },
            'a' => .{ .name = "audio", .kind = .audio },
            'e' => .{ .name = "embed", .kind = .embed },
            'm' => .{ .name = "meter", .kind = .meter },
            else => return .other,
        },
        6 => switch (local_name[0]) {
            'c' => .{ .name = "canvas", .kind = .canvas },
            'i' => .{ .name = "iframe", .kind = .iframe },
            'o' => if (local_name[1] == 'b') .{ .name = "object", .kind = .object } else .{ .name = "option", .kind = .option },
            's' => .{ .name = "select", .kind = .select },
            'l' => .{ .name = "legend", .kind = .legend },
            else => return .other,
        },
        7 => if (local_name[0] == 'd') .{ .name = "details", .kind = .details } else return .other,
        8 => switch (local_name[0]) {
            't' => .{ .name = "textarea", .kind = .textarea },
            'o' => .{ .name = "optgroup", .kind = .optgroup },
            'p' => .{ .name = "progress", .kind = .progress },
            else => return .other,
        },
        else => return .other,
    };
    return if (std.mem.eql(u8, local_name, candidate.name)) candidate.kind else .other;
}

test "an HTML name's kind is the map's, for every HTML tag name and the odd one" {
    const tag_names = @import("html_core").tag_name_intern.html_tag_names;
    for (tag_names) |name| try std.testing.expectEqual(html_kinds.get(name) orelse .other, htmlKind(name));
    for ([_][]const u8{ "", "P", "pp", "bR", "wbR", "wbrs", "imgs", "inpuT", "obxect", "optiom", "optgroup ", "textarea", "zzzzzzzz", "o", "detail" }) |name|
        try std.testing.expectEqual(html_kinds.get(name) orelse .other, htmlKind(name));
}

fn rootParticipates(element: *runtime.Instance, node: *NodeBase) !bool {
    if (!try dom.style.hasComputedStyle(element)) return false;
    const computed_hold = (try dom.style.computedStyle(element, null)) orelse return false;
    defer computed_hold.release();
    const computed = computed_hold.style;
    const display = computed.display();
    if (display.box == .none) return false;
    // An audio element without controls has no rendered box, even when
    // author CSS sets display:block. Its root getter falls back to textContent.
    if (isHtml(element, "audio") and !hasAttribute(element, "controls")) return false;
    if (display.box == .contents and ignoresChildren(element)) return false;
    if (!try dom.style.engine.isBeingRenderedOrDelegating(element)) return false;
    var child = node;
    var ancestor = parentElement(child);
    while (ancestor) |parent| {
        const e = instanceOf(parent) orelse return false;
        // Its kind from its name record, once (GitHub #669 B2: two name
        // tests compared strings at every ancestor of every call).
        const kind = if (dom.element_data.of(e)) |data| kindAt(parent, data.name) else .other;
        if (kind.showsNoChildren()) return false;
        if (kind == .details and !hasAttribute(e, "open") and firstSummary(parent) != child) return false;
        // For a contents root, validate the first ancestor that has its own
        // box; isBeingRendered checks the rest of the flat-tree lineage.
        if (display.box == .contents) {
            const s_hold = (try dom.style.computedStyle(e, null)) orelse return false;
            defer s_hold.release();
            const s = s_hold.style;
            if (s.display().box != .contents and !try dom.style.isBeingRendered(e)) return false;
        }
        child = parent;
        ancestor = parentElement(parent);
    }
    return true;
}

/// What the walk keeps of an element's style: its facts, copied at once -
/// resolving a volatile descendant style can evict an ancestor's cached
/// ComputedStyle, so no borrowed style escapes a read - and two answers that
/// are not the style's alone.
const Style = struct {
    facts: TextFacts,
    /// CSS Contain 2 section 4: the element's contents are skipped.
    skips_contents: bool = false,
    /// UI 4 §6.3: only Selection consults inertness. Host inertness cannot
    /// be undone by an explicit interactivity:auto child.
    selectable: bool = true,
    /// Selection's too.
    user_select: UserSelect = .auto,

    fn read(element: *runtime.Instance, comptime bounded: bool) !?Style {
        const style_hold = (try dom.style.computedStyle(element, null)) orelse return null;
        defer style_hold.release();
        return of(element, dom.instance_bridge.getNodeBase(element) orelse return null, style_hold.style, bounded);
    }

    /// `read` through the walk's reader (GitHub #655: its pointer read with
    /// no setup of a full read), else `read`. The style is borrowed only
    /// until its facts are made.
    fn readWith(reader: ?*dom.style.engine.TreeStyleReader, element: *runtime.Instance, comptime bounded: bool) !?Style {
        const r = reader orelse return read(element, bounded);
        const style = (try r.walkStyle(element)) orelse return null;
        return of(element, dom.instance_bridge.getNodeBase(element) orelse return null, style, bounded);
    }

    /// `readWith` in a walk the document proved (GitHub #669 B1): the
    /// cached style, by pointer (TreeStyleReader.provenStyle).
    inline fn readProven(reader: *dom.style.engine.TreeStyleReader, element: *runtime.Instance, node: *NodeBase, comptime bounded: bool) !?Style {
        if (!bounded) return ofFacts(element, (try reader.provenTextFacts(element, node)) orelse return null);
        const style = (try reader.provenStyle(element, node)) orelse return null;
        return of(element, node, style, bounded);
    }

    /// `readWith` for a child of frame `parent`'s element (GitHub #669): the
    /// reader starts below the parent's lineage entry, with no flat-parent
    /// step and no lineage search, unless the parent is a shadow host (its
    /// children's flat parent is their slot).
    fn readChildWith(reader: ?*dom.style.engine.TreeStyleReader, element: *runtime.Instance, node: *NodeBase, parent: *const Frame, comptime bounded: bool) !?Style {
        const r = reader orelse return read(element, bounded);
        const style = (try if (parent.entry != no_entry and !parent.node.is_shadow_host)
            r.walkChild(element, node, parent.node, parent.entry)
        else
            r.walkStyle(element)) orelse return null;
        return of(element, node, style, bounded);
    }

    fn of(element: *runtime.Instance, node: *const NodeBase, style: *const css.computed_style.ComputedStyle, comptime bounded: bool) Style {
        var read_: Style = ofFacts(element, dom.style.engine.readTextFacts(node, style));
        if (bounded) {
            read_.selectable = !dom.style.engine.isInertByStyle(element, style) and !@import("focus.zig").isHostInert(element);
            read_.user_select = switch (style.keywordAt(.user_select)) {
                .text => .text,
                .none => .none,
                .contain => .contain,
                .all => .all,
                else => .auto,
            };
        }
        return read_;
    }

    /// The style of `element`, of innerText's walk, whose facts are `facts`.
    inline fn ofFacts(element: *runtime.Instance, facts: TextFacts) Style {
        return .{ .facts = facts, .skips_contents = maySkip(facts) and skipsContents(element, facts) };
    }

    fn maySkip(facts: TextFacts) callconv(hot) bool {
        return facts.contents_hidden or facts.contents_auto or facts.pictured;
    }

    /// CSS Content 3 1.1: whether `element` has a picture in the place of what is in it, whose "normal contents are suppressed" (GitHub #1437).
    fn showsPicture(element: *runtime.Instance, facts: TextFacts) bool {
        return facts.pictured and facts.box != .contents and dom.style.generated_pictures.isTakenBy(element);
    }

    /// Whether the contents of `element`, whose `content-visibility` is no `visible` by `facts`, or whose `content` is a picture, are skipped: `auto` skips them while nobody
    /// sees the element, and neither skips every box's (CSS Contain 2 section 4). (Asked of such an element alone, and out of the walk.)
    noinline fn skipsContents(element: *runtime.Instance, facts: TextFacts) bool {
        if (showsPicture(element, facts)) return true;
        if (!facts.contents_hidden and !facts.contents_auto) return false;
        return (facts.contents_hidden or dom.style.content_visibility.isIrrelevant(element)) and dom.style.content_visibility.applies(element, facts.display());
    }
};

const Token = union(enum) {
    nothing,
    required: struct { count: u2, word_boundary: bool = true },
    literal: u8,
    open_atomic,
    close_atomic,
    context_break: bool,
    text: TextRun,
};

/// A Text's string in the list: its bytes and what CSS processes them with.
const TextRun = struct {
    bytes: []const u8,
    whitespace: Whitespace,
    transform: TextTransform = .{},
    language: []const u8 = "",
    visible: bool = true,
    owned: bool = false,
};

/// A frame index, or none (GitHub #669: a u32 where an optional usize took
/// sixteen bytes; a walk's frames are its open elements).
const no_frame = std.math.maxInt(u32);

/// A list entry's index, or none: a separator not placed, or decided.
const no_entry = std.math.maxInt(u32);

const Frame = struct {
    node: *NodeBase,
    style: Style,
    next_child: ?*NodeBase,
    flags: Flags = .{},
    /// The frames of the nearest table and row around it.
    table: u32 = no_frame,
    row: u32 = no_frame,
    /// Its element's entry in the walk's style reader's lineage, where its
    /// children's reads start (TreeStyleReader.walkChild), or none.
    entry: u32 = no_entry,
    /// As a cell or row (`flags.suffix`): the frame its separator goes to.
    suffix_context: u32 = 0,
    /// As a cell's or row's context (`flags.separators`): the separator
    /// placed after its last row and its last cell, not decided yet
    /// (`placeSeparator`).
    last_row_end: u32 = no_entry,
    last_cell_end: u32 = no_entry,
    /// HTML's language of the element (its own lang, else its parent's),
    /// found when a text run's transform first reads it (`frameLanguage`,
    /// `flags.language_known`).
    language: []const u8 = "",
    used_user_select: UserSelect = .text,

    const Flags = packed struct(u16) {
        // What closing the element does (`closes`), first.
        breaks: u2 = 0,
        atomic: bool = false,
        context_break: bool = false,
        suffix: enum(u2) { none, cell, row } = .none,
        /// A separator waits in it, or did (`last_row_end`, `last_cell_end`).
        separators: bool = false,
        /// Rules make an ::after for it (`generated`).
        generates_after: bool = false,

        word_boundary: bool = true,
        text_allowed: bool = true,
        /// `next_child` is the one child rendered: a closed details' summary.
        only_child: bool = false,
        selection: enum(u2) { none, select, optgroup } = .none,
        language_known: bool = false,
        _: u2 = 0,

        /// Whether closing the element adds anything to the text: nothing
        /// for an inline box, one test for it.
        inline fn closes(self: Flags) bool {
            return @as(u16, @bitCast(self)) & 0xff != 0;
        }
    };
};

/// Capitalize's word context: an element boundary or hidden text does not end a word, and a required line break that is a word boundary, an atomic
/// inline, a tab or a newline does.
const WordState = infra.letter_case.WordState;

/// What an element's box adds around its contents before its table role
/// and its contents are read (HTML 3.2.7 steps 8-9; CSS Text's whitespace
/// contexts): its required breaks or a hidden box's context break, an
/// atomic inline's edges, and the select context below it.
const Decision = struct {
    breaks: u2 = 0,
    atomic: bool = false,
    context_break: bool = false,
    word_boundary: bool = true,
    selection: @FieldType(Frame.Flags, "selection") = .none,
    /// The element adds no frame: an optgroup inside a select's optgroup.
    skip: bool = false,
};

/// CSS Text 4 §2.1.1: out-of-flow boundaries do not split words, even
/// though HTML emits required line breaks around their boxes. WebKit
/// previousCharacter and Gecko CanTextCrossFrameBoundary include floats
/// here (browser majority; no newer spec, Q13).
inline fn wordBoundary(facts: TextFacts, parent: ?*const Frame) bool {
    if (facts.out_of_flow) return false;
    return !facts.floating or (parent != null and parent.?.style.facts.flex_or_grid);
}

/// The element's Decision: `has_parent` is false for the collection's root,
/// `used_user_select` its used value (the bounded walk's; `.text` else).
fn decide(kind: Kind, style: Style, parent: ?*const Frame, has_parent: bool, used_user_select: UserSelect, comptime bounded: bool) Decision {
    const facts = style.facts;
    var d: Decision = .{
        .word_boundary = wordBoundary(facts, parent),
        .selection = if (parent) |p| p.flags.selection else .none,
    };
    const visible = facts.visible and (!bounded or (style.selectable and used_user_select != .none));
    const has_box = visible and facts.box != .contents;
    const option = kind == .option;
    const optgroup = kind == .optgroup;
    const select = kind == .select;
    const block_level = facts.block or facts.isInternal(.table_caption);
    // HTML step 3's synthetic select boxes. Arbitrary wrappers are
    // traversed for option descendants but do not contribute own text.
    if (d.selection == .optgroup and optgroup) {
        d.skip = true;
        return d;
    }
    if (select) d.selection = .select;
    if (optgroup and d.selection != .none) d.selection = .optgroup;
    const selected_wrapper = parent != null and parent.?.flags.selection != .none and !option and !optgroup;
    if (has_box and !selected_wrapper) {
        if (select) {
            // The select's synthetic box is inline, regardless of the
            // widget's actual display mode.
        } else if (option or optgroup) {
            d.breaks = if (has_parent) 1 else 0;
        } else if (has_parent) {
            // Steps 8-9. A paragraph's two breaks subsume a block's one.
            if (kind == .p) {
                d.breaks = 2;
            } else if (block_level) {
                d.breaks = 1;
            }
        }
        // CSS atomic inlines are independent whitespace contexts. Their
        // presence also preserves an outer space on either side, even
        // when the element's own text is empty (e.g. an img).
        d.atomic = has_parent and d.breaks == 0 and !select and !option and !optgroup and
            (kind.ignoresChildren() or facts.atomic);
    }
    // A hidden box still participates in CSS text processing, even
    // though HTML collection contributes none of its own strings or
    // required breaks. Its visible descendants remain collectible.
    if (!visible and facts.box != .contents and !selected_wrapper and !select and has_parent) {
        d.context_break = block_level or option or optgroup;
        d.atomic = !d.context_break and (kind.ignoresChildren() or facts.atomic);
    }
    return d;
}

/// How a walk reads its elements' styles: one of these for all of it.
const Reads = enum {
    /// innerText's with nothing prepared, from its elements' caches
    /// (GitHub #598, dom.style.engine.provenWalk).
    /// An element that rules make a ::before or an ::after for ends it
    /// (`error.Generates`).
    unprepared,
    /// The same, in a document where such an element was met.
    generating,
    /// innerText's through its reader.
    reader,
    /// Selection's, between two boundaries (`Collector.range`), through its
    /// reader.
    bounded,

    fn isUnprepared(self: Reads) bool {
        return self == .unprepared or self == .generating;
    }
};

const Collector = struct {
    allocator: Allocator,
    /// The list: every item, for the bounded walk (Selection) and for the
    /// stream's reference (`listText`); in innerText's stream, only the items
    /// from its earliest undecided table separator on (`placeSeparator`).
    tokens: std.ArrayList(Token) = .empty,
    frames: std.ArrayList(Frame) = .empty,
    /// `frames` is in its caller's buffer (`Buffers`), not on the heap.
    frames_lent: bool = false,
    // Only the bounded specialization fills this parallel array. Keeping
    // it separate preserves the ordinary innerText token size and traversal.
    range: ?TextRange = null,
    spans: std.ArrayList(TextSpan) = .empty,
    current_span: TextSpan = .{},
    /// The reader the collection's scope reads through (ReadScope.reader),
    /// which its elements' styles are read from directly; null: each read
    /// finds it (an inert scope).
    reader: ?*dom.style.engine.TreeStyleReader = null,
    /// innerText's answer, which the walk streams into (GitHub #669); null:
    /// the walk keeps every item in `tokens`.
    result: ?*TextResult = null,
    /// The stream's table separators placed and not decided yet.
    pending: u32 = 0,
    /// The stream's capitalize context.
    word: WordState = .{},
    /// A transformed run's code points (`transformRun`).
    points: std.ArrayList(u21) = .empty,
    /// The items the list kept (Stats.tokens).
    kept: usize = 0,
    /// The styles the reader answers hold by the document's proof (GitHub
    /// #669 B1): each is read by pointer from its cache
    /// (TreeStyleReader.provenStyle).
    proven: bool = false,
    /// Where an unprepared walk finds its elements' styles.
    styles: ?dom.style.engine.WalkedStyles = null,
    /// Where a walk finds its elements' names, from their nodes; null in a
    /// collector no walk runs in (tests).
    elements: ?dom.element_data.NodeReader = null,
    /// The walk asked for more than its elements' styles: a slot's
    /// rendering (TreeStyleReader.endWalk).
    asked_slots: bool = false,

    fn deinit(self: *Collector) void {
        for (self.tokens.items) |token| {
            if (token == .text and token.text.owned) self.allocator.free(token.text.bytes);
        }
        self.tokens.deinit(self.allocator);
        if (!self.frames_lent) self.frames.deinit(self.allocator);
        self.spans.deinit(self.allocator);
        self.points.deinit(self.allocator);
    }

    /// Room for one more open element. A list in its caller's buffer that
    /// filled it moves to the heap: the buffer is no allocation to grow.
    noinline fn grow(self: *Collector) !void {
        if (!self.frames_lent) return self.frames.ensureUnusedCapacity(self.allocator, 1);
        var moved: std.ArrayList(Frame) = try .initCapacity(self.allocator, 4 * self.frames.capacity);
        moved.appendSliceAssumeCapacity(self.frames.items);
        self.frames = moved;
        self.frames_lent = false;
    }

    /// `token` kept in the list.
    fn emit(self: *Collector, token: Token) !void {
        try self.tokens.append(self.allocator, token);
        self.kept += 1;
    }

    /// The walk's item `token`: into the stream's result when no separator
    /// before it waits, else kept in the list (with its range span when
    /// bounded).
    inline fn emitForRange(self: *Collector, comptime bounded: bool, token: Token) !void {
        if (!bounded) if (self.result) |result| if (self.pending == 0) {
            try self.stream(result, token);
            if (token == .text and token.text.owned) self.allocator.free(token.text.bytes);
            return;
        };
        if (bounded) try self.spans.append(self.allocator, self.current_span);
        errdefer if (bounded) {
            _ = self.spans.pop();
        };
        try self.emit(token);
    }

    /// One item into the stream's result in the list's order: steps 4-7's
    /// fold (TextResult.apply), after text-transform (`transformRun`) and the
    /// capitalize context each item moves - the list's `transformText` pass,
    /// item by item.
    inline fn stream(self: *Collector, result: *TextResult, token: Token) !void {
        switch (token) {
            .text => |text| {
                if (text.visible and transforms(text.transform)) {
                    const mapped = try self.transformRun(&self.word, text, null);
                    defer self.allocator.free(mapped);
                    if (builtin.mode == .debug) result.steps += self.points.items.len;
                    return result.textRun(mapped, text.whitespace, true);
                }
                self.word.advance(text.bytes);
            },
            .required => |boundary| if (boundary.word_boundary) self.word.boundary(),
            .context_break => |word_boundary| if (word_boundary) self.word.boundary(),
            // A tab or a newline: no word character. An atomic inline stands in a line as a letter that is in no word, U+FFFC.
            .literal, .open_atomic, .close_atomic => self.word.boundary(),
            .nothing => {},
        }
        try result.apply(token);
    }

    /// `stream` of the walk's own text `bytes`, in frame `index`, by the facts of
    /// the style that it has: with no item of the list made for it.
    inline fn streamText(self: *Collector, result: *TextResult, bytes: []const u8, facts: TextFacts, index: usize) !void {
        if (facts.visible and facts.transforms()) return self.streamTransformed(result, bytes, facts, index);
        self.word.advance(bytes);
        try result.textRun(bytes, facts.whitespace, facts.visible);
    }

    noinline fn streamTransformed(self: *Collector, result: *TextResult, bytes: []const u8, facts: TextFacts, index: usize) !void {
        const transform = facts.transform();
        const change: enum { upper, lower, other } = if (transform.full_width or transform.full_size_kana) .other else switch (transform.case) {
            .uppercase => .upper,
            .lowercase => .lower,
            else => .other,
        };
        // The letters of ASCII have their other case where they stand in the
        // answer: each is one byte in either. Turkish and Azeri have another "I"
        // for "i", and another "i" for "I", which are not ASCII.
        if (change != .other and (text_runs.isAsciiWithout(bytes, 'i') or (text_runs.isAscii(bytes) and !hasOwnI(self.frameLanguage(index))))) {
            self.word.advance(bytes);
            const from = result.bytes.items.len;
            try result.textRun(bytes, facts.whitespace, true);
            // (A space that waited may have come before a mark at the end of
            // the text before: `from` is inside that mark then, and no letter.)
            for (result.bytes.items[from..]) |*byte| byte.* = if (change == .upper) std.ascii.toUpper(byte.*) else std.ascii.toLower(byte.*);
            return;
        }
        try self.stream(result, .{ .text = .{ .bytes = bytes, .whitespace = facts.whitespace, .transform = transform, .language = self.frameLanguage(index) } });
    }

    /// Whether `language` has another capital for "i" than most.
    fn hasOwnI(language: []const u8) bool {
        return infra.unicode_case.map(&.{'i'}, 0, .upper, language).points[0] != 'I';
    }

    /// The kept items, in order, into the stream's result: the list emptied.
    fn flush(self: *Collector, result: *TextResult) !void {
        for (self.tokens.items) |token| try self.stream(result, token);
        for (self.tokens.items) |token| {
            if (token == .text and token.text.owned) self.allocator.free(token.text.bytes);
        }
        self.tokens.clearRetainingCapacity();
    }

    /// A table separator's place (steps 7-8: a tab after a cell, a newline
    /// after a row, unless it is the last in its context), as an empty list
    /// item its index names: the next cell or row in its context makes it a
    /// tab or a newline, and the context's end leaves it empty. Blink
    /// (LayoutObject::NextSibling, ShouldEmitNewlineForTableRow) and Gecko
    /// (IsLastCellOfRow, IsLastRowOfRowGroup) look ahead in their layout
    /// trees; Crane has none, so the stream keeps the items from here on in
    /// the list until every placed separator is decided.
    fn placeSeparator(self: *Collector, comptime bounded: bool) !u32 {
        const marker: u32 = @intCast(self.tokens.items.len);
        if (bounded) try self.spans.append(self.allocator, self.current_span);
        errdefer if (bounded) {
            _ = self.spans.pop();
        };
        try self.emit(.nothing);
        if (self.result != null) self.pending += 1;
        return marker;
    }

    /// Separator `marker` decided: `byte` when a cell or row followed it in
    /// its context, else empty. The stream's kept items go into its result
    /// once no separator waits.
    fn decideSeparator(self: *Collector, marker: u32, byte: ?u8) !void {
        if (byte) |b| self.tokens.items[marker] = .{ .literal = b };
        const result = self.result orelse return;
        self.pending -= 1;
        if (self.pending == 0) try self.flush(result);
    }

    const Suffix = @FieldType(Frame.Flags, "suffix");

    /// Where `frame`, a context, keeps its waiting separator of `kind`:
    /// none, when it had no separator yet.
    fn separatorIn(frame: *Frame, kind: Suffix) *u32 {
        if (!frame.flags.separators) {
            frame.last_row_end = no_entry;
            frame.last_cell_end = no_entry;
            frame.flags.separators = true;
        }
        return switch (kind) {
            .cell => &frame.last_cell_end,
            .row => &frame.last_row_end,
            .none => invariant.fail(@src(), "a separator follows a cell or a row"),
        };
    }

    /// The separator after `context`'s last cell or row is `marker` (or none,
    /// after a hidden one). One a nested cell or row placed in the same
    /// context before it stays empty.
    fn setSeparator(self: *Collector, context: u32, kind: Suffix, marker: u32) !void {
        const slot = separatorIn(&self.frames.items[context], kind);
        const replaced = slot.*;
        slot.* = marker;
        if (replaced != no_entry) try self.decideSeparator(replaced, null);
    }

    /// The cell or row starting in `context`: the separator after the last
    /// one there is `byte`.
    fn followSeparator(self: *Collector, context: u32, kind: Suffix, byte: u8) !void {
        const slot = separatorIn(&self.frames.items[context], kind);
        const marker = slot.*;
        slot.* = no_entry;
        if (marker != no_entry) try self.decideSeparator(marker, byte);
    }

    /// The language of frame `index`'s element: its own (`ownLanguage`),
    /// else its parent's - the frame below it, or, for the first frame, the
    /// one HTML inherits from its ancestors (`inheritedLanguage`). Found once
    /// per frame, when a text run's transform first reads it.
    fn frameLanguage(self: *Collector, index: usize) []const u8 {
        if (self.frames.items[index].flags.language_known) return self.frames.items[index].language;
        const node = self.frames.items[index].node;
        const own = if (instanceOf(node)) |element| ownLanguage(element) else null;
        const language = own orelse if (index > 0) self.frameLanguage(index - 1) else inheritedLanguage(node);
        self.frames.items[index].language = language;
        self.frames.items[index].flags.language_known = true;
        return language;
    }

    fn collect(self: *Collector, root: *NodeBase, comptime reads: Reads) !void {
        try self.enter(root, null, reads);
        try self.collectFrames(reads);
    }

    fn collectFrames(self: *Collector, comptime reads: Reads) !void {
        const bounded = reads == .bounded;
        while (self.frames.items.len > 0) {
            const index = self.frames.items.len - 1;
            // The open element; no frame is added before `enter` below.
            const top = &self.frames.items[index];
            if (top.next_child) |child| {
                top.next_child = if (top.flags.only_child) null else child.next_sibling;
                // HTML collection uses DOM children, never shadow-tree
                // expansion. Unassigned light children produce no text box.
                var assigned_text_style: ?Style = null;
                var assigned_user_select: ?UserSelect = null;
                if (top.node.is_shadow_host) {
                    // The slot's rendering is asked, not its style alone.
                    if (comptime reads.isUnprepared()) return error.NotProven;
                    self.asked_slots = true;
                    const slottable = dom.slot_helpers.slottable(child) orelse continue;
                    const slot = slottable.state.assignedSlot() orelse continue;
                    const slot_element = instanceOf(slot) orelse continue;
                    // A slot hidden by display:none (including an ancestor)
                    // produces no boxes for either assigned Text or elements.
                    if (!try rootParticipates(slot_element, slot)) continue;
                    if (child.node_type == NodeBase.TEXT_NODE) {
                        // CSS Shadow 1 §4.1: Text inherits from its assigned
                        // slot. This resolves the visited Text's inheritance
                        // parent; it does not collect the shadow tree.
                        assigned_text_style = (try Style.readWith(self.reader, slot_element, bounded)) orelse continue;
                        if (assigned_text_style.?.skips_contents) continue;
                        if (bounded) assigned_user_select = usedUserSelect(slot_element, assigned_text_style.?.user_select, try inheritedUserSelect(slot));
                    }
                }
                if (isText(child)) {
                    if (!top.flags.text_allowed or top.flags.selection != .none) continue;
                    // From its node: it is in the tree the walk goes down.
                    const data = dom.character_data.Data.ofLeaf(child).getData();
                    const text_style = if (comptime reads.isUnprepared()) top.style else assigned_text_style orelse top.style;
                    const facts = text_style.facts;
                    // CSS Tables suppresses whitespace-only anonymous table
                    // children, including when white-space is preserved.
                    if (facts.table_container and allCssWhitespace(data)) continue;
                    if (!bounded) if (self.result) |result| if (self.pending == 0) {
                        try self.streamText(result, data, facts, index);
                        continue;
                    };
                    if (bounded) self.current_span = self.range.?.textSpan(child, data);
                    try self.emitForRange(bounded, .{
                        .text = .{
                            .bytes = data,
                            .whitespace = facts.whitespace,
                            .transform = facts.transform(),
                            // Only a transform reads it (`transformRun`).
                            .language = if (facts.transforms()) self.frameLanguage(index) else "",
                            // Keep CSS whitespace context while omitting the
                            // unselectable run, as Blink's TextIterator does.
                            .visible = facts.visible and (!bounded or (text_style.selectable and
                                (assigned_user_select orelse top.used_user_select) != .none)),
                        },
                    });
                } else if (child.node_type == NodeBase.ELEMENT_NODE) {
                    try self.enter(child, index, reads);
                }
            } else {
                if (bounded or top.flags.closes()) {
                    if (reads != .unprepared and top.flags.generates_after) {
                        if (bounded) self.current_span = self.range.?.boundarySpan(top.node, true);
                        try self.generated(top.node, "after", reads);
                    }
                    try self.close(index, bounded);
                }
                // The frame is done with: dropped without pop's copy and its
                // undefined fill (0xaa bytes in ReleaseSafe; GitHub #655).
                self.frames.items.len -= 1;
            }
        }
    }

    /// What frame `index` adds after its element's contents.
    inline fn close(self: *Collector, index: usize, comptime bounded: bool) !void {
        // Read in place: nothing below adds a frame.
        const frame = &self.frames.items[index];
        if (bounded) self.current_span = self.range.?.boundarySpan(frame.node, true);
        // The separators after its last cell and row as a context: no cell
        // or row followed them in it.
        if (frame.flags.separators) {
            if (frame.last_cell_end != no_entry) try self.decideSeparator(frame.last_cell_end, null);
            if (frame.last_row_end != no_entry) try self.decideSeparator(frame.last_row_end, null);
        }
        if (frame.flags.suffix != .none) {
            const visible = frame.style.facts.visible and (!bounded or (frame.style.selectable and frame.used_user_select != .none));
            const marker = if (visible) try self.placeSeparator(bounded) else no_entry;
            try self.setSeparator(frame.suffix_context, frame.flags.suffix, marker);
        }
        if (frame.flags.atomic) try self.emitForRange(bounded, .close_atomic);
        if (frame.flags.breaks > 0) try self.emitForRange(bounded, .{ .required = .{ .count = frame.flags.breaks, .word_boundary = frame.flags.word_boundary } });
        if (frame.flags.context_break) try self.emitForRange(bounded, .{ .context_break = frame.flags.word_boundary });
    }

    /// An element of the walk: its style read, its frame made and, for the
    /// ordinary element, its edges emitted here (GitHub #669 B2: inline in
    /// the walk's loop, where nearly every element ends); every other one
    /// takes the whole chain (`enterChain`, out of line).
    inline fn enter(self: *Collector, node: *NodeBase, parent_index: ?usize, comptime reads: Reads) !void {
        const bounded = reads == .bounded;
        const style: Style = switch (reads) {
            // GitHub #598: from its node, its instance not asked.
            // (Whether what is in it is skipped is `enterChain`'s to ask: one that may skip it is not ordinary.)
            .unprepared, .generating => .{ .facts = self.styles.?.textFacts(node) orelse return error.NotProven },
            .bounded, .reader => style: {
                const element = instanceOf(node) orelse return;
                break :style (try if (self.proven)
                    Style.readProven(self.reader.?, element, node, bounded)
                else if (parent_index) |index|
                    Style.readChildWith(self.reader, element, node, &self.frames.items[index], bounded)
                else
                    Style.readWith(self.reader, element, bounded)) orelse return;
            },
        };
        // Steps 1-3: a display:none subtree has no rendered descendants.
        if (style.facts.box == .none) return;
        const data = self.elements.?.viewOf(node);
        // (A legend takes the whole chain: one that is asked for here is one value more in this loop, and the node goes to the stack for it.)
        const kind = kindAt(node, data.name);
        const facts = style.facts;
        if (kind == .audio and !dom.element_data.hasAttribute(data, "controls")) return;
        if (bounded) self.current_span = self.range.?.boundarySpan(node, false);
        const childless = kind.ignoresChildren();
        const empty = childless or kind == .wbr;
        // One with nothing in it, or one text, as most that have no element in
        // them (GitHub #1147). (The list that a Debug build holds this walk
        // against has a frame made for each.)
        if (!bounded and self.result != null and facts.ordinary and (kind == .other or empty or kind == .p) and !facts.transforms()) if (parent_index) |index| {
            const holder = &self.frames.items[index];
            const only = if (empty) null else node.firstChild();
            if (holder.flags.selection == .none and !node.is_shadow_host and (only == null or (only.?.next_sibling == null and isText(only.?))))
                return self.leaf(only, facts, kind, childless, wordBoundary(facts, holder));
        };
        // The frame is made in place (GitHub #669: built aside and appended,
        // it was copied twice), with room made first so that the parent's
        // stays where it is; an element that adds no frame drops it.
        if (self.frames.items.len == self.frames.capacity) try self.grow();
        const parent: ?*const Frame = if (parent_index) |index| &self.frames.items[index] else null;
        const own_index: u32 = @intCast(self.frames.items.len);
        const frame = self.frames.addOneAssumeCapacity();
        // What every element's frame holds. The rest - a cell's or a row's
        // fields, the language, a selection's user-select - is written where
        // it is first asked for (`Frame.Flags` says whether it was).
        frame.node = node;
        frame.style = style;
        frame.next_child = node.firstChild();
        frame.flags = .{};
        frame.table = if (parent) |p| p.table else no_frame;
        frame.row = if (parent) |p| p.row else no_frame;
        // Its children's reads start at its entry (a proven walk reads no
        // lineage).
        frame.entry = no_entry;
        if (comptime !reads.isUnprepared()) if (!self.proven) if (self.reader) |r| if (r.lastEntry()) |k| {
            frame.entry = @intCast(k);
        };
        // GitHub #669: the ordinary element - no table box, no select,
        // option, optgroup, br or details, not inside a select, contents not
        // skipped - adds at most a block's required breaks or an atomic
        // inline's edges, which its display (and, for a replaced or embedded
        // element or a paragraph, its kind) alone decides, and in a menu that
        // is closed a block's context break. Every other element takes the
        // whole chain below; Debug builds take it for this one too and check
        // the two agree.
        if (!bounded and facts.ordinary and (kind == .other or childless or kind == .p) and (parent == null or parent.?.flags.selection == .none)) {
            // The replaced and embedded elements render no child text.
            if (childless) frame.next_child = null;
            if (parent_index != null) {
                if (facts.visible and (facts.block or kind == .p)) {
                    const word_boundary = wordBoundary(facts, parent);
                    const count: u2 = if (kind == .p) 2 else 1;
                    frame.flags.breaks = count;
                    frame.flags.word_boundary = word_boundary;
                    try self.emitForRange(false, .{ .required = .{ .count = count, .word_boundary = word_boundary } });
                } else if (facts.block) {
                    const word_boundary = wordBoundary(facts, parent);
                    frame.flags.context_break = true;
                    frame.flags.word_boundary = word_boundary;
                    try self.emitForRange(false, .{ .context_break = word_boundary });
                } else if (childless or facts.atomic) {
                    // A replaced element is an atomic inline whatever its
                    // inner display.
                    frame.flags.atomic = true;
                    try self.emitForRange(false, .open_atomic);
                }
            }
            if (builtin.mode == .debug) {
                const chain = decide(kind, style, parent, parent_index != null, .text, false);
                invariant.assert(!chain.skip and chain.context_break == frame.flags.context_break and chain.selection == .none and
                    chain.breaks == frame.flags.breaks and chain.atomic == frame.flags.atomic and
                    ((frame.flags.breaks == 0 and !frame.flags.context_break) or chain.word_boundary == frame.flags.word_boundary), @src());
            }
            return;
        }
        if (facts.generates_before or facts.generates_after) return if (reads == .unprepared) error.Generates else self.enterGenerating(node, style, data, kind, parent_index, own_index, reads);
        return self.enterChain(node, style, data, kind, parent_index, own_index, bounded);
    }

    /// `enterChain` of an element that rules make a ::before or an ::after for. They are no text that anybody asks for, but stand in the line with it: a space beside one
    /// is neither at the line's start nor at its end (GitHub #2573; Chrome 160, Firefox 162 and Safari 27.3).
    noinline fn enterGenerating(self: *Collector, node: *NodeBase, style: Style, data: dom.element_data.View, kind: Kind, parent_index: ?usize, own_index: u32, comptime reads: Reads) !void {
        try self.enterChain(node, style, data, kind, parent_index, own_index, reads == .bounded);
        // What shows no children of its own makes none, and a select's options have another text than their boxes.
        if (self.frames.items.len <= own_index or kind.showsNoChildren() or kind == .option) return;
        const frame = &self.frames.items[own_index];
        if (frame.style.skips_contents or frame.flags.selection != .none) return;
        frame.flags.generates_after = style.facts.generates_after;
        if (style.facts.generates_before) try self.generated(node, "before", reads);
    }

    /// The box of the pseudo-element `name` of `node` is next in the line, if it is in one: a text that is not collected, or an atomic inline.
    noinline fn generated(self: *Collector, node: *NodeBase, comptime name: []const u8, comptime reads: Reads) !void {
        if (comptime reads.isUnprepared()) return self.generatedOf(self.styles.?.pseudo(node, name) orelse return error.NotProven, false);
        const held = (try dom.style.computedStyle(instanceOf(node) orelse return, name)) orelse return;
        defer held.release();
        return self.generatedOf(held.style, reads == .bounded);
    }

    /// `generated` of one whose style is `style`.
    fn generatedOf(self: *Collector, style: *const css.computed_style.ComputedStyle, comptime bounded: bool) !void {
        const facts: TextFacts = .of(style);
        const content = style.at(.content);
        if (content.* != .content or facts.box == .none or facts.out_of_flow or facts.floating or facts.block) return;
        if (facts.atomic) {
            try self.emitForRange(bounded, .open_atomic);
            return self.emitForRange(bounded, .close_atomic);
        }
        var written: std.ArrayList(u8) = .empty;
        errdefer written.deinit(self.allocator);
        const items = content.content.items[0 .. content.content.alternate orelse content.content.items.len];
        // (What a counter says is not asked, nor which quotation mark it is, or picture: something that is no space, and no letter of a word.)
        for (items) |item| try written.appendSlice(self.allocator, if (item.kind == .text) item.text else "\u{201C}");
        if (written.items.len == 0) return;
        const bytes = try written.toOwnedSlice(self.allocator);
        errdefer self.allocator.free(bytes);
        try self.emitForRange(bounded, .{ .text = .{ .bytes = bytes, .whitespace = facts.whitespace, .visible = false, .owned = true } });
    }

    /// `enter` of an ordinary element that has nothing in it but `only`, a text:
    /// what its box adds before and after, and the text between, with no frame.
    inline fn leaf(self: *Collector, only: ?*NodeBase, facts: TextFacts, kind: Kind, childless: bool, word_boundary: bool) !void {
        if (facts.visible and (facts.block or kind == .p)) {
            const count: u2 = if (kind == .p) 2 else 1;
            try self.emitForRange(false, .{ .required = .{ .count = count, .word_boundary = word_boundary } });
            const text = only orelse return;
            try self.leafText(text, facts);
            try self.emitForRange(false, .{ .required = .{ .count = count, .word_boundary = word_boundary } });
        } else if (facts.block) {
            try self.emitForRange(false, .{ .context_break = word_boundary });
            const text = only orelse return;
            try self.leafText(text, facts);
            try self.emitForRange(false, .{ .context_break = word_boundary });
        } else if (childless or facts.atomic) {
            try self.emitForRange(false, .open_atomic);
            if (only) |text| try self.leafText(text, facts);
            try self.emitForRange(false, .close_atomic);
        } else if (only) |text| try self.leafText(text, facts);
    }

    /// The text of a `leaf`, which no transform changes.
    inline fn leafText(self: *Collector, node: *NodeBase, facts: TextFacts) !void {
        const data = dom.character_data.Data.ofLeaf(node).getData();
        if (self.pending == 0) {
            self.word.advance(data);
            return self.result.?.textRun(data, facts.whitespace, facts.visible);
        }
        try self.emit(.{ .text = .{ .bytes = data, .whitespace = facts.whitespace, .visible = facts.visible } });
    }

    inline fn isText(node: *const NodeBase) bool {
        return node.node_type == NodeBase.TEXT_NODE or node.node_type == NodeBase.CDATA_SECTION_NODE;
    }

    /// `enter` for an element the ordinary path does not decide: its frame
    /// (the last) made, its table and row copied from its parent's.
    noinline fn enterChain(self: *Collector, node: *NodeBase, own_style: Style, data: dom.element_data.View, named: Kind, parent_index: ?usize, own_index: u32, comptime bounded: bool) !void {
        var style = own_style;
        var kind = named;
        if (named == .legend) {
            // The rendered legend of a fieldset is a block, whatever its style says. Otherwise a legend is as any other element.
            kind = .other;
            if (!style.facts.block and style.facts.box != .contents and dom.style.rendered_legend.isRendered(node)) style.facts = style.facts.blockified();
        }
        // A formula that is a block of the page (MathML Core 2.1.1), and nothing in it: `block math` is no more than the other of its parts' displays.
        if (style.facts.inner == .math and style.facts.box == .normal and style.facts.outer == .block and data.name.is(.mathml, "math")) style.facts.block = true;
        const element = instanceOf(node) orelse {
            self.frames.items.len -= 1;
            return;
        };
        if (Style.maySkip(style.facts)) style.skips_contents = Style.skipsContents(element, style.facts);
        // (It stands as an img does.)
        if (style.facts.pictured and style.facts.box == .normal and style.facts.outer == .inline_ and Style.showsPicture(element, style.facts)) style.facts.atomic = true;
        const facts = style.facts;
        const parent: ?*const Frame = if (parent_index) |index| &self.frames.items[index] else null;
        const frame = &self.frames.items[own_index];
        frame.style = style;
        if (bounded) {
            const inherited = if (parent != null and parentElement(node) == parent.?.node)
                parent.?.used_user_select
            else
                try inheritedUserSelect(node);
            frame.used_user_select = usedUserSelect(element, style.user_select, inherited);
        }
        const used_user_select: UserSelect = if (bounded) frame.used_user_select else .text;
        const option = kind == .option;
        // Chrome 151/Safari 27 expose no Selection text for select-owned
        // options in either widget mode; Firefox 158 agrees for size=1.
        // Integrator's 2026-10-22 Q21 probe. This does not affect innerText
        // or Range.toString, nor add Firefox's minority option UA style.
        if (bounded and option and @import("forms/select_picker.zig").ownerSelect(element) != null) {
            self.frames.items.len -= 1;
            return;
        }
        const decided = decide(kind, style, parent, parent_index != null, used_user_select, bounded);
        if (decided.skip) {
            self.frames.items.len -= 1;
            return;
        }
        // The language is found when a text run's transform reads it
        // (`frameLanguage`): an attribute search per element otherwise.
        frame.flags.text_allowed = kind != .svg;
        frame.flags.word_boundary = decided.word_boundary;
        frame.flags.selection = decided.selection;
        frame.flags.breaks = decided.breaks;
        frame.flags.context_break = decided.context_break;
        frame.flags.atomic = decided.atomic;
        // A box's breaks, or a hidden box's context break, then an atomic
        // inline's opening edge (never both a break and a context break).
        if (decided.breaks > 0) try self.emitForRange(bounded, .{ .required = .{ .count = decided.breaks, .word_boundary = decided.word_boundary } });
        if (decided.context_break) try self.emitForRange(bounded, .{ .context_break = decided.word_boundary });
        if (decided.atomic) try self.emitForRange(bounded, .open_atomic);
        if (facts.box == .normal and facts.inner == .table) {
            frame.table = own_index;
            frame.row = no_frame;
        }
        if (facts.isInternal(.table_row)) {
            if (parent_index) |pi| {
                const context: u32 = if (frame.table != no_frame) frame.table else @intCast(pi);
                try self.followSeparator(context, .row, '\n');
                frame.flags.suffix = .row;
                frame.suffix_context = context;
            }
            frame.row = own_index;
        }
        if (facts.isInternal(.table_cell)) {
            if (parent_index) |pi| {
                const context: u32 = if (frame.row != no_frame) frame.row else if (frame.table != no_frame) frame.table else @intCast(pi);
                try self.followSeparator(context, .cell, '\t');
                frame.flags.suffix = .cell;
                frame.suffix_context = context;
            }
            // A cell starts a new text line even though its separator is a tab.
            if (!frame.flags.atomic) {
                frame.flags.atomic = true;
                try self.emitForRange(bounded, .open_atomic);
            }
        }
        const visible = facts.visible and (!bounded or (style.selectable and used_user_select != .none));
        const has_box = visible and facts.box != .contents;
        if (style.skips_contents) {
            // CSS Contain 2 section 4: its own box remains; none of its
            // skipped descendants contributes rendered text.
            frame.next_child = null;
        } else if (has_box and option) {
            // Blink/WebKit's longstanding option-text mechanism (HTML#3797):
            // the label attribute is ignored, nested blocks add no breaks.
            if (bounded) {
                // Preserve DOM positions while collecting the option's
                // HTML-aware descendant text; the getter has already lost
                // that provenance after stripping/collapsing its whitespace.
                try self.collectOptionText(node);
            } else {
                var text = try interfaces.HTMLOptionElement.get_text(element);
                // The getter allocates in this option's context, which can
                // differ from the collector's context after adoption.
                defer text.deinit(element.ctx.allocator);
                const owned = try self.allocator.dupe(u8, text.asSlice());
                errdefer self.allocator.free(owned);
                try self.emitForRange(false, .{ .text = .{ .bytes = owned, .whitespace = .preserve, .owned = true } });
            }
            frame.next_child = null;
        } else if (kind.showsNoChildren()) {
            frame.next_child = null;
            // Step 5 applies to descendants only: a br root returns empty.
            if (parent_index != null and kind == .br and facts.box != .contents) {
                if (has_box) try self.emitForRange(bounded, .{ .literal = '\n' }) else try self.emitForRange(bounded, .{ .context_break = true });
            }
        } else if (kind == .details and !dom.element_data.hasAttribute(data, "open")) {
            // Closed details has only its first summary's rendered subtree.
            // Mark that one child below; sibling iteration stops after it.
            frame.next_child = firstSummary(node);
            frame.flags.only_child = true;
        }
    }

    fn collectOptionText(self: *Collector, root: *NodeBase) !void {
        // HTML get-HTML-aware-text-content steps 2-3, retaining the source
        // node of each run so partial ranges can use UTF-16 DOM offsets.
        // The shared TextResult performs stripping/collapsing. Form feed is
        // ASCII whitespace here although CSS Text ordinarily preserves it.
        var current = root.firstChild();
        while (current) |node| {
            var skip_children = false;
            if (instanceOf(node)) |instance| {
                if (node.node_type == NodeBase.TEXT_NODE or node.node_type == NodeBase.CDATA_SECTION_NODE) {
                    if (dom.character_data.dataOf(instance)) |data| {
                        self.current_span = self.range.?.textSpan(node, data);
                        const owned = std.mem.indexOfScalar(u8, data, 0x0c) != null;
                        const bytes = if (owned) try self.allocator.dupe(u8, data) else data;
                        errdefer if (owned) self.allocator.free(bytes);
                        if (owned) for (@constCast(bytes)) |*byte| {
                            if (byte.* == 0x0c) byte.* = ' ';
                        };
                        // Q21 probe: a body option gives C151="", F158="c",
                        // S27="abcd". With no majority, UI 4 §6.1's used
                        // user-select rule decides: "acd", restoring text
                        // explicitly selected inside a none descendant.
                        const selectable = selection_allowed: {
                            const parent_node = parentElement(node) orelse break :selection_allowed false;
                            const parent_element = instanceOf(parent_node) orelse break :selection_allowed false;
                            const parent_style = (try Style.read(parent_element, true)) orelse break :selection_allowed false;
                            const specified = parent_style.user_select;
                            const inherited = if (specified == .auto) try inheritedUserSelect(parent_node) else .text;
                            break :selection_allowed parent_style.selectable and usedUserSelect(parent_element, specified, inherited) != .none;
                        };
                        try self.emitForRange(true, .{ .text = .{ .bytes = bytes, .whitespace = .collapse, .owned = owned, .visible = selectable } });
                    }
                } else if (dom.node_creation.elementNames(instance)) |names| {
                    const ns = names.namespace orelse "";
                    skip_children = (std.mem.eql(u8, names.local_name, "script") and
                        (std.mem.eql(u8, ns, html_namespace) or std.mem.eql(u8, ns, svg_namespace))) or isHtml(instance, "img");
                }
            }
            if (!skip_children) if (node.firstChild()) |child| {
                current = child;
                continue;
            };
            var previous = node;
            while (previous != root and previous.next_sibling == null) previous = previous.parent_node orelse return;
            current = if (previous == root) null else previous.next_sibling;
        }
    }

    /// The list's text-transform pass (CSS Text 4 2.1): each visible
    /// transformed run mapped (`transformRun`), with the capitalize context
    /// every item before it in the list moves.
    fn transformText(self: *Collector) !void {
        return self.transformTextForRange(false);
    }

    fn transformTextForRange(self: *Collector, comptime bounded: bool) !void {
        const needs_transform = for (self.tokens.items) |token| {
            if (token == .text and token.text.visible and transforms(token.text.transform)) break true;
        } else false;
        if (!needs_transform) return;
        var word: WordState = .{};
        for (self.tokens.items, 0..) |*token, token_index| switch (token.*) {
            .text => |*text| {
                if (!text.visible or !transforms(text.transform)) {
                    word.advance(text.bytes);
                    continue;
                }
                const bytes = try self.transformRun(&word, text.*, if (bounded) &self.spans.items[token_index] else null);
                if (text.owned) self.allocator.free(text.bytes);
                text.bytes = bytes;
                text.owned = true;
            },
            .required => |boundary| if (boundary.word_boundary) word.boundary(),
            .context_break => |word_boundary| if (word_boundary) word.boundary(),
            .literal, .open_atomic, .close_atomic => word.boundary(),
            .nothing => {},
        };
    }

    /// CSS Text 4 2.1: `text` transformed, OWNED - the case transformation,
    /// then full-width, then full-size-kana - and `word` moved over its
    /// original code points. `span` (the bounded walk's, UTF-16 offsets into
    /// the original) is mapped onto the transformed run.
    fn transformRun(self: *Collector, word: *WordState, text: TextRun, span: ?*TextSpan) ![]u8 {
        // Browser majority, no newer spec: Blink LayoutText::
        // TransformAndSecureText -> ComputedStyle::ApplyTextTransform and
        // WebKit RenderText.cpp applyTextTransform case-map each original
        // Text separately. Only capitalize's word boundary sees preceding
        // inline text (WHATWG/CSS Text, ruling Q8): `word`.
        self.points.clearRetainingCapacity();
        var characters = infra.wtf8.codePoints(text.bytes);
        while (characters.next()) |cp| try self.points.append(self.allocator, cp);
        const points = self.points.items;
        var mapped: std.ArrayList(u8) = .empty;
        errdefer mapped.deinit(self.allocator);
        var source_units: usize = 0;
        var mapped_units: usize = 0;
        var mapped_start: ?usize = null;
        var mapped_end: ?usize = null;
        for (points, 0..) |cp, index| {
            const previous_mapped = mapped_units;
            const mapping = infra.letter_case.shown(points, index, text.transform.case, text.language, word);
            for (mapping.points[0..mapping.len]) |cased| {
                // CSS Text 4 2.1: the case transformation first, then
                // full-width, then full-size-kana. Stated: math-auto
                // (MathML Core 4.2) maps nothing here.
                var point = cased;
                // full-width maps the space that survives collapsing
                // (css-text text-transform-fullwidth-006), and these
                // tokens are not collapsed yet: collapsible white space
                // is left as it is. Stated: so the surviving space stays
                // U+0020, where Chrome and Safari give U+3000.
                if (text.transform.full_width and !((text.whitespace == .collapse or text.whitespace == .preserve_breaks) and isAsciiWhitespace(point))) point = infra.unicode_case.fullWidth(point);
                if (text.transform.full_size_kana) point = css.text_transform.fullSizeKana(point);
                var encoded: [4]u8 = undefined;
                const length = try std.unicode.wtf8Encode(point, &encoded);
                try infra.wtf8.appendJoined(self.allocator, &mapped, encoded[0..length]);
                if (span != null) mapped_units += if (point > 0xffff) @as(usize, 2) else 1;
            }
            if (span) |s| {
                const source_length: usize = if (cp > 0xffff) 2 else 1;
                if (mapped_start == null) mapped_start = mappedOffset(s.start, source_units, source_length, previous_mapped, mapped_units);
                if (mapped_end == null) mapped_end = mappedOffset(s.end, source_units, source_length, previous_mapped, mapped_units);
                source_units += source_length;
            }
        }
        if (span) |s| s.* = .{ .start = mapped_start orelse mapped_units, .end = mapped_end orelse mapped_units };
        return mapped.toOwnedSlice(self.allocator);
    }
};

fn mappedOffset(offset: usize, source: usize, length: usize, mapped_from: usize, mapped_to: usize) ?usize {
    if (offset < source or offset >= source + length) return null;
    return mapped_from + @min(offset - source, mapped_to - mapped_from);
}

/// An ASCII byte the text run copies as it is: not white space (space,
/// tab, newline) and not a CR (a space here), so every branch of
/// `TextResult.textRun` but the last passes it by.
fn plainByte(byte: u8) bool {
    return byte < 0x80 and byte != ' ' and byte != '\t' and byte != '\n' and byte != '\r';
}

fn isAsciiWhitespace(cp: u21) bool {
    return cp == ' ' or cp == '\t' or cp == '\n' or cp == '\r' or cp == 0x0C;
}

/// Whether `transform` changes any code point innerText reads.
fn transforms(transform: TextTransform) bool {
    return transform.case != .none or transform.full_width or transform.full_size_kana;
}

/// `data`, the text of the Text node `node` or what a pseudo-element of the element `node` generates, as the `text-transform` of `style` has it on
/// the page, OWNED: what a DevTools client is told that a text's box has in it. (Words begin where it does: a letter behind one of another element is
/// the first of a word, for `capitalize`.)
pub fn transformedText(allocator: Allocator, data: []const u8, style: *const css.computed_style.ComputedStyle, node: *runtime.Instance) ![]u8 {
    const facts = TextFacts.of(style);
    const transform = facts.transform();
    if (!transforms(transform)) return allocator.dupe(u8, data);
    var collector: Collector = .{ .allocator = allocator };
    defer collector.deinit();
    var word: WordState = .{};
    const language = ownLanguage(node) orelse if (dom.instance_bridge.getNodeBase(node)) |base| inheritedLanguage(base) else "";
    return collector.transformRun(&word, .{ .bytes = data, .whitespace = facts.whitespace, .transform = transform, .language = language }, null);
}

fn ownLanguage(element: *runtime.Instance) ?[]const u8 {
    const data = dom.element_data.of(element) orelse return null;
    if (dom.element_data.getAttributeByNamespaceAndLocalName(data, "http://www.w3.org/XML/1998/namespace", "lang")) |attr| return attr.value;
    const names = dom.node_creation.elementNames(element) orelse return null;
    const namespace = names.namespace orelse "";
    if (std.mem.eql(u8, namespace, html_namespace) or std.mem.eql(u8, namespace, svg_namespace)) {
        if (dom.element_data.getAttributeByNamespaceAndLocalName(data, null, "lang")) |attr| return attr.value;
    }
    return null;
}

fn inheritedLanguage(node: *NodeBase) []const u8 {
    // HTML language inherits through parent elements and a shadow root's
    // host, not through CSS's slot-based inheritance parent.
    var current = node.parent_node;
    while (current) |parent| {
        if (instanceOf(parent)) |element| {
            if (ownLanguage(element)) |language| return language;
            if (element.vtable == &interfaces.ShadowRoot.vtable) {
                const host = interfaces.ShadowRoot.get_host(element) catch return "";
                if (ownLanguage(host)) |language| return language;
                current = (dom.instance_bridge.getNodeBase(host) orelse return "").parent_node;
                continue;
            }
        }
        current = parent.parent_node;
    }
    return "";
}

fn allCssWhitespace(text: []const u8) bool {
    return text_runs.collapsible(text) == text.len;
}

/// HTML required-break folding plus CSS Text 4 whitespace processing. A
/// collapsible space stays pending until another visible character confirms
/// that it is neither a leading nor a trailing space of its text line.
const TextResult = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    /// `bytes` is in its caller's buffer (`Buffers`), not on the heap.
    lent: bool = false,
    pending_breaks: u2 = 0,
    pending_space: bool = false,
    pending_space_at: usize = 0,
    pending_space_visible: bool = true,
    line_start: bool = true,
    steps: Steps = no_steps,

    /// Room for a small element's text at once, in the caller's buffer.
    fn initBuffer(allocator: Allocator, buffer: []u8) TextResult {
        return .{ .allocator = allocator, .bytes = .initBuffer(buffer), .lent = true };
    }

    fn deinit(self: *TextResult) void {
        if (!self.lent) self.bytes.deinit(self.allocator);
    }

    /// The text, OWNED by the caller.
    fn take(self: *TextResult) ![]u8 {
        if (self.lent) return self.allocator.dupe(u8, self.bytes.items);
        return self.bytes.toOwnedSlice(self.allocator);
    }

    /// Room for `count` more bytes: every byte is appended into room made
    /// here, as `bytes` may be in a buffer std's list must not grow.
    inline fn room(self: *TextResult, count: usize) !void {
        if (self.bytes.capacity - self.bytes.items.len < count) try self.grow(count);
    }

    noinline fn grow(self: *TextResult, count: usize) !void {
        if (!self.lent) return self.bytes.ensureUnusedCapacity(self.allocator, count);
        var moved: std.ArrayList(u8) = try .initCapacity(self.allocator, 2 * (self.bytes.items.len + count));
        moved.appendSliceAssumeCapacity(self.bytes.items);
        self.bytes = moved;
        self.lent = false;
    }

    /// One list item folded (steps 4-7), its string as the list holds it.
    inline fn apply(self: *TextResult, token: Token) !void {
        switch (token) {
            .nothing => {},
            .required => |boundary| self.requireBreaks(boundary.count),
            .literal => |byte| try self.literal(byte),
            .open_atomic => try self.openAtomic(),
            .close_atomic => self.closeAtomic(),
            .context_break => self.lineBoundary(),
            .text => |run| try self.textRun(run.bytes, run.whitespace, run.visible),
        }
    }

    fn requireBreaks(self: *TextResult, count: u2) void {
        self.pending_space = false;
        self.line_start = true;
        if (self.bytes.items.len > 0) self.pending_breaks = @max(self.pending_breaks, count);
    }

    /// GitHub #669 B2: nothing to do when no break is pending - nearly
    /// always - where appendNTimes of none still made room and filled none.
    inline fn flushBreaks(self: *TextResult) !void {
        if (self.pending_breaks == 0) return;
        try self.room(self.pending_breaks);
        self.bytes.appendNTimesAssumeCapacity('\n', self.pending_breaks);
        self.pending_breaks = 0;
    }

    inline fn flushSpace(self: *TextResult) !void {
        if (self.pending_space) {
            if (self.pending_space_visible) {
                const count = self.pending_breaks;
                try self.flushBreaks();
                self.pending_space_at += count;
                // Nearly always at the end: nothing was appended after it.
                try self.room(1);
                if (self.pending_space_at == self.bytes.items.len) {
                    self.bytes.appendAssumeCapacity(' ');
                } else {
                    self.bytes.insertAssumeCapacity(self.pending_space_at, ' ');
                }
            }
            self.pending_space = false;
        }
    }

    fn lineBoundary(self: *TextResult) void {
        self.pending_space = false;
        self.line_start = true;
    }

    fn literal(self: *TextResult, byte: u8) !void {
        self.pending_space = false;
        try self.flushBreaks();
        try self.room(1);
        self.bytes.appendAssumeCapacity(byte);
        self.line_start = true;
    }

    fn openAtomic(self: *TextResult) !void {
        try self.flushSpace();
        self.line_start = true;
    }

    fn closeAtomic(self: *TextResult) void {
        self.pending_space = false;
        self.line_start = false;
    }

    fn text(self: *TextResult, input: []const u8, whitespace: Whitespace) !void {
        try self.textRun(input, whitespace, true);
    }

    fn textRun(self: *TextResult, input: []const u8, whitespace: Whitespace, visible: bool) !void {
        return switch (whitespace) {
            .collapse => if (visible) self.collapsed(input) else self.hidden(input),
            .preserve, .break_spaces => self.preserved(input, whitespace, visible),
            else => self.characters(input, whitespace, visible),
        };
    }

    /// `textRun` of a text whose white space collapses, as nearly every one of a
    /// page does: the white space, whatever there is of it in a row, is one pending
    /// space or nothing, and what is between two such runs is copied in one go
    /// (GitHub #1147).
    fn collapsed(self: *TextResult, input: []const u8) !void {
        var at: usize = 0;
        while (at < input.len) {
            self.step();
            if (input[at] <= ' ') {
                const white = text_runs.collapsible(input[at..]);
                if (white != 0) {
                    self.whiteSpace(true);
                    at += white;
                    continue;
                }
            }
            const whole = text_runs.written(input[at..]);
            if (whole != 0) {
                try self.piece(input[at..][0..whole], true);
                at += whole;
            } else at += try self.character(input[at..], .collapse, true);
        }
    }

    /// `collapsed` of a text that nobody sees, in a menu that is closed: what is
    /// left of it is whether it has a character that is no white space, and
    /// whether white space comes after the last one of these. A page has more
    /// text in such places than in sight: 24,000 of a news site's 32,000
    /// characters.
    fn hidden(self: *TextResult, input: []const u8) !void {
        self.step();
        var at: usize = 0;
        while (at < input.len) {
            const white = text_runs.collapsible(input[at..]);
            if (white != 0) self.whiteSpace(false);
            at += white;
            const mark = text_runs.markAt(input[at..]);
            if (mark == 0) break;
            at += mark;
        }
        if (at == input.len) return;
        try self.flushSpace();
        self.line_start = false;
        var end = input.len;
        while (true) {
            const last = input[end - 1];
            if (last == ' ' or last == '\t' or last == '\n' or last == '\r') {
                self.whiteSpace(false);
                end -= 1;
                continue;
            }
            const mark = text_runs.markBefore(input[at..end]);
            if (mark == 0) return;
            end -= mark;
        }
    }

    /// White space that collapses, one character of it or more: a space, where
    /// none waits and the line has begun.
    inline fn whiteSpace(self: *TextResult, visible: bool) void {
        if (self.line_start or self.pending_space) return;
        self.pending_space = true;
        self.pending_space_at = self.bytes.items.len;
        self.pending_space_visible = visible;
    }

    /// `textRun` of a text whose white space is preserved, line by line.
    fn preserved(self: *TextResult, input: []const u8, whitespace: Whitespace, visible: bool) !void {
        var at: usize = 0;
        while (at < input.len) {
            self.step();
            const whole = text_runs.ofLine(input[at..]);
            if (whole != 0) {
                try self.piece(input[at..][0..whole], visible);
                at += whole;
            } else at += try self.character(input[at..], whitespace, visible);
        }
    }

    /// `text` as it is written: none of it is white space that collapses, but for
    /// the single spaces between its words.
    inline fn piece(self: *TextResult, text_: []const u8, visible: bool) !void {
        try self.flushSpace();
        if (visible) {
            try self.flushBreaks();
            try self.room(text_.len);
            infra.bytes.copyShort(self.bytes.addManyAsSliceAssumeCapacity(text_.len), text_);
        }
        self.line_start = false;
    }

    inline fn step(self: *TextResult) void {
        if (builtin.mode == .debug) self.steps += 1;
    }

    /// `textRun`, character by character.
    fn characters(self: *TextResult, input: []const u8, whitespace: Whitespace, visible: bool) !void {
        var index: usize = 0;
        while (index < input.len) {
            self.step();
            // A run of ASCII that is no white space and no CR (GitHub #655).
            var end = index;
            while (end < input.len and plainByte(input[end])) end += 1;
            if (end != index) {
                try self.piece(input[index..end], visible);
                index = end;
            } else index += try self.character(input[index..], whitespace, visible);
        }
    }

    /// The character that `input` begins with, and how many bytes it has.
    noinline fn character(self: *TextResult, input: []const u8, whitespace: Whitespace, visible: bool) !usize {
        var byte = input[0];
        if (byte >= 0x80) {
            const length = try std.unicode.utf8ByteSequenceLength(byte);
            if (length > input.len) return error.InvalidWtf8;
            // CSS Text phase I ignores Bidi_Control for whitespace
            // collapsing. Keep its bytes without committing a space.
            if (text_runs.markAt(input) != 0) {
                if (visible) {
                    try self.flushBreaks();
                    try self.room(length);
                    self.bytes.appendSliceAssumeCapacity(input[0..length]);
                }
                return length;
            }
            try self.flushSpace();
            if (visible) {
                try self.flushBreaks();
                // Into the room made here: it grows nothing.
                try self.room(length);
                try infra.wtf8.appendJoined(self.allocator, &self.bytes, input[0..length]);
            }
            self.line_start = false;
            return length;
        }
        // HTML parsing has already normalized source newlines. A CR
        // supplied through the DOM is a space, not a segment break.
        if (byte == '\r') byte = ' ';
        const white = byte == ' ' or byte == '\t' or byte == '\n';
        if (white and whitespace == .discard) return 1;
        if (byte == '\n' and (whitespace == .preserve_breaks or whitespace == .preserve or whitespace == .break_spaces)) {
            if (visible) try self.literal('\n') else self.lineBoundary();
        } else if (white and (whitespace == .collapse or whitespace == .preserve_breaks)) {
            self.whiteSpace(visible);
        } else {
            try self.flushSpace();
            if (visible) {
                try self.flushBreaks();
                if (white and whitespace == .preserve_spaces) byte = ' ';
                try self.room(1);
                self.bytes.appendAssumeCapacity(byte);
            }
            self.line_start = byte == '\n';
        }
        return 1;
    }
};

test "inline text shares whitespace state and required breaks fold by maximum" {
    var result = TextResult{ .allocator = std.testing.allocator };
    defer result.deinit();
    result.requireBreaks(2);
    try result.text(" a ", .collapse);
    try result.text(" \tb ", .collapse);
    result.requireBreaks(1);
    result.requireBreaks(2);
    try result.text(" \n ", .collapse);
    result.requireBreaks(1);
    try result.text("c ", .collapse);
    result.requireBreaks(2);
    try std.testing.expectEqualStrings("a b\n\nc", result.bytes.items);
}

test "a text is folded by its runs as it is character by character" {
    // GitHub #1147: every white-space-collapse, seen and not, after each state that another text leaves.
    const pieces = [_][]const u8{ " ", "  ", "\n                  ", "\t", "\r", "\r\n", "\x0b", "\x0c", "a", "word", "two words", "a longer text, of forty-one characters.", "\u{e9}", "\u{4e2d}\u{6587} \u{5b57}", "\u{201c}x\u{201d}", "\u{2013} ", "\u{ad6d}", "\u{d55c}", "\u{1f600}", "\xed\xa0\xbd", "\xed\xb8\x80", "\u{61c}", "\u{200e}", " \u{202a} ", "\u{2069}", "x\u{a0}", "" };
    var random: std.Random.DefaultPrng = .init(1147);
    const next = random.random();
    var text_: std.ArrayList(u8) = .empty;
    defer text_.deinit(std.testing.allocator);
    for (0..4_000) |_| {
        var by_run = TextResult{ .allocator = std.testing.allocator };
        defer by_run.deinit();
        var by_character = TextResult{ .allocator = std.testing.allocator };
        defer by_character.deinit();
        for (0..1 + next.uintLessThan(usize, 5)) |_| {
            text_.clearRetainingCapacity();
            for (0..next.uintLessThan(usize, 7)) |_| {
                // No half of a pair meets another inside one text: a DOM string has the pair (infra.wtf8).
                const piece_ = pieces[next.uintLessThan(usize, pieces.len)];
                if (std.mem.eql(u8, piece_, "\xed\xb8\x80") and std.mem.endsWith(u8, text_.items, "\xed\xa0\xbd")) continue;
                try text_.appendSlice(std.testing.allocator, piece_);
            }
            const whitespace = next.enumValue(Whitespace);
            const visible = next.uintLessThan(u8, 3) != 0;
            errdefer std.debug.print("{t}, visible {}: {x}\n", .{ whitespace, visible, text_.items });
            try by_run.textRun(text_.items, whitespace, visible);
            try by_character.characters(text_.items, whitespace, visible);
            try std.testing.expectEqualStrings(by_character.bytes.items, by_run.bytes.items);
            try std.testing.expectEqual(by_character.line_start, by_run.line_start);
            try std.testing.expectEqual(by_character.pending_space, by_run.pending_space);
            if (by_run.pending_space) {
                try std.testing.expectEqual(by_character.pending_space_at, by_run.pending_space_at);
                try std.testing.expectEqual(by_character.pending_space_visible, by_run.pending_space_visible);
            }
            switch (next.uintLessThan(u8, 5)) {
                0 => for ([_]*TextResult{ &by_run, &by_character }) |result| result.requireBreaks(1),
                1 => for ([_]*TextResult{ &by_run, &by_character }) |result| try result.openAtomic(),
                2 => for ([_]*TextResult{ &by_run, &by_character }) |result| result.closeAtomic(),
                else => {},
            }
        }
    }
}

test "pre-line newlines trim collapsible spaces but preserved text does not" {
    var result = TextResult{ .allocator = std.testing.allocator };
    defer result.deinit();
    try result.text(" a \n \tb ", .preserve_breaks);
    try result.literal('\n');
    try result.text(" c \n ", .preserve);
    try std.testing.expectEqualStrings("a\nb\n c \n ", result.bytes.items);
}

test "atomic inlines trim their own edges and preserve outside spaces" {
    var result = TextResult{ .allocator = std.testing.allocator };
    defer result.deinit();
    try result.text("a ", .collapse);
    try result.openAtomic();
    try result.text(" b ", .collapse);
    result.closeAtomic();
    try result.text(" c ", .collapse);
    try result.openAtomic();
    result.closeAtomic();
    try result.text(" d", .collapse);
    try std.testing.expectEqualStrings("a b c  d", result.bytes.items);
}

test "text accumulator releases every allocation on failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailures, .{});
}

fn allocationFailures(allocator: Allocator) !void {
    var result = TextResult{ .allocator = allocator };
    defer result.deinit();
    try result.text("alpha ", .collapse);
    result.requireBreaks(2);
    try result.text("beta\n", .preserve);
    try result.openAtomic();
    result.closeAtomic();
    try result.text(" gamma", .collapse);
    try std.testing.expectEqualStrings("alpha\n\nbeta\n gamma", result.bytes.items);
}

test "casing stays within each text node and releases every failed allocation" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, transformAllocationFailures, .{});
}

fn transformAllocationFailures(allocator: Allocator) !void {
    var collector = Collector{ .allocator = allocator };
    defer collector.deinit();
    try collector.emit(.{ .text = .{ .bytes = "Ο", .whitespace = .collapse, .transform = .{ .case = .lowercase } } });
    try collector.emit(.{ .text = .{ .bytes = "Σ", .whitespace = .collapse, .transform = .{ .case = .lowercase } } });
    try collector.emit(.{ .literal = '\n' });
    try collector.emit(.{ .text = .{ .bytes = "I", .whitespace = .collapse, .transform = .{ .case = .lowercase }, .language = "lt" } });
    try collector.emit(.{ .text = .{ .bytes = "\u{301}", .whitespace = .collapse, .transform = .{ .case = .lowercase }, .language = "lt" } });
    try collector.transformText();
    try std.testing.expectEqualStrings("ο", collector.tokens.items[0].text.bytes);
    // Blink ApplyTextTransform and WebKit applyTextTransform map the one
    // original Text's string: no final-sigma or More_Above context crosses
    // this boundary. See the citations beside the mapping call (Q8).
    try std.testing.expectEqualStrings("σ", collector.tokens.items[1].text.bytes);
    try std.testing.expectEqualStrings("i", collector.tokens.items[3].text.bytes);
}

test "rendered text joins surrogate pairs split over text nodes" {
    var result = TextResult{ .allocator = std.testing.allocator };
    defer result.deinit();
    try result.text("\xed\xa0\xbd", .collapse);
    try result.text("\xed\xb8\x80", .collapse);
    try std.testing.expectEqualStrings("😀", result.bytes.items);
}

test "CSS whitespace treats DOM CR as space and ignores bidi controls when collapsing" {
    var result = TextResult{ .allocator = std.testing.allocator };
    defer result.deinit();
    try result.text(" a \u{202a} \u{202c} b\r\nc\x0cd", .collapse);
    try std.testing.expectEqualStrings("a \u{202a}\u{202c}b c\x0cd", result.bytes.items);
    var preserved = TextResult{ .allocator = std.testing.allocator };
    defer preserved.deinit();
    try preserved.text("a\r\nb", .preserve);
    try std.testing.expectEqualStrings("a \nb", preserved.bytes.items);
}

test "hidden text affects CSS whitespace while contributing no string" {
    // CSS Text 4 §4.3.1/2, HTML rendered text collection step 2: visibility
    // suppresses returned text, not the box's whitespace context (Q7).
    var result = TextResult{ .allocator = std.testing.allocator };
    defer result.deinit();
    try result.text("a ", .collapse);
    try result.textRun("x", .collapse, false);
    try result.text(" b", .collapse);
    try std.testing.expectEqualStrings("a  b", result.bytes.items);
}

test "hidden inline text affects capitalize but casing context remains per text node" {
    // CSS Text 4 §2.1.1/4.3.1; Blink ApplyTextTransform and WebKit
    // applyTextTransform (Q7/Q8). Native fixture: engine-source evidence.
    var collector = Collector{ .allocator = std.testing.allocator };
    defer collector.deinit();
    try collector.emit(.{ .text = .{ .bytes = "x", .whitespace = .collapse, .visible = false } });
    try collector.emit(.{ .text = .{ .bytes = "abc", .whitespace = .collapse, .transform = .{ .case = .capitalize } } });
    try collector.emit(.{ .literal = '\n' });
    try collector.emit(.{ .text = .{ .bytes = "ΟΣ", .whitespace = .collapse, .transform = .{ .case = .lowercase } } });
    try collector.emit(.{ .text = .{ .bytes = "Α", .whitespace = .collapse, .visible = false } });
    try collector.transformText();
    try std.testing.expectEqualStrings("abc", collector.tokens.items[1].text.bytes);
    try std.testing.expectEqualStrings("ος", collector.tokens.items[3].text.bytes);
}

test "capitalize chooses the first letter or number unit after nonletter word prefixes" {
    // CSS Text 4 §1.4 includes Numbers in typographic letter units; §2.1
    // capitalizes the first such unit of a word, not necessarily its first
    // codepoint. A leading mark is not itself a typographic letter unit.
    var collector = Collector{ .allocator = std.testing.allocator };
    defer collector.deinit();
    try collector.emit(.{ .text = .{
        .bytes = "_foo ⅰord 123abc \u{345}abc",
        .whitespace = .collapse,
        .transform = .{ .case = .capitalize },
    } });
    try collector.transformText();
    try std.testing.expectEqualStrings("_Foo Ⅰord 123abc \u{345}Abc", collector.tokens.items[0].text.bytes);
}

test "required line breaks and hidden box boundaries have separate capitalize context" {
    // HTML's output break count does not determine CSS's word boundary:
    // abspos/float boxes are invisible to word-boundary processing (Q13).
    for ([_]bool{ false, true }) |word_boundary| {
        var collector = Collector{ .allocator = std.testing.allocator };
        defer collector.deinit();
        try collector.emit(.{ .text = .{ .bytes = "p", .whitespace = .collapse, .transform = .{ .case = .capitalize } } });
        try collector.emit(.{ .required = .{ .count = 1, .word_boundary = word_boundary } });
        try collector.emit(.{ .context_break = word_boundary });
        try collector.emit(.{ .text = .{ .bytes = "ass", .whitespace = .collapse, .transform = .{ .case = .capitalize } } });
        try collector.transformText();
        try std.testing.expectEqualStrings(if (word_boundary) "Ass" else "ass", collector.tokens.items[3].text.bytes);
        var result = TextResult{ .allocator = std.testing.allocator };
        defer result.deinit();
        try result.text(collector.tokens.items[0].text.bytes, .collapse);
        result.requireBreaks(collector.tokens.items[1].required.count);
        try result.text(collector.tokens.items[3].text.bytes, .collapse);
        try std.testing.expectEqualStrings(if (word_boundary) "P\nAss" else "P\nass", result.bytes.items);
    }
}

/// HTML "set the inner text steps", inside the IDL setter's CEReactions
/// scope. A detached element uses exactly the same rendered-text fragment.
pub fn setInnerText(element: *runtime.Instance, value: runtime.DOMString) !void {
    const parent = dom.instance_bridge.getNodeBase(element) orelse return error.InvalidStateError;
    const document = (try interfaces.Node.get_ownerDocument(element)) orelse return error.InvalidStateError;
    // Step 1: make the rendered text fragment before changing the element.
    const fragment = try renderedTextFragment(document, value.asSlice());
    defer dom.node_creation.destroyUninserted(fragment);
    const contents = dom.instance_bridge.getNodeBase(fragment) orelse return error.InvalidStateError;
    // Step 2: replace all; do not open a nested IDL reaction scope.
    try dom.mutation.replaceAll(@as(?*NodeBase, contents), parent);
}

/// HTML outerText setter: replace the element and merge only its immediate
/// text neighbors. In particular, this is not Node.normalize().
pub fn setOuterText(element: *runtime.Instance, value: runtime.DOMString) !void {
    const node = dom.instance_bridge.getNodeBase(element) orelse return error.InvalidStateError;
    // Step 1: a parentless element cannot be replaced.
    const parent = node.parent_node orelse return error.NoModificationAllowedError;
    // Keep the parent alive until the complete synchronous replacement ends,
    // including when the removed element supplied the tree's only wrapper.
    dom.refcount.holderRef(parent);
    defer dom.refcount.holderDeref(parent);
    // Steps 2-3: capture the immediate siblings before replacement.
    const next = node.next_sibling;
    const previous = node.previousSibling();
    const document = (try interfaces.Node.get_ownerDocument(element)) orelse return error.InvalidStateError;
    // Step 4: make the rendered text fragment.
    const fragment = try renderedTextFragment(document, value.asSlice());
    defer dom.node_creation.destroyUninserted(fragment);
    const contents = dom.instance_bridge.getNodeBase(fragment) orelse return error.InvalidStateError;
    // Step 5: unlike innerText, an empty outerText creates an empty Text.
    if (contents.firstChild() == null) {
        try appendCreated(contents, try interfaces.Document.call_createTextNode(document, .empty));
    }
    // Step 6: replace this within its parent. The generated setter holds the
    // reaction scope through both merges, as WebKit's setOuterText does.
    _ = try dom.mutation.replace(node, contents, parent);
    // Step 7: merge the new last Text with the original next sibling.
    if (next) |following| {
        if (following.previousSibling()) |last| {
            if (last.node_type == NodeBase.TEXT_NODE) try mergeWithNextTextNode(last);
        }
    }
    // Step 8: merge the original previous Text with the new first Text.
    if (previous) |preceding| {
        if (preceding.node_type == NodeBase.TEXT_NODE) try mergeWithNextTextNode(preceding);
    }
}

/// HTML "rendered text fragment", steps 1-5. The caller owns this uninserted
/// fragment and destroys it after moving its children into their destination.
pub fn renderedTextFragment(document: *runtime.Instance, input: []const u8) !*runtime.Instance {
    // Step 1.
    const fragment = try interfaces.Document.call_createDocumentFragment(document);
    errdefer dom.node_creation.destroyUninserted(fragment);
    const parent = dom.instance_bridge.getNodeBase(fragment) orelse return error.InvalidStateError;
    // Steps 2-4: only CR/LF delimit the input; every other code unit survives.
    var position: usize = 0;
    while (position < input.len) {
        const start = position;
        while (position < input.len and input[position] != '\r' and input[position] != '\n') : (position += 1) {}
        // Steps 4.1-4.2: omit empty Text nodes between line breaks.
        if (position > start) {
            try appendCreated(parent, try interfaces.Document.call_createTextNode(document, runtime.DOMString.initInterned(input[start..position])));
        }
        // Step 4.3: CRLF is one break; lone CR and LF are each one break.
        while (position < input.len and (input[position] == '\r' or input[position] == '\n')) {
            if (input[position] == '\r' and position + 1 < input.len and input[position + 1] == '\n') position += 1;
            position += 1;
            const br = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned("http://www.w3.org/1999/xhtml"), runtime.DOMString.initInterned("br"), .notPassed());
            try appendCreated(parent, br);
        }
    }
    // Step 5.
    return fragment;
}

fn appendCreated(parent: *NodeBase, child: *runtime.Instance) !void {
    const base = dom.instance_bridge.getNodeBase(child) orelse return error.InvalidStateError;
    errdefer if (base.parent_node == null) dom.node_creation.destroyUninserted(child);
    _ = try dom.mutation.append(base, parent);
}

fn mergeWithNextTextNode(node: *NodeBase) !void {
    // HTML "merge with the next text node", steps 1-2.
    const next = node.next_sibling orelse return;
    if (next.node_type != NodeBase.TEXT_NODE) return;
    const instance = dom.instance_bridge.getInstanceTyped(runtime.Instance, node) orelse return error.InvalidStateError;
    const following = dom.instance_bridge.getInstanceTyped(runtime.Instance, next) orelse return error.InvalidStateError;
    const allocator = following.ctx.allocator;
    var data = try interfaces.CharacterData.get_data(following);
    defer data.deinit(allocator);
    // Step 3: appendData runs replace-data at the UTF-16 length, preserving
    // live ranges and mutation records through the CharacterData interface.
    try interfaces.CharacterData.call_appendData(instance, data);
    // Step 4.
    try dom.mutation.remove(next, false);
}

test "full-width and full-size-kana map after the case transformation" {
    // CSS Text 4 2.1: full-width puts a character in its <wide> form (or
    // from its <narrow> form), full-size-kana maps small Kana (Appendix G);
    // the case transformation comes first.
    var collector = Collector{ .allocator = std.testing.allocator };
    defer collector.deinit();
    try collector.emit(.{ .text = .{ .bytes = "ab 1!", .whitespace = .collapse, .transform = .{ .case = .uppercase, .full_width = true } } });
    try collector.emit(.{ .text = .{ .bytes = "ぁゃッｧ", .whitespace = .collapse, .transform = .{ .full_size_kana = true } } });
    try collector.emit(.{ .text = .{ .bytes = "ｧ", .whitespace = .collapse, .transform = .{ .full_width = true, .full_size_kana = true } } });
    try collector.emit(.{ .text = .{ .bytes = "x", .whitespace = .collapse, .transform = .{ .math_auto = true } } });
    try collector.transformText();
    try std.testing.expectEqualStrings("ＡＢ １！", collector.tokens.items[0].text.bytes);
    try std.testing.expectEqualStrings("あやツｱ", collector.tokens.items[1].text.bytes);
    // Half-width small A: full-width gives the full-width small ァ, which
    // full-size-kana then makes full-size ア.
    try std.testing.expectEqualStrings("ア", collector.tokens.items[2].text.bytes);
    try std.testing.expectEqualStrings("x", collector.tokens.items[3].text.bytes);
}

test "bounded rendered text keeps whitespace context and maps expanding case offsets" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, boundedTextAllocationFailures, .{});
}

fn boundedTextAllocationFailures(allocator: Allocator) !void {
    var collector = Collector{ .allocator = allocator };
    defer collector.deinit();
    collector.current_span = .{ .start = 3, .end = 4 };
    try collector.emitForRange(true, .{ .text = .{ .bytes = "one  two", .whitespace = .collapse } });
    collector.current_span = .{};
    try collector.emitForRange(true, .{ .required = .{ .count = 1 } });
    collector.current_span = .{ .start = 4, .end = 5 };
    try collector.emitForRange(true, .{ .text = .{ .bytes = "straßE", .whitespace = .collapse, .transform = .{ .case = .uppercase } } });
    try collector.transformTextForRange(true);
    try std.testing.expectEqual(@as(usize, 4), collector.spans.items[2].start);
    try std.testing.expectEqual(@as(usize, 6), collector.spans.items[2].end);
    var result = TextResult{ .allocator = allocator };
    defer result.deinit();
    try renderBoundedText(&result, collector.tokens.items[0].text, collector.spans.items[0]);
    try std.testing.expectEqualStrings(" ", result.bytes.items);
    result.requireBreaks(1);
    try renderBoundedText(&result, collector.tokens.items[2].text, collector.spans.items[2]);
    try std.testing.expectEqualStrings(" \nSS", result.bytes.items);
}
