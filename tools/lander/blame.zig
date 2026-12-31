//! Whose change made a check fail, as far as the changes' files say it (GitHub #2179,
//! #2180): who owns the test or the file, or is alone in its area. Where that names
//! several, the trees between them say it (`Search`).

const std = @import("std");
const ab_dirs = @import("ab_dirs");
const cost_rows = ab_dirs.cost_rows;
const reaches = @import("reaches.zig");
const results = @import("results.zig");
const Allocator = std.mem.Allocator;
const Failure = results.Failure;

pub const Member = struct {
    change: []const u8,
    /// The files that it changes.
    paths: []const []const u8,
};

pub const Blame = struct {
    /// One of these. Empty: none of them reaches what failed.
    suspects: []const usize,
    by: enum {
        /// They changed the test or the file that failed.
        file,
        /// Their files reach it.
        area,
        /// Nothing says whose it is.
        nothing,
    },
};

/// What a file reaches of the web tests (tools/merge_gate_ab_dirs.txt) and of the
/// performance suite (tools/merge_gate_cost_rows.txt), as main has it.
pub const Maps = struct { web: []const u8 = "", rows: []const u8 = "" };

pub fn blame(arena: Allocator, members: []const Member, failure: Failure, maps: Maps) !Blame {
    switch (failure.kind) {
        .@"test" => {
            const suite = suiteOf(failure.step);
            var owners: std.ArrayList(usize) = .empty;
            for (failure.names) |name| {
                const file = try testFile(arena, name);
                for (members, 0..) |m, i| for (m.paths) |p| if (isAt(p, file, suite)) try addOnce(arena, &owners, i);
            }
            if (owners.items.len > 0) return .{ .suspects = owners.items, .by = .file };
            return .{ .suspects = try reachedBy(arena, members, suite), .by = .area };
        },
        .compile, .step => {
            // The file that is wrong, then the files that are named beside it: a declaration that somebody changed.
            var owners: std.ArrayList(usize) = .empty;
            for (failure.names) |file| for (members, 0..) |m, i| for (m.paths) |p| if (std.mem.eql(u8, p, file)) try addOnce(arena, &owners, i);
            if (owners.items.len > 0) return .{ .suspects = owners.items, .by = .file };
            for (failure.lines) |line| for (members, 0..) |m, i| for (m.paths) |p| if (std.mem.find(u8, line, p) != null) try addOnce(arena, &owners, i);
            if (owners.items.len > 0) return .{ .suspects = owners.items, .by = .file };
        },
        .web, .row => {
            var problem: cost_rows.Problem = .{};
            var suspects: std.ArrayList(usize) = .empty;
            const name = failure.names[0];
            if (failure.kind == .web) {
                const map = try ab_dirs.parseMap(arena, maps.web, &problem);
                for (members, 0..) |m, i| {
                    const plan = try ab_dirs.plan(arena, map, m.paths, null);
                    const reached = plan.wide or for (plan.dirs) |d| {
                        if (ab_dirs.under(name, d)) break true;
                    } else for (m.paths) |p| {
                        // Its own tests, or a test's file that it moved to another commit.
                        if (std.mem.eql(u8, p, ab_dirs.gitlink)) break true;
                    } else false;
                    if (reached) try suspects.append(arena, i);
                }
            } else {
                const map = try cost_rows.parseMap(arena, maps.rows, &problem);
                for (members, 0..) |m, i| if (cost_rows.needsWorkload(try cost_rows.plan(arena, map, m.paths), name)) try suspects.append(arena, i);
            }
            if (suspects.items.len > 0) return .{ .suspects = suspects.items, .by = .area };
        },
        .unexplained => {},
    }
    return .{ .suspects = try everybody(arena, members), .by = .nothing };
}

/// Whoever changed more than words; all of them where nobody did.
pub fn everybody(arena: Allocator, members: []const Member) ![]const usize {
    var all: std.ArrayList(usize) = .empty;
    for (members, 0..) |m, i| for (m.paths) |p| if (!reaches.isDocument(p)) {
        try all.append(arena, i);
        break;
    };
    // What only documents could have done, the lints say.
    if (all.items.len == 0) for (members, 0..) |_, i| try all.append(arena, i);
    return all.items;
}

