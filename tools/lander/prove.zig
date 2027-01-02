//! `lander prove`: everything that a change needs before it is handed in, in one
//! command (GitHub #2177).
//!
//!   lander prove [--message=<file>] [--red=<commit> | --no-red=<why>] [--base=<commit>] [--tests=<directory below tests/>]...
//!
//! It takes the last commit of the branch that it is called on, and has these done side
//! by side on other machines, from a checkout of its own, so that the work can go on:
//! - `crane-check` and the lints
//! - the test directories that the change reaches (reaches.txt), and those of `--tests`
//! - the new and changed tests, in src/ too, ten times in one process and five times alone: by the command
//!   of their directory where that is asked, since it makes their programs, else by one of its own
//! - the same tests at `--red`, the commit that has them and not the repair: at least one
//!   must fail there and pass now. A change that has nothing to fail says why.
//!
//! It takes the change for what differs from main, or from the tree that is about to be
//! main where the branch stands on one (the settings' `about_to_land`), or from `--base`.
//!
//! It ends when all of them have, and prints what failed; one line when nothing did. A
//! job that passed is not done again for the same commit, and one that runs is waited for,
//! so the command may be given again at any time.
//!
//! With a message, for main's merge commit, a change that passed is handed in: its commit
//! becomes `ready/<change>`, a file with the message's and the logs' paths is written for
//! whoever lands it, and the times go into the file of tools/change_times.zig.
//!
//!   lander prove --rides --message=<file>
//!
//! hands in documents and the lists of the web tests' runs without a job of their own: they
//! land with the next round, and begin none.
//!
//! Where the change reaches web tests (tools/merge_gate_ab_dirs.txt), the plan of them stands at the start, and --web= says
//! which folders ran beside main and what they said. Fewer than the plan, or none, need --web-less=<why>, which whoever reads the
//! round hears with it: the whole comparison runs only when it has landed. A change of what makes a page's picture has folders of
//! reference tests in its plan as well, and --reference= says of them what --web= says of the script tests.
//! Both sides of either are the programs that ship, never a quick build's (docs/building.md).
//!
//! It is a ticket and no proof: the round before a landing checks everything again.
//!
//! Exit status: 0 all passed; 1 something failed or is not as it must be; 2 a usage error.

const std = @import("std");
const change_times = @import("change_times");
const ab_dirs = @import("ab_dirs");
const cost_rows = ab_dirs.cost_rows;
const jobs_ = @import("jobs.zig");
const reaches = @import("reaches.zig");
const results = @import("results.zig");
const settings_ = @import("settings.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Git = change_times.Git;
const Jobs = jobs_.Jobs;
const Ask = jobs_.Ask;
const Settings = settings_.Settings;

pub const Options = struct {
    message: ?[]const u8 = null,
    red: ?[]const u8 = null,
    no_red: ?[]const u8 = null,
    tests: []const []const u8 = &.{},
    /// What it is compared with, where that is not main.
    base: ?[]const u8 = null,
    /// Only text: no job, and it lands with the next round.
    rides: bool = false,
    /// Which web tests ran beside main and what they said.
    web: []const u8 = "",
    /// Which reference tests, and what they said.
    reference: []const u8 = "",
    /// Why either kind is fewer than the plan's, or none.
    web_less: []const u8 = "",
};

// What a change needs, from its files alone.

/// Whether a change of `path` can be seen to fail first, by the lines of tools/merge_gate_red_paths.txt.
fn needsRed(table: []const u8, path: []const u8) bool {
    if (reaches.isDocument(path) or std.mem.endsWith(u8, path, "_test.zig")) return false;
    var needs = false;
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const pattern = std.mem.cutScalar(u8, line, '\t') orelse .{ line, "" };
        if (pattern[0][0] == '!') {
            if (cost_rows.globMatch(pattern[0][1..], path)) return false;
        } else if (cost_rows.globMatch(pattern[0], path)) needs = true;
    }
    return needs;
}

pub const Change = struct {
    /// Its files, those that it deleted too.
    paths: []const []const u8,
    /// Its files that have tests.
    tests: []const []const u8 = &.{},
    /// Of those, the ones that differ from main's at the commit of the failing test already.
    red_tests: []const []const u8 = &.{},
    /// Whether a test of the launcher (tools/test_launcher/), which cannot repeat its own, differs there too.
    red_launcher: bool = false,
    /// Which tests of these files are new or changed themselves, at the tip and at that commit; null where the
    /// build of the commit does not know -Dverify-touched.
    touched: ?[]const u8 = null,
    red_touched: ?[]const u8 = null,
    /// Directories below tests/ that were asked for.
    also: []const []const u8 = &.{},
    /// Whether it has to do with what a Crane without processes for its pages leaves out.
    in_both_forms: bool = false,
    /// Whether the build of its commit knows -Danalyzed-tests.
    analyzed_tests: bool = false,
};

pub const Check = struct {
    name: []const u8,
    command: []const u8,
    kind: enum { build, directory, repeated, red },
    /// The new and changed files whose tests it repeats.
    files: []const []const u8 = &.{},
};

/// Whether a file is of the processes that pages have, of what stands on them, or a test of these.
/// iOS and programs that build Crane in have every page in one process, and the tests of that form
/// do not compile by themselves: they run behind main (`one-process` in checks.zon).
fn isOfProcesses(path: []const u8) bool {
    if (!std.mem.endsWith(u8, path, ".zig")) return false;
    for ([_][]const u8{ "src/", "tests/" }) |top| if (std.mem.cutPrefix(u8, path, top)) |below| {
        for ([_][]const u8{ "process/", "browser/", "devtools/", "platform/" }) |d| if (std.mem.startsWith(u8, below, d)) return true;
    };
    return false;
}

/// The lists that tests of the tools hold against the tree, and the programs that have these tests. A change of such a list alone had
/// no job that reads it: on January 1, 2027 two were handed in with a folder that no list had, and sent back by the landing's own checks.
const held_lists = [_][]const u8{ "tools/merge_gate_ab_dirs.txt", "tests/wpt_0_1_worklist.txt", "tests/wpt_0_1_crashtests.txt", "tools/wpt_subset.py", "tests/wpt_guard.txt", "tests/wpt_reference_guard.txt" };
const list_suites = [_][]const u8{ "ab_dirs", "config", "selection", "guard_list", "reference_list" };

fn isHeldList(path: []const u8) bool {
    return for (held_lists) |l| {
        if (std.mem.eql(u8, l, path)) break true;
    } else false;
}

fn isLauncher(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "tools/test_launcher/") and std.mem.endsWith(u8, path, ".zig");
}

/// The jobs of a change. The ones that take longest are first: they begin first where not all find room.
fn plan(arena: Allocator, change: Change) ![]const Check {
    var out: std.ArrayList(Check) = .empty;
    var directories: std.ArrayList([]const u8) = .empty;
    for (change.also) |d| try addOnce(arena, &directories, d);
    for (change.paths) |p| for (try reaches.testsOf(arena, p)) |d| try addOnce(arena, &directories, d);
    const of_processes = for (change.paths) |p| {
        if (isOfProcesses(p)) break true;
    } else false;
    for (directories.items) |d| {
        // The tests of a whole browser have a step of their own.
        // With a seed of its own each time, as in front of main: with the one that is made of the program's bytes
        // the build leaves out what it ran before, and a proof that ran nothing says nothing. On December 31, 2026
        // one of a change that touched nothing of the directory was refused for it: 0 tests ran, and its files had 1973.
        // The new and changed tests are repeated by the same command, for it makes their programs: in a job of its own the
        // repetition made them a second time from nothing, in 131 of a day's 158 (GitHub #2607).
        var its: std.ArrayList([]const u8) = .empty;
        for (change.tests) |path| if (homeOf(path)) |home| {
            if (std.mem.eql(u8, home, d)) try its.append(arena, path);
        };
        const repeats = if (its.items.len > 0) try std.fmt.allocPrint(arena, " {s}", .{try verifyWords(arena, its.items, change.touched)}) else "";
        const own = if (std.mem.eql(u8, d, "browser"))
            try std.fmt.allocPrint(arena, "zig build test-browser{s} -Dlaunch-seed=random -j4 --summary line", .{repeats})
        else
            try std.fmt.allocPrint(arena, "zig build test-launch{s} -Dspec={s} -Dlaunch-seed=random -j4 --summary line", .{ repeats, if (std.mem.eql(u8, d, "cli")) reaches.spec_of_cli else d });
        try out.append(arena, .{
            .files = its.items,
            .name = try std.fmt.allocPrint(arena, "tests-{s}", .{d}),
            .kind = .directory,
            // Behind the first command, for its caches. The analysis alone: for the code and the link of these programs
            // a proof took five minutes more for each directory, and nobody ran them (GitHub #2603).
            .command = if (of_processes) try std.fmt.allocPrint(arena, "{s} && zig build check-tests {s}-Dspec={s} -Dplatform-without=page_processes -j4 --summary line", .{ own, if (change.analyzed_tests) "-Danalyzed-tests " else "", if (std.mem.eql(u8, d, "cli")) reaches.spec_of_cli else d }) else own,
        });
    }
    const has_lists = for (change.paths) |p| {
        if (isHeldList(p)) break true;
    } else false;
    if (has_lists) {
        var command: std.ArrayList(u8) = .empty;
        try command.appendSlice(arena, "zig build test-tools");
        for (list_suites) |suite| try command.print(arena, " -Dtest-filter='{s}.test.*'", .{suite});
        try command.appendSlice(arena, " -Dlaunch-seed=random -j4 --summary line");
        try out.append(arena, .{ .name = "lists", .kind = .build, .command = command.items });
    }
    // The launcher repeats every program's tests but its own.
    for (change.paths) |p| if (isLauncher(p)) {
        try out.append(arena, .{ .name = "launcher", .kind = .build, .command = "zig build test-launcher -j4 --summary line" });
        break;
    };
    const only_documents = for (change.paths) |p| {
        if (!reaches.isDocument(p)) break false;
    } else true;
    // The tests of tests/infra read all sources, as the lints do, and take seconds. On December 31, 2026 one of
    // them sent a change back from a landing, 23 minutes after a proof that had not run it.
    const has_infra = for (directories.items) |d| {
        if (std.mem.eql(u8, d, "infra")) break true;
    } else false;
    const whole = if (only_documents)
        "zig build lints -j4 --summary line"
    else if (has_infra)
        "zig build crane-check lints -j4 --summary line"
    else
        "zig build crane-check lints test-launch -Dspec=infra -Dlaunch-seed=random -j4 --summary line";
    // On December 31, 2026 a change (GitHub #2383) was handed in that did not compile for a program with every page in its one process.
    try out.append(arena, .{ .name = "check", .kind = .build, .command = if (change.in_both_forms) try std.mem.concat(arena, u8, &.{ whole, " && zig build crane-check -Dplatform-without=page_processes -j4 --summary line" }) else whole });
    // What no directory of these has: the tests of a tool, or of a module whose directory the change does not ask.
    var apart: std.ArrayList([]const u8) = .empty;
    for (change.tests) |path| {
        const has = if (homeOf(path)) |home| for (directories.items) |d| {
            if (std.mem.eql(u8, d, home)) break true;
        } else false else false;
        if (!has) try apart.append(arena, path);
    }
    if (apart.items.len > 0) try out.append(arena, .{ .name = "repeated", .kind = .repeated, .files = apart.items, .command = try std.fmt.allocPrint(arena, "zig build {s} -j4 --summary line", .{try verifyWords(arena, apart.items, change.touched)}) });
    // A test that never ends is no reason to wait for it fifteen times.
    const of_red = if (change.red_tests.len > 0) try std.fmt.allocPrint(arena, " {s} -Dlaunch-timeout=60", .{try verifyWords(arena, change.red_tests, change.red_touched)}) else "";
    if (of_red.len > 0 or change.red_launcher) try out.append(arena, .{ .name = "red", .kind = .red, .command = try std.fmt.allocPrint(arena, "zig build{s}{s} -j4 --summary line", .{ of_red, if (change.red_launcher) " test-launcher" else "" }) });
    return out.items;
}

/// The step that repeats the tests of `files`, and what it has to know of them.
fn verifyWords(arena: Allocator, files: []const []const u8, touched: ?[]const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "test-verify -Dverify-files={s}{s}{s}", .{ try std.mem.join(arena, ",", files), if (touched != null) " -Dverify-touched=" else "", touched orelse "" });
}

/// The parts of src/ whose tests are in another directory's run than the one of their own name.
const homes = [_][2][]const u8{ .{ "picture", "html" }, .{ "webcrypto", "html" }, .{ "credentials", "html" }, .{ "referrer_policy", "fetch" } };

/// The directory below tests/ whose run (`-Dspec=`) has the program with the tests of `path`, or null for a file of a tool.
/// Asked of the build for each file of src/ that had tests on January 1, 2027. Where it is wrong, the step says by name that
/// none of its programs has the file, and the proof fails.
fn homeOf(path: []const u8) ?[]const u8 {
    if (std.mem.cutPrefix(u8, path, "src/runtime/engines/")) |below| return std.mem.cutScalar(u8, below, '/').?[0];
    if (std.mem.cutPrefix(u8, path, "tests/")) |below| return (std.mem.cutScalar(u8, below, '/') orelse return null)[0];
    const own, _ = std.mem.cutScalar(u8, std.mem.cutPrefix(u8, path, "src/") orelse return null, '/') orelse return null;
    for (homes) |home| if (std.mem.eql(u8, home[0], own)) return home[1];
    return own;
}

