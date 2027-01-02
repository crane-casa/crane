//! The table of checks (checks.zon): what runs, where, and whether it stands in front of a landing or behind it.

const std = @import("std");
const change_times = @import("change_times");
const cost_rows = @import("ab_dirs").cost_rows;
const jobs = @import("jobs.zig");
const release_targets = @import("release_targets");
const settings = @import("settings.zig");
const Allocator = std.mem.Allocator;

pub const Check = struct {
    name: []const u8,
    command: []const u8 = "",
    /// What `command` does besides where some test is new or changed: in one build, so that no program is made twice.
    also: []const u8 = "",
    program: ?[]const u8 = null,
    retry: ?[]const u8 = null,
    retry_program: ?[]const u8 = null,
    system: jobs.System = .linux,
    stands: enum { front, behind } = .front,
    within: u32 = 0,
    when: When = .always,
    /// Behind: another check behind main, whose commits this one takes: the one that it stands at, or the newest that it passed.
    /// So two checks ask for one program of one commit, and it can be made once. Whether it is there this one's own program sees: a
    /// check passes a commit too for which it built nothing.
    beside: ?[]const u8 = null,
    /// It measures: a landing whose work is speed or memory is measured by itself, so that
    /// what it gains hides no other one's loss.
    apart: bool = false,
    /// Once a day, on the commit that a nightly would be made from; nothing waits for it.
    daily: bool = false,
    /// The hour, Eastern Time, before which a daily one does not begin.
    from: u8 = 0,
    /// Twice a day: on main's newest commit at noon, and on the night's. A nightly waits for it as for the others.
    twice: bool = false,
    /// Once a day, on the night's commit, and a nightly waits for it. What it finds is told and not taken out: the integrator says whether the night goes without a nightly.
    nights: bool = false,
    minutes: u32,

    /// It begins once or twice a day, and not for each landing.
    pub fn isRare(self: *const Check) bool {
        return self.twice or self.nights;
    }

    pub const When = union(enum) {
        always,
        /// Some test is new or changed.
        tests,
        /// The same, and something changed that only macOS has.
        tests_of_macos,
        paths: []const []const u8,
    };
};

pub const table = parse: {
    @setEvalBranchQuota(20_000);
    const source: []const Check = @import("checks.zon");
    break :parse source;
};

/// What a check is asked about.
pub const About = struct {
    paths: []const []const u8,
    /// The new and changed test files.
    tests: []const []const u8,
    /// The tests of these files that are new or changed themselves (reaches.zig `touched`).
    touched: []const u8 = "none",
    commit: []const u8,
    /// What was checked last.
    base: []const u8,
    /// The one thing that is asked about again.
    item: []const u8 = "",
};

/// What only macOS has, in a file's path.
const of_macos = [_][]const u8{ "darwin", "macos", "apple", "crash_handler" };

/// The command of a check, or null when it has nothing to do here.
pub fn commandOf(arena: Allocator, c: *const Check, programs: []const settings.Program, about: About) !?[]const u8 {
    const needed = switch (c.when) {
        .always => true,
        .tests => about.tests.len > 0,
        .tests_of_macos => about.tests.len > 0 and for (about.paths) |p| {
            if (for (of_macos) |word| {
                if (std.mem.find(u8, p, word) != null) break true;
            } else false) break true;
        } else false,
        .paths => |patterns| for (about.paths) |p| {
            if (for (patterns) |pattern| {
                if (cost_rows.globMatch(pattern, p)) break true;
            } else false) break true;
        } else false,
    };
    if (!needed) return null;
    const command = if (c.also.len > 0 and about.tests.len > 0) try std.mem.concat(arena, u8, &.{ c.command, " ", c.also }) else c.command;
    return try filled(arena, c.program, command, programs, about);
}

/// The command that asks again about one thing that a check found, or null when it has none.
pub fn retryOf(arena: Allocator, c: *const Check, programs: []const settings.Program, about: About) !?[]const u8 {
    if (c.program != null and c.retry_program == null and c.retry == null) return null;
    return try filled(arena, c.retry_program, c.retry orelse c.command, programs, about);
}

