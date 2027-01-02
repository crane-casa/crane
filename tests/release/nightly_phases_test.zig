//! tools/release/phases.zig: which builds of the nightly are under way at the
//! same time, and when each host's window queue is held and given back.
//!
//! The nightly of 2026-12-24 held the Linux host from 2:00 to 5:34 AM ET for
//! four builds of 35 to 75 minutes, one after another, though none needs
//! another. And until 2026-12-07 the Mac waited for the Linux host's builds
//! before its own began (queue 261).
//!
//! No clock here: a build ends when the test says so, and what is under way
//! then is compared with what should be.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const phases = @import("release_phases");
const nightly_hold = @import("release_nightly_hold");
const targets = @import("release_targets");
const give_up = @import("give_up");

/// One thing that the schedule did, in the order in which it did it.
const Event = union(enum) {
    hold,
    release,
    start: usize,
    end: usize,
    finish_start: usize,
    finish_end: usize,
};

/// A host whose builds end when the test lets them. `runHost` runs on a thread
/// of its own; the test looks at what is under way, and says what ends next.
const Stage = struct {
    builds: []const phases.Build,
    /// The host's memory when nothing of the run is on it.
    free_mb: u64 = 1 << 20,
    /// What each build holds of its memory while it is under way.
    holds_mb: []const u64 = &.{},
    /// Targets whose finish fails.
    finish_fails: ?usize = null,
    /// Finishes stay under way until the test has seen what it looks for.
    finishes_wait: bool = false,

    mutex: Io.Mutex = .init,
    events: std.ArrayList(Event) = .empty,
    under_way: [16]bool = @splat(false),
    over: [16]bool = @splat(false),
    /// Told to wait, since a build last ended.
    told: [16]bool = @splat(false),
    may_end: [16]?bool = @splat(null),
    /// A test that is over lets everything go on to its end.
    let_go: bool = false,
    most_finishing: usize = 0,
    finishing: usize = 0,
    /// What each look at the memory left for a build that then had to wait.
    rooms: std.ArrayList(u64) = .empty,
    /// How often the schedule has asked for the host's memory.
    looks: usize = 0,
    look_again: Io.Timeout = .none,
    failed: usize = 0,
    thread: ?std.Thread = null,

    fn begin(s: *Stage) !void {
        s.thread = try std.Thread.spawn(.{}, schedule, .{s});
    }

    fn schedule(s: *Stage) void {
        s.failed = phases.runHost(testing.io, s.runner(), s.builds);
    }

    /// Everything goes on to its end, whatever the test found.
    fn deinit(s: *Stage) void {
        _ = s.finished();
        s.events.deinit(testing.allocator);
        s.rooms.deinit(testing.allocator);
    }

    fn letGo(s: *Stage) void {
        s.lock();
        defer s.unlock();
        s.let_go = true;
    }

    /// Lets what is left of the run end, and answers how many failed.
    fn finished(s: *Stage) usize {
        s.letGo();
        if (s.thread) |t| t.join();
        s.thread = null;
        return s.failed;
    }

    fn lock(s: *Stage) void {
        s.mutex.lockUncancelable(testing.io);
    }
    fn unlock(s: *Stage) void {
        s.mutex.unlock(testing.io);
    }
    fn record(s: *Stage, e: Event) void {
        s.events.append(testing.allocator, e) catch @panic("OOM");
    }

    fn runner(s: *Stage) phases.Runner {
        return .{ .ctx = s, .hold = hold, .release = release, .memory = memory, .waits = waits, .build = build, .finish = finish, .look_again = s.look_again };
    }
    fn of(ctx: *anyopaque) *Stage {
        return @ptrCast(@alignCast(ctx));
    }
    fn hold(ctx: *anyopaque) void {
        const s = of(ctx);
        s.lock();
        defer s.unlock();
        s.record(.hold);
    }
    fn release(ctx: *anyopaque) void {
        const s = of(ctx);
        s.lock();
        defer s.unlock();
        s.record(.release);
    }
    fn memory(ctx: *anyopaque, held: []u64) u64 {
        const s = of(ctx);
        s.lock();
        defer s.unlock();
        s.looks += 1;
        var free = s.free_mb;
        for (held, 0..) |*h, i| {
            h.* = if (s.under_way[i] and i < s.holds_mb.len) s.holds_mb[i] else 0;
            free -= h.*;
        }
        return free;
    }
    fn waits(ctx: *anyopaque, index: usize, room_mb: u64) void {
        const s = of(ctx);
        s.lock();
        defer s.unlock();
        s.told[index] = true;
        s.rooms.append(testing.allocator, room_mb) catch @panic("OOM");
    }
    fn build(ctx: *anyopaque, index: usize) bool {
        const s = of(ctx);
        {
            s.lock();
            defer s.unlock();
            s.under_way[index] = true;
            s.told[index] = false;
            s.record(.{ .start = index });
        }
        while (true) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            s.lock();
            defer s.unlock();
            const passed = s.may_end[index] orelse if (s.let_go) true else continue;
            s.under_way[index] = false;
            s.over[index] = true;
            // Whoever waits is to be asked about again.
            s.told = @splat(false);
            s.record(.{ .end = index });
            return passed;
        }
    }
    fn finish(ctx: *anyopaque, target: usize) bool {
        const s = of(ctx);
        {
            s.lock();
            defer s.unlock();
            s.record(.{ .finish_start = target });
            s.finishing += 1;
            s.most_finishing = @max(s.most_finishing, s.finishing);
        }
        while (true) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            s.lock();
            defer s.unlock();
            if (s.finishes_wait and !s.let_go) continue;
            s.finishing -= 1;
            s.record(.{ .finish_end = target });
            return s.finish_fails != target;
        }
    }

    /// Something else on the host gives `mb` of its memory back.
    fn give(s: *Stage, mb: u64) void {
        s.lock();
        defer s.unlock();
        s.free_mb += mb;
    }

    /// Waits until the schedule has asked for the memory `more` times more.
    fn expectLooks(s: *Stage, more: usize) !void {
        s.lock();
        const enough = s.looks + more;
        s.unlock();
        const waiting: give_up.Deadline = .start(give_up.floor_ms);
        while (waiting.on("the schedule to look at the memory again")) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            s.lock();
            defer s.unlock();
            if (s.looks >= enough) return;
        }
        return error.NeverLookedAgain;
    }

    /// Build `index` ends now.
    fn end(s: *Stage, index: usize, passed: bool) void {
        s.lock();
        defer s.unlock();
        s.may_end[index] = passed;
    }

    /// Waits until the schedule has decided about every build that is not over
    /// - under way, or told to wait - and compares those under way.
    fn expectUnderWay(s: *Stage, expected: []const usize) !void {
        const waiting: give_up.Deadline = .start(give_up.floor_ms);
        while (waiting.on("the schedule to start every build that it can")) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            s.lock();
            defer s.unlock();
            const undecided = for (0..s.builds.len) |i| {
                if (s.may_end[i] != null and !s.over[i]) break true;
                if (!s.over[i] and !s.under_way[i] and !s.told[i]) break true;
            } else false;
            if (undecided) continue;
            var found: [16]usize = undefined;
            var n: usize = 0;
            for (s.under_way[0..s.builds.len], 0..) |u, i| if (u) {
                found[n] = i;
                n += 1;
            };
            return testing.expectEqualSlices(usize, expected, found[0..n]);
        }
        return error.NotUnderWayTogether;
    }

    /// Waits for `e`.
    fn expectEvent(s: *Stage, e: Event) !void {
        const waiting: give_up.Deadline = .start(give_up.floor_ms);
        while (waiting.on(@tagName(e))) : (testing.io.sleep(.fromMilliseconds(1), .awake) catch {}) {
            if (s.indexOf(e) != null) return;
        }
        return error.NeverHappened;
    }

    fn indexOf(s: *Stage, e: Event) ?usize {
        s.lock();
        defer s.unlock();
        for (s.events.items, 0..) |x, i| if (std.meta.eql(x, e)) return i;
        return null;
    }
};

