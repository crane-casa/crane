//! Tests that failed by chance: once in a run of everything, and never when they were asked
//! again (GitHub #2179). A landing goes on without them, and none is forgotten: each is a
//! bug, and has its issue the same day.
//!
//! The first time, the text for that issue is written, `issues/<file>-<sum>.md` in the
//! lander's state. Whoever files it writes "<test>\t#<issue>" into `known.txt`; what comes
//! after that is a line for the open issue.
//!
//! The same test once more within seven days, and nothing repaired it in between: the next
//! landing that meets it waits until somebody has said why,
//!
//!   lander explain '<test>' '<why>'
//!
//! A repair is a commit since then that fixes its issue.
//!
//! What fails for its seed, and at the commit that the round stands on too (`of_main` in
//! round.zig), is no chance: it fails every time with that seed. Its paper is written the same way,
//! and it holds nothing but the round that meets a second one.

const std = @import("std");
const change_times = @import("change_times");
const land = @import("land.zig");
const results = @import("results.zig");
const round_ = @import("round.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Lander = land.Lander;

const within = 7 * std.time.s_per_day;
const file = "chances.json";

pub const Seen = struct {
    name: []const u8,
    at: i64,
    /// The tree that it failed on.
    commit: []const u8,
    log: []const u8,
    /// Why, when somebody said it.
    said: ?[]const u8 = null,
};

/// Writes down which tests of a tree failed by chance, once for each tree, and the text for
/// the issue of each.
pub fn record(l: *Lander, arena: Allocator, commit: []const u8, notes: []const round_.Note) !void {
    for (notes) |n| if (n.kind == .chance and n.failure.names.len > 0) {
        const name = n.failure.names[0];
        const all = (try l.read(arena, []const Seen, file)) orelse &[_]Seen{};
        if (for (all) |s| {
            if (std.mem.eql(u8, s.name, name) and std.mem.eql(u8, s.commit, commit)) break true;
        } else false) continue;
        var more: std.ArrayList(Seen) = .empty;
        try more.appendSlice(arena, all);
        try more.append(arena, .{ .name = name, .at = l.now, .commit = commit, .log = n.log });
        try l.write(arena, file, more.items);
        const issue = try issueOf(l, arena, name);
        const sum = @as(u32, @truncate(std.hash.Wyhash.hash(0, name)));
        const path = try std.fmt.allocPrint(arena, "{s}/issues/{s}-{x:0>8}.md", .{ l.settings.state, stem(name), sum });
        try Io.Dir.cwd().createDirPath(l.io, std.fs.path.dirname(path).?);
        try Io.Dir.cwd().writeFile(l.io, .{ .sub_path = path, .data = if (issue == null) try issueText(l, arena, commit, n) else try again(l, arena, commit, n) });
        try l.tell(arena, .{ .at = l.now, .what = .chance, .commit = commit, .text = if (issue) |number| try std.fmt.allocPrint(arena, "{s}: a line for {s}: {s}", .{ name, number, path }) else try std.fmt.allocPrint(arena, "{s}: its issue: {s}", .{ name, path }) });
    };
}

const of_main_file = "of-main.json";

/// A test that failed for its seed, in a round that main's own commit failed it in as well.
const OfMain = struct { name: []const u8, round: u32, commit: []const u8, at: i64 };

/// Writes the paper about such tests, once for each tree.
pub fn ofMain(l: *Lander, arena: Allocator, number: u32, commit: []const u8, notes: []const round_.Note) !void {
    for (notes) |n| if (n.kind == .of_main) {
        const name = n.failure.names[0];
        const all = (try l.read(arena, []const OfMain, of_main_file)) orelse &[_]OfMain{};
        if (for (all) |s| {
            if (std.mem.eql(u8, s.name, name) and std.mem.eql(u8, s.commit, commit)) break true;
        } else false) continue;
        const issue = try issueOf(l, arena, name);
        const path = try std.fmt.allocPrint(arena, "{s}/issues/{s}-seed-{x:0>8}.md", .{ l.settings.state, stem(name), @as(u32, @truncate(std.hash.Wyhash.hash(0, name))) });
        try Io.Dir.cwd().createDirPath(l.io, std.fs.path.dirname(path).?);
        try Io.Dir.cwd().writeFile(l.io, .{ .sub_path = path, .data = try seedText(l, arena, commit, n, issue) });
        try l.tell(arena, .{ .at = l.now, .what = .of_main, .round = number, .commit = commit, .text = try std.fmt.allocPrint(arena, "{s} fails with the seed {s}, at main's commit too, and passes with another; no change waits for it. {s}: {s}. The logs: {s} and {s}", .{ name, results.seedOf(n.failure).?, if (issue) |i| try std.fmt.allocPrint(arena, "A line for {s}", .{i}) else "Its issue, and an owner within the hour", path, n.log, n.there }) });
        var more: std.ArrayList(OfMain) = .empty;
        try more.appendSlice(arena, all);
        try more.append(arena, .{ .name = name, .round = number, .commit = commit, .at = l.now });
        try l.write(arena, of_main_file, more.items);
    };
}

/// How many of them the round had in its other trees.
pub fn ofMainBefore(l: *Lander, arena: Allocator, number: u32, commit: []const u8) !usize {
    var n: usize = 0;
    for ((try l.read(arena, []const OfMain, of_main_file)) orelse return 0) |s| n += @intFromBool(s.round == number and !std.mem.eql(u8, s.commit, commit));
    return n;
}

/// The text of its issue, or a line for the one that it has.
fn seedText(l: *Lander, arena: Allocator, commit: []const u8, n: round_.Note, issue: ?[]const u8) ![]const u8 {
    const name = n.failure.names[0];
    const stem_ = stem(name);
    const seed = results.seedOf(n.failure).?;
    const seen = try seenAt(l, arena, commit, n);
    const stood_on = std.fs.path.basename(std.fs.path.dirname(n.there) orelse n.there);
    const before = stood_on[0..@min(12, stood_on.len)];
    if (issue != null) return std.fmt.allocPrint(arena, "It fails with the seed {s} as well, {s}, and at {s}, which main had before.\n", .{ seed, seen, before });
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print("A test of {s} fails with one seed\n\n", .{stem_[0..@min(40, stem_.len)]});
    try w.print("The test `{s}` of `{s}` fails every time with the seed {s}. The tests of its file pass with another one.\n\n```\n", .{ if (std.mem.find(u8, name, ".test.")) |i| name[i + ".test.".len ..] else name, stem_, seed });
    try publicLines(w, n.failure.lines);
    try w.print("```\n\nSeen {s}. It fails at {s} too, the commit of main that this one was checked against, so no change of that landing did it.\n\nAgain: `zig build test-launch -Dtest-filter='{s}*' -Dlaunch-seed={s} -j2`.\n\n", .{ seen, before, stem_, seed });
    try w.writeAll("**Why:** not known yet.\n\n**Done when**\n- the cause is known, and is repaired where it is: in what the test tests, or in the test\n- the test passes with this seed, and the seed or what it made is a test of its own\n");
    return out.written();
}

/// What a test printed, without the lines about a machine's files.
fn publicLines(w: *Io.Writer, lines: []const []const u8) !void {
    for (lines) |line| if (for ([_][]const u8{ "/home/", "/Users/", "/dev/shm/", "/private/", "/var/folders/" }) |place| {
        if (std.mem.find(u8, line, place) != null) break false;
    } else true) try w.print("{s}\n", .{std.mem.trimEnd(u8, line, " \r")});
}

/// Why a landing has to wait: one of its tests failed by chance in another tree already,
/// not long ago, nothing has repaired it, and nobody has said why. Null: it need not.
pub fn held(l: *Lander, arena: Allocator, commit: []const u8, notes: []const round_.Note) !?[]const u8 {
    const all = (try l.read(arena, []const Seen, file)) orelse return null;
    for (notes) |n| if (n.kind == .chance and n.failure.names.len > 0) {
        const name = n.failure.names[0];
        var last: ?Seen = null;
        const said = for (all) |s| {
            if (!std.mem.eql(u8, s.name, name)) continue;
            if (!std.mem.eql(u8, s.commit, commit)) last = s else if (s.said != null) break true;
        } else false;
        const before = last orelse continue;
        if (said or before.at < l.now - within or try repaired(l, arena, before, commit)) continue;
        var buf: [32]u8 = undefined;
        return try std.fmt.allocPrint(arena, "{s} failed by chance again: {s} at {s} ({s}), and now ({s}). Nothing repaired it since; when its owner has said why, the landing goes on: lander explain '{s}' '<why>'", .{ name, change_times.common.easternTime(&buf, before.at, true), before.commit[0..9], before.log, n.log, name });
    };
    return null;
}

/// Takes a word for why a test failed. False when it is not known to have failed by chance.
pub fn explain(l: *Lander, arena: Allocator, name: []const u8, why: []const u8) !bool {
    const all = (try l.read(arena, []const Seen, file)) orelse return false;
    const out = try arena.dupe(Seen, all);
    var found = false;
    for (out) |*s| if (std.mem.eql(u8, s.name, name)) {
        found = true;
        if (s.said == null) s.said = why;
    };
    if (found) try l.write(arena, file, out);
    return found;
}

/// The issue that `known.txt` has for a test, "#7".
fn issueOf(l: *Lander, arena: Allocator, name: []const u8) !?[]const u8 {
    var lines = std.mem.tokenizeAny(u8, (try l.fileText(arena, "known.txt")) orelse return null, "\r\n");
    while (lines.next()) |line| if (std.mem.cutScalar(u8, line, '\t')) |cut| {
        if (std.mem.eql(u8, cut[0], name) and std.mem.startsWith(u8, cut[1], "#")) return cut[1];
    };
    return null;
}

/// Whether a commit since then fixed the test's issue.
fn repaired(l: *Lander, arena: Allocator, before: Seen, commit: []const u8) !bool {
    const issue = (try issueOf(l, arena, before.name)) orelse return false;
    const range = if (try l.git.isAncestor(arena, before.commit, commit)) try std.fmt.allocPrint(arena, "{s}..{s}", .{ before.commit, commit }) else commit;
    const messages = (try l.git.run(arena, &.{ "log", "-n", "2000", "--format=%B", try std.fmt.allocPrint(arena, "--since=@{d}", .{before.at - std.time.s_per_day}), range, "--" })) orelse return false;
    var numbers: std.ArrayList([]const u8) = .empty;
    try land.fixed(arena, &numbers, messages);
    for (numbers.items) |n| if (std.mem.eql(u8, n, issue[1..])) return true;
    return false;
}

/// "a.wait_test.test.a slot waits" -> "wait_test", and "css/a.b.html" -> "a.b.html".
fn stem(name: []const u8) []const u8 {
    if (std.mem.findScalar(u8, name, '/') != null and std.mem.find(u8, name, ".test.") == null) return std.fs.path.basename(name);
    const path = name[0 .. std.mem.find(u8, name, ".test.") orelse name.len];
    return path[if (std.mem.findScalarLast(u8, path, '.')) |i| i + 1 else 0..];
}

/// The text of an issue: the title in its first line. It is public, so it names a system
/// and no machine, and what the test printed about a machine's files is left out.
fn issueText(l: *Lander, arena: Allocator, commit: []const u8, n: round_.Note) ![]const u8 {
    const name = n.failure.names[0];
    const title = if (std.mem.find(u8, name, ".test.")) |i| name[i + ".test.".len ..] else name;
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    if (n.failure.kind == .web) {
        const base = std.fs.path.basename(name);
        try w.print("A web test loses subtests now and then: {s}\n\n`{s}` lost something in a run of all web tests, and had it again when it ran alone, three times.\n\n```\n", .{ base[0..@min(32, base.len)], name });
        for (n.failure.lines) |line| try w.print("{s}\n", .{line});
        try w.print("```\n\nSeen {s}.\n\n**Why:** not known yet.\n\n**Done when**\n- the cause is known, and is repaired where it is: in Crane, or in the test where that is Crane's own\n- the file passes `wpt_runner --repeat=100` on a busy machine\n", .{try seenAt(l, arena, commit, n)});
        return out.written();
    }
    if (n.failure.kind != .@"test") {
        try w.print("The check {s} fails now and then\n\nIt failed once behind or in front of a landing, named nothing that failed, and passed when it was asked again at the same commit.\n\n```\n", .{n.check});
        try publicLines(w, n.failure.lines);
        try w.print("```\n\nSeen {s}.\n\n**Why:** not known yet.\n\n**Done when**\n- the cause is known, and is repaired where it is: in the check, in what it needs of its machine, or in Crane\n", .{try seenAt(l, arena, commit, n)});
        return out.written();
    }
    try w.print("A test of {s} fails now and then\n\n", .{stem(name)[0..@min(40, stem(name).len)]});
    try w.print("The test `{s}` of `{s}` failed once in a run of everything, and passed every time that it was asked again alone.\n\n```\n", .{ title, stem(name) });
    try publicLines(w, n.failure.lines);
    try w.print("```\n\nSeen {s}. The same order and seed: `zig build test-launch -Dtest-filter='{s}*' -Dlaunch-seed={s} -j2`.\n\n", .{ try seenAt(l, arena, commit, n), stem(name), results.seedOf(n.failure) orelse "random" });
    try w.writeAll("**Why:** not known yet. In front of a landing it did not count as a failure (`-Dlaunch-chance-runs`).\n\n**Done when**\n- the cause is known, and is repaired where it is: in the test, or in what it tests\n- `zig build test-verify` passes for its file on each system, on a busy machine too\n");
    return out.written();
}

fn again(l: *Lander, arena: Allocator, commit: []const u8, n: round_.Note) ![]const u8 {
    return std.fmt.allocPrint(arena, "It failed so once more, {s}: {s}\n", .{ try seenAt(l, arena, commit, n), if (n.failure.lines.len > 0) n.failure.lines[0] else "" });
}

fn seenAt(l: *Lander, arena: Allocator, commit: []const u8, n: round_.Note) ![]const u8 {
    const system = for (l.checks) |c| {
        if (std.mem.eql(u8, c.name, n.check)) break switch (c.system) {
            .linux => "x86-64 Linux",
            .linuxarm => "arm64 Linux",
            .macos => "macOS",
        };
    } else "x86-64 Linux";
    var buf: [32]u8 = undefined;
    return std.fmt.allocPrint(arena, "on {s} at {s}, {s}", .{ system, commit[0..12], change_times.common.easternTime(&buf, l.now, true) });
}

const testing = std.testing;

fn noteOf(arena: Allocator, name: []const u8, log: []const u8) !round_.Note {
    return .{ .kind = .chance, .check = "tests", .log = log, .failure = .{ .kind = .@"test", .step = "test tests-fetch", .names = try arena.dupe([]const u8, &.{name}), .lines = &.{
        "CHANCE wait_test.test.a slot waits (first run: fail, batch 3 position 1, seed 0xab; alone: pass pass; alone again: 20 of 20)",
        "       opened /home/somebody/crane-work/x",
        "       Executable binary set to \"/dev/shm/caches/o/1/tests-fetch\".",
        "       expected 1, found 2",
    } } };
}

test "a test that failed by chance: the text of its issue at once, and the second time within a week a landing waits for a word" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: land.Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const l = &d.lander;
    const name = "wait_test.test.a slot waits";
    const first = try d.at("main");
    try record(l, arena, first, &.{try noteOf(arena, name, "/runs/1/tests.log")});
    // Asked about the same tree again, it is the same chance.
    try record(l, arena, first, &.{try noteOf(arena, name, "/runs/1/tests.log")});
    try testing.expectEqual(null, try held(l, arena, first, &.{try noteOf(arena, name, "/runs/1/tests.log")}));
    const told = try l.journal(arena);
    try testing.expectEqual(1, told.len);
    try testing.expectEqual(.chance, told[0].what);
    const path = told[0].text[std.mem.find(u8, told[0].text, d.settings.state).?..];
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, text, "A test of wait_test fails now and then\n\n"));
    for ([_][]const u8{ "`a slot waits`", "seed 0xab", "expected 1, found 2", first[0..12], "x86-64 Linux", "**Done when**" }) |words| if (std.mem.find(u8, text, words) == null) {
        std.debug.print("not said: {s}\nbut:\n{s}\n", .{ words, text });
        return error.NotSaid;
    };
    // It is public: no machine, no person.
    for ([_][]const u8{ "/home/", "/runs/", "/dev/shm/" }) |words| try testing.expect(std.mem.find(u8, text, words) == null);

    // Three days later, on another tree.
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    l.now += 3 * std.time.s_per_day;
    const second = try d.at("main");
    try record(l, arena, second, &.{try noteOf(arena, name, "/runs/2/tests.log")});
    const why = (try held(l, arena, second, &.{try noteOf(arena, name, "/runs/2/tests.log")})).?;
    for ([_][]const u8{ name, first[0..9], "/runs/1/tests.log", "/runs/2/tests.log", "lander explain" }) |words| try testing.expect(std.mem.find(u8, why, words) != null);
    // Another test's word is none for it.
    try testing.expect(!try explain(l, arena, "other_test.test.x", "no"));
    try testing.expect(try held(l, arena, second, &.{try noteOf(arena, name, "/runs/2/tests.log")}) != null);
    try testing.expect(try explain(l, arena, name, "its port is another process's now and then"));
    try testing.expectEqual(null, try held(l, arena, second, &.{try noteOf(arena, name, "/runs/2/tests.log")}));

    // More than a week later it is a first time again.
    l.now += 8 * std.time.s_per_day;
    try d.handIn("two", "main", "src/b.zig", "1", 8);
    try d.work();
    const third = try d.at("main");
    try record(l, arena, third, &.{try noteOf(arena, name, "/runs/3/tests.log")});
    try testing.expectEqual(null, try held(l, arena, third, &.{try noteOf(arena, name, "/runs/3/tests.log")}));
}