fn addOnce(arena: Allocator, names: *std.ArrayList([]const u8), name: []const u8) !void {
    for (names.items) |n| if (std.mem.eql(u8, n, name)) return;
    try names.append(arena, name);
}

// What the jobs said.

/// What stands behind `test.` in a test's name; its file and the structures that it is in stand before.
fn titleOf(name: []const u8) []const u8 {
    const at = std.mem.find(u8, name, ".test.") orelse return name;
    return name[at + ".test.".len ..];
}

/// Titles that `files` have and `names` have not, and the other way round.
fn differences(arena: Allocator, files: []const []const u8, names: []const []const u8) !struct { []const []const u8, []const []const u8 } {
    var ran: std.StringHashMapUnmanaged(bool) = .empty;
    for (names) |n| try ran.put(arena, titleOf(n), false);
    var lacking: std.ArrayList([]const u8) = .empty;
    for (files) |title| if (ran.getPtr(title)) |known| {
        known.* = true;
    } else try lacking.append(arena, title);
    var unknown: std.ArrayList([]const u8) = .empty;
    for (names) |n| if (!ran.get(titleOf(n)).?) try unknown.append(arena, n);
    return .{ lacking.items, unknown.items };
}

/// The tests that failed at the commit before the repair and pass now.
fn turned(arena: Allocator, red: []const results.Failure, passed: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (red) |f| if (f.kind == .@"test") for (f.names) |name| for (passed) |p| if (std.mem.eql(u8, p, name)) try addOnce(arena, &out, name);
    return out.items;
}

/// `passed`, and those of the tests in `found` that the launcher's files have at the tip: its own run there has all of them, and
/// where one fails the whole proof does.
fn withLauncher(r: *const Run, tip: []const u8, paths: []const []const u8, found: []const results.Failure, passed: []const []const u8) ![]const []const u8 {
    var titles: std.array_hash_map.String(void) = .empty;
    for (paths) |p| if (isLauncher(p)) for (try r.titles(tip, p)) |title| try titles.put(r.arena, title, {});
    var out: std.ArrayList([]const u8) = .empty;
    try out.appendSlice(r.arena, passed);
    for (found) |f| if (f.kind == .@"test") for (f.names) |name| if (titles.contains(titleOf(name))) try out.append(r.arena, name);
    return out.items;
}

/// The files that a command, or the log of a job, repeats the tests of.
fn verifyFilesOf(text: []const u8) ?[]const u8 {
    const word = "-Dverify-files=";
    const at = (std.mem.find(u8, text, word) orelse return null) + word.len;
    return text[at .. std.mem.findAnyPos(u8, text, at, " \n") orelse text.len];
}

/// How many tests the launcher says that it had in the program `suite`: those that passed,
/// failed and were left out. The web tests' runner has a program for each of its files, `wpt_runner-<file>`.
fn countedIn(log: []const u8, suite: []const u8) ?u32 {
    var lines = std.mem.splitScalar(u8, log, '\n');
    var found: ?u32 = null;
    while (lines.next()) |line| {
        const rest = std.mem.cutPrefix(u8, line, "test_launcher: ") orelse continue;
        const name, const said = std.mem.cutScalar(u8, rest, ':') orelse continue;
        const one_of_many = if (std.mem.cutPrefix(u8, name, suite["tests-".len..])) |more| std.mem.startsWith(u8, more, "-") else false;
        if (!std.mem.eql(u8, name, suite) and !one_of_many) continue;
        const from = std.mem.find(u8, said, ": PASS ") orelse continue;
        const to = std.mem.findScalarPos(u8, said, from, ';') orelse continue;
        var sum: u32 = 0;
        var words = std.mem.tokenizeAny(u8, said[from + 2 .. to], " ");
        while (words.next()) |w| sum += std.fmt.parseInt(u32, w, 10) catch continue;
        found = (found orelse 0) + sum;
    }
    return found;
}

// The command.

const Run = struct {
    arena: Allocator,
    io: Io,
    git: Git,
    jobs: Jobs,
    settings: *const Settings,
    out: *Io.Writer,
    /// Between two looks at the jobs.
    look_every: Io.Duration = .fromSeconds(3),

    fn say(self: *const Run, comptime text: []const u8, args: anytype) !void {
        try self.out.print(text ++ "\n", args);
        try self.out.flush();
    }

    fn titles(self: *const Run, commit: []const u8, path: []const u8) ![]const []const u8 {
        return reaches.titlesOf(self.arena, self.git, commit, path);
    }

    fn lines(self: *const Run, argv: []const []const u8) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, (try self.git.run(self.arena, argv)) orelse return error.GitFailed, '\n');
        while (it.next()) |l| try out.append(self.arena, l);
        return out.items;
    }
};

/// A job of the command, with what became of it.
const Asked = struct {
    check: Check,
    ask: Ask,
    /// Of the tests that it repeats, as their files have them now.
    titles: []const []const u8 = &.{},
    tries: u8 = 0,
    /// Where it was tried.
    places: std.ArrayList([]const u8) = .empty,
    exit: ?u8 = null,
    log: []const u8 = "",
};

/// How often a job is given that did not begin: its machine was closed, or the line to it was cut.
const tries = 3;

/// `reaches.touched` where the build of `commit` has a word for it.
fn touchedAt(r: *const Run, base: []const u8, commit: []const u8, files: []const []const u8) !?[]const u8 {
    const build = (try reaches.textAt(r.arena, r.git, commit, "build.zig")) orelse return null;
    if (std.mem.find(u8, build, "\"verify-touched\"") == null) return null;
    return try reaches.touched(r.arena, r.git, base, commit, files);
}

/// What a change has to run of the web tests beside main, by the map that main has (tools/merge_gate_ab_dirs.txt).
const WebPlan = struct {
    /// Its folders, or nothing: then it is every fourth file of the list alone, or all of it.
    dirs: []const []const u8,
    is_whole: bool,
    /// The first file that asks for it.
    path: []const u8,
    others: usize,

    fn reach(self: *const WebPlan, arena: Allocator) ![]const u8 {
        if (self.is_whole) return "the whole list";
        if (self.dirs.len == 0) return "every fourth file of the list";
        return std.fmt.allocPrint(arena, "{s} and every fourth file of the list", .{try std.mem.join(arena, ", ", self.dirs)});
    }

    /// What of it `said` does not name: empty where it has all. A folder is named by itself or by one that it is in, and not by one in it:
    /// on January 1, 2027 a change of src/dom/style named a list of files of its own, and two others of css ended the checking build (GitHub #2634).
    fn lacking(self: *const WebPlan, arena: Allocator, said: []const u8) ![]const u8 {
        if (self.is_whole) return if (std.ascii.findIgnoreCase(said, "whole list") != null or std.ascii.findIgnoreCase(said, "whole worklist") != null) "" else "the whole list";
        if (self.dirs.len == 0) return if (said.len == 0) "every fourth file of the list" else "";
        if (std.ascii.findIgnoreCase(said, "whole list") != null or std.ascii.findIgnoreCase(said, "whole worklist") != null) return "";
        var out: std.ArrayList([]const u8) = .empty;
        for (self.dirs) |dir| {
            var words = std.mem.tokenizeAny(u8, said, " \t\r\n,;:()`'\"");
            while (words.next()) |word| {
                const named = std.mem.trimEnd(u8, word, "/.");
                if (named.len > 0 and std.mem.startsWith(u8, dir, named) and (dir.len == named.len or dir[named.len] == '/')) break;
            } else try out.append(arena, dir);
        }
        return std.mem.join(arena, ", ", out.items);
    }
};

/// The plan for a change's files below src/, or null where no web test reaches them.
fn webPlan(r: *const Run, base: []const u8, paths: []const []const u8) !?WebPlan {
    return planOf(r, base, paths, .scripts);
}

/// Where a page's picture is made: a reference test compares two of them, and no script test sees what it sees. On the night of
/// January 1, 2027 a change of how a font's letters are measured ran 881 files of script tests in the folders of its plan and lost
/// nothing; 55 reference tests of the same folders failed behind main (GitHub #2657).
const drawn = [_][]const u8{
    "src/picture/**",
    "src/css/**",
    "src/dom/style/**",
    "src/dom/layout_*",
    "src/dom/*_paint.zig",
    "src/dom/box_*",
    "src/dom/canvas_*",
    "src/dom/clip_shapes.zig",
    "src/dom/context_canvas.zig",
    "src/dom/svg_picture.zig",
    "src/dom/view_transition_pictures.zig",
    "src/dom/float_shapes.zig",
    "src/dom/font_palettes.zig",
    "src/dom/kept_drawing.zig",
    "src/dom/embedded_rendering.zig",
    "src/platform/kit/html_layout/**",
    "src/platform/kit/sfnt/**",
    "src/platform/kit/font_files/**",
    "src/platform/kit/image_*/**",
    "src/platform/adapters/*/fonts.zig",
};

fn isDrawn(path: []const u8) bool {
    return for (drawn) |pattern| {
        if (cost_rows.globMatch(pattern, path)) break true;
    } else false;
}

/// The same for the reference tests, by the same map: its folders that have some of those that main passes.
fn referencePlan(r: *const Run, base: []const u8, paths: []const []const u8) !?WebPlan {
    var of_pictures: std.ArrayList([]const u8) = .empty;
    for (paths) |p| if (isDrawn(p)) try of_pictures.append(r.arena, p);
    var plan_ = (try planOf(r, base, of_pictures.items, .references)) orelse return null;
    if (plan_.is_whole) return plan_;
    const list = (try r.git.run(r.arena, &.{ "show", try std.fmt.allocPrint(r.arena, "{s}:tests/wpt_reference_guard.txt", .{base}) })) orelse return null;
    var has: std.ArrayList([]const u8) = .empty;
    for (plan_.dirs) |dir| if (std.mem.find(u8, list, try std.fmt.allocPrint(r.arena, "\n/{s}/", .{dir})) != null) try has.append(r.arena, dir);
    if (has.items.len == 0) return null;
    plan_.dirs = has.items;
    return plan_;
}

fn planOf(r: *const Run, base: []const u8, paths: []const []const u8, kind: enum { scripts, references }) !?WebPlan {
    const text = (try r.git.run(r.arena, &.{ "show", try std.fmt.allocPrint(r.arena, "{s}:tools/merge_gate_ab_dirs.txt", .{base}) })) orelse return null;
    var problem: ab_dirs.Problem = undefined;
    const map = try ab_dirs.parseMap(r.arena, text, &problem);
    var code: std.ArrayList([]const u8) = .empty;
    for (paths) |p| if (std.mem.startsWith(u8, p, "src/") and !std.mem.endsWith(u8, p, ".md") and !std.mem.endsWith(u8, p, "_test.zig")) try code.append(r.arena, p);
    const plan_ = try ab_dirs.plan(r.arena, map, code.items, null);
    if (!plan_.required() or (kind == .references and !plan_.wide and plan_.dirs.len == 0)) return null;
    // The first file that says so stands for the others.
    const hit = for (plan_.hits) |h| {
        if (if (plan_.wide) h.reach == .wide else if (plan_.dirs.len > 0) h.reach == .dirs else h.reach == .sample) break h.path;
    } else unreachable;
    return .{ .dirs = if (plan_.wide) &.{} else plan_.dirs, .is_whole = plan_.wide, .path = hit, .others = code.items.len - 1 };
}

/// Whether a job that failed says something of the tree: one that a signal or its machine's limit
/// ended is asked again by the next call.
fn isAnswer(arena: Allocator, log: []const u8, code: u8) !bool {
    if (results.beganAt(log) == null) return false;
    return code < 124 or (try results.failures(arena, log, code))[0].kind != .unexplained;
}

