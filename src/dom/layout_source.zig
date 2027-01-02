//! Crane's side of the platform's layout input (docs/platform-protocol.md
//! 6.9, LayoutSource; tmp/plans/geo-design.md 2.1 and 2.2; GitHub #511): how
//! whatever renderer the compiled-in platform plugs in reads Crane's flat
//! tree and computed values. Generic, not HTML-renderer code: it answers what
//! the DOM holds and CSS computed - never a size, a position or anything
//! else a renderer decides - so a SwiftUI or Compose renderer reads the same.
//!
//! Node identity (geo-design 2.2). A LayoutNode id is the node's slot in its
//! Browser's heap and the low bits of the slot's slab generation, packed:
//! `resolve` answers the node only while the slot still holds the occupant
//! the id was made for, so an id a renderer keeps past its node's end names
//! nothing - never a node a reissued slot now holds (runtime.SlabAllocator:
//! a generation is never reused within a Browser). A pseudo-element's box
//! is its originating element's id with the pseudo-element's kind in four
//! bits.
//!
//!     bits 63..32  the slot's place in the Browser's heap window (offset >> 4:
//!                  its Instance's, runtime.heap.NodeParts)
//!     bits 31..28  the box: the node itself, or which pseudo-element's (`Pseudo`)
//!     bits 27..0   the slot's generation, its low 28 bits
//!
//! A stale id is mistaken for a live one only when its slot was reissued
//! under a generation equal in its low 28 bits: one in 2^28 per reuse.
//!
//! Every read runs on the Browser's agent thread inside a 6.9 call. It runs
//! no script and changes nothing: a computed style is read held and released
//! inside the call (lint-held-style), and every string a read answers lives
//! in `Source.scratch` (or in the node) until the next read.

const std = @import("std");
const builtin = @import("builtin");
const calculation = @import("calculation");
const script_engine = @import("engine");
const invariant = @import("invariant");
const dropping = @import("dropping");
const runtime = @import("runtime");
const platform = @import("platform");
const interfaces = @import("interfaces");
const css = @import("css");
const control_paint = @import("control_paint.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const details_contents = @import("details_contents.zig");
const box_paint = @import("box_paint.zig");
const bridge = @import("instance_bridge.zig");
const a11y = @import("accessibility.zig");
const shown_text = @import("shown_text.zig");
const element_data = @import("element_data.zig");
const attribute_names = @import("attribute_names.zig");
const shadows = @import("shadow_hosts.zig");
const slots = @import("slot_helpers.zig");
const retarget = @import("retarget.zig");
const style_engine = @import("style/engine.zig");
const layout_fonts = @import("style/layout_fonts.zig");
const font_loading = @import("style/font_loading.zig");
const style_hooks = @import("style/hooks.zig");
const content_visibility = @import("style/content_visibility.zig");
const element_style = @import("style/element_style.zig");
const held_style = @import("style/held_style.zig");
const script_timing = @import("script_timing.zig");
const scroll_events = @import("scroll_events.zig");
const motion_path = @import("motion_path.zig");
const refcount = @import("refcount.zig");
const selector_matching = @import("selector_matching.zig");
const browser_state = @import("browser_state.zig");
const document_internals = @import("document_internals.zig");
const canvas_path = @import("canvas_path.zig");
const character_data = @import("character_data.zig");
const clip_shapes = @import("clip_shapes.zig");
const control_labels = @import("control_labels.zig");
const form_controls = @import("form_controls.zig");
const option_list = @import("option_list.zig");
const pointer_states = @import("pointer_states.zig");
const image_sources = @import("image_sources.zig");
const media_elements = @import("media_elements.zig");
const html_pseudo_classes = @import("html_pseudo_classes.zig");
const embedded_rendering = @import("embedded_rendering.zig");
const svg_lengths = @import("svg_lengths.zig");
const svg_reflection = @import("svg_reflection.zig");
const svg_view = @import("svg_view.zig");
const svg_values = @import("svg_values.zig");
const canvas_drawing = @import("canvas_drawing.zig");
const float_shapes = @import("float_shapes.zig");
const generated_text = @import("style/generated_text.zig");
const generated_pictures = @import("style/generated_pictures.zig");
const svg_geometry = @import("svg_geometry.zig");
const top_layer = @import("top_layer.zig");
const view_transitions = @import("view_transitions.zig");
const effect_stack = @import("animations/effect_stack.zig");

const Instance = runtime.Instance;
pub const LayoutNode = platform.LayoutNode;
pub const LayoutNodeKind = platform.LayoutNodeKind;
pub const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;
const ComputedStyle = css.computed_style.ComputedStyle;
const Value = css.style_values.Value;

/// Which box of a node an id names.
pub const Pseudo = enum(u5) {
    none = 0,
    before = 1,
    after = 2,
    marker = 3,
    backdrop = 4,
    first_letter = 5,
    details_content = 6,
    /// The markers of a ::before and an ::after that are list items.
    before_marker = 7,
    after_marker = 8,
    /// A drop-down select's ::picker(select), which holds all that is in the select but its button (HTML 15.5.16).
    picker = 9,
    /// CSS Forms 1 4.3 and 4.1, of an option and of a select that the page draws (`appearance: base-select`).
    checkmark = 10,
    picker_icon = 11,
    /// No pseudo-element: the text that such a select shows in its button by itself (`taken`).
    label = 12,
    /// ::view-transition, which is there while the document shows a transition (CSS View Transitions 1 3.2), and what is in it: which of those a box is, is said where the generation of the element stands
    /// for any other (`TransitionPart`).
    view_transition = 13,
    transition_part = 14,
    /// A pseudo-element of the user agent's sheet alone, `-internal-legend`: what a details element without a summary shows in its place (HTML 4.11.1), and the marker of that.
    legend = 15,
    legend_marker = 16,

    pub fn isMarker(self: Pseudo) bool {
        return self.itemOf() != null;
    }

    /// Whose marker it is; null for what is none.
    pub fn itemOf(self: Pseudo) ?Pseudo {
        return switch (self) {
            .marker => .none,
            .before_marker => .before,
            .after_marker => .after,
            .legend_marker => .legend,
            .none, .before, .after, .backdrop, .first_letter, .details_content, .picker, .checkmark, .picker_icon, .label, .legend, .view_transition, .transition_part => null,
        };
    }

    fn markerOfIt(self: Pseudo) ?Pseudo {
        return switch (self) {
            .none => .marker,
            .before => .before_marker,
            .after => .after_marker,
            .legend => .legend_marker,
            .marker, .backdrop, .first_letter, .details_content, .before_marker, .after_marker, .picker, .checkmark, .picker_icon, .label, .legend_marker, .view_transition, .transition_part => null,
        };
    }
};

const Heap = runtime.BrowserScope.Heap;
const slot_shift = std.math.log2_int(usize, runtime.heap.classes.natural_alignment);
comptime {
    if (Heap.profile != .pointer32 and (Heap.layout.cage.end() - 1) >> slot_shift > std.math.maxInt(u32)) @compileError("a node's place in the window does not fit its layout id");
}
const address_mask: u64 = (@as(u64, 1) << 56) - 1;
const generation_bits = 32 - @bitSizeOf(Pseudo);
const generation_mask: u64 = (@as(u64, 1) << generation_bits) - 1;

/// The window a Browser heap's slots are in (heap.heapOf's masking); 0 for
/// a pointer32 heap, whose slot index is the address's.
fn windowBase(address: u64) u64 {
    return switch (Heap.profile) {
        .full, .small => (address & address_mask) & ~(Heap.layout.window_bytes - 1),
        .pointer32 => 0,
    };
}

/// The id of `node`'s own box, or of its pseudo-element `pseudo`'s.
pub fn idOf(node: *Instance, pseudo: Pseudo) LayoutNode {
    const address: u64 = @intFromPtr(node) & address_mask;
    const index = (address - windowBase(address)) >> slot_shift;
    const generation = runtime.SlabAllocator.generationOf(node) & generation_mask;
    return .{ .id = (index << 32) | (@as(u64, @backingInt(pseudo)) << generation_bits) | generation };
}

/// One box in ::view-transition: which part of which captured element, by its place among those, and of which transition, so that the next one's is another.
pub const TransitionPart = packed struct(u27) {
    part: view_transitions.Part,
    serial: u8,
    index: u16,

    /// The parts of one captured element of `tree`, that at `index`; null past the 65,536 that an id has room for: nothing is shown of such a one.
    fn of(tree: view_transitions.Shown, index: usize, part: view_transitions.Part) ?TransitionPart {
        return .{ .part = part, .serial = tree.serial(), .index = std.math.cast(u16, index) orelse return null };
    }

    /// The same captured element's.
    fn other(self: TransitionPart, part: view_transitions.Part) TransitionPart {
        return .{ .part = part, .serial = self.serial, .index = self.index };
    }

    /// Of `root`, the document element of a document that shows a transition with such a part now.
    fn captured(self: TransitionPart, root: *Instance) ?*const view_transitions.Captured {
        const base = bridge.getNodeBase(root) orelse return null;
        const document = documentOfRoot(base) orelse return null;
        const tree = view_transitions.shown(document) orelse return null;
        const all = tree.captured();
        if (self.index >= all.len or self.serial != tree.serial()) return null;
        const one = &all[self.index];
        return if (one.has(self.part)) one else null;
    }

    pub fn idOn(self: TransitionPart, root: *Instance) LayoutNode {
        const own = idOf(root, .transition_part);
        return .{ .id = (own.id & ~generation_mask) | @as(u27, @bitCast(self)) };
    }
};

test "a captured element past as many as an id has room for has no part in the tree, and never another one's" {
    var state: std.meta.Child(@FieldType(view_transitions.Shown, "state")) = undefined;
    state.trees = 255;
    const tree: view_transitions.Shown = .{ .transition = undefined, .state = &state };
    const last = std.math.maxInt(@FieldType(TransitionPart, "index"));
    try std.testing.expectEqual(65535, last);
    for (std.enums.values(view_transitions.Part)) |part| {
        const its = TransitionPart.of(tree, last, part).?;
        try std.testing.expectEqual(last, its.index);
        try std.testing.expectEqual(255, its.serial);
        // (It fits beside the number of the pseudo-element.)
        try std.testing.expect(@as(u27, @bitCast(its)) <= generation_mask);
        for ([_]usize{ last + 1, last + 2, 2 * (last + 1), std.math.maxInt(usize) }) |index| try std.testing.expectEqual(null, TransitionPart.of(tree, index, part));
    }
}

/// The document whose document element `base` is; null for any other node.
fn documentOfRoot(base: *const NodeBase) ?*Instance {
    const up = base.parent_node orelse return null;
    return if (base.node_type == NodeBase.ELEMENT_NODE and up.node_type == NodeBase.DOCUMENT_NODE) up.registeredInstance() else null;
}

/// The box of the pseudo-element that is called `its` of `element`; null for one that a layout has none of.
pub fn boxNamed(element: *Instance, its: []const u8) ?LayoutNode {
    const pseudo = pseudoNamed(its);
    if (pseudo != .none) return idOf(element, pseudo);
    const document = documentOfRoot(bridge.getNodeBase(element) orelse return null) orelse return null;
    const tree = view_transitions.shown(document) orelse return null;
    const index, const part = tree.placeOf(its) orelse return null;
    return (TransitionPart.of(tree, index, part) orelse return null).idOn(element);
}

/// The box of `element`, or of its pseudo-element that is called `pseudo`.
pub fn boxOf(element: *Instance, pseudo: ?[]const u8) ?LayoutNode {
    return if (pseudo) |its| boxNamed(element, its) else idOf(element, .none);
}

/// Every box that the transition which `document` shows has: nothing else tells the layout of one.
pub const TransitionBoxes = struct {
    root: *Instance,
    tree: view_transitions.Shown,
    at: usize = 0,

    /// Those of `node`, if it is the document element, for a change of all of them; null where the layout has been told of it already.
    pub fn of(document: *Instance, node: *Instance, is_style: bool) ?TransitionBoxes {
        const around = documentOfRoot(bridge.getNodeBase(node) orelse return null) orelse return null;
        if (around != document) return null;
        const tree = view_transitions.shown(document) orelse return null;
        // (Each of fifty animations that ends may say so of the document element, and a place that moves is heard at once.)
        return if (!is_style or tree.tellsStyles()) .{ .root = node, .tree = tree } else null;
    }

    pub fn next(self: *TransitionBoxes) ?LayoutNode {
        const parts = std.enums.values(view_transitions.Part);
        const all = self.tree.captured();
        while (true) {
            defer self.at += 1;
            if (self.at == 0) return idOf(self.root, .view_transition);
            const index, const part = .{ (self.at - 1) / parts.len, parts[(self.at - 1) % parts.len] };
            if (index >= all.len) return null;
            if (all[index].has(part)) return (TransitionPart.of(self.tree, index, part) orelse return null).idOn(self.root);
        }
    }
};

pub const Resolved = struct {
    node: *Instance,
    pseudo: Pseudo,
    /// Of a `transition_part`.
    part: TransitionPart = undefined,
    /// The node, where the read looked it up already (`Source.resolveRead`).
    base: ?*NodeBase = null,

    fn nodeBase(self: Resolved) ?*NodeBase {
        return self.base orelse bridge.getNodeBase(self.node);
    }
};

/// What `id` names in the Browser whose heap holds `anchor` (any of its
/// Instances: the document a read is about): the node, while its slot holds
/// the occupant the id was made for; null otherwise.
pub fn resolve(anchor: *const Instance, id: LayoutNode) ?Resolved {
    return resolveIn(windowBase(@intFromPtr(anchor)), id);
}

fn resolveIn(base: u64, id: LayoutNode) ?Resolved {
    if (id.id == 0) return null;
    const offset = (id.id >> 32) << slot_shift;
    // Only a place in the heap's range of nodes is read: an id that is no
    // node's (an address handed in by mistake) names nothing.
    if (Heap.profile != .pointer32) {
        if (offset < Heap.layout.first_node_offset or offset >= Heap.layout.cage.end()) return null;
    }
    const address = base + offset;
    if (address == 0) return null;
    const node: *Instance = @ptrFromInt(@as(usize, @intCast(address)));
    const generation = runtime.SlabAllocator.generationOf(node);
    if (generation == runtime.SlabAllocator.dead_generation) return null;
    const pseudo: Pseudo = @fromBackingInt(@as(@typeInfo(Pseudo).@"enum".tag_type, @truncate(id.id >> generation_bits)));
    if (pseudo == .transition_part) {
        @branchHint(.unlikely);
        const part: TransitionPart = @bitCast(@as(u27, @truncate(id.id)));
        return if (part.captured(node) != null) .{ .node = node, .pseudo = pseudo, .part = part } else null;
    }
    if ((generation & generation_mask) != (id.id & generation_mask)) return null;
    return .{ .node = node, .pseudo = pseudo };
}

/// The id a read about `node` (or null: none) passes the platform.
pub fn nodeId(node: ?*Instance) LayoutNode {
    return if (node) |n| idOf(n, .none) else .none;
}

/// The node a renderer's id names, for a read that answers one (hitTest,
/// offsetParent): a pseudo-element's box answers its element.
pub fn nodeOf(anchor: *const Instance, id: LayoutNode) ?*Instance {
    const resolved = resolve(anchor, id) orelse return null;
    return resolved.node;
}

/// The source's context: one per Browser, kept by its platform state.
pub const Source = struct {
    allocator: std.mem.Allocator,
    /// The Browser whose heap issues its nodes: every id of the Browser
    /// names a slot in that heap's window.
    scope: *runtime.BrowserScope,
    /// What `text` answers for a pseudo-element: valid until the next read.
    scratch: std.ArrayList(u8) = .empty,
    /// What `nameOf` answered last.
    part_name: std.ArrayList(u8) = .empty,
    /// What `shownText` answered last.
    shown: shown_text.Shown = .{},
    /// The steps of the calculations in what `style` answered last.
    steps: std.ArrayList(platform.LayoutStep) = .empty,
    /// The tracks, names and areas of its grid, and its place in one.
    grids: std.heap.ArenaAllocator,
    /// The pictures among what is written in it.
    pictures: std.ArrayList(platform.LayoutPicture) = .empty,
    /// What each ::first-letter that a layout has a box of is in, by the number of its block (`letterStyle`).
    // tombstones: nothing is taken out but all of them at once.
    letters: std.AutoHashMapUnmanaged(u64, LayoutNode) = .empty,
    /// What is asked is asked of a first line (`onFirstLine`).
    line: Line = .{},
    /// What knows the words of Thai and its kin (`wordsIn`), from the first text in one of these on.
    words: if (script_engine.capabilities.words_of_languages != .unsupported) ?*script_engine.LanguageWords else ?noreturn = null,
    /// The Browser's platform, which `revision` reads the environment's
    /// revision from (html.platform_state sets it with the source): a
    /// read's revision asks no supplement lookup for it.
    browser: ?*platform.BrowserPlatform = null,
    /// The layout passes begun and not ended (protocol 6.9
    /// LayoutSource.beginPass; GitHub #586), innermost last: the first
    /// `pass_capacity` each with its slot's style reader, any past them read
    /// unscoped. A pass nests only inside another document's.
    passes: [pass_capacity]Pass = @splat(.{}),
    pass_depth: u32 = 0,
    /// The :read-write tests `elementState` made for an editing host's
    /// line (HTML's isContentEditable, which walks the ancestors), over the
    /// Browser's reads: what a test reads to see that an element that
    /// cannot be an editing host's root asks none (GitHub #637).
    read_write_tests: u64 = 0,
    /// A picture is made (box_paint.zig), and this is its.
    picturing: ?*box_paint.Picturing = null,
    /// How many pictures of pages have been asked for: none for a page that nobody looks at (a test counts them).
    pictures_made: u64 = 0,

    /// The source of `scope`'s Browser. Its heap may not exist yet - the
    /// platform state is made as the Browser starts, the heap with its first
    /// object (BrowserScope.heapEngine) - so its window is read when an id
    /// is resolved, by which time a node exists to name.
    pub fn init(allocator: std.mem.Allocator, scope: *runtime.BrowserScope) Source {
        return .{ .allocator = allocator, .scope = scope, .grids = .init(allocator) };
    }

    fn resolveId(self: *const Source, id: LayoutNode) ?Resolved {
        const heap = self.scope.heap orelse return null;
        return resolveIn(windowBase(@intFromPtr(heap)), id);
    }

    /// `resolveId` for a read of a node: while a pass is open, only a node
    /// of the pass's document resolves (protocol 6.9: a pass reads its
    /// document's flat tree). A renderer keeps reported changes by node id
    /// and reads them at its next layout, by when a reported node may have
    /// moved into another document - adopted with the subtree it was built
    /// in, or moved after a style change. That node is in no flat tree of
    /// this document, and reads as no node at all, as one freed since does
    /// (`kind` .none, no style, no children). Read as this document's, its
    /// style was resolved in the other document, whose media queries read
    /// that document's viewport - for an iframe's, its container's box: a
    /// layout of this document inside its own pass
    /// (crane/blk9-svg-use-lifetime.html; GitHub #635). A read outside any
    /// pass, or in a pass whose document did not resolve, is not narrowed.
    fn resolveRead(self: *const Source, id: LayoutNode) ?Resolved {
        var resolved = self.resolveId(id) orelse return null;
        if (self.pass_depth == 0 or self.pass_depth > pass_capacity) return resolved;
        const pass = &self.passes[self.pass_depth - 1];
        const document = pass.document_base orelse return resolved;
        const base = bridge.getNodeBase(resolved.node) orelse return null;
        resolved.base = base;
        if (base == document) return resolved;
        // The node document's identity (NodeBase.documentKey: the word it
        // keeps, read with no lookup) against the pass document's, kept at
        // beginPass: every read of a pass asks, so it costs one compare
        // [ruling lazy635-36].
        if (base.documentKey() != pass.document_key) return null;
        return resolved;
    }

    /// What the style engine calls the pseudo-element that `resolved` is, without its "::"; null for an element. Until the next question.
    fn nameOf(self: *Source, resolved: Resolved) std.mem.Allocator.Error!?[]const u8 {
        return switch (resolved.pseudo) {
            .none => null,
            .transition_part => try self.nameOfPart(resolved),
            else => |pseudo| pseudoName(pseudo),
        };
    }

    noinline fn nameOfPart(self: *Source, resolved: Resolved) std.mem.Allocator.Error![]const u8 {
        const captured_ = resolved.part.captured(resolved.node) orelse return "";
        dropping.all(&self.part_name);
        try self.part_name.print(self.allocator, "{s}{s})", .{ resolved.part.part.prefix(), captured_.name });
        return self.part_name.items;
    }

    /// The style of what `id` names, which is `resolved`.
    fn styleOfBox(self: *Source, id: LayoutNode, resolved: Resolved) style_engine.Error!?style_engine.HeldStyle {
        return if (resolved.pseudo == .none) self.heldStyleOf(id, resolved.node) else self.readStyleOf(resolved.node, try self.nameOf(resolved));
    }

    /// The element that `element` is in, in the flat tree; null for the root.
    pub fn elementAround(self: *Source, element: *Instance) ?*Instance {
        const around = self.resolveRead(parentOf(self, idOf(element, .none))) orelse return null;
        const base = around.nodeBase() orelse return null;
        return if (base.node_type == NodeBase.ELEMENT_NODE) around.node else null;
    }

    pub fn deinit(self: *Source) void {
        // A pass left open (a renderer that never ended it) holds a scope.
        while (self.pass_depth > 0) endPassOf(self);
        for (&self.passes) |*pass| {
            if (pass.reader) |*reader| reader.deinit();
            pass.numbered.deinit(self.allocator);
        }
        if (script_engine.capabilities.words_of_languages != .unsupported) if (self.words) |words| script_engine.closeLanguageWords(words);
        self.line.leave();
        self.line.blocks.deinit(self.allocator);
        self.line.layers.deinit(self.allocator);
        self.line.styles.deinit(self.allocator);
        self.scratch.deinit(self.allocator);
        self.part_name.deinit(self.allocator);
        self.shown.deinit(self.allocator);
        self.steps.deinit(self.allocator);
        self.grids.deinit();
        self.pictures.deinit(self.allocator);
        self.letters.deinit(self.allocator);
    }

    /// Whether the element of number `id`, whose style is `values`, remembers how large it is (a `contain-intrinsic-*` or the `content-visibility` of it says
    /// `auto`), or did until now (`rememberedSize`): it is laid out by more than its style.
    fn isAskedForSize(self: *Source, id: LayoutNode, values: *const ComputedStyle) bool {
        // (What it looks like on a first line says nothing of the element: `onFirstLine`.)
        if (self.line.isOn()) return false;
        if (values.keyword(.content_visibility) == .auto) return true;
        if (css.sizing_values.saysAuto(values.get(.contain_intrinsic_width)) or css.sizing_values.saysAuto(values.get(.contain_intrinsic_height))) return true;
        const pass = self.openPass() orelse return true;
        const sizes = pass.remembered orelse return false;
        return sizes.elements.contains(id.id);
    }

    /// Whether the element of number `id`, whose style is `values`, snaps what is scrolled in it, or is what a scroll container around it snaps to, or was
    /// until now (`noteSnapped`): the document has it by its number.
    fn isSnapped(self: *Source, id: LayoutNode, values: *const ComputedStyle) bool {
        // (Nor does that: `isAskedForSize`.)
        if (self.line.isOn()) return false;
        const computed: Read = .{ .style = values };
        if (computed.hasOwn(.scroll_snap_type) and !computed.get(.scroll_snap_type).isKeyword(.none) or
            computed.hasOwn(.scroll_snap_align) and !computed.get(.scroll_snap_align).isKeyword(.none)) return true;
        const pass = self.openPass() orelse return true;
        const snaps = pass.snaps orelse return false;
        return snaps.has(id.id);
    }

    /// The innermost open pass; null outside any, and in one past those kept
    /// (`passes`).
    fn openPass(self: *Source) ?*Pass {
        if (self.pass_depth == 0 or self.pass_depth > pass_capacity) return null;
        return &self.passes[self.pass_depth - 1];
    }

    /// The computed style of `element`, which `id` names, held for the caller
    /// (dom.style.HeldStyle). A pass keeps the one it read last: what a
    /// renderer asks of a node it was told of - whether its style changed, its
    /// number, its values - is one read of the style engine (GitHub #847).
    fn heldStyleOf(self: *Source, id: LayoutNode, element: *Instance) style_engine.Error!?style_engine.HeldStyle {
        // held-style: the caller releases it
        if (self.line.isOn() or (self.picturing != null and self.pass_depth == 0)) return self.readStyleOf(element, null);
        const pass = self.openPass() orelse {
            return style_engine.computedStyle(element, null);
        };
        if (pass.last) |last| {
            if (last.id == id.id) return held_style.hold(element.ctx, last.held.style);
            last.held.release();
            pass.last = null;
        }
        // held-style: the caller releases it, as it does the other two answers
        const held = (try self.readStyleOf(element, null)) orelse return null;
        errdefer held.release();
        const kept = held_style.hold(element.ctx, held.style);
        pass.last = .{ .id = id.id, .held = kept };
        return held;
    }

    /// The pass keeps `computed`, the style of `element`, which `id` names, that
    /// it read just now, for what it is asked next (`heldStyleOf`).
    fn keep(self: *Source, id: LayoutNode, element: *Instance, computed: *const ComputedStyle) void {
        const pass = self.openPass() orelse return;
        const held = held_style.hold(element.ctx, computed);
        if (pass.last) |last| last.held.release();
        pass.last = .{ .id = id.id, .held = held };
    }

    /// The computed style of `element`, or of its pseudo-element `pseudo`, held
    /// for the caller: the one that is there, where it is current, else read. A
    /// picture has it with the colors of a visited link, where it is in one.
    pub fn readStyleOf(self: *Source, element: *Instance, pseudo: ?[]const u8) style_engine.Error!?style_engine.HeldStyle {
        const held = (try self.ownStyleOf(element, pseudo)) orelse return null;
        // (No layout is made of these colors: a pass can be opened while a picture is made.)
        if (self.picturing) |picturing| if (self.pass_depth == 0) if (picturing.seen) |*seen| return try seen.of(element, pseudo, held);
        return held;
    }

    /// `readStyleOf`, as script has it.
    fn ownStyleOf(self: *Source, element: *Instance, pseudo: ?[]const u8) style_engine.Error!?style_engine.HeldStyle {
        if (self.line.isOn()) if (try self.styleOnLine(element, pseudo)) |on_line| return on_line;
        return self.styleAnywhere(element, pseudo);
    }

    /// The same, whatever line it is asked of.
    pub fn styleAnywhere(self: *Source, element: *Instance, pseudo: ?[]const u8) style_engine.Error!?style_engine.HeldStyle {
        if (pseudo) |pseudo_name| {
            if (self.letters.count() != 0 and std.mem.eql(u8, pseudo_name, pseudoName(.first_letter))) return self.styleOfLetter(element);
            for ([_]Pseudo{ .before_marker, .after_marker, .legend_marker }) |nested| if (std.mem.eql(u8, pseudo_name, pseudoName(nested))) return self.styleOfNested(element, nested);
        }
        const reader = self.passReader() orelse {
            return style_engine.computedStyle(element, pseudo);
        };
        if (pseudo) |pseudo_name| {
            const there = (try reader.walkPseudo(element, pseudo_name)) orelse {
                return style_engine.computedStyle(element, pseudo_name);
            };
            return held_style.hold(element.ctx, there);
        }
        return held_style.hold(element.ctx, (try reader.walkStyle(element)) orelse return null);
    }

    /// The style of the marker of a ::before, an ::after or a legend, which inherits from that.
    noinline fn styleOfNested(self: *Source, element: *Instance, marker: Pseudo) style_engine.Error!?style_engine.HeldStyle {
        const above = (try self.styleAnywhere(element, pseudoName(marker.itemOf().?))) orelse return null;
        defer above.release();
        return style_engine.styleUnder(element, pseudoName(marker), above.style, self.openPass() != null);
    }

    /// The style of the ::first-letter of `element`, which inherits from what the letter is in: the innermost element around it, or a pseudo-element of that one.
    fn styleOfLetter(self: *Source, element: *Instance) style_engine.Error!?style_engine.HeldStyle {
        const around = self.resolveRead(self.letters.get(idOf(element, .none).id) orelse return null) orelse return null;
        const above = (try self.ownStyleOf(around.node, if (around.pseudo == .none) null else pseudoName(around.pseudo))) orelse return null;
        defer above.release();
        return style_engine.styleUnder(element, pseudoName(.first_letter), above.style, self.openPass() != null);
    }

    /// What the pseudo-element `of` of `element` inherits from: the element, but for the marker of a ::before or an ::after and for a ::first-letter.
    pub fn outerOf(self: *Source, element: *Instance, of: []const u8) struct { node: *Instance, pseudo: ?[]const u8 } {
        for ([_]Pseudo{ .before_marker, .after_marker }) |nested| if (std.mem.eql(u8, of, pseudoName(nested))) return .{ .node = element, .pseudo = pseudoName(nested.itemOf().?) };
        if (self.letters.count() != 0 and std.mem.eql(u8, of, pseudoName(.first_letter))) if (self.letters.get(idOf(element, .none).id)) |id| if (self.resolveRead(id)) |around|
            return .{ .node = around.node, .pseudo = if (around.pseudo == .none) null else pseudoName(around.pseudo) };
        return .{ .node = element, .pseudo = null };
    }

    /// The style that `element`, or its pseudo-element `pseudo`, has on the first line that is asked of; null where it is not in the block of that.
    fn styleOnLine(self: *Source, element: *Instance, pseudo: ?[]const u8) style_engine.Error!?style_engine.HeldStyle {
        const block = (self.resolveRead(self.line.holder) orelse return null).node;
        const own = pseudo orelse return self.elementOnLine(element, block);
        const is_letter = std.mem.eql(u8, own, pseudoName(.first_letter));
        if (!is_letter and !std.mem.eql(u8, own, pseudoName(.before)) and !std.mem.eql(u8, own, pseudoName(.after))) return null;
        const around: Resolved = if (is_letter) self.resolveRead(self.letters.get(idOf(element, .none).id) orelse return null) orelse return null else .{ .node = element, .pseudo = .none };
        const above = (try if (around.pseudo == .none) self.elementOnLine(around.node, block) else self.styleOnLine(around.node, pseudoName(around.pseudo))) orelse return null;
        defer above.release();
        return style_engine.styleUnder(element, own, above.style, self.openPass() != null);
    }

    /// `element` in `block`, which has the line, or this itself: each ::first-line is in that ("<P><P::first-line>", 2.1.1), the outermost one's around the others, and what is on the line inherits from them.
    fn elementOnLine(self: *Source, element: *Instance, block: *Instance) style_engine.Error!?style_engine.HeldStyle {
        const line = &self.line;
        if (line.styles.get(element)) |known| return held_style.hold(element.ctx, known.style);
        var made: style_engine.HeldStyle = undefined;
        if (element == block) {
            made = (try self.styleAnywhere(block, null)) orelse return null;
            errdefer made.release();
            for (line.blocks.items) |one| {
                const its = (self.resolveRead(one) orelse continue).node;
                const above = made;
                made = (try style_engine.styleUnder(its, "first-line", above.style, self.openPass() != null)) orelse continue;
                above.release();
                try line.layers.append(self.allocator, .{ .node = its, .held = held_style.hold(element.ctx, made.style) });
            }
        } else {
            const above = (try self.elementOnLine(self.elementAround(element) orelse return null, block)) orelse return null;
            defer above.release();
            made = (try style_engine.styleUnder(element, null, above.style, self.openPass() != null)) orelse return null;
        }
        errdefer made.release();
        try line.styles.put(self.allocator, element, made);
        return held_style.hold(element.ctx, made.style);
    }

    /// The reader of the innermost open pass, its scope opened now if this is
    /// its first style read: a read of an element whose parent it read, and
    /// whose style nothing made stale, is a few compares (TreeStyleReader.
    /// walkStyle). A pass asks about each element that it was told of, and a
    /// change of the page's colours tells of all (GitHub #1139). Null outside
    /// any pass, or with no memory for one.
    fn passReader(self: *Source) ?*style_engine.TreeStyleReader {
        openPassScope(self);
        const pass = self.openPass() orelse return null;
        return (pass.scope orelse return null).reader();
    }

    /// `elementState` of `element`, which `id` names and whose style the
    /// caller holds, `computed`: asked for its number and for its values.
    fn stateOf(self: *Source, id: LayoutNode, element: *Instance, computed: *const ComputedStyle) ElementState {
        const pass = self.openPass() orelse return elementState(self, element, computed);
        const last = if (pass.last) |*last| last else return elementState(self, element, computed);
        if (last.id != id.id) return elementState(self, element, computed);
        if (last.state == null) last.state = elementState(self, element, computed);
        return last.state.?;
    }

    /// Whether the renderer is told that the box of an element of the style
    /// `computed` is a size container's: once a style of the document asked for the
    /// size of one, and where the box can be contained.
    fn holdsSize(self: *Source, computed: *const ComputedStyle) bool {
        const pass = self.openPass() orelse return false;
        if (!pass.containers) return false;
        const read: Read = .{ .style = computed };
        if (css.container_values.sizeType(read.get(.container_type)) == null) return false;
        return Containment.of(read, displayOf(read.display())).size != .none;
    }

    /// Whether the box of `element`, whose style is `computed`, is a size container's.
    /// That of a foreignObject is none, whatever its style says (`asForeign`), nor is a
    /// `<br>` or a `<wbr>`: it is a part of the text around it, and has no box.
    fn isContainer(self: *Source, element: *Instance, computed: *const ComputedStyle) bool {
        return self.holdsSize(computed) and !isForeignObject(element) and !isBreak(element);
    }

    /// Which pseudo-elements of `element`, which `id` names, have a box: one
    /// more question about a node the renderer asked its style of.
    fn generatedPseudos(self: *Source, id: LayoutNode, element: *Instance) style_engine.Error!style_engine.GeneratedPseudos {
        const held = (try self.heldStyleOf(id, element)) orelse return .{};
        defer held.release();
        return style_engine.generatedPseudosForLayoutChecked(element, held.style, self.passReader());
    }

    /// The LayoutSource the platform is handed (setLayoutSource). `self`
    /// must outlive every 6.9 call of its Browser.
    pub fn layoutSource(self: *Source) platform.LayoutSource {
        return .{
            .context = self,
            .children = children,
            .kind = kind,
            .text = text,
            .name = name,
            .attribute = attribute,
            .style = style,
            .naturalSize = naturalSize,
            .viewportSize = viewportSize,
            .quirksMode = quirksMode,
            .revision = revision,
            .parent = parentOf,
            .beginPass = beginPass,
            .endPass = endPass,
            .passRanOutOfMemory = passRanOutOfMemory,
            .scrolled = scrolled,
            .anchorHints = anchorHints,
            .anchorGone = anchorGone,
            .boxesMade = boxesMade,
            .shownText = shownText,
            .isIdeographic = isTextIdeographic,
            .hanOf = hanOfText,
            .letterStyle = letterStyle,
            .onFirstLine = onFirstLine,
            .styleChanged = styleChanged,
            .styleNumber = styleNumber,
            .pulledInputs = pulledInputs,
            .heldBack = heldBack,
            .topLayer = topLayer,
            .animatedLayers = animatedLayers,
            .captured = captured,
            .containerSized = containerSized,
            .passEnds = passEnds,
            .transform = boxTransforms,
            .corners = boxCorners,
            .clipPathAt = clipPathAt,
            .floatShape = floatShape,
            .lettersInk = lettersInk,
            .foreignObjects = foreignObjects,
            .paint = paintBox,
            .textLook = textLook,
            .caret = caretOf,
            .controlLabel = controlLabel,
            .fieldHint = fieldHint,
            .markerOf = markerOf,
            .fontFile = fontFile,
            .math = mathOf,
            .pageName = pageNameOf,
            .wordsIn = wordsIn,
        };
    }
};

/// Protocol 6.9 LayoutSource.containerSized: how large the content box of a size
/// query container is now. The styles that asked for it are made again where they may
/// be others (dom.style.container_sizes).
fn containerSized(context: ?*anyopaque, document: LayoutNode, node: LayoutNode, has_box: bool, width: f64, height: f64) callconv(.c) void {
    const self = sourceOf(context);
    const of = (self.resolveId(document) orelse return).node;
    const pass = self.openPass() orelse return;
    const container = self.resolveRead(node) orelse return style_engine.containerWent(of, node.id);
    // What is read next may be another style of the element that was read last.
    if (pass.last) |last| last.held.release();
    pass.last = null;
    // ("Container queries use CSS pixels": the element's own.)
    const zoom = @import("zoom.zig").used(container.node);
    style_engine.layoutSaid(of, container.node, node.id, if (has_box) .{ .width = width / zoom, .height = height / zoom } else null, zoom) catch noteOutOfMemory(self);
}

/// The size containers of `document` whose zoom is another one than they were counted with: as large on the page as they were, or told of already, and of other px of
/// their own. Whether there was one.
noinline fn countZoomedAgain(self: *Source, document: *Instance) bool {
    const records = style_engine.takeZoomedContainers(document) orelse return false;
    var is_one = false;
    // (What is said of one changes its record, and none comes or goes. But the list of them may be in another place then.)
    for (0..records.count()) |at| {
        const id = records.keys()[at];
        const record = records.values()[at];
        const container = self.resolveRead(.{ .id = id }) orelse continue;
        const zoom = @import("zoom.zig").used(container.node);
        if (zoom == record.zoom) continue;
        is_one = true;
        const by = record.zoom / zoom;
        style_engine.layoutSaid(document, container.node, id, .{ .width = record.size.width * by, .height = record.size.height * by }, zoom) catch noteOutOfMemory(self);
    }
    return is_one;
}

/// Protocol 6.9 LayoutSource.passEnds: what the renderer has left to read when
/// nothing was reported.
fn passEnds(context: ?*anyopaque, document: LayoutNode) callconv(.c) platform.LayoutRest {
    const self = sourceOf(context);
    const of = (self.resolveId(document) orelse return .nothing).node;
    const pass = self.openPass() orelse return .nothing;
    const is_counted_again = countZoomedAgain(self, of);
    const rest = style_engine.layoutEnds(of);
    if (rest == .whole) pass.containers = true;
    if (pass.last) |last| last.held.release();
    pass.last = null;
    // The texts of counters are the last thing that is settled, once every style is there.
    if (rest == .nothing and (is_counted_again or settleTexts(self, of, true))) return .reported;
    return rest;
}

/// Have the texts counted again that the open pass, of `document`, shows, where something that they are counted from has changed
/// (dom.style.generated_text; GitHub #1187). Whether the layout was told of one that is another now.
fn settleTexts(self: *Source, document: *Instance, ends: bool) bool {
    if (!generated_text.isKept(document)) return false;
    const reader = self.passReader() orelse return false;
    return generated_text.settle(document, reader, ends) catch {
        noteOutOfMemory(self);
        return false;
    };
}

/// What of `anchors` the element knows, and its style does not.
fn treesOfAnchors(resolved: Resolved, grids: std.mem.Allocator, anchors: *platform.LayoutAnchors) std.mem.Allocator.Error!void {
    anchors.implicit = implicitAnchorOf(resolved);
    var around: std.ArrayList(platform.LayoutAnchors.Name) = .empty;
    var wanted = anchors.default_name.tree;
    for (0..anchors.question_count + 1) |i| {
        if (i > 0) wanted = anchors.questionsOf()[i - 1].name.tree;
        while (wanted != 0) {
            const is_known = for (around.items) |step| {
                if (step.tree == wanted) break true;
            } else false;
            if (is_known) break;
            const outer = style_engine.scopeAround(resolved.node, wanted);
            try around.append(grids, .{ .tree = wanted, .name = outer });
            wanted = outer;
        }
    }
    anchors.around = around.items.ptr;
    anchors.around_count = @intCast(around.items.len);
}

/// The styles that the `@position-try` rules make which the fallbacks in `computed` name (6.4), each in its option of `anchors`.
fn rulesOfAnchors(resolved: Resolved, grids: std.mem.Allocator, zoom: f64, computed: *const ComputedStyle, anchors: *platform.LayoutAnchors) style_engine.Error!void {
    const said = (Read{ .style = computed }).get(.position_try_fallbacks);
    if (said != .try_fallbacks or anchors.option_count == 0) return;
    const pseudo: ?[]const u8 = if (resolved.pseudo == .none) null else pseudoName(resolved.pseudo);
    for (said.try_fallbacks.list.options, @constCast(anchors.optionsOf())) |*option, *to| {
        if (option.* != .named) continue;
        const rule = try css.serialize.serializeIdentifier(grids, option.named.name orelse continue);
        const held = (try style_engine.fallbackStyle(resolved.node, pseudo, .{ .name = rule, .scope = said.try_fallbacks.scope }, true)) orelse continue;
        defer held.release();
        const its = try grids.create(LayoutStyle);
        its.* = .{};
        const steps = try grids.create(std.ArrayList(platform.LayoutStep));
        steps.* = .empty;
        try fill(held.style, .{ .steps = steps, .allocator = grids, .grids = grids, .zoom = zoom }, its);
        // (The layout reads of it how large the box is and where it stands.)
        its.grid = null;
        its.placement = null;
        its.fonts = null;
        its.picture_count = 0;
        if (its.anchors) |own| {
            const asked = @constCast(own);
            asked.options = null;
            asked.option_count = 0;
            try treesOfAnchors(resolved, grids, asked);
        }
        to.style = its;
        to.is_none = false;
    }
}

/// CSS Anchor Positioning 1 2.4.1: a pseudo-element's "is its originating element"; that of a popover is what has shown it (HTML 6.12.1, "show popover").
fn implicitAnchorOf(resolved: Resolved) LayoutNode {
    if (resolved.pseudo != .none) return idOf(resolved.node, .none);
    const layer = (top_layer.ofDocument(documentOf(resolved.nodeBase() orelse return .none) orelse return .none, false) catch null) orelse return .none;
    const entry = layer.find(resolved.node) orelse return .none;
    return idOf(entry.source.get() orelse return .none, .none);
}

/// The elements of the document's top layer, the lowest first (protocol 6.9
/// LayoutSource.topLayer), those that wait to leave it among them (CSS Position 4
/// 3.3): they are rendered there while their `overlay` is auto. One that is in
/// it twice - a popover that is made fullscreen - is where it came last.
///
/// What shows a transition comes behind all of them (CSS View Transitions 1 4, "view transition layer").
fn topLayer(context: ?*anyopaque, id: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
    const document = (sourceOf(context).resolveRead(id) orelse return 0).node;
    const count = elementsOnTop(document, out, capacity);
    if (view_transitions.shown(document) == null) return count;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return count;
    if (count < capacity) out[count] = idOf(root, .view_transition);
    return count + 1;
}

fn elementsOnTop(document: *Instance, out: [*]LayoutNode, capacity: u32) u32 {
    const layer = (top_layer.ofDocument(document, false) catch null) orelse return 0;
    const entries = layer.entries.items;
    var count: u32 = 0;
    for (entries, 0..) |entry, i| {
        const node = entry.node() orelse continue;
        if (!entry.isTopLayerMember()) continue;
        const again = for (entries[i + 1 ..]) |later| {
            if (later.isTopLayerMember() and later.node() == node and later.picker == entry.picker) break true;
        } else false;
        if (again) continue;
        if (count < capacity) out[count] = idOf(node, if (entry.picker) .picker else .none);
        count += 1;
    }
    return count;
}

/// LayoutSource.animatedLayers.
fn animatedLayers(context: ?*anyopaque, id: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
    const document = (sourceOf(context).resolveRead(id) orelse return 0).node;
    var effects = effect_stack.applying(document.ctx, &effect_stack.makesLayer, true) orelse return 0;
    var count: u32 = 0;
    while (effects.next()) |effect| {
        const element = effect.targetElement() orelse continue;
        if (documentOf(bridge.getNodeBase(element) orelse continue) != document) continue;
        const pseudo: Pseudo = if (effect.pseudo) |its| pseudoNamed(its) else .none;
        if (pseudo == .none and effect.pseudo != null) continue;
        if (count < capacity) out[count] = idOf(element, pseudo);
        count += 1;
    }
    return count;
}

/// LayoutSource.captured.
fn captured(context: ?*anyopaque, id: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
    const document = (sourceOf(context).resolveRead(id) orelse return 0).node;
    var list: Collector = .{ .out = out, .capacity = capacity };
    var elements = view_transitions.capturedIn(document) orelse return 0;
    const root = interfaces.Document.get_documentElement(document) catch null;
    list.add(if (root != null and view_transitions.shown(document) != null) idOf(root.?, .view_transition) else .none);
    while (elements.next()) |element| list.add(idOf(element, .none));
    return list.count;
}

/// The most passes `Source` keeps a reader for at once: a document's, and
/// the few another document's may nest (none does today).
const pass_capacity = 4;

/// One layout pass's style reads (GitHub #586): a TreeStyleReader scope
/// open on the pass's document from its first style read to `endPass`, so
/// every style read the pass makes - `style`, `children`'s pseudo-elements,
/// `text`'s generated content, through style_engine.computedStyle and
/// generatedPseudosForLayout - takes the scope's reader (#597's rule): its
/// inputs prepared once, each read starting at the nearest lineage entry
/// read before it - in a layout's tree-order walk, its parent - instead of
/// preparing again and validating its lineage from the root. A layout pass
/// runs no script and changes nothing (the LayoutSource contract), which is
/// what a scope requires; Blink and Gecko lay out from the computed styles
/// their last style recalc left, read off the layout objects and frames.
/// Before it, about two thirds of a forced read's style reads after an
/// ancestor's class change were the layout's, each with its own setup.
///
/// The scope opens at the pass's first style read (`openPassScope`), not at
/// `beginPass`: a pass that reads no style - an attribute no box reads, a
/// class set to the value it had - pays nothing for it (the first cut opened
/// it at every pass: tests/perf's style.geometry-read-same-class-3000 read
/// 1.044 instructions on Linux). The slot's reader is made at its first
/// scope and kept, reset at each pass's end (`TreeStyleReader.reset`): its
/// lineage's buffer - the deepest lineage a pass read, about 64 bytes an
/// entry - stays with the Browser's source, so a pass grows into it rather
/// than allocating it again.
const Pass = struct {
    /// Made at the slot's first scope; kept, with its lineage's buffer.
    reader: ?style_engine.TreeStyleReader = null,
    /// The pass's document, until its first style read opens the scope.
    document: ?*Instance = null,
    /// The open scope, from the pass's first style read to its end.
    scope: ?style_engine.ReadScope = null,
    /// The pass's document's node, for the whole pass: the node document
    /// every node a read of the pass resolves must have (`resolveRead`).
    document_base: ?*NodeBase = null,
    /// Its key as a node document (NodeBase.keyAsDocument), what the nodes
    /// of this document answer for NodeBase.documentKey.
    document_key: usize = 0,
    /// A read of the pass ran out of memory and answered as if its node had
    /// nothing (`noteOutOfMemory`): the renderer keeps none of the pass.
    ran_out: bool = false,
    /// The computed style the pass read last, and whose (`heldStyleOf`). It
    /// and those of `numbered` are held by the native call the pass is in, as
    /// dom.style.HeldStyle asks: `endPassOf` gives them back before that call
    /// returns, and nothing runs script before (`scope`'s hold).
    /// `state` is what the element's box takes from HTML's state, once asked.
    last: ?struct { id: u64, held: style_engine.HeldStyle, state: ?ElementState = null } = null,
    /// The styles with a number (`styleNumber`), each at the place its number
    /// says, its list kept for the next pass while it is short.
    numbered: NumberedStyles = .empty,
    /// The style recalculation the pass's reads are for the script that waits
    /// for them (Long Animation Frames 3.2.3): begun by the first style one of
    /// them resolves, ended when the renderer has made its boxes (`boxesMade`),
    /// or with the pass. One an element read the clock twice for each.
    recalculation: ?script_timing.StyleWork = null,
    /// The layout the pass is from there on, ended with the pass.
    layout: ?script_timing.StyleWork = null,
    /// The document's styles ask how large its size containers are, so the
    /// renderer is told which boxes are some (LayoutStyle.size_container).
    containers: bool = false,
    /// The elements of the document that remember how large they were, once something in it asked for that (`rememberedSize`).
    remembered: ?*const @import("style/remembered_sizes.zig").RememberedSizes = null,
    /// What in the document snaps when it is scrolled, once something in it says so (`noteSnapped`).
    snaps: ?*const @import("style/scroll_snaps.zig").ScrollSnaps = null,
    /// What the document's styles are made by; and the fonts that its texts have, once there are some (`languageFontsOf`): no script runs in a pass, and so they stay.
    styles: ?*style_engine.StyleEngine = null,
    fonts: ?*@import("style/font_loading.zig").Set = null,

    /// The longest list `numbered` is kept with.
    const numbered_kept = 64;
};

/// A computed style with a number, held, and what its element's box takes from
/// HTML's state beside it: everything `style` answers from.
const NumberedStyle = struct {
    held: style_engine.HeldStyle,
    state: ElementState,

    /// A style that may have a number: the same one as another whose values
    /// for a layout are at the same addresses. Two elements that match the
    /// same declarations share their groups of values (ComputedStyle.clone,
    /// adoptEqualGroups: the matched-properties cache), and a group held by a
    /// style with a number is not freed, so nothing else takes its address.
    const Asked = struct { style: *const ComputedStyle, state: ElementState };

    const Adapted = struct {
        pub fn hash(_: Adapted, asked: Asked) u32 {
            var out: u64 = @as(u47, @bitCast(asked.state));
            inline for (layout_groups) |g| out = (std.math.rotl(u64, out, 23) ^ @intFromPtr(asked.style.slots[g.group])) *% 0x9e3779b97f4a7c15;
            return @truncate(out >> 32);
        }
        pub fn eql(_: Adapted, asked: Asked, kept: NumberedStyle, _: usize) bool {
            if (asked.state != kept.state) return false;
            if (asked.style == kept.held.style) return true;
            inline for (layout_groups) |g| if (asked.style.slots[g.group] != kept.held.style.slots[g.group]) return false;
            // (Their effects are not in the hash: the rows of a list that differ in a color have one number.)
            return !effectsMayDiffer(asked.style, kept.held.style) or Effects.of(asked.style, false) == Effects.of(kept.held.style, false);
        }
    };

    const Context = struct {
        pub fn hash(_: Context, kept: NumberedStyle) u32 {
            return (Adapted{}).hash(.{ .style = kept.held.style, .state = kept.state });
        }
        pub fn eql(_: Context, a: NumberedStyle, b: NumberedStyle, index: usize) bool {
            return (Adapted{}).eql(.{ .style = a.held.style, .state = a.state }, b, index);
        }
    };
};

const NumberedStyles = std.ArrayHashMapUnmanaged(NumberedStyle, void, NumberedStyle.Context, true);

fn beginPass(context: ?*anyopaque, document: LayoutNode) callconv(.c) void {
    const self = sourceOf(context);
    openPassOf(self, document);
    // What came or went since the last pass is counted first, so that this one reads it all at once.
    const pass = self.openPass() orelse return;
    if (pass.document) |of| _ = settleTexts(self, of, false);
}

fn openPassOf(self: *Source, document: LayoutNode) void {
    defer self.pass_depth += 1;
    if (self.pass_depth >= pass_capacity) return;
    const pass = &self.passes[self.pass_depth];
    pass.scope = null;
    pass.document = null;
    pass.document_base = null;
    pass.document_key = 0;
    pass.ran_out = false;
    pass.styles = null;
    pass.fonts = null;
    const resolved = self.resolveId(document) orelse return;
    if (resolved.pseudo != .none) return;
    pass.document = resolved.node;
    const base = bridge.getNodeBase(resolved.node) orelse return;
    if (base.node_type != NodeBase.DOCUMENT_NODE) return;
    pass.document_base = base;
    pass.document_key = base.keyAsDocument();
    pass.styles = style_engine.engineOf(resolved.node);
    const rare = if (pass.styles) |styles| styles.rare else null;
    pass.containers = if (rare) |own| own.containers != null else false;
    pass.remembered = if (rare) |own| own.remembered else null;
    pass.snaps = if (rare) |own| own.snaps else null;
    if (view_transitions.shown(resolved.node)) |tree| tree.read();
}

/// A read about to read a style: the innermost pass's scope, opened now if
/// this is the pass's first.
fn openPassScope(self: *Source) void {
    if (self.pass_depth == 0 or self.pass_depth > pass_capacity) return;
    const pass = &self.passes[self.pass_depth - 1];
    if (pass.scope != null) return;
    const document = pass.document orelse return;
    if (pass.reader == null) pass.reader = .init(self.allocator);
    pass.scope = pass.reader.?.openInLayout(document);
    // A walk that lays out inside its own scope has the reader, for the pass.
    if (pass.scope.?.reader()) |reader| reader.recalculation = &pass.recalculation;
}

/// Protocol 6.9 LayoutSource.boxesMade: what the pass goes on with is no style
/// recalculation (`Pass.recalculation`), but the layout of its document (Long
/// Animation Frames 3.2.3 "begin layout"): the script's that waits for it, or
/// the rendering update's.
fn boxesMade(context: ?*anyopaque, document: LayoutNode) callconv(.c) void {
    _ = document;
    const pass = sourceOf(context).openPass() orelse return;
    defer pass.recalculation = null;
    // A pass that begins again, for the whole document (the renderer found
    // that its boxes reach the root), is in its layout already.
    if (pass.layout != null) return script_timing.endStyleOrLayoutWork(pass.recalculation);
    pass.layout = script_timing.beginLayoutAfterStyle(pass.document orelse return, pass.recalculation);
}

/// A read of the innermost open pass ran out of memory and answers as if
/// its node had nothing - no style, no generated text, no pseudo-element
/// boxes: that pass is marked, and the renderer keeps none of it (protocol
/// 6.9 passRanOutOfMemory; GitHub #635, [ruling lazy635-20]). A pass nested
/// past `pass_capacity` marks the deepest slot's, the pass it nests in: that
/// one is laid out again too, which costs a layout and loses nothing. A read
/// outside any pass marks nothing.
fn noteOutOfMemory(self: *Source) void {
    if (self.pass_depth == 0) return;
    self.passes[@min(self.pass_depth, pass_capacity) - 1].ran_out = true;
}

/// Protocol 6.9 LayoutSource.passRanOutOfMemory: whether a read of the
/// innermost open pass - `document`'s - ran out of memory.
fn passRanOutOfMemory(context: ?*anyopaque, document: LayoutNode) callconv(.c) bool {
    _ = document;
    const self = sourceOf(context);
    if (self.pass_depth == 0) return false;
    return self.passes[@min(self.pass_depth, pass_capacity) - 1].ran_out;
}

/// Protocol 6.9 LayoutSource.scrolled: a layout moved the scroll position of
/// `node`'s scrolling box, `from` where it was: to the end of what there is now, or
/// with what it is held by. The page hears of it as of any scroll (CSSOM View 13.2),
/// in the next frame, unless it is back there by then.
fn scrolled(context: ?*anyopaque, document: LayoutNode, node: LayoutNode, from: platform.Point) callconv(.c) void {
    const self = sourceOf(context);
    const of = (self.resolveId(document) orelse return).node;
    scroll_events.queueLayoutScroll(of, if (node.id == document.id) of else (self.resolveId(node) orelse return).node, from);
}

/// Protocol 6.9 LayoutSource.anchorHints: the `scroll-padding` of the scroll container - the root element's for a viewport - and what is edited in the document. A style
/// that is not made is not made for it: the layout is about to read it.
fn anchorHints(context: ?*anyopaque, node: LayoutNode, port: platform.Size, out: *platform.AnchorHints) callconv(.c) void {
    const of = (sourceOf(context).resolveId(node) orelse return).node;
    const base = bridge.getNodeBase(of) orelse return;
    const document = if (base.node_type == NodeBase.DOCUMENT_NODE) of else (interfaces.Node.get_ownerDocument(of) catch null) orelse return;
    if (@import("html").focus.editedArea(document)) |edited| out.preferred = idOf(edited, .none);
    const element = if (of != document) of else (interfaces.Document.get_documentElement(document) catch null) orelse return;
    const cached = (element_style.existingOf(element) orelse return).cached orelse return;
    const zoom = if (cached.style.flags.zoomed) @import("zoom.zig").ofStyle(element, cached.style, false) else 1;
    for (&out.padding, [_]Longhand{ .scroll_padding_top, .scroll_padding_right, .scroll_padding_bottom, .scroll_padding_left }, 0..) |*side, which, i| {
        side.* = zoom * usedLength(document.ctx.allocator, cached.style.get(which), (if (i % 2 == 0) port.height else port.width) / zoom);
    }
}

/// Protocol 6.9 LayoutSource.anchorGone.
fn anchorGone(context: ?*anyopaque, container: LayoutNode, anchor: LayoutNode) callconv(.c) LayoutNode {
    const source = sourceOf(context);
    var gone: LayoutNode = .none;
    var at = anchor;
    while (at.id != container.id) {
        const resolved = source.resolveRead(at) orelse return at;
        const base = resolved.nodeBase() orelse return gone;
        if (base.node_type == NodeBase.ELEMENT_NODE) if (source.passReader()) |reader| {
            // (Out of memory nothing is known of it, and the pass that is open hears of that by itself.)
            const computed = (reader.walkStyle(resolved.node) catch return gone) orelse return at;
            if (computed.display().box == .none) gone = at;
        };
        const up = parentOf(context, at);
        if (up.id == 0) return at;
        at = up;
    }
    return gone;
}

fn endPass(context: ?*anyopaque, document: LayoutNode) callconv(.c) void {
    _ = document;
    endPassOf(sourceOf(context));
}

fn endPassOf(self: *Source) void {
    if (self.pass_depth == 0) return;
    self.pass_depth -= 1;
    if (self.pass_depth >= pass_capacity) return;
    const pass = &self.passes[self.pass_depth];
    if (pass.containers) if (pass.document) |document| style_engine.layoutEnded(document);
    pass.document = null;
    pass.document_base = null;
    if (pass.last) |last| last.held.release();
    pass.last = null;
    for (pass.numbered.keys()) |kept| kept.held.release();
    if (pass.numbered.capacity() > Pass.numbered_kept) pass.numbered.clearAndFree(self.allocator) else dropping.all(&pass.numbered);
    // A generated text's style, read while its box was placed, is inside the
    // layout.
    script_timing.endStyleOrLayoutWork(pass.recalculation);
    pass.recalculation = null;
    script_timing.endStyleOrLayoutWork(pass.layout);
    pass.layout = null;
    const scope = pass.scope orelse return;
    if (scope.reader()) |reader| reader.recalculation = null;
    scope.close();
    pass.scope = null;
    if (pass.reader) |*reader| reader.reset();
}

// ---------------------------------------------------------------------------
// Reporting changes (protocol 6.9 invalidateLayout; GitHub #547)
// ---------------------------------------------------------------------------

/// `node`'s change, told to its document's layout when the document is laid
/// out (refcount's layout watch: a geometry read laid it out); nothing
/// otherwise - a page that reads no geometry pays one bit test. The tree
/// version's moves report through here (refcount.bumpTreeVersion), and so
/// do the style changes the style engine narrows to elements
/// (style/invalidation.zig, style/engine.zig): each a node and why, the
/// layout reading what changed again when it next lays out.
pub fn changed(node: *Instance, reason: platform.InvalidationReason) void {
    const base = bridge.getNodeBase(node) orelse return;
    const document_base = if (base.node_type == NodeBase.DOCUMENT_NODE) base else base.getNodeDocument() orelse return;
    const document = document_base.registeredInstance() orelse return;
    if (!refcount.layoutWatched(document)) return;
    tell(document, base, node, reason, null);
}

/// `changed` of `element` for its pseudo-element that is called `pseudo`, which most are told of with the element. One in the tree of a view transition has a box that its element knows nothing of, and is
/// told of by itself: with fifty of these each would be looked at for each of the others.
pub fn pseudoChanged(element: *Instance, pseudo: []const u8, reason: platform.InvalidationReason) void {
    if (!view_transitions.isViewTransitionPseudoElement(pseudo)) return changed(element, reason);
    const box = boxNamed(element, pseudo) orelse return;
    const base = bridge.getNodeBase(element) orelse return;
    const document = documentOf(base) orelse return;
    if (!refcount.layoutWatched(document)) return;
    (style_hooks.layoutBoxChanged() orelse return)(document, box, reason);
}

/// `changed` for a caller that has the node's document, which is laid out: its
/// counts say so.
pub fn changedIn(document_base: *NodeBase, node: *Instance, reason: platform.InvalidationReason) void {
    const document = document_base.registeredInstance() orelse return;
    const base = bridge.getNodeBase(node) orelse return;
    if (builtin.mode == .debug) if (base != document_base and base.getNodeDocument() != document_base) invariant.fail(@src(), "a layout is told of a node of another document");
    tell(document, base, node, reason, null);
}

/// Tell the platform's layout, through html's hook, of a change of `node`, whose base is `base`, and note what it answers: a child list, or a
/// Text's data, that it reads again anyway is told no more until it has (NodeBase.ChildFacts.layout_told; GitHub #1125).
///
/// The mark rests on this: a layout that was told keeps boxes made from the list only until its next pass, and that pass reads the list. Where it
/// does not read it - the node is not displayed, or out of the document, its contents are skipped, its slot has other nodes - it has no box made
/// from it either, and the pass that makes one reads it then. So the mark of such a node may stand for as long as it has none.
///
/// What the texts of the document are counted from may be something else where an element comes or goes, or where a details, an object or a select element
/// shows other children (dom.style.generated_text): a select's options have boxes in a list box alone. A list that is told of no more until it is read again has said so already.
fn tell(document: *Instance, base: *NodeBase, node: *Instance, reason: platform.InvalidationReason, child: ?*Instance) void {
    switch (reason) {
        .tree => generated_text.treeMoved(document, base),
        .inserted, .removed => if (child) |came| if (bridge.getNodeBase(came)) |its| if (its.node_type == NodeBase.ELEMENT_NODE) generated_text.treeMoved(document, base),
        .style, .attribute => if (element_data.ofNode(base)) |data| if (data.name.is(.html, "details") or data.name.is(.html, "object") or data.name.is(.html, "select")) generated_text.treeMoved(document, base),
        .text, .inherited, .adopted, .transform => {},
    }
    const send = style_hooks.layoutChanged() orelse return;
    switch (reason) {
        .tree, .inserted, .removed, .text, .attribute => {
            var around: Labelled = .of(document, base);
            while (around.next()) |shows| _ = send(document, shows, .tree, null);
        },
        .style, .inherited, .adopted, .transform => {},
    }
    if (!send(document, node, reason, child)) return;
    switch (reason) {
        // (A Document's children change seldom, and one that leaves may be all there is: `refcount.DocumentCounts.left` asks whether the parent
        // is connected.)
        .tree, .inserted, .removed => if (base.child_facts.leaf or base.node_type == NodeBase.DOCUMENT_NODE) return,
        .text => if (!base.child_facts.leaf) return,
        .style, .attribute, .inherited, .adopted, .transform => return,
    }
    // The mark says of every child that comes or goes from here on that all who read the list know. What is counted is counted from the elements: a
    // Text or a comment that comes is nothing to it, and the item that goes after it would be told of no more.
    if (reason == .inserted or reason == .removed) generated_text.treeMoved(document, base);
    base.child_facts.layout_told = true;
}

/// What shows the labels that `base` may be a part of, if the layout has read those of a select (`labelsRead`): each drop-down box that it is in, and each option,
/// which is a row of its own in a list box. A layout that is told of a node goes up the flat tree to the box that the change is for, but the labels are read
/// from the select's own tree: from the child of a shadow host that no slot has, or of a slot that has other nodes, there is no way up (GitHub #1620). Nor may
/// there be one any more when the layout looks for it, where there was one when it was told; so these are always named. (Firefox 162 measures each of these
/// texts again. Chrome 160 and Safari 27.3 miss any that is not the option's own child.)
///
/// So is an option that is in no select now: the row that it was may be one again, box and all, before the layout looks (GitHub #2198). Firefox 162 has the
/// new label then. (Chrome 160 and Safari 27.3 give a page no number that says which: `scrollWidth` of a list box with a width follows no label there.)
const Labelled = struct {
    /// Where the next one is looked for from; null once there is none.
    at: ?*NodeBase,

    fn of(document: *Instance, base: *NodeBase) Labelled {
        const counts = refcount.countsOfDocumentNode(bridge.getNodeBase(document) orelse return .{ .at = null });
        return .{ .at = if (counts != null and counts.?.readsLabels()) base else null };
    }

    fn next(self: *Labelled) ?*Instance {
        while (self.at) |at| {
            // (One in an option may have a style from where it was before, and no box: the one around that has.)
            self.at = refcount.labelledAround(at);
            const around = self.at orelse return null;
            // (A list box shows its options, which are named themselves.)
            const data = element_data.ofElement(around);
            if (data.name.is(.html, "select") and selector_matching.selectKindOf(data) == .list_box) continue;
            return around.registeredInstance() orelse continue;
        }
        return null;
    }
};

/// The layout has read the child list of `base`, or its data if it is a Text: it is told of the next change there again.
pub inline fn readNow(base: *NodeBase) void {
    base.child_facts.layout_told = false;
}

/// A value the children of `element` inherit or read moved, and `element` has
/// the pseudo-element boxes `generated` can say (`.inherited`): told where a
/// layout keeps such a child's style - an element's, a pseudo-element's box's.
/// The text of an element with none is drawn in the element's own style, whose
/// change its own report says: a row of text hidden or shown is that report
/// alone (GitHub #847). The children are the flat tree's: a shadow host's and a
/// slot's are not asked for.
pub fn inheritedChanged(element: *Instance, node: *NodeBase, generated: element_style.Generated) void {
    if (generated == element_style.Generated{} and !node.is_shadow_host and node.firstElementChild() == null and !slots.isSlot(node)) return;
    changed(element, .inherited);
}

/// The style of `element`, whose base is `node`, was made again by an update of the document's styles, which comes to each element that is
/// shown below it as well: the layout is told where a value that its box is made from is another one (`moved`), and of no element for what
/// another one got. So do the browsers: Blink's LayoutObject::SetStyle marks the box of the element whose styles differ
/// (ComputedStyle::VisualInvalidationDiff), WebKit's RenderElement::setStyle and Gecko's RestyleManager theirs. (It was told of the
/// children of each element whose style was made again, whatever came out: a list and a style for each of them, GitHub #1086.)
///
/// `below`: what inherits from it may have another style. What an update does not come to is asked about from here, as before: the contents
/// of a closed details, which have boxes once one is asked for, and what is in a slot of another tree. And what a box takes from its
/// element's state (`elementState`) is nothing that a style says.
pub fn restyled(element: *Instance, node: *NodeBase, moved: bool, below: bool, generated: element_style.Generated) void {
    if (moved or mayHaveState(node) or generated.ofText()) changed(element, .style);
    if (below and (slots.isSlot(node) or details_contents.isDetails(node) and !details_contents.isShown(node))) inheritedChanged(element, node, generated);
}

/// Whether the box of `node` may take something from its element's state (`elementState`). `pub` for the test that asks it of random elements.
pub fn mayHaveState(node: *const NodeBase) bool {
    const data = element_data.ofNode(node) orelse return false;
    return data.name.is(.html, "select") or data.name.is(.html, "details") or !cannotBeEditingRoot(node, data);
}

/// `child` was inserted into `parent` (`.inserted`) or removed from it
/// (`.removed`; DOM insert and remove, refcount.linkChild / unlinkChild):
/// the change told with both, as Blink's ContainerNode::ChildrenChanged and
/// Gecko's ContentInserted / ContentRemoved name the container and the child
/// (GitHub #584). A child that makes no box (neither an element nor a Text
/// node: a comment, a processing instruction) is told as none, and so is one
/// the source cannot name (no registered instance: the layout never reads
/// it).
pub fn childChanged(parent: *NodeBase, child: *NodeBase, reason: platform.InvalidationReason) void {
    const document_base = if (parent.node_type == NodeBase.DOCUMENT_NODE) parent else parent.getNodeDocument() orelse return;
    const document = document_base.registeredInstance() orelse return;
    if (!refcount.layoutWatched(document)) return;
    const instance = parent.registeredInstance() orelse return;
    const boxed = switch (child.node_type) {
        NodeBase.ELEMENT_NODE, NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE => child.registeredInstance(),
        else => null,
    };
    tell(document, parent, instance, reason, boxed);
}

/// `element`, of `document`, is scrolled (html.layout_reads setScrollPosition): its removal has a place to end.
pub fn markScrolled(document: *Instance, element: *Instance) void {
    pointer_states.markDesignation(document, element);
    const base = bridge.getNodeBase(document) orelse return;
    if (base.node_type == NodeBase.DOCUMENT_NODE) base.documentBits().scrolled_seen = true;
}

/// DOM "remove", for a subtree with an element in it that was scrolled: its place ends when it leaves the document (GitHub #640), so the layout
/// hears of it, though the children of `old_parent` are ones that it reads again anyway (`tell`). Document registers it with the steps of the
/// other states that name an element (NodeBase.ChildFacts.designated).
pub fn removingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    // The removal's root alone, and from a document (the step's filter, dom.node_steps).
    if (node.parent_node != null or node.node_type != NodeBase.ELEMENT_NODE) return false;
    const parent = old_parent orelse return false;
    if (!parent.is_connected and parent.node_type != NodeBase.DOCUMENT_NODE) return false;
    const document = parent.getNodeDocument() orelse return false;
    if (!document.documentBitsConst().scrolled_seen or !parent.child_facts.layout_told or !holdsDesignated(node)) return false;
    childChanged(parent, node, .removed);
    return true;
}