/// "a.b_test.test.a title" -> "a/b_test.zig".
fn testFile(arena: Allocator, name: []const u8) ![]const u8 {
    const file = name[0 .. std.mem.find(u8, name, ".test.") orelse name.len];
    const path = try std.mem.concat(arena, u8, &.{ file, ".zig" });
    std.mem.replaceScalar(u8, path[0..file.len], '.', '/');
    return path;
}

/// "test-verify tests-fetch failure" -> "tests-fetch", "test src-dom 3 pass, 1 fail" -> "src-dom".
/// "kit_html_layout" is a part of the platform's kit, all of which one directory's tests are.
/// Empty where the step names no directory, as one of a single file does.
pub fn suiteOf(step: []const u8) []const u8 {
    var words = std.mem.tokenizeAny(u8, step, " ");
    while (words.next()) |w| for ([_][]const u8{ "tests-", "src-", "tools-", "wpt_runner-", "kit_" }) |top| {
        if (std.mem.startsWith(u8, w, top)) return w;
    };
    return "";
}

/// Whether `path` is the test file `file` of the suite `suite` (`tests-fetch`).
fn isAt(path: []const u8, file: []const u8, suite: []const u8) bool {
    if (!std.mem.endsWith(u8, path, file)) return false;
    if (path.len > file.len and path[path.len - file.len - 1] != '/') return false;
    const dash = std.mem.findScalar(u8, suite, '-') orelse return true;
    // `tests-fetch` is tests/fetch, and `tools-change_times` is tools/change_times.zig.
    return isBelow(path, suite) or (std.mem.startsWith(u8, path, suite[0..dash]) and std.mem.eql(u8, path[@min(dash + 1, path.len)..], file));
}

/// Whether `path` is in the directory that `suite` has its name from: `tests-dom` is
/// tests/dom, `src-raster` is src/picture/raster.
fn isBelow(path: []const u8, suite: []const u8) bool {
    const dash = std.mem.findScalar(u8, suite, '-') orelse return false;
    if (!std.mem.startsWith(u8, path, suite[0..dash]) or path.len <= dash or path[dash] != '/') return false;
    const directory = suite[dash + 1 ..];
    if (std.mem.startsWith(u8, path[dash + 1 ..], directory)) return true;
    if (!std.mem.eql(u8, suite[0..dash], "src")) return false;
    var parts = std.mem.splitScalar(u8, path[dash + 1 ..], '/');
    while (parts.next()) |part| if (std.mem.eql(u8, part, directory)) return true;
    return false;
}

/// The file that a failing test stands in, where one of the members changed that.
pub fn fileOf(arena: Allocator, members: []const Member, failure: Failure) !?[]const u8 {
    const file = try testFile(arena, failure.names[0]);
    const suite = suiteOf(failure.step);
    for (members) |m| for (m.paths) |p| if (isAt(p, file, suite)) return p;
    return null;
}

/// The members of which a file reaches the tests of `suite`.
pub fn reachedBy(arena: Allocator, members: []const Member, suite: []const u8) ![]const usize {
    var out: std.ArrayList(usize) = .empty;
    const dash = std.mem.findScalar(u8, suite, '-') orelse return out.items;
    const directory = suite[dash + 1 ..];
    for (members, 0..) |m, i| for (m.paths) |p| {
        const reached = for (try reaches.testsOf(arena, p)) |d| {
            if (std.mem.eql(u8, d, directory)) break true;
        } else false;
        // The tests in a file of src/x are of what is in src/x.
        if (reached or isBelow(p, suite)) {
            try out.append(arena, i);
            break;
        }
    };
    return out.items;
}

fn addOnce(arena: Allocator, list: *std.ArrayList(usize), i: usize) !void {
    if (std.mem.findScalar(usize, list.items, i) == null) try list.append(arena, i);
}

/// How many trees a search tries at once.
pub const tried_at_once = 4;

