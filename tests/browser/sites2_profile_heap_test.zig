//! What a Profile's heap has freed goes back to the system (GitHub #2012, whose decoder showed it): the network of a Profile's Browsers has its bodies and its decoders there, and no
//! event loop is the heap's own. The Profile's thread gives back what has rested there, and all that is free at a critical notice. Before, up to 4 MB stayed for as long as
//! the program ran. (Until GitHub #2197 the idle loops of the Profile's Browsers did it, which do not hear of what is freed while they sleep.)

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;
const Profile = browser_mod.Profile;
const Scope = @typeInfo(@FieldType(Profile, "scope")).pointer.child;
const Engine = @typeInfo(@typeInfo(@typeInfo(@TypeOf(Scope.existingHeapEngine)).@"fn".return_type.?).optional.child).pointer.child;

/// The heap of `profile`; null where general memory is the host's allocator's.
fn heapOf(profile: *Profile) ?*Engine {
    const heap = profile.scope.existingHeapEngine() orelse return null;
    return if (profile.scope.general) heap else null;
}

/// What a body of 1 MB leaves: a block of bytes, and one of an object's size. From a thread of its own, as the network's is.
fn leaveBodies(profile: *Profile) !void {
    const Network = struct {
        fn run(allocator: std.mem.Allocator) void {
            for ([_]usize{ 1 << 20, 300_000, 40_000 }) |size| {
                const bytes = allocator.rawAlloc(size, .@"1", @returnAddress()) orelse return;
                @memset(bytes[0..size], 7);
                allocator.rawFree(bytes[0..size], .@"1", @returnAddress());
            }
            const state = allocator.alloc(u64, 5_000) catch return;
            allocator.free(state);
        }
    };
    (try std.Thread.spawn(.{}, Network.run, .{profile.scope.allocator})).join();
}

const Waiting = struct {
    /// Spans that are free and take memory still.
    fn of(heap: *Engine) usize {
        const stats = heap.stats();
        return stats.bytes.spans_empty + stats.objects.spans_empty;
    }
};

test "what the network leaves in a Profile's heap goes back once it has rested, whether a Browser is there or not" {
    const profile = try Profile.create(testing.allocator, .{});
    defer profile.release();
    const heap = heapOf(profile) orelse return error.SkipZigTest;
    for (0..4) |round| {
        const since: give_up.Elapsed = .start();
        try leaveBodies(profile);
        const rests: give_up.Deadline = .default();
        while (Waiting.of(heap) != 0) {
            try rests.check("the Profile's thread, which gives back what has rested");
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        // Not at once: the next body can have the same pages, for 200 ms. (The first round may meet the look that the thread takes a moment after it starts.)
        if (round != 0) try since.expectAtLeast(100, "what was freed in the Profile's heap");
    }
}

// GitHub #2197: the test with the takers below, whose threads give back what they hold as they end, waited a minute for a Browser's loop that had found nothing to give back a
// moment before.
test "what the network leaves in a Profile's heap goes back, however long its Browser has been idle" {
    const profile = try Profile.create(testing.allocator, .{});
    defer profile.release();
    const heap = heapOf(profile) orelse return error.SkipZigTest;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .profile = profile });
    defer browser.deinit();
    const loop = browser.event_loop orelse return error.NoEventLoop;
    // Until the loop has given back all that there was, and looks no more.
    const idled: give_up.Deadline = .default();
    while (!loop.heap_decommit_idle_done or Waiting.of(heap) != 0) {
        _ = loop.runOnceBlocking(40);
        try idled.check("a loop with nothing left to do");
    }
    // The network's thread tells no loop of what it frees.
    try leaveBodies(profile);
    try testing.expect(Waiting.of(heap) >= 64);
    const gone: give_up.Deadline = .default();
    while (Waiting.of(heap) != 0) {
        _ = loop.runOnceBlocking(40);
        gone.check("what was freed behind the idle loop's back") catch |err| {
            std.debug.print("{d} spans wait still\n", .{Waiting.of(heap)});
            return err;
        };
    }
}

fn relieve(profile: *Profile) void {
    profile.scope.existing(browser_mod.ProfileThread).?.relieve(.critical);
}

fn untilNothingWaits(heap: *Engine) !void {
    const waiting: give_up.Deadline = .default();
    while (Waiting.of(heap) != 0) {
        try waiting.check("the Profile's thread at a critical notice");
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
}

test "at a critical notice a Profile's thread gives back what waits in its heap, each Profile's own" {
    var profiles: [2]*Profile = undefined;
    for (&profiles, 0..) |*profile, i| {
        errdefer for (profiles[0..i]) |made| made.release();
        profile.* = try Profile.create(testing.allocator, .{});
    }
    defer for (profiles) |profile| profile.release();
    if (heapOf(profiles[0]) == null) return error.SkipZigTest;
    for (profiles) |profile| try leaveBodies(profile);
    relieve(profiles[0]);
    try untilNothingWaits(heapOf(profiles[0]).?);
    // The other one has heard nothing yet.
    try testing.expect(Waiting.of(heapOf(profiles[1]).?) >= 64);
    relieve(profiles[1]);
    try untilNothingWaits(heapOf(profiles[1]).?);
}

/// A poisoning leak-checker (tests/AGENTS.md: never a bare std.heap.DebugAllocator).
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 });

