//! Finished changes joined on main, a merge commit for each with its own message (GitHub
//! #2179). A change that does not merge by itself goes back with the files that it and
//! what stands before it both changed; the others are joined without it.

const std = @import("std");
const change_times = @import("change_times");
const lists = @import("lists");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Git = change_times.Git;

pub const Candidate = struct {
    change: []const u8,
    branch: []const u8,
    commit: []const u8,
    /// The text of its merge commit.
    message: []const u8,
    handed_in: i64 = 0,
    rank: Rank = .ordinary,
    /// It is no reason to begin a round.
    rides: bool = false,
    /// What its lane says of the web tests (prove.zig `Options.web`).
    web: []const u8 = "",

    pub const Rank = enum { takes_out, urgent, ordinary };
};

pub const Member = struct {
    change: []const u8,
    branch: []const u8,
    commit: []const u8,
    /// The commit that main has when this member is the last.
    merge: []const u8,
    /// The files that it brings.
    paths: []const []const u8,
};

pub const Back = struct {
    change: []const u8,
    commit: []const u8,
    why: enum {
        /// Two changes of the same lines.
        conflict,
        /// Main has it already, or another member brought it.
        nothing_new,
    },
    files: []const []const u8 = &.{},
};

pub const Joined = struct {
    members: []const Member,
    back: []const Back,
    /// They stand on a change that went back, or found no room: they are asked again.
    waiting: []const []const u8,
};

/// The order in which they are taken: what takes a change out first, then the urgent,
/// then who waits the longest. A change that stands on another one's commits comes behind it.
pub fn order(arena: Allocator, git: Git, main: []const u8, candidates: []const Candidate) ![]const Candidate {
    const sorted = try arena.dupe(Candidate, candidates);
    std.mem.sort(Candidate, sorted, {}, struct {
        fn before(_: void, a: Candidate, b: Candidate) bool {
            if (a.rank != b.rank) return @backingInt(a.rank) < @backingInt(b.rank);
            return a.handed_in < b.handed_in;
        }
    }.before);
    // stands[i * n + k]: the i-th stands on the k-th.
    const n = sorted.len;
    const stands = try arena.alloc(bool, n * n);
    @memset(stands, false);
    for (sorted, 0..) |a, i| for (sorted[i + 1 ..], i + 1..) |b, k| switch (try between(arena, git, main, a, b)) {
        .neither => {},
        .second_on_first => stands[k * n + i] = true,
        .first_on_second => stands[i * n + k] = true,
    };
    var out: std.ArrayList(Candidate) = .empty;
    const taken = try arena.alloc(bool, n);
    @memset(taken, false);
    for (0..n) |i| {
        if (taken[i]) continue;
        // All that it stands on, the lowest first.
        var below: std.ArrayList(usize) = .empty;
        try below.append(arena, i);
        var at: usize = 0;
        while (at < below.items.len) : (at += 1) for (0..n) |k| {
            if (!taken[k] and stands[below.items[at] * n + k] and std.mem.findScalar(usize, below.items, k) == null) try below.append(arena, k);
        };
        while (below.items.len > 0) {
            // (Two that each stand on an older commit of the other have no lowest: then it is the one that waits longest.)
            const lowest = for (below.items, 0..) |k, place| {
                const has_lower = for (below.items) |other| {
                    if (stands[k * n + other]) break true;
                } else false;
                if (!has_lower) break place;
            } else std.mem.indexOfMin(usize, below.items);
            const k = below.orderedRemove(lowest);
            taken[k] = true;
            try out.append(arena, sorted[k]);
        }
    }
    return out.items;
}

const Relation = enum { neither, first_on_second, second_on_first };

/// Whether one of two changes stands on the other: on its commit, or on an older one of it, which main has not. On January 1, 2027
/// a change had gone back and came again with a repair behind one that stood on what it was before, and a commit in the middle
/// of a round did not compile; a search for a guilty one ended there.
fn between(arena: Allocator, git: Git, main: []const u8, a: Candidate, b: Candidate) !Relation {
    const shared = (try git.run(arena, &.{ "merge-base", a.commit, b.commit })) orelse return .neither;
    if (std.mem.eql(u8, a.commit, b.commit) or try git.isAncestor(arena, shared, main)) return .neither;
    if (std.mem.eql(u8, shared, a.commit)) return .second_on_first;
    if (std.mem.eql(u8, shared, b.commit)) return .first_on_second;
    // Whoever merged it has it beside his own commits.
    const is_as = try isOwn(arena, git, main, a, shared);
    const is_bs = try isOwn(arena, git, main, b, shared);
    if (is_as != is_bs) return if (is_as) .second_on_first else .first_on_second;
    // One went on from the other: whose it was says the name by which it was handed in before.
    if (try wasHandedIn(arena, git, main, a, b.commit)) return .second_on_first;
    if (try wasHandedIn(arena, git, main, b, a.commit)) return .first_on_second;
    return .neither;
}

