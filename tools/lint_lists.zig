//! `zig build lint-lists`: the lists that every change adds a line to are whole after any
//! merge (GitHub #2178).
//!
//! .gitattributes has git take the lines of both sides where two changes add to one of
//! them, so two additions never conflict. What it cannot see is a line that both sides
//! kept in two versions, or one that is at the wrong place. So this holds each list to
//! what a list is:
//! - docs/deviations.md: a table whose rows each speak of another thing;
//! - docs/lessons/README.md: no lesson twice, and none whose file is gone;
//! - tests/wpt_0_1_worklist.txt, tests/wpt_guard.txt: each path once, in order (a number may stand behind a tab);
//! - tests/platform/protocol_functions.txt: each name once, in order.
//!
//! `zig build lint-lists -- --update` puts right what needs no thought: a line that is
//! there twice goes once, and the paths are put in order. `lander` does the same when it
//! joins changes (tools/lander/join.zig).
//!
//! Of two versions of one entry it says which one was written later, where it runs in a
//! repository; a machine that only builds has none.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Kind = enum { departures, lessons, paths };

pub const List = struct { path: []const u8, kind: Kind };

pub const lists = [_]List{
    .{ .path = "docs/deviations.md", .kind = .departures },
    .{ .path = "docs/lessons/README.md", .kind = .lessons },
    .{ .path = "tests/wpt_0_1_worklist.txt", .kind = .paths },
    .{ .path = "tests/wpt_guard.txt", .kind = .paths },
    .{ .path = "tests/platform/protocol_functions.txt", .kind = .paths },
};

pub const Problem = struct {
    line: usize,
    what: []const u8,
    /// The line with the other version of the same entry.
    other: ?usize = null,
};

/// Everything that is wrong with the list `text` by itself.
pub fn problems(arena: Allocator, kind: Kind, text: []const u8) ![]const Problem {
    var out: std.ArrayList(Problem) = .empty;
    var seen: std.StringHashMapUnmanaged(usize) = .empty;
    var rows: std.ArrayList(struct { usize, [first_cells][]const u8 }) = .empty;
    var before: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        for ([_][]const u8{ "<<<<<<< ", "=======", ">>>>>>> ", "||||||| " }) |mark| if (std.mem.startsWith(u8, line, mark)) try out.append(arena, .{ .line = n, .what = "a mark of a conflict" });
        const key = keyOf(kind, line) orelse continue;
        const known = try seen.getOrPut(arena, key);
        if (known.found_existing) {
            try out.append(arena, .{ .line = n, .what = try std.fmt.allocPrint(arena, "it is in line {d} too: {s}", .{ known.value_ptr.*, short(key) }), .other = known.value_ptr.* });
            continue;
        }
        known.value_ptr.* = n;
        switch (kind) {
            .lessons => {},
            .paths => {
                if (std.mem.order(u8, before, key) == .gt) try out.append(arena, .{ .line = n, .what = try std.fmt.allocPrint(arena, "it stands behind {s}: {s}", .{ before, key }) });
                before = key;
            },
            .departures => {
                const cells = cellsOf(line) orelse {
                    try out.append(arena, .{ .line = n, .what = try std.fmt.allocPrint(arena, "a row has at least {d} cells: {s}", .{ first_cells + 1, short(line) }) });
                    continue;
                };
                for (rows.items) |row| if (isSame(row[1], cells)) {
                    try out.append(arena, .{ .line = n, .what = try std.fmt.allocPrint(arena, "line {d} speaks of the same: {s}", .{ row[0], short(line) }), .other = row[0] });
                };
                try rows.append(arena, .{ n, cells });
            },
        }
    }
    return out.items;
}

/// The list without a line that it has twice, and paths in their order. A row in two
/// versions stays: which one is right is for whoever wrote them.
pub fn tidy(arena: Allocator, kind: Kind, text: []const u8) ![]const u8 {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var head: std.ArrayList([]const u8) = .empty;
    var paths: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |line| {
        if (keyOf(kind, line) != null and (try seen.getOrPut(arena, line)).found_existing) continue;
        try (if (kind == .paths and keyOf(kind, line) != null) &paths else &head).append(arena, line);
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.before);
    try head.appendSlice(arena, paths.items);
    try head.append(arena, "");
    return std.mem.join(arena, "\n", head.items);
}

