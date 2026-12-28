//! A release's steps in their order (docs/releasing.md "The release, step by
//! step"; GitHub #1506): which is done, what is missing, and what makes it.
//!
//! A step looks at the world first - GitHub and the two build hosts - and never
//! at what it did before. So one that stopped half way goes on with what is
//! missing when it is started again, and nothing that is there already is made
//! once more or replaced. What it would write it says, and writes it only when
//! it is told to (`Go`).
//!
//! A step that is done leaves its proof, for the commit that is released, and a
//! step is refused without the proofs of all before it. The numbers of a release
//! are measured last and go into its pages, so the released commit is not the
//! one on which the first steps were done: their proofs count for it when
//! nothing but documents differs, and the line of build.zig.zon that says the
//! version (`Difference`; tools/docs_paths.zig, the rule by which merge_gate's
//! evidence stands). What the pages say is measured of the released commit
//! itself, and there that line is no exception (`numbers`; the user,
//! 2026-12-15).
//!
//! The released commit is one of main's, or the head of the version's own
//! branch, `9.8`, which began at one: main goes on meanwhile (`stands`; GitHub
//! #2009).
//!
//! What GitHub does not answer is not known (`Found.unknown`), and never done.
//!
//! No command here carries a token: `gh` and `git` have their own. What a
//! failed one wrote is not shown either.
//!
//! std and tools/docs_paths.zig only. tools/release/main.zig is the world
//! (`World`); tests/release/steps_test.zig has one of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const isDocsPath = @import("docs_paths").isDocsPath;

pub const Step = enum {
    green,
    forks,
    mirror,
    hosts,
    rehearsal,
    numbers,
    tag,
    release,
    check,
    after,

    /// What is true when it is done.
    pub fn says(step: Step) []const u8 {
        return switch (step) {
            .green => "the commit is main's or its branch's head, its tests are green, and no issue of the version is open",
            .forks => "every fork that the build or the tests pin has the version's tag",
            .mirror => "every package of the build is kept in a release of its own",
            .hosts => "both build hosts have what the builds need, and the Mac can sign",
            .rehearsal => "the whole release was built, signed and checked, and nothing published",
            .numbers => "the pages have the numbers that were measured of this code, and nothing is left to fill in",
            .tag => "the version's branch and its tag are there",
            .release => "the program's and the library's releases are published, with all their files",
            .check => "what was published installs, runs and is signed, where nothing of Crane was before",
            .after => "the milestone is closed and the branch is protected",
        };
    }

    /// Whether it makes the version public. Only the person who decides on a
    /// release says that it goes, for this version and this commit: such a step
    /// wants the commit repeated (`Go.sure`).
    pub fn publishes(step: Step) bool {
        return step == .tag or step == .release;
    }

    /// Whether its proof for an earlier commit counts for a later one that
    /// differs in documents and the version's line alone. The steps from
    /// `numbers` on are about those documents, or about the one commit that the
    /// tag names.
    fn standsAcrossDocuments(step: Step) bool {
        return @backingInt(step) < @backingInt(Step.numbers);
    }
};

/// A step's work that is no one command: the tool's own, or a host's.
pub const Work = enum {
    /// Every package of the build, fetched into an empty cache, each with its
    /// own hash, and found again without the network. They stay beside the
    /// proofs, and their SHA256SUMS is written last.
    packages,
    /// The sums of the engine's archives on both hosts, and whether the Mac can
    /// sign.
    hosts,
    /// The whole release, `--dry-run`.
    rehearse,
    /// The release: built, signed, checked, published.
    release,
    /// What a run built and could not publish to its end.
    publish_built,
    /// The checks of what was published.
    check,

    fn says(work: Work) []const u8 {
        return switch (work) {
            .packages => "fetches every package of the build, and checks each one's hash",
            .hosts => "checks the engine's archives on both hosts, and that the Mac can sign",
            .rehearse => "builds, signs and checks the whole release on both hosts, for about an hour, and publishes nothing",
            .release => "builds, signs, checks and publishes the program's and the library's releases, in about an hour",
            .publish_built => "publishes the files that are built already, those that are missing alone",
            .check => "installs and runs what was published, on hosts that have nothing of it",
        };
    }

    /// Whether it needs to be told to go: it takes both hosts, or publishes.
    fn wantsGo(work: Work) bool {
        return switch (work) {
            .packages, .hosts, .check => false,
            .rehearse, .release, .publish_built => true,
        };
    }
};

/// One thing that a step does to get done.
pub const Act = union(enum) {
    /// A command that writes to GitHub. An argument with `answer` in it gets
    /// what the command before it answered.
    write: struct { does: []const u8, argv: []const []const u8 },
    work: Work,

    pub const answer = "{answer}";

    fn wantsGo(act: Act) bool {
        return switch (act) {
            .write => true,
            .work => |w| w.wantsGo(),
        };
    }
};

/// What a step sees when it looks.
pub const Found = union(enum) {
    /// All of it is there.
    done: []const u8,
    /// What is missing, as what makes it.
    missing: []const Act,
    /// Why it cannot be done now, a line for each reason.
    refused: []const []const u8,
    /// The command that nobody answered.
    unknown: []const u8,
};

pub const World = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// What a command that only reads answered, trimmed. Any error: it did
        /// not answer.
        read: *const fn (ctx: *anyopaque, argv: []const []const u8) anyerror![]const u8,
        /// Runs a command that writes, and gives its answer, trimmed.
        write: *const fn (ctx: *anyopaque, argv: []const []const u8) anyerror![]const u8,
        /// Does a work, to its end. False: it failed, and the log says how.
        work: *const fn (ctx: *anyopaque, work: Work) anyerror!bool,
        /// The files that `Work.packages` made, SHA256SUMS among them, each
        /// with its whole path. None before it is done.
        packages: *const fn (ctx: *anyopaque) anyerror![]const []const u8,
        /// What `step` left as its proof, or null.
        proof: *const fn (ctx: *anyopaque, step: Step) anyerror!?[]const u8,
        leave: *const fn (ctx: *anyopaque, step: Step, text: []const u8) anyerror!void,
        say: *const fn (ctx: *anyopaque, line: []const u8) void,
    };

    fn say(w: World, a: Allocator, comptime fmt: []const u8, args: anytype) !void {
        w.vtable.say(w.ctx, try std.fmt.allocPrint(a, fmt, args));
    }
};