fn filled(arena: Allocator, program: ?[]const u8, otherwise: []const u8, programs: []const settings.Program, about: About) ![]const u8 {
    const command = if (program) |name| for (programs) |p| {
        if (std.mem.eql(u8, p.name, name)) break p.command;
    } else return error.NoSuchProgram else otherwise;
    const words = try settings.fill(arena, &.{command}, &.{
        .{ "{tests}", try std.mem.join(arena, ",", about.tests) },
        .{ "{touched}", about.touched },
        .{ "{commit}", about.commit },
        .{ "{base}", about.base },
        .{ "{item}", about.item },
    });
    return words[0];
}

const table_path = "tools/lander/checks.zon";

/// The table that `commit` has: its commands name what the build of that commit knows, and
/// this program may be older or newer. Null, and why, when it cannot be read.
pub fn at(arena: Allocator, git: change_times.Git, commit: []const u8, why: *[]const u8) !?[]const Check {
    const text = (try git.run(arena, &.{ "show", try std.fmt.allocPrint(arena, "{s}:" ++ table_path, .{commit}) })) orelse return table;
    return settings.zonOf([]const Check, arena, try arena.dupeSentinel(u8, text, 0), table_path, why);
}

const testing = std.testing;

test "the table is read from a file as it is built in" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var why: []const u8 = "";
    const read = try settings.readZon([]const Check, arena_state.allocator(), testing.io, "tools/lander/checks.zon", &why);
    try testing.expectEqualStrings("", why);
    try testing.expectEqualDeep(table, read.?);
}

test "the table is the one that a commit has, where it has one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const r: change_times.Repository = try .init(arena, &tmp.sub_path);
    var why: []const u8 = "";
    try testing.expectEqualDeep(table, (try at(arena, r.git, "HEAD", &why)).?);
    try tmp.dir.createDirPath(testing.io, "tools/lander");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = table_path, .data = ".{ .{ .name = \"one\", .command = \"x\", .minutes = 3 } }" });
    try r.do(&.{ "add", "--", table_path });
    _ = try r.commit("a table", 1_700_000_200);
    const own = (try at(arena, r.git, "HEAD", &why)).?;
    try testing.expectEqual(1, own.len);
    try testing.expectEqualStrings("one", own[0].name);
    // One that this program does not understand is not guessed at.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = table_path, .data = ".{ .{ .name = \"one\", .colour = \"red\", .minutes = 3 } }" });
    try r.do(&.{ "add", "--", table_path });
    _ = try r.commit("a later table", 1_700_000_300);
    try testing.expectEqual(null, try at(arena, r.git, "HEAD", &why));
    try testing.expect(std.mem.find(u8, why, "colour") != null);
}

test "the table: every check has a name of its own, a command or a program, and a limit" {
    for (table, 0..) |c, i| {
        try testing.expect((c.command.len > 0) != (c.program != null));
        try testing.expect(c.minutes > 0 and c.minutes <= 720);
        try testing.expectEqual(c.stands == .behind, c.within > 0);
        for (table[0..i]) |other| try testing.expect(!std.mem.eql(u8, other.name, c.name));
        // An hour is for what begins once a day.
        if (c.from != 0) try testing.expect(c.daily and c.from < 24);
    }
}

test "the tests of the tools stand in front of a change of theirs, and behind main for every one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var behind: usize = 0;
    for (table) |c| {
        const all_tests = std.mem.startsWith(u8, c.command, "zig build test ");
        // Who runs all tests in front leaves these out; behind main nobody does.
        if (all_tests) try testing.expectEqual(c.stands == .front, std.mem.find(u8, c.command, "-Dtools-tests=false") != null);
        if (!std.mem.startsWith(u8, c.command, "zig build test-tools ")) continue;
        if (c.stands == .behind) {
            try testing.expectEqual(.always, std.meta.activeTag(c.when));
            behind += 1;
            continue;
        }
        for ([_][]const u8{ "tools/lander/land.zig", "tests/wpt_runner/ab.zig", "build.zig", "build.zig.zon", "src/platform/kit/brotli/brotli_build.zig", "src/runtime/engine_build_protocol.zig", "src/runtime/engines/v8/build/archives.zig" }) |path|
            try testing.expect(try commandOf(arena, &c, &.{}, .{ .paths = &.{ "src/dom/node.zig", path }, .tests = &.{}, .commit = "1", .base = "0" }) != null);
        try testing.expectEqual(null, try commandOf(arena, &c, &.{}, .{ .paths = &.{ "src/dom/node.zig", "tests/dom/a_test.zig", "docs/x.md" }, .tests = &.{}, .commit = "1", .base = "0" }));
        behind += 10;
    }
    try testing.expectEqual(11, behind);
}