/// Ends what an earlier call in this checkout has left at commits that this one does not ask about:
/// the jobs outlive whoever stops the tool, for the next call to find, and would keep this one's waiting for their places.
fn endLeftOver(r: *const Run, place: []const u8, commits: []const []const u8) !void {
    const path = try std.fmt.allocPrint(r.arena, "{s}/last/{s}.txt", .{ r.settings.runs, place });
    const before = Io.Dir.cwd().readFileAlloc(r.io, path, r.arena, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    var each = std.mem.tokenizeScalar(u8, before, '\n');
    while (each.next()) |commit| {
        const is_ours = for (commits) |c| {
            if (std.mem.eql(u8, c, commit)) break true;
        } else false;
        if (is_ours) continue;
        const short = commit[0..@min(9, commit.len)];
        if (try r.jobs.busy(r.arena, commit)) {
            try r.jobs.end(r.arena, commit);
            if (try r.jobs.busy(r.arena, commit))
                try r.say("lander: what an earlier call left at {s} did not end, and this one may have to wait for its places", .{short})
            else
                try r.say("lander: ended what an earlier call left at {s}", .{short});
        }
        // The checkout that its jobs were sent from: who was stopped could not take it away.
        const left = try std.fmt.allocPrint(r.arena, "{s}/{s}-{s}", .{ r.settings.checkouts, place, short });
        if (Io.Dir.cwd().access(r.io, left, .{})) |_| {
            _ = try r.git.run(r.arena, &.{ "worktree", "remove", "--force", left });
        } else |_| {}
    }
    try Io.Dir.cwd().writeFile(r.io, .{ .sub_path = path, .data = try std.mem.join(r.arena, "\n", commits) });
}

/// Has every job done that did not pass at this commit before, and waits for all. What an earlier call repeated may lack
/// some of the tests that the change brings now.
fn finish(r: *const Run, asked: []Asked) !void {
    for (asked) |*a| {
        const passed = switch (try r.jobs.state(r.arena, a.ask)) {
            .ended => |code| if (code != 0)
                a.check.kind == .red and try isAnswer(r.arena, try r.jobs.log(r.arena, a.ask), code)
            else
                a.titles.len == 0 or (try differences(r.arena, a.titles, try results.verified(r.arena, try r.jobs.log(r.arena, a.ask))))[0].len == 0,
            .running => true,
            .absent => false,
        };
        if (!passed) try start(r, a);
    }
    while (true) {
        var waiting = false;
        for (asked) |*a| {
            if (a.exit != null) continue;
            switch (try r.jobs.state(r.arena, a.ask)) {
                .running => waiting = true,
                .absent => if (a.tries < tries) {
                    try start(r, a);
                    waiting = true;
                } else {
                    a.exit = 255;
                },
                .ended => |code| {
                    const log = try r.jobs.log(r.arena, a.ask);
                    if (results.beganAt(log) == null and code != 0 and a.tries < tries) {
                        try start(r, a);
                        waiting = true;
                    } else {
                        a.exit = code;
                        a.log = log;
                    }
                },
            }
        }
        if (!waiting) return;
        Io.sleep(r.io, r.look_every, .awake) catch {};
    }
}

fn start(r: *const Run, a: *Asked) !void {
    // Another tree of its own: the first one may be on the machine that is closed.
    if (a.tries > 0) a.ask.place = try std.fmt.allocPrint(r.arena, "{s}{c}", .{ a.ask.place, 'a' + a.tries });
    a.tries += 1;
    try a.places.append(r.arena, a.ask.place);
    try r.jobs.start(r.arena, a.ask);
}

/// A checkout of `commit`, for the jobs to be sent from.
fn checkout(r: *const Run, name: []const u8, commit: []const u8) ![]const u8 {
    const path = try std.fs.path.join(r.arena, &.{ r.settings.checkouts, name });
    try Io.Dir.cwd().createDirPath(r.io, r.settings.checkouts);
    // One that a command left that was killed.
    if ((try r.git.run(r.arena, &.{ "-C", path, "checkout", "-q", "--detach", commit })) != null) return path;
    if ((try r.git.run(r.arena, &.{ "worktree", "add", "-q", "--force", "--detach", path, commit })) == null) return error.NoCheckout;
    return path;
}

const Below = struct { commit: []const u8, name: []const u8 };

/// What a change stands on: `on_main`, or the newest commit of a tree that is about to land
/// (`Settings.about_to_land`), so that what others changed is not proven once more. It is a
/// commit of that tree's own line, never this change as it was joined there, and `red` has it too.
fn newestBelow(r: *const Run, on_main: []const u8, red: []const u8) !Below {
    var best: Below = .{ .commit = on_main, .name = r.settings.main };
    if (r.settings.about_to_land.len == 0) return best;
    for (try r.lines(try std.mem.concat(r.arena, []const u8, &.{ &.{ "for-each-ref", "--format=%(refname:lstrip=2)" }, r.settings.about_to_land }))) |ref| {
        // Most of them landed long ago, or are another change's.
        const common = (try r.git.run(r.arena, &.{ "merge-base", ref, "HEAD" })) orelse continue;
        if (try r.git.isAncestor(r.arena, common, best.commit) or !try r.git.isAncestor(r.arena, best.commit, ref)) continue;
        for (try r.lines(&.{ "rev-list", "--first-parent", try std.fmt.allocPrint(r.arena, "{s}..{s}", .{ best.commit, ref }) })) |commit| {
            if (!try r.git.isAncestor(r.arena, commit, "HEAD") or !try r.git.isAncestor(r.arena, commit, red)) continue;
            best = .{ .commit = commit, .name = ref };
            break;
        }
    }
    return best;
}

/// `at`: when the change is handed in; null: the clock, once every job has ended.
pub fn prove(r: *const Run, options: Options, at: ?i64) !u8 {
    const arena = r.arena;
    const git = r.git;
    const root = (try git.run(arena, &.{ "rev-parse", "--show-toplevel" })) orelse return refuse(r, "this is no checkout", .{});
    const branch = (try git.run(arena, &.{ "branch", "--show-current" })) orelse "";
    if (branch.len == 0 or std.mem.eql(u8, branch, r.settings.main)) return refuse(r, "not on a change's branch", .{});
    const dirty = (try git.run(arena, &.{ "status", "--porcelain", "--ignore-submodules=all" })) orelse return refuse(r, "git does not say whether the checkout is clean", .{});
    if (dirty.len > 0) return refuse(r, "the checkout is not clean:\n{s}", .{dirty});
    const tip = (try git.commit(arena, "HEAD")).?;
    if (options.base) |rev| if (try git.commit(arena, rev) == null) return refuse(r, "--base={s} is no commit here", .{rev});
    const upon = options.base orelse r.settings.main;
    const on_main = (try git.run(arena, &.{ "merge-base", upon, "HEAD" })) orelse return refuse(r, "no commit in common with {s}", .{upon});
    const below: Below = if (options.base != null) .{ .commit = on_main, .name = upon } else try newestBelow(r, on_main, options.red orelse tip);
    const base = below.commit;
    if (std.mem.eql(u8, base, tip)) return refuse(r, "{s} has nothing that {s} has not", .{ branch, below.name });
    const change_name = change_times.changeName(branch);

    var change: Change = .{ .paths = try r.lines(&.{ "diff", "--name-only", "--no-renames", base, tip }), .also = options.tests };
    var tests: std.ArrayList([]const u8) = .empty;
    for (change.paths) |p| if (reaches.mayHoldTests(p)) {
        if ((try r.titles(tip, p)).len > 0) try tests.append(arena, p);
    };
    change.tests = tests.items;

    // The failing test, or why there is none.
    const red_table = (try git.run(arena, &.{ "show", try std.fmt.allocPrint(arena, "{s}:tools/merge_gate_red_paths.txt", .{base}) })) orelse return refuse(r, "{s} has no tools/merge_gate_red_paths.txt, which says what needs a failing test", .{below.name});
    const code = for (change.paths) |p| {
        if (needsRed(red_table, p)) break p;
    } else null;
    var red: ?[]const u8 = null;
    if (options.red) |rev| {
        red = (try git.commit(arena, rev)) orelse return refuse(r, "--red={s} is no commit here", .{rev});
        if (std.mem.eql(u8, red.?, tip) or !try git.isAncestor(arena, red.?, tip)) return refuse(r, "--red={s} is not a commit before this one", .{rev});
        var red_tests: std.ArrayList([]const u8) = .empty;
        for (try r.lines(&.{ "diff", "--name-only", "--no-renames", "--diff-filter=AMR", base, red.? })) |p| {
            // What came with main after that commit differs there too, and is not this change's.
            const is_own = for (change.paths) |own| {
                if (std.mem.eql(u8, own, p)) break true;
            } else false;
            if (!is_own) continue;
            if (isLauncher(p) and (try r.titles(red.?, p)).len > 0) change.red_launcher = true;
            if (reaches.mayHoldTests(p) and (try r.titles(red.?, p)).len > 0) try red_tests.append(arena, p);
        }
        change.red_tests = red_tests.items;
        if (red_tests.items.len == 0 and !change.red_launcher) return refuse(r, "at {s} no test differs from {s}'s: commit the failing test before the repair", .{ rev, below.name });
    } else if (code != null and options.no_red == null)
        return refuse(r, "{s} changed, and no failing test is named: --red=<the commit that has the test and not the repair>, or --no-red=<why nothing could fail>", .{code.?});

    if (options.message) |file| {
        if (!std.fs.path.isAbsolute(file)) return refuse(r, "--message={s}: the whole path, for whoever lands it", .{file});
        const argv = try settings_.fill(arena, r.settings.message_check, &.{.{ "{file}", file }});
        const checked = try std.process.run(arena, r.io, .{ .argv = argv });
        if (!checked.term.success()) return refuse(r, "the message is not ready:\n{s}{s}", .{ checked.stdout, checked.stderr });
        const text = try Io.Dir.cwd().readFileAlloc(r.io, file, arena, .limited(1 << 20));
        if (!isMessageOf(branch, text)) return refuse(r, "the message is another change's: this one's begins with \"Merge {s} \": {s}", .{ branch, file });
    }

    // A quick build (docs/building.md) answers who made the change, between two edits. What is handed in was said by the programs that ship.
    for ([_][]const u8{ options.web, options.reference, options.web_less }, [_][]const u8{ "web", "reference", "web-less" }) |said, option|
        for ([_][]const u8{ "quick build", "quick-build", "quick-release", "quick runner" }) |word| if (std.ascii.findIgnoreCase(said, word) != null)
            return refuse(r, "--{s}= says what a comparison with a quick build said (\"{s}\"): a comparison that is handed in has the program that ships on both sides", .{ option, word });
    // Which web tests the change has to run beside main, before anything else of it begins; whoever hands it in says what they said.
    var web = options.web;
    if (try webPlan(r, base, change.paths)) |plan_| {
        const others = if (plan_.others > 0) try std.fmt.allocPrint(arena, " and {d} more", .{plan_.others}) else "";
        try r.say("the web tests that this change reaches: {s} ({s}{s})", .{ try plan_.reach(arena), plan_.path, others });
        try r.say("  merge_gate --ab-plan --tip={s} has the options of wpt_ab for them", .{tip[0..9]});
        const lacking = try plan_.lacking(arena, options.web);
        if (options.message != null and lacking.len > 0) {
            if (options.web_less.len == 0) return refuse(r, "--web names no run of {s}: --web='<the folders that ran beside main, and what they said>', and where fewer ran than the plan has, --web-less='<why>'", .{lacking});
            web = if (options.web.len > 0) try std.fmt.allocPrint(arena, "{s}; fewer than the plan, without {s}: {s}", .{ options.web, lacking, options.web_less }) else try std.fmt.allocPrint(arena, "none ran, and the plan has {s}: {s}", .{ lacking, options.web_less });
        }
    }

    if (try referencePlan(r, base, change.paths)) |plan_| {
        const has = if (plan_.is_whole) "the whole list" else try std.mem.join(arena, ", ", plan_.dirs);
        const others = if (plan_.others > 0) try std.fmt.allocPrint(arena, " and {d} more", .{plan_.others}) else "";
        try r.say("the reference tests that this change reaches: {s} ({s}{s})", .{ has, plan_.path, others });
        const lacking = try plan_.lacking(arena, options.reference);
        if (options.message != null and lacking.len > 0 and options.web_less.len == 0) return refuse(r, "--reference names no run of {s}: --reference='<the folders whose reference tests ran, and what they said>', and where fewer ran than the plan has, --web-less='<why>'", .{lacking});
        const what = if (lacking.len == 0)
            options.reference
        else if (options.reference.len > 0)
            try std.fmt.allocPrint(arena, "{s}; fewer than the plan, without {s}: {s}", .{ options.reference, lacking, options.web_less })
        else
            try std.fmt.allocPrint(arena, "none ran, and the plan has {s}: {s}", .{ lacking, options.web_less });
        web = try std.fmt.allocPrint(arena, "{s}{s}reference tests: {s}", .{ web, if (web.len > 0) "; " else "", what });
    } else if (options.reference.len > 0) web = try std.fmt.allocPrint(arena, "{s}{s}reference tests: {s}", .{ web, if (web.len > 0) "; " else "", options.reference });

    if (options.rides) {
        const file = options.message orelse return refuse(r, "--rides hands in: it needs --message=<file>", .{});
        for (change.paths) |p| if (!reaches.isText(p)) return refuse(r, "--rides: {s} is no text that nothing but its round has to look at", .{p});
        var o = options;
        o.no_red = options.no_red orelse "text alone";
        o.web = web;
        try handIn(r, change_name, branch, tip, file, o, if (try git.isAncestor(arena, base, r.settings.main)) null else base, &.{}, &.{}, &.{}, at orelse Io.Clock.real.now(r.io).toSeconds());
        try r.say("lander: {s} {s} is handed in, and lands with the next round", .{ change_name, tip[0..9] });
        return 0;
    }

    change.touched = try touchedAt(r, base, tip, change.tests);
    if (red) |commit| change.red_touched = try touchedAt(r, base, commit, change.red_tests);
    for (change.paths) |path| if (std.mem.endsWith(u8, path, ".zig")) {
        if (!std.mem.startsWith(u8, path, "src/process/") and std.mem.find(u8, (try reaches.textAt(arena, git, tip, path)) orelse "", "page_processes") == null) continue;
        change.in_both_forms = true;
        break;
    };
    change.analyzed_tests = std.mem.find(u8, (try reaches.textAt(arena, git, tip, "build.zig")) orelse "", "\"analyzed-tests\"") != null;
    const checks = try plan(arena, change);
    const asked = try arena.alloc(Asked, checks.len);
    const place = std.fs.path.basename(root);
    const of_mine = try std.fmt.allocPrint(arena, "{s}/last/{s}", .{ r.settings.runs, place });
    try Io.Dir.cwd().createDirPath(r.io, std.fs.path.dirname(of_mine).?);
    // Held until this call ends, however it ends. On December 31, 2026 a second branch was proven in the same checkout
    // while the first one's jobs ran, and ended them, for they looked like what a stopped call had left.
    const under_way: ?Io.File = Io.Dir.cwd().createFile(r.io, try std.fmt.allocPrint(arena, "{s}.lock", .{of_mine}), .{ .lock = .exclusive, .lock_nonblocking = true }) catch |err| switch (err) {
        error.WouldBlock => null,
        else => return err,
    };
    defer if (under_way) |file| file.close(r.io);
    if (under_way == null) {
        const theirs = Io.Dir.cwd().readFileAlloc(r.io, try std.fmt.allocPrint(arena, "{s}.txt", .{of_mine}), arena, .limited(1 << 16)) catch "";
        if (std.mem.find(u8, theirs, tip) == null)
            return refuse(r, "another proof is under way in this checkout, at {s}, and this one would end its jobs: wait until it has ended, stop it if nobody needs it, or prove {s} in a checkout of its own", .{ theirs[0..@min(9, theirs.len)], branch });
    } else try endLeftOver(r, place, if (red) |commit| &.{ tip, commit } else &.{tip});
    // For each commit its own: another command may be under way for the same tree.
    const here = try checkout(r, try std.fmt.allocPrint(arena, "{s}-{s}", .{ place, tip[0..9] }), tip);
    defer _ = git.run(arena, &.{ "worktree", "remove", "--force", here }) catch {};
    const there = if (red) |commit| try checkout(r, try std.fmt.allocPrint(arena, "{s}-{s}", .{ place, commit[0..9] }), commit) else here;
    defer if (red != null) {
        _ = git.run(arena, &.{ "worktree", "remove", "--force", there }) catch {};
    };
    for (checks, asked, 1..) |c, *a, n| {
        const at_red = c.kind == .red;
        a.* = .{
            .check = c,
            .ask = .{
                .name = c.name,
                .commit = if (at_red) red.? else tip,
                .checkout = if (at_red) there else here,
                .place = try placeOf(arena, place, n),
                .command = c.command,
                // It is a ticket: whichever machine has room.
                .held = false,
            },
        };
    }
    for (asked) |*a| {
        var of: std.ArrayList([]const u8) = .empty;
        for (a.check.files) |path| try of.appendSlice(arena, try r.titles(tip, path));
        a.titles = of.items;
    }
    try finish(r, asked);

    // What they said.
    var bad: usize = 0;
    var repeated: std.ArrayList([]const u8) = .empty;
    for (asked) |*a| if (a.check.files.len > 0) try repeated.appendSlice(arena, try results.verified(arena, a.log));
    const passed = repeated.items;
    var passed_count = passed.len;
    var turned_names: []const []const u8 = &.{};
    var known: std.ArrayList([]const u8) = .empty;
    for (asked) |*a| {
        const job = results.parseJob(a.log) catch null;
        const found = try results.failures(arena, a.log, a.exit);
        if (job != null and (!job.?.clean or !std.mem.eql(u8, job.?.commit, a.ask.commit))) {
            try r.say("== {s}: it ran at {s}{s}, not at {s}: {s}", .{ a.check.name, job.?.commit[0..9], if (job.?.clean) "" else " with changes", a.ask.commit[0..9], try logOf(r, a) });
            bad += 1;
        } else if (a.check.kind == .red) {
            turned_names = try turned(arena, found, if (change.red_launcher) try withLauncher(r, tip, change.paths, found, passed) else passed);
            if (turned_names.len > 0) continue;
            bad += 1;
            try r.say("== red: at {s} no test failed that passes now: {s}", .{ a.ask.commit[0..9], try logOf(r, a) });
            try results.write(r.out, found);
        } else if ((found.len > 0 or a.exit != 0) and !try isKnown(r, a, found, &known)) {
            bad += 1;
            try r.say("== {s}: {s}", .{ a.check.name, try logOf(r, a) });
            try results.write(r.out, found);
        } else {
            if (a.check.files.len > 0) {
                const lacking, const unknown = try differences(arena, a.titles, try results.verified(arena, a.log));
                // A kept job was asked for the files that the change had then; what landed since is no longer among them.
                const fell_away = unknown.len > 0 and !std.mem.eql(u8, verifyFilesOf(a.log) orelse verifyFilesOf(a.check.command).?, verifyFilesOf(a.check.command).?);
                if (lacking.len > 0 or unknown.len > 0 and !fell_away) {
                    bad += 1;
                    try r.say("== {s}: what it repeated are not the tests that the files have: {s}", .{ a.check.name, try logOf(r, a) });
                    for (lacking) |t| try r.say("  it did not run: {s}", .{t});
                    if (!fell_away) for (unknown) |t| try r.say("  no file has it: {s}", .{t});
                    continue;
                }
                passed_count -= @intCast(unknown.len);
            }
            if (a.check.kind == .directory) {
                const directory = a.check.name["tests-".len..];
                var written_: usize = 0;
                for (try r.lines(&.{ "ls-tree", "-r", "--name-only", tip, "--", try std.fmt.allocPrint(arena, "tests/{s}/", .{directory}) })) |p| {
                    if (std.mem.endsWith(u8, p, "_test.zig")) written_ += (try r.titles(tip, p)).len;
                }
                const ran = countedIn(a.log, a.check.name) orelse 0;
                if (ran >= written_) continue;
                bad += 1;
                try r.say("== {s}: {d} tests ran, and its files have {d}: {s}", .{ a.check.name, ran, written_, try logOf(r, a) });
            }
        }
    }
    if (bad > 0) {
        try r.say("lander: {s} {s}: {d} of {d} jobs failed; the same command at this commit asks for what failed alone", .{ change_name, tip[0..9], bad, asked.len });
        return 1;
    }
    for (known.items) |k| {
        const name, const issue = std.mem.cutScalar(u8, k, '\t').?;
        try r.say("known: {s}: {s}", .{ name, issue });
    }
    const file = options.message orelse {
        try r.say("lander: {s} {s}: {d} jobs passed; with --message=<file> it is handed in", .{ change_name, tip[0..9], asked.len });
        return 0;
    };
    const stands_on: ?[]const u8 = if (try git.isAncestor(arena, base, r.settings.main)) null else base;
    var said = options;
    said.web = web;
    try handIn(r, change_name, branch, tip, file, said, stands_on, asked, turned_names, known.items, at orelse Io.Clock.real.now(r.io).toSeconds());
    if (r.settings.drop.len > 0) {
        var places: std.ArrayList([]const u8) = .empty;
        // An earlier call of the same change may have been the one that started them.
        for (asked, 1..) |*a, n| {
            try addOnce(arena, &places, try placeOf(arena, place, n));
            for (a.places.items) |p| try addOnce(arena, &places, p);
        }
        // What passed is kept in the logs. A tree that is not taken away is no fault of the change's.
        _ = std.process.run(arena, r.io, .{ .argv = try settings_.spread(arena, r.settings.drop, "{places}", places.items) }) catch {};
    }
    try r.say("lander: {s} {s} is handed in: {d} jobs passed, {d} tests repeated{s}{s}", .{
        change_name,
        tip[0..9],
        asked.len,
        passed_count,
        if (red != null) try std.fmt.allocPrint(arena, ", {d} seen to fail at {s}", .{ turned_names.len, red.?[0..9] }) else "",
        if (stands_on) |s| try std.fmt.allocPrint(arena, ", compared with {s} {s}, which main has to have first", .{ below.name, s[0..9] }) else "",
    });
    return 0;
}

fn placeOf(arena: Allocator, of: []const u8, n: usize) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}-p{d}", .{ of, n });
}

