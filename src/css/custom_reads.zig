//! Which of its parent's custom properties a cascade read, kept with the style
//! it made (GitHub #1043): when a parent has another value of one of them, the
//! style is computed again; when it has another value of any other, the style
//! stands, and takes the value.
//!
//! A cascade reads its parent's value of a name where a var(), an inherit(), a
//! style() query or a keyword asks for it (cascade.zig, `parentCustom`), and
//! where a declaration of the element's own comes out as the parent's value,
//! which leaves the name out of the element's record. Both are noted by the
//! name's hash (custom_properties.nameHash): two names with one hash are taken
//! for one, which computes a style again that need not be, and nothing else.
//!
//! What the engines keep: Blink one bit for "refers to a custom property" and
//! one for "declares one" (ComputedStyle::HasVariableReference and
//! HasVariableDeclaration; an element with neither takes its parent's
//! variables with no cascade, ComputedStyleBuilder::
//! PropagateIndependentInheritedProperties, core/style/computed_style.cc),
//! WebKit the names that its style container queries ask for
//! (TreeResolver::computeDescendantsToResolve, style/StyleTreeResolver.cpp),
//! and Gecko none: a changed custom property cascades every child again
//! (RestyleHint::RECASCADE_SELF, servo/components/style/matching.rs). On a page
//! where a rule gives each element its custom properties, as a utility
//! framework's does, one bit says yes for all of them. Which names were read
//! tells the element that follows the pointer from the thousand that do not.
//!
//! The elements that the same rules match read the same names, so a document
//! has few sets of them, whatever its size: a style keeps a set's number, one
//! byte. A document with more sets than there are numbers puts the names of
//! two into one: a set may hold more names than were read, and never fewer.
const std = @import("std");
const sorting = @import("sorting");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const CustomProperties = @import("custom_properties.zig").CustomProperties;

/// A set's number (`Sets`).
pub const Id = enum(u8) {
    /// No name.
    none = 0,
    /// Every name: what a style says whose cascade kept nothing.
    all = 255,
    _,

    fn of(index: usize) Id {
        return @fromBackingInt(@intCast(index + 1));
    }

    fn at(self: Id) usize {
        return @as(usize, @backingInt(self)) - 1;
    }
};