/// `ours` with everything that `theirs` made of `base`: the lines that it took out are gone,
/// and the ones that it added stand behind the line that they stand behind there. A row that
/// both changed is there in both versions, which `problems` finds. For a list that git
/// cannot merge by itself, because both added at one place.
pub fn merge(arena: Allocator, kind: Kind, base: []const u8, ours: []const u8, theirs: []const u8) ![]const u8 {
    const in_base = try linesOf(arena, base);
    const in_theirs = try linesOf(arena, theirs);
    var out: std.ArrayList([]const u8) = .empty;
    var in_ours: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, ours, "\n"), '\n');
    while (lines.next()) |line| {
        try in_ours.put(arena, line, {});
        if (keyOf(kind, line) != null and in_base.contains(line) and !in_theirs.contains(line)) continue;
        try out.append(arena, line);
    }
    var behind: ?[]const u8 = null;
    lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, theirs, "\n"), '\n');
    while (lines.next()) |line| : (behind = line) {
        if (keyOf(kind, line) == null or in_base.contains(line) or in_ours.contains(line)) continue;
        const at = if (behind) |b| for (out.items, 0..) |o, i| {
            if (o.len > 0 and std.mem.eql(u8, o, b)) break i + 1;
        } else out.items.len else out.items.len;
        try out.insert(arena, at, line);
    }
    try out.append(arena, "");
    return tidy(arena, kind, try std.mem.join(arena, "\n", out.items));
}

fn linesOf(arena: Allocator, text: []const u8) !std.StringHashMapUnmanaged(void) {
    var out: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| try out.put(arena, line, {});
    return out;
}

/// What names an entry; null for a line that is none.
fn keyOf(kind: Kind, line: []const u8) ?[]const u8 {
    switch (kind) {
        .paths => return if (line.len == 0 or line[0] == '#') null else line[0 .. std.mem.findScalar(u8, line, '\t') orelse line.len],
        .departures => return if (std.mem.startsWith(u8, line, "| ") and !std.mem.startsWith(u8, line, "| Area | ")) line else null,
        .lessons => {
            if (!std.mem.startsWith(u8, line, "- [")) return null;
            // A title may have brackets of its own.
            var from: usize = 0;
            while (std.mem.findPos(u8, line, from, "](")) |at| {
                from = at + 2;
                const file = line[from .. std.mem.findScalarPos(u8, line, from, ')') orelse return null];
                if (std.mem.endsWith(u8, file, ".md")) return file;
            }
            return null;
        },
    }
}

/// The first of a row's cells: the area, the step of the specification, what Crane does, what
/// the browsers do, why. The web tests and the ruling follow, and some rows have only one of the two.
const first_cells = 5;

fn cellsOf(row: []const u8) ?[first_cells][]const u8 {
    var out: [first_cells][]const u8 = undefined;
    var it = std.mem.splitSequence(u8, std.mem.trim(u8, row, "| "), " | ");
    for (&out) |*cell| cell.* = std.mem.trim(u8, it.next() orelse return null, " ");
    return if (it.next() != null) out else null;
}

/// Two rows of one thing: a merge kept what stood there and what one side made of it. Whoever
/// changes a row leaves most of its cells as they are. (What the browsers do may be the same of
/// several things.)
fn isSame(a: [first_cells][]const u8, b: [first_cells][]const u8) bool {
    for ([_]usize{ 1, 2, 4 }) |i| if (a[i].len > 40 and std.mem.eql(u8, a[i], b[i])) return true;
    return std.mem.eql(u8, a[0], b[0]) and std.mem.eql(u8, a[1][0..@min(60, a[1].len)], b[1][0..@min(60, b[1].len)]);
}

fn short(text: []const u8) []const u8 {
    return text[0..@min(120, text.len)];
}

/// Which of the lines `a` and `b` of the file at `path` was written later, and by which commit. Null
/// where there is no repository, as on a machine that only builds.
fn newer(arena: Allocator, io: Io, root: []const u8, path: []const u8, a: usize, b: usize) !?struct { line: usize, commit: []const u8 } {
    var times: [2]i64 = undefined;
    var commits: [2][]const u8 = undefined;
    for ([_]usize{ a, b }, &times, &commits) |line, *time, *commit| {
        const r = std.process.run(arena, io, .{ .argv = &.{ "git", "-C", root, "blame", "--porcelain", "-L", try std.fmt.allocPrint(arena, "{d},{d}", .{ line, line }), "--", path } }) catch return null;
        if (!r.term.success() or r.stdout.len < 40) return null;
        commit.* = r.stdout[0..9];
        const at = std.mem.find(u8, r.stdout, "\nauthor-time ") orelse return null;
        const from = at + "\nauthor-time ".len;
        time.* = std.fmt.parseInt(i64, r.stdout[from .. std.mem.findScalarPos(u8, r.stdout, from, '\n') orelse return null], 10) catch return null;
    }
    if (times[0] == times[1]) return null;
    const i: usize = if (times[0] > times[1]) 0 else 1;
    return .{ .line = if (i == 0) a else b, .commit = commits[i] };
}

