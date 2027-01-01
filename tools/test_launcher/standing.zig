//! What a test does that has reached its limit (GitHub #2515). "timed out after 300 s" says nothing of why, and the process is then killed:
//! a test that had no processor to run on, one in a loop without end and one that waits for a thread that will never answer all ended with
//! the same line, and the next step was to load a machine and hope. So before the kill the launcher looks at the process for one second more
//! and asks a debugger for its threads' stacks:
//!
//!   launcher: one second more: it waits: 0.00 s of processor, 0.000 billion instructions (4.713 billion since the test began)
//!   launcher: the machine: load 41.20 38.77 30.10 52/2301 9917 on 20 processors
//!   launcher: thread 4711 tests-v8: waits, 0.00 s of processor
//!   launcher: stacks (gdb):
//!   Thread 1 (Thread 0xffff... (LWP 4711) "tests-v8"): ...
//!
//! Test executables have no symbol table on some targets (-Dstrip-tests), and a frame of theirs is then an address; the same test built with
//! -Dstrip-tests=false has the names. What cannot be had - no debugger on the machine, one that may not look - is said and fails nothing.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const instructions = @import("instructions.zig");
const Spawner = @import("spawn.zig").Spawner;
const counters = @import("perf_counters");
const testing = std.testing;

/// How often the process is looked at in its second more, and how long after the one before.
const looks = 20;
const between = std.time.ns_per_s / looks;
/// What is kept of the debugger's words: a test process has some ten threads, and V8's helpers stand alike.
const most_stacks = 48 << 10;
const debugger_limit: Io.Duration = .fromSeconds(30);

pub const Kind = enum {
    /// It computes: a loop without end, or work that is too much for the limit.
    burns,
    /// It would compute, and the machine gives it next to nothing.
    starves,
    /// No thread of it has anything to do: it waits for what does not come.
    waits,

    /// Of a process that took `cpu_ns` in `wall_ns`, and had a thread that could run in `ready` of `looked` looks.
    pub fn of(cpu_ns: u64, wall_ns: u64, ready: u32, looked: u32) Kind {
        if (cpu_ns >= wall_ns / 2) return .burns;
        return if (ready * 2 > looked) .starves else .waits;
    }
};

const Thread = struct {
    id: u32,
    name: [16]u8 = @splat(0),
    name_len: u8 = 0,
    ticks_before: u64,
    ticks: u64,
    ready: u32 = 0,
};

/// Writes what the process `pid` does now. `retired` is its counter and `before` what that said when the test began, where something counts.
pub fn write(w: *Io.Writer, gpa: Allocator, io: Io, spawner: *Spawner, pid: std.posix.pid_t, retired: ?instructions.Counter, before: ?u64) !void {
    const began = Io.Clock.Timestamp.now(io, .awake);
    const cpu_before = cpuOf(io, pid);
    const count_before = if (retired) |counter| counter.read(.start) else null;
    var threads: std.ArrayList(Thread) = .empty;
    defer threads.deinit(gpa);
    var ready: u32 = 0;
    for (0..looks) |_| {
        if (try anyReady(gpa, io, pid, &threads)) ready += 1;
        try Io.sleep(io, .fromNanoseconds(between), .awake);
    }
    const cpu = cpuOf(io, pid) -| cpu_before;
    const wall: u64 = @intCast(@max(began.durationTo(.now(io, .awake)).raw.nanoseconds, 1));

    try w.print("launcher: one second more: it {t}: {d:.2} s of processor", .{ Kind.of(cpu, wall, ready, looks), seconds(cpu) });
    if (count_before) |was| if (retired.?.read(.start)) |now| {
        try w.print(", {d:.3} billion instructions", .{billions(now -| was)});
        if (before) |first| try w.print(" ({d:.3} billion since the test began)", .{billions(now -| first)});
    };
    try w.writeAll("\n");
    try writeMachine(w, io);
    for (threads.items) |*t| try w.print("launcher: thread {d} {s}: {s}, {d:.2} s of processor\n", .{
        t.id, t.name[0..t.name_len], if (t.ready * 2 > looks) "runs or could" else "waits", seconds((t.ticks - t.ticks_before) * ns_per_tick),
    });
    try writeStacks(w, gpa, io, spawner, pid);
}