/// A thread that takes blocks of every size and gives them back.
const Taker = struct {
    allocator: std.mem.Allocator,
    seed: u64,
    done: std.atomic.Value(bool) = .init(false),
    rounds: std.atomic.Value(u32) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),

    /// Each block has its own bytes for as long as it lives.
    fn run(self: *@This()) void {
        const allocator = self.allocator;
        var prng: std.Random.DefaultPrng = .init(self.seed);
        const random = prng.random();
        var held: [12][]u8 = @splat(&.{});
        while (!self.done.load(.acquire)) {
            const i = random.uintLessThan(usize, held.len);
            if (held[i].len != 0) {
                for ([_]usize{ 0, held[i].len / 2, held[i].len - 1 }) |at| if (held[i][at] != @as(u8, @truncate(i + 1))) self.failed.store(true, .release);
                allocator.rawFree(held[i], .@"1", @returnAddress());
                held[i] = &.{};
            }
            const size = @as(usize, 1) << random.intRangeAtMost(u6, 8, 20);
            const block = allocator.rawAlloc(size, .@"1", @returnAddress()) orelse break;
            held[i] = block[0..size];
            for ([_]usize{ 0, size / 2, size - 1 }) |at| held[i][at] = @truncate(i + 1);
            _ = self.rounds.fetchAdd(1, .acq_rel);
        }
        for (held) |block| if (block.len != 0) allocator.rawFree(block, .@"1", @returnAddress());
    }
};

test "a Profile's heap gives back while other threads take from it and give to it, and until its last Browser has ended" {
    var memory: [3]LeakChecked = .{ .init, .init, .init };
    defer for (&memory) |*own| testing.expect(own.deinit() == .ok) catch @panic("leak");
    const profile = try Profile.create(memory[0].allocator(), .{});
    var held = true;
    defer if (held) profile.release();
    const heap = heapOf(profile) orelse return error.SkipZigTest;
    // Two Browsers whose loops are idle nearly all the time, each on its own thread.
    const first = try BrowserHost.start(memory[1].allocator(), .{ .snapshot_path = "", .profile = profile });
    var first_runs = true;
    defer if (first_runs) first.stop();
    const second = try BrowserHost.start(memory[2].allocator(), .{ .snapshot_path = "", .profile = profile });
    defer second.stop();
    {
        var takers: [2]Taker = .{ .{ .allocator = profile.scope.allocator, .seed = testing.random_seed }, .{ .allocator = profile.scope.allocator, .seed = testing.random_seed +% 1 } };
        var threads: [2]std.Thread = undefined;
        for (&threads, &takers) |*thread, *taker| thread.* = try std.Thread.spawn(.{}, Taker.run, .{taker});
        defer for (&threads, &takers) |thread, *taker| {
            taker.done.store(true, .release);
            thread.join();
        };
        // Until each has gone round often, with a notice now and then; and one Browser ends meanwhile.
        const going: give_up.Deadline = .default();
        for ([_]u32{ 200, 400, 600, 800 }) |rounds| {
            for (&takers) |*taker| while (taker.rounds.load(.acquire) < rounds) {
                try going.check("the threads that take and give");
                try turn(first_runs, first);
                std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
            };
            relieve(profile);
            if (rounds == 400) {
                first.stop();
                first_runs = false;
            }
        }
        for (&takers) |*taker| try testing.expect(!taker.failed.load(.acquire));
    }
    // The last Browser gives back what they left, without anybody else holding the Profile.
    held = false;
    profile.release();
    try untilNothingWaits(heap);
}

/// The Browser's loop turns: a call that does nothing.
fn turn(runs: bool, host: *BrowserHost) !void {
    const Nothing = struct {
        fn run(_: ?*anyopaque, _: *Browser) void {}
    };
    if (runs) try host.call(null, Nothing.run);
}

test "any number of threads may have a Profile's heap give back at once, and nothing goes that somebody has" {
    // An idle turn of each of its Browsers, at the same moment: what they call (event_loop.zig `decommitWhenIdle`), whatever the age.
    const Giver = struct {
        engine: *Engine,
        done: *std.atomic.Value(bool),
        calls: std.atomic.Value(u32) = .init(0),

        fn run(self: *@This()) void {
            while (!self.done.load(.acquire)) {
                _ = self.engine.decommitSharedAged(self.engine.now_ms.load(.monotonic), 0);
                _ = self.calls.fetchAdd(1, .acq_rel);
            }
        }
    };
    var memory: LeakChecked = .init;
    defer testing.expect(memory.deinit() == .ok) catch @panic("leak");
    const profile = try Profile.create(memory.allocator(), .{});
    defer profile.release();
    const heap = heapOf(profile) orelse return error.SkipZigTest;
    var takers: [2]Taker = undefined;
    for (&takers, 0..) |*taker, i| taker.* = .{ .allocator = profile.scope.allocator, .seed = testing.random_seed +% i };
    var over: std.atomic.Value(bool) = .init(false);
    var givers: [2]Giver = @splat(.{ .engine = heap, .done = &over });
    var threads: [4]std.Thread = undefined;
    for (threads[0..2], &takers) |*thread, *taker| thread.* = try std.Thread.spawn(.{}, Taker.run, .{taker});
    for (threads[2..4], &givers) |*thread, *giver| thread.* = try std.Thread.spawn(.{}, Giver.run, .{giver});
    const going: give_up.Deadline = .default();
    var gave_up = false;
    for (&takers) |*taker| while (taker.rounds.load(.acquire) < 1000 and !gave_up) {
        gave_up = !going.on("the threads that take");
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    };
    for (&givers) |*giver| while (giver.calls.load(.acquire) < 200 and !gave_up) {
        gave_up = !going.on("the threads that have it give back");
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    };
    relieve(profile);
    over.store(true, .release);
    for (&takers) |*taker| taker.done.store(true, .release);
    for (threads) |thread| thread.join();
    try testing.expect(!gave_up);
    for (&takers) |*taker| try testing.expect(!taker.failed.load(.acquire));
    relieve(profile);
    try untilNothingWaits(heap);
}
