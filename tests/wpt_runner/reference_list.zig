//! `wpt_reference_guard`: the reference tests that pass, tests/wpt_reference_guard.txt (GitHub #2442).
//!
//! A reference test draws two pages and compares the pictures. Neither the worklist nor the second list
//! (guard_list.zig) has one, so nothing said when a change drew a page in another way. Behind main each commit
//! draws all of this list; what does not pass any more is a loss like a script test's.
//!
//!   wpt_reference_guard --run=<results> --run=<results> --run=<results> --commit=<sha> --date=<date>
//!                       [--suite=<file>] [--gone=<file>] [--list=<file>] [--gone-list=<file>] [--wpt-root=tests/wpt]
//!
//! A run is a file with a line for each test: its address, a tab, PASS or what else. A test joins the list when it
//! passed in every run. The runs need not have all tests: one that none of them has keeps its place.
//!
//! No test leaves without a word. tests/wpt_reference_gone.txt has each that was in the list and is not, with the
//! reason; the list's head says how many tests were ever in it, and a test below holds the three to each other.
//! --gone names those that leave now, a line each: the address, a tab, the reason. --suite is every reference test
//! that there is: what it has no more leaves by itself.
//!
//! A test whose two pages both look empty passes too, and says little. --empty names those, an address a line;
//! they have the word `empty` behind their address, and no published number counts them.
//!
//! Exit: 0 both files are written; 1 a test would leave without a reason, and nothing is written; 2 a usage error.

const std = @import("std");
const host = @import("host");

const Allocator = std.mem.Allocator;

/// A test that passed once may have passed by chance.
const least_runs = 3;

const list_path = "tests/wpt_reference_guard.txt";
const gone_path = "tests/wpt_reference_gone.txt";

/// A test, and what is said of it: how it ended in a run, or why it left.
const Said = std.StringArrayHashMapUnmanaged([]const u8);

/// The lines of a file that are no comment. One without a tab has an empty word.
fn read(arena: Allocator, text: []const u8) !Said {
    var out: Said = .empty;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const name, const word = std.mem.cutScalar(u8, line, '\t') orelse .{ line, "" };
        if ((try out.getOrPut(arena, name)).found_existing) return error.TwiceInOneFile;
        out.putAssumeCapacity(name, word);
    }
    return out;
}

fn everIn(text: []const u8) !usize {
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| if (std.mem.cutPrefix(u8, line, "# Ever in this list: ")) |n| return std.fmt.parseInt(usize, n, 10);
    return error.NoCount;
}

const Given = struct {
    runs: []const Said,
    before: Said = .empty,
    gone_before: Said = .empty,
    /// Why tests leave now.
    gone: Said = .empty,
    /// Every test that there is, or null where nobody says.
    suite: ?Said = null,
    /// The tests whose two pages look empty, or null where nobody looked: the marks stay then.
    empty: ?Said = null,
    /// What is written for one that `suite` has not.
    not_there: []const u8 = "",
};

const Made = struct {
    /// Each with its mark, or nothing.
    list: Said,
    gone: Said,
    joined: usize,
    /// Those that were in the list, were asked for and did not pass.
    without_reason: []const []const u8,
};

const Names = struct {
    keys: []const []const u8,
    pub fn lessThan(self: Names, a: usize, b: usize) bool {
        return std.mem.lessThan(u8, self.keys[a], self.keys[b]);
    }
};

