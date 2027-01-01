//! The instructions that each test takes (GitHub #2043). A test's seconds say as much of the host's other work as of the test; what it
//! retires is the same on a busy host, so it is what says which test is worth making smaller.
//!
//! The launcher counts from outside: it opens a counter on the child process when it starts it, and reads it when a test starts and when it
//! has ended. What the process does before its first test is in no test's count, and what a test makes for the ones after it - V8 comes up
//! in the first that needs it - is in its own. It counts every thread of the process, V8's helpers' among them, and so what a thread does
//! for an earlier test while a later one runs is the later one's. On Linux that is the work in user mode (`instructions:u`, what
//! perf_event_paranoid 2 lets a user count); macOS counts the kernel's work for the process too. So a figure is compared with those of the
//! same system.
//!
//! Where nothing can count - a virtual machine, or a kernel that does not let this user - a test has no figure. It never gets a time instead.
//! The readers are perf_bench's own (tools/perf_bench/counters.zig).
const std = @import("std");
const builtin = @import("builtin");
const counters = @import("perf_counters");
const sched = @import("scheduler.zig");
const testing = std.testing;

/// When a count is read: as a test starts, or when it has just ended.
pub const When = enum { start, end };

pub const Counter = switch (builtin.os.tag) {
    .linux => struct {
        of: counters.perf_event.Counter,

        /// Of the process `pid`, which has one thread so far: the ones that it starts inherit the counter. Not pinned: a test may count too, and
        /// the processor has six registers for all of them (GitHub #2212). With them all taken the figure is an estimate.
        pub fn open(pid: std.posix.pid_t) ?Counter {
            const counter: Counter = .{ .of = counters.perf_event.Counter.openShared(.instructions, pid, true) catch return null };
            if (counter.read(.start) != null) return counter;
            counter.close();
            return null;
        }

        /// What the process has retired since it was opened.
        pub fn read(self: Counter, _: When) ?u64 {
            return (self.of.read() orelse return null).estimate();
        }

        pub fn close(self: Counter) void {
            self.of.close();
        }
    },
    .macos => struct {
        pid: i32,

        /// XNU's bsd/sys/proc_info.h, struct proc_taskinfo.
        const TaskInfo = extern struct { sizes_and_times: [6]u64, counts: [10]i32, running_threads: i32, priority: i32 };
        const PROC_PIDTASKINFO = 4;
        extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

        pub fn open(pid: std.posix.pid_t) ?Counter {
            return .{ .pid = pid };
        }

        /// (0 in a virtual machine.) What a thread does is counted when it leaves its core, and the one that has just ended a test is about
        /// to wait for the next one. Read before that, the middle test of tests/css took under 50,000 instructions in one run and a
        /// million in the next.
        pub fn read(self: Counter, when: When) ?u64 {
            if (when == .end) for (0..100) |_| {
                if (self.runningThreads() == 0) break;
                std.Thread.yield() catch break;
            };
            const usage = counters.proc.usageOf(self.pid) orelse return null;
            return if (usage.instructions == 0) null else usage.instructions;
        }

        /// How many of its threads run or could. 0 where nobody can say.
        pub fn runningThreads(self: Counter) u31 {
            var info: TaskInfo = undefined;
            if (proc_pidinfo(self.pid, PROC_PIDTASKINFO, 0, &info, @sizeOf(TaskInfo)) != @sizeOf(TaskInfo)) return 0;
            return @intCast(@max(info.running_threads, 0));
        }

        pub fn close(_: Counter) void {}
    },
    else => struct {
        pub fn open(_: anytype) ?Counter {
            return null;
        }

        pub fn read(_: Counter, _: When) ?u64 {
            return null;
        }

        pub fn close(_: Counter) void {}
    },
};

/// How many times the middle test's instructions make a test one that a run names.
const factor = 10;
/// How many of them it names.
const most_named = 5;
/// In fewer tests than these there is no middle to speak of.
const fewest = 20;
/// A test with fewer is not worth a look, however small the others are: a quarter of a second.
const least = 1_000_000_000;