/// What whoever lands a change is told of it.
pub const Paper = struct {
    change: []const u8,
    branch: []const u8,
    commit: []const u8,
    message: []const u8,
    /// Seconds since 1970.
    at: i64,
    red: ?struct { commit: []const u8, log: []const u8, tests: []const []const u8 } = null,
    no_red: ?[]const u8 = null,
    logs: []const []const u8 = &.{},
    /// The commit that it was compared with, where main did not have that one yet.
    base: ?[]const u8 = null,
    /// It takes another change out of main again.
    takes_out: bool = false,
    /// It lands with the next round, and begins none by itself.
    rides: bool = false,
    /// `Options.web`.
    web: []const u8 = "",
    /// What failed in a run of the proof and passed alone in it, and had an issue already: "<test>\t#<issue>".
    known: []const []const u8 = &.{},
};

/// Whether nothing failed in `a` but tests that stand in the landing program's `known.txt` with their issue, and that passed
/// alone right behind, or whose own words stand there; they go into `into`. In the week before January 1, 2027 four proofs of changes that had nothing to do with
/// such a test ended by one, and each lane proved the whole again. One that fails alone too may be the change's own doing.
fn isKnown(r: *const Run, a: *const Asked, found: []const results.Failure, into: *std.ArrayList([]const u8)) !bool {
    // The tests that the change brings are to pass each time, and what stands behind the tests in a command has not run.
    if (found.len == 0 or a.check.kind == .repeated or std.mem.find(u8, a.check.command, " && ") != null) return false;
    const text = Io.Dir.cwd().readFileAlloc(r.io, try std.fs.path.join(r.arena, &.{ r.settings.state, "known.txt" }), r.arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    var names: std.ArrayList([]const u8) = .empty;
    for (found) |several| for (try results.apart(r.arena, several)) |f| {
        var lines_ = std.mem.tokenizeAny(u8, text, "\r\n");
        const line = while (lines_.next()) |l| {
            const name, const issue = std.mem.cutScalar(u8, l, '\t') orelse continue;
            if (!std.mem.startsWith(u8, issue, "#")) continue;
            // What it says has the issue: that is main's, and may fail each time.
            if (results.saysKnown(name, f)) break try std.fmt.allocPrint(r.arena, "{s}\t{s}", .{ f.names[0], issue });
            if (results.passedAlone(f) and std.mem.eql(u8, name, f.names[0])) break l;
        } else return false;
        try names.append(r.arena, line);
    };
    try into.appendSlice(r.arena, names.items);
    return true;
}

/// Whether a message may be the one of `branch`: its first line names no other one. Whoever joins the change
/// writes the branch and the commit into that line, so another change's words would land under its name.
pub fn isMessageOf(branch: []const u8, message: []const u8) bool {
    const first = message[0 .. std.mem.findScalar(u8, message, '\n') orelse message.len];
    return std.mem.eql(u8, change_times.mergedBranch(first) orelse return true, branch);
}

/// The change's paper, and its branch, by which whoever lands it finds it.
pub fn writePaper(arena: Allocator, io: Io, git: Git, settings: *const Settings, paper: Paper) !void {
    try Io.Dir.cwd().createDirPath(io, settings.ready);
    // The paper first: whoever sees the branch finds it.
    const text = try std.json.Stringify.valueAlloc(arena, paper, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/{s}.json", .{ settings.ready, paper.change }), .data = text });
    if ((try git.run(arena, &.{ "update-ref", "-m", "lander: handed in", try std.fmt.allocPrint(arena, "refs/heads/ready/{s}", .{paper.change}), paper.commit })) == null) return error.ReadyNotMoved;
}

fn handIn(r: *const Run, change: []const u8, branch: []const u8, tip: []const u8, message: []const u8, options: Options, base: ?[]const u8, asked: []const Asked, tests: []const []const u8, known_tests: []const []const u8, now: i64) !void {
    const arena = r.arena;
    var paper: Paper = .{ .change = change, .branch = branch, .commit = tip, .message = message, .at = now, .no_red = options.no_red, .base = base, .rides = options.rides, .web = options.web, .known = known_tests };
    var logs: std.ArrayList([]const u8) = .empty;
    var times: std.ArrayList(change_times.Record) = .empty;
    const known = try change_times.parse(arena, Io.Dir.cwd().readFileAlloc(r.io, r.settings.events, arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    });
    if (try change_times.startedAt(arena, r.git, known.records, branch, tip, base orelse r.settings.main)) |s| try times.append(arena, s);
    var green: ?i64 = null;
    for (asked) |*a| {
        const path = try logOf(r, a);
        const ended = (results.parseJob(a.log) catch continue).ended;
        if (a.check.kind == .red) {
            paper.red = .{ .commit = a.ask.commit, .log = path, .tests = tests };
            try times.append(arena, .{ .change = change, .commit = tip, .event = .red, .at = ended, .from = try std.fmt.allocPrint(arena, "the job at {s}", .{a.ask.commit[0..9]}) });
        } else {
            try logs.append(arena, path);
            green = @max(green orelse ended, ended);
        }
    }
    paper.logs = logs.items;
    if (green) |at| try times.append(arena, .{ .change = change, .commit = tip, .event = .green, .at = at, .from = "the last job" });
    try times.append(arena, .{ .change = change, .commit = tip, .event = .@"handed-in", .at = now });

    // Its message as it is now: a lane writes the next change's into the same file, before this one has landed.
    try Io.Dir.cwd().createDirPath(r.io, r.settings.ready);
    paper.message = try std.fmt.allocPrint(arena, "{s}/{s}.message.txt", .{ r.settings.ready, change });
    const beside = try std.mem.concat(arena, u8, &.{ paper.message, ".new" });
    try Io.Dir.cwd().writeFile(r.io, .{ .sub_path = beside, .data = try Io.Dir.cwd().readFileAlloc(r.io, message, arena, .limited(1 << 20)) });
    try Io.Dir.rename(.cwd(), beside, .cwd(), paper.message, r.io);
    try writePaper(arena, r.io, r.git, r.settings, paper);
    _ = try change_times.append(arena, r.io, r.settings.events, times.items);
}

fn logOf(r: *const Run, a: *const Asked) ![]const u8 {
    return std.fmt.allocPrint(r.arena, "{s}/{s}/{s}.log", .{ r.settings.runs, a.ask.commit, a.ask.name });
}

fn refuse(r: *const Run, comptime text: []const u8, args: anytype) !u8 {
    try r.say("lander: " ++ text, args);
    return 1;
}

const testing = std.testing;

fn listOf(arena: Allocator, checks: []const Check) ![]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (checks) |c| try out.append(arena, c.name);
    return std.mem.join(arena, " ", out.items);
}

test "a change's jobs come from its files" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const engine = try plan(arena, .{
        .paths = &.{ "src/dom/node.zig", "tests/dom/node_test.zig", "tests/v8/a_test.zig", "docs/x.md" },
        .tests = &.{ "tests/dom/node_test.zig", "tests/v8/a_test.zig" },
        .red_tests = &.{"tests/dom/node_test.zig"},
        .also = &.{"browser"},
    });
    try testing.expectEqualStrings("tests-browser tests-dom tests-html tests-v8 check red", try listOf(arena, engine));
    try testing.expectEqualStrings("zig build test-browser -Dlaunch-seed=random -j4 --summary line", engine[0].command);
    try testing.expectEqualStrings("zig build test-launch test-verify -Dverify-files=tests/dom/node_test.zig -Dspec=dom -Dlaunch-seed=random -j4 --summary line", engine[1].command);
    try testing.expectEqualStrings("zig build test-launch -Dspec=html -Dlaunch-seed=random -j4 --summary line", engine[2].command);
    try testing.expectEqualStrings("zig build test-launch test-verify -Dverify-files=tests/v8/a_test.zig -Dspec=v8 -Dlaunch-seed=random -j4 --summary line", engine[3].command);
    // The tests that read all sources are part of the check, as the lints are; where they have a job of their own, once is enough.
    try testing.expectEqualStrings("zig build crane-check lints test-launch -Dspec=infra -Dlaunch-seed=random -j4 --summary line", engine[4].command);
    // What the switch takes out has to compile in both forms before it is handed in.
    try testing.expectEqualStrings("zig build crane-check lints test-launch -Dspec=infra -Dlaunch-seed=random -j4 --summary line && zig build crane-check -Dplatform-without=page_processes -j4 --summary line", (try plan(arena, .{ .paths = &.{"src/dom/node.zig"}, .in_both_forms = true }))[2].command);
    const infra = try plan(arena, .{ .paths = &.{"tests/infra/a_test.zig"} });
    try testing.expectEqualStrings("tests-infra check", try listOf(arena, infra));
    try testing.expectEqualStrings("zig build crane-check lints -j4 --summary line", infra[1].command);
    const text = try plan(arena, .{ .paths = &.{ "docs/x.md", "README.md" } });
    try testing.expectEqualStrings("check", try listOf(arena, text));
    try testing.expectEqualStrings("zig build lints -j4 --summary line", text[0].command);
    // What the build reads is more than a document.
    try testing.expect(!reaches.isDocument("src/devtools/README.md"));
    // Whoever touches the processes, what stands on them or their tests hears whether the tests of a Crane without them compile.
    const both = "zig build test-browser -Dlaunch-seed=random -j4 --summary line && zig build check-tests -Dspec=browser -Dplatform-without=page_processes -j4 --summary line";
    for ([_][]const u8{ "src/process/x.zig", "src/browser/x.zig", "src/devtools/x.zig", "src/platform/x.zig", "tests/browser/x_test.zig", "tests/devtools/x_test.zig" }) |path| {
        const without = try plan(arena, .{ .paths = &.{path}, .also = &.{"browser"} });
        try testing.expectEqualStrings(both, without[0].command);
    }
    // Nobody runs the second form here: its analysis says whether it compiles.
    const analyzed = try plan(arena, .{ .paths = &.{"src/devtools/x.zig"}, .also = &.{"dom"}, .analyzed_tests = true });
    try testing.expectEqualStrings("zig build test-launch -Dspec=dom -Dlaunch-seed=random -j4 --summary line && zig build check-tests -Danalyzed-tests -Dspec=dom -Dplatform-without=page_processes -j4 --summary line", analyzed[0].command);
    try testing.expectEqualStrings("zig build test-browser -Dlaunch-seed=random -j4 --summary line", (try plan(arena, .{ .paths = &.{"src/browser/AGENTS.md"}, .also = &.{"browser"} }))[0].command);
    try testing.expectEqualStrings("tests-storage check", try listOf(arena, try plan(arena, .{ .paths = &.{"src/storage/x/y.zig"} })));
    // A list that the tools' tests hold against the tree is asked for, though no code changed.
    for ([_][]const u8{ "tools/merge_gate_ab_dirs.txt", "tests/wpt_0_1_worklist.txt", "tools/wpt_subset.py", "tests/wpt_guard.txt", "tests/wpt_reference_guard.txt" }) |path| {
        const list = try plan(arena, .{ .paths = &.{ path, "src/dom/node.zig" } });
        try testing.expectEqualStrings("tests-dom tests-html lists check", try listOf(arena, list));
        try testing.expect(std.mem.find(u8, list[2].command, "-Dtest-filter='ab_dirs.test.*'") != null and std.mem.find(u8, list[2].command, "-Dtest-filter='config.test.*'") != null);
    }
    try testing.expectEqualStrings("tests-html check", try listOf(arena, try plan(arena, .{ .paths = &.{"src/platform/kit/html_layout/block.zig"} })));
}

