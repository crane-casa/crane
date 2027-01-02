//! The checks behind main (GitHub #2180). Each goes round without a pause: on main's newest
//! commit, against the last one that it passed. What it finds is one change's of those that
//! landed between the two, and that one is taken out again: a revert that lands first in the
//! next round. The check goes on when it has landed, and the issue is opened again then.
//!
//! It takes a landing out only for something that has a name: a test, a file of the web tests, a
//! row, a file that does not compile (results.zig `isNamed`). Any other end, twice at the same
//! commit, is the integrator's to look at, and nobody's landing is blamed for it. When he took one
//! out himself, the check goes on behind that.
//!
//! The ones that have to answer soon take the newest commit there is. The others take the
//! newest that all of those have passed, so that now and then a commit has passed everything:
//! the last of them is where main goes back to, and what a nightly is made from.
//!
//! At eight in the evening the program chooses main's newest commit for the nightly (`Night`), and each check that has not
//! passed it takes it next, however many landings come after it: with fifteen checks of which some need two hours, a
//! commit that all of them have passed was six hours old at noon on December 31, 2026. Where none has passed everything
//! by half past one, the nightly gets the newest that passed what stands in front and the web tests, and that is told.
//!
//! A check that is `daily` begins once a day, on the commit that main could go back to: soon after
//! midnight that is the nightly's. It takes changes out as the others do, and nothing waits for it.
//!
//! A check that is `nights` begins for the night's commit alone. What it finds stays on main and is told, with the landing that it came with,
//! and as long as the integrator has not decided no nightly goes out from that commit.
//!
//! A check that is `twice` begins at noon, on main's newest commit, and takes the night's commit as every other one does: a
//! nightly waits for it. It takes changes out too, and looks at once behind what it took out. Between the two main may be
//! twenty landings further, so main does not go back for what it cannot name, and goes back without asking what it passed.
//!
//! What a round has done in front of a landing, with the same command at the same commit, no check does again.
//!
//! When an hour after the failure (`search_minutes`) nobody knows whose it is, main goes back to that commit's
//! tree in one commit of its own. Its checks are those that the tree has passed; only the
//! release is started once more. The changes that nothing speaks against are handed in anew,
//! and the search goes on without main: what it does not name comes again too.