/// Whether an element of `root`'s subtree, or of a shadow tree in it, was ever scrolled, or named otherwise.
fn holdsDesignated(root: *NodeBase) bool {
    var walk = @import("tree_helpers.zig").ShadowIncludingWalk.init(root);
    while (walk.next()) |node| if (node.child_facts.designated) return true;
    return false;
}

/// `root`, which is in no tree but its own, goes from `document_base`, which is laid out, to another document, with everything in it (`.adopted`).
pub fn wentElsewhere(document_base: *NodeBase, root: *NodeBase) void {
    const document = document_base.registeredInstance() orelse return;
    const send = style_hooks.layoutChanged() orelse return;
    var walk = @import("tree_helpers.zig").ShadowIncludingWalk.init(root);
    while (walk.next()) |node| {
        // One that had a box has a style state (`style`). (A Text's box is no fact of this bit's.)
        if (node.child_facts.styled) _ = send(document, node.registeredInstance() orelse continue, .adopted, null);
    }
}

/// `changed` for a node the caller has as a NodeBase.
pub fn changedNode(node: *NodeBase, reason: platform.InvalidationReason) void {
    const document_base = if (node.node_type == NodeBase.DOCUMENT_NODE) node else node.getNodeDocument() orelse return;
    const document = document_base.registeredInstance() orelse return;
    if (!refcount.layoutWatched(document)) return;
    tell(document, node, node.registeredInstance() orelse return, reason, null);
}

fn sourceOf(context: ?*anyopaque) *Source {
    return @ptrCast(@alignCast(context.?));
}

// ---------------------------------------------------------------------------
// The reads
// ---------------------------------------------------------------------------

/// The flat tree's children of `id` (DOM 4.2.2.3, CSS Scoping 3) with the
/// boxes of an element's pseudo-elements: ::marker and ::before first,
/// ::after last - Blink's LayoutTreeBuilderTraversal order, as
/// accessibility_tree's flatChildren walks it.
fn children(context: ?*anyopaque, id: LayoutNode, out: [*]LayoutNode, capacity: u32) callconv(.c) u32 {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return 0;
    const node = resolved.node;
    const base = resolved.nodeBase() orelse return 0;
    var list: Collector = .{ .out = out, .capacity = capacity };
    if (resolved.pseudo != .none) {
        transitionChildren(&list, resolved, base);
        return list.count;
    }
    if (base.node_type == NodeBase.ELEMENT_NODE) {
        openPassScope(source);
        // A read that ran out of memory answers no pseudo-element boxes and
        // marks the pass (`noteOutOfMemory`): the renderer keeps none of it,
        // and nothing is told of the pseudo-elements' boxes.
        var pseudos: style_engine.GeneratedPseudos = .{};
        if (source.generatedPseudos(id, node)) |found| {
            pseudos = found;
            // A pseudo-element with no box has nothing more for the layout to
            // read (`styleChanged`): it was told so now.
            if (element_style.existingOf(node)) |state| state.layout.listed(pseudos.before, pseudos.after, pseudos.marker);
        } else |_| noteOutOfMemory(source);
        if (pseudos.backdrop) list.add(idOf(node, .backdrop));
        if (pseudos.marker) list.add(idOf(node, .marker));
        if (pseudos.checkmark) list.add(idOf(node, .checkmark));
        if (pseudos.before) list.add(idOf(node, .before));
        if (pseudos.legend) list.add(idOf(node, .legend));
        if (hasContentStyle(node, base)) list.add(idOf(node, .details_content));
        if (pseudos.label) list.add(idOf(node, .label));
        if (hasPicker(source, id, node, base)) list.add(idOf(node, .picker));
        switch (listOf(node, base)) {
            .children_of => |parent| list.childNodes(parent),
            .assigned_to => |slot| for (slot.assigned_nodes.items) |ref| if (ref.get()) |assigned| if (a11y.instance(assigned)) |n| list.add(idOf(n, .none)),
            .nothing => {},
        }
        if (pseudos.after) list.add(idOf(node, .after));
        if (pseudos.picker_icon) list.add(idOf(node, .picker_icon));
        // "It is a child of the document element" (CSS View Transitions 1 3.2), and the last one of it.
        if (documentOfRoot(base)) |document| if (view_transitions.shown(document) != null) list.add(idOf(node, .view_transition));
    } else if (base.node_type == NodeBase.DOCUMENT_FRAGMENT_NODE or (base.node_type == NodeBase.DOCUMENT_NODE and style_engine.documentHasBoxes(node))) {
        // (A document that nobody sees, as its frame has no box, has none to lay
        // out: `windowInputs`.)
        list.childNodes(base);
    }
    return list.count;
}

/// What is in a part of the tree of a transition (CSS View Transitions 1 3.2): a group for each captured element in ::view-transition, in that its image pair, and in that the old and the new image, as
/// far as it has them; behind the image pair what the groups are in that are in this one (Level 2 3.3).
fn transitionChildren(list: *Collector, resolved: Resolved, base: *const NodeBase) void {
    switch (resolved.pseudo) {
        .view_transition => {
            const tree = view_transitions.shown(documentOfRoot(base) orelse return) orelse return;
            transitionGroups(list, tree, null, resolved.node);
        },
        .transition_part => {
            const one = resolved.part.captured(resolved.node) orelse return;
            const parts: []const view_transitions.Part = switch (resolved.part.part) {
                .group => &.{ .image_pair, .group_children },
                .image_pair => &.{ .old, .new },
                .old, .new => &.{},
                .group_children => return transitionGroups(list, view_transitions.shown(documentOfRoot(base) orelse return) orelse return, resolved.part.index, resolved.node),
            };
            for (parts) |part| if (one.has(part)) list.add(resolved.part.other(part).idOn(resolved.node));
        },
        else => {},
    }
}

/// The groups that are in those of the captured element at `group`, or in none.
fn transitionGroups(list: *Collector, tree: view_transitions.Shown, group: ?usize, root: *Instance) void {
    for (tree.captured(), 0..) |*one, index| if (one.group == group) list.add((TransitionPart.of(tree, index, .group) orelse return).idOn(root));
}

/// What the flat tree has under an element: a host's shadow tree, a slot's
/// assigned nodes, the children of any other.
pub const List = union(enum) { children_of: *NodeBase, assigned_to: *slots.SlotState, nothing };

pub fn listOf(node: *Instance, base: *NodeBase) List {
    if (shadows.rootForHost(node)) |shadow| return if (bridge.getNodeBase(shadow)) |of_shadow| .{ .children_of = of_shadow } else .nothing;
    return if (slotted(base)) |slot| .{ .assigned_to = slot } else .{ .children_of = base };
}

/// Protocol 6.9 LayoutSource.heldBack: whether the next change of the child list that `children` reads for `id`, or of a Text's data, would be
/// told nobody (`tell`); with `all`, of anything in it (`labelsRead`).
fn heldBack(context: ?*anyopaque, id: LayoutNode, all: bool) callconv(.c) bool {
    const resolved = sourceOf(context).resolveRead(id) orelse return false;
    if (resolved.pseudo != .none) return false;
    const base = resolved.nodeBase() orelse return false;
    if (base.node_type != NodeBase.ELEMENT_NODE) return base.child_facts.layout_told;
    if (all) {
        var at: ?*NodeBase = base;
        while (at) |node| : (at = refcount.nextInTree(base, node)) if (node.child_facts.layout_told) return true;
        return false;
    }
    return switch (listOf(resolved.node, base)) {
        .children_of => |parent| parent.child_facts.layout_told,
        .assigned_to, .nothing => false,
    };
}

