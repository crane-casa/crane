//! What a job's log says: at which commit it ran, how it ended, and what failed, in
//! as few lines as somebody needs who has to repair it (GitHub #2177, #2179).
//!
//! A `zig build` prints a block for each of its steps that said something: what the
//! step's program wrote, the step's place in the build as a tree, what the test
//! launcher or the compiler reported, and at its end `failed command:`. The last line
//! of the tree says how the step ended; `stderr` alone is no failure.

const std = @import("std");
const change_times = @import("change_times");
const Allocator = std.mem.Allocator;

pub const Job = change_times.Job;
pub const parseJob = change_times.parseJob;

/// The commit that the job says it had, or null when it never began: the machine was
/// closed, or nobody reached it.
pub fn beganAt(log: []const u8) ?[]const u8 {
    const head = "\ncrane-remote: tree ";
    const from = if (std.mem.startsWith(u8, log, head[1..])) head.len - 1 else (std.mem.findLast(u8, log, head) orelse return null) + head.len;
    const end = std.mem.findAnyPos(u8, log, from, " \n") orelse log.len;
    return log[from..end];
}

pub const Kind = enum {
    /// The compiler refused a file.
    compile,
    /// A test failed, once or in one of its repetitions.
    @"test",
    /// Another program of the build failed: a lint, a check, a linker.
    step,
    /// The job ended with a fault that no block of its log explains.
    unexplained,
};

pub const Failure = struct {
    kind: Kind,
    /// The step, as the build names it: `test tests-html`, `run exe lint_sorts`.
    step: []const u8,
    /// The tests or the files that failed.
    names: []const []const u8 = &.{},
    /// What to read, without what only repeats it.
    lines: []const []const u8,
};

/// A failing test says no more than this, and a step.
const lines_of_a_test = 14;
const lines_of_a_step = 24;

pub fn failures(arena: Allocator, log: []const u8, exit: ?u8) ![]const Failure {
    var out: std.ArrayList(Failure) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var block: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const ends = std.mem.startsWith(u8, line, "failed command:") or std.mem.startsWith(u8, line, "Build Summary:");
        if (!ends) {
            if (!std.mem.startsWith(u8, line, "crane-remote:")) try block.append(arena, line);
            continue;
        }
        if (try ofBlock(arena, block.items)) |f| {
            // One mistake stops the compile of every program that has the file.
            const key = try std.mem.join(arena, "\n", if (f.kind == .compile) f.lines else f.names);
            if (key.len == 0 or !(try seen.getOrPut(arena, key)).found_existing) try out.append(arena, f);
        }
        block.clearRetainingCapacity();
    }
    if (out.items.len == 0 and exit != 0) try out.append(arena, try unexplained(arena, log));
    return out.items;
}

/// A job that failed, and whose log has no block that says so: only a part of it was
/// kept, or no `zig build` ran. The errors in it, or its last lines.
fn unexplained(arena: Allocator, log: []const u8) !Failure {
    var names: std.ArrayList([]const u8) = .empty;
    var kept: std.ArrayList([]const u8) = .empty;
    var kind: Kind = .unexplained;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        if (failingTest(line)) |name| {
            kind = .@"test";
            try addOnce(arena, &names, name);
        } else if (fileOfError(line)) |file| {
            if (kind == .unexplained) kind = .compile;
            try addOnce(arena, &names, file);
        } else if (!std.mem.startsWith(u8, line, "error: ")) continue;
        if (kept.items.len < lines_of_a_step) try kept.append(arena, line);
    }
    if (kept.items.len == 0) {
        var back = std.mem.splitBackwardsScalar(u8, log, '\n');
        while (back.next()) |line| {
            if (line.len == 0 or std.mem.startsWith(u8, line, "failed command:")) continue;
            try kept.append(arena, line);
            if (kept.items.len == lines_of_a_step) break;
        }
        std.mem.reverse([]const u8, kept.items);
    }
    return .{ .kind = kind, .step = "the job", .names = names.items, .lines = kept.items };
}