const std = @import("std");
const change_times = @import("change_times");
const chance = @import("chance.zig");
const checks_ = @import("checks.zig");
const jobs_ = @import("jobs.zig");
const join = @import("join.zig");
const land = @import("land.zig");
const prove = @import("prove.zig");
const reaches = @import("reaches.zig");
const results = @import("results.zig");
const round_ = @import("round.zig");
const single = @import("single.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Check = checks_.Check;
const Git = change_times.Git;
const Lander = land.Lander;

/// A check that has to answer within so many hours takes main's newest commit.
const soon = 3;
/// How many of the commits that it passed a check remembers.
const remembered = 100;

const Pass = struct {
    check: []const u8,
    /// The commits that it passed, the newest last. The first one was given to it.
    passed: []const []const u8,
    /// Where it is now.
    at: ?[]const u8 = null,
    since: i64 = 0,
    /// Since when something is known to be wrong with the tree.
    failed: ?i64 = null,
    /// The reverts that it waits for.
    waits_for: []const []const u8 = &.{},
    told: []const u8 = "",
    /// The day on which a daily one began last.
    day: []const u8 = "",
    daily: bool = false,
    /// It begins twice a day, or for the night's commit alone (checks.zig `isRare`).
    twice: bool = false,
    /// One of twice a day found something, and looks once more when that is out.
    again: bool = false,
    /// What the check of the night alone found at `at` is the integrator's to decide, and no nightly goes out before that.
    holds: bool = false,
};

/// Looks once at every check behind main. Answers whether it moved main.
pub fn step(l: *Lander, arena: Allocator) !bool {
    l.behind_next = 0;
    while (true) {
        if (try someOf(l, arena, std.math.maxInt(usize))) return true;
        if (l.behind_next == 0) return false;
    }
}

/// The same for at most so many of them, from `behind_next` on; that is 0 again behind the last one.
fn someOf(l: *Lander, arena: Allocator, most: usize) !bool {
    const main = (try l.git.commit(arena, l.settings.main)) orelse return error.NoMain;
    const chain = try history(arena, l.git, main);
    const known = (try l.read(arena, []const Pass, "passes.json")) orelse &[_]Pass{};
    var passes: std.ArrayList(Pass) = .empty;
    for (l.checks) |c| if (c.stands == .behind) {
        try passes.append(arena, for (known) |p| {
            if (std.mem.eql(u8, p.check, c.name)) break p;
        } else .{ .check = c.name, .passed = try arena.dupe([]const u8, &.{main}) });
        passes.items[passes.items.len - 1].daily = c.daily;
        passes.items[passes.items.len - 1].twice = c.isRare();
    };
    defer l.write(arena, "passes.json", passes.items) catch {};
    if (try l.read(arena, Search, "search.json")) |s| try search(l, arena, s);
    const night = try nightOf(l, arena, chain);
    // Asked once for all of them, and only when one would begin: it looks at each machine.
    var may: ?bool = null;
    const from = @min(l.behind_next, passes.items.len);
    const to = from + @min(most, passes.items.len - from);
    // An error, or a main that moved, has the next look begin with the first one.
    l.behind_next = 0;
    for (passes.items[from..to]) |*p| {
        const c = for (l.checks) |*c| {
            if (std.mem.eql(u8, c.name, p.check)) break c;
        } else unreachable;
        if (try lookAt(l, arena, chain, passes.items, p, c, night, &may)) return true;
    }
    if (to < passes.items.len) {
        l.behind_next = to;
        return false;
    }
    if (lastGood(chain, passes.items, .but_daily)) |commit| try tellProven(l, arena, chain, commit);
    try nightWithout(l, arena, chain, passes.items);
    try single.stepOwed(l, arena, @as([]const Pass, passes.items), runsOf);
    return false;
}

/// Whether a check works at a commit now.
fn runsOf(passes: []const Pass, check: []const u8) bool {
    return for (passes) |p| {
        if (std.mem.eql(u8, p.check, check)) break p.at != null;
    } else false;
}

const at_a_time = 3;

/// One turn of the program: the round, and what stands behind main. The round first: after a landing all
/// of the checks behind it begin at once, each with a tree of its own, and on December 31, 2026 the next round
/// waited four minutes for that. As long as the round has more to do at once, they wait. And between every few of
/// them the round is looked at again: with twenty checks a look at all took two minutes, and a round whose last
/// check had ended stood green for so long before it landed (January 1, 2027, rounds 88 to 91).
pub fn turn(l: *Lander, arena: Allocator, w: *Io.Writer, takes_out: bool) !Lander.Step {
    // What git or the network did not do now it may do later. It is said, and tried again.
    const next: Lander.Step = l.step(arena) catch |err| blk: {
        try w.print("lander: {t}\n", .{err});
        break :blk .idle;
    };
    if (!takes_out or next == .again) return next;
    if (someOf(l, arena, at_a_time)) |_| {} else |err| try w.print("lander, behind main: {t}\n", .{err});
    return if (l.behind_next > 0) .again else next;
}

const Named = struct { commit: []const u8 };

/// Tells the remote which commit has passed every check, once for each.
fn tellProven(l: *Lander, arena: Allocator, chain: []const []const u8, commit: []const u8) !void {
    if (l.settings.proven.len == 0 or !l.moves_main) return;
    // One that a night had without all of the checks is newer than what has passed them all.
    if (try l.read(arena, Named, "proven.json")) |n| if (placeOf(chain, n.commit)) |there| if (there <= placeOf(chain, commit) orelse chain.len) return;
    // Main may have gone back: the branch follows it.
    if ((try l.git.run(arena, &.{ "push", "-q", "--force", l.settings.remote, try std.fmt.allocPrint(arena, "{s}:refs/heads/{s}", .{ commit, l.settings.proven }) })) == null) return;
    try l.write(arena, "proven.json", Named{ .commit = commit });
}

/// What the nightly after an evening is to be made of.
const Night = struct {
    /// The day of the evening.
    day: []const u8,
    commit: []const u8,
    /// What the last nightly was made of.
    had: []const u8 = "",
    /// The day on which it was looked at half an hour before the nightly.
    asked: []const u8 = "",
};

const noon = 12 * 60;
const evening = 20 * 60;
const last_moment = 60 + 30;
/// The nightly begins.
const its_begin = 2 * 60;

pub fn minuteOfDay(now: i64) i64 {
    return @mod(@divFloor(now, 60) + change_times.common.easternOffsetHours(now) * 60, 24 * 60);
}

/// The commit that this evening chose, from eight o'clock until the nightly has begun. The integrator may write
/// one of main's into night.json with the day before that: where the slow checks need more than an evening, they take it earlier.
fn nightOf(l: *Lander, arena: Allocator, chain: []const []const u8) !?[]const u8 {
    if (l.settings.proven.len == 0) return null;
    const minute = minuteOfDay(l.now);
    const known = try l.read(arena, Night, "night.json");
    if (minute < its_begin) return if (known) |n| n.commit else null;
    const day = try land.dayOf(arena, l.now);
    if (known) |n| if (std.mem.eql(u8, n.day, day)) return n.commit;
    if (minute < evening) return null;
    try l.write(arena, "night.json", Night{ .day = day, .commit = chain[0], .had = if (known) |n| n.had else "", .asked = if (known) |n| n.asked else "" });
    return chain[0];
}

/// Whether the night's commit is newer than the last one that a check passed, and says something about main.
fn isAhead(chain: []const []const u8, p: *const Pass, night: ?[]const u8, undone: []const Undone) bool {
    const there = placeOf(chain, night orelse return false) orelse return false;
    return there < placeOf(chain, p.passed[p.passed.len - 1]) orelse chain.len and !hasUndone(undone, chain, chain[there]);
}

/// Whether the night's commit is newer than the last one that a check passed, whatever became of it since.
fn isBehind(chain: []const []const u8, p: *const Pass, night: ?[]const u8) bool {
    return isAhead(chain, p, night, &.{});
}

/// Half an hour before the nightly begins: it is never left out because no newer commit has passed everything.
fn nightWithout(l: *Lander, arena: Allocator, chain: []const []const u8, passes: []const Pass) !void {
    const minute = minuteOfDay(l.now);
    if (minute < last_moment or minute >= its_begin or l.settings.proven.len == 0) return;
    var n = (try l.read(arena, Night, "night.json")) orelse return;
    const named = (try l.read(arena, Named, "proven.json")) orelse return;
    const day = try land.dayOf(arena, l.now);
    if (std.mem.eql(u8, n.asked, day)) {
        // What passes everything in the last minutes it has too.
        if (std.mem.eql(u8, n.had, named.commit)) return;
        n.had = named.commit;
        return l.write(arena, "night.json", n);
    }
    n.asked = day;
    const is_old = std.mem.eql(u8, n.had, named.commit);
    n.had = named.commit;
    const web = for (passes) |*p| {
        if (std.mem.eql(u8, p.check, "web")) break p.passed[p.passed.len - 1];
    } else named.commit;
    const is_held = for (passes) |*p| {
        if (p.holds and p.at != null and std.mem.eql(u8, p.at.?, web)) break true;
    } else false;
    if (is_old and !is_held) if (placeOf(chain, web)) |there| if (there < placeOf(chain, named.commit) orelse chain.len) {
        try tellProven(l, arena, chain, web);
        n.had = web;
        var lacks: std.ArrayList([]const u8) = .empty;
        for (passes) |*p| if (!p.daily and !hasPassed(p, web)) try lacks.append(arena, p.check);
        try l.tell(arena, .{ .at = l.now, .what = .for_the_night, .commit = web, .text = try std.fmt.allocPrint(arena, "no commit has passed everything since the last nightly; this one passed what stands in front of main and the web tests, and not {s}", .{try std.mem.join(arena, ", ", lacks.items)}) });
    };
    try l.write(arena, "night.json", n);
}

fn lookAt(l: *Lander, arena: Allocator, chain: []const []const u8, passes: []Pass, p: *Pass, c: *const Check, night: ?[]const u8, may: *?bool) !bool {
    const undone = if (p.at == null or p.told.len > 0) try undoneIn(arena, l.git, chain, p.passed[p.passed.len - 1]) else &.{};
    // Somebody looked at what it found, and took a landing out: the check goes on behind that.
    if (p.at) |at| if (p.told.len > 0 and hasUndone(undone, chain, at)) {
        p.at = null;
        p.told = "";
        p.failed = null;
        p.holds = false;
        p.again = c.isRare();
        try stay(l, arena, c);
    };
    if (p.at == null) {
        for (p.waits_for) |name| {
            const commit = (try l.read(arena, struct { commit: []const u8 }, try outPath(arena, name))) orelse continue;
            switch (try l.fateOf(arena, name, commit.commit)) {
                .landed => continue,
                .open => {},
                // The revert itself does not pass: main stays as it is, and the hour runs.
                .back => |why| {
                    if (!std.mem.eql(u8, name, p.told)) {
                        p.told = name;
                        p.failed = l.now;
                        try l.tell(arena, .{ .at = l.now, .what = .stuck, .change = name, .commit = commit.commit, .text = why });
                    }
                    if (c.daily or c.isRare() or l.now - p.failed.? < 60 * @as(i64, l.settings.search_minutes)) return false;
                    const range = try rangeOf(arena, l.git, p.passed[p.passed.len - 1], chain[0]);
                    return wayBack(l, arena, chain, passes, &range, c);
                },
            }
            return false;
        }
        p.waits_for = &.{};
        if (c.apart and try single.goesFirst(l, arena, c.name)) return false;
        const is_afternoon = minuteOfDay(l.now) >= noon;
        const day = if (c.daily or (c.isRare() and is_afternoon)) try land.dayOf(arena, l.now) else p.day;
        if (c.daily and (std.mem.eql(u8, p.day, day) or minuteOfDay(l.now) < 60 * @as(i64, c.from))) return false;
        if (c.isRare() and !p.again and !isBehind(chain, p, night) and (c.nights or !is_afternoon or std.mem.eql(u8, p.day, day))) return false;
        const beside = try besideOf(l, arena, chain, passes, p, c, undone);
        const newest = (if (c.daily) lastGood(chain, passes, .but_daily) else if (isAhead(chain, p, night, undone)) night else if (beside == .take) beside.take else if (beside == .wait) null else pick(chain, passes, p, l.checks, c.within <= soon or c.isRare(), undone)) orelse return false;
        if (hasUndone(undone, chain, newest)) return false;
        // Every other one takes what is newer than its last one.
        if (c.daily and try l.git.isAncestor(arena, newest, p.passed[p.passed.len - 1])) return false;
        // The night's commit in one step: stopping at each landing of speed a pair would come there in a day.
        // On December 31, 2026 it had twelve stops of 40 minutes before it at five in the afternoon.
        const at_once = c.apart and night != null and std.mem.eql(u8, newest, night.?);
        const next = if (c.apart and !at_once) try measuredNext(l, arena, p.passed[p.passed.len - 1], newest, chain, undone) else newest;
        const range = try rangeOf(arena, l.git, p.passed[p.passed.len - 1], next);
        const paths = try pathsOf(arena, range);
        const files = try reaches.testFiles(arena, l.git, next, paths);
        const about: checks_.About = .{ .paths = paths, .tests = files, .touched = try reaches.touched(arena, l.git, range.main, next, files), .commit = next, .base = range.main };
        const only_text = for (paths) |path| {
            if (!reaches.isText(path)) break false;
        } else paths.len > 0;
        if (only_text or (try checks_.commandOf(arena, c, l.settings.programs, about)) == null or try isDoneInFront(l, arena, c, next)) {
            try pass(arena, p, next);
            p.day = day;
            p.again = false;
            return false;
        }
        if (may.* == null) may.* = try l.mayBegin(arena);
        if (!may.*.?) return false;
        if (beside == .alone and beside.alone.len > 0) try l.tell(arena, .{ .at = l.now, .what = .note, .commit = next, .text = try std.fmt.allocPrint(arena, "{s} goes by itself: {s}", .{ c.name, beside.alone }) });
        // What it steps over is measured by itself behind the nightly.
        if (at_once) try single.owe(l, arena, c.name, &range);
        p.at = next;
        p.day = day;
        p.again = false;
        p.since = l.now;
        p.failed = null;
    }
    const at = p.at.?;
    const range = try rangeOf(arena, l.git, p.passed[p.passed.len - 1], at);
    const d = try l.desk(arena);
    var asked: round_.Asked = .{};
    const verdict = try round_.judgeAsking(&d, &range, &.{c}, &asked);
    // The hour runs from the first failure that is the tree's.
    if (asked.certain) p.failed = p.failed orelse l.now;
    switch (verdict) {
        // What it said is asked again, and said again if it is the same.
        .wait => p.told = "",
        .stuck => |why| try sayOnce(l, arena, p, at, why),
        .green => |notes| {
            try chance.record(l, arena, at, notes);
            try l.noteDown(arena, at, 0, notes);
            try l.tell(arena, .{ .at = l.now, .what = .passed, .commit = at, .text = try std.fmt.allocPrint(arena, "{s}, {d} landings, {d} minutes", .{ c.name, range.members.len, @divFloor(l.now - p.since, 60) }) });
            try pass(arena, p, at);
            try stay(l, arena, c);
            return false;
        },
        .red => |red| {
            try chance.record(l, arena, at, red.notes);
            try l.noteDown(arena, at, 0, red.notes);
            var names: std.ArrayList([]const u8) = .empty;
            var all_out = true;
            for (red.out) |o| {
                // Random pages that a night had and no night before it may have shown nothing new: who reads it says what becomes of the nightly.
                if (c.nights) {
                    all_out = false;
                    p.holds = true;
                    const m = range.members[o.member];
                    try sayOnce(l, arena, p, at, try std.fmt.allocPrint(arena, "{s} came with {s} ({s}), and the integrator decides: {s}", .{ try std.mem.join(arena, ", ", o.failure.names), m.change, m.merge[0..9], o.log }));
                    break;
                }
                switch (try takeOut(l, arena, range.members[o.member], c, o)) {
                    .name => |name| try names.append(arena, name),
                    .not => |why| {
                        all_out = false;
                        try sayOnce(l, arena, p, at, why);
                    },
                }
            }
            if (all_out) {
                try stay(l, arena, c);
                p.waits_for = names.items;
                p.again = c.isRare();
                p.at = null;
                p.failed = null;
                return false;
            }
        },
    }
    if (c.daily or c.isRare() or p.failed == null or l.now - p.failed.? < 60 * @as(i64, l.settings.search_minutes)) return false;
    return wayBack(l, arena, chain, passes, &range, c);
}

/// Whether a round had the same done at `commit` in front of its landing, and all of it passed. What failed there by chance is asked again here.
fn isDoneInFront(l: *Lander, arena: Allocator, c: *const Check, commit: []const u8) !bool {
    if (c.command.len == 0 or c.when != .always) return false;
    return for (l.checks) |f| {
        if (f.stands != .front or f.system != c.system or !std.mem.eql(u8, f.command, c.command)) continue;
        const ended = try l.jobs.state(arena, .{ .name = f.name, .commit = commit, .checkout = "", .place = "", .command = "" });
        if (ended == .ended and ended.ended == 0) break true;
    } else false;
}

/// It is asked every few seconds, and nothing new comes of it by itself.
fn sayOnce(l: *Lander, arena: Allocator, p: *Pass, at: []const u8, why: []const u8) !void {
    if (std.mem.eql(u8, why, p.told)) return;
    p.told = why;
    try l.tell(arena, .{ .at = l.now, .what = .stuck, .commit = at, .text = try std.fmt.allocPrint(arena, "{s} behind main: {s}", .{ p.check, why }) });
}

fn pass(arena: Allocator, p: *Pass, commit: []const u8) !void {
    var all: std.ArrayList([]const u8) = .empty;
    try all.appendSlice(arena, p.passed[p.passed.len - @min(p.passed.len, remembered - 1) ..]);
    try all.append(arena, commit);
    p.passed = all.items;
    p.at = null;
    p.failed = null;
    p.told = "";
    p.holds = false;
}

/// Main's commits, the newest first.
fn history(arena: Allocator, git: Git, main: []const u8) ![]const []const u8 {
    return join.lines(arena, git, &.{ "log", "--first-parent", "-n", "2000", "--format=%H", main, "--" });
}

/// The commit that a check takes next, or null when it has passed the newest one that it may take.
fn pick(chain: []const []const u8, passes: []const Pass, p: *const Pass, checks: []const Check, is_soon: bool, undone: []const Undone) ?[]const u8 {
    const last = p.passed[p.passed.len - 1];
    if (std.mem.eql(u8, chain[0], last)) return null;
    if (is_soon) return chain[0];
    for (chain) |commit| {
        if (std.mem.eql(u8, commit, last)) break;
        if (hasUndone(undone, chain, commit)) continue;
        for (passes) |other| {
            const other_is_soon = for (checks) |c| {
                if (std.mem.eql(u8, c.name, other.check)) break c.stands == .behind and c.within <= soon;
            } else false;
            if (other_is_soon and !hasPassed(&other, commit)) break;
        } else return commit;
    }
    return chain[0];
}

/// How long a check waits for the one that it goes beside (`Check.beside`), from the landing of the oldest commit that it has not passed.
const beside_at_most = 2 * 60 * 60;

/// Where a check goes that goes beside another one: to a commit, or it waits for that one's next; or it takes its commit by itself, and why.
const Beside = union(enum) { take: []const u8, wait, alone: []const u8 };

fn besideOf(l: *Lander, arena: Allocator, chain: []const []const u8, passes: []const Pass, p: *const Pass, c: *const Check, undone: []const Undone) !Beside {
    const name = c.beside orelse return .{ .alone = "" };
    const lead = for (passes) |*o| {
        if (std.mem.eql(u8, o.check, name)) break o;
    } else return .{ .alone = try std.fmt.allocPrint(arena, "{s} has passed nothing yet", .{name}) };
    if (commitBeside(chain, p, lead, undone)) |commit| return .{ .take = commit };
    if (isInTrouble(lead)) return .{ .alone = try std.fmt.allocPrint(arena, "{s} found something", .{name}) };
    const last = placeOf(chain, p.passed[p.passed.len - 1]) orelse return .{ .alone = "" };
    if (last == 0) return .wait;
    const landed = std.fmt.parseInt(i64, (try join.lines(arena, l.git, &.{ "log", "-1", "--format=%ct", chain[last - 1], "--" }))[0], 10) catch return .{ .alone = "" };
    if (l.now - landed < beside_at_most) return .wait;
    return .{ .alone = try std.fmt.allocPrint(arena, "{s} has come to nothing newer than {s} for two hours", .{ name, lead.passed[lead.passed.len - 1][0..@min(9, lead.passed[lead.passed.len - 1].len)] }) };
}

/// Whether a check looks at a failure.
fn isInTrouble(p: *const Pass) bool {
    return p.failed != null or p.waits_for.len > 0 or p.told.len > 0;
}

/// The newest commit behind the last one of `p` that `lead` stands at, or has passed.
fn commitBeside(chain: []const []const u8, p: *const Pass, lead: *const Pass, undone: []const Undone) ?[]const u8 {
    return for (chain) |commit| {
        if (std.mem.eql(u8, commit, p.passed[p.passed.len - 1])) break null;
        if (hasUndone(undone, chain, commit)) continue;
        if (hasPassed(lead, commit) or (!isInTrouble(lead) and lead.at != null and std.mem.eql(u8, lead.at.?, commit))) break commit;
    } else null;
}

/// A landing that was taken out again, and the landing which did that: their places in main's history, the newest is 0.
const Undone = struct { landed: usize, out: usize };

/// Those among what landed after `last`, whoever took them out.
fn undoneIn(arena: Allocator, git: Git, chain: []const []const u8, last: []const u8) ![]const Undone {
    const end = placeOf(chain, last) orelse chain.len;
    if (end == 0) return &.{};
    var out: std.ArrayList(Undone) = .empty;
    const said = (try git.run(arena, &.{ "log", "-z", "--format=%H %b", "--grep=^This reverts commit", try std.fmt.allocPrint(arena, "{s}..{s}", .{ last, chain[0] }), "--" })) orelse return error.GitFailed;
    var reverts = std.mem.tokenizeScalar(u8, said, 0);
    while (reverts.next()) |r| {
        const commit, const body = std.mem.cutScalar(u8, r, ' ') orelse continue;
        const landed = placeOf(chain[0..end], change_times.revertedMerge(body) orelse continue) orelse continue;
        // The oldest landing that has the revert.
        var i = landed;
        while (i > 0) {
            i -= 1;
            if (try git.isAncestor(arena, commit, chain[i])) break try out.append(arena, .{ .landed = landed, .out = i });
        }
    }
    return out.items;
}

/// Whether what was taken out later is in `commit`: whatever a check finds there may be known.
fn hasUndone(undone: []const Undone, chain: []const []const u8, commit: []const u8) bool {
    if (undone.len == 0) return false;
    const at = placeOf(chain, commit) orelse return false;
    return for (undone) |u| {
        if (at <= u.landed and at > u.out) break true;
    } else false;
}

fn placeOf(chain: []const []const u8, commit: []const u8) ?usize {
    return for (chain, 0..) |c, i| {
        if (std.mem.startsWith(u8, c, commit)) break i;
    } else null;
}

/// How far a check that measures goes at once: as far as the next landing whose work is speed
/// or memory, and that one by itself. What was taken out again is measured together with its
/// revert, as nothing.
fn measuredNext(l: *Lander, arena: Allocator, last: []const u8, newest: []const u8, chain: []const []const u8, undone: []const Undone) ![]const u8 {
    const range = try rangeOf(arena, l.git, last, newest);
    const always = try single.always(l, arena);
    var before: ?[]const u8 = null;
    var is_something = false;
    for (range.members) |m| {
        const at = placeOf(chain, m.merge);
        const is_undone = for (undone) |u| {
            if (at == u.landed or at == u.out) break true;
        } else false;
        if (!is_undone and (always or try isOfSpeed(l, arena, m))) {
            if (before) |b| return b;
            if (!hasUndone(undone, chain, m.merge)) return m.merge;
        }
        if (!is_undone) is_something = true;
        if (is_something and !hasUndone(undone, chain, m.merge)) before = m.merge;
    }
    return newest;
}

/// Whether a landing's work is speed or memory, by its message's category or the label of an
/// issue that it names; never by the word of whoever wrote it.
pub fn isOfSpeed(l: *Lander, arena: Allocator, m: join.Member) !bool {
    const message = (try l.git.run(arena, &.{ "log", "-1", "--format=%B", m.merge })) orelse return error.GitFailed;
    if (std.mem.find(u8, message, "\nRelease-note-category: Performance") != null) return true;
    if (l.settings.labels.len == 0) return false;
    var numbers: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "Fixes #", "Refs #" }) |word| try land.numbersBehind(arena, &numbers, message, word);
    for (numbers.items) |n| {
        const file = try std.fmt.allocPrint(arena, "labels/{s}.txt", .{n});
        const labels = (try l.fileText(arena, file)) orelse blk: {
            // Nobody answers: it is asked again the next time, and until then the landing is measured by itself.
            const r = std.process.run(arena, l.io, .{ .argv = try @import("settings.zig").fill(arena, l.settings.labels, &.{.{ "{issue}", n }}) }) catch return true;
            if (!r.term.success()) return true;
            const path = try std.fs.path.join(arena, &.{ l.settings.state, file });
            try Io.Dir.cwd().createDirPath(l.io, std.fs.path.dirname(path).?);
            try Io.Dir.cwd().writeFile(l.io, .{ .sub_path = path, .data = r.stdout });
            break :blk r.stdout;
        };
        var lines = std.mem.tokenizeAny(u8, labels, "\r\n");
        while (lines.next()) |label| if (std.mem.eql(u8, label, "perf")) return true;
    }
    return false;
}

