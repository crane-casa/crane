//! A round: a few finished changes joined on main, and the checks in front of a landing
//! at that one tree (GitHub #2179). What its checks said decides, and nothing else does:
//! `judge` reads it all again each time that it is asked, starts what is missing and says
//! what is known. So whoever starts it after a crash comes to the same answer.
//!
//! When something is red:
//! - it is the change's that changed the failing test or the file that is wrong;
//! - else a failing test runs three times alone. Green then, chance made it fail, and it
//!   needs an issue; a crash or a leak is never chance;
//! - red then, it runs at the commit that the round stands on. Red there too, it is no
//!   change's of the round. With one seed alone it is an old bug, which the integrator has a
//!   paper about (chance.zig), and the round goes on; the second one of them stops it, and so
//!   does whatever fails there with another seed too;
//! - else it is the change's that is alone in the test's area, or the one with whose merge
//!   the check begins to fail.
//! Who is found is told at once, whatever else is still asked (`Asked`).
//! Two things need not wait until every check has ended: a file that does not compile, and a test
//! that failed each time. Whoever is found for one goes back, and the others are joined again.

const std = @import("std");
const blame_ = @import("blame.zig");
const change_times = @import("change_times");
const checks_ = @import("checks.zig");
const jobs_ = @import("jobs.zig");
const join = @import("join.zig");
const reaches = @import("reaches.zig");
const results = @import("results.zig");
const settings_ = @import("settings.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Check = checks_.Check;
const Failure = results.Failure;
const Git = change_times.Git;

pub const Round = struct {
    /// What it stands on.
    main: []const u8,
    /// In the order in which they were joined; the last one's merge is what is checked.
    members: []const join.Member,

    pub fn head(self: *const Round) []const u8 {
        return self.members[self.members.len - 1].merge;
    }
};

/// A member that goes back.
pub const Out = struct {
    member: usize,
    check: []const u8,
    why: enum { its_file, its_area, its_merge },
    failure: Failure,
    log: []const u8,
};

/// A failure that nobody was asked about, for `member` goes back for another one and may have done it too.
pub const Unasked = struct { member: usize, failure: Failure };

/// A failure that is no member's.
pub const Note = struct {
    kind: enum {
        /// The test passed three times alone, or the whole check at the same tree.
        chance,
        /// It ends its process or leaks now and then, and has an issue.
        known,
        /// It fails for its seed, at the commit that the round stands on too, and passes with another.
        of_main,
    },
    check: []const u8,
    failure: Failure,
    log: []const u8,
    /// `of_main`: what it said at that commit.
    there: []const u8 = "",
};

pub const Verdict = union(enum) {
    /// So many jobs run.
    wait: usize,
    green: []const Note,
    red: struct { out: []const Out, notes: []const Note },
    /// Nobody can say more: the integrator has to look.
    stuck: []const u8,
};

/// What is known already, whatever the verdict is.
pub const Asked = struct {
    /// A failure is one that stays: it names a test, a file or a row, or it came twice at the
    /// same tree and not at the one before.
    certain: bool = false,
    /// Who goes back. It is told now; the others are joined again once everything is answered.
    out: []const Out = &.{},
    unasked: []const Unasked = &.{},
    /// What is main's own.
    of_main: []const Note = &.{},
    /// The checks that have failed by now, and with what.
    failed: []const Failed = &.{},
    /// Tests that failed each time that they were asked for.
    sure: []const Sure = &.{},
};

pub const Failed = struct { check: []const u8, names: []const []const u8, log: []const u8 };

/// A test that failed each time, and the members whose files reach it: none where nobody's do.
pub const Sure = struct { check: []const u8, failure: Failure, suspects: []const usize };

pub const Desk = struct {
    arena: Allocator,
    io: Io,
    git: Git,
    jobs: jobs_.Jobs,
    settings: *const settings_.Settings,
    checks: []const Check,
    /// Names of tests whose failure has an issue, and words that have one, between » and « (`results.saysKnown`).
    known: []const []const u8 = &.{},
    /// Whether the checks behind main are there to take out what they find. Until then all stand in front.
    behind: bool = false,
    /// How many tests failed for their seed in the round's other trees (`Note.kind.of_main`).
    of_main: usize = 0,
};

const Done = struct { exit: u8, log: []const u8, path: []const u8 };

/// A check that has come to its end.
const Ended = struct { *const Check, Done };

const Judging = struct {
    d: *const Desk,
    round: *const Round,
    maps: blame_.Maps,
    /// What the checks are about; `{commit}` stands for the tree that is asked.
    about: checks_.About,
    /// Whether a failure is one that stays, and not the machine's or the network's.
    certain: bool = false,
    running: usize = 0,
    stuck: ?[]const u8 = null,
    /// A check behind main that failed and names nothing. Where another failure names a member, that one goes first.
    unnamed: ?[]const u8 = null,
    out: std.ArrayList(Out) = .empty,
    unasked: std.ArrayList(Unasked) = .empty,
    notes: std.ArrayList(Note) = .empty,
    sure: std.ArrayList(Sure) = .empty,

    /// What became of a job, or null as long as it runs. One that never began, or whose
    /// machine ended it, is given again, twice.
    fn result(self: *Judging, name: []const u8, commit: []const u8, check: *const Check, command: []const u8) !?Done {
        const d = self.d;
        const stands = if (check.stands == .front) "land" else "behind";
        for (1..4) |try_| {
            // The command of a program says which commit it is about.
            const own = try std.mem.replaceOwned(u8, d.arena, command, "{commit}", commit);
            const again = if (try_ == 1) "" else try std.fmt.allocPrint(d.arena, "-{d}", .{try_});
            var ask: jobs_.Ask = .{
                .name = if (try_ == 1) name else try std.fmt.allocPrint(d.arena, "{s}-{d}", .{ name, try_ }),
                .commit = commit,
                .checkout = "",
                // As many trees on the machines as may run at once, whatever the rounds are about.
                // What a landing waits for goes first there, by this name.
                // What is asked at the round's own commit takes the tree that the check had: what it built is there.
                // Another tree each time: the one before may be on a machine that is closed, and cannot leave it.
                .place = if (std.mem.eql(u8, commit, self.round.head()))
                    try std.fmt.allocPrint(d.arena, "{s}-{s}{s}", .{ stands, check.name, again })
                else if (std.mem.startsWith(u8, name, "alone-") or std.mem.startsWith(u8, name, "again-") or std.mem.startsWith(u8, name, "whole-"))
                    try std.fmt.allocPrint(d.arena, "{s}-q{d}", .{ stands, std.hash.Wyhash.hash(try_, try std.mem.concat(d.arena, u8, &.{ name, commit })) % 8 })
                else
                    try std.fmt.allocPrint(d.arena, "{s}-{s}{s}", .{ stands, name, again }),
                .system = check.system,
                .command = own,
                .minutes = check.minutes,
                .here = check.program != null,
            };
            switch (try d.jobs.state(d.arena, ask)) {
                .running => {
                    self.running += 1;
                    return null;
                },
                .absent => {
                    ask.checkout = try checkout(d, commit);
                    try d.jobs.start(d.arena, ask);
                    self.running += 1;
                    return null;
                },
                .ended => |exit| {
                    const log = try d.jobs.log(d.arena, ask);
                    const path = try std.fmt.allocPrint(d.arena, "{s}/{s}/{s}.log", .{ d.settings.runs, commit, ask.name });
                    const began = results.beganAt(log);
                    if (began != null and std.mem.eql(u8, began.?, commit) and (ask.here or results.ranOn(log, @tagName(ask.system)))) {
                        // The machine's own ends: a limit, a kill, a lost line.
                        const of_machine = exit >= 124 and (try results.failures(d.arena, log, exit))[0].kind == .unexplained;
                        if (!of_machine) return .{ .exit = exit, .log = log, .path = path };
                    }
                    if (try_ == 3) self.stuck = try std.fmt.allocPrint(d.arena, "{s} did not run to its end three times; the last: {s}", .{ name, path });
                },
            }
        }
        return null;
    }

    fn sendOut(self: *Judging, member: usize, why: @FieldType(Out, "why"), check: *const Check, failure: Failure, log: []const u8) !void {
        for (self.out.items) |o| if (o.member == member) return self.unasked.append(self.d.arena, .{ .member = member, .failure = failure });
        try self.out.append(self.d.arena, .{ .member = member, .check = check.name, .why = why, .failure = failure, .log = log });
    }

    fn note(self: *Judging, kind: @FieldType(Note, "kind"), check: *const Check, failure: Failure, log: []const u8) !void {
        try self.notes.append(self.d.arena, .{ .kind = kind, .check = check.name, .failure = failure, .log = log });
    }

    /// Whose failures are, that one check found of one kind and in one suite. They are asked
    /// about together: what broke one of them has most often broken all.
    fn consider(self: *Judging, members: []const blame_.Member, check: *const Check, group: []const Failure, log: []const u8) !void {
        const arena = self.d.arena;
        const main = self.round.main;
        var left: std.ArrayList(Failure) = .empty;
        var suspects: std.ArrayList(usize) = .empty;
        var somebody = true;
        // They changed the file that the test stands in.
        var owners: std.ArrayList(usize) = .empty;
        for (group) |f| {
            const b = try blame_.blame(arena, members, f, self.maps);
            // What the compiler or a lint says of a file is his who changed it. A test may stand in one's
            // file and fail with another's change: the trees around them say it.
            if (b.by == .file and b.suspects.len == 1 and f.kind != .@"test") {
                try self.sendOut(b.suspects[0], .its_file, check, f, log);
                continue;
            }
            if (left.items.len == asked_together) continue;
            try left.append(arena, f);
            if (b.suspects.len == 0 or b.by == .nothing) somebody = false;
            for (b.suspects) |m| {
                try addOnce(arena, &suspects, m);
                if (b.by == .file) try addOnce(arena, &owners, m);
            }
            if (b.by == .file and f.kind == .@"test") for (try blame_.reachedBy(arena, members, blame_.suiteOf(f.step))) |m| try addOnce(arena, &suspects, m);
        }
        if (left.items.len == 0) return;
        const kind = left.items[0].kind;
        const is_program = kind == .web or kind == .row;
        var name, var command = try self.question(check, left.items);

        // Nothing is named that could be asked for alone: a machine without room says that too.
        // Behind main it would take a landing out of it, and the trees between say only where the check came to
        // another end, not that something is lost: a comparison of two programs that are one ends there too.
        const behind = check.stands == .behind and for (left.items) |*f| {
            if (f.isNamed()) break false;
        } else true;
        const says_nothing = kind == .step or kind == .unexplained or behind;
        if (says_nothing) {
            const head = self.round.head();
            // A part of the check, where the table has one, is sooner through.
            const part = check.program == null and check.retry != null;
            if (!part or ((try self.result(name, head, check, command)) orelse return).exit == 0) {
                name = try std.fmt.allocPrint(arena, "whole-{s}", .{check.name});
                command = (try checks_.commandOf(arena, check, self.d.settings.programs, self.about)).?;
                if (((try self.result(name, head, check, command)) orelse return).exit == 0) {
                    var f = left.items[0];
                    f.names = try arena.dupe([]const u8, &.{try std.fmt.allocPrint(arena, "the check {s}", .{check.name})});
                    return self.note(.chance, check, f, log);
                }
            }
            if (behind) {
                self.unnamed = try std.fmt.allocPrint(arena, "{s} failed twice and names nothing that failed: {s}", .{ check.name, log });
                return;
            }
        } else if (kind == .@"test" or (is_program and command.len == 0)) self.certain = true;

        // A program compares two trees, and what it lost in the one may be the machine's or the network's of that minute,
        // whatever the program itself makes of it. Before a tree between is asked, this one has to lose it again.
        if (is_program and command.len > 0) {
            const alone = (try self.result(name, self.round.head(), check, command)) orelse return;
            var still: std.ArrayList(Failure) = .empty;
            for (left.items) |f| switch (try answerOf(arena, alone, f, left.items.len)) {
                .fails => try still.append(arena, f),
                .passes => if (results.isCrash(f)) {
                    self.stuck = try std.fmt.allocPrint(arena, "{s} does not come again when it is asked for alone, and it is no chance: {s}", .{ f.names[0], log });
                } else try self.note(.chance, check, f, log),
                .nothing => self.stuck = try std.fmt.allocPrint(arena, "{s} says nothing plain at {s}, and whether {s} is lost hangs on it: {s}", .{ name, self.round.head()[0..9], f.names[0], alone.path }),
            };
            if (still.items.len > 0) self.certain = true;
            left = still;
        }

        // A test that its own run asked again twice, alone, and that failed each time, has failed three times. On December
        // 31, 2026 a round waited 20 minutes to hear that a second time.
        const is_sure = for (left.items) |f| {
            if (!results.failedEachTime(f)) break false;
        } else true;
        if (kind == .@"test" and is_sure) {
            std.mem.sort(usize, suspects.items, {}, std.sort.asc(usize));
            try self.sure.append(arena, .{ .check = check.name, .failure = try together(arena, left.items), .suspects = try arena.dupe(usize, suspects.items) });
        }
        if (kind == .@"test" and !is_sure) {
            const alone = (try self.result(name, self.round.head(), check, command)) orelse return;
            if (try self.couldNotAsk(alone, left.items[0], left.items.len, self.round.head())) return;
            var still: std.ArrayList(Failure) = .empty;
            for (left.items) |f| {
                // What fails here lands by no other answer than a change that goes back.
                if (try answerOf(arena, alone, f, left.items.len) != .passes) {
                    try still.append(arena, f);
                } else if (!results.isNeverChance(f) and isAskedWithItsSeed(f, left.items[0])) {
                    try self.note(.chance, check, f, log);
                } else if (self.isKnown(f)) {
                    try self.note(.known, check, f, log);
                } else if (somebody and suspects.items.len == 1) {
                    // It does not come when it is asked for, so no tree can say whose it is, and it is not chance.
                    try self.sendOut(suspects.items[0], .its_area, check, f, log);
                } else {
                    self.stuck = try std.fmt.allocPrint(arena, "{s} {s}, and {d} changes of the round reach it: {s}", .{ f.names[0], if (results.isNeverChance(f)) "ends its process or leaks now and then" else "failed with a seed that nobody could ask for again", suspects.items.len, log });
                }
            }
            left = still;
        }
        if (left.items.len == 0) return;
        // Another failure named one of them already: without it the next round says more.
        for (self.out.items) |o| if (std.mem.findScalar(usize, suspects.items, o.member) != null) {
            return self.unasked.append(arena, .{ .member = o.member, .failure = try together(arena, left.items) });
        };
        const all = try arena.dupe(usize, try blame_.everybody(arena, members));
        std.mem.sort(usize, all, {}, std.sort.asc(usize));
        var q: Question = .{ .judging = self, .members = members, .check = check, .name = name, .command = command, .asked = left.items, .left = left.items, .last = all[all.len - 1] };
        // A program compares with what was there before.
        var main_answered = true;
        if (!is_program) {
            const there = try q.howMany(main);
            if (there > 0) {
                if (try self.result(name, main, check, command)) |before| {
                    var of_main: std.ArrayList(Failure) = .empty;
                    var of_members: std.ArrayList(Failure) = .empty;
                    for (left.items) |f| {
                        const too = try q.isThere(f, main) and try answerOf(arena, before, f, there) == .fails;
                        try (if (too) &of_main else &of_members).append(arena, f);
                    }
                    if (of_main.items.len > 0) {
                        self.certain = false;
                        try self.withAnotherSeed(check, of_main.items, before, log);
                        if (of_members.items.len == 0) return;
                        left = of_members;
                        q.left = left.items;
                    }
                } else main_answered = false;
            }
            if (main_answered) self.certain = true;
        }
        const whole = try together(arena, left.items);
        std.mem.sort(usize, suspects.items, {}, std.sort.asc(usize));
        // To ask for a web test or a row at one more tree costs an hour: whoever alone reaches it has it.
        if (is_program and somebody and suspects.items.len == 1) return self.sendOut(suspects.items[0], .its_area, check, whole, log);
        if (command.len == 0) {
            self.stuck = try std.fmt.allocPrint(arena, "{s}: {s} is one of {d} changes', and nothing can ask for it alone: {s}", .{ check.name, whole.names[0], suspects.items.len, log });
            return;
        }

        if (kind == .@"test" and somebody) {
            // Whose files say it is asked first. It is his when it fails with his change and passes in the tree before.
            const likely = while (true) switch (try blame_.Search.next(arena, suspects.items, &q.known, Known.ask)) {
                .found => |m| break m,
                .try_ => |trees| if (!try q.ask(trees)) return,
            };
            if (std.mem.findScalar(usize, all, likely)) |at| {
                if (!try q.ask(all[at -| 1 .. at + 1]) or !main_answered) return;
                if (q.known.fails.get(likely).? and (at == 0 or !q.known.fails.get(all[at - 1]).?)) {
                    return self.sendOut(likely, if (std.mem.findScalar(usize, owners.items, likely) != null) .its_file else if (suspects.items.len == 1) .its_area else .its_merge, check, whole, log);
                }
            }
        }
        while (true) switch (try blame_.Search.next(arena, if (is_program and somebody) suspects.items else all, &q.known, Known.ask)) {
            .found => |m| return if (main_answered) self.sendOut(m, .its_merge, check, whole, log),
            .try_ => |trees| if (!try q.ask(trees)) return,
        };
    }

    /// Whether a question had no answer because the build failed and not the test. That says nothing of any change: the
    /// round stands, and whoever looks hears which build it is. On January 1, 2027 a change of the build made each run of a test by its name fail.
    fn couldNotAsk(self: *Judging, done: Done, failure: Failure, asked: usize, commit: []const u8) !bool {
        const arena = self.d.arena;
        if (done.exit == 0 or try answerOf(arena, done, failure, asked) != .nothing) return false;
        for (try results.failures(arena, done.log, done.exit)) |f| if (f.kind == .step or f.kind == .compile) {
            const words = for (f.lines) |line| {
                if (std.mem.find(u8, line, "error: ") != null) break line;
            } else f.step;
            self.stuck = try std.fmt.allocPrint(arena, "nobody could be asked about {s} at {s}, the build fails there: {s}: {s}", .{ failure.names[0], commit[0..9], words, done.path });
            return true;
        };
        return false;
    }

    /// Asks whose each failure of these checks is: of all, or of the tests in front alone that failed each time.
    fn considerEach(self: *Judging, members: []const blame_.Member, ended: []const Ended, which: enum { all, each_time }) !void {
        const arena = self.d.arena;
        var seen: std.array_hash_map.String(void) = .empty;
        for (ended) |e| {
            const c, const done = e;
            if (which == .each_time and c.stands != .front) continue;
            // What failed by chance has been asked again already.
            if (which == .all) for (try results.chances(arena, done.log)) |f| {
                if (!(try seen.getOrPut(arena, f.names[0])).found_existing) try self.note(if (self.saysKnown(f)) .known else .chance, c, f, done.path);
            };
            var groups: std.array_hash_map.String(std.ArrayList(Failure)) = .empty;
            for (try results.failures(arena, done.log, done.exit)) |f| for (try results.apart(arena, f)) |one| {
                if (which == .each_time and (one.kind != .@"test" or !results.failedEachTime(one))) continue;
                // What it says has an issue: nobody is asked whose it is.
                if (self.saysKnown(one)) {
                    if (which == .all) try self.note(.known, c, one, done.path);
                    continue;
                }
                // One test may fail in two checks.
                if (one.kind == .@"test" and (try seen.getOrPut(arena, one.names[0])).found_existing) continue;
                const of = switch (one.kind) {
                    // Those of one seed together: a question has one, and each test that was repeated has its own.
                    .@"test" => try std.fmt.allocPrint(arena, "{s} {s}", .{ blame_.suiteOf(one.step), results.seedOf(one) orelse "" }),
                    .web, .row => @tagName(one.kind),
                    // Each error of the compiler and each program is a matter of its own.
                    else => try std.fmt.allocPrint(arena, "{d}", .{groups.count()}),
                };
                const group = try groups.getOrPutValue(arena, of, .empty);
                try group.value_ptr.append(arena, one);
            };
            for (groups.values()) |g| try self.consider(members, c, g.items, done.path);
        }
    }

    /// Some tests fail at the commit that the round stands on as they do in the round: no change of
    /// it did that. Whether it is their seed alone, the tests of their files say, run once more
    /// with another one; the rest of the program has passed. If it is, that is a bug which main has had,
    /// and nobody's change waits for it; the integrator has a paper (chance.zig).
    fn withAnotherSeed(self: *Judging, check: *const Check, group: []const Failure, before: Done, log: []const u8) !void {
        const arena = self.d.arena;
        const main = self.round.main[0..9];
        for (group) |f| {
            // That commit has passed every check, or main would not have it: it is red now, or what
            // changed is not in the tree. Nothing lands on that, nor on a crash or a leak.
            const never = results.isNeverChance(f) or for (try results.failures(arena, before.log, before.exit)) |all| {
                if (for (try results.apart(arena, all)) |one| {
                    if (one.kind == f.kind and results.isNeverChance(one)) break true;
                } else false) break true;
            } else false;
            if (f.kind == .@"test" and results.seedOf(f) != null and !never) continue;
            self.stuck = try std.fmt.allocPrint(arena, "{s} fails at {s} too, which main has: {s}", .{ if (f.kind == .@"test") f.names[0] else check.name, main, log });
            return;
        }
        const name, const command = try self.otherSeed(check, group);
        const done = (try self.result(name, self.round.head(), check, command)) orelse return;
        for (group) |f| switch (try answerOfFile(arena, done, f)) {
            .passes => try self.notes.append(arena, .{ .kind = .of_main, .check = check.name, .failure = f, .log = log, .there = before.path }),
            .fails => self.stuck = try std.fmt.allocPrint(arena, "{s} fails at {s} too, which main has, and its file fails with another seed too: {s}", .{ f.names[0], main, done.path }),
            .nothing => self.stuck = try std.fmt.allocPrint(arena, "{s} says nothing plain at {s}, and whether {s} fails for its seed alone hangs on it: {s}", .{ name, self.round.head()[0..9], f.names[0], done.path }),
        };
    }

    /// The job that runs the files of some tests with another seed, and its name.
    fn otherSeed(self: *Judging, check: *const Check, group: []const Failure) !struct { []const u8, []const u8 } {
        const arena = self.d.arena;
        var names: std.ArrayList([]const u8) = .empty;
        var patterns: std.array_hash_map.String(void) = .empty;
        for (group) |f| {
            const name = f.names[0];
            try names.append(arena, name);
            const title = std.mem.find(u8, name, ".test.");
            try patterns.put(arena, if (title) |i| try std.fmt.allocPrint(arena, "{s}*", .{name[0 .. i + ".test.".len]}) else name, {});
        }
        var out: std.ArrayList(u8) = .empty;
        const form = try formOf(arena, check.command);
        try out.print(arena, "zig build {s}{s}", .{ try stepOf(arena, try self.specs(), blame_.suiteOf(group[0].step)), form });
        for (patterns.keys()) |pattern| try appendFilter(arena, &out, pattern);
        try out.appendSlice(arena, " -Dlaunch-seed=random -j4 --summary line");
        const id = @as(u32, @truncate(std.hash.Wyhash.hash(0, try std.mem.concat(arena, u8, &.{ try std.mem.join(arena, ",", names.items), form }))));
        return .{ try std.fmt.allocPrint(arena, "other-{x:0>8}", .{id}), out.items };
    }

    /// Some failures that are asked for alone, at one tree after the other.
    const Question = struct {
        judging: *Judging,
        members: []const blame_.Member,
        check: *const Check,
        name: []const u8,
        command: []const u8,
        /// What the command runs.
        asked: []const Failure,
        /// Those of them that are asked about still.
        left: []const Failure,
        /// The last member that could have done it: what comes after it are words.
        last: usize,
        known: Known = .{},

        /// Whether a commit has the test at all: one that somebody brought is not there before him.
        fn isThere(self: *const Question, failure: Failure, commit: []const u8) !bool {
            if (failure.kind != .@"test") return true;
            const d = self.judging.d;
            const path = (try blame_.fileOf(d.arena, self.members, failure)) orelse return true;
            const title = failure.names[0][(std.mem.find(u8, failure.names[0], ".test.") orelse return true) + ".test.".len ..];
            return for (try reaches.titlesOf(d.arena, d.git, commit, path)) |t| {
                if (std.mem.eql(u8, t, title)) break true;
            } else false;
        }

        fn howMany(self: *const Question, commit: []const u8) !usize {
            var n: usize = 0;
            for (self.asked) |f| if (try self.isThere(f, commit)) {
                n += 1;
            };
            return n;
        }

        /// Asks at the trees that end with these members, side by side. False as long as one of them has not
        /// answered, or when one says nothing plain.
        fn ask(self: *Question, trees: []const usize) !bool {
            const j = self.judging;
            const arena = j.d.arena;
            var all_answered = true;
            for (trees) |m| {
                if (self.known.fails.contains(m)) continue;
                const merge = j.round.members[m].merge;
                // It is known to fail in the last one that is more than words.
                const fails = m >= self.last or fails: {
                    const there = try self.howMany(merge);
                    if (there == 0) break :fails false;
                    const done = (try j.result(self.name, merge, self.check, self.command)) orelse {
                        all_answered = false;
                        continue;
                    };
                    var fails = false;
                    var unclear = false;
                    for (self.left) |f| if (try self.isThere(f, merge)) switch (try answerOf(arena, done, f, there)) {
                        .fails => fails = true,
                        .nothing => unclear = true,
                        .passes => {},
                    };
                    if (unclear and !fails and try j.couldNotAsk(done, self.left[0], there, merge)) return false;
                    if (unclear and !fails) {
                        j.stuck = try std.fmt.allocPrint(arena, "{s} says nothing plain at {s}, and whose {s} is hangs on it: {s}/{s}/{s}.log", .{ self.name, merge[0..9], self.left[0].names[0], j.d.settings.runs, merge, self.name });
                        return false;
                    }
                    break :fails fails;
                };
                try self.known.fails.put(arena, m, fails);
            }
            return all_answered;
        }
    };

    fn addOnce(arena: Allocator, list: *std.ArrayList(usize), i: usize) !void {
        if (std.mem.findScalar(usize, list.items, i) == null) try list.append(arena, i);
    }

    /// The directories of tests that the build of the round's commit knows by a name.
    fn specs(self: *const Judging) ![]const []const u8 {
        return reaches.specsOf(self.d.arena, (try reaches.textAt(self.d.arena, self.d.git, self.round.head(), "build.zig")) orelse return &.{});
    }

    fn isKnown(self: *const Judging, failure: Failure) bool {
        return for (self.d.known) |k| {
            if (std.mem.eql(u8, k, failure.names[0])) break true;
        } else false;
    }

    fn saysKnown(self: *const Judging, failure: Failure) bool {
        return for (self.d.known) |k| {
            if (results.saysKnown(k, failure)) break true;
        } else false;
    }

    /// The job that asks about some failures alone, and its name; an empty command where nothing can.
    fn question(self: *Judging, check: *const Check, group: []const Failure) !struct { []const u8, []const u8 } {
        const arena = self.d.arena;
        var names: std.ArrayList([]const u8) = .empty;
        for (group) |f| if (f.names.len > 0) try names.append(arena, f.names[0]);
        const all = try std.mem.join(arena, ",", names.items);
        const form = try formOf(arena, check.command);
        const id = @as(u32, @truncate(std.hash.Wyhash.hash(0, all)));
        return switch (group[0].kind) {
            .@"test" => .{ try questionName(arena, try std.mem.concat(arena, u8, &.{ all, form }), results.seedOf(group[0]) orelse "random"), try aloneCommand(arena, try self.specs(), blame_.suiteOf(group[0].step), form, names.items, results.seedOf(group[0]) orelse "random", try self.limitOf(check, group)) },
            else => |kind| .{
                if (kind == .web or kind == .row) try std.fmt.allocPrint(arena, "again-{s}-{x:0>8}", .{ check.name, id }) else try std.fmt.allocPrint(arena, "again-{s}", .{check.name}),
                (try checks_.retryOf(arena, check, self.d.settings.programs, .{ .paths = &.{}, .tests = &.{}, .commit = "{commit}", .base = self.round.main, .item = all })) orelse "",
            },
        };
    }

    /// How many seconds a test may take that came to no end before, or null where all have what every test has.
    /// Ten times what it takes at the commit that the round stands on, and never more than every test has:
    /// with three runs, each of which tries three times, a test that never ends took an hour to say so (December 31, 2026).
    fn limitOf(self: *Judging, check: *const Check, group: []const Failure) !?u64 {
        const d = self.d;
        const has_no_end = for (group) |f| {
            if (results.hasNoEnd(f)) break true;
        } else false;
        if (!has_no_end) return null;
        const log = try d.jobs.log(d.arena, .{ .name = check.name, .commit = self.round.main, .checkout = "", .place = "", .system = check.system, .command = "", .minutes = check.minutes, .here = check.program != null });
        var most: u64 = 0;
        for (group) |f| most = @max(most, results.mostSeconds(log, f.step, f.names[0]) orelse return null);
        return @min(most * 10, every_limit);
    }

    const Known = struct {
        fails: std.AutoHashMapUnmanaged(usize, bool) = .empty,

        fn ask(context: *const anyopaque, member: usize) ?bool {
            const self: *const Known = @ptrCast(@alignCast(context));
            return self.fails.get(member);
        }
    };
};

/// No question has more in it: what broke so many tests is found with twenty of them.
const asked_together = 20;

/// The seconds that every test has.
const every_limit = 300;

/// How often a question has a test run.
const runs_of_a_question = 3;

const Answer = enum { passes, fails, nothing };

/// What a question's job says about `failure`, which is one of `asked`. A test passes when the
/// launcher ran it three times and it failed in none; it fails when its name is among those that
/// did. Whatever else the job says or does not say is no answer, and nobody may take it for one.
fn answerOf(arena: Allocator, done: Done, failure: Failure, asked: usize) !Answer {
    switch (failure.kind) {
        // The check has no name for it: it passes or it does not.
        .compile, .step, .unexplained => return if (done.exit == 0) .passes else .fails,
        .@"test", .web, .row => {},
    }
    var of_its_kind = false;
    for (try results.failures(arena, done.log, done.exit)) |f| if (f.kind == failure.kind) {
        of_its_kind = true;
        for (f.names) |n| if (std.mem.eql(u8, n, failure.names[0])) return .fails;
    };
    if (failure.kind == .@"test") return if (results.runsOf(done.log, asked) >= runs_of_a_question) .passes else .nothing;
    // A program that names others has looked at this one too; one that names none has not come so far.
    return if (done.exit == 0 or of_its_kind) .passes else .nothing;
}

/// What a run of a test's whole file says, with another seed than the one it fails with: nothing
/// where the program that has the test did not run.
fn answerOfFile(arena: Allocator, done: Done, failure: Failure) !Answer {
    for (try results.failures(arena, done.log, done.exit)) |f| if (f.kind == .@"test") return .fails;
    return if (done.exit == 0 and results.ranIn(done.log, failure.step)) .passes else .nothing;
}

/// Several failures as one, for whoever gets them back.
fn together(arena: Allocator, group: []const Failure) !Failure {
    var names: std.ArrayList([]const u8) = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    for (group) |f| {
        try names.appendSlice(arena, f.names);
        try lines.appendSlice(arena, f.lines);
    }
    return .{ .kind = group[0].kind, .step = group[0].step, .names = names.items, .lines = lines.items };
}

/// The name of the job that asks for tests by their names, with this seed, in a build of this form. Its answer stays
/// beside the commit for whoever asks the same, and nobody else may take it for his: what an ordinary build said is none
/// for the thread checker, and what passed with other seeds none for a random page that fails with its own. On January 1,
/// 2027 a landing that had nothing to do with it would have come out again for such an answer, two hours old.
pub fn questionName(arena: Allocator, tests_and_form: []const u8, seed: []const u8) ![]const u8 {
    const what = try std.mem.concat(arena, u8, &.{ tests_and_form, " ", seed });
    return std.fmt.allocPrint(arena, "alone-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, what)))});
}

/// Three runs of some tests of one suite, each in a process of its own, with the seed that
/// they failed with: a random test that fails for its seed fails again. Each run has another
/// limit, for the build answers from its cache what it has run in the same words before.
/// With a `limit` of its own a single test that fails once has failed: the others would wait as long for nothing.
fn aloneCommand(arena: Allocator, specs: []const []const u8, suite: []const u8, form: []const u8, names: []const []const u8, seed: []const u8, limit: ?u64) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "end=0; for i in 1 2 3; do zig build {s}{s}", .{ try stepOf(arena, specs, suite), form });
    for (names) |name| try appendFilter(arena, &out, name);
    try out.print(arena, " -Dlaunch-batch=1 -Dlaunch-seed={s} -Dlaunch-timeout=$(({d} + ($(date +%s) * 3 + i) % {d})) -j4 --summary line || {s}; done; exit $end", .{
        seed,
        limit orelse every_limit,
        @as(u64, if (limit == null) every_limit else 60),
        if (limit != null and names.len == 1) "{ end=1; break; }" else "end=1",
    });
    return out.items;
}