test "the launcher's own tests run by a step of theirs, at the tip and at the commit of the failing one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    try lane.repository.do(&.{ "switch", "-q", "-C", "lane/x", "main" });
    try lane.write("tools/test_launcher/order.zig", "test \"a note is kept\" {}\n");
    lane.red = try lane.repository.commit("red", 1_700_000_200);
    try lane.write("tools/test_launcher/order.zig", "// repaired\ntest \"a note is kept\" {}\n");
    lane.tip = try lane.repository.commit("green", 1_700_000_300);
    const fails = "test\n+- test-launcher\n   +- run test test_launcher 3 pass, 1 fail (4 total)\nerror: 'order.test.a note is kept' failed:\n       expected 1, found 2\nfailed command: x";
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{
        .{ .name = "launcher", .log = try lane.log(lane.tip, 0, "") },
        .{ .name = "check", .log = try lane.log(lane.tip, 0, "") },
        .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, fails) },
    } };
    defer fake.deinit();
    try testing.expectEqual(0, try lane.prove_(&fake, .{ .red = "HEAD~1", .message = try lane.message() }));
    try lane.expectSaid("is handed in: 3 jobs passed, 0 tests repeated, 1 seen to fail at ");
    for (fake.started.items) |j| if (std.mem.eql(u8, j.name, "launcher") or std.mem.eql(u8, j.name, "red")) try testing.expectEqualStrings("zig build test-launcher -j4 --summary line", j.command);
    // One that fails there and is no test of the change says nothing of it.
    fake.ends = &.{.{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, "test\n+- run test test_launcher 3 pass, 1 fail (4 total)\nerror: 'order.test.another' failed:\nfailed command: x") }};
    try lane.write("tools/test_launcher/order.zig", "// repaired twice\ntest \"a note is kept\" {}\n");
    lane.tip = try lane.repository.commit("green again", 1_700_000_400);
    try testing.expect(try lane.prove_(&fake, .{ .red = "HEAD~2" }) != 0);
}

test "a test of the launcher beside one of a directory: one command has both at the commit of the failing one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const both = try plan(arena, .{
        .paths = &.{ "tests/dom/node_test.zig", "tools/test_launcher/order.zig" },
        .tests = &.{"tests/dom/node_test.zig"},
        .red_tests = &.{"tests/dom/node_test.zig"},
        .red_launcher = true,
    });
    try testing.expectEqualStrings("tests-dom launcher check red", try listOf(arena, both));
    try testing.expectEqualStrings("zig build test-verify -Dverify-files=tests/dom/node_test.zig -Dlaunch-timeout=60 test-launcher -j4 --summary line", both[3].command);
}

test "a changed test is repeated by the command that makes its program, and by one of its own where no directory of the change does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const files = [_][]const u8{ "tests/browser/x_test.zig", "tests/dom/node_test.zig", "src/dom/node.zig", "tools/lander/prove.zig", "src/picture/raster/scan.zig", "src/runtime/engines/v8/heap.zig" };
    // (The first is one of the processes' files: what stands behind the commands for these is another test's.)
    const checks = try plan(arena, .{ .paths = files[1..], .tests = &files, .touched = "1f", .also = &.{"browser"} });
    try testing.expectEqualStrings("tests-browser tests-dom tests-html tests-v8 tests-runtime check repeated", try listOf(arena, checks));
    try testing.expectEqualStrings("zig build test-browser test-verify -Dverify-files=tests/browser/x_test.zig -Dverify-touched=1f -Dlaunch-seed=random -j4 --summary line", checks[0].command);
    try testing.expectEqualStrings("zig build test-launch test-verify -Dverify-files=tests/dom/node_test.zig,src/dom/node.zig -Dverify-touched=1f -Dspec=dom -Dlaunch-seed=random -j4 --summary line", checks[1].command);
    try testing.expectEqualStrings("zig build test-launch test-verify -Dverify-files=src/picture/raster/scan.zig -Dverify-touched=1f -Dspec=html -Dlaunch-seed=random -j4 --summary line", checks[2].command);
    try testing.expectEqualStrings("zig build test-launch test-verify -Dverify-files=src/runtime/engines/v8/heap.zig -Dverify-touched=1f -Dspec=v8 -Dlaunch-seed=random -j4 --summary line", checks[3].command);
    try testing.expectEqualStrings("zig build test-launch -Dspec=runtime -Dlaunch-seed=random -j4 --summary line", checks[4].command);
    try testing.expectEqualStrings("zig build test-verify -Dverify-files=tools/lander/prove.zig -Dverify-touched=1f -j4 --summary line", checks[6].command);
    // Each file is repeated once.
    for (files) |file| {
        var n: usize = 0;
        for (checks) |c| n += std.mem.count(u8, c.command, file);
        try testing.expectEqual(1, n);
    }
}

test "code needs a failing test; documents, tests and data do not" {
    const table = "# code\nsrc/**\tproduct\ntools/**\ttools\n!tools/**.txt\tdata\n";
    try testing.expect(needsRed(table, "src/dom/x.zig"));
    try testing.expect(needsRed(table, "tools/x.zig"));
    for ([_][]const u8{ "tools/x.txt", "docs/x.md", "tests/dom/x_test.zig", "README.md", "build.zig" }) |p| try testing.expect(!needsRed(table, p));
}

test "the tests that ran are held against those that the files have, both ways" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const lacking, const unknown = try differences(arena, &.{ "one", "two" }, &.{ "a_test.test.one", "nav.b_test.Inner.test.three" });
    try testing.expectEqualDeep(@as([]const []const u8, &.{"two"}), lacking);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"nav.b_test.Inner.test.three"}), unknown);
    const log =
        \\test_launcher: tests-dom: verify 6 tests from 2 files: each file's 10 times
        \\test_launcher: tests-dom: seed 0x7ac, batch 1: PASS 1437 SKIP 3 FAIL 0 ORDER-DEPENDENT 0 FLAKY 0 NOT-RUN 0 LAUNCHER-ERROR 0; wall 54.9 s, 3362 processes
        \\test_launcher: tests-dom-late: seed 0x7ac, batch 1: PASS 5 SKIP 0 FAIL 0; wall 1 s
    ;
    try testing.expectEqual(1440, countedIn(log, "tests-dom").?);
    try testing.expectEqual(null, countedIn(log, "tests-html"));
    // The programs of the web tests' runner have a name for each of its files.
    const runner =
        \\test_launcher: wpt_runner-handle_gate: seed 0x7ac, batch 10: PASS 12 SKIP 0 FAIL 0; wall 1 s
        \\test_launcher: wpt_runner-memory: seed 0x7ac, batch 10: PASS 4 SKIP 1 FAIL 0; wall 1 s
    ;
    try testing.expectEqual(17, countedIn(runner, "tests-wpt_runner").?);
}