test "a web test that failed by chance has its issue too" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: land.Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try record(&d.lander, arena, try d.at("main"), &.{.{ .kind = .chance, .check = "web", .log = "/runs/1/web.log", .failure = .{ .kind = .web, .step = "web", .names = &.{"fetch/api/abort/general.any.js"}, .lines = &.{"fetch/api/abort/general.any.js OK 244 -> OK 242"} } }});
    const told = (try d.lander.journal(arena))[0].text;
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, told[std.mem.find(u8, told, d.settings.state).?..], arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, text, "A web test loses subtests now and then: general.any.js\n\n"));
    for ([_][]const u8{ "`fetch/api/abort/general.any.js`", "OK 244 -> OK 242", "**Done when**", "--repeat=100" }) |words| try testing.expect(std.mem.find(u8, text, words) != null);
    try testing.expect(std.mem.find(u8, text, "zig build test-launch") == null);
}

test "what was repaired since the last time is a new matter, and a known test has a line for its issue" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: land.Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const l = &d.lander;
    const name = "wait_test.test.a slot waits";
    try record(l, arena, try d.at("main"), &.{try noteOf(arena, name, "/runs/1/tests.log")});
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fs.path.join(arena, &.{ d.settings.state, "known.txt" }), .data = name ++ "\t#7\n" });
    // The landing "Fixes #7".
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    l.now += 60;
    const second = try d.at("main");
    try record(l, arena, second, &.{try noteOf(arena, name, "/runs/2/tests.log")});
    try testing.expectEqual(null, try held(l, arena, second, &.{try noteOf(arena, name, "/runs/2/tests.log")}));
    const last = (try l.journal(arena))[(try l.journal(arena)).len - 1];
    try testing.expect(std.mem.find(u8, last.text, "a line for #7: ") != null);
    // Repaired once does not hold for ever.
    try d.handIn("two", "main", "src/b.zig", "1", 8);
    try d.work();
    l.now += 60;
    const third = try d.at("main");
    try record(l, arena, third, &.{try noteOf(arena, name, "/runs/3/tests.log")});
    try testing.expect(try held(l, arena, third, &.{try noteOf(arena, name, "/runs/3/tests.log")}) != null);
}