/// The switches of a check's command that make other programs of the same tests: the thread checker, and a
/// part that the platform is without. A question has them too. On December 31, 2026 a test that had failed under the
/// thread checker was asked for in ordinary builds of four commits; it passed in each, as it had to, and the
/// newest landing would have been taken out for it.
fn formOf(arena: Allocator, command: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeScalar(u8, command, ' ');
    while (words.next()) |w| for ([_][]const u8{ "-Dsanitize-", "-Dplatform-" }) |start| if (std.mem.startsWith(u8, w, start)) try out.print(arena, " {s}", .{w});
    return out.items;
}

/// The step of the build that runs a suite: that of its directory where the build knows it by a name.
fn stepOf(arena: Allocator, specs: []const []const u8, suite: []const u8) ![]const u8 {
    if (std.mem.eql(u8, suite, "tests-browser")) return "test-browser";
    // (On January 1, 2027 one of these took ten minutes without an answer.)
    if (std.mem.eql(u8, suite, "tests-cli")) return "test-launch -Dspec=" ++ reaches.spec_of_cli;
    if (std.mem.startsWith(u8, suite, "tools-") or std.mem.startsWith(u8, suite, "wpt_runner-")) return "test-tools";
    // On December 31, 2026 such a question took twelve minutes at each tree: it had every test program of the browser made.
    const directory = if (std.mem.startsWith(u8, suite, "kit_")) "platform" else if (std.mem.findScalar(u8, suite, '-')) |i| suite[i + 1 ..] else "";
    for (specs) |s| if (std.mem.eql(u8, s, directory)) return std.fmt.allocPrint(arena, "test-launch -Dspec={s}", .{directory});
    return "test-launch";
}

