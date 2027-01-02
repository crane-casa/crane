//! `lander`: from a finished change to main (GitHub #2175).
//!
//!   lander prove ...          everything that a change needs before it is handed in, and the hand-in (prove.zig)
//!   lander wait <branch>      ends when the change is on main (0) or went back (1), and says why (land.zig)
//!   lander failures <log>...  what failed in the log of a job, in few lines (results.zig)
//!   lander lists [--update]   what a merge left wrong in the lists that every change adds to (tools/lint_lists.zig)
//!   lander run ...            the program that lands (land.zig)
//!   lander status             what it does, what waits and what went back
//!   lander good               the newest commit of main that has passed every check, before and behind it
//!   lander again <check>      has a check done anew that failed for a reason which somebody has removed: a machine's, the network's
//!   lander explain '<test>' '<why>'  why a test failed by chance twice in a week, for the landing that waits for it (chance.zig)
//!   lander single ...         what ten landings of the week cost by themselves, on Sundays (single.zig)
//!
//!   --settings=<file>  the integrator's settings (settings.zig; default: tmp/lander/settings.zon in the main checkout)

const std = @import("std");
const behind = @import("behind.zig");
const chance = @import("chance.zig");
const change_times = @import("change_times");
const checks = @import("checks.zig");
const jobs = @import("jobs.zig");
const lists = @import("lists");
const land = @import("land.zig");
const prove = @import("prove.zig");
const results = @import("results.zig");
const settings_ = @import("settings.zig");
const single = @import("single.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const usage =
    \\usage: lander prove [--message=<file>] [--red=<commit> | --no-red=<why>] [--base=<commit>] [--tests=<directory below tests/>]...
    \\                    [--web='<which folders of the web tests ran beside main, and what they said>'] [--reference='<the same of the reference tests>']
    \\                    [--web-less='<why fewer than the plan, or none>']
    \\       lander prove --rides --message=<file>
    \\       lander wait <branch>
    \\       lander failures <log of a job>...
    \\       lander lists [--update]
    \\       lander run [--land [--take-out]] [--once] [--only=<change>,...]
    \\       lander status
    \\       lander good
    \\       lander again <check>
    \\       lander explain '<test>' '<why>'
    \\       lander single [--days=<n>] [--count=<n>] [--once]
    \\       each with [--settings=<file>]
    \\
;

const Options = struct {
    words: std.ArrayList([]const u8) = .empty,
    settings: ?[]const u8 = null,
    prove: prove.Options = .{},
    tests: std.ArrayList([]const u8) = .empty,
    land: bool = false,
    take_out: bool = false,
    once: bool = false,
    only: ?[]const u8 = null,
    update: bool = false,
    single: single.Options = .{},

    /// Null when something in `args` is unknown.
    fn parse(arena: Allocator, args: []const [:0]const u8) !?Options {
        var o: Options = .{};
        for (args) |a| {
            if (!std.mem.startsWith(u8, a, "--")) {
                try o.words.append(arena, a);
                continue;
            }
            if (std.mem.eql(u8, a, "--land")) {
                o.land = true;
                continue;
            }
            if (std.mem.eql(u8, a, "--update")) {
                o.update = true;
                continue;
            }
            if (std.mem.eql(u8, a, "--take-out")) {
                o.take_out = true;
                continue;
            }
            if (std.mem.eql(u8, a, "--rides")) {
                o.prove.rides = true;
                continue;
            }
            if (std.mem.eql(u8, a, "--once")) {
                o.once = true;
                continue;
            }
            const name, const value = std.mem.cutScalar(u8, a, '=') orelse return null;
            if (value.len == 0) return null;
            if (std.mem.eql(u8, name, "--message")) {
                o.prove.message = value;
            } else if (std.mem.eql(u8, name, "--red")) {
                o.prove.red = value;
            } else if (std.mem.eql(u8, name, "--base")) {
                o.prove.base = value;
            } else if (std.mem.eql(u8, name, "--no-red")) {
                o.prove.no_red = value;
            } else if (std.mem.eql(u8, name, "--web")) {
                o.prove.web = value;
            } else if (std.mem.eql(u8, name, "--reference")) {
                o.prove.reference = value;
            } else if (std.mem.eql(u8, name, "--web-less")) {
                o.prove.web_less = value;
            } else if (std.mem.eql(u8, name, "--tests")) {
                try o.tests.append(arena, value);
            } else if (std.mem.eql(u8, name, "--settings")) {
                o.settings = value;
            } else if (std.mem.eql(u8, name, "--only")) {
                o.only = value;
            } else if (std.mem.eql(u8, name, "--days")) {
                o.single.days = std.fmt.parseInt(u32, value, 10) catch return null;
            } else if (std.mem.eql(u8, name, "--count")) {
                o.single.count = std.fmt.parseInt(u32, value, 10) catch return null;
            } else return null;
        }
        o.prove.tests = o.tests.items;
        // What main does not get, nobody takes out of it.
        if (o.take_out and !o.land) return null;
        return if (o.prove.red != null and o.prove.no_red != null) null else o;
    }
};

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};

    const o = (try Options.parse(arena, (try init.minimal.args.toSlice(arena))[1..])) orelse {
        try w.writeAll(usage);
        return 2;
    };
    const words = o.words.items;
    const command = if (words.len > 0) words[0] else "";
    if (std.mem.eql(u8, command, "failures") and words.len > 1) {
        for (words[1..]) |path| {
            const log = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |err| {
                try w.print("lander: {s}: {t}\n", .{ path, err });
                return 2;
            };
            const exit: ?u8 = if (results.parseJob(log)) |job| job.exit else |_| null;
            const found = try results.failures(arena, log, exit);
            try w.print("== {s}: {s}\n", .{ path, if (found.len == 0) "nothing failed" else if (exit == null) "it has no end" else "failed" });
            try results.write(w, found);
        }
        return 0;
    }

    const git: change_times.Git = .{ .io = io };
    const shared = (try git.run(arena, &.{ "rev-parse", "--path-format=absolute", "--git-common-dir" })) orelse {
        try w.writeAll("lander: not in a checkout\n");
        return 2;
    };
    if (std.mem.eql(u8, command, "lists") and words.len == 1) {
        const root = (try git.run(arena, &.{ "rev-parse", "--show-toplevel" })) orelse ".";
        var dir = try Io.Dir.cwd().openDir(io, root, .{});
        defer dir.close(io);
        return if (try lists.check(arena, io, dir, root, w, o.update) == 0) 0 else 1;
    }
    const main_checkout = std.fs.path.dirname(shared) orelse ".";
    var why: []const u8 = "";
    const settings = (try settings_.read(arena, io, o.settings orelse try std.fs.path.join(arena, &.{ main_checkout, "tmp", "lander", "settings.zon" }), &why)) orelse {
        try w.print("lander: {s}\n", .{why});
        return 2;
    };
    var local: jobs.Local = .{ .io = io, .runs = settings.runs, .program = settings.job, .end_program = settings.end_job };
    if (std.mem.eql(u8, command, "prove") and words.len == 1)
        return prove.prove(&.{ .arena = arena, .io = io, .git = git, .jobs = local.jobs(), .settings = &settings, .out = w }, o.prove, null);

    if (settings.state.len == 0 or settings.main_checkout.len == 0) {
        try w.writeAll("lander: the settings have no .state or no .main_checkout\n");
        return 2;
    }
    const web_tests: change_times.Git = .{ .io = io, .dir = try std.fs.path.join(arena, &.{ settings.main_checkout, "tests", "wpt" }) };
    const table = if (settings.checks) |file| (try settings_.readZon([]const checks.Check, arena, io, file, &why)) orelse {
        try w.print("lander: {s}\n", .{why});
        return 2;
    } else checks.table;
    var lander: land.Lander = .{
        .io = io,
        .git = .{ .io = io, .dir = settings.main_checkout },
        .tests = web_tests,
        .jobs = local.jobs(),
        .settings = &settings,
        .checks = table,
        .moves_main = o.land,
        // As long as nothing takes a change out again, all checks stand in front of a
        // landing. What moves nothing need take nothing out.
        .behind = o.take_out or !o.land,
        .only = if (o.only) |only| try changesOf(arena, only) else null,
    };
    if (std.mem.eql(u8, command, "run") and words.len == 1) return run(&lander, init.gpa, w, settings.checks == null, o.take_out, o.once);
    if (std.mem.eql(u8, command, "explain") and words.len == 3) {
        if (try chance.explain(&lander, arena, words[1], words[2])) return 0;
        try w.print("lander: {s} is not known to have failed by chance\n", .{words[1]});
        return 1;
    }
    if (std.mem.eql(u8, command, "single") and words.len == 1) return measureSingle(&lander, init.gpa, w, o.single, o.once);
    if (std.mem.eql(u8, command, "good") and words.len == 1) {
        const commit = (try behind.good(&lander, arena)) orelse return 1;
        try w.print("{s}\n", .{commit});
        return 0;
    }
    if (std.mem.eql(u8, command, "again") and words.len == 2) {
        const n = try behind.askAgain(&lander, arena, &local, words[1]);
        try w.print("lander: {d} jobs of {s} are done anew\n", .{ n, words[1] });
        return if (n > 0) 0 else 1;
    }
    if (std.mem.eql(u8, command, "status") and words.len == 1) {
        try lander.writeStatus(arena, w);
        return 0;
    }
    if (std.mem.eql(u8, command, "wait") and words.len == 2) return wait(&lander, init.gpa, w, change_times.changeName(words[1]));
    try w.writeAll(usage);
    return 2;
}