/// A repository that the build pins by a commit, which a tag keeps there.
pub const Fork = struct {
    owner: []const u8 = Release.owner,
    name: []const u8,
    commit: []const u8,
};

/// The packages of others that the build pins by a commit, "<owner>/<name>". Nobody
/// here can give them a tag, and they need none: no release is built from them, so a
/// commit that is gone there stops no build of one, and the mirror of the packages
/// keeps a copy (`mirror` fetches the lazy ones too).
const theirs = [_][]const u8{
    // ECMA-262's own tests, at the revision that the linked V8 names. Only `zig
    // build test262 -Dtest262` fetches them (GitHub #1355).
    "tc39/test262",
};

fn isTheirs(repo: []const u8) bool {
    for (theirs) |one_of_them| if (std.mem.eql(u8, repo, one_of_them)) return true;
    return false;
}

/// The release, as the tool read it at its commit.
pub const Release = struct {
    /// "9.8.7"
    version: []const u8,
    commit: []const u8,
    forks: []const Fork,
    /// The content hashes of the packages that build.zig.zon names itself.
    packages: []const []const u8,
    /// The names of the files of the program's release and of the library's.
    program_files: []const []const u8,
    library_files: []const []const u8,
    /// Whether a run of this commit has built all of them already.
    built: bool = false,
    /// The commit that the pinned counted profile was recorded on.
    profile_commit: ?[]const u8,
    /// What is wrong with the version or with its section of CHANGELOG.md.
    problems: []const []const u8 = &.{},
    /// Every place of a page that is still to be filled in.
    placeholders: []const []const u8 = &.{},

    pub const owner = "crane-casa";
    pub const repo = owner ++ "/crane";
    const url = "https://github.com/" ++ repo ++ ".git";

    /// "9.8", which is also the branch's name and the milestone's.
    fn minor(r: Release) []const u8 {
        return r.version[0 .. std.mem.lastIndexOfScalar(u8, r.version, '.') orelse r.version.len];
    }
};

/// What `--go` said: nothing, that it may write, or that it may make this
/// commit public.
pub const Go = union(enum) { no, yes, sure: []const u8 };

// ---- one step -----------------------------------------------------------

/// Does `step` of the release `r`, or says what it would do. Answers the exit
/// status: 0, the step is done and has left its proof; 1, it is not.
pub fn run(w: World, a: Allocator, r: Release, step: Step, go: Go) !u8 {
    try w.say(a, "{t}: {s} (Crane {s} at {s})", .{ step, step.says(), r.version, short(r.commit) });
    for (std.enums.values(Step)) |before| {
        if (before == step) break;
        switch (try standing(w, a, r, before)) {
            .proved => {},
            .none => {
                try w.say(a, "{t}: refused: `{t}` comes first and has left no proof", .{ step, before });
                return 1;
            },
            .other => |why| {
                try w.say(a, "{t}: refused: the proof of `{t}` is of other code: {s}", .{ step, before, why });
                return 1;
            },
            .unknown => |what| {
                try w.say(a, "{t}: cannot tell whether the proof of `{t}` still stands: no answer to `{s}`", .{ step, before, what });
                return 1;
            },
        }
    }
    if (proofOnly(step) and try standing(w, a, r, step) == .proved) {
        try w.say(a, "{t}: done already: its proof is there", .{step});
        return 0;
    }
    // What a round did it looks at as at everything else, and never does it
    // twice: GitHub may take a moment to show what was written.
    var did: std.ArrayList([]const u8) = .empty;
    while (true) {
        const acts = switch (try look(w, a, r, step)) {
            .missing => |acts| acts,
            else => |found| return end(w, a, r, step, found),
        };
        var last: []const u8 = "";
        for (acts, 0..) |act, i| {
            const line = switch (act) {
                .work => |work| work.says(),
                .write => |c| try std.mem.join(a, " ", c.argv),
            };
            for (did.items) |done| if (std.mem.eql(u8, done, line)) {
                try w.say(a, "{t}: not done: GitHub does not show yet what was written. Start it again in a moment", .{step});
                return 1;
            };
            if (act.wantsGo()) if (try held(w, a, r, step, go, acts[i..])) return 1;
            switch (act) {
                .work => |work| {
                    try w.say(a, "{t}: {s}", .{ step, work.says() });
                    if (!(w.vtable.work(w.ctx, work) catch false)) return stopped(w, a, step);
                },
                .write => |c| {
                    const argv = try filled(a, c.argv, last);
                    try w.say(a, "{t}: {s}: $ {s}", .{ step, c.does, try std.mem.join(a, " ", argv) });
                    last = w.vtable.write(w.ctx, argv) catch return stopped(w, a, step);
                },
            }
            try did.append(a, line);
        }
        if (proofOnly(step)) return end(w, a, r, step, .{ .done = "" });
    }
}

