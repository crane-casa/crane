//! A job on another machine: start it, ask whether it has ended, read what it said
//! (GitHub #2177, #2179). `Jobs` is all that the rest of the tools knows of a machine;
//! their tests have one that is made up (`Fake`).
//!
//! `Local` starts a program of this machine that has the job done elsewhere. The job
//! belongs to nobody: it goes on when the tool that started it ends, or is killed, and
//! whoever asks for the same job at the same commit finds it, running or ended. Its log,
//! its process and its end are three files, in a directory for each commit.

const std = @import("std");
const settings = @import("settings.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const System = enum { linux, linuxarm, macos };

pub const Ask = struct {
    /// Its name among those of its commit: `check`, `tests-dom`.
    name: []const u8,
    commit: []const u8,
    /// A clean checkout of that commit.
    checkout: []const u8,
    /// The name of its tree on the other machine. One job at a time has it.
    place: []const u8,
    system: System = .linux,
    command: []const u8,
    minutes: u32 = 90,
};

pub const State = union(enum) {
    /// Nobody has started it, or its process is gone without a word.
    absent,
    running,
    ended: u8,
};

pub const Jobs = struct {
    context: *anyopaque,
    start_: *const fn (context: *anyopaque, arena: Allocator, ask: Ask) anyerror!void,
    state_: *const fn (context: *anyopaque, arena: Allocator, ask: Ask) anyerror!State,
    log_: *const fn (context: *anyopaque, arena: Allocator, ask: Ask) anyerror![]const u8,

    pub fn start(self: Jobs, arena: Allocator, ask: Ask) !void {
        return self.start_(self.context, arena, ask);
    }

    pub fn state(self: Jobs, arena: Allocator, ask: Ask) !State {
        return self.state_(self.context, arena, ask);
    }

    /// Everything that it said. Whole only when it has ended.
    pub fn log(self: Jobs, arena: Allocator, ask: Ask) ![]const u8 {
        return self.log_(self.context, arena, ask);
    }
};

pub const Local = struct {
    io: Io,
    /// Where the logs are (`Settings.runs`).
    runs: []const u8,
    /// `Settings.job`.
    program: []const []const u8,

    pub fn jobs(self: *Local) Jobs {
        return .{ .context = self, .start_ = start, .state_ = state, .log_ = log };
    }

    pub fn logPath(self: *const Local, arena: Allocator, ask: Ask) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s}/{s}/{s}.log", .{ self.runs, ask.commit, ask.name });
    }

    /// The first shell ends at once, so that the job is no child of the tool's. The second
    /// one has the log's path among its arguments, by which `isRunning` knows it.
    const in_the_background =
        \\log=$1; cd "$2" || exit 1; shift 2; rm -f "$log.end"
        \\( "$@" > "$log" 2>&1 < /dev/null; echo $? > "$log.end-" && mv "$log.end-" "$log.end" ) &
        \\echo $! > "$log.pid"
    ;

    fn start(context: *anyopaque, arena: Allocator, ask: Ask) anyerror!void {
        const self: *Local = @ptrCast(@alignCast(context));
        const path = try self.logPath(arena, ask);
        try Io.Dir.cwd().createDirPath(self.io, std.fs.path.dirname(path).?);
        var minutes: [12]u8 = undefined;
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ "/bin/sh", "-c", in_the_background, "job", path, ask.checkout });
        try argv.appendSlice(arena, try settings.fill(arena, self.program, &.{
            .{ "{system}", @tagName(ask.system) },
            .{ "{minutes}", try std.fmt.bufPrint(&minutes, "{d}", .{ask.minutes}) },
            .{ "{place}", ask.place },
            .{ "{command}", ask.command },
        }));
        // Its own group: what ends the tool's does not end the job.
        var child = try std.process.spawn(self.io, .{ .argv = argv.items, .stdin = .ignore, .stdout = .ignore, .stderr = .inherit, .pgid = 0 });
        const term = try child.wait(self.io);
        if (!term.success()) return error.JobNotStarted;
    }

    fn state(context: *anyopaque, arena: Allocator, ask: Ask) anyerror!State {
        const self: *Local = @ptrCast(@alignCast(context));
        const path = try self.logPath(arena, ask);
        if (try self.ended(arena, path)) |code| return .{ .ended = code };
        if (try self.isRunning(arena, path)) return .running;
        // It may have ended between the two looks.
        return if (try self.ended(arena, path)) |code| .{ .ended = code } else .absent;
    }

    fn ended(self: *Local, arena: Allocator, path: []const u8) !?u8 {
        const text = (try self.read(arena, try std.mem.concat(arena, u8, &.{ path, ".end" }))) orelse return null;
        return std.fmt.parseInt(u8, std.mem.trim(u8, text, " \n"), 10) catch null;
    }

    /// Whether the process that was started for this log is still there, and not another one with its number.
    fn isRunning(self: *Local, arena: Allocator, path: []const u8) !bool {
        const text = (try self.read(arena, try std.mem.concat(arena, u8, &.{ path, ".pid" }))) orelse return false;
        const r = try std.process.run(arena, self.io, .{ .argv = &.{ "ps", "-ww", "-o", "command=", "-p", std.mem.trim(u8, text, " \n") } });
        return r.term.success() and std.mem.find(u8, r.stdout, path) != null;
    }

    fn log(context: *anyopaque, arena: Allocator, ask: Ask) anyerror![]const u8 {
        const self: *Local = @ptrCast(@alignCast(context));
        return (try self.read(arena, try self.logPath(arena, ask))) orelse "";
    }

    fn read(self: *Local, arena: Allocator, path: []const u8) !?[]const u8 {
        return Io.Dir.cwd().readFileAlloc(self.io, path, arena, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => err,
        };
    }
};

