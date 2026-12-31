//! `change_times`: when every change was started, seen to fail, proven, handed
//! in, joined, landed and taken out, and how long it waited for what (GitHub #2176).
//!
//!   change_times hand-in <branch> [--commit=<rev>] [--red=<job log>]... [--green=<job log>]...
//!   change_times landed [--except=<how a branch's name begins>]... [--days=<n>]
//!   change_times add <event> <branch> [--commit=<rev>] [--log=<job log>]
//!   change_times waits [--days=<n> | --day=<year-month-day>] [--transcripts=<dir>]
//!
//!   --file=<path>  the events, a line of JSON for each (default: tmp/lander/events.jsonl
//!                  in the main checkout, for every worktree the same file)
//!   --main=<ref>   main's branch (default main)
//!
//! Nobody types a time. `hand-in` has the red and the green from the ends of the
//! jobs' own logs, and the hand-in from the clock. `landed` reads everything that
//! git knows: each move of main in main's reflog (default: of the last three days)
//! with the merges that it brought, and for each merge when it was made, when main
//! got it, and when the work on it began. What the file has is not written again,
//! so either may be given twice, or late.
//!
//! The start is the branch's birth or the oldest commit that is not on main,
//! whichever is earlier: a branch that was made anew is younger than its work. A
//! branch that has landed before is older than it, and its birth does not count.
//! `from` says in each line where its time is from.
//!
//! `waits` takes the changes that landed in the last seven days, or on one day
//! (US Eastern). A change that was handed in again waits from its first hand-in.
//! With the directory of the agents' transcripts it also says how often they
//! called their model in that time, for each change that landed, which kind of
//! agent did, and for what.
//!
//! Exit status: 0; 1 when a log does not say what it is given for; 2 for a usage error.

const std = @import("std");
pub const common = @import("window_common.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Event = enum { started, red, green, @"handed-in", joined, landed, @"taken-out" };

/// One event of a change. `change` is its branch without the directory that says
/// whose it is or how far (`lane/x`, `ready/x`): the name stays when the ref moves.
pub const Record = struct {
    change: []const u8,
    commit: []const u8,
    event: Event,
    /// Seconds since 1970, UTC. In the file: "2026-12-28T22:03:14Z".
    at: i64,
    /// What the time was read from; empty: the clock.
    from: []const u8 = "",
};

// The file.

const Line = struct { change: []const u8, commit: []const u8, event: Event, time: []const u8, from: ?[]const u8 = null };

pub const Log = struct {
    records: []const Record,
    /// Lines that are none of ours: a program was cut off while it wrote.
    unread: usize = 0,
};

pub fn parse(arena: Allocator, text: []const u8) !Log {
    var out: std.ArrayList(Record) = .empty;
    var unread: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const l = std.json.parseFromSliceLeaky(Line, arena, line, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                unread += 1;
                continue;
            },
        };
        const at = parseIso(l.time) orelse {
            unread += 1;
            continue;
        };
        try out.append(arena, .{ .change = l.change, .commit = l.commit, .event = l.event, .at = at, .from = l.from orelse "" });
    }
    return .{ .records = out.items, .unread = unread };
}

/// Puts what the file at `path` does not have yet at its end, and answers that.
/// Several programs may do so at once: whoever has the file open is alone with it.
pub fn append(arena: Allocator, io: Io, path: []const u8, records: []const Record) ![]const Record {
    if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
    const file = try Io.Dir.cwd().createFile(io, path, .{ .read = true, .truncate = false, .lock = .exclusive });
    defer file.close(io);
    const old = try arena.alloc(u8, @intCast(try file.length(io)));
    const had = old[0..try file.readPositionalAll(io, old, 0)];
    var known: std.ArrayList(Record) = .empty;
    try known.appendSlice(arena, (try parse(arena, had)).records);
    var text: Io.Writer.Allocating = .init(arena);
    if (had.len > 0 and had[had.len - 1] != '\n') try text.writer.writeByte('\n');
    const before = known.items.len;
    for (records) |r| {
        if (has(known.items, r)) continue;
        try known.append(arena, r);
        var time: [20]u8 = undefined;
        try std.json.Stringify.value(Line{ .change = r.change, .commit = r.commit, .event = r.event, .time = isoTime(&time, r.at), .from = if (r.from.len > 0) r.from else null }, .{ .emit_null_optional_fields = false }, &text.writer);
        try text.writer.writeByte('\n');
    }
    try file.writePositionalAll(io, text.written(), had.len);
    return known.items[before..];
}

/// An event happens once to a commit; only a joined one may be joined again, in the next round.
fn has(records: []const Record, r: Record) bool {
    for (records) |k| {
        if (k.event == r.event and std.mem.eql(u8, k.change, r.change) and std.mem.eql(u8, k.commit, r.commit) and (r.event != .joined or k.at == r.at)) return true;
    }
    return false;
}

/// "2026-12-28T22:03:14Z".
pub fn isoTime(buf: *[20]u8, at: i64) []const u8 {
    var stamp: [16]u8 = undefined;
    const s = common.utcStamp(&stamp, at);
    return std.fmt.bufPrint(buf, "{s}-{s}-{s}T{s}:{s}:{s}Z", .{ s[0..4], s[4..6], s[6..8], s[9..11], s[11..13], s[13..15] }) catch unreachable;
}

pub fn parseIso(text: []const u8) ?i64 {
    if (text.len != 20 or text[4] != '-' or text[7] != '-' or text[10] != 'T' or text[13] != ':' or text[16] != ':' or text[19] != 'Z') return null;
    const day = dayOf(text[0..10]) orelse return null;
    const hour = std.fmt.parseInt(i64, text[11..13], 10) catch return null;
    const minute = std.fmt.parseInt(i64, text[14..16], 10) catch return null;
    const second = std.fmt.parseInt(i64, text[17..19], 10) catch return null;
    return day * std.time.s_per_day + hour * 3600 + minute * 60 + second;
}

/// Days from 1970-01-01 to "2026-12-28".
fn dayOf(text: []const u8) ?i64 {
    if (text.len != 10 or text[4] != '-' or text[7] != '-') return null;
    const year = std.fmt.parseInt(u16, text[0..4], 10) catch return null;
    const month = std.fmt.parseInt(u32, text[5..7], 10) catch return null;
    const day = std.fmt.parseInt(u32, text[8..10], 10) catch return null;
    if (year < 1970 or month < 1 or month > 12 or day < 1 or day > 31) return null;
    return common.daysFromCivil(year, month, day);
}

/// The second at which a clock on the US East Coast shows this.
fn fromEastern(day: i64, second_of_day: i64) i64 {
    const local = day * std.time.s_per_day + second_of_day;
    const standard = local + 5 * 3600;
    return if (common.easternOffsetHours(standard) == -5) standard else local + 4 * 3600;
}

/// `lane/x`, `ready/x`, `ready30/x` and `refs/heads/lane/x` are the change `x`.
pub fn changeName(branch: []const u8) []const u8 {
    const name = if (std.mem.startsWith(u8, branch, "refs/heads/")) branch["refs/heads/".len..] else branch;
    const slash = std.mem.findScalar(u8, name, '/') orelse return name;
    const directory = name[0..slash];
    const of_a_lane = std.mem.eql(u8, directory, "lane") or
        (std.mem.startsWith(u8, directory, "ready") and std.mem.findNone(u8, directory["ready".len..], "0123456789") == null);
    return if (of_a_lane) name[slash + 1 ..] else name;
}

// A job's log.

/// What a pool job's log says of itself: the commit that it ran at, and its end.
pub const Job = struct { commit: []const u8, clean: bool, exit: u8, ended: i64 };

pub fn parseJob(text: []const u8) error{ NoCommit, NoEnd }!Job {
    const tree = lineAfter(text, "crane-remote: tree ") orelse return error.NoCommit;
    var words = std.mem.tokenizeScalar(u8, tree, ' ');
    const commit = words.next() orelse return error.NoCommit;
    if (commit.len != 40) return error.NoCommit;
    const clean = std.mem.eql(u8, words.next() orelse "", "clean");
    // "1 at 3:51 PM ET 2026-12-28"
    const end = lineAfter(text, "crane-remote: exit ") orelse return error.NoEnd;
    const at = std.mem.find(u8, end, " at ") orelse return error.NoEnd;
    const exit = std.fmt.parseInt(u8, end[0..at], 10) catch return error.NoEnd;
    return .{ .commit = commit, .clean = clean, .exit = exit, .ended = timeOf(end[at + " at ".len ..]) orelse return error.NoEnd };
}