/// Whether the step stops here because it was not told to go. Then it has said
/// what it would write.
fn held(w: World, a: Allocator, r: Release, step: Step, go: Go, acts: []const Act) !bool {
    if (go == .sure and !std.mem.eql(u8, go.sure, r.commit)) {
        try w.say(a, "{t}: refused: --go={s} names another commit than {s}", .{ step, go.sure, r.commit });
        return true;
    }
    if (if (step.publishes()) go == .sure else go != .no) return false;
    for (acts) |act| switch (act) {
        .work => |work| try w.say(a, "{t}: would do: {s}", .{ step, work.says() }),
        .write => |c| try w.say(a, "{t}: would do: {s}: $ {s}", .{ step, c.does, try std.mem.join(a, " ", c.argv) }),
    };
    if (step.publishes()) {
        try w.say(a, "{t}: this makes Crane {s} public, from {s}. Nothing was written. It goes with the commit repeated: --go={s}", .{ step, r.version, r.commit, r.commit });
    } else {
        try w.say(a, "{t}: nothing was written. It goes with --go", .{step});
    }
    return true;
}

fn stopped(w: World, a: Allocator, step: Step) !u8 {
    try w.say(a, "{t}: stopped. Started again, it goes on with what is missing", .{step});
    return 1;
}

fn end(w: World, a: Allocator, r: Release, step: Step, found: Found) !u8 {
    switch (found) {
        .done => |seen| {
            try w.vtable.leave(w.ctx, step, try std.fmt.allocPrint(a, "commit {s}\n{s}\n", .{ r.commit, if (seen.len > 0) seen else step.says() }));
            try w.say(a, "{t}: done{s}{s}", .{ step, if (seen.len > 0) ": " else "", seen });
            return 0;
        },
        .refused => |reasons| for (reasons) |why| try w.say(a, "{t}: refused: {s}", .{ step, why }),
        .unknown => |what| try w.say(a, "{t}: cannot tell: no answer to `{s}`", .{ step, what }),
        .missing => unreachable,
    }
    return 1;
}

/// Where every step stands. Reads only; the exit status is 0 when all are done.
pub fn survey(w: World, a: Allocator, r: Release) !u8 {
    var status: u8 = 0;
    // What stands in the way of one step stands in the way of others: it is
    // said once.
    var said: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(Step)) |step| {
        const found: Found = switch (try standing(w, a, r, step)) {
            .unknown => |what| .{ .unknown = what },
            // Main goes on after a release: what was true of it then is proved.
            .proved => if (proofOnly(step) or step == .green or step == .numbers) .{ .done = "" } else try look(w, a, r, step),
            .none, .other => try look(w, a, r, step),
        };
        if (found != .done) status = 1;
        switch (found) {
            .done => |seen| try w.say(a, "{t}: done{s}{s}", .{ step, if (seen.len > 0) ": " else "", seen }),
            .unknown => |what| try w.say(a, "{t}: cannot tell: no answer to `{s}`", .{ step, what }),
            .refused => |reasons| {
                const before = said.items.len;
                next: for (reasons) |why| {
                    for (said.items[0..before]) |s| if (std.mem.eql(u8, s, why)) continue :next;
                    try said.append(a, why);
                }
                const new = said.items[before..];
                try w.say(a, "{t}: not yet{s}", .{ step, if (new.len == 0) ", for what is said above" else if (new.len < reasons.len) ", for what is said above, and:" else ":" });
                for (new) |why| try w.say(a, "  {s}", .{why});
            },
            .missing => |acts| {
                try w.say(a, "{t}: to do", .{step});
                for (acts) |act| try w.say(a, "  {s}", .{switch (act) {
                    .work => |work| work.says(),
                    .write => |c| c.does,
                }});
            },
        }
    }
    return status;
}

/// The steps whose work nothing outside shows: their proof is all there is.
fn proofOnly(step: Step) bool {
    return step == .hosts or step == .rehearsal or step == .check;
}

pub fn look(w: World, a: Allocator, r: Release, step: Step) !Found {
    var eyes: Eyes = .{ .w = w, .a = a };
    return switch (step) {
        .green => green(&eyes, r),
        .forks => forks(&eyes, r),
        .mirror => mirror(&eyes, r),
        .hosts => one(a, .hosts),
        .rehearsal => one(a, .rehearse),
        .numbers => numbers(&eyes, r),
        .tag => tag(&eyes, r),
        .release => release(&eyes, r),
        .check => one(a, .check),
        .after => after(&eyes, r),
    } catch |err| switch (err) {
        error.NoAnswer => .{ .unknown = eyes.asked },
        else => |other| return other,
    };
}

fn one(a: Allocator, work: Work) !Found {
    return .{ .missing = try a.dupe(Act, &.{.{ .work = work }}) };
}

/// What reads: it remembers the command that it asked last.
const Eyes = struct {
    w: World,
    a: Allocator,
    asked: []const u8 = "",

    fn read(e: *Eyes, argv: []const []const u8) ![]const u8 {
        e.asked = try std.mem.join(e.a, " ", argv);
        return e.w.vtable.read(e.w.ctx, argv) catch error.NoAnswer;
    }

    fn print(e: *Eyes, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(e.a, fmt, args);
    }
};

// ---- the proofs ---------------------------------------------------------

const Standing = union(enum) { proved, none, other: []const u8, unknown: []const u8 };

/// Whether `step`'s proof is one for the released commit.
fn standing(w: World, a: Allocator, r: Release, step: Step) !Standing {
    const text = try w.vtable.proof(w.ctx, step) orelse return .none;
    const first = text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
    const commit = if (std.mem.startsWith(u8, first, "commit ")) first["commit ".len..] else return .none;
    if (std.mem.eql(u8, commit, r.commit)) return .proved;
    if (!step.standsAcrossDocuments()) return .{ .other = try std.fmt.allocPrint(a, "of {s}", .{short(commit)}) };
    var eyes: Eyes = .{ .w = w, .a = a };
    const between = difference(&eyes, commit, r.commit, .version) catch |err| switch (err) {
        error.NoAnswer => return .{ .unknown = eyes.asked },
        else => |other| return other,
    };
    return switch (between) {
        .documents => .proved,
        .other => |why| .{ .other = try std.fmt.allocPrint(a, "of {s}, and {s}", .{ short(commit), why }) },
    };
}

/// What lies between two commits: documents alone or nothing at all, or what
/// else.
const Difference = union(enum) { documents, other: []const u8 };

