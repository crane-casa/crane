//! `lander single`: what a landing costs by itself (GitHub #2180).
//!
//!   lander single [--days=7] [--count=10] [--once]
//!
//! Landings share one measurement (behind.zig), and what one of them gains can hide what
//! another one loses. So every Sunday ten landings of the week are measured alone, each
//! against the commit before it, by the checks that measure (`apart` in checks.zon). A
//! landing whose work is speed or memory has been measured alone already.
//!
//! Which ten is drawn by lot, and the lot is the same for whoever asks again. What was
//! drawn is in `single/open.json` of the lander's state until all have an answer; it may be
//! ended and started at any time.
//!
//! In the evening the checks that measure go to the night's commit in one step (behind.zig), or they
//! would not be there in time. The landings of speed in it that were to be measured by themselves are
//! `Owed`: `lander run` measures them behind the nightly, the oldest first, from a quarter past four until
//! eight in the morning. What is over its bar is told, and nothing is taken out.
//!
//! What it finds was on main without anybody knowing. The integrator is told, and an issue
//! follows; nothing is taken out. Two such losses on two Sundays running, and each landing
//! is measured by itself from then on (`single/always.json`, which `behind.zig` reads).

const std = @import("std");
const behind = @import("behind.zig");
const change_times = @import("change_times");
const checks_ = @import("checks.zig");
const jobs_ = @import("jobs.zig");
const join = @import("join.zig");
const land = @import("land.zig");
const round_ = @import("round.zig");
const Allocator = std.mem.Allocator;
const Check = checks_.Check;
const Lander = land.Lander;

/// So many losses on two Sundays running, and the shared measurement hides too much.
const too_many = 2;

pub const Options = struct { days: u32 = 7, count: u32 = 10 };

const Open = struct {
    day: []const u8,
    /// The landings, the oldest first.
    drawn: []const Drawn,
    /// What has been told of them.
    told: []const []const u8 = &.{},
};
const Drawn = struct { base: []const u8, member: join.Member };
const Last = struct { day: []const u8, losses: usize };

pub const Step = enum { wait, held, done };

/// Looks at everything that was drawn, and starts what can start: one job of each check at a time.
pub fn step(l: *Lander, arena: Allocator, o: Options) !Step {
    const open_path = "single/open.json";
    const last_path = "single/last.json";
    const before = try l.read(arena, Last, last_path);
    var open = (try l.read(arena, Open, open_path)) orelse blk: {
        const day = try land.dayOf(arena, l.now);
        if (before) |b| if (std.mem.eql(u8, b.day, day)) return .done;
        if (!try l.mayBegin(arena)) return .held;
        const new: Open = .{ .day = day, .drawn = try draw(l, arena, day, o) };
        try l.write(arena, open_path, new);
        break :blk new;
    };

    const d = try l.desk(arena);
    var told: std.ArrayList([]const u8) = .empty;
    try told.appendSlice(arena, open.told);
    var waits = false;
    // A landing that lost something in two measurements is one.
    var losses: std.AutoArrayHashMapUnmanaged(usize, void) = .empty;
    for (l.checks) |*c| if (c.apart) {
        for (open.drawn, 0..) |*one, i| {
            const what, const text = (try measured(arena, &d, c, one.base, &one.member)) orelse {
                waits = true;
                break;
            };
            if (what == .hidden_loss) try losses.put(arena, i, {});
            const key = try std.fmt.allocPrint(arena, "{s} {s}", .{ c.name, one.member.merge });
            for (told.items) |t| {
                if (std.mem.eql(u8, t, key)) break;
            } else {
                try told.append(arena, key);
                try l.tell(arena, .{ .at = l.now, .what = what, .change = one.member.change, .commit = one.member.merge, .text = text });
            }
        }
    };
    if (waits) {
        open.told = told.items;
        try l.write(arena, open_path, open);
        return .wait;
    }
    if (hidesTooMuch(before, losses.count()) and try l.fileText(arena, always_path) == null) {
        try l.write(arena, always_path, Last{ .day = open.day, .losses = losses.count() });
        try l.tell(arena, .{ .at = l.now, .what = .stuck, .text = try std.fmt.allocPrint(arena, "{d} hidden losses on {s} and {d} on {s}: from now on each landing is measured by itself", .{ before.?.losses, before.?.day, losses.count(), open.day }) });
    }
    try l.write(arena, last_path, Last{ .day = open.day, .losses = losses.count() });
    try l.remove(arena, open_path);
    try round_.clean(&d);
    return .done;
}

/// A landing that a check measured together with others for the night's sake, and owes its own measurement.
const Owed = struct { check: []const u8, base: []const u8, member: join.Member, began: bool = false };