fn ofBlock(arena: Allocator, block: []const []const u8) !?Failure {
    // The tree: a step's name in the first column, and the steps that need it below, each one further in.
    const branch = for (block, 0..) |line, i| {
        if (std.mem.startsWith(u8, line, "+- ")) break i;
    } else return null;
    var leaf = branch;
    while (leaf + 1 < block.len and std.mem.startsWith(u8, std.mem.trimStart(u8, block[leaf + 1], " |"), "+- ")) leaf += 1;
    const said = std.mem.trimStart(u8, block[leaf], " |+-");
    const compiling = endsWithCount(said, " errors");
    const failing = compiling or std.mem.endsWith(u8, said, " failure") or std.mem.find(u8, said, " fail") != null or
        std.mem.find(u8, said, " crash") != null or std.mem.find(u8, said, " timeout") != null or std.mem.find(u8, said, " leak") != null;
    if (!failing) return null;

    const before = block[0 .. branch - @min(branch, 1)];
    const after = block[leaf + 1 ..];
    var names: std.ArrayList([]const u8) = .empty;
    var kept: std.ArrayList([]const u8) = .empty;
    if (compiling) {
        for (after) |line| {
            if (std.mem.startsWith(u8, line, "error: ") or std.mem.startsWith(u8, line, "referenced by:")) break;
            if (fileOfError(line)) |file| try addOnce(arena, &names, file);
            if (kept.items.len < lines_of_a_step) try kept.append(arena, line);
        }
        return .{ .kind = .compile, .step = said, .names = names.items, .lines = kept.items };
    }
    var of_test: ?usize = null;
    for ([_][]const []const u8{ before, after }) |part| for (part) |line| {
        if (failingTest(line)) |name| {
            try addOnce(arena, &names, name);
            of_test = 0;
        } else if (line.len == 0 or line[0] != ' ') of_test = null;
        // The launcher's own words about a filtered run stand among those of the test.
        if (std.mem.find(u8, line, "--slow names no test") != null) continue;
        if (of_test) |n| {
            if (n < lines_of_a_test) try kept.append(arena, line);
            of_test = n + 1;
        }
    };
    if (names.items.len > 0) return .{ .kind = .@"test", .step = said, .names = names.items, .lines = kept.items };
    // A lint's words stand before its place in the build, behind those of other lints that found nothing.
    const from = before.len - @min(before.len, lines_of_a_step);
    for (before[from..]) |line| if (line.len > 0 and !isQuietLint(line)) try kept.append(arena, line);
    for (after) |line| if (line.len > 0 and kept.items.len < 2 * lines_of_a_step) try kept.append(arena, line);
    return .{ .kind = .step, .step = said, .lines = kept.items };
}

/// "compile test debug native 3 errors".
fn endsWithCount(said: []const u8, what: []const u8) bool {
    if (!std.mem.endsWith(u8, said, what)) return false;
    return said.len > what.len and std.ascii.isDigit(said[said.len - what.len - 1]);
}

/// "error: '<name>' failed:" and "VERIFY FAIL <name>: batched 9/10 in one process, alone 5/5".
fn failingTest(line: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, line, "error: '")) {
        const rest = line["error: '".len..];
        const end = std.mem.findLast(u8, rest, "' failed:") orelse std.mem.findLast(u8, rest, "' ") orelse return null;
        // A test's name says its file; "error: 'zig build' compiles" is another matter.
        return if (std.mem.find(u8, rest[0..end], "test.") != null) rest[0..end] else null;
    }
    if (std.mem.startsWith(u8, line, "VERIFY FAIL ")) {
        const rest = line["VERIFY FAIL ".len..];
        return rest[0 .. std.mem.findLast(u8, rest, ": batched ") orelse return null];
    }
    return null;
}

/// "src/dom/x.zig:181:26: error: ..." -> "src/dom/x.zig". The file of a note is not the one that is wrong.
pub fn fileOfError(line: []const u8) ?[]const u8 {
    const at = std.mem.find(u8, line, ": error: ") orelse return null;
    var place = std.mem.splitScalar(u8, line[0..at], ':');
    const file = place.next() orelse return null;
    _ = std.fmt.parseInt(u32, place.next() orelse return null, 10) catch return null;
    _ = std.fmt.parseInt(u32, place.next() orelse return null, 10) catch return null;
    return inRepository(file);
}

/// The path in the repository of a file that a host names from its root.
fn inRepository(path: []const u8) []const u8 {
    if (!std.fs.path.isAbsolute(path)) return path;
    for ([_][]const u8{ "/src/", "/tests/", "/tools/", "/bindings/", "/examples/" }) |dir| {
        if (std.mem.find(u8, path, dir)) |i| return path[i + 1 ..];
    }
    return path;
}