/// A slot with assigned nodes: its flat-tree children are those (CSS
/// Scoping 3: an unassigned slot's are its own children).
fn slotted(base: *NodeBase) ?*slots.SlotState {
    const slot = slots.slotState(base) orelse return null;
    return if (slot.hasAssignedNodes()) slot else null;
}

const Collector = struct {
    out: [*]LayoutNode,
    capacity: u32,
    count: u32 = 0,

    fn add(self: *Collector, id: LayoutNode) void {
        if (self.count < self.capacity) self.out[self.count] = id;
        self.count += 1;
    }

    fn childNodes(self: *Collector, base: *NodeBase) void {
        readNow(base);
        var at = base.firstChild();
        while (at) |current| : (at = current.next_sibling) {
            if (a11y.instance(current)) |n| self.add(idOf(n, .none));
        }
    }
};

fn kind(context: ?*anyopaque, id: LayoutNode) callconv(.c) platform.LayoutNodeKind {
    const resolved = sourceOf(context).resolveRead(id) orelse return .none;
    switch (resolved.pseudo) {
        .before => return .before,
        .after => return .after,
        .marker, .before_marker, .after_marker, .legend_marker => return .marker,
        .backdrop => return .backdrop,
        .first_letter => return .first_letter,
        .details_content => return .details_content,
        .picker => return .picker,
        .checkmark => return .checkmark,
        .picker_icon => return .picker_icon,
        .label => return .label,
        // (A box with its style, and with others in it or a picture: as an element's.)
        .view_transition, .transition_part => return .element,
        .legend => return .legend,
        .none => {},
    }
    const base = resolved.nodeBase() orelse return .none;
    return switch (base.node_type) {
        NodeBase.ELEMENT_NODE => .element,
        NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE => .text,
        NodeBase.DOCUMENT_NODE => .document,
        else => .none,
    };
}

/// Whether what is in `element`, whose computed style is `computed`, has no box, as far as a layout asks for none: it is skipped
/// (`content-visibility`), or it is what a replaced element has beside what it shows. (What a closed details skips is told by its
/// children: dom.details_contents.)
pub fn skipsContents(element: *Instance, node: *const NodeBase, computed: *const ComputedStyle) bool {
    const read: Read = .{ .style = computed };
    if (content_visibility.skipsNow(element, computed)) return true;
    const data = element_data.ofNode(node) orelse return false;
    if (data.name.namespace == .svg) return data.name.is(.svg, "svg");
    // (The options of a list box have boxes, and what is in one is its label's.)
    if (data.name.is(.html, "select")) return selector_matching.selectKindOf(data) != .list_box and read.keyword(.appearance) != .base_select and !(selector_matching.isPopupOfMany(data) and html_pseudo_classes.matches(element, .open));
    if (data.name.is(.html, "option")) return isRow(node);
    if (data.name.is(.html, "object")) return !embedded_rendering.representsNestedContent(element);
    inline for (.{ "video", "audio", "canvas", "iframe", "embed", "textarea", "meter", "progress" }) |replaced| if (data.name.is(.html, replaced)) return true;
    return false;
}

/// Whether a box of the style `computed` has style containment (CSS Contain 2 3.4).
pub fn containsStyle(computed: *const ComputedStyle) bool {
    const read: Read = .{ .style = computed };
    return Containment.of(read, displayOf(read.display())).style;
}

/// A Text node's data; a ::before's, an ::after's or an inside ::marker's
/// generated text (`generatedText`).
fn text(context: ?*anyopaque, id: LayoutNode) callconv(.c) platform.Str {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return .empty;
    switch (resolved.pseudo) {
        .none => {
            if (character_data.dataOf(resolved.node)) |data| {
                if (resolved.nodeBase()) |base| readNow(base);
                return platform.Str.from(data);
            }
            noteAttributesRead(resolved);
            return platform.Str.from(controlText(source, resolved.node) orelse buttonLabel(resolved.node) orelse alternativeText(resolved.node) orelse rowLabel(source, resolved) orelse optionLabels(source, resolved));
        },
        .backdrop, .first_letter, .details_content, .picker, .view_transition, .transition_part => return .empty,
        .label => return platform.Str.from(taken(source, resolved)),
        .before, .after, .marker, .before_marker, .after_marker, .checkmark, .picker_icon, .legend, .legend_marker => {},
    }
    return platform.Str.from(generatedText(source, id, resolved) catch {
        noteOutOfMemory(source);
        return .empty;
    });
}

/// What control `element` shows for `own` in `values`, its style or one of a part of it, into `out`: in capitals, if that says so.
pub fn labelShown(allocator: std.mem.Allocator, element: *Instance, values: *const ComputedStyle, own: *std.ArrayList(u8)) std.mem.Allocator.Error!void {
    const transform = (Read{ .style = values }).textTransform();
    if (transform.isNone()) return;
    var shown: shown_text.Shown = .{};
    defer shown.deinit(allocator);
    try shown.of(allocator, own.items, transform, laidOutLanguage(bridge.getNodeBase(element) orelse return), .{});
    std.mem.swap(std.ArrayList(u8), own, &shown.text);
}

/// `text`, and what is shown for it under `text-transform` (platform.LayoutShownText).
fn shownText(context: ?*anyopaque, id: LayoutNode, by: LayoutNode) callconv(.c) platform.LayoutShownText {
    const source = sourceOf(context);
    const own = text(context, id);
    const as_it_is: platform.LayoutShownText = .{ .text = own, .shown = own };
    const resolved = source.resolveRead(id) orelse return as_it_is;
    // A Text node has the style and the language of what it is in.
    const node = resolved.nodeBase() orelse return as_it_is;
    const is_text = resolved.pseudo == .none and character_data.dataOf(resolved.node) != null;
    const styled = if (is_text) (source.resolveRead(parentOf(context, id)) orelse return as_it_is).node else resolved.node;
    const other = if (by.id == 0) null else source.resolveRead(by);
    const held = (source.readStyleOf(if (other) |it| it.node else styled, if (other) |it| pseudoName(it.pseudo) else if (resolved.pseudo == .none) null else pseudoName(resolved.pseudo)) catch {
        noteOutOfMemory(source);
        return as_it_is;
    }) orelse return as_it_is;
    defer held.release();
    const transform = (Read{ .style = held.style }).textTransform();
    const is_combined = combinesText(.{ .style = held.style });
    if (transform.isNone() and !is_combined) return as_it_is;
    const language = laidOutLanguage(bridge.getNodeBase(styled) orelse return as_it_is);
    const word: shown_text.WordState = if (is_text and transform.case == .capitalize) shown_text.wordBefore(node, source) else .{};
    const result = if (option_list.isSelect(node) and resolved.pseudo == .none)
        source.shown.ofLines(source.allocator, own.slice(), transform, language)
    else if (is_combined)
        source.shown.ofCombined(source.allocator, own.slice(), transform, language, word)
    else
        source.shown.of(source.allocator, own.slice(), transform, language, word);
    result catch {
        noteOutOfMemory(source);
        return as_it_is;
    };
    const starts = source.shown.starts.items;
    return .{ .text = own, .shown = platform.Str.from(source.shown.text.items), .starts = if (starts.len == 0) null else starts.ptr };
}

/// Whether the text of `id` is in Chinese or Japanese (LayoutSource.isIdeographic). A Text node has the language of what it is in.
fn isTextIdeographic(context: ?*anyopaque, id: LayoutNode) callconv(.c) bool {
    return writtenInIdeographs(languageOfText(context, id) orelse return false);
}

/// Which language with ideographs it is in (LayoutSource.hanOf).
fn hanOfText(context: ?*anyopaque, id: LayoutNode) callconv(.c) platform.LayoutHan {
    return .of(languageOfText(context, id) orelse return .unsaid);
}

/// The language of the text of `id`, which no style says: all texts are read again when one moves.
fn languageOfText(context: ?*anyopaque, id: LayoutNode) ?[]const u8 {
    const source = sourceOf(context);
    var resolved = source.resolveRead(id) orelse return null;
    if (resolved.pseudo == .none and character_data.dataOf(resolved.node) != null) resolved = source.resolveRead(parentOf(context, id)) orelse return null;
    const node = resolved.nodeBase() orelse return null;
    if (documentOf(node)) |document| if (style_hooks.engineOf(document)) |engine| if (engine.ensureRare()) |rare| {
        rare.line_ends_by_language = true;
    } else |_| {};
    return laidOutLanguage(node);
}

/// The style of the ::first-letter of element `block`, whose text is in `around` (LayoutSource.letterStyle).
fn letterStyle(context: ?*anyopaque, block: LayoutNode, around: LayoutNode, out: *LayoutStyle) callconv(.c) LayoutNode {
    const source = sourceOf(context);
    const element = (source.resolveRead(block) orelse return .none).node;
    // (Those of blocks that have none any more stay until there are many.)
    if (source.letters.count() > 4096) dropping.all(&source.letters);
    source.letters.put(source.allocator, block.id, around) catch {
        noteOutOfMemory(source);
        return .none;
    };
    const node = idOf(element, .first_letter);
    return if (style(context, node, out)) node else .none;
}

/// What is asked is asked of the first line in `holder`, with the ::first-line of `blocks` (LayoutSource.onFirstLine).
fn onFirstLine(context: ?*anyopaque, holder: LayoutNode, blocks: ?[*]const LayoutNode, count: u32) callconv(.c) void {
    const source = sourceOf(context);
    source.line.leave();
    source.line.holder = holder;
    if (count != 0) source.line.blocks.appendSlice(source.allocator, blocks.?[0..count]) catch noteOutOfMemory(source);
}

/// The element that has the line which is asked of, the blocks that it is the first one of, the outermost first, and the styles that were made for it: held until another one is asked of.
pub const Line = struct {
    holder: LayoutNode = .none,
    blocks: std.ArrayList(LayoutNode) = .empty,
    /// What each ::first-line says that there is, in that order.
    layers: std.ArrayList(Layer) = .empty,
    styles: std.AutoArrayHashMapUnmanaged(*Instance, style_engine.HeldStyle) = .empty,

    pub const Layer = struct { node: *Instance, held: style_engine.HeldStyle };

    pub fn isOn(self: *const Line) bool {
        return self.blocks.items.len != 0;
    }

    fn leave(self: *Line) void {
        for (self.styles.values()) |held| held.release();
        dropping.all(&self.styles);
        for (self.layers.items) |*layer| layer.held.release();
        dropping.all(&self.layers);
        dropping.all(&self.blocks);
    }
};

/// What a pseudo-element of `element` has written in its box, as the layout of the Browser of `source` reads it: until the next read.
pub fn generatedTextOf(source: *Source, element: *Instance, pseudo: Pseudo) []const u8 {
    return text(source, idOf(element, pseudo)).slice();
}

/// What is written in a pseudo-element's box: the strings of its computed `content` (CSS Content 3 1), and among them the values of counters and
/// the marks of quotations, which are counted over the whole document (dom.style.generated_text; GitHub #1187); in a ::marker without a
/// `content` of its own the string or the number that `list-style-type` says (CSS Lists 3 3.2). A symbol is drawn, and nothing is written for it
/// (`markerRoom`), nor for a picture (`picturesIn`).
fn generatedText(source: *Source, id: LayoutNode, resolved: Resolved) style_engine.Error![]const u8 {
    const held = (try source.readStyleOf(resolved.node, pseudoName(resolved.pseudo))) orelse return "";
    defer held.release();
    const read: Read = .{ .style = held.style };
    const value = read.get(.content);
    dropping.all(&source.scratch);
    if (value == .content) {
        if (resolved.pseudo == .checkmark or resolved.pseudo == .picker_icon) return partText(source, value.content);
        if (generated_text.isCounted(value)) return countedText(source, id, resolved.node);
        const content = value.content;
        const items = if (content.alternate) |alternate| content.items[0..alternate] else content.items;
        for (items) |item| if (item.kind == .text) try source.scratch.appendSlice(source.allocator, item.text);
        return source.scratch.items;
    }
    if (!resolved.pseudo.isMarker()) return "";
    comptime checkRead(.list_style_type);
    if (try markerPicture(resolved.node, resolved.pseudo, held.style) != null) return "";
    switch (generated_text.Marker.of(held.style)) {
        .nothing, .bullet, .disclosure => return "",
        .number => {
            const counted = try countedText(source, id, resolved.node);
            if (counted.len != 0) return counted;
            const document = documentOf(bridge.getNodeBase(resolved.node) orelse return "") orelse return "";
            return if (source.picturing) |picturing| picturing.markerText(document, id.id) else try generated_text.markerText(document, id.id);
        },
        .string => |string| {
            const decoded = try css.tokenizer.decode(source.allocator, string[1 .. string.len - 1]);
            defer source.allocator.free(decoded);
            try source.scratch.appendSlice(source.allocator, decoded);
            return source.scratch.items;
        },
    }
}

/// What is in the ::checkmark of an option and in the ::picker-icon of a select. The one counter that the user agent's sheet has there says no number: its style is a symbol, and nothing is counted for it.
/// TODO: a counter of the page's in one, which is 0 here.
fn partText(source: *Source, content: *const css.style_values.Content) std.mem.Allocator.Error![]const u8 {
    for (if (content.alternate) |alternate| content.items[0..alternate] else content.items) |item| switch (item.kind) {
        .text => try source.scratch.appendSlice(source.allocator, item.text),
        .counter => {
            const symbols = [_][2][]const u8{ .{ "disclosure-open)", "\u{25BE}" }, .{ "disclosure-closed)", "\u{25B8}" }, .{ "disc)", "\u{2022}" }, .{ "circle)", "\u{25E6}" }, .{ "square)", "\u{25AA}" } };
            try source.scratch.appendSlice(source.allocator, for (symbols) |symbol| {
                if (std.mem.endsWith(u8, item.text, symbol[0])) break symbol[1];
            } else "0");
        },
        else => {},
    };
    return source.scratch.items;
}

/// Whether something is written or drawn for a ::marker of the style `computed`, but for a picture.
fn saysSomething(computed: *const ComputedStyle) bool {
    const value = (Read{ .style = computed }).get(.content);
    if (value != .content) return switch (generated_text.Marker.of(computed)) {
        .nothing => false,
        .bullet, .disclosure, .number => true,
        .string => |string| string.len > 2,
    };
    if (generated_text.isCounted(value)) return true;
    const content = value.content;
    for (if (content.alternate) |alternate| content.items[0..alternate] else content.items) |item| if (item.kind == .text and item.text.len != 0) return true;
    return false;
}

/// The pictures among what is written in the box of the pseudo-element `id`, whose style is `computed`, go to `source.pictures` (LayoutStyle.pictures): those of its
/// `content` (CSS Content 3 2), or in a ::marker without one of its own the `list-style-image` of its item (CSS Lists 3 3.3).
fn picturesIn(source: *Source, id: LayoutNode, resolved: Resolved, computed: *const ComputedStyle) style_engine.Error!void {
    const value = (Read{ .style = computed }).get(.content);
    if (value != .content) {
        if (!resolved.pseudo.isMarker()) return;
        const size = (try markerPicture(resolved.node, resolved.pseudo, computed)) orelse return;
        return source.pictures.append(source.allocator, .{ .size = size });
    }
    const content = value.content;
    if (!generated_text.hasPicture(content)) return;
    const document = documentOf(bridge.getNodeBase(resolved.node) orelse return) orelse return;
    const counted = generated_text.isCounted(value);
    if (counted) _ = try countedText(source, id, resolved.node);
    var at: usize = 0;
    for (if (content.alternate) |alternate| content.items[0..alternate] else content.items, 0..) |*item, i| switch (item.kind) {
        .text => at += item.text.len,
        .image => {
            const size = (try generated_pictures.ofContent(document, item, id.id)) orelse continue;
            try source.pictures.append(source.allocator, .{ .at = @intCast(if (counted) generated_text.placeOf(document, id.id, i) else at), .size = size });
        },
        else => {},
    };
}

/// How large the picture is that `element`, whose style is `computed`, shows in the place of what is in it (CSS Content 3 1.1); null for any other.
fn contentPicture(id: LayoutNode, element: *Instance, computed: *const ComputedStyle) style_engine.Error!?platform.NaturalSize {
    comptime checkRead(.content);
    const item = generated_pictures.alone(computed) orelse return null;
    // (One that is no box has none for a picture.)
    if (displayOf(computed.display()).box == .contents or !generated_pictures.isTakenBy(element)) return null;
    const base = bridge.getNodeBase(element) orelse return null;
    if (item.image) |image| if (css.image_values.view(image)) |seen| if (seen == .gradient or seen == .solid_color) return .{};
    // One that is not there, or not yet, has no size, and what is in the element is not shown for it either (Chrome 160, Firefox 162 and Safari 27.3).
    return try generated_pictures.ofContent(documentOf(base) orelse return null, item, id.id) orelse .{ .has_width = true, .has_height = true };
}

/// The picture that the marker `marker` of `element` is, by `computed`, the marker's style or its item's; null for one that is as its `list-style-type` says.
pub fn markerPicture(element: *Instance, marker: Pseudo, computed: *const ComputedStyle) style_engine.Error!?platform.NaturalSize {
    comptime checkRead(.list_style_image);
    if (!generated_text.hasMarkerImage(computed)) return null;
    const document = documentOf(bridge.getNodeBase(element) orelse return null) orelse return null;
    const read: Read = .{ .style = computed };
    return generated_pictures.ofMarker(document, read.get(.list_style_image), px(read.get(.font_size)), idOf(element, marker).id);
}

fn countedText(source: *Source, id: LayoutNode, element: *Instance) style_engine.Error![]const u8 {
    const node = bridge.getNodeBase(element) orelse return "";
    const document = node.documentInstance() orelse return "";
    if (source.passReader()) |reader| return (try generated_text.textFor(document, id.id, reader)) orelse "";
    // Outside of a pass.
    var own: style_engine.TreeStyleReader = .init(source.allocator);
    defer own.deinit();
    const scope = own.openInLayout(document);
    defer scope.close();
    return (try generated_text.textFor(document, id.id, scope.reader() orelse return error.OutOfMemory)) orelse "";
}

/// The room that the marker of a list item takes in its line where it is a symbol, which nothing is written for: how wide a disc, a circle or a
/// square, and the triangle of a summary, are, and how far what follows stands from them. No specification says it (CSS Counter Styles 3 6.3
/// leaves the look of the symbols to the browser), and the browsers differ: this is Blink's, whose sizes hang on the font alone
/// (ListMarker::WidthOfSymbol and InlineMarginsForInside, list_marker.cc). In Gecko a symbol is as wide as its glyph and a space, in WebKit the
/// distance is the rest of the font's ascent. The font's ascent is the renderer's to know: 0.9 em here (APPROXIMATION). What follows a picture stands 7 px
/// from it, as in Chrome 160 and Safari 27.3 (8 px in Firefox 162).
fn markerRoom(marker: *const ComputedStyle, is_picture: bool, out: *LayoutStyle) void {
    const read: Read = .{ .style = marker };
    if (read.get(.content) == .content) return;
    const size = px(read.get(.font_size));
    if (size == 0 and !is_picture) return;
    const Room = struct { before: f64 = 0, wide: f64, after: f64 };
    const room: Room = if (is_picture) .{ .wide = 0, .after = 7 } else switch (generated_text.Marker.of(marker)) {
        // In whole px, as Blink reckons.
        .bullet => .{ .before = -1, .wide = @floor((@floor(@round(size * 0.9) * 2 / 3) + 1) / 2) + 2, .after = size },
        .disclosure => .{ .wide = 0.66 * size, .after = 0.4 * size },
        .nothing, .string, .number => return,
    };
    // The places of the four sides: top, right, bottom, left.
    const start: usize = if (out.direction == .rtl) 1 else 3;
    const end = 4 - start;
    out.margin[start] = .fixed(room.before);
    out.padding[start] = .fixed(room.wide);
    out.margin[end] = .fixed(room.after);
}

/// What a text area or a field of one line shows (HTML 15.5.3, 15.5.17): the
/// text that its user edits - of a password a dot for each character - and in an
/// empty text area its placeholder, which it scrolls as it does a text (Chrome 160,
/// Firefox 162; in a field one scrolls nowhere). Null for any other node.
fn controlText(source: *Source, node: *Instance) ?[]const u8 {
    const is_area = node.stateAs(interfaces.HTMLTextAreaElement.State) != null;
    if (!is_area and (node.stateAs(interfaces.HTMLInputElement.State) == null or form_controls.editorSelection(node) == null)) return null;
    dropping.all(&source.scratch);
    writeControlText(node, is_area, source.allocator, &source.scratch) catch {
        noteOutOfMemory(source);
        dropping.all(&source.scratch);
    };
    return source.scratch.items;
}

fn writeControlText(node: *Instance, is_area: bool, allocator: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
    var edited = (try form_controls.editorText(node)) orelse return;
    defer edited.deinit(node.ctx.allocator);
    const value = edited.asSlice();
    if (value.len == 0 and is_area) {
        // HTML 4.10.11: a line break of a hint may be any of the three.
        const hint = a11y.attribute(node, "placeholder") orelse return;
        try out.ensureTotalCapacity(allocator, hint.len);
        for (hint, 0..) |byte, i| {
            if (byte == '\n' and i > 0 and hint[i - 1] == '\r') continue;
            out.appendAssumeCapacity(if (byte == '\r') '\n' else byte);
        }
        return;
    }
    const is_password = !is_area and std.ascii.eqlIgnoreCase(a11y.attribute(node, "type") orelse "", "password");
    if (!is_password) return out.appendSlice(allocator, value);
    // U+2022 BULLET, one for each code point.
    for (value) |byte| if (byte & 0xC0 != 0x80) try out.appendSlice(allocator, password_dot);
}

/// What a password shows in the place of each of its code points.
pub const password_dot = "\u{2022}";

/// What a button made with `<input>` says (HTML 15.5.12): "the text of the
/// element's value attribute, if any, or text derived from the element's type
/// attribute". Null for any other node, empty for any other input.
fn buttonLabel(node: *Instance) ?[]const u8 {
    if (node.stateAs(interfaces.HTMLInputElement.State) == null) return null;
    const button_type = a11y.attribute(node, "type") orelse return "";
    const derived = if (std.ascii.eqlIgnoreCase(button_type, "submit"))
        control_labels.submit
    else if (std.ascii.eqlIgnoreCase(button_type, "reset"))
        control_labels.reset
    else if (std.ascii.eqlIgnoreCase(button_type, "image"))
        // HTML 4.10.5.1.19: its text is `alt`. (Chrome's where nobody said one: its title, its value, or the word for a button that sends a form.)
        return a11y.attribute(node, "alt") orelse a11y.attribute(node, "title") orelse a11y.attribute(node, "value") orelse control_labels.submit
    else if (std.ascii.eqlIgnoreCase(button_type, "button")) "" else return "";
    return a11y.attribute(node, "value") orelse derived;
}

/// The text of an img; null for any other element.
fn alternativeText(node: *Instance) ?[]const u8 {
    if (node.stateAs(interfaces.HTMLImageElement.State) == null) return null;
    return a11y.attribute(node, "alt") orelse "";
}

/// What a select that the page draws says in its button: the label of the option that is taken.
fn taken(source: *Source, resolved: Resolved) []const u8 {
    const select = resolved.nodeBase() orelse return "";
    dropping.all(&source.scratch);
    labelsRead(select);
    option_list.writeTaken(select, source.allocator, &source.scratch) catch {
        noteOutOfMemory(source);
        return "";
    };
    return source.scratch.items;
}

/// Another option of `select` is taken than was: what its button says is told anew, where that is the select's own text.
pub fn takenChanged(option: *Instance) void {
    const select = option_list.selectAround(bridge.getNodeBase(option) orelse return) orelse return;
    const state = element_style.existingOfNode(select) orelse return;
    const cached = if (state.cached) |*cached| cached else return;
    if (cached.style.flags.in_base_appearance) return changed(select.registeredInstance() orelse return, .tree);
    // (The words of a popup of many choices, and of a box that is as wide as what it shows, are of what its box is wide by: `optionLabels`.)
    const data = element_data.ofElement(select);
    const is_told = if ((Read{ .style = cached.style }).keyword(.field_sizing) == .content) selector_matching.selectKindOf(data) == .drop_down else selector_matching.isPopupOfMany(data);
    if (is_told) changed(select.registeredInstance() orelse return, .attribute);
}

/// What the row of an option or of a group shows in a list box (HTML 15.5.16); null for any other node.
fn rowLabel(source: *Source, resolved: Resolved) ?[]const u8 {
    const node = resolved.nodeBase() orelse return null;
    const what = option_list.rowOf(node) orelse return null;
    dropping.all(&source.scratch);
    if (what == .option) labelsRead(node);
    option_list.writeLabel(node, what, source.allocator, &source.scratch) catch {
        noteOutOfMemory(source);
        return "";
    };
    return source.scratch.items;
}

/// Whether option `node` is a row of a list box that shows its label, and not what is in it (`appearance: base-select`).
fn isRow(node: *const NodeBase) bool {
    const select = option_list.selectAround(node) orelse return false;
    if (selector_matching.selectKindOf(element_data.ofElement(select)) != .list_box) return false;
    const state = element_style.existingOf(select.instance()) orelse return true;
    return if (state.cached) |*cached| (Read{ .style = cached.style }).keyword(.appearance) != .base_select else true;
}

/// What a drop-down box shows its list by (HTML 15.5.16), a line for each option and
/// group with what it is in front (platform.LayoutLabel). Empty for any other node.
fn optionLabels(source: *Source, resolved: Resolved) []const u8 {
    const select = resolved.nodeBase() orelse return "";
    if (!option_list.isSelect(select)) return "";
    dropping.all(&source.scratch);
    labelsRead(select);
    writeOptionLabels(source, resolved.node, select) catch {
        noteOutOfMemory(source);
        return "";
    };
    return source.scratch.items;
}

/// The labels of `select`, or that of the option which it shows alone, for one that is as wide as this (CSS Forms 1 7.1, `field-sizing: content`).
fn writeOptionLabels(source: *Source, element: *Instance, select: *NodeBase) std.mem.Allocator.Error!void {
    if (fitsControls(select.documentBase())) {
        const held = try source.readStyleOf(element, null);
        defer if (held) |its| its.release();
        if (held) |its| if ((Read{ .style = its.style }).keyword(.field_sizing) == .content) {
            try source.scratch.append(source.allocator, platform.LayoutLabel.option);
            _ = try control_paint.label(element, source.allocator, &source.scratch);
            return;
        };
    }
    try option_list.writeLabels(select, markOf, source.allocator, &source.scratch);
    // (And how many are taken, which the button of a popup of many choices says.)
    if (selector_matching.isPopupOfMany(element_data.ofElement(select))) try option_list.writeCount(select, platform.LayoutLabel.count, source.allocator, &source.scratch);
}

/// The hint of a field or a text area without a text (LayoutSource.fieldHint).
fn fieldHint(context: ?*anyopaque, id: LayoutNode, out: *LayoutStyle) callconv(.c) platform.Str {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return .empty;
    const its_kind = control_paint.kindOf(resolved.node) orelse return .empty;
    if (resolved.pseudo != .none or its_kind != .text and its_kind != .area) return .empty;
    noteAttributesRead(resolved);
    dropping.all(&source.scratch);
    writeHint(source, resolved, out) catch {
        noteOutOfMemory(source);
        return .empty;
    };
    return .from(source.scratch.items);
}

fn writeHint(source: *Source, resolved: Resolved, out: *LayoutStyle) std.mem.Allocator.Error!void {
    if (!try control_paint.label(resolved.node, source.allocator, &source.scratch)) return;
    const held = (try source.readStyleOf(resolved.node, "placeholder")) orelse return dropping.all(&source.scratch);
    defer held.release();
    try labelShown(source.allocator, resolved.node, held.style, &source.scratch);
    try hintStyle(source, resolved, held.style, @import("zoom.zig").used(resolved.node), out);
}

fn hintStyle(source: *Source, resolved: Resolved, values: *const ComputedStyle, zoom: f64, out: *LayoutStyle) std.mem.Allocator.Error!void {
    dropping.all(&source.steps);
    if (source.grids.queryCapacity() != 0) _ = source.grids.reset(.retain_capacity);
    out.* = .{};
    try fill(values, .{ .steps = &source.steps, .allocator = source.allocator, .grids = source.grids.allocator(), .zoom = zoom }, out);
    if (resolved.nodeBase()) |node| layout_fonts.fill(node, values, laidOutLanguage, out);
}

/// Whether the layout of `document` has a control that is as large as what it shows (`field-sizing: content`): until it has, no text of one is told to it.
fn fitsControls(document: ?*NodeBase) bool {
    const engine = style_hooks.engineOf((document orelse return false).registeredInstance() orelse return false) orelse return false;
    return if (engine.rare) |rare| rare.fits_controls else false;
}

/// What control `element` shows is something else: one that is as large as that is laid out anew.
pub fn shownTextChanged(element: *Instance) void {
    const document = (bridge.getNodeBase(element) orelse return).documentBase() orelse return;
    if (fitsControls(document) and refcount.layoutWatched(document.registeredInstance() orelse return)) changedIn(document, element, .attribute);
}

/// The layout has read what `select` has in it, or an option, for one box: it is told of the next change of each list and text there again (`readNow`), and of
/// an attribute of what is there, one of which is a label (`noteAttributesRead`).
fn labelsRead(select: *NodeBase) void {
    const counts = refcount.countsOfDocumentNode(select.documentBase() orelse return) orelse return;
    var at: ?*NodeBase = select;
    while (at) |node| : (at = refcount.nextInTree(select, node)) {
        readNow(node);
        if (node.node_type == NodeBase.ELEMENT_NODE) counts.boxReads(element_data.ofElement(node).name);
    }
}

fn markOf(what: option_list.Of) u8 {
    return switch (what) {
        .option => platform.LayoutLabel.option,
        .option_in_group => platform.LayoutLabel.option_in_group,
        .group => platform.LayoutLabel.group,
    };
}

pub fn pseudoName(pseudo: Pseudo) []const u8 {
    return switch (pseudo) {
        .before => "before",
        .after => "after",
        .marker => "marker",
        .backdrop => "backdrop",
        .first_letter => "first-letter",
        .details_content => "details-content",
        .picker => "picker",
        .checkmark => "checkmark",
        .picker_icon => "picker-icon",
        // (Each of these has a name of its own: `Source.nameOf`.)
        .label, .transition_part => "",
        .view_transition => "view-transition",
        .legend => "-internal-legend",
        .legend_marker => "-internal-legend::marker",
        .before_marker => "before::marker",
        .after_marker => "after::marker",
        .none => "",
    };
}

/// Which one `pseudoName` has that name for; `.none` for any other (`boxNamed` knows the parts of a transition).
pub fn pseudoNamed(its: []const u8) Pseudo {
    return for (std.enums.values(Pseudo)) |one| {
        if (std.mem.eql(u8, pseudoName(one), its)) break one;
    } else .none;
}

fn name(context: ?*anyopaque, id: LayoutNode, namespace: *platform.LayoutNamespace) callconv(.c) platform.Str {
    namespace.* = .other;
    const resolved = sourceOf(context).resolveRead(id) orelse return .empty;
    if (resolved.pseudo != .none) return .empty;
    const data = element_data.ofNode(resolved.nodeBase() orelse return .empty) orelse return .empty;
    namespace.* = switch (data.name.namespace) {
        .html => .html,
        .svg => .svg,
        .mathml => .mathml,
        else => .other,
    };
    return platform.Str.from(data.localName());
}

fn attribute(context: ?*anyopaque, id: LayoutNode, attribute_name: platform.Str, present: *bool) callconv(.c) platform.Str {
    present.* = false;
    const resolved = sourceOf(context).resolveRead(id) orelse return .empty;
    if (resolved.pseudo != .none) return .empty;
    noteAttributesRead(resolved);
    const value = a11y.attribute(resolved.node, attribute_name.slice()) orelse return .empty;
    present.* = true;
    return platform.Str.from(value);
}

/// The layout reads an attribute of the element, or what one decides, there or not: it hears of a change of an attribute of any element of the
/// name from here on (refcount.DocumentCounts.boxed_kinds).
fn noteAttributesRead(resolved: Resolved) void {
    const base = resolved.nodeBase() orelse return;
    const data = element_data.ofNode(base) orelse return;
    const counts = refcount.countsOfDocumentNode(base.documentBase() orelse return) orelse return;
    counts.boxReads(data.name);
}

/// How many times as large the lengths of a box are used as its style `style_values` says them (CSS Viewport 1 4, `zoom`): the layout, and the picture, have all of them so, and what a script reads
/// of a box is divided by it again (html.layout_reads).
fn zoomOf(resolved: Resolved, style_values: *const ComputedStyle) f64 {
    // (Its sizes are those that its element is seen in: that is zoomed already.)
    if (!style_values.flags.zoomed or resolved.pseudo == .view_transition or resolved.pseudo == .transition_part) return 1;
    if (resolved.nodeBase()) |node| if (node.documentBase()) |document| {
        document.documentBits().zoom_laid_out = true;
    };
    return @import("zoom.zig").ofStyle(resolved.node, style_values, resolved.pseudo != .none);
}

/// The `zoom` of `root` is another one, and so are the lengths of all that is in it in the flat tree, whose styles are as they were.
pub fn zoomMoved(document_base: *NodeBase, root: *NodeBase) void {
    if (document_base.registeredInstance()) |document| style_engine.containersZoomed(document);
    var walk = @import("tree_helpers.zig").ShadowIncludingWalk.init(root);
    while (walk.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        // What a slot shows is of a host around the slot's tree: of one around `root`, where the two are in the same tree, and else of one that is walked over with its children.
        if (@import("slot_helpers.zig").slotState(node)) |slot| if (slot.assigned_nodes.items.len != 0 and node.getRoot() == root.getRoot()) {
            for (slot.assigned_nodes.items) |shown| if (shown.get()) |its| zoomMoved(document_base, its);
        };
        const state = element_style.existingOfNode(node) orelse continue;
        state.layout.own = true;
        for (state.pseudo.items) |*p| state.layout.markPseudo(p.name);
        const element = node.registeredInstance() orelse continue;
        changedIn(document_base, element, .style);
        changedIn(document_base, element, .attribute);
    }
}

