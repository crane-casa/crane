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

/// Whether the machine that the job says it had is one of `system`. One that names none is not asked.
pub fn ranOn(log: []const u8, system: []const u8) bool {
    const head = "crane-remote: host ";
    var lines = std.mem.tokenizeScalar(u8, log, '\n');
    while (lines.next()) |line| {
        const at = std.mem.find(u8, line, " os ") orelse continue;
        if (!std.mem.startsWith(u8, line, head) or at < head.len) continue;
        const says = line[at + " os ".len ..];
        // Both kinds of Linux say the same.
        return std.mem.startsWith(u8, system, says[0 .. std.mem.findScalar(u8, says, ' ') orelse says.len]);
    }
    return true;
}

/// Where a job was and how its time went, as its log tells it.
pub const Course = struct {
    host: []const u8,
    /// How long it waited for a place there, in seconds.
    waited: u32,
    began: i64,
    /// Null where the log has no end.
    ended: ?i64,
    /// How many compilers the machine let it have at once.
    at_once: ?u32,
};

pub fn courseOf(log: []const u8) ?Course {
    // "linux-2 os linux mirror x job 1 at 12:10 AM ET 2026-12-29"
    const line = change_times.lineAfter(log, "crane-remote: host ") orelse return null;
    const at = std.mem.findLast(u8, line, " at ") orelse return null;
    var waited: u32 = 0;
    var placed: usize = 0;
    // Whoever is sent elsewhere waits once more.
    while (std.mem.findPos(u8, log, placed, "; waited ")) |i| {
        placed = i + "; waited ".len;
        waited += std.fmt.parseInt(u32, log[placed .. std.mem.findScalarPos(u8, log, placed, 's') orelse log.len], 10) catch 0;
    }
    const memory = change_times.lineAfter(log, "crane-remote: memory: ") orelse "";
    const at_once = if (std.mem.find(u8, memory, " from the zig shim")) |end| if (std.mem.findLast(u8, memory[0..end], "-j")) |i| std.fmt.parseInt(u32, memory[i + 2 .. end], 10) catch null else null else null;
    return .{
        .host = line[0 .. std.mem.findScalar(u8, line, ' ') orelse line.len],
        .waited = waited,
        .began = change_times.timeOf(line[at + " at ".len ..]) orelse return null,
        .ended = if (parseJob(log)) |job| job.ended else |_| null,
        .at_once = at_once,
    };
}

pub const Kind = enum {
    /// The compiler refused a file.
    compile,
    /// A test failed, once or in one of its repetitions.
    @"test",
    /// Another program of the build failed: a lint, a check, a linker.
    step,
    /// A file of the web tests has lost something that it had (`lander: web <file>`).
    web,
    /// A row of the performance suite is over its bar (`lander: row <workload> <measure>`).
    row,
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

    /// Whether it says what is lost or fails: a test, a file of the web tests, a row, a file that does not compile.
    pub fn isNamed(self: *const Failure) bool {
        return self.names.len > 0 and switch (self.kind) {
            .compile, .@"test", .web, .row => true,
            .step, .unexplained => false,
        };
    }
};

/// A step with several failing tests as one failure for each, with what that test said.
pub fn apart(arena: Allocator, failure: Failure) ![]const Failure {
    if (failure.kind != .@"test" or failure.names.len < 2) return arena.dupe(Failure, &.{failure});
    const out = try arena.alloc(Failure, failure.names.len);
    for (failure.names, out) |*name, *one| {
        var from: usize = failure.lines.len;
        var to: usize = failure.lines.len;
        for (failure.lines, 0..) |line, i| if (failingTest(line)) |n| {
            if (std.mem.eql(u8, n, name.*)) {
                from = @min(from, i);
            } else if (i > from and to == failure.lines.len) to = i;
        };
        one.* = .{ .kind = .@"test", .step = failure.step, .names = name[0..1], .lines = failure.lines[from..to] };
    }
    return out;
}