/// "a,lane/b" -> the names of both changes.
fn changesOf(arena: Allocator, only: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var each = std.mem.splitScalar(u8, only, ',');
    while (each.next()) |one| try out.append(arena, change_times.changeName(one));
    return out.items;
}

/// Works until it is ended. One at a time: the second one finds the first one's lock.
fn run(lander: *land.Lander, gpa: Allocator, w: *Io.Writer, checks_of_main: bool, take_out: bool, once: bool) !u8 {
    const io = lander.io;
    try Io.Dir.cwd().createDirPath(io, lander.settings.state);
    const lock_path = try std.fs.path.join(gpa, &.{ lander.settings.state, "lock" });
    defer gpa.free(lock_path);
    const lock = Io.Dir.cwd().createFile(io, lock_path, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true }) catch |err| switch (err) {
        error.WouldBlock => {
            try w.writeAll("lander: another one runs\n");
            return 1;
        },
        else => return err,
    };
    defer lock.close(io);
    while (true) {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        lander.now = Io.Clock.real.now(io).toSeconds();
        const told = (try lander.journal(arena)).len;
        // What main says is checked, with the names that main's build knows.
        if (checks_of_main) {
            var why: []const u8 = "";
            lander.checks = (try checks.at(arena, lander.git, try lander.standsOn(arena), &why)) orelse {
                try w.print("lander: main's table of checks is not one that this lander can read, install a newer one: {s}\n", .{why});
                return 1;
            };
        }
        lander.makeNightTags(arena) catch |err| try w.print("lander, the nightly's tags: {t}\n", .{err});
        const next = try behind.turn(lander, arena, w, take_out);
        for ((try lander.journal(arena))[told..]) |e| try land.writeEntry(w, e);
        try w.flush();
        switch (next) {
            .again => {},
            .wait => Io.sleep(io, .fromSeconds(10), .awake) catch {},
            .idle => if (once) return 0 else Io.sleep(io, .fromSeconds(30), .awake) catch {},
        }
    }
}