/// Whether what passed when `first`'s seed was asked for says something about `failure`: only that it does not fail with this seed. One without a
/// seed, or with another, has failed until somebody has looked: on January 1, 2027 a page that fails each time with its seed landed as chance.
fn isAskedWithItsSeed(failure: Failure, first: Failure) bool {
    return std.mem.eql(u8, results.seedOf(failure) orelse return false, results.seedOf(first) orelse return false);
}

/// A shell has nothing to read in it, and `*` stands for whatever is left out.
fn appendFilter(arena: Allocator, out: *std.ArrayList(u8), name: []const u8) !void {
    const pattern = try arena.dupe(u8, name);
    for (pattern) |*c| if (!std.ascii.isAlphanumeric(c.*) and std.mem.findScalar(u8, "_. ,:-", c.*) == null) {
        c.* = '*';
    };
    try out.print(arena, " -Dtest-filter='{s}'", .{pattern});
}

/// The checkouts that the lander made, a directory for each commit, below one of its own.
fn checkoutsOf(d: *const Desk) ![]const u8 {
    return std.fs.path.join(d.arena, &.{ d.settings.checkouts, "land" });
}

fn checkout(d: *const Desk, commit: []const u8) ![]const u8 {
    const above = try checkoutsOf(d);
    const path = try std.fs.path.join(d.arena, &.{ above, commit[0..12] });
    if ((try d.git.run(d.arena, &.{ "-C", path, "rev-parse", "HEAD" }))) |has| if (std.mem.eql(u8, has, commit)) return path;
    try Io.Dir.cwd().createDirPath(d.io, above);
    if ((try d.git.run(d.arena, &.{ "worktree", "add", "-q", "--force", "--detach", path, commit })) == null) return error.NoCheckout;
    return path;
}

