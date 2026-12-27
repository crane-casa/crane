//! tools/release/steps.zig: a release's steps in their order (docs/releasing.md;
//! GitHub #1506). GitHub and the build hosts are a small model here (`Model`):
//! what a step writes is there when it looks again, and any write can be the
//! last one before a stop.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const steps = @import("release_steps");
const fixtures = @import("release_fixtures");
const Step = steps.Step;
const Release = steps.Release;

const commit = "a200f851bbbdb9b23233dedc494d0f7da7bbcf1d";
/// Nothing but documents came between this one and `commit`.
const measured = "b1000000000000000000000000000000000000aa";
/// Code came between this one and `commit`.
const older = "c2000000000000000000000000000000000000bb";
/// The version's line of build.zig.zon came between this one and `commit`, and a
/// document.
const unnamed = "d3000000000000000000000000000000000000cc";
/// Main has it, and `commit` before it: the work on the next version.
const later = "a9000000000000000000000000000000000000dd";

const forks = [_]steps.Fork{
    .{ .name = "curl", .commit = "1111111111111111111111111111111111111111" },
    .{ .name = "zlib", .commit = "2222222222222222222222222222222222222222" },
};
const packages = [_][]const u8{ "/made/curl-8.18.0-x.tar.gz", "/made/N-V-y.tar.gz", "/made/SHA256SUMS" };
const release: Release = .{
    .version = "9.8.7",
    .commit = commit,
    .forks = &forks,
    .packages = &.{"curl-8.18.0-x"},
    .program_files = &.{ "crane-v9.8.7-linux-x86_64.tar.gz", "SHA256SUMS.txt" },
    .library_files = &.{ "libcrane-v9.8.7-linux-x86_64.tar.gz", "SHA256SUMS.txt" },
    .profile_commit = measured,
};

/// What `--go` is for a step that does all it may.
fn told(step: Step) steps.Go {
    return if (step.publishes()) .{ .sure = commit } else .yes;
}

fn zonOf(comptime version: []const u8, comptime curl: []const u8) []const u8 {
    return ".{\n    .name = .crane,\n    .version = \"" ++ version ++ "\",\n    .minimum_zig_version = \"0.17.0\",\n    .dependencies = .{\n        .curl = .{ .hash = \"" ++ curl ++ "\" },\n    },\n}";
}