fn make(arena: Allocator, given: Given) !Made {
    var answers: std.StringArrayHashMapUnmanaged(struct { runs: usize = 0, passed: usize = 0 }) = .empty;
    for (given.runs) |run| for (run.keys(), run.values()) |name, word| {
        const e = try answers.getOrPutValue(arena, name, .{});
        e.value_ptr.runs += 1;
        if (std.mem.eql(u8, word, "PASS")) e.value_ptr.passed += 1;
    };
    var list: Said = .empty;
    var gone = try given.gone_before.clone(arena);
    var without: std.ArrayList([]const u8) = .empty;
    for (given.before.keys()) |name| {
        if (given.gone.get(name)) |why| {
            try gone.put(arena, name, why);
            continue;
        }
        if (given.suite) |s| if (!s.contains(name)) {
            try gone.put(arena, name, given.not_there);
            continue;
        };
        if (answers.get(name)) |a| if (a.passed < a.runs) {
            try without.append(arena, name);
            continue;
        };
        try list.put(arena, name, markOf(given, name));
    }
    var joined: usize = 0;
    for (answers.keys(), answers.values()) |name, a| {
        if (given.before.contains(name) or given.gone.contains(name)) continue;
        if (a.runs < given.runs.len or a.passed < a.runs) continue;
        try list.put(arena, name, markOf(given, name));
        // It is back.
        _ = gone.orderedRemove(name);
        joined += 1;
    }
    list.sort(Names{ .keys = list.keys() });
    gone.sort(Names{ .keys = gone.keys() });
    return .{ .list = list, .gone = gone, .joined = joined, .without_reason = without.items };
}

fn markOf(given: Given, name: []const u8) []const u8 {
    if (given.empty) |e| return if (e.contains(name)) empty_mark else "";
    return given.before.get(name) orelse "";
}

const empty_mark = "empty";

fn write(w: *std.Io.Writer, made: Made, commit: []const u8, revision: []const u8, date: []const u8) !void {
    try w.print(
        \\# Reference tests that pass - GENERATED by wpt_reference_guard (tests/wpt_runner/reference_list.zig).
        \\# Do not hand-edit. Behind main each commit draws them, and a loss here is a loss.
        \\# {d} tests; Crane {s}, web-platform-tests {s}, {s}
        \\# {d} of them are two pages that look empty: they are marked, and no published number counts them.
        \\# Ever in this list: {d}
        \\
    , .{ made.list.count(), commit, revision, date, countEmpty(made.list), made.list.count() + made.gone.count() });
    for (made.list.keys(), made.list.values()) |name, mark| try w.print("{s}{s}{s}\n", .{ name, if (mark.len > 0) "\t" else "", mark });
}

fn countEmpty(list: Said) usize {
    var n: usize = 0;
    for (list.values()) |mark| n += @intFromBool(mark.len > 0);
    return n;
}

fn writeGone(w: *std.Io.Writer, gone: Said) !void {
    try w.writeAll(
        \\# Reference tests that were in tests/wpt_reference_guard.txt and are not: the address, a tab, why.
        \\# Written by wpt_reference_guard (tests/wpt_runner/reference_list.zig), from the reasons that --gone gives it.
        \\
    );
    for (gone.keys(), gone.values()) |name, why| try w.print("{s}\t{s}\n", .{ name, why });
}

const usage =
    \\usage: wpt_reference_guard --run=<results> --run=<results> --run=<results> --commit=<sha> --date=<date>
    \\                           [--suite=<file: every reference test>] [--gone=<file: address, tab, reason>] [--empty=<file>]
    \\                           [--list=<file>] [--gone-list=<file>] [--wpt-root=<dir>]
    \\
;

const Files = struct {
    io: std.Io,
    arena: Allocator,

    fn text(self: Files, path: []const u8) ![]const u8 {
        return std.Io.Dir.cwd().readFileAlloc(self.io, path, self.arena, .limited(64 << 20));
    }

    fn textOrNothing(self: Files, path: []const u8) ![]const u8 {
        return self.text(path) catch |err| if (err == error.FileNotFound) "" else err;
    }
};

