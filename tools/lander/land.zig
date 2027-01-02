//! `lander run`: takes finished changes all day, joins them, has the tree checked and moves
//! main to exactly that commit (GitHub #2179).
//!
//!   lander run [--land] [--once] [--only=<change>,...]
//!   lander wait <branch>
//!   lander status
//!
//! A change is there when `ready/<change>` is, with the file that `lander prove` wrote. A
//! round has at most ten; one is enough to begin. Whoever fails goes back with what
//! failed, and the others are checked again with nothing added.
//!
//! Without `--land` it moves nothing: it goes on as if main had each round, on a ref of its
//! own (`refs/lander/line`), and main's own next landing takes the place of that.
//!
//! What it knows is in the directory `state` of the settings: `round.json`, `back/` with a
//! file for each change that went back, and `journal.jsonl`, a line for everything that it
//! did. It may be ended and started at any time; a second one does not start.
//!
//! `wait` ends when the change has landed (0) or went back (1), and says why.

const std = @import("std");
const behind = @import("behind.zig");
const blame = @import("blame.zig");
const change_times = @import("change_times");
const chance = @import("chance.zig");
const checks_ = @import("checks.zig");
const jobs_ = @import("jobs.zig");
const join = @import("join.zig");
const prove = @import("prove.zig");
const results = @import("results.zig");
const round_ = @import("round.zig");
const settings_ = @import("settings.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Git = change_times.Git;

const most = 10;
const own_line = "refs/lander/line";

/// The round that is under way.
const State = struct {
    number: u32,
    round: round_.Round,
    /// What its members were made of: they are joined again without one that goes back.
    candidates: []const join.Candidate,
    began: i64,
    /// How often its members were joined again.
    again: u32 = 0,
    stuck: ?[]const u8 = null,
    /// Its members that went back while the rest of it is asked about still.
    gone: []const []const u8 = &.{},
    /// The checks of which it is told that they failed.
    told: []const []const u8 = &.{},
};

/// Members of a round that alone reach a test which fails each time. The round began again without them, and the trees of the one
/// that had them say beside it whether it is their doing. Nobody lands them meanwhile.
const Aside = struct { number: u32, round: round_.Round, checks: []const []const u8, changes: []const []const u8 };

/// Of more than so many it is the search's to say who it is first: each of them lands one round later.
const aside_at_most = 2;

/// A line of the journal.
pub const Entry = struct {
    at: i64,
    what: What,
    round: u32 = 0,
    change: []const u8 = "",
    commit: []const u8 = "",
    /// For whoever reads it.
    text: []const u8 = "",

    pub const What = enum {
        began,
        landed,
        would_land,
        back,
        note,
        stuck,
        round_green,
        round_red,
        /// A check behind main passed it.
        passed,
        /// It lands again as a revert.
        takes_out,
        goes_back,
        went_back,
        /// Nothing begins for now.
        held,
        /// A test failed by chance (chance.zig).
        chance,
        /// A test fails for its seed, at the commit that main has too (chance.zig).
        of_main,
        /// The tag of a nightly is made.
        tagged,
        /// A nightly is made of a commit that not every check has passed.
        for_the_night,
        /// What a landing costs by itself (single.zig).
        alone,
        /// It lost something that the measurement which it shared did not show.
        hidden_loss,
        /// A check of the round has failed, and the trees are asked whose it is.
        asks,
    };
};

pub const Lander = struct {
    io: Io,
    git: Git,
    /// The repository of the web tests, where there is one.
    tests: ?Git = null,
    jobs: jobs_.Jobs,
    settings: *const settings_.Settings,
    checks: []const checks_.Check,
    /// Whether it moves main.
    moves_main: bool,
    behind: bool = false,
    /// The changes that it takes, with its own reverts; null: whatever is handed in.
    only: ?[]const []const u8 = null,
    now: i64 = 0,
    /// Which of the checks behind main is looked at next (behind.zig `turn`).
    behind_next: usize = 0,

    pub const Step = enum { again, wait, idle };

    /// One step of its work, whatever comes next.
    pub fn step(self: *Lander, arena: Allocator) !Step {
        // Main is about to go back (behind.zig): what lands now would only have it begin again.
        if (self.moves_main and (try self.fileText(arena, "wayback.json")) != null) return .idle;
        const asks = try self.askAside(arena);
        var state = (try self.read(arena, State, "round.json")) orelse {
            try self.keepWebTests(arena, try self.standsOn(arena));
            const next = try self.begin(arena);
            return if (asks and next == .idle) .wait else next;
        };
        const base = try self.standsOn(arena);
        try self.keepWebTests(arena, state.round.head());
        if (!std.mem.eql(u8, base, state.round.main)) {
            // It has landed, and the end of that was not written.
            if (self.moves_main and std.mem.eql(u8, base, state.round.head())) return self.finish(arena, state);
            // Main has moved by another way: what was checked is not what it would become.
            return self.joinWithout(arena, state, base);
        }
        var d = try self.desk(arena);
        d.of_main = try chance.ofMainBefore(self, arena, state.number, state.round.head());
        var asked: round_.Asked = .{};
        const verdict = try round_.judge(&d, &state.round, &asked);
        try chance.ofMain(self, arena, state.number, state.round.head(), asked.of_main);
        state.gone = try self.tellBack(arena, &state, asked);
        switch (verdict) {
            .wait => {
                state.told = try self.tellFailed(arena, &state, asked.failed);
                return if (try self.setAside(arena, state, asked.sure, base)) .again else .wait;
            },
            .stuck => |why| return self.waitFor(arena, state, why),
            .green => |notes| {
                // Whoever was told that it is out does not land after all.
                if (state.gone.len > 0) return self.joinWithout(arena, state, base);
                try chance.record(self, arena, state.round.head(), notes);
                if (try chance.held(self, arena, state.round.head(), notes)) |why| return self.waitFor(arena, state, why);
                // What does not move now is tried again, and told only once it has.
                if (self.moves_main) try self.moveMain(arena, state.round.main, state.round.head()) else if ((try self.git.run(arena, &.{ "update-ref", own_line, state.round.head() })) == null) return error.LineNotMoved;
                try self.noteDown(arena, state.round.head(), state.number, notes);
                try self.tell(arena, .{ .at = self.now, .what = .round_green, .round = state.number, .commit = state.round.head(), .text = try std.fmt.allocPrint(arena, "{d} changes, {d} minutes{s}", .{ state.round.members.len, @divFloor(self.now - state.began, 60), try self.course(arena, &state) }) });
                return self.finish(arena, state);
            },
            .red => |red| {
                try chance.record(self, arena, state.round.head(), red.notes);
                try self.noteDown(arena, state.round.head(), state.number, red.notes);
                try self.tell(arena, .{ .at = self.now, .what = .round_red, .round = state.number, .commit = state.round.head(), .text = try std.fmt.allocPrint(arena, "{d} of {d} changes went back, {d} minutes{s}", .{ state.gone.len, state.round.members.len, @divFloor(self.now - state.began, 60), try self.course(arena, &state) }) });
                return self.joinWithout(arena, state, base);
            },
        }
    }

    /// Sends back who was found, each once, while the others may be asked about still. Every member that is gone.
    fn tellBack(self: *Lander, arena: Allocator, state: *const State, asked: round_.Asked) ![]const []const u8 {
        var gone: std.ArrayList([]const u8) = .empty;
        try gone.appendSlice(arena, state.gone);
        for (asked.out) |o| {
            const m = state.round.members[o.member];
            if (isAmong(gone.items, m.change)) continue;
            try self.sendBack(arena, state.number, m.change, m.commit, try whyBack(arena, o, asked.unasked));
            try gone.append(arena, m.change);
        }
        if (gone.items.len > state.gone.len) {
            var s = state.*;
            s.gone = gone.items;
            try self.write(arena, "round.json", s);
        }
        return gone.items;
    }

    fn whyBack(arena: Allocator, o: round_.Out, unasked: []const round_.Unasked) ![]const u8 {
        var text: Io.Writer.Allocating = .init(arena);
        try text.writer.print("{s} failed, and {s}: {s}\n", .{ o.check, switch (o.why) {
            .its_file => "it changed that file",
            .its_area => "it alone reaches that",
            .its_merge => "it begins to fail with this change",
        }, o.log });
        try results.write(&text.writer, &.{o.failure});
        var first = true;
        for (unasked) |u| if (u.member == o.member) {
            if (first) try text.writer.writeAll("This failed in the same round, and may be its doing too; nobody was asked:\n");
            first = false;
            const suite = blame.suiteOf(u.failure.step);
            for (u.failure.names) |name| try text.writer.print("  {s}: {s}\n", .{ if (suite.len > 0) suite else u.failure.step, name });
            if (u.failure.names.len == 0) try text.writer.print("  {s}\n", .{u.failure.step});
        };
        return text.written();
    }

    /// Says at once what has failed: until the trees have answered whose it is the round stands still, and on January 1, 2027
    /// nobody knew for ten minutes why. The checks that were told, each once.
    fn tellFailed(self: *Lander, arena: Allocator, state: *const State, failed: []const round_.Failed) ![]const []const u8 {
        var told: std.ArrayList([]const u8) = .empty;
        try told.appendSlice(arena, state.told);
        for (failed) |f| if (!isAmong(told.items, f.check)) {
            try told.append(arena, f.check);
            try self.tell(arena, .{ .at = self.now, .what = .asks, .round = state.number, .commit = state.round.head(), .text = try std.fmt.allocPrint(arena, "{s} failed with {s}{s}: {s}", .{ f.check, f.names[0], if (f.names.len > 1) try std.fmt.allocPrint(arena, " and {d} more", .{f.names.len - 1}) else "", f.log }) });
        };
        if (told.items.len > state.told.len) {
            var s = state.*;
            s.told = told.items;
            try self.write(arena, "round.json", s);
        }
        return told.items;
    }

    /// Begins the round again without the one or two who alone reach what fails for sure. One search at a time. Answers whether it did.
    fn setAside(self: *Lander, arena: Allocator, state: State, sure: []const round_.Sure, main: []const u8) !bool {
        if (sure.len == 0 or (try self.fileText(arena, "aside.json")) != null) return false;
        var changes: std.ArrayList([]const u8) = .empty;
        var checks: std.ArrayList([]const u8) = .empty;
        for (sure) |s| {
            if (s.suspects.len == 0) return false;
            for (s.suspects) |i| if (!isAmong(changes.items, state.round.members[i].change)) try changes.append(arena, state.round.members[i].change);
            if (!isAmong(checks.items, s.check)) try checks.append(arena, s.check);
        }
        if (changes.items.len > aside_at_most) return false;
        const left = try self.withoutThese(arena, &state, try std.mem.concat(arena, []const u8, &.{ changes.items, state.gone }));
        if (left.len == 0) return false;
        try self.write(arena, "aside.json", Aside{ .number = state.number, .round = state.round, .checks = checks.items, .changes = changes.items });
        try self.tell(arena, .{ .at = self.now, .what = .asks, .round = state.number, .commit = state.round.head(), .text = try std.fmt.allocPrint(arena, "{s} alone reach{s} {s}: the others begin again, and the trees say beside them whose it is", .{ try std.mem.join(arena, " and ", changes.items), if (changes.items.len == 1) "es" else "", sure[0].failure.names[0] }) });
        // What is asked about the trees between goes on; the other checks of this one have nobody left who waits for them.
        try self.jobs.end(arena, state.round.head());
        var s = state;
        s.again += 1;
        s.stuck = null;
        s.gone = &.{};
        s.told = &.{};
        _ = try self.joinOn(arena, s, left, main, left.len);
        return true;
    }

    /// Asks on about those who were set aside. Whose it is goes back, the others wait for the next round as anybody does. Answers whether it asks still.
    fn askAside(self: *Lander, arena: Allocator) !bool {
        const a = (try self.read(arena, Aside, "aside.json")) orelse return false;
        var checks: std.ArrayList(*const checks_.Check) = .empty;
        for (self.checks) |*c| if (isAmong(a.checks, c.name)) try checks.append(arena, c);
        const d = try self.desk(arena);
        var asked: round_.Asked = .{};
        switch (try round_.judgeAsking(&d, &a.round, checks.items, &asked)) {
            .wait => return true,
            // By chance, or main's own.
            .green => |notes| {
                try chance.record(self, arena, a.round.head(), notes);
                try self.noteDown(arena, a.round.head(), a.number, notes);
            },
            .stuck => |why| for (a.round.members) |m| if (isAmong(a.changes, m.change)) {
                try self.sendBack(arena, a.number, m.change, m.commit, try std.fmt.allocPrint(arena, "a test fails that no other change of the round reaches, and the trees do not say whether it is this one's doing: {s}\n", .{why}));
            },
            .red => |red| for (red.out) |o| {
                const m = a.round.members[o.member];
                try self.sendBack(arena, a.number, m.change, m.commit, try whyBack(arena, o, asked.unasked));
                // It may be one that nobody suspected, and that is in the round which began without the others.
                if (try self.read(arena, State, "round.json")) |open| for (open.round.members) |in| if (std.mem.eql(u8, in.commit, m.commit) and !isAmong(open.gone, in.change)) {
                    var s = open;
                    s.gone = try std.mem.concat(arena, []const u8, &.{ open.gone, &.{in.change} });
                    try self.write(arena, "round.json", s);
                };
            },
        }
        try self.remove(arena, "aside.json");
        return false;
    }

    /// The candidates of a round but for these members and whoever stands on one of them.
    fn withoutThese(self: *Lander, arena: Allocator, state: *const State, changes: []const []const u8) ![]const join.Candidate {
        var left: std.ArrayList(join.Candidate) = .empty;
        for (state.candidates) |c| {
            const stays = for (state.round.members) |m| {
                if (isAmong(changes, m.change) and (std.mem.eql(u8, m.change, c.change) or try self.git.isAncestor(arena, m.commit, c.commit))) break false;
            } else true;
            if (stays) try left.append(arena, c);
        }
        return left.items;
    }

    /// Joins the round again without who went back.
    fn joinWithout(self: *Lander, arena: Allocator, state: State, main: []const u8) !Step {
        // Whoever stands on one that goes back is told so when the next round begins.
        const left = try self.withoutThese(arena, &state, state.gone);
        if (left.len > 0) return self.joinAgain(arena, state, left, main);
        try self.endTrees(arena, &state);
        try self.webTestsAt(arena, main);
        try self.remove(arena, "round.json");
        return .again;
    }

    /// Puts the checkout of the web tests at the commit that `rev` names of them. Whatever runs elsewhere takes Crane's
    /// own ones from there: on December 29, 2026 a landing's first runs had not the twelve files that it brought.
    fn webTestsAt(self: *Lander, arena: Allocator, rev: []const u8) !void {
        const tests = self.tests orelse return;
        const commit = (try self.git.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}:tests/wpt", .{rev}) })) orelse return;
        const now = try tests.commit(arena, "HEAD");
        if (now != null and std.mem.eql(u8, now.?, commit)) return;
        // git goes over nobody's work there. Whoever asks again, asks for this too.
        if ((try tests.run(arena, &.{ "checkout", "-q", commit })) == null) return error.WebTestsNotCheckedOut;
    }

    /// The same at each step, for somebody else may have moved them: on January 1, 2027 each comparison of an older commit
    /// left them there for as long as it ran, and every job of a round began with that commit's. It is told, so that whoever
    /// does it is found; and where his work is in the way, that is told once, and the round goes on.
    fn keepWebTests(self: *Lander, arena: Allocator, rev: []const u8) !void {
        const tests = self.tests orelse return;
        const commit = (try self.git.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}:tests/wpt", .{rev}) })) orelse return;
        const now = (try tests.commit(arena, "HEAD")) orelse return;
        if (!std.mem.eql(u8, now, commit)) self.webTestsAt(arena, rev) catch |err| switch (err) {
            error.WebTestsNotCheckedOut => {
                if (try self.read(arena, []const u8, "web-tests.json")) |last| if (std.mem.eql(u8, last, now)) return;
                try self.write(arena, "web-tests.json", now);
                return self.tell(arena, .{ .at = self.now, .what = .note, .text = try std.fmt.allocPrint(arena, "the web tests stand at {s} and cannot go to {s}: somebody's work is in the way", .{ now[0..9], commit[0..9] }) });
            },
            else => return err,
        };
        if ((try self.fileText(arena, "web-tests.json")) != null) try self.remove(arena, "web-tests.json");
        if (!std.mem.eql(u8, now, commit)) try self.tell(arena, .{ .at = self.now, .what = .note, .text = try std.fmt.allocPrint(arena, "the web tests stood at {s}, and are at {s} again", .{ now[0..9], commit[0..9] }) });
    }

    /// The integrator has to look, and is told so once.
    fn waitFor(self: *Lander, arena: Allocator, state: State, why: []const u8) !Step {
        if (state.stuck == null or !std.mem.eql(u8, state.stuck.?, why)) {
            var s = state;
            s.stuck = why;
            try self.write(arena, "round.json", s);
            try self.tell(arena, .{ .at = self.now, .what = .stuck, .round = state.number, .text = why });
        }
        return .idle;
    }

    /// Where the time of a round went, for each check in front: "; tests: 116 (waited 2, 90 on
    /// linux-2 at -j1, it was ended; ...)", in minutes, the first number from the round's begin.
    fn course(self: *Lander, arena: Allocator, state: *const State) ![]const u8 {
        const One = struct {
            minutes: i64,
            text: []const u8,
            fn longer(_: void, a: @This(), b: @This()) bool {
                return a.minutes > b.minutes;
            }
        };
        var all: std.ArrayList(One) = .empty;
        for (self.checks) |c| if (c.stands == .front or !self.behind) {
            var text: std.ArrayList(u8) = .empty;
            var last: i64 = 0;
            for (1..4) |try_| {
                const ask: jobs_.Ask = .{ .name = if (try_ == 1) c.name else try std.fmt.allocPrint(arena, "{s}-{d}", .{ c.name, try_ }), .commit = state.round.head(), .checkout = "", .place = "", .command = "" };
                const exit = switch (try self.jobs.state(arena, ask)) {
                    .ended => |exit| exit,
                    else => break,
                };
                const of = results.courseOf(try self.jobs.log(arena, ask)) orelse continue;
                last = of.ended orelse continue;
                try text.print(arena, "{s}waited {d}, {d} on {s}", .{ if (text.items.len > 0) "; " else "", (of.waited + 30) / 60, @divFloor(last - of.began, 60), of.host });
                if (of.at_once) |n| try text.print(arena, " at -j{d}", .{n});
                if (exit >= 124) try text.appendSlice(arena, ", it was ended");
            }
            if (text.items.len > 0) try all.append(arena, .{ .minutes = @divFloor(last - state.began, 60), .text = try std.fmt.allocPrint(arena, "; {s}: {d} ({s})", .{ c.name, @divFloor(last - state.began, 60), text.items }) });
        };
        std.mem.sort(One, all.items, {}, One.longer);
        var out: std.ArrayList(u8) = .empty;
        for (all.items) |one| try out.appendSlice(arena, one.text);
        return out.items;
    }

    pub fn desk(self: *Lander, arena: Allocator) !round_.Desk {
        var known: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, (try self.fileText(arena, "known.txt")) orelse "", '\n');
        // "<test>\t#<issue>": without an issue it is not known.
        while (lines.next()) |l| if (std.mem.cutScalar(u8, l, '\t')) |cut| if (std.mem.startsWith(u8, cut[1], "#")) try known.append(arena, cut[0]);
        return .{ .arena = arena, .io = self.io, .git = self.git, .jobs = self.jobs, .settings = self.settings, .checks = self.checks, .known = known.items, .behind = self.behind };
    }

    /// What the next round stands on: main, or what main would be.
    pub fn standsOn(self: *Lander, arena: Allocator) ![]const u8 {
        const main = (try self.git.commit(arena, self.settings.main)) orelse return error.NoMain;
        if (self.moves_main) return main;
        const line = (try self.git.commit(arena, own_line)) orelse return main;
        return if (try self.git.isAncestor(arena, main, line)) line else main;
    }

    // A round begins.

    /// Whether the integrator lets something new begin now.
    pub fn mayBegin(self: *Lander, arena: Allocator) !bool {
        return self.mayDo(arena, &.{});
    }

    /// Whether a landing may be measured by itself now, behind the nightly (single.zig): the same program, with the word "single".
    pub fn mayMeasure(self: *Lander, arena: Allocator) !bool {
        return self.mayDo(arena, &.{"single"});
    }

    fn mayDo(self: *Lander, arena: Allocator, words: []const []const u8) !bool {
        if (self.settings.may_begin.len == 0) return true;
        const r = try std.process.run(arena, self.io, .{ .argv = try std.mem.concat(arena, []const u8, &.{ self.settings.may_begin, words }) });
        const why = std.mem.trim(u8, r.stdout, " \n");
        const last = try self.fileText(arena, "held.txt");
        if (r.term.success()) {
            if (last != null) try self.remove(arena, "held.txt");
            return true;
        }
        // Said once, not each time that it is asked.
        if (last == null or !std.mem.eql(u8, last.?, why)) {
            try Io.Dir.cwd().createDirPath(self.io, self.settings.state);
            try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = try std.fs.path.join(arena, &.{ self.settings.state, "held.txt" }), .data = why });
            try self.tell(arena, .{ .at = self.now, .what = .held, .text = why });
        }
        return false;
    }

    fn begin(self: *Lander, arena: Allocator) !Step {
        const candidates = try self.waiting(arena, true);
        // What rides with others is no reason to begin.
        const wanted = for (candidates) |c| {
            if (!c.rides) break true;
        } else false;
        if (!wanted or !try self.mayBegin(arena)) return .idle;
        const last = try self.read(arena, struct { number: u32 }, "last.json");
        const state: State = .{ .number = if (last) |l| l.number + 1 else 1, .round = .{ .main = "", .members = &.{} }, .candidates = &.{}, .began = self.now };
        return self.joinOn(arena, state, candidates, try self.standsOn(arena), most);
    }

    /// The trees of a round will never be main, and what is asked about them has the machines.
    fn endTrees(self: *Lander, arena: Allocator, state: *const State) !void {
        for (state.round.members) |m| try self.jobs.end(arena, m.merge);
        const d = try self.desk(arena);
        try round_.clean(&d);
    }

    fn joinAgain(self: *Lander, arena: Allocator, state: State, candidates: []const join.Candidate, main: []const u8) !Step {
        try self.endTrees(arena, &state);
        var s = state;
        s.again += 1;
        s.stuck = null;
        s.gone = &.{};
        s.told = &.{};
        return self.joinOn(arena, s, candidates, main, candidates.len);
    }

    /// A checkout of the lander's own, at `rev`.
    pub fn checkoutAt(self: *Lander, arena: Allocator, name: []const u8, rev: []const u8) !Git {
        const checkout: Git = .{ .io = self.io, .dir = try std.fs.path.join(arena, &.{ self.settings.checkouts, name }) };
        if ((try checkout.run(arena, &.{ "checkout", "-q", "--force", "--detach", rev })) != null) return checkout;
        try Io.Dir.cwd().createDirPath(self.io, self.settings.checkouts);
        if ((try self.git.run(arena, &.{ "worktree", "add", "-q", "--force", "--detach", checkout.dir, rev })) == null) return error.NoCheckout;
        return checkout;
    }

    /// Hands in a change of the lander's own.
    pub fn handIn(self: *Lander, arena: Allocator, name: []const u8, commit: []const u8, message: []const u8, takes_out: bool) !void {
        const path = try std.fmt.allocPrint(arena, "{s}/messages/{s}.txt", .{ self.settings.state, name });
        try Io.Dir.cwd().createDirPath(self.io, std.fs.path.dirname(path).?);
        try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = message });
        try prove.writePaper(arena, self.io, self.git, self.settings, .{ .change = name, .branch = name, .commit = commit, .message = path, .at = self.now, .no_red = "the lander's own", .takes_out = takes_out });
    }

    /// The integrator's program after something: `{commit}`, and `{issues}` as a word each.
    pub fn runAfter(self: *Lander, arena: Allocator, program: []const []const u8, commit: []const u8, issues: []const []const u8) !void {
        const argv = try settings_.spread(arena, try settings_.fill(arena, program, &.{.{ "{commit}", commit }}), "{issues}", issues);
        // What it is about has happened, whatever becomes of this.
        const r = try std.process.run(arena, self.io, .{ .argv = argv });
        if (!r.term.success()) try self.tell(arena, .{ .at = self.now, .what = .stuck, .commit = commit, .text = try std.fmt.allocPrint(arena, "{s}: {s}{s}", .{ program[0], r.stdout, r.stderr }) });
    }

    fn joinOn(self: *Lander, arena: Allocator, state: State, candidates: []const join.Candidate, main: []const u8, at_most: usize) !Step {
        const checkout = try self.checkoutAt(arena, "round", main);
        const joined = try join.join(arena, checkout, self.tests, main, try join.order(arena, self.git, main, candidates), at_most);
        for (joined.back) |b| switch (b.why) {
            .nothing_new => {},
            .conflict => {
                // With another change of this round alone it waits for the next one, and meets it as a part of main.
                if ((try self.git.run(arena, &.{ "merge-tree", "--write-tree", "--no-messages", main, b.commit })) != null) continue;
                try self.sendBack(arena, state.number, b.change, b.commit, try std.fmt.allocPrint(arena, "it does not merge with main {s}; both changed {s}\n{s}", .{ main[0..9], try std.mem.join(arena, ", ", b.files), try self.additions(arena, main, b) }));
            },
        };
        if (joined.members.len == 0) {
            try self.remove(arena, "round.json");
            return .idle;
        }
        var taken: std.ArrayList(join.Candidate) = .empty;
        for (joined.members) |m| for (candidates) |c| if (std.mem.eql(u8, c.change, m.change)) try taken.append(arena, c);
        var s = state;
        s.round = .{ .main = main, .members = joined.members };
        s.candidates = taken.items;
        try self.webTestsAt(arena, s.round.head());
        try self.write(arena, "round.json", s);
        try self.write(arena, "last.json", .{ .number = s.number });
        var names: std.ArrayList([]const u8) = .empty;
        for (joined.members) |m| try names.append(arena, m.change);
        try self.tell(arena, .{ .at = self.now, .what = .began, .round = s.number, .commit = s.round.head(), .text = try std.fmt.allocPrint(arena, "on {s}: {s}", .{ main[0..9], try std.mem.join(arena, " ", names.items) }) });
        return .again;
    }

    /// The files of a conflict in which neither side took a line away, in a sentence for the lane, or nothing.
    fn additions(self: *Lander, arena: Allocator, main: []const u8, b: join.Back) ![]const u8 {
        const base = (try self.git.run(arena, &.{ "merge-base", main, b.commit })) orelse return "";
        var names: std.ArrayList([]const u8) = .empty;
        next: for (b.files) |file| {
            for ([_][]const u8{ main, b.commit }) |side| {
                // "<added>\t<taken away>\t<file>"
                var counts = std.mem.splitScalar(u8, (try self.git.run(arena, &.{ "diff", "--numstat", "--no-renames", base, side, "--", file })) orelse continue :next, '\t');
                _ = counts.next();
                if (!std.mem.eql(u8, counts.next() orelse continue :next, "0")) continue :next;
            }
            try names.append(arena, file);
        }
        if (names.items.len == 0) return "";
        return std.fmt.allocPrint(arena, "In {s} both sides only add lines at one place: merge main, and keep the lines of both.\n", .{try std.mem.join(arena, ", ", names.items)});
    }

    /// "<commit> <branch>" for each change that is handed in and not in `main`. One question to
    /// git for all of them: in a large repository each takes a second.
    fn handedIn(self: *Lander, arena: Allocator, main: []const u8) ![]const []const u8 {
        return join.lines(arena, self.git, &.{ "for-each-ref", "--format=%(objectname) %(refname:short)", try std.fmt.allocPrint(arena, "--no-merged={s}", .{main}), "refs/heads/ready/" });
    }

    /// The changes that are handed in and were neither landed nor sent back. What is not as it must
    /// be goes back here, but not for whoever only asks how things stand.
    fn waiting(self: *Lander, arena: Allocator, sends_back: bool) ![]const join.Candidate {
        const main = try self.standsOn(arena);
        var out: std.ArrayList(join.Candidate) = .empty;
        var found: std.ArrayList(u8) = .empty;
        // What each of them stands on that main does not have.
        var bases: std.ArrayList(?[]const u8) = .empty;
        const urgent = (try self.fileText(arena, "urgent.txt")) orelse "";
        const back = try self.wentBack(arena);
        const aside = try self.read(arena, Aside, "aside.json");
        // What it found right at an earlier look: a commit and its failing test do not change.
        const fine = (try self.fileText(arena, "fine.txt")) orelse "";
        for (try self.handedIn(arena, main)) |line| {
            const commit, const branch = std.mem.cutScalar(u8, line, ' ') orelse continue;
            const change = change_times.changeName(branch);
            // Whoever is asked about still, and what stands on him; but not what his lane made of it since.
            if (aside) |a| if (for (a.round.members) |m| {
                if (!isAmong(a.changes, m.change)) continue;
                if (std.mem.eql(u8, m.commit, commit) or (!std.mem.eql(u8, m.change, change) and try self.git.isAncestor(arena, m.commit, commit))) break true;
            } else false) continue;
            const below = for (back) |b| {
                if (std.mem.eql(u8, b.commit, commit)) break b;
                if (try self.git.isAncestor(arena, b.commit, commit)) break b;
            } else null;
            if (below) |b| {
                if (sends_back and !std.mem.eql(u8, b.commit, commit)) try self.sendBack(arena, 0, change, commit, try std.fmt.allocPrint(arena, "it stands on {s}, which went back: hand it in again on what comes of that\n", .{b.change}));
                continue;
            }
            // One that somebody made by hand has no paper: it is not the lander's.
            const paper_text = Io.Dir.cwd().readFileAlloc(self.io, try std.fmt.allocPrint(arena, "{s}/{s}.json", .{ self.settings.ready, change }), arena, .limited(1 << 20)) catch continue;
            const paper = std.json.parseFromSliceLeaky(prove.Paper, arena, paper_text, .{ .ignore_unknown_fields = true }) catch continue;
            // The branch comes after its paper: it has moved since.
            if (!std.mem.eql(u8, paper.commit, commit)) continue;
            if (self.only) |only| if (!paper.takes_out and !isAmong(only, change)) continue;
            const checked = try std.process.run(arena, self.io, .{ .argv = try settings_.fill(arena, self.settings.message_check, &.{.{ "{file}", paper.message }}) });
            if (!checked.term.success()) {
                if (sends_back) try self.sendBack(arena, 0, change, commit, try std.fmt.allocPrint(arena, "its message is not ready:\n{s}{s}", .{ checked.stdout, checked.stderr }));
                continue;
            }
            const message = try Io.Dir.cwd().readFileAlloc(self.io, paper.message, arena, .limited(1 << 20));
            if (!prove.isMessageOf(paper.branch, message)) {
                if (sends_back) try self.sendBack(arena, 0, change, commit, try std.fmt.allocPrint(arena, "its message is another change's: it begins with \"{s}\", and the branch is {s}: {s}\n", .{ message[0 .. std.mem.findScalar(u8, message, '\n') orelse message.len], paper.branch, paper.message }));
                continue;
            }
            if (!hasLine(fine, commit)) {
                if (try self.redProblem(arena, paper)) |why| {
                    if (sends_back) try self.sendBack(arena, 0, change, commit, why);
                    continue;
                }
                if (try self.webTestsProblem(arena, main, commit)) |why| {
                    if (sends_back) try self.sendBack(arena, 0, change, commit, why);
                    continue;
                }
                try found.appendSlice(arena, commit);
                try found.append(arena, '\n');
            }
            try bases.append(arena, if (paper.base) |b| if (try self.git.isAncestor(arena, b, main)) null else b else null);
            try out.append(arena, .{
                .change = change,
                .branch = paper.branch,
                .commit = commit,
                .message = message,
                .handed_in = paper.at,
                .rides = paper.rides,
                .web = paper.web,
                .rank = if (paper.takes_out) .takes_out else if (hasLine(urgent, change)) .urgent else .ordinary,
            });
        }
        if (found.items.len > 0) {
            try Io.Dir.cwd().createDirPath(self.io, self.settings.state);
            try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = try std.fs.path.join(arena, &.{ self.settings.state, "fine.txt" }), .data = try std.mem.concat(arena, u8, &.{ fine[fine.len -| 40_000..], found.items }) });
        }
        // It waits for that, or lands behind the changes that bring it: a commit that only
        // joined them is nothing that main lacks.
        var kept: std.ArrayList(join.Candidate) = .empty;
        for (out.items, bases.items) |c, base| {
            if (base) |b| {
                var argv: std.ArrayList([]const u8) = .empty;
                try argv.appendSlice(arena, &.{ "rev-list", "--no-merges", "-n", "1", b, try std.fmt.allocPrint(arena, "^{s}", .{main}) });
                for (out.items) |other| if (!std.mem.eql(u8, other.commit, c.commit)) try argv.append(arena, try std.fmt.allocPrint(arena, "^{s}", .{other.commit}));
                const lacking = (try self.git.run(arena, argv.items)) orelse continue;
                if (lacking.len > 0) continue;
            }
            try kept.append(arena, c);
        }
        return kept.items;
    }

    /// What is wrong with the failing test that a change names: its log has to say that the
    /// tests failed at a commit before the change's last one.
    fn redProblem(self: *Lander, arena: Allocator, paper: prove.Paper) !?[]const u8 {
        const red = paper.red orelse return null;
        const log = Io.Dir.cwd().readFileAlloc(self.io, red.log, arena, .unlimited) catch return try std.fmt.allocPrint(arena, "the log of its failing test is not there: {s}\n", .{red.log});
        const job = results.parseJob(log) catch return try std.fmt.allocPrint(arena, "the log of its failing test has no end: {s}\n", .{red.log});
        if (!job.clean or !std.mem.eql(u8, job.commit, red.commit) or std.mem.eql(u8, red.commit, paper.commit) or !try self.git.isAncestor(arena, red.commit, paper.commit))
            return try std.fmt.allocPrint(arena, "its failing test ran at {s}, which is no commit before the repair: {s}\n", .{ job.commit[0..9], red.log });
        const failures = try results.failures(arena, log, job.exit);
        for (red.tests) |name| {
            const failed = for (failures) |f| {
                if (for (f.names) |n| {
                    if (std.mem.eql(u8, n, name)) break true;
                } else false) break true;
            } else false;
            if (!failed) return try std.fmt.allocPrint(arena, "{s} did not fail there: {s}\n", .{ name, red.log });
        }
        return if (red.tests.len == 0) try std.fmt.allocPrint(arena, "it names no failing test: {s}\n", .{red.log}) else null;
    }

    /// Whether the commit of the web tests that a change names is there for whoever checks it, and for main. A change
    /// that somebody made in a clone of his own may name one that he never pushed.
    fn webTestsProblem(self: *Lander, arena: Allocator, main: []const u8, commit: []const u8) !?[]const u8 {
        const tests = self.tests orelse return null;
        const its = (try self.git.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}:tests/wpt", .{commit}) })) orelse return null;
        if (try self.git.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}:tests/wpt", .{main}) })) |mains| if (std.mem.eql(u8, mains, its)) return null;
        for (0..2) |i| {
            if (try tests.run(arena, &.{ "cat-file", "-e", try std.fmt.allocPrint(arena, "{s}^{{commit}}", .{its}) }) != null) return null;
            if (i == 0) _ = try tests.run(arena, &.{ "fetch", "-q", self.settings.tests_remote, its });
        }
        return try std.fmt.allocPrint(arena, "it moves tests/wpt to {s}, and neither the fork of the web tests nor the main checkout has that commit: push it to the fork, and hand in again\n", .{its});
    }

    /// Whether this commit of main is a landing of its own, and not somebody's by hand.
    pub fn hasLanded(self: *Lander, arena: Allocator, merge: []const u8) !bool {
        for (try self.journal(arena)) |e| if (e.what == .landed and std.mem.eql(u8, e.text, merge)) return true;
        return false;
    }

    // A round ends.

    /// Moves main from one commit to a later one, in the checkout that has it, and pushes it.
    /// What of it was done before is not done twice.
    pub fn moveMain(self: *Lander, arena: Allocator, from: []const u8, head: []const u8) !void {
        const s = self.settings;
        const here: Git = .{ .io = self.io, .dir = s.main_checkout };
        const branch = try here.run(arena, &.{ "branch", "--show-current" });
        if (branch == null or !std.mem.eql(u8, branch.?, s.main)) return error.MainIsNotCheckedOut;
        const remote = (try here.run(arena, &.{ "ls-remote", s.remote, try std.fmt.allocPrint(arena, "refs/heads/{s}", .{s.main}) })) orelse return error.RemoteNotReached;
        const there = remote[0..@min(40, remote.len)];
        if (!std.mem.eql(u8, there, from) and !std.mem.eql(u8, there, head)) return error.RemoteHasMoved;
        // What main names of the web tests has to be there before main names it.
        const before = try here.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}:tests/wpt", .{from}) });
        const after = try here.run(arena, &.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(arena, "{s}:tests/wpt", .{head}) });
        if (after) |commit| if (before == null or !std.mem.eql(u8, before.?, commit)) if (self.tests) |tests| {
            if ((try tests.run(arena, &.{ "push", "-q", s.tests_remote, try std.fmt.allocPrint(arena, "{s}:refs/heads/{s}", .{ commit, s.tests_branch }) })) == null) {
                // git does not take a branch back to a commit that is behind its tip, and need not: on January 1, 2027
                // a green round stood still since a lane had pushed the web tests of its next change too.
                if ((try tests.run(arena, &.{ "fetch", "-q", s.tests_remote, try std.fmt.allocPrint(arena, "refs/heads/{s}", .{s.tests_branch}) })) == null) return error.WebTestsNotPushed;
                if (!try tests.isAncestor(arena, commit, "FETCH_HEAD")) return error.WebTestsNotPushed;
            }
        };
        // Somebody may work there. git goes on over that, but for a file that the landing changes too.
        if ((try here.run(arena, &.{ "merge", "-q", "--ff-only", head })) == null) return error.MainNotMoved;
        if ((try here.run(arena, &.{ "push", "-q", s.remote, try std.fmt.allocPrint(arena, "{s}:refs/heads/{s}", .{ head, s.main }) })) == null) return error.MainNotPushed;
        if (after) |commit| if (self.tests) |tests| if (before == null or !std.mem.eql(u8, before.?, commit)) {
            _ = try tests.run(arena, &.{ "checkout", "-q", commit });
        };
    }

    /// Makes the tags that a nightly may not make itself (GitHub #2207): only those of a night,
    /// at a commit that main has, and none that is there already. Asked for now and then.
    pub fn makeNightTags(self: *Lander, arena: Allocator) !void {
        const s = self.settings;
        if (s.night_tags.len == 0 or !self.moves_main) return;
        const Asked = struct { at: i64 };
        if (try self.read(arena, Asked, "night-tags.json")) |a| if (self.now - a.at < 5 * std.time.s_per_min) return;
        try self.write(arena, "night-tags.json", Asked{ .at = self.now });
        const r = try std.process.run(arena, self.io, .{ .argv = s.night_tags });
        if (!r.term.success()) return;
        var lines = std.mem.tokenizeAny(u8, r.stdout, "\r\n");
        while (lines.next()) |line| {
            const tag, const commit = std.mem.cutScalar(u8, line, ' ') orelse continue;
            if (!isOfANight(tag) or commit.len != 40 or !try self.git.isAncestor(arena, commit, s.main)) continue;
            const ref = try std.fmt.allocPrint(arena, "refs/tags/{s}", .{tag});
            const there = (try self.git.run(arena, &.{ "ls-remote", s.remote, ref })) orelse return error.RemoteNotReached;
            if (there.len > 0) continue;
            if ((try self.git.run(arena, &.{ "push", "-q", s.remote, try std.fmt.allocPrint(arena, "{s}:{s}", .{ commit, ref }) })) == null) return error.TagNotPushed;
            try self.tell(arena, .{ .at = self.now, .what = .tagged, .commit = commit, .text = tag });
        }
    }

    /// Everything that follows the landing; what of it was done before is not done twice.
    fn finish(self: *Lander, arena: Allocator, state: State) !Step {
        const s = self.settings;
        if (self.moves_main) {
            const log = try change_times.parse(arena, Io.Dir.cwd().readFileAlloc(self.io, s.events, arena, .unlimited) catch |err| switch (err) {
                error.FileNotFound => "",
                else => return err,
            });
            _ = try change_times.append(arena, self.io, s.events, try change_times.landings(arena, self.git, log.records, s.main, &.{}, self.now - 3 * std.time.s_per_day));
        }
        for (state.round.members) |m| {
            try self.tell(arena, .{ .at = self.now, .what = if (self.moves_main) .landed else .would_land, .round = state.number, .change = m.change, .commit = m.commit, .text = m.merge });
            for (state.candidates) |c| if (c.web.len > 0 and std.mem.eql(u8, c.change, m.change)) {
                try self.tell(arena, .{ .at = self.now, .what = .note, .round = state.number, .change = m.change, .commit = m.commit, .text = try std.fmt.allocPrint(arena, "its web tests beside main: {s}", .{c.web}) });
            };
            if (!self.moves_main) continue;
            const ref = try std.fmt.allocPrint(arena, "refs/heads/ready/{s}", .{m.change});
            // Another hand-in may have come meanwhile.
            if ((try self.git.run(arena, &.{ "update-ref", "-d", ref, m.commit })) != null) {
                Io.Dir.cwd().deleteFile(self.io, try std.fmt.allocPrint(arena, "{s}/{s}.json", .{ s.ready, m.change })) catch {};
            }
        }
        const d = try self.desk(arena);
        try round_.clean(&d);
        try self.remove(arena, "round.json");
        if (self.moves_main and s.after_landing.len > 0) {
            var issues: std.ArrayList([]const u8) = .empty;
            for (state.candidates) |c| try fixed(arena, &issues, c.message);
            try self.runAfter(arena, s.after_landing, state.round.head(), issues.items);
        }
        if (self.moves_main) for (state.round.members) |m| try behind.reopen(self, arena, m);
        return .again;
    }

    pub fn noteDown(self: *Lander, arena: Allocator, commit: []const u8, number: u32, notes: []const round_.Note) !void {
        try chance.ofMain(self, arena, number, commit, notes);
        // The others are told with their issues (chance.zig).
        for (notes) |n| if (n.kind == .known) try self.tell(arena, .{ .at = self.now, .what = .note, .round = number, .commit = commit, .text = try std.fmt.allocPrint(arena, "{s}: {s}: {s}: {s}", .{ n.check, if (n.failure.names.len > 0) n.failure.names[0] else n.failure.step, "it ends its process or leaks now and then, and has an issue", n.log }) });
    }

    // Who went back.

    fn backPath(self: *Lander, arena: Allocator, change: []const u8) ![]const u8 {
        const name = try arena.dupe(u8, change);
        std.mem.replaceScalar(u8, name, '/', '-');
        return std.fmt.allocPrint(arena, "{s}/back/{s}.txt", .{ self.settings.state, name });
    }

    /// The first line is the commit and the change: another commit of the same change is another matter.
    pub fn sendBack(self: *Lander, arena: Allocator, number: u32, change: []const u8, commit: []const u8, why: []const u8) !void {
        const path = try self.backPath(arena, change);
        try Io.Dir.cwd().createDirPath(self.io, std.fs.path.dirname(path).?);
        try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = try std.fmt.allocPrint(arena, "{s} {s}\n{s}", .{ commit, change, why }) });
        try self.tell(arena, .{ .at = self.now, .what = .back, .round = number, .change = change, .commit = commit, .text = path });
    }

    const WentBack = struct { change: []const u8, commit: []const u8 };

    /// Every commit that went back and was not handed in anew.
    fn wentBack(self: *Lander, arena: Allocator) ![]const WentBack {
        var out: std.ArrayList(WentBack) = .empty;
        var dir = Io.Dir.cwd().openDir(self.io, try std.fs.path.join(arena, &.{ self.settings.state, "back" }), .{ .iterate = true }) catch return out.items;
        defer dir.close(self.io);
        var each = dir.iterate();
        while (try each.next(self.io)) |e| {
            const said = try dir.readFileAlloc(self.io, e.name, arena, .limited(1 << 20));
            const first = said[0 .. std.mem.findScalar(u8, said, '\n') orelse continue];
            const commit, const change = std.mem.cutScalar(u8, first, ' ') orelse continue;
            const now_there = try self.git.commit(arena, try std.fmt.allocPrint(arena, "refs/heads/ready/{s}", .{change}));
            if (now_there != null and std.mem.eql(u8, now_there.?, commit)) try out.append(arena, .{ .change = change, .commit = commit });
        }
        return out.items;
    }

    pub const Fate = union(enum) { open, landed, back: []const u8 };

    /// What became of a change that was handed in, whoever landed it.
    pub fn fateOf(self: *Lander, arena: Allocator, change: []const u8, commit: []const u8) !Fate {
        if (try self.git.isAncestor(arena, commit, self.settings.main)) return .landed;
        for (try self.wentBack(arena)) |b| if (std.mem.eql(u8, b.change, change) and std.mem.eql(u8, b.commit, commit)) {
            const said = (try self.fileText(arena, try std.fs.path.join(arena, &.{ "back", std.fs.path.basename(try self.backPath(arena, change)) }))) orelse continue;
            return .{ .back = said[(std.mem.findScalar(u8, said, '\n') orelse 0) + 1 ..] };
        };
        return .open;
    }

    pub fn writeStatus(self: *Lander, arena: Allocator, w: *Io.Writer) !void {
        var buf: [32]u8 = undefined;
        if (try self.read(arena, State, "round.json")) |s| {
            try w.print("round {d}, since {s}, on {s}, joined again {d} times:", .{ s.number, change_times.common.easternTime(&buf, s.began, false), s.round.main[0..9], s.again });
            for (s.round.members) |m| try w.print(" {s}", .{m.change});
            try w.writeByte('\n');
            if (s.stuck) |why| try w.print("  it needs you: {s}\n", .{why});
        } else try w.writeAll("no round\n");
        if (try self.read(arena, Aside, "aside.json")) |a| try w.print("asked about beside it, since round {d}: {s}\n", .{ a.number, try std.mem.join(arena, " ", a.changes) });
        const under_way = try self.read(arena, State, "round.json");
        for (try self.waiting(arena, false)) |c| {
            if (under_way) |s| if (for (s.round.members) |m| {
                if (std.mem.eql(u8, m.commit, c.commit)) break true;
            } else false) continue;
            try w.print("waits: {s} {s} since {s}{s}\n", .{ c.change, c.commit[0..9], change_times.common.easternTime(&buf, c.handed_in, true), switch (c.rank) {
                .takes_out => ", first",
                .urgent => ", urgent",
                .ordinary => "",
            } });
        }
        for (try self.wentBack(arena)) |b| try w.print("went back: {s} {s}: {s}\n", .{ b.change, b.commit[0..9], try self.backPath(arena, b.change) });
        const all = try self.journal(arena);
        for (all[all.len - @min(all.len, 12) ..]) |e| try writeEntry(w, e);
    }

    // Its files.

    pub fn fileText(self: *Lander, arena: Allocator, name: []const u8) !?[]const u8 {
        return Io.Dir.cwd().readFileAlloc(self.io, try std.fs.path.join(arena, &.{ self.settings.state, name }), arena, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => err,
        };
    }

    pub fn read(self: *Lander, arena: Allocator, T: type, name: []const u8) !?T {
        return try std.json.parseFromSliceLeaky(T, arena, (try self.fileText(arena, name)) orelse return null, .{ .ignore_unknown_fields = true });
    }

    /// Written beside its place and moved there: it is whole or the one before it.
    pub fn write(self: *Lander, arena: Allocator, name: []const u8, value: anytype) !void {
        const path = try std.fs.path.join(arena, &.{ self.settings.state, name });
        const beside = try std.mem.concat(arena, u8, &.{ path, ".new" });
        try Io.Dir.cwd().createDirPath(self.io, std.fs.path.dirname(path).?);
        try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = beside, .data = try std.json.Stringify.valueAlloc(arena, value, .{ .whitespace = .indent_1 }) });
        try Io.Dir.rename(.cwd(), beside, .cwd(), path, self.io);
    }

    pub fn remove(self: *Lander, arena: Allocator, name: []const u8) !void {
        Io.Dir.cwd().deleteFile(self.io, try std.fs.path.join(arena, &.{ self.settings.state, name })) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    pub fn tell(self: *Lander, arena: Allocator, entry: Entry) !void {
        try Io.Dir.cwd().createDirPath(self.io, self.settings.state);
        const file = try Io.Dir.cwd().createFile(self.io, try std.fs.path.join(arena, &.{ self.settings.state, "journal.jsonl" }), .{ .read = true, .truncate = false, .lock = .exclusive });
        defer file.close(self.io);
        const line = try std.json.Stringify.valueAlloc(arena, entry, .{});
        try file.writePositionalAll(self.io, try std.mem.concat(arena, u8, &.{ line, "\n" }), try file.length(self.io));
    }

    pub fn journal(self: *Lander, arena: Allocator) ![]const Entry {
        var out: std.ArrayList(Entry) = .empty;
        var lines = std.mem.tokenizeScalar(u8, (try self.fileText(arena, "journal.jsonl")) orelse "", '\n');
        while (lines.next()) |l| try out.append(arena, std.json.parseFromSliceLeaky(Entry, arena, l, .{ .ignore_unknown_fields = true }) catch continue);
        return out.items;
    }
};

