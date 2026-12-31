//! What a build of Crane costs as a whole (GitHub #1815): the most memory that
//! all of its processes hold at one moment, and the instructions that they retire.
//! Tests that run while the build goes on are counted apart (GitHub #2160).
//!
//!   build_cost [options] -- <command> <argument>...
//!
//!   --limit=<bytes>     fail when all processes together, without the tests,
//!                       reach this much (default 12000000000; 0: no limit)
//!   --build=<name>      the build's name in its record
//!   --commit=<sha>      the commit in its record
//!   --history=<file>    add the record to this file, one line of JSON
//!   --against=<file>    fail when the build holds a tenth more than in the last
//!                       record of the same build, system and number of jobs there
//!
//! The command runs as it would by itself. Ten times a second the tool looks at
//! it and at every process below it. The most that a step of the build may hold
//! (`max_rss`) says nothing of a build: two steps of 9 GB side by side hold 18.
//!
//! What is counted:
//! - memory: on Linux the pages of each process that are in memory, those of the
//!   files that it has mapped with them, and what is swapped out; on macOS its
//!   footprint. The sum of all processes at one moment, never of their peaks.
//! - the tests' memory: that of the test launcher (tools/test_launcher/) and of
//!   what it starts. It says how many tests ran beside each other, which large
//!   ones among them, and on how many cores: nothing of the compiler. The limit
//!   is not for it. Thirty processes of one program have its file in memory once,
//!   so its pages count once.
//! - instructions and cycles: user space. On Linux from counters that every
//!   process of the build is born with, so none is missed. On macOS from each
//!   process, as last seen.
//!
//! - CPU time: of the build's own processes as last seen; of the tests by the
//!   system's count, which has those that ended before any look.
//!
//! A process that begins and ends between two looks is not seen, and of each the
//! last moment is not. So the CPU time of the build's own processes is held
//! against what the system says they took. Where more than a tenth of it is
//! missing, and more than a second, the build may have held more than the tool
//! saw: it says so, and so does the record, against which no later build is held.
//! It fails for what it saw, never for what it did not (GitHub #2325). A run that
//! took less than a minute of it found nearly everything made, and has no record.
//!
//! Exit status: the command's own when it is not 0; else 1 when a check above
//! fails, and 2 for a usage error.

const std = @import("std");
const builtin = @import("builtin");
const counters = @import("perf_counters");
const proc = counters.proc;
const perf_event = counters.perf_event;
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Below this every documented build of Crane is to stay, on every system (GitHub #1453).
pub const default_limit: u64 = 12_000_000_000;
/// Of a build of which less of its CPU time was seen, what it held is not known: at least the figure.
const least_seen = 0.9;

/// The CPU time below which a build has compiled nothing.
const least_work_ns = std.time.ns_per_min;

/// Whether a build that took this much CPU time compiled something: otherwise it held little, and has no record.
fn compiled(own_ns: u64) bool {
    return own_ns >= least_work_ns;
}

/// The share of the build's own CPU time that its processes that were seen took. A
/// second may be missing: some systems count CPU time in hundredths of one.
fn shareSeen(seen_ns: u64, all_ns: u64) f64 {
    if (all_ns -| seen_ns < std.time.ns_per_s) return 1;
    return @as(f64, @floatFromInt(seen_ns)) / @as(f64, @floatFromInt(all_ns));
}

/// How much more than in the last record a build may hold.
const growth_allowed = 1.1;
const look_every_ms = 100;

/// What one run of a build cost. One line of a history file.
pub const Record = struct {
    commit: []const u8 = "",
    date: []const u8 = "",
    system: []const u8,
    build: []const u8,
    /// `-j`: how many steps the build runs at once.
    jobs: u32 = 0,
    seconds: u64 = 0,
    /// 0 where the system counts none.
    instructions: u64 = 0,
    cycles: u64 = 0,
    /// All processes but the tests at the moment when they held the most.
    memory: u64,
    largest: []const u8 = "",
    /// The largest process's own peak.
    largest_memory: u64 = 0,
    /// The same of the tests that ran. Before December 2026 `memory` had them.
    tests_memory: u64 = 0,
    largest_test: []const u8 = "",
    largest_test_memory: u64 = 0,
    /// `shareSeen`. Under `least_seen` the memory is the least that it can have been.
    seen: f64 = 1,
};

pub const system_name = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);

/// The last record of the same build, system and number of jobs whose memory is known.
pub fn lastOf(arena: Allocator, history: []const u8, record: Record) ?Record {
    var found: ?Record = null;
    var lines = std.mem.tokenizeScalar(u8, history, '\n');
    while (lines.next()) |line| {
        const r = std.json.parseFromSliceLeaky(Record, arena, line, .{ .ignore_unknown_fields = true }) catch continue;
        if (std.mem.eql(u8, r.build, record.build) and std.mem.eql(u8, r.system, record.system) and r.jobs == record.jobs and r.seen >= least_seen) found = r;
    }
    return found;
}