fn style(context: ?*anyopaque, id: LayoutNode, out: *LayoutStyle) callconv(.c) bool {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return false;
    const held = (source.styleOfBox(id, resolved) catch {
        noteOutOfMemory(source);
        return false;
    }) orelse return false;
    defer held.release();
    dropping.all(&source.steps);
    if (source.grids.queryCapacity() != 0) _ = source.grids.reset(.retain_capacity);
    const zoom_of_it = zoomOf(resolved, held.style);
    fill(held.style, .{ .steps = &source.steps, .allocator = source.allocator, .grids = source.grids.allocator(), .zoom = zoom_of_it }, out) catch {
        noteOutOfMemory(source);
        return false;
    };
    if (out.anchors) |anchors| {
        const its = @constCast(anchors);
        // (Which of them it is placed by is noted in a frame: html.layout_reads.rememberSizes.)
        if (its.option_count != 0) if (resolved.nodeBase()) |node| if (node.documentIsLive()) if (node.documentInstance()) |document| {
            _ = style_engine.rememberSizes(document);
        };
        const grids = source.grids.allocator();
        treesOfAnchors(resolved, grids, its) catch {
            noteOutOfMemory(source);
            return false;
        };
        rulesOfAnchors(resolved, grids, zoom_of_it, held.style, its) catch {
            noteOutOfMemory(source);
            return false;
        };
    }
    if (out.fits_contents) if (resolved.nodeBase()) |node| if (documentOf(node)) |document| if (style_hooks.engineOf(document)) |engine| if (engine.ensureRare()) |rare| {
        rare.fits_controls = true;
    } else |_| {};
    if (out.emphasis != .none) if (resolved.nodeBase()) |node| {
        if (emphasisIsUnder(held.style, node)) out.emphasis = .under;
    };
    const own: OwnBox = if (resolved.pseudo == .none) .of(resolved.node) else .its_styles;
    if (own == .input and isFileControl(resolved)) fileButton(source, resolved, zoom_of_it, out) catch {
        noteOutOfMemory(source);
        return false;
    };
    turnLogical(context, id, held.style, out) catch {
        noteOutOfMemory(source);
        return false;
    };
    // (A float whose shape is a picture has none until that is there.)
    if (out.float_shape != 0) if (float_shapes.pictureOf(held.style)) |picture| {
        const is_there = generated_pictures.isThere(documentOf(resolved.nodeBase() orelse return false) orelse return false, picture, id.id) catch {
            noteOutOfMemory(source);
            return false;
        };
        if (!is_there) out.float_shape = 0;
    };
    dropping.all(&source.pictures);
    switch (resolved.pseudo) {
        .before, .after, .marker, .before_marker, .after_marker, .checkmark, .picker_icon, .legend, .legend_marker => picturesIn(source, id, resolved, held.style) catch {
            noteOutOfMemory(source);
            return false;
        },
        // The marker of an item whose `list-style-type` is `none` is a picture or nothing.
        .none => if (contentPicture(id, resolved.node, held.style) catch {
            noteOutOfMemory(source);
            return false;
        }) |size| {
            source.pictures.append(source.allocator, .{ .at = 0, .size = size }) catch {
                noteOutOfMemory(source);
                return false;
            };
            out.is_picture = true;
        } else if (out.display.list_item and !out.list_style_none and isNone(held.style.get(.list_style_type))) {
            const picture = markerPicture(resolved.node, .marker, held.style) catch {
                noteOutOfMemory(source);
                return false;
            };
            out.list_style_none = picture == null;
        },
        // What an image is as large as by itself is noted with its element, and no question to where that is laid out: nothing in the page is laid out for it.
        .transition_part => if (transitionImage(resolved)) |size| {
            source.pictures.append(source.allocator, .{ .at = 0, .size = size }) catch {
                noteOutOfMemory(source);
                return false;
            };
            out.is_picture = true;
        },
        .backdrop, .first_letter, .details_content, .picker, .label, .view_transition => {},
    }
    if (zoom_of_it != 1) for (source.pictures.items) |*picture| {
        picture.size.width *= @floatCast(zoom_of_it);
        picture.size.height *= @floatCast(zoom_of_it);
    };
    if (source.pictures.items.len != 0) {
        out.pictures = source.pictures.items.ptr;
        out.picture_count = std.math.cast(u16, source.pictures.items.len) orelse std.math.maxInt(u16);
    }
    if (resolved.nodeBase()) |node| layout_fonts.fill(node, held.style, laidOutLanguage, out);
    const state = element_style.existingOf(resolved.node);
    // The layout is told of an element that comes to the document by its style only if it has a style state (invalidation.markInserted):
    // any other has no box yet.
    if (builtin.mode == .debug and resolved.pseudo == .none) invariant.assert(state != null, @src());
    if (resolved.pseudo == .backdrop) out.top_layer = true;
    if (resolved.pseudo == .view_transition) {
        // 3.2.1: "its containing block is the snapshot containing block", which is the window.
        out.top_layer = true;
        out.position = .fixed;
    }
    // A document element that is fullscreen stays where it is, as its style does (css/cascade.zig `adjust`): all else is in it.
    if (resolved.pseudo == .none and out.top_layer and isDocumentElement(resolved.node)) out.top_layer = false;
    if (resolved.pseudo.itemOf()) |item| {
        // The marker of an inline list item is in its line wherever it is said to be (3.5).
        const of_item = if (item == .none) null else source.readStyleOf(resolved.node, pseudoName(item)) catch {
            noteOutOfMemory(source);
            return false;
        };
        defer if (of_item) |its| its.release();
        if (if (of_item) |its| its.style else if (state) |s| if (s.cached) |*cached| cached.style else null else null) |around| if (generated_text.isInside(around)) {
            out.list_style_position = .inside;
        };
        // The spaces of a marker in a line, `white-space: pre` by the browser's sheet (marker.css), and those that the item's own text begins
        // with are one: by the rule alone `<li> text` would have two. CSS Lists 3 says of its rule that it has not "quite the right behavior",
        // and that what follows is to be dropped (3.1.1; https://github.com/w3c/csswg-drafts/issues/4448 and 4891). So it is in Chrome.
        if (out.list_style_position == .inside and out.white_space_collapse == .preserve) out.white_space_collapse = .collapse;
        markerRoom(held.style, source.pictures.items.len != 0, out);
        // Of a marker it says that there is none to be seen: its letters take part in the height of the line that it stands beside.
        out.list_style_none = source.pictures.items.len == 0 and !saysSomething(held.style);
    }
    if (resolved.pseudo == .none) {
        const now = source.stateOf(id, resolved.node, held.style);
        out.line_if_empty = now.line_if_empty;
        out.base_select = now.base_select;
        out.picker_open = now.picker_open;
        out.details = now.details;
        out.details_open = now.details_open;
        out.details_own = now.details_own;
        out.line_break_ideographic = now.line_break_ideographic;
        out.han = now.han;
        out.size_container = source.isContainer(resolved.node, held.style);
        // A box to tick that has the browser's look has no border and no padding, whatever the page says of them (Chrome 160, Firefox 162 and Safari 27.3; GitHub #2571). By
        // CSS UI 4 7.2 it "is laid out like a regular replaced element" (docs/deviations.md).
        if (!out.appearance_none and isTicked(resolved.node)) {
            out.padding = @splat(.fixed(0));
            out.border = @splat(0);
        }
        if (out.appearance_none and isTicked(resolved.node)) {
            // (A rule makes them for few of the boxes that a page draws in another way.)
            const pseudos = source.generatedPseudos(id, resolved.node) catch blk: {
                noteOutOfMemory(source);
                break :blk style_engine.GeneratedPseudos{};
            };
            out.holds_generated = pseudos.before or pseudos.after;
        }
        if (state) |s| if (s.cached) |*cached| {
            if (cached.generated.first_letter and holdsLines(&out.display)) out.first_letter = if (isDutch(resolved.nodeBase())) .of_two else .of_one;
            out.has_first_line = cached.generated.first_line and holdsLines(&out.display);
        };
        // What was answered is the layout's now (`styleChanged`).
        if (state) |s| if (!source.line.isOn()) s.layout.answered(now.bits());
    } else {
        if (breaksByLanguage(held.style)) if (bridge.getNodeBase(resolved.node)) |node| {
            out.line_break_ideographic = isIdeographic(node);
        };
        if (state) |s| if (!source.line.isOn()) s.layout.answeredPseudo(@tagName(resolved.pseudo));
    }
    const effects: Effects = .of(held.style, resolved.pseudo == .none and isDocumentElement(resolved.node));
    out.holds = effects.holds;
    out.stacks = effects.stacks;
    out.blends = effects.blends;
    // It is an item as one with a `z-index` of 0, which says nothing of a box that is none.
    if (effects.will_be_layered) out.z_index_auto = false;
    out.transformed = effects.transformed;
    // (An `overflow` of `clip` too, in Chrome 160 and Firefox 162; the text says other than visible or clip.)
    out.preserves_3d = effects.preserves_3d and out.overflow_x == .visible and out.overflow_y == .visible and !out.paint_containment;
    out.hides_back = effects.hides_back;
    out.clip_path = effects.clips;
    if (source.isSnapped(id, held.style)) noteSnapped(id, resolved, held.style, out);
    if (out.content_visibility_hidden) {
        const display = held.style.display();
        // (Of a pseudo-element it is in its display alone whether size containment can apply to it, CSS Containment 2 4.)
        if (!(if (resolved.pseudo == .none) content_visibility.applies(resolved.node, display) else display.canSizeContain(false))) skipsNothing(out);
    }
    if (resolved.pseudo != .none) return true;
    switch (own) {
        .its_styles, .img => {},
        .foreign => asForeign(out),
        .embedded_drawing => asEmbedded(out),
        .fieldset => asFieldset(out),
        .list_box => asListBox(out),
        .button, .input => if (isPartOfTable(out.display)) asButton(out),
        .embed => if (representsNothing(resolved.node)) {
            out.display.box = .none;
        },
        .math => asMath(resolved.node, out),
    }
    if (out.display.box == .contents and hasNoContents(resolved.node)) out.display.box = .none;
    if ((own == .img or own == .input) and showsItsText(resolved.node)) asItsText(resolved.node, out);
    if (out.size_containment == .none and isOnALine(out.display)) containAtomic(held.style, resolved.node, out);
    if (source.isAskedForSize(id, held.style)) rememberedSize(id, resolved, held.style, out) catch {
        noteOutOfMemory(source);
        return false;
    };
    if (out.content_visibility_hidden or (out.details and !out.details_open)) noteSkips(resolved.nodeBase().?);
    return true;
}

/// The document of `node` has a box whose contents are skipped (`skipsAnything`). (Without memory for that note it is as if it had none.)
fn noteSkips(node: *NodeBase) void {
    const engine = style_hooks.engineOf(documentOf(node) orelse return) orelse return;
    const rare = engine.ensureRare() catch return;
    rare.skips_laid_out = true;
}

/// Whether any box of `document` was ever laid out to skip its contents: only then is it worth while to look around an element for one.
pub fn skipsAnything(document: *Instance) bool {
    const engine = style_hooks.engineOf(document) orelse return false;
    return if (engine.rare) |rare| rare.skips_laid_out else false;
}

fn isEmphasizedByLanguage(computed: *const ComputedStyle) bool {
    const read: Read = .{ .style = computed };
    if (!read.hasOwn(.text_emphasis_position)) return false;
    const place = read.get(.text_emphasis_position);
    return place == .keyword and place.keyword == .auto;
}

fn saysLogical(computed: *const ComputedStyle) bool {
    const read: Read = .{ .style = computed };
    return isLogical(read.keyword(.float)) or isLogical(read.keyword(.clear));
}

fn isLogical(side: css.style_values.Keyword) bool {
    return side == .inline_start or side == .inline_end;
}

/// `float` and `clear` of `inline-start` and `inline-end` are "of the containing block's" direction (CSS Logical 1 2.1), of which the box's own style says nothing.
fn turnLogical(context: ?*anyopaque, id: LayoutNode, computed: *const ComputedStyle, out: *LayoutStyle) style_engine.Error!void {
    if (!saysLogical(computed)) return;
    const read: Read = .{ .style = computed };
    const turns_float = isLogical(read.keyword(.float));
    const turns_clear = isLogical(read.keyword(.clear));
    const source = sourceOf(context);
    // (An inline box, and one that is not there, is no containing block of a float: the block container is that they are in.)
    var holder = id;
    const is_turned = while (true) {
        holder = parentOf(context, holder);
        const around = source.resolveRead(holder) orelse return;
        const held = (try source.readStyleOf(around.node, try source.nameOf(around))) orelse return;
        defer held.release();
        const display = held.style.display();
        if (display.box == .contents or display.box == .normal and display.outer == .inline_ and display.inner == .flow) continue;
        break (Read{ .style = held.style }).keyword(.direction) == .rtl;
    };
    if (!is_turned) return;
    if (turns_float) out.float = if (out.float == .left) .right else .left;
    if (turns_clear) out.clear = if (out.clear == .left) .right else .left;
}

/// CSS Sizing 4 5.1 and 5.2.1, of the element that `resolved` names, whose box `out` describes: from now on it remembers how large it is on the axes whose
/// `contain-intrinsic-size` says `auto`, and is that large on them while it skips its contents, instead of what the property has beside that word. One without
/// a box says nothing: what it remembers stays (dom.style.remembered_sizes).
///
/// One whose `content-visibility` says `auto` is among them, whatever its `contain-intrinsic-size` says, and skips its contents until it is found to be relevant to
/// the user (CSS Contain 2 4.3; html.relevant_contents). It has the containments all the same, but that of its size.
fn rememberedSize(id: LayoutNode, resolved: Resolved, values: *const ComputedStyle, out: *LayoutStyle) std.mem.Allocator.Error!void {
    if (out.display.box == .none or out.display.box == .contents) return;
    const computed: Read = .{ .style = values };
    const is_auto = resolved.pseudo == .none and computed.keyword(.content_visibility) == .auto and content_visibility.applies(resolved.node, values.display());
    const width = is_auto or css.sizing_values.saysAuto(computed.get(.contain_intrinsic_width));
    const height = is_auto or css.sizing_values.saysAuto(computed.get(.contain_intrinsic_height));
    const base = resolved.nodeBase() orelse return;
    const document = (if (base.documentIsLive()) base.documentInstance() else null) orelse return;
    const sizes = (if (width or height) style_engine.rememberSizes(document) else style_engine.rememberedSizes(document)) orelse return;
    const vertical = computed.keyword(.writing_mode) != .horizontal_tb;
    // An inline box has no content box ("only elements capable of being ResizeObserver targets"), and what the element remembers stays: Blink, Gecko and WebKit.
    // One that has size containment remembers how large it is with that, which the text has it not: "but does not have size containment". It would jump from there
    // to the size of long ago when it begins to skip its contents, and what is around it with it. (All three, and auto-012.html: docs/deviations.md.)
    const boxed = !isOnALine(out.display) or content_visibility.isReplaced(resolved.node);
    const was_skipped = sizes.relevances != 0 and sizes.isSkipped(id.id);
    const its = (try sizes.read(id.id, .{
        .auto = if (vertical) .{ height, width } else .{ width, height },
        .records = boxed and !out.content_visibility_hidden,
        .vertical = vertical,
        // (All of a picture is seen, and of what is printed: content_visibility.isIrrelevant.)
        .relevance = is_auto and style_engine.paperOf(document) == null,
    })) orelse return;
    // (What is skipped on the screen is so still when the page was printed, and as large there as it was.)
    const is_seen_whole = style_engine.isSeenWhole(document);
    if (is_seen_whole) its.records = false;
    if (its.relevance.isSkipped() and !is_seen_whole) {
        // (A count may have been made before this was read, and had what is in it.)
        if (!was_skipped) generated_text.treeMoved(document, base);
        out.content_visibility_hidden = true;
        out.size_containment = .size;
        its.records = false;
    }
    if (!out.content_visibility_hidden) return;
    const said: [2]?f64 = .{ its.axes[@intFromBool(vertical)].size, its.axes[@intFromBool(!vertical)].size };
    if (width) if (said[0]) |size| {
        out.contain_intrinsic_width = size;
    };
    if (height) if (said[1]) |size| {
        out.contain_intrinsic_height = size;
    };
}

/// CSS Scroll Snap 1 3, of the element or pseudo-element that `resolved` names, whose box `out` describes: the document has it from now on among what
/// snaps and what is snapped to, or has it there no more (dom.style.scroll_snaps; html.scroll_snap, which reads the values).
fn noteSnapped(id: LayoutNode, resolved: Resolved, values: *const ComputedStyle, out: *const LayoutStyle) void {
    const computed: Read = .{ .style = values };
    const boxed = out.display.box != .none and out.display.box != .contents;
    const base = resolved.nodeBase() orelse return;
    const document = (if (base.documentIsLive()) base.documentInstance() else null) orelse return;
    const snaps = style_engine.keepScrollSnaps(document) orelse return;
    // (Out of memory: it does not snap.)
    snaps.read(id.id, .{
        .container = boxed and !computed.get(.scroll_snap_type).isKeyword(.none),
        .area = boxed and !computed.get(.scroll_snap_align).isKeyword(.none),
    }) catch {};
}

/// Whether a box of `display` is an inline box, or that of a replaced element on a line.
fn isOnALine(display: platform.LayoutDisplay) bool {
    return display.box == .normal and display.outer == .inline_ and display.inner == .flow;
}

/// Whether it takes the element to say which containments a box of the style `values` has: `skipsNothing`, `containAtomic`.
fn containmentAsksWhose(values: *const ComputedStyle) bool {
    const computed: Read = .{ .style = values };
    if (computed.keyword(.content_visibility) == .hidden and !computed.display().canSizeContain(false)) return true;
    const display = displayOf(computed.display());
    return isOnALine(display) and atomicContainment(computed, display).any;
}

/// What the containments of `computed` do to a box that is on a line as one: CSS Contain 2 2 has them do nothing to "non-atomic inline-level boxes" alone.
fn atomicContainment(computed: Read, display: platform.LayoutDisplay) Containment {
    var atomic = display;
    atomic.inner = .flow_root;
    return .of(computed, atomic);
}

/// The containments of a replaced element on a line, whose box is an atomic one.
fn containAtomic(values: *const ComputedStyle, element: *Instance, out: *LayoutStyle) void {
    const containment = atomicContainment(.{ .style = values }, out.display);
    if (!containment.any or showsItsText(element)) return;
    if (!content_visibility.isReplaced(element)) {
        const data = element_data.of(element) orelse return;
        if (!data.name.is(.html, "object") or embedded_rendering.representsNestedContent(element)) return;
    }
    out.contained = true;
    out.size_containment = containment.size;
    out.paint_containment = containment.paint;
    out.layout_containment = containment.layout;
}

/// Whether `element` is the one that is right in its document.
pub fn isDocumentElement(element: *Instance) bool {
    const base = bridge.getNodeBase(element) orelse return false;
    const parent = base.parent_node orelse return false;
    return parent.node_type == NodeBase.DOCUMENT_NODE;
}

/// The matrices of `id`'s box, `box` (LayoutSource.transform). A style that nobody reads any more has none.
fn boxTransforms(context: ?*anyopaque, id: LayoutNode, box: *const platform.TransformBox, out: *platform.BoxTransforms) callconv(.c) bool {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return false;
    const held = (source.styleOfBox(id, resolved) catch {
        noteOutOfMemory(source);
        return false;
    }) orelse return false;
    defer held.release();
    const zoom = zoomOf(resolved, held.style);
    const given = box;
    var unzoomed = given.*;
    if (zoom != 1) {
        unzoomed.width /= zoom;
        unzoomed.height /= zoom;
        for ([_]*platform.Rect{ &unzoomed.content, &unzoomed.holder_border, &unzoomed.holder_padding, &unzoomed.holder_content }) |rect| rect.* = scaledRect(rect.*, 1 / zoom);
    }
    return transformsIn(source, resolved, held.style, &unzoomed, zoom, out);
}

fn isDutch(node: ?*NodeBase) bool {
    var parts = std.mem.splitScalar(u8, laidOutLanguage(node orelse return false), '-');
    return std.ascii.eqlIgnoreCase(parts.first(), "nl");
}

/// Whether a box of `display` is a block container, which has a first line (CSS Pseudo 4 2.1: "a block container, or a multi-column container, table cell or caption").
fn holdsLines(display: *const platform.LayoutDisplay) bool {
    return switch (display.box) {
        .normal => display.inner == .flow_root or display.inner == .flow and display.outer != .inline_,
        .internal => display.internal == .table_cell or display.internal == .table_caption,
        else => false,
    };
}

fn scaledRect(rect: platform.Rect, by: f64) platform.Rect {
    return .{ .x = rect.x * by, .y = rect.y * by, .width = rect.width * by, .height = rect.height * by };
}

/// `matrix`, which moves a box in its own px, in those of the page, of which `zoom` are one of those.
fn zoomedMatrix(matrix: [16]f64, zoom: f64) [16]f64 {
    var out = matrix;
    if (zoom != 1) for (0..3) |i| {
        // Column 3 is how far it goes, and row 3 what stands farther away is divided by.
        out[12 + i] *= zoom;
        out[i * 4 + 3] /= zoom;
    };
    return out;
}

/// `boxTransforms` in the box's own px.
fn transformsIn(source: *Source, resolved: Resolved, style_values: *const ComputedStyle, box: *const platform.TransformBox, zoom: f64, out: *platform.BoxTransforms) bool {
    // CSS Transforms 1 9: of a box, `fill-box` is its content box, and `stroke-box` and `view-box` are its border box.
    const reference: css.used_transform.Reference = switch (style_values.keyword(.transform_box)) {
        .content_box, .fill_box => .{ .x = box.content.x, .y = box.content.y, .width = box.content.width, .height = box.content.height },
        else => .{ .width = box.width, .height = box.height },
    };
    const offset = if (style_values.get(.offset_path) == .motion_path) motionOf(source, resolved, style_values, reference, box) catch {
        noteOutOfMemory(source);
        return false;
    } else null;
    const own = css.used_transform.matrixOf(source.allocator, style_values, reference, offset) catch {
        noteOutOfMemory(source);
        return false;
    };
    const contents = css.used_transform.perspectiveOf(source.allocator, style_values, reference) catch {
        noteOutOfMemory(source);
        return false;
    };
    if (own) |matrix| out.own = zoomedMatrix(matrix, zoom);
    if (contents) |matrix| out.contents = zoomedMatrix(matrix, zoom);
    out.of_holder = style_values.get(.offset_path) == .motion_path;
    return own != null or contents != null;
}

/// Where the `offset-path` of a box has it (motion_path.zig).
noinline fn motionOf(source: *Source, resolved: Resolved, style_values: *const ComputedStyle, reference: css.used_transform.Reference, box: *const platform.TransformBox) std.mem.Allocator.Error!?css.used_transform.Offset {
    const node = bridge.getNodeBase(resolved.node) orelse return null;
    const rect = struct {
        fn rect(of: platform.Rect) svg_geometry.Rect {
            return .{ .x = of.x, .y = of.y, .width = of.width, .height = of.height };
        }
    }.rect;
    var around: motion_path.Around = .{ .border = rect(box.holder_border), .padding = rect(box.holder_padding), .content = rect(box.holder_content) };
    if (style_values.get(.offset_path).motion_path.data == .box) if (source.resolveRead(box.holder)) |holder| if (holder.pseudo == .none) {
        const held = source.heldStyleOf(box.holder, holder.node) catch return error.OutOfMemory;
        defer if (held) |its| its.release();
        if (held) |its| around.corners = try css.used_corners.of(source.allocator, its.style, box.holder_border.width, box.holder_border.height);
    };
    return motion_path.offsetOf(source.allocator, node, style_values, reference, &around) catch return error.OutOfMemory;
}

/// The round corners of `id`'s box (LayoutSource.corners).
fn boxCorners(context: ?*anyopaque, id: LayoutNode, width: f64, height: f64, out: *platform.BoxCorners) callconv(.c) bool {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return false;
    const held = (source.styleOfBox(id, resolved) catch {
        noteOutOfMemory(source);
        return false;
    }) orelse return false;
    defer held.release();
    const zoom = zoomOf(resolved, held.style);
    var used = (css.used_corners.of(source.allocator, held.style, width / zoom, height / zoom) catch {
        noteOutOfMemory(source);
        return false;
    }) orelse return false;
    for (&used.radii) |*radius| for (radius) |*side| {
        side.* *= zoom;
    };
    out.* = .{ .radii = used.radii, .shapes = used.shapes };
    return true;
}

/// What is seen of `id`'s box (LayoutSource.paint).
fn paintBox(context: ?*anyopaque, id: LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) callconv(.c) i32 {
    const source = sourceOf(context);
    const picturing = source.picturing orelse return 0;
    const resolved = source.resolveRead(id) orelse return 0;
    const pseudo = source.nameOf(resolved) catch return -1;
    const held = ((if (pseudo == null) source.heldStyleOf(id, resolved.node) else source.readStyleOf(resolved.node, pseudo)) catch return -1) orelse return 0;
    defer held.release();
    var arena: std.heap.ArenaAllocator = .init(source.allocator);
    defer arena.deinit();
    const opened = box_paint.paint(&.{ .source = source, .picturing = picturing, .node = resolved.node, .pseudo = pseudo, .what = what, .to = to, .scratch = arena.allocator(), .image = if (resolved.pseudo == .transition_part) capturedImage(resolved) else null, .zoom = zoomOf(resolved, held.style) }, held.style) catch return -1;
    return @intCast(opened);
}

noinline fn capturedImage(resolved: Resolved) ?box_paint.Captured {
    if (resolved.part.part != .old and resolved.part.part != .new) return null;
    return .{ .of = resolved.part.captured(resolved.node) orelse return null, .part = resolved.part.part };
}

/// The caret of `document` (LayoutSource.caret).
fn caretOf(context: ?*anyopaque, document: LayoutNode, out: *platform.TextCaret) callconv(.c) bool {
    const source = sourceOf(context);
    if (source.picturing == null) return false;
    const resolved = source.resolveRead(document) orelse return false;
    return @import("caret_paint.zig").of(source, resolved.node, out);
}

/// How the letters look of the text `id` (LayoutSource.textLook).
fn textLook(context: ?*anyopaque, id: LayoutNode, out: *platform.TextLook) callconv(.c) bool {
    const source = sourceOf(context);
    const picturing = source.picturing orelse return false;
    const resolved = source.resolveRead(id) orelse return false;
    const base = resolved.nodeBase() orelse return false;
    const element = if (base.node_type == NodeBase.ELEMENT_NODE) resolved.node else source.elementAround(resolved.node) orelse return false;
    var arena: std.heap.ArenaAllocator = .init(source.allocator);
    defer arena.deinit();
    // (What stands right in a details element is in its ::details-content.)
    const pseudo: Pseudo = if (base.node_type != NodeBase.ELEMENT_NODE and hasContentStyle(element, bridge.getNodeBase(element) orelse base)) .details_content else resolved.pseudo;
    const is_seen = box_paint.textLook(source, picturing, arena.allocator(), element, if (pseudo == .none or pseudo == .label) null else pseudoName(pseudo), out) catch return false;
    if (is_seen) zoomLook(out, @import("zoom.zig").used(element));
    const chosen = if (base.node_type == NodeBase.ELEMENT_NODE and resolved.pseudo == .none) @import("caret_paint.zig").selectedIn(element) else null;
    if (is_seen and (base.node_type != NodeBase.ELEMENT_NODE or chosen != null)) {
        // (The next read has the room of its lines and its shadows.)
        const lines = picturing.keep.dupe(platform.TextLine, if (out.lines) |lines| lines[0..out.line_count] else &.{}) catch return false;
        const thrown = picturing.keep.dupe(platform.TextShadow, if (out.shadows) |its| its[0..out.shadow_count] else &.{}) catch return false;
        out.lines = lines.ptr;
        out.shadows = thrown.ptr;
        (if (chosen) |own| box_paint.fieldParts(source, picturing, arena.allocator(), element, own, out) else box_paint.textParts(source, picturing, arena.allocator(), element, base, out)) catch return false;
    }
    return is_seen;
}

/// `look`, whose lengths are an element's own, in px of the page.
fn zoomLook(look: *platform.TextLook, zoom: f64) void {
    if (zoom == 1) return;
    look.stroke *= zoom;
    if (look.lines) |lines| for (@constCast(lines[0..look.line_count])) |*line| {
        inline for (.{ "thickness", "offset", "font_size" }) |length| @field(line, length) *= zoom;
        for (&line.inset) |*side| side.* *= zoom;
    };
    if (look.shadows) |thrown| for (@constCast(thrown[0..look.shadow_count])) |*shadow| {
        inline for (.{ "x", "y", "blur" }) |length| @field(shadow, length) *= zoom;
    };
}

/// LayoutSource.pageName: `page`, as `pageNameNumber` has it.
fn pageNameOf(context: ?*anyopaque, id: LayoutNode) callconv(.c) u32 {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return 0;
    if (resolved.pseudo != .none) return 0;
    const held = (source.heldStyleOf(id, resolved.node) catch return 0) orelse return 0;
    defer held.release();
    return switch (held.style.get(.page)) {
        .text => |own| pageNameNumber(own.bytes),
        else => 0,
    };
}

/// The number that stands for the page name `name`, as CSS writes it, in a layout on paper: never 0. (Two names in one document with the same 32 bits would be one page.)
pub fn pageNameNumber(its_name: []const u8) u32 {
    return @max(1, @as(u32, @truncate(std.hash.Wyhash.hash(0, its_name))));
}

/// The ::marker of a list item (LayoutSource.markerOf).
fn markerOf(context: ?*anyopaque, id: LayoutNode) callconv(.c) LayoutNode {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return .none;
    const marker = resolved.pseudo.markerOfIt() orelse return .none;
    const held = ((if (marker == .marker) source.heldStyleOf(id, resolved.node) else source.readStyleOf(resolved.node, pseudoName(resolved.pseudo))) catch return .none) orelse return .none;
    defer held.release();
    if (!held.style.display().list_item) return .none;
    // (CSS Lists 3, of the marker box and `content: none`: that "suppresses its creation".)
    const own = (source.readStyleOf(resolved.node, pseudoName(marker)) catch return .none) orelse return .none;
    defer own.release();
    return if (isNone(own.style.get(.content))) .none else idOf(resolved.node, marker);
}

/// What a control says (LayoutSource.controlLabel).
fn controlLabel(context: ?*anyopaque, id: LayoutNode, out: *platform.ControlLabel) callconv(.c) bool {
    const source = sourceOf(context);
    const picturing = source.picturing orelse return false;
    const resolved = source.resolveRead(id) orelse return false;
    if (resolved.pseudo != .none) return false;
    var arena: std.heap.ArenaAllocator = .init(source.allocator);
    defer arena.deinit();
    if (!(box_paint.controlLabel(source, picturing, arena.allocator(), resolved.node, &source.scratch, out) catch false)) return false;
    const zoom = @import("zoom.zig").used(resolved.node);
    zoomLook(&out.look, zoom);
    if (control_paint.kindOf(resolved.node)) |control| if (control == .text or control == .area) {
        const held = (source.readStyleOf(resolved.node, "placeholder") catch null) orelse return true;
        defer held.release();
        out.hint = .{};
        hintStyle(source, resolved, held.style, zoom, &out.hint.?) catch return false;
    } else if (control == .file) {
        const held = (source.readStyleOf(resolved.node, "file-selector-button") catch null) orelse return true;
        defer held.release();
        if (held.style.display().box == .none) return true;
        dropping.all(&source.steps);
        if (source.grids.queryCapacity() != 0) _ = source.grids.reset(.retain_capacity);
        out.button = .{ .text = .from(@import("control_labels.zig").choose_file) };
        const button = &out.button.?;
        fill(held.style, .{ .steps = &source.steps, .allocator = source.allocator, .grids = source.grids.allocator(), .zoom = zoom }, &button.style) catch return false;
        if (resolved.nodeBase()) |node| layout_fonts.fill(node, held.style, laidOutLanguage, &button.style);
        button.look.color = box_paint.lettersColor(held.style);
        button.look.language = out.look.language;
        button.border = button.style.border;
        // (A percentage of either is of nothing: APPROXIMATION.)
        for (&button.margin, button.style.margin) |*side, length| side.* = if (length.kind == .length) length.px else 0;
        for (&button.padding, button.style.padding) |*side, length| side.* = if (length.kind == .length) length.px else 0;
    };
    return true;
}

fn isFileControl(resolved: Resolved) bool {
    return resolved.pseudo == .none and isFile(resolved.node);
}

fn isFile(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    if (!data.name.is(.html, "input")) return false;
    const its_type = data.findAttribute(null, "type") orelse return false;
    return std.ascii.eqlIgnoreCase(its_type.value, "file");
}

/// How large the button of a file's control is (LayoutStyle.file_button).
fn fileButton(source: *Source, resolved: Resolved, zoom: f64, out: *LayoutStyle) style_engine.Error!void {
    const held = (try source.readStyleOf(resolved.node, "file-selector-button")) orelse return;
    defer held.release();
    const read: Read = .{ .style = held.style };
    if (held.style.display().box == .none) {
        out.file_button = .none;
        return;
    }
    // By the page's sides: its margin, and its border and padding.
    var margin: [4]f64 = @splat(0);
    var edges: [4]f64 = @splat(0);
    inline for (.{ .{ .margin_top, .border_top_width, .padding_top }, .{ .margin_right, .border_right_width, .padding_right }, .{ .margin_bottom, .border_bottom_width, .padding_bottom }, .{ .margin_left, .border_left_width, .padding_left } }, 0..) |side, i| {
        margin[i] = px(read.get(side[0]));
        edges[i] = px(read.get(side[1])) + px(read.get(side[2]));
    }
    // (By the sides of its lines: what is above them is at the right of lines that run down.)
    const is_across, const above: usize, const below: usize = switch (out.writing_mode) {
        .horizontal_tb, .horizontal_bt, .mirrored_tb, .mirrored_bt => .{ true, 0, 2 },
        .sideways_lr => .{ false, 3, 1 },
        else => .{ false, 1, 3 },
    };
    const beside: [2]usize = if (is_across) .{ 1, 3 } else .{ 0, 2 };
    const size = bounded(px(read.get(.font_size)) * zoom);
    const lines = edges[above] + edges[below];
    const sides = edges[beside[0]] + edges[beside[1]];
    const in_border = read.keyword(.box_sizing) == .border_box;
    const inside = struct {
        /// The content box of what `value` says, in a box with `around` around that; null where it says no length. (A percentage is of nothing here.)
        fn inside(value: Value, around: f64, zoomed: f64) ?f32 {
            if (value != .length or value.length.unit != .px) return null;
            return @floatCast(bounded(@max(0, value.length.value - around) * zoomed));
        }
    }.inside;
    const as_letters = platform.FileButton.as_letters;
    out.file_button = .{
        .above = @floatCast(bounded((margin[above] + edges[above]) * zoom)),
        .below = @floatCast(bounded((margin[below] + edges[below]) * zoom)),
        .beside = @floatCast(bounded((margin[beside[0]] + margin[beside[1]] + sides) * zoom)),
        .letters = if (size == out.font_size) 0 else @floatCast(size),
        .height = inside(if (is_across) read.get(.height) else read.get(.width), if (in_border) lines else 0, zoom) orelse as_letters,
        .width = inside(if (is_across) read.get(.width) else read.get(.height), if (in_border) sides else 0, zoom) orelse as_letters,
        .least_height = inside(if (is_across) read.get(.min_height) else read.get(.min_width), if (in_border) lines else 0, zoom) orelse 0,
    };
}

/// Protocol 6.9 LayoutSource.wordsIn: the engine has dictionaries.
fn wordsIn(context: ?*anyopaque, data: platform.Str, out: [*]u32, capacity: u32) callconv(.c) u32 {
    const none = platform.LayoutSource.no_words;
    if (script_engine.capabilities.words_of_languages == .unsupported) return none;
    const source = sourceOf(context);
    const words = source.words orelse opened: {
        source.words = script_engine.openLanguageWords() orelse return none;
        break :opened source.words.?;
    };
    return script_engine.wordsIn(words, data.slice(), out[0..capacity]) orelse none;
}

/// The file of a page's font (LayoutSource.fontFile): layout_fonts.zig has the font's address in its faces.
pub fn fontFile(context: ?*anyopaque, font: *const anyopaque, out: *platform.FontFile) callconv(.c) bool {
    const own: *font_loading.LoadedFont = @ptrCast(@alignCast(@constCast(font)));
    if (context != null) if (sourceOf(context).picturing) |picturing| if (picturing.held) |held| held.holdFont(own) catch return false;
    return font_loading.fileOf(own, out);
}

/// The foreignObject elements that the drawing of an svg element shows (LayoutSource.foreignObjects; SVG 2 12.1, GitHub #1117), and of a document whether it
/// may have any.
fn foreignObjects(context: ?*anyopaque, id: LayoutNode, size: platform.Size, out: [*]platform.ForeignBox, capacity: u32) callconv(.c) u32 {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return 0;
    const node = (if (resolved.pseudo == .none) resolved.nodeBase() else null) orelse return 0;
    const document = if (node.node_type == NodeBase.DOCUMENT_NODE) node else node.documentBase() orelse return 0;
    if (!document.documentBits().foreign_objects_seen) return 0;
    if (node == document) return 1;
    var found: std.ArrayList(svg_geometry.Drawing.Foreign) = .empty;
    defer found.deinit(source.allocator);
    // (The drawing is in px of its own, and what is in a foreignObject in those of the page: it has the zoom itself.)
    const zoom = @import("zoom.zig").used(node.instance());
    foreignIn(source.allocator, node, .{ .width = size.width / zoom, .height = size.height / zoom }, &found) catch {
        noteOutOfMemory(source);
        return 0;
    };
    for (found.items[0..@min(found.items.len, capacity)], out) |*one, *box| {
        const m = &one.matrix;
        box.* = .{ .node = idOf(one.node.instance(), .none), .width = one.width * zoom, .height = one.height * zoom, .matrix = .{ .a = m.a, .b = m.b, .c = m.c, .d = m.d, .e = m.e * zoom, .f = m.f * zoom } };
    }
    return @intCast(found.items.len);
}

fn foreignIn(allocator: std.mem.Allocator, svg: *NodeBase, size: platform.Size, found: *std.ArrayList(svg_geometry.Drawing.Foreign)) std.mem.Allocator.Error!void {
    const drawing = (try svg_geometry.Drawing.beginInside(allocator, svg, .{ size.width, size.height })) orelse return;
    defer drawing.end();
    try drawing.foreignObjects(allocator, found, HeardOf);
}

const HeardOf = struct {
    /// The layout has the boxes that are made from the child list of `container`: it hears of the next change there (`tell`).
    pub fn children(container: *NodeBase) void {
        readNow(container);
    }

    /// It hears from here on of the style and the attributes of `foreign_object` and of each element that this is in, up to `svg`: they say whether it is
    /// shown, how large it is and where.
    pub fn foreign(svg: *NodeBase, foreign_object: *NodeBase) void {
        const counts = refcount.countsOfDocumentNode(foreign_object.documentBase() orelse return) orelse return;
        var at = foreign_object;
        while (true) {
            if (element_data.ofNode(at)) |data| counts.boxReads(data.name);
            // (That has a box, and is asked for its style apart: a change of it that the layout has not read yet is still to be read.)
            if (at == svg) return;
            if (element_style.existingOfNode(at)) |state| state.layout.answered(.{});
            at = at.parent_node orelse return;
        }
    }
};

/// The first foreignObject came to a tree of `document`: its next layout asks every drawing what it shows (`foreignObjects`). It asked none before, and may have
/// been told of no more changes in a list there, for it said that it reads that anyway (`tell`).
pub fn foreignObjectsBegin(document: *NodeBase) void {
    document.documentBits().foreign_objects_seen = true;
    const engine = style_hooks.engineOf(document.registeredInstance() orelse return) orelse return;
    engine.layoutReadsAll();
}

/// Whether `element` is a foreignObject, whose box is as the drawing has it, and not as its style says.
fn isForeignObject(element: *Instance) bool {
    return OwnBox.of(element) == .foreign;
}

/// Whether `element` is a `<br>` or a `<wbr>`.
fn isBreak(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    return data.name.is(.html, "br") or data.name.is(.html, "wbr");
}

/// HTML 4.8.6: an `embed` with neither a `src` nor a `type`, and one in a media element, "represents nothing": it has no box in any of the three browsers.
fn representsNothing(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    if (!data.name.is(.html, "embed")) return false;
    if (data.findAttribute(null, "src") == null and data.findAttribute(null, "type") == null) return true;
    const base = bridge.getNodeBase(element) orelse return false;
    var parent = base.parent_node;
    while (parent) |node| : (parent = node.parent_node) if (element_data.ofNode(node)) |its| if (its.name.is(.html, "video") or its.name.is(.html, "audio")) return true;
    return false;
}

/// The replaced elements and the controls with `display: contents`, by which they have no box: "br, wbr, meter, progress, canvas, embed, object, audio, iframe, img, video, frame, frameset, input,
/// textarea, select" act as with `none` (CSS Display 4 B). An object shows none of what is in its place then.
fn hasNoContents(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    inline for (.{ "br", "wbr", "meter", "progress", "canvas", "embed", "object", "audio", "iframe", "img", "video", "frame", "frameset", "input", "textarea", "select" }) |local| {
        if (data.name.is(.html, local)) return true;
    }
    return false;
}

/// An `<input>` that is a box to tick, or one of several.
fn isTicked(element: *Instance) bool {
    if (element.stateAs(interfaces.HTMLInputElement.State) == null) return false;
    const its = a11y.attribute(element, "type") orelse return false;
    return std.ascii.eqlIgnoreCase(its, "checkbox") or std.ascii.eqlIgnoreCase(its, "radio");
}

