//! A list whose members are told of something one after another, where one of them may leave the list meanwhile: a session whose handler closes its own tab, or
//! another one's. Whoever goes through it meets each member that was there as he began, but those that have left, and none twice.
//!
//! No copy is made of it for that. The lists of a renderer's sessions were copied into arrays of 64 and of 16, and the sixty-fifth session heard of no
//! navigation (GitHub #2102).
//!
//! For one thread.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

pub fn WalkedList(comptime T: type) type {
    return struct {
        const Self = @This();
        const Members = std.ArrayListUnmanaged(T);

        /// The members, in the order they came. Who only looks at them may read this; who calls something that may end one goes by `begin`.
        items: []T = &.{},
        capacity: usize = 0,
        /// Those who go through it now, the last to begin first.
        walks: ?*Walk = null,

        pub const Walk = struct {
            list: *Self,
            /// The next one's place, and that behind the last who was there.
            at: usize,
            end: usize,
            before: ?*Walk,

            pub fn next(self: *Walk) ?T {
                if (self.at == self.end) return null;
                defer self.at += 1;
                return self.list.items[self.at];
            }

            pub fn over(self: *Walk) void {
                invariant.assert(self.list.walks == self, @src());
                self.list.walks = self.before;
            }
        };

        pub fn deinit(self: *Self, allocator: Allocator) void {
            invariant.assert(self.walks == null, @src());
            var members = self.asMembers();
            members.deinit(allocator);
            self.* = .{};
        }

        /// `walk`, the caller's own, goes through the members that are there now: `defer walk.over()`.
        pub fn begin(self: *Self, walk: *Walk) void {
            walk.* = .{ .list = self, .at = 0, .end = self.items.len, .before = self.walks };
            self.walks = walk;
        }

        /// It comes behind the others, and whoever goes through them now does not meet it.
        pub fn append(self: *Self, allocator: Allocator, member: T) Allocator.Error!void {
            var members = self.asMembers();
            defer {
                self.items = members.items;
                self.capacity = members.capacity;
            }
            try members.append(allocator, member);
        }

        /// Whether `member` was there.
        pub fn remove(self: *Self, member: T) bool {
            const index = std.mem.indexOfScalar(T, self.items, member) orelse return false;
            var members = self.asMembers();
            _ = members.orderedRemove(index);
            self.items = members.items;
            var each = self.walks;
            while (each) |walk| : (each = walk.before) {
                if (index < walk.at) walk.at -= 1;
                if (index < walk.end) walk.end -= 1;
            }
            return true;
        }

        fn asMembers(self: *const Self) Members {
            var members: Members = .initBuffer(self.items.ptr[0..self.capacity]);
            members.items.len = self.items.len;
            return members;
        }
    };
}

const testing = std.testing;

test "each member that stays is met once, whichever leaves or comes meanwhile, and whoever else goes through the list" {
    var prng: std.Random.DefaultPrng = .init(2102);
    const random = prng.random();
    for (0..500) |_| {
        var list: WalkedList(u32) = .{};
        defer list.deinit(testing.allocator);
        const count = random.uintLessThan(u32, 90);
        for (0..count) |i| try list.append(testing.allocator, @intCast(i));
        // How often each was met by each of the two, and whether it left before that.
        var met: [2][200]u32 = @splat(@splat(0));
        var left: [200]bool = @splat(false);
        var next: u32 = count;

        const Step = struct {
            fn run(of: *WalkedList(u32), r: std.Random, new: *u32, gone: *[200]bool) !void {
                switch (r.uintLessThan(u8, 6)) {
                    0, 1 => if (of.items.len > 0) {
                        const member = of.items[r.uintLessThan(usize, of.items.len)];
                        try testing.expect(of.remove(member));
                        try testing.expect(!of.remove(member));
                        gone[member] = true;
                    },
                    2 => if (new.* < 200) {
                        try of.append(testing.allocator, new.*);
                        new.* += 1;
                    },
                    else => {},
                }
            }
        };
        const inner_at = random.uintLessThan(u32, 90);
        var outer: WalkedList(u32).Walk = undefined;
        list.begin(&outer);
        defer outer.over();
        while (outer.next()) |member| {
            met[0][member] += 1;
            try Step.run(&list, random, &next, &left);
            if (member != inner_at) continue;
            const there = next;
            var gone: [200]bool = left;
            var inner: WalkedList(u32).Walk = undefined;
            list.begin(&inner);
            defer inner.over();
            while (inner.next()) |other| {
                met[1][other] += 1;
                try Step.run(&list, random, &next, &gone);
            }
            for (0..there) |i| {
                try testing.expect(met[1][i] <= 1);
                if (!gone[i]) try testing.expectEqual(1, met[1][i]);
            }
            for (there..200) |i| try testing.expectEqual(0, met[1][i]);
            left = gone;
        }
        for (0..count) |i| {
            try testing.expect(met[0][i] <= 1);
            if (!left[i]) try testing.expectEqual(1, met[0][i]);
        }
        for (count..200) |i| try testing.expectEqual(0, met[0][i]);
    }
}