/// Why `record` fails, a line for each reason; empty when it does not.
pub fn faults(arena: Allocator, record: Record, limit: u64, before: ?Record) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (limit > 0 and record.memory >= limit) try out.append(arena, try std.fmt.allocPrint(arena, "the build held {d:.2} GB, and {d:.2} GB is the limit", .{ gigabytes(record.memory), gigabytes(limit) }));
    if (before) |b| if (@as(f64, @floatFromInt(record.memory)) > growth_allowed * @as(f64, @floatFromInt(b.memory))) {
        try out.append(arena, try std.fmt.allocPrint(arena, "the build held {d:.2} GB, {d:.0} % more than at {s} ({d:.2} GB)", .{ gigabytes(record.memory), 100 * (@as(f64, @floatFromInt(record.memory)) / @as(f64, @floatFromInt(b.memory)) - 1), if (b.commit.len > 0) b.commit else "the last record", gigabytes(b.memory) }));
    };
    return out.items;
}

fn gigabytes(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / 1e9;
}

/// What a process of a build is, by its command line: the compiler with what it
/// makes ("zig test tests": it makes the test program `tests`, which runs under its
/// own name), a C file, a linker, or the program's name. `response`: the text of
/// the file that the compiler takes its arguments from (`@file`).
pub fn describe(arena: Allocator, argv: []const []const u8, response: ?[]const u8) ![]const u8 {
    if (argv.len == 0) return "?";
    const program = std.fs.path.basename(argv[0]);
    if (argv.len < 2) return program;
    const verb = argv[1];
    for ([_][]const u8{ "build-exe", "build-lib", "build-obj", "test" }) |kind| if (std.mem.eql(u8, verb, kind)) {
        const name = argumentAfter(argv, response, "--name") orelse "";
        if (name.len > 0 and !std.mem.eql(u8, name, "test")) return std.fmt.allocPrint(arena, "zig {s} {s}", .{ kind, name });
        // A suite inside a source file has that file for its name, no other, and a part of
        // a program that LLVM gets by itself (tools/llvm_parts) its object.
        const root = argumentWith(argv, response, "-Mroot=") orelse argumentWith(argv, response, "-femit-bin=") orelse return std.fmt.allocPrint(arena, "zig {s}", .{kind});
        return std.fmt.allocPrint(arena, "zig {s} {s}", .{ kind, fromRepository(root) });
    };
    for ([_][]const u8{ "ld.lld", "ld64.lld", "lld-link", "wasm-ld" }) |linker| if (std.mem.eql(u8, verb, linker)) {
        return std.fmt.allocPrint(arena, "{s} {s}", .{ linker, std.fs.path.basename(argumentAfter(argv, response, "-o") orelse "") });
    };
    for ([_][]const u8{ "clang", "cc", "c++", "-cc1", "-cc1as" }) |compiler| if (std.mem.eql(u8, verb, compiler)) {
        for (argv[2..]) |a| for ([_][]const u8{ ".c", ".cc", ".cpp", ".cxx", ".S", ".s", ".m", ".mm" }) |ending| {
            if (std.mem.endsWith(u8, a, ending)) return std.fmt.allocPrint(arena, "clang {s}", .{std.fs.path.basename(a)});
        };
        return "clang";
    };
    if (std.mem.eql(u8, program, "zig")) return std.fmt.allocPrint(arena, "zig {s}", .{verb});
    return program;
}

/// The argument after the last `flag`: a compile names its own program last.
fn argumentAfter(argv: []const []const u8, response: ?[]const u8, flag: []const u8) ?[]const u8 {
    if (response) |text| {
        var found: ?[]const u8 = null;
        var previous: []const u8 = "";
        var it: Quoted = .{ .text = text };
        while (it.next()) |a| {
            if (std.mem.eql(u8, previous, flag)) found = a;
            previous = a;
        }
        if (found != null) return found;
    }
    var found: ?[]const u8 = null;
    for (argv[0..argv.len -| 1], 1..) |a, next| if (std.mem.eql(u8, a, flag)) {
        found = argv[next];
    };
    return found;
}

/// What follows `prefix` in the last argument that has it.
fn argumentWith(argv: []const []const u8, response: ?[]const u8, prefix: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (argv) |a| if (std.mem.startsWith(u8, a, prefix)) {
        found = a[prefix.len..];
    };
    if (response) |text| {
        var it: Quoted = .{ .text = text };
        while (it.next()) |a| if (std.mem.startsWith(u8, a, prefix)) {
            found = a[prefix.len..];
        };
    }
    return found;
}

/// A compiler's argument file: each argument in double quotes. One with a quote
/// or a backslash of its own comes out with its escapes; no name has either.
const Quoted = struct {
    text: []const u8,
    at: usize = 0,

    fn next(self: *Quoted) ?[]const u8 {
        const open = std.mem.indexOfScalarPos(u8, self.text, self.at, '"') orelse return null;
        var i = open + 1;
        while (i < self.text.len and self.text[i] != '"') i += if (self.text[i] == '\\') 2 else 1;
        if (i >= self.text.len) return null;
        self.at = i + 1;
        return self.text[open + 1 .. i];
    }
};

/// "/home/x/crane/src/dom/root.zig" -> "src/dom/root.zig".
fn fromRepository(path: []const u8) []const u8 {
    for ([_][]const u8{ "/src/", "/tests/", "/tools/" }) |dir| if (std.mem.lastIndexOf(u8, path, dir)) |i| return path[i + 1 ..];
    return std.fs.path.basename(path);
}

/// The program that starts the tests (tools/test_launcher/).
const launcher_name = "test_launcher";

/// What one running test holds: memory of its own, and the pages of the program's file.
const Test = struct { program: []const u8, own: u64, file: u64 };