/// The sets of a document's style engine, and the names that the cascade under
/// way has read so far. On its Browser's window-agent thread, as the styles are.
pub const Sets = struct {
    allocator: Allocator,
    /// The generation of the styles whose numbers these are.
    generation: u64 = 0,
    sets: std.ArrayList(Set) = .empty,
    /// The numbers given last, by what was asked for; made with the first set.
    recent: ?*[recent_slots]Recent = null,
    /// The names read by the custom properties of the cascade under way, and by
    /// its other declarations: the first are what an entry of the store
    /// (custom_store_cache.zig) stands for.
    by_customs: std.ArrayList(u32) = .empty,
    by_longhands: std.ArrayList(u32) = .empty,
    /// There was no room for one.
    lost: bool = false,
    /// Two sets' names, put together.
    both: std.ArrayList(u32) = .empty,

    /// As many as there are numbers beside `none` and `all`.
    pub const max_sets = 254;
    /// A set that more names came into stands for every one.
    pub const max_names = 1024;
    const recent_slots = 64;

    const Set = struct {
        /// The names' hashes in order, each once: OWNED.
        names: []u32,
        hash: u64,
        every: bool = false,

        fn holds(self: *const Set, names: []const u32) bool {
            if (self.every) return true;
            for (names) |name| if (!has(self.names, name)) return false;
            return true;
        }
    };

    const Recent = struct { hash: u64 = 0, base: Id = .none, id: Id = .none };

    pub const By = enum { customs, longhands };

    pub fn init(allocator: Allocator) Sets {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Sets) void {
        self.clear();
        self.sets.deinit(self.allocator);
        if (self.recent) |recent| self.allocator.destroy(recent);
        self.recent = null;
        self.by_customs.deinit(self.allocator);
        self.by_longhands.deinit(self.allocator);
        self.both.deinit(self.allocator);
    }

    /// Let every set go: no style has a number any more.
    fn clear(self: *Sets) void {
        for (self.sets.items) |set| self.allocator.free(set.names);
        self.sets.clearRetainingCapacity();
        if (self.recent) |recent| recent.* = @splat(.{});
    }

    /// The styles resolved from here on are `generation`'s. Those of another are
    /// not read any more, and their numbers are free.
    pub inline fn enter(self: *Sets, generation: u64) void {
        if (self.generation == generation) return;
        self.clear();
        self.generation = generation;
    }

    /// A cascade begins. The lengths are set directly: no fill of what the last
    /// one left.
    pub fn begin(self: *Sets) void {
        self.by_customs.items.len = 0;
        self.by_longhands.items.len = 0;
        self.lost = false;
    }

    /// The cascade read its parent's value of the name with this hash.
    pub fn note(self: *Sets, by: By, hash: u32) void {
        const names = if (by == .customs) &self.by_customs else &self.by_longhands;
        names.append(self.allocator, hash) catch {
            self.lost = true;
        };
    }

    /// The number of what the cascade's custom properties read.
    pub fn customs(self: *Sets) Id {
        return self.numberOf(.none, self.by_customs.items);
    }

    /// The number of what the cascade read: its custom properties `base`, and
    /// its other declarations what was noted for them.
    pub fn end(self: *Sets, base: Id) Id {
        return self.numberOf(base, self.by_longhands.items);
    }

    /// The number of the set of `base`'s names and `read`, which is put in order
    /// for it.
    fn numberOf(self: *Sets, base: Id, read: []u32) Id {
        if (self.lost or base == .all) return .all;
        if (read.len == 0) return base;
        const names = inOrder(read);
        const hash = hashOf(@backingInt(base), names);
        const recent = self.recent orelse made: {
            const made = self.allocator.create([recent_slots]Recent) catch return .all;
            made.* = @splat(.{});
            self.recent = made;
            break :made made;
        };
        const slot = &recent[@as(usize, @truncate(hash % recent_slots))];
        // The names are compared too: a hash says where to look.
        if (slot.hash == hash and slot.base == base and slot.id != .none and self.sets.items[slot.id.at()].holds(names)) return slot.id;
        const id = self.find(base, names) catch return .all;
        slot.* = .{ .hash = hash, .base = base, .id = id };
        return id;
    }

    /// The set that holds just the names of `base` and `names`, or a new one, or
    /// one that they are put into when there is no number left.
    fn find(self: *Sets, base: Id, names: []const u32) Allocator.Error!Id {
        const wanted = if (base == .none) names else both: {
            const set = &self.sets.items[base.at()];
            if (set.holds(names)) return base;
            break :both try self.together(set.names, names);
        };
        const hash = hashOf(0, wanted);
        for (self.sets.items, 0..) |*set, i| {
            if (set.hash == hash and !set.every and std.mem.eql(u32, set.names, wanted)) return .of(i);
        }
        if (self.sets.items.len < max_sets) {
            const own = try self.allocator.dupe(u32, wanted);
            errdefer self.allocator.free(own);
            try self.sets.append(self.allocator, .{ .names = own, .hash = hash });
            return .of(self.sets.items.len - 1);
        }
        // `base` takes them where there is one: put into another set, its names would
        // come with them, and every set would hold every name after a while.
        const index: usize = if (base == .none) @truncate(hash % max_sets) else base.at();
        const set = &self.sets.items[index];
        if (set.holds(wanted)) return .of(index);
        // `wanted` may be in `both`.
        const larger = try self.allocator.alloc(u32, set.names.len + wanted.len);
        defer self.allocator.free(larger);
        const count = merge(set.names, wanted, larger);
        const own: []u32 = if (count > max_names) &.{} else try self.allocator.dupe(u32, larger[0..count]);
        self.allocator.free(set.names);
        set.* = .{ .names = own, .hash = hashOf(0, own), .every = count > max_names };
        return .of(index);
    }

    fn together(self: *Sets, a: []const u32, b: []const u32) Allocator.Error![]const u32 {
        try self.both.ensureTotalCapacity(self.allocator, a.len + b.len);
        self.both.items.len = a.len + b.len;
        self.both.items.len = merge(a, b, self.both.items);
        return self.both.items;
    }

    /// The numbers of the sets that hold one of `names` (in order, each once).
    pub fn reading(self: *const Sets, names: []const u32) Reading {
        var out: Reading = .every_only;
        for (self.sets.items, 0..) |*set, i| {
            const read = set.every or if (names.len <= set.names.len)
                (for (names) |name| {
                    if (has(set.names, name)) break true;
                } else false)
            else for (set.names) |name| {
                if (has(names, name)) break true;
            } else false;
            if (read) out.add(.of(i));
        }
        return out;
    }
};

/// The numbers of some sets, and `Id.all`'s.
pub const Reading = struct {
    bits: [4]u64,

    const every_only: Reading = of: {
        var out: Reading = .{ .bits = @splat(0) };
        out.add(.all);
        break :of out;
    };

    fn add(self: *Reading, id: Id) void {
        const n = @backingInt(id);
        self.bits[n >> 6] |= @as(u64, 1) << @truncate(n);
    }

    pub inline fn has(self: *const Reading, id: Id) bool {
        const n = @backingInt(id);
        return self.bits[n >> 6] >> @truncate(n) & 1 != 0;
    }
};

/// Appends to `out` the names, by their hashes, that `a` and `b` have another
/// value of, in order and each once.
pub fn differing(allocator: Allocator, a: ?*const CustomProperties, b: ?*const CustomProperties, out: *std.ArrayList(u32)) Allocator.Error!void {
    if (a == b) return;
    if (a) |x| if (b) |y| if (x.parent == y.parent) return differingOver(allocator, x, y, out);
    try addDiffering(allocator, a, b, out);
    try addDiffering(allocator, b, a, out);
    out.items.len = inOrder(out.items).len;
}