const owed_path = "single/owed.json";
/// Behind the nightly, and before the day's work.
const owed_from = 4 * 60 + 15;
const owed_until = 8 * 60;

/// `check` measures these landings, a part of main's history on `base`, in one step.
pub fn owe(l: *Lander, arena: Allocator, check: []const u8, range: *const round_.Round) !void {
    if (range.members.len < 2) return;
    var owed: std.ArrayList(Owed) = .empty;
    try owed.appendSlice(arena, (try l.read(arena, []const Owed, owed_path)) orelse &.{});
    for (range.members, 0..) |m, i| {
        if (std.mem.startsWith(u8, m.change, "take-out-") or !isOfTheBrowser(m.paths)) continue;
        if (!try always(l, arena) and !try behind.isOfSpeed(l, arena, m)) continue;
        const is_there = for (owed.items) |o| {
            if (std.mem.eql(u8, o.check, check) and std.mem.eql(u8, o.member.merge, m.merge)) break true;
        } else false;
        if (!is_there) try owed.append(arena, .{ .check = check, .base = if (i == 0) range.main else range.members[i - 1].merge, .member = m });
    }
    try l.write(arena, owed_path, owed.items);
}

fn isTheirTime(now: i64) bool {
    const minute = behind.minuteOfDay(now);
    return minute >= owed_from and minute < owed_until;
}

/// Whether `check` has landings to measure by themselves now. Its own pair waits then: both take the same folders on one machine.
pub fn goesFirst(l: *Lander, arena: Allocator, check: []const u8) !bool {
    for ((try l.read(arena, []const Owed, owed_path)) orelse return false) |o| {
        if (std.mem.eql(u8, o.check, check) and (o.began or isTheirTime(l.now))) return true;
    }
    return false;
}

/// Looks at what the checks owe, one landing of each at a time. `runs` says whether a check's own pair runs.
pub fn stepOwed(l: *Lander, arena: Allocator, context: anytype, runs: fn (@TypeOf(context), []const u8) bool) !void {
    var owed: std.ArrayList(Owed) = .empty;
    try owed.appendSlice(arena, (try l.read(arena, []const Owed, owed_path)) orelse return);
    if (owed.items.len == 0) return;
    const d = try l.desk(arena);
    for (l.checks) |*c| if (c.apart) {
        while (true) {
            const i = for (owed.items, 0..) |o, i| {
                if (std.mem.eql(u8, o.check, c.name)) break i;
            } else break;
            const o = &owed.items[i];
            if (!o.began) {
                if (!isTheirTime(l.now) or runs(context, c.name) or !try l.mayMeasure(arena)) break;
                o.began = true;
                try l.write(arena, owed_path, owed.items);
            }
            const what, const text = (try measured(arena, &d, c, o.base, &o.member)) orelse break;
            try l.tell(arena, .{ .at = l.now, .what = what, .change = o.member.change, .commit = o.member.merge, .text = text });
            _ = owed.orderedRemove(i);
            try l.write(arena, owed_path, owed.items);
        }
    };
}

/// What a check says of one landing against the commit before it, or null as long as it runs.
fn measured(arena: Allocator, d: *const round_.Desk, c: *const Check, base: []const u8, member: *const join.Member) !?struct { land.Entry.What, []const u8 } {
    var alone = c.*;
    alone.name = try std.fmt.allocPrint(arena, "single-{s}", .{c.name});
    alone.when = .always;
    const round: round_.Round = .{ .main = base, .members = @as(*const [1]join.Member, member) };
    return switch (try round_.judgeBy(d, &round, &.{&alone})) {
        .wait => null,
        .green => .{ .alone, try std.fmt.allocPrint(arena, "{s}: nothing over its bar", .{c.name}) },
        .stuck => |why| .{ .stuck, why },
        .red => |red| red: {
            var lines: std.ArrayList([]const u8) = .empty;
            for (red.out) |out| try lines.appendSlice(arena, out.failure.lines);
            break :red .{ .hidden_loss, try std.fmt.allocPrint(arena, "{s} against {s}: {s}", .{ c.name, base[0..9], try std.mem.join(arena, "; ", lines.items) }) };
        },
    };
}

/// There when the shared measurement hid too much.
const always_path = "single/always.json";

/// Whether each landing is measured by itself.
pub fn always(l: *Lander, arena: Allocator) !bool {
    return try l.fileText(arena, always_path) != null;
}

/// Whether the shared measurement hides more than it may.
fn hidesTooMuch(before: ?Last, losses: usize) bool {
    return losses >= too_many and before != null and before.?.losses >= too_many;
}