fn isOwn(arena: Allocator, git: Git, main: []const u8, c: Candidate, commit: []const u8) !bool {
    for (try lines(arena, git, &.{ "rev-list", "--first-parent", c.commit, try std.mem.concat(arena, u8, &.{ "^", main }) })) |l| if (std.mem.eql(u8, l, commit)) return true;
    return false;
}

/// Whether `commit` stands on what `c` was when it was handed in before.
fn wasHandedIn(arena: Allocator, git: Git, main: []const u8, c: Candidate, commit: []const u8) !bool {
    const log = (try git.run(arena, &.{ "reflog", "show", "--format=%H", try std.mem.concat(arena, u8, &.{ "refs/heads/ready/", c.change }), "--" })) orelse return false;
    var it = std.mem.tokenizeScalar(u8, log, '\n');
    while (it.next()) |before| if (try git.isAncestor(arena, before, commit) and !try git.isAncestor(arena, before, main)) return true;
    return false;
}

/// Joins `candidates`, which `order` has put in order, on `main` in the checkout that `git`
/// works in, `most` of them at the most. `tests`: the repository of the web tests, whose
/// commit two changes may both have moved.
pub fn join(arena: Allocator, git: Git, tests: ?Git, main: []const u8, candidates: []const Candidate, most: usize) !Joined {
    var members: std.ArrayList(Member) = .empty;
    var back: std.ArrayList(Back) = .empty;
    var waiting: std.ArrayList([]const u8) = .empty;
    _ = git.run(arena, &.{ "merge", "--abort" }) catch {};
    try must(try git.run(arena, &.{ "checkout", "-q", "--force", "--detach", main }));
    for (candidates) |c| {
        const stands_on_back = for (back.items) |b| {
            if (b.why == .conflict and try git.isAncestor(arena, b.commit, c.commit)) break true;
        } else false;
        if (members.items.len == most or stands_on_back) {
            try waiting.append(arena, c.change);
            continue;
        }
        const before = (try git.commit(arena, "HEAD")).?;
        if (try git.isAncestor(arena, c.commit, before)) {
            try back.append(arena, .{ .change = c.change, .commit = c.commit, .why = .nothing_new });
            continue;
        }
        // It fails where there is a conflict, and says so below. What somebody resolved by hand once is not taken over.
        _ = try git.run(arena, &.{ "-c", "rerere.enabled=false", "merge", "--no-ff", "--no-commit", "-q", c.commit });
        var conflicts = try lines(arena, git, &.{ "diff", "--name-only", "--diff-filter=U" });
        if (conflicts.len == 1 and std.mem.eql(u8, conflicts[0], web_tests)) if (tests) |t| {
            if (try joinTests(arena, git, t)) conflicts = &.{};
        };
        conflicts = try joinLists(arena, git, before, c.commit, conflicts);
        if (conflicts.len > 0) {
            try must(try git.run(arena, &.{ "merge", "--abort" }));
            try back.append(arena, .{ .change = c.change, .commit = c.commit, .why = .conflict, .files = conflicts });
            continue;
        }
        if ((try git.commit(arena, "MERGE_HEAD")) == null) return error.NotMerged;
        try must(try git.run(arena, &.{ "commit", "-q", "--no-verify", "-m", try withCommit(arena, c.message, c.branch, c.commit) }));
        try members.append(arena, .{
            .change = c.change,
            .branch = c.branch,
            .commit = c.commit,
            .merge = (try git.commit(arena, "HEAD")).?,
            .paths = try lines(arena, git, &.{ "diff", "--name-only", "--no-renames", before, "HEAD" }),
        });
    }
    return .{ .members = members.items, .back = back.items, .waiting = waiting.items };
}