/// What the tests hold together. The pages of a file are in memory once, for all
/// processes that have it mapped: as many as the one has that has the most.
fn heldByTests(tests: []const Test) u64 {
    var sum: u64 = 0;
    for (tests, 0..) |t, i| {
        sum += t.own;
        var most = t.file;
        for (tests, 0..) |other, j| {
            if (j == i or !std.mem.eql(u8, other.program, t.program)) continue;
            // The first of a program answers for all of them.
            if (j < i) break;
            most = @max(most, other.file);
        } else sum += most;
    }
    return sum;
}

/// One process of the build, as it was last seen.
const Seen = struct {
    pid: i32,
    start: u64,
    name: []const u8 = "?",
    /// The test launcher, or what it started.
    is_test: bool = false,
    /// How often its command line was read: it is another one after an exec.
    named: u8 = 0,
    peak: u64 = 0,
    cpu_ns: u64 = 0,
    instructions: u64 = 0,
    cycles: u64 = 0,
    /// Of a test launcher: the CPU time of its own and of all that it started, ended or not.
    tests_ns: u64 = 0,
};

/// The build's processes, and the most that they held together.
const Watch = struct {
    arena: Allocator,
    io: Io,
    root: i32,
    processes: std.ArrayList(Seen) = .empty,
    /// The build's own: all but the tests.
    memory: u64 = 0,
    /// The processes at that moment, the largest first.
    at_peak: std.ArrayList(Part) = .empty,
    /// What the tests held at that moment.
    beside: u64 = 0,
    /// The most that the tests held, at a moment of their own, and the largest of them then.
    tests_memory: u64 = 0,
    tests_at_peak: std.ArrayList(Part) = .empty,

    const Part = struct { name: []const u8, memory: u64 };
    /// The looks at a process in which its command line may still change.
    const names_until = 20;

    fn look(self: *Watch) !void {
        // What a look needs for itself: the arguments of a program of 1,400 modules are 3 MB, and a
        // run of every suite has twenty thousand processes.
        var scratch_state: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
        defer scratch_state.deinit();
        const scratch = scratch_state.allocator();
        var pids: [proc.max_processes]i32 = undefined;
        const n = proc.members(.{ .root = self.root }, &pids);
        var parts: std.ArrayList(Part) = .empty;
        var together: u64 = 0;
        var tests: std.ArrayList(Test) = .empty;
        var tests_parts: std.ArrayList(Part) = .empty;
        // A process stands after the one that started it. So it is read later, and what one that
        // ends in between took is not in both.
        var launchers: std.ArrayList(struct { at: usize, cpu_ns: u64 = 0 }) = .empty;
        var launcher_of: std.AutoHashMapUnmanaged(i32, usize) = .empty;
        for (pids[0..n]) |pid| {
            const usage = proc.usageOf(pid) orelse continue;
            const at = try self.find(pid, usage.start_abs);
            const seen = &self.processes.items[at];
            if (seen.named < names_until) {
                seen.named += 1;
                if (self.nameOf(scratch, pid)) |name| {
                    if (!std.mem.eql(u8, name, seen.name)) seen.name = try self.arena.dupe(u8, name);
                } else |_| {}
            }
            if (std.mem.eql(u8, seen.name, launcher_name) and !launcher_of.contains(pid)) {
                var below: [proc.max_processes]i32 = undefined;
                for (below[0..proc.members(.{ .root = pid }, &below)]) |one| try launcher_of.put(scratch, one, launchers.items.len);
                try launchers.append(scratch, .{ .at = at });
            }
            seen.is_test = if (launcher_of.get(pid)) |launcher| is: {
                launchers.items[launcher].cpu_ns += usage.cpu_ns + usage.ended_children_ns;
                break :is true;
            } else false;
            const memory = memoryOf(usage);
            const own = @min(memory, usage.footprint);
            seen.peak = @max(seen.peak, if (seen.is_test) own else memory, usage.peak_lifetime);
            seen.cpu_ns = @max(seen.cpu_ns, usage.cpu_ns);
            seen.instructions = @max(seen.instructions, usage.instructions);
            seen.cycles = @max(seen.cycles, usage.cycles);
            if (seen.is_test) {
                try tests.append(scratch, .{ .program = seen.name, .own = own, .file = memory - own });
                try tests_parts.append(scratch, .{ .name = seen.name, .memory = own });
                continue;
            }
            together += memory;
            try parts.append(scratch, .{ .name = seen.name, .memory = memory });
        }
        for (launchers.items) |launcher| {
            const seen = &self.processes.items[launcher.at];
            seen.tests_ns = @max(seen.tests_ns, launcher.cpu_ns);
        }
        const by_tests = heldByTests(tests.items);
        if (by_tests > self.tests_memory) {
            self.tests_memory = by_tests;
            try self.keep(&self.tests_at_peak, tests_parts.items);
        }
        if (together <= self.memory) return;
        self.memory = together;
        self.beside = by_tests;
        try self.keep(&self.at_peak, parts.items);
    }

    /// `parts`, the largest first, in place of what `list` had.
    fn keep(self: *Watch, list: *std.ArrayList(Part), parts: []Part) !void {
        std.mem.sort(Part, parts, {}, struct {
            fn larger(_: void, a: Part, b: Part) bool {
                return a.memory > b.memory;
            }
        }.larger);
        list.clearRetainingCapacity();
        try list.appendSlice(self.arena, parts);
    }

    /// Where in `processes` this one is.
    fn find(self: *Watch, pid: i32, start: u64) !usize {
        // The last that were added are the ones that run.
        var i = self.processes.items.len;
        while (i > 0) {
            i -= 1;
            const p = &self.processes.items[i];
            if (p.pid == pid and p.start == start) return i;
        }
        try self.processes.append(self.arena, .{ .pid = pid, .start = start });
        return self.processes.items.len - 1;
    }

    /// In `scratch`, until the look ends.
    fn nameOf(self: *Watch, scratch: Allocator, pid: i32) ![]const u8 {
        const argv = try commandLine(scratch, pid);
        // One that has ended has none.
        if (argv.len == 0) return error.NoSuchProcess;
        const response = for (argv) |a| {
            if (a.len > 1 and a[0] == '@') break Io.Dir.cwd().readFileAlloc(self.io, a[1..], scratch, .limited(64 << 20)) catch null;
        } else null;
        return describe(scratch, argv, response);
    }

    /// The CPU time of the build's own processes, as they were last seen.
    fn buildNs(self: *const Watch) u64 {
        var sum: u64 = 0;
        for (self.processes.items) |p| if (!p.is_test) {
            sum += p.cpu_ns;
        };
        return sum;
    }

    /// The CPU time of the tests, with the test launcher's.
    fn testsNs(self: *const Watch) u64 {
        var sum: u64 = 0;
        for (self.processes.items) |p| sum += p.tests_ns;
        return sum;
    }

    /// The process that held the most by itself: of the tests, or of the others.
    fn largest(self: *const Watch, of_tests: bool) ?*const Seen {
        var found: ?*const Seen = null;
        for (self.processes.items) |*p| if (p.is_test == of_tests and (found == null or p.peak > found.?.peak)) {
            found = p;
        };
        return found;
    }
};