/// "10:06 PM ET round 7: went back: x: ...".
pub fn writeEntry(w: *Io.Writer, e: Entry) !void {
    var buf: [32]u8 = undefined;
    try w.print("{s}", .{change_times.common.easternTime(&buf, e.at, false)});
    if (e.round > 0) try w.print(" round {d}", .{e.round});
    try w.print(": {s}", .{switch (e.what) {
        .began => "it began",
        .landed => "on main",
        .would_land => "it would land",
        .back => "went back",
        .note => "to note",
        .stuck => "it needs you",
        .round_green => "green",
        .round_red => "red",
        .passed => "passed behind main",
        .takes_out => "is taken out",
        .goes_back => "main goes back",
        .went_back => "main went back",
        .held => "nothing begins",
        .chance => "by chance",
        .of_main => "main's own fault",
        .tagged => "the nightly's tag is made",
        .for_the_night => "the nightly gets a commit without all of its checks",
        .alone => "measured by itself",
        .hidden_loss => "lost something that nobody saw: an issue",
        .asks => "it asks",
    }});
    if (e.change.len > 0) try w.print(": {s} {s}", .{ e.change, e.commit[0..@min(9, e.commit.len)] });
    if (e.text.len > 0) try w.print(": {s}", .{e.text});
    try w.writeByte('\n');
}