/// The elements whose box is another one than their style says, or may be (`style`): asked for by the name once, how long that is first.
const OwnBox = enum {
    its_styles,
    foreign,
    fieldset,
    list_box,
    button,
    input,
    img,
    embed,
    /// The root of a drawing that an object or an embed element shows.
    embedded_drawing,
    math,

    fn of(element: *Instance) OwnBox {
        const data = element_data.of(element) orelse return .its_styles;
        const name_of_it = data.name;
        return switch (name_of_it.namespace) {
            .html => switch (name_of_it.local_name.len) {
                3 => if (name_of_it.is(.html, "img")) .img else .its_styles,
                5 => if (name_of_it.is(.html, "input")) .input else if (name_of_it.is(.html, "embed")) .embed else .its_styles,
                6 => if (name_of_it.is(.html, "button")) .button else if (name_of_it.is(.html, "select") and selector_matching.selectKindOf(data) == .list_box) .list_box else .its_styles,
                8 => if (name_of_it.is(.html, "fieldset")) .fieldset else .its_styles,
                else => .its_styles,
            },
            .svg => if (name_of_it.is(.svg, "foreignObject")) .foreign else if (name_of_it.is(.svg, "svg") and isEmbeddedRoot(bridge.getNodeBase(element) orelse return .its_styles)) .embedded_drawing else .its_styles,
            .mathml => .math,
            else => .its_styles,
        };
    }

    /// Whether the box of `element`, whose is this, is another one than `computed` says.
    fn isAnother(self: OwnBox, element: *Instance, computed: *const ComputedStyle) bool {
        return switch (self) {
            .its_styles => false,
            .foreign, .fieldset, .list_box, .embedded_drawing, .math => true,
            .button => isPartOfTable(displayOf(computed.display())),
            // (A file's is as large as its button, whose style is no part of its own: GitHub #2414.)
            .input => isPartOfTable(displayOf(computed.display())) or isFile(element) or showsItsText(element),
            .img => showsItsText(element),
            .embed => representsNothing(element),
        };
    }
};

/// `out`, the style of a select that shows its options in rows, as its box has it (HTML 15.5.16: "expected to render as an 'inline-block' box"): a block
/// container, whatever the inner display type is that the page says, and one that scrolls, also where the page says `overflow: visible`. The options that
/// have no room would stand over what is below the select then, and be out of reach where that hides them (Firefox 162 and Safari 27.3 scroll it too;
/// Chrome 160 lets them out).
fn asListBox(out: *LayoutStyle) void {
    const display = &out.display;
    if (display.box == .none or display.box == .contents) return;
    const on_a_line = display.box == .internal or display.outer == .inline_;
    display.* = .{ .outer = if (on_a_line) .inline_ else .block, .inner = .flow_root, .was_inline = display.was_inline };
    if (out.overflow_x == .visible and out.overflow_y == .visible) {
        // (Along its rows, as html.css has it.)
        const goes_down = out.writing_mode != .horizontal_tb;
        out.overflow_x = if (goes_down) .scroll else .hidden;
        out.overflow_y = if (goes_down) .hidden else .scroll;
    }
    out.column_count = 0;
    out.column_width = std.math.nan(f64);
    out.column_height = std.math.nan(f64);
    out.line_clamp = 0;
}

/// `out`, the style of an element of MathML's, as its box has it: a token holds lines and no parts of a formula, and the cell of an `mtable` such parts.
fn asMath(element: *Instance, out: *LayoutStyle) void {
    const name_of_it = (element_data.of(element) orelse return).name;
    const display = &out.display;
    switch (display.box) {
        .normal => if (display.inner == .math and mathKindOf(name_of_it.local_name).isToken()) {
            display.inner = .math_text;
        },
        // (3.5.3: "The <mtd> element generates an anonymous <mrow> box.")
        .internal => if (display.internal == .table_cell and std.mem.eql(u8, name_of_it.local_name, "mtd")) {
            display.inner = .math;
        },
        .none, .contents => {},
    }
    // 2.2.2: "white-space is treated as nowrap on all MathML elements." (That is of the layout of a formula: one that the page has made a box of another kind breaks its lines as that does, as in
    // Chrome 159 and in WPT mathml/relations/css-styling/display-2.html. Safari 27.3 breaks none in it.)
    if (display.inner.isInFormula()) out.text_wrap_mode = .nowrap;
}

/// How the element of MathML that is called `local` is laid out.
fn mathKindOf(local: []const u8) platform.LayoutMath.Kind {
    const kinds = std.StaticStringMap(platform.LayoutMath.Kind).initComptime(.{
        .{ "math", .math },              .{ "mpadded", .padded }, .{ "mspace", .space },          .{ "mtext", .text },
        .{ "mi", .token },               .{ "mn", .token },       .{ "ms", .token },              .{ "annotation", .token },
        .{ "annotation-xml", .token },   .{ "mo", .operator },    .{ "mfrac", .fraction },        .{ "msqrt", .square_root },
        .{ "mroot", .root },             .{ "msub", .sub },       .{ "msup", .super },            .{ "msubsup", .sub_super },
        .{ "munder", .under },           .{ "mover", .over },     .{ "munderover", .under_over }, .{ "mmultiscripts", .multiscripts },
        .{ "mprescripts", .prescripts }, .{ "mtd", .cell },       .{ "mtable", .table },
    });
    return kinds.get(local) orelse .row;
}

/// Protocol 6.9 LayoutSource.math.
fn mathOf(context: ?*anyopaque, id: LayoutNode, out: *platform.LayoutMath) callconv(.c) bool {
    const resolved = sourceOf(context).resolveRead(id) orelse return false;
    if (resolved.pseudo != .none) return false;
    const data = element_data.of(resolved.node) orelse return false;
    if (data.name.namespace != .mathml) return false;
    noteAttributesRead(resolved);
    out.* = .{ .kind = mathKindOf(data.name.local_name) };
    const asked: MathAttributes = .{ .element = resolved.node };
    switch (out.kind) {
        .operator => {
            out.form = asked.form();
            inline for (.{ "stretchy", "symmetric", "largeop", "movablelimits" }) |name_of_it| @field(out, name_of_it) = asked.said(name_of_it);
            out.lspace = asked.length("lspace", .with_percentages);
            out.rspace = asked.length("rspace", .with_percentages);
            out.min_size = asked.length("minsize", .with_percentages);
            out.max_size = asked.length("maxsize", .with_percentages);
        },
        .padded => {
            out.lspace = asked.length("lspace", .without);
            out.voffset = asked.length("voffset", .without);
            out.height = asked.length("height", .without);
            out.depth = asked.length("depth", .without);
        },
        .space => out.height = asked.length("height", .without),
        .fraction => out.line_thickness = asked.length("linethickness", .with_percentages),
        // (3.4.2: "If these attributes are absent or invalid, they are treated as equal to false.")
        .under => out.accent_under = asked.said("accentunder") == .yes,
        .over => out.accent = asked.said("accent") == .yes,
        .under_over => {
            out.accent_under = asked.said("accentunder") == .yes;
            out.accent = asked.said("accent") == .yes;
        },
        else => {},
    }
    return true;
}

/// The attributes of a formula's element that no property has.
const MathAttributes = struct {
    element: *Instance,

    fn value(self: MathAttributes, name_of_it: []const u8) ?[]const u8 {
        return a11y.attribute(self.element, name_of_it);
    }

    /// MathML Core 2.1.2, a "boolean": "an ASCII case-insensitive match to true or false".
    fn said(self: MathAttributes, name_of_it: []const u8) platform.LayoutMath.Said {
        const own = self.value(name_of_it) orelse return .unsaid;
        return if (std.ascii.eqlIgnoreCase(own, "true")) .yes else if (std.ascii.eqlIgnoreCase(own, "false")) .no else .unsaid;
    }

    fn form(self: MathAttributes) platform.LayoutMath.Form {
        const own = self.value("form") orelse return .unsaid;
        inline for (.{ .infix, .prefix, .postfix }) |one| if (std.ascii.eqlIgnoreCase(own, @tagName(one))) return one;
        return .unsaid;
    }

    /// A <length-percentage> in px, or that percentage. (TODO: a calculation is none here.)
    fn length(self: MathAttributes, name_of_it: []const u8, percentages: enum { with_percentages, without }) LayoutLength {
        const parsed = svg_values.parseLength(self.value(name_of_it) orelse return .{}) orelse return .{};
        switch (parsed.unit) {
            .percentage => return if (percentages == .with_percentages) .percentage(bounded(parsed.value)) else .{},
            // (A length without a unit is 0 or none: CSS Values 4 6.)
            .number => return if (parsed.value == 0) .fixed(0) else .{},
            else => return .fixed(bounded(svg_lengths.toUserUnits64(parsed, .{ .element = self.element }) * @import("zoom.zig").used(self.element))),
        }
    }
};

/// HTML 15.3.12: the `display` of a fieldset acts as `inline-block` where it is an inline one, and as `flow-root` else, a part of a table and a list item too, which has no
/// marker so; what is in it is in a flex or a grid container where it says so (the "anonymous fieldset content box").
fn asFieldset(out: *LayoutStyle) void {
    const display = &out.display;
    if (display.box == .none or display.box == .contents) return;
    if (display.box == .normal and (display.inner == .flex or display.inner == .grid) and !out.is_webkit_box) return;
    out.is_webkit_box = false;
    // (Nor does it cut off its lines, which are in a formatting context of that box's: WPT css-overflow/line-clamp/line-clamp-form-fieldset-001.tentative.html.)
    out.line_clamp = 0;
    const on_a_line = display.box == .normal and display.outer == .inline_;
    display.* = .{ .outer = if (on_a_line) .inline_ else .block, .inner = .flow_root, .was_inline = display.was_inline };
}

/// HTML 15.5.3, button layout: a button, or an input that is one (one of another kind draws itself, whatever its `display` has in it), whose `display` is none of a grid's, a flex container's, `none` and `contents` acts as an `inline-block` where it is an inline one, and as `flow-root` else. As a
/// table, a part of one or a ruby it would have none of that: any other display comes to the same without this.
fn asButton(out: *LayoutStyle) void {
    const display = &out.display;
    const on_a_line = display.box == .internal or display.outer == .inline_;
    display.* = .{ .outer = if (on_a_line) .inline_ else .block, .inner = .flow_root, .was_inline = display.was_inline };
}

fn isPartOfTable(display: platform.LayoutDisplay) bool {
    return display.box == .internal or display.box == .normal and (display.inner == .table or display.inner == .ruby);
}

/// `out`, the style of a foreignObject, as its box has it: a block, "implicitly absolutely-positioned for the purposes of CSS layout" (12.1), which holds and
/// stacks what is in it as a transformed one does. What the drawing does of it itself, its clip path and which side it shows, is the drawing's.
fn asForeign(out: *LayoutStyle) void {
    if (out.display.box != .none) out.display = .{ .outer = .block };
    out.position = .static;
    out.float = .none;
    out.holds = .any;
    out.stacks = true;
    out.transformed = true;
    out.preserves_3d = false;
    out.hides_back = false;
    out.clip_path = false;
    // (It is no size container.)
    out.size_container = false;
}

/// The contents of `element`, whose `content-visibility` says `auto`, are skipped from now on, or are there (dom.style.remembered_sizes `Relevance`). So is what counts
/// in them (dom.style.generated_text).
pub fn relevanceMoved(element: *Instance) void {
    if (element_style.existingOf(element)) |state| state.layout.own = true;
    if (bridge.getNodeBase(element)) |node| if (node.getNodeDocument()) |around| if (around.registeredInstance()) |document| generated_text.treeMoved(document, node);
    changed(element, .style);
}

/// `out`, of an element on which `content-visibility: hidden` has no effect
/// (content_visibility.applies): it skips nothing, and has no containment by that.
fn skipsNothing(out: *LayoutStyle) void {
    out.content_visibility_hidden = false;
    out.size_containment = .none;
    out.paint_containment = false;
    out.layout_containment = false;
}

/// What the lines beside the float `id` go around (LayoutSource.floatShape; CSS Shapes 1).
fn floatShape(context: ?*anyopaque, id: LayoutNode, boxes: *const platform.ClipBoxes, width: f64, lines: platform.ShapeLines, out: [*]platform.ShapeRow, capacity: u32) callconv(.c) u32 {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return 0;
    const held = (source.styleOfBox(id, resolved) catch {
        noteOutOfMemory(source);
        return 0;
    }) orelse return 0;
    defer held.release();
    const zoom = zoomOf(resolved, held.style);
    const of: float_shapes.Of = .{ .source = source, .node = resolved.node, .pseudo = if (resolved.pseudo == .none) null else pseudoName(resolved.pseudo) };
    const count = (if (zoom == 1) float_shapes.rowsOf(&of, source.allocator, held.style, boxes, width, lines, out[0..capacity]) else zoomedRows(&of, held.style, boxes, width, lines, zoom, out[0..capacity])) catch {
        noteOutOfMemory(source);
        return 0;
    };
    return @intCast(count orelse 0);
}

/// What the letters of `shown` cover in `look`, as they are painted (LayoutSource.lettersInk): a canvas is told the same of them.
fn lettersInk(context: ?*anyopaque, look: *const LayoutStyle, shown: platform.Str, out: *platform.Rect) callconv(.c) bool {
    const source = sourceOf(context);
    const browser = source.browser orelse return false;
    out.* = (canvas_drawing.inkOf(source.allocator, browser, look, shown.slice()) catch {
        noteOutOfMemory(source);
        return false;
    }) orelse return false;
    return true;
}

/// The rows of a shape in the px of the page, each from that of its own which it is in.
fn zoomedRows(of: *const float_shapes.Of, style_values: *const ComputedStyle, boxes: *const platform.ClipBoxes, width: f64, lines: platform.ShapeLines, zoom: f64, out: []platform.ShapeRow) std.mem.Allocator.Error!?usize {
    const allocator = of.source.allocator;
    const own = try allocator.alloc(platform.ShapeRow, @as(usize, @intFromFloat(@min(1e6, @ceil(@as(f64, @floatFromInt(out.len)) / zoom)))) + 1);
    defer allocator.free(own);
    const count = try float_shapes.rowsOf(of, allocator, style_values, &unzoomedBoxes(boxes, zoom), width / zoom, lines, own) orelse return null;
    var made: usize = 0;
    while (made < out.len) : (made += 1) {
        const at: usize = @intFromFloat(@as(f64, @floatFromInt(made)) / zoom);
        if (at >= @min(count, own.len)) break;
        out[made] = .{ .left = own[at].left * @as(f32, @floatCast(zoom)), .right = own[at].right * @as(f32, @floatCast(zoom)) };
    }
    return made;
}

/// What the clip path of `id`'s box has at a point (LayoutSource.clipPathAt; CSS Masking 1 5).
fn clipPathAt(context: ?*anyopaque, id: LayoutNode, boxes: *const platform.ClipBoxes, x: f64, y: f64) callconv(.c) platform.ClipPathAt {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return .shown;
    return clipPathOf(source, id, resolved, boxes, .{ .x = x, .y = y }) catch {
        noteOutOfMemory(source);
        return .shown;
    };
}

fn clipPathOf(source: *Source, id: LayoutNode, resolved: Resolved, given: *const platform.ClipBoxes, at: canvas_path.Point) std.mem.Allocator.Error!platform.ClipPathAt {
    const held = (try source.styleOfBox(id, resolved)) orelse return .shown;
    defer held.release();
    const value = held.style.get(.clip_path);
    if (value == .keyword) return .shown;
    const zoom = zoomOf(resolved, held.style);
    if (zoom != 1) return clipPathIn(source, resolved, value, &unzoomedBoxes(given, zoom), .{ .x = at.x / zoom, .y = at.y / zoom });
    return clipPathIn(source, resolved, value, given, at);
}

fn unzoomedBoxes(boxes: *const platform.ClipBoxes, zoom: f64) platform.ClipBoxes {
    const by = 1 / zoom;
    return .{ .width = boxes.width * by, .height = boxes.height * by, .margin = scaledRect(boxes.margin, by), .padding = scaledRect(boxes.padding, by), .content = scaledRect(boxes.content, by) };
}

fn clipPathIn(source: *Source, resolved: Resolved, value: Value, boxes: *const platform.ClipBoxes, point: canvas_path.Point) std.mem.Allocator.Error!platform.ClipPathAt {
    const is_shown = shown: {
        if (value != .shape) {
            const node = bridge.getNodeBase(resolved.node) orelse return .shown;
            break :shown try svg_geometry.clipPathHas(source.allocator, node, value, .{ .width = boxes.width, .height = boxes.height }, point);
        }
        const shape = value.shape;
        // Of a CSS box "the used value for fill-box is content-box and for stroke-box and view-box is border-box" (5.1).
        const Edge = platform.ClipPathAt;
        const edge: Edge, const box: platform.Rect = switch (shape.box orelse .border_box) {
            .border_box, .stroke_box, .view_box => .{ .border_box, .{ .width = boxes.width, .height = boxes.height } },
            .padding_box => .{ .padding_box, boxes.padding },
            .content_box, .fill_box => .{ .content_box, boxes.content },
            .margin_box => .{ .margin_box, boxes.margin },
        };
        if (shape.data == .box) return edge;
        var path: canvas_path.Path = .{};
        defer path.deinit(source.allocator);
        const rule = try clip_shapes.outline(source.allocator, shape, .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height }, &path);
        break :shown try svg_geometry.outlineLeaves(source.allocator, path.commands.items, rule, point);
    };
    return if (is_shown) .shown else .cut_off;
}

/// A number for what `style` would answer for the element `id` names, the
/// same one as another element's of the pass whose style has the same values
/// (protocol 6.9 LayoutSource.styleNumber; GitHub #847): a list whose rows are
/// hidden, shown or resized has its many rows' style copied out, hashed and
/// compared once. The engines have the second box take the first one's style
/// object, which its element shares: Blink's and Gecko's ComputedStyle, and
/// WebKit's RenderStyle, are the boxes' styles. 0 where there is no style, no
/// pass that would keep the first one, or no memory to: `style` says which.
fn styleNumber(context: ?*anyopaque, id: LayoutNode) callconv(.c) u32 {
    const source = sourceOf(context);
    const pass = source.openPass() orelse return 0;
    const resolved = source.resolveRead(id) orelse return 0;
    if (resolved.pseudo != .none) return 0;
    const element = resolved.node;
    const held = (source.heldStyleOf(id, element) catch return 0) orelse return 0;
    defer held.release();
    const now = source.stateOf(id, element, held.style);
    // A filter of the document element holds nothing, and that of any other one what is in it (`Effects.of`).
    if ((Effects.isFiltered(held.style) or held.style.keyword(.overlay) == .auto) and isDocumentElement(element)) return 0;
    // (Nor has one that is laid out by more than its style: `OwnBox`, `hasNoContents`, `skipsNothing`, `containAtomic`, `rememberedSize`, `noteSnapped`.)
    // (How large the lengths of a zoomed one are, what it is in says too: `zoomOf`.)
    if (held.style.flags.zoomed or saysLogical(held.style) or isEmphasizedByLanguage(held.style) or OwnBox.of(element).isAnother(element, held.style) or held.style.display().box == .contents or containmentAsksWhose(held.style) or source.isAskedForSize(id, held.style) or source.isSnapped(id, held.style)) return 0;
    // (Nor what element it is, which some that have a picture as their `content` show it by.)
    if (generated_pictures.alone(held.style) != null and !generated_pictures.isTakenBy(element)) return 0;
    // (Nor which rules are for its first letter.)
    if (element_style.existingOf(element)) |state| if (state.cached) |*cached| if (cached.generated.ofText()) return 0;
    if (source.holdsSize(held.style) and !source.isContainer(element, held.style)) return 0;
    const entry = pass.numbered.getOrPutAdapted(source.allocator, NumberedStyle.Asked{ .style = held.style, .state = now }, NumberedStyle.Adapted{}) catch return 0;
    if (!entry.found_existing) {
        entry.key_ptr.* = .{ .held = held_style.hold(element.ctx, held.style), .state = now };
    }
    // The layout has it by its number (`styleChanged`), and so it has a style state (as in `style`).
    const state = element_style.existingOf(element);
    if (builtin.mode == .debug) invariant.assert(state != null, @src());
    if (state) |s| s.layout.answered(now.bits());
    return @intCast(entry.index + 1);
}

/// Whether any value a layout reads of `id` may differ from what `style`
/// last answered for it (protocol 6.9 LayoutSource.styleChanged; GitHub
/// #637): its style, which of its pseudo-elements have boxes, theirs and
/// their generated text. The style engine records it where a style is
/// resolved, comparing the values the layout reads (`layoutValuesDiffer`;
/// ElementStyle.layout) - the decision Blink's LayoutObject::SetStyle makes
/// with ComputedStyle::VisualInvalidationDiff, Gecko's RestyleManager with
/// ComputedStyle::CalcStyleDifference and WebKit's RenderElement::setStyle
/// with Style::difference, once, when the style is computed. Its style and
/// its pseudo-elements' that were resolved before are brought up to date
/// first (resolving what is stale, as a read would); HTML's state that
/// `style` adds (`elementState`) is compared with what was answered. Every
/// unknown answers yes: no style state, no style, a state the engine made
/// or dropped since.
fn styleChanged(context: ?*anyopaque, id: LayoutNode) callconv(.c) bool {
    const source = sourceOf(context);
    const resolved = source.resolveRead(id) orelse return true;
    const element = resolved.node;
    // Most elements have no pseudo-element: what is asked of their own style
    // reads no other, and needs no hold on it.
    if (resolved.pseudo == .none) if (element_style.existingOf(element)) |state| if (state.pseudo.items.len == 0) if (source.passReader()) |reader| {
        const computed = (reader.walkStyle(element) catch return true) orelse return true;
        if (!source.holdsSize(computed)) {
            if (!mayDiffer(state, computed) and elementState(source, element, computed).bits() == state.layout.state) return false;
            // Its values are asked for next, of the same read.
            source.keep(id, element, computed);
            return true;
        }
    };
    const held = (source.heldStyleOf(id, element) catch return true) orelse return true;
    defer held.release();
    const state = element_style.existingOf(element) orelse return true;
    switch (resolved.pseudo) {
        .none => {
            if (source.isContainer(element, held.style)) {
                // Its pseudo-elements are in it: which it has, and as what, is read
                // when the layout knows how large it is.
                if (state.pseudo.items.len != 0 or (state.cached orelse return true).generated != element_style.Generated{}) changed(element, .inherited);
                return state.layout.own or source.stateOf(id, element, held.style).bits() != state.layout.state;
            }
            inline for (.{ "before", "after", "marker", "backdrop", "checkmark", "picker-icon", "-internal-legend" }) |pseudo_name| if (state.pseudoCached(pseudo_name) != null) {
                const pseudo = (source.readStyleOf(element, pseudo_name) catch return true) orelse return true;
                defer pseudo.release();
            };
            // And that of a file's control how large its button is.
            if (state.pseudoCached("file-selector-button") != null and isFile(element)) {
                const button = (source.readStyleOf(element, "file-selector-button") catch return true) orelse return true;
                defer button.release();
                if (state.layout.own) return true;
            }
            // (Its layout asks of ::details-content where it asks of the element.)
            if (resolved.nodeBase()) |base| if (hasContentStyle(element, base)) return true;
            // (And of a ::picker(select) that is shown.)
            if (source.stateOf(id, element, held.style).picker_open) return true;
            return mayDiffer(state, held.style) or source.stateOf(id, element, held.style).bits() != state.layout.state;
        },
        else => {
            const pseudo_name = (source.nameOf(resolved) catch return true).?;
            if (state.pseudoCached(pseudo_name) == null) return true;
            const pseudo_held = (source.readStyleOf(element, pseudo_name) catch return true) orelse return true;
            defer pseudo_held.release();
            return state.layout.pseudoChanged(pseudo_name);
        },
    }
}

/// Whether the resolutions of an element's style, `computed`, and of its
/// pseudo-elements' noted a value that a layout has not been answered.
pub fn mayDiffer(state: *const element_style.ElementStyle, computed: *const ComputedStyle) bool {
    // The mark of a pseudo-element that no rule makes a box says nothing: a
    // field's stay as they were made, because its box has no children that a
    // layout would ask for. (One that a rule made until now is `own`.)
    const marks = state.layout;
    const may = (state.cached orelse return true).generated;
    return marks.own or marks.before and may.before or marks.after and may.after or may.ofText() or
        marks.marker and (may.marker or computed.display().list_item);
}

/// What an element's box takes from HTML's state rather than its style
/// (`elementState`).
const ElementState = packed struct(u47) {
    line_if_empty: bool = false,
    base_select: bool = false,
    picker_open: bool = false,
    /// The element's name says it, so `bits` has it not: one element's is no
    /// change. Another's is another style (`NumberedStyle`).
    details: bool = false,
    details_open: bool = false,
    /// (`styleChanged` answers yes wherever it is so.)
    details_own: bool = false,
    /// Not in `bits` either: a language that moves says so (`languageMoved`).
    line_break_ideographic: bool = false,
    /// Of a text field, whose letters have no box that the layout asks it of (`hanOfText`).
    han: platform.LayoutHan = .unsaid,
    /// The language by which a font of the page's own has other letters for the text (layout_fonts.zig `fill`): two elements of one style have two styles for a layout where it is another.
    language: u32 = 0,

    fn bits(self: ElementState) element_style.ElementStyle.LayoutRead.State {
        return .{ .line_if_empty = self.line_if_empty, .base_select = self.base_select, .picker_open = self.picker_open, .details_open = self.details_open };
    }
};

/// What an element's box takes from HTML's state rather than its style: an
/// editing host's line (`lineIfEmpty`); a customizable select (appearance:
/// base-select) lays out its children, its picker's while it matches :open and
/// until the picker has faded out;
/// what a details element shows beside its first summary while it is open; and
/// for the two values of line-break that go by it, the language of its text.
fn elementState(source: *Source, element: *runtime.Instance, computed: *const ComputedStyle) ElementState {
    const node = bridge.getNodeBase(element) orelse return .{};
    const data = element_data.ofNode(node) orelse return .{};
    var out: ElementState = .{ .line_if_empty = lineIfEmpty(source, element, node, data) };
    if (std.mem.eql(u8, data.localName(), "select") and ((Read{ .style = computed }).keyword(.appearance) == .base_select or selector_matching.isPopupOfMany(data))) {
        out.base_select = (Read{ .style = computed }).keyword(.appearance) == .base_select;
        out.picker_open = html_pseudo_classes.matches(element, .open) or style_engine.pickerLeaves(element);
    } else if (details_contents.isDetails(node)) {
        out.details = true;
        out.details_own = hasContentStyle(element, node);
        // (With a style of its own that says whether it is shown.)
        out.details_open = out.details_own or details_contents.isShown(node);
    }
    out.line_break_ideographic = breaksByLanguage(computed) and isIdeographic(node);
    if (isTextControl(data)) out.han = .of(laidOutLanguage(node));
    if (languageFontsOf(source, node)) |set| out.language = set.languageTag(computed, laidOutLanguage(node));
    return out;
}

/// The fonts that the document of `node` declares, where one of them has other letters for some language. (A pass asks for each element of its document, and that there are some it may hear as it reads the first
/// styles.)
fn languageFontsOf(source: *Source, node: *NodeBase) ?*@import("style/font_loading.zig").Set {
    const pass = source.openPass();
    const set = (if (pass) |own| own.fonts else null) orelse found: {
        const set = (if (if (pass) |own| own.styles else null) |styles| layout_fonts.ofStyles(styles) else layout_fonts.setOf(node)) orelse return null;
        if (pass) |own| own.fonts = set;
        break :found set;
    };
    return if (set.knowsLanguages()) set else null;
}

/// Whether `node` is a details element whose ::details-content a rule of the page is for: the box of its contents has that style (`LayoutStyle.details_own`).
fn hasContentStyle(element: *Instance, node: *const NodeBase) bool {
    if (!details_contents.isDetails(node)) return false;
    const state = element_style.existingOf(element) orelse return false;
    return (state.cached orelse return false).generated.details_content;
}

/// Whether `node` is a select whose options are shown in a picker that the page draws (`LayoutStyle.picker_open`).
fn hasPicker(source: *Source, id: LayoutNode, element: *Instance, node: *const NodeBase) bool {
    const data = element_data.ofNode(node) orelse return false;
    if (!data.name.is(.html, "select")) return false;
    const held = (source.heldStyleOf(id, element) catch {
        noteOutOfMemory(source);
        return false;
    }) orelse return false;
    defer held.release();
    return source.stateOf(id, element, held.style).picker_open;
}

/// Whether which letters a text of this style shows goes by its language (CSS Text 4 2.1.1).
fn showsByLanguage(computed: *const ComputedStyle) bool {
    return (Read{ .style = computed }).textTransform().case != .none;
}

/// Whether where a line of the text of this style ends goes by its language (CSS Text 3 5.2).
fn breaksByLanguage(computed: *const ComputedStyle) bool {
    return switch ((Read{ .style = computed }).keyword(.line_break)) {
        .normal, .loose => true,
        else => false,
    };
}

/// The baseline that a keyword of `alignment-baseline` or `dominant-baseline` names.
fn baselineOf(keyword: css.style_values.Keyword) platform.LayoutBaseline {
    return switch (keyword) {
        .alphabetic => .alphabetic,
        .ideographic => .ideographic,
        .middle => .middle,
        .central => .central,
        .mathematical => .mathematical,
        .hanging => .hanging,
        .text_top, .text_before_edge => .text_top,
        .text_bottom, .text_after_edge => .text_bottom,
        ._webkit_baseline_middle => .box_middle,
        else => .auto,
    };
}

/// Whether the text of the element `node` is in a language that is written in Chinese or Japanese.
fn isIdeographic(node: *NodeBase) bool {
    return writtenInIdeographs(laidOutLanguage(node));
}

/// The language of the text of the element `node`, which its layout goes by. The document hears of a language that moves from now on. (Without memory
/// for that note it does not.)
fn laidOutLanguage(node: *NodeBase) []const u8 {
    if (documentOf(node)) |document| if (style_hooks.engineOf(document)) |engine| if (engine.ensureRare()) |rare| {
        rare.language_laid_out = true;
    } else |_| {};
    return selector_matching.languageOf(node);
}

/// CSS Text Decoration 4 3.4 `text-emphasis-position`: whether the marks are under the letters. `auto`: where the text of `node` is Chinese (null: nobody asks).
pub fn emphasisIsUnder(computed: *const ComputedStyle, node: ?*NodeBase) bool {
    const place = (Read{ .style = computed }).get(.text_emphasis_position);
    // "In vertical typographic modes [...] left: to the left of the text", and to the right where nothing is said; "over" and "under" are of horizontal ones.
    const mode = computed.keyword(.writing_mode);
    const is_upright = mode != .horizontal_tb;
    const under: css.style_values.Keyword = if (!is_upright) .under else if (mode == .sideways_lr) .right else .left;
    if (place == .decoration_keywords) {
        for (place.decoration_keywords.items[0..place.decoration_keywords.count]) |keyword| if (keyword == under) return true;
        return false;
    }
    if (place != .keyword) return false;
    if (place.keyword != .auto) return place.keyword == under;
    if (is_upright) return false;
    var parts = std.mem.splitScalar(u8, laidOutLanguage(node orelse return false), '-');
    return isOneOf(parts.first(), &.{ "zh", "yue", "wuu", "cmn", "hak", "nan", "gan", "hsn", "lzh" });
}

/// CSS Text Decoration 4 3.1: `filled` where nothing is said of that, and a `circle` where no shape is (in a horizontal text). Of a string its first character.
pub fn emphasisMark(value: css.style_values.Value) u21 {
    var is_open = false;
    var shape: css.style_values.Keyword = .circle;
    switch (value) {
        .text => |own| {
            // utf-8: a token of a style sheet
            var letters = std.unicode.Utf8View.initUnchecked(std.mem.trim(u8, own.bytes, "\"")).iterator();
            return letters.nextCodepoint() orelse 0;
        },
        .keyword => |keyword| if (keyword == .none) return 0 else if (keyword == .open) {
            is_open = true;
        } else if (keyword != .filled) {
            shape = keyword;
        },
        .decoration_keywords => |all| for (all.items[0..all.count]) |keyword| switch (keyword) {
            .open => is_open = true,
            .filled => {},
            else => shape = keyword,
        },
        else => return 0,
    }
    const marks: [2]u21 = switch (shape) {
        .dot => .{ 0x2022, 0x25E6 },
        .double_circle => .{ 0x25C9, 0x25CE },
        .triangle => .{ 0x25B2, 0x25B3 },
        .sesame => .{ 0xFE45, 0xFE46 },
        else => .{ 0x25CF, 0x25CB },
    };
    return marks[@intFromBool(is_open)];
}

fn documentOf(node: *NodeBase) ?*Instance {
    return (node.getNodeDocument() orelse return null).registeredInstance();
}

/// The language of `root`, an element or the Document, and of what is in it and says none of its own is another one: each text whose
/// `line-break` or `text-transform` goes by its language, or that may have a font with rules of their own for one (font_languages.zig), is told to the layout, and every one once the end of a source line did
/// (`isTextIdeographic`). Asked only where one was laid out (`StyleEngine.Rare.language_laid_out`).
pub fn languageMoved(document_base: *NodeBase, root: *NodeBase) void {
    const all = if (document_base.registeredInstance()) |document| if (style_hooks.engineOf(document)) |engine| if (engine.rare) |rare| rare.line_ends_by_language else false else false else false;
    const by_fonts = if (layout_fonts.setOf(document_base)) |set| set.knowsLanguages() else false;
    var walk = @import("tree_helpers.zig").ShadowIncludingWalk.init(root);
    while (walk.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        const state = element_style.existingOfNode(node) orelse continue;
        const cached = state.cached orelse continue;
        var breaks = by_fonts or breaksByLanguage(cached.style) or (if (element_data.ofNode(node)) |data| isTextControl(data) else false) or cached.generated.first_letter;
        var shows = all or showsByLanguage(cached.style);
        for (state.pseudo.items) |*p| {
            breaks = breaks or breaksByLanguage(p.cached.style);
            shows = shows or showsByLanguage(p.cached.style);
        }
        if (!breaks and !shows) continue;
        const element = node.registeredInstance() orelse continue;
        if (breaks) {
            state.layout.own = true;
            for (state.pseudo.items) |*p| state.layout.markPseudo(p.name);
            changedIn(document_base, element, .style);
        }
        // No value of a style says it: the texts in it are read again, and the label of a control.
        if (shows) {
            changedIn(document_base, element, .tree);
            changedIn(document_base, element, .attribute);
        }
    }
}

/// CSS Text 3 Appendix F: whether a language is written in Chinese or Japanese, by the script that its tag names or else by the most common one of
/// the language.
fn writtenInIdeographs(tag: []const u8) bool {
    var parts = std.mem.splitScalar(u8, tag, '-');
    const language = parts.first();
    // (A tag has one script subtag, of four letters, before its region: BCP 47 2.2.3. "x" begins what is private.)
    if (language.len == 1) return false;
    while (parts.next()) |part| {
        if (part.len == 1) break;
        if (part.len != 4 or !std.ascii.isAlphabetic(part[0])) continue;
        return isOneOf(part, &.{ "hant", "hans", "hani", "hanb", "bopo", "jpan", "hira", "kana", "hrkt" });
    }
    return isOneOf(language, &.{ "zh", "ja", "yue", "wuu", "cmn", "hak", "nan", "gan", "hsn", "lzh" });
}

fn isOneOf(tag: []const u8, some: []const []const u8) bool {
    for (some) |one| if (std.ascii.eqlIgnoreCase(tag, one)) return true;
    return false;
}

test "a language is written in Chinese or Japanese by its script, or by its own" {
    for ([_][]const u8{ "ja", "JA-jp", "zh", "zh-Hant-TW", "yue-HK", "ko-Hani", "en-Jpan" }) |tag| try std.testing.expect(writtenInIdeographs(tag));
    for ([_][]const u8{ "", "en", "de-CH", "ko", "ja-Latn", "zh-Latn-CN-pinyin", "x-hani", "jam" }) |tag| try std.testing.expect(!writtenInIdeographs(tag));
}

/// Whether `element`'s box keeps a line when it has none: an empty editing
/// host keeps the strut's (Blink's LayoutBlock::HasLineIfEmpty, asked of
/// the root editable element; Gecko and WebKit give an empty editable block
/// a line too, for the caret). HTML 6.8.4: "An editing host is either an
/// HTML element with its contenteditable attribute in the true state or
/// plaintext-only state, or a child HTML element of a Document whose design
/// mode enabled is true" - here, as the engines ask it, the root of an
/// editable region: an element that matches :read-write (HTML's
/// isContentEditable, or a text control's own rule) whose parent element does
/// not. The parent is the node tree's, wherever a slot shows the element: a
/// child of an editable shadow host is editable by it (HTML 6.8.1), and no
/// root. Blink (IsRootEditableElement) and WebKit (isRootEditableElement) ask
/// parentNode(), Gecko (nsBlockFrame's ShouldHaveLineIfEmpty) the editing
/// host; Chrome 160 and Firefox 162 give such a child no line.
///
/// Without the ancestor walk where the answer is no ([ruling relay1-b]): an
/// element with no contenteditable attribute is an editing host only as a
/// child of a Document in design mode; otherwise it is editable only through
/// its parent element (HTML 6.8.1: the attribute missing is the inherit
/// state), so the two :read-write answers are one and it is no root. A child of
/// a shadow root has none: it is editable by its own attribute alone
/// (`editingRoot`). A child of a text control (input and textarea have a
/// :read-write rule of their own), and one of a Document, takes the full test.
/// Debug builds take it anyway where the shortcut answered, and panic if the
/// two differ. Every element whose style a layout reads is asked, so the
/// shortcut reads its node and its parent's, no hook and no string but the two
/// local names (GitHub #847).
fn lineIfEmpty(source: *Source, element: *runtime.Instance, node: *NodeBase, data: element_data.View) bool {
    // Its box is a field's, with the lines that its value has.
    if (data.name.namespace == .html and isTextControl(data)) return false;
    if (cannotBeEditingRoot(node, data)) {
        if (builtin.mode == .debug and editingRoot(element)) std.debug.panic("layout_source: an element with no contenteditable attribute is the root of an editable region", .{});
        return false;
    }
    source.read_write_tests += 1;
    return editingRoot(element);
}

/// The shortcut's conditions (`lineIfEmpty`) of the element `node`, whose data is `data`. `pub` for the same test.
pub fn cannotBeEditingRoot(node: *const NodeBase, data: element_data.View) bool {
    const attributes: element_data.Attributes = if (data.data.attrs) |list| .{ .list = list } else .none;
    if (attributes.mayHaveNamed(node, &editable_attribute)) return false;
    if (isTextControl(data)) return false;
    const above = node.parent_node orelse return false;
    if (above.node_type != NodeBase.ELEMENT_NODE) return retarget.isShadowRoot(above);
    // Its parent is an element of the same Browser.
    return !isTextControl(element_data.NodeReader.in(data.scope).viewOf(above));
}