fn hasPassed(p: *const Pass, commit: []const u8) bool {
    for (p.passed) |c| if (std.mem.eql(u8, c, commit)) return true;
    return false;
}

/// Who is asked: every check but the daily ones, as a nightly has it, or those that follow each landing.
const Asks = enum { but_daily, each_landing };

/// The newest commit of main that these checks behind it passed, or null.
fn lastGood(chain: []const []const u8, passes: []const Pass, asks: Asks) ?[]const u8 {
    for (chain) |commit| {
        for (passes) |*p| {
            if (!p.daily and !(asks == .each_landing and p.twice) and !hasPassed(p, commit)) break;
        } else return commit;
    }
    return null;
}

/// The same, for whoever asks from outside.
pub fn good(l: *Lander, arena: Allocator) !?[]const u8 {
    const main = (try l.git.commit(arena, l.settings.main)) orelse return error.NoMain;
    return lastGood(try history(arena, l.git, main), (try l.read(arena, []const Pass, "passes.json")) orelse return null, .but_daily);
}

/// Has a check done anew whose failure somebody has removed the reason of, on a machine or in the
/// network: what it said, and what was asked because of it, is forgotten. Answers how many jobs.
pub fn askAgain(l: *Lander, arena: Allocator, local: *jobs_.Local, check: []const u8) !usize {
    var commits: std.ArrayList([]const u8) = .empty;
    if (try l.read(arena, struct { round: round_.Round }, "round.json")) |s| if (s.round.members.len > 0) try commits.appendSlice(arena, &.{ s.round.main, s.round.head() });
    for ((try l.read(arena, []const Pass, "passes.json")) orelse &[_]Pass{}) |p| if (std.mem.eql(u8, p.check, check)) {
        if (p.at) |at| try commits.appendSlice(arena, &.{ p.passed[p.passed.len - 1], at });
    };
    var n: usize = 0;
    for (commits.items) |commit| for ([_][]const u8{ "", "again-", "whole-" }) |before| for ([_][]const u8{ "", "-2", "-3" }) |after| {
        if (try local.forget(arena, commit, try std.mem.concat(arena, u8, &.{ before, check, after }))) n += 1;
    };
    return n;
}

/// What landed after `from` until `to`, each landing a member.
pub fn rangeOf(arena: Allocator, git: Git, from: []const u8, to: []const u8) !round_.Round {
    var members: std.ArrayList(join.Member) = .empty;
    for (try join.lines(arena, git, &.{ "log", "--first-parent", "--reverse", "--format=%H%x00%P%x00%s", try std.fmt.allocPrint(arena, "{s}..{s}", .{ from, to }), "--" })) |line| {
        var fields = std.mem.splitScalar(u8, line, 0);
        const merge = fields.next().?;
        var parents = std.mem.tokenizeScalar(u8, fields.next() orelse continue, ' ');
        const before = parents.next() orelse continue;
        const subject = fields.rest();
        const branch = change_times.mergedBranch(subject);
        try members.append(arena, .{
            // A commit that somebody made on main itself has its own name.
            .change = if (branch) |b| change_times.changeName(b) else merge[0..9],
            .branch = branch orelse "",
            .commit = parents.next() orelse merge,
            .merge = merge,
            .paths = try join.lines(arena, git, &.{ "diff", "--name-only", "--no-renames", before, merge }),
        });
    }
    return .{ .main = from, .members = members.items };
}

fn pathsOf(arena: Allocator, range: round_.Round) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (range.members) |m| try out.appendSlice(arena, m.paths);
    return out.items;
}

// A change comes out again.

fn outPath(arena: Allocator, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "out/{s}.json", .{name});
}

/// A revert that was handed in: its commit, the landing that it takes out, and the issues that this one closed.
const Out = struct { commit: []const u8, merge: []const u8 = "", issues: []const []const u8 = &.{} };

/// What has landed may be a revert that takes a landing out: its issues are open again.
pub fn reopen(l: *Lander, arena: Allocator, m: join.Member) !void {
    if (l.settings.reopen.len == 0 or !std.mem.startsWith(u8, m.change, "take-out-")) return;
    const out = (try l.read(arena, Out, try outPath(arena, m.change))) orelse return;
    if (out.issues.len > 0 and std.mem.eql(u8, out.commit, m.commit)) try l.runAfter(arena, l.settings.reopen, out.merge, out.issues);
}

/// The name of the revert that was handed in, or why there is none.
const TakenOut = union(enum) { name: []const u8, not: []const u8 };

/// Hands in the revert of a landing.
fn takeOut(l: *Lander, arena: Allocator, m: join.Member, c: *const Check, out: round_.Out) !TakenOut {
    // Somebody's landing may be ten changes at once, and what it replaced is known to him.
    if (!try l.hasLanded(arena, m.merge)) return .{ .not = try std.fmt.allocPrint(arena, "it fails with {s}, which the lander did not land: {s}", .{ m.change, out.log }) };
    const name = try std.fmt.allocPrint(arena, "take-out-{s}-{s}", .{ m.change, m.merge[0..7] });
    // Another check found the same.
    if ((try l.read(arena, struct { commit: []const u8 }, try outPath(arena, name))) != null) return .{ .name = name };
    const checkout = try l.checkoutAt(arena, "out", l.settings.main);
    const is_merge = !std.mem.eql(u8, m.commit, m.merge);
    // git's own title for it repeats the landing's, "(Fixes #7)" and all, and the repository's host closes the issue for that.
    // The line below the title is git's: change_times knows a taken-out change by it.
    const words = try std.fmt.allocPrint(arena, "{s} is taken out again: {s} fails with it\n\nThis reverts commit {s}, the landing of {s}.\n", .{ m.change, c.name, m.merge, m.commit });
    const made = try checkout.run(arena, if (is_merge) &.{ "revert", "--no-commit", "-m", "1", m.merge } else &.{ "revert", "--no-commit", m.merge });
    const reverted = if (made == null) null else try checkout.run(arena, &.{ "commit", "-q", "-m", words });
    if (reverted == null) {
        _ = try checkout.run(arena, &.{ "revert", "--abort" });
        return .{ .not = try std.fmt.allocPrint(arena, "it fails with {s}, which does not come out by itself, for later changes stand on it: {s}", .{ m.change, out.log }) };
    }
    const commit = (try checkout.commit(arena, "HEAD")).?;
    const original = (try l.git.run(arena, &.{ "log", "-1", "--format=%B", m.merge })) orelse "";
    var numbers: std.ArrayList([]const u8) = .empty;
    try land.fixed(arena, &numbers, original);
    var message: Io.Writer.Allocating = .init(arena);
    const w = &message.writer;
    try w.print("Merge {s} ({s}): {s} is taken out again, {s} fails with it\n\n", .{ name, try refs(arena, numbers.items), m.change, c.name });
    var said: Io.Writer.Allocating = .init(arena);
    try results.write(&said.writer, &.{out.failure});
    var lines = std.mem.splitScalar(u8, said.written(), '\n');
    // What a message on main may not have (tools/release/changes.zig `checkMessage`) is no loss here: the log has all of it.
    while (lines.next()) |line| if (line.len > 0 and for ([_][]const u8{ "tmp/", "wpt-results/", "/home/", "/Users/", "TODO", "XXX", "@" }) |word| {
        if (std.mem.find(u8, line, word) != null) break false;
    } else true) try w.print("{s}\n", .{line});
    // The notes of a nightly leave that landing out (tools/release/changes.zig).
    try w.print("\nTakes-out: {s}\n{s}\nRelease-note-category: Internal\n", .{ m.merge, try refs(arena, numbers.items) });
    try l.handIn(arena, name, commit, message.written(), true);
    // The issues are opened again when it is on main (`reopen`).
    try l.write(arena, try outPath(arena, name), Out{ .commit = commit, .merge = m.merge, .issues = numbers.items });
    try l.tell(arena, .{ .at = l.now, .what = .takes_out, .change = m.change, .commit = m.commit, .text = try std.fmt.allocPrint(arena, "{s} failed {t}, {s}: {s}", .{ c.name, out.why, try std.mem.join(arena, ", ", out.failure.names), out.log }) });
    return .{ .name = name };
}

fn refs(arena: Allocator, numbers: []const []const u8) ![]const u8 {
    if (numbers.len == 0) return "no issue";
    var out: std.ArrayList(u8) = .empty;
    for (numbers, 0..) |n, i| try out.print(arena, "{s}Refs #{s}", .{ if (i > 0) ", " else "", n });
    return out.items;
}

// Main goes back.

/// The commit that main would go back with. It is made once, and found again by whoever asks next.
const WayBack = struct { commit: []const u8, from: []const u8, to: []const u8, check: []const u8 = "" };

/// What `c` found has its answer: main need not go back for it. Nothing lands as long as it is about to.
fn stay(l: *Lander, arena: Allocator, c: *const Check) !void {
    const state = (try l.read(arena, WayBack, "wayback.json")) orelse return;
    if (std.mem.eql(u8, state.check, c.name)) try l.remove(arena, "wayback.json");
}