/// What a process holds: see the head of this file.
fn memoryOf(usage: proc.Usage) u64 {
    if (builtin.os.tag != .linux) return usage.footprint;
    var path: [64]u8 = undefined;
    var text: [4096]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&path, "/proc/{d}/status", .{usage.pid}, 0) catch return usage.resident;
    const status = proc.linux.parseStatus(proc.linux.readFile(name, &text) orelse return usage.resident);
    return (status.vm_rss orelse 0) + (status.vm_swap orelse 0);
}

/// A process's command line, as its arguments.
fn commandLine(arena: Allocator, pid: i32) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const text = try arena.alloc(u8, 1 << 18);
    switch (builtin.os.tag) {
        .linux => {
            var path: [64]u8 = undefined;
            const read = proc.linux.readFile(try std.fmt.bufPrintSentinel(&path, "/proc/{d}/cmdline", .{pid}, 0), text) orelse return error.NoSuchProcess;
            var it = std.mem.splitScalar(u8, read, 0);
            while (it.next()) |a| if (a.len > 0 or it.index != null) try out.append(arena, a);
        },
        .macos => {
            // The count, the program's path, zeros, then the arguments and the environment.
            const procargs2 = 49;
            var mib = [_]c_int{ std.c.CTL.KERN, procargs2, pid };
            var len: usize = text.len;
            if (std.c.sysctl(&mib, mib.len, text.ptr, &len, null, 0) != 0 or len < 4) return error.NoSuchProcess;
            const count = std.mem.readInt(u32, text[0..4], builtin.cpu.arch.endian());
            const path_end = std.mem.indexOfScalarPos(u8, text[0..len], 4, 0) orelse return error.NoSuchProcess;
            const start = std.mem.indexOfNonePos(u8, text[0..len], path_end, "\x00") orelse return error.NoSuchProcess;
            var it = std.mem.splitScalar(u8, text[start..len], 0);
            while (out.items.len < count) try out.append(arena, it.next() orelse break);
        },
        else => return error.NoSuchProcess,
    }
    return out.items;
}

/// Runs `argv` and watches it.
const Outcome = struct {
    term: std.process.Child.Term,
    watch: Watch,
    counted: proc.LaunchCounts,
    seconds: u64,
    /// All of its processes, by the system's count.
    cpu_ns: u64,

    /// The same without the tests.
    fn buildNs(self: *const Outcome) u64 {
        return self.cpu_ns -| self.watch.testsNs();
    }
};

fn measure(arena: Allocator, io: Io, argv: []const []const u8) !Outcome {
    if (!proc.supported) return error.UnsupportedSystem;
    const cpu_before = childrenCpuNs();
    const began = Io.Clock.awake.now(io);
    var launch: perf_event.Launch = .{};
    defer launch.finish();
    const options: std.process.SpawnOptions = .{ .argv = argv };
    var child = if (perf_event.supported) try perf_event.spawn(&launch, io, options) else try std.process.spawn(io, options);
    var ending: Ending = .{ .child = &child, .io = io };
    var watch: Watch = .{ .arena = arena, .io = io, .root = child.id.? };
    const waiter = try std.Thread.spawn(.{}, Ending.wait, .{&ending});
    while (!ending.ended.load(.acquire)) {
        try watch.look();
        Io.sleep(io, .fromMilliseconds(look_every_ms), .awake) catch {};
    }
    waiter.join();
    return .{
        .term = try ending.term,
        .watch = watch,
        .counted = if (perf_event.supported) launch.counts() else .{},
        .seconds = @intCast(@divTrunc(began.durationTo(Io.Clock.awake.now(io)).nanoseconds, std.time.ns_per_s)),
        .cpu_ns = childrenCpuNs() - cpu_before,
    };
}