/// "2026-12-30", the day in New York.
pub fn dayOf(arena: Allocator, now: i64) ![]const u8 {
    var buf: [32]u8 = undefined;
    const text = change_times.common.easternTime(&buf, now, true);
    return arena.dupe(u8, text[(std.mem.findScalarLast(u8, text, ' ') orelse return error.NoDay) + 1 ..]);
}

/// "nightly-2026-12-30" and "libcrane-nightly-2026-12-30".
fn isOfANight(tag: []const u8) bool {
    const date = std.mem.cutPrefix(u8, std.mem.cutPrefix(u8, tag, "libcrane-") orelse tag, "nightly-") orelse return false;
    if (date.len != "2026-12-30".len) return false;
    for (date, "0000-00-00") |c, form| if (if (form == '-') c != '-' else !std.ascii.isDigit(c)) return false;
    return true;
}

fn isAmong(names: []const []const u8, name: []const u8) bool {
    return for (names) |n| {
        if (std.mem.eql(u8, n, name)) break true;
    } else false;
}

fn hasLine(text: []const u8, line: []const u8) bool {
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |l| if (std.mem.eql(u8, std.mem.trim(u8, l, " "), line)) return true;
    return false;
}

/// The numbers behind "Fixes #" in a message, once each.
pub fn fixed(arena: Allocator, numbers: *std.ArrayList([]const u8), message: []const u8) !void {
    return numbersBehind(arena, numbers, message, "Fixes #");
}