/// Some landings of the last days that were measured together with others.
fn draw(l: *Lander, arena: Allocator, day: []const u8, o: Options) ![]const Drawn {
    const main = (try l.git.commit(arena, l.settings.main)) orelse return error.NoMain;
    const since = l.now - @as(i64, o.days) * std.time.s_per_day;
    // The newest commit from before those days, or the first one there is.
    var from = main;
    for (try join.lines(arena, l.git, &.{ "log", "--first-parent", "-n", "5000", "--format=%H %ct", main, "--" })) |line| {
        const commit, const at = std.mem.cutScalar(u8, line, ' ') orelse continue;
        from = commit;
        if (try std.fmt.parseInt(i64, at, 10) <= since) break;
    }
    const members = (try behind.rangeOf(arena, l.git, from, main)).members;

    const Lot = struct {
        number: u64,
        place: usize,
        fn less(_: void, a: @This(), b: @This()) bool {
            return a.number < b.number;
        }
        fn earlier(_: void, a: @This(), b: @This()) bool {
            return a.place < b.place;
        }
    };
    var lots: std.ArrayList(Lot) = .empty;
    for (members, 0..) |m, i| {
        // A revert brings back what was measured, and words weigh nothing.
        if (std.mem.startsWith(u8, m.change, "take-out-") or !isOfTheBrowser(m.paths)) continue;
        try lots.append(arena, .{ .number = std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, day), m.merge), .place = i });
    }
    std.mem.sort(Lot, lots.items, {}, Lot.less);
    var taken: std.ArrayList(Lot) = .empty;
    for (lots.items) |lot| {
        if (taken.items.len == o.count) break;
        if (try behind.isOfSpeed(l, arena, members[lot.place])) continue;
        try taken.append(arena, lot);
    }
    std.mem.sort(Lot, taken.items, {}, Lot.earlier);
    const out = try arena.alloc(Drawn, taken.items.len);
    for (out, taken.items) |*one, lot| one.* = .{ .base = if (lot.place == 0) from else members[lot.place - 1].merge, .member = members[lot.place] };
    return out;
}

/// Whether the browser may be another one after a change of these files.
fn isOfTheBrowser(paths: []const []const u8) bool {
    return for (paths) |p| {
        if (std.mem.startsWith(u8, p, "src/") or std.mem.startsWith(u8, p, "build.zig")) break true;
    } else false;
}

const testing = std.testing;

const Trial = struct {
    d: land.Desk = undefined,

    const table = [_]Check{
        .{ .name = "tests", .command = "all tests", .retry = "check", .minutes = 9 },
        .{ .name = "instructions", .command = "count {base} {commit}", .stands = .behind, .within = 5, .apart = true, .minutes = 9 },
        .{ .name = "memory", .command = "weigh {base} {commit}", .stands = .behind, .within = 5, .apart = true, .minutes = 9 },
    };

    fn init(self: *Trial, arena: Allocator, sub_path: []const u8) !void {
        try self.d.init(arena, sub_path, true);
        self.d.lander.checks = &table;
        self.d.lander.behind = true;
        // The repository's own clock is today's.
        self.d.lander.now = std.Io.Clock.real.now(testing.io).toSeconds();
    }

    fn work(self: *Trial, arena: Allocator, o: Options) !void {
        for (0..100) |_| if (try step(&self.d.lander, arena, o) == .done) return;
        return error.NeverDone;
    }

    /// The measurement of a landing that lost something in one row.
    fn lost(arena: Allocator, check: []const u8, merge: []const u8) !jobs_.Fake.End {
        return .{ .name = try std.fmt.allocPrint(arena, "single-{s}@{s}", .{ check, merge[0..12] }), .exit = 1, .log = "crane-remote: tree {commit} clean\nlander: row url.parse instructions 1.041\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n" };
    }

    fn changes(self: *Trial) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const arena = self.d.arena;
        for (self.d.fake.started.items) |a| {
            const check = std.mem.cutPrefix(u8, a.name, "single-") orelse continue;
            const subject = (try self.d.world.repository.git.run(arena, &.{ "log", "-1", "--format=%s", a.commit })).?;
            const base = (try self.d.world.repository.git.run(arena, &.{ "rev-parse", try std.fmt.allocPrint(arena, "{s}^", .{a.commit}) })).?;
            try testing.expect(std.mem.find(u8, a.command, try std.fmt.allocPrint(arena, "{s} {s}", .{ base, a.commit })) != null);
            try out.print(arena, "{s}:{s} ", .{ check, change_times.changeName(change_times.mergedBranch(subject).?) });
        }
        return out.items;
    }
};

