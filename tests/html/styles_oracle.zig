//! Whether every style that a document keeps is the one that it has when it is worked out anew: the question of many tests that
//! change a page at random (GitHub #2043).
//!
//! They asked it in text: a script wrote out some properties of every element, the document's styles were made stale, and the script
//! wrote it all out again. A Debug build looks at each read of a property whether the style behind it still stands, and works that
//! style out in full (style/engine.zig checkProvenRead), so twenty properties of an element cost twenty styles. Here each style is
//! read once, by the read that getComputedStyle() makes, and the two are compared as an observer would, in every longhand and
//! every custom property.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");

// (A test of tests/html has no `css`: the types as `dom` hands them out.)
const ComputedStyle = @typeInfo(@FieldType(dom.style.HeldStyle, "style")).pointer.child;
pub const Longhand = @typeInfo(@typeInfo(@TypeOf(ComputedStyle.firstDifference)).@"fn".return_type.?).optional.child;
const allocator = std.testing.allocator;

/// The style of one element, or of a pseudo-element of it, as a read found it: null where it has none.
pub const One = struct {
    element: *runtime.Instance,
    pseudo: ?[]const u8,
    style: ?*ComputedStyle,

    /// What tells it from `other`, the same element's of another read; null where nothing does.
    pub fn differenceFrom(self: One, other: One, skip: []const Longhand) !?Difference {
        const a = self.style orelse return if (other.style == null) null else .{ .name = "being there", .was = "no", .now = "yes" };
        const b = other.style orelse return .{ .name = "being there", .was = "yes", .now = "no" };
        if (a == b) return null;
        if (try a.firstObservableDifference(b, allocator)) |first| {
            if (std.mem.indexOfScalar(Longhand, skip, first) == null) return try .ofLonghand(a, b, first);
            // One that does not count hides those behind it.
            for (0..Longhand.count) |i| {
                const l: Longhand = @fromBackingInt(@intCast(i));
                if (l.logical() != null or std.mem.indexOfScalar(Longhand, skip, l) != null) continue;
                const one = try Difference.ofLonghand(a, b, l);
                if (!std.mem.eql(u8, one.was, one.now)) return one;
                one.deinit();
            }
        }
        if (a.custom == b.custom and a.custom_own == b.custom_own and a.registered == b.registered) return null;
        for ([_]*ComputedStyle{ a, b }) |either| for (try dom.style.engine.customNames(self.element, either)) |name| {
            const was = if (a.customValue(name)) |text| text.bytes else "(none)";
            const now = if (b.customValue(name)) |text| text.bytes else "(none)";
            if (std.mem.eql(u8, was, now)) continue;
            return .{ .name = try allocator.dupe(u8, name), .was = try allocator.dupe(u8, was), .now = try allocator.dupe(u8, now), .owned = true };
        };
        return null;
    }
};

pub const Difference = struct {
    name: []const u8,
    was: []const u8,
    now: []const u8,
    owned: bool = false,

    fn ofLonghand(a: *const ComputedStyle, b: *const ComputedStyle, l: Longhand) !Difference {
        var was: std.ArrayList(u8) = .empty;
        errdefer was.deinit(allocator);
        var now: std.ArrayList(u8) = .empty;
        errdefer now.deinit(allocator);
        try a.serializeResolved(l, &was, allocator);
        try b.serializeResolved(l, &now, allocator);
        const name = try allocator.dupe(u8, @tagName(l));
        errdefer allocator.free(name);
        const was_text = try was.toOwnedSlice(allocator);
        errdefer allocator.free(was_text);
        return .{ .name = name, .was = was_text, .now = try now.toOwnedSlice(allocator), .owned = true };
    }

    pub fn deinit(self: Difference) void {
        if (self.owned) for ([_][]const u8{ self.name, self.was, self.now }) |text| allocator.free(text);
    }
};

/// The style of every element of a document, or of an element and those in it, those of their shadow trees among them, in tree order.
pub const Styles = struct {
    list: std.ArrayList(One) = .empty,

    /// `pseudos`: which are read of each element; null is the element's own.
    pub fn read(top: *runtime.Instance, pseudos: []const ?[]const u8) !Styles {
        var self: Styles = .{};
        errdefer self.deinit();
        var walk = dom.tree_helpers.ShadowIncludingWalk.init(dom.instance_bridge.getNodeBase(top) orelse return error.NoNode);
        while (walk.next()) |node| {
            if (node.node_type != dom.NodeBase.ELEMENT_NODE) continue;
            const element = node.instance();
            for (pseudos) |pseudo| {
                const held = try dom.style.engine.scriptStyle(element, pseudo);
                defer if (held) |one| one.release();
                try self.list.append(allocator, .{ .element = element, .pseudo = pseudo, .style = if (held) |one| @constCast(one.style) else null });
                // Beyond the next change of the document: a reference of its own on the style, which nobody changes.
                if (held) |one| @constCast(one.style).retain();
            }
        }
        return self;
    }

    /// How many of these are others when they are worked out anew, each named after `what`; `document` keeps them, and has not changed
    /// since they were read. `fresh` takes the new ones, and is the caller's to end. `skip`: longhands that move with the clock.
    pub fn staleAgainstNew(self: *const Styles, document: *runtime.Instance, pseudos: []const ?[]const u8, skip: []const Longhand, what: []const u8, fresh: *Styles) !usize {
        const engine = dom.style.hooks.engineOf(document) orelse return error.NoStyleEngine;
        engine.environmentChanged();
        fresh.* = try .read(document, pseudos);
        return self.othersThan(fresh, skip, what);
    }

    /// How many of these are others than those of `new`, the styles of as many elements.
    pub fn othersThan(self: *const Styles, new: *const Styles, skip: []const Longhand, what: []const u8) !usize {
        if (self.list.items.len != new.list.items.len) return error.OtherTree;
        var others: usize = 0;
        for (self.list.items, new.list.items) |was, now| {
            const difference = (try was.differenceFrom(now, skip)) orelse continue;
            defer difference.deinit();
            others += 1;
            if (others > 4) continue;
            const data = dom.element_data.of(now.element) orelse return error.NoElement;
            const class = if (data.findAttribute(null, "class")) |at| at.value else "";
            std.debug.print("{s}: the kept style of {s}.{s}{s}{s} differs from the one made anew in {s}: {s} and not {s}\n", .{
                what, data.localName(), class, if (now.pseudo != null) "::" else "", now.pseudo orelse "", difference.name, difference.was, difference.now,
            });
        }
        return others;
    }

    pub fn deinit(self: *Styles) void {
        for (self.list.items) |one| if (one.style) |style| style.release();
        self.list.deinit(allocator);
    }
};

/// `staleAgainstNew` of the styles that `document` keeps now. Every one of them is a new one then.
pub fn staleStyles(document: *runtime.Instance, pseudos: []const ?[]const u8, skip: []const Longhand, what: []const u8) !usize {
    var kept = try Styles.read(document, pseudos);
    defer kept.deinit();
    var fresh: Styles = .{};
    defer fresh.deinit();
    return kept.staleAgainstNew(document, pseudos, skip, what, &fresh);
}