/// Takes the checkouts away in which nothing works any more. The jobs of a check behind main,
/// or of a round that was joined again, may still be at theirs.
pub fn clean(d: *const Desk) !void {
    const above = try checkoutsOf(d);
    var dir = Io.Dir.cwd().openDir(d.io, above, .{ .iterate = true }) catch return;
    defer dir.close(d.io);
    var each = dir.iterate();
    while (try each.next(d.io)) |e| if (e.kind == .directory) {
        const path = try std.fs.path.join(d.arena, &.{ above, e.name });
        if (try d.git.run(d.arena, &.{ "-C", path, "rev-parse", "HEAD" })) |commit| if (try d.jobs.busy(d.arena, commit)) continue;
        _ = try d.git.run(d.arena, &.{ "worktree", "remove", "--force", path });
    };
}

/// The verdict on a round before its landing.
pub fn judge(d: *const Desk, round: *const Round, asked: *Asked) !Verdict {
    var front: std.ArrayList(*const Check) = .empty;
    for (d.checks) |*c| if (c.stands == .front or !d.behind) try front.append(d.arena, c);
    return judgeAsking(d, round, front.items, asked);
}

/// The verdict of these checks on what the round's members brought. A round may be a part
/// of main's history as well: what it stands on is the commit that passed last.
pub fn judgeBy(d: *const Desk, round: *const Round, checks: []const *const Check) !Verdict {
    var asked: Asked = .{};
    return judgeAsking(d, round, checks, &asked);
}

/// The same; `asked` has what is known by now.
pub fn judgeAsking(d: *const Desk, round: *const Round, checks: []const *const Check, asked: *Asked) !Verdict {
    const arena = d.arena;
    var paths: std.ArrayList([]const u8) = .empty;
    const members = try arena.alloc(blame_.Member, round.members.len);
    for (round.members, members) |m, *b| {
        b.* = .{ .change = m.change, .paths = m.paths };
        try paths.appendSlice(arena, m.paths);
    }
    var j: Judging = .{
        .d = d,
        .round = round,
        .maps = .{
            .web = (try d.git.run(arena, &.{ "show", try std.fmt.allocPrint(arena, "{s}:tools/merge_gate_ab_dirs.txt", .{round.main}) })) orelse "",
            .rows = (try d.git.run(arena, &.{ "show", try std.fmt.allocPrint(arena, "{s}:tools/merge_gate_cost_rows.txt", .{round.main}) })) orelse "",
        },
        .about = .{ .paths = paths.items, .tests = try reaches.testFiles(arena, d.git, round.head(), paths.items), .commit = "{commit}", .base = round.main },
    };
    j.about.touched = try reaches.touched(arena, d.git, round.main, round.head(), j.about.tests);
    defer asked.certain = j.certain;
    var ended: std.ArrayList(Ended) = .empty;
    for (checks) |c| {
        const command = (try checks_.commandOf(arena, c, d.settings.programs, j.about)) orelse continue;
        const done = (try j.result(c.name, round.head(), c, command)) orelse continue;
        try ended.append(arena, .{ c, done });
    }
    if (j.stuck) |why| return .{ .stuck = why };
    var failed: std.ArrayList(Failed) = .empty;
    for (ended.items) |e| if (e[1].exit != 0) {
        var names: std.ArrayList([]const u8) = .empty;
        for (try results.failures(arena, e[1].log, e[1].exit)) |f| try names.appendSlice(arena, f.names);
        if (names.items.len > 0) try failed.append(arena, .{ .check = e[0].name, .names = names.items, .log = e[1].path });
    };
    asked.failed = failed.items;
    defer asked.sure = j.sure.items;
    // What does not compile, and is one member's own file, keeps every check of this tree from
    // saying more. The others go on without it now, and not when the last check has ended.
    if (j.running > 0) {
        for (ended.items) |e| for (try results.failures(arena, e[1].log, e[1].exit)) |f| if (f.kind == .compile) {
            const b = try blame_.blame(arena, members, f, j.maps);
            if (b.by == .file and b.suspects.len == 1) try j.sendOut(b.suspects[0], .its_file, e[0], f, e[1].path);
        };
        // So does a test of a check in front that failed each time that it was asked for: the trees around the
        // changes say whose it is while the other checks run. On December 31, 2026 a round knew after 15 minutes
        // that a test fails each time, and asked whose it is 14 minutes later, behind the whole tests.
        const running = j.running;
        if (j.out.items.len == 0) try j.considerEach(members, ended.items, .each_time);
        asked.out = j.out.items;
        asked.unasked = j.unasked.items;
        // Two such tests may be two changes': the round is joined again once, when both are answered.
        if (j.out.items.len > 0 and j.running == running) return .{ .red = .{ .out = j.out.items, .notes = &.{} } };
        // Else not before all of them have ended: each may name somebody, and none is asked twice for it. What
        // the questions said by now is read again then.
        j.certain = false;
        return .{ .wait = j.running };
    }
    try j.considerEach(members, ended.items, .all);
    asked.out = j.out.items;
    asked.unasked = j.unasked.items;
    var of_main: std.ArrayList(Note) = .empty;
    for (j.notes.items) |n| if (n.kind == .of_main) try of_main.append(arena, n);
    asked.of_main = of_main.items;
    if (j.running > 0) return .{ .wait = j.running };
    if (j.stuck) |why| return .{ .stuck = why };
    // One is a bug that has waited for its seed. With two of them something else may be wrong.
    if (of_main.items.len > 0 and d.of_main + of_main.items.len > 1) {
        const last = of_main.items[of_main.items.len - 1];
        return .{ .stuck = try std.fmt.allocPrint(arena, "{s} is the second test of the round that fails at {s} too, for its seed: {s}", .{ last.failure.names[0], round.main[0..9], last.log }) };
    }
    if (j.out.items.len > 0) return .{ .red = .{ .out = j.out.items, .notes = j.notes.items } };
    if (j.unnamed) |why| return .{ .stuck = why };
    return .{ .green = j.notes.items };
}

const testing = std.testing;

