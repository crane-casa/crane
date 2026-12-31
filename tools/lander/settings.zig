//! What is the integrator's and not the repository's: where the files are and how a
//! job gets to a machine. A `.zon` file outside of the repository; the tools take its
//! path with `--settings=`, and look for tmp/lander/settings.zon in the main checkout
//! without it.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Settings = struct {
    /// Main's branch.
    main: []const u8 = "main",
    /// The times of every change (tools/change_times.zig).
    events: []const u8,
    /// A file for each change that was handed in, named for it.
    ready: []const u8,
    /// The jobs' logs, a directory for each commit.
    runs: []const u8,
    /// Checkouts that a tool makes for itself, and takes away again.
    checkouts: []const u8,
    /// The command that has a job done on another machine and ends with the job's
    /// status, its output on stdout. `{system}` (linux, linuxarm or macos), `{minutes}`
    /// (its limit), `{place}` (the name of the job's tree there; one job at a time has
    /// it), `{held}` (1 where it has to run on that system, 0 where another one with room
    /// will do) and `{command}` are filled in.
    job: []const []const u8,
    /// The command that ends a job on another machine which nobody wants any more. `{log}` is
    /// the path of its log. Empty: it runs to its end.
    end_job: []const []const u8 = &.{},
    /// Patterns of the branches that main may become next, as `git for-each-ref` reads them. A
    /// change on such a tree is compared with it.
    about_to_land: []const []const u8 = &.{},
    /// The command that takes trees away again that jobs had on other machines. `{places}`
    /// becomes a word for each.
    drop: []const []const u8 = &.{},
    /// The command that says whether a message may go on main. `{file}` is filled in.
    message_check: []const []const u8,
    /// The integrator's own programs that a check may name (checks.zon). They run as a
    /// check's command does; `{commit}` and `{base}` are filled in.
    programs: []const Program = &.{},
    /// Asked before a round begins, and before a check behind main does: it does not when this
    /// fails, and what it prints is why. A round that is under way goes on.
    may_begin: []const []const u8 = &.{},
    /// Another table of checks than the one that is built in (tools/lander/checks.zon).
    checks: ?[]const u8 = null,
    /// What the lander remembers: its round, who went back, its journal.
    state: []const u8 = "",
    /// The checkout that has main's branch, which moves with it.
    main_checkout: []const u8 = "",
    /// Where main is pushed to.
    remote: []const u8 = "origin",
    /// The remote and the branch, in the repository of the web tests, that keep the commit
    /// that main names of them.
    tests_remote: []const u8 = "origin",
    tests_branch: []const u8 = "main",
    /// What is done after a landing. `{commit}` and `{issues}` (the numbers of those that it
    /// fixed, a word each) are filled in.
    after_landing: []const []const u8 = &.{},
    /// What is done when the revert that takes a change out again is on main: `{commit}` is the landing that it takes out,
    /// and `{issues}` those that this one had closed.
    reopen: []const []const u8 = &.{},
    /// The program that says an issue's labels, a line for each. `{issue}` is filled in.
    labels: []const []const u8 = &.{},
    /// The branch of the remote that names the newest commit which has passed every check. A
    /// nightly is made from it. Empty: nobody is told.
    proven: []const u8 = "",
    /// The program that says which tags a nightly wants and could not make itself
    /// (tools/release/night_tags.zig), "<tag> <commit>" in a line for each. Empty: nobody is asked.
    night_tags: []const []const u8 = &.{},
    /// How long main goes on with a failure behind it that nobody's change was found for.
    search_minutes: u32 = 60,
    /// The check that starts a release once more, before main goes back to a tree that has passed it.
    smoke: []const u8 = "release-mac",
};

pub const Program = struct { name: []const u8, command: []const u8 };

pub fn read(arena: Allocator, io: Io, path: []const u8, why: *[]const u8) !?Settings {
    return readZon(Settings, arena, io, path, why);
}

/// A `.zon` file, or null and the reason.
pub fn readZon(T: type, arena: Allocator, io: Io, path: []const u8, why: *[]const u8) !?T {
    const text = Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(1 << 20), .@"1", 0) catch |err| {
        why.* = try std.fmt.allocPrint(arena, "{s}: {t}", .{ path, err });
        return null;
    };
    return zonOf(T, arena, text, path, why);
}

/// The same of a text, which is named `path` where something is wrong with it.
pub fn zonOf(T: type, arena: Allocator, text: [:0]const u8, path: []const u8, why: *[]const u8) !?T {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{ .gpa = arena, .arena = arena, .source = text, .diagnostics = &diagnostics }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            why.* = try std.fmt.allocPrint(arena, "{f}", .{diagnostics.fmt(path)});
            return null;
        },
    };
}

/// `words` with the word `name` replaced by `many`, a word for each.
pub fn spread(arena: Allocator, words: []const []const u8, name: []const u8, many: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (words) |word| if (std.mem.eql(u8, word, name)) try out.appendSlice(arena, many) else try out.append(arena, word);
    return out.items;
}

/// `words` with each `{name}` in them replaced by the value that stands behind it.
pub fn fill(arena: Allocator, words: []const []const u8, values: []const [2][]const u8) ![]const []const u8 {
    const out = try arena.alloc([]const u8, words.len);
    for (words, out) |word, *filled| {
        filled.* = word;
        for (values) |v| filled.* = try std.mem.replaceOwned(u8, arena, filled.*, v[0], v[1]);
    }
    return out;
}

const testing = std.testing;

test "the settings: what is missing or unknown is said, with its place in the file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/settings.zon", .{&tmp.sub_path});
    var why: []const u8 = "";
    try testing.expectEqual(null, try read(arena, testing.io, path, &why));
    try testing.expect(std.mem.endsWith(u8, why, "settings.zon: FileNotFound"));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "settings.zon", .data =
        \\.{
        \\    .events = "/x/events.jsonl",
        \\    .ready = "/x/ready",
        \\    .runs = "/x/runs",
        \\    .checkouts = "/x/checkouts",
        \\    .job = .{ "remote", "--os", "{system}", "--wall={minutes}", "{place}", "{command}" },
        \\    .message_check = .{ "gate", "--check-message={file}" },
        \\}
    });
    const s = (try read(arena, testing.io, path, &why)).?;
    try testing.expectEqualStrings("main", s.main);
    const words = try fill(arena, s.job, &.{ .{ "{system}", "linux" }, .{ "{minutes}", "60" }, .{ "{place}", "x-check" }, .{ "{command}", "zig build lints" } });
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "remote", "--os", "linux", "--wall=60", "x-check", "zig build lints" }), words);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "drop", "a", "b", "now" }), try spread(arena, &.{ "drop", "{places}", "now" }, "{places}", &.{ "a", "b" }));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "settings.zon", .data = ".{ .evnts = \"x\" }" });
    try testing.expectEqual(null, try read(arena, testing.io, path, &why));
    try testing.expect(std.mem.find(u8, why, "evnts") != null);
}