/// What may differ beside documents.
const May = enum {
    nothing,
    /// The line of build.zig.zon that says the version: the program is the
    /// same but for that text.
    version,
    /// All of build.zig.zon: the commit that pins a counted profile changes it.
    build_file,
};

const build_file = "build.zig.zon";

/// GitHub's comparison names no more files than these.
const most_compared = 300;

/// `from` may be the beginning of a commit's name.
fn difference(e: *Eyes, from: []const u8, to: []const u8, may: May) !Difference {
    if (from.len >= 7 and std.mem.startsWith(u8, to, from)) return .documents;
    const answer = try e.read(&.{
        "gh", "api",                                                                               try e.print("repos/" ++ Release.repo ++ "/compare/{s}...{s}", .{ from, to }),
        "-q", ".status, (.files | length), (.files[] | .filename, (.previous_filename // empty))",
    });
    var lines = std.mem.splitScalar(u8, answer, '\n');
    const status = lines.first();
    if (!std.mem.eql(u8, status, "ahead") and !std.mem.eql(u8, status, "identical")) return .{ .other = "it does not come before this one" };
    const files = std.fmt.parseInt(usize, lines.next() orelse "", 10) catch return error.NoAnswer;
    if (files >= most_compared) return .{ .other = try e.print("{d} files or more differ", .{most_compared}) };
    while (lines.next()) |path| {
        if (path.len == 0 or isDocsPath(path)) continue;
        if (std.mem.eql(u8, path, build_file)) switch (may) {
            .nothing => {},
            .build_file => continue,
            .version => {
                if (sameButVersion(try buildFileAt(e, from), try buildFileAt(e, to))) continue;
                return .{ .other = build_file ++ " differs in more than the version" };
            },
        };
        return .{ .other = try e.print("{s} differs", .{path}) };
    }
    return .documents;
}

fn buildFileAt(e: *Eyes, commit: []const u8) ![]const u8 {
    return e.read(&.{ "gh", "api", "-H", "Accept: application/vnd.github.raw+json", try e.print("repos/" ++ Release.repo ++ "/contents/" ++ build_file ++ "?ref={s}", .{commit}) });
}

/// Whether two texts of build.zig.zon differ in the version that they say, and
/// in nothing else. Without such a line in both they do not.
pub fn sameButVersion(before: []const u8, since: []const u8) bool {
    const a = aroundVersion(before) orelse return false;
    const b = aroundVersion(since) orelse return false;
    return std.mem.eql(u8, a[0], b[0]) and std.mem.eql(u8, a[1], b[1]);
}

/// What stands before the package's own version, and what after it. The
/// field's four spaces tell it from one inside another field.
fn aroundVersion(text: []const u8) ?[2][]const u8 {
    const field = "\n    .version = \"";
    const start = (std.mem.indexOf(u8, text, field) orelse return null) + field.len;
    const quote = std.mem.indexOfScalarPos(u8, text, start, '"') orelse return null;
    if (std.mem.indexOfScalar(u8, text[start..quote], '\n') != null) return null;
    return .{ text[0..start], text[quote..] };
}

// ---- the steps that read ------------------------------------------------

fn green(e: *Eyes, r: Release) !Found {
    var why: std.ArrayList([]const u8) = .empty;
    try why.appendSlice(e.a, r.problems);
    try ripe(e, r, &why);
    // The commit that pins the profile, and says the version, changes
    // build.zig.zon and nothing else (docs/releasing.md, "Preconditions").
    if (r.profile_commit) |p| switch (try difference(e, p, r.commit, .build_file)) {
        .documents => {},
        .other => |what| try why.append(e.a, try e.print("the counted profile was recorded at {s}, and since then {s}", .{ short(p), what })),
    } else try why.append(e.a, "the counted profile that build.zig.zon pins does not say which commit it was recorded on");
    if (why.items.len > 0) return .{ .refused = why.items };
    return .{ .done = "" };
}

/// What has to be true as long as the version is not public: the commit is one
/// that a release may be made of, its tests are green, nothing of the version is
/// open.
fn ripe(e: *Eyes, r: Release, why: *std.ArrayList([]const u8)) !void {
    try stands(e, r, why);
    try tests(e, r, why);
    try open(e, r, why);
}

/// Whether a release may be made of the commit (GitHub #2009). Until the
/// version has a branch of its own on GitHub it is a commit of main, which may
/// have gone on since: the branch begins there. From then on it is the branch's
/// head, and what main does is nothing to it.
fn stands(e: *Eyes, r: Release, why: *std.ArrayList([]const u8)) !void {
    const own = try e.print("refs/heads/{s}", .{r.minor()});
    const heads = try e.read(&.{ "git", "ls-remote", Release.url, "refs/heads/main", own });
    if (headOf(heads, own)) |head| {
        if (!std.mem.eql(u8, head, r.commit)) try why.append(e.a, try e.print("the branch {s} is at {s}, not at {s}", .{ r.minor(), short(head), short(r.commit) }));
        return;
    }
    const main = headOf(heads, "refs/heads/main") orelse return error.NoAnswer;
    if (std.mem.eql(u8, main, r.commit)) return;
    const since = try e.read(&.{ "gh", "api", try e.print("repos/" ++ Release.repo ++ "/compare/{s}...{s}", .{ r.commit, main }), "-q", ".status" });
    if (std.mem.eql(u8, since, "ahead")) return;
    try why.append(e.a, try e.print("{s} is no commit of main, which is at {s}, and GitHub has no branch {s}", .{ short(r.commit), short(main), r.minor() }));
}

/// Where `ref` stands, in what `git ls-remote` listed.
fn headOf(listed: []const u8, ref: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, listed, '\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        if (std.mem.eql(u8, line[tab + 1 ..], ref)) return line[0..tab];
    }
    return null;
}