/// The Linux host's: the package check, then the program and the library of
/// linux-arm64 and of linux-x86_64.
const linux = [_]phases.Build{
    .{ .part = .package_check, .memory_mb = 14_000 },
    .{ .part = .program, .target = 1, .memory_mb = 30_000 },
    .{ .part = .library, .target = 1, .memory_mb = 30_000 },
    .{ .part = .program, .target = 0, .memory_mb = 21_000 },
    .{ .part = .library, .target = 0, .memory_mb = 21_000 },
};

test "both targets of a host, the program and the library of each, and the package check are under way at the same time" {
    var s: Stage = .{ .builds = &linux };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    try testing.expectEqual(@as(usize, 0), s.finished());
}

test "a host's window queue is held before anything starts, and given back when the last build is over: no packing, no smoke holds it" {
    var s: Stage = .{ .builds = &linux, .finishes_wait = true };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    try testing.expectEqual(@as(?usize, 0), s.indexOf(.hold));
    for ([_]usize{ 0, 3, 4, 1 }) |i| s.end(i, true);
    // linux-x86_64 is being finished, and linux-arm64's library is a build yet.
    try s.expectUnderWay(&.{2});
    try s.expectEvent(.{ .finish_start = 0 });
    try testing.expectEqual(@as(?usize, null), s.indexOf(.release));
    s.end(2, true);
    try s.expectEvent(.release);
    // Neither target is finished yet.
    try testing.expectEqual(@as(?usize, null), s.indexOf(.{ .finish_end = 0 }));
    try testing.expectEqual(@as(?usize, null), s.indexOf(.{ .finish_end = 1 }));
    try testing.expectEqual(@as(usize, 0), s.finished());
    try testing.expect(s.indexOf(.{ .finish_end = 0 }) != null and s.indexOf(.{ .finish_end = 1 }) != null);
}