/// The tests of a log that the launcher asked again and again after they had failed once
/// (`-Dlaunch-chance-runs`), and that passed every time, each with what it said; and the web
/// tests of which a program says the same.
pub fn chances(arena: Allocator, log: []const u8) ![]const Failure {
    var out: std.ArrayList(Failure) = .empty;
    var step: []const u8 = "";
    var said: std.ArrayList([]const u8) = .empty;
    var name: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const next = chanceTest(line);
        const ends = next != null or std.mem.startsWith(u8, line, "test_launcher: ") or std.mem.startsWith(u8, line, "+- ") or std.mem.startsWith(u8, line, "failed command:");
        if (ends) {
            if (name) |n| try out.append(arena, .{ .kind = .@"test", .step = step, .names = try arena.dupe([]const u8, &.{n}), .lines = try said.toOwnedSlice(arena) });
            name = next;
        }
        if (std.mem.startsWith(u8, line, "+- ")) step = line["+- ".len..];
        // What a test prints is not its verdict: no more than somebody reads.
        if (name != null and said.items.len < 30) try said.append(arena, line);
    }
    // A program's own word for a web test, "chance: <file> <what>", as often as it says it.
    var files: std.array_hash_map.String(std.ArrayList([]const u8)) = .empty;
    lines.reset();
    while (lines.next()) |line| if (std.mem.cutPrefix(u8, line, "chance: ")) |what| {
        const lines_of = try files.getOrPutValue(arena, what[0 .. std.mem.findScalar(u8, what, ' ') orelse what.len], .empty);
        try lines_of.value_ptr.append(arena, what);
    };
    for (files.keys(), files.values()) |file, what| try out.append(arena, .{ .kind = .web, .step = "web", .names = try arena.dupe([]const u8, &.{file}), .lines = what.items });
    return out.items;
}

/// "CHANCE x_test.test.name (first run: fail, ..." -> "x_test.test.name".
fn chanceTest(line: []const u8) ?[]const u8 {
    const rest = std.mem.cutPrefix(u8, line, "CHANCE ") orelse return null;
    return rest[0 .. std.mem.findLast(u8, rest, " (first run: ") orelse return null];
}

/// The seed with which a test failed, where its launcher says it.
pub fn seedOf(failure: Failure) ?[]const u8 {
    for (failure.lines) |line| {
        // "  its seed: 0x5a3bf37e" stands below "VERIFY FAIL <test>". On January 1, 2027 a page that fails each time with its seed was asked for
        // with three others, and landed as chance.
        const at = for ([_][]const u8{ ", seed 0x", "  its seed: 0x" }) |w| {
            if (std.mem.find(u8, line, w)) |at| break at + w.len - "0x".len;
        } else continue;
        return line[at .. std.mem.findAnyPos(u8, line, at, ";)") orelse line.len];
    }
    return null;
}

/// The runs of a repeated test behind `words`, which say that none of them passed.
fn failedRuns(line: []const u8, words: []const u8) ?usize {
    const at = (std.mem.find(u8, line, words) orelse return null) + words.len;
    const end = std.mem.findNonePos(u8, line, at, "0123456789") orelse line.len;
    return std.fmt.parseInt(usize, line[at..end], 10) catch null;
}

/// Whether the launcher ran a test again alone and it never passed: "(first run: fail, ...; alone: fail fail)",
/// or, of one that it repeated, "batched 0/10 in one process, alone 0/5".
pub fn failedEachTime(failure: Failure) bool {
    for (failure.lines) |line| {
        if (std.mem.find(u8, line, "VERIFY FAIL ") != null) return (failedRuns(line, ": batched 0/") orelse continue) + (failedRuns(line, ", alone 0/") orelse continue) >= 3;
        const at = (std.mem.find(u8, line, "; alone: ") orelse continue) + "; alone: ".len;
        var n: usize = 0;
        var words = std.mem.tokenizeScalar(u8, line[at .. std.mem.findAnyPos(u8, line, at, ";)") orelse line.len], ' ');
        while (words.next()) |w| {
            if (std.mem.eql(u8, w, "pass")) return false;
            n += 1;
        }
        return n >= 2;
    }
    return false;
}