test "a program's finding is his whose files reach it, or it is asked for alone at the trees between" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    t.behind = false;
    t.settings.programs = &.{ .{ .name = "web", .command = "web {commit} on {base}" }, .{ .name = "web-file", .command = "file {item} {commit} on {base}" } };
    t.checks = &.{.{ .name = "web", .program = "web", .retry_program = "web-file", .minutes = 9 }};
    // No map: whoever changed code. The layout and the DOM are asked for, and the first one has it.
    const lost = try t.end(arena, "web", "words", 1, "lander: web css/a.html 7 passed, now 6");
    const name = try std.fmt.allocPrint(arena, "again-web-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, "css/a.html")))});
    const again = try t.end(arena, name, "words", 1, "lander: web css/a.html 7 passed, now 6");
    const found = (try t.verdict(arena, &.{ lost, again, try t.end(arena, name, "network", 1, "lander: web css/a.html 7 passed, now 6") })).red;
    try testing.expectEqual(1, found.out[0].member);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "web@words {s}@words {s}@layout {s}@network", .{ name, name, name }), try t.started(arena));
    const asked = t.fake.started.items[2];
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "file css/a.html {s} on {s}", .{ t.round.members[0].merge, t.round.main }), asked.command);
    try testing.expect(asked.here);
    // What it does not lose when it is asked for alone, at the same tree, nobody took from it.
    const once = (try t.verdict(arena, &.{lost})).green;
    try testing.expectEqual(.chance, once[0].kind);
    try testing.expectEqualStrings("css/a.html", once[0].failure.names[0]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "web@words {s}@words", .{name}), try t.started(arena));
    try testing.expect(!t.asked.certain);
    // A crash is no chance, and a question that says nothing is no answer.
    try testing.expect(std.mem.startsWith(u8, (try t.verdict(arena, &.{try t.end(arena, "web", "words", 1, "lander: web css/a.html crashed")})).stuck, "css/a.html does not come again when it is asked for alone, and it is no chance: "));
    try testing.expect(std.mem.find(u8, (try t.verdict(arena, &.{ lost, try t.end(arena, name, "words", 1, "no room on the disk") })).stuck, " says nothing plain at ") != null);
    // One of two comes again: that one is looked for, under both names, for they were asked for together.
    const two = try t.end(arena, "web", "words", 1, "lander: web css/a.html 7 passed, now 6\nlander: web css/b.html 9 passed, now 3");
    const both = try std.fmt.allocPrint(arena, "again-web-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, "css/a.html,css/b.html")))});
    const of_two = (try t.verdict(arena, &.{ two, try t.end(arena, both, "words", 1, "lander: web css/b.html 9 passed, now 3"), try t.end(arena, both, "network", 1, "lander: web css/b.html 9 passed, now 3") })).red;
    try testing.expectEqual(1, of_two.out[0].member);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"css/b.html"}), of_two.out[0].failure.names);
    // Nothing asks for a row alone: the integrator decides.
    t.checks = &.{.{ .name = "web", .program = "web", .minutes = 9 }};
    try testing.expect(std.mem.startsWith(u8, (try t.verdict(arena, &.{lost})).stuck, "web: css/a.html is one of 3 changes'"));
}

/// A round of four changes: a layout with a test of its own, a network, a change of the DOM, and words.
const Trial = struct {
    world: join.World,
    round: Round,
    settings: settings_.Settings,
    fake: jobs_.Fake,
    known: []const []const u8 = &.{},
    behind: bool = true,
    checks: []const Check = &table,
    asked: Asked = .{},

    const table = [_]Check{
        .{ .name = "tests", .command = "all tests", .retry = "check", .minutes = 9 },
        .{ .name = "repeated", .command = "repeat {tests}", .when = .tests, .minutes = 9 },
        .{ .name = "web", .command = "web tests", .stands = .behind, .within = 3, .minutes = 9 },
    };

    fn init(arena: Allocator, sub_path: []const u8) !Trial {
        var w: join.World = try .init(arena, sub_path);
        try join.World.write(arena, w.repository.git, "build.zig", "const valid_specs = [_][]const u8{ \"all\", \"dom\", \"fetch\", \"html\", \"storage\" };\n");
        w.main = try w.repository.commit("the build", 1_700_000_150);
        try w.change("layout", "main", "tests/html/snap_test.zig", "test \"snap\" {}\n", 1);
        try w.change("network", "main", "src/fetch/scheduler.zig", "", 2);
        try w.change("dom", "main", "src/dom/node.zig", "", 3);
        try w.change("words", "main", "docs/x.md", "x", 4);
        const joined = try join.join(arena, w.round, null, w.main, w.candidates.items, 10);
        const here = (try w.repository.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?;
        return .{
            .world = w,
            .round = .{ .main = w.main, .members = joined.members },
            .settings = .{ .events = "", .ready = "", .runs = "/runs", .checkouts = try std.fmt.allocPrint(arena, "{s}/.git/checkouts", .{here}), .job = &.{}, .message_check = &.{} },
            .fake = .{ .gpa = arena, .ends = &.{} },
        };
    }

    /// Asks until there is a verdict; the jobs that were asked for are in `fake`.
    fn verdict(self: *Trial, arena: Allocator, ends: []const jobs_.Fake.End) !Verdict {
        self.fake = .{ .gpa = arena, .ends = ends };
        const d: Desk = .{ .arena = arena, .io = testing.io, .git = self.world.repository.git, .jobs = self.fake.jobs(), .settings = &self.settings, .checks = self.checks, .known = self.known, .behind = self.behind };
        while (true) switch (try judge(&d, &self.round, &self.asked)) {
            .wait => {},
            else => |v| {
                try clean(&d);
                return v;
            },
        };
    }

    fn started(self: *Trial, arena: Allocator) ![]const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (self.fake.started.items) |a| {
            const at = if (std.mem.eql(u8, a.commit, self.round.main)) "main" else for (self.round.members) |m| {
                if (std.mem.eql(u8, m.merge, a.commit)) break m.change;
            } else "?";
            const name = if (std.mem.startsWith(u8, a.name, "alone-")) "alone" else a.name;
            try out.append(arena, try std.fmt.allocPrint(arena, "{s}@{s}", .{ name, at }));
        }
        return std.mem.join(arena, " ", out.items);
    }

    fn end(self: *Trial, arena: Allocator, name: []const u8, at: []const u8, exit: u8, said: []const u8) !jobs_.Fake.End {
        const commit = if (std.mem.eql(u8, at, "main")) self.round.main else for (self.round.members) |m| {
            if (std.mem.eql(u8, m.change, at)) break m.merge;
        } else self.round.head();
        return .{ .name = try std.fmt.allocPrint(arena, "{s}@{s}", .{ name, commit[0..12] }), .exit = exit, .log = try std.fmt.allocPrint(arena, "crane-remote: tree {{commit}} clean\n{s}\ncrane-remote: exit {d} at 3:51 PM ET 2026-12-28\n", .{ said, exit }) };
    }
};

/// What the launcher says of one failing test of a suite.
fn failing(comptime suite: []const u8, comptime name: []const u8, comptime how: []const u8) []const u8 {
    return "test\n+- test " ++ suite ++ " 3 pass, 1 fail (4 total)\nerror: '" ++ name ++ "' failed:\n       FAIL " ++ name ++ " (first run: " ++ how ++ ", batch 0 position 0, seed 0x1; alone: pass fail)\nfailed command: x";
}

fn aloneName(arena: Allocator, name: []const u8) ![]const u8 {
    return questionName(arena, name, "0x1");
}

test "a test that failed with another seed is another question, and so is one in another build" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = try questionName(arena, "old_test.test.x", "0x1");
    try testing.expectEqualStrings(one, try questionName(arena, "old_test.test.x", "0x1"));
    for ([_][]const u8{ try questionName(arena, "old_test.test.x", "0x2"), try questionName(arena, "old_test.test.x", "random"), try questionName(arena, "old_test.test.x -Dsanitize-thread", "0x1") }) |other| {
        try testing.expect(std.mem.startsWith(u8, other, "alone-") and !std.mem.eql(u8, one, other));
    }
}

test "a round is green when every check in front passed; what stands behind runs in front as long as nothing takes changes out" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    try testing.expectEqual(0, (try t.verdict(arena, &.{})).green.len);
    try testing.expectEqualStrings("tests@words repeated@words", try t.started(arena));
    try testing.expectEqualStrings("repeat tests/html/snap_test.zig", t.fake.started.items[1].command);
    t.behind = false;
    try testing.expectEqual(0, (try t.verdict(arena, &.{})).green.len);
    try testing.expectEqualStrings("tests@words repeated@words web@words", try t.started(arena));
}

test "whose file does not compile goes back at once; whose test fails when it fails with his change and not before; one test in two checks is one failure" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const snap = try aloneName(arena, "snap_test.test.snap");
    const red = (try t.verdict(arena, &.{
        try t.end(arena, "tests", "words", 1, failing("tests-html", "snap_test.test.snap", "fail")),
        try t.end(arena, "repeated", "words", 1, "VERIFY FAIL snap_test.test.snap: batched 0/10 in one process, alone 0/5\n  first failure: batched run 1: fail\n  its seed: 0x1\ntest-verify\n+- test-verify tests-html failure\nfailed command: x"),
        try t.end(arena, snap, "words", 1, failing("tests-html", "snap_test.test.snap", "fail")),
        try t.end(arena, snap, "layout", 1, failing("tests-html", "snap_test.test.snap", "fail")),
    })).red;
    try testing.expectEqual(1, red.out.len);
    try testing.expectEqual(0, red.out[0].member);
    try testing.expectEqual(.its_file, red.out[0].why);
    try testing.expect(std.mem.endsWith(u8, red.out[0].log, "/tests.log"));
    // Main has no such test: nobody asks there.
    try testing.expectEqualStrings("tests@words repeated@words alone@words alone@layout", try t.started(arena));
    // The change of the DOM breaks the test that the layout brought: it is not the layout's.
    const other = (try t.verdict(arena, &.{
        try t.end(arena, "tests", "words", 1, failing("tests-html", "snap_test.test.snap", "fail")),
        try t.end(arena, snap, "words", 1, failing("tests-html", "snap_test.test.snap", "fail")),
    })).red;
    try testing.expectEqual(1, other.out.len);
    try testing.expectEqual(2, other.out[0].member);
    try testing.expectEqual(.its_merge, other.out[0].why);
    try testing.expectEqualStrings("tests@words repeated@words alone@words alone@layout alone@network", try t.started(arena));
    const compile = (try t.verdict(arena, &.{try t.end(arena, "tests", "words", 1, "test\n+- compile exe x debug native 1 errors\nsrc/dom/node.zig:1:1: error: no\nfailed command: x")})).red;
    try testing.expectEqual(2, compile.out[0].member);
}