test "the list of the web tests is held against the fork's commit where a change moves one of them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = for (table) |*c| {
        if (std.mem.eql(u8, c.name, "worklist")) break c;
    } else return error.NoCheck;
    try testing.expectEqual(.front, c.stands);
    const programs = [_]settings.Program{.{ .name = "worklist", .command = "lists of {commit}" }};
    // The fork's commit with a new test in it, the list, what makes the list.
    for ([_][]const u8{ "tests/wpt", "tests/wpt_0_1_worklist.txt", "tests/wpt_0_1_crashtests.txt", "tools/wpt_subset.py" }) |path| {
        try testing.expectEqualStrings("lists of 1234", (try commandOf(arena, c, &programs, .{ .paths = &.{path}, .tests = &.{}, .commit = "1234", .base = "0" })).?);
    }
    try testing.expectEqual(null, try commandOf(arena, c, &programs, .{ .paths = &.{ "src/dom/node.zig", "tests/wpt_runner/main.zig" }, .tests = &.{}, .commit = "1234", .base = "0" }));
}

test "a check that makes the release crane makes the one that ships: for its C library or its oldest macOS, and for its processor" {
    // With a processor and no target the program is for the C library, or the macOS, of the machine that makes it. Until January 2, 2027 three
    // checks made that one.
    var checked: usize = 0;
    for (table) |c| {
        const ships = release_targets.byName(switch (c.system) {
            .linux => "linux-x86_64",
            .linuxarm => "linux-arm64",
            .macos => "macos-arm64",
        }).?;
        var buffer: [128]u8 = undefined;
        const words = try std.fmt.bufPrint(&buffer, " -Dtarget={s} -Dcpu={s} ", .{ ships.zig_target, ships.cpu });
        for ([_][]const u8{ c.command, c.retry orelse "" }) |command| {
            if (std.mem.find(u8, command, "zig build crane-release ") == null) continue;
            errdefer std.debug.print("{s}: {s}\n", .{ c.name, command });
            checked += 1;
            try testing.expect(std.mem.find(u8, command, words) != null);
            try testing.expectEqual(std.mem.count(u8, command, words), std.mem.count(u8, command, " -Dcpu="));
        }
    }
    try testing.expect(checked > 0);
}

test "a crane that is to be made from nothing finds nothing, also where an earlier run was ended before it cleared up" {
    const c = for (table) |*c| {
        if (std.mem.eql(u8, c.name, "kept-mac")) break c;
    } else return error.NoCheck;
    const into = std.mem.find(u8, c.command, "ZIG_LOCAL_CACHE_DIR=$PWD/tmp/from-nothing ").?;
    try testing.expect((std.mem.find(u8, c.command, "rm -rf tmp/from-nothing") orelse c.command.len) < into);
}

test "what somebody types who builds Crane from source on a Mac is compiled there, and LLVM makes nothing of it" {
    // The release is built in parts, and a build in one piece meets the types in another order (GitHub #2185). That is
    // the compiler's own work: LLVM's on the same program was nine tenths of the check.
    for (table) |c| {
        if (std.mem.startsWith(u8, c.command, "zig build check-crane-whole -Doptimize=ReleaseSafe ")) return testing.expect(c.system == .macos and c.stands == .behind and std.meta.activeTag(c.when) == .always);
    }
    return error.NobodyBuildsIt;
}

