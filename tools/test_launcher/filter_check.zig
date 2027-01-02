//! test_filter_check: a run with -Dtest-filter in which no test ran is an
//! error, and says where the test is (GitHub #1796).
//!
//! Each suite's launcher knows its own tests. Most suites have none that a
//! pattern matches, and such a one runs nothing and passes: `-Dtest-filter=
//! mutation_test*` is for one suite of 500. But when none has one, the whole
//! run passed too. A test that was to fail "passed" that way because its step
//! was another one, and a repair would have "passed" just as well.
//!
//! So each launcher leaves a note of how many of its tests the patterns took
//! (`--filter-note=`, filter.zig `Note`), and the step that was asked for ends
//! with this program, which reads the notes of every suite of that step:
//!
//!   test_filter_check --step=NAME --filter=PATTERN... [--elsewhere=SUITE=STEP]... [--unmade=SUITE]... NOTE...
//!
//! One match in one suite is enough. With none it names the source files whose
//! names the patterns resemble, each with the pattern that runs its tests, and
//! the step that has its suite where that is another one (`--elsewhere`).
//! `--unmade=SUITE` is one of the step whose program was not made, because no
//! name of a test in any of its files can match.

const std = @import("std");
const filter_mod = @import("filter.zig");
const Io = std.Io;
const Note = filter_mod.Note;

/// Where tests are, from the repository root.
const source_roots = [_][]const u8{ "tests", "src", "tools" };

/// At most so many files are named.
const most_files = 8;

/// A suite of another step than the one that was asked for.
const Elsewhere = struct { suite: []const u8, step: []const u8 };

const Args = struct {
    step: []const u8 = "",
    filters: []const []const u8 = &.{},
    elsewhere: []const Elsewhere = &.{},
    unmade: []const []const u8 = &.{},
    notes: []const []const u8 = &.{},

    fn parse(arena: std.mem.Allocator, argv: []const []const u8) !Args {
        var filters: std.ArrayList([]const u8) = .empty;
        var elsewhere: std.ArrayList(Elsewhere) = .empty;
        var unmade: std.ArrayList([]const u8) = .empty;
        var notes: std.ArrayList([]const u8) = .empty;
        var a: Args = .{};
        for (argv) |arg| {
            if (value(arg, "--step=")) |v| {
                a.step = v;
            } else if (value(arg, "--filter=")) |v| {
                try filters.append(arena, v);
            } else if (value(arg, "--elsewhere=")) |v| {
                const at = std.mem.indexOfScalar(u8, v, '=') orelse return error.BadElsewhere;
                try elsewhere.append(arena, .{ .suite = v[0..at], .step = v[at + 1 ..] });
            } else if (value(arg, "--unmade=")) |v| {
                try unmade.append(arena, v);
            } else if (std.mem.startsWith(u8, arg, "--")) {
                return error.UnknownOption;
            } else try notes.append(arena, arg);
        }
        if (filters.items.len == 0) return error.NoFilter;
        a.filters = filters.items;
        a.elsewhere = elsewhere.items;
        a.unmade = unmade.items;
        a.notes = notes.items;
        return a;
    }

    fn value(arg: []const u8, comptime prefix: []const u8) ?[]const u8 {
        return if (std.mem.startsWith(u8, arg, prefix)) arg[prefix.len..] else null;
    }
};

/// What a pattern says of a file's name: the last part of the path that it
/// begins with, without the test's own name and without `*`. Null where that
/// says too little.
fn fileNamed(pattern: []const u8) ?[]const u8 {
    var said = pattern[0 .. std.mem.indexOf(u8, pattern, ".test.") orelse pattern.len];
    said = std.mem.trim(u8, said, "*.");
    if (std.mem.lastIndexOfAny(u8, said, "*./")) |at| said = said[at + 1 ..];
    return if (said.len < 3) null else said;
}

/// Whether the file at `path` is one that some pattern may have meant.
fn resembles(patterns: []const []const u8, path: []const u8) bool {
    const file = std.fs.path.stem(path);
    for (patterns) |pattern| if (fileNamed(pattern)) |said| {
        if (std.mem.indexOf(u8, file, said) != null) return true;
    };
    return false;
}

/// A line for the file at `path`: the pattern that runs its tests, and where.
fn writeFile(w: *Io.Writer, path: []const u8, args: Args, notes: []const Note) Io.Writer.Error!void {
    const without = path[0 .. path.len - ".zig".len];
    try w.print("  {s}: -Dtest-filter=", .{path});
    const own = if (std.mem.startsWith(u8, path, "tests/")) without["tests/".len..] else {
        // Its suite is rooted somewhere above it.
        return w.print("*{s}.test*\n", .{std.fs.path.basename(without)});
    };
    const at = std.mem.indexOfScalar(u8, own, '/') orelse return w.print("{s}*\n", .{own});
    for (own[at + 1 ..]) |c| try w.writeByte(if (c == '/') '.' else c);
    try w.writeByte('*');
    for (args.elsewhere) |other| if (isSuiteOf(other.suite, own[0..at])) return w.print(", by `zig build {s}`\n", .{other.step});
    const here = for (notes) |note| {
        if (isSuiteOf(note.suite, own[0..at])) break true;
    } else for (args.unmade) |suite| {
        if (isSuiteOf(suite, own[0..at])) break true;
    } else false;
    if (!here) try w.print(", with -Dspec={s}", .{own[0..at]});
    try w.writeByte('\n');
}