const Ending = struct {
    child: *std.process.Child,
    io: Io,
    term: std.process.Child.WaitError!std.process.Child.Term = undefined,
    ended: std.atomic.Value(bool) = .init(false),

    fn wait(self: *Ending) void {
        self.term = self.child.wait(self.io);
        self.ended.store(true, .release);
    }
};

/// The CPU time of every process below this one that has ended and was waited for.
fn childrenCpuNs() u64 {
    const usage = std.posix.getrusage(std.posix.rusage.CHILDREN);
    var ns: u64 = 0;
    for ([_]std.posix.timeval{ usage.utime, usage.stime }) |t| ns += @as(u64, @intCast(t.sec)) * std.time.ns_per_s + @as(u64, @intCast(t.usec)) * std.time.ns_per_us;
    return ns;
}

fn recordOf(arena: Allocator, outcome: *const Outcome, argv: []const []const u8, build: []const u8, commit: []const u8, io: Io) !Record {
    var instructions = outcome.counted.instructions;
    var cycles = outcome.counted.cycles;
    for (outcome.watch.processes.items) |p| {
        instructions += p.instructions;
        cycles += p.cycles;
    }
    const day = (std.time.epoch.EpochSeconds{ .secs = @intCast(Io.Clock.real.now(io).toSeconds()) }).getEpochDay().calculateYearDay();
    const month = day.calculateMonthDay();
    const largest = outcome.watch.largest(false);
    const largest_test = outcome.watch.largest(true);
    return .{
        .commit = commit,
        .date = try std.fmt.allocPrint(arena, "{d}-{d:0>2}-{d:0>2}", .{ day.year, month.month.numeric(), month.day_index + 1 }),
        .system = system_name,
        .build = build,
        .jobs = jobsOf(argv),
        .seconds = outcome.seconds,
        .instructions = instructions,
        .cycles = cycles,
        .memory = outcome.watch.memory,
        .largest = if (largest) |p| p.name else "",
        .largest_memory = if (largest) |p| p.peak else 0,
        .tests_memory = outcome.watch.tests_memory,
        .largest_test = if (largest_test) |p| p.name else "",
        .largest_test_memory = if (largest_test) |p| p.peak else 0,
        .seen = @round(1000 * shareSeen(outcome.watch.buildNs(), outcome.buildNs())) / 1000,
    };
}

/// The command's `-j<n>`; 0 when it has none.
fn jobsOf(argv: []const []const u8) u32 {
    for (argv) |a| {
        if (std.mem.eql(u8, a, "--")) break;
        if (std.mem.startsWith(u8, a, "-j")) return std.fmt.parseInt(u32, a[2..], 10) catch continue;
    }
    return 0;
}

fn usageError(comptime text: []const u8, args: anytype) noreturn {
    std.debug.print("build_cost: " ++ text ++ "\nusage: build_cost [--limit=<bytes>] [--build=<name>] [--commit=<sha>] [--history=<file>] [--against=<file>] -- <command> <argument>...\n", args);
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;

    var limit: u64 = default_limit;
    var build: []const u8 = "";
    var commit: []const u8 = "";
    var history_path: ?[]const u8 = null;
    var against_path: ?[]const u8 = null;
    var argv: std.ArrayList([]const u8) = .empty;
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--")) {
            while (args.next()) |rest| try argv.append(arena, rest);
        } else if (valueOf(a, "--limit=")) |v| {
            limit = std.fmt.parseInt(u64, v, 10) catch usageError("--limit={s} is no number of bytes", .{v});
        } else if (valueOf(a, "--build=")) |v| {
            build = v;
        } else if (valueOf(a, "--commit=")) |v| {
            commit = v;
        } else if (valueOf(a, "--history=")) |v| {
            history_path = v;
        } else if (valueOf(a, "--against=")) |v| {
            against_path = v;
        } else usageError("what is {s}?", .{a});
    }
    if (argv.items.len == 0) usageError("no command", .{});
    if (build.len == 0 and (history_path != null or against_path != null)) usageError("a record needs --build=<name>", .{});

    const outcome = try measure(arena, io, argv.items);
    const record = try recordOf(arena, &outcome, argv.items, build, commit, io);
    try report(arena, &outcome, record);
    if (compiled(outcome.buildNs()) and record.seen < least_seen) std.debug.print("build_cost: NOT ALL SEEN: the build may have held more than this\n", .{});
    switch (outcome.term) {
        .exited => |code| if (code != 0) std.process.exit(code),
        else => std.process.exit(1),
    }

    const before = if (against_path) |path| lastOf(arena, Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    }, record) else null;
    const reasons = try faults(arena, record, limit, before);
    for (reasons) |reason| std.debug.print("build_cost: FAIL: {s}\n", .{reason});
    // One over its limit is kept too: the history says when.
    if (history_path) |path| if (compiled(outcome.buildNs())) try addLine(arena, io, path, record);
    if (reasons.len > 0) std.process.exit(1);
}

fn valueOf(argument: []const u8, flag: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, argument, flag)) argument[flag.len..] else null;
}

