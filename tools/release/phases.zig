//! The nightly's schedule: which builds are under way at the same time, and
//! when each host's window queue is held and given back
//! (tools/release/nightly_hold.zig). `nightly` (tools/release/main.zig) runs
//! it through a `Runner` - the real one builds and holds; the tests' records -
//! so what runs beside what is pinned by tests/release/nightly_phases_test.zig.
//!
//! Both hosts work beside each other (`run`), and each does its own part
//! (`runHost`): the package check, and the program and the library of each of
//! its targets, side by side as its memory allows. None of these builds needs
//! another. A release build is one thread for most of its time, so that a host
//! that makes one after another stands still: the nightly of 2026-12-24 held
//! the Linux host for 3 h 34 min with one thread of its 32 at work, and
//! everything that waits for that host waited.
//!
//! Memory is what a host has to share out. A build starts when what it takes
//! at its peak is free, and what is free is less than what the host says it
//! is: the builds under way have not all taken theirs yet. One that does not
//! fit waits until another one is over, or until something else on the host has
//! given its memory back: the host is asked again at each end and every minute.
//! A host that has room for none of them makes one at a time.
//!
//! A host is given back when its last build is over. The checks, the smoke and
//! the archives of a target come after its builds, and hold nobody up. std only.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const memory = @import("host_memory.zig");
pub const output = @import("build_output.zig");

/// What one build makes: the package check (`crane_release package-check`, a
/// build of no target), or a target's program or library.
pub const Part = enum { package_check, program, library };

/// One `zig build` of a run.
pub const Build = struct {
    part: Part,
    /// The target's place in the host's list; null for the package check.
    target: ?usize = null,
    /// What it takes of the host's memory at its peak, in MB
    /// (tools/release/targets.zig, `program_memory_gb` and its neighbours).
    memory_mb: u64,
};

/// What the two builds of a target take of the host's memory at their peak.
pub const TargetMemory = struct { program_mb: u64, library_mb: u64 };

/// What there is to say of the memory that a build held.
pub const Remark = struct {
    text: []const u8,
    /// Somebody has to hear of it. Else it is for the log.
    alert: bool,
};

/// The most that the processes of a program's build may hold together, in MB: 12 GB, so that who
/// builds a release needs a computer with 16 (GitHub #2039). tools/build_cost.zig holds a build
/// to the same figure when it is asked.
pub const most_program_mb = 12_000_000_000 >> 20;

/// `held_mb`: the most that all processes of the build held together. Null when nothing is wrong.
pub fn remarkOn(arena: Allocator, name: []const u8, build: Build, held_mb: u64) Allocator.Error!?Remark {
    if (build.part == .program and held_mb > most_program_mb)
        return .{ .alert = true, .text = try std.fmt.allocPrint(arena, "{s}: its processes held {d} MB together, and a release may hold {d}, which are 12 GB (GitHub #2039)", .{ name, held_mb, most_program_mb }) };
    if (held_mb <= build.memory_mb) return null;
    return .{ .alert = false, .text = try std.fmt.allocPrint(arena, "WARNING: {s}: its processes held {d} MB together, and {d} MB are kept free for it: tools/release/targets.zig says too little", .{ name, held_mb, build.memory_mb }) };
}

/// No host has more builds than this.
const most_builds = 16;

/// The builds of one host, in the order in which they start: the package
/// check, where the host has it; then the targets' programs, then their
/// libraries. A program takes longer than any library of its host, because it
/// is optimized as a whole after its compile, and no long build is to be left
/// for the end. Of two programs, or of two libraries, the one that takes more
/// memory is first: it is harder to find room for.
pub fn buildsOf(arena: Allocator, package_check_mb: ?u64, memory_of: []const TargetMemory) Allocator.Error![]const Build {
    var list: std.ArrayList(Build) = .empty;
    if (package_check_mb) |mb| try list.append(arena, .{ .part = .package_check, .memory_mb = mb });
    const first = list.items.len;
    for (memory_of, 0..) |m, i| {
        try list.append(arena, .{ .part = .program, .target = i, .memory_mb = m.program_mb });
        try list.append(arena, .{ .part = .library, .target = i, .memory_mb = m.library_mb });
    }
    std.mem.sort(Build, list.items[first..], {}, struct {
        fn before(_: void, a: Build, b: Build) bool {
            if (a.part != b.part) return a.part == .program;
            return a.memory_mb > b.memory_mb;
        }
    }.before);
    return list.items;
}