/// "3:51 PM ET 2026-12-28", as `common.easternTime` writes it.
pub fn timeOf(text: []const u8) ?i64 {
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    var clock = std.mem.splitScalar(u8, words.next() orelse return null, ':');
    const hour = std.fmt.parseInt(i64, clock.next().?, 10) catch return null;
    const minute = std.fmt.parseInt(i64, clock.next() orelse return null, 10) catch return null;
    const half: i64 = if (std.mem.eql(u8, words.next() orelse "", "PM")) 12 else 0;
    _ = words.next();
    const day = dayOf(words.next() orelse "") orelse return null;
    return fromEastern(day, (@mod(hour, 12) + half) * 3600 + minute * 60);
}

/// The rest of the last line that begins with `head`: a log may have another job's in it.
pub fn lineAfter(text: []const u8, head: []const u8) ?[]const u8 {
    var from: usize = text.len;
    while (std.mem.findLast(u8, text[0..from], head)) |i| : (from = i) {
        if (i > 0 and text[i - 1] != '\n') continue;
        const end = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
        return std.mem.trimEnd(u8, text[i + head.len .. end], " \r");
    }
    return null;
}

// What git knows.

pub const Git = struct {
    io: Io,
    dir: []const u8 = ".",

    /// What `git <argv>` prints, or null when it fails.
    pub fn run(self: Git, arena: Allocator, argv: []const []const u8) !?[]const u8 {
        var full: std.ArrayList([]const u8) = .empty;
        try full.appendSlice(arena, &.{ "git", "-C", self.dir });
        try full.appendSlice(arena, argv);
        const r = try std.process.run(arena, self.io, .{ .argv = full.items });
        return if (r.term.success()) std.mem.trimEnd(u8, r.stdout, "\n") else null;
    }

    pub fn commit(self: Git, arena: Allocator, rev: []const u8) !?[]const u8 {
        return self.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}^{{commit}}", .{rev}) });
    }

    /// An error when git cannot say: a commit that is not here is nobody's ancestor by that.
    pub fn isAncestor(self: Git, arena: Allocator, a: []const u8, b: []const u8) !bool {
        const r = try std.process.run(arena, self.io, .{ .argv = &.{ "git", "-C", self.dir, "merge-base", "--is-ancestor", a, b } });
        return switch (r.term) {
            .exited => |code| switch (code) {
                0 => true,
                1 => false,
                else => error.GitFailed,
            },
            else => error.GitFailed,
        };
    }

    const Move = struct { at: i64, commit: []const u8, what: []const u8 };

    /// Where a branch was, the newest first: its reflog.
    fn moves(self: Git, arena: Allocator, branch: []const u8) ![]const Move {
        const ref = if (std.mem.startsWith(u8, branch, "refs/")) branch else try std.fmt.allocPrint(arena, "refs/heads/{s}", .{branch});
        const text = (try self.run(arena, &.{ "log", "-g", "--date=unix", "--format=%gd%x00%H%x00%gs", ref, "--" })) orelse return &.{};
        var out: std.ArrayList(Move) = .empty;
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, 0);
            const place = fields.next().?;
            const open = std.mem.findLast(u8, place, "@{") orelse continue;
            const at = std.fmt.parseInt(i64, std.mem.trimEnd(u8, place[open + 2 ..], "}"), 10) catch continue;
            try out.append(arena, .{ .at = at, .commit = fields.next() orelse continue, .what = fields.rest() });
        }
        return out.items;
    }
};

const Start = struct { at: i64, from: []const u8 };

/// When the work on `commit` began: see the head of this file. `without`: besides main,
/// what other changes have in it.
fn startOf(arena: Allocator, git: Git, branch: []const u8, commit: []const u8, main_ref: []const u8, without: []const []const u8) !?Start {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "log", "--no-merges", "--format=%at", commit, "--not", main_ref });
    try argv.appendSlice(arena, without);
    try argv.append(arena, "--");
    var start: ?Start = null;
    var times = std.mem.tokenizeScalar(u8, (try git.run(arena, argv.items)) orelse "", '\n');
    while (times.next()) |t| {
        const at = std.fmt.parseInt(i64, t, 10) catch continue;
        if (start == null or at < start.?.at) start = .{ .at = at, .from = "the oldest commit" };
    }
    const moves = try git.moves(arena, branch);
    if (moves.len == 0) return start;
    const birth = moves[moves.len - 1];
    // A reflog whose first lines are gone begins with something else.
    if (!std.mem.startsWith(u8, birth.what, "branch: Created")) return start;
    if (start != null and start.?.at <= birth.at) return start;
    for (moves) |m| {
        // A commit that this branch made is on main: it has landed before.
        if (std.mem.startsWith(u8, m.what, "commit") and try git.isAncestor(arena, m.commit, main_ref)) return start;
    }
    return .{ .at = birth.at, .from = "the branch's birth" };
}

/// The start of a change that is about to be handed in. Null where git knows none.
pub fn startedAt(arena: Allocator, git: Git, known: []const Record, branch: []const u8, commit: []const u8, main_ref: []const u8) !?Record {
    const change = changeName(branch);
    const s = (try startOf(arena, git, branch, commit, main_ref, try othersBelow(arena, git, known, change, commit, main_ref))) orelse return null;
    return .{ .change = change, .commit = commit, .event = .started, .at = s.at, .from = s.from };
}

/// The commits of other changes that are handed in, are not in main and stand below `commit`. One question to git
/// for all of them: with one for each of 292 hand-ins the last step of a proof took minutes on a busy machine.
fn othersBelow(arena: Allocator, git: Git, known: []const Record, change: []const u8, commit: []const u8, main_ref: []const u8) ![]const []const u8 {
    var below: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.tokenizeScalar(u8, (try git.run(arena, &.{ "rev-list", commit, "--not", main_ref, "--" })) orelse return error.GitFailed, '\n');
    while (lines.next()) |c| try below.put(arena, c, {});
    var out: std.ArrayList([]const u8) = .empty;
    for (known) |r| {
        if (r.event != .@"handed-in" or std.mem.eql(u8, r.change, change) or std.mem.eql(u8, r.commit, commit)) continue;
        if (below.contains(r.commit)) try out.append(arena, r.commit);
    }
    return out.items;
}

/// Every event that main's own history has since `since`.
pub fn landings(arena: Allocator, git: Git, known: []const Record, main_ref: []const u8, except: []const []const u8, since: i64) ![]const Record {
    var out: std.ArrayList(Record) = .empty;
    const moves = try git.moves(arena, main_ref);
    // The oldest move first, so that a change that is taken out has landed.
    var i = moves.len -| 1;
    while (i > 0) {
        i -= 1;
        const move = moves[i];
        if (move.at < since) continue;
        const range = try std.fmt.allocPrint(arena, "{s}..{s}", .{ moves[i + 1].commit, move.commit });
        var merges = std.mem.tokenizeScalar(u8, (try git.run(arena, &.{ "log", "--first-parent", "--merges", "--reverse", "--format=%P%x00%ct%x00%s", range, "--" })) orelse "", '\n');
        while (merges.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, 0);
            var parents = std.mem.tokenizeScalar(u8, fields.next().?, ' ');
            const before = parents.next() orelse continue;
            const commit = parents.next() orelse continue;
            const joined = std.fmt.parseInt(i64, fields.next() orelse continue, 10) catch continue;
            const branch = mergedBranch(fields.rest()) orelse continue;
            if (for (except) |e| {
                if (std.mem.startsWith(u8, branch, e)) break true;
            } else false) continue;
            const change = for (known) |r| {
                // It may have been handed in under another name.
                if (r.event == .@"handed-in" and std.mem.eql(u8, r.commit, commit)) break r.change;
            } else changeName(branch);
            // An earlier call wrote it down.
            if (has(known, .{ .change = change, .commit = commit, .event = .landed, .at = move.at })) continue;
            if (!has(known, .{ .change = change, .commit = commit, .event = .started, .at = 0 })) {
                if (try startOf(arena, git, branch, commit, before, &.{})) |s| try out.append(arena, .{ .change = change, .commit = commit, .event = .started, .at = s.at, .from = s.from });
            }
            try out.append(arena, .{ .change = change, .commit = commit, .event = .joined, .at = joined, .from = "the merge" });
            try out.append(arena, .{ .change = change, .commit = commit, .event = .landed, .at = move.at, .from = "main's reflog" });
        }
        var bodies = std.mem.tokenizeScalar(u8, (try git.run(arena, &.{ "log", "-z", "--format=%b", "--grep=^This reverts commit", range, "--" })) orelse "", 0);
        while (bodies.next()) |body| {
            const merge = revertedMerge(body) orelse continue;
            const commit = (try git.commit(arena, try std.fmt.allocPrint(arena, "{s}^2", .{merge}))) orelse continue;
            const change = nameLanded(out.items, commit) orelse nameLanded(known, commit) orelse continue;
            try out.append(arena, .{ .change = change, .commit = commit, .event = .@"taken-out", .at = move.at, .from = "main's reflog" });
        }
    }
    return out.items;
}