pub fn main(init: std.process.Init) !u8 {
    host.adopt(init.io);
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};
    const files: Files = .{ .io = init.io, .arena = arena };

    var runs: std.ArrayList(Said) = .empty;
    var options: struct { commit: []const u8 = "", date: []const u8 = "", suite: []const u8 = "", empty: []const u8 = "", gone: []const u8 = "", list: []const u8 = list_path, @"gone-list": []const u8 = gone_path, @"wpt-root": []const u8 = "tests/wpt" } = .{};
    args: for ((try init.minimal.args.toSlice(arena))[1..]) |arg| {
        if (std.mem.cutPrefix(u8, arg, "--run=")) |path| {
            const run = try read(arena, try files.text(path));
            if (run.count() == 0) {
                try out.print("wpt_reference_guard: {s} says nothing of any test\n", .{path});
                return 2;
            }
            try runs.append(arena, run);
            continue;
        }
        inline for (@typeInfo(@TypeOf(options)).@"struct".field_names) |name| if (std.mem.cutPrefix(u8, arg, "--" ++ name ++ "=")) |value| {
            @field(options, name) = value;
            continue :args;
        };
        try out.print("wpt_reference_guard: unknown argument {s}\n{s}", .{ arg, usage });
        return 2;
    }
    if (runs.items.len < least_runs or options.commit.len == 0 or options.date.len == 0) {
        try out.writeAll(usage);
        return 2;
    }
    const revision = std.mem.trim(u8, try files.text(try std.fs.path.join(arena, &.{ options.@"wpt-root", ".crane-upstream-revision" })), " \n");
    const given: Given = .{
        .runs = runs.items,
        .before = try read(arena, try files.textOrNothing(options.list)),
        .gone_before = try read(arena, try files.textOrNothing(options.@"gone-list")),
        .gone = if (options.gone.len > 0) try read(arena, try files.text(options.gone)) else .empty,
        .suite = if (options.suite.len > 0) try read(arena, try files.text(options.suite)) else null,
        .empty = if (options.empty.len > 0) try read(arena, try files.text(options.empty)) else null,
        .not_there = try std.fmt.allocPrint(arena, "the suite has it no more at {s}", .{revision}),
    };
    for (given.gone.keys(), given.gone.values()) |name, why| if (why.len == 0 or !given.before.contains(name)) {
        try out.print("wpt_reference_guard: {s}: {s}\n", .{ name, if (why.len == 0) "no reason is said" else "the list has it not" });
        return 2;
    };
    const made = try make(arena, given);
    if (made.without_reason.len > 0) {
        for (made.without_reason) |name| try out.print("{s}\n", .{name});
        try out.print("wpt_reference_guard: {d} tests of the list did not pass in every run: that is a loss, or --gone says why they leave it. Nothing is written\n", .{made.without_reason.len});
        return 1;
    }
    var text: std.Io.Writer.Allocating = .init(arena);
    try write(&text.writer, made, options.commit, revision, options.date);
    var gone_text: std.Io.Writer.Allocating = .init(arena);
    try writeGone(&gone_text.writer, made.gone);
    const cwd = std.Io.Dir.cwd();
    try cwd.writeFile(init.io, .{ .sub_path = options.list, .data = text.written() });
    try cwd.writeFile(init.io, .{ .sub_path = options.@"gone-list", .data = gone_text.written() });
    try out.print("wpt_reference_guard: {d} tests, {d} of them new, {d} gone since the list began\n", .{ made.list.count(), made.joined, made.gone.count() });
    return 0;
}

const testing = std.testing;

fn said(arena: Allocator, words: []const struct { []const u8, []const u8 }) !Said {
    var out: Said = .empty;
    for (words) |w| try out.put(arena, w[0], w[1]);
    return out;
}

/// What is wrong with the two files together, or null.
fn problem(arena: Allocator, list: []const u8, gone: []const u8) !?[]const u8 {
    const names = try read(arena, list);
    const left = try read(arena, gone);
    for (left.keys(), left.values()) |name, why| {
        if (why.len == 0) return try std.fmt.allocPrint(arena, "{s} left without a reason", .{name});
        if (names.contains(name)) return try std.fmt.allocPrint(arena, "{s} is in the list and gone", .{name});
    }
    for (names.keys(), names.values()) |name, mark| if (mark.len > 0 and !std.mem.eql(u8, mark, empty_mark)) return try std.fmt.allocPrint(arena, "{s} has a mark that says nothing: {s}", .{ name, mark });
    for (names.keys(), 0..) |name, i| if (i > 0 and !std.mem.lessThan(u8, names.keys()[i - 1], name)) return try std.fmt.allocPrint(arena, "{s} is not in its place", .{name});
    if (names.count() == 0) return "the list has no test, and guards nothing";
    const ever = try everIn(list);
    if (ever != names.count() + left.count()) return try std.fmt.allocPrint(arena, "{d} tests were ever in the list, {d} are there and {d} have a reason to be gone", .{ ever, names.count(), left.count() });
    return null;
}