test "a file that does not compile and is one change's own sends it back while other checks run" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const wrong = "test\n+- compile exe x debug native 1 errors\n{s}:1:1: error: no\nfailed command: x";
    t.fake = .{ .gpa = arena, .slow = &.{"repeated"}, .ends = try arena.dupe(jobs_.Fake.End, &.{try t.end(arena, "tests", "words", 1, try std.fmt.allocPrint(arena, wrong, .{"src/dom/node.zig"}))}) };
    const d: Desk = .{ .arena = arena, .io = testing.io, .git = t.world.repository.git, .jobs = t.fake.jobs(), .settings = &t.settings, .checks = t.checks, .behind = true };
    try testing.expectEqual(.wait, std.meta.activeTag(try judge(&d, &t.round, &t.asked)));
    const red = (try judge(&d, &t.round, &t.asked)).red;
    try testing.expectEqual(1, red.out.len);
    try testing.expectEqual(2, red.out[0].member);
    // Nobody's own file: the others are heard first, and a test that fails is no such matter.
    for ([_][]const u8{ try std.fmt.allocPrint(arena, wrong, .{"src/webidl/x.zig"}), failing("tests-html", "snap_test.test.snap", "fail") }) |said| {
        t.fake.ends = try arena.dupe(jobs_.Fake.End, &.{try t.end(arena, "tests", "words", 1, said)});
        try testing.expectEqual(.wait, std.meta.activeTag(try judge(&d, &t.round, &t.asked)));
    }
    try clean(&d);
}

test "whose test failed each time goes back while other checks run, once the trees around his change have said it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "snap_test.test.snap";
    const verified = "VERIFY FAIL snap_test.test.snap: batched 0/10 in one process, alone 0/5\n  first failure: batched run 1: fail\n  its seed: 0x1\ntest-verify\n+- test-verify tests-html failure\nfailed command: x";
    const his = try t.end(arena, try aloneName(arena, name), "layout", 1, failing("tests-html", name, "fail"));
    const judged = struct {
        /// What is said after some looks, while the whole tests still run.
        fn judged(trial: *Trial, in: Allocator, slow_ones: []const []const u8, ends: []const jobs_.Fake.End) !Verdict {
            trial.fake = .{ .gpa = in, .slow = slow_ones, .ends = ends };
            const d: Desk = .{ .arena = in, .io = testing.io, .git = trial.world.repository.git, .jobs = trial.fake.jobs(), .settings = &trial.settings, .checks = trial.checks, .behind = true };
            var v = try judge(&d, &trial.round, &trial.asked);
            for (0..8) |_| {
                if (v != .wait) break;
                v = try judge(&d, &trial.round, &trial.asked);
            }
            try clean(&d);
            return v;
        }
    }.judged;
    var slow: []const []const u8 = &.{"tests"};
    const said = try judged(&t, arena, slow, &.{ try t.end(arena, "repeated", "words", 1, verified), his });
    try testing.expectEqual(.red, std.meta.activeTag(said));
    try testing.expectEqual(1, said.red.out.len);
    try testing.expectEqual(0, said.red.out[0].member);
    try testing.expectEqual(1, t.asked.out.len);
    try testing.expectEqualStrings("tests@words repeated@words alone@layout", try t.started(arena));
    // Another suite's test is still asked for: the first one's change is told, and the round is joined again when both are known.
    const second = "VERIFY FAIL old_test.test.x: batched 0/10 in one process, alone 0/5\n  first failure: batched run 1: fail\n  its seed: 0x1\ntest-verify\n+- test-verify tests-fetch failure\nfailed command: x";
    const two = try t.end(arena, "repeated", "words", 1, "test\n" ++ verified ++ "\n" ++ second);
    slow = &.{ "tests", try aloneName(arena, "old_test.test.x") };
    try testing.expectEqual(.wait, std.meta.activeTag(try judged(&t, arena, slow, &.{ two, his })));
    try testing.expectEqual(1, t.asked.out.len);
    try testing.expectEqual(0, t.asked.out[0].member);
    slow = &.{"tests"};
    try testing.expectEqual(2, (try judged(&t, arena, slow, &.{ two, his, try t.end(arena, try aloneName(arena, "old_test.test.x"), "network", 1, failing("tests-fetch", "old_test.test.x", "fail")) })).red.out.len);
    // One that passed now and then may be chance, and one that nobody's tree explains is not told before the end.
    for ([_][]const jobs_.Fake.End{
        &.{try t.end(arena, "repeated", "words", 1, try std.mem.replaceOwned(u8, arena, verified, "alone 0/5", "alone 4/5"))},
        &.{ try t.end(arena, "repeated", "words", 1, second), try t.end(arena, try aloneName(arena, "old_test.test.x"), "main", 1, failing("tests-fetch", "old_test.test.x", "fail")) },
    }) |ends| {
        try testing.expectEqual(.wait, std.meta.activeTag(try judged(&t, arena, slow, ends)));
        try testing.expectEqual(0, t.asked.out.len);
    }
}

test "a build that fails where a test is asked for is no answer about the test: the round stands, and says which build it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "old_test.test.x";
    const alone = try aloneName(arena, name);
    const fails = try t.end(arena, "tests", "words", 1, failing("tests-fetch", name, "fail"));
    const broken = "test-launch\n+- fail failure\nerror: build.zig: the step `x` under `test-launch` holds the build's output\nBuild Summary: 436/440 steps succeeded (1 failed)";
    for ([_][]const jobs_.Fake.End{
        &.{ fails, try t.end(arena, alone, "words", 1, broken), try t.end(arena, alone, "network", 1, broken) },
        // At the round's commit the test fails, and a tree between is the one that cannot be built.
        &.{ fails, try t.end(arena, alone, "words", 1, failing("tests-fetch", name, "fail")), try t.end(arena, alone, "network", 1, broken) },
    }) |ends| {
        const why = (try t.verdict(arena, ends)).stuck;
        try testing.expect(std.mem.startsWith(u8, why, "nobody could be asked about old_test.test.x at "));
        try testing.expect(std.mem.find(u8, why, "the build fails there: error: build.zig: the step `x` under `test-launch` holds the build's output") != null);
    }
}

test "a repeated test is asked for with its own seed, and one that names none is never chance" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const said = "VERIFY FAIL old_test.test.{s}: batched 9/10 in one process, alone 5/5\n  first failure: batched run 2: fail\n{s}test-verify\n+- test-verify tests-fetch failure\nfailed command: x";
    const with = try std.fmt.allocPrint(arena, said, .{ "x", "  its seed: 0x5a3bf37e\n" });
    try testing.expectEqual(.chance, (try t.verdict(arena, &.{try t.end(arena, "repeated", "words", 1, with)})).green[0].kind);
    try testing.expect(std.mem.find(u8, t.fake.started.getLast().command, " -Dlaunch-seed=0x5a3bf37e ") != null);
    // It passed with other seeds, and that says nothing: the network alone reaches it.
    const without = (try t.verdict(arena, &.{try t.end(arena, "repeated", "words", 1, try std.fmt.allocPrint(arena, said, .{ "x", "" }))})).red;
    try testing.expectEqual(1, without.out[0].member);
    // Two that failed with two seeds are two questions.
    const two = try std.mem.concat(arena, u8, &.{ "VERIFY FAIL old_test.test.y: batched 9/10 in one process, alone 5/5\n  first failure: batched run 2: fail\n  its seed: 0x77\n", with });
    try testing.expectEqual(2, (try t.verdict(arena, &.{try t.end(arena, "repeated", "words", 1, two)})).green.len);
    var seeds: std.ArrayList(u8) = .empty;
    for (t.fake.started.items) |a| for ([_][]const u8{ "0x5a3bf37e", "0x77" }) |seed| {
        if (std.mem.find(u8, a.command, seed) != null) try seeds.print(arena, "{s} ", .{seed});
    };
    try testing.expectEqualStrings("0x77 0x5a3bf37e ", seeds.items);
}

test "a test that nobody changed runs alone, then on what was there before: chance, or his who is alone in its area" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "old_test.test.it isn't new";
    const alone = try aloneName(arena, name);
    const fails = try t.end(arena, "tests", "words", 1, failing("tests-fetch", name, "fail"));
    const alone_fails = try t.end(arena, alone, "words", 1, failing("tests-fetch", name, "fail"));
    const chance = (try t.verdict(arena, &.{fails})).green;
    try testing.expectEqual(.chance, chance[0].kind);
    try testing.expectEqualStrings("tests@words repeated@words alone@words", try t.started(arena));
    try testing.expectEqualStrings("end=0; for i in 1 2 3; do zig build test-launch -Dspec=fetch -Dtest-filter='old_test.test.it isn*t new' -Dlaunch-batch=1 -Dlaunch-seed=0x1 -Dlaunch-timeout=$((300 + ($(date +%s) * 3 + i) % 300)) -j4 --summary line || end=1; done; exit $end", t.fake.started.items[2].command);

    const network_fails = try t.end(arena, alone, "network", 1, failing("tests-fetch", name, "fail"));
    const area = (try t.verdict(arena, &.{ fails, alone_fails, network_fails })).red;
    try testing.expectEqual(1, area.out[0].member);
    try testing.expectEqual(.its_area, area.out[0].why);
    // Main's commit and the two trees around his change, side by side.
    try testing.expectEqualStrings("tests@words repeated@words alone@words alone@main alone@layout alone@network", try t.started(arena));
    // His files alone reach it, and it passes with them: the trees say whose it is.
    const elsewhere = (try t.verdict(arena, &.{ fails, alone_fails })).red;
    try testing.expectEqual(2, elsewhere.out[0].member);
    try testing.expectEqual(.its_merge, elsewhere.out[0].why);
    // It failed before his change came.
    const earlier = (try t.verdict(arena, &.{ fails, alone_fails, network_fails, try t.end(arena, alone, "layout", 1, failing("tests-fetch", name, "fail")) })).red;
    try testing.expectEqual(0, earlier.out[0].member);

    // A run in which no test had the name says nothing: it is not taken for a pass.
    const empty = (try t.verdict(arena, &.{ fails, try t.end(arena, alone, "words", 0, "Build Summary: 3/3 steps succeeded"), network_fails })).red;
    try testing.expectEqual(1, empty.out[0].member);

    // A crash that does not come again is no chance.
    const crash = (try t.verdict(arena, &.{try t.end(arena, "tests", "words", 1, failing("tests-fetch", name, "crash"))})).red;
    try testing.expectEqual(1, crash.out[0].member);
    const nobodys = try t.verdict(arena, &.{try t.end(arena, "tests", "words", 1, failing("tests-storage", "x_test.test.y", "leak"))});
    try testing.expect(std.mem.startsWith(u8, nobodys.stuck, "x_test.test.y ends its process or leaks now and then, and 0 changes"));
    t.known = &.{"x_test.test.y"};
    try testing.expectEqual(.known, (try t.verdict(arena, &.{try t.end(arena, "tests", "words", 1, failing("tests-storage", "x_test.test.y", "leak"))})).green[0].kind);
}