const Model = struct {
    a: Allocator,
    main: []const u8 = commit,
    /// The released commit and those before it.
    line: []const u8 = commit ++ "\n" ++ measured ++ "\n" ++ unnamed ++ "\n" ++ older,
    /// build.zig.zon at `unnamed`; at `commit` it is `zon`.
    zon_unnamed: []const u8 = zonOf("9.8.7-dev", "crane-1"),
    runs: []const u8 = commit ++ " in_progress \n" ++ measured ++ " completed success",
    milestones: []const u8 = "9.7\t6\tclosed\t0\n9.8\t7\topen\t0",
    issues: []const u8 = "",
    pages: []const u8 = "performance: round 40L (2026-12-31)\nresults: generation 300, Crane b100000000",
    performance: []const u8 = "<tr><th>Crane</th><td><code>b1000000000</code></td></tr>",
    /// The performance page as it was the day before.
    performance_before: []const u8 = "",
    protected: bool = false,
    /// "<repo> <ref>" and where it stands.
    refs: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    releases: std.StringArrayHashMapUnmanaged(Published) = .empty,
    made: []const []const u8 = &.{},
    proofs: std.enums.EnumArray(Step, ?[]const u8) = .initFill(null),
    /// A command with this in it gets no answer.
    silent: []const u8 = "no command has this",
    /// The write that fails, counted from 0, and no more after it.
    stops_at: ?usize = null,
    /// A work that does not end well.
    fails: ?steps.Work = null,
    /// The library's release is what a stopped run did not come to.
    half: bool = false,
    /// GitHub has not come to show what was written.
    behind: bool = false,
    wrote: std.ArrayList([]const u8) = .empty,
    worked: std.ArrayList(steps.Work) = .empty,
    said: std.ArrayList(u8) = .empty,

    const Published = struct { draft: bool = false, files: std.ArrayList([]const u8) = .empty };

    fn world(m: *Model) steps.World {
        return .{ .ctx = m, .vtable = &.{ .read = read, .write = write, .work = work, .packages = made_, .proof = proof, .leave = leave, .say = say } };
    }

    fn of(ctx: *anyopaque) *Model {
        return @ptrCast(@alignCast(ctx));
    }

    fn read(ctx: *anyopaque, argv: []const []const u8) anyerror![]const u8 {
        const m = of(ctx);
        const line = try std.mem.join(m.a, " ", argv);
        if (std.mem.indexOf(u8, line, m.silent) != null) return error.CommandFailed;
        if (m.behind and (starts(line, "gh release list ") or starts(line, "git ls-remote https://github.com/crane-casa/"))) return if (std.mem.indexOf(u8, line, "refs/heads/main") != null) std.fmt.allocPrint(m.a, "{s}\trefs/heads/main", .{m.main}) else "";
        if (starts(line, "git ls-remote ")) {
            const repo = argv[2]["https://github.com/".len .. argv[2].len - ".git".len];
            var out: std.ArrayList(u8) = .empty;
            for (argv[3..]) |ref| {
                const at = if (std.mem.eql(u8, ref, "refs/heads/main")) m.main else m.refs.get(try std.fmt.allocPrint(m.a, "{s} {s}", .{ repo, ref })) orelse continue;
                try out.print(m.a, "{s}\t{s}\n", .{ at, ref });
            }
            return std.mem.trim(u8, out.items, "\n");
        }
        if (starts(line, "gh run list ")) return m.runs;
        if (starts(line, "gh api repos/crane-casa/crane/milestones?")) return m.milestones;
        if (starts(line, "gh issue list ")) return m.issues;
        if (starts(line, "gh api repos/crane-casa/crane/commits?sha=gh-pages&path=performance/index.html")) return "5a0e\n5a0d";
        if (starts(line, "gh api repos/crane-casa/crane/commits?sha=gh-pages")) return m.pages;
        if (starts(line, "gh api repos/crane-casa/crane/commits?sha=" ++ commit)) return m.line;
        if (std.mem.indexOf(u8, line, "repos/crane-casa/crane/contents/build.zig.zon?ref=")) |i| return if (std.mem.endsWith(u8, line[i..], unnamed)) m.zon_unnamed else zonOf("9.8.7", "crane-1");
        if (starts(line, "gh api repos/crane-casa/crane/branches/9.8 ")) {
            if (m.refs.get("crane-casa/crane refs/heads/9.8") == null) return error.CommandFailed;
            return if (m.protected) "true" else "false";
        }
        if (starts(line, "curl ")) return if (std.mem.indexOf(u8, line, "/5a0d/") != null) m.performance_before else m.performance;
        if (starts(line, "gh api repos/crane-casa/crane/compare/")) {
            const both = argv[2]["repos/crane-casa/crane/compare/".len..];
            if (starts(both, commit ++ "...")) return if (std.mem.endsWith(u8, both, later)) "ahead" else "behind";
            try testing.expect(std.mem.endsWith(u8, both, "..." ++ commit));
            if (starts(both, "b1000000")) return "ahead\n2\nREADME.md\ndocs/a.md";
            if (starts(both, "c2000000")) return "ahead\n3\nREADME.md\nbuild.zig.zon\nsrc/a.zig";
            if (starts(both, "d3000000")) return "ahead\n2\nCHANGELOG.md\nbuild.zig.zon";
            if (starts(both, "e4000000")) return "diverged\n0";
            if (starts(both, "f5000000")) return "ahead\n300\ndocs/a.md";
            return error.CommandFailed;
        }
        if (starts(line, "gh release list ")) {
            var out: std.ArrayList(u8) = .empty;
            var it = m.releases.iterator();
            while (it.next()) |e| try out.print(m.a, "{s} {}\n", .{ e.key_ptr.*, e.value_ptr.draft });
            return std.mem.trim(u8, out.items, "\n");
        }
        if (starts(line, "gh release view ")) return std.mem.join(m.a, "\n", m.releases.get(argv[3]).?.files.items);
        if (starts(line, "gh release download deps-v9.8.7 ")) return "0f  N-V-y.tar.gz\n1f *curl-8.18.0-x.tar.gz";
        std.debug.print("nobody knows: {s}\n", .{line});
        return error.NoSuchCommand;
    }

    fn write(ctx: *anyopaque, argv: []const []const u8) anyerror![]const u8 {
        const m = of(ctx);
        if (m.stops_at) |n| if (m.wrote.items.len >= n) return error.CommandFailed;
        const line = try std.mem.join(m.a, " ", argv);
        try m.wrote.append(m.a, line);
        if (starts(line, "gh api repos/") and std.mem.endsWith(u8, argv[2], "/git/refs")) {
            const repo = argv[2]["repos/".len .. argv[2].len - "/git/refs".len];
            const name = argument(argv, "ref=");
            const at = argument(argv, "sha=");
            // An annotated tag is an object of its own, which names the commit.
            if (starts(at, "tag-of-")) {
                try m.refs.put(m.a, try std.fmt.allocPrint(m.a, "{s} {s}", .{ repo, name }), at);
                try m.refs.put(m.a, try std.fmt.allocPrint(m.a, "{s} {s}^{{}}", .{ repo, name }), at["tag-of-".len..]);
            } else try m.refs.put(m.a, try std.fmt.allocPrint(m.a, "{s} {s}", .{ repo, name }), at);
            return name;
        }
        if (starts(line, "gh api repos/crane-casa/crane/git/tags ")) return std.fmt.allocPrint(m.a, "tag-of-{s}", .{argument(argv, "object=")});
        if (starts(line, "gh release create ") or starts(line, "gh release upload ")) {
            const entry = try m.releases.getOrPut(m.a, argv[3]);
            if (!entry.found_existing) entry.value_ptr.* = .{};
            for (argv[4..]) |arg| {
                if (starts(arg, "--")) break;
                for (entry.value_ptr.files.items) |there| if (std.mem.eql(u8, there, std.fs.path.basename(arg))) return error.AlreadyThere;
                try entry.value_ptr.files.append(m.a, std.fs.path.basename(arg));
            }
            return "";
        }
        if (starts(line, "gh release edit ")) m.releases.getPtr(argv[3]).?.draft = false;
        if (starts(line, "gh api -X PATCH repos/crane-casa/crane/milestones/7 ")) m.milestones = "9.8\t7\tclosed\t0";
        if (starts(line, "gh api -X PUT repos/crane-casa/crane/branches/9.8/protection ")) m.protected = true;
        return "";
    }

    fn work(ctx: *anyopaque, w: steps.Work) anyerror!bool {
        const m = of(ctx);
        try m.worked.append(m.a, w);
        if (m.fails == w) return false;
        switch (w) {
            .packages => m.made = &packages,
            .release, .publish_built => {
                if (w == .release) try m.publish("v9.8.7", release.program_files);
                if (m.half and w == .release) return false;
                try m.publish("libcrane-v9.8.7", release.library_files);
            },
            .hosts, .rehearse, .check => {},
        }
        return true;
    }

    fn publish(m: *Model, name: []const u8, files: []const []const u8) !void {
        var p: Published = .{};
        try p.files.appendSlice(m.a, files);
        try m.releases.put(m.a, name, p);
    }

    fn made_(ctx: *anyopaque) anyerror![]const []const u8 {
        return of(ctx).made;
    }
    fn proof(ctx: *anyopaque, step: Step) anyerror!?[]const u8 {
        return of(ctx).proofs.get(step);
    }
    fn leave(ctx: *anyopaque, step: Step, text: []const u8) anyerror!void {
        of(ctx).proofs.set(step, text);
    }
    fn say(ctx: *anyopaque, line: []const u8) void {
        const m = of(ctx);
        m.said.appendSlice(m.a, line) catch @panic("OOM");
        m.said.append(m.a, '\n') catch @panic("OOM");
    }

    fn starts(line: []const u8, with: []const u8) bool {
        return std.mem.startsWith(u8, line, with);
    }
    fn argument(argv: []const []const u8, name: []const u8) []const u8 {
        for (argv) |arg| if (starts(arg, name)) return arg[name.len..];
        return "";
    }

    /// The proofs of all steps before `step`, as a run that went well left
    /// them, and the names that it gave the commit.
    fn before(m: *Model, step: Step) void {
        for (std.enums.values(Step)) |s| {
            if (s == step) return;
            m.proofs.set(s, "commit " ++ commit ++ "\n");
            if (s == .tag) for ([_][]const u8{ "refs/heads/9.8", "refs/tags/v9.8.7" }) |ref| m.refs.put(m.a, std.fmt.allocPrint(m.a, "crane-casa/crane {s}", .{ref}) catch @panic("OOM"), commit) catch @panic("OOM");
        }
    }

    fn run(m: *Model, step: Step, go: steps.Go) !u8 {
        return steps.run(m.world(), m.a, release, step, go);
    }

    fn expectSaid(m: *Model, text: []const u8) !void {
        if (std.mem.indexOf(u8, m.said.items, text) != null) return;
        std.debug.print("not said: {s}\nbut:\n{s}\n", .{ text, m.said.items });
        return error.NotSaid;
    }

    fn expectWrote(m: *Model, lines: []const []const u8) !void {
        errdefer for (m.wrote.items) |l| std.debug.print("wrote: {s}\n", .{l});
        try testing.expectEqual(lines.len, m.wrote.items.len);
        for (lines, m.wrote.items) |want, got| try testing.expectEqualStrings(want, got);
    }
};