/// The same names as they are written, each perhaps twice, and borrowed from the records.
pub fn namesDiffering(allocator: Allocator, a: ?*const CustomProperties, b: ?*const CustomProperties, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    if (a == b) return;
    for ([_][2]?*const CustomProperties{ .{ a, b }, .{ b, a } }) |pair| {
        var record = pair[0];
        above: while (record) |r| : (record = r.parent) {
            var other = pair[1];
            while (other) |o| : (other = o.parent) if (o == r) break :above;
            for (r.entries) |*entry| {
                const y: CustomProperties.Lookup = if (pair[1]) |other_record| other_record.lookupHashed(entry.name.bytes, entry.name.hash) else .absent;
                if (!sameLookup(pair[0].?.lookupHashed(entry.name.bytes, entry.name.hash), y)) try out.append(allocator, entry.name.bytes);
            }
        }
    }
}

/// `differing`, of two records over the same one: their own entries side by side,
/// which both keep in the names' order.
fn differingOver(allocator: Allocator, a: *const CustomProperties, b: *const CustomProperties, out: *std.ArrayList(u32)) Allocator.Error!void {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.entries.len and j < b.entries.len) {
        const x = &a.entries[i];
        const y = &b.entries[j];
        const order: std.math.Order = if (x.name == y.name) .eq else std.mem.order(u8, x.name.bytes, y.name.bytes);
        if (order != .gt) i += 1;
        if (order != .lt) j += 1;
        switch (order) {
            .eq => if (!sameText(x.value, y.value)) try out.append(allocator, x.name.hash),
            .lt => if (!sameLookup(lookupOf(a, x), b.lookupHashed(x.name.bytes, x.name.hash))) try out.append(allocator, x.name.hash),
            .gt => if (!sameLookup(lookupOf(b, y), a.lookupHashed(y.name.bytes, y.name.hash))) try out.append(allocator, y.name.hash),
        }
    }
    for (a.entries[i..]) |*x| if (!sameLookup(lookupOf(a, x), b.lookupHashed(x.name.bytes, x.name.hash))) try out.append(allocator, x.name.hash);
    for (b.entries[j..]) |*y| if (!sameLookup(lookupOf(b, y), a.lookupHashed(y.name.bytes, y.name.hash))) try out.append(allocator, y.name.hash);
    out.items.len = inOrder(out.items).len;
}

fn lookupOf(record: *const CustomProperties, entry: *const CustomProperties.Entry) CustomProperties.Lookup {
    _ = record;
    return if (entry.value) |value| .{ .value = value } else .invalid;
}

/// The names that `a`'s chain sets above what both chains have, where `b` answers
/// another value.
fn addDiffering(allocator: Allocator, a: ?*const CustomProperties, b: ?*const CustomProperties, out: *std.ArrayList(u32)) Allocator.Error!void {
    var record = a;
    while (record) |r| : (record = r.parent) {
        var other = b;
        while (other) |o| : (other = o.parent) if (o == r) return;
        for (r.entries) |*entry| {
            const x = a.?.lookupHashed(entry.name.bytes, entry.name.hash);
            const y: CustomProperties.Lookup = if (b) |other_record| other_record.lookupHashed(entry.name.bytes, entry.name.hash) else .absent;
            if (!sameLookup(x, y)) try out.append(allocator, entry.name.hash);
        }
    }
}

/// A name that no record sets and one that a record makes invalid are told apart:
/// a registered property has its initial value in the first case alone.
fn sameLookup(a: CustomProperties.Lookup, b: CustomProperties.Lookup) bool {
    return switch (a) {
        .absent => b == .absent,
        .invalid => b == .invalid,
        .value => |x| b == .value and (x == b.value or x.eql(b.value)),
    };
}

fn sameText(a: anytype, b: @TypeOf(a)) bool {
    if (a == b) return true;
    const x = a orelse return false;
    return x.eql(b orelse return false);
}

/// `names` in order, each once.
fn inOrder(names: []u32) []u32 {
    if (names.len < 2) return names;
    sorting.unstable(u32, names, {}, std.sort.asc(u32));
    var kept: usize = 1;
    for (names[1..]) |name| if (name != names[kept - 1]) {
        names[kept] = name;
        kept += 1;
    };
    return names[0..kept];
}

/// `a` and `b`, both in order, put together in `out`: how many names they are.
fn merge(a: []const u32, b: []const u32, out: []u32) usize {
    invariant.assert(out.len >= a.len + b.len, @src());
    var i: usize = 0;
    var j: usize = 0;
    var count: usize = 0;
    while (i < a.len or j < b.len) : (count += 1) {
        const from_a = j == b.len or (i < a.len and a[i] <= b[j]);
        out[count] = if (from_a) a[i] else b[j];
        if (from_a and j < b.len and b[j] == a[i]) j += 1;
        if (from_a) i += 1 else j += 1;
    }
    return count;
}

fn has(names: []const u32, name: u32) bool {
    var lo: usize = 0;
    var hi = names.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (names[mid] < name) lo = mid + 1 else hi = mid;
    }
    return lo < names.len and names[lo] == name;
}

fn hashOf(seed: u64, names: []const u32) u64 {
    var h: u64 = seed ^ 0x43555354;
    for (names) |name| h = std.math.rotl(u64, (h ^ name) *% 0x9E3779B97F4A7C15, 29);
    return h ^ (h >> 32);
}