/// Whether `suite` is the one of tests/<directory>/.
fn isSuiteOf(suite: []const u8, directory: []const u8) bool {
    return std.mem.startsWith(u8, suite, "tests-") and std.mem.eql(u8, suite["tests-".len..], directory);
}

/// Whether some suite of `notes` had a test for `patterns`. If not, `w` says so.
/// `files`: the source files of the repository.
fn verdict(w: *Io.Writer, args: Args, notes: []const Note, files: []const []const u8) Io.Writer.Error!bool {
    var total: usize = 0;
    for (notes) |note| {
        if (note.matched != 0) return true;
        total += note.total;
    }
    const patterns: filter_mod.Filter = .{ .patterns = args.filters };
    if (notes.len == 0) {
        try w.print("no test ran: in the files of the {d} suites of `{s}` no test has a name that matches -Dtest-filter {f}\n", .{ args.unmade.len, args.step, patterns });
    } else {
        try w.print("no test ran: none of the {d} tests in the {d} suites of `{s}` matches -Dtest-filter {f}\n", .{ total, notes.len, args.step, patterns });
        if (args.unmade.len != 0) try w.print("{d} suites more were not made: no test in their files has a name that can match.\n", .{args.unmade.len});
    }
    try w.writeAll("A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.\n");
    var named: usize = 0;
    for (files) |path| {
        if (!resembles(args.filters, path)) continue;
        named += 1;
        if (named == 1) try w.writeAll("Files that it may mean:\n");
        if (named > most_files) {
            try w.writeAll("  ...\n");
            break;
        }
        try writeFile(w, path, args, notes);
    }
    return false;
}

/// Every .zig file below the source roots, sorted.
fn sourceFiles(arena: std.mem.Allocator, io: Io, dir: Io.Dir) ![]const []const u8 {
    var files: std.ArrayList([]const u8) = .empty;
    for (source_roots) |root_name| {
        var root = dir.openDir(io, root_name, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer root.close(io);
        var walker = try root.walk(arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zig")) continue;
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ root_name, entry.path });
            std.mem.replaceScalar(u8, path, '\\', '/');
            try files.append(arena, path);
        }
    }
    std.mem.sort([]const u8, files.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    return files.items;
}

pub fn main(init: std.process.Init) !void {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &buffer);
    const w = &stderr.interface;

    const argv = try init.minimal.args.toSlice(arena);
    const args = Args.parse(arena, argv[1..]) catch |err| {
        try w.print("test_filter_check: {t}\nusage: test_filter_check --step=NAME --filter=PATTERN... [--elsewhere=SUITE=STEP]... [--unmade=SUITE]... NOTE...\n", .{err});
        try w.flush();
        std.process.exit(2);
    };
    const cwd = Io.Dir.cwd();
    const notes = try arena.alloc(Note, args.notes.len);
    for (args.notes, notes) |path, *note| note.* = try Note.parse(try cwd.readFileAlloc(io, path, arena, .limited(1 << 16)));
    const some = for (notes) |note| {
        if (note.matched != 0) break true;
    } else false;
    if (some) return;
    _ = try verdict(w, args, notes, try sourceFiles(arena, io, cwd));
    try w.flush();
    std.process.exit(1);
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn expectVerdict(expected: ?[]const u8, args: Args, notes: []const Note, files: []const []const u8) !void {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const ran = try verdict(&out.writer, args, notes, files);
    try testing.expectEqual(expected == null, ran);
    try testing.expectEqualStrings(expected orelse "", out.written());
}

const known_files = [_][]const u8{
    "src/dom/style/font_hints.zig",
    "tests/browser/bst598_cache_add_test.zig",
    "tests/css/parse_test.zig",
    "tests/html/bst598_cache_put_test.zig",
    "tests/html/workers/worker_thread_test.zig",
};

test "one suite with a match is enough, whatever the others have" {
    try expectVerdict(null, .{ .step = "test-launch", .filters = &.{"mutation_test*"} }, &.{
        .{ .suite = "tests-html", .matched = 0, .total = 7000 },
        .{ .suite = "tests-dom", .matched = 12, .total = 1430 },
    }, &known_files);
}