/// All that a release writes to GitHub itself, in its order. The releases'
/// files are the work of the release tool's own run.
const all_writes = [_][]const u8{
    "gh api repos/crane-casa/curl/git/refs -f ref=refs/tags/crane-9.8.7 -f sha=1111111111111111111111111111111111111111 -q .ref",
    "gh api repos/crane-casa/zlib/git/refs -f ref=refs/tags/crane-9.8.7 -f sha=2222222222222222222222222222222222222222 -q .ref",
    "gh release create deps-v9.8.7 /made/curl-8.18.0-x.tar.gz /made/N-V-y.tar.gz /made/SHA256SUMS --repo crane-casa/crane --target " ++ commit ++ " --title Crane 9.8.7 dependencies --latest=false --notes The packages that Crane 9.8.7's build fetches, one for each content hash, for a build after an address is gone: copy them unchanged into $ZIG_GLOBAL_CACHE_DIR/p/, and never `zig fetch` one, which stores it one directory too deep (docs/releasing.md).",
    "gh api repos/crane-casa/crane/git/refs -f ref=refs/heads/9.8 -f sha=" ++ commit ++ " -q .ref",
    "gh api repos/crane-casa/crane/git/tags -f tag=v9.8.7 -f message=Crane 9.8.7 -f object=" ++ commit ++ " -f type=commit -q .sha",
    "gh api repos/crane-casa/crane/git/refs -f ref=refs/tags/v9.8.7 -f sha=tag-of-" ++ commit ++ " -q .ref",
    "gh api -X PATCH repos/crane-casa/crane/milestones/7 -f state=closed -q .state",
    "gh api -X PUT repos/crane-casa/crane/branches/9.8/protection -F required_status_checks=null -F enforce_admins=true -F required_pull_request_reviews[required_approving_review_count]=0 -F restrictions=null -F allow_force_pushes=false -F allow_deletions=false -q .url",
};

test "a release goes through its steps in their order, each leaves its proof, and nothing is left to do" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    for (std.enums.values(Step)) |step| {
        errdefer std.debug.print("{t}:\n{s}", .{ step, m.said.items });
        try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
        try testing.expect(std.mem.startsWith(u8, m.proofs.get(step).?, "commit " ++ commit ++ "\n"));
    }
    try m.expectWrote(&all_writes);
    try testing.expectEqualSlices(steps.Work, &.{ .packages, .hosts, .rehearse, .release, .check }, m.worked.items);
    try testing.expectEqual(@as(u8, 0), try steps.survey(m.world(), m.a, release));
    // Once more, each: done, and nothing is written or worked again.
    for (std.enums.values(Step)) |step| try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
    try m.expectWrote(&all_writes);
    try testing.expectEqual(@as(usize, 5), m.worked.items.len);
}