/// Checks the lists below `dir`, and answers how much is to put right. `root` is the same
/// directory as a path, for git.
pub fn check(arena: Allocator, io: Io, dir: Io.Dir, root: []const u8, w: *Io.Writer, update: bool) !usize {
    var found: usize = 0;
    for (lists) |list| {
        var text = try dir.readFileAlloc(io, list.path, arena, .limited(1 << 26));
        if (update) {
            text = @constCast(try tidy(arena, list.kind, text));
            try dir.writeFile(io, .{ .sub_path = list.path, .data = text });
        }
        for (try problems(arena, list.kind, text)) |p| {
            found += 1;
            try w.print("{s}:{d}: {s}\n", .{ list.path, p.line, p.what });
            const other = p.other orelse continue;
            const n = (try newer(arena, io, root, list.path, other, p.line)) orelse continue;
            try w.print("  line {d} is the newer one ({s})\n", .{ n.line, n.commit });
        }
        if (list.kind != .lessons) continue;
        var lines = std.mem.splitScalar(u8, text, '\n');
        var n: usize = 0;
        while (lines.next()) |line| {
            n += 1;
            const file = keyOf(.lessons, line) orelse continue;
            const path = try std.fs.path.join(arena, &.{ std.fs.path.dirname(list.path).?, file });
            dir.access(io, path, .{}) catch {
                found += 1;
                try w.print("{s}:{d}: there is no {s}\n", .{ list.path, n, path });
            };
        }
    }
    return found;
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};
    const args = try init.minimal.args.toSlice(arena);
    const update = args.len == 2 and std.mem.eql(u8, args[1], "--update");
    if (args.len > 1 and !update) {
        try w.writeAll("usage: lint_lists [--update]\n");
        return 2;
    }
    const found = try check(arena, init.io, .cwd(), ".", w, update);
    if (found == 0) {
        try w.print("lint-lists: {d} lists, each entry once.\n", .{lists.len});
        return 0;
    }
    try w.print("lint-lists: {d} to put right. A merge takes the lines of both sides (.gitattributes): keep the right one of two, which is most often the newer one. `zig build lint-lists -- --update` takes out a line that is there twice, and puts paths in order.\n", .{found});
    return 1;
}

const testing = std.testing;

fn expectProblems(kind: Kind, text: []const u8, expected: []const usize) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var lines: std.ArrayList(usize) = .empty;
    for (try problems(arena_state.allocator(), kind, text)) |p| try lines.append(arena_state.allocator(), p.line);
    try testing.expectEqualSlices(usize, expected, lines.items);
}

const table =
    \\# Where Crane departs
    \\
    \\| Area | Spec step | Crane does | Chrome / Firefox / Safari | Why | WPT | Ruling |
    \\|---|---|---|---|---|---|---|
    \\| CSS a | step 1 | does | c | w | none | r1 |
    \\
;

test "a departure once: a row in two versions is found, and two of one area are not" {
    try expectProblems(.departures, table ++ "| CSS a | step 2 | other | c | w | none | r1 |\n", &.{});
    try expectProblems(.departures, table ++ "| CSS a | step 1 | does more | c | w | none | r2 |\n", &.{6});
    // The first cell got an issue's number: the long ones are as they were.
    const long = "It says what it does in more than forty letters, as they all do";
    try expectProblems(.departures, table ++ "| B | s | " ++ long ++ " | c | w | n | r |\n| B (GitHub #1) | t | " ++ long ++ " | c | w | n | r |\n", &.{7});
    try expectProblems(.departures, table ++ "| B | s | c | w |\n", &.{6});
    try expectProblems(.departures, table ++ "| CSS a | step 1 | does | c | w | none | r1 |\n", &.{6});
}

test "a lesson once, a path once and in order, and no mark of a conflict" {
    try expectProblems(.lessons, "# L\n- [A](a.md) - x\n- [B[T](t)](b.md) - y\n- [A, better](a.md) - z\n", &.{4});
    try expectProblems(.paths, "# head\na/b.html\na/c.html\n", &.{});
    try expectProblems(.paths, "# head\na/c.html\na/b.html\na/c.html\n", &.{ 3, 4 });
    try expectProblems(.paths, "<<<<<<< HEAD\n", &.{1});
    // A merge that took both sides of a file's number.
    try expectProblems(.paths, "a/b.html\na/c.html\t21\na/c.html\t22\na/d.html\n", &.{3});
}

