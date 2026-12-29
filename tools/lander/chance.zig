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

const std = @import("std");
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

pub fn record(l: *Lander, arena: Allocator, commit: []const u8, notes: []const round_.Note) !void {
    _ = .{ l, arena, commit, notes };
}

pub fn held(l: *Lander, arena: Allocator, commit: []const u8, notes: []const round_.Note) !?[]const u8 {
    _ = .{ l, arena, commit, notes };
    return null;
}

pub fn explain(l: *Lander, arena: Allocator, name: []const u8, why: []const u8) !bool {
    _ = .{ l, arena, name, why };
    return false;
}

const testing = std.testing;

fn noteOf(arena: Allocator, name: []const u8, log: []const u8) !round_.Note {
    return .{ .kind = .chance, .check = "tests", .log = log, .failure = .{ .kind = .@"test", .step = "test tests-fetch", .names = try arena.dupe([]const u8, &.{name}), .lines = &.{
        "CHANCE wait_test.test.a slot waits (first run: fail, batch 3 position 1, seed 0xab; alone: pass pass; alone again: 20 of 20)",
        "       opened /home/somebody/crane-work/x",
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
    for ([_][]const u8{ "/home/", "/runs/" }) |words| try testing.expect(std.mem.find(u8, text, words) == null);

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
