//! What the network thread knows of each destination that its transfers go to (GitHub #2073): which
//! of them are having a connection made, which wait for one that carries them, and how many are out.
//! It is asked when a connection turns out to speak HTTP/2 (NetworkThread.joinSession) and when a
//! wait for one has lasted long enough (`endThrottles`), instead of all transfers of the thread.
//! Everything here is that thread's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const TombstoneGuard = @import("infra").tombstones.TombstoneGuard;
const WalkedList = @import("../internal/walked_list.zig").WalkedList;

/// Where a transfer stands.
pub const Stand = enum {
    /// Not with curl.
    out,
    /// Taken off curl as its wait for a session ended: it connects when it is added again.
    let_go,
    /// With curl, which finds or makes a connection for it.
    connecting,
    /// With curl until a connection carries it as one more stream.
    waiting,
    /// Its request has gone out.
    sent,
    /// The same, on a connection that speaks HTTP/2.
    carried,
};

/// A transfer's place among those of its destination. In the transfer, whose address does not change.
pub const Place = struct {
    stand: Stand = .out,
    /// It was added to curl to wait for a session.
    waited: bool = false,
    node: WalkedList.Node = .{},
    /// Null for one whose destination has no limit, or that there was no memory for.
    destination: ?*Destination = null,

    pub fn of(node: *WalkedList.Node) *Place {
        return @fieldParentPtr("node", node);
    }

    pub fn move(self: *Place, to: Stand) void {
        if (self.stand == to) return;
        const destination = self.destination orelse {
            self.stand = to;
            return;
        };
        destination.forgetEarly(self);
        switch (self.stand) {
            .out => {},
            .let_go => destination.let_go -= 1,
            .connecting => destination.connecting.remove(&self.node),
            .waiting => destination.waiting.remove(&self.node),
            .sent, .carried => {
                destination.out -= 1;
                if (self.waited) destination.out_after_wait -= 1;
                if (self.stand == .carried) destination.carried -= 1;
            },
        }
        self.stand = to;
        switch (to) {
            .out, .let_go => self.waited = false,
            .connecting => self.waited = false,
            .waiting => self.waited = true,
            .sent, .carried => {},
        }
        switch (to) {
            .out => {},
            .let_go => destination.let_go += 1,
            .connecting => destination.connecting.append(&self.node),
            .waiting => destination.waiting.append(&self.node),
            .sent, .carried => {
                destination.out += 1;
                destination.ran_out = false;
                if (self.waited) destination.out_after_wait += 1;
                if (to == .carried) destination.carried += 1;
            },
        }
    }
};

pub const Destination = struct {
    /// OWNED.
    key: []u8,
    /// How many transfers have it.
    users: usize = 0,
    /// In the order that they were given to curl.
    connecting: WalkedList = .{},
    waiting: WalkedList = .{},
    let_go: usize = 0,
    carried: usize = 0,
    /// How many requests are out.
    out: usize = 0,
    /// Of those, how many had waited for a session.
    out_after_wait: usize = 0,
    /// The connection that is being made ahead of any request (NetworkRequest.early), if no
    /// request waits for it; and the request that waits for one.
    early: ?*Place = null,
    awaits_early: ?*Place = null,
    /// The last connection that was tried here was not made in its time, and no request has gone out
    /// since: who waited for its turn meanwhile has had that time too (GitHub #2190).
    ran_out: bool = false,

    /// Whether `place` was the first to wait here for a session: the connection that the others
    /// wait for is being made for it.
    pub fn isFirstToWait(self: *const Destination, place: *const Place) bool {
        return self.out_after_wait == 0 and self.waiting.first() == &place.node;
    }

    /// Whether a transfer has a connection here, or makes one.
    pub fn isConnectedTo(self: *const Destination) bool {
        return self.connecting.len + self.waiting.len + self.out != 0;
    }

    /// `place` makes no connection ahead of others any more, or waits for none.
    fn forgetEarly(self: *Destination, place: *const Place) void {
        if (self.early == place) self.early = null;
        if (self.awaits_early == place) self.awaits_early = null;
    }

    /// How many connections are being made, or are about to be, beside the one that the first
    /// to wait has.
    pub fn beingMade(self: *const Destination) usize {
        return self.connecting.len + self.let_go;
    }
};

pub const Destinations = struct {
    allocator: Allocator,
    map: std.StringHashMapUnmanaged(*Destination) = .empty,
    guard: TombstoneGuard = .{},

    /// `place`'s transfer goes to `key`. Out of memory it is on its own.
    pub fn join(self: *Destinations, place: *Place, key: []const u8) void {
        invariant.assert(place.destination == null and place.stand == .out, @src());
        place.destination = self.find(key) catch return;
        place.destination.?.users += 1;
    }

    fn find(self: *Destinations, key: []const u8) Allocator.Error!*Destination {
        if (self.map.get(key)) |known| return known;
        const made = try self.allocator.create(Destination);
        errdefer self.allocator.destroy(made);
        made.* = .{ .key = try self.allocator.dupe(u8, key) };
        errdefer self.allocator.free(made.key);
        self.guard.beforeInsert(&self.map);
        try self.map.put(self.allocator, made.key, made);
        return made;
    }

    /// The transfer is over, or is dropped.
    pub fn leave(self: *Destinations, place: *Place) void {
        place.move(.out);
        const destination = place.destination orelse return;
        destination.forgetEarly(place);
        place.destination = null;
        destination.users -= 1;
        if (destination.users != 0) return;
        _ = self.map.remove(destination.key);
        self.guard.noteRemoval(&self.map);
        self.allocator.free(destination.key);
        self.allocator.destroy(destination);
    }

    pub fn deinit(self: *Destinations) void {
        invariant.assert(self.map.count() == 0, @src());
        self.map.deinit(self.allocator);
    }
};

const testing = std.testing;

test "a destination knows who has a connection made, who waits, and how many are out" {
    var all: Destinations = .{ .allocator = testing.allocator };
    defer all.deinit();
    var places: [5]Place = @splat(.{});
    for (&places) |*place| all.join(place, "https://a.test:443");
    const a = places[0].destination.?;
    var other: Place = .{};
    all.join(&other, "https://b.test:443");
    try testing.expect(other.destination.? != a);
    defer all.leave(&other);

    for (places[0..3]) |*place| place.move(.waiting);
    places[3].move(.connecting);
    try testing.expect(a.isFirstToWait(&places[0]) and !a.isFirstToWait(&places[1]));
    try testing.expectEqual(1, a.beingMade());
    // The first one's wait ends with its request out: nobody has a connection made for it any more.
    places[0].move(.carried);
    try testing.expectEqual(1, a.carried);
    try testing.expect(!a.isFirstToWait(&places[1]));
    places[0].move(.out);
    try testing.expectEqual(0, a.out_after_wait);
    try testing.expect(a.isFirstToWait(&places[1]));
    places[2].move(.out);
    places[2].move(.let_go);
    try testing.expectEqual(2, a.beingMade());
    places[2].move(.connecting);
    places[3].move(.sent);
    try testing.expectEqual(0, a.out_after_wait);
    try testing.expectEqual(1, a.beingMade());
    // A connection that is made ahead, and the request that waits for it, are known until they stand elsewhere or go.
    try testing.expect(a.isConnectedTo() and !other.destination.?.isConnectedTo());
    a.early = &places[2];
    a.awaits_early = &places[0];
    places[2].move(.out);
    try testing.expectEqual(null, a.early);
    all.leave(&places[0]);
    try testing.expectEqual(null, a.awaits_early);
    for (places[1..]) |*place| all.leave(place);
    try testing.expectEqual(1, all.map.count());
}