fn report(arena: Allocator, outcome: *const Outcome, record: Record) !void {
    var text: std.Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    try w.print("build_cost: {s}{s}{d:.2} GB held at once by all processes but tests; {d:.1} billion instructions, {d:.1} billion cycles; {d} s; {d} processes, {d:.1} % of the CPU time seen of all but tests\n", .{
        record.build,
        if (record.build.len > 0) ": " else "",
        gigabytes(record.memory),
        @as(f64, @floatFromInt(record.instructions)) / 1e9,
        @as(f64, @floatFromInt(record.cycles)) / 1e9,
        record.seconds,
        outcome.watch.processes.items.len,
        100 * record.seen,
    });
    const watch = &outcome.watch;
    try w.writeAll("  at that moment:");
    try writeParts(w, watch.at_peak.items);
    try w.print("\n  the largest process: {s}, {d:.2} GB\n", .{ record.largest, gigabytes(record.largest_memory) });
    if (watch.tests_memory > 0) {
        try w.print("  tests that ran beside it, for which the limit is not: {d} s of CPU time, {d:.2} GB at that moment, {d:.2} GB at their most:", .{ watch.testsNs() / std.time.ns_per_s, gigabytes(watch.beside), gigabytes(watch.tests_memory) });
        try writeParts(w, watch.tests_at_peak.items);
        try w.print("\n  the largest of them: {s}, {d:.2} GB\n", .{ record.largest_test, gigabytes(record.largest_test_memory) });
    }
    std.debug.print("{s}", .{text.written()});
}

/// The five largest.
fn writeParts(w: *std.Io.Writer, parts: []const Watch.Part) !void {
    for (parts[0..@min(5, parts.len)], 0..) |part, i| try w.print("{s} {s} {d:.2}", .{ if (i > 0) "," else "", part.name, gigabytes(part.memory) });
}

/// The record at the end of the history file, which is made if there is none.
fn addLine(arena: Allocator, io: Io, path: []const u8, record: Record) !void {
    const old = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var text: std.Io.Writer.Allocating = .init(arena);
    try text.writer.writeAll(old);
    if (old.len > 0 and old[old.len - 1] != '\n') try text.writer.writeByte('\n');
    try std.json.Stringify.value(record, .{}, &text.writer);
    try text.writer.writeByte('\n');
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text.written() });
}

const testing = std.testing;
const fixture = @import("build_cost_fixture");

test "describe: a compile by its program's name, from the command line or its argument file; a suite in a source file by the file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const response =
        \\"-cflags" "--" "/home/x/crane/a.c" "--dep" "dom" "-Mroot=/home/x/crane/tools/crane.zig" "--name" "crane" "--listen=-"
    ;
    try testing.expectEqualStrings("zig build-exe crane", try describe(arena, &.{ "/opt/zig-0.17.1/bin/zig", "build-exe", "@/home/x/cache/args/fe8a" }, response));
    try testing.expectEqualStrings("zig test src/dom/root.zig", try describe(arena, &.{ "zig", "test", "-Mroot=/home/x/crane/src/dom/root.zig", "--name", "test" }, null));
    // The compiler with a test program is not that program, which runs under its own name.
    try testing.expectEqualStrings("zig test tests", try describe(arena, &.{ "zig", "test", "--name", "tests" }, null));
    try testing.expectEqualStrings("tests", try describe(arena, &.{ "/home/x/cache/o/12/tests", "--listen=-" }, null));
    try testing.expectEqualStrings("zig build-exe snapshot_generator", try describe(arena, &.{ "zig", "build-exe", "--name", "snapshot_generator" }, null));
    try testing.expectEqualStrings("zig build-obj crane-2.o", try describe(arena, &.{ "zig", "build-obj", "/home/x/cache/o/12/part1.bc", "-femit-bin=/home/x/cache/o/13/crane-2.o", "-fstrip" }, null));
    try testing.expectEqualStrings("ld.lld crane", try describe(arena, &.{ "zig", "ld.lld", "-O3", "-o", "/home/x/cache/o/12/crane" }, null));
    try testing.expectEqualStrings("clang sqlite3.c", try describe(arena, &.{ "zig", "clang", "-c", "/home/x/sqlite3.c", "-o", "x.o" }, null));
    try testing.expectEqualStrings("zig ar", try describe(arena, &.{ "/opt/zig", "ar", "x" }, null));
    try testing.expectEqualStrings("maker", try describe(arena, &.{ "/home/x/.cache/zig/o/1/maker", "build", "test" }, null));
}

test "faults: the limit is reached at the limit; growth is held against the last record of the same build, system and jobs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const history =
        \\{"commit":"aaa","system":"x86_64-linux","build":"check-tests","jobs":2,"memory":9000000000}
        \\{"commit":"bbb","system":"x86_64-linux","build":"check-tests","jobs":2,"memory":10000000000,"a_field_of_later":1}
        \\{"commit":"ccc","system":"x86_64-linux","build":"check-tests","jobs":4,"memory":20000000000}
        \\{"commit":"ddd","system":"aarch64-linux","build":"check-tests","jobs":2,"memory":20000000000}
        \\not a record
        \\{"commit":"eee","system":"x86_64-linux","build":"crane","jobs":2,"memory":20000000000}
        \\
    ;
    var record: Record = .{ .system = "x86_64-linux", .build = "check-tests", .jobs = 2, .memory = 11_000_000_000 };
    const before = lastOf(arena, history, record).?;
    try testing.expectEqualStrings("bbb", before.commit);
    try testing.expectEqual(@as(usize, 0), (try faults(arena, record, default_limit, before)).len);
    record.memory += 1;
    try testing.expectEqual(@as(usize, 1), (try faults(arena, record, default_limit, before)).len);
    try testing.expect(std.mem.indexOf(u8, (try faults(arena, record, default_limit, before))[0], "bbb") != null);
    record.memory = default_limit - 1;
    try testing.expectEqual(@as(usize, 0), (try faults(arena, record, default_limit, null)).len);
    record.memory = default_limit;
    try testing.expectEqual(@as(usize, 1), (try faults(arena, record, default_limit, null)).len);
    try testing.expectEqual(@as(usize, 0), (try faults(arena, record, 0, null)).len);
    record.build = "another";
    try testing.expectEqual(@as(?Record, null), lastOf(arena, history, record));
}

