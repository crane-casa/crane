//! `wpt_guard`: the second list of web tests, tests/wpt_guard.txt (GitHub #2390).
//!
//! tests/wpt_0_1_worklist.txt is what the results count, whole directories with what fails in them. Far more files of
//! the suite pass and stand in no directory of it, and nothing said when a change broke one. They are a guard:
//! a comparison runs them beside the worklist, and no published number has them.
//!
//!   wpt_guard --run=<dir> --run=<dir> --run=<dir> --commit=<sha> --date=<date>
//!             [--worklist=tests/wpt_0_1_worklist.txt] [--list=tests/wpt_guard.txt] [--wpt-root=tests/wpt] [--gone=<file>]
//!             [--left=tmp/wpt_guard_left.txt]
//!
//! A run is a directory with the runner's journal.jsonl. A file is in the list when all its pages ended in every run, and
//! either all its subtests passed in each, or as many in each: then a tab and that number stand behind it. (Until
//! January 2, 2027 only the whole ones were in it. 603 others passed 26,569 subtests that nobody asked for, and
//! css/css-cascade/layer-import.html lost one.) The runs need not be of the whole suite: what none of them has keeps its
//! place. A number goes up by itself and never down. A file leaves the list when it is in the worklist or in the suite no
//! more, and for a reason that --gone names, a line each: the path, a tab, the reason. One that passes less and has none
//! is an error, for that is what the list is there to say. Every file that the runs have and that is not in the list
//! goes to --left, with the reason: who misses one there reads why.
//!
//! Exit: 0 the list is written; 1 a file would leave it without a reason, and nothing is written; 2 a usage error.

const std = @import("std");
const host = @import("host");
const journal = @import("journal.zig");

const Allocator = std.mem.Allocator;

/// A file that passed once may have passed by chance.
const least_runs = 3;

const Set = std.StringArrayHashMapUnmanaged(void);

/// What every line but a comment and an empty one says.
fn linesOf(arena: Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| if (line[0] != '#') try out.append(arena, line);
    return out.items;
}

fn setOf(arena: Allocator, paths: []const []const u8) !Set {
    var out: Set = .empty;
    for (paths) |p| try out.put(arena, p, {});
    return out;
}

/// A file of the list: all its subtests pass, or so many.
const Entry = struct {
    path: []const u8,
    passes: ?usize = null,

    fn of(line: []const u8) !Entry {
        const path, const number = std.mem.cutScalar(u8, line, '\t') orelse return .{ .path = line };
        return .{ .path = path, .passes = try std.fmt.parseInt(usize, number, 10) };
    }
};

/// What one run says of a file, all its pages together.
const Answer = struct {
    /// The first page that did not end as it should.
    status: journal.Status = .ok,
    passed: usize = 0,
    /// Subtests that did not pass.
    others: usize = 0,

    fn isWhole(self: Answer) bool {
        return self.status == .ok and self.passed > 0 and self.others == 0;
    }
};

const Given = struct {
    runs: []const []const journal.Record,
    worklist: Set,
    before: []const Entry,
    /// Why files leave the list.
    gone: Set = .empty,
    /// The files that the suite has no more.
    not_there: Set = .empty,
};

const Why = struct { path: []const u8, why: []const u8 };

const Made = struct {
    files: []const Entry,
    joined: usize,
    /// How many pass more than they did.
    raised: usize,
    /// Those that were in the list, are asked for still and pass less.
    without_reason: []const Why,
    /// Those that a run has and the list has not.
    left: []const Why,
};

/// What the runs say of a file that the list may take: how many pass in each of them, null for all, or why it is not taken.
const Said = union(enum) { passes: ?usize, not: []const u8 };