/// Which of `suspects` it was, by the trees that main went or would go through: the one
/// with which the check begins to fail. Of two that only fail together that is the later
/// one. `fails` says what the check did on the tree that ends with a member, or null when
/// nobody has tried it. The last suspect's tree is known to fail, and the one before the
/// first of them not to.
pub const Search = union(enum) {
    /// Try the trees that end with these members, side by side.
    try_: []const usize,
    found: usize,

    pub fn next(arena: Allocator, suspects: []const usize, context: *const anyopaque, fails: *const fn (context: *const anyopaque, member: usize) ?bool) !Search {
        // The guilty one is in suspects[from..to].
        var from: usize = 0;
        var to: usize = suspects.len;
        for (suspects[0 .. to - 1], 0..) |member, i| {
            const f = fails(context, member) orelse continue;
            if (f) {
                to = @min(to, i + 1);
            } else if (i < to) from = @max(from, i + 1);
        }
        if (to - from <= 1) return .{ .found = suspects[to - 1] };
        var out: std.ArrayList(usize) = .empty;
        const n = @min(tried_at_once, to - from - 1);
        for (1..n + 1) |k| try out.append(arena, suspects[from + k * (to - from) / (n + 1) - 1]);
        return .{ .try_ = out.items };
    }
};

const testing = std.testing;

fn expectBlame(expected: Blame, members: []const Member, failure: Failure) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualDeep(expected, try blame(arena_state.allocator(), members, failure, .{}));
}

const three = [_]Member{
    .{ .change = "layout", .paths = &.{ "src/platform/kit/html_layout/block.zig", "tests/html/sel_snap_test.zig" } },
    .{ .change = "network", .paths = &.{ "src/fetch/scheduler.zig", "tests/fetch/network_scheduler_test.zig" } },
    .{ .change = "words", .paths = &.{"docs/performance.md"} },
};

test "a failing test is its owner's, or else his who is alone in its area" {
    try expectBlame(.{ .suspects = &.{1}, .by = .file }, &three, .{ .kind = .@"test", .step = "test tests-fetch 24 pass, 1 fail (25 total)", .names = &.{"network_scheduler_test.test.a slot goes on"}, .lines = &.{} });
    // An older test, and one member alone reaches its directory.
    try expectBlame(.{ .suspects = &.{0}, .by = .area }, &three, .{ .kind = .@"test", .step = "test-verify tests-html failure", .names = &.{"old_test.test.x"}, .lines = &.{} });
    try expectBlame(.{ .suspects = &.{}, .by = .area }, &three, .{ .kind = .@"test", .step = "test tests-storage 1 pass, 1 fail (2 total)", .names = &.{"old_test.test.x"}, .lines = &.{} });
    const two = three ++ [_]Member{.{ .change = "dom", .paths = &.{"src/dom/node.zig"} }};
    try expectBlame(.{ .suspects = &.{ 0, 3 }, .by = .area }, &two, .{ .kind = .@"test", .step = "test tests-html 1 pass, 1 fail (2 total)", .names = &.{"old_test.test.x"}, .lines = &.{} });
    // A test in a file of src/, and one of a tool.
    try expectBlame(.{ .suspects = &.{3}, .by = .file }, &two, .{ .kind = .@"test", .step = "test src-dom 1 pass, 1 fail (2 total)", .names = &.{"node.test.x"}, .lines = &.{} });
    try expectBlame(.{ .suspects = &.{0}, .by = .file }, &.{.{ .change = "t", .paths = &.{"tools/change_times.zig"} }}, .{ .kind = .@"test", .step = "test tools-change_times 1 pass, 1 fail (2 total)", .names = &.{"change_times.test.x"}, .lines = &.{} });
    // A suite in src/ has the name of its directory, wherever that is.
    const picture = [_]Member{ .{ .change = "dom", .paths = &.{ "src/dom/scan.zig", "src/dom/root.zig" } }, .{ .change = "raster", .paths = &.{"src/picture/raster/scan.zig"} } };
    try expectBlame(.{ .suspects = &.{1}, .by = .file }, &picture, .{ .kind = .@"test", .step = "test src-raster 1 pass, 1 fail (2 total)", .names = &.{"scan.test.x"}, .lines = &.{} });
    try expectBlame(.{ .suspects = &.{1}, .by = .area }, &picture, .{ .kind = .@"test", .step = "test src-raster 1 pass, 1 fail (2 total)", .names = &.{"old.test.x"}, .lines = &.{} });
    // Another suite has a file of that name.
    try testing.expect(!isAt("tests/dom/a_test.zig", "a_test.zig", "tests-html"));
    try testing.expect(!isAt("tests/dom/ba_test.zig", "a_test.zig", "tests-dom"));
    try testing.expect(isAt("tests/dom/nav/a_test.zig", "nav/a_test.zig", "tests-dom"));
}