test "a run fails for what was seen of it, and not for what was not seen; its record says how much that was (GitHub #2325)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var record: Record = .{ .system = "x86_64-linux", .build = "test", .jobs = 2, .memory = 6_000_000_000, .seen = 0.89 };
    try testing.expectEqual(@as(usize, 0), (try faults(arena, record, default_limit, null)).len);
    // It held at least that.
    record.memory = default_limit;
    try testing.expectEqual(@as(usize, 1), (try faults(arena, record, default_limit, null)).len);
    // Nothing is held against a figure that may be too small.
    const history =
        \\{"commit":"aaa","system":"x86_64-linux","build":"test","jobs":2,"memory":6000000000}
        \\{"commit":"bbb","system":"x86_64-linux","build":"test","jobs":2,"memory":7000000000,"seen":0.93}
        \\{"commit":"ccc","system":"x86_64-linux","build":"test","jobs":2,"memory":2000000000,"seen":0.89}
        \\
    ;
    try testing.expectEqualStrings("bbb", lastOf(arena, history, record).?.commit);
}

test "what the tests took is the system's own count, with those that began and ended between two looks (GitHub #2325)" {
    if (!proc.supported) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const launcher = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/test_launcher", .{&tmp.sub_path});
    try Io.Dir.cwd().copyFile(fixture.path, Io.Dir.cwd(), launcher, testing.io, .{});
    const burnt_ms = 300;
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ launcher, "after", std.fmt.comptimePrint("{d}", .{burnt_ms}) }, .stdin = .pipe, .stdout = .pipe });
    var watch: Watch = .{ .arena = arena, .io = testing.io, .root = child.id.? };
    var said: [1]u8 = undefined;
    const got = child.stdout.?.readStreaming(testing.io, &.{&said}) catch 0;
    // The one that took the time has ended, and the launcher has waited for it. No look saw it.
    const looked = watch.look();
    child.stdin.?.close(testing.io);
    child.stdin = null;
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(testing.io));
    try testing.expectEqual(@as(usize, 1), got);
    try looked;
    try testing.expectEqual(@as(usize, 1), watch.processes.items.len);
    // Some systems count in hundredths of a second, user and system time apart.
    try testing.expect(watch.testsNs() >= (burnt_ms - 20) * std.time.ns_per_ms);
    // Later looks count nothing twice.
    const first = watch.testsNs();
    try watch.look();
    try testing.expectEqual(first, watch.testsNs());
}

test "a process that has ended keeps the name that it had" {
    if (!proc.supported) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ fixture.path, "hold", "4096" }, .stdin = .pipe, .stdout = .pipe });
    var watch: Watch = .{ .arena = arena_state.allocator(), .io = testing.io, .root = child.id.? };
    var said: [1]u8 = undefined;
    const got = child.stdout.?.readStreaming(testing.io, &.{&said}) catch 0;
    const looked = watch.look();
    child.stdin.?.close(testing.io);
    child.stdin = null;
    // Its output is closed once its memory is given back, and nobody has waited for it yet.
    const ended = child.stdout.?.readStreaming(testing.io, &.{&said});
    const looked_again = watch.look();
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(testing.io));
    try testing.expectEqual(@as(usize, 1), got);
    try testing.expectError(error.EndOfStream, ended);
    try looked;
    try looked_again;
    try testing.expectEqual(@as(usize, 1), watch.processes.items.len);
    try testing.expectEqualStrings("build_cost_fixture", watch.processes.items[0].name);
}

test "shareSeen: a build of seconds may miss one of them, a longer one a tenth" {
    const s = std.time.ns_per_s;
    try testing.expectEqual(@as(f64, 1), shareSeen(0, s / 2));
    try testing.expectEqual(@as(f64, 1), shareSeen(60 * s, 60 * s + s / 2));
    try testing.expectEqual(@as(f64, 0.5), shareSeen(30 * s, 60 * s));
    try testing.expect(shareSeen(89 * s, 100 * s) < least_seen);
    try testing.expect(shareSeen(91 * s, 100 * s) > least_seen);
    // The processes were seen at work after the last of them was waited for.
    try testing.expectEqual(@as(f64, 1), shareSeen(61 * s, 60 * s));
}

test "a run that finds nearly everything made has no record, and one of a minute's work has" {
    const s = std.time.ns_per_s;
    // A release of which everything was in the cache: `zig build` and the smoke, a dozen processes shorter than a look.
    try testing.expect(!compiled(4 * s));
    try testing.expect(compiled(60 * s));
}