test "tidy: what needs no thought, and nothing else" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("# head\na/b.html\na/c.html\nb.html\n", try tidy(arena, .paths, "# head\na/c.html\nb.html\na/b.html\na/c.html\n"));
    const twice = table ++ "| CSS a | step 1 | does | c | w | none | r1 |\n| B | s | x | c | w | n | r |\n";
    try testing.expectEqualStrings(table ++ "| B | s | x | c | w | n | r |\n", try tidy(arena, .departures, twice));
    const two = table ++ "| CSS a | step 1 | does more | c | w | none | r1 |\n";
    try testing.expectEqualStrings(two, try tidy(arena, .departures, two));
    // An empty line and a heading may come again.
    const lessons = "### A\n\n- [A](a.md) - x\n\n### B\n\n";
    try testing.expectEqualStrings("### A\n\n- [A](a.md) - x\n\n### B\n", try tidy(arena, .lessons, lessons));
}

test "two sides of a list: what each added is there, what one took out is gone, and a row that both changed is found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const row = struct {
        fn row(comptime area: []const u8, comptime does: []const u8) []const u8 {
            return "| " ++ area ++ " | step of " ++ area ++ " | " ++ does ++ " | c | w | none | r |\n";
        }
    }.row;
    const base = comptime table ++ row("one", "1") ++ row("two", "2") ++ row("three", "3");
    // Ours adds at the end and changes one; theirs adds two at the end, in the middle one, and takes one out.
    const ours = comptime table ++ row("one", "1, better") ++ row("two", "2") ++ row("three", "3") ++ row("ours", "4");
    const theirs = comptime table ++ row("one", "1") ++ row("middle", "5") ++ row("three", "3") ++ row("theirs", "6") ++ row("theirs too", "7");
    const both = try merge(arena, .departures, base, ours, theirs);
    try testing.expectEqualStrings(comptime table ++ row("one", "1, better") ++ row("three", "3") ++ row("theirs", "6") ++ row("theirs too", "7") ++ row("ours", "4") ++ row("middle", "5"), both);
    try testing.expectEqual(0, (try problems(arena, .departures, both)).len);
    const clash = try merge(arena, .departures, base, ours, comptime table ++ row("one", "1, worse") ++ row("two", "2") ++ row("three", "3"));
    try testing.expectEqual(1, (try problems(arena, .departures, clash)).len);
    // Paths come out in order wherever they were put.
    try testing.expectEqualStrings("# head\na\nb\nc\nd\n", try merge(arena, .paths, "# head\na\n", "# head\na\nc\n", "# head\na\nb\nd\n"));
}

test "of two versions of a row it says which one is newer, by the commits that wrote them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const root = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    const git = struct {
        fn run(a: Allocator, dir: []const u8, argv: []const []const u8) !void {
            const r = try std.process.run(a, testing.io, .{ .argv = try std.mem.concat(a, []const u8, &.{ &.{ "git", "-C", dir, "-c", "user.name=x", "-c", "user.email=x@example.com", "-c", "commit.gpgsign=false" }, argv }) });
            if (!r.term.success()) return error.GitFailed;
        }
    }.run;
    try git(arena, root, &.{ "init", "-q" });
    for (lists) |list| {
        try tmp.dir.createDirPath(io, std.fs.path.dirname(list.path).?);
        try tmp.dir.writeFile(io, .{ .sub_path = list.path, .data = "" });
    }
    const newest = "| CSS a | step 1 | does more | c | w | none | r2 |\n";
    // The newer one stands above the older one: a merge puts them in either order.
    for ([_][]const u8{ table, comptime newest ++ table }, [_][]const u8{ "--date=@1700000000 +0000", "--date=@1700000100 +0000" }) |text, date| {
        try tmp.dir.writeFile(io, .{ .sub_path = lists[0].path, .data = text });
        try git(arena, root, &.{ "add", "-A" });
        try git(arena, root, &.{ "commit", "-q", "-m", "x", date });
    }
    var said: Io.Writer.Allocating = .init(arena);
    try testing.expectEqual(1, try check(arena, io, tmp.dir, root, &said.writer, false));
    try testing.expect(std.mem.find(u8, said.written(), "docs/deviations.md:6: line 1 speaks of the same: | CSS a |") != null);
    try testing.expect(std.mem.find(u8, said.written(), "\n  line 1 is the newer one (") != null);
}
