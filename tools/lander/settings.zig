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
    /// it) and `{command}` are filled in.
    job: []const []const u8,
    /// The command that says whether a message may go on main. `{file}` is filled in.
    message_check: []const []const u8,
};

pub fn read(arena: Allocator, io: Io, path: []const u8, why: *[]const u8) !?Settings {
    const text = Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(1 << 20), .@"1", 0) catch |err| {
        why.* = try std.fmt.allocPrint(arena, "the settings {s}: {t}", .{ path, err });
        return null;
    };
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(Settings, .{ .gpa = arena, .arena = arena, .source = text, .diagnostics = &diagnostics }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            why.* = try std.fmt.allocPrint(arena, "{f}", .{diagnostics.fmt(path)});
            return null;
        },
    };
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
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "settings.zon", .data = ".{ .evnts = \"x\" }" });
    try testing.expectEqual(null, try read(arena, testing.io, path, &why));
    try testing.expect(std.mem.find(u8, why, "evnts") != null);
}