test "a run that stops at any write goes on where it stopped: in the end each thing was written once" {
    for (0..all_writes.len) |n| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator(), .stops_at = n };
        errdefer std.debug.print("stopped at write {d}:\n{s}", .{ n, m.said.items });
        var stopped = false;
        for (std.enums.values(Step)) |step| {
            if (try m.run(step, told(step)) == 0) continue;
            try testing.expect(!stopped);
            stopped = true;
            try testing.expect(m.proofs.get(step) == null);
            try m.expectSaid("stopped. Started again, it goes on with what is missing");
            m.stops_at = null;
            try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
        }
        try testing.expect(stopped);
        // The object of a tag that never got its name is made once more: nobody
        // sees it, and GitHub drops it.
        if (n == 5) {
            try testing.expectEqualStrings(all_writes[4], m.wrote.orderedRemove(5));
        }
        try m.expectWrote(&all_writes);
    }
}

test "a step is refused without the proof of each one before it" {
    for (std.enums.values(Step)) |missing| for (std.enums.values(Step)) |step| {
        if (@backingInt(step) <= @backingInt(missing)) continue;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator() };
        m.before(step);
        m.proofs.set(missing, null);
        try testing.expectEqual(@as(u8, 1), try m.run(step, told(step)));
        try m.expectSaid(try std.fmt.allocPrint(m.a, "{t}: refused: `{t}` comes first and has left no proof", .{ step, missing }));
        try m.expectWrote(&.{});
        try testing.expectEqual(@as(usize, 0), m.worked.items.len);
    };
}

test "a proof of an earlier commit counts when nothing but documents differs, and that of the pages for its own commit alone" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    m.before(.forks);
    m.proofs.set(.green, "commit " ++ measured ++ "\n");
    try testing.expectEqual(@as(u8, 0), try m.run(.forks, .yes));

    m.proofs.set(.green, "commit " ++ older ++ "\n");
    try testing.expectEqual(@as(u8, 1), try m.run(.forks, .yes));
    try m.expectSaid("forks: refused: the proof of `green` is of other code: of c20000000, and src/a.zig differs");

    // The commit that gives build.zig.zon the release's version changes no code.
    m.proofs.set(.forks, null);
    m.proofs.set(.green, "commit " ++ unnamed ++ "\n");
    try testing.expectEqual(@as(u8, 0), try m.run(.forks, .yes));

    m.before(.tag);
    m.proofs.set(.numbers, "commit " ++ measured ++ "\n");
    try testing.expectEqual(@as(u8, 1), try m.run(.tag, .{ .sure = commit }));
    try m.expectSaid("tag: refused: the proof of `numbers` is of other code: of b10000000");

    // Nobody says what lies between: then it is not known to count.
    m.before(.forks);
    m.proofs.set(.green, "commit 9999999999999999999999999999999999999999\n");
    try testing.expectEqual(@as(u8, 1), try m.run(.forks, .yes));
    try m.expectSaid("forks: cannot tell whether the proof of `green` still stands: no answer to `gh api repos/crane-casa/crane/compare/9999");
}

test "without --go a step writes nothing, and says each thing that it would write" {
    for ([_]Step{ .forks, .mirror, .rehearsal, .tag, .release, .after }) |step| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator() };
        m.before(step);
        errdefer std.debug.print("{s}", .{m.said.items});
        try testing.expectEqual(@as(u8, 1), try m.run(step, .no));
        try m.expectWrote(&.{});
        for (m.worked.items) |w| try testing.expect(w == .packages);
        try testing.expect(m.proofs.get(step) == null);
        try m.expectSaid("would do: ");
        try m.expectSaid(if (step.publishes()) "Nothing was written. It goes with the commit repeated: --go=" ++ commit else "nothing was written. It goes with --go");
        for (all_writes) |line| if (step == .forks and std.mem.indexOf(u8, line, "refs/tags/crane-") != null) try m.expectSaid(line);
    }
    // What only reads, or stays on this host, needs no word.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    for ([_]Step{ .green, .hosts, .numbers, .check }) |step| {
        m.before(step);
        try testing.expectEqual(@as(u8, 0), try m.run(step, .no));
    }
}

test "what makes the version public wants the commit repeated, and says what it makes public" {
    for ([_]Step{ .tag, .release }) |step| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator() };
        m.before(step);
        try testing.expectEqual(@as(u8, 1), try m.run(step, .yes));
        try m.expectSaid("this makes Crane 9.8.7 public, from " ++ commit ++ ".");
        try testing.expectEqual(@as(u8, 1), try m.run(step, .{ .sure = measured }));
        try m.expectSaid("refused: --go=" ++ measured ++ " names another commit than " ++ commit);
        try m.expectWrote(&.{});
        try testing.expectEqual(@as(usize, 0), m.worked.items.len);
        try testing.expectEqual(@as(u8, 0), try m.run(step, .{ .sure = commit }));
    }
}

const Case = struct { name: []const u8, change: *const fn (m: *Model, r: *Release) void, says: []const u8 };

fn expectRefusals(step: Step, cases: []const Case) !void {
    for (cases) |case| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator() };
        m.before(step);
        var r = release;
        case.change(&m, &r);
        errdefer std.debug.print("{s}:\n{s}", .{ case.name, m.said.items });
        try testing.expectEqual(@as(u8, 1), try steps.run(m.world(), m.a, r, step, told(step)));
        try m.expectSaid(case.says);
        try testing.expect(m.proofs.get(step) == null);
        try m.expectWrote(&.{});
    }
}

