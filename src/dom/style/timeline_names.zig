//! The timelines that elements name - `scroll-timeline`, `view-timeline` - and how far the names go - `timeline-scope` (Scroll-driven Animations 1 2.3, 3.4, 4.2 and Appendix B; GitHub
//! #1657).
//!
//! - Each style that is resolved is asked whether it says one of the three (`read`), and nothing is kept of a document until one does. An animation that a style gives a name to
//!   finds its timeline (`find`) once the styles of the whole document are what they are (animations.css_animations `settleNames`): the element that has the name may be anywhere.
//! - A name is seen everywhere, but for those whose scope an element has ("timeline names are global by default"), and by the tree of the sheet that says it, on both sides: what a shadow
//!   tree's sheet names is for that tree and the ones in it (CSS Scoping 1, tree-scoped names). Firefox 162 and Safari 27.3 have it so; Chrome 160 looks among the ancestors
//!   and what one of them says `timeline-scope` for, as an earlier text had it.
//! - The object of a named timeline is made for the first animation that asks for it, and is the same for all, for as long as one of them, or a script, has it: borrowed here.

const std = @import("std");
const css = @import("css");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const hot = @import("invariant").hot;
const instance_bridge = @import("../instance_bridge.zig");
const layout_source = @import("../layout_source.zig");
const refcount = @import("../refcount.zig");
const scroll_timelines = @import("../scroll_timelines.zig");
const style_engine = @import("engine.zig");
const tree_scope = @import("../tree_scope.zig");
const Link = @import("../animations/model.zig").Link;
const NodeBase = @import("../node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Instance = runtime.Instance;
const Longhand = css.properties.Longhand;
const Pseudo = layout_source.Pseudo;
const Value = css.style_values.Value;
const Item = css.animation_values.Item;

/// What a style says of it, in the order of `Says.values`.
const longhands = [_]Longhand{ .scroll_timeline_name, .scroll_timeline_axis, .view_timeline_name, .view_timeline_axis, .view_timeline_inset, .timeline_scope };
/// The groups of a style that have the names.
const named: @FieldType(ComputedStyle, "held") = blk: {
    var out: @FieldType(ComputedStyle, "held") = .empty;
    for ([_]Longhand{ .scroll_timeline_name, .view_timeline_name, .timeline_scope }) |l| out.set(css.computed_style.groups.location[@backingInt(l)].group);
    break :blk out;
};

/// An element, or a pseudo-element of one, that names a timeline or scopes names.
const Says = struct {
    /// OWNED.
    values: [longhands.len]Value,
    /// The timelines that were made for its names.
    made: std.ArrayListUnmanaged(Made) = .empty,

    /// A timeline of the element for the animations that ask for it.
    const Made = struct { is_view: bool, axis: scroll_timelines.Axis, insets: scroll_timelines.Insets, link: Link };

    fn deinit(self: *Says, allocator: Allocator) void {
        for (self.values) |value| value.release();
        for (self.made.items) |made| made.insets.release();
        self.made.deinit(allocator);
    }

    fn item(self: *const Says, comptime l: Longhand, index: usize) ?Item {
        const at = comptime std.mem.indexOfScalar(Longhand, &longhands, l).?;
        return css.animation_values.itemAt(l, self.values[at], index);
    }

    fn axis(self: *const Says, comptime l: Longhand, index: usize) scroll_timelines.Axis {
        const given = self.item(l, index) orelse return .block;
        return switch (given.keyword) {
            .@"inline" => .@"inline",
            .x => .x,
            .y => .y,
            else => .block,
        };
    }
};

/// A name, and the tree of the sheet that says it: 0 for the document's.
pub const Name = struct { text: []const u8, tree: u64 };

/// The name of `l` that the style's value `value` has last.
fn lastIndexOf(value: Value, name: Name, trees: *const Trees) ?usize {
    if (value != .animation_list) return null;
    const list = value.animation_list;
    if (!trees.see(list.tree_scope.serial)) return null;
    var i = list.items.items.len;
    while (i > 0) {
        i -= 1;
        const item = list.items.items[i];
        if (item == .name and std.mem.eql(u8, item.name, name.text)) return i;
    }
    return null;
}

/// The trees whose names a reference from one of them sees: that one, and those around it.
const Trees = struct {
    own: u64,
    /// Those of the element that asks, from its own outwards. More than anybody nests are taken for seen.
    around: [32]u64 = undefined,
    count: usize = 0,

    fn of(element: *Instance, own: u64) Trees {
        var out: Trees = .{ .own = own };
        var at = instance_bridge.getNodeBase(element);
        while (at) |node| {
            var root = node;
            while (root.parent_node) |parent| root = parent;
            if (out.count == out.around.len) break;
            out.around[out.count] = tree_scope.serialOf(root.registeredInstance() orelse break);
            out.count += 1;
            at = style_engine.whatItIsIn(root);
        }
        return out;
    }

    fn see(self: *const Trees, tree: u64) bool {
        // The document's are around all.
        if (tree == self.own or tree == 0) return true;
        const from = std.mem.indexOfScalar(u64, self.around[0..self.count], self.own) orelse 0;
        return std.mem.indexOfScalar(u64, self.around[from..self.count], tree) != null;
    }
};

/// A box that may say one of the names.
const Place = struct {
    element: *Instance,
    pseudo: Pseudo = .none,

    /// "`element`'s flat tree parent".
    fn around(self: Place) ?Place {
        if (self.pseudo != .none) return .{ .element = self.element, .pseudo = self.pseudo.itemOf() orelse .none };
        return .{ .element = style_engine.flatTreeParentElement(self.element) orelse return null };
    }

    fn is(a: Place, b: Place) bool {
        return a.element == b.element and a.pseudo == b.pseudo;
    }

    fn isBefore(a: Place, b: Place) bool {
        if (a.element != b.element) return @import("html").scroll_snap.isBefore(a.element, b.element);
        return rank(a.pseudo) < rank(b.pseudo);
    }

    /// (What is in the element is between its ::before and its ::after. Two of one element are compared here alone.)
    fn rank(pseudo: Pseudo) u8 {
        return switch (pseudo) {
            .none => 0,
            .marker => 1,
            .checkmark => 2,
            .before => 2,
            .before_marker => 3,
            .first_letter, .legend => 4,
            .details_content, .legend_marker => 5,
            .picker, .label => 5,
            .after => 6,
            .after_marker => 7,
            .picker_icon => 7,
            .backdrop => 8,
            .view_transition, .transition_part => 9,
        };
    }
};

pub const TimelineNames = struct {
    /// The style engine's.
    allocator: Allocator,
    /// By the numbers that the layout has for elements and pseudo-elements (layout_source.idOf).
    says: std.AutoArrayHashMapUnmanaged(u64, Says) = .empty,
    /// Moves with every one of them that says something else.
    version: u64 = 0,

    pub fn create(allocator: Allocator) Allocator.Error!*TimelineNames {
        const self = try allocator.create(TimelineNames);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn destroy(self: *TimelineNames) void {
        for (self.says.values()) |*says| says.deinit(self.allocator);
        self.says.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// `style` is the one that the box of number `id` has now.
    fn read(self: *TimelineNames, id: u64, style: *const ComputedStyle) Allocator.Error!void {
        if (!saysAny(style)) return self.forget(id);
        const entry = try self.says.getOrPut(self.allocator, id);
        if (entry.found_existing) {
            for (entry.value_ptr.values, longhands) |had, l| {
                if (!had.eql(style.get(l))) break;
            } else return;
            for (entry.value_ptr.values) |value| value.release();
        } else entry.value_ptr.* = .{ .values = undefined };
        for (&entry.value_ptr.values, longhands) |*value, l| {
            value.* = style.get(l);
            value.retain();
        }
        self.version +%= 1;
    }

    fn forget(self: *TimelineNames, id: u64) void {
        var gone = (self.says.fetchSwapRemove(id) orelse return).value;
        gone.deinit(self.allocator);
        self.version +%= 1;
    }

    /// 4.2, "the target timeline": what `name` is for an animation of `element`, or of its `pseudo`. Null where nobody has it. Made if nobody has asked for it yet.
    fn find(self: *TimelineNames, element: *Instance, pseudo: Pseudo, name: Name) !?*Instance {
        const trees: Trees = .of(element, name.tree);
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
        const root = (interfaces.Document.get_documentElement(document) catch null) orelse return null;
        var at: Place = .{ .element = element, .pseudo = pseudo };
        while (true) {
            // "If element defines a timeline matching name: that timeline."
            if (self.of(at)) |says| if (try self.defined(at, says, name, &trees)) |timeline| return timeline;
            // "Otherwise, if name is scoped by element, or if element is the document element: the last defined timeline matching name among element's flat tree descendants in flat
            // tree order."
            if (at.is(.{ .element = root }) or self.scopes(at, name, &trees)) break;
            // "Otherwise, the target timeline for element's flat tree parent referencing name."
            at = at.around() orelse return null;
        }
        var last: ?Place = null;
        var i: usize = 0;
        while (i < self.says.count()) {
            const id = self.says.keys()[i];
            const resolved = layout_source.resolve(document, .{ .id = id }) orelse {
                self.forget(id);
                continue;
            };
            i += 1;
            const place: Place = .{ .element = resolved.node, .pseudo = resolved.pseudo };
            const says = &self.says.values()[i - 1];
            if (lastIndexOf(says.values[0], name, &trees) == null and lastIndexOf(says.values[2], name, &trees) == null) continue;
            const node = instance_bridge.getNodeBase(place.element) orelse continue;
            if (!node.is_connected or node.getNodeDocument() != instance_bridge.getNodeBase(document)) continue;
            if (last) |one| if (place.isBefore(one)) continue;
            // "Whose scope is not already limited by a descendant using timeline-scope."
            var scope = place;
            while (!scope.is(.{ .element = root }) and !self.scopes(scope, name, &trees)) scope = scope.around() orelse break;
            if (scope.is(at)) last = place;
        }
        const found = last orelse return null;
        return self.defined(found, self.of(found).?, name, &trees);
    }

    fn of(self: *TimelineNames, place: Place) ?*Says {
        return self.says.getPtr(layout_source.idOf(place.element, place.pseudo).id);
    }

    fn scopes(self: *TimelineNames, place: Place, name: Name, trees: *const Trees) bool {
        const says = self.of(place) orelse return false;
        const value = says.values[longhands.len - 1];
        return value.isKeyword(.all) or lastIndexOf(value, name, trees) != null;
    }

    /// "An element may only define one timeline per name: in case of a name conflict, names declared later in the naming property take precedence, and scroll progress timelines take
    /// precedence over view progress timelines."
    fn defined(self: *TimelineNames, place: Place, says: *Says, name: Name, trees: *const Trees) !?*Instance {
        const is_view, const index = if (lastIndexOf(says.values[0], name, trees)) |i| .{ false, i } else .{ true, lastIndexOf(says.values[2], name, trees) orelse return null };
        const axis = if (is_view) says.axis(.view_timeline_axis, index) else says.axis(.scroll_timeline_axis, index);
        const insets: scroll_timelines.Insets = if (is_view) insets: {
            const item = says.item(.view_timeline_inset, index) orelse break :insets .{};
            break :insets if (item == .insets) item.insets else .{};
        } else .{};
        var i: usize = 0;
        while (i < says.made.items.len) {
            const made = says.made.items[i];
            const instance = made.link.get() orelse {
                made.insets.release();
                _ = says.made.swapRemove(i);
                continue;
            };
            if (made.is_view == is_view and made.axis == axis and made.insets.eql(insets)) return instance;
            i += 1;
        }
        try says.made.ensureUnusedCapacity(self.allocator, 1);
        const instance = try scroll_timelines.create(place.element, .{
            .source = if (is_view) .{ .nearest = .{ .of = Link.to(place.element), .inside = place.pseudo != .none } } else .{ .given = Link.to(place.element) },
            .axis = axis,
            .view = if (is_view) .{ .subject = Link.to(place.element), .pseudo = place.pseudo, .insets = insets } else null,
        });
        insets.ref();
        says.made.appendAssumeCapacity(.{ .is_view = is_view, .axis = axis, .insets = insets, .link = Link.to(instance) });
        return instance;
    }
};

/// Whether `style` names a timeline or scopes names.
pub fn saysAny(style: *const ComputedStyle) bool {
    if (!mayName(style)) return false;
    return !style.get(.scroll_timeline_name).isKeyword(.none) or !style.get(.view_timeline_name).isKeyword(.none) or !style.get(.timeline_scope).isKeyword(.none);
}

/// Whether `style` may name one: one question of each style that is resolved.
pub fn mayName(style: *const ComputedStyle) callconv(hot) bool {
    return style.held.mask & named.mask != 0;
}

/// `style` was just resolved for `element`, or for its pseudo-element, of a document that has `kept` of the names.
pub fn note(kept: *?*TimelineNames, allocator: Allocator, element: *Instance, pseudo: ?[]const u8, style: *const ComputedStyle) Allocator.Error!void {
    if (kept.* == null) {
        if (!saysAny(style)) return;
        kept.* = try .create(allocator);
    }
    const which: Pseudo = if (pseudo) |name| (std.meta.stringToEnum(Pseudo, name) orelse return) else .none;
    try kept.*.?.read(layout_source.idOf(element, which).id, style);
}

/// What `name` is for an animation of `element`, or of its pseudo-element: null where nobody has it.
pub fn find(names: ?*TimelineNames, element: *Instance, pseudo: ?[]const u8, name: Name) !?*Instance {
    const which: Pseudo = if (pseudo) |its| (std.meta.stringToEnum(Pseudo, its) orelse return null) else .none;
    return (names orelse return null).find(element, which, name);
}

test "a tree sees its own names and those of the trees around it" {
    var trees: Trees = .{ .own = 5 };
    trees.around[0..3].* = .{ 7, 5, 0 };
    trees.count = 3;
    try std.testing.expect(trees.see(5) and trees.see(0) and !trees.see(7) and !trees.see(9));
    // One that is asked for by a sheet in the element's own shadow tree.
    trees.own = 9;
    try std.testing.expect(trees.see(9) and trees.see(7) and trees.see(5) and trees.see(0) and !trees.see(8));
}