fn seconds(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

fn billions(count: u64) f64 {
    return @as(f64, @floatFromInt(count)) / 1e9;
}

/// What the process has taken, its ended threads too.
fn cpuOf(io: Io, pid: std.posix.pid_t) u64 {
    switch (builtin.os.tag) {
        // (perf_bench's reader needs libc there, which the launcher has not.)
        .linux => {
            var path_buf: [64]u8 = undefined;
            var buffer: [1024]u8 = undefined;
            const text = readOfSystem(io, .cwd(), std.fmt.bufPrint(&path_buf, "/proc/{d}/stat", .{pid}) catch unreachable, &buffer);
            return (parseStat(text) orelse return 0).ticks * ns_per_tick;
        },
        .macos => return (counters.proc.usageOf(pid) orelse return 0).cpu_ns,
        else => return 0,
    }
}

/// Linux's USER_HZ, in which /proc speaks: 100 on every architecture that Crane has.
const ns_per_tick = std.time.ns_per_s / 100;

/// Whether a thread of the process runs or could. On Linux every thread is added to `threads`, or its figures brought up to date.
fn anyReady(gpa: Allocator, io: Io, pid: std.posix.pid_t, threads: *std.ArrayList(Thread)) !bool {
    switch (builtin.os.tag) {
        .linux => {
            var any = false;
            var path_buf: [64]u8 = undefined;
            var dir = Io.Dir.cwd().openDir(io, try std.fmt.bufPrint(&path_buf, "/proc/{d}/task", .{pid}), .{ .iterate = true }) catch return false;
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch null) |entry| {
                const id = std.fmt.parseUnsigned(u32, entry.name, 10) catch continue;
                var stat_path_buf: [64]u8 = undefined;
                var buffer: [1024]u8 = undefined;
                const stat = parseStat(readOfSystem(io, dir, try std.fmt.bufPrint(&stat_path_buf, "{d}/stat", .{id}), &buffer)) orelse continue;
                const t = for (threads.items) |*t| {
                    if (t.id == id) break t;
                } else added: {
                    try threads.append(gpa, .{ .id = id, .ticks_before = stat.ticks, .ticks = stat.ticks });
                    break :added &threads.items[threads.items.len - 1];
                };
                t.ticks = stat.ticks;
                t.name_len = @intCast(@min(stat.name.len, t.name.len));
                @memcpy(t.name[0..t.name_len], stat.name[0..t.name_len]);
                if (stat.ready) {
                    t.ready += 1;
                    any = true;
                }
            }
            return any;
        },
        .macos => return instructions.Counter.open(pid).?.runningThreads() > 0,
        else => return false,
    }
}

const Stat = struct { name: []const u8, ready: bool, ticks: u64 };

/// A process's line or a thread's in /proc (proc_pid_stat(5)): "4711 (a name) R 1 ...", utime and stime its fields 14 and 15. The name may hold anything.
fn parseStat(text: []const u8) ?Stat {
    const open = std.mem.findScalar(u8, text, '(') orelse return null;
    const shut = std.mem.findScalarLast(u8, text, ')') orelse return null;
    if (shut < open) return null;
    var fields = std.mem.tokenizeScalar(u8, text[shut + 1 ..], ' ');
    const state = fields.next() orelse return null;
    // Fields 4 to 13.
    for (0..10) |_| _ = fields.next() orelse return null;
    const user = std.fmt.parseUnsigned(u64, fields.next() orelse return null, 10) catch return null;
    const system = std.fmt.parseUnsigned(u64, fields.next() orelse return null, 10) catch return null;
    // D is a wait too, but for the disk or for memory, which a machine with too much to do gives late.
    return .{ .name = text[open + 1 .. shut], .ready = state[0] == 'R' or state[0] == 'D', .ticks = user + system };
}

/// What a file of /proc says now, as much as goes into `buffer`; nothing if it is not there. (Their size is 0: `readFileAlloc` reads nothing.)
fn readOfSystem(io: Io, dir: Io.Dir, path: []const u8, buffer: []u8) []const u8 {
    const file = dir.openFile(io, path, .{}) catch return "";
    defer file.close(io);
    var reader = file.readerStreaming(io, &.{});
    return buffer[0 .. reader.interface.readSliceShort(buffer) catch return ""];
}

/// How busy the machine is.
fn writeMachine(w: *Io.Writer, io: Io) !void {
    const processors = std.Thread.getCpuCount() catch 0;
    switch (builtin.os.tag) {
        .linux => {
            var buffer: [512]u8 = undefined;
            const load = readOfSystem(io, .cwd(), "/proc/loadavg", &buffer);
            try w.print("launcher: the machine: load {s} on {d} processors\n", .{ std.mem.trim(u8, load, "\n"), processors });
            inline for (.{ "cpu", "io", "memory" }) |what| {
                // (A kernel without them has no such file.)
                const pressure = readOfSystem(io, .cwd(), "/proc/pressure/" ++ what, &buffer);
                if (pressure.len == 0) return;
                try w.print("launcher: the machine: waited for " ++ what ++ ": {s}\n", .{pressure[0 .. std.mem.findScalar(u8, pressure, '\n') orelse pressure.len]});
            }
        },
        .macos => {
            var load: [3]f64 = undefined;
            if (getloadavg(&load, load.len) != load.len) return;
            try w.print("launcher: the machine: load {d:.2} {d:.2} {d:.2} on {d} processors\n", .{ load[0], load[1], load[2], processors });
        },
        else => {},
    }
}

extern "c" fn getloadavg(loads: [*]f64, count: c_int) c_int;