/// What the schedule does on a host, implemented by the nightly (and by the
/// tests). `build` and `finish` are called on threads of their own, several at
/// a time; the others on the thread that called `runHost`.
pub const Runner = struct {
    ctx: *anyopaque,
    /// Hold this host's window queue (an ALERT, never an error, when it cannot).
    hold: *const fn (ctx: *anyopaque) void,
    /// Give this host's window queue back.
    release: *const fn (ctx: *anyopaque) void,
    /// The host's memory now, in MB: what is free, and in `held` what each
    /// build of the list holds itself, nothing when it is not under way.
    memory: *const fn (ctx: *anyopaque, held: []u64) u64,
    /// Said of each build that has to wait, with the memory that is left for
    /// it: when a build is over or the run begins, not at every look between.
    waits: *const fn (ctx: *anyopaque, index: usize, room_mb: u64) void,
    /// Make build `index` of the list: whether it passed.
    build: *const fn (ctx: *anyopaque, index: usize) bool,
    /// What is left of a target when its program and its library are made: its
    /// checks, its smoke, its assets. Whether it passed. One target at a time:
    /// they share the host's tools, and a release's keychain.
    finish: *const fn (ctx: *anyopaque, target: usize) bool,
    /// How long a build waits for memory before the host is asked again: other
    /// programs of the host give theirs back too, and nothing says when.
    look_again: Io.Timeout,
};

/// One host's part of a run, on that host: its window queue held, the builds
/// side by side as its memory allows, the queue given back when the last of
/// them is over; each target finished as soon as both its builds have passed.
/// A failure stops nothing else. Answers how many failed: the package check,
/// and each target.
pub fn runHost(io: Io, runner: Runner, builds: []const Build) usize {
    std.debug.assert(builds.len <= most_builds);
    var host: HostRun = .{ .io = io, .runner = runner, .builds = builds };
    runner.hold(runner.ctx);
    host.mutex.lockUncancelable(io);
    var told: ?usize = null;
    while (true) {
        const seen = host.ends;
        host.startWhatFits(told != seen);
        told = seen;
        const under_way = host.count(.under_way);
        const waiting = host.count(.waiting);
        if (under_way == 0 and waiting == 0) break;
        while (under_way > 0 and host.ends == seen) {
            const again: Io.Timeout = if (waiting > 0) runner.look_again else .none;
            host.ended.waitTimeout(io, &host.mutex, again) catch |err| switch (err) {
                error.Timeout => break,
                error.Canceled => host.ended.waitUncancelable(io, &host.mutex),
            };
        }
    }
    host.mutex.unlock(io);
    runner.release(runner.ctx);
    for (host.threads[0..builds.len]) |thread| if (thread) |t| t.join();
    return host.failures();
}

