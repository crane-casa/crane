//! A list of things that have their own links, which can be gone through while they come and go:
//! what is called for one may end it, the next, or any other, and begin new ones (GitHub #2073).

const std = @import("std");
const invariant = @import("invariant");

pub const WalkedList = struct {
    list: std.DoublyLinkedList = .{},
    len: usize = 0,
    /// Its owner has put something in that is not where it belongs (`sort`).
    is_mixed: bool = false,
    /// Who goes through it now, the last to begin first.
    walks: ?*Walk = null,

    pub const Node = std.DoublyLinkedList.Node;

    /// From the first to the last, those that join at the end while it goes on among them:
    /// `begin`, `next` until there is none, `end`. It stays where it is meanwhile.
    pub const Walk = struct {
        of: *WalkedList,
        coming: ?*Node,
        outer: ?*Walk,

        pub fn next(self: *Walk) ?*Node {
            const node = self.coming orelse return null;
            self.coming = node.next;
            return node;
        }

        pub fn end(self: *Walk) void {
            self.of.walks = self.outer;
        }
    };

    pub fn begin(self: *WalkedList, walk: *Walk) void {
        walk.* = .{ .of = self, .coming = self.list.first, .outer = self.walks };
        self.walks = walk;
    }

    pub fn first(self: *const WalkedList) ?*Node {
        return self.list.first;
    }

    pub fn append(self: *WalkedList, node: *Node) void {
        self.insertBehind(self.list.last, node);
    }

    /// Behind `before`, or first (null).
    pub fn insertBehind(self: *WalkedList, before: ?*Node, node: *Node) void {
        if (before) |one| self.list.insertAfter(one, node) else self.list.prepend(node);
        self.len += 1;
        // Whoever would have gone on with what is behind it now has it too.
        var walk = self.walks;
        while (walk) |one| : (walk = one.outer) {
            if (one.coming == node.next) one.coming = node;
        }
    }

    pub fn remove(self: *WalkedList, node: *Node) void {
        var walk = self.walks;
        while (walk) |one| : (walk = one.outer) {
            if (one.coming == node) one.coming = node.next;
        }
        self.list.remove(node);
        self.len -= 1;
        node.* = .{};
    }

    pub fn popFirst(self: *WalkedList) ?*Node {
        const node = self.list.first orelse return null;
        self.remove(node);
        return node;
    }

    /// Put it in the order that `isBefore` says; those of which neither is before the other stay
    /// as they were. While nobody goes through it.
    pub fn sort(self: *WalkedList, comptime isBefore: fn (a: *Node, b: *Node) bool) void {
        invariant.assert(self.walks == null, @src());
        self.is_mixed = false;
        if (self.isSorted(isBefore)) return;
        // Runs of `width`, two at a time, become one.
        var head = self.list.first;
        var width: usize = 1;
        while (width < self.len) : (width *= 2) {
            var rest = head;
            var tail: ?*Node = null;
            head = null;
            while (rest != null) {
                var a = rest;
                var b = rest;
                var of_a: usize = 0;
                while (of_a < width and b != null) : (of_a += 1) b = b.?.next;
                var of_b = width;
                while (of_a != 0 or (of_b != 0 and b != null)) {
                    const takes_b = of_a == 0 or (of_b != 0 and b != null and isBefore(b.?, a.?));
                    const node = if (takes_b) b.? else a.?;
                    if (takes_b) {
                        b = node.next;
                        of_b -= 1;
                    } else {
                        a = node.next;
                        of_a -= 1;
                    }
                    if (tail) |last| last.next = node else head = node;
                    tail = node;
                }
                rest = b;
            }
            tail.?.next = null;
        }
        var before: ?*Node = null;
        var at = head;
        while (at) |node| : (at = node.next) {
            node.prev = before;
            before = node;
        }
        self.list = .{ .first = head, .last = before };
    }

    /// The first by that order, where only what `is_mixed` says is out of it.
    pub fn firstInOrder(self: *WalkedList, comptime isBefore: fn (a: *Node, b: *Node) bool) ?*Node {
        if (self.is_mixed) self.sort(isBefore);
        return self.list.first;
    }

    fn isSorted(self: *const WalkedList, comptime isBefore: fn (a: *Node, b: *Node) bool) bool {
        var at = self.list.first orelse return true;
        while (at.next) |next| : (at = next) if (isBefore(next, at)) return false;
        return true;
    }
};