/// Whether a test failed with the words that have an issue, whatever the test: a line of `known.txt` with `»words«` in the place of the test's name.
/// A random page that meets a bug of main's fails each time with its seed, and another test meets it in another run (GitHub #2634). Each failure of the
/// test has to say them, so one that fails in two ways is no known one.
pub fn saysKnown(name: []const u8, failure: Failure) bool {
    const words = std.mem.cutSuffix(u8, std.mem.cutPrefix(u8, name, "»") orelse return false, "«") orelse return false;
    if (words.len == 0 or failure.kind != .@"test" or failure.names.len != 1) return false;
    var said: usize = 0;
    var ends: usize = 0;
    for (failure.lines) |line| {
        said += @intFromBool(std.mem.find(u8, line, words) != null);
        ends += @intFromBool(std.mem.find(u8, line, " panic: ") != null);
    }
    return said > 0 and said >= ends;
}

/// Whether it is one test that failed once and then passed each time that the launcher ran it alone:
/// "FLAKY <test> (first run: timeout, ...; alone: pass pass)".
pub fn passedAlone(failure: Failure) bool {
    if (failure.kind != .@"test" or failure.names.len != 1) return false;
    for (failure.lines) |line| {
        if (!std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "FLAKY ")) continue;
        const at = (std.mem.find(u8, line, "; alone: ") orelse continue) + "; alone: ".len;
        var words = std.mem.tokenizeScalar(u8, line[at .. std.mem.findAnyPos(u8, line, at, ";)") orelse line.len], ' ');
        var n: usize = 0;
        while (words.next()) |w| : (n += 1) if (!std.mem.eql(u8, w, "pass")) return false;
        return n > 0;
    }
    return false;
}

/// Whether a test of it came to no end in the time that it had.
pub fn hasNoEnd(failure: Failure) bool {
    for (failure.lines) |line| if (std.mem.find(u8, line, "(first run: timeout") != null) return true;
    return false;
}

/// The seconds that a test took at the most, by the log of a run of its whole program: the launcher
/// names the ten slowest of those that took over ten seconds. Null where the program did not run.
pub fn mostSeconds(log: []const u8, step: []const u8, name: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| if (ranIn(line, step)) {
        var most: u64 = 10;
        while (lines.next()) |after| {
            const said = std.mem.cutPrefix(u8, after, "  slow: ") orelse if (std.mem.startsWith(u8, after, "  ")) continue else return 10;
            if (std.mem.startsWith(u8, said, "and ")) return most;
            const seconds, const slow = std.mem.cut(u8, said, " s: ") orelse continue;
            most = @intFromFloat(@ceil(std.fmt.parseFloat(f64, seconds) catch continue));
            if (std.mem.eql(u8, slow, name)) return most;
        }
        return 10;
    };
    return null;
}

/// Whether a test ended its process or left memory behind. Such a fault is never one of
/// the machine's, however seldom it comes.
pub fn isNeverChance(failure: Failure) bool {
    for (failure.lines) |line| for ([_][]const u8{ "(first run: crash", "(first run: leak", "(first run: race" }) |word| {
        if (std.mem.find(u8, line, word) != null) return true;
    } else if (std.mem.find(u8, line, "  first failure: ") != null) {
        for ([_][]const u8{ ": crash", ": leak", ": race" }) |end| if (std.mem.endsWith(u8, line, end)) return true;
    };
    return false;
}

/// Whether one of the integrator's programs says that the browser ended or that its checked build
/// found a fault of memory: "lander: web <file> crashed", "...; the fault-finding build: ...".
pub fn isCrash(failure: Failure) bool {
    for (failure.lines) |line| for ([_][]const u8{ " crashed", "the fault-finding build" }) |word| {
        if (std.mem.find(u8, line, word) != null) return true;
    };
    return false;
}