test "a target is finished once both its builds have passed, one target at a time" {
    var s: Stage = .{ .builds = &linux };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    s.end(3, true);
    try s.expectUnderWay(&.{ 0, 1, 2, 4 });
    try testing.expectEqual(@as(?usize, null), s.indexOf(.{ .finish_start = 0 }));
    s.end(4, true);
    // It does not wait for the other target's builds.
    try s.expectEvent(.{ .finish_end = 0 });
    try s.expectUnderWay(&.{ 0, 1, 2 });
    for ([_]usize{ 0, 1, 2 }) |i| s.end(i, true);
    try testing.expectEqual(@as(usize, 0), s.finished());
    try testing.expectEqual(@as(usize, 1), s.most_finishing);
}

test "a failed build: the others go on, its target is not finished, and it counts once" {
    var s: Stage = .{ .builds = &linux };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    s.end(1, false);
    try s.expectUnderWay(&.{ 0, 2, 3, 4 });
    try testing.expectEqual(@as(?usize, null), s.indexOf(.release));
    for ([_]usize{ 0, 3, 4 }) |i| s.end(i, true);
    try s.expectUnderWay(&.{2});
    s.end(2, false);
    try s.expectEvent(.release);
    try testing.expectEqual(@as(usize, 1), s.finished());
    try testing.expectEqual(@as(?usize, null), s.indexOf(.{ .finish_start = 1 }));
    try testing.expect(s.indexOf(.{ .finish_end = 0 }) != null);
}

test "a failed package check, and a target that fails when it is finished, count beside each other" {
    var s: Stage = .{ .builds = &linux, .finish_fails = 0 };
    defer s.deinit();
    s.may_end[0] = false;
    try s.begin();
    try testing.expectEqual(@as(usize, 2), s.finished());
    try testing.expect(s.indexOf(.{ .finish_end = 0 }) != null and s.indexOf(.{ .finish_end = 1 }) != null);
    try testing.expect(s.indexOf(.release) != null);
}

test "a build waits for another one's end when the memory that it needs is not free, and what the others have yet to take is not free" {
    // As the Linux host was at 2:09 AM ET on 2026-12-24: 89 GB free. linux-arm64's
    // two hold little for their first 24 minutes, while its snapshot generator is
    // compiled, and 30 GB each at their peak.
    var s: Stage = .{ .builds = &linux, .free_mb = 89_000, .holds_mb = &.{ 9_000, 17_000, 100, 12_000, 12_000 } };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{ 0, 1, 2 });
    // 89 less 14, 30 and 30.
    try testing.expectEqualSlices(u64, &.{ 15_000, 15_000 }, s.rooms.items);
    s.end(0, true);
    // The check's 14 are free again: room for one of linux-x86_64's.
    try s.expectUnderWay(&.{ 1, 2, 3 });
    s.end(3, true);
    try s.expectUnderWay(&.{ 1, 2, 4 });
    for ([_]usize{ 1, 2, 4 }) |i| s.end(i, true);
    try testing.expectEqual(@as(usize, 0), s.finished());
}

test "a smaller build goes ahead of one that does not fit" {
    // Two release programs on a 64 GB Mac.
    const mac = [_]phases.Build{
        .{ .part = .program, .target = 0, .memory_mb = 26_000 },
        .{ .part = .library, .target = 0, .memory_mb = 26_000 },
        .{ .part = .program, .target = 1, .memory_mb = 18_000 },
        .{ .part = .library, .target = 1, .memory_mb = 18_000 },
    };
    var s: Stage = .{ .builds = &mac, .free_mb = 50_000, .holds_mb = &.{ 24_000, 24_000, 16_000, 16_000 } };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{ 0, 2 });
    s.end(2, true);
    try s.expectUnderWay(&.{ 0, 3 });
    s.end(0, true);
    try s.expectUnderWay(&.{ 1, 3 });
    try testing.expectEqual(@as(usize, 0), s.finished());
}