/// The released commit and the hundred before it, the newest first: what was
/// measured of the release is measured of one of them, and not of what main has
/// got since.
fn behind(e: *Eyes, r: Release) ![]const u8 {
    return e.read(&.{ "gh", "api", try e.print("repos/" ++ Release.repo ++ "/commits?sha={s}&per_page=100", .{r.commit}), "-q", ".[].sha" });
}

const workflow = "Test Suite";

/// The tests are green when the newest of the runs that ended of this code is: a
/// run of an earlier commit counts when documents and the version alone differ.
fn tests(e: *Eyes, r: Release, why: *std.ArrayList([]const u8)) !void {
    const runs = try e.read(&.{
        "gh",                        "run",    "list",                                                   "--repo", Release.repo,
        "--workflow",                workflow, "--limit",                                                "100",    "--json",
        "headSha,status,conclusion", "-q",     ".[] | .headSha + \" \" + .status + \" \" + .conclusion",
    });
    var other: []const u8 = "";
    var commits = std.mem.splitScalar(u8, try behind(e, r), '\n');
    while (commits.next()) |commit| {
        if (commit.len != 40 or std.mem.indexOf(u8, runs, commit) == null) continue;
        switch (try difference(e, commit, r.commit, .version)) {
            .documents => {},
            .other => |what| {
                other = try e.print(": the one before is of {s}, and {s}", .{ short(commit), what });
                break;
            },
        }
        var lines = std.mem.splitScalar(u8, runs, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, ' ');
            if (!std.mem.eql(u8, fields.first(), commit)) continue;
            const status = fields.next() orelse "";
            const conclusion = fields.next() orelse "";
            // Under way, or given up for a newer push: an older one tells.
            if (!std.mem.eql(u8, status, "completed") or std.mem.eql(u8, conclusion, "cancelled")) continue;
            if (!std.mem.eql(u8, conclusion, "success")) try why.append(e.a, try e.print("the tests ended with \"{s}\" at {s}", .{ conclusion, short(commit) }));
            return;
        }
    }
    try why.append(e.a, try e.print("no run of the tests has ended that is of the code of {s}{s}", .{ short(r.commit), other }));
}

/// How many open issues a refusal names.
const most_named = 20;

fn open(e: *Eyes, r: Release, why: *std.ArrayList([]const u8)) !void {
    const milestone = try Milestone.of(e, r) orelse return why.append(e.a, try e.print("GitHub has no milestone {s}", .{r.minor()}));
    if (milestone.open == 0) return;
    try why.append(e.a, try e.print("open issues of {s}: {d}. Each is closed, or has another milestone, before a release", .{ r.minor(), milestone.open }));
    const listed = try e.read(&.{
        "gh",                                                                                                                                                                                                   "issue", "list", "--repo", Release.repo, "--milestone", r.minor(), "--state", "open", "--limit", "1000", "--json", "number,title,labels", "-q",
        // What crashes, leaks or got worse first.
        "sort_by([.labels[].name] | if index(\"crash\") then 0 elif index(\"leak\") then 1 elif index(\"flake\") then 2 else 3 end) | .[] | \"#\\(.number) [\\([.labels[].name] | join(\", \"))] \\(.title)\"",
    });
    var lines = std.mem.splitScalar(u8, listed, '\n');
    var named: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (named == most_named) {
            try why.append(e.a, try e.print("and {d} more", .{milestone.open -| named}));
            break;
        }
        try why.append(e.a, line);
        named += 1;
    }
}

const Milestone = struct {
    number: []const u8,
    closed: bool,
    open: usize,

    /// An unknown title gets an empty list of issues from GitHub, as a finished
    /// one does: the milestone itself is asked.
    fn of(e: *Eyes, r: Release) !?Milestone {
        const listed = try e.read(&.{ "gh", "api", "repos/" ++ Release.repo ++ "/milestones?state=all&per_page=100", "-q", ".[] | [.title, .number, .state, .open_issues] | @tsv" });
        var lines = std.mem.splitScalar(u8, listed, '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, '\t');
            if (!std.mem.eql(u8, fields.first(), r.minor())) continue;
            const number = fields.next() orelse return error.NoAnswer;
            const state = fields.next() orelse return error.NoAnswer;
            return .{ .number = number, .closed = std.mem.eql(u8, state, "closed"), .open = std.fmt.parseInt(usize, fields.next() orelse "", 10) catch return error.NoAnswer };
        }
        return null;
    }
};

fn numbers(e: *Eyes, r: Release) !Found {
    var why: std.ArrayList([]const u8) = .empty;
    try why.appendSlice(e.a, r.problems);
    for (r.placeholders) |place| try why.append(e.a, try e.print("still to be filled in: {s}", .{place}));
    try ripe(e, r, &why);
    if (try generation(e, r)) |measured| {
        switch (try difference(e, measured, r.commit, .nothing)) {
            .documents => {},
            .other => |what| try why.append(e.a, try e.print("the newest web test generation of this release is of {s}, and {s}", .{ short(measured), what })),
        }
        if (!try hasRound(e, measured))
            try why.append(e.a, try e.print("the performance page has had no round of {s}, which the web tests were run at", .{short(measured)}));
    } else try why.append(e.a, try e.print("no web test generation is published of {s} or a commit before it", .{short(r.commit)}));
    if (why.items.len > 0) return .{ .refused = why.items };
    return .{ .done = "" };
}

/// The commit, of the release's own, that the newest generation of one of them
/// on the results site was measured at. Main's later ones are not asked.
fn generation(e: *Eyes, r: Release) !?[]const u8 {
    const messages = try e.read(&.{ "gh", "api", "repos/" ++ Release.repo ++ "/commits?sha=gh-pages&per_page=100", "-q", ".[].commit.message | split(\"\\n\")[0]" });
    const own = try behind(e, r);
    var lines = std.mem.splitScalar(u8, messages, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "results: generation ")) continue;
        const marker = ", Crane ";
        const at = std.mem.indexOf(u8, line, marker) orelse continue;
        const rest = line[at + marker.len ..];
        const measured = rest[0 .. std.mem.indexOfAny(u8, rest, " ,") orelse rest.len];
        if (measured.len < 7) continue;
        var commits = std.mem.splitScalar(u8, own, '\n');
        while (commits.next()) |commit| if (std.mem.startsWith(u8, commit, measured)) return measured;
    }
    return null;
}