const editable_attribute: attribute_names.NameSet = .of(&.{"contenteditable"});

fn isTextControl(data: element_data.View) bool {
    const local = data.localName();
    return std.mem.eql(u8, local, "input") or std.mem.eql(u8, local, "textarea");
}

/// The full test: `element` matches :read-write and its parent element does
/// not. A child of a shadow root has no parent element: Chrome 160 and Firefox
/// 162 make nothing in a shadow tree editable for its host's sake, and give an
/// editable element there a line of its own under an editable host as well
/// (GitHub #1261).
fn editingRoot(element: *runtime.Instance) bool {
    if (!html_pseudo_classes.matches(element, .read_write)) return false;
    const above = (bridge.getNodeBase(element) orelse return true).parent_node orelse return true;
    if (retarget.isShadowRoot(above)) return true;
    return !html_pseudo_classes.matches(a11y.instance(above) orelse return true, .read_write);
}

/// An image's natural size, where it is usable; none otherwise. No picture is
/// decoded for it (GitHub #1175: the first layout of a page decoded all of its
/// pictures, on the thread that runs script).
fn naturalSize(context: ?*anyopaque, id: LayoutNode) callconv(.c) platform.NaturalSize {
    const resolved = sourceOf(context).resolveRead(id) orelse return .{};
    if (resolved.pseudo == .transition_part) return transitionImage(resolved) orelse .{};
    var size = shown: {
        if (resolved.pseudo == .none) if (sourceOf(context).heldStyleOf(id, resolved.node) catch null) |held| {
            defer held.release();
            break :shown partSeen(resolved.node, held.style, (contentPicture(id, resolved.node, held.style) catch null) orelse naturalSizeOf(resolved));
        };
        break :shown naturalSizeOf(resolved);
    };
    const zoom = if (resolved.pseudo == .none) @import("zoom.zig").used(resolved.node) else 1;
    if (zoom != 1 and !size.has_width) size = sizeOfCanvas(resolved.node) orelse size;
    size.width *= @floatCast(zoom);
    size.height *= @floatCast(zoom);
    return size;
}

/// How large the old or the new image of a captured element is by itself: its border box, as it was noted (CSS View Transitions 1 7.7). Null for what is no image.
fn transitionImage(resolved: Resolved) ?platform.NaturalSize {
    if (resolved.part.part != .old and resolved.part.part != .new) return null;
    const box = (resolved.part.captured(resolved.node) orelse return null).imageBox(resolved.part.part);
    return .{ .has_width = true, .has_height = true, .width = box.width, .height = box.height, .ratio = ratioOf(box.width, box.height) };
}

/// Another number for another value, and not 0.
fn numberOf(allocator: std.mem.Allocator, comptime longhand: Longhand, value: css.style_values.Value) std.mem.Allocator.Error!u32 {
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(allocator);
    try css.properties.serializeValue(longhand, value, &said, allocator);
    return @truncate(std.hash.Wyhash.hash(0, said.items) | 1);
}

/// How large the bitmap of a canvas is, which is left to its attributes where nothing makes another size of that; null for any other element.
fn sizeOfCanvas(element: *Instance) ?platform.NaturalSize {
    if (!(element_data.of(element) orelse return null).name.is(.html, "canvas")) return null;
    return switch (image_sources.canvasUsability(element)) {
        .good => |bitmap| .{ .has_width = true, .has_height = true, .width = @floatFromInt(bitmap.width), .height = @floatFromInt(bitmap.height) },
        else => null,
    };
}

/// CSS Images 5 3.1, `object-view-box`: "For all purposes, the element is now treated as having natural sizes equal to the view box's width and height", if it has both of its own.
fn partSeen(element: *Instance, computed: *const ComputedStyle, size: platform.NaturalSize) platform.NaturalSize {
    comptime checkRead(.object_view_box);
    if (computed.get(.object_view_box) != .shape) return size;
    var whole = size;
    if (!whole.has_width) whole = sizeOfCanvas(element) orelse return size;
    if (!whole.has_width or !whole.has_height) return size;
    const part = viewOf(element, computed, whole.width, whole.height) orelse return size;
    return .{ .has_width = true, .has_height = true, .width = part.width, .height = part.height, .ratio = ratioOf(part.width, part.height) };
}

/// Which part of its picture, which is so large, `element` shows by its style `computed`; null for all of it. (The drawing of an `<svg>` in the page has its `viewBox` for that.)
pub fn viewOf(element: *Instance, computed: *const ComputedStyle, width: f64, height: f64) ?clip_shapes.Box {
    const value = computed.get(.object_view_box);
    if (value != .shape) return null;
    if (element_data.of(element)) |data| if (data.name.is(.svg, "svg")) return null;
    const part = clip_shapes.partOf(element.ctx.allocator, value.shape, width, height) orelse return null;
    return if (part.width > 0 and part.height > 0) part else null;
}

fn naturalSizeOf(resolved: Resolved) platform.NaturalSize {
    if (resolved.pseudo != .none) return .{};
    noteAttributesRead(resolved);
    const data = element_data.of(resolved.node) orelse return .{};
    // HTML 15.4.1: "An object element that represents an image [...] is expected to be treated as a replaced element", and so is an embed.
    if (data.name.is(.html, "object")) {
        if (embedded_rendering.representsNestedContent(resolved.node)) return .{ .nested_content = true };
        return image_sources.Picture.of(image_sources.embeddedPicture(resolved.node, .object) orelse return embeddedDrawing(resolved.node)).natural();
    }
    if (data.name.is(.html, "embed")) return image_sources.Picture.of(image_sources.embeddedPicture(resolved.node, .embed) orelse return embeddedDrawing(resolved.node)).natural();
    // HTML 15.5.12: an image button whose image is there "is expected to be
    // treated as a replaced element", with that image's natural dimensions.
    if (std.mem.eql(u8, data.localName(), "input")) {
        return (image_sources.buttonPictureSize(resolved.node) orelse return standsFor(image_sources.buttonInstead(resolved.node))).natural();
    }
    if (data.name.is(.svg, "svg")) return drawingsSize(resolved.node);
    // Of a canvas its attributes say it, but for one that an OffscreenCanvas draws for.
    if (data.name.is(.html, "canvas")) {
        const width, const height = image_sources.canvasShownSize(resolved.node) orelse return .{};
        return .{ .has_width = true, .has_height = true, .width = @floatFromInt(width), .height = @floatFromInt(height) };
    }
    // HTML 4.8.8: "The natural width of a video element's playback area is the natural width of the poster frame, if that is available and
    // the element currently represents its poster frame; otherwise, it is the natural width of the video resource, if that is available;
    // otherwise the natural width is missing." (Chrome and Safari take the video's as soon as it is known, under its poster too, and the page
    // moves before anything is played.)
    if (std.mem.eql(u8, data.localName(), "video")) {
        const video = media_elements.videoSize(resolved.node);
        const has_video = video.width != 0 and video.height != 0;
        if (!has_video or video.under_poster) if (image_sources.posterSize(resolved.node)) |poster| return poster.natural();
        return if (has_video) .{ .has_width = true, .has_height = true, .width = @floatFromInt(video.width), .height = @floatFromInt(video.height) } else .{};
    }
    if (!std.mem.eql(u8, data.localName(), "img")) return .{};
    return (image_sources.imageSize(resolved.node) orelse return standsFor(image_sources.imageInstead(resolved.node))).natural();
}

/// What is said of the size of a picture that is not there. The sign for it is 16 by 16 px, as in Chrome and as the standard suggests, and square
/// only where the picture's `width` and `height`, or its style, say no other ratio: Chrome 160, and Firefox 162's nsImageFrame::
/// ComputeIntrinsicRatioForImage.
fn standsFor(instead: image_sources.Instead) platform.NaturalSize {
    return switch (instead) {
        .nothing => .{},
        .sign => .{ .has_width = true, .has_height = true, .width = 16, .height = 16, .stands_in = true },
        .text => .{ .nested_content = true },
    };
}

/// Whether `element`, an img or an image button, shows its text in the place of its picture (HTML 15.4.2; GitHub #1505).
pub fn showsItsText(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    if (data.name.is(.html, "img")) return image_sources.imageSize(element) == null and image_sources.imageInstead(element) == .text;
    if (data.name.is(.html, "input")) return image_sources.buttonPictureSize(element) == null and image_sources.buttonInstead(element) == .text;
    return false;
}

/// The style of such an element, "a non-replaced phrasing element whose content is the text": on a line it is as large as that, whatever
/// width and height it is given (CSS 2 10.2 and 10.5: they do not apply to it), and has no ratio. In quirks mode one that has both of them
/// is a box of that size.
fn asItsText(element: *Instance, out: *LayoutStyle) void {
    // (The sheet has the text of a field in the middle of it, `unsafe center`, and so that of an image button too, which computes `normal` in Chrome and
    // Firefox: it stands at the top, unless the page says otherwise.)
    if (out.align_content.position == .center and out.align_content.unsafe) out.align_content = .{};
    const display = out.display;
    if (display.box != .normal or display.outer != .inline_ or display.inner != .flow) return;
    if (out.width.kind != .auto and out.height.kind != .auto) if (bridge.getNodeBase(element)) |node| if (node.documentBase()) |document| {
        if (document_internals.getMode(document.instance()) == .quirks) return;
    };
    out.width = .{};
    out.height = .{};
    out.aspect_ratio = 0;
}

/// Whether `svg` is the root of a drawing that an object or an embed element shows.
fn isEmbeddedRoot(svg: *NodeBase) bool {
    const document = svg.parent_node orelse return false;
    if (document.node_type != NodeBase.DOCUMENT_NODE) return false;
    const container = containerOf(document.registeredInstance() orelse return false) orelse return false;
    const data = element_data.of(container) orelse return false;
    return data.name.is(.html, "object") or data.name.is(.html, "embed");
}

/// The style of such a root: it is as large as its place, whatever it says of its size, which is the natural one of the object that shows it (SVG 2 8.6, "the width and height of the embedding";
/// Chrome 160, Firefox 162 and Safari 27.3: outer-svg-resize-001o.html).
fn asEmbedded(out: *LayoutStyle) void {
    out.width = .percentage(100);
    out.height = .percentage(100);
    out.min_width = .{};
    out.min_height = .{};
    out.max_width = .{ .kind = .none };
    out.max_height = .{ .kind = .none };
}

/// What says how large the drawing `svg` is, if it is a document's root, has changed: an object or an embed element that shows it may have another size now.
pub fn drawingsSizeChanged(svg: *Instance) void {
    const node = bridge.getNodeBase(svg) orelse return;
    if (!isEmbeddedRoot(node)) return;
    changed(containerOf(node.parent_node.?.instance()).?, .attribute);
}

/// The size of the document that an object or an embed element shows, which one of HTML has not: that of a drawing is what its root says (SVG 2 8.6). An iframe has none of any (HTML 4.8.5; Chrome 160,
/// Firefox 162 and Safari 27.3).
fn embeddedDrawing(container: *Instance) platform.NaturalSize {
    const navigables = browser_state.navigablesOf(container.ctx) orelse return .{};
    for (navigables.contexts()) |context| {
        if (context.orphaned) continue;
        if (@as(*Instance, @ptrCast(@alignCast(context.container orelse continue))) != container) continue;
        const document: *Instance = @ptrCast(@alignCast(context.getActiveDocument() orelse return .{}));
        const root = (bridge.getNodeBase(document) orelse return .{}).firstElementChild() orelse return .{};
        const data = element_data.ofNode(root) orelse return .{};
        if (!data.name.is(.svg, "svg")) return .{};
        var size = drawingsSize(root.registeredInstance() orelse return .{});
        // (A drawing without a size is one all the same: `NaturalSize.width`.)
        if (!size.has_width) size.width = 300;
        if (!size.has_height) size.height = 150;
        return size;
    }
    return .{};
}

/// SVG 2 8.6, "Intrinsic sizing properties of SVG content", of the outermost svg element of a drawing: its `width` and `height` where they are
/// lengths and no percentages - its computed size is mostly the same, but where a rule says `auto` - and the ratio of the two, or that of its
/// `viewBox`.
pub fn drawingsSize(svg: *Instance) platform.NaturalSize {
    var out: platform.NaturalSize = .{};
    for ([_][]const u8{ "width", "height" }, [_]*f64{ &out.width, &out.height }, [_]*bool{ &out.has_width, &out.has_height }) |side_name, side, has| {
        const length = svg_values.parseLength(svg_reflection.text(svg, side_name, .animated) orelse continue) orelse continue;
        if (length.unit == .percentage or length.value < 0) continue;
        side.* = svg_lengths.toUserUnits64(length, .{ .element = svg, .direction = svg_lengths.directionOf(side_name) });
        has.* = true;
    }
    if (out.has_width and out.has_height and out.width > 0 and out.height > 0) {
        out.ratio = ratioOf(out.width, out.height);
    } else {
        const view: svg_view.View = (if (bridge.getNodeBase(svg)) |node| svg_view.View.of(node) else null) orelse .{};
        const box = (if (view.in_percent) null else view.box) orelse svg_reflection.viewBox(svg, .animated);
        if (box.width > 0 and box.height > 0) out.ratio = ratioOf(box.width, box.height);
    }
    return out;
}

/// innerWidth and innerHeight as the document's media queries see them
/// (the style engine's media values: the viewport Crane holds, a host's
/// emulation override included).
fn viewportSize(context: ?*anyopaque, id: LayoutNode) callconv(.c) platform.Size {
    const resolved = sourceOf(context).resolveId(id) orelse return .{};
    const media = style_hooks.mediaValues(resolved.node);
    return .{ .width = media.width, .height = media.height };
}

fn quirksMode(context: ?*anyopaque, id: LayoutNode) callconv(.c) platform.QuirksMode {
    const resolved = sourceOf(context).resolveId(id) orelse return .no_quirks;
    return switch (document_internals.getMode(resolved.node) orelse .no_quirks) {
        .no_quirks => .no_quirks,
        .quirks => .quirks,
        .limited_quirks => .limited_quirks,
    };
}

/// The document's layout input revision (geo-design 3; GitHub #547), in two
/// parts. `tree`: its DOM tree version, which every mutation of what is in it
/// moves (refcount.layoutAsks) - and while the document is laid out each
/// one is reported as it happens (`changed`). `document`: what may change any box and is reported by no
/// node - its style engine's generation (a style sheet,
/// a media query, a font), its slot version (an assignment the style
/// invalidation could not narrow), its style tree version (a mutation the
/// style invalidation left to the whole document: StyleEngine.
/// styleTreeVersion, the tree version less the changes it handled), its
/// environment revision, the viewport and the host's emulated media and
/// screen (`pulledFrom`). A style change the invalidation narrowed moves
/// neither: each element it reaches is reported (`changed`). Nor does a sheet
/// that came to one tree or left it: the active sheets are made again now, which
/// reports whom that reaches (StyleEngine.sheetsForLayout; GitHub #1123).
fn revision(context: ?*anyopaque, id: LayoutNode, out: *platform.LayoutRevision) callconv(.c) void {
    out.* = .{};
    const resolved = sourceOf(context).resolveId(id) orelse return;
    const document = resolved.node;
    // What animations moved is reported now (`changed`), as every other change
    // was when it was made.
    effect_stack.layoutAsks(document.ctx);
    const version = refcount.treeVersion(document) orelse 0;
    out.tree = refcount.layoutAsks(document) orelse 0;
    var mix: u64 = 0x6c61796f7574;
    const engine = style_hooks.engineOf(document);
    var sheets: u64 = 0;
    if (engine) |e| {
        sheets = e.sheetsForLayout(document);
        if (bridge.getNodeBase(document)) |base| e.layoutAsks(base);
        mix = combine(mix, e.styleTreeVersionFrom(version));
    } else {
        // No style engine: no change is narrowed.
        mix = combine(mix, version);
    }
    const source = sourceOf(context);
    const environment = if (source.browser) |browser| platform.cssEnvironmentRevision(browser, tabOf(document)) else style_hooks.environmentRevision(document);
    mix = combine(mix, environment);
    mix = combine(mix, pulledFrom(source, engine, sheets));
    // The viewport: innerWidth and innerHeight, what the media values'
    // width and height are (viewportSize) - read alone, not through the
    // whole media environment, which every read would pay for - and the
    // host's emulated media, screen and forced colors theme, as their
    // writers' revision (HostOverrides.layout_revision; GitHub #696): the
    // style engine pulls those values on a style read only, so a geometry
    // read with none between kept the layout from before an emulation
    // change. Their writers also move `pulledInputs` (Navigables.
    // layout_inputs); reading them here too is what lets a Debug read of a
    // layout kept current catch a writer that did not.
    const inputs = windowInputs(document);
    mix = combine(mix, @as(u32, @bitCast(inputs.width)));
    mix = combine(mix, @as(u32, @bitCast(inputs.height)));
    mix = combine(mix, inputs.host);
    out.document = mix;
}

/// The inputs of `document`'s revision that no report names, and whether an
/// animation's values moved (protocol 6.9 LayoutSource.pulledInputs; GitHub
/// #585), as one number: a renderer that
/// kept the document's layout current reads this alone while no report
/// came, where it read the whole revision on every geometry read.
///
/// And whether every style of the document is stale (the style tree version,
/// as in `revision`): a mutation that the style invalidation left to the whole
/// document may be one that nobody told the layout of - in a parent whose list
/// it reads again anyway, of an attribute that no box is made from, a class - and
/// may change any element's style all the same: that of `body:has(:is(html i))`'s
/// paragraph, for an `i` that comes into a hidden element (GitHub #1125).
fn pulledInputs(context: ?*anyopaque, id: LayoutNode) callconv(.c) u64 {
    const source = sourceOf(context);
    const resolved = source.resolveId(id) orelse return 0;
    const engine = style_hooks.engineOf(resolved.node);
    const version = refcount.treeVersion(resolved.node) orelse 0;
    var inputs = combine(pulledFrom(source, engine, if (engine) |e| e.sheets_version else 0), if (engine) |e| e.styleTreeVersionFrom(version) else version);
    // (Nor is this: elements that the layout was not told of yet, as no update of the styles came since.)
    if (engine) |e| if (e.untold() != 0) {
        inputs = combine(inputs, e.untold());
    };
    const navigables = browser_state.existingNavigablesIn(source.scope) orelse return inputs;
    // Not an input of any box: `revision` asks what it moved.
    inputs = combine(inputs, navigables.animated);
    // A frame's window is as large as its container's box, and what nobody reports of the page around it - a rule, a sheet - may give that another size. (Its
    // reports and its passes make this document's layout ask anew: `pulledFrom`.)
    return if (containerOf(resolved.node)) |container| withPageAround(context, inputs, container) else inputs;
}

/// (Out of the way of the reads in a top-level document, which come here never.)
noinline fn withPageAround(context: ?*anyopaque, inputs: u64, container: *Instance) u64 {
    return combine(inputs, pulledInputs(context, nodeId(interfaces.Node.get_ownerDocument(container) catch null)));
}

/// The element that the navigable of `document`'s window is in; null for a top-level one.
fn containerOf(document: *runtime.Instance) ?*Instance {
    const navigable: *const browser_state.BrowsingContext = @ptrCast(@alignCast(document.ctx.navigable orelse return null));
    if (navigable.parent == null) return null;
    return @ptrCast(@alignCast(navigable.container orelse return null));
}

/// What may change any box of a document that no report names: its style
/// engine's generation, `sheets` and slot version (a style sheet, a
/// media query, a font; an assignment the style invalidation could not
/// narrow), read from the engine, and its Browser's layout inputs (Navigables.
/// layout_inputs: a top-level traversable's viewport, a requested window
/// size, the host's emulated media and screen), which their writers move -
/// one load, where a read of each document's Window, viewport and tab cost
/// more than the revision it replaced (GitHub #585). A child navigable's
/// viewport, its container's box, moves with its parent's layout, which
/// every report and every pass of the parent makes the child's renderer
/// read again (kit/html_layout `Layout.invalidate`, `passed`), and with what
/// nobody reports of the parent, which `pulledInputs` asks for. A style
/// change the invalidation narrowed moves none of these: each element it
/// reaches is reported (`changed`).
fn pulledFrom(source: *const Source, engine: ?*style_engine.StyleEngine, sheets: u64) u64 {
    var mix: u64 = 0x70756c6c6564;
    if (engine) |e| {
        mix = combine(mix, e.layoutGeneration());
        mix = combine(mix, sheets);
        mix = combine(mix, e.slotVersion());
    }
    const navigables = browser_state.existingNavigablesIn(source.scope);
    // Not for a Window that has become active: the page that an advertisement's frame came to was laid out whole, and again for each document that the frame
    // loaded (GitHub #1319).
    return combine(mix, if (navigables) |n| n.layout_inputs -% n.active_windows else 0);
}

/// The tab `document`'s realm is of (0: none), as html.platform_state.tabOf.
fn tabOf(document: *runtime.Instance) platform.TabId {
    const tab = runtime.TabScope.ofRealm(document.ctx) orelse return 0;
    return tab.id;
}

/// What the revision reads of `document`'s Window: its viewport in CSS px
/// (0 x 0 with none, and -1 x -1 where the document is a frame's that has no
/// box, and has none itself: `children`; GitHub #787) and its tab's host
/// overrides' layout revision (0 with no browsing context).
const WindowInputs = struct { width: i32 = 0, height: i32 = 0, host: u32 = 0 };

fn windowInputs(document: *runtime.Instance) WindowInputs {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return .{};
    // (Both of a frame's window are of one question to its container.)
    const size: @import("frame_reads.zig").Read = .begin(window);
    defer size.end();
    var width = interfaces.Window.get_innerWidth(window) catch 0;
    var height = interfaces.Window.get_innerHeight(window) catch 0;
    if (width == 0 and height == 0 and !style_engine.documentHasBoxes(document)) {
        width = -1;
        height = -1;
    }
    return .{
        .width = width,
        .height = height,
        .host = if (browser_state.browsingContextOf(window)) |bc| bc.getTop().host_overrides.layout_revision else 0,
    };
}

/// One more number into a revision: a multiply-xorshift step, so a move of
/// any one number moves the result.
fn combine(hash: u64, value: u64) u64 {
    var h = (hash ^ value) *% 0x9E3779B97F4A7C15;
    h ^= h >> 29;
    return h;
}

/// The flat-tree parent of `id` (DOM 4.2.2.3, CSS Scoping 3), as `children`
/// lists the children: a slotted node's slot, a shadow root's top nodes'
/// host, a pseudo-element box's element, the root element's document; none
/// for a light child of a shadow host that no slot takes, for a slot's
/// fallback while it has assigned nodes, and for a detached tree's root.
fn parentOf(context: ?*anyopaque, id: LayoutNode) callconv(.c) LayoutNode {
    const resolved = sourceOf(context).resolveRead(id) orelse return .none;
    if (resolved.pseudo == .transition_part) return switch (resolved.part.part) {
        .group => around: {
            const document = documentOfRoot(bridge.getNodeBase(resolved.node) orelse return .none) orelse return .none;
            const tree = view_transitions.shown(document) orelse return .none;
            const group = tree.captured()[resolved.part.index].group orelse break :around idOf(resolved.node, .view_transition);
            break :around (TransitionPart.of(tree, group, .group_children) orelse return .none).idOn(resolved.node);
        },
        .image_pair, .group_children => resolved.part.other(.group).idOn(resolved.node),
        .old, .new => resolved.part.other(.image_pair).idOn(resolved.node),
    };
    if (resolved.pseudo != .none) return idOf(resolved.node, .none);
    const base = bridge.getNodeBase(resolved.node) orelse return .none;
    // A shadow root stands for its host's flat-tree children: what changes
    // its children changes the host's.
    if (base.node_type == NodeBase.DOCUMENT_FRAGMENT_NODE) {
        if (resolved.node.stateAs(interfaces.ShadowRoot.State) == null) return .none;
        const host = interfaces.ShadowRoot.get_host(resolved.node) catch return .none;
        return idOf(host, .none);
    }
    if (slots.slottable(base)) |slottable| if (slottable.state.assignedSlot()) |slot| return nodeId(a11y.instance(slot));
    const up = base.parent_node orelse return .none;
    switch (up.node_type) {
        NodeBase.DOCUMENT_NODE => return nodeId(a11y.instance(up)),
        NodeBase.ELEMENT_NODE => {
            if (up.is_shadow_host) return .none;
            if (slotted(up) != null) return .none;
            return nodeId(a11y.instance(up));
        },
        NodeBase.DOCUMENT_FRAGMENT_NODE => {
            const root = a11y.instance(up) orelse return .none;
            if (root.stateAs(interfaces.ShadowRoot.State) == null) return .none;
            const host = interfaces.ShadowRoot.get_host(root) catch return .none;
            return idOf(host, .none);
        },
        else => return .none,
    }
}

// ---------------------------------------------------------------------------
// Computed values to LayoutStyle
// ---------------------------------------------------------------------------

/// The longhands a layout reads (GitHub #637): what `fill` turns into a
/// LayoutStyle, what `elementState` reads beside it, what `text` reads
/// of a pseudo-element and what its counters are counted from - ONE table. They read a computed style only through
/// `Read`, which rejects at compile time a longhand this table lacks, so the
/// comparison a resolution makes for the layout (`layoutValuesDiffer`, the
/// answer of `styleChanged`) covers every value a layout reads by
/// construction; a test holds that it compares each one.
pub const layout_longhands = [_]Longhand{
    .display,                 .position,                  .float,                     .clear,
    .box_sizing,              .width,                     .height,                    .min_width,
    .min_height,              .max_width,                 .max_height,                .margin_top,
    .margin_right,            .margin_bottom,             .margin_left,               .padding_top,
    .padding_right,           .padding_bottom,            .padding_left,              .top,
    .right,                   .bottom,                    .left,                      .border_top_width,
    .border_right_width,      .border_bottom_width,       .border_left_width,         .border_top_style,
    .border_right_style,      .border_bottom_style,       .border_left_style,         .overflow_x,
    .overflow_y,              .visibility,                .pointer_events,            .z_index,
    .font_size,               .line_height,               .font_family,               .font_weight,
    .font_style,              .letter_spacing,            .word_spacing,              .text_indent,
    .text_align,              .text_transform,            .white_space_collapse,      .text_wrap_mode,
    .word_break,              .overflow_wrap,             .direction,                 .writing_mode,
    .text_orientation,        .text_combine_upright,      .baseline_shift,            .alignment_baseline,
    .list_style_position,     .aspect_ratio,              .content_visibility,        .contain,
    .contain_intrinsic_width, .contain_intrinsic_height,  .margin_trim,               .appearance,
    .content,                 .container_type,            .overflow_clip_margin,      .overlay,
    .baseline_source,         .dominant_baseline,         .table_layout,              .flex_direction,
    .flex_wrap,               .flex_line_count,           .column_gap,                .list_style_type,
    .list_style_image,        .counter_reset,             .counter_increment,         .counter_set,
    .quotes,                  .line_break,                .hyphens,                   .max_lines,
    .unicode_bidi,            .row_gap,                   .justify_content,           .align_content,
    .align_items,             .align_self,                .flex_grow,                 .flex_shrink,
    .flex_basis,              .order,                     ._webkit_box_orient,        ._webkit_box_align,
    ._webkit_box_pack,        ._webkit_box_direction,     ._webkit_box_ordinal_group, ._webkit_box_flex,
    .justify_self,            .justify_items,             .border_collapse,           .border_spacing,
    .caption_side,            .grid_template_columns,     .grid_template_rows,        .grid_auto_columns,
    .grid_auto_rows,          .grid_template_areas,       .grid_auto_flow,            .grid_row_start,
    .grid_row_end,            .grid_column_start,         .grid_column_end,           .column_count,
    .column_width,            .column_height,             .column_wrap,               .column_fill,
    .column_span,             .break_before,              .break_after,               .break_inside,
    .box_decoration_break,    .object_view_box,           .orphans,                   .widows,
    .image_orientation,       .font_size_adjust,          .text_align_last,           .text_wrap_style,
    .shape_outside,           .shape_margin,              .shape_image_threshold,     .text_emphasis_style,
    .text_emphasis_position,  .text_justify,              .ruby_position,             .ruby_align,
    .text_box_trim,           .text_box_edge,             .tab_size,                  .hyphenate_character,
    .text_autospace,          .white_space_trim,          .wrap_inside,               .zoom,
    .grid_lanes_direction,    .grid_lanes_pack,           .fit_tolerance,             .column_rule_style,
    .row_rule_style,          .font_synthesis_small_caps, .font_variant_emoji,        .ruby_overhang,
    .overflow_anchor,         .anchor_name,               .anchor_scope,              .position_anchor,
    .position_area,           .position_try_fallbacks,    .position_try_order,        .field_sizing,
    .math_style,              .math_shift,                .initial_letter,            .position_visibility,
    .text_spacing_trim,
} ++ longhands_of_own_fonts ++ snapping_longhands;

/// Where a scroll container comes to rest (`noteSnapped`): it is snapped anew behind a layout, and so a change of one of these asks for one.
const snapping_longhands = [_]Longhand{
    .scroll_snap_type,   .scroll_snap_align,  .scroll_snap_stop,     .scroll_margin_top,     .scroll_margin_right, .scroll_margin_bottom,
    .scroll_margin_left, .scroll_padding_top, .scroll_padding_right, .scroll_padding_bottom, .scroll_padding_left,
};

/// What a font of the page's own goes by, beside what every text does (style/layout_fonts.zig).
const longhands_of_own_fonts = [_]Longhand{ .font_variation_settings, .font_width, .font_optical_sizing, .font_variant_ligatures, .font_feature_settings, .font_variant_caps, .font_variant_alternates, .font_variant_numeric, .font_variant_east_asian, .font_variant_position, .font_kerning, .font_language_override };

comptime {
    @setEvalBranchQuota(20_000);
    for (layout_fonts.longhands) |l| checkRead(l);
}

const Longhand = css.properties.Longhand;

/// The longhands that a layout is told nothing of but what `Effects` says (GitHub #513): whether the box is moved where it is seen, holds the
/// positioned boxes in it, makes a stacking context. The values themselves are read by who asks where the box is (`transform`), so an animation
/// of one of them lays nothing out.
pub const effect_longhands = [_]Longhand{
    .transform, .translate,            .rotate,      .scale,          .transform_style, .perspective, .offset_path, .backface_visibility,
    .filter,    .backdrop_filter,      .will_change, .mix_blend_mode, .isolation,       .clip_path,   .mask_image,  .opacity,
    .clip,      .view_transition_name,
};

/// The longhands that `transform` makes its matrices of.
pub const transform_longhands = [_]Longhand{ .transform, .translate, .rotate, .scale, .transform_origin, .transform_box, .perspective, .perspective_origin, .offset_path, .offset_distance, .offset_rotate, .offset_anchor, .offset_position };

/// What is made by the values of a property as they move, of an element whose animation or transition of it runs.
pub const Made = enum {
    /// Nothing that a layout reads.
    nothing,
    /// Where the box is seen, and not the box (InvalidationReason.transform).
    place,
    /// The box itself, or it may be.
    boxes,
};

const made_by: std.EnumArray(Longhand, Made) = made: {
    @setEvalBranchQuota(100_000);
    var out: std.EnumArray(Longhand, Made) = .initFill(.nothing);
    for (layout_longhands ++ effect_longhands) |l| out.set(l, .boxes);
    for (transform_longhands) |l| out.set(l, .place);
    // Such an element is a stacking context while its effect runs, whatever the value is, and holds what is fixed in it by a filter (`Effects.of`).
    for ([_]Longhand{ .opacity, .filter, .backdrop_filter }) |l| out.set(l, .nothing);
    for (std.enums.values(Longhand)) |l| if (l.logical() != null) out.set(l, .boxes);
    break :made out;
};

pub fn madeBy(l: Longhand) Made {
    return made_by.get(l);
}

/// What a layout hears of `effect_longhands`, as flags of LayoutStyle: what they make of an element's box, whatever is laid out. (dom.
/// containing_block asks the same.)
pub const Effects = packed struct(u15) {
    holds: platform.LayoutStyle.Holds = .nothing,
    stacks: bool = false,
    transformed: bool = false,
    preserves_3d: bool = false,
    hides_back: bool = false,
    clips: bool = false,
    /// Will have a `z-index`: of the boxes that it applies to only an item of a flex or grid container makes a stacking context by that (CSS Flexbox 1 5.4).
    will_be_layered: bool = false,
    blends: bool = false,

    /// `is_root`: a filter of the document element holds nothing ("except if the element it applies to is a document root element", Filter
    /// Effects 1 5).
    pub fn of(style_values: *const ComputedStyle, is_root: bool) Effects {
        const opacity = style_values.get(.opacity);
        const is_seen_through = opacity == .number and opacity.number < 1;
        if (style_values.held.mask & rare_effects.mask == 0 and style_values.about.animated == css.computed_style.Animated{}) return .{ .stacks = is_seen_through };
        const moves = css.used_transform.transforms(style_values);
        const seen_through = !isKeyword(style_values, .perspective, .none);
        const filtered = isFiltered(style_values);
        const in_space = isKeyword(style_values, .transform_style, .preserve_3d);
        // (`overflow` and paint containment are in this too, and a layout reads those: `style`.)
        const clips = !isKeyword(style_values, .clip_path, .none);
        const is_one_picture = filtered or is_seen_through or !isKeyword(style_values, .mix_blend_mode, .normal) or isKeyword(style_values, .isolation, .isolate) or
            clips or !isKeyword(style_values, .mask_image, .none);
        var out: Effects = .{
            .holds = if (filtered and !is_root) .any else if (moves or seen_through or in_space or !isKeyword(style_values, .offset_path, .none)) .transformable else .nothing,
            // (One with a name makes one too: CSS View Transitions 1 3.1.)
            // (By an `opacity` or a filter that an animation moves it is one all the same, whatever the value is, and the animation says it: `animatedLayers`.
            // Nothing is told of the frames in which the value comes to 1 or `none`, or goes from there; GitHub #1269.)
            .stacks = is_seen_through and !style_values.about.animated.fades or filtered and !style_values.about.animated.filters or !isKeyword(style_values, .mix_blend_mode, .normal) or
                isKeyword(style_values, .isolation, .isolate) or clips or !isKeyword(style_values, .mask_image, .none) or !isKeyword(style_values, .view_transition_name, .none),
            // (While an animation of it runs its value may be `none` for some frames, of which the layout hears that it is seen somewhere else.)
            .transformed = moves or seen_through or style_values.about.animated.moves,
            // The used value is `flat` where what is in the box is drawn as one picture ("grouping property values", CSS Transforms 2 4.1).
            // (So is one with a name, which is captured as one: CSS View Transitions 1 3.1.)
            .preserves_3d = in_space and !is_one_picture and isKeyword(style_values, .clip, .auto) and isKeyword(style_values, .view_transition_name, .none),
            .hides_back = isKeyword(style_values, .backface_visibility, .hidden),
            .clips = clips,
            .blends = !isKeyword(style_values, .mix_blend_mode, .normal),
        };
        if (style_values.about.animated.moves) out.hold(.transformable);
        if (style_values.about.animated.filters and !is_root) out.hold(.any);
        const will = style_values.get(.will_change);
        if (will == .text) {
            var names = std.mem.splitSequence(u8, will.text.bytes, ", ");
            while (names.next()) |one| if (css.properties.lookup(one)) |property| switch (property) {
                .longhand => |longhand| out.willChange(longhand, style_values, is_root),
                .shorthand => |shorthand| switch (shorthand) {
                    ._webkit_transform, ._webkit_perspective, .mask => for (shorthand.longhands()) |longhand| out.willChange(longhand, style_values, is_root),
                    else => {},
                },
            };
        }
        return out;
    }

    /// "If any non-initial value of a property would cause the element to generate a containing block for absolutely positioned elements,
    /// specifying that property in will-change must cause the element to" (CSS Will Change 1 3), and the same of fixed ones and of a stacking
    /// context, which what holds a box makes too. (Chrome 160 and Firefox 162 have each of these, and nothing for `content-visibility`.)
    fn willChange(self: *Effects, longhand: Longhand, style_values: *const ComputedStyle, is_root: bool) void {
        switch (longhand) {
            .transform, .translate, .rotate, .scale, .offset_path, .perspective, .transform_style, .contain => self.hold(.transformable),
            .filter, .backdrop_filter => {
                if (!is_root) self.hold(.any);
                self.stacks = true;
            },
            .position => {
                self.hold(.absolute);
                self.stacks = true;
            },
            // What is in it is one picture, as they have it of no other name.
            .opacity => {
                self.preserves_3d = false;
                self.stacks = true;
            },
            .mix_blend_mode, .isolation, .clip_path, .mask_image, .view_transition_name => self.stacks = true,
            // (Of a box that `z-index` applies to.)
            .z_index => {
                self.will_be_layered = true;
                if (!style_values.get(.position).isKeyword(.static)) self.stacks = true;
            },
            else => {},
        }
    }

    fn isFiltered(style_values: *const ComputedStyle) bool {
        return !isKeyword(style_values, .filter, .none) or !isKeyword(style_values, .backdrop_filter, .none);
    }

    fn hold(self: *Effects, what: platform.LayoutStyle.Holds) void {
        if (@backingInt(what) > @backingInt(self.holds)) self.holds = what;
    }

    fn isKeyword(style_values: *const ComputedStyle, comptime l: Longhand, comptime keyword: css.style_values.Keyword) bool {
        comptime var known = false;
        comptime for (effect_longhands) |one| {
            if (one == l) known = true;
        };
        if (!known) @compileError("dom.layout_source reads " ++ @tagName(l) ++ ", which effect_longhands lacks: a change of it would never reach the layout");
        return style_values.get(l).isKeyword(keyword);
    }
};

fn readsLonghand(comptime l: Longhand) bool {
    inline for (layout_longhands) |known| if (known == l) return true;
    return false;
}

fn checkRead(comptime l: Longhand) void {
    if (!readsLonghand(l)) @compileError("dom.layout_source reads " ++ @tagName(l) ++ ", which layout_longhands lacks: add it there (GitHub #637), or a change of it never reaches the layout");
}