/// The lists that every change adds a line to (tools/lint_lists.zig), where both sides did:
/// each has what either side made of it. Answers the files that remain in conflict; a list
/// is one of them only where both changed the same entry.
fn joinLists(arena: Allocator, git: Git, ours: []const u8, theirs: []const u8, conflicts: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.appendSlice(arena, conflicts);
    const base = (try git.run(arena, &.{ "merge-base", ours, theirs })) orelse return conflicts;
    for (lists.lists) |list| {
        var texts: [3][]const u8 = undefined;
        var ids: [3][]const u8 = undefined;
        for ([_][]const u8{ base, ours, theirs }, &texts, &ids) |commit, *text, *id| {
            const name = try std.fmt.allocPrint(arena, "{s}:{s}", .{ commit, list.path });
            id.* = (try git.run(arena, &.{ "rev-parse", "--verify", "--quiet", name })) orelse break;
            text.* = (try git.run(arena, &.{ "cat-file", "blob", id.* })) orelse break;
        } else {
            if (std.mem.eql(u8, ids[0], ids[1]) or std.mem.eql(u8, ids[0], ids[2])) continue;
            const joined = try lists.merge(arena, list.kind, texts[0], texts[1], texts[2]);
            const clash = (try lists.problems(arena, list.kind, joined)).len > (try lists.problems(arena, list.kind, texts[1])).len;
            for (out.items, 0..) |c, i| if (std.mem.eql(u8, c, list.path)) {
                _ = out.orderedRemove(i);
                break;
            };
            if (clash) {
                try out.append(arena, list.path);
                continue;
            }
            try Io.Dir.cwd().writeFile(git.io, .{ .sub_path = try std.fs.path.join(arena, &.{ git.dir, list.path }), .data = joined });
            try must(try git.run(arena, &.{ "add", "--", list.path }));
        }
    }
    return out.items;
}

const web_tests = "tests/wpt";

/// Two changes moved the web tests' commit: both of theirs, joined in that repository.
fn joinTests(arena: Allocator, git: Git, tests: Git) !bool {
    var sides: [2][]const u8 = .{ "", "" };
    for (try lines(arena, git, &.{ "ls-files", "-u", "--", web_tests })) |line| {
        // "160000 <commit> 2\ttests/wpt"
        var words = std.mem.tokenizeAny(u8, line, " \t");
        _ = words.next();
        const commit = words.next() orelse return false;
        const stage = std.fmt.parseInt(usize, words.next() orelse return false, 10) catch return false;
        if (stage >= 2) sides[stage - 2] = commit;
    }
    if (sides[0].len == 0 or sides[1].len == 0) return false;
    const joined = if (try tests.isAncestor(arena, sides[0], sides[1]))
        sides[1]
    else if (try tests.isAncestor(arena, sides[1], sides[0]))
        sides[0]
    else blk: {
        const tree = (try tests.run(arena, &.{ "merge-tree", "--write-tree", sides[0], sides[1] })) orelse return false;
        const text = try std.fmt.allocPrint(arena, "Merge {s}: Crane's own tests of two changes", .{sides[1][0..9]});
        const commit = (try tests.run(arena, &.{ "commit-tree", tree, "-p", sides[0], "-p", sides[1], "-m", text })) orelse return false;
        // Something has to name it, or git throws it away.
        try must(try tests.run(arena, &.{ "update-ref", try std.fmt.allocPrint(arena, "refs/heads/lander/{s}", .{commit[0..12]}), commit }));
        break :blk commit;
    };
    return (try git.run(arena, &.{ "update-index", "--cacheinfo", try std.fmt.allocPrint(arena, "160000,{s},{s}", .{ joined, web_tests }) })) != null;
}