pub fn numbersBehind(arena: Allocator, numbers: *std.ArrayList([]const u8), message: []const u8, word: []const u8) !void {
    var rest = message;
    while (std.mem.find(u8, rest, word)) |at| {
        rest = rest[at + word.len ..];
        const n = rest[0 .. std.mem.findNone(u8, rest, "0123456789") orelse rest.len];
        if (n.len == 0) continue;
        for (numbers.items) |known| {
            if (std.mem.eql(u8, known, n)) break;
        } else try numbers.append(arena, n);
    }
}

const testing = std.testing;

/// For tests: a repository with changes handed in, a remote that main is pushed to, and jobs that are made up.
pub const Desk = struct {
    arena: Allocator,
    world: join.World,
    settings: settings_.Settings,
    fake: jobs_.Fake,
    lander: Lander = undefined,

    const table = [_]checks_.Check{.{ .name = "tests", .command = "all tests", .retry = "check", .minutes = 9 }};

    pub fn init(self: *Desk, arena: Allocator, sub_path: []const u8, moves_main: bool) !void {
        const w: join.World = try .init(arena, try std.fmt.allocPrint(arena, "{s}/code", .{sub_path}));
        const here = std.fs.path.dirname((try w.repository.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?).?;
        const in = struct {
            fn in(a: Allocator, dir: []const u8, name: []const u8) ![]const u8 {
                return std.fs.path.join(a, &.{ dir, name });
            }
        }.in;
        try w.repository.do(&.{ "init", "-q", "--bare", "-b", "main", try in(arena, here, "remote") });
        try w.repository.do(&.{ "push", "-q", try in(arena, here, "remote"), "main" });
        self.* = .{
            .arena = arena,
            .world = w,
            .settings = .{
                .events = try in(arena, here, "events.jsonl"),
                .ready = try in(arena, here, "ready"),
                .runs = "/runs",
                .checkouts = try in(arena, here, "checkouts"),
                .job = &.{},
                .message_check = &.{ "grep", "-q", "#", "{file}" },
                .state = try in(arena, here, "state"),
                .main_checkout = try in(arena, here, "code"),
                .remote = try in(arena, here, "remote"),
                .after_landing = try arena.dupe([]const u8, &.{ "sh", "-c", try std.fmt.allocPrint(arena, "echo \"$@\" >> {s}/closed", .{here}), "sh", "{commit}", "{issues}" }),
            },
            .fake = .{ .gpa = arena, .ends = &.{} },
        };
        self.lander = .{ .io = testing.io, .git = self.world.repository.git, .jobs = self.fake.jobs(), .settings = &self.settings, .checks = &table, .moves_main = moves_main, .now = 1_798_500_000 };
        try Io.Dir.cwd().createDirPath(testing.io, self.settings.ready);
    }

    /// A change of one file, handed in.
    pub fn handIn(self: *Desk, name: []const u8, from: []const u8, path: []const u8, said: []const u8, when: i64) !void {
        const arena = self.arena;
        try self.world.change(name, from, path, said, when);
        const c = self.world.candidates.getLast();
        try self.paper(c, try std.fmt.allocPrint(arena, "Merge lane/{s} @TIP@ (Fixes #{d}): {s}\n\nFixes #{d}\n", .{ name, when, name, when }), when);
        try self.world.repository.do(&.{ "switch", "-q", "main" });
    }

    pub fn paper(self: *Desk, c: join.Candidate, message: []const u8, when: i64) !void {
        const arena = self.arena;
        const message_path = try std.fmt.allocPrint(arena, "{s}/{s}.message", .{ self.settings.ready, c.change });
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = message_path, .data = message });
        const text = try std.json.Stringify.valueAlloc(arena, prove.Paper{ .change = c.change, .branch = c.branch, .commit = c.commit, .message = message_path, .at = when }, .{});
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/{s}.json", .{ self.settings.ready, c.change }), .data = text });
        try self.world.repository.do(&.{ "branch", "-f", try std.fmt.allocPrint(arena, "ready/{s}", .{c.change}), c.commit });
    }

    /// Works until there is nothing more to do.
    pub fn work(self: *Desk) !void {
        for (0..200) |_| if (try self.lander.step(self.arena) == .idle) return;
        return error.NeverIdle;
    }

    /// What was said, but for what it only asks about.
    pub fn told(self: *Desk) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (try self.lander.journal(self.arena)) |e| if (e.what != .asks) try out.print(self.arena, "{t}{s}{s}\n", .{ e.what, if (e.change.len > 0) " " else "", e.change });
        return out.items;
    }

    /// What was said, with its words.
    pub fn toldInFull(self: *Desk, arena: Allocator) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (try self.lander.journal(arena)) |e| try out.print(arena, "{t}: {s}\n", .{ e.what, e.text });
        return out.items;
    }

    pub fn at(self: *Desk, rev: []const u8) ![]const u8 {
        return (try self.world.repository.git.commit(self.arena, rev)) orelse "";
    }

    /// How the check of all tests ends, for a round in which a member's file is.
    fn failsWith(self: *Desk, name: []const u8) ![]const jobs_.Fake.End {
        return self.arena.dupe(jobs_.Fake.End, &.{.{ .name = "tests", .exit = 1, .log = try std.fmt.allocPrint(self.arena, "crane-remote: tree {{commit}} clean\ntest\n+- compile exe x debug native 1 errors\n{s}:1:1: error: no\nfailed command: x\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n", .{name}) }});
    }
};