fn saidOf(arena: Allocator, answers: []const ?Answer) !Said {
    var asked: usize = 0;
    var whole: usize = 0;
    var bad: usize = 0;
    var first: ?Answer = null;
    var is_steady = true;
    var is_empty = true;
    var ended: journal.Status = .ok;
    for (answers) |answer| {
        const a = answer orelse continue;
        asked += 1;
        whole += @intFromBool(a.isWhole());
        if (a.status != .ok) {
            bad += 1;
            ended = a.status;
        }
        if (a.passed > 0) is_empty = false;
        if (first) |f| {
            if (f.passed != a.passed or f.others != a.others) is_steady = false;
        } else first = a;
    }
    if (bad > 0) return .{ .not = try std.fmt.allocPrint(arena, "{s} in {d} of {d} runs", .{ @tagName(ended), bad, asked }) };
    if (is_empty) return .{ .not = "nothing passes" };
    if (asked < answers.len) return .{ .not = try std.fmt.allocPrint(arena, "asked for in {d} of {d} runs", .{ asked, answers.len }) };
    if (whole == asked) return .{ .passes = null };
    if (is_steady and false) return .{ .passes = first.?.passed };
    return .{ .not = try std.fmt.allocPrint(arena, "not the same in each run: {s}", .{try numbersOf(arena, answers)}) };
}

/// "21 of 24, 20 of 24": what passed in each run that has the file.
fn numbersOf(arena: Allocator, answers: []const ?Answer) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    for (answers) |answer| {
        const a = answer orelse continue;
        if (out.written().len > 0) try out.writer.writeAll(", ");
        try out.writer.print("{d} of {d}", .{ a.passed, a.passed + a.others });
        if (a.status != .ok) try out.writer.print(" and {s}", .{@tagName(a.status)});
    }
    return out.written();
}

fn byPath(comptime T: type) fn (void, T, T) bool {
    return struct {
        fn isBefore(_: void, a: T, b: T) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.isBefore;
}

fn make(arena: Allocator, given: Given) !Made {
    var answers: std.StringArrayHashMapUnmanaged([]?Answer) = .empty;
    for (given.runs, 0..) |records, run| for (records) |r| {
        const e = try answers.getOrPut(arena, r.path);
        if (!e.found_existing) {
            e.value_ptr.* = try arena.alloc(?Answer, given.runs.len);
            @memset(e.value_ptr.*, null);
        }
        const a = &e.value_ptr.*[run];
        if (a.* == null) a.* = .{};
        if (a.*.?.status == .ok) a.*.?.status = r.status;
        a.*.?.passed += r.passed;
        a.*.?.others += r.failed + r.timed_out + r.notrun;
    };
    var files: std.ArrayList(Entry) = .empty;
    var without: std.ArrayList(Why) = .empty;
    var left: std.ArrayList(Why) = .empty;
    var before: Set = .empty;
    var raised: usize = 0;
    for (given.before) |entry| {
        try before.put(arena, entry.path, {});
        if (given.worklist.contains(entry.path) or given.not_there.contains(entry.path) or given.gone.contains(entry.path)) continue;
        const its = answers.get(entry.path) orelse {
            try files.append(arena, entry);
            continue;
        };
        const is_less = for (its) |answer| {
            const a = answer orelse continue;
            if (if (entry.passes) |n| a.status != .ok or a.passed < n else !a.isWhole()) break true;
        } else false;
        if (is_less) {
            const was = if (entry.passes) |n| try std.fmt.allocPrint(arena, "{d}", .{n}) else "all";
            try without.append(arena, .{ .path = entry.path, .why = try std.fmt.allocPrint(arena, "{s} passed, and now {s}", .{ was, try numbersOf(arena, its) }) });
            continue;
        }
        var now = entry;
        // (Where the runs differ, or not all have it, the number stays.)
        if (entry.passes) |n| switch (try saidOf(arena, its)) {
            .passes => |passes| if (passes == null or passes.? > n) {
                now.passes = passes;
                raised += 1;
            },
            .not => {},
        };
        try files.append(arena, now);
    }
    var joined: usize = 0;
    for (answers.keys(), answers.values()) |p, its| {
        if (given.worklist.contains(p)) {
            try left.append(arena, .{ .path = p, .why = "the worklist has it" });
        } else if (given.gone.contains(p)) {
            try left.append(arena, .{ .path = p, .why = "--gone has its reason" });
        } else if (!before.contains(p)) switch (try saidOf(arena, its)) {
            .passes => |passes| {
                try files.append(arena, .{ .path = p, .passes = passes });
                joined += 1;
            },
            .not => |why| try left.append(arena, .{ .path = p, .why = why }),
        };
    }
    std.mem.sort(Entry, files.items, {}, byPath(Entry));
    std.mem.sort(Why, left.items, {}, byPath(Why));
    return .{ .files = files.items, .joined = joined, .raised = raised, .without_reason = without.items, .left = left.items };
}

fn write(w: *std.Io.Writer, files: []const Entry, commit: []const u8, revision: []const u8, date: []const u8) !void {
    var part: usize = 0;
    for (files) |f| part += @intFromBool(f.passes != null);
    try w.print(
        \\# Web tests that pass and are not in tests/wpt_0_1_worklist.txt - GENERATED by wpt_guard (tests/wpt_runner/guard_list.zig).
        \\# Do not hand-edit. Each comparison runs them beside the worklist, and a loss here is a loss; no published number has them.
        \\# A number behind a tab: so many of its subtests pass, and not all.
        \\# {d} files, {d} of them in part; Crane {s}, web-platform-tests {s}, {s}
        \\
    , .{ files.len, part, commit, revision, date });
    for (files) |f| if (f.passes) |n| try w.print("{s}\t{d}\n", .{ f.path, n }) else try w.print("{s}\n", .{f.path});
}

/// What the list left out: how many for each reason, and each of them in the file `path`.
fn tellLeft(arena: Allocator, io: std.Io, w: *std.Io.Writer, path: []const u8, left: []const Why) !void {
    var reasons: std.StringArrayHashMapUnmanaged(usize) = .empty;
    var text: std.Io.Writer.Allocating = .init(arena);
    for (left) |l| {
        try text.writer.print("{s}\t{s}\n", .{ l.path, l.why });
        const reason = if (std.mem.cutScalar(u8, l.why, ':')) |cut| cut[0] else l.why;
        (try reasons.getOrPutValue(arena, reason, 0)).value_ptr.* += 1;
    }
    if (std.fs.path.dirname(path)) |dir| try std.Io.Dir.cwd().createDirPath(io, dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text.written() });
    try w.print("wpt_guard: {d} files of the runs are not in the list, each with its reason in {s}\n", .{ left.len, path });
    for (reasons.keys(), reasons.values()) |reason, n| try w.print("  {d} {s}\n", .{ n, reason });
}

