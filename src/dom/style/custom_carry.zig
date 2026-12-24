//! A custom property's new value, taken down the flat tree to the styles that do
//! not read it (GitHub #1043).
//!
//! CSS Variables 1 §2: a custom property is inherited, so a script that writes one
//! on `:root` - the pointer's place, a scroll position, a theme's colour - gives
//! every element of the page another computed value. Nearly none of them reads it.
//! The style engine says what a style read of its parent's (custom_reads.zig): an
//! element whose style comes out with other custom properties, and with nothing
//! else that a child reads, keeps its serial, and `carry` walks what is below it.
//! A style that read none of the names that changed stands: the record it has from
//! its parent is another one now, and that is all that changes. One that read a name,
//! or whose transitions or effects ask for what is not known, is marked: its next read,
//! or the next update, resolves it, and what it makes of the value is taken down from
//! there. So an element is looked at once, by the walk
//! of the nearest one above it that was resolved.
//!
//! Blink gives an element its parent's variables in place of a cascade where it
//! neither refers to a custom property nor declares one, below one of which the same
//! holds (Element::PropagateInheritedProperties, core/dom/element.cc;
//! StyleRecalcChange::kIndependentInherit), and WebKit does so for a few properties
//! that are not custom ones (ResolutionType::FastPathInherit,
//! style/StyleTreeResolver.cpp). Both make each element another style. Here a style is
//! its element's own (matched_properties_cache.zig hands out clones), and it takes the
//! record in place, unless a caller reads it now.
//!
//! Debug builds compute each style that took a value again and compare the two
//! (`Job.check`).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const css = @import("css");
const invariant = @import("invariant");
const engine = @import("engine.zig");
const element_style = @import("element_style.zig");
const invalidation = @import("invalidation.zig");
const slot_helpers = @import("../slot_helpers.zig");
const tree_helpers = @import("../tree_helpers.zig");
const NodeBase = @import("../node_base.zig").NodeBase;

const ComputedStyle = css.computed_style.ComputedStyle;
const CustomProperties = css.custom_properties.CustomProperties;
const ElementStyle = element_style.ElementStyle;
const Cached = element_style.Cached;

const checked = builtin.mode == .debug;

pub const Job = struct {
    allocator: Allocator,
    /// The document of the elements: its layout reads the marked ones again.
    document: *NodeBase,
    /// What the styles are read under.
    key: element_style.Key,
    /// The names that have another value, by their hashes, in order.
    names: []const u32,
    /// The styles that read one of them, by their numbers.
    reading: css.custom_reads.Reading,
    /// Debug builds: compares a style that took a value with what its rules and
    /// its cascade make of it below `parent`.
    check: if (checked) Check else void,
    /// The styles, pseudo-elements' too, that took a value.
    carried: usize = 0,

    pub const Check = struct {
        context: *anyopaque,
        style: *const fn (context: *anyopaque, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, style: *const ComputedStyle, parent: *const ComputedStyle) void,
    };

    /// Whether `cached`, whose element has its custom properties from a style with `old`
    /// and is to have them from one with `new`, has to be resolved again.
    ///
    /// A record of the element's own is one over its parent's, or, where that has few
    /// (CustomProperties.create), one with a copy of them. An entry with the parent's old
    /// value is such a copy: a declaration that comes out as the parent's value is what
    /// the style read (custom_reads.zig). Another value is the element's own, and stays,
    /// unless it is the parent's from here on: the next time it could not be told from a
    /// copy.
    fn reads(self: *const Job, cached: *const Cached, old: ?*CustomProperties, new: ?*CustomProperties) bool {
        const style = cached.style;
        if (self.reading.has(style.custom_reads) or cached.base != null) return true;
        if (style.custom == old or CustomProperties.eql(style.custom, old)) return false;
        const record = style.custom orelse return true;
        for (self.names) |hash| for (record.placesOf(hash)) |place| {
            const entry = &record.entries[place];
            if (!holds(old, entry) and holds(new, entry)) return true;
        };
        return false;
    }

    /// `cached`, which does not read a name that changed, has its custom properties
    /// from a style with `new` in place of `old`.
    fn give(self: *Job, cached: *Cached, old: ?*CustomProperties, new: ?*CustomProperties) Allocator.Error!void {
        const has = cached.style.custom;
        const record = if (has == old or CustomProperties.eql(has, old)) retained(new) else try self.over(new, has.?, old);
        errdefer if (record) |r| r.release();
        // What a caller holds stays as it is for it.
        if (cached.style.refs != 1) {
            const own = try cached.style.clone(cached.style.allocator);
            cached.style.release();
            cached.style = own;
        }
        cached.style.custom = record;
        if (has) |r| r.release();
        self.carried += 1;
    }

    /// What `own`, an element's record over `old`, is over `new`: retained.
    fn over(self: *const Job, new: ?*CustomProperties, own: *CustomProperties, old: ?*CustomProperties) Allocator.Error!?*CustomProperties {
        var copies: usize = 0;
        for (self.names) |hash| for (own.placesOf(hash)) |place| {
            copies += @intFromBool(holds(old, &own.entries[place]));
        };
        if (copies == 0) return try CustomProperties.create(own.allocator, new, own.entries);
        if (copies == own.entries.len) return retained(new);
        const entries = try self.allocator.alloc(CustomProperties.Entry, own.entries.len - copies);
        defer self.allocator.free(entries);
        var count: usize = 0;
        for (own.entries) |*entry| {
            if (std.mem.indexOfScalar(u32, self.names, entry.name.hash) != null and holds(old, entry)) continue;
            entries[count] = entry.*;
            count += 1;
        }
        invariant.assert(count == entries.len, @src());
        return try CustomProperties.create(own.allocator, new, entries);
    }

    /// Whether `record` answers the value of `entry` for its name.
    fn holds(record: ?*const CustomProperties, entry: *const CustomProperties.Entry) bool {
        const answer: CustomProperties.Lookup = if (record) |r| r.lookupHashed(entry.name.bytes, entry.name.hash) else .absent;
        return switch (answer) {
            .value => |value| if (entry.value) |own| value == own or value.eql(own) else false,
            .invalid, .absent => entry.value == null,
        };
    }

    fn retained(record: ?*CustomProperties) ?*CustomProperties {
        if (record) |r| r.retain();
        return record;
    }
};