/// A computed style as a layout reads it: only `layout_longhands`.
const Read = struct {
    style: *const ComputedStyle,

    fn get(self: Read, comptime l: Longhand) Value {
        comptime checkRead(l);
        return self.style.get(l);
    }

    fn keyword(self: Read, comptime l: Longhand) css.style_values.Keyword {
        comptime checkRead(l);
        return self.style.keyword(l);
    }

    fn display(self: Read) css.style_values.Display {
        comptime checkRead(.display);
        return self.style.display();
    }

    fn textTransform(self: Read) css.style_values.TextTransform {
        comptime checkRead(.text_transform);
        return self.style.textTransform();
    }

    /// Whether the style has a group of values of its own where `l` is one: none
    /// has another value than the initial one otherwise. Few elements are flex
    /// items or containers, and one question answers for eleven properties.
    fn hasOwn(self: Read, comptime l: Longhand) bool {
        comptime checkRead(l);
        return self.style.held.isSet(css.computed_style.groups.location[@backingInt(l)].group);
    }

    /// The same of any of `groups`.
    fn hasOwnIn(self: Read, comptime groups: css.computed_style.Held) bool {
        return self.style.held.mask & groups.mask != 0;
    }

    /// Backgrounds 3 3.3: a none or hidden side has a used width of 0 - its
    /// style read too.
    fn undrawnBorderWidth(self: Read, comptime l: Longhand) bool {
        comptime checkRead(l);
        comptime checkRead(switch (l) {
            .border_top_width => .border_top_style,
            .border_right_width => .border_right_style,
            .border_bottom_width => .border_bottom_style,
            .border_left_width => .border_left_style,
            else => @compileError("no side: " ++ @tagName(l)),
        });
        return self.style.undrawnBorderWidth(l);
    }
};

/// What `fillRareInherited`, or `fillRareOwn`, reads: of the longhands that few styles say anything of (`rare_groups`) those that are inherited, or those that are not. One of the others does not
/// compile there: a style may say something of it and of nothing else that is read there, and that function would not be called for it.
fn RareRead(comptime inherits: bool) type {
    return struct {
        const Self = @This();

        read: Read,

        fn check(comptime l: Longhand) void {
            const groups = css.computed_style.groups;
            const is_rare = std.mem.startsWith(u8, groups.names[groups.location[@backingInt(l)].group], "rare");
            if (is_rare and l.inherited() != inherits) @compileError(@tagName(l) ++ " is read with the longhands of the other inheritance");
        }

        fn get(self: Self, comptime l: Longhand) Value {
            comptime check(l);
            return self.read.get(l);
        }

        fn keyword(self: Self, comptime l: Longhand) css.style_values.Keyword {
            comptime check(l);
            return self.read.keyword(l);
        }

        fn hasOwn(self: Self, comptime l: Longhand) bool {
            comptime check(l);
            return self.read.hasOwn(l);
        }
    };
}

/// `layout_longhands`' places in a computed style's value groups
/// (css.computed_style.groups): for each group, the indexes the layout
/// reads.
const LayoutGroup = struct { group: u8, indexes: []const u8 };

const layout_groups = groupsOf(&layout_longhands);
const effect_groups = groupsOf(&effect_longhands);
/// Those of them that most styles have none of their own of: all but the one with `opacity`.
const rare_effects = blk: {
    var out: css.computed_style.Held = .empty;
    for (effect_groups) |g| if (g.group != css.computed_style.groups.location[@backingInt(Longhand.opacity)].group) out.set(g.group);
    break :blk out;
};
const transform_groups = groupsOf(&transform_longhands);

/// Those of `layout_groups` that hold what few styles say anything of (css.computed_style.groups), the inherited ones and the others.
const rare_groups = blk: {
    const groups = css.computed_style.groups;
    var out: struct { inherited: css.computed_style.Held = .empty, own: css.computed_style.Held = .empty } = .{};
    for (layout_groups) |g| if (std.mem.startsWith(u8, groups.names[g.group], "rare")) {
        if (groups.inherited[g.group]) out.inherited.set(g.group) else out.own.set(g.group);
    };
    break :blk out;
};

/// Those that hold what `anchorsOf` reads.
const anchor_groups = blk: {
    var out: css.computed_style.Held = .empty;
    for ([_]Longhand{ .anchor_name, .anchor_scope, .position_anchor, .position_area, .position_try_fallbacks, .position_try_order, .position_visibility }) |l| out.set(css.computed_style.groups.location[@backingInt(l)].group);
    break :blk out;
};

fn groupsOf(comptime longhands: []const Longhand) []const LayoutGroup {
    comptime {
        @setEvalBranchQuota(100_000);
        const groups = css.computed_style.groups;
        var out: []const LayoutGroup = &.{};
        for (0..groups.count) |g| {
            var indexes: []const u8 = &.{};
            for (longhands) |l| {
                const loc = groups.location[@backingInt(l)];
                if (loc.group == g) indexes = indexes ++ [_]u8{loc.index};
            }
            if (indexes.len > 0) out = out ++ [_]LayoutGroup{.{ .group = g, .indexes = indexes }};
        }
        return out;
    }
}

/// Whether a value a layout reads differs between two computed styles of
/// one element (GitHub #637): the style engine's question at each
/// resolution of a laid-out document's element, whose answer the layout
/// asks first (`styleChanged`). A group the two share is skipped whole -
/// Blink's DataRef groups and Gecko's style structs compare by pointer the
/// same way - and the rest compare the layout's values one by one.
pub fn layoutValuesDiffer(old: *const ComputedStyle, new: *const ComputedStyle) bool {
    @setEvalBranchQuota(4000);
    if (old == new) return false;
    inline for (layout_groups) |g| {
        const a = old.slots[g.group];
        const b = new.slots[g.group];
        if (a != b) inline for (g.indexes) |i| {
            // A display that is not identical is another one to the layout,
            // which reads what `eql` leaves out (css.style_values.Display.was_inline).
            if (!css.computed_style.identical(a[i], b[i]) and (a[i] == .display or !a[i].eql(b[i]))) return true;
        };
    }
    return effectsMayDiffer(old, new) and Effects.of(old, false) != Effects.of(new, false);
}

fn effectsMayDiffer(old: *const ComputedStyle, new: *const ComputedStyle) bool {
    if ((old.held.mask | new.held.mask) & rare_effects.mask == 0 and old.about.animated == new.about.animated)
        return !css.computed_style.identical(old.get(.opacity), new.get(.opacity)) and !old.get(.opacity).eql(new.get(.opacity));
    return old.about.animated != new.about.animated or anyDiffers(effect_groups, old, new);
}

/// Whether a value that `transform` reads differs between two styles of one element that are the same to a layout (`layoutValuesDiffer`): its
/// box, and what is in it, may be somewhere else (InvalidationReason.transform).
pub fn transformsDiffer(old: *const ComputedStyle, new: *const ComputedStyle) bool {
    return old != new and anyDiffers(transform_groups, old, new);
}

inline fn anyDiffers(comptime groups: []const LayoutGroup, old: *const ComputedStyle, new: *const ComputedStyle) bool {
    inline for (groups) |g| {
        const a = old.slots[g.group];
        const b = new.slots[g.group];
        if (a != b) inline for (g.indexes) |i| {
            if (!css.computed_style.identical(a[i], b[i]) and !a[i].eql(b[i])) return true;
        };
    }
    return false;
}

fn displayOf(display: css.style_values.Display) platform.LayoutDisplay {
    return .{
        .box = switch (display.box) {
            .normal => .normal,
            .none => .none,
            .contents => .contents,
            .internal => .internal,
        },
        .outer = switch (display.outer) {
            .block => .block,
            .inline_ => .inline_,
            .run_in => .run_in,
        },
        .inner = switch (display.inner) {
            .flow => .flow,
            .flow_root => .flow_root,
            .table => .table,
            .flex => .flex,
            .grid => .grid,
            .ruby => .ruby,
            .math => .math,
        },
        .list_item = display.list_item,
        .internal = @fromBackingInt(@as(u8, @backingInt(display.internal))),
        .was_inline = display.was_inline,
    };
}

/// What `style` says of how its text is measured (platform.measureText): the
/// part of `fill` that a text of no box is asked with, a drawing's, as it is shown.
/// `node`: of the document whose fonts it may have, and its text's language; null for none.
pub fn textStyle(node: ?*NodeBase, style_values: *const ComputedStyle) LayoutStyle {
    var out = installedTextStyle(style_values);
    if (node) |its| {
        layout_fonts.fill(its, style_values, laidOutLanguage, &out);
        out.han = .of(laidOutLanguage(its));
    }
    return out;
}

/// ... with the fonts of `set`, a document's or a worker's, for a text in `language`.
pub fn textStyleIn(set: ?*@import("style/font_loading.zig").Set, style_values: *const ComputedStyle, language: []const u8) LayoutStyle {
    var out = installedTextStyle(style_values);
    if (set) |its| layout_fonts.fillFrom(its, style_values, language, &out);
    out.han = .of(language);
    return out;
}

/// ... with none but the installed ones.
pub fn installedTextStyle(style_values: *const ComputedStyle) LayoutStyle {
    var out: LayoutStyle = .{};
    fillFont(.{ .style = style_values }, &out);
    out.text_transform = .none;
    out.direction = if (style_values.keyword(.direction) == .rtl) .rtl else .ltr;
    return out;
}

fn fillFont(computed: Read, out: *LayoutStyle) void {
    out.font_size = px(computed.get(.font_size));
    fontFamilies(computed.get(.font_family), out);
    const weight = computed.get(.font_weight);
    out.font_weight = if (weight == .number) @floatCast(weight.number) else 400;
    const adjust = computed.get(.font_size_adjust);
    // (Computed, it is a metric and a number: css.font_size_adjust `compute`.)
    if (adjust == .font_size_adjust) if (adjust.font_size_adjust.aspect) |aspect| if (aspect == .number) {
        out.font_size_adjust = aspect.number;
        out.font_size_adjust_by = switch (adjust.font_size_adjust.metric) {
            .ch_height, .script_scale, .script_script_scale => invariant.fail(@src(), "no style says how high a zero is, nor how large a script"),
            inline else => |metric| @field(platform.LayoutFontMeasure, @tagName(metric)),
        };
    };
    out.font_italic = switch (computed.keyword(.font_style)) {
        .italic, .oblique => true,
        else => computed.get(.font_style) == .font_oblique,
    };
    const caps = computed.get(.font_variant_caps);
    if (caps == .text and computed.keyword(.font_synthesis_small_caps) != .none) out.capitals = capitalsOf(caps.text.bytes);
    const emojis = computed.get(.font_variant_emoji);
    if (emojis == .text) out.emojis = std.meta.stringToEnum(LayoutStyle.Emojis, emojis.text.bytes) orelse .normal;
    out.without_kerning = computed.keyword(.font_kerning) == .none;
    out.letter_spacing = spacingOf(computed.get(.letter_spacing), out.font_size);
    out.word_spacing = spacingOf(computed.get(.word_spacing), out.font_size);
    const transform = computed.textTransform();
    out.text_transform = if (transform.full_width or transform.full_size_kana or transform.math_auto) .other else switch (transform.case) {
        .uppercase => .uppercase,
        .lowercase => .lowercase,
        .capitalize => .capitalize,
        .none => .none,
    };
}

/// Whether each text of an element is one upright letter of a line that goes down (CSS Writing Modes 4 9.1).
fn combinesText(computed: Read) bool {
    return computed.keyword(.text_combine_upright) == .all and switch (computed.keyword(.writing_mode)) {
        .vertical_rl, .vertical_lr => true,
        else => false,
    };
}

/// What `font-variant-caps: word` asks of a font without the letters for it (CSS Fonts 4 6.6: `petite-caps` is `small-caps` then, and `unicase` the capitals in their size; `titling-caps` has nothing
/// that stands for it).
pub fn capitalsOf(word: []const u8) LayoutStyle.Capitals {
    const eql = std.mem.eql;
    if (eql(u8, word, "small-caps") or eql(u8, word, "petite-caps")) return .small;
    if (eql(u8, word, "all-small-caps") or eql(u8, word, "all-petite-caps")) return .all;
    return if (eql(u8, word, "unicase")) .large else .as_written;
}

/// How many lines `max-lines` has a line-clamp container show (CSS Overflow 4 5.2). `auto`, by itself or beside a number, would end it by its height
/// too ("auto clamp point"), which no browser does yet: it counts for nothing here.
fn mostLines(max_lines: Value) u32 {
    const none = std.math.maxInt(u32);
    const count: f64 = switch (max_lines) {
        .integer => |n| @floatFromInt(n),
        .box_numeric => |own| switch (own.number) {
            .literal => |literal| literal.value,
            else => return none,
        },
        else => return none,
    };
    return if (count >= none) none else @intFromFloat(@max(1, count));
}

/// `computed`'s values as a layout reads them (platform.LayoutStyle): CSS's
/// computed values typed, nothing resolved against a box.
///
/// Its calculations' steps go after what `calculations` has, and are `out`'s
/// until that changes.
pub fn fill(style_values: *const ComputedStyle, given: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    const computed: Read = .{ .style = style_values };
    // What an absolutely positioned box asks of its anchors (CSS Anchor Positioning 1 3.2.1, 5.1.1).
    var questions: std.ArrayList(platform.LayoutAnchors.Question) = .empty;
    var calculations = given;
    calculations.questions = switch (computed.keyword(.position)) {
        .absolute, .fixed => &questions,
        else => null,
    };
    try fillIn(computed, calculations, out);
    if (questions.items.len != 0 or computed.hasOwnIn(anchor_groups)) try anchorsOf(computed, given.grids, questions.items, out);
}

/// All but what is of anchors.
fn fillIn(computed: Read, calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    out.display = displayOf(computed.display());
    if (out.display.inner == .flex) try flexContainer(computed, calculations, out);
    if (out.display.inner == .grid) try gridContainer(computed, calculations, out);
    try flexItem(computed, calculations, out);
    // What a positioned child without insets is aligned by, one of any container by the first and of a grid by both. What is in a block is
    // moved down as one by its `align-content` (CSS Align 3 5.1.1; a flex and a grid container have read their own).
    if (computed.hasOwn(.justify_items)) {
        out.justify_items = alignment(computed.get(.justify_items));
        if (out.display.inner != .flex and out.display.inner != .grid) out.align_content = alignment(computed.get(.align_content));
    }
    try gridItem(computed, calculations, out);
    out.position = switch (computed.keyword(.position)) {
        .relative => .relative,
        .absolute => .absolute,
        .fixed => .fixed,
        .sticky => .sticky,
        else => .static,
    };
    out.float = switch (computed.keyword(.float)) {
        .left, .inline_start => .left,
        .right, .inline_end => .right,
        else => .none,
    };
    if (computed.display().clamps_lines) out.line_clamp = mostLines(computed.get(.max_lines));
    out.box_sizing = if (computed.keyword(.box_sizing) == .border_box) .border_box else .content_box;
    if (computed.hasOwn(.width)) {
        out.width = try calculations.size(computed.get(.width));
        out.height = try calculations.size(computed.get(.height));
        out.min_width = try calculations.size(computed.get(.min_width));
        out.min_height = try calculations.size(computed.get(.min_height));
        out.max_width = try calculations.sizeOr(computed.get(.max_width), .{ .kind = .none });
        out.max_height = try calculations.sizeOr(computed.get(.max_height), .{ .kind = .none });
        // (Across its lines a box is as high as what is in it at the least and at the most, so that no room is a part of `fit-content()`: CSS Sizing 3 5.1.)
        const across = if (computed.keyword(.writing_mode) == .horizontal_tb) [_]*LayoutLength{ &out.height, &out.min_height, &out.max_height } else [_]*LayoutLength{ &out.width, &out.min_width, &out.max_width };
        for (across) |length| if (length.says_room) {
            length.* = .{ .kind = .fit_content };
        };
    }
    const sides = [4][3]Longhand{ .{ .margin_top, .padding_top, .top }, .{ .margin_right, .padding_right, .right }, .{ .margin_bottom, .padding_bottom, .bottom }, .{ .margin_left, .padding_left, .left } };
    if (computed.hasOwn(.margin_top)) inline for (sides, 0..) |side, i| {
        out.margin[i] = try calculations.sizeOr(computed.get(side[0]), .fixed(0));
        out.padding[i] = try calculations.size(computed.get(side[1]));
        out.inset[i] = try calculations.size(computed.get(side[2]));
    };
    const edges = [4][2]Longhand{ .{ .border_top_width, .border_top_style }, .{ .border_right_width, .border_right_style }, .{ .border_bottom_width, .border_bottom_style }, .{ .border_left_width, .border_left_style } };
    if (computed.hasOwn(.border_top_width)) inline for (edges, 0..) |edge, i| {
        // Backgrounds 3 3.3: a none or hidden side has a used width of 0.
        out.border[i] = if (computed.undrawnBorderWidth(edge[0])) 0 else bounded(px(computed.get(edge[0])) * calculations.zoom);
        if (computed.keyword(edge[1]) == .hidden) out.border_hidden |= @as(u8, 1) << i;
    };
    out.overflow_x = overflow(computed.keyword(.overflow_x));
    out.overflow_y = overflow(computed.keyword(.overflow_y));
    if (!takesOverflow(out.display, .{ out.overflow_x, out.overflow_y })) {
        out.overflow_x = .visible;
        out.overflow_y = .visible;
    }
    out.visibility = switch (computed.keyword(.visibility)) {
        .hidden => .hidden,
        .collapse => .collapse,
        else => .visible,
    };
    const z = computed.get(.z_index);
    out.z_index_auto = z != .integer;
    out.z_index = if (z == .integer) z.integer else 0;
    fillFont(computed, out);
    if (calculations.zoom != 1) for ([_]*f64{ &out.font_size, &out.letter_spacing, &out.word_spacing }) |length| {
        length.* = bounded(length.* * calculations.zoom);
    };
    const line_height = computed.get(.line_height);
    out.line_height = switch (line_height) {
        .number => |n| .{ .kind = .number, .value = bounded(n) },
        .length => |l| .{ .kind = .length, .value = bounded(l.value * calculations.zoom) },
        else => .{},
    };
    const indent = computed.get(.text_indent);
    out.text_indent = try calculations.size(if (indent == .indent) indent.indent.offset else indent);
    out.indent_hangs = indent == .indent and indent.indent.flags.hanging;
    out.indents_each = indent == .indent and indent.indent.flags.each_line;
    out.text_align = switch (computed.keyword(.text_align)) {
        .end => .end,
        .left, ._webkit_left => .left,
        .right, ._webkit_right => .right,
        .center, ._webkit_center, ._internal_th_center => .center,
        .justify => .justify,
        .match_parent => .match_parent,
        else => .start,
    };
    out.aligns_blocks = switch (computed.keyword(.text_align)) {
        ._webkit_left, ._webkit_right, ._webkit_center => true,
        else => false,
    };
    out.white_space_collapse = switch (computed.keyword(.white_space_collapse)) {
        .preserve => .preserve,
        .preserve_breaks => .preserve_breaks,
        .preserve_spaces => .preserve_spaces,
        .break_spaces => .break_spaces,
        .discard => .discard,
        else => .collapse,
    };
    out.text_wrap_mode = if (computed.keyword(.text_wrap_mode) == .nowrap) .nowrap else .wrap;
    out.direction = if (computed.keyword(.direction) == .rtl) .rtl else .ltr;
    out.unicode_bidi = switch (computed.keyword(.unicode_bidi)) {
        .embed => .embed,
        .isolate => .isolate,
        .bidi_override => .bidi_override,
        .isolate_override => .isolate_override,
        .plaintext => .plaintext,
        else => .normal,
    };
    out.writing_mode = switch (computed.keyword(.writing_mode)) {
        .vertical_rl => .vertical_rl,
        .vertical_lr => .vertical_lr,
        .sideways_rl => .sideways_rl,
        .sideways_lr => .sideways_lr,
        else => .horizontal_tb,
    };
    out.is_sideways = out.writing_mode == .sideways_rl or out.writing_mode == .sideways_lr;
    // (Of the other modes `text-orientation` says nothing: CSS Writing Modes 4 5.1.)
    out.letters = if (out.writing_mode != .vertical_rl and out.writing_mode != .vertical_lr) .along_lines else switch (computed.keyword(.text_orientation)) {
        .sideways => .along_lines,
        .upright => .upright,
        else => .mixed,
    };
    out.appearance_none = computed.keyword(.appearance) == .none;
    out.fits_contents = computed.keyword(.field_sizing) == .content;
    out.content_visibility_hidden = computed.keyword(.content_visibility) == .hidden;
    const containment: Containment = .of(computed, out.display);
    out.size_containment = containment.size;
    out.contained = containment.any;
    // CSS Conditional 5 5.1: a size query container is an independent formatting
    // context.
    if (containment.size != .none and out.display.inner == .flow and css.container_values.sizeType(computed.get(.container_type)) != null) out.display.inner = .flow_root;
    // A box that skips its contents holds what it would have (the layout asks
    // these two alone), whether the containments have an effect on it or not.
    out.paint_containment = containment.paint or out.content_visibility_hidden;
    out.layout_containment = containment.layout or out.content_visibility_hidden;
    if (containment.paint or out.overflow_x == .clip or out.overflow_y == .clip) {
        clipEdge(computed.get(.overflow_clip_margin), out);
        if (calculations.zoom != 1) out.overflow_clip_margin = @floatCast(bounded(out.overflow_clip_margin * calculations.zoom));
    }
    inline for (.{ "letter_spacing", "word_spacing" }) |between| {
        const value = computed.get(@field(Longhand, between));
        if (value != .length and value != .keyword) {
            const sum = try calculations.size(value);
            @field(out, between) = bounded(sum.px + sum.percent / 100 * out.font_size);
        }
    }
    if (computed.hasOwnIn(rare_groups.inherited)) try fillRareInherited(.{ .read = computed }, calculations, out);
    if (computed.hasOwnIn(rare_groups.own)) try fillRareOwn(.{ .read = computed }, calculations, out);
    if (computed.hasOwn(.text_box_trim) or computed.hasOwn(.text_box_edge)) textBox(computed, out);
    if (computed.hasOwn(.initial_letter)) initialLetter(computed, out);
    if (calculations.steps.items.len != 0) {
        out.steps = calculations.steps.items.ptr;
        out.step_count = @intCast(calculations.steps.items.len);
    }
}

/// `fill` of the inherited longhands that few styles say anything of: a style without a group of its own of them has the initial values of all, which are `LayoutStyle`'s.
noinline fn fillRareInherited(computed: RareRead(true), calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    out.pointer_events_none = computed.keyword(.pointer_events) == .none;
    out.math_compact = computed.keyword(.math_style) == .compact;
    out.math_cramped = computed.keyword(.math_shift) == .compact;
    out.pictures_as_stored = computed.keyword(.image_orientation) == .none;
    out.text_align_last = switch (computed.keyword(.text_align_last)) {
        .start => .start,
        .end => .end,
        .left => .left,
        .right => .right,
        .center => .center,
        .justify => .justify,
        .match_parent => .match_parent,
        else => .auto,
    };
    out.ruby_under = computed.keyword(.ruby_position) == .under;
    out.ruby_over_spaces = computed.keyword(.ruby_overhang) == .spaces;
    out.text_justify = switch (computed.keyword(.text_justify)) {
        .none => .none,
        .inter_word => .inter_word,
        .inter_character => .inter_character,
        else => .auto,
    };
    out.ruby_align = switch (computed.keyword(.ruby_align)) {
        .start => .start,
        .center => .center,
        .space_between => .space_between,
        else => .space_around,
    };
    const emphasis = computed.get(.text_emphasis_style);
    if (emphasis != .keyword or emphasis.keyword != .none) {
        out.emphasis = if (emphasisIsUnder(computed.read.style, null)) .under else .over;
        out.emphasis_mark = emphasisMark(emphasis);
    }
    out.text_wrap_style = switch (computed.keyword(.text_wrap_style)) {
        .balance => .balance,
        .pretty => .pretty,
        else => .auto,
    };
    out.word_break = switch (computed.keyword(.word_break)) {
        .break_all => .break_all,
        .keep_all => .keep_all,
        .break_word => .break_word,
        .manual => .manual,
        // (`auto-phrase` too: "must behave as normal" where nobody "know[s] how to detect phrase boundaries", CSS Text 4 6.1.)
        else => .normal,
    };
    out.line_break = switch (computed.keyword(.line_break)) {
        .loose => .loose,
        .normal => .normal,
        .strict => .strict,
        .anywhere => .anywhere,
        else => .auto,
    };
    out.hyphens = switch (computed.keyword(.hyphens)) {
        .none => .none,
        .auto => .auto,
        else => .manual,
    };
    out.overflow_wrap = switch (computed.keyword(.overflow_wrap)) {
        .break_word => .break_word,
        .anywhere => .anywhere,
        else => .normal,
    };
    // CSS Text 3 5.1: "the same effect as word-break: normal and overflow-wrap: anywhere, regardless of the actual value of the overflow-wrap
    // property".
    if (out.word_break == .break_word) {
        out.word_break = .normal;
        out.overflow_wrap = .anywhere;
    }
    out.combines = combinesText(computed.read);
    // (What is wide in it may be shown as it is without that: `shownText`.)
    if (out.combines and out.text_transform == .none) out.text_transform = .other;
    out.dominant_baseline = baselineOf(computed.keyword(.dominant_baseline));
    out.border_collapse = computed.keyword(.border_collapse) == .collapse;
    out.caption_bottom = computed.keyword(.caption_side) == .bottom;
    const spacing = computed.get(.border_spacing);
    if (spacing == .corner_radius) for (&out.border_spacing, spacing.corner_radius.axes()) |*side, length| {
        side.* = bounded(px(length) * calculations.zoom);
    };
    out.list_style_position = if (computed.keyword(.list_style_position) == .inside) .inside else .outside;
    out.list_style_none = out.display.list_item and isNone(computed.get(.list_style_type)) and isNone(computed.get(.list_style_image));
    out.autospace = autospaceOf(computed.get(.text_autospace));
    out.spacing_trim = switch (computed.keyword(.text_spacing_trim)) {
        .space_all => .space_all,
        .space_first => .space_first,
        .trim_start => .trim_start,
        .trim_both, .auto => .trim_both,
        .trim_all => .trim_all,
        else => .normal,
    };
    switch (computed.get(.tab_size)) {
        .number => |spaces| out.tab_size = @floatCast(bounded(spaces)),
        else => |length| {
            out.tab_size = @floatCast(bounded(px(length) * calculations.zoom));
            out.tab_in_px = true;
        },
    }
    const hyphen = computed.get(.hyphenate_character);
    if (hyphen == .text) out.hyphen_len = try hyphenText(calculations.allocator, hyphen.text.bytes, &out.hyphen_text);
    if (computed.hasOwn(.orphans)) out.orphans = lineCount(computed.get(.orphans));
    if (computed.hasOwn(.widows)) out.widows = lineCount(computed.get(.widows));
}

/// `fill` of the longhands that no style inherits and few say anything of.
noinline fn fillRareOwn(computed: RareRead(false), calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    out.clear = switch (computed.keyword(.clear)) {
        .left, .inline_start => .left,
        .right, .inline_end => .right,
        .both => .both,
        else => .none,
    };
    if (out.float != .none and computed.get(.shape_outside) != .keyword) {
        out.float_shape = try float_shapes.numberOf(calculations.allocator, computed.read.style);
        if (calculations.zoom != 1) out.float_shape = @max(1, out.float_shape *% 0x9E3779B1 +% @as(u32, @truncate(@as(u64, @bitCast(calculations.zoom)) >> 20)));
    }
    if (computed.get(.object_view_box) != .keyword) out.object_view = try numberOf(calculations.allocator, .object_view_box, computed.get(.object_view_box));
    // CSS Position 4 3.4: `overlay: auto` is what an element in the top layer has,
    // the user agent's to set alone.
    out.top_layer = computed.keyword(.overlay) == .auto and (out.position == .absolute or out.position == .fixed);
    out.avoids_wrap = computed.keyword(.wrap_inside) == .avoid;
    const trim = computed.get(.white_space_trim);
    for (if (trim == .text_values) trim.text_values.items else &[_]Value{trim}) |item| if (item == .keyword) switch (item.keyword) {
        .discard_before => out.trims_before = true,
        .discard_after => out.trims_behind = true,
        .discard_inner => out.trims_inside = true,
        else => {},
    };
    // vertical-align is a shorthand (CSS Inline 3 4.2): alignment-baseline
    // names the baseline, baseline-shift raises or lowers it (sub, super,
    // top, center, bottom, or a length).
    const shift = computed.get(.baseline_shift);
    out.vertical_align = switch (shift) {
        .keyword => |k| .{ .kind = switch (k) {
            .sub => .sub,
            .super => .super,
            .top => .top,
            .bottom => .bottom,
            .center => .middle,
            else => .baseline,
        } },
        else => blk: {
            const length = try calculations.size(shift);
            if (length.kind == .length and (length.px != 0 or length.percent != 0 or length.step_count != 0)) break :blk .{ .kind = .length, .length = length };
            break :blk .{ .kind = switch (computed.keyword(.alignment_baseline)) {
                .text_top, .text_before_edge => .text_top,
                .text_bottom, .text_after_edge => .text_bottom,
                .middle => .middle,
                else => .baseline,
            } };
        },
    };
    if (out.vertical_align.kind == .baseline or out.vertical_align.kind == .length) out.vertical_align.baseline = baselineOf(computed.keyword(.alignment_baseline));
    out.baseline_source = switch (computed.keyword(.baseline_source)) {
        .first => .first,
        .last => .last,
        else => .auto,
    };
    out.table_layout_fixed = computed.keyword(.table_layout) == .fixed;
    try inColumns(computed, calculations, out);
    aspectRatio(computed.get(.aspect_ratio), out);
    out.contain_intrinsic_width = containIntrinsic(computed.get(.contain_intrinsic_width));
    out.contain_intrinsic_height = containIntrinsic(computed.get(.contain_intrinsic_height));
    if (calculations.zoom != 1) for ([_]*f64{ &out.contain_intrinsic_width, &out.contain_intrinsic_height }) |size| if (size.* > 0) {
        size.* = bounded(size.* * calculations.zoom);
    };
    // margin-trim computes to none, block (both sides), block-start or
    // block-end (CSS Box 4 3.3).
    switch (computed.keyword(.margin_trim)) {
        .block => {
            out.margin_trim_block_start = true;
            out.margin_trim_block_end = true;
        },
        .block_start => out.margin_trim_block_start = true,
        .block_end => out.margin_trim_block_end = true,
        else => {},
    }
}

/// `text-box-trim` and `text-box-edge` (CSS Inline 3 6.2, 6.3). One edge alone is both where it can be, and else `text` below (css/inline_values.zig keeps what the page
/// left out as left out); `alphabetic` alone is `text alphabetic`.
fn textBox(computed: Read, out: *LayoutStyle) void {
    const trim = computed.keyword(.text_box_trim);
    out.text_box_trim_start = trim == .trim_start or trim == .trim_both;
    out.text_box_trim_end = trim == .trim_end or trim == .trim_both;
    // (Also of one that says nothing of the first: a box around it may ask it of its lines.)
    const over, const under = switch (computed.get(.text_box_edge)) {
        .keyword => |k| if (k == .alphabetic) .{ .text, k } else .{ k, k },
        .text_values => |both| .{ both.items[0].keyword, both.items[1].keyword },
        else => .{ .text, .text },
    };
    out.text_box_over = textEdge(over);
    out.text_box_under = switch (textEdge(under)) {
        .cap, .ex => .text,
        else => |own| own,
    };
}

/// `initial-letter` (CSS Inline 3 7.3): "the first number is the size [...] If the second argument is omitted, the initial letter sink is the initial letter size floored to the nearest positive whole
/// number", which `drop` is as well; "raise: computes to an initial letter sink of 1".
fn initialLetter(computed: Read, out: *LayoutStyle) void {
    const both = switch (computed.get(.initial_letter)) {
        .text_values => |values| values.items,
        else => return,
    };
    out.initial_size = @floatCast(std.math.clamp(if (both[0] == .number) both[0].number else 1, 1, platform.max_layout_length));
    if (both.len > 1) out.initial_sink = switch (both[1]) {
        .integer => |lines| @intCast(std.math.clamp(lines, 1, 1 << 20)),
        .keyword => |k| if (k == .raise) 1 else 0,
        else => 0,
    };
}

fn textEdge(keyword: css.style_values.Keyword) platform.TextEdge {
    return switch (keyword) {
        .cap => .cap,
        .ex => .ex,
        .alphabetic => .alphabetic,
        .ideographic => .ideographic,
        .ideographic_ink => .ideographic_ink,
        else => .text,
    };
}

/// A flex container's axes, and how it places its items (CSS Flexbox 1 5, 8).
fn flexContainer(computed: Read, calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    if (computed.display().legacy_webkit_box) return legacyBox(computed, out);
    out.flex_direction = switch (computed.keyword(.flex_direction)) {
        .row_reverse => .row_reverse,
        .column => .column,
        .column_reverse => .column_reverse,
        else => .row,
    };
    const wraps = computed.get(.flex_wrap);
    out.flex_wrap = switch (wraps) {
        // `wrap-reverse balance`, the only pair.
        .box_keywords => .balance_reverse,
        else => if (wraps.isKeyword(.nowrap)) .nowrap else if (wraps.isKeyword(.wrap_reverse)) .wrap_reverse else if (wraps.isKeyword(.balance)) .balance else .wrap,
    };
    if (computed.hasOwn(.flex_line_count)) out.flex_line_count = lineCount(computed.get(.flex_line_count));
    try alignsContents(computed, calculations, out);
}

/// Whether a `column-rule-style` or a `row-rule-style` has a line for any gap.
fn hasRule(value: Value) bool {
    return if (value == .keyword) value.keyword != .none and value.keyword != .hidden else value == .gap_list;
}

/// How a flex or a grid container places what is in it, and the gaps (CSS Align 3 5, 6,
/// 8).
fn alignsContents(computed: Read, calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    out.has_rules = hasRule(computed.get(.column_rule_style)) or hasRule(computed.get(.row_rule_style));
    if (!computed.hasOwn(.justify_content)) return;
    out.justify_content = alignment(computed.get(.justify_content));
    out.align_content = alignment(computed.get(.align_content));
    out.align_items = alignment(computed.get(.align_items));
    const column_gap = computed.get(.column_gap);
    if (column_gap != .keyword) out.column_gap = try calculations.size(column_gap);
    const row_gap = computed.get(.row_gap);
    if (row_gap != .keyword) out.row_gap = try calculations.size(row_gap);
}

/// What a multi-column container says of its columns, and a box in one of the breaks between them (CSS Multi-column Layout 1 3 and 7, CSS Fragmentation 3 3).
/// `always` and `all` ask for a break of the columns too: they are "of all types" (CSS Fragmentation 4 3.1). Chrome 160 and Safari 27.3 know neither, and
/// Firefox 162 has `always` for pages alone.
fn inColumns(computed: RareRead(false), calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    if (computed.hasOwn(.column_count) or computed.hasOwn(.column_width) or computed.hasOwn(.column_height)) {
        const count = computed.get(.column_count);
        if (count == .integer) out.column_count = @intCast(std.math.clamp(count.integer, 1, std.math.maxInt(u16)));
        const width = computed.get(.column_width);
        if (width != .keyword) out.column_width = @max(0, bounded(px(width) * calculations.zoom));
        const height = computed.get(.column_height);
        if (height != .keyword) out.column_height = @max(0, bounded(px(height) * calculations.zoom));
        const wrap = computed.keyword(.column_wrap);
        out.columns_wrap = wrap == .wrap or (wrap == .auto and height != .keyword);
        // (A flex and a grid container are none of columns, and `normal` is no gap at all in them: CSS Box Alignment 3 8.)
        const is_container = out.display.inner != .flex and out.display.inner != .grid;
        if (is_container and (out.column_count != 0 or width != .keyword or height != .keyword)) {
            const gap = computed.get(.column_gap);
            out.column_gap = if (gap == .keyword) .fixed(out.font_size) else try calculations.size(gap);
            if (out.columns_wrap) {
                const row_gap = computed.get(.row_gap);
                out.row_gap = if (row_gap == .keyword) .fixed(out.font_size) else try calculations.size(row_gap);
            }
        }
    }
    if (computed.hasOwn(.column_fill)) out.column_fill_auto = computed.keyword(.column_fill) == .auto;
    if (computed.hasOwn(.column_span)) out.column_span = computed.keyword(.column_span) == .all;
    if (computed.hasOwn(.break_before)) out.break_before = columnBreak(computed.keyword(.break_before));
    if (computed.hasOwn(.break_after)) out.break_after = columnBreak(computed.keyword(.break_after));
    if (computed.hasOwn(.break_inside)) {
        const own = columnBreak(computed.keyword(.break_inside));
        out.avoids_break = own == .avoid or own == .avoid_column;
        out.avoids_page_break = own == .avoid or own == .avoid_page;
    }
    if (computed.hasOwn(.box_decoration_break)) out.frames_each_piece = computed.keyword(.box_decoration_break) == .clone;
    if (computed.hasOwn(.overflow_anchor)) out.overflow_anchor_none = computed.keyword(.overflow_anchor) == .none;
}

fn columnBreak(keyword: css.style_values.Keyword) LayoutStyle.ColumnBreak {
    return switch (keyword) {
        .always, .all => .always,
        .avoid => .avoid,
        .column => .column,
        .avoid_column => .avoid_column,
        .page => .page,
        .avoid_page => .avoid_page,
        // (The first sheet of a page whose text runs from left to right is a right one.)
        .left, .verso => .left,
        .right, .recto => .right,
        else => .auto,
    };
}

fn lineCount(value: Value) u16 {
    return if (value == .integer) @intCast(std.math.clamp(value.integer, 1, std.math.maxInt(u16))) else 1;
}

/// `display: -webkit-box` is a flex container that the older properties speak of
/// (CSS Flexbox 1, Appendix B): one line, down where `-webkit-box-orient` is
/// vertical, and from its other end where `-webkit-box-direction` says so.
fn legacyBox(computed: Read, out: *LayoutStyle) void {
    out.is_webkit_box = true;
    const is_reversed = computed.keyword(._webkit_box_direction) == .reverse;
    out.flex_direction = switch (computed.keyword(._webkit_box_orient)) {
        .vertical, .block_axis => if (is_reversed) .column_reverse else .column,
        else => if (is_reversed) .row_reverse else .row,
    };
    out.align_items.position = switch (computed.keyword(._webkit_box_align)) {
        .start => .flex_start,
        .end => .flex_end,
        .center => .center,
        .baseline => .baseline,
        else => .stretch,
    };
    out.justify_content.position = switch (computed.keyword(._webkit_box_pack)) {
        .end => .flex_end,
        .center => .center,
        .justify => .space_between,
        else => .flex_start,
    };
}