fn isQuietLint(line: []const u8) bool {
    return (std.mem.startsWith(u8, line, "lint-") and
        (std.mem.find(u8, line, ": 0 ") != null or std.mem.find(u8, line, "none above") != null or std.mem.find(u8, line, ": every ") != null or std.mem.find(u8, line, ": no ") != null or std.mem.find(u8, line, "as recorded") != null)) or
        std.mem.find(u8, line, "matches a ") != null;
}

fn addOnce(arena: Allocator, names: *std.ArrayList([]const u8), name: []const u8) !void {
    for (names.items) |n| if (std.mem.eql(u8, n, name)) return;
    try names.append(arena, name);
}

/// No job says more than this, whatever failed.
const lines_of_a_job = 60;

pub fn write(w: *std.Io.Writer, found: []const Failure) !void {
    var left: usize = lines_of_a_job;
    for (found, 0..) |f, i| {
        if (left == 0) {
            try w.print("  and {d} more\n", .{found.len - i});
            break;
        }
        try w.print("{s}\n", .{f.step});
        for (f.lines[0..@min(left, f.lines.len)]) |l| try w.print("  {s}\n", .{l[0..@min(l.len, 300)]});
        left -= @min(left, f.lines.len);
    }
    try w.flush();
}

/// The tests that a log says passed in every one of their repetitions, by name (verify mode).
pub fn verified(arena: Allocator, log: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "VERIFY PASS ")) continue;
        const rest = line["VERIFY PASS ".len..];
        try addOnce(arena, &out, rest[0 .. std.mem.findLast(u8, rest, ": batched ") orelse continue]);
    }
    return out.items;
}

const testing = std.testing;

fn expectNames(expected: []const []const u8, found: []const []const u8) !void {
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |e, f| try testing.expectEqualStrings(e, f);
}

test "a failing test: its name, what it said, and nothing of the tests that passed" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const found = try failures(arena,
        \\crane-remote: tree 9da9b85fafac880ff425ca0685d50eaed3fa56df clean
        \\test
        \\+- test tools-build_probe stderr
        \\test_launcher: tools-build_probe: seed 0x7ac5, batch 10: PASS 9 SKIP 0 FAIL 0; wall 0.5 s
        \\failed command: cd . && /c/o/3e8/test_launcher /c/o/f88/test --name=tools-build_probe
        \\
        \\test-launch
        \\+- test network_scheduler_test 24 pass, 1 fail (25 total)
        \\test_launcher: network_scheduler_test: seed 0xc3be, batch 10: PASS 24 SKIP 0 FAIL 1; wall 181.1 s
        \\  replay: test_launcher /c/o/ce4/network_scheduler_test --seed=0xc3be --batch=10
        \\error: 'network_scheduler_test.test.a slot goes to the next one, and isn't lost' failed:
        \\       FAIL network_scheduler_test.test.a slot goes to the next one, and isn't lost (first run: fail; alone: fail fail)
        \\       gave up after 60000 ms (the give-up limit) waiting for a transfer
        \\
        \\failed command: cd . && /c/o/d7a/test_launcher /c/o/ce4/network_scheduler_test
        \\
        \\Build Summary: 145/147 steps succeeded (1 failed); 24/25 tests passed (1 failed)
        \\crane-remote: exit 1 at 3:51 PM ET 2026-12-28
        \\
    , 1);
    try testing.expectEqual(1, found.len);
    try testing.expectEqual(.@"test", found[0].kind);
    try testing.expectEqualStrings("test network_scheduler_test 24 pass, 1 fail (25 total)", found[0].step);
    try expectNames(&.{"network_scheduler_test.test.a slot goes to the next one, and isn't lost"}, found[0].names);
    try testing.expectEqual(3, found[0].lines.len);
    try testing.expect(std.mem.endsWith(u8, found[0].lines[2], "waiting for a transfer"));
}