/// An element whose children in the flat tree are looked at.
const Level = struct {
    /// The next one: its own children, or its shadow tree's.
    next: ?*NodeBase,
    /// Of a slot: the nodes assigned to it, which come after, and the next of them.
    assigned: []const slot_helpers.NodeRef = &.{},
    /// How many shadow trees the walk went into to come to the children in `next`.
    trees: u32,
    /// The serial that their styles have if they stand, and what those have from it.
    serial: u32 = 0,
    old: ?*CustomProperties = null,
    new: ?*CustomProperties = null,
    /// `old`, where the walk alone holds it.
    held: ?*CustomProperties = null,
    /// Debug builds: the element's style.
    style: if (checked) *const ComputedStyle else void = undefined,

    /// The children of `node`, or null when it has none.
    fn below(node: *NodeBase, trees: u32) ?Level {
        if (node.is_shadow_host) {
            const root = tree_helpers.shadowRootForHost(node) orelse return null;
            return .{ .next = root.firstChild() orelse return null, .trees = trees + 1 };
        }
        const next = node.firstChild();
        const assigned: []const slot_helpers.NodeRef = if (slot_helpers.slotState(node)) |slot| slot.assigned_nodes.items else &.{};
        return if (next == null and assigned.len == 0) null else .{ .next = next, .assigned = assigned, .trees = trees };
    }
};

/// Whether nothing in the flat tree is below `node`, an element.
pub fn isLeaf(node: *NodeBase) bool {
    return Level.below(node, 0) == null;
}

/// The levels that need no allocation.
const inline_levels = 16;

/// Every style below `from`, whose own comes out as `style`, has `style`'s custom
/// properties in place of `old`, or is marked to be resolved again. `serial` is what `from`
/// keeps. False when the elements below cannot all be told so: the caller moves the serial,
/// and each is resolved again, whatever it took here.
pub fn carry(job: *Job, from: *NodeBase, serial: u32, old: ?*CustomProperties, style: *const ComputedStyle) Allocator.Error!bool {
    var room: [inline_levels * @sizeOf(Level)]u8 align(@alignOf(Level)) = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&room, job.allocator);
    const lists = first.allocator();
    var levels: std.ArrayList(Level) = .empty;
    defer {
        for (levels.items) |*level| if (level.held) |record| record.release();
        levels.deinit(lists);
    }
    var top = Level.below(from, 0) orelse return true;
    top.serial = serial;
    top.old = old;
    top.new = style.custom;
    if (checked) top.style = style;
    try levels.append(lists, top);
    while (levels.items.len != 0) {
        const at = &levels.items[levels.items.len - 1];
        var trees = at.trees;
        const child = at.next orelse assigned: {
            if (at.assigned.len == 0) {
                if (at.held) |record| record.release();
                levels.items.len -= 1;
                continue;
            }
            // A slot of the tree that `from` is in takes a child of that tree's host,
            // which no mark below `from` leads an update to.
            if (trees == 0) return false;
            trees -= 1;
            const ref = at.assigned[0];
            at.assigned = at.assigned[1..];
            break :assigned ref.get() orelse continue;
        };
        if (child == at.next) at.next = child.next_sibling;
        if (child.node_type != NodeBase.ELEMENT_NODE or !child.child_facts.styled) continue;
        const state = element_style.existingOfNode(child) orelse continue;
        const cached = if (state.cached) |*c| c else continue;
        // Resolved again when it is read, and so is what has its values from it.
        if (cached.@"volatile" or cached.parent_serial != at.serial or !cached.validFor(job.key, cached.deps.was_focused)) continue;
        if (job.reads(cached, at.old, at.new) or engine.childrenInheritFromPicker(child)) {
            if (!invalidation.markReader(child, state, job.document, from)) return false;
            continue;
        }
        const was = cached.style.custom;
        const held = if (was == at.old) null else was;
        if (held) |record| record.retain();
        var owed = held;
        defer if (owed) |record| record.release();
        try job.give(cached, at.old, at.new);
        if (checked) job.check.style(job.check.context, child, state, null, cached.style, at.style);
        // Its pseudo-elements' styles have theirs from it. The element is resolved again
        // where one of them reads a name, and all of them with it: an update walks elements.
        const boxes_stand = for (state.pseudo.items) |*pseudo| {
            if (!pseudo.cached.validFor(job.key, false) or pseudo.cached.@"volatile" or pseudo.cached.parent_serial != cached.serial) continue;
            if (job.reads(&pseudo.cached, was, cached.style.custom)) break false;
            try job.give(&pseudo.cached, was, cached.style.custom);
            if (checked) job.check.style(job.check.context, child, state, pseudo.name, pseudo.cached.style, cached.style);
        } else true;
        if (!boxes_stand and !invalidation.markReader(child, state, job.document, from)) return false;
        var level = Level.below(child, trees) orelse continue;
        level.serial = cached.serial;
        level.old = was;
        level.new = cached.style.custom;
        level.held = held;
        if (checked) level.style = cached.style;
        try levels.append(lists, level);
        owed = null;
    }
    return true;
}