test "the C libraries of the library that ships are joined for each target, in front of a landing that touches the build or one of them" {
    // On December 28, 2026 a change of the order of one's files gave an archive that could be joined with the others on no Mac,
    // and every test was green (GitHub #2185). The two targets of each system are made where the nightly makes them.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { jobs.System, []const u8 }{
        .{ .linux, "-Dtarget=x86_64-linux-gnu.2.31 -Dcpu=baseline " },
        .{ .linux, "-Dtarget=aarch64-linux-gnu.2.31 -Dcpu=baseline " },
        .{ .macos, "-Dtarget=aarch64-macos.13.0 -Dcpu=apple_m1 " },
        .{ .macos, "-Dtarget=x86_64-macos.13.0 -Dcpu=baseline " },
    }) |target| {
        const wanted = try std.fmt.allocPrint(arena, "zig build check-lib-archives {s}", .{target[1]});
        const c = for (table) |*c| {
            if (std.mem.find(u8, c.command, wanted) != null) break c;
        } else return error.NobodyJoinsThem;
        try testing.expect(c.stands == .front and c.system == target[0]);
        // No landing waits for long for a Mac, which may all be closed: the same is asked behind main.
        if (c.system == .macos) for (table) |b| {
            if (b.stands == .behind and std.mem.eql(u8, b.command, c.command)) break try testing.expect(b.system == .macos and b.within == 3 and !b.daily and !b.isRare());
        } else return error.NobodyAsksBehind;
        for ([_][]const u8{ "build.zig", "build.zig.zon", "src/platform/kit/sqlite/sqlite_build.zig", "src/platform/adapters/darwin/platform_build.zig", "src/platform/kit/image_codecs/av1.c", "src/runtime/engines/v8/engine_build.zig", "tools/release/bundle_archive.zig" }) |path| {
            try testing.expect(try commandOf(arena, c, &.{}, .{ .paths = &.{path}, .tests = &.{}, .commit = "1", .base = "0" }) != null);
        }
        try testing.expectEqual(null, try commandOf(arena, c, &.{}, .{ .paths = &.{ "src/dom/node.zig", "tests/dom/a_test.zig" }, .tests = &.{}, .commit = "1", .base = "0" }));
    }
}

test "the program and the library of the night's targets are made and run from its commit before the nightly makes them, and it waits for them" {
    var targets: usize = 0;
    for (table) |*c| {
        const begins = std.mem.find(u8, c.command, "crane_release builds-check --targets=") orelse continue;
        try testing.expect(c.stands == .behind and c.nights and c.when == .always);
        var it = std.mem.splitScalar(u8, c.command[begins + "crane_release builds-check --targets=".len ..], ',');
        while (it.next()) |name| : (targets += 1) try testing.expect(std.mem.startsWith(u8, name, if (c.system == .macos) "macos-" else "linux-"));
    }
    // The two of Linux come on January 3, 2027: the evening before has both of its machines for something else.
    try testing.expect(targets == 2 or targets == 4);
}

test "a Crane that has every page in its one process is tested behind main" {
    // iOS and a program that Crane is built into have that one (GitHub #2149), and no lane's own checks do.
    // On Linux for every landing, on macOS for the commit of each night.
    var on_linux: usize = 0;
    var on_macos: usize = 0;
    for (table) |c| if (std.mem.startsWith(u8, c.name, "one-process") and !std.mem.startsWith(u8, c.name, "one-process-starts")) {
        try testing.expect(std.mem.find(u8, c.command, " -Dplatform-without=page_processes ") != null);
        try testing.expect(std.mem.startsWith(u8, c.command, "zig build test ") and c.stands == .behind and c.when == .always);
        // A test that does not compile there has no name: who is asked again compiles them all.
        try testing.expect(std.mem.startsWith(u8, c.retry.?, "zig build check-tests -Dplatform-without=page_processes "));
        try testing.expectEqual(c.system == .macos, c.daily);
        (if (c.system == .macos) &on_macos else &on_linux).* += 1;
    };
    try testing.expectEqual(1, on_linux);
    try testing.expectEqual(1, on_macos);
}

test "the release that has every page in its one process is made once a day on each system, and answers its smoke" {
    // Its tests are a Debug build's. What an embedder ships is this one, and nobody made it (GitHub #2149).
    var on: [2]usize = .{ 0, 0 };
    for (table) |c| if (std.mem.startsWith(u8, c.name, "one-process-starts")) {
        try testing.expect(std.mem.startsWith(u8, c.command, "zig build crane-release crane-smoke ") and std.mem.find(u8, c.command, " -Dplatform-without=page_processes ") != null);
        try testing.expect(c.stands == .behind and c.daily and c.when == .always and c.system != .linux);
        // Not beside the nightly, which builds from two on.
        try testing.expectEqual(4, c.from);
        on[@intFromBool(c.system == .macos)] += 1;
    };
    try testing.expectEqual([2]usize{ 1, 1 }, on);
}

test "the browser is given extreme numbers once a day" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = for (table) |*c| {
        if (std.mem.eql(u8, c.name, "numbers")) break c;
    } else return error.NoCheck;
    try testing.expect(c.stands == .behind and c.daily);
    // The program that ships has its checks: that is what a number ends.
    for ([_][]const u8{ "zig build crane-release number-hunt ", "number_hunt --crane=zig-out/bin/crane ", "client,mcp" }) |part| try testing.expect(std.mem.find(u8, c.command, part) != null);
    try testing.expect(try commandOf(arena, c, &.{}, .{ .paths = &.{"src/dom/node.zig"}, .tests = &.{}, .commit = "a", .base = "b" }) != null);
    try testing.expectEqual(null, try commandOf(arena, c, &.{}, .{ .paths = &.{"tools/lander/land.zig"}, .tests = &.{}, .commit = "a", .base = "b" }));
}