/// The message with the branch and the whole commit in its first line, whatever stood there
/// for them: "Merge lane/x 1234abc (Fixes #1): ...", "Merge lane/x @TIP@ (Fixes #1): ...".
pub fn withCommit(arena: Allocator, message: []const u8, branch: []const u8, commit: []const u8) ![]const u8 {
    const first, const rest = std.mem.cutScalar(u8, message, '\n') orelse .{ message, "" };
    var said = std.mem.trim(u8, first, " ");
    if (std.mem.cutPrefix(u8, said, "Merge ")) |behind| {
        const word = std.mem.findAny(u8, behind, " :") orelse behind.len;
        said = std.mem.trimStart(u8, behind[word..], " ");
        const second = said[0 .. std.mem.findAny(u8, said, " :") orelse said.len];
        const is_commit = second.len >= 7 and std.mem.findNone(u8, second, "0123456789abcdef") == null;
        if (is_commit or std.mem.eql(u8, second, "TIP") or (second.len > 2 and second[0] == '@' and second[second.len - 1] == '@')) said = std.mem.trimStart(u8, said[second.len..], " ");
    } else if (said.len > 0) said = try std.mem.concat(arena, u8, &.{ ": ", said });
    const gap = if (said.len == 0 or said[0] == ':') "" else " ";
    return std.fmt.allocPrint(arena, "Merge {s} {s}{s}{s}\n{s}", .{ branch, commit, gap, said, rest });
}

pub fn lines(arena: Allocator, git: Git, argv: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, (try git.run(arena, argv)) orelse return error.GitFailed, '\n');
    while (it.next()) |l| try out.append(arena, l);
    return out.items;
}

fn must(answer: ?[]const u8) !void {
    if (answer == null) return error.GitFailed;
}

const testing = std.testing;

/// For tests: a repository with a branch for each change, made from main; the round is joined in a checkout of its own.
pub const World = struct {
    arena: Allocator,
    repository: change_times.Repository,
    main: []const u8,
    round: Git,
    candidates: std.ArrayList(Candidate) = .empty,

    pub fn init(arena: Allocator, sub_path: []const u8) !World {
        const r: change_times.Repository = try .init(arena, sub_path);
        for ([_][]const u8{ "a", "b", "c" }) |f| try write(arena, r.git, f, "1\n2\n3\n");
        const main = try r.commit("files", 1_700_000_100);
        const here = (try r.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?;
        const checkout = try std.fmt.allocPrint(arena, "{s}/.git/round", .{here});
        try r.do(&.{ "worktree", "add", "-q", "--detach", checkout, "main" });
        return .{ .arena = arena, .repository = r, .main = main, .round = .{ .io = testing.io, .dir = checkout } };
    }

    pub fn write(arena: Allocator, git: Git, path: []const u8, text: []const u8) !void {
        const whole = try std.fs.path.join(arena, &.{ git.dir, path });
        try Io.Dir.cwd().createDirPath(testing.io, std.fs.path.dirname(whole).?);
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = whole, .data = text });
        try must(try git.run(arena, &.{ "add", "--", path }));
    }

    /// A change of one file, on `from`.
    pub fn change(self: *World, name: []const u8, from: []const u8, path: []const u8, text: []const u8, at: i64) !void {
        const branch = try std.fmt.allocPrint(self.arena, "lane/{s}", .{name});
        try self.repository.do(&.{ "switch", "-q", "-c", branch, from });
        try write(self.arena, self.repository.git, path, text);
        const commit = try self.repository.commit(name, at);
        try self.candidates.append(self.arena, .{ .change = name, .branch = branch, .commit = commit, .handed_in = at, .message = try std.fmt.allocPrint(self.arena, "Merge {s} @TIP@ (Fixes #1): {s}\n\nWhy.\n\nFixes #1\n", .{ branch, name }) });
    }

    fn names(self: *World, joined: Joined) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (joined.members) |m| try out.print(self.arena, "+{s} ", .{m.change});
        for (joined.back) |b| try out.print(self.arena, "{s}{s} ", .{ if (b.why == .conflict) "x" else "=", b.change });
        for (joined.waiting) |w| try out.print(self.arena, "~{s} ", .{w});
        return std.mem.trimEnd(u8, out.items, " ");
    }
};