/// Every thread's stack, from the first debugger that the machine has. (On Linux it may look only because the test runner lets it:
/// tests/test_runner/runner.zig `letTheLauncherLook`.)
fn writeStacks(w: *Io.Writer, gpa: Allocator, io: Io, spawner: *Spawner, pid: std.posix.pid_t) !void {
    var pid_buf: [16]u8 = undefined;
    const target = try std.fmt.bufPrint(&pid_buf, "{d}", .{pid});
    const Debugger = struct { name: []const u8, argv: []const []const u8 };
    const debuggers: []const Debugger = switch (builtin.os.tag) {
        .linux => &.{
            .{ .name = "gdb", .argv = &.{ "gdb", "-nx", "-batch", "-iex", "set debuginfod enabled off", "-ex", "thread apply all backtrace 30", "-p", target } },
            .{ .name = "lldb", .argv = &.{ "lldb", "--no-lldbinit", "--batch", "-p", target, "-o", "thread backtrace all -c 30" } },
        },
        .macos => &.{.{ .name = "sample", .argv = &.{ "/usr/bin/sample", target, "1", "-mayDie" } }},
        else => &.{},
    };
    for (debuggers) |debugger| {
        writeWordsOf(w, gpa, io, spawner, debugger.name, debugger.argv) catch |err| switch (err) {
            error.FileNotFound => continue,
            error.WriteFailed => return error.WriteFailed,
            else => try w.print("launcher: no stacks: {s}: {t}\n", .{ debugger.name, err }),
        };
        return;
    }
    try w.writeAll("launcher: no stacks: this machine has no debugger\n");
}

extern "c" fn setpriority(which: c_int, who: c_uint, priority: c_int) c_int;

/// The tests that run beside it come before it: nice 19.
fn giveWay(pid: std.posix.pid_t) void {
    const of_process = 0;
    switch (builtin.os.tag) {
        .linux => _ = std.os.linux.syscall3(.setpriority, of_process, @intCast(pid), 19),
        .macos => _ = setpriority(of_process, @intCast(pid), 19),
        else => {},
    }
}

/// What the program `argv` prints, as much of it as is kept and comes before `debugger_limit`. It is ended then.
fn writeWordsOf(w: *Io.Writer, gpa: Allocator, io: Io, spawner: *Spawner, name: []const u8, argv: []const []const u8) !void {
    var child = try spawner.spawn(.{ .argv = argv, .stdin = .ignore, .stdout = .pipe, .stderr = .pipe });
    defer child.kill(io);
    giveWay(child.id.?);
    var streams: Io.File.MultiReader.Buffer(2) = undefined;
    var mr: Io.File.MultiReader = undefined;
    mr.init(gpa, io, streams.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer mr.deinit();
    const limit = Io.Clock.Timestamp.now(io, .awake).addDuration(.{ .clock = .awake, .raw = debugger_limit });
    var ending: []const u8 = "";
    while (mr.reader(0).buffered().len < most_stacks) {
        mr.fill(64, .{ .deadline = limit }) catch |err| {
            if (err != error.EndOfStream) ending = @errorName(err);
            break;
        };
    } else ending = "and more";
    // (`sample` ends with a list of everything that is loaded.)
    const said = if (std.mem.cut(u8, mr.reader(0).buffered(), "\nBinary Images:")) |parts| parts[0] else mr.reader(0).buffered();
    try w.print("launcher: stacks ({s}):\n{s}\n", .{ name, said[0..@min(said.len, most_stacks)] });
    if (ending.len > 0) try w.print("(... {s})\n", .{ending});
    // Why it could not look: with that there is little else.
    const why = mr.reader(1).buffered();
    if (said.len < 512) try w.print("{s}\n", .{why[0..@min(why.len, most_stacks)]});
}

test "a process burns that computes, starves that could and is not let, and waits that has nothing to do" {
    const second = std.time.ns_per_s;
    try testing.expectEqual(Kind.burns, Kind.of(second, second, 20, 20));
    // Its threads are seen between two turns of the loop.
    try testing.expectEqual(Kind.burns, Kind.of(second / 2, second, 3, 20));
    try testing.expectEqual(Kind.starves, Kind.of(second / 50, second, 20, 20));
    try testing.expectEqual(Kind.waits, Kind.of(0, second, 0, 20));
    // A timer that looks now and then whether it has come.
    try testing.expectEqual(Kind.waits, Kind.of(second / 50, second, 2, 20));
}

test "a thread's line of /proc is read, whatever its name holds" {
    const stat = parseStat("4711 (V8 (a) R 1) S 1 4711 4711 0 -1 4194304 100 0 0 0 250 50 0 0 20 0 9 0 12345 1 1\n").?;
    try testing.expectEqualStrings("V8 (a) R 1", stat.name);
    try testing.expect(!stat.ready);
    try testing.expectEqual(@as(u64, 300), stat.ticks);
    try testing.expect(parseStat("1 (a) R 1 1 1 0 -1 0 0 0 0 0 7 0 0").?.ready);
    try testing.expectEqual(@as(?Stat, null), parseStat("1 (a) R 1"));
    try testing.expectEqual(@as(?Stat, null), parseStat(""));
}