test "what is handed in lands together, each with a commit of its own; main, its remote, the times and the issues follow" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try testing.expectEqual(.idle, try d.lander.step(arena));
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    // Made by hand: nobody knows its message.
    try d.world.repository.do(&.{ "branch", "ready/by-hand", "lane/one" });
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nlanded one\nlanded two\n", try d.told());
    const git = d.world.repository.git;
    try testing.expectEqualStrings("Merge lane/two", (try git.run(arena, &.{ "log", "-1", "--format=%s", "main" })).?[0..14]);
    try testing.expectEqualStrings(d.world.main, try d.at("main~2"));
    try testing.expectEqualStrings(try d.at("main"), (try git.run(arena, &.{ "ls-remote", d.settings.remote, "refs/heads/main" })).?[0..40]);
    try testing.expectEqualStrings("2", (try git.run(arena, &.{ "show", "main:src/b.zig" })).?);
    // The checkout that has main is at it, and clean.
    try testing.expectEqualStrings("", (try git.run(arena, &.{ "status", "--porcelain" })).?);
    try testing.expectEqualStrings("", try d.at("ready/one"));
    const here = std.fs.path.dirname(d.settings.state).?;
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s} 7 8\n", .{try d.at("main")}), try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/closed", .{here}), arena, .unlimited));
    const events = (try change_times.parse(arena, try Io.Dir.cwd().readFileAlloc(testing.io, d.settings.events, arena, .unlimited))).records;
    var landed: usize = 0;
    for (events) |e| landed += @intFromBool(e.event == .landed);
    try testing.expectEqual(2, landed);
}

test "a change that fails goes back with what failed, whoever stands on it too, and the others land without it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("good", "main", "src/a.zig", "1", 1);
    try d.handIn("bad", "main", "src/b.zig", "2", 2);
    try d.handIn("on-bad", "lane/bad", "src/c.zig", "3", 3);
    try testing.expectEqual(.again, try d.lander.step(arena));
    const first = (try d.lander.read(arena, State, "round.json")).?;
    // The first round's tree does not compile; every other one passes.
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{.{ .name = try std.fmt.allocPrint(arena, "tests@{s}", .{first.round.head()[0..12]}), .exit = 1, .log = (try d.failsWith("src/b.zig"))[0].log }});
    try d.work();
    try testing.expectEqualStrings("began\nback bad\nround_red\nbegan\nround_green\nlanded good\nback on-bad\n", try d.told());
    const why = (try d.lander.fileText(arena, "back/bad.txt")).?;
    try testing.expect(std.mem.startsWith(u8, why, try d.at("lane/bad")));
    try testing.expect(std.mem.find(u8, why, "tests failed, and it changed that file: /runs/") != null);
    try testing.expect(std.mem.find(u8, why, "src/b.zig:1:1: error: no") != null);
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/on-bad.txt")).?, "it stands on bad, which went back") != null);
    try testing.expect(std.mem.startsWith(u8, (try d.lander.fateOf(arena, "bad", try d.at("lane/bad"))).back, "tests failed, and"));
    try testing.expectEqual(.landed, std.meta.activeTag(try d.lander.fateOf(arena, "good", try d.at("lane/good"))));
    var status: Io.Writer.Allocating = .init(arena);
    try d.lander.writeStatus(arena, &status.writer);
    try testing.expect(std.mem.startsWith(u8, status.written(), "no round\nwent back: "));
    try testing.expect(std.mem.find(u8, status.written(), " round 1: went back: bad ") != null);
    // Its branch is still there, and nobody takes that commit again; the next one is taken.
    try testing.expectEqualStrings(try d.at("lane/bad"), try d.at("ready/bad"));
    try d.work();
    d.fake.ends = &.{};
    try d.world.repository.do(&.{ "switch", "-q", "lane/bad" });
    try join.World.write(arena, d.world.repository.git, "src/b.zig", "better");
    var c = d.world.candidates.items[1];
    c.commit = try d.world.repository.commit("better", 9);
    try d.paper(c, "Merge lane/bad: again\n\nFixes #2\n", 9);
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "back on-bad\nbegan\nround_green\nlanded bad\n"));
}

/// A round of a network, a change of the DOM and words, in which an old test of the network fails each time.
fn oneFails(d: *Desk, arena: Allocator) !State {
    try d.handIn("network", "main", "src/fetch/scheduler.zig", "1", 1);
    try d.handIn("dom", "main", "src/dom/node.zig", "2", 2);
    try d.handIn("words", "main", "docs/x.md", "3", 3);
    try testing.expectEqual(.again, try d.lander.step(arena));
    const first = (try d.lander.read(arena, State, "round.json")).?;
    try testing.expectEqual(3, first.round.members.len);
    return first;
}

/// How a job ends at a commit in which the old test of the network fails.
fn oldFails(arena: Allocator, name: []const u8, commit: []const u8) !jobs_.Fake.End {
    return .{ .name = try std.fmt.allocPrint(arena, "{s}@{s}", .{ name, commit[0..12] }), .exit = 1, .log = "crane-remote: tree {commit} clean\ntest\n+- test tests-fetch 3 pass, 1 fail (4 total)\nerror: 'old_test.test.x' failed:\n       FAIL old_test.test.x (first run: fail, batch 0 position 0, seed 0x1; alone: fail fail)\nfailed command: x\ncrane-remote: exit 1 at 3:51 PM ET 2026-12-28\n" };
}

test "who alone reaches a test that fails each time is asked about beside the round, which begins again without him" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const first = try oneFails(&d, arena);
    // The trees take their time to answer.
    const ask_for_old = try round_.questionName(arena, "old_test.test.x", "0x1");
    d.fake.slow = try arena.dupe([]const u8, &.{ask_for_old});
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{ try oldFails(arena, "tests", first.round.head()), try oldFails(arena, ask_for_old, first.round.members[0].merge) });
    for (0..12) |_| _ = try d.lander.step(arena);
    // The others are on main before anybody has said whose it is, and nobody takes the one that is asked about.
    try testing.expectEqualStrings("began\nbegan\nround_green\nlanded dom\nlanded words\n", try d.told());
    try testing.expect(std.mem.find(u8, try d.toldInFull(arena), "asks: tests failed with old_test.test.x: /runs/") != null);
    try testing.expect(std.mem.find(u8, try d.toldInFull(arena), "asks: network alone reaches old_test.test.x: the others begin again") != null);
    var status: Io.Writer.Allocating = .init(arena);
    try d.lander.writeStatus(arena, &status.writer);
    try testing.expect(std.mem.find(u8, status.written(), "asked about beside it, since round 1: network\n") != null);
    try testing.expect(std.mem.find(u8, status.written(), "waits: network") == null);
    d.fake.slow = &.{};
    for (0..4) |_| _ = try d.lander.step(arena);
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed words\nback network\n"));
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/network.txt")).?, "tests failed, and it alone reaches that: /runs/") != null);
    try testing.expectEqual(null, try d.lander.fileText(arena, "aside.json"));
}

test "who was suspected and did not do it lands with the next round, and who did it goes out of the one that is open" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const first = try oneFails(&d, arena);
    const ask_for_old = try round_.questionName(arena, "old_test.test.x", "0x1");
    d.fake.slow = try arena.dupe([]const u8, &.{ask_for_old});
    // The network's own tree passes, and so does main: it is the DOM.
    d.fake.ends = try arena.dupe(jobs_.Fake.End, &.{try oldFails(arena, "tests", first.round.head())});
    for (0..20) |_| if ((try d.lander.fileText(arena, "aside.json")) == null) {
        _ = try d.lander.step(arena);
    };
    const second = (try d.lander.read(arena, State, "round.json")).?;
    try testing.expectEqual(2, second.round.members.len);
    try testing.expectEqualStrings("dom", second.round.members[0].change);
    d.fake.slow = &.{try std.fmt.allocPrint(arena, "tests@{s}", .{second.round.head()[0..12]})};
    for (0..6) |_| _ = try d.lander.step(arena);
    try testing.expect(std.mem.endsWith(u8, try d.told(), "back dom\n"));
    d.fake.slow = &.{};
    try d.work();
    try testing.expectEqualStrings("", try d.at("ready/network"));
    try testing.expectEqualStrings("", try d.at("ready/words"));
    try testing.expectEqual(null, try d.world.repository.git.run(arena, &.{ "show", "main:src/dom/node.zig" }));
}