/// What an element says as an item of a flex container, whether it is one or not:
/// its own style does not know what it is in.
fn flexItem(computed: Read, calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    if (computed.hasOwn(.order)) {
        const order = computed.get(.order);
        if (order == .integer) out.order = order.integer;
    }
    if (computed.hasOwn(.justify_self)) out.justify_self = alignment(computed.get(.justify_self));
    if (computed.hasOwn(._webkit_box_flex)) out.box_flex = factor(computed.get(._webkit_box_flex), 0);
    if (computed.hasOwn(._webkit_box_ordinal_group)) {
        const group = computed.get(._webkit_box_ordinal_group);
        if (group == .integer) out.box_order = group.integer;
    }
    if (!computed.hasOwn(.flex_grow)) return;
    out.flex_grow = factor(computed.get(.flex_grow), 0);
    out.flex_shrink = factor(computed.get(.flex_shrink), 1);
    const basis = computed.get(.flex_basis);
    out.flex_basis = if (basis == .keyword and basis.keyword == .content) .{ .kind = .content } else try calculations.size(basis);
    out.align_self = alignment(computed.get(.align_self));
}

fn factor(value: Value, initial: f32) f32 {
    return if (value == .number) @floatCast(bounded(value.number)) else initial;
}

fn alignment(value: Value) platform.LayoutAlign {
    if (value != .alignment) return .{};
    const own = value.alignment;
    return .{
        .position = switch (own.position) {
            .auto => .auto,
            .stretch => .stretch,
            .baseline => if (own.modifier == .last) .last_baseline else .baseline,
            .center, .anchor_center => .center,
            .start => .start,
            .end => .end,
            .self_start => .self_start,
            .self_end => .self_end,
            .flex_start, .flow_start => .flex_start,
            .flex_end, .flow_end => .flex_end,
            .left => .left,
            .right => .right,
            .space_between => .space_between,
            .space_around => .space_around,
            .space_evenly => .space_evenly,
            .normal, .legacy, .first, .last, .safe, .unsafe => .normal,
        },
        .safe = own.modifier == .safe,
        .unsafe = own.modifier == .unsafe,
        .by_anchor = own.position == .anchor_center,
    };
}

/// Whether `overflow` says something of a box of that `display`: of a table where it is `hidden` or `clip`, on both axes, and of no row, group of rows or column
/// (CSS Tables 3 3.6.1; Chrome, Firefox and Safari).
fn takesOverflow(display: platform.LayoutDisplay, axes: [2]LayoutStyle.Overflow) bool {
    return switch (display.box) {
        .normal => display.inner != .table or for (axes) |axis| {
            if (axis != .hidden and axis != .clip) break false;
        } else true,
        .internal => switch (display.internal) {
            .table_row_group, .table_header_group, .table_footer_group, .table_row, .table_column_group, .table_column => false,
            else => true,
        },
        .none, .contents => true,
    };
}

fn overflow(keyword: css.style_values.Keyword) LayoutStyle.Overflow {
    return switch (keyword) {
        .hidden => .hidden,
        .clip => .clip,
        .scroll => .scroll,
        .auto => .auto,
        else => .visible,
    };
}

/// A number that a layout may count with (platform.max_layout_length): no
/// longer than the longest length, and 0 for one that is no number (CSS Values 4
/// 10.9.2).
fn bounded(value: f64) f64 {
    if (std.math.isNan(value)) return 0;
    return std.math.clamp(value, -platform.max_layout_length, platform.max_layout_length);
}

/// A computed length's px (0 for anything else).
fn px(value: Value) f64 {
    return switch (value) {
        .length => |l| if (l.unit == .px) bounded(l.value) else 0,
        .number => |n| bounded(n),
        else => 0,
    };
}

/// The containment active on a box (CSS Contain 2 2): `contain`'s, what
/// content-visibility turns on (layout, style and paint, and size while it
/// hides the contents; section 4) and what a size query container has
/// (style, and size or inline-size; CSS Conditional 5 5.1) - each where the
/// box can have it, by the lists that end sections 3.1 to 3.5. Blink's
/// ComputedStyle::EffectiveContainment is the same union, and its
/// ShouldApplyAnyContainment, which StyleResolver::ShouldStopBodyPropagation
/// asks, has the same lists.
const Containment = struct {
    size: LayoutStyle.SizeContainment = .none,
    paint: bool = false,
    layout: bool = false,
    style: bool = false,
    any: bool = false,

    fn of(computed: Read, display: platform.LayoutDisplay) Containment {
        // No principal box: no containment.
        if (display.box == .none or display.box == .contents) return .{};
        const contain = computed.get(.contain).containment;
        const container = if (computed.hasOwn(.container_type)) css.container_values.sizeType(computed.get(.container_type)) else null;
        const visibility = computed.keyword(.content_visibility);
        const is_inline = display.box == .normal and display.outer == .inline_ and display.inner == .flow;
        // An internal table box (a caption is none) or an internal ruby box.
        const is_internal = display.box == .internal and display.internal != .table_caption;
        const is_table = display.box == .normal and display.inner == .table;
        const is_styled = contain.style or container != null;
        var result: Containment = .{ .style = is_styled, .any = is_styled };
        if (!is_inline and !is_internal and !is_table) {
            if (contain.size == .size or container == .size or visibility == .hidden) {
                result.size = .size;
            } else if (contain.size == .inline_size or container == .inline_size) {
                result.size = .inline_size;
            }
            // CSS Contain 2 4: `auto` and `hidden` turn on layout, style and
            // paint containment.
            if (visibility != .visible) {
                result.paint = true;
                result.layout = true;
                result.style = true;
                result.any = true;
            }
            if (result.size != .none) result.any = true;
        }
        if ((contain.layout or contain.paint) and !is_inline and (!is_internal or display.internal == .table_cell)) {
            result.any = true;
            if (contain.paint) result.paint = true;
            if (contain.layout) result.layout = true;
        }
        return result;
    }
};

/// A computed `overflow-clip-margin` (CSS Overflow 3 3.2): an edge of the
/// box and a length, its initial value the padding edge itself.
fn clipEdge(value: Value, out: *LayoutStyle) void {
    if (value != .box_numeric) return;
    out.overflow_clip_box = switch (value.box_numeric.kind) {
        .clip_content => .content_box,
        .clip_border => .border_box,
        .clip_padding, .max_lines_auto => .padding_box,
    };
    const margin = value.box_numeric.number;
    if (margin == .literal and margin.literal.unit == .px) out.overflow_clip_margin = @floatCast(bounded(margin.literal.value));
}

/// `letter-spacing` or `word-spacing`: "percentages: relative to the used font size" (CSS Text 4 8.1, 8.2). (A sum of both kinds is `fill`'s to work out.)
fn spacingOf(value: Value, font_size: f64) f64 {
    return if (value == .length and value.length.unit == .percent) bounded(value.length.value / 100 * font_size) else px(value);
}

/// CSS Text 4 8.4. (`punctuation` alone is of French, which nothing here spaces yet, and `auto` is the user agent's to choose.)
fn autospaceOf(value: Value) platform.LayoutAutospace {
    var out: platform.LayoutAutospace = .{};
    const words: []const Value = switch (value) {
        .keyword => &.{value},
        .text_values => |list| list.items,
        else => &.{},
    };
    for (words) |word| if (word == .keyword) switch (word.keyword) {
        .normal, .auto => out = .{ .alpha = true, .numeric = true },
        .ideograph_alpha => out.alpha = true,
        .ideograph_numeric => out.numeric = true,
        else => {},
    };
    return out;
}

/// What `string`, a computed `hyphenate-character` with the quotes around it, says: as many whole letters of it as there is room for.
fn hyphenText(allocator: std.mem.Allocator, string: []const u8, out: []u8) std.mem.Allocator.Error!u8 {
    if (string.len < 2) return 0;
    const shown = try css.tokenizer.decode(allocator, string[1 .. string.len - 1]);
    defer allocator.free(shown);
    var len = @min(shown.len, out.len);
    while (len != 0 and len < shown.len and shown[len] & 0xC0 == 0x80) len -= 1;
    @memcpy(out[0..len], shown[0..len]);
    return @intCast(len);
}

/// A computed `contain-intrinsic-width` or `-height` (CSS Sizing 4 5.1):
/// none, a length, or `auto` and a length (or none): the length in px, -1
/// for none.
fn containIntrinsic(value: Value) f64 {
    const length = switch (value) {
        .text_values => |list| if (list.items.len == 2) list.items[1] else return -1,
        else => value,
    };
    return switch (length) {
        .length => |l| if (l.unit == .px) bounded(l.value) else -1,
        .number => |n| bounded(n),
        else => -1,
    };
}

/// The most tracks that an axis of a grid has here (CSS Grid 2 5.4, "UAs may clamp the
/// possible size of the implicit grid"): lines 10,000 and -10,000 are among its lines,
/// as in Gecko (nsGridContainerFrame's kMaxLine).
const most_tracks = 10_000;

/// A grid container's tracks, their lines and its areas (CSS Grid 2 7), and what it
/// aligns its items and its tracks by.
fn gridContainer(computed: Read, calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    try alignsContents(computed, calculations, out);
    const columns = computed.get(.grid_template_columns);
    const rows = computed.get(.grid_template_rows);
    const areas = computed.get(.grid_template_areas);
    const flow = computed.get(.grid_auto_flow);
    const auto_columns = computed.get(.grid_auto_columns);
    const auto_rows = computed.get(.grid_auto_rows);
    var grid: platform.LayoutGrid = .{
        .columns = try tracksOf(if (isNoSubgrid(computed, columns)) .{ .keyword = .none } else columns, auto_columns, calculations),
        .rows = try tracksOf(if (isNoSubgrid(computed, rows)) .{ .keyword = .none } else rows, auto_rows, calculations),
    };
    if (flow == .grid_flow) {
        grid.by_columns = flow.grid_flow.column;
        grid.dense = flow.grid_flow.dense;
    }
    if (areas == .grid_areas) try areasOf(areas.grid_areas, calculations.grids, &grid);
    if (computed.display().lanes) try lanesOf(computed, calculations, columns == .grid_tracks, rows == .grid_tracks, out.font_size, &grid);
    if (std.meta.eql(grid, .{})) return;
    const kept = try calculations.grids.create(platform.LayoutGrid);
    kept.* = grid;
    out.grid = kept;
    // (The gap of a subgrid that says none is that of the grid around: CSS Grid 2 9.)
    if (kept.columns.subgrid or kept.rows.subgrid) {
        if (computed.get(.column_gap) == .keyword) out.column_gap = .{};
        if (computed.get(.row_gap) == .keyword) out.row_gap = .{};
    }
}

/// CSS Grid 2 9: "If there is no parent grid, or if the grid container is otherwise forced to establish an independent formatting context [...], the used value is the initial value, none".
fn isNoSubgrid(computed: Read, template: Value) bool {
    return template == .grid_tracks and template.grid_tracks.subgrid and computed.style.flags.subgrid_ineligible;
}

/// Grid 3 2.3: which way the lanes of a grid lanes container go. "If grid-template-columns is none and grid-template-rows is not none", the block axis has the tracks, else the inline one.
fn lanesOf(computed: Read, calculations: Calculations, has_columns: bool, has_rows: bool, em: f64, grid: *platform.LayoutGrid) std.mem.Allocator.Error!void {
    grid.lanes = if (!has_columns and has_rows) .rows else .columns;
    const direction = computed.get(.grid_lanes_direction);
    const words: []const css.style_values.Keyword = switch (direction) {
        .keyword => |*word| word[0..1],
        .decoration_keywords => |*words| words.items[0..words.count],
        else => &.{},
    };
    for (words) |word| switch (word) {
        .column => grid.lanes = .columns,
        .row => grid.lanes = .rows,
        .fill_reverse => grid.fill_reverse = true,
        .track_reverse => grid.track_reverse = true,
        else => {},
    };
    // (`grid-auto-flow: dense` is what packed them in the draft before.)
    grid.packs = computed.keyword(.grid_lanes_pack) == .dense or grid.dense;
    const tolerance = computed.get(.fit_tolerance);
    grid.tolerance = switch (tolerance) {
        // 4.2: "normal: resolves to a used value of 1em".
        .keyword => |word| if (word == .infinite) .{ .kind = .none } else .fixed(em),
        else => try calculations.size(tolerance),
    };
}

fn tracksOf(template: Value, automatic: Value, calculations: Calculations) std.mem.Allocator.Error!platform.LayoutTracks {
    var out: platform.LayoutTracks = .{};
    const grids = calculations.grids;
    var tracks: std.ArrayList(platform.LayoutTrack) = .empty;
    var names: std.ArrayList(platform.LayoutLineName) = .empty;
    if (template == .grid_tracks and template.grid_tracks.subgrid) {
        try subgridNames(template.grid_tracks.items, grids, &names, &out);
    } else if (template == .grid_tracks) {
        const list = template.grid_tracks;
        for (list.items) |item| switch (item) {
            .names => |own| for (own) |line_name| try names.append(grids, .{ .name = nameOf(line_name, ""), .line = @intCast(tracks.items.len) }),
            .track => |track| if (tracks.items.len < most_tracks) try tracks.append(grids, try trackOf(track, calculations)),
            .repeat => |repeat| {
                const times: usize = switch (repeat.count) {
                    .integer => |count| @trunc(std.math.clamp(count.number(), 1, most_tracks)),
                    .auto_fill, .auto_fit => once: {
                        out.repeat_first = @intCast(tracks.items.len);
                        out.fits = repeat.count == .auto_fit;
                        break :once 1;
                    },
                };
                const fills = repeat.count != .integer;
                for (0..times) |_| {
                    if (tracks.items.len >= most_tracks) break;
                    for (repeat.items) |repeated| switch (repeated) {
                        .names => |own| for (own) |line_name| try names.append(grids, .{ .name = nameOf(line_name, ""), .line = @intCast(tracks.items.len), .repeated = fills }),
                        .track => |track| if (tracks.items.len < most_tracks) try tracks.append(grids, try trackOf(track, calculations)),
                        .repeat => {},
                    };
                }
                if (fills) out.repeat_count = @as(u32, @intCast(tracks.items.len)) - out.repeat_first;
            },
        };
    }
    if (tracks.items.len != 0) out.tracks = tracks.items.ptr;
    out.track_count = @intCast(tracks.items.len);
    if (names.items.len != 0) out.names = names.items.ptr;
    out.name_count = @intCast(names.items.len);
    if (automatic == .grid_tracks) {
        var implicit: std.ArrayList(platform.LayoutTrack) = .empty;
        for (automatic.grid_tracks.items) |item| if (item == .track) try implicit.append(grids, try trackOf(item.track, calculations));
        if (implicit.items.len != 0) out.automatic = implicit.items.ptr;
        out.automatic_count = @intCast(implicit.items.len);
    }
    return out;
}

/// 9: the names of a subgrid's lines, a list for each: `repeat()` has no tracks there.
fn subgridNames(items: []const css.grid_tracks.Item, grids: std.mem.Allocator, names: *std.ArrayList(platform.LayoutLineName), out: *platform.LayoutTracks) std.mem.Allocator.Error!void {
    out.subgrid = true;
    var line: u32 = 0;
    for (items) |item| switch (item) {
        .names => |own| {
            for (own) |line_name| try names.append(grids, .{ .name = nameOf(line_name, ""), .line = line });
            line += 1;
        },
        .track => {},
        .repeat => |repeat| {
            const fills = repeat.count != .integer;
            const times: usize = switch (repeat.count) {
                .integer => |count| @trunc(std.math.clamp(count.number(), 1, most_tracks)),
                .auto_fill, .auto_fit => 1,
            };
            if (fills) out.repeat_first = line;
            for (0..times) |_| {
                if (line >= most_tracks) break;
                for (repeat.items) |repeated| if (repeated == .names) {
                    for (repeated.names) |line_name| try names.append(grids, .{ .name = nameOf(line_name, ""), .line = line, .repeated = fills });
                    line += 1;
                };
            }
            if (fills) out.repeat_count = line - out.repeat_first;
        },
    };
    out.subgrid_lines = line - out.repeat_count;
}

fn trackOf(track: css.grid_tracks.Track, calculations: Calculations) std.mem.Allocator.Error!platform.LayoutTrack {
    switch (track) {
        .breadth => |breadth| {
            if (flexOf(breadth)) |flex| return .{ .max = .{ .kind = .none }, .flex = flex, .kind = .flexible };
            const size = try breadthOf(breadth, calculations);
            return .{ .min = size, .max = size };
        },
        .minmax => |both| {
            const min = try breadthOf(both.min, calculations);
            if (flexOf(both.max)) |flex| return .{ .min = min, .max = .{ .kind = .none }, .flex = flex, .kind = .flexible };
            return .{ .min = min, .max = try breadthOf(both.max, calculations) };
        },
        .fit_content => |limit| return .{ .max = try scalarOf(limit, calculations), .kind = .fit_content },
    }
}

fn flexOf(breadth: css.grid_tracks.Breadth) ?f64 {
    if (breadth != .numeric or !breadth.numeric.flex) return null;
    return @max(0, breadth.numeric.scalar.number());
}

fn breadthOf(breadth: css.grid_tracks.Breadth, calculations: Calculations) std.mem.Allocator.Error!LayoutLength {
    return switch (breadth) {
        .intrinsic => |keyword| .{ .kind = switch (keyword) {
            .auto => .auto,
            .min_content => .min_content,
            .max_content => .max_content,
        } },
        .numeric => |numeric| scalarOf(numeric.scalar, calculations),
    };
}

fn scalarOf(scalar: css.grid_tracks.Scalar, calculations: Calculations) std.mem.Allocator.Error!LayoutLength {
    return switch (scalar) {
        .numeric => |n| switch (n.unit) {
            .percent => LayoutLength.percentage(bounded(n.value)),
            else => LayoutLength.fixed(bounded(n.value * calculations.zoom)),
        },
        .calculation => |expression| calculations.calculated(expression.root),
    };
}

fn areasOf(template: *const css.grid_tracks.Areas, grids: std.mem.Allocator, out: *platform.LayoutGrid) std.mem.Allocator.Error!void {
    out.area_columns = @intCast(@min(template.columns, most_tracks));
    out.area_rows = @intCast(@min(template.rows.len, most_tracks));
    var areas: std.ArrayList(platform.LayoutGrid.Area) = .empty;
    for (template.rows[0..out.area_rows], 0..) |row, y| {
        var cells = std.mem.tokenizeScalar(u8, row, ' ');
        var x: u32 = 0;
        while (cells.next()) |cell| : (x += 1) {
            if (cell[0] == '.' or x >= out.area_columns) continue;
            const start = nameOf(cell, "-start");
            const area = for (areas.items) |*known| {
                if (known.start_name == start) break known;
            } else new: {
                const new = try areas.addOne(grids);
                new.* = .{ .start_name = start, .end_name = nameOf(cell, "-end"), .first_column = x, .last_column = x + 1, .first_row = @intCast(y), .last_row = @intCast(y + 1) };
                break :new new;
            };
            area.last_column = @max(area.last_column, x + 1);
            area.last_row = @max(area.last_row, @as(u32, @intCast(y + 1)));
        }
    }
    if (areas.items.len != 0) out.areas = areas.items.ptr;
    out.area_count = @intCast(areas.items.len);
}

/// What a box says of its place in a grid (CSS Grid 2 8.3), whether it is in one or not.
fn gridItem(computed: Read, calculations: Calculations, out: *LayoutStyle) std.mem.Allocator.Error!void {
    if (!computed.hasOwn(.grid_row_start) and !computed.hasOwn(.grid_row_end) and !computed.hasOwn(.grid_column_start) and !computed.hasOwn(.grid_column_end)) return;
    const placement: platform.LayoutPlacement = .{
        .row_start = lineOf(computed.get(.grid_row_start), "-start"),
        .row_end = lineOf(computed.get(.grid_row_end), "-end"),
        .column_start = lineOf(computed.get(.grid_column_start), "-start"),
        .column_end = lineOf(computed.get(.grid_column_end), "-end"),
    };
    if (std.meta.eql(placement, .{})) return;
    const kept = try calculations.grids.create(platform.LayoutPlacement);
    kept.* = placement;
    out.placement = kept;
}

fn lineOf(value: Value, edge: []const u8) platform.LayoutPlacement.Line {
    if (value != .grid_line) return .{};
    const line = value.grid_line;
    return .{
        .kind = if (line.span) .span else .line,
        .count = if (line.count) |count| switch (count) {
            .integer => |integer| integer,
            // (What it is made of is not known before the used value.)
            .calculation => 1,
        } else 0,
        .name = if (line.name.len == 0) 0 else nameOf(line.name, ""),
        .edge = if (line.name.len == 0 or line.span) 0 else nameOf(line.name, edge),
    };
}

/// `anchor-name`, `anchor-scope` and `position-anchor` (CSS Anchor Positioning 1 2), with `questions`, for a style that says one of them.
fn anchorsOf(computed: Read, grids: std.mem.Allocator, questions: []const platform.LayoutAnchors.Question, out: *LayoutStyle) std.mem.Allocator.Error!void {
    var anchors: platform.LayoutAnchors = .{ .questions = questions.ptr, .question_count = @intCast(questions.len) };
    const names = try anchorNames(grids, computed.get(.anchor_name));
    anchors.names = names.ptr;
    anchors.name_count = @intCast(names.len);
    const scope = computed.get(.anchor_scope);
    const scopes = try anchorNames(grids, scope);
    anchors.scopes = scopes.ptr;
    anchors.scope_count = @intCast(scopes.len);
    if (out.position == .absolute or out.position == .fixed) switch (computed.get(.position_anchor)) {
        .keyword => |keyword| anchors.default = switch (keyword) {
            // "If position-area is none, behaves as none. Otherwise, behaves as auto."
            .normal => if (isNone(computed.get(.position_area))) .none else .auto,
            .auto => .auto,
            .match_parent => .match_parent,
            else => .none,
        },
        .text => |its| {
            anchors.default = .named;
            anchors.default_name = .{ .name = nameOf(its.bytes, "") };
        },
        .scoped_name => |its| {
            anchors.default = .named;
            anchors.default_name = .{ .name = nameOf(its.name.bytes, ""), .tree = its.scope.serial };
        },
        else => {},
    };
    const sight = computed.get(.position_visibility).position_visibility;
    anchors.sight = .{ .anchor_valid = sight.anchor_valid, .anchor_visible = sight.anchor_visible, .no_overflow = sight.no_overflow };
    if (computed.get(.position_area) == .position_area and anchors.default != .none) {
        const area = computed.get(.position_area).position_area;
        anchors.area = .of(area.first.name(), area.second.name());
    }
    if (computed.get(.position_try_fallbacks) == .try_fallbacks and (out.position == .absolute or out.position == .fixed)) {
        var options: std.ArrayList(platform.LayoutAnchors.Option) = .empty;
        for (computed.get(.position_try_fallbacks).try_fallbacks.list.options) |option| switch (option) {
            .area => |area| try options.append(grids, .{ .area = .of(area.computed().first.name(), area.computed().second.name()) }),
            .named => |named| {
                // (The style by a rule is the element's to know: `rulesOfAnchors`.)
                var its: platform.LayoutAnchors.Option = .{ .tactic_count = named.count, .is_none = named.name != null };
                for (named.tactics[0..named.count], its.tactics[0..named.count]) |tactic, *to| to.* = switch (tactic) {
                    inline else => |one| @field(platform.LayoutAnchors.Tactic, @tagName(one)),
                };
                try options.append(grids, its);
            },
        };
        anchors.options = options.items.ptr;
        anchors.option_count = @intCast(options.items.len);
        anchors.order = switch (computed.keyword(.position_try_order)) {
            .most_width => .most_width,
            .most_height => .most_height,
            .most_block_size => .most_block_size,
            .most_inline_size => .most_inline_size,
            else => .normal,
        };
    }
    if (std.meta.eql(anchors, .{ .options = anchors.options, .names = anchors.names, .scopes = anchors.scopes, .questions = anchors.questions })) return;
    const kept = try grids.create(platform.LayoutAnchors);
    kept.* = anchors;
    out.anchors = kept;
}

/// The names of a list as they are written, and the number of each.
fn anchorNames(grids: std.mem.Allocator, value: Value) std.mem.Allocator.Error![]const platform.LayoutAnchors.Name {
    const said, const tree: u64 = switch (value) {
        .text => |its| .{ its.bytes, 0 },
        .scoped_name => |its| .{ its.name.bytes, its.scope.serial },
        // (`anchor-scope: all`.)
        .keyword => |keyword| if (keyword == .all) .{ "all", 0 } else return &.{},
        else => return &.{},
    };
    var out: std.ArrayList(platform.LayoutAnchors.Name) = .empty;
    // (A comma in a name is written with a backslash before it, and no space behind it is without one.)
    var each = std.mem.splitSequence(u8, said, ", ");
    while (each.next()) |one| try out.append(grids, .{ .name = if (std.mem.eql(u8, one, "all")) 0 else nameOf(one, ""), .tree = tree });
    return out.items;
}

/// The number that a name of a line or of an anchor has (platform.LayoutGrid, platform.LayoutAnchors): its hash.
fn nameOf(line_name: []const u8, edge: []const u8) u64 {
    var hasher = std.hash.Wyhash.init(0x67726964);
    hasher.update(line_name);
    hasher.update(edge);
    return @max(1, hasher.final());
}

/// The <length-percentage> `value`'s used px where percentages are of `basis`;
/// 0 for a keyword.
pub fn usedLength(allocator: std.mem.Allocator, value: Value, basis: f64) f64 {
    var steps: std.ArrayList(platform.LayoutStep) = .empty;
    defer steps.deinit(allocator);
    const calculations: Calculations = .{ .steps = &steps, .allocator = allocator, .grids = allocator };
    const length = calculations.size(value) catch return 0;
    if (length.kind != .length) return 0;
    if (length.step_count == 0) return bounded(length.px + length.percent / 100 * basis);
    return bounded(calculation.evaluate(steps.items, basis));
}

/// The same of a number in a list of values, computed.
pub fn usedNumber(allocator: std.mem.Allocator, number: css.numeric_values.Number, basis: f64) f64 {
    return switch (number) {
        .literal => |n| bounded(if (n.unit == .percent) n.value / 100 * basis else n.value),
        .calculation => |expression| usedLength(allocator, .{ .calculation = expression }, basis),
    };
}

/// Where the steps of a style's calculations go (LayoutStyle.steps).
pub const Calculations = struct {
    steps: *std.ArrayList(platform.LayoutStep),
    allocator: std.mem.Allocator,
    /// Where a style's grid goes, and its place in one (LayoutStyle.grid, `placement`): an
    /// arena, which lets it go before the next style.
    grids: std.mem.Allocator,
    /// How many times as large each length is used (`zoomOf`). A percentage is of something that is as large already.
    zoom: f64 = 1,
    /// Where what its lengths ask of anchors goes; null for a box that has none (`fill`).
    questions: ?*std.ArrayList(platform.LayoutAnchors.Question) = null,

    const Error = std.mem.Allocator.Error;

    /// `size` of a value that is `initial` where it is "invalid at computed-value time": an `anchor()` or an `anchor-size()` that no box can answer, with
    /// nothing said for that.
    fn sizeOr(self: Calculations, value: Value, initial: LayoutLength) Error!LayoutLength {
        const out = try self.size(value);
        return if (value == .calculation and out.kind == .auto) initial else out;
    }

    /// A computed size, margin, padding, inset or other <length-percentage>.
    fn size(self: Calculations, value: Value) Error!LayoutLength {
        return switch (value) {
            .length => |l| switch (l.unit) {
                .px => LayoutLength.fixed(bounded(l.value * self.zoom)),
                .percent => LayoutLength.percentage(bounded(l.value)),
                else => .{},
            },
            .number => |n| LayoutLength.fixed(bounded(n * self.zoom)),
            .keyword => |k| switch (k) {
                .none => .{ .kind = .none },
                .min_content => .{ .kind = .min_content },
                .max_content => .{ .kind = .max_content },
                .fit_content => .{ .kind = .fit_content },
                .stretch => .{ .kind = .stretch },
                else => .{},
            },
            .calculation => |expression| self.calculated(expression.root),
            // `fit-content()` (CSS Sizing 4 4.3).
            .sizing_function => |function| fitting: {
                var said = try self.size(function.argument);
                said.says_room = said.kind == .length;
                said.kind = .fit_content;
                break :fitting said;
            },
            else => .{},
        };
    }

    /// CSS Values 4 10.11: what a calculation computes to is its simplified
    /// tree (10.10.1). A sum of a length and a percentage is a LayoutLength;
    /// any other, `min(100%, 300px)`, is steps.
    fn calculated(self: Calculations, root: *const css.math_values.Node) Error!LayoutLength {
        var list: calculation.List = .begin(self.steps, self.allocator);
        var has_percent = false;
        self.write(&list, root, &has_percent) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // It has something that no style and no size says (an anchor of a box that has none), or
            // more than any page writes: as `auto`.
            error.Unknown, error.TooDeep => {
                dropping.from(&self.steps, list.start);
                return .{};
            },
        };
        const made = list.made();
        if (made.len == 1 and made[0].kind == .value or !has_percent) {
            const sum: platform.LayoutStep = if (made.len == 1) made[0] else .{ .px = calculation.evaluate(made, 0) };
            dropping.from(&self.steps, list.start);
            // CSS Values 4 10.9.2: "Any operation with at least one NaN argument
            // produces NaN", infinity less infinity does, and NaN is "censored
            // into a zero value".
            if (std.math.isNan(sum.px + sum.percent)) return .{ .kind = .length, .has_percent = has_percent };
            return .{ .kind = .length, .has_percent = has_percent, .px = bounded(sum.px), .percent = bounded(sum.percent) };
        }
        const last = std.math.maxInt(u16);
        if (self.steps.items.len > last) {
            dropping.from(&self.steps, list.start);
            return .{};
        }
        return .{ .kind = .length, .has_percent = true, .first_step = @intCast(list.start), .step_count = @intCast(made.len) };
    }

    /// The steps of `node`, whose lengths are px by now.
    fn write(self: Calculations, list: *calculation.List, node: *const css.math_values.Node, has_percent: *bool) (calculation.List.Error || error{Unknown})!void {
        const zoom = self.zoom;
        switch (node.tag) {
            .numeric => switch (node.numeric.unit) {
                .percent => {
                    has_percent.* = true;
                    try list.value(0, node.numeric.value);
                },
                // The unit that its kind is counted in, or none.
                .px => try list.value(node.numeric.value * zoom, 0),
                .number, .deg, .s, .hz, .dppx => try list.value(node.numeric.value, 0),
                else => return error.Unknown,
            },
            .negate, .invert => {
                try self.write(list, node.children[0], has_percent);
                try if (node.tag == .negate) list.negate() else list.invert();
            },
            .sum, .product, .min, .max => for (node.children, 0..) |child, i| {
                try self.write(list, child, has_percent);
                if (i > 0) try switch (node.tag) {
                    .sum => list.add(),
                    .product => list.multiply(),
                    .min => list.compare(.min),
                    else => list.compare(.max),
                };
            },
            .clamp => {
                for (node.children) |child| try self.write(list, child, has_percent);
                try list.clamp();
            },
            .function => {
                const options: calculation.Options = .{ .rounding = node.rounding, .degrees = node.children[0].typ.is(.angle), .no_clamp = node.no_clamp };
                for (node.children, 0..) |child, i| {
                    try self.write(list, child, has_percent);
                    // hypot() takes any number, two at a time.
                    if (node.function_kind == .hypot and (i > 0 or node.children.len == 1)) try list.call(.hypot, options, @min(2, node.children.len));
                }
                if (node.function_kind != .hypot) try list.call(node.function_kind, options, @intCast(node.children.len));
            },
            .anchor => {
                const asks = &node.anchor;
                const instead: ?*const css.math_values.Node = if (asks.fallback) node.children[node.children.len - 1] else null;
                // "If any of these conditions are false, the anchor() function computes to its specified fallback value": it is no absolutely positioned box's.
                if (instead) |its| try self.write(list, its, has_percent);
                const questions = self.questions orelse return if (instead == null) error.Unknown;
                var question: platform.LayoutAnchors.Question = .{ .what = if (asks.side) |side| switch (side) {
                    .start, .end, .center => .part,
                    inline else => |its| @field(platform.LayoutAnchors.Question.What, @tagName(its)),
                } else if (asks.size) .size else .part };
                question.part = if (asks.side) |side| (switch (side) {
                    .end => 1,
                    .center => 0.5,
                    else => 0,
                }) else if (asks.percentage) partOf(node.children[0]) orelse return error.Unknown else 0;
                if (asks.name.len != 0) {
                    const written = try css.serialize.serializeIdentifier(self.grids, asks.name);
                    question.name = .{ .name = nameOf(written, ""), .tree = asks.tree };
                }
                try questions.append(self.grids, question);
                // (Nothing knows what it comes to but the layout, as what a percentage does.)
                has_percent.* = true;
                try list.ask(questions.items.len - 1, instead != null);
            },
            .random, .symbol, .sibling_index, .sibling_count => return error.Unknown,
        }
    }

    /// The percentage `node`, a number of 1 at the most and of 0 at the least for what lies in the anchor; null for one that is not known.
    fn partOf(node: *const css.math_values.Node) ?f64 {
        return if (node.tag == .numeric and node.numeric.unit == .percent) node.numeric.value / 100 else null;
    }
};

fn isNone(value: Value) bool {
    return value == .keyword and value.keyword == .none;
}

/// The family list up to the first generic family that every system has a font
/// for, and that one (LayoutStyle.font_family, font_generic). One that a system
/// may have none for is a name like any other. A name that there is no room for
/// any more is left out whole, and a shorter one behind it is not: a list that is
/// longer than the room names fonts of its page first, one for each script, and
/// then those that every system has.
fn fontFamilies(value: Value, out: *LayoutStyle) void {
    out.font_family_len = 0;
    out.font_generic = .none;
    if (value != .font_family) return;
    var len: usize = 0;
    for (value.font_family.items) |item| {
        const family = switch (item) {
            .generic => |generic| if (generic.isEverywhere()) {
                out.font_generic = @import("style/font_figures.zig").layoutGeneric(generic);
                break;
            } else generic.name(),
            .named => |named| named.name,
        };
        const comma = @intFromBool(len > 0);
        if (len + comma + family.len > out.font_family.len) continue;
        if (comma != 0) out.font_family[len] = ',';
        len += comma;
        for (family) |c| {
            out.font_family[len] = std.ascii.toLower(c);
            len += 1;
        }
    }
    out.font_family_len = @intCast(len);
}

/// CSS Sizing 4 aspect-ratio: `auto`, a ratio, or both.
fn aspectRatio(value: Value, out: *LayoutStyle) void {
    out.aspect_ratio_auto = true;
    out.aspect_ratio = 0;
    if (value != .text_values) return;
    var numbers: [2]f64 = .{ 0, 0 };
    var count: usize = 0;
    var auto = false;
    for (value.text_values.items) |item| switch (item) {
        .keyword => |k| if (k == .auto) {
            auto = true;
        },
        .number => |n| if (count < 2) {
            numbers[count] = n;
            count += 1;
        },
        else => {},
    };
    out.aspect_ratio_auto = auto;
    if (count == 2) out.aspect_ratio = bounded(ratioOf(numbers[0], numbers[1]));
    if (count == 1) out.aspect_ratio = bounded(ratioOf(numbers[0], 1));
}

/// `across` to `down`, or 0, which is no ratio, where that is a degenerate one: "if either number in the <ratio> is 0 or infinite" (CSS Values 4 5.7), with which `aspect-ratio` "behaves as auto" (CSS
/// Sizing 4 4.1). The numbers are of 32 bits: a larger one is the largest there is, as in Chrome 159, Firefox 162 and Safari 27.3, so that `1e300` alone is a ratio still; a smaller one is 0. What the two
/// make is looked at in the same way, and `1e300 / 1e-9` is none: so in Chrome and in Firefox, while Safari makes a longest length of it (GitHub #2340).
fn ratioOf(across: f64, down: f64) f64 {
    if (!(across > 0) or !(down > 0)) return 0;
    const own = [2]f64{ @min(across, std.math.floatMax(f32)), @min(down, std.math.floatMax(f32)) };
    for ([_]f64{ own[0], own[1], own[0] / own[1] }) |number| {
        const small: f32 = @floatCast(number);
        if (small == 0 or std.math.isInf(small)) return 0;
    }
    return own[0] / own[1];
}

/// A value unlike `v`: what the comparison must tell apart (it compares
/// values, never parses them).
fn otherValue(v: Value) Value {
    if (v == .keyword and v.keyword == .auto) return .{ .keyword = .none };
    return .{ .keyword = .auto };
}

test "every longhand the layout reads is compared at a resolution: a change of any one is a difference, a colour's none ([ruling relay1-a] 1)" {
    const base = try ComputedStyle.initial(std.testing.allocator);
    defer base.release();
    try std.testing.expect(!layoutValuesDiffer(base, base));
    inline for (layout_longhands) |l| {
        const other = try base.clone(std.testing.allocator);
        defer other.release();
        try other.set(l, otherValue(base.get(l)));
        if (!layoutValuesDiffer(base, other)) {
            std.debug.print("layoutValuesDiffer misses {t}\n", .{l});
            return error.TestUnexpectedResult;
        }
    }
    inline for (.{ .color, .background_color, .border_top_color, .outline_color, .text_decoration_line }) |l| {
        const other = try base.clone(std.testing.allocator);
        defer other.release();
        try other.set(l, otherValue(base.get(l)));
        try std.testing.expect(!layoutValuesDiffer(base, other));
    }
}

test "a layout reads no group of values for what formulas alone have: each that it reads is a word in the key of every element's style" {
    const own = [_]Longhand{ .math_style, .math_shift };
    for (own) |longhand| {
        const group = css.computed_style.groups.location[@backingInt(longhand)].group;
        try std.testing.expect(for (layout_longhands) |other| {
            if (std.mem.indexOfScalar(Longhand, &own, other) == null and css.computed_style.groups.location[@backingInt(other)].group == group) break true;
        } else false);
    }
}