test "no release begins while main is not green, while an issue of the version is open, or with a profile of other code" {
    try expectRefusals(.green, &.{
        .{ .name = "a commit that is not main's", .says = "refused: a200f851b is no commit of main, which is at c20000000, and GitHub has no branch 9.8", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.main = older;
            }
        }.f },
        .{ .name = "the version's branch is elsewhere", .says = "refused: the branch 9.8 is at b10000000, not at a200f851b", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.refs.put(m.a, "crane-casa/crane refs/heads/9.8", measured) catch @panic("OOM");
            }
        }.f },
        .{ .name = "a failed run", .says = "refused: the tests ended with \"failure\" at a200f851b", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.runs = commit ++ " completed failure\n" ++ measured ++ " completed success";
            }
        }.f },
        .{ .name = "a failed run of the same code", .says = "refused: the tests ended with \"failure\" at b10000000", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.runs = commit ++ " queued \n" ++ commit ++ " completed cancelled\n" ++ measured ++ " completed failure";
            }
        }.f },
        .{ .name = "a run of other code", .says = "refused: no run of the tests has ended that is of the code of a200f851b: the one before is of c20000000, and src/a.zig differs", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.runs = commit ++ " in_progress \n" ++ older ++ " completed success";
            }
        }.f },
        .{ .name = "a run of what main has got since", .says = "refused: no run of the tests has ended that is of the code of a200f851b", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.main = later;
                m.runs = later ++ " completed success\n" ++ commit ++ " in_progress ";
            }
        }.f },
        .{ .name = "another package beside the version", .says = "refused: no run of the tests has ended that is of the code of a200f851b: the one before is of d30000000, and build.zig.zon differs in more than the version", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.runs = unnamed ++ " completed success";
                m.zon_unnamed = zonOf("9.8.7-dev", "crane-0");
            }
        }.f },
        .{ .name = "open issues", .says = "refused: open issues of 9.8: 2. Each is closed, or has another milestone, before a release\ngreen: refused: #12 [crash] A page ends the browser\ngreen: refused: #7 [docs] A page is out of date\n", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.milestones = "9.8\t7\topen\t2";
                m.issues = "#12 [crash] A page ends the browser\n#7 [docs] A page is out of date";
            }
        }.f },
        .{ .name = "no such milestone, which has no open issue either", .says = "refused: GitHub has no milestone 9.8", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.milestones = "9.7\t6\tclosed\t0";
            }
        }.f },
        .{ .name = "the version, the changelog", .says = "refused: CHANGELOG.md has no section [9.8.7]", .change = struct {
            fn f(_: *Model, r: *Release) void {
                r.problems = &.{"CHANGELOG.md has no section [9.8.7]"};
            }
        }.f },
        .{ .name = "an old profile", .says = "refused: the counted profile was recorded at c20000000, and since then src/a.zig differs", .change = struct {
            fn f(_: *Model, r: *Release) void {
                r.profile_commit = older;
            }
        }.f },
        .{ .name = "a profile of nobody knows what", .says = "refused: the counted profile that build.zig.zon pins does not say which commit it was recorded on", .change = struct {
            fn f(_: *Model, r: *Release) void {
                r.profile_commit = null;
            }
        }.f },
        .{ .name = "a profile of another branch", .says = "refused: the counted profile was recorded at e40000000, and since then it does not come before this one", .change = struct {
            fn f(_: *Model, r: *Release) void {
                r.profile_commit = "e400000000000000000000000000000000000000";
            }
        }.f },
        .{ .name = "more than GitHub compares", .says = "refused: the counted profile was recorded at f50000000, and since then 300 files or more differ", .change = struct {
            fn f(_: *Model, r: *Release) void {
                r.profile_commit = "f500000000000000000000000000000000000000";
            }
        }.f },
    });
    // The commit that pins the profile changes build.zig.zon.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    var r = release;
    r.profile_commit = "d300000000000000000000000000000000000000";
    try testing.expectEqual(@as(u8, 0), try steps.run(m.world(), m.a, r, .green, .no));
}

test "the pages wait for the numbers of this very code, and for the last thing to fill in" {
    try expectRefusals(.numbers, &.{
        .{ .name = "a placeholder", .says = "refused: still to be filled in: README.md:30: {{GEN_PASSED}}", .change = struct {
            fn f(_: *Model, r: *Release) void {
                r.placeholders = &.{"README.md:30: {{GEN_PASSED}}"};
            }
        }.f },
        .{ .name = "web tests of other code", .says = "refused: the newest web test generation of this release is of c20000000, and build.zig.zon differs", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.pages = "results: generation 301, Crane c200000000\nresults: generation 300, Crane b100000000";
            }
        }.f },
        // What stands beside a version was measured of it: there the version's line is no exception (the user, 2026-12-15).
        .{ .name = "web tests of the same code under another version", .says = "refused: the newest web test generation of this release is of d30000000, and build.zig.zon differs", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.pages = "results: generation 301, Crane d30000000";
                m.performance = "<code>d3000000000</code>";
            }
        }.f },
        .{ .name = "no round of it", .says = "refused: the performance page has had no round of b10000000, which the web tests were run at", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.performance = "<code>c2000000000</code> <code>0b1000000000</code>";
            }
        }.f },
        .{ .name = "no generation", .says = "refused: no web test generation is published of a200f851b or a commit before it", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.pages = "performance: round 40L (2026-12-31)";
            }
        }.f },
        .{ .name = "a generation of what main has got since", .says = "refused: no web test generation is published of a200f851b or a commit before it", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.pages = "results: generation 302, Crane a90000000";
            }
        }.f },
        .{ .name = "a commit that is not main's", .says = "refused: a200f851b is no commit of main, which is at c20000000", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.main = older;
            }
        }.f },
    });
}

test "main goes on with the next version, and a release of the commit that it left behind is made to its end" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // Main's own runs, generation and round are newer, and of other code.
    var m: Model = .{
        .a = arena.allocator(),
        .main = later,
        .runs = later ++ " completed failure\n" ++ commit ++ " in_progress \n" ++ measured ++ " completed success",
        .pages = "performance: round 41L (2027-01-01)\nresults: generation 301, Crane a90000000\nresults: generation 300, Crane b100000000",
        .performance = "<code>a9000000000</code>",
        .performance_before = "<code>b1000000000</code>",
    };
    errdefer std.debug.print("{s}", .{m.said.items});
    for (std.enums.values(Step)) |step| try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
    try m.expectWrote(&all_writes);
}