test "the last change of a round goes back, and its jobs are ended" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("bad", "main", "src/b.zig", "2", 2);
    d.fake.ends = try d.failsWith("src/b.zig");
    try testing.expectEqual(.again, try d.lander.step(arena));
    const head = (try d.lander.read(arena, State, "round.json")).?.round.head();
    try d.work();
    try testing.expectEqualStrings("began\nback bad\nround_red\n", try d.told());
    try testing.expectEqual(1, d.fake.ended.items.len);
    try testing.expectEqualStrings(head, d.fake.ended.items[0]);
}

test "a conflict with main goes back, one with another change waits for the next round, and a message that is not ready is no change" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("first", "main", "a", "first\n2\n3\n", 1);
    try d.handIn("second", "main", "a", "second\n2\n3\n", 2);
    try d.handIn("silent", "main", "b", "x\n2\n3\n", 3);
    try d.paper(d.world.candidates.items[2], "no issue", 3);
    // One that was handed in with the message of the change before it.
    try d.handIn("mistaken", "main", "b", "y\n2\n3\n", 4);
    try d.paper(d.world.candidates.items[3], "Merge lane/silent @TIP@ (Fixes #3): silent\n\nFixes #3\n", 4);
    try testing.expectEqual(.again, try d.lander.step(arena));
    // The second one meets the first as a part of main.
    try d.work();
    try testing.expectEqualStrings("back mistaken\nback silent\nbegan\nround_green\nlanded first\nback second\n", try d.told());
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/second.txt")).?, "both changed a") != null);
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/silent.txt")).?, "its message is not ready") != null);
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/mistaken.txt")).?, "its message is another change's: it begins with \"Merge lane/silent @TIP@ (Fixes #3): silent\", and the branch is lane/mistaken") != null);
}

test "who only asks how things stand sends nobody back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("silent", "main", "b", "x\n2\n3\n", 3);
    try d.paper(d.world.candidates.items[0], "no issue", 3);
    // The command has no clock, and may be of another day than the program that lands.
    d.lander.now = 0;
    var text: Io.Writer.Allocating = .init(arena);
    try d.lander.writeStatus(arena, &text.writer);
    try testing.expectEqualStrings("no round\n", text.written());
    try testing.expectEqualStrings("", try d.told());
    try testing.expectEqual(null, try d.lander.fileText(arena, "back/silent.txt"));
}

test "a conflict where both sides only add lines says that both stay" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    // Two tests at the end of one file, and a line that both change in another.
    try d.handIn("first", "main", "a", "1\n2\n3\nfirst\n", 1);
    try d.handIn("second", "main", "a", "1\n2\n3\nsecond\n", 2);
    try d.handIn("third", "main", "b", "one\n2\n3\n", 3);
    try d.handIn("fourth", "main", "b", "two\n2\n3\n", 4);
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nlanded first\nlanded third\nback second\nback fourth\n", try d.told());
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/second.txt")).?, "both changed a\nIn a both sides only add lines at one place: merge main, and keep the lines of both.\n") != null);
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/fourth.txt")).?, "only add") == null);
}

test "a failing test that did not fail, or not before the repair, is none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    const before = try d.at("lane/one");
    try d.world.repository.do(&.{ "switch", "-q", "lane/one" });
    const after = try d.world.repository.commit("the repair", 8);
    const log = try std.fmt.allocPrint(arena, "{s}/red.log", .{d.settings.ready});
    const write = struct {
        fn write(a: Allocator, path: []const u8, commit: []const u8, exit: u8) !void {
            try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = try std.fmt.allocPrint(a, "crane-remote: tree {s} clean\ntest\n+- test tests-dom 1 fail (1 total)\nerror: 'a_test.test.b' failed:\nfailed command: x\ncrane-remote: exit {d} at 3:51 PM ET 2026-12-28\n", .{ commit, exit }) });
        }
    }.write;
    const Red = @typeInfo(@FieldType(prove.Paper, "red")).optional.child;
    const red: Red = .{ .commit = before, .log = log, .tests = &.{"a_test.test.b"} };
    const paper: prove.Paper = .{ .change = "one", .branch = "lane/one", .commit = after, .message = "", .at = 1, .red = red };
    try testing.expect(std.mem.startsWith(u8, (try d.lander.redProblem(arena, paper)).?, "the log of its failing test is not there"));
    try write(arena, log, before, 1);
    try testing.expectEqual(null, try d.lander.redProblem(arena, paper));
    var other = paper;
    other.red.?.tests = &.{ "a_test.test.b", "a_test.test.c" };
    try testing.expect(std.mem.startsWith(u8, (try d.lander.redProblem(arena, other)).?, "a_test.test.c did not fail there"));
    try write(arena, log, before, 0);
    try testing.expect(std.mem.startsWith(u8, (try d.lander.redProblem(arena, paper)).?, "a_test.test.b did not fail there"));
    try write(arena, log, after, 1);
    try testing.expect(std.mem.startsWith(u8, (try d.lander.redProblem(arena, paper)).?, "its failing test ran at"));

    // It is looked at once: a change may wait for hours, and is asked after every half minute.
    try write(arena, log, before, 1);
    const message = try std.fmt.allocPrint(arena, "{s}/one.message", .{d.settings.ready});
    var handed_in = paper;
    handed_in.message = message;
    try prove.writePaper(arena, testing.io, d.world.repository.git, &d.settings, handed_in);
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    d.settings.may_begin = &.{"false"};
    try testing.expectEqual(.idle, try d.lander.step(arena));
    try Io.Dir.cwd().deleteFile(testing.io, log);
    d.settings.may_begin = &.{"true"};
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed one\n"));
}

test "main that moves meanwhile is checked again as it would become; a lander that was ended goes on where it was" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try testing.expectEqual(.again, try d.lander.step(arena));
    try testing.expectEqual(.wait, try d.lander.step(arena));
    const first = (try d.lander.read(arena, State, "round.json")).?.round.head();
    const git = d.world.repository.git;
    try join.World.write(arena, git, "by-hand", "x");
    const by_hand = try d.world.repository.commit("by hand", 5);
    try d.world.repository.do(&.{ "push", "-q", d.settings.remote, "main" });
    // Another process: it has nothing but the files.
    var other = d.lander;
    d.lander = undefined;
    d.lander = .{ .io = other.io, .git = other.git, .jobs = other.jobs, .settings = other.settings, .checks = other.checks, .moves_main = true, .now = other.now + 60 };
    other = undefined;
    try d.work();
    try testing.expectEqualStrings("began\nbegan\nround_green\nlanded one\n", try d.told());
    try testing.expectEqualStrings(by_hand, try d.at("main~1"));
    try testing.expectEqual(2, d.fake.started.items.len);
    // What ran about the tree that main will never be is ended: it has the next one's place.
    try testing.expectEqual(1, d.fake.ended.items.len);
    try testing.expectEqualStrings(first, d.fake.ended.items[0]);

    // Main has moved, and the process ended before it wrote that down.
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    try testing.expectEqual(.again, try d.lander.step(arena));
    const under_way = (try d.lander.read(arena, State, "round.json")).?.round;
    try d.lander.moveMain(arena, under_way.main, under_way.head());
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "began\nlanded two\n"));
    try testing.expectEqualStrings("", try d.at("ready/two"));
}

test "a change on a tree that main does not have waits for it, or for the change that brings it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.world.change("tree", "main", "src/t.zig", "1", 6);
    // It joined that with main by itself: main never gets that commit, but what is in it.
    try d.world.repository.do(&.{ "switch", "-q", "-c", "lane/joined", "main" });
    try d.world.repository.do(&.{ "merge", "-q", "--no-ff", "-m", "Merge lane/tree", "lane/tree" });
    try d.handIn("on-it", "lane/joined", "src/a.zig", "1", 7);
    const path = try std.fmt.allocPrint(arena, "{s}/on-it.json", .{d.settings.ready});
    var paper = try std.json.parseFromSliceLeaky(prove.Paper, arena, try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited), .{});
    paper.base = try d.at("lane/joined");
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = try std.json.Stringify.valueAlloc(arena, paper, .{}) });
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    try d.work();
    try testing.expectEqualStrings("", try d.told());
    // The tree is handed in by itself: both land, it first.
    try d.paper(d.world.candidates.items[0], "Merge lane/tree @TIP@ (Fixes #6): t\n\nFixes #6\n", 9);
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nlanded tree\nlanded on-it\n", try d.told());
}

test "a round that ends says where the time of its checks went" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    const log = struct {
        fn log(comptime host: []const u8, comptime from: []const u8, comptime to: []const u8, comptime j: []const u8, comptime exit: []const u8) []const u8 {
            return "crane-remote: land-tests placed on " ++ host ++ " (build slot 1; waited 120s; est 35 min)\ncrane-remote: tree {commit} clean\ncrane-remote: host " ++ host ++ " os linux mirror land-tests job 1 at " ++ from ++ " ET 2026-12-28\ntest_launcher: x: seed 0x1, batch 1: PASS 3 SKIP 0 FAIL 0; wall 1 s\ncrane-remote: memory: peak 9 MB, -j" ++ j ++ " from the zig shim's memory ledger\ncrane-remote: exit " ++ exit ++ " at " ++ to ++ " ET 2026-12-28\n";
        }
    }.log;
    d.fake.ends = &.{ .{ .name = "tests", .exit = 124, .log = log("linux-2", "6:20 PM", "7:50 PM", "1", "124") }, .{ .name = "tests-2", .log = log("linux-1", "7:52 PM", "8:14 PM", "10", "0") } };
    // 6:18 PM ET.
    d.lander.now = 1_798_499_880;
    try testing.expectEqual(.again, try d.lander.step(arena));
    try testing.expectEqual(.wait, try d.lander.step(arena));
    d.lander.now += 120 * 60;
    try d.work();
    const said = for (try d.lander.journal(arena)) |e| {
        if (e.what == .round_green) break e.text;
    } else unreachable;
    try testing.expectEqualStrings("1 changes, 120 minutes; tests: 116 (waited 2, 90 on linux-2 at -j1, it was ended; waited 2, 22 on linux-1 at -j10)", said);
}

test "a landing goes on over a test that failed by chance, and waits when the same one failed so three days ago" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    d.fake.ends = &.{.{ .name = "tests", .log = "crane-remote: tree {commit} clean\ntest\n+- test tests-fetch stderr\nCHANCE wait_test.test.a slot waits (first run: fail, batch 3 position 1, seed 0xab; alone: pass pass; alone again: 20 of 20)\nexpected 1, found 2\ntest_launcher: tests-fetch: seed 0xab, batch 10: PASS 3 SKIP 0 FAIL 0 ORDER-DEPENDENT 0 FLAKY 0 NOT-RUN 0 LAUNCHER-ERROR 0 CHANCE 1; wall 1 s\nfailed command: x\n\nBuild Summary: 9/9 steps succeeded\ncrane-remote: exit 0 at 3:51 PM ET 2026-12-28\n" }};
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    try testing.expectEqualStrings("began\nchance\nround_green\nlanded one\n", try d.told());
    d.lander.now += 3 * std.time.s_per_day;
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    try d.work();
    // Looked at again, it is not said again.
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed one\nbegan\nchance\nstuck\n"));
    try testing.expect(try chance.explain(&d.lander, arena, "wait_test.test.a slot waits", "it reads the clock"));
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "stuck\nround_green\nlanded two\n"));
}

test "the tags that a nightly wants are pushed: a night's alone, at a commit of main, once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.world.change("other", "main", "src/a.zig", "1", 7);
    const main = try d.at("main");
    const other = try d.at("lane/other");
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    const text = try std.fmt.allocPrint(arena, "echo asked >> {s}/asked; echo 'nightly-2026-12-30 {s}\nlibcrane-nightly-2026-12-30 {s}\nv9.9.9 {s}\nnightly-2026-12-31 {s}\nnightly-2027-01-01 main'", .{ d.settings.ready, main, main, main, other });
    d.settings.night_tags = try arena.dupe([]const u8, &.{ "sh", "-c", text });
    try d.lander.makeNightTags(arena);
    try testing.expectEqualStrings("tagged\ntagged\n", try d.told());
    const there = (try d.world.repository.git.run(arena, &.{ "ls-remote", "--tags", d.settings.remote })).?;
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s}\trefs/tags/libcrane-nightly-2026-12-30\n{s}\trefs/tags/nightly-2026-12-30", .{ main, main }), there);
    // Not at every look: a nightly has an hour for it.
    try d.lander.makeNightTags(arena);
    d.lander.now += 10 * 60;
    try d.lander.makeNightTags(arena);
    try testing.expectEqualStrings("asked\nasked\n", try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/asked", .{d.settings.ready}), arena, .unlimited));
    try testing.expectEqualStrings("tagged\ntagged\n", try d.told());
    // One that only says what it would do makes none.
    d.lander.moves_main = false;
    d.lander.now += 10 * 60;
    try d.lander.makeNightTags(arena);
    try testing.expectEqualStrings("tagged\ntagged\n", try d.told());
}

test "a round begins when the integrator lets it, and why it does not is said once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    d.settings.may_begin = &.{ "sh", "-c", "echo the hosts are taken; exit 1" };
    try testing.expectEqual(.idle, try d.lander.step(arena));
    try testing.expectEqual(.idle, try d.lander.step(arena));
    try testing.expectEqualStrings("held\n", try d.told());
    try testing.expectEqualStrings("the hosts are taken", (try d.lander.journal(arena))[0].text);
    d.settings.may_begin = &.{"true"};
    try d.work();
    try testing.expectEqualStrings("held\nbegan\nround_green\nlanded one\n", try d.told());
}