test "a build that waits for memory starts when something else on the host gives it back, though none of the run's own is over" {
    // A Mac at 9:37 AM ET on 2026-12-25: another link held 20 GB there and ended
    // at 9:43, and three builds waited until 10:10, when the run's first was over.
    const mac = [_]phases.Build{
        .{ .part = .program, .target = 0, .memory_mb = 31_000 },
        .{ .part = .program, .target = 1, .memory_mb = 16_000 },
        .{ .part = .library, .target = 0, .memory_mb = 21_000 },
        .{ .part = .library, .target = 1, .memory_mb = 18_000 },
    };
    var s: Stage = .{ .builds = &mac, .free_mb = 41_000, .holds_mb = &.{ 2_000, 1_000, 1_000, 1_000 }, .look_again = .{ .duration = .{ .raw = .fromMilliseconds(1), .clock = .awake } } };
    defer s.deinit();
    try s.begin();
    try s.expectUnderWay(&.{0});
    // Each that waits is told so once, however often the memory is looked at.
    try s.expectLooks(3);
    try testing.expectEqualSlices(u64, &.{ 10_000, 10_000, 10_000 }, s.rooms.items);
    s.give(20_000);
    try s.expectEvent(.{ .start = 1 });
    try testing.expectEqual(@as(?usize, null), s.indexOf(.{ .end = 0 }));
    // 61 less 31 and 16: no room for a library yet.
    try s.expectLooks(3);
    try s.expectUnderWay(&.{ 0, 1 });
    try testing.expectEqual(@as(usize, 0), s.finished());
}

test "a host without the memory for any of them makes one after another, in their order" {
    var s: Stage = .{ .builds = &linux, .free_mb = 5_000 };
    defer s.deinit();
    try s.begin();
    for (0..linux.len) |i| {
        try s.expectUnderWay(&.{i});
        s.end(i, true);
    }
    try testing.expectEqual(@as(usize, 0), s.finished());
}

test "the order in which a host's builds start: the package check, then the programs, then the libraries, of each those that take the most memory first" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // A program is optimized as a whole after its compile, which a library is
    // not: of the four builds of a host the two programs take the longest,
    // whatever they hold (the dry run of 2026-12-25: 32 and 30 minutes beside
    // 24 and 23, and 25 and 20 beside 19 and 15).
    const list = try phases.buildsOf(arena.allocator(), 14_000, &.{
        .{ .program_mb = 21_000, .library_mb = 19_000 },
        .{ .program_mb = 30_000, .library_mb = 32_000 },
    });
    try testing.expectEqualDeep(@as([]const phases.Build, &.{
        .{ .part = .package_check, .memory_mb = 14_000 },
        .{ .part = .program, .target = 1, .memory_mb = 30_000 },
        .{ .part = .program, .target = 0, .memory_mb = 21_000 },
        .{ .part = .library, .target = 1, .memory_mb = 32_000 },
        .{ .part = .library, .target = 0, .memory_mb = 19_000 },
    }), list);
    // The Mac has no package check.
    const mac = try phases.buildsOf(arena.allocator(), null, &.{
        .{ .program_mb = 26_000, .library_mb = 17_000 },
        .{ .program_mb = 14_000, .library_mb = 16_000 },
    });
    try testing.expectEqualDeep(@as([]const phases.Build, &.{
        .{ .part = .program, .target = 0, .memory_mb = 26_000 },
        .{ .part = .program, .target = 1, .memory_mb = 14_000 },
        .{ .part = .library, .target = 0, .memory_mb = 17_000 },
        .{ .part = .library, .target = 1, .memory_mb = 16_000 },
    }), mac);
    // No target of the run is built here: the package check alone.
    try testing.expectEqual(@as(usize, 1), (try phases.buildsOf(arena.allocator(), 14_000, &.{})).len);
}

/// What the nightly makes on the host of `builder`, with the figures of
/// tools/release/targets.zig.
fn buildsOn(a: std.mem.Allocator, builder: targets.Builder) ![]const phases.Build {
    var memory_of: std.ArrayList(phases.TargetMemory) = .empty;
    for (targets.all) |t| if (t.builder == builder) {
        try memory_of.append(a, .{ .program_mb = t.program_memory_gb * 1024, .library_mb = t.library_memory_gb * 1024 });
    };
    return phases.buildsOf(a, if (builder == .linux) targets.package_check_memory_gb * 1024 else null, memory_of.items);
}

