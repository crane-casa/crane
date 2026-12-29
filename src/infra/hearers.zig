//! Not Infra's: those who are told what changes in a thing that several threads share (`Hearers`). A browser
//! context's cookies and its local storage have one, whose hearers are its Browsers and its pages' processes.
//!
//! Each of them is told, however many there are: a page that keeps a copy of what it has read would have an old
//! one from then on. The list is the hearers themselves, so there is no memory that could be missing for one
//! more of them, nor for telling them.
//!
//! None is told under the lock: what is called may change the same thing again, or take its time. Whoever tells
//! them keeps his place in the list by the hearer that he is at: one with a call under way is not taken out.

const std = @import("std");
const invariant = @import("invariant");

/// `T` is a hearer, with these fields of this list's:
///
///     next: ?*T = null,
///     calls: std.atomic.Value(u32) = .init(0),
///     leaves: bool = false,
pub fn Hearers(comptime T: type) type {
    return struct {
        const Self = @This();

        /// So many are told for each time that the lock is taken.
        const at_once = 16;

        /// Protects the list, and each hearer's fields but `calls`, which only grows under it.
        mutex: std.Io.Mutex = .init,
        /// The last that came.
        first: ?*T = null,

        pub fn isEmpty(self: *Self) bool {
            self.lock();
            defer self.unlock();
            return self.first == null;
        }

        /// `hearer` is told of every change from now until `remove`, and stays where it is until then.
        pub fn add(self: *Self, hearer: *T) void {
            self.lock();
            defer self.unlock();
            hearer.next = self.first;
            self.first = hearer;
        }

        /// `hearer` hears nothing more: once this returns no call to it is under way or will begin. Never from
        /// inside such a call. Whether it was in the list.
        pub fn remove(self: *Self, hearer: *T) bool {
            while (true) {
                {
                    self.lock();
                    defer self.unlock();
                    // Nobody begins a call to it, so those under way are the last.
                    hearer.leaves = true;
                    if (hearer.calls.load(.acquire) == 0) {
                        hearer.leaves = false;
                        var link = &self.first;
                        while (link.*) |current| : (link = &current.next) if (current == hearer) {
                            link.* = current.next;
                            hearer.next = null;
                            return true;
                        };
                        return false;
                    }
                }
                std.Thread.yield() catch {};
            }
        }

        /// `call(context, hearer)` for each hearer but `except`, on this thread. One that comes meanwhile may hear
        /// of it or not.
        pub fn tell(self: *Self, except: ?*const T, context: anytype, comptime call: fn (@TypeOf(context), *T) void) void {
            // Whom this is at: his call has returned and still counts.
            var last: ?*T = null;
            while (true) {
                var told: [at_once]*T = undefined;
                var count: usize = 0;
                {
                    self.lock();
                    defer self.unlock();
                    var next = if (last) |hearer| hearer.next else self.first;
                    while (next) |hearer| : (next = hearer.next) {
                        if (count == told.len) break;
                        if (hearer == except or hearer.leaves) continue;
                        _ = hearer.calls.fetchAdd(1, .monotonic);
                        told[count] = hearer;
                        count += 1;
                    }
                    if (last) |hearer| over(hearer);
                }
                for (told[0..count], 1..) |hearer, n| {
                    call(context, hearer);
                    if (n < told.len) over(hearer);
                }
                if (count < told.len) return;
                last = told[told.len - 1];
            }
        }

        fn over(hearer: *T) void {
            const before = hearer.calls.fetchSub(1, .release);
            invariant.assert(before != 0, @src());
        }

        fn lock(self: *Self) void {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        }

        fn unlock(self: *Self) void {
            std.Io.Threaded.mutexUnlock(&self.mutex);
        }
    };
}

const testing = std.testing;

const Counting = struct {
    next: ?*Counting = null,
    calls: std.atomic.Value(u32) = .init(0),
    leaves: bool = false,
    heard: u32 = 0,
    /// It has left: a call from now on is one too many.
    is_gone: std.atomic.Value(bool) = .init(false),
    too_late: std.atomic.Value(u32) = .init(0),

    fn hears(times: u32, self: *Counting) void {
        self.heard += times;
        if (self.is_gone.load(.acquire)) _ = self.too_late.fetchAdd(1, .monotonic);
    }
};

test "Hearers - each is told once, whether they are none, as many as are told at once, or more" {
    var many: [100]Counting = @splat(.{});
    for ([_]usize{ 0, 1, 2, 15, 16, 17, 32, 33, many.len }) |count| {
        var hearers: Hearers(Counting) = .{};
        try testing.expect(hearers.isEmpty());
        for (many[0..count]) |*one| {
            one.* = .{};
            hearers.add(one);
        }
        try testing.expectEqual(count == 0, hearers.isEmpty());
        hearers.tell(null, @as(u32, 1), Counting.hears);
        for (many[0..count]) |*one| try testing.expectEqual(1, one.heard);
        // All but one of them, whichever he is.
        for (many[0..count], 0..) |*left_out, i| {
            for (many[0..count]) |*one| one.heard = 0;
            hearers.tell(left_out, @as(u32, 1), Counting.hears);
            for (many[0..count], 0..) |*one, n| try testing.expectEqual(@intFromBool(n != i), one.heard);
        }
        // Whoever has gone is told no more, and the others are.
        for (many[0..count], 0..) |*one, i| if (i % 3 == 0) try testing.expect(hearers.remove(one));
        for (many[0..count]) |*one| one.heard = 0;
        hearers.tell(null, @as(u32, 1), Counting.hears);
        for (many[0..count], 0..) |*one, i| try testing.expectEqual(@intFromBool(i % 3 != 0), one.heard);
        for (many[0..count], 0..) |*one, i| try testing.expectEqual(i % 3 != 0, hearers.remove(one));
        try testing.expect(hearers.isEmpty());
        for (many[0..count]) |*one| try testing.expectEqual(0, one.calls.load(.monotonic));
    }
}

test "Hearers - hearers come and go while another thread tells them: those who stay miss nothing, and nobody is called who has gone" {
    const rounds = 400;
    const Teller = struct {
        fn main(hearers: *Hearers(Counting)) void {
            for (0..rounds) |_| hearers.tell(null, @as(u32, 1), Counting.hears);
        }
    };
    var hearers: Hearers(Counting) = .{};
    var stay: [40]Counting = @splat(.{});
    var go: [40]Counting = @splat(.{});
    for (&stay, &go) |*one, *other| {
        hearers.add(one);
        hearers.add(other);
    }
    var teller = try std.Thread.spawn(.{}, Teller.main, .{&hearers});
    for (0..rounds) |round| {
        const one = &go[round % go.len];
        try testing.expect(hearers.remove(one));
        one.is_gone.store(true, .release);
        std.Thread.yield() catch {};
        try testing.expectEqual(0, one.calls.load(.acquire));
        one.is_gone.store(false, .release);
        hearers.add(one);
    }
    teller.join();
    for (&stay) |*one| try testing.expectEqual(rounds, one.heard);
    for (&go) |*one| {
        try testing.expectEqual(0, one.too_late.load(.monotonic));
        try testing.expect(one.heard <= rounds);
    }
}
