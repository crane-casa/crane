//! A document's live ranges (DOM 5.5 "live range": its node document's list,
//! which the mutation algorithms update) and its NodeIterators (DOM 6.1, the
//! "NodeIterator pre-removing steps"): lists of objects the engine collects,
//! walked by steps that call into the engine.
//!
//! A walk's step calls into the engine - a live range's "set its start"
//! redraws the edge that keeps its start node (engine.traceChild), a
//! NodeIterator's new reference likewise - and an engine call that allocates
//! can start a collection. V8 runs every pending second pass in the prologue
//! of a collection ("Ensure that all pending phantom callbacks are invoked",
//! Heap::CollectGarbage, src/heap/heap.cc), so the teardowns of the ranges
//! script let go of since the previous collection run there: inside the
//! walk, each removing its range from the list being walked. A walk that held
//! a slice of the list read the slot a removal vacated, which
//! `orderedRemove` fills with undefined - SIGSEGV at 0xaaaaaaaaaaaaaaaa in
//! the live-range pre-remove steps (lane rangeuaf: Codex row 73's
//! sl2-cost-selection.html; 21,843 of 37,733 ranges left during one walk).
//!
//! So a walk never holds a slice. It has the entry the next step is of, and
//! `remove` moves every walk in progress past an entry that goes: Gecko's
//! nsTObserverArray (xpcom/ds/nsTObserverArray.h,
//! `nsAutoTObserverArray::RemoveElementAt` -> `AdjustIterators`), which Gecko
//! keeps its mutation observers - nsRange among them - in for the same reason.
//! Every entry still on the list is visited once, whatever left before or
//! after the place, and none twice; an entry added during a walk is visited too
//! (Gecko's ForwardIterator; nothing adds one during these walks). Blink's
//! Document::DidMoveTreeToNewDocument copies its ranges_ before a step that
//! edits it; a copy here would hold entries a teardown frees.
//!
//! An entry is on the list by a link in the object itself, so it comes and goes
//! in a constant number of steps and neither needs memory. In an array it was
//! searched for from the start and all behind it moved up: a page that made
//! ranges in a loop paid for every one that waited to be collected, again for
//! each one that went (lane bind621, GitHub #827). Blink keeps a document's
//! ranges and its media query lists in hash sets of weak members
//! (core/dom/document.h ranges_, core/css/media_query_matcher.h media_lists_);
//! a Gecko range is an element of a linked list itself (dom/base/
//! AbstractRange.h, mozilla::LinkedListElement), as here.
//!
//! A walk does not keep the entry it is on: a teardown during that entry's
//! own step would free it under the step. That is the engine's to prevent
//! (lane rangeuaf, part 2), not the list's.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");