test "the week's landings that measured together are measured alone, each against the commit before it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.settings.labels = &.{ "sh", "-c", "[ $1 = 9 ] && echo perf || echo area", "sh", "{issue}" };
    try d.handIn("a", "main", "src/a.zig", "1", 7);
    try d.handIn("words", "main", "docs/a.md", "1", 8);
    try d.handIn("quick", "main", "src/q.zig", "1", 9);
    try d.handIn("take-out-x-1234567", "main", "src/x.zig", "1", 10);
    try d.handIn("b", "main", "build.zig.zon", "1", 11);
    try d.work();
    try t.work(arena, .{});
    // One job of each check at a time: the next landing's comes when the last one's has ended.
    try testing.expectEqualStrings("instructions:a memory:a instructions:b memory:b ", try t.changes());
    try testing.expect(std.mem.find(u8, try d.told(), "hidden_loss") == null);
    // The same week again: the answers are there, and nobody measures twice.
    try t.work(arena, .{});
    try testing.expectEqual(5, d.fake.started.items.len);
}

test "the lot is the same for whoever asks again, and has no more than it is asked for" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    for ([_][]const u8{ "a", "b", "c", "d", "e" }, 7..) |name, issue| try d.handIn(name, "main", try std.fmt.allocPrint(arena, "src/{s}.zig", .{name}), "1", @intCast(issue));
    try d.work();
    _ = try step(&d.lander, arena, .{ .count = 2 });
    const first = (try d.lander.fileText(arena, "single/open.json")).?;
    // Another landing comes while they are measured: it is not one of them.
    try d.handIn("f", "main", "src/f.zig", "1", 12);
    try d.work();
    try t.work(arena, .{ .count = 2 });
    try testing.expectEqual(4, std.mem.count(u8, try t.changes(), ":"));
    try testing.expect(std.mem.find(u8, try t.changes(), ":f") == null);
    const open = try std.json.parseFromSliceLeaky(Open, arena, first, .{ .ignore_unknown_fields = true });
    try testing.expectEqual(2, open.drawn.len);
    try testing.expectEqual(null, try d.lander.fileText(arena, "single/open.json"));
    // A landing from before the days that it is asked for is none of them.
    d.lander.now += 30 * std.time.s_per_day;
    try testing.expectEqual(.done, try step(&d.lander, arena, .{ .count = 2 }));
}

test "a loss that the shared measurement hid is told; two of them on two Sundays running, and each landing is measured by itself" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    var ends: std.ArrayList(jobs_.Fake.End) = .empty;
    for ([_][]const u8{ "a", "b", "c", "d" }, 7..) |name, issue| {
        try d.handIn(name, "main", try std.fmt.allocPrint(arena, "src/{s}.zig", .{name}), "1", @intCast(issue));
        try d.work();
        if (issue < 9) {
            const over = try Trial.lost(arena, "instructions", try d.at("main"));
            // And over the bar again when that row is asked for alone.
            const again = try std.fmt.allocPrint(arena, "again-single-instructions-{x:0>8}@{s}", .{ @as(u32, @truncate(std.hash.Wyhash.hash(0, "url.parse"))), (try d.at("main"))[0..12] });
            try ends.appendSlice(arena, &.{ over, .{ .name = again, .exit = over.exit, .log = over.log } });
        }
    }
    d.fake.ends = ends.items;
    try t.work(arena, .{});
    try testing.expectEqual(2, std.mem.count(u8, try d.told(), "hidden_loss"));
    const said = for (try d.lander.journal(arena)) |e| {
        if (e.what == .hidden_loss) break e;
    } else unreachable;
    try testing.expectEqualStrings("a", said.change);
    try testing.expect(std.mem.find(u8, said.text, "lander: row url.parse instructions 1.041") != null);
    try testing.expectEqual(null, try d.lander.fileText(arena, "single/always.json"));

    // What was on main is there still. A week later it is the same again.
    d.lander.now += 7 * std.time.s_per_day;
    try testing.expectEqualStrings("1", (try d.world.repository.git.run(arena, &.{ "show", "main:src/a.zig" })).?);
    try t.work(arena, .{ .days = 14 });
    try testing.expect(try d.lander.fileText(arena, "single/always.json") != null);
    try testing.expect(std.mem.endsWith(u8, std.mem.trimEnd(u8, try d.told(), "\n"), "stuck"));
}

test "one loss, or two on one Sunday and none on the next, change nothing" {
    try testing.expect(!hidesTooMuch(null, 5));
    try testing.expect(!hidesTooMuch(.{ .day = "a", .losses = 2 }, 1));
    try testing.expect(!hidesTooMuch(.{ .day = "a", .losses = 0 }, 4));
    try testing.expect(hidesTooMuch(.{ .day = "a", .losses = 2 }, 2));
}