/// A repository with a change that has its failing test in one commit and the repair in the next.
const Lane = struct {
    arena: Allocator,
    repository: change_times.Repository,
    red: []const u8,
    tip: []const u8,
    settings: Settings,
    text: Io.Writer.Allocating,

    fn init(arena: Allocator, sub_path: []const u8) !Lane {
        const r: change_times.Repository = try .init(arena, sub_path);
        const here = (try r.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?;
        var self: Lane = .{
            .arena = arena,
            .repository = r,
            .red = undefined,
            .tip = undefined,
            .settings = .{
                .events = try std.fmt.allocPrint(arena, "{s}/../{s}-out/events.jsonl", .{ here, sub_path }),
                .ready = try std.fmt.allocPrint(arena, "{s}/../{s}-out/ready", .{ here, sub_path }),
                .runs = try std.fmt.allocPrint(arena, "{s}/../{s}-out/runs", .{ here, sub_path }),
                .state = try std.fmt.allocPrint(arena, "{s}/../{s}-out/state", .{ here, sub_path }),
                .checkouts = try std.fmt.allocPrint(arena, "{s}/../{s}-out/checkouts", .{ here, sub_path }),
                .job = &.{},
                .message_check = &.{ "test", "-s", "{file}" },
                .drop = try arena.dupe([]const u8, &.{ "sh", "-c", try std.fmt.allocPrint(arena, "echo \"$@\" >> {s}/../{s}-out/dropped", .{ here, sub_path }), "sh", "{places}" }),
            },
            .text = .init(arena),
        };
        try self.write("tools/merge_gate_red_paths.txt", "src/**\tproduct\n");
        _ = try r.commit("main's", 1_700_000_100);
        try r.do(&.{ "switch", "-q", "-c", "lane/x" });
        try self.write("tests/csp/a_test.zig", "test \"one\" {}\ntest \"two\" {}\n");
        self.red = try r.commit("red", 1_700_000_200);
        try self.write("src/csp/a.zig", "// repaired\n");
        self.tip = try r.commit("green", 1_700_000_300);
        return self;
    }

    fn write(self: *Lane, path: []const u8, text: []const u8) !void {
        const whole = try std.fs.path.join(self.arena, &.{ self.repository.git.dir, path });
        try Io.Dir.cwd().createDirPath(testing.io, std.fs.path.dirname(whole).?);
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = whole, .data = text });
        try self.repository.do(&.{ "add", "--", path });
    }

    fn log(self: *Lane, commit: []const u8, exit: u8, said: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "crane-remote: tree {s} clean\n{s}\ncrane-remote: exit {d} at 3:51 PM ET 2026-12-28\n", .{ commit, said, exit });
    }

    fn prove_(self: *Lane, fake: *jobs_.Fake, options: Options) !u8 {
        self.text.clearRetainingCapacity();
        return prove(&.{
            .arena = self.arena,
            .io = testing.io,
            .git = self.repository.git,
            .jobs = fake.jobs(),
            .settings = &self.settings,
            .out = &self.text.writer,
            .look_every = .zero,
        }, options, 1_798_500_000);
    }

    fn expectSaid(self: *Lane, words: []const u8) !void {
        if (std.mem.find(u8, self.text.written(), words) != null) return;
        std.debug.print("not said: {s}\nbut:\n{s}\n", .{ words, self.text.written() });
        return error.NotSaid;
    }

    fn message(self: *Lane) ![]const u8 {
        const path = try std.fmt.allocPrint(self.arena, "{s}/message.txt", .{std.fs.path.dirname(self.settings.events).?});
        try Io.Dir.cwd().createDirPath(testing.io, std.fs.path.dirname(path).?);
        const branch = (try self.repository.git.run(self.arena, &.{ "branch", "--show-current" })).?;
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = try std.fmt.allocPrint(self.arena, "Merge {s}: a change\n", .{branch}) });
        return path;
    }

    fn deinit(self: *Lane) void {
        Io.Dir.cwd().deleteTree(testing.io, std.fs.path.dirname(self.settings.events).?) catch {};
    }
};

const both_pass = "VERIFY PASS a_test.test.one: batched 10/10 in one process, alone 5/5\nVERIFY PASS a_test.test.two: batched 10/10 in one process, alone 5/5";
const one_fails = "VERIFY FAIL a_test.test.one: batched 0/10 in one process, alone 0/5\n  first failure: batched run 1: fail\n+- test-verify tests-csp failure\nfailed command: x";
const both_ran = "test_launcher: tests-csp: seed 0x1, batch 1: PASS 2 SKIP 0 FAIL 0; wall 1 s";
/// What the command of the directory says that repeats its changed tests as well.
const ran_and_repeated = both_ran ++ "\n" ++ both_pass;

test "a change that passes is handed in: its branch, a paper for whoever lands it, and its times" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{
        .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, ran_and_repeated) },
        .{ .name = "check", .log = try lane.log(lane.tip, 0, "") },
        .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, one_fails) },
    } };
    defer fake.deinit();
    // Without a message it says that all is well, and hands nothing in.
    try testing.expectEqual(0, try lane.prove_(&fake, .{ .red = "HEAD~1" }));
    try lane.expectSaid("3 jobs passed; with --message=<file> it is handed in");
    try testing.expectEqual(null, try lane.repository.git.commit(arena, "ready/x"));
    try testing.expectEqual(3, fake.started.items.len);

    const message = try lane.message();
    try testing.expectEqual(0, try lane.prove_(&fake, .{ .red = "HEAD~1", .message = message }));
    try lane.expectSaid("is handed in: 3 jobs passed, 2 tests repeated, 1 seen to fail at ");
    try testing.expectEqual(1, std.mem.count(u8, lane.text.written(), "\n"));
    // What passed is not done again.
    try testing.expectEqual(3, fake.started.items.len);
    try testing.expectEqualStrings(lane.tip, (try lane.repository.git.commit(arena, "ready/x")).?);
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fs.path.join(arena, &.{ lane.settings.ready, "x.json" }), arena, .unlimited);
    const paper = try std.json.parseFromSliceLeaky(Paper, arena, text, .{});
    try testing.expectEqualStrings("lane/x", paper.branch);
    try testing.expectEqualStrings(lane.tip, paper.commit);
    // The message as it was handed in: what is written into the lane's file later is the next change's.
    try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = message, .data = "Merge lane/next: another change\n" });
    try testing.expectEqualStrings("Merge lane/x: a change\n", try Io.Dir.cwd().readFileAlloc(testing.io, paper.message, arena, .unlimited));
    try testing.expectEqualStrings(lane.red, paper.red.?.commit);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"a_test.test.one"}), paper.red.?.tests);
    try testing.expectEqual(2, paper.logs.len);
    const events = (try change_times.parse(arena, try Io.Dir.cwd().readFileAlloc(testing.io, lane.settings.events, arena, .unlimited))).records;
    try testing.expectEqual(4, events.len);
    for (events, [_]change_times.Event{ .started, .red, .green, .@"handed-in" }) |e, expected| {
        try testing.expectEqual(expected, e.event);
        try testing.expectEqualStrings("x", e.change);
        try testing.expectEqualStrings(lane.tip, e.commit);
    }
    // The checkouts that it made are gone, and the jobs' trees on the other machines.
    const dropped = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/dropped", .{std.fs.path.dirname(lane.settings.events).?}), arena, .unlimited);
    // Counted as words: the directory of a test has a name by lot, and `-p` may be in it.
    var trees = std.mem.tokenizeAny(u8, dropped, " \n");
    for (1..4) |n| try testing.expect(std.mem.endsWith(u8, trees.next().?, &.{ '-', 'p', '0' + @as(u8, @intCast(n)) }));
    try testing.expectEqual(null, trees.next());
    try testing.expectEqual(1, std.mem.count(u8, (try lane.repository.git.run(arena, &.{ "worktree", "list" })).?, "\n") + 1);
}

test "a test that has an issue and passed alone ends no proof, and the paper names it; one that failed alone too does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const known = "b_test.test.an icon is fetched in a worker";
    const other = "b_test.test.nobody has asked for it";
    for ([_]struct { name: []const u8, word: []const u8, alone: []const u8, handed_in: bool, panic: []const u8 = "no end" }{
        .{ .name = known, .word = "FLAKY", .alone = "pass pass", .handed_in = true },
        .{ .name = known, .word = "FAIL", .alone = "fail fail", .handed_in = false },
        .{ .name = known, .word = "FLAKY", .alone = "pass fail", .handed_in = false },
        .{ .name = other, .word = "FLAKY", .alone = "pass pass", .handed_in = false },
        // What it says has an issue, whatever the test: it may fail each time.
        .{ .name = other, .word = "FAIL", .alone = "crash crash", .handed_in = true, .panic = "panic: a style differs in its flags" },
        .{ .name = other, .word = "FAIL", .alone = "crash crash", .handed_in = false, .panic = "panic: a style is gone" },
    }) |case| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var lane: Lane = try .init(arena, &tmp.sub_path);
        defer lane.deinit();
        try Io.Dir.cwd().createDirPath(testing.io, lane.settings.state);
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/known.txt", .{lane.settings.state}), .data = known ++ "\t#2486\n" ++ other ++ "\twithout an issue\n»a style differs«\t#2634\n" });
        const said = try std.fmt.allocPrint(arena,
            \\test-launch
            \\+- test tests-csp 2 pass, 1 fail (3 total)
            \\test_launcher: tests-csp: seed 0x1, batch 1: PASS 2 SKIP 0 FAIL 0 FLAKY 1; wall 1 s
            \\error: '{s}' failed:
            \\       {s} {s} (first run: timeout, batch 1 position 0, seed 0x1; alone: {s})
            \\       {s}
            \\failed command: x
            \\
            \\{s}
            \\Build Summary: 3/5 steps succeeded (1 failed); 2/3 tests passed (1 failed)
        , .{ case.name, case.word, case.name, case.alone, case.panic, both_pass });
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{
            .{ .name = "tests-csp", .exit = 1, .log = try lane.log(lane.tip, 1, said) },
            .{ .name = "check", .log = try lane.log(lane.tip, 0, "") },
            .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, one_fails) },
        } };
        defer fake.deinit();
        errdefer std.debug.print("{s} {s}, alone {s}:\n{s}\n", .{ case.word, case.name, case.alone, lane.text.written() });
        try testing.expectEqual(@as(u8, if (case.handed_in) 0 else 1), try lane.prove_(&fake, .{ .red = "HEAD~1", .message = try lane.message() }));
        if (case.handed_in) {
            const line = try std.fmt.allocPrint(arena, "{s}\t{s}", .{ case.name, if (std.mem.eql(u8, case.name, known)) "#2486" else "#2634" });
            try lane.expectSaid(try std.fmt.allocPrint(arena, "known: {s}: {s}", .{ case.name, line[case.name.len + 1 ..] }));
            const paper = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/x.json", .{lane.settings.ready}), arena, .unlimited);
            try testing.expect(std.mem.find(u8, paper, try std.mem.replaceOwned(u8, arena, line, "\t", "\\t")) != null);
        } else {
            // What passed is kept, which nobody knew who proved the whole again.
            try lane.expectSaid("1 of 3 jobs failed; the same command at this commit asks for what failed alone");
            try testing.expectEqual(null, try lane.repository.git.commit(arena, "ready/x"));
        }
    }
}

test "what a kept job repeated is asked for no more than the change has now, and once more where it lacks a file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const gone = "VERIFY PASS gone_test.test.it has landed since: batched 10/10 in one process, alone 5/5\n" ++ both_pass;
    const command = "crane-remote: command: zig build test-launch test-verify -Dverify-files={s} -Dspec=csp -Dlaunch-seed=random -j4 --summary line\n" ++ both_ran ++ "\n{s}";
    for ([_]struct { files: []const u8, said: []const u8, more: usize, ends: u8 }{
        // Another branch brought that file to main between the two calls.
        .{ .files = "tests/csp/a_test.zig,tests/csp/gone_test.zig", .said = gone, .more = 0, .ends = 0 },
        .{ .files = "tests/csp/gone_test.zig", .said = "VERIFY PASS gone_test.test.it has landed since: batched 10/10 in one process, alone 5/5", .more = 1, .ends = 1 },
        // The files are the same, and a test ran that none of them has: whoever reads the names reads them wrong.
        .{ .files = "tests/csp/a_test.zig", .said = gone, .more = 0, .ends = 1 },
    }) |case| {
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{
            .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, try std.fmt.allocPrint(arena, command, .{ case.files, case.said })) },
            .{ .name = "check", .log = try lane.log(lane.tip, 0, "") },
            .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, one_fails) },
        } };
        defer fake.deinit();
        errdefer std.debug.print("{s}:\n{s}\n", .{ case.files, lane.text.written() });
        _ = try lane.prove_(&fake, .{ .red = "HEAD~1" });
        try testing.expectEqual(3, fake.started.items.len);
        try testing.expectEqual(case.ends, try lane.prove_(&fake, .{ .red = "HEAD~1" }));
        try testing.expectEqual(3 + case.more, fake.started.items.len);
    }
}

test "a message without a branch in its first line is nobody else's: whoever joins the change writes it there" {
    for ([_][]const u8{ "csp: a change (Refs #1)\n\nWhy.\n", "Merge lane/x @TIP@ (Refs #1): x\n", "Merge branch 'lane/x'\n" }) |text| try testing.expect(isMessageOf("lane/x", text));
    for ([_][]const u8{ "Merge lane/y @TIP@ (Refs #1): y\n", "Merge branch 'lane/y'\n" }) |text| try testing.expect(!isMessageOf("lane/x", text));
}

test "a change that took main in after its failing test has that test alone to fail, not what came with main" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    // Another change to a test that main has already lands meanwhile. At the failing test's commit that file is another one.
    const r = &lane.repository;
    try r.do(&.{ "switch", "-q", "main" });
    try lane.write("tests/html/slow_test.zig", "test \"slow\" {}\n");
    _ = try r.commit("a test", 1_700_000_250);
    try r.do(&.{ "switch", "-q", "-c", "lane/late" });
    try lane.write("tests/csp/a_test.zig", "test \"one\" {}\ntest \"two\" {}\n");
    lane.red = try r.commit("red", 1_700_000_260);
    try lane.write("src/csp/a.zig", "// repaired\n");
    _ = try r.commit("green", 1_700_000_270);
    try r.do(&.{ "switch", "-q", "main" });
    try lane.write("tests/html/slow_test.zig", "test \"slow\" {}\ntest \"slower\" {}\n");
    _ = try r.commit("another change", 1_700_000_280);
    try r.do(&.{ "switch", "-q", "lane/late" });
    try r.do(&.{ "merge", "-q", "--no-edit", "main" });
    lane.tip = (try r.git.commit(arena, "HEAD")).?;
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{.{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, "") }} };
    defer fake.deinit();
    _ = try lane.prove_(&fake, .{ .red = lane.red });
    const asked = for (fake.started.items) |a| {
        if (std.mem.eql(u8, a.name, "red")) break a.command;
    } else return error.NotAsked;
    try testing.expect(std.mem.find(u8, asked, "-Dverify-files=tests/csp/a_test.zig ") != null);
}

