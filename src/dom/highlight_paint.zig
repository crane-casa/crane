//! Which parts of a text are seen in another look: those that a script highlights (CSS Custom Highlight API 1 4), and what is selected (CSS Pseudo 4 3).
//!
//! Which ranges there are is asked once for a picture of a document, and each is walked from its beginning to its end: a page with ten thousand texts and one range asks nothing of the others.

const std = @import("std");
const css = @import("css");
const engine = @import("engine");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const boundary_points = @import("boundary_points.zig");
const bridge = @import("instance_bridge.zig");
const character_data = @import("character_data.zig");
const element_data = @import("element_data.zig");
const range_boundaries = @import("range_boundaries.zig");
const selections = @import("selection.zig");
const text_directives = @import("text_directives.zig");
const tree_helpers = @import("tree_helpers.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;

/// The highlights of a document, from the lowest up, and which parts of its texts have each.
pub const Highlights = struct {
    allocator: Allocator,
    layers: std.ArrayList(Layer) = .empty,
    /// Those of a text, and one for a picture that is in a range as a whole.
    texts: std.AutoHashMapUnmanaged(*const NodeBase, std.ArrayList(Part)) = .empty,

    pub const Layer = struct {
        /// The pseudo-element, as the style engine names it.
        name: []const u8,
        is_selection: bool = false,
        /// The colours that it has where no rule gives it any (CSS Pseudo-Elements 4 3.3.1): its background's, and its letters'.
        plain: ?[2]css.color.SystemColor = null,
        priority: i32 = 0,
    };

    /// Of the text's bytes.
    pub const Part = struct { layer: u32, from: u32, to: u32 };

    /// Everything is `allocator`'s, who frees it all at once.
    pub fn of(allocator: Allocator, document: *Instance) Allocator.Error!Highlights {
        var out: Highlights = .{ .allocator = allocator };
        try out.addCustom(document);
        try out.addTargetText(document);
        try out.addSelection(document);
        return out;
    }

    pub fn partsOf(self: *const Highlights, text: *const NodeBase) []const Part {
        return (self.texts.get(text) orelse return &.{}).items;
    }

    fn addCustom(self: *Highlights, document: *Instance) Allocator.Error!void {
        const registry = registryOf(document) orelse return;
        const entries = interfaces.HighlightRegistry.maplikeEntries(registry) orelse return;
        const Named = struct { name: []const u8, highlight: *Instance, priority: i32 };
        var all: std.ArrayList(Named) = .empty;
        var at: u64 = 0;
        while (entries.after(at)) |entry| {
            at = entry.sequence;
            const highlight: *Instance = @ptrCast(@alignCast(entry.value));
            const own: Named = .{ .name = try std.fmt.allocPrint(self.allocator, "highlight({s})", .{entry.key}), .highlight = highlight, .priority = interfaces.Highlight.get_priority(highlight) catch 0 };
            // 4.2: "higher priority on top", and of one priority the one that was registered last.
            var place = all.items.len;
            while (place != 0 and all.items[place - 1].priority > own.priority) place -= 1;
            try all.insert(self.allocator, place, own);
        }
        for (all.items) |*one| {
            const layer: u32 = @intCast(self.layers.items.len);
            try self.layers.append(self.allocator, .{ .name = one.name, .priority = one.priority });
            const ranges = interfaces.Highlight.setlikeEntries(one.highlight) orelse continue;
            var range: u64 = 0;
            while (ranges.after(range)) |entry| {
                range = entry.sequence;
                const bounds = range_boundaries.of(@ptrCast(@alignCast(entry.value))) orelse continue;
                if (isValid(&bounds)) try self.addRange(document, layer, bounds);
            }
        }
    }

    /// The texts that the URL names (dom.text_directives; CSS Pseudo-Elements 4 3.1 `::target-text`), in Mark and MarkText where the page says nothing. (Chrome 160 and Firefox 162 have them
    /// on a lilac and a light orange, Safari 27.3 on a yellow: the colours of a <mark> are the page's scheme's.)
    fn addTargetText(self: *Highlights, document: *Instance) Allocator.Error!void {
        const marks = text_directives.marksOf(document);
        if (marks.len == 0) return;
        const layer: u32 = @intCast(self.layers.items.len);
        try self.layers.append(self.allocator, .{ .name = "target-text", .plain = .{ .mark, .marktext } });
        for (marks) |*mark| if (mark.isThere()) try self.addRange(document, layer, .{
            .start_container = mark.start.text.instance,
            .start_offset = mark.start.offset,
            .end_container = mark.end.text.instance,
            .end_offset = mark.end.offset,
        });
    }

    fn addSelection(self: *Highlights, document: *Instance) Allocator.Error!void {
        const selection = (interfaces.Document.call_getSelection(document) catch return) orelse return;
        // (As its user has it: from one shadow tree into another too, for which a page is shown their hosts.)
        const bounds = range_boundaries.of(selections.rangeOf(selection) orelse return) orelse return;
        if (bounds.start_container == bounds.end_container and bounds.start_offset == bounds.end_offset) return;
        const layer: u32 = @intCast(self.layers.items.len);
        try self.layers.append(self.allocator, .{ .name = "selection", .is_selection = true, .plain = selection_colors });
        try self.addRange(document, layer, bounds);
    }

    fn addRange(self: *Highlights, document: *Instance, layer: u32, bounds: range_boundaries.Boundaries) Allocator.Error!void {
        const first = bridge.getNodeBase(bounds.start_container) orelse return;
        const last = bridge.getNodeBase(bounds.end_container) orelse return;
        // Whether it goes on in the shadow trees of the hosts on its way (Chrome 160, Firefox 162 and Safari 27.3).
        const is_deep = self.layers.items[layer].is_selection;
        if (!is_deep and first.getRoot() != last.getRoot()) return;
        if (first.documentBase() != bridge.getNodeBase(document)) return;
        // What comes behind the range in the tree; null for the end of the tree.
        const end: ?*NodeBase = if (isText(last)) null else childAt(last, bounds.end_offset) orelse behind(last, is_deep);
        var at: ?*NodeBase = if (isText(first)) first else childAt(first, bounds.start_offset) orelse behind(first, is_deep);
        while (at) |node| {
            if (end != null and node == end) return;
            if (isText(node)) {
                const data: character_data.Data = .ofLeaf(node);
                const from = if (node == first) data.position(bounds.start_offset).byte else 0;
                const to = if (node == last) data.position(bounds.end_offset).byte else data.byteLength();
                try self.addPart(node, .{ .layer = layer, .from = @intCast(from), .to = @intCast(to) });
                if (node == last) return;
            } else if (isPicture(node)) try self.addPart(node, .{ .layer = layer, .from = 0, .to = 1 });
            // (Where it ends in what a host is given, the host shows that and not all of its shadow tree.)
            const shadow = if (is_deep and node.is_shadow_host and !node.contains(last)) shown: {
                break :shown (tree_helpers.shadowRootForHost(node) orelse break :shown null).firstChild();
            } else null;
            at = shadow orelse node.firstChild() orelse behind(node, is_deep);
        }
    }

    fn addPart(self: *Highlights, node: *NodeBase, part: Part) Allocator.Error!void {
        if (part.from >= part.to) return;
        const found = try self.texts.getOrPut(self.allocator, node);
        if (!found.found_existing) found.value_ptr.* = .empty;
        try found.value_ptr.append(self.allocator, part);
    }
};

pub const selection_colors: [2]css.color.SystemColor = .{ .highlight, .highlighttext };

/// DOM 4.4, a StaticRange is valid: its boundaries are in one tree, each of its offsets is no more than its container is long, and it does not end before it begins. (Any other range is so always.)
fn isValid(bounds: *const range_boundaries.Boundaries) bool {
    const first = bridge.getNodeBase(bounds.start_container) orelse return false;
    const last = bridge.getNodeBase(bounds.end_container) orelse return false;
    if (bounds.start_offset > lengthOf(first) or bounds.end_offset > lengthOf(last)) return false;
    return (boundary_points.positionInTree(boundary_points.Links, first, bounds.start_offset, last, bounds.end_offset) orelse return false) != .after;
}

/// DOM 4.2: a node's length.
fn lengthOf(node: *NodeBase) u32 {
    if (character_data.dataOf(node.instance()) != null) return character_data.Data.ofLeaf(node).getLength();
    if (node.node_type == NodeBase.DOCUMENT_TYPE_NODE) return 0;
    var out: u32 = 0;
    var child = node.firstChild();
    while (child) |one| : (child = one.next_sibling) out += 1;
    return out;
}

/// The registry of `document`'s window, if a script has asked for it.
fn registryOf(document: *Instance) ?*Instance {
    const realm = document.ctx.getRealm() orelse return null;
    const window: *Instance = @ptrCast(@alignCast(realm.global_object orelse return null));
    if (window.stateAs(interfaces.Window.State) == null) return null;
    const held = engine.tracedValue(window, .{ .name = "CSS.highlights" }) orelse return null;
    defer held.release();
    return engine.convertToPlatformObject(document.ctx, held.value);
}

/// An element that is seen as one picture, whatever comes.
fn isPicture(node: *NodeBase) bool {
    if (node.node_type != NodeBase.ELEMENT_NODE or node.firstChild() != null) return false;
    const data = element_data.ofNode(node) orelse return false;
    return for ([_][]const u8{ "img", "canvas", "video" }) |name| {
        if (data.name.is(.html, name)) break true;
    } else false;
}

fn isText(node: *const NodeBase) bool {
    return node.node_type == NodeBase.TEXT_NODE or node.node_type == NodeBase.CDATA_SECTION_NODE;
}

fn childAt(node: *const NodeBase, index: u32) ?*NodeBase {
    var at = node.firstChild();
    var left = index;
    while (at) |child| : (at = child.next_sibling) {
        if (left == 0) return child;
        left -= 1;
    }
    return null;
}

/// What comes in the tree behind `node` and all in it. `is_deep`: behind a shadow tree comes what its host is given, and then what is behind the host.
fn behind(node: *NodeBase, is_deep: bool) ?*NodeBase {
    var at: ?*NodeBase = node;
    while (at) |one| {
        if (one.next_sibling) |next| return next;
        const host = if (is_deep and one.parent_node == null) tree_helpers.hostOfShadowRoot(one) else null;
        if (host) |its| if (its.firstChild()) |given| return given;
        at = host orelse one.parent_node;
    }
    return null;
}