fn wayBack(l: *Lander, arena: Allocator, chain: []const []const u8, passes: []Pass, range: *const round_.Round, c: *const Check) !bool {
    const main = chain[0];
    const to = lastGood(chain, passes, .each_landing) orelse {
        try l.tell(arena, .{ .at = l.now, .what = .stuck, .commit = main, .text = "main has to go back, and no commit has passed everything" });
        return false;
    };
    const state = (try l.read(arena, WayBack, "wayback.json")) orelse blk: {
        const text = try std.fmt.allocPrint(arena, "main is again as it was at {s}\n\n{s} fails since then, and within an hour nobody found the change that it fails with. The changes that nothing speaks against come again.\n", .{ to[0..12], c.name });
        const commit = (try l.git.run(arena, &.{ "commit-tree", try std.fmt.allocPrint(arena, "{s}^{{tree}}", .{to}), "-p", main, "-m", text })) orelse return error.NotCommitted;
        const s: WayBack = .{ .commit = commit, .from = main, .to = to, .check = c.name };
        // Something has to name it until main does.
        if ((try l.git.run(arena, &.{ "update-ref", "refs/lander/wayback", commit })) == null) return error.NotCommitted;
        try l.write(arena, "wayback.json", s);
        try l.tell(arena, .{ .at = l.now, .what = .goes_back, .commit = commit, .text = try std.fmt.allocPrint(arena, "to {s}: {s} fails and nobody's change was found", .{ to[0..9], c.name }) });
        break :blk s;
    };
    if (!std.mem.eql(u8, state.from, main)) {
        // Another landing came first.
        try l.remove(arena, "wayback.json");
        return false;
    }
    // The tree has its proof; that it starts is asked once more.
    const smoke = for (l.checks) |*s| {
        if (std.mem.eql(u8, s.name, l.settings.smoke)) break s;
    } else return error.NoSmoke;
    const d = try l.desk(arena);
    const back: round_.Round = .{ .main = to, .members = &.{.{ .change = "way-back", .branch = "", .commit = state.commit, .merge = state.commit, .paths = &.{} }} };
    switch (try round_.judgeBy(&d, &back, &.{smoke})) {
        .wait => return false,
        .green => {},
        else => {
            try l.tell(arena, .{ .at = l.now, .what = .stuck, .commit = state.commit, .text = "the release of the commit that main would go back to does not start" });
            return false;
        },
    }
    if (l.moves_main) try l.moveMain(arena, main, state.commit);
    try l.tell(arena, .{ .at = l.now, .what = .went_back, .commit = state.commit, .text = to });

    // Whatever landed since comes again; those of which one is the guilty one when it is known which.
    for ((try rangeOf(arena, l.git, to, main)).members) |m| {
        const suspect = for (range.members) |r| {
            if (std.mem.eql(u8, r.merge, m.merge)) break true;
        } else false;
        if (!suspect) try comeAgain(l, arena, m, state.commit);
    }
    if (range.members.len > 0) {
        // One search at a time: whoever is still in an older one goes back.
        if (try l.read(arena, Search, "search.json")) |old| try giveUp(l, arena, old);
        try l.write(arena, "search.json", Search{ .check = c.name, .from = range.main, .to = range.members[range.members.len - 1].merge });
    }
    // Every check has passed that tree, but for those that have not looked since noon or the night.
    for (passes) |*p| {
        if (p.twice and !hasPassed(p, to)) continue;
        try pass(arena, p, state.commit);
        p.waits_for = &.{};
    }
    try l.remove(arena, "wayback.json");
    return true;
}

/// Changes that main went back from, of which one is the cause of what a check found.
const Search = struct { check: []const u8, from: []const u8, to: []const u8 };

/// Goes on with the search that main did not wait for.
fn search(l: *Lander, arena: Allocator, s: Search) !void {
    const range = try rangeOf(arena, l.git, s.from, s.to);
    const c = for (l.checks) |*c| {
        if (std.mem.eql(u8, c.name, s.check)) break c;
    } else return giveUp(l, arena, s);
    const d = try l.desk(arena);
    switch (try round_.judgeBy(&d, &range, &.{c})) {
        .wait => return,
        .stuck, .green => return giveUp(l, arena, s),
        .red => |red| {
            const main = (try l.git.commit(arena, l.settings.main)) orelse return error.NoMain;
            for (range.members, 0..) |m, i| {
                const out = for (red.out) |o| {
                    if (o.member == i) break o;
                } else {
                    try comeAgain(l, arena, m, main);
                    continue;
                };
                var text: Io.Writer.Allocating = .init(arena);
                try text.writer.print("it was on main from {s}, and {s} fails with it: {s}\n", .{ m.merge[0..9], c.name, out.log });
                try results.write(&text.writer, &.{out.failure});
                try l.sendBack(arena, 0, m.change, m.commit, text.written());
            }
        },
    }
    try l.remove(arena, "search.json");
}

fn giveUp(l: *Lander, arena: Allocator, s: Search) !void {
    const range = try rangeOf(arena, l.git, s.from, s.to);
    for (range.members) |m| try l.sendBack(arena, 0, m.change, m.commit, try std.fmt.allocPrint(arena, "it was on main from {s} until {s} failed: it is one of {d} changes of which one is the cause. Look at it, and hand it in anew on main\n", .{ m.merge[0..9], s.check, range.members.len }));
    try l.remove(arena, "search.json");
}

/// Hands in a landing anew that main went back from: what it changed, as a commit on `onto`.
fn comeAgain(l: *Lander, arena: Allocator, m: join.Member, onto: []const u8) !void {
    // A revert has nothing to take out any more.
    if (std.mem.startsWith(u8, m.change, "take-out-")) return;
    const checkout = try l.checkoutAt(arena, "out", onto);
    const picked = try checkout.run(arena, if (std.mem.eql(u8, m.commit, m.merge)) &.{ "cherry-pick", m.merge } else &.{ "cherry-pick", "-m", "1", m.merge });
    if (picked == null) {
        _ = try checkout.run(arena, &.{ "cherry-pick", "--abort" });
        return l.sendBack(arena, 0, m.change, m.commit, "main went back to a commit from before it, and it does not come again by itself: hand it in anew on main\n");
    }
    const message = (try l.git.run(arena, &.{ "log", "-1", "--format=%B", m.merge })) orelse "";
    // It has a name of its own now, and the first line of its message says it.
    const name = try std.fmt.allocPrint(arena, "again-{s}", .{m.change});
    const commit = (try checkout.commit(arena, "HEAD")).?;
    try l.handIn(arena, name, commit, try join.withCommit(arena, message, name, commit), false);
}

const testing = std.testing;

/// Main with landings on it, and two checks behind it: one that answers soon, one that takes its time.
const Trial = struct {
    d: land.Desk = undefined,

    const table = [_]Check{
        .{ .name = "tests", .command = "all tests", .retry = "check", .minutes = 9 },
        .{ .name = "web", .command = "web", .stands = .behind, .within = 3, .minutes = 9 },
        .{ .name = "mac", .command = "mac tests", .stands = .behind, .within = 5, .minutes = 9 },
    };

    fn init(self: *Trial, arena: Allocator, sub_path: []const u8) !void {
        try self.d.init(arena, sub_path, true);
        self.d.lander.checks = &table;
        self.d.lander.behind = true;
        self.d.settings.smoke = "mac";
        self.d.settings.proven = "proven";
        // From here on every check has something to stand on.
        _ = try step(&self.d.lander, arena);
    }

    /// Lands and looks behind main until neither has anything to do.
    fn work(self: *Trial, arena: Allocator) !void {
        for (0..100) |_| {
            const before = (try self.d.lander.journal(arena)).len + self.d.fake.started.items.len;
            _ = try step(&self.d.lander, arena);
            const next = try self.d.lander.step(arena);
            if (next == .idle and (try self.d.lander.journal(arena)).len + self.d.fake.started.items.len == before) return;
        }
        return error.NeverIdle;
    }

    /// `check` fails on every commit of main that has the file `path` with this text in it.
    fn log(arena: Allocator, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "crane-remote: tree {{commit}} clean\ntest\n+- compile exe x debug native 1 errors\n{s}:1:1: error: no\n    ... 116 lines left out here; the whole output is in tmp/test-launch/x.log\nfailed command: x\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n", .{path});
    }
};

test "a check behind main passes by itself, and the commit that all have passed is where main could go back to" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    const first = try d.at("main");
    // Both are asked on it, side by side.
    _ = try step(&d.lander, arena);
    try testing.expectEqualStrings(d.world.main, (try good(&d.lander, arena)).?);
    _ = try step(&d.lander, arena);
    try testing.expectEqualStrings(first, (try good(&d.lander, arena)).?);
    var names: std.ArrayList(u8) = .empty;
    for (d.fake.started.items) |a| try names.print(arena, "{s} ", .{a.name});
    try testing.expectEqualStrings("tests web mac ", names.items);
    // The remote's branch names it.
    try testing.expectEqualStrings(first, (try d.world.repository.git.run(arena, &.{ "ls-remote", d.settings.remote, "refs/heads/proven" })).?[0..40]);
    // Nothing new: nobody is asked again.
    try t.work(arena);
    try testing.expectEqual(3, d.fake.started.items.len);
}

test "what a check finds is taken out by a revert that lands first; the issue is told, and the check goes on behind it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const here = std.fs.path.dirname(d.settings.state).?;
    d.settings.reopen = try arena.dupe([]const u8, &.{ "sh", "-c", try std.fmt.allocPrint(arena, "echo reopen $1 >> {s}/closed", .{here}), "sh", "{issues}" });
    try d.handIn("good", "main", "src/a.zig", "1", 7);
    try d.handIn("bad", "main", "src/b.zig", "2", 8);
    try d.work();
    const landed = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = try Trial.log(arena, "src/b.zig") }});
    _ = try step(&d.lander, arena);
    _ = try step(&d.lander, arena);
    // It is decided, and what fails is said with it. The issue is as it was until the revert is on main: somebody may still hold that.
    const decided = for (try d.lander.journal(arena)) |e| {
        if (e.what == .takes_out) break e.text;
    } else return error.NotTold;
    try testing.expect(std.mem.startsWith(u8, decided, "web failed its_file, src/b.zig: "));
    const issues = try std.fmt.allocPrint(arena, "{s}/closed", .{here});
    try testing.expect(std.mem.find(u8, try Io.Dir.cwd().readFileAlloc(testing.io, issues, arena, .unlimited), "reopen") == null);
    // One waits since long before the revert.
    try d.handIn("later", "main", "src/c.zig", "3", 9);
    try t.work(arena);
    const git = d.world.repository.git;
    // The revert is in front of what waited longer.
    const landings = (try git.run(arena, &.{ "log", "--first-parent", "--reverse", "--format=%s", try std.fmt.allocPrint(arena, "{s}..main", .{landed}) })).?;
    var lines = std.mem.splitScalar(u8, landings, '\n');
    try testing.expect(std.mem.startsWith(u8, lines.next().?, "Merge take-out-bad-"));
    try testing.expect(std.mem.startsWith(u8, lines.next().?, "Merge lane/later "));
    try testing.expectEqual(null, try git.run(arena, &.{ "show", "main:src/b.zig" }));
    try testing.expectEqualStrings("1", (try git.run(arena, &.{ "show", "main:src/a.zig" })).?);
    const message = (try git.run(arena, &.{ "log", "-1", "--format=%B", "main~1" })).?;
    try testing.expect(std.mem.find(u8, message, "(Refs #8): bad is taken out again, web fails with it") != null);
    try testing.expect(std.mem.find(u8, message, "src/b.zig:1:1: error: no") != null);
    // Nor a path that only the machine has: a message with one is not taken.
    try testing.expect(std.mem.find(u8, message, "tmp/") == null);
    // No commit that came with it says that the issue is repaired: the repository's host closes an issue for these words in any of them.
    const words = (try git.run(arena, &.{ "log", "--format=%B", try std.fmt.allocPrint(arena, "{s}..main", .{landed}) })).?;
    try testing.expect(std.mem.find(u8, words, "Fixes #8") == null);
    try testing.expect(std.mem.find(u8, words, "This reverts") != null);
    // The notes of a nightly leave out what it names.
    try testing.expect(std.mem.find(u8, message, try std.fmt.allocPrint(arena, "\nTakes-out: {s}\n", .{landed})) != null);
    try testing.expect(std.mem.find(u8, try Io.Dir.cwd().readFileAlloc(testing.io, issues, arena, .unlimited), "reopen 8\n") != null);
    // The times say it too, and the checks have passed what main is now.
    const events = (try change_times.parse(arena, try Io.Dir.cwd().readFileAlloc(testing.io, d.settings.events, arena, .unlimited))).records;
    const out = for (events) |e| {
        if (e.event == .@"taken-out") break e;
    } else return error.NotTold;
    try testing.expectEqualStrings("bad", out.change);
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
}