/// How many of the performance page's versions are looked through.
const most_pages = 10;

/// Whether a round of `measured` has been on the performance page. The page
/// names the build of its newest round alone, and main has one every day.
fn hasRound(e: *Eyes, measured: []const u8) !bool {
    const published = try e.read(&.{ "gh", "api", try e.print("repos/" ++ Release.repo ++ "/commits?sha=gh-pages&path=performance/index.html&per_page={d}", .{most_pages}), "-q", ".[].sha" });
    var pages = std.mem.splitScalar(u8, published, '\n');
    while (pages.next()) |at| {
        if (at.len == 0) continue;
        const page = try e.read(&.{ "curl", "-fsSL", try e.print("https://raw.githubusercontent.com/" ++ Release.repo ++ "/{s}/performance/index.html", .{at}) });
        if (std.mem.indexOf(u8, page, try e.print("<code>{s}", .{short(measured)})) != null) return true;
    }
    return false;
}

// ---- the steps that write -----------------------------------------------

/// A name on GitHub that has to stand at a commit: a tag or a branch.
const Ref = struct { repo: []const u8, ref: []const u8, commit: []const u8 };

/// Whether `ref` is there. One that is there at another commit goes to `why`:
/// nothing here moves a name.
fn there(e: *Eyes, ref: Ref, why: *std.ArrayList([]const u8)) !bool {
    // An annotated tag's commit is on a second line, `<ref>^{}`.
    const listed = try e.read(&.{ "git", "ls-remote", try e.print("https://github.com/{s}.git", .{ref.repo}), ref.ref, try e.print("{s}^{{}}", .{ref.ref}) });
    var at: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, listed, '\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const name = line[tab + 1 ..];
        if (std.mem.eql(u8, name, ref.ref)) at = at orelse line[0..tab];
        if (std.mem.startsWith(u8, name, ref.ref) and std.mem.eql(u8, name[ref.ref.len..], "^{}")) at = line[0..tab];
    }
    const commit = at orelse return false;
    if (!std.mem.eql(u8, commit, ref.commit)) try why.append(e.a, try e.print("{s} of {s} stands at {s}, not at {s}", .{ ref.ref, ref.repo, short(commit), short(ref.commit) }));
    return true;
}

fn makeRef(e: *Eyes, does: []const u8, ref: Ref) !Act {
    return .{ .write = .{ .does = does, .argv = try e.a.dupe([]const u8, &.{
        "gh",                                  "api",                              try e.print("repos/{s}/git/refs", .{ref.repo}),
        "-f",                                  try e.print("ref={s}", .{ref.ref}), "-f",
        try e.print("sha={s}", .{ref.commit}), "-q",                               ".ref",
    }) } };
}