test "the checked-in list has lost no test without a reason" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const files: Files = .{ .io = testing.io, .arena = arena };
    const wrong = (try problem(arena, try files.text(list_path), try files.text(gone_path))) orelse return;
    std.debug.print("{s} and {s}: {s}\n", .{ list_path, gone_path, wrong });
    return error.ListIsWrong;
}

test "a reference test is in the list when it passed in every run" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const once = try said(arena, &.{ .{ "/b.html", "PASS" }, .{ "/a.html?x", "PASS" }, .{ "/no.html", "FAIL" }, .{ "/now.html", "PASS" }, .{ "/one-run.html", "PASS" } });
    const again = try said(arena, &.{ .{ "/a.html?x", "PASS" }, .{ "/b.html", "PASS" }, .{ "/no.html", "FAIL" }, .{ "/now.html", "TIMEOUT" } });
    const made = try make(arena, .{ .runs = &.{ once, again, once } });
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "/a.html?x", "/b.html" }), made.list.keys());
    try testing.expectEqual(2, made.joined);
}

test "a reference test leaves the list with a reason, and one that passes again comes back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const run = try said(arena, &.{ .{ "/broken.html", "FAIL" }, .{ "/back.html", "PASS" } });
    var given: Given = .{
        .runs = &.{ run, run, run },
        .before = try said(arena, &.{ .{ "/broken.html", "" }, .{ "/not-asked.html", "" }, .{ "/removed.html", "" } }),
        .gone_before = try said(arena, &.{ .{ "/back.html", "once" }, .{ "/long.html", "ago" } }),
        .suite = try said(arena, &.{ .{ "/broken.html", "" }, .{ "/not-asked.html", "" }, .{ "/back.html", "" } }),
        .not_there = "no more",
    };
    const lost = try make(arena, given);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"/broken.html"}), lost.without_reason);
    given.gone = try said(arena, &.{.{ "/broken.html", "both pages were empty" }});
    const made = try make(arena, given);
    try testing.expectEqual(0, made.without_reason.len);
    // No run has the second one: that says nothing about it.
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "/back.html", "/not-asked.html" }), made.list.keys());
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "/broken.html", "/long.html", "/removed.html" }), made.gone.keys());
    try testing.expectEqualStrings("both pages were empty", made.gone.get("/broken.html").?);
    try testing.expectEqualStrings("no more", made.gone.get("/removed.html").?);

    // What is written holds together, and a line that somebody takes out is missed.
    var list: std.Io.Writer.Allocating = .init(arena);
    try write(&list.writer, made, "0123456789", "2358bd4835", "2026-12-31");
    var gone: std.Io.Writer.Allocating = .init(arena);
    try writeGone(&gone.writer, made.gone);
    try testing.expectEqual(null, try problem(arena, list.written(), gone.written()));
    try testing.expect(std.mem.find(u8, list.written(), "\n# 2 tests; Crane 0123456789, web-platform-tests 2358bd4835, 2026-12-31\n# 0 of them are two pages that look empty: they are marked, and no published number counts them.\n# Ever in this list: 5\n/back.html\n") != null);
    const without = try std.mem.replaceOwned(u8, arena, list.written(), "/back.html\n", "");
    try testing.expectEqualStrings("5 tests were ever in the list, 1 are there and 3 have a reason to be gone", (try problem(arena, without, gone.written())).?);
    // A mark stays until somebody looks again.
    given.before = try read(arena, "/not-asked.html\tempty\n/broken.html\n");
    try testing.expectEqualStrings("empty", (try make(arena, given)).list.get("/not-asked.html").?);
    given.empty = try said(arena, &.{.{ "/back.html", "" }});
    const marked = (try make(arena, given)).list;
    try testing.expectEqualStrings("", marked.get("/not-asked.html").?);
    try testing.expectEqualStrings("empty", marked.get("/back.html").?);
    const silent = try std.mem.replaceOwned(u8, arena, gone.written(), "both pages were empty", "");
    try testing.expectEqualStrings("/broken.html left without a reason", (try problem(arena, list.written(), silent)).?);
}