/// Which tests took over ten times the instructions of their directory's middle one: how many, what share of all they are, and the five
/// largest, so that the next one is seen the day it comes. It fails nothing: some questions are that large. Every test's own figure is in
/// the results file. Nothing is said of a directory whose largest test takes less than a billion.
///
///   costly: 812 of 4911 tests take over 10 times the middle one's 0.028 billion instructions, 78 % of all
///   costly: 1005.3 billion: perf1_garbage_weight_test.test.3,000 delete-joins ...
pub fn writeCostly(w: *std.Io.Writer, gpa: std.mem.Allocator, names: []const []const u8, records: []const sched.TestRecord) !void {
    var ran: std.ArrayList(u32) = .empty;
    defer ran.deinit(gpa);
    var all: u64 = 0;
    for (records, 0..) |*rec, t| {
        all += rec.instructions orelse continue;
        try ran.append(gpa, @intCast(t));
    }
    if (ran.items.len < fewest) return;
    std.mem.sort(u32, ran.items, records, struct {
        fn more(of: []const sched.TestRecord, a: u32, b: u32) bool {
            return of[a].instructions.? > of[b].instructions.?;
        }
    }.more);
    const middle = records[ran.items[ran.items.len / 2]].instructions.?;
    var costly: usize = 0;
    var theirs: u64 = 0;
    for (ran.items) |t| {
        const count = records[t].instructions.?;
        if (count <= middle *| factor) break;
        costly += 1;
        theirs += count;
    }
    if (costly == 0 or records[ran.items[0]].instructions.? < least) return;
    try w.print("  costly: {d} of {d} tests take over {d} times the middle one's {d:.3} billion instructions, {d:.0} % of all\n", .{
        costly, ran.items.len, factor, billions(middle), 100 * billions(theirs) / billions(all),
    });
    for (ran.items[0..@min(costly, most_named)]) |t| {
        const count = records[t].instructions.?;
        if (count >= least) try w.print("  costly: {d:.1} billion: {s}\n", .{ billions(count), names[t] });
    }
}

fn billions(count: u64) f64 {
    return @as(f64, @floatFromInt(count)) / 1e9;
}

test "the tests over ten times the middle one are counted, and the five largest are named, the largest first" {
    var records: [40]sched.TestRecord = undefined;
    var names: [40][]const u8 = @splat("a.test.small");
    for (&records, 0..) |*rec, i| rec.* = .{ .instructions = 200_000_000 + 1000 * @as(u64, i) };
    // Seven that are over it, one that is not over but at it, and one that nothing counted: it is in no figure.
    for ([_]usize{ 3, 9, 14, 20, 26, 31, 38 }, [_]u64{ 3, 90, 4, 2, 5, 6, 7 }) |i, count| records[i].instructions = count * 1_000_000_000 + 500_000_000;
    records[5].instructions = null;
    names[9] = "b.test.the largest";
    names[38] = "b.test.the next";
    records[7].instructions = 10 * records[25].instructions.?;

    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try writeCostly(&aw.writer, testing.allocator, &names, &records);
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, aw.written(), "\n"), '\n');
    errdefer std.debug.print("{s}", .{aw.written()});
    try testing.expectEqualStrings("  costly: 7 of 39 tests take over 10 times the middle one's 0.200 billion instructions, 94 % of all", lines.next().?);
    try testing.expectEqualStrings("  costly: 90.5 billion: b.test.the largest", lines.next().?);
    try testing.expectEqualStrings("  costly: 7.5 billion: b.test.the next", lines.next().?);
    for ([_][]const u8{ "6.5", "5.5", "4.5" }) |count| try testing.expect(std.mem.indexOf(u8, lines.next().?, count) != null);
    try testing.expectEqual(@as(?[]const u8, null), lines.next());
}

test "nothing is said of tests that are alike, of a few, of small ones, or of those that nothing counted" {
    var records: [40]sched.TestRecord = undefined;
    const names: [40][]const u8 = @splat("a.test.it");
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    for (&records) |*rec| rec.* = .{ .instructions = 5_000_000 };
    try writeCostly(&aw.writer, testing.allocator, &names, &records);
    records[0].instructions = 5_000_000_000;
    try writeCostly(&aw.writer, testing.allocator, names[0 .. fewest - 1], records[0 .. fewest - 1]);
    for (&records) |*rec| rec.instructions = 1000;
    records[0].instructions = least - 1;
    try writeCostly(&aw.writer, testing.allocator, &names, &records);
    for (&records) |*rec| rec.instructions = null;
    try writeCostly(&aw.writer, testing.allocator, &names, &records);
    try testing.expectEqualStrings("", aw.written());
}