test "what is not as it must be is refused, each with its reason, and nothing is handed in" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const good = [_]jobs_.Fake.End{
        .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, ran_and_repeated) },
        .{ .name = "check", .log = try lane.log(lane.tip, 0, "") },
        .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, one_fails) },
    };
    const Case = struct { name: []const u8, exit: u8 = 0, log: []const u8, says: []const u8 };
    for ([_]Case{
        .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, "test_launcher: tests-csp: seed 0x1, batch 1: PASS 1 SKIP 0 FAIL 0; wall 1 s\n" ++ both_pass), .says = "== tests-csp: 1 tests ran, and its files have 2" },
        // Every test passes once, and the new one not each time.
        .{ .name = "tests-csp", .exit = 1, .log = try lane.log(lane.tip, 1, both_ran ++ "\nVERIFY PASS a_test.test.one: batched 10/10 in one process, alone 5/5\nVERIFY FAIL a_test.test.two: batched 9/10 in one process, alone 5/5\n  first failure: batched run 3: fail\n+- test-verify tests-csp failure\nfailed command: x"), .says = "VERIFY FAIL a_test.test.two: batched 9/10" },
        .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, both_ran ++ "\nVERIFY PASS a_test.test.one: batched 10/10 in one process, alone 5/5\nVERIFY PASS a_test.test.old: batched 10/10 in one process, alone 5/5"), .says = "  it did not run: two\n  no file has it: a_test.test.old" },
        .{ .name = "check", .exit = 1, .log = try lane.log(lane.tip, 1, "src/csp/a.zig is wrong\ntest\n+- run exe lint_x failure\nfailed command: x"), .says = "run exe lint_x failure\n  src/csp/a.zig is wrong" },
        .{ .name = "check", .log = try lane.log(lane.red, 0, ""), .says = "== check: it ran at " },
        .{ .name = "red", .log = try lane.log(lane.red, 0, both_pass), .says = "no test failed that passes now" },
        .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, "test\n+- compile test debug native 1 errors\nsrc/x.zig:1:1: error: no\nfailed command: x"), .says = "src/x.zig:1:1: error: no" },
    }) |case| {
        var ends = good;
        for (&ends) |*e| if (std.mem.eql(u8, e.name, case.name)) {
            e.* = .{ .name = case.name, .exit = case.exit, .log = case.log };
        };
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &ends };
        defer fake.deinit();
        try testing.expectEqual(1, try lane.prove_(&fake, .{ .red = "HEAD~1", .message = try lane.message() }));
        try lane.expectSaid(case.says);
        try lane.expectSaid("1 of 3 jobs failed");
    }
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &good };
    defer fake.deinit();
    const git = lane.repository.git;
    try testing.expectEqual(1, try lane.prove_(&fake, .{}));
    try lane.expectSaid("src/csp/a.zig changed, and no failing test is named");
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .red = "main" }));
    try lane.expectSaid("no test differs from main's");
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .red = "HEAD" }));
    try lane.expectSaid("is not a commit before this one");
    try lane.write("src/csp/b.zig", "x");
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .red = "HEAD~1" }));
    try lane.expectSaid("not clean:\nA  src/csp/b.zig");
    try testing.expectEqual(0, fake.started.items.len);
    try testing.expectEqual(null, try git.commit(arena, "ready/x"));
}

test "a call ends what an earlier one left at another commit of the same checkout, and nothing that it needs itself" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const first = lane.tip;
    {
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{}, .running = &.{ first, lane.red } };
        defer fake.deinit();
        _ = try lane.prove_(&fake, .{ .red = lane.red });
        try testing.expectEqual(0, fake.ended.items.len);
        // The same once more: it finds them, and waits for them.
        _ = try lane.prove_(&fake, .{ .red = lane.red });
        try testing.expectEqual(0, fake.ended.items.len);
    }
    // Somebody stopped it, and put something right: nobody waits for the first one's jobs any more, and they have the places of the next.
    try lane.write("src/csp/a.zig", "// better\n");
    lane.tip = try lane.repository.commit("better", 1_700_000_400);
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{}, .running = &.{ first, lane.red } };
    defer fake.deinit();
    _ = try lane.prove_(&fake, .{ .red = lane.red });
    try testing.expectEqual(1, fake.ended.items.len);
    try testing.expectEqualStrings(first, fake.ended.items[0]);
    // They run on: it says that, and not that they have ended.
    try lane.expectSaid(try std.fmt.allocPrint(arena, "what an earlier call left at {s} did not end, and this one may have to wait for its places", .{first[0..9]}));
    // Where they end it says so, and the checkout that the stopped call had goes with them.
    const second = lane.tip;
    fake.running = &.{second};
    fake.ends_what_runs = true;
    const place = std.fs.path.basename((try lane.repository.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?);
    const left = try std.fmt.allocPrint(arena, "{s}/{s}-{s}", .{ lane.settings.checkouts, place, second[0..9] });
    try lane.repository.do(&.{ "worktree", "add", "-q", "--detach", left, second });
    try lane.write("src/csp/a.zig", "// better still\n");
    lane.tip = try lane.repository.commit("better still", 1_700_000_450);
    _ = try lane.prove_(&fake, .{ .no_red = "x" });
    try lane.expectSaid(try std.fmt.allocPrint(arena, "ended what an earlier call left at {s}", .{second[0..9]}));
    try testing.expectEqual(2, fake.ended.items.len);
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().access(testing.io, left, .{}));
    // What has ended by itself is not told of.
    fake.running = &.{};
    try lane.write("src/csp/a.zig", "// best\n");
    lane.tip = try lane.repository.commit("best", 1_700_000_500);
    _ = try lane.prove_(&fake, .{ .no_red = "x" });
    try testing.expectEqual(2, fake.ended.items.len);
}

test "a call in a checkout where another one is under way for another commit is refused, and ends none of its jobs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const first = lane.tip;
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{}, .running = &.{first} };
    defer fake.deinit();
    _ = try lane.prove_(&fake, .{ .red = lane.red });
    // The first one goes on: it has this until it ends, however it ends.
    const place = std.fs.path.basename((try lane.repository.git.run(arena, &.{ "rev-parse", "--show-toplevel" })).?);
    const under_way = try Io.Dir.cwd().createFile(testing.io, try std.fmt.allocPrint(arena, "{s}/last/{s}.lock", .{ lane.settings.runs, place }), .{ .lock = .exclusive });
    // Whoever asks about the same commit finds its jobs, and needs nothing ended.
    _ = try lane.prove_(&fake, .{ .red = lane.red });
    try lane.write("src/csp/a.zig", "// better\n");
    lane.tip = try lane.repository.commit("better", 1_700_000_400);
    const started = fake.started.items.len;
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .red = lane.red }));
    try lane.expectSaid(try std.fmt.allocPrint(arena, "another proof is under way in this checkout, at {s}", .{first[0..9]}));
    try testing.expectEqual(0, fake.ended.items.len);
    try testing.expectEqual(started, fake.started.items.len);
    under_way.close(testing.io);
    _ = try lane.prove_(&fake, .{ .red = lane.red });
    try testing.expectEqualStrings(first, fake.ended.items[0]);
}

test "a change of a file that names the pages' processes is compiled without them too" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    for ([_]struct { []const u8, bool }{ .{ "// repaired once more\n", false }, .{ "const has = platform.page_processes;\n", true } }, 0..) |c, i| {
        try lane.write("src/csp/a.zig", c[0]);
        lane.tip = try lane.repository.commit("another", 1_700_000_400 + @as(i64, @intCast(i)));
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
        defer fake.deinit();
        _ = try lane.prove_(&fake, .{ .red = lane.red });
        const check = for (fake.started.items) |a| {
            if (std.mem.eql(u8, a.name, "check")) break a;
        } else return error.NoCheck;
        try testing.expectEqual(c[1], std.mem.find(u8, check.command, "crane-check -Dplatform-without=page_processes") != null);
    }
}

test "a failing test whose machine ended it has not been seen to fail, and is asked again" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    for ([_]struct { u8, []const u8, usize }{
        // A signal, and a machine that took too long: whatever stood in the log until then.
        .{ 130, "test_launcher: tests-csp: verify 2 tests\ncrane-remote: a signal ended the job (status 130)", 2 },
        .{ 124, "WALL LIMIT", 2 },
        .{ 1, one_fails, 1 },
    }) |case| {
        const exit, const said, const times = case;
        const ends = [_]jobs_.Fake.End{.{ .name = "red", .exit = exit, .log = try lane.log(lane.red, exit, said) }};
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &ends };
        defer fake.deinit();
        _ = try lane.prove_(&fake, .{ .red = lane.red });
        _ = try lane.prove_(&fake, .{ .red = lane.red });
        var n: usize = 0;
        for (fake.started.items) |a| n += @intFromBool(std.mem.eql(u8, a.name, "red"));
        try testing.expectEqual(times, n);
    }
}

test "the plan of the web tests stands at the start, and whoever ran fewer says why" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const r = &lane.repository;
    try r.do(&.{ "switch", "-q", "main" });
    try lane.write("tools/merge_gate_ab_dirs.txt", "src/csp/**\tcontent-security-policy/,fetch/api/\twhy\nsrc/cli/**\tnone\twhy\nsrc/print/**\t-\twhy\nsrc/**\t*\twhy\n");
    _ = try r.commit("the map", 1_700_000_250);
    const Say = struct { web: []const u8 = "", less: []const u8 = "", lacks: ?[]const u8 = null, paper: []const u8 = "" };
    const Case = struct { path: []const u8, plan: ?[]const u8, says: []const Say };
    for ([_]Case{
        .{
            .path = "src/csp/a.zig",
            .plan = "the web tests that this change reaches: content-security-policy, fetch/api and every fourth file of the list (src/csp/a.zig)",
            .says = &.{
                .{ .lacks = "content-security-policy, fetch/api" },
                .{ .web = "content-security-policy/: nothing lost", .lacks = "fetch/api" },
                // A folder in it is not the folder.
                .{ .web = "content-security-policy/, fetch/api/abort/: nothing lost", .lacks = "fetch/api" },
                .{ .web = "fetch/api-other and content-security-policy-x: nothing lost", .lacks = "content-security-policy, fetch/api" },
                .{ .web = "4 files that ask for it: nothing lost", .less = "no other file has the header", .paper = "4 files that ask for it: nothing lost; fewer than the plan, without content-security-policy, fetch/api: no other file has the header" },
                .{ .less = "no page sees it", .paper = "none ran, and the plan has content-security-policy, fetch/api: no page sees it" },
                .{ .web = "`content-security-policy/`, fetch (whole): nothing lost.", .paper = "`content-security-policy/`, fetch (whole): nothing lost." },
                .{ .web = "the whole list: nothing lost", .paper = "the whole list: nothing lost" },
            },
        },
        .{ .path = "src/print/a.zig", .plan = "the web tests that this change reaches: every fourth file of the list (src/print/a.zig)", .says = &.{
            .{ .lacks = "every fourth file of the list" },
            .{ .web = "11 files: nothing lost", .paper = "11 files: nothing lost" },
        } },
        .{ .path = "src/x/a.zig", .plan = "the web tests that this change reaches: the whole list (src/x/a.zig)", .says = &.{
            .{ .web = "css, dom, html: nothing lost", .lacks = "the whole list" },
            .{ .web = "css, dom, html: nothing lost", .less = "it is a style's", .paper = "css, dom, html: nothing lost; fewer than the plan, without the whole list: it is a style's" },
            .{ .web = "The whole worklist: nothing lost", .paper = "The whole worklist: nothing lost" },
        } },
        .{ .path = "src/cli/a.zig", .plan = null, .says = &.{.{}} },
        .{ .path = "tools/x.zig", .plan = null, .says = &.{.{}} },
        .{ .path = "src/csp/AGENTS.md", .plan = null, .says = &.{.{}} },
    }, 0..) |case, i| {
        try r.do(&.{ "switch", "-q", "-c", try std.fmt.allocPrint(arena, "lane/w{d}", .{i}), "main" });
        try lane.write(case.path, "x\n");
        lane.tip = try r.commit("a change", 1_700_000_300 + @as(i64, @intCast(i)));
        const message = try lane.message();
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
        defer fake.deinit();
        // Without a message nothing is handed in: the plan is said, and nobody is asked.
        _ = try lane.prove_(&fake, .{ .no_red = "x" });
        if (case.plan) |plan_| try lane.expectSaid(plan_) else try testing.expect(std.mem.find(u8, lane.text.written(), "web tests") == null);
        const begun = fake.started.items.len;
        // What a quick build said is no answer, whatever the change reaches.
        for ([_][]const u8{ "the whole list: nothing lost, quick build against main", "A QUICK BUILD'S A/B: nothing lost", "-Dquick-release on both sides, nothing" }) |quick| for ([_]Options{ .{ .web = quick }, .{ .reference = quick }, .{ .web_less = quick } }) |said| {
            try testing.expectEqual(1, try lane.prove_(&fake, .{ .no_red = "x", .message = message, .web = said.web, .reference = said.reference, .web_less = said.web_less }));
            try testing.expectEqual(begun, fake.started.items.len);
            try lane.expectSaid("a comparison that is handed in has the program that ships on both sides");
        };
        for (case.says) |say| {
            errdefer std.debug.print("{s}, --web='{s}' --web-less='{s}':\n{s}\n", .{ case.path, say.web, say.less, lane.text.written() });
            const before = fake.started.items.len;
            const ended = try lane.prove_(&fake, .{ .no_red = "x", .message = message, .web = say.web, .web_less = say.less });
            if (say.lacks) |lacks| {
                try testing.expectEqual(1, ended);
                try testing.expectEqual(before, fake.started.items.len);
                try lane.expectSaid(try std.fmt.allocPrint(arena, "--web names no run of {s}", .{lacks}));
                continue;
            }
            try testing.expectEqual(0, ended);
            try lane.expectSaid(" is handed in");
            const text = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/w{d}.json", .{ lane.settings.ready, i }), arena, .unlimited);
            try testing.expectEqualStrings(say.paper, (try std.json.parseFromSliceLeaky(Paper, arena, text, .{})).web);
        }
    }
}