test "what somebody landed by hand is not taken out by a program, and that is said once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    try d.world.change("batch", "main", "src/b.zig", "2", 8);
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    try d.world.repository.do(&.{ "merge", "-q", "--no-ff", "-m", "Merge lane/batch (Refs #8): ten changes, joined", d.world.candidates.getLast().commit });
    const landed = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = try Trial.log(arena, "src/b.zig") }});
    try t.work(arena);
    try testing.expectEqualStrings(landed, try d.at("main"));
    try testing.expectEqualStrings("stuck\npassed\n", try d.told());
    const said = (try d.lander.journal(arena))[0].text;
    try testing.expect(std.mem.find(u8, said, "web behind main: it fails with batch, which the lander did not land: ") != null);
}

test "the next round begins before the checks behind main do, and these ask once whether they may" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const asked = try std.fmt.allocPrint(arena, "{s}/asked", .{std.fs.path.dirname(d.settings.state).?});
    d.settings.may_begin = try arena.dupe([]const u8, &.{ "sh", "-c", try std.fmt.allocPrint(arena, "echo x >> {s}", .{asked}) });
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    var said: Io.Writer.Allocating = .init(arena);
    var landed = false;
    while (!landed) {
        _ = try turn(&d.lander, arena, &said.writer, true);
        landed = std.mem.find(u8, try d.told(), "landed one") != null;
    }
    // Another change waits. Nothing behind main has begun before its round has its checks.
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    d.fake.started.clearRetainingCapacity();
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = asked, .data = "" });
    for (0..4) |_| _ = try turn(&d.lander, arena, &said.writer, true);
    try testing.expectEqualStrings("tests", d.fake.started.items[0].name);
    var names: std.ArrayList(u8) = .empty;
    for (d.fake.started.items) |a| try names.print(arena, "{s} ", .{a.name});
    try testing.expect(std.mem.find(u8, names.items, "web mac ") != null);
    // Once for the round, and once for both checks that began in one turn: a look at each machine takes seconds.
    const n = (try Io.Dir.cwd().readFileAlloc(testing.io, asked, arena, .unlimited)).len / 2;
    try testing.expect(n <= 3);
}

test "the round is looked at again after every few checks behind main, and each of these gets its turn" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    var many: [9]Check = undefined;
    many[0] = Trial.table[0];
    for (many[1..], 0..) |*c, i| c.* = .{ .name = try std.fmt.allocPrint(arena, "behind-{d}", .{i}), .command = "x", .stands = .behind, .within = 3, .minutes = 9 };
    d.lander.checks = &many;
    _ = try step(&d.lander, arena);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    d.fake.started.clearRetainingCapacity();
    d.fake.slow = many_names: {
        var names: [8][]const u8 = undefined;
        for (many[1..], &names) |c, *n| n.* = c.name;
        break :many_names try arena.dupe([]const u8, &names);
    };
    var said: Io.Writer.Allocating = .init(arena);
    // The first turn begins some of them, and comes again without a pause.
    try testing.expectEqual(.again, try turn(&d.lander, arena, &said.writer, true));
    try testing.expect(d.fake.started.items.len > 0 and d.fake.started.items.len < 8);
    // A change that came meanwhile has its round before the last of them has begun.
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    var turns: usize = 0;
    while (try turn(&d.lander, arena, &said.writer, true) == .again) : (turns += 1) try testing.expect(turns < 20);
    var at: ?usize = null;
    for (d.fake.started.items, 0..) |a_, i| if (std.mem.eql(u8, a_.name, "tests")) {
        at = at orelse i;
    };
    try testing.expect(at.? < 8);
    // And all of them have had theirs, once.
    for (many[1..]) |c| {
        var n: usize = 0;
        for (d.fake.started.items) |a_| n += @intFromBool(std.mem.eql(u8, a_.name, c.name));
        try testing.expectEqual(1, n);
    }
    try testing.expectEqualStrings("", said.written());
}

test "a landing of text alone asks nothing behind main" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    try d.handIn("words", "main", "docs/x.md", "1", 7);
    try d.handIn("list", "main", "tools/wpt_loss_dispositions.txt", "1", 8);
    try t.work(arena);
    try testing.expectEqual(1, d.fake.started.items.len);
    try testing.expectEqualStrings("tests", d.fake.started.items[0].name);
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
}

test "a revert that does not pass itself is the integrator's to look at, and after an hour main goes back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    try d.handIn("bad", "main", "src/b.zig", "2", 8);
    try d.work();
    const landed = try d.at("main");
    // What a round says of the revert: it is told to go back for its message.
    d.settings.message_check = &.{"false"};
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = try Trial.log(arena, "src/b.zig") }});
    try t.work(arena);
    try testing.expect(std.mem.endsWith(u8, try d.told(), try std.fmt.allocPrint(arena, "stuck take-out-bad-{s}\n", .{landed[0..7]})));
    try testing.expectEqualStrings(landed, try d.at("main"));
    d.lander.now += 60 * 60;
    try t.work(arena);
    try testing.expectEqualStrings((try d.world.repository.git.run(arena, &.{ "rev-parse", try std.fmt.allocPrint(arena, "{s}^{{tree}}", .{d.world.main}) })).?, (try d.world.repository.git.run(arena, &.{ "rev-parse", "main^{tree}" })).?);
}

test "a failure that no change of the range is known for within an hour sends main back in one commit, and the rest comes again" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const git = d.world.repository.git;
    try d.handIn("before", "main", "src/a.zig", "1", 6);
    try t.work(arena);
    const proven = try d.at("main");
    try testing.expectEqualStrings(proven, (try good(&d.lander, arena)).?);
    // Two in the range of which one leaks now and then: no tree says which.
    try d.handIn("x", "main", "src/dom/b.zig", "2", 7);
    try d.handIn("y", "main", "src/dom/c.zig", "3", 8);
    try d.work();
    const landed = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = "crane-remote: tree {commit} clean\ntest\n+- test tests-dom 3 pass, 1 leak (4 total)\nerror: 'old_test.test.x' failed:\n       FAIL old_test.test.x (first run: leak, batch 0 position 0, seed 0x1; alone: pass pass)\nfailed command: x\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n" }});
    try t.work(arena);
    try testing.expectEqualStrings(landed, try d.at("main"));
    try testing.expect(std.mem.endsWith(u8, try d.told(), "stuck\n"));
    // One more lands meanwhile. Then the hour is over, and another one is ready: it waits until main has gone back.
    try d.handIn("later", "main", "src/css/d.zig", "4", 9);
    try d.work();
    d.lander.now += 60 * 60;
    _ = try step(&d.lander, arena);
    try d.handIn("last", "main", "src/css/e.zig", "5", 10);
    try t.work(arena);
    try testing.expectEqual(1, std.mem.count(u8, try d.told(), "goes_back\n"));
    try testing.expect(std.mem.find(u8, try d.told(), "went_back\n").? < std.mem.find(u8, try d.told(), "landed last\n").?);
    try testing.expectEqual(null, try git.run(arena, &.{ "show", "main:src/dom/b.zig" }));
    try testing.expectEqual(null, try git.run(arena, &.{ "show", "main:src/dom/c.zig" }));
    try testing.expectEqualStrings("4", (try git.run(arena, &.{ "show", "main:src/css/d.zig" })).?);
    // One commit went back, with the tree that had passed everything; then the clean one came again.
    try testing.expectEqualStrings((try git.run(arena, &.{ "rev-parse", try std.fmt.allocPrint(arena, "{s}^{{tree}}", .{proven}) })).?, (try git.run(arena, &.{ "rev-parse", "main~2^{tree}" })).?);
    try testing.expect(std.mem.find(u8, (try git.run(arena, &.{ "log", "-2", "--first-parent", "--format=%s", "main" })).?, "Merge again-later ") != null);
    try testing.expectEqualStrings(try d.at("main"), (try git.run(arena, &.{ "ls-remote", d.settings.remote, "refs/heads/main" })).?[0..40]);
    // The search went on, and ended as the first one did.
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/x.txt")).?, "it is one of 2 changes of which one is the cause") != null);
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
}

test "a check behind main that fails for a reason outside of the tree takes nobody out, and main does not go back for it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const base = try d.at("main");
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    const landed = try d.at("main");
    const said = "crane-remote: tree {commit} clean\nno room on the disk\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n";
    // Once: the same is asked again, and as long as that runs nobody counts the hour.
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = said }});
    d.fake.slow = &.{"whole-web"};
    for (0..3) |_| _ = try step(&d.lander, arena);
    d.lander.now += 2 * 60 * 60;
    for (0..3) |_| _ = try step(&d.lander, arena);
    try testing.expectEqualStrings(landed, try d.at("main"));
    try testing.expectEqualStrings("whole-web", d.fake.started.getLast().name);
    d.fake.slow = &.{};
    try t.work(arena);
    try testing.expectEqualStrings(landed, try d.at("main"));
    try testing.expectEqualStrings(landed, (try good(&d.lander, arena)).?);
    const told = for (try d.lander.journal(arena)) |e| {
        if (e.what == .chance) break e.text;
    } else return error.NotTold;
    try testing.expect(std.mem.startsWith(u8, told, "the check web: its issue: "));
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, told["the check web: its issue: ".len..], arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, text, "The check web fails now and then\n\n"));
    try testing.expect(std.mem.find(u8, text, "no room on the disk") != null);

    // Every time, and where it had passed as well: somebody has to look, and nothing else happens.
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    try d.work();
    const second = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{
        .{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{second[0..12]}), .exit = 1, .log = said },
        .{ .name = "whole-web", .exit = 1, .log = said },
    });
    try t.work(arena);
    d.lander.now += 2 * 60 * 60;
    try t.work(arena);
    try testing.expectEqualStrings(second, try d.at("main"));
    try testing.expect(std.mem.endsWith(u8, try d.told(), "stuck\n"));
    try testing.expect(std.mem.find(u8, (try d.lander.journal(arena))[(try d.lander.journal(arena)).len - 1].text, "web behind main: web failed twice and names nothing that failed: ") != null);
    try testing.expect(!std.mem.eql(u8, second, (try good(&d.lander, arena)).?));
    try testing.expect(!std.mem.eql(u8, base, (try good(&d.lander, arena)).?));

    try testing.expect(std.mem.find(u8, try d.told(), "takes_out") == null);
}

test "the search goes on after main went back, and whoever it does not name comes again" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const git = d.world.repository.git;
    try d.handIn("x", "main", "src/dom/b.zig", "2", 7);
    try d.handIn("y", "main", "src/dom/c.zig", "3", 8);
    try d.handIn("z", "main", "src/dom/d.zig", "4", 9);
    try d.work();
    const landed = try d.at("main");
    const first = try d.at("main~2");
    const said = "crane-remote: tree {commit} clean\ntest\n+- test tests-dom 3 pass, 1 fail (4 total)\nerror: 'old_test.test.x' failed:\n       FAIL old_test.test.x (first run: fail, batch 0 position 0, seed 0x1; alone: fail fail)\nfailed command: x\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n";
    const alone = try round_.questionName(arena, "old_test.test.x", "0x1");
    // It begins to fail with y. Main does not wait for that.
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{
        .{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = said },
        .{ .name = try std.fmt.allocPrint(arena, "{s}@{s}", .{ alone, landed[0..12] }), .exit = 1, .log = said },
        .{ .name = try std.fmt.allocPrint(arena, "{s}@{s}", .{ alone, (try d.at("main~1"))[0..12] }), .exit = 1, .log = said },
    });
    // The job at the first tree is asked for, and runs; the hour is over.
    d.fake.slow = try arena.dupe([]const u8, &.{try std.fmt.allocPrint(arena, "{s}@{s}", .{ alone, first[0..12] })});
    for (0..4) |_| _ = try step(&d.lander, arena);
    try testing.expectEqualStrings(landed, try d.at("main"));
    d.lander.now += 60 * 60;
    for (0..4) |_| _ = try step(&d.lander, arena);
    try testing.expect(std.mem.endsWith(u8, try d.told(), "went_back\n"));
    d.fake.slow = &.{};
    try t.work(arena);
    try testing.expectEqualStrings("2", (try git.run(arena, &.{ "show", "main:src/dom/b.zig" })).?);
    try testing.expectEqual(null, try git.run(arena, &.{ "show", "main:src/dom/c.zig" }));
    try testing.expectEqualStrings("4", (try git.run(arena, &.{ "show", "main:src/dom/d.zig" })).?);
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/y.txt")).?, "web fails with it") != null);
    try testing.expectEqual(null, try d.lander.fileText(arena, "search.json"));
}