fn nameLanded(records: []const Record, commit: []const u8) ?[]const u8 {
    return for (records) |r| {
        if (r.event == .landed and std.mem.eql(u8, r.commit, commit)) break r.change;
    } else null;
}

/// "Merge lane/x 849ff474 (Fixes #1): ..." and "Merge branch 'lane/x'" -> "lane/x".
pub fn mergedBranch(subject: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, subject, " ':");
    if (!std.mem.eql(u8, words.next() orelse return null, "Merge")) return null;
    const first = words.next() orelse return null;
    return if (std.mem.eql(u8, first, "branch")) words.next() else first;
}

/// The commit that a revert's own words name, in git's form: "This reverts commit 849ff474...".
pub fn revertedMerge(body: []const u8) ?[]const u8 {
    const head = "This reverts commit ";
    const at = std.mem.find(u8, body, head) orelse return null;
    const rest = body[at + head.len ..];
    const len = std.mem.findNone(u8, rest, "0123456789abcdef") orelse rest.len;
    return if (len >= 7) rest[0..len] else null;
}

// The waits.

/// A change from its start to its landing. One that comes again after it landed,
/// or after it was taken out, is another one.
pub const Life = struct {
    change: []const u8,
    /// The commit that landed; of one that has not, the last that was handed in.
    commit: []const u8 = "",
    times: std.enums.EnumArray(Event, ?i64) = .initFill(null),
    hand_ins: u32 = 0,

    pub fn at(self: *const Life, event: Event) ?i64 {
        return self.times.get(event);
    }

    /// Seconds from one event to another, or null when one of them is missing.
    pub fn between(self: *const Life, from: Event, to: Event) ?i64 {
        return @max(0, (self.at(to) orelse return null) - (self.at(from) orelse return null));
    }

    fn take(self: *Life, r: Record) void {
        if (r.event == .@"handed-in") self.hand_ins += 1;
        if (self.at(.landed) == null) self.commit = r.commit;
        const had = self.at(r.event);
        // A change waits from the first time that it was ready, and lands with its last joining.
        const kept = if (had == null) r.at else if (r.event == .joined) @max(had.?, r.at) else @min(had.?, r.at);
        self.times.set(r.event, kept);
    }
};

pub fn lives(arena: Allocator, records: []const Record) ![]const Life {
    const sorted = try arena.dupe(Record, records);
    std.mem.sort(Record, sorted, {}, struct {
        fn earlier(_: void, a: Record, b: Record) bool {
            return if (a.at != b.at) a.at < b.at else @backingInt(a.event) < @backingInt(b.event);
        }
    }.earlier);
    var out: std.ArrayList(Life) = .empty;
    for (sorted) |r| if (r.event == .landed) {
        try out.append(arena, .{ .change = r.change, .commit = r.commit });
        out.items[out.items.len - 1].take(r);
    };
    const landed = out.items.len;
    for (sorted) |r| if (r.event != .landed) {
        const life: *Life = for (out.items[0..landed]) |*l| {
            if (std.mem.eql(u8, l.change, r.change) and std.mem.eql(u8, l.commit, r.commit)) break l;
        } else for (out.items) |*l| {
            // An earlier try of what landed next, or of what has not landed.
            if (std.mem.eql(u8, l.change, r.change) and (l.at(.landed) orelse std.math.maxInt(i64)) >= r.at) break l;
        } else blk: {
            try out.append(arena, .{ .change = r.change });
            break :blk &out.items[out.items.len - 1];
        };
        life.take(r);
    };
    return out.items;
}

pub const Wait = struct { name: []const u8, from: Event, to: Event };

pub const all_waits = [_]Wait{
    .{ .name = "start to a failing test", .from = .started, .to = .red },
    .{ .name = "start to tests pass", .from = .started, .to = .green },
    .{ .name = "tests pass to hand-in", .from = .green, .to = .@"handed-in" },
    .{ .name = "hand-in to joined", .from = .@"handed-in", .to = .joined },
    .{ .name = "joined to landed", .from = .joined, .to = .landed },
    .{ .name = "tests pass to landed", .from = .green, .to = .landed },
    .{ .name = "start to landed", .from = .started, .to = .landed },
    .{ .name = "landed to taken out", .from = .landed, .to = .@"taken-out" },
};

/// The middle and the worst tenth: half of the waits, and nine in ten, are no longer than this.
pub const Spread = struct { middle: i64, worst_tenth: i64, count: usize };

pub fn spread(arena: Allocator, of: []const Life, wait: Wait) !?Spread {
    var found: std.ArrayList(i64) = .empty;
    for (of) |*l| if (l.between(wait.from, wait.to)) |s| try found.append(arena, s);
    const n = found.items.len;
    if (n == 0) return null;
    std.mem.sort(i64, found.items, {}, std.sort.asc(i64));
    return .{ .middle = found.items[(n + 1) / 2 - 1], .worst_tenth = found.items[(9 * n + 9) / 10 - 1], .count = n };
}

/// How long after its tests pass a change is to be on main (GitHub #2175): half of all changes.
const goal = 90 * 60;

/// What a call of a model was for, by the first tool that it asked for.
pub const Doing = enum {
    @"starts a job",
    @"asks for its end",
    @"reads a log",
    @"looks at a host",
    edits,
    reads,
    git,
    @"writes a message",
    @"other tools",
    @"no tool",
};

/// `command`: of a shell; `path`: of a tool that reads or writes a file.
fn doingOf(tool: []const u8, command: []const u8, path: []const u8) Doing {
    const any = struct {
        fn any(text: []const u8, words: []const []const u8) bool {
            for (words) |w| if (std.mem.find(u8, text, w) != null) return true;
            return false;
        }
        fn isOne(text: []const u8, words: []const []const u8) bool {
            for (words) |w| if (std.mem.eql(u8, text, w)) return true;
            return false;
        }
    };
    const logs = [_][]const u8{ ".log", "/tasks/", ".output", ".out" };
    if (any.isOne(tool, &.{ "Edit", "Write", "NotebookEdit" })) return .edits;
    if (any.isOne(tool, &.{ "SendMessage", "Agent" })) return .@"writes a message";
    if (any.isOne(tool, &.{ "Monitor", "TaskOutput", "TaskStop", "ListAgents" })) return .@"asks for its end";
    if (any.isOne(tool, &.{ "Read", "Grep", "Glob" })) return if (any.any(path, &logs)) .@"reads a log" else .reads;
    if (!std.mem.eql(u8, tool, "Bash")) return .@"other tools";
    const c = command;
    // A job that a loop waits for was started by another call, unless the same one starts it.
    if (any.any(c, &.{ "remote.sh", "pool.sh wpt", "pool.sh queue ", "loop.sh", "loop2.sh", "gatepart.sh", "zig build", "lander prove" })) return .@"starts a job";
    if (any.any(c, &.{ "until ", "sleep ", "pool.sh status", "pool.sh queue-", "ps -", "pgrep" })) return .@"asks for its end";
    if (any.any(c, &.{ "sed -i", "perl -pi", "perl -0pi", "cat > ", "cat >> ", ".write(", "git apply" })) return .edits;
    if (any.any(c, &.{ "ssh ", "scp ", "rsync ", "pool.sh on", "pool.sh fetch" })) return .@"looks at a host";
    if (any.any(c, &.{ "git add", "git commit", "git merge", "git rebase", "git checkout", "git switch", "git branch", "git worktree", "git push", "git reset", "git cherry-pick", "gh " })) return .git;
    if (any.any(c, &.{ "grep ", "cat ", "sed -n", "head ", "tail ", "ls ", "find ", "wc ", "awk ", "git ", "rg " })) return if (any.any(c, &logs)) .@"reads a log" else .reads;
    return .@"other tools";
}