test "a repeated test: the one that failed, with its counts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const log =
        \\VERIFY PASS wrap1_test.test.a cache: batched 10/10 in one process, alone 5/5
        \\VERIFY PASS wrap1_test.test.a pool: of records: batched 10/10 in one process, alone 5/5
        \\VERIFY FAIL wrap1_test.test.the pool gives its memory back: batched 9/10 in one process, alone 5/5
        \\       first bad run: fail, 3 allocations left
        \\test_launcher: tests-v8: verify: 2 of 3 tests PASS, 1 FAIL; 51 processes
        \\test-verify
        \\+- verify tests-v8 failure
        \\error: process exited with code 1
        \\failed command: cd . && /c/o/ce4/test_launcher
        \\
    ;
    const found = try failures(arena, log, 1);
    try testing.expectEqual(1, found.len);
    try testing.expectEqual(.@"test", found[0].kind);
    try expectNames(&.{"wrap1_test.test.the pool gives its memory back"}, found[0].names);
    try expectNames(&.{ "VERIFY FAIL wrap1_test.test.the pool gives its memory back: batched 9/10 in one process, alone 5/5", "       first bad run: fail, 3 allocations left" }, found[0].lines);
    try expectNames(&.{ "wrap1_test.test.a cache", "wrap1_test.test.a pool: of records" }, try verified(arena, log));
}

test "a file that does not compile is one failure, however many programs have it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one =
        \\test
        \\+- test bugs808_dictionary_event_test
        \\   +- run exe snapshot_generator (crane_snapshot.bin)
        \\      +- compile exe snapshot_generator debug native 1 errors
        \\src/webidl/impls/CapturedMouseEvent.zig:24:11: error: redeclaration of local constant 'x'
        \\    const x, const y = if (eventInitDict.was_passed)
        \\          ^
        \\src/webidl/impls/MouseEvent.zig:22:11: note: previous declaration here
        \\error: 1 compilation errors
        \\failed command: /t/zig build-exe @/c/args/9f8
        \\
        \\
    ;
    const found = try failures(arena, one ++ one, 1);
    try testing.expectEqual(1, found.len);
    try testing.expectEqual(.compile, found[0].kind);
    try expectNames(&.{"src/webidl/impls/CapturedMouseEvent.zig"}, found[0].names);
    try testing.expectEqual(4, found[0].lines.len);
    try testing.expectEqualStrings("tools/x.zig", fileOfError("/home/x/crane-work/y/tools/x.zig:7:35: error: expected type").?);
    try testing.expectEqual(null, fileOfError("error: 1 compilation errors"));
}

test "a lint that failed says what it found, without the others that found nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const found = try failures(arena,
        \\lint-test-inputs: 0 undeclared runtime file reads in tests/.
        \\lint-invariants: 62 std.debug.assert + 69 unreachable left in src/, none above the baseline.
        \\src/platform/kit/html_layout/block.zig: 7 `inline fn` without a reason, and the baseline has 5
        \\lint-inline: a function that is inline for its speed alone is `callconv(hot)`
        \\test
        \\+- lints
        \\   +- run exe lint_inline failure
        \\error: process exited with code 1
        \\failed command: cd . && /c/o/0ad/lint_inline
        \\
    , 1);
    try testing.expectEqual(1, found.len);
    try testing.expectEqual(.step, found[0].kind);
    try testing.expectEqualStrings("run exe lint_inline failure", found[0].step);
    try testing.expectEqual(3, found[0].lines.len);
    try testing.expect(std.mem.startsWith(u8, found[0].lines[0], "src/platform/kit/html_layout/block.zig: 7"));
}

test "a job that ended without a word of its build shows its last lines, and a green one nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const log = "one\n\ntwo\ncrane-remote: exit 137 at 3:51 PM ET 2026-12-28\n";
    const found = try failures(arena, log, 137);
    try testing.expectEqual(1, found.len);
    try testing.expectEqual(.unexplained, found[0].kind);
    try testing.expectEqual(3, found[0].lines.len);
    // Of this one somebody kept a part only.
    const part = try failures(arena, "error: 'a_test.test.one' failed:\nsrc/x.zig:3:4: error: no\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n", 1);
    try testing.expectEqual(.@"test", part[0].kind);
    try expectNames(&.{ "a_test.test.one", "src/x.zig" }, part[0].names);
    try testing.expectEqual(2, part[0].lines.len);
    try testing.expectEqual(0, (try failures(arena, "Build Summary: 9/9 steps succeeded\ncrane-remote: exit 0 at 3:51 PM ET 2026-12-28\n", 0)).len);
    try testing.expectEqual(null, beganAt("crane-pool: x's home is CLOSED for a timed window\n"));
    try testing.expectEqualStrings("9da9", beganAt("placed\ncrane-remote: tree 9da9 clean\nx\n").?);
    try testing.expectEqualStrings("9da9", beganAt("crane-remote: tree 9da9").?);
    // Cut off: nobody knows how it ended.
    try testing.expectEqual(1, (try failures(arena, "half\n", null)).len);
}