test "a version that has its branch is released from the branch's head, whatever main is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // The version's commit was made on the branch: main has never had it.
    var m: Model = .{ .a = arena.allocator(), .main = older };
    m.refs.put(m.a, "crane-casa/crane refs/heads/9.8", commit) catch @panic("OOM");
    errdefer std.debug.print("{s}", .{m.said.items});
    for (std.enums.values(Step)) |step| try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
    for (m.wrote.items) |line| try testing.expect(std.mem.indexOf(u8, line, "refs/heads/") == null);
}

test "a run of the tests counts for the commit that gives the same code its version" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator(), .runs = commit ++ " queued \n" ++ unnamed ++ " completed success" };
    errdefer std.debug.print("{s}", .{m.said.items});
    try testing.expectEqual(@as(u8, 0), try m.run(.green, .no));
}

test "two texts of build.zig.zon are the same but for the version, or they are not" {
    const text = zonOf("9.8.7", "crane-1");
    try testing.expect(steps.sameButVersion(text, text));
    try testing.expect(steps.sameButVersion(text, zonOf("9.8.7-dev", "crane-1")));
    // A package, the least Zig, a version that is no value of its own field.
    try testing.expect(!steps.sameButVersion(text, zonOf("9.8.7", "crane-2")));
    try testing.expect(!steps.sameButVersion(text, zonOf("9.8.7-dev", "crane-2")));
    for ([_][2][]const u8{
        .{ "\"0.17.0\"", "\"0.17.1\"" },
        .{ "\n    .version = ", "\n    .version  = " },
        .{ "\"9.8.7\"", "\"9.8.7" },
        .{ "    .version = \"9.8.7\",\n", "" },
        .{ "    .version = ", "        .version = " },
    }) |change| {
        const other = try std.mem.replaceOwned(u8, testing.allocator, text, change[0], change[1]);
        defer testing.allocator.free(other);
        try testing.expect(!std.mem.eql(u8, text, other));
        try testing.expect(!steps.sameButVersion(text, other));
    }
}

test "the version is not made public when an issue was opened or the tests broke since the first step" {
    try expectRefusals(.tag, &.{
        .{ .name = "an issue", .says = "refused: #12 [crash] A page ends the browser", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.milestones = "9.8\t7\topen\t1";
                m.issues = "#12 [crash] A page ends the browser";
            }
        }.f },
        .{ .name = "a failed run", .says = "refused: the tests ended with \"failure\"", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.runs = commit ++ " completed failure";
            }
        }.f },
    });
}

test "a name that stands at another commit stops the step: nothing is moved" {
    try expectRefusals(.forks, &.{.{ .name = "a tag of a fork", .says = "refused: refs/tags/crane-9.8.7 of crane-casa/zlib stands at 111111111, not at 222222222", .change = struct {
        fn f(m: *Model, _: *Release) void {
            m.refs.put(m.a, "crane-casa/zlib refs/tags/crane-9.8.7", forks[0].commit) catch @panic("OOM");
        }
    }.f }});
    try expectRefusals(.forks, &.{.{ .name = "a repository that is not ours", .says = "refused: someone/curl is pinned by a commit and is not of crane-casa: no tag of ours can keep it", .change = struct {
        fn f(_: *Model, r: *Release) void {
            r.forks = &.{.{ .owner = "someone", .name = "curl", .commit = commit }};
        }
    }.f }});
    try expectRefusals(.tag, &.{
        .{ .name = "the branch", .says = "refused: the branch 9.8 is at c20000000, not at a200f851b", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.refs.put(m.a, "crane-casa/crane refs/heads/9.8", older) catch @panic("OOM");
            }
        }.f },
        .{ .name = "an annotated tag, whose own name is another", .says = "refused: refs/tags/v9.8.7 of crane-casa/crane stands at c20000000, not at a200f851b", .change = struct {
            fn f(m: *Model, _: *Release) void {
                m.refs.put(m.a, "crane-casa/crane refs/tags/v9.8.7", "7777777777777777777777777777777777777777") catch @panic("OOM");
                m.refs.put(m.a, "crane-casa/crane refs/tags/v9.8.7^{}", older) catch @panic("OOM");
            }
        }.f },
    });
}

test "what GitHub does not answer is not known: no step is done by it, and none begins to write" {
    const asked = [_]struct { step: Step, silent: []const u8 }{
        .{ .step = .green, .silent = "git ls-remote" },
        .{ .step = .green, .silent = "gh run list" },
        .{ .step = .green, .silent = "/milestones?" },
        .{ .step = .green, .silent = "/compare/" },
        .{ .step = .green, .silent = "commits?sha=" ++ commit },
        .{ .step = .forks, .silent = "crane-casa/zlib.git" },
        .{ .step = .mirror, .silent = "gh release list" },
        .{ .step = .numbers, .silent = "sha=gh-pages" },
        .{ .step = .numbers, .silent = "curl " },
        .{ .step = .tag, .silent = "refs/tags/v9.8.7" },
        .{ .step = .tag, .silent = "gh run list" },
        .{ .step = .release, .silent = "gh release list" },
        .{ .step = .after, .silent = "/branches/9.8" },
    };
    for (asked) |q| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator(), .silent = q.silent };
        m.before(q.step);
        errdefer std.debug.print("{t}, no answer to {s}:\n{s}", .{ q.step, q.silent, m.said.items });
        try testing.expectEqual(@as(u8, 1), try m.run(q.step, told(q.step)));
        try m.expectSaid(try std.fmt.allocPrint(m.a, "{t}: cannot tell: no answer to `", .{q.step}));
        try testing.expect(m.proofs.get(q.step) == null);
        try m.expectWrote(&.{});
        m.said.clearRetainingCapacity();
        try testing.expectEqual(@as(u8, 1), try steps.survey(m.world(), m.a, release));
        try m.expectSaid(try std.fmt.allocPrint(m.a, "{t}: cannot tell: no answer to `", .{q.step}));
    }
}