test "a file of the web tests and a row of the suite are theirs whose files reach them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const maps: Maps = .{
        .web = "src/fetch/**\tfetch,xhr\tthe network\nsrc/platform/kit/html_layout/**\tcss\tlayout\nsrc/dom/**\t*\teverything\n",
        .rows = "src/fetch/**\tfetch.*\tthe network\nsrc/platform/kit/html_layout/**\tlayout.*\tlayout\n",
    };
    const web: Failure = .{ .kind = .web, .step = "web", .names = &.{"fetch/api/a.any.js"}, .lines = &.{} };
    try testing.expectEqualDeep(Blame{ .suspects = &.{1}, .by = .area }, try blame(arena, &three, web, maps));
    const more = three ++ [_]Member{.{ .change = "dom", .paths = &.{"src/dom/node.zig"} }};
    try testing.expectEqualDeep(Blame{ .suspects = &.{ 1, 3 }, .by = .area }, try blame(arena, &more, web, maps));
    try testing.expectEqualDeep(Blame{ .suspects = &.{0}, .by = .area }, try blame(arena, &three, .{ .kind = .row, .step = "row", .names = &.{"layout.grid"}, .lines = &.{} }, maps));
    // Nobody's file reaches it: whoever changed code.
    try testing.expectEqualDeep(Blame{ .suspects = &.{ 0, 1 }, .by = .nothing }, try blame(arena, &three, .{ .kind = .row, .step = "row", .names = &.{"url.parse"}, .lines = &.{} }, maps));
}

test "a file that does not compile is his who changed it, or what it names; a lint's words name a file" {
    try expectBlame(.{ .suspects = &.{1}, .by = .file }, &three, .{ .kind = .compile, .step = "compile exe x 1 errors", .names = &.{"src/fetch/scheduler.zig"}, .lines = &.{} });
    try expectBlame(.{ .suspects = &.{1}, .by = .file }, &three, .{ .kind = .compile, .step = "compile exe x 1 errors", .names = &.{"src/xhr/xhr.zig"}, .lines = &.{"src/fetch/scheduler.zig:7:1: note: declared here"} });
    try expectBlame(.{ .suspects = &.{0}, .by = .file }, &three, .{ .kind = .step, .step = "run exe lint_inline failure", .lines = &.{"src/platform/kit/html_layout/block.zig: 7 `inline fn` without a reason"} });
    // Nothing says whose it is: anybody's who changed more than words.
    try expectBlame(.{ .suspects = &.{ 0, 1 }, .by = .nothing }, &three, .{ .kind = .step, .step = "run exe x failure", .lines = &.{"error"} });
    try expectBlame(.{ .suspects = &.{0}, .by = .nothing }, three[2..], .{ .kind = .step, .step = "run exe lint_x failure", .lines = &.{"error"} });
}

test "a search names the one with which the check begins to fail, in two steps of ten" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const World = struct {
        /// The tree of a member fails when it has all of these.
        guilty: usize,
        tried: std.AutoArrayHashMapUnmanaged(usize, void) = .empty,

        fn fails(context: *const anyopaque, member: usize) ?bool {
            const self: *const @This() = @ptrCast(@alignCast(context));
            return if (self.tried.contains(member)) member >= self.guilty else null;
        }

        fn run(self: *@This(), a: Allocator, suspects: []const usize) !struct { usize, usize } {
            var steps: usize = 0;
            while (true) switch (try Search.next(a, suspects, self, fails)) {
                .try_ => |members| {
                    steps += 1;
                    for (members) |m| {
                        try testing.expect(std.mem.findScalar(usize, suspects[0 .. suspects.len - 1], m) != null);
                        try testing.expect(!self.tried.contains(m));
                        try self.tried.put(a, m, {});
                    }
                },
                .found => |m| return .{ m, steps },
            };
        }
    };
    const ten = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    for (ten) |guilty| {
        var world: World = .{ .guilty = guilty };
        const found, const steps = try world.run(arena, &ten);
        try testing.expectEqual(guilty, found);
        try testing.expect(steps <= 2);
    }
    // Some of the members only: 4 changed nothing that the check reads.
    var some: World = .{ .guilty = 5 };
    try testing.expectEqual(5, (try some.run(arena, &.{ 1, 5, 8 }))[0]);
    var alone: World = .{ .guilty = 7 };
    const found, const steps = try alone.run(arena, &.{7});
    try testing.expectEqual(7, found);
    try testing.expectEqual(0, steps);
}