test "it can be told to take one change alone, and what takes a change out is always taken" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.handIn("small", "main", "src/b.zig", "2", 8);
    try d.handIn("other", "main", "src/c.zig", "2", 9);
    d.lander.only = &.{ "small", "other" };
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nlanded small\nlanded other\n", try d.told());
    try d.world.change("take-out-small-1234567", "main", "src/b.zig", "3", 9);
    const c = d.world.candidates.getLast();
    const message = try std.fmt.allocPrint(arena, "{s}/out.message", .{d.settings.ready});
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = message, .data = "Merge lane/take-out-small-1234567 (Refs #1): y\n" });
    try prove.writePaper(arena, testing.io, d.world.repository.git, &d.settings, .{ .change = c.change, .branch = c.branch, .commit = c.commit, .message = message, .at = 9, .no_red = "x", .takes_out = true });
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed take-out-small-1234567\n"));
    d.lander.only = null;
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed one\n"));
}

test "what a lane says of the web tests beside main is told with its landing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.world.change("one", "main", "src/a.zig", "1", 7);
    const c = d.world.candidates.getLast();
    const message = try std.fmt.allocPrint(arena, "{s}/one.message", .{d.settings.ready});
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = message, .data = "Merge lane/one (Refs #1): x\n" });
    try prove.writePaper(arena, testing.io, d.world.repository.git, &d.settings, .{ .change = c.change, .branch = c.branch, .commit = c.commit, .message = message, .at = 7, .no_red = "x", .web = "dom/: 12 more, nothing lost" });
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    try d.handIn("two", "main", "docs/b.md", "2", 8);
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nlanded one\nnote one\nlanded two\n", try d.told());
    const said = for (try d.lander.journal(arena)) |e| {
        if (e.what == .note) break e.text;
    } else unreachable;
    try testing.expectEqualStrings("its web tests beside main: dom/: 12 more, nothing lost", said);
}

test "what rides with others begins no round of its own, and lands with the next one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.world.change("list", "main", "tools/wpt_generation_hosts.txt", "a line", 7);
    const c = d.world.candidates.getLast();
    const message = try std.fmt.allocPrint(arena, "{s}/list.message", .{d.settings.ready});
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = message, .data = "Merge lane/list (Refs #1): x\n" });
    try prove.writePaper(arena, testing.io, d.world.repository.git, &d.settings, .{ .change = c.change, .branch = c.branch, .commit = c.commit, .message = message, .at = 7, .no_red = "x", .rides = true });
    try d.world.repository.do(&.{ "switch", "-q", "main" });
    try d.work();
    try testing.expectEqualStrings("", try d.told());
    try d.handIn("one", "main", "src/a.zig", "1", 8);
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nlanded list\nlanded one\n", try d.told());
}

test "main moves over a checkout that somebody works in, but not over what the landing changes too" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const git = d.world.repository.git;
    try join.World.write(arena, git, "notes.txt", "one");
    _ = try d.world.repository.commit("notes", 5);
    try d.world.repository.do(&.{ "push", "-q", d.settings.remote, "main" });
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    const write = struct {
        fn write(a: Allocator, g: Git, path: []const u8, text: []const u8) !void {
            try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fs.path.join(a, &.{ g.dir, path }), .data = text });
        }
    }.write;
    try write(arena, git, "notes.txt", "one, and what I think");
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed one\n"));
    try testing.expectEqualStrings("one, and what I think", try Io.Dir.cwd().readFileAlloc(testing.io, try std.fs.path.join(arena, &.{ git.dir, "notes.txt" }), arena, .unlimited));
    // It is tried again until that file is as main has it.
    try d.world.repository.do(&.{ "checkout", "-q", "notes.txt" });
    try d.handIn("two", "main", "notes.txt", "two", 8);
    try write(arena, git, "notes.txt", "mine");
    const before = try d.at("main");
    try testing.expectError(error.MainNotMoved, d.work());
    try testing.expectEqualStrings(before, try d.at("main"));
    try testing.expectEqualStrings("mine", try Io.Dir.cwd().readFileAlloc(testing.io, try std.fs.path.join(arena, &.{ git.dir, "notes.txt" }), arena, .unlimited));
    try d.world.repository.do(&.{ "checkout", "-q", "notes.txt" });
    try d.work();
    try testing.expect(std.mem.endsWith(u8, try d.told(), "landed two\n"));
}

test "without the word that lets it, it moves nothing, and goes on as if main had each round" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, false);
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try d.work();
    try d.handIn("two", "main", "src/b.zig", "2", 8);
    try d.work();
    try testing.expectEqualStrings("began\nround_green\nwould_land one\nbegan\nround_green\nwould_land two\n", try d.told());
    try testing.expectEqualStrings(d.world.main, try d.at("main"));
    try testing.expectEqualStrings(d.world.main, try d.at(own_line ++ "~2"));
    try testing.expectEqualStrings(try d.at("lane/one"), try d.at("ready/one"));
    // Main has a landing of its own: that is what the next round stands on.
    try d.world.repository.do(&.{ "merge", "-q", "--no-ff", "-m", "Merge lane/one x: y", "lane/one" });
    try d.handIn("three", "main", "src/c.zig", "3", 9);
    try d.work();
    try testing.expectEqualStrings(try d.at("main"), try d.at(own_line ++ "~2"));
    try testing.expect(std.mem.endsWith(u8, try d.told(), "would_land two\nwould_land three\n"));
}

/// For tests: the logs of a round in which a random test of the layout failed for its seed, as they were
/// on December 29, 2026, cut to what is read.
const Seeds = struct {
    const fuzz = "incremental_test.test.fuzz (version 32, with subgrids): every box is where the whole layout has it (GitHub #1486)";
    const second = "incremental_test.test.fuzz (version 34): fieldsets in one another";
    const url = "plain_urls_test.test.what the one pass reads is the URL";

    /// What a program of tests says in which one failed.
    fn failed(comptime suite: []const u8, comptime name: []const u8, comptime how: []const u8) []const u8 {
        return "test\n+- test " ++ suite ++ " 784 pass, 1 fail (785 total)\ntest_launcher: " ++ suite ++ ": seed 0x78a47b904d5e97a1, batch 10: PASS 784 SKIP 0 FAIL 1 ORDER-DEPENDENT 0 FLAKY 0; wall 9.5 s\n" ++
            "error: '" ++ name ++ "' failed:\n       FAIL " ++ name ++ " (first run: " ++ how ++ ", batch 28 position 4, seed 0x78a47b904d5e97a1; alone: fail fail)\n       opened /Users/somebody/x\n       fuzz round seed 0x8ced49b5c337ff99, version 32\n       the test failed: error.TestUnexpectedResult\nfailed command: x\n";
    }

    /// The tests of the file, run once more with a seed of the launcher's own.
    const passed = "test\n+- test kit_html_layout stderr\ntest_launcher: kit_html_layout: filter incremental_test.test.*: 57 of 785 tests; seed 0xd21bfbff5a8ad52e, batch 10: PASS 57 SKIP 0 FAIL 0 ORDER-DEPENDENT 0 FLAKY 0; wall 9.5 s\nfailed command: x\nBuild Summary: 2553/2553 steps succeeded\n";

    fn end(arena: Allocator, comptime job: []const u8, test_: []const u8, commit: []const u8, exit: u8, said: []const u8) !jobs_.Fake.End {
        return .{
            .name = try std.fmt.allocPrint(arena, "{s}@{s}", .{ if (test_.len == 0) job else if (comptime std.mem.eql(u8, job, "alone")) try round_.questionName(arena, test_, "0x78a47b904d5e97a1") else try std.fmt.allocPrint(arena, job ++ "-{x:0>8}", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, test_)))}), commit[0..12] }),
            .exit = exit,
            .log = try std.fmt.allocPrint(arena, "crane-remote: tree {{commit}} clean\n{s}crane-remote: exit {d} at 3:51 PM ET 2026-12-28\n", .{ said, exit }),
        };
    }
};

test "a test that fails for its seed, at main's commit too, is a paper for the integrator: the round goes on, and a wrong change is told at once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("good", "main", "src/a.zig", "1", 1);
    try d.handIn("bad", "main", "src/b.zig", "2", 2);
    try testing.expectEqual(.again, try d.lander.step(arena));
    const first = (try d.lander.read(arena, State, "round.json")).?.round;
    d.fake.ends = &.{
        try Seeds.end(arena, "tests", "", first.head(), 1, comptime Seeds.failed("tests-url", Seeds.url, "fail") ++ Seeds.failed("kit_html_layout", Seeds.fuzz, "fail")),
        try Seeds.end(arena, "alone", Seeds.url, first.head(), 1, Seeds.failed("tests-url", Seeds.url, "fail")),
        try Seeds.end(arena, "alone", Seeds.fuzz, first.head(), 1, Seeds.failed("kit_html_layout", Seeds.fuzz, "fail")),
        try Seeds.end(arena, "alone", Seeds.fuzz, first.main, 1, Seeds.failed("kit_html_layout", Seeds.fuzz, "fail")),
        try Seeds.end(arena, "other", Seeds.fuzz, first.head(), 0, Seeds.passed),
    };
    // The one program with another seed takes its time: whoever is found by then need not wait for it.
    d.fake.slow = &.{(try Seeds.end(arena, "other", Seeds.fuzz, first.head(), 0, "")).name};
    for (0..20) |_| if (try d.lander.step(arena) == .idle) break;
    try testing.expectEqualStrings("began\nback bad\n", try d.told());
    try testing.expect(std.mem.find(u8, (try d.lander.fileText(arena, "back/bad.txt")).?, Seeds.url) != null);
    try testing.expect((try d.lander.fateOf(arena, "bad", try d.at("lane/bad"))) == .back);
    const asked = d.fake.started.getLast();
    try testing.expectEqualStrings(first.head(), asked.commit);
    try testing.expectEqualStrings("zig build test-launch -Dtest-filter='incremental_test.test.*' -Dlaunch-seed=random -j4 --summary line", asked.command);

    d.fake.slow = &.{};
    try d.work();
    try testing.expectEqualStrings("began\nback bad\nof_main\nround_red\nbegan\nround_green\nlanded good\n", try d.told());
    const told = for (try d.lander.journal(arena)) |e| {
        if (std.mem.eql(u8, @tagName(e.what), "of_main")) break e.text;
    } else unreachable;
    // Both logs, for the integrator alone.
    for ([_][]const u8{ first.main, first.head() }) |commit| try testing.expect(std.mem.find(u8, told, commit) != null);
    const path = told[std.mem.find(u8, told, d.settings.state).?..];
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path[0 .. std.mem.find(u8, path, ".md").? + 3], arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, text, "A test of incremental_test fails with one seed\n\n"));
    for ([_][]const u8{ "version 32, with subgrids", "-Dlaunch-seed=0x78a47b904d5e97a1", "x86-64 Linux", first.main[0..12], "fuzz round seed 0x8ced49b5c337ff99", "**Done when**" }) |words| if (std.mem.find(u8, text, words) == null) {
        std.debug.print("not said: {s}\nbut:\n{s}\n", .{ words, text });
        return error.NotSaid;
    };
    // It is public: no machine, no person.
    for ([_][]const u8{ "/Users/", "/runs/" }) |words| try testing.expect(std.mem.find(u8, text, words) == null);
}