/// Until every landing that was drawn has been measured. What it started goes on without it.
fn measureSingle(lander: *land.Lander, gpa: Allocator, w: *Io.Writer, o: single.Options, once: bool) !u8 {
    while (true) {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        lander.now = Io.Clock.real.now(lander.io).toSeconds();
        const told = (try lander.journal(arena)).len;
        const next = try single.step(lander, arena, o);
        for ((try lander.journal(arena))[told..]) |e| try land.writeEntry(w, e);
        try w.flush();
        if (next == .done) return 0;
        if (once) return 3;
        Io.sleep(lander.io, .fromSeconds(30), .awake) catch {};
    }
}

/// Ends when the change that is handed in now is on main or went back.
fn wait(lander: *land.Lander, gpa: Allocator, w: *Io.Writer, change: []const u8) !u8 {
    var commit_buf: [40]u8 = undefined;
    const commit = blk: {
        const ref = try std.fmt.allocPrint(gpa, "refs/heads/ready/{s}", .{change});
        defer gpa.free(ref);
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const found = (try lander.git.commit(arena_state.allocator(), ref)) orelse {
            try w.print("lander: {s} is not handed in\n", .{change});
            return 1;
        };
        break :blk try std.fmt.bufPrint(&commit_buf, "{s}", .{found});
    };
    while (true) {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        switch (try lander.fateOf(arena_state.allocator(), change, commit)) {
            .open => {},
            .landed => {
                try w.print("lander: {s} {s} is on main\n", .{ change, commit[0..9] });
                return 0;
            },
            .back => |why| {
                try w.print("lander: {s} went back: {s}", .{ change, why });
                return 1;
            },
        }
        Io.sleep(lander.io, .fromSeconds(20), .awake) catch {};
    }
}

test {
    _ = checks;
    _ = jobs;
    _ = land;
    _ = prove;
    _ = settings_;
    _ = results;
    _ = behind;
    _ = @import("blame.zig");
    _ = @import("join.zig");
    _ = @import("reaches.zig");
    _ = @import("round.zig");
    _ = single;
    _ = chance;
}

test "the command line: what is unknown is refused, and a red and its absence do not go together" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const o = (try Options.parse(arena, &.{ "prove", "--red=1", "--tests=css", "--tests=dom", "--message=/m" })).?;
    try std.testing.expectEqualStrings("prove", o.words.items[0]);
    try std.testing.expectEqualStrings("1", o.prove.red.?);
    try std.testing.expectEqualStrings("x", (try Options.parse(arena, &.{ "prove", "--base=x" })).?.prove.base.?);
    try std.testing.expectEqual(2, o.prove.tests.len);
    try std.testing.expect((try Options.parse(arena, &.{ "run", "--land", "--take-out" })).?.take_out);
    try std.testing.expectEqualStrings("lane/x", (try Options.parse(arena, &.{ "run", "--only=lane/x" })).?.only.?);
    try std.testing.expectEqual(14, (try Options.parse(arena, &.{ "single", "--days=14" })).?.single.days);
    for ([_][]const [:0]const u8{ &.{ "prove", "--red=1", "--no-red=x" }, &.{ "prove", "--red=" }, &.{ "prove", "--reds=1" }, &.{ "prove", "--web=" }, &.{ "run", "--push" }, &.{ "run", "--take-out" }, &.{ "single", "--count=many" } }) |bad| try std.testing.expect((try Options.parse(arena, bad)) == null);
}