test "where every step stands, in a release that has just begun: nothing is written, worked or proved" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    var r = release;
    r.placeholders = &.{ "README.md:30: {{GEN_PASSED}}", "docs/install.md:5: {{RELEASE_DATE}}" };
    try testing.expectEqual(@as(u8, 1), try steps.survey(m.world(), m.a, r));
    try testing.expectEqualStrings(
        \\green: done
        \\forks: to do
        \\  gives crane-casa/curl the tag crane-9.8.7 at 111111111
        \\  gives crane-casa/zlib the tag crane-9.8.7 at 222222222
        \\mirror: to do
        \\  fetches every package of the build, and checks each one's hash
        \\hosts: to do
        \\  checks the engine's archives on both hosts, and that the Mac can sign
        \\rehearsal: to do
        \\  builds, signs and checks the whole release on both hosts, for about an hour, and publishes nothing
        \\numbers: not yet:
        \\  still to be filled in: README.md:30: {{GEN_PASSED}}
        \\  still to be filled in: docs/install.md:5: {{RELEASE_DATE}}
        \\tag: to do
        \\  makes the branch 9.8 at a200f851bbbdb9b23233dedc494d0f7da7bbcf1d
        \\  makes the tag v9.8.7 of a200f851bbbdb9b23233dedc494d0f7da7bbcf1d, "Crane 9.8.7"
        \\  puts it on GitHub
        \\release: to do
        \\  builds, signs, checks and publishes the program's and the library's releases, in about an hour
        \\check: to do
        \\  installs and runs what was published, on hosts that have nothing of it
        \\after: not yet:
        \\  there is no branch 9.8: `tag` makes it
        \\
    , m.said.items);
    try m.expectWrote(&.{});
    try testing.expectEqual(@as(usize, 0), m.worked.items.len);
    for (std.enums.values(Step)) |step| try testing.expect(m.proofs.get(step) == null);
}

test "what stands in the way of several steps is said once" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator(), .milestones = "9.8\t7\topen\t1", .issues = "#12 [crash] A page ends the browser" };
    var r = release;
    r.placeholders = &.{"README.md:30: {{GEN_PASSED}}"};
    try testing.expectEqual(@as(u8, 1), try steps.survey(m.world(), m.a, r));
    try m.expectSaid(
        \\green: not yet:
        \\  open issues of 9.8: 1. Each is closed, or has another milestone, before a release
        \\  #12 [crash] A page ends the browser
        \\forks: to do
    );
    try m.expectSaid("numbers: not yet, for what is said above, and:\n  still to be filled in: README.md:30: {{GEN_PASSED}}\ntag: not yet, for what is said above\nrelease: to do\n");
}

test "a version that is out stays done when main and its branch go on" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    for (std.enums.values(Step)) |step| try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
    m.main = older;
    m.runs = older ++ " completed failure";
    m.refs.put(m.a, "crane-casa/crane refs/heads/9.8", older) catch @panic("OOM");
    errdefer std.debug.print("{s}", .{m.said.items});
    try testing.expectEqual(@as(u8, 0), try steps.survey(m.world(), m.a, release));
}

test "a release that stopped between the program and the library is published to its end from what was built, and never built again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator(), .half = true };
    m.before(.release);
    try testing.expectEqual(@as(u8, 1), try m.run(.release, .{ .sure = commit }));
    // On a host that does not have the files.
    try testing.expectEqual(@as(u8, 1), try m.run(.release, .{ .sure = commit }));
    try m.expectSaid("refused: a part of the release is published, and this host does not have the files of its build");
    var r = release;
    r.built = true;
    try testing.expectEqual(@as(u8, 0), try steps.run(m.world(), m.a, r, .release, .{ .sure = commit }));
    try testing.expectEqualSlices(steps.Work, &.{ .release, .publish_built }, m.worked.items);

    // A release is whole with all its files, and when somebody can see it.
    m.releases.getPtr("libcrane-v9.8.7").?.draft = true;
    try testing.expect(try steps.look(m.world(), m.a, r, .release) == .missing);
    m.releases.getPtr("libcrane-v9.8.7").?.draft = false;
    _ = m.releases.getPtr("v9.8.7").?.files.pop();
    try testing.expect(try steps.look(m.world(), m.a, r, .release) == .missing);
}

test "the packages' release: one of other pins is refused, and one that was begun gets what it lacks and no more" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    m.before(.mirror);
    try m.publish("deps-v9.8.7", &.{"N-V-y.tar.gz"});
    m.releases.getPtr("deps-v9.8.7").?.draft = true;
    try testing.expectEqual(@as(u8, 0), try m.run(.mirror, .yes));
    try m.expectWrote(&.{
        "gh release upload deps-v9.8.7 /made/curl-8.18.0-x.tar.gz /made/SHA256SUMS --repo crane-casa/crane",
        "gh release edit deps-v9.8.7 --repo crane-casa/crane --draft=false --latest=false",
    });
    try testing.expectEqualSlices(steps.Work, &.{.packages}, m.worked.items);

    var r = release;
    r.packages = &.{ "curl-8.18.0-x", "zlib-9-z" };
    try testing.expectEqual(@as(u8, 1), try steps.run(m.world(), m.a, r, .mirror, .yes));
    try m.expectSaid("mirror: refused: deps-v9.8.7 does not have the package zlib-9-z that build.zig.zon names: it was made of other pins");
}