test "who is found while main is about to go back is taken out, and main stays where it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const git = d.world.repository.git;
    try d.handIn("x", "main", "src/dom/b.zig", "2", 7);
    try d.handIn("y", "main", "src/dom/c.zig", "3", 8);
    try d.work();
    const landed = try d.at("main");
    const first = try d.at("main~1");
    const said = "crane-remote: tree {commit} clean\ntest\n+- test tests-dom 3 pass, 1 fail (4 total)\nerror: 'old_test.test.x' failed:\n       FAIL old_test.test.x (first run: fail, batch 0 position 0, seed 0x1; alone: fail fail)\nfailed command: x\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n";
    const alone = try round_.questionName(arena, "old_test.test.x", "0x1");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{
        .{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = said },
        .{ .name = try std.fmt.allocPrint(arena, "{s}@{s}", .{ alone, landed[0..12] }), .exit = 1, .log = said },
    });
    d.fake.slow = try arena.dupe([]const u8, &.{ try std.fmt.allocPrint(arena, "{s}@{s}", .{ alone, first[0..12] }), "mac" });
    for (0..4) |_| _ = try step(&d.lander, arena);
    d.lander.now += 60 * 60;
    // The commit that main would go back to is there, and its release is being started once more.
    for (0..2) |_| _ = try step(&d.lander, arena);
    try testing.expect(std.mem.endsWith(u8, try d.told(), "goes_back\n"));
    try testing.expect((try d.lander.fileText(arena, "wayback.json")) != null);
    // Now the answer comes.
    d.fake.slow = &.{};
    try t.work(arena);
    try testing.expectEqual(null, try git.run(arena, &.{ "show", "main:src/dom/c.zig" }));
    try testing.expectEqualStrings("2", (try git.run(arena, &.{ "show", "main:src/dom/b.zig" })).?);
    try testing.expect(std.mem.find(u8, try d.told(), "went_back") == null);
    try testing.expectEqual(null, try d.lander.fileText(arena, "wayback.json"));
}

test "the checkout of a commit stays as long as a job of it runs, whichever round ends" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    const first = try d.at("main");
    _ = try step(&d.lander, arena);
    const checkout: Git = .{ .io = testing.io, .dir = try std.fmt.allocPrint(arena, "{s}/land/{s}", .{ d.settings.checkouts, first[0..12] }) };
    try testing.expectEqualStrings(first, (try checkout.commit(arena, "HEAD")).?);
    // The checks behind main work in it while another round lands.
    d.fake.running = &.{first};
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    try d.work();
    try testing.expectEqualStrings(first, (try checkout.commit(arena, "HEAD")) orelse "it is gone");
    d.fake.running = &.{};
    try d.handIn("three", "main", "src/c.zig", "3", 9);
    try d.work();
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, checkout.dir, .{}));
}

test "an end that names nothing takes nobody out and touches no issue, wherever it passes; behind what somebody took out himself the check goes on" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The two of December 30, 2026: the landing changed a test alone, so the programs of both commits were one, and what
    // compares them has nothing to compare. On the commit before it, it had. And a linker's words, which name no file.
    for ([_][]const u8{
        "INPUT CHECK FAILED: the tip and the base are one binary (sha256 0b5c)\nSTOP: no verdict",
        "INPUT CHECK FAILED: the base and the tip are one runner (sha256 9d11)\nSTOP: no comparison",
        "test\n+- compile exe x debug native 1 errors\nerror: undefined symbol: _x\nfailed command: x",
        "it is wrong\ntest\n+- run exe x failure\nfailed command: x",
    }) |said| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var t: Trial = .{};
        try t.init(arena, &tmp.sub_path);
        const d = &t.d;
        const here = std.fs.path.dirname(d.settings.state).?;
        d.settings.reopen = try arena.dupe([]const u8, &.{ "sh", "-c", try std.fmt.allocPrint(arena, "echo reopen $1 >> {s}/closed", .{here}), "sh", "{issues}" });
        try d.handIn("one", "main", "src/a.zig", "1", 7);
        try d.handIn("two", "main", "src/b.zig", "2", 8);
        try d.work();
        const landed = try d.at("main");
        const log = try std.fmt.allocPrint(arena, "crane-remote: tree {{commit}} clean\n{s}\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n", .{said});
        d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{
            .{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{landed[0..12]}), .exit = 1, .log = log },
            .{ .name = try std.fmt.allocPrint(arena, "whole-web@{s}", .{landed[0..12]}), .exit = 1, .log = log },
        });
        try t.work(arena);
        d.lander.now += 2 * 60 * 60;
        try t.work(arena);
        try testing.expectEqualStrings(landed, try d.at("main"));
        try testing.expectEqualStrings("", try d.at("ready/take-out-two-"));
        try testing.expect(std.mem.endsWith(u8, try d.told(), "stuck\n"));
        try testing.expect(std.mem.find(u8, try d.told(), "takes_out") == null);
        try testing.expect(std.mem.find(u8, try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/closed", .{here}), arena, .unlimited), "reopen") == null);

        // Somebody looked, and it is that landing after all.
        const git = d.world.repository.git;
        try d.world.repository.do(&.{ "switch", "-q", "-c", "lane/undo", "main" });
        try d.world.repository.do(&.{ "revert", "--no-edit", "-m", "1", landed });
        const c: join.Candidate = .{ .change = "undo", .branch = "lane/undo", .commit = (try git.commit(arena, "HEAD")).?, .handed_in = 9, .message = "" };
        try d.world.repository.do(&.{ "switch", "-q", "main" });
        try d.paper(c, "Merge lane/undo: two comes out (Refs #8)\n", 9);
        try t.work(arena);
        try testing.expectEqual(null, try git.run(arena, &.{ "show", "main:src/b.zig" }));
        try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
    }
}

test "no check takes a commit that has what was taken out again, and what measures does not stop there" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &.{ Trial.table[0], .{ .name = "pair", .command = "pair {base} {commit}", .stands = .behind, .within = 5, .apart = true, .minutes = 9 } };
    d.settings.labels = &.{ "sh", "-c", "[ $1 = 7 ] || [ $1 = 8 ] || [ $1 = 9 ] || exit 0; echo perf", "sh", "{issue}" };
    _ = try step(&d.lander, arena);
    const before = try d.at("main");
    try d.handIn("fast", "main", "src/a.zig", "1", 7);
    try d.work();
    const slow = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{ .{ .name = try std.fmt.allocPrint(arena, "pair@{s}", .{slow[0..12]}), .exit = 1, .log = "crane-remote: tree {commit} clean\nlander: row dom.many memory: 1.040\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n" }, .{ .name = try std.fmt.allocPrint(arena, "again-pair-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, "dom.many")))}), .exit = 1, .log = "crane-remote: tree {commit} clean\nlander: row dom.many memory: 1.040\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n" } });
    // What lands with the revert is of speed too, and so is the revert, by the issue that it names.
    try d.handIn("other", "main", "src/c.zig", "3", 9);
    try t.work(arena);
    try testing.expectEqual(null, try d.world.repository.git.run(arena, &.{ "show", "main:src/a.zig" }));
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
    var asked: std.ArrayList(u8) = .empty;
    for (d.fake.started.items) |a| if (std.mem.eql(u8, a.name, "pair")) try asked.print(arena, "{s}\n", .{a.command});
    try testing.expect(std.mem.startsWith(u8, asked.items, try std.fmt.allocPrint(arena, "pair {s} {s}\n", .{ before, slow })));
    // Once on that landing, and then from the commit that it passed to one that has the revert.
    try testing.expectEqual(1, std.mem.count(u8, asked.items, try std.fmt.allocPrint(arena, " {s}\n", .{slow})));
}

test "what measures takes a landing of speed by itself, by its category or its issue's label, and one of which nobody says it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &.{ Trial.table[0], .{ .name = "pair", .command = "pair {base} {commit}", .stands = .behind, .within = 5, .apart = true, .minutes = 9 } };
    d.settings.labels = &.{ "sh", "-c", "[ $1 != 8 ] || exit 1; [ $1 = 9 ] && echo area && echo perf || echo area", "sh", "{issue}" };
    _ = try step(&d.lander, arena);
    for ([_][]const u8{ "a", "b", "quick", "c", "said", "d" }, 7..) |name, issue| {
        try d.handIn(name, "main", try std.fmt.allocPrint(arena, "src/{s}.zig", .{name}), "x", @intCast(issue));
        if (std.mem.eql(u8, name, "said")) try d.paper(d.world.candidates.getLast(), "Merge lane/said: x\n\nFixes #11\nRelease-note-category: Performance\n", 11);
    }
    try d.work();
    for (0..12) |_| _ = try step(&d.lander, arena);
    var got: std.ArrayList(u8) = .empty;
    for (d.fake.started.items) |a| if (std.mem.eql(u8, a.name, "pair")) {
        var words = std.mem.tokenizeScalar(u8, a.command, ' ');
        _ = words.next();
        const from = words.next().?;
        const subjects = (try d.world.repository.git.run(arena, &.{ "log", "--first-parent", "--reverse", "--format=%s", try std.fmt.allocPrint(arena, "{s}..{s}", .{ from, words.next().? }) })).?;
        var lines = std.mem.tokenizeScalar(u8, subjects, '\n');
        try got.append(arena, '[');
        while (lines.next()) |l| {
            var w = std.mem.tokenizeAny(u8, l, " /");
            _ = w.next();
            _ = w.next();
            try got.print(arena, "{s} ", .{w.next().?});
        }
        try got.append(arena, ']');
    };
    try testing.expectEqualStrings("[a ][b ][quick ][c ][said ][d ]", got.items);

    // Shared measurements hid too much: each has its own.
    try d.lander.write(arena, "single/always.json", .{ .day = "x" });
    for ([_][]const u8{ "e", "f" }, 20..) |name, issue| try d.handIn(name, "main", try std.fmt.allocPrint(arena, "src/{s}.zig", .{name}), "x", @intCast(issue));
    try d.work();
    const before = d.fake.started.items.len;
    for (0..6) |_| _ = try step(&d.lander, arena);
    try testing.expectEqual(before + 2, d.fake.started.items.len);
}

test "a check that may take its time takes the newest commit that the quick ones have passed" {
    const checks = [_]Check{ .{ .name = "q1", .stands = .behind, .within = 3, .minutes = 1 }, .{ .name = "q2", .stands = .behind, .within = 3, .minutes = 1 }, .{ .name = "slow", .stands = .behind, .within = 5, .minutes = 1 } };
    const chain = [_][]const u8{ "5", "4", "3", "2", "1" };
    const passes = [_]Pass{
        .{ .check = "q1", .passed = &.{ "1", "3", "4" } },
        .{ .check = "q2", .passed = &.{ "1", "2", "3" } },
        .{ .check = "slow", .passed = &.{"1"} },
    };
    try testing.expectEqualStrings("3", pick(&chain, &passes, &passes[2], &checks, false, &.{}).?);
    try testing.expectEqualStrings("5", pick(&chain, &passes, &passes[0], &checks, true, &.{}).?);
    // What was taken out again is in that one still, and only the revert may say something new.
    try testing.expectEqualStrings("5", pick(&chain, &passes, &passes[2], &checks, false, &.{.{ .landed = 3, .out = 1 }}).?);
    try testing.expect(hasUndone(&.{.{ .landed = 3, .out = 1 }}, &chain, "2") and !hasUndone(&.{.{ .landed = 3, .out = 1 }}, &chain, "4") and !hasUndone(&.{.{ .landed = 3, .out = 1 }}, &chain, "1"));
    try testing.expectEqualStrings("1", lastGood(&chain, &passes, .but_daily).?);
    // Nothing between its own last one and main has been passed by both: it does not wait for them.
    const later = [_]Pass{ passes[0], passes[1], .{ .check = "slow", .passed = &.{ "1", "3" } } };
    try testing.expectEqualStrings("5", pick(&chain, &later, &later[2], &checks, false, &.{}).?);
    try testing.expectEqualStrings("3", lastGood(&chain, &later, .but_daily).?);
    const newest = [_]Pass{.{ .check = "slow", .passed = &.{"5"} }};
    try testing.expectEqual(null, pick(&chain, &newest, &newest[0], &checks, false, &.{}));
}

test "a check beside another one takes the commit that that one stands at, or the newest that it passed" {
    const chain = [_][]const u8{ "5", "4", "3", "2", "1" };
    const own: Pass = .{ .check = "pictures", .passed = &.{ "1", "2" } };
    const web: Pass = .{ .check = "web", .passed = &.{ "1", "2", "3" }, .at = "5" };
    try testing.expectEqualStrings("5", commitBeside(&chain, &own, &web, &.{}).?);
    const ended: Pass = .{ .check = "web", .passed = web.passed };
    try testing.expectEqualStrings("3", commitBeside(&chain, &own, &ended, &.{}).?);
    // It has that one, or the other one has never come to anything newer.
    try testing.expectEqual(null, commitBeside(&chain, &.{ .check = "pictures", .passed = &.{ "1", "3" } }, &ended, &.{}));
    try testing.expectEqual(null, commitBeside(&chain, &own, &.{ .check = "web", .passed = &.{"1"} }, &.{}));
    // What was taken out again is in the third.
    try testing.expectEqual(null, commitBeside(&chain, &own, &ended, &.{.{ .landed = 3, .out = 1 }}));
    // Where the other one found something nobody follows it, but what it passed before is there.
    for ([_]Pass{ .{ .check = "web", .passed = web.passed, .at = "5", .failed = 7 }, .{ .check = "web", .passed = web.passed, .at = "5", .waits_for = &.{"out"} }, .{ .check = "web", .passed = web.passed, .at = "5", .told = "why" } }) |red| try testing.expectEqualStrings("3", commitBeside(&chain, &own, &red, &.{}).?);
}

test "a check beside another one begins when that one does, waits for its next, and after two hours or for the night goes by itself" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]bool{ false, true }) |of_the_night| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var t: Trial = .{};
        try t.init(arena, &tmp.sub_path);
        const d = &t.d;
        d.lander.checks = &.{ Trial.table[0], Trial.table[1], .{ .name = "pictures", .command = "pictures", .stands = .behind, .within = 5, .beside = "web", .minutes = 9 } };
        _ = try step(&d.lander, arena);
        const askedOf = struct {
            fn askedOf(desk: *const land.Desk) []const u8 {
                var last: []const u8 = "";
                for (desk.fake.started.items) |a| if (std.mem.eql(u8, a.name, "pictures")) {
                    last = a.commit;
                };
                return last;
            }
        }.askedOf;
        // The web tests run on and on.
        d.fake.slow = &.{"web"};
        try d.handIn("one", "main", "src/a.zig", "1", 7);
        try d.work();
        const one = try d.at("main");
        const landed = try std.fmt.parseInt(i64, (try join.lines(arena, d.world.repository.git, &.{ "log", "-1", "--format=%ct", "main", "--" }))[0], 10);
        d.lander.now = landed + 60;
        try t.work(arena);
        try testing.expectEqualStrings(one, askedOf(d));
        // They have not come to the next landing.
        try d.handIn("two", "main", "src/b.zig", "2", 8);
        try d.work();
        const two = try d.at("main");
        try t.work(arena);
        try testing.expectEqualStrings(one, askedOf(d));
        if (of_the_night) {
            try d.lander.write(arena, "night.json", Night{ .day = try land.dayOf(arena, d.lander.now), .commit = two, .had = two });
        } else d.lander.now += beside_at_most + 120;
        try t.work(arena);
        try testing.expectEqualStrings(two, askedOf(d));
        // It is said once, and only where somebody waited.
        try testing.expectEqual(@intFromBool(!of_the_night), std.mem.count(u8, try d.toldInFull(arena), "pictures goes by itself: web has come to nothing newer than"));
    }
}