/// For tests: jobs that end as they were told to.
pub const Fake = struct {
    /// How a job ends, by its name, or by its name and the first nine digits of its commit: `tests-dom@0123456789`.
    ends: []const End,
    started: std.ArrayList(Ask) = .empty,
    gpa: Allocator,

    pub const End = struct { name: []const u8, exit: u8 = 0, log: []const u8 = "" };

    pub fn jobs(self: *Fake) Jobs {
        return .{ .context = self, .start_ = start, .state_ = state, .log_ = log };
    }

    pub fn deinit(self: *Fake) void {
        self.started.deinit(self.gpa);
    }

    fn endOf(self: *Fake, ask: Ask) End {
        for (self.ends) |e| {
            const at = std.mem.findScalarLast(u8, e.name, '@') orelse continue;
            if (std.mem.eql(u8, e.name[0..at], ask.name) and std.mem.startsWith(u8, ask.commit, e.name[at + 1 ..])) return e;
        }
        return for (self.ends) |e| {
            if (std.mem.eql(u8, e.name, ask.name)) break e;
        } else .{ .name = ask.name };
    }

    fn start(context: *anyopaque, _: Allocator, ask: Ask) anyerror!void {
        const self: *Fake = @ptrCast(@alignCast(context));
        try self.started.append(self.gpa, ask);
    }

    fn state(context: *anyopaque, _: Allocator, ask: Ask) anyerror!State {
        const self: *Fake = @ptrCast(@alignCast(context));
        for (self.started.items) |s| {
            if (std.mem.eql(u8, s.name, ask.name) and std.mem.eql(u8, s.commit, ask.commit)) return .{ .ended = self.endOf(ask).exit };
        }
        return .absent;
    }

    fn log(context: *anyopaque, _: Allocator, ask: Ask) anyerror![]const u8 {
        const self: *Fake = @ptrCast(@alignCast(context));
        return self.endOf(ask).log;
    }
};

const testing = std.testing;

/// Asks until the job has ended.
fn waitFor(arena: Allocator, jobs: Jobs, ask: Ask) !u8 {
    while (true) switch (try jobs.state(arena, ask)) {
        .ended => |code| return code,
        .running => Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {},
        .absent => return error.JobIsGone,
    };
}

test "a job goes on by itself: another tool finds it running, reads its end, and knows one that is gone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const here = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try tmp.dir.createDirPath(testing.io, "checkout");
    const ask: Ask = .{
        .name = "check",
        .commit = "0123456789",
        .checkout = try std.fs.path.join(arena, &.{ here, "checkout" }),
        .place = "x-1",
        .system = .macos,
        .minutes = 7,
        // It waits for a file that the test makes, and ends when a test that failed takes the directory away.
        .command = "pwd; while [ ! -e go ]; do [ -e ../checkout ] || exit 9; sleep 0.01; done; echo ended; exit 3",
    };
    const program = [_][]const u8{ "/bin/sh", "-c", "echo $1 $2 $3; eval \"$4\"", "remote", "{system}", "{minutes}", "{place}", "{command}" };
    {
        var first: Local = .{ .io = testing.io, .runs = try std.fs.path.join(arena, &.{ here, "runs" }), .program = &program };
        try testing.expectEqual(State.absent, try first.jobs().state(arena, ask));
        try first.jobs().start(arena, ask);
    }
    var second: Local = .{ .io = testing.io, .runs = try std.fs.path.join(arena, &.{ here, "runs" }), .program = &program };
    const jobs = second.jobs();
    try testing.expectEqual(State.running, try jobs.state(arena, ask));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "checkout/go", .data = "" });
    try testing.expectEqual(3, try waitFor(arena, jobs, ask));
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "macos 7 x-1\n{s}/checkout\nended\n", .{here}), try jobs.log(arena, ask));

    // The machine stopped: no end was written, and its number is another process's.
    const path = try second.logPath(arena, ask);
    try Io.Dir.cwd().deleteFile(testing.io, try std.mem.concat(arena, u8, &.{ path, ".end" }));
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.mem.concat(arena, u8, &.{ path, ".pid" }), .data = "1\n" });
    try testing.expectEqual(State.absent, try jobs.state(arena, ask));

    // Started again, it does not have the end of the time before.
    try tmp.dir.deleteFile(testing.io, "checkout/go");
    try jobs.start(arena, ask);
    try testing.expectEqual(State.running, try jobs.state(arena, ask));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "checkout/go", .data = "" });
    try testing.expectEqual(3, try waitFor(arena, jobs, ask));

    var nowhere = ask;
    nowhere.checkout = "/nowhere";
    try testing.expectError(error.JobNotStarted, jobs.start(arena, nowhere));
}