test "what the four targets really take: each host makes all of its builds at once where the lanes' builds leave it room, and what has room first where not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // The Linux host had 89 GB free at 2:09 AM ET on 2026-12-24.
    const here = try buildsOn(arena.allocator(), .linux);
    var linux_host: Stage = .{ .builds = here, .free_mb = 89 << 10 };
    defer linux_host.deinit();
    try linux_host.begin();
    try linux_host.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    for ([_]usize{ 0, 4, 1, 2, 3 }) |i| linux_host.end(i, true);
    try testing.expectEqual(@as(usize, 0), linux_host.finished());

    // With 50 GB the library for arm64, as large as the other three together,
    // waits for two of them.
    var fuller: Stage = .{ .builds = here, .free_mb = 50 << 10 };
    defer fuller.deinit();
    try fuller.begin();
    try fuller.expectUnderWay(&.{ 0, 1, 2, 4 });
    fuller.end(0, true);
    try fuller.expectUnderWay(&.{ 1, 2, 4 });
    fuller.end(1, true);
    try fuller.expectUnderWay(&.{ 2, 3, 4 });
    for ([_]usize{ 2, 3, 4 }) |i| fuller.end(i, true);
    try testing.expectEqual(@as(usize, 0), fuller.finished());

    // A 64 GB Mac, less the 8 GB that the pool keeps free there.
    const there = try buildsOn(arena.allocator(), .macos);
    var mac: Stage = .{ .builds = there, .free_mb = (64 - 8) << 10 };
    defer mac.deinit();
    try mac.begin();
    try mac.expectUnderWay(&.{ 0, 1, 2, 3 });
    for ([_]usize{ 0, 1, 2, 3 }) |i| mac.end(i, true);
    try testing.expectEqual(@as(usize, 0), mac.finished());

    // Beside another build of 24 GB both programs and the larger library, and
    // the other library when that one or both programs are over.
    var shared: Stage = .{ .builds = there, .free_mb = (64 - 8 - 24) << 10 };
    defer shared.deinit();
    try shared.begin();
    try shared.expectUnderWay(&.{ 0, 1, 2 });
    shared.end(0, true);
    try shared.expectUnderWay(&.{ 1, 2 });
    shared.end(1, true);
    try shared.expectUnderWay(&.{ 2, 3 });
    for ([_]usize{ 2, 3 }) |i| shared.end(i, true);
    try testing.expectEqual(@as(usize, 0), shared.finished());
}

/// The macOS host's part as the Linux host sees it: its queue held, the part
/// itself, which runs over there on a `Stage` of its own, its queue given back.
const Mac = struct {
    stage: *Stage,
    held: ?bool = null,
    /// What the part over there had done when this host gave its queue back.
    at_release: ?usize = null,

    fn other(m: *Mac) phases.Other {
        return .{ .ctx = m, .hold = hold, .part = part, .release = release };
    }
    fn of(ctx: *anyopaque) *Mac {
        return @ptrCast(@alignCast(ctx));
    }
    fn hold(ctx: *anyopaque) void {
        const m = of(ctx);
        m.held = m.stage.indexOf(.hold) == null;
    }
    fn part(ctx: *anyopaque) usize {
        const m = of(ctx);
        return phases.runHost(testing.io, m.stage.runner(), m.stage.builds);
    }
    fn release(ctx: *anyopaque) void {
        const m = of(ctx);
        m.at_release = m.stage.indexOf(.release);
    }
};

/// Both hosts' parts, on a thread of their own.
const Run = struct {
    here: *Stage,
    mac: *Mac,
    failed: usize = 0,

    fn both(r: *Run) void {
        r.failed = phases.run(testing.io, r.here.runner(), r.here.builds, r.mac.other());
    }
};

const two = [_]phases.Build{
    .{ .part = .program, .target = 0, .memory_mb = 1 },
    .{ .part = .library, .target = 0, .memory_mb = 1 },
};

