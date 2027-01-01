//! Names of elements - IDs, classes, tags and attributes -, one of which an element has that a selector of some rules matches: for who asks of many elements whether one of those rules may be for it,
//! without matching a selector (generating_names.zig, hiding_names.zig).

const std = @import("std");
const element_data = @import("../element_data.zig");

const Allocator = std.mem.Allocator;

pub const ElementNames = struct {
    /// Any element may be one: a selector names none.
    all: bool = false,
    // tombstones: nothing is taken out.
    names: std.AutoHashMapUnmanaged(u64, void) = .empty,
    attributes: std.ArrayListUnmanaged([]const u8) = .empty,

    pub const Kind = enum(u64) { id, class, attribute, tag };

    /// `arena` has what is kept.
    pub fn add(self: *ElementNames, arena: Allocator, kind: Kind, name: []const u8) Allocator.Error!void {
        if (kind != .attribute) return self.names.put(arena, hash(kind, name), {});
        for (self.attributes.items) |known| if (std.mem.eql(u8, known, name)) return;
        try self.attributes.append(arena, try arena.dupe(u8, name));
    }

    pub fn mayName(self: *const ElementNames, data: element_data.View) bool {
        if (self.all or self.names.contains(hash(.tag, data.name.local_name))) return true;
        const id = element_data.getAttributeValue(data, "id", null);
        if (id.len != 0 and self.names.contains(hash(.id, id))) return true;
        var classes = std.mem.tokenizeAny(u8, element_data.getAttributeValue(data, "class", null), " \t\n\r\x0c");
        while (classes.next()) |class| if (self.names.contains(hash(.class, class))) return true;
        for (self.attributes.items) |attribute| if (element_data.hasAttribute(data, attribute)) return true;
        return false;
    }

    /// (A document in quirks mode compares them in any case of their letters: one hash for all. Two long ones that begin with the same letters are as good as one here.)
    fn hash(kind: Kind, name: []const u8) u64 {
        var lower: [64]u8 = undefined;
        return std.hash.Wyhash.hash(@backingInt(kind), std.ascii.lowerString(&lower, name[0..@min(name.len, lower.len)]));
    }
};