test "a history file: a record goes to its end and is read back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/history.jsonl", .{&tmp.sub_path});
    const first: Record = .{ .commit = "a1", .date = "2026-12-26", .system = system_name, .build = "crane", .jobs = 2, .memory = 5_500_000_000, .instructions = 3_008_000_000_000, .largest = "build-exe crane", .largest_memory = 5_400_000_000 };
    var second = first;
    second.commit = "b2";
    try addLine(arena, testing.io, path, first);
    try addLine(arena, testing.io, path, second);
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 20));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, text, "\n"));
    const last = lastOf(arena, text, first).?;
    try testing.expectEqualStrings("b2", last.commit);
    try testing.expectEqual(first.instructions, last.instructions);
    try testing.expectEqualStrings("build-exe crane", last.largest);
}

test "a build's processes: the memory of two grandchildren at one moment is one figure, and no process is missed" {
    if (!proc.supported) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const each = 64 << 20;
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ fixture.path, "parent", "2", std.fmt.comptimePrint("{d}", .{each}) }, .stdin = .pipe, .stdout = .pipe });
    var watch: Watch = .{ .arena = arena_state.allocator(), .io = testing.io, .root = child.id.? };
    // It says so when both hold their memory, and they hold it until its input ends.
    var said: [1]u8 = undefined;
    const got = child.stdout.?.readStreaming(testing.io, &.{&said}) catch 0;
    const looked = watch.look();
    child.stdin.?.close(testing.io);
    child.stdin = null;
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(testing.io));
    try testing.expectEqual(@as(usize, 1), got);
    try looked;
    try testing.expectEqual(@as(usize, 3), watch.processes.items.len);
    try testing.expect(watch.memory >= 2 * each and watch.memory < 3 * each);
    const largest = watch.largest(false).?;
    try testing.expect(largest.peak >= each and largest.peak < 2 * each);
    try testing.expectEqualStrings("build_cost_fixture", largest.name);
    // Later looks that find less leave the figure as it is.
    const most = watch.memory;
    try watch.look();
    try testing.expectEqual(most, watch.memory);
}

test "what the test launcher starts is not the build's: the limit is for the compiler, the linker and the C files (GitHub #2160)" {
    if (!proc.supported) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The same program under the launcher's name.
    const launcher = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/test_launcher", .{&tmp.sub_path});
    try Io.Dir.cwd().copyFile(fixture.path, Io.Dir.cwd(), launcher, testing.io, .{});
    const each = 64 << 20;
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ fixture.path, "beside", std.fmt.comptimePrint("{d}", .{each}), launcher }, .stdin = .pipe, .stdout = .pipe });
    var watch: Watch = .{ .arena = arena, .io = testing.io, .root = child.id.? };
    var said: [1]u8 = undefined;
    const got = child.stdout.?.readStreaming(testing.io, &.{&said}) catch 0;
    const looked = watch.look();
    child.stdin.?.close(testing.io);
    child.stdin = null;
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(testing.io));
    try testing.expectEqual(@as(usize, 1), got);
    try looked;
    // One of three holds its memory for the build, and two for the tests.
    try testing.expectEqual(@as(usize, 5), watch.processes.items.len);
    try testing.expect(watch.memory >= each and watch.memory < 2 * each);
    try testing.expect(watch.tests_memory >= 2 * each and watch.tests_memory < 3 * each);
    try testing.expectEqual(watch.tests_memory, watch.beside);
    try testing.expectEqualStrings("build_cost_fixture", watch.largest(false).?.name);
    try testing.expectEqualStrings(launcher_name, watch.largest(true).?.name);
    try testing.expect(watch.largest(true).?.peak < 2 * each);
}

test "the pages of a program's file count once for all of its processes, and what each has of its own every time" {
    try testing.expectEqual(@as(u64, 0), heldByTests(&.{}));
    const tests = [_]Test{
        .{ .program = "tests", .own = 100, .file = 50 },
        .{ .program = "tests-dom", .own = 10, .file = 7 },
        .{ .program = "tests", .own = 200, .file = 60 },
        .{ .program = "tests", .own = 1, .file = 40 },
        .{ .program = "tests-dom", .own = 5, .file = 0 },
    };
    try testing.expectEqual(@as(u64, 100 + 200 + 1 + 60 + 10 + 5 + 7), heldByTests(&tests));
    try testing.expectEqual(@as(u64, 150), heldByTests(tests[0..1]));
}

test "of a process its name is kept, and not its arguments" {
    if (!proc.supported) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ fixture.path, "parent", "2", "4096" }, .stdin = .pipe, .stdout = .pipe });
    var watch: Watch = .{ .arena = arena_state.allocator(), .io = testing.io, .root = child.id.? };
    var said: [1]u8 = undefined;
    _ = child.stdout.?.readStreaming(testing.io, &.{&said}) catch 0;
    // A run of every suite has twenty thousand processes, and each is asked for its name again and again.
    const looked = for (0..2 * Watch.names_until) |_| watch.look() catch |err| break err else {};
    child.stdin.?.close(testing.io);
    child.stdin = null;
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(testing.io));
    try looked;
    try testing.expectEqual(@as(usize, 3), watch.processes.items.len);
    try testing.expect(arena_state.queryCapacity() < 16 << 10);
}

test "a build that ends with a fault keeps its own exit status" {
    if (!proc.supported) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const outcome = try measure(arena_state.allocator(), testing.io, &.{ fixture.path, "exit", "3" });
    try testing.expectEqual(std.process.Child.Term{ .exited = 3 }, outcome.term);
}