test "no match in any suite is an error, which names the file, the pattern and the step that run it" {
    // tests/browser/ is no part of test-launch.
    try expectVerdict(
        \\no test ran: none of the 7100 tests in the 2 suites of `test-launch` matches -Dtest-filter bst598_cache_add*
        \\A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.
        \\Files that it may mean:
        \\  tests/browser/bst598_cache_add_test.zig: -Dtest-filter=bst598_cache_add_test*, by `zig build test-browser`
        \\
    , .{ .step = "test-launch", .filters = &.{"bst598_cache_add*"}, .elsewhere = &.{.{ .suite = "tests-browser", .step = "test-browser" }} }, &.{
        .{ .suite = "tests-html", .matched = 0, .total = 7000 },
        .{ .suite = "tools-crane_cdp", .matched = 0, .total = 100 },
    }, &known_files);
    // A directory below the suite's is in the name.
    try expectVerdict(
        \\no test ran: none of the 7000 tests in the 1 suites of `test-launch` matches -Dtest-filter worker_thread_test*
        \\A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.
        \\Files that it may mean:
        \\  tests/html/workers/worker_thread_test.zig: -Dtest-filter=workers.worker_thread_test*
        \\
    , .{ .step = "test-launch", .filters = &.{"worker_thread_test*"} }, &.{.{ .suite = "tests-html", .matched = 0, .total = 7000 }}, &known_files);
}

test "a file of a suite that -Dspec left out, one of src/, and a name that nothing resembles" {
    const notes = [_]Note{.{ .suite = "tests-html", .matched = 0, .total = 7000 }};
    try expectVerdict(
        \\no test ran: none of the 7000 tests in the 1 suites of `test` matches -Dtest-filter *parse_test.test.a name*, font_hints*
        \\A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.
        \\Files that it may mean:
        \\  src/dom/style/font_hints.zig: -Dtest-filter=*font_hints.test*
        \\  tests/css/parse_test.zig: -Dtest-filter=parse_test*, with -Dspec=css
        \\
    , .{ .step = "test", .filters = &.{ "*parse_test.test.a name*", "font_hints*" } }, &notes, &known_files);
    try expectVerdict(
        \\no test ran: none of the 7000 tests in the 1 suites of `test` matches -Dtest-filter *surrogate*
        \\A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.
        \\
    , .{ .step = "test", .filters = &.{"*surrogate*"} }, &notes, &known_files);
}

test "a suite whose program was not made is one of the step all the same" {
    try expectVerdict(
        \\no test ran: none of the 1430 tests in the 1 suites of `test-launch` matches -Dtest-filter *parse_test.test.a name
        \\2 suites more were not made: no test in their files has a name that can match.
        \\A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.
        \\Files that it may mean:
        \\  tests/css/parse_test.zig: -Dtest-filter=parse_test*
        \\
    , .{ .step = "test-launch", .filters = &.{"*parse_test.test.a name"}, .unmade = &.{ "tests-css", "src-css" } }, &.{.{ .suite = "tests-dom", .matched = 0, .total = 1430 }}, &known_files);
    // Of most patterns with a mistake in them no program is made at all.
    try expectVerdict(
        \\no test ran: in the files of the 2 suites of `test-launch` no test has a name that matches -Dtest-filter parsed_test*
        \\A pattern is matched against the whole name of a test, which begins with its file's path below the suite's directory.
        \\
    , .{ .step = "test-launch", .filters = &.{"parsed_test*"}, .unmade = &.{ "tests-css", "src-css" } }, &.{}, &known_files);
}

test "what a pattern says of a file's name" {
    try testing.expectEqualStrings("mutation_test", fileNamed("mutation_test*").?);
    try testing.expectEqualStrings("worker_thread_test", fileNamed("workers.worker_thread_test*").?);
    try testing.expectEqualStrings("mutation_test", fileNamed("mutation_test.test.removes a node").?);
    try testing.expectEqualStrings("range", fileNamed("*range*").?);
    try testing.expect(fileNamed("*") == null);
    try testing.expect(fileNamed("*ab*") == null);
}

test "the arguments: patterns, the suites of other steps, and the notes" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try Args.parse(arena, &.{ "--step=test", "--filter=a*", "--elsewhere=tests-browser=test-browser", "--unmade=src-css", "one.txt", "two.txt" });
    try testing.expectEqualStrings("test", a.step);
    try testing.expectEqualStrings("tests-browser", a.elsewhere[0].suite);
    try testing.expectEqualStrings("test-browser", a.elsewhere[0].step);
    try testing.expectEqualStrings("src-css", a.unmade[0]);
    try testing.expectEqual(@as(usize, 2), a.notes.len);
    try testing.expectError(error.NoFilter, Args.parse(arena, &.{"one.txt"}));
    try testing.expectError(error.BadElsewhere, Args.parse(arena, &.{ "--filter=a", "--elsewhere=x" }));
    try testing.expectError(error.UnknownOption, Args.parse(arena, &.{ "--filter=a", "--what" }));
}