/// What the agents did in some time: calls of their model, and the tokens that it
/// read and wrote. Reading again what it has read before is most of what it costs.
pub const Work = struct {
    calls: u64 = 0,
    read: u64 = 0,
    written: u64 = 0,
    /// The calls, by what they were for.
    doing: std.enums.EnumArray(Doing, u64) = .initFill(0),

    fn plus(self: *Work, other: Work) void {
        self.calls += other.calls;
        self.read += other.read;
        self.written += other.written;
        for (std.enums.values(Doing)) |d| self.doing.getPtr(d).* += other.doing.get(d);
    }

    /// Adds a transcript: a line of JSON for each block of an answer, so that one call
    /// has several lines, which end with the call's whole figures.
    fn add(self: *Work, gpa: Allocator, transcript: []const u8, since: i64, until: i64) !void {
        const Usage = struct { input_tokens: u64 = 0, cache_creation_input_tokens: u64 = 0, cache_read_input_tokens: u64 = 0, output_tokens: u64 = 0 };
        const Block = struct { type: []const u8, name: []const u8 = "", input: std.json.Value = .null };
        const Answer = struct { type: []const u8, timestamp: []const u8, message: struct { id: []const u8, content: []const Block = &.{}, usage: Usage } };
        var last_id: [64]u8 = undefined;
        var last: []const u8 = "";
        var counted: Work = .{};
        var lines = std.mem.tokenizeScalar(u8, transcript, '\n');
        while (lines.next()) |line| {
            if (std.mem.find(u8, line, "\"type\":\"assistant\"") == null) continue;
            const answer = std.json.parseFromSlice(Answer, gpa, line, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // Another line that holds such a text.
                else => continue,
            };
            defer answer.deinit();
            const a = answer.value;
            // "2026-12-29T02:33:10.482Z"
            if (!std.mem.eql(u8, a.type, "assistant") or a.timestamp.len < 20 or a.message.id.len > last_id.len) continue;
            var whole_second: [20]u8 = undefined;
            const at = parseIso(std.fmt.bufPrint(&whole_second, "{s}Z", .{a.timestamp[0..19]}) catch unreachable) orelse continue;
            if (at < since or at >= until) continue;
            if (!std.mem.eql(u8, a.message.id, last)) {
                self.plus(counted);
                @memcpy(last_id[0..a.message.id.len], a.message.id);
                last = last_id[0..a.message.id.len];
                counted = .{ .calls = 1 };
                counted.doing.set(.@"no tool", 1);
            }
            const u = a.message.usage;
            counted.read = u.input_tokens + u.cache_creation_input_tokens + u.cache_read_input_tokens;
            counted.written = u.output_tokens;
            if (counted.doing.get(.@"no tool") == 0) continue;
            for (a.message.content) |block| if (std.mem.eql(u8, block.type, "tool_use")) {
                counted.doing = .initFill(0);
                counted.doing.set(doingOf(block.name, stringIn(block.input, "command"), stringIn(block.input, "file_path")), 1);
                break;
            };
        }
        self.plus(counted);
    }

    fn stringIn(object: std.json.Value, name: []const u8) []const u8 {
        if (object != .object) return "";
        const v = object.object.get(name) orelse return "";
        return if (v == .string) v.string else "";
    }
};

/// The work of each kind of agent, by the name of its kind.
pub const Works = std.array_hash_map.String(Work);

/// What every transcript below `path` has that was written since `since`. An agent that another
/// one started has a file beside its own that says its kind; one without is the first, `main`.
pub fn agentWork(arena: Allocator, io: Io, path: []const u8, since: i64, until: i64) !Works {
    const gpa = std.heap.smp_allocator;
    var works: Works = .empty;
    var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".jsonl")) continue;
        if ((try dir.statFile(io, entry.path, .{})).mtime.toSeconds() < since) continue;
        var kind: []const u8 = "main";
        const beside = try std.fmt.allocPrint(arena, "{s}.meta.json", .{entry.path[0 .. entry.path.len - ".jsonl".len]});
        if (dir.readFileAlloc(io, beside, arena, .limited(1 << 20))) |text| {
            const meta = std.json.parseFromSliceLeaky(struct { agentType: []const u8 = "?" }, arena, text, .{ .ignore_unknown_fields = true }) catch null;
            kind = if (meta) |m| m.agentType else "?";
        } else |_| {}
        const text = try dir.readFileAlloc(io, entry.path, gpa, .unlimited);
        defer gpa.free(text);
        var work: Work = .{};
        try work.add(gpa, text, since, until);
        if (work.calls == 0) continue;
        const known = try works.getOrPutValue(arena, kind, .{});
        known.value_ptr.plus(work);
    }
    return works;
}

/// Who called a model how often, and for what.
fn writeWork(arena: Allocator, w: *Io.Writer, works: *const Works, landed: usize) !void {
    var all: Work = .{};
    for (works.values()) |k| all.plus(k);
    const n: f64 = @floatFromInt(@max(1, landed));
    const each = struct {
        fn million(tokens: u64, changes: f64) f64 {
            return @as(f64, @floatFromInt(tokens)) / 1e6 / changes;
        }
    }.million;
    try w.print("the agents called their model {d} times: {d:.0} calls, {d:.1} million tokens read and {d:.2} million written for each change that landed\n", .{ all.calls, @as(f64, @floatFromInt(all.calls)) / n, each(all.read, n), each(all.written, n) });
    const order = try arena.alloc(usize, works.count());
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, order, works.values(), struct {
        fn more(of: []const Work, a: usize, b: usize) bool {
            return of[a].calls > of[b].calls;
        }
    }.more);
    // The kinds with the most calls have a column each.
    const shown = order[0..@min(4, order.len)];
    try w.print("{s: <20}{s: >9}{s: >7}", .{ "calls for", "all", "" });
    for (shown) |i| try w.print("{s: >14}", .{works.keys()[i][0..@min(13, works.keys()[i].len)]});
    try w.writeByte('\n');
    for (std.enums.values(Doing)) |d| {
        if (all.doing.get(d) == 0) continue;
        try w.print("{t: <20}{d: >9}{d: >5} %", .{ d, all.doing.get(d), (100 * all.doing.get(d) + all.calls / 2) / all.calls });
        for (shown) |i| try w.print("{d: >14}", .{works.values()[i].doing.get(d)});
        try w.writeByte('\n');
    }
}

/// The waits of the changes that landed from `since` until `until`, and what is missing.
pub fn writeWaits(arena: Allocator, w: *Io.Writer, log: Log, works: ?*const Works, since: i64, until: i64) !void {
    const every = try lives(arena, log.records);
    var here: std.ArrayList(Life) = .empty;
    var under_way: std.ArrayList(Life) = .empty;
    var again: usize = 0;
    var out_again: usize = 0;
    for (every) |l| if (l.at(.landed)) |at| {
        if (at < since or at >= until) continue;
        try here.append(arena, l);
        if (l.hand_ins > 1) again += 1;
        if (l.at(.@"taken-out") != null) out_again += 1;
    } else try under_way.append(arena, l);
    var from_buf: [32]u8 = undefined;
    var to_buf: [32]u8 = undefined;
    try w.print("{d} changes landed from {s} to {s}; {d} handed in more than once, {d} taken out\n", .{ here.items.len, common.easternTime(&from_buf, since, true), common.easternTime(&to_buf, until, true), again, out_again });
    if (here.items.len > 0) try w.print("{s: <26}{s: >9}{s: >14}{s: >9}\n", .{ "", "middle", "worst tenth", "counted" });
    for (all_waits) |wait| {
        const s = (try spread(arena, here.items, wait)) orelse continue;
        var middle: [16]u8 = undefined;
        var worst: [16]u8 = undefined;
        try w.print("{s: <26}{s: >9}{s: >14}{d: >9}\n", .{ wait.name, duration(&middle, s.middle), duration(&worst, s.worst_tenth), s.count });
    }
    var timed: usize = 0;
    var soon: usize = 0;
    for (here.items) |*l| if (l.between(.green, .landed)) |s| {
        timed += 1;
        if (s <= goal) soon += 1;
    };
    if (timed > 0) try w.print("on main within an hour and a half after the tests passed: {d} of {d}\n", .{ soon, timed });
    if (works) |k| try writeWork(arena, w, k, here.items.len);
    for ([_]Event{ .started, .red, .green, .@"handed-in", .joined }) |event| {
        var n: usize = 0;
        for (here.items) |*l| if (l.at(event) == null) {
            try w.print("{s}{s}", .{ if (n == 0) try std.fmt.allocPrint(arena, "no \"{t}\": ", .{event}) else ", ", l.change });
            n += 1;
        };
        if (n > 0) try w.writeByte('\n');
    }
    for (under_way.items) |*l| {
        const handed = l.at(.@"handed-in") orelse continue;
        var buf: [32]u8 = undefined;
        try w.print("not on main yet: {s}, handed in at {s}\n", .{ l.change, common.easternTime(&buf, handed, true) });
    }
    if (log.unread > 0) try w.print("{d} lines of the file could not be read\n", .{log.unread});
}