/// The list of `T`s (an object pointer) that its owner adds to, removes from
/// and walks, in the order they were added; `remove` may run during a walk -
/// one in progress on this list, and any walk nested in it. The list stays
/// where it is while anything is on it.
pub fn LiveList(comptime T: type) type {
    return struct {
        const Self = @This();

        first: ?*Link = null,
        last: ?*Link = null,
        length: usize = 0,
        /// The walks in progress on this list, innermost first. Each lives
        /// on its walker's stack, between `beginWalk` and `endWalk`.
        walks: ?*Walk = null,
        /// A test's: called in each step of a walk in progress, with the step's entry in hand.
        on_step: if (builtin.is_test) ?StepHook else void = if (builtin.is_test) null else {},

        pub const StepHook = struct {
            context: *anyopaque,
            call: *const fn (context: *anyopaque, list: *Self) void,
        };

        pub const empty: Self = .{};

        /// An object's place on the list, in the object: it stays where it is
        /// while it is on one. The list's to read and write.
        pub const Link = struct {
            entry: T = undefined,
            /// The list it is on; null for none.
            list: ?*Self = null,
            previous: ?*Link = null,
            next: ?*Link = null,
        };

        /// One pass over the list. `next` is what the next call to
        /// `nextEntry` returns, as nsTObserverArray's mPosition.
        pub const Walk = struct {
            list: *Self,
            next: ?*Link,
            outer: ?*Walk,

            /// The next entry still on the list, or null at its end.
            pub fn nextEntry(self: *Walk) ?T {
                const link = self.next orelse return null;
                @import("work_counts.zig").add(.live_visits);
                self.next = link.next;
                const entry = link.entry;
                if (comptime builtin.is_test) self.stepped();
                return entry;
            }

            /// A test build's: an entry was taken of this walk, here or by one that goes over the links itself (Range's `nextIn`).
            pub fn stepped(self: *Walk) void {
                if (self.list.walks == self) if (self.list.on_step) |hook| hook.call(hook.context, self.list);
            }
        };

        pub fn isEmpty(self: *const Self) bool {
            return self.first == null;
        }

        pub fn count(self: *const Self) usize {
            return self.length;
        }

        /// Add `entry` at the end, by `link`, which is on no list that
        /// lives. A walk in progress visits it.
        pub fn add(self: *Self, link: *Link, entry: T) void {
            link.* = .{ .entry = entry, .list = self, .previous = self.last };
            if (self.last) |last| last.next = link else self.first = link;
            self.last = link;
            self.length += 1;
            var walk = self.walks;
            while (walk) |w| : (walk = w.outer) {
                if (w.next == null) w.next = link;
            }
        }

        /// Remove the entry of `link`, if it is on this list - its owner's
        /// teardown, or a live range moving to another document. Every walk in
        /// progress still visits each entry it had not reached, once.
        pub fn remove(self: *Self, link: *Link) void {
            if (link.list != self) return;
            var walk = self.walks;
            while (walk) |w| : (walk = w.outer) {
                if (w.next == link) w.next = link.next;
            }
            if (link.previous) |previous| previous.next = link.next else self.first = link.next;
            if (link.next) |next| next.previous = link.previous else self.last = link.previous;
            self.length -= 1;
            link.* = .{};
        }

        /// `remove` for an entry that only knows its own link, whose list stands if it is on one.
        pub fn leave(link: *Link) void {
            if (link.list) |list| list.remove(link);
        }

        pub fn contains(self: *const Self, link: *const Link) bool {
            return link.list == self;
        }

        /// Start a walk; `walk` stays where it is until `endWalk(walk)`.
        ///
        /// ```zig
        /// var walk: List.Walk = undefined;
        /// list.beginWalk(&walk);
        /// defer list.endWalk(&walk);
        /// while (walk.nextEntry()) |entry| { ... }
        /// ```
        pub fn beginWalk(self: *Self, walk: *Walk) void {
            walk.* = .{ .list = self, .next = self.first, .outer = self.walks };
            self.walks = walk;
        }

        /// A walk for a pass that only reads the entries until a step of its own can change the list, if one ever
        /// does: `joinWalk` before that step, and then `endWalk`. Until then nothing may leave the list.
        pub fn unlistedWalk(self: *Self) Walk {
            return .{ .list = self, .next = self.first, .outer = null };
        }

        /// Make `walk`, begun by `unlistedWalk`, a walk in progress from the place it is at. It stays where it is until
        /// `endWalk(walk)`.
        pub fn joinWalk(self: *Self, walk: *Walk) void {
            invariant.assert(walk.list == self and (walk.next == null or walk.next.?.list == self), @src());
            walk.outer = self.walks;
            self.walks = walk;
        }

        /// End `walk`, the innermost walk in progress (walks nest).
        pub fn endWalk(self: *Self, walk: *Walk) void {
            invariant.assert(self.walks == walk, @src());
            self.walks = walk.outer;
        }
    };
}

// =============================================================================
// Tests: entries removed while a walk is in progress
// =============================================================================

const testing = std.testing;
const List = LiveList(*const u8);

