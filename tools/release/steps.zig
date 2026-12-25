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
//! nothing but documents differs (`Difference`; tools/docs_paths.zig, the rule
//! by which merge_gate's evidence stands).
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
            .green => "main stands at the commit, its tests are green, and no issue of the version is open",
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
    /// differs in documents alone. The steps from `numbers` on are about those
    /// documents, or about the one commit that the tag names.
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

/// A fork of a dependency, at the commit that the build pins.
pub const Fork = struct { owner: []const u8 = Release.owner, name: []const u8, commit: []const u8 };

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

/// Nothing does a step yet, and nothing looks.
pub fn run(w: World, a: Allocator, r: Release, step: Step, go: Go) !u8 {
    _ = .{ w, a, r, step, go, &isDocsPath };
    return 1;
}

pub fn survey(w: World, a: Allocator, r: Release) !u8 {
    _ = .{ w, a, r };
    return 1;
}

pub fn look(w: World, a: Allocator, r: Release, step: Step) !Found {
    _ = .{ w, a, r, step };
    return .{ .unknown = "" };
}

pub fn pinnedForks(a: Allocator, zon: []const u8) ![]const Fork {
    _ = .{ a, zon };
    return &.{};
}

pub fn pinnedPackages(a: Allocator, zon: []const u8) ![]const []const u8 {
    _ = .{ a, zon };
    return &.{};
}

pub fn profileCommit(profile: []const u8) ?[]const u8 {
    _ = profile;
    return null;
}

pub fn isCommit(s: []const u8) bool {
    _ = s;
    return false;
}