/// "1h 05m", "12m".
fn duration(buf: *[16]u8, seconds: i64) []const u8 {
    const minutes: u64 = @intCast(@divFloor(seconds + 30, 60));
    if (minutes < 60) return std.fmt.bufPrint(buf, "{d}m", .{minutes}) catch unreachable;
    return std.fmt.bufPrint(buf, "{d}h {d:0>2}m", .{ minutes / 60, minutes % 60 }) catch "more";
}

// The program.

const usage =
    \\usage: change_times hand-in <branch> [--commit=<rev>] [--red=<job log>]... [--green=<job log>]...
    \\       change_times landed [--except=<how a branch's name begins>]... [--days=<n>]
    \\       change_times add <event> <branch> [--commit=<rev>] [--log=<job log>]
    \\       change_times waits [--days=<n> | --day=<year-month-day>] [--transcripts=<dir>]
    \\       each with [--file=<path>] [--main=<ref>]
    \\events: started red green handed-in joined landed taken-out
    \\
;

const Options = struct {
    words: std.ArrayList([]const u8) = .empty,
    file: ?[]const u8 = null,
    main: []const u8 = "main",
    commit: ?[]const u8 = null,
    log: ?[]const u8 = null,
    red: std.ArrayList([]const u8) = .empty,
    green: std.ArrayList([]const u8) = .empty,
    except: std.ArrayList([]const u8) = .empty,
    days: ?i64 = null,
    day: ?i64 = null,
    transcripts: ?[]const u8 = null,
};

fn parseArgs(arena: Allocator, args: []const [:0]const u8) !?Options {
    var o: Options = .{};
    for (args) |a| {
        if (valueOf(a, "--file=")) |v| {
            o.file = v;
        } else if (valueOf(a, "--main=")) |v| {
            o.main = v;
        } else if (valueOf(a, "--commit=")) |v| {
            o.commit = v;
        } else if (valueOf(a, "--log=")) |v| {
            o.log = v;
        } else if (valueOf(a, "--red=")) |v| {
            try o.red.append(arena, v);
        } else if (valueOf(a, "--green=")) |v| {
            try o.green.append(arena, v);
        } else if (valueOf(a, "--except=")) |v| {
            try o.except.append(arena, v);
        } else if (valueOf(a, "--transcripts=")) |v| {
            o.transcripts = v;
        } else if (valueOf(a, "--days=")) |v| {
            o.days = std.fmt.parseInt(u16, v, 10) catch return null;
        } else if (valueOf(a, "--day=")) |v| {
            o.day = dayOf(v) orelse return null;
        } else if (std.mem.startsWith(u8, a, "--")) {
            return null;
        } else try o.words.append(arena, a);
    }
    return o;
}

fn valueOf(argument: []const u8, flag: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, argument, flag) and argument.len > flag.len) argument[flag.len..] else null;
}

/// What a hand-in writes, or the reason that it is none, in `why`.
fn handIn(arena: Allocator, git: Git, known: []const Record, o: *const Options, branch: []const u8, now: i64, why: *[]const u8) !?[]const Record {
    const rev = o.commit orelse branch;
    const commit = (try git.commit(arena, rev)) orelse {
        why.* = try std.fmt.allocPrint(arena, "{s} is no commit here", .{rev});
        return null;
    };
    const change = changeName(branch);
    var out: std.ArrayList(Record) = .empty;
    if (try startedAt(arena, git, known, branch, commit, o.main)) |s| try out.append(arena, s);
    // The first failure, and the last of the runs that had to pass.
    var red: ?Record = null;
    for (o.red.items) |path| {
        const r = (try fromLog(arena, git.io, change, commit, .red, path, why)) orelse return null;
        if (red == null or r.at < red.?.at) red = r;
    }
    var green: ?Record = null;
    for (o.green.items) |path| {
        const r = (try fromLog(arena, git.io, change, commit, .green, path, why)) orelse return null;
        if (green == null or r.at > green.?.at) green = r;
    }
    if (red) |r| try out.append(arena, r);
    if (green) |r| try out.append(arena, r);
    try out.append(arena, .{ .change = change, .commit = commit, .event = .@"handed-in", .at = now });
    return out.items;
}

/// An event at the end of a job. A red one ended with a failure, a green one without.
fn fromLog(arena: Allocator, io: Io, change: []const u8, commit: []const u8, event: Event, path: []const u8, why: *[]const u8) !?Record {
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| {
        why.* = try std.fmt.allocPrint(arena, "{s}: {t}", .{ path, err });
        return null;
    };
    const job = parseJob(text) catch |err| {
        why.* = try std.fmt.allocPrint(arena, "{s}: {s}", .{ path, switch (err) {
            error.NoCommit => "it does not say which commit it ran at",
            error.NoEnd => "it has no end",
        } });
        return null;
    };
    if (event == .red and job.exit == 0 or event == .green and job.exit != 0) {
        why.* = try std.fmt.allocPrint(arena, "{s}: given for {t}, and it ended with {d}", .{ path, event, job.exit });
        return null;
    }
    return .{ .change = change, .commit = commit, .event = event, .at = job.ended, .from = try std.fmt.allocPrint(arena, "{s} at {s}", .{ std.fs.path.basename(path), job.commit[0..9] }) };
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};

    const args = try init.minimal.args.toSlice(arena);
    var o = (try parseArgs(arena, args[1..])) orelse {
        try w.writeAll(usage);
        return 2;
    };
    const git: Git = .{ .io = io };
    const path = o.file orelse blk: {
        const shared = (try git.run(arena, &.{ "rev-parse", "--path-format=absolute", "--git-common-dir" })) orelse {
            try w.writeAll("change_times: not in a checkout, and no --file\n");
            return 2;
        };
        break :blk try std.fs.path.join(arena, &.{ std.fs.path.dirname(shared) orelse ".", "tmp", "lander", "events.jsonl" });
    };
    const log = try parse(arena, Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    });
    const now = Io.Clock.real.now(io).toSeconds();
    const words = o.words.items;
    const command = if (words.len > 0) words[0] else "";
    var why: []const u8 = "";

    const records: []const Record = if (std.mem.eql(u8, command, "waits") and words.len == 1) {
        const until = if (o.day) |d| fromEastern(d + 1, 0) else now;
        const since = if (o.day) |d| fromEastern(d, 0) else now - (o.days orelse 7) * std.time.s_per_day;
        const works: ?Works = if (o.transcripts) |dir| try agentWork(arena, io, dir, since, until) else null;
        try writeWaits(arena, w, log, if (works) |*k| k else null, since, until);
        return 0;
    } else if (std.mem.eql(u8, command, "landed") and words.len == 1)
        try landings(arena, git, log.records, o.main, o.except.items, now - (o.days orelse 3) * std.time.s_per_day)
    else if (std.mem.eql(u8, command, "hand-in") and words.len == 2)
        (try handIn(arena, git, log.records, &o, words[1], now, &why)) orelse {
            try w.print("change_times: {s}\n", .{why});
            return 1;
        }
    else if (std.mem.eql(u8, command, "add") and words.len == 3) blk: {
        const event = std.meta.stringToEnum(Event, words[1]) orelse {
            try w.print("change_times: {s} is no event\n{s}", .{ words[1], usage });
            return 2;
        };
        const commit = (try git.commit(arena, o.commit orelse words[2])) orelse {
            try w.print("change_times: {s} is no commit here\n", .{o.commit orelse words[2]});
            return 1;
        };
        const change = changeName(words[2]);
        const record: Record = if (o.log) |l| (try fromLog(arena, io, change, commit, event, l, &why)) orelse {
            try w.print("change_times: {s}\n", .{why});
            return 1;
        } else .{ .change = change, .commit = commit, .event = event, .at = now };
        break :blk try arena.dupe(Record, &.{record});
    } else {
        try w.writeAll(usage);
        return 2;
    };

    for (try append(arena, io, path, records)) |r| {
        var time: [32]u8 = undefined;
        try w.print("{s} {s} {t} {s}{s}{s}\n", .{ r.change, r.commit[0..9], r.event, common.easternTime(&time, r.at, true), if (r.from.len > 0) ", from " else "", r.from });
    }
    return 0;
}

// Tests.

const testing = std.testing;

/// Commit `n` in a test: forty times the same digit.
fn id(comptime n: u4) *const [40]u8 {
    return &@as([40]u8, @splat("0123456789abcdef"[n]));
}