/// How often a program of tests ran, by the launcher's own line for each run, with at least
/// `tests` of them neither left out nor skipped. What the build answers from its cache has no
/// such line. Of several programs the one that ran most often.
pub fn runsOf(log: []const u8, tests: usize) usize {
    var most: usize = 0;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| if (programOf(line, tests)) |program| {
        var n: usize = 0;
        var all = std.mem.splitScalar(u8, log, '\n');
        while (all.next()) |other| if (programOf(other, tests)) |p| {
            if (std.mem.eql(u8, p, program)) n += 1;
        };
        most = @max(most, n);
    };
    return most;
}

/// Whether the program that a step of tests is named after ran some of its tests.
pub fn ranIn(log: []const u8, step: []const u8) bool {
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| if (programOf(line, 1)) |program| {
        var words = std.mem.tokenizeScalar(u8, step, ' ');
        while (words.next()) |word| if (std.mem.eql(u8, word, program)) return true;
    };
    return false;
}

/// "test_launcher: tests-dom: ...: PASS 3 SKIP 0 FAIL 0 ...; wall 1 s" -> "tests-dom", where so many tests ran.
fn programOf(line: []const u8, tests: usize) ?[]const u8 {
    const rest = std.mem.cutPrefix(u8, line, "test_launcher: ") orelse return null;
    const from = std.mem.find(u8, rest, ": PASS ") orelse return null;
    const said = rest[from + 2 .. std.mem.findScalarPos(u8, rest, from, ';') orelse rest.len];
    var ran: usize = 0;
    var words = std.mem.tokenizeScalar(u8, said, ' ');
    while (words.next()) |word| {
        const n = std.fmt.parseInt(usize, words.next() orelse break, 10) catch return null;
        for ([_][]const u8{ "PASS", "FAIL", "ORDER-DEPENDENT", "FLAKY", "CHANCE" }) |w| if (std.mem.eql(u8, w, word)) {
            ran += n;
        };
    }
    return if (ran >= @max(tests, 1)) rest[0 .. std.mem.findScalar(u8, rest, ':') orelse return null] else null;
}

/// A failing test says no more than this, and a step.
const lines_of_a_test = 14;
const lines_of_a_step = 24;

pub fn failures(arena: Allocator, log: []const u8, exit: ?u8) ![]const Failure {
    // What says that it passed has passed, whatever its programs wrote.
    if (exit == 0) return &.{};
    var out: std.ArrayList(Failure) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var block: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (programSaid(line)) |f| {
            try out.append(arena, .{ .kind = f[0], .step = @tagName(f[0]), .names = try arena.dupe([]const u8, &.{f[1]}), .lines = try arena.dupe([]const u8, &.{line}) });
            continue;
        }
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
    if (out.items.len == 0) try out.append(arena, try unexplained(arena, log));
    return out.items;
}

