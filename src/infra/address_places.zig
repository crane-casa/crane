//! Where each of many things is in a list: the index of a list whose entries are found by an address, and come and go in any order.
//!
//! A list of a few is searched from its end. One of thousands is searched as many times when they go: what a realm keeps a list of
//! goes when the collector takes it, all of a page's at once, and a signal's abort algorithms with the listeners they are of (GitHub
//! #891, #892). So a list has this beside it once it holds `from`, and is searched again where there is no memory for it. The list's
//! owner tells it of every entry that comes, moves or goes.

const std = @import("std");
const address_map = @import("address_map.zig");
const TombstoneGuard = @import("tombstones.zig").TombstoneGuard;

pub const AddressPlaces = struct {
    map: address_map.AddressHashMapUnmanaged(usize, u32) = .empty,
    guard: TombstoneGuard = .{},

    /// How many entries a list has before it is worth an index.
    pub const from = 32;

    /// An entry was added at `place`, the list's last: tell `places`, or make it when the list now has a number of entries at which
    /// one is tried - `from`, and each time they have doubled - with the entries of `list` behind `skipped`, whose addresses are
    /// `addressOf`'s.
    pub fn added(places: *?*AddressPlaces, allocator: std.mem.Allocator, comptime Entry: type, list: []const Entry, skipped: usize, comptime addressOf: fn (Entry) usize) void {
        const place = list.len - 1;
        if (places.*) |self| {
            self.guard.beforeInsert(&self.map);
            self.map.put(allocator, addressOf(list[place]), @intCast(place)) catch forget(places, allocator);
            return;
        }
        if (list.len < from or !std.math.isPowerOfTwo(list.len)) return;
        const self = allocator.create(AddressPlaces) catch return;
        self.* = .{};
        places.* = self;
        self.map.ensureTotalCapacity(allocator, @intCast(list.len - skipped)) catch return forget(places, allocator);
        for (list[skipped..], skipped..) |entry, at| self.map.putAssumeCapacity(addressOf(entry), @intCast(at));
    }

    /// Whether the list has an entry of `address`.
    pub fn has(self: *const AddressPlaces, address: usize) bool {
        return self.map.contains(address);
    }

    /// The entry of `address` is taken out of the index: where it is, or null.
    pub fn take(self: *AddressPlaces, address: usize) ?usize {
        const place = (self.map.fetchRemove(address) orelse return null).value;
        self.guard.noteRemoval(&self.map);
        return place;
    }

    /// The entry of `address` is at `place` now.
    pub fn moved(self: *AddressPlaces, address: usize, place: usize) void {
        self.map.getPtr(address).?.* = @intCast(place);
    }

    /// The list has none any more.
    pub fn forget(places: *?*AddressPlaces, allocator: std.mem.Allocator) void {
        const self = places.* orelse return;
        self.map.deinit(allocator);
        allocator.destroy(self);
        places.* = null;
    }
};

const testing = std.testing;

fn itself(address: usize) usize {
    return address;
}

test "an index says where each entry of a list is, from its 32nd on, whatever left before it was made" {
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    const random = random_state.random();
    var list: std.ArrayListUnmanaged(usize) = .empty;
    defer list.deinit(testing.allocator);
    var places: ?*AddressPlaces = null;
    defer AddressPlaces.forget(&places, testing.allocator);
    for (1..1_000) |i| {
        try list.append(testing.allocator, i * 16);
        AddressPlaces.added(&places, testing.allocator, usize, list.items, 0, itself);
        try testing.expectEqual(i >= AddressPlaces.from, places != null);
    }
    while (list.items.len > 0) {
        const at = random.uintLessThan(usize, list.items.len);
        const address = list.items[at];
        try testing.expect(places.?.has(address));
        try testing.expectEqual(at, places.?.take(address));
        try testing.expectEqual(null, places.?.take(address));
        try testing.expect(!places.?.has(address));
        _ = list.swapRemove(at);
        if (at < list.items.len) places.?.moved(list.items[at], at);
    }
}

test "a list goes without an index there is no memory for, and is asked again when it has doubled" {
    var list: [2 * AddressPlaces.from]usize = undefined;
    for (&list, 1..) |*entry, i| entry.* = i * 16;
    for (0..2) |fail_index| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = fail_index });
        var places: ?*AddressPlaces = null;
        for (1..AddressPlaces.from + 1) |len| AddressPlaces.added(&places, failing.allocator(), usize, list[0..len], 0, itself);
        try testing.expectEqual(null, places);
        for (AddressPlaces.from + 1..list.len + 1) |len| AddressPlaces.added(&places, testing.allocator, usize, list[0..len], 0, itself);
        for (list, 0..) |address, at| try testing.expectEqual(at, places.?.take(address));
        AddressPlaces.forget(&places, testing.allocator);
    }
}