test "changes are joined each with a commit of its own; one that conflicts goes back with its files, and what stands on it waits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var w: World = try .init(arena, &tmp.sub_path);
    try w.change("one", "main", "a", "one\n2\n3\n", 100);
    try w.change("clash", "main", "a", "clash\n2\n3\n", 200);
    try w.change("on-clash", "lane/clash", "b", "1\n2\non\n", 300);
    try w.change("two", "main", "b", "two\n2\n3\n", 400);
    try w.change("more", "main", "c", "more\n", 500);
    const queue = try order(arena, w.round, w.main, w.candidates.items);
    const joined = try join(arena, w.round, null, w.main, queue, 2);
    try testing.expectEqualStrings("+one +two xclash ~on-clash ~more", try w.names(joined));
    try testing.expectEqualDeep(@as([]const []const u8, &.{"a"}), joined.back[0].files);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"b"}), joined.members[1].paths);
    const head = (try w.round.commit(arena, "HEAD")).?;
    try testing.expectEqualStrings(head, joined.members[1].merge);
    try testing.expectEqualStrings(w.main, (try w.round.run(arena, &.{ "rev-parse", "HEAD~2" })).?);
    const message = (try w.round.run(arena, &.{ "log", "-1", "--format=%B", "HEAD~1" })).?;
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "Merge lane/one {s} (Fixes #1): one\n\nWhy.\n\nFixes #1", .{w.candidates.items[0].commit}), std.mem.trimEnd(u8, message, "\n"));
    // Main has not moved, nor has a branch.
    try testing.expectEqualStrings(w.main, (try w.round.commit(arena, "main")).?);

    // Joined again on what main is then: one is there already.
    const again = try join(arena, w.round, null, joined.members[0].merge, queue[0..1], 10);
    try testing.expectEqualStrings("=one", try w.names(again));
}

test "who takes a change out is first, then the urgent, then who waits longest; whoever stands on another follows it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var w: World = try .init(arena, &tmp.sub_path);
    try w.change("base", "main", "a", "base\n", 900);
    try w.change("top", "lane/base", "b", "top\n", 950);
    try w.change("old", "main", "c", "old\n", 100);
    try w.change("urgent", "lane/top", "c", "urgent\n", 990);
    try w.change("out", "main", "c", "out\n", 999);
    w.candidates.items[3].rank = .urgent;
    w.candidates.items[4].rank = .takes_out;
    var text: std.ArrayList(u8) = .empty;
    for (try order(arena, w.round, w.main, w.candidates.items)) |c| try text.print(arena, "{s} ", .{c.change});
    try testing.expectEqualStrings("out base top urgent old ", text.items);
}

test "a change is joined before those that stand on an older commit of it, whoever waits longer" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var w: World = try .init(arena, &tmp.sub_path);
    try w.change("base", "main", "a", "base\n", 900);
    const first = w.candidates.items[0].commit;
    try w.repository.do(&.{ "update-ref", "--create-reflog", "refs/heads/ready/base", first });
    // One that goes on from it, and one that merges it.
    try w.change("top", "lane/base", "b", "top\n", 200);
    try w.change("beside", "main", "c", "beside\n", 300);
    try w.repository.do(&.{ "merge", "-q", "--no-ff", "-m", "with the other", first });
    w.candidates.items[2].commit = (try w.repository.git.commit(arena, "HEAD")).?;
    // It went back meanwhile, and is handed in again, the last of all.
    try w.repository.do(&.{ "switch", "-q", "lane/base" });
    try World.write(arena, w.repository.git, "a", "base, repaired\n");
    w.candidates.items[0].commit = try w.repository.commit("repaired", 950);
    try w.repository.do(&.{ "update-ref", "refs/heads/ready/base", w.candidates.items[0].commit });
    try w.change("alone", "main", "d", "alone\n", 250);
    var text: std.ArrayList(u8) = .empty;
    for (try order(arena, w.round, w.main, w.candidates.items)) |c| try text.print(arena, "{s} ", .{c.change});
    try testing.expectEqualStrings("base top alone beside ", text.items);
}