test "a line of the file: what is written is read back, and a torn line is counted, not taken" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/below/events.jsonl", .{&tmp.sub_path});
    const started: Record = .{ .change = "x", .commit = id(10), .event = .started, .at = 1798493844, .from = "the branch's birth" };
    const handed: Record = .{ .change = "x", .commit = id(10), .event = .@"handed-in", .at = 1798495394 };
    try testing.expectEqual(1, (try append(arena, testing.io, path, &.{started})).len);
    try testing.expectEqualStrings(
        "{\"change\":\"x\",\"commit\":\"" ++ id(10) ++ "\",\"event\":\"started\",\"time\":\"2026-12-28T21:37:24Z\",\"from\":\"the branch's birth\"}\n",
        try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited),
    );
    // Cut off in the middle of a line; the next one begins a line of its own.
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = try std.mem.concat(arena, u8, &.{ text, "{\"change\":\"y\",\"com" }) });
    // The start is there already.
    const new = try append(arena, testing.io, path, &.{ started, handed });
    try testing.expectEqual(1, new.len);
    const log = try parse(arena, try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited));
    try testing.expectEqual(1, log.unread);
    try testing.expectEqualDeep(@as([]const Record, &.{ started, handed }), log.records);
}

test "a time in the file is UTC, and one in a log is of the US East Coast" {
    var buf: [20]u8 = undefined;
    for ([_]i64{ 0, 951782400, 1798493845, 4102444799 }) |at| try testing.expectEqual(at, parseIso(isoTime(&buf, at)).?);
    try testing.expectEqual(1798495394, parseIso("2026-12-28T22:03:14Z").?);
    for ([_][]const u8{ "", "2026-12-28", "2026-12-28 22:03:14Z", "2026-13-28T22:03:14Z", "2026-12-28T22:03:14+" }) |bad| try testing.expectEqual(null, parseIso(bad));
    // 5:03 PM in winter and in summer; both sides of a change of the clocks.
    try testing.expectEqual(parseIso("2026-12-28T22:03:00Z").?, fromEastern(dayOf("2026-12-28").?, 17 * 3600 + 3 * 60));
    try testing.expectEqual(parseIso("2026-07-01T21:03:00Z").?, fromEastern(dayOf("2026-07-01").?, 17 * 3600 + 3 * 60));
    try testing.expectEqual(parseIso("2026-11-01T04:00:00Z").?, fromEastern(dayOf("2026-11-01").?, 0));
    try testing.expectEqual(parseIso("2026-11-02T05:00:00Z").?, fromEastern(dayOf("2026-11-02").?, 0));
}

test "a change has its branch's name, whichever directory the branch is in" {
    for ([_][2][]const u8{
        .{ "lane/speedo-qos", "speedo-qos" },
        .{ "ready/speedo-qos", "speedo-qos" },
        .{ "ready30/rest", "rest" },
        .{ "refs/heads/lane/x", "x" },
        .{ "readying/x", "readying/x" },
        .{ "x", "x" },
    }) |c| try testing.expectEqualStrings(c[1], changeName(c[0]));
    try testing.expectEqualStrings("lane/t34-try", mergedBranch("Merge lane/t34-try 849ff4744bd42555c5ba5206270a459b132469c8 (Refs #691): the third batch").?);
    try testing.expectEqualStrings("ready30/rest", mergedBranch("Merge ready30/rest b27cdba8e (Fixes #1655): a frame looks").?);
    try testing.expectEqualStrings("lane/x", mergedBranch("Merge branch 'lane/x' into main").?);
    try testing.expectEqual(null, mergedBranch("feat: x"));
    try testing.expectEqualStrings("849ff4744bd42555c5ba5206270a459b132469c8", revertedMerge("This reverts commit 849ff4744bd42555c5ba5206270a459b132469c8, reversing\nchanges made to 1db2f6d63.").?);
    try testing.expectEqual(null, revertedMerge("This reverts commit of mine"));
}

test "a job's log says at which commit it ran, how it ended and when; the last job's word counts" {
    const log =
        \\crane-remote: x placed on a (build slot 3; waited 1s)
        \\crane-remote: tree 9da9b85fafac880ff425ca0685d50eaed3fa56df DIRTY 2 files
        \\crane-remote: host a os linux mirror x job 20261228T204838-77304-19618 at 3:48 PM ET 2026-12-28
        \\       crane-remote: tree is a word of a test
        \\Build Summary: 145/147 steps succeeded (1 failed); 24/25 tests passed (1 failed)
        \\crane-remote: exit 1 at 12:07 AM ET 2026-12-29
        \\
    ;
    const job = try parseJob(log);
    try testing.expectEqualStrings("9da9b85fafac880ff425ca0685d50eaed3fa56df", job.commit);
    try testing.expect(!job.clean);
    try testing.expectEqual(1, job.exit);
    try testing.expectEqual(parseIso("2026-12-29T05:07:00Z").?, job.ended);
    const two = try parseJob(log ++ "crane-remote: tree 1da9b85fafac880ff425ca0685d50eaed3fa56df clean\ncrane-remote: exit 0 at 12:30 PM ET 2026-12-29\n");
    try testing.expect(two.clean);
    try testing.expectEqual(0, two.exit);
    try testing.expectEqual(parseIso("2026-12-29T17:30:00Z").?, two.ended);
    try testing.expectError(error.NoEnd, parseJob("crane-remote: tree 9da9b85fafac880ff425ca0685d50eaed3fa56df clean\n"));
    try testing.expectError(error.NoCommit, parseJob("crane-remote: exit 0 at 12:30 PM ET 2026-12-29\n"));
}

test "a change's life: the first hand-in begins its wait, and what comes after its landing is another one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const found = try lives(arena, &.{
        .{ .change = "x", .commit = id(1), .event = .started, .at = 100 },
        .{ .change = "x", .commit = id(1), .event = .green, .at = 200 },
        .{ .change = "x", .commit = id(1), .event = .@"handed-in", .at = 300 },
        // It came back, and lands with another commit.
        .{ .change = "x", .commit = id(2), .event = .green, .at = 900 },
        .{ .change = "x", .commit = id(2), .event = .@"handed-in", .at = 1000 },
        .{ .change = "x", .commit = id(2), .event = .joined, .at = 1100 },
        .{ .change = "x", .commit = id(2), .event = .joined, .at = 1500 },
        .{ .change = "x", .commit = id(2), .event = .landed, .at = 1600 },
        .{ .change = "x", .commit = id(2), .event = .@"taken-out", .at = 2000 },
        // It comes again.
        .{ .change = "x", .commit = id(3), .event = .@"handed-in", .at = 2500 },
        // Handed in before the one above had landed: the commit says whose it is.
        .{ .change = "y", .commit = id(5), .event = .@"handed-in", .at = 50 },
        .{ .change = "y", .commit = id(6), .event = .@"handed-in", .at = 60 },
        .{ .change = "y", .commit = id(5), .event = .landed, .at = 70 },
        .{ .change = "y", .commit = id(6), .event = .landed, .at = 90 },
    });
    try testing.expectEqual(4, found.len);
    try testing.expectEqualStrings("y", found[0].change);
    try testing.expectEqual(50, found[0].at(.@"handed-in").?);
    try testing.expectEqual(60, found[1].at(.@"handed-in").?);
    try testing.expectEqual(1, found[1].hand_ins);
    const x = found[2];
    try testing.expectEqualStrings(id(2), x.commit);
    try testing.expectEqual(2, x.hand_ins);
    try testing.expectEqual(200, x.at(.green).?);
    try testing.expectEqual(1200, x.between(.@"handed-in", .joined).?);
    try testing.expectEqual(100, x.between(.joined, .landed).?);
    try testing.expectEqual(1400, x.between(.green, .landed).?);
    try testing.expectEqual(400, x.between(.landed, .@"taken-out").?);
    try testing.expectEqual(null, x.between(.started, .red));
    try testing.expectEqual(null, found[3].at(.landed));
    try testing.expectEqual(2500, found[3].at(.@"handed-in").?);
}

test "the middle and the worst tenth are waits that happened" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var of: [10]Life = @splat(.{ .change = "x" });
    const wait: Wait = .{ .name = "", .from = .green, .to = .landed };
    try testing.expectEqual(null, try spread(arena, &of, wait));
    for (&of, 1..) |*l, n| {
        l.times.set(.green, 1000);
        l.times.set(.landed, 1000 + @as(i64, @intCast(n * n)));
    }
    try testing.expectEqualDeep(Spread{ .middle = 25, .worst_tenth = 81, .count = 10 }, (try spread(arena, &of, wait)).?);
    try testing.expectEqualDeep(Spread{ .middle = 1, .worst_tenth = 1, .count = 1 }, (try spread(arena, of[0..1], wait)).?);
    try testing.expectEqualDeep(Spread{ .middle = 4, .worst_tenth = 9, .count = 3 }, (try spread(arena, of[0..3], wait)).?);
}