fn forks(e: *Eyes, r: Release) !Found {
    var acts: std.ArrayList(Act) = .empty;
    var why: std.ArrayList([]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (r.forks) |fork| {
        const repo = try e.print("{s}/{s}", .{ fork.owner, fork.name });
        if (isTheirs(repo)) {
            try names.append(e.a, try e.print("{s} (theirs: no tag, and a copy in the mirror)", .{repo}));
            continue;
        }
        try names.append(e.a, fork.name);
        if (!std.mem.eql(u8, fork.owner, Release.owner)) {
            try why.append(e.a, try e.print("{s} is pinned by a commit and is not of " ++ Release.owner ++ ": no tag of ours can keep it. What a release is built from needs a fork of ours; what no release is built from is named in `theirs` (tools/release/steps.zig)", .{repo}));
            continue;
        }
        const ref: Ref = .{ .repo = repo, .ref = try e.print("refs/tags/crane-{s}", .{r.version}), .commit = fork.commit };
        if (try there(e, ref, &why)) continue;
        try acts.append(e.a, try makeRef(e, try e.print("gives {s} the tag crane-{s} at {s}", .{ ref.repo, r.version, short(fork.commit) }), ref));
    }
    if (why.items.len > 0) return .{ .refused = why.items };
    if (acts.items.len > 0) return .{ .missing = acts.items };
    return .{ .done = try std.mem.join(e.a, ", ", names.items) };
}

fn tag(e: *Eyes, r: Release) !Found {
    var why: std.ArrayList([]const u8) = .empty;
    const branch: Ref = .{ .repo = Release.repo, .ref = try e.print("refs/heads/{s}", .{r.minor()}), .commit = r.commit };
    const name: Ref = .{ .repo = Release.repo, .ref = try e.print("refs/tags/v{s}", .{r.version}), .commit = r.commit };
    const has_tag = try there(e, name, &why);
    // Once the version is out its branch may go on. Until then `ripe` says where
    // it has to stand.
    var moved: std.ArrayList([]const u8) = .empty;
    const has_branch = try there(e, branch, &moved);
    // A day has passed since `green`: what opened or broke in it stops the
    // release here, before the version is public.
    if (!has_tag) try ripe(e, r, &why);
    if (why.items.len > 0) return .{ .refused = why.items };
    var acts: std.ArrayList(Act) = .empty;
    if (!has_branch) try acts.append(e.a, try makeRef(e, try e.print("makes the branch {s} at {s}", .{ r.minor(), r.commit }), branch));
    if (!has_tag) {
        try acts.append(e.a, .{ .write = .{ .does = try e.print("makes the tag v{s} of {s}, \"Crane {s}\"", .{ r.version, r.commit, r.version }), .argv = try e.a.dupe([]const u8, &.{
            "gh",                                           "api",                                 "repos/" ++ Release.repo ++ "/git/tags",
            "-f",                                           try e.print("tag=v{s}", .{r.version}), "-f",
            try e.print("message=Crane {s}", .{r.version}), "-f",                                  try e.print("object={s}", .{r.commit}),
            "-f",                                           "type=commit",                         "-q",
            ".sha",
        }) } });
        try acts.append(e.a, try makeRef(e, "puts it on GitHub", .{ .repo = Release.repo, .ref = name.ref, .commit = Act.answer }));
    }
    if (acts.items.len > 0) return .{ .missing = acts.items };
    return .{ .done = try e.print("{s} and v{s} at {s}", .{ r.minor(), r.version, r.commit }) };
}

/// A release on GitHub, and which of the files it has to have are missing.
const Published = struct {
    /// Not there at all.
    absent: bool = false,
    /// Begun and not finished: nobody sees it yet.
    draft: bool = false,
    missing: []const []const u8 = &.{},

    fn whole(p: Published) bool {
        return !p.absent and !p.draft and p.missing.len == 0;
    }

    fn of(e: *Eyes, name: []const u8, files: []const []const u8) !Published {
        const listed = try e.read(&.{ "gh", "release", "list", "--repo", Release.repo, "--limit", "200", "--json", "tagName,isDraft", "-q", ".[] | .tagName + \" \" + (.isDraft | tostring)" });
        var p: Published = .{ .absent = true };
        var lines = std.mem.splitScalar(u8, listed, '\n');
        while (lines.next()) |line| {
            const space = std.mem.lastIndexOfScalar(u8, line, ' ') orelse continue;
            if (!std.mem.eql(u8, line[0..space], name)) continue;
            p = .{ .draft = std.mem.eql(u8, line[space + 1 ..], "true") };
            break;
        }
        if (p.absent) return p;
        const names = try assets(e, name);
        var missing: std.ArrayList([]const u8) = .empty;
        for (files) |file| if (!hasLine(names, file)) try missing.append(e.a, file);
        p.missing = missing.items;
        return p;
    }
};

fn assets(e: *Eyes, name: []const u8) ![]const u8 {
    return e.read(&.{ "gh", "release", "view", name, "--repo", Release.repo, "--json", "assets", "-q", ".assets[].name" });
}

fn release(e: *Eyes, r: Release) !Found {
    const program = try Published.of(e, try e.print("v{s}", .{r.version}), r.program_files);
    const library = try Published.of(e, try e.print("libcrane-v{s}", .{r.version}), r.library_files);
    if (program.whole() and library.whole()) return .{ .done = try e.print("v{s} with {d} files, libcrane-v{s} with {d}", .{ r.version, r.program_files.len, r.version, r.library_files.len }) };
    if (r.built) return one(e.a, .publish_built);
    // Built again they would be other files than those that somebody may have
    // checked already.
    if (!program.absent or !library.absent) return .{ .refused = try e.a.dupe([]const u8, &.{
        "a part of the release is published, and this host does not have the files of its build: publish the rest from the host that built it",
    }) };
    return one(e.a, .release);
}

/// The release that keeps the packages. Whether it has all of them its own
/// SHA256SUMS says, which is made last (`Work.packages`).
fn mirror(e: *Eyes, r: Release) !Found {
    const name = try e.print("deps-v{s}", .{r.version});
    const p = try Published.of(e, name, &.{"SHA256SUMS"});
    if (!p.absent and p.missing.len == 0) {
        const sums = try e.read(&.{ "gh", "release", "download", name, "--repo", Release.repo, "--pattern", "SHA256SUMS", "--output", "-" });
        // Another pin than those it was made of: another set of packages.
        for (r.packages) |hash| if (std.mem.indexOf(u8, sums, hash) == null) return .{ .refused = try e.a.dupe([]const u8, &.{
            try e.print("{s} does not have the package {s} that build.zig.zon names: it was made of other pins", .{ name, hash }),
        }) };
        var files: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.splitScalar(u8, sums, '\n');
        while (lines.next()) |line| if (std.mem.lastIndexOfScalar(u8, line, ' ')) |space| try files.append(e.a, std.mem.trimStart(u8, line[space + 1 ..], "*"));
        if ((try Published.of(e, name, files.items)).whole()) return .{ .done = try e.print("{s} with {d} packages", .{ name, files.items.len }) };
    }
    e.asked = "the packages that this host made";
    const made = e.w.vtable.packages(e.w.ctx) catch return error.NoAnswer;
    if (made.len == 0) return one(e.a, .packages);
    if (p.absent) return .{ .missing = try e.a.dupe(Act, &.{.{ .write = .{ .does = try e.print("publishes {d} packages and their sums as {s}", .{ made.len - 1, name }), .argv = try std.mem.concat(e.a, []const u8, &.{
        &.{ "gh", "release", "create", name },
        made,
        &.{
            "--repo",                                                                                                                                                                                                                                                                             Release.repo, "--target", r.commit, "--title", try e.print("Crane {s} dependencies", .{r.version}), "--latest=false", "--notes",
            try e.print("The packages that Crane {s}'s build fetches, one for each content hash, for a build after an address is gone: copy them unchanged into $ZIG_GLOBAL_CACHE_DIR/p/, and never `zig fetch` one, which stores it one directory too deep (docs/releasing.md).", .{r.version}),
        },
    }) } }}) };
    // Begun and stopped. What is there already are the same bytes: a package is
    // named by its hash.
    const names = try assets(e, name);
    var left: std.ArrayList([]const u8) = .empty;
    for (made) |path| if (!hasLine(names, std.fs.path.basename(path))) try left.append(e.a, path);
    var acts: std.ArrayList(Act) = .empty;
    if (left.items.len > 0) try acts.append(e.a, .{ .write = .{ .does = try e.print("gives {s} the {d} files that it lacks", .{ name, left.items.len }), .argv = try std.mem.concat(e.a, []const u8, &.{ &.{ "gh", "release", "upload", name }, left.items, &.{ "--repo", Release.repo } }) } });
    if (p.draft) try acts.append(e.a, .{ .write = .{ .does = try e.print("publishes {s}, which was begun and not finished", .{name}), .argv = try e.a.dupe([]const u8, &.{ "gh", "release", "edit", name, "--repo", Release.repo, "--draft=false", "--latest=false" }) } });
    if (acts.items.len == 0) return .{ .refused = try e.a.dupe([]const u8, &.{try e.print("{s} lacks packages that this host did not make: it was made elsewhere", .{name})}) };
    return .{ .missing = acts.items };
}

fn after(e: *Eyes, r: Release) !Found {
    // GitHub has no answer about the protection of a branch that is not there.
    var moved: std.ArrayList([]const u8) = .empty;
    if (!try there(e, .{ .repo = Release.repo, .ref = try e.print("refs/heads/{s}", .{r.minor()}), .commit = r.commit }, &moved)) return .{ .refused = try e.a.dupe([]const u8, &.{try e.print("there is no branch {s}: `tag` makes it", .{r.minor()})}) };
    var acts: std.ArrayList(Act) = .empty;
    const milestone = try Milestone.of(e, r) orelse return .{ .refused = try e.a.dupe([]const u8, &.{try e.print("GitHub has no milestone {s}", .{r.minor()})}) };
    if (!milestone.closed) try acts.append(e.a, .{ .write = .{ .does = try e.print("closes the milestone {s}", .{r.minor()}), .argv = try e.a.dupe([]const u8, &.{
        "gh", "api", "-X", "PATCH", try e.print("repos/" ++ Release.repo ++ "/milestones/{s}", .{milestone.number}), "-f", "state=closed", "-q", ".state",
    }) } });
    const branch = try e.print("repos/" ++ Release.repo ++ "/branches/{s}", .{r.minor()});
    if (!std.mem.eql(u8, try e.read(&.{ "gh", "api", branch, "-q", ".protected" }), "true")) try acts.append(e.a, .{
        .write = .{
            .does = try e.print("protects the branch {s}: changes by pull request alone, no forced push, no deletion", .{r.minor()}),
            .argv = try e.a.dupe([]const u8, &.{
                "gh",                                                               "api",                         "-X",                "PUT",                 try e.print("{s}/protection", .{branch}),
                // No approving review: with one maintainer nobody could give it.
                "-F",                                                               "required_status_checks=null", "-F",                "enforce_admins=true", "-F",
                "required_pull_request_reviews[required_approving_review_count]=0", "-F",                          "restrictions=null", "-F",                  "allow_force_pushes=false",
                "-F",                                                               "allow_deletions=false",       "-q",                ".url",
            }),
        },
    });
    if (acts.items.len > 0) return .{ .missing = acts.items };
    return .{ .done = "by hand still: main's next version, and the website" };
}

// ---- what a commit says ---------------------------------------------------

/// What build.zig.zon pins by a commit, whoever has it: a commit is there as
/// long as a branch or a tag has it, so each needs one, and a new one is in this
/// list by itself.
pub fn pinnedForks(a: Allocator, zon: []const u8) ![]const Fork {
    var found: std.ArrayList(Fork) = .empty;
    var lines = std.mem.splitScalar(u8, zon, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimStart(u8, raw, " ");
        const url = ".url = \"";
        if (!std.mem.startsWith(u8, line, url ++ "git+")) continue;
        const pin = line[url.len .. std.mem.indexOfScalarPos(u8, line, url.len, '"') orelse return error.NoCommit];
        const github = "git+https://github.com/";
        if (!std.mem.startsWith(u8, pin, github)) return error.NotOnGitHub;
        const hash = std.mem.indexOfScalar(u8, pin, '#') orelse return error.NoCommit;
        const path = pin[github.len..hash];
        const slash = std.mem.indexOfScalar(u8, path, '/') orelse return error.NoCommit;
        if (!isCommit(pin[hash + 1 ..])) return error.NoCommit;
        const name = path[slash + 1 ..];
        try found.append(a, .{ .owner = path[0..slash], .name = if (std.mem.endsWith(u8, name, ".git")) name[0 .. name.len - ".git".len] else name, .commit = pin[hash + 1 ..] });
    }
    return found.toOwnedSlice(a);
}

/// The content hashes that build.zig.zon names.
pub fn pinnedPackages(a: Allocator, zon: []const u8) ![]const []const u8 {
    const marker = ".hash = \"";
    var found: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, zon, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimStart(u8, raw, " ");
        if (!std.mem.startsWith(u8, line, marker)) continue;
        const rest = line[marker.len..];
        try found.append(a, rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return error.NoHash]);
    }
    return found.toOwnedSlice(a);
}

/// The commit that a counted profile says it was recorded on.
pub fn profileCommit(profile: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, profile, '\n');
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) {
        if (n == 8) return null;
        if (!std.mem.startsWith(u8, line, "commit: ")) continue;
        const commit = std.mem.trim(u8, line["commit: ".len..], " \r");
        return if (isCommit(commit)) commit else null;
    }
    return null;
}

pub fn isCommit(s: []const u8) bool {
    if (s.len != 40) return false;
    for (s) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

// ---- small things ---------------------------------------------------------

fn short(commit: []const u8) []const u8 {
    return commit[0..@min(commit.len, 9)];
}

fn hasLine(text: []const u8, line: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| if (std.mem.eql(u8, l, line)) return true;
    return false;
}

fn filled(a: Allocator, argv: []const []const u8, last: []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, argv.len);
    for (argv, out) |arg, *o| o.* = try std.mem.replaceOwned(u8, a, arg, Act.answer, last);
    return out;
}