test "new and changed tests are repeated in front of a landing by the build that runs all of them, and it is told which these are; behind main all of them count as such" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const about: About = .{ .paths = &.{"tests/dom/a_test.zig"}, .tests = &.{ "tests/dom/a_test.zig", "src/dom/x.zig" }, .touched = "1a,2b", .commit = "1", .base = "0" };
    const none: About = .{ .paths = &.{"src/dom/y.zig"}, .tests = &.{}, .commit = "1", .base = "0" };
    var in_front: usize = 0;
    for (table) |*c| {
        if (c.program != null) continue;
        const command = (try commandOf(arena, c, &.{}, about)) orelse continue;
        if (std.mem.find(u8, command, "test-verify ") == null) continue;
        try testing.expect(std.mem.find(u8, command, "-Dverify-files=tests/dom/a_test.zig,src/dom/x.zig") != null);
        try testing.expectEqual(c.stands == .front, std.mem.find(u8, command, " -Dverify-touched=1a,2b") != null);
        if (c.stands != .front) continue;
        in_front += 1;
        // One build: what `test` and `test-verify` both need is one step of it.
        try testing.expect(std.mem.startsWith(u8, command, "zig build test ") and std.mem.count(u8, command, "zig build") == 1);
        // Without a new test it runs the others, and repeats nothing.
        const others = (try commandOf(arena, c, &.{}, none)).?;
        try testing.expect(std.mem.startsWith(u8, others, "zig build test ") and std.mem.find(u8, others, "verify") == null);
    }
    try testing.expectEqual(1, in_front);
}

test "one test is asked for by its name in front of each landing, as the lander asks and as somebody at work does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (table) |*c| {
        const at_name = std.mem.find(u8, c.command, " -Dtest-filter='") orelse continue;
        try testing.expect(c.stands == .front and std.meta.activeTag(c.when) == .always and std.mem.startsWith(u8, c.command, "zig build test-launch -Dspec="));
        // The test is there: without one the build fails, and says that no test has the name.
        const name = c.command[at_name + " -Dtest-filter='".len ..];
        const file = name[0..std.mem.find(u8, name, ".test.").?];
        const directory = c.command["zig build test-launch -Dspec=".len..];
        const path = try std.fmt.allocPrint(arena, "tests/{s}/{s}.zig", .{ directory[0..std.mem.findScalar(u8, directory, ' ').?], file });
        const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
        const title = name[std.mem.find(u8, name, ".test.").? + ".test.".len .. std.mem.findScalar(u8, name, '*').?];
        try testing.expect(std.mem.find(u8, text, title) != null);
        // And a file by its path, which is a program of its own.
        try testing.expect(std.mem.find(u8, c.command, try std.fmt.allocPrint(arena, " && zig build test-launch -Dspec={s} -Dtest-file={s} ", .{ directory[0..std.mem.findScalar(u8, directory, ' ').?], path })) != null);
        return;
    }
    return error.NobodyAsksByName;
}

test "a check is asked where it has something to do" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const about: About = .{ .paths = &.{ "src/runtime/x.zig", "tests/dom/a_test.zig" }, .tests = &.{"tests/dom/a_test.zig"}, .commit = "1", .base = "0" };
    const none: About = .{ .paths = &.{"docs/x.md"}, .tests = &.{}, .commit = "1", .base = "0" };
    const repeated: Check = .{ .name = "r", .command = "verify {tests} at {commit}", .when = .tests, .minutes = 1 };
    try testing.expectEqualStrings("verify tests/dom/a_test.zig at 1", (try commandOf(arena, &repeated, &.{}, about)).?);
    try testing.expectEqual(null, try commandOf(arena, &repeated, &.{}, none));
    const language: Check = .{ .name = "l", .command = "x", .when = .{ .paths = &.{"src/runtime/**"} }, .minutes = 1 };
    try testing.expect(try commandOf(arena, &language, &.{}, about) != null);
    try testing.expectEqual(null, try commandOf(arena, &language, &.{}, none));
    const mac: Check = .{ .name = "m", .command = "x", .when = .tests_of_macos, .minutes = 1 };
    try testing.expectEqual(null, try commandOf(arena, &mac, &.{}, about));
    const web: Check = .{ .name = "w", .program = "web", .minutes = 1 };
    try testing.expectEqualStrings("run 1 against 0", (try commandOf(arena, &web, &.{.{ .name = "web", .command = "run {commit} against {base}" }}, none)).?);
    try testing.expectError(error.NoSuchProgram, commandOf(arena, &web, &.{}, none));
}