test "a failure whose own words have an issue is known, whatever the test and its seed, and one without them is not" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const words = "a style that is made again differs from the cascade";
    const at = comptime "test\n+- test tests-html 3 pass, 1 fail (4 total)\nerror: 'random_test.test.pages' failed:\n       FAIL random_test.test.pages (first run: crash, batch 614 position 0, seed 0x1; alone: crash crash)\n       thread 7 panic: ";
    const known = try t.end(arena, "tests", "words", 1, at ++ words ++ " in its flags\nfailed command: x");
    const other = try t.end(arena, "tests", "words", 1, at ++ "index out of bounds\nfailed command: x");
    const both = try t.end(arena, "tests", "words", 1, at ++ words ++ " in rotate\nerror: 'random_test.test.lines' failed:\n       FAIL random_test.test.lines (first run: crash, batch 1 position 0, seed 0x1; alone: crash crash)\n       thread 8 panic: index out of bounds\nfailed command: x");
    t.known = &.{"»" ++ words ++ "«"};
    const green = (try t.verdict(arena, &.{known})).green;
    try testing.expectEqual(1, green.len);
    try testing.expectEqual(.known, green[0].kind);
    // It fails each time with its seed, and nobody is asked about it.
    try testing.expectEqualStrings("tests@words repeated@words", try t.started(arena));
    for ([_]jobs_.Fake.End{ other, both }) |fails| {
        _ = try t.verdict(arena, &.{fails});
        try testing.expect(std.mem.find(u8, try t.started(arena), "alone@") != null);
    }
    // The words of a failure and no others: a test that has them for its name is not meant.
    t.known = &.{words};
    _ = try t.verdict(arena, &.{known});
    try testing.expect(std.mem.find(u8, try t.started(arena), "alone@") != null);
}

test "a test that came to no end is asked again with a limit from what it takes on main, and once is enough" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "old_test.test.x";
    const fails = try t.end(arena, "tests", "words", 1, failing("tests-fetch", name, "timeout"));
    const ran = "test\n+- test tests-fetch stderr\ntest_launcher: tests-fetch: seed 0x1, batch 10: PASS 9 SKIP 0 FAIL 0; wall 1 s\n";
    // Each limit is another one than before, up to a minute more.
    for ([_]struct { ?[]const u8, []const u8 }{
        // Main says nothing about it: what every test has.
        .{ null, "$((300 + ($(date +%s) * 3 + i) % 300)) -j4 --summary line || end=1; done" },
        // It is none of those that take over ten seconds.
        .{ ran, "$((100 + ($(date +%s) * 3 + i) % 60)) -j4 --summary line || { end=1; break; }; done" },
        .{ ran ++ "  slow: 14.2 s: old_test.test.x\n  slow: 11.0 s: old_test.test.y\n", "$((150 + ($(date +%s) * 3 + i) % 60)) -j4 --summary line || { end=1; break; }; done" },
        // Only the slowest are named.
        .{ ran ++ "  slow: 24.0 s: old_test.test.y\n  slow: 21.0 s: old_test.test.z\n  slow: and 23 more\n", "$((210 + ($(date +%s) * 3 + i) % 60)) -j4 --summary line || { end=1; break; }; done" },
        // Never longer than every test has.
        .{ ran ++ "  slow: 99.0 s: old_test.test.x\n", "$((300 + ($(date +%s) * 3 + i) % 60)) -j4 --summary line || { end=1; break; }; done" },
    }) |c| {
        const on_main = try t.end(arena, "tests", "main", 0, c[0] orelse "");
        _ = try t.verdict(arena, &.{ fails, on_main });
        const command = t.fake.started.items[2].command;
        if (std.mem.find(u8, command, try std.mem.concat(arena, u8, &.{ " -Dlaunch-timeout=", c[1] })) != null) continue;
        std.debug.print("{s}\n", .{command});
        return error.OtherLimit;
    }
    // One that fails in another way has its three runs.
    _ = try t.verdict(arena, &.{ try t.end(arena, "tests", "words", 1, failing("tests-fetch", name, "fail")), try t.end(arena, "tests", "main", 0, ran) });
    try testing.expect(std.mem.find(u8, t.fake.started.items[2].command, "$((300 + ") != null);
}

test "a test that failed alone too, each time that its own run asked it again, is not asked a third time" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "old_test.test.x";
    const now_and_then = failing("tests-fetch", name, "fail");
    const each_time = try std.mem.replaceOwned(u8, arena, now_and_then, "alone: pass fail", "alone: fail fail");
    const network_fails = try t.end(arena, try aloneName(arena, name), "network", 1, now_and_then);
    const red = (try t.verdict(arena, &.{ try t.end(arena, "tests", "words", 1, each_time), network_fails })).red;
    try testing.expectEqual(1, red.out[0].member);
    try testing.expectEqualStrings("tests@words repeated@words alone@main alone@layout alone@network", try t.started(arena));
    // So does one that was repeated.
    const verified = "VERIFY FAIL old_test.test.x: batched 0/10 in one process, alone 0/5\n  first failure: batched run 1: fail\n  its seed: 0x1\ntest-verify\n+- test-verify tests-fetch failure\nfailed command: x";
    try testing.expectEqual(1, (try t.verdict(arena, &.{ try t.end(arena, "repeated", "words", 1, verified), network_fails })).red.out[0].member);
    try testing.expectEqualStrings("tests@words repeated@words alone@main alone@layout alone@network", try t.started(arena));
}

test "a failure is main's own only where main's commit says so in plain words" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "old_test.test.it isn't new";
    const alone = try aloneName(arena, name);
    const fails = try t.end(arena, "tests", "words", 1, failing("tests-fetch", name, "fail"));
    const alone_fails = try t.end(arena, alone, "words", 1, failing("tests-fetch", name, "fail"));
    const network_fails = try t.end(arena, alone, "network", 1, failing("tests-fetch", name, "fail"));
    // On December 29, 2026 the test passed at main's commit, and the build knew the two runs after the
    // first: one pass in the log, which was taken for a failure, and a wrong change landed.
    for ([_]struct { u8, []const u8 }{
        .{ 0, "+- test tests-fetch stderr\ntest_launcher: tests-fetch: filter x: 1 of 94 tests; seed 0x1, batch 1: PASS 1 SKIP 0 FAIL 0; wall 0.0 s\nBuild Summary: 48/48 steps succeeded; 1/1 tests passed\nBuild Summary: 48/48 steps succeeded\nBuild Summary: 48/48 steps succeeded" },
        .{ 0, "Build Summary: 48/48 steps succeeded" },
        .{ 1, "test\n+- compile exe x debug native 1 errors\nsrc/webidl/x.zig:1:1: error: no\nfailed command: x" },
        .{ 1, "Killed" },
        .{ 1, failing("tests-fetch", "other_test.test.y", "fail") },
    }) |main_says| {
        const red = (try t.verdict(arena, &.{ fails, alone_fails, network_fails, try t.end(arena, alone, "main", main_says[0], main_says[1]) })).red;
        try testing.expectEqual(1, red.out[0].member);
        try testing.expectEqual(0, red.notes.len);
    }
    // Three runs, and none that the build knows from the one before.
    try testing.expect(std.mem.find(u8, t.fake.started.items[2].command, " -Dlaunch-timeout=$((300 + ($(date +%s) * 3 + i) % 300)) ") != null);
    // Main has the failure too, and with another seed as well: it is red, somebody has to look, and nothing lands.
    const main_fails = try t.end(arena, alone, "main", 1, failing("tests-fetch", name, "fail"));
    const other = try std.fmt.allocPrint(arena, "other-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, name)))});
    const both = try t.verdict(arena, &.{ fails, alone_fails, main_fails, try t.end(arena, other, "words", 1, failing("tests-fetch", name, "fail")) });
    try testing.expect(std.mem.startsWith(u8, both.stuck, "old_test.test.it isn't new fails at "));
    // With its one seed alone it is a bug that main has had, and the round is green without it.
    const passed = try t.end(arena, other, "words", 0, "test_launcher: tests-fetch: filter old_test.test.*: 3 of 94 tests; seed 0x2, batch 10: PASS 3 SKIP 0 FAIL 0; wall 0.0 s\nBuild Summary: 48/48 steps succeeded");
    const old = (try t.verdict(arena, &.{ fails, alone_fails, main_fails, passed })).green;
    try testing.expectEqual(1, old.len);
    try testing.expectEqual(.of_main, old[0].kind);
    try testing.expect(std.mem.endsWith(u8, old[0].log, "/tests.log"));
    try testing.expect(std.mem.find(u8, old[0].there, t.round.main) != null);
    try testing.expectEqualStrings("zig build test-launch -Dspec=fetch -Dtest-filter='old_test.test.*' -Dlaunch-seed=random -j4 --summary line", t.fake.started.getLast().command);
    // An issue for a test that fails now and then is no word for one that fails every time.
    t.known = &.{name};
    try testing.expectEqual(1, (try t.verdict(arena, &.{ fails, alone_fails, network_fails })).red.out[0].member);
    try testing.expectEqual(.chance, (try t.verdict(arena, &.{fails})).green[0].kind);
    t.known = &.{};

    // What names no test has passed on main's commit, or main would not have it: there somebody has to look.
    for ([_][]const u8{ "Segmentation fault", "it is wrong\ntest\n+- run exe lint_x failure\nfailed command: x", "test\n+- compile exe x debug native 1 errors\nsrc/webidl/x.zig:1:1: error: no\nfailed command: x" }) |said| {
        const wrong = try t.end(arena, "tests", "words", 1, said);
        const at_main = try t.verdict(arena, &.{
            wrong,
            try t.end(arena, "again-tests", "words", 1, said),
            try t.end(arena, "again-tests", "main", 1, said),
        });
        try testing.expect(std.mem.startsWith(u8, at_main.stuck, "tests fails at "));
    }
}

test "a question asks the step of the build that has the suite, and the build knows the directory that it names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const build = try Io.Dir.cwd().readFileAlloc(testing.io, "build.zig", arena, .unlimited);
    const specs = try reaches.specsOf(arena, build);
    try testing.expect(specs.len > 30);
    for ([_][2][]const u8{
        .{ "tests-mimesniff", "do zig build test-launch -Dspec=mimesniff -Dtest-filter=" },
        .{ "src-dom", "do zig build test-launch -Dspec=dom -Dtest-filter=" },
        .{ "tests-cli", "do zig build test-launch -Dspec=browser -Dtest-filter=" },
        .{ "tests-browser", "do zig build test-browser -Dtest-filter=" },
        // The build knows no such directory by itself, and would refuse to begin.
        .{ "tests-eventsource", "do zig build test-launch -Dtest-filter=" },
        .{ "src-raster", "do zig build test-launch -Dtest-filter=" },
        // What a platform is made of has a suite for each part, and the build has them all by one name.
        .{ blame_.suiteOf("test kit_html_layout 860 pass, 1 fail (861 total)"), "do zig build test-launch -Dspec=platform -Dtest-filter=" },
        .{ "", "do zig build test-launch -Dtest-filter=" },
        // `test-launch` has none of these.
        .{ "tools-lander", "do zig build test-tools -Dtest-filter=" },
        .{ "wpt_runner-ab", "do zig build test-tools -Dtest-filter=" },
    }) |c| {
        const command = try aloneCommand(arena, specs, c[0], "", &.{"x_test.test.y"}, "0x1", null);
        if (std.mem.find(u8, command, c[1]) != null) continue;
        std.debug.print("{s}: {s}\n", .{ c[0], command });
        return error.OtherStep;
    }
}

