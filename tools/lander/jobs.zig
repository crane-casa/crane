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
    /// The command runs on this machine: a program of the integrator's, which finds its
    /// machines itself.
    here: bool = false,
    /// It has to run on `system`, and waits for room there. Else it may go to another one.
    held: bool = true,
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
    busy_: *const fn (context: *anyopaque, arena: Allocator, commit: []const u8) anyerror!bool,
    end_: *const fn (context: *anyopaque, arena: Allocator, commit: []const u8) anyerror!void,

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

    /// Whether any job of that commit runs still, whoever started it.
    pub fn busy(self: Jobs, arena: Allocator, commit: []const u8) !bool {
        return self.busy_(self.context, arena, commit);
    }

    /// Ends what runs still of a commit that nobody asks about any more: it has a machine, and
    /// the place of the next one's.
    pub fn end(self: Jobs, arena: Allocator, commit: []const u8) !void {
        return self.end_(self.context, arena, commit);
    }
};

pub const Local = struct {
    io: Io,
    /// Where the logs are (`Settings.runs`).
    runs: []const u8,
    /// `Settings.job`.
    program: []const []const u8,
    /// `Settings.end_job`.
    end_program: []const []const u8 = &.{},

    pub fn jobs(self: *Local) Jobs {
        return .{ .context = self, .start_ = start, .state_ = state, .log_ = log, .busy_ = busy, .end_ = end };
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
        // It says what a job on another machine says of itself.
        const by_itself = [_][]const u8{ "/bin/sh", "-c", "echo \"crane-remote: tree $1 clean\"; eval \"$2\"; end=$?; echo \"crane-remote: exit $end at $(TZ=America/New_York date '+%-I:%M %p ET %Y-%m-%d')\"; exit $end", "here", ask.commit, "{command}" };
        try argv.appendSlice(arena, try settings.fill(arena, if (ask.here) &by_itself else self.program, &.{
            .{ "{system}", @tagName(ask.system) },
            .{ "{minutes}", try std.fmt.bufPrint(&minutes, "{d}", .{ask.minutes}) },
            .{ "{place}", ask.place },
            .{ "{held}", if (ask.held) "1" else "0" },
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

    fn busy(context: *anyopaque, arena: Allocator, commit: []const u8) anyerror!bool {
        const self: *Local = @ptrCast(@alignCast(context));
        return (try self.running(arena, commit)).len > 0;
    }

    /// The logs of the jobs of a commit that run still.
    fn running(self: *Local, arena: Allocator, commit: []const u8) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        const above = try std.fs.path.join(arena, &.{ self.runs, commit });
        var dir = Io.Dir.cwd().openDir(self.io, above, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return out.items,
            else => return err,
        };
        defer dir.close(self.io);
        var each = dir.iterate();
        while (try each.next(self.io)) |e| {
            if (!std.mem.endsWith(u8, e.name, ".log.pid")) continue;
            const path = try std.fs.path.join(arena, &.{ above, e.name[0 .. e.name.len - ".pid".len] });
            if (try self.ended(arena, path) == null and try self.isRunning(arena, path)) try out.append(arena, path);
        }
        return out.items;
    }

    fn end(context: *anyopaque, arena: Allocator, commit: []const u8) anyerror!void {
        const self: *Local = @ptrCast(@alignCast(context));
        if (self.end_program.len == 0) return;
        for (try self.running(arena, commit)) |path| {
            // Where it cannot be ended it runs to its own end, as it would have.
            _ = std.process.run(arena, self.io, .{ .argv = try settings.fill(arena, self.end_program, &.{.{ "{log}", path }}) }) catch continue;
        }
    }

    /// Forgets that a job failed, so that whoever asks for it next has it done anew. False when it did not fail.
    pub fn forget(self: *Local, arena: Allocator, commit: []const u8, name: []const u8) !bool {
        const path = try self.logPath(arena, .{ .name = name, .commit = commit, .checkout = "", .place = "", .command = "" });
        if (((try self.ended(arena, path)) orelse return false) == 0) return false;
        for ([_][]const u8{ ".end", ".pid" }) |suffix| try Io.Dir.cwd().deleteFile(self.io, try std.mem.concat(arena, u8, &.{ path, suffix }));
        return true;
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
    /// The commits of which a job runs still.
    running: []const []const u8 = &.{},
    /// The names of jobs that do not come to an end, or `name@commit` as in `ends`.
    slow: []const []const u8 = &.{},
    /// Whether what is ended runs no more.
    ends_what_runs: bool = false,
    /// The commits whose jobs were ended.
    ended: std.ArrayList([]const u8) = .empty,
    gpa: Allocator,

    /// `{commit}` in a log is the job's commit.
    pub const End = struct { name: []const u8, exit: u8 = 0, log: []const u8 = passed };

    const ran = "test_launcher: x: seed 0x1, batch 1: PASS 3 SKIP 0 FAIL 0; wall 1 s\n";

    /// What a job says that nothing is told of: it ran three times, and three tests passed.
    pub const passed = "crane-remote: tree {commit} clean\n" ++ ran ++ ran ++ ran ++ "crane-remote: exit 0 at 3:51 PM ET 2026-12-28\n";

    pub fn jobs(self: *Fake) Jobs {
        return .{ .context = self, .start_ = start, .state_ = state, .log_ = log, .busy_ = busy, .end_ = end };
    }

    pub fn deinit(self: *Fake) void {
        self.started.deinit(self.gpa);
        self.ended.deinit(self.gpa);
    }

    fn end(context: *anyopaque, _: Allocator, commit: []const u8) anyerror!void {
        const self: *Fake = @ptrCast(@alignCast(context));
        try self.ended.append(self.gpa, commit);
        if (self.ends_what_runs) self.running = &.{};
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
            if (!std.mem.eql(u8, s.name, ask.name) or !std.mem.eql(u8, s.commit, ask.commit)) continue;
            for (self.slow) |name| {
                const at = std.mem.findScalarLast(u8, name, '@') orelse name.len;
                if (std.mem.eql(u8, name[0..at], ask.name) and (at == name.len or std.mem.startsWith(u8, ask.commit, name[at + 1 ..]))) return .running;
            }
            return .{ .ended = self.endOf(ask).exit };
        }
        return .absent;
    }

    fn busy(context: *anyopaque, _: Allocator, commit: []const u8) anyerror!bool {
        const self: *Fake = @ptrCast(@alignCast(context));
        return for (self.running) |c| {
            if (std.mem.eql(u8, c, commit)) break true;
        } else false;
    }

    fn log(context: *anyopaque, arena: Allocator, ask: Ask) anyerror![]const u8 {
        const self: *Fake = @ptrCast(@alignCast(context));
        return std.mem.replaceOwned(u8, arena, self.endOf(ask).log, "{commit}", ask.commit);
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

/// A job's command that goes on until `file` is in its checkout, or until nobody can put it there any
/// more. A job outlives whoever started it. A test that failed takes the directory away; one that ran
/// over its limit is killed and takes nothing away, but its process, `by`, is gone.
fn until(arena: Allocator, file: []const u8, by: std.posix.pid_t) ![]const u8 {
    return std.fmt.allocPrint(arena, "while [ ! -e {s} ]; do [ -e ../checkout ] && kill -0 {d} 2>/dev/null || exit 9; sleep 0.01; done", .{ file, by });
}

/// The number of the process that runs the tests: a shell says whose child it is.
fn ownNumber(arena: Allocator) !std.posix.pid_t {
    const r = try std.process.run(arena, testing.io, .{ .argv = &.{ "/bin/sh", "-c", "echo $PPID" } });
    return std.fmt.parseInt(std.posix.pid_t, std.mem.trim(u8, r.stdout, " \n"), 10);
}

/// How many processes have `word` among their arguments.
fn processesWith(arena: Allocator, word: []const u8) !usize {
    const r = try std.process.run(arena, testing.io, .{ .argv = &.{ "ps", "-A", "-ww", "-o", "command=" } });
    if (!r.term.success()) return error.NoProcesses;
    var n: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, r.stdout, '\n');
    while (lines.next()) |line| n += @intFromBool(std.mem.find(u8, line, word) != null);
    return n;
}

test "a test's job ends with the test's process, however that one ends" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const here = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try tmp.dir.createDirPath(testing.io, "checkout");
    // It stands for a test that runs over its limit: it is killed, and takes nothing away.
    var test_process = try std.process.spawn(testing.io, .{ .argv = &.{ "sleep", "600" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    defer test_process.kill(testing.io);
    var local: Local = .{ .io = testing.io, .runs = try std.fs.path.join(arena, &.{ here, "runs" }), .program = &.{ "/bin/sh", "-c", "{command}" } };
    const ask: Ask = .{ .name = "check", .commit = "0123456789", .checkout = try std.fs.path.join(arena, &.{ here, "checkout" }), .place = "x", .command = try until(arena, "go", test_process.id.?) };
    try local.jobs().start(arena, ask);
    defer tmp.dir.writeFile(testing.io, .{ .sub_path = "checkout/go", .data = "" }) catch {};
    try testing.expectEqual(State.running, try local.jobs().state(arena, ask));
    try testing.expect(try processesWith(arena, here) > 0);
    test_process.kill(testing.io);
    // Half a minute at least, on a machine that has nothing else to do.
    for (0..300) |_| {
        if (try processesWith(arena, here) == 0) break;
        Io.sleep(testing.io, .fromMilliseconds(100), .awake) catch {};
    }
    try testing.expectEqual(0, try processesWith(arena, here));
    try testing.expectEqual(State{ .ended = 9 }, try local.jobs().state(arena, ask));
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
        // It waits for a file that the test makes.
        .command = try std.fmt.allocPrint(arena, "pwd; {s}; echo ended; exit 3", .{try until(arena, "go", try ownNumber(arena))}),
    };
    const program = [_][]const u8{ "/bin/sh", "-c", "echo $1 $2 $3 $4; eval \"$5\"", "remote", "{system}", "{minutes}", "{place}", "own={held}", "{command}" };
    {
        var first: Local = .{ .io = testing.io, .runs = try std.fs.path.join(arena, &.{ here, "runs" }), .program = &program };
        try testing.expectEqual(State.absent, try first.jobs().state(arena, ask));
        try first.jobs().start(arena, ask);
    }
    var second: Local = .{ .io = testing.io, .runs = try std.fs.path.join(arena, &.{ here, "runs" }), .program = &program };
    const jobs = second.jobs();
    try testing.expectEqual(State.running, try jobs.state(arena, ask));
    try testing.expect(try jobs.busy(arena, ask.commit));
    try testing.expect(!try jobs.busy(arena, "9876543210"));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "checkout/go", .data = "" });
    try testing.expectEqual(3, try waitFor(arena, jobs, ask));
    try testing.expect(!try jobs.busy(arena, ask.commit));
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "macos 7 x-1 own=1\n{s}/checkout\nended\n", .{here}), try jobs.log(arena, ask));

    // The machine stopped: no end was written, and its number is another process's.
    const path = try second.logPath(arena, ask);
    try Io.Dir.cwd().deleteFile(testing.io, try std.mem.concat(arena, u8, &.{ path, ".end" }));
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.mem.concat(arena, u8, &.{ path, ".pid" }), .data = "1\n" });
    try testing.expectEqual(State.absent, try jobs.state(arena, ask));
    try testing.expect(!try jobs.busy(arena, ask.commit));

    // Started again, it does not have the end of the time before.
    try tmp.dir.deleteFile(testing.io, "checkout/go");
    try jobs.start(arena, ask);
    try testing.expectEqual(State.running, try jobs.state(arena, ask));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "checkout/go", .data = "" });
    try testing.expectEqual(3, try waitFor(arena, jobs, ask));

    // It can be asked for anew when it failed, and only then.
    try testing.expect(try second.forget(arena, ask.commit, ask.name));
    try testing.expectEqual(State.absent, try jobs.state(arena, ask));
    try testing.expect(!try second.forget(arena, ask.commit, ask.name));

    // One that may go elsewhere says so.
    var elsewhere = ask;
    elsewhere.name = "elsewhere";
    elsewhere.held = false;
    elsewhere.command = "true";
    try jobs.start(arena, elsewhere);
    try testing.expectEqual(0, try waitFor(arena, jobs, elsewhere));
    try testing.expectEqualStrings("macos 7 x-1 own=0\n", try jobs.log(arena, elsewhere));
    try testing.expect(!try second.forget(arena, elsewhere.commit, elsewhere.name));

    // A program of this machine says the same of itself as a job elsewhere.
    var here_ask = ask;
    here_ask.name = "pair";
    here_ask.here = true;
    here_ask.command = "echo $(basename $PWD); (exit 4)";
    try jobs.start(arena, here_ask);
    try testing.expectEqual(4, try waitFor(arena, jobs, here_ask));
    const said = try jobs.log(arena, here_ask);
    try testing.expect(std.mem.startsWith(u8, said, "crane-remote: tree 0123456789 clean\ncheckout\ncrane-remote: exit 4 at "));

    // One that nobody wants any more is ended by the program that knows how, and no other one.
    var first_of_two = ask;
    first_of_two.commit = "5555555555";
    first_of_two.command = try std.fmt.allocPrint(arena, "{s}; exit 130", .{try until(arena, "stop", try ownNumber(arena))});
    try jobs.start(arena, first_of_two);
    second.end_program = &.{ "/bin/sh", "-c", "case $0 in */5555555555/check.log) : > \"$1\" ;; *) exit 1 ;; esac", "{log}", try std.fs.path.join(arena, &.{ here, "checkout", "stop" }) };
    try jobs.end(arena, "4444444444");
    try testing.expectEqual(State.running, try jobs.state(arena, first_of_two));
    try jobs.end(arena, "5555555555");
    try testing.expectEqual(130, try waitFor(arena, jobs, first_of_two));

    var nowhere = ask;
    nowhere.checkout = "/nowhere";
    try testing.expectError(error.JobNotStarted, jobs.start(arena, nowhere));
}