/// The state of one `runHost`.
const HostRun = struct {
    io: Io,
    runner: Runner,
    builds: []const Build,
    /// Of `states`, `ends` and `threads`.
    mutex: Io.Mutex = .init,
    states: [most_builds]State = @splat(.waiting),
    /// How many builds are over, and the word that there is one more.
    ends: usize = 0,
    ended: Io.Condition = .init,
    threads: [most_builds]?std.Thread = @splat(null),
    finishing: Io.Mutex = .init,

    const State = enum { waiting, under_way, passed, failed };

    fn count(host: *const HostRun, state: State) usize {
        return std.mem.countScalar(State, host.states[0..host.builds.len], state);
    }

    /// Starts each build that fits into what the host has left, in their
    /// order, and the first of them on a host where nothing is under way. The
    /// others are told that they wait, with `tell`. The mutex is held.
    fn startWhatFits(host: *HostRun, tell: bool) void {
        if (host.count(.waiting) == 0) return;
        var held: [most_builds]u64 = @splat(0);
        var room_mb = host.runner.memory(host.runner.ctx, held[0..host.builds.len]);
        for (host.builds, 0..) |b, i| if (host.states[i] == .under_way) {
            room_mb -|= b.memory_mb -| held[i];
        };
        for (host.builds, 0..) |b, i| {
            if (host.states[i] != .waiting) continue;
            if (b.memory_mb > room_mb and host.count(.under_way) > 0) {
                if (tell) host.runner.waits(host.runner.ctx, i, room_mb);
                continue;
            }
            host.states[i] = .under_way;
            room_mb -|= b.memory_mb;
            if (std.Thread.spawn(.{}, make, .{ host, i })) |thread| {
                host.threads[i] = thread;
            } else |_| {
                // No thread for it: it is made on this one, and the others go on.
                host.mutex.unlock(host.io);
                make(host, i);
                host.mutex.lockUncancelable(host.io);
            }
        }
    }

    /// Makes build `i`, and finishes its target when it was the last of the
    /// target's to pass.
    fn make(host: *HostRun, i: usize) void {
        const passed = host.runner.build(host.runner.ctx, i);
        const target = target: {
            host.mutex.lockUncancelable(host.io);
            defer host.mutex.unlock(host.io);
            host.states[i] = if (passed) .passed else .failed;
            host.ends += 1;
            host.ended.signal(host.io);
            const target = host.builds[i].target orelse return;
            for (host.builds, 0..) |b, k| {
                if (b.target != null and b.target.? == target and host.states[k] != .passed) return;
            }
            break :target target;
        };
        host.finishing.lockUncancelable(host.io);
        defer host.finishing.unlock(host.io);
        if (host.runner.finish(host.runner.ctx, target)) return;
        host.mutex.lockUncancelable(host.io);
        defer host.mutex.unlock(host.io);
        host.states[i] = .failed;
    }

    /// How many failed, a target once whatever of it did. Nothing runs any more.
    fn failures(host: *const HostRun) usize {
        var failed: usize = 0;
        for (host.builds, 0..) |b, i| {
            if (host.states[i] != .failed) continue;
            const counted = for (host.builds[0..i], 0..) |other, k| {
                if (host.states[k] == .failed and std.meta.eql(other.target, b.target)) break true;
            } else false;
            if (!counted) failed += 1;
        }
        return failed;
    }
};

/// The other host's part of a run, seen from this one.
pub const Other = struct {
    ctx: *anyopaque,
    /// Hold its window queue, before anything of the run waits there.
    hold: *const fn (ctx: *anyopaque) void,
    /// The part itself, over there (`runHost`): how many of its targets failed.
    part: *const fn (ctx: *anyopaque) usize,
    /// Give its queue back, when the part over there has not.
    release: *const fn (ctx: *anyopaque) void,
};

/// A run on both hosts: the other one's part beside this one's, or after it
/// when no thread can be had. A failure on one never stops the other. Answers
/// how many failed.
pub fn run(io: Io, runner: Runner, builds: []const Build, other: ?Other) usize {
    var there: usize = 0;
    const thread = if (other) |o| std.Thread.spawn(.{}, partOf, .{ o, &there }) catch null else null;
    const here = runHost(io, runner, builds);
    if (other) |o| if (thread) |t| t.join() else partOf(o, &there);
    return here + there;
}

fn partOf(other: Other, failed: *usize) void {
    other.hold(other.ctx);
    defer other.release(other.ctx);
    failed.* = other.part(other.ctx);
}

/// The branch of origin that names the newest commit of main that has passed every
/// check, those that run behind main too (tools/lander/behind.zig, GitHub #2180).
pub const proven = "proven";

/// What `nightly` fetches and builds: the commit that the branch `proven` names, or main
/// as long as there is no such branch; with `--commit=<sha>` that commit - a dry run only
/// (a lane's branch proven before it merges). The commit is a full SHA, which the macOS
/// host fetches by name too. `listed`: what `git ls-remote origin refs/heads/proven` said.
pub fn sourceRef(dry_run: bool, commit: ?[]const u8, listed: []const u8) error{ CommitNeedsDryRun, NotACommit }![]const u8 {
    const sha = commit orelse {
        const named, const ref = std.mem.cutScalar(u8, std.mem.trimEnd(u8, listed, "\r\n"), '\t') orelse return "main";
        return if (isCommit(named) and std.mem.eql(u8, ref, "refs/heads/" ++ proven)) proven else "main";
    };
    if (!dry_run) return error.CommitNeedsDryRun;
    return if (isCommit(sha)) sha else error.NotACommit;
}

fn isCommit(text: []const u8) bool {
    if (text.len != 40) return false;
    for (text) |ch| if (!std.ascii.isDigit(ch) and !(ch >= 'a' and ch <= 'f')) return false;
    return true;
}