test "the integrator names the night's commit in the afternoon: each check takes it next, and eight o'clock leaves it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    // December 31, 2026, 6:00 PM ET.
    const six = 1_798_765_200 - 2 * std.time.s_per_hour;
    d.lander.now = six;
    d.fake.slow = &.{"mac"};
    try d.handIn("one", "main", "src/a.zig", "1", 5);
    try t.work(arena);
    try d.handIn("two", "main", "src/b.zig", "2", 6);
    try t.work(arena);
    const named = try d.at("main");
    try d.lander.write(arena, "night.json", Night{ .day = "2026-12-31", .commit = named, .had = named });
    try d.handIn("three", "main", "src/c.zig", "3", 7);
    try t.work(arena);
    const macAt = struct {
        fn macAt(desk: *const land.Desk) []const u8 {
            var last: []const u8 = "";
            for (desk.fake.started.items) |a| if (std.mem.eql(u8, a.name, "mac")) {
                last = a.commit;
            };
            return last;
        }
    }.macAt;
    d.fake.slow = &.{try std.fmt.allocPrint(arena, "mac@{s}", .{named[0..12]})};
    try t.work(arena);
    try testing.expectEqualStrings(named, macAt(d));
    d.lander.now = six + 3 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqualStrings(named, (try d.lander.read(arena, Night, "night.json")).?.commit);
    // Yesterday's says nothing of today.
    d.fake.slow = &.{};
    d.lander.now = six + std.time.s_per_day;
    try t.work(arena);
    try testing.expectEqualStrings(try d.at("main"), macAt(d));
}

test "in the evening every check takes one and the same commit next, for the nightly; without one the nightly has what stands in front and the web tests" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    const proven = struct {
        fn proven(desk: *land.Desk, a: Allocator) ![]const u8 {
            return (try desk.world.repository.git.run(a, &.{ "ls-remote", desk.settings.remote, "refs/heads/proven" })).?[0..40];
        }
    }.proven;
    const at = struct {
        /// The commit at which `check` runs or ran last.
        fn at(desk: *const land.Desk, check: []const u8) []const u8 {
            var last: []const u8 = "";
            for (desk.fake.started.items) |a| if (std.mem.eql(u8, a.name, check)) {
                last = a.commit;
            };
            return last;
        }
    }.at;
    // December 31, 2026, 8:00 PM ET.
    const eight = 1_798_765_200;
    d.lander.now = eight - 2 * std.time.s_per_hour;
    try d.handIn("one", "main", "src/a.zig", "1", 5);
    d.fake.slow = &.{"mac"};
    try t.work(arena);
    const first = try d.at("main");
    // Eight o'clock comes with the slow check still at the first one, and one landing more. What lands later is not the night's.
    try d.handIn("two", "main", "src/b.zig", "2", 6);
    try t.work(arena);
    const second = try d.at("main");
    d.lander.now = eight;
    try t.work(arena);
    try d.handIn("three", "main", "src/c.zig", "3", 7);
    try t.work(arena);
    const third = try d.at("main");
    try testing.expectEqualStrings(third, at(d, "web"));
    try testing.expectEqualStrings(first, at(d, "mac"));
    d.lander.now = eight + std.time.s_per_hour;
    d.fake.slow = &.{try std.fmt.allocPrint(arena, "mac@{s}", .{second[0..12]})};
    try t.work(arena);
    try testing.expectEqualStrings(second, at(d, "mac"));
    try testing.expectEqualStrings(first, try proven(d, arena));
    // It has passed everything: the nightly is made of it.
    d.fake.slow = &.{};
    try t.work(arena);
    try testing.expectEqualStrings(third, try good(&d.lander, arena) orelse "");
    try testing.expectEqualStrings(third, try proven(d, arena));
    // Half past one: there is a newer one than the last nightly had, and nobody is told anything.
    d.lander.now = eight + 5 * std.time.s_per_hour + 31 * std.time.s_per_min;
    try t.work(arena);
    try testing.expectEqual(0, std.mem.count(u8, try d.told(), "for_the_night\n"));
    // The next night the slow check has no end at all: at half past one the nightly gets what the web tests passed, and that is said once.
    d.lander.now = eight + std.time.s_per_day;
    d.fake.slow = &.{"mac"};
    try d.handIn("four", "main", "src/d.zig", "4", 8);
    try t.work(arena);
    const fourth = try d.at("main");
    d.lander.now = eight + std.time.s_per_day + 5 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqualStrings(third, try proven(d, arena));
    d.lander.now += 31 * std.time.s_per_min;
    try t.work(arena);
    try testing.expectEqualStrings(fourth, try proven(d, arena));
    d.lander.now += 60;
    try t.work(arena);
    try testing.expectEqual(1, std.mem.count(u8, try d.told(), "for_the_night\n"));
    // And it stays there: what has passed everything is older.
    try testing.expectEqualStrings(fourth, try proven(d, arena));
}

test "the night's commit is measured in one step, and behind the nightly each landing of speed in it by itself, the oldest first, until the day begins" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    // December 31, 2026, 8:00 PM ET.
    const eight = 1_798_765_200;
    d.lander.now = eight - std.time.s_per_hour;
    d.lander.checks = &.{ Trial.table[0], .{ .name = "pair", .command = "pair {base} {commit}", .stands = .behind, .within = 5, .apart = true, .minutes = 9 } };
    d.settings.labels = &.{ "sh", "-c", "[ $1 -gt 20 ] && echo perf || echo area", "sh", "{issue}" };
    _ = try step(&d.lander, arena);
    const zero = try d.at("main");
    var at: [4][]const u8 = undefined;
    for ([_][]const u8{ "a", "quick", "b", "fast" }, [_]u32{ 7, 21, 8, 22 }, &at) |name, issue, *commit| {
        try d.handIn(name, "main", try std.fmt.allocPrint(arena, "src/{s}.zig", .{name}), "x", issue);
        try d.work();
        commit.* = try d.at("main");
    }
    const commands = struct {
        fn commands(desk: *const land.Desk, a: Allocator, name: []const u8) ![]const u8 {
            var out: std.ArrayList([]const u8) = .empty;
            for (desk.fake.started.items) |j| if (std.mem.eql(u8, j.name, name)) try out.append(a, j.command);
            return std.mem.join(a, "|", out.items);
        }
    }.commands;
    d.lander.now = eight;
    try t.work(arena);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "pair {s} {s}", .{ zero, at[3] }), try commands(d, arena, "pair"));
    // Not while the nightly is made.
    d.lander.now = eight + 8 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqualStrings("", try commands(d, arena, "single-pair"));
    // A quarter past four; and at eight what runs is heard, and the next one waits for another night.
    d.lander.now += 15 * std.time.s_per_min;
    d.fake.slow = &.{"single-pair"};
    try t.work(arena);
    const first = try std.fmt.allocPrint(arena, "pair {s} {s}", .{ at[0], at[1] });
    try testing.expectEqualStrings(first, try commands(d, arena, "single-pair"));
    d.lander.now = eight + 12 * std.time.s_per_hour;
    d.fake.slow = &.{};
    try t.work(arena);
    try testing.expectEqualStrings(first, try commands(d, arena, "single-pair"));
    try testing.expectEqual(1, std.mem.count(u8, try d.told(), "alone"));
    // The next one is over its bar. That is told by its name, and nothing is taken out.
    d.lander.now += 20 * std.time.s_per_hour + 15 * std.time.s_per_min;
    const over = "crane-remote: tree {commit} clean\nlander: row url.parse instructions 1.041\ncrane-remote: exit 1 at 4:51 AM ET 2027-01-02\n";
    d.fake.ends = &.{
        .{ .name = "single-pair", .exit = 1, .log = over },
        .{ .name = try std.fmt.allocPrint(arena, "again-single-pair-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, "url.parse")))}), .exit = 1, .log = over },
    };
    try t.work(arena);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s}|pair {s} {s}", .{ first, at[2], at[3] }), try commands(d, arena, "single-pair"));
    const said = for (try d.lander.journal(arena)) |e| {
        if (e.what == .hidden_loss) break e;
    } else return error.NotTold;
    try testing.expectEqualStrings("fast", said.change);
    try testing.expect(std.mem.find(u8, try d.told(), "takes_out") == null);
    // Nobody is measured twice.
    const all = d.fake.started.items.len;
    d.lander.now += std.time.s_per_day;
    try t.work(arena);
    try testing.expectEqual(all, d.fake.started.items.len);
}