test "a week's waits: who landed in it, what is missing, who is not on main, and the agents' calls" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const zero = parseIso("2026-12-28T05:00:00Z").?;
    const h = 3600;
    const records = [_]Record{
        .{ .change = "x", .commit = id(1), .event = .started, .at = zero },
        .{ .change = "x", .commit = id(1), .event = .green, .at = zero + 2 * h },
        .{ .change = "x", .commit = id(1), .event = .@"handed-in", .at = zero + 3 * h },
        .{ .change = "x", .commit = id(1), .event = .joined, .at = zero + 3 * h + 300 },
        .{ .change = "x", .commit = id(1), .event = .landed, .at = zero + 3 * h + 1500 },
        .{ .change = "y", .commit = id(2), .event = .joined, .at = zero + 4 * h },
        .{ .change = "y", .commit = id(2), .event = .landed, .at = zero + 6 * h },
        .{ .change = "z", .commit = id(3), .event = .@"handed-in", .at = zero + 7 * h },
        // The day before.
        .{ .change = "w", .commit = id(4), .event = .landed, .at = zero - h },
    };
    var text: Io.Writer.Allocating = .init(arena);
    var works: Works = .empty;
    var lane: Work = .{ .calls = 200, .read = 100_000_000, .written = 300_000 };
    lane.doing.set(.@"asks for its end", 120);
    lane.doing.set(.edits, 80);
    var main_: Work = .{ .calls = 100, .read = 50_000_000, .written = 100_000 };
    main_.doing.set(.@"asks for its end", 100);
    try works.put(arena, "main", main_);
    try works.put(arena, "lane-xhigh", lane);
    try writeWaits(arena, &text.writer, .{ .records = &records, .unread = 1 }, &works, zero, zero + 24 * h);
    try testing.expectEqualStrings(
        \\2 changes landed from 12:00 AM ET 2026-12-28 to 12:00 AM ET 2026-12-29; 0 handed in more than once, 0 taken out
        \\                             middle   worst tenth  counted
        \\start to tests pass          2h 00m        2h 00m        1
        \\tests pass to hand-in        1h 00m        1h 00m        1
        \\hand-in to joined                5m            5m        1
        \\joined to landed                20m        2h 00m        2
        \\tests pass to landed         1h 25m        1h 25m        1
        \\start to landed              3h 25m        3h 25m        1
        \\on main within an hour and a half after the tests passed: 1 of 1
        \\the agents called their model 300 times: 150 calls, 75.0 million tokens read and 0.20 million written for each change that landed
        \\calls for                 all           lane-xhigh          main
        \\asks for its end          220   73 %           120           100
        \\edits                      80   27 %            80             0
        \\no "started": y
        \\no "red": x, y
        \\no "green": y
        \\no "handed-in": y
        \\not on main yet: z, handed in at 7:00 AM ET 2026-12-28
        \\1 lines of the file could not be read
        \\
    , text.written());
}

test "a transcript: an answer in several lines is one call, with the figures of its last line" {
    const transcript =
        \\{"type":"user","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"user","content":"\"type\":\"assistant\""}}
        \\{"message":{"id":"msg_1","content":[{"type":"thinking"}],"usage":{"input_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":100,"output_tokens":1}},"type":"assistant","timestamp":"2026-12-28T10:00:01.000Z"}
        \\{"message":{"id":"msg_1","content":[{"type":"tool_use","name":"Bash","input":{"command":"tail -5 x.log"}}],"usage":{"input_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":100,"output_tokens":50}},"type":"assistant","timestamp":"2026-12-28T10:00:02.000Z"}
        \\{"message":{"id":"msg_2","usage":{"input_tokens":3,"output_tokens":7}},"type":"assistant","timestamp":"2026-12-28T10:05:00.000Z"}
        \\{"message":{"id":"msg_3","usage":{"input_tokens":3,"output_tokens":7}},"type":"assistant","timestamp":"2026-12-29T10:05:00.000Z"}
        \\{"message":{"id":"msg_4","usa
    ;
    var work: Work = .{};
    try work.add(testing.allocator, transcript, parseIso("2026-12-28T05:00:00Z").?, parseIso("2026-12-29T05:00:00Z").?);
    try testing.expectEqual(2, work.calls);
    try testing.expectEqual(115, work.read);
    try testing.expectEqual(57, work.written);
    try testing.expectEqual(1, work.doing.get(.@"reads a log"));
    try testing.expectEqual(1, work.doing.get(.@"no tool"));
}

test "what a call was for" {
    for ([_]struct { []const u8, []const u8, []const u8, Doing }{
        .{ "Bash", "until grep -q '^exit' x.log; do sleep 5; done", "", .@"asks for its end" },
        .{ "Bash", "bash tmp/remote/crane-remote.sh --os linux x 'zig build lints' > x.log; tail -5 x.log", "", .@"starts a job" },
        .{ "Bash", "grep -n error x.log | head", "", .@"reads a log" },
        .{ "Bash", "grep -n 'fn x' src/dom/node.zig", "", .reads },
        .{ "Bash", "git diff main...HEAD", "", .reads },
        .{ "Bash", "git add -A; git commit -qm x", "", .git },
        .{ "Bash", "python3 - <<'E'\nopen(p,'w').write(s)\nE", "", .edits },
        .{ "Bash", "ssh -n x uptime", "", .@"looks at a host" },
        .{ "Read", "", "/x/y.log", .@"reads a log" },
        .{ "Read", "", "/x/y.zig", .reads },
        .{ "Edit", "", "/x/y.zig", .edits },
        .{ "SendMessage", "", "", .@"writes a message" },
        .{ "ToolSearch", "", "", .@"other tools" },
    }) |c| try testing.expectEqual(c[3], doingOf(c[0], c[1], c[2]));
}

test "the transcripts of a directory: an agent's kind is in the file beside its own" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const now = Io.Clock.real.now(testing.io).toSeconds();
    var time: [20]u8 = undefined;
    const line = try std.fmt.allocPrint(arena, "{{\"type\":\"assistant\",\"timestamp\":\"{s}.123Z\",\"message\":{{\"id\":\"msg_1\",\"usage\":{{\"input_tokens\":5}}}}}}\n", .{isoTime(&time, now)[0..19]});
    try tmp.dir.createDirPath(testing.io, "s/subagents");
    for ([_][]const u8{ "s.jsonl", "s/subagents/a.jsonl", "s/subagents/b.jsonl" }) |f| try tmp.dir.writeFile(testing.io, .{ .sub_path = f, .data = line });
    for ([_][]const u8{ "s/subagents/a.meta.json", "s/subagents/b.meta.json" }) |f| try tmp.dir.writeFile(testing.io, .{ .sub_path = f, .data = "{\"agentType\":\"lane-xhigh\",\"model\":\"x\"}" });
    const works = try agentWork(arena, testing.io, try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{&tmp.sub_path}), now - 10, now + 10);
    try testing.expectEqual(2, works.count());
    try testing.expectEqual(1, works.get("main").?.calls);
    try testing.expectEqual(2, works.get("lane-xhigh").?.calls);
    try testing.expectEqual(10, works.get("lane-xhigh").?.read);
}

/// For tests: a repository of its own, with a branch `main` that has one commit.
pub const Repository = struct {
    arena: Allocator,
    git: Git,

    pub fn init(arena: Allocator, sub_path: []const u8) !Repository {
        const r: Repository = .{ .arena = arena, .git = .{ .io = testing.io, .dir = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{sub_path}) } };
        try Io.Dir.cwd().createDirPath(testing.io, r.git.dir);
        try r.do(&.{ "init", "-q", "-b", "main" });
        for ([_][2][]const u8{ .{ "user.name", "x" }, .{ "user.email", "x@example.com" }, .{ "commit.gpgsign", "false" }, .{ "core.logAllRefUpdates", "true" }, .{ "core.hooksPath", "none" } }) |c| try r.do(&.{ "config", c[0], c[1] });
        _ = try r.commit("the first", 1700000000);
        return r;
    }

    pub fn do(self: *const Repository, argv: []const []const u8) !void {
        if ((try self.git.run(self.arena, argv)) == null) {
            std.debug.print("git {s} failed\n", .{try std.mem.join(self.arena, " ", argv)});
            return error.GitFailed;
        }
    }

    /// A commit of what is staged, or of nothing, that was written at `at`.
    pub fn commit(self: *const Repository, message: []const u8, at: i64) ![]const u8 {
        try self.do(&.{ "commit", "-q", "--allow-empty", "-m", message, try std.fmt.allocPrint(self.arena, "--date=@{d} +0000", .{at}) });
        return (try self.git.commit(self.arena, "HEAD")).?;
    }

    fn records(found: []const Record, event: Event) usize {
        var n: usize = 0;
        for (found) |r| n += @intFromBool(r.event == event);
        return n;
    }
};