const testing = std.testing;

const Thing = struct {
    name: u8,
    /// Where it was before it was sorted.
    was: u8 = 0,
    node: WalkedList.Node = .{},

    fn isBefore(a: *WalkedList.Node, b: *WalkedList.Node) bool {
        return of(a).name < of(b).name;
    }

    fn of(node: *WalkedList.Node) *Thing {
        return @fieldParentPtr("node", node);
    }
};

test "one goes through it while others go, and while others come" {
    var things: [6]Thing = undefined;
    var list: WalkedList = .{};
    for (&things, "abcdef") |*thing, name| {
        thing.* = .{ .name = name };
        if (name != 'f') list.append(&thing.node);
    }
    var walk: WalkedList.Walk = undefined;
    list.begin(&walk);
    var seen: [8]u8 = undefined;
    var count: usize = 0;
    while (walk.next()) |node| {
        const thing = Thing.of(node);
        seen[count] = thing.name;
        count += 1;
        switch (thing.name) {
            // The one that comes next, itself, and one behind both.
            'a' => for ([_]usize{ 1, 0, 3 }) |i| list.remove(&things[i].node),
            // One joins as the last is seen.
            'e' => list.append(&things[5].node),
            else => {},
        }
    }
    walk.end();
    try testing.expectEqualStrings("acef", seen[0..count]);
    try testing.expectEqual(3, list.len);
    try testing.expectEqual(null, list.walks);
}

test "a second one goes through it inside the first, and ends all of them" {
    var things: [4]Thing = undefined;
    var list: WalkedList = .{};
    for (&things, "abcd") |*thing, name| {
        thing.* = .{ .name = name };
        list.append(&thing.node);
    }
    var outer: WalkedList.Walk = undefined;
    list.begin(&outer);
    defer outer.end();
    try testing.expectEqual('a', Thing.of(outer.next().?).name);
    {
        var inner: WalkedList.Walk = undefined;
        list.begin(&inner);
        defer inner.end();
        while (inner.next()) |node| list.remove(node);
    }
    try testing.expectEqual(null, outer.next());
    try testing.expectEqual(0, list.len);
}

test "the first is the first in order once somebody says that they are mixed" {
    var things: [3]Thing = undefined;
    var list: WalkedList = .{};
    for (&things, "bca") |*thing, name| {
        thing.* = .{ .name = name };
        list.append(&thing.node);
    }
    try testing.expectEqual('b', Thing.of(list.firstInOrder(Thing.isBefore).?).name);
    list.is_mixed = true;
    for ("abc") |name| {
        const node = list.firstInOrder(Thing.isBefore).?;
        try testing.expectEqual(name, Thing.of(node).name);
        try testing.expect(!list.is_mixed);
        list.remove(node);
    }
    try testing.expectEqual(null, list.firstInOrder(Thing.isBefore));
}

test "it is sorted, and those that are equal stay in their order" {
    var prng: std.Random.DefaultPrng = .init(2073);
    var things: [97]Thing = undefined;
    for (0..things.len + 1) |count| {
        var list: WalkedList = .{};
        for (things[0..count], 0..) |*thing, i| {
            thing.* = .{ .name = prng.random().uintLessThan(u8, 20), .was = @intCast(i) };
            list.append(&thing.node);
        }
        list.sort(Thing.isBefore);
        try testing.expectEqual(count, list.len);
        var seen: usize = 0;
        var before: ?*WalkedList.Node = null;
        var at = list.first();
        while (at) |node| : (at = node.next) {
            seen += 1;
            try testing.expectEqual(before, node.prev);
            if (before) |one| {
                const a = Thing.of(one);
                const b = Thing.of(node);
                try testing.expect(a.name < b.name or (a.name == b.name and a.was < b.was));
            }
            before = node;
        }
        try testing.expectEqual(count, seen);
        try testing.expectEqual(before, list.list.last);
    }
}