/// Ten distinct entries, each with its link, and a list of the first of them.
const Entries = struct {
    numbers: [10]u8 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 },
    links: [10]List.Link = @splat(.{}),
    list: List = .empty,

    fn fill(self: *Entries, n: usize) void {
        for (0..n) |i| self.add(i);
    }

    fn add(self: *Entries, i: usize) void {
        self.list.add(&self.links[i], &self.numbers[i]);
    }

    fn remove(self: *Entries, i: usize) void {
        self.list.remove(&self.links[i]);
    }

    /// The entries the list has, by its links in both directions.
    fn expect(self: *Entries, expected: []const u8) !void {
        var forward: std.ArrayListUnmanaged(u8) = .empty;
        defer forward.deinit(testing.allocator);
        var link = self.list.first;
        while (link) |l| : (link = l.next) try forward.append(testing.allocator, l.entry.*);
        try testing.expectEqualSlices(u8, expected, forward.items);
        link = self.list.last;
        var i = expected.len;
        while (link) |l| : (link = l.previous) {
            i -= 1;
            try testing.expectEqual(expected[i], l.entry.*);
        }
        try testing.expectEqual(@as(usize, 0), i);
        try testing.expectEqual(expected.len, self.list.count());
        for (&self.links, 0..) |*l, n| try testing.expectEqual(std.mem.indexOfScalar(u8, expected, @intCast(n)) != null, self.list.contains(l));
    }
};

/// Walk the list; at each entry visited, `step` may remove entries. Returns
/// the entries visited, in order.
fn walkRemoving(entries: *Entries, visited: *std.ArrayListUnmanaged(u8), comptime step: fn (entries: *Entries, current: usize) void) !void {
    var walk: List.Walk = undefined;
    entries.list.beginWalk(&walk);
    defer entries.list.endWalk(&walk);
    while (walk.nextEntry()) |current| {
        try visited.append(testing.allocator, current.*);
        step(entries, current.*);
    }
}

fn expectVisited(visited: []const u8, expected: []const u8) !void {
    try testing.expectEqualSlices(u8, expected, visited);
}

test "a walk with no removal visits every entry once, in order" {
    var entries: Entries = .{};
    entries.fill(5);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    try walkRemoving(&entries, &visited, struct {
        fn step(_: *Entries, _: usize) void {}
    }.step);
    try expectVisited(visited.items, &.{ 0, 1, 2, 3, 4 });
}

test "a walk that joins at an entry visits each one that is left once, whatever goes from then on" {
    var entries: Entries = .{};
    entries.fill(6);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    var walk = entries.list.unlistedWalk();
    while (walk.nextEntry()) |current| {
        try visited.append(testing.allocator, current.*);
        // Two entries read, and the third one's step takes one behind the walk, itself and one ahead.
        if (current.* != 2) continue;
        entries.list.joinWalk(&walk);
        entries.remove(0);
        entries.remove(current.*);
        entries.remove(4);
    }
    entries.list.endWalk(&walk);
    try expectVisited(visited.items, &.{ 0, 1, 2, 3, 5 });
    // A pass that never joins leaves the list as it was.
    var quiet = entries.list.unlistedWalk();
    var count: usize = 0;
    while (quiet.nextEntry()) |_| count += 1;
    try testing.expectEqual(@as(usize, 3), count);
    try testing.expect(entries.list.walks == null);
    try entries.expect(&.{ 1, 3, 5 });
}

test "removing the current entry visits the one after it next" {
    var entries: Entries = .{};
    entries.fill(5);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    try walkRemoving(&entries, &visited, struct {
        fn step(e: *Entries, current: usize) void {
            if (current == 2) e.remove(current);
        }
    }.step);
    try expectVisited(visited.items, &.{ 0, 1, 2, 3, 4 });
    try entries.expect(&.{ 0, 1, 3, 4 });
}