test "a counted profile is made in the afternoon, for the nightly's commit of eight o'clock, and its cycles are read in the morning" {
    var hours: [2]?u8 = .{ null, null };
    for (table) |c| {
        for ([_][]const u8{ "profile", "profile-after" }, &hours) |name, *hour| if (std.mem.eql(u8, c.name, name)) {
            try testing.expect(c.stands == .behind and c.daily and c.when == .always and std.mem.eql(u8, c.program.?, name));
            hour.* = c.from;
        };
    }
    try testing.expectEqual(17, hours[0].?);
    // The day's round of the performance suite begins at four, and is over by then.
    try testing.expectEqual(7, hours[1].?);
}

test "a check goes beside one that follows each landing, and that one beside nobody" {
    var n: usize = 0;
    for (table) |*c| {
        const name = c.beside orelse continue;
        const lead = for (table) |*o| {
            if (std.mem.eql(u8, o.name, name)) break o;
        } else return error.NotInTheTable;
        n += 1;
        try testing.expect(c != lead and c.stands == .behind and !c.daily and !c.isRare() and !c.apart);
        try testing.expect(lead.stands == .behind and !lead.daily and !lead.isRare() and !lead.apart and lead.beside == null and lead.when == .always);
    }
    try testing.expectEqual(1, n);
}

test "the release check of a Mac links the web tests' runner too, in the same words: its crane is the one that stands there" {
    const c = for (table) |*c| {
        if (std.mem.eql(u8, c.name, "release-mac")) break c;
    } else return error.NotInTheTable;
    for ([_][]const u8{ c.command, c.retry.? }) |command| {
        const at_ = std.mem.find(u8, command, "&& zig build wpt-runner ") orelse return error.NoRunner;
        for ([_][]const u8{ "-Dstrip-programs=false", "-Dcpu=apple_m1" }) |word| for ([_][]const u8{ command[0..at_], command[at_..] }) |part| try testing.expect(std.mem.find(u8, part, word) != null);
    }
}

test "once a day the second run of the DevTools' tests leaves nobody out" {
    const c = for (table) |*c| {
        if (std.mem.eql(u8, c.name, "devtools-all")) break c;
    } else return error.NotInTheTable;
    try testing.expect(c.stands == .behind and c.daily and c.system != .macos and c.when == .always);
    for ([_][]const u8{ "-Dspec=devtools", "-Dpage-processes-all" }) |words| try testing.expect(std.mem.find(u8, c.command, words) != null);
}

test "what runs on hosts that stand idle follows each landing, and the standard's tests of the language alone run twice a day" {
    var n: usize = 0;
    for (table) |c| {
        try testing.expectEqual(std.mem.eql(u8, c.name, "test262"), c.twice);
        // Who takes his time is not waited for by the others (behind.zig `pick`).
        // And the random pages on the night's commit, on no x86-64 machine.
        // What ships is made then too, where the nightly makes it.
        const is_build = std.mem.startsWith(u8, c.name, "builds-");
        try testing.expectEqual(is_build or std.mem.eql(u8, c.name, "seeds"), c.nights);
        if (c.nights) try testing.expect(c.stands == .behind and !c.daily and !c.twice and !c.apart and (is_build or c.system == .macos) and c.within == 12);
        if (c.twice) try testing.expect(c.stands == .behind and !c.daily and !c.apart and c.within == 12);
        for ([_][]const u8{ "release-mac", "browser-mac", "repeated-mac", "links-mac", "threads-mac", "tests-arm" }) |name| if (std.mem.eql(u8, name, c.name)) {
            n += 1;
            try testing.expect(c.stands == .behind and !c.daily and c.system != .linux);
            try testing.expectEqual(@as(u8, if (std.mem.eql(u8, name, "release-mac")) 3 else 5), c.within);
        };
    }
    try testing.expectEqual(6, n);
}