const usage =
    \\usage: wpt_guard --run=<dir> --run=<dir> --run=<dir> --commit=<sha> --date=<date>
    \\                 [--worklist=<file>] [--list=<file>] [--wpt-root=<dir>] [--gone=<file: path, tab, reason>]
    \\                 [--left=<file: what is not in the list, and why>]
    \\
;

fn valueOf(arg: []const u8, comptime name: []const u8) ?[]const u8 {
    return std.mem.cutPrefix(u8, arg, name ++ "=");
}

pub fn main(init: std.process.Init) !u8 {
    host.adopt(init.io);
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};

    var runs: std.ArrayList([]const journal.Record) = .empty;
    var commit: []const u8 = "";
    var date: []const u8 = "";
    var worklist: []const u8 = "tests/wpt_0_1_worklist.txt";
    var list: []const u8 = "tests/wpt_guard.txt";
    var wpt_root: []const u8 = "tests/wpt";
    var gone: ?[]const u8 = null;
    var left: []const u8 = "tmp/wpt_guard_left.txt";
    for ((try init.minimal.args.toSlice(arena))[1..]) |arg| {
        if (valueOf(arg, "--run")) |v| {
            const records = (try journal.read(arena, try std.fs.path.join(arena, &.{ v, "journal.jsonl" }))).records;
            if (records.len == 0) {
                try out.print("wpt_guard: {s} has no journal.jsonl with a record\n", .{v});
                return 2;
            }
            try runs.append(arena, records);
        } else if (valueOf(arg, "--commit")) |v| {
            commit = v;
        } else if (valueOf(arg, "--date")) |v| {
            date = v;
        } else if (valueOf(arg, "--worklist")) |v| {
            worklist = v;
        } else if (valueOf(arg, "--list")) |v| {
            list = v;
        } else if (valueOf(arg, "--wpt-root")) |v| {
            wpt_root = v;
        } else if (valueOf(arg, "--gone")) |v| {
            gone = v;
        } else if (valueOf(arg, "--left")) |v| {
            left = v;
        } else {
            try out.print("wpt_guard: unknown argument {s}\n{s}", .{ arg, usage });
            return 2;
        }
    }
    if (runs.items.len < least_runs or commit.len == 0 or date.len == 0) {
        try out.writeAll(usage);
        return 2;
    }
    const cwd = std.Io.Dir.cwd();
    const revision = std.mem.trim(u8, try cwd.readFileAlloc(init.io, try std.fs.path.join(arena, &.{ wpt_root, ".crane-upstream-revision" }), arena, .limited(256)), " \n");
    var before: std.ArrayList(Entry) = .empty;
    for (try linesOf(arena, cwd.readFileAlloc(init.io, list, arena, .limited(16 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    })) |line| try before.append(arena, Entry.of(line) catch {
        try out.print("wpt_guard: {s}: \"{s}\" has no number behind its tab\n", .{ list, line });
        return 2;
    });
    var given: Given = .{
        .runs = runs.items,
        .worklist = try setOf(arena, try linesOf(arena, try cwd.readFileAlloc(init.io, worklist, arena, .limited(16 << 20)))),
        .before = before.items,
    };
    if (gone) |path| for (try linesOf(arena, try cwd.readFileAlloc(init.io, path, arena, .limited(1 << 20)))) |line| {
        const file, const reason = std.mem.cutScalar(u8, line, '\t') orelse .{ line, "" };
        if (reason.len == 0) {
            try out.print("wpt_guard: {s}: \"{s}\" says no reason\n", .{ path, line });
            return 2;
        }
        try given.gone.put(arena, file, {});
    };
    for (before.items) |e| cwd.access(init.io, try std.fs.path.join(arena, &.{ wpt_root, e.path }), .{}) catch try given.not_there.put(arena, e.path, {});

    const made = try make(arena, given);
    if (made.without_reason.len > 0) {
        for (made.without_reason) |l| try out.print("{s}\t{s}\n", .{ l.path, l.why });
        try out.print("wpt_guard: {d} files of the list pass less than they did: that is a loss, or --gone says why they leave it. Nothing is written\n", .{made.without_reason.len});
        return 1;
    }
    var text: std.Io.Writer.Allocating = .init(arena);
    try write(&text.writer, made.files, commit, revision, date);
    try cwd.writeFile(init.io, .{ .sub_path = list, .data = text.written() });
    try out.print("wpt_guard: {d} files, {d} of them new, {d} gone, {d} pass more than before\n", .{ made.files.len, made.joined, before.items.len + made.joined - made.files.len, made.raised });
    try tellLeft(arena, init.io, out, left, made.left);
    return 0;
}