test "a program whose build holds more than 12 GB is said where somebody reads it in the morning, and a build that holds more than is kept free for it in the log" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const program: phases.Build = .{ .part = .program, .target = 0, .memory_mb = 11 * 1024 };
    try testing.expectEqual(null, try phases.remarkOn(arena, "linux-x86_64 program", program, 11 * 1024));
    try testing.expectEqualDeep(phases.Remark{
        .alert = false,
        .text = "WARNING: linux-x86_64 program: its processes held 11265 MB together, and 11264 MB are kept free for it: tools/release/targets.zig says too little",
    }, (try phases.remarkOn(arena, "linux-x86_64 program", program, 11 * 1024 + 1)).?);
    // 12 GB are 11,444 of the MB that a host counts in.
    try testing.expect(!(try phases.remarkOn(arena, "linux-x86_64 program", program, 11_444)).?.alert);
    try testing.expectEqualDeep(phases.Remark{
        .alert = true,
        .text = "linux-x86_64 program: its processes held 11445 MB together, and a release may hold 11444, which are 12 GB (GitHub #2039)",
    }, (try phases.remarkOn(arena, "linux-x86_64 program", program, 11_445)).?);
    // A library is optimized and made in one process, and holds what it holds.
    const library: phases.Build = .{ .part = .library, .target = 0, .memory_mb = 20 * 1024 };
    try testing.expectEqual(null, try phases.remarkOn(arena, "linux-arm64 library", library, 19 * 1024));
    try testing.expect(!(try phases.remarkOn(arena, "linux-arm64 library", library, 21 * 1024)).?.alert);
}

test "the two hosts work beside each other, and each is given back after its own last build, whatever fails on the other" {
    var there: Stage = .{ .builds = &two };
    defer there.deinit();
    var here: Stage = .{ .builds = &linux };
    defer here.deinit();
    var mac: Mac = .{ .stage = &there };
    var run: Run = .{ .here = &here, .mac = &mac };
    here.thread = try std.Thread.spawn(.{}, Run.both, .{&run});
    // Before this host's thread is waited for: it waits for the Mac's part.
    defer there.letGo();
    // The Mac's part begins at once: it does not wait for a build of this host.
    try there.expectUnderWay(&.{ 0, 1 });
    try here.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    try testing.expectEqual(@as(?bool, true), mac.held);
    // It fails, and this host's builds go on.
    there.end(0, false);
    there.end(1, true);
    try there.expectEvent(.release);
    try testing.expectEqual(@as(?usize, null), here.indexOf(.release));
    try here.expectUnderWay(&.{ 0, 1, 2, 3, 4 });
    for (0..linux.len) |i| here.end(i, true);
    try here.expectEvent(.release);
    there.letGo();
    _ = here.finished();
    try testing.expectEqual(@as(usize, 1), run.failed);
    // This host asks for the Mac's queue once more, after the part over there.
    try testing.expect(mac.at_release != null);
    // The unit's first step holds this host alone: the Mac is held by its part.
    try testing.expect(!nightly_hold.hold_mac_at_start);
}

test "--commit builds that commit, in a dry run only, named by its full SHA" {
    const sha = "6d5a675138ce1d57630ab53a534468f407d123ab";
    try testing.expectEqualStrings("main", try phases.sourceRef(false, null, ""));
    try testing.expectEqualStrings("main", try phases.sourceRef(true, null, ""));
    try testing.expectEqualStrings(sha, try phases.sourceRef(true, sha, ""));
    try testing.expectError(error.CommitNeedsDryRun, phases.sourceRef(false, sha, ""));
    try testing.expectError(error.NotACommit, phases.sourceRef(true, "6d5a67513", ""));
    try testing.expectError(error.NotACommit, phases.sourceRef(true, "6D5A675138CE1D57630AB53A534468F407D123AB", ""));
    try testing.expectError(error.NotACommit, phases.sourceRef(true, "main", ""));
}

test "a nightly is made from the commit of main that has passed every check, where origin names one" {
    const sha = "6d5a675138ce1d57630ab53a534468f407d123ab";
    const named = sha ++ "\trefs/heads/proven\n";
    try testing.expectEqualStrings("proven", try phases.sourceRef(false, null, named));
    try testing.expectEqualStrings("proven", try phases.sourceRef(true, null, named));
    // A commit that somebody asks for is that commit.
    try testing.expectEqualStrings(sha, try phases.sourceRef(true, sha, named));
    try testing.expectError(error.CommitNeedsDryRun, phases.sourceRef(false, sha, named));
    // Something else than an answer about that branch names none.
    try testing.expectEqualStrings("main", try phases.sourceRef(false, null, sha ++ "\trefs/heads/unproven\n"));
    try testing.expectEqualStrings("main", try phases.sourceRef(false, null, "fatal: could not read\n"));
}
