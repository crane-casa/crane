//! `lander`: from a finished change to main (GitHub #2175).
//!
//!   lander prove ...          everything that a change needs before it is handed in, and the hand-in (prove.zig)
//!   lander failures <log>...  what failed in the log of a job, in few lines (results.zig)
//!
//!   --settings=<file>  the integrator's settings (settings.zig; default: tmp/lander/settings.zon in the main checkout)

const std = @import("std");
const change_times = @import("change_times");
const jobs = @import("jobs.zig");
const prove = @import("prove.zig");
const results = @import("results.zig");
const settings_ = @import("settings.zig");
const Io = std.Io;

const usage =
    \\usage: lander prove [--message=<file>] [--red=<commit> | --no-red=<why>] [--tests=<directory below tests/>]... [--settings=<file>]
    \\       lander failures <log of a job>...
    \\
;

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};

    const args = try init.minimal.args.toSlice(arena);
    if (args.len > 2 and std.mem.eql(u8, args[1], "failures")) {
        for (args[2..]) |path| {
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
    if (args.len < 2 or !std.mem.eql(u8, args[1], "prove")) {
        try w.writeAll(usage);
        return 2;
    }
    var options: prove.Options = .{};
    var tests: std.ArrayList([]const u8) = .empty;
    var settings_path: ?[]const u8 = null;
    for (args[2..]) |a| {
        const name, const value = std.mem.cutScalar(u8, a, '=') orelse .{ a, "" };
        if (value.len == 0) {
            try w.print("lander: what is {s}?\n{s}", .{ a, usage });
            return 2;
        }
        if (std.mem.eql(u8, name, "--message")) {
            options.message = value;
        } else if (std.mem.eql(u8, name, "--red")) {
            options.red = value;
        } else if (std.mem.eql(u8, name, "--no-red")) {
            options.no_red = value;
        } else if (std.mem.eql(u8, name, "--tests")) {
            try tests.append(arena, value);
        } else if (std.mem.eql(u8, name, "--settings")) {
            settings_path = value;
        } else {
            try w.print("lander: what is {s}?\n{s}", .{ a, usage });
            return 2;
        }
    }
    options.tests = tests.items;
    if (options.red != null and options.no_red != null) {
        try w.writeAll(usage);
        return 2;
    }

    const git: change_times.Git = .{ .io = io };
    const path = settings_path orelse blk: {
        const shared = (try git.run(arena, &.{ "rev-parse", "--path-format=absolute", "--git-common-dir" })) orelse {
            try w.writeAll("lander: not in a checkout\n");
            return 2;
        };
        break :blk try std.fs.path.join(arena, &.{ std.fs.path.dirname(shared) orelse ".", "tmp", "lander", "settings.zon" });
    };
    var why: []const u8 = "";
    const settings = (try settings_.read(arena, io, path, &why)) orelse {
        try w.print("lander: {s}\n", .{why});
        return 2;
    };
    var local: jobs.Local = .{ .io = io, .runs = settings.runs, .program = settings.job };
    return prove.prove(&.{ .arena = arena, .io = io, .git = git, .jobs = local.jobs(), .settings = &settings, .out = w }, options, Io.Clock.real.now(io).toSeconds());
}

test {
    _ = jobs;
    _ = prove;
    _ = settings_;
    _ = results;
}