const testing = std.testing;

fn record(path: []const u8, status: journal.Status, passed: usize, failed: usize) journal.Record {
    return .{ .index = 0, .path = path, .status = status, .passed = passed, .failed = failed };
}

fn expectFiles(expected: []const Entry, files: []const Entry) !void {
    try testing.expectEqual(expected.len, files.len);
    for (expected, files) |e, f| {
        try testing.expectEqualStrings(e.path, f.path);
        try testing.expectEqual(e.passes, f.passes);
    }
}

test "a file is in the list when it ended in every run with as much passed in each, and who is not has a reason" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const once = [_]journal.Record{
        record("b/whole.html", .ok, 3, 0),
        record("a/whole.any.js", .ok, 1, 0),
        record("a/listed.html", .ok, 1, 0),
        record("a/part.html", .ok, 21, 3),
        record("a/none.html", .ok, 0, 2),
        record("a/slow.html", .timeout, 2, 0),
        // Two pages of one file: their numbers together.
        record("a/pages.any.js", .ok, 2, 0),
        record("a/pages.any.js", .ok, 1, 1),
        record("a/now-and-then.html", .ok, 2, 0),
        record("a/one-run.html", .ok, 2, 0),
    };
    var again = once[0..9].*;
    again[8] = record("a/now-and-then.html", .ok, 1, 1);
    const made = try make(arena, .{ .runs = &.{ &once, &again, once[0..9] }, .worklist = try setOf(arena, &.{"a/listed.html"}), .before = &.{} });
    try expectFiles(&.{ .{ .path = "a/pages.any.js", .passes = 3 }, .{ .path = "a/part.html", .passes = 21 }, .{ .path = "a/whole.any.js" }, .{ .path = "b/whole.html" } }, made.files);
    try testing.expectEqual(4, made.joined);
    const left = [_]Why{
        .{ .path = "a/listed.html", .why = "the worklist has it" },
        .{ .path = "a/none.html", .why = "nothing passes" },
        .{ .path = "a/now-and-then.html", .why = "not the same in each run: 2 of 2, 1 of 2, 2 of 2" },
        .{ .path = "a/one-run.html", .why = "asked for in 1 of 3 runs" },
        .{ .path = "a/slow.html", .why = "timeout in 3 of 3 runs" },
    };
    try testing.expectEqual(left.len, made.left.len);
    for (left, made.left) |e, l| {
        try testing.expectEqualStrings(e.path, l.path);
        try testing.expectEqualStrings(e.why, l.why);
    }
}