test "a daily check with an hour waits for it, each day" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "late", .command = "all of it", .stands = .behind, .within = 24, .daily = true, .from = 17, .minutes = 9 }});
    const began = struct {
        fn began(desk: *const land.Desk) usize {
            var n: usize = 0;
            for (desk.fake.started.items) |a| n += @intFromBool(std.mem.eql(u8, a.name, "late"));
            return n;
        }
    }.began;
    // Two minutes before five in the afternoon, Eastern Time.
    d.lander.now = 1_798_765_200 - 3 * std.time.s_per_hour - 120;
    try testing.expectEqual(16 * 60 + 58, minuteOfDay(d.lander.now));
    _ = try step(&d.lander, arena);
    for (1..3) |day| {
        try d.handIn(try std.fmt.allocPrint(arena, "change{d}", .{day}), "main", try std.fmt.allocPrint(arena, "src/{d}.zig", .{day}), "1", @intCast(5 + day));
        try t.work(arena);
        try testing.expectEqual(day - 1, began(d));
        d.lander.now += 180;
        try t.work(arena);
        try testing.expectEqual(day, began(d));
        d.lander.now += std.time.s_per_day - 180;
    }
}

test "a daily check begins once a day, on the commit that the others have passed, and holds nothing back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "daily", .command = "all of it", .stands = .behind, .within = 24, .daily = true, .minutes = 9 }});
    _ = try step(&d.lander, arena);
    const began = struct {
        fn began(desk: *const land.Desk) usize {
            var n: usize = 0;
            for (desk.fake.started.items) |a| n += @intFromBool(std.mem.eql(u8, a.name, "daily"));
            return n;
        }
    }.began;
    try d.handIn("one", "main", "src/a.zig", "1", 6);
    try t.work(arena);
    const first = try d.at("main");
    try testing.expectEqual(1, began(d));
    // It runs still, and that commit is proven.
    d.fake.slow = &.{"daily"};
    d.lander.now += std.time.s_per_day;
    try d.handIn("two", "main", "src/b.zig", "2", 7);
    try t.work(arena);
    const second = try d.at("main");
    try testing.expectEqual(2, began(d));
    try testing.expectEqualStrings(second, d.fake.started.getLast().commit);
    try testing.expectEqualStrings(second, (try good(&d.lander, arena)).?);
    d.fake.slow = &.{};
    try t.work(arena);
    // The same day has no second one; the next day has, and takes out what it finds, once.
    try d.handIn("bad", "main", "src/c.zig", "3", 8);
    d.fake.ends = &.{.{ .name = "daily", .exit = 1, .log = try Trial.log(arena, "src/c.zig") }};
    try t.work(arena);
    try testing.expectEqual(2, began(d));
    try testing.expect(!std.mem.eql(u8, first, try d.at("main")));
    d.lander.now += std.time.s_per_day;
    try t.work(arena);
    try testing.expectEqual(3, began(d));
    try testing.expectEqual(1, std.mem.count(u8, try d.told(), "takes_out bad\n"));
    try testing.expectEqual(null, try d.world.repository.git.run(arena, &.{ "show", "main:src/c.zig" }));
    // Nobody waits an hour for it, and main does not go back.
    d.fake.ends = &.{.{ .name = "daily", .exit = 1, .log = "crane-remote: tree {commit} clean\nSegmentation fault\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n" }};
    d.lander.now += std.time.s_per_day;
    try d.handIn("last", "main", "src/d.zig", "4", 9);
    try t.work(arena);
    d.lander.now += 2 * 60 * 60;
    try t.work(arena);
    try testing.expect(std.mem.find(u8, try d.told(), "goes_back") == null);
    try testing.expectEqualStrings("4", (try d.world.repository.git.run(arena, &.{ "show", "main:src/d.zig" })).?);
}

/// How often `check` was begun.
fn beganOf(d: *const land.Desk, check: []const u8) usize {
    var n: usize = 0;
    for (d.fake.started.items) |a| n += @intFromBool(std.mem.eql(u8, a.name, check));
    return n;
}

test "a check of twice a day begins at noon and for the night's commit, and a nightly waits for it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "arm", .command = "arm tests", .stands = .behind, .within = 12, .twice = true, .minutes = 9 }});
    // December 31, 2026, 10:00 AM ET.
    const ten = 1_798_765_200 - 10 * std.time.s_per_hour;
    d.lander.now = ten;
    _ = try step(&d.lander, arena);
    const before = try d.at("main");
    try d.handIn("one", "main", "src/a.zig", "1", 5);
    try t.work(arena);
    try testing.expectEqual(0, beganOf(d, "arm"));
    // Not proven: a nightly has every check behind it.
    try testing.expectEqualStrings(before, (try good(&d.lander, arena)).?);
    d.lander.now = ten + 2 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(1, beganOf(d, "arm"));
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
    // No second one in the afternoon.
    try d.handIn("two", "main", "src/b.zig", "2", 6);
    d.lander.now += 3 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(1, beganOf(d, "arm"));
    // Eight o'clock: the night's commit, and nothing that lands later.
    const night = try d.at("main");
    d.lander.now = ten + 10 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(2, beganOf(d, "arm"));
    try testing.expectEqualStrings(night, (try good(&d.lander, arena)).?);
    try d.handIn("three", "main", "src/c.zig", "3", 7);
    try t.work(arena);
    d.lander.now = ten + std.time.s_per_day;
    try t.work(arena);
    try testing.expectEqual(2, beganOf(d, "arm"));
    d.lander.now += 2 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(3, beganOf(d, "arm"));
}

test "a check of the night alone begins for the night's commit, and a nightly waits for it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "seeds", .command = "random pages", .stands = .behind, .within = 12, .nights = true, .minutes = 9 }});
    // December 31, 2026, 10:00 AM ET.
    const ten = 1_798_765_200 - 10 * std.time.s_per_hour;
    d.lander.now = ten;
    _ = try step(&d.lander, arena);
    const before = try d.at("main");
    try d.handIn("one", "main", "src/a.zig", "1", 5);
    try t.work(arena);
    // Nor in the afternoon.
    d.lander.now = ten + 5 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(0, beganOf(d, "seeds"));
    try testing.expectEqualStrings(before, (try good(&d.lander, arena)).?);
    const night = try d.at("main");
    d.lander.now = ten + 10 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(1, beganOf(d, "seeds"));
    try testing.expectEqualStrings(night, (try good(&d.lander, arena)).?);
    try d.handIn("two", "main", "src/b.zig", "2", 6);
    try t.work(arena);
    d.lander.now += std.time.s_per_hour;
    try t.work(arena);
    try testing.expectEqual(1, beganOf(d, "seeds"));
}

test "what the check of the night alone finds is told with the landing that it came with, and the integrator decides" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "seeds", .command = "random pages", .stands = .behind, .within = 12, .nights = true, .minutes = 9 }});
    // December 31, 2026, 8:00 PM ET.
    const evening_ = 1_798_765_200;
    d.lander.now = evening_ - std.time.s_per_hour;
    _ = try step(&d.lander, arena);
    const before = try d.at("main");
    try d.handIn("good", "main", "src/a.zig", "1", 5);
    try t.work(arena);
    try d.handIn("bad", "main", "src/b.zig", "2", 6);
    try t.work(arena);
    const landed = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "seeds@{s}", .{landed[0..12]}), .exit = 1, .log = try Trial.log(arena, "src/b.zig") }});
    try d.lander.write(arena, "night.json", Night{ .day = "2026-12-30", .commit = before, .had = before });
    d.lander.now = evening_;
    try t.work(arena);
    d.lander.now += 2 * std.time.s_per_hour;
    try t.work(arena);
    // Nor does a nightly go out without it, as it does when a check could not run.
    d.lander.now = evening_ + 5 * std.time.s_per_hour + 45 * std.time.s_per_min;
    try t.work(arena);
    try testing.expect(std.mem.find(u8, try d.told(), "for_the_night") == null);
    try testing.expect(std.mem.find(u8, try d.told(), "takes_out") == null);
    try testing.expect(std.mem.find(u8, try d.told(), "goes_back") == null);
    try testing.expectEqualStrings(landed, try d.at("main"));
    const said = for (try d.lander.journal(arena)) |e| {
        if (e.what == .stuck) break e.text;
    } else return error.NobodyWasTold;
    for ([_][]const u8{ "seeds", "bad", "the integrator decides" }) |words| try testing.expect(std.mem.find(u8, said, words) != null);
    // Said once, and the commit is not proven.
    try testing.expectEqual(1, std.mem.count(u8, try d.told(), "stuck"));
    try testing.expectEqualStrings(before, (try good(&d.lander, arena)).?);
}

test "what a check of twice a day finds is taken out, and the check looks at once whether that was all" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "arm", .command = "arm tests", .stands = .behind, .within = 12, .twice = true, .minutes = 9 }});
    const midday = 1_798_765_200 - 8 * std.time.s_per_hour;
    d.lander.now = midday - 60;
    _ = try step(&d.lander, arena);
    try d.handIn("good", "main", "src/a.zig", "1", 5);
    try t.work(arena);
    try d.handIn("bad", "main", "src/b.zig", "2", 6);
    try t.work(arena);
    const landed = try d.at("main");
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "arm@{s}", .{landed[0..12]}), .exit = 1, .log = try Trial.log(arena, "src/b.zig") }});
    d.lander.now = midday;
    try t.work(arena);
    try testing.expectEqual(1, std.mem.count(u8, try d.told(), "takes_out bad\n"));
    try testing.expectEqual(null, try d.world.repository.git.run(arena, &.{ "show", "main:src/b.zig" }));
    // At the landing, and at the one that took it out.
    try testing.expectEqual(2, beganOf(d, "arm"));
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
    try d.handIn("later", "main", "src/c.zig", "3", 7);
    try t.work(arena);
    try testing.expectEqual(2, beganOf(d, "arm"));
}

test "main does not go back for a check of twice a day, nor to its last commit for another one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{.{ .name = "arm", .command = "arm tests", .stands = .behind, .within = 12, .twice = true, .minutes = 9 }});
    const midday = 1_798_765_200 - 8 * std.time.s_per_hour;
    d.lander.now = midday;
    _ = try step(&d.lander, arena);
    const nameless = "crane-remote: tree {commit} clean\nSegmentation fault\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n";
    d.fake.ends = &.{.{ .name = "arm", .exit = 1, .log = nameless }};
    try d.handIn("one", "main", "src/a.zig", "1", 5);
    try t.work(arena);
    try testing.expect(beganOf(d, "arm") > 0);
    d.lander.now += 2 * std.time.s_per_hour;
    try t.work(arena);
    try testing.expect(std.mem.find(u8, try d.told(), "goes_back") == null);
    // The others passed `one`. What one of them cannot name afterwards sends main back to that, and not to this morning's.
    const all = try d.at("main");
    const fails = try arena.dupe(jobs_.Fake.End, &.{ .{ .name = "arm", .exit = 1, .log = nameless }, .{ .name = "web", .exit = 1, .log = try Trial.log(arena, "src/nobody.zig") }, .{ .name = try std.fmt.allocPrint(arena, "web@{s}", .{all[0..12]}) } });
    d.fake.ends = fails;
    try d.handIn("two", "main", "src/b.zig", "2", 6);
    try t.work(arena);
    d.lander.now += 2 * std.time.s_per_hour;
    for (0..20) |_| _ = try step(&d.lander, arena);
    const way = for (try d.lander.journal(arena)) |e| {
        if (e.what == .goes_back) break e.text;
    } else return error.DidNotGoBack;
    try testing.expect(std.mem.startsWith(u8, way, try std.fmt.allocPrint(arena, "to {s}: web fails", .{all[0..9]})));
}

test "what a round did in front at the same commit, with the same command, is not done again behind main" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = .{};
    try t.init(arena, &tmp.sub_path);
    const d = &t.d;
    d.lander.checks = &(Trial.table ++ [_]Check{
        .{ .name = "tools", .command = "tool tests", .when = .{ .paths = &.{"tools/**"} }, .minutes = 9 },
        .{ .name = "tools-of-all", .command = "tool tests", .stands = .behind, .within = 3, .minutes = 9 },
    });
    _ = try step(&d.lander, arena);
    try d.handIn("tool", "main", "tools/a.zig", "1", 5);
    try t.work(arena);
    try testing.expectEqual(1, beganOf(d, "tools"));
    try testing.expectEqual(0, beganOf(d, "tools-of-all"));
    try testing.expectEqualStrings(try d.at("main"), (try good(&d.lander, arena)).?);
    // Nobody did it in front of this one.
    try d.handIn("other", "main", "src/a.zig", "1", 6);
    try t.work(arena);
    try testing.expectEqual(1, beganOf(d, "tools"));
    try testing.expectEqual(1, beganOf(d, "tools-of-all"));
}