test "what was written and does not show yet is not written again, and no release is built twice" {
    for ([_]Step{ .forks, .tag, .release }) |step| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator(), .behind = true };
        m.before(step);
        try testing.expectEqual(@as(u8, 1), try m.run(step, told(step)));
        try m.expectSaid("not done: GitHub does not show yet what was written. Start it again in a moment");
        try testing.expect(m.proofs.get(step) == null);
        const wrote = m.wrote.items.len;
        const worked = m.worked.items.len;
        try testing.expectEqual(@as(usize, if (step == .release) 1 else 0), worked);
        m.behind = false;
        try testing.expectEqual(@as(u8, 0), try m.run(step, told(step)));
        try testing.expectEqual(wrote, m.wrote.items.len);
        try testing.expectEqual(worked, m.worked.items.len);
    }
}

test "a work that fails leaves no proof" {
    for ([_]struct { step: Step, work: steps.Work }{ .{ .step = .mirror, .work = .packages }, .{ .step = .hosts, .work = .hosts }, .{ .step = .rehearsal, .work = .rehearse }, .{ .step = .check, .work = .check } }) |case| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var m: Model = .{ .a = arena.allocator(), .fails = case.work };
        m.before(case.step);
        try testing.expectEqual(@as(u8, 1), try m.run(case.step, .yes));
        try testing.expect(m.proofs.get(case.step) == null);
        try m.expectWrote(&.{});
    }
}

/// The one package of others that is pinned by a commit: ECMA-262's own tests,
/// which no release is built from (GitHub #1355).
const theirs = "tc39/test262";

test "ECMA-262's own tests get no tag, since they are of others and in no release, and hold none up" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var m: Model = .{ .a = arena.allocator() };
    m.before(.forks);
    var r = release;
    r.forks = &.{ forks[0], .{ .owner = "tc39", .name = "test262", .commit = measured }, forks[1] };
    errdefer std.debug.print("{s}", .{m.said.items});
    try testing.expectEqual(@as(u8, 0), try steps.run(m.world(), m.a, r, .forks, .yes));
    try m.expectSaid("forks: done: curl, " ++ theirs ++ " (theirs: no tag, and a copy in the mirror), zlib\n");
    for ([_][]const u8{ "curl", "zlib" }) |name|
        try testing.expect(m.refs.contains(try std.fmt.allocPrint(m.a, "crane-casa/{s} refs/tags/crane-9.8.7", .{name})));
    try testing.expectEqual(@as(usize, 2), m.refs.count());
}

test "the forks and the packages of this repository's own build.zig.zon" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const zon = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixtures.zon, a, .limited(16 << 20));
    const own = try steps.pinnedForks(a, zon);
    // Whatever is pinned by a commit needs a tag that keeps it, and only one of
    // our own repositories can get it. A second package of others is asked about
    // here: what a release is built from has a fork of ours.
    try testing.expectEqual(std.mem.count(u8, zon, ".url = \"git+"), own.len);
    var ours: usize = 0;
    for (own) |fork| {
        try testing.expect(steps.isCommit(fork.commit));
        try testing.expect(std.mem.indexOfAny(u8, fork.name, "/#.") == null);
        if (std.mem.eql(u8, theirs, try std.fmt.allocPrint(a, "{s}/{s}", .{ fork.owner, fork.name }))) continue;
        try testing.expectEqualStrings("crane-casa", fork.owner);
        ours += 1;
    }
    try testing.expect(ours >= 3);
    const hashes = try steps.pinnedPackages(a, zon);
    try testing.expectEqual(std.mem.count(u8, zon, "\n            .hash = \""), hashes.len);
    for (hashes) |hash| try testing.expect(hash.len > 20);
    try testing.expectError(error.NoCommit, steps.pinnedForks(a, "  .url = \"git+https://github.com/crane-casa/curl#main\",\n"));
    try testing.expectError(error.NotOnGitHub, steps.pinnedForks(a, "  .url = \"git+https://example.com/curl#" ++ commit ++ "\",\n"));
    const others = try steps.pinnedForks(a, "  .url = \"git+https://github.com/someone/curl.git#" ++ commit ++ "\",\n  // git+https://github.com/crane-casa/a#b\n");
    try testing.expectEqualDeep(@as([]const steps.Fork, &.{.{ .owner = "someone", .name = "curl", .commit = commit }}), others);
}

test "a counted profile says which commit it was recorded on" {
    try testing.expectEqualStrings(commit, steps.profileCommit("counted profile 1\ntarget: x86_64-linux\ncommit: " ++ commit ++ "\n\n0 a\n").?);
    try testing.expect(steps.profileCommit("counted profile 1\ncommit: a200f851b\n") == null);
    try testing.expect(steps.profileCommit("a\nb\nc\nd\ne\nf\ng\nh\ncommit: " ++ commit ++ "\n") == null);
}

test "docs/releasing.md names the command of each step, in their order" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixtures.releasing, a, .limited(16 << 20));
    var at: usize = 0;
    for (std.enums.values(Step)) |step| {
        const name = try std.fmt.allocPrint(a, "`step {t}`", .{step});
        at = std.mem.indexOfPos(u8, page, at, name) orelse {
            std.debug.print("not there, or not in its place: {s}\n", .{name});
            return error.NotInThePage;
        };
    }
}