test "removing entries before the cursor skips nothing and repeats nothing" {
    var entries: Entries = .{};
    entries.fill(8);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    // At 5: the previous entry (adjacent) and the first two go - the shape
    // of a collection's teardowns, which free ranges already walked.
    try walkRemoving(&entries, &visited, struct {
        fn step(e: *Entries, current: usize) void {
            if (current != 5) return;
            e.remove(4);
            e.remove(0);
            e.remove(1);
        }
    }.step);
    try expectVisited(visited.items, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
    try entries.expect(&.{ 2, 3, 5, 6, 7 });
}

test "removing entries after the cursor: the walk never reaches them" {
    var entries: Entries = .{};
    entries.fill(8);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    // At 2: the next entry (adjacent) and the last go.
    try walkRemoving(&entries, &visited, struct {
        fn step(e: *Entries, current: usize) void {
            if (current != 2) return;
            e.remove(3);
            e.remove(7);
        }
    }.step);
    try expectVisited(visited.items, &.{ 0, 1, 2, 4, 5, 6 });
}

test "removing entries on both sides of the cursor and the current one" {
    var entries: Entries = .{};
    entries.fill(10);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    // At 4: entries already visited (0, 1, 3), the current one, the next one
    // (adjacent) and a later one (8) go, in no particular order. Each entry
    // still on the list is visited exactly once.
    try walkRemoving(&entries, &visited, struct {
        fn step(e: *Entries, current: usize) void {
            if (current != 4) return;
            for ([_]usize{ 0, 3, 4, 5, 8, 1 }) |i| e.remove(i);
        }
    }.step);
    try expectVisited(visited.items, &.{ 0, 1, 2, 3, 4, 6, 7, 9 });
    try entries.expect(&.{ 2, 6, 7, 9 });
}

test "removing every entry ends the walk" {
    var entries: Entries = .{};
    entries.fill(6);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    try walkRemoving(&entries, &visited, struct {
        fn step(e: *Entries, current: usize) void {
            if (current != 1) return;
            for (0..6) |i| e.remove(i);
        }
    }.step);
    try expectVisited(visited.items, &.{ 0, 1 });
    try testing.expect(entries.list.isEmpty());
    try entries.expect(&.{});
}

test "an entry added during a walk is visited; removing one not on the list changes nothing" {
    var entries: Entries = .{};
    entries.fill(3);
    var visited: std.ArrayListUnmanaged(u8) = .empty;
    defer visited.deinit(testing.allocator);
    try walkRemoving(&entries, &visited, struct {
        fn step(e: *Entries, current: usize) void {
            if (current != 1) return;
            e.remove(9);
            e.add(9);
        }
    }.step);
    try expectVisited(visited.items, &.{ 0, 1, 2, 9 });
    try entries.expect(&.{ 0, 1, 2, 9 });
}

test "a nested walk and the walk around it both stay whole when entries go" {
    var entries: Entries = .{};
    entries.fill(6);
    var outer_seen: std.ArrayListUnmanaged(u8) = .empty;
    defer outer_seen.deinit(testing.allocator);
    var inner_seen: std.ArrayListUnmanaged(u8) = .empty;
    defer inner_seen.deinit(testing.allocator);

    var outer: List.Walk = undefined;
    entries.list.beginWalk(&outer);
    defer entries.list.endWalk(&outer);
    while (outer.nextEntry()) |current| {
        try outer_seen.append(testing.allocator, current.*);
        if (current.* != 2) continue;
        // A step of entry 2 walks the list again; at 4 of that inner walk,
        // 1, 2 (the outer walk's current) and 5 go.
        var inner: List.Walk = undefined;
        entries.list.beginWalk(&inner);
        defer entries.list.endWalk(&inner);
        while (inner.nextEntry()) |e| {
            try inner_seen.append(testing.allocator, e.*);
            if (e.* == 4) {
                entries.remove(1);
                entries.remove(2);
                entries.remove(5);
            }
        }
    }
    try expectVisited(inner_seen.items, &.{ 0, 1, 2, 3, 4 });
    try expectVisited(outer_seen.items, &.{ 0, 1, 2, 3, 4 });
    try entries.expect(&.{ 0, 3, 4 });
}

test "an entry that left can come back, at the end, and a link of a list that is gone can join another" {
    var entries: Entries = .{};
    entries.fill(4);
    entries.remove(1);
    entries.add(1);
    try entries.expect(&.{ 0, 2, 3, 1 });
    // A document that ends first says nothing to what is on its list.
    entries.list = .empty;
    var next: List = .empty;
    next.add(&entries.links[2], &entries.numbers[2]);
    try testing.expect(next.contains(&entries.links[2]) and !entries.list.contains(&entries.links[2]));
    try testing.expectEqual(@as(usize, 1), next.count());
    next.remove(&entries.links[2]);
    try testing.expect(next.isEmpty());
}