test "a change that reaches what is drawn has folders of reference tests in its plan too, and a hand-in says what both kinds said" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const r = &lane.repository;
    try r.do(&.{ "switch", "-q", "main" });
    try lane.write("tools/merge_gate_ab_dirs.txt", "src/csp/**\tcss/css-text/\twhy\nsrc/picture/print/**\tfetch/api/\twhy\nsrc/picture/**\tcss/css-text/,fetch/api/\twhy\nsrc/**\t*\twhy\n");
    try lane.write("tests/wpt_reference_guard.txt", "# 2 tests\n/css/css-text/a.html\n/svg/b.html\tempty\n");
    _ = try r.commit("the map", 1_700_000_250);
    const plan_ = "the reference tests that this change reaches: css/css-text (src/picture/a.zig)";
    const scripts = "css/css-text, fetch/api: nothing lost";
    const Say = struct { web: []const u8 = scripts, reference: []const u8 = "", less: []const u8 = "", lacks: ?[]const u8 = null, paper: []const u8 = "" };
    const Case = struct { path: []const u8, plan: ?[]const u8, says: []const Say };
    for ([_]Case{
        .{ .path = "src/picture/a.zig", .plan = plan_, .says = &.{
            .{ .lacks = "css/css-text" },
            .{ .reference = "css/css-text/text-spacing-trim: none lost", .lacks = "css/css-text" },
            .{ .reference = "css/css-text/: none lost", .paper = scripts ++ "; reference tests: css/css-text/: none lost" },
            .{ .less = "no letter moves", .paper = scripts ++ "; reference tests: none ran, and the plan has css/css-text: no letter moves" },
            .{ .reference = "12 tests: none lost", .less = "no letter moves", .paper = scripts ++ "; reference tests: 12 tests: none lost; fewer than the plan, without css/css-text: no letter moves" },
        } },
        .{ .path = "src/dom/style/engine.zig", .plan = "the reference tests that this change reaches: the whole list (src/dom/style/engine.zig)", .says = &.{
            .{ .web = "the whole list: nothing lost", .reference = "css: none lost", .lacks = "the whole list" },
            .{ .web = "the whole list: nothing lost", .reference = "the whole list: none lost", .paper = "the whole list: nothing lost; reference tests: the whole list: none lost" },
        } },
        // What its folders have are script tests alone.
        .{ .path = "src/picture/print/a.zig", .plan = null, .says = &.{.{ .web = "fetch/api: nothing lost", .paper = "fetch/api: nothing lost" }} },
        // It draws nothing.
        .{ .path = "src/csp/a.zig", .plan = null, .says = &.{.{ .web = "css/css-text: nothing lost", .paper = "css/css-text: nothing lost" }} },
    }, 0..) |case, i| {
        try r.do(&.{ "switch", "-q", "-c", try std.fmt.allocPrint(arena, "lane/r{d}", .{i}), "main" });
        try lane.write(case.path, "x\n");
        lane.tip = try r.commit("a change", 1_700_000_300 + @as(i64, @intCast(i)));
        const message = try lane.message();
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
        defer fake.deinit();
        _ = try lane.prove_(&fake, .{ .no_red = "x" });
        if (case.plan) |words| try lane.expectSaid(words) else try testing.expect(std.mem.find(u8, lane.text.written(), "reference tests") == null);
        for (case.says) |say| {
            errdefer std.debug.print("{s}, --web='{s}' --reference='{s}' --web-less='{s}':\n{s}\n", .{ case.path, say.web, say.reference, say.less, lane.text.written() });
            const ended = try lane.prove_(&fake, .{ .no_red = "x", .message = message, .web = say.web, .reference = say.reference, .web_less = say.less });
            if (say.lacks) |lacks| {
                try testing.expectEqual(1, ended);
                try lane.expectSaid(try std.fmt.allocPrint(arena, "--reference names no run of {s}", .{lacks}));
                continue;
            }
            try testing.expectEqual(0, ended);
            const text = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.allocPrint(arena, "{s}/r{d}.json", .{ lane.settings.ready, i }), arena, .unlimited);
            try testing.expectEqualStrings(say.paper, (try std.json.parseFromSliceLeaky(Paper, arena, text, .{})).web);
        }
    }
}

test "a message that is another change's is refused, whichever branch it names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const message = try lane.message();
    for ([_][]const u8{ "Merge lane/y @TIP@ (Fixes #1): y\n", "Merge lane/xy: y\n", "" }) |text| {
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = message, .data = text });
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
        defer fake.deinit();
        try testing.expectEqual(1, try lane.prove_(&fake, .{ .red = "HEAD~1", .message = message }));
        // Before any job begins, for the lane's message is the first thing to be put right.
        try testing.expectEqual(0, fake.started.items.len);
        if (text.len > 0) try lane.expectSaid("the message is another change's: this one's begins with \"Merge lane/x \"");
        try testing.expectEqual(null, try lane.repository.git.commit(arena, "ready/x"));
    }
}

test "text and the lists of the web tests can ride with the next round, without a job of their own; code cannot" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
    defer fake.deinit();
    const message = try lane.message();
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .rides = true, .no_red = "x", .message = message }));
    try lane.expectSaid("src/csp/a.zig is no text");
    try lane.repository.do(&.{ "switch", "-q", "main" });
    try lane.repository.do(&.{ "switch", "-q", "-c", "lane/list" });
    try lane.write("tools/wpt_generation_hosts.txt", "a line\n");
    const tip = try lane.repository.commit("a line", 1_700_000_400);
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .rides = true }));
    try lane.expectSaid("--rides hands in: it needs --message=");
    try testing.expectEqual(0, try lane.prove_(&fake, .{ .rides = true, .message = try lane.message() }));
    try lane.expectSaid("lands with the next round");
    try testing.expectEqual(0, fake.started.items.len);
    try testing.expectEqualStrings(tip, (try lane.repository.git.commit(arena, "ready/list")).?);
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fs.path.join(arena, &.{ lane.settings.ready, "list.json" }), arena, .unlimited);
    try testing.expect((try std.json.parseFromSliceLeaky(Paper, arena, text, .{})).rides);
}

test "what git does not answer is no answer" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    const git = lane.repository.git;
    // A file that is not there has no tests; a commit that is not there says nothing about it.
    try testing.expectEqual(0, (try reaches.titlesOf(arena, git, "HEAD", "tests/csp/gone_test.zig")).len);
    try testing.expectError(error.GitFailed, reaches.titlesOf(arena, git, "0123456789012345678901234567890123456789", "tests/csp/a_test.zig"));
    try testing.expect(try git.isAncestor(arena, "HEAD~1", "HEAD"));
    try testing.expect(!try git.isAncestor(arena, "HEAD", "HEAD~1"));
    try testing.expectError(error.GitFailed, git.isAncestor(arena, "0123456789012345678901234567890123456789", "HEAD"));
}

test "a test that stands beside the code in src/ is repeated and seen to fail as one below tests/ is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    // A change with no other test than these.
    try lane.repository.do(&.{ "switch", "-q", "main" });
    try lane.repository.do(&.{ "switch", "-q", "-c", "lane/y" });
    try lane.write("src/csp/parse.zig", "// wrong\ntest \"three\" {}\ntest {}\n");
    lane.red = try lane.repository.commit("red", 1_700_000_200);
    try lane.write("src/csp/parse.zig", "// right\ntest \"three\" {}\ntest {}\n");
    lane.tip = try lane.repository.commit("green", 1_700_000_300);
    var ends = [_]jobs_.Fake.End{
        .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, both_ran ++ "\nVERIFY PASS parse.test.three: batched 10/10 in one process, alone 5/5") },
        .{ .name = "check", .log = try lane.log(lane.tip, 0, "") },
        .{ .name = "red", .exit = 1, .log = try lane.log(lane.red, 1, "VERIFY FAIL parse.test.three: batched 0/10 in one process, alone 0/5\n  first failure: batched run 1: fail\n+- test-verify src-csp failure\nfailed command: x") },
    };
    {
        var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &ends };
        defer fake.deinit();
        try testing.expectEqual(0, try lane.prove_(&fake, .{ .red = "HEAD~1", .message = try lane.message() }));
        try lane.expectSaid("3 jobs passed, 1 tests repeated, 1 seen to fail at ");
        for (fake.started.items) |a| if (std.mem.eql(u8, a.name, "tests-csp") or std.mem.eql(u8, a.name, "red")) {
            try testing.expect(std.mem.find(u8, a.command, "-Dverify-files=src/csp/parse.zig ") != null);
            // The build of this tree does not know the word for it.
            try testing.expect(std.mem.find(u8, a.command, "verify-touched") == null);
        };
    }
    // No program had it: that is said, and it is not handed in.
    ends[0].log = try lane.log(lane.tip, 0, both_ran);
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &ends };
    defer fake.deinit();
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .no_red = "x", .message = try lane.message() }));
    try lane.expectSaid("  it did not run: three");
    // One that does is told what the change itself adds or changes.
    try lane.write("build.zig", "// \"verify-touched\"\n");
    try lane.write("src/csp/parse.zig", "// right\ntest \"three\" {}\ntest \"four\" {}\ntest {}\n");
    lane.tip = try lane.repository.commit("more", 1_700_000_400);
    {
        var other: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
        defer other.deinit();
        _ = try lane.prove_(&other, .{ .no_red = "x", .base = "HEAD~1" });
        const command = for (other.started.items) |a| {
            if (std.mem.eql(u8, a.name, "tests-csp")) break a.command;
        } else return error.NotAsked;
        const id = try std.fmt.allocPrint(arena, " -Dverify-touched={x} ", .{@as(u32, @truncate(std.hash.Wyhash.hash(0, "four")))});
        try testing.expect(std.mem.find(u8, command, id) != null);
    }
}

test "a change on a tree that is about to land is compared with that tree, and waits until main has it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    lane.settings.about_to_land = &.{"refs/heads/lane/t*-try"};
    const r = lane.repository;
    // The tree has another change in it, and later this one too, as it was then.
    try r.do(&.{ "switch", "-q", "-c", "lane/t1-try", "main" });
    try r.do(&.{ "merge", "-q", "--no-ff", "-m", "Merge lane/x", "lane/x" });
    const tree = (try r.git.commit(arena, "HEAD")).?;
    try r.do(&.{ "switch", "-q", "-c", "lane/words" });
    try lane.write("docs/a.md", "one");
    _ = try r.commit("one", 1_700_000_400);
    try r.do(&.{ "switch", "-q", "lane/t1-try" });
    try r.do(&.{ "merge", "-q", "--no-ff", "-m", "Merge lane/words", "lane/words" });
    try r.do(&.{ "switch", "-q", "lane/words" });
    try lane.write("docs/a.md", "two");
    _ = try r.commit("two", 1_700_000_500);

    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{} };
    defer fake.deinit();
    try testing.expectEqual(0, try lane.prove_(&fake, .{ .message = try lane.message() }));
    try lane.expectSaid("is handed in: 1 jobs passed, 0 tests repeated, compared with lane/t1-try");
    try testing.expectEqual(1, fake.started.items.len);
    try testing.expectEqualStrings("zig build lints -j4 --summary line", fake.started.items[0].command);
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, try std.fs.path.join(arena, &.{ lane.settings.ready, "words.json" }), arena, .unlimited);
    try testing.expectEqualStrings(tree, (try std.json.parseFromSliceLeaky(Paper, arena, text, .{})).base.?);

    // Told what to compare with, it takes that.
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .base = "main" }));
    try lane.expectSaid("src/csp/a.zig changed, and no failing test is named");
    try testing.expectEqual(0, try lane.prove_(&fake, .{ .base = "lane/t1-try" }));
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .base = "nowhere" }));
    try lane.expectSaid("--base=nowhere is no commit here");
}

test "a job that never began is given again, to another place, and three times at most" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lane: Lane = try .init(arena, &tmp.sub_path);
    defer lane.deinit();
    var fake: jobs_.Fake = .{ .gpa = testing.allocator, .ends = &.{
        .{ .name = "tests-csp", .log = try lane.log(lane.tip, 0, ran_and_repeated) },
        .{ .name = "check", .exit = 3, .log = "crane-pool: x's home is CLOSED for a timed window\n" },
    } };
    defer fake.deinit();
    try testing.expectEqual(1, try lane.prove_(&fake, .{ .no_red = "a change of names" }));
    try lane.expectSaid("home is CLOSED");
    var places: std.ArrayList([]const u8) = .empty;
    for (fake.started.items) |a| if (std.mem.eql(u8, a.name, "check")) try places.append(arena, a.place);
    try testing.expectEqual(3, places.items.len);
    try testing.expect(!std.mem.eql(u8, places.items[0], places.items[1]));
    try testing.expect(!std.mem.eql(u8, places.items[1], places.items[2]));
}

test "a change of the program crane, where its options stand, asks the tests of its command line" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ "tools/crane.zig", "tools/browser_cli.zig", "tests/cli/dump_run.zig" }) |path| {
        const jobs = try plan(arena, .{ .paths = &.{path} });
        try testing.expectEqualStrings("tests-cli", jobs[0].name);
        try testing.expectEqualStrings("zig build test-launch -Dspec=browser -Dlaunch-seed=random -j4 --summary line", jobs[0].command);
    }
}