fn recordOf(found: []const Record, change: []const u8, event: Event) ?Record {
    return for (found) |r| {
        if (r.event == event and std.mem.eql(u8, r.change, change)) break r;
    } else null;
}

test "main's own history says when each change was begun, joined and landed, and which one was taken out" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const r: Repository = try .init(arena, &tmp.sub_path);
    const born = Io.Clock.real.now(testing.io).toSeconds();
    // A branch with work that is older than it; one on top of it; one whose work is as young as itself; a joined tree.
    try r.do(&.{ "switch", "-q", "-c", "lane/old", "main" });
    _ = try r.commit("later", 1_750_000_000);
    const old = try r.commit("work", 1_740_000_000);
    try r.do(&.{ "switch", "-q", "-c", "lane/top" });
    const top = try r.commit("more", 1_760_000_000);
    try r.do(&.{ "switch", "-q", "-c", "lane/young", "main" });
    const young = try r.commit("work", born + 100);
    try r.do(&.{ "switch", "-q", "-c", "lane/t9-try", "main" });
    _ = try r.commit("mends", born);
    try r.do(&.{ "switch", "-q", "-c", "round", "main" });
    for ([_][]const u8{ "lane/old", "lane/top", "lane/young", "lane/t9-try" }) |b| {
        try r.do(&.{ "merge", "-q", "--no-ff", "-m", try std.fmt.allocPrint(arena, "Merge {s} {s} (Fixes #1): a change", .{ b, (try r.git.commit(arena, b)).? }), b });
    }
    try r.do(&.{ "switch", "-q", "main" });
    try r.do(&.{ "merge", "-q", "--ff-only", "round" });

    const first = try landings(arena, r.git, &.{}, "main", &.{"lane/t9-"}, 0);
    try testing.expectEqual(3, Repository.records(first, .landed));
    try testing.expectEqual(3, Repository.records(first, .joined));
    try testing.expectEqual(null, recordOf(first, "t9-try", .landed));
    try testing.expectEqualStrings(old, recordOf(first, "old", .landed).?.commit);
    try testing.expect(recordOf(first, "old", .landed).?.at >= born);
    const old_start = recordOf(first, "old", .started).?;
    try testing.expectEqual(1_740_000_000, old_start.at);
    try testing.expectEqualStrings("the oldest commit", old_start.from);
    // The older branch's work is not the work of the one on top of it.
    try testing.expectEqual(1_760_000_000, recordOf(first, "top", .started).?.at);
    const young_start = recordOf(first, "young", .started).?;
    try testing.expect(young_start.at >= born and young_start.at < born + 100);
    try testing.expectEqualStrings("the branch's birth", young_start.from);

    try testing.expectEqual(0, (try landings(arena, r.git, first, "main", &.{"lane/t9-"}, 0)).len);

    // The branch goes on after its landing: its birth is no start any more. What was handed in under a name keeps it.
    try r.do(&.{ "switch", "-q", "lane/young" });
    const next = try r.commit("the next work", born + 500);
    try r.do(&.{ "switch", "-q", "main" });
    try r.do(&.{ "merge", "-q", "--no-ff", "-m", "Merge lane/young (Refs #2)", "lane/young" });
    try r.do(&.{ "commit", "-q", "--allow-empty", "-m", try std.fmt.allocPrint(arena, "Revert \"a change\"\n\nThis reverts commit {s}, reversing\nchanges made to {s}.", .{ (try r.git.commit(arena, "round~1")).?, (try r.git.commit(arena, "round~2")).? }) });
    const known = [_]Record{.{ .change = "second", .commit = next, .event = .@"handed-in", .at = born }};
    const second = try landings(arena, r.git, &known, "main", &.{"lane/t9-"}, 0);
    try testing.expectEqual(born + 500, recordOf(second, "second", .started).?.at);
    try testing.expectEqualStrings(next, recordOf(second, "second", .landed).?.commit);
    const out = recordOf(second, "young", .@"taken-out").?;
    try testing.expectEqualStrings(young, out.commit);
    try testing.expectEqual(1, Repository.records(second, .@"taken-out"));

    // Main's moves before the time that is asked for are not read.
    try testing.expectEqual(0, (try landings(arena, r.git, &.{}, "main", &.{}, born + 10_000)).len);

    // A hand-in of the one on top leaves out what the other one handed in.
    const start = (try startOf(arena, r.git, "lane/top", top, "round~4", try othersBelow(arena, r.git, &.{
        .{ .change = "old", .commit = old, .event = .@"handed-in", .at = born },
        .{ .change = "young", .commit = young, .event = .@"handed-in", .at = born },
    }, "top", top, "round~4"))).?;
    try testing.expectEqual(1_760_000_000, start.at);

    // A commit that git has thrown away since is below nobody, and stops no hand-in.
    const below = try startedAt(arena, r.git, &.{
        .{ .change = "old", .commit = old, .event = .@"handed-in", .at = born },
        .{ .change = "gone", .commit = &@as([40]u8, @splat('1')), .event = .@"handed-in", .at = born },
        .{ .change = "young", .commit = young, .event = .@"handed-in", .at = born },
    }, "lane/top", top, "round~4");
    try testing.expectEqual(1_760_000_000, below.?.at);
}

test "a hand-in has its times from the jobs' logs, and a log that says something else is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const r: Repository = try .init(arena, &tmp.sub_path);
    try r.do(&.{ "switch", "-q", "-c", "lane/x", "main" });
    const tip = try r.commit("work", 1_740_000_000);
    const Ended = struct { name: []const u8, exit: u8, at: []const u8 };
    for ([_]Ended{
        .{ .name = "red.log", .exit = 1, .at = "3:00 PM ET 2026-12-28" },
        .{ .name = "red-again.log", .exit = 1, .at = "3:30 PM ET 2026-12-28" },
        .{ .name = "green.log", .exit = 0, .at = "4:00 PM ET 2026-12-28" },
        .{ .name = "green-other.log", .exit = 0, .at = "4:10 PM ET 2026-12-28" },
    }) |j| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = j.name, .data = try std.fmt.allocPrint(arena, "crane-remote: tree {s} clean\nwork\ncrane-remote: exit {d} at {s}\n", .{ tip, j.exit, j.at }) });
    }
    const at = struct {
        fn in(a: Allocator, dir: []const u8, name: []const u8) ![]const u8 {
            return std.fs.path.join(a, &.{ dir, name });
        }
    }.in;
    var o: Options = .{};
    try o.red.append(arena, try at(arena, r.git.dir, "red-again.log"));
    try o.red.append(arena, try at(arena, r.git.dir, "red.log"));
    try o.green.append(arena, try at(arena, r.git.dir, "green.log"));
    try o.green.append(arena, try at(arena, r.git.dir, "green-other.log"));
    var why: []const u8 = "";
    const now = parseIso("2026-12-28T21:30:00Z").?;
    const found = (try handIn(arena, r.git, &.{}, &o, "lane/x", now, &why)).?;
    try testing.expectEqual(4, found.len);
    for (found) |f| {
        try testing.expectEqualStrings("x", f.change);
        try testing.expectEqualStrings(tip, f.commit);
    }
    try testing.expectEqual(1_740_000_000, recordOf(found, "x", .started).?.at);
    const red = recordOf(found, "x", .red).?;
    try testing.expectEqual(parseIso("2026-12-28T20:00:00Z").?, red.at);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "red.log at {s}", .{tip[0..9]}), red.from);
    try testing.expectEqual(parseIso("2026-12-28T21:10:00Z").?, recordOf(found, "x", .green).?.at);
    try testing.expectEqual(now, recordOf(found, "x", .@"handed-in").?.at);

    try o.green.append(arena, try at(arena, r.git.dir, "red.log"));
    try testing.expectEqual(null, try handIn(arena, r.git, &.{}, &o, "lane/x", now, &why));
    try testing.expect(std.mem.endsWith(u8, why, "red.log: given for green, and it ended with 1"));
    try testing.expectEqual(null, try handIn(arena, r.git, &.{}, &.{ .commit = "nothing" }, "lane/x", now, &why));
    try testing.expectEqualStrings("nothing is no commit here", why);
}