/// What one of the integrator's programs found: "lander: web <file> ...", "lander: row <workload> <measure> ...".
fn programSaid(line: []const u8) ?struct { Kind, []const u8 } {
    const rest = std.mem.cutPrefix(u8, line, "lander: ") orelse return null;
    const word, const behind = std.mem.cutScalar(u8, rest, ' ') orelse return null;
    const kind: Kind = if (std.mem.eql(u8, word, "web")) .web else if (std.mem.eql(u8, word, "row")) .row else return null;
    const name = behind[0 .. std.mem.findScalar(u8, behind, ' ') orelse behind.len];
    return if (name.len > 0) .{ kind, name } else null;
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
    const words = std.mem.trimStart(u8, block[leaf], " |+-");
    const compiling = endsWithCount(words, " errors");
    const failing = compiling or std.mem.endsWith(u8, words, " failure") or for ([_][]const u8{ " fail", " crash", " timeout", " leak" }) |what| {
        if (hasCount(words, what)) break true;
    } else false;
    if (!failing) return null;

    const before = block[0 .. branch - @min(branch, 1)];
    const after = block[leaf + 1 ..];
    var names: std.ArrayList([]const u8) = .empty;
    var kept: std.ArrayList([]const u8) = .empty;
    // A large program is looked through by a step of its own, and made in parts from what that says.
    if (compiling or std.mem.startsWith(u8, words, "analyse ")) {
        for (after) |line| {
            if (std.mem.startsWith(u8, line, "error: ") or std.mem.startsWith(u8, line, "referenced by:")) break;
            if (fileOfError(line)) |file| try addOnce(arena, &names, file);
            if (kept.items.len < lines_of_a_step) try kept.append(arena, line);
        }
        if (compiling or names.items.len > 0) return .{ .kind = .compile, .step = words, .names = names.items, .lines = kept.items };
        kept.clearRetainingCapacity();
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
    if (names.items.len > 0) return .{ .kind = .@"test", .step = words, .names = names.items, .lines = kept.items };
    // A lint's words stand before its place in the build, behind those of other lints that found nothing.
    const from = before.len - @min(before.len, lines_of_a_step);
    for (before[from..]) |line| if (line.len > 0 and !isQuietLint(line)) try kept.append(arena, line);
    for (after) |line| if (line.len > 0 and kept.items.len < 2 * lines_of_a_step) try kept.append(arena, line);
    return .{ .kind = .step, .step = words, .lines = kept.items };
}

/// "compile test debug native 3 errors".
fn endsWithCount(said: []const u8, what: []const u8) bool {
    if (!std.mem.endsWith(u8, said, what)) return false;
    return said.len > what.len and std.ascii.isDigit(said[said.len - what.len - 1]);
}

/// "test tests-dom 3 pass, 1 crash (4 total)": a number stands before the word, and it may be a part of a name.
fn hasCount(words: []const u8, what: []const u8) bool {
    var from: usize = 0;
    while (std.mem.findPos(u8, words, from, what)) |at| : (from = at + 1) if (at > 0 and std.ascii.isDigit(words[at - 1])) return true;
    return false;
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

test "a step whose name has a word for a failure in it has not failed" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const log =
        \\test
        \\+- test crashtest-execution stderr
        \\test_launcher: crashtest-execution: seed 0xed76, batch 10: PASS 28 SKIP 0 FAIL 0; wall 2.5 s
        \\failed command: cd . && /c/o/3e8/test_launcher
        \\
        \\test
        \\+- test tests-dom 3 pass, 1 crash (4 total)
        \\error: 'a_test.test.b' failed:
        \\failed command: x
        \\
    ;
    const found = try failures(arena, log, 1);
    try testing.expectEqual(1, found.len);
    try testing.expectEqualStrings("test tests-dom 3 pass, 1 crash (4 total)", found[0].step);
    try testing.expectEqual(0, (try failures(arena, log, 0)).len);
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

test "several failing tests of one step, each with its own words, and which of them is never chance" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const log =
        \\test
        \\+- test tests-dom 3 pass, 1 fail, 1 crash (5 total)
        \\test_launcher: tests-dom: seed 0x1, batch 1: PASS 3 SKIP 0 FAIL 2; wall 1 s
        \\error: 'a_test.test.one' failed:
        \\       FAIL a_test.test.one (first run: fail, batch 0 position 0, seed 0x1; alone: pass pass)
        \\       expected 1
        \\error: 'b_test.test.two' failed:
        \\       FAIL b_test.test.two (first run: crash, batch 0 position 0, seed 0x1; alone: pass pass)
        \\failed command: x
        \\
    ;
    const found = try failures(arena, log, 1);
    try testing.expectEqual(1, found.len);
    const each = try apart(arena, found[0]);
    try testing.expectEqual(2, each.len);
    try expectNames(&.{"a_test.test.one"}, each[0].names);
    try testing.expectEqual(3, each[0].lines.len);
    try testing.expectEqual(2, each[1].lines.len);
    try testing.expect(!isNeverChance(each[0]));
    try testing.expect(isNeverChance(each[1]));
    try testing.expect(isNeverChance(.{ .kind = .@"test", .step = "", .lines = &.{"  first failure: alone run 5: leak"} }));
    try testing.expectEqual(1, runsOf(log, 5));
    try testing.expectEqual(0, runsOf(log, 6));
    try testing.expectEqual(0, runsOf("Build Summary: 48/48 steps succeeded\ntest_launcher: src-x: filter y: no test of 41 matches, nothing run\ntest_launcher: x: seed 0x1, batch 1: PASS 0 SKIP 1 FAIL 0; wall 1 s\n", 1));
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

test "a file that the build looks through before it makes a program of it is a file that does not compile" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const log =
        \\cannot delete non-empty directory: x
        \\test-browser
        \\+- test lib-exports
        \\   +- compile test debug native
        \\      +- LLVM src/lib_exports.zig, part 32 of 64
        \\         +- analyse src/lib_exports.zig failure
        \\src/devtools/domains/document_watch.zig:80:31: error: no field named 'notices' in struct 'domains.crane_content.State'
        \\    for (session.states.Crane.notices.values) |notice| if (notice != null) return true;
        \\                              ^~~~~~~
        \\src/devtools/domains/crane_content.zig:45:19: note: struct declared here
        \\referenced by:
        \\    watchDocument: src/devtools/domains/crane_content.zig:126:36
        \\error: process exited with code 1 (expected exited with code 0)
        \\failed command: llvm_parts --inputs=x
        \\
        \\test-browser
        \\+- test crane-api
        \\   +- analyse src/crane.zig failure
        \\src/devtools/domains/document_watch.zig:80:31: error: no field named 'notices' in struct 'domains.crane_content.State'
        \\    for (session.states.Crane.notices.values) |notice| if (notice != null) return true;
        \\                              ^~~~~~~
        \\src/devtools/domains/crane_content.zig:45:19: note: struct declared here
        \\error: process exited with code 1 (expected exited with code 0)
        \\failed command: llvm_parts --inputs=y
        \\test-browser
        \\+- analyse src/other.zig failure
        \\error: process exited with signal 9
        \\failed command: llvm_parts --inputs=z
        \\
    ;
    const found = try failures(arena_state.allocator(), log, 1);
    try testing.expectEqual(2, found.len);
    try testing.expectEqual(.compile, found[0].kind);
    try expectNames(&.{"src/devtools/domains/document_watch.zig"}, found[0].names);
    try testing.expectEqual(4, found[0].lines.len);
    // What ended it otherwise is no fault of a file.
    try testing.expectEqual(.step, found[1].kind);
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

test "what the integrator's own programs found, a line for each" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const found = try failures(arena_state.allocator(), "x\nlander: web fetch/api/a.any.js 244 passed, now 243\nlander: row url.parse instructions 1.041\nlander: weather\n", 1);
    try testing.expectEqual(2, found.len);
    try testing.expectEqual(.web, found[0].kind);
    try expectNames(&.{"fetch/api/a.any.js"}, found[0].names);
    try testing.expectEqual(.row, found[1].kind);
    try expectNames(&.{"url.parse"}, found[1].names);
    try expectNames(&.{"lander: row url.parse instructions 1.041"}, found[1].lines);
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
    const host = "crane-remote: host y os linux mirror land-tests job 1 at 1:41 AM ET\n";
    for ([_][]const u8{ "linux", "linuxarm" }) |system| try testing.expect(ranOn(host, system));
    try testing.expect(!ranOn(host, "macos"));
    try testing.expect(!ranOn("x\ncrane-remote: host y os macos mirror z\n", "linux"));
    try testing.expect(ranOn("crane-remote: tree 9da9 clean\n", "macos"));
    const slow =
        \\crane-remote: land-tests-2 placed on linux-2 (build slot 12; waited 64s; est 35 min from steps history)
        \\crane-remote: tree 2a3ec28d4e544a6da45e5bbaf4d7e7fbb2777bad clean
        \\crane-remote: host linux-2 os linux mirror land-tests-2 job 20261229T050947 at 12:10 AM ET 2026-12-29
        \\crane-remote: memory: peak 6569 MB resident in the job's processes, the largest 4370 MB, -j1 from the zig shim's memory ledger
        \\crane-remote: exit 124 at 1:40 AM ET 2026-12-29
    ;
    const c = courseOf(slow).?;
    try testing.expectEqualStrings("linux-2", c.host);
    try testing.expectEqual(64, c.waited);
    try testing.expectEqual(90 * 60, c.ended.? - c.began);
    try testing.expectEqual(1, c.at_once.?);
    try testing.expectEqual(null, courseOf("crane-pool: x's home is CLOSED for a timed window\n"));
    const by_chance = try chances(arena, "+- test tests-dom stderr\nCHANCE a_test.test.one (first run: timeout, batch 3 position 1, seed 0xab; alone: pass pass; alone again: 20 of 20)\nx\ny\nCHANCE b_test.test.two (first run: fail, batch 3 position 1, seed 0xab; alone: pass pass; alone again: 20 of 20)\ntest_launcher: tests-dom: seed 0xab, batch 10: PASS 3 CHANCE 2; wall 1 s\nBuild Summary: 9/9\n");
    try testing.expectEqual(2, by_chance.len);
    try testing.expectEqualStrings("test tests-dom stderr", by_chance[1].step);
    try expectNames(&.{"a_test.test.one"}, by_chance[0].names);
    try testing.expectEqual(3, by_chance[0].lines.len);
    try testing.expectEqualStrings("0xab", seedOf(by_chance[0]).?);
    // One of the integrator's programs says so of a web test.
    const web = try chances(arena, "x\nchance: fetch/a.any.js OK 244 -> OK 242\nchance: fetch/a.any.js the two builds differed once: x\nlander: web css/b.html OK 2 -> OK 1\n");
    try testing.expectEqual(1, web.len);
    try testing.expectEqual(.web, web[0].kind);
    try expectNames(&.{"fetch/a.any.js"}, web[0].names);
    try expectNames(&.{ "fetch/a.any.js OK 244 -> OK 242", "fetch/a.any.js the two builds differed once: x" }, web[0].lines);
    try testing.expectEqual(null, seedOf(.{ .kind = .@"test", .step = "", .lines = &.{"VERIFY FAIL a_test.test.one: batched 9/10"} }));
    // One that was repeated has the seed of the run that failed in a line of its own (tools/test_launcher/verify.zig).
    const repeated = try failures(arena, "VERIFY FAIL a_test.test.fuzz: pages: batched 1/2 in one process, alone 1/1\n  first failure: batched run 2: fail\n  its seed: 0x5a3bf37e\n  | painted in fuzz round seed 0xf17432363d6206bf, version 24\n  | the test failed: error.TestExpectedEqual\ntest_launcher: kit_html_layout: verify: 1 of 2 tests PASS, 1 FAIL; 9 processes\ntest-verify\n+- test-verify kit_html_layout failure\nerror: process exited with code 1\nfailed command: x\n", 1);
    try testing.expectEqualStrings("0x5a3bf37e", seedOf(repeated[0]) orelse "none");
    // A test that ran once has not failed each time.
    for ([_]struct { []const u8, bool }{ .{ "batched 0/10 in one process, alone 0/5", true }, .{ "batched 0/2 in one process, alone 0/1", true }, .{ "batched 0/10 in one process, alone 4/5", false }, .{ "batched 0/1 in one process, alone 0/0", false }, .{ "batched 0/1 in one process, alone 0/1", false } }) |said| {
        try testing.expectEqual(said[1], failedEachTime(.{ .kind = .@"test", .step = "", .lines = &.{try std.fmt.allocPrint(arena, "VERIFY FAIL a_test.test.one: {s}", .{said[0]})} }));
    }
    // Cut off: nobody knows how it ended.
    try testing.expectEqual(1, (try failures(arena, "half\n", null)).len);
}
