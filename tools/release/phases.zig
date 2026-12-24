//! The nightly's schedule: which builds are under way at the same time, and
//! when each host's window queue is held and given back
//! (tools/release/nightly_hold.zig). `nightly` (tools/release/main.zig) runs
//! it through a `Runner` - the real one builds and holds; the tests' records -
//! so the order is pinned by tests/release/nightly_phases_test.zig. std only.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const memory = @import("host_memory.zig");
pub const output = @import("build_output.zig");

/// What one build makes: the package check, or a target's program or library.
pub const Part = enum { package_check, program, library };

/// One `zig build` of a run.
pub const Build = struct {
    part: Part,
    /// The target's place in the host's list; null for the package check.
    target: ?usize = null,
    /// What it takes of the host's memory at its peak, in MB.
    memory_mb: u64,
};

/// No host has more builds than this.
const most_builds = 16;

/// The builds of one host, in the order in which they start.
pub fn buildsOf(arena: Allocator, package_check_mb: ?u64, target_mb: []const u64) Allocator.Error![]const Build {
    var list: std.ArrayList(Build) = .empty;
    if (package_check_mb) |mb| try list.append(arena, .{ .part = .package_check, .memory_mb = mb });
    for (target_mb, 0..) |mb, i| for ([_]Part{ .program, .library }) |part| {
        try list.append(arena, .{ .part = part, .target = i, .memory_mb = mb });
    };
    return list.items;
}

/// What the schedule does on a host, implemented by the nightly (and by the
/// tests).
pub const Runner = struct {
    ctx: *anyopaque,
    /// Hold this host's window queue (an ALERT, never an error, when it cannot).
    hold: *const fn (ctx: *anyopaque) void,
    /// Give this host's window queue back.
    release: *const fn (ctx: *anyopaque) void,
    /// The host's memory now, in MB: what is free, and in `held` what each
    /// build of the list holds itself.
    memory: *const fn (ctx: *anyopaque, held: []u64) u64,
    /// Said of a build that has to wait for another one's end, with the
    /// memory that is left for it.
    waits: *const fn (ctx: *anyopaque, index: usize, room_mb: u64) void,
    /// Make build `index` of the list: whether it passed.
    build: *const fn (ctx: *anyopaque, index: usize) bool,
    /// What is left of a target when its program and its library are made: its
    /// checks, its smoke, its assets. Whether it passed.
    finish: *const fn (ctx: *anyopaque, target: usize) bool,
};

/// One host's part of a run, on that host. Answers how many failed: the
/// package check, and each target.
pub fn runHost(io: Io, runner: Runner, builds: []const Build) usize {
    _ = io;
    var failed: usize = 0;
    var passed: [most_builds]bool = @splat(false);
    runner.hold(runner.ctx);
    for (builds, 0..) |b, i| {
        passed[i] = runner.build(runner.ctx, i);
        const target = b.target orelse {
            if (!passed[i]) failed += 1;
            continue;
        };
        if (b.part != .library) continue;
        if (!(passed[i - 1] and passed[i] and runner.finish(runner.ctx, target))) failed += 1;
    }
    runner.release(runner.ctx);
    return failed;
}

/// The other host's part of a run, seen from this one.
pub const Other = struct {
    ctx: *anyopaque,
    /// Hold its window queue, before anything of the run waits there.
    hold: *const fn (ctx: *anyopaque) void,
    /// The part itself, over there: how many of its targets failed.
    part: *const fn (ctx: *anyopaque) usize,
    /// Give its queue back, when the part over there has not.
    release: *const fn (ctx: *anyopaque) void,
};

/// A run on both hosts: the other one's part beside this one's. A failure on
/// one never stops the other. Answers how many failed.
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

/// What `nightly` fetches and builds: main, or with `--commit=<sha>` that
/// commit - a dry run only (a lane's branch proven before it merges; the
/// published nightly is always main). The commit is a full SHA, which the
/// macOS host fetches by name too.
pub fn sourceRef(dry_run: bool, commit: ?[]const u8) error{ CommitNeedsDryRun, NotACommit }![]const u8 {
    const sha = commit orelse return "main";
    if (!dry_run) return error.CommitNeedsDryRun;
    if (sha.len != 40) return error.NotACommit;
    for (sha) |ch| if (!std.ascii.isDigit(ch) and !(ch >= 'a' and ch <= 'f')) return error.NotACommit;
    return sha;
}