test "a question is asked in the build of its check, and one run that failed is asked again" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const name = "old_test.test.x";
    // The thread checker has each test once.
    const once = "VERIFY FAIL old_test.test.x: batched 0/1 in one process, alone 0/0\n  first failure: batched run 1: fail\n  its seed: 0x9\ntest-verify\n+- test-verify tests-html failure\nfailed command: x";
    for ([_][2][]const u8{
        .{ "zig build test-verify -Dverify-files={tests} -Dsanitize-thread -j6 --summary line", " -Dsanitize-thread" },
        .{ "zig build test -Dplatform-without=page_processes -Dstrip-tests -Dlaunch-seed=random -j8 --summary line", " -Dplatform-without=page_processes" },
    }) |c| {
        t.checks = &.{.{ .name = "threads", .command = c[0], .minutes = 9 }};
        // Its job has another name than the one that asks an ordinary build: what that one said is no answer here.
        const ends = [_]jobs_.Fake.End{
            try t.end(arena, "threads", "words", 1, once),
            try t.end(arena, try aloneName(arena, name), "words", 1, failing("tests-html", name, "fail")),
        };
        const notes = (try t.verdict(arena, &ends)).green;
        try testing.expectEqual(1, notes.len);
        try testing.expectEqual(.chance, notes[0].kind);
        try testing.expectEqualStrings("threads@words alone@words", try t.started(arena));
        const asked = t.fake.started.getLast().command;
        if (std.mem.find(u8, asked, try std.fmt.allocPrint(arena, "zig build test-launch -Dspec=html{s} -Dtest-filter=", .{c[1]})) == null) {
            std.debug.print("{s}\n", .{asked});
            return error.OtherBuild;
        }
    }
}

test "the failing tests of one suite are one question, and each has its own answer" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const three = comptime failing("tests-html", "a_test.test.1", "fail") ++ "\n" ++ failing("tests-html", "a_test.test.2", "fail") ++ "\n" ++ failing("tests-html", "a_test.test.3", "fail");
    const alone = try aloneName(arena, "a_test.test.1,a_test.test.2,a_test.test.3");
    const ran = "\ntest_launcher: tests-html: filter x: 3 of 94 tests; seed 0x1, batch 1: PASS 1 SKIP 0 FAIL 2 FLAKY 0; wall 0.0 s";
    // The second one passes alone, and the others begin to fail with the DOM.
    const red = (try t.verdict(arena, &.{
        try t.end(arena, "tests", "words", 1, three),
        try t.end(arena, alone, "words", 1, comptime failing("tests-html", "a_test.test.1", "fail") ++ "\n" ++ failing("tests-html", "a_test.test.3", "fail") ++ ran ++ ran ++ ran),
    })).red;
    try testing.expectEqualStrings("tests@words repeated@words alone@words alone@main alone@layout alone@network", try t.started(arena));
    try testing.expectEqual(1, red.out.len);
    try testing.expectEqual(2, red.out[0].member);
    try testing.expectEqualStrings("a_test.test.1", red.out[0].failure.names[0]);
    try testing.expectEqualStrings("a_test.test.3", red.out[0].failure.names[1]);
    try testing.expectEqual(1, red.notes.len);
    try testing.expectEqual(.chance, red.notes[0].kind);
    try testing.expectEqualStrings("a_test.test.2", red.notes[0].failure.names[0]);
    // A tree between that says nothing plain is no answer either: somebody has to look.
    const unclear = try t.verdict(arena, &.{ try t.end(arena, "tests", "words", 1, three), try t.end(arena, alone, "words", 1, three), try t.end(arena, alone, "layout", 0, "Build Summary: 48/48 steps succeeded") });
    try testing.expect(std.mem.find(u8, unclear.stuck, " says nothing plain at ") != null);
}

test "where several could have done it, the trees between them say who" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    // The layout and the DOM both reach the tests of html.
    const name = "old_test.test.x";
    const alone = try aloneName(arena, name);
    const fails = try t.end(arena, "tests", "words", 1, failing("tests-html", name, "fail"));
    const alone_fails = try t.end(arena, alone, "words", 1, failing("tests-html", name, "fail"));
    const second = (try t.verdict(arena, &.{ fails, alone_fails })).red;
    try testing.expectEqual(2, second.out[0].member);
    try testing.expectEqual(.its_merge, second.out[0].why);
    try testing.expectEqualStrings("tests@words repeated@words alone@words alone@main alone@layout alone@network", try t.started(arena));
    const first = (try t.verdict(arena, &.{ fails, alone_fails, try t.end(arena, alone, "layout", 1, failing("tests-html", name, "fail")) })).red;
    try testing.expectEqual(0, first.out[0].member);

    // An error that names no file of theirs: the check runs again at the trees of all who changed code.
    const lint = try t.end(arena, "tests", "words", 1, "it is wrong\ntest\n+- run exe lint_x failure\nfailed command: x");
    const wrong = "it is wrong\ntest\n+- run exe lint_x failure\nfailed command: x";
    const found = (try t.verdict(arena, &.{ lint, try t.end(arena, "again-tests", "words", 1, wrong), try t.end(arena, "again-tests", "network", 1, wrong) })).red;
    try testing.expectEqual(1, found.out[0].member);
    try testing.expectEqualStrings("tests@words repeated@words again-tests@words again-tests@main again-tests@layout again-tests@network", try t.started(arena));
    try testing.expectEqualStrings("check", t.fake.started.items[2].command);
}

test "a check that failed and named nothing is asked again at the same tree, and what it does not do twice is nobody's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    // The network did not answer once.
    t.behind = false;
    t.settings.programs = &.{ .{ .name = "web", .command = "web {commit} on {base}" }, .{ .name = "web-file", .command = "file {item} {commit} on {base}" } };
    t.checks = &.{.{ .name = "web", .program = "web", .retry_program = "web-file", .minutes = 9 }};
    const nothing = "fatal: a directory is already there";
    const once = try t.end(arena, "web", "words", 1, nothing);
    const by_chance = (try t.verdict(arena, &.{once})).green;
    try testing.expectEqual(1, by_chance.len);
    try testing.expectEqual(.chance, by_chance[0].kind);
    try testing.expectEqualStrings("the check web", by_chance[0].failure.names[0]);
    try testing.expectEqualStrings("web@words whole-web@words", try t.started(arena));
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "web {s} on {s}", .{ t.round.head(), t.round.main }), t.fake.started.items[1].command);
    // Twice: the trees between say who.
    const twice = try t.end(arena, "whole-web", "words", 1, nothing);
    const found = (try t.verdict(arena, &.{ once, twice, try t.end(arena, "whole-web", "layout", 1, nothing) })).red;
    try testing.expectEqual(0, found.out[0].member);
    try testing.expectEqualStrings("web@words whole-web@words whole-web@main whole-web@layout whole-web@network", try t.started(arena));

    // Behind main it would take a landing out of it: for that something has to be named, and somebody looks.
    t.checks = &.{.{ .name = "web", .program = "web", .retry_program = "web-file", .stands = .behind, .minutes = 9 }};
    const unnamed = (try t.verdict(arena, &.{ once, twice })).stuck;
    try testing.expect(std.mem.startsWith(u8, unnamed, "web failed twice and names nothing that failed: "));
    try testing.expectEqualStrings("web@words whole-web@words", try t.started(arena));
    try testing.expect(!t.asked.certain);
    // What has a name beside it is taken first.
    const beside = try t.end(arena, "web", "words", 1, "test\n+- compile exe y debug native 1 errors\nsrc/dom/node.zig:1:1: error: no\nfailed command: y\n\ntest\n+- compile exe x debug native 1 errors\nerror: undefined symbol: _x\nfailed command: x");
    try testing.expectEqual(2, (try t.verdict(arena, &.{ beside, twice })).red.out[0].member);

    // What asks about less than the whole check may not see it: then that says nothing.
    t.checks = &Trial.table;
    t.behind = true;
    const unseen = try t.end(arena, "tests", "words", 1, "Segmentation fault");
    try testing.expectEqual(.chance, (try t.verdict(arena, &.{unseen})).green[0].kind);
    try testing.expectEqualStrings("tests@words repeated@words again-tests@words whole-tests@words", try t.started(arena));
    const network = (try t.verdict(arena, &.{ unseen, try t.end(arena, "whole-tests", "words", 1, "Segmentation fault"), try t.end(arena, "whole-tests", "network", 1, "Segmentation fault") })).red;
    try testing.expectEqual(1, network.out[0].member);
    try testing.expectEqualStrings("tests@words repeated@words again-tests@words whole-tests@words whole-tests@main whole-tests@layout whole-tests@network", try t.started(arena));
}

test "a job that its machine ended is given again, and three such ends are the integrator's to look at" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var t: Trial = try .init(arena, &tmp.sub_path);
    const killed = try t.end(arena, "tests", "words", 137, "Killed");
    const never: jobs_.Fake.End = .{ .name = "tests-2", .exit = 3, .log = "the home is CLOSED\n" };
    try testing.expectEqual(0, (try t.verdict(arena, &.{ killed, never })).green.len);
    try testing.expectEqualStrings("tests@words repeated@words tests-2@words tests-3@words", try t.started(arena));
    const stuck = try t.verdict(arena, &.{ killed, never, .{ .name = "tests-3", .exit = 124, .log = "crane-remote: tree {commit} clean\nWALL LIMIT\n" } });
    try testing.expect(std.mem.startsWith(u8, stuck.stuck, "tests did not run to its end three times"));
    // Each time in a tree of another name: that of the one before may be on the machine that is closed.
    var places: std.ArrayList([]const u8) = .empty;
    for (t.fake.started.items) |j| if (std.mem.startsWith(u8, j.name, "tests")) try places.append(arena, j.place);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "land-tests", "land-tests-2", "land-tests-3" }), places.items);
    // The machines let what stands in front of a landing go first, by the name of its tree.
    for (t.fake.started.items) |j| try testing.expect(std.mem.startsWith(u8, j.place, "land-"));
    const d: Desk = .{ .arena = arena, .io = testing.io, .git = t.world.repository.git, .jobs = t.fake.jobs(), .settings = &t.settings, .checks = t.checks, .behind = true };
    _ = try judgeBy(&d, &t.round, &.{&Trial.table[2]});
    try testing.expectEqualStrings("behind-web", t.fake.started.getLast().place);
    try clean(&d);
    // What another system says is no answer.
    const elsewhere: jobs_.Fake.End = .{ .name = "tests", .log = "crane-remote: host y os macos mirror land-tests job 1\n" ++ jobs_.Fake.passed };
    try testing.expectEqual(0, (try t.verdict(arena, &.{elsewhere})).green.len);
    try testing.expectEqualStrings("tests@words repeated@words tests-2@words", try t.started(arena));
}