test "two changes that both moved the web tests are joined there; two that changed one test go back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const tests: change_times.Repository = try .init(arena, try std.fmt.allocPrint(arena, "{s}/tests", .{&tmp.sub_path}));
    var w: World = try .init(arena, try std.fmt.allocPrint(arena, "{s}/code", .{&tmp.sub_path}));
    // Each a commit of the web tests with one more file, or with the same file.
    var moved: [3][]const u8 = undefined;
    for ([_][2][]const u8{ .{ "x", "1" }, .{ "y", "1" }, .{ "y", "2" } }, &moved) |file, *commit| {
        try tests.do(&.{ "switch", "-q", "--detach", "main" });
        try World.write(arena, tests.git, file[0], file[1]);
        commit.* = try tests.commit(file[0], 1_700_000_200);
        try tests.do(&.{ "branch", try std.fmt.allocPrint(arena, "t-{s}", .{commit.*[0..8]}) });
    }
    const r = &w.repository;
    try r.do(&.{ "switch", "-q", "main" });
    try r.do(&.{ "update-index", "--add", "--cacheinfo", try std.fmt.allocPrint(arena, "160000,{s},tests/wpt", .{(try tests.git.commit(arena, "main")).?}) });
    w.main = try r.commit("the web tests", 1_700_000_300);
    for (moved, [_][]const u8{ "x", "y", "z" }, 1..) |commit, name, at| {
        try r.do(&.{ "switch", "-q", "-c", try std.fmt.allocPrint(arena, "lane/{s}", .{name}), "main" });
        try r.do(&.{ "update-index", "--cacheinfo", try std.fmt.allocPrint(arena, "160000,{s},tests/wpt", .{commit}) });
        try w.candidates.append(arena, .{ .change = name, .branch = name, .commit = try r.commit(name, 1_700_000_400), .message = "Merge x: y", .handed_in = @intCast(at) });
    }
    const joined = try join(arena, w.round, tests.git, w.main, w.candidates.items, 10);
    try testing.expectEqualStrings("+x +y xz", try w.names(joined));
    try testing.expectEqualDeep(@as([]const []const u8, &.{"tests/wpt"}), joined.back[0].files);
    const both = (try w.round.run(arena, &.{ "rev-parse", "HEAD:tests/wpt" })).?;
    try testing.expectEqualStrings("x\ny", (try tests.git.run(arena, &.{ "ls-tree", "--name-only", both })).?);
    // Without the web tests' repository at hand it goes back.
    try testing.expectEqualStrings("+x xy xz", try w.names(try join(arena, w.round, null, w.main, w.candidates.items, 10)));
}

test "two changes that each add to a list are joined; two that changed one entry are not" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var w: World = try .init(arena, &tmp.sub_path);
    const path = "docs/deviations.md";
    const list = "| Area | Spec step |\n|---|---|\n| a | step a | does a | c | w | n |\n";
    try w.repository.do(&.{ "switch", "-q", "main" });
    try World.write(arena, w.repository.git, path, list);
    w.main = try w.repository.commit("the list", 1_700_000_200);
    try w.change("one", "main", path, list ++ "| b | step b | does b | c | w | n |\n", 1);
    try w.change("two", "main", path, list ++ "| c | step c | does c | c | w | n |\n", 2);
    try w.change("three", "main", path, "| Area | Spec step |\n|---|---|\n| a | step a | does more | c | w | n |\n", 3);
    try w.change("four", "main", path, "| Area | Spec step |\n|---|---|\n| a | step a | does less | c | w | n |\n", 4);
    const joined = try join(arena, w.round, null, w.main, w.candidates.items, 10);
    try testing.expectEqualStrings("+one +two +three xfour", try w.names(joined));
    try testing.expectEqualDeep(@as([]const []const u8, &.{path}), joined.back[0].files);
    try testing.expectEqualStrings("| Area | Spec step |\n|---|---|\n| a | step a | does more | c | w | n |\n| c | step c | does c | c | w | n |\n| b | step b | does b | c | w | n |", (try w.round.run(arena, &.{ "show", "HEAD:" ++ path })).?);
}

test "the first line of a message names the branch and the whole commit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const id = "849ff4744bd42555c5ba5206270a459b132469c8";
    for ([_][2][]const u8{
        .{ "Merge lane/x 849ff4744 (Fixes #1): a\n\nb\n", "Merge lane/x " ++ id ++ " (Fixes #1): a\n\nb\n" },
        .{ "Merge ready30/x @TIP@ (Fixes #1): a", "Merge lane/x " ++ id ++ " (Fixes #1): a\n" },
        .{ "Merge lane/x TIP (Fixes #1): a", "Merge lane/x " ++ id ++ " (Fixes #1): a\n" },
        .{ "Merge lane/x (Fixes #1): a", "Merge lane/x " ++ id ++ " (Fixes #1): a\n" },
        .{ "Merge lane/x: a", "Merge lane/x " ++ id ++ ": a\n" },
        .{ "a title", "Merge lane/x " ++ id ++ ": a title\n" },
    }) |c| try testing.expectEqualStrings(c[1], try withCommit(arena, c[0], "lane/x", id));
}
