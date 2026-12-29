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
pub fn order(arena: Allocator, git: Git, candidates: []const Candidate) ![]const Candidate {
    _ = arena;
    _ = git;
    return candidates;
}

/// Joins `candidates`, which `order` has put in order, on `main` in the checkout that `git`
/// works in, `most` of them at the most. `tests`: the repository of the web tests, whose
/// commit two changes may both have moved.
pub fn join(arena: Allocator, git: Git, tests: ?Git, main: []const u8, candidates: []const Candidate, most: usize) !Joined {
    _ = arena;
    _ = git;
    _ = tests;
    _ = main;
    _ = candidates;
    _ = most;
    return .{ .members = &.{}, .back = &.{}, .waiting = &.{} };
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
fn withCommit(arena: Allocator, message: []const u8, branch: []const u8, commit: []const u8) ![]const u8 {
    _ = arena;
    _ = branch;
    _ = commit;
    return message;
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
    const queue = try order(arena, w.round, w.candidates.items);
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
    for (try order(arena, w.round, w.candidates.items)) |c| try text.print(arena, "{s} ", .{c.change});
    try testing.expectEqualStrings("out base top urgent old ", text.items);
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