test "a round stops at the second test of that kind, at one that fails with every seed, and at one that ends its process" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (0..5) |case| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var d: Desk = undefined;
        try d.init(arena, &tmp.sub_path, true);
        try d.handIn("good", "main", "src/a.zig", "1", 1);
        try d.handIn("bad", "main", "src/b.zig", "2", 2);
        try testing.expectEqual(.again, try d.lander.step(arena));
        const first = (try d.lander.read(arena, State, "round.json")).?.round;
        const both = Seeds.fuzz ++ "," ++ Seeds.second;
        const two = comptime Seeds.failed("kit_html_layout", Seeds.fuzz, "fail") ++ Seeds.failed("kit_html_layout", Seeds.second, "fail");
        const fails, const asked, const again: jobs_.Fake.End, const why = switch (case) {
            0 => .{ two, both, try Seeds.end(arena, "other", both, first.head(), 0, Seeds.passed), " is the second " },
            1 => .{ comptime Seeds.failed("kit_html_layout", Seeds.fuzz, "fail"), Seeds.fuzz, try Seeds.end(arena, "other", Seeds.fuzz, first.head(), 1, Seeds.failed("kit_html_layout", Seeds.fuzz, "fail")), " with another seed too: " },
            // Another program's tests, or none: that says nothing.
            2 => .{ comptime Seeds.failed("kit_html_layout", Seeds.fuzz, "fail"), Seeds.fuzz, try Seeds.end(arena, "other", Seeds.fuzz, first.head(), 0, "Build Summary: 2553/2553 steps succeeded\n"), " says nothing plain at " },
            3 => .{ comptime Seeds.failed("kit_html_layout", Seeds.fuzz, "crash"), Seeds.fuzz, try Seeds.end(arena, "other", Seeds.fuzz, first.head(), 0, Seeds.passed), " too, which main has: " },
            // The first one is seen in this tree, and the second one when the round is joined again.
            else => .{ comptime Seeds.failed("kit_html_layout", Seeds.fuzz, "fail") ++ Seeds.failed("tests-url", Seeds.url, "fail"), Seeds.fuzz, try Seeds.end(arena, "other", Seeds.fuzz, first.head(), 0, Seeds.passed), " is the second " },
        };
        var ends: std.ArrayList(jobs_.Fake.End) = .empty;
        try ends.appendSlice(arena, &.{
            try Seeds.end(arena, "tests", "", first.head(), 1, fails),
            try Seeds.end(arena, "alone", asked, first.head(), 1, fails),
            try Seeds.end(arena, "alone", asked, first.main, 1, fails),
            again,
        });
        if (case == 4) {
            try ends.append(arena, try Seeds.end(arena, "alone", Seeds.url, first.head(), 1, fails));
            d.fake.ends = ends.items;
            for (0..20) |_| if (std.mem.endsWith(u8, try d.told(), "round_red\nbegan\n")) break else {
                _ = try d.lander.step(arena);
            };
            const next = (try d.lander.read(arena, State, "round.json")).?.round;
            const last = comptime Seeds.failed("kit_html_layout", Seeds.second, "fail");
            try ends.appendSlice(arena, &.{
                try Seeds.end(arena, "tests", "", next.head(), 1, last),
                try Seeds.end(arena, "alone", Seeds.second, next.head(), 1, last),
                try Seeds.end(arena, "alone", Seeds.second, next.main, 1, last),
                try Seeds.end(arena, "other", Seeds.second, next.head(), 0, Seeds.passed),
            });
        }
        d.fake.ends = ends.items;
        try d.work();
        const last = (try d.lander.journal(arena));
        if (last[last.len - 1].what != .stuck or std.mem.find(u8, last[last.len - 1].text, why) == null) {
            std.debug.print("case {d}, not said: {s}\nbut:\n{s}{s}\n", .{ case, why, try d.told(), last[last.len - 1].text });
            return error.NotSaid;
        }
        // Nothing has landed, and no change went back for it.
        try testing.expectEqualStrings(d.world.main, try d.at("main"));
        try testing.expectEqualStrings("", if (case == 4) "" else (try d.lander.fileText(arena, "back/bad.txt")) orelse "");
    }
}

test "who goes back hears of every suite that failed, whether or not it was asked about" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    try d.handIn("good", "main", "src/a.zig", "1", 1);
    try d.handIn("bad", "main", "src/b.zig", "2", 2);
    try testing.expectEqual(.again, try d.lander.step(arena));
    const round = (try d.lander.read(arena, State, "round.json")).?.round;
    const port = "canonicalize_test.test.canonicalizePort - default port for ftp removed";
    d.fake.ends = &.{
        try Seeds.end(arena, "tests", "", round.head(), 1, comptime Seeds.failed("tests-url", Seeds.url, "fail") ++ Seeds.failed("tests-urlpattern", port, "fail")),
        try Seeds.end(arena, "alone", Seeds.url, round.head(), 1, Seeds.failed("tests-url", Seeds.url, "fail")),
        try Seeds.end(arena, "alone", port, round.head(), 1, Seeds.failed("tests-urlpattern", port, "fail")),
    };
    try d.work();
    try testing.expectEqualStrings("began\nback bad\nround_red\nbegan\nround_green\nlanded good\n", try d.told());
    const why = (try d.lander.fileText(arena, "back/bad.txt")).?;
    try testing.expect(std.mem.find(u8, why, Seeds.url ++ "' failed:") != null);
    try testing.expect(std.mem.endsWith(u8, why, "This failed in the same round, and may be its doing too; nobody was asked:\n  tests-urlpattern: " ++ port ++ "\n"));
}

test "the web tests stand at the round's commit of them before its first job, and at main's again when nothing of it lands" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const r = &d.world.repository;
    const tests: change_times.Repository = try .init(arena, try std.fmt.allocPrint(arena, "{s}/tests", .{&tmp.sub_path}));
    const at = struct {
        fn at(a: Allocator, repository: *const change_times.Repository, commit: []const u8) !void {
            try repository.do(&.{ "update-index", "--add", "--cacheinfo", try std.fmt.allocPrint(a, "160000,{s},tests/wpt", .{commit}) });
        }
    }.at;
    const before = (try tests.git.commit(arena, "main")).?;
    try at(arena, r, before);
    _ = try r.commit("the web tests", 1_700_000_300);
    try r.do(&.{ "push", "-q", d.settings.remote, "main" });
    // A change with a file more there.
    try join.World.write(arena, tests.git, "crane/new.html", "x");
    const after = try tests.commit("a test", 1_700_000_400);
    try tests.do(&.{ "switch", "-q", "--detach", before });
    d.lander.tests = tests.git;
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try r.do(&.{ "switch", "-q", "lane/one" });
    try at(arena, r, after);
    var c = d.world.candidates.getLast();
    c.commit = try r.commit("its web test", 8);
    try d.paper(c, "Merge lane/one @TIP@ (Fixes #7): one\n\nFixes #7\n", 8);
    try r.do(&.{ "switch", "-q", "main" });
    d.fake.ends = try d.failsWith("src/a.zig");
    try testing.expectEqual(.again, try d.lander.step(arena));
    // The jobs take Crane's own web tests from there.
    try testing.expectEqual(0, d.fake.started.items.len);
    try testing.expectEqualStrings(after, (try tests.git.commit(arena, "HEAD")).?);
    try d.work();
    try testing.expectEqualStrings("began\nback one\nround_red\n", try d.told());
    try testing.expectEqualStrings(before, (try tests.git.commit(arena, "HEAD")).?);
}

test "whoever moves the web tests while a round runs, or between two, finds them where the lander's jobs need them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const r = &d.world.repository;
    const tests: change_times.Repository = try .init(arena, try std.fmt.allocPrint(arena, "{s}/tests", .{&tmp.sub_path}));
    const mains = (try tests.git.commit(arena, "main")).?;
    try r.do(&.{ "update-index", "--add", "--cacheinfo", try std.fmt.allocPrint(arena, "160000,{s},tests/wpt", .{mains}) });
    _ = try r.commit("the web tests", 1_700_000_300);
    try r.do(&.{ "push", "-q", d.settings.remote, "main" });
    try join.World.write(arena, tests.git, "crane/other.html", "x");
    const other = try tests.commit("another's", 1_700_000_400);
    d.lander.tests = tests.git;
    // Nothing waits, and a comparison of an older commit has put them elsewhere.
    try testing.expectEqual(.idle, try d.lander.step(arena));
    try testing.expectEqualStrings(mains, (try tests.git.commit(arena, "HEAD")).?);
    const words = try std.fmt.allocPrint(arena, "note: the web tests stood at {s}, and are at {s} again\n", .{ other[0..9], mains[0..9] });
    try testing.expectEqualStrings(words, try d.toldInFull(arena));
    // In the middle of a round.
    try d.handIn("one", "main", "src/a.zig", "1", 7);
    try testing.expectEqual(.again, try d.lander.step(arena));
    try tests.do(&.{ "checkout", "-q", other });
    _ = try d.lander.step(arena);
    try testing.expectEqualStrings(mains, (try tests.git.commit(arena, "HEAD")).?);
    // Somebody's work there is his: the round goes on, and it is said once.
    try tests.do(&.{ "checkout", "-q", other });
    try join.World.write(arena, tests.git, "crane/other.html", "his work");
    _ = try d.lander.step(arena);
    _ = try d.lander.step(arena);
    try testing.expectEqualStrings(other, (try tests.git.commit(arena, "HEAD")).?);
    const text = try d.toldInFull(arena);
    try testing.expectEqual(1, std.mem.count(u8, text, try std.fmt.allocPrint(arena, "the web tests stand at {s} and cannot go to {s}", .{ other[0..9], mains[0..9] })));
}

test "a round lands whose web tests the fork has already, behind newer ones, and not where the fork went another way" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const r = &d.world.repository;
    const tests: change_times.Repository = try .init(arena, try std.fmt.allocPrint(arena, "{s}/tests", .{&tmp.sub_path}));
    const before = (try tests.git.commit(arena, "main")).?;
    const fork = try std.fmt.allocPrint(arena, "{s}.fork", .{(try tests.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?});
    try tests.do(&.{ "clone", "-q", "--bare", ".", fork });
    try tests.do(&.{ "remote", "add", "fork", fork });
    d.settings.tests_remote = "fork";
    d.lander.tests = tests.git;
    const at = struct {
        fn at(a: Allocator, repository: *const change_times.Repository, commit: []const u8) !void {
            try repository.do(&.{ "update-index", "--add", "--cacheinfo", try std.fmt.allocPrint(a, "160000,{s},tests/wpt", .{commit}) });
        }
    }.at;
    try at(arena, r, before);
    const from = try r.commit("the web tests", 1_700_000_300);
    try r.do(&.{ "push", "-q", d.settings.remote, "main" });
    // The round's, and one of a change that is still to come: somebody has pushed both.
    try join.World.write(arena, tests.git, "crane/one.html", "1");
    const one = try tests.commit("one", 1_700_000_400);
    try join.World.write(arena, tests.git, "crane/two.html", "2");
    const two = try tests.commit("two", 1_700_000_500);
    try tests.do(&.{ "push", "-q", "fork", "main" });
    // The checkout has not heard of the newer one.
    try tests.do(&.{ "switch", "-q", "--detach", before });
    try tests.do(&.{ "branch", "-q", "-D", "main" });
    try r.do(&.{ "switch", "-q", "-c", "round" });
    try at(arena, r, one);
    const head = try r.commit("the round", 1_700_000_600);
    try r.do(&.{ "switch", "-q", "main" });
    try d.lander.moveMain(arena, from, head);
    try testing.expectEqualStrings(head, (try r.git.commit(arena, "main")).?);
    try testing.expectEqualStrings(one, (try tests.git.commit(arena, "HEAD")).?);
    const there: Git = .{ .io = testing.io, .dir = fork };
    try testing.expectEqualStrings(two, (try there.commit(arena, "main")).?);

    // A commit beside the fork's: whoever has it is to bring the two together.
    try tests.do(&.{ "switch", "-q", "-c", "beside", before });
    try join.World.write(arena, tests.git, "crane/three.html", "3");
    const beside = try tests.commit("three", 1_700_000_700);
    try r.do(&.{ "switch", "-q", "round" });
    try at(arena, r, beside);
    const next = try r.commit("the next round", 1_700_000_800);
    try r.do(&.{ "switch", "-q", "main" });
    try testing.expectError(error.WebTestsNotPushed, d.lander.moveMain(arena, head, next));
    try testing.expectEqualStrings(head, (try r.git.commit(arena, "main")).?);
}

test "a change whose commit of the web tests nobody has goes back before a round begins; one that the fork alone has is fetched" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d: Desk = undefined;
    try d.init(arena, &tmp.sub_path, true);
    const r = &d.world.repository;
    const tests: change_times.Repository = try .init(arena, try std.fmt.allocPrint(arena, "{s}/tests", .{&tmp.sub_path}));
    const before = (try tests.git.commit(arena, "main")).?;
    // The fork, with a commit that the checkout has not.
    const fork = try std.fmt.allocPrint(arena, "{s}.fork", .{(try tests.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?});
    try tests.do(&.{ "clone", "-q", ".", fork });
    const there: Git = .{ .io = testing.io, .dir = fork };
    for ([_][]const []const u8{ &.{ "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "a test" }, &.{ "config", "uploadpack.allowAnySHA1InWant", "true" } }) |argv| try testing.expect(try there.run(arena, argv) != null);
    const pushed = (try there.commit(arena, "HEAD")).?;
    try tests.do(&.{ "remote", "add", "fork", fork });
    d.settings.tests_remote = "fork";
    d.lander.tests = tests.git;
    const at = struct {
        fn at(a: Allocator, repository: *const change_times.Repository, commit: []const u8) !void {
            try repository.do(&.{ "update-index", "--add", "--cacheinfo", try std.fmt.allocPrint(a, "160000,{s},tests/wpt", .{commit}) });
        }
    }.at;
    try at(arena, r, before);
    _ = try r.commit("the web tests", 1_700_000_300);
    try r.do(&.{ "push", "-q", d.settings.remote, "main" });
    for ([_]struct { []const u8, []const u8 }{ .{ "one", "1234567890123456789012345678901234567890" }, .{ "two", pushed } }, 0..) |c, i| {
        const path = try std.fmt.allocPrint(arena, "src/{s}.zig", .{c[0]});
        try d.handIn(c[0], "main", path, "1", 7 + @as(i64, @intCast(i)));
        try r.do(&.{ "switch", "-q", try std.fmt.allocPrint(arena, "lane/{s}", .{c[0]}) });
        try at(arena, r, c[1]);
        var candidate = d.world.candidates.getLast();
        candidate.commit = try r.commit("its web test", 8);
        try d.paper(candidate, try std.fmt.allocPrint(arena, "Merge lane/{s} @TIP@ (Fixes #7): one\n\nFixes #7\n", .{c[0]}), 8);
        try r.do(&.{ "switch", "-q", "main" });
    }
    _ = try d.lander.step(arena);
    try testing.expectEqualStrings("back one\nbegan\n", try d.told());
    const why = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/back/one.txt", .{d.settings.state}), arena, .unlimited);
    try testing.expect(std.mem.find(u8, why, "123456789") != null);
}