test "a number goes up with what three runs say, and never down without a reason" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = [_]Entry{ .{ .path = "a/all-now.html", .passes = 2 }, .{ .path = "a/less.html", .passes = 4 }, .{ .path = "a/more.html", .passes = 2 }, .{ .path = "a/slow.html", .passes = 1 }, .{ .path = "a/up-and-down.html", .passes = 2 } };
    const once = [_]journal.Record{ record("a/all-now.html", .ok, 3, 0), record("a/less.html", .ok, 3, 1), record("a/more.html", .ok, 4, 2), record("a/slow.html", .timeout, 1, 0), record("a/up-and-down.html", .ok, 2, 2) };
    var again = once;
    again[4] = record("a/up-and-down.html", .ok, 3, 1);
    var given: Given = .{ .runs = &.{ &once, &again, &once }, .worklist = .empty, .before = &before };
    const lost = try make(arena, given);
    try testing.expectEqual(2, lost.without_reason.len);
    try testing.expectEqualStrings("a/less.html", lost.without_reason[0].path);
    try testing.expectEqualStrings("4 passed, and now 3 of 4, 3 of 4, 3 of 4", lost.without_reason[0].why);
    try testing.expectEqualStrings("a/slow.html", lost.without_reason[1].path);
    given.gone = try setOf(arena, &.{ "a/less.html", "a/slow.html" });
    const made = try make(arena, given);
    try testing.expectEqual(0, made.without_reason.len);
    try expectFiles(&.{ .{ .path = "a/all-now.html" }, .{ .path = "a/more.html", .passes = 4 }, .{ .path = "a/up-and-down.html", .passes = 2 } }, made.files);
    try testing.expectEqual(2, made.raised);
}

test "a file leaves the list when the worklist has it, when the suite has it no more, or for a reason that somebody gives" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const run = [_]journal.Record{ record("a/broken.html", .ok, 1, 1), record("a/now-and-then.html", .timeout, 0, 0), record("a/new.html", .ok, 1, 0) };
    var given: Given = .{
        .runs = &.{ &run, &run, &run },
        .worklist = try setOf(arena, &.{"a/listed.html"}),
        .before = &.{ .{ .path = "a/broken.html" }, .{ .path = "a/listed.html" }, .{ .path = "a/not-asked.html", .passes = 7 }, .{ .path = "a/now-and-then.html" }, .{ .path = "a/removed.html" } },
        .gone = try setOf(arena, &.{"a/now-and-then.html"}),
        .not_there = try setOf(arena, &.{"a/removed.html"}),
    };
    const lost = try make(arena, given);
    try testing.expectEqual(1, lost.without_reason.len);
    try testing.expectEqualStrings("a/broken.html", lost.without_reason[0].path);
    try given.gone.put(arena, "a/broken.html", {});
    const made = try make(arena, given);
    try testing.expectEqual(0, made.without_reason.len);
    // No run has the second: that says nothing about it.
    try expectFiles(&.{ .{ .path = "a/new.html" }, .{ .path = "a/not-asked.html", .passes = 7 } }, made.files);
}

test "the list's head says what it was made from, and what reads a list of files reads this one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var text: std.Io.Writer.Allocating = .init(arena);
    try write(&text.writer, &.{ .{ .path = "a/x.html" }, .{ .path = "b/y.any.js", .passes = 21 } }, "0123456789", "2358bd4835", "2026-12-31");
    try testing.expect(std.mem.find(u8, text.written(), "\n# 2 files, 1 of them in part; Crane 0123456789, web-platform-tests 2358bd4835, 2026-12-31\na/x.html\n") != null);
    const back = try linesOf(arena, text.written());
    try testing.expectEqual(2, back.len);
    const second = try Entry.of(back[1]);
    try testing.expectEqualStrings("b/y.any.js", second.path);
    try testing.expectEqual(21, second.passes.?);
}
